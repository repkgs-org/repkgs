package main

import (
	"encoding/json"
	"errors"
	"fmt"
	"maps"
	"math"
	"os"
	"path/filepath"
	"regexp"
	"slices"
	"strings"

	"go.starlark.net/resolve"
	"go.starlark.net/starlark"
	"go.starlark.net/syntax"
)

// rig check: it runs nothing. It finds wrong syntax, names that nobody defines, names that a loaded file
// does not have, fields that a struct of a loaded file or the build `c` does not have, and in shell text
// the same faults, variables that nobody sets, a list where one word stands, and quotes that change nothing

type checker struct {
	path  []string
	known starlark.StringDict
	files map[string]*starFile
	bad   []fault
}

// fault is a message, for a phase with the package and the platforms that have it
type fault struct {
	pkg, msg  string
	platforms []string
}

// starFile is what other files see of a file
type starFile struct {
	tree *syntax.File
	err  error
	// the names of its top level, and the fields of those that are a struct
	names  map[string]nameKind
	fields map[string]map[string]bool
	texts  []textFault
}

// buildFields has the fields of `c`, as builder/prepare.star makes it
var buildFields = strings.Fields("spec options set_spec out dest src build deps roots platform njobs testsRun cache")

// phaseVars are the variables that builder/main.star gives to an inline phase, and $out
var phaseVars = strings.Fields("src build njobs testsRun cache out")

func checkAll(path, args []string) []string {
	k := &checker{path: path, known: universe(), files: map[string]*starFile{}}
	k.known["args"] = none
	if args[0] == "--phases" {
		for _, file := range args[1:] {
			if err := k.phases(file); err != nil {
				k.report("%s: %v", file, err)
			}
		}
		return k.lines()
	}
	for _, file := range args {
		k.file(file)
	}
	return k.lines()
}

func (k *checker) report(format string, a ...any) { k.add("", "", fmt.Sprintf(format, a...)) }

// add keeps a fault once, with all its platforms
func (k *checker) add(pkg, platform, msg string) {
	i := slices.IndexFunc(k.bad, func(f fault) bool { return f.pkg == pkg && f.msg == msg })
	if i < 0 {
		i = len(k.bad)
		k.bad = append(k.bad, fault{pkg: pkg, msg: msg})
	}
	if !slices.Contains(k.bad[i].platforms, platform) {
		k.bad[i].platforms = append(k.bad[i].platforms, platform)
	}
}

func (k *checker) lines() (out []string) {
	for _, f := range k.bad {
		if f.pkg != "" {
			f.msg = fmt.Sprintf("%s (%s): %s", f.pkg, strings.Join(f.platforms, " "), f.msg)
		}
		out = append(out, f.msg)
	}
	return out
}

// read parses a file and looks what its top level has
func (k *checker) read(file string) *starFile {
	if f := k.files[file]; f != nil {
		return f
	}
	f := &starFile{names: map[string]nameKind{}, fields: map[string]map[string]bool{}}
	k.files[file] = f
	src, err := os.ReadFile(file)
	if err == nil {
		f.tree, err = options.Parse(file, src, 0)
	}
	if f.err = err; err != nil {
		return f
	}
	_, f.texts = bindNames(f.tree)
	for _, s := range f.tree.Stmts {
		if _, ok := s.(*syntax.LoadStmt); !ok {
			assigned(s, f.names)
		}
	}
	syntax.Walk(f.tree, func(n syntax.Node) bool {
		switch n := n.(type) {
		case *syntax.DefStmt, *syntax.LambdaExpr, *syntax.Comprehension:
			return false
		case *syntax.AssignStmt:
			if id, ok := n.LHS.(*syntax.Ident); ok {
				if fields := structFields(n.RHS); fields != nil {
					f.fields[id.Name] = fields
				}
			}
		}
		return true
	})
	return f
}

func bound(e syntax.Expr, names map[string]nameKind) {
	switch e := e.(type) {
	case *syntax.Ident:
		names[e.Name] = byValue
	case *syntax.ParenExpr:
		bound(e.X, names)
	case *syntax.TupleExpr:
		for _, x := range e.List {
			bound(x, names)
		}
	case *syntax.ListExpr:
		for _, x := range e.List {
			bound(x, names)
		}
	}
}

