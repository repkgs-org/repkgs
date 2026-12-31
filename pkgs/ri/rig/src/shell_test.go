package main

import (
	"bytes"
	"fmt"
	"io/fs"
	"math/rand"
	"os"
	"os/exec"
	"path/filepath"
	"regexp"
	"runtime"
	"strings"
	"testing"

	"go.starlark.net/starlark"
)

// The test program is also two commands: `show` prints each of its arguments in [ ], and `rig` is rig
func TestMain(m *testing.M) {
	if n := filepath.Base(os.Args[0]); n == "rig" || n == "rig.exe" {
		main()
		return
	}
	if strings.HasPrefix(filepath.Base(os.Args[0]), "show") {
		for _, a := range os.Args[1:] {
			fmt.Printf("[%s]", a)
		}
		fmt.Println()
		return
	}
	dir, err := os.MkdirTemp("", "rig-test")
	if err == nil {
		var self string
		self, err = os.Executable()
		for _, name := range []string{"show", "rig"} {
			if runtime.GOOS == "windows" {
				name += ".exe"
			}
			if err == nil && os.Link(self, filepath.Join(dir, name)) != nil {
				var b []byte
				if b, err = os.ReadFile(self); err == nil {
					err = os.WriteFile(filepath.Join(dir, name), b, 0o755)
				}
			}
		}
	}
	if err != nil {
		panic(err)
	}
	os.Setenv("PATH", dir+string(filepath.ListSeparator)+os.Getenv("PATH"))
	code := m.Run()
	os.RemoveAll(dir)
	os.Exit(code)
}

func testState(dir string) *state {
	return &state{cwd: filepath.ToSlash(dir), env: map[string]string{
		"PATH": os.Getenv("PATH"), "LC_ALL": "C.UTF-8", // as in a build
		"GORACE": "atexit_sleep_ms=0", // with -race, `show` would sleep for 1 s at its end
	}}
}

// inRig runs shell text as a phase and gives its output
func inRig(t *testing.T, dir, text string, vars map[string]string) (string, error) {
	t.Helper()
	return phaseIn(t, newLoader(testState(dir)), text, vars, map[string]module{}, nil)
}

func phaseIn(t *testing.T, l *loader, text string, vars map[string]string, mods map[string]module, build starlark.Value) (string, error) {
	t.Helper()
	th := l.thread()
	c := ctxOf(th)
	c.build = build
	sh := &shell{t: th, name: "t", st: c.st, vars: map[string]value{}, io: c.io, mods: mods}
	for k, v := range vars {
		sh.vars[k] = value{s: v}
	}
	null, err := os.OpenFile(os.DevNull, os.O_RDWR, 0)
	if err != nil {
		t.Fatal(err)
	}
	defer null.Close()
	sh.io.in = &input{f: null}
	var out string
	msgs, err := readAll(func(e *os.File) (err error) {
		sh.io.err = e
		out, err = readAll(func(w *os.File) error {
			sh.io.out = w
			_, err := sh.run(text)
			return err
		})
		return err
	})
	if err != nil && msgs != "" && testing.Verbose() {
		t.Logf("%s%v", msgs, err)
	}
	return out, err
}

func needDash(t *testing.T) string {
	t.Helper()
	// for a system whose dash or coreutils are not the ones that rig follows
	if os.Getenv("RIG_NO_DASH") != "" {
		t.Skip("RIG_NO_DASH")
	}
	p, err := exec.LookPath("dash")
	if err != nil {
		if runtime.GOOS == "linux" {
			t.Fatal("no dash on PATH (RIG_NO_DASH=1 skips the comparison)")
		}
		t.Skip("no dash")
	}
	return p
}

func inDash(t *testing.T, dash, dir, text string, vars map[string]string) (string, error) {
	t.Helper()
	cmd := exec.Command(dash, "-eu", "-c", text)
	cmd.Dir, cmd.Env = dir, testState(dir).environ()
	for k, v := range vars {
		cmd.Env = append(cmd.Env, k+"="+v)
	}
	var e bytes.Buffer
	cmd.Stderr = &e
	out, err := cmd.Output()
	if err != nil {
		err = fmt.Errorf("%w: %s", err, e.String())
	}
	return string(out), err
}

