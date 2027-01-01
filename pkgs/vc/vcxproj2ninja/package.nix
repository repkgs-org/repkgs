# Translates Visual Studio projects to ninja, for builder/systems/vcxproj.luau. It runs with whatever python3 is
# on PATH, because python for Windows is itself built with it
{ package }:
package {
  name = "vcxproj2ninja";
  version = "1";
  source = ./src;
  phases = [
    {
      name = "test";
      run = ''
        b.run "python3 -B test_vcxproj2ninja.py"
      '';
    }
  ];
  install."share/" = "vcxproj2ninja.py";
  tests.version = false;
}
