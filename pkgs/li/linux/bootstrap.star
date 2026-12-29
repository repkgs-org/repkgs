# Kernel UAPI headers via the kernel's own `make headers` (needs make, sh, sed and a host cc).
load("../../../bootstrap/lib.star", "ccflags", "copy_tree", "cores", "note", "tool", "unpack")

def main():
    inc = getenv("out") + "/include"
    cd(unpack("linux"))

    # HOSTCC builds unifdef & co. for the build machine: the previous stage's cc, the seed clang in stage0
    hostcc = "cc" if which("cc") else " ".join(["clang"] + ccflags() + ["-static-pie"])
    sh("make -j $n headers ARCH=$arch HOSTCC=$hostcc SHELL=$sh CONFIG_SHELL=$sh", n = cores(), arch = getenv("karch"), sh = tool("sh"))
    copy_tree("usr/include", inc, "**/*.h")  # = `make headers_install` without rsync
    note("linux-headers", "%d headers" % len(glob(inc + "/**/*.h")))
