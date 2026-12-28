package main

import (
	"fmt"
	"regexp"
	"slices"
	"strings"
)

// The shell inside of rig: a subset of POSIX. This file turns the text into a tree. What is outside
// of the subset is an error with its line here, so that no script runs half of the way.

type partKind int

const (
	pLit  partKind = iota // s; quoted says if * ? [ are plain characters
	pVar                  // $s, or ${s op arg}
	pSub                  // $(list)
	pArgs                 // "$@"
)

type part struct {
	kind   partKind
	s      string
	quoted bool
	op     byte // of pVar: 0, '-' for ${x:-y}, '#', '%'
	arg    *word
	list   *list
}

type word struct {
	parts []part
	line  int
}

type assign struct {
	name string
	val  *word // nil: `export name`
}

type redir struct {
	fd   int
	op   string // < > >> >& <<
	dup  int    // of >&
	w    *word  // the file, or the text of a here-document
	line int
}

type list struct{ items []*andOr }

type andOr struct {
	pipes []*pipeline
	ops   []string // && or ||, one less than pipes
}

type pipeline struct {
	not  bool
	cmds []command
	line int
}

type command interface{ redirects() []*redir }

type simple struct {
	assigns []assign
	export  bool // the assigns are the arguments of export
	words   []*word
	redirs  []*redir
	line    int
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
	line   int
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

type shellError struct {
	name string
	line int
	msg  string
	err  error
}

func (e *shellError) Error() string { return fmt.Sprintf("%s:%d: %s", e.name, e.line, e.msg) }
func (e *shellError) Unwrap() error { return e.err }

type parser struct {
	name, s string
	i, line int
	pending []*heredoc
	// a here-document waits for its text outside of the $( ) that is read now
	outer bool
}

type heredoc struct {
	r           *redir
	end         string
	quoted, tab bool
}

type parseFail struct{ err *shellError }

func (p *parser) fail(format string, a ...any) {
	panic(parseFail{&shellError{name: p.name, line: p.line, msg: fmt.Sprintf(format, a...)}})
}

func parseShell(name, text string) (l *list, err error) {
	p := &parser{name: name, s: text, line: 1}
	defer func() {
		if r := recover(); r != nil {
			f, ok := r.(parseFail)
			if !ok {
				panic(r)
			}
			err = f.err
		}
	}()
	if strings.ContainsRune(text, 0) {
		p.fail("a NUL in the text")
	}
	l = p.list()
	if p.i < len(p.s) {
		p.unexpected()
	}
	if len(p.pending) > 0 {
		p.fail("the here-document %s has no text", p.pending[0].end)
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
		p.fail("( ) is not in the shell of rig: no functions, no subshells")
	default:
		p.fail("unexpected %q", string(c))
	}
}

// skip goes over blanks, comments and lines that go on
func (p *parser) skip() {
	for p.i < len(p.s) {
		switch {
		case p.peek() == ' ' || p.peek() == '\t':
			p.i++
		case p.at("\\\n"):
			n := p.joins()
			// dash joins the lines before it reads the operators: `<<\` and `-E` is <<-
			if p.i > 0 && strings.IndexByte("<>;&|(", p.s[p.i-1]) >= 0 && n < len(p.s) && strings.IndexByte("<>;&|(-", p.s[n]) >= 0 {
				p.fail("a \\ and the end of the line before %q", p.s[n:n+1])
			}
			for ; p.i < n; p.i += 2 {
				p.inner()
			}
		case p.peek() == '#':
			for p.i < len(p.s) && p.peek() != '\n' {
				p.i++
			}
		default:
			return
		}
	}
}

// joins gives the place after each \ and line end that stand here
func (p *parser) joins() int {
	j := p.i
	for strings.HasPrefix(p.s[j:], "\\\n") {
		j += 2
	}
	return j
}

// inner counts a line end that ends no command
func (p *parser) inner() {
	p.line++
	if len(p.pending) > 0 || p.outer {
		p.fail("the line of a here-document must end after its command")
	}
}

// newlines goes over line ends, and reads the here-documents that begin there
func (p *parser) newlines() {
	for {
		p.skip()
		if p.peek() != '\n' {
			return
		}
		if p.outer {
			p.inner()
		}
		p.i++
		p.line++
		docs := p.pending
		p.pending = nil
		for _, d := range docs {
			p.heredoc(d)
		}
	}
}

func (p *parser) heredoc(d *heredoc) {
	start := p.line
	var b strings.Builder
	for prev := ""; ; {
		if p.i >= len(p.s) {
			p.fail("the here-document has no line %s", d.end)
		}
		l, _, _ := strings.Cut(p.s[p.i:], "\n")
		p.i = min(p.i+len(l)+1, len(p.s))
		p.line++
		// a line that goes on from the one before keeps its tabs
		if d.tab && (d.quoted || (len(prev)-len(strings.TrimRight(prev, "\\")))%2 == 0) {
			l = strings.TrimLeft(l, "\t")
			if l == "\\" && !d.quoted {
				p.fail("a \\ alone at the start of a line of <<-") // dash and bash do not agree on the tabs
			}
		}
		if l == d.end {
			if !d.quoted && strings.HasSuffix(prev, "\\") {
				p.fail("a \\ before the end of a here-document")
			}
			break
		}
		b.WriteString(l + "\n")
		prev = l
	}
	d.r.w = &word{line: start}
	if d.quoted {
		d.r.w.parts = []part{{kind: pLit, s: b.String(), quoted: true}}
		return
	}
	q := &parser{name: p.name, s: b.String(), line: start}
	d.r.w.parts = q.quoted(0)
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
	l := &pipeline{line: p.line}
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
		c := &forCmd{name: p.ident(), line: p.line}
		if c.name == "" {
			p.fail("for: want the name of a variable")
		}
		p.checkName(c.name)
		// dash reads one name when no blank comes after the join
		if j := p.joins(); j > p.i && j < len(p.s) && !strings.ContainsRune(meta, rune(p.s[j])) {
			p.fail("a \\ and the end of the line inside of a word")
		}
		p.skip()
		if !p.at("in") || !strings.ContainsRune(meta, rune((p.s + " ")[p.i+2])) {
			p.fail("for: want `in`")
		}
		p.i += 2
		for p.skip(); !strings.ContainsRune(";\n", rune(p.peek())) && p.i < len(p.s); p.skip() {
			c.words = append(c.words, p.word(false))
		}
		if len(c.words) == 1 && c.words[0].onlyBare() {
			p.fail("for: this list is one word and runs one time: a variable is not split. Use \"$@\", a glob, or a .star file")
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
		p.fail("%s is not in the shell of rig: use a .star file", w)
	case "!":
		p.fail("two ! are not in the shell of rig")
	}
	p.unexpected()
	return nil
}

// names that sh gives a meaning and rig does not
var refused = strings.Fields(`. alias bg break continue eval exec exit fc fg getopts hash jobs kill local read
	readonly return shift times trap type ulimit umask unalias unset wait
	[[ bind builtin caller compgen complete declare dirs disown enable function help history let logout mapfile
	popd printenv pushd readarray select shopt source suspend typeset`)

var assignRe = regexp.MustCompile(`^[A-Za-z_][A-Za-z0-9_]*=`)

func (p *parser) simple() *simple {
	c := &simple{line: p.line}
	for {
		p.skip()
		if r := p.redirect(); r != nil {
			c.redirs = append(c.redirs, r)
			continue
		}
		if p.i >= len(p.s) || strings.ContainsRune(meta, rune(p.peek())) {
			break
		}
		if len(c.words) == 0 || c.export {
			if m := assignRe.FindString(p.s[p.i:]); m != "" {
				p.i += len(m)
				name := m[:len(m)-1]
				p.checkName(name)
				a := assign{name, p.word(true)}
				if a.val.multi() {
					p.fail("%s: a variable is one word, and \"$@\" can be more", name)
				}
				if c.export && a.val.globs() {
					p.fail("export %s: quote the * ? [", name)
				}
				for _, b := range c.assigns {
					if uses(a.val, b.name) {
						p.fail("%s uses %s of the same line: write two lines", name, b.name)
					}
				}
				c.assigns = append(c.assigns, a)
				continue
			}
		}
		if c.export {
			w := p.word(false)
			n, ok := w.literal()
			if !ok || !identRe.MatchString(n) {
				p.fail("export: want NAME or NAME=value")
			}
			p.checkName(n)
			c.assigns = append(c.assigns, assign{n, nil})
			continue
		}
		start := p.i
		w := p.word(false)
		c.words = append(c.words, w)
		if len(c.words) > 1 {
			continue
		}
		name, ok := w.literal()
		if !ok {
			continue
		}
		if strings.Contains(p.s[start:p.i], "\\\n") && (slices.Contains(reserved, name) || assignRe.MatchString(name)) {
			p.fail("a \\ and the end of the line inside of %q", name)
		}
		if slices.Contains(refused, name) {
			p.fail("%s is not in the shell of rig", name)
		}
		if len(c.assigns) > 0 && (name == "cd" || name == "export" || name == "set" || name == ":") {
			p.fail("%s= before `%s`: write two lines", c.assigns[0].name, name)
		}
		if name == "export" {
			c.export = true
		}
	}
	switch {
	case c.export && len(c.redirs) > 0:
		p.fail("a redirect of export")
	case c.export && len(c.assigns) == 0:
		p.fail("export: want NAME or NAME=value")
	case len(c.words) == 0 && len(c.assigns) == 0 && len(c.redirs) == 0:
		p.unexpected()
	case len(c.words) == 0 && len(c.assigns) > 0 && len(c.redirs) > 0:
		p.fail("a redirect without a command")
	case p.peek() == '(':
		p.unexpected()
	}
	if len(c.words) > 0 {
		if n, _ := c.words[0].literal(); n == "set" {
			if a := ""; len(c.words) > 1 {
				a, _ = c.words[1].literal()
				if a == "--" {
					return c
				}
			}
			p.fail("set has only the form `set -- words`")
		}
	}
	return c
}

var identRe = regexp.MustCompile(`^[A-Za-z_][A-Za-z0-9_]*$`)

// ofDash: dash gives these variables a value or a meaning of its own, and rig does not
var ofDash = strings.Fields("IFS OLDPWD OPTIND PPID PS1 PS2 PS4 LINENO CDPATH")

func (p *parser) checkName(n string) {
	if n == "PWD" || slices.Contains(ofDash, n) {
		p.fail("%s cannot be set", n)
	}
}

func (p *parser) checkRead(n string) {
	if slices.Contains(ofDash, n) {
		p.fail("$%s is not in the shell of rig", n)
	}
}

// onlyBare: nothing but variables and $( ) without quotes
func (w *word) onlyBare() bool {
	for _, p := range w.parts {
		if p.kind != pVar && p.kind != pSub || p.quoted {
			return false
		}
	}
	return true
}

// multi: "$@", which can be more words or none
func (w *word) multi() bool {
	return slices.ContainsFunc(w.parts, func(p part) bool { return p.kind == pArgs })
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
		found = found || p.kind == pVar && p.s == name || uses(p.arg, name)
		if p.list != nil {
			walkWords(p.list, func(w *word) { found = found || uses(w, name) })
		}
	}
	return found
}

