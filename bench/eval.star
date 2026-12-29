#!/usr/bin/env -S rig tool
# Evaluation cost, repkgs against the pinned nixpkgs, for the packages both have (bench/eval.nix
# pairs them): bench/eval.star [--rounds n] [--each jq,git,…] [--save f.json, for eval-plot.py].
# nix-instantiate to .drv, best of n, counters from NIX_SHOW_STATS, peak RSS from GNU time.
# One table: `case` is set (all shared packages), pkg:<name> or first:<n> (a random prefix)
load("@host", "now")
load("./table.star", "table")

def _round2(x):
    return int(x * 100 + 0.5) / 100.0

def _measure(case, side, names, rounds, stats):
    expr = "(import %s).%s ''%s''" % (beside("eval.nix"), side, to_json(names))
    runs = []
    for _ in range(rounds):
        start = now()
        r = sh_result("env NIX_SHOW_STATS=1 NIX_SHOW_STATS_PATH=$stats time -f %M nix-instantiate -E $expr")
        if r.code:
            fail(r.err)
        run = {"wall": now() - start, "rss": int(r.err.splitlines()[-1])}
        runs.append(run | from_json(read(stats)))
    best = sorted(runs, key = lambda r: r["wall"])[0]
    return {
        "case": case,
        "side": side,
        "wall_s": _round2(best["wall"]),
        "cpu_s": _round2(best["cpuTime"]),
        "rss_MB": best["rss"] // 1024,
        "thunks": best["nrThunks"],
        "attrs": best["sets"]["elements"],
        "calls": best["nrFunctionCalls"],
    }

def evaluate(*, rounds = 3, each = "jq,zstd,curl,cmake,git,cpython314", save = ""):
    """measures the evaluation of repkgs and of nixpkgs

    -n, --rounds N: the best of N runs counts
    --each NAMES: packages to measure alone, with commas between them
    --save FILE: writes the rows as JSON"""
    pairs = from_json(sh_out("nix-instantiate --eval --json --strict -E $expr", expr = "(import %s).pairs" % beside("eval.nix")))
    aliases = " ".join(["%s=%s" % (p["our"], p["np"]) for p in pairs if p["our"] != p["np"]])
    print("%d packages on both sides, aliases: %s" % (len(pairs), aliases))
    ours = [p["our"] for p in pairs]
    order = sh_out("printf '%s\\n' $ours | shuf").splitlines()
    cases = [("set", ours)]
    cases += [("pkg:" + p, [p]) for p in each.split(",")]
    cases += [("first:%d" % k, order[:k]) for k in (1, 5, 10, 25, 50, 100, len(order))]
    tmp = mktemp("-d")
    rows = [_measure(case, side, names, rounds, tmp + "/stats") for case, names in cases for side in ("ours", "theirs")]
    rm("-rf", tmp)
    print(table(rows))
    mine, theirs = rows[0], rows[1]
    ratios = [{"key": k, "ratio": int(theirs[k] / v * 10 + 0.5) / 10.0} for k, v in mine.items() if k not in ("case", "side")]
    print(table(ratios).partition("\n")[2])
    if save:
        write(save, to_json(rows, indent = 2))

def main():
    cli(evaluate, short = {"n": "rounds"})
