package main

import (
	"fmt"
	"io"
	"maps"
	"math"
	"net/http"
	"os"
	"path/filepath"
	"slices"
	"strings"
	"time"

	"go.starlark.net/starlark"
	"go.starlark.net/starlarkstruct"
)

// The module @host, for `rig tool` only: what a build must not depend on
const hostModule = "@host"

func host() starlark.StringDict {
	m := starlark.StringDict{}
	def := func(n string, f builtin) { m[n] = starlark.NewBuiltin(n, f) }
	def("now", func(t *starlark.Thread, _ *starlark.Builtin, args starlark.Tuple, kw []starlark.Tuple) (starlark.Value, error) {
		return starlark.Float(float64(time.Now().UnixNano()) / 1e9), starlark.UnpackArgs("now", args, kw)
	})
	def("format_time", func(t *starlark.Thread, _ *starlark.Builtin, args starlark.Tuple, kw []starlark.Tuple) (starlark.Value, error) {
		var v starlark.Value
		if err := starlark.UnpackPositionalArgs("format_time", args, kw, 1, &v); err != nil {
			return nil, err
		}
		s, ok := starlark.AsFloat(v)
		if !ok || math.IsNaN(s) || math.Abs(s) > 1e11 {
			return nil, fmt.Errorf("format_time: %s is no number of seconds", v)
		}
		return starlark.String(time.Unix(int64(math.Floor(s)), 0).UTC().Format(time.RFC3339)), nil
	})
	def("parse_time", one("parse_time", func(_ *starlark.Thread, s string) (starlark.Value, error) {
		for _, f := range []string{time.RFC3339, "2006-01-02T15:04:05", "2006-01-02 15:04:05", time.DateOnly} {
			if at, err := time.Parse(f, s); err == nil {
				return starlark.Float(float64(at.UnixMicro()) / 1e6), nil
			}
		}
		return nil, fmt.Errorf("parse_time: %q is no date", s)
	}))
	def("temp_dir", func(t *starlark.Thread, _ *starlark.Builtin, args starlark.Tuple, kw []starlark.Tuple) (starlark.Value, error) {
		if err := starlark.UnpackArgs("temp_dir", args, kw); err != nil {
			return nil, err
		}
		dir := stateOf(t).env["TMPDIR"]
		if dir == "" {
			dir = os.TempDir()
		}
		p, err := os.MkdirTemp(dir, "rig-")
		return starlark.String(filepath.ToSlash(p)), err
	})
	def("http_get", func(t *starlark.Thread, _ *starlark.Builtin, args starlark.Tuple, kw []starlark.Tuple) (starlark.Value, error) {
		var url string
		headers := &starlark.Dict{}
		if err := starlark.UnpackArgs("http_get", args, kw, "url", &url, "headers?", &headers); err != nil {
			return nil, err
		}
		return httpGet(url, headers)
	})
	return m
}

// httpGet gives each answer of a server, also 304 and 403. Only no answer is an error
func httpGet(url string, headers *starlark.Dict) (starlark.Value, error) {
	req, err := http.NewRequest("GET", url, nil)
	if err != nil {
		return nil, err
	}
	req.Header.Set("User-Agent", "rig")
	for _, kv := range headers.Items() {
		k, ok1 := starlark.AsString(kv[0])
		v, ok2 := starlark.AsString(kv[1])
		if !ok1 || !ok2 {
			return nil, fmt.Errorf("http_get: a header is no string: %s", kv)
		}
		req.Header.Set(k, v)
	}
	resp, err := client().Do(req)
	if err != nil {
		return nil, err
	}
	defer resp.Body.Close()
	body, err := io.ReadAll(resp.Body)
	if err != nil {
		return nil, fmt.Errorf("%s: %w", url, err)
	}
	got := starlark.NewDict(len(resp.Header))
	for _, k := range slices.Sorted(maps.Keys(resp.Header)) {
		got.SetKey(starlark.String(strings.ToLower(k)), starlark.String(strings.Join(resp.Header[k], ", ")))
	}
	return starlarkstruct.FromStringDict(starlarkstruct.Default, starlark.StringDict{
		"status": starlark.MakeInt(resp.StatusCode), "headers": got, "body": starlark.String(body),
	}), nil
}
