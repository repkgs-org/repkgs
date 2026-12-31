package main

import (
	"fmt"
	"regexp"
	"slices"
	"strings"
	"unicode/utf8"
)

// The command language of rig, for shell text in Nix and for sh() in Starlark. This file turns the text
// into a tree. What the language does not have is an error here, so that no script runs half of the way.

type partKind int

const (
	pLit partKind = iota // s; quoted says if * ? [ are plain characters
	pVar                 // $s
	pSub                 // $(list)
)

type part struct {
	kind   partKind
	s      string
	quoted bool
	list   *list
}

// word stands in the text from pos to end
type word struct {
	parts    []part
	pos, end int
}

type assign struct {
	name   string
	val    *word // nil: `export name`, or a list
	items  []*word
	isList bool
	pos    int
}

// runs: it has a $( ), whose exit code counts
func (a assign) runs() bool {
	return slices.ContainsFunc(append([]*word{a.val}, a.items...), func(w *word) bool {
		return w != nil && slices.ContainsFunc(w.parts, func(p part) bool { return p.kind == pSub })
	})
}

type redir struct {
	fd  int
	op  string // < > >> >&
	dup int    // of >&
	w   *word
	pos int
}

type list struct{ items []*andOr }

type andOr struct {
	pipes []*pipeline
	ops   []string // && or ||, one less than pipes
}

type pipeline struct {
	not  bool
	cmds []command
	pos  int
}

type command interface{ redirects() []*redir }

type simple struct {
	assigns []assign
	export  bool // the assigns are the arguments of export
	words   []*word
	redirs  []*redir
	pos     int
}

type ifCmd struct {
	conds, bodies []*list
	other         *list
	redirs        []*redir
}

type forCmd struct {
	name   string
	words  []*word
	body   *list
	redirs []*redir
}

type caseCmd struct {
	w      *word
	pats   [][]*word
	bodies []*list
	redirs []*redir
}

func (c *simple) redirects() []*redir  { return c.redirs }
func (c *ifCmd) redirects() []*redir   { return c.redirs }
func (c *forCmd) redirects() []*redir  { return c.redirs }
func (c *caseCmd) redirects() []*redir { return c.redirs }

// literal: the text of a word without variables, for names of commands
func (w *word) literal() (string, bool) {
	var b strings.Builder
	for _, p := range w.parts {
		if p.kind != pLit {
			return "", false
		}
		b.WriteString(p.s)
	}
	return b.String(), true
}

// alone: the word is only $x, so it can be a list
func (w *word) alone() string {
	if len(w.parts) == 1 && w.parts[0].kind == pVar && !w.parts[0].quoted {
		return w.parts[0].s
	}
	return ""
}

// shellError shows the line with a mark below the place, when it knows the text
type shellError struct {
	name, text string
	pos, end   int
	msg        string
	err        error
}

func (e *shellError) Error() string {
	return fmt.Sprintf("%s:%d: %s%s", e.name, lineAt(e.text, e.pos), e.msg, markAt(e.text, e.pos, e.end))
}
func (e *shellError) Unwrap() error { return e.err }

func lineAt(s string, pos int) int { return 1 + strings.Count(s[:min(pos, len(s))], "\n") }

// markAt gives the line of pos and a line with ^ below pos to end
func markAt(s string, pos, end int) string {
	pos = min(pos, len(s))
	from := strings.LastIndexByte(s[:pos], '\n') + 1
	line, _, _ := strings.Cut(s[from:], "\n")
	if strings.TrimSpace(line) == "" {
		return ""
	}
	for from < pos && (s[from] == ' ' || s[from] == '\t') {
		from, line = from+1, line[1:]
	}
	const before, width = 60, 100
	cut := ""
	if n := pos - from; n > before {
		k := n - before
		for !utf8.RuneStart(line[k]) {
			k++
		}
		from, line, cut = from+k, line[k:], "…"
	}
	at := pos - from
	n := min(max(end-pos, 1), max(len(line)-at, 1))
	mark := strings.Repeat("^", max(utf8.RuneCountInString((line + " ")[at:at+n]), 1))
	pad := strings.Map(func(r rune) rune {
		if r == '\t' {
			return r
		}
		return ' '
	}, cut+line[:at])
	return "\n    " + short(cut+strings.TrimRight(line, " \t"), max(width, at+n)) + "\n    " + pad + mark
}

