{ config, lib, pkgs, ... }:
# The manamesh GitHub Actions runner — the reason nixci exists (manamesh ADR-0057).
#
# ALL manamesh workflows run here (flake-check gate incl. advance-deploy, renovate,
# kestra-flows): self-hosted minutes are free, so run count stops mattering and the
# ADR-0056 rebase pump can run as hot as the train wants. The cloud lane survives
# only as flake-check's manual workflow_dispatch override (break-glass when this box
# is down and a merge must gate NOW — also the un-wedge path, since nixci's own
# config repo deliberately gates on cloud, see .github/workflows/flake-check.yml).
#
# ONE runner attr ⇒ at most one CI job in flight, EVER — everything strictly serial
# (Daniel, 2026-07-28: same queue-beats-overflow call as msa2's ADR-0024 lane). A
# 7-PR pump burst re-greens serially in ~10-15 min, comfortably inside the train's
# hourly tick. Scaling out would mean adding runner attrs — deliberately not done.
#
# Trust posture vs msa2's runner: same ephemeral + DynamicUser sandbox, same
# masked-PAT handling (the module's root ExecStartPre copies the token, then
# InaccessiblePaths hides both copies from the job) — but WITH docker (see
# configuration.nix). What a hostile job could reach on this box: the docker
# socket (root-equiv HERE, persistence on a stateless rebuildable host), and the
# mesh within nixci's ACL (Gatus push + nothing). What it cannot reach: the host
# age key, the PAT, the deploy key (/run/secrets is 0400 root; the job user is
# dynamic and unprivileged) — and no estate secret exists on this box at all.
{
  # Fine-grained PAT (Administration:RW on TraceKotae/manamesh — plus nixsurfer if
  # its CI ever moves here), used ONLY to mint per-job registration tokens: an
  # ephemeral runner re-registers after every job and raw registration tokens
  # expire hourly. Rotation = edit sops + merge; self-update delivers it.
  sops.secrets.github-runner-pat = { };

  services.github-runners.nixci = {
    enable = true;
    url = "https://github.com/TraceKotae/manamesh";
    tokenFile = config.sops.secrets.github-runner-pat.path;
    ephemeral = true; # one job per registration: deregister + wipe state + re-register after EVERY job
    replace = true; # a crash mid-job leaves a stale same-name registration; never let it block the next one
    extraLabels = [ "nixci" ]; # the label manamesh workflows target via runs-on
    extraPackages = [
      pkgs.docker # docker CLI on the job PATH (renovate action, kestra validate)
      pkgs.unzip # setup-opentofu's tool-cache extraction (the tofu-check gate job)
      pkgs.nodejs # setup-opentofu installs `tofu` as a node SHIM invoked by run-steps (maiden-run 127: `env: 'node': No such file or directory`)
    ];
    serviceOverrides = {
      # msa2 lessons carried over verbatim: restart on ANY exit (a crashed listener
      # strands the whole queue behind the single runner), and 5s — not the module's
      # 30s — because RestartSec paces the SUCCESS path too (every post-job
      # re-registration), and a wide gap shows up as "runner offline" to GitHub.
      Restart = lib.mkForce "always";
      RestartSec = 5;
      # Docker socket access for the job — the one deliberate departure from msa2's
      # posture, documented in configuration.nix.
      SupplementaryGroups = [ "docker" ];
    };
  };
}
