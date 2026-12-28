# cmake.star internal_entries reads CMakeCache.txt the way cmake writes it (cmCacheManager::OutputKey/OutputValue)
load("checks.star", "done", "expect")
load("systems/cmake.star", "cmake")

def main():
    cache = """# comment
//help text
FOO:INTERNAL=1
BAR:STRING=not internal
"odd:key":INTERNAL=a=b;c
TRAIL:INTERNAL='v '
P:INTERNAL=/nix/store/x/include;/nix/store/y/include
E:INTERNAL=
""" + "CR:INTERNAL=z\r\n"
    got = cmake.internal_entries(cache)
    values = dict(got)
    expect("only INTERNAL entries", [k for k, _ in got] == ["FOO", "odd:key", "TRAIL", "P", "E", "CR"])
    expect("quoted key with a colon", values["odd:key"] == "a=b;c")
    expect("single quotes around a trailing blank removed", values["TRAIL"] == "v ")
    expect("paths and lists verbatim", values["P"] == "/nix/store/x/include;/nix/store/y/include")
    expect("empty value", values["E"] == "")
    expect("trailing CR dropped", values["CR"] == "z")
    done()
