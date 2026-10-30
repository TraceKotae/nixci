{ config, pkgs, ... }:
# modules/estate-gc.nix — weekly GC, the estate mechanism on this box's terms
# (manamesh ADR-0079 / [[pi-gc-rollout]]; replaces configuration.nix's `nix.gc`).
#
# Uniform with the estate: the Mon 02:30 clock (Persistent), the keep-2
# generation floor (current + one back survive any horizon), the one-line
# receipt (/var/lib/estate-gc/receipt.json), the gc_nixci-gc Gatus verdict
# (200 h leash rot detector — a dead timer frees nothing and reds nothing;
# a FAILED run needs no row, this unit red trips the health publisher's
# failed-units count within ~5 min). Deliberately LOCAL: the horizon stays
# **30 d** — CI churn is why GC exists here at all (the old block's words),
# and a month of rollback generations was the measured-enough call.
#
# THE DOCKER PHASE IS ON since 2026-09-04 (manamesh [[gate-image-nix-cache]]): the gate
# runner's job image is a nix build this box loads under a fixed tag at every converge
# (modules/ci-images.nix renders `FORGE_GATE_IMAGE=forge-gate:nix` on
# manamesh-ci-images.service — the unit the script's keep-set walk reads by name, as on
# msa2), so the keep-set is no longer empty and ADR-0079's 90 d belt applies here too:
# the loaded image is kept by reference, the runner's pulled job images (kestra's
# validation image by digest, the runner helper) ride the belt and re-pull when a job
# needs them, and the dead ones — measured 2026-09-04: six old kestras and nine renovates,
# ~60 GB — leave as they cross 90 days. The volume the gate mounts over /nix is NOT this
# phase's business (volumes are never pruned, ADR-0079): estate-lib's nix-cache-volume.nix
# collects INSIDE it. Before this the phase was off because nothing here declared an
# image and the walk would have held on an empty keep-set.
#
# The script is a verbatim copy of manamesh modules/estate-gc/estate_gc.py
# (synced 2026-09-04 — it had missed the 2026-09-03 loader-unit walk, the fan-out debt
# [[estate-gc-fanout-sync]] carries for the Pi copies; its unit suite runs in manamesh's
# flake check).
{
  sops.secrets.gatus-push-token.sopsFile = ../secrets/gatus-push.yaml;

  systemd.services.estate-gc = {
    description = "Estate GC: nix generations (30d, keep 2) + store";
    path = [ config.nix.package pkgs.docker ];
    environment = {
      GATUS_URL = "http://100.94.182.150:8080";
      GATUS_TOKEN_FILE = config.sops.secrets.gatus-push-token.path;
    };
    serviceConfig = {
      Type = "oneshot";
      StateDirectory = "estate-gc";
      ExecStart = "${pkgs.python3}/bin/python3 ${./estate-gc/estate_gc.py}"
        + " --max-age-days 30 --docker --gatus-push gc_nixci-gc";
      # The store scan yields to a running gate build (same containment
      # posture as the manamesh twin).
      CPUWeight = 30;
      IOSchedulingClass = "idle";
    };
  };

  systemd.timers.estate-gc = {
    description = "Weekly estate GC (one clock fleet-wide, ADR-0079)";
    wantedBy = [ "timers.target" ];
    timerConfig = {
      OnCalendar = "Mon 02:30";
      Persistent = true;
      AccuracySec = "1min";
    };
  };
}
