# LAN-primary / Wi-Fi-failover networking (Daniel, 2026-07-28). The box lives on
# Ethernet; Wi-Fi ("HouseWiFi") exists ONLY as the fallback path for when the
# cable/switch side is gone, so the radio is kept OFF whenever the LAN carrier is up.
#
# Event-driven, not polled: a NetworkManager dispatcher hook maps ethernet
# up/down straight to radio off/on — zero detection latency, and the retry loop
# for an absent SSID comes free from NM itself (radio on + autoconnect profile =
# periodic rescan until HouseWiFi appears). One gap events can't cover: the radio
# state PERSISTS across reboots (NetworkManager.state), so a box shut down on LAN
# (radio off) and booted without LAN would see no carrier-change event and stay
# dark — the boot-time oneshot below reconciles exactly that case.
{ config, lib, pkgs, ... }:
let
  eth = "enp1s0";
  nmcli = "${pkgs.networkmanager}/bin/nmcli";
in
{
  networking.networkmanager = {
    enable = true;
    # The mesh interface and docker plumbing are other daemons' property.
    unmanaged = [ "interface-name:wt0" "interface-name:docker0" "interface-name:veth*" ];
    wifi.powersave = false; # failover link — reliability over milliwatts

    # The event side: NM invokes this on every device event as <iface> <action>.
    dispatcherScripts = [{
      type = "basic";
      source = pkgs.writeText "lan-wifi-failover" ''
        case "$1:$2" in
          ${eth}:up)   ${nmcli} radio wifi off ;;
          ${eth}:down) ${nmcli} radio wifi on ;;
        esac
      '';
    }];
  };

  # HouseWiFi is the estate boxes' own Wi-Fi (VLAN 36, manamesh control/lan): one key per box,
  # bound to its Wi-Fi MAC on the controller — this box's own key, via sops (repo dir is
  # Nextcloud-synced — no plaintext in the tree). Its profiles are estate-lib's wifi.nix, as forgebee's
  # and wallbee's (manamesh [[forge-sidecar-mesh-drops]]): the access point's 5 GHz radio while it is
  # there, its 2.4 GHz radio only while it is not — NetworkManager falls back by itself — and
  # `wifi-5ghz` brings the box back every 15 minutes; with the radio off for the cable it sees no
  # network and leaves it alone. A changed profile takes effect at the connection's next start:
  # `nmcli connection up housewifi`.
  manamesh.wifi = {
    enable = true;
    ssid = "HouseWiFi";
    id = "housewifi";
    interface = "wlo1";
    environmentFile = config.sops.secrets.wifi-psk-env.path;
  };
  sops.secrets.wifi-psk-env = { };

  # The boot side: reconcile the persisted radio state against actual LAN carrier.
  systemd.services.lan-wifi-reconcile = {
    description = "reconcile Wi-Fi radio against LAN carrier at boot";
    after = [ "NetworkManager.service" ];
    requires = [ "NetworkManager.service" ];
    wantedBy = [ "multi-user.target" ];
    serviceConfig.Type = "oneshot";
    script = ''
      # Give the NIC a moment to negotiate — deciding before link-up would blip
      # the radio on for nothing on every LAN boot.
      for _ in $(seq 1 10); do
        [ "$(cat /sys/class/net/${eth}/carrier 2>/dev/null)" = "1" ] && break
        sleep 1
      done
      if [ "$(cat /sys/class/net/${eth}/carrier 2>/dev/null)" = "1" ]; then
        ${nmcli} radio wifi off
      else
        ${nmcli} radio wifi on
      fi
    '';
  };
}
