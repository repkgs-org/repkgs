# rebar3 bootstraps itself offline from its vendored dependencies into one escript
{
  package,
  pkgs,
  buildPkgs,
}:
package {
  name = "rebar3";
  buildDependencies = [ buildPkgs.erlang ];
  dependencies = [ pkgs.erlang ];
  phases = [
    {
      name = "bootstrap";
      run = ''
        local beam = require("@builder/beam")
        b.run { "escript bootstrap", env = { HOME = b.build, REBAR_OFFLINE = "1" } }
        beam.install_escript(b, b.cwd / "_build/prod/bin/rebar3")
      '';
    }
  ];
}
