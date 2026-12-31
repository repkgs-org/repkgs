# builder/fetch/*.star: what the producers refuse, and the layout of the derivation that they write
load("conditions.star", "parse_condition")
load("fetch/assemble.star", assemble = "main")
load("fetch/bun.star", "lock_entries", "read_jsonc")
load("fetch/cargo.star", "vendor_layout")
load("fetch/deno-files.star", "cache_path", "content_type", "jsr_modules")
load("fetch/deno.star", "npm_key_id")
load("fetch/dyn-drv.star", "json_file", "parse_sri", "uniq_by", "url_path")
load("fetch/gems.star", "checksums")
load("fetch/go.star", "go_sum", "proxy_case")
load("fetch/hex.star", "mix_lock", "rebar_lock")
load("fetch/msi.star", "cabinets", "install_paths", "table")
load("fetch/npm-registry.star", "split_id", "tarball_url")
load("fetch/npm.star", "relock", "remote_entries")
load("fetch/pnpm.star", "locked_packages")
load("fetch/pypi.star", "choose_artefact", "runtime_closure", "url_decode")
load("fetch/yarn.star", "mirror_name", "parse_lock")
load("pep508.star", "evaluate")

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

    # pnpm-lock.yaml with two documents: of the first one only configDependencies and their
    # optionalDependencies are fetched, not pnpm itself
    pnpm = "lockfileVersion: '9.0'\npackages:\n  a@1.0.0: {}\n"
    pnpm_env = """importers:
  .:
    configDependencies:
      '@o/plugin': {version: 7.0.0}
packages:
  '@o/plugin@7.0.0': {}
  plugin-linux@7.0.1: {}
  pnpm@12.0.0: {}
snapshots:
  '@o/plugin@7.0.0':
    optionalDependencies: {plugin-linux: 7.0.1}
"""
    check("pnpm: one document", locked_packages(pnpm).keys() == ["a@1.0.0"])
    for start in ["", "---\n"]:
        check("pnpm: two documents", locked_packages(start + pnpm_env + "---\n" + pnpm).keys() == ["a@1.0.0", "@o/plugin@7.0.0", "plugin-linux@7.0.1"])
    check("pnpm: the version of the last document counts", not attempt(locked_packages, pnpm + "---\nlockfileVersion: '6.0'\n").ok)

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

    # rebar3 wraps long entries, and the hashes have the name of the app and not of the hex package
    entry = '{<<"uuid">>,\n  {pkg,<<"uuid_erl">>,\n       <<"2.0.0">>},\n  0}'
    ext = '{pkg_hash_ext,[\n {<<"uuid">>, <<"%s">>}]}' % ("A" * 64)
    check("rebar: a long entry", rebar_lock("[%s]%s" % (entry, ext)) == [("uuid_erl", "2.0.0", aa)])
    check("rebar: nothing locked", rebar_lock("[].\n") == [])
    for scm in ['git,"https://h/g",{ref,"1"}', 'git_subdir,"https://h/g",{ref,"1"},"sub"', 'hg,"https://h/g",{ref,"1"}']:
        bad = attempt(rebar_lock, '[%s,\n {<<"dep">>,\n  {%s},0}]%s' % (entry, scm, ext))
        check("rebar: a foreign entry on two lines: " + scm, not bad.ok and "non-hex entries: dep" in bad.error)
    for old in ["", '{pkg_hash_ext,[\n {<<"uuid">>, undefined}]}']:
        bad = attempt(rebar_lock, "[%s]%s" % (entry, old))
        check("rebar: no hash is an error", not bad.ok and bad.error.endswith("for: uuid_erl"))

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

