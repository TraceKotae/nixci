{
  description = "NixOS configuration for nixci — the manamesh estate's dedicated CI host (Beelink Mini S, Intel N100)";

  inputs = {
    # NixOS 26.11 "Zokor", since 2026-12-06 (manamesh [[release-2611-nixci]]). The press moves this
    # input within its branch and never onto another, so a new release is a change by hand (manamesh
    # update-guide.md, the release line). system.stateVersion in configuration.nix stays as it is: it
    # names the release the box was installed with, not the one it runs (nixos/modules/misc/version.nix).
    nixpkgs.url = "github:NixOS/nixpkgs/nixos-26.11";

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

  outputs = { self, nixpkgs, disko, sops-nix, estate-lib, ... }:
    let
      # The kernel reboot's harness, shared by the tick's check and the press's (below).
      kernelRebootCheck = { unit, cases }:
        let
          pkgs = nixpkgs.legacyPackages.x86_64-linux;
          harness = import "${estate-lib}/unit-script-cases.nix" { inherit pkgs; };
          box = self.nixosConfigurations.nixci.config;
        in
        harness.run {
          name = unit;
          script = box.systemd.services.${unit}.script;
          substitutions = [
            { from = "/run/booted-system"; to = "$STUB_DIR/booted"; }
            { from = "/nix/var/nix/profiles"; to = "$STUB_DIR/profiles"; }
            { from = "/boot/loader/entries"; to = "$STUB_DIR/entries"; }
            { from = state; to = "$STUB_DIR/state"; }
            { from = box.sops.secrets.gatus-push-token.path; to = "$STUB_DIR/token"; }
          ];
          stubs = {
            # Writes what real bootctl writes, and like it takes any name. It leaves out a one-shot
            # equal to the default, as real bootctl does (measured on the box, 2026-11-01).
            bootctl = ''
              case "$1" in
                status)
                  if [ "''${STUB_BOOTCTL_STATUS:-}" = fail ]; then echo "Failed to read" >&2; exit 1; fi
                  d=""; [ ! -e "$STUB_DIR/default" ] || d=$(cat "$STUB_DIR/default")
                  o=""; [ ! -e "$STUB_DIR/oneshot" ] || o=$(cat "$STUB_DIR/oneshot")
                  if [ -n "$d" ]; then echo " Default Entry: $d"; fi
                  if [ -n "$o" ] && [ "$o" != "$d" ]; then echo " OneShot Entry: $o"; fi ;;
                set-default)
                  if [ "''${STUB_SET_DEFAULT:-}" = fail ]; then exit 1; fi
                  printf '%s' "$2" > "$STUB_DIR/default" ;;
                set-oneshot)
                  if [ "''${STUB_SET_ONESHOT:-}" = fail ]; then exit 1; fi
                  if [ "''${STUB_SET_ONESHOT:-}" = lie ]; then exit 0; fi
                  printf '%s' "$2" > "$STUB_DIR/oneshot" ;;
                *) echo "bootctl: not stubbed: $*" >&2; exit 64 ;;
              esac'';
            docker = ''
              [ "$1" = ps ] || { echo "docker: not stubbed: $*" >&2; exit 64; }
              printf '%s\n' "''${STUB_DOCKER_PS:-}"
              exit "''${STUB_DOCKER_RC:-0}"'';
            systemctl = ''
              case "$1" in
                is-active)
                  unit=''${*: -1}
                  if [ "$unit" = nixci-self-update.service ]; then
                    # STUB_TICK: a tick running for that many looks, or "forever".
                    n=0; [ ! -e "$STUB_DIR/ticks" ] || n=$(cat "$STUB_DIR/ticks")
                    echo $((n + 1)) > "$STUB_DIR/ticks"
                    if [ "''${STUB_TICK:-0}" = forever ] || [ "$n" -lt "''${STUB_TICK:-0}" ]; then s=active; else s=inactive; fi
                  else
                    s="''${STUB_RUNNER:-active}"
                    if [ -e "$STUB_DIR/drained" ]; then s=inactive; fi
                  fi
                  [ "$2" = --quiet ] || echo "$s"
                  [ "$s" = active ] ;;
                kill)
                  if [ "''${STUB_NEVER_DRAINS:-}" != 1 ]; then touch "$STUB_DIR/drained"; fi ;;
                reboot)
                  if [ "''${STUB_REBOOT:-}" = plain ]; then
                    # A plain reboot boots the newest entry: no loader variable may stand in its way,
                    # and no try may be marked for a kernel it never tried.
                    if [ -s "$STUB_DIR/default" ]; then echo "plain reboot with the default on $(cat "$STUB_DIR/default")"; exit 9; fi
                    if [ -s "$STUB_DIR/oneshot" ]; then echo "plain reboot with the one shot on $(cat "$STUB_DIR/oneshot")"; exit 9; fi
                    if [ -e "$STUB_DIR/state/tried" ] && grep -qF '${wanted}' "$STUB_DIR/state/tried"; then echo "plain reboot marked as a try"; exit 9; fi
                    if [ "''${STUB_RUNNER:-active}" = active ] && [ ! -e "$STUB_DIR/drained" ]; then echo "reboot before the drain"; exit 9; fi
                    echo "REBOOTED"; exit 0
                  fi
                  if [ "''${STUB_REBOOT:-}" != go ] && [ "''${STUB_REBOOT:-}" != refused ]; then
                    echo "UNEXPECTED reboot"; exit 1
                  fi
                  grep -qF '${wanted}' "$STUB_DIR/state/tried" || { echo "reboot before the marker"; exit 9; }
                  [ "$(cat "$STUB_DIR/default")" = "''${STUB_WANT_DEFAULT:-${entryName 88}}" ] \
                    || { echo "reboot with the default on $(cat "$STUB_DIR/default")"; exit 9; }
                  [ "$(cat "$STUB_DIR/oneshot")" = "''${STUB_WANT_ONESHOT:-${entryName 90}}" ] \
                    || { echo "reboot with the one shot on $(cat "$STUB_DIR/oneshot")"; exit 9; }
                  if [ "''${STUB_RUNNER:-active}" = active ] && [ "''${STUB_NEVER_DRAINS:-}" != 1 ] && [ ! -e "$STUB_DIR/drained" ]; then
                    echo "reboot before the drain"; exit 9
                  fi
                  if [ "''${STUB_REBOOT}" = refused ]; then exit 1; fi
                  echo "REBOOTED" ;;
                start) echo "STARTED $2" ;;
                *) echo "systemctl: not stubbed: $*" >&2; exit 64 ;;
              esac'';
            sleep = "exit 0";
          };
          # Booted on 6.18.59, 6.18.60 installed as generation 90. Generations 9, 87 and 88 boot the
          # running kernel: the fallback is the newest of them by number, not by text. Each entry is
          # named as 26.11 names one, by a hash, and holds its generation's line among others, as
          # 26.11's do: a name made from the generation finds none of them.
          setup = ''
            mkdir state entries profiles
            for v in aaa:6.18.59 bbb:6.18.60; do
              h=''${v%%:*}; n=''${v##*:}
              mkdir -p "store/$h-linux-$n" "store/$h-initrd-$n" "store/$h-modules-$n"
              touch "store/$h-linux-$n/bzImage" "store/$h-initrd-$n/initrd"
              sys=old; [ "$h" = aaa ] || sys=new
              mkdir "$sys"
              ln -s "$PWD/store/$h-linux-$n/bzImage" "$sys/kernel"
              ln -s "$PWD/store/$h-initrd-$n/initrd" "$sys/initrd"
              ln -s "$PWD/store/$h-modules-$n" "$sys/kernel-modules"
            done
            for g in 9 87 88; do ln -s ../old "profiles/system-$g-link"; done
            ln -s ../new profiles/system-90-link
            printf 'title NixOS\nversion Generation 9 NixOS Zokor 26.11 (Linux 6.18.59)\nsort-key nixos\n' > entries/${entryName 9}
            printf 'title NixOS\nversion Generation 87 NixOS Zokor 26.11 (Linux 6.18.59)\nsort-key nixos\n' > entries/${entryName 87}
            printf 'title NixOS\nversion Generation 88 NixOS Zokor 26.11 (Linux 6.18.59)\nsort-key nixos\n' > entries/${entryName 88}
            printf 'title NixOS\nversion Generation 90 NixOS Zokor 26.11 (Linux 6.18.60)\nsort-key nixos\n' > entries/${entryName 90}
            ln -s system-90-link profiles/system
            ln -s old booted
          '';
          inherit cases;
        };
      at = "reboot_nixci/external?";
      state = "/var/lib/nixci-kernel-reboot";
      # On the kernel that is installed.
      level = "rm booted; ln -s new booted; ";
      # A one try that came back on the new kernel: its default still set, the debt still open.
      tryLanded = level + "touch state/since; printf '%s\\n' ${entryName 88} > state/held; printf %s ${entryName 88} > default; ";
      # Generation g's entry as 26.11 names one, nixos-<sha256>.conf — a made-up hash, which the units
      # never read for its meaning.
      entryName = g: "nixos-${builtins.hashString "sha256" "nixci entry ${toString g}"}.conf";
      # The same four entries under 26.05's names, which hold the same lines.
      entries2605 = nixpkgs.lib.concatMapStrings (g: "mv entries/${entryName g} entries/nixos-generation-${toString g}.conf; ") [ 9 87 88 90 ];
      hoursAgo = n: "printf '%s\\n' \"$(( $(date +%s) - ${toString n} * 3600 ))\" > state/since; ";
      wanted = "bbb-linux-6.18.60/bzImage";
      red = why: "${at}success=false&error=${why}";
      green = "${at}success=true&error=";
    in
    {
    # The gate BUILDS the runner pin: GitLab's release binary, fetched against its pinned hash
    # and run against its pinned version (modules/gitlab-runner-release.nix), so a pin that
    # does not run cannot merge. Read off the host's own config — the one value the service
    # runs, never spelled twice. `nix flake check` builds every `checks` derivation, and
    # .gitlab-ci.yml runs it.
    checks.x86_64-linux.gitlab-runner =
      self.nixosConfigurations.nixci.config.services.gitlab-runner.package;

    # The runner's registration, read as NixOS's configure step reads it: the step learns which
    # entries are registered from `gitlab-runner list`'s own log lines, so a level that silenced them
    # would have it register both entries again at every start (modules/forge-runners.nix, THE FILE,
    # NEVER THE FLAG). The pinned binary under the box's own global settings, with one stand-in entry;
    # red unless the step's read names it — fired red on 2026-11-30 with the level on the command
    # line, which silences those lines (manamesh [[nixci-job-log-noise]]).
    checks.x86_64-linux.runner-registration-read =
      let
        pkgs = nixpkgs.legacyPackages.x86_64-linux;
        runner = self.nixosConfigurations.nixci.config.services.gitlab-runner;
      in
      pkgs.runCommand "runner-registration-read"
        { nativeBuildInputs = [ runner.package pkgs.jq pkgs.remarshal ]; } ''
          export HOME=$PWD
          printf '%s' ${pkgs.lib.escapeShellArg (builtins.toJSON runner.settings)} \
            | remarshal --if json --of toml > config.toml
          printf '[[runners]]\nname = "probe"\nurl = "https://forge.invalid"\ntoken = "glrt-probe"\nexecutor = "docker"\n' >> config.toml
          # The configure step's own read (nixpkgs' gitlab-runner module), word for word.
          read=$(CONFIG_FILE=$PWD/config.toml gitlab-runner --log-format json list 2>&1 | grep Token | jq -r '.msg +"," + .Token') || read=""
          if [ "$read" != "probe,glrt-probe" ]; then
            echo "runner-registration-read: under these settings the configure step reads '$read', not 'probe,glrt-probe':" >&2
            cat config.toml >&2
            exit 1
          fi
          echo "runner-registration-read: the configure step reads the entry under these settings:"
          cat config.toml
          touch "$out"
        '';

    # Every job on a docker network of its own (modules/forge-runners.nix, the addendum of 2026-12-04):
    # the flag reaches the runner only through `register`, which NixOS's configure step runs with each
    # entry's registrationFlags, and a spelling it does not take writes a wrong key without a word —
    # `FF_NETWORK_PER_BUILD=true` writes a key of that name (19.6.1, measured 2026-12-04), and the jobs
    # would ride docker's default bridge again, where docker hands them Google's pair. So each entry's
    # own flags go to the pinned binary's register against a stand-in GitLab, and the check is red
    # unless the config it writes turns the flag on in `[runners.feature_flags]`, where no job's
    # variables can turn it off (manamesh [[nixci-gate-jobs-own-resolver]]).
    checks.x86_64-linux.runner-network-per-build =
      let
        pkgs = nixpkgs.legacyPackages.x86_64-linux;
        inherit (pkgs) lib;
        runner = self.nixosConfigurations.nixci.config.services.gitlab-runner;
        # What GitLab answers a runner that registers with an authentication token: the token is good.
        stub = pkgs.writeText "verify-stub.py" ''
          import json, sys
          from http.server import BaseHTTPRequestHandler, HTTPServer
          class H(BaseHTTPRequestHandler):
              def log_message(self, *args):
                  pass
              def do_POST(self):
                  self.rfile.read(int(self.headers.get("Content-Length") or 0))
                  body = json.dumps({"id": 1, "token": "glrt-probe", "token_expires_at": "0001-01-01T00:00:00Z"}).encode()
                  self.send_response(200)
                  self.send_header("Content-Type", "application/json")
                  self.send_header("Content-Length", str(len(body)))
                  self.end_headers()
                  self.wfile.write(body)
          HTTPServer(("127.0.0.1", int(sys.argv[1])), H).serve_forever()
        '';
      in
      pkgs.runCommand "runner-network-per-build"
        { nativeBuildInputs = [ runner.package pkgs.python3 pkgs.remarshal pkgs.jq ]; } ''
          export HOME=$PWD
          port=18765
          python3 ${stub} "$port" &
          stub=$!
          trap 'kill "$stub"' EXIT
          for _ in $(seq 100); do
            if (exec 3<>"/dev/tcp/127.0.0.1/$port") 2>/dev/null; then break; fi
            sleep 0.1
          done
          ${lib.concatStrings (lib.mapAttrsToList (name: entry: ''
            : > config.toml
            if ! CONFIG_FILE=$PWD/config.toml gitlab-runner register --non-interactive --name ${name} \
                --url "http://127.0.0.1:$port" --token glrt-probe --executor ${entry.executor} \
                --docker-image ${entry.dockerImage} ${lib.concatStringsSep " " entry.registrationFlags} \
                > register.log 2>&1; then
              echo "runner-network-per-build: ${name}'s register failed:" >&2
              cat register.log >&2
              exit 1
            fi
            on=$(remarshal --if toml --of json --stringify config.toml | jq -r '.runners[0].feature_flags.FF_NETWORK_PER_BUILD // "unset"')
            if [ "$on" != true ]; then
              echo "runner-network-per-build: ${name}'s flags leave FF_NETWORK_PER_BUILD $on in [runners.feature_flags]:" >&2
              cat config.toml >&2
              exit 1
            fi
            echo "runner-network-per-build: ${name} registers FF_NETWORK_PER_BUILD = true in [runners.feature_flags]"
          '') runner.services)}
          touch "$out"
        '';

    # The health publisher (modules/health-publisher.nix): the unit's own text, as its unit runs
    # it, into every verdict it owes `hosts_nixci` — a count it cannot read said, never pushed as
    # none; a unit restarted in a loop named; the disk check's words pushed as it printed them, and
    # a check that could not run said — against estate-lib's stubs, with nixci's own: the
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
        cases = cases.hostHealthCases "hosts_nixci" ++ cases.diskHealthCases "hosts_nixci" ++ [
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
    # The kernel reboot (modules/kernel-reboot.nix): each unit's own text into every verdict it owes —
    # the tick's to `reboot_nixci`, the press's to the press — against a tree of systems and entries in
    # the stub folder. The stub's `reboot` is the property: it refuses unless a case asked for one, and
    # unless what must come first came first — for a one try the marker, the two loader variables and
    # the drain; for a plain reboot no loader variable at all, no try marked, and the drain — so a run
    # that reboots out of turn fails its case.
    checks.x86_64-linux.kernel-reboot = kernelRebootCheck {
      unit = "nixci-kernel-reboot";
      cases = [
        # Nothing owed.
        { name = "running what is installed: nothing to say"; setup = level; push = "";
          out = "running what is installed (linux-6.18.60)"; }
        { name = "a one try landed and the runner runs: the default cleared, the debt resolved";
          setup = tryLanded; push = green; callHas = "Bearer s3cret"; out = "${entryName 88} cleared"; }
        { name = "a one try landed but the runner does not run: not proven, the default stays, no push";
          setup = tryLanded; env.STUB_RUNNER = "failed"; push = ""; out = "gitlab-runner is failed"; }
        { name = "the default is one this script did not set: left alone, the debt still resolves";
          setup = tryLanded + "printf %s ${entryName 70} > default"; push = green; out = "did not set"; }
        { name = "the default cannot be read on a landed try: said";
          setup = tryLanded; env.STUB_BOOTCTL_STATUS = "fail"; push = red "kernel-default-unread"; }
        { name = "the default cannot be cleared: said";
          setup = tryLanded; env.STUB_SET_DEFAULT = "fail"; push = red "kernel-default-stuck"; }
        { name = "the resolving push fails: said, and the debt stays for the next tick";
          setup = level + "touch state/since"; env.STUB_CURL_RC = "7"; push = green; out = "debt resolves next tick"; }

        # A debt, and the reboot.
        { name = "a new kernel, the box idle: one try, drained, rebooted, the row green";
          env.STUB_REBOOT = "go"; push = green; out = "generation 90, ${entryName 90}"; }
        { name = "26.05's entries, named by generation: found by what they hold as well";
          setup = entries2605;
          env = { STUB_REBOOT = "go"; STUB_WANT_DEFAULT = "nixos-generation-88.conf"; STUB_WANT_ONESHOT = "nixos-generation-90.conf"; };
          push = green; out = "REBOOTED"; }
        { name = "the fallback's entry is gone: the next generation that boots the running kernel";
          setup = "rm entries/${entryName 88}";
          env = { STUB_REBOOT = "go"; STUB_WANT_DEFAULT = entryName 87; }; push = green; out = "REBOOTED"; }
        { name = "generation 9's line is not generation 90's: the fallback is 9's own entry";
          setup = "rm entries/${entryName 87} entries/${entryName 88}";
          env = { STUB_REBOOT = "go"; STUB_WANT_DEFAULT = entryName 9; }; push = green; out = "REBOOTED"; }
        { name = "two entries hold the fallback's generation: the next generation that boots the running kernel";
          setup = "cp entries/${entryName 88} entries/nixos-copy.conf";
          env = { STUB_REBOOT = "go"; STUB_WANT_DEFAULT = entryName 87; }; push = green; out = "REBOOTED"; }
        { name = "an older tried kernel does not hold a new one back";
          setup = "printf 'x y z\\n' > state/tried"; env.STUB_REBOOT = "go"; push = green; out = "REBOOTED"; }
        { name = "the runner is not running: no drain to wait for";
          env = { STUB_RUNNER = "inactive"; STUB_REBOOT = "go"; }; push = green; out = "REBOOTED"; }
        { name = "the debt is overdue when the box comes idle: red with its age, and rebooted";
          setup = hoursAgo 25; env.STUB_REBOOT = "go"; push = red "linux-6.18.60-unbooted-25h"; out = "REBOOTED"; }
        { name = "a job outlives the drain's bound: rebooted over it";
          env = { STUB_NEVER_DRAINS = "1"; STUB_REBOOT = "go"; }; push = green; out = "rebooting over it"; }
        { name = "systemd refuses the reboot: the runner started again, the unit failed";
          env.STUB_REBOOT = "refused"; push = green; rc = 1; out = "STARTED gitlab-runner"; }

        # A debt, and no reboot: the stub's `reboot` fails any of these that tries.
        { name = "tried already: no retry, red at once";
          setup = "printf '%s\\n' \"$(readlink -e new/kernel) $(readlink -e new/initrd) $(readlink -e new/kernel-modules)\" > state/tried";
          push = red "linux-6.18.60-tried-running-linux-6.18.59"; out = "not retrying"; }
        { name = "the marker unreadable: refused, never read as untried";
          setup = "mkdir state/tried"; push = red "linux-6.18.60-tried-unread"; }
        { name = "a container running: deferred, the row green";
          env.STUB_DOCKER_PS = "abc123"; push = green; out = "a container is running"; }
        { name = "a container running past 24 h: red with its age";
          setup = hoursAgo 30; env.STUB_DOCKER_PS = "abc123"; push = red "linux-6.18.60-unbooted-30h"; }
        { name = "docker unread: deferred and said, never read as idle";
          env.STUB_DOCKER_RC = "1"; push = green; out = "docker could not be read"; }
        { name = "the debt's clock unreadable: restarted and said";
          setup = "printf garbage > state/since"; env.STUB_DOCKER_PS = "abc123"; push = green; out = "its clock restarts"; }
        { name = "a boot fact unreadable: said, no reboot"; setup = "rm old/kernel"; push = red "kernel-facts-unread"; }
        { name = "no entry holds the new system's generation: refused, never rebooted without a net";
          setup = "rm entries/${entryName 90}"; push = red "linux-6.18.60-no-boot-entry"; out = "no entry on the ESP holds"; }
        { name = "two entries hold the new system's generation: refused, never a guess";
          setup = "cp entries/${entryName 90} entries/nixos-copy.conf"; push = red "linux-6.18.60-boot-entry-twice"; }
        { name = "the entries unreadable: refused, never read as none";
          setup = "rm -r entries"; push = red "linux-6.18.60-boot-entries-unread"; }
        { name = "no entry boots the running kernel: refused, never rebooted without a net";
          setup = "rm entries/${entryName 9} entries/${entryName 87} entries/${entryName 88}";
          push = red "linux-6.18.60-no-fallback-entry"; }
        { name = "the default cannot be set: no reboot, no marker";
          env.STUB_SET_DEFAULT = "fail"; push = red "linux-6.18.60-one-try-unset"; }
        { name = "the one shot cannot be set: no reboot, no marker";
          env.STUB_SET_ONESHOT = "fail"; push = red "linux-6.18.60-one-try-unset"; }
        { name = "the one shot does not read back: no reboot, no marker";
          env.STUB_SET_ONESHOT = "lie"; push = red "linux-6.18.60-one-try-unset"; out = "do not read back"; }
        { name = "bootctl unreadable after the writes: no reboot, no marker";
          env.STUB_BOOTCTL_STATUS = "fail"; push = red "linux-6.18.60-one-try-unset"; }
      ];
    };
    checks.x86_64-linux.press-reboot = kernelRebootCheck {
      unit = "nixci-press-reboot";
      cases = [
        # Kernel, initrd and modules changed: the one try, as the tick's — but never deferred.
        { name = "a new kernel staged: one try, drained, rebooted, nothing pushed";
          env.STUB_REBOOT = "go"; push = ""; out = "REBOOTED"; }
        { name = "a new kernel staged and a container running: drained, not deferred, rebooted";
          env = { STUB_DOCKER_PS = "abc123"; STUB_REBOOT = "go"; }; push = ""; out = "REBOOTED"; }
        { name = "a self-update tick running: waited out, then rebooted";
          env = { STUB_TICK = "3"; STUB_REBOOT = "go"; }; push = ""; out = "REBOOTED"; }
        { name = "systemd refuses the reboot: the runner started again, the unit failed";
          env.STUB_REBOOT = "refused"; push = ""; rc = 1; out = "STARTED gitlab-runner"; }
        { name = "a new kernel tried already: refused, the unit failed, no reboot";
          setup = "printf '%s\\n' \"$(readlink -e new/kernel) $(readlink -e new/initrd) $(readlink -e new/kernel-modules)\" > state/tried";
          push = ""; rc = 1; out = "not retrying"; }
        { name = "no entry holds the staged system's generation: refused, the unit failed, no reboot";
          setup = "rm entries/${entryName 90}"; push = ""; rc = 1; out = "no entry on the ESP holds"; }
        { name = "two entries hold the staged system's generation: refused, the unit failed, no reboot";
          setup = "cp entries/${entryName 90} entries/nixos-copy.conf"; push = ""; rc = 1; out = "more than one entry"; }
        { name = "the entries unreadable: refused, the unit failed, no reboot";
          setup = "rm -r entries"; push = ""; rc = 1; out = "the entries on the ESP could not be read"; }
        { name = "26.05's entries, named by generation: found by what they hold as well";
          setup = entries2605;
          env = { STUB_REBOOT = "go"; STUB_WANT_DEFAULT = "nixos-generation-88.conf"; STUB_WANT_ONESHOT = "nixos-generation-90.conf"; };
          push = ""; out = "REBOOTED"; }
        { name = "no entry boots the running kernel: refused, the unit failed, no reboot";
          setup = "rm entries/${entryName 9} entries/${entryName 87} entries/${entryName 88}";
          push = ""; rc = 1; out = "nothing to fall back to"; }
        { name = "a self-update tick outlasting the bound: refused, the unit failed, no reboot";
          env.STUB_TICK = "forever"; push = ""; rc = 1; out = "a self-update tick has run"; }
        { name = "a boot fact unreadable: refused, the unit failed, no reboot";
          setup = "rm old/kernel"; push = ""; rc = 1; out = "could not be read"; }

        # Kernel, initrd and modules unchanged: a plain reboot into the newest entry.
        { name = "the kernel unchanged: drained, a plain reboot, no loader variable set";
          setup = level; env.STUB_REBOOT = "plain"; push = ""; out = "REBOOTED"; }
        { name = "the kernel unchanged, an earlier try's default still set: cleared, then a plain reboot";
          setup = tryLanded; env.STUB_REBOOT = "plain"; push = ""; out = "cleared"; }
        { name = "the kernel unchanged, a default set by hand: refused, the unit failed, no reboot";
          setup = level + "printf %s ${entryName 70} > default"; push = ""; rc = 1; out = "which this script did not set"; }
        { name = "the kernel unchanged, a one shot pending: refused, the unit failed, no reboot";
          setup = level + "printf %s ${entryName 70} > oneshot"; push = ""; rc = 1; out = "a one-shot entry is set"; }
        { name = "the kernel unchanged, the loader unreadable: refused, the unit failed, no reboot";
          setup = level; env.STUB_BOOTCTL_STATUS = "fail"; push = ""; rc = 1; out = "could not be read"; }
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

        # LAN-primary networking with event-driven Wi-Fi failover (HouseWiFi), whose profiles are
        # estate-lib's: the access point's 5 GHz radio while it is there, its 2.4 GHz radio only while it
        # is not, and back once it returns (manamesh [[forge-sidecar-mesh-drops]]).
        ./modules/lan-wifi-failover.nix
        "${estate-lib}/wifi.nix"

        # This box in the estate's shutdown: the user forgebee's run powers it off as (manamesh
        # ADR-0026; estate-lib's estate-off.nix).
        ./modules/estate-off.nix

        # Unattended GitOps self-update (headless replacement for nixsurfer's login engine).
        ./modules/self-update.nix

        # The self-update's tick also boots an installed kernel, with one try at it, when no job
        # is running (manamesh ADR-0097's amendment, [[nixci-reboot-into-kernel]]).
        ./modules/kernel-reboot.nix

        # The press's reboot lane (manamesh ADR-0101, [[press-one-order]]): msa2's press asks this box's
        # landing state and starts its reboot — the one try above, with the press's turns.
        ./modules/press-lane.nix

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
        # The settings every estate Nix runs with (estate-lib, manamesh ADR-0096's amendment of
        # 2026-11-10): HTTP/2 off, so each download from cache.nixos.org gets a connection of its
        # own. The gate image's nix.conf carries the same, from the same file.
        "${estate-lib}/nix-settings.nix"
        # Strict reverse-path filtering, which NixOS 26.11 makes loose by default (estate-lib, manamesh
        # ADR-0068's amendment #13 — Daniel: "keep strict").
        "${estate-lib}/reverse-path.nix"
        # Every NetBird client on the box logs warnings and errors only — the agent, at warn in
        # configuration.nix — and estate-lib refuses one at any other level (manamesh
        # [[reduce-log-noise]]: at INFO NetBird wrote most of the estate's journal text).
        "${estate-lib}/netbird-level.nix"
        # A unit that a timer starts every 15 minutes or more often runs without systemd's lines about
        # each run that goes well: what the unit prints stays, at notice, and so does every line about
        # a run that fails (estate-lib, manamesh [[reduce-log-noise]]). The module reads the timers; the
        # self-update's calendar timer is not one it reads.
        "${estate-lib}/quiet-timers.nix"
        # This box's Nix asks the estate's cache first — msa2's store, over the mesh — and trusts
        # cache.nixos.org's key alone for it, which the module holds at the build (estate-lib,
        # manamesh ADR-0102 decision 2). configuration.nix hands it the cache's address, and
        # modules/forge-runners.nix hands the same address to the gate image.
        "${estate-lib}/nix-cache.nix"
        # The box looks names up through a resolver of its own — unbound behind resolved, NetBird's
        # names alone keeping a public fallback (manamesh ADR-0105) — and writes what the row
        # mesh_relays reads of it: its lookup and its agent's relay (estate-lib; configuration.nix
        # hands both their addresses, the mesh's zone and where the facts go).
        "${estate-lib}/own-resolver.nix"
        "${estate-lib}/mesh-relay-facts.nix"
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
