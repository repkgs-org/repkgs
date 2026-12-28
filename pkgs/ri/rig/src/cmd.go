package main

import (
	"bytes"
	"errors"
	"fmt"
	"io"
	"maps"
	"os"
	"os/exec"
	"path/filepath"
	"slices"
	"strings"

	"go.starlark.net/starlark"
	"go.starlark.net/starlarkstruct"
	"go.starlark.net/syntax"
)

// state is what a process has and Starlark has not: the current directory and the environment.
// Each thread (par) has its own copy, so parallel work cannot race on it.
type state struct {
	cwd string
	env map[string]string
}

func (s *state) clone() *state { return &state{s.cwd, maps.Clone(s.env)} }

func (s *state) abs(p string) string {
	if filepath.IsAbs(p) {
		return p
	}
	return filepath.Join(s.cwd, p)
}

func (s *state) look(name string) (string, error) {
	if strings.Contains(name, "/") {
		return s.abs(name), nil
	}
	for _, dir := range filepath.SplitList(s.env["PATH"]) {
		p := filepath.Join(s.abs(dir), name)
		if fi, err := os.Stat(p); err == nil && !fi.IsDir() && fi.Mode()&0o111 != 0 {
			return p, nil
		}
	}
	return "", fmt.Errorf("%s is not on PATH", name)
}

func stateOf(t *starlark.Thread) *state { return t.Local("state").(*state) }

// command is a value: argv of each stage of a pipe and its settings. Nothing runs before a method
// such as run() or text(), and each of them fails when any stage fails. Only result() and ok() do not
type command struct {
	stages [][]string
	env    []string
	cwd    string
	stdin  *string
}

func (c *command) String() string {
	var stages []string
	for _, argv := range c.stages {
		words := make([]string, len(argv))
		for i, w := range argv {
			words[i] = w
			if w == "" || strings.ContainsAny(w, " \t\n'\"{}$|*;&<>()") {
				words[i] = "'" + strings.ReplaceAll(w, "'", `'\''`) + "'"
			}
		}
		stages = append(stages, strings.Join(words, " "))
	}
	return strings.Join(stages, " | ")
}
func (c *command) Type() string          { return "command" }
func (c *command) Freeze()               {}
func (c *command) Truth() starlark.Bool  { return true }
func (c *command) Hash() (uint32, error) { return 0, errors.New("command is not hashable") }

func (c *command) Binary(op syntax.Token, y starlark.Value, side starlark.Side) (starlark.Value, error) {
	d, ok := y.(*command)
	if op != syntax.PIPE || !ok || side != starlark.Left {
		return nil, nil
	}
	n := *c
	n.stages = append(slices.Clone(c.stages), d.stages...)
	return &n, nil
}

type exitError struct {
	argv string
	err  error
	out  string
}

func (e *exitError) Error() string {
	s := fmt.Sprintf("%s: %v", e.argv, e.err)
	if e.out != "" {
		s += "\n" + strings.TrimRight(e.out, "\n")
	}
	return s
}

