{
  packages,
  pkgs,
  ...
}:
{
  default = pkgs.mkShell {
    buildInputs = with pkgs; [
      bashInteractive
      colmena
      stdenv.cc
      curl
      git
      gnutar
      gzip
      packages.inject
      packages.inject-darwin
      nano
    ];
  };
}
