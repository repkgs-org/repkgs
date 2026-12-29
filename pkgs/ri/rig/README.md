# rig (working name)

A small build language in place of nushell in repkgs: Starlark (go.starlark.net) with a small POSIX
shell inside, in one static binary. The bootstrap, the downloads of sources, the producers in
`builder/fetch/`, the builder and the scripts in `tools/` run in it. uptrack, `repkgs` and bench are still nu.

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

`[ ]` marks an argument that can be missing. A wrong argument is always an error. Relative paths start at
the current directory of the thread.

### Shell text

| Function | Result | Errors |
| --- | --- | --- |
| `sh(text, name = value…, *args)` | `None`. Writes each command to the log and runs it | a command fails |
| `sh_out(text, …)` | the output, without the line ends at its end | a command fails |
| `sh_ok(text, …)` | `True` when all of it ends well, else `False`. The output is lost | see below |
| `sh_result(text, …)` | `struct(code, out, err)`. `out` and `err` keep their line ends | see below |
| `sh_phase(name, text, [modules], [vars])` | `None`. Runs an inline phase, for `main.star`: see State | a command fails |
| `stdin()` | the input that the shell text gives to this function: what is before the `\|`, in the file after `<`, or in the here-document | the input is that of rig itself |

More arguments become `"$@"`, named ones become variables that programs do not get. Starlark wants the
named ones before `*list`. A value is a string, an int or a bool (`True` becomes `true`); a float or a list
is an error. `sh` works on a copy
of the directory and the environment, so a `cd` or an `export` in it ends with it.

`sh_ok` and `sh_result` answer for a command that failed. A program for another cpu is one too, with exit code 126. These are errors there too, because they are
faults of the script: wrong syntax, a variable that is not set, a glob without a match, an option that rig does not
have, and `fail()` or another error in a Starlark function that the text calls.

```python
flags = ["-O2", "-DNAME=a b"]
sh_out('show -j"$n" "$@"', n = 4, *flags)  # -> "[-j4][-O2][-DNAME=a b]"
sh("false")  # error: exit code 1
sh_ok("test -e nothing")  # -> False
r = sh_result("echo out; cat nothing")
(r.code, r.out) # -> (1, "out\n")
"nothing" in r.err  # -> True
sh_out('echo "$x"', x = "$HOME `id` '")  # -> "$HOME `id` '"
sh_out("echo $x", x = [1])  # error: x: a list
sh_out("echo $x", x = 1.5)  # error: want string, int or bool
sh_out("echo $x", x = True)  # -> "true"
sh_ok("echo $unknown")  # error: unknown
sh_ok("cat *.none")  # error: *.none

def broken():
    fail("no way")

sh_ok("example.broken")  # error: no way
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

`cp`, `mv`, `rm`, `ln`, `chmod` and `touch` have no function: they are commands inside of rig, so `sh` needs no
program for them. Bytes are joined with `+`: `write(to, read(a) + read(b))`.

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
sh("ln -s b.txt d/link; touch -d @7.5 d/b.txt; chmod 444 d/b.txt")
(stat("d/link").kind, stat("d").kind, stat("d/none"))  # -> ("link", "dir", None)
s = stat("d/b.txt")
(s.kind, s.mode == 0o444, s.size, s.mtime)  # -> ("file", True, 2, "7.500000000")
[(e.rel, e.kind, e.target) for e in walk("d")]  # -> [("b.txt", "file", ""), ("e", "dir", ""), ("e/a.txt", "file", ""), ("link", "link", "b.txt")]
realpath("d/link").endswith("/d/b.txt")  # -> True
download("none://x/y", "y")  # error: unsupported protocol scheme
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
    return sh_out('echo "$CC"')

scoped(change)  # -> "clang"
getenv("CC")  # -> "cc"
unsetenv("CC")
getenv("CC", None)  # -> None
```

### Flow

| Function | Result | Errors |
| --- | --- | --- |
| `par(f, items, [jobs])` | the results of `f(item)` in the order of the items. `jobs` calls run at once, without it one for each processor. Each call has its own copy of the directory and the environment. What the calls share is frozen | the first one in the order of the items. All calls run first |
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
| `from_toml(text)` | a dict with its keys in the order of the file. A date is a string with a time and without parts of a second: `2026-12-28` gives `"2026-12-28T00:00:00Z"` | it is no TOML, or the TOML library loses a key of it |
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
| `temp_dir()` | the path of a new folder in `TMPDIR`. The script removes it | |
| `http_get(url, [headers])` | `struct(status, headers, body)`, for each answer, also 304 and 403. It follows redirects. The names in `headers` have small letters | no answer, or none in 10 minutes |

