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

    # The code the estate's repos share, one copy (manamesh ADR-0096): its files only, read with
    # this repo's nixpkgs. From the read-only copy on msa2's GitLab, which hosts this repo too —
    # this repo's gate runs on msa2's lane, which reaches no forge (ADR-0096's amendment). The
    # forge's push mirror writes the copy, and the press holds it to the commit every repo locks.
    estate-lib = { url = "git+https://gitlab.manamesh.org/architecture/estate-lib?ref=main"; flake = false; };
  };

  outputs = { self, nixpkgs, disko, sops-nix, estate-lib, ... }: {
    # The gate BUILDS the runner pin: GitLab's release binary, fetched against its pinned hash
    # and run against its pinned version (modules/gitlab-runner-release.nix), so a pin that
    # does not run cannot merge. Read off the host's own config — the one value the service
    # runs, never spelled twice. `nix flake check` builds every `checks` derivation, and
    # .gitlab-ci.yml runs it.
    checks.x86_64-linux.gitlab-runner =
      self.nixosConfigurations.nixci.config.services.gitlab-runner.package;

    # The health publisher (modules/health-publisher.nix): the unit's own text, as its unit runs
    # it, into every verdict it owes `hosts_nixci` — a count it cannot read said, never pushed as
    # none; a unit restarted in a loop named — against estate-lib's stubs, with nixci's own: the
    # runner's registration asked of the forge (a call the stub answers, never a push), the two
    # units it asks after, and the collector receipt's age. The shared case "systemd cannot answer"
    # is the failed-unit count's: `is-active` answers by its own variables. The files the unit
    # reads — the runner's env, the receipt — are put in place by the setup.
    checks.x86_64-linux.health-publisher =
      let
        pkgs = nixpkgs.legacyPackages.x86_64-linux;
        cases = import "${estate-lib}/unit-script-cases.nix" { inherit pkgs; };
        box = self.nixosConfigurations.nixci.config;
        at = "hosts_nixci/external?";
      in
      cases.run {
        name = "nixci-health-publisher";
        script = box.systemd.services.health-publisher.script;
        substitutions = [
          { from = box.sops.secrets.gatus-push-token.path; to = "$STUB_DIR/token"; }
          { from = box.sops.secrets.forge-runner-env.path; to = "$STUB_DIR/runner-env"; }
          { from = box.manamesh.nixCacheVolume.receipt; to = "$STUB_DIR/receipt.json"; }
        ];
        stubs = {
          curl = ''
            case "$*" in
              */api/v4/runners/verify*) printf "%s" "''${STUB_VERIFY:-200}"; exit "''${STUB_VERIFY_RC:-0}" ;;
            esac
            printf "%s\n" "$*" >> "$STUB_DIR/curl"; exit "''${STUB_CURL_RC:-0}"'';
          systemctl = ''
            case "$1" in
              is-active)
                case "$2" in
                  gitlab-runner) s="''${STUB_RUNNER:-active}" ;;
                  forge-gate-nix-gc.timer) s="''${STUB_GC_TIMER:-active}" ;;
                  *) s=inactive ;;
                esac
                echo "$s"; [ "$s" = active ] ;;
              *)
                if [ "''${STUB_SYSTEMCTL:-}" = fail ]; then echo "Failed to connect to bus: No such file or directory" >&2; exit 1; fi
                for _ in $(seq 1 "''${STUB_FAILED:-0}"); do echo "x.service loaded failed failed X"; done ;;
            esac'';
          stat = ''
            if [ "''${STUB_STAT:-}" = fail ]; then echo "stat: cannot statx: Input/output error" >&2; exit 1; fi
            exec ${pkgs.coreutils}/bin/stat "$@"'';
        };
        setup = ''
          printf 'CI_SERVER_URL=https://forge.invalid\nCI_SERVER_TOKEN=glrt-stub\n' > runner-env
          touch receipt.json
        '';
        cases = cases.hostHealthCases "hosts_nixci" ++ [
          { name = "the runner stopped — named"; env.STUB_RUNNER = "inactive";
            push = "${at}success=false&error=gitlab-runner-inactive,"; }
          { name = "the forge refuses the runner's registration — its code named"; env.STUB_VERIFY = "403";
            push = "${at}success=false&error=forge-verify-http-403,"; }
          { name = "the forge unreachable"; env = { STUB_VERIFY = "000"; STUB_VERIFY_RC = "7"; };
            push = "${at}success=false&error=forge-unreachable,"; }
          { name = "the runner's env file unreadable — said"; setup = "rm runner-env";
            push = "${at}success=false&error=forge-runner-env-unreadable,"; }
          { name = "the collector's timer stopped"; env.STUB_GC_TIMER = "inactive";
            push = "${at}success=false&error=forge-gate-nix-gc-timer-inactive,"; }
          { name = "the receipt nine days old — overdue";
            setup = "touch -d @$(( $(date +%s) - 9 * 86400 )) receipt.json";
            push = "${at}success=false&error=forge-gate-nix-gc-overdue,"; }
          { name = "no receipt — said, never read as a fresh one"; setup = "rm receipt.json";
            push = "${at}success=false&error=forge-gate-nix-gc-receipt-absent,"; }
          { name = "the receipt's age unreadable — said"; env.STUB_STAT = "fail";
            push = "${at}success=false&error=forge-gate-nix-gc-receipt-unread,"; }
        ];
      };
    # The restart check's own verdicts, against this repo's nixpkgs.
    checks.x86_64-linux.restart-loop-check =
      import "${estate-lib}/restart-loop-check.nix" { pkgs = nixpkgs.legacyPackages.x86_64-linux; };

    # The shell the units run (estate-lib's unit-checks.nix, manamesh ADR-0096): the errexit
    # lint over every unit script and this repo's .sh and .nix files, built here on x86 from the
    # text evaluation gives — clean, and red as the seed alone with one seeded unit beside them;
    # and the PATH check held to be one of the system's own checks, where the system's build runs it.
    checks.x86_64-linux.unit-scripts =
      (import "${estate-lib}/unit-checks.nix" { pkgs = nixpkgs.legacyPackages.x86_64-linux; }).errexit {
        configurations = { inherit (self.nixosConfigurations) nixci; };
        source = self;
      };
    checks.x86_64-linux.unit-path-declared =
      (import "${estate-lib}/unit-checks.nix" { pkgs = nixpkgs.legacyPackages.x86_64-linux; }).pathDeclared {
        configurations = { inherit (self.nixosConfigurations) nixci; };
      };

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
        # collected weekly (manamesh [[gate-image-nix-cache]], 2026-09-04). The recipe and the
        # volume's module are estate-lib's since msa2 runs them too (manamesh ADR-0096).
        ./modules/ci-images.nix
        "${estate-lib}/nix-cache-volume.nix"

        # The PATH check as one of this system's own checks (estate-lib, manamesh ADR-0096): the
        # system's build — at this box's own switch, since the gate builds no system — fails on a
        # unit that calls a program its PATH does not reach, before the box switches.
        "${estate-lib}/unit-path-module.nix"
        # Stamp the running config's git revision so self-update's cheap check can compare
        # `git rev-parse HEAD` against `nixos-version --json .configurationRevision`.
        ({ self, ... }: {
          system.configurationRevision = self.rev or self.dirtyRev or "dirty";
        })
      ];
      specialArgs = { inherit self estate-lib; };
    };
  };
}
