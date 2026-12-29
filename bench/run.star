#!/usr/bin/env -S rig tool
# Builder hot paths on synthetic fixtures: bench/run.star [name…] [-n rounds] [--save f | --compare f]
load("@host", "now")
load("./builder.star", builder_benches = "benches")
load("./finish.star", finish_benches = "benches")
load("./producers.star", producer_benches = "benches")
load("./table.star", "table")

def _built(file, *flags):
    return sh_out("nix-build $file --no-out-link $flags", file = beside("..") + "/" + file)

def _isqrt(n):
    x = n
    for _ in range(200):
        y = (x + n // x) // 2 if x else 0
        if y >= x:
            break
        x = y
    return x

# one warmup call, then `rounds` measured ones. Mean and population standard deviation in ns
def _measure(run, rounds):
    run()
    times = []
    for _ in range(rounds):
        start = now()
        run()
        times.append(int((now() - start) * 1e9))
    total = 0
    squares = 0
    for t in times:
        total += t
        squares += t * t
    return total // rounds, _isqrt(rounds * squares - total * total) // rounds

def _ms(ns):
    return "%s ms" % (ns // 1000000 if ns % 1000000 == 0 else ns / 1000000)

def _round2(x):
    return int(x * 100 + 0.5) / 100.0

def bench(*only, rounds = 5, jig = "", seed = "", rig = "", save = "", compare = "", keep = False):
    """runs the benches whose names have one of ONLY in them, without ONLY all

    -n, --rounds N: measured calls of each bench, after one warmup call
    --jig PATH: default is nix-build bootstrap -A stage0.jig
    --seed PATH: clang, llvm-objcopy, llvm-readelf for the finish benches
    --rig PATH: the rig of the producers, default is nix-build pkgs/ri/rig/build.nix
    --save FILE: writes the results as JSON
    --compare FILE: prints the ratio against a saved run
    --keep: does not remove the fixtures"""
    jig = jig or _built("bootstrap", "-A", "stage0.jig")
    seed = seed or _built("bootstrap", "-A", "seed")
    rig = rig or _built("pkgs/ri/rig/build.nix")
    tmp = mktemp("-d")
    setenv(
        NIX_STORE = "/nix/store",
        NIX_BUILD_TOP = tmp,
        PATH = ":".join([jig + "/bin", seed + "/bin", getenv("PATH")]),
        JIG_NIX_STORE_OFFLINE = "1",
    )
    benches = builder_benches(tmp, seed) + finish_benches(tmp, seed) + producer_benches(tmp, rig)
    if only:
        benches = [b for b in benches if any([o in b.name for o in only])]
    old = from_json(read(compare)) if compare else []
    results = []
    for b in benches:
        mean, std = _measure(b.run, rounds)
        row = {"name": b.name, "mean": mean, "std": std, "note": b.note}
        was = [o["mean"] for o in old if o["name"] == b.name]
        if was:
            row["was"] = was[0]
            row["ratio"] = _round2(mean / was[0])
        log("  %s: %s" % (b.name, _ms(mean)))
        results.append(row)
    shown = []
    for r in results:
        row = {k: v for k, v in r.items() if k != "note"}
        for k in ("mean", "std", "was"):
            if k in row:
                row[k] = _ms(row[k])
        shown.append(row)
    print(table(shown))
    if save:
        write(save, to_json(results, indent = 2))
    if keep:
        log("kept " + tmp)
    else:
        rm("-rf", tmp)

def main():
    cli(bench, short = {"n": "rounds"})
