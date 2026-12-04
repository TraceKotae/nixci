{ config, pkgs, ... }:
# modules/lan-facts.nix — serve this box's firewall, as netfilter holds it, to msa2
# (manamesh ADR-0068 #9; [[host-lan-accept-list]]).
#
# Every estate box takes the mesh's port and nothing else from the LAN (manamesh ADR-0068
# #6, #7; configuration.nix holds this box's half), and msa2's lan-accept-reporter reads
# every box's live filter table back and walks it with the rule manamesh's gate holds the
# flake hosts to — so this box keeps no copy of the rule, only the table it is read from.
# Its health push cannot carry one: Gatus's push is `?success=&error=`, a verdict channel.
# So this is the kopia hubstats mold the Pis' pihealth already took (8731 kopia, 8733 the
# Pis and here): a oneshot writes /run/lan-facts/filter.json, a stdlib server serves that
# directory read-only on wt0:8733, and msa2 fetches it. No secrets, no bearer: firewall
# rules, with the mesh ACL (host_msa2 -> host_nixci:8733, manamesh netbird/policies.tf
# srv_acc_nixci_facts_tcp) plus the wt0-only firewall as the entire auth story — a gate
# job's packet arrives on its job's docker bridge, never wt0, so no job reaches it.
#
# ⭐ NOT folded into health-publisher, whose timer already runs: that unit's failures PAGE,
# and a hiccup writing a facts file must not ring a phone (the pihealth reasoning).
let
  port = 8733;
  # The iptables the firewall itself runs: another one would read a different backend's
  # tables (empty), and empty must never read as "no doors".
  fw = config.networking.firewall.package;
  # SimpleHTTPRequestHandler logs every request to stderr — keep it out of the journal
  # (the kopia hubstats reasoning verbatim).
  server = pkgs.writeText "lan-facts-server.py" ''
    import functools
    from http.server import SimpleHTTPRequestHandler, ThreadingHTTPServer


    class Handler(SimpleHTTPRequestHandler):
        def log_message(self, *args):
            pass


    Handler.extensions_map[".json"] = "application/json"
    # 0.0.0.0 so the socket never races wt0's address assignment (the kopia-server
    # precedent); the firewall restricts reachability to wt0.
    ThreadingHTTPServer(
        ("0.0.0.0", ${toString port}), functools.partial(Handler, directory="/run/lan-facts")
    ).serve_forever()
  '';
in
{
  # tmpfiles, not RuntimeDirectory: a oneshot's runtime dir is torn down when the unit goes
  # inactive, i.e. right after every run — and the server would then serve nothing.
  systemd.tmpfiles.rules = [ "d /run/lan-facts 0755 root root -" ];

  networking.firewall.interfaces.wt0.allowedTCPPorts = [ port ];

  # `wantedBy multi-user.target` + oneshot: every switch-to-configuration starts it, so the
  # table is written again right after a switch reloads the firewall; the timer is the
  # freshness floor for a change no switch made.
  systemd.services.lan-facts = {
    description = "Write the firewall's filter table to /run/lan-facts/filter.json (manamesh lan-accept read-back)";
    wantedBy = [ "multi-user.target" ];
    after = [ "firewall.service" ];
    path = [ pkgs.coreutils pkgs.jq ];
    serviceConfig.Type = "oneshot";
    script = ''
      set -euo pipefail
      # The filter table's rules, both families, raw. NixOS prepends `set -e`, so each read
      # carries its sentinel: a table that could not be read is null, never an empty list.
      fw4=$(${fw}/bin/iptables -w -S | jq -Rsc 'split("\n") | map(select(length > 0))') || fw4=""
      fw6=$(${fw}/bin/ip6tables -w -S | jq -Rsc 'split("\n") | map(select(length > 0))') || fw6=""
      {
        printf '{"schema": "lan-filter/v1", "collected_at": "%s", "host": "%s",\n' \
          "$(date -u +%Y-%m-%dT%H:%M:%SZ)" "${config.networking.hostName}"
        printf ' "filter_v4": %s,\n "filter_v6": %s}\n' "''${fw4:-null}" "''${fw6:-null}"
      } >/run/lan-facts/.filter.json.tmp
      mv /run/lan-facts/.filter.json.tmp /run/lan-facts/filter.json
    '';
  };

  systemd.timers.lan-facts = {
    description = "Periodic firewall table snapshot (manamesh lan-accept read-back)";
    wantedBy = [ "timers.target" ];
    timerConfig = {
      OnBootSec = "45s";
      OnUnitActiveSec = "5min";
      AccuracySec = "30s";
    };
  };

  systemd.services.lan-facts-server = {
    description = "Serve /run/lan-facts read-only on wt0:${toString port} (manamesh lan-accept read-back)";
    after = [ "network.target" ];
    wantedBy = [ "multi-user.target" ];
    serviceConfig = {
      ExecStart = "${pkgs.python3}/bin/python3 ${server}";
      Restart = "always";
      RestartSec = 5;
      # Least privilege: a static reader needs nothing but the socket + /run.
      DynamicUser = true;
      NoNewPrivileges = true;
      ProtectSystem = "strict";
      ProtectHome = true;
      PrivateTmp = true;
    };
  };
}
