package main

import (
	"fmt"
	"os"
	"path/filepath"
	"strings"
	"testing"
)

func TestCheck(t *testing.T) {
	dir := files(t, map[string]string{
		"lib/core.star":    "load('./deep.star', 'deep')\ndef note(c): deep\ndef _own(): pass\nX, (Y, Z) = 1, (2, 3)\n",
		"lib/deep.star":    "deep = 1\n",
		"lib/make.star":    "def _b(c): pass\nmake = struct(build = _b, OPTIONS = {})\n",
		"lib/open.star":    "x = {}\nopen = struct(**x)\n",
		"lib/dyn-drv.star": "dyn_drv = struct(add = 1)\n",
		"zig.star":         "def re_store(): pass\n",
	})
	write := func(name, s string) {
		if err := os.WriteFile(dir+"/"+name, []byte(s), 0o644); err != nil {
			t.Fatal(err)
		}
	}
	for _, c := range []struct{ src, want string }{
		{"def f(x):\n  return f(sh_out('a'))\n", ""},
		{"\ny = z\n", "a.star:2:5: undefined: z"},
		{"def f(x):\n  while x: x -= 1\n", "a.star:2:3: "},
		{"load('core.star', 'note', 'X', 'Z')\nload('./lib/make.star', m = 'make')\nm.build(note)", ""},
		{"load('core.star', 'nota')", "core.star has no nota"},
		{"load('core.star', 'deep')", "has no deep"},
		{"load('./core.star', 'note')", "no such file"},
		{"load('make.star', 'make')\nmake.biuld()", "a.star:2:6: make has no biuld"},
		{"load('make.star', m = 'make')\ndef f(make, m): return make.x, m.x", ""},
		{"load('make.star', 'make')\ndef f(c): make.biuld(c)", "a.star:2:16: make has no biuld"},
		{"load('make.star', m = 'make')\ndef f(c): return lambda: m.biuld", "m has no biuld"},
		{"load('open.star', 'open')\nopen.x()", ""},
		{"def f(c): return c.optons", "a.star:1:20: the build c has no optons"},
		{"def f(c):\n  g = lambda: c.outs\n", "the build c has no outs"},
		{"def f(c): return [c.x for c in []], c.spec", ""},
		// shell text
		{"sh('''\n  b $x\n''')", "a.star:2: nobody sets $x\n    b $x\n      ^^"},
		{"sh('\\nb $x')", "a.star:1:1: nobody sets $x"},
		{"x = 1\ndef f(y):\n  return lambda z: [sh('a $x $y $z $w') for w in y]", ""},
		{"def f(y): return y\nsh('a $y')", "a.star:2: nobody sets $y"},
		{"def f(y): return sh('a $y', y = y)", "a.star:1:29: y = y says nothing"},
		{"def f(cwd): return sh('a $cwd')", "cwd = … is the directory of the command"},
		{"def f(d): return sh('a', cwd = d)", ""},
		{"def f(cwd): return sh('a', cwd = cwd)", ""},
		{"def f(x): return cp('-r', x, x), rm(x)", ""},
		{"def f(x): return cp('-r' if x else '-f', x, x), rm(['-f'] + x), attempt(rm, '-r', x)", ""},
		{"def f(sh): return sh('a; b')", ""},
		{"sh('X=\"\" a')", ""},
		{"sh('a $PWD', PWD = 'x')", "PWD cannot be set"},
		{"[HOME for HOME in sh_out('a $HOME').split()]", ""},
		{"sh('a', y = 1)", "a.star:1:9: the text has no $y"},
		{"def f(base): return 1\nsh('a $base')", "nobody sets $base"},
		{"sh('a; b')", "a.star:1: a second command"},
		{"sh('a \"$HOME\" \"b\"')", "needless quotes: write $HOME\n    a \"$HOME\" \"b\"\n      ^^^^^^^\n"},
		{"sh('a $HOME \"b\"')", "needless quotes: write b"},
		{"sh('a $x $y $out $HOME', x = 1, **{'y': 2})", ""},
		{"sh('a $x', **dict(x = 1))", ""},
		{"sh('a' + ' $x')", "nobody sets $x"},
		{"sh('while a; do b; done')", "a.star:1: "},
		// a command name is a name of Starlark too
		{"load('core.star', 'note')\nsh('note | f | _g | x.y | core.no | command core.note')\ndef f(): pass\ndef _g(): pass", ""},
		{"load('core.star', 'note')\nsh('a | core.note')", "a.star:2: only a phase writes core.note: here it is note"},
		{"load('core.star', say = 'note')\nsh('core.note')", "here it is say (a program with this name: `command core.note`)"},
		{"def f(): sh('a.f')", "only a phase writes a.f: here it is f"},
		{"load('make.star', m = 'make')\nsh('make.build')", "only a phase writes make.build: here it is m.build"},
		{"load('make.star', 'make')\ndef f(make): return sh('make.build')", "make has another value here"},
		{"def _f(): pass\na = struct(f = _f)\nsh('a.f')", "a is made in this file: write the name of the function"},
		{"load('dyn-drv.star', 'dyn_drv')\nsh('dyn-drv.add')", "write dyn_drv.add"},
		{"def ext4(): pass\nsh('command a.ext4')", ""},
		{"load('make.star', 'make')\nsh('make.build | make.OPTIONS | make._b')", "only for its own file"},
		{"load('make.star', m = 'make')\nsh('a | m.no')", "a.star:2: the module m has no no"},
		{"load('make.star', 'make')\ndef f(make): return sh('make.none')", ""},
		{"load('make.star', 'make')\nsh('make.f-g')", "write make.f_g"},
	} {
		write("a.star", c.src)
		bad := strings.Join(checkAll([]string{dir + "/lib"}, []string{dir + "/a.star"}), "\n")
		if c.want == "" && bad != "" || !strings.Contains(bad, c.want) {
			t.Errorf("%s\n got %q\nwant %q", c.src, bad, c.want)
		}
	}
	for _, c := range []struct{ phases, want string }{
		{`"make.build", "zig.re-store", {"name": "p", "run": "a $src $njobs $given; zig.re_store; export later=1"}, {"name": "q", "run": "b $later"}`, ""},
		{`"make.biuld"`, "jq (x86): phase make.biuld: the module make has no biuld"},
		{`"zig.restroe"`, "the module zig has no restroe"},
		{`"cmake.build"`, "no build system in uses and no module has the name cmake"},
		{`{"name": "p", "run": "a\nb $njob"}`, "phase p, line 2: nobody sets $njob\n    b $njob\n      ^^^^^"},
		{`{"name": "p", "run": "x=1"}, {"name": "q", "run": "a $x"}`, "phase q, line 1: nobody sets $x"},
		{`{"name": "p", "run": "x=1; export y=2; for z in a b; do b $x$y$z; done; echo $(c=1; d $c)"}`, ""},
		{`{"name": "p", "run": "x=1 a; b $x"}`, "nobody sets $x"},
		{`{"name": "p", "run": "export x; b $(c $x)"}`, "nobody sets $x"},
		{`{"name": "p", "vars": {"l": ["a"], "w": "b"}, "run": "for f in $l $w; do a $l -$w $f; done; m=($l); for f in $m; do b $f; done"}`, ""},
		{`{"name": "p", "vars": {"l": ["a"]}, "run": "a x$l"}`, "l is a list, so it stands alone"},
		{`{"name": "p", "vars": {"l": ["a"]}, "run": "x=$l"}`, "l is a list, and x=word is one word: write x=($l)"},
		{`{"name": "p", "vars": {"l": ["a"]}, "run": "a >$l"}`, "l is a list, and here stands one word"},
		{`{"name": "p", "vars": {"l": ["a"]}, "run": "case $l in a) b ;; esac"}`, "l is a list, and here stands one word"},
		{`{"name": "p", "vars": {"l": ["a"]}, "run": "export l"}`, "export: l is a list"},
		{`{"name": "p", "vars": {"l": ["a"]}, "run": "export X=$l"}`, "write X=$(echo $l)"},
		{`{"name": "p", "vars": {"l": ["a"]}, "run": "X=$l a"}`, "write X=$(echo $l)"},
		{`{"name": "p", "vars": {"l": ["a"]}, "run": "given=($l)"}`, "the environment has given"},
		{`{"name": "p", "vars": {"l": ["a", null]}, "run": "a"}`, "vars.l is no string, int, bool"},
		{`{"name": "p", "vars": {"l": 1.5}, "run": "a"}`, "vars.l is no string, int, bool"},
		{`{"name": "p", "vars": {"l": [1, true, "a"]}, "run": "a $l"}`, ""},
		{`{"name": "p", "vars": {"a-b": "a"}, "run": "a"}`, "\"a-b\", which is no name"},
		{`{"name": "p", "vars": {"w": "a"}, "run": "for f in $w; do b; done"}`, "$w is one word, so this"},
		{`{"name": "p", "vars": {"src": "a"}, "run": "a"}`, "vars has src, and the phase has it already"},
		{`{"name": "p", "vars": {"w": "a"}, "run": "a"}, {"name": "q", "run": "b $w"}`, "phase q, line 1: nobody sets $w"},
		{`{"name": "p", "run": "a \"$out\"/b"}`, "needless quotes: write $out"},
		{`{"name": "p", "run": "\nzig.none"}`, "phase p, line 2: the module zig has no none"},
		{`{"name": "p", "run": "a $(("}`, "phase p, line 1"},
		{`1`, "a phase is a name"},
	} {
		write("p.json", fmt.Sprintf(`[{"package": "jq", "platform": "x86", "env": ["given"], "modules": {"make": "%s/lib/make.star", "zig": "%[1]s/zig.star"}, "phases": [%s]}]`, filepath.ToSlash(dir), c.phases))
		bad := strings.Join(checkAll(nil, []string{"--phases", dir + "/p.json"}), "\n")
		if c.want == "" && bad != "" || !strings.Contains(bad, c.want) {
			t.Errorf("%s\n got %q\nwant %q", c.phases, bad, c.want)
		}
	}
}
