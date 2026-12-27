# Cartographic projections. No network grids (curl).
# proj.db is generated with the sqlite3 program at build time
{
  package,
  pkgs,
  buildPkgs,
}:
package {
  name = "proj";
  # PROJ finds its data from its own library's path, which a RUNPATH entry ending in a slash
  # gives as lib//libproj.so: one directory too few was stripped (seen from GDAL)
  patches = [ ./dladdr-double-slash.patch ];
  uses = [ "cmake" ];
  cmake.defs = {
    ENABLE_CURL = false;
    ENABLE_TIFF = true;
    BUILD_TESTING = false;
    BUILD_APPS = true;
    BUILD_PROJSYNC = false; # downloads grids, so needs curl
    # PROJ finds ../share/proj next to its own library (dladdr, GetModuleFileNameW): no
    # install prefix compiled in
    EMBED_PROJ_DATA_PATH = false;
  };
  # no tool has --version: `proj` alone prints "Rel. <version>" but exits 1
  tests.version = false;
  dependencies = [
    pkgs.sqlite
    pkgs.libtiff
  ];
  buildDependencies = [ buildPkgs.sqlite ];
}
