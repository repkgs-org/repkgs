# Fetches dependencies from lock files. Upstream tarballs come from sources.toml instead.
#
# Each fetcher is a dynamic derivation: a producer in builder/fetch/ reads the lock file from `source` at build
# time and submits a derivation with one builtin:fetchurl per file (docs/design.md, "Sources and lock files").
# Needs `dynamic-derivations ca-derivations` on the daemon. Downloads without a hash in the lock are an error,
# except for Python's git sources, which nix/python.nix fetches by commit
{
  jig,
  luau, # luau-host
  seed, # provides bsdtar
  system,
  cpu,
  sevenzip ? null,
}:
let
  producers = import ./producers.nix;

  dynamic' =
    drvName: name: env:
    let
      producer = derivation (
        {
          name = drvName;
          inherit system;
          inherit seed jig luau;
          builder = "${luau}/bin/luau-host";
          args = [
            "${producers}/fetch/main.luau"
            name
            producers
          ];
          PATH = "${jig}/bin:${seed}/bin";
          requiredSystemFeatures = [ "builder-rpc-v0" ];
          preferLocalBuild = true;
          __contentAddressed = true;
          outputHashMode = "text";
          outputHashAlgo = "sha256";
        }
        // env
      );
    in
    builtins.outputOf producer.outPath "out";
  # Nix names a text content-addressed output after its derivation minus ".drv", so each stage adds a suffix
  dynamic = name: dynamic' "${name}.drv";

  # For producers that need nothing but the lock file in the source
  fromLock =
    fetch: name: producer:
    {
      source,
      root ? ".",
    }:
    fetch name producer { inherit source root; };

  # For producers that end in `dyn_drv.stage`, a second producer, instead of `dyn_drv.collect`
  twoStage =
    name: producer: env:
    builtins.outputOf (dynamic' "${name}.drv.drv" producer env) "out";

in
{
  # Cargo.lock -> a directory for cargo's [source.vendored-sources]
  cargoVendor = { source }: dynamic "cargo-vendor" "cargo" { inherit source; };

  # package-lock.json (v2 or v3) -> the same file with every `resolved` pointing into the store.
  # `lockFile` is for upstreams that ship none. Nothing updates such a file: uptrack does not know about it
  npmDeps =
    {
      source,
      root ? ".",
      lockFile ? null,
    }:
    dynamic "npm-deps" "npm" {
      inherit source root lockFile;
    };

  # pnpm-lock.yaml (v9) -> registry/<url path>, used as a file:// registry
  pnpmDeps = fromLock dynamic "pnpm-deps" "pnpm";

  # yarn.lock (classic v1) -> a yarn offline mirror
  yarnDeps = fromLock dynamic "yarn-deps" "yarn";

  # bun.lock -> p/<name>@<version>/ (unpacked) and index.json, from which builder/systems/bun-cache.ts creates
  # bun's cache
  bunDeps = fromLock dynamic "bun-deps" "bun";

  # deno.lock -> a $DENO_DIR for `--cached-only`. Two stages, because the lock only pins the
  # metadata of jsr packages, which in turn pins their files
  denoDeps = fromLock twoStage "deno-deps" "deno";

  # uv.lock -> { dist/, vendor/, plan.json }: one wheel or sdist per package of the project's runtime closure
  pythonDeps =
    {
      source,
      python, # the interpreter wheels must match
      root ? ".",
      extras ? [ ],
      groups ? [ ], # PEP 735 dependency groups of the project
      prefer ? "wheel", # or "sdist": which artefact when the lock has both
      sdist ? [ ], # always built from sdist, besides those in sys-libs.json and tool.uv.no-binary-package
      git ? [ ], # { name, path } of the lock's git sources, which the caller has to fetch
      environ ? "{}", # JSON PEP 508 marker environment overrides
    }:
    twoStage "python-deps" "pypi" {
      inherit
        source
        root
        cpu
        prefer
        environ
        ;
      pythonVersion = python.version;
      extras = builtins.concatStringsSep "," extras;
      groups = builtins.concatStringsSep "," groups;
      sdist = builtins.concatStringsSep "," sdist;
      git = builtins.concatStringsSep "\n" (map (g: "${g.name}=${g.path}") git);
    };

  # Gemfile.lock -> { vendor/cache/*.gem, Gemfile.lock } for `bundle install --local`. The lock needs a
  # CHECKSUMS section (Bundler >= 2.6). `lockFile` is for upstreams that commit none
  gems =
    {
      source,
      root ? ".",
      lockFile ? null,
    }:
    dynamic "gems" "gems" {
      inherit source root lockFile;
      gemPlatform = "${cpu}-linux";
    };

  # mix.lock or rebar.lock -> packages/hexpm/<name>-<version>.tar
  hexDeps = fromLock dynamic "hex-deps" "hex";

  # locks/hackage.toml -> one file+noindex repository, shared by all cabal packages
  hackageSet =
    {
      locks ? ../locks/hackage.toml,
    }:
    dynamic "hackage-set" "hackage" { inherit locks; };

  # locks/luarocks.toml -> a rocks server directory (.src.rock files and a manifest)
  luaRocksSet =
    {
      lua,
      locks ? ../locks/luarocks.toml,
    }:
    dynamic "luarocks-set" "luarocks" {
      inherit locks;
      luaVersion = lua.version;
    };

  # go.sum -> a GOPROXY=file:// tree. The h1: hashes in go.sum are not file hashes, so the hashes come from
  # `locks`, which `uptrack lock` fills. The output contains only the modules of this package, so unrelated
  # edits to the table rebuild nothing
  goModules =
    {
      source,
      root ? ".",
      locks ? ../locks/go.toml,
    }:
    dynamic "go-modules" "go" {
      inherit source root locks;
    };

  # VisualStudio.vsman -> { crt/, sdk/ }: the MSVC C++ runtime and the Windows SDK for one cpu. Unfree
  # (Visual Studio license terms), so CI keeps it out of the public cache
  windowsSdk =
    { manifest, arch }:
    dynamic "windows-sdk-${arch}" "winsdk" {
      inherit manifest arch;
      sevenzip = "${sevenzip}";
      sevenzip_drv = sevenzip.drvPath;
    };
}
