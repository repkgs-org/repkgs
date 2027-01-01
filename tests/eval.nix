# nix-build tests/eval.nix: mistakes that evaluation has to reject. The correct twin of each shows that it is not
# rejected for another reason
{
  system ? builtins.currentSystem,
}:
let
  setWith = args: import ../nix/set.nix ({ inherit system; } // args);
  set = setWith { };
  evaluates = p: (builtins.tryEval p.drvPath).success;
  case =
    what: make: good: bad:
    if !(evaluates (make good)) then
      throw "eval: ${what}: the correct one is rejected"
    else if evaluates (make bad) then
      throw "eval: ${what}: the mistake is accepted"
    else
      true;
  ripgrepWith = sys: (setWith { overrides.ripgrep.sys.set = sys; }).pkgs.ripgrep;
  zlibWith =
    cmake:
    (setWith {
      overrides.zlib = { inherit cmake; };
    }).pkgs.zlib;
  projectWith =
    overrides:
    (set.pkgs.cpython.project {
      src = ./builder/pyproject/src;
      inherit overrides;
    }).package;

  sysLibs = builtins.fromJSON (builtins.readFile ../builder/sys-libs.json);
  entries = builtins.concatMap builtins.attrValues (
    builtins.attrValues (removeAttrs sysLibs [ "absent" ])
  );
  named = builtins.concatMap (e: (if e ? pkg then [ e.pkg ] else [ ]) ++ e.tools or [ ]) entries;
  # Every name is either a package or in `absent`, never both
  wrong = builtins.filter (n: set.pkgs ? ${n} == builtins.elem n sysLibs.absent) (
    named ++ sysLibs.absent
  );
in
assert wrong == [ ] || throw "sys-libs.json: `absent` is wrong about ${toString wrong}";
assert case "sys names no package" ripgrepWith [ "pcre2" "jemalloc" ] [ "pcre3" ];
assert case "deps for a build system without them" zlibWith { flags.set = [ ]; } {
  deps.set = null;
};
assert case "an unknown key in overrides of a python project" projectWith { tproj.patches = [ ]; } {
  tproj.patchs = [ ];
};
assert case "an override for a python package that is not locked" projectWith { tproj.run = ""; } {
  nosuch.run = "";
};
derivation {
  name = "check-eval";
  inherit system;
  builder = "${set.bootstrap.seed}/bin/sh";
  args = [
    "-c"
    ": >$out"
  ];
}
