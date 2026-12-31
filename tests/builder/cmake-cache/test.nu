# cmake.nu internal-entries reads CMakeCache.txt the way cmake writes it (cmCacheManager::OutputKey/OutputValue),
# and configure keys the probe results on cmake's command line
use systems/cmake.nu [configure internal-entries]
use checks.nu *

let cache = ('# comment
//help text
FOO:INTERNAL=1
BAR:STRING=not internal
"odd:key":INTERNAL=a=b;c
TRAIL:INTERNAL=' + "'v '" + '
P:INTERNAL=/nix/store/x/include;/nix/store/y/include
E:INTERNAL=
CR:INTERNAL=z' + "\r\n")
let got = (internal-entries $cache)
assert "only INTERNAL entries" (($got | get k) == [FOO "odd:key" TRAIL P E CR])
assert "quoted key with a colon" (($got | where k == "odd:key").0.v == "a=b;c")
assert "single quotes around a trailing blank removed" (($got | where k == TRAIL).0.v == "v ")
assert "paths and lists verbatim" (($got | where k == P).0.v == "/nix/store/x/include;/nix/store/y/include")
assert "empty value" (($got | where k == E).0.v == "")
assert "trailing CR dropped" (($got | where k == CR).0.v == "z")

# configure with stand-ins for cmake and jig: the key it asks jigd for
let dir = (mktemp -d)
mkdir $"($dir)/bin" $"($dir)/src" $"($dir)/build"
"project(x)\n" | save $"($dir)/src/CMakeLists.txt"
let sh = (which sh | get 0.path)
$"#!($sh)\n: > CMakeCache.txt\n" | save $"($dir)/bin/cmake"
$"#!($sh)\n[ $2 = put ] || { echo $3 > ($dir)/key; exit 1; }\n" | save $"($dir)/bin/jig"
^chmod +x $"($dir)/bin/cmake" $"($dir)/bin/jig"
$env.PATH = ($env.PATH | prepend $"($dir)/bin")
$env.PKGS_CC = "{}"
let key = {|given|
  $env.PKGS_CTX = {
    spec: {cmake: ({root: ".", defs: {A: true}, generator: Ninja, flags: []} | merge $given)}
    out: /out, dest: /out, njobs: 1, deps: [], roots: [], src: $"($dir)/src", build: $"($dir)/build", testsRun: true, cache: true
    platform: {sysroot: /sysroot, cross: false, os: linux, emulator: []}
  }
  cd $"($dir)/build"
  configure
  open --raw $"($dir)/key"
}
let base = (do $key {})
assert "equal command lines share a key" ((do $key {}) == $base)
for given in [{defs: {A: false}} {flags: [--fresh]} {generator: "Unix Makefiles"}] {
  assert $"another key with ($given | to nuon)" ((do $key $given) != $base)
}
done
