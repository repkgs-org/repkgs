{ package, pkgs }:
package {
  name = "test-cc";
  version = "1";
  source = ./src;
  phases = [
    {
      name = "build";
      run = ''
        mkdir -p $out/bin $out/lib
        cc -shared -fPIC lib.c -o $out/lib/libhello.so
        cc -c lib.c -o lib.o
        llvm-ar rc $out/lib/libhello.a lib.o
        cc main.c -L$out/lib -lhello -o $out/bin/hello
        # what a wheel or bindist ships: DWARF, a build-id, no package note of ours
        cc -shared -fPIC -Wl,--package-metadata= lib.c -o $out/lib/upstream.so
        ln -s $out/lib/libhello.so $out/lib/libabs.so
        touch $out/lib/libhello.la
        # a finished library copied from a dependency (rust-std does that): RUNPATH already $ORIGIN-relative
        zlib=$(core.dep_root zlib "copy a finished library")
        cp $zlib/lib/libz.so.*.* $out/lib/libcopied.so
      '';
    }
  ];
  dependencies = [ pkgs.zlib ];
  install."share/" = [ "data" ];
  tests.version = "hello";
}
