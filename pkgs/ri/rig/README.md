# rig (working name)

A small build language in place of nushell in repkgs: Starlark (go.starlark.net) with a small command
language inside, in one static binary. The command language is the same in the phases of a `package.nix` and in
`sh()` of a `.star` file: see The shell. The bootstrap, the downloads of sources, the producers in
`builder/fetch/`, the builder, uptrack and the scripts in `tools/` and `bench/` run in it.

This file is the spec. `go test` runs its examples: `# ->` stands before the value or the output of a
line, and `# error:` before a part of the message. What has the mark "not there yet" comes with the
ticket that the mark names, and its example runs from then on.

## Commands

| Command | What it does |
| --- | --- |
| `rig FILE [ARG]...` | runs the file, then its function `main` when it has one. `args` has the arguments |
| `rig -c TEXT [ARG]...` | the same with the text of a file |
| `rig check FILE...` | looks for faults and runs nothing: see The check of files and phases. A file with the name `check` runs as `rig ./check` |
| `rig check --phases FILE` | the same for the phases of packages, from the JSON of `nix/phases.nix` |
| `rig build FILE [ARG]...` | builds a package: `rig FILE`, and `load("x.star")` finds what is beside `FILE`. nix/package.nix starts it with `builder/main.star`, which reads the attributes of the derivation. `repkgs dev` gives it arguments, for one phase |
| `rig tool FILE [ARG]...` | `rig FILE` with the module `@host`, for scripts of people. `#!/usr/bin/env -S rig tool` starts such a script |

`--path DIR` before `FILE`, `-c` or `check` names a folder for `load`, as often as necessary. The exit code is 0, 1
after an error, and 2 when the command line is wrong. An error shows the calls that led to it.

```python hello.star
def greet(name):
    return "hello " + name

def main():
    print(greet(args[0] if args else "all"))
```

```console
$ rig hello.star you
hello you
$ rig -c 'load("hello.star", "greet"); print(greet("path"))'
Traceback (most recent call last):
  -c:1:1: in <toplevel>
Error: cannot load hello.star: hello.star: not in the folders of --path (a file beside this one is ./hello.star)
$ rig --path . -c 'load("hello.star", "greet"); print(greet("path"))'
hello path
$ rig check hello.star
```

## Language

