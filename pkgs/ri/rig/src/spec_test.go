package main

import (
	"fmt"
	"os"
	"path/filepath"
	"regexp"
	"runtime"
	"slices"
	"strings"
	"testing"

	"go.starlark.net/starlark"
	"go.starlark.net/starlarkstruct"
)

// The spec is ../README.md. A package of the set has only src, so it cannot read it
func readSpec(t *testing.T) string {
	b, err := os.ReadFile("../README.md")
	if os.IsNotExist(err) {
		t.Skip("no ../README.md: this is a copy of src")
	} else if err != nil {
		t.Fatal(err)
	}
	return strings.ReplaceAll(string(b), "\r\n", "\n")
}

type block struct {
	line             int
	lang, info, text string
}

func blocks(t *testing.T) (out []block) {
	var b *block
	for i, l := range strings.Split(readSpec(t), "\n") {
		switch {
		case b == nil && strings.HasPrefix(l, "```"):
			lang, info, _ := strings.Cut(l[3:], " ")
			b = &block{line: i + 1, lang: lang, info: info}
		case b != nil && l == "```":
			out, b = append(out, *b), nil
		case b != nil:
			b.text += l + "\n"
		}
	}
	if b != nil {
		t.Fatalf("README.md:%d: the block has no end", b.line)
	}
	return out
}

const mark = "# -> "
const markErr = "# error: "

// spread makes a check of each line with a mark. `x  # -> 1` wants this value, `x  # error: text` an error
func spread(text string) string {
	var b strings.Builder
	for _, l := range strings.Split(text, "\n") {
		if x, want, ok := strings.Cut(l, mark); ok {
			l = fmt.Sprintf("_same(%s, %s)", strings.TrimSpace(x), want)
		} else if x, want, ok := strings.Cut(l, markErr); ok {
			l = fmt.Sprintf("_fails(lambda: %s, %q)", strings.TrimSpace(x), want)
		}
		b.WriteString(l + "\n")
	}
	return b.String()
}

func specLoader(dir string, path ...string) *loader {
	l := newLoader(testState(dir), path...)
	l.globals["args"] = starlark.NewList(nil)
	return l
}

const helpers = `
def _same(got, want):
    if got != want: fail("got %r, the spec says %r" % (got, want))
def _fails(f, want):
    r = attempt(f)
    if r.ok or want not in r.error: fail("got %r %r, the spec says an error with %r" % (r.value, r.error, want))
`

// Each example of the spec runs. A block with a file name is a file for the other ones
func TestSpecExamples(t *testing.T) {
	all := blocks(t)
	named := map[string]string{}
	for _, b := range all {
		if strings.HasSuffix(b.info, ".star") {
			named[b.info] = b.text
		}
	}
	ran := 0
	for _, b := range all {
		if b.info == "not there yet" || b.lang == "" || b.lang == "nix" || b.lang == "json" || strings.HasSuffix(b.info, ".star") {
			continue
		}
		ran++
		t.Run(fmt.Sprintf("line-%d-%s", b.line, b.lang), func(t *testing.T) {
			if b.info == "unix" && runtime.GOOS == "windows" {
				t.Skip("a file with #! is no program on Windows")
			}
			dir := files(t, named)
			switch b.lang {
			case "python":
				text := helpers + spread(b.text)
				if err := os.WriteFile(filepath.Join(dir, "example.star"), []byte(text), 0o644); err != nil {
					t.Fatal(err)
				}
				l := specLoader(dir, dir)
				if b.info == "tool" {
					l.host = host()
				}
				if err := l.script(filepath.Join(dir, "example.star"), nil); err != nil {
					t.Error(err)
				}
			case "sh":
				specShell(t, dir, b)
			case "console":
				specConsole(t, dir, b)
			default:
				t.Errorf("README.md:%d: no way to run %q", b.line, b.lang)
			}
		})
	}
	if ran < 11 {
		t.Errorf("only %d examples ran", ran)
	}
}

// specShell runs the lines without an error as one phase, in rig and in dash. A line with an error runs
// after those that stand before it
func specShell(t *testing.T, dir string, b block) {
	vars := map[string]string{"src": "/src", "njobs": "4", "file": "my file.c", "l": "ncurses"}
	run := func(text string) (string, error) {
		d := t.TempDir()
		l := specLoader(d, dir)
		mods := map[string]module{}
		stars, _ := filepath.Glob(dir + "/*.star")
		for _, p := range stars {
			vals, err := l.file(p, true)
			if err != nil {
				t.Fatal(err)
			}
			mods[shellName(p)] = moduleOf(shellName(p), dictModule(vals))
		}
		build := starlarkstruct.FromStringDict(starlarkstruct.Default, starlark.StringDict{"out": starlark.String("/out"), "njobs": starlark.MakeInt(4)})
		return phaseIn(t, l, text, vars, mods, build)
	}
	good, want := "", ""
	for _, l := range strings.Split(b.text, "\n") {
		if _, msg, ok := strings.Cut(l, markErr); ok {
			if _, err := run(good + l); err == nil || !strings.Contains(err.Error(), msg) {
				t.Errorf("%s\n got %v", l, err)
			}
			continue
		}
		if _, w, ok := strings.Cut(l, mark); ok {
			want += w + "\n"
		}
		good += l + "\n"
	}
	if got, err := run(good); err != nil || got != want {
		t.Errorf("got %q %v\nwant %q", got, err, want)
	}
	if b.info == "rig only" {
		return
	}
	if got, err := inDash(t, needDash(t), t.TempDir(), good, vars); err != nil || got != want {
		t.Errorf("dash: got %q %v\nwant %q", got, err, want)
	}
}

