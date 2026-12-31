# openssl uses its own openssl.cnf when the machine has no /etc/ssl/openssl.cnf
#   nix-build tests/openssl.nix
{
  system ? builtins.currentSystem,
}:
let
  set = import ../nix/set.nix { inherit system; };
  seed = set.bootstrap.seed;
in
derivation {
  name = "check-openssl";
  inherit system;
  pkg = set.pkgs.openssl;
  __contentAddressed = true;
  outputHashMode = "recursive";
  outputHashAlgo = "sha256";
  PATH = "${seed}/bin";
  builder = "${set.rig}/bin/rig";
  args = [
    "--path"
    "${./builder/lib}"
    "${./openssl/test.star}"
  ];
}
