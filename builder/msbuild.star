# The declarative part of MSBuild, enough to read what a .vcxproj compiles and links.
#
#   evaluate(file, seeds) -> struct(props, itemdefs, items, targets)
#
# props     dict   name -> string
# itemdefs  dict   item type -> default metadata dict           (<ItemDefinitionGroup>)
# items     list   of {type, include, path, meta}               (<ItemGroup>)
# targets   dict   name -> child elements, unevaluated          (<Target>, for sub-projects)
#
# Evaluation is one pass in document order, following <Import>s, honouring Condition="…".
# Not implemented: targets/tasks, and property functions (`$([Class]::F())`, `$(Registry:…)`).
# A property computed by one stays unset, a condition using one counts as false. The caller
# seeds what the build needs: `seeds` are MSBuild global properties (the project cannot override
# them), `itemdefs` what the toolset's own .props would define (%(AdditionalDependencies))
load("./conditions.star", "parse_condition")
load("./core.star", "base", "join", "normal", "parent", "uniq")

def evaluate(file, seeds, itemdefs = {}):
    name = stem(file)
    st = struct(
        props = {"MSBuildProjectName": name, "ProjectName": name} | seeds,
        itemdefs = dict(itemdefs),
        items = [],
        targets = {},
    )
    _eval_file(st, file, seeds)
    return st

# what a traversal project (pcbuild.proj, dirs.proj) hands to <MSBuild Projects="…"> in `target`
def sub_projects(r, target, dir):
    found = []
    for t in r.targets.get(target, []):
        if t.tag == "MSBuild" and _passes(t, r.props, dir):
            found += split_list(expand(_item_refs(t.attrs["Projects"], r.items), r.props))
    return [win_path(p, dir) for p in uniq(found)]

# a\b\c relative to the project directory -> POSIX path. A / at the end stays
def win_path(p, dir):
    s = p.replace("\\", "/")
    if s.startswith("/"):
        return s
    path = normal(join(dir, s))
    return path + "/" if s.endswith("/") and path != "/" else path

# "a; b;;" -> ["a", "b"]
def split_list(s):
    return [p.strip() for p in s.split(";") if p.strip()]

# "/a/b.c.d" -> ("b.c", "d")
def _name_parts(path):
    name = base(path.rstrip("/"))
    first, dot, ext = name.rpartition(".")
    return (first, ext) if first else (name, "")

# the name of a file without its directory and its last extension
def stem(path):
    return _name_parts(path)[0]

# --- elements ---------------------------------------------------------------------------------

# more elements than this are a file that imports itself
_LIMIT = 100000

# `todo` has the elements that wait, the next one at the end. An <Import> puts those of its file
# there, and after them the directory of the file that goes on then
def _eval_file(st, file, seeds):
    todo = []
    _enter(st, file, todo)
    for _ in range(_LIMIT):
        if not todo:
            return
        n, dir = todo.pop()
        if n == None:
            st.props["MSBuildThisFileDirectory"] = dir
        elif not _passes(n, st.props, dir):
            continue
        elif n.tag == "PropertyGroup":
            _set_properties(st, _elements(n), dir, seeds)
        elif n.tag == "ItemDefinitionGroup":
            _set_itemdefs(st, _elements(n), dir)
        elif n.tag == "ItemGroup":
            for it in _elements(n):
                _eval_item(st, it, dir)
        elif n.tag == "ImportGroup":
            _push(todo, n, dir)
        elif n.tag == "Import":
            # $(VCTargetsPath)\Microsoft.Cpp.* is the toolset itself, which the caller stands in for
            f = win_path(expand(n.attrs["Project"], st.props), dir)
            if not re_find("/Microsoft\\.Cpp[^/]*$|\\.targets$", f) and exists(f):
                _enter(st, f, todo)
        elif n.tag == "Target":
            st.targets[n.attrs["Name"]] = _elements(n)
    fail("msbuild: %s imports itself" % file)

def _enter(st, file, todo):
    dir = parent(file)
    todo.append((None, st.props.get("MSBuildThisFileDirectory", dir + "/")))
    st.props["MSBuildThisFileDirectory"] = dir + "/"
    _push(todo, from_xml(read(file)), dir)

def _push(todo, node, dir):
    todo.extend([(n, dir) for n in reversed(_elements(node))])

def _set_properties(st, nodes, dir, seeds):
    for p in nodes:
        if p.tag not in seeds and _passes(p, st.props, dir):
            v = attempt(expand, _text_of(p), st.props)
            if v.ok:
                st.props[p.tag] = v.value

def _set_itemdefs(st, nodes, dir):
    for t in nodes:
        if _passes(t, st.props, dir):
            st.itemdefs[t.tag] = _metadata(t, st.itemdefs.get(t.tag, {}), st.props, dir)

