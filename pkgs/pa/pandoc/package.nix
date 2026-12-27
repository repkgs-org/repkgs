# pandoc-cli from hackage: the executable package, pandoc the library comes from the version set
{ package }:
package {
  name = "pandoc";
  uses = [ "cabal" ];
  cabal.exes = [ "pandoc" ];
  # the library otherwise reads its data files from the cabal store of the build
  cabal.project = ''
    package pandoc
      flags: +embed_data_files
  '';
  # pandoc_datadir: the cabal store still exists here, so point the library away from it
  phases.after."cabal.install" = {
    name = "test";
    run = ''
      let html = (with-env {pandoc_datadir: /nonexistent} { "# a" | ^$"($c.out)/bin/pandoc" -t html | collect })
      if $html !~ '<h1 id="a">a</h1>' { error make {msg: $"pandoc: wrong html: ($html)"} }
    '';
  };
}
