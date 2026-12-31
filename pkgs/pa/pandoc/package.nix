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
      html=$(echo "# a" | pandoc_datadir=/nonexistent $out/bin/pandoc -t html)
      echo $html
      case $html in *'<h1 id="a">a</h1>'*) ;; *) false ;; esac
      echo 'function Str(s) return pandoc.Str(s.text:upper()) end' >upper.lua
      lua=$(echo abc | pandoc_datadir=/nonexistent $out/bin/pandoc -L upper.lua -t html)
      echo $lua
      case $lua in *'<p>ABC</p>'*) ;; *) false ;; esac
    '';
  };
}
