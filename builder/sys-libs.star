# Locked third-party packages that link a C library: the tables of sys-libs.json, which sys-libs.nu
# describes. rig-builder brings the functions of the build systems here.

TABLES = from_json(read(beside("sys-libs.json")))

# python packages that build from sdist whenever they appear (fetch/pypi.star)
def sdist_packages():
    return [locked for locked, e in TABLES["python"].items() if e.get("pkg") != None]
