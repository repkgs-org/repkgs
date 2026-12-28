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
        HOME=$build REBAR_OFFLINE=1 escript bootstrap
        beam.install_escript _build/prod/bin/rebar3
      '';
    }
  ];
}
