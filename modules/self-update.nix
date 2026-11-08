{ config, pkgs, lib, estate-lib, ... }:
# Unattended GitOps self-update — origin is msa2's GitLab since 2026-08-08 (manamesh
# ADR-0070 §4 as revised, the forge-nixci-repo task): this box runs every OTHER
# architecture repo's gate, so its own config is hosted AND gated by msa2 — the one
# deliberate exception to nixci-gates-all (a runner must never gate its own fix).
# Every 15 minutes: pull this repo's main and `nixos-rebuild switch` if HEAD moved.
# The admin surface is "what's on main", behind msa2's untagged manamesh-ci lane
# (.gitlab-ci.yml here) — the structural replacement for ADR-0057 §5's ubuntu-latest
# cloud lane.
#
# The pull credential is a read-only project DEPLOY TOKEN over HTTPS on the mesh
# (the manamesh:hosts/msa2/gitlab-mirror.nix credential-helper idiom — the forgepi/
# wallpi self-update shape): the gitlab peer's only mesh surface is :443, git-over-
# SSH does not exist there. Token minted on manamesh/nixci (read_repository, no
# expiry — app/gitlab/README.md's DB-side table); username + secret live in
# secrets/gitlab.yaml. Deploy tokens bypass user authorizations (proven at the
# wallpi move), so this pull is immune to the GitLab-19 membership quirks.
#
# ⭐ A PRESS TAKES THIS ORIGIN AWAY, AND SAYS SO. The estate's press stops msa2's GitLab for its
# backups and then reboots msa2 — about 14 minutes — and a tick inside that window failed this unit,
# so hosts_nixci went red and paged on every press since 2026-08-26 and the press's last wait for
# green held on it ([[forgepi-self-update-round-retry]]). The fetch is estate-lib's press-note.nix
# now: 5 tries 30 s apart (a blip, GitLab's own short stops), and when every try fails, a DEFER —
# exit 0, the next tick tries again — only while gitlab.manamesh.org does not answer and the note the
# press left on this repo's `press-note/away` branch, fetched on an earlier tick, still holds. Any
# other failure fails the unit by name, as before: this unit's quick red is the one alarm for a box
# cut off from a source that is fine (Daniel, 2026-11-04: tell the units a press is running).
#
# A switch may restart the runner services mid-job and fail that CI run — accepted:
# config/lock changes land rarely, and a failed run is a manual re-run. Rollback =
# previous generation (a failed switch keeps the old one). A switch never changes the
# running kernel: at the end of each tick modules/kernel-reboot.nix boots an installed
# one, with one try at it, when no job is running.
#
# ⭐ A PRESS MERGE ONLY STAGES (manamesh ADR-0101, [[press-one-order]]). The press reboots every box in
# one order, nixci right after msa2, and nothing may go live before the press's backups: its squash
# message carries the stage marker (estate-lib's press-note.nix `stageMarker`). When the marker is
# anywhere in what a tick brings — the whole running..target range, so a commit landing on top of a
# press merge cannot take it live — the tick builds the system and sets it for the next boot
# (`nixos-rebuild boot`), activating nothing, and writes `staged` and `staged_top` under
# /var/lib/nixci/state, which the press reads through its lane (modules/press-lane.nix). Until the
# press's reboot, every tick sees the stage and stops before anything else — the kernel reboot too,
# which would reboot this box out of the press's order. Booted into it, the tick is running main's tip
# again: `applied` says so and the stage's files go. A landing without the marker switches, as ever.
let
  repoDir = "/var/lib/nixci/repo";
  # What the press reads through its lane: the lane's own option, so the two cannot name different places.
  inherit (config.manamesh.rebootTrigger) stateDir;
  repoUrl = "https://gitlab.manamesh.org/manamesh/nixci.git";
  # The press's note and the fetch that reads it, built with their check (estate-lib, ADR-0096).
  pressNote = import "${estate-lib}/press-note.nix" { inherit pkgs; };
  update = pkgs.writeShellApplication {
    name = "nixci-self-update";
    runtimeInputs = [ pkgs.git pkgs.jq pkgs.nixos-rebuild pkgs.nix config.systemd.package pkgs.coreutils pkgs.gnugrep pressNote ];
    text = ''
      # nixos-version is a system-profile script, not a package binary — and
      # writeShellApplication sandboxes PATH to runtimeInputs (caught live on the
      # first boot's run, 2026-07-28: status=127). The system profile appended
      # LAST so the pinned inputs always win.
      export PATH="$PATH:/run/current-system/sw/bin"
      # Lazy credential helper (the gitlab-mirror.nix idiom): git runs it and reads
      # stdout, so the token stays out of argv and the environment — only the
      # secret PATHS appear in the process list. Passed per-invocation with -c: the
      # helper must never land in the on-disk git config, where it would outlive
      # the secret.
      # shellcheck disable=SC2016 # the single quotes are the point: git expands $(cat …) lazily, this shell must not
      helper='!f() { echo "username=$(cat ${config.sops.secrets.self-update-token-user.path})"; echo "password=$(cat ${config.sops.secrets.self-update-token.path})"; }; f'
      if [ ! -d ${repoDir}/.git ]; then
        install -d -m 700 "$(dirname ${repoDir})"
        git -c credential.helper="$helper" clone ${repoUrl} ${repoDir}
      fi
      # Migration + drift guard (the wallpi flip lesson): the live clone predates
      # the forge move and its origin still points at github.com — assert the
      # declared origin every tick, so this unit's config is the only truth.
      git -C ${repoDir} remote set-url origin ${repoUrl}
      # Three verdicts (estate-lib's press-note.nix): 0 fetched; 75 the origin is away and the
      # press said so — this tick ends clean and the next one tries again; anything else failed,
      # said by name above, and fails the unit as it always did.
      rc=0
      press-note-fetch ${repoDir} https://gitlab.manamesh.org/ -c credential.helper="$helper" || rc=$?
      case $rc in
        0) ;;
        75) exit 0 ;;
        *) exit "$rc" ;;
      esac
      git -C ${repoDir} reset --hard origin/main

      target=$(git -C ${repoDir} rev-parse HEAD)
      current=$(nixos-version --json | jq -r '.configurationRevision // "unknown"')
      install -d -m 755 ${stateDir}

      # A stage the press has not rebooted into yet: nothing goes live, and nothing reboots out of the
      # press's order. A state file that exists and cannot be read is no stage and no "none" either.
      staged=""
      staged_top=""
      if [ -e ${stateDir}/staged ]; then staged=$(cat ${stateDir}/staged) || staged=unread; fi
      if [ -e ${stateDir}/staged_top ]; then staged_top=$(cat ${stateDir}/staged_top) || staged_top=unread; fi
      if [ "$staged" = unread ] || [ "$staged_top" = unread ]; then
        echo "the stage's files under ${stateDir} could not be read — nothing done this tick"
        exit 1
      fi
      booted=$(readlink -e /run/booted-system) || booted=unread
      if [ -n "$staged" ] && [ "$staged" = "$target" ] && [ "$booted" != "$staged_top" ]; then
        echo "staged $target, waiting for the press's reboot (running: $current)"
        exit 0
      fi

      if [ "$target" != "$current" ]; then
        # The whole range this tick brings, so a commit on top of a press merge cannot take it live.
        if [ "$current" != unknown ] && git -C ${repoDir} merge-base --is-ancestor "$current" "$target"; then
          msgs=$(git -C ${repoDir} log --format=%B "$current..$target") || msgs=unread
        else
          msgs=$(git -C ${repoDir} log --format=%B -1 "$target") || msgs=unread
        fi
        if [ "$msgs" = unread ]; then
          echo "the messages of $current..$target could not be read, so the press's marker could not be looked for — nothing done this tick"
          exit 1
        fi
        if grep -qFx -- '${pressNote.stageMarker}' <<< "$msgs"; then
          echo "staging $target for the press's reboot (running: $current): the press's marker is in this landing"
          nixos-rebuild boot --flake ${repoDir}#nixci
          if ! top=$(readlink -e /nix/var/nix/profiles/system); then
            echo "staged $target, but the system profile could not be read: the press cannot be told what to boot"
            exit 1
          fi
          printf '%s\n' "$target" > ${stateDir}/staged
          printf '%s\n' "$top" > ${stateDir}/staged_top
          echo "staged $target as $top — the press's reboot activates it"
          exit 0
        fi
        echo "switching to $target (running: $current)"
        nixos-rebuild switch --flake ${repoDir}#nixci
      fi
      # Running main's tip: the landing is applied, and a stage it came from is done.
      printf '%s\n' "$target" > ${stateDir}/applied
      rm -f ${stateDir}/staged ${stateDir}/staged_top

      # Every tick whose fetch passed, a no-op's too: a reboot deferred behind a running job is
      # retried here (modules/kernel-reboot.nix). Started and waited for, so no tick and no switch
      # overlaps it. That unit's failure is its own: a failed unit hosts_nixci counts.
      systemctl start nixci-kernel-reboot.service \
        || echo "nixci-kernel-reboot did not finish cleanly: its journal says why (a reboot it started also lands here)"
    '';
  };
