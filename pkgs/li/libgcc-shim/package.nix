# lib/libgcc_s.so.1 with the GCC_* symbol versions upstream-built binaries link, backed by our
# libunwind. Only `prebuilt` packages need it, our libc loads libunwind.so.1 directly.
{ package, toolchain }:
package {
  name = "libgcc-shim";
  version = "1";
  source = ./src;
  platforms.os = [ "linux" ];
  phases = [
    {
      name = "build";
      run = ''
        b.run {
          [[
            cc -shared -O2 -o ?/libgcc_s.so.1 ?/gcc_s.c
              -Wl,--version-script=?/gcc_s.ver -Wl,-soname,libgcc_s.so.1
              -Wl,--whole-archive ${toolchain.sysroot}/lib/libunwind.a -Wl,--no-whole-archive -nostdlib++
          ]],
          (b.out / "lib"):mkdir(),
          b.src,
          b.src,
        }
      '';
    }
  ];
  exports.libs = [ ];
}
