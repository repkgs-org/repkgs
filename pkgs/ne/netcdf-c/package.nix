# netCDF's C library, with netCDF-4 (HDF5) storage. No DAP or byte-range
# remote access: those want curl, and the models read local files
{
  package,
  pkgs,
  platform,
  on,
}:
package {
  name = "netcdf-c";
  # no install prefix compiled in: the default plugin path and the settings text named it
  patches = [
    ./relocatable.patch
  ]
  # NCstat passed its `struct stat` straight to _stat64/_wstat64, another type on mingw
  ++ on (platform.os == "windows") [ ./windows-stat.patch ];
  uses = [ "cmake" ];
  cmake.defs = {
    NETCDF_ENABLE_HDF5 = true;
    NETCDF_ENABLE_DAP = false;
    NETCDF_ENABLE_BYTERANGE = false;
    NETCDF_ENABLE_NCZARR = false;
    NETCDF_ENABLE_PLUGINS = false;
    NETCDF_ENABLE_TESTS = false;
    NETCDF_BUILD_UTILITIES = true;
    NETCDF_ENABLE_DOXYGEN = false;
    BUILD_TESTING = false;
  }
  # 64-bit st_size in `struct stat` on Windows, which windows-stat.patch fills from _stat64
  // on (platform.os == "windows") { CMAKE_C_FLAGS = "-D_FILE_OFFSET_BITS=64"; };
  # the compiler by its store path in nc-config, netcdf.pc, the CMake config and the settings
  # text: a build tool, not something to keep around (nor runnable on another platform)
  phases.after."cmake.install" = [
    {
      name = "no-compiler-path";
      run = ''
        let cc = (which cc | get 0.path)
        for f in [bin/nc-config lib/pkgconfig/netcdf.pc lib/cmake/netCDF/netCDFConfig.cmake lib/libnetcdf.settings] {
          let p = $"($c.out)/($f)"
          open --raw $p | str replace -a $cc "cc" | save -f $p
        }
      '';
    }
  ];
  dependencies = [
    pkgs.hdf5
    pkgs.zlib
  ];
}
