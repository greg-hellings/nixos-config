{
  pkgs,
  lib,
  modulesPath,
  ...
}:
{

  imports = [
    "${modulesPath}/installer/cd-dvd/installation-cd-graphical-calamares-gnome.nix"
    "${modulesPath}/installer/cd-dvd/channel.nix"
  ];

  # No farm client certificate for the installer image; keep the ssh builders.
  greg.nix-farm.client.enable = false;

  networking.networkmanager.enable = lib.mkForce false;
  users.users.greg.initialPassword = lib.mkForce "";
  #services.getty.autologinUser = lib.mkForce "greg";
  environment.systemPackages = with pkgs; [ tree ];
}
