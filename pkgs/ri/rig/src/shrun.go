package main

import (
	"bytes"
	"errors"
	"fmt"
	"io"
	"maps"
	"os"
	"os/exec"
	"regexp"
	"slices"
	"strings"
	"sync"
	"sync/atomic"
	"unicode/utf8"

	"go.starlark.net/starlark"
	"go.starlark.net/starlarkstruct"
)

// exitError is a command that failed and whose exit code nobody asked for: it stops the script.
// Each other error (a variable that is not set, fail() in a function) stops it everywhere, also in an
// `if`, and is no exit code
type exitError struct {
	name string
	line int
	cmd  string
	code int
	pipe bool // it wrote into a pipe that nobody reads any more
}

func (e *exitError) Error() string {
	return fmt.Sprintf("%s:%d: %s: exit code %d", e.name, e.line, short(e.cmd, 300), e.code)
}

func short(s string, n int) string {
	if len(s) > n {
		return s[:n] + "…"
	}
	return s
}

// val is one word after its variables have their values. lit: its first character stands in the text,
// so a - there starts an option. A value of a variable never becomes an option
type val struct {
	s   string
	lit bool
}

// module gives the functions that shell text calls as mod.fn_name
type module func(fn string) starlark.Value

// shell runs one script
type shell struct {
	t    *starlark.Thread
	name string // for messages: sh, or the name of the phase
	st   *state
	vars map[string]string // programs do not get them
	args []val             // "$@"
	io   stdio
	mods map[string]module
	echo bool
	last *exitError // the last command that failed
}

// run gives the exit code of the script, as `dash -e` does. err is an *exitError when code is not 0
func (sh *shell) run(text string) (int, error) {
	l, err := parseShell(sh.name, text)
	if err != nil {
		return -1, err
	}
	code, err := sh.list(l, false)
	if e, ok := err.(*exitError); ok {
		return e.code, e
	}
	if err != nil {
		return -1, err
	}
	return sh.lost(code)
}

// lost: a script or a $( ) that ends with the failure of a command that was asked, as in `test -f x && y`
func (sh *shell) lost(code int) (int, error) {
	if code == 0 {
		return 0, nil
	}
	return code, sh.last
}

func (sh *shell) errorf(line int, format string, a ...any) error {
	err := fmt.Errorf(format, a...)
	return &shellError{name: sh.name, line: line, msg: err.Error(), err: errors.Unwrap(err)}
}

// end is the end of a command. asked: the script looks at the exit code, so a failure does not stop it
func (sh *shell) end(line int, cmd string, code int, asked, pipe bool) (int, error) {
	if code == 0 {
		return 0, nil
	}
	sh.last = &exitError{sh.name, line, cmd, code, pipe}
	if asked {
		return code, nil
	}
	return code, sh.last
}

// list: only its last command can be asked. `if cd x; rm y; then` stops when the cd fails, where
// dash goes on
func (sh *shell) list(l *list, asked bool) (code int, err error) {
	for i, a := range l.items {
		if code, err = sh.andOr(a, asked && i == len(l.items)-1); err != nil {
			return code, err
		}
	}
	return code, nil
}

func (sh *shell) andOr(a *andOr, asked bool) (code int, err error) {
	for i, p := range a.pipes {
		if i > 0 && (a.ops[i-1] == "&&") != (code == 0) {
			continue
		}
		if code, err = sh.pipeline(p, asked || i < len(a.pipes)-1); err != nil {
			return code, err
		}
	}
	return code, nil
}

func (sh *shell) pipeline(p *pipeline, asked bool) (code int, err error) {
	if len(p.cmds) == 1 {
		code, err = sh.command(p.cmds[0], asked || p.not)
	} else {
		code, err = sh.pipe(p, asked || p.not)
	}
	if err != nil || !p.not {
		return code, err
	}
	if code != 0 {
		return 0, nil
	}
	return sh.end(p.line, "!", 1, asked, false)
}

// sub is a copy of the shell for a pipe or $( ): what it sets is lost after it
func (sh *shell) sub() *shell {
	s := *sh
	s.st, s.vars, s.args = sh.st.clone(), maps.Clone(sh.vars), slices.Clone(sh.args)
	return &s
}

