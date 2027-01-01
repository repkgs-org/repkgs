# Edits package specs from outside the tree (docs/design.md "Overrides"). `variant pkgs.llvm { … }` in a
# package.nix uses the same verbs
#
#   import ./. { overrides = { jq.autotools.flags.append = [ "--x" ]; }; }
#
# A tree of <package>.<field>….<verb>:
#   set      replaces the value, or creates the field
#   append   adds to the end of a list, prepend to the front
#   merge    merges into an attrset with //
#   remove   drops list elements or attribute names, or the whole field with `true`
#   edit     only on a package: a function spec -> spec, applied last
#   features only on a package: { <feature> = value; } without verbs (nix/features.nix)
#
# Within one node the order is set, remove, merge, prepend and append. merge, append and prepend create a
# missing field. A list `remove` also filters what they add, so a later tree can take back what an earlier one
# added. In dependency lists a string names a package of the final set, and remove matches by package name. A
# list of trees is merged first: for set and edit the last one wins, lists are concatenated, and `remove = true`
# wins over removing elements. Unknown packages, removing a missing field, and verbs that do not fit the type of
# the value are errors
let
  inherit (builtins)
    all
    any
    attrNames
    concatStringsSep
    elem
    filter
    foldl'
    isAttrs
    isList
    isString
    mapAttrs
    typeOf
    zipAttrsWith
    ;
  verbs = [
    "set"
    "append"
    "prepend"
    "merge"
    "remove"
  ];
  isVerbNode = node: isAttrs node && node != { } && all (k: elem k verbs) (attrNames node);

  mergeTrees =
    trees:
    zipAttrsWith (
      name: vals:
      # A field can have the name of a verb (phases.remove) and then holds verb nodes itself
      if elem name verbs && all isVerbNode vals then
        mergeTrees vals
      else if name == "set" || name == "edit" then
        builtins.elemAt vals (builtins.length vals - 1)
      else if name == "features" then
        foldl' (a: b: a // b) { } vals
      else if name == "remove" && any (v: v == true) vals then
        true
      else if name == "append" || name == "prepend" || name == "remove" then
        builtins.concatLists (
          map (v: if isList v then v else throw "overrides: ${name} takes a list, got a ${typeOf v}") vals
        )
      else if name == "merge" then
        foldl' (a: b: a // b) { } vals
      else if all isAttrs vals then
        mergeTrees vals
      else
        throw "overrides: conflicting values at ${name}"
    ) trees;

  depFields = [
    "dependencies"
    "buildDependencies"
  ];
  pname = d: d.pname or d.name or (toString d);

  applyVerbs =
    ctx: path: node: has: old:
    let
      here = concatStringsSep "." path;
      fail = msg: throw "overrides: ${ctx.pkg}.${here}: ${msg}";
      isDeps = builtins.length path == 1 && elem (builtins.head path) depFields;
      resolve = v: if isDeps && isString v then ctx.pkgs.${v} or (fail "no package named ${v}") else v;
      arg =
        verb: want:
        let
          v = node.${verb};
        in
        if want == "list" && isList v then
          map resolve v
        else if want == "set" && isAttrs v then
          v
        else
          fail "${verb} takes a ${want}, got a ${typeOf v}";
      lists = node ? prepend || node ? append;
      drop = node ? remove && node.remove != true;
      dropped =
        if drop then map (r: if isDeps && !isString r then pname r else r) (arg "remove" "list") else [ ];
      keep = d: !(elem (if isDeps then pname d else d) dropped);
      # The value that the other verbs edit
      start =
        if node ? set then
          (if isDeps then arg "set" "list" else node.set)
        else if has && (node.remove or null) != true then
          old
        else if node ? merge then
          { }
        else if lists then
          [ ]
        else if node ? remove then
          (if has then null else fail "remove: no such field")
        else
          fail "no such field (use .set to create it)";
      # Also filters what merge, append and prepend add, so a later tree can take back an earlier one's
      # additions
      afterRemove =
        if !drop then
          start
        else if isList start then
          filter keep start
        else if isAttrs start then
          removeAttrs start dropped
        else
          fail "remove from a ${typeOf start}, expected a list or set";
      afterMerge =
        if !(node ? merge) then
          afterRemove
        else if isAttrs afterRemove then
          afterRemove // removeAttrs (arg "merge" "set") dropped
        else
          fail "merge into a ${typeOf afterRemove}, expected a set";
    in
    if !lists then
      afterMerge
    else if !isList afterMerge then
      fail "append to a ${typeOf afterMerge}, expected a list"
    else
      filter keep (
        (if node ? prepend then arg "prepend" "list" else [ ])
        ++ afterMerge
        ++ (if node ? append then arg "append" "list" else [ ])
      );

  # Walks tree and spec together and returns the edited value. The caller handles `remove = true`
  walk =
    ctx: path: tree: has: old:
    if isVerbNode tree then
      applyVerbs ctx path tree has old
    else if !isAttrs tree then
      throw "overrides: ${ctx.pkg}.${concatStringsSep "." path}: expected a verb (${concatStringsSep " " verbs}), got a ${typeOf tree}"
    else if tree ? edit then
      throw "overrides: ${ctx.pkg}.${concatStringsSep "." path}.edit: edit goes on the package, not a field"
    # A verb name without a verb node as its value was meant as a verb. A field called `remove` is still
    # reachable with phases.remove.set = [ … ]
    else if any (k: elem k verbs && !isVerbNode tree.${k}) (attrNames tree) then
      throw "overrides: ${ctx.pkg}.${concatStringsSep "." path}: mixes verbs (${
        toString (filter (k: elem k verbs && !isVerbNode tree.${k}) (attrNames tree))
      }) with fields (${toString (filter (k: !(elem k verbs) || isVerbNode tree.${k}) (attrNames tree))})"
    else
      let
        cur =
          if has && isAttrs old then
            old
          else if has then
            throw "overrides: ${ctx.pkg}.${concatStringsSep "." path}: is a ${typeOf old}, cannot descend"
          else
            { };
        edited = mapAttrs (k: sub: walk ctx (path ++ [ k ]) sub (cur ? ${k}) (cur.${k} or null)) tree;
        removed = filter (k: tree.${k} == { remove = true; } && builtins.seq edited.${k} true) (
          attrNames tree
        );
      in
      removeAttrs (cur // edited) removed;

  # `variant` in package.nix files uses this too
  applyOne =
    pkgs: name: node: spec:
    if !isAttrs node then
      throw "overrides: ${name}: expected { <field>… }, got a ${typeOf node}"
    else if !builtins.isFunction (node.edit or (s: s)) then
      throw "overrides: ${name}.edit: expected a function spec -> spec, got a ${typeOf node.edit}"
    else
      (node.edit or (s: s)) (
        walk {
          pkg = name;
          inherit pkgs;
        } [ ] (removeAttrs node [ "edit" ]) true spec
      );
  # `<pkg>.features` has plain values that nix/set.nix resolves before the spec exists, so they are left out
  # here
  apply =
    pkgs: tree: name: spec:
    if !(tree ? ${name}) then
      spec
    else if !isAttrs tree.${name} then
      applyOne pkgs name tree.${name} spec
    else
      applyOne pkgs name (removeAttrs tree.${name} [ "features" ]) spec;

  unknown = pkgs: tree: filter (n: !(pkgs ? ${n})) (attrNames tree);
in
{
  merge = trees: if isList trees then mergeTrees trees else trees;
  inherit apply applyOne unknown;
}
