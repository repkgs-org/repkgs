#!/usr/bin/env -S rig tool
# The pull request rules of README.md "Pull requests" as a check: prints each problem and fails
# when there is one. The nixbot effect `pr-format` (nix/effects.nix) runs it.

def title_problems(title):
    m = re_find(r"^([^:\s][^:]*): (\S.*)$", title)
    if not m:
        return ["title: write `<scope>: <what>`"]
    _, scope, what = m
    out = []
    if len(title) > 72:
        out.append("title: %d characters, 72 at most" % len(title))
    if title.endswith("."):
        out.append("title: no period at the end")
    if re_find("^[A-Z][a-z]", what):
        out.append("title: lower case")
    if re_find(r"(?i)^(init|add|new package)\b", what) and not re_find(r"^new package at \S+$", what):
        out.append("title: a new package is `<name>: new package at <version>`")
    elif scope == "updates" and not re_find(r"^\S.*, \d+ packages$", what):
        out.append("title: a batch is `updates: <group>, <count> packages`")
    elif "->" in what and not re_find(r"^\S+ -> \S+$", what):
        out.append("title: an update is `<name>: <old> -> <new>`")
    return out

# the lines below the heading, up to the next one
def section(body, name):
    out = None
    for line in body.splitlines():
        if out == None:
            if line.strip() == "## " + name:
                out = []
        elif line.startswith("## "):
            break
        else:
            out.append(line)
    return "\n".join(out or [])

def body_problems(body):
    body = re_sub("(?s)<!--.*?-->", "", body.replace("\r", ""))
    heads = [line.strip() for line in body.splitlines() if line.startswith("## ")]
    impact, tested = "## Impact" in heads, "## Tested" in heads
    out = []
    if not impact:
        out.append("description: no `## Impact` part")
    if not tested:
        out.append("description: no `## Tested` part")
    if impact and tested and heads.index("## Impact") > heads.index("## Tested"):
        out.append("description: `## Impact` comes before `## Tested`")
    if not re_sub("(?ms)^## .*", "", body).strip():
        out.append("description: no summary before the first heading")
    if impact:
        text = section(body, "Impact")
        if not re_find(r"(?m)^- Rebuilds: \d+ of \d+", text):
            out.append("Impact: `- Rebuilds: <count> of <total>` with numbers")
        if not re_find(r"(?m)^- Platforms: \S", text):
            out.append("Impact: `- Platforms: ...`")
        if not re_find(r"(?m)^- Risk: (low|medium|high)\b", text) or "low | medium | high" in text:
            out.append("Impact: `- Risk: low`, `medium` or `high`, with one reason")
    if tested and not re_find(r"(?m)^- \[[ xX]\] \S", section(body, "Tested")):
        out.append("Tested: one `- [ ]` or `- [x]` line at least")
    return out

def pr_format(title, body):
    """checks a title and a file with the description"""
    problems = title_problems(title) + body_problems(read(body))
    for p in problems:
        print("- " + p)
    return not problems

def main():
    cli(pr_format)