// pipe: each stage must end well, not only the last one as in dash. When the script asks, it asks the
// last one. A stage that ends because the next one has ended (`yes | head`) is no failure
func (sh *shell) pipe(p *pipeline, asked bool) (int, error) {
	n := len(p.cmds)
	codes, errs := make([]int, n), make([]error, n)
	for _, c := range p.cmds {
		sh.freeze(c)
	}
	var wg sync.WaitGroup
	in := sh.io.in
	var before *atomic.Bool // the flag of the pipe that this stage reads
	for i, c := range p.cmds {
		s := sh.sub()
		s.t = newThread(fork(sh.t))
		s.io.in = in
		var r, w *os.File
		mine, gone := in, before
		if i < n-1 {
			var err error
			if r, w, err = os.Pipe(); err != nil {
				if i > 0 {
					in.f.Close()
				}
				wg.Wait()
				return -1, err
			}
			before = new(atomic.Bool)
			s.io.out, s.io.pipes = w, append(slices.Clone(s.io.pipes), pipeEnd{w, before})
		}
		wg.Go(func() {
			codes[i], errs[i] = s.command(c, asked && i == n-1)
			// a stage is a script of its own: `if x; then false && y; fi` as a stage ends with a failure
			if errs[i] == nil && !(asked && i == n-1) {
				codes[i], errs[i] = s.lost(codes[i])
			}
			if w != nil {
				w.Close()
			}
			if i > 0 {
				gone.Store(true)
				mine.f.Close()
			}
			if s.last != nil && i == n-1 && codes[i] != 0 {
				sh.last = s.last
			}
		})
		in = &input{f: r}
	}
	wg.Wait()
	var stop error
	for i, err := range errs {
		e, isExit := err.(*exitError)
		switch {
		case err == nil, isExit && e.pipe && i < n-1:
		case !isExit:
			return -1, err
		case stop == nil:
			stop = err
			codes[n-1] = e.code
		}
	}
	return codes[n-1], stop
}

// freeze makes the modules that a stage calls safe for threads, as par does
func (sh *shell) freeze(c command) {
	if b := ctxOf(sh.t).build; b != nil {
		b.Freeze()
	}
	walk(&list{items: []*andOr{{pipes: []*pipeline{{cmds: []command{c}}}}}}, func(s *simple) {
		if len(s.words) == 0 {
			return
		}
		name, ok := s.words[0].literal()
		if mod, fn, isCall := sh.isCall(name); ok && isCall {
			if f, ok := sh.mods[mod](fn).(*starlark.Function); ok {
				f.Freeze()
				f.Globals().Freeze()
			}
		}
	})
}

func (sh *shell) command(c command, asked bool) (code int, err error) {
	if s, ok := c.(*simple); ok {
		return sh.simple(s, asked)
	}
	old := sh.io
	done, code, err := sh.redirect(c.redirects())
	defer func() { done(); sh.io = old }()
	if err != nil {
		return -1, err
	}
	if code != 0 {
		return sh.end(c.redirects()[0].line, "redirect", code, asked, false)
	}
	switch c := c.(type) {
	case *ifCmd:
		for i, cond := range c.conds {
			code, err := sh.list(cond, true)
			if err != nil {
				return code, err
			}
			if code == 0 {
				return sh.list(c.bodies[i], asked)
			}
		}
		if c.other != nil {
			return sh.list(c.other, asked)
		}
	case *forCmd:
		vals, err := sh.words(c.words)
		if err != nil {
			return -1, err
		}
		for i, v := range vals {
			if err = sh.assign(c.name, v.s); err != nil {
				return -1, sh.errorf(c.line, "%w", err)
			}
			if code, err = sh.list(c.body, asked && i == len(vals)-1); err != nil {
				return code, err
			}
		}
		return code, nil
	case *caseCmd:
		v, err := sh.one(c.w)
		if err != nil {
			return -1, err
		}
		for i, pats := range c.pats {
			for _, w := range pats {
				p, err := sh.pattern(w)
				if err != nil {
					return -1, err
				}
				if err := p.checkValue(v, false); err != nil {
					return -1, sh.errorf(w.line, "%w", err)
				}
				if p.match(v) {
					return sh.list(c.bodies[i], asked)
				}
			}
		}
	}
	return 0, nil
}

