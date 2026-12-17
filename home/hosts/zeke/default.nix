{ pkgs, ... }:

{
  greg = {
    development = false;
    gui = false;
    gnome = false;
    vscodium = false;
    zed = false;
  };

  home = {
    file.".config/libvirt/qemu.conf".text = ''
      nvram = [
        "/run/libvirt/nix-ovmf/OVMF_CODE.fd:/run/libvirt/nix-ovmf/OVMF_VARS.fd",
        "/run/libvirt/nix-ovmf/AAVMF_CODE.fd:/run/libvirt/nix-ovmf/AAVMF_VARS.fd",
        "${pkgs.OVMFFull.fd}/FV/OVMF_CODE.ms.fd:${pkgs.OVMFFull.fd}/FV/OVMF_VARS.ms.fd"
      ]
    '';
  };

  programs.xonsh.sessionVariables.EFI_DIR = "${pkgs.OVMF.fd}/FV/";
}
