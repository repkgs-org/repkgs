# docs/design.md §3 launcher as its own store path: bin/<x> symlinks to (ELF) or is a copy of (PE)
# bin/launch. static(-pie) so it has nothing of its own to relocate (no static PIE on powerpc64)
load("../../../bootstrap/lib.star", "note")

def main():
    out = getenv("out")
    jsn = getenv("NIX_BUILD_TOP") + "/json"
    mkdir(jsn)
    mkdir(out + "/bin")
    cp(getenv("json_hpp"), jsn + "/json.hpp")
    windows = getenv("os") == "windows"
    static = "-static" if windows or getenv("cpu") == "powerpc64le" else "-static-pie"
    exe = out + "/bin/launch" + (".exe" if windows else "")
    flags = ["-std=c++23", "-O2", "-Wall", "-Wextra", "-Werror", "-fno-exceptions", "-fno-rtti", static]
    sh("c++ $flags -isystem $jsn -o $exe $src", src = getenv("launch"))
    sh("llvm-strip --strip-all $exe")
    note("launch", "%d bytes" % stat(exe).size)
