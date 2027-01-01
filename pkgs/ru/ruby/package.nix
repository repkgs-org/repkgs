# CRuby. Cross: configure runs a `baseruby` on the build machine (buildPkgs.ruby); ext/ compile
# through jig like any C. rbconfig.rb records CC etc. as the bare names our cc provides, so gems with
# native extensions build against whatever toolchain is on PATH later (the bundler build system's).
{
  package,
  pkgs,
  buildPkgs,
  platform,
  on,
}:
package {
  name = "ruby";
  uses = [ "autotools" ];
  autotools.flags = [
    "--enable-load-relative" # prefix from libruby's location, rbconfig TOPDIR from rbconfig.rb's
    "--disable-install-doc"
    "--sysconfdir=/etc" # Etc.sysconfdir is the machine's
    "--enable-shared"
    "--with-out-ext=win32,win32ole,readline,gdbm,dbm"
    "--without-git"
    "--without-baseruby"
  ]
  ++ on platform.cross [ "--with-baseruby=ruby" ];
  buildDependencies = on platform.cross [ buildPkgs.ruby ];
  dependencies = [
    pkgs.bash # rbconfig's CONFIG["SHELL"], mkmf runs commands through it
    pkgs.zlib
    pkgs.openssl
    pkgs.libyaml
    pkgs.libffi
  ];
  # rbinstall copies each script's own #! line (libexec/, .bundle/gems/*/exe) under its sh
  # prolog. When cross compiling a build ruby is on PATH, so prepare's shebang rewrite had
  # pointed those lines at it: undo that before install
  phases.before."autotools.install" = on platform.cross [
    {
      name = "script-shebangs";
      run = "core.undo_shebangs(b, b.src)";
    }
  ];
  phases.after."autotools.install" = [
    {
      # rbconfig.rb describes the build machine: configure's bash and clang's InstalledDir line
      name = "rbconfig";
      run = ''
        local shell = core.dep_root(b, "bash", "rbconfig SHELL") / "bin/bash"
        for _, f in b.out:glob("lib/ruby/*/*/rbconfig.rb") do
          local text = string.gsub(f:read(), '(CONFIG%["SHELL"%] = ")[^"]*', `%1{shell}`, 1)
          text = string.gsub(text, '(CONFIG%["CC_VERSION_MESSAGE"%] = "[^"]-)\\nInstalledDir: [^"]*', "%1", 1)
          f:write(text)
        end
      '';
    }
  ];
  tests.run = false; # `make check` is hours; tests.version covers "it starts and finds its stdlib"
  bin = [
    "ruby"
    "gem"
    "bundle"
    "irb"
    "rake"
  ];
}
