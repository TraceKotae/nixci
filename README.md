# nixci

> **About this copy.** This is a curated, read-only copy of the private repository that configures
> nixci, the box that checks every change to my self-hosted estate before it lands: its real
> configuration and its history, cut from `main` on 2026-12-06. Every commit but the one on top, this
> preface, is one of the private repo's, rewritten: its date, author and message are its own, save
> what was taken out of every commit or replaced in it. Taken out: the encrypted secrets under
> `secrets/`, so the commits that changed only those are gone, and the session link that closed some
> messages. Replaced: my name and email address in the author and committer lines, by my first name
> and GitHub's no-reply address; the home network's Wi-Fi names and the name of a family member's
> laptop, by stand-ins; and in messages, the ids of this repo's own commits, by the copy's. Other
> commit ids, in the files and in messages, name commits of other repositories or of the private one,
> and do not resolve here; nor do merge request and pull request numbers (`!NN`, `#NN`), though an
> `#NN` after an ADR or a task names one of its decisions or sessions. Where a co-author line names
> Claude, that is the AI assistant I build the estate with (Claude Code). It will not build as-is. It
> is here to be read.
>
> The estate it serves is public as [TraceKotae/manamesh](https://github.com/TraceKotae/manamesh): an
> ADR named below is one of its decision records, and a task, most often written `[[name]]`, is one on
> its board, which that copy leaves out but for two goals. The private repository lives on the
> estate's own GitLab, which only the mesh reaches, and so does estate-lib, the code the estate's
> repositories share, which no public copy holds. Some lines below have aged, among them two a reader
> would follow: the GitHub copy the origin note calls frozen was deleted on 2026-08-31, and the
> nixsurfer link leads to a private repository, whose public copy is
> [TraceKotae/nixsurfer-public](https://github.com/TraceKotae/nixsurfer-public).

NixOS configuration for **nixci** — the manamesh estate's dedicated CI box
(manamesh **ADR-0057**, extended by **ADR-0070**): a Beelink Mini S (Intel N100, 4c,
16 GB RAM, 512 GB SATA SSD, GbE) that runs the estate's **architecture gate runners**
for both GitLab instances (forge + msa2, `modules/forge-runners.nix`). Self-hosted CI
minutes are free, so run count stops mattering and msa2 sheds its co-hosted gate
runner (ADR-0024 lane).

The box began life running all of manamesh's **GitHub Actions** workflows; those four
ephemeral slots retired on 2026-08-10 with the estate's GitHub exit (manamesh
`nixci-github-runner-retire`). Nothing here dials github.com any more.

> **Origin note (2026-08-08, manamesh's forge-nixci-repo):** this repo lives on
> **msa2's GitLab** — `https://gitlab.manamesh.org/manamesh/nixci` — hosted **and**
> gated there (ADR-0070 §4 as revised: the CI box gates every *other* architecture
> repo, so its own config is the one deliberate exception to nixci-gates-all; a
> runner must never gate its own fix). The gate is msa2's `nixci-gate` lane
> (`.gitlab-ci.yml`), a lane of its own since 2026-11-14, when it left the untagged
> `manamesh-ci` lane; ADR-0057 §5's `ubuntu-latest` lane is retired. The
> GitHub copy is frozen — read-only history, archived at manamesh's
> forge-cut-github.

Shape: the [nixsurfer](https://github.com/TraceKotae/nixsurfer) standalone-repo
pattern (own flake, disko, `nixos-anywhere`), stripped headless, with two deltas:
**sops-in-repo secrets** (manamesh ADR-0009 model — rotation must arrive as a
commit, since day-2 is unattended) and an **unattended self-update timer** instead
of the login-consent engine.

Flake host: `nixosConfigurations.nixci` — NixOS 26.11, `x86_64-linux`.

## Files

| File | Purpose |
|------|---------|
| `flake.nix` | Inputs (nixpkgs 26.11, disko, sops-nix, and `estate-lib` — the code the estate's repos share, its files only, from the read-only copy on msa2's GitLab: this repo's gate runs on msa2's lane, which reaches no forge; manamesh ADR-0096 and its amendment) + the `nixci` host; stamps `configurationRevision`. The gate builds the runner pin and runs its registration read (`checks.x86_64-linux.runner-registration-read`): the pinned binary's `list` under the box's own runner settings, read as NixOS's configure step reads it to know which entries are registered — a runner whose level silenced it would have the step register both entries again at every start, so one cannot merge (manamesh [[reduce-log-noise]]). It builds the health publisher's every verdict through estate-lib's harness (`checks.x86_64-linux.health-publisher`) and the restart check (`checks.x86_64-linux.restart-loop-check`). The gate builds the errexit lint over every unit script and this repo's `.sh` and `.nix` files (`checks.x86_64-linux.unit-scripts`) and holds the PATH check to be one of the system's own checks (`checks.x86_64-linux.unit-path-declared`): that check, estate-lib's `unit-path-module.nix`, runs in the system's build at this box's own switch, and a unit that calls a program its PATH does not reach fails it, named, before the box switches (manamesh ADR-0096's 2026-10-29 amendment). The system also imports estate-lib's `nix-settings.nix` (HTTP/2 off), `reverse-path.nix` (strict reverse-path filtering through NixOS 26.11) and `nix-cache.nix` («The estate's cache»). The system imports estate-lib's `netbird-level.nix`: a NetBird client on the box at any other level than warn fails its evaluation (manamesh [[reduce-log-noise]]). And it imports estate-lib's `quiet-timers.nix`: a unit that a timer starts every 15 minutes or more often — the health publisher, lan-facts and the Wi-Fi's way back to 5 GHz, on 2026-11-28 — runs without systemd's lines about each run that goes well, while what the unit prints, at notice, and every line about a run that fails stay; the self-update's calendar timer, and the kernel reboot it starts, keep their lines (manamesh [[reduce-log-noise]]). |
| `configuration.nix` | systemd-boot, NetworkManager (LAN primary, Wi-Fi failover — `modules/lan-wifi-failover.nix`), SSH over the mesh only — the LAN side, docker0 included, takes udp/51820 and nothing else (manamesh ADR-0068 #6), and nothing is forwarded that no rule allows: FORWARD's policy is DROP (#11) — root's console password as the physical way in, sops, NetBird agent (warnings and errors only), docker — its daemon, and the containerd it starts, warnings and errors only: at info they wrote six lines each time a job's container started (manamesh [[reduce-log-noise]]) — and a resolver of its own: the box looks names up through unbound on its loopback behind resolved (estate-lib's `own-resolver.nix`, manamesh ADR-0105), which NetBird's agent programs with the mesh's names, NetBird's own names alone falling back to Google and Quad9's 9.9.9.11; NetworkManager hands resolved nothing, so the Wi-Fi lease's Cloudflare and Quad9 answer nothing here. The gate jobs ask it too, each from a docker network of its own, where docker asks resolved from the host's side; docker carries no servers of its own, which estate-lib's module refuses (manamesh [[nixci-gate-jobs-own-resolver]]). No deploy health check runs here, so a lookup that answers nothing shows on the row `mesh_relays`, from the facts the box writes beside its firewall's (`modules/lan-facts.nix`). |
| `hardware-configuration.nix` | Hand-authored from a live audit (Alder Lake-N AHCI, r8169 GbE, UEFI). |
| `disko.nix` | Wipes the SATA SSD: 1 GiB ESP + ext4 root. Stateless box — nothing to back up. |
| `.gitlab-ci.yml` | The gate: `flake check` — which builds `checks.gitlab-runner`, the runner pin run against its pinned version — + explicit toplevel eval, on msa2's `nixci-gate` lane (`tags: [nixci-gate]`) — never this box's own runner. It names no image: the lane's is `forge-gate:nixci-gate`, estate-lib's gate image built from manamesh's nixpkgs, which asks the estate's cache first; so the image's nix is manamesh's, and this box's own nix stays this repo's (manamesh `app/gitlab-runner/README.md`, «nixci-gate»). The flake check runs on this repo's `nixVersions.latest` with `--print-out-paths`, which builds every check in the job, even one msa2 already holds (since 2026-11-22, manamesh [[gates-build-every-check]]; the file's header says why). The check's nix gives a connection 60 s, since 2026-12-05 (manamesh [[gates-lose-cache-on-timeout]]; the file's header says why). |
| `modules/forge-runners.nix` | The two GitLab gate runner entries (forge instance runner + msa2's `nix`-tagged lane) — docker executor, never shell; both default to the box's own job image. Job containers reach no private address (`MANAMESH-LAN` in `DOCKER-USER`, manamesh ADR-0068), which the fence tells by source address — so docker's only address pool is that range, `172.16.0.0/12` (ADR-0063), and the build refuses any other pool, a missing one, or a `bip`/`fixed-cidr` (since 2026-10-16). Every job runs on a docker network of its own, made for it and removed at its end — both entries set `FF_NETWORK_PER_BUILD` in `[runners.feature_flags]`, which no job's variables can turn off, and the flake check `runner-network-per-build` reds unless each entry's flags write it — and looks every name up through this box's resolver, the forge's and msa2's GitLab's with no pin (manamesh [[nixci-gate-jobs-own-resolver]]). The runner logs warnings and errors only — a failed job with its reason, a GitLab it cannot reach — set in its config file, never by the command line's flag, which silences the lines NixOS's configure step reads (manamesh [[reduce-log-noise]]; the module's THE FILE, NEVER THE FLAG). |
| `modules/gitlab-runner-release.nix` | The `gitlab-runner` daemon as GitLab's own statically linked release binary — `version` and GitLab's `hash`, one per line, the line contract the estate press rewrites; the install check refuses any version but the pinned one (manamesh [[gitlab-runner-floor]], 2026-10-27). |
| `modules/ci-images.nix` | The loader: docker-loads the job image onto this box's daemon at every converge under its fixed tag (manamesh's `hosts/msa2/ci-images.nix` mold, same option and unit names). |
| `modules/health-publisher.nix` | Dead-man's-switch push to Gatus every 5 min: disk, failed units, units systemd keeps restarting, `gitlab-runner` active, the forge registration via `runners/verify`, and the gate cache collector's timer + receipt age. A unit restarted 3 or more times within 30 minutes of this boot is named (`<unit>-restarted-<n>x-in-30min`, estate-lib's `restart-loop-check.nix`, manamesh ADR-0033); the SSD's own health record — its verdict, an attribute at its threshold, retired sectors and its wear, each by name (`disk-root-…`), its numbers in the unit's journal — through estate-lib's `disk-health-check.nix`, with the SSD named by the path `disko.nix` installs onto (manamesh [[disk-health]]); a read it cannot make is said — `failed-units-unread`, `root-disk-unread`, `restarts-unread`, `disk-root-unread`, `disks-unread` for a disk check that could not run, `forge-gate-nix-gc-receipt-unread`, and `forge-gate-nix-gc-receipt-absent` for a receipt that is not there — never pushed as none. |
| `modules/lan-facts.nix` | This box's firewall as netfilter holds it — both families' filter tables, raw, null when unread — written every 5 min and at each switch to `/run/lan-facts/filter.json` — beside it, every 5 min, `mesh-relays.json`, the box's lookup and its agent's relay for the row `mesh_relays` (estate-lib's `mesh-relay-facts.nix`) — and served read-only on wt0:8733 for msa2's LAN-side read-back, which walks it with manamesh's gate rule and reds `hosts_lan-accept` on a door (manamesh ADR-0068 #9; mesh grant `srv_acc_nixci_facts_tcp`, msa2 only). |
| `modules/lan-wifi-failover.nix` | LAN primary, Wi-Fi failover: a NetworkManager dispatcher turns the radio off while the cable has carrier and on when it loses it, and a boot oneshot reconciles a radio state that outlived a reboot. The Wi-Fi itself is estate-lib's `wifi.nix` (manamesh [[forge-sidecar-mesh-drops]]): HouseWiFi's 5 GHz radio while it is there, its 2.4 GHz radio only while it is not — NetworkManager falls back by itself — and `wifi-5ghz` bringing the box back every 15 minutes; a box left on 2.4 GHz with no way back reds `hosts_nixci` with that failed unit. A changed profile takes effect at the connection's next start: `sudo nmcli connection up housewifi`. |
| `modules/self-update.nix` | q15min at :14/:29/:44/:59 UTC: pull `main` from msa2's GitLab (read-only deploy token over the mesh) + `nixos-rebuild switch` on new rev, then the kernel's check below — or, when the press's stage marker is in what the tick brings, `nixos-rebuild boot` and a wait for the press's reboot (*How updates work*, below). The pull is estate-lib's `press-note-fetch`, which ends a tick clean while a press has said msa2's GitLab is away. The mechanism is estate-lib's `self-update.nix` since 2026-11-10 — this file's own until forgebee took the same one (manamesh [[forgebee-updates-itself]]); this file hands it nixci's repo, token, calendar and kernel check, and the unit, timer and script kept their store paths. |
| `modules/kernel-reboot.nix` | Boots the kernel the box has installed, with one try at it, when no job is running; `panic=10` and `boot.panic_on_fail`; pushes `reboot_nixci` (*Its kernel*, below). Its second unit, `nixci-press-reboot`, boots the system the press staged, when the press asks (*The press's reboot*, below). |
| `modules/press-lane.nix` | The press's reboot lane: msa2's press logs in as `reboottrigger` with its reboot-lane key, which can only ask `status` — the booted system, the boot id and the stage's files under `/var/lib/nixci/state`, the receipt of an apply that failed among them, and what `nixci-press-reboot` is doing — or `reboot`, which starts `nixci-press-reboot` and returns. The lane is estate-lib's `reboot-lane.nix`, the press's on nas and kopia too; msa2 -> nixci:22 is manamesh's netbird `srv_acc_nixci_ssh_tcp`. |
| `modules/estate-off.nix` | This box in the estate's shutdown (manamesh ADR-0026): estate-lib's `estate-off.nix` — the user `estate-off`, whose one key, forgebee's, can say `off` (a plain poweroff) or `ready`, which changes nothing and is what forgebee's check asks around the clock — handed a copy of the runner's public key from manamesh's `control/estate-off/order.json`. It replaced the copy of the retired reaper's user on 2026-11-14. |
| `modules/estate-gc.nix` | Weekly GC, Mon 02:30 (manamesh ADR-0079): generations 30d + keep-2 floor, store GC, receipt + Gatus `gc_nixci-gc` verdict; the docker phase on since 2026-09-04 (the loaded job image is the keep-set, pulled job images ride the 90 d belt). |
| `secrets/nixci.yaml` | sops ciphertext: NetBird setup key + Wi-Fi PSK env (`wifi-psk-env`: this box's own key on HouseWiFi, the estate boxes' own Wi-Fi — VLAN 36, bound to its Wi-Fi MAC; the controller holds the same, manamesh `control/lan`). (`github-runner-pat` and the retired `nixci-deploy-key` were swept out 2026-08-10.) |
| `secrets/gitlab.yaml` | sops ciphertext: the self-update deploy-token pair (username + secret). |
| `secrets/forge-runners.yaml` | sops ciphertext: the two GitLab runner auth-token env files. |
| `secrets/console.yaml` | sops ciphertext: root's console password, as a yescrypt hash — rendered before users exist (`neededForUsers`). The passphrase is Daniel's and lives nowhere in git. |
| `keys/nixmain.pub` | NixMain's SSH key, trusted for admin/recovery. |

## How updates work (day-2)

There is no attended step. `nixci-self-update.timer` pulls this repo every 15 min —
at :14/:29/:44/:59 UTC, phase-locked *behind* msa2's estate-cache builder (:07/15,
manamesh ADR-0060, which prebuilds this repo's main from the same GitLab origin),
so a new rev is virtually always already served warm from the cache — and switches
when `main` moves. (Plus `OnBootSec=2min`, to converge fast after a reboot.)
**A press takes that origin away** (msa2's GitLab, ~14 min for its backups and reboot) **and says
so**: the fetch is estate-lib's `press-note-fetch` — 5 tries 30 s apart, and when every try fails, a
tick that ends clean only while gitlab.manamesh.org does not answer and the press's note on this
repo's `press-note/away` branch, fetched on an earlier tick, holds. Any other failure fails the unit
and reds `hosts_nixci`, as before (manamesh [[forgepi-self-update-round-retry]]).
**A GitLab that starts with the box is waited for**: in the box's first 15 minutes after its boot, a
gitlab.manamesh.org that does not answer is tried every 30 s until it answers or those minutes are
up, and only then judged as above — after a power cut or the off button, nixci's tick no longer gives
up before msa2's GitLab has started (estate-lib's `press-note.nix`, «THE BOX'S OWN START»; manamesh
[[self-update-gives-up-at-estate-start]]).
**A landing that fails is tried again, and says so.** A landing the box cannot build or set up fails the
tick, `hosts_nixci` turns red on the failed unit, and the next tick tries the same commit again: nothing
is quarantined and nothing is rolled back. The unit's stop step leaves a receipt in
`/var/lib/nixci/state/failed` — the commit, `stage` or `switch`, the tries in a row, when, and how the
unit ended — which the next apply that goes through takes away, and which the press's lane prints as
`failed=` (estate-lib's `self-update.nix`, THE RECEIPT; manamesh [[self-update-failed-receipt]]).
**A press merge only stages** (manamesh ADR-0101, [[press-one-order]]): the estate press reboots every
box in one order, this one right after msa2, and nothing may go live before its backups. Its squash
message carries the stage marker (estate-lib's `press-note.nix`, `stageMarker`), and when the marker is
anywhere in what a tick brings — the whole running..target range, so a commit on top of a press merge
cannot take it live — the tick runs `nixos-rebuild boot` and writes `staged` and `staged_top` under
`/var/lib/nixci/state`. Every tick after that stops at the stage, and the kernel's check waits too: the
box reboots when the press says, not before. Booted into it, the tick writes `applied` and the stage's
files go. A landing without the marker switches, as ever.
Changes arrive as MRs gated on msa2's `manamesh-ci` lane — a broken runner here
structurally cannot block its own fix (the un-wedge property, demonstrated at the
move: this very change gated green with the box's runner service deliberately
stopped). **Package updates**: the estate press resolves this repo (manamesh
[[update-one-press]] — a resolve sibling since 2026-08-19): one press runs a full
`nix flake update` here and lands it as its own gated, sha-pinned MR on msa2's
lane. (The press-fired Renovate pair lane this replaced retired 2026-08-18, ADR-0073;
its renovate.json here was deleted 2026-08-22.) A switch may interrupt in-flight CI
jobs — up to four, the runner's `concurrent` — accepted, re-run them. A switch never changes the
running kernel; *Its kernel*, below, does that.

**The runner is GitLab's own release binary** (since 2026-10-27, manamesh
[[gitlab-runner-floor]]): `modules/gitlab-runner-release.nix` pins its version and
GitLab's hash, and the same press moves that pin together with GitLab, in this repo's
press MR beside the lock — the rule lives in manamesh `update-guide.md` §GitLab. Until
then it came from a nixpkgs-unstable input, whose build stood on 19.2.1 from
2026-08-11 while GitLab shipped 19.5, and held both GitLabs on 19.4. What tells when
it goes wrong: the gate builds the pin and runs it, so one that does not run cannot
merge; a binary that does not start reds `hosts_nixci`; a move the press could not
make is named in its receipt. Nothing pages for a runner that merely stops moving
until the forge leaves GitLab's backport window (manamesh `forge-version-watch`) —
that watcher has no runner arm.

Secret rotation: edit the sops file with the admin recipients in `.sops.yaml`,
merge — the timer delivers it. Plaintext staging only ever in the session
scratchpad, never in this checkout (Nextcloud-synced tree).

## Its kernel

A switch never changes the running kernel, so at the end of each self-update tick whose fetch passed,
`nixci-kernel-reboot` compares the kernel, initrd and modules the box booted with the ones installed
(manamesh ADR-0097's amendment). When they differ and no container is running, it gives the new one
**one try**: the newest generation that boots the running kernel becomes the default, the new one
boots once, the runner finishes what it holds and takes nothing new, and the box reboots. A job that
arrives meanwhile waits in GitLab's queue, for about 40 s. Once a tick on the new kernel has fetched
over the mesh with the runner running, the default is cleared.

Each entry is found by what it holds, the `version Generation <N> …` line: 26.11 names the file by a
hash of its text, `nixos-<sha256>.conf`, where 26.05 named it `nixos-generation-<N>.conf` (manamesh
ADR-0097's amendment of 2026-12-06). A generation that no entry holds, or that two hold, gets no try
and is no fallback.

A panic or a failed initrd resets the box and lands back on the running kernel, with nobody there:
59 s dark when it was fired on purpose on 2026-11-02, against 33 s for a clean reboot. Each kernel gets
one try, so a fallback is not undone 15 minutes later. No reboot starts without the one try set and
read back. Its journal says which way every tick went: `journalctl -u nixci-kernel-reboot`. A boot that
fell back wrote no journal of its own, and its panic's last lines are in `/var/lib/systemd/pstore`.

Gatus's `reboot_nixci` follows the estate's reboot rows: pushed only while a debt exists, green under
24 h, paged at the second red, one green when the debt ends. `<k>` is the installed kernel:

| The row says | It means | What to do |
|---|---|---|
| green | Nothing owed, or the debt is under 24 h: the reboot comes at the next idle tick | Nothing |
| `<k>-unbooted-<n>h` | Installed that long, and a container was running or docker unread at every tick | See what is running |
| `<k>-tried-running-<other>` | It was tried and the box is on `<other>`: it fell back, the reboot was refused, or someone chose `<other>` at the console | Break-glass, below; a newer kernel gets its own try |
| `<k>-no-boot-entry` | No entry on the ESP holds the installed generation's line | No reboot starts: `bootctl list` says what the ESP holds |
| `<k>-boot-entry-twice` | More than one entry holds the installed generation's line | No reboot starts until one is left: `bootctl list` |
| `<k>-no-fallback-entry` | No entry on the ESP boots the running kernel: more than 10 landings since it did | No reboot starts. A hand reboot pays it, with no net |
| `<k>-one-try-unset` | The loader's variables could not be set or did not read back | No reboot starts; the next tick tries again |
| `kernel-default-stuck` | On the new kernel, but the default could not be cleared | `bootctl set-default ""` |
| `<k>-tried-unread`, `<k>-boot-entries-unread`, `kernel-facts-unread`, `kernel-default-unread` | A read it needed failed | The journal names it |

A box that never comes back is `hosts_nixci`'s missed heartbeat, which pages at about 22 minutes. This
unit retires when manamesh [[boot-counting]] reaches this box: 26.11's systemd-boot counts boots itself.

## The press's reboot

The press reaches this box through its reboot lane (`modules/press-lane.nix`): `status` while it waits for
the stage, then `reboot`, which starts `nixci-press-reboot` and returns, and the press watches from msa2
for a new boot id and the booted system equal to `staged_top`. The unit is the kernel's script with the
press's turns (Daniel, 2026-11-08: the one try, *"b"*):

- it waits out a self-update tick it lands inside, up to 45 min, then refuses;
- with the kernel, initrd and modules changed, it gives the staged system **one try**, as above — but it
  never defers for a running job: it drains it, as the tick does before its reboot;
- with them unchanged a one try guards nothing, so it reboots plainly into the newest entry, which is
  the staged system — after clearing a default only an earlier try of its own left, and refusing one set
  by hand, or a pending one-shot entry, either of which the reboot would boot instead;
- a kernel tried already, an entry missing, a fact it cannot read: it refuses, and its unit fails, which
  `hosts_nixci` counts. It pushes nothing to `reboot_nixci`: it keeps no debt clock, so no tick would ever
  turn a row it reddened green again.

The lane's `status` says what the unit is doing — `reboot_unit_state`, its run, and `reboot_unit_said`, the
newest line the unit itself wrote (estate-lib's `reboot-lane.nix`) — and each wait and each refusal says a
line. So the press's part 3 waits while it waits out a tick or drains a job, three hours at most from the
send, and holds at this box at once when it refuses, in its own words (manamesh
[[press-reads-reboot-unit]]).

**Firing it by hand**, as before the press first drove it (2026-11-08): merge a commit whose squash
message carries the marker as a line of its own — `Manamesh-Press: stage-only` — and the next tick stages
it (`journalctl -u nixci-self-update`). From msa2, as root, `ssh -i /run/secrets/reboot_trigger_key
reboottrigger@100.94.167.39 status` then shows `staged` and `staged_top`; the same with `reboot` starts
the unit, and a minute later `status` reads a new `boot_id` with `booted` equal to `staged_top`; the tick
after that writes `applied` and the stage's files go.

Its journal says which way it went: `journalctl -u nixci-press-reboot`. A boot that fell back lands on
the old generation while `staged` still names the press's: every tick then waits at the stage, the press
has said red, and the way on is the break-glass below — or a newer press.

## Break-glass

- **No LAN door.** The box takes the mesh's port from the LAN and nothing else — no
  sshd, no ping, on its cable, its Wi-Fi and docker's bridges alike (`configuration.nix`,
  manamesh ADR-0068 #6). Admin SSH is the mesh's.
- **The console is the way in** (Daniel, 2026-10-14): a monitor on HDMI and a USB
  keyboard, log in as `root` with the console passphrase — Daniel keeps it; its
  yescrypt hash is `secrets/console.yaml`. sshd never takes it: it refuses root and
  every password. Rescue and emergency mode ask for the same password.
- **Bad generation:** the systemd-boot menu at the console boots an older one, no login
  needed; from a shell, `nixos-rebuild switch --rollback`.
- **A new kernel that hangs or has no network:** nothing resets it, but no monitor or keyboard is
  needed: hold the power button, press it again, and the next boot takes the default, which is the
  kernel it ran before. A panic or a failed initrd gets there by itself. The default stays on the old
  kernel through later boots, and the box stays there, red on `reboot_nixci`, until a newer kernel
  lands.
- **To boot a kernel that was tried, by hand:** find generation N's entry by what it holds,
  `grep -l '^version Generation <N> ' /boot/loader/entries/nixos-*.conf` — one file, or set nothing —
  then `bootctl set-oneshot <its name>`, `systemctl reboot`. If it comes up healthy, the next tick
  clears the default and the row resolves.
- **To drill the fallback:** manamesh's `docs/runbook-reboot-round.md`, *One try at a new kernel*.
- **Gate wedged:** the gate's recovery is manamesh ADR-0070 §7 — over the mesh, or at
  this console.

## The estate's cache

The box's Nix and both gate lanes ask **harmonia on msa2** before cache.nixos.org (manamesh
ADR-0102, decision 2; estate-lib's `nix-cache.nix` and `gate-image.nix`): msa2's store serves what
it already holds at the LAN's speed, where the route to cache.nixos.org sometimes crawls — a gate
here timed out twice on one 47.5 MB file on 2026-11-10. `configuration.nix` holds the cache's
address once, msa2's host on the mesh, and `modules/forge-runners.nix` hands the same address to
the gate image. The mesh lets this box reach it as a member of `srv_acc_nixcache` (manamesh
`netbird/groups.tf`), and a job container leaves the box as this host, so the same grant covers
the lanes.

- **No new trust.** The box and its jobs trust cache.nixos.org's key and no other; the module
  refuses a system that adds one, and the image's `nix.conf` is written with that key alone. So
  each takes from msa2 what cache.nixos.org signed and what is named by its own content — a
  source tree, an image — and builds the rest itself: a gate's verdict never rests on a build of
  msa2's. `nix flake check` was the exception: it counted a check whose result msa2 held as passed
  without running it — this repo's gate passed the runner pin on msa2's build from 2026-11-14 —
  until each gate ran it with `--print-out-paths` (2026-11-22; `.gitlab-ci.yml`, manamesh
  `docs/runbook-nixcache.md`). Until 2026-11-14 the host trusted msa2's own signature
  too, for a pre-built system that rarely arrived in time (`configuration.nix` has the measurement).
- **Never needed.** With msa2 down or the mesh away a Nix run tries the cache five times, 5 seconds
  each — about half a minute, measured on wallbee on 2026-11-14 — then passes it over and fetches
  from cache.nixos.org as it did before; a download that breaks midway ends in a build. Nothing
  pages when the cache cannot be reached.
- **Reading it.** A landing's journal and a job's log say where each path came from:
  `copying path '…' from 'http://100.94.12.253:5000'` is the cache, `from
  'https://cache.nixos.org'` the internet, `building '…drv'` this box. Whether the cache answers:
  `curl -s http://100.94.12.253:5000/nix-cache-info` on the box, and from a job's seat
  `sudo docker run --rm forge-gate:nix nix --extra-experimental-features nix-command store info --store http://100.94.12.253:5000`.

## The gate's job image and its cache (2026-09-04)

Two design notes, recorded here because both are new to the estate (manamesh
[[gate-image-nix-cache]], the task's Log has the measurements):

The recipe (`gate-image.nix`) and the volume's module (`nix-cache-volume.nix`) are estate-lib's since
2026-10-30, when msa2's edgewalk lane took the same shape (manamesh ADR-0096); this repo hands them its
nixpkgs, the volume, the tag and the runner's unit.

**Static nix in a container, outside `/nix`.** Every forge gate job runs in
`forge-gate:nix`, built by estate-lib's `gate-image.nix` from this repo's nixpkgs and
docker-loaded at every converge. The image is a root layer only: a static busybox, a static
bash and a static nix are *copied* into `/bin` (the real binaries — `nixStatic`'s own
`bin/` is links into its component package, and a link into the store would dangle), the
CA bundle is a real file under `/etc/ssl/certs`, and `/etc/nix/nix.conf` keeps the
official image's contract (`sandbox = false`, `build-users-group = nixbld`, 32 build users),
the settings every estate Nix runs with, from estate-lib's `nix-settings.nix` (HTTP/2 off), and
the estate cache's lines («The estate's cache»).
Nothing in the image resolves into `/nix/store`, so a volume mounted over `/nix` can never
hide a piece the job needs — the failure that held the estate press's gate-image line
(`shell not found`, 2026-09-04: gitlab-runner's shell probe found no real `/bin/bash` or
`/bin/sh` under a volume seeded from an older image). Every tool a job needs beyond a shell
comes from the gated repo's own nixpkgs (`nix shell --inputs-from .`), git included. The
nix version is this repo's `flake.lock` and moves on every estate press; the gated repos
name no image at all (a job that names none gets the runner's default).

**The volume is a cache, and the roots say what stays warm.** `forge-gate-nix` is a
docker named volume mounted over `/nix` for every job of both lanes — forge-gate's, and since
2026-11-14 forgebee-gate's (named forgepi-gate until 2026-11-22), forgebee's gate, which started every run on an empty store until then
(Daniel: one volume and one collector) — (unkeyed since
2026-09-04 — the three pin-keyed volumes before it were snapshots of a job image and
were deleted once). Docker seeds an *empty*
named volume from the image's own `/nix`, so `forge-gate-nix-volume.service` creates it
and makes it non-empty (`/nix/var/nix/gcroots/gate`) before the runner takes a job — no
image can snapshot itself into it. A gated repo's job may root what its pipeline built under
`/nix/var/nix/gcroots/gate/<sha>/` — manamesh's `flake-check` does, and its
`ci/forge-gate.yml` says what it keeps; `forge-gate-nix-gc.timer` (Mon
02:30, after the estate GC) keeps the newest six pipeline root dirs and runs
`nix-collect-garbage` *through the loaded image* (`docker run --rm -v <volume>:/nix
forge-gate:nix`), deferring while a job that mounts this volume is live, and collecting nothing if no root exists. The receipt is
`/var/lib/forge-gate-nix-gc/receipt.json` (`manamesh.nixCacheVolume.receipt`, the one spelling
the collector and the publisher read); there is no Gatus row — a failed run is a failed unit
on `hosts_nixci`, and the publisher reds `forge-gate-nix-gc-timer-*` / `-overdue` (eight days)
for a collector that stopped firing, and `-receipt-absent` / `-receipt-unread` for a receipt it
cannot find or read. Reset lever: `docker volume rm` with the runner
stopped, priced at one cold run — and a cold run is the box's heaviest job class: nix's
own realisation state scales with the number of missing paths (measured 2026-09-04: killed
at 5g with 4.9 GB anonymous memory, 7.2 GiB after 829 builds under 8g). The runner is
sized for that since the same day (Daniel): a 12g per-job cap — fewer, bigger jobs —
instead of the bot era's five slots and small caps, two slots then and four since
2026-11-15, when a pipeline's lints queuing beside flake-check cost more than the memory
tail; `forge-runners.nix` carries the arithmetic.

## Install (from NixMain)

> Wipes the box's SSD. nixci is stateless — always acceptable.

The only `--extra-files` payload is the **host ssh key** (its age identity is
already a `.sops.yaml` recipient, so secrets decrypt on first boot — stage from the
scratchpad, never from this checkout):

```sh
nixos-anywhere --flake .#nixci \
  --extra-files "$SCRATCH/extra-files" \
  root@<INSTALLER_IP>
# $SCRATCH/extra-files/etc/ssh/ssh_host_ed25519_key{,.pub}, key 0600
```

Do **not** pass `--generate-hardware-config`; filesystems are owned by `disko.nix`.

## After install

1. NetBird enrolls with the sops setup key (one-time; agent state persists).
2. The GitLab runners poll both instances with their sops auth tokens; confirm with
   `gitlab-runner verify` or the `hosts_nixci` Gatus tile going green.
3. manamesh-side (separate PRs there): tofu peer/ACL (Gatus push + admin SSH).
