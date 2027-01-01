{
  package,
  pkgs,
  buildPkgs,
}:
package {
  name = "postgresql";
  uses = [ "meson" ];
  meson.defs = {
    ssl = "openssl";
    zlib = "enabled";
    readline = "enabled";
    icu = "enabled";
    uuid = "e2fs";
    rpath = false;
    # the machine's zoneinfo, as libc reads it (tzdir-etc-zoneinfo.patch adds NixOS's place).
    # The bundled copy would age with the package and needs a zic that cross cannot run
    system_tzdata = "/usr/share/zoneinfo";
  };
  patches = [
    ./tzdir-etc-zoneinfo.patch
    ./launcher-exec-path.patch
  ];
  buildDependencies = [
    buildPkgs.bison
    buildPkgs.flex
    buildPkgs.perl
  ];
  dependencies = [
    pkgs.openssl
    pkgs.zlib
    pkgs.readline
    pkgs.icu
    pkgs.util-linux
  ];
  # The compiled-in directories are only fallbacks: PostgreSQL derives every
  # path from the running executable (port/path.c make_relative_path). A
  # constant prefix keeps the layout it compares against and drops the store
  # path literal.
  phases.before."meson.configure" = [
    {
      name = "constant-paths";
      run = ''(b.src / "src/include/meson.build"):replace(", dir_prefix / dir_", ", '/usr' / dir_")'';
    }
  ];
  # Under PGXS every directory comes from pg_config, prefix itself is only exec_prefix's default.
  # The build's tools (bison, perl, llvm-ar, …) are recorded by store path: as bare names an
  # extension build finds its own on PATH
  phases.after."meson.install" = [
    {
      name = "pgxs-prefix";
      run = ''
        local makefile = b.out / "lib/postgresql/pgxs/src/Makefile.global"
        local top = "$(abspath $(dir $(lastword $(MAKEFILE_LIST)))../../../..)"
        local text = strings.replace(makefile:read(), `prefix := {b.out}`, `prefix := {top}`)
        makefile:write(core.tools_by_name(text))
      '';
    }
  ];
  tests.run = false; # initdb refuses uid 0 in the sandbox. tests/postgresql.nix runs it as another uid
}
