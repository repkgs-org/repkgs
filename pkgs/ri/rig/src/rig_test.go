package main

import (
	stdctx "context"
	"net"
	"net/http"
	"net/http/httptest"
	"os"
	"path/filepath"
	"runtime"
	"strings"
	"testing"
)

// files writes a small tree and gives its root
func files(t *testing.T, content map[string]string) string {
	t.Helper()
	dir := t.TempDir()
	for name, text := range content {
		p := filepath.Join(dir, name)
		if err := os.MkdirAll(filepath.Dir(p), 0o755); err != nil {
			t.Fatal(err)
		}
		if err := os.WriteFile(p, []byte(text), 0o644); err != nil {
			t.Fatal(err)
		}
	}
	return dir
}

// result executes a script in a fresh directory and gives its global `r` and the error text
func result(t *testing.T, src string) (string, string) {
	t.Helper()
	dir := files(t, map[string]string{"core.star": coreStar, "t.star": src})
	if err := os.Mkdir(dir+"/work", 0o755); err != nil {
		t.Fatal(err)
	}
	st := testState(dir + "/work")
	l := newLoader(st, dir)
	l.start = filepath.Join(dir, "t.star")
	vals, err := l.file(l.start, false)
	if err != nil {
		return "", err.Error()
	}
	if vals["r"] == nil {
		return "", ""
	}
	return vals["r"].String(), ""
}

type cases []struct{ src, want string }

func (cs cases) values(t *testing.T) {
	t.Helper()
	for _, c := range cs {
		if got, err := result(t, c.src); err != "" || got != c.want {
			t.Errorf("%s\n got %s %s\nwant %s", c.src, got, err, c.want)
		}
	}
}

func (cs cases) errors(t *testing.T) {
	t.Helper()
	for _, c := range cs {
		if got, err := result(t, c.src); err == "" || !strings.Contains(err, c.want) {
			t.Errorf("%s\n got %s %q\nwant %q", c.src, got, err, c.want)
		}
	}
}

