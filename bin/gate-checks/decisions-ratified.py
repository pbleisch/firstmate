#!/usr/bin/env python3
"""Gate check: a change to decision records only drafts; what is ratified stays the owner's.

    decisions-ratified.py [--ledger <writer clone> --writ <program> --signers <file>]

A decision binds once the owner ratifies it, as an act on the repository's writ ledger.
So agents may add a decision record, or edit one, while it is unratified: proposed, with
a recommended choice or with the choice left open. Each changed path in GATE_PATHS that
is a decision record (<dir>/decision/<id>.md, entry decision:<id>) is judged against the
pull request's merge base, and these are findings, the owner's to land:

    an edit to, or deletion of, a decision that is ratified at the merge base: writ status
        reads any state but never (ratified, edited since ratification, released, file
        absent) as ratified, so nothing a grant ever named is edited without asking
    a change that marks a decision ratified in the file instead of on the ledger: a
        ratified, accepted, approved, status or quote field in its header added or
        changed, or a body status line ("Status: accepted") added or changed, unless the
        status it states is proposed, draft, open or unratified

With no --ledger the repository has no ledger, so nothing can be ratified anywhere but
in the file: every decision at the merge base counts as ratified, and adding one is
marking it ratified in the file. Nothing is weaker than asking for every decision.

Exit 0 names what was drafted, 10 the findings, and anything else is no result (an
unreadable commit or ledger). writ_ledger.py owns how the ledger is read;
bin/fm-landing-gate.py owns the interface.
"""
import argparse
import os
import re
import sys

sys.dont_write_bytecode = True
from writ_ledger import Ledger, Unreadable, merge_base, show  # noqa: E402

FIELDS = ("ratified", "accepted", "approved", "status", "quote")
OPEN = re.compile(r"\b(proposed|draft|open|unratified)\b", re.I)
SETTLED = re.compile(r"\b(ratified|accepted|approved|decided|final)\b", re.I)


def marks(text):
    """{marker: its text} for what in a record claims the decision is settled"""
    out = {}
    head = re.match(r"---\n(.*?)\n---\n", text or "", re.S)
    lines = head[1].splitlines() if head else []
    for i, line in enumerate(lines):
        m = re.match(r"( *)(\w+):", line)
        if m and m[2].lower() in FIELDS:
            block = [line]
            for more in lines[i + 1:]:
                if more.strip() and len(more) - len(more.lstrip()) <= len(m[1]):
                    break
                block.append(more)
            out[m[2].lower()] = "\n".join(block)
    status = [l for l in (text or "")[head.end() if head else 0:].splitlines() if re.match(r"^\W*Status\W+\w", l)]
    if status:
        out["status line"] = "\n".join(status)
    return {k: v for k, v in out.items() if not (k.startswith("status") and OPEN.search(v) and not SETTLED.search(v))}


def main():
    p = argparse.ArgumentParser()
    for o in ("--ledger", "--writ", "--signers"):
        p.add_argument(o)
    a = p.parse_args()
    repo, base, head = (os.environ[k] for k in ("GATE_REPO", "GATE_BASE", "GATE_HEAD"))
    if a.ledger and not (a.writ and a.signers):
        print("decisions: --ledger needs --writ and --signers")
        return 2
    try:
        mb = merge_base(repo, base, head)
        standing = Ledger(a.ledger, a.writ, a.signers, repo=repo).status(mb) if a.ledger else None
    except Unreadable as e:
        print(f"decisions: {e}")
        return 2
    found, drafted = [], []
    for path in filter(None, os.environ.get("GATE_PATHS", "").splitlines()):
        m = re.fullmatch(r"(?:.*/)?decision/([^/]+)\.md", path)
        old, new = show(repo, mb, path), show(repo, head, path)
        if old is None and new is None:
            continue
        if not m:
            found.append(f"{path} is not a decision record")
            continue
        entry = f"decision:{m[1]}"
        if standing is None:
            state, word = ("granted", "ratified: the repository has no ledger") if old is not None else ("never", "unratified")
        else:
            state, word = standing.get(entry, ("never", "unratified"))
        if state != "never":
            found.append(f"{'deletes' if new is None else 'edits'} {entry} ({word})")
            continue
        if standing is None and old is None:
            found.append(f"adds {entry}: with no ledger, a decision in the file is its own ratification")
            continue
        marked = sorted(k for k, v in marks(new).items() if marks(old).get(k) != v) if new is not None else []
        if marked:
            found.append(f"marks {entry} ratified in the file ({', '.join(marked)})")
            continue
        drafted.append(f"{'adds' if old is None else 'deletes' if new is None else 'edits'} {entry}")
    if found:
        print("decisions: " + "; ".join(found))
        return 10
    print("decisions: unratified drafts only: " + (", ".join(drafted) or "no decision changed"))
    return 0


if __name__ == "__main__":
    sys.exit(main())
