# Submitted by fetch/winsdk.star: the CRT .vsix are zips with Contents/VC/Tools/MSVC/<v>/{include,lib},
# the SDK .msi install below "Windows Kits/10/{Include,Lib}/<v>/" out of cabinets whose members
# are named by File-table id (msi.star maps them). Result: crt/{include,lib,redist} and sdk/{include,lib}/<v>/,
# plus a clang VFS overlay that makes the header dirs case-insensitive (SDK headers include each
# other in spellings that match no file) and lowercase symlinks for lld-link, which has no VFS.
load("./msi.star", "cabinets", "install_paths")

def main():
    a = from_json(read(getenv("NIX_ATTRS_JSON_FILE")))
    out = a["outputs"]["out"]
    setenv(PATH = "%s/bin:%s/bin" % (a["seed"], a["sevenzip"]))
    work = getenv("NIX_BUILD_TOP") + "/w"
    for dir in (out + "/crt/redist", out + "/sdk", work + "/in"):
        mkdir(dir)

    for p in a["payloads"]:
        if p["kind"] == "crt":
            sh("bsdtar -xf $file -C $work Contents/VC", file = p["out"])
        else:
            # 7zz finds an msi's cabinets next to it by the names in its Media table
            ln("-s", p["out"], work + "/in/" + p["file"])
    vc = glob(work + "/Contents/VC/Tools/MSVC/*", dirs = True)[0]
    sh("cp -r $vc/include $vc/lib $out/crt/")
    redist = work + "/Contents/VC/Redist/MSVC/*/*/Microsoft.VC*."
    dlls = glob(redist + "CRT/*.dll") + glob(redist + "OpenMP/*.dll")  # arm64 has no OpenMP
    cp(dlls, out + "/crt/redist/")

    for p in a["payloads"]:
        if p["kind"] == "msi":
            install_msi(work + "/in/", work + "/" + p["file"], p["file"], out)
    chmod("-R", "u+w", out)

    # clang's msvc driver appends the installer's spelling
    sh("ln -s include $out/sdk/Include")
    sh("ln -s lib $out/sdk/Lib")

    # etc/cc/: the libc facts bootstrap/lib.star documents. clang's msvc driver derives include and lib
    # paths for the arch from the two roots, for lld-link too. The STL is part of the CRT
    version = glob(out + "/sdk/include/*", dirs = True)[0].split("/")[-1]
    include = "sdk/include/" + version
    etc = out + "/etc/cc/"
    mkdir(etc)
    write(etc + "include-dirs", "\n".join(["crt/include"] + [include + "/" + d for d in ("ucrt", "um", "shared")]) + "\n")
    write(etc + "flags", "\n".join([
        "-resource-dir=SYSROOT/lib/clang",
        "-rtlib=compiler-rt",
        "-fuse-ld=lld",
        "-Xmicrosoft-visualc-tools-root",
        "SYSROOT/crt",
        "-Xmicrosoft-windows-sdk-root",
        "SYSROOT/sdk",
        "-Xmicrosoft-windows-sdk-version",
        version,
        "-ivfsoverlay",
        "SYSROOT/etc/cc/vfs.yaml",
    ]) + "\n")
    write(etc + "vfs.yaml", vfs_overlay(out, ["crt/include", include]))
    write(etc + "cxxflags", "\n")

    for file in glob(out + "/crt/lib/**/*") + glob(out + "/sdk/lib/**/*"):
        dir, _, name = file.rpartition("/")
        link = dir + "/" + name.lower()
        if name != name.lower() and not exists(link):
            ln("-s", name, link)

# the files of one .msi that go below Windows Kits/10/{Include,Lib}, to sdk/{include,lib}
def install_msi(inputs, work, file, out):
    tables, files = work + ".t", work + ".x"
    sh("7zz x -y -o$tables $inputs$file >/dev/null")
    for cab in cabinets(tables):
        sh("7zz x -y -o$files $inputs$cab >/dev/null")
    for id, path in install_paths(tables).items():
        m = re_find("^Windows Kits/10/(Include|Lib)/(.*)$", path)
        if m and exists(files + "/" + id):
            to = "%s/sdk/%s/%s" % (out, m[1].lower(), m[2])
            mkdir(to.rpartition("/")[0])
            mv(files + "/" + id, to)

# every header dir as a case-insensitive VFS directory listing its own files, paths relative to
# the overlay file so the sysroot's symlink merge keeps it valid
def vfs_overlay(out, dirs):
    roots = []
    for top in dirs:
        for dir in [out + "/" + top] + glob("%s/%s/**/*" % (out, top), dirs = True):
            relative = "../../" + dir.removeprefix(out + "/")
            files = [f.split("/")[-1] for f in glob(dir + "/*")]
            if files:
                roots.append(dict(
                    name = relative,
                    type = "directory",
                    contents = [{"name": f, "type": "file", "external-contents": relative + "/" + f} for f in files],
                ))
    return to_json({
        "version": 0,
        "case-sensitive": "false",
        "overlay-relative": "true",
        "root-relative": "overlay-dir",
        "roots": roots,
    }, indent = 2)