// structFields: the names in struct(a = …). nil: it is no such call, or has a **
func structFields(e syntax.Expr) map[string]bool {
	c, ok := e.(*syntax.CallExpr)
	if !ok {
		return nil
	}
	if f, ok := c.Fn.(*syntax.Ident); !ok || f.Name != "struct" {
		return nil
	}
	names, open := named(c.Args)
	if open {
		return nil
	}
	return names
}

// named: the names of the arguments. open: a ** can bring others
func named(args []syntax.Expr) (names map[string]bool, open bool) {
	names = map[string]bool{}
	for _, a := range args {
		switch a := a.(type) {
		case *syntax.BinaryExpr:
			if id, ok := a.X.(*syntax.Ident); ok && a.Op == syntax.EQ {
				names[id.Name] = true
			}
		case *syntax.UnaryExpr:
			if a.Op != syntax.STARSTAR {
				continue
			}
			d, ok := a.X.(*syntax.DictExpr)
			if !ok {
				open = true
				continue
			}
			for _, e := range d.List {
				if s, _, ok := text(e.(*syntax.DictEntry).Key); ok {
					names[s] = true
				} else {
					open = true
				}
			}
		}
	}
	return names, open
}

// text: a string that stands in the file, also in parts with +. line is where its first line is, or
// -1 when the lines of the text are not those of the file
func text(e syntax.Expr) (s string, line int, ok bool) {
	switch e := e.(type) {
	case *syntax.ParenExpr:
		return text(e.X)
	case *syntax.Literal:
		s, ok = e.Value.(string)
		if line = int(e.TokenPos.Line); strings.Count(e.Raw, "\n") != strings.Count(s, "\n") {
			line = -1
		}
		return s, line, ok
	case *syntax.BinaryExpr:
		a, _, ok1 := text(e.X)
		b, _, ok2 := text(e.Y)
		return a + b, -1, ok1 && ok2 && e.Op == syntax.PLUS
	}
	return "", 0, false
}

// module: what shell text can call in a file. nil: nobody knows without running it
func (k *checker) module(file string) map[string]bool {
	f := k.read(file)
	if f.err != nil {
		return nil
	}
	if fields := f.fields[shellName(file)]; fields != nil {
		return fields
	}
	names := map[string]bool{}
	for n := range f.names {
		names[n] = true
	}
	return names
}

