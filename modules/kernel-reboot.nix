{ config, pkgs, ... }:
# modules/kernel-reboot.nix — this box boots the kernel it has installed, by itself, with one try at
# it (manamesh [[nixci-reboot-into-kernel]], ADR-0097's amendment; Daniel, 2026-11-01: "something to
# reboot it", then "one try as proposed").
#
# WHY. The self-update switches, and a switch never changes the running kernel: nixci ran 6.18.55
# for 15 days with 6.18.59 installed, until a hand rebooted it, and nothing said so. Rebooting costs
# little here: the box is stateless, a job that arrives meanwhile waits in GitLab's queue, and the
# reboot of 2026-11-01 took 37 s from shutdown to runner up with no red anywhere.
#
# WHEN. The self-update starts this unit at the end of every tick whose fetch passed
# (modules/self-update.nix), so it never overlaps a switch. It acts on facts only, in this order:
#
#   kernel, initrd and modules booted = installed   nothing owed; a one try that got here is
#                                                   proven, its default cleared, the debt resolved
#   already tried this kernel                       no retry, red at once; a newer kernel gets its
#                                                   own try
#   a container is running, or docker unread        wait for the next tick
#   the box is idle                                 one try, drain, reboot
#
# The same three paths deploy-pull compares on the estate's hosts (ADR-0021). Over this box's 22
# generations to 2026-10-31 they moved 4 times, each time with the kernel, so this does not reboot
# for a landing that leaves the kernel alone.
#
# THE ONE TRY. ADR-0021 makes boot counting the prerequisite of an unattended reboot, and this box
# counts no boots, so this does by machinery what manamesh's docs/runbook-reboot-round.md does by
# hand: the newest generation that boots the RUNNING kernel becomes the default, and the new one is
# booted once. Its kernelParams turn a panic or a failed initrd into a reset (the shape of msa2's
# kernel.nix and the Pis' tryboot.nix), so such a boot lands back on the running kernel. A hang or a
# dead network does not reset: that is the power button, with no monitor or keyboard, and the next
# boot takes the default. The fallback is normally the generation before the landing, which
# estate-gc's keep-2 floor holds; past 10 landings its entry may be gone, and the run refuses by name.
# The default is cleared only once a tick has fetched over the mesh on the new kernel with the runner
# running. RETIRES when boot counting reaches this box: 26.11's boot.loader.systemd-boot.bootCounting
# does this by itself (manamesh [[boot-counting]], ADR-0097's amendment of 2026-12-06). Fired on this
# box 2026-11-02: an entry with no `init=` panicked 2.5 s into its boot and was back on the running
# kernel, 59 s dark (a clean reboot is 33 s).
#
# THE ENTRIES. Each is found by what it holds, never by a name made from its generation: 26.11 names
# an entry nixos-<sha256 of its text>.conf where 26.05 named it nixos-generation-<N>.conf, and both
# write `version Generation <N> …` into it (systemd-boot-builder.py) — the line manamesh's runbook
# finds an entry by. Exactly one entry must hold a generation's line: none, or two, is no entry to
# boot or to fall back to, and entries that cannot be read are said as unread, never as none.
#
# THE DRAIN. SIGQUIT makes the runner finish what it holds and take nothing new, and it is sent only
# on this path, so a switch and the reaper's poweroff stop the runner as they always did. It closes
# the gap between "no container is running" and the reboot, where a job may have just been picked up.
# Measured 2026-11-01: idle, the runner exits inside a second; with two gate jobs running, both ended
# `Job succeeded`, it took nothing new, and it exited after 123 s; Result=success both times.
#
# THE MARKER (`tried`, under /var/lib: it must survive the reboot it is about) is what keeps a kernel
# from being retried for ever: after a fallback, the old generation's self-update re-switches to
# main's tip within minutes, and booted differs from installed again. It also keeps a rescue at the
# console from being undone 15 minutes later. To boot a tried kernel by hand: README, Break-glass.
#
# WHAT SAYS SO. Gatus's `reboot_nixci`, with the estate's reboot rows' rules (manamesh ADR-0021
# Increment A): pushed only while a debt exists, green under 24 h, red with its age after that, one
# resolving green. A kernel that was tried and is not running reds it at once. A box that never comes
# back is hosts_nixci's missed heartbeat, and a unit that dies is its failed-units count. The gate
# runs this unit's text into every verdict (flake.nix, `checks.x86_64-linux.kernel-reboot`).
#
# THE PRESS'S REBOOT (manamesh ADR-0101, [[press-one-order]]; Daniel, 2026-11-08, on the one try for it:
# "b"). The press reboots every box in one order, nixci right after msa2: its merge here carries the
# stage marker, the self-update stages with `boot` and waits (modules/self-update.nix), and the press's
# reboot lane (modules/press-lane.nix) starts nixci-press-reboot.service. That unit is this script with
# the press's turns: it waits out a self-update tick it lands inside, never defers for a job — it
# drains one — keeps no debt clock, and refuses with a failed unit where the tick only says so. With
# kernel, initrd and modules unchanged a one try guards nothing, so it reboots plainly into the staged
# system, after clearing a default only an earlier try of its own left; with them changed it boots the
# staged system once, exactly as above, and the press reads that it booted what it staged. While it
# waits for a tick or drains a job, the press's lane says that this unit is at work and the newest line
# it wrote (estate-lib's reboot-lane.nix), so part 3 waits for it — three hours at most — and reads a
# refusal at once, in this script's own words (manamesh [[press-reads-reboot-unit]]): each wait and
# each refusal says a line, the tick's wait included.
let
  state = "/var/lib/nixci-kernel-reboot";
  tried = "${state}/tried"; # one line per kernel, initrd and modules this script has rebooted into
  since = "${state}/since"; # when this debt began, in seconds; survives landings and reboots
  held = "${state}/held"; # the entry this script made the default, until the new boot proves itself
  entries = "${config.boot.loader.efi.efiSysMountPoint}/loader/entries";
  profiles = "/nix/var/nix/profiles";
  token = config.sops.secrets.gatus-push-token.path;
  gatus = config.systemd.services.estate-gc.environment.GATUS_URL;
  overdueS = 24 * 3600;
  # The longest a job here may run is manamesh's flake-check, 120 min (ci/forge-gate.yml): one still
  # going after this has outlived its own timeout, and the verb is not held for it.
  drainMaxS = 130 * 60;
  # A self-update tick the press's reboot lands inside may be staging: a rebuild, at worst a local
  # build when msa2's cache is cold. The reboot waits this long for it, then refuses.
  tickMaxS = 45 * 60;

  # ---- the script, in the pieces the tick and the press share -------------------------------------
  # `me` names the unit in what it says; `press` picks the press's turns; `refuse_rc` is how a refusal
  # ends — the tick says it on its row and exits clean, the press's reboot fails its unit.
  prelude = { me, press }: ''
    set -uo pipefail
    me=${me}
    press=${if press then "1" else "0"}
    refuse_rc=${if press then "1" else "0"}

    push() {
      local tok
      tok=$(cat "${token}") || tok=""
      curl -fsS -m 10 -X POST -H "Authorization: Bearer $tok" \
        "${gatus}/api/v1/endpoints/reboot_nixci/external?success=$1&error=$2" >/dev/null 2>&1
    }
    # A run pushes at most once. A push that fails is said here and made again next tick. The press's
    # reboot pushes nothing: it keeps no debt clock, so no tick would ever resolve a row it turned red,
    # and its refusals are its failed unit and the press's own verdict.
    say() {
      if [ "$press" = 1 ]; then return 0; fi
      push "$1" "$2" || echo "$me: the push to Gatus failed (success=$1 error=$2)"
    }

    # The three paths a boot takes from a system, one line; fails when any cannot be read.
    triad() {
      local k i m
      k=$(readlink -e "$1/kernel") || return 1
      i=$(readlink -e "$1/initrd") || return 1
      m=$(readlink -e "$1/kernel-modules") || return 1
      printf '%s %s %s\n' "$k" "$i" "$m"
    }

    # /nix/store/<hash>-linux-6.18.60/bzImage … -> linux-6.18.60
    linux_of() {
      local d=''${1%% *}
      d=''${d%/*}
      d=''${d##*/}
      printf '%s' "''${d#*-}"
    }

    # The loader's variables as bootctl prints them, from the last read; empty when unset. bootctl
    # leaves out a one-shot equal to the default, and the two differ everywhere this reads them.
    entry_var() {
      printf '%s\n' "$status" | sed -n "s/^ *$1 Entry: //p"
    }

    # Generation $1's boot entry, by what it holds (the header, THE ENTRIES): sets `entry` to its name
    # when exactly one entry holds `version Generation $1 `, to "" when none does, to `twice` when
    # more do, and to `unread` when the entries could not be read.
    find_entry() {
      local found rc=0
      found=$(grep -lr --include='nixos-*.conf' -- "^version Generation $1 " "${entries}") || rc=$?
      case "$rc" in
        0) ;;
        1)
          entry=""
          return 0
          ;;
        *)
          entry=unread
          return 0
          ;;
      esac
      case "$found" in
        *$'\n'*) entry=twice ;;
        *) entry=''${found##*/} ;;
      esac
      return 0
    }
  '';

  facts = ''
    booted=$(triad /run/booted-system) || booted=unread
    target=$(triad "${profiles}/system") || target=unread
    if [ "$booted" = unread ] || [ "$target" = unread ]; then
      echo "$me: unread: the kernel, initrd or modules could not be read (booted: $booted; installed: $target)"
      say false kernel-facts-unread
      exit "$refuse_rc"
    fi
    want=$(linux_of "$target")
    running=$(linux_of "$booted")
  '';

  # --- tried already: a grep that could not read the marker is not "untried" ----------------------
  triedCheck = ''
    rc=1
    if [ -e "${tried}" ]; then
      rc=0
      grep -qxF -- "$target" "${tried}" || rc=$?
    fi
    case "$rc" in
      0)
        echo "$me: not retrying $want: tried already and $running is running (${tried})"
        say false "$want-tried-running-$running"
        exit "$refuse_rc"
        ;;
      1) ;;
      *)
        echo "$me: refusing: the marker could not be read (grep said $rc)"
        say false "$want-tried-unread"
        exit "$refuse_rc"
        ;;
    esac
  '';

  # --- the entries the one try takes, the one try set and read back, the marker -------------------
  oneTry = ''
    link=$(readlink "${profiles}/system") || link=""
    gen=''${link#system-}
    gen=''${gen%-link}
    find_entry "$gen"
    new=$entry
    case "$new" in
      unread)
        echo "$me: refusing: the entries on the ESP could not be read (${entries})"
        say false "$want-boot-entries-unread"
        exit "$refuse_rc"
        ;;
      "")
        echo "$me: refusing: no entry on the ESP holds the installed generation $gen"
        say false "$want-no-boot-entry"
        exit "$refuse_rc"
        ;;
      twice)
        echo "$me: refusing: more than one entry on the ESP holds the installed generation $gen"
        say false "$want-boot-entry-twice"
        exit "$refuse_rc"
        ;;
    esac
    fallback=""
    fallback_gen=""
    gens=$(ls "${profiles}" | sed -n 's/^system-\([0-9]*\)-link$/\1/p' | sort -nr) || gens=""
    for g in $gens; do
      t=$(triad "${profiles}/system-$g-link") || continue
      [ "$t" = "$booted" ] || continue
      find_entry "$g"
      case "$entry" in
        unread)
          echo "$me: refusing: the entries on the ESP could not be read (${entries})"
          say false "$want-boot-entries-unread"
          exit "$refuse_rc"
          ;;
        "" | twice) ;; # no single entry boots it: an older generation may have one
        *)
          fallback=$entry
          fallback_gen=$g
          break
          ;;
      esac
    done
    if [ -z "$fallback" ]; then
      echo "$me: refusing: no generation on the ESP boots the running $running, so a bad $want would have nothing to fall back to"
      say false "$want-no-fallback-entry"
      exit "$refuse_rc"
    fi

    # A failure here leaves the default on the running kernel, which is the safe side, and no
    # marker, so the next tick tries again.
    printf '%s\n' "$fallback" > "${held}"
    set_ok=1
    bootctl set-default "$fallback" || set_ok=0
    if [ "$set_ok" = 1 ]; then bootctl set-oneshot "$new" || set_ok=0; fi
    if [ "$set_ok" = 1 ]; then
      status=$(bootctl status --no-pager 2>/dev/null) || status=unread
      if [ "$status" = unread ] || [ "$(entry_var Default)" != "$fallback" ] || [ "$(entry_var OneShot)" != "$new" ]; then
        echo "$me: the loader's variables do not read back (bootctl: $status)"
        set_ok=0
      fi
    fi
    if [ "$set_ok" != 1 ]; then
      bootctl set-oneshot "" || echo "$me: the one-shot entry could not be cleared either"
      echo "$me: refusing to reboot: the one try is not set (default $fallback, one shot $new)"
      say false "$want-one-try-unset"
      exit "$refuse_rc"
    fi

    # Before the verb, so a reboot that lands anywhere else is never tried again.
    printf '%s\n' "$target" >> "${tried}"
    sync -f "${tried}"
    how="$want (generation $gen, $new), one try; the default stays on generation $fallback_gen ($fallback), which boots $running"
  '';

  # --- the drain, bounded, then the verb ----------------------------------------------------------
  drainAndReboot = ''
    if systemctl is-active --quiet gitlab-runner; then
      echo "$me: asking gitlab-runner to finish what it holds and take nothing new"
      systemctl kill --kill-whom=main -s SIGQUIT gitlab-runner \
        || echo "$me: gitlab-runner did not take the signal"
      waited=0
      while systemctl is-active --quiet gitlab-runner; do
        if [ "$waited" -ge ${toString drainMaxS} ]; then
          echo "$me: gitlab-runner still holds a job after $waited s, past the longest job's timeout: rebooting over it"
          break
        fi
        sleep 5
        waited=$((waited + 5))
      done
    fi

    echo "$me: rebooting into $how"
    if ! systemctl reboot; then
      echo "$me: systemd refused the reboot: starting gitlab-runner again"
      systemctl start gitlab-runner || echo "$me: gitlab-runner did not start either"
      exit 1
    fi
  '';

  # ---- the tick's: boot what is installed, when a debt and an idle box say so -----------------------
  tickScript = prelude { me = "kernel-reboot"; press = false; } + facts + ''
    # --- nothing owed ------------------------------------------------------------------------
    if [ "$booted" = "$target" ]; then
      if [ -e "${held}" ]; then
        # A one try got here. This tick's fetch passed, or the self-update would not have started
        # this unit, so the kernel reaches the mesh; the rest of the proof is the runner.
        runner=$(systemctl is-active gitlab-runner) || runner=''${runner:-unknown}
        if [ "$runner" != active ]; then
          echo "$me: on $want, but gitlab-runner is $runner: this boot has not proven itself, so the default stays where the one try left it"
          exit 0
        fi
        keep=$(cat "${held}") || keep=unread
        status=$(bootctl status --no-pager 2>/dev/null) || status=unread
        if [ "$keep" = unread ] || [ "$status" = unread ]; then
          echo "$me: on $want, but the default could not be read (kept: $keep; bootctl: $status)"
          say false kernel-default-unread
          exit 0
        fi
        default=$(entry_var Default)
        if [ "$default" = "$keep" ]; then
          if ! bootctl set-default ""; then
            echo "$me: on $want, but $keep could not be cleared as the default"
            say false kernel-default-stuck
            exit 0
          fi
          status=$(bootctl status --no-pager 2>/dev/null) || status=unread
          default=$(entry_var Default)
          if [ "$status" = unread ] || [ -n "$default" ]; then
            echo "$me: on $want, but the default does not read back cleared (bootctl: $status)"
            say false kernel-default-stuck
            exit 0
          fi
          echo "$me: on $want and proven: $keep cleared as the default"
        elif [ -n "$default" ]; then
          echo "$me: the default is $default, which this script did not set: left alone"
        fi
        rm -f "${held}"
      fi
      if [ -e "${since}" ]; then
        if push true ""; then
          rm -f "${since}"
          echo "$me: running what is installed ($want): the debt is paid"
        else
          echo "$me: running what is installed ($want): the push to Gatus failed, so the debt resolves next tick"
        fi
      else
        echo "$me: running what is installed ($want)"
      fi
      exit 0
    fi

    # --- a debt: its age, for every verdict below ---------------------------------------------
    [ -e "${since}" ] || date +%s > "${since}"
    now=$(date +%s)
    began=$(cat "${since}") || began=unread
    case "$began" in
      "" | *[!0-9]*)
        echo "$me: when this debt began could not be read ($began): its clock restarts"
        began=$now
        printf '%s\n' "$now" > "${since}"
        ;;
    esac
    age=$((now - began))
    owed() {
      if [ "$age" -ge ${toString overdueS} ]; then
        say false "$want-unbooted-$((age / 3600))h"
      else
        say true ""
      fi
    }
  '' + triedCheck + ''
    # --- a job running: not now ---------------------------------------------------------------
    live=$(docker ps -q) || live=unread
    if [ "$live" = unread ]; then
      echo "$me: deferring $want: docker could not be read, so a job may be running; next tick"
      owed
      exit 0
    fi
    if [ -n "$live" ]; then
      echo "$me: deferring $want: a container is running; next tick"
      owed
      exit 0
    fi
  '' + oneTry + ''
    owed
  '' + drainAndReboot;

  # ---- the press's: boot what the press staged, now --------------------------------------------------
  pressScript = prelude { me = "press-reboot"; press = true; } + ''
    # A tick may be staging: the press's reboot never lands inside one. The wait says so once, so
    # that the press's lane has its word for it (the header, THE PRESS'S REBOOT).
    waited=0
    while systemctl is-active --quiet nixci-self-update.service; do
      if [ "$waited" = 0 ]; then
        echo "$me: waiting out a self-update tick, ${toString tickMaxS} s at most"
      fi
      if [ "$waited" -ge ${toString tickMaxS} ]; then
        echo "$me: refusing: a self-update tick has run for $waited s"
        exit 1
      fi
      sleep 5
      waited=$((waited + 5))
    done
  '' + facts + ''
    # --- kernel, initrd and modules unchanged: a plain reboot, into the newest entry -----------
    if [ "$booted" = "$target" ]; then
      status=$(bootctl status --no-pager 2>/dev/null) || status=unread
      if [ "$status" = unread ]; then
        echo "$me: refusing: the loader's variables could not be read, so the reboot might not boot the staged system"
        exit 1
      fi
      oneshot=$(entry_var OneShot)
      if [ -n "$oneshot" ]; then
        echo "$me: refusing: a one-shot entry is set ($oneshot), so the reboot would boot it, not the staged system"
        exit 1
      fi
      default=$(entry_var Default)
      if [ -n "$default" ]; then
        keep=""
        if [ -e "${held}" ]; then keep=$(cat "${held}") || keep=unread; fi
        if [ "$default" != "$keep" ]; then
          echo "$me: refusing: the default is $default, which this script did not set, so the reboot would boot it, not the staged system"
          exit 1
        fi
        # An earlier one try's default, not yet cleared by a tick's proof: the press's own check of
        # this boot is the proof now.
        if ! bootctl set-default ""; then
          echo "$me: refusing: $default, an earlier try's default, could not be cleared"
          exit 1
        fi
        status=$(bootctl status --no-pager 2>/dev/null) || status=unread
        if [ "$status" = unread ] || [ -n "$(entry_var Default)" ]; then
          echo "$me: refusing: the default does not read back cleared (bootctl: $status)"
          exit 1
        fi
        rm -f "${held}"
        echo "$me: $default, an earlier try's default, cleared"
      fi
      how="the staged system, plainly: its kernel, initrd and modules are the running $running's"
    else
  '' + triedCheck + oneTry + ''
    fi
  '' + drainAndReboot;
in
{
  # A panic resets the box instead of sitting on the screen, and so does a failed initrd, which would
  # otherwise wait in emergency mode. Behind the one try, that reset lands on the running kernel.
  boot.kernelParams = [ "panic=10" "boot.panic_on_fail" ];

  systemd.services.nixci-kernel-reboot = {
    description = "nixci: boot the kernel it has installed, one try, when no job is running";
    # The switch this unit follows must never stop it, and it is only ever started by the self-update.
    restartIfChanged = false;
    path = [ pkgs.curl config.virtualisation.docker.package ];
    serviceConfig = {
      Type = "oneshot";
      StateDirectory = "nixci-kernel-reboot";
    };
    script = tickScript;
  };

  # Started by the press's reboot lane alone (modules/press-lane.nix), without waiting: the press
  # watches the boot from msa2 and reads that it booted what it staged.
  systemd.services.nixci-press-reboot = {
    description = "nixci: boot the system the press staged — one try when its kernel changed";
    restartIfChanged = false;
    path = [ pkgs.curl ];
    serviceConfig = {
      Type = "oneshot";
      StateDirectory = "nixci-kernel-reboot";
    };
    script = pressScript;
  };
}
