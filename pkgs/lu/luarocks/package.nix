# the Lua package manager, a build tool here (builder/systems/luarocks.luau, `uptrack lock`): pure Lua,
# its hand-written configure takes only --prefix and --with-lua. It unpacks .src.rock with unzip
# and would compile C modules with a literal `gcc`: the installed config says cc.
{
  package,
  pkgs,
  buildPkgs,
}:
package {
  name = "luarocks";
  uses = [ "make" ];
  dependencies = [
    pkgs.lua
    pkgs.unzip
  ];
  buildDependencies = [ buildPkgs.unzip ];
  # bin/luarocks finds its modules from arg[0], sysconfdir from where cfg.lua is (upstream),
  # and the system tree defaults to that prefix
  patches = [ ./relocatable.patch ];
  make.configureFlags = [ "--with-lua=${pkgs.lua}" ];
  phases.after."make.install" = [
    {
      name = "cc";
      run = ''
        for _, f in b.out:glob("etc/luarocks/config-*.lua") do
          f:write(`{f:read()}\nvariables.CC = "cc"\nvariables.LD = "cc"\n`)
        end
      '';
    }
  ];
  tests.run = false;
  bin = [
    "luarocks"
    "luarocks-admin"
  ];
}