func (k *checker) file(file string) {
	f := k.read(file)
	if f.err != nil {
		k.report("%v", f.err)
		return
	}
	// it also binds each name to its place
	if _, err := starlark.FileProgram(f.tree, k.known.Has); err != nil {
		var list resolve.ErrorList
		if !errors.As(err, &list) {
			k.report("%v", err)
		}
		for _, e := range list {
			k.report("%v", e)
		}
		return
	}
	for _, x := range f.texts {
		if x.err != nil {
			k.report("%s", x.err.from(placeIn(x.call)))
		} else {
			k.report("%s: %s", x.pos, x.msg)
		}
	}
	// what a phase writes, and what sh() has in its place. "": a struct of this file
	here := map[string]string{}
	for m, fields := range f.fields {
		for x := range fields {
			here[m+"."+x] = ""
		}
	}
	for n, k := range f.names {
		if k == byDef {
			here[shellName(file)+"."+n] = n
		}
	}
	// the names from load that are a struct
	structs := map[string]map[string]bool{}
	maps.Copy(structs, f.fields)
	l := &loader{path: k.path}
	builds := map[*syntax.Ident]bool{} // the parameters c
	param := func(params []syntax.Expr) {
		for _, p := range params {
			if id, ok := p.(*syntax.Ident); ok && id.Name == "c" {
				builds[id] = true
			}
		}
	}
	syntax.Walk(f.tree, func(n syntax.Node) bool {
		switch n := n.(type) {
		case *syntax.LoadStmt:
			name := n.ModuleName()
			if name == hostModule {
				for _, from := range n.From {
					if !host().Has(from.Name) {
						k.report("%s: %s has no %s", from.NamePos, name, from.Name)
					}
				}
				break
			}
			p, err := l.find(file, name)
			if err != nil {
				k.report("%s: %v", n.Load, err)
				break
			}
			g := k.read(p)
			if g.err != nil {
				k.report("%v", g.err)
				break
			}
			for i, from := range n.From {
				if g.names[from.Name] == 0 {
					k.report("%s: %s has no %s", from.NamePos, name, from.Name)
					continue
				}
				to := n.To[i].Name
				here[shellName(p)+"."+from.Name] = to
				if fields := g.fields[from.Name]; fields != nil {
					structs[to] = fields
					for x := range fields {
						if from.Name == shellName(p) {
							here[from.Name+"."+x] = to + "." + x
						}
					}
				}
			}
		case *syntax.DefStmt:
			param(n.Params)
		case *syntax.LambdaExpr:
			param(n.Params)
		}
		return true
	})
	syntax.Walk(f.tree, func(n syntax.Node) bool {
		switch n := n.(type) {
		case *syntax.DotExpr:
			id, ok := n.X.(*syntax.Ident)
			if !ok {
				break
			}
			b, ok := id.Binding.(*resolve.Binding)
			if !ok {
				break
			}
			if (b.Scope == resolve.Global || b.First != nil && k.loaded(f.tree, b.First)) && structs[id.Name] != nil && !structs[id.Name][n.Name.Name] {
				k.report("%s: %s has no %s", n.Name.NamePos, id.Name, n.Name.Name)
			}
			if b.First != nil && builds[b.First] && !slices.Contains(buildFields, n.Name.Name) {
				k.report("%s: the build c has no %s", n.Name.NamePos, n.Name.Name)
			}
		case *syntax.CallExpr:
			s, _, ok := shellCall(n)
			if !ok || !ofRig(n.Fn.(*syntax.Ident)) {
				break
			}
			mods := map[string]map[string]bool{}
			for _, a := range n.Args {
				if a, ok := a.(*syntax.BinaryExpr); ok && a.Op == syntax.EQ {
					if m, ok := strings.CutPrefix(a.X.(*syntax.Ident).Name, commandMark); ok && structs[m] != nil {
						mods[m] = structs[m]
					}
				}
			}
			l := k.shell(s, placeIn(n), mods, true)
			commandNames(l, func(w *word, name string) {
				mod, fn, dotted := strings.Cut(name, ".")
				mod = strings.ReplaceAll(mod, "-", "_")
				right := mod + "." + strings.ReplaceAll(fn, "-", "_")
				to, ok := here[right]
				var msg string
				switch {
				case !dotted || !ok && mods[mod] == nil:
					return
				case mods[mod] != nil:
					if strings.HasPrefix(name, mod+".") {
						return // shell looks at these
					}
					msg = "write " + right
				case to == "":
					msg = fmt.Sprintf("%s is made in this file: write the name of the function", mod)
				case to == right:
					msg = fmt.Sprintf("%s has another value here", mod)
				default:
					msg = fmt.Sprintf("only a phase writes %s: here it is %s", right, to)
				}
				e := &shellError{text: s, pos: w.pos, end: w.end, msg: msg + " (a program with this name: `command " + name + "`)"}
				k.report("%s", e.from(placeIn(n)))
			})
		}
		return true
	})
}

// ofRig: the file has no function or value of its own with this name
func ofRig(id *syntax.Ident) bool {
	b, ok := id.Binding.(*resolve.Binding)
	return !ok || b.Scope == resolve.Predeclared || b.Scope == resolve.Universal
}

// placeIn gives the place in the file for a line of the text of a call
func placeIn(n *syntax.CallExpr) func(int) string {
	pos := n.Fn.(*syntax.Ident).NamePos
	_, line, _ := shellCall(n)
	return func(l int) string {
		if line < 0 {
			return pos.String()
		}
		return fmt.Sprintf("%s:%d", pos.Filename(), line+l-1)
	}
}

// from is Error with another name for the place
func (e *shellError) from(at func(int) string) string {
	return at(lineAt(e.text, e.pos)) + ": " + e.msg + markAt(e.text, e.pos, e.end)
}

// loaded: the name comes from a load of the file
func (k *checker) loaded(f *syntax.File, id *syntax.Ident) (yes bool) {
	for _, s := range f.Stmts {
		if l, ok := s.(*syntax.LoadStmt); ok && slices.Contains(l.To, id) {
			yes = true
		}
	}
	return yes
}

var (
	lowerRe  = regexp.MustCompile(`^[a-z]`)
	dashedRe = regexp.MustCompile(`^([A-Za-z_][A-Za-z0-9_]*)\.([A-Za-z_][A-Za-z0-9_-]*)$`)
)

