{ config, lib, pkgs, estate-lib, ... }:
# The GitLab gate runners — manamesh ADR-0070 §5 as revised 2026-08-08: nixci is the
# estate's ONE architecture gate box, running two runner entries against two instances:
#
#   forge-gate    -> forge.manamesh.org    instance runner: every architecture repo
#                                          hosted on the forge
#   forgebee-gate -> gitlab.manamesh.org   instance runner `nixci-runner`, tag `nix`:
#                                          forgebee's gate, the forge box's repo living
#                                          beside msa2's workloads (the 2026-11-22 addendum)
#
# EXECUTOR: docker, never shell — Daniel 2026-08-08: no unbounded shell execution in
# CI. A shell job would run with this box's ambient reach (LAN position, mesh identity,
# state shared across jobs); a docker job gets a throwaway filesystem and a bounded
# network (MANAMESH-LAN below). Jobs get NO docker socket — the runner service holds it
# to spawn containers, nothing mounts it inward. That was deliberately TIGHTER than the
# Actions slots, which handed the socket to every job; those are gone as of 2026-08-10
# (manamesh nixci-github-runner-retire), so this is now simply the posture of the box.
#
# NIX WITHOUT SHELL — and without the host store. Jobs run PLAIN nix inside the
# digest-pinned image with a per-job ephemeral store: the exact shape forgepi's gate
# has run proven on msa2's untagged lane (its .gitlab-ci.yml header holds the record).
# An eval-only gate pays ~tens of MB of flake-input source fetches per run and builds
# no closures — the cost msa2's lane already pays happily. Deliberately NO
# /nix/store:ro mount and NO nix-daemon socket (the first draft carried both, caught
# pre-merge-of-any-job): a bind-mounted host store SHADOWS the image's own /nix/store,
# where a nix image keeps every binary it has — total breakage — and the daemon socket
# would make container uid 0 a TRUSTED nix client (store-poisoning surface). No mount,
# no trust question: this runner's jobs cannot touch the host store at all.
#
# THE CHILD-7 REVISIT, DECIDED (Daniel, 2026-08-08, with the manamesh gate port):
# forge-gate gains a PERSISTENT /nix volume (pin-keyed, below). The manamesh gate
# BUILDS every host toplevel, and on a per-job ephemeral store each of the hundreds
# of runs ahead would re-substitute the full closure union (~5 GB) from
# cache.nixos.org — a structural cost, not a measurement question. The volume makes
# runs delta-only: the same economics as the Actions lane's warm host store, without
# reintroducing the daemon socket. forgepi-gate and every other eval-only job stay
# ephemeral — the paragraph above remains their record. The OTHER knob once named
# here — substitution from the estate nixcache (containers NAT as this host, which
# srv_acc_nixcache already covers — an extra_hosts pin away) — is deliberately NOT
# taken: with a warm volume the residual delta traffic is small, and ADR-0060 keeps
# that cache out of load-bearing paths.
#
# Registration is the auth-token flow: tags/untagged/protected live on the runner
# RECORD (minted in the UI: tag `nix`, untagged off, protected off); the sops env
# files carry CI_SERVER_URL + CI_SERVER_TOKEN. Tokens rotate by re-mint + sops edit +
# merge.
#
# ADDENDUM 2026-09-04 (manamesh [[gate-image-nix-cache]], session 35 of
# [[estate-nix-native]]) — THE IMAGE IS THIS BOX'S OWN BUILD, AND THE VOLUME IS ONLY A
# CACHE. The two paragraphs above stay as the record of what was decided; two of their
# premises are retired, both measured the morning the estate press first moved the gate
# image (nixos/nix 2.34.8 -> 2.35.2):
#   * "digest-pinned image, bump opportunistically" — the pin lived in TWO homes (this file
#     and every gated repo's CI file) and had drifted 19 days without anyone seeing it;
#   * "the name is DERIVED from the pin because the profile lives inside the volume" — the
#     volume was a SNAPSHOT of the first image that mounted it (docker seeds an empty named
#     volume from the image's own /nix), so the moved image's /bin/sh dangled under it and
#     eleven manamesh gate jobs died at the runner's own shell probe with `shell not found`.
# Now the default job image is `forge-gate:nix` — estate-lib's gate-image.nix, static tools
# copied OUTSIDE /nix, no store layers, its nix THIS repo's nixpkgs, docker-loaded by
# modules/ci-images.nix at every converge — so the volume can never hide it, and the volume
# (estate-lib's nix-cache-volume.nix) is created non-empty by the box, rooted per pipeline by
# manamesh's flake-check and collected weekly. A job that names no `image:` gets the box's
# build; that is every architecture gate since 2026-09-04. The estate press moves this
# box's flake.lock, so the gate's nix version now moves on every press and is named in the
# receipt's `siblings:` clause — one home, moved by the machinery.
#
# ADDENDUM 2026-11-14 (manamesh [[harmonia-store]], ADR-0102 decision 2) — BOTH LANES ASK THE
# ESTATE'S CACHE FIRST, AND SHARE ONE /nix. Two more of the paragraphs above are the record of
# what was decided and no longer what runs:
#   * "substitution from the estate nixcache … is deliberately NOT taken" (Daniel, 2026-08-08) is
#     replaced by ADR-0102: the gate image's nix.conf names harmonia on msa2's host beside
#     cache.nixos.org, by the address configuration.nix holds — a job container rides public
#     resolvers and reaches the mesh as this host, whose membership of `srv_acc_nixcache` covers
#     it (measured 2026-11-14: a job-shaped container reached msa2:5000). A job trusts
#     cache.nixos.org's key alone, the only key estate-lib's gate-image.nix writes, so a gate's
#     verdict never rests on a build of msa2's; with msa2 away a job fetches from cache.nixos.org
#     as before.
#   * "forgepi-gate and every other eval-only job stay ephemeral": forgepi-gate — forgebee's gate
#     since forgepi retired — mounts the same `forge-gate-nix` volume forge-gate does (Daniel,
#     2026-11-14: one volume and one collector, not a second of each). Its job started every run
#     on an empty store and timed out on a slow night (2026-11-10). The collector already waits
#     behind any container that mounts the volume, whichever lane started it.
#
# ADDENDUM 2026-11-22 (manamesh [[nixci-improvements]] #4) — `forgepi-gate` IS `forgebee-gate`. The
# entry kept forgepi's name after forgebee took forgepi's place, and the paragraphs above keep it as
# the record; it is named after the box whose repo it gates now. GitLab's record was never forgepi's
# alone: on msa2's GitLab it is instance runner 4, `nixci-runner`, tag `nix`, and the rename leaves
# it as it is — the module registers the new name with the same token and unregisters the old name's
# runner manager, the path every change to an entry takes (this box's journal, 2026-11-14 and -15).
# The secret's key in secrets/forge-runners.yaml stays `forgepi-runner-env` until the token's next
# rotation: renaming it there is a sops edit for a word.
#
# ADDENDUM 2026-12-04 (manamesh [[nixci-gate-jobs-own-resolver]], session 15 of
# [[boxes-stay-on-mesh]], ADR-0105) — EVERY JOB ON A DOCKER NETWORK OF ITS OWN. Until this day every
# job rode docker's default bridge, where docker cannot reach this box's resolver: it drops a
# loopback server there and falls back to Google's pair (moby's resolvconf.go,
# `TransformForLegacyNw`), so the jobs kept docker's pin to Cloudflare and Quad9 (configuration.nix).
# Both entries now set FF_NETWORK_PER_BUILD in `[runners.feature_flags]` (mkGate's
# registrationFlags): the runner makes a bridge network for each job, puts the job's containers on
# it, its services reached by their aliases through docker's resolver there, and removes it at the
# job's end — GitLab's recommended mode, since docker deprecated the container links the default
# leaned on (GitLab Runner's docker-executor docs). In that section no job's variables can turn the
# flag off (its feature-flag docs: the section comes first, a CI variable after it). On such a
# network docker asks the servers in this box's resolv.conf from the host's side — resolved, so
# unbound — unless docker's own servers are set. Each network takes a /24 of `containerPool`, which
# the fence keys on as on docker0, and a job's bridge is `br-<id>`, which manamesh's LAN read-back
# counts as a container's side. A runner killed mid-job — by a switch that restarts it — leaves
# that job's network behind and nothing collects it; the pool holds 4096 of them.
# THE SECOND HALF, the same day: docker's own servers went (configuration.nix), so a job asks
# this box's resolved through the host — unbound for public names, NetBird's agent on wt0 for the
# mesh's — and the two mesh names a job reaches it looks up the same way: their pins in
# `dockerExtraHosts` went with docker's (Daniel: "1. a"). A job can now resolve the mesh's names
# this box holds; that grants no reach, since a job leaves the box as this host and reached the
# same peers by address before (manamesh ADR-0068). estate-lib's own-resolver.nix refuses docker's
# own servers on a box that runs it, so a pin put back cannot merge.
let
  # The default job image: this box's own build, loaded under a FIXED tag (header addendum;
  # estate-lib's gate-image.nix is the recipe, modules/ci-images.nix the loader). One value, read
  # by the runner entries, the loader and the cache module — never spelled twice.
  # Handed the estate cache's address, the one configuration.nix sets (header addendum of
  # 2026-11-14): the image's nix.conf then asks the cache as this box's own daemon does.
  gateImageDrv = import "${estate-lib}/gate-image.nix" { inherit pkgs; cache = config.manamesh.nixCache.url; };
  gateImage = "${gateImageDrv.imageName}:${gateImageDrv.imageTag}";

  # forge-gate's persistent /nix cache (the header's child-7 decision, on its new terms —
  # estate-lib's nix-cache-volume.nix). A NAMED volume, never a host bind path (a named volume
  # is the runner's own idiom and the GC module addresses it by name). UNKEYED since
  # 2026-09-04: the name no longer carries a nix version because the job image keeps
  # nothing under /nix and the volume is only a cache — forge-gate-nix-volume.service
  # creates it and makes it non-empty before the runner starts, so no image can ever seed
  # it. The three pin-keyed volumes it replaced (2.34.8 / 2.35.1 / 2.35.2 — the last one
  # the seeded 98 GB snapshot every gated repo's pinned job relied on until each dropped
  # its image line the same day) were `docker volume rm`'d by hand once, priced at one cold
  # run (the task's Log has the number). Reset lever, unchanged: stop the runner, rm, start.
  gateNixVolume = "forge-gate-nix";

  # The fence's source key AND docker's only address pool (manamesh ADR-0063, as msa2 and
  # forgepi pin it). MANAMESH-LAN matches a container by its source address, so a network
  # docker allocates outside this range would pass the fence: docker's built-in pools run
  # 172.17–172.31 and then continue into 192.168.0.0/16 — the management LAN first, then
  # the IoT network — once fifteen networks exist, and every job makes one since 2026-12-04
  # (header addendum), up to four at a time and any a killed runner left behind. Read by the
  # pin, the assertion and the fence script below.
  containerPool = "172.16.0.0/12";

  mkGate = envSecret: limit: {
    authenticationTokenConfigFile = config.sops.secrets.${envSecret}.path;
    executor = "docker";
    dockerImage = gateImage;
    # A repo's .gitlab-ci.yml cannot pull arbitrary images onto this runner: NAMED
    # repos only, both spellings each — allowed_images matches the job's literal image
    # STRING, and forgepi's gate writes it registry-less; the digest pin lives in each
    # repo's CI file per ADR-0010. The "loosened deliberately, never by accident"
    # clause fired 2026-08-08 (manamesh forge-manamesh-gate port decisions, Daniel):
    # kestra/kestra carries the flow-validation gate (job-in-image — its pin is
    # lockstep-asserted against app/kestra/image.nix by the job itself). The
    # renovate/renovate entries left 2026-08-22 with the pair lane's deletion (bots
    # retired 2026-08-18, ADR-0073 — manamesh [[update-one-press]]'s remnant sweep):
    # a fence narrows back when its venue dies. Still no socket, same egress
    # deny — the fence names image repos, never "any image". It fired again 2026-09-28
    # (Daniel, session 7 of manamesh [[authentik-sign-in]], ADR-0090): goauthentik/server
    # carries the flow walk — job-in-image, kestra's shape: the job runs the recipe's
    # copy of Authentik (lockstep with app/authentik/image.nix) against a scratch
    # PostgreSQL service, so a version move that breaks signing in cannot merge. That
    # service passes because this runner fences no services at all (no
    # dockerAllowedServices, and GitLab's default is every image) — manamesh
    # [[gate-runner-services-fence]] measures that and decides the fence.
    dockerAllowedImages = [
      # The box's own build (the default image; a job may name it too). nixos/nix* is NOT
      # admitted since 2026-09-04, once every gated repo had dropped its pinned image line
      # (manamesh, wallpi, watchpi, buildpi, forgepi): a job that types that pin again is
      # refused BY NAME here — the fence's job — instead of dying at the shell probe under
      # a volume that hides its store. The two versions of one image the fence used to
      # admit are the two homes this session closed.
      "forge-gate*"
      "kestra/kestra*"
      "docker.io/kestra/kestra*"
      "ghcr.io/goauthentik/server*" # one spelling: a ghcr reference always names its registry
    ];
    # No host pins since 2026-12-04 (header addendum): a job looks forge.manamesh.org and
    # gitlab.manamesh.org up as this box does, through its resolver, which NetBird's agent
    # programs with the mesh's names. Until then the jobs asked public resolvers, which hold
    # none of them, and the two names were pinned here as `getent hosts` read them on
    # 2026-08-08 (Daniel, 2026-12-04: "1. a").
    dockerDisableCache = true; # hermetic jobs — no cache volumes shared between runs
    # The one deliberate exception to "no state between runs" on this box, for both lanes since
    # 2026-11-14 (header addenda): dockerDisableCache above still kills the runner's IMPLICIT cache
    # volumes; this explicit /nix volume is a cache only, never a failure mode (estate-lib's
    # nix-cache-volume.nix).
    dockerVolumes = [ "${gateNixVolume}:/nix" ];
    dockerPullPolicy = "if-not-present"; # digest-pinned; no per-job registry round-trip
    # limit is the knob that actually binds — measured 2026-08-13 (manamesh
    # nixci-runner-concurrency): with concurrent=4 live for two days, the daemon never
    # held more than 2 forge jobs because THIS cap sat at 2; every multi-minute gate
    # wait traced to both slots busy (one flake-check + one other). Since 2026-09-04
    # (Daniel's resizing, below at `concurrent`) the entry's limit is the global width
    # for forge-gate and ONE for forgebee-gate: the forge instance carries every
    # architecture gate, the forgebee entry one repo's. The box as a whole is capped by
    # `concurrent` (four job containers since 2026-11-15, two before): forgebee-gate's one
    # job shares those, and waits while forge-gate holds them all.
    limit = limit;
    # Per-job memory ceiling (Daniel's 3g, 2026-08-13; RAISED to 5g 2026-09-01 with a
    # measurement, exactly as the previous sizing prescribed). The heavier job class
    # arrived: manamesh's flake-check now BUILDS craig's store image pre-merge
    # (manamesh !556, [[service-shape-migrate-craig]] — the estate's first in-gate
    # node-monorepo build), and its `next build` step peaks at 1.53 GiB as ONE process
    # (`time -v`, 2026-09-01) on top of the job's ~1.9 GiB warm eval baseline —
    # ~3.5 GiB summed demand; the 3g cap killed it at 137, red and re-runnable, as
    # designed. 5g holds ~1.4 GiB of headroom over the new class (the old sizing's
    # ratio). Eyes open on the arithmetic, updated: 5 x 5g = 25g far EXCEEDS the
    # ~14 GiB available — caps are limits, not reservations; measured co-occurrence of
    # heavy checks is <=2 (2 x 5g fits), and zram (7.7g) backs the tail (systemd-oomd was
    # named here too, and never did: it watches no cgroup on this box — the 2026-11-15
    # paragraph below).
    # A job that hits the cap OOMs visibly in its trace; raise deliberately, with a
    # measurement — this line's own history is the procedure.
    # RAISED to 8g and then 12g on 2026-09-04, with a measurement each time (manamesh
    # [[gate-image-nix-cache]], then Daniel's resizing of the whole runner — see
    # `concurrent` below). The first COLD run of manamesh's flake-check on the fresh
    # `forge-gate-nix` volume — every path of the three toplevels' closure union missing —
    # was OOM-killed at 5g after 28 min with 28 GB fetched: the kernel's record names the
    # `nix` process itself at anon-rss 4.92 GB, not a build child; under 8g the run that
    # finished read 6.45 GiB after 355 builds and 7.21 GiB after 829, ~3 MB per derivation
    # realised on top of an evaluation baseline that is NOT the 1.9 GiB the paragraph
    # above measured on 08-13 — the twelve lane-1 containers landed since, each an inner
    # NixOS evaluation inside the same process (samples during a warm run read
    # 0.55–2.41 GiB across concurrent jobs, not a clean baseline; manamesh
    # [[gate-realisation-memory]] measures it and reshapes the gate so one process never
    # holds the whole estate). 12g is the interim: the width above was TWO, so one cold or
    # big-bump flake-check at the cap beside one warm or eval-only job (<= ~4.6 GB) is
    # ~16.6 GB against 16 GB RAM + 7.7g zram; two heavy jobs at once are both warm in
    # practice (an MR's gate beside a main push's), and two cold runs at once is a case
    # neither the one-in-flight rule nor the press's shape produces. Caps are limits, not
    # reservations. A job that hits the cap OOMs visibly in its trace, red and
    # re-runnable; raise deliberately, with a measurement — this line's own history is
    # the procedure.
    # FOUR WIDE since 2026-11-15, the cap unchanged (manamesh [[nixci-four-wide]]; Daniel:
    # runners do not reserve RAM). Peaks per job from this box's per-container lines,
    # 2026-11-08 -> 15, page cache included: the lints 60-220 MiB; authentik-walk 1.1-1.3 GiB
    # and kestra-validate ~1.1 GiB; the other repos' gates 0.7-2.0 GiB (estate-lib once 6.2);
    # manamesh's flake-check a median 6.2 GiB, mostly cache, up to the cap. A warm manamesh
    # pipeline — flake-check beside three lints — sits well inside RAM. The tail is a cold or
    # big-bump flake-check at the cap beside three heavy jobs, ~12 + 3 x 2 GiB against
    # 15.4 GiB RAM + 7.7 GiB zram: the box swaps into zram, and past it the KERNEL's OOM killer
    # takes the largest process — a job's nix — exit 137, red and re-runnable. systemd-oomd
    # runs here and watches no cgroup (`oomctl`, 2026-11-15); it stays that way, since a
    # pressure kill would take jobs zram can carry. Witnesses: a job's own memory.peak line,
    # the per-container lines (manamesh tools/README.md, «Elsewhere»), `oom-kill` in this
    # box's journal.
    # The job's network of its own (header addendum of 2026-12-04). The flag reaches
    # `[runners.feature_flags]` only through `register`, and only spelled `NAME:true`:
    # `FF_NETWORK_PER_BUILD=true` registers without a word and writes a key of that name (19.6.1,
    # measured 2026-12-04). flake.nix's runner-network-per-build reads what each entry writes.
    registrationFlags = [ "--docker-memory 12g" "--feature-flags FF_NETWORK_PER_BUILD:true" ];
  };
