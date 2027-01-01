# `jig-tidy FILE...` runs clang-tidy with the third-party headers and store directory of the bootstrap build.
# luau-host needs the headers of Luau
{ pkgs, llvm }:
let
  inherit (pkgs.stdenv.hostPlatform) system;
  src =
    name:
    (import ../../../nix/sources.nix {
      inherit (import ../../../bootstrap { inherit system; }) fetcher;
      inherit system;
    } (../.. + "/${builtins.substring 0 2 name}/${name}/sources.toml")).default;
  thirdParty = pkgs.runCommand "jig-third-party" { } ''
    mkdir -p $out/include
    cp ${src "blake3"}/c/blake3.h ${src "zstd"}/lib/zstd.h ${src "zstd"}/lib/zstd_errors.h $out/include/
    ln -s ${src "nlohmann-json"} $out/include/json.hpp
    cp -r --no-preserve=mode ${src "luau-host"}/{VM,Compiler,Common}/include/* $out/include/
  '';
in
# The clang-tools wrapper needs bash, and takes libc++ from the environment of the caller
pkgs.writeShellScriptBin "jig-tidy" ''
  exec ${pkgs.bash}/bin/bash ${llvm.clang-tools}/bin/clang-tidy -quiet "$@" -- \
    -std=c++26 -stdlib=libc++ -DJIG_STORE_DIR="\"${builtins.storeDir}\"" -isystem ${thirdParty}/include
''
