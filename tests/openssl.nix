# nix-build tests/openssl.nix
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
check "openssl" ./openssl/test.luau { pkg = set.pkgs.openssl; }