func TestSh(t *testing.T) {
	cases{
		{`r = sh_out("show $l $x -j$n $none end", l = ["a  b", "*", 3, True], x = "$y '", n = 4, none = [])`, `"[a  b][*][3][true][$y '][-j4][end]"`},
		{`r = sh_out("printf 'a\\n\\nb\\n\\n'")`, `"a\n\nb"`},
		{`r = [sh_ok("true"), sh_ok("false"), sh_ok("none-such"), sh_ok("false | cat")]`, `[True, False, False, False]`},
		{`x = sh_result("sh -c 'echo a; echo b >&2; exit 3'")` + "\nr = [x.code, x.out, x.err]", `[3, "a\n", "b\n"]`},
		{`r = sh_result("none-such").code`, `127`},
		{"def f(): sh('yes')\nr = [sh_ok('f | head -n 1'), sh_out('f | cat | head -n 1')]", `[True, "y"]`},
		{`r = [sh_result("true").code, sh_result("sh -c 'kill -9 $$'").code]`, `[0, 137]`},
		// a script works on a copy of the state
		{"def f():\n  cd('d')\n  setenv(A = 1)\n  sh('touch f')\nmkdir('d')\nsh('f')\nr = [getenv('A', None), glob('**/*')]", `[None, ["d/f"]]`},
		{"mkdir('d')\nsetenv(A = 'x')\ncd('d')\nsh('touch f$A')\nr = glob('*')", `["fx"]`},
		{"setenv(A = 'x')\nunsetenv('A')\nr = sh_out(\"sh -c 'echo ${A-unset}'\")", `"unset"`},
		// programs do not get named arguments, also when the environment has this name
		{"setenv(CC = 'old')\nr = sh_out(\"sh -c 'echo $CC ${x-unset} $0' $CC$x\", CC = 'new', x = 1)", `"old unset new1"`},
		// $x is the name x of Starlark: in a function, in one inside of it, in a comprehension and at the top. An
		// argument comes first, then the environment
		{"def f(x):\n  y = ['a', 'b']\n  g = lambda z: sh_out('show $x $y $z $w')\n  return g(3)\nw = 4\nr = f(1)", `"[1][a][b][3][4]"`},
		{"x = 1\nr = [sh_out('echo $x', x = 2), [sh_out('echo $x') for x in [3]], sh_out('echo $x')]", `["2", ["3"], "1"]`},
		{"setenv(x = 'env')\ndef f(): return sh_out('echo $x')\ndef g(x): return sh_out('echo $x')\nr = [f(), g('arg')]", `["env", "arg"]`},
		{"def f():\n  r = sh_out('echo $x', **{'x': 1})\n  return r\nr = f()", `"1"`},
		{"def sh_out(a): return a\nr = sh_out('$x')", `"$x"`},
		{"c = 1\ndef f(a, b = sh_out('echo $c'), *d, **e): return sh_out('echo $a $b $d') + e['k']\nr = f(0, 5, 2, 3, k = 'k') + f(0, k = '')", `"0 5 2 3k0 1"`},
		// more than a pipe holds
		{"r = len(sh_out('printf %s $x | cat | cat', x = 'ab' * 200000))", `400000`},
		{"def f():\n  sh('printf %s $x')\n  sh('printf %s $x >&2')\nx = 'ab' * 200000\ny = sh_result('f')\nr = [len(y.out), len(y.err)]", `[400000, 400000]`},
		// a command inside of rig, or the program
		{"sh('mkdir a')\nsh('command mkdir -p -m 755 a/b')\nsh('command echo x > a/c')\nr = [glob('**', dirs = True), read('a/c')]", `[["a", "a/b"], "x\n"]`},
	}.values(t)
	cases{
		{"\n\nsh('false')", "sh:1: false: exit code 1"},
		{"sh('\\nfalse')", "sh:2: false: exit code 1"},
		{"sh('a; b')", "sh:1: a second command: write a second sh()"},
		{"sh('a\\nb')", "sh:2: a second command"},
		{"sh_ok('a || b')", "after || stands a second command"},
		{"sh('! a')", "write `not sh_ok()`"},
		{"sh('if a; then b; fi')", "stand in Starlark"},
		{"sh('a | for x in a b; do c; done')", "stand in Starlark"},
		{"sh('cd /')", "write cd()"},
		{"sh('export A=1')", "write setenv()"},
		{"sh('A=1')", "Starlark has the variables"},
		{"sh('')", "no command"},
		{"sh('a $(b)')", "write x = sh_out() before it"},
		{"sh('a > $(b)')", "write x = sh_out() before it"},
		{"sh_out('false | cat')", "sh_out:1: false: exit code 1"},
		{"sh_ok('echo $x')", "x is not set"},
		{"sh_result('if')", "sh_result:1:"},
		{"sh_ok('cp -s a b')", "-s wants an absolute path"},
		{"sh_ok('cp -r /dev/null b')", "no plain file"},
		{"def f(): sh(\"sh -c 'kill -PIPE $$'\")\nsh_ok('f')", "exit code 141"},
		{"def f(): sh(\"sh -c 'kill -PIPE $$'\")\nsh_ok('f | cat')", "exit code 141"},
		{"sh('true', PPID = 1)", "PPID cannot be set"},
		{"sh('none-such')", "none-such: exit code 127"},
		{"sh('echo -$x', x = [1])", "x is a list, so it stands alone"},
		{"sh('echo $x', x = None)", "$x is a NoneType, want string"},
		{"sh('echo $x', x = [1, []])", "$x, item 1, is a list, want string"},
		{"sh('echo', ['a'])", "only the text has no name"},
		{"sh('$x', x = [])", "the list is empty: no command"},
		{"def f():\n  sh('echo $x')\n  x = 1\nf()", "local variable x referenced before assignment"},
		{"sh('$x /', x = 'cd')", "must stand in the text"},
		{"sh('$x 1', x = 'exit')", "not in the shell"},
		{"write('s.x', 'true')\nsh('chmod +x s.x')\nsh_ok('./s.x')", "a script without #!"},
		{"cd('')", "empty"},
		{"stdin()", "stdin() without a pipe"},
	}.errors(t)
}

