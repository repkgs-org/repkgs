package main

import (
	"errors"
	"fmt"
	"io"
	"io/fs"
	"math/rand/v2"
	"os"
	"path/filepath"
	"regexp"
	"slices"
	"strconv"
	"strings"
	"time"
)

// The commands inside of rig. A userError is a message and exit code 1, as from the program; each
// other error (an option that is not here) stops the script

type userError struct{ err error }

func (e *userError) Error() string { return e.err.Error() }

func failed(format string, a ...any) error { return &userError{fmt.Errorf(format, a...)} }

func failure(err error) error {
	if err == nil {
		return nil
	}
	var l *limitError
	if errors.As(err, &l) {
		return err
	}
	return &userError{err}
}

// limitError: the program can do it and rig cannot, so `||` must not hide it
type limitError struct{ error }

func limit(format string, a ...any) error { return &limitError{fmt.Errorf(format, a...)} }

var commands map[string]func(sh *shell, args []val) (int, error)

// shellBuiltin: these are also inside of dash, so `command NAME` means them and no program
var shellBuiltin = map[string]bool{"echo": true, "printf": true, "test": true, "[": true, "true": true, "false": true, ":": true, "pwd": true}

const rmOptions = "rRf"

func init() {
	files := func(f func(sh *shell, opts string, args []string) error, allowed string, long ...string) func(*shell, []val) (int, error) {
		return func(sh *shell, args []val) (int, error) {
			opts, rest, err := fileOptions(args, allowed, long)
			if err != nil {
				return -1, err
			}
			if len(rest) == 0 && !(allowed == rmOptions && has(opts, "f")) {
				return -1, errors.New("want the name of a file")
			}
			for _, r := range rest {
				if r == "" {
					return -1, errors.New("the name of a file is empty")
				}
			}
			return 0, f(sh, opts, rest)
		}
	}
	commands = map[string]func(sh *shell, args []val) (int, error){
		"true":   func(*shell, []val) (int, error) { return 0, nil },
		":":      func(*shell, []val) (int, error) { return 0, nil },
		"false":  func(*shell, []val) (int, error) { return 1, nil },
		"pwd":    cPwd,
		"echo":   cEcho,
		"printf": cPrintf,
		"cat":    cCat,
		"test":   cTest,
		"[": func(sh *shell, args []val) (int, error) {
			if len(args) == 0 || args[len(args)-1].s != "]" {
				return -1, errors.New("want ] at the end")
			}
			return cTest(sh, args[:len(args)-1])
		},
		"dirname":  cDirname,
		"basename": cBasename,
		"readlink": cReadlink,
		"realpath": cRealpath,
		"mktemp":   cMktemp,
		"replace":  cReplace,
		"mkdir":    files(cMkdir, "p"),
		"rm":       files(cRm, rmOptions),
		"mv":       files(cMv, "f"),
		"ln":       files(cLn, "sfn"),
		"cp":       files(cCp, "rRpaLPfsl", "--no-preserve=mode"),
		"touch":    cTouch,
		"chmod":    cChmod,
	}
}

// fileOptions reads the options before the first name. opts has one letter for each; a long one gives M
func fileOptions(args []val, allowed string, long []string) (opts string, rest []string, err error) {
	open := true
	for i, a := range args {
		if len(a.s) < 2 || a.s[0] != '-' || a.name {
			if a.s == "-" && !a.name {
				return "", nil, errors.New("- as a file is not in rig")
			}
			open = false
			rest = append(rest, a.s)
			continue
		}
		switch {
		case !open || !a.lit:
			return "", nil, fmt.Errorf("%s: options go first, and before a name that starts with - write --", a.s)
		case a.s == "--":
			// all after it are names
			for _, b := range args[i+1:] {
				rest = append(rest, b.s)
			}
			return opts, rest, nil
		case strings.HasPrefix(a.s, "--"):
			found := false
			for _, l := range long {
				found = found || l == a.s
			}
			if !found {
				return "", nil, fmt.Errorf("the option %s is not in rig (`command` starts the program)", a.s)
			}
			opts += "M"
		default:
			for _, o := range a.s[1:] {
				if !strings.ContainsRune(allowed, o) {
					return "", nil, fmt.Errorf("the option -%c is not in rig (`command` starts the program)", o)
				}
				opts += string(o)
			}
		}
	}
	return opts, rest, nil
}

func has(opts, any string) bool { return strings.ContainsAny(opts, any) }

func cPwd(sh *shell, args []val) (int, error) {
	if len(args) > 0 {
		return -1, errors.New("it has no arguments in rig")
	}
	_, err := io.WriteString(sh.io.out, sh.st.cwd+"\n")
	return 0, err
}

