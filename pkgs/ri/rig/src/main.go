// rig runs the build scripts of repkgs: Starlark, with a small POSIX shell inside.
package main

import (
	"errors"
	"fmt"
	"os"
	"path/filepath"
	"strings"

	"go.starlark.net/starlark"
	"go.starlark.net/syntax"
)

var options = &syntax.FileOptions{Set: true, TopLevelControl: true}

// loader runs each module once. load("./x.star", ...) is relative to the file, load("x.star", ...) comes
// from the folders of --path
type loader struct {
	path    []string
	globals starlark.StringDict
	mods    map[string]*loaded
	// what each file loads, by the name that shell text has for it. nil: two files with one name
	loads map[string]map[string]starlark.StringDict
	st    *state
	start string              // the file that rig starts
	host  starlark.StringDict // the module @host, for `rig tool`
}

type loaded struct {
	vals starlark.StringDict
	err  error
}

func newLoader(st *state, path ...string) *loader {
	return &loader{path: path, globals: universe(), mods: map[string]*loaded{}, loads: map[string]map[string]starlark.StringDict{}, st: st}
}

func (l *loader) find(from, name string) (string, error) {
	if strings.HasPrefix(name, "./") || strings.HasPrefix(name, "../") {
		p := filepath.Join(filepath.Dir(from), name)
		if !fileExists(p) {
			return "", fmt.Errorf("%s: no such file beside %s", name, from)
		}
		return p, nil
	}
	if !filepath.IsLocal(name) {
		return "", fmt.Errorf("load: %s is no name below the folders of --path", name)
	}
	for _, dir := range l.path {
		if p := filepath.Join(dir, name); fileExists(p) {
			return p, nil
		}
	}
	return "", fmt.Errorf("%s: not in the folders of --path (a file beside this one is ./%s)", name, name)
}

func fileExists(p string) bool { fi, err := os.Stat(p); return err == nil && !fi.IsDir() }

// shellName is the name of a file in shell text: zig.star is zig, dyn-drv.star is dyn_drv
func shellName(file string) string {
	return strings.ReplaceAll(strings.TrimSuffix(filepath.Base(file), ".star"), "-", "_")
}

func (l *loader) load(from, name string) (starlark.StringDict, error) {
	if name == hostModule {
		if l.host == nil {
			return nil, errors.New("@host is only for `rig tool`: a build must not depend on it")
		}
		return l.host, nil
	}
	p, err := l.find(from, name)
	if err != nil {
		return nil, err
	}
	vals, err := l.file(p, true)
	if err != nil {
		return nil, err
	}
	mods := l.loads[from]
	if mods == nil {
		mods = map[string]starlark.StringDict{}
		l.loads[from] = mods
	}
	mods[shellName(p)] = vals
	return vals, nil
}

func (l *loader) file(p string, byLoad bool) (starlark.StringDict, error) {
	if m, ok := l.mods[p]; ok {
		if m == nil {
			return nil, fmt.Errorf("%s: modules load each other", p)
		}
		return m.vals, m.err
	}
	l.mods[p] = nil
	src, err := os.ReadFile(p)
	var vals starlark.StringDict
	if err == nil {
		vals, err = l.exec(p, string(src), byLoad)
	}
	l.mods[p] = &loaded{vals, err}
	return vals, err
}

// modulesOf: the shell text of a function has its file and the files that this one loads
func (l *loader) modulesOf(f *starlark.Function) map[string]module {
	file := f.Position().Filename()
	out := map[string]module{}
	for n, vals := range l.loads[file] {
		out[n] = moduleOf(n, dictModule(vals))
	}
	if n := shellName(file); identRe.MatchString(n) {
		out[n] = moduleOf(n, dictModule(f.Globals()))
	}
	return out
}

// exec runs a file. byLoad: another file loads it, so its top level can change no state
func (l *loader) exec(file, src string, byLoad bool) (starlark.StringDict, error) {
	f, err := options.Parse(file, src, 0)
	if err != nil {
		return nil, err
	}
	prog, err := starlark.FileProgram(f, l.globals.Has)
	if err != nil {
		return nil, err
	}
	t := l.thread()
	ctxOf(t).byLoad = byLoad
	t.Load = func(_ *starlark.Thread, name string) (starlark.StringDict, error) { return l.load(file, name) }
	vals, err := prog.Init(t, l.globals)
	vals.Freeze()
	return vals, err
}

