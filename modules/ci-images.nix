# modules/ci-images.nix — the loader: how a nix-built job image reaches this box's runner
# with no registry. A port of manamesh hosts/msa2/ci-images.nix (its header is the full
# record; [[ci-tool-images-nix]], ADR-0075's 2026-09-02 amendment), kept under the SAME
# option and unit names on purpose: the estate GC's keep-set walk (estate-lib's
# estate-gc.nix) reads the `<NAME>_IMAGE=name:tag` lines this unit renders, because this
# module names the unit to it below — as msa2's does: one contract, two boxes.
#
# The runner's docker executor creates every job container on THIS host's daemon, so the
# rendezvous is one oneshot unit: at every converge it streams each declared image into the
# daemon under the image's FIXED tag (estate-lib's gate-image.nix: `forge-gate:nix`), and the
# runner names that tag as its default image with `if-not-present` (forge-runners.nix). The
# tag is a moving pointer in the daemon; the pin is the deployed generation; rollback is the
# previous generation's loader (its script is a store path and runs by hand, too).
#
# Shape, and why each line (the msa2 module says the same):
#   * Type=oneshot WITHOUT RemainAfterExit, wantedBy multi-user.target: every
#     switch-to-configuration starts an inactive oneshot, so every converge re-loads — cheap
#     (`docker load` of a present image is a no-op) and self-healing after a hand
#     `docker rmi` — and a failed load fails the switch. A plain oneshot never enters
#     `active`: read its fire from `ExecMainStartTimestamp` + `Result`.
#   * ordered before the runner (and wanted by it): at boot the tag exists before the first
#     job. Ordering does not propagate restarts — an image change never touches the runner;
#     a job already started keeps its image ID, the next job gets the new one.
#   * Environment="<NAME>_IMAGE=name:tag" per image: the GC derives its docker keep-set from
#     these lines; a streamLayeredImage is created 1970-01-01, so without them the loaded
#     image would sit on the 90-day LastTagTime belt alone and be pruned.
#   * the tag must be declared (an assertion): a content-derived tag would leave the runner
#     naming an image that no longer exists after the first rebuild.
{ config, lib, pkgs, ... }:
let
  cfg = config.manamesh.ciImages;

  envName = drv: "${lib.toUpper (builtins.replaceStrings [ "-" ] [ "_" ] drv.imageName)}_IMAGE";
  imageEnv = lib.listToAttrs
    (map (drv: lib.nameValuePair (envName drv) "${drv.imageName}:${drv.imageTag}") cfg);

  # A streamLayeredImage output is an executable stream script, a pullImage a plain
  # archive — the store mode bit tells them apart (manamesh modules/service-pod.nix).
  load = pkgs.writeShellScript "manamesh-ci-images-load" ''
    set -euo pipefail
    ${lib.concatMapStrings (drv: ''
      echo "loading ${drv.imageName}:${drv.imageTag}"
      if [ -x ${drv} ]; then
        ${drv} | docker load
      else
        docker load -i ${drv}
      fi
    '') cfg}
  '';
in
{
  options.manamesh.ciImages = lib.mkOption {
    type = lib.types.listOf lib.types.package;
    default = [ ];
    description = ''
      Store-built job images (dockerTools derivations with a DECLARED tag) loaded onto this
      host's docker daemon at every converge, for the gate runner to name by tag. See the
      module header.
    '';
  };

  config = lib.mkIf (cfg != [ ]) {
    assertions = map (drv: {
      assertion = builtins.match "[0-9a-z]{32}" drv.imageTag == null;
      message = "manamesh.ciImages: ${drv.imageName} has a content-derived tag (${drv.imageTag}) — a job image declares a fixed `tag` (estate-lib's gate-image.nix), or the runner names an image that vanishes at the next rebuild";
    }) cfg;

    # The estate GC reads a unit's <NAME>_IMAGE= lines only when the box names the unit (estate-lib's
    # estate-gc.nix): without this line the loaded image would sit on the 90-day belt alone.
    manamesh.estateGc.imageUnits = [ "manamesh-ci-images.service" ];

    systemd.services.manamesh-ci-images = {
      description = "manamesh CI job images: docker load from the store (ADR-0075)";
      wantedBy = [ "multi-user.target" ];
      after = [ "docker.service" ];
      requires = [ "docker.service" ];
      before = [ "gitlab-runner.service" ];
      path = [ pkgs.docker ];
      environment = imageEnv;
      serviceConfig = {
        Type = "oneshot";
        ExecStart = load;
      };
    };

    systemd.services.gitlab-runner.wants = [ "manamesh-ci-images.service" ];
  };
}
