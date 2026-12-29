# rig before the set has a Go compiler: the upstream Go that go-bootstrap pins, a POSIX sh and
# bsdtar, nothing else. The output is content-addressed, so a new Go that makes the same binary
# rebuilds nothing after it.
#   nix-build pkgs/ri/rig/build.nix
{
  system ? builtins.currentSystem,
  seed ?
    (import ../../../nix/sources.nix { unpacker = null; } ../../se/seed/sources.toml).fetch
      system,
  # outside the set (treefmt.nix, shell.nix, the seed's own build) these come from nixpkgs
  sh ? "${seed}/bin/sh",
  bsdtar ? "${seed}/bin/bsdtar",
  # an unpacked Go tree to use in place of the archive, for systems go-bootstrap has none for
  goroot ? null,
}:
let
  inherit (builtins)
    concatStringsSep
    elemAt
    filter
    fromTOML
    genList
    isString
    match
    readFile
    replaceStrings
    split
    stringLength
    substring
    ;
  fetchurl = import <nix/fetchurl.nix>;

  goArchive =
    let
      m = match "([^-]*)-(.*)" system;
    in
    (import ../../../nix/sources.nix { unpacker = null; } ../../go/go-bootstrap/sources.toml).fetch
      "archive-${elemAt m 1}-${elemAt m 0}";

  # only what `go build` reads: tests and testdata do not rebuild rig
  source = builtins.path {
    path = ./src;
    name = "rig-src";
    filter =
      p: type:
      let
        base = baseNameOf p;
      in
      if type == "directory" then
        base != "testdata"
      else
        base == "go.mod"
        || base == "go.sum"
        || match ".*\\.go" base != null && match ".*_test\\.go" base == null;
  };

  # A line of go.sum is one file of the proxy: "<module> <version> h1:…" the .zip and
  # "<module> <version>/go.mod h1:…" the .mod. Its h1: is no file hash: go checks that one, the
  # sha256 is in locks/go.toml
  locks = (fromTOML (readFile ../../../locks/go.toml)).go;
  chars = s: genList (i: substring i 1 s) (stringLength s);
  upper = chars "ABCDEFGHIJKLMNOPQRSTUVWXYZ";
  lower = chars "abcdefghijklmnopqrstuvwxyz";
  # the proxy's spelling: "BurntSushi" -> "!burnt!sushi"
  proxyCase = replaceStrings upper (map (c: "!${c}") lower);
  moduleFile =
    line:
    let
      m = match "([^ ]+) ([^ /]+)(/go\\.mod)? h1:.*" line;
      path = elemAt m 0;
      version = elemAt m 1;
      ext = if elemAt m 2 == null then "zip" else "mod";
      key = "${path}@${version}";
      to = "${proxyCase path}/@v/${proxyCase version}.${ext}";
    in
    if m == null then
      throw "pkgs/ri/rig/src/go.sum: cannot read the line '${line}'"
    else
      {
        inherit to;
        file = fetchurl {
          url = "https://proxy.golang.org/${to}";
          name = replaceStrings [ "/" "~" ] [ "_" "_" ] "${path}-${version}.${ext}";
          hash =
            locks.${key}.${ext} or (throw "locks/go.toml has no ${ext} of ${key}: run `uptrack lock rig`");
        };
      };
  modules = map moduleFile (filter (l: isString l && l != "") (split "\n" (readFile ./src/go.sum)));
in
derivation {
  name = "rig";
  inherit system source;
  builder = sh;
  args = [ ./build.sh ];
  inherit bsdtar;
  goArchive = if goroot == null then goArchive else "";
  goroot = if goroot == null then "" else goroot;
  # sh and bsdtar have no mkdir: bsdtar makes the proxy tree from an mtree list of its files
  proxy =
    "#mtree\n" + concatStringsSep "\n" (map (m: "proxy/${m.to} type=link link=${m.file}") modules);
  __contentAddressed = true;
  outputHashMode = "recursive";
  outputHashAlgo = "sha256";
}
