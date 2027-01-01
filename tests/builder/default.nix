# Tests of the builder, one directory each. builder/check.luau runs its test.luau with the directory as
# `t.fixtures`. A package.nix in it is built first as test-<name> and passed as `t.pkg` and `t.debug`.
# `nix-build tests/builder -A <name>` runs one, `repkgs test` all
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
  dirs = removeAttrs (readDir ./.) [ "default.nix" ];
  tests = mapAttrs (n: _: ./. + "/${n}") dirs;
  isPackage = n: pathExists (tests.${n} + "/package.nix");
  # The prefix is needed because a package called `go` would replace the go that the go build system runs
  set = import ../../nix/set.nix {
    inherit system platform;
    packages = listToAttrs (
      map (n: {
        name = "test-${n}";
        value = tests.${n};
      }) (filter isPackage (attrNames tests))
    );
  };
  check = import ../check.nix {
    inherit (set) bootstrap;
    inherit system;
  };
in
mapAttrs (
  name: dir:
  check name (dir + "/test.luau") (
    {
      fixtures = dir;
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
