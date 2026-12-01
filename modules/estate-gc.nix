{ config, estate-lib, ... }:
# modules/estate-gc.nix — this box in the estate's weekly garbage collection (manamesh ADR-0079):
# estate-lib's estate-gc.nix keeps every generation younger than the horizon and always the newest two,
# collects the store, deletes the docker images no kept generation can ask for, writes the receipt
# (/var/lib/estate-gc/receipt.json) and pushes the verdict, Mondays at 02:30 like every box. Until
# 2026-12-01 this repo carried a copy of the module and its script (manamesh [[estate-lib-gc]]).
#
# What is this box's own:
#   * the horizon, 30 d — CI churn is why GC exists here at all, and a month of rollback generations
#     was the measured-enough call (it replaced configuration.nix's `nix.gc`);
#   * the docker phase, on since 2026-09-04 (manamesh [[gate-image-nix-cache]]): the gate's job image is
#     a nix build this box loads under a fixed tag at every converge, and ./ci-images.nix names its
#     loader to the GC, so the loaded image is kept by reference; the runner's pulled job images ride
#     the 90 d belt and are pulled again when a job needs them. The volume the gate mounts over /nix is
#     not this phase's (volumes are never pruned): estate-lib's nix-cache-volume.nix collects inside it;
#   * the verdict, pushed as gc_nixci-gc to the watch-tower's Gatus — a 200 h leash, the rot detector
#     for a timer that died. A run that fails needs no row of its own: it reds hosts_nixci through the
#     health publisher's failed-units count within ~5 min.
{
  imports = [ "${estate-lib}/estate-gc.nix" ];

  # The push credential the health publisher uses too (identical declarations merge).
  sops.secrets.gatus-push-token.sopsFile = ../secrets/gatus-push.yaml;

  manamesh.estateGc = {
    enable = true;
    maxAgeDays = 30;
    docker = true;
    gatusPush = {
      # The watch-tower: the peer `watchpi`, Gatus's pod on wallbee, at its mesh address.
      url = "http://100.94.182.150:8080";
      tokenFile = config.sops.secrets.gatus-push-token.path;
      endpoint = "gc_nixci-gc";
    };
  };
}
