# nix-build tests/repkgs.nix
{
  system ? builtins.currentSystem,
}:
let
  inherit (import ../nix/set.nix { inherit system; }) bootstrap;
  # The tools require modules of builder/ by relative path
  tree = builtins.path {
    path = ../.;
    name = "repkgs-tree";
    filter =
      p: _:
      let
        rel = builtins.substring (builtins.stringLength (toString ../. + "/")) (-1) p;
      in
      rel == "tests" || builtins.match "(tools|builder|tests/repkgs)(/.*)?" rel != null;
  };
in
derivation {
  name = "check-repkgs";
  inherit system;
  __contentAddressed = true;
  outputHashMode = "recursive";
  outputHashAlgo = "sha256";
  PATH = "${bootstrap.luau}/bin:${bootstrap.seed}/bin";
  builder = "${bootstrap.luau}/bin/luau-host";
  args = [ "${tree}/tests/repkgs/test.luau" ];
}