// tree lists all files with their mode, target, content, and time when it is old
func tree(t *testing.T, dir string) string {
	var b strings.Builder
	err := filepath.WalkDir(dir, func(p string, d fs.DirEntry, err error) error {
		if err != nil {
			return err
		}
		fi, err := d.Info()
		if err != nil {
			return err
		}
		rel, _ := filepath.Rel(dir, p)
		fmt.Fprintf(&b, "%s %s", fi.Mode(), rel)
		if fi.Mode()&fs.ModeSymlink != 0 {
			to, _ := os.Readlink(p)
			fmt.Fprintf(&b, " -> %s", strings.ReplaceAll(to, dir, "TOP"))
		} else if fi.Mode().IsRegular() {
			c, _ := os.ReadFile(p)
			_, more := inodeOf(p, fi)
			fmt.Fprintf(&b, " more names: %v %q", more, strings.ReplaceAll(string(c), dir, "TOP"))
			if fi.ModTime().Year() < 2010 {
				fmt.Fprintf(&b, " %d", fi.ModTime().Unix())
			}
		}
		b.WriteByte('\n')
		return nil
	})
	if err != nil {
		t.Fatal(err)
	}
	return b.String()
}

func scripts(t *testing.T, folder string) map[string]string {
	t.Helper()
	files, _ := filepath.Glob("testdata/shell/" + folder + "/*.sh")
	if len(files) == 0 {
		t.Fatal("no scripts")
	}
	out := map[string]string{}
	for _, f := range files {
		b, err := os.ReadFile(f)
		if err != nil {
			t.Fatal(err)
		}
		out[strings.TrimSuffix(filepath.Base(f), ".sh")] = string(b)
	}
	return out
}

func compare(t *testing.T, rig, dash string, rigVars, dashVars map[string]string) {
	t.Helper()
	bin := needDash(t)
	d1, d2 := t.TempDir(), t.TempDir()
	o1, e1 := inRig(t, d1, rig, rigVars)
	o2, e2 := inDash(t, bin, d2, dash, dashVars)
	if e1 != nil || e2 != nil {
		t.Fatalf("rig: %v\ndash: %v", e1, e2)
	}
	if o1 != o2 {
		t.Errorf("output\n--- rig\n%s--- dash\n%s%s", o1, o2, firstDiff(o1, o2))
	}
	if t1, t2 := tree(t, d1), tree(t, d2); t1 != t2 {
		t.Errorf("files: %s", firstDiff(t1, t2))
	}
}

func firstDiff(a, b string) string {
	x, y := strings.Split(a, "\n"), strings.Split(b, "\n")
	for i := range x {
		if i >= len(y) || x[i] != y[i] {
			o := ""
			if i < len(y) {
				o = y[i]
			}
			return fmt.Sprintf("line %d\n rig  %s\n dash %s\n", i+1, x[i], o)
		}
	}
	return "dash has more"
}

// what rig and dash both have does the same: a list, ( ) and `replace` are only in rig
func TestSameAsDash(t *testing.T) {
	for name, text := range scripts(t, "same") {
		t.Run(name, func(t *testing.T) {
			t.Parallel()
			compare(t, text, text, nil, nil)
		})
	}
}

// the first line of each script has a part of the message, with the line of the fault
func TestRefuse(t *testing.T) {
	texts := scripts(t, "refuse")
	// not a file: `git am` removes the carriage return from a patch
	texts["cr"] = "# want: 2: a carriage return\ntrue\r\n"
	for name, text := range texts {
		t.Run(name, func(t *testing.T) {
			first, _, _ := strings.Cut(text, "\n")
			want := strings.TrimPrefix(first, "# want: ")
			out, err := inRig(t, t.TempDir(), text, nil)
			if err == nil {
				t.Fatalf("it ends well, with the output %q", out)
			}
			if !strings.Contains(err.Error(), want) {
				t.Errorf("\n got %s\nwant %s", err, want)
			}
		})
	}
}

// a variable without quotes in rig is the same as one with quotes in dash
func TestUnquoted(t *testing.T) {
	expansion := regexp.MustCompile(`"[^"]*"|\$\(printf %s "\$v"\)|\$[a-z]+`)
	for name, text := range scripts(t, "unquoted") {
		quoted := expansion.ReplaceAllStringFunc(text, func(s string) string {
			if s[0] == '"' {
				return s
			}
			return `"` + s + `"`
		})
		for _, v := range []string{"", "a", "a b", " a ", "a\nb", "*", "?", "[a]", "'", `"`, "$v", "$(false)", `\`, `\*`, "`", "~", "#", ";", "&", "{a,b}", "é"} {
			t.Run(fmt.Sprintf("%s/%q", name, v), func(t *testing.T) {
				t.Parallel()
				vars := map[string]string{"v": v}
				compare(t, text, quoted, vars, vars)
			})
		}
	}
}