type parser struct {
	name, s string
	i       int
	// each pair of quotes, for rig check
	quotes [][2]int
}

type parseFail struct{ err *shellError }

// fail marks the word at the parser
func (p *parser) fail(format string, a ...any) { p.failAt(p.i, format, a...) }

// failAt marks what stands from pos to the parser
func (p *parser) failAt(pos int, format string, a ...any) {
	end := p.i
	if end <= pos {
		for end = pos + 1; end < len(p.s) && strings.IndexByte(meta, p.s[pos]) < 0 && !strings.ContainsRune(meta, rune(p.s[end])); {
			end++
		}
	}
	panic(parseFail{&shellError{name: p.name, text: p.s, pos: pos, end: end, msg: fmt.Sprintf(format, a...)}})
}

func parseShell(name, text string) (*list, error) {
	p := &parser{name: name, s: text}
	return p.parse()
}

func (p *parser) parse() (l *list, err error) {
	defer func() {
		if r := recover(); r != nil {
			f, ok := r.(parseFail)
			if !ok {
				panic(r)
			}
			err = f.err
		}
	}()
	if i := strings.IndexByte(p.s, 0); i >= 0 {
		p.failAt(i, "a NUL in the text")
	}
	l = p.list()
	if p.i < len(p.s) {
		p.unexpected()
	}
	return l, nil
}

func (p *parser) at(s string) bool { return strings.HasPrefix(p.s[p.i:], s) }
func (p *parser) peek() byte {
	if p.i < len(p.s) {
		return p.s[p.i]
	}
	return 0
}

// ends: a word ends here
func (p *parser) ends() bool { return p.i >= len(p.s) || strings.IndexByte(meta, p.s[p.i]) >= 0 }

func (p *parser) unexpected() {
	if w := p.reserved(); w != "" {
		p.fail("unexpected %q", w)
	}
	switch c := p.peek(); c {
	case 0:
		p.fail("the text ends too early")
	case '\n':
		p.fail("unexpected end of the line")
	case '&':
		p.fail("& (a job in the background) is not in the shell of rig")
	case '(':
		if p.i > 0 && strings.IndexByte(meta, p.s[p.i-1]) < 0 {
			p.fail("( stands inside of a word: a space goes before a list, and the shell of rig has no functions")
		}
		p.fail("( ) is a list of words after a command or a name=, and no subshell: `cd` ends with the phase, or use a function in a .star file")
	default:
		p.fail("unexpected %q", string(c))
	}
}

// skip goes over blanks and comments
func (p *parser) skip() {
	for p.i < len(p.s) {
		switch {
		case p.peek() == ' ' || p.peek() == '\t':
			p.i++
		case p.at("\\\n"):
			p.fail("a \\ at the end of a line: put the words in ( ), which can have many lines and comments")
		case p.peek() == '#':
			for p.i < len(p.s) && p.peek() != '\n' {
				p.i++
			}
		default:
			return
		}
	}
}

func (p *parser) newlines() {
	for p.skip(); p.peek() == '\n'; p.skip() {
		p.i++
	}
}

const meta = " \t\n;&|<>()"

// reserved gives the reserved word that starts here
func (p *parser) reserved() string {
	j := p.i
	for j < len(p.s) && !strings.ContainsRune(meta, rune(p.s[j])) {
		j++
	}
	if w := p.s[p.i:j]; slices.Contains(reserved, w) {
		return w
	}
	return ""
}

var reserved = strings.Fields("if then elif else fi for do done case esac while until { } !")

func (p *parser) take(w string) {
	p.newlines()
	if p.reserved() != w {
		if p.i >= len(p.s) {
			p.fail("the text ends before %q", w)
		}
		p.fail("want %q", w)
	}
	p.i += len(w)
}

// list reads commands up to a reserved word that starts none, a `)`, a `;;` or the end
func (p *parser) list() *list {
	l := &list{}
	for {
		p.newlines()
		switch p.reserved() {
		case "then", "elif", "else", "fi", "do", "done", "esac":
			return l
		}
		if p.i >= len(p.s) || p.peek() == ')' || p.at(";;") {
			return l
		}
		l.items = append(l.items, p.andOr())
		p.skip()
		switch {
		case p.at(";;"):
			return l
		case p.peek() == ';':
			p.i++
		case p.peek() != '\n' && p.peek() != ')' && p.i < len(p.s):
			p.unexpected()
		}
	}
}

