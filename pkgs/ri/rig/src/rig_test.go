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
	vals, err := newLoader(st, dir).file(filepath.Join(dir, "t.star"), false)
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
		{`r = sh_out('show "$@" $x -j"$n"', "a  b", "*", 3, x = "$y '", n = 4)`, `"[a  b][*][3][$y '][-j4]"`},
		{`r = sh_out("printf 'a\\n\\nb\\n\\n'")`, `"a\n\nb"`},
		{`r = [sh_ok("true"), sh_ok("false"), sh_ok("none-such"), sh_ok("false; true"), sh_ok("test -f x && true")]`, `[True, False, False, False, False]`},
		{`x = sh_result("echo a; sh -c 'echo b >&2; exit 3'; echo c")` + "\nr = [x.code, x.out, x.err]", `[3, "a\n", "b\n"]`},
		{`r = sh_result("none-such").code`, `127`},
		{"def f(): sh('yes')\nr = [sh_ok('t.f | head -n 1'), sh_out('if true; then t.f; fi | cat | head -n 1')]", `[True, "y"]`},
		{`r = [sh_result("true").code, sh_result("sh -c 'kill -9 $$'").code]`, `[0, 137]`},
		// a script works on a copy of the state
		{"sh('mkdir d; cd d; export A=1; touch f')\nr = [getenv('A', None), glob('**/*')]", `[None, ["d/f"]]`},
		{"mkdir('d')\nsetenv(A = 'x')\ncd('d')\nsh('touch f$A')\nr = glob('*')", `["fx"]`},
		{"setenv(A = 'x')\nunsetenv('A')\nr = sh_out('sh -c \"echo \\\\${A-unset}\"')", `"unset"`},
		// programs do not get named arguments, also when the environment has this name
		{"setenv(CC = 'old')\nr = sh_out(\"sh -c 'echo $CC ${x-unset}'; echo $CC $x\", CC = 'new', x = 1)", `"old unset\nnew 1"`},
		{"r = sh_out(\"export x; sh -c 'echo $x'\", x = 1)", `"1"`},
		{"r = sh_out('if $t; then echo yes; fi', t = True)", `"yes"`},
		// more than a pipe holds
		{"r = len(sh_out('printf %s \"$x\" | cat | cat', x = 'ab' * 200000))", `400000`},
		{"x = sh_result('printf %s \"$x\"; printf %s \"$x\" >&2', x = 'ab' * 200000)\nr = [len(x.out), len(x.err)]", `[400000, 400000]`},
		// a command inside of rig, or the program
		{"sh('mkdir a; command mkdir -p -m 755 a/b; command echo x > a/c')\nr = [glob('**', dirs = True), read('a/c')]", `[["a", "a/b"], "x\n"]`},
	}.values(t)
	cases{
		{"\n\nsh('false')", "sh:1: false: exit code 1"},
		{"sh('true\\nfalse')", "sh:2: false: exit code 1"},
		{"sh_out('false | cat')", "sh_out:1: false: exit code 1"},
		{"sh_ok('echo $x')", "x is not set"},
		{"sh_result('if')", "sh_result:1:"},
		{"sh_ok('cp -s a b')", "-s wants an absolute path"},
		{"sh_ok('cp -r /dev/null b')", "no plain file"},
		{"def f(): sh(\"sh -c 'kill -PIPE $$'\")\nsh_ok('t.f')", "exit code 141"},
		{"def f(): sh(\"sh -c 'kill -PIPE $$'\")\nsh_ok('t.f | cat')", "exit code 141"},
		{"sh('true', PPID = 1)", "PPID cannot be set"},
		{"sh('none-such')", "none-such: exit code 127"},
		{"sh('echo $x', x = [1])", `write "$@"`},
		{"sh('echo $x', x = None)", "NoneType: want string"},
		{"sh('echo', ['a'])", "sh(text, *list)"},
		{"sh('\"$@\"')", "no command"},
		{"sh('$x /', x = 'cd')", "must stand in the text"},
		{"sh('$x 1', x = 'exit')", "not in the shell"},
		{"write('s.x', 'true')\nsh('chmod +x s.x; if ./s.x; then :; fi')", "a script without #!"},
		{"cd('')", "empty"},
		{"stdin()", "stdin() without a pipe"},
		{"sh('echo', *['a'], x = 1)", "may not follow *args"}, // so: sh(text, x = 1, *list)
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
def says(): sh("echo said; echo more")
def many(): sh("seq 1 100000")
def _private(): return "x"
constant = 1
`

const loadCore = "load('core.star', 'linklib')\n"

func TestCalls(t *testing.T) {
	v := func(text, want string) struct{ src, want string } {
		return struct{ src, want string }{loadCore + "r = sh_out('''" + text + "''')", want}
	}
	cases{
		v(`echo "$(core.linklib ncurses)"; core.linklib a`, `"libncurses.so\nliba.so"`),
		v(`core.names 'a b' "" c`, `"n a b\nn \nn c"`),
		v(`core.show a --undo --jobs=4 --no-strip -x -- --raw`, `"(\"a\", \"-x\", \"--raw\"){\"undo\": True, \"jobs\": \"4\", \"no_strip\": True}"`),
		v(`x=--undo; core.show $x --k=$x`, `"(\"--undo\",){\"k\": \"--undo\"}"`),
		v(`set -- --undo "a b"; core.show "$@"`, `"(\"a b\",){\"undo\": True}"`),
		v(`if core.yes; then echo y; fi; if core.no; then echo n; else echo e; fi; core.no || echo o; core.nothing`, `"y\ne\no"`),
		// a pipe and $( )
		v(`printf abc | core.upper | cat`, `"ABC"`),
		v(`printf abc | core.upper_sh`, `"ABC"`),
		v("core.upper <<E\nhere\nE", `"HERE"`),
		v(`seq 1 100000 | core.ignore`, `"ignored"`),
		v(`core.many | head -n 1`, `"1"`),
		v(`x="$(core.says)"; echo "<$x>"`, `"<said\nmore>"`),
		v(`core.says > f; cat f`, `"said\nmore"`),
		v(`WHERE=0; mkdir d; core.enter d; echo "$WHERE"; [ -d d ] && echo same`, `"d\nsame"`),
		v(`export WHERE=0; mkdir d; core.enter d | cat; echo "$WHERE"; x="$(core.enter d)"; echo "$WHERE"; WHERE=1 core.enter d; echo "$WHERE"`, `"0\n0\n0"`),
		// the file itself, before it is complete
		{"def me(): return 'mine'\nr = sh_out('t.me')", `"mine"`},
		{"def me(): return 'mine'\nr = par(lambda x: sh_out('t.me | cat; echo $x', x = x), [1, 2])", `["mine\n1", "mine\n2"]`},
		{loadCore + "set_build(struct(out = '/out'))\nr = sh_out('core.configure a')", `"/out(\"a\",)"`},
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
		return struct{ src, want string }{loadCore + "sh('''" + text + "''')", want}
	}
	cases{
		e("true\ncore.none", "sh:2: core.none: the module core has no none"),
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
	cases{{loadCore + "sh_ok('core.none')", "has no none"}, {loadCore + "sh_ok('core.boom')", "boom"}}.errors(t)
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
def phase(text): sh_phase("p", text, modules = dict(core = core, make = make), vars = dict(src = "/src", njobs = 4, testsRun = True))
`
	cases{
		{head + "phase('echo $out $src $njobs > f; if $testsRun; then echo t >> f; fi; core.configure >> f; make.build >> f')\nr = read('f')", `"/out /src 4\nt\n/out()\n/out\n"`},
		{head + "phase('''sh -c 'echo $out ${src-no} ${njobs-no} ${testsRun-no}' > f''')\nr = read('f')", `"/out no no no\n"`},
		{head + "mkdir('d')\nphase('cd d; export A=1; B=2; OLD=3; core.enter .; set -- x')\na = [glob('*', dirs = True), getenv('A'), getenv('B', None), getenv('OLD'), getenv('WHERE'), getenv('src', None)]\nphase('''show \"$@\" > f; echo ${B:-none} >> f''')\nr = a + [read('f')]", `[["d"], "1", None, "3", ".", None, "\nnone\n"]`},
	}.values(t)
	cases{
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
		"pkg/dyn-drv.star": "def add(): return 'added'\n", "pkg/dash.star": "load('./dyn-drv.star', 'add')\ndef main(): sh('dyn_drv.add > out')\n",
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
		{"def f(): sh('t.f')\nf()", want},
		{"def f(): sh('t.f | cat')\nf()", want},
		{"def f(): sh('t.g | cat')\ndef g(): sh('echo a | t.f')\nf()", want},
		{"def f(): sh_ok('t.f | cat')\nf()", want},
	}.errors(t)
	cases{
		// the top of the file and a def in its first line are two functions
		{"def f(x): return x\nr = par(f, [1, 2])", `[1, 2]`},
		{"def f(x): return x\ndef g(x): return par(f, [x])\nr = [par(g, [1, 2]), par(f, [3]), sh_out('t.f a | cat; t.f b')]", `[[[1], [2]], [3], "a\nb"]`},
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
