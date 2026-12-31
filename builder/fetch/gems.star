# Producer for fetch.gems { source, root?, lockFile?, libs? }.
#
# Gemfile.lock's CHECKSUMS section (Bundler >= 2.6, `bundle lock --add-checksums`) lists
#   name (version[-platform]) sha256=<hex>
# per gem. Pure-ruby gems and those prebuilt for our platform become builtin:fetchurl derivations
# from rubygems.org. Output: { vendor/cache/*.gem, Gemfile.lock }, which is what
# `bundle install --local` reads (builder/bundler.star). `lockFile` is for upstreams that commit
# no Gemfile.lock.
load("./dyn-drv.star", "collect", "fetchurls", "lines", "lock_path")

RUBYGEMS = "https://rubygems.org/gems"

def main():
    lock = read(lock_path("Gemfile.lock"))
    platform = getenv("gemPlatform")

    # bundler installs the platform gem when both it and the ruby one are cached, so ship both
    ours = [g for g in checksums(lock) if g["platform"] in ("", platform, platform + "-gnu")]
    rows = []
    for g in ours:
        file = "-".join([g["name"], g["version"]] + ([g["platform"]] if g["platform"] else [])) + ".gem"
        rows.append(dict(file = file, url = RUBYGEMS + "/" + file, sha256 = g["sha256"]))
    fetched = fetchurls(rows)
    layout = [dict(link = g["out"], to = "vendor/cache/" + g["file"]) for g in fetched]
    layout.append(dict(write = lock, to = "Gemfile.lock"))
    collect("gems", layout, [g["drv"] for g in fetched])

# [{name, version, platform, sha256}] from the CHECKSUMS section; the application's own PATH gem
# is listed there without a checksum and dropped
def checksums(lock):
    # sections are "NAME\n  line…" blocks separated by blank lines
    section = re_find("(?s)\nCHECKSUMS\n(.*?)(?:\n\n|$)", lock)
    if not section:
        fail("gems: Gemfile.lock has no CHECKSUMS section; `uptrack lock <pkg>` adds one (bundle lock --add-checksums)")
    gems = [
        re_find("^  (\\S+) \\(([^)-]+)(?:-([^)]+))?\\)(?: sha256=([0-9a-f]{64}))?$", line)
        for line in lines(section[1])
    ]
    return [dict(name = g[1], version = g[2], platform = g[3], sha256 = g[4]) for g in gems if g and g[4]]
