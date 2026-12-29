# repkgs dev: no second description of a build. The derivation's own `rig build main.star` runs with
# arguments: `start` is prepare and the setups, `phase <name>` one phase (builder/main.star, _dev).
# The shell is `sh` with the environment of the build.
# The .drv is unresolved, so structuredAttrs holds CA placeholders where input paths go:
# resolve-placeholders computes them as Nix does and substitutes the realised paths, which is
# the part nix-shell on the .drv cannot do
use nix.nu *

# CA inputs are placeholders until Nix resolves the derivation: realise the inputs, compute
# "/" + nix32(sha256("nix-upstream-output:<drv hash>:<name>[-<out>]")) for each. A dynamic
# derivation input's placeholder is the one left over, a package has at most one
def resolve-placeholders [v: record, attrs_json: string]: nothing -> record {
  let inputs = ($v.inputs.drvs | transpose drv want | each {|i|
    # newer nix prints inputs as store basenames
    let drv = ("/nix/store" | path join ($i.drv | path basename))
    let dyn = ($i.want.dynamicOutputs | transpose o w | each {|d| $"($drv)^($d.o)^($d.w.outputs | str join ',')" })
    {drv: $drv, static: (if ($i.want.outputs | is-empty) { [] } else { [$"($drv)^($i.want.outputs | str join ',')"] }), dyn: $dyn}
  })
  let built = (^nix ...$XP build --no-link --json ...(cache-args) ...($inputs.static | flatten) ...($inputs.dyn | flatten) | from json)
  let static = ($built | where ($it.drvPath | describe) == "string" | each {|b|
    let hash = ($b.drvPath | path basename | str substring 0..<32)
    let name = ($b.drvPath | path parse | get stem | str substring 33..)
    $b.outputs | transpose out path | each {|o|
      let out_name = (if $o.out == "out" { $name } else { [$name $o.out] | str join "-" })
      {clear: (["nix-upstream-output" $hash $out_name] | str join ":"), path: $o.path}
    }
  } | flatten)
  # one nix eval for all hashes
  let list = ($static.clear | each {|s| $'"($s)"' } | str join " ")
  let ph = r#'map (s: "/" + builtins.convertHash { hash = builtins.hashString "sha256" s; hashAlgo = "sha256"; toHashFormat = "nix32"; })'#
  let phs = (^nix ...$XP eval --json --expr $"[($list)]" --apply $ph | from json)
  let known = ($phs | zip $static.path | into record)
  let dynamic = ($built | where ($it.drvPath | describe) != "string" | each {|b| $b.outputs | values } | flatten)
  let left = ($attrs_json | parse -r r#'(/[0-9a-df-np-sv-z]{52})\b'# | get capture0 | uniq | where $it not-in ($known | columns))
  if ($left | length) != ($dynamic | length) { fail $"placeholders left unresolved: ($left)" }
  $known | merge ($left | zip $dynamic | into record)
}

# lay out <top> like the sandbox: .attrs.json with outputs under <top>/outputs, and bin/ with the
# commands `phases` and `phase`. Kept per .drv: same drv, nothing to do
def dev-tree [d: string, top: string]: nothing -> nothing {
  let stamp = $"($top)/drv"
  if ($stamp | path exists) and (open --raw $stamp) == $d { return }
  let show = (^nix ...$XP derivation show $d | from json)
  let v = ($show | get -o derivations | default $show | values | first)
  let raw = ($v.structuredAttrs | to json)
  let map = (resolve-placeholders $v $raw)
  let resolve = {|text| $map | transpose ph path | reduce -f $text {|m, acc| $acc | str replace -a $m.ph $m.path } }
  let attrs = (do $resolve $raw | from json)
  let rig = (do $resolve ([$v.builder ...$v.args] | str join " "))
  mkdir $"($top)/outputs" $"($top)/bin"
  let outputs = ($v.outputs | columns | each {|o| [$o $"($top)/outputs/($o)"] } | into record)
  # `package` is where prepare points c.out on a second entry: the same prefix a first entry installs to
  $attrs | upsert outputs $outputs | upsert package $"($top)/prefix" | to json | save -f $"($top)/.attrs.json"
  for c in [start phases phase] {
    $"#!/bin/sh\nexec ($rig) ($c) \"$@\"\n" | save -f $"($top)/bin/($c)"
    chmod +x $"($top)/bin/($c)"
  }
  $d | save -f $stamp
}

# the package's build by hand in a tree that stays (tools/repkgs/README.md)
export def "main dev" [
  --for: string # platform
  --fresh # remove the tree first
  --reset # unpack and patch the source again, keep the rest
  attr: string
  ...cmds: string # shell text to run instead of an interactive shell
]: nothing -> nothing {
  let top = ($env.XDG_CACHE_HOME? | default $"($env.HOME)/.cache") | path join repkgs dev $"($attr)-($for | default native)"
  if $fresh { rm -rf $top }
  if $reset { rm -rf $"($top)/source" $"($top)/build" $"($top)/outputs" }
  mkdir $top
  # rooted: with keep-outputs the .drv holds the inputs while the tree exists
  let d = (^nix-instantiate (root) ...$XP -A $attr ...(platform-arg $for) --add-root $"($top)/drv-root" --indirect | str trim)
  dev-tree ($d | path expand) $top
  let sock = (jigd-socket)
  let sandbox = {NIX_BUILD_TOP: $top, NIX_ATTRS_JSON_FILE: $"($top)/.attrs.json", NIX_STORE: "/nix/store"}
    | merge (if $sock == null { {} } else { {JIG_SOCK: $sock} })
  cd $top
  ^env -i ...(pairs $sandbox) $"($top)/bin/start"
  let build = (open $"($top)/env.json")
  let vars = ($build | merge $sandbox | merge {PATH: $"($top)/bin:($build.PATH)", TERM: ($env.TERM? | default dumb), PS1: $"($attr)$ "})
  cd (open $"($top)/dev.json" | get start)
  if ($cmds | is-empty) {
    print $"repkgs dev: (pwd). `phases` lists them, `phase <name>` runs one"
    ^env -i ...(pairs $vars) /bin/sh -i
  } else {
    ^env -i ...(pairs $vars) /bin/sh -ec ($cmds | str join " ")
  }
}

def pairs [vars: record]: nothing -> list<string> { $vars | transpose k v | each {|p| $"($p.k)=($p.v)" } }
