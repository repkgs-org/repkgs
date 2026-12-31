# The Hex client as a mix archive under lib/archives (builder/systems/mix.star: MIX_ARCHIVES)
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
        export MIX_ENV=prod MIX_HOME=$build/mix-home MIX_ARCHIVES=$out/lib/archives
        mix compile --no-deps-check
        mix archive.build -o hex.ez
        mkdir -p $out/lib/archives
        mix archive.install --force hex.ez
      '';
    }
  ];
  bin = [ ];
}
