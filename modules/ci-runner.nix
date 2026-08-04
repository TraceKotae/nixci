{ config, lib, pkgs, ... }:
# The manamesh GitHub Actions runners — the reason nixci exists (manamesh ADR-0057).
#
# ALL manamesh workflows run here (flake-check gate incl. advance-deploy, renovate,
# kestra-flows): self-hosted minutes are free, so run count stops mattering and the
# ADR-0056 rebase pump can run as hot as the train wants. The cloud lane survives
# only as flake-check's manual workflow_dispatch override (break-glass when this box
# is down and a merge must gate NOW — also the un-wedge path, since nixci's own
# config repo deliberately gates on cloud, see .github/workflows/flake-check.yml).
#
# FOUR runner attrs ⇒ up to four CI jobs in flight, widening the 3-slot call of
# 2026-08-01 (which itself amended ADR-0057's strictly-serial one). Four is not a
# round number: flake-check fans out EXACTLY four wide — check + tofu-check +
# sops-guard + gatus-config submit together, then advance-deploy needs all four —
# so at three slots every single gate run strands one job for a full job-length.
# Re-measured 2026-08-02 over the 3-slot era (964 jobs / 22.2 h of GitHub records):
#
#   slot utilisation           8.1 %      CPU pressure (PSI) since boot   0.23 %
#   wall clock fully idle       85 %      memory pressure / OOM kills     0 / 0
#   median job                  18 s      median QUEUE wait                 76 s
#   all three slots busy       2.3 %      p90 QUEUE wait                   209 s
#   peak `nix flake check`    1.93 GiB    peak load1 during a job    0.47 of 4 cores
#
# Jobs still wait ~4x longer than they run while the box idles 85 % of the time:
# 26.3 h of accumulated queue wait against 5.4 h of actual job time, 95 % of it
# contention rather than the nightly reaper window. This was never a CPU or RAM
# ceiling — `nix flake check` is eval-dominated and substitution-bound via ADR-0060's
# cache, so one job costs ~1 core and ~2 GiB. Four fit: 4 x 1.93 + 0.85 baseline =
# 8.6 GiB of 15 GiB (57 %), ~2 of 4 cores at the measured per-job load.
# Replaying the real arrivals through a c-slot queue: p50 queue wait 48.5 s -> 24.5 s,
# p90 175 s -> 112 s, total 18.9 h -> 10.9 h (-42 %). FIVE would buy only the burst
# tail (p90 78 s) and match no fan-out — four is where the shape stops paying.
#
# Scaling out also HIDES the ephemeral re-registration tax instead of paying it
# serially — one runner re-registers while another works — which is why this beats
# dropping `ephemeral` to reclaim that 42 %. Ephemeral stays; it is the security
# posture, and on a box where the docker socket is root-equivalent it is not
# negotiable for a latency win.
#
# Memory is deliberately UNCAPPED (MemoryMax=infinity, the module default): a job
# would have to hit ~2.5x its measured peak to exhaust RAM, with 7.7 GiB of zram
# behind that. A cap near the real peak would push nix's GC heap into zram and make
# jobs mysteriously SLOW rather than fail cleanly — worse than no cap (Daniel,
# 2026-08-01). If back-pressure is ever wanted, MemoryHigh (a throttle that never
# invokes the OOM killer) is the knob, not MemoryMax.
#
# Nix build parallelism stays UNCAPPED for the same reason (`cores = 0`,
# `max-jobs = auto`). `cores` bounds threads WITHIN one derivation, `max-jobs` bounds
# concurrent derivations — so pinning a job to one core needs BOTH set to 1, and that
# taxes the common case (a job alone with the whole box, 85 % of wall clock) to bound
# a rare one. What actually builds here is host-closure glue — system-units, activate
# and friends, ~700-1200 trivial derivations a day that no cache can hold — and
# nix-daemon burned 72 s of CPU across 65 min of uptime: this lane is substitution-
# bound, not compute-bound. CPU oversubscription time-slices rather than fails. PSI is
# the witness if that stops being true, and `max-jobs` — which bounds concurrent build
# MEMORY, the scarce thing — is the knob then, not `cores` (Daniel, 2026-08-02).
#
# Trust posture vs msa2's runner: same ephemeral + DynamicUser sandbox, same
# masked-PAT handling (the module's root ExecStartPre copies the token, then
# InaccessiblePaths hides both copies from the job) — but WITH docker (see
# configuration.nix). What a hostile job could reach on this box: the docker
# socket (root-equiv HERE, persistence on a stateless rebuildable host), and the
# mesh within nixci's ACL (Gatus push + nothing). What it cannot reach: the host
# age key, the PAT, the deploy key (/run/secrets is 0400 root; the job user is
# dynamic and unprivileged) — and no estate secret exists on this box at all.
let
  # The ATTR name is what each runner registers under (`--name nixci` / `nixci2` /
  # `nixci3` / `nixci4`) AND what keys its StateDirectory + RuntimeDirectory. These
  # MUST stay distinct: `replace = true` means same-named registrations evict each
  # other, so runners sharing one name would fight over a single GitHub registration
  # instead of serving separate job slots.
  runnerNames = [ "nixci" "nixci2" "nixci3" "nixci4" ];

  # One definition, three instances — identical by construction, so a slot can never
  # drift into being subtly different from its siblings.
  mkRunner = _name: {
    enable = true;
    url = "https://github.com/TraceKotae/manamesh";
    tokenFile = config.sops.secrets.github-runner-pat.path;
    ephemeral = true; # one job per registration: deregister + wipe state + re-register after EVERY job
    replace = true; # a crash mid-job leaves a stale same-name registration; never let it block the next one
    # The label manamesh workflows target via runs-on. All three carry it, so
    # `runs-on: nixci` dispatches to whichever slot is free.
    extraLabels = [ "nixci" ];
    # The job PATH is a dependency surface: every entry is a promise manamesh
    # workflows may rely on, so it holds only what something DEMONSTRABLY needs.
    # unzip + nodejs lived here purely for setup-opentofu (extraction, and the node
    # shim it installed as `tofu`); manamesh#812 replaced that action with
    # `nix shell --inputs-from . nixpkgs#opentofu`, so both left with it.
    # JS actions are unaffected — they run on the runner's OWN bundled node, proven
    # by the maiden run, where checkout succeeded before 8f44f67 put node here.
    extraPackages = [
      pkgs.docker # docker CLI on the job PATH (renovate action, kestra validate)
    ];
    serviceOverrides = {
      # msa2 lessons carried over verbatim: restart on ANY exit (a crashed listener
      # strands jobs behind a dead slot), and 5s — not the module's 30s — because
      # RestartSec paces the SUCCESS path too (every post-job re-registration), and
      # a wide gap shows up as "runner offline" to GitHub.
      Restart = lib.mkForce "always";
      RestartSec = 5;
      # Docker socket access for the job — the one deliberate departure from msa2's
      # posture, documented in configuration.nix.
      SupplementaryGroups = [ "docker" ];
    };
  };
in
{
  # Fine-grained PAT (Administration:RW on TraceKotae/manamesh — plus nixsurfer if
  # its CI ever moves here), used ONLY to mint per-job registration tokens: an
  # ephemeral runner re-registers after every job and raw registration tokens
  # expire hourly. Rotation = edit sops + merge; self-update delivers it. One PAT
  # serves all four runners — it mints per-job tokens, so there is nothing to shard.
  sops.secrets.github-runner-pat = { };

  services.github-runners = lib.genAttrs runnerNames mkRunner;
}