Starlark as [its spec](https://github.com/google/starlark-go/blob/master/doc/spec.md) has it, with `set`, and
with `if` and `for` also at the top level of a file.

- There is no `while`, and a function that calls itself is an error when it runs, also through `par`,
  a pipe or `closure`. `closure` is for queues.
- There is no clock and no random function. Dicts keep their order, and `glob` sorts.
- There is no `try`. `attempt` is the only way to go on after an error.
- A string has the bytes of a file, also when they are no UTF-8. `s.elem_ords()` gives them as numbers.

### Files that load others

- `load("./x.star", …)` and `load("../x.star", …)` are relative to the file. `load("x.star", …)` comes from the
  folders of `--path`, in their order, and from nowhere else.
- A file runs once, also when many files load it. Then all that it has is frozen. A load does not
  call `main`.
- The top level of a loaded file cannot use `cd`, `setenv`, `unsetenv` or `sh_phase`: when it runs depends on
  the other files. Put them in a function. The file that `rig FILE` starts can use them.
- A build system exports one struct with the name of its file, `make = struct(OPTIONS = …, setup = …,
  build = …)`. So `make.build` and `cmake.build` do not collide.

## Functions

`[ ]` marks an argument that can be missing. A wrong argument is an error. Relative paths start at
the current directory of the thread.

### Shell text

| Function | Result | Errors |
| --- | --- | --- |
| `sh(text, name = value…)` | `None`. Writes the command to the log and runs it | a command fails |
| `sh_out(text, …)` | the output, without the line ends at its end | a command fails |
| `sh_ok(text, …)` | `True` when it ends well, else `False`. The output is lost | see below |
| `sh_result(text, …)` | `struct(code, out, err)`. `out` and `err` keep their line ends | see below |
| `sh_phase(name, text, [modules], [vars])` | `None`. Runs an inline phase, for `main.star`, or another script from Nix: see State | a command fails |
| `stdin()` | the input that the shell text gives to this function: what is before the `\|`, or in the file after `<` | the input is that of rig itself |

**`$x` in the text is the name `x` of Starlark at this place**: a variable or a parameter of the function, of a function
around it, or a name of the file. An argument `x = value` comes before it, and the environment after it. So most calls
have only the text. `rig check` finds an argument that the text does not use. A function that gives a value to `PATH` reads the old
one with `getenv("PATH")`, because `$PATH` is its own name then.

```python
def compile(src, flags):
    obj = src + ".o"
    sh("show $flags -c $src -o $obj", obj = "out/" + obj)
    return [sh_out("show $flags $f") for f in (src, obj)]

compile("a b.c", ["-O2", "-DNAME=a b"])  # -> ["[-O2][-DNAME=a b][a b.c]", "[-O2][-DNAME=a b][a b.c.o]"]
sh_out("show $x", x = "$HOME `id` '")  # -> "[$HOME `id` ']"
sh_out("show $x end", x = [])  # -> "[end]"
sh_out("show $x $y", x = True, y = 4)  # -> "[true][4]"
sh("show $x", x = 1.5)  # error: $x is a float, want string, int, bool, or a list of them
sh("show $x", x = [1, None])  # error: $x, item 1, is a NoneType
sh("show a$x", x = [1])  # error: x is a list, so it stands alone: write $x with spaces around it
sh("show $unknown")  # error: unknown is not set
```

**A command is a name of Starlark too**: `f` calls the function `f` that this file defines or loads, and `m.f` that of a
struct `m` that it loads. A function comes before a command of rig and before a program. `command f` is never a function,
and a variable is none either. The text must stand in the call: `sh_ok(text)` with a variable cannot call a function of the
file, and that is an error. What a function gets and gives is in "Functions of Starlark in shell text".

```python
def names(*all, undo = False):
    return ["undo"] + list(all) if undo else list(all)

def upper():
    return stdin().upper().strip()

flags = ["a b", "c"]
sh("names --undo $flags | upper | sort -r >list")
read("list")  # -> "UNDO\nC\nA B\n"
sh("command names")  # error: exit code 127
text = "names a"
sh_ok(text)  # error: it must stand in the call
```

**`cwd = dir` is the directory of the command**, also for `./name` and for the files after `<` and `>`. It is no
variable of the text. The directory of the script stays. For more than one command use `scoped` and `cd()`.

```python unix
mkdir("sub/deep")
write("sub/tool", "#!/bin/sh\necho \"$1 in $(basename \"$PWD\")\"\n")
sh("chmod +x sub/tool")
sh_out("./tool a", cwd = "sub")  # -> "a in sub"
sh("show b >list", cwd = "sub/deep")
(exists("sub/deep/list"), exists("list"))  # -> (True, False)
sh("show", cwd = "none")  # error: no such file
```

A value is a string, an int, a bool (`True` becomes `true`), or a list of them. rig finds the names when it loads the
file, so the text must stand in the call: a text that the script puts together gets only what the arguments bring.
Programs do not get the variables.

**The text is one command, or one pipe.** Starlark has the order of commands, `if`, `for`, `cd()` and `setenv()`, so there is
one way to write each. A `( )` can have many lines.

```python
mkdir("d")
sh("""
    show (
        -O2 # a comment
        "a b"
    ) >d/list
""")
sh_out("cat d/list | tr a-z A-Z")  # -> "[-O2][A B]"
sh("cat d/list; rm d/list")  # error: a second command: write a second sh()
sh("test -e d && rm -r d")  # error: use sh_ok() with the `if`, `and` and `or` of Starlark
sh("cd d")  # error: write cd(), and scoped() for a part of a script
sh("show $(cat d/list)")  # error: write x = sh_out() before it, and $x here
```

`sh_ok` and `sh_result` answer for a command that failed. A program for another cpu is one too, with exit code 126. These are errors there too, because they are
faults of the script: wrong syntax, a variable that is not set, a glob without a match, an option that rig does not
have, and `fail()` or another error in a Starlark function that the text calls.

```python
sh("false")  # error: exit code 1
sh_ok("test -e nothing")  # -> False
r = sh_result("sh -c 'echo out; cat nothing'")
(r.code, r.out) # -> (1, "out\n")
"nothing" in r.err  # -> True
sh_ok("cat *.none")  # error: *.none

def broken():
    fail("no way")

sh_ok("broken")  # error: no way
```

### Files

| Function | Result | Errors |
| --- | --- | --- |
| `read(path, [size])` | the content as a string, or only its first `size` bytes | the file cannot be read |
| `write(path, text)` | `None`. Makes the file, or replaces its content. A new file has the mode 644 less the umask, an old one keeps its mode | the folder is not there |
| `exists(path)` | if there is something. A link without a target does not exist | |
| `mkdir(path)` | `None`. Makes the folder and those above it | a file is in the way |
| `glob(pattern, [dirs = False])` | the files that match, sorted, or the folders. `*` and `?` stay in one folder, `**` is any depth, and names with a dot at the start match too. A result has no `./` and no `//`. No match gives `[]` | a folder cannot be read |
| `which(name)` | the path of a program on `PATH`, or `None` | |
| `beside(name)` | the full path of what is beside the file that calls it, for data that comes with a module. `beside(".")` is its folder. A module of a package has only the other `.star` files of the package beside it | it is not there, or the text is from `-c` |
| `rig_exe()` | the path of rig, to start it again | |
| `stat(path)` | `struct(kind, mode, size, mtime)`, or `None` when nothing is there. It does not follow a link. `kind` is `file`, `dir`, `link` or `other`; `mtime` is a string for `touch -d @…`, with all its digits | the folder cannot be read |
| `walk(dir)` | all that is below the folder, sorted, as a list of `struct(path, rel, kind, mode, size, target)`. It does not go into links; `target` is that of a link, or `""` | a folder cannot be read |
| `realpath(path)` | the full path without links | it is not there |
| `download(url, to)` | `None`. Writes what the address answers to a file. It follows redirects and uses the proxy in `https_proxy`, `http_proxy` or `all_proxy`. HTTPS has the roots of the system, or its own when the system has none | another answer than 200, no answer in 10 minutes, or a file that ends early. Then there is no file |

Bytes are joined with `+`: `write(to, read(a) + read(b))`.

```python
mkdir("d/e")
sh("printf '\\377\\000' > d/b.txt")
write("d/e/a.txt", "")
glob("**/*.txt")  # -> ["d/b.txt", "d/e/a.txt"]
glob("d/*", dirs = True)  # -> ["d/e"]
glob("./d//*.txt")  # -> ["d/b.txt"]
glob("d/e/../*.txt")  # -> ["d/b.txt"]
glob("*.none")  # -> []
list(read("d/b.txt").elem_ords()) # -> [255, 0]
exists("d/none")  # -> False
write("none/x", "")  # error: none/x
beside("hello.star") == beside(".") + "/hello.star"  # -> True
beside("none.star")  # error: none.star
which("no-such-program")  # -> None
exists(rig_exe())  # -> True
read("d/b.txt", 1) == read("d/b.txt")[:1]  # -> True
ln("-s", "b.txt", "d/link")
touch("-d", "@7.5", "d/b.txt")
chmod("444", "d/b.txt")
(stat("d/link").kind, stat("d").kind, stat("d/none"))  # -> ("link", "dir", None)
s = stat("d/b.txt")
(s.kind, s.mode == 0o444, s.size, s.mtime)  # -> ("file", True, 2, "7.500000000")
[(e.rel, e.kind, e.target) for e in walk("d")]  # -> [("b.txt", "file", ""), ("e", "dir", ""), ("e/a.txt", "file", ""), ("link", "link", "b.txt")]
realpath("d/link").endswith("/d/b.txt")  # -> True
download("none://x/y", "y")  # error: unsupported protocol scheme
```

### Commands as functions

The commands inside of rig are functions too, **word for word**: `cp("-r", src, to)` is `cp -r $src $to`. A list gives one
argument for each item. They write nothing to the log. Options, and what is an error, are those of
[the commands](#commands-inside-of-rig).

| Function | Result |
| --- | --- |
| `cp([option…], from…, to)` | `None` |
| `mv([option…], from…, to)` | `None` |
| `rm([option…], path…)` | `None` |
| `ln([option…], target…, link)` | `None` |
| `chmod([option], mode, path…)` | `None` |
| `touch([option, time], path…)` | `None` |
| `replace(path, old, new)` | `None` |
| `test(word…)` | `True` or `False` |
| `dirname(path)` | the folder of the path, as a string |
| `basename(path, [end])` | the last name of the path, without the end |
| `readlink(path)` | the target of a link |
| `mktemp("-d")` | the path of a new folder in `TMPDIR`. The script removes it |

An option stands as text in the call, also in `[ ]`, `when()`, `a if b else c` and `attempt(rm, "-r", dir)`. Each other value is
a name, also when it starts with `-`, so a list of files needs no `--` before it. A mode is text: `"644"`. `print`, `read`,
`%` and `getenv("PWD")` do what `echo`, `cat`, `printf` and `pwd` do, and `mkdir(path)` is `mkdir -p`.

```python
write("a.h", "#include <old.h>\n")
mkdir("inc/sub")
cp("a.h", "inc")
cp("-r", "inc", "copy")
replace("copy/a.h", "<old.h>", "<new.h>")
read("copy/a.h")  # -> "#include <new.h>\n"
ln("-s", "a.h", "link.h")
readlink("link.h")  # -> "a.h"
(test("-L", "link.h"), test("-d", "a.h"), test("!", "-e", "none"))  # -> (True, False, True)
chmod("-R", "u=rwX,go=rX", "copy")
rm("-rf", glob("*.h"), "copy")
glob("**/*.h")  # -> ["inc/a.h"]
(dirname("a/b.c"), basename("a/b.c", ".c"))  # -> ("a", "b")
chmod(0o644, "inc/a.h")  # error: a mode is text
force = True
rm("-r" if force else "-R", when(force, "-f"), "none")
name = "-rf"
write(name, "")
rm([name])
def drop(*files): rm(files)
write(name, "")
drop(name)
exists(name)  # -> False
rm("none")  # error: none
cp("--parents", "inc/a.h", "x")  # error: --parents is not in rig
tmp = mktemp("-d")
stat(tmp).kind  # -> "dir"
rm("-r", tmp)
```

### Directory and environment

| Function | Result | Errors |
| --- | --- | --- |
| `cd(dir)` | `None`. Changes the directory of this thread | it is no folder |
| `getenv(name, [default])` | the value as a string. `getenv("PWD")` is the current directory | the name is not set, and there is no default |
| `setenv(NAME = value…)` | `None`. A value is a string, an int or a bool (`True` becomes `true`) | `PWD`, or a NUL in the value |
| `unsetenv(name…)` | `None`, also when it was not set | `PWD` |
| `scoped(f, …)` | what `f(…)` gives. What it did to the directory and the environment ends with it | those of `f` |
| `args` | no function: the list of the arguments of the script | |

```python
setenv(CC = "cc", N = 1)
getenv("CC") + getenv("N")  # -> "cc1"
getenv("NOTHING")  # error: NOTHING is not set
getenv("NOTHING", "x")  # -> "x"

def change():
    setenv(CC = "clang")
    return sh_out("echo $CC")

scoped(change)  # -> "clang"
getenv("CC")  # -> "cc"
unsetenv("CC")
getenv("CC", None)  # -> None
```

### Flow

| Function | Result | Errors |
| --- | --- | --- |
| `par(f, items, [jobs])` | the results of `f(item)` in the order of the items. `jobs` calls run at once, without it one for each processor. Each call has its own copy of the directory and the environment. What the calls share is frozen | the first one in the order of the items. All calls run first |
| `when(cond, item…)` | a list of the items when `cond` is true, else `[]`. For the arguments of a command. The items are computed in both cases | |
| `closure(roots, next, [key])` | the roots and all that `next(item)` gives for them, first in, first out. Each item comes once, and `next` sees it once. `key(item)` says what is the same item | `next` gives no list, or a key is a list or a dict |
| `attempt(f, …)` | `struct(ok, value, error)`: `value` is what `f(…)` gives, or `error` is the message | |
| `struct(name = value…)` | a value with these fields | |
| `log(text)` | `None`. Writes a line to the log (stderr). `print` writes to the output | |
| `set_build(c)` | `None`. Shell text gives `c` to each function whose first parameter is `c`. For `main.star`, in `main`: what the top level of a file sets does not reach `main` | |
| `new_build(spec, systems, name = value…)` | the build `c`, see State. For `main.star` | |
| `cpu_count()` | the number of processors | |
| `every(seconds, f)` | `None`. Calls `f(last)` after each interval, in a thread of its own, until the build ends. `last` is what `f` gave before, at first `None`. An error of `f` goes to the log and ends the calls, not the build | |
| `load_module(path)` | `load` for a path that the script computes. It gives a struct with all that the file has | another file than the one that rig starts calls it |

```python
par(lambda n: n * n, [3, 1, 2])  # -> [9, 1, 4]
debug, target = True, ""
flags = ["-O2"] + when(debug, "-g", "-DDEBUG") + when(target, "--target=" + target)
sh_out("show $flags")  # -> "[-O2][-g][-DDEBUG]"
cpu_count() > 0  # -> True
every(3600, lambda last: last)  # -> None
every(0, lambda last: last)  # error: no number of seconds
seen = []
par(seen.append, [1])  # error: frozen
needs = {"app": ["b", "a"], "a": ["c"], "b": ["c"], "c": ["a"]}
closure(["app"], lambda n: needs[n])  # -> ["app", "b", "a", "c"]
closure([3], lambda n: [n - 1] if n else [])  # -> [3, 2, 1, 0]
bad = attempt(lambda: fail("no", 1))
(bad.ok, bad.value, "no 1" in bad.error)  # -> (False, None, True)

def loop(n):
    return loop(n - 1) if n else 0

loop(2)  # error: called recursively
```

### Text and data

| Function | Result | Errors |
| --- | --- | --- |
| `from_json(text)` | the value | it is no JSON |
| `to_json(value, [indent = 0])` | the text. Dicts keep their order. `indent` is the number of spaces for each level | a key is no string, a string is no UTF-8, or JSON has no such value, as for `nan` and infinity |
| `from_toml(text)` | a dict with its keys in the order of the file. The dicts in an array of one line share one order. A date is a string with a time and without parts of a second: `2026-12-28` gives `"2026-12-28T00:00:00Z"` | it is no TOML, or the TOML library loses a key of it |
| `from_yaml(text)` | the value, with the keys of a dict sorted. A date is a string as in `from_toml`, and no text gives `None` | it is no YAML, a key is no string or comes twice, or it has more than one document |
| `re_sub(pattern, repl, text)` | the text with each match replaced. `${1}` in `repl` is a group | the pattern is wrong |
| `re_find(pattern, text)` | the first match and its groups as a tuple of strings, or `None`. A group without a match is `""` | the pattern is wrong |
| `re_find_all(pattern, text)` | the list of all matches, each as `re_find` gives it. No match gives `[]` | the pattern is wrong |
| `sha256(text)` | the hash of the bytes, in hex | |
| `base64_to_hex(text)` | the bytes in hex | it is no base64 with `=` at the end |
| `from_xml(text)` | the first element as `struct(tag, attrs, children)`. Text is a string in `children`; comments, prefixes of names and text of only spaces are lost | it is no XML |
| `to_toml(value, [like])` | the text of a dict. `like` is the old text of a file: a key whose value is the same keeps its line, and comments stay. The comments of an entry of `[[tables]]` belong to its position. Keys keep their order, but in each table the values stand before the tables in it. A list of dicts becomes `[[tables]]` | a key is no string, a string is no UTF-8, or TOML has no such value, as for `None` |
| `cli(commands, [short], [doc], [raw])` | `None`, or it ends rig with an exit code. It calls a function with the `args` of the script: see Scripts for people | the function cannot be a command |

The patterns are those of Go ([RE2](https://github.com/google/re2/wiki/Syntax)), without a look ahead or back.
`(?m)` makes `^` and `$` match at each line.

```python
to_json({"b": [1, None], "a": True})  # -> '{"b":[1,null],"a":true}'
to_json({"a": 1}, indent = 2)  # -> '{\n  "a": 1\n}'
to_json({1: 2})  # error: key is int
to_json([float("nan")])  # error: JSON has no nan
to_json(-float("inf"))  # error: JSON has no -inf
to_json(sh_out("printf '\\377'"))  # error: no UTF-8
from_json('{"a": 1.5}')["a"]  # -> 1.5
from_json("{")  # error: json
from_toml("b = 1\na = [2026-12-28]")  # -> {"b": 1, "a": ["2026-12-28T00:00:00Z"]}
list(from_toml("[z]\nb = 1\na = 2\n[[l]]\ny = 1\nx = 1\n[[l]]\nx = 1\ny = 1")["l"][1])  # -> ["x", "y"]
from_yaml("b: [1, 1.5, ~]\na: {x: 'yes', y: true}")  # -> {"a": {"x": "yes", "y": True}, "b": [1, 1.5, None]}
from_yaml("d: 2026-12-28")  # -> {"d": "2026-12-28T00:00:00Z"}
from_yaml("a: 1\n---\nb: 1")  # error: more than one document
from_yaml("1: a")  # error: a key is no string
from_yaml("a: [")  # error: yaml
x = from_xml("<a b='1'>\n <c>text</c> </a>")
(x.tag, x.attrs, [(e.tag, e.children) for e in x.children])  # -> ("a", {"b": "1"}, [("c", ["text"])])
from_xml("<a>")  # error: xml
to_toml({"b": {"c": [1, {"d": True}]}, "a": "x", "l": [{"n": 1.0}]})  # -> "a = \"x\"\n\n[b]\nc = [1, { d = true }]\n\n[[l]]\nn = 1.0\n"
old = "# why\n[p]  # x\na = '1' # y\nb = 2\n"
to_toml({"p": {"a": "1", "b": 3}}, like = old)  # -> "# why\n[p]  # x\na = '1' # y\nb = 3\n"
to_toml({"a": None})  # error: toml: cannot write None
to_toml({"re": "\\d", "it's": "a\tb\\"})  # -> "re = '\\d'\n\"it's\" = \"a\\tb\\\\\"\n"
re_sub("(?m)^v([0-9]+)", "${1}.0", "v1\nv2")  # -> "1.0\n2.0"
re_find("lib([a-z]+)(x)?", "/libz.so")  # -> ("libz", "z", "")
re_find("none", "text")  # -> None
re_find_all("([a-z])=([0-9]?)", "a=1 b=")  # -> [("a=1", "a", "1"), ("b=", "b", "")]
re_find_all("none", "text")  # -> []
sha256("")[:8]  # -> "e3b0c442"
base64_to_hex("AAH/")  # -> "0001ff"
```

## The module `@host`

Only `rig tool` has it, so a `load("@host", …)` in a build is an error.

| Function | Result | Errors |
| --- | --- | --- |
| `now()` | the seconds since 1970, a float. So a duration is a number of seconds | |
| `format_time(seconds)` | the time as `2026-12-28T23:00:00Z`, always UTC, without parts of a second | it is no number |
| `parse_time(text)` | the seconds of such a text, of one with another zone, or of a date | it is no date |
| `http_get(url, [headers])` | `struct(status, headers, body)`, for each answer, also 304 and 403. It follows redirects. The names in `headers` have small letters | no answer, or none in 10 minutes |

```python tool
load("@host", "format_time", "http_get", "now", "parse_time")

format_time(parse_time("2026-12-29T01:00:00+01:00"))  # -> "2026-12-29T00:00:00Z"
parse_time("2026-12-29") - parse_time("2026-12-28")  # -> 86400.0
parse_time("tomorrow")  # error: no date
now() > parse_time("2026-01-01")  # -> True
http_get("none://x")  # error: unsupported protocol scheme
```

## Scripts for people

`cli(f)` makes a command of a function, and `cli({"build": build, "test": test})` a script with subcommands. The
parameters are the arguments. Those after `*` are options: `jobs = 4` is `--jobs 4` or `--jobs=4` and wants a number,
`json = False` is the switch `--json`, and an option without a default must be there. A `_` in the name is `-`, and one at
its end is not in the name: `for_` is `--for`. `short = {"j": "json"}` gives `-j`. All after `--` are arguments.
`raw = ["update"]` names commands that only start another program: such a function has only `*args`, and gets all as it
is, also options and `--help`.

`--help` prints the documentation of the function, and without a command `cli` lists them all, with `doc` before them.
A wrong command line ends with exit code 2 and the usage. The function ends the script with what it gives: `None` and
`True` are exit code 0, `False` is 1, and a number is itself. The text of `fail()` is a message for people, so it comes
without the calls.

```python greet.star
def greet(name, *others, times = 1, loud = False):
    """says hello

    --times N: so often"""
    for _ in range(times):
        for n in [name] + list(others):
            print("HELLO" if loud else "hello", n)

def check(what):
    if what == "wall":
        fail("a wall says nothing")
    return what == "door"

def main():
    cli({"greet": greet, "check": check}, short = {"n": "times"})
```

```console
$ rig greet.star greet you -n 2
hello you
hello you
$ rig greet.star greet --loud -- a -b
HELLO a
HELLO -b
$ rig greet.star greet --help
usage: greet [-n|--times TIMES] [--loud] NAME [OTHERS]...

says hello

    --times N: so often
$ rig greet.star greet
NAME is missing
usage: greet [-n|--times TIMES] [--loud] NAME [OTHERS]...
$ rig greet.star check wall
Error: a wall says nothing
$ rig greet.star
commands:
  greet [-n|--times TIMES] [--loud] NAME [OTHERS]...
      says hello
  check WHAT
```

## The shell

This is the language of the inline phases in Nix and of `sh()`. It looks like `sh`, and what both have does the same as in `dash`
in the locale `C.UTF-8`, apart from the points in bold and the small differences below. It has one rule more, and that makes
the quotes needless: **the text splits into words first, and the values go in after that.**

- **`$x` and `$(…)` are always part of exactly one word**, with any value. The value is never split, is no pattern,
  is no option of a command inside of rig, and is never code. So `$x`, `$out/lib` and `-o$x` need no quotes, and `rig check` refuses them.
- **A list gives one word for each item**: `flags=(-O2 -Wall)`, and then `cc $flags $file`. An empty list gives no word. `$flags` must be
  a word of its own, without quotes. The environment has only one text for a name: `export CFLAGS=$(echo $flags)`.
- **`( )` is a list of words, on as many lines as you want, with comments.** It stands after a command, after `name=` and in
  `for x in (…)`. It takes the place of a `\` at the end of a line, which is an error.
- **`${…}` belongs to Nix.** In shell text it is an error that says what to write. When a letter comes after a name, quotes end it:
  `"$l"w`.
- **`mod.fn_name` calls a Starlark function** when the phase has the module `mod`. `sh()` has the names of its file.
- Quotes are for literal text with a space or a special character: `"-DNAME=a b"`, `'$ORIGIN'`.

```sh rig only
flags=(-O2 "-DNAME=a b")
show $flags $file -o$file    # -> [-O2][-DNAME=a b][my file.c][-omy file.c]
show (
  $flags        # why these
  -j$njobs
  "$l"w.pc $src/lib$l.a
) end                        # -> [-O2][-DNAME=a b][-j4][ncursesw.pc][/src/libncurses.a][end]
none=()
show $none end               # -> [end]
star='*'
show $star $(echo "a b"; echo c)     # -> [*][a b
# -> c]
for f in $flags x; do echo $f; done     # -> -O2
# -> -DNAME=a b
# -> x
all=($flags $file)
show $all                    # -> [-O2][-DNAME=a b][my file.c]
show x$flags                 # error: flags is a list, so it stands alone: write $flags with spaces around it
show "$flags"                # error: write $flags without quotes
one=$flags                   # error: write one=($flags)
echo $(echo $flags) >f       # one text, with a space between the items
for f in $file; do echo $f; done     # error: file is one word, so this `for` runs one time
for f in $(ls); do echo $f; done     # error: a $( ) is one word
echo ${file}                 # error: write $file
echo ${l}w.pc                # error: write "$l"w.pc
echo ${src%/*}               # error: write $(dirname $src)
echo $l_dir                  # error: When you want $l and the text _dir, write "$l"_dir
```

The rest is as in `sh`: `|`, `&&`, `||`, `!`, `;`, `<`, `>`, `>>`, `2>&1`, `x=y`, `x=y command`, `export`, `cd`, `command`, `if`, `for`, `case`, `test` and globs.

```sh
name=libz.so.1
echo "$(basename $name .1)" "$(dirname a/b/c)"     # -> libz.so a/b
printf '%s\n' b a >list
test -f list && cat list | sort >sorted
for f in *; do echo "$f"; done
# -> list
# -> sorted
case $name in *.so*) echo shared ;; *) echo other ;; esac     # -> shared
if ! test -e none; then echo "none is not there"; fi     # -> none is not there
```

There are no functions, no `while`, `eval`, `trap`, `&`, backquotes, arithmetic, here-documents, subshells, `set` or `$1`. Each is an error before the first
command runs, and it says what to write. A Starlark function is the place for more.

```sh rig only
while true; do true; done    # error: use a function in a .star file
echo $((1 + 1))              # error: arithmetic
set -- a b                   # error: a list has a name: flags=(-O2 -Wall)
echo "$1"                    # error: give the value a name
```

An error shows the line and the place:

```console
$ rig -c 'sh_phase("build", "true\ncc -c x$flags", vars = {"flags": ["-O2"]})'
Traceback (most recent call last):
  -c:1:9: in <toplevel>
  <builtin>: in sh_phase
Error: build:2: flags is a list, so it stands alone: write $flags with spaces around it
    cc -c x$flags
          ^^^^^^^
```

### Commands inside of rig

They do the same on Linux, macOS and Windows, with the options that the set uses. Another option is an error,
and `command cp …` starts the program. All other names come from `PATH`.

| Command | Options | Notes |
| --- | --- | --- |
| `mkdir` | `-p` | |
| `cp` | `-r` `-R` `-a` `-p` `-L` `-P` `-f` `-s` `-l`, `--no-preserve=mode` | `-s` wants absolute paths |
| `mv` | `-f` | also to another file system |
| `rm` | `-r` `-R` `-f` | `-f`: no error when a file is not there |
| `ln` | `-s` `-f` `-n` | |
| `chmod` | `-R` | a mode such as `755`, `u+w,go-w` or `a+rX`. `+x` leaves out what the umask forbids, as in dash. `-w` and `=r` without a letter before them are an error |
| `touch` | `-d @SECONDS` | also with a fraction: `@7.5` |
| `cat` | | files, or the input |
| `echo` | `-n` | a `\` with a meaning in some shells is an error: use `printf` |
| `printf` | | `%s %b %d %x %X %o %%`, with a width and flags, and escapes in the text. Another format is an error |
| `pwd` | | |
| `dirname` | | one path |
| `basename` | | one path, and the end to take away: `basename $f .c` |
| `readlink` | | the target of one link |
| `realpath` | | the full path of one name without links. It is there |
| `mktemp` | `-d` | only `mktemp -d` |
| `replace` | | `replace FILE OLD NEW` changes each OLD in the file. OLD is plain text, no pattern, and it is an error when the file does not have it: so a repair that no longer fits does not pass without a word, as it does with `sed`. A link stays, and the file behind it changes |
| `test` | `-n -z -e -f -d -s -L -h -r -w -x`, `= != -eq -ne -lt -le -gt -ge`, `!` | no `-a` and `-o`: use `&&` and `\|\|` |
| `[` | as `test` | |
| `true` | | |
| `false` | | |
| `:` | | |

An option stands before the names. It stands in the text, or comes from a list of the text, of Starlark or of Nix, because lists
are for flags. Another value that starts with `-`, and a file that `*` found, is an error then, so that a name of a file is
never an option. Write `--` before such a value, and before a list of files: `rm -- $files`. `rm -f` without a name does
nothing.

`test -n $list` is an error for an empty list, which gives no word: write `test -n $(echo $list)`.

```sh
mkdir -p a/b
printf '%03d|%-4s|%x\n' 7 ab 255 | cat     # -> 007|ab  |ff
echo one >a/x
cp -r a c; mv c/x c/y; rm -rf a
chmod 600 c/y; chmod -R u+w,go-w,a+rX c
touch -d @0 c/b
ln -s y c/link
cat c/link     # -> one
echo c/*     # -> c/b c/link c/y
dash=-r
touch -- $dash; rm -- $dash
```

```sh rig only
flags=(-p d/e); mkdir $flags; echo d/*     # -> d/e
echo "#include <a.h>" >x.h
replace x.h "<a.h>" "<b.h>"; cat x.h     # -> #include <b.h>
replace x.h "<a.h>" "<b.h>"     # error: exit code 1
dash=-r
rm $dash     # error: options go first
chmod -- -w f     # error: depends on the umask
cp --parents a b     # error: --parents is not in rig
printf '%c' x     # error: the format "%c"
```

### Functions of Starlark in shell text

In `sh()` a command name is a name of the file, see "Shell text". An inline phase has no file around it, so there a call is
`mod.fn_name`, when the phase has the module `mod`:

- A phase has the modules of `builder/`, the build systems in `uses` and the modules of the package.
- `mod` is the name of the file without `.star`, `fn_name` is the name in Starlark, and a `-` in the name of the
  file is `_`. When the file exports a struct with its own name, `fn_name` is a field of it. A name that starts
  with `_` is only for its own file.
- When the module has no such function it is an error, also in an `if`, and rig does not look in `PATH`. It is the same for a `-` in
  the name. All other names with a dot are programs, and `command mod.name` is always one.

The rest is the same in both:

- Arguments are strings. `--undo` is `undo = True`, `--jobs=4` is `jobs = "4"`, a `-` in the name of an
  option is `_`, and after `--` all are positional. A list can bring options, the value of another
  variable is never one. A first parameter `c` gets the build.
- A string goes to the output with a line end, and a list of strings gives one line for each. `None` prints nothing,
  `False` is exit code 1, and another type is an error.
- `fail()` stops the phase, also in an `if`, before `||`, and in `sh_ok` and `sh_result`.
- What the function does to the environment stays in the script, and the directory does not change. In a pipe and in `$(…)`
  the environment ends there too, as in dash. `stdin()` has the text before the `|`.

```python my_mod.star
def linklib(name, version = ""):
    return "lib" + name + ".so" + version

def names(*all, undo = False):
    return ["undo"] + list(all) if undo else list(all)

def has(x):
    return x == "yes"

def upper():
    return stdin().upper().strip()

def go_on(c):
    setenv(JOBS = c.njobs)

def broken():
    fail("no way")
```

```sh rig only
ln -s x $(my_mod.linklib ncurses --version=.6)
echo *                                    # -> libncurses.so.6
my_mod.names --undo a -- --b              # -> undo
# -> a
# -> --b
if my_mod.has no; then echo wrong; else echo "no"; fi     # -> no
printf 'a\nb' | my_mod.upper              # -> A
# -> B
flags=(--undo a); my_mod.names $flags     # -> undo
# -> a
my_mod.go_on
echo $JOBS                                # -> 4
if my_mod.none; then true; fi             # error: the module my_mod has no none
if my_mod.go-on; then true; fi            # error: my_mod.go_on
if my_mod.no-such; then true; fi          # error: the module my_mod has no no_such
if my_mod.broken || true; then true; fi   # error: no way
my_mod._hidden                            # error: only for its own file
```

Small differences to dash with coreutils:

- An empty entry of `PATH` is not the current directory, and `cd` does not read a `CDPATH` from outside.
- What is inside of rig does not need `PATH`: `cat` works also with `PATH=/none`.
- Patterns read UTF-8 in each locale. `cd //` goes to `/`.
- Programs get no `OLDPWD`. The texts of error messages are not the same.

### No failure gets lost

Each command that fails stops the script, but not where the script asks for its exit code: `if`, `&&`,
`||`, `!`. rig is stricter than `dash -e` here:

| Text | dash -e | rig |
| --- | --- | --- |
| `false \| cat` | goes on | stops, also in an `if`: the script asks only for the last one |
| `echo "$(false)"`, `export x="$(false)"` | goes on | stops |
| `if cd x; make; then` | ignores the `cd` | stops: only the last command is asked |
| `! true` alone | goes on | stops |
| `*.x` without a match | the text `*.x` | stops |
| `yes \| head -1` | goes on | goes on: `head` had enough, so the end of `yes` is no failure |
| `sh -c 'kill -PIPE $$' \| cat` | goes on | stops: `cat` still reads, so SIGPIPE has another reason |
| `cp -s a b \|\| x`, with a relative `a` | runs | stops: `\|\|` and `sh_ok` do not hide what rig cannot do |

As in dash, `test -f x && rm x` goes on when there is no `x`, and `mkdir a && cp b a` when `mkdir`
fails. When such a line is the last one, the script fails.

A glob without a match is an error of the script, as is a variable that is not set. So `if`, `||`, `sh_ok` and `rm -f` do not
catch it: a wrong pattern must not hide. For files that are there only at times, use `glob()` in a Starlark function,
or ask for a name with `test -e`.

```sh rig only
rm -f *.none || true     # error: *.none
if cat *.none; then true; fi     # error: *.none
rm -f none.txt
false || echo "asked"     # -> asked
false | cat     # error: exit code 1
```

## State

`cd(dir)`, `setenv(CC = "cc")` and `unsetenv("CC")` change the current thread. `scoped(f, …)` calls `f`
with a copy of both. `par(f, items)` gives each item a copy, keeps the order of the results, and freezes
what the threads share. So does a pipe with a function in it.

### What a later phase sees

`builder/main.star` does it. `sh_phase` is the first line of this table, but it starts in the current directory.

| What runs | Where it starts | Its environment | Its directory |
| --- | --- | --- | --- |
| an inline phase | the workdir of the first system in `uses`, or `$src` when there is none | stays | ends with it |
| `setup` of a build system | its own workdir, which is made when it is not there | stays | stays |
| a phase of a build system | its own workdir | ends with it | ends with it |
| a phase in a module of the package | where `prepare` and the last `setup` ended | stays | ends with it |

`workdir(c)` is a field of the struct of each build system. For `cmake` and `meson` it is `c.build`, for most others
the folder of the project in the source.

- `sh_phase(name, text, modules = {"core": core}, vars = {"src": c.src})` runs an inline phase. Its
  variables end with it, and programs do not get `vars`: `$src`, `$build`, `$njobs`, `$testsRun`,
  `$cache`, and what `vars` of the phase brings. `$out` is in the environment. A name that is in the environment too is an error.
- `x=y` changes the environment when `x` is in it. When not, it is a variable of this phase. `export` is always the
  environment. `x=y command` is only for this command, also before `mod.fn_name`; before `cd` and `export` it
  is an error.

```python
setenv(MODE = "old", out = "/o")
sh_phase("one", 'MODE=new; mine=1; export KEPT="$src"; mkdir d; cd d', vars = {"src": "/s"})
(getenv("MODE"), getenv("KEPT"), getenv("mine", None)) # -> ("new", "/s", None)
getenv("PWD").endswith("/d")  # -> False
sh_phase("two", 'test "$mine"')  # error: mine
sh_phase("three", "sh -c 'echo [$src$out]' > seen", vars = {"src": "/s"})
read("seen")  # -> "[/o]\n"
```

### The build `c`

`c` is what `builder/prepare.star` made, with `new_build`:

| Field | What it is |
| --- | --- |
| `spec` | a dict with what `package.nix` gives, frozen |
| `out`, `dest` | the output, and where the files go that become the output |
| `src`, `build` | the source, and a folder for a build outside of it |
| `deps`, `roots` | the dependencies, and the folders to search |
| `platform` | the platform that the package is for, a struct: `c.platform.os`, `c.platform.ext.exe`. All below that is as Nix gives it: `c.platform.osNames["cmake"]` |
| `njobs`, `testsRun`, `cache` | the number of jobs, if tests run, and if there is a cache of the compiler |
| `options` | one field for each build system in `uses`: `c.options.cargo.flags`. Another one is an error |

`c.set_spec("vcxproj.properties", value)` is the only way to change it, and later phases see it. In a function
that `par` runs it is an error. `prepare` merges the table `OPTIONS` of each system with what the package
gives. An unknown name or a wrong type stops the build before the first phase. The types are `list`,
`record`, `string`, `bool` and `int`.

```python
c = new_build({"name": "x", "cargo": {"flags": ["-v"]}}, ["cargo"], out = "/o", njobs = 4)
(c.out, c.njobs, c.spec["name"], c.options.cargo.flags)  # -> ("/o", 4, "x", ["-v"])
c.options.cmake  # error: cmake
c.set_spec("cargo.flags", [])
(c.options.cargo.flags, c.spec["cargo"])  # -> ([], {"flags": []})
c.set_spec("none.flags", [])  # error: the spec has no none
par(lambda n: c.set_spec("name", n), ["y"])  # error: not in a function that par
```

### Values from Nix

Nix has shell text or the name of a function, and never Starlark.

- `${…}` is for store paths and simple words: `${platform.cpu}`, `${pkgs.zlib}/lib`.
- **`vars` of a phase** brings all else: a text with a quote, a space or a `$`, and each list. A Nix list never becomes text.

```nix
{
  name = "links";
  vars.libs = [ "form" "menu" ] ++ on (platform.os != "windows") [ "tinfo" ];
  run = "for l in $libs; do ln -s $l.so $out/lib/lib$l.so; done";
}
```

- A phase can call a function in a `.star` file, and gives it the values as arguments. `--` stands before a list, so that a flag in it
  is no option of the function. In Nix, `''` ends a string, so the empty word is `""`:

```nix
vars.target = target;
run = "flang_rt.gfortran ${toolchain} -- $target";    # package.nix
```

```python
def gfortran(c, toolchain, *target):
    sh("$toolchain/bin/cc $target")
```

A phase that only takes files away is a list in the package, beside `install` and `links`: `remove = [ "bin/egrep" "lib/*.la" ];`. The names start at `$out`, and one
that is not there is an error.

The `.star` files of a package are in the folder of its `package.nix`. A `variant` has those of its base: the module of
`flang-rt` is `pkgs/ll/llvm/flang_rt.star`. An inline phase has a module when its text has `name.` in it, or when
the list of phases names it.

### The check of files and phases

`rig check` runs nothing, so it finds only what the text shows. It is in treefmt, for all `.star` files:

- wrong syntax, also in the text of `sh`, `sh_out`, `sh_ok` and `sh_result`, and `while`
- needless quotes in shell text, and `x = x` in a call of `sh`: there is one way to write each
- a name that nobody defines, and a name in `load` that the file does not have
- `make.biuld`, when `make` is a struct that the file or a loaded one makes with `struct(…)`
- `c.optons`, when `c` is a parameter
- in the text of `sh()`: a function with the name that only a phase has for it, such as `core.tool` where the file has `tool`
- in shell text: `mod.fn_name` that the module does not have, and a variable with a small first letter that nobody sets. In a phase
  also a list where one word stands, and a word where a list stands

It does not see a text that the script puts together, a recursion, or a name with a capital: that is the
environment, and only the build knows it. In shell text a name with a dot whose first part is no module, such as
`cor.tool`, counts as a program.

`rig check --phases FILE` does it for each phase of each package. `nix/phases.nix` writes the JSON, and the check
`package-phases` in `nix/checks.nix` runs it:

```json
[{
    "package": "jq",
    "platform": "x86_64-linux",
    "env": ["CFLAGS"],
    "modules": {"autotools": "/nix/store/…/systems/autotools.star"},
    "phases": ["autotools.build", {"name": "links", "vars": {"libs": ["z"]}, "run": "for l in $libs; do …"}]
}]
```

`modules` has all that shell text can call, with the build systems in `uses`. A name in the list of phases is
checked as a call. What an inline phase exports is known in all of them. The shell text in `pyapp.overrides.*.run`
is no phase, so nothing checks it.

```console
$ rig -c 'write("bad.star", "def f(c):\n    sh(\"echo $x\")\n    return c.optons\n")'
$ rig check bad.star
bad.star:2: nobody sets $x
    echo $x
         ^^
bad.star:3:14: the build c has no optons
```

## Source

`shparse.go` reads the text, `shrun.go` runs it, `shglob.go` has the patterns and `shcmds.go` the
commands inside of rig. `shnames.go` brings the names of Starlark into shell text, and finds needless quotes. What only one system has is in `os_unix.go` and `os_windows.go`.

`spec_test.go` runs the examples of this file. A test fails when a function or a command of rig is not in it.
After a change of this file alone use `go test -count=1`: the cache of Go does not see it.

`go test` wants `dash` and `make` on `PATH`. `testdata/shell` has the scripts: `same` (the same output and
files as in dash, for what both have), `refuse` (the first line is a part of the message), and `unquoted` (without quotes in
rig as with quotes in dash). `RIG_RANDOM="10000 5000"` compares 5000 random scripts from seed 10000 on.