// some is a list that must not be empty
func (p *parser) some() *list {
	l := p.list()
	if len(l.items) == 0 {
		p.unexpected()
	}
	return l
}

func (p *parser) andOr() *andOr {
	a := &andOr{pipes: []*pipeline{p.pipeline()}}
	for {
		p.skip()
		if !p.at("&&") && !p.at("||") {
			return a
		}
		a.ops = append(a.ops, p.s[p.i:p.i+2])
		p.i += 2
		p.newlines()
		a.pipes = append(a.pipes, p.pipeline())
	}
}

func (p *parser) pipeline() *pipeline {
	p.skip()
	l := &pipeline{pos: p.i}
	if p.reserved() == "!" {
		l.not = true
		p.i++
		p.skip()
	}
	for {
		l.cmds = append(l.cmds, p.command())
		p.skip()
		if p.peek() != '|' || p.at("||") {
			return l
		}
		if p.at("|&") {
			p.fail("|& is not in the shell of rig: write 2>&1 |")
		}
		p.i++
		p.newlines()
	}
}

func (p *parser) command() command {
	switch w := p.reserved(); w {
	case "":
		return p.simple()
	case "if":
		c := &ifCmd{}
		p.i += 2
		for {
			c.conds = append(c.conds, p.some())
			p.take("then")
			c.bodies = append(c.bodies, p.some())
			p.newlines()
			if p.reserved() != "elif" {
				break
			}
			p.i += 4
		}
		if p.reserved() == "else" {
			p.i += 4
			c.other = p.some()
		}
		p.take("fi")
		c.redirs = p.redirects()
		return c
	case "for":
		p.i += 3
		p.skip()
		c := &forCmd{}
		if c.name = p.ident(); c.name == "" {
			p.fail("for: want the name of a variable")
		}
		p.checkName(p.i-len(c.name), c.name)
		p.skip()
		if !p.at("in") || !strings.ContainsRune(meta, rune((p.s + " ")[p.i+2])) {
			p.fail("for: want `in`")
		}
		p.i += 2
		for p.skip(); !strings.ContainsRune(";\n", rune(p.peek())) && p.i < len(p.s); p.skip() {
			if p.peek() == '(' {
				c.words = append(c.words, p.group()...)
			} else {
				c.words = append(c.words, p.single("for"))
			}
		}
		if len(c.words) == 1 && len(c.words[0].parts) == 1 && c.words[0].parts[0].kind == pSub {
			w := c.words[0]
			p.i = w.end
			p.failAt(w.pos, "a $( ) is one word, so this `for` runs one time: use a glob or a list, or a function in a .star file")
		}
		if p.peek() == ';' {
			p.i++
		}
		p.take("do")
		c.body = p.some()
		p.take("done")
		c.redirs = p.redirects()
		return c
	case "case":
		p.i += 4
		p.skip()
		c := &caseCmd{w: p.single("case")}
		p.newlines()
		if !p.at("in") || !strings.ContainsRune(meta, rune((p.s + " ")[p.i+2])) {
			p.fail("case: want `in`")
		}
		p.i += 2
		for {
			p.newlines()
			if p.reserved() == "esac" {
				break
			}
			if p.peek() == '(' {
				p.i++
			}
			var pats []*word
			for {
				p.skip()
				pats = append(pats, p.single("case"))
				p.skip()
				if p.peek() != '|' {
					break
				}
				p.i++
			}
			if p.peek() != ')' {
				p.fail("case: want `)` after the pattern")
			}
			p.i++
			c.pats = append(c.pats, pats)
			c.bodies = append(c.bodies, p.list())
			if !p.at(";;") {
				break
			}
			p.i += 2
		}
		p.take("esac")
		c.redirs = p.redirects()
		return c
	case "while", "until", "{", "}":
		p.fail("%s is not in the shell of rig: use a function in a .star file", w)
	case "!":
		p.fail("two ! are not in the shell of rig")
	}
	p.unexpected()
	return nil
}

// names that sh gives a meaning and rig does not
var refused = strings.Fields(`. alias bg break continue eval exec exit fc fg getopts hash jobs kill local read
	readonly return set shift times trap type ulimit umask unalias unset wait
	[[ bind builtin caller compgen complete declare dirs disown enable function help history let logout mapfile
	popd printenv pushd readarray select shopt source suspend typeset`)

