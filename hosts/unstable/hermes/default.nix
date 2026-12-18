{
  lib,
  modulesPath,
  pkgs,
  ...
}:

# Hermes Agent (emily + ivr profiles) as an unprivileged Proxmox LXC on
# Nebula. It replaces the Debian community-script LXC (CT 104,
# "hermesagent").
#
# The agent is NOT packaged through Nix (top.hermes / services.hermes-agent).
# It installs and updates itself under /home/hermes/.hermes/hermes-agent
# (uv venv, node_modules, self-update) and edits its own config.yaml/.env.
# A read-only store copy would break that. So this host only provides the
# runtime the Debian box had:
#   - a `hermes` user (uid 1000, lingering) with the same home layout, so
#     `rsync -aHAX --numeric-ids` of /home/hermes from the old box works as is
#   - nix-ld, so the uv-managed CPython, the wheels and the prebuilt node
#     binaries in the venv run unpatched
#   - the gateway/dashboard system units and the ivr gateway user unit,
#     copied from the Debian box
#
# Proxmox side (needs root on the PVE node, not possible via the API token):
#   pct set <vmid> --dev0 /dev/net/tun --features nesting=1,keyctl=1
# Nebula needs the tun device. nesting/keyctl are for systemd and podman.
let
  home = "/home/hermes";
  agentDir = "${home}/.hermes/hermes-agent";
  # The Debian unit's PATH, with the NixOS profile dirs in place of /usr/bin.
  agentPath = lib.concatStringsSep ":" [
    "${agentDir}/venv/bin"
    "${agentDir}/node_modules/.bin"
    "${home}/.local/bin"
    "/run/wrappers/bin"
    "/etc/profiles/per-user/hermes/bin"
    "/run/current-system/sw/bin"
  ];
  gatewayService = {
    after = [ "network-online.target" ];
    wants = [ "network-online.target" ];
    startLimitIntervalSec = 0;
    environment = {
      PATH = lib.mkForce agentPath;
      VIRTUAL_ENV = "${agentDir}/venv";
    };
    serviceConfig = {
      Type = "simple";
      Restart = "always";
      RestartSec = 5;
      # 75 = "restart me" (/restart, self-update), 78 = config error.
      RestartForceExitStatus = 75;
      RestartPreventExitStatus = 78;
      KillMode = "mixed";
      KillSignal = "SIGTERM";
      ExecReload = "${pkgs.coreutils}/bin/kill -USR1 $MAINPID";
      ExecStopPost = "-${agentDir}/venv/bin/python -m gateway.cgroup_cleanup";
      TimeoutStopSec = 60;
    };
  };
