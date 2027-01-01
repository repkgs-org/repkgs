use core.nu *

# configure does not know the msvc ABI and the Visual Studio solution builds its data with nmake:
# what the solution's projects compile (their sources.txt, their defines), linked with clang:
# icuuc, icuin and icuio DLLs with upstream's Windows names, and the data DLL made the way
# makedata.mak does, from the prebuilt icudt*l.dat by the build machine's genccode
export def build []: nothing -> nothing {
  let c = (ctx)
  let major = ($c.spec.version | split row . | first)
  cd $"($c.src)/source"
  let base = [-O2 -DNDEBUG -fms-runtime-lib=dll -DWIN32 -DWIN64 -DWINVER=0x0601 -D_WIN32_WINNT=0x0601
    -D_CRT_SECURE_NO_DEPRECATE -D_HAS_EXCEPTIONS=0 -Icommon -Wno-deprecated-declarations]
  let compile = {|dir: string, flags: list<string>|
    let srcs = (open --raw $"($dir)/sources.txt" | lines | str trim | compact -e)
    $srcs | par-each --threads $c.njobs {|s|
      let std = (if ($s | str ends-with .c) { [-std=c11] } else { [-std=c++17] })
      let o = $"($dir)/($s | path parse | get stem).obj"
      x cc ...$base ...$std ...$flags -c $"($dir)/($s)" -o $o
      $o
    }
  }
  let dll = {|name: string, implib: string, objs: list<string>, libs: list<string>|
    x cc -fms-runtime-lib=dll -shared -o $"($name).dll" ...$objs ...$libs $"-Wl,-implib:($implib).lib"
  }
  mkdir out
  # the data DLL first, as makedata.mak makes it from the prebuilt icudt*l.dat, but through C:
  # the build machine's genccode (buildPkgs.icu) writes it as a C array, which the target's cc
  # compiles, so nothing built here runs here. The DLL has no code, only the exported array
  let dat = (files $"data/in/icudt($major)l.dat" | first)
  let entry = $"icudt($major)"
  x (tool genccode) -e $entry -d out $dat
  x cc -Icommon -c $"out/($entry)l_dat.c" -o $"out/($entry)l_dat.obj"
  do $dll $"out/($entry)" out/icudt [$"out/($entry)l_dat.obj"] [-nostdlib '-Wl,/noentry' -Xlinker $"/export:($entry)_dat,DATA"]
  let uc = (do $compile common [-DU_COMMON_IMPLEMENTATION -DU_ATTRIBUTE_DEPRECATED= -DU_PLATFORM_USES_ONLY_WIN32_API=1])
  do $dll $"out/icuuc($major)" out/icuuc $uc [out/icudt.lib -ladvapi32 -luser32]
  let i18n = (do $compile i18n [-DU_I18N_IMPLEMENTATION -DU_ATTRIBUTE_DEPRECATED= -Ii18n])
  do $dll $"out/icuin($major)" out/icuin $i18n [out/icuuc.lib]
  let io = (do $compile io [-DU_IO_IMPLEMENTATION -Ii18n])
  do $dll $"out/icuio($major)" out/icuio $io [out/icuuc.lib out/icuin.lib]

  let o = $c.out
  mkdir $"($o)/bin" $"($o)/lib/pkgconfig" $"($o)/include/unicode"
  for l in [dt uc in io] { cp $"out/icu($l)($major).dll" $"($o)/bin/"; cp $"out/icu($l).lib" $"($o)/lib/" }
  for d in [common i18n io] { for h in (files $"($d)/unicode/*.h") { cp $h $"($o)/include/unicode/" } }
  # what configure writes, for these library names
  let pc = {|name: string, desc: string, libs: string, requires: string|
    [
      $"prefix=($o | str replace -a '\' '/')" "libdir=${prefix}/lib" "includedir=${prefix}/include" ""
      $"Name: icu-($name)" $"Description: International Components for Unicode: ($desc)" $"Version: ($c.spec.version)"
      $"Requires.private: ($requires)" "Cflags: -I${includedir}" $"Libs: -L${libdir} ($libs)"
    ] | where { $in !~ ': $' } | str join "\n" | save -f $"($o)/lib/pkgconfig/icu-($name).pc"
  }
  do $pc uc "Common and Data libraries" "-licuuc -licudt" ""
  do $pc i18n "Internationalization library" "-licuin" "icu-uc"
  do $pc io "Stream and I/O Library" "-licuio" "icu-i18n"
}
