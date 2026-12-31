# The `cc` package for one platform: the jig binary (built once for the build machine by
# pkgs/ji/jig/bootstrap.star, copied here so /proc/self/exe finds this etc/jig.json), the conf naming
# $sysroot and crt_interp.o. From here on packages just say `cc` / `c++`.
load("../../../bootstrap/lib.star", "cc_fact", "ccflags", "note", "target", "target_profile")

# absolute: `cc` must work with an empty PATH, and `clang` on PATH is the cache shim
def _llvm_bin(name):
    return "%s/bin/%s" % (getenv("llvm"), name)

def _lld():
    return _llvm_bin(target_profile().lld)

# What jig prepends for `cc` (flags) and additionally for `c++` (cxxflags). An SDK states its
# own in etc/cc/{flags,cxxflags} (bootstrap/lib.star cc_facts, merged into the sysroot), SYSROOT
# and LLD standing for the final paths. A libc we built gets the ELF default: --sysroot, our
# compiler-rt, libunwind and libc++
def _driver_flags(sysroot):
    given = cc_fact(sysroot, "flags")
    if given == None:
        return ccflags(unwindlib = None) + ["-unwindlib=libunwind", "--ld-path=" + _lld()], ["-stdlib=libc++"]
    fill = lambda words: [w.replace("SYSROOT", sysroot).replace("LLD", _lld()) for w in words]
    return target() + fill(given), fill(cc_fact(sysroot, "cxxflags") or [])

# The ELF link policy's parts: crt_interp.o (interp relative to the binary) and the same code as a
# flat blob for `formatelf --set-entry-stub` (builder/implant.star). Returns the conf keys naming them.
def _elf_policy(out, sysroot):
    # compile from cwd: the STT_FILE symbol would otherwise record a store path
    cp(getenv("crt_interp"), "crt_interp.c")
    flags = target() + ["-O2", "-fPIE", "-ffreestanding", "-nostdlib", "-nostdinc", "-fno-builtin", "-fno-stack-protector", "-fno-asynchronous-unwind-tables"]
    sh("clang $flags -c crt_interp.c -o $out/lib/crt_interp.o")
    sh("clang $flags -DRELOC_STUB -fno-jump-tables -fvisibility=hidden -c crt_interp.c -o reloc_stub.o")
    write("stub.ld", "\n".join([
        "SECTIONS {",
        "  . = 0;",
        "  .text : { KEEP(*(.text.header)) *(.text.entry) *(.text .text.* .rodata .rodata.*) }",
        "  /DISCARD/ : { *(.dynsym .dynstr .hash .gnu.hash .dynamic .interp .comment .note.* .eh_frame*) }",
        "}",
    ]))
    sh("$lld -pie --no-dynamic-linker -e __reloc_start -T stub.ld reloc_stub.o -o reloc_stub.elf", lld = _lld())
    sh("llvm-objcopy -O binary -j .text reloc_stub.elf $out/lib/reloc_stub.bin")
    return {"libc": sysroot, "interp": getenv("interp"), "crt": out + "/lib/crt_interp.o", "runtimes": sysroot + "/lib"}

# hello.c and hello.cc through the finished wrapper. Run only when the target is the build machine
def _smoke_test(out):
    exe = target_profile().exe
    write("hello.c", '#include <stdio.h>\nint main(void) { puts("cc ok"); }\n')
    write("hello.cc", '#include <print>\nint main() { std::println("c++ ok"); }\n')
    sh("$out/bin/cc hello.c -o hello$exe")
    sh("$out/bin/c++ -std=c++23 hello.cc -o hello++$exe")
    if getenv("system") == getenv("cpu") + "-linux" and getenv("os") == "linux":
        note("hello", sh_out("./hello") + ", " + sh_out("./hello++"))

def _script(file, text):
    write(file, "#!/bin/sh\nexec %s \"$@\"\n" % text)
    chmod("+x", file)

def main():
    out = getenv("out")
    sysroot = getenv("sysroot")
    for d in ["bin", "lib", "etc", "include"]:
        mkdir(out + "/" + d)
    cd(getenv("NIX_BUILD_TOP"))

    # bin/: jig under every name a build system may call. No `clang` alias: that name keeps meaning
    # the raw seed compiler, which bootstrap recipes drive themselves
    cp(getenv("prebuilt") + "/bin/jig", out + "/bin/jig")
    for n in ["cc", "c++", "gcc", "g++", "reloc-fixup", "gocacheprog", "rustcwrap"]:
        sh("ln -s jig $out/bin/$n")

    # lld picks its personality from argv[0], and "ld" means ELF: spell the target out where it differs
    p = target_profile()
    if p.ldFlavor:
        _script(out + "/bin/ld", "%s -flavor %s" % (_llvm_bin("lld"), p.ldFlavor))
    elif p.ldEmulation:
        _script(out + "/bin/ld", "%s -m %s" % (_lld(), p.ldEmulation))
    else:
        ln("-s", _lld(), out + "/bin/ld")

    # binutils that mingw build files call unprefixed and that need the target spelled out
    if p.bfd:
        _script(out + "/bin/windres", "%s --target=%s --preprocessor-arg=--sysroot=%s" % (_llvm_bin("llvm-windres"), p.bfd, sysroot))
        _script(out + "/bin/dlltool", "%s -m %s" % (_llvm_bin("llvm-dlltool"), p.dlltoolMachine))

    # CC_FOR_BUILD when cross: jig locates its conf via /proc/self/exe, so symlinks to the native cc suffice
    if getenv("native", None):
        for n in ["cc", "c++"]:
            sh("ln -s $native/bin/$n $out/bin/$n-build", native = getenv("native"))

    # etc/roots: store dirs a depfile can name (sysroot members, clang's resource headers). builder/env.star
    # hands them to the content-identity compile cache as JIG_STORE_ROOTS
    members = read(sysroot + "/roots").strip() if exists(sysroot + "/roots") else ""
    write(out + "/etc/roots", "%s %s %s\n" % (sysroot, getenv("llvm"), members))

    # reloc.h: compiled-in dirs relative to the binary, reloc_self.h its per-OS half
    for name, to in [("reloc.h", "reloc.h"), ("reloc_self_%s.h" % getenv("os"), "reloc_self.h")]:
        sh("cp $reloc/$name $out/include/$to", reloc = getenv("reloc"))

    # etc/jig.json (pkgs/ji/jig/src/driver.h)
    flags, cxxflags = _driver_flags(sysroot)

    # -B: `cc -print-prog-name=ld` (libtool's with_gnu_ld probe) answers bin/ld, the target's lld
    # flavour, not the ELF ld.lld beside our clang
    conf = {
        "cc": _llvm_bin("clang"),
        "binfmt": getenv("binfmt"),
        "flags": ["-B%s/bin" % out, "-isystem%s/include" % out] + flags,
        "cxxflags": cxxflags,
        "prefix-map": [sysroot + "=/sysroot", out + "=/cc"],
    }
    if getenv("binfmt") == "elf":
        conf.update(_elf_policy(out, sysroot))
    write(out + "/etc/jig.json", to_json(conf, indent = 2))

    _smoke_test(out)