// echo: dash changes \n and others in the text, and other shells do not. So these are an error
func cEcho(sh *shell, args []val) (int, error) {
	end := "\n"
	if len(args) > 0 && args[0].s == "-n" {
		if !args[0].lit {
			return -1, errors.New("the value starts with -: use printf '%s\\n'")
		}
		args, end = args[1:], ""
	} else if len(args) > 0 && (args[0].s == "-e" || args[0].s == "-E") {
		return -1, errors.New("no options but -n: use printf")
	}
	words := make([]string, len(args))
	for i, a := range args {
		words[i] = a.s
	}
	text := strings.Join(words, " ")
	if echoEscape.MatchString(text) {
		return -1, errors.New("shells do not agree on a \\ in the text of echo: use printf '%s\\n'")
	}
	_, err := io.WriteString(sh.io.out, text+end)
	return 0, err
}

var echoEscape = regexp.MustCompile(`\\([abcefnrtv\\0-9x]|$)`)

var escapes = map[byte]byte{'a': 7, 'b': 8, 'f': 12, 'n': 10, 'r': 13, 't': 9, 'v': 11, '\\': '\\'}

// unescape reads one escape after its \ and gives how many bytes it has
func unescape(s string, zero bool) (byte, int, error) {
	if s == "" {
		return 0, 0, errors.New("a \\ at the end")
	}
	if c, ok := escapes[s[0]]; ok {
		return c, 1, nil
	}
	i, n := 0, 0
	if zero && s[0] == '0' {
		i = 1
	} else if zero {
		return 0, 0, fmt.Errorf("\\%c is not in rig", s[0])
	}
	start := i
	for ; i < len(s) && i < start+3 && s[i] >= '0' && s[i] <= '7'; i++ {
		n = n*8 + int(s[i]-'0')
	}
	if i == 0 || n > 255 {
		return 0, 0, fmt.Errorf("\\%c is not in rig", s[0])
	}
	return byte(n), i, nil
}

var directive = regexp.MustCompile(`^%([-+ 0#]*)([0-9]*)(?:\.([0-9]*))?([a-zA-Z%])`)
var number = regexp.MustCompile(`^[-+]?(0[xX][0-9a-fA-F]+|[0-9]+)$`)

func cPrintf(sh *shell, args []val) (int, error) {
	if len(args) > 0 && args[0].s == "--" && args[0].lit {
		args = args[1:]
	} else if len(args) > 0 && strings.HasPrefix(args[0].s, "-") {
		return -1, errors.New("the format starts with -: write printf -- first")
	}
	if len(args) == 0 {
		return -1, errors.New("want a format")
	}
	format, args := args[0].s, args[1:]
	var b strings.Builder
	for {
		used := false
		next := func() (string, bool) {
			used = true
			if len(args) == 0 {
				return "", false
			}
			s := args[0].s
			args = args[1:]
			return s, true
		}
		for f := format; f != ""; {
			if f[0] == '\\' {
				c, n, err := unescape(f[1:], false)
				if err != nil {
					return -1, err
				}
				b.WriteByte(c)
				f = f[1+n:]
				continue
			}
			if f[0] != '%' {
				b.WriteByte(f[0])
				f = f[1:]
				continue
			}
			m := directive.FindStringSubmatch(f)
			if m == nil {
				return -1, fmt.Errorf("the format %q is not in rig", f)
			}
			f = f[len(m[0]):]
			flags, verb := m[1], m[4]
			width, _ := strconv.Atoi("0" + m[2])
			prec, _ := strconv.Atoi("0" + m[3])
			hasPrec := strings.Contains(m[0], ".")
			var s string
			switch verb {
			case "%":
				if m[0] != "%%" {
					return -1, fmt.Errorf("the format %q is not in rig", m[0])
				}
				b.WriteByte('%')
				continue
			case "s", "b":
				if strings.Trim(flags, "-") != "" {
					return -1, fmt.Errorf("the format %q is not in rig", m[0])
				}
				s, _ = next()
				if verb == "b" {
					var e strings.Builder
					for s != "" {
						if s[0] != '\\' {
							e.WriteByte(s[0])
							s = s[1:]
							continue
						}
						c, n, err := unescape(s[1:], true)
						if err != nil {
							return -1, err
						}
						e.WriteByte(c)
						s = s[1+n:]
					}
					s = e.String()
				}
				if hasPrec && prec < len(s) {
					s = s[:prec]
				}
			case "d", "x", "X", "o":
				a, ok := next()
				n := int64(0)
				if ok {
					var err error
					if !number.MatchString(a) {
						return -1, fmt.Errorf("%q is no number", a)
					}
					if n, err = strconv.ParseInt(a, 0, 64); err != nil {
						return -1, err
					}
				}
				if n < 0 && verb != "d" || hasPrec {
					return -1, fmt.Errorf("the format %q of %s is not in rig", m[0], a)
				}
				if verb != "d" && strings.ContainsAny(flags, "+ ") || strings.Contains(flags, "#") && (verb == "d" || strings.Contains(flags, "0")) {
					return -1, fmt.Errorf("the format %q is not in rig", m[0])
				}
				if n == 0 {
					flags = strings.ReplaceAll(flags, "#", "")
				}
				spec := "%" + flags
				if m[2] != "" {
					spec += m[2]
				}
				s = fmt.Sprintf(spec+verb, n)
			default:
				return -1, fmt.Errorf("the format %q is not in rig", m[0])
			}
			for len(s) < width {
				if strings.Contains(flags, "-") {
					s += " "
				} else {
					s = " " + s
				}
			}
			b.WriteString(s)
		}
		if len(args) == 0 {
			break
		}
		if !used {
			return -1, errors.New("arguments that the format does not use")
		}
	}
	_, err := io.WriteString(sh.io.out, b.String())
	return 0, err
}

