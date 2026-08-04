# modules/health-publisher.nix — push nixci's health to Gatus on the Pi (manamesh ADR-0033,
# Increment 3; the msa2 `hosts/msa2/health-publisher.nix` pattern, ported).
#
# WHY THIS EXISTS. nixci is the estate's ONLY CI runner (manamesh ADR-0057, "every manamesh
# workflow runs on nixci" — msa2's gate runner is drained). Nothing watched it. A dead nixci
# does not announce itself: it looks like *quiet PR checks*, which is indistinguishable from
# "nobody opened a PR today". Meanwhile the merge gate — the estate's safety boundary — is
# simply not running, and the break-glass path (`flake-check.yml -f runner=ubuntu-latest`)
# has never been exercised. The failure is silent and it stops all shipping.
#
# THE SHAPE: a dead-man's switch, which is the estate idiom. The host computes what only IT
# can see and POSTs success|failure to Gatus's external endpoint `hosts_nixci`; the Pi only
# receives (it has no hosts:22 and cannot run these checks itself — the ADR-0033 role split).
# Two independent failure classes are covered:
#
#   success=false push  -> a problem this box can see (disk, failed units, no runner)
#   missed heartbeat    -> the box is down, or this publisher is wedged
#
# A failed push (Pi unreachable, mesh down) is deliberately swallowed below, because the
# heartbeat already catches exactly that — the same reasoning as msa2's publisher.
#
# ⭐⭐ WHY THE PREDICATE ASKS GITHUB, AND NOT JUST systemd. The naive port — disk plus
# `systemctl --state=failed` — would report a perfectly healthy nixci while no job is ever
# picked up, which is the very failure this file exists to catch. Two reasons, both from
# modules/ci-runner.nix:
#
#   1. The runners are `ephemeral = true`: each deregisters, wipes state and re-registers
#      after EVERY job. "The unit is active" is therefore a noisy signal by construction.
#   2. They run under `Restart = always` / `RestartSec = 5`. A crashlooping runner is
#      resurrected every 5 s and so NEVER settles into systemd's `failed` state. It would
#      not appear in `--state=failed` at all.
#
# So the only honest question is the one GitHub can answer: *is a runner registered and
# online, such that a queued job would be picked up?* The PAT that answers it is already on
# this box (it is what mints the registration tokens), so this costs no new credential, and
# Gatus stays secret-less — it merely receives a push. That is the ADR-0033 role split
# applied to a fact only this host holds.
#
# ⭐ WHY "AT LEAST ONE ONLINE", NOT "ALL FOUR". `runnerNames` declares four slots, but the
# ephemeral cycle means the registered count legitimately fluctuates — measured 2026-08-04,
# the API reported 2 of 4 while the other two were mid-re-registration. A count-based
# predicate would flap forever and, because the update train reads Gatus `results`, each
# flap would park estate updates. One online runner means work gets picked up; that is the
# property worth asserting. `busy` is deliberately NOT consulted: every runner busy means
# jobs QUEUE, which is healthy CI under load, not an outage.
#
# ⭐ CADENCE IS DELIBERATELY SLOW — hourly (Daniel, 2026-08-04), against msa2's 5 minutes.
# This endpoint gates the update train (see the manamesh-side config comment), so a twitchy
# probe would park estate updates on transient noise. The trade is stated plainly: detection
# takes up to ~1 h, and a transient red also takes up to ~1 h to CLEAR. Acceptable — the gap
# being closed is the *silent* dead runner, not the one a human notices within minutes by
# watching their PR sit there. `--retry` below absorbs single API blips so they never become
# an hour of parked train.
{ config, pkgs, lib, ... }:
let
  # The rpi5 control node's stable mesh IP. It has no DNS record (control node), and estate
  # hosts have no mesh DNS anyway, so target the IP directly — the msa2 publisher precedent.
  # Gatus listens here on :8080 (--network=host). The `hosts -> frd_me_rpi5:8080` policy that
  # permits this already exists in manamesh's netbird/policies.tf, and nixci's setup key
  # auto-joins the `hosts` group, so no mesh change was needed to turn this on.
  pi = "100.94.131.135";

  # Push key is <group>_<name> — the endpoint is `nixci` in Gatus group `hosts`.
  endpoint = "hosts_nixci";

  repo = "TraceKotae/manamesh";
