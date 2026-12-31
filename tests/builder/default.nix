# Builder behaviour: every directory here is a test. Its test.star runs under rig with builder/
# and lib/ on --path and $fixtures set to the directory. One with a package.nix is first built as
# out-of-tree package test-<name> ($pkg, $debug), so each test needs only its own toolchain.
# `nix-build tests/builder -A <name>`, `repkgs test` for all.
{
  system ? builtins.currentSystem,
  platform ? system,
}:
let
  inherit (builtins)
    readDir
    mapAttrs
    pathExists
    removeAttrs
    attrNames
    filter
    listToAttrs
    ;
  dirs = removeAttrs (readDir ./.) [
    "lib"
    "default.nix"
  ];
  tests = mapAttrs (n: _: ./. + "/${n}") dirs;
  isPackage = n: pathExists (tests.${n} + "/package.nix");
  # as test-<name>: a bare `go` would replace the set's go, which the go build system runs
  set = import ../../nix/set.nix {
    inherit system platform;
    packages = listToAttrs (
      map (n: {
        name = "test-${n}";
        value = tests.${n};
      }) (filter isPackage (attrNames tests))
    );
  };
  seed = set.bootstrap.seed;
in
mapAttrs (
  name: dir:
  derivation (
    {
      name = "check-${name}";
      inherit system;
      __contentAddressed = true;
      outputHashMode = "recursive";
      outputHashAlgo = "sha256";
      inherit seed;
      PATH = "${seed}/bin";
      fixtures = dir;
      builder = "${set.rig}/bin/rig";
      args = [
        "--path"
        "${../../builder}"
        "--path"
        "${./lib}"
        "${dir}/test.star"
      ];
    }
    // (
      if isPackage name then
        rec {
          pkg = set.pkgs."test-${name}";
          inherit (pkg) debug;
          src = "${dir}/src";
        }
      else
        { }
    )
  )
) tests
