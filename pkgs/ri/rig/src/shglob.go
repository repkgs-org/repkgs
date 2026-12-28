package main

import (
	"errors"
	"fmt"
	"io/fs"
	"os"
	"slices"
	"strings"
	"unicode/utf8"
)

// pch is one byte of a pattern. sp: it stands in the text without quotes, so * ? [ have their meaning.
// What comes from a variable is never sp
type pch struct {
	b  byte
	sp bool
}

type pattern []pch

func (p pattern) String() string {
	b := make([]byte, len(p))
	for i, c := range p {
		b[i] = c.b
	}
	return string(b)
}

// bracket gives the end of the [ ] that starts at i, or 0 when the [ is a plain character
func (p pattern) bracket(i int) int {
	j := i + 1
	if j < len(p) && p[j].b == '!' && p[j].sp {
		j++
	}
	for k := j; k < len(p); k++ {
		if p[k].b == ']' && p[k].sp && k > j {
			return k
		}
	}
	return 0
}

func (p pattern) active() bool {
	for i, c := range p {
		if c.sp && (c.b == '*' || c.b == '?' || c.b == '[' && p.bracket(i) > 0) {
			return true
		}
	}
	return false
}

// check refuses what shells read in different ways
func (p pattern) check() error {
	for i, c := range p {
		if !c.sp {
			continue
		}
		if c.b == '*' && i+1 < len(p) && p[i+1] == c {
			return errors.New("** is not in the shell of rig: use glob() in a .star file")
		}
		if e := 0; c.b == '[' {
			if e = p.bracket(i); e == 0 {
				continue
			}
			if p[i+1].b == '^' && p[i+1].sp {
				return errors.New("[^ ] is not in the shell of rig: write [! ]")
			}
			for k := i + 1; k < e; k++ {
				if p[k].b == '[' && p[k].sp && k+1 < e && strings.IndexByte(":.=", p[k+1].b) >= 0 {
					return errors.New("[[: is not in the shell of rig")
				}
				if p[k].b == '-' && p[k].sp && k > i+1 && k+1 < e && (p[k-1].b >= utf8.RuneSelf || p[k+1].b >= utf8.RuneSelf) {
					return errors.New("a range in [ ] is only for ASCII: shells do not agree on others")
				}
			}
		}
	}
	return nil
}

// checkValue: ? and [ ] want characters, and only UTF-8 says where one ends
// part: the pattern takes a part of s away, and must not cut a character
func (p pattern) checkValue(s string, part bool) error {
	if utf8.ValidString(s) && utf8.ValidString(p.String()) {
		return nil
	}
	bad := part && !utf8.ValidString(p.String())
	for i, r := range s {
		_, n := utf8.DecodeRuneInString(s[i:])
		bad = bad || part && r == utf8.RuneError && n == 1 && !utf8.RuneStart(s[i])
	}
	if bad {
		return fmt.Errorf("the pattern %s with %q, which is not UTF-8", p, s)
	}
	for i, c := range p {
		if c.sp && (c.b == '?' || c.b == '[' && p.bracket(i) > 0) {
			return fmt.Errorf("the pattern %s with %q, which is not UTF-8", p, s)
		}
	}
	return nil
}

// match compares characters of UTF-8, as dash does in the locale of a build, C.UTF-8
func (p pattern) match(s string) bool {
	for i := 0; i < len(p); i++ {
		c := p[i]
		if c.sp && c.b == '*' {
			for k := 0; k <= len(s); k++ {
				if (k == len(s) || utf8.RuneStart(s[k])) && p[i+1:].match(s[k:]) {
					return true
				}
			}
			return false
		}
		if s == "" {
			return false
		}
		n := 1
		switch e := 0; {
		case c.sp && c.b == '?':
			_, n = utf8.DecodeRuneInString(s)
		case c.sp && c.b == '[' && func() bool { e = p.bracket(i); return e > 0 }():
			var r rune
			if r, n = utf8.DecodeRuneInString(s); !p.set(i+1, e, r) {
				return false
			}
			i = e
		case c.b != s[0]:
			return false
		}
		s = s[n:]
	}
	return s == ""
}

// set: r is in the [ ] whose text goes from i to e
func (p pattern) set(i, e int, r rune) bool {
	not := p[i].b == '!' && p[i].sp
	if not {
		i++
	}
	hit := false
	for i < e {
		lo, n := utf8.DecodeRuneInString(p[i:e].String())
		hi := lo
		if i += n; i+1 < e && p[i].b == '-' && p[i].sp {
			hi, n = utf8.DecodeRuneInString(p[i+1 : e].String())
			i += 1 + n
		}
		hit = hit || lo <= r && r <= hi
	}
	return hit != not
}

// files gives the sorted names that match, in the form in which the pattern has them
func (p pattern) files(st *state) ([]string, error) {
	var parts []pattern
	start := 0
	for i, c := range p {
		if c.b == '/' {
			parts = append(parts, p[start:i])
			start = i + 1
		}
	}
	parts = append(parts, p[start:])
	names := []string{""}
	for i, part := range parts {
		sep := "/"
		if i == len(parts)-1 {
			sep = ""
		}
		var next []string
		for _, base := range names {
			if !part.active() {
				next = append(next, base+part.String()+sep)
				continue
			}
			if part[0].b == '.' && (part.match(".") || part.match("..")) {
				return nil, fmt.Errorf("%s: in dash it gives . and .. too: write .[!.]*", p)
			}
			dir := base
			if dir == "" {
				dir = "."
			}
			ents, err := os.ReadDir(st.abs(dir))
			if err != nil {
				if errors.Is(err, fs.ErrNotExist) || isNoDir(st.abs(dir)) {
					continue
				}
				return nil, err // dash goes on without the files of a directory that it cannot read
			}
			for _, e := range ents {
				if e.Name()[0] == '.' && part[0].b != '.' {
					continue
				}
				if err := part.checkValue(e.Name(), false); err != nil {
					return nil, err
				}
				if !part.match(e.Name()) {
					continue
				}
				if sep != "" {
					if fi, err := os.Stat(st.abs(base + e.Name())); err != nil || !fi.IsDir() {
						continue
					}
				}
				next = append(next, base+e.Name()+sep)
			}
		}
		names = next
	}
	names = slices.DeleteFunc(names, func(n string) bool { _, err := os.Lstat(st.abs(n)); return err != nil })
	slices.Sort(names)
	return names, nil
}

func isNoDir(p string) bool { fi, err := os.Stat(p); return err == nil && !fi.IsDir() }