// instead: what to write for the names that people use most
var instead = map[string]string{
	"set": "a list has a name: flags=(-O2 -Wall), and then $flags", "shift": "a list has a name: flags=(-O2 -Wall)",
	"exec": "start the program without it", "exit": "`false` ends the script with an error", "local": "write x=y",
	"[[": "write `test`", "unset": "a variable ends with the script",
}

func insteadOf(name string) string {
	if s := instead[name]; s != "" {
		return s
	}
	return "use a function in a .star file"
}

var (
	assignRe = regexp.MustCompile(`^[A-Za-z_][A-Za-z0-9_]*=`)
	addRe    = regexp.MustCompile(`^([A-Za-z_][A-Za-z0-9_]*)\+=`)
)

func (p *parser) simple() *simple {
	c := &simple{pos: p.i}
	for {
		p.skip()
		if r := p.redirect(); r != nil {
			c.redirs = append(c.redirs, r)
			continue
		}
		if p.peek() == '(' && len(c.words) > 0 && !c.export {
			c.words = append(c.words, p.group()...)
			continue
		}
		if p.ends() {
			break
		}
		if m := addRe.FindStringSubmatch(p.s[p.i:]); m != nil && len(c.words) == 0 {
			p.fail("+= is not in the shell of rig: write %s=($%s …) for a list, and %s=$%s… for a text", m[1], m[1], m[1], m[1])
		}
		if len(c.words) == 0 || c.export {
			if m := assignRe.FindString(p.s[p.i:]); m != "" {
				c.assigns = append(c.assigns, p.assign(m, c))
				continue
			}
		}
		if c.export {
			w := p.word(false)
			n, ok := w.literal()
			if !ok || !identRe.MatchString(n) {
				p.failAt(w.pos, "export: want NAME or NAME=value")
			}
			p.checkName(w.pos, n)
			c.assigns = append(c.assigns, assign{name: n, pos: w.pos})
			continue
		}
		w := p.word(false)
		c.words = append(c.words, w)
		if len(c.words) > 1 {
			continue
		}
		name, ok := w.literal()
		if !ok {
			continue
		}
		if slices.Contains(refused, name) {
			p.failAt(w.pos, "%s is not in the shell of rig: %s", name, insteadOf(name))
		}
		if len(c.assigns) > 0 && (name == "cd" || name == "export" || name == ":") {
			p.failAt(c.assigns[0].pos, "%s= before `%s`: write two lines", c.assigns[0].name, name)
		}
		if name == "export" {
			c.export = true
		}
	}
	bare := slices.IndexFunc(c.assigns, func(a assign) bool { return a.isList })
	switch {
	case c.export && len(c.redirs) > 0:
		p.failAt(c.redirs[0].pos, "a redirect of export")
	case c.export && len(c.assigns) == 0:
		p.failAt(c.pos, "export: want NAME or NAME=value")
	case len(c.words) > 0 && bare >= 0:
		p.failAt(c.assigns[bare].pos, "a list is no value of the environment, which has one text for a name: write %s=$(echo …)", c.assigns[bare].name)
	case len(c.words) == 0 && len(c.assigns) == 0 && len(c.redirs) == 0:
		p.unexpected()
	case len(c.words) == 0 && len(c.assigns) > 0 && len(c.redirs) > 0:
		p.failAt(c.redirs[0].pos, "a redirect without a command")
	case p.peek() == '(':
		p.unexpected()
	}
	return c
}

// assign reads name=word or name=(words). m is the text up to the =
func (p *parser) assign(m string, c *simple) assign {
	a := assign{name: m[:len(m)-1], pos: p.i}
	p.checkName(p.i, a.name)
	p.i += len(m)
	used := func(w *word) {
		for _, b := range c.assigns {
			if uses(w, b.name) {
				p.failAt(w.pos, "%s uses %s of the same line: write two lines", a.name, b.name)
			}
		}
	}
	if p.peek() == '(' {
		if c.export {
			p.failAt(a.pos, "a list is no value of the environment, which has one text for a name: write export %s=$(echo …)", a.name)
		}
		p.i++
		a.isList, a.items = true, p.items(p.i-1)
		for _, w := range a.items {
			used(w)
		}
		return a
	}
	a.val = p.word(true)
	if a.val.globs() {
		all := map[bool]string{false: "(%s)", true: "$(echo %s)"}[c.export]
		p.failAt(a.val.pos, "%s is one word: write %s="+all+" for all the files, or quote it", a.name, a.name, p.s[a.val.pos:p.i])
	}
	used(a.val)
	return a
}

