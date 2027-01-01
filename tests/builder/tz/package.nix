{ package }:
package {
  name = "test-tz";
  version = "1";
  source = ./src;
  phases = [
    {
      name = "build";
      run = ''
        b.run { "cc tz.c -o ?/tz", (b.out / "bin"):mkdir() }
      '';
    }
  ];
}