// redirect opens the files and changes sh.io. done closes them
func (sh *shell) redirect(rs []*redir) (done func(), code int, err error) {
	var open []*os.File
	done = func() {
		for _, f := range open {
			f.Close()
		}
	}
	for _, r := range rs {
		var f *os.File
		switch r.op {
		case ">&":
			if f = sh.io.out; r.dup == 2 {
				f = sh.io.err
			}
		case "<<":
			text, err := sh.one(r.w)
			if err != nil {
				return done, -1, err
			}
			pr, pw, err := os.Pipe()
			if err != nil {
				return done, -1, err
			}
			// who does not read all of it closes the pipe, and then the write ends
			go func() { io.WriteString(pw, text); pw.Close() }()
			f = pr
			open = append(open, f)
		default:
			name, err := sh.one(r.w)
			if err != nil {
				return done, -1, err
			}
			if name == "" {
				return done, -1, sh.errorf(r.line, "%s: the name of the file is empty", r.op)
			}
			path := sh.st.abs(name)
			flag := map[string]int{"<": os.O_RDONLY, ">": os.O_WRONLY | os.O_CREATE | os.O_TRUNC, ">>": os.O_WRONLY | os.O_CREATE | os.O_APPEND}[r.op]
			if f, err = os.OpenFile(path, flag, 0o666); err != nil {
				fmt.Fprintf(sh.io.err, "%s:%d: %v\n", sh.name, r.line, err)
				return done, 2, nil
			}
			open = append(open, f)
		}
		switch r.fd {
		case 0:
			sh.io.in = &input{f: f}
		case 1:
			sh.io.out = f
		case 2:
			sh.io.err = f
		}
	}
	return done, 0, nil
}

func (sh *shell) lookup(name string) (string, bool) {
	if name == "PWD" {
		return sh.st.cwd, true
	}
	if v, ok := sh.vars[name]; ok {
		return v, true
	}
	v, ok := sh.st.env[name]
	return v, ok
}

// assign is x=y: export when the environment has x, and a variable of this script when not
func (sh *shell) assign(name, v string) error {
	if _, ok := sh.vars[name]; !ok {
		if _, ok := sh.st.env[name]; ok {
			return sh.st.set(name, v)
		}
	}
	sh.vars[name] = v
	return nil
}

// words gives the words of a command: a glob or "$@" can be more than one
func (sh *shell) words(ws []*word) (out []val, err error) {
	for _, w := range ws {
		if w.multi() {
			out = append(out, sh.args...)
			continue
		}
		p, _, err := sh.expand(w, false)
		if err != nil {
			return nil, err
		}
		lit := false
		if f := w.parts[0]; f.kind == pLit && f.s != "" {
			lit = true
		}
		if !p.active() {
			out = append(out, val{p.String(), lit})
			continue
		}
		if err := p.check(); err != nil {
			return nil, sh.errorf(w.line, "%w", err)
		}
		files, err := p.files(sh.st)
		if err != nil {
			return nil, sh.errorf(w.line, "%w", err)
		}
		if len(files) == 0 {
			return nil, sh.errorf(w.line, "no file matches %s", p)
		}
		for _, f := range files {
			out = append(out, val{f, lit && p[0].b == '-'}) // a file -rf that * found is no option
		}
	}
	return out, nil
}

// one gives a word that is no list of files: a value, the name of a file, the text of a here-document
func (sh *shell) one(w *word) (string, error) {
	p, _, err := sh.expand(w, false)
	return p.String(), err
}

// pattern is a word of case, ${x#y} or ${x%y}
func (sh *shell) pattern(w *word) (pattern, error) {
	p, _, err := sh.expand(w, false)
	if err == nil {
		if e := p.check(); e != nil {
			err = sh.errorf(w.line, "%w", e)
		}
	}
	return p, err
}

// expand gives the value of a word. asked: code is the exit code of its last $( )
func (sh *shell) expand(w *word, asked bool) (out pattern, code int, err error) {
	add := func(s string, sp bool) {
		for i := range len(s) {
			out = append(out, pch{s[i], sp})
		}
	}
	for i, p := range w.parts {
		switch p.kind {
		case pLit:
			add(p.s, !p.quoted)
		case pVar:
			v, ok := sh.lookup(p.s)
			if p.op == '-' && (!ok || v == "") {
				if v, err = sh.one(p.arg); err != nil {
					return nil, -1, err
				}
				ok = true
			}
			if !ok {
				return nil, -1, sh.errorf(w.line, "%s is not set", p.s)
			}
			if p.op == '#' || p.op == '%' {
				pat, err := sh.pattern(p.arg)
				if err != nil {
					return nil, -1, err
				}
				if err := pat.checkValue(v, true); err != nil {
					return nil, -1, sh.errorf(w.line, "%w", err)
				}
				v = cut(v, pat, p.op == '%')
			}
			add(v, false)
		case pSub:
			last := !slices.ContainsFunc(w.parts[i+1:], func(q part) bool { return q.kind == pSub || q.arg != nil })
			s, n, err := sh.capture(p.list, asked && last, w.line)
			if err != nil {
				return nil, -1, err
			}
			add(s, false)
			code = n
		}
	}
	return out, code, nil
}

