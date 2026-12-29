# The decide step of uptrack, which needs no network
#   nix-build tests/uptrack.nix
{
  system ? builtins.currentSystem,
}:
let
  set = import ../nix/set.nix { inherit system; };
  inherit (set.bootstrap) seed;
  # uptrack uses builder/sys-libs.star by its place in the tree
  tree = builtins.path {
    path = ../.;
    name = "uptrack-tree";
    filter =
      p: _:
      let
        rel = builtins.substring (builtins.stringLength (toString ../. + "/")) (-1) p;
        within = dir: rel == dir || builtins.substring 0 (builtins.stringLength dir + 1) rel == dir + "/";
      in
      builtins.any within [
        "builder/sys-libs.json"
        "builder/sys-libs.star"
        "pkgs/up/uptrack"
      ]
      || builtins.elem rel [
        "builder"
        "pkgs"
        "pkgs/up"
      ];
  };
in
derivation {
  name = "check-uptrack";
  inherit system;
  __contentAddressed = true;
  outputHashMode = "recursive";
  outputHashAlgo = "sha256";
  PATH = "${seed}/bin";
  builder = "${set.rig}/bin/rig";
  args = [
    "--path"
    "${tree}/pkgs/up/uptrack/src"
    "--path"
    "${./builder/lib}"
    "tool"
    "${./uptrack/test.star}"
  ];
}
