load("checks.star", "done", "expect")
load("core.star", "base")

def main():
    seen = read(getenv("pkg") + "/share/seen").splitlines()
    want = ["mine=1", "KEPT=a b", "PATH is kept", "the directory is back", 'True ["--flag", "a b"]']
    want += ["[a b]", "[$HOME *]", "[]", "it's true", "2 x True"]
    expect("the later phases see %s, want %s" % (seen, want), seen == want)
    left = glob(getenv("pkg") + "/share/*") + glob(getenv("pkg") + "/share/*", dirs = True)
    expect("`remove` leaves only `seen`: %s" % left, [base(f) for f in left] == ["seen"])
    done()