// cut takes the shortest match of the pattern away
func cut(v string, p pattern, end bool) string {
	for k := 0; k <= len(v); k++ {
		i := k
		if end {
			i = len(v) - k
		}
		switch {
		case i < len(v) && !utf8.RuneStart(v[i]): // inside of a character
		case end && p.match(v[i:]):
			return v[:i]
		case !end && p.match(v[:i]):
			return v[i:]
		}
	}
	return v
}

// capture is $( )
func (sh *shell) capture(l *list, asked bool, line int) (string, int, error) {
	s := sh.sub()
	var code int
	text, err := readAll(func(w *os.File) (err error) {
		s.io.out = w
		code, err = s.list(l, asked)
		return err
	})
	if err == nil && !asked {
		_, err = s.lost(code)
	}
	sh.last = s.last
	if err == nil && strings.ContainsRune(text, 0) {
		err = sh.errorf(line, "a NUL in the output of $( )")
	}
	return strings.TrimRight(text, "\n"), code, err
}

// readAll gives what f writes. A real pipe, so programs and functions write in the same way
func readAll(f func(w *os.File) error) (string, error) {
	r, w, err := os.Pipe()
	if err != nil {
		return "", err
	}
	var text []byte
	var rerr error
	done := make(chan struct{})
	go func() { text, rerr = io.ReadAll(r); r.Close(); close(done) }()
	err = f(w)
	w.Close()
	<-done
	if err == nil {
		err = rerr
	}
	return string(text), err
}

func (sh *shell) simple(c *simple, asked bool) (code int, err error) {
	if len(c.words) == 0 && len(c.redirs) == 0 || c.export {
		return sh.assigns(c, asked)
	}
	args, err := sh.words(c.words)
	if err != nil {
		return -1, err
	}
	old := sh.io
	done, code, err := sh.redirect(c.redirs)
	defer func() { done(); sh.io = old }()
	if err != nil {
		return -1, err
	}
	if len(args) > 0 && (args[0].s == ":" || args[0].s == "set") {
		// the special commands of POSIX: a redirect that fails ends the shell, and x= stays after them
		if code != 0 {
			return -1, sh.errorf(c.line, "a redirect of `%s` failed", args[0].s)
		}
		if len(c.assigns) > 0 {
			return -1, sh.errorf(c.line, "%s= before `%s`: write two lines", c.assigns[0].name, args[0].s)
		}
	}
	if code != 0 {
		return sh.end(c.line, "redirect", code, asked, false)
	}
	if len(args) == 0 {
		if len(c.words) > 0 {
			return -1, sh.errorf(c.line, "\"$@\" is empty: no command")
		}
		return 0, nil
	}
	if args[0].s == "" {
		return -1, sh.errorf(c.line, "the name of the command is empty")
	}
	// x=y command: only for this one
	env := map[string]string{}
	for _, a := range c.assigns {
		if env[a.name], err = sh.one(a.val); err != nil {
			return -1, err
		}
	}
	for n, v := range env {
		old, had := sh.st.env[n]
		if err := sh.st.set(n, v); err != nil {
			return -1, sh.errorf(c.line, "%w", err)
		}
		defer func() {
			if delete(sh.st.env, n); had {
				sh.st.env[n] = old
			}
		}()
	}
	text := quoteAll(args)
	lit, isLit := c.words[0].literal()
	if sh.echo && !quiet[args[0].s] {
		fmt.Fprintf(os.Stderr, "+ %s\n", short(text, 8000))
	}
	pipe := false
	if mod, fn, ok := sh.isCall(lit); isLit && ok {
		code, err = sh.call(mod, fn, args[1:])
	} else if to, ok := sh.dashed(lit); isLit && ok {
		mod, fn, _ := strings.Cut(to, ".")
		if err = fmt.Errorf("the function is %s (a program with this name: `command %s`)", to, lit); sh.mods[mod](fn) == nil {
			err = fmt.Errorf("the module %s has no %s (a program with this name: `command %s`)", mod, fn, lit)
		}
	} else {
		code, pipe, err = sh.exec(args, isLit, false)
	}
	if err != nil {
		if errors.Is(err, errPipe) || isPipeClosed(err) && sh.io.unread() {
			return sh.end(c.line, text, 141, false, true)
		}
		return -1, sh.errorf(c.line, "%s: %w", short(args[0].s, 100), err)
	}
	return sh.end(c.line, text, code, asked, pipe)
}

