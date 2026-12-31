# builder/sys-libs.star over the lock files next to this script
load("checks.star", "done", "expect", "fails")
load("sys-libs.star", "check", "env_for", "gem_build_flags", "go_tags", "wanted")

def main():
    dir = getenv("fixtures")
    expect("wanted: union over Cargo.lock, go.sum, Gemfile.lock", wanted(dir) == ["libyaml", "openssl", "sqlite"])
    check(dir, ["libyaml", "openssl", "sqlite"])
    check(dir, None)
    fails("check: stale pin", check, dir, ["openssl"])
    deps = [struct(name = n, root = r) for n, r in [("openssl", "/o"), ("sqlite", "/s"), ("zlib", "/z")]]
    expect("env-for cargo", env_for("cargo", deps)["OPENSSL_DIR"] == "/o")
    expect("env-for: only libraries present", "LIBZ_SYS_STATIC" in env_for("cargo", deps))
    expect("go-tags", go_tags(deps) == ["libsqlite3"])
    expect("gem-build-flags", gem_build_flags([struct(name = "libyaml", root = "/y")]) == {"psych": "--with-libyaml-dir=/y"})
    done()
