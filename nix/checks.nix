# What CI builds on one build machine. flake.nix exposes it as `checks`. Without flakes: `nix-build
# nix/checks.nix -A pkg-jq`
#
#   pkg-<name>         every supported package
#   <platform>-<name>  the same, cross compiled
#   tests-<name>       test suites with tests.separate
#   builder-<name>     tests/builder
#   <name>             tests/<name>.nix, and `phases`, `treefmt` and `seed`
#
# Not built: the msvc platforms, because their SDK is unfree and must stay out of the public cache, and
# aarch64-macos and aarch64-windows-gnu
{
  system ? builtins.currentSystem,
  nixpkgs ? import ./nixpkgs.nix,
  platforms ? [
    "x86_64-linux"
    "aarch64-linux"
    "riscv64-linux"
    "loongarch64-linux"
    "powerpc64le-linux"
    "x86_64-windows-gnu"
  ],
}:
let
  pkgs = import nixpkgs { inherit system; };
  inherit (pkgs) lib;

  setFor =
    platform:
    import ../default.nix {
      inherit system platform;
    };
  supported = set: lib.filterAttrs (_: p: p.supported) set;
  prefixed = prefix: lib.mapAttrs' (n: v: lib.nameValuePair "${prefix}${n}" v);
  forPlatform = p: prefixed (if p == system then "pkg-" else "${p}-") (supported (setFor p));
  separateTests = lib.concatMapAttrs (n: p: if p ? tests then { ${n} = p.tests; } else { }) (
    supported (setFor system)
  );
  lints = lib.fileset.toSource {
    root = ../.;
    fileset = lib.fileset.unions [
      ../lints/phases.luau
      ../tools/cli.luau
      (lib.fileset.fileFilter (f: f.hasExt "luau") ../builder)
    ];
  };
  # tests/<name>.nix, except the helper check.nix
  singleTests = lib.concatMapAttrs (
    file: _:
    let
      name = lib.removeSuffix ".nix" file;
    in
    lib.optionalAttrs (name != file && name != "check") {
      ${name} = import (../tests + "/${file}") { inherit system; };
    }
  ) (builtins.readDir ../tests);
in
lib.mergeAttrsList (map forPlatform platforms)
// prefixed "tests-" separateTests
// prefixed "builder-" (import ../tests/builder { inherit system; })
// singleTests
// {
  phases = pkgs.runCommand "phases-check" {
    nativeBuildInputs = [ (import ./luau.nix { inherit pkgs; }) ];
    # A build cannot evaluate. Without the context it does not depend on the packages
    specs = builtins.unsafeDiscardStringContext (
      builtins.toJSON (import ../lints/phases.nix { inherit system; })
    );
    passAsFile = [ "specs" ];
  } "cd ${lints} && luau-host lints/phases.luau --specs $specsPath && touch $out";
  treefmt =
    pkgs.runCommand "treefmt-check"
      {
        nativeBuildInputs = [
          (import ../treefmt.nix {
            inherit pkgs;
            evaluates = false;
          })
        ];
      }
      "cp -r ${
        builtins.path {
          path = ../.;
          name = "source";
          filter = p: t: baseNameOf p != ".jj" && lib.cleanSourceFilter p t;
        }
      } src && chmod -R u+w src && cd src && treefmt --ci --tree-root . && touch $out";
  inherit
    (import ../pkgs/se/seed/build.nix {
      inherit nixpkgs system;
      buildSystem = system;
    })
    seed
    ;
}