func TestStarlark(t *testing.T) {
	cases{
		// each item has its own directory and environment, results keep their order
		{"def f(x):\n  mkdir(x)\n  cd(x)\n  setenv(A = x)\n  sh('touch $A')\n  return glob('*')[0]\nr = [par(f, ['b', 'a', 'c']), glob('**/*'), getenv('A', None)]", `[["b", "a", "c"], ["a/a", "b/b", "c/c"], None]`},
		{"def f(x, y):\n  setenv(A = x)\n  cd('/')\n  return getenv('A') + y\nr = [scoped(f, 'a', y = 'b'), getenv('A', None), getenv('PWD') != '/']", `["ab", None, True]`},
		{"def f():\n  setenv(A = 'x')\n  fail()\nattempt(lambda: scoped(f))\nr = getenv('A', None)", `None`},
		{`r = attempt(lambda: read("none")).ok`, `False`},
		{`r = to_json({"b": 1, "a": ["<", None, True]})`, `"{\"b\":1,\"a\":[\"<\",null,true]}"`},
	}.values(t)
	cases{
		{"l = []\npar(lambda x: l.append(x), [1])", "frozen"},
		{"setenv(PWD = '/')", "cannot be set"},
	}.errors(t)
}

const coreStar = `
def linklib(name): return "lib" + name + ".so"
def names(*args): return ["n " + a for a in args]
def show(*args, **kwargs): return repr(args) + repr(kwargs)
def yes(): return True
def no(): return False
def nothing(): return None
def number(): return 1
def boom(): fail("boom")
def broken(): sh("false")
def upper(): return stdin().upper()
def upper_sh(): sh("tr a-z A-Z")
def ignore(): return "ignored"
def configure(c, *args): return c.out + repr(args)
def enter(dir):
    cd(dir)
    setenv(WHERE = dir)
def says(): return ["said", "more"]
def many(): sh("seq 1 100000")
def _private(): return "x"
constant = 1
tools = struct(up = upper)
`

const loadCore = "core = load_module(getenv('PWD') + '/../core.star')\n"

// inPhase runs a text with the module core as a phase: sh takes only one pipe
func inPhase(text string) string {
	return loadCore + "def run(): sh_phase('p', '''" + text + "''', modules = dict(core = core))\n"
}