// otherDevice gives a new folder on an other file system than the other tests use, or ""
func otherDevice(t *testing.T) string {
	d, err := os.MkdirTemp("/dev/shm", "rig-test")
	if err != nil {
		return ""
	}
	t.Cleanup(func() { os.RemoveAll(d) })
	a, b := filepath.Join(d, "a"), filepath.Join(t.TempDir(), "a")
	if err := os.WriteFile(a, nil, 0o666); err != nil || !isOtherDevice(rename(a, b)) {
		return ""
	}
	os.Remove(a)
	return d
}

// mv copies from an other file system, and never through a link or into a directory with files
func TestMvDevice(t *testing.T) {
	dash := needDash(t)
	if otherDevice(t) == "" {
		t.Skip("no second file system at /dev/shm")
	}
	for _, text := range []string{
		`echo 1 > $S/f; echo 2 > a; ln -s a l; mv $S/f l`,
		`echo 1 > $S/f; ln -s none l; mv $S/f l`,
		`echo 1 > $S/f; echo 2 > a; ln a b; mv $S/f a`,
		`echo 1 > $S/f; echo 2 > a; mkdir d; ln -s ../a d/f; mv $S/f d`,
		`mkdir $S/d d; echo 1 > $S/d/x; echo 2 > d/x; ! mv $S/d . 2>/dev/null`,
		`mkdir -p $S/d/s d; echo 1 > $S/d/s/x; echo 2 > d/x; chmod 555 $S/d/s; ! mv $S/d . 2>/dev/null; chmod 755 $S/d/s`,
		`mkdir d; ln -s d e; ! mv e/ new 2>/dev/null`,
		`mkdir $S/d d; echo 1 > $S/d/x; mv $S/d .`,
		`mkdir $S/d; echo 1 > $S/d/x; mv $S/d new/`,
		`mkdir $S/d; echo 1 > $S/d/x; ln $S/d/x $S/d/y; ln -s x $S/d/l; mv $S/d e`,
		`mkdir $S/d; echo 1 > $S/d/x; echo 2 > d; ! mv $S/d d 2>/dev/null`,
		`echo 1 > $S/f; mkdir -p d/f; ! mv $S/f d 2>/dev/null`,
		`echo 2 > a; ln -s "$PWD/a" $S/l; mv $S/l b`,
		`echo 1 > $S/f; echo 2 > a; ! cp -lf $S/f a 2>/dev/null`,
		`mkdir $S/d d; echo 1 > $S/d/x; ln $S/d/x $S/y; mv $S/d $S/y d`,
	} {
		d1, d2, s1, s2 := t.TempDir(), t.TempDir(), otherDevice(t), otherDevice(t)
		_, e1 := inRig(t, d1, text, map[string]string{"S": s1})
		_, e2 := inDash(t, dash, d2, text, map[string]string{"S": s2})
		if e1 != nil || e2 != nil {
			t.Errorf("%s\n rig  %v\n dash %v", text, e1, e2)
		} else if t1, t2 := tree(t, d1)+tree(t, s1), tree(t, d2)+tree(t, s2); t1 != t2 {
			t.Errorf("%s: %s", text, firstDiff(t1, t2))
		}
	}
}

// coreutils copies d, empties it through the link and fails then. rig changes nothing
func TestMvLinkSlash(t *testing.T) {
	s := otherDevice(t)
	if s == "" {
		t.Skip("no second file system at /dev/shm")
	}
	text := `mkdir d; echo 1 > d/x; ln -s "$PWD/d" $S/e; ! mv $S/e/ new 2>/dev/null; test -L $S/e; cat d/x; ! test -e new`
	if out, err := inRig(t, t.TempDir(), text, map[string]string{"S": s}); err != nil || out != "1\n" {
		t.Errorf("%q %v", out, err)
	}
}

// the stages of a pipe replace files in one directory at the same time
func TestReplaceInPipe(t *testing.T) {
	text := "echo 1 > a\necho 2 > b\nfor i in 1 2 3 4 5 6 7 8 9; do ln -f a x | ln -f b y | ln -sf a z; done"
	for range 50 {
		if _, err := inRig(t, t.TempDir(), text, nil); err != nil {
			t.Fatal(err)
		}
	}
}

