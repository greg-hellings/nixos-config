{
  config,
  metadata,
  pkgs,
  top,
  ...
}:

let
  ip = metadata.hosts.${config.networking.hostName}.ip;
  farm = config.greg.nix-farm;
  mk = file: {
    inherit file;
    owner = "nixbot";
    group = "nixbot";
  };
in
{
  imports = [
    ./build-limits.nix
    ./hardware-configuration.nix
    ./llama-cpp.nix
    top.buildbot.nixosModules.nixbot
  ];

  age.secrets = {
    gitea-buildbotWorkersFile = mk ../../../secrets/gitea/buildbotWorkersFile.age;
    gitea-oauthToken = mk ../../../secrets/gitea/oauthToken.age;
    gitea-oauthSecret = mk ../../../secrets/gitea/oauthSecret.age;
    gitea-webhookSecret = mk ../../../secrets/gitea/webhookSecret.age;
  };

  # nixbot runs `nix build --store grpc://...`, which needs the grpc://
  # store plugin. Jeremiah is a farm node, not a client, so the farm
  # module doesn't enable it here.
  programs.nix-grpc-store.enable = true;

  # Bootloader.
  boot = {
    initrd.kernelModules = [
      "amdgpu"
    ];
    kernelParams = [
    ];
    loader = {
      systemd-boot.enable = true;
      efi.canTouchEfiVariables = true;
    };
  };

  environment.systemPackages = with pkgs; [
    amdgpu_top
    clinfo
    curl
    gawk
    git
    mesa-demos
    unzip
    wget
  ];

  fileSystems = {
    "/nix" = {
      fsType = "btrfs";
      options = [ "subvol=nix" ];
      device = "/dev/nvme0n1p1";
    };
    "/var" = {
      fsType = "btrfs";
      options = [ "subvol=var" ];
      device = "/dev/nvme0n1p1";
    };
    "/btrfs" = {
      fsType = "btrfs";
      device = "/dev/nvme0n1p1";
    };
  };

  greg = {
    metrics.smartctl = true;
    gitea-runner = {
      enable = true;
      extraLabels = [ "bare-metal:host" ];
    };
    home = true;
    kubernetes = {
      enable = true;
      vipInterface = "br0";
      vip = ip;
      priority = 254;
    };
    nebula.enable = true;
    # Build farm scheduler + balancer (grpc://jeremiah.nebula.thehellings.com:50051)
    nix-farm.scheduler.enable = true;
    proxies."buildbot.nebula.thehellings.com".target =
      "http://${config.services.nixbot.domain}:${toString config.services.nixbot.port}/";
    tailscale = {
      enable = true;
      tags = [ "home" ];
    };
    remote-builder.enable = true;
  };

  hardware = {
    # The Navi10 card needs amdgpu/navi10_*.bin from linux-firmware. Without
    # this the firmware dir has no amdgpu blobs (neither in the system nor in
    # the initrd, where amdgpu is loaded), init fails with "Direct firmware
    # load ... failed with error -2" and the card is left on simpledrm.
    enableRedistributableFirmware = true;
    graphics = {
      enable = true;
      enable32Bit = true;
    };
  };

  networking = {
    hostName = "jeremiah"; # Define your hostname.
    useDHCP = false;
    bridges.br0 = {
      interfaces = [ "enp68s0" ];
    };
    defaultGateway = {
      address = metadata.infra.gw;
      interface = "br0";
    };
    firewall.allowedTCPPorts = [
      8010
      3389
      9989 # buildbot communications port
    ];
    interfaces.br0.ipv4 = {
      addresses = [
        {
          address = ip;
          prefixLength = 16;
        }
      ];
    };
    nameservers = [ metadata.infra.dns ];
  };

  services = {
    nixbot = {
      enable = true;
      admins = [ "gitea:greg" ];
      # Build in the farm instead of jeremiah's local store, so isaiah and
      # zeke share CI work. Outputs land in niks3 via the farm, which is
      # why this can't be combined with nixbot's own `uploaders`.
      buildStore = {
        url =
          "grpc://${farm.schedulerHost}.nebula.thehellings.com:${toString farm.balancerPort}"
          + "?system=x86_64-linux"
          + "&ca-cert=${../../../secrets/nix-farm/ca.crt}";
        # No client certificate: nixbot hands each build a short-lived
        # token for this audience (in $NIX_GRPC_TOKEN_FILE), and the farm
        # nodes trust nixbot as an issuer (greg.nix-farm.nixbot).
        oidcAudience = farm.nixbot.audience;
      };
      # Optional to build non-default branches at a time
      branches = {
        default = {
          matchGlob = "ma*";
          registerGCRoots = false;
          updateOutputs = false;
        };
      };
      domain = "buildbot.nebula.thehellings.com";
      evalMaxMemorySize = 8192;
      evalWorkerCount = 4;
      gitea = {
        enable = true;
        instanceUrl = "https://src.thehellings.com";
        oauthId = "7ec9107d-379b-47c8-870f-1191956d0500";
        oauthSecretFile = config.age.secrets.gitea-oauthSecret.path;
        tokenFile = config.age.secrets.gitea-oauthToken.path;
        topic = "nixbot";
      };
      nginx.enable = false;
      port = 8010;
      showTrace = true;
    };
  };
}
