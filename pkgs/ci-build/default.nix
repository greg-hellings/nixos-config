{
  writeShellApplication,
  coreutils,
  jq,
  ...
}:

# Builds every darwinConfiguration plus the requested homeConfigurations and
# writes the resulting store paths to a file, one per line, for ci-push.
#
# `nix` itself is deliberately NOT in runtimeInputs: the runner's own nix
# talks to its own daemon, and a second nix from the flake could disagree
# with that daemon's version.
writeShellApplication {
  name = "ci-build";
  runtimeInputs = [
    coreutils
    jq
  ];
  text = builtins.readFile ./ci-build.sh;
}
