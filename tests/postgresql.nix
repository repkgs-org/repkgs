# initdb and the server find their own files through the launchers in bin/
#   nix-build tests/postgresql.nix
{
  system ? builtins.currentSystem,
}:
let
  set = import ../nix/set.nix { inherit system; };
  seed = set.bootstrap.seed;
in
derivation {
  name = "check-postgresql";
  inherit system;
  pkg = set.pkgs.postgresql;
  # the unshare of the seed cannot map to another uid
  util = set.pkgs.util-linux;
  __contentAddressed = true;
  outputHashMode = "recursive";
  outputHashAlgo = "sha256";
  PATH = "${seed}/bin";
  builder = "${seed}/bin/nu";
  args = [
    "--no-config-file"
    "--include-path=${./builder/lib}"
    "${./postgresql/test.nu}"
  ];
}
