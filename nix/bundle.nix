# bundle drv: a package's output as one self-contained tree (builder/bundle.star), for
# `repkgs bootstrap`. Nix supplies the closure and checks that no store reference is left.
{
  nu,
  rig,
  tools,
  tree,
}:
drv:
let
  # TRANSITION: as in package.nix, packages in $RIG_PKGS use rig, all others nu (builder/bundle.nu)
  viaRig = builtins.elem (builtins.parseDrvName drv.name).name (
    builtins.filter builtins.isString (builtins.split " " (builtins.getEnv "RIG_PKGS"))
  );
  script =
    name:
    builtins.path {
      path = tree + "/${name}";
      inherit name;
    };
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
  builder = if viaRig then "${rig}/bin/rig" else "${nu}/bin/nu";
  args =
    if viaRig then
      [ "${starTree}/bundle.star" ]
    else
      [
        "--no-config-file"
        "--include-path=${tree}"
        (script "bundle.nu")
      ];
  package = drv;
  exportReferencesGraph.closure = [ drv ];
  outputChecks.out.allowedReferences = [ ];
  PATH = builtins.concatStringsSep ":" (map (t: "${t}/bin") tools);
}