func cCat(sh *shell, args []val) (int, error) {
	if len(args) == 0 {
		args = []val{{s: "-", lit: true}}
	}
	names := true
	var bad error
	for _, a := range args {
		switch {
		case names && a.lit && a.s == "--":
			names = false
			continue
		case a.s == "":
			return -1, errors.New("the name of a file is empty")
		case names && len(a.s) > 1 && a.s[0] == '-':
			return -1, fmt.Errorf("%s: no options, and before a name that starts with - write --", a.s)
		}
		f := sh.io.in.file()
		if a.s != "-" || !names || !a.lit {
			var err error
			if f, err = os.Open(sh.st.abs(a.s)); err != nil {
				bad = errors.Join(bad, err)
				continue
			}
			defer f.Close()
		}
		// `cat a >> a` would read what it writes, without an end
		if i, err := f.Stat(); err == nil && i.Mode().IsRegular() {
			o, err := sh.io.out.Stat()
			pos, perr := f.Seek(0, io.SeekCurrent)
			if err == nil && perr == nil && os.SameFile(i, o) && pos < o.Size() {
				bad = errors.Join(bad, fmt.Errorf("%s: input file is output file", a.s))
				continue
			}
		}
		if _, err := io.Copy(sh.io.out, f); err != nil {
			if isPipeClosed(err) {
				return -1, err
			}
			bad = errors.Join(bad, fmt.Errorf("%s: %w", a.s, err))
		}
	}
	return 0, failure(bad)
}

var decimal = regexp.MustCompile(`^[-+]?[0-9]+$`)

func cTest(sh *shell, args []val) (int, error) {
	a := make([]string, len(args))
	for i := range args {
		a[i] = args[i].s
	}
	not := false
	// with 3 words, `! = x` compares
	for len(a) > 1 && a[0] == "!" && !(len(a) == 3 && compares[a[1]]) {
		not, a = !not, a[1:]
	}
	if last := args[len(args)-min(1, len(args)):]; len(a) == 1 && last[0].lit && !last[0].name && testOps[a[0]] {
		return -1, fmt.Errorf("%s has no word after it: an empty list gives no word", a[0])
	}
	r, err := testExpr(sh, a)
	if err != nil {
		return -1, err
	}
	if r != not {
		return 0, nil
	}
	return 1, nil
}

var testOps = map[string]bool{"-n": true, "-z": true, "-e": true, "-f": true, "-d": true, "-s": true, "-L": true, "-h": true, "-r": true, "-w": true, "-x": true}

var compares = map[string]bool{"=": true, "!=": true, "-eq": true, "-ne": true, "-lt": true, "-le": true, "-gt": true, "-ge": true}

func testExpr(sh *shell, a []string) (bool, error) {
	switch len(a) {
	case 1:
		return a[0] != "", nil
	case 2:
		p := sh.st.abs(a[1])
		fi, err := os.Stat(p)
		ok := err == nil && a[1] != ""
		switch a[0] {
		case "-n":
			return a[1] != "", nil
		case "-z":
			return a[1] == "", nil
		case "-e":
			return ok, nil
		case "-f":
			return ok && fi.Mode().IsRegular(), nil
		case "-d":
			return ok && fi.IsDir(), nil
		case "-s":
			return ok && fi.Size() > 0, nil
		case "-L", "-h":
			fi, err := os.Lstat(p)
			return err == nil && a[1] != "" && fi.Mode()&fs.ModeSymlink != 0, nil
		case "-r", "-w", "-x":
			return ok && canAccess(p, a[0][1]), nil
		}
	case 3:
		switch {
		case a[1] == "=":
			return a[0] == a[2], nil
		case a[1] == "!=":
			return a[0] != a[2], nil
		case compares[a[1]]:
			var n [2]int64
			for i, s := range []string{a[0], a[2]} {
				var err error
				if !decimal.MatchString(s) {
					return false, fmt.Errorf("%q is no number", s)
				}
				if n[i], err = strconv.ParseInt(s, 10, 64); err != nil {
					return false, err
				}
			}
			return map[string]bool{"-eq": n[0] == n[1], "-ne": n[0] != n[1], "-lt": n[0] < n[1], "-le": n[0] <= n[1], "-gt": n[0] > n[1], "-ge": n[0] >= n[1]}[a[1]], nil
		}
	}
	return false, fmt.Errorf("the test %q is not in rig: use && and ||, and = for strings", strings.Join(a, " "))
}

func cMkdir(sh *shell, opts string, args []string) error {
	var bad error
	for _, a := range args {
		p := sh.st.abs(a)
		var err error
		if has(opts, "p") {
			err = os.MkdirAll(p, 0o777)
		} else {
			err = os.Mkdir(p, 0o777)
		}
		bad = errors.Join(bad, err)
	}
	return failure(bad)
}

