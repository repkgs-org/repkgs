# The package set for one platform
#   nix-build -A zlib                                  for the build machine
#   nix-build -A zlib --argstr platform riscv64-linux  cross compiled
#
# Every pkgs/<first two letters>/<name>/package.nix becomes the attribute <name>:
#   { package, pkgs, ... }: package { name = "<name>"; ... dependencies = [ pkgs.zlib ]; }
# The arguments it can take are in `scope` and `callWith` in nix/set.nix
{
  system ? builtins.currentSystem,
  platform ? system,
  seed ? null,
  # One tree or a list of trees: { zlib.autotools.flags.append = [ … ]; } (nix/overrides.nix)
  overrides ? { },
  # Packages outside of the tree, as name -> directory with package.nix and maybe sources.toml. They replace
  # packages of the same name
  packages ? { },
  # Values for every package that declares a feature of that name (nix/features.nix)
  features ? { },
}:
(import ./nix/set.nix {
  inherit
    system
    platform
    seed
    overrides
    packages
    features
    ;
}).pkgs
