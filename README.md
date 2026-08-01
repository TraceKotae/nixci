# nixci

NixOS configuration for **nixci** — the manamesh estate's dedicated GitHub Actions
runner (manamesh **ADR-0057**): a Beelink Mini S (Intel N100, 4c, 16 GB RAM, 512 GB
SATA SSD, GbE) that runs **all** of manamesh's workflows so cloud Actions minutes stop
existing as a constraint, and msa2 sheds its co-hosted gate runner (ADR-0024 lane).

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
| `modules/ci-runner.nix` | The manamesh runners: three slots, shared label `nixci`, docker-capable. |
| `modules/self-update.nix` | q15min at :14/:29/:44/:59 UTC: pull `main` (read-only deploy key) + `nixos-rebuild switch` on new rev. |
| `secrets/nixci.yaml` | sops ciphertext: runner PAT, NetBird setup key, deploy key. |
| `keys/nixmain.pub` | NixMain's SSH key, trusted for admin/recovery. |

## How updates work (day-2)

There is no attended step. `nixci-self-update.timer` pulls this repo every 15 min —
at :14/:29/:44/:59 UTC, phase-locked *behind* msa2's estate-cache builder (:07/15,
manamesh ADR-0060), so a new rev is virtually always already served warm from the
cache — and switches when `main` moves. (Plus `OnBootSec=2min`, to converge fast
after a reboot.) **Package updates**: weekly Renovate bumps
`flake.lock` Friday evening and automerges once the **cloud** `flake check` gate is
green — the gate stays on `ubuntu-latest` on purpose (a broken nixci must not gate
its own fix; cost ≈ 30 min/month). A switch may interrupt in-flight CI jobs — up to
three at once now that the runner has three slots — accepted, re-run them.

Secret rotation: edit `secrets/nixci.yaml` with sops (admin recipients in
`.sops.yaml`), merge — the timer delivers it. Plaintext staging only ever in the
session scratchpad, never in this checkout (Nextcloud-synced tree).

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
2. The runner registers against `TraceKotae/manamesh` with label `nixci` — verify
   under repo → Settings → Actions → Runners.
3. manamesh-side (separate PRs there): tofu peer/ACL (Gatus push + admin SSH),
   workflows `runs-on: nixci` flip, msa2 `ciRunner` retirement.
