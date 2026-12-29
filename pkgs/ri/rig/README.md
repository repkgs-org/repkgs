# rig (working name)

A small build language in place of nushell in repkgs: Starlark (go.starlark.net) with a small POSIX
shell inside, in one static binary. Nothing in the set uses it yet.

```console
$ rig [--path DIR]... FILE [ARG]...    # run a file, then its function main
$ rig check FILE...                    # parse and resolve names, run nothing
```

There is no `while`, and a function that calls itself is an error when it runs, also through `par`, a pipe
or `closure`. `closure(roots, next, key = None)` is for queues: it calls `next(item)` for the roots and for
all that `next` gives, first in, first out, each item once, and gives all of them in this order. There is no clock and no random function, dicts keep their order, `glob`
sorts, and a module is frozen after its load. `load("./x.star", …)` is relative to the file,
`load("x.star", …)` comes from the folders of `--path`, and from nowhere else.

## Commands

```python
sh('make -j"$n" "$@"', n = c.njobs, *flags)     # echo, run, fail when it fails
host = sh_out("rustc -vV").splitlines()         # the output, without the line ends at its end
if sh_ok("cc -c probe.c"): …                    # the exit code is asked for by name
r = sh_result("jq --version")                   # r.code, r.out, r.err
```

More arguments become `"$@"`, named ones become variables that programs do not get. Starlark wants the
named ones first. `sh` works on a copy of the directory and the environment. `sh_ok` and `sh_result`
answer for a command that failed. A fault of the script itself, such as a variable that is not set, is
an error there too.

The shell is a subset: a script that ends well in rig does the same in `dash` in the locale `C.UTF-8`,
apart from the two points in bold and the small differences below. All else is an error with its line.

- It has words and quotes, `$x`, `${x:-y}`, `${x#y}`, `${x%y}`, `"$@"`, `$(…)`, `|`, `&&`, `||`, `!`,
  redirects, here-documents, `x=y`, `export`, `cd`, `command`, `set --`, `if`, `for`, `case`, `test`,
  globs. A `\` at the end of a line stands between two words or in `" "`, not inside of a bare word.
  `mkdir cp mv rm ln chmod touch cat echo printf pwd` are inside of rig, with the options that
  the set uses; `command cp …` starts the program.
- **A variable without quotes is one word**, with any value, and its value is never shell text, a
  pattern or an option. More words come from `"$@"` and from a glob in the text.
- **`mod.fn_name` calls a Starlark function** when this text has the module `mod`: the file itself and
  what it loads. `--undo` is `undo = True`, `--jobs=4` is `jobs = "4"`, all else is a string. A string or
  a list of strings goes to the output, `False` is exit code 1. `stdin()` has the text before a `|`. A
  first parameter `c` gets the build. `command mod.name` is always a program.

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

## State

`cd(dir)`, `setenv(CC = "cc")` and `unsetenv("CC")` change the current thread. `scoped(f, …)` calls `f`
with a copy of both. `par(f, items)` gives each item a copy, keeps the order of the results, and freezes
what the threads share. So does a pipe with a function in it.

For `main.star`:

- `set_build(c)`: the build that shell text gives to functions.
- `sh_phase(name, text, modules = {"core": core}, vars = {"src": c.src})` runs an inline phase. Its
  environment stays, its directory and its variables end with it. Programs do not get `vars`.

## Source

`shparse.go` reads the text, `shrun.go` runs it, `shglob.go` has the patterns and `shcmds.go` the
commands inside of rig. What only one system has is in `os_unix.go` and `os_windows.go`.

`go test` wants `dash` and `make` on `PATH`. `testdata/shell` has the scripts: `same` (the same output and
files as in dash), `refuse` (the first line is a part of the message), and `unquoted` (without quotes in
rig as with quotes in dash). `RIG_RANDOM="10000 5000"` compares 5000 random scripts from seed 10000 on.