in
{
  imports = [ "${modulesPath}/virtualisation/proxmox-lxc.nix" ];

  environment.systemPackages = with pkgs; [
    age
    curl
    ffmpeg
    gcc
    gh
    gnumake
    jq
    nodejs_22
    openssl
    python3
    ripgrep
    rsync
    sqlite
    tmux
    uv
    xz
    zstd
  ];

  greg = {
    nebula.enable = true;
    # Nothing built here is worth pushing to niks3.
    nix.cache = false;
    # TODO: issue nix-farm/ci-hermes.{crt,key.age} (secrets/nix-farm/README.md)
    # and drop this to use the build farm like the other clients.
    nix-farm.client.enable = false;
  };

  nix.settings.sandbox = false;

  # Run the uv/pip/npm prebuilt binaries in ~hermes without patching.
  # nix-ld-rs falls back to /run/current-system/sw/share/nix-ld when NIX_LD
  # is not set, so the systemd units need no extra environment.
  programs.nix-ld = {
    enable = true;
    libraries = with pkgs; [
      bzip2
      expat
      gdbm
      libffi
      libuuid
      ncurses
      openssl
      readline
      sqlite
      stdenv.cc.cc.lib # libstdc++, libgomp (ctranslate2/faster-whisper)
      xz
      zlib
      zstd
    ];
  };

  proxmoxLXC = {
    # Keep networking.hostName = "hermes". greg.nebula looks itself up in
    # network.json by hostname.
    manageHostName = true;
    # Proxmox writes the static IP/gateway into /etc/systemd/network.
    manageNetwork = false;
    privileged = false;
  };

  services.openssh = {
    enable = true;
    openFirewall = true;
  };

  # Scripts and skills written on Debian hardcode #!/bin/bash.
  systemd.tmpfiles.rules = [
    "L+ /bin/bash - - - - ${pkgs.bashInteractive}/bin/bash"
    "L+ /usr/bin/bash - - - - ${pkgs.bashInteractive}/bin/bash"
  ];

  systemd.services = {
    hermes-gateway = lib.recursiveUpdate gatewayService {
      description = "Hermes Agent Gateway - Messaging Platform Integration";
      wantedBy = [ "multi-user.target" ];
      environment = {
        HOME = home;
        USER = "hermes";
        LOGNAME = "hermes";
        HERMES_HOME = "${home}/.hermes";
      };
      serviceConfig = {
        User = "hermes";
        Group = "hermes";
        WorkingDirectory = "${home}/.hermes";
        ExecStart = "${agentDir}/venv/bin/python -m hermes_cli.main gateway run";
      };
    };

    hermes-dashboard = {
      description = "Hermes Agent Web Dashboard";
      after = [ "network-online.target" ];
      wants = [ "network-online.target" ];
      wantedBy = [ "multi-user.target" ];
      environment = {
        HOME = home;
        PATH = lib.mkForce agentPath;
        NODE_OPTIONS = "--max-old-space-size=12288";
      };
      serviceConfig = {
        Type = "simple";
        User = "hermes";
        Group = "hermes";
        UMask = "0077";
        WorkingDirectory = home;
        ExecStart = "${home}/.local/bin/hermes dashboard --host 127.0.0.1 --port 9119 --no-open";
        Restart = "on-failure";
        RestartSec = 5;
        ProtectProc = "invisible";
        ProcSubset = "pid";
      };
    };
  };

  # The ivr profile runs in hermes's user manager on the Debian box. Keep it
  # there: its tooling restarts it with `systemctl --user`. ConditionUser
  # stops greg's user manager from starting it too.
  systemd.user.services = {
    hermes-gateway-ivr = lib.recursiveUpdate gatewayService {
      description = "Hermes Agent Gateway (ivr profile)";
      wantedBy = [ "default.target" ];
      unitConfig.ConditionUser = "hermes";
      environment.HERMES_HOME = "${home}/.hermes/profiles/ivr";
      serviceConfig = {
        WorkingDirectory = "${home}/.hermes/profiles/ivr";
        ExecStart = "${agentDir}/venv/bin/python -m hermes_cli.main --profile ivr gateway run";
      };
    };

    # SOCKS proxy into Nebula through linode. This host is on Nebula itself,
    # but the ssh MCP server's host list still uses the proxy.
    nebula-socks-proxy = {
      description = "Local SOCKS5 proxy into homelab Nebula overlay via linode jump host";
      after = [ "network-online.target" ];
      wants = [ "network-online.target" ];
      wantedBy = [ "default.target" ];
      unitConfig.ConditionUser = "hermes";
      serviceConfig = {
        ExecStart = lib.concatStringsSep " " [
          "${pkgs.openssh}/bin/ssh -N -D 127.0.0.1:1080"
          "-o ExitOnForwardFailure=yes -o ServerAliveInterval=30 -o ServerAliveCountMax=3"
          "-o StrictHostKeyChecking=accept-new"
          "-i ${home}/.ssh/id_ed25519_homelab_monitoring emily@thehellings.com"
        ];
        Restart = "always";
        RestartSec = 5;
      };
    };
  };

  users = {
    groups.hermes.gid = 1000;
    users.hermes = {
      isNormalUser = true;
      uid = 1000;
      group = "hermes";
      inherit home;
      createHome = true;
      linger = true;
      shell = pkgs.bashInteractive;
      # Rootless podman (the Debian box had ~/.local/share/containers).
      autoSubUidGidRange = true;
      # Greg's keys, plus the agent's own key (emily_authorized_keys) so the
      # old box can rsync /home/hermes over and the agent can reach itself.
      openssh.authorizedKeys.keys = lib.filter (k: k != "") (
        lib.strings.splitString "\n" (
          builtins.readFile ../../../home/ssh/authorized_keys
          + "\n"
          + builtins.readFile ../../../home/ssh/emily_authorized_keys
        )
      );
    };
  };

  virtualisation.podman.enable = true;
}
