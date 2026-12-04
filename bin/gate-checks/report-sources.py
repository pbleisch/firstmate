#!/usr/bin/env python3
"""Gate check for a written report: it starts with a summary, and every file it cites exists.

    report-sources.py

Cited files are the absolute paths in the report, in backticks or as link targets, that
lie in this user's home directory; any other path may name another machine. A path with a
placeholder or wildcard is skipped. bin/fm-landing-gate.py owns the
interface: exit 0 pass, 10 fail, anything else is no result.
"""
import os
import re
import sys

text = open(os.environ["GATE_FILE"], encoding="utf-8").read()
cited = {c.rstrip(".,;:)") for c in re.findall(r"`(/[^`\s]+)`|\]\((/[^)\s]+)\)", text) for c in c if c}
cited = {re.sub(r"(:\d+(-\d+)?|#.*)$", "", c) for c in cited if c.startswith(os.path.expanduser("~") + "/") and not re.search(r"[*<>{}$]", c)}
problems = [f"{c} does not exist" for c in sorted(cited) if not os.path.exists(c)]
headings = re.findall(r"^## +(.+)$", text, re.M)
if not headings or not re.search(r"summary|answer|verdict", headings[0], re.I):
    problems.insert(0, "the first section is not a summary")
print("; ".join(problems[:5]) or f"{len(cited)} cited file(s) exist")
sys.exit(10 if problems else 0)
