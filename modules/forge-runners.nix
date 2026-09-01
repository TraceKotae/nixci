{ config, lib, pkgs, nixpkgs-unstable, ... }:
# The GitLab gate runners — manamesh ADR-0070 §5 as revised 2026-08-08: nixci is the
# estate's ONE architecture gate box, running two runner entries against two instances:
#
#   forge-gate   -> forge.manamesh.org    instance runner: every architecture repo
#                                         hosted on the forge
#   forgepi-gate -> gitlab.manamesh.org   project runner: manamesh/forgepi, the one
#                                         architecture repo living beside msa2's
#                                         workloads
#
# EXECUTOR: docker, never shell — Daniel 2026-08-08: no unbounded shell execution in
# CI. A shell job would run with this box's ambient reach (LAN position, mesh identity,
# state shared across jobs); a docker job gets a throwaway filesystem and a bounded
# network (MANAMESH-LAN below). Jobs get NO docker socket — the runner service holds it
# to spawn containers, nothing mounts it inward. That was deliberately TIGHTER than the
# Actions slots, which handed the socket to every job; those are gone as of 2026-08-10
# (manamesh nixci-github-runner-retire), so this is now simply the posture of the box.
#
# NIX WITHOUT SHELL — and without the host store. Jobs run PLAIN nix inside the
# digest-pinned image with a per-job ephemeral store: the exact shape forgepi's gate
# has run proven on msa2's untagged lane (its .gitlab-ci.yml header holds the record).
# An eval-only gate pays ~tens of MB of flake-input source fetches per run and builds
# no closures — the cost msa2's lane already pays happily. Deliberately NO
# /nix/store:ro mount and NO nix-daemon socket (the first draft carried both, caught
# pre-merge-of-any-job): a bind-mounted host store SHADOWS the image's own /nix/store,
# where a nix image keeps every binary it has — total breakage — and the daemon socket
# would make container uid 0 a TRUSTED nix client (store-poisoning surface). No mount,
# no trust question: this runner's jobs cannot touch the host store at all.
#
# THE CHILD-7 REVISIT, DECIDED (Daniel, 2026-08-08, with the manamesh gate port):
# forge-gate gains a PERSISTENT /nix volume (pin-keyed, below). The manamesh gate
# BUILDS every host toplevel, and on a per-job ephemeral store each of the hundreds
# of runs ahead would re-substitute the full closure union (~5 GB) from
# cache.nixos.org — a structural cost, not a measurement question. The volume makes
# runs delta-only: the same economics as the Actions lane's warm host store, without
# reintroducing the daemon socket. forgepi-gate and every other eval-only job stay
# ephemeral — the paragraph above remains their record. The OTHER knob once named
# here — substitution from the estate nixcache (containers NAT as this host, which
# srv_acc_nixcache already covers — an extra_hosts pin away) — is deliberately NOT
# taken: with a warm volume the residual delta traffic is small, and ADR-0060 keeps
# that cache out of load-bearing paths.
#
# Registration is the auth-token flow: tags/untagged/protected live on the runner
# RECORD (minted in the UI: tag `nix`, untagged off, protected off); the sops env
# files carry CI_SERVER_URL + CI_SERVER_TOKEN. Tokens rotate by re-mint + sops edit +
# merge.
let
  # The default job image (jobs may pin their own, within allowed_images below).
  # Multi-arch index digest, resolved from Docker Hub 2026-08-08 — the same pin
  # forgepi's .gitlab-ci.yml carries. Store is per-job ephemeral, so no host/daemon
  # version coupling exists; bump opportunistically.
  gateImage = "docker.io/nixos/nix:2.35.2@sha256:7a007c766426c1877758ddc5cb87a965ac131fc78c582ce0083d922d51ae945c";

  # forge-gate's persistent store volume — the child-7 decision (header). A NAMED
  # volume, never a host bind path: docker seeds a named volume from the image's own
  # /nix on first use, where an empty bind mount at /nix would SHADOW it — the same
  # breakage class the store-mount paragraph above records, from the other side. The
  # name is DERIVED from the gateImage pin because /nix/var/nix/profiles lives INSIDE
  # the volume: unkeyed, a pin bump would keep running the PREVIOUS nix out of the
  # volume — silently, the digest no longer meaning what it says. Keyed, a bump
  # starts a fresh volume: one cold seed run, and the orphaned old volume is
  # `docker volume rm` fodder on the box. That reset is also the GC policy
  # (upstream nix releases ~6-weekly; expect ~10-25 GB between resets on the 512 GB
  # root — wipe any time, the cost is one cold run). Trust note, eyes open: gate
  # jobs can now write store state that later jobs REUSE — plain nix, no daemon
  # verification. Accepted inside ADR-0057's trust domain (what reaches the gate is
  # our own commits and bot bumps; the socket stays out either way). Concurrent
  # jobs share the store safely — nix's local store takes its own big-lock +
  # per-path locks across processes; contention slows, never corrupts.
  gateImageVersion = lib.head (lib.splitString "@" (lib.elemAt (lib.splitString ":" gateImage) 1));
  gateNixVolume = "forge-gate-nix-${gateImageVersion}";

  mkGate = envSecret: {
    authenticationTokenConfigFile = config.sops.secrets.${envSecret}.path;
    executor = "docker";
    dockerImage = gateImage;
    # A repo's .gitlab-ci.yml cannot pull arbitrary images onto this runner: NAMED
    # repos only, both spellings each — allowed_images matches the job's literal image
    # STRING, and forgepi's gate writes it registry-less; the digest pin lives in each
    # repo's CI file per ADR-0010. The "loosened deliberately, never by accident"
    # clause fired 2026-08-08 (manamesh forge-manamesh-gate port decisions, Daniel):
    # kestra/kestra carries the flow-validation gate (job-in-image — its pin is
    # lockstep-asserted against app/kestra/compose.yaml by the job itself). The
    # renovate/renovate entries left 2026-08-22 with the pair lane's deletion (bots
    # retired 2026-08-18, ADR-0073 — manamesh [[update-one-press]]'s remnant sweep):
    # a fence narrows back when its venue dies. Still no socket, same egress
    # deny — the fence names image repos, never "any image".
    dockerAllowedImages = [
      "nixos/nix*"
      "docker.io/nixos/nix*"
      "kestra/kestra*"
      "docker.io/kestra/kestra*"
    ];
    # Job containers ride dockerd's pinned PUBLIC resolvers (configuration.nix), so the
    # two mesh names are pinned here — sidecar peer IPs from `getent hosts` on this box,
    # 2026-08-08. A pod re-enrollment changes them: clones start failing loudly; update
    # the pins (same class as obsidianai's extra_hosts in manamesh).
    dockerExtraHosts = [
      "forge.manamesh.org:100.94.117.57"
      "gitlab.manamesh.org:100.94.197.53"
    ];
    dockerDisableCache = true; # hermetic jobs — no cache volumes shared between runs
    dockerPullPolicy = "if-not-present"; # digest-pinned; no per-job registry round-trip
    # limit is the knob that actually binds — measured 2026-08-13 (manamesh
    # nixci-runner-concurrency): with concurrent=4 live for two days, the daemon never
    # held more than 2 forge jobs because THIS cap sat at 2; every multi-minute gate
    # wait traced to both slots busy (one flake-check + one other). Match the global
    # ceiling so `concurrent` alone governs.
    limit = 5;
    # Per-job memory ceiling (Daniel's 3g, 2026-08-13; RAISED to 5g 2026-09-01 with a
    # measurement, exactly as the previous sizing prescribed). The heavier job class
    # arrived: manamesh's flake-check now BUILDS craig's store image pre-merge
    # (manamesh !556, [[service-shape-migrate-craig]] — the estate's first in-gate
    # node-monorepo build), and its `next build` step peaks at 1.53 GiB as ONE process
    # (`time -v`, 2026-09-01) on top of the job's ~1.9 GiB warm eval baseline —
    # ~3.5 GiB summed demand; the 3g cap killed it at 137, red and re-runnable, as
    # designed. 5g holds ~1.4 GiB of headroom over the new class (the old sizing's
    # ratio). Eyes open on the arithmetic, updated: 5 x 5g = 25g far EXCEEDS the
    # ~14 GiB available — caps are limits, not reservations; measured co-occurrence of
    # heavy checks is <=2 (2 x 5g fits), and zram (7.7g) + systemd-oomd back the tail.
    # A job that hits the cap OOMs visibly in its trace; raise deliberately, with a
    # measurement — this line's own history is the procedure.
    registrationFlags = [ "--docker-memory 5g" ];
  };