func (l *loader) thread() *starlark.Thread {
	return newThread(context{st: l.st, ld: l, io: stdio{out: os.Stdout, err: os.Stderr}})
}

// script runs a file and then its function main. Text is the content of -c
func (l *loader) script(file string, text *string) (err error) {
	l.start = file
	var vals starlark.StringDict
	if text != nil {
		vals, err = l.exec(file, *text, false)
	} else {
		vals, err = l.file(file, false)
	}
	if err != nil {
		return err
	}
	if f, ok := vals["main"].(starlark.Callable); ok {
		_, err = starlark.Call(l.thread(), f, nil, nil)
	}
	return err
}

func usage() {
	fmt.Fprintln(os.Stderr, "usage: rig [--path DIR]... (FILE | -c TEXT) [ARG]...    run a file, then its function main\n       rig build FILE [ARG]...    the same, for builder/main.star: load finds what is beside it\n       rig [--path DIR]... tool FILE [ARG]...    the same, with the module @host\n       rig [--path DIR]... check (FILE... | --phases JSON)    find wrong names, run nothing")
	os.Exit(2)
}

// folders takes the --path options from the start of args
func folders(args []string) (path, rest []string) {
	for len(args) > 1 && args[0] == "--path" {
		path, args = append(path, args[1]), args[2:]
	}
	return path, args
}

func main() {
	args := os.Args[1:]
	if path, rest := folders(args); len(rest) > 0 && rest[0] == "check" {
		if len(rest) == 1 {
			usage()
		}
		if bad := checkAll(path, rest[1:]); len(bad) > 0 {
			fmt.Fprintln(os.Stderr, strings.Join(bad, "\n"))
			os.Exit(1)
		}
		return
	}
	cwd, err := os.Getwd()
	if err != nil {
		die(err)
	}
	st := &state{cwd: filepath.ToSlash(cwd), env: map[string]string{}}
	for _, e := range os.Environ() {
		if k, v, ok := strings.Cut(e, "="); ok && k != "" {
			st.env[envName(k)] = v
		}
	}
	l := newLoader(st)
	// rig build DIR/main.star: the modules of a package load those of the builder by name
	if len(args) > 0 && args[0] == "build" {
		if len(args) < 2 {
			usage()
		}
		args = append([]string{"--path", filepath.Dir(args[1])}, args[1:]...)
	}
	for len(args) > 1 && args[0] == "--path" {
		dir, err := filepath.Abs(args[1])
		if err != nil {
			die(err)
		}
		l.path, args = append(l.path, dir), args[2:]
	}
	if len(args) > 0 && args[0] == "tool" {
		l.host, args = host(), args[1:]
		l.host.Freeze()
	}
	if len(args) == 0 {
		usage()
	}
	file := args[0]
	var text *string
	if file == "-c" {
		if len(args) < 2 {
			usage()
		}
		text, args = &args[1], args[1:]
	} else if strings.HasPrefix(file, "-") {
		usage()
	} else if file, err = filepath.Abs(file); err != nil {
		die(err)
	}
	var argv []starlark.Value
	for _, a := range args[1:] {
		argv = append(argv, starlark.String(a))
	}
	l.globals["args"] = starlark.NewList(argv)
	l.globals.Freeze()
	if err := l.script(file, text); err != nil {
		die(err)
	}
}

// die shows the calls of the innermost error: a function that shell text called has more of them than
// the `sh` around it
func die(err error) {
	cliQuit(err)
	var inner *starlark.EvalError
	for e := err; e != nil; {
		var ee *starlark.EvalError
		if !errors.As(e, &ee) {
			break
		}
		inner, e = ee, ee.Unwrap()
	}
	if inner != nil {
		fmt.Fprint(os.Stderr, inner.CallStack.String())
	}
	fmt.Fprintln(os.Stderr, "Error:", err)
	os.Exit(1)
}
