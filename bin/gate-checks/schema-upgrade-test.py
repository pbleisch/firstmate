#!/usr/bin/env python3
"""Gate check: a database schema change comes with a test that upgrades from the previous version.

    schema-upgrade-test.py

For a Go project whose schemas carry a "...SchemaVersion = N" constant. It looks
at the changed lines of the non-test files that triggered it. With no schema
statement or version among them, it passes. Otherwise each raised version needs
a test added by the same change whose name says V<old>ToV<new>, or which sets the
stored version back to <old>. A schema statement with no raised version fails,
because nothing shows which upgrade to test. bin/fm-landing-gate.py owns the
interface: exit 0 pass, 10 fail, anything else is no result.
"""
import os
import re
import subprocess
import sys

BUMP = re.compile(r"^\s*(?:const\s+)?(\w*[sS]chemaVersion)\s*=\s*(\d+)")
SCHEMA = re.compile(r"\b(?:CREATE|ALTER|DROP)\s+(?:TABLE|INDEX|UNIQUE INDEX|VIEW|TRIGGER)\b|\bADD COLUMN\b|user_version\s*=", re.I)


def changed_lines(pathspec):
    diff = subprocess.run(["git", "-C", os.environ["GATE_REPO"], "diff", "--no-ext-diff", "--no-renames", "-U0",
                           os.environ["GATE_BASE"], os.environ["GATE_HEAD"], "--", *pathspec],
                          capture_output=True, text=True, check=True).stdout
    lines = [l for l in diff.splitlines() if l[:1] in "+-" and not l.startswith(("+++", "---"))]
    return [(l[0], l[1:]) for l in lines if not l[1:].lstrip().startswith("//")]


source = [p for p in os.environ["GATE_PATHS"].splitlines() if not p.endswith("_test.go")]
lines = changed_lines([":(literal)" + p for p in source]) if source else []
old, new = {}, {}
for sign, text in lines:
    m = BUMP.match(text)
    if m:
        (new if sign == "+" else old)[m[1]] = int(m[2])
raised = [(name, old[name], to) for name, to in new.items() if name in old and old[name] != to]
if not raised:
    touched = [text.strip() for sign, text in lines if SCHEMA.search(text)]
    if not touched:
        print("")
        sys.exit(0)
    print("the schema code changes, but no schema version is raised")
    sys.exit(10)
tests = "\n".join(text for sign, text in changed_lines(["*_test.go"]) if sign == "+")
missing = [f"{name} {a} to {b}" for name, a, b in raised
           if not re.search(rf"func Test\w*V{a}ToV{b}(?!\d)|\b(?:user_)?version\s*=\s*{a}\b", tests)]
if missing:
    print("no test upgrades " + ", ".join(missing))
    sys.exit(10)
print("upgrade tested: " + ", ".join(f"{name} {a} to {b}" for name, a, b in raised))
