# Nix master plus the fixes that the set needs, from branch `repkgs` of github.com/Mic92/nix-1
#   https://github.com/NixOS/nix/pull/16459 required: rebuilds dynamic derivations after a garbage collection
#   https://github.com/NixOS/nix/pull/16465 recommended: content-addressed rebuilds of derivations that see $out
#   (bootstrap/) do not conflict
#   https://github.com/NixOS/nix/pull/16477 recommended: a content-addressed rebuild that differs from a
#   collected output replaces its build trace instead of failing
{
  pkgs ? import (import ../nixpkgs.nix) { },
}:
pkgs.nixVersions.git.overrideSource (
  pkgs.fetchFromGitHub {
    owner = "Mic92";
    repo = "nix-1";
    rev = "e6c24e710343d0485995d1a67c6f4971d698bbca"; # branch repkgs
    hash = "sha256-XVtq1d7UwIj4/J3g1uaQkEq6bdu0p85JHZEFlm9qukg=";
  }
)