func cRm(sh *shell, opts string, args []string) error {
	var bad error
	for _, a := range args {
		s := strings.TrimRight(a, "/")
		base := s[strings.LastIndex(s, "/")+1:]
		if s == "" || base == "." || base == ".." {
			return fmt.Errorf("%s: it does not remove this directory", a)
		}
		p := sh.st.abs(s)
		fi, err := os.Lstat(p)
		switch {
		case err != nil && has(opts, "f") && (errors.Is(err, fs.ErrNotExist) || isNoDir(filepath.Dir(p))):
			continue
		case err != nil:
		case s != a && !fi.IsDir():
			err = fmt.Errorf("%s: not a directory", a)
		case fi.IsDir() && !has(opts, "rR"):
			err = fmt.Errorf("%s: is a directory", a)
		case fi.IsDir():
			err = os.RemoveAll(p)
		default:
			err = os.Remove(p)
		}
		if err != nil {
			bad = errors.Join(bad, err)
		}
	}
	return failure(bad)
}

// into gives the path of the copy of src: below dst when that is a directory
func into(sh *shell, src, dst string, isDir bool) string {
	if !isDir {
		return sh.st.abs(dst)
	}
	s := strings.TrimRight(src, "/")
	return strings.TrimRight(sh.st.abs(dst), "/") + "/" + s[strings.LastIndex(s, "/")+1:]
}

// targets calls f for each source and its place below or at the last name. As the programs do, it goes
// on after a source that fails
func targets(sh *shell, args []string, noDeref bool, f func(src, dst string) error) error {
	if len(args) < 2 {
		return errors.New("want a source and a target")
	}
	srcs, dst := args[:len(args)-1], args[len(args)-1]
	fi, err := os.Stat(sh.st.abs(dst))
	if l, e := os.Lstat(sh.st.abs(dst)); noDeref && e == nil {
		fi, err = l, e
	}
	dir := err == nil && fi.IsDir()
	if len(srcs) > 1 && !dir {
		return failed("%s: is no directory", dst)
	}
	if dir {
		// the directory stays the same when a source is the link that leads to it
		d, err := filepath.EvalSymlinks(sh.st.abs(dst))
		if err != nil {
			return failure(err)
		}
		dst = filepath.ToSlash(d)
	}
	made := map[string]bool{}
	var bad error
	for _, s := range srcs {
		to := into(sh, s, dst, dir)
		if made[to] {
			return errors.Join(bad, limit("%s: two sources have this name", to))
		}
		err := f(s, to)
		made[to] = err == nil
		bad = errors.Join(bad, err)
	}
	return failure(bad)
}

func same(a, b string, stat func(string) (fs.FileInfo, error)) bool {
	x, e1 := stat(a)
	y, e2 := stat(b)
	return e1 == nil && e2 == nil && os.SameFile(x, y)
}

func cMv(sh *shell, opts string, args []string) error {
	c := &copier{rec: true, preserve: true, force: true, links: map[inode]string{}}
	return targets(sh, args, false, func(s, dst string) error {
		src := sh.st.abs(s)
		if _, err := os.Lstat(src); err != nil {
			return err
		}
		if fi, err := os.Lstat(strings.TrimRight(src, "/")); err == nil && strings.HasSuffix(s, "/") && fi.Mode()&fs.ModeSymlink != 0 {
			return fmt.Errorf("%s: a link, not a directory", s)
		}
		sameFile := same(src, dst, os.Lstat)
		if fi, err := os.Lstat(dst); !sameFile && leadsTo(src, dst) {
			// a link may go over an other name of its file
			at, e := filepath.EvalSymlinks(src)
			_, more := inodeOf(dst, fi)
			sameFile = err != nil || e != nil || !more || samePath(at, dst)
		}
		if sameFile {
			return fmt.Errorf("%s and %s are the same file", s, dst)
		}
		err := rename(src, dst)
		if !isOtherDevice(err) {
			return err
		}
		// a copy straight to dst would go through a link, and into a directory with files
		var tmp string
		err = replace(dst, func(p string) error { tmp = p; return c.copy(src, p) })
		for id, p := range c.links {
			// the next source can be an other name of a file that is moved now
			if rest, ok := strings.CutPrefix(p, tmp); ok && err == nil {
				c.links[id] = dst + rest
			} else if ok {
				delete(c.links, id)
			}
		}
		if err != nil {
			return err
		}
		return os.RemoveAll(src)
	})
}

