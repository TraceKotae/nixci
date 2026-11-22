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
# A count it cannot read is said on the row, never pushed as none (manamesh
# [[box-publishers-green-on-unread]]), and a unit systemd keeps restarting — which never fails,
# so never reaches the count — is named: estate-lib's restart check, a unit restarted 3 or more
# times within 30 minutes of this boot (manamesh ADR-0033, ADR-0096). The gate runs this unit's
# own text into every verdict (flake.nix, `checks.x86_64-linux.health-publisher`).
#
# The SSD's own health record (manamesh [[disk-health]] #3, estate-lib's disk-health-check): its
# verdict, an attribute at its threshold, retired sectors and its wear — this drive keeps no
# pending or uncorrectable counts — each by name on the row, and a disk it could not read. FIRING
# ITS RED ON PURPOSE: a healthy disk cannot be made to report a fault, so the drill plants one
# through the check's seam — one hand run of this unit's own script with SMARTCTL naming a stub on
# /run that answers both calls, `-j -H -i -A` and `-j -l devstat`, with the disk's real readouts,
# one field changed. `hosts_nixci` pages on its second red in a row, so a drill that must page runs
# twice; the next timer run, or `systemctl start health-publisher`, turns it green; remove the stub
# after. The unit's PATH lives in its environment, not in the script, so the hand run takes both:
#   s=$(systemctl show health-publisher -p ExecStart --value | grep -o 'path=[^ ;]*' | cut -d= -f2)
#   env $(systemctl show health-publisher -p Environment --value) SMARTCTL=/run/<stub> "$s"
#
# ⭐⭐ WHY THE PREDICATE ASKS THE FORGE, AND NOT JUST systemd. The naive port — disk plus
# `systemctl --state=failed` — would report a perfectly healthy nixci while no job is ever
# picked up, which is the very failure this file exists to catch. What makes that gap real
# has changed with the runners underneath it, so the reasoning is restated rather than
# inherited:
#
#   THEN (the retired Actions slots, modules/ci-runner.nix): the four runners were
#   `ephemeral = true` and `Restart = always` / `RestartSec = 5`. "The unit is active" was
#   noise by construction, and a crashlooping runner was resurrected every 5 s and so NEVER
#   settled into systemd's `failed` state. systemd could not answer the question at all.
#
#   NOW (modules/forge-runners.nix): ONE long-lived `gitlab-runner` unit serves both
#   registrations, and it is `Restart=no` (measured on the box 2026-08-10, not assumed). A
#   crash therefore DOES land in `failed` and the failed-units count above sees it. But a
#   CLEAN exit lands in `inactive`, which `--state=failed` does not report — so the unit is
#   asserted explicitly below rather than left to that count.
#
# systemd still cannot answer the other half: a live runner process whose REGISTRATION has
# died — token revoked or expired, runner record deleted, forge unreachable from this box —
# polls forever and picks up nothing, looking perfectly healthy locally. That question only
# the forge can answer, and `POST /api/v4/runners/verify` answers it with the runner's OWN
# auth token: 200 means the instance is reachable, the token is valid and the record exists.
# So this still costs NO new credential (the same property the GitHub PAT had — it is the
# credential the runner already authenticates with), and Gatus stays secret-less, merely
# receiving a push. That is the ADR-0033 role split applied to a fact only this host holds.
#
# ⭐⭐ NEVER LET THE VERIFY RESPONSE BODY REACH A LOG OR THE PUSH. A 200 echoes the runner
# token straight back — `{"id":…,"token":"glrt-…","token_expires_at":…}`, measured against
# both instances 2026-08-10. The call below sends the body to /dev/null and keeps only the
# HTTP code, which is the entire fact this predicate needs. Anything that starts parsing
# that body has to re-earn this.
#
# ⭐ WHAT THIS DELIBERATELY DOES NOT ASSERT, so a later session does not read more into a
# green tile than is there:
#
#   - `forgebee-gate` (the msa2-instance registration) is NOT verified, only `forge-gate`.
#     A veto over estate updates must fire for things that genuinely block the estate: the
#     forge gates every architecture repo, so its death pauses deploys (manamesh ADR-0070
#     §7), while msa2's GitLab going down would park the train for something the train does
#     not depend on. That is the illegitimate-veto shape the cadence note below warns
#     about. forgebee-gate's own failure surfaces at forgebee's gate, loudly, on the next MR.
#   - Token EXPIRY is caught when it fires (403 → a named non-200), never in advance. The
#     verify response carries `token_expires_at`, but reading it means parsing the body
#     this file just refused to touch.
#   - A runner process that is alive and authenticated but wedged mid-poll still reads
#     green. The old GitHub predicate had the same blind spot from the other side (a
#     registration can report `online` while the slot is stuck), so this is not a
#     regression — it is the residual, and it is what the heartbeat is for.
#
# ⭐ CADENCE IS DELIBERATELY SLOW — hourly (Daniel, 2026-08-04), against msa2's 5 minutes.
# This endpoint gates the update train (see the manamesh-side config comment), so a twitchy
# probe would park estate updates on transient noise. The trade is stated plainly: detection
# takes up to ~1 h, and a transient red also takes up to ~1 h to CLEAR. Acceptable — the gap
# being closed is the *silent* dead runner, not the one a human notices within minutes by
# watching their PR sit there. `--retry` below absorbs single API blips so they never become
# an hour of parked train.
{ config, pkgs, lib, estate-lib, ... }:
let
  # The rpi5 control node's stable mesh IP. It has no DNS record (control node), and estate
  # hosts have no mesh DNS anyway, so target the IP directly — the msa2 publisher precedent.
  # Gatus listens here on :8080 (--network=host). The `hosts -> frd_me_rpi5:8080` policy that
  # permits this already exists in manamesh's netbird/policies.tf, and nixci's setup key
  # auto-joins the `hosts` group, so no mesh change was needed to turn this on.
  pi = "100.94.182.150";

  # Push key is <group>_<name> — the endpoint is `nixci` in Gatus group `hosts`.
  endpoint = "hosts_nixci";

  # The box's one disk, the SSD disko.nix installs onto, by the by-id path written down there: a
  # replaced disk reads `disk-root-unread` until disko.nix names the new one, never another disk's
  # health under the old name. Its limits are estate-lib's defaults — 0 reallocated sectors, 80 %
  # worn: raise one here to answer a page that stays, after the disk has been looked at.
  diskCheck = import "${estate-lib}/disk-health-check.nix" {
    inherit pkgs;
    disks.root.path = config.disko.devices.disk.main.device;
  };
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
    path = [ pkgs.curl pkgs.coreutils pkgs.systemd
             (import "${estate-lib}/restart-loop-check.nix" { inherit pkgs; })
             diskCheck ];
    serviceConfig.Type = "oneshot";
    script = ''
      set -uo pipefail
      err=""

      # ⭐⭐ EVERY COMMAND SUBSTITUTION BELOW CARRIES `|| var=…`, AND THAT IS LOAD-BEARING.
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
      # PUSHES. Every read keeps its status out of errexit's reach and leaves a value the
      # check after it reds on: a read that fails is said on the row (`root-disk-unread`, …),
      # never pushed as "none" and never the end of the run before the push. Only the push is
      # mandatory. msa2's publisher never hit this because none of its pipelines can
      # legitimately fail — this one asks a question whose answer is sometimes "none".

      # --- what only this host can see -------------------------------------------------
      pct=$(df --output=pcent / | tail -1 | tr -dc '0-9') || pct=unread
      # CI churn writes into the nix store and `nix.gc` is the only thing that shrinks it;
      # a full store fails builds while every other signal still looks green.
      case "$pct" in
        "" | *[!0-9]*) err="''${err}root-disk-unread," ;;
        *) if [ "$pct" -ge 90 ]; then err="''${err}root-disk-''${pct}pct,"; fi ;;
      esac

      # The SSD's own health record (estate-lib's disk-health-check, manamesh [[disk-health]]): its
      # verdict, an attribute at its threshold, retired sectors and its wear, each by name, and a
      # disk it could not read; its numbers, data written among them, go to this unit's journal.
      dk=$(disk-health-check) || dk="disks-unread,"
      err="''${err}''${dk}"

      nf=$(systemctl list-units --state=failed --no-legend --plain --no-pager | wc -l) || nf=unread
      case "$nf" in
        0) ;;
        "" | *[!0-9]*) err="''${err}failed-units-unread," ;;
        *) err="''${err}''${nf}-failed-units," ;;
      esac

      # A unit systemd keeps restarting is never failed, so the count above cannot see a crash
      # loop: the check names a unit restarted 3 or more times within 30 minutes of this boot.
      rl=$(restart-loop-check) || rl="restarts-unread,"
      err="''${err}''${rl}"

      # --- half one: the process. `is-active`, not the failed-units count above ----------
      # gitlab-runner is Restart=no, so a CRASH does reach `failed` and is already counted —
      # but a clean exit reaches `inactive` and is not. Assert the state this file actually
      # depends on instead of inferring it. `|| gr=...` because is-active EXITS NON-ZERO for
      # every non-active state, which is precisely when we need its answer (the rule at the
      # top of this script: nothing may exit before the push).
      gr=$(systemctl is-active gitlab-runner) || gr="''${gr:-unknown}"
      [ "''${gr:-unknown}" != "active" ] && err="''${err}gitlab-runner-''${gr:-unknown},"

      # --- half two: the registration the process depends on -----------------------------
      # Only the forge can say whether this box's runner record is still good. --retry rides
      # out a single transient blip rather than parking the train for an hour.
      # ⭐ -o /dev/null is LOAD-BEARING, not tidiness: a 200 body echoes the runner token
      # back (header). The HTTP code is the whole answer, so the body is never held at all.
      # curl still emits the -w string on a network failure (http_code=000), and a curl that
      # fails is `unread`, never a number (manamesh's errexit lint), so the `case` below has a
      # total set of branches.
      ef=${config.sops.secrets.forge-runner-env.path}
      furl=$(grep -E '^CI_SERVER_URL=' "$ef" | cut -d= -f2-) || furl=""
      ftok=$(grep -E '^CI_SERVER_TOKEN=' "$ef" | cut -d= -f2-) || ftok=""
      if [ -z "''${furl:-}" ] || [ -z "''${ftok:-}" ]; then
        # The env file is unreadable or has changed shape — the runner cannot be
        # authenticating either. Distinct from a forge outage, so name it distinctly.
        err="''${err}forge-runner-env-unreadable,"
      else
        code=$(curl -sS -m 20 --retry 2 --retry-delay 5 -o /dev/null -w '%{http_code}' \
          -X POST "''${furl}/api/v4/runners/verify" \
          --data-urlencode "token=''${ftok}" 2>/dev/null) || code=unread

        case "$code" in
          200) : ;; # registered, reachable, token good — a queued job has somewhere to land
          ""|000|unread)
            # Cannot reach the forge at all. The gate runs against it, so from the estate's
            # point of view this is an outage even when the fault is on the forge's side —
            # and if the forge is down, a parked train is correct anyway.
            err="''${err}forge-unreachable,"
            ;;
          *)
            # Reached the forge but the answer is not usable — 403 is a revoked, expired or
            # deleted runner registration, which silently stops job pickup. Name the code
            # rather than guess at the reason.
            err="''${err}forge-verify-http-''${code},"
            ;;
        esac
      fi

      # --- the gate cache's collector (estate-lib's nix-cache-volume.nix) -----------------
      # No Gatus row of its own (Daniel, 2026-09-04): a FAILED run is a failed unit and is
      # already in the count above; the collector's module says what nothing else would
      # catch, a timer that stopped firing and a receipt too old, absent or unread.
      ${config.manamesh.nixCacheVolume.publisherCheck}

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
      # 5min (was 1h until 2026-08-19): this box is the forge gate runner — while
      # it is dead, estate deploys are paused — and the hourly cadence gave the
      # Gatus dead-man a ~2h leash, measured live when a wedged switch took the
      # box off the mesh for ~55 min without a single red. Cadence now matches
      # the estate hosts' publishers; the Gatus heartbeat tightens in lockstep
      # (manamesh control/rpi5/gatus/config.yaml, hosts/nixci).
      OnUnitActiveSec = "5min";
      RandomizedDelaySec = "2min";
    };
  };
}