in
{
  sops.secrets.forge-runner-env = {
    sopsFile = ../secrets/forge-runners.yaml;
  };
  sops.secrets.forgepi-runner-env = {
    sopsFile = ../secrets/forge-runners.yaml;
  };

  services.gitlab-runner = {
    enable = true;
    # The daemon from UNSTABLE, deliberately (manamesh ADR-0071): this one binary gates
    # both 19.x GitLab servers, and stable's ceiling is 18.11.3 — a full major behind,
    # outside GitLab's "runner major.minor should stay in sync" window (measured
    # 2026-08-10: nixos-26.05 = 18.11.3, unstable = 19.1.1). Unstable trails upstream by
    # about a minor, which is inside it. The version moves when flake.lock moves — the
    # estate press's resolve moves it (manamesh [[update-one-press]]; it replaced the
    # Renovate lock-maintenance lane, retired 2026-08-18) — and the skew watcher on
    # msa2 is the signal if it falls behind
    # again; a broken runner still cannot block its own fix (this repo gates on msa2's
    # lane). If unstable proves unreliable, pivot to a pinned package then (ADR-0071).
    package = nixpkgs-unstable.legacyPackages.${pkgs.stdenv.hostPlatform.system}.gitlab-runner;
    # FIVE, Daniel's sizing (2026-08-13, manamesh nixci-runner-concurrency — bot-era
    # arithmetic: three concurrent bot MRs x one gate each + the renovate job + one
    # spare; kept unchanged at the bots' 2026-08-18 retirement — the press gates at
    # most two MRs here concurrently, well inside it). The previous paragraph here reasoned about
    # an eight-wide lint fan-out — STALE since 2026-08-11: the manamesh gate is FULLY
    # SERIAL now (one job per stage, ci/forge-gate.yml header), so a pipeline is a
    # stream of 3-20 s jobs plus one flake-check, and what queued waves was never this
    # global ceiling but mkGate's per-runner `limit` (see its comment). Measured before
    # raising (2026-08-13, 4-day journal + 4 h of 30 s sampling): warm flake-check
    # ~330-360 s at ~1.9 GiB peak nix RSS, box floor 11.8 GiB MemAvailable / zero swap /
    # PSI-mem 0.32 max with three jobs live. 5 x 1.9 GiB ~= 9.5 GiB worst alignment on
    # 15 GiB — and the per-job 3g cap in mkGate bounds the blast of anything heavier.
    # One core fewer than slots is fine on substitution-bound work (overlapping heavy
    # checks showed NO duration inflation vs solo). PSI and the job-queue wait stay the
    # witnesses if that stops being true; raise then, with a measurement, the way this
    # line got its 4 and now its 5.
    settings.concurrent = 5;
    services = {
      # The one non-ephemeral entry (header: the child-7 decision). dockerDisableCache
      # still kills the runner's IMPLICIT cache volumes; this explicit /nix volume is
      # the single deliberate exception to "no state between runs" on this box.
      forge-gate = mkGate "forge-runner-env" // {
        dockerVolumes = [ "${gateNixVolume}:/nix" ];
      };
      forgepi-gate = mkGate "forgepi-runner-env";
    };
  };

  # The module defaults the unit to reloadIfChanged = true, and reload OUTRANKS restart
  # in switch-to-configuration — so a PACKAGE bump only SIGHUPs the old process, which
  # re-reads config.toml and keeps running the old binary forever (measured 2026-08-11:
  # the 18.11.3->19.1.1 switch left the daemon on the 18.11.3 store path with zero
  # activation output; only /proc/<pid>/exe told the truth). Reload semantics trade the
  # correctness of the one thing this box exists to run for not interrupting jobs the
  # README already declares interruptible ("accepted, re-run them"). Restart-on-change
  # matches the documented intent — and merging this very line delivers the pending
  # restart, since it changes the unit file.
  systemd.services.gitlab-runner.reloadIfChanged = lib.mkForce false;

  # manamesh ADR-0068, ported (hosts/msa2/container-egress.nix is the original, its
  # header the full reasoning): container-originated traffic gets NO path into private
  # address space — not the LAN this box sits on, not a 10/8 that does not exist yet.
  # This was latently true of the EXISTING containers here too (Renovate, kestra
  # validate — both WAN-only); the runner jobs make the boundary load-bearing, so the
  # class gets fixed while we are here. Mesh CGNAT (100.64/10) and WAN stay open —
  # that is exactly the pod rule: the internet, plus what NetBird grants.
  # 172.16/12 (the pool itself) is deliberately absent: same-bridge traffic traverses
  # FORWARD, and denying it would cut job containers off their own bridge.
  systemd.services.manamesh-container-egress = {
    description = "Deny container-originated traffic to private address space (manamesh ADR-0068, ported)";
    after = [ "docker.service" ];
    requires = [ "docker.service" ];
    wantedBy = [ "multi-user.target" ];
    # DOCKER-USER is created by dockerd, and dockerd recreates it on restart — re-run
    # whenever docker does, not just at boot.
    partOf = [ "docker.service" ];
    serviceConfig = {
      Type = "oneshot";
      RemainAfterExit = true;
    };
    path = [ pkgs.iptables ];
    script = ''
      set -eu

      # Build (or rebuild) our chain from scratch — idempotent by construction.
      iptables -N MANAMESH-LAN 2>/dev/null || iptables -F MANAMESH-LAN

      for space in 192.168.0.0/16 10.0.0.0/8; do
        iptables -A MANAMESH-LAN -s 172.16.0.0/12 -d "$space" \
          -m limit --limit 6/hour --limit-burst 3 \
          -m comment --comment "manamesh: sampled record of a denied reach" \
          -j LOG --log-prefix "manamesh-lan-deny: " --log-level 4
        iptables -A MANAMESH-LAN -s 172.16.0.0/12 -d "$space" \
          -m comment --comment "manamesh: private space off-limits to containers" -j DROP
      done

      # "docker.service is active" and "dockerd has written its chains" are not the
      # same instant — create DOCKER-USER tolerantly rather than bet on it (msa2
      # lesson: under `set -e` a missing chain fails the unit, and a failed activation
      # can quarantine a deploy). dockerd is equally tolerant of finding it present.
      iptables -N DOCKER-USER 2>/dev/null || true

      # Hook in exactly once, at the top; -C is the idempotence test.
      iptables -C DOCKER-USER -j MANAMESH-LAN 2>/dev/null \
        || iptables -I DOCKER-USER 1 -j MANAMESH-LAN
    '';
    # Unhooking on stop keeps a `systemctl stop` honest and a rollback clean.
    preStop = ''
      iptables -D DOCKER-USER -j MANAMESH-LAN 2>/dev/null || true
      iptables -F MANAMESH-LAN 2>/dev/null || true
      iptables -X MANAMESH-LAN 2>/dev/null || true
    '';
  };
}
