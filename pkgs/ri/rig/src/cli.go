package main

import (
	"errors"
	"fmt"
	"os"
	"strconv"
	"strings"

	"go.starlark.net/starlark"
)

// cliExit ends rig with this code. The text is all that people see: no calls
type cliExit struct {
	code int
	text string
}

func (e *cliExit) Error() string {
	if e.text == "" {
		return fmt.Sprintf("exit code %d", e.code)
	}
	return e.text
}

// cliCommand is a Starlark function as a command: its parameters are the arguments, those after * the options
type cliCommand struct {
	name    string // "" for a script with one command
	fn      *starlark.Function
	pos     []starlark.Value // the defaults of the arguments, nil for one that must be there
	names   []string
	rest    string
	raw     bool // all goes on to another program, also options and --help
	options []option
}

type option struct {
	param, name, short string
	dflt               starlark.Value // nil: must be there
}

func (o option) isSwitch() bool { _, ok := o.dflt.(starlark.Bool); return ok }

func (o option) usage() string {
	s := "--" + o.name
	if o.short != "" {
		s = "-" + o.short + "|" + s
	}
	if !o.isSwitch() {
		s += " " + strings.ToUpper(o.name)
	}
	if o.dflt != nil {
		s = "[" + s + "]"
	}
	return s
}

func newCLICommand(name string, fn *starlark.Function, short map[string]string) (*cliCommand, error) {
	c := &cliCommand{name: name, fn: fn}
	n := fn.NumParams()
	if fn.HasKwargs() {
		return nil, fmt.Errorf("cli: %s has **%s", fn.Name(), "kwargs")
	}
	if fn.HasVarargs() {
		n--
		c.rest, _ = fn.Param(n)
	}
	for i := range n {
		p, _ := fn.Param(i)
		d := fn.ParamDefault(i)
		if i < n-fn.NumKwonlyParams() {
			c.pos, c.names = append(c.pos, d), append(c.names, p)
			continue
		}
		switch v := d.(type) {
		case nil, starlark.String, starlark.Int, starlark.NoneType:
		case starlark.Bool:
			if v {
				return nil, fmt.Errorf("cli: %s: the option %s is True without being asked", fn.Name(), p)
			}
		default:
			return nil, fmt.Errorf("cli: %s: %s cannot be an option: it is a %s", fn.Name(), p, d.Type())
		}
		o := option{param: p, name: strings.ReplaceAll(strings.TrimSuffix(p, "_"), "_", "-"), dflt: d}
		o.short = short[o.name]
		c.options = append(c.options, o)
	}
	return c, nil
}

func (c *cliCommand) usage() string {
	s := c.name
	for _, o := range c.options {
		s += " " + o.usage()
	}
	for i, n := range c.names {
		n = strings.ToUpper(strings.TrimSuffix(n, "_"))
		if c.pos[i] != nil {
			n = "[" + n + "]"
		}
		s += " " + n
	}
	if c.rest != "" {
		s += " [" + strings.ToUpper(c.rest) + "]..."
	}
	return strings.TrimSpace(s)
}

func (c *cliCommand) summary() string {
	s, _, _ := strings.Cut(strings.TrimSpace(c.fn.Doc()), "\n")
	return s
}

func (c *cliCommand) wrong(format string, a ...any) error {
	return &cliExit{2, fmt.Sprintf(format, a...) + "\nusage: " + c.usage()}
}

// parse gives the arguments for the function
func (c *cliCommand) parse(args []string) (starlark.Tuple, []starlark.Tuple, error) {
	var pos starlark.Tuple
	got := map[string]bool{}
	var kw []starlark.Tuple
	for len(args) > 0 {
		a := args[0]
		args = args[1:]
		if a == "--" {
			for _, p := range args {
				pos = append(pos, starlark.String(p))
			}
			break
		}
		if len(a) < 2 || a[0] != '-' {
			pos = append(pos, starlark.String(a))
			continue
		}
		name, val, has := strings.Cut(a, "=")
		var opt *option
		for i, o := range c.options {
			if name == "--"+o.name || o.short != "" && name == "-"+o.short {
				opt = &c.options[i]
			}
		}
		if opt == nil {
			return nil, nil, c.wrong("%s is no option", name)
		}
		if got[opt.name] {
			return nil, nil, c.wrong("%s comes twice", name)
		}
		got[opt.name] = true
		var v starlark.Value = starlark.String(val)
		if opt.isSwitch() {
			if has {
				return nil, nil, c.wrong("%s takes no value", name)
			}
			v = starlark.True
		} else if !has {
			if len(args) == 0 {
				return nil, nil, c.wrong("%s wants a value", name)
			}
			val, args = args[0], args[1:]
			v = starlark.String(val)
		}
		if _, ok := opt.dflt.(starlark.Int); ok {
			n, err := strconv.Atoi(val)
			if err != nil {
				return nil, nil, c.wrong("%s wants a number, not %q", name, val)
			}
			v = starlark.MakeInt(n)
		}
		kw = append(kw, starlark.Tuple{starlark.String(opt.param), v})
	}
	for _, o := range c.options {
		if o.dflt == nil && !got[o.name] {
			return nil, nil, c.wrong("--%s is missing", o.name)
		}
	}
	if len(pos) < len(c.pos) && c.pos[len(pos)] == nil {
		return nil, nil, c.wrong("%s is missing", strings.ToUpper(c.names[len(pos)]))
	}
	if len(pos) > len(c.pos) && c.rest == "" {
		return nil, nil, c.wrong("%s is too much", pos[len(c.pos)])
	}
	return pos, kw, nil
}

