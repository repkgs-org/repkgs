# Helpers for package.nix and nix/*.nix, passed as `lib` (`on` and `when` also by themselves). Add a function
# here when a third place needs it. Do not use them in code that runs once per package in nix/package.nix, where
# a call costs thunks that an inline `if` does not
let
  inherit (builtins)
    concatStringsSep
    isAttrs
    ;
in
rec {
  # `++ on platform.cross [ buildPkgs.x ]` or `// on cond { … }`: the value if the condition holds, else an
  # empty list or set. Not for strings
  on =
    cond: v:
    if cond then
      v
    else if isAttrs v then
      { }
    else
      [ ];
  # `POLLER = when (platform.os == "windows") "epoll"` in `cmake.defs` or `meson.defs`: null leaves the
  # definition out. `on` cannot do this because it evaluates the value, and `when platform.cross
  # "${buildPkgs.zig}/bin/zig"` inside zig would then recurse forever
  when = cond: v: if cond then v else null;
  # `per platform.os { linux = "linux"; macos = "macosx"; default = null; }` picks the entry for `key`
  per = key: table: table.${key} or table.default or (throw "no entry for ${key}");
  # For spaces, `toString list` is enough
  join = concatStringsSep;
  lines = join "\n";
}
