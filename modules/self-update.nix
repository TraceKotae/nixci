{ config, pkgs, lib, ... }:
# Unattended GitOps self-update — the headless replacement for nixsurfer's
# login-consent engine (nobody ever logs in here, and the estate's CI gate must not
# go stale). Every 10 minutes: pull this repo's main over a READ-ONLY deploy key,
# and `nixos-rebuild switch` if HEAD moved. The admin surface is "what's on main"
# — renovate automerges flake.lock bumps behind the CLOUD flake-check gate
# (deliberately not this box: a broken runner must not gate its own fix).
#
# A switch may restart the runner service mid-job and fail that CI run — accepted:
# config/lock changes land ~weekly (Friday evening), and a failed run is a manual
# re-run. Rollback = previous generation (a failed switch keeps the old one; a
# non-booting kernel falls back via the systemd-boot menu).
let
  repoDir = "/var/lib/nixci/repo";
  update = pkgs.writeShellApplication {
    name = "nixci-self-update";
    runtimeInputs = [ pkgs.git pkgs.openssh pkgs.jq pkgs.nixos-rebuild pkgs.nix ];
    text = ''
      # nixos-version is a system-profile script, not a package binary — and
      # writeShellApplication sandboxes PATH to runtimeInputs (caught live on the
      # first boot's run, 2026-07-28: status=127). The system profile appended
      # LAST so the pinned inputs always win.
      export PATH="$PATH:/run/current-system/sw/bin"
      export GIT_SSH_COMMAND="ssh -i ${config.sops.secrets.nixci-deploy-key.path} -o IdentitiesOnly=yes -o StrictHostKeyChecking=accept-new"
      if [ ! -d ${repoDir}/.git ]; then
        install -d -m 700 "$(dirname ${repoDir})"
        git clone git@github.com:TraceKotae/nixci.git ${repoDir}
      fi
      git -C ${repoDir} fetch origin main
      git -C ${repoDir} reset --hard origin/main

      target=$(git -C ${repoDir} rev-parse HEAD)
      current=$(nixos-version --json | jq -r '.configurationRevision // "unknown"')
      if [ "$target" = "$current" ]; then
        exit 0
      fi

      echo "switching to $target (running: $current)"
      nixos-rebuild switch --flake ${repoDir}#nixci
    '';
  };
in
{
  # Read-only deploy key on TraceKotae/nixci — pull-only by construction: a
  # compromised box cannot alter its own (or anyone's) config, mirroring the
  # nixsurfer guardrail.
  sops.secrets.nixci-deploy-key = { };

  systemd.services.nixci-self-update = {
    description = "nixci self-update: pull main + nixos-rebuild switch on new rev";
    serviceConfig = {
      Type = "oneshot";
      ExecStart = lib.getExe update;
    };
  };

  systemd.timers.nixci-self-update = {
    wantedBy = [ "timers.target" ];
    timerConfig = {
      OnBootSec = "2min"; # fast first converge after a (re)boot
      # Phase-locked behind the estate cache builder (manamesh ADR-0060): msa2's
      # nixcache-build ticks at :07/15 UTC and pre-builds this repo's merged tip in
      # ~1 min, so checking at :14/15 means a new rev is virtually always already
      # served from the cache — the "wait for msa2" guarantee by pure timing, with
      # ZERO coupling (cache cold or down ⇒ plain local build, exactly as before).
      # Replaces the free-phase OnUnitActiveSec=10min + RandomizedDelaySec, which
      # raced the builder by design on merge Fridays. Effective cadence stays ~15 min.
      OnCalendar = "*:14/15 UTC";
      Persistent = true;
    };
  };
}
