"""Visual Studio C/C++ projects without MSBuild.

vcxproj2ninja.py ninja
    writes build.ninja and projects.json into `build`, prints a line for each project
vcxproj2ninja.py evaluate PROJECT
    prints {props, items} of one project as JSON

The options are JSON on stdin: {src, build, projects, exclude, properties}, paths of projects are relative to src.

Needs nothing but the standard library: it runs before there is a python of the set.
"""

import contextlib
import glob
import io
import json
import os
import re
import subprocess
import sys
import xml.etree.ElementTree as ET
from collections.abc import Iterable, Mapping
from dataclasses import dataclass, field
from pathlib import Path, PurePath
from typing import Any, NoReturn

type Texts = dict[str, str]


class MSBuildError(Exception):
    """The project uses something that is not supported here."""


# --- evaluation -------------------------------------------------------------------------------------------------------
#
# Evaluates the declarative part of MSBuild in one pass, following <Import> and Condition="…". That is enough to
# know what a .vcxproj compiles and links.
# Targets, tasks and property functions (`$([Class]::F())`, `$(Registry:…)`) are not supported. A property that
# uses such a function keeps its previous value, and a condition that uses one is false


@dataclass
class Item:
    type: str
    include: str
    path: str
    meta: Texts


@dataclass
class Project:
    # MSBuild global properties. The project cannot override them
    seeds: Texts
    props: Texts
    # Default metadata per item type, from <ItemDefinitionGroup>
    itemdefs: dict[str, Texts]
    items: list[Item] = field(default_factory=list)
    # Unevaluated <Target> elements, read by sub_projects
    targets: dict[str, ET.Element] = field(default_factory=dict)


def split(text: str) -> list[str]:
    return [part for p in text.split(";") if (part := p.strip())]


def win_path(path: str, directory: str) -> str:
    """Resolves a\\b\\c against the project directory, with forward slashes. Keeps a trailing one for $(OutDir)."""
    text = path.replace("\\", "/")
    if text.startswith("/") or PurePath(text).is_absolute():
        return text
    whole = PurePath(os.path.normpath(f"{directory}/{text}")).as_posix()
    return whole + "/" if text.endswith("/") else whole


def tag_of(e: ET.Element) -> str:
    return e.tag.rpartition("}")[2]


def text_of(e: ET.Element) -> str:
    return "".join([e.text or "", *(child.tail or "" for child in e)]).strip()


@dataclass
class Segment:
    kind: str  # text, prop, meta
    s: str


def segments(s: str) -> list[Segment]:
    """Splits "a$(B)c%(D)" into [text a, prop B, text c, meta D].

    A paren counter rather than a regex: references nest, $(X.Substring(0, $(N))).
    """
    out: list[Segment] = []
    start = depth = 0
    kind = ""
    for i, ch in enumerate(s):
        if depth > 0:
            depth += {"(": 1, ")": -1}.get(ch, 0)
            if depth == 0:
                out.append(Segment(kind, s[start:i]))
                start = i + 1
        elif ch == "(" and i > start and s[i - 1] in "$%":
            kind = "prop" if s[i - 1] == "$" else "meta"
            out.append(Segment("text", s[start : i - 1]))
            start, depth = i + 1, 1
    out.append(Segment("text", s[start:]))
    return [seg for seg in out if seg.kind != "text" or seg.s]


def expand(s: str, props: Texts, meta: Mapping[str, str] | None = None) -> str:
    """Expands $(Name), $(Name.Method(args)) and %(Meta). Unknown names become "", as in MSBuild."""
    out = []
    for seg in segments(s):
        if seg.kind == "text":
            out.append(seg.s)
        elif seg.kind == "meta":
            out.append((meta or {}).get(seg.s, ""))
        else:
            e = expand(seg.s, props, meta)
            out.append(
                props.get(e, "") if re.fullmatch(r"\w+", e) else string_method(e, props)
            )
    return "".join(out)