// assigns runs x=$(a), whose exit code is the one of a, and export
func (sh *shell) assigns(c *simple, asked bool) (int, error) {
	last := 0
	for i, a := range c.assigns {
		v := ""
		if a.val != nil {
			// asked: `x=$(a) || x=b`
			p, code, err := sh.expand(a.val, asked && !c.export && i == len(c.assigns)-1)
			if err != nil {
				return -1, err
			}
			v, last = p.String(), code
		} else {
			s, ok := sh.lookup(a.name)
			if !ok {
				return -1, sh.errorf(c.line, "export: %s is not set", a.name)
			}
			v = s
		}
		var err error
		if c.export {
			delete(sh.vars, a.name)
			err = sh.st.set(a.name, v)
		} else {
			err = sh.assign(a.name, v)
		}
		if err != nil {
			return -1, sh.errorf(c.line, "%w", err)
		}
	}
	return last, nil
}

var quiet = map[string]bool{"echo": true, "printf": true, "test": true, "[": true, "true": true, "false": true, ":": true, "set": true, "pwd": true}

func quoteAll(args []val) string {
	out := make([]string, len(args))
	for i, a := range args {
		if out[i] = a.s; a.s != "[" && a.s != "]" && (a.s == "" || strings.ContainsAny(a.s, " \t\n\r'\"\\$`|*?[]{}#~;&<>()!")) {
			out[i] = "'" + strings.ReplaceAll(a.s, "'", `'\''`) + "'"
		}
	}
	return strings.Join(out, " ")
}

// exec runs a command of rig or a program. direct: after `command`, which finds the program also when
// rig has a command with this name; echo, printf and test are in each shell and stay
func (sh *shell) exec(args []val, lit, direct bool) (code int, pipe bool, err error) {
	name, rest := args[0].s, args[1:]
	switch name {
	case "cd", "set", "export", "command":
		if !lit || direct {
			return -1, false, errors.New("this name must stand in the text, as the first word")
		}
	}
	if slices.Contains(refused, name) {
		return -1, false, errors.New("not in the shell of rig")
	}
	switch name {
	case "cd":
		if len(rest) != 1 || strings.HasPrefix(rest[0].s, "-") {
			return -1, false, errors.New("want one directory, and no options")
		}
		if rest[0].s == "" {
			return -1, false, errors.New("the name of the directory is empty")
		}
		if err := sh.st.chdir(rest[0].s); err != nil {
			fmt.Fprintln(sh.io.err, err)
			return 2, false, nil
		}
		return 0, false, nil
	case "set":
		sh.args = slices.Clone(rest[1:])
		return 0, false, nil
	case "command":
		if len(rest) > 0 && rest[0].s == "-v" {
			if len(rest) != 2 {
				return -1, false, errors.New("want `command -v name`")
			}
			p := rest[1].s
			switch p {
			case "cd", "set", "export", "command":
			default:
				if slices.Contains(refused, p) || slices.Contains(reserved, p) {
					return -1, false, fmt.Errorf("%s is not a program", p)
				}
				if shellBuiltin[p] {
					break
				}
				found, err := sh.st.look(p)
				if err != nil {
					return 127, false, nil
				}
				if !strings.ContainsAny(p, pathSeps) {
					p = found
				}
			}
			_, err = fmt.Fprintln(sh.io.out, p)
			return 0, false, err
		}
		if len(rest) == 0 || strings.HasPrefix(rest[0].s, "-") {
			return -1, false, errors.New("want the name of a command")
		}
		return sh.exec(rest, lit, true)
	}
	if f := commands[name]; f != nil && (!direct || shellBuiltin[name]) {
		code, err = f(sh, rest)
		var u *userError
		if errors.As(err, &u) {
			fmt.Fprintf(sh.io.err, "%s: %v\n", name, u.err)
			return 1, false, nil
		}
		return code, false, err
	}
	return sh.program(args)
}

