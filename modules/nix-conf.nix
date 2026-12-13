{
  config,
  lib,
  metadata,
  pkgs,
  ...
}:

let
  builderHosts = lib.filterAttrs (_n: v: (builtins.hasAttr "builder" v) && v.builder) metadata.hosts;
  cfg = config.greg.nix;
  hostname = x: if cfg.cache then "${x}.nebula.thehellings.com" else "${x}.thehellings.lan";
  # Checks if this hostName appears in the list of builder hosts
  isBuilder =
    let
      h = if (lib.hasAttr "networking" config) then config.networking.hostName else "";
    in
    (builtins.elem h (lib.mapAttrsToList (k: _: k) builderHosts));
in
{
  options.greg.nix = {
    cache = lib.mkOption {
      type = lib.types.bool;
      default = true;
    };

    sshBuilders = lib.mkOption {
      type = lib.types.bool;
      default = true;
      description = ''
        Send builds to the builder hosts over ssh-ng. NixOS hosts turn this
        off when they use the nix-grpc-store build farm instead
        (greg.nix-farm.client).
      '';
    };
  };

  config = {
    programs.ssh.extraConfig = lib.mkIf cfg.sshBuilders (
      builtins.concatStringsSep "\n" (
        lib.map (x: ''
          Host ${x}-builder
            Hostname ${hostname x}
            User remote-builder-user
        '') (lib.attrNames builderHosts)
      )
    );

    nix = {
      buildMachines = lib.mkIf (!isBuilder && cfg.sshBuilders) (
        lib.mapAttrsToList (k: v: {
          inherit (v) systems;
          hostName = "${k}-builder";
          protocol = "ssh-ng";
        }) builderHosts
      );
      distributedBuilds = true;
      gc = {
        automatic = true;
        # Scheduling of them is different in nixos vs nix-darwin, so check for
        # the extra details there
        options = "--delete-older-than 30d";
      };

      package = pkgs.nixVersions.stable;

      settings = {
        builders-use-substitutes = true;
        cores = 0; # Use all cores for builds
        download-buffer-size = 500 * 1024 * 1024;
        experimental-features = [
          "nix-command"
          "flakes"
        ];
        keep-outputs = true;
        keep-derivations = true;
        min-free = (toString (1024 * 1024 * 1024));
        max-free = (toString (5 * 1024 * 1024 * 1024));
        trusted-users = [
          "greg"
          "gregory.hellings"
        ]; # For home and for work machines
        substituters =
          (
            # Yes, these are temporarily the same while testing that it
            # works OK with both of them
            if cfg.cache then
              [
                "http://niks3.nas1.thehellings.lan:30189/"
              ]
            else
              [
                "http://niks3.nas1.thehellings.lan:30189/"
              ]
          )
          ++ [
            "https://ai.cachix.org"
            "https://nixpkgs-python.cachix.org"
            "https://greg-hellings.cachix.org"
            "https://nix-community.cachix.org"
            "https://cache.nixos.org"
            "https://nixhelm.cachix.org"
          ];
        trusted-public-keys = [
          "niks3:8iztr/NACwYEK5O7JJtGFGuv+ho/cmwql8NeoCiXNto="
          "default:DTGxNijw2D8FrZJPT1pFTWcLqbt60tovL+9Z+VW0HRY="
          "ai.cachix.org-1:N9dzRK+alWwoKXQlnn0H6aUx0lU/mspIoz8hMvGvbbc="
          "nixpkgs-python.cachix.org-1:hxjI7pFxTyuTHn2NkvWCrAUcNZLNS3ZAvfYNuYifcEU="
          "greg-hellings.cachix.org-1:y01Jl/L5evlhxdnUW6n56AiI1k8g1wxWhTxJCe7XSco="
          "nix-community.cachix.org-1:mB9FSh9qf2dCimDSUo8Zy7bkq5CX+/rkCWyvRCYg3Fs="
          "cache.nixos.org-1:6NCHdD59X431o0gWypbMrAURkbJ16ZPMQFGspcDShjY="
          "nixhelm.cachix.org-1:esqauAsR4opRF0UsGrA6H3gD21OrzMnBBYvJXeddjtY="
        ];
      };
    };
  };
}
