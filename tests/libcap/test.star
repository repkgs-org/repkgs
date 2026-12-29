# libcap builds libcap.so and libpsx.so as plain libraries. Its run-able form copies the
# interpreter of a probe program into .interp: an absolute store path of glibc that no relocation
# rewrites in a library, and that names the store in an image that copies the closure elsewhere
load("checks.star", "done", "expect")

def main():
    pkg = getenv("pkg")
    store = pkg.rpartition("/")[0]
    for name in ["libcap.so", "libpsx.so"]:
        file = realpath(pkg + "/lib/" + name)
        headers = sh_out("llvm-readelf --program-headers --wide $file")
        expect(name + " has no interpreter", "INTERP" not in headers)
        expect(name + " names no store directory", store + "/" not in read(file))
    done()
