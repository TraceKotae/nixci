{ config, lib, pkgs, ... }:
# modules/forge-gate-nix-gc.nix — the forge gate's /nix cache volume: created by this box,
# never seeded by an image, collected weekly on manamesh ADR-0079's terms
# ([[gate-image-nix-cache]], 2026-09-04).
#
# THE VOLUME IS A CACHE AND NOTHING ELSE — Daniel's two requirements: it can only ever save
# downloads (never fail a job) and it does not grow forever. Both fell out of one measured
# fact: the volume it replaces was a SNAPSHOT of the first image that mounted it (docker
# fills an empty named volume from the image's own /nix), 98 GB after 19 days at ~5 GB a
# day, one auto root, no collection ever, and a moved gate image dangling its own /bin/sh
# under it. Now:
#   * the job image keeps nothing under /nix (modules/gate-image.nix), so the volume's
#     contents can never break a job — empty means nix substitutes, stale means nix adds
#     what is missing;
#   * forge-gate-nix-volume.service creates the volume and makes it NON-EMPTY before the
#     runner starts (`docker volume create` + a `mkdir -p /nix/var/nix/gcroots/gate` run in
#     the loaded image): docker seeds only an EMPTY volume, so no job image can ever turn it
#     into a snapshot again;
#   * manamesh's flake-check registers a root per pipeline under
#     /nix/var/nix/gcroots/gate/<sha>/<host> for the toplevels it built, so the closures a
#     landing needs stay warm — the delta-only economics the volume exists for;
#   * forge-gate-nix-gc.service (Mon 02:30, the estate GC's clock, after estate-gc) keeps
#     the newest N root dirs, deletes the rest, and runs `nix-collect-garbage` THROUGH THE
#     LOADED IMAGE (`docker run --rm -v <volume>:/nix forge-gate:nix`) — the jobs' own nix
#     binary and the jobs' own view of /nix, so the roots' absolute links resolve and the
#     store's schema is the one the jobs write. A running job's temporary roots are file
#     locks on the same inodes and survive the pid namespace; on top of that the collector
#     DEFERS while any `runner-*` container exists (the runner's container names, measured
#     in a job trace), one minute at a time, bounded — then holds by name, nothing deleted.
#   * every run writes one JSON receipt (`manamesh.forgeGateCache.receipt`). No Gatus
#     row (Daniel, 2026-09-04): a failed run is a failed unit, which the health publisher
#     counts into hosts_nixci within the hour, and the publisher reads this receipt's age
#     and the timer's state so a collector that stops firing reds the same tile.
#   * the wipe stays the reset lever: `docker volume rm <volume>` with the runner stopped
#     costs exactly one cold run (measured at the swap, the task's Log). ADR-0079's rule
#     that volumes are never pruned by machinery holds — this unit deletes store paths
#     INSIDE the volume, never the volume.
# The seed image's legacy roots (`gcroots/docker`, an image-seeded volume's whole closure)
# are deliberately left alone: on the seeded volume they keep the pinned nixos/nix jobs
# alive until every repo has dropped its image line, and the fresh volume never has them.
let
  cfg = config.manamesh.forgeGateCache;
  dataDir = "/var/lib/docker/volumes/${cfg.volume}/_data";

  gc = pkgs.writeShellApplication {
    name = "forge-gate-nix-gc";
    runtimeInputs = [ pkgs.docker pkgs.coreutils pkgs.findutils pkgs.gnugrep pkgs.gawk ];
    text = ''
      vol=${cfg.volume}
      image=${cfg.image}
      keep=${toString cfg.keepRoots}
      # A drill seam: FORGE_GATE_GC_WAIT_MIN=1 by hand fires the held exit in a minute.
      wait_min="''${FORGE_GATE_GC_WAIT_MIN:-${toString cfg.waitMinutes}}"
      data=${dataDir}
      receipt=${cfg.receipt}
      t0=$(date +%s)
      finish() { # status reason roots_kept roots_pruned freed paths
        mkdir -p "$(dirname "$receipt")"
        printf '{"ts":"%s","volume":"%s","status":"%s","reason":"%s","roots_kept":%s,"roots_pruned":%s,"freed":"%s","paths_deleted":%s,"duration_s":%s}\n' \
          "$(date -u +%FT%TZ)" "$vol" "$1" "$2" "$3" "$4" "$5" "$6" "$(( $(date +%s) - t0 ))" > "$receipt.tmp"
        mv "$receipt.tmp" "$receipt"
        echo "receipt: $(cat "$receipt")"
      }

      # 1. defer while a job runs — bounded, then held by name (the three-verdict rule)
      i=0
      while docker ps --format '{{.Names}}' | grep -q '^runner-'; do
        i=$((i + 1))
        if [ "$i" -gt "$wait_min" ]; then
          finish held "a runner job was live for $wait_min min — nothing collected" 0 0 0 0
          exit 1
        fi
        echo "a runner job is live ($i/$wait_min min) — waiting"
        sleep 60
      done

      # 2. the volume must be a store the jobs have used
      if [ ! -d "$data/var/nix" ]; then
        finish held "volume $vol has no var/nix — never mounted by a job?" 0 0 0 0
        exit 1
      fi

      # 3. roots: the newest $keep pipeline dirs stay, the rest go
      gate=$data/var/nix/gcroots/gate
      mkdir -p "$gate"
      kept=0; pruned=0
      while IFS= read -r d; do
        if [ "$kept" -lt "$keep" ]; then kept=$((kept + 1)); else rm -rf "$d"; pruned=$((pruned + 1)); fi
      done < <(find "$gate" -mindepth 1 -maxdepth 1 -type d -printf '%T@ %p\n' | sort -rn | cut -d' ' -f2-)
      echo "roots: $kept kept, $pruned pruned"

      # 4. collect with the jobs' own nix, in the jobs' own view of /nix
      if ! out=$(docker run --rm --network none -v "$vol:/nix" "$image" nix-collect-garbage 2>&1); then
        echo "$out" | tail -20
        finish failed "nix-collect-garbage failed in $image" "$kept" "$pruned" 0 0
        exit 1
      fi
      echo "$out" | tail -2
      paths=$(echo "$out" | grep -oE '[0-9]+ store paths deleted' | awk '{print $1}') || paths=""
      freed=$(echo "$out" | grep -oE '[0-9.]+ [KMGT]iB freed' | awk '{print $1 " " $2}') || freed=""
      finish ok "" "$kept" "$pruned" "''${freed:-0}" "''${paths:-0}"
    '';
  };

  mkVolume = pkgs.writeShellApplication {
    name = "forge-gate-nix-volume";
    runtimeInputs = [ pkgs.docker ];
    text = ''
      docker volume create ${cfg.volume} >/dev/null
      # Non-empty by construction, and the roots dir the gate writes into: docker seeds only
      # an empty volume, so after this no image can ever snapshot itself into it.
      docker run --rm --network none -v ${cfg.volume}:/nix ${cfg.image} mkdir -p /nix/var/nix/gcroots/gate
      echo "volume ${cfg.volume}: ready"
    '';
  };