def string_method(e: str, props: Texts) -> str:
    """Evaluates the string methods that project files call on properties, `Prop.Method(args)`."""

    def fail() -> NoReturn:
        raise MSBuildError(f"cannot evaluate $({e})")

    m = re.fullmatch(r"(\w+)\.(\w+)\((.*)\)", e)
    if m is None:
        fail()
    value, method = props.get(m[1], ""), m[2]
    a = [arg.strip().strip("`").strip("'").strip('"') for arg in m[3].split(",")]
    match method, len(a):
        case "Replace", 2:
            return value.replace(a[0], a[1])
        case "Trim" | "TrimEnd", 1:
            # A longer argument means chained calls, which the pattern above misreads as one
            if len(a[0]) > 1:
                fail()
            chars = a[0] or None
            return value.strip(chars) if method == "Trim" else value.rstrip(chars)
        case "StartsWith", 1:
            return str(value.startswith(a[0])).lower()
        case "EndsWith", 1:
            return str(value.endswith(a[0])).lower()
        case "LastIndexOf", 1:
            return str(value.rfind(a[0]))
        case "Substring", 1 | 2:
            if not all(arg.isdecimal() for arg in a):
                fail()
            start = int(a[0])
            return value[start:] if len(a) == 1 else value[start : start + int(a[1])]
    fail()


def item_refs(spec: str, items: list[Item]) -> str:
    """Expands @(Type) and @(Type->'…%(Identity)…') to the items of that type so far."""

    def texts(m: re.Match[str]) -> str:
        pattern = "%(Identity)" if m[2] is None else m[2]
        return ";".join(
            pattern.replace("%(Identity)", i.include) for i in items if i.type == m[1]
        )

    return re.sub(r"@\((\w+)(?:->'([^']*)')?\)", texts, spec)


# Condition="…" grammar, loosest binding first:  or, and, !, ( ) | Exists('p') | HasTrailingSlash('p') | a == b
# | a != b | a
# Operands are 'quoted text with $(refs)', a bare $(ref) or a bare word, and compare case-insensitively. The
# string is tokenized before expansion, so that a bare $(X) that expands to "" is still an operand

OPERATORS = {"==", "!=", "(", ")", "!", "and", "or"}


def lex(s: str) -> list[str]:
    return re.findall(r"'[^']*'?|==|!=|\(|\)|!|[^\s()!=']+", s)


def tokens(c: str) -> list[str]:
    """Operators, words and '…' literals. A $(ref) or %(ref) outside a literal is one token."""
    out: list[str] = []
    for seg in segments(c):
        piece = {"text": seg.s, "prop": f"$({seg.s})", "meta": f"%({seg.s})"}[seg.kind]
        last = out[-1] if out else ""
        if last.startswith("'") and (len(last) == 1 or not last.endswith("'")):
            # Inside '…', references and text belong to the literal up to the closing quote
            close = piece.find("'") if seg.kind == "text" else -1
            end = len(piece) if close == -1 else close + 1
            out[-1] = last + piece[:end]
            out += lex(piece[end:])
        elif seg.kind == "text":
            out += lex(piece)
        else:
            out.append(piece)
    return out


class Condition:
    """A recursive descent parser. Each method moves `at` past the tokens it consumed."""

    def __init__(
        self, text: str, props: Texts, directory: str, meta: Mapping[str, str] | None
    ) -> None:
        self.text = text
        self.directory = directory
        self.at = 0
        # (is_operator, text)
        self.tokens = [
            (True, t.lower())
            if t.lower() in OPERATORS
            else (False, expand(t.strip("'"), props, meta))
            for t in tokens(text)
        ]

    def next_is(self, operator: str) -> bool:
        if self.at < len(self.tokens) and self.tokens[self.at] == (True, operator):
            self.at += 1
            return True
        return False

    def operand(self) -> str:
        if self.at >= len(self.tokens) or self.tokens[self.at][0]:
            raise MSBuildError(f"cannot read the condition {self.text}")
        self.at += 1
        return self.tokens[self.at - 1][1]

    def either(self) -> bool:
        value = self.both()
        while self.next_is("or"):
            value = self.both() or value
        return value

    def both(self) -> bool:
        value = self.unary()
        while self.next_is("and"):
            value = self.unary() and value
        return value

    def unary(self) -> bool:
        if self.next_is("!"):
            return not self.unary()
        if self.next_is("("):
            value = self.either()
            self.next_is(")")
            return value
        word = self.operand().lower()
        if word in {"exists", "hastrailingslash"}:
            self.next_is("(")
            argument = self.operand()
            self.next_is(")")
            if word == "exists":
                return Path(win_path(argument, self.directory)).exists()
            return argument.endswith(("/", "\\"))
        if self.next_is("=="):
            return word == self.operand().lower()
        if self.next_is("!="):
            return word != self.operand().lower()
        return word == "true"