// shell looks at one text and gives its tree. at gives the place of a line, one says that it is of Starlark
func (k *checker) shell(s string, at func(int) string, mods map[string]map[string]bool, one bool) *list {
	fault := func(err error) {
		var e *shellError
		if errors.As(err, &e) {
			k.report("%s", e.from(at))
		} else {
			k.report("%s: %v", at(1), err)
		}
	}
	l, err := parseShell("text", s)
	if err != nil {
		fault(err)
		return nil
	}
	if one {
		if err := onePipe("text", s, l); err != nil {
			fault(err)
		}
	}
	for _, e := range needless(s) {
		fault(e)
	}
	walk(l, func(c *simple) {
		if len(c.words) == 0 {
			return
		}
		name, _ := c.words[0].literal()
		if m := dashedRe.FindStringSubmatch(name); m != nil {
			if why := wrongCall(mods, m[1], m[2]); why != "" {
				fault(&shellError{text: s, pos: c.words[0].pos, end: c.words[0].end, msg: why})
			}
		}
	})
	return l
}

// kind of a variable: what `$x` can be. A name that is a word at one place and a list at another is both
type kind int

const (
	oneWord kind = 1 << iota
	manyWords
)

// variables looks at each $x of a phase. known has what the phase gets, env those of them in the environment
func (k *checker) variables(s string, l *list, at func(int) string, known map[string]kind, env map[string]bool) {
	kinds := maps.Clone(known)
	for n, v := range setIn(l) {
		kinds[n] |= v
	}
	fault := func(w *word, format string, a ...any) {
		k.report("%s", (&shellError{text: s, pos: w.pos, end: w.end, msg: fmt.Sprintf(format, a...)}).from(at))
	}
	reads(l, func(w *word, name string) {
		if kinds[name] == 0 && lowerRe.MatchString(name) {
			fault(w, "nobody sets $%s", name)
		}
		if kinds[name] == manyWords && w.alone() == "" {
			fault(w, "%s is a list, so it stands alone and without quotes: write $%s", name, name)
		}
	})
	deep(l, func(l *list) {
		each(l, func(c *simple) {
			for _, a := range c.assigns {
				name := &word{pos: a.pos, end: a.pos + len(a.name)}
				switch {
				case a.val != nil && kinds[a.val.alone()] == manyWords:
					fault(a.val, "%s", listAsOne(a.name, a.val.alone(), c.export || len(c.words) > 0 || env[a.name]))
				case a.isList && env[a.name]:
					fault(name, "the environment has %s, and its values are one text: use another name for the list", a.name)
				case a.val == nil && !a.isList && kinds[a.name] == manyWords:
					fault(name, "export: %s is a list, and the environment has only one text for a name", a.name)
				}
			}
		}, func(w *word, one bool) {
			if one && w != nil && kinds[w.alone()] == manyWords {
				fault(w, "%s is a list, and here stands one word", w.alone())
			}
		}, func(c *forCmd) {
			if len(c.words) == 1 && kinds[c.words[0].alone()] == oneWord {
				fault(c.words[0], "$%s is one word, so this `for` runs one time: use a list, as in for x in (a b)", c.words[0].alone())
			}
		})
	})
}

// wrongCall says what is wrong with mod.fn. A name of no module is a program
func wrongCall(mods map[string]map[string]bool, mod, fn string) string {
	fns, ok := mods[mod]
	switch {
	case !ok:
		return ""
	case strings.Contains(fn, "-"):
		return fmt.Sprintf("%s.%s: write %s.%s", mod, fn, mod, strings.ReplaceAll(fn, "-", "_"))
	case strings.HasPrefix(fn, "_"):
		return fmt.Sprintf("%s.%s: a function with _ is only for its own file", mod, fn)
	case fns != nil && !fns[fn]:
		return fmt.Sprintf("the module %s has no %s", mod, fn)
	}
	return ""
}

// setIn has the variables that a text sets: x=y, x=(y), export and for
func setIn(l *list) map[string]kind {
	out := map[string]kind{}
	deep(l, func(l *list) {
		each(l, func(c *simple) {
			if len(c.words) > 0 && !c.export {
				return
			}
			for _, a := range c.assigns {
				if a.isList {
					out[a.name] |= manyWords
				} else if a.val != nil {
					out[a.name] |= oneWord
				}
			}
		}, func(*word, bool) {}, func(c *forCmd) { out[c.name] |= oneWord })
	})
	return out
}

