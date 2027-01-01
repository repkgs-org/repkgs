# The functions that cpython's package.nix adds to the interpreter:
#   cpython.env { src | lock, … }     an environment with every locked dependency and bin/python3
#   cpython.project { src, … }        { package = the application; devEnv = an environment whose python also
#                                     imports the checkout at $REPKGS_PROJECT }
# Both are pyapp packages with fetch.pythonDeps. Example: tests/builder/pyproject
{
  package,
  fetch,
  pkgs,
  buildPkgs,
  python,
}:
let
  inherit (builtins)
    attrNames
    baseNameOf
    concatLists
    dirOf
    elem
    filter
    fromTOML
    head
    match
    pathExists
    readFile
    ;
  norm = builtins.replaceStrings [ "_" "." ] [ "-" "-" ];
  namedBuild = names: map (n: buildPkgs.${n}) names;
  # By PyPI name: C libraries to link, build tools and config settings (builder/sys_libs.luau)
  table = (builtins.fromJSON (readFile ../builder/sys-libs.json)).python;

  # Returns the package names. A mistake must not pass, because it would silently drop patches
  checkOverrides =
    pname: lockNames: overrides:
    let
      names = attrNames overrides;
      gone = filter (n: !(elem n lockNames)) names;
      unknown = concatLists (
        map (
          n:
          map (k: "${n}.${k}") (
            attrNames (
              removeAttrs overrides.${n} [
                "configSettings"
                "env"
                "patches"
                "prefer"
                "run"
                "sys"
                "tools"
              ]
            )
          )
        ) names
      );
    in
    if gone != [ ] then
      throw "${pname}: overrides for ${toString gone}, which uv.lock does not have"
    else if unknown != [ ] then
      throw "${pname}: unknown fields ${toString unknown} in overrides"
    else
      names;

  # uv.lock has url?rev#sha for git sources but no content hash, so they are fetched here by commit
  gitSources =
    lock:
    concatLists (
      map (
        p:
        let
          m = match "([^?#]+)(\\?[^#]*)?#(.*)" (p.source.git or "");
        in
        if p ? source.git then
          [
            {
              inherit (p) name;
              path = builtins.fetchGit {
                url = head m;
                rev = builtins.elemAt m 2;
                allRefs = true;
              };
            }
          ]
        else
          [ ]
      ) (lock.package or [ ])
    );

  mk =
    mode:
    {
      src, # the project. With `lock` it only provides the name
      lock ? null, # a uv.lock outside of src
      name ? null,
      extras ? [ ],
      groups ? [ ], # PEP 735 dependency groups, not for the packaged application
      prefer ? "wheel", # or "sdist", where the lock file has both
      # By PyPI name: { prefer, sys, tools, patches, env, configSettings, run }. `run` is Luau and runs in the
      # unpacked source
      overrides ? { },
      sys ? [ ], # C libraries by package name, in addition to sys-libs.json
      tools ? [ ], # build tools by package name
      check ? [ ], # modules that must be importable from the result
      env ? { },
      environ ? { }, # values for PEP 508 markers, e.g. { platform_release = "6.6"; }
    }:
    let
      pp = src + "/pyproject.toml";
      pname =
        if name != null then
          name
        else if pathExists pp then
          norm (fromTOML (readFile pp)).project.name
        else
          baseNameOf src;
      source = builtins.path {
        path = src;
        name = "${pname}-src";
        filter =
          p: _t:
          !(elem (baseNameOf p) [
            ".git"
            ".venv"
            "result"
            "__pycache__"
            ".direnv"
          ]);
      };
      lockFile = if lock == null then src + "/uv.lock" else lock;
      lockData = fromTOML (readFile lockFile);
      root =
        if lock == null then
          source
        else
          builtins.path {
            path = dirOf lock;
            name = "${pname}-lock";
          };
      ovNames = checkOverrides pname (map (p: p.name) (lockData.package or [ ])) overrides;
      ov =
        n: k: d:
        overrides.${n}.${k} or d;
      locked = filter (n: table ? ${n}) (map (p: p.name) (lockData.package or [ ]));
      fromTable = k: concatLists (map (n: table.${n}.${k} or [ ]) locked);
      tableSys = concatLists (map (n: if table.${n} ? pkg then [ table.${n}.pkg ] else [ ]) locked);
    in
    package {
      name = if mode == "project" then pname else "${pname}-${mode}";
      inherit source;
      version = "0";
      uses = [ "pyapp" ];
      pyapp = {
        inherit mode check;
        deps = fetch.pythonDeps {
          inherit python extras prefer;
          source = root;
          groups = if mode == "project" then [ ] else groups;
          sdist = filter (n: ov n "prefer" prefer == "sdist") ovNames;
          git = gitSources lockData;
          environ = builtins.toJSON environ;
        };
        overrides = builtins.mapAttrs (_n: o: {
          env = o.env or { };
          patches = map toString (o.patches or [ ]);
          run = o.run or "";
          configSettings = o.configSettings or { };
        }) overrides;
      };
      sys = sys ++ tableSys ++ concatLists (map (n: ov n "sys" [ ]) ovNames);
      buildDependencies = namedBuild (
        tools ++ fromTable "tools" ++ concatLists (map (n: ov n "tools" [ ]) ovNames)
      );
      dependencies = [
        python
        pkgs.libgcc-shim
      ];
      inherit env;
      tests.version = false;
      exports = false;
    };
in
{
  env = args: mk "env" (if args ? src then args else args // { src = dirOf args.lock; });
  project = args: {
    package = mk "project" args;
    devEnv = mk "dev" args;
  };
}
