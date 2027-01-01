{
  package,
  buildPkgs,
  platform,
  on,
}:
package {
  name = "ncurses";
  uses = [ "autotools" ];
  # default terminfo dir relative to libtinfo. A terminfo entry cannot name a file relative to
  # itself, so the few with init files keep upstream's /usr/share/tabset
  patches = [ ./relocatable.patch ];
  # cross: the terminfo database is compiled by a tic that runs on the build machine
  buildDependencies = on platform.cross [ buildPkgs.ncurses ];
  # widec with the classic names as linker scripts, libtinfo split out (what ghc bindists NEED),
  # terminfo searched relative to nothing store-bound: $TERMINFO_DIRS and the usual system paths
  autotools.flags = [
    "--with-shared"
    "--without-debug"
    "--without-ada"
    "--enable-widec"
    "--with-versioned-syms"
    "--enable-pc-files"
    "--disable-stripping"
    "--with-terminfo-dirs=/etc/terminfo:/lib/terminfo:/usr/share/terminfo"
    "--with-manpage-format=normal"
  ]
  # the win32 terminal driver cannot live in a separate libtinfo
  ++ on (platform.os != "windows") [ "--with-termlib" ]
  ++ on (platform.os == "windows") [
    "--enable-term-driver"
    "--enable-sp-funcs"
  ]
  ++ on platform.cross [
    "--with-tic-path=${buildPkgs.ncurses}/bin/tic"
    "--with-infocmp-path=${buildPkgs.ncurses}/bin/infocmp"
  ];
  phases.before."autotools.configure" = [
    {
      name = "configure-env";
      run = ''
        -- configure derives the .pc dir from pkg-config's search path otherwise
        b.env.PKG_CONFIG_LIBDIR = `{b.out}/lib/pkgconfig`
        b.env.BUILD_CC = b.env.CC_FOR_BUILD -- cross: it guesses gcc
      '';
    }
  ];
  phases.after."autotools.install" = [
    {
      name = "compat-links";
      run = ''
        local names = require("@builder/names")
        local lib, p = b.out / "lib", b.platform
        -- -lncurses, -ltinfo etc. resolve to the wide variants
        for _, l in { "ncurses", "form", "panel", "menu", if p.os == "windows" then nil else "tinfo" } do
          (lib / names.linklib(p, l)):link(names.linklib(p, `{l}w`))
          if p.binfmt ~= "coff" then
            (lib / names.shlib(p, l, "6")):link(names.shlib(p, `{l}w`, "6"))
          end
          (lib / `pkgconfig/{l}.pc`):link(`{l}w.pc`)
        end
        -- a #!$SHELL script duplicating the .pc files
        (b.out / "bin/ncursesw6-config"):remove()
      '';
    }
  ];
  tests.run = false; # interactive
  bin = [
    "tic"
    "tput"
    "infocmp"
  ];
  tests.version = "-V";
}