// group reads ( words ) between the arguments of a command. It says no more than the words alone, but it can
// have many lines and comments
func (p *parser) group() []*word {
	if strings.IndexByte(meta, p.s[p.i-1]) < 0 {
		p.unexpected()
	}
	p.i++
	ws := p.items(p.i - 1)
	if len(ws) == 0 {
		p.fail("( ) has no words. The shell of rig has no functions")
	}
	return ws
}

// items reads the words after the ( at open
func (p *parser) items(open int) (ws []*word) {
	for {
		p.newlines()
		switch p.peek() {
		case 0:
			p.i = open + 1
			p.failAt(open, "a ( without its )")
		case ')':
			if p.i++; !p.ends() || p.peek() == '(' {
				p.fail("a space goes after the )")
			}
			return ws
		case ';', '&', '|', '<', '>', '(':
			p.fail("%q in a list of words: quote it, or put it after the )", string(p.peek()))
		}
		ws = append(ws, p.word(false))
	}
}

var identRe = regexp.MustCompile(`^[A-Za-z_][A-Za-z0-9_]*$`)

// ofDash: dash gives these variables a value or a meaning of its own, and rig does not
var ofDash = strings.Fields("IFS OLDPWD OPTIND PPID PS1 PS2 PS4 LINENO CDPATH")

func (p *parser) checkName(pos int, n string) {
	if n == "PWD" || slices.Contains(ofDash, n) {
		p.failAt(pos, "%s cannot be set", n)
	}
}

func (p *parser) checkRead(pos int, n string) {
	if slices.Contains(ofDash, n) {
		p.failAt(pos, "$%s is not in the shell of rig", n)
	}
}

func (w *word) globs() bool {
	return slices.ContainsFunc(w.parts, func(p part) bool {
		return p.kind == pLit && !p.quoted && strings.ContainsAny(p.s, "*?[")
	})
}

func uses(w *word, name string) (found bool) {
	if w == nil {
		return false
	}
	for _, p := range w.parts {
		found = found || p.kind == pVar && p.s == name
		if p.list != nil {
			walkWords(p.list, func(w *word) { found = found || uses(w, name) })
		}
	}
	return found
}

// single reads the one word that must stand here
func (p *parser) single(what string) *word {
	if p.ends() {
		p.fail("%s: want a word", what)
	}
	return p.word(false)
}

func (p *parser) redirects() (out []*redir) {
	for {
		p.skip()
		r := p.redirect()
		if r == nil {
			return out
		}
		out = append(out, r)
	}
}

func (p *parser) redirect() *redir {
	j := p.i
	for j < len(p.s) && p.s[j] >= '0' && p.s[j] <= '9' {
		j++
	}
	if j >= len(p.s) || p.s[j] != '<' && p.s[j] != '>' {
		return nil
	}
	r := &redir{pos: p.i, fd: 1}
	if p.s[j] == '<' {
		r.fd = 0
	}
	switch n := p.s[p.i:j]; n {
	case "":
	case "0", "1", "2":
		r.fd = int(n[0] - '0')
	default:
		p.fail("a redirect of %s: only 0, 1 and 2 are in the shell of rig", n)
	}
	p.i = j
	for _, op := range []string{"<<<", "<&", "<>", "<(", ">(", ">|", "<<"} {
		if p.at(op) {
			p.fail("%s is not in the shell of rig: use printf, a pipe or a file", op)
		}
	}
	for _, op := range []string{">>", ">&", "<", ">"} {
		if p.at(op) {
			r.op = op
			p.i += len(op)
			break
		}
	}
	if (r.fd == 0) != (r.op[0] == '<') {
		p.fail("%d%s is not in the shell of rig", r.fd, r.op)
	}
	if r.op == ">&" {
		c := p.peek()
		if c != '1' && c != '2' || !strings.ContainsRune(meta, rune((p.s + " ")[p.i+1])) {
			p.fail("want >&1 or >&2")
		}
		r.dup = int(c - '0')
		p.i++
		return r
	}
	p.skip()
	r.w = p.single(r.op)
	if r.w.globs() {
		p.failAt(r.w.pos, "%s: quote the * ? [ in the name of the file", r.op)
	}
	return r
}

func (p *parser) ident() string {
	j := p.i
	for j < len(p.s) && (p.s[j] == '_' || p.s[j]|32 >= 'a' && p.s[j]|32 <= 'z' || j > p.i && p.s[j] >= '0' && p.s[j] <= '9') {
		j++
	}
	n := p.s[p.i:j]
	p.i = j
	return n
}

