{ config, pkgs, ... }:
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
# to spawn containers, nothing mounts it inward. That is deliberately TIGHTER than the
# Actions slots (ci-runner.nix), which hand the socket to every job; those retire at
# the manamesh cutover.
#
# NIX WITHOUT SHELL: jobs run in a digest-pinned nix image with the host store mounted
# READ-ONLY plus the nix-daemon socket; NIX_REMOTE=daemon. Eval runs in the container,
# builds run host-side inside nix's own build sandbox against the warm store — the
# nixcache substituters (configuration.nix) apply daemon-side, untouched. The image
# version tracks the HOST nix (2.34.8) so client/daemon protocol never skews; bump the
# pin when the host nix moves.
#
# KNOWN LIMIT, to MEASURE at Done-means rather than assume (forge-runners task in
# manamesh): without userns, uid 0 inside a job container is uid 0 on the daemon
# socket, which nix treats as trusted. If measurement confirms it, the bound tightens
# in a follow-up (non-root job user or userns) — recorded in the task log either way.
#
# Registration is the auth-token flow: tags/untagged/protected live on the runner
# RECORD (minted in the UI: tag `nix`, untagged off, protected off); the sops env
# files carry CI_SERVER_URL + CI_SERVER_TOKEN. Tokens rotate by re-mint + sops edit +
# merge.
let
  # Multi-arch index digest, resolved from Docker Hub 2026-08-08; version matches the
  # host daemon exactly (see header). Grep for "2.34" when bumping the host.
  gateImage = "docker.io/nixos/nix:2.34.8@sha256:1a711b619c8a713eff32c3f8d8781b3b4d0130cb91c0a57f67e87abfeeb90b01";

  mkGate = envSecret: {
    authenticationTokenConfigFile = config.sops.secrets.${envSecret}.path;
    executor = "docker";
    dockerImage = gateImage;
    # A repo's .gitlab-ci.yml cannot pull anything else onto this runner: gate jobs run
    # our image or they do not run here. Loosened deliberately if a docker-class lane
    # (Renovate, manamesh child 9) ever lands on this runner — never by accident.
    dockerAllowedImages = [ gateImage ];
    dockerVolumes = [
      "/nix/store:/nix/store:ro"
      "/nix/var/nix/daemon-socket:/nix/var/nix/daemon-socket"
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
    environmentVariables = {
      NIX_REMOTE = "daemon";
    };
    limit = 2;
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
    # Transition sizing: 2 concurrent GitLab jobs BESIDE the four Actions slots
    # (ci-runner.nix) — six potential jobs x ~2 GiB measured peak fits 15 GiB with the
    # zram floor. Raise toward 4-5 when the Actions slots retire at the manamesh
    # cutover, not before.
    settings.concurrent = 2;
    services = {
      forge-gate = mkGate "forge-runner-env";
      forgepi-gate = mkGate "forgepi-runner-env";
    };
  };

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
