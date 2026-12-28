package main

import (
	"fmt"
	"strconv"
	"strings"
)

// The one syntax extension. Two forms, both turned into plain Starlark calls before parsing:
//
//	$ make -j{n} {flags}       a statement: run it, fail when it fails
//	x = $(git rev-parse HEAD)  an expression: a command value, nothing has run yet
//
// It is not a shell. A word is one argument: no word splitting, no globs, no variables. {expr}
// alone in a word may be a list (each element is one argument, None is none), inside a word it is
// one string. 'x' is literal, "x {expr}" interpolates. | joins commands in $( ). Other shell
// operators are errors that name the replacement. Newlines are kept, so errors have true lines.

type syntaxError struct {
	file string
	line int
	msg  string
}

func (e *syntaxError) Error() string { return fmt.Sprintf("%s:%d: %s", e.file, e.line, e.msg) }

type rewriter struct {
	file string
	src  string
	pos  int
	line int // added to the lines counted in src, for nested expressions
}

func rewrite(file, src string) (out string, err error) {
	return rewriteAt(file, src, 1, true)
}

func rewriteAt(file, src string, line int, stmts bool) (out string, err error) {
	defer func() {
		if r := recover(); r != nil {
			se, ok := r.(*syntaxError)
			if !ok {
				panic(r)
			}
			err = se
		}
	}()
	r := &rewriter{file: file, src: src, line: line}
	return r.code(stmts), nil
}

func (r *rewriter) fail(format string, args ...any) {
	panic(&syntaxError{r.file, r.line + strings.Count(r.src[:min(r.pos, len(r.src))], "\n"), fmt.Sprintf(format, args...)})
}

func (r *rewriter) eof() bool { return r.pos >= len(r.src) }

func (r *rewriter) code(stmts bool) string {
	var b strings.Builder
	depth, start := 0, stmts // start: only blanks since the logical line began
	for !r.eof() {
		c := r.src[r.pos]
		switch {
		case c == '#':
			b.WriteString(r.comment())
			continue
		case c == '"' || c == '\'':
			b.WriteString(r.str())
			start = false
			continue
		case c == '\\' && r.pos+1 < len(r.src):
			b.WriteString(r.src[r.pos : r.pos+2])
			r.pos += 2
			continue
		case c == '$':
			next := byte(0)
			if r.pos+1 < len(r.src) {
				next = r.src[r.pos+1]
			}
			switch {
			case next == '(':
				r.pos += 2
				b.WriteString(r.command(true))
			case start && depth == 0 && next == ' ':
				r.pos += 2
				b.WriteString(r.command(false) + ".run()")
			case next == ' ':
				r.fail("`$ command` is a statement. For a value write $(command)")
			default:
				r.fail("unexpected $")
			}
			start = false
			continue
		case strings.IndexByte("([{", c) >= 0:
			depth++
		case strings.IndexByte(")]}", c) >= 0:
			depth--
		}
		b.WriteByte(c)
		r.pos++
		if c == '\n' && depth == 0 || c == ';' {
			start = stmts
		} else if c != ' ' && c != '\t' && c != '\n' {
			start = false
			// `if x: $ cmd` on one line
			if c == ':' && depth == 0 {
				start = stmts
			}
		}
	}
	return b.String()
}

func (r *rewriter) comment() string {
	i := strings.IndexByte(r.src[r.pos:], '\n')
	if i < 0 {
		i = len(r.src) - r.pos
	}
	s := r.src[r.pos : r.pos+i]
	r.pos += i
	return s
}

// str copies one Starlark string literal, as it is
func (r *rewriter) str() string {
	from, q := r.pos, r.src[r.pos:r.pos+1]
	if strings.HasPrefix(r.src[r.pos:], strings.Repeat(q, 3)) {
		q = strings.Repeat(q, 3)
	}
	r.pos += len(q)
	for !r.eof() {
		if r.src[r.pos] == '\\' {
			r.pos += 2
			continue
		}
		if strings.HasPrefix(r.src[r.pos:], q) {
			r.pos += len(q)
			return r.src[from:r.pos]
		}
		if len(q) == 1 && r.src[r.pos] == '\n' {
			break
		}
		r.pos++
	}
	r.pos = from
	r.fail("string is not closed")
	return ""
}

var instead = map[byte]string{
	'>': "use .save(path)", '<': "use .stdin(text)", '&': "commands do not run in the background",
	';': "write one command on each line", '`': "use {expr}", '$': "use {expr}, or {env[\"NAME\"]}",
	'*': "use {glob(pattern)}", '(': "quote it", ')': "quote it",
}

