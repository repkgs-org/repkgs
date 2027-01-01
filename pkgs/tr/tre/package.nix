# also stands in for libgnurx/libregex on windows: <regex.h> and -lregex/-lgnurx over TRE's POSIX API
{
  package,
  platform,
  toolchain,
  on,
}:
package {
  name = "tre";
  uses = [ "autotools" ];
  patches = [
    ./upstream-llp64-align.patch
    ./upstream-mingw-wchar.patch
  ];
  autotools.flags = [
    "--disable-agrep"
    "--enable-static"
  ];
  # wretest hardcodes en_US.ISO-8859-1, our glibc only carries C.UTF-8
  phases.before."autotools.test" = on (platform.libc == "glibc" && !platform.cross) [
    {
      name = "latin1-locale";
      run = ''
        local locale = (b.cwd / "locale"):mkdir()
        -- glibc's own tools keep the build-time interpreter path (pkgs/gl/glibc runs them the same way)
        b.run {
          [[
            ${toolchain.sysroot}/lib/${platform.interp} --library-path ${toolchain.sysroot}/lib
              ${toolchain.sysroot}/bin/localedef
              --no-archive -i en_US -f ISO-8859-1 ./locale/en_US.ISO-8859-1
          ]],
          env = { I18NPATH = "${toolchain.sysroot}/share/i18n" },
        }
        b.env.LOCPATH = locale.text
      '';
    }
  ];
  # mingw has no regex(3). Like MSYS2's libsystre: the POSIX names as real symbols forwarding to
  # tre_*, so `AC_CHECK_LIB(gnurx, regexec)` links, and a top-level regex.h
  phases.after."autotools.install" = on (platform.os == "windows") [
    {
      name = "system-regex";
      run = ''
        (b.out / "include/regex.h"):write("#include <tre/regex.h>\n")
        b.run { "cc -O2 -I?/include -c ${./systre.c} -o systre.o", b.out }
        -- -lregex / -lgnurx: the four POSIX symbols plus all of libtre in one archive
        local lib = b.out / "lib"
        for _, name in { "regex", "gnurx" } do
          local archive = lib / `lib{name}.a`;
          (lib / "libtre.a"):copy(archive)
          b.run { "llvm-ar q ? systre.o", archive }
        end
      '';
    }
  ];
}
