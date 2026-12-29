package main

import (
	"encoding/json"
	"errors"
	"fmt"
	"maps"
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
// the same faults and lower-case variables that nobody sets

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
	names  map[string]bool
	fields map[string]map[string]bool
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
	f := &starFile{names: map[string]bool{}, fields: map[string]map[string]bool{}}
	k.files[file] = f
	src, err := os.ReadFile(file)
	if err == nil {
		f.tree, err = options.Parse(file, src, 0)
	}
	if f.err = err; err != nil {
		return f
	}
	syntax.Walk(f.tree, func(n syntax.Node) bool {
		switch n := n.(type) {
		case *syntax.DefStmt:
			f.names[n.Name.Name] = true
			return false
		case *syntax.LambdaExpr, *syntax.Comprehension:
			return false
		case *syntax.ForStmt:
			bound(n.Vars, f.names)
		case *syntax.AssignStmt:
			bound(n.LHS, f.names)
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

func bound(e syntax.Expr, names map[string]bool) {
	switch e := e.(type) {
	case *syntax.Ident:
		names[e.Name] = true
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
	return f.names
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
	mods := map[string]map[string]bool{}
	if n := shellName(file); identRe.MatchString(n) {
		mods[n] = k.module(file)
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
			mods[shellName(p)] = k.module(p)
			for i, from := range n.From {
				if !g.names[from.Name] {
					k.report("%s: %s has no %s", from.NamePos, name, from.Name)
				} else if fields := g.fields[from.Name]; fields != nil {
					structs[n.To[i].Name] = fields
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
			id, ok := n.Fn.(*syntax.Ident)
			if !ok || len(n.Args) == 0 || !slices.Contains([]string{"sh", "sh_out", "sh_ok", "sh_result"}, id.Name) {
				break
			}
			s, line, ok := text(n.Args[0])
			if !ok {
				break
			}
			at := func(l int) string {
				if line < 0 {
					return id.NamePos.String()
				}
				return fmt.Sprintf("%s:%d", file, line+l-1)
			}
			vars, open := named(n.Args[1:])
			vars["out"] = true
			k.shell(s, at, mods, vars, open)
		}
		return true
	})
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

// shell looks at one text. at gives the place of a line, open says that more variables can be there
func (k *checker) shell(s string, at func(int) string, mods map[string]map[string]bool, vars map[string]bool, open bool) {
	l, err := parseShell("text", s)
	if err != nil {
		var e *shellError
		if errors.As(err, &e) {
			k.report("%s: %s", at(e.line), e.msg)
		} else {
			k.report("%s: %v", at(1), err)
		}
		return
	}
	set := maps.Clone(vars)
	maps.Copy(set, setIn(l))
	walk(l, func(c *simple) {
		if len(c.words) == 0 {
			return
		}
		name, _ := c.words[0].literal()
		if m := dashedRe.FindStringSubmatch(name); m != nil {
			if why := wrongCall(mods, m[1], m[2]); why != "" {
				k.report("%s: %s", at(c.line), why)
			}
		}
	})
	if !open {
		reads(l, func(w *word, name string) {
			if lowerRe.MatchString(name) && !set[name] {
				k.report("%s: nobody sets $%s", at(w.line), name)
			}
		})
	}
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

// setIn has the variables that a text sets: x=y, export and for
func setIn(l *list) map[string]bool {
	out := map[string]bool{}
	var in func(l *list)
	command := func(c command) {
		switch c := c.(type) {
		case *simple:
			if len(c.words) == 0 || c.export {
				for _, a := range c.assigns {
					if a.val != nil {
						out[a.name] = true
					}
				}
			}
		case *ifCmd:
			for i := range c.conds {
				in(c.conds[i])
				in(c.bodies[i])
			}
			in(c.other)
		case *forCmd:
			out[c.name] = true
			in(c.body)
		case *caseCmd:
			for _, b := range c.bodies {
				in(b)
			}
		}
	}
	in = func(l *list) {
		if l == nil {
			return
		}
		for _, a := range l.items {
			for _, p := range a.pipes {
				for _, c := range p.cmds {
					command(c)
				}
			}
		}
		walkWords(l, func(w *word) { substitutions(w, in) })
	}
	in(l)
	return out
}

// substitutions calls f for each $( ) in a word
func substitutions(w *word, f func(*list)) {
	if w == nil {
		return
	}
	for _, p := range w.parts {
		if p.list != nil {
			f(p.list)
		}
		substitutions(p.arg, f)
	}
}

// reads calls f for each variable that a text reads. ${x:-y} asks if x is set, so it is no fault
func reads(l *list, f func(w *word, name string)) {
	var in func(w *word)
	in = func(w *word) {
		if w == nil {
			return
		}
		for _, p := range w.parts {
			if p.kind == pVar && p.op != '-' {
				f(w, p.s)
			}
			if p.list != nil {
				walkWords(p.list, in)
			}
			in(p.arg)
		}
	}
	walkWords(l, in)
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
		vars := map[string]bool{}
		for _, n := range slices.Concat(phaseVars, p.Env) {
			vars[n] = true
		}
		type inline struct{ Name, Run string }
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
						vars[a.name] = vars[a.name] || c.export
					}
				})
			}
		}
		for _, t := range texts {
			at := func(l int) string {
				line := ""
				if ls := strings.Split(t.Run, "\n"); l > 0 && l <= len(ls) {
					line = ": " + short(strings.TrimSpace(ls[l-1]), 100)
				}
				return fmt.Sprintf("phase %s, line %d%s", t.Name, l, line)
			}
			one := &checker{}
			one.shell(t.Run, at, mods, vars, false)
			for _, f := range one.bad {
				k.add(p.Package, p.Platform, f.msg)
			}
		}
	}
	return nil
}