func TestCalls(t *testing.T) {
	v := func(text, want string) struct{ src, want string } {
		return struct{ src, want string }{inPhase(text) + "r = sh_out('run')", want}
	}
	cases{
		v(`echo "$(core.linklib ncurses)"; core.linklib a`, `"libncurses.so\nliba.so"`),
		v(`core.names 'a b' "" c`, `"n a b\nn \nn c"`),
		v(`core.show a --undo --jobs=4 --no-strip -x -- --raw`, `"(\"a\", \"-x\", \"--raw\"){\"undo\": True, \"jobs\": \"4\", \"no_strip\": True}"`),
		v(`x=--undo; core.show $x --k=$x`, `"(\"--undo\",){\"k\": \"--undo\"}"`),
		v(`l=(--undo "a b"); core.show $l`, `"(\"a b\",){\"undo\": True}"`),
		v(`if core.yes; then echo y; fi; if core.no; then echo n; else echo e; fi; core.no || echo o; core.nothing`, `"y\ne\no"`),
		// a pipe and $( )
		v(`printf abc | core.upper | cat`, `"ABC"`),
		v(`printf abc | core.upper_sh`, `"ABC"`),
		v("echo here > f; core.upper < f", `"HERE"`),
		v(`seq 1 100000 | core.ignore`, `"ignored"`),
		v(`core.many | head -n 1`, `"1"`),
		v(`x="$(core.says)"; echo "<$x>"`, `"<said\nmore>"`),
		v(`core.says > f; cat f`, `"said\nmore"`),
		v(`WHERE=0; mkdir d; core.enter d; echo "$WHERE"; [ -d d ] && echo same`, `"d\nsame"`),
		v(`export WHERE=0; mkdir d; core.enter d | cat; echo "$WHERE"; x="$(core.enter d)"; echo "$WHERE"; WHERE=1 core.enter d; echo "$WHERE"`, `"0\n0\n0"`),
		// sh() has the functions of the file with their plain names, also before the file is complete
		{"def me(): return 'mine'\nr = sh_out('me')", `"mine"`},
		{"def me(): return 'mine'\nr = par(lambda x: sh_out('me | cat') + str(x), [1, 2])", `["mine1", "mine2"]`},
		{"load('core.star', 'configure')\nset_build(struct(out = '/out'))\nr = sh_out('configure a')", `"/out(\"a\",)"`},
		{"load('core.star', up = 'upper')\ndef _twice(x): return x + x\nr = sh_out('_twice a | up')", `"AA"`},
		{"load('core.star', 'tools')\nr = sh_out('echo a | tools.up')", `"A"`},
		{"def f(x):\n  def g(y): return x + y\n  return sh_out('g 2')\nr = f('1')", `"12"`},
		// before a command of rig, but not before `command`. A variable is no function
		{"def basename(x): return 'mine'\nr = [sh_out('basename a/b'), sh_out('command basename a/b')]", `["mine", "b"]`},
		{"def f():\n  basename = sh_out('basename a/b')\n  return basename\nr = f()", `"b"`},
		{"def basename(): return 'mine'\ndef f(basename): return sh_out('basename a/b')\nr = f(basename)", `"b"`},
		{"def gen(): return 1\nm = 'x'\nr = [sh_ok('gen.sh'), sh_ok('m.basename')]", `[False, False]`},
	}.values(t)
	// all else is a program. A script with #! is none on Windows
	if runtime.GOOS != "windows" {
		cases{v(`mkdir b; printf '#!/bin/sh\necho prog' > b/core.linklib; chmod +x b/core.linklib; cp b/core.linklib b/ld.lld; PATH="$PWD/b:$PATH"; ld.lld; command core.linklib; ./b/core.linklib; x=core.linklib; $x; core.linklib a`, `"prog\nprog\nprog\nprog\nliba.so"`)}.values(t)
	}
	// a path of Windows, such as one from getenv, has \
	if runtime.GOOS == "windows" {
		cases{{"mkdir('d')\nwrite('d/f', '')\nr = [glob('d\\\\*'), len(glob(getenv('PWD').replace('/', '\\\\') + '\\\\d\\\\*'))]", `[["d/f"], 1]`}}.values(t)
	}
	e := func(text, want string) struct{ src, want string } {
		return struct{ src, want string }{inPhase(text) + "run()", want}
	}
	cases{
		e("true\ncore.none", "p:2: core.none: the module core has no none"),
		e("core.none || true", "the module core has no none"),
		e("core._private", "only for its own file"),
		e("core.constant", "not a function"),
		e("core.number", "it gave a int"),
		e("core.no", "core.no: exit code 1"),
		e("if core.boom; then :; fi", "boom"),
		e("core.boom || true", "boom"),
		e("if core.broken; then :; fi", "false: exit code 1"),
		e("echo a | core.boom | cat", "boom"),
		e("core.upper", "stdin() without a pipe"),
		e("core.linklib", "missing"),
		e("core.linklib a --what", "unexpected keyword"),
		e("core.configure", "no build"),
		e("other.linklib a", "other.linklib a: exit code 127"),
	}.errors(t)
	// sh_ok does not hide a wrong name
	const reach = "it must stand in the call"
	cases{
		{"def names(*a): pass\nt = 'names a'\nsh_ok(t)", reach},
		{"load('core.star', 'says')\nscoped(sh_ok, 'says')", reach},
		{"def names(): pass\ndef f(names): return sh_ok('names')\nf(1)", "no parameter can have the name"},
		{"def _build(): pass\nm = struct(build = _build)\nsh_ok('m.build')", "m is made in this file: write the name of the function"},
		{"load('core.star', kit_1 = 'tools')\nsh_ok('kit-1.up')", "the function is kit_1.up"},
		{"def go_on(): pass\nsh_ok('go-on')", "the file has go_on"},
		{"log = []\ndef show(): return log\nsh('show | cat')\nlog.append('x')", "frozen"},
		{"def basename(p): return sh_out('basename $p')\nbasename('a/b')", "called recursively (a program with this name: `command basename`)"},
		{loadCore + "def f(): sh_phase('p', 'm.go', modules = dict(m = struct(go = f)))\nf()", "`command m.go`"},
	}.errors(t)
	cases{{"load('core.star', 'tools')\nsh_ok('tools.none')", "has no none"}, {"load('core.star', 'boom')\nsh_ok('boom')", "boom"}}.errors(t)
}

