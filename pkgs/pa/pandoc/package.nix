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
      local html = b.output {
        { `{b.out}/bin/pandoc`, "-t", "html" },
        env = { pandoc_datadir = "/nonexistent" },
        input = "# a",
      }
      assert(strings.has(html, '<h1 id="a">a</h1>'), `pandoc: wrong html: {html}`)
      local filter = b.cwd / "upper.lua"
      filter:write "function Str(s) return pandoc.Str(s.text:upper()) end"
      local lua = b.output {
        { `{b.out}/bin/pandoc`, "-L", filter, "-t", "html" },
        env = { pandoc_datadir = "/nonexistent" },
        input = "abc",
      }
      assert(strings.has(lua, "<p>ABC</p>"), `pandoc: the Lua filter did not run: {lua}`)
    '';
  };
}
