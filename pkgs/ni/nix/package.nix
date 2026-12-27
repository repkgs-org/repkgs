{
  package,
  pkgs,
  buildPkgs,
  platform,
  on,
  when,
}:
package {
  name = "nix";
  uses = [ "meson" ];
  meson.defs = {
    unit-tests = false;
    functional-tests = false;
    json-schema-checks = false;
    doc-gen = false;
    "nix:mimalloc" = "enabled";
    "libutil:cpuid" = when (platform.cpu == "x86_64") "enabled";
    "libstore:seccomp-sandboxing" = when (platform.os == "linux") "enabled";
  };
  dependencies = [
    pkgs.bzip2
    pkgs.curl
    pkgs.libarchive
    pkgs.openssl
    pkgs.sqlite
    pkgs.xz
    pkgs.zlib
    pkgs.zstd
    pkgs.bdw-gc
    pkgs.blake3
    pkgs.boost
    pkgs.libsodium
    pkgs.lowdown
    pkgs.brotli
    pkgs.nlohmann-json
    pkgs.libgit2
    pkgs.toml11
    pkgs.editline
    pkgs.mimalloc
  ]
  ++ on (platform.cpu == "x86_64") [ pkgs.libcpuid ]
  ++ on (platform.os == "linux") [ pkgs.libseccomp ];
  buildDependencies = [
    buildPkgs.bison
    buildPkgs.cmake
    buildPkgs.flex
  ];
  patches = [
    ./relocatable.patch
    ./upstream-undef-embedded-sandbox-shell.patch
    # Three fixes for content-addressed derivations, from the branch `repkgs` of
    # https://github.com/Mic92/nix-1. Each one goes away when upstream merges its pull request.
    # a derivation that a dynamic derivation makes (`x.drv.drv.drv^out^out^out`) builds again after
    # the garbage collector deleted it: NixOS/nix#16459
    ./upstream-ca-resolve-lost-derivation.patch
    # $out is the same path in the first build and in a rebuild: NixOS/nix#16465
    ./upstream-ca-same-scratch-path.patch
    # the scratch path is empty before each build, also without the build sandbox
    ./ca-clean-scratch-path.patch
    # an output that is not reproducible builds again after its deletion: NixOS/nix#16477
    ./upstream-ca-replace-lost-build-trace.patch
  ];
  tests.run = false;
}