// an inline phase: what stays, what ends with it, and what programs get
func TestPhase(t *testing.T) {
	const head = `
load("core.star", core_linklib = "linklib", core_configure = "configure", core_enter = "enter")
core = struct(linklib = core_linklib, configure = core_configure, enter = core_enter)
make = struct(make = struct(build = lambda c: c.out))
c = struct(out = "/out")
set_build(c)
setenv(out = "/out", OLD = "1")
def phase(text): sh_phase("p", text, modules = dict(core = core, make = make), vars = dict(src = "/src", njobs = 4, testsRun = True, flags = ["-a b", "--undo"]))
`
	cases{
		{head + "phase('echo $out $src $njobs > f; if $testsRun; then echo t >> f; fi; core.configure >> f; make.build >> f')\nr = read('f')", `"/out /src 4\nt\n/out()\n/out\n"`},
		{head + "phase('''sh -c 'echo $out ${src-no} ${njobs-no} ${testsRun-no}' > f''')\nr = read('f')", `"/out no no no\n"`},
		{head + "phase('for f in $flags; do echo $f; done > f; core.configure $src >> f; g=($flags $src); echo $g >> f')\nr = read('f')", `"-a b\n--undo\n/out(\"/src\",)\n-a b --undo /src\n"`},
		{head + "mkdir('d')\nphase('cd d; export A=1; B=2; OLD=3; core.enter .; L=(x)')\na = [glob('*', dirs = True), getenv('A'), getenv('B', None), getenv('OLD'), getenv('WHERE'), getenv('src', None)]\nr = a + [attempt(phase, 'echo $' + n).ok for n in ['A', 'B', 'L', 'OLD']]", `[["d"], "1", None, "3", ".", None, True, False, False, True]`},
	}.values(t)
	cases{
		{head + "phase('echo x$flags')", "p:1: flags is a list"},
		{head + "phase('true\\n\\nmake.biuld')", "p:3: make.biuld: the module make has no biuld"},
		{head + "phase('echo $testRun')", "p:1: testRun is not set"},
		{head + "setenv(src = 'x')\nphase('true')", "unsetenv it first"},
	}.errors(t)
}

func TestLoad(t *testing.T) {
	dir := files(t, map[string]string{
		"lib/core.star":  "def f(): return 'lib'\n",
		"lib2/core.star": "def f(): return 'lib2'\n", "lib2/x/two.star": "load('../core.star', 'f')\ndef g(): return f()\n",
		"pkg/beside.star": "def b(): return 'beside'\n",
		"pkg/main.star":   "load('core.star', 'f')\nload('x/two.star', 'g')\nload('./beside.star', 'b')\ndef main(): write('out', read('out') + ' '.join([f(), g(), b()]) + '\\n')\nwrite('out', 'top\\n')\n",
		"pkg/wrong.star":  "load('beside.star', 'b')\n", "pkg/up.star": "load('a/../../beside.star', 'b')\n",
		"pkg/self.star": "load('./other.star', 'x')\ny = 1\n", "pkg/other.star": "load('./self.star', 'y')\nx = 1\n",
		"pkg/sets.star": "def f(): setenv(X = 1)\nsetenv(X = 1)\n", "pkg/byload.star": "load('./sets.star', 'f')\n",
		"pkg/phase.star": "def g(): pass\nsh_phase('p', 'export X=1')\n", "pkg/byphase.star": "load('./phase.star', 'g')\n",
		"pkg/uses.star":    "load('./main.star', 'main')\n",
		"pkg/dyn-drv.star": "def add(): return 'added'\n", "pkg/dash.star": "load('./dyn-drv.star', 'add')\ndef main(): sh('add > out')\n",
	})
	run := func(file string) (string, error) {
		os.Remove(dir + "/out")
		err := newLoader(testState(dir), dir+"/lib", dir+"/lib2").script(dir+"/pkg/"+file, nil)
		b, _ := os.ReadFile(dir + "/out")
		return string(b), err
	}
	for file, want := range map[string]string{"main.star": "top\nlib lib2 beside\n", "uses.star": "top\n", "dash.star": "added\n"} {
		if got, err := run(file); err != nil || got != want {
			t.Errorf("%s: got %q %v, want %q", file, got, err, want)
		}
	}
	for file, want := range map[string]string{"byload.star": "setenv: not at the top level", "byphase.star": "sh_phase: not at the top level", "wrong.star": "is ./beside.star", "up.star": "no name below", "self.star": "load each other"} {
		if _, err := run(file); err == nil || !strings.Contains(err.Error(), want) {
			t.Errorf("%s: got %v, want %q", file, err, want)
		}
	}
}

