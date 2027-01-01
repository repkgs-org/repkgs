# bin/hello behind a launcher, and libexec/exec-as, which runs a file with any argv[0]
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
        local bin, libexec = (b.out / "bin"):mkdir(), (b.out / "libexec"):mkdir()
        b.run { "cc hello.c -o ?/hello", bin }
        b.run { "cc exec-as.c -o ?/exec-as", libexec }
      '';
    }
  ];
  tests.version = false;
}