func cLn(sh *shell, opts string, args []string) error {
	if len(args) == 1 {
		args = append(args, ".")
	}
	return targets(sh, args, has(opts, "n"), func(s, dst string) error {
		src := s
		if !has(opts, "s") {
			src = sh.st.abs(s)
			if fi, err := os.Lstat(src); err != nil {
				return err
			} else if fi.IsDir() {
				return fmt.Errorf("%s: no hard link to a directory", s)
			}
		}
		if fi, err := os.Lstat(dst); err == nil && has(opts, "f") {
			from := src
			if !filepath.IsAbs(from) {
				from = filepath.Dir(dst) + "/" + from
			}
			if fi.IsDir() {
				return fmt.Errorf("%s: is a directory", dst)
			}
			// a link to dst in place of dst: its content would be lost. ln looks for s from the
			// current directory, also with -s
			_, more := inodeOf(dst, fi)
			at, stat := sh.st.abs(s), os.Stat
			if !has(opts, "s") {
				stat = os.Lstat
			}
			if x, err := stat(at); err == nil && os.SameFile(x, fi) && (!more || samePath(at, dst)) {
				return fmt.Errorf("%s and %s are the same file", s, dst)
			}
			if leadsTo(from, dst) && (!more || samePath(from, dst)) {
				return limit("%s would be a link to itself", dst)
			}
			return replace(dst, func(p string) error { return link(has(opts, "s"), src, p) })
		}
		return link(has(opts, "s"), src, dst)
	})
}

func link(sym bool, src, dst string) error {
	if sym {
		return os.Symlink(src, dst)
	}
	return os.Link(src, dst)
}

// replace makes a file with a name of its own beside dst and moves it over dst, so dst is never lost
func replace(dst string, f func(p string) error) error {
	// by chance, because the stages of a pipe run at the same time
	p := fmt.Sprintf("%s/.rig-%016x", filepath.Dir(strings.TrimRight(dst, "/")), rand.Uint64())
	err := f(p)
	if err == nil {
		err = rename(p, dst)
	}
	// after an error, and when both are the same file, p is still there
	return errors.Join(err, wipe(p))
}

// wipe removes a copy of rig, also when its directories have no w bit, as those of the Nix store
func wipe(p string) error {
	filepath.WalkDir(p, func(p string, d fs.DirEntry, err error) error {
		if err == nil && d.IsDir() {
			os.Chmod(p, 0o700)
		}
		return nil // RemoveAll tells what stays
	})
	return os.RemoveAll(p)
}

// leadsTo: src is the file dst itself, or a link to it. dst itself can be a link
func leadsTo(src, dst string) bool {
	x, e1 := os.Stat(src)
	y, e2 := os.Lstat(dst)
	return e1 == nil && e2 == nil && os.SameFile(x, y)
}

// samePath: the same name in the same directory. As in coreutils, a link to the directory is another one
func samePath(a, b string) bool {
	return filepath.Base(a) == filepath.Base(b) && same(filepath.Dir(a), filepath.Dir(b), os.Lstat)
}

type copier struct {
	rec, follow, preserve, noMode, force, sym, hard bool
	links                                           map[inode]string // nil: a file with two names becomes two files
	open, made                                      []fs.FileInfo    // with follow: the source directories above, and the new ones
}

func cCp(sh *shell, opts string, args []string) error {
	c := &copier{
		rec: has(opts, "rRa"), preserve: has(opts, "pa"), noMode: has(opts, "M"), force: has(opts, "f"), sym: has(opts, "s"), hard: has(opts, "l"),
	}
	if has(opts, "a") {
		c.links = map[inode]string{}
	}
	if has(opts, "L") && has(opts, "Pa") || c.sym && c.hard || c.noMode && c.preserve {
		return errors.New("these options do not go together in rig")
	}
	c.follow = has(opts, "L") || !has(opts, "Pa") && (!c.rec || c.hard) // cp -rl follows links, cp -r does not
	if c.rec && len(args) > 2 {
		var dirs []string
		for _, s := range args[:len(args)-1] {
			stat := os.Lstat
			if c.follow {
				stat = os.Stat
			}
			if fi, err := stat(sh.st.abs(s)); err == nil && fi.IsDir() {
				if p, err := filepath.EvalSymlinks(sh.st.abs(s)); err == nil {
					dirs = append(dirs, p)
				}
			}
		}
		for i, a := range dirs {
			for j, b := range dirs {
				if i != j && strings.HasPrefix(b, a+string(filepath.Separator)) {
					return limit("%s is inside of %s: write two lines", b, a) // cp does not copy it a second time
				}
			}
		}
	}
	return targets(sh, args, false, func(s, dst string) error {
		src := sh.st.abs(s)
		if c.sym && !filepath.IsAbs(s) {
			return limit("-s wants an absolute path, not %s", s)
		}
		if a, err := filepath.EvalSymlinks(src); err == nil && c.rec && !isNoDir(src) {
			if b, err := filepath.EvalSymlinks(filepath.Dir(dst)); err == nil && (b+"/"+filepath.Base(dst) == a || strings.HasPrefix(b+"/", a+"/")) {
				if fi, err := os.Lstat(src); err == nil && (fi.IsDir() || c.follow) {
					return limit("%s: a copy into itself", s) // cp makes a part of it first
				}
			}
		}
		return c.copy(src, dst)
	})
}

