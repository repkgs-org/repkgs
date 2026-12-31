# uptrack hook. rust N is built by exactly the compiler its src/stage0 names (N-1 usually), so
# rust-bootstrap follows the tree's rust pin instead of upstream's latest release.
load("http.star", "DAY", "http_cached")

def resolve(pkg):
    rust = from_toml(read(pkg["dir"] + "/../rust/sources.toml"))["pin"]["version"]
    url = "https://raw.githubusercontent.com/rust-lang/rust/%s/src/stage0" % rust
    r = http_cached(url, DAY)
    if r.status != 200:
        fail("GET %s → %d" % (url, r.status))
    v = re_find("(?m)^compiler_version=(.*)$", r.body)[1]
    return [{"version": v, "date": None, "prerelease": False}]