func TestClosure(t *testing.T) {
	const graph = "g = dict(a = ['c', 'b'], b = ['d', 'a'], c = ['d', 'e'], d = ['b'], e = [])\ncalls = []\ndef next(x):\n  calls.append(x)\n  return g[x]\n"
	const versions = "def next(x): return [dict(n = 'b', v = 3), dict(n = 'c', v = 4)] if x['n'] == 'a' else []\nl = closure([dict(n = 'a', v = 1), dict(n = 'b', v = 2)], next"
	cases{
		// breadth first, each item once, also in a circle and twice in the roots
		{graph + "r = [closure(['a'], next), calls]", `[["a", "c", "b", "d", "e"], ["a", "c", "b", "d", "e"]]`},
		{graph + "r = [closure(['e', 'b', 'e'], next), calls]", `[["e", "b", "d", "a", "c"], ["e", "b", "d", "a", "c"]]`},
		{graph + "r = closure([], next)", `[]`},
		// the first item with a key stays
		{versions + ", key = lambda x: x['n'])\nr = [(x['n'], x['v']) for x in l]", `[("a", 1), ("b", 2), ("c", 4)]`},
		{versions + ", lambda x: (x['n'], x['v']))\nr = [(x['n'], x['v']) for x in l]", `[("a", 1), ("b", 2), ("b", 3), ("c", 4)]`},
		// the parents of a folder, and lists that change
		{"up = dict(c = 'b', b = 'a')\nr = closure(('c',), lambda x: [up[x]] if x in up else [])", `["c", "b", "a"]`},
		{"l = [1]\ndef next(x):\n  if x < 3: l.append(x + 1)\n  return l\nr = closure(l, next)", `[1, 2, 3]`},
		// next has the state of its caller, and one closure can be in another
		{"def next(x):\n  mkdir(x)\n  cd(x)\n  return closure(['p'], lambda y: []) if x == 'a' else []\nr = [closure(['a'], next), glob('/none'), getenv('PWD').endswith('/a/p')]", `[["a", "p"], [], True]`},
	}.values(t)
	cases{
		{"closure(['a'], lambda x: None)", `next gave a NoneType for "a", want a list`},
		{"closure(['a'], lambda x: 'bc')", "next gave a string"},
		{"closure([{}], lambda x: [])", "unhashable type: dict: key(item)"},
		{"closure([1], lambda x: [], key = 'n')", "key is a string"},
		{"closure('ab', lambda x: [])", "roots"},
		{"closure([1], lambda x: fail('boom'))", "boom"},
		{"closure([1], lambda x: [], key = lambda x: fail('boom'))", "boom"},
	}.errors(t)
}

// Starlark sees a recursion in one thread. par and a pipe start others
func TestRecursion(t *testing.T) {
	const want = "function f called recursively"
	cases{
		{"def f(n): return 1 if n < 2 else n * f(n - 1)\nf(5)", want},
		{"def f(n): return g(n)\ndef g(n): return f(n - 1) if n else 0\nf(1)", want},
		{"def f(x): return closure([x], f)\nf(1)", want},
		{"def f(x): return scoped(f, x)\nf(1)", want},
		{"def f(x): return par(f, [x])\nf(1)", want},
		{"def f(x): return par(g, [x])\ndef g(x): return par(f, [x])\nf(1)", want},
		{"def f(x): return par(lambda y: g(y), [x])\ndef g(x): return f(x)\nf(1)", "called recursively"},
		{"def f(): sh('f')\nf()", want},
		{"def f(): sh('f | cat')\nf()", want},
		{"def f(): sh('g | cat')\ndef g(): sh('echo a | f')\nf()", want},
		{"def f(): sh_ok('f | cat')\nf()", want},
	}.errors(t)
	cases{
		// the top of the file and a def in its first line are two functions
		{"def f(x): return x\nr = par(f, [1, 2])", `[1, 2]`},
		{"def f(x): return x\ndef g(x): return par(f, [x])\nr = [par(g, [1, 2]), par(f, [3]), sh_out('f a | cat')]", `[[[1], [2]], [3], "a"]`},
	}.values(t)
}

