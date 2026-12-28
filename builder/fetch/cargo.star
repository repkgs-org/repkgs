# Producer for fetch.cargoVendor { source }: reads Cargo.lock from the source and emits one
# builtin:fetchurl per registry crate (hash = the lock's checksum, so no hash of ours) plus a
# cargo-vendor derivation unpacking them into the layout [source.vendored] wants.
# vendor-layout in cargo.nu is the same function for pypi-vendor.nu: a change goes into both.
load("./dyn-drv.star", "collect", "fetchurls", "json_file")

CRATES_IO = "registry+https://github.com/rust-lang/crates.io-index"

# fetchurl derivations plus collect layout for one Cargo.lock, under `prefix` (pypi-vendor puts
# several side by side). Workspace members have no `source`, everything else must be crates.io
def vendor_layout(lock, prefix = ""):
    packages = from_toml(lock)["package"]
    foreign = [p["name"] + " " + p["source"] for p in packages if p.get("source") not in (None, CRATES_IO)]
    if foreign:
        fail("cargoVendor: unsupported sources:", *foreign)
    crates = fetchurls(
        [
            dict(
                dir = prefix + "{name}-{version}".format(**p),
                checksum = p["checksum"],
                file = "{name}-{version}.tar.gz".format(**p),
                url = "https://static.crates.io/crates/{name}/{name}-{version}.crate".format(
                    **p
                ),
                sha256 = p["checksum"],
            )
            for p in packages
            if p.get("source")
        ],
    )
    layout = []
    for c in crates:
        layout.append(dict(unpack = c["out"], to = c["dir"]))
        layout.append(
            json_file(
                c["dir"] + "/.cargo-checksum.json",
                dict(files = {}, package = c["checksum"]),
            ),
        )
    return struct(layout = layout, drvs = [c["drv"] for c in crates])

def main():
    v = vendor_layout(read(getenv("source") + "/Cargo.lock"))
    collect("cargo-vendor", v.layout, v.drvs)
