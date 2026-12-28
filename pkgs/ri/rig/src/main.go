// rig runs the build scripts of repkgs: Starlark with one syntax extension, `$ command`.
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

var options = &syntax.FileOptions{Set: true, While: true, TopLevelControl: true}

func newThread(st *state) *starlark.Thread {
	t := &starlark.Thread{
		Name:  "rig",
		Print: func(_ *starlark.Thread, msg string) { fmt.Println(msg) },
	}
	t.SetLocal("state", st)
	return t
}

// loader runs each module once. load("x.star", ...) looks beside the file, then in the include path
type loader struct {
	include []string
	globals starlark.StringDict
	mods    map[string]*module
	st      *state
}

type module struct {
	vals starlark.StringDict
	err  error
}

func (l *loader) find(from, name string) (string, error) {
	for _, dir := range append([]string{filepath.Dir(from)}, l.include...) {
		if p := filepath.Join(dir, name); fileExists(p) {
			return p, nil
		}
	}
	return "", fmt.Errorf("%s: no such module (beside %s or in the include path)", name, from)
}

func fileExists(p string) bool { fi, err := os.Stat(p); return err == nil && !fi.IsDir() }

func (l *loader) load(from, name string) (starlark.StringDict, error) {
	p, err := l.find(from, name)
	if err != nil {
		return nil, err
	}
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
		vals, err = l.exec(p, string(src))
	}
	l.mods[p] = &module{vals, err}
	return vals, err
}

func parse(file, src string) (*syntax.File, error) {
	out, err := rewrite(file, src)
	if err != nil {
		return nil, err
	}
	f, err := options.Parse(file, out, 0)
	if err != nil {
		return nil, err
	}
	return f, checkRuns(f)
}

// checkRuns: `$(make)` alone on a line would run nothing
func checkRuns(f *syntax.File) (err error) {
	syntax.Walk(f, func(n syntax.Node) bool {
		if s, ok := n.(*syntax.ExprStmt); ok && isCommand(s.X) && err == nil {
			start, _ := s.Span()
			err = fmt.Errorf("%s:%d: this command never runs: write `$ command`, or call .run()", start.Filename(), start.Line)
		}
		return true
	})
	return err
}

func isCommand(e syntax.Expr) bool {
	switch e := e.(type) {
	case *syntax.ParenExpr:
		return isCommand(e.X)
	case *syntax.BinaryExpr:
		return e.Op == syntax.PIPE && isCommand(e.X)
	case *syntax.CallExpr:
		switch fn := e.Fn.(type) {
		case *syntax.Ident:
			return fn.Name == "_cmd"
		case *syntax.DotExpr:
			return (fn.Name.Name == "env" || fn.Name.Name == "cwd" || fn.Name.Name == "stdin") && isCommand(fn.X)
		}
	}
	return false
}

func (l *loader) exec(file, src string) (starlark.StringDict, error) {
	f, err := parse(file, src)
	if err != nil {
		return nil, err
	}
	prog, err := starlark.FileProgram(f, l.globals.Has)
	if err != nil {
		return nil, err
	}
	t := newThread(l.st)
	t.Load = func(_ *starlark.Thread, name string) (starlark.StringDict, error) { return l.load(file, name) }
	vals, err := prog.Init(t, l.globals)
	vals.Freeze()
	return vals, err
}

func usage() {
	fmt.Fprintln(os.Stderr, "usage: rig [-I dir]... (file | -c script) [args]\n       rig check file...    parse and resolve names, run nothing")
	os.Exit(2)
}

func main() {
	args := os.Args[1:]
	if len(args) > 1 && args[0] == "check" {
		bad := false
		known := universe()
		known["args"] = none
		for _, file := range args[1:] {
			src, err := os.ReadFile(file)
			if err == nil {
				var f *syntax.File
				if f, err = parse(file, string(src)); err == nil {
					_, err = starlark.FileProgram(f, known.Has)
				}
			}
			if err != nil {
				fmt.Fprintln(os.Stderr, err)
				bad = true
			}
		}
		if bad {
			os.Exit(1)
		}
		return
	}
	cwd, err := os.Getwd()
	if err != nil {
		die(err)
	}
	st := &state{cwd: cwd, env: map[string]string{}}
	for _, e := range os.Environ() {
		k, v, _ := strings.Cut(e, "=")
		st.env[k] = v
	}
	l := &loader{globals: universe(), mods: map[string]*module{}, st: st}
	for len(args) > 1 && args[0] == "-I" {
		l.include, args = append(l.include, args[1]), args[2:]
	}
	if len(args) == 0 {
		usage()
	}
	file, src := args[0], ""
	if file == "-c" {
		if len(args) < 2 {
			usage()
		}
		file, src, args = "-c", args[1], args[1:]
	} else {
		b, err := os.ReadFile(file)
		if err != nil {
			die(err)
		}
		src = string(b)
	}
	var argv []starlark.Value
	for _, a := range args[1:] {
		argv = append(argv, starlark.String(a))
	}
	l.globals["args"] = starlark.NewList(argv)
	if _, err := l.exec(file, src); err != nil {
		die(err)
	}
}

func die(err error) {
	var ee *starlark.EvalError
	if errors.As(err, &ee) {
		fmt.Fprintln(os.Stderr, ee.Backtrace())
	} else {
		fmt.Fprintln(os.Stderr, "Error:", err)
	}
	os.Exit(1)
}