// dashRe: mod.go-on, with the name of the function as Nix or a person can write it
var dashRe = regexp.MustCompile(`^([A-Za-z_][A-Za-z0-9_-]*)\.([A-Za-z_][A-Za-z0-9_-]*)$`)

// dashed: the name is a call but for a - in it. As a program it would be exit code 127, and an `if` hides that
func (sh *shell) dashed(name string) (string, bool) {
	m := dashRe.FindStringSubmatch(name)
	if m == nil || !strings.Contains(name, "-") {
		return "", false
	}
	mod := strings.ReplaceAll(m[1], "-", "_")
	return mod + "." + strings.ReplaceAll(m[2], "-", "_"), sh.mods[mod] != nil
}

func (sh *shell) program(args []val) (int, bool, error) {
	argv := make([]string, len(args))
	for i, a := range args {
		argv[i] = a.s
	}
	p, err := sh.st.look(argv[0])
	if err != nil {
		fmt.Fprintf(sh.io.err, "%s: %v\n", argv[0], err)
		if errors.Is(err, os.ErrPermission) {
			return 126, false, nil
		}
		return 127, false, nil
	}
	cmd := &exec.Cmd{Path: p, Args: argv, Dir: sh.st.cwd, Env: sh.st.environ(), Stdin: sh.io.in.file(), Stdout: sh.io.out, Stderr: sh.io.err}
	err = cmd.Run()
	var ee *exec.ExitError
	switch {
	case err == nil:
		return 0, false, nil
	case errors.As(err, &ee):
		code, pipe := exitCode(ee)
		return code, pipe && sh.io.unread(), nil
	case isNoFormat(err) && isBinary(p):
		// a program for another cpu or system: the script can ask for that, as in dash
		fmt.Fprintf(sh.io.err, "%s: cannot execute binary file\n", p)
		return 126, false, nil
	case isNoFormat(err):
		return -1, false, fmt.Errorf("%w (a script without #! ?)", err)
	}
	return -1, false, err
}

func isBinary(p string) bool {
	f, err := os.Open(p)
	if err != nil {
		return false
	}
	defer f.Close()
	head := make([]byte, 128)
	n, _ := io.ReadFull(f, head)
	return bytes.IndexByte(head[:n], 0) >= 0
}

// errPipe: a function stopped because nobody reads its output any more
var errPipe = errors.New("nobody reads the output")

var callRe = regexp.MustCompile(`^([A-Za-z_][A-Za-z0-9_]*)\.([A-Za-z_][A-Za-z0-9_]*)$`)

// isCall: the name is mod.fn_name, and this text has the module
func (sh *shell) isCall(name string) (mod, fn string, ok bool) {
	m := callRe.FindStringSubmatch(name)
	if m == nil || sh.mods[m[1]] == nil {
		return "", "", false
	}
	return m[1], m[2], true
}

