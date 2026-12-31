# Second stage of fetch.pythonDeps (after pypi.star, `stage_attrs` carries its layout and the
# fetched sdists): sdists and source trees with a Cargo.lock get their crates vendored under
# vendor/<name>/ (fetch/cargo.star's layout), then everything is collected.
load("./cargo.star", "vendor_layout")
load("./dyn-drv.star", "collect")

def main():
    s = from_json(read(getenv("stage_attrs")))
    bsdtar = getenv("seed") + "/bin/bsdtar"
    locks = {}
    for d in s["sdists"]:
        files = sh_out("$bsdtar -tf $sdist", sdist = d["out"]).splitlines()
        files = [f for f in files if f.endswith("/Cargo.lock") and f.count("/") == 1]
        if files:
            locks[d["name"]] = sh_out("$bsdtar -xOf $sdist $file", sdist = d["out"], file = files[0])
    for t in s["trees"]:
        lock = t["dir"] + "/Cargo.lock"
        if exists(lock):
            locks[t["name"]] = read(lock)
    if locks:
        log("pythonDeps: crates for " + " ".join(locks.keys()))
    layout, drvs = s["layout"], s["drvs"]
    for name, lock in locks.items():
        v = vendor_layout(lock, "vendor/%s/" % name)
        layout += v.layout
        drvs += v.drvs
    collect("python-deps", layout, drvs, srcs = s["srcs"])
