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
	"syscall"
	"time"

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
	s    string
	lit  bool
	name bool // of a function call: no option, also with a - at its start
}

// value is what a variable has: one word, or a list of words
type value struct {
	s      string
	items  []val
	isList bool
}

// module gives the functions that shell text calls as mod.fn_name
type module func(fn string) starlark.Value

// shell runs one script
type shell struct {
	t    *starlark.Thread
	name string // for messages: sh, or the name of the phase
	text string
	one  bool // the text is of Starlark: one command or one pipe
	st   *state
	vars map[string]value // programs do not get them
	io   stdio
	mods map[string]module            // the functions mod.fn_name
	fns  map[string]starlark.Callable // those with a plain name: only in sh(), a phase has no file around it
	echo bool
	last *exitError // the last command that failed
}

// run gives the exit code of the script, as `dash -e` does. err is an *exitError when code is not 0
func (sh *shell) run(text string) (int, error) {
	l, err := parseShell(sh.name, text)
	if err != nil {
		return -1, err
	}
	sh.text = text
	if sh.one {
		if err := onePipe(sh.name, text, l); err != nil {
			return -1, err
		}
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

// errorf marks what stands from pos to end
func (sh *shell) errorf(pos, end int, format string, a ...any) error {
	err := fmt.Errorf(format, a...)
	return &shellError{name: sh.name, text: sh.text, pos: pos, end: end, msg: err.Error(), err: errors.Unwrap(err)}
}

func (sh *shell) wordErr(w *word, format string, a ...any) error {
	return sh.errorf(w.pos, w.end, format, a...)
}

// onePipe: Starlark has its own order of commands, if and for, so there is one way to write each
func onePipe(name, text string, l *list) error {
	fail := func(pos int, msg string) error {
		return &shellError{name: name, text: text, pos: pos, end: pos + 1, msg: msg}
	}
	if len(l.items) == 0 {
		return fail(0, "no command")
	}
	if len(l.items) > 1 {
		return fail(l.items[1].pipes[0].pos, "a second command: write a second sh()")
	}
	if a := l.items[0]; len(a.ops) > 0 {
		return fail(a.pipes[1].pos, "after "+a.ops[0]+" stands a second command: use sh_ok() with the `if`, `and` and `or` of Starlark")
	}
	p := l.items[0].pipes[0]
	if p.not {
		return fail(p.pos, "!: write `not sh_ok()`")
	}
	for _, c := range p.cmds {
		s, ok := c.(*simple)
		if !ok {
			return fail(p.pos, "`if`, `for` and `case` stand in Starlark, and sh() has one command or one pipe")
		}
		if len(s.words) == 0 {
			return fail(s.pos, "no command: Starlark has the variables")
		}
		switch n, _ := s.words[0].literal(); n {
		case "cd":
			return fail(s.pos, "`cd` ends with the text: write cd(), and scoped() for a part of a script")
		case "export":
			return fail(s.pos, "`export` ends with the text: write setenv(), or NAME=value before the command")
		}
		var sub *word
		walkCommand(s, func(w *word) {
			if slices.ContainsFunc(w.parts, func(p part) bool { return p.kind == pSub }) {
				sub = w
			}
		})
		if sub != nil {
			return fail(sub.pos, "$( ) is a second command: write x = sh_out() before it, and $x here")
		}
	}
	return nil
}

// end is the end of a command. asked: the script looks at the exit code, so a failure does not stop it
func (sh *shell) end(pos int, cmd string, code int, asked, pipe bool) (int, error) {
	if code == 0 {
		return 0, nil
	}
	sh.last = &exitError{sh.name, lineAt(sh.text, pos), cmd, code, pipe}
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
	return sh.end(p.pos, "!", 1, asked, false)
}

// sub is a copy of the shell for a pipe or $( ): what it sets is lost after it
func (sh *shell) sub() *shell {
	s := *sh
	s.st, s.vars = sh.st.clone(), maps.Clone(sh.vars)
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
		name, _ := s.words[0].literal()
		if f, _ := sh.function(name); f != nil {
			f.Freeze()
			if f, ok := f.(*starlark.Function); ok {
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
		return sh.end(c.redirects()[0].pos, "redirect", code, asked, false)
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
		if w := c.words; len(w) == 1 && w[0].alone() != "" && !sh.isList(w[0].alone()) {
			return -1, sh.wordErr(w[0], "%s is one word, so this `for` runs one time: use a list, as in for x in (a b)", w[0].alone())
		}
		for i, v := range vals {
			if err = sh.assign(c.name, value{s: v.s}); err != nil {
				return -1, sh.wordErr(c.words[0], "%w", err)
			}
			if code, err = sh.list(c.body, asked && i == len(vals)-1); err != nil {
				return code, err
			}
		}
		return code, nil
	case *caseCmd:
		v, err := sh.oneWord(c.w)
		if err != nil {
			return -1, err
		}
		for i, pats := range c.pats {
			for _, w := range pats {
				p, err := sh.pattern(w)
				if err != nil {
					return -1, err
				}
				if err := p.checkValue(v); err != nil {
					return -1, sh.wordErr(w, "%w", err)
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
		default:
			name, err := sh.oneWord(r.w)
			if err != nil {
				return done, -1, err
			}
			if name == "" {
				return done, -1, sh.wordErr(r.w, "%s: the name of the file is empty", r.op)
			}
			path := sh.st.abs(name)
			flag := map[string]int{"<": os.O_RDONLY, ">": os.O_WRONLY | os.O_CREATE | os.O_TRUNC, ">>": os.O_WRONLY | os.O_CREATE | os.O_APPEND}[r.op]
			if f, err = os.OpenFile(path, flag, 0o666); err != nil {
				fmt.Fprintf(sh.io.err, "%s:%d: %v\n", sh.name, lineAt(sh.text, r.pos), err)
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

func (sh *shell) lookup(name string) (value, bool) {
	if name == "PWD" {
		return value{s: sh.st.cwd}, true
	}
	if v, ok := sh.vars[name]; ok {
		return v, true
	}
	v, ok := sh.st.env[name]
	return value{s: v}, ok
}

func (sh *shell) isList(name string) bool {
	v, _ := sh.lookup(name)
	return v.isList
}

// unset: the error of a variable without a value. $lib_dir can be a name with text after it
func (sh *shell) unset(w *word, name string) error {
	for i := len(name) - 1; i > 0; i-- {
		if _, ok := sh.lookup(name[:i]); ok {
			return sh.wordErr(w, "%s is not set. When you want $%s and the text %s, write \"$%s\"%s", name, name[:i], name[i:], name[:i], name[i:])
		}
	}
	if name == cwdArg && sh.one {
		return sh.wordErr(w, "%s", noCwd)
	}
	return sh.wordErr(w, "%s is not set", name)
}

// assign is x=y: export when the environment has x, and a variable of this script when not
func (sh *shell) assign(name string, v value) error {
	if _, ok := sh.vars[name]; !ok {
		if _, ok := sh.st.env[name]; ok {
			if v.isList {
				return fmt.Errorf("the environment has %s, and its values are one text: use another name for the list", name)
			}
			return sh.st.set(name, v.s)
		}
	}
	sh.vars[name] = v
	return nil
}

// words gives the words of a command: a glob or a list can be more than one, or none
func (sh *shell) words(ws []*word) (out []val, err error) {
	for _, w := range ws {
		if n := w.alone(); n != "" && sh.isList(n) {
			v, _ := sh.lookup(n)
			out = append(out, v.items...)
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
			out = append(out, val{s: p.String(), lit: lit})
			continue
		}
		if err := p.check(); err != nil {
			return nil, sh.wordErr(w, "%w", err)
		}
		files, err := p.files(sh.st)
		if err != nil {
			return nil, sh.wordErr(w, "%w", err)
		}
		if len(files) == 0 {
			return nil, sh.wordErr(w, "no file matches %s", p)
		}
		for _, f := range files {
			out = append(out, val{s: f, lit: lit && p[0].b == '-'}) // a file -rf that * found is no option
		}
	}
	return out, nil
}

// oneWord gives a word that is no list of files: a value, or the name of a file
func (sh *shell) oneWord(w *word) (string, error) {
	p, _, err := sh.expand(w, false)
	return p.String(), err
}

// pattern is a word of case
func (sh *shell) pattern(w *word) (pattern, error) {
	p, _, err := sh.expand(w, false)
	if err == nil {
		if e := p.check(); e != nil {
			err = sh.wordErr(w, "%w", e)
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
			switch {
			case !ok:
				return nil, -1, sh.unset(w, p.s)
			case v.isList && len(w.parts) == 1 && p.quoted:
				return nil, -1, sh.wordErr(w, "%s is a list, and each item is a word: write $%s without quotes", p.s, p.s)
			case v.isList && len(w.parts) == 1:
				return nil, -1, sh.wordErr(w, "%s is a list, and here stands one word", p.s)
			case v.isList:
				return nil, -1, sh.wordErr(w, "%s is a list, so it stands alone: write $%s with spaces around it", p.s, p.s)
			}
			add(v.s, false)
		case pSub:
			last := !slices.ContainsFunc(w.parts[i+1:], func(q part) bool { return q.kind == pSub })
			s, n, err := sh.capture(p.list, asked && last, w)
			if err != nil {
				return nil, -1, err
			}
			add(s, false)
			code = n
		}
	}
	return out, code, nil
}

// capture is $( )
func (sh *shell) capture(l *list, asked bool, w *word) (string, int, error) {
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
		err = sh.wordErr(w, "a NUL in the output of $( )")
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
	if len(args) > 0 && args[0].s == ":" {
		// a special command of POSIX: a redirect that fails ends the shell, and x= stays after it
		if code != 0 {
			return -1, sh.errorf(c.pos, c.pos+1, "a redirect of `:` failed")
		}
		if len(c.assigns) > 0 {
			return -1, sh.errorf(c.pos, c.pos+1, "%s= before `:`: write two lines", c.assigns[0].name)
		}
	}
	if code != 0 {
		return sh.end(c.pos, "redirect", code, asked, false)
	}
	if len(args) == 0 {
		if len(c.words) > 0 {
			return -1, sh.wordErr(c.words[0], "the list is empty: no command")
		}
		return 0, nil
	}
	if args[0].s == "" {
		return -1, sh.wordErr(c.words[0], "the name of the command is empty")
	}
	// x=y command: only for this one
	env := map[string]string{}
	for _, a := range c.assigns {
		if n := a.val.alone(); n != "" && sh.isList(n) {
			return -1, sh.wordErr(a.val, "%s", listAsOne(a.name, n, true))
		}
		if env[a.name], err = sh.oneWord(a.val); err != nil {
			return -1, err
		}
	}
	for n, v := range env {
		old, had := sh.st.env[n]
		if err := sh.st.set(n, v); err != nil {
			return -1, sh.errorf(c.pos, c.pos+len(n), "%w", err)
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
	f, err := sh.function(lit)
	switch {
	case err != nil:
	case f != nil:
		code, err = sh.call(lit, f, args[1:])
	default:
		if code, pipe, err = sh.exec(args, isLit, false); code == 127 && sh.one {
			err = sh.missed(lit)
		}
	}
	if err != nil {
		if errors.Is(err, errPipe) || isPipeClosed(err) && sh.io.unread() {
			return sh.end(c.pos, text, 141, false, true)
		}
		return -1, sh.wordErr(c.words[0], "%s: %w", short(args[0].s, 100), err)
	}
	return sh.end(c.pos, text, code, asked, pipe)
}

func listAsOne(name, list string, export bool) string {
	if export {
		return fmt.Sprintf("%s is a list, and the environment has one text for a name: write %s=$(echo $%s)", list, name, list)
	}
	return fmt.Sprintf("%s is a list, and %s=word is one word: write %s=($%s)", list, name, name, list)
}

// assigns runs x=$(a), whose exit code is the one of a, and export
func (sh *shell) assigns(c *simple, asked bool) (int, error) {
	last := 0
	for i, a := range c.assigns {
		var v value
		switch {
		case a.isList:
			ws, err := sh.words(a.items)
			if err != nil {
				return -1, err
			}
			v.isList = true
			if a.runs() {
				last = 0
			}
			v.items = ws
		case a.val != nil:
			if n := a.val.alone(); n != "" && sh.isList(n) {
				return -1, sh.wordErr(a.val, "%s", listAsOne(a.name, n, c.export))
			}
			// asked: `x=$(a) || x=b`
			p, code, err := sh.expand(a.val, asked && !c.export && !slices.ContainsFunc(c.assigns[i+1:], assign.runs))
			if err != nil {
				return -1, err
			}
			if v.s = p.String(); a.runs() {
				last = code
			}
		default:
			var ok bool
			if v, ok = sh.lookup(a.name); !ok || v.isList {
				return -1, sh.errorf(a.pos, a.pos+len(a.name), "export: %s is %s", a.name, map[bool]string{true: "a list, and the environment has only one text for a name", false: "not set"}[ok])
			}
		}
		var err error
		if c.export {
			delete(sh.vars, a.name)
			err = sh.st.set(a.name, v.s)
		} else {
			err = sh.assign(a.name, v)
		}
		if err != nil {
			return -1, sh.errorf(a.pos, a.pos+len(a.name), "%w", err)
		}
	}
	return last, nil
}

var quiet = map[string]bool{"echo": true, "printf": true, "test": true, "[": true, "true": true, "false": true, ":": true, "pwd": true, "dirname": true, "basename": true}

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
	case "cd", "export", "command":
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
	case "command":
		if len(rest) > 0 && rest[0].s == "-v" {
			if len(rest) != 2 {
				return -1, false, errors.New("want `command -v name`")
			}
			p := rest[1].s
			switch p {
			case "cd", "export", "command":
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
	// a process that another thread starts has the files open that this one writes, until its exec: the
	// file of a new program can be busy for a moment (golang.org/issue/22315)
	for wait := time.Millisecond; ; wait *= 2 {
		cmd := &exec.Cmd{Path: p, Args: argv, Dir: sh.st.cwd, Env: sh.st.environ(), Stdin: sh.io.in.file(), Stdout: sh.io.out, Stderr: sh.io.err}
		err = cmd.Run()
		if !errors.Is(err, syscall.ETXTBSY) || wait > time.Second {
			break
		}
		time.Sleep(wait)
	}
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

// missed: there is no such program, but the file has a function or a struct with this name. sh_ok must not hide it
func (sh *shell) missed(name string) error {
	c, f := ctxOf(sh.t), callerOf(sh.t)
	if f == nil || c.ld == nil {
		return nil
	}
	right := strings.ReplaceAll(name, "-", "_")
	mod, _, dotted := strings.Cut(right, ".")
	switch c.ld.tops[f.Position().Filename()][mod] {
	case byDef:
		if dotted {
			return nil
		}
	case byLoad:
	case byValue:
		if _, ok := f.Globals()[mod].(*starlarkstruct.Struct); ok && dotted {
			return fmt.Errorf("no program, and %s is made in this file: write the name of the function", mod)
		}
		return nil
	default:
		return nil
	}
	if right != name {
		return fmt.Errorf("no program, but the file has %s", right)
	}
	return fmt.Errorf("no program, and the text cannot reach %s of the file: it must stand in the call, and no parameter can have the name", mod)
}

// callRe also has mod.go-on: as a program it would be exit code 127, and an `if` hides that
var callRe = regexp.MustCompile(`^([A-Za-z_][A-Za-z0-9_-]*)\.([A-Za-z_][A-Za-z0-9_-]*)$`)

// function gives the Starlark function that has the name of a command. nil: it is a program or a command of rig
func (sh *shell) function(name string) (starlark.Callable, error) {
	if f := sh.fns[name]; f != nil {
		return f, nil
	}
	m := callRe.FindStringSubmatch(name)
	if m == nil {
		return nil, nil
	}
	mod, fn := strings.ReplaceAll(m[1], "-", "_"), strings.ReplaceAll(m[2], "-", "_")
	if sh.mods[mod] == nil {
		return nil, nil
	}
	v := sh.mods[mod](fn)
	switch f, ok := v.(starlark.Callable); {
	case strings.HasPrefix(fn, "_"):
		return nil, errors.New("a function with _ is only for its own file")
	case v == nil:
		return nil, fmt.Errorf("the module %s has no %s (a program with this name: `command %s`)", mod, fn, name)
	case name != mod+"."+fn:
		return nil, fmt.Errorf("the function is %s.%s (a program with this name: `command %s`)", mod, fn, name)
	case !ok:
		return nil, fmt.Errorf("a %s, and not a function", v.Type())
	default:
		return f, nil
	}
}

func (sh *shell) call(name string, f starlark.Callable, args []val) (int, error) {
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
		return -1, fmt.Errorf("%w (a program with this name: `command %s`)", err, name)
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
	}
	return "", fmt.Errorf("a %s, want string, int, bool, or a list of them", v.Type())
}

// valueOf: what a variable of shell text can be
func valueOf(name string, v starlark.Value) (value, error) {
	switch v.(type) {
	case *starlark.List, starlark.Tuple:
	default:
		s, err := scalar(v)
		if err != nil {
			err = fmt.Errorf("$%s is %w", name, err)
		}
		return value{s: s}, err
	}
	out := value{isList: true}
	for e := range starlark.Elements(v.(starlark.Iterable)) {
		s, err := scalar(e)
		if err != nil {
			return value{}, fmt.Errorf("$%s, item %d, is %w", name, len(out.items), err)
		}
		out.items = append(out.items, val{s: s, lit: true}) // a list of flags is why lists are there
	}
	return out, nil
}

// newShell is the shell of sh(text, name = value). It works on a copy of the state
func newShell(t *starlark.Thread, b *starlark.Builtin, args starlark.Tuple, kw []starlark.Tuple) (*shell, string, error) {
	if len(args) == 0 {
		return nil, "", errors.New("want the text of the script")
	}
	text, ok := starlark.AsString(args[0])
	if !ok {
		return nil, "", fmt.Errorf("the text of the script is %s, want string", args[0].Type())
	}
	if len(args) > 1 {
		return nil, "", errors.New("only the text has no name: write name = value, and $name in the text. A list gives one word for each item")
	}
	c := ctxOf(t)
	sh := &shell{t: t, name: b.Name(), one: true, st: c.st.clone(), vars: map[string]value{}, io: c.io, mods: map[string]module{}, fns: map[string]starlark.Callable{}}
	for _, k := range kw {
		n := string(k[0].(starlark.String))
		if n, ok := strings.CutPrefix(n, commandMark); ok {
			switch v := k[1].(type) {
			case *starlarkstruct.Struct:
				sh.mods[n] = attrs(v)
			case starlark.Callable:
				sh.fns[n] = v
			}
			continue
		}
		if n == cwdArg {
			dir, ok := starlark.AsString(k[1])
			if !ok {
				return nil, "", fmt.Errorf("cwd is a %s, want string", k[1].Type())
			}
			if err := sh.st.chdir(dir); err != nil {
				return nil, "", fmt.Errorf("cwd: %w", err)
			}
			continue
		}
		if n == "PWD" || slices.Contains(ofDash, n) {
			return nil, "", fmt.Errorf("%s cannot be set", n)
		}
		v, err := valueOf(n, k[1])
		if err != nil {
			return nil, "", err
		}
		sh.vars[n] = v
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
	sh := &shell{t: t, name: name, st: c.st, vars: map[string]value{}, io: c.io, mods: map[string]module{}, echo: true}
	for _, kv := range vars.Items() {
		n, ok := starlark.AsString(kv[0])
		if !ok || !identRe.MatchString(n) {
			return nil, fmt.Errorf("vars: %s is no name", kv[0])
		}
		v, err := valueOf(n, kv[1])
		if err != nil {
			return nil, err
		}
		if _, ok := c.st.env[n]; ok {
			return nil, fmt.Errorf("the environment has %s too, so programs would get it: unsetenv it first", n)
		}
		sh.vars[n] = v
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
