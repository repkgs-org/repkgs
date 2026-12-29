#!/usr/bin/env python3
# stands in for `jig nix-store`: logs argv and stdin, answers with paths made from their hash
import hashlib
import json
import os
import sys

args = sys.argv[1:]
text = "" if args[1] == "submit" else sys.stdin.read()
with open(os.environ["JIGLOG"], "a") as f:
    f.write(repr(args) + "\n" + text.rstrip("\n") + "\n")


def path(s, name):
    return f"/nix/store/{hashlib.sha256(s.encode()).hexdigest()[:32]}-{name}"


if args[1] == "fetchurls":
    rows = json.loads(text)
    print(
        json.dumps(
            [
                r
                | {
                    "drv": path(json.dumps(r), r["name"] + ".drv"),
                    "out": path("o" + json.dumps(r), r["name"]),
                }
                for r in rows
            ]
        )
    )
elif args[1] == "add-drv":
    print(path(text, args[2]))
