package main

import (
	"errors"
	"fmt"
	"regexp"
	"slices"
	"strconv"
	"strings"
	"unicode/utf8"

	"github.com/BurntSushi/toml"
	"go.starlark.net/starlark"
)

// tomlOrder has the keys of each table in the order of the file. The name of a table is its path, with
// the number of the entry for a [[table]]. Tables in an array of one line have no number: they share one
// order
type tomlOrder map[string][]string

const tomlSep = "\x00"

// The value says what is a [[table]]: md.Type knows only the last type of a path, and the next entry of a
// list can have another one. The library loses a.b in "a.b = 1", "a.c = 2" when an entry before has a list
// as a: that is an error here
func orderOf(md toml.MetaData, m map[string]any) (tomlOrder, error) {
	o := tomlOrder{}
	count := map[string]int{} // how many [[table]] with this path came
	for _, key := range md.Keys() {
		at := ""
		in := m // the table that has k, nil in an array of one line
		for i, k := range key {
			if !slices.Contains(o[at], k) {
				o[at] = append(o[at], k)
			}
			if _, ok := in[k]; in != nil && !ok {
				return nil, fmt.Errorf("toml: lost the key %s", key)
			}
			at += tomlSep + k
			switch v := in[k].(type) {
			case map[string]any:
				in = v
			case []map[string]any:
				if i == len(key)-1 {
					count[at]++
				}
				n := count[at] - 1
				at += tomlSep + "#" + strconv.Itoa(n)
				in = v[n]
			default:
				in = nil
			}
		}
	}
	return o, nil
}

func (o tomlOrder) value(at string, v any) (starlark.Value, error) {
	switch v := v.(type) {
	case map[string]any:
		d := starlark.NewDict(len(v))
		for _, k := range o[at] {
			if e, ok := v[k]; ok {
				e, err := o.value(at+tomlSep+k, e)
				if err != nil {
					return nil, err
				}
				d.SetKey(starlark.String(k), e)
			}
		}
		if d.Len() != len(v) {
			return nil, fmt.Errorf("toml: lost a key of %q", at)
		}
		return d, nil
	case []map[string]any:
		out := make([]starlark.Value, len(v))
		for i, e := range v {
			var err error
			if out[i], err = o.value(at+tomlSep+"#"+strconv.Itoa(i), e); err != nil {
				return nil, err
			}
		}
		return starlark.NewList(out), nil
	case []any:
		out := make([]starlark.Value, len(v))
		for i, e := range v {
			var err error
			if out[i], err = o.value(at, e); err != nil {
				return nil, err
			}
		}
		return starlark.NewList(out), nil
	}
	return fromGo(v)
}

func fromTOML(s string) (starlark.Value, error) {
	var m map[string]any
	md, err := toml.Decode(s, &m)
	if err != nil {
		return nil, err
	}
	if m == nil {
		m = map[string]any{}
	}
	o, err := orderOf(md, m)
	if err != nil {
		return nil, err
	}
	return o.value("", m)
}

var bareKey = regexp.MustCompile(`^[A-Za-z0-9_-]+$`)

func tomlString(s string) string {
	// a pattern stays readable
	if strings.ContainsAny(s, `"\\`) && !strings.ContainsFunc(s, func(r rune) bool { return r == '\'' || r < 0x20 || r == 0x7f }) {
		return "'" + s + "'"
	}
	var b strings.Builder
	b.WriteByte('"')
	for _, r := range s {
		switch {
		case r == '"' || r == '\\':
			b.WriteByte('\\')
			b.WriteRune(r)
		case r == '\n':
			b.WriteString(`\n`)
		case r == '\t':
			b.WriteString(`\t`)
		case r < 0x20 || r == 0x7f:
			fmt.Fprintf(&b, `\u%04X`, r)
		default:
			b.WriteRune(r)
		}
	}
	b.WriteByte('"')
	return b.String()
}

func tomlKey(v starlark.Value) (string, error) {
	k, ok := v.(starlark.String)
	if !ok {
		return "", fmt.Errorf("toml: key is %s, want string", v.Type())
	}
	if bareKey.MatchString(string(k)) {
		return string(k), nil
	}
	return tomlString(string(k)), nil
}

// tomlTables: a list that becomes [[tables]]
func tomlTables(v starlark.Value) bool {
	l, ok := v.(starlark.Sequence)
	if _, dict := v.(*starlark.Dict); !ok || dict || l.Len() == 0 {
		return false
	}
	for e := range starlark.Elements(l) {
		if _, ok := e.(*starlark.Dict); !ok {
			return false
		}
	}
	return true
}

func onlyTables(d *starlark.Dict) bool {
	for _, v := range d.Items() {
		if _, ok := v[1].(*starlark.Dict); !ok && !tomlTables(v[1]) {
			return false
		}
	}
	return d.Len() > 0
}

