# Turns a test in Luau into a derivation: builder/check.luau runs `test` with luau-host and the tools of the
# seed. `attrs` are extra environment variables, of which `pkg`, `debug` and `fixtures` become paths in `t`
{ bootstrap, system }:
name: test: attrs:
let
  builder = builtins.path {
    path = ../builder;
    name = "check";
  };
in
derivation (
  {
    name = "check-${name}";
    inherit system;
    __contentAddressed = true;
    outputHashMode = "recursive";
    outputHashAlgo = "sha256";
    PATH = "${bootstrap.seed}/bin";
    builder = "${bootstrap.luau}/bin/luau-host";
    args = [
      "${builder}/check.luau"
      "${builder}"
      "${test}"
    ];
  }
  // attrs
)