// make.star builds, tests and installs a project
func TestMake(t *testing.T) {
	if _, err := testState("/").look("make"); err != nil {
		if os.Getenv("RIG_NO_MAKE") == "" && runtime.GOOS == "linux" {
			t.Fatal("no make on PATH (RIG_NO_MAKE=1 skips this test)")
		}
		t.Skip("no make")
	}
	dir := files(t, map[string]string{"t.star": `
load("systems/make.star", "OPTIONS", "setup", "configure", "build", "test", "install")
write("configure", "#!/bin/sh\necho \"$MAKEFLAGS $1\" > conf\n")
write("Makefile", "all:\n\techo $(V) > prog.exe\ncheck:\n\tgrep -q hi prog.exe\ninstall:\n\tmkdir -p $(PREFIX)/bin\n\tcp prog $(PREFIX)/bin/\n")
out = getenv("PWD") + "/out"
o = {k: v["default"] for k, v in OPTIONS.items()} | dict(flags = ["V=hi there"], programs = ["prog"])
c = struct(out = out, njobs = 2, platform = struct(exe = ".exe", cross = False), options = struct(make = struct(**o)))
setup(c)
[f(c) for f in [configure, build, test, install]]
if read("conf") != "-j2 --prefix=%s\n" % out: fail(read("conf"))
if glob("out/**/*") != ["out/bin/prog.exe"]: fail(glob("out/**/*"))
if read("out/bin/prog.exe") != "hi there\n": fail("content")
`})
	lib, _ := filepath.Abs("lib")
	if _, err := newLoader(testState(dir), lib).file(filepath.Join(dir, "t.star"), false); err != nil {
		t.Fatal(err)
	}
}

// download follows redirects, keeps a compressed answer as it is, and leaves no file after an error
func TestDownload(t *testing.T) {
	mux := http.NewServeMux()
	mux.HandleFunc("/file", func(w http.ResponseWriter, r *http.Request) {
		w.Header().Set("Content-Encoding", "gzip")
		w.Write([]byte("\x1f\x8b no gzip"))
	})
	mux.Handle("/old", http.RedirectHandler("/file", http.StatusFound))
	mux.HandleFunc("/short", func(w http.ResponseWriter, r *http.Request) {
		w.Header().Set("Content-Length", "100")
		w.Write([]byte("half"))
	})
	serve(t, mux)
	get := func(path string) string { return `download("http://test` + path + `", "f"); ` }
	cases{
		{get("/file") + `r = read("f")`, `"\x1f\x8b no gzip"`},
		{get("/old") + `r = read("f")`, `"\x1f\x8b no gzip"`},
		{`bad = attempt(download, "http://test/short", "f"); r = (bad.ok, exists("f"))`, "(False, False)"},
		{`bad = attempt(download, "http://test/none", "f"); r = ("404" in bad.error, exists("f"))`, "(True, False)"},
	}.values(t)
}

// serve gives the answers of h to all requests of the client. It uses a unix socket, because a sandbox
// can have no loopback
func serve(t *testing.T, h http.Handler) {
	t.Helper()
	dir, err := os.MkdirTemp("", "rig") // short enough for the path of a socket
	if err != nil {
		t.Fatal(err)
	}
	srv := httptest.NewUnstartedServer(h)
	if srv.Listener, err = net.Listen("unix", filepath.Join(dir, "s")); err != nil {
		t.Fatal(err)
	}
	srv.Start()
	tr := client().Transport.(*http.Transport)
	old := tr.DialContext
	tr.DialContext = func(stdctx.Context, string, string) (net.Conn, error) {
		return net.Dial("unix", filepath.Join(dir, "s"))
	}
	t.Cleanup(func() {
		tr.DialContext = old
		srv.Close()
		os.RemoveAll(dir)
	})
}

// Without the wait in program() some of these are "text file busy"
func TestNewProgramIsBusy(t *testing.T) {
	if runtime.GOOS == "windows" {
		t.Skip("a file with #! is no program on Windows")
	}
	text := `
def f(n):
    p = "./p%d" % n
    write(p, "#!%s\nexit 0\n" % which("sh"))
    chmod("+x", p)
    sh_out("$p")
par(f, range(300), 32)
`
	if err := newLoader(testState(t.TempDir())).script("-c", &text); err != nil {
		t.Error(err)
	}
}