// command reads words up to the end of the line, or up to `)`
func (r *rewriter) command(paren bool) string {
	var b strings.Builder
	b.WriteString("_cmd(")
	words := 0
	for {
		if r.eof() {
			if paren {
				r.fail("$( is not closed")
			}
			break
		}
		c := r.src[r.pos]
		if c == '\\' && strings.HasPrefix(r.src[r.pos:], "\\\n") {
			b.WriteByte('\n')
			r.pos += 2
			continue
		}
		if c == ' ' || c == '\t' {
			r.pos++
			continue
		}
		if c == '#' {
			r.comment()
			continue
		}
		if c == '\n' {
			if !paren {
				break
			}
			b.WriteByte('\n')
			r.pos++
			continue
		}
		if paren && c == ')' {
			r.pos++
			break
		}
		if c == '|' {
			if !paren {
				r.fail("a pipe is a value: write $(a | b).run()")
			}
			if words == 0 {
				r.fail("no command before |")
			}
			r.pos++
			b.WriteString(") | _cmd(")
			words = 0
			continue
		}
		b.WriteString(r.word(paren) + ", ")
		words++
	}
	if words == 0 {
		r.fail("empty command")
	}
	b.WriteByte(')')
	if paren {
		return "(" + b.String() + ")"
	}
	return b.String()
}

func (r *rewriter) word(paren bool) string {
	var parts []string
	var lit strings.Builder
	quoted := false
	flush := func() {
		if lit.Len() > 0 {
			parts = append(parts, strconv.Quote(lit.String()))
			lit.Reset()
		}
	}
	for !r.eof() {
		c := r.src[r.pos]
		if c == ' ' || c == '\t' || c == '\n' || c == '|' || (paren && c == ')') || strings.HasPrefix(r.src[r.pos:], "\\\n") {
			break
		}
		switch {
		case c == '\'':
			i := strings.IndexByte(r.src[r.pos+1:], '\'')
			if i < 0 {
				r.fail("' is not closed")
			}
			lit.WriteString(r.src[r.pos+1 : r.pos+1+i])
			r.pos += i + 2
			quoted = true
		case c == '"':
			quoted = true
			r.pos++
			for {
				if r.eof() {
					r.fail("\" is not closed")
				}
				c := r.src[r.pos]
				if c == '"' {
					r.pos++
					break
				}
				if c == '\\' {
					// the escapes of Starlark
					if r.pos+1 >= len(r.src) {
						r.fail("\" is not closed")
					}
					s, err := strconv.Unquote(`"` + r.src[r.pos:r.pos+2] + `"`)
					if err != nil {
						r.fail("unknown escape %s", r.src[r.pos:r.pos+2])
					}
					lit.WriteString(s)
					r.pos += 2
					continue
				}
				r.piece(&lit, flush, &parts)
			}
		case c == '\\':
			r.fail("quote the word instead of \\")
		case instead[c] != "":
			r.fail("%c is not special here: %s", c, instead[c])
		default:
			r.piece(&lit, flush, &parts)
		}
	}
	flush()
	if len(parts) == 0 {
		return `""`
	}
	if len(parts) == 1 {
		if parts[0][0] == '(' && !quoted {
			return "_splice" + parts[0]
		}
		if parts[0][0] == '"' {
			return parts[0]
		}
	}
	return "_word(" + strings.Join(parts, ", ") + ")"
}

// piece reads one character or one {expr}. {{ and }} are braces
func (r *rewriter) piece(lit *strings.Builder, flush func(), parts *[]string) {
	c := r.src[r.pos]
	if (c == '{' || c == '}') && strings.HasPrefix(r.src[r.pos+1:], string(c)) {
		lit.WriteByte(c)
		r.pos += 2
		return
	}
	if c == '}' {
		r.fail("single }: write }}")
	}
	if c != '{' {
		lit.WriteByte(c)
		r.pos++
		return
	}
	flush()
	r.pos++
	from, depth := r.pos, 0
	for {
		if r.eof() {
			r.pos = from
			r.fail("{ is not closed")
		}
		switch c := r.src[r.pos]; {
		case c == '"' || c == '\'':
			r.str()
			continue
		case strings.IndexByte("([{", c) >= 0:
			depth++
		case c == '}' && depth == 0:
			expr := r.src[from:r.pos]
			if strings.TrimSpace(expr) == "" {
				r.fail("empty {}: write {{}}")
			}
			out, err := rewriteAt(r.file, expr, r.line+strings.Count(r.src[:from], "\n"), false)
			if err != nil {
				panic(err)
			}
			*parts = append(*parts, "("+out+")")
			r.pos++
			return
		case strings.IndexByte(")]}", c) >= 0:
			depth--
		}
		r.pos++
	}
}
