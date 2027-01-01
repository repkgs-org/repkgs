#!/bin/sh
# Builds a static musl, compiler-rt's builtins and libc++, with a bin/cc and bin/c++ that use them. The seed has
# a clang but no libc, and the real recipes need luau-host, which is built with this. Only luau-host and curl
# link it, so everything here is minimal. bootstrap/default.nix sets the lower case variables
# shellcheck disable=SC2154
# shellcheck source=bootstrap/compile.sh
. "$compile"

clang="$seed/bin/clang --target=$target $flags"
rt=$out/lib/clang
mkdir -p "$out/bin" "$out/lib" "$rt/lib/$target"
cp -r "$(clang --print-resource-dir)/include" "$rt/include"
chmod -R u+w "$rt"
ln -s . "$out/usr" # clang looks for libc++ in usr/include

unpack "$musl" musl
(
  cd musl
  CC=$clang AR=llvm-ar RANLIB=llvm-ranlib sh ./configure --prefix="$out" --syslibdir="$out/lib" --target="$target" --disable-shared
  make -j "$jobs" SHELL="$seed/bin/sh"
  make install SHELL="$seed/bin/sh"
) >musl.log 2>&1 || { tail -n 50 musl.log; exit 1; }

unpack "$llvm" llvm '*/compiler-rt/lib/builtins' '*/third-party/siphash' '*/libcxx/include' '*/libcxx/src' '*/libcxx/vendor' \
  '*/libcxxabi/include' '*/libcxxabi/src' '*/libunwind/include' '*/libunwind/src' \
  '*/libc/shared' '*/libc/src/__support' '*/libc/include' '*/libc/hdr'
cd llvm

# Out-of-line atomics (@lse) are only useful for programs that also run on old cpus
outline=
case $target in aarch64*) outline=-mno-outline-atomics ;; esac
c="$clang --sysroot=$out -resource-dir=$rt -O2 -w -DNDEBUG"
b=compiler-rt/lib/builtins
builtins="$rt/lib/$target/libclang_rt.builtins.a"
# shellcheck disable=SC2086
grep -v '^@lse' "$list" | sed "s|^|$b/|" |
  compile "$c" "$builtins" $outline -std=gnu11 -ffreestanding -fno-builtin -fomit-frame-pointer -DVISIBILITY_HIDDEN \
    $rtflags -I$b -Ithird-party/siphash/include
for n in crtbegin crtend; do
  $c -std=gnu11 -DCRT_HAS_INITFINI_ARRAY -DEH_USE_FRAME_REGISTRY -c $b/$n.c -o "$rt/lib/$target/clang_rt.$n.o"
done

# The only definitions that libc++ needs from the Linux headers, whose install would need a libc
mkdir -p stub/linux
echo '#define FUTEX_WAIT_PRIVATE 128
#define FUTEX_WAKE_PRIVATE 129' >stub/linux/futex.h

v1=$out/include/c++/v1
mkdir -p "$v1"
cp -r libcxx/include/. "$v1"
rm "$v1/CMakeLists.txt" "$v1/__config_site.in"
cp libcxx/vendor/llvm/default_assertion_handler.in "$v1/__assertion_handler"
cp libcxxabi/include/cxxabi.h libcxxabi/include/__cxxabi_config.h "$out/include"
cp libunwind/include/*.h "$out/include"
sed -e s/@musl@/1/ -e s/@tzdb@/0/ "$config_site" >"$v1/__config_site"

# libc++.a includes libc++abi and libunwind, so -lc++ is enough. Of the flags in runtimes.luau, only the ones
# that matter for a static library are repeated here
common="-nostdinc++ -funwind-tables -ffunction-sections -fdata-sections -Ilibcxxabi/include -Ilibunwind/include"
cxx="-std=c++26 -isystem $v1 -D_LIBCPP_BUILDING_LIBRARY -DLIBCXX_BUILDING_LIBCXXABI -Ilibcxx/src -Ilibc -Istub"
# shellcheck disable=SC2086
{
  printf '%s\n' libunwind/src/*.c libunwind/src/*.S |
    compile "$c" "$out/lib/libunwind-c.a" $common -D_LIBUNWIND_IS_NATIVE_ONLY
  printf '%s\n' libunwind/src/*.cpp | grep -v AIX |
    compile "$c" "$out/lib/libunwind-cxx.a" $common -std=c++17 -isystem "$v1" -D_LIBUNWIND_IS_NATIVE_ONLY -fno-exceptions -fno-rtti
  printf '%s\n' libcxxabi/src/*.cpp | grep -v cxa_noexception |
    compile "$c" "$out/lib/libc++abi.a" $common $cxx -D_LIBCXXABI_BUILDING_LIBRARY
  printf '%s\n' libcxx/src/*.cpp libcxx/src/filesystem/*.cpp libcxx/src/ryu/*.cpp |
    grep -v -e /new.cpp -e /int128_builtins.cpp -e /time_zone -e /tzdb |
    compile "$c" "$out/lib/libc++only.a" $common $cxx -DLIBC_NAMESPACE=__llvm_libc_common_utils -faligned-allocation
}
cd "$out/lib"
for l in unwind-c unwind-cxx c++abi c++only; do echo "addlib lib$l.a"; done |
  { echo "create libc++.a"; cat; echo save; echo end; } | llvm-ar -M
rm libunwind-c.a libunwind-cxx.a libc++abi.a libc++only.a

# 8 MB, because threads in musl otherwise get 128 kB
driver="--sysroot=$out -resource-dir=$rt $outline -rtlib=compiler-rt -unwindlib=none -static -fuse-ld=lld -Wl,-z,stack-size=8388608"
for n in cc c++; do
  tool=clang
  [ $n = cc ] || tool='clang++ -stdlib=libc++'
  echo "#!/bin/sh
exec $seed/bin/$tool --target=$target $flags --start-no-unused-arguments $driver --end-no-unused-arguments \"\$@\"" >"$out/bin/$n"
  chmod +x "$out/bin/$n"
done

cd "$top"
echo '#include <iostream>
int main() { try { throw 1; } catch (int i) { std::cout << "static c++ ok" << std::endl; } }' >t.cc
"$out/bin/c++" t.cc -o t
./t
