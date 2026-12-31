# What every subcommand shares: where the set is, how nix is called, where the cache socket is

_INSIDE = "/nix/var/nix/jigd/socket"

# what the set needs from nix, whatever nix.conf says
XP = ["--extra-experimental-features", "nix-command ca-derivations dynamic-derivations"]

ROOT = realpath(beside("../.."))

# --for as nix sees it: on a command line, and inside an expression
def platform_arg(p):
    return [] if p == None else ["--argstr", "platform", p]

def _set_expr(p):
    return "(import %s %s)" % (ROOT, "{ }" if p == None else "{ platform = \"%s\"; }" % p)

# one nix expression to its value. Nix's own errors (unknown package or platform, a package.nix
# mistake) are its last `error:` line, not the trace through our query expression
def eval_nix(expr):
    # read-write: a dynamic derivation's path is only known once its .drv is written
    r = sh_result("nix-instantiate $XP --eval --read-write-mode --strict --json --expr $expr")
    if r.code:
        errors = [l for l in r.err.splitlines() if re_find("^\\s*error:", l)]
        fail(re_sub("^\\s*error:\\s*", "", errors[-1] if errors else r.err))
    return from_json(r.out)

# the package <attr> of the set for platform p, as an expression. `s.${"7zip"}` parses where
# s.7zip does not, and a typo names its neighbours instead of nix's attribute trace
def pkg_expr(attr, p):
    return "(let s = %s; n = %s; in s.${n} or (builtins.throw \"no package ${n}, near: ${toString (builtins.filter (a: builtins.substring 0 2 a == builtins.substring 0 2 n) (builtins.attrNames s))}\"))" % (_set_expr(p), to_json(attr))

def set_query(p, body):
    return "let s = %s; in %s" % (_set_expr(p), body)

def drv(attr, p):
    return eval_nix(pkg_expr(attr, p) + ".drvPath")

# runs f, which calls sh, and gives the exit code of the program that failed. Its output is not captured
def status(f):
    r = attempt(f)
    if r.ok:
        return 0
    code = re_find("exit code ([0-9]+)$", r.error)
    if code == None:
        fail(r.error)
    return int(code[1])

# a socket file something is listening on (a crashed jigd leaves the file behind)
def is_socket(p):
    s = stat(p)
    return s != None and s.kind == "other" and (" " + realpath(p) + "\n") in read("/proc/net/unix")

# under /tmp, not XDG_RUNTIME_DIR: the nix build user has to reach it through extra-sandbox-paths
def jigd_dir():
    return "/tmp/jigd-" + sh_out("id -u")

def jigd_socket():
    for p in [getenv("JIG_SOCK", None), _INSIDE, jigd_dir() + "/socket"]:
        if p != None and is_socket(p):
            return p
    return None

# maps the jigd socket into the sandbox (trusted user) and keeps the build local, a remote has no cache
def cache_args():
    sock = jigd_socket()
    if sock == None:
        log("repkgs: no jigd socket, building uncached (repkgs cache start)")
        return []
    return ["--option", "extra-sandbox-paths", "%s=%s" % (_INSIDE, sock), "--builders", ""]
