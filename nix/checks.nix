# What CI builds for one build machine: every supported package of the set as `pkg-<name>`
# and per other platform as `<platform>-<name>`, separate test suites (tests.separate) as
# `tests-<name>`, tests/builder as `builder-*`, treefmt, `package-phases` (nix/phases.nix) and the
# seed. x86_64-windows-msvc is not in the default list: the SDK under its toolchain is unfree
# and stays out of the public cache. flake.nix maps this over its systems as `checks`;
# `nix-build nix/checks.nix` without flakes, `-A pkg-jq` for one.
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
  # nix/package.nix decides `supported` per platform without forcing the derivation
  supported = set: lib.filterAttrs (_: p: p.supported) set;
  prefixed = prefix: lib.mapAttrs' (n: v: lib.nameValuePair "${prefix}${n}" v);
  forPlatform = p: prefixed (if p == system then "pkg-" else "${p}-") (supported (setFor p));
  separateTests = lib.concatMapAttrs (n: p: if p ? tests then { ${n} = p.tests; } else { }) (
    supported (setFor system)
  );
in
lib.mergeAttrsList (map forPlatform platforms)
// prefixed "tests-" separateTests
// prefixed "builder-" (import ../tests/builder { inherit system; })
// {
  openssl = import ../tests/openssl.nix { inherit system; };
  libcap = import ../tests/libcap.nix { inherit system; };
  uptrack = import ../tests/uptrack.nix { inherit system; };
  postgresql = import ../tests/postgresql.nix { inherit system; };
  package-phases = import ./phases.nix {
    inherit system setFor;
    # also those that CI does not build
    platforms = platforms ++ [
      "aarch64-macos"
      "x86_64-windows-msvc"
    ];
  };
  # the Go tests of rig on Linux, with the comparison of its shell with dash
  rig-tests =
    pkgs.runCommand "rig-tests"
      {
        nativeBuildInputs = [
          pkgs.go
          pkgs.dash
          pkgs.gnumake
        ];
        modules = (import ../pkgs/ri/rig/build.nix { inherit system; }).proxy;
        spec = ../pkgs/ri/rig;
      }
      ''
        printf '%s\n' "$modules" | ${pkgs.libarchive}/bin/bsdtar -xf - -C .
        cp -r "$spec" rig && chmod -R u+w rig && cd rig/src
        export HOME=$PWD GOPROXY=file://$NIX_BUILD_TOP/proxy GOSUMDB=off GOFLAGS=-mod=readonly GOTOOLCHAIN=local CGO_ENABLED=0
        go test -count=1 ./...
        touch $out
      '';
  treefmt =
    pkgs.runCommand "treefmt-check"
      {
        nativeBuildInputs = [
          (import ../treefmt.nix { inherit pkgs; })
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
