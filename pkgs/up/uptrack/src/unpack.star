# Unpack an archive into `dest` the way sources are stored: if everything sits under one top-level
# directory (tarballs, github zips) that directory becomes `dest`, otherwise (flat zips such as
# deno's releases) the entries land in `dest` as they are. nix/sources.nix runs this at build time (--fetch:
# download the first of $urls that answers, tools from $unpacker), uptrack's prefetch when
# it computes the hash.
def main():
    if args == ["--fetch"]:
        _download(getenv("urls").split(" "))
        setenv(PATH = getenv("unpacker") + "/bin")
        _unpack("archive", getenv("out"))
    else:
        archive, dest = args
        _unpack(archive, dest)

# url and its mirrors (nix/mirrors.nix) in order, the first that answers wins
def _download(urls):
    for u in urls:
        got = attempt(download, u, "archive")
        if got.ok:
            return
        log(got.error)
    fail("no url answered: " + " ".join(urls))

def _bsdtar(archive, dir):
    sh_out("bsdtar -xf $archive -C $dir --no-same-owner --no-same-permissions")

def _unpack(archive, dest):
    stage = dest + ".unpack"
    mkdir(stage)
    _bsdtar(archive, stage)

    # a .deb: the tree is the data.tar member
    data = [f for f in glob(stage + "/data.tar.*") if re_find("/data\\.tar\\.[a-z0-9]+$", f)]
    if len(data) == 1 and exists(stage + "/debian-binary"):
        _bsdtar(data[0], stage)
        rm("-f", data, stage + "/debian-binary", glob(stage + "/control.tar*"))
    chmod("-R", "u+w,a-st", stage)
    dirs = glob(stage + "/*", dirs = True)
    if len(dirs) == 1 and not glob(stage + "/*"):
        mv(dirs[0], dest)
        rm("-rf", stage)
    else:
        mv(stage, dest)
