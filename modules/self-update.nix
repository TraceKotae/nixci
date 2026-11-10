{ config, estate-lib, ... }:
# Unattended GitOps self-update — estate-lib's self-update.nix (manamesh ADR-0096), which this file was
# until forgebee took the same one (manamesh [[forgebee-updates-itself]]); the tick, the stage, the press's
# note and the poke are documented there. What stays here is what only nixci can say.
#
# Origin is msa2's GitLab since 2026-08-08 (manamesh ADR-0070 §4 as revised, the forge-nixci-repo task):
# this box runs every OTHER architecture repo's gate, so its own config is hosted AND gated by msa2 — the
# one deliberate exception to nixci-gates-all (a runner must never gate its own fix). The admin surface is
# "what's on main", behind msa2's untagged manamesh-ci lane (.gitlab-ci.yml here).
#
# The pull credential is a read-only project DEPLOY TOKEN over HTTPS on the mesh — the gitlab peer's only
# mesh surface is :443, git-over-SSH does not exist there. Token minted on manamesh/nixci (read_repository,
# no expiry — manamesh app/gitlab/README.md's DB-side table); username + secret in secrets/gitlab.yaml.
# Deploy tokens bypass user authorizations (proven at the wallpi move), so this pull is immune to the
# GitLab-19 membership quirks.
#
# A switch may restart the runner services mid-job and fail that CI run — accepted: config/lock changes
# land rarely, and a failed run is a manual re-run. A switch never changes the running kernel: at the end
# of each tick modules/kernel-reboot.nix boots an installed one, with one try at it, when no job is running
# (`afterTick` below). A press merge only stages (manamesh ADR-0101), and the press reboots this box right
# after msa2 through its lane (modules/press-lane.nix), which reads the state the tick writes.
{
  imports = [ "${estate-lib}/self-update.nix" ];

  # Read-only deploy token on manamesh/nixci — pull-only by construction: a compromised box cannot alter
  # its own (or anyone's) config, mirroring the nixsurfer guardrail. Two values because deploy-token auth is
  # username+secret. Its own sops FILE so the flip was a pure encrypt (no YubiKey); the dead GitHub deploy
  # key's ciphertext stays in secrets/nixci.yaml until an attended edit sweeps it.
  sops.secrets.self-update-token-user.sopsFile = ../secrets/gitlab.yaml;
  sops.secrets.self-update-token.sopsFile = ../secrets/gitlab.yaml;

  manamesh.selfUpdate = {
    enable = true;
    repoUrl = "https://gitlab.manamesh.org/manamesh/nixci.git";
    repoDir = "/var/lib/nixci/repo";
    # What the press reads through its lane: the lane's own option, so the two cannot name different places.
    inherit (config.manamesh.rebootTrigger) stateDir;
    # The source a press takes away (its backups stop msa2's GitLab, then msa2 reboots): a tick inside that
    # absence defers on the press's note instead of failing (estate-lib's press-note.nix).
    probeUrl = "https://gitlab.manamesh.org/";
    tokenUserFile = config.sops.secrets.self-update-token-user.path;
    tokenFile = config.sops.secrets.self-update-token.path;
    # Phase-locked behind the estate cache builder (manamesh ADR-0060): checking at :14/15 means a new rev
    # is usually already served from the cache — the "wait for msa2" guarantee by pure timing, with ZERO
    # coupling (cache cold or down ⇒ plain local build).
    onCalendar = "*:14/15 UTC";
    afterTick = ''

      # Every tick whose fetch passed, a no-op's too: a reboot deferred behind a running job is
      # retried here (modules/kernel-reboot.nix). Started and waited for, so no tick and no switch
      # overlaps it. That unit's failure is its own: a failed unit hosts_nixci counts.
      systemctl start nixci-kernel-reboot.service \
        || echo "nixci-kernel-reboot did not finish cleanly: its journal says why (a reboot it started also lands here)"
    '';
  };
}
