# nix-build tests/lint.nix
{
  system ? builtins.currentSystem,
  pkgs ? import (import ../nix/nixpkgs.nix) { inherit system; },
}:
let
  tree = builtins.path {
    path = ../.;
    name = "lint-tree";
    filter =
      p: _:
      let
        rel = builtins.substring (builtins.stringLength (toString ../. + "/")) (-1) p;
      in
      builtins.elem rel [
        "tests"
        "tools"
        "tools/cli.luau"
      ]
      || builtins.match "(lints|builder|tests/lint)(/.*)?" rel != null;
  };
in
pkgs.runCommand "check-lint" { nativeBuildInputs = [ (import ../nix/luau.nix { inherit pkgs; }) ]; }
  ''
    cd ${tree}
    luau-host tests/lint/test.luau
    touch $out
  ''
