# Hardening flags by their nixpkgs names. On for every package unless the package
# (`cc.hardening.<name> = false`, `cc.hardening = false`) or the platform says otherwise: ELF-only
# ones are off for PE and Mach-O, nix/platforms.nix `hardening` carries the cpu's verdicts. The
# cpu's own additions (cf-protection, BTI) are not here: they are fixed toolchain flags
# (platforms.nix `march`). env.star turns `enabled_flags` into $PKGS_CC.

FLAGS = {
    "fortify": ["-D_FORTIFY_SOURCE=3"],
    "stackprotector": ["-fstack-protector-strong"],
    "stackclashprotection": ["-fstack-clash-protection"],
    "trivialautovarinit": ["-ftrivial-auto-var-init=zero"],
    "format": ["-Wformat", "-Wformat-security", "-Werror=format-security"],
    "strictoverflow": ["-fwrapv"],
    "strictflexarrays": ["-fstrict-flex-arrays=1"],
    "zerocallusedregs": ["-fzero-call-used-regs=used-gpr"],
    "noplt": ["-fno-plt"],
    "libcxxhardening": ["-D_LIBCPP_HARDENING_MODE=_LIBCPP_HARDENING_MODE_FAST"],
    "relro": ["-Wl,-z,relro"],
    "bindnow": ["-Wl,-z,now"],
    "relr": ["-Wl,-z,pack-relative-relocs"],
    "noexecstack": ["-Wl,-z,noexecstack"],
    "asneeded": ["-Wl,--as-needed"],
}

# which go on the c++ line only, which on the link line. The rest are compile flags
CXX = ["libcxxhardening"]
LINK = ["relro", "bindnow", "relr", "noexecstack", "asneeded"]

# ELF linker and loader features: lld-link and ld64 have no -z, PE and Mach-O no PLT or RELRO
ELF_ONLY = LINK + ["noplt", "stackclashprotection"]

# {cflags cxxflags ldflags} for one package: `platform` from c, `cc` the spec's cc record
def enabled_flags(platform, cc):
    pkg = cc.get("hardening")
    if pkg == False:
        enabled = {}
    else:
        pkg = pkg or {}
        unknown = [n for n in pkg if n not in FLAGS]
        if unknown:
            fail("cc.hardening: unknown %s, known: %s" % (", ".join(unknown), " ".join(FLAGS)))
        enabled = {n: platform.binfmt == "elf" or n not in ELF_ONLY for n in FLAGS} | (platform.hardening or {}) | pkg
    pick = lambda names: [f for n in names if enabled.get(n) == True for f in FLAGS[n]]
    return dict(
        cflags = pick([n for n in FLAGS if n not in CXX + LINK]),
        cxxflags = pick(CXX),
        ldflags = pick(LINK),
    )
