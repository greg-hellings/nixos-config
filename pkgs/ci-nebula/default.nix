{
  writeShellApplication,
  coreutils,
  curl,
  gnugrep,
  gnused,
  nebula,
  writeText,
  lib,
  ...
}:

# Brings a CI runner onto the nebula.thehellings.com overlay as `ci1`, and
# tears it down again. Everything about the mesh (lighthouse, home-LAN
# route, the hostnames the niks3 push needs) comes from network.json, so the
# workflow only has to supply the cert and key.
let
  metadata = builtins.fromJSON (builtins.readFile ../../network.json);
  inherit (metadata.hosts) genesis hosea linode;
  inherit (metadata.external) nas1;
  port = 4242;

  config = writeText "ci1-nebula.yml" (
    builtins.toJSON {
      pki = {
        ca = "@DIR@/ca.crt";
        cert = "@DIR@/host.crt";
        key = "@DIR@/host.key";
      };
      static_host_map.${linode.nebulaIp} = [ "${linode.connectAddr}:${toString port}" ];
      lighthouse.hosts = [ linode.nebulaIp ];
      relay = {
        relays = [ linode.nebulaIp ];
        use_relays = true;
      };
      listen = {
        host = "0.0.0.0";
        port = 0;
      };
      punchy = {
        punch = true;
        respond = true;
      };
      # macOS only accepts utunN names; leaving it unset picks a free one.
      tun.unsafe_routes = [
        {
          route = "10.42.0.0/16";
          via = genesis.nebulaIp;
        }
      ];
      logging.level = "info";
      firewall = {
        outbound = [
          {
            port = "any";
            proto = "any";
            host = "any";
          }
        ];
        # CI runners never need to accept connections.
        inbound = [
          {
            port = "any";
            proto = "icmp";
            host = "any";
          }
        ];
      };
    }
  );

  # The runner has no access to the home DNS, so pin the names niks3 hands
  # out (its own API, and nas1 for the presigned S3 upload URLs).
  hostsEntries = lib.concatStringsSep "\n" [
    "${hosea.nebulaIp} hosea.nebula.thehellings.com hosea.nebula"
    "${nas1.ip} nas1.thehellings.lan niks3.nas1.thehellings.lan"
  ];
in
writeShellApplication {
  name = "ci-nebula";
  runtimeInputs = [
    coreutils
    curl
    gnugrep
    gnused
  ];
  text = ''
    NEBULA=${lib.getExe' nebula "nebula"}
    CONFIG_TEMPLATE=${config}
    CA_CRT=${../../secrets/nebula/ca.crt}
    PROBE_IP=${hosea.nebulaIp}
    HOSTS_ENTRIES=${lib.escapeShellArg hostsEntries}
  ''
  + builtins.readFile ./ci-nebula.sh;
}
