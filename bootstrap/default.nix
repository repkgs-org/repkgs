# From the seed to a configured `cc` for each platform:
#   static  seed clang, sh      static musl and libc++, then luau-host and curl
#   stage0  seed clang, musl    jig and a cc for the build machine
#   stage1  seed clang, glibc   a cc to build cmake and llvm (clang and lld for all targets)
#   stage2  our clang           compiler-rt, libc, libc++, cc and launch for every platform
# From stage0 on, each derivation is `luau-host run.luau <recipe>` with structured attrs. Recipes are in the
# directory of their package (bootstrap.luau) or here (sysroot.luau)
{
  seed ? null,
  system ? builtins.currentSystem,
}:
let
  platforms = import ../nix/platforms.nix;
  pkg = name: ../pkgs + "/${builtins.substring 0 2 name}/${name}";

  seedPath =
    if seed == null then
      (source' "seed").fetch system
    else if builtins.isString seed then
      builtins.storePath seed
    else
      seed;
  # The programs that nix/sources.nix downloads and unpacks with. The seed itself is fetched without them
  fetcher = {
    inherit luau curl;
    bsdtar = seedPath;
  };
  sources = import ../nix/sources.nix { inherit fetcher system; };
  source' =
    name:
    (if name == "seed" then import ../nix/sources.nix { } else sources) (pkg name + "/sources.toml");
  source = name: (source' name).default;

  # For derivations that only have the seed, with a sh script as builder. Their archives come from
  # builtin:fetchurl, because the programs in `fetcher` are built from them
  buildPlatform' = platforms.forSystem system "musl";
  archive = name: (import ../nix/sources.nix { } (pkg name + "/sources.toml")).fetch "archive";
  fromSeed =
    name: script: args:
    mkDrv (
      {
        inherit name system;
        __contentAddressed = true;
        outputHashMode = "recursive";
        outputHashAlgo = "sha256";
        builder = "${seedPath}/bin/sh";
        args = [ script ];
        seed = seedPath;
        compile = ./compile.sh;
      }
      // args
    );
  # The settings of libc++, shared by static.sh and runtimes.luau
  configSite = pkg "llvm" + "/config_site.h";
  # bin/cc and bin/c++ that link static programs for the build machine
  static = fromSeed "seed-static" ./static.sh {
    target = buildPlatform'.clangTarget;
    flags = toString buildPlatform'.march;
    # clang has no _Float16 for ppc (compiler-rt.luau)
    rtflags = if buildPlatform'.cpu == "powerpc64le" then "" else "-DCOMPILER_RT_HAS_FLOAT16";
    list = pkg "llvm" + "/builtins-${buildPlatform'.cpu}.txt";
    config_site = configSite;
    musl = archive "musl";
    llvm = archive "llvm";
  };
  hostModules = import ../nix/host-modules.nix;
  luau = fromSeed "luau-host" (pkg "luau-host" + "/bootstrap.sh") {
    inherit static;
    luau = archive "luau-host";
    host = builtins.path {
      name = "luau-host-source";
      path = pkg "luau-host";
      filter = p: _: builtins.match ".*[.](cpp|h)" p != null;
    };
    modules = builtins.path {
      name = "host-modules";
      path = ../builder;
      filter = p: _: builtins.elem (baseNameOf p) (map (m: "${m}.luau") ([ "host_test" ] ++ hostModules));
    };
  };
  curl = fromSeed "curl-bootstrap" (pkg "curl-bootstrap" + "/bootstrap.sh") {
    inherit static;
    curl = archive "curl-bootstrap";
    mbedtls = archive "mbedtls";
  };

  # Paths from the root of the tree, without .luau. Other recipes are bootstrap.luau of their package
  recipes = {
    sysroot = "bootstrap/sysroot";
    compiler-rt = "pkgs/ll/llvm/compiler-rt";
    runtimes = "pkgs/ll/llvm/runtimes";
    cc = "pkgs/ll/llvm/cc";
    llvm = "pkgs/ll/llvm/toolchain";
    cmake = "pkgs/cm/cmake-bootstrap/bootstrap";
    linux-headers = "pkgs/li/linux/bootstrap";
  };
  # Inputs per recipe, so that editing jig rebuilds jig and cc but not glibc. Each source is a single thunk,
  # evaluated once for all stages
  json_hpp = source "nlohmann-json";
  llvmSrc = source "llvm";
  recipeInputs = {
    jig = {
      jig = builtins.path {
        path = pkg "jig" + "/src";
        name = "jig-src";
      };
      blake3 = source "blake3";
      zstd = source "zstd";
      inherit json_hpp;
      inherit (builtins) storeDir;
    };
    launch = {
      launch = pkg "launch" + "/src/launch.cc";
      inherit json_hpp;
    };
    cc = {
      crt_interp = pkg "crt-interp" + "/src/crt_interp.c";
      reloc = builtins.path {
        name = "reloc";
        path = pkg "crt-interp" + "/src";
        filter = p: _: builtins.match "reloc.*" (baseNameOf p) != null;
      };
    };
    dlaudit.dlaudit = pkg "dlaudit" + "/src/dlaudit.cc";
    llvm = {
      src = llvmSrc;
      zstd = source "zstd";
      zlib = source "zlib";
      patches = [
        (pkg "llvm" + "/upstream-x86-vastart-stack-probe.patch")
        (pkg "llvm" + "/jig-absent-log.patch")
      ];
      targets = (import (pkg "llvm" + "/defs.nix")).LLVM_TARGETS_TO_BUILD;
    };
    cmake.src = source "cmake-bootstrap";
    compiler-rt.src = llvmSrc;
    runtimes = {
      src = llvmSrc;
      config_site = configSite;
    };
    linux-headers.src = source "linux";
    musl.src = source "musl";
    mingw-w64.src = source "mingw-w64";
    apple-sdk.src = source "apple-sdk";
    vcruntime = { };
    glibc = {
      src = source "glibc";
      patches = map (p: pkg "glibc" + "/${p}") [
        "glibc-prefix-relative.patch"
        "upstream-ppc64le-clang.patch"
        "upstream-debug-after-misc.patch"
        "upstream-verneed-dst.patch"
        "glibc-unwind-origin.patch"
        "glibc-tzdir-etc-zoneinfo.patch"
        "upstream-const-generic-extension.patch"
        "glibc-loongarch-rtld-bcmp.patch"
        "upstream-ldbl128-literal.patch"
      ];
    };
  };
  # A recipe with the modules it requires, at their paths in the tree. Editing one recipe only rebuilds its own
  # step
  recipe' =
    name:
    let
      rel = recipes.${name} or "pkgs/${builtins.substring 0 2 name}/${name}/bootstrap";
      top = toString ../. + "/";
      files = [
        "${rel}.luau"
        "bootstrap/run.luau"
        "bootstrap/lib.luau"
      ]
      ++ map (m: "builder/${m}.luau") hostModules;
      dirs = [
        "bootstrap"
        "builder"
        "pkgs"
        (dirOf (dirOf rel))
        (dirOf rel)
      ];
    in
    {
      inherit rel;
      path = builtins.path {
        name = "recipe-${name}";
        path = ../.;
        filter =
          p: type:
          builtins.elem (builtins.substring (builtins.stringLength top) (-1) p) (
            if type == "directory" then dirs else files
          );
      };
    };
  recipeDrvs = builtins.mapAttrs (n: _: recipe' n) (recipes // recipeInputs);
  recipe = name: recipeDrvs.${name};

  # `derivation` without support for several outputs and overrides, which these do not need
  mkDrv =
    attrs:
    let
      strict = builtins.derivationStrict attrs;
    in
    attrs
    // {
      type = "derivation";
      outputName = "out";
      outPath = strict.out;
      inherit (strict) drvPath;
    };

  common = {
    inherit system;
    __structuredAttrs = true;
    __contentAddressed = true;
    outputHashMode = "recursive";
    outputHashAlgo = "sha256";
    outputs = [ "out" ];
    seed = seedPath;
    builder = "${luau}/bin/luau-host";
    JIG_STORE_IDENTITY = "content";
    M4 = "m4";
    BISON_PKGDATADIR = "${seedPath}/share/bison";
    CONFIG_SITE = "${../nix/config.site}";
  };

  # `(mkStage stage) extraTools recipe args` runs one recipe. PATH is extraTools, stage.tools and the seed.
  # extraTools has the clang of jig once that exists, and JIG_CC names the real clang behind it
  mkStage =
    {
      platform,
      clang ? seedPath, # compiles with its bin/clang, which cc.luau also writes into jig.json
      tools ? [ ],
      suffix ? "-${platform.name}",
    }:
    let
      perStage = common // {
        inherit (platform)
          clangTarget
          cpu
          libc
          os
          binfmt
          interp
          ;
        karch = platform.names.kernel;
        site_libc = platform.libc;
        flags = toString platform.march;
        # Whether this machine can run programs for the platform (cc.luau)
        runs = platform.os == "linux" && platform.cpu == buildPlatform.cpu;
        llvm = clang;
        JIG_CC = "${clang}/bin/clang";
      };
      binPath = ts: builtins.concatStringsSep ":" (map (t: "${t}/bin") ts);
      basePath = binPath (tools ++ [ seedPath ]);
    in
    extraTools: recipeName: args:
    let
      r = recipe recipeName;
    in
    mkDrv (
      perStage
      // {
        name = recipeName + (if args ? headersOnly then "-headers" else "") + suffix;
        args = [
          "${r.path}/bootstrap/run.luau"
          r.rel
        ];
        PATH = if extraTools == [ ] then basePath else "${binPath extraTools}:${basePath}";
      }
      // (recipeInputs.${recipeName} or { })
      // args
    );

  # Order: libc headers, compiler-rt, libc, kernel headers, libc++ and libunwind, sysroot, cc. The libc is
  # either a recipe that runs twice, first with headersOnly, or `libcGiven`, an SDK that includes the C++
  # library
  chain =
    {
      platform,
      run,
      libcRecipe ? null,
      libcArgs ? { },
      libcGiven ? null,
      linuxHeaders ? null,
      extraParts ? [ ],
      ccArgs ? { },
    }:
    let
      given = libcGiven != null;
      libcStep = args: if given then libcGiven else run [ ] libcRecipe (libcArgs // args);
      sysroot =
        parts:
        run [ ] "sysroot" {
          parts = builtins.filter (p: p != null) parts;
          resource = compiler-rt;
        };
      list =
        pkg "llvm" + "/builtins-${if platform.os == "linux" then platform.cpu else platform.name}.txt";
      compiler-rt = run [ ] "compiler-rt" (
        {
          libcHeaders = libcStep { headersOnly = "1"; };
          inherit list;
        }
        // (if linuxHeaders == null then { } else { inherit linuxHeaders; })
      );
      libc = libcStep { inherit compiler-rt; };
      base = [
        libc
        linuxHeaders
      ]
      ++ extraParts;
      runtimes = if given then null else run [ ] "runtimes" { sysroot = sysroot base; };
      full = sysroot (base ++ [ runtimes ]);
      cc = run [ ] "cc" ({ sysroot = full; } // ccArgs);
    in
    {
      inherit
        platform
        compiler-rt
        libc
        runtimes
        cc
        ;
      sysroot = full;
    };

  linuxChain =
    platform: run: ccArgs:
    let
      linux-headers = run [ ] "linux-headers" { };
      c = chain {
        inherit platform run ccArgs;
        libcRecipe = "glibc";
        libcArgs = {
          linuxHeaders = linux-headers;
          # Creating C.UTF-8 runs the new localedef
          locale = platform.clangTarget == buildPlatform.clangTarget;
        };
        linuxHeaders = linux-headers;
      };
    in
    c
    // {
      glibc = c.libc;
      inherit linux-headers;
      launch = run [ c.cc ] "launch" { };
      dlaudit = run [ c.cc ] "dlaudit" { };
    };

  # There is no jig yet. The Linux headers come after libc because their install tools are linked with musl
  stage0 =
    let
      platform = platforms.forSystem system "musl";
      run = mkStage {
        inherit platform;
        suffix = "";
      };
      c = chain {
        inherit platform run;
        libcRecipe = "musl";
        extraParts = [ linux-headers ];
      };
      linux-headers = run [ ] "linux-headers" {
        sysroot = run [ ] "sysroot" {
          parts = [ c.libc ];
          resource = c.compiler-rt;
        };
      };
      jig = run [ ] "jig" { inherit (c) sysroot; };
    in
    c
    // {
      inherit jig linux-headers;
      musl = c.libc;
      cc = run [ jig ] "cc" {
        inherit (c) sysroot;
        prebuilt = jig;
      };
    };

  buildPlatform = platforms.forSystem system "glibc";

  stage1 =
    let
      run = mkStage {
        platform = buildPlatform;
        tools = [
          stage0.jig
          stage0.cc
        ];
        suffix = "-boot";
      };
      c = linuxChain buildPlatform run { prebuilt = stage0.jig; };
      cmake = run [ c.cc ] "cmake" { inherit (c) sysroot; };
    in
    c
    // {
      inherit cmake;
      llvm = run [
        cmake
        c.cc
      ] "llvm" { inherit (c) sysroot; };
    };

  # The cc of stage1 stays on PATH as the compiler for the build machine (HOSTCC, cc-build)
  chainFor =
    platform:
    {
      sdk ? null, # from nix/set.nix, because windows-sdk needs 7zip of the native set
    }:
    let
      run = mkStage {
        inherit platform;
        clang = stage1.llvm;
        tools = [
          stage0.jig
          stage1.llvm
          stage1.cc
        ];
      };
      ccArgs = {
        prebuilt = stage0.jig;
      }
      // (if platform == buildPlatform then { } else { native = nativeCc; });
      given =
        g:
        chain {
          inherit platform run ccArgs;
          libcGiven = g;
        };
      withLaunch = c: c // { launch = run [ c.cc ] "launch" { }; };
    in
    {
      glibc = linuxChain platform run ccArgs;
      msvc = withLaunch (chain {
        inherit platform run ccArgs;
        libcGiven = sdk;
        extraParts = [ (run [ ] "vcruntime" { inherit sdk; }) ];
      });
      apple = given (run [ ] "apple-sdk" { });
      mingw = withLaunch (chain {
        inherit platform run ccArgs;
        libcRecipe = "mingw-w64";
      });
    }
    .${platform.libc};
  toolchain = builtins.mapAttrs (_: chainFor) platforms.byName;
  nativeCc = (toolchain.${buildPlatform.name} { }).cc;
in
{
  seed = seedPath;
  inherit
    luau
    fetcher
    static
    fromSeed
    archive
    stage0
    stage1
    toolchain
    source
    ;
  inherit (stage1) llvm;
  # The linux toolchains by cpu, for `nix-build bootstrap -A stage2.x86_64.cc`
  stage2 = builtins.listToAttrs (
    map (p: {
      name = p.cpu;
      value = toolchain.${p.name} { };
    }) (builtins.filter (p: p.os == "linux") (builtins.attrValues platforms.byName))
  );
}
