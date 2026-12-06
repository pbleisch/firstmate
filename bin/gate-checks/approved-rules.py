#!/usr/bin/env python3
"""Gate check: the rule changes in a pull request are ones an approval on a writ ledger names.

    approved-rules.py --ledger <writer clone> --writ <program> --signers <file>
                      --project <name> [--at base|ledger]

The pull request's branch names what it builds: the last part of GATE_BRANCH is a
deliverable id, as a plan's is a task. That deliverable is covered when a grant is in
force for it on the ledger, or for a breakdown that has a step with that id; writ check
says which, at the corpus commit --at names: the pull request's merge base when the
ledger is the pull request's own repository ("base"), else the ledger clone's
origin/main ("ledger").

An approval covers only the rule changes it names, in a rule_changes list on the
deliverable or on the step: each item a map with project, paths (globs, matched as the
gate's own rules match, so * crosses /) and why. Only items whose project is --project
count, and only when the schema binds the list (deliverable: rule_changes in its hash;
breakdown: steps in its hash), so it cannot be edited after the approval without ending
it. Every path in GATE_PATHS must match one of those globs.

Pass (0) names the approval, its act and the covered paths; a finding (10) names what is
not covered, and the gate asks the question the evidence kind carries. A ledger, corpus
or commit that cannot be read is no result (2). writ_ledger.py owns how the ledger is
read; bin/fm-landing-gate.py owns the interface.
"""
import argparse
import fnmatch
import os
import sys

sys.dont_write_bytecode = True
from writ_ledger import Ledger, Unreadable, merge_base  # noqa: E402


def items(rule_changes, project):
    """The globs a bound rule_changes list gives <project>; anything malformed gives none."""
    out = []
    for item in rule_changes if isinstance(rule_changes, list) else []:
        if isinstance(item, dict) and item.get("project") == project and isinstance(item.get("paths"), list):
            out += [p for p in item["paths"] if isinstance(p, str)]
    return out


def approvals(ledger, name, at):
    """[(what is approved, its globs or None when its schema does not bind them, writ's line)]"""
    out = []
    entries = ledger.entries(at)
    deliverable = f"deliverable:{name}"
    granted, line = ledger.check(deliverable, at)
    if granted:
        fields = entries.get(deliverable, {}).get("fields") or {}
        out.append((deliverable, fields.get("rule_changes", []) if ledger.binds("deliverable", "rule_changes", at) else None, line))
    for entry, row in sorted(entries.items()):
        steps = (row.get("fields") or {}).get("steps") if row.get("type") == "breakdown" else None
        step = next((s for s in steps or [] if isinstance(s, dict) and s.get("id") == name), None)
        if step is None:
            continue
        granted, line = ledger.check(entry, at)
        if granted:
            out.append((f"step {name} of {entry}", step.get("rule_changes", []) if ledger.binds("breakdown", "steps", at) else None, line))
    return out


def main():
    p = argparse.ArgumentParser()
    for o in ("--ledger", "--writ", "--signers", "--project"):
        p.add_argument(o, required=True)
    p.add_argument("--at", choices=("base", "ledger"), default="ledger")
    a = p.parse_args()
    paths = [x for x in os.environ.get("GATE_PATHS", "").splitlines() if x]
    name = os.environ.get("GATE_BRANCH", "").rsplit("/", 1)[-1]
    if not name:
        print("approved-rules: the pull request's branch was not read, so it names no approved work")
        return 10
    try:
        if a.at == "base":
            repo = os.environ["GATE_REPO"]
            ledger = Ledger(a.ledger, a.writ, a.signers, repo=repo)
            at = merge_base(repo, os.environ["GATE_BASE"], os.environ["GATE_HEAD"])
        else:
            ledger = Ledger(a.ledger, a.writ, a.signers)
            at = ledger.rev("origin/main")
        found = approvals(ledger, name, at)
    except Unreadable as e:
        print(f"approved-rules: {e}")
        return 2
    where = f"on the ledger at {at[:12]}"
    if not found:
        print(f"approved-rules: no approved deliverable or step is named {name} {where}; the rule changes are not covered: "
              + ", ".join(paths))
        return 10
    covers = [(g, what) for what, rc, _ in found for g in items(rc, a.project)]
    unbound = [what for what, rc, _ in found if rc is None]
    uncovered = [x for x in paths if not any(fnmatch.fnmatchcase(x, g) for g, _ in covers)]
    if uncovered:
        named = [f"{what} names {', '.join(g for g, w in covers if w == what) or 'no rule change for ' + a.project}"
                 for what, rc, _ in found if rc is not None]
        named += [f"{what}: its schema does not bind a rule_changes list" for what in unbound]
        print(f"approved-rules: not covered: {', '.join(uncovered)} ({'; '.join(named)}) {where}")
        return 10
    used = sorted({w for x in paths for g, w in covers if fnmatch.fnmatchcase(x, g)})
    acts = "; ".join(line for what, _, line in found if what in used)
    print(f"approved-rules: covered by {', '.join(used)} {where}: {', '.join(paths) or 'no rule path'} - {acts}")
    return 0


if __name__ == "__main__":
    sys.exit(main())
