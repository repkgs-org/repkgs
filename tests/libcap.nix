# nix-build tests/libcap.nix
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
check "libcap" ./libcap/test.luau { pkg = set.pkgs.libcap; }