def test_conditions():
    T, F = True, False
    for tokens, value, next in [
        ([T, "or", F, "and", F], T, 5),
        (["(", T, "or", F, ")", "and", F], F, 7),
        (["not", F, "and", F], F, 4),
        (["not", "(", F, "or", "(", "not", T, ")", ")"], T, 9),
        (["not", "not", T], T, 3),
        ([F, "or", "not", "(", T, "and", F, ")"], T, 8),
        ([T, ")", F], T, 1),
        ([T, F], T, 1),
    ]:
        c = parse_condition(tokens)
        check("condition %s" % tokens, (c.value, c.next) == (value, next))
    for tokens in ([], ["not"], ["(", T], [T, "or"], ["(", ")"], ["and", T]):
        check("condition %s is an error" % tokens, not attempt(parse_condition, tokens).ok)

def test_python():
    # PEP 508 markers as uv writes them
    py = dict(python_full_version = "3.14.7", python_version = "3.14", sys_platform = "linux", implementation_cap = "CPython", extra = "")
    for marker, value in [
        ("python_full_version == '3.14.*'", True),
        ("python_full_version != '3.14.*' and sys_platform == 'linux'", False),
        ("python_full_version == '3.13.*'", False),
        ("python_version < '3.10' or sys_platform == 'linux'", True),
        ("python_version >= '3.9'", True),
        ("python_full_version ~= '3.14.2'", True),
        ("python_full_version ~= '3.13.2'", False),
        ("python_version == '3.14.0'", True),
        ("sys_platform in 'linux darwin' and 'win' not in sys_platform", True),
        ("platform_python_implementation == 'CPython'", True),
        ("not (extra == 'x' or sys_platform == 'win32')", True),
        ("sys_platform > 'a'", False),
    ]:
        check("pep508: " + marker, evaluate(marker, py) == value)
    for marker in (
        "platform_version == 'x' or sys_platform == 'linux'",
        "sys_platform ==",
        "sys_platform 'linux'",
        "(sys_platform == 'linux'",
        "sys_platform == 'linux')",
        "sys_platform == 'linux' extra == ''",
    ):
        check("pep508: an error: " + marker, not attempt(evaluate, marker, py).ok)

    # uv.lock forks: two numpy entries, ours is the one whose resolution-markers hold
    def package(name, version, *needs, **fields):
        return dict(name = name, version = version, dependencies = list(needs)) | fields

    six = {"name": "six", "marker": "python_version < '3'"}
    lock = [
        package("app", "0", dict(name = "numpy"), six, dict(name = "x"), dict(name = "x", extra = ["e"])),
        package("numpy", "2.0.2", **{"resolution-markers": ["python_full_version < '3.10'"]}),
        package("numpy", "2.2.6", dict(name = "pinned", version = "2"), **{"resolution-markers": ["python_full_version >= '3.10'"]}),
        package("pinned", "1"),
        package("pinned", "2", dict(name = "numpy")),
        package("six", "1"),
        package("x", "1", **{"optional-dependencies": {"e": [dict(name = "late")]}}),
        package("late", "1"),
    ]
    needed = runtime_closure(lock, lock[0], [], py)
    check(
        "pypi: fork by resolution-markers, edge version pin, false marker dropped, an extra that comes later",
        [(p["name"], p["version"]) for p in needed] == [("numpy", "2.2.6"), ("x", "1"), ("pinned", "2"), ("late", "1")],
    )

    # main() puts the groups of the project into its dependencies: a marker can be only there
    group = [dict(name = "late", marker = "python_version >= '3.12'"), dict(name = "x", marker = "python_version < '3.12'")]
    project = lock[0] | {"dev-dependencies": {"dev": group}}
    needed = runtime_closure([project] + lock[1:], project | dict(dependencies = group), [], py)
    check("pypi: the marker of a group", [p["name"] for p in needed] == ["late"])

    # which artefact, for cp314 on x86_64
    def choice(wheels, force = False, prefer = False, sdist = True):
        p = dict(name = "p", version = "1", source = dict(registry = "r"), wheels = [dict(url = "https://h/p-1-%s.whl" % w) for w in wheels])
        kind, artefact = choose_artefact(p | (dict(sdist = dict(url = "s")) if sdist else {}), force, prefer, "3.14.7", "x86_64")
        return artefact["url"].removeprefix("https://h/p-1-").removesuffix(".whl")

    manylinux = "manylinux_2_17_x86_64.manylinux2014_x86_64"
    exact, abi3, pure = "cp314-cp314-" + manylinux, "cp39-abi3-" + manylinux, "py2.py3-none-any"
    check("pypi: exact before abi3", choice([abi3, exact]) == exact)
    check("pypi: pure first", choice([exact, pure]) == pure)
    check("pypi: no wheel for us", choice(["cp314-cp314t-" + manylinux, "cp315-abi3-" + manylinux, "cp314-cp314-musllinux_1_2_x86_64", "cp314-cp314-win_amd64"]) == "s")
    check("pypi: a forced sdist, but not for a pure wheel", (choice([exact], force = True), choice([pure], force = True)) == ("s", pure))
    check("pypi: sdist preferred", choice([pure], prefer = True) == "s")
    check("pypi: neither is an error", not attempt(choice, [], sdist = False).ok)
    check("pypi: url_decode", url_decode("t-2.1%2Bcpu-x%2by.whl") == "t-2.1+cpu-x+y.whl")

