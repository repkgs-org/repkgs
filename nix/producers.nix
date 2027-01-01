# builder/fetch/ and the modules it requires, as a store path. Build systems and the rest of the builder are
# left out, so that editing them does not refetch every lock
let
  modules = builtins.concatStringsSep "|" (
    import ./host-modules.nix
    ++ [
      "pep508"
      "sys_libs"
    ]
  );
in
"${builtins.path {
  path = ../builder;
  name = "producers";
  filter =
    p: _:
    builtins.match ".*/builder/(fetch|fetch/[a-z_]+\\.luau|sys-libs\\.json|(${modules})\\.luau)" p
    != null;
}}"
