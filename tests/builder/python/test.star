load("checks.star", "done", "expect", "has_debug")

def main():
    pkg = getenv("pkg")
    has_debug(glob(pkg + "/lib/python3*/site-packages/tpy/_speed*.so")[0].removeprefix(pkg + "/"))
    expect("console script gets a launcher", stat(pkg + "/bin/tpy-hello").kind == "link")
    expect("no pyc with build paths", sh_result("grep -rl /build $lib", lib = pkg + "/lib").out == "")
    done()