def passes(
    e: ET.Element, props: Texts, directory: str, meta: Mapping[str, str] | None = None
) -> bool:
    text = e.get("Condition", "")
    if not text:
        return True
    try:
        return Condition(text, props, directory, meta).either()
    except MSBuildError:
        return False


def metadata(e: ET.Element, base: Texts, props: Texts, directory: str) -> Texts:
    """Merges child elements <M>v</M> onto `base` in order. Each can refer to earlier ones as %(M)."""
    meta = dict(base)
    for m in e:
        if passes(m, props, directory, meta):
            meta[tag_of(m)] = expand(text_of(m), props, meta).strip()
    return meta


def well_known(item: Item) -> Texts:
    path = PurePath(item.path)
    return {
        "Identity": item.include,
        "FullPath": item.path,
        "Filename": path.stem,
        "Extension": path.suffix or ".",
    }


def with_metadata(item: Item, e: ET.Element, props: Texts, directory: str) -> Item:
    """Applies the element's <M>v</M> children to the item. They may use %(FullPath) and similar."""
    known = well_known(item)
    meta = metadata(e, item.meta | known, props, directory)
    return Item(
        item.type,
        item.include,
        item.path,
        {k: v for k, v in meta.items() if k not in known},
    )


def item_paths(p: Project, spec: str, directory: str) -> list[tuple[str, str]]:
    """Expands "a;$(Dir)\\*.c;@(Refs)", including globs, to (include, path) pairs."""
    out = []
    for include in split(expand(item_refs(spec, p.items), p.props)):
        path = win_path(include, directory)
        found = [path]
        if re.search(r"[*?]", include):
            matches = glob.glob(path.replace("[", "[[]"), recursive=True)
            found = sorted(PurePath(m).as_posix() for m in matches if Path(m).is_file())
        out += [(include, f) for f in found]
    return out


def add_items(p: Project, e: ET.Element, directory: str) -> None:
    kind = tag_of(e)
    excluded = {path for _, path in item_paths(p, e.get("Exclude", ""), directory)}
    attributes = {
        k: v
        for k, v in e.attrib.items()
        if k not in {"Include", "Exclude", "Condition", "Label"}
    }
    defaults = p.itemdefs.get(kind, {}) | attributes
    new = [
        Item(kind, include, path, defaults)
        for include, path in item_paths(p, e.attrib["Include"], directory)
        if path not in excluded
    ]
    p.items += [with_metadata(i, e, p.props, directory) if len(e) else i for i in new]


def eval_item(p: Project, e: ET.Element, directory: str) -> None:
    """<T Include="a;b*" Exclude="c"><M>v</M></T> adds items, <T Condition="…%(Filename)…"><M>v</M></T> edits them."""
    if "Include" in e.attrib:
        if passes(e, p.props, directory):
            add_items(p, e, directory)
        return
    for i, item in enumerate(p.items):
        if item.type == tag_of(e) and passes(
            e, p.props, directory, item.meta | well_known(item)
        ):
            p.items[i] = with_metadata(item, e, p.props, directory)


def set_property(p: Project, e: ET.Element, directory: str) -> None:
    name = tag_of(e)
    if name in p.seeds or not passes(e, p.props, directory):
        return
    # Property functions are not supported. The property keeps its previous value
    with contextlib.suppress(MSBuildError):
        p.props[name] = expand(text_of(e), p.props)


