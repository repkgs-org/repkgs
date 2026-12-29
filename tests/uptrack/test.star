# `uptrack check` names the newest version of all, and in `line` the newest releases that stay on the
# release line of the pin, so that a new major version does not hide a security release
load("checks.star", "done", "expect")
load("pipeline.star", "decide")

# decide for one package: the pin, the versions upstream has (a trailing ! is a pre-release), `allow`
def _decided(pin, versions, allow = None):
    pkg = {
        "name": "x",
        "upstream": {"purl": "pkg:generic/x"} | ({"allow": allow} if allow else {}),
        "source": [{"key": "default", "url": "https://example.org/x-{version}.tar.gz"}],
        "pin": {"version": pin},
        "error": None,
        "candidates": [{"version": v.removesuffix("!"), "date": None, "prerelease": v.endswith("!")} for v in versions.split(" ")],
    }
    return decide([pkg])[0]

def _check(what, d, to, line):
    expect("%s: to %s, line %s" % (what, d["to"], d.get("line")), d["to"] == to and d.get("line") == line)

def main():
    pg = _decided("18.6", "19.0 18.7 18.6 17.11")
    _check("a release on the old major version", pg, "19.0", ["18.7"])
    expect("the note names it: " + pg["note"], "18.7" in pg["note"])
    _check("the minor and the major line", _decided("3.6.3", "4.1.1 3.7.1 3.6.5 3.6.4 3.5.10"), "4.1.1", ["3.6.5", "3.7.1"])
    _check("only the minor line is left", _decided("2.88.3", "2.90.3 2.88.4 2.88.3"), "2.90.3", ["2.88.4"])
    _check("10 is not on the line of 1", _decided("1.9.7", "10.0.0 1.9.7"), "10.0.0", [])
    _check("the update stays on the line", _decided("8.22.0", "8.22.1 8.22.0"), "8.22.1", [])
    _check("no pre-release", _decided("18.6", "19.0 18.7rc1! 18.6"), "19.0", [])
    _check("allow counts", _decided("18.6", "19.0 18.8 18.7 18.6", "!=18.8"), "19.0", ["18.7"])
    _check("current", _decided("19.0", "19.0 18.7"), None, None)
    done()
