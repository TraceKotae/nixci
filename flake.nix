{
  description = "NixOS configuration for nixci — the manamesh estate's dedicated CI host (Beelink Mini S, Intel N100)";

  inputs = {
    # NixOS 26.05 "Yarara" (current stable as of 2026-06). Keep system.stateVersion in
    # configuration.nix in sync when bumping the release.
    nixpkgs.url = "github:NixOS/nixpkgs/nixos-26.05";

    # No unstable input since 2026-10-27: it carried exactly one package, gitlab-runner
    # (manamesh ADR-0071 §5), which is GitLab's own release binary now
    # (modules/gitlab-runner-release.nix, manamesh [[gitlab-runner-floor]]).

    disko.url = "github:nix-community/disko";
    disko.inputs.nixpkgs.follows = "nixpkgs";

    sops-nix.url = "github:Mic92/sops-nix";
    sops-nix.inputs.nixpkgs.follows = "nixpkgs";
  };

  outputs = { self, nixpkgs, disko, sops-nix, ... }: {
    # The gate BUILDS the runner pin: GitLab's release binary, fetched against its pinned hash
    # and run against its pinned version (modules/gitlab-runner-release.nix), so a pin that
    # does not run cannot merge. Read off the host's own config — the one value the service
    # runs, never spelled twice. `nix flake check` builds every `checks` derivation, and
    # .gitlab-ci.yml runs it.
    checks.x86_64-linux.gitlab-runner =
      self.nixosConfigurations.nixci.config.services.gitlab-runner.package;

    nixosConfigurations.nixci = nixpkgs.lib.nixosSystem {
      system = "x86_64-linux";
      modules = [
        # Disk layout — also generates fileSystems.* from disko.nix.
        disko.nixosModules.disko
        ./disko.nix

        # Hand-authored from a live audit of the booted 26.05 installer (2026-07-28).
        ./hardware-configuration.nix

        # Secrets: sops-encrypted in-repo (secrets/nixci.yaml), decrypted at activation
        # by the host's own age identity — the manamesh ADR-0009 model, not nixsurfer's
        # extra-files model, because day-2 here is UNATTENDED (see modules/self-update.nix):
        # a rotated secret must arrive as a commit, not as a hand-staged file.
        sops-nix.nixosModules.sops

        # System: boot, LAN-only networking, SSH, mesh agent, docker, hardening.
        ./configuration.nix

        # The GitLab gate runners: nixci as the estate's one architecture gate box
        # (manamesh ADR-0070 §5 as revised 2026-08-08) — docker executor, never shell.
        ./modules/forge-runners.nix

        # LAN-primary networking with event-driven Wi-Fi failover (HouseWiFi).
        ./modules/lan-wifi-failover.nix

        # Accept the estate's break-glass kill switch (manamesh ADR-0026).
        ./modules/reaper-target.nix

        # Unattended GitOps self-update (headless replacement for nixsurfer's login engine).
        ./modules/self-update.nix

        # Dead-man's-switch health push to the estate's Gatus (manamesh ADR-0033): the only
        # CI runner the estate has was, until this, the one host nothing watched.
        ./modules/health-publisher.nix

        # This box's firewall as netfilter holds it, served read-only on wt0:8733 for msa2's
        # LAN-side read-back (manamesh ADR-0068 #9).
        ./modules/lan-facts.nix

        # Weekly GC: estate mechanism, local 30d horizon (manamesh ADR-0079).
        ./modules/estate-gc.nix

        # The gate runner's job image, a nix build of this box's nixpkgs, docker-loaded at
        # every converge; and its /nix cache volume — created non-empty by the box and
        # collected weekly (manamesh [[gate-image-nix-cache]], 2026-09-04).
        ./modules/ci-images.nix
        ./modules/forge-gate-nix-gc.nix

        # Stamp the running config's git revision so self-update's cheap check can compare
        # `git rev-parse HEAD` against `nixos-version --json .configurationRevision`.
        ({ self, ... }: {
          system.configurationRevision = self.rev or self.dirtyRev or "dirty";
        })
      ];
      specialArgs = { inherit self; };
    };
  };
}
