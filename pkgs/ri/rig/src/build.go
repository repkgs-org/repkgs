package main

import (
	"bytes"
	"encoding/xml"
	"errors"
	"fmt"
	"io"
	"io/fs"
	"maps"
	"os"
	"path/filepath"
	"runtime"
	"slices"
	"strings"
	"sync/atomic"
	"time"

	"github.com/BurntSushi/toml"
	"go.starlark.net/starlark"
	"go.starlark.net/starlarkstruct"
)

// build is `c`: what builder/prepare.star found out, as fields. Only set_spec changes it. It puts a new
// dict in place of the old one, because a freeze (par) is for ever
type build struct {
	fields  starlark.StringDict
	systems []string
	spec    atomic.Pointer[starlark.Dict]
}

func (b *build) String() string        { return "build" }
func (b *build) Type() string          { return "build" }
func (b *build) Freeze()               {} // new_build froze the fields
func (b *build) Truth() starlark.Bool  { return true }
func (b *build) Hash() (uint32, error) { return 0, errors.New("unhashable: build") }

func (b *build) AttrNames() []string {
	return slices.Sorted(slices.Values(append(slices.Collect(maps.Keys(b.fields)), "spec", "options", "set_spec")))
}

func (b *build) Attr(name string) (starlark.Value, error) {
	switch name {
	case "spec":
		return b.spec.Load(), nil
	case "options":
		o := starlark.StringDict{}
		for _, s := range b.systems {
			v, _, _ := b.spec.Load().Get(starlark.String(s))
			d, ok := v.(*starlark.Dict)
			if !ok {
				return nil, fmt.Errorf("the spec has no options of %s", s)
			}
			o[s] = fieldsOf(d)
		}
		return starlarkstruct.FromStringDict(starlark.String("options"), o), nil
	case "set_spec":
		return starlark.NewBuiltin("set_spec", b.setSpec), nil
	}
	if v, ok := b.fields[name]; ok {
		return v, nil
	}
	return nil, nil
}

// fieldsOf is a dict with names as keys, as a struct
func fieldsOf(d *starlark.Dict) *starlarkstruct.Struct {
	f := starlark.StringDict{}
	for _, kv := range d.Items() {
		if k, ok := starlark.AsString(kv[0]); ok {
			f[k] = kv[1]
		}
	}
	return starlarkstruct.FromStringDict(starlarkstruct.Default, f)
}

// set_spec("vcxproj.properties", value)
func (b *build) setSpec(t *starlark.Thread, _ *starlark.Builtin, args starlark.Tuple, kw []starlark.Tuple) (starlark.Value, error) {
	var path string
	var value starlark.Value
	if err := starlark.UnpackArgs("set_spec", args, kw, "path", &path, "value", &value); err != nil {
		return nil, err
	}
	if ctxOf(t).par {
		return nil, errors.New("set_spec: not in a function that par, every or a pipe runs")
	}
	var put func(d *starlark.Dict, names []string) (*starlark.Dict, error)
	put = func(d *starlark.Dict, names []string) (*starlark.Dict, error) {
		out := starlark.NewDict(d.Len() + 1)
		for _, kv := range d.Items() {
			out.SetKey(kv[0], kv[1])
		}
		v := value
		if len(names) > 1 {
			old, _, _ := d.Get(starlark.String(names[0]))
			sub, ok := old.(*starlark.Dict)
			if !ok {
				return nil, fmt.Errorf("set_spec: the spec has no %s with fields in it", names[0])
			}
			n, err := put(sub, names[1:])
			if err != nil {
				return nil, err
			}
			v = n
		}
		return out, out.SetKey(starlark.String(names[0]), v)
	}
	n, err := put(b.spec.Load(), strings.Split(path, "."))
	if err != nil {
		return nil, err
	}
	n.Freeze()
	b.spec.Store(n)
	return none, nil
}

// new_build(spec, systems, name = value...) is `c`. For main.star
func bNewBuild(t *starlark.Thread, _ *starlark.Builtin, args starlark.Tuple, kw []starlark.Tuple) (starlark.Value, error) {
	var spec *starlark.Dict
	var systems *starlark.List
	if err := starlark.UnpackPositionalArgs("new_build", args, nil, 2, &spec, &systems); err != nil {
		return nil, err
	}
	b := &build{fields: starlark.StringDict{}}
	for v := range starlark.Elements(systems) {
		s, ok := starlark.AsString(v)
		if !ok {
			return nil, fmt.Errorf("new_build: %s is no name of a build system", v)
		}
		b.systems = append(b.systems, s)
	}
	for _, k := range kw {
		n := string(k[0].(starlark.String))
		if n == "spec" || n == "options" || n == "set_spec" {
			return nil, fmt.Errorf("new_build: %s is not free", n)
		}
		k[1].Freeze()
		b.fields[n] = k[1]
	}
	spec.Freeze()
	b.spec.Store(spec)
	return b, nil
}

