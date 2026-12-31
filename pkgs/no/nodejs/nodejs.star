load("core.star", "tool")

_SHARED = ["zlib", "openssl", "zstd", "brotli", "libuv", "nghttp2", "cares", "sqlite"]

# configure.py, not autoconf. Cross: code generators like mksnapshot are built for the target and
# run under qemu (--emulator, --no-cross-compiling). --cross-compiling would add gyp's host
# toolset, which generates a broken ninja file (two rules for js_protocol.stamp)
def configure(c):
    p = c.platform
    toolset = ["--no-cross-compiling", "--emulator=" + " ".join(p.emulator)] if p.emulator else ["--cross-compiling"]
    cross = ["--dest-cpu=" + p.names["gyp"], "--dest-os=" + p.osNames["gyp"]] + toolset if p.cross else []

    # any JS under qemu-loongarch64 faults on a pointer with bits 40..63 set (V8 JIT or TCG bug), so
    # node_mksnapshot cannot run there. The snapshot only saves startup time
    snapshot = ["--without-node-snapshot"] if p.cpu == "loongarch64" else []
    flags = ["--shared-" + s for s in _SHARED] + ["--with-intl=small-icu", "--without-corepack"] + cross + snapshot

    # the full path, as in python.star: configure.py gives sys.executable to gyp
    sh("$py configure.py --prefix=/ --ninja $flags", py = tool("python3"))

def build(c):
    sh("ninja -C out/Release -j$n", n = c.njobs)

def install(c):
    sh('$py tools/install.py install --dest-dir "" --prefix $out_dir --build-dir out/Release', py = tool("python3"), out_dir = c.out)