def eval_element(p: Project, e: ET.Element, directory: str) -> None:
    if not passes(e, p.props, directory):
        return
    match tag_of(e):
        case "PropertyGroup":
            for child in e:
                set_property(p, child, directory)
        case "ItemDefinitionGroup":
            for child in e:
                if passes(child, p.props, directory):
                    kind = tag_of(child)
                    p.itemdefs[kind] = metadata(
                        child, p.itemdefs.get(kind, {}), p.props, directory
                    )
        case "ItemGroup":
            for child in e:
                eval_item(p, child, directory)
        case "ImportGroup":
            for child in e:
                eval_element(p, child, directory)
        case "Import":
            file = win_path(expand(e.attrib["Project"], p.props), directory)
            # Skip the toolset's own files ($(VCTargetsPath)\Microsoft.Cpp.*). TOOLSET replaces them
            toolset = file.endswith(".targets") or PurePath(file).name.startswith(
                "Microsoft.Cpp"
            )
            if not toolset and Path(file).exists():
                eval_file(p, file)
        case "Target":
            p.targets[e.attrib["Name"]] = e


def eval_file(p: Project, file: str) -> None:
    directory = PurePath(file).parent.as_posix()
    outer = p.props.get("MSBuildThisFileDirectory", f"{directory}/")
    p.props["MSBuildThisFileDirectory"] = f"{directory}/"
    for e in ET.parse(file).getroot():
        eval_element(p, e, directory)
    p.props["MSBuildThisFileDirectory"] = outer


def evaluate(file: Path, seeds: Texts, itemdefs: Mapping[str, Texts]) -> Project:
    """`itemdefs` stands in for the defaults from the toolset's own .props files."""
    names = {"MSBuildProjectName": file.stem, "ProjectName": file.stem}
    p = Project(seeds, names | seeds, dict(itemdefs))
    eval_file(p, file.as_posix())
    return p


def sub_projects(p: Project, target: str, directory: str) -> list[str]:
    """The projects that a traversal project (pcbuild.proj, dirs.proj) builds in `target`."""
    found: list[str] = []
    for e in p.targets.get(target, ()):
        if tag_of(e) == "MSBuild" and passes(e, p.props, directory):
            found += split(expand(item_refs(e.attrib["Projects"], p.items), p.props))
    return [win_path(f, directory) for f in dict.fromkeys(found)]


# --- flags ------------------------------------------------------------------------------------------------------------

# What Microsoft.Cpp.*.props defines before a project's own ItemDefinitionGroups
TOOLSET: dict[str, Texts] = {
    "Link": {
        "AdditionalDependencies": "kernel32.lib;user32.lib;gdi32.lib;winspool.lib;comdlg32.lib;advapi32.lib;"
        "shell32.lib;ole32.lib;oleaut32.lib;uuid.lib;odbc32.lib;odbccp32.lib"
    }
}
OPTIMIZATION = {"Disabled": "-O0", "MinSpace": "-Os", "MaxSpeed": "-O2", "Full": "-O3"}
RUNTIME = {
    "MultiThreaded": "static",
    "MultiThreadedDebug": "static_dbg",
    "MultiThreadedDebugDLL": "dll_dbg",
}
EXCEPTIONS = {"Async": ["-fasync-exceptions"], "false": ["-fno-exceptions"]}
# Same mapping as clang-cl's /arch:
ARCH = {
    "StreamingSIMDExtensions": ["-msse"],
    "StreamingSIMDExtensions2": ["-msse2"],
    "AdvancedVectorExtensions": ["-mavx"],
    "AdvancedVectorExtensions2": ["-mavx2"],
    "AdvancedVectorExtensions512": [
        "-mavx512f",
        "-mavx512bw",
        "-mavx512cd",
        "-mavx512dq",
        "-mavx512vl",
    ],
}
LANGUAGE = {"CompileAsCpp": ["-x", "c++"], "CompileAsC": ["-x", "c"]}
# cl.exe options without use for clang: MSVC code generation tuning and warnings. LTO is dropped too, because it
# adds hours of link time that the cache cannot save. Packages can enable it with cc.*flags
DROPPED = re.compile(r"/(utf-8$|MP$|bigobj$|FS$|flto|GL|Zm\d+$|d2|EHsc$|w[de1-4]\d+$)")


def unique(text: str) -> list[str]:
    return list(dict.fromkeys(split(text)))


def options_of(meta: Texts) -> list[str]:
    """AdditionalOptions are separated by spaces, unlike other lists."""
    return unique(meta.get("AdditionalOptions", "").replace(" ", ";"))