// specConsole: a line with `$ ` is a command, and the lines after it are all that it prints
func specConsole(t *testing.T, dir string, b block) {
	for _, c := range strings.Split("\n"+b.text, "\n$ ")[1:] {
		cmd, want, _ := strings.Cut(c, "\n")
		cmd, _, _ = strings.Cut(cmd, "   #")
		l := specLoader(dir)
		r, err := starlark.Call(l.thread(), l.globals["sh_result"], starlark.Tuple{starlark.String(cmd)}, nil)
		if err != nil {
			t.Fatal(err)
		}
		got := ""
		for _, n := range []string{"out", "err"} {
			v, _ := r.(starlark.HasAttrs).Attr(n)
			got += string(v.(starlark.String))
		}
		if strings.TrimSpace(got) != strings.TrimSpace(want) {
			t.Errorf("$ %s\n got %s\nwant %s", cmd, got, want)
		}
	}
}

// Each function of rig is in a table of the spec, and one with the mark is not in rig
func TestSpecFunctions(t *testing.T) {
	spec, seen := readSpec(t), map[string]bool{}
	rig := universe()
	rig["args"] = none
	for _, m := range regexp.MustCompile("(?m)^\\| `([a-z_0-9]+)[(`].*").FindAllStringSubmatch(section(t, spec, "## Functions"), -1) {
		n, later := m[1], strings.Contains(m[0], "not there yet")
		if seen[n] {
			t.Errorf("%s is in the spec two times", n)
		}
		seen[n] = true
		if later && rig[n] != nil {
			t.Errorf("%s is in rig: take the mark away and let its example run", n)
		} else if later && !regexp.MustCompile(`not there yet: rig-[a-z-]+`).MatchString(m[0]) {
			t.Errorf("%s: the mark has no ticket", n)
		} else if !later && rig[n] == nil {
			t.Errorf("%s is in the spec and not in rig", n)
		}
	}
	for n := range rig {
		if !seen[n] {
			t.Errorf("%s is not in the spec", n)
		}
	}
}

// The commands inside of rig, and their options with one letter, are those of the spec
func TestSpecCommands(t *testing.T) {
	seen := map[string]bool{}
	for _, m := range regexp.MustCompile("(?m)^\\| `([^` ]+)`(.*?) \\| (.*?) \\|").FindAllStringSubmatch(section(t, readSpec(t), "### Commands inside of rig"), -1) {
		n := m[1]
		seen[n] = true
		if commands[n] == nil {
			t.Errorf("%s is in the spec and not in rig", n)
			continue
		}
		if !slices.Contains([]string{"mkdir", "rm", "mv", "ln", "cp"}, n) {
			continue
		}
		listed := ""
		for _, o := range regexp.MustCompile("`-([a-zA-Z])`").FindAllStringSubmatch(m[3], -1) {
			listed += o[1]
		}
		for o := 'A'; o <= 'z'; o++ {
			if o > 'Z' && o < 'a' {
				continue
			}
			_, err := commands[n](&shell{st: testState(t.TempDir())}, []val{{s: "-" + string(o), lit: true}})
			has := err == nil || !strings.Contains(err.Error(), "is not in rig")
			if has != strings.ContainsRune(listed, o) {
				t.Errorf("%s -%c: rig has it: %v, the spec: %v", n, o, has, !has)
			}
		}
	}
	for n := range commands {
		if !seen[n] {
			t.Errorf("the command %s is not in the spec", n)
		}
	}
}

func section(t *testing.T, spec, title string) string {
	_, s, ok := strings.Cut(spec, "\n"+title+"\n")
	if !ok {
		t.Fatalf("no part %q in README.md", title)
	}
	level, _, _ := strings.Cut(title, " ")
	if i := strings.Index(s, "\n"+level+" "); i >= 0 {
		s = s[:i]
	}
	return s
}

// The functions of @host are those of its table
func TestSpecHost(t *testing.T) {
	seen := map[string]bool{}
	for _, m := range regexp.MustCompile("(?m)^\\| `([a-z_]+)\\(").FindAllStringSubmatch(section(t, readSpec(t), "## The module `@host`"), -1) {
		seen[m[1]] = true
		if !host().Has(m[1]) {
			t.Errorf("%s is in the spec and not in @host", m[1])
		}
	}
	for n := range host() {
		if !seen[n] {
			t.Errorf("%s is not in the spec", n)
		}
	}
}