// load_module(path) is load() for a path that a script computes. It gives a struct of what the file has
func bLoadModule(t *starlark.Thread, _ *starlark.Builtin, args starlark.Tuple, kw []starlark.Tuple) (starlark.Value, error) {
	var name string
	if err := starlark.UnpackArgs("load_module", args, kw, "path", &name); err != nil {
		return nil, err
	}
	l, f := ctxOf(t).ld, callerOf(t)
	from := l.start
	if f != nil {
		from = f.Position().Filename()
	}
	if from != l.start {
		return nil, errors.New("load_module: only for the file that rig starts. Use load")
	}
	if ctxOf(t).par {
		return nil, errors.New("load_module: not in a function that par, every or a pipe runs")
	}
	var vals starlark.StringDict
	var err error
	if filepath.IsAbs(name) {
		vals, err = l.file(name, true)
	} else {
		vals, err = l.load(from, name)
	}
	if err != nil {
		return nil, fmt.Errorf("load_module: %w", err)
	}
	return starlarkstruct.FromStringDict(starlarkstruct.Default, vals), nil
}

// every(seconds, f): f(last) again and again in a thread of its own, until rig ends
func bEvery(t *starlark.Thread, _ *starlark.Builtin, args starlark.Tuple, kw []starlark.Tuple) (starlark.Value, error) {
	var seconds starlark.Value
	var f starlark.Callable
	if err := starlark.UnpackArgs("every", args, kw, "seconds", &seconds, "f", &f); err != nil {
		return nil, err
	}
	s, ok := starlark.AsFloat(seconds)
	if !ok || !(s > 0) {
		return nil, fmt.Errorf("every: %s is no number of seconds", seconds)
	}
	if err := recursion(t, f); err != nil {
		return nil, err
	}
	f.Freeze()
	if fn, ok := f.(*starlark.Function); ok {
		fn.Globals().Freeze()
	}
	th := newThread(fork(t))
	go func() {
		var last starlark.Value = none
		for {
			time.Sleep(time.Duration(s * float64(time.Second)))
			v, err := starlark.Call(th, f, starlark.Tuple{last}, nil)
			if err != nil {
				fmt.Fprintf(ctxOf(th).io.err, "every: %s stops: %v\n", f.Name(), err)
				return
			}
			last = v
		}
	}()
	return none, nil
}

func kindOf(m fs.FileMode) string {
	switch {
	case m.IsRegular():
		return "file"
	case m.IsDir():
		return "dir"
	case m&fs.ModeSymlink != 0:
		return "link"
	}
	return "other"
}

// stat(path) does not follow a link. None: nothing is there
func bStat(t *starlark.Thread, p string) (starlark.Value, error) {
	fi, err := os.Lstat(stateOf(t).abs(p))
	if errors.Is(err, fs.ErrNotExist) || isNoDir(filepath.Dir(stateOf(t).abs(p))) {
		return none, nil
	} else if err != nil {
		return nil, err
	}
	return starlarkstruct.FromStringDict(starlarkstruct.Default, starlark.StringDict{
		"kind": starlark.String(kindOf(fi.Mode())), "mode": starlark.MakeInt(int(fi.Mode().Perm())), "size": starlark.MakeInt64(fi.Size()),
		// a string, because a float does not have all digits. `touch -d @…` takes it
		"mtime": starlark.String(fmt.Sprintf("%d.%09d", fi.ModTime().Unix(), fi.ModTime().Nanosecond())),
	}), nil
}

// walk(dir): all that is below a folder, sorted. It does not go into links
func bWalk(t *starlark.Thread, p string) (starlark.Value, error) {
	root := filepath.Clean(stateOf(t).abs(p))
	var out []starlark.Value
	err := filepath.WalkDir(root, func(path string, d fs.DirEntry, err error) error {
		if err != nil || path == root {
			return err
		}
		fi, err := d.Info()
		if err != nil {
			return err
		}
		target := ""
		if d.Type()&fs.ModeSymlink != 0 {
			if target, err = os.Readlink(path); err != nil {
				return err
			}
		}
		path = filepath.ToSlash(path)
		out = append(out, starlarkstruct.FromStringDict(starlarkstruct.Default, starlark.StringDict{
			"path": starlark.String(path), "rel": starlark.String(strings.TrimPrefix(path[len(filepath.ToSlash(root)):], "/")),
			"kind": starlark.String(kindOf(d.Type())), "mode": starlark.MakeInt(int(fi.Mode().Perm())),
			"size": starlark.MakeInt64(fi.Size()), "target": starlark.String(filepath.ToSlash(target)),
		}))
		return nil
	})
	if err != nil {
		return nil, err
	}
	return starlark.NewList(out), nil
}

