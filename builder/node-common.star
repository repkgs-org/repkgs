# What npm.star, pnpm.star and bun.star share: the node_modules/.bin PATH entry after install and the
# "product is the package itself" install (lib/node_modules/<name> + package.json's bin links)
load("./core.star", "base", "fix_shebangs", "tool_root")

# node_modules/.bin on PATH, its #!/usr/bin/env lines made runnable, libgcc_s.so.1 findable for
# the prebuilt .node addons in there (rollup, esbuild)
def after_install(c, dir):
    fix_shebangs(dir + "/node_modules", c.njobs)  # installed after prepare fixed the source tree
    setenv(PATH = dir + "/node_modules/.bin:" + getenv("PATH"))
    setenv(LD_LIBRARY_PATH = tool_root("libgcc-shim") + "/lib")

# the current directory as lib/node_modules/<name>, its package.json `bin` entries linked into bin/
def install_tree(c):
    tree = "%s/lib/node_modules/%s" % (c.out, c.spec["name"])
    mkdir(tree.rpartition("/")[0])
    mkdir(c.out + "/bin")
    cp("-r", ".", tree)
    pj = from_json(read("package.json"))

    # `bin` as a string means one executable named like the package (npm strips a scope)
    bins = pj.get("bin") or {}
    if type(bins) == "string":
        bins = {base(pj["name"]): bins}
    for name, path in bins.items():
        # npm writes "./cli.js" too. The link has no `.` in it
        to = "/".join([tree] + [p for p in path.split("/") if p not in ("", ".")])
        ln("-s", to, c.out + "/bin/" + name)
