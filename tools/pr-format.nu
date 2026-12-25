#!/usr/bin/env nu
# The pull request rules of README.md "Pull requests" as a check: prints each problem and fails
# when there is one. The nixbot effect `pr-format` (flake.nix) runs it.

def title-problems [title: string]: nothing -> list<string> {
  let m = ($title | parse -r '^(?<scope>[^:\s][^:]*): (?<what>\S.*)$')
  if ($m | is-empty) { return ["title: write `<scope>: <what>`"] }
  let scope = $m.0.scope
  let what = $m.0.what
  mut out = []
  if ($title | str length) > 72 { $out ++= [$"title: ($title | str length) characters, 72 at most"] }
  if $title =~ '\.$' { $out ++= ["title: no period at the end"] }
  if $what =~ '^[A-Z][a-z]' { $out ++= ["title: lower case"] }
  if $what =~ '(?i)^(init|add|new package)\b' and $what !~ '^new package at \S+$' {
    $out ++= ["title: a new package is `<name>: new package at <version>`"]
  } else if $scope == "updates" and $what !~ '^\S.*, \d+ packages$' {
    $out ++= ["title: a batch is `updates: <group>, <count> packages`"]
  } else if $what =~ '->' and $what !~ '^\S+ -> \S+$' {
    $out ++= ["title: an update is `<name>: <old> -> <new>`"]
  }
  $out
}

def section [body: string, name: string]: nothing -> string {
  $body | lines | skip until {|l| ($l | str trim) == $"## ($name)" } | skip 1 | take until {|l| $l =~ '^## ' } | str join "\n"
}

def body-problems [body: string]: nothing -> list<string> {
  let body = ($body | str replace -a "\r" "" | str replace -ra '(?s)<!--.*?-->' '')
  let heads = ($body | lines | where $it =~ '^## ' | each { str trim })
  mut out = []
  let impact = ($heads | enumerate | where item == "## Impact" | get -o 0.index)
  let tested = ($heads | enumerate | where item == "## Tested" | get -o 0.index)
  if $impact == null { $out ++= ["description: no `## Impact` part"] }
  if $tested == null { $out ++= ["description: no `## Tested` part"] }
  if $impact != null and $tested != null and $impact > $tested { $out ++= ["description: `## Impact` comes before `## Tested`"] }
  if ($body | str replace -r '(?ms)^## .*' '' | str trim | is-empty) { $out ++= ["description: no summary before the first heading"] }
  if $impact != null {
    let text = (section $body Impact)
    if $text !~ '(?m)^- Rebuilds: \d+ of \d+' { $out ++= ["Impact: `- Rebuilds: <count> of <total>` with numbers"] }
    if $text !~ '(?m)^- Platforms: \S' { $out ++= ["Impact: `- Platforms: ...`"] }
    if $text !~ '(?m)^- Risk: (low|medium|high)\b' or $text =~ 'low \| medium \| high' { $out ++= ["Impact: `- Risk: low`, `medium` or `high`, with one reason"] }
  }
  if $tested != null and (section $body Tested) !~ '(?m)^- \[[ xX]\] \S' { $out ++= ["Tested: one `- [ ]` or `- [x]` line at least"] }
  $out
}

# `body`: file with the description
def main [title: string, body: path]: nothing -> nothing {
  let problems = (title-problems $title) ++ (body-problems (open --raw $body))
  if ($problems | is-empty) { return }
  print ($problems | each { $"- ($in)" } | str join "\n")
  exit 1
}