# <T Include="a;b*" Exclude="c"><M>v</M></T> adds items, <T Condition="…%(Filename)…"><M>v</M></T> edits existing ones
def _eval_item(st, it, dir):
    if "Include" not in it.attrs:
        _update_items(st, it, dir)
    elif _passes(it, st.props, dir):
        _add_items(st, it, dir)

def _add_items(st, it, dir):
    excluded = [f.path for f in _item_paths(it.attrs.get("Exclude", ""), st, dir)]
    defaults = dict(st.itemdefs.get(it.tag, {}))
    for k, v in it.attrs.items():
        if k not in ("Include", "Exclude", "Condition", "Label"):
            defaults[k] = v
    has_meta = _elements(it) != []
    new = []
    for f in _item_paths(it.attrs["Include"], st, dir):
        if f.path not in excluded:
            item = dict(type = it.tag, include = f.include, path = f.path, meta = defaults)
            new.append(_with_metadata(item, it, st.props, dir) if has_meta else item)
    st.items.extend(new)

def _update_items(st, it, dir):
    for i, item in enumerate(st.items):
        if item["type"] == it.tag and _passes(it, st.props, dir, _well_known(item)):
            st.items[i] = _with_metadata(item, it, st.props, dir)

# "a;$(Dir)\*.c;@(Refs)" -> [struct(include, path)], globs expanded
def _item_paths(spec, st, dir):
    out = []
    for p in split_list(expand(_item_refs(spec, st.items), st.props)):
        f = win_path(p, dir)
        matches = glob(f) if "*" in p or "?" in p else [f]
        out += [struct(include = p, path = m) for m in matches]
    return out

_WELL_KNOWN = ["Identity", "FullPath", "Filename", "Extension"]

# an item's metadata after the element's <M>v</M> children, which may read %(FullPath) & co.
def _with_metadata(item, it, props, dir):
    meta = _metadata(it, _well_known(item), props, dir)
    return item | {"meta": {k: v for k, v in meta.items() if k not in _WELL_KNOWN}}

def _well_known(item):
    name, ext = _name_parts(item["path"])
    return item["meta"] | {"Identity": item["include"], "FullPath": item["path"], "Filename": name, "Extension": "." + ext}

# child elements <M>v</M> merged onto `base` in order, each seeing the dict so far as %(M)
def _metadata(node, base, props, dir):
    acc = dict(base)
    for m in _elements(node):
        if _passes(m, props, dir, acc):
            acc[m.tag] = expand(_text_of(m), props, acc).strip()
    return acc

def _passes(n, props, dir, meta = {}):
    c = n.attrs.get("Condition", "")
    if c == "":
        return True
    r = attempt(condition, c, props, dir, meta)
    return r.ok and r.value

def _elements(node):
    return [n for n in node.children if type(n) != "string"]

def _text_of(node):
    return "".join([n for n in node.children if type(n) == "string"]).strip()

# --- expressions ------------------------------------------------------------------------------

# "a$(B)c%(D)" -> [("text", "a"), ("prop", "B"), ("text", "c"), ("meta", "D")].
# A paren counter rather than a regex: references nest, $(X.Substring(0, $(N)))
def _segments(s):
    if "$(" not in s and "%(" not in s:
        return [("text", s)] if s else []
    out = []
    kind = "text"
    start = 0  # of the segment
    depth = 0
    prev = ""
    for i, ch in enumerate(s.elems()):
        if depth > 0:
            depth += {"(": 1, ")": -1}.get(ch, 0)
            if depth == 0:
                out.append((kind, s[start:i]))
                start = i + 1
        elif ch == "(" and prev in ("$", "%"):
            out.append(("text", s[start:i - 1]))
            kind = "prop" if prev == "$" else "meta"
            start = i + 1
            depth = 1
        prev = ch
    out.append(("text", s[start:]))
    return [seg for seg in out if seg != ("text", "")]

# $(Name), $(Name.Method(args)), %(Meta). Unknown names are "" as in MSBuild
def expand(s, props, meta = {}):
    out = []
    for kind, text in _segments(s):
        if kind == "meta":
            text = meta.get(text, "")
        elif kind == "prop":
            text = _property(text, props, meta)
        out.append(text)
    return "".join(out)

# The value of $(s). Inner references come first: `open` has what stood before each one that is
# still open, and how many other parentheses were open there. The parentheses of `s` are in pairs
def _property(s, props, meta):
    open = []
    text = ""
    depth = 0
    before_meta = ""
    in_meta = 0  # parentheses of a %( ), where nothing is a reference
    prev = ""
    for ch in s.elems():
        if in_meta:
            in_meta += {"(": 1, ")": -1}.get(ch, 0)
            text = text + ch if in_meta else before_meta + meta.get(text, "")
        elif ch == "(" and prev == "%":
            before_meta, text = text[:-1], ""
            in_meta = 1
        elif ch == "(" and prev == "$":
            open.append((text[:-1], depth))
            text, depth = "", 0
        elif ch == ")" and depth == 0 and open:
            before, depth = open.pop()
            text = before + _lookup(text, props)
        else:
            depth += {"(": 1, ")": -1}.get(ch, 0)
            text += ch
        prev = ch
    return _lookup(text, props)

