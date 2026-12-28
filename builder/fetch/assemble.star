# The builder of the derivation that dyn-drv.star `collect` writes: lays out `layout`, a list of
#   {link: <store file>, to: <rel path>}                    symlink
#   {unpack: <tarball>, to: <rel dir>}                      bsdtar --strip-components 1
#   {write: <text>, to: <rel path>}                         literal file (index.json, plan.json, ...)
#   {copy: <store file>, append: <text>, to: <rel path>}    the file's bytes with a text trailer (deno's cache format)
# It is alone in its store path and loads nothing, so a change of a producer lays out nothing again.

def main():
    attrs = from_json(read(getenv("NIX_ATTRS_JSON_FILE")))
    out = attrs["outputs"]["out"]
    bsdtar = attrs["seed"] + "/bin/bsdtar"

    # sh_out and not sh: no line in the log for each of a thousand crates
    def lay_out(e):
        to = out + "/" + e["to"]
        mkdir(to if "unpack" in e else to.rpartition("/")[0])
        if "link" in e:
            ln("-s", e["link"], to)
        elif "unpack" in e:
            sh_out("$bsdtar -xf $source -C $to --strip-components 1 --no-same-owner --no-same-permissions", source = e["unpack"])
        elif "write" in e:
            write(to, e["write"])
        elif "copy" in e:
            write(to, read(e["copy"]) + e["append"])
        else:
            fail("assemble: no link, unpack, write or copy for", e["to"])

    mkdir(out)
    par(lay_out, attrs["layout"], jobs = int(getenv("NIX_BUILD_CORES", "4")) or 4)
    chmod("-R", "u+w,go-w,a-st", out)