in
{
  options.manamesh.forgeGateCache = {
    volume = lib.mkOption {
      type = lib.types.str;
      description = "The docker named volume the forge-gate runner mounts over /nix (forge-runners.nix sets it).";
    };
    image = lib.mkOption {
      type = lib.types.str;
      description = "The loaded job image (name:tag) whose nix collects the volume and creates it.";
    };
    keepRoots = lib.mkOption {
      type = lib.types.int;
      default = 6;
      description = "Pipeline root dirs kept under /nix/var/nix/gcroots/gate (newest first). Daniel, 2026-09-04.";
    };
    waitMinutes = lib.mkOption {
      type = lib.types.int;
      default = 30;
      description = "How long the collector defers behind a live runner job before holding by name.";
    };
    # The one spelling of where every run's receipt lands: the collector writes it, the health
    # publisher reads its age (modules/health-publisher.nix) — never a path typed in two scripts.
    receipt = lib.mkOption {
      type = lib.types.str;
      readOnly = true;
      default = "/var/lib/forge-gate-nix-gc/receipt.json";
      description = "The collector's receipt, inside its StateDirectory; read by the health publisher.";
    };
  };

  config = {
    # The volume, created non-empty before the runner takes a job. A plain oneshot, so every
    # switch re-runs it (idempotent: create is a no-op on an existing volume, mkdir -p too).
    systemd.services.forge-gate-nix-volume = {
      description = "forge gate /nix cache volume: exists and is non-empty (never image-seeded)";
      wantedBy = [ "multi-user.target" ];
      after = [ "docker.service" "manamesh-ci-images.service" ];
      requires = [ "docker.service" ];
      wants = [ "manamesh-ci-images.service" ];
      before = [ "gitlab-runner.service" ];
      serviceConfig = {
        Type = "oneshot";
        ExecStart = lib.getExe mkVolume;
      };
    };
    systemd.services.gitlab-runner.wants = [ "forge-gate-nix-volume.service" ];

    systemd.services.forge-gate-nix-gc = {
      description = "forge gate /nix cache: keep the newest pipeline roots, nix-collect-garbage in the volume";
      after = [ "docker.service" "estate-gc.service" ];
      requires = [ "docker.service" ];
      serviceConfig = {
        Type = "oneshot";
        StateDirectory = lib.removePrefix "/var/lib/" (dirOf cfg.receipt); # the receipt's own folder
        ExecStart = lib.getExe gc;
        # Yields to a live gate build the way the store GC does.
        CPUWeight = 30;
        IOSchedulingClass = "idle";
      };
    };

    systemd.timers.forge-gate-nix-gc = {
      description = "Weekly forge gate cache collection (the estate GC's clock, ADR-0079)";
      wantedBy = [ "timers.target" ];
      timerConfig = {
        OnCalendar = "Mon 02:30";
        Persistent = true;
        AccuracySec = "1min";
      };
    };
  };
}
