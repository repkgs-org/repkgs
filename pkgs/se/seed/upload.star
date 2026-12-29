#!/usr/bin/env -S rig tool
# Build the seed nar for each system, upload to the GitHub release `seed-<version>` and rewrite
# ./sources.toml. Version comes from build.nix's seed name (seed-<N>-<system>).
# Every system is built on this machine (build.nix cross compiles).
#   pkgs/se/seed/upload.star [--systems x86_64-linux,aarch64-linux,riscv64-linux] [--repo Mic92/repkgs]
load("../../../tools/release.star", "upload")

def upload_seed(*, systems = "x86_64-linux,aarch64-linux,riscv64-linux", repo = "Mic92/repkgs"):
    """builds the seed, uploads it and writes sources.toml

    --systems A,B: for these. The others keep their entry in sources.toml
    --repo OWNER/NAME: holds the releases seed-<N>"""
    toml = beside("sources.toml")
    here = sh_out("nix config show system")
    systems = systems.split(",")
    files, hashes, versions = [], [], []
    for sys in systems:
        log("building seed nar for " + sys)
        out = sh_out("nix-build $nix -A nar --argstr system $sys --argstr buildSystem $here --no-out-link", nix = beside("build.nix"))
        file = glob(out + "/*.nar.xz")[0]
        files.append(file)
        hashes.append(read(out + "/nar-hash").strip())
        versions.append(re_find("/seed-([^-]+)-[^/]+$", file)[1])
    version = versions[0]
    if [v for v in versions if v != version]:
        fail("systems disagree on seed version: " + ", ".join(versions))
    tag = "seed-" + version
    upload(repo, tag, "pkgs bootstrap seed %s, built by pkgs/se/seed/build.nix" % version, files)

    text = read(toml)
    old = from_toml(text)
    new = [
        dict(
            key = sys,
            url = "https://github.com/%s/releases/download/seed-{version}/seed-{version}-%s.nar.xz" % (repo, sys),
            hash = hash,
            unpack = True,
            name = "seed",
        )
        for sys, hash in zip(systems, hashes)
    ]
    kept = [s for s in old["source"] if s["key"] not in systems]
    write(toml, to_toml(old | dict(source = new + kept, pin = dict(version = version)), like = text))
    log("%s: uploaded %s, wrote %s" % (tag, ", ".join(systems), toml))

def main():
    cli(upload_seed)
