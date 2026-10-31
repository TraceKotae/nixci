{ lib, stdenvNoCC, fetchurl }:
# modules/gitlab-runner-release.nix — this box's gitlab-runner daemon as GitLab's OWN release
# binary, pinned here and moved by the estate press (manamesh [[gitlab-runner-floor]] part 2,
# Daniel's call of 2026-10-27). A package, not a module: forge-runners.nix hands it to
# services.gitlab-runner.package, the way it builds the job image from estate-lib's gate-image.nix.
#
# WHY NOT NIXPKGS. This one daemon gates both GitLab instances, and the press moves GitLab
# only as far as the running runner allows (same major, at most two minors behind). nixpkgs
# built the runner from source and stood on 19.2.1 from 2026-08-11 while GitLab shipped 19.5 —
# a required upgrade stop no hop can skip — so both GitLabs stood still behind it. GitLab
# publishes this binary with each release, the same day or the next.
#
# WHAT IT IS. GitLab's linux-amd64 build, byte for byte: statically linked (no interpreter, no
# dynamic section), so nothing is unpacked, patched or stripped. nixpkgs' one functional patch
# concerned the shell executor's `su` path, and this box runs docker only. The job helper
# image needs nothing here: the docker executor pulls gitlab-runner-helper:x86_64-v<version>
# by its tag at the first job after a move, as it did under nixpkgs' build.
#
# THE CONTRACT the press rewrites (manamesh hosts/msa2/update-press/update-press.py): `version`
# and `hash` below, each exactly once, one per line, literal double-quoted strings. The hash
# is GitLab's own, from the release's `release.sha256`, taken only once its signature checks
# out against GitLab's published release key, and only once the downloaded bytes match it
# (manamesh update-guide.md §GitLab — the same steps for a move by hand). The install check
# runs the binary and refuses any version but the pinned one; this repo's gate builds it
# (flake.nix `checks`), so a pin that does not run cannot merge.
let
  version = "19.5.2";
  hash = "sha256-HBdSEB9bDyEmFa0sZ02PNJneltk3fzGu0ePuzb0GjeE=";
in
stdenvNoCC.mkDerivation {
  pname = "gitlab-runner";
  inherit version;

  src = fetchurl {
    url = "https://s3.dualstack.us-east-1.amazonaws.com/gitlab-runner-downloads/v${version}/binaries/gitlab-runner-linux-amd64";
    inherit hash;
  };

  dontUnpack = true;
  dontFixup = true; # GitLab's bytes, verbatim — the pinned hash is theirs

  installPhase = ''
    runHook preInstall
    install -Dm755 "$src" "$out/bin/gitlab-runner"
    runHook postInstall
  '';

  # Exact, not nixpkgs' versionCheckHook: that hook matches a substring, and 19.4.1 is a
  # substring of 19.4.10.
  doInstallCheck = true;
  installCheckPhase = ''
    runHook preInstallCheck
    reported=$("$out/bin/gitlab-runner" --version)
    echo "$reported"
    grep -qxE 'Version: +${lib.escapeRegex version}' <<<"$reported" || {
      echo "gitlab-runner-release: the binary reports another version than the pinned ${version}" >&2
      exit 1
    }
    runHook postInstallCheck
  '';

  meta = {
    description = "GitLab Runner, as GitLab's own linux-amd64 release binary";
    homepage = "https://docs.gitlab.com/runner/";
    license = lib.licenses.mit;
    mainProgram = "gitlab-runner";
    platforms = [ "x86_64-linux" ];
    sourceProvenance = [ lib.sourceTypes.binaryNativeCode ];
  };
}