// Random scripts: what ends well in rig ends well in dash, with the same output
func TestRandom(t *testing.T) {
	dash := needDash(t)
	first, n := 0, 300
	if s := os.Getenv("RIG_RANDOM"); s != "" { // "first count"
		fmt.Sscan(s, &first, &n)
	}
	good, device := 0, otherDevice(t) != ""
	for seed := first; seed < first+n; seed++ {
		g := &gen{Rand: rand.New(rand.NewSource(int64(seed)))}
		text, v1, v2 := "x=ab; y=; i=0\n"+g.list(3), map[string]string(nil), map[string]string(nil)
		s1, s2 := "", ""
		switch seed % 4 {
		case 1:
			if g.far = seed%8 == 5 && device; g.far {
				s1, s2 = otherDevice(t), otherDevice(t)
				v1, v2 = map[string]string{"S": s1}, map[string]string{"S": s2}
			}
			text = g.links()
		}
		mine := text
		if seed%4 == 2 {
			mine = unquote(text) // so the check of needless quotes is right about them
		}
		d1, d2 := t.TempDir(), t.TempDir()
		o1, e1 := inRig(t, d1, mine, v1)
		if e1 != nil {
			if strings.Contains(e1.Error(), "is not in") {
				t.Fatalf("seed %d: %v\n%s", seed, e1, mine)
			}
			continue
		}
		good++
		o2, e2 := inDash(t, dash, d2, text, v2)
		o1, o2 = strings.ReplaceAll(o1, d1, "TOP"), strings.ReplaceAll(o2, d2, "TOP")
		if e2 != nil || o1 != o2 {
			t.Errorf("seed %d: %v\n%s\n--- rig\n%s--- dash\n%s", seed, e2, text, o1, o2)
			continue
		}
		t1, t2 := tree(t, d1), tree(t, d2)
		if g.far {
			// links in one folder have the name of the other
			t1, t2 = strings.NewReplacer(s1, "FAR", d1, "TOP").Replace(t1+tree(t, s1)), strings.NewReplacer(s2, "FAR", d2, "TOP").Replace(t2+tree(t, s2))
		}
		if t1 != t2 {
			t.Errorf("seed %d: files\n%s\n--- rig\n%s--- dash\n%s", seed, text, t1, t2)
		}
	}
	t.Logf("%d of %d ended well", good, n)
}

// pure: no files, because two stages of a pipe race for them
type gen struct {
	*rand.Rand
	pure bool
	far  bool // links: $S is a folder on an other file system
}

func (g *gen) pick(s ...string) string { return s[g.Intn(len(s))] }

// unquote takes the needless quotes away, one after the other: in "$x""y" one pair must stay
func unquote(s string) string {
	for i := 0; ; {
		p := &parser{s: s}
		l, err := p.parse()
		if err != nil || i >= len(p.quotes) {
			return s
		}
		q := p.quotes[i]
		if t := withoutQuotes(s, q, dump(l)); t != "" {
			s = t
		} else {
			i++
		}
	}
}

// links are commands on a small tree where names lead to other names
func (g *gen) links() string {
	n := func() string {
		if g.far && g.Intn(3) == 0 {
			return "$S/" + g.pick("a", "b", "l", "d", "d/a", "e")
		}
		return g.pick("a", "b", "l", "m", "d", "e", "d/a", "d/l", "e/a", "d/e", "none/a", "./a", "d/../a")
	}
	var out []string
	for _, s := range []string{"echo 1 > a", "echo 2 > b", "mkdir d", "mkdir e", "echo 3 > d/a", "ln -s a l", "ln a m", "ln -s ../a d/l", "mkdir d/e", "echo 4 > e/a", "ln -s d e", "ln -s ../a d/a"} {
		if g.Intn(3) > 0 {
			out = append(out, s+" 2>/dev/null || echo p")
		}
	}
	n1 := n // the source of mv
	if g.far {
		for _, s := range []string{"echo 5 > $S/a", "echo 6 > $S/b", "ln -s a $S/l", "mkdir $S/d", "echo 7 > $S/d/a", "ln $S/a $S/d/l", "ln -s d $S/e", "mkdir $S/d/e"} {
			if g.Intn(3) > 0 {
				out = append(out, s+" 2>/dev/null || echo p")
			}
		}
		n1 = func() string { return "$S/" + g.pick("a", "b", "l", "d", "d/a", "d/l", "e") }
	}
	for range 2 {
		s := ""
		k := g.Intn(8)
		if g.far && g.Intn(2) == 0 {
			k = 6
		}
		switch k {
		case 0, 1:
			s = "ln " + g.pick("-s", "-f", "-sf", "-snf", "-fn", "") + " " + n() + " " + n()
		case 2:
			s = "ln " + g.pick("-s", "-sf", "-f") + " " + n() + " " + n() + " " + g.pick("d", "e")
		case 3:
			s = "ln " + g.pick("-s", "-sf") + ` "$PWD/` + n() + `" ` + n()
		case 4:
			s = "cp " + g.pick("", "-r", "-f", "-a", "-p", "-rf", "-rL", "-P", "-l", "-lf", "-rl") + " " + n() + " " + n()
		case 5:
			s = "cp " + g.pick("", "-r", "-a") + " " + n() + " " + n() + " " + g.pick("d", "e")
		case 6:
			s = "mv " + g.pick("", "-f") + " " + n1() + " " + g.pick(n(), n()+" d", n()+" e")
		case 7:
			s = g.pick("cat "+n()+" "+n()+" >> "+n(), "cat "+n()+" > "+n(), "cp /dev/null "+n(), "touch "+n()+" "+n(), "mkdir "+n()+" "+n(),
				`cp `+g.pick("-s", "-sf")+` "$PWD/`+n()+`" `+n())
		}
		out = append(out, s+" || echo no")
	}
	return strings.Join(out, "\n")
}

