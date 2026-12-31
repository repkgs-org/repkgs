# cmake by its ./bootstrap, for pkgs/ll/llvm/toolchain.star only
load("../../../bootstrap/lib.star", "cores", "tool", "unpack")

def main():
    out = getenv("out")
    src = unpack("cmake")
    shell = tool("sh")
    build = getenv("NIX_BUILD_TOP") + "/build"
    mkdir(build)
    cd(build)

    def configure():
        setenv(CC = "cc", CXX = "c++", MAKE = tool("make"), CONFIG_SHELL = shell)
        flags = ["-DCMAKE_USE_OPENSSL=OFF", "-DBUILD_TESTING=OFF", "-DBUILD_CursesDialog=OFF", "-DCMake_BUILD_LTO=OFF"]
        sh("""
            $shell $src/bootstrap --prefix=$out --parallel=$n --no-system-libs --no-qt-gui -- (
                $flags -DCMAKE_SYSTEM_PREFIX_PATH=$sysroot
            )
        """, n = cores(), sysroot = getenv("sysroot"))

    scoped(configure)
    sh("make -j $n SHELL=$shell", n = cores())
    sh("make install SHELL=$shell")
    rm("-rf", out + "/doc", glob(out + "/share/cmake-*/Help", dirs = True))
