# A package's `features`: options that package.nix declares and whose values it reads back
#
#   features = {
#     tls = { values = [ "openssl" "gnutls" "none" ]; default = "openssl"; doc = "TLS backend"; };
#     http3 = { default = false; };
#     codecs = { default = [ "opus" ]; doc = "…"; };
#   };
#   dependencies = on (features.tls != "none") [ pkgs.${features.tls} ];
#
# The default gives the type (bool, string, list or int). `values` limits a string, or each element of a list.
# `overrides.<pkg>.features` wins over the set-wide `features`, which wins over the default. A value of the
# wrong type is an error, and so is an unknown name in `overrides`. An unknown name in the set-wide `features`
# is ignored
let
  inherit (builtins)
    all
    attrNames
    elem
    isList
    intersectAttrs
    mapAttrs
    typeOf
    ;
  check =
    pkg: decl: given:
    mapAttrs (
      n: v:
      let
        d = decl.${n};
      in
      if typeOf v != typeOf d.default then
        throw "${pkg}: feature ${n} wants a ${typeOf d.default}, got a ${typeOf v}"
      else if d ? values && !(all (x: elem x d.values) (if isList v then v else [ v ])) then
        throw "${pkg}: feature ${n} = ${toString v}, not among ${toString d.values}"
      else
        v
    ) given;
in
{
  # `decl` is the package's declaration, `global` the set-wide values, `local` the ones from
  # overrides.<pkg>.features
  resolve =
    pkg: decl: global: local:
    let
      defaults = mapAttrs (_: d: d.default) decl;
      g = intersectAttrs decl global;
      unknown = attrNames (removeAttrs local (attrNames decl));
    in
    if decl == { } && local == { } then
      { }
    else if unknown != [ ] then
      throw "${pkg}: unknown features ${toString unknown} (has: ${toString (attrNames decl)})"
    else
      defaults // check pkg decl g // check pkg decl local;
}
