# pandoc-cli from hackage: the executable package, pandoc the library comes from the version set
{ package }:
package {
  name = "pandoc";
  uses = [ "cabal" ];
  cabal.exes = [ "pandoc" ];
  # embed_data_files: the library otherwise reads its data files from the cabal store of the build.
  # lua: an automatic flag, the solver turns it off without a message when the versions do not fit
  cabal.project = ''
    package pandoc
      flags: +embed_data_files
    package pandoc-cli
      flags: +lua
  '';
  # pandoc_datadir: the cabal store still exists here, so point the library away from it
  phases.after."cabal.install" = {
    name = "test";
    run = ''
      let html = (with-env {pandoc_datadir: /nonexistent} { "# a" | ^$"($c.out)/bin/pandoc" -t html | collect })
      if $html !~ '<h1 id="a">a</h1>' { error make {msg: $"pandoc: wrong html: ($html)"} }
      "function Str(s) return pandoc.Str(s.text:upper()) end" | save upper.lua
      let lua = (with-env {pandoc_datadir: /nonexistent} { "abc" | ^$"($c.out)/bin/pandoc" -L upper.lua -t html | collect })
      if $lua !~ '<p>ABC</p>' { error make {msg: $"pandoc: the Lua filter did not run: ($lua)"} }
    '';
  };
}
