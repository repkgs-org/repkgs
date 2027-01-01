# The evaluation half of `uses = [ "<name>" ]`: what becomes an input of the derivation.
# builder/systems/<name>.luau has the phases and options
#
#   phases        order of the phases, default: build test install
#   tool          main program, which a package can replace with `<name>.tool`
#   tools         more programs on PATH, a list or a function of the spec
#   dependencies  added to those of the package
#   deps          fetches the locked dependencies, by default from the lock file in the source. A package
#                 can replace it with `<name>.deps`
#   prebuilt      default for the package's field of this name
#   unsupported   why nothing can be built with it on this platform, or null
#
# `sh` is for tools that spawn a shell by name (ninja, npm run, libtool)
{
  buildPkgs,
  pkgs,
  platform,
  fetch,
  sh,
  lib,
}:
let
  # Scripts in bin/ start with `#!/usr/bin/env node`, and prebuilt .node addons (rollup, esbuild) link
  # libgcc_s.so.1
  nodeDeps = [
    pkgs.nodejs
    pkgs.libgcc-shim
  ];
  nodeTools = [ buildPkgs.libgcc-shim ]; # for the same addons during the build
in
builtins.mapAttrs
  (
    name: bs:
    let
      extra = if builtins.isFunction (bs.tools or [ ]) then bs.tools else _: bs.tools or [ ];
    in
    {
      phases = map (v: "${name}.${v}") (
        bs.phases or [
          "build"
          "test"
          "install"
        ]
      );
      defaults =
        source:
        {
          root = ".";
        }
        // (if bs ? tool then { inherit (bs) tool; } else { })
        // (if bs ? deps then { deps = bs.deps { inherit source; }; } else { });
      tools = spec: (if bs ? tool then [ spec.${name}.tool ] else [ ]) ++ extra spec;
      dependencies = bs.dependencies or [ ];
      prebuilt = bs.prebuilt or false;
      unsupported = bs.unsupported or null;
      stack = bs.stack or [ ];
    }
  )
  {
    make = {
      phases = [
        "configure"
        "build"
        "test"
        "install"
      ];
      tools = [ sh ];
    };
    autotools = {
      unsupported =
        if platform.libc == "msvc" then
          "configure and libtool do not know the MSVC ABI, config.sub rejects the triple"
        else
          null;
      phases = [
        "configure"
        "build"
        "test"
        "install"
      ];
      # make and bash are in baseTools, or in the seed for bootstrapTools packages
      tools = [ sh ];
    };
    cmake = {
      phases = [
        "configure"
        "build"
        "test"
        "install"
      ];
      tool = buildPkgs.cmake;
      tools = [
        buildPkgs.ninja
        sh
      ];
    };
    vcxproj = {
      unsupported =
        if platform.libc != "msvc" then "Visual Studio projects describe an MSVC-ABI build" else null;
      phases = [
        "configure"
        "build"
        "install"
      ];
      tool = buildPkgs.vcxproj2ninja;
      tools = [ buildPkgs.ninja ];
    };
    meson = {
      phases = [
        "configure"
        "build"
        "test"
        "install"
      ];
      tool = buildPkgs.meson;
      tools = [
        buildPkgs.ninja
        sh
      ];
    };
    python = {
      phases = [
        "build"
        "install"
        "test"
      ]; # tests import the installed module
      # The PEP 517 front end and its dependencies. Members of the stack only get the ones built before them
      tool = buildPkgs.cpython;
      # Extension modules compile against the target's headers and libpython, so nothing here is supported where
      # cpython is not (mingw)
      dependencies = lib.on platform.cross [ pkgs.cpython ];
      stack = with buildPkgs; [
        python-flit-core
        python-packaging
        python-pyproject-hooks
        python-build
        python-installer
      ];
    };
    cargo = {
      # Packages needed before llvm and rust are built (formatelf, git) set `cargo.tool =
      # buildPkgs.rust-bootstrap`. When cross compiling, std for the target is the package <tool>-std
      tool = buildPkgs.rust;
      tools = spec: lib.on platform.cross [ pkgs."${spec.cargo.tool.pname}-std" ];
      deps = fetch.cargoVendor;
    };
    cabal = {
      unsupported = if platform.cross then "ghc-bootstrap only targets the build machine" else null;
      # cabal itself sets `cabal.tool = buildPkgs.cabal-bootstrap`
      tool = buildPkgs.cabal;
      tools = [
        buildPkgs.ghc-bootstrap
        buildPkgs.jsem
      ];
      dependencies = [
        pkgs.gmp # ghc-bignum makes every program link -lgmp
        pkgs.libffi # and the RTS -lffi
      ];
      deps = _: fetch.hackageSet { };
    };
    luarocks = {
      phases = [ "install" ]; # `luarocks make` builds into --tree
      tool = buildPkgs.luarocks;
      tools = [ sh ];
      deps = _: fetch.luaRocksSet { inherit (buildPkgs) lua; };
    };
    go = {
      tool = buildPkgs.go;
      deps = fetch.goModules;
    };
    pnpm = {
      tool = buildPkgs.pnpm;
      tools = [
        buildPkgs.nodejs
        sh
      ]
      ++ nodeTools;
      deps = fetch.pnpmDeps;
      dependencies = nodeDeps;
    };
    pyapp = {
      # Wheels contain .so files linked elsewhere, which need our interpreter and RUNPATH. That happens after
      # the debug split, because llvm-objcopy crashes on formatelf's layout
      prebuilt = true;
      deps = args: fetch.pythonDeps (args // { python = pkgs.cpython; });
      # uv.lock does not lock build backends, so all backends of the set are there
      tools =
        with buildPkgs;
        [
          cpython
          python-build
          python-installer
          python-pyproject-hooks
          python-packaging
          python-flit-core
          python-setuptools
          python-setuptools-scm
          python-hatchling
          python-hatch-vcs
          python-cython
          maturin
          rust
        ]
        ++ lib.on platform.cross [ pkgs.rust-std ];
    };
    bundler = {
      tool = buildPkgs.ruby;
      tools = [ sh ];
      deps = fetch.gems;
    };
    deno = {
      tool = buildPkgs.deno;
      deps = fetch.denoDeps;
    };
    bun = {
      tool = buildPkgs.bun;
      tools = [ sh ] ++ nodeTools;
      deps = fetch.bunDeps;
      dependencies = nodeDeps;
    };
    yarn = {
      tool = buildPkgs.yarn;
      tools = [
        buildPkgs.nodejs
        sh
      ]
      ++ nodeTools;
      deps = fetch.yarnDeps;
      dependencies = nodeDeps;
    };
    mix = {
      # No tests by default: the lock file is only fetched for the prod environment, without the test
      # dependencies
      phases = [
        "build"
        "install"
      ];
      tool = buildPkgs.elixir;
      tools = [
        buildPkgs.erlang
        buildPkgs.hex
        buildPkgs.rebar3
      ];
      deps = fetch.hexDeps;
      dependencies = [ pkgs.erlang ]; # escripts start with `#!/usr/bin/env escript`, and releases exec erl
    };
    rebar3 = {
      # No tests by default: eunit and ct dependencies are in the test profile, which rebar.lock does not cover
      phases = [
        "build"
        "install"
      ];
      tools = [
        buildPkgs.rebar3
        buildPkgs.erlang
      ];
      deps = fetch.hexDeps;
      dependencies = [ pkgs.erlang ];
    };
    npm = {
      tool = buildPkgs.nodejs;
      tools = [ sh ] ++ nodeTools;
      deps = fetch.npmDeps;
      dependencies = nodeDeps;
    };
  }
