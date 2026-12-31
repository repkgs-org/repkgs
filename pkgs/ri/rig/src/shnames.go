package main

import (
	"fmt"
	"slices"
	"strings"

	"go.starlark.net/syntax"
)

// The names of Starlark in shell text. In a function that has f and to, sh("cp $f $to") is
// sh("cp $f $to", f = f, to = to): rig writes these arguments before Starlark binds the names. So a lambda
// sees the names around it, and a wrong name is found without running the code. The debug frame of a call
// has neither. A command name is bound in the same way: sh("upper $f") brings the function upper of the file.

var shellCalls = []string{"sh", "sh_out", "sh_ok", "sh_result"}

// cwdArg is the argument that is no variable of the text: the directory of the command
const cwdArg = "cwd"

// nameKind says what gives a name its value
type nameKind int

const (
	byDef nameKind = iota + 1
	byLoad
	byValue // also when a def has the name too
)

type scope struct {
	names map[string]nameKind
	up    *scope
}

func (s *scope) kind(n string) nameKind {
	for ; s != nil; s = s.up {
		if k := s.names[n]; k != 0 {
			return k
		}
	}
	return 0
}

func (s *scope) has(n string) bool { return s.kind(n) != 0 }

// commandMark is before the name of an argument that a command name of the text needs
const commandMark = "\x00"

// textFault is a fault in the text of one call, or in its arguments when err is nil
type textFault struct {
	call *syntax.CallExpr
	pos  syntax.Position
	msg  string
	err  *shellError
}

type binder struct{ bad []textFault }

// noCwd is for $cwd in a text
const noCwd = "cwd = … is the directory of the command: give this value another name"

// bindNames changes the calls of sh in a file, and gives the names of its top. bad is for rig check
func bindNames(f *syntax.File) (names map[string]nameKind, bad []textFault) {
	b := &binder{}
	top := &scope{names: map[string]nameKind{}}
	for _, s := range f.Stmts {
		assigned(s, top.names)
	}
	for _, s := range f.Stmts {
		b.in(s, top)
	}
	return top.names, b.bad
}

// assigned puts the names that a statement gives a value in names, but not those inside of a function
func assigned(s syntax.Node, names map[string]nameKind) {
	syntax.Walk(s, func(n syntax.Node) bool {
		switch n := n.(type) {
		case *syntax.DefStmt:
			names[n.Name.Name] = max(names[n.Name.Name], byDef)
			return false
		case *syntax.LambdaExpr, *syntax.Comprehension:
			return false
		case *syntax.ForStmt:
			bound(n.Vars, names)
		case *syntax.AssignStmt:
			bound(n.LHS, names)
		case *syntax.LoadStmt:
			for _, id := range n.To {
				names[id.Name] = max(names[id.Name], byLoad)
			}
		}
		return true
	})
}

func (b *binder) in(n syntax.Node, s *scope) {
	inner := &scope{names: map[string]nameKind{}, up: s}
	params := func(ps []syntax.Expr) {
		for _, p := range ps {
			switch p := p.(type) {
			case *syntax.Ident:
				inner.names[p.Name] = byValue
			case *syntax.BinaryExpr:
				bound(p.X, inner.names)
				b.in(p.Y, s)
			case *syntax.UnaryExpr:
				if p.X != nil {
					bound(p.X, inner.names)
				}
			}
		}
	}
	syntax.Walk(n, func(m syntax.Node) bool {
		switch m := m.(type) {
		case *syntax.DefStmt:
			inner = &scope{names: map[string]nameKind{}, up: s}
			params(m.Params)
			for _, x := range m.Body {
				assigned(x, inner.names)
			}
			here := inner
			for _, x := range m.Body {
				b.in(x, here)
			}
			return false
		case *syntax.LambdaExpr:
			inner = &scope{names: map[string]nameKind{}, up: s}
			params(m.Params)
			b.in(m.Body, inner)
			return false
		case *syntax.Comprehension:
			inner = &scope{names: map[string]nameKind{}, up: s}
			here := inner
			for _, c := range m.Clauses {
				if c, ok := c.(*syntax.ForClause); ok {
					bound(c.Vars, here.names)
				}
			}
			for i, c := range m.Clauses {
				switch c := c.(type) {
				case *syntax.ForClause:
					if i == 0 {
						b.in(c.X, s) // Starlark reads the first one outside
						continue
					}
					b.in(c.X, here)
				case *syntax.IfClause:
					b.in(c.Cond, here)
				}
			}
			b.in(m.Body, here)
			return false
		case *syntax.CallExpr:
			b.call(m, s)
			markOptions(m, s)
		}
		return true
	})
}