// deep calls f for the list and for each $( ) in it
func deep(l *list, f func(*list)) {
	f(l)
	walkWords(l, func(w *word) {
		if w == nil {
			return
		}
		for _, p := range w.parts {
			if p.list != nil {
				deep(p.list, f)
			}
		}
	})
}

// reads calls f for each variable that a text reads
func reads(l *list, f func(w *word, name string)) {
	deep(l, func(l *list) {
		walkWords(l, func(w *word) {
			if w == nil {
				return
			}
			for _, p := range w.parts {
				if p.kind == pVar {
					f(w, p.s)
				}
			}
		})
	})
}

// checkPackage is one entry of the JSON that nix/checks.nix writes
type checkPackage struct {
	Package, Platform string
	Env               []string
	Modules           map[string]string
	Phases            []json.RawMessage
}

// phases checks the list of phases of each package
func (k *checker) phases(file string) error {
	src, err := os.ReadFile(file)
	if err != nil {
		return err
	}
	var all []checkPackage
	if err := json.Unmarshal(src, &all); err != nil {
		return err
	}
	if len(all) == 0 {
		return errors.New("no package in it")
	}
	for _, p := range all {
		mods := map[string]map[string]bool{}
		for name, path := range p.Modules {
			if f := k.read(filepath.Clean(path)); f.err != nil {
				k.report("%s: %v", p.Package, f.err)
			}
			mods[strings.ReplaceAll(name, "-", "_")] = k.module(filepath.Clean(path))
		}
		vars, env := map[string]kind{}, map[string]bool{}
		for _, n := range slices.Concat(phaseVars, p.Env) {
			vars[n] = oneWord
		}
		for _, n := range p.Env {
			env[n] = true
		}
		type inline struct {
			Name, Run string
			Vars      map[string]any
		}
		var texts []inline
		for _, raw := range p.Phases {
			var name string
			if json.Unmarshal(raw, &name) == nil {
				mod, fn, _ := strings.Cut(strings.ReplaceAll(name, "-", "_"), ".")
				why := wrongCall(mods, mod, fn)
				if _, ok := mods[mod]; !ok {
					why = fmt.Sprintf("no build system in uses and no module has the name %s", mod)
				}
				if why != "" {
					k.add(p.Package, p.Platform, fmt.Sprintf("phase %s: %s", name, why))
				}
				continue
			}
			var t inline
			if err := json.Unmarshal(raw, &t); err != nil {
				return fmt.Errorf("%s: a phase is a name, or has name and run: %w", p.Package, err)
			}
			texts = append(texts, t)
			// a later phase sees what an earlier one exports
			if l, err := parseShell("text", t.Run); err == nil {
				walk(l, func(c *simple) {
					for _, a := range c.assigns {
						if c.export && a.val != nil {
							vars[a.name], env[a.name] = oneWord, true
						}
					}
				})
			}
		}
		for _, t := range texts {
			at := func(l int) string { return fmt.Sprintf("phase %s, line %d", t.Name, l) }
			one := &checker{}
			known := maps.Clone(vars)
			for n, v := range t.Vars {
				items, isList := v.([]any)
				if !isList {
					items = []any{v}
				}
				for _, x := range items {
					switch f, isNumber := x.(float64); x.(type) {
					case string, bool:
					default:
						if !isNumber || f != math.Trunc(f) {
							one.report("phase %s: vars.%s is no string, int, bool, or a list of them", t.Name, n)
						}
					}
				}
				switch {
				case !identRe.MatchString(n):
					one.report("phase %s: vars has %q, which is no name", t.Name, n)
				case known[n] != 0:
					one.report("phase %s: vars has %s, and the phase has it already", t.Name, n)
				case isList:
					known[n] = manyWords
				default:
					known[n] = oneWord
				}
			}
			if l := one.shell(t.Run, at, mods, false); l != nil {
				one.variables(t.Run, l, at, known, env)
			}
			for _, f := range one.bad {
				k.add(p.Package, p.Platform, f.msg)
			}
		}
	}
	return nil
}
