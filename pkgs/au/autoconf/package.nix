{
  package,
  pkgs,
  buildPkgs,
}:
package {
  name = "autoconf";
  uses = [ "autotools" ];
  patches = [ ./relocatable.patch ];
  phases.before."autotools.configure" = [
    {
      name = "man-uptodate"; # no help2man
      run = ''b.run { "touch ?", b.src:glob("man/*.1") }'';
    }
  ];
  buildDependencies = [
    buildPkgs.m4
    buildPkgs.perl
  ];
  # autoconf, autom4te… are perl and sh scripts that exec m4. configure records whichever it finds
  # on PATH, the build machine's when cross: name the target's after install
  dependencies = [
    pkgs.m4
    pkgs.perl
    pkgs.bash
  ];
  phases.after."autotools.install" = [
    {
      name = "retarget";
      run = ''
        for _, f in b.out:glob("bin/*") do
          local text = f:read()
          for _, name in w "m4 perl bash" do
            text = strings.replace(text, b.tool(name), core.dep_root(b, name, "the scripts run it") / "bin" / name)
          end
          f:write(text)
        end
      '';
    }
  ];
  # 555/557 pass in 20 min. AS_DIRNAME and AC_FUNC_GETGROUPS probe host behaviour (toybox
  # dirname corner cases, no supplementary groups in the sandbox)
  tests.run = false;
}