```python tool
load("@host", "format_time", "http_get", "now", "parse_time", "temp_dir")

format_time(parse_time("2026-12-29T01:00:00+01:00"))  # -> "2026-12-29T00:00:00Z"
parse_time("2026-12-29") - parse_time("2026-12-28")  # -> 86400.0
parse_time("tomorrow")  # error: no date
now() > parse_time("2026-01-01")  # -> True
stat(temp_dir()).kind  # -> "dir"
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
$ rig greet.star check window || echo "not a door"
not a door
$ rig greet.star
commands:
  greet [-n|--times TIMES] [--loud] NAME [OTHERS]...
      says hello
  check WHAT
```

## The shell

The shell is a subset of POSIX: a script that ends well in rig does the same in `dash` in the locale
`C.UTF-8`, apart from the two points in bold and the small differences below. All else is an error with its line.

- It has words and quotes, `$x`, `${x:-y}`, `${x#y}`, `${x%y}`, `"$@"`, `$(…)`, `|`, `&&`, `||`, `!`,
  redirects, here-documents, `x=y`, `export`, `cd`, `command`, `set --`, `if`, `for`, `case`, `test`,
  globs. A `\` at the end of a line stands between two words or in `" "`, not inside of a bare word.
- It does not have functions, `while`, `eval`, `.`, `trap`, `&`, backquotes, arithmetic and `( )`. Each is an error
  before the first command runs.
- **A variable or a `$(…)` without quotes is one word**, with any value, and its value is never shell text, a
  pattern or an option. More words come from `"$@"` and from a glob in the text. So `for f in $x` and
  `for f in $(…)` are errors.
- **`mod.fn_name` calls a Starlark function** when this text has the module `mod`.

```sh
set -- -O2 -Wall             # a list of words
show "$@" "$file" -o out     # -> [-O2][-Wall][my file.c][-o][out]
name=libz.so.1
echo "${name%.so*}" "${name#lib}" "${none:-default}"     # -> libz z.so.1 default
printf '%s\n' b a >list
test -f list && cat list | sort >sorted
for f in *; do echo "$f"; done
# -> list
# -> sorted
case $name in *.so*) echo shared ;; *) echo other ;; esac     # -> shared
if ! test -e none; then echo "none is not there"; fi     # -> none is not there
```

```sh rig only
show $file $empty end        # -> [my file.c][][end]
star='*'
show $star                   # -> [*]
show $(echo "a b"; echo c)   # -> [a b
# -> c]
for f in $file; do echo $f; done     # error: "$@"
for f in $(ls); do echo $f; done     # error: "$@"
while true; do true; done    # error: while
echo $((1 + 1))              # error: arithmetic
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
| `test` | `-n -z -e -f -d -s -L -h -r -w -x`, `= != -eq -ne -lt -le -gt -ge`, `!` | no `-a` and `-o`: use `&&` and `\|\|` |
| `[` | as `test` | |
| `true` | | |
| `false` | | |
| `:` | | |

