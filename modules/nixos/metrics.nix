{
  config,
  lib,
  pkgs,
  ...
}:

# Prometheus exporters for every NixOS host, scraped by the in-cluster
# Prometheus (manifests/monitoring). Core host metrics (node, systemd, ping)
# live in hosts/baseline.nix; this module adds the service-specific exporters
# automatically whenever the corresponding service is enabled on a host, and
# opens every enabled exporter's port:
#   - on nebula0 for all hosts (covers linode / roaming hosts), and
#   - on every interface for LAN hosts (greg.home), matching home.nix's
#     existing policy, so pods on k3s nodes (which arrive via cni0/flannel)
#     can scrape too.
let
  cfg = config.greg.metrics;
  svc = config.services;
  exp = svc.prometheus.exporters;

  # Exporters whose port should be reachable by Prometheus when enabled.
  exporterNames = [
    "node"
    "systemd"
    "ping"
    "smartctl"
    "nginx"
    "postgres"
    "mysqld"
    "bind"
    "fail2ban"
    "graphite"
  ];
  exporterPorts = lib.concatMap (
    n: lib.optional (exp ? ${n} && exp.${n}.enable) exp.${n}.port
  ) exporterNames;
  ports = lib.unique (exporterPorts ++ cfg.extraPorts);

  # stub_status lives on its own loopback-only port. Do NOT use
  # services.nginx.statusPage: it adds a vhost on 0.0.0.0:80, which
  #   - breaks nginx entirely where something else owns :80 (linode's
  #     haproxy -> nginx bind() failure -> Nextcloud 502), and
  #   - is shadowed by an existing default_server vhost elsewhere (jeremiah
  #     -> /nginx_status 404, nginx_up 0).
  nginxStatusPort = 9112;
in
{
  options.greg.metrics = {
    enable = lib.mkOption {
      type = lib.types.bool;
      default = true;
      description = "Enable service exporters for Prometheus and open their ports.";
    };
    smartctl = lib.mkOption {
      type = lib.types.bool;
      default = false;
      description = "Run smartctl_exporter (only useful on hosts with physical disks).";
    };
    extraPorts = lib.mkOption {
      type = lib.types.listOf lib.types.port;
      default = [ ];
      description = "Additional application metrics ports to open to Prometheus.";
    };
  };

  config = lib.mkIf cfg.enable {
    services = {
      prometheus.exporters = {
        smartctl = lib.mkIf cfg.smartctl {
          enable = true;
          maxInterval = "5m";
        };

        nginx = lib.mkIf svc.nginx.enable {
          enable = true;
          scrapeUri = "http://127.0.0.1:${toString nginxStatusPort}/nginx_status";
        };

        postgres = lib.mkIf svc.postgresql.enable {
          enable = true;
          runAsLocalSuperUser = true;
          dataSourceName = "user=postgres host=/run/postgresql dbname=postgres sslmode=disable";
        };

        # NixOS creates 'mysql'@'localhost' IDENTIFIED WITH unix_socket, so the
        # exporter (running as the mysql user) needs no password.
        mysqld = lib.mkIf svc.mysql.enable {
          enable = true;
          runAsLocalSuperUser = true;
          configFile = pkgs.writeText "mysqld-exporter.cnf" ''
            [client]
            user=${svc.mysql.user}
            socket=/run/mysqld/mysqld.sock
          '';
        };

        bind = lib.mkIf svc.bind.enable {
          enable = true;
          bindURI = "http://127.0.0.1:8053/";
        };

        fail2ban = lib.mkIf svc.fail2ban.enable {
          enable = true;
          host = "0.0.0.0";
          exitOnError = false;
        };
      };

      nginx.virtualHosts."nginx-status" = lib.mkIf svc.nginx.enable {
        listen = [
          {
            addr = "127.0.0.1";
            port = nginxStatusPort;
          }
        ];
        locations."= /nginx_status".extraConfig = ''
          stub_status on;
          access_log off;
          allow 127.0.0.1;
          deny all;
        '';
      };

      bind.extraConfig = lib.mkIf svc.bind.enable ''
        statistics-channels {
          inet 127.0.0.1 port 8053 allow { 127.0.0.1; };
        };
      '';
    };

    networking.firewall = {
      interfaces.nebula0.allowedTCPPorts = ports;
      allowedTCPPorts = lib.mkIf config.greg.home ports;
    };
  };
}
