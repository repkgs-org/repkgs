package main

import "testing"

func TestTOMLLike(t *testing.T) {
	const head = `
old = """# file

[up] # one
list = [ # odd
  "a", # A
]
re = "\\\\d"

# first
[[s]]
k = "1"
h = "x"

# second
[[s]]
k = "2" # two
in = { b = 1, a = [ { z = 1 } ] }

["a b".c]
"d e" = 1
# end
"""
def f(new):
    t = from_toml(old)
    new(t)
    return to_toml(t, like = old)
`
	cases{
		{head + `r = f(lambda t: None) == old`, "True"},
		{head + `r = f(lambda t: t["s"][0].update(k = "9")) == old.replace('k = "1"', 'k = "9"')`, "True"},
		{head + `r = f(lambda t: t["s"][1].update(k = "9")) == old.replace('k = "2" # two', 'k = "9"')`, "True"},
		{head + `r = 'list = ["b"]' in f(lambda t: t["up"].update(list = ["b"]))`, "True"},
		{head + `r = f(lambda t: t["s"].append({"k": "3"})) == old.replace('\n["a b"', '\n[[s]]\nk = "3"\n\n["a b"')`, "True"},
		{`t = from_toml("a.b = 1 # x\nc = 2"); r = to_toml(t, like = "a.b = 1\nc = 2")`, `"c = 2\n\n[a]\nb = 1\n"`},
		{`t = "a.b = { x = 1 }\n"; r = from_toml(to_toml(from_toml(t), like = t))`, `{"a": {"b": {"x": 1}}}`},
		{`r = to_toml({"a": {"b": {"x": 1}}}, like = "# c\na.b = 1\n")`, `"# c\n[a.b]\nx = 1\n"`},
		{`t = "[[p]]\n[[p.d]]\nb = 1\na = 1\n[[p]]\nd = []\n"; r = from_toml(t)`, `{"p": [{"d": [{"b": 1, "a": 1}]}, {"d": []}]}`},
		{`t = "[[p]]\nd = [{ b = 1 }]\n[[p]]\n[[p.d]]\nc = 1\na = 1\n"; r = from_toml(t)`, `{"p": [{"d": [{"b": 1}]}, {"d": [{"c": 1, "a": 1}]}]}`},
		{`t = "[[p]]\n[p.d]\nb = 1\n[[p]]\nd = 2\n"; r = from_toml(t)`, `{"p": [{"d": {"b": 1}}, {"d": 2}]}`},
	}.values(t)
	cases{
		{`r = to_toml({}, like = "a = [")`, "like"},
		{`r = from_toml("[[p]]\na = [1]\n[[p]]\na.b = 1\na.c = 2\n")`, "lost the key p.a.b"},
	}.errors(t)
}
