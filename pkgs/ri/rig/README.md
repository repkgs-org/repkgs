# rig (working name)

A draft: a replacement for nushell in repkgs. Starlark (go.starlark.net) with one syntax
extension for commands, in one static binary. Nothing in the set uses it yet.

## Why

- **Small surface.** Starlark is a small, specified language that looks like Python. nu changes
  between releases, and `lints/nu` has rules only for its traps: exit codes lost in a stream,
  glob order, deprecated commands.
- **Hermetic by construction.** Modules are frozen after load, there is no clock and no random
  function, dicts keep their order, `glob` sorts.
- **Small seed.** 4.6 MB against 54 MB for the nu of the seed. Go cross compiles without a C
  toolchain.
- Speed is no reason. A build loads the nu builder in about 50 ms.

## Commands

```python
$ make -j{c.njobs} {flags}                      # a statement: echo, run, fail when it fails
host = $(rustc -vV).lines()                     # $( ) is a value, a method runs it
$({script} --prefix={c.out}).env(CC = "cc").run()
n = $(git ls-files | wc -l).text()              # fails when any stage fails
if $(cc -c probe.c).ok(): …                     # the exit code is asked for by name
```

It is not a shell. One word is one argument, whatever `{expr}` holds. `{list}` alone in a word
gives one argument for each element, `None` gives none. `'…'` is literal, `"… {expr}"` has
spaces. There are no variables, globs, redirects or `&&`. `$(cmd)` alone on a line is an error,
because it would run nothing.

`$` becomes plain Starlark calls before the parser sees the file (`src/dollar.go`, 340 lines), so
starlark-go needs no fork. Lines in errors are true, columns are not.

The other possibility is a POSIX shell inside, `sh("""…""")` with mvdan.cc/sh. People know it, and
upstream snippets paste in. But word splitting, quoting and lost exit codes come back, and these
are what "no bash" removed. Not chosen; a function can add it later.

## State

A build changes directory and environment, and later phases see it (nu: `def --env`). Here
`cd(dir)` and `setenv(CC = "cc")` change the current thread. `par(f, items)` gives each item a
copy, keeps the order of the results, and freezes what the threads share.

A phase is a function of the build: `def configure(c):`, with `c.out`, `c.src`, `c.njobs`,
`c.platform`, `c.options`. Inline phases stay strings in package.nix, with `c` in scope:

```nix
phases.after."autotools.install" = { name = "sh-alias"; run = "$ ln -s bash {c.out}/bin/sh"; };
```

## What we lose

- **Types.** nu checks signatures when it parses. `rig check` finds syntax errors and undefined
  names only. starlark-go has no type annotations; google/starlark-go#684 is open.
- **Editors and formatters.** Tools for Starlark do not know `$`. treefmt needs `rig fmt`, or
  the call form `run(["make", …])` without new syntax.
- **`try`.** Starlark has no exceptions. The .nu files have 12 `try`; `attempt(f)` is for them.
- **Lookaround in regular expressions.** Go's regexp has none. Four patterns need a rewrite.
- We own about 1300 lines of Go.

## Order of the move

About 8400 lines of nu in 128 files.

1. **Lock-file producers** (`builder/fetch/`). Each is a script of its own with JSON at both
   ends, so nu and rig can work side by side.
2. **The builder**, with the build systems and the phases of the packages, in one step: a build
   is one process. Outputs are content-addressed, so the test is that they stay the same.
3. **The bootstrap recipes**, then nu leaves the seed.
4. **uptrack, tools, bench**, or they stay nu: they need no seed.

## State of the draft

- `src/lib/fetch/cargo.star` against `builder/fetch/cargo.nu`: the same bytes to `jig nix-store`
  for the Cargo.lock of ruby 4.0.7 and of one other source, and for one without crates
  (`src/testdata/compare-cargo.sh`, with a stand-in for jig).
- `src/lib/systems/make.star` is make.nu. A small test project configures, builds and installs.
- Not done: a build of a real package in Nix, package.nix, `prepare`, `finish`, an HTTP client,
  TOML output, any platform but x86_64-linux.

## Open

1. Commands: the `$` syntax, or a POSIX shell inside?
2. Does uptrack move too, or only what runs in a build?
3. Is it acceptable to start without types?
4. The name.
