{
  writeShellApplication,
  coreutils,
  niks3,
  ...
}:

# Pushes the closures listed in a file (one store path per line, as written
# by ci-build) to the niks3 cache on hosea. Expects the runner to already be
# on the Nebula mesh (ci-nebula up).
writeShellApplication {
  name = "ci-push";
  runtimeInputs = [
    coreutils
    niks3
  ];
  text = builtins.readFile ./ci-push.sh;
}
