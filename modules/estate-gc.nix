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
# NO docker phase: this box's docker store holds only the runner's re-pullable
# JOB images (the pinned nixos/nix gate image and friends) — no pod units, so
# the keep-set the docker phase derives from would be empty and the phase
# would hold. Cache, not state; out of scope on purpose.
#
# The script is a verbatim copy of manamesh modules/estate-gc/estate_gc.py
# (synced 2026-08-22; its unit suite runs in manamesh's flake check).
{
  sops.secrets.gatus-push-token.sopsFile = ../secrets/gatus-push.yaml;

  systemd.services.estate-gc = {
    description = "Estate GC: nix generations (30d, keep 2) + store";
    path = [ config.nix.package ];
    environment = {
      GATUS_URL = "http://100.94.182.150:8080";
      GATUS_TOKEN_FILE = config.sops.secrets.gatus-push-token.path;
    };
    serviceConfig = {
      Type = "oneshot";
      StateDirectory = "estate-gc";
      ExecStart = "${pkgs.python3}/bin/python3 ${./estate-gc/estate_gc.py}"
        + " --max-age-days 30 --gatus-push gc_nixci-gc";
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
