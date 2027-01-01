{ package, pkgs }:
package {
  name = "test-cc";
  version = "1";
  source = ./src;
  phases = [
    {
      name = "build";
      run = ''
        local bin, lib = (b.out / "bin"):mkdir(), (b.out / "lib"):mkdir()
        local shared = lib / "libhello.so"
        b.run { "cc -shared -fPIC lib.c -o ?", shared }
        b.run "cc -c lib.c -o lib.o"
        b.run { "llvm-ar rc ?/libhello.a lib.o", lib }
        b.run { "cc main.c -L? -lhello -o ?/hello", lib, bin }
        -- Like a file from an upstream wheel or bindist: DWARF and a build-id, but no package note
        b.run { "cc -shared -fPIC -Wl,--package-metadata= lib.c -o ?/upstream.so", lib }
        local absolute, archive = lib / "libabs.so", lib / "libhello.la"
        absolute:link(shared)
        archive:write("")
        -- rust-std copies finished libraries like this. Their RUNPATH is already relative to $ORIGIN
        local zlib = core.dep_root(b, "zlib", "copy a finished library")
        zlib:glob("lib/libz.so.*.*")[1]:copy(lib / "libcopied.so")
      '';
    }
  ];
  dependencies = [ pkgs.zlib ];
  install."share/" = [ "data" ];
  tests.version = "hello";
}