An option stands before the names. It stands in the text or comes from `"$@"`, which is for lists of flags. Another
value that starts with `-` is an error, so that a name of a file is never an option. Write `--` before such a
value, and before `"$@"` when it has names of files: `rm -- "$@"`.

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
set -- -p d/e; mkdir "$@"; echo d/*     # -> d/e
```

```sh rig only
dash=-r
rm $dash     # error: options go first
chmod -- -w f     # error: depends on the umask
cp --parents a b     # error: --parents is not in rig
printf '%c' x     # error: the format "%c"
```

### Functions of modules in shell text

A name in shell text is a call when it stands there as `mod.fn_name` and this text has the module `mod`.

- `mod` is the name of the file without `.star`, `fn_name` is the name in Starlark, and a `-` in the name of the
  file is `_`. When the file exports a struct with its own name, `fn_name` is a field of it. A name that starts
  with `_` is only for its own file.
- In a `.star` file, the text has the file itself and what it loads. An inline phase has the modules of
  `builder/`, the build systems in `uses` and the modules of the package.
- When the module has no such function it is an error, also in an `if`, and rig does not look in `PATH`. It is the same for a `-` in
  the name. All other names with a dot are programs, and `command mod.name` is always one.
- Arguments are strings. `--undo` is `undo = True`, `--jobs=4` is `jobs = "4"`, a `-` in the name of an
  option is `_`, and after `--` all are positional. `"$@"` can bring options, the value of another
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
ln -s x "$(my_mod.linklib ncurses --version=.6)"
echo *                                    # -> libncurses.so.6
my_mod.names --undo a -- --b              # -> undo
# -> a
# -> --b
if my_mod.has no; then echo wrong; else echo "no"; fi     # -> no
printf 'a\nb' | my_mod.upper              # -> A
# -> B
set -- --undo a; my_mod.names "$@"        # -> undo
# -> a
my_mod.go_on
echo "$JOBS"                              # -> 4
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
  variables end with it, and programs do not get `vars`: `$src`, `$build`, `$njobs`, `$testsRun` and
  `$cache`. `$out` is in the environment. A name that is in the environment too is an error.
- `x=y` changes the environment when `x` is in it. When not, it is a variable of this phase. `export` is always the
  environment. `x=y command` is only for this command, also before `mod.fn_name`; before `cd`, `export` and
  `set` it is an error.
- `"$@"` is empty at the start of a phase.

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

- **Shell text.** A plain value can stand in the text: `${platform.cpu}`. A value that can have a quote, a space
  or a `$` goes through `env.NAME`, and the text has `$NAME`. A list of store paths can stand after `for d in`.
- **A function in a `.star` file.** The shell text of the phase calls it with the values as arguments, and a list
  is more words. `--` stands before them, so that a flag is no option of the function:

```nix
run = "flang_rt.gfortran ${toolchain} -- ${lib.join " " target}";    # package.nix
```

```python
def gfortran(c, toolchain, *target):
    sh('"$t/bin/cc" "$@"', t = toolchain, *target)
```

The `.star` files of a package are in the folder of its `package.nix`. A `variant` has those of its base: the module of
`flang-rt` is `pkgs/ll/llvm/flang_rt.star`. An inline phase has a module when its text has `name.` in it, or when
the list of phases names it.

### The check of files and phases

`rig check` runs nothing, so it finds only what the text shows. It is in treefmt, for all `.star` files:

- wrong syntax, also in the text of `sh`, `sh_out`, `sh_ok` and `sh_result`, and `while`
- a name that nobody defines, and a name in `load` that the file does not have
- `make.biuld`, when `make` is a struct that the file or a loaded one makes with `struct(…)`
- `c.optons`, when `c` is a parameter
- in shell text: `mod.fn_name` that the module does not have, and a variable with a small first letter that no
  argument and no line of the text sets. `${x:-y}` is no fault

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
    "phases": ["autotools.build", {"name": "sh-alias", "run": "ln -s bash \"$out/bin/sh\""}]
}]
```

`modules` has all that shell text can call, with the build systems in `uses`. A name in the list of phases is
checked as a call. What an inline phase exports is known in all of them. The shell text in `pyapp.overrides.*.run`
is no phase, so nothing checks it.

```console
$ rig -c 'write("bad.star", "def f(c):\n    sh(\"echo $x\")\n    return c.optons\n")'
$ rig check bad.star
bad.star:2: nobody sets $x
bad.star:3:14: the build c has no optons
```

## Source

`shparse.go` reads the text, `shrun.go` runs it, `shglob.go` has the patterns and `shcmds.go` the
commands inside of rig. What only one system has is in `os_unix.go` and `os_windows.go`.

`spec_test.go` runs the examples of this file. A test fails when a function or a command of rig is not in it.
After a change of this file alone use `go test -count=1`: the cache of Go does not see it.

`go test` wants `dash` and `make` on `PATH`. `testdata/shell` has the scripts: `same` (the same output and
files as in dash), `refuse` (the first line is a part of the message), and `unquoted` (without quotes in
rig as with quotes in dash). `RIG_RANDOM="10000 5000"` compares 5000 random scripts from seed 10000 on.
