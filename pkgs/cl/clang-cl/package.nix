# bin/clang-cl: the toolchain's clang behind the cl.exe command line, for build systems that want
# an MSVC-style compiler (nmake makefiles, gbuild's Windows half, CMake projects that test MSVC).
# It is jig (pkgs/ji/jig) under cl's name, so `/c` compiles are cached as `cc`'s are: the build
# machine's jig, from the native cc, with an etc/jig.json of its own naming llvm's clang in cl
# driver mode and the toolchain's driver flags respelled for the cl driver. bin/cl is the same.
# bin/lld-link: the linker with the library dirs clang-cl would pass, as links are not cached on
# COFF (lld-link has no dependency file to learn inputs from).
#
# Meant to work from any build machine: tool names carry `.exe` only when the build machine is
# Windows, and the smoke test runs what it built only there.
{
  package,
  toolchain,
  platform,
}:
let
  buildWindows = builtins.match ".*-windows" platform.system != null;
  exe = if buildWindows then ".exe" else "";
  # the cross toolchain's jig is the build machine's, in the native cc
  native = toolchain.native or toolchain;
  # clang, not a clang-cl link: that is not kept in every llvm, and --driver-mode=cl is the same
  clang = "${toolchain.llvm}/bin/clang${exe}";
  lldLink = "${toolchain.llvm}/bin/lld-link${exe}";
  # windows wants forward slashes in a C string literal
  slashed = p: builtins.replaceStrings [ "\\" ] [ "/" ] p;
in
package {
  name = "clang-cl";
  version = "1";
  source = ./.;
  platforms.abi = [ "msvc" ];
  phases = [
    {
      name = "build";
      run =
        # The toolchain's GNU driver flags: from its etc/jig.json, or the etc/cc.cfg of a cc
        # without jig. Then what cl's driver calls them. -no-canonical-prefixes on clang-cl's
        # command line too, as in the cc. -B and the runtime choices are the GNU driver's
        ''
          let out = $c.out
          mkdir $"($out)/bin" $"($out)/etc"
          let gnu = (if ('${toolchain}/etc/jig.json' | path exists) {
            open '${toolchain}/etc/jig.json' | get flags
          } else {
            open --raw '${toolchain}/etc/cc.cfg' | lines | where { $in != "" }
          })
          let rename = {
            "-Xmicrosoft-visualc-tools-root": "/vctoolsdir"
            "-Xmicrosoft-windows-sdk-root": "/winsdkdir"
            "-Xmicrosoft-windows-sdk-version": "/winsdkversion"
            "-ivfsoverlay": "-vfsoverlay"
          }
          let cfg = ($gnu
            | where { $in !~ '^-(rtlib|unwindlib)=' and $in !~ '^-B' and $in != "-no-canonical-prefixes" }
            | each {|f| if ($f | str starts-with "-isystem") { $"/imsvc($f | str substring 8..)" } else { $rename | get -o $f | default $f } })
        ''
        # jig's conf (pkgs/ji/jig/src/driver.h). The prefix maps are cc.nu's: the sysroot and its
        # members, whose headers land in __FILE__ and debug info by their store paths
        + ''
          let roots = (open --raw '${toolchain}/etc/roots' | str trim | split row " " | compact -e)
          let sysroot = ($roots | first)
          let members = ($roots | skip 2)
          {
            cc: '${clang}'
            binfmt: coff
            flags: ([--driver-mode=cl -no-canonical-prefixes] ++ $cfg)
            prefix-map: ([$"($sysroot)=/sysroot"] ++ ($members | each {|m| $"($m)=/sysroot/($m | path basename | str substring 33..)" }))
          } | save $"($out)/etc/jig.json"
        ''
        # jig under both names: copies, as jig finds its conf from its own path (and a symlink
        # needs a privilege on windows). cl for midl, which runs the C preprocessor by that name
        + ''
          cp '${native}/bin/jig${exe}' $"($out)/bin/clang-cl${exe}"
          cp $"($out)/bin/clang-cl${exe}" $"($out)/bin/cl${exe}"
        ''
        # lld-link with the runtime's and the SDK's library dirs, for build systems that link by
        # calling the linker itself (CMake's MSVC rules), where clang-cl would have named them
        + ''
          let after = {|k| $cfg | get (($cfg | enumerate | where item == $k | get 0.index) + 1) }
          let crt = (do $after /vctoolsdir); let sdk = (do $after /winsdkdir); let v = (do $after /winsdkversion)
          let arch = ({x86_64: x64, aarch64: arm64} | get $c.platform.cpu)
          let libpaths = ([$"($crt)/lib/($arch)" $"($sdk)/lib/($v)/um/($arch)" $"($sdk)/lib/($v)/ucrt/($arch)"]
            | each { $"\"/libpath:($in)\"" } | str join " ")
        ''
        # a Windows build machine has no sh to run a script: a compiled shim there (cc-shim.c,
        # which its cc brings), a script everywhere else
        + (
          if buildWindows then
            ''
              (x cc -O2 $"-DTOOL=\"${slashed lldLink}\"" $"-DARGS=\"($libpaths | str replace -a '"' '\"')\""
                '${toolchain.shim}' -o $"($out)/bin/lld-link.exe")
            ''
          else
            ''
              $"#!/bin/sh\nexec '${lldLink}' ($libpaths) \"$@\"\n" | save $"($out)/bin/lld-link"
              chmod +x $"($out)/bin/lld-link"
            ''
        )
        # smoke test: C and C++ with the STL, linked by clang-cl and by lld-link, and a compile
        # twice, the second a cache hit when jigd runs
        + ''
          "#include <stdio.h>\nint main(void) { puts(\"clang-cl ok\"); }\n" | save -f hello.c
          "#include <string>\n#include <iostream>\nint main() { std::cout << std::string(\"clang-cl++ ok\") << std::endl; }\n" | save -f hello.cpp
          x $"($out)/bin/clang-cl${exe}" /nologo /O2 /MD hello.c /Fe:hello.exe
          x $"($out)/bin/clang-cl${exe}" /nologo /EHsc /MD hello.cpp /Fe:hello++.exe
          x $"($out)/bin/clang-cl${exe}" /nologo /O2 /MD /c hello.c /Fo:hello.obj
          x $"($out)/bin/clang-cl${exe}" /nologo /O2 /MD /c hello.c /Fo:hello.obj /showIncludes
          x $"($out)/bin/lld-link${exe}" /nologo hello.obj /out:hello-linked.exe
        ''
        # and what they built, where the build machine can run it
        + (
          if buildWindows then
            ''
              x ./hello-linked.exe
              x ./hello.exe
              x ./hello++.exe
            ''
          else
            ""
        );
    }
  ];
  exports = false;
}