// exec runs all stages. The error names the first stage that failed; code is its exit code
func (c *command) exec(t *starlark.Thread, stdout, stderr io.Writer) (code int, err error) {
	st := stateOf(t)
	cwd := st.cwd
	if c.cwd != "" {
		cwd = st.abs(c.cwd)
	}
	env := make([]string, 0, len(st.env)+len(c.env))
	for k, v := range st.env {
		env = append(env, k+"="+v)
	}
	env = append(env, c.env...)
	cmds := make([]*exec.Cmd, len(c.stages))
	var closers []io.Closer
	for i, argv := range c.stages {
		p, err := st.look(argv[0])
		if err != nil {
			return 127, err
		}
		cmd := &exec.Cmd{Path: p, Args: argv, Dir: cwd, Env: env, Stderr: stderr}
		if i > 0 {
			pr, pw, err := os.Pipe()
			if err != nil {
				return 1, err
			}
			cmds[i-1].Stdout, cmd.Stdin = pw, pr
			closers = append(closers, pr, pw)
		}
		cmds[i] = cmd
	}
	if c.stdin != nil {
		cmds[0].Stdin = strings.NewReader(*c.stdin)
	}
	cmds[len(cmds)-1].Stdout = stdout
	started := 0
	for _, cmd := range cmds {
		if err = cmd.Start(); err != nil {
			break
		}
		started++
	}
	for _, f := range closers {
		f.Close()
	}
	if err != nil {
		code, err = 126, fmt.Errorf("%s: %w", c.stages[started][0], err)
	}
	for i, cmd := range cmds[:started] {
		werr := cmd.Wait()
		// a stage that a later one stopped reading ends by SIGPIPE, as with pipefail it is a failure
		if werr != nil && err == nil {
			code, err = cmd.ProcessState.ExitCode(), &exitError{argv: strings.Join(c.stages[i], " "), err: werr}
		}
	}
	return code, err
}

// capture runs and returns stdout; stderr goes to the log
func (c *command) capture(t *starlark.Thread) (string, error) {
	var out bytes.Buffer
	_, err := c.exec(t, &out, os.Stderr)
	return out.String(), err
}

var cmdMethods = map[string]func(c *command, t *starlark.Thread, args starlark.Tuple, kw []starlark.Tuple) (starlark.Value, error){
	// echo the command, show its output, fail when it fails
	"run": func(c *command, t *starlark.Thread, args starlark.Tuple, kw []starlark.Tuple) (starlark.Value, error) {
		fmt.Fprintf(os.Stderr, "+ %s\n", c)
		_, err := c.exec(t, os.Stdout, os.Stderr)
		return starlark.None, err
	},
	// stdout without the last newline
	"text": func(c *command, t *starlark.Thread, args starlark.Tuple, kw []starlark.Tuple) (starlark.Value, error) {
		s, err := c.capture(t)
		return starlark.String(strings.TrimSuffix(s, "\n")), err
	},
	"lines": func(c *command, t *starlark.Thread, args starlark.Tuple, kw []starlark.Tuple) (starlark.Value, error) {
		s, err := c.capture(t)
		return lines(s), err
	},
	"json": func(c *command, t *starlark.Thread, args starlark.Tuple, kw []starlark.Tuple) (starlark.Value, error) {
		s, err := c.capture(t)
		if err != nil {
			return nil, err
		}
		return fromJSON(s)
	},
	"save": func(c *command, t *starlark.Thread, args starlark.Tuple, kw []starlark.Tuple) (starlark.Value, error) {
		var path string
		if err := starlark.UnpackArgs("save", args, kw, "path", &path); err != nil {
			return nil, err
		}
		f, err := os.Create(stateOf(t).abs(path))
		if err != nil {
			return nil, err
		}
		_, err = c.exec(t, f, os.Stderr)
		return starlark.None, errors.Join(err, f.Close())
	},
	"ok": func(c *command, t *starlark.Thread, args starlark.Tuple, kw []starlark.Tuple) (starlark.Value, error) {
		_, err := c.exec(t, io.Discard, io.Discard)
		return starlark.Bool(err == nil), nil
	},
	"result": func(c *command, t *starlark.Thread, args starlark.Tuple, kw []starlark.Tuple) (starlark.Value, error) {
		var out, serr bytes.Buffer
		code, _ := c.exec(t, &out, &serr)
		return starlarkstruct.FromStringDict(starlarkstruct.Default, starlark.StringDict{
			"code": starlark.MakeInt(code), "out": starlark.String(out.String()), "err": starlark.String(serr.String()),
		}), nil
	},
	"env": func(c *command, t *starlark.Thread, args starlark.Tuple, kw []starlark.Tuple) (starlark.Value, error) {
		n := *c
		n.env = slices.Clone(c.env)
		for _, k := range kw {
			s, ok := starlark.AsString(k[1])
			if !ok {
				return nil, fmt.Errorf("env: %s is %s, want string", k[0], k[1].Type())
			}
			n.env = append(n.env, string(k[0].(starlark.String))+"="+s)
		}
		return &n, nil
	},
	"cwd": func(c *command, t *starlark.Thread, args starlark.Tuple, kw []starlark.Tuple) (starlark.Value, error) {
		n := *c
		return &n, starlark.UnpackArgs("cwd", args, kw, "dir", &n.cwd)
	},
	"stdin": func(c *command, t *starlark.Thread, args starlark.Tuple, kw []starlark.Tuple) (starlark.Value, error) {
		n := *c
		var s string
		n.stdin = &s
		return &n, starlark.UnpackArgs("stdin", args, kw, "text", &s)
	},
}