func (c *copier) copy(src, dst string) (err error) {
	stat := os.Lstat
	if c.follow {
		stat = os.Stat
	}
	fi, err := stat(src)
	if err != nil {
		return err
	}
	old, oerr := os.Lstat(dst)
	mode := fi.Mode()
	switch {
	case mode.IsDir():
		if !c.rec {
			return fmt.Errorf("%s: is a directory (without -r)", src)
		}
		if oerr == nil && !old.IsDir() {
			return fmt.Errorf("%s: is no directory", dst)
		}
		if oerr != nil {
			if err := os.Mkdir(dst, 0o700); err != nil {
				return err
			}
		}
		if c.follow {
			to, err := os.Stat(dst)
			if err != nil {
				return err
			}
			c.made = append(c.made, to)
			for _, d := range slices.Concat(c.made, c.open) {
				if os.SameFile(d, fi) {
					return limit("%s: a link leads the copy into itself", src)
				}
			}
			c.open = append(c.open, fi)
			defer func() { c.open = c.open[:len(c.open)-1] }()
		}
		ents, bad := os.ReadDir(src)
		for _, e := range ents {
			bad = errors.Join(bad, c.copy(src+"/"+e.Name(), dst+"/"+e.Name()))
		}
		switch {
		case c.preserve:
			err = c.keep(dst, fi)
		case oerr == nil:
		case c.noMode:
			err = os.Chmod(dst, 0o777&^umask)
		default:
			err = os.Chmod(dst, mode.Perm()&^umask)
		}
		return errors.Join(bad, err)
	case oerr == nil && old.IsDir():
		return fmt.Errorf("%s: is a directory", dst)
	case mode&fs.ModeSymlink != 0 && same(src, dst, os.Lstat) && !samePath(src, dst):
		return nil // two names of one link
	case (!c.follow || c.sym || c.hard) && same(src, dst, os.Lstat), leadsTo(src, dst), mode&fs.ModeSymlink == 0 && same(src, dst, os.Stat):
		if c.sym || c.hard {
			return limit("%s and %s are the same file", src, dst) // cp -l and cp -sf do it at times
		}
		return fmt.Errorf("%s and %s are the same file", src, dst)
	case c.sym, c.hard:
		if c.hard && c.follow {
			if src, err = filepath.EvalSymlinks(src); err != nil {
				return err
			}
		}
		if oerr == nil && c.force {
			return replace(dst, func(p string) error { return link(c.sym, src, p) })
		}
		return link(c.sym, src, dst)
	case mode&fs.ModeSymlink != 0:
		to, err := os.Readlink(src)
		if err != nil {
			return err
		}
		if oerr == nil {
			if err := os.Remove(dst); err != nil {
				return err
			}
		}
		if err := os.Symlink(to, dst); err != nil || !c.preserve {
			return err
		}
		copyOwner(dst, fi)
		return setLinkTime(dst, fi.ModTime())
	case !mode.IsRegular() && (c.rec || src != os.DevNull):
		return limit("%s: no plain file", src)
	}
	if at, err := os.Stat(dst); err == nil && at.IsDir() {
		return fmt.Errorf("%s: leads to a directory", dst)
	}
	if id, more := inodeOf(src, fi); c.links != nil {
		if first := c.links[id]; first != "" {
			if oerr == nil {
				if err := os.Remove(dst); err != nil {
					return err
				}
			}
			return os.Link(first, dst)
		}
		// only a copy that is good can get more names
		defer func() {
			if err == nil && more {
				c.links[id] = dst
			}
		}()
	}
	if at, err := os.Stat(dst); err == nil && c.links != nil {
		// the other names of dst keep their content
		if _, more := inodeOf(dst, at); more {
			if err := os.Remove(dst); err != nil {
				return err
			}
			oerr = fs.ErrNotExist
		}
	}
	in, err := os.Open(src)
	if err != nil {
		return err
	}
	defer in.Close()
	create := func() (*os.File, error) {
		perm := mode.Perm()
		if c.noMode {
			perm = 0o666
		}
		return os.OpenFile(dst, os.O_WRONLY|os.O_CREATE|os.O_EXCL, perm)
	}
	var out *os.File
	if oerr != nil {
		out, err = create()
	} else {
		if _, e := os.Stat(dst); errors.Is(e, fs.ErrNotExist) {
			return fmt.Errorf("%s: a link to nothing", dst)
		}
		out, err = os.OpenFile(dst, os.O_WRONLY|os.O_TRUNC, 0)
		if err != nil && c.force {
			if err = os.Remove(dst); err == nil {
				out, err = create()
			}
		}
	}
	if err != nil {
		return err
	}
	_, err = io.Copy(out, in)
	if err = errors.Join(err, out.Close()); err != nil || !c.preserve {
		return err
	}
	return c.keep(dst, fi)
}

// keep: owner, mode and time. The mode after the owner, because a new owner removes the setuid bit
func (c *copier) keep(p string, fi fs.FileInfo) error {
	copyOwner(p, fi)
	if err := os.Chmod(p, fi.Mode()); err != nil {
		return err
	}
	return os.Chtimes(p, fi.ModTime(), fi.ModTime())
}

