# lib/dlaudit.so: the rtld-audit module finish.star runs the version check under (LD_AUDIT), so a
# dlopen of something outside the closure fails the build instead of some code path at run time.
# Header-only C++ (string_view, array) and -nostdlib++: nothing but libc in the audited process
def main():
    out = getenv("out")
    mkdir(out + "/lib")
    flags = ["-std=c++23", "-O2", "-Wall", "-Wextra", "-Werror", "-fno-exceptions", "-fno-rtti", "-shared", "-fPIC", "-nostdlib++"]
    sh("c++ $flags -o $out/lib/dlaudit.so $src", src = getenv("dlaudit"))
