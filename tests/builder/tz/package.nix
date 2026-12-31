{ package }:
package {
  name = "test-tz";
  version = "1";
  source = ./src;
  phases = [
    {
      name = "build";
      run = ''
        mkdir -p $out/bin
        cc tz.c -o $out/bin/tz
      '';
    }
  ];
}