func (sh *shell) call(mod, fn string, args []val) (int, error) {
	if strings.HasPrefix(fn, "_") {
		return -1, errors.New("a function with _ is only for its own file")
	}
	v := sh.mods[mod](fn)
	if v == nil {
		return -1, fmt.Errorf("the module %s has no %s (a program with this name: `command %s.%s`)", mod, fn, mod, fn)
	}
	f, ok := v.(starlark.Callable)
	if !ok {
		return -1, fmt.Errorf("a %s, and not a function", v.Type())
	}
	c := ctxOf(sh.t)
	var pos starlark.Tuple
	if f, ok := f.(*starlark.Function); ok && f.NumParams() > 0 {
		if n, _ := f.Param(0); n == "c" {
			if c.build == nil {
				return -1, errors.New("it wants the build `c`, and here is no build")
			}
			pos = append(pos, c.build)
		}
	}
	var kw []starlark.Tuple
	flags := true
	for _, a := range args {
		if !flags || !a.lit || !strings.HasPrefix(a.s, "--") {
			pos = append(pos, starlark.String(a.s))
			continue
		}
		if a.s == "--" {
			flags = false
			continue
		}
		name, value, has := strings.Cut(a.s[2:], "=")
		var v starlark.Value = starlark.True
		if has {
			v = starlark.String(value)
		}
		kw = append(kw, starlark.Tuple{starlark.String(strings.ReplaceAll(name, "-", "_")), v})
	}

	if err := recursion(sh.t, f); err != nil {
		return -1, err
	}
	old, cwd, env := *c, sh.st.cwd, maps.Clone(sh.st.env)
	c.st, c.io = sh.st, sh.io
	r, err := starlark.Call(sh.t, f, pos, kw)
	c.st, c.io = old.st, old.io
	sh.st.cwd = cwd
	// what the function set is what the script sees, also when the script has a variable with this name
	for n, v := range sh.st.env {
		if o, had := env[n]; !had || o != v {
			delete(sh.vars, n)
		}
	}
	if err != nil {
		var e *exitError
		if errors.As(err, &e) && e.pipe {
			err = errors.Join(err, errPipe)
		}
		return -1, err
	}
	switch r := r.(type) {
	case starlark.NoneType:
		return 0, nil
	case starlark.Bool:
		if r {
			return 0, nil
		}
		return 1, nil
	case starlark.String:
		_, err = io.WriteString(sh.io.out, string(r)+"\n")
		return 0, err
	case *starlark.List:
		var b strings.Builder
		for e := range starlark.Elements(r) {
			s, ok := starlark.AsString(e)
			if !ok {
				return -1, fmt.Errorf("it gave a list with a %s, want strings", e.Type())
			}
			b.WriteString(s + "\n")
		}
		_, err = io.WriteString(sh.io.out, b.String())
		return 0, err
	}
	return -1, fmt.Errorf("it gave a %s, want a string, a list of strings, a bool or None", r.Type())
}

// moduleOf: the functions of a file, or the fields of the struct that has the name of the file
func moduleOf(name string, get func(string) starlark.Value) module {
	if s, ok := get(name).(*starlarkstruct.Struct); ok {
		get = attrs(s)
	}
	return get
}

func attrs(v starlark.HasAttrs) module {
	return func(n string) starlark.Value {
		if r, err := v.Attr(n); err == nil {
			return r
		}
		return nil
	}
}

func dictModule(d starlark.StringDict) module { return func(n string) starlark.Value { return d[n] } }

// scalar: what can be one word. None in a command line is always a mistake
func scalar(v starlark.Value) (string, error) {
	switch v := v.(type) {
	case starlark.String:
		if strings.ContainsRune(string(v), 0) {
			return "", errors.New("a NUL in a string")
		}
		return string(v), nil
	case starlark.Int:
		return v.String(), nil
	case starlark.Bool:
		return strings.ToLower(v.String()), nil
	case *starlark.List, starlark.Tuple:
		return "", fmt.Errorf("a %s is no word: give its elements as arguments, sh(text, *list), and write \"$@\" in the text", v.Type())
	}
	return "", fmt.Errorf("%s: want string, int or bool", v.Type())
}

// newShell is the shell of sh(text, *args, **vars). It works on a copy of the state
func newShell(t *starlark.Thread, b *starlark.Builtin, args starlark.Tuple, kw []starlark.Tuple) (*shell, string, error) {
	if len(args) == 0 {
		return nil, "", errors.New("want the text of the script")
	}
	text, ok := starlark.AsString(args[0])
	if !ok {
		return nil, "", fmt.Errorf("the text of the script is %s, want string", args[0].Type())
	}
	c := ctxOf(t)
	sh := &shell{t: t, name: b.Name(), st: c.st.clone(), vars: map[string]string{}, io: c.io, mods: map[string]module{}}
	for i, a := range args[1:] {
		s, err := scalar(a)
		if err != nil {
			return nil, "", fmt.Errorf("argument %d: %w", i+1, err)
		}
		sh.args = append(sh.args, val{s, true})
	}
	for _, k := range kw {
		n := string(k[0].(starlark.String))
		if n == "PWD" || slices.Contains(ofDash, n) {
			return nil, "", fmt.Errorf("%s cannot be set", n)
		}
		s, err := scalar(k[1])
		if err != nil {
			return nil, "", fmt.Errorf("%s: %w", n, err)
		}
		sh.vars[n] = s
	}
	if f := callerOf(t); f != nil && c.ld != nil {
		sh.mods = c.ld.modulesOf(f)
	}
	return sh, text, nil
}

