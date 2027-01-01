# Reads a sources.toml (docs/uptrack.md). `expand` has to match the function of the same name in
# pkgs/up/uptrack/src/pipeline.luau. For a version without a dot they
# differ: {minor} is "" here and "0" there.
# `fetcher` is { luau, curl, bsdtar } and runs builder/fetch/source.luau. Without a fetcher only .nar files (the
# seed) and sources with `unpack = false` work, which is enough to build the fetcher itself
{
  fetcher ? null,
  system ? null,
}:
let
  fetchurl = import <nix/fetchurl.nix>;
  mirrors = import ./mirrors.nix;
  producers = import ./producers.nix;
  inherit (builtins)
    attrNames
    filter
    concatMap
    substring
    stringLength
    ;
  hasPrefix = p: s: substring 0 (stringLength p) s == p;
  # The URL followed by its mirrors. Mirrors are indexed by host, so most URLs cost one lookup, not a scan
  byHost = builtins.groupBy (p: builtins.elemAt (builtins.match "https://([^/]*)/.*" p) 0) (
    attrNames mirrors
  );
  withMirrors =
    url:
    let
      host = builtins.match "https://([^/]*)/.*" url;
      prefixes = if host == null then [ ] else byHost.${builtins.elemAt host 0} or [ ];
    in
    [ url ]
    ++ concatMap (p: map (m: m + substring (stringLength p) (-1) url) mirrors.${p}) (
      filter (p: hasPrefix p url) prefixes
    );
  fetchCommon = {
    inherit system;
    builder = "${fetcher.luau}/bin/luau-host";
    args = [
      "${producers}/fetch/main.luau"
      "source"
      producers
    ];
    PATH = "${fetcher.curl}/bin:${fetcher.bsdtar}/bin";
    outputHashMode = "recursive";
    preferLocalBuild = true;
    impureEnvVars = [
      "http_proxy"
      "https_proxy"
      "ftp_proxy"
      "all_proxy"
      "no_proxy"
    ];
  };
  # Strips one extension, and a ".tar" before it
  stripExt =
    name:
    let
      m = builtins.match "((.*)\\.tar|(.*))\\.[a-z0-9]+" name;
    in
    if m == null then
      name
    else if builtins.elemAt m 1 != null then
      builtins.elemAt m 1
    else
      builtins.elemAt m 2;
  # ".../llvm-project-21.1.8.src.tar.xz" -> "llvm-project-21.1.8.src". Tag archives on GitHub get the name of
  # the repository: "fd-v10.5.0"
  urlName =
    url:
    let
      base = stripExt url;
      gh = builtins.match "https://github.com/[^/]+/([^/]+)/archive/refs/tags/(.*)" base;
    in
    builtins.replaceStrings [ "~" ] [ "-" ] (
      if gh != null then "${builtins.elemAt gh 0}-${builtins.elemAt gh 1}" else builtins.baseNameOf base
    );
  # `pin` overrides keys of [pin], and `hashes` maps source keys to new hashes. Both come from package overrides
  read =
    pin: hashes: file:
    let
      t = builtins.fromTOML (builtins.readFile file);
      pinned = if pin == { } then t.pin or { } else (t.pin or { }) // pin;
      version = pinned.version or "";
      tag = pinned.tag or version;
      # Every [pin] key is a placeholder, plus three derived from the version. Building the full table is slow,
      # so URLs with only {version} and {tag} skip it
      expandAll =
        let
          mm = builtins.match "([^.]*)\\.?([^.]*).*" version;
          vars = {
            tag = version;
            version_ = builtins.replaceStrings [ "." ] [ "_" ] version;
            major = builtins.elemAt mm 0;
            minor = builtins.elemAt mm 1;
          }
          // pinned;
        in
        builtins.replaceStrings (map (k: "{${k}}") (builtins.attrNames vars)) (
          map toString (builtins.attrValues vars)
        );
      expand =
        u:
        let
          quick = builtins.replaceStrings [ "{version}" "{tag}" ] [ version tag ] u;
        in
        if builtins.match ".*[{].*" quick == null then quick else expandAll quick;
      sources = t.source or [ ];
      # Most files have a single `default` source and need no table
      byKey =
        let
          plain =
            if builtins.length sources == 1 && (builtins.head sources).key == "default" then
              { default = builtins.head sources; }
            else
              builtins.listToAttrs (
                map (s: {
                  name = s.key;
                  value = s;
                }) sources
              );
        in
        if hashes == { } then
          plain
        else
          builtins.mapAttrs (k: s: if hashes ? ${k} then s // { hash = hashes.${k}; } else s) plain;
      fetch =
        key:
        let
          s = byKey.${key} or (throw "${toString file}: no source '${key}'");
          url = expand s.url;
          # Nix finds a fixed output by name and hash, so a new version with a stale hash only fails when the
          # name changes too. Some URLs have the version in a directory only (json.hpp, bun-linux-x64.zip).
          # `name` keeps the store path of the seed, where a stale hash is not noticed
          follows = !(s ? frozen || t ? upstream.frozen);
          inName = builtins.match ".*[{].*" (builtins.baseNameOf s.url) != null;
          prefix = if follows && !inName then "${version}-" else "";
          name = s.name or (prefix + urlName url);
          isNar = builtins.match ".*\\.nar(\\.[a-z0-9]+)?" url != null;
        in
        # For archives, `hash` is the NAR hash of the unpacked tree. uptrack unpacks with the same module to
        # compute it. Unpacking in the fetch means that builds copy a directory instead of decompressing every
        # time.
        # `unpack = false` and .nar URLs use builtin:fetchurl
        if !(s.unpack or true) || isNar then
          fetchurl {
            inherit url;
            name = s.name or (prefix + builtins.baseNameOf url);
            inherit (s) hash;
            unpack = isNar;
          }
        else
          derivation (
            fetchCommon
            // {
              inherit name;
              urls = withMirrors url;
              outputHash = s.hash;
            }
          );
    in
    {
      inherit version tag fetch;
      # Our libraries that the lock file can link (builder/sys_libs.luau), written by uptrack
      sys = pinned.sys or [ ];
      # Directories with lock files, if not only the top (docs/uptrack.md)
      lockDirs = key: byKey.${key}.lock_dirs or null;
      has = key: byKey ? ${key};
      default = fetch "default";
      # Reads the same file with another pin, for overrides
      repin = pin: hashes: read pin hashes file;
    };
in
read { } { }
