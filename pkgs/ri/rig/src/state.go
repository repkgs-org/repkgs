package main

import (
	"errors"
	"fmt"
	"io"
	"io/fs"
	"maps"
	"os"
	"path/filepath"
	"slices"
	"strings"
	"sync/atomic"

	"go.starlark.net/starlark"
)

// state is what a process has and Starlark has not: the current directory and the environment.
// Each thread (par, a stage of a pipe) has its own copy, so parallel work cannot race on it.
type state struct {
	cwd string
	env map[string]string
}

func (s *state) clone() *state { return &state{s.cwd, maps.Clone(s.env)} }

// abs does not clean the path: `a/..` is not `.` when a is a link, and `a/` says that a is a directory
func (s *state) abs(p string) string {
	if p == "/dev/null" {
		return os.DevNull // Windows has another name for it
	}
	if filepath.IsAbs(p) {
		return p
	}
	return strings.TrimSuffix(s.cwd, "/") + "/" + p
}

func (s *state) realpath(p string) (string, error) {
	r, err := filepath.EvalSymlinks(s.abs(p))
	return filepath.ToSlash(r), err
}

func (s *state) tempDir() (string, error) {
	dir := s.env["TMPDIR"]
	if dir == "" {
		dir = os.TempDir()
	}
	p, err := os.MkdirTemp(s.abs(dir), "rig-")
	return filepath.ToSlash(p), err
}

// chdir is `cd`: as in a shell, `..` takes the last name away, also when that is a link
func (s *state) chdir(p string) error {
	if p == "" {
		return errors.New("cd: the name of the directory is empty")
	}
	clean := filepath.ToSlash(filepath.Clean(s.abs(p)))
	for _, d := range []string{s.abs(p), clean} {
		if fi, err := os.Stat(d); err != nil {
			return fmt.Errorf("cd: %w", err)
		} else if !fi.IsDir() {
			return fmt.Errorf("cd: %s is no directory", d)
		} else if !canAccess(d, 'x') {
			return fmt.Errorf("cd: %w", &fs.PathError{Op: "chdir", Path: d, Err: fs.ErrPermission})
		}
	}
	s.cwd = clean
	return nil
}

func (s *state) set(name, value string) error {
	if name == "PWD" || !identRe.MatchString(name) {
		return fmt.Errorf("%s cannot be set", name)
	}
	if strings.ContainsRune(value, 0) {
		return fmt.Errorf("%s: a NUL in the value", name)
	}
	s.env[name] = value
	return nil
}

var errNotFound = errors.New("not found on PATH")

// look finds a program. An empty entry of PATH is no directory: it would be the current one
func (s *state) look(name string) (string, error) {
	if strings.ContainsAny(name, pathSeps) {
		return findProgram(s.abs(name))
	}
	err := errNotFound
	for _, dir := range filepath.SplitList(s.env["PATH"]) {
		if dir == "" || name == "" {
			continue
		}
		p, e := findProgram(s.abs(dir) + "/" + name)
		if e == nil {
			return p, nil
		}
		if errors.Is(e, os.ErrPermission) {
			err = e
		}
	}
	return "", err
}

func (s *state) environ() []string {
	out := []string{"PWD=" + s.cwd}
	for _, k := range slices.Sorted(maps.Keys(s.env)) {
		if k != "PWD" && k != "OLDPWD" { // the old one is not the one of this shell
			out = append(out, k+"="+s.env[k])
		}
	}
	return out
}

// input is what commands and stdin() read. A nil *input is the input of rig itself
type input struct {
	f    *os.File
	text *string
}

func (i *input) file() *os.File {
	if i == nil {
		return os.Stdin
	}
	return i.f
}

func (i *input) read() (string, error) {
	if i == nil {
		return "", errors.New("stdin() without a pipe")
	}
	if i.text == nil {
		b, err := io.ReadAll(i.f)
		if err != nil {
			return "", err
		}
		s := string(b)
		i.text = &s
	}
	return *i.text, nil
}

