load("../core.star", "note", "parent", "uniq")
load("../msbuild.star", "evaluate", "split_list", "stem", "sub_projects", "win_path")

# Visual Studio C/C++ projects without MSBuild: builder/msbuild.star evaluates each .vcxproj to
# its sources, per-file compile settings and link inputs, this module writes one build.ninja for
# all of them (cc = jig + clang for the msvc target, lld-link, llvm-rc) and runs ninja.
# ProjectReference between listed projects orders the links and passes the import library along
OPTIONS = {
    "projects": {"default": [], "doc": "the .vcxproj files to build, relative to the source root. A traversal .proj stands for what its Build target hands to <MSBuild>"},
    "exclude": {"default": [], "doc": "project names (file stem) to leave out of what `projects` expands to"},
    "properties": {"default": {}, "doc": "MSBuild global properties (Configuration, Platform and what the projects compute with property functions)"},
    "install": {"default": {}, "doc": "ConfigurationType -> directory under the prefix, over {Application: bin, DynamicLibrary: bin, StaticLibrary: lib}"},
}

def _setup(c):
    pass

def _workdir(c):
    return c.build

# what Microsoft.Cpp.*.props defines before a project's own ItemDefinitionGroups
_TOOLSET = {"Link": {"AdditionalDependencies": "kernel32.lib;user32.lib;gdi32.lib;winspool.lib;comdlg32.lib;advapi32.lib;shell32.lib;ole32.lib;oleaut32.lib;uuid.lib;odbc32.lib;odbccp32.lib"}}

# the values of a metadata field
def _list(meta, name):
    return uniq(split_list(meta.get(name, "")))

# AdditionalOptions, with spaces between them
def _options(meta):
    return uniq(split_list(meta.get("AdditionalOptions", "").replace(" ", ";")))

_OPTIMIZATION = {"Disabled": "-O0", "MinSpace": "-Os", "MaxSpeed": "-O2", "Full": "-O3"}
_RUNTIME = {"MultiThreaded": "static", "MultiThreadedDebug": "static_dbg", "MultiThreadedDebugDLL": "dll_dbg"}
_EXCEPTIONS = {"Async": ["-fasync-exceptions"], "false": ["-fno-exceptions"]}
_LANGUAGE = {"CompileAsCpp": ["-x", "c++"], "CompileAsC": ["-x", "c"]}

# /arch: as clang-cl maps it
_ARCH = {
    "StreamingSIMDExtensions": ["-msse"],
    "StreamingSIMDExtensions2": ["-msse2"],
    "AdvancedVectorExtensions": ["-mavx"],
    "AdvancedVectorExtensions2": ["-mavx2"],
    "AdvancedVectorExtensions512": ["-mavx512f", "-mavx512bw", "-mavx512cd", "-mavx512dq", "-mavx512vl"],
}

# stdcpp17 -> -std=c++17
def _std(v):
    return ["-std=" + v.replace("std", "", 1).replace("cpp", "c++", 1)] if v.startswith("std") else []

# a cl.exe option of AdditionalOptions
def _cl_option(o):
    x = "/" + o[1:] if o.startswith("-") else o
    if x in ("/utf-8", "/MP", "/bigobj", "/FS", "/EHsc"):
        return []

    # LTO: hours of link time for the cache to miss on, cc.* options decide that here
    if re_find("^/flto|^/GL|^/Zm\\d+$|^/d2|^/w[de1-4]\\d+$", x):
        return []
    if x.startswith("/arch:"):
        return ["-m" + x.removeprefix("/arch:").lower()]
    if x.startswith("/std:"):
        return ["-std=" + x.removeprefix("/std:").replace("c++latest", "c++2c", 1)]
    if x == "/EHa":
        return ["-fasync-exceptions"]
    return [o]

# ClCompile metadata -> clang (GNU driver) arguments. The cl.exe spellings projects put in
# AdditionalOptions are translated where clang has the option, dropped where it is MSVC codegen tuning
def _cl_flags(meta, dir):
    get = lambda k: meta.get(k, "")
    flags = [_OPTIMIZATION.get(get("Optimization"), "-O2"), "-fms-runtime-lib=" + _RUNTIME.get(get("RuntimeLibrary"), "dll")]
    flags += _EXCEPTIONS.get(get("ExceptionHandling"), []) + _ARCH.get(get("EnableEnhancedInstructionSet"), [])
    flags += _std(get("LanguageStandard")) + _std(get("LanguageStandard_C"))
    flags += _defines(meta) + _includes("-I", meta, dir) + _LANGUAGE.get(get("CompileAs"), [])
    for o in _options(meta):
        flags += _cl_option(o)
    return flags

