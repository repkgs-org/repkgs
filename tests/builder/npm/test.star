# a plain npm package: the bin link, the script as it came, no debug data
pkg = getenv("pkg")

def check(what, ok):
    if not ok:
        fail("FAIL:", what)

check("bin gets a launcher", stat(pkg + "/bin/test-npm").kind == "link")
check("installed script keeps #!/usr/bin/env", read(pkg + "/lib/node_modules/test-npm/cli.js").split("\n")[0] == "#!/usr/bin/env node")
check("debug output exists and is empty", walk(getenv("debug")) == [])
mkdir(getenv("out"))