func (c *command) AttrNames() []string { return slices.Sorted(maps.Keys(cmdMethods)) }
func (c *command) Attr(name string) (starlark.Value, error) {
	m, ok := cmdMethods[name]
	if !ok {
		return nil, nil
	}
	return starlark.NewBuiltin(name, func(t *starlark.Thread, _ *starlark.Builtin, args starlark.Tuple, kw []starlark.Tuple) (starlark.Value, error) {
		if name != "env" && name != "cwd" && name != "stdin" && name != "save" && len(args)+len(kw) > 0 || name == "env" && len(args) > 0 {
			return nil, fmt.Errorf("%s: unexpected arguments", name)
		}
		v, err := m(c, t, args, kw)
		if err != nil {
			return nil, err
		}
		return v, nil
	}), nil
}

// what $ becomes

type splice []string

func (splice) String() string        { return "splice" }
func (splice) Type() string          { return "splice" }
func (splice) Freeze()               {}
func (splice) Truth() starlark.Bool  { return true }
func (splice) Hash() (uint32, error) { return 0, errors.New("unhashable") }

// scalar: what may stand in a word. True or None in a command line is always a mistake
func scalar(v starlark.Value) (string, error) {
	switch v := v.(type) {
	case starlark.String:
		return string(v), nil
	case starlark.Int:
		return v.String(), nil
	}
	return "", fmt.Errorf("%s in a command: want string or int", v.Type())
}

func bWord(_ *starlark.Thread, _ *starlark.Builtin, args starlark.Tuple, _ []starlark.Tuple) (starlark.Value, error) {
	var b strings.Builder
	for _, a := range args {
		s, err := scalar(a)
		if err != nil {
			return nil, err
		}
		b.WriteString(s)
	}
	return starlark.String(b.String()), nil
}

func bSplice(_ *starlark.Thread, _ *starlark.Builtin, args starlark.Tuple, _ []starlark.Tuple) (starlark.Value, error) {
	if args[0] == starlark.None {
		return splice(nil), nil
	}
	seq, ok := args[0].(starlark.Sequence)
	if !ok {
		s, err := scalar(args[0])
		return splice{s}, err
	}
	if _, ok := seq.(*starlark.Dict); ok {
		return nil, errors.New("dict in a command: want string, int or list")
	}
	var out splice
	for v := range starlark.Elements(seq) {
		s, err := scalar(v)
		if err != nil {
			return nil, err
		}
		out = append(out, s)
	}
	return out, nil
}

func bCmd(_ *starlark.Thread, _ *starlark.Builtin, args starlark.Tuple, _ []starlark.Tuple) (starlark.Value, error) {
	var argv []string
	for _, a := range args {
		if s, ok := a.(splice); ok {
			argv = append(argv, s...)
		} else {
			argv = append(argv, string(a.(starlark.String)))
		}
	}
	if len(argv) == 0 || argv[0] == "" {
		return nil, errors.New("empty command")
	}
	return &command{stages: [][]string{argv}}, nil
}