// from_xml(text): struct(tag, attrs, children) of the first element. No comments, and no text that is only space
func fromXML(s string) (starlark.Value, error) {
	type node struct {
		tag      string
		attrs    *starlark.Dict
		children []starlark.Value
	}
	dec := xml.NewDecoder(strings.NewReader(strings.TrimPrefix(s, "\ufeff")))
	var open []*node
	var root starlark.Value
	for {
		tok, err := dec.Token()
		if err == io.EOF {
			break
		} else if err != nil {
			return nil, fmt.Errorf("xml: %w", err)
		}
		switch tok := tok.(type) {
		case xml.StartElement:
			if root != nil {
				return nil, errors.New("xml: more than one element at the top")
			}
			n := &node{tag: tok.Name.Local, attrs: starlark.NewDict(len(tok.Attr))}
			for _, a := range tok.Attr {
				n.attrs.SetKey(starlark.String(a.Name.Local), starlark.String(a.Value))
			}
			open = append(open, n)
		case xml.EndElement:
			n := open[len(open)-1]
			open = open[:len(open)-1]
			v := starlarkstruct.FromStringDict(starlarkstruct.Default, starlark.StringDict{
				"tag": starlark.String(n.tag), "attrs": n.attrs, "children": starlark.NewList(n.children),
			})
			if len(open) == 0 {
				root = v
			} else {
				open[len(open)-1].children = append(open[len(open)-1].children, v)
			}
		case xml.CharData:
			if len(open) > 0 && strings.TrimSpace(string(tok)) != "" {
				open[len(open)-1].children = append(open[len(open)-1].children, starlark.String(tok))
			}
		}
	}
	if root == nil {
		return nil, errors.New("xml: no element")
	}
	return root, nil
}

func toGo(v starlark.Value) (any, error) {
	switch v := v.(type) {
	case starlark.String:
		return string(v), nil
	case starlark.Bool:
		return bool(v), nil
	case starlark.Int:
		if n, ok := v.Int64(); ok {
			return n, nil
		}
	case starlark.Float:
		return float64(v), nil
	case *starlark.Dict:
		m := map[string]any{}
		for _, kv := range v.Items() {
			k, ok := starlark.AsString(kv[0])
			if !ok {
				return nil, fmt.Errorf("toml: key is %s, want string", kv[0].Type())
			}
			e, err := toGo(kv[1])
			if err != nil {
				return nil, fmt.Errorf("%w (in %s)", err, k)
			}
			m[k] = e
		}
		return m, nil
	case starlark.Iterable:
		l := []any{}
		for e := range starlark.Elements(v) {
			e, err := toGo(e)
			if err != nil {
				return nil, err
			}
			l = append(l, e)
		}
		return l, nil
	}
	return nil, fmt.Errorf("toml: cannot write %s", v)
}

func toTOML(v *starlark.Dict) (starlark.Value, error) {
	m, err := toGo(v)
	if err != nil {
		return nil, err
	}
	var b bytes.Buffer
	enc := toml.NewEncoder(&b)
	enc.Indent = ""
	err = enc.Encode(m)
	return starlark.String(b.String()), err
}

func addBuild(def func(string, builtin)) {
	def("new_build", bNewBuild)
	def("load_module", bLoadModule)
	def("every", bEvery)
	def("stat", one("stat", bStat))
	def("walk", one("walk", bWalk))
	def("realpath", one("realpath", func(t *starlark.Thread, p string) (starlark.Value, error) {
		r, err := filepath.EvalSymlinks(stateOf(t).abs(p))
		return starlark.String(filepath.ToSlash(r)), err
	}))
	def("cpu_count", func(t *starlark.Thread, _ *starlark.Builtin, args starlark.Tuple, kw []starlark.Tuple) (starlark.Value, error) {
		return starlark.MakeInt(runtime.NumCPU()), starlark.UnpackArgs("cpu_count", args, kw)
	})
	def("from_xml", one("from_xml", func(t *starlark.Thread, s string) (starlark.Value, error) { return fromXML(s) }))
	def("to_toml", func(t *starlark.Thread, _ *starlark.Builtin, args starlark.Tuple, kw []starlark.Tuple) (starlark.Value, error) {
		var v *starlark.Dict
		if err := starlark.UnpackArgs("to_toml", args, kw, "value", &v); err != nil {
			return nil, err
		}
		return toTOML(v)
	})
}
