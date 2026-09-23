# uses no python build system: only builder/env.nu puts the module on PYTHONPATH
{ package, buildPkgs }:
package {
  name = "test-python-path";
  version = "1";
  source = ./src;
  buildDependencies = [
    buildPkgs.cpython
    buildPkgs.python-markupsafe
  ];
  phases = [
    {
      name = "build";
      run = ''
        mkdir $"($c.out)/share"
        x python3 generate.py $"($c.out)/share/generated"
        $env.PYTHONPATH | save $"($c.out)/share/path"
      '';
    }
  ];
}