# Link metadata -> lld-link arguments (passed through clang with -Wl so jig sees one link)
def _link_flags(meta, kind, dir):
    libs = [
        win_path(l, dir) if "/" in l or "\\" in l else "-l" + l.removesuffix(".lib")
        for l in _list(meta, "AdditionalDependencies")
    ]
    opts = []
    for name, option in [
        ("SubSystem", lambda v: "/subsystem:" + v.lower()),
        ("StackReserveSize", lambda v: "/stack:" + v),
        ("ModuleDefinitionFile", lambda v: "/def:" + win_path(v, dir)),
        ("BaseAddress", lambda v: "/base:" + v),
        ("EntryPointSymbol", lambda v: "/entry:" + v),
        ("NoEntryPoint", lambda v: "/noentry" if v == "true" else None),
    ]:
        v = meta.get(name, "")
        o = option(v) if v else None
        if o:
            opts.append(o)
    opts += ["/delayload:" + d for d in _list(meta, "DelayLoadDLLs")]
    opts += [o for o in _options(meta) if not re_find("^[/-](LTCG|GENPROFILE|USEPROFILE|OPT:)", o)]
    libs += ["-L" + win_path(d, dir) for d in _list(meta, "AdditionalLibraryDirectories")]
    return libs + ["-Wl," + o for o in opts] + (["-shared"] if kind == "DynamicLibrary" else [])

# MSBuild hands definitions to the tools through CommandLineToArgv, which eats the \" projects write
def _defines(meta):
    return ["-D" + d.replace('\\"', '"') for d in _list(meta, "PreprocessorDefinitions")]

def _includes(flag, meta, dir):
    return [flag + win_path(i, dir) for i in _list(meta, "AdditionalIncludeDirectories")]

# .rc files include SDK headers: preprocessed by cc (its include paths and case-folding VFS),
# compiled by llvm-rc, which finds the files a statement names (ICON "icons\x.ico", separators
# turned) relative to the script or /I. rc.exe reads narrow strings in the ANSI code page, 1252
# on the machines these projects are written for
def _rc_flags(meta, dir):
    return _defines(meta) + _includes("-I", meta, dir)

# for ninja
def _nq(s):
    return s.replace("$", "$$").replace(" ", "$ ").replace(":", "$:")

def _nqs(paths):
    return " ".join([_nq(p) for p in paths])

# for the shell that ninja starts
def _shq(s):
    return s if re_find("^[\\w@%+=:,./-]+$", s) else "'" + s.replace("'", "'\\''") + "'"

def _shqs(flags):
    return " ".join([_shq(f) for f in flags])

# one evaluated project -> struct(name, kind, output, implib, refs, edges: [ninja text])
def _project(c, file, props):
    path = c.src + "/" + file
    dir = parent(path)
    r = evaluate(path, props, itemdefs = _TOOLSET)
    kind = r.props.get("ConfigurationType", "Application")
    ext = {"Application": ".exe", "DynamicLibrary": ".dll", "StaticLibrary": ".lib"}[kind]
    name = (r.props.get("TargetName") or stem(file)) + (r.props.get("TargetExt") or ext)
    obj = "%s/obj/%s" % (c.build, stem(file))
    live = lambda t: [i for i in r.items if i["type"] == t and i["meta"].get("ExcludedFromBuild", "") != "true"]

    # object names: the source path with separators folded, unique across in-tree and external dirs
    oname = lambda p, ext: "%s/%s.%s" % (obj, p.lstrip("/").replace("/", "__"), ext)
    inputs, edges = [], []
    for it in live("ClCompile"):
        p, o = it["path"], oname(it["path"], "obj")
        rule = "cxx" if p.endswith((".cc", ".cpp", ".cxx")) else "cc"
        inputs.append(o)
        edges.append("build %s: %s %s\n  flags = %s\n" % (_nq(o), rule, _nq(p), _shqs(_cl_flags(it["meta"], dir))))
    for it in live("ResourceCompile"):
        p, o = it["path"], oname(it["path"], "res")
        rcdirs = " ".join(["/I " + _shq(d) for d in [parent(p)] + _includes("", it["meta"], dir)])
        inputs.append(o)
        edges.append("build %s: rc %s\n  flags = %s\n  rcflags = %s\n" % (_nq(o), _nq(p), _shqs(_rc_flags(it["meta"], dir)), rcdirs))

    # <CustomBuild>: a command line (ml64, a generator) with declared Outputs; .obj outputs are linked
    for it in live("CustomBuild"):
        outs = [win_path(o, dir) for o in _list(it["meta"], "Outputs")]
        cmd = re_sub("^ml ", "llvm-ml ", re_sub("^ml64 ", "llvm-ml64 ", it["meta"]["Command"].replace("\\", "/")))
        inputs += [o for o in outs if o.endswith(".obj")]
        edges.append("build %s: custom %s\n  cmd = %s\n" % (_nqs(outs), _nq(it["path"]), cmd))

    # where the project puts it: sibling projects link it from there by -L$(OutDir)
    outdir = win_path(r.props.get("OutDir", c.build + "/out/"), dir).rstrip("/")
    return struct(
        name = name,
        file = file,
        kind = kind,
        output = outdir + "/" + name,
        implib = None if kind == "Application" else "%s/%s.lib" % (outdir, stem(name)),
        refs = [i["path"].removeprefix(c.src + "/") for i in r.items if i["type"] == "ProjectReference"],
        inputs = inputs,
        link = _link_flags(r.itemdefs.get("Link", {}), kind, dir),
        edges = edges,
    )