in
{
  # The image the entries below default to, loaded at every converge (modules/ci-images.nix),
  # and the cache volume's owner (estate-lib's nix-cache-volume.nix) — both read the one value.
  manamesh.ciImages = [ gateImageDrv ];
  manamesh.nixCacheVolume = {
    volume = gateNixVolume;
    image = gateImage;
    runnerUnit = "gitlab-runner";
  };

  sops.secrets.forge-runner-env = {
    sopsFile = ../secrets/forge-runners.yaml;
  };
  sops.secrets.forgebee-runner-env = {
    sopsFile = ../secrets/forge-runners.yaml;
    key = "forgepi-runner-env"; # its name in the file until the token's next rotation (header, 2026-11-22)
  };
  # The PATH check in this system's build (estate-lib's unit-path-module.nix) reads every shell
  # text a unit runs. NixOS's gitlab-runner module sources each runner's registration file in its
  # configure script, and no build holds a secret, so the check cannot read either — said here,
  # per file, where the files are declared.
  manamesh.unitPath.ok."gitlab-runner.service" = lib.genAttrs
    (map (s: config.sops.secrets.${s}.path) [ "forge-runner-env" "forgebee-runner-env" ])
    (_: "a runner's registration, a secret env file of assignments the module sources at run time; no build holds it");

  services.gitlab-runner = {
    enable = true;
    # GitLab's OWN release binary since 2026-10-27 (modules/gitlab-runner-release.nix; manamesh
    # [[gitlab-runner-floor]] part 2). This one daemon gates both GitLab servers, so GitLab
    # moves only as far as it allows. Its source until then, nixpkgs-unstable (manamesh
    # ADR-0071 §5 — stable's 18.11.3 was a full major behind the 19.x servers), stood on
    # 19.2.1 from 2026-08-11 while GitLab shipped 19.5, a required stop: §5's "if unstable
    # proves unreliable, pivot then". The estate press moves the pin together with GitLab, in
    # this repo's press MR beside flake.lock (the rule: manamesh update-guide.md §GitLab).
    # What tells when it goes wrong: a pin that does not run fails this repo's gate (flake.nix
    # `checks`); a binary that does not start leaves gitlab-runner inactive or failed, which
    # reds hosts_nixci (modules/health-publisher.nix); a move the press could not make is
    # named in its receipt. Nothing pages for a runner that merely stops moving until the
    # forge leaves GitLab's backport window (manamesh forge-version-watch, arm 2) — that
    # watcher has no runner arm, since `/runners` needs a Maintainer token it does not hold.
    # A broken runner still cannot block its own fix: this repo gates on msa2's lane.
    package = pkgs.callPackage ./gitlab-runner-release.nix { };
    # FOUR since 2026-11-15 (Daniel, manamesh [[nixci-improvements]]: "since the smaller
    # checks run anyhow and runners dont "reserve" ram - perhaps we can "just" widen the lane
    # to 4 parallel jobs"). At two, flake-check held one slot while a manamesh pipeline's dozen
    # lints queued one behind another in the other, about as long as flake-check itself
    # (434 green pipelines, 2026-11-02 -> 15: a merge request's gate a median 175 s,
    # flake-check 146 s of it); four spreads the lints over three slots beside it. The box was
    # busy little of the time — one job running ~9% of it, both slots ~6%. forge-gate's limit
    # is four too; forgebee-gate's one job shares the four. The memory side is the cap's
    # 2026-11-15 paragraph in mkGate. The paragraph below is the 2026-09-04 record.
    # TWO since 2026-09-04 (Daniel: "the 5 GB cap comes from a renovate area" — fewer,
    # bigger jobs). FIVE was the bot-era sizing (2026-08-13, manamesh
    # nixci-runner-concurrency — three concurrent bot MRs x one gate each + the renovate
    # job + one spare; kept unchanged at the bots' 2026-08-18 retirement), and the small
    # per-job caps followed from that width. What the box serves now is the press (at
    # 3-gate: manamesh's pipeline plus four eval-only sibling gates) and hand MRs, and the
    # heaviest job it runs — manamesh's flake-check on a cold volume or a big nixpkgs bump
    # — needs most of the RAM by itself (the cap's comment in mkGate). Two slots keep a
    # light job (a lint, a sibling eval) flowing beside the heavy one; the manamesh gate's
    # ten parallel jobs now run in five waves instead of two (~1-2 min more per pipeline)
    # and the press's gate phase in ~8-10 min instead of ~3, inside its 45-minute bound.
    # The paragraph that follows is the 08-13 record. It reasoned about
    # an eight-wide lint fan-out — STALE since 2026-08-11: the manamesh gate is FULLY
    # SERIAL now (one job per stage, ci/forge-gate.yml header), so a pipeline is a
    # stream of 3-20 s jobs plus one flake-check, and what queued waves was never this
    # global ceiling but mkGate's per-runner `limit` (see its comment). Measured before
    # raising (2026-08-13, 4-day journal + 4 h of 30 s sampling): warm flake-check
    # ~330-360 s at ~1.9 GiB peak nix RSS, box floor 11.8 GiB MemAvailable / zero swap /
    # PSI-mem 0.32 max with three jobs live. 5 x 1.9 GiB ~= 9.5 GiB worst alignment on
    # 15 GiB — and the per-job 3g cap in mkGate bounds the blast of anything heavier.
    # One core fewer than slots is fine on substitution-bound work (overlapping heavy
    # checks showed NO duration inflation vs solo). PSI and the job-queue wait stay the
    # witnesses if that stops being true; raise then, with a measurement, the way this
    # line got its 4, then its 5 — and its 2, with the cold run's numbers, and its 4 again
    # with the lints' queue.
    settings.concurrent = 4;
    # Warnings and errors only (manamesh [[reduce-log-noise]] #5). At info the runner wrote about 13
    # lines for every job — picked up, its image, its trace appended, the job updated, succeeded:
    # 10,100 lines and 5.0 MB a day (2026-11-30). What stays: `WARNING: Job failed` with its reason and
    # the job's URL, a GitLab it cannot reach (`Checking for jobs... failed`, every 3 s while away), its
    # own errors and its advice at each start. A job's story is its trace on its GitLab.
    # THE FILE, NEVER THE FLAG. NixOS's configure step (the unit's ExecStartPre) learns which entries
    # are registered from `gitlab-runner --log-format json list`'s own info lines. Measured with 19.6.1
    # on this box (2026-11-30): this file's `log_level` leaves them, `--log-level warn` on the command
    # line silences them — and the step would then register both entries again at every start. The
    # gate's `runner-registration-read` (flake.nix) runs the pinned binary's `list` under these
    # settings, so a runner that starts reading this level there cannot merge.
    settings.log_level = "warn";
    services = {
      forge-gate = mkGate "forge-runner-env" 4;
      forgebee-gate = mkGate "forgebee-runner-env" 1;
    };
  };

  # The module defaults the unit to reloadIfChanged = true, and reload OUTRANKS restart
  # in switch-to-configuration — so a PACKAGE bump only SIGHUPs the old process, which
  # re-reads config.toml and keeps running the old binary forever (measured 2026-08-11:
  # the 18.11.3->19.1.1 switch left the daemon on the 18.11.3 store path with zero
  # activation output; only /proc/<pid>/exe told the truth). Reload semantics trade the
  # correctness of the one thing this box exists to run for not interrupting jobs the
  # README already declares interruptible ("accepted, re-run them"). Restart-on-change
  # matches the documented intent — and merging this very line delivers the pending
  # restart, since it changes the unit file.
  systemd.services.gitlab-runner.reloadIfChanged = lib.mkForce false;

  # Every network docker makes on this box comes from the fence's own source range (see
  # containerPool above) — pinned, and refused at build in any other shape. msa2's guard
  # (manamesh hosts/msa2/container-egress.nix) passes when NO pool is declared, which is
  # exactly where this box stood until 2026-10-16; this one also refuses that, and a
  # bip/fixed-cidr, which would place docker0 outside the pool.
  virtualisation.docker.daemon.settings.default-address-pools = [
    { base = containerPool; size = 24; }
  ];
  assertions = [{
    assertion =
      let
        s = config.virtualisation.docker.daemon.settings;
        pools = s.default-address-pools or [ ];
      in
      pools != [ ] && lib.all (p: p.base == containerPool) pools
      && (s.bip or null) == null && (s.fixed-cidr or null) == null;
    message = ''
      forge-runners: docker's address pools must be exactly ${containerPool} (and no bip or
      fixed-cidr) — MANAMESH-LAN fences containers by that source range, and docker's
      built-in pools continue into 192.168.0.0/16, past the fence.
    '';
  }];

  # manamesh ADR-0068, ported (hosts/msa2/container-egress.nix is the original, its
  # header the full reasoning): container-originated traffic gets NO path into private
  # address space — not the LAN this box sits on, not a 10/8 that does not exist yet.
  # This was latently true of the EXISTING containers here too (Renovate, kestra
  # validate — both WAN-only); the runner jobs make the boundary load-bearing, so the
  # class gets fixed while we are here. Mesh CGNAT (100.64/10) and WAN stay open —
  # that is exactly the pod rule: the internet, plus what NetBird grants.
  # 172.16/12 (the pool itself) is deliberately absent: same-bridge traffic traverses
  # FORWARD, and denying it would cut job containers off their own bridge.
  systemd.services.manamesh-container-egress = {
    description = "Deny container-originated traffic to private address space (manamesh ADR-0068, ported)";
    after = [ "docker.service" ];
    requires = [ "docker.service" ];
    wantedBy = [ "multi-user.target" ];
    # DOCKER-USER is created by dockerd, and dockerd recreates it on restart — re-run
    # whenever docker does, not just at boot.
    partOf = [ "docker.service" ];
    serviceConfig = {
      Type = "oneshot";
      RemainAfterExit = true;
    };
    path = [ pkgs.iptables ];
    script = ''
      set -eu

      # Build (or rebuild) our chain from scratch — idempotent by construction.
      iptables -N MANAMESH-LAN 2>/dev/null || iptables -F MANAMESH-LAN

      for space in 192.168.0.0/16 10.0.0.0/8; do
        iptables -A MANAMESH-LAN -s ${containerPool} -d "$space" \
          -m limit --limit 6/hour --limit-burst 3 \
          -m comment --comment "manamesh: sampled record of a denied reach" \
          -j LOG --log-prefix "manamesh-lan-deny: " --log-level 4
        iptables -A MANAMESH-LAN -s ${containerPool} -d "$space" \
          -m comment --comment "manamesh: private space off-limits to containers" -j DROP
      done

      # "docker.service is active" and "dockerd has written its chains" are not the
      # same instant — create DOCKER-USER tolerantly rather than bet on it (msa2
      # lesson: under `set -e` a missing chain fails the unit, and a failed activation
      # can quarantine a deploy). dockerd is equally tolerant of finding it present.
      iptables -N DOCKER-USER 2>/dev/null || true

      # Hook in exactly once, at the top; -C is the idempotence test.
      iptables -C DOCKER-USER -j MANAMESH-LAN 2>/dev/null \
        || iptables -I DOCKER-USER 1 -j MANAMESH-LAN
    '';
    # Unhooking on stop keeps a `systemctl stop` honest and a rollback clean.
    preStop = ''
      iptables -D DOCKER-USER -j MANAMESH-LAN 2>/dev/null || true
      iptables -F MANAMESH-LAN 2>/dev/null || true
      iptables -X MANAMESH-LAN 2>/dev/null || true
    '';
  };
}
