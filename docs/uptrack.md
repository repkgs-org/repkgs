# uptrack

The update tool for this tree and others. Designed after reading nixpkgs-update, nix-update,
llm-agents.nix's updater, Renovate, and the distro tools (Debian uscan, Fedora Anitya, Arch
nvchecker, Homebrew livecheck, Guix refresh).

## Lessons taken

- Machine-written state lives in a data file next to the package and Nix only reads it
  (llm-agents). Never edit Nix source (nixpkgs-update's regex rewriters and skip lists are the
  cost of doing so).
- Where versions come from is inferred from the source identity, configuration is the exception
  (nix-update, livecheck, guix refresh).
- Separate "list releases" from "compare versions" (Renovate's datasource and versioning axes).
  Renovate's third axis, file managers, is unnecessary when we own the metadata format.
- Keep a persistent dashboard and libyear, not only PRs (Renovate). Put build evidence in the PR
  (nixpkgs-update). Use OSV by purl for advisories instead of NVD/CPE guessing. Treat Repology as
  a second opinion, not the driver.
- Dynamic derivations already removed vendor hashes, so nothing of nixpkgs-update's fake-hash
  rebuilds or nix-update's `cargoHash` handling is needed.
- Some packages need code. In llm-agents 34 of 186 have an `update.py` (median 80 lines) for
  reasons no schema covers: APT indexes with GPG, a second pin read from inside the new source,
  lock files below the root, lockfile surgery. Code must be a first-class part of the pipeline.
- At scale the expensive part is polling. It must be one batched, cached pass that never runs
  per-package code.

## Metadata: `sources.toml`

One file per package. Humans write `[upstream]`, `[[source]].url`, `[watch]`, `[locks]`. The
tool writes `hash` and `[pin]`. Nix reads it with `fromTOML`.

```toml
[upstream]
purl = "pkg:github/sharkdp/fd"     # identity; picks datasource and default versioning
# allow = ">=10,<11"
# prerelease = false   every = "30d" (minimum release age)   group = "llvm"
# cpe = "cpe:2.3:a:haxx:curl"      only for NVD lookups where OSV has no coverage (C projects)
# frozen = "last release 2009"     instead of purl: dead upstream, never polled
# relocks = ["hackage"]            applying this package re-solves every [locks] of that ecosystem

[[source]]
key = "default"                    # free-form: default, x86_64-linux, docs…
url = "https://github.com/sharkdp/fd/archive/refs/tags/v{version}.tar.gz"  # the canonical one, nix/mirrors.nix adds fallbacks by prefix
hash = "sha256-…"                  # tool; NAR hash of the unpacked tree (--strip-components 1), fetch+unpack is one FOD
# unpack = false                   # keep the file as is (single files); hash is then the flat sha256
# frozen = "distro build"          # this url does not follow [pin]: no {placeholder} needed, rehash keeps its hash
# lock_dirs = [".", "tools/x"]     # where the lock files behind `sys` are, if not only at the top

[pin]                              # tool
version = "10.5.0"
date = "2025-05-18"                # release date: libyear, `every`
sys = ["jemalloc"]                 # our libraries the lock files in the source can link (builder/sys_libs.luau). nix/package.nix adds those the set has as dependencies
# file = "25.0.4.1_1"              # anything else a resolve hook returned. Every key here is a {key} in urls. uptrack does not update the package when no hook returns it

[watch]                            # optional; default is the purl's datasource
# url = "…/LATEST"  pattern = "v([0-9.]+)/"   |  purl = "pkg:npm/x". A pattern is one of Luau: %d, and %. for a dot

[locks]                            # dependency hashes to record in the repo-wide locks/<eco>.toml
# go = "."                         # dir in the source holding go.sum (`uptrack lock`, and on apply)
```

`package.nix` keeps behaviour only:

```nix
{ package }:
package {
  name = "fd";
  uses = [ "cargo" ];
}
```

TOML rather than JSON for comments and stable diffs. One file rather than attributes in Nix so
that listing a whole tree is a glob, and so the same file works in repos without Nix.

## Pipeline

```
discover → resolve → decide → apply → verify
```

**discover** globs `sources.toml`, validates (unknown keys are errors that list the known ones).

**resolve** is the only stage that asks upstreams for versions (**apply** downloads the sources). The
requests of all packages run in parallel: GitHub's REST API per repository, the JSON endpoints of the
registries, and the page of `[watch] url`. The cache under `$XDG_CACHE_HOME/uptrack` keeps etag,
last-modified and body per URL, so on an unchanged world `uptrack check` is a few hundred 304s.

**decide** is pure: metadata + candidates + flags → a plan entry `{name, file, from, to, note,
line, candidate, pin, sources}`, without `to` when there is nothing to do. The plan JSON
(`uptrack check --json`) is the interface for CI, reviewers and LLMs. `apply --plan` consumes it
unchanged or edited.
`to` is the newest version of all. When it leaves the release line of the pin, `line` and the note
name the newest releases on that line (postgresql 18.6: `to` 19.0, `line` 18.7), because a security
release can be there. To take one, limit `allow` for that `apply`.

**apply**, only for changed entries: substitute `{version}` into source URLs, prefetch with
`nix store prefetch-file`, write `hash` and `[pin]`, then the **lock** stage for packages with
`[locks]`: fetch the pinned source through the tree (`nix-build -A {name}.src`) and record what
the ecosystem's own lock cannot give Nix in a tree-wide table, `$UPTRACK_LOCKS/<eco>.toml`
(default `<root>/locks/`; another tree points `fetch.goModules { locks = ./its/go.toml; }` at its
own). Today that is `go`: go.sum's `h1:` is a dirhash, so `[go]` maps `module@version` to the
proxy's `.mod`/`.zip` sha256. `hackage` and `luarocks` are version sets: no upstream lock file at
all, so the table holds version and sha256 per package, solved by cabal resp. luarocks. The table is one sorted line per entry and `merge=union` in
.gitattributes, so parallel additions merge textually; `treefmt` re-normalises. Cargo and npm
locks carry file hashes already and need nothing. `uptrack lock [pkg…]` runs the stage alone.
Entries already matching `[pin]` are no-ops, so runs resume.

**verify** runs `nix-build -A {name}` and prints whether it worked, how long it took and the size of
the closure.

## Custom stages

Without an `update.luau` a package needs nothing beyond `sources.toml`: versions come from the
purl's datasource (github, gitlab, pypi, cargo, npm, hackage, gnu, `generic` with `?url=`, and
two vendor feeds: `visualstudio` for the VS release manifest, `applesdk` for the macOS software
update catalog), every `[[source]].url` gets `{version}` and the other `[pin]` keys substituted and
prefetched, verify builds it. That is the path for most packages.
`pkgs/xx/<name>/update.luau` exists only to replace a stage. It returns a table with any of:

