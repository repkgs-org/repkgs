# The package set for one platform together with its bootstrap, build systems and shell functions. default.nix
# returns only `pkgs`
{
  system ? builtins.currentSystem,
  platform ? system,
  seed ? null,
  overrides ? { },
  packages ? { },
  features ? { },
}:
let
  ov = import ./overrides.nix;
  overrideTree = ov.merge overrides;
  feat = import ./features.nix;
  bootstrap = import ../bootstrap { inherit seed system; };

  platforms = import ./platforms.nix;
  target = platforms.byName.${platform} or (throw "no platform ${platform}");
  stage = bootstrap.toolchain.${target.name} (
    lib.on (target.libc == "msvc") {
      sdk = fetch.windowsSdk {
        manifest = (readSources ../pkgs/wi/windows-sdk/sources.toml).fetch "default";
        arch = target.cpu;
      };
    }
  );
  inherit (target) os;
  plat = stage.platform // rec {
    inherit system;
    cross = platform != system;
    buildRustTriple = (platforms.forSystem system "glibc").rustTriple;
    buildTriple = (platforms.forSystem system "glibc").gnuTriple;
    # builder/prepare.luau passes the address limit in $QEMU_RESERVED_VA, because build systems accept only one
    # word here
    emulator =
      if cross && os == "linux" then
        [ "${buildPkgs.qemu}/bin/qemu-${stage.platform.names.qemu}" ]
      else if cross && os == "windows" && target.cpu == "x86_64" then
        [ "${buildPkgs.wine}/bin/wine" ]
      else
        [ ];
  };
  toolchain = stage.cc;
  launch = stage.launch or null;
  dlaudit = stage.dlaudit or null;
  buildPkgs =
    if plat.cross then
      (import ./set.nix {
        platform = system;
        inherit
          seed
          system
          overrides
          packages
          features
          ;
      }).pkgs
    else
      self;

  # Build systems that start `sh` by name get dash from the seed
  lib = import ./lib.nix;
  inherit (lib) on when;
  buildSystems = import ./build-systems.nix {
    inherit buildPkgs fetch lib;
    platform = plat;
    pkgs = self;
    sh = bootstrap.seed;
  };
  # The end of PATH, after the toolchain and the build systems' tools. The GNU tools come before the seed
  # because many build scripts need more than toybox. `bootstrap` is for the GNU tools themselves
  # (`bootstrapTools = true`)
  baseTools = {
    full =
      (with buildPkgs; [
        coreutils
        sed
        grep
        gawk
        diffutils
        findutils
        patch
        gnumake
        bash
        pkgconf
      ])
      ++ [
        bootstrap.llvm
        bootstrap.seed
      ];
    bootstrap = [
      bootstrap.llvm
      bootstrap.seed
    ];
  };

  package = import ./package.nix {
    platform = plat;
    inherit (bootstrap) luau seed;
    inherit lib;
    # For `prebuilt = true` (builder/implant.luau)
    relocTools = [ buildPkgs.formatelf ];
    inherit
      toolchain
      launch
      dlaudit
      buildSystems
      baseTools
      ;
    # null without overrides, so the common case allocates nothing per package
    edit = if overrideTree == { } then null else ov.apply self overrideTree;
    # For `sys` in [pin], which names packages
    pkgs = self;
  };

  mkShell = import ./mk-shell.nix {
    platform = plat;
    inherit (self) bash;
    inherit toolchain lib;
  };

  fetch = import ./fetch.nix {
    inherit (bootstrap.stage0) jig;
    sevenzip = buildPkgs."7zip";
    inherit (bootstrap) luau seed;
    inherit system;
    inherit (plat) cpu;
  };

  scope = {
    inherit
      package
      fetch
      toolchain
      buildPkgs
      ;
    platform = plat;
    pkgs = self;
    inherit lib on when;
    # For cpython's `.env` and `.project`
    pythonProject =
      package: python:
      import ./python.nix {
        inherit
          package
          fetch
          python
          buildPkgs
          ;
        pkgs = self;
      };
  };
  readSources = import ./sources.nix {
    inherit (bootstrap) fetcher;
    inherit system;
  };
  callPackage =
    dir: name:
    let
      st = dir + "/sources.toml";
      sources = if builtins.pathExists st then readSources st else null;
    in
    callWith (import (dir + "/package.nix")) dir name sources null;
  # Evaluates one package.nix as `name`. `edit0` holds the edits from `variant`, or null. `variant pkgs.llvm { …
  # }` comes back here with llvm's function, so its body sees the sources and features of the new name
  callWith =
    fn: dir: name: sources: edit0:
    let
      formals = builtins.functionArgs fn;
      edit = if edit0 == null then (a: a) else edit0;
      local = overrideTree.${name}.features or { };
      # A package.nix that takes `features` is called twice. The first call only returns its declaration,
      # without building a spec, so in the second call the dependencies can depend on feature values. A package
      # that declares features but does not read them is called twice only when they are overridden
      resolved =
        if formals ? features || local != { } then
          feat.resolve name
            (fn (
              builtins.intersectAttrs formals (
                scope
                // {
                  inherit sources;
                  features = { };
                  package = a: { decl = (edit a).features or { }; };
                  variant = base: _tree: { inherit (base) decl; };
                }
              )
            )).decl
            features
            local
        else
          { };
      result = fn (
        builtins.intersectAttrs formals (
          scope
          // {
            inherit sources;
            features = resolved;
            package =
              if edit0 == null then
                package sources dir resolved fn
              else
                args: package sources dir resolved fn (edit0 args);
            # Another package's spec under this name, with edits. Uses the sources.toml in this directory if
            # there is one (llvm22 has its own pin), else the base's (rust-std shares the tarball). A list of
            # trees is merged
            variant =
              base: tree:
              callWith base.fn base.dir name (if sources == null then base.sources else sources) (
                args: ov.applyOne self name (ov.merge tree) (edit args // { inherit name; })
              );
          }
        )
      );
    in
    result;

  unknownOverrides = ov.unknown (self // aliases) overrideTree;
  self =
    builtins.listToAttrs (
      builtins.concatMap (
        shard:
        let
          dir = ../pkgs + "/${shard}";
        in
        map
          (n: {
            name = n;
            value = callPackage (dir + "/${n}") n;
          })
          (
            builtins.filter (n: builtins.pathExists (dir + "/${n}/package.nix")) (
              builtins.attrNames (builtins.readDir dir)
            )
          )
      ) (builtins.attrNames (removeAttrs (builtins.readDir ../pkgs) [ "aliases.toml" ]))
    )
    // builtins.mapAttrs (n: dir: callPackage dir n) packages
    // aliases;
  aliases = builtins.mapAttrs (
    alias: target:
    if builtins.pathExists (../pkgs + "/${builtins.substring 0 2 alias}/${alias}/package.nix") then
      throw "alias ${alias} shadows a package directory"
    else
      self.${target}
  ) (builtins.fromTOML (builtins.readFile ../pkgs/aliases.toml));
in
{
  # `attrNames` alone does not evaluate the platform, so `list --for typo` would show this machine's set
  pkgs = builtins.seq stage (
    if unknownOverrides != [ ] then
      throw "overrides: no packages named ${toString unknownOverrides}"
    else
      self
  );
  inherit bootstrap buildSystems toolchain;
  # mkShell includes the cc wrapper, mkShellNoCC does not
  inherit mkShell;
  mkShellNoCC = args: mkShell (args // { cc = false; });
  bundle = import ./bundle.nix {
    inherit (bootstrap) luau;
    tools = [ buildPkgs.formatelf ] ++ baseTools.bootstrap;
    tree = ../builder;
  };
}
