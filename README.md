# nixci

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
> runner must never gate its own fix). The gate is msa2's untagged `manamesh-ci`
> lane (`.gitlab-ci.yml`); ADR-0057 §5's `ubuntu-latest` lane is retired. The
> GitHub copy is frozen — read-only history, archived at manamesh's
> forge-cut-github.

Shape: the [nixsurfer](https://github.com/TraceKotae/nixsurfer) standalone-repo
pattern (own flake, disko, `nixos-anywhere`), stripped headless, with two deltas:
**sops-in-repo secrets** (manamesh ADR-0009 model — rotation must arrive as a
commit, since day-2 is unattended) and an **unattended self-update timer** instead
of the login-consent engine.

Flake host: `nixosConfigurations.nixci` — NixOS 26.05, `x86_64-linux`.

## Files

| File | Purpose |
|------|---------|
| `flake.nix` | Inputs (nixpkgs 26.05, disko, sops-nix) + the `nixci` host; stamps `configurationRevision`. |
| `configuration.nix` | systemd-boot, LAN-only (wifi deliberately dark), hardened SSH, sops, NetBird agent, docker. |
| `hardware-configuration.nix` | Hand-authored from a live audit (Alder Lake-N AHCI, r8169 GbE, UEFI). |
| `disko.nix` | Wipes the SATA SSD: 1 GiB ESP + ext4 root. Stateless box — nothing to back up. |
| `.gitlab-ci.yml` | The gate: `flake check` + explicit toplevel eval, UNTAGGED on msa2's `manamesh-ci` lane — never this box's own runner. |
| `modules/forge-runners.nix` | The two GitLab gate runner entries (forge instance runner + msa2's `nix`-tagged lane) — docker executor, never shell. |
| `modules/health-publisher.nix` | Hourly dead-man's-switch push to Gatus: disk, failed units, `gitlab-runner` active, and the forge registration via `runners/verify`. |
| `modules/self-update.nix` | q15min at :14/:29/:44/:59 UTC: pull `main` from msa2's GitLab (read-only deploy token over the mesh) + `nixos-rebuild switch` on new rev. |
| `modules/estate-gc.nix` | Weekly GC, Mon 02:30 (manamesh ADR-0079): generations 30d + keep-2 floor, store GC, receipt + Gatus `gc_nixci-gc` verdict. No docker phase (job images are re-pullable cache). |
| `secrets/nixci.yaml` | sops ciphertext: NetBird setup key + Wi-Fi PSK env. (`github-runner-pat` and the retired `nixci-deploy-key` were swept out 2026-08-10.) |
| `secrets/gitlab.yaml` | sops ciphertext: the self-update deploy-token pair (username + secret). |
| `secrets/forge-runners.yaml` | sops ciphertext: the two GitLab runner auth-token env files. |
| `keys/nixmain.pub` | NixMain's SSH key, trusted for admin/recovery. |

## How updates work (day-2)

There is no attended step. `nixci-self-update.timer` pulls this repo every 15 min —
at :14/:29/:44/:59 UTC, phase-locked *behind* msa2's estate-cache builder (:07/15,
manamesh ADR-0060, which prebuilds this repo's main from the same GitLab origin),
so a new rev is virtually always already served warm from the cache — and switches
when `main` moves. (Plus `OnBootSec=2min`, to converge fast after a reboot.)
Changes arrive as MRs gated on msa2's `manamesh-ci` lane — a broken runner here
structurally cannot block its own fix (the un-wedge property, demonstrated at the
move: this very change gated green with the box's runner service deliberately
stopped). **Package updates**: the estate press resolves this repo (manamesh
[[update-one-press]] — a resolve sibling since 2026-08-19): one press runs a full
`nix flake update` here and lands it as its own gated, sha-pinned MR on msa2's
lane. `gitlab-runner` rides nixpkgs-unstable in that lock, deliberately — stable's
ceiling is a full major behind the 19.x servers this box gates; msa2's skew
watcher pages if the runner falls out of the servers' window. (The press-fired
Renovate pair lane this replaced retired 2026-08-18, ADR-0073; its renovate.json
here was deleted 2026-08-22.) A switch may interrupt in-flight CI jobs — up
to four GitLab jobs — accepted, re-run them.

Secret rotation: edit the sops file with the admin recipients in `.sops.yaml`,
merge — the timer delivers it. Plaintext staging only ever in the session
scratchpad, never in this checkout (Nextcloud-synced tree).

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