func (p *parser) word(value bool) *word {
	w := &word{pos: p.i}
	w.parts, w.end = p.bare(value), p.i
	return w
}

// bare reads text without quotes up to the end of the word. value: it follows a `=`
func (p *parser) bare(value bool) (out []part) {
	var b strings.Builder
	flush := func() {
		if b.Len() > 0 {
			out = append(out, part{kind: pLit, s: b.String()})
			b.Reset()
		}
	}
	for start := p.i; p.i < len(p.s); {
		c := p.s[p.i]
		if strings.IndexByte(meta, c) >= 0 {
			if c == '(' {
				p.unexpected()
			}
			break
		}
		switch c {
		case '\'':
			flush()
			j := strings.IndexByte(p.s[p.i+1:], '\'')
			if j < 0 {
				p.fail("a ' without its end")
			}
			p.quotes = append(p.quotes, [2]int{p.i, p.i + 1 + j})
			out = append(out, part{kind: pLit, s: p.s[p.i+1 : p.i+1+j], quoted: true})
			p.i += j + 2
		case '"':
			flush()
			out = append(out, p.quoted()...)
		case '\\':
			if p.i+1 >= len(p.s) {
				p.fail("a \\ at the end of the text")
			}
			if p.s[p.i+1] == '\n' {
				p.fail("a \\ at the end of a line: put the words in ( ), which can have many lines and comments")
			}
			flush()
			out = append(out, part{kind: pLit, s: p.s[p.i+1 : p.i+2], quoted: true})
			p.i += 2
		case '$':
			flush()
			out = append(out, p.dollar(false))
		case '`':
			p.fail("backquotes are not in the shell of rig: write $( )")
		case '\r':
			p.fail("a carriage return in the text")
		case '~':
			if p.i == start || value && strings.HasSuffix(b.String(), ":") {
				p.fail("~ is not in the shell of rig: quote it, or write $HOME")
			}
			b.WriteByte(c)
			p.i++
		default:
			b.WriteByte(c)
			p.i++
		}
	}
	flush()
	return out
}

// quoted reads the text between " "
func (p *parser) quoted() (out []part) {
	var b strings.Builder
	flush := func() {
		if b.Len() > 0 {
			out = append(out, part{kind: pLit, s: b.String(), quoted: true})
			b.Reset()
		}
	}
	open := p.i
	for p.i++; ; {
		if p.i >= len(p.s) {
			p.i = open + 1
			p.failAt(open, "a \" without its end")
		}
		c := p.s[p.i]
		switch {
		case c == '"':
			p.quotes = append(p.quotes, [2]int{open, p.i})
			p.i++
			if flush(); len(out) == 0 {
				out = []part{{kind: pLit, quoted: true}}
			}
			return out
		case p.at("\\\n"):
			p.fail("a \\ at the end of a line inside of \" \": write the text in one line, or a list")
		case c == '\\' && p.i+1 < len(p.s) && strings.IndexByte("$`\\\"", p.s[p.i+1]) >= 0:
			b.WriteByte(p.s[p.i+1])
			p.i += 2
		case c == '$':
			flush()
			out = append(out, p.dollar(true))
		case c == '`':
			p.fail("backquotes are not in the shell of rig: write $( )")
		default:
			b.WriteByte(c)
			p.i++
		}
	}
}

func (p *parser) dollar(quoted bool) part {
	pos := p.i
	p.i++
	switch c := p.peek(); {
	case c == '(':
		if p.at("((") {
			p.failAt(pos, "arithmetic is not in the shell of rig: use a function in a .star file")
		}
		p.i++
		l := p.some()
		if p.peek() != ')' {
			p.unexpected()
		}
		p.i++
		if len(l.items) == 1 && len(l.items[0].pipes) == 1 && len(l.items[0].pipes[0].cmds) == 1 {
			if s, ok := l.items[0].pipes[0].cmds[0].(*simple); ok && len(s.words)+len(s.assigns) == 0 {
				p.failAt(pos, "$(<file) is not in the shell of rig: write $(cat file)")
			}
		}
		return part{kind: pSub, list: l, quoted: quoted}
	case c == '{':
		p.braces(pos)
	case c == '@' || c == '*' || c == '#' || c >= '0' && c <= '9':
		p.i++
		p.failAt(pos, "$%c is not in the shell of rig: give the value a name, flags=(-O2 -Wall) or in Starlark flags = [\"-O2\"], and write $flags", c)
	case c != 0 && strings.IndexByte("?$!-", c) >= 0:
		p.i++
		p.failAt(pos, "$%c is not in the shell of rig", c)
	case !quoted && (c == '\'' || c == '"'):
		p.fail("$%c is not in the shell of rig", c)
	}
	if n := p.ident(); n != "" {
		p.checkRead(pos, n)
		return part{kind: pVar, s: n, quoted: quoted}
	}
	return part{kind: pLit, s: "$", quoted: true}
}

