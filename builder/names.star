# File names per platform from nix/platforms.nix `ext` ({exe shared static import} plus binfmt).
# core.star wraps these with the build's platform, exports.star reads other outputs with them.

# shlib(p, "z") -> libz.so | libz.dylib | libz.dll, shlib(p, "z", "1") -> libz.so.1 | libz.1.dylib | libz-1.dll
def shlib(p, name, version = ""):
    v = "" if version == "" else ("-" if p.binfmt == "coff" else ".") + version
    shared = p.ext.shared
    return "lib" + name + (shared + v if p.binfmt == "elf" else v + shared)

def _link_ext(p):
    return getattr(p.ext, "import", None) or p.ext.shared

# what `-l<name>` resolves to: the shared library, or its import library where the platform has those
def linklib(p, name):
    return "lib" + name + _link_ext(p)

# the <name> in lib<name><linkext> for every linkable library under `libdir`
def linkable_libs(p, libdir):
    names = sorted([f.split("/")[-1] for f in glob(libdir + "/lib*") + glob(libdir + "/lib*", dirs = True)])
    return [n[3:].removesuffix(_link_ext(p)) for n in names if n.endswith(_link_ext(p))]

# where shared libraries are installed and found at run time: beside the executables on PE
def shlibdir(p):
    return "bin" if p.binfmt == "coff" else "lib"
