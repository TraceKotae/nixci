# nixci — headless always-on CI host for the manamesh estate (ADR-0057 in manamesh).
# Shape: nixsurfer's standalone-repo pattern (disko + nixos-anywhere + own flake),
# stripped to a server: no desktop, no Nextcloud, no login engine.
{ config, pkgs, lib, ... }:
{
  # --- Boot -----------------------------------------------------------------
  boot.loader.systemd-boot.enable = true;
  boot.loader.systemd-boot.configurationLimit = 10;
  boot.loader.efi.canTouchEfiVariables = true;

  # --- Networking: LAN primary, Wi-Fi failover ------------------------------
  networking.hostName = "nixci";
  # NetworkManager owns enp1s0 (DHCP) and the CNVi Wi-Fi; the failover machinery
  # (radio off while LAN carrier is up, on when it drops) lives in
  # modules/lan-wifi-failover.nix. NM does the DHCP, so the global flag goes off.
  networking.useDHCP = false;

  # CI host: think in UTC (GitHub crons, train windows, estate logs — and the
  # journalctl-is-host-local estate lesson).
  time.timeZone = "Etc/UTC";

  # --- Users / SSH ----------------------------------------------------------
  users.mutableUsers = false;
  users.users.daniel = {
    isNormalUser = true;
    extraGroups = [ "wheel" ];
    hashedPassword = "!"; # SSH-key-only account; no interactive password exists
    openssh.authorizedKeys.keyFiles = [ ./keys/nixmain.pub ./keys/nixsurfer.pub ];
  };
  # Admin = possession of the nixmain key (githubpi precedent); the box holds no
  # estate secrets to escalate to (see modules/forge-runners.nix header).
  security.sudo.wheelNeedsPassword = false;

  services.openssh = {
    enable = true;
    # A mesh door (below) — the module's default opens it on every interface.
    openFirewall = false;
    settings = {
      PasswordAuthentication = false;
      KbdInteractiveAuthentication = false;
      PermitRootLogin = "no";
    };
  };
  # ⭐ The LAN side takes the mesh's port and nothing else (manamesh ADR-0068 #6, the
  # flake hosts' modules/base.nix). What it took before were the firewall module's
  # defaults — sshd and ping on every interface, beside the agent's udp/51820 below —
  # chosen by nobody. Mesh traffic never meets these rules: NetBird puts `-i wt0 -j
  # ACCEPT` at the head of INPUT at runtime, so the wt0 line is a fallback, not a second
  # boundary. A gate job's packet to this host arrives on its job's docker bridge, never wt0, so
  # the same list is all a job can reach here: the mesh's port and replies (the posture ADR-0068
  # #3 gave msa2; manamesh [[nixci-container-host-door-deny]]).
  networking.firewall.allowPing = false;
  networking.firewall.interfaces.wt0.allowedTCPPorts = config.services.openssh.ports;
  # ⭐ What this box forwards: nothing a rule does not allow (manamesh ADR-0068 #11). FORWARD's
  # policy is DROP in both families, so a packet from the LAN that no rule claims is dropped,
  # not handed on. docker's own chains carry the gate jobs' traffic and its replies, NetBird's
  # two wt0 lines the mesh's; the ACCEPT policy before took nothing of theirs (0 packets in 20 h
  # of gate jobs, 2026-10-16) and passed on a packet buildpi sent through from HouseWiFi.
  # The firewall sets it at every start and reload; msa2 reads it back (hosts_lan-accept).
  networking.firewall.extraCommands = ''
    ip46tables -P FORWARD DROP
  '';

  # ⭐ The physical way in (Daniel, 2026-10-14: "nixci needs a physical way in"). With
  # no LAN door left, a gate box whose mesh is wedged is reached at its keyboard: root
  # logs in at the console with a password, and nowhere else — sshd refuses root and
  # every password three ways above. Rescue and emergency mode ask for the same
  # password, where a locked root left them a dead end (manamesh ADR-0070 §7's
  # amendment). The yescrypt hash is sops-managed and rendered before users exist
  # (neededForUsers); the passphrase itself is Daniel's, kept off this repo.
  sops.secrets.root-password-hash = {
    sopsFile = ./secrets/console.yaml;
    neededForUsers = true;
  };
  users.users.root.hashedPasswordFile = config.sops.secrets.root-password-hash.path;

  # --- Secrets (sops, ADR-0009 model) --------------------------------------
  # Age identity = this host's ssh host key, STAGED AT INSTALL via nixos-anywhere
  # --extra-files — that is why secrets/nixci.yaml decrypts unattended from the
  # very first boot, with no post-install re-keying dance.
  sops.defaultSopsFile = ./secrets/nixci.yaml;
  sops.age.sshKeyPaths = [ "/etc/ssh/ssh_host_ed25519_key" ];
  sops.secrets.netbird-setup-key = { };

  # --- Mesh: NetBird agent -------------------------------------------------
  # Identity, groups and policies are owned in manamesh's Terraform; this host only
  # runs the agent (same split as nixsurfer/meglaptop). Enrollment uses a one-time
  # setup key from sops; the agent reconnects from its own state afterwards.
  # ACL scope: Gatus host-health push to the Pi + admin SSH from Daniel — and, since
  # 2026-08-08 (manamesh #951/#952, ADR-0070 §5 revised), srv_acc_forge +
  # srv_acc_gitlab: the GitLab gate runners (modules/forge-runners.nix) long-poll and
  # clone both GitLab instances over the mesh. The Actions lane that long-polled
  # github.com outbound on 443 is GONE (2026-08-10, manamesh nixci-github-runner-retire):
  # nothing on this box dials github.com any more, and the mesh is the whole job.
  services.netbird.ui.enable = false;
  services.netbird.clients.mesh = {
    port = 51820;
    interface = "wt0";
    # Warnings and errors only, like every NetBird client the estate runs; estate-lib's
    # netbird-level.nix refuses any other level and says how to read more while debugging.
    logLevel = "warn";
    autoStart = true;
    hardened = false;
    openFirewall = true; # inbound UDP for P2P hole-punching
    login = {
      enable = true;
      setupKeyFile = config.sops.secrets.netbird-setup-key.path;
    };
  };

  # --- Docker for CI jobs ---------------------------------------------------
  # dockerd is here for the gitlab-runner DOCKER EXECUTOR: the runner service holds the
  # socket to spawn each job's throwaway container (modules/forge-runners.nix).
  #
  # ⭐ THE TRUST POSTURE TIGHTENED ON 2026-08-10 and the old note here was inverted, so
  # it is restated rather than trimmed. The Actions slots this file used to describe
  # handed the docker socket to EVERY job (`SupplementaryGroups = [ "docker" ]`), which
  # is root-equivalent on this box — accepted then because nixci is a dedicated,
  # stateless machine that is its own trust domain, and the reason it could take a
  # posture msa2 never could. Those slots are gone (manamesh nixci-github-runner-retire).
  # Nothing mounts the socket inward any more: job containers get a throwaway filesystem
  # and no docker access at all. The socket remains root-equivalent — it is simply no
  # longer reachable from a job.
  virtualisation.docker.enable = true;
  # The gate jobs keep a public pair of their own. They run on docker's default bridge, which has no
  # resolver of docker's: docker drops the host's loopback resolver from what it copies there and
  # falls back to Google's pair (moby's resolvconf.go, `TransformForLegacyNw`), so without this pin
  # the jobs would ask Google, not this box's own resolver below. On networks of their own they
  # would ask it through the host, as msa2's pods ask msa2's — manamesh
  # [[nixci-gate-jobs-own-resolver]] (Daniel, 2026-12-01: "2. as recommended."). CI containers only
  # ever need PUBLIC names (github, ghcr, docker.io); the two mesh names they reach are pinned in
  # modules/forge-runners.nix. Until 2026-12-01 the pin was also the only road: NetBird's agent
  # wrote its stub on this box's own mesh address into resolv.conf, which no docker bridge reaches —
  # renovate's maiden run died on "Could not resolve host" (2026-07-28).
  virtualisation.docker.daemon.settings.dns = [ "1.1.1.1" "9.9.9.9" ];
  # Warnings and errors only (manamesh [[reduce-log-noise]] #5). At info the daemon, and the containerd
  # it starts, which takes the daemon's level (moby's `supervisorOpts`), wrote six lines each time a
  # job's container started — its shim connected, disconnected and cleaned up twice, its task deleted,
  # its endpoint joined: 22,800 lines and 4.7 MB a day, a third of this box's journal (2026-11-30). A call
  # it refuses or fails still logs, one a job among them: the runner's exec into the build container
  # just after it stopped. A container's life live: `docker events`; what each cost: PID 1's
  # `Consumed` line (manamesh tools/README.md, «Elsewhere»). msa2's daemon stays at info: its health
  # publisher reads docker's "using the force", an info line.
  virtualisation.docker.daemon.settings.log-level = "warn";

  # --- A resolver of its own (manamesh ADR-0105) -----------------------------
  # The box looks names up through unbound on its own loopback, which asks the root servers itself
  # from the house's address, behind resolved, which the box asks (estate-lib's own-resolver.nix).
  # So Route 53 sees the house and hands the agent its relay in Frankfurt, and no outside company
  # sees this box's lookups. NetBird's agent programs resolved with the mesh's names on wt0, where
  # until 2026-12-01 it was the box's whole resolver; NetBird's own names alone fall back to Google
  # and Quad9's filtered resolver, which pass the house's /24 on, so the box stays on the mesh when
  # unbound does not answer. NetworkManager hands resolved nothing (the module sets it so): the
  # Wi-Fi's lease names Cloudflare and Quad9. estate-lib holds no address, so this repo hands it in.
  # The landing was staged and taken at a reboot: the agent picks how it programs DNS at its start
  # (manamesh ADR-0105's amendment of 2026-12-01). No deploy health check runs here, so the row
  # mesh_relays shows a silent lookup, from the facts below.
  manamesh.ownResolver = {
    enable = true;
    loopback = "127.0.0.1";
    loopbackBlock = "127.0.0.0/8";
    netbirdFallback = [ "8.8.8.8" "9.9.9.11" ];
  };
  # What the row reads of this box every five minutes — its lookup and its agent's relay (it runs no
  # pod's sidecar) — written beside the firewall's table, which modules/lan-facts.nix serves on
  # wt0:8733 to msa2 alone (`srv_acc_nixci_facts_tcp`).
  manamesh.meshRelayFacts = {
    enable = true;
    output = "/run/lan-facts/mesh-relays.json";
    meshZones = [ "manamesh.org" ];
  };

  # --- Housekeeping ---------------------------------------------------------
  zramSwap.enable = true; # no disk swap; nix eval peaks ride zram (16 GB RAM)

  nix.settings.experimental-features = [ "nix-command" "flakes" ];

  # The estate's cache (manamesh ADR-0060, as ADR-0102's decision 2 has it since 2026-11-14):
  # harmonia on msa2's host serves what msa2's store holds, and this box's Nix asks it before
  # cache.nixos.org (its priority 30 beats cache.nixos.org's 40). The settings are estate-lib's
  # nix-cache.nix, which this line hands the cache's address — by value, like every estate host's
  # (re-pin if msa2 ever re-enrols), and the one spelling of it in this repo: the gate image reads
  # it from here (modules/forge-runners.nix), since a job container rides public resolvers and
  # never resolved the cache's name.
  # NO KEY comes with it since that day (Daniel: "1. agree."). From 2026-07-31 this box trusted
  # msa2's own signature, so that a system msa2 had pre-built arrived whole; in practice the box
  # ticks before msa2 has built the commit and built its own anyway — its landing of 2026-11-14
  # built all 26 changed derivations itself in 33 s. Now it trusts cache.nixos.org's key alone, as
  # every x86 box does, and the module refuses a build that adds another: it takes from msa2
  # what cache.nixos.org signed and what is named by its own content, and builds its own system.
  # NEVER a dependency: a Nix run tries a cache that does not answer five times, 5 s each — about
  # half a minute, measured on wallbee on 2026-11-14 — then passes it over and fetches from
  # cache.nixos.org; a download that breaks midway ends in a build.
  # Track cache-vs-local per update: journalctl -u nixci-self-update, `copying path … from
  # 'http://100.94.12.253:5000'` vs `building …drv` (manamesh docs/runbook-nixcache.md).
  manamesh.nixCache.url = "http://100.94.12.253:5000";

  # CI churn writes into the store and GC is the only thing that ever shrinks it
  # (msa2 ci-runner idiom). Weekly GC moved to modules/estate-gc.nix (manamesh
  # ADR-0079): same 30 d horizon, plus the keep-2 floor, the receipt and the
  # Gatus verdict — one clock fleet-wide (Mon 02:30).

  environment.systemPackages = with pkgs; [ git vim htop ];

  system.stateVersion = "26.05"; # first install: 26.05 — never change retroactively
}
