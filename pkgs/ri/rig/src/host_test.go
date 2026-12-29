package main

import (
	"errors"
	"net/http"
	"os"
	"path/filepath"
	"strings"
	"testing"

	"go.starlark.net/starlark"
)

// runWith runs a text as the file that rig starts, with these arguments, and gives its output
func runWith(t *testing.T, text string, args ...string) (string, error) {
	t.Helper()
	dir := files(t, map[string]string{"x.star": text})
	l := newLoader(testState(dir))
	var argv []starlark.Value
	for _, a := range args {
		argv = append(argv, starlark.String(a))
	}
	l.globals["args"] = starlark.NewList(argv)
	l.host = host()
	out, err := os.Create(filepath.Join(t.TempDir(), "out"))
	if err != nil {
		t.Fatal(err)
	}
	defer out.Close()
	th := newThread(context{st: l.st, ld: l, io: stdio{out: out, err: out}})
	vals, err := l.file(dir+"/x.star", false)
	if err == nil && vals["main"] != nil {
		_, err = starlark.Call(th, vals["main"], nil, nil)
	}
	got, _ := os.ReadFile(out.Name())
	return string(got), err
}

func TestCLIFaults(t *testing.T) {
	const script = `
def f(a, b = "x", *, n = 1, v = False, name_, only = None):
    print(a, b, n, v, name_, only)
def g(*all):
    print(all)
def h(d = {}, *, bad = []):
    pass
def main():
    cli({"f": f, "g": g}, short = {"v": "v"})
`
	for _, c := range []struct{ args, want string }{
		{"f 1 --name=a=b", "1 x 1 False a=b None"},
		{"f 1 2 -v -- --name x", "--name is missing"},
		{"f --name x -v --only y 1 2", "1 2 1 True x y"},
		{"f --name x --name y 1", "--name comes twice"},
		{"f --name", "--name wants a value"},
		{"f --name x --n z 1", `--n wants a number, not "z"`},
		{"f --name x --v=1 1", "--v takes no value"},
		{"f --name x", "A is missing"},
		{"f --name x 1 2 3", `"3" is too much`},
		{"f --nam x", "--nam is no option"},
		{"g - a", `("-", "a")`},
		{"g", "()"},
		{"none", "no command none"},
	} {
		out, err := runWith(t, script, strings.Fields(c.args)...)
		if err != nil {
			out += err.Error()
		}
		if !strings.Contains(out, c.want) {
			t.Errorf("%s: got %q, want %q", c.args, out, c.want)
		}
	}
	if _, err := runWith(t, strings.ReplaceAll(script, `"g": g`, `"h": h`), "h"); err == nil || !strings.Contains(err.Error(), "bad cannot be an option") {
		t.Errorf("a list as an option: %v", err)
	}
	raw := strings.ReplaceAll(script, `short = {"v": "v"}`, `raw = ["g"]`)
	if out, err := runWith(t, raw, "g", "--x", "--", "--help"); err != nil || out != "(\"--x\", \"--\", \"--help\")\n" {
		t.Errorf("raw: %q %v", out, err)
	}
	for _, bad := range []string{`raw = ["f"]`, `raw = ["none"]`} {
		if _, err := runWith(t, strings.ReplaceAll(raw, `raw = ["g"]`, bad), "g"); err == nil || !strings.Contains(err.Error(), "raw") {
			t.Errorf("%s: %v", bad, err)
		}
	}
	for body, want := range map[string]int{"return 7": 7, "return False": 1, "fail('x')": 1, "return 0": 0} {
		_, err := runWith(t, "def f():\n    "+body+"\ndef main():\n    cli(f)\n")
		code := 0
		if err != nil {
			var e *cliExit
			if !errors.As(err, &e) {
				t.Fatalf("%s: %v", body, err)
			}
			code = e.code
		}
		if code != want {
			t.Errorf("%s: exit code %d", body, code)
		}
	}
}

func TestHTTPGet(t *testing.T) {
	serve(t, http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		switch {
		case r.URL.Path == "/old" && r.Header.Get("If-None-Match") == `"1"`:
			w.WriteHeader(304)
		case r.URL.Path == "/no":
			w.WriteHeader(403)
			w.Write([]byte("rate limit"))
		default:
			w.Header().Set("ETag", `"1"`)
			w.Write([]byte(r.Header.Get("User-Agent")))
		}
	}))
	const get = `
load("@host", "http_get")
def main():
    r = http_get(args[0], {"If-None-Match": '"1"', "User-Agent": "me"})
    print(r.status, repr(r.body), r.headers.get("etag"))
`
	for path, want := range map[string]string{"/old": `304 "" None`, "/no": `403 "rate limit" None`, "/new": `200 "me" "1"`} {
		out, err := runWith(t, get, "http://test"+path)
		if err != nil || strings.TrimSpace(out) != want {
			t.Errorf("%s: got %q %v, want %q", path, out, err, want)
		}
	}
}

func TestHostOnlyForTool(t *testing.T) {
	dir := files(t, map[string]string{"x.star": "load('@host', 'now')\n"})
	if _, err := newLoader(testState(dir)).file(dir+"/x.star", false); err == nil || !strings.Contains(err.Error(), "only for `rig tool`") {
		t.Errorf("got %v", err)
	}
}
