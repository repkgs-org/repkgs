# nix-build tests/uptrack.nix
{
  system ? builtins.currentSystem,
}:
let
  inherit (import ../nix/set.nix { inherit system; }) bootstrap;
  # uptrack requires modules of builder/ and tools/ by relative path
  tree = builtins.path {
    path = ../.;
    name = "uptrack-tree";
    filter =
      p: type:
      let
        rel = builtins.substring (builtins.stringLength (toString ../. + "/")) (-1) p;
        within = dir: rel == dir || builtins.substring 0 (builtins.stringLength dir + 1) rel == dir + "/";
      in
      builtins.elem rel [
        "pkgs"
        "tests"
        "tools"
        "tools/cli.luau"
      ]
      # every sources.toml and its hook, but nothing else of a package
      || builtins.match "pkgs/[^/]+(/[^/]+(/(sources\\.toml|update\\.luau))?)?" rel != null
      || within "pkgs/up/uptrack"
      || within "tests/uptrack"
      || (within "builder" && (type == "directory" || builtins.match ".*\\.(luau|json)" rel != null));
  };
in
derivation {
  name = "check-uptrack";
  inherit system;
  __contentAddressed = true;
  outputHashMode = "recursive";
  outputHashAlgo = "sha256";
  PATH = "${bootstrap.seed}/bin";
  builder = "${bootstrap.luau}/bin/luau-host";
  args = [ "${tree}/tests/uptrack/test.luau" ];
}