// braces: ${ is always an error, which says what to write
func (p *parser) braces(pos int) {
	p.i++
	n := p.ident()
	op, _, _ := strings.Cut(p.s[p.i:], "}")
	p.i = min(p.i+len(op)+1, len(p.s))
	why := "use a function in a .star file"
	switch {
	case n == "":
	case op == "" && p.i < len(p.s) && (identRe.MatchString(p.s[p.i:p.i+1]) || p.s[p.i] >= '0' && p.s[p.i] <= '9'):
		rest := p.i
		for rest < len(p.s) && !strings.ContainsRune(meta+`"'$`, rune(p.s[rest])) {
			rest++
		}
		why = fmt.Sprintf(`write "$%s"%s`, n, p.s[p.i:rest])
	case op == "":
		why = "write $" + n
	case op == "%/*":
		why = fmt.Sprintf("write $(dirname $%s)", n)
	case op == "##*/":
		why = fmt.Sprintf("write $(basename $%s)", n)
	case op[0] == '%' && !strings.ContainsAny(op[1:], "%*?[$"):
		why = fmt.Sprintf("write $(basename $%s %s), which takes the folder away too", n, op[1:])
	case strings.HasPrefix(op, ":-"), op[0] == '-':
		why = fmt.Sprintf("give %s its value before, with x=y or with vars in Nix", n)
	}
	p.failAt(pos, "${ } belongs to Nix and is not in the shell of rig: %s", why)
}

// walk calls f for each simple command, also in $( )
func walk(l *list, f func(*simple)) {
	var words func(ws ...*word)
	words = func(ws ...*word) {
		for _, w := range ws {
			if w == nil {
				continue
			}
			for _, p := range w.parts {
				if p.list != nil {
					walk(p.list, f)
				}
			}
		}
	}
	each(l, f, func(w *word, _ bool) { words(w) }, func(*forCmd) {})
}

func walkWords(l *list, f func(*word)) {
	each(l, func(*simple) {}, func(w *word, _ bool) { f(w) }, func(*forCmd) {})
}

// each visits the commands and words of a list, but does not go into $( ). one: a list cannot stand there
func each(l *list, cmd func(*simple), w func(w *word, one bool), loop func(*forCmd)) {
	if l == nil {
		return
	}
	for _, a := range l.items {
		for _, p := range a.pipes {
			for _, c := range p.cmds {
				for _, r := range c.redirects() {
					w(r.w, true)
				}
				eachCommand(c, cmd, w, loop)
			}
		}
	}
}

// walkCommand calls f for each word of one command, but does not go into $( )
func walkCommand(c *simple, f func(*word)) {
	for _, r := range c.redirs {
		if r.w != nil {
			f(r.w)
		}
	}
	eachCommand(c, func(*simple) {}, func(w *word, _ bool) {
		if w != nil {
			f(w)
		}
	}, func(*forCmd) {})
}

func eachCommand(c command, cmd func(*simple), w func(w *word, one bool), loop func(*forCmd)) {
	switch c := c.(type) {
	case *simple:
		cmd(c)
		for _, a := range c.assigns {
			w(a.val, false)
			for _, x := range a.items {
				w(x, false)
			}
		}
		for _, x := range c.words {
			w(x, false)
		}
	case *ifCmd:
		for i := range c.conds {
			each(c.conds[i], cmd, w, loop)
			each(c.bodies[i], cmd, w, loop)
		}
		each(c.other, cmd, w, loop)
	case *forCmd:
		loop(c)
		for _, x := range c.words {
			w(x, false)
		}
		each(c.body, cmd, w, loop)
	case *caseCmd:
		w(c.w, true)
		for i := range c.pats {
			for _, x := range c.pats[i] {
				w(x, true)
			}
			each(c.bodies[i], cmd, w, loop)
		}
	}
}
