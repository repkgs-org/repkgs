package main

import (
	"os"
	"path/filepath"
	"strings"
	"testing"
)

// run executes a script in a fresh directory and returns its global `r` and the error text
func run(t *testing.T, src string) (string, string) {
	t.Helper()
	st := &state{cwd: t.TempDir(), env: map[string]string{"PATH": os.Getenv("PATH")}}
	l := &loader{globals: universe(), mods: map[string]*module{}, st: st}
	vals, err := l.exec("t.star", src)
	if err != nil {
		return "", err.Error()
	}
	if vals["r"] == nil {
		return "", ""
	}
	return vals["r"].String(), ""
}

func TestValues(t *testing.T) {
	for _, c := range []struct{ src, want string }{
		// one word is one argument, whatever it holds
		{`x = "a  b*"` + "\n" + `r = $(printf '[%s]' {x} -j{4} "q {x}" p'$x').text()`, `"[a  b*][-j4][q a  b*][p$x]"`},
		{`r = $(printf '[%s]' {["a b", "c"]} {None} {[]} {{}}).text()`, `"[a b][c][{}]"`},
		{`r = $(printf '[%s]' {""} "").text()`, `"[][]"`},
		{`r = $(printf 'b\na\n' | sort).lines()`, `["a", "b"]`},
		{"r = $(printf '[%s]'\n  a   # why a\n  b).text()", `"[a][b]"`},
		{`r = $(printf '[%s]' {$(echo in).text()}).text()`, `"[in]"`},
		{`r = $(printf '[%s]' {dict(a = "}")["a"]}).text()`, `"[}]"`},
		{`r = $(sh -c 'echo e >&2; exit 3').result().code`, `3`},
		{`r = [$(true).ok(), $(false).ok()]`, `[True, False]`},
		{`r = $(cat).stdin("in").text()`, `"in"`},
		{`r = $(sh -c 'echo $A').env(A = "1").text()`, `"1"`},
		{"mkdir('d')\nsetenv(A = 'x')\ncd('d')\n$ touch f{getenv('A')}\nr = glob('*')", `["fx"]`},
		{"def f():\n  if True: $ touch a\n  return exists('a')\nr = f()", `True`},
		{`r = "$ not a command" # $ nor this`, `"$ not a command"`},
		// each item has its own directory and environment, results keep their order
		{"def f(x):\n  mkdir(x)\n  cd(x)\n  $ touch {x}\n  return glob('*')[0]\nr = [par(f, ['b', 'a', 'c']), glob('**/*')]", `[["b", "a", "c"], ["a/a", "b/b", "c/c"]]`},
		{`r = attempt(lambda: read("none")).ok`, `False`},
		{`r = to_json({"b": 1, "a": ["<", None, True]})`, `"{\"b\":1,\"a\":[\"<\",null,true]}"`},
	} {
		if got, err := run(t, c.src); err != "" || got != c.want {
			t.Errorf("%s\n got %s %s\nwant %s", c.src, got, err, c.want)
		}
	}
}

func TestErrors(t *testing.T) {
	for _, c := range []struct{ src, want string }{
		{`$ false`, "false: exit status 1"},
		{`r = $(false | cat).text()`, "false: exit status 1"}, // no stage hides an exit code
		{`$(false)`, "t.star:1: this command never runs"},
		{`$(false).env(A = "1")`, "this command never runs"},
		{`r = $(none-such).text()`, "none-such is not on PATH"},
		{"x = 1\n\n$ echo {y}", "t.star:3:"}, // true line
		{"$ echo {y}", "undefined: y"},
		{"$ echo a > b", "use .save(path)"},
		{"$ echo $HOME", "use {expr}"},
		{"$ echo *", "use {glob(pattern)}"},
		{"$ echo a | cat", "a pipe is a value"},
		{"$ echo {True}", "bool in a command"},
		{"$ echo -x{[1]}", "list in a command"},
		{"l = []\npar(lambda x: l.append(x), [1])", "frozen"},
	} {
		if _, err := run(t, c.src); !strings.Contains(err, c.want) {
			t.Errorf("%s\n got %q\nwant %q", c.src, err, c.want)
		}
	}
}

// the port of make.nu builds, tests and installs a project
func TestMake(t *testing.T) {
	lib, _ := filepath.Abs("lib")
	st := &state{cwd: t.TempDir(), env: map[string]string{"PATH": os.Getenv("PATH")}}
	l := &loader{globals: universe(), mods: map[string]*module{}, st: st, include: []string{lib}}
	_, err := l.exec("t.star", `
load("systems/make.star", "OPTIONS", "setup", "configure", "build", "test", "install")
write("configure", "#!/bin/sh\necho \"$MAKEFLAGS $1\" > conf\n")
write("Makefile", "all:\n\techo $(V) > prog.exe\ncheck:\n\tgrep -q hi prog.exe\ninstall:\n\tmkdir -p $(PREFIX)/bin\n\tcp prog $(PREFIX)/bin/\n")
out = $(pwd).text() + "/out"
o = {k: v["default"] for k, v in OPTIONS.items()} | dict(flags = ["V=hi there"], programs = ["prog"])
c = struct(out = out, njobs = 2, test_jobs = 1, platform = struct(exe = ".exe", cross = False), options = struct(make = struct(**o)))
setup(c)
[f(c) for f in [configure, build, test, install]]
if read("conf") != "-j2 --prefix=%s\n" % out: fail(read("conf"))
if glob("out/**/*") != ["out/bin/prog.exe"]: fail(glob("out/**/*"))
if read("out/bin/prog.exe") != "hi there\n": fail("content")
`)
	if err != nil {
		t.Fatal(err)
	}
}
