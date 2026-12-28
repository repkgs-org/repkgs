# bin/hello behind a launcher (a dependency's bin/ goes on its PATH), and libexec/exec-as, which
# execs a file with any argv[0], for the launch-argv0 test
{ package, pkgs }:
package {
  name = "test-launch-argv0";
  version = "1";
  source = ./src;
  dependencies = [ pkgs.test-tz ];
  phases = [
    {
      name = "build";
      run = ''
        mkdir -p $out/bin $out/libexec
        cc hello.c -o $out/bin/hello
        cc exec-as.c -o $out/libexec/exec-as
      '';
    }
  ];
  tests.version = false;
}