func cTouch(sh *shell, args []val) (int, error) {
	now := time.Now()
	if len(args) > 1 && args[0] == (val{s: "-d", lit: true}) {
		m := regexp.MustCompile(`^@([0-9]{1,12})(?:\.([0-9]{1,9}))?$`).FindStringSubmatch(args[1].s)
		if m == nil {
			return -1, errors.New("-d has only the form @SECONDS in rig")
		}
		n, _ := strconv.ParseInt(m[1], 10, 64)
		ns, _ := strconv.ParseInt((m[2] + "000000000")[:9], 10, 64)
		now, args = time.Unix(n, ns), args[2:]
	}
	_, names, err := fileOptions(args, "", nil)
	if err != nil {
		return -1, err
	}
	if len(names) == 0 {
		return -1, errors.New("want the name of a file")
	}
	var bad error
	for _, n := range names {
		if n == "" {
			return -1, errors.New("the name of a file is empty")
		}
		p := sh.st.abs(n)
		if _, err := os.Stat(p); err != nil {
			f, err := os.OpenFile(p, os.O_WRONLY|os.O_CREATE, 0o666)
			if err != nil {
				bad = errors.Join(bad, err)
				continue
			}
			f.Close()
		}
		bad = errors.Join(bad, os.Chtimes(p, now, now))
	}
	return 0, failure(bad)
}

var modeRe = regexp.MustCompile(`^[ugoa]*([-+=][rwxXst]*)+$`)

func cChmod(sh *shell, args []val) (int, error) {
	rec := false
	for len(args) > 0 && args[0] == (val{s: "-R", lit: true}) {
		rec, args = true, args[1:]
	}
	if len(args) < 2 {
		return -1, errors.New("want a mode and a file")
	}
	change, err := parseMode(args[0].s)
	if err != nil {
		return -1, err
	}
	_, names, err := fileOptions(args[1:], "", nil)
	if err != nil {
		return -1, err
	}
	if len(names) == 0 {
		return -1, errors.New("want a mode and a file")
	}
	one := func(p string) error {
		fi, err := os.Stat(p)
		if err != nil {
			return err
		}
		m := change(bits(fi.Mode()), fi.IsDir())
		if m == bits(fi.Mode()) {
			return nil
		}
		return os.Chmod(p, fromBits(m))
	}
	var bad error
	for _, n := range names {
		if n == "" {
			return -1, errors.New("the name of a file is empty")
		}
		p := sh.st.abs(n)
		err := one(p)
		bad = errors.Join(bad, err)
		if err != nil || !rec {
			continue
		}
		_ = filepath.WalkDir(p, func(q string, d fs.DirEntry, err error) error {
			if err == nil && q != p && d.Type()&fs.ModeSymlink == 0 {
				err = one(q)
			}
			bad = errors.Join(bad, err)
			return nil
		})
	}
	return 0, failure(bad)
}

// bits is a mode as chmod writes it: Go has setuid, setgid and sticky in other places
func bits(m fs.FileMode) uint32 {
	b := uint32(m.Perm())
	for f, v := range special {
		if m&f != 0 {
			b |= v
		}
	}
	return b
}

func fromBits(b uint32) fs.FileMode {
	m := fs.FileMode(b & 0o777)
	for f, v := range special {
		if b&v != 0 {
			m |= f
		}
	}
	return m
}

var special = map[fs.FileMode]uint32{fs.ModeSetuid: 0o4000, fs.ModeSetgid: 0o2000, fs.ModeSticky: 0o1000}

func parseMode(s string) (func(m uint32, dir bool) uint32, error) {
	if regexp.MustCompile(`^[0-7]{3,4}$`).MatchString(s) {
		n, _ := strconv.ParseUint(s, 8, 32)
		return func(m uint32, dir bool) uint32 {
			if dir {
				return uint32(n) | m&0o6000
			}
			return uint32(n)
		}, nil
	}
	clauses := strings.Split(s, ",")
	for _, c := range clauses {
		if !modeRe.MatchString(c) {
			return nil, fmt.Errorf("the mode %q is not in rig", s)
		}
		if i := strings.IndexAny(c, "-+="); i == 0 && (strings.Contains(c, "=") || strings.Contains(c, "-")) {
			return nil, fmt.Errorf("the mode %q depends on the umask: write a%s", s, c)
		}
	}
	return func(m uint32, dir bool) uint32 {
		for _, c := range clauses {
			i := strings.IndexAny(c, "-+=")
			who, mask := c[:i], uint32(0o1000)
			if who == "" {
				who, mask = "ugo", mask|uint32(0o777&^umask)
			} else {
				mask |= 0o777
			}
			var part uint32 // the bits of who
			for w, v := range map[string]uint32{"u": 0o4700, "g": 0o2070, "o": 0o1007, "a": 0o7777} {
				if strings.Contains(who, w) {
					part |= v
				}
			}
			for _, a := range regexp.MustCompile(`[-+=][rwxXst]*`).FindAllString(c[i:], -1) {
				var v uint32
				for _, p := range a[1:] {
					switch p {
					case 'r':
						v |= 0o444
					case 'w':
						v |= 0o222
					case 'x':
						v |= 0o111
					case 'X':
						if dir || m&0o111 != 0 {
							v |= 0o111
						}
					case 's':
						v |= 0o6000
					case 't':
						v |= 0o1000
					}
				}
				v &= part
				if c[0] == '+' {
					v &= mask | 0o6000
				}
				switch a[0] {
				case '+':
					m |= v
				case '-':
					m &^= v
				case '=':
					keep := uint32(0)
					if dir {
						keep = 0o6000
					}
					m = m&^(part&^keep) | v
				}
			}
		}
		return m
	}, nil
}

