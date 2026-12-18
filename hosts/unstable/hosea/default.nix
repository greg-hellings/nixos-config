# Edit this configuration file to define what should be installed on
# your system.	Help is available in the configuration.nix(5) man page
# and in the NixOS manual (accessible by running ‘nixos-help’).

{
  config,
  lib,
  metadata,
  pkgs,
  top,
  ...
}:
let
  wanInterface = "enp2s0";
  lanInterface = "enp1s0";
  lanIpAddress = metadata.hosts.${config.networking.hostName}.ip;
in

{
  imports = [
    # Include the results of the hardware scan.
    ./hardware-configuration.nix
    top.niks3.nixosModules.niks3
  ];

  age.secrets = {
    cache-private-key = {
      file = ../../../secrets/cache-private-key.age;
      owner = "niks3";
    };
    grafana-secret-key = {
      file = ../../../secrets/grafana-secret-key.age;
      owner = "grafana";
    };
    niks3-access-key-id = {
      file = ../../../secrets/niks3/access_key_id.age;
      owner = "niks3";
    };
    niks3-api-token = {
      file = ../../../secrets/niks3/api_token.age;
      owner = "niks3";
    };
    niks3-secret-access-key = {
      file = ../../../secrets/niks3/secret_access_key.age;
      owner = "niks3";
    };
  };

  # Bootloader
  boot = {
    loader = {
      systemd-boot.enable = true;
      efi = {
        canTouchEfiVariables = true;
        efiSysMountPoint = "/boot/";
      };
    };
    extraModprobeConfig = "vboxdrv";
  };

  environment.systemPackages = with pkgs; [
    clinfo
    jellyfin-ffmpeg
    libva-utils
    mesa-demos
    radeontop
    vulkan-tools
  ];

  greg = {
    metrics = {
      smartctl = true;
      extraPorts = [ 3001 ]; # grafana /metrics
    };
    home = true;
    nebula.enable = true;
    proxies = {
      "jellyfin.thehellings.lan".target = "http://localhost:8096/";
      "grafana.thehellings.lan".target = "http://localhost:3001/";
    };
    tailscale = {
      enable = true;
      tags = [ "home" ];
    };
    backup.jobs.albyhub = {
      src = "/chain/alby";
      dest = "albyhub";
      pre = "systemctl stop albyhub || true";
      post = "systemctl start albyhub";
    };
  };

  hardware = {
    enableAllFirmware = true;
    enableRedistributableFirmware = true;
    graphics = {
      enable = true;
      extraPackages = with pkgs; [
        intel-media-driver
        intel-vaapi-driver
        libva-vdpau-driver
        #intel-media-sdk
        intel-compute-runtime
        vpl-gpu-rt
      ];
    };
  };

  networking = {
    defaultGateway = metadata.infra.gw;
    hostName = "hosea";
    interfaces = {
      "${wanInterface}".useDHCP = true;
      "${lanInterface}" = {
        useDHCP = false;
        ipv4.addresses = [
          {
            address = lanIpAddress;
            prefixLength = 16;
          }
        ];
      };
    };
    firewall.interfaces.nebula0.allowedTCPPorts = [ 5751 ];
    nameservers = [ metadata.infra.dns ];
  };

  services = {
    jellyfin = {
      enable = true;
      openFirewall = true;
    };
    ytdl-sub = {
      user = "nobody";
      group = "nogroup";
      instances = {
        youtube = {
          enable = true;
          config = {
            configuration.working_directory = lib.mkForce "/var/lib/ytdl-sub/working";
            presets = {
              "You Tube" = {
                preset = [
                  "Jellyfin TV Show by Date"
                  "Max 2160p"
                  "Only Recent Archive"
                ];
                overrides = {
                  tv_show_directory = "/video/yt/shows";
                };
              };
              "Dota" = {
                preset = [
                  "Jellyfin TV Show by Date"
                  "Max 2160p"
                  "Only Recent Archive"
                  "Filter Duration"
                ];
                overrides = {
                  filter_duration_min_s = 121;
                  tv_show_directory = "/video/yt/dota";
                };
              };
            };
          };
          readWritePaths = [
            "/var/lib/ytdl-sub/working"
            "/video/yt/dota"
            "/video/yt/shows"
          ];
          schedule = "*:0/5";
          subscriptions = {
            "You Tube" = {
              "Aircrete Harry" = "https://www.youtube.com/@AircreteHarry";
              "Aptera Owners Club" = "https://www.youtube.com/@ApteraOwnersClub";
              "DeBoss Garage" = "https://www.youtube.com/@DEBOSSGARAGE";
              "Destination Adventure" = "https://www.youtube.com/@Destination_Adventure";
              "Dividendology" = "https://www.youtube.com/@Dividendology";
              "Dome Gaia" = "https://www.youtube.com/@domegaia";
              "Dustups" = "https://www.youtube.com/@dustupstexas";
              "Edison Motors" = "https://www.youtube.com/@EdisonMotors";
              "Hardware Haven" = "https://www.youtube.com/@HardwareHaven";
              "KTZ Systems" = "https://www.youtube.com/@ktzsystems";
              "Lets Get Rusty" = "https://www.youtube.com/@LetsGetRusty";
              "NAS Compares" = "https://www.youtube.com/@nascompares";
              "Off Grid Dome Living" = "https://www.youtube.com/@off-griddomeliving8018";
              "Serve The Home" = "https://www.youtube.com/@ServeTheHomeVideo";
              "The Campulance Man" = "https://www.youtube.com/@TheCampulanceMan";
              "The DIY HVAC Guy" = "https://www.youtube.com/@diyhvacguy";
              "Undecided" = "https://www.youtube.com/@UndecidedMF";
              "Weekend Update" = "https://www.youtube.com/playlist?list=PLS_gQd8UB-hJZaYQLoQJ4XowUpXXjFxaV";
            };
            "Dota" = {
              "BLAST SLAM Dota 2" = "https://www.youtube.com/@BLASTDota";
              "Dota 2" = "https://www.youtube.com/@dota2";
              "Dota 2 Rapier" = "https://www.youtube.com/@Dota2Rapier";
              "ESL Dota 2" = "https://www.youtube.com/@ESLDota2";
              "Fissure Dota 2 En" = "https://www.youtube.com/@fiss_dota2_en";
              "Fissure Dota 2" = "https://www.youtube.com/@fissure_studio";
              "Noob From UA" = "https://www.youtube.com/@NoobFromUA";
              "PGL Dota 2" = "https://www.youtube.com/@PGL_DOTA2";
            };
          };
        };
      };
    };
    grafana = {
      enable = true;
      provision = {
        enable = true;
        dashboards.settings.providers = [
          {
            name = "Dashboards";
            disableDeletion = true;
            options = {
              path = "/etc/grafana-dashboards";
              foldersFromFilesStructure = true;
            };
          }
        ];
        # In-cluster Prometheus/Alertmanager (manifests/monitoring), exposed via
        # Traefik on the k3s keepalived VIP.
        datasources.settings = {
          deleteDatasources = [ ];
          datasources = [
            {
              name = "Prometheus";
              type = "prometheus";
              uid = "prometheus";
              url = "http://prometheus.k3s.thehellings.lan";
              access = "proxy";
              isDefault = true;
              editable = false;
              jsonData = {
                httpMethod = "POST";
                timeInterval = "30s";
                prometheusType = "Prometheus";
                manageAlerts = true;
                alertmanagerUid = "alertmanager";
              };
            }
            {
              name = "Alertmanager";
              type = "alertmanager";
              uid = "alertmanager";
              url = "http://alertmanager.k3s.thehellings.lan";
              access = "proxy";
              editable = false;
              jsonData = {
                implementation = "prometheus";
                handleGrafanaManagedAlerts = false;
              };
            }
          ];
        };
      };
      settings = {
        security.secret_key = "$__file{${config.age.secrets.grafana-secret-key.path}}";
        server = {
          domain = "${config.networking.hostName}.nebula.thehellings.com";
          enforce_domain = false;
          http_addr = "0.0.0.0";
          enable_gzip = true;
          http_port = 3001;
        };
        analytics.reporting_enabled = false;
        # Exposed on :3001/metrics for Prometheus
        metrics.enabled = true;
      };
    };
    niks3 = {
      enable = true;

      apiTokenFile = config.age.secrets.niks3-api-token.path;
      gc.enable = false;
      httpAddr = "${metadata.hosts.hosea.nebulaIp}:5751";
      cacheUrl = "http://niks3.nas1.thehellings.lan:30189/";
      nginx = {
        enable = true;
        domain = "hosea.nebula";
        enableACME = false;
        forceSSL = false;
      };
      s3 = {
        accessKeyFile = config.age.secrets.niks3-access-key-id.path;
        bucket = "niks3";
        endpoint = "nas1.thehellings.lan:30188";
        secretKeyFile = config.age.secrets.niks3-secret-access-key.path;
        useSSL = false;
      };
      signKeyFiles = [ config.age.secrets.cache-private-key.path ];
    };
    prometheus.exporters.graphite.enable = true;
    # Configure keymap
    xserver.xkb = {
      layout = "us";
      variant = "";
    };
  };

  systemd.mounts =
    let
      nfs = name: {
        what = "nas1.thehellings.lan:/mnt/all/${name}";
        type = "nfs";
        name = "${name}.mount";
        where = "/${name}";
        requires = [ "tailscaled-autoconnect.service" ];
        after = [ "tailscaled-autoconnect.service" ];
        wantedBy = [ "multi-user.target" ];
        mountConfig.Options = "_netdev,noexec,timeo=50,retrans=5,soft";
      };
    in
    [
      (nfs "music")
      (nfs "photos")
      (nfs "video")
    ];

  # After first deploy: create a Grafana service account + API token for Klaatu
  # via the Grafana UI, then encrypt it: agenix -e secrets/grafana-api-token.age
  age.secrets.grafana-api-token = {
    file = ../../../secrets/grafana-api-token.age;
    owner = "grafana";
  };

  # Dashboards are generated by ./grafana/gen-dashboards.py (re-run after editing it)
  # and provisioned read-only from the store; folders follow the directory layout.
  environment.etc."grafana-dashboards".source = ./grafana/dashboards;

  users.users = {
    greg.extraGroups = [ "vboxusers" ];

    jellyfin.extraGroups = [
      "video"
      "render"
    ];
  };
}
