# builder/fetch/*.star: what the producers refuse, and the layout of the derivation that they write
load("fetch/assemble.star", assemble = "main")
load("fetch/bun.star", "lock_entries", "read_jsonc")
load("fetch/cargo.star", "vendor_layout")
load("fetch/deno-files.star", "cache_path", "content_type", "jsr_modules")
load("fetch/deno.star", "npm_key_id")
load("fetch/dyn-drv.star", "json_file", "parse_sri", "uniq_by", "url_path")
load("fetch/gems.star", "checksums")
load("fetch/go.star", "go_sum", "proxy_case")
load("fetch/hex.star", "mix_lock", "rebar_lock")
load("fetch/npm-registry.star", "split_id", "tarball_url")
load("fetch/npm.star", "relock", "remote_entries")
load("fetch/yarn.star", "mirror_name", "parse_lock")

cd(mktemp("-d"))

def check(what, ok):
    if not ok:
        fail("FAIL:", what)

# a crate from git has no checksum in the lock. The error names it
bad = attempt(vendor_layout, '[[package]]\nname = "a"\nversion = "1"\nsource = "git+https://h/a#1"\n')
check("cargo: a git source is an error", not bad.ok and "a git+https://h/a#1" in bad.error)

# workspace members have no source, and a lock with nothing else needs no jig
own = vendor_layout('[[package]]\nname = "app"\nversion = "1"\n')
check("cargo: own crates are not fetched", own.layout == [] and own.drvs == [])

check("sri: the first of several", parse_sri("sha256-AAH/ sha1-xx") == dict(algo = "sha256", hex = "0001ff", sri = "sha256-AAH/"))

check("url_path", url_path("https://h.x/@s/a/-/a-1.tgz?x=/y#/z") == "/@s/a/-/a-1.tgz")
check("uniq_by: the first stays", uniq_by([dict(k = 1, v = 1), dict(k = 2, v = 2), dict(k = 1, v = 3)], "k") == [dict(k = 1, v = 1), dict(k = 2, v = 2)])

def test_locks():
    # Gemfile.lock CHECKSUMS: the app's own PATH gem has no sha256 and is not fetched
    zero, aa = "0" * 64, "a" * 64
    gems = checksums(
        "GEM\n  specs:\n\nCHECKSUMS\n  myapp (1.2.3)\n  rake (13.0.0) sha256=%s\n  nokogiri (1.0-x86_64-linux) sha256=%s\n\nBUNDLED WITH\n  x (1) sha256=%s\n" % (zero, aa, aa),
    )
    check("gems: checksum-less line dropped", [g["name"] for g in gems] == ["rake", "nokogiri"])
    check("gems: platform split", (gems[1]["version"], gems[1]["platform"]) == ("1.0", "x86_64-linux"))
    check("gems: no CHECKSUMS is an error", not attempt(checksums, "GEM\n").ok)

    # package-lock v3 workspaces: the link entry resolves to a directory and is not fetched
    npm = {"node_modules/a": dict(resolved = "https://r/a.tgz", integrity = "sha512-x"), "node_modules/@o/w": dict(resolved = "packages/w", link = True), "packages/w": dict(name = "@o/w")}
    check("npm: workspace link skipped", remote_entries(npm).keys() == ["node_modules/a"])
    npm = relock(npm, {"https://r/a.tgz": "/s/a.tgz"})
    check("npm: link keeps its resolved", npm["node_modules/@o/w"]["resolved"] == "packages/w" and npm["node_modules/a"]["resolved"] == "file:/s/a.tgz")

    # go proxy escapes upper case in versions too
    check("go: proxy_case version", proxy_case("v1.0.0-RC1") == "v1.0.0-!r!c1")
    check("go: one row for tree and go.mod", [m["key"] for m in go_sum("a v1 h1:x=\na v1/go.mod h1:y=\nb v2/go.mod h1:z=\n")] == ["a@v1", "b@v2"])

    # hex: both locks name what is not from hex.pm
    mix = '%%{\n  "a": {:hex, :a, "1.0", "%s", [:mix], [], "hexpm", "%s"},\n' % (zero, aa)
    check("hex: mix.lock", mix_lock(mix) == [("a", "1.0", aa)])
    bad = attempt(mix_lock, mix + '  "g": {:git, "https://h/g", "1", []},\n')
    check("hex: a git entry in mix.lock is an error", not bad.ok and "non-hex entries: g" in bad.error)
    rebar = '{"1.2.0",\n[{<<"a">>,{pkg,<<"a">>,<<"1.0">>},0}%s]}.\n[\n{pkg_hash,[\n {<<"a">>, <<"' + "B" * 64 + '">>}]},\n{pkg_hash_ext,[\n {<<"a">>, <<"' + "A" * 64 + '">>}]}\n].\n'
    check("hex: rebar.lock takes the outer hash", rebar_lock(rebar % "") == [("a", "1.0", aa)])
    bad = attempt(rebar_lock, rebar % ',\n {<<"g">>,{git,"https://h/g",{ref,"1"}},0}')
    check("hex: a git entry in rebar.lock is an error", not bad.ok and "non-hex entries: g" in bad.error)

    # yarn.lock v1: a header with several keys, a field that is not used, a workspace without resolved
    yarn = parse_lock('# yarn lockfile v1\n\n"@s/a@^1", "@s/a@^1.1":\r\n  version "1.1"\n  resolved "https://r/@s/a/-/a-1.1.tgz#ab"\n  integrity sha512-x\n  dependencies:\n    b "^2"\n\nw@1:\n  version "1"\n')
    check("yarn: entries", yarn == [
        dict(keys = '"@s/a@^1", "@s/a@^1.1"', resolved = "https://r/@s/a/-/a-1.1.tgz#ab", integrity = "sha512-x"),
        dict(keys = "w@1", resolved = None, integrity = None),
    ])
    check("yarn: berry is an error", not attempt(parse_lock, "__metadata:\n").ok)
    check("yarn: scope in the mirror name", mirror_name("https://r/@s/a/-/a-1.1.tgz") == "@s-a-1.1.tgz" and mirror_name("https://r/a/-/a-1.tgz") == "a-1.tgz")

