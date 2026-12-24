{
  config,
  lib,
  metadata,
  pkgs,
  top,
  ...
}:

# Build farm based on nix-grpc-store
# (https://github.com/Mic92/nix-grpc-store/blob/main/docs/farm.md).
#
# Layout:
#   * jeremiah  - builder + scheduler, and runs the envoy balancer that
#                 clients talk to (greg.nix-farm.scheduler.enable)
#   * isaiah,
#     zeke      - builders that register with the scheduler on jeremiah
#                 (greg.nix-farm.builder.enable)
#   * everyone  - grpc:// build hook pointed at the balancer instead of the
#     else        old ssh-ng remote builders (greg.nix-farm.client.enable)
#
# Built outputs are published to the niks3 cache on hosea, which is also
# what the nodes substitute from, so the builders share one store.
#
# PKI: a private CA lives in secrets/nix-farm (ca.crt public, ca.key.age
# encrypted to the user keys only). Certificates:
#   worker-<host>  builder/scheduler server + client cert
#   lb-<host>      envoy, towards the nodes (and as its listener cert)
#   ci-<host>      each client host, towards the balancer
# See secrets/nix-farm/README.md for issuing new ones.
#
# nixbot (CI on jeremiah) doesn't use a certificate. It mints a short-lived
# OIDC token per build (services.nixbot.buildStore.oidcAudience), and the
# nodes verify it against nixbot's JWKS (greg.nix-farm.nixbot). A key file
# wouldn't work there anyway: nixbot's eval sandbox can't read /run/agenix,
# and import-from-derivation builds connect to the farm from inside it.

let
  cfg = config.greg.nix-farm;
  host = config.networking.hostName;
  certDir = ../../secrets/nix-farm;

  schedulerIp = metadata.hosts.${cfg.schedulerHost}.nebulaIp;
  schedulerAddr = "${schedulerIp}:${toString cfg.nodePort}";
  balancerHost = "${cfg.schedulerHost}.nebula.thehellings.com";

  caFile = "${certDir}/ca.crt";
  systems = metadata.hosts.${cfg.schedulerHost}.systems;

  isNode = cfg.builder.enable || cfg.scheduler.enable;
