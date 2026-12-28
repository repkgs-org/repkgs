# Port of builder/fetch/dyn-drv.nu: derivations written through `jig nix-store`.


def add_drv(name, drv, refs):
    return sh_out(
        'printf %s "$json" | jig nix-store add-drv "$name".drv "$@"',
        json=to_json(drv),
        name=name,
        *refs,
    )


# "sha512-<base64> sha1-…" (SRI, possibly several) -> the first
def parse_sri(text):
    sri = text.split()[0]
    algo, b64 = sri.split("-", 1)
    return dict(algo=algo, hex=base64_to_hex(b64), sri=sri)


# One builtin:fetchurl derivation for each row {file, url, integrity | sha256}, adds drv and out
def fetchurls(rows):
    if not rows:
        return []
    req = []
    for r in rows:
        h = (
            parse_sri(r["integrity"])
            if r.get("integrity")
            else dict(algo="sha256", hex=r["sha256"].lower(), sri=r["sha256"])
        )
        req.append(
            dict(name=re_sub("^\\.|[^A-Za-z0-9+._?=-]", "_", r["file"]), url=r["url"])
            | h
        )
    made = from_json(
        sh_out('printf %s "$json" | jig nix-store fetchurls', json=to_json(req))
    )
    return [r | dict(drv=m["drv"], out=m["out"]) for r, m in zip(rows, made)]


# `assemble` is still nu, so that the derivation is the same as the one of dyn-drv.nu
def collect(name, layout, inputs, assemble):
    seed = getenv("seed")
    drv = dict(
        name=name,
        system=getenv("system"),
        builder=seed + "/bin/nu",
        args=["-c", assemble],
        outputs={"out": {"hashAlgo": "r:sha256"}},
        inputDrvs={d: ["out"] for d in inputs},
        inputSrcs=[seed],
        env={
            "__json": to_json(
                dict(
                    name=name,
                    system=getenv("system"),
                    outputs=["out"],
                    seed=seed,
                    layout=layout,
                )
            )
        },
    )
    path = add_drv(name, drv, [seed] + inputs)
    log("%s: %d entries, %d inputs -> %s" % (name, len(layout), len(inputs), path))
    sh('jig nix-store submit "$path" out', path=path)


def json_file(to, value):
    return dict(write=to_json(value, indent=2), to=to)
