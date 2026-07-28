# nixci — headless always-on CI host for the manamesh estate (ADR-0057 in manamesh).
# Shape: nixsurfer's standalone-repo pattern (disko + nixos-anywhere + own flake),
# stripped to a server: no desktop, no Nextcloud, no login engine.
{ config, pkgs, lib, ... }:
{
  # --- Boot -----------------------------------------------------------------
  boot.loader.systemd-boot.enable = true;
  boot.loader.systemd-boot.configurationLimit = 10;
  boot.loader.efi.canTouchEfiVariables = true;

  # --- Networking: LAN only ------------------------------------------------
  networking.hostName = "nixci";
  # DHCP on enp1s0 (Realtek GbE). Wi-Fi is deliberately OFF (Daniel, 2026-07-28):
  # the box runs on Ethernet; nothing configures the CNVi card, so wlo1 stays dark.
  # (The installer stick's baked wifi profile is install-tooling only, and didn't
  # even fire on this box — LAN was used for the install too.)
  networking.useDHCP = true;

  # CI host: think in UTC (GitHub crons, train windows, estate logs — and the
  # journalctl-is-host-local estate lesson).
  time.timeZone = "Etc/UTC";

  # --- Users / SSH ----------------------------------------------------------
  users.mutableUsers = false;
  users.users.daniel = {
    isNormalUser = true;
    extraGroups = [ "wheel" ];
    hashedPassword = "!"; # SSH-key-only account; no interactive password exists
    openssh.authorizedKeys.keyFiles = [ ./keys/nixmain.pub ];
  };
  # Admin = possession of the nixmain key (githubpi precedent); the box holds no
  # estate secrets to escalate to (see modules/ci-runner.nix header).
  security.sudo.wheelNeedsPassword = false;

  services.openssh = {
    enable = true;
    settings = {
      PasswordAuthentication = false;
      KbdInteractiveAuthentication = false;
      PermitRootLogin = "no";
    };
  };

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
  # Intended ACL scope (manamesh-side PR): Gatus host-health push to the Pi + admin
  # SSH from Daniel — nothing else. CI traffic itself never rides the mesh: the
  # runner long-polls github.com outbound on 443.
  services.netbird.ui.enable = false;
  services.netbird.clients.mesh = {
    port = 51820;
    interface = "wt0";
    autoStart = true;
    hardened = false;
    openFirewall = true; # inbound UDP for P2P hole-punching
    login = {
      enable = true;
      setupKeyFile = config.sops.secrets.netbird-setup-key.path;
    };
  };

  # --- Docker for CI jobs ---------------------------------------------------
  # THE deliberate difference from msa2's docker-less gate runner (manamesh
  # ADR-0024): renovatebot/github-action and the kestra-flows validate job run
  # containers. Accepted: the docker socket is root-equivalent ON THIS BOX — a
  # dedicated, stateless machine that is its own trust domain. This is exactly the
  # posture msa2 could never take, and the reason nixci exists.
  virtualisation.docker.enable = true;
  # Containers can't use the host's resolv.conf here: netbird rewrites it to the
  # client's stub resolver on the box's OWN mesh IP (wt0-bound), which is unreachable
  # from the docker bridge — renovate's maiden run died on "Could not resolve host"
  # (surfaced as an init "Authentication failure", 2026-07-28). CI containers only
  # ever need PUBLIC names (github, ghcr, docker.io), so pin the daemon to public
  # resolvers and bypass the host stub entirely.
  virtualisation.docker.daemon.settings.dns = [ "1.1.1.1" "9.9.9.9" ];

  # --- Housekeeping ---------------------------------------------------------
  zramSwap.enable = true; # no disk swap; nix eval peaks ride zram (16 GB RAM)

  nix.settings.experimental-features = [ "nix-command" "flakes" ];
  # CI churn writes into the store and GC is the only thing that ever shrinks it
  # (msa2 ci-runner idiom). 30d keeps a month of rollback generations.
  nix.gc = {
    automatic = true;
    dates = "weekly";
    options = "--delete-older-than 30d";
  };

  environment.systemPackages = with pkgs; [ git vim htop ];

  system.stateVersion = "26.05"; # first install: 26.05 — never change retroactively
}