_RULES = r"""rule cc
  command = cc -MD -MF $out.d $flags -c $in -o $out
  deps = gcc
  depfile = $out.d
  description = cc $out
rule cxx
  command = c++ -MD -MF $out.d $flags -c $in -o $out
  deps = gcc
  depfile = $out.d
  description = c++ $out
rule rc
  command = cc -E -xc -DRC_INVOKED $flags $in -o $out.i && sed -i -E '/^ *[0-9A-Za-z_]+ +(ICON|BITMAP|CURSOR|FONT|HTML|RT_MANIFEST|24|RCDATA|MESSAGETABLE) /s,[\],/,g' $out.i && llvm-rc /no-preprocess /C 1252 $rcflags /FO $out $out.i
  description = rc $out
rule link
  command = cc $in -o $main $flags
  description = link $out
rule lib
  command = llvm-lib /nologo /out:$out $in
  description = lib $out
rule custom
  command = $cmd
  description = $cmd
"""

def _ninja_file(projects):
    by_file = {p.file: p for p in projects}
    edges, links = [], []
    for p in projects:
        edges += p.edges

        # a referenced project that is built here contributes its import library and orders the link
        implibs = [by_file[f].implib for f in p.refs if f in by_file and by_file[f].kind != "Application"]
        if p.kind == "StaticLibrary":
            links.append("build %s: lib %s\n" % (_nq(p.implib), _nqs(p.inputs)))
        else:
            also = " | " + _nq(p.implib) if p.implib else ""
            flags = p.link + (["-Wl,/implib:" + p.implib] if p.implib else [])
            out = _nq(p.output)
            links.append("build %s%s: link %s %s\n  main = %s\n  flags = %s\n" % (out, also, _nqs(p.inputs), _nqs(implibs), out, _shqs(flags)))
    return "\n".join([_RULES] + edges + links)

def _projects(c):
    o = c.options.vcxproj
    if not o.projects:
        fail("vcxproj.projects is empty")
    files = []
    for f in o.projects:
        if f.endswith(".proj"):
            path = c.src + "/" + f
            subs = sub_projects(evaluate(path, o.properties), "Build", parent(path))
            files += [p.removeprefix(c.src + "/") for p in subs]
        else:
            files.append(f)
    return [_project(c, f, o.properties) for f in uniq(files) if stem(f) not in o.exclude]

def _configure(c):
    ps = _projects(c)
    for p in ps:
        mkdir(parent(p.output))
        note("project", "%s: %s %s, %d objects" % (p.file, p.kind, p.name, len(p.inputs)))
    write(c.build + "/build.ninja", _ninja_file(ps))
    fields = ("name", "kind", "output", "implib", "file")
    write(c.build + "/projects.json", to_json([{k: getattr(p, k) for k in fields} for p in ps], indent = 2))

def _build(c):
    sh("ninja -C $dir -j$n", dir = c.build, n = c.njobs)

def _install(c):
    dirs = {"Application": "bin", "DynamicLibrary": "bin", "StaticLibrary": "lib"} | c.options.vcxproj.install
    for p in from_json(read(c.build + "/projects.json")):
        d = c.out + "/" + dirs[p["kind"]]
        mkdir(d)
        if p["kind"] != "StaticLibrary":
            cp(p["output"], d)
        if p["implib"] and exists(p["implib"]):
            mkdir(c.out + "/lib")
            cp(p["implib"], c.out + "/lib/")

vcxproj = struct(
    OPTIONS = OPTIONS,
    setup = _setup,
    workdir = _workdir,
    configure = _configure,
    build = _build,
    install = _install,
)
