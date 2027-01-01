# What lints/phases.luau checks, for each platform that supports the package. `files` are package.nix paths from the
# root of the tree as a JSON list, by default all
{
  system ? builtins.currentSystem,
  files ? null,
}:
let
  shards = dir: builtins.attrNames (builtins.readDir (../. + "/${dir}"));
  packagesIn =
    dir:
    builtins.filter (f: builtins.pathExists (../. + "/${f}")) (
      map (n: "${dir}/${n}/package.nix") (shards dir)
    );
  chosen =
    if files == null then
      builtins.concatMap (s: packagesIn "pkgs/${s}") (
        builtins.filter (s: s != "aliases.toml") (shards "pkgs")
      )
      ++ packagesIn "tests/builder"
    else
      builtins.fromJSON files;

  isTest = file: builtins.match "tests/.*" file != null;
  # The prefix is the one of tests/builder/default.nix. The set always has all tests, because they use each other
  name = file: (if isTest file then "test-" else "") + baseNameOf (dirOf file);
  packages = builtins.listToAttrs (
    map (f: {
      name = name f;
      value = ../. + "/${dirOf f}";
    }) (packagesIn "tests/builder")
  );

  # aarch64-windows-gnu has no list of compiler-rt sources yet, so nothing that names its toolchain evaluates
  platforms = removeAttrs (import ../nix/platforms.nix).byName [ "aarch64-windows-gnu" ];
  onPlatform =
    platform:
    let
      set = (import ../nix/set.nix { inherit system platform packages; }).pkgs;
      spec =
        file:
        let
          p = set.${name file};
          inherit (p.drvAttrs) spec;
        in
        if !p.supported then
          [ ]
        else
          [
            {
              inherit file;
              options = builtins.listToAttrs (
                map (u: {
                  name = u;
                  value = spec.${u};
                }) (spec.uses or [ ])
              );
              cc = spec.cc or { };
              phases = builtins.filter builtins.isAttrs spec.phases;
            }
          ];
    in
    builtins.concatMap spec chosen;
in
builtins.concatMap onPlatform (builtins.attrNames platforms)
