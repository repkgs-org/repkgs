# nix-build tests/postgresql.nix
{
  system ? builtins.currentSystem,
}:
let
  set = import ../nix/set.nix { inherit system; };
  check = import ./check.nix {
    inherit (set) bootstrap;
    inherit system;
  };
in
check "postgresql" ./postgresql/test.luau {
  pkg = set.pkgs.postgresql;
  # unshare from the seed cannot map to another uid
  util = set.pkgs.util-linux;
}