// tomlValue writes a value in one line
func tomlValue(b *strings.Builder, v starlark.Value) error {
	switch v := v.(type) {
	case starlark.String:
		if !utf8.ValidString(string(v)) {
			return errors.New("toml: a string is no UTF-8")
		}
		b.WriteString(tomlString(string(v)))
	case starlark.Bool:
		fmt.Fprint(b, bool(v))
	case starlark.Int:
		if _, ok := v.Int64(); !ok {
			return fmt.Errorf("toml: cannot write %s", v)
		}
		b.WriteString(v.String())
	case starlark.Float:
		s := strconv.FormatFloat(float64(v), 'g', -1, 64)
		switch {
		case s == "NaN" || s == "+Inf" || s == "-Inf":
			s = strings.ToLower(s)
		case !strings.ContainsAny(s, ".e"):
			s += ".0"
		}
		b.WriteString(s)
	case *starlark.Dict:
		b.WriteString("{")
		for i, kv := range v.Items() {
			k, err := tomlKey(kv[0])
			if err != nil {
				return err
			}
			b.WriteString([]string{" ", ", "}[min(i, 1)] + k + " = ")
			if err := tomlValue(b, kv[1]); err != nil {
				return fmt.Errorf("%w (in %s)", err, k)
			}
		}
		if v.Len() > 0 {
			b.WriteString(" ")
		}
		b.WriteString("}")
	case starlark.Iterable:
		b.WriteString("[")
		n := 0
		for e := range starlark.Elements(v) {
			if n++; n > 1 {
				b.WriteString(", ")
			}
			if err := tomlValue(b, e); err != nil {
				return err
			}
		}
		b.WriteString("]")
	default:
		return fmt.Errorf("toml: cannot write %s", v)
	}
	return nil
}

// tomlLine is a key or a head of a table in an old text
type tomlLine struct {
	lead  string // the comments before it
	raw   string // its lines, with the comment after it
	value string // the value as tomlValue writes it, "" for a head or a dotted key
	head  bool   // [table] or [[table]]
}

// tomlLines finds the lines of each key and each table, and what stands after all of them. The names of
// the paths are those of tomlOrder
func tomlLines(text string) (map[string]tomlLine, string, error) {
	out := map[string]tomlLine{}
	count := map[string]int{}
	table, lead, open := "", "", ""
	for _, l := range strings.SplitAfter(text, "\n") {
		if t := strings.TrimSpace(l); open == "" && (t == "" || t[0] == '#') {
			if t != "" || lead != "" {
				lead += t + "\n"
			}
			continue
		}
		open += l
		var m map[string]any
		md, err := toml.Decode(open, &m)
		if err != nil {
			continue // a value with more lines
		}
		line := tomlLine{lead: lead, raw: strings.TrimSpace(open) + "\n"}
		head := strings.HasPrefix(line.raw, "[")
		line.head = head
		at := table
		if head {
			at = ""
		}
		// the first key is all of the line: those of an inline table come after it
		key := md.Keys()[0]
		for i, k := range key {
			at += tomlSep + k
			if head && md.Type(key[:i+1]...) == "ArrayHash" {
				count[at]++
			}
			if n := count[at]; head && n > 0 {
				at += tomlSep + "#" + strconv.Itoa(n-1)
			}
		}
		if head {
			table = at
		} else if len(key) == 1 {
			o, err := orderOf(md, m)
			if err != nil {
				return nil, "", err
			}
			v, err := o.value(tomlSep+key[0], m[key[0]])
			if err != nil {
				return nil, "", err
			}
			var b strings.Builder
			if err := tomlValue(&b, v); err != nil {
				return nil, "", err
			}
			line.value = b.String()
		}
		out[at] = line
		lead, open = "", ""
	}
	if open != "" {
		return nil, "", fmt.Errorf("toml: like: cannot read %q", open)
	}
	if lead != "" {
		lead = strings.TrimRight(lead, "\n") + "\n"
	}
	return out, lead, nil
}

type tomlWriter struct {
	strings.Builder
	old map[string]tomlLine
}

// table writes the lines of a table: first the values, then the tables in it. at is its path in old
func (w *tomlWriter) table(name, at string, d *starlark.Dict) error {
	type sub struct {
		key string
		at  string
		v   starlark.Value
	}
	var tables []sub
	for _, kv := range d.Items() {
		k, err := tomlKey(kv[0])
		if err != nil {
			return err
		}
		at := at + tomlSep + string(kv[0].(starlark.String))
		old := w.old[at]
		_, isTable := kv[1].(*starlark.Dict)
		isTable = isTable || tomlTables(kv[1])
		var b strings.Builder
		if !isTable || old.value != "" {
			if err := tomlValue(&b, kv[1]); err != nil {
				return fmt.Errorf("%w (in %s)", err, k)
			}
		}
		switch {
		case old.value != "" && old.value == b.String():
			w.WriteString(old.lead + old.raw)
		case isTable:
			tables = append(tables, sub{k, at, kv[1]})
		default:
			w.WriteString(old.lead + k + " = " + b.String() + "\n")
		}
	}
	for _, t := range tables {
		name := strings.TrimPrefix(name+"."+t.key, ".")
		one := func(head, at string, d starlark.Value) error {
			old := w.old[at]
			// [a.b] makes a too
			if !old.head && head[1] != '[' && onlyTables(d.(*starlark.Dict)) {
				return w.table(name, at, d.(*starlark.Dict))
			}
			if w.Len() > 0 {
				w.WriteString("\n")
			}
			if !old.head {
				old.raw = head + "\n"
			}
			w.WriteString(old.lead + old.raw)
			return w.table(name, at, d.(*starlark.Dict))
		}
		if _, ok := t.v.(*starlark.Dict); ok {
			if err := one("["+name+"]", t.at, t.v); err != nil {
				return err
			}
			continue
		}
		i := 0
		for e := range starlark.Elements(t.v.(starlark.Iterable)) {
			if err := one("[["+name+"]]", t.at+tomlSep+"#"+strconv.Itoa(i), e); err != nil {
				return err
			}
			i++
		}
	}
	return nil
}

// toTOML keeps the order of the keys, as toJSON does. like is the old text of the file: what has the same
// value keeps its lines, and the comments stay
func toTOML(d *starlark.Dict, like string) (string, error) {
	old, rest, err := tomlLines(like)
	if err != nil {
		return "", err
	}
	w := &tomlWriter{old: old}
	err = w.table("", "", d)
	return w.String() + rest, err
}
