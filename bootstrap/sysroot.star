# What `clang --sysroot` / `-isysroot` expects: {usr/,}include, {usr/,}lib{,64}, and our
# compiler-rt as the resource dir under lib/clang. $parts (libc, linux-headers, runtimes, an
# SDK) are merged as symlink trees, later parts win (musl and the kernel both ship include/scsi).
def main():
    out = getenv("out")
    sh("mkdir -p $out/include $out/lib")

    # the folders of the store are read-only, and the next part writes into them
    for p in getenv("parts").split(" "):
        sh("cp -r -s -f --no-preserve=mode $p/. $out/")
    cp("-r", "-s", "--no-preserve=mode", getenv("resource"), out + "/lib/clang")

    # MacOSX.sdk brings a real usr/ (and the SDKSettings.json the darwin driver reads), ELF sysroots alias it
    if not exists(out + "/usr"):
        sh("ln -s . $out/usr")
    sh("ln -s lib $out/lib64")

    # tools copy `cc -print-file-name=crt*.o` verbatim (rust's self-contained/): no symlinks
    for o in glob(out + "/lib/*crt*.o"):
        target = realpath(o)
        rm(o)
        cp(target, o)

    # depfiles name the symlink targets. The compile cache needs to know them (run.star JIG_STORE_ROOTS)
    write(out + "/roots", "%s %s\n" % (getenv("parts"), getenv("resource")))