// shellCall gives the text of a call of sh, when the text stands in the file
func shellCall(n *syntax.CallExpr) (s string, line int, ok bool) {
	id, isID := n.Fn.(*syntax.Ident)
	if !isID || len(n.Args) == 0 || !slices.Contains(shellCalls, id.Name) {
		return "", 0, false
	}
	return text(n.Args[0])
}

// no name of a file has this byte
const optionMark = "\x00"

// markOptions marks what is an option in cp("-r", a, b): the text that stands there. bCommand sees only values
func markOptions(n *syntax.CallExpr, s *scope) {
	command := func(e syntax.Expr) bool {
		id, ok := e.(*syntax.Ident)
		return ok && slices.Contains(asFunctions, id.Name) && !s.has(id.Name)
	}
	// attempt(rm, "-r", dir)
	if id, ok := n.Fn.(*syntax.Ident); ok && (id.Name == "attempt" || id.Name == "scoped") && !s.has(id.Name) && len(n.Args) > 0 && command(n.Args[0]) {
		for i := range n.Args[1:] {
			markArg(&n.Args[i+1], s)
		}
		return
	}
	if !command(n.Fn) {
		return
	}
	for i := range n.Args {
		markArg(&n.Args[i], s)
	}
}

// markArg goes to each place of an argument where the text at its start can be an option
func markArg(e *syntax.Expr, s *scope) {
	switch x := (*e).(type) {
	case *syntax.Literal:
		if t, ok := x.Value.(string); ok && len(t) > 1 && t[0] == '-' {
			*e = &syntax.Literal{Token: x.Token, TokenPos: x.TokenPos, Raw: x.Raw, Value: optionMark + t}
		}
	case *syntax.ParenExpr:
		markArg(&x.X, s)
	case *syntax.CondExpr:
		markArg(&x.True, s)
		markArg(&x.False, s)
	case *syntax.ListExpr:
		for i := range x.List {
			markArg(&x.List[i], s)
		}
	case *syntax.BinaryExpr:
		switch _, list := x.Y.(*syntax.ListExpr); {
		case x.Op == syntax.OR || x.Op == syntax.AND || x.Op == syntax.PLUS && list:
			markArg(&x.X, s)
			markArg(&x.Y, s)
		case x.Op == syntax.PLUS || x.Op == syntax.PERCENT:
			markArg(&x.X, s)
		}
	case *syntax.CallExpr:
		if id, ok := x.Fn.(*syntax.Ident); ok && id.Name == "when" && !s.has("when") {
			for i := range x.Args[min(1, len(x.Args)):] {
				markArg(&x.Args[i+1], s)
			}
		}
	}
}

func (b *binder) call(n *syntax.CallExpr, s *scope) {
	t, _, ok := shellCall(n)
	if !ok || s.has(n.Fn.(*syntax.Ident).Name) {
		return
	}
	l, err := parseShell("sh", t)
	if err != nil {
		return // who runs it or checks it tells this
	}
	for _, a := range n.Args[1:] {
		_, stars := a.(*syntax.UnaryExpr)
		if x, ok := a.(*syntax.BinaryExpr); !stars && (!ok || x.Op != syntax.EQ) {
			return // newShell tells this
		}
	}
	given, open := named(n.Args[1:])
	pos := n.Fn.(*syntax.Ident).NamePos
	read := map[string]bool{}
	var more []syntax.Expr
	bring := func(as, name string) {
		more = append(more, &syntax.BinaryExpr{X: &syntax.Ident{NamePos: pos, Name: as}, OpPos: pos, Op: syntax.EQ, Y: &syntax.Ident{NamePos: pos, Name: name}})
	}
	commandNames(l, func(_ *word, name string) {
		// gen.sh is no part of the function gen, and x = sh_out("x") runs the program: Starlark has no x yet
		mod, _, dotted := strings.Cut(name, ".")
		if dotted {
			mod = strings.ReplaceAll(mod, "-", "_")
		}
		as, k := commandMark+mod, s.kind(mod)
		if !read[as] && (k == byLoad || k == byDef && !dotted) {
			read[as] = true
			bring(as, mod)
		}
	})
	reads(l, func(w *word, name string) {
		if read[name] {
			return
		}
		read[name] = true
		switch {
		case name == cwdArg:
			b.bad = append(b.bad, textFault{call: n, err: &shellError{text: t, pos: w.pos, end: w.end, msg: noCwd}})
		case given[name]:
		case s.has(name):
			bring(name, name)
		case !open && lowerRe.MatchString(name) && name != "out":
			b.bad = append(b.bad, textFault{call: n, err: &shellError{text: t, pos: w.pos, end: w.end, msg: "nobody sets $" + name}})
		}
	})
	for _, a := range n.Args[1:] {
		a, ok := a.(*syntax.BinaryExpr)
		if !ok || a.Op != syntax.EQ {
			continue
		}
		name := a.X.(*syntax.Ident)
		if name.Name == cwdArg {
			continue
		}
		if name.Name == "PWD" || slices.Contains(ofDash, name.Name) {
			b.bad = append(b.bad, textFault{call: n, pos: name.NamePos, msg: name.Name + " cannot be set"})
		}
		if v, ok := a.Y.(*syntax.Ident); !read[name.Name] {
			b.bad = append(b.bad, textFault{call: n, pos: name.NamePos, msg: fmt.Sprintf("the text has no $%s", name.Name)})
		} else if ok && v.Name == name.Name && s.has(name.Name) {
			b.bad = append(b.bad, textFault{call: n, pos: name.NamePos, msg: fmt.Sprintf("%s = %s says nothing: the text sees the names of Starlark", name.Name, name.Name)})
		}
	}
	n.Args = slices.Concat(n.Args[:1], more, n.Args[1:])
}