in
{
  options.greg.nix-farm = {
    builder.enable = lib.mkEnableOption "running builds for the nix-grpc-store build farm";

    scheduler.enable = lib.mkEnableOption ''
      the build farm scheduler and its envoy balancer on this host. This
      host is also a builder
    '';

    client.enable = lib.mkEnableOption ''
      sending builds to the build farm through the grpc:// build hook,
      instead of the ssh-ng remote builders
    '';

    schedulerHost = lib.mkOption {
      type = lib.types.str;
      default = "jeremiah";
      description = "Host in network.json that runs the scheduler and balancer";
    };

    nodePort = lib.mkOption {
      type = lib.types.port;
      default = 50052;
      description = "Port nix-grpc-daemon listens on for the balancer and the other nodes";
    };

    balancerPort = lib.mkOption {
      type = lib.types.port;
      default = 50051;
      description = "Port the envoy balancer listens on for clients";
    };

    maxJobs = lib.mkOption {
      type = lib.types.ints.positive;
      # Was 64: two clients' wide builds piled onto jeremiah and OOMed it.
      default = 32;
      description = "Builds a client sends to the farm at once, per system";
    };

    nixbot = {
      enable = lib.mkOption {
        type = lib.types.bool;
        default = true;
        description = "Accept nixbot's per-build OIDC tokens on the farm nodes";
      };

      issuer = lib.mkOption {
        type = lib.types.str;
        default = "http://buildbot.nebula.thehellings.com:8010";
        description = ''
          nixbot's issuer URL, the `iss` claim of its tokens. It must match
          exactly. nixbot serves the discovery document and JWKS under it
          without authentication.
        '';
      };

      audience = lib.mkOption {
        type = lib.types.str;
        default = "nix-farm";
        description = "Audience nixbot requests tokens for (services.nixbot.buildStore.oidcAudience)";
      };

      repositoryOwners = lib.mkOption {
        type = lib.types.listOf lib.types.str;
        default = [ "greg" ];
        description = ''
          Only tokens for builds of repositories owned by these forge users
          or orgs are accepted
        '';
      };
    };
  };

  config = lib.mkMerge [
    (lib.mkIf isNode {
      age.secrets = {
        nix-farm-worker-key = {
          file = ../../secrets/nix-farm/worker-${host}.key.age;
          owner = "nix-grpc-daemon";
          group = "nix-grpc-daemon";
          mode = "0400";
        };
        # niks3 API token, already decrypted by the baseline for the
        # post-build upload hook; the daemon pushes with it too and holds
        # the scheduler lock in niks3.
        niks3-api-token.owner = "nix-grpc-daemon";
      };

      networking.firewall.allowedTCPPorts = [ cfg.nodePort ];

      services.nix-grpc-daemon = {
        enable = true;
        listen = "0.0.0.0:${toString cfg.nodePort}";
        advertise = "${metadata.hosts.${host}.nebulaIp}:${toString cfg.nodePort}";
        roles = [ "builder" ] ++ lib.optional cfg.scheduler.enable "scheduler";
        scheduler = if cfg.scheduler.enable then null else schedulerAddr;
        idleTimeout = null;
        minFree = "50G";
        workerName = host;
        tls = {
          certFile = "${certDir}/worker-${host}.crt";
          keyFile = config.age.secrets.nix-farm-worker-key.path;
          clientCaFile = caFile;
        };
        trustedProxies = [ "lb-*" ];
        accessRules = [
          {
            cn = "ci-*";
            role = "trusted";
          }
          {
            cn = "worker-*";
            role = "trusted";
          }
          {
            # the balancer, which also reads the builder list
            cn = "lb-*";
            role = "trusted";
          }
        ];
        # nixbot's build tokens. They get `admin` (= trusted), the same as
        # the ci-* certificates: `nix build --store` uploads the evaluated
        # .drv files unsigned, and `write` only accepts signed imports.
        oidc = lib.mkIf cfg.nixbot.enable {
          # nixbot only serves plain http on the nebula name. The discovery
          # and JWKS fetches stay inside the encrypted nebula overlay.
          allow_insecure = true;
          providers.nixbot = {
            inherit (cfg.nixbot) issuer audience;
            rules = [
              {
                bound_claims = {
                  forge = [ "gitea" ];
                  repository_owner = cfg.nixbot.repositoryOwners;
                };
                scopes = [ "admin" ];
              }
            ];
          };
        };
        niks3 = {
          package = top.niks3.packages.${pkgs.stdenv.hostPlatform.system}.niks3;
          url = config.services.niks3-auto-upload.serverUrl;
          tokenFile = config.age.secrets.niks3-api-token.path;
          cacheUrl = "http://niks3.nas1.thehellings.lan:30189/";
          publicKeys = [ "niks3:8iztr/NACwYEK5O7JJtGFGuv+ho/cmwql8NeoCiXNto=" ];
        };
      };
    })

    (lib.mkIf cfg.scheduler.enable {
      age.secrets.nix-farm-lb-key = {
        file = ../../secrets/nix-farm/lb-${host}.key.age;
        mode = "0400";
      };

      networking.firewall.allowedTCPPorts = [ cfg.balancerPort ];

      services.nix-grpc-farm-lb = {
        enable = true;
        listen = "0.0.0.0:${toString cfg.balancerPort}";
        inherit systems;
        scheduler = schedulerAddr;
        tls = {
          # No public ACME certificate on the nebula name: the listener
          # uses the farm CA, and clients pass it as ca-cert.
          certFile = "${certDir}/lb-${host}.crt";
          keyFile = "/run/credentials/envoy.service/lb.key";
          clientCaFile = caFile;
          upstream = {
            certFile = "${certDir}/lb-${host}.crt";
            keyFile = "/run/credentials/envoy.service/lb.key";
            inherit caFile;
          };
        };
      };

      # envoy runs as a DynamicUser, so hand it the agenix key via systemd
      # credentials instead of file ownership.
      systemd.services.envoy.serviceConfig.LoadCredential = [
        "lb.key:${config.age.secrets.nix-farm-lb-key.path}"
      ];
    })

    (lib.mkIf cfg.client.enable {
      age.secrets.nix-farm-client-key = {
        file = ../../secrets/nix-farm/ci-${host}.key.age;
        mode = "0400";
      };

      programs.nix-grpc-store.enable = true;

      environment.etc = {
        "nix/ca".source = caFile;
        "nix/cert".source = "${certDir}/ci-${host}.crt";
        "nix/key".source = config.age.secrets.nix-farm-client-key.path;
      };

      nix = {
        distributedBuilds = true;
        buildMachines = map (system: {
          hostName =
            "grpc://${balancerHost}:${toString cfg.balancerPort}"
            + "?system=${system}"
            + "&ca-cert=/etc/nix/ca"
            + "&client-cert=/etc/nix/cert"
            + "&client-key=/etc/nix/key";
          protocol = null;
          inherit system;
          supportedFeatures = [
            "benchmark"
            "big-parallel"
            "kvm"
            "nixos-test"
          ];
          inherit (cfg) maxJobs;
        }) systems;
      };
    })
  ];
}