// sh: echo, run, fail when it fails
func bSh(t *starlark.Thread, b *starlark.Builtin, args starlark.Tuple, kw []starlark.Tuple) (starlark.Value, error) {
	sh, text, err := newShell(t, b, args, kw)
	if err != nil {
		return nil, err
	}
	sh.echo = true
	_, err = sh.run(text)
	return none, err
}

// sh_out: the output without the line ends at its end, as $( )
func bShOut(t *starlark.Thread, b *starlark.Builtin, args starlark.Tuple, kw []starlark.Tuple) (starlark.Value, error) {
	sh, text, err := newShell(t, b, args, kw)
	if err != nil {
		return nil, err
	}
	out, err := readAll(func(w *os.File) error {
		sh.io.out = w
		_, err := sh.run(text)
		return err
	})
	return starlark.String(strings.TrimRight(out, "\n")), err
}

// quit is a command that failed: an answer for sh_ok and sh_result. Each other error stays one
func quit(err error) bool { _, ok := err.(*exitError); return ok }

func bShOk(t *starlark.Thread, b *starlark.Builtin, args starlark.Tuple, kw []starlark.Tuple) (starlark.Value, error) {
	sh, text, err := newShell(t, b, args, kw)
	if err != nil {
		return nil, err
	}
	null, err := os.OpenFile(os.DevNull, os.O_WRONLY, 0)
	if err != nil {
		return nil, err
	}
	defer null.Close()
	sh.io.out, sh.io.err = null, null
	_, err = sh.run(text)
	if err != nil && !quit(err) {
		return nil, err
	}
	return starlark.Bool(err == nil), nil
}

func bShResult(t *starlark.Thread, b *starlark.Builtin, args starlark.Tuple, kw []starlark.Tuple) (starlark.Value, error) {
	sh, text, err := newShell(t, b, args, kw)
	if err != nil {
		return nil, err
	}
	var code int
	var out string
	serr, err := readAll(func(e *os.File) (err error) {
		sh.io.err = e
		out, err = readAll(func(o *os.File) (err error) {
			sh.io.out = o
			code, err = sh.run(text)
			return err
		})
		return err
	})
	if err != nil && !quit(err) {
		return nil, err
	}
	return starlarkstruct.FromStringDict(starlarkstruct.Default, starlark.StringDict{
		"code": starlark.MakeInt(code), "out": starlark.String(out), "err": starlark.String(serr),
	}), nil
}

// sh_phase(name, text, modules = {name: module}, vars = {name: value}) runs an inline phase, for
// main.star. It is sh with other rules for the state: the environment stays, and the directory ends
// with the phase. vars are $src, $build, $njobs…: programs do not get them. $out is in the environment
func bShPhase(t *starlark.Thread, b *starlark.Builtin, args starlark.Tuple, kw []starlark.Tuple) (starlark.Value, error) {
	var name, text string
	mods, vars := &starlark.Dict{}, &starlark.Dict{}
	if err := starlark.UnpackArgs(b.Name(), args, kw, "name", &name, "text", &text, "modules?", &mods, "vars?", &vars); err != nil {
		return nil, err
	}
	if _, err := changing(t); err != nil {
		return nil, fmt.Errorf("sh_phase: %w", err)
	}
	c := ctxOf(t)
	sh := &shell{t: t, name: name, st: c.st, vars: map[string]string{}, io: c.io, mods: map[string]module{}, echo: true}
	for _, kv := range vars.Items() {
		n, ok := starlark.AsString(kv[0])
		if !ok || !identRe.MatchString(n) {
			return nil, fmt.Errorf("vars: %s is no name", kv[0])
		}
		s, err := scalar(kv[1])
		if err != nil {
			return nil, fmt.Errorf("%s: %w", n, err)
		}
		if _, ok := c.st.env[n]; ok {
			return nil, fmt.Errorf("the environment has %s too, so programs would get it: unsetenv it first", n)
		}
		sh.vars[n] = s
	}
	for _, kv := range mods.Items() {
		n, _ := starlark.AsString(kv[0])
		m, ok := kv[1].(starlark.HasAttrs)
		if !ok || !identRe.MatchString(n) {
			return nil, fmt.Errorf("modules: want name: struct, got %s: %s", kv[0], kv[1].Type())
		}
		sh.mods[n] = moduleOf(n, attrs(m))
	}
	cwd := c.st.cwd
	defer func() { c.st.cwd = cwd }()
	_, err := sh.run(text)
	return none, err
}