// commandNames calls f for each command that stands in the text and that a function can be
func commandNames(l *list, f func(w *word, name string)) {
	walk(l, func(c *simple) {
		if len(c.words) == 0 {
			return
		}
		if name, ok := c.words[0].literal(); ok && name != "cd" && name != "command" {
			f(c.words[0], name)
		}
	})
}

// needless gives the quotes that change nothing: without them the tree is the same
func needless(s string) (out []*shellError) {
	p := &parser{s: s}
	l, err := p.parse()
	if err != nil {
		return nil
	}
	want := dump(l)
	for _, q := range p.quotes {
		if q[1] > q[0]+1 && withoutQuotes(s, q, want) != "" {
			out = append(out, &shellError{text: s, pos: q[0], end: q[1] + 1, msg: "needless quotes: write " + s[q[0]+1:q[1]]})
		}
	}
	return out
}

// withoutQuotes gives the text without one pair of quotes, or "" when its tree is not the same then
func withoutQuotes(s string, q [2]int, want string) string {
	t := s[:q[0]] + s[q[0]+1:q[1]] + s[q[1]+1:]
	if l, err := parseShell("", t); err != nil || dump(l) != want {
		return ""
	}
	return t
}

// dump writes a tree without its places and quotes, but with the marks of what the quotes change
func dump(l *list) string {
	var b strings.Builder
	put := func(w *word) {
		glob := w.globs()
		b.WriteString(" w:")
		for _, p := range w.parts {
			switch p.kind {
			case pVar:
				fmt.Fprintf(&b, "\x01%s\x02", p.s)
			case pSub:
				fmt.Fprintf(&b, "\x03%s\x04", dump(p.list))
			default:
				for i := range len(p.s) {
					if !p.quoted && (strings.IndexByte("*?[", p.s[i]) >= 0 || glob && strings.IndexByte("]!^-", p.s[i]) >= 0) {
						b.WriteByte(5)
					}
					b.WriteByte(p.s[i])
				}
			}
		}
	}
	words := func(ws []*word) {
		for _, w := range ws {
			put(w)
		}
	}
	redirs := func(rs []*redir) {
		for _, r := range rs {
			fmt.Fprintf(&b, " r:%d%s%d", r.fd, r.op, r.dup)
			if r.w != nil {
				put(r.w)
			}
		}
	}
	for _, a := range l.items {
		b.WriteString("\n")
		for i, p := range a.pipes {
			if i > 0 {
				b.WriteString(a.ops[i-1])
			}
			fmt.Fprint(&b, p.not)
			for _, c := range p.cmds {
				b.WriteString("|")
				switch c := c.(type) {
				case *simple:
					for _, x := range c.assigns {
						fmt.Fprintf(&b, " a:%s %v", x.name, x.isList)
						if x.val != nil {
							put(x.val)
						}
						words(x.items)
					}
					words(c.words)
				case *ifCmd:
					for i := range c.conds {
						b.WriteString(" if" + dump(c.conds[i]) + " then" + dump(c.bodies[i]))
					}
					if c.other != nil {
						b.WriteString(" else" + dump(c.other))
					}
				case *forCmd:
					b.WriteString(" for " + c.name)
					words(c.words)
					b.WriteString(dump(c.body))
				case *caseCmd:
					b.WriteString(" case")
					put(c.w)
					for i := range c.pats {
						b.WriteString(" in")
						words(c.pats[i])
						b.WriteString(dump(c.bodies[i]))
					}
				}
				redirs(c.redirects())
			}
		}
	}
	return b.String()
}
