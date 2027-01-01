# The Hex client as a mix archive under lib/archives (builder/systems/mix.luau: MIX_ARCHIVES)
{
  package,
  buildPkgs,
}:
package {
  name = "hex";
  buildDependencies = [ buildPkgs.elixir ];
  phases = [
    {
      name = "archive";
      run = ''
        local archives = b.out / "lib/archives"
        b.env.MIX_ENV = "prod"
        b.env.MIX_HOME = `{b.build}/mix-home`
        b.env.MIX_ARCHIVES = archives.text
        b.run "mix compile --no-deps-check"
        b.run "mix archive.build -o hex.ez"
        archives:mkdir()
        b.run "mix archive.install --force hex.ez"
      '';
    }
  ];
  bin = [ ];
}
