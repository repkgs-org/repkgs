# jig as a package of its own, for machines that run it outside a build of the set. Inside the set
# the bootstrap compiles the same src/ (bootstrap.luau, static-pie). This one is dynamic.
{
  package,
  pkgs,
}:
package {
  name = "jig";
  # unix socket cache client
  platforms.posix = true;
  version = "1";
  # src/ alone is an input of the bootstrap, so the Makefile stays outside of it
  source = builtins.path {
    path = ./.;
    name = "jig-package-src";
    filter =
      path: _: path == toString ./Makefile || path == toString ./src || dirOf path == toString ./src;
  };
  uses = [ "make" ];
  dependencies = [
    pkgs.blake3
    pkgs.zstd
    pkgs.nlohmann-json
  ];
  cc.cxxflags = [
    # <json.hpp> as the bootstrap lays it out, not <nlohmann/json.hpp>
    "-isystem"
    "${pkgs.nlohmann-json}/include/nlohmann"
    # The overflow traps of bootstrap.luau. Nothing checks that the two lists are equal, so change both. blake3
    # wraps on purpose, but is a library here and compiled without them
    "-fsanitize=signed-integer-overflow,unsigned-integer-overflow,shift,integer-divide-by-zero,implicit-integer-truncation,implicit-integer-sign-change,bounds,pointer-overflow"
    "-fsanitize-trap=all"
    "-fno-sanitize-recover=all"
  ];
  make.flags = [
    "OPT=-O2"
    "NIX_STORE_DIR=${builtins.storeDir}"
  ];
  # the tests compare exact compiler arguments, and jig adds one for each entry of this variable
  phases.replace."make.test" = {
    name = "test";
    run = ''b.run { "make test", env = { PKGS_PREFIX_MAP = "" } }'';
  };
  # a compiler driver: --version asks the compiler
  tests.version = false;
}