```lua
resolve = function(b, package) … end  -- → {{version, tag?, date?, prerelease?, url?, sha256?, …}…}, extra keys land in [pin]
files   = function(b, entry) … end    -- → {["relative path"] = content}, written after the pin
verify  = function(b, package) … end  -- → {verified, took, log?, …} instead of nix-build
```

The modules of uptrack are there with `require("../../up/uptrack/src/datasource")`, `b` is the host of the
builder (builder/types.luau). `resolve` only asks through `http.get` and computes: it runs together with those of
all packages and again from its start when an answer has come. Hooks never write files themselves. Anything else in
the table is an error. `uptrack list` shows which stages a package overrides. Examples: `pkgs/ll/llvm/update.luau`
has `files` to regenerate the per-cpu compiler-rt source lists from the new tarball,
`pkgs/ru/rust-bootstrap/update.luau` has `resolve` so the bootstrap compiler is the one rust's `src/stage0` names,
not the newest.

## CLI

`uptrack --help` lists the commands with their options, `uptrack <command> --help` describes one.

uptrack is Luau in `pkgs/up/uptrack/src/` and runs in luau-host, with curl, bsdtar and nix from PATH. An edit of
sources.toml changes the lines of `hash` and `[pin]`, the others stay with their comments. Not built:
reports and grouped updates ([plan.md](plan.md)).