def cl_option(option: str) -> list[str]:
    """Translates a cl.exe option to clang's GNU driver. Unknown options pass through."""
    cl = re.sub(r"^-", "/", option)
    if DROPPED.match(cl):
        return []
    if cl == "/EHa":
        return ["-fasync-exceptions"]
    if cl.startswith("/arch:"):
        return [f"-m{cl.removeprefix('/arch:').lower()}"]
    if cl.startswith("/std:"):
        return [f"-std={cl.removeprefix('/std:').replace('c++latest', 'c++2c')}"]
    return [option]


def defines(meta: Texts) -> list[str]:
    """Projects write \\" because MSBuild passes definitions through CommandLineToArgv, which unescapes it."""
    return [
        "-D" + d.replace('\\"', '"')
        for d in unique(meta.get("PreprocessorDefinitions", ""))
    ]


def directories(text: str, directory: str, flag: str = "") -> list[str]:
    return [flag + win_path(d, directory) for d in unique(text)]


def cl_flags(meta: Texts, directory: str) -> list[str]:
    """Translates ClCompile metadata to clang arguments."""
    standards = [
        meta.get(k, "") for k in ("LanguageStandard", "LanguageStandard_C")
    ]  # stdcpp20, stdc17
    return [
        OPTIMIZATION.get(meta.get("Optimization", ""), "-O2"),
        f"-fms-runtime-lib={RUNTIME.get(meta.get('RuntimeLibrary', ''), 'dll')}",
        *EXCEPTIONS.get(meta.get("ExceptionHandling", ""), []),
        *ARCH.get(meta.get("EnableEnhancedInstructionSet", ""), []),
        *(
            f"-std={s.removeprefix('std').replace('cpp', 'c++', 1)}"
            for s in standards
            if s.startswith("std")
        ),
        *defines(meta),
        *directories(meta.get("AdditionalIncludeDirectories", ""), directory, "-I"),
        *LANGUAGE.get(meta.get("CompileAs", ""), []),
        *(flag for o in options_of(meta) for flag in cl_option(o)),
    ]


def link_flags(meta: Texts, kind: str, directory: str) -> list[str]:
    """Translates Link metadata to lld-link arguments. They go through clang with -Wl, so that jig sees the link."""
    libs = [
        win_path(lib, directory)
        if re.search(r"[\\/]", lib)
        else f"-l{lib.removesuffix('.lib')}"
        for lib in unique(meta.get("AdditionalDependencies", ""))
    ]
    definitions = meta.get("ModuleDefinitionFile", "")
    simple = [
        ("/subsystem:", meta.get("SubSystem", "").lower()),
        ("/stack:", meta.get("StackReserveSize", "")),
        ("/def:", win_path(definitions, directory) if definitions else ""),
        ("/base:", meta.get("BaseAddress", "")),
        ("/entry:", meta.get("EntryPointSymbol", "")),
    ]
    options = [name + value for name, value in simple if value]
    if meta.get("NoEntryPoint") == "true":
        options.append("/noentry")
    options += [f"/delayload:{d}" for d in unique(meta.get("DelayLoadDLLs", ""))]
    options += [
        o
        for o in options_of(meta)
        if not re.match(r"[/-](LTCG|GENPROFILE|USEPROFILE|OPT:)", o)
    ]
    return [
        *libs,
        *directories(meta.get("AdditionalLibraryDirectories", ""), directory, "-L"),
        *(f"-Wl,{o}" for o in options),
        *(["-shared"] if kind == "DynamicLibrary" else []),
    ]


# --- build.ninja ------------------------------------------------------------------------------------------------------