func (g *gen) list(d int) string {
	var out []string
	for range 1 + g.Intn(3) {
		out = append(out, g.andOr(d))
	}
	return strings.Join(out, g.pick("\n", "; "))
}

func (g *gen) andOr(d int) string {
	s := g.pipe(d)
	for g.Intn(3) == 0 {
		s += g.pick(" && ", " || ") + g.pipe(d)
	}
	return s
}

func (g *gen) pipe(d int) string {
	s := ""
	if g.Intn(6) == 0 {
		s = "! "
	}
	s += g.command(d)
	if !g.pure && g.Intn(8) == 0 && !strings.Contains(s, "export") {
		// no 2>&1: the messages are not the same
		to := []string{" < f", " 2>/dev/null", " < /dev/null"}
		if !strings.Contains(s, " | ") { // a stage in s can read the file while the next one writes it
			to = append(to, " > g", " >> g", " >> f")
		}
		s += g.pick(to...)
	}
	old := g.pure
	defer func() { g.pure = old }()
	for g.Intn(5) == 0 {
		g.pure = true
		// each stage reads all: when one ends early, SIGPIPE stops the stage before it at any place
		s += " | " + g.pick("cat", "sed s/a/b/", "if true; then cat; fi", "if cat >/dev/null; then "+g.command(d)+"; fi")
	}
	return s
}

func (g *gen) command(d int) string {
	if d > 0 {
		switch g.Intn(9) {
		case 0:
			s := "if " + g.list(d-1) + "; then " + g.list(d-1)
			if g.Intn(2) == 0 {
				s += "; elif " + g.list(d-1) + "; then " + g.list(d-1)
			}
			if g.Intn(2) == 0 {
				s += "; else " + g.list(d-1)
			}
			return s + "; fi"
		case 1:
			return "for i in 1 " + g.word(d) + "; do " + g.list(d-1) + "; done"
		case 2:
			return "case " + g.word(d) + " in a*) " + g.list(d-1) + ";; " + g.word(0) + "|b) " + g.list(d-1) + ";; esac"
		case 3:
			return "x=$(" + g.list(d-1) + ")"
		case 4:
			return "export y=" + g.word(d)
		}
	}
	if !g.pure && g.Intn(2) == 0 {
		return g.pick("cat f", "cat < f", "cat f nosuch g", "cat g >> f", "x=$(cat f) y=b", "! [ -f f ]", "true > f", "printf '%s\\n' ./*", "mkdir d", "mkdir f d e", "touch d/a nosuch/b g", "cp f nosuch g d", "cp -r d e", "mv nosuch f d",
			"ln -sf f g", "ln -s f nosuch d", "rm -f g", "chmod 700 nosuch f", ": > g",
			"echo "+g.word(d)+" > f", "echo "+g.word(d)+" > f", "test -f f")
	}
	return g.pick("true", "false", "x=$(false && true)$(echo a)", "export x=$(true; echo c)", "test -n \"$(false && true; echo a)\"",
		"command false", "command -v true", "dirname \"/$x/b\"", "basename \"$x/a$y\" a",
		"case \"$x\" in ?) echo one;; [éü]*) echo two;; *) echo more;; esac",
		"echo "+g.word(d), "echo "+g.word(d)+" "+g.word(d), "x="+g.word(d), "[ "+g.word(d)+" = "+g.word(d)+" ]", "printf '%s,' "+g.word(d), "cd /", "echo \"$PWD\" >/dev/null", "x=1 sh -c 'echo \"$x\"'", "sh -c 'exit 3'")
}

func (g *gen) word(d int) string {
	if d > 0 && g.Intn(5) == 0 {
		return `"$(` + g.list(d-1) + `)"`
	}
	return g.pick("a", "b", "'a b'", "é", "aü", `"$x"`, `"$y"`, `""`, `a"$x"`, `"$x"b`, `"$i.c"`, `"*"`, `'$x'"$i"`, `"a"'b'`)
}
