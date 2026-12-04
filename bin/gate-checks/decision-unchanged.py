#!/usr/bin/env python3
"""Gate check: edits to existing decision records leave the decision itself alone.

    decision-unchanged.py

The decision is what states it: the title, the first word of the status line, and the
opening paragraph under "## Decision". Edits to anything else pass and are named, so they
can be reported. New records pass. A deleted record, or an old one without one of those
three parts, counts as a changed decision. bin/fm-landing-gate.py owns the interface:
exit 0 pass, 10 fail, anything else is no result.
"""
import os
import re
import subprocess
import sys

REPO, BASE, HEAD = (os.environ[k] for k in ("GATE_REPO", "GATE_BASE", "GATE_HEAD"))


def show(rev, path):
    r = subprocess.run(["git", "-C", REPO, "show", f"{rev}:{path}"], capture_output=True, text=True)
    return r.stdout if r.returncode == 0 else None


def decision(text):
    parts = [re.search(p, text, re.M) for p in (r"^# +(.+)$", r"^\W*Status\W+(\w+)", r"^## Decision\s*\n+((?:.+\n?)+)")]
    return [" ".join(m[1].split()) for m in parts] if all(parts) else None


for rev in (BASE, HEAD):                               # an unreadable commit is no result, not a pass
    subprocess.run(["git", "-C", REPO, "cat-file", "-e", rev + "^{commit}"], check=True)
changed, edited = [], []
for path in os.environ["GATE_PATHS"].splitlines():
    old, new = show(BASE, path), show(HEAD, path)
    if old is None:
        continue
    same = new is not None and decision(old) is not None and decision(old) == decision(new)
    (edited if same else changed).append(path)
print(", ".join(changed) or ("edited, decision unchanged: " + ", ".join(edited) if edited else ""))
sys.exit(10 if changed else 0)
