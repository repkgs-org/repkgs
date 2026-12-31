# bundle drv: a package's output as one self-contained tree (builder/bundle.star), for
# `repkgs bootstrap`. Nix supplies the closure and checks that no store reference is left.
{
  rig,
  tools,
  tree,
}:
drv:
let
  # bundle.star loads core.star, which loads its neighbours
  starTree = builtins.path {
    path = tree;
    name = "build";
    filter = p: type: type == "directory" || builtins.match ".*\\.star" p != null;
  };
in
derivation {
  name = "${drv.name}-bundle";
  inherit (drv) system;
  __structuredAttrs = true;
  __contentAddressed = true;
  outputHashMode = "recursive";
  outputHashAlgo = "sha256";
  builder = "${rig}/bin/rig";
  args = [ "${starTree}/bundle.star" ];
  package = drv;
  exportReferencesGraph.closure = [ drv ];
  outputChecks.out.allowedReferences = [ ];
  PATH = builtins.concatStringsSep ":" (map (t: "${t}/bin") tools);
}