// single reads a word that must be exactly one
func (p *parser) single(what string) *word {
	if p.i >= len(p.s) || strings.ContainsRune(meta, rune(p.peek())) {
		p.fail("%s: want a word", what)
	}
	w := p.word(false)
	if w.multi() {
		p.fail("%s: want one word, and \"$@\" can be more", what)
	}
	return w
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
	r := &redir{line: p.line, fd: 1}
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
	for _, op := range []string{"<<<", "<&", "<>", "<(", ">(", ">|"} {
		if p.at(op) {
			p.fail("%s is not in the shell of rig", op)
		}
	}
	for _, op := range []string{"<<-", "<<", ">>", ">&", "<", ">"} {
		if p.at(op) {
			r.op = op
			p.i += len(op)
			break
		}
	}
	if (r.fd == 0) != (r.op[0] == '<') {
		p.fail("%d%s is not in the shell of rig", r.fd, r.op)
	}
	switch r.op {
	case ">&":
		c := p.peek()
		if c != '1' && c != '2' || !strings.ContainsRune(meta, rune((p.s + " ")[p.i+1])) {
			p.fail("want >&1 or >&2")
		}
		r.dup = int(c - '0')
		p.i++
		return r
	case "<<", "<<-":
		p.skip()
		w := p.single("<<")
		end, ok := w.literal()
		if !ok || strings.Contains(end, "\n") {
			p.fail("the end of a here-document is a plain word")
		}
		p.pending = append(p.pending, &heredoc{r, end, slices.ContainsFunc(w.parts, func(q part) bool { return q.quoted }), r.op == "<<-"})
		r.op = "<<"
		return r
	}
	p.skip()
	r.w = p.single(r.op)
	if r.w.globs() {
		p.fail("%s: quote the * ? [ in the name of the file", r.op)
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
	w := &word{line: p.line, parts: p.bare(meta, value)}
	if w.multi() && len(w.parts) > 1 {
		p.fail("\"$@\" must be a word of its own")
	}
	return w
}

// bare reads text without quotes up to one of the bytes in end. value: it follows a `=`
func (p *parser) bare(end string, value bool) (out []part) {
	var b strings.Builder
	flush := func() {
		if b.Len() > 0 {
			out = append(out, part{kind: pLit, s: b.String()})
			b.Reset()
		}
	}
	first := true
	for ; p.i < len(p.s); first = false {
		c := p.s[p.i]
		if strings.IndexByte(end, c) >= 0 {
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
			s := p.s[p.i+1 : p.i+1+j]
			for range strings.Count(s, "\n") {
				p.inner()
			}
			out = append(out, part{kind: pLit, s: s, quoted: true})
			p.i += j + 2
		case '"':
			flush()
			p.i++
			q := p.quoted('"')
			if len(q) == 0 {
				q = []part{{kind: pLit, quoted: true}}
			}
			out = append(out, q...)
		case '\\':
			if p.i+1 >= len(p.s) {
				p.fail("a \\ at the end of the text")
			}
			if n := p.joins(); n > p.i {
				// dash joins the lines before it reads the words: `2\` and `>&1` is a redirect, `y\` and
				// `="$v"` sets y. So a word must end here
				if n < len(p.s) && strings.IndexByte(" \t\n", p.s[n]) < 0 {
					p.fail("a \\ and the end of the line inside of a word, before %q", p.s[n:n+1])
				}
				for ; p.i < n; p.i += 2 {
					p.inner()
				}
				continue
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
			if first || value && strings.HasSuffix(b.String(), ":") {
				p.fail("~ is not in the shell of rig: quote it, or write $HOME")
			}
			b.WriteByte(c)
			p.i++
		case '\n':
			p.inner()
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

// quoted reads text as between " ". end 0: the text of a here-document, where " is a plain character
func (p *parser) quoted(end byte) (out []part) {
	var b strings.Builder
	flush := func() {
		if b.Len() > 0 {
			out = append(out, part{kind: pLit, s: b.String(), quoted: true})
			b.Reset()
		}
	}
	for {
		if p.i >= len(p.s) {
			if end != 0 {
				p.fail("a %c without its end", end)
			}
			flush()
			return out
		}
		c := p.s[p.i]
		if c == end && end != 0 {
			p.i++
			flush()
			return out
		}
		switch {
		case c == '\\' && p.i+1 < len(p.s) && (strings.IndexByte("$`\\\n", p.s[p.i+1]) >= 0 || p.s[p.i+1] == end && end != 0):
			if n := p.s[p.i+1]; n == '\n' {
				p.inner()
			} else {
				b.WriteByte(n)
			}
			p.i += 2
		case c == '$':
			flush()
			d := p.dollar(true)
			if end != '"' && d.kind == pArgs {
				p.fail("\"$@\" must be a word of its own")
			}
			out = append(out, d)
		case c == '`':
			p.fail("backquotes are not in the shell of rig: write $( )")
		case end == '}' && (c == '"' || c == '\''):
			p.fail("a quote inside of \"${ :- }\": shells do not agree on it")
		default:
			if c == '\n' {
				p.inner()
			}
			b.WriteByte(c)
			p.i++
		}
	}
}

func (p *parser) dollar(quoted bool) part {
	p.i++
	switch c := p.peek(); {
	case c == '(':
		if p.at("((") {
			p.fail("arithmetic is not in the shell of rig")
		}
		p.i++
		pending, outer := p.pending, p.outer
		p.pending, p.outer = nil, outer || len(pending) > 0
		l := p.some()
		if p.peek() != ')' {
			p.unexpected()
		}
		p.i++
		if len(p.pending) > 0 {
			p.fail("the here-document %s has no text", p.pending[0].end)
		}
		p.pending, p.outer = pending, outer
		if len(l.items) == 1 && len(l.items[0].pipes) == 1 && len(l.items[0].pipes[0].cmds) == 1 {
			if s, ok := l.items[0].pipes[0].cmds[0].(*simple); ok && len(s.words)+len(s.assigns) == 0 {
				p.fail("$(<file) is not in the shell of rig: write $(cat file)")
			}
		}
		return part{kind: pSub, list: l, quoted: quoted}
	case c == '{':
		p.i++
		n := p.ident()
		if n == "" {
			p.fail("${%c is not in the shell of rig", p.peek())
		}
		p.checkRead(n)
		v := part{kind: pVar, s: n, quoted: quoted}
		if p.peek() == '}' {
			p.i++
			return v
		}
		switch {
		case p.at(":-"):
			v.op = '-'
			p.i += 2
			v.arg = &word{line: p.line}
			if quoted {
				v.arg.parts = p.quoted('}')
				return v
			}
		case p.at("##"), p.at("%%"):
			p.fail("${%s%s is not in the shell of rig: it has ${x:-y}, ${x#y} and ${x%%y}", n, p.s[p.i:p.i+2])
		case p.at("#"), p.at("%"):
			v.op = p.peek()
			p.i++
			v.arg = &word{line: p.line}
		default:
			p.fail("${%s%c is not in the shell of rig: it has ${x:-y}, ${x#y} and ${x%%y}", n, p.peek())
		}
		v.arg.parts = p.bare("}", false)
		if v.arg.multi() {
			p.fail("\"$@\" must be a word of its own")
		}
		if p.peek() != '}' {
			p.fail("a ${ without its }")
		}
		p.i++
		return v
	case c == '@':
		p.i++
		return part{kind: pArgs, quoted: quoted}
	case c >= '0' && c <= '9' || c != 0 && strings.IndexByte("*#?$!-", c) >= 0:
		p.fail("$%c is not in the shell of rig: give the value a name, or use \"$@\"", c)
	case !quoted && (c == '\'' || c == '"'):
		p.fail("$%c is not in the shell of rig", c)
	}
	n := p.ident()
	if p.at("\\\n") {
		j := p.i
		p.i = p.joins()
		if n == "" || p.ident() != "" || p.peek() >= '0' && p.peek() <= '9' {
			p.fail("a \\ and the end of the line inside of the name of a variable")
		}
		p.i = j
	}
	if n != "" {
		p.checkRead(n)
		return part{kind: pVar, s: n, quoted: quoted}
	}
	return part{kind: pLit, s: "$", quoted: true}
}

// walk calls f for each simple command, also in $( ) and in here-documents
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
				words(p.arg)
			}
		}
	}
	each(l, f, func(w *word) { words(w) })
}

func walkWords(l *list, f func(*word)) { each(l, func(*simple) {}, f) }

// each visits the commands and words of a list, but does not go into $( )
func each(l *list, cmd func(*simple), w func(*word)) {
	if l == nil {
		return
	}
	for _, a := range l.items {
		for _, p := range a.pipes {
			for _, c := range p.cmds {
				for _, r := range c.redirects() {
					w(r.w)
				}
				eachCommand(c, cmd, w)
			}
		}
	}
}

func eachCommand(c command, cmd func(*simple), w func(*word)) {
	switch c := c.(type) {
	case *simple:
		cmd(c)
		for _, a := range c.assigns {
			w(a.val)
		}
		for _, x := range c.words {
			w(x)
		}
	case *ifCmd:
		for i := range c.conds {
			each(c.conds[i], cmd, w)
			each(c.bodies[i], cmd, w)
		}
		each(c.other, cmd, w)
	case *forCmd:
		for _, x := range c.words {
			w(x)
		}
		each(c.body, cmd, w)
	case *caseCmd:
		w(c.w)
		for i := range c.pats {
			for _, x := range c.pats[i] {
				w(x)
			}
			each(c.bodies[i], cmd, w)
		}
	}
}
