# qemu user-mode emulators only (cross tests: platform.emulator). System emulation, tools, docs off.
{
  package,
  pkgs,
  buildPkgs,
  platform,
}:
package {
  name = "qemu";
  # not riscv64: clang 23.1.1 segfaults compiling target/arm/helper.c for it (LLVM bug)
  platforms.cpu = [
    "x86_64"
    "aarch64"
    "loongarch64"
    "powerpc64le"
  ];
  dependencies = [
    pkgs.glib
    pkgs.zlib
  ];
  buildDependencies = [
    buildPkgs.cpython
    buildPkgs.ninja
  ];
  phases = [
    {
      name = "configure";
      vars = { inherit (platform) cross; };
      run = ''
        # the tooling venv group wants setuptools, wheel and pip to install qemu's own python/
        # package, which only the functional tests use
        sed -E -i '/^"(qemu|setuptools|wheel|pip)" =/d' pythondeps.toml
        cd $build
        # --cross-prefix is what switches configure to a cross build
        export PKG_CONFIG=pkg-config
        flags=()
        if test $cross = true; then
          flags=(--cross-prefix=${platform.gnuTriple}- --host-cc=$CC_FOR_BUILD)
        fi
        $(core.tool sh) $src/configure (
          --prefix=/usr # a template, get_relocated_path() rebases it on the binary
          --disable-download --without-default-features
          --enable-linux-user --disable-system --disable-tools --disable-docs --disable-werror
          --target-list=aarch64-linux-user,loongarch64-linux-user,ppc64le-linux-user,riscv64-linux-user,x86_64-linux-user
          --python=$(core.tool python3)
          $flags
        )
      '';
    }
    {
      name = "build";
      run = "ninja -C $build -j$njobs";
    }
    {
      # through ninja: the meson that configured is qemu's vendored one, not ours
      name = "install";
      run = ''
        DESTDIR=$build/dest ninja -C $build install
        cp -r $build/dest/usr/. $out
      '';
    }
  ];
  remove = [ "share/qemu" ]; # firmware and keymaps for system emulation. --disable-install-blobs also drops the vdso
  tests.run = false;
  bin = [
    "qemu-aarch64"
    "qemu-loongarch64"
    "qemu-ppc64le"
    "qemu-riscv64"
    "qemu-x86_64"
  ];
}