RULES = r"""rule cc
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
EXTENSION = {"Application": ".exe", "DynamicLibrary": ".dll", "StaticLibrary": ".lib"}


@dataclass
class Target:
    """One evaluated project."""

    name: str
    file: str
    kind: str
    output: str
    implib: str | None
    refs: list[str]  # files of other projects
    inputs: list[str]
    link: list[str]
    edges: list[str]  # ninja text


def ninja_paths(paths: Iterable[str]) -> str:
    return " ".join(re.sub(r"[$ :]", r"$\g<0>", p) for p in paths)


def shell(arguments: Iterable[str]) -> str:
    return " ".join(
        a if re.fullmatch(r"[\w@%+=:,./-]+", a) else "'" + a.replace("'", "'\\''") + "'"
        for a in arguments
    )


def compile_edges(
    p: Project, objects: str, directory: str
) -> tuple[list[str], list[str]]:
    """Returns the files to link and the edges that build them."""
    inputs: list[str] = []
    edges: list[str] = []

    def built(kind: str) -> list[Item]:
        return [
            i
            for i in p.items
            if i.type == kind and i.meta.get("ExcludedFromBuild") != "true"
        ]

    def add_object(item: Item, extension: str) -> str:
        # Fold the whole path into the name, so that it is unique across source directories
        folded = (
            item.path.removeprefix(PurePath(item.path).anchor)
            .lstrip("/")
            .replace("/", "__")
        )
        inputs.append(f"{objects}/{folded}.{extension}")
        return ninja_paths(inputs[-1:])

    for item in built("ClCompile"):
        rule = "cxx" if item.path.endswith((".cc", ".cpp", ".cxx")) else "cc"
        edges.append(
            f"build {add_object(item, 'obj')}: {rule} {ninja_paths([item.path])}\n"
            f"  flags = {shell(cl_flags(item.meta, directory))}\n"
        )
    # .rc files include SDK headers, so cc preprocesses them with its include paths and case-insensitive
    # overlay. llvm-rc then looks for files named in statements (ICON "icons\x.ico") relative to the script or
    # /I. Narrow strings use code page 1252, the ANSI code page on machines these projects are written for
    for item in built("ResourceCompile"):
        include = directories(
            item.meta.get("AdditionalIncludeDirectories", ""), directory
        )
        search = [os.path.dirname(item.path), *include]
        edges.append(
            f"build {add_object(item, 'res')}: rc {ninja_paths([item.path])}\n"
            f"  flags = {shell(defines(item.meta) + [f'-I{d}' for d in include])}\n"
            f"  rcflags = {' '.join(f'/I {shell([d])}' for d in search)}\n"
        )
    # A <CustomBuild> is a command line (ml64, a generator) with declared outputs. Its .obj outputs are linked
    for item in built("CustomBuild"):
        if "Command" not in item.meta:
            raise MSBuildError(f"CustomBuild {item.include} without a Command")
        outputs = [win_path(o, directory) for o in unique(item.meta.get("Outputs", ""))]
        command = item.meta["Command"].replace("\\", "/")
        # The toolchain does not install llvm-ml64, which is only a link that implies -m64
        command = re.sub(r"^ml ", "llvm-ml ", command)
        command = re.sub(r"^ml64 ", "llvm-ml -m64 ", command)
        inputs += [o for o in outputs if o.endswith(".obj")]
        edges.append(
            f"build {ninja_paths(outputs)}: custom {ninja_paths([item.path])}\n  cmd = {command}\n"
        )
    return inputs, edges


def relative(path: str, root: Path) -> str:
    p = PurePath(path)
    return p.relative_to(root).as_posix() if p.is_relative_to(root) else path


def read_target(file: str, src: Path, build: Path, properties: Texts) -> Target:
    path = src / file
    directory, stem = path.parent.as_posix(), path.stem
    p = evaluate(path, properties, TOOLSET)
    kind = p.props.get("ConfigurationType", "Application")
    if kind not in EXTENSION:
        raise MSBuildError(
            f"{file}: ConfigurationType {kind}, not one of {', '.join(EXTENSION)}"
        )
    name = (p.props.get("TargetName") or stem) + (
        p.props.get("TargetExt") or EXTENSION[kind]
    )
    inputs, edges = compile_edges(p, f"{build.as_posix()}/obj/{stem}", directory)
    # Use the project's own OutDir, because sibling projects link with -L$(OutDir)
    outdir = win_path(
        p.props.get("OutDir", f"{build.as_posix()}/out/"), directory
    ).rstrip("/")
    return Target(
        name=name,
        file=file,
        kind=kind,
        output=f"{outdir}/{name}",
        implib=None if kind == "Application" else f"{outdir}/{PurePath(name).stem}.lib",
        refs=[relative(i.path, src) for i in p.items if i.type == "ProjectReference"],
        inputs=inputs,
        link=link_flags(p.itemdefs.get("Link", {}), kind, directory),
        edges=edges,
    )


def link_edge(t: Target, by_file: Mapping[str, Target]) -> str:
    if t.kind == "StaticLibrary" and t.implib:
        return f"build {ninja_paths([t.implib])}: lib {ninja_paths(t.inputs)}\n"
    # Link the import libraries of referenced projects that we also build, which orders the links too
    implibs = [lib for r in t.refs if r in by_file and (lib := by_file[r].implib)]
    also = f" | {ninja_paths([t.implib])}" if t.implib else ""
    flags = [*t.link, *([f"-Wl,/implib:{t.implib}"] if t.implib else [])]
    return (
        f"build {ninja_paths([t.output])}{also}: link {ninja_paths(t.inputs)} {ninja_paths(implibs)}\n"
        f"  main = {ninja_paths([t.output])}\n  flags = {shell(flags)}\n"
    )


def read_targets(options: dict[str, Any]) -> list[Target]:
    src = Path(options["src"])
    if not options["projects"]:
        raise MSBuildError("vcxproj.projects is empty")
    files: list[str] = []
    for f in options["projects"]:
        if f.endswith(".proj"):
            path = src / f
            traversal = evaluate(path, options["properties"], {})
            files += [
                relative(s, src)
                for s in sub_projects(traversal, "Build", path.parent.as_posix())
            ]
        else:
            files.append(f)
    wanted = [
        f for f in dict.fromkeys(files) if PurePath(f).stem not in options["exclude"]
    ]
    return [
        read_target(f, src, Path(options["build"]), options["properties"])
        for f in wanted
    ]


def check_programs(ninja: str) -> None:
    """Finds missing programs early, because ninja would first build everything that does not need them."""
    words = re.findall(
        r'(?:^  (?:command|cmd) = |&& *)("[^"]*"|\S+)', ninja, re.MULTILINE
    )
    # Skips variables, and paths, which may be programs that ninja builds first
    names = [
        w
        for w in dict.fromkeys(w.strip('"') for w in words)
        if not re.search(r"[$/]", w)
    ]
    # `command -v` also knows the builtins of the shell
    script = 'for p; do command -v "$p" >/dev/null || echo "$p"; done'
    missing = subprocess.check_output(["sh", "-c", script, "sh", *names], text=True)
    if missing:
        raise MSBuildError(
            f"not on PATH: {' '.join(missing.split())}. Add the package to buildDependencies"
        )


def write_ninja(options: dict[str, Any]) -> None:
    targets, build = read_targets(options), Path(options["build"])
    by_file = {t.file: t for t in targets}
    edges = [e for t in targets for e in t.edges] + [
        link_edge(t, by_file) for t in targets
    ]
    for t in targets:
        Path(t.output).parent.mkdir(parents=True, exist_ok=True)
        print(f"{t.file}: {t.kind} {t.name}, {len(t.inputs)} objects")
    fields = ("name", "kind", "output", "implib", "file")
    records = [{k: getattr(t, k) for k in fields} for t in targets]
    ninja = "\n".join([RULES, *edges])
    check_programs(ninja)
    for name, text in {
        "build.ninja": ninja,
        "projects.json": json.dumps(records, indent=2, ensure_ascii=False),
    }.items():
        (build / name).write_text(text, encoding="utf-8", newline="\n")


def main() -> int:
    match sys.argv[1:]:
        case ["ninja"]:
            run = write_ninja
        case ["evaluate", project]:

            def run(o: dict[str, Any]) -> None:
                p = evaluate(Path(o["src"]) / project, o["properties"], TOOLSET)
                print(
                    json.dumps({"props": p.props, "items": [vars(i) for i in p.items]})
                )
        case _:
            print(__doc__, file=sys.stderr)
            return 2
    # Luau reads and writes UTF-8, whatever the locale is
    if isinstance(sys.stdout, io.TextIOWrapper):
        sys.stdout.reconfigure(encoding="utf-8")
    try:
        run(json.loads(sys.stdin.buffer.read()))
    except (MSBuildError, ET.ParseError) as e:
        print(f"vcxproj2ninja: {e}", file=sys.stderr)
        return 1
    return 0


if __name__ == "__main__":
    sys.exit(main())
