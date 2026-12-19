{
  config,
  lib,
  modulesPath,
  pkgs,
  top,
  ...
}:

# Hermes Agent as an unprivileged Proxmox LXC on Nebula. It replaces the
# Debian community-script LXC (CT 104, "hermesagent").
#
# The gateway runs from the upstream flake's NixOS module
# (services.hermes-agent, see
# https://hermesagent.com/docs/getting-started/nix-setup) in native mode, as
# the `hermes-agent` systemd unit. A second instance of the same package runs
# the `ivr` profile.
#
# State: HERMES_HOME = /var/lib/hermes/.hermes. Migrate the old box's
# /home/hermes/.hermes there:
#   - the default profile's config.yaml, .env, auth.json, state.db
#   - profiles/emily and profiles/ivr, both copied as-is
#   - skills, memories, cron and sessions
# Managed mode blocks `hermes setup`, `config set` and `gateway install`.
#
# .env: secrets come from the migrated $HERMES_HOME/.env (and the per-profile
# .env files). On every activation the module REWRITES .env from
# `environment` + `environmentFiles` whenever either of those is non-empty.
# So leave both unset here until the keys live in agenix
# (secrets/hermes.age), or a deploy wipes the API keys.
#
# Proxmox side (already set on the container):
#   --features nesting=1,keyctl=1 --dev0 /dev/net/tun
let
  cfg = config.services.hermes-agent;
  hermesHome = "${cfg.stateDir}/.hermes";

  # Tools the old Debian box had and that skills/cron scripts call directly.
  agentTools = with pkgs; [
    age
    curl
    ffmpeg
    gh
    gnugrep
    jq
    nodejs_22 # npx-launched MCP servers (ssh-mcp-server)
    openssh
    python3
    ripgrep
    rsync
    sqlite
    uv # uvx-launched MCP servers (proxmox-mcp-plus)
    xz
    zstd
  ];
in
{
  imports = [
    "${modulesPath}/virtualisation/proxmox-lxc.nix"
    top.hermes.nixosModules.default
  ];

  greg = {
    nebula.enable = true;
    # Nothing built here is worth pushing to niks3.
    nix.cache = false;
    # TODO: issue nix-farm/ci-hermes.{crt,key.age} (secrets/nix-farm/README.md)
    # and drop this to use the build farm like the other clients.
    nix-farm.client.enable = false;
    proxies = lib.genAttrs [
      "hermes.thehellings.lan"
      "hermes.nebula.thehellings.com"
    ] (_: {
      target = "http://127.0.0.1:9119";
      genAliases = false;
    });
  };

  nix.settings.sandbox = false;

  # Gitea system webhooks -> the emily profile's webhook platform
  # (http://hermes.thehellings.lan:8644/webhooks/<route>).
  networking.firewall.allowedTCPPorts = [ 8644 ];

  # hermes-agent-ivr chdirs into its profile. Make sure it exists, or the unit
  # fails with status=200/CHDIR (and switch-to-configuration reports a failed
  # restart) on a host where the ivr profile hasn't been created yet.
  systemd.tmpfiles.rules = [
    "d ${hermesHome}/profiles     2770 ${cfg.user} ${cfg.group} - -"
    "d ${hermesHome}/profiles/ivr 2770 ${cfg.user} ${cfg.group} - -"
  ];

  # uvx/npx-launched MCP servers and agent-installed tools download prebuilt
  # binaries. nix-ld lets those run without patching.
  programs.nix-ld.enable = true;

  proxmoxLXC = {
    # Keep networking.hostName = "hermes". greg.nebula looks itself up in
    # network.json by hostname.
    manageHostName = true;
    # Proxmox writes the static IP/gateway into /etc/systemd/network.
    manageNetwork = false;
    privileged = false;
  };

  services = {
    hermes-agent = {
      enable = true;
      # Puts the CLI on PATH and exports HERMES_HOME system-wide, so
      # `sudo -u hermes hermes ...` shares state with the gateway.
      addToSystemPackages = true;
      # The default package already carries the matrix + anthropic groups.
      # voice adds local faster-whisper STT.
      extraDependencyGroups = [ "voice" ];
      extraPackages = agentTools;
      # Settings are layered over the migrated config.yaml. Nix keys win, and
      # keys the agent adds itself are kept. Keep this small: model,
      # platforms and mcp_servers stay in the migrated file for now.
      settings = {
        terminal.backend = "local";
        toolsets = [ "all" ];
      };
    };

    openssh = {
      enable = true;
      openFirewall = true;
    };
  };

  systemd.services = {
    # The gateway shells out to the terminal tool, the SSH MCP server and
    # git. The module's ProtectSystem=strict leaves the rest of the FS
    # read-only, which is what we want.
    hermes-agent.serviceConfig = {
      # 75 = "restart me" (/restart), 78 = config error.
      RestartForceExitStatus = 75;
      RestartPreventExitStatus = 78;
      KillMode = "mixed";
      TimeoutStopSec = 60;
    };

    # Second gateway for the work profile (ivr). Same package and state dir,
    # selected with --profile, just like `hermes-gateway-ivr` on the old box.
    hermes-agent-ivr = {
      description = "Hermes Agent Gateway (ivr profile)";
      wantedBy = [ "multi-user.target" ];
      after = [
        "network-online.target"
        "hermes-agent.service"
      ];
      wants = [ "network-online.target" ];
      inherit (config.systemd.services.hermes-agent) path;
      environment = {
        HOME = cfg.stateDir;
        HERMES_HOME = "${hermesHome}/profiles/ivr";
        HERMES_MANAGED = "true";
      };
      serviceConfig = {
        User = cfg.user;
        Group = cfg.group;
        WorkingDirectory = "${hermesHome}/profiles/ivr";
        ExecStart = "${lib.getExe' config.services.hermes-agent.package "hermes"} --profile ivr gateway";
        Restart = "always";
        RestartSec = 5;
        RestartForceExitStatus = 75;
        RestartPreventExitStatus = 78;
        KillMode = "mixed";
        TimeoutStopSec = 60;
        UMask = "0007";
        NoNewPrivileges = true;
        ProtectSystem = "strict";
        ReadWritePaths = [ cfg.stateDir ];
        PrivateTmp = true;
      };
    };

    hermes-dashboard = {
      description = "Hermes Agent Web Dashboard";
      wantedBy = [ "multi-user.target" ];
      after = [ "network-online.target" ];
      wants = [ "network-online.target" ];
      inherit (config.systemd.services.hermes-agent) path;
      environment = {
        HOME = cfg.stateDir;
        HERMES_HOME = hermesHome;
        HERMES_MANAGED = "true";
      };
      serviceConfig = {
        User = cfg.user;
        Group = cfg.group;
        UMask = "0077";
        WorkingDirectory = cfg.stateDir;
        ExecStart = "${lib.getExe' config.services.hermes-agent.package "hermes"} dashboard --host 127.0.0.1 --port 9119 --no-open";
        Restart = "on-failure";
        RestartSec = 5;
        ProtectSystem = "strict";
        ReadWritePaths = [ cfg.stateDir ];
      };
    };
  };

  # The module creates `hermes` as a system user with no login. Let Greg
  # (and the agent's own key, for the migration rsync) log in as it.
  users.users.hermes.openssh.authorizedKeys.keys = lib.filter (k: k != "") (
    lib.strings.splitString "\n" (
      builtins.readFile ../../../home/ssh/authorized_keys
      + "\n"
      + builtins.readFile ../../../home/ssh/emily_authorized_keys
    )
  );
}
