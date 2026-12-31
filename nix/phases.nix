# The phases of all packages for `rig check --phases` (pkgs/ri/rig/README.md, The check of files and
# phases), as the check `package-phases` of nix/checks.nix. It builds no package: the texts lose their
# context, so a store path in one is only a name. The modules are files of this repository.
{
  system,
  # name of a platform -> its set
  setFor,
  platforms,
}:
let
  inherit (builtins)
    attrValues
    concatMap
    filter
    fromJSON
    isAttrs
    map
    toJSON
    unsafeDiscardStringContext
    ;
  plain =
    p:
    if isAttrs p then
      {
        inherit (p) name;
        run = unsafeDiscardStringContext p.run;
        vars = fromJSON (unsafeDiscardStringContext (toJSON (p.vars or { })));
      }
    else
      p;
  entries =
    platform:
    map (p: p.phaseCheck // { phases = map plain p.phaseCheck.phases; }) (
      filter (p: p.supported or false) (attrValues (setFor platform))
    );
  rig = import ../pkgs/ri/rig/build.nix { inherit system; };
in
derivation {
  name = "package-phases";
  inherit system;
  __structuredAttrs = true;
  __contentAddressed = true;
  outputHashMode = "recursive";
  outputHashAlgo = "sha256";
  builder = "${rig}/bin/rig";
  args = [ "${./phases.star}" ];
  phases = toJSON (concatMap entries platforms);
}
