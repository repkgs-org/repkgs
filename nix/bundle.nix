# A package's output as one self-contained tree (builder/bundle.luau), for `repkgs bootstrap`. Nix supplies the
# closure and checks that no store reference is left
{
  luau,
  tools,
  tree,
}:
let
  # bundle.luau only requires modules at the top level of builder/
  modules = builtins.path {
    path = tree;
    name = "bundle";
    filter = p: type: type == "regular" && builtins.match ".*\\.luau" p != null;
  };
in
drv:
derivation {
  name = "${drv.name}-bundle";
  inherit (drv) system;
  __structuredAttrs = true;
  __contentAddressed = true;
  outputHashMode = "recursive";
  outputHashAlgo = "sha256";
  builder = "${luau}/bin/luau-host";
  args = [ "${modules}/bundle.luau" ];
  package = drv;
  exportReferencesGraph.closure = [ drv ];
  outputChecks.out.allowedReferences = [ ];
  PATH = builtins.concatStringsSep ":" (map (t: "${t}/bin") tools);
}
