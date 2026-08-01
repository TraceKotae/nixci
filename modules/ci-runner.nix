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
# THREE runner attrs ⇒ up to three CI jobs in flight, AMENDING the original
# strictly-serial call (Daniel, 2026-08-01). The serial lane was never CPU- or
# RAM-bound — it was latency-bound on its own queue. Measured on this box across
# 6.1 h of uptime / 159 jobs, plus a live job sampled at 1 s:
#
#   utilisation of uptime     14.5 %      CPU pressure (PSI) since boot   0.23 %
#   median job                  18 s      median QUEUE wait                103 s
#   peak `nix flake check`    1.93 GiB    peak load1 during a job    0.47 of 4 cores
#   per-job re-registration   ~14.5 s  =  42 % of ALL serial pipeline time
#
# So jobs waited ~6x longer than they ran while the box sat idle. `nix flake check`
# is eval-dominated — single-threaded, and substitution-bound via ADR-0060's cache
# rather than compute-bound — so one job costs ~1 core and ~2 GiB. Three fit inside
# 4 cores / 15 GiB with room to spare: 3 x 1.93 + 0.85 baseline = 6.6 GiB (44 %).
# Simulated against real arrival times, 3 runners take p90 queue wait 289 s -> 42 s
# and drain the worst observed burst (36 jobs) in 1.8 min instead of 8.1.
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
  # `nixci3`) AND what keys its StateDirectory + RuntimeDirectory. These MUST stay
  # distinct: `replace = true` means same-named registrations evict each other, so
  # three runners sharing one name would fight over a single GitHub registration
  # instead of serving three job slots.
  runnerNames = [ "nixci" "nixci2" "nixci3" ];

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
    extraPackages = [
      pkgs.docker # docker CLI on the job PATH (renovate action, kestra validate)
      pkgs.unzip # setup-opentofu's tool-cache extraction (the tofu-check gate job)
      pkgs.nodejs # setup-opentofu installs `tofu` as a node SHIM invoked by run-steps (maiden-run 127: `env: 'node': No such file or directory`)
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
  # serves all three runners — it mints per-job tokens, so there is nothing to shard.
  sops.secrets.github-runner-pat = { };

  services.github-runners = lib.genAttrs runnerNames mkRunner;
}
