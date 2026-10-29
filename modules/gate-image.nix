{ pkgs, lib }:
# modules/gate-image.nix — the forge gate's JOB IMAGE as a nix build of THIS box's nixpkgs
# (manamesh [[gate-image-nix-cache]], session 35 of [[estate-nix-native]]; ADR-0075's
# 2026-09-02 amendment gives every CI job image the loaded-image shape).
#
# WHY IT KEEPS NOTHING UNDER /nix. The forge-gate runner mounts a persistent docker volume
# over /nix so a job's store survives between runs (forge-runners.nix). Docker fills an EMPTY
# volume from the first image that mounts it and from then on the volume hides every later
# image's /nix — measured 2026-09-04: the estate press moved the gate image nixos/nix
# 2.34.8 -> 2.35.2, the volume held 2.34.8's store, the new image's /bin/sh (a symlink into
# ITS /nix/store) dangled, and eleven gate jobs died at gitlab-runner's own shell probe with
# `shell not found` before nix ever ran. An image whose runtime pieces live under the mount
# cannot move under it. So this image is a ROOT LAYER ONLY (`includeStorePaths = false`):
# static busybox, static bash and a static nix COPIED into /bin — the real binaries, never
# links into the store — the CA bundle a real file, /etc written here. Whatever sits under
# /nix at run time is the volume's business, and an empty /nix is simply a cold run.
#
# WHAT A JOB FINDS, and why each piece:
#   /bin/bash, /bin/sh   gitlab-runner's docker executor probes /usr/local/bin/bash,
#                        /usr/bin/bash, /bin/bash, then the sh paths, and runs its
#                        bash-dialect job script in the first real executable it finds
#                        (`shell not found` is that probe's own verdict). Static bash
#                        (pkgsStatic.bash) is that shell; /bin/sh is bash too.
#   /bin/<applets>       static busybox for the prelude's mkdir/cd/printf and whatever a job
#                        script calls bare. Every tool a gate job needs beyond that comes from
#                        the repo's own nixpkgs via `nix shell --inputs-from .` (manamesh
#                        ci/forge-gate.yml's TOOL DISCIPLINE) — git included, on purpose:
#                        pkgsStatic.gitMinimal is not Hydra-cached at the pin. nix reads the
#                        checkout through libgit2, but it runs `git` to fetch a git input
#                        (estate-lib, manamesh ADR-0096), so a gate that evaluates one puts its
#                        own nixpkgs' git on PATH first (manamesh [[gate-git-input-fetch]]).
#   /bin/nix (+ links)   nixStatic — nix and its subcommand names. The version is THIS repo's
#                        nixpkgs, so it moves on every press with this box's flake.lock; the
#                        estate's receipt names it through the `siblings:` clause.
#   /etc/nix/nix.conf    the official nixos/nix image's contract, kept: sandbox = false (no
#                        user namespaces in a default docker container), build-users-group =
#                        nixbld with nixbld1-32 in /etc/passwd (builds drop root exactly as
#                        they did), cache.nixos.org's key.
#   /etc/ssl/certs       the CA bundle as a real file, named by SSL_CERT_FILE,
#                        NIX_SSL_CERT_FILE, GIT_SSL_CAINFO and CURL_CA_BUNDLE — substitution,
#                        flake fetches, `tofu init` and the deploy push are all https.
#   /tmp, /var/tmp, /root, /var/empty, /usr/bin/env, an empty /nix — what nix, the runner
#                        and a `#!/usr/bin/env` shebang expect. The empty /nix is the mount
#                        point; with no volume (the forgepi-gate entry) nix builds a per-job
#                        store in the container's own layer, as the official image did.
# No Entrypoint (the runner supplies the command); Cmd is bash for a hand `docker run`.
#
# The tag is FIXED (`forge-gate:nix`): the loader (modules/ci-images.nix) re-points it at
# every converge, the pin is the deployed generation, and rollback is the previous
# generation's loader — the manamesh CI-image mold (hosts/msa2/ci-images.nix,
# app/dnd-worker/image.nix). The build refuses any store path under /etc or behind a
# symlink: that is the invariant this file exists for.
let
  busybox = pkgs.pkgsStatic.busybox;
  bash = pkgs.pkgsStatic.bash;
  nix = pkgs.nixStatic;
  cacert = pkgs.cacert;

  nixbld = lib.range 1 32;
  passwd = "root:x:0:0:root:/root:/bin/bash\n" + lib.concatMapStrings
    (i: "nixbld${toString i}:x:${toString (30000 + i)}:30000:Nix build user ${toString i}:/var/empty:/bin/false\n")
    nixbld;
  group = "root:x:0:\nnixbld:x:30000:" + lib.concatMapStringsSep "," (i: "nixbld${toString i}") nixbld + "\n";
  nixConf = ''
    build-users-group = nixbld
    sandbox = false
    trusted-public-keys = cache.nixos.org-1:6NCHdD59X431o0gWypbMrAURkbJ16ZPMQFGspcDShjY=
  '';

  root = pkgs.runCommand "forge-gate-root" { } ''
    mkdir -p $out/bin $out/usr/bin $out/etc/nix $out/etc/ssl/certs $out/libexec/nix
    # busybox: the real binary, then one relative link per applet
    cp -L ${busybox}/bin/busybox $out/bin/busybox
    for a in $($out/bin/busybox --list); do ln -sfn busybox "$out/bin/$a"; done
    # bash wins /bin/sh: the runner's script is bash-dialect either way
    cp -L ${bash}/bin/bash $out/bin/bash
    ln -sfn bash $out/bin/sh
    # nix: the real static binary (nixStatic's bin/ is links into its component package),
    # every subcommand a relative link, build-remote where nix looks for it
    cp -L ${nix}/bin/nix $out/bin/nix
    for l in $(cd ${nix}/bin && ls); do [ "$l" = nix ] || ln -sfn nix "$out/bin/$l"; done
    ln -sfn ../../bin/nix $out/libexec/nix/build-remote
    ln -sfn ../../bin/env $out/usr/bin/env
    cp -L ${cacert}/etc/ssl/certs/ca-bundle.crt $out/etc/ssl/certs/ca-bundle.crt
    ln -sfn ca-bundle.crt $out/etc/ssl/certs/ca-certificates.crt
    printf '%s' ${lib.escapeShellArg passwd} > $out/etc/passwd
    printf '%s' ${lib.escapeShellArg group} > $out/etc/group
    printf '%s' ${lib.escapeShellArg nixConf} > $out/etc/nix/nix.conf
    chmod -R u+w $out
    # The invariant: nothing here may resolve into the store — the volume hides it.
    if grep -rl '/nix/store' $out/etc; then echo "ERROR: a store path under /etc"; exit 1; fi
    find $out -type l | while read -r f; do
      t=$(readlink "$f")
      case "$t" in /nix/store/*) echo "ERROR: store symlink $f -> $t"; exit 1;; esac
      [ -e "$f" ] || { echo "ERROR: dangling link $f -> $t"; exit 1; }
    done
    $out/bin/busybox true && $out/bin/bash -c 'echo bash ok' && $out/bin/nix --version
  '';
in
pkgs.dockerTools.streamLayeredImage {
  name = "forge-gate";
  tag = "nix"; # FIXED on purpose — the header; the loader re-points it at every converge
  includeStorePaths = false; # the whole point — the header
  # ⚠ NOT `contents`: streamLayeredImage joins `contents` into the top layer as SYMLINKS
  # into the store, which is precisely the shape this image forbids (measured 2026-09-04:
  # a 226 KB image whose /bin/bash pointed at a store path it did not carry). The tree is
  # COPIED into the layer root instead, under fakeroot, before the tar.
  contents = [ ];
  fakeRootCommands = ''
    cp -a ${root}/. .
    chmod -R u+w .
    mkdir -p tmp var/tmp root var/empty nix
    chmod 1777 tmp var/tmp
    chmod 700 root
  '';
  config = {
    User = "0:0";
    WorkingDir = "/";
    Env = [
      "PATH=/bin:/usr/bin"
      "HOME=/root"
      "USER=root"
      "SSL_CERT_FILE=/etc/ssl/certs/ca-bundle.crt"
      "NIX_SSL_CERT_FILE=/etc/ssl/certs/ca-bundle.crt"
      "GIT_SSL_CAINFO=/etc/ssl/certs/ca-bundle.crt"
      "CURL_CA_BUNDLE=/etc/ssl/certs/ca-bundle.crt"
    ];
    Cmd = [ "/bin/bash" ];
  };
}
