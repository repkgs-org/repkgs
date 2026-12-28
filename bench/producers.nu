# builder/fetch/ producers end to end on locks of real-world size (JIG_NIX_STORE_OFFLINE: no daemon).
use fixtures.nu

const BUILDER = path self ../builder
const MARKER_ENV = {python_full_version: "3.13.1", python_version: "3.13", sys_platform: linux, platform_system: Linux, platform_machine: x86_64
  os_name: posix, implementation_name: cpython, implementation_cap: CPython, platform_release: "", extra: ""}

const EVALUATE = 'load("pep508.star", "evaluate"); [evaluate(m, from_json(args[1])) for m in from_json(args[0])]'

def produce [rig: path, script: string, vars: record]: nothing -> nothing {
  with-env $vars { ^$"($rig)/bin/rig" $"($BUILDER)/($script)" o+e>| collect | ignore }
}

export def benches [tmp: path, rig: path]: nothing -> table<name: string, note: string, run: closure> {
  let src = $"($tmp)/psrc"
  mkdir $src
  fixtures cargo-lock 600 | save -f $"($src)/Cargo.lock"
  let go = (fixtures go-sum 900)
  $go.sum | save -f $"($src)/go.sum"
  $go.locks | to toml | save -f $"($tmp)/go-locks.toml"
  let uv = (fixtures uv-lock 300)
  $uv | to toml | save -f $"($src)/uv.lock"
  {project: {name: project, version: "0"}} | to toml | save -f $"($src)/pyproject.toml"
  let vars = {source: $src, root: ".", system: x86_64-linux, cpu: x86_64, pythonVersion: "3.13.1", extras: "", groups: "", sdist: "", git: "", prefer: wheel, environ: "{}"
    seed: /nix/store/xxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxx-seed, jig: /nix/store/xxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxx-jig
    rig: /nix/store/xxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxx-rig, assemble: /nix/store/xxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxx-assemble.star
    locks: $"($tmp)/go-locks.toml"}
  let markers = ($uv.package | get dependencies | flatten | get -o marker | compact)
  [
    {name: "producer/cargo-vendor", note: "600 crates", run: {|| produce $rig fetch/cargo.star $vars }}
    {name: "producer/go-modules", note: "900 modules", run: {|| produce $rig fetch/go.star $vars }}
    {name: "producer/python-deps", note: "300 packages", run: {|| produce $rig fetch/pypi.star $vars }}
    {name: "pep508/evaluate", note: $"($markers | length) markers", run: {|| ^$"($rig)/bin/rig" --path $BUILDER -c $EVALUATE ($markers | to json) ($MARKER_ENV | to json) }}
  ]
}