# the tables of a small .msi, as 7zz unpacks them: strings are indexes into a pool, columns come one
# after the other, and an integer has its highest bit turned over
def test_msi():
    texts = []

    def le(number, width):
        return [number >> (8 * i) & 0xff for i in range(width)]

    def string(text):
        if text == None:
            return le(0, 2)
        if text not in texts:
            texts.append(text)
        return le(texts.index(text) + 1, 2)

    def save(name, bytes):
        octal = "".join(["\\0" + ("00%o" % b)[-3:] for b in bytes])
        sh_out("printf %b $octal >$file", file = "msi/!" + name)

    def integer(number):
        return le(number + 0x8000, 2)

    def save_table(name, columns, rows):
        save(name, [b for i in range(len(columns)) for r in rows for b in (integer(r[i]) if type(r[i]) == "int" else string(r[i]))])
        return [(name, i + 1, c, 0x502 if c == "Sequence" else 0xd48) for i, c in enumerate(columns)]

    mkdir("msi")
    long = "x" * 70000  # its length needs more than two bytes
    columns = save_table("Directory", ["Directory", "Directory_Parent", "DefaultDir"], [
        ("ROOT", None, "SourceDir"),
        ("KITS", "ROOT", "WK|Windows Kits:src"),
        ("HERE", "KITS", "."),
        ("INC", "HERE", "Include"),
    ])
    columns += save_table("Component", ["Component", "Directory_"], [("c1", "INC"), ("c2", "ROOT")])
    columns += save_table("File", ["File", "Component_", "FileName", "Sequence"], [("f1", "c1", "A~1.H|Aa.h", 1), ("f2", "c2", long, 2)])
    columns += save_table("Media", ["Cabinet"], [("a.cab",), (None,)])
    save("_Columns", [b for i in range(4) for c in columns for b in (integer(c[i]) if type(c[i]) == "int" else string(c[i]))])
    pool = le(1252, 4)
    for t in texts:
        pool += le(0, 2) + le(1, 2) + le(len(t), 4) if len(t) > 0xffff else le(len(t), 2) + le(1, 2)
    save("_StringPool", pool)
    write("msi/!_StringData", "".join(texts))

    check("msi: integers and strings", [(f["File"], f["Sequence"]) for f in table("msi", "File")] == [("f1", 1), ("f2", 2)])
    check("msi: cabinets", cabinets("msi") == ["a.cab"])
    check("msi: no such table", table("msi", "Other") == [])
    check("msi: install paths", install_paths("msi") == {"f1": "Windows Kits/Include/Aa.h", "f2": long})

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
    test_conditions()
    test_python()
    test_msi()
    test_layout()
    mkdir(getenv("out"))
