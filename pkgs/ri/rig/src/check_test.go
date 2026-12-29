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
		"lib/core.star": "load('./deep.star', 'deep')\ndef note(c): deep\ndef _own(): pass\nX, (Y, Z) = 1, (2, 3)\n",
		"lib/deep.star": "deep = 1\n",
		"lib/make.star": "def _b(c): pass\nmake = struct(build = _b, OPTIONS = {})\n",
		"lib/open.star": "x = {}\nopen = struct(**x)\n",
		"zig.star":      "def re_store(): pass\n",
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
		{"sh('''a\n  b $x\n''', y = 1)", "a.star:2: nobody sets $x"},
		{"sh('a\\nb $x')", "a.star:1:1: nobody sets $x"},
		{"sh('a $x $y $out $HOME', x = 1, **{'y': 2})", ""},
		{"sh('a $x', **dict(x = 1))", ""},
		{"sh('x=1; export y=2; for z in a; do b $x$y$z; done; echo \"$(c=1; d $c)${q:-1}\"')", ""},
		{"sh('x=1 a; b $x')", "nobody sets $x"},
		{"sh('export x; b \"$(c ${x#y})\"')", "nobody sets $x"},
		{"sh('a' + ' $x')", "nobody sets $x"},
		{"sh('while a; do b; done')", "a.star:1: "},
		{"load('core.star', 'note')\nsh('core.note; a.f; x.y; command core.no')\ndef f(): pass", ""},
		{"load('core.star', 'note')\nsh('a \"$(core.no)\"')", "a.star:2: the module core has no no"},
		{"load('core.star', 'note')\nsh('core._own')", "only for its own file"},
		{"load('make.star', 'make')\nsh('if make.build; then make.OPTIONS; fi; make._b')", "only for its own file"},
		{"sh('a.f-g')", "write a.f_g"},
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
		{`{"name": "p", "run": "a\nb $njob"}`, "phase p, line 2: b $njob: nobody sets $njob"},
		{`{"name": "p", "run": "x=1"}, {"name": "q", "run": "a $x"}`, "phase q, line 1: a $x: nobody sets $x"},
		{`{"name": "p", "run": "\nzig.none"}`, "phase p, line 2: zig.none: the module zig has no none"},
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