type stdio struct {
	in       *input
	out, err *os.File
	pipes    []pipeEnd // the pipes that this stage can write to
}

// pipeEnd: gone is set before rig closes the other end, and that is after the stage that reads has
// ended. So a program that dies by SIGPIPE before has another reason, and that is a failure
type pipeEnd struct {
	w    *os.File
	gone *atomic.Bool
}

// unread: nobody reads the output any more
func (s stdio) unread() bool {
	return slices.ContainsFunc(s.pipes, func(p pipeEnd) bool { return (p.w == s.out || p.w == s.err) && p.gone.Load() })
}

// context is what rig knows about a Starlark thread
type context struct {
	st     *state
	io     stdio
	ld     *loader
	build  starlark.Value       // what a function gets for its first parameter `c`
	caller *starlark.Function   // the function that called par, for beside() and load_module()
	par    bool                 // this thread is a copy: changes of the build would be lost
	above  []*starlark.Function // the functions that wait for this thread
	byLoad bool                 // the top level of a loaded file runs
}

func newThread(c context) *starlark.Thread {
	t := &starlark.Thread{
		Name:  "rig",
		Print: func(t *starlark.Thread, msg string) { fmt.Fprintln(ctxOf(t).io.out, msg) },
	}
	t.SetLocal("rig", &c)
	return t
}

func ctxOf(t *starlark.Thread) *context { return t.Local("rig").(*context) }
func stateOf(t *starlark.Thread) *state { return ctxOf(t).st }

// changing is stateOf for cd, setenv, unsetenv and sh_phase. A load runs once, and where that is depends on the
// other files: so it must not change what the build sees
func changing(t *starlark.Thread) (*state, error) {
	if ctxOf(t).byLoad {
		return nil, errors.New("not at the top level of a file that another one loads: put it in a function")
	}
	return stateOf(t), nil
}

// fork is the context of a thread that runs beside t
func fork(t *starlark.Thread) context {
	c := *ctxOf(t)
	c.st, c.par, c.above = c.st.clone(), true, running(t)
	if f := callerOf(t); f != nil {
		c.caller = f
	}
	return c
}

// running gives the Starlark functions that have not ended, also those that wait for the thread t
func running(t *starlark.Thread) []*starlark.Function {
	out := slices.Clone(ctxOf(t).above)
	for i := t.CallStackDepth() - 1; i >= 0; i-- {
		if f, ok := t.DebugFrame(i).Callable().(*starlark.Function); ok {
			out = append(out, f)
		}
	}
	return out
}

// recursion is an error when f, or a function that runs, would run in itself. Starlark sees that only
// inside of one thread. So par and shell text ask here before they call f
func recursion(t *starlark.Thread, f starlark.Callable) error {
	// the code of a function: each lambda and each inner def has many values. The top of a file has
	// the position of a def in its first line, but another name
	fns := running(t)
	if f, ok := f.(*starlark.Function); ok {
		fns = append(fns, f)
	}
	seen := map[string]bool{}
	for _, f := range fns {
		k := f.Name() + " " + f.Position().String()
		if seen[k] {
			return fmt.Errorf("function %s called recursively", f.Name())
		}
		seen[k] = true
	}
	return nil
}

// callerOf is the innermost Starlark function that runs
func callerOf(t *starlark.Thread) *starlark.Function {
	for i := range t.CallStackDepth() {
		if f, ok := t.DebugFrame(i).Callable().(*starlark.Function); ok {
			return f
		}
	}
	return ctxOf(t).caller
}

// scoped(f, *args): what f does to the directory and the environment ends with it
func bScoped(t *starlark.Thread, _ *starlark.Builtin, args starlark.Tuple, kw []starlark.Tuple) (starlark.Value, error) {
	if len(args) == 0 {
		return nil, errors.New("scoped: want a function")
	}
	c := ctxOf(t)
	old := c.st
	defer func() { c.st = old }()
	c.st = old.clone()
	return starlark.Call(t, args[0], args[1:], kw)
}
