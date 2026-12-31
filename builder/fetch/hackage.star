# Producer for fetch.hackageSet { locks? }: the set's Haskell version set (locks/hackage.toml,
# `uptrack lock` maintains it) as one directory cabal reads as `repository … url: file+noindex://`,
# <pkg>-<version>.tar.gz with the revised <pkg>-<version>.cabal beside it. Shared by every cabal
# package. Each solves offline against it and builds only its own closure.
load("./dyn-drv.star", "collect", "fetchurls")

HACKAGE = "https://hackage.haskell.org/package"

def main():
    table = from_toml(read(getenv("locks")))["hackage"]
    rows = []
    for name, e in table.items():
        id = name + "-" + e["version"]
        rows.append(dict(
            to = id + ".tar.gz",
            file = id + ".tar.gz",
            url = "%s/%s/%s.tar.gz" % (HACKAGE, id, id),
            integrity = e["src"],
        ))
        rows.append(dict(
            to = id + ".cabal",
            file = "%s-r%s.cabal" % (id, e["rev"]),
            url = "%s/%s/revision/%s.cabal" % (HACKAGE, id, e["rev"]),
            integrity = e["cabal"],
        ))
    files = fetchurls(rows)
    log("hackageSet: %d packages" % len(table))
    collect("hackage-set", [dict(link = f["out"], to = f["to"]) for f in files], [f["drv"] for f in files])
