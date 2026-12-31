# Version normalisation and ordering. One comparator covers semver, pep440 and distro-style
# "loose": numeric runs compare as numbers, pre-release words sort before the release, other
# words after (1.0rc1 < 1.0 == 1.0.0 < 1.0.post1 < 1.0.1).

_PRE = ["dev", "pre", "preview", "alpha", "a", "beta", "b", "rc", "c", "DEV", "PRE", "ALPHA", "BETA", "RC"]

# tag or file name → bare version: v1.2, release-1.2, jq-1.8.2, curl-8_1_0, R_2_7_2, llvmorg-21.1.8,
# 1.0.23-RELEASE
def from_tag(tag):
    # a word that only says "this is a release" would sort above the same version without it
    t = re_sub("(?i)[-_.](?:release|final|stable|ga)$", "", tag)

    # `name-` first (names may contain digits: pcre2-10.44, bun-v1.4.2), then a letters-only prefix
    # (v4.0.6, go1.25, R_2_7_2, v3_4_10: `v3_` must not count as a name)
    t = re_sub("^(?:[A-Za-z][A-Za-z0-9]*-)+([vV]?[0-9])", "${1}", t)
    t = re_sub("^[A-Za-z]+[._]?([0-9])", "${1}", t)
    if re_find("^[0-9]+_[0-9]+", t):
        return t.replace("_", ".")
    return t.replace("-", ".") if re_find("^[0-9]+(-[0-9]+)+$", t) else t

# components as (class, value): 0 pre-release word, (1 absent), 2 other word, 3 number; build metadata dropped
_ABSENT = (1, 0)
_ZERO = (3, 0)

def _rank(part):
    if part[0].isdigit():
        return (3, int(part))
    return (0, _PRE.index(part)) if part in _PRE else (2, part)

def _ranks(v):
    v = re_sub("\\+.*$", "", re_sub("^[vV]([0-9])", "${1}", v))
    return [_rank(m[0]) for m in re_find_all("[0-9]+|[A-Za-z]+", v)]

# contains alpha/beta/rc/dev/pre
def is_prerelease(v):
    return any([r[0] == 0 for r in _ranks(v)])

# -1, 0, 1. A missing component equals 0 after a number (1.0 == 1.0.0) and sits between
# pre-release and number otherwise (1.0rc1 < 1.0 < 1.0post1)
def version_cmp(a, b):
    ra = _ranks(a)
    rb = _ranks(b)
    for i in range(max(len(ra), len(rb))):
        x = ra[i] if i < len(ra) else _ABSENT
        y = rb[i] if i < len(rb) else _ABSENT
        if x == _ABSENT and y[0] == 3:
            x = _ZERO
        if y == _ABSENT and x[0] == 3:
            y = _ZERO
        if x != y:
            return -1 if x < y else 1
    return 0

# newest of a list, None when empty
def version_max(versions):
    best = None
    for v in versions:
        if best == None or version_cmp(v, best) > 0:
            best = v
    return best

_OPS = {
    "==": lambda r: r == 0,
    "!=": lambda r: r != 0,
    ">": lambda r: r > 0,
    ">=": lambda r: r >= 0,
    "<": lambda r: r < 0,
    "<=": lambda r: r <= 0,
}

# ">=1.2,<2", "==3.12.*", "!=4.0". Empty or None allows everything
def satisfies(v, wanted):
    for c in (wanted or "").split(","):
        if not c.strip():
            continue
        _, op, want, series = re_find("^(>=|<=|==|!=|>|<)?\\s*(.+?)(\\.\\*)?$", c.strip())
        inside = series and (v == want or v.startswith(want + "."))
        if not _OPS[op or "=="](0 if inside else version_cmp(v, want)):
            return False
    return True
