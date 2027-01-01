# The development shell, from plain nixpkgs: treefmt and the programs that uptrack and repkgs call
{
  pkgs ? import (import ./nix/nixpkgs.nix) { },
}:
pkgs.mkShell {
  packages = [
    (import ./treefmt.nix { inherit pkgs; })
    (import ./nix/luau.nix { inherit pkgs; }) # luau-host runs the tools and lints
    pkgs.bashInteractive # for `repkgs dev`
    pkgs.curl # for uptrack
    pkgs.libarchive # bsdtar for uptrack, which must unpack like nix/sources.nix
    pkgs.taplo # uptrack formats sources.toml with it, like treefmt
  ];
}