func isHelp(a string) bool { return a == "--help" || a == "-h" }

// bCLI runs the command that the arguments of the script name
func bCLI(t *starlark.Thread, _ *starlark.Builtin, args starlark.Tuple, kw []starlark.Tuple) (starlark.Value, error) {
	var what starlark.Value
	shorts := &starlark.Dict{}
	doc := ""
	raw := &starlark.List{}
	if err := starlark.UnpackArgs("cli", args, kw, "commands", &what, "short?", &shorts, "doc?", &doc, "raw?", &raw); err != nil {
		return nil, err
	}
	short := map[string]string{}
	for _, kv := range shorts.Items() {
		k, _ := starlark.AsString(kv[0])
		v, _ := starlark.AsString(kv[1])
		if len(k) != 1 || v == "" {
			return nil, errors.New(`cli: short is a dict such as {"j": "json"}`)
		}
		short[v] = k
	}
	isRaw := map[string]bool{}
	for e := range starlark.Elements(raw) {
		n, _ := starlark.AsString(e)
		isRaw[n] = true
	}
	ld := ctxOf(t).ld
	list, ok := ld.globals["args"].(*starlark.List)
	if !ok {
		return nil, errors.New("cli: no args")
	}
	var argv []string
	for a := range starlark.Elements(list) {
		argv = append(argv, string(a.(starlark.String)))
	}
	out := ctxOf(t).io.out

	var c *cliCommand
	var err error
	switch what := what.(type) {
	case *starlark.Function:
		if c, err = newCLICommand("", what, short); err != nil {
			return nil, err
		}
	case *starlark.Dict:
		var all []*cliCommand
		for _, kv := range what.Items() {
			n, ok1 := starlark.AsString(kv[0])
			fn, ok2 := kv[1].(*starlark.Function)
			if !ok1 || !ok2 {
				return nil, errors.New("cli: want a function, or a dict of names and functions")
			}
			one, err := newCLICommand(n, fn, short)
			if err != nil {
				return nil, err
			}
			if one.raw = isRaw[n]; one.raw && (one.rest == "" || len(one.pos)+len(one.options) > 0) {
				return nil, fmt.Errorf("cli: %s is raw, so it wants only *args", n)
			}
			delete(isRaw, n)
			all = append(all, one)
			if len(argv) > 0 && argv[0] == n {
				c = one
			}
		}
		for n := range isRaw {
			return nil, fmt.Errorf("cli: raw: no command %q", n)
		}
		if c != nil {
			argv = argv[1:]
			if c.raw {
				argv = append([]string{"--"}, argv...)
			}
			break
		}
		text := ""
		if doc != "" {
			text = strings.TrimSpace(doc) + "\n\n"
		}
		text += "commands:\n"
		for _, one := range all {
			text += "  " + one.usage() + "\n"
			if s := one.summary(); s != "" {
				text += "      " + s + "\n"
			}
		}
		if len(argv) == 0 || isHelp(argv[0]) {
			fmt.Fprint(out, text)
			return none, nil
		}
		return nil, &cliExit{2, fmt.Sprintf("no command %s\n%s", argv[0], strings.TrimSpace(text))}
	default:
		return nil, errors.New("cli: want a function, or a dict of names and functions")
	}

	for _, a := range argv {
		if a == "--" {
			break
		}
		if isHelp(a) {
			fmt.Fprintln(out, "usage: "+c.usage())
			if d := strings.TrimSpace(c.fn.Doc()); d != "" {
				fmt.Fprintln(out, "\n"+d)
			}
			return none, nil
		}
	}
	pos, named, err := c.parse(argv)
	if err != nil {
		return nil, err
	}
	v, err := starlark.Call(t, c.fn, pos, named)
	if err != nil {
		// what fail() says is for people. Another error is a fault of the script, and shows its calls
		if text, ok := strings.CutPrefix(err.Error(), "fail: "); ok {
			return nil, &cliExit{1, "Error: " + text}
		}
		return nil, err
	}
	switch v := v.(type) {
	case starlark.NoneType:
		return none, nil
	case starlark.Bool:
		if v {
			return none, nil
		}
		return nil, &cliExit{1, ""}
	case starlark.Int:
		if n, ok := v.Int64(); ok && n >= 0 && n < 256 {
			if n == 0 {
				return none, nil
			}
			return nil, &cliExit{int(n), ""}
		}
	}
	return nil, fmt.Errorf("cli: %s gives %s, want None, a bool or an exit code", c.fn.Name(), v)
}

// cliQuit ends rig as cli says, when err is from there
func cliQuit(err error) {
	var e *cliExit
	if errors.As(err, &e) {
		if e.text != "" {
			fmt.Fprintln(os.Stderr, e.text)
		}
		os.Exit(e.code)
	}
}