def _lookup(e, props):
    return props.get(e, "") if re_find("^\\w+$", e) else _string_method(e, props)

# the `Prop.Method(args)` calls project files make on paths and names
def _string_method(e, props):
    m = re_find("^(\\w+)\\.(\\w+)\\((.*)\\)$", e)
    if m == None:
        fail("msbuild: cannot evaluate $(%s)" % e)
    _, name, method, args = m
    v = props.get(name, "")
    a = [p.strip().strip("`").strip("'").strip('"') for p in args.split(",")]
    if method == "Replace":
        return v.replace(a[0], a[1])
    elif method == "Trim":
        return v.strip(_char(a[0] or " "))
    elif method == "TrimEnd":
        return v.rstrip(_char(a[0])) if a[0] else v
    elif method == "StartsWith":
        return str(v.startswith(a[0])).lower()
    elif method == "EndsWith":
        return str(v.endswith(a[0])).lower()
    elif method == "LastIndexOf":
        return str(v.rfind(a[0]))
    elif method == "Substring":
        start = int(a[0])
        return v[start:] if len(a) == 1 else v[start:start + int(a[1])]
    fail("msbuild: cannot evaluate $(%s)" % e)

def _char(s):
    return s if len(s) == 1 else fail("msbuild: %s is not one character" % s)

# @(Type) and @(Type->'…%(Identity)…') inside an Include: the items of that type so far
def _item_refs(spec, items):
    parts = re_sub("@\\((\\w+)\\)", "@(${1}->'%(Identity)')", spec).split("@(")
    out = parts[0]
    for part in parts[1:]:
        m = re_find("(?s)^(\\w+)->'([^']*)'\\)(.*)$", part)
        if m == None:
            fail("msbuild: cannot evaluate @(%s" % part)
        _, kind, pattern, rest = m
        out += ";".join([pattern.replace("%(Identity)", x["include"]) for x in items if x["type"] == kind]) + rest
    return out

# --- conditions -------------------------------------------------------------------------------
#
# Condition="…" grammar:  or > and > ! > ( ) | Exists('p') | HasTrailingSlash('p') | a == b | a != b | a
# Operands are 'quoted text with $(refs)', a bare $(ref), or a bare word; compared case-insensitively.
# The string is tokenised *before* expansion so a bare $(X) that expands to "" is still an operand.

# as conditions.star names them
_OPERATORS = {"==": "==", "!=": "!=", "(": "(", ")": ")", "!": "not"}

# What follows a whole condition does not count: @(Type), which is not implemented, is the word @ here
def condition(c, props, dir, meta = {}):
    tokens = []
    for t in _tokens(c):
        op = _OPERATORS.get(t) or (t.lower() if t.lower() in ("and", "or") else None)
        tokens.append(op or struct(v = expand(t.strip("'"), props, meta)))
    values = []
    next = 0  # the first token that no value has
    for i, t in enumerate(tokens):
        if i < next:
            continue
        if type(t) == "string":
            values.append(t)
            continue
        value, next = _value(tokens, i, dir)
        values.append(value)
    return parse_condition(values).value

# Exists('p'), a == b or a at tokens[i], and the index after it. A comparison without its other
# side gives its operator, which parse_condition refuses when the condition comes to it
def _value(tokens, i, dir):
    word = tokens[i].v.lower()
    at = lambda n: tokens[i + n] if i + n < len(tokens) else None
    op = at(1)
    if word in ("exists", "hastrailingslash"):
        arg = at(2)
        if type(arg) != "struct":
            return "==", i + 1
        return exists(win_path(arg.v, dir)) if word == "exists" else arg.v.endswith(("/", "\\")), i + 4
    if op not in ("==", "!="):
        return word == "true", i + 1
    other = at(2)
    if type(other) != "struct":
        return op, i + 1
    return (word == other.v.lower()) == (op == "=="), i + 3

# operators, words, and '…' literals; a $(ref)/%(ref) is one token, or part of the literal it sits in
def _tokens(c):
    out = []
    for kind, text in _segments(c):
        piece = {"text": "%s", "prop": "$(%s)", "meta": "%%(%s)"}[kind] % text
        last = out[-1] if out else ""
        if not last.startswith("'") or re_find("^'.*'$", last):
            out += _lex(piece) if kind == "text" else [piece]
            continue

        # inside '…': a reference continues the literal; text continues it up to the closing quote
        close = piece.find("'") if kind == "text" else -1
        if close == -1:
            out[-1] = last + piece
        else:
            out[-1] = last + piece[:close + 1]
            out += _lex(piece[close + 1:])
    return out

def _lex(s):
    return [m[0] for m in re_find_all("'[^']*'?|==|!=|\\(|\\)|!|[^\\s()!=']+", s)]
