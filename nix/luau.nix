# luau-host and luau-analyze for the developer's machine: nixpkgs' build with our pinned source, so tools and
# lints use the same version as package builds
{
  pkgs ? import (import ./nixpkgs.nix) { },
}:
let
  pin = import ./sources.nix { } ../pkgs/lu/luau-host/sources.toml;
  host = builtins.path {
    name = "luau-host-source";
    path = ../pkgs/lu/luau-host;
    filter = p: _: builtins.match ".*[.](cpp|h)" p != null;
  };
in
pkgs.luau.overrideAttrs (old: {
  pname = "luau-host";
  inherit (pin) version;
  src = pkgs.fetchzip {
    inherit (pin.default) urls;
    hash = pin.default.outputHash;
  };
  # The test programs would need python
  cmakeFlags = [ "-DLUAU_BUILD_TESTS=OFF" ];
  doCheck = false;
  # Runs in cmake's build directory
  postInstall = (old.postInstall or "") + ''
    $CXX -std=c++17 -O2 -I../VM/include -I../Compiler/include -I../Common/include \
      ${host}/*.cpp \
      libLuau.Compiler.a libLuau.Bytecode.a libLuau.Ast.a libLuau.VM.a libLuau.Common.a \
      -pthread -o $out/bin/luau-host
  '';
})