in
{
  # Read-only deploy token on manamesh/nixci — pull-only by construction: a
  # compromised box cannot alter its own (or anyone's) config, mirroring the
  # nixsurfer guardrail. Two values because deploy-token auth is username+secret
  # (the forgepi shape). Its own sops FILE so the flip was a pure encrypt (no
  # YubiKey); the dead GitHub deploy key's ciphertext stays in secrets/nixci.yaml
  # until an attended edit sweeps it (revoking the key itself is manamesh's
  # forge-cut-github).
  sops.secrets.self-update-token-user.sopsFile = ../secrets/gitlab.yaml;
  sops.secrets.self-update-token.sopsFile = ../secrets/gitlab.yaml;

  systemd.services.nixci-self-update = {
    description = "nixci self-update: pull main + nixos-rebuild switch on new rev";
    # NEVER let the switch this unit runs stop the unit itself (manamesh's
    # deploy-pull lesson, learned here the hard way 2026-08-19): a landing that
    # moves the nixpkgs rev rehashes this unit's closure, so switch-to-configuration
    # put nixci-self-update in its OWN stop list — the stop killed nixos-rebuild
    # mid-switch, the transient switch-to-configuration process died (status=1)
    # between the stop and start phases, and NetworkManager stayed DOWN until a
    # power cycle (~55 min off the mesh, forge gates paused estate-wide). With
    # restartIfChanged=false the running unit is left alone; the next timer tick
    # simply executes the new definition.
    restartIfChanged = false;
    # First act is `git fetch` against gitlab.manamesh.org over the MESH — that
    # needs netbird's rewritten resolv.conf answering, not just the network (the
    # forgepi ordering lesson: with Persistent=true a missed overnight elapse fires
    # seconds into boot and dies on name resolution, status 128, leaving the unit
    # `failed` until the 2-min OnBootSec retry cleans up). GitHub never needed
    # this — a public name resolved before the mesh came up.
    after = [ "network-online.target" "netbird-mesh.service" ];
    wants = [ "network-online.target" ];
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
      # ~1 min — from the SAME GitLab origin since the move — so checking at :14/15
      # means a new rev is virtually always already served from the cache — the
      # "wait for msa2" guarantee by pure timing, with ZERO coupling (cache cold or
      # down ⇒ plain local build, exactly as before).
      OnCalendar = "*:14/15 UTC";
      Persistent = true;
    };
  };
}