def test_npm_registry():
    # deno.lock npm keys: "<name>@<version>[_<peer>@<version>...]", names may contain "_"
    for key, name, version in [
        ("vite@5.0.0_@types+node@20.0.0", "vite", "5.0.0"),
        ("string_decoder@1.3.0", "string_decoder", "1.3.0"),
        ("@std/fs@1.0.0_x@1_y@2", "@std/fs", "1.0.0"),
        ("a_b@1.0.0_c_d@2.0.0", "a_b", "1.0.0"),
    ]:
        check("deno npm key " + key, npm_key_id(key) == (name, version))
    check("a package without a version is an error", not attempt(split_id, "@o/a").ok)
    check("tarball_url: the scope is not in the file", tarball_url("@o/a", "1") == "https://registry.npmjs.org/@o/a/-/a-1.tgz")
    check("tarball_url: another registry", tarball_url("a", "1", "https://r/") == "https://r/a/-/a-1.tgz")

    # bun.lock: workspace members are ["name@workspace:path"] with nothing else, and commas can trail
    lock = read_jsonc('{"packages": {"l": ["l@4.0.0", "", {}, "sha512-xx",], "app": ["app@workspace:p/app"], "g": ["g@github:o/g", {}, "o-g-1"],\n}}')
    check("bun entries", lock_entries(lock["packages"]) == [
        dict(id = "l@4.0.0", registry = "", integrity = "sha512-xx"),
        dict(id = "app@workspace:p/app", registry = "", integrity = None),
        dict(id = "g@github:o/g", registry = {}, integrity = None),
    ])

    check("deno: cache path", cache_path("https://h.x/a?b=1") == "remote/https/h.x/" + sha256("/a?b=1"))
    check("deno: cache path with a port", cache_path("http://h:8080") == "remote/http/h_PORT8080/" + sha256("/"))
    check("deno: content type", [content_type("https://h.x/" + f) for f in ("a.d.ts", "a.mjs?x=.json", "js", "a.json")] == ["text/typescript", "text/javascript", "text/typescript", "application/json"])
    meta = dict(manifest = {"/a.ts": dict(checksum = "sha256-ab"), "/README.md": dict(checksum = "sha256-cd")}, moduleGraph2 = {"/a.ts": {}})
    rows = jsr_modules(dict(name = "@o/p", version = "1"), meta)
    check("deno: only files of the module graph", [(r["url"], r["sha256"]) for r in rows] == [("https://jsr.io/@o/p/1/a.ts", "ab")])

def test_layout():
    top = getenv("PWD")
    mkdir("in/c-1/bin")
    write("in/c-1/bin/run", "#!/bin/sh\n")
    write("in/c-1/a", "text\n")
    chmod("555", "in/c-1/bin/run")
    chmod("444", "in/c-1/a")
    sh("$seed/bin/bsdtar -cf ../c.crate c-1", cwd = "in", seed = getenv("seed"))
    sh("printf '\\377\\000end' >bytes")
    layout = [
        dict(unpack = top + "/c.crate", to = "v/c-1"),
        json_file("v/c-1/.sum", dict(files = {}, n = [1])),
        dict(link = top + "/bytes", to = "deep/er/link"),
        dict(copy = top + "/bytes", append = "\n// more", to = "copied"),
    ]
    write("attrs.json", to_json(dict(outputs = dict(out = top + "/result"), seed = getenv("seed"), layout = layout)))
    setenv(NIX_ATTRS_JSON_FILE = top + "/attrs.json")
    assemble()
    check("only these files", glob("result/**/*") == ["result/copied", "result/deep/er/link", "result/v/c-1/.sum", "result/v/c-1/a", "result/v/c-1/bin/run"])
    check("write", read("result/v/c-1/.sum") == '{\n  "files": {},\n  "n": [\n    1\n  ]\n}')
    check("copy keeps the bytes", read("result/copied") == read("bytes") + "\n// more")
    check("link", test("-L", "result/deep/er/link") and read("result/deep/er/link") == read("bytes"))
    check("an executable stays one", test("-x", "result/v/c-1/bin/run") and not test("-x", "result/v/c-1/a"))

    # nothing here is an entry of a layout
    write("attrs.json", to_json(dict(outputs = dict(out = top + "/result2"), seed = getenv("seed"), layout = [dict(to = "x")])))
    check("an entry of no kind is an error", not attempt(assemble).ok)

def main():
    test_locks()
    test_npm_registry()
    test_layout()
    mkdir(getenv("out"))