in
{
  # Its own file rather than a key in secrets/nixci.yaml — this is the estate's SHARED Gatus
  # push token (msa2/nas/kopia/rpi5 all hold a copy; the retired wallpi publisher did too),
  # not a nixci-specific credential, so it rotates on the estate's schedule and not this
  # box's. Same split manamesh uses: secrets/gatus-push.yaml, separate from the host file.
  sops.secrets.gatus-push-token.sopsFile = ../secrets/gatus-push.yaml;

  systemd.services.health-publisher = {
    description = "Push nixci host health to Gatus on the Pi (manamesh ADR-0033, Increment 3)";
    after = [ "network-online.target" ];
    wants = [ "network-online.target" ];
    path = [ pkgs.curl pkgs.coreutils pkgs.systemd ];
    serviceConfig.Type = "oneshot";
    script = ''
      set -uo pipefail
      err=""

      # ⭐⭐ EVERY COMMAND SUBSTITUTION BELOW CARRIES `|| var=default`, AND THAT IS LOAD-BEARING.
      # NixOS wraps `systemd.services.*.script` in `set -e` (read the rendered unit script if
      # you doubt it), and this script adds `pipefail`. Together they mean a pipeline that
      # legitimately reports "nothing found" — grep with no match exits 1 — KILLS THE SCRIPT
      # before it can push. Caught live 2026-08-04: with all four runners stopped, the
      # `"status":"online"` grep matched nothing, and the publisher exited 1 instead of
      # reporting `no-runner-online`. The monitor died precisely when it had something to say,
      # degrading to heartbeat-only and leaving a failed unit behind that would have poisoned
      # the NEXT run's failed-units count with a misleading cause.
      #
      # The rule this file is built on: A HEALTH PUBLISHER MUST NOT BE ABLE TO EXIT BEFORE IT
      # PUSHES. Every fact it gathers is best-effort with an explicit default; only the push
      # is mandatory. msa2's publisher never hit this because none of its pipelines can
      # legitimately fail — this one asks a question whose answer is sometimes "none".

      # --- what only this host can see -------------------------------------------------
      pct=$(df --output=pcent / | tail -1 | tr -dc '0-9') || pct=""
      # CI churn writes into the nix store and `nix.gc` is the only thing that shrinks it;
      # a full store fails builds while every other signal still looks green.
      [ "''${pct:-0}" -ge 90 ] && err="''${err}root-disk-''${pct}pct,"

      nf=$(systemctl list-units --state=failed --no-legend --plain --no-pager | wc -l) || nf=0
      [ "''${nf:-0}" -gt 0 ] && err="''${err}''${nf}-failed-units,"

      # --- the question systemd cannot answer: will a job be picked up? ----------------
      # --retry rides out a single transient blip rather than parking the train for an hour.
      rtok="$(cat ${config.sops.secrets.github-runner-pat.path})" || rtok=""
      # Body and status in one call, no temp file: the status rides a sentinel on the end.
      # curl still emits the -w string on a network failure (http_code=000), so the marker
      # is always present and the `case` below has a total set of branches.
      resp=$(curl -sS -m 20 --retry 2 --retry-delay 5 -w '|HTTP:%{http_code}' \
        -H "Authorization: Bearer $rtok" \
        -H "Accept: application/vnd.github+json" \
        "https://api.github.com/repos/${repo}/actions/runners" 2>/dev/null || true)
      code="''${resp##*|HTTP:}"

      case "$code" in
        200)
          # Whitespace-normalised so this does not depend on GitHub's JSON pretty-printing.
          # Every self-hosted runner on this repo is one of ours (ADR-0057 retired msa2's).
          # `|| online=0` is the fix for the trap described at the top: zero matches is the
          # ANSWER here, not an error, but grep reports it as exit 1 and pipefail + set -e
          # would turn the answer into a dead script.
          online=$(printf '%s' "$resp" | tr -d ' \n' | grep -o '"status":"online"' | wc -l) || online=0
          [ "''${online:-0}" -lt 1 ] && err="''${err}no-runner-online,"
          ;;
        ""|000)
          # Cannot reach GitHub at all. This box's whole job is long-polling github.com, so
          # this is a real outage from the estate's point of view even when the fault is
          # upstream — and if GitHub itself is down, a parked train is correct anyway.
          err="''${err}github-unreachable,"
          ;;
        *)
          # Reached GitHub but the answer is not usable — an expired or rescoped PAT is the
          # likely cause, and that silently stops runner registration too. Name the code
          # rather than guess at the reason.
          err="''${err}runners-api-http-''${code},"
          ;;
      esac

      if [ -z "$err" ]; then ok=true; else ok=false; fi

      tok="$(cat ${config.sops.secrets.gatus-push-token.path})" || tok=""
      # Best-effort: a FAILED push (curl error / Pi unreachable) is itself caught by Gatus's
      # heartbeat (the dead-man's-switch), so swallow curl errors here.
      curl -fsS -m 10 -X POST -H "Authorization: Bearer $tok" \
        "http://${pi}:8080/api/v1/endpoints/${endpoint}/external?success=''${ok}&error=''${err}" \
        >/dev/null 2>&1 || true
    '';
  };

  systemd.timers.health-publisher = {
    wantedBy = [ "timers.target" ];
    # OnActiveSec (NOT OnBootSec) — never fire into a mid-switch window (the estate's
    # gitlab-mirror #47 lesson, and this box switches itself every 15 min).
    timerConfig = {
      OnActiveSec = "5min";
      OnUnitActiveSec = "1h";
      RandomizedDelaySec = "2min";
    };
  };
}
