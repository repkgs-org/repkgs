# The VC++ redistributable DLLs (vcruntime140, msvcp140) as their own small store path: sysroot
# bin/, what an msvc binary's launcher names at run time, without the SDK behind it
def main():
    bin = getenv("out") + "/bin"
    mkdir(bin)
    sh("cp $sdk/crt/redist/*.dll $bin/", sdk = getenv("sdk"))
