# zig has no cache protocol jig could speak, only ZIG_GLOBAL_CACHE_DIR. Its manifests record
# paths relative to the lib dir, project root and cache root, so the directory is valid in the
# next sandbox: restored before cmake builds stage3, stored after. Keyed on the source tree and
# patches (store paths, so exact) plus what build-cache.star keys on: dependencies, flags
load("build-cache.star", "key", "restore_dir", "store_dir")
load("core.star", "attrs", "base", "note")

def _key(c):
    a = attrs()
    return key(c, "zig-cache/" + base(a["src"]), a["patches"])

def _cpu_seconds():
    ticks = 0

    # only the names: a process that ends while glob is in its folder is an error
    for p in glob("/proc/*", dirs = True):
        s = attempt(read, p + "/stat").value or ""  # the process can be gone
        if re_find("^[0-9]+ \\(\\.?zig", s):
            ticks += _sum(s.rpartition(") ")[2].split(" ")[11:13])
    return ticks // 100

def _sum(numbers):
    n = 0
    for x in numbers:
        n += int(x)
    return n

# zig2 compiles stage3 in one process that prints nothing for 40 minutes and more, longer than a
# build farm's limit on silence. A line only when the zig processes used cpu since the last one:
# a compiler that hangs stays silent, and that limit still ends it
def watch(seconds = 300):
    def look(last):
        waited, before = last or (0, 0)
        waited += seconds
        now = _cpu_seconds()
        if now > before:
            note("zig", "still compiling: %d min since configure, %d s of cpu in the running zig processes" % (waited // 60, now))
        return (waited, now)

    every(seconds, look)

def restore(c):
    watch()
    note("zig-cache", "restored" if restore_dir(c, _key(c), getenv("ZIG_GLOBAL_CACHE_DIR")) else "cold")

def store(c):
    store_dir(c, _key(c), getenv("ZIG_GLOBAL_CACHE_DIR"))