// slashless takes the / from the end, but not from a path of only /
func slashless(p string) string {
	if s := strings.TrimRight(p, "/"); s != "" {
		return s
	}
	return p[:1]
}

func pathArg(args []val, most int) (string, error) {
	switch {
	case len(args) == 0 || len(args) > most:
		return "", errors.New("want one path")
	case args[0].s == "":
		return "", errors.New("the path is empty")
	case args[0].lit && args[0].s[0] == '-':
		return "", fmt.Errorf("the option %s is not in rig (`command` starts the program)", args[0].s)
	}
	return slashless(args[0].s), nil
}

func afterDashes(args []val) []val {
	if len(args) > 0 && args[0] == (val{s: "--", lit: true}) {
		return args[1:]
	}
	return args
}

func cDirname(sh *shell, args []val) (int, error) {
	args = afterDashes(args)
	p, err := pathArg(args, 1)
	if err != nil {
		return -1, err
	}
	if i := strings.LastIndexByte(p, '/'); i < 0 {
		p = "."
	} else {
		p = slashless(p[:i+1])
	}
	_, err = io.WriteString(sh.io.out, p+"\n")
	return 0, err
}

func cBasename(sh *shell, args []val) (int, error) {
	args = afterDashes(args)
	p, err := pathArg(args, 2)
	if err != nil {
		return -1, err
	}
	if p != "/" {
		p = p[strings.LastIndexByte(p, '/')+1:]
	}
	if len(args) == 2 && p != args[1].s {
		p = strings.TrimSuffix(p, args[1].s)
	}
	_, err = io.WriteString(sh.io.out, p+"\n")
	return 0, err
}

func cReadlink(sh *shell, args []val) (int, error) {
	p, err := linkArg(args)
	if err != nil {
		return -1, err
	}
	to, err := os.Readlink(sh.st.abs(p))
	if err != nil {
		return 1, failure(err)
	}
	_, err = io.WriteString(sh.io.out, to+"\n")
	return 0, err
}

func cRealpath(sh *shell, args []val) (int, error) {
	p, err := linkArg(args)
	if err != nil {
		return -1, err
	}
	at, err := sh.st.realpath(p)
	if err != nil {
		return 1, failure(err)
	}
	_, err = io.WriteString(sh.io.out, at+"\n")
	return 0, err
}

func linkArg(args []val) (string, error) {
	_, names, err := fileOptions(args, "", nil)
	if err == nil && (len(names) != 1 || names[0] == "") {
		err = errors.New("want one path")
	}
	if err != nil {
		return "", err
	}
	return names[0], nil
}

func cMktemp(sh *shell, args []val) (int, error) {
	if len(args) != 1 || args[0].s != "-d" {
		return -1, errors.New("only mktemp -d is in rig")
	}
	dir, err := sh.st.tempDir()
	if err != nil {
		return 1, failure(err)
	}
	_, err = io.WriteString(sh.io.out, dir+"\n")
	return 0, err
}

// replace FILE OLD NEW: a patch that no longer fits must not pass without a word, as it does with sed
func cReplace(sh *shell, args []val) (int, error) {
	args = afterDashes(args)
	if len(args) != 3 {
		return -1, errors.New("want FILE OLD NEW")
	}
	name, old, to := args[0].s, args[1].s, args[2].s
	if name == "" || old == "" {
		return -1, errors.New("the name of the file or the old text is empty")
	}
	path, err := filepath.EvalSymlinks(sh.st.abs(name))
	if err != nil {
		return 1, failure(err)
	}
	b, err := os.ReadFile(path)
	if err != nil {
		return 1, failure(err)
	}
	if !strings.Contains(string(b), old) {
		return 1, failed("%s does not have the text %s", name, short(strconv.Quote(old), 300))
	}
	return 0, failure(writeAnew(path, strings.ReplaceAll(string(b), old, to)))
}

// writeAnew replaces a file that nobody can write to, and leaves its other names alone, as sed -i does
func writeAnew(path, text string) error {
	fi, err := os.Stat(path)
	if err != nil {
		return err
	}
	f, err := os.CreateTemp(filepath.Dir(path), ".rig-*")
	if err != nil {
		return err
	}
	defer os.Remove(f.Name())
	_, err = f.WriteString(text)
	if e := f.Close(); err == nil {
		err = e
	}
	if err == nil {
		err = os.Chmod(f.Name(), fi.Mode().Perm())
	}
	if err == nil {
		err = rename(f.Name(), path)
	}
	return err
}
