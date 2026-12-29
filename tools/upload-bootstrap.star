#!/usr/bin/env -S rig tool
# For cpus upstream ships no binaries for: cross build our own `<pkg>` from this machine, upload
# its store path as a nar to the GitHub release `bootstrap-<pkg>-<version>` and add a
# `<cpu>` source to pkgs/*/<pkg>-bootstrap/sources.toml. The riscv64 set then fetches it like an
# upstream tarball (fixed-output, no dependency on this machine's derivations).
#   tools/upload-bootstrap.star jdk [--cpus riscv64] [--repo Mic92/repkgs] [--store-path /nix/store/…]
load("./release.star", "nar", "upload")

def upload_bootstrap(*pkgs, cpus = "riscv64", repo = "Mic92/repkgs", store_path = ""):
    """uploads the output of each package as the source of <pkg>-bootstrap

    --cpus A,B: for these
    --repo OWNER/NAME: holds the releases
    --store-path PATH: already built (on another machine, `nix copy`ed here), so build nothing"""
    root = beside("..")
    tmp = getenv("TMPDIR", "/tmp")
    commit = sh_out("git -C $root rev-parse --short HEAD")
    for pkg in pkgs:
        toml = glob("%s/pkgs/*/%s-bootstrap/sources.toml" % (root, pkg))
        if not toml:
            fail("no package %s-bootstrap" % pkg)
        version = from_json(sh_out("nix-instantiate --eval --strict --json $root -A $pkg.version"))
        built = []
        for cpu in cpus.split(","):
            log("building %s %s for %s" % (pkg, version, cpu))

            # .bundle: the output with its foreign libraries copied in and no store references
            # (builder/bundle.star), what a `prebuilt = true` package unpacks
            out = store_path or sh_out(
                "nix-build -E $expr --no-out-link",
                expr = 'with import %s/nix/set.nix { platform = "%s-linux"; }; bundle pkgs.%s' % (root, cpu, pkg),
            )
            file = "%s/%s-%s-%s-linux.nar.xz" % (tmp, pkg, version, cpu)
            built.append(dict(file = file, source = dict(
                key = cpu,
                url = "https://github.com/%s/releases/download/bootstrap-%s-{version}/%s-{version}-%s-linux.nar.xz" % (repo, pkg, pkg, cpu),
                hash = nar(out, file),
                name = pkg,
            )))
        tag = "bootstrap-%s-%s" % (pkg, version)
        notes = "%s %s cross built by repkgs commit %s, for cpus upstream has no binaries for" % (pkg, version, commit)
        upload(repo, tag, notes, [b["file"] for b in built])

        keys = [b["source"]["key"] for b in built]
        text = read(toml[0])
        old = from_toml(text)
        new = [s for s in old["source"] if s["key"] not in keys] + [b["source"] for b in built]
        write(toml[0], to_toml(old | {"source": new}, like = text))
        log("%s: uploaded %s, wrote %s" % (tag, ", ".join(keys), toml[0]))

def main():
    cli(upload_bootstrap)
