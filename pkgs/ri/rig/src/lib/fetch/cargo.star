# Port of builder/fetch/cargo.nu: Cargo.lock -> one fetchurl for each crate and a vendor directory.
load("./dyn-drv.star", "collect", "fetchurls", "json_file")

CRATES_IO = "registry+https://github.com/rust-lang/crates.io-index"


def vendor_layout(lock, prefix=""):
    packages = from_toml(lock)["package"]
    foreign = [p["name"] for p in packages if p.get("source") not in (None, CRATES_IO)]
    if foreign:
        fail("cargoVendor: unsupported sources:", *foreign)
    crates = fetchurls(
        [
            dict(
                dir=prefix + "{name}-{version}".format(**p),
                checksum=p["checksum"],
                file="{name}-{version}.tar.gz".format(**p),
                url="https://static.crates.io/crates/{name}/{name}-{version}.crate".format(
                    **p
                ),
                sha256=p["checksum"],
            )
            for p in packages
            if p.get("source")
        ]
    )
    layout = []
    for c in crates:
        layout.append(dict(unpack=c["out"], to=c["dir"]))
        layout.append(
            json_file(
                c["dir"] + "/.cargo-checksum.json",
                dict(files={}, package=c["checksum"]),
            )
        )
    return struct(layout=layout, drvs=[c["drv"] for c in crates])


def main():
    v = vendor_layout(read(getenv("source") + "/Cargo.lock"))
    collect("cargo-vendor", v.layout, v.drvs, read(getenv("assemble")))
