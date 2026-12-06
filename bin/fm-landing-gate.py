#!/usr/bin/env python3
"""The landing gate: collect the evidence for one change, then decide LAND, REWORK or ASK.

    fm-landing-gate.py pr <pr-url> --login <tea login> --head <sha> --base <sha> --repo <git dir>
                       [--guard <merge-guard record>] [--person-said <words>]
    fm-landing-gate.py attempts <pr-url> --login <tea login>
    fm-landing-gate.py file <project> <kind of work> <path> --author <task>
    fm-landing-gate.py record <project> <kind> (--head <sha> | --file <path>) --result pass|fail
                       --by <who> --proof <path or url> [--producer person] [--version <v>]
                       [--plan <task> --value <n> [--guard-value <name>=<n>]... [--ceiling <n>]]
    fm-landing-gate.py adopt <project> <candidate dir> [--words <the person's words>]
    fm-landing-gate.py undo <pr-url> --head <sha> --base <sha> --repo <git dir>
    fm-landing-gate.py resume <project> --words <the person's words>
    fm-landing-gate.py rebut <project> <kind> --head <sha> --by <task> --words <the worker's rebuttal>
    fm-landing-gate.py spend <project> [--since <YYYY-MM-DD>]
    fm-landing-gate.py audit-queue <project> [--json]
    fm-landing-gate.py audit-reviewed <project> <id> --review <path or url> --verdict confirmed|false-alarm|cant-tell...
    fm-landing-gate.py audit-sweep
    fm-landing-gate.py selftest

bin/fm_gate_decide.py owns the decision and what evidence means. This script finds
the facts, hands them over and records the answer. It merges nothing.
bin/fm-pr-merge.sh runs "pr" before a Forgejo merge and keeps all its own checks.
Needs Python 3.11 or newer.

A project's gate is the private directory data/charters/<project>.gate/:

    rules.toml          repository = "https://host/owner/repo", max_attempts = 3
                        [work] code = ["build"]           standard evidence per kind of work
                        [[when]] paths = [], except = [], needs = []    evidence triggered by paths
                        [digest] code = ["security"]      deprecated spelling of audit mode for that work
    evidence/<kind>.toml  one file per kind; adding a kind is adding a file
                        about     what it shows
                        mode      "enforced" (the default) or "audit"; anything else is refused at adopt
                        producer  who makes it: ci, firstmate, measurement, assessment, person
                        source    how it is read: job (with job = "<CI job>"), main, merge-guard,
                                  run (with run = ["<script>", args]), assessment, or recorded
                        [ask]     question, changes, default = "land" or "back": a failure is then
                                  the person's to settle. producer "person" always asks
    plans/<task>.toml   evidence = [] and [[target]] tables of an approved plan, applied to a pull
                        request whose branch ends in /<task>. bin/fm_gate_decide.py judge_target reads
                        name, bar, better, close, max_attempts, patience, min_gain and guards
    checks/<script>     the project's own run scripts; shared ones are in bin/gate-checks/
    assessments/        the Batch under way for each head; results.jsonl keeps what it found
    calibration/<kind>.json   an assessment's runs on known mistakes: a list of {version, at,
                        cases: [{case, expected, got, proof}]}. A version counts once its run holds
                        a known mistake and every case has an outcome. "adopt" copies one in when
                        the gate has none for that kind
    results.jsonl, answers in it too: what "record" wrote. decisions.jsonl: every decision with its
                        facts. cases.json, known-bad.json: saved cases that "adopt" replays
    audit-reviews.jsonl one row per reviewed audit result: id, kind, on, review, verdicts.
                        audit-tally.json: the counts per kind, rewritten from both at each review
    landings.jsonl      what happened on the target branch after each landing; bin/fm-landing-undo.py
                        writes it and its header owns the rows
    paused.json         two undos in a row paused landing; "resume" clears it

A repository with no such directory has no gate. Removing the directory turns it off.

An undo is the one change allowed to put old content back, and undo_of below is the only owner
of when: its base is a landing that landings.jsonl records as broken (a check failed on the
target branch after it, and again on one re-run), so nothing has landed since, and its head
holds exactly the tree the target branch held just before that landing (the landing's first
parent). "pr" then judges it as work "undo" with no changed paths, reading "restores" and
"broken" from that record: an evidence kind with source = "restores" or "broken" and producer
"firstmate". A gate whose rules name no undo work answers no LAND for it. "undo" prints
"undo: <what it restores>" and exits 0 when the pull request is such an undo, else 1;
bin/fm-pr-merge.sh asks it before setting aside the content guard's stale-tree finding, and
only that one. While paused.json exists "pr" answers ASK with its question.

A source = "assessment" kind is bin/fm_gate_assess.py's model reading of a pull request at its
head, with producer "assessment" and the optional fields models, effort, omit (globs shown by name
only) and collapse (directories listed as a count); that file's header owns the prompt, what the
models see and the verdict. The first "pr" at a head with no result submits one Batch through the
`ant` sign-in and answers WAIT; later runs read it, and the finished assessment is written to
results.jsonl as a fact: version (prompt, models, effort), result, each model's verdict and
findings, cost and the Batch. A failed try is written as no result and tried once more. Like all
evidence it counts only for that head, so a new head is assessed again. A block is REWORK, and a
pass is never evidence of safety: it counts only for a calibrated version and is left out of the
question's "Checked" line. "rebut" records a worker's dispute of a block on that head; it never
clears the block, it only turns it into a question for the person, with the finding and the
rebuttal, when the kind has an [ask] table. Findings that do not block (medium and above) and the
cost are "gate-note:" lines, the findings marked "follow-up". "spend" totals the cost.

A run script gets GATE_REPO, GATE_BASE, GATE_HEAD, GATE_BRANCH (the pull request's head
branch, empty when the forge could not be read) and GATE_PATHS (the changed paths that
called for it), or GATE_FILE. Exit 0 is a pass, 10 a fail, anything else no result; its
first output line is the detail. bin/gate-checks/approved-rules.py and decisions-ratified.py
read a writ ledger: an approval that names the rule changes a step makes, and which
decisions are ratified.

"adopt" is the only way the rules, kinds and plans change: the gate stops with "rules" when
they differ from what was adopted. It installs a candidate directory by itself only when every
difference makes answers stricter, no past case moves to LAND, at least one known mistake is
stopped, and at most 1 good landing in 20 is held up. Anything else, and every new plan, needs
--words, the person's own.

A kind's mode decides whether its result counts. An enforced kind counts as described above. An
audit kind is collected and run wherever the rules would need it, and bin/fm_gate_decide.py judges
it on its own, but its result, a failure, timeout or missing result included, never changes or
holds up the answer. [digest] <work> = [kinds] is the old spelling: those kinds are audit for that
work unless it needs them. Each audit result with a result is written to results.jsonl with
mode = "audit", would (what it would have answered: LAND, REWORK or ASK) and findings (how many);
a kind the gate reads itself (job, run, main, merge-guard) is written there too, with its source,
for the review only, and never read back as evidence. The notes say
"gate-note: audit: <kind>: <n> findings; would have answered <answer>" and one
"audit: <kind>: finding:" line each; an audit assessment's findings are never follow-ups. An
audit assessment that comes back after its change landed is read by "audit-sweep".

"audit-queue" lists the audit results to review: not yet reviewed, and carrying findings or
answering REWORK or ASK where the gate's newest answer on that head was LAND; then the tally per
kind. "audit-reviewed" marks one reviewed, with a pointer to the review and a verdict per finding
it judged. "audit-sweep" runs in the watcher's check sweep while a gate exists: it reads finished
audit assessments, then prints one line per project whose queue has an item older than
FM_GATE_AUDIT_AFTER_HOURS (4) or more than FM_GATE_AUDIT_OVER (5) items, once per new item and
again a day later while it waits; state/gate-audit/<project>.json remembers what it said. The
.agents/skills/gate-audit-review skill owns what firstmate does with that line. "adopt" names each
change of mode ("security moves from audit to enforced"), which always needs --words, and the
replay never counts an audit kind as changing an answer.

Output of pr and file: "gate: LAND|WAIT|REWORK|ASK|NONE", then "gate-why:" and "gate-note:" lines.
ASK adds "gate-question: <file>", the five lines to put to the person. WAIT is a REWORK where
evidence is still to come. Exit 0 LAND or NONE, 10 REWORK, 11 WAIT, 20 ASK, anything else an error.
"""
import argparse
import datetime as dt
import hashlib
import json
import os
import re
import shutil
import subprocess
import sys
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parent))
sys.dont_write_bytecode = True
from fm_gate_decide import (ASK, AUDIT, ENFORCED, FAIL, LAND, MODES, PASS, REWORK, UNKNOWN, WAIT, alone,  # noqa: E402
                            audited, decide, is_audit, needed, selftest)

try:
    import tomllib
except ImportError:
    sys.exit("error: the landing gate needs Python 3.11 or newer")

HOME = Path(os.environ.get("FM_HOME") or Path(__file__).resolve().parent.parent)
CHARTERS = Path(os.environ.get("FM_DATA_OVERRIDE") or HOME / "data") / "charters"
STATE = Path(os.environ.get("FM_STATE_OVERRIDE") or HOME / "state")
VERDICTS = ("confirmed", "false-alarm", "cant-tell")
SHARED_CHECKS = Path(__file__).resolve().parent / "gate-checks"
EXIT = {"LAND": 0, "NONE": 0, "REWORK": 10, "WAIT": 11, "ASK": 20}
CONFIG_PARTS = ("rules.toml", "evidence/*.toml", "plans/*.toml", "checks/*")


def now():
    return dt.datetime.now(dt.timezone.utc).isoformat(timespec="seconds")


def jsonl(path):
    return [json.loads(l) for l in path.read_text().splitlines() if l.strip()] if path.exists() else []


def append(path, row):
    with open(path, "a") as f:
        f.write(json.dumps(row, separators=(",", ":")) + "\n")


def load(gate):
    """a gate directory -> {rules, kinds, plans, digest}"""
    files = sorted(p for part in CONFIG_PARTS for p in gate.glob(part) if p.is_file() and not p.name.startswith("."))
    digest = hashlib.sha256()
    for p in files:
        digest.update(f"{p.relative_to(gate)}\0{p.stat().st_size}\0".encode() + p.read_bytes())
    toml = lambda part: {p.stem: tomllib.loads(p.read_text()) for p in files if p.parent.name == part and p.suffix == ".toml"}
    return {"rules": tomllib.loads((gate / "rules.toml").read_text()), "kinds": toml("evidence"),
            "plans": toml("plans"), "digest": digest.hexdigest()}


def gate_for(url):
    for gate in sorted(CHARTERS.glob("*.gate")):
        repository = load(gate)["rules"].get("repository", "")
        if repository and url.startswith(repository.rstrip("/") + "/pulls/"):
            return gate
    return None


def project_gate(project):
    gate = CHARTERS / f"{project}.gate"
    if not re.fullmatch(r"[\w-]+", project) or not (gate / "rules.toml").exists():
        sys.exit(f"error: {project} has no landing gate")
    return gate


def adopted(gate, config):
    path = gate / "adopted.json"
    return path.exists() and json.loads(path.read_text()).get("digest") == config["digest"]


class Forge:
    """Read-only calls to one repository. Job results come from the server; commit statuses can be posted by anyone."""

    def __init__(self, url, login):
        m = re.fullmatch(r"https://[^/]+/([^/]+/[^/]+)/pulls/(\d+)", url)
        if not m:
            sys.exit("error: not a Forgejo pull request URL")
        self.path, self.number, self.login, self.seen = m[1], int(m[2]), login, {}

    def get(self, endpoint, key=None):
        if endpoint not in self.seen:
            r = subprocess.run(["tea", "api", "--login", self.login, "--repo", self.path, "/repos/{owner}/{repo}" + endpoint],
                               capture_output=True, text=True, timeout=15)
            self.seen[endpoint] = json.loads(r.stdout)
        body = self.seen[endpoint]
        return body[key] if key else body               # an error body has no such key and raises

    def jobs(self, sha, event):
        """(latest run of each workflow for this commit, {job name: [result, link]})"""
        runs = {}
        for run in sorted(self.get(f"/actions/runs?head_sha={sha}&event={event}&limit=50", "workflow_runs"), key=lambda r: r["id"]):
            if run["head_sha"] == sha and run["event"] == event:
                runs[run["path"]] = run
        out = {}
        for run in runs.values():
            for job in self.get(f"/actions/runs/{run['id']}/jobs", "jobs"):
                result = {"success": PASS, "failure": FAIL}.get(job.get("conclusion"), UNKNOWN)
                old = out.get(job["name"], [PASS, ""])[0]      # two jobs of one name: the worse result counts
                worse = min(old, result, key=(FAIL, UNKNOWN, PASS).index)
                out[job["name"]] = [worse, job.get("html_url") or run.get("html_url")]
        return list(runs.values()), out

    def failed_heads(self):
        runs = self.get("/actions/runs?event=pull_request&status=failure&limit=50", "workflow_runs")
        return {r["head_sha"] for r in runs if r["conclusion"] == "failure" and r["path"].endswith(f"@refs/pull/{self.number}/head")}


def earlier_failures(gate, forge, link):
    """Heads of this change that failed: in CI, or on evidence the gate judged."""
    return forge.failed_heads() | {r["on"] for r in jsonl(gate / "decisions.jsonl")
                                   if r["link"] == link and any(w["state"] == FAIL for w in r["why"])}


def main_state(forge, base, head):
    """Main is green, or every job that did not pass there passes on this content."""
    runs, there = forge.jobs(base, "push")
    link = runs[-1]["html_url"] if runs else ""
    if not runs or any(r["status"] != "completed" for r in runs):
        return UNKNOWN, f"the checks on the target branch at {base[:9]} have not finished", link
    bad = sorted(n for n, (result, _) in there.items() if result != PASS)
    if not there or not bad:
        return (PASS, "the target branch is green", link) if there else (UNKNOWN, "the target branch has no job results", link)
    here = forge.jobs(head, "pull_request")[1]
    if all(here.get(n, [UNKNOWN])[0] == PASS for n in bad):
        return PASS, f"repairs the target branch: {', '.join(bad)}", link
    return UNKNOWN, f"the target branch is red ({', '.join(bad)}): only its repair may land", link


def run_check(gate, kind, env):
    argv = kind["run"]
    script = next((p for p in (gate / "checks" / argv[0], SHARED_CHECKS / argv[0]) if p.is_file()), None)
    if not script or Path(argv[0]).name != argv[0]:
        return UNKNOWN, f"no check script named {argv[0]}", ""
    r = subprocess.run([str(script), *argv[1:]], capture_output=True, text=True, timeout=10, env=dict(os.environ, **env))
    detail = (r.stdout.strip().splitlines() or [""])[0][:300]
    return {0: PASS, 10: FAIL}.get(r.returncode, UNKNOWN), detail or ("" if r.returncode in (0, 10) else "the check could not run"), str(script)


def merge_guard(path, head):
    text = Path(path).read_text() if path and Path(path).is_file() else ""
    lines = [l.split("=", 1) for l in text.split("\nstat:", 1)[0].splitlines() if "=" in l]
    fields = dict(lines)
    if fields.get("head") != head or fields.get("verdict") not in ("pass", "refused"):
        return UNKNOWN, "the content guard has no result for this head", path or ""
    return (PASS if fields["verdict"] == "pass" else FAIL), "; ".join(v for k, v in lines if k == "hit"), path


def assessment(gate, name, kind, facts, repo, base, head, keep=None):
    """A model assessment of this head -> a new evidence row, or None when results.jsonl already holds it.
    keep(row) is what results.jsonl gets for a finished one: an audit kind's adds what it would have answered."""
    import fm_gate_assess as fa
    models, effort = kind.get("models") or fa.MODELS, kind.get("effort") or fa.EFFORT
    version = fa.version(models, effort)
    log = gate / "results.jsonl"
    done = [r for r in jsonl(log) if r["on"] == head and r["kind"] == name and r.get("version") == version
            and r.get("producer") == "assessment"]
    if any(r["result"] in (PASS, FAIL) for r in done) or len(done) >= 2:
        return None
    row = {"kind": name, "on": head, "producer": "assessment", "by": "firstmate", "version": version}
    pending = gate / "assessments" / f"{head}-{name}.json"
    if not pending.exists():
        pending.parent.mkdir(exist_ok=True)
        message = fa.context(repo, base, head, facts.get("title", ""), kind.get("omit", []), kind.get("collapse", []))
        try:
            fd = os.open(pending, os.O_CREAT | os.O_EXCL | os.O_WRONLY, 0o600)
        except FileExistsError:                            # another run is submitting it right now
            return dict(row, result=UNKNOWN, detail="the assessment is being submitted", proof="")
        try:
            batch = fa.submit(fa.requests(message, models, effort, tag=name))
        except Exception:
            os.close(fd)
            pending.unlink()
            raise
        with os.fdopen(fd, "w") as f:
            json.dump({"batch": batch, "models": models, "version": version, "at": now()}, f)
        return dict(row, result=UNKNOWN, detail=f"the assessment was submitted (Batch {batch})", proof=batch)
    return read_batch(gate, pending, row, keep)


def read_batch(gate, pending, row, keep=None):
    """A submitted assessment -> its finished row, written to results.jsonl once, or a no-result row while it runs."""
    import fm_gate_assess as fa
    job = json.loads(pending.read_text())
    got = fa.fetch(job["batch"])
    if got is None:
        return dict(row, result=UNKNOWN, detail=f"the assessment is running (Batch {job['batch']}, since {job['at']})", proof=job["batch"])
    answers = [fa.answer(m, got.get(f"{row['kind']}-{i}")) for i, m in enumerate(job["models"])]
    result, detail = fa.combine(answers)
    row.update(result=result, detail=detail, proof=f"Batch {job['batch']}", at=now(), models=answers,
               cost_usd=round(sum(a.get("cost_usd", 0) for a in answers), 4), followups=fa.followups(answers))
    log = gate / "results.jsonl"
    if not any(r.get("proof") == row["proof"] and r["kind"] == row["kind"] and r["on"] == row["on"] for r in jsonl(log)):
        append(log, keep(row) if keep else row)                # the gate and the sweep may both read it
    pending.unlink(missing_ok=True)
    return row


def calibrated(gate, config):
    """{assessment kind: its versions with a complete calibration run that holds a known mistake}"""
    out = {}
    for name, kind in config["kinds"].items():
        path = gate / "calibration" / f"{name}.json"
        if kind.get("producer") == "assessment" and path.exists():
            runs = json.loads(path.read_text())
            out[name] = [r["version"] for r in runs if any(c["expected"] == FAIL for c in r["cases"])
                         and all(c.get("got") in (PASS, FAIL) and c.get("proof") for c in r["cases"])]
    return out


def findings(row):
    """What one audit result found, a line each: an assessment's findings, or a failing check's detail."""
    if row.get("producer") != "assessment" or "models" not in row:
        return [row.get("detail") or "failed"] if row.get("result") == FAIL else []
    seen, out = set(), []
    for a in row["models"]:
        for f in a.get("findings") or []:
            if (f.get("title"), f.get("location")) not in seen:
                seen.add((f.get("title"), f.get("location")))
                out.append(f"{f.get('severity')}, {f.get('confidence')} confidence: {f.get('title')} at {f.get('location')}"
                           f" - {f.get('exploit')} [{a['model']}]"[:400])
    return out


def stamp(row, name, facts, config):
    """An audit kind's result as results.jsonl keeps it: what it would have answered, and how many findings."""
    content = facts.get("content") or row.get("on")
    judged = dict(facts, content=content, authors=facts.get("authors") or [], evidence=[dict(row, content=content)])
    return dict(row, mode=AUDIT, would=alone(name, judged, config)[0], findings=len(findings(row)), at=row.get("at") or now())


def keep_read(gate, entry, name, facts, config):
    """Write an audit kind the gate reads itself to results.jsonl, once per result, for the review."""
    row = {k: v for k, v in entry.items() if k != "content"}
    if not any(r.get("source") == row["source"] and all(r.get(k) == row.get(k) for k in ("kind", "on", "result", "detail"))
               for r in jsonl(gate / "results.jsonl")):
        append(gate / "results.jsonl", stamp(row, name, facts, config))


def collect(gate, config, facts, on, readers, env):
    """Add to facts the evidence each needed kind's definition says how to read, and put the
    audit kinds' results in facts["reported"], which only decide()'s audit reads."""
    facts["calibrated"] = calibrated(gate, config)
    # A row with a source is a copy of a result the gate reads itself, kept for the audit review.
    recorded = [r for r in jsonl(gate / "results.jsonl") if r["on"] == on and "source" not in r]
    rows = {}                                              # the newest record per kind, maker and version counts
    for r in recorded:
        rows[r["kind"], r["producer"], r.get("version")] = dict(r, content=facts["content"])
    need, audit = needed(facts, config), audited(facts, config)
    facts["evidence"] = [e for e in rows.values() if e["kind"] not in audit]
    facts["reported"] = [e for e in rows.values() if e["kind"] in audit]
    for name, touched in [*need.items(), *audit.items()]:
        kind = config["kinds"].get(name, {})
        source = kind.get("source")
        if source in (None, "recorded"):
            continue
        into = facts["reported"] if name in audit else facts["evidence"]
        if source == "assessment" and "assessment" in readers:
            keep = (lambda r, n=name: stamp(r, n, facts, config)) if name in audit else None
            try:
                row = readers["assessment"](name, kind, keep)
            except Exception as e:                         # an assessment that could not run is no result
                row = {"kind": name, "result": UNKNOWN, "detail": f"the assessment could not run ({type(e).__name__}: {str(e)[:120]})",
                       "producer": "assessment", "by": "firstmate", "proof": ""}
            if row:
                into.append(dict(row, content=facts["content"]))
            continue
        try:
            if source == "run":
                result, detail, proof = run_check(gate, kind, dict(env, GATE_PATHS="\n".join(touched)))
            else:
                result, detail, proof = readers[source](kind)
        except Exception as e:                             # unreadable evidence is no result, never a pass
            result, detail, proof = UNKNOWN, f"could not be read ({type(e).__name__})", ""
        by = "ci" if source == "job" else "firstmate"
        entry = {"kind": name, "result": result, "detail": detail, "proof": proof,
                 "content": facts["content"], "producer": kind.get("producer"), "by": by}
        into.append(entry)
        if name in audit and result in (PASS, FAIL):
            keep_read(gate, dict(entry, on=on, source=source), name, facts, config)


def question(config, facts, asks, passed, link):
    """The five lines put to the person."""
    q, changes, default = [], [], "land"
    for w in asks:
        ask = config["kinds"].get(w["evidence"], {}).get("ask", {})
        detail = w["detail"] or ", ".join(w["paths"][:3]) + (f" and {len(w['paths']) - 3} more" if len(w["paths"]) > 3 else "")
        if ask:
            q.append(ask["question"])
            changes.append(f"{ask['changes'].rstrip('.')} ({detail}).")
            default = "back" if ask.get("default") == "back" else default
        elif w["evidence"] == "attempts":
            q.append("Keep trying on this change?")
            changes.append(f"It is {detail}.")
            default = "back"
        else:
            q.append(f"Accept {w['evidence']} below its bar?")
            changes.append(f"It counts as done at {detail}.")
    land, back = "accept it and land", "send it back"
    a, b = (land, back) if default == "land" else (back, land)
    if any(w["evidence"] == "attempts" for w in asks):
        a, b = "let the worker try a different way", "drop the change"
    checked = ", ".join(sorted(p["evidence"] for p in passed      # a passing assessment shows nothing is safe
                               if config["kinds"].get(p["evidence"], {}).get("producer") != "assessment")) or "nothing yet"
    return "\n".join([f"**{' '.join(q)}**", f"**What changes:** {facts.get('title', '')}. {' '.join(changes)}",
                      f"**Checked:** {checked} passed on exactly this version.",
                      f"**Choose:** (A) {a}, *default*; (B) {b}.", link]) + "\n"


def finish(gate, config, facts, link):
    if not adopted(gate, config):
        facts["problems"] = facts.get("problems", []) + ["the rules differ from the ones that were adopted"]
    d = decide(facts, config)
    answer = "WAIT" if d["answer"] == REWORK and d["wait"] else d["answer"]
    row = {"link": link, "on": facts.get("on"), "answer": answer, "why": d["why"], "rules": config["digest"][:12],
           "audit": [{"evidence": a["evidence"], "would": a["would"]} for a in d.get("audit", [])]}
    log = gate / "decisions.jsonl"
    last = next((r for r in reversed(jsonl(log)) if r["link"] == link), None)
    if not last or any(last.get(k) != row[k] for k in row):    # a waiting change is judged on every sweep
        append(log, dict(row, at=now(), facts=facts))
    print(f"gate: {answer}")
    for w in d["why"]:
        print(f"gate-why: {w['evidence']}: {w['detail'] or ', '.join(w['paths'][:5]) or w['state']}")
    for p in d["passed"]:
        if config["kinds"].get(p["evidence"], {}).get("ask") and p["detail"]:
            print(f"gate-note: {p['evidence']}: {p['detail']}")
    for line in assessment_notes(facts) + audit_notes(facts, d.get("audit", [])):
        print(f"gate-note: {line}")
    asks = d["why"] if answer == ASK else d.get("ask_now", [])
    asks = [w for w in asks if w["state"] == "ask"]
    if asks:
        path = gate / "questions" / (re.sub(r"\W+", "-", link)[-80:].strip("-") + ".md")
        path.parent.mkdir(exist_ok=True)
        path.write_text(question(config, facts, asks, d["passed"], link))
        print(f"gate-question: {path}")
    return EXIT[answer]


def assessment_notes(facts):
    """What the assessments on this content cost and, for an enforced kind, found beyond any block."""
    out = []
    for audit, rows in ((False, facts.get("evidence") or []), (True, facts.get("reported") or [])):
        for e in rows:
            if e.get("producer") != "assessment" or "models" not in e or e.get("content") != facts.get("content"):
                continue
            models = " and ".join(a["model"] for a in e["models"])
            out.append(f"{e['kind']}: assessed by {models} for {e.get('cost_usd', 0):.2f} USD ({e['proof']})")
            out += [] if audit else [f"{e['kind']}: follow-up: {f}" for f in e.get("followups", [])]
    return out


def audit_notes(facts, audit):
    """What each audit kind found on this content and would have answered; it changed nothing."""
    out = []
    for a in audit:
        name = a["evidence"]
        if a["would"] == WAIT:
            out.append(f"audit: {name}: no result yet" + (f": {a['detail']}" if a["detail"] else ""))
            continue
        rows = [e for e in facts.get("reported") or [] if e.get("kind") == name and e.get("result") in (PASS, FAIL)
                and e.get("content") == facts.get("content")]
        found = list(dict.fromkeys(f for e in rows for f in findings(e)))
        out.append(f"audit: {name}: {len(found)} finding{'' if len(found) == 1 else 's'}; would have answered {a['would']}")
        out += [f"audit: {name}: finding: {f}" for f in found]
    return out


def undo_of(gate, repo, base, head):
    """The broken landing <head> undoes on <base>, with what it restores, or None."""
    broken = [r for r in jsonl(gate / "landings.jsonl") if r.get("landing") == base and r.get("state") == "broken"]
    if not broken:
        return None
    git = lambda *c: subprocess.run(["git", "-C", repo, *c], capture_output=True, text=True).stdout.strip()
    before, tree = git("rev-parse", "--verify", "-q", base + "^1^{tree}"), git("rev-parse", "--verify", "-q", head + "^{tree}")
    if not before or tree != before or broken[-1].get("restores") != before:
        return None
    return broken[-1]


def paused(gate):
    path = gate / "paused.json"
    return json.loads(path.read_text()) if path.exists() else None


def pause(gate, undone):
    """Two undos in a row: stop landing and write the question for the person."""
    project = gate.name[:-len(".gate")]
    names = lambda r: ", ".join(r.get("failing") or ["its checks"])
    path = gate / "questions" / f"{project}-paused.md"
    path.parent.mkdir(exist_ok=True)
    path.write_text("\n".join([
        f"**Keep landing {project} changes automatically?**",
        f"**What changes:** two landings in a row broke the target branch and were undone: "
        + "; ".join(f"{r['link']} (failed {names(r)})" for r in undone) + f". Nothing lands on {project} until you answer.",
        "**Checked:** each failure held on a re-run, and each undo restored exactly the tree from before its landing.",
        "**Choose:** (A) keep it paused and look first, *default*; (B) resume automatic landing.",
        undone[-1]["link"]]) + "\n")
    row = {"at": now(), "undone": [r["link"] for r in undone], "question": str(path)}
    (gate / "paused.json").write_text(json.dumps(row, indent=1) + "\n")
    return path


def cmd_undo(a):
    gate = gate_for(a.url)
    u = gate and undo_of(gate, a.repo, a.base, a.head)
    if not u:
        print("undo: no - this is not the undo of a broken landing that restores the tree from before it")
        return 1
    print(f"undo: restores {u['restores'][:12]}, the tree before {u['link']}, after the target branch failed "
          f"{', '.join(u.get('failing') or ['its checks'])} there")
    return 0


def cmd_resume(a):
    gate = project_gate(a.project)
    if not paused(gate):
        print(f"{a.project} is not paused")
        return 0
    append(gate / "landings.jsonl", {"at": now(), "state": "resumed", "words": a.words})
    (gate / "paused.json").unlink()
    print(f"resumed: {a.project} lands again")
    return 0


def cmd_pr(a):
    gate = gate_for(a.url)
    if not gate:
        print("gate: NONE")
        return 0
    config = load(gate)
    held = paused(gate)
    if held:
        print("gate: ASK")
        print(f"gate-why: paused: two landings in a row were undone ({', '.join(held['undone'])})")
        print(f"gate-question: {held['question']}")
        return EXIT["ASK"]
    forge = Forge(a.url, a.login)
    git = lambda *c: subprocess.run(["git", "-C", a.repo, "-c", "core.quotePath=false", *c], capture_output=True, text=True)
    facts = {"work": "code", "on": a.head, "problems": []}
    head_ref = ""
    try:
        pr = forge.get(f"/pulls/{forge.number}")
        head_ref = pr["head"]["ref"]
        branch = head_ref.split("/")[-1]
        facts.update(title=pr["title"], authors=[pr["user"]["login"], branch], attempts=1 + len(earlier_failures(gate, forge, a.url) - {a.head}))
        config["plan"] = config["plans"].get(branch, {})
    except Exception as e:
        facts["problems"].append(f"the pull request could not be read from the forge ({type(e).__name__})")
    tree, diff = git("rev-parse", "--verify", a.head + "^{tree}"), git("diff", "--no-ext-diff", "--no-renames", "--name-only", a.base, a.head, "--")
    facts["tested"] = tree.stdout.strip() if tree.returncode == 0 else None
    if diff.returncode == 0:
        facts["paths"] = diff.stdout.splitlines()
    # Merging a head that already holds the target branch lands exactly the head's content.
    holds = git("merge-base", "--is-ancestor", a.base, a.head).returncode
    facts["content"] = {0: facts["tested"], 1: f"a merge of {a.base[:12]} and {a.head[:12]}"}.get(holds)

    def job(kind):
        result, link = forge.jobs(a.head, "pull_request")[1].get(kind["job"], [UNKNOWN, ""])
        return result, {PASS: "", FAIL: f"CI job {kind['job']} failed"}.get(result, f"CI job {kind['job']} has not passed"), link

    readers = {"job": job, "main": lambda k: main_state(forge, a.base, a.head), "merge-guard": lambda k: merge_guard(a.guard, a.head),
               "assessment": lambda name, k, keep: assessment(gate, name, k, facts, a.repo, a.base, a.head, keep)}
    undo = undo_of(gate, a.repo, a.base, a.head)
    if undo:
        facts.update(work="undo", paths=[])
        failing = ", ".join(undo.get("failing") or ["its checks"])
        readers.update(restores=lambda k: (PASS, f"restores {undo['restores'][:12]}, the tree before {undo['link']}", undo["link"]),
                       broken=lambda k: (PASS, f"the target branch failed {failing} after {undo['link']}, and again on a re-run",
                                         undo.get("proof") or undo["link"]))
    if facts["tested"] and facts["content"] == facts["tested"]:
        collect(gate, config, facts, a.head, readers,
                {"GATE_REPO": a.repo, "GATE_BASE": a.base, "GATE_HEAD": a.head, "GATE_BRANCH": head_ref})
    for name, kind in config["kinds"].items():             # the person named this pull request at this head
        if a.person_said and kind.get("ask"):
            facts.setdefault("evidence", []).append({"kind": name, "result": PASS, "content": facts["content"], "producer": "person",
                                                     "by": "person", "proof": a.person_said})
    return finish(gate, config, facts, a.url)


def cmd_attempts(a):
    """After a failed check: the question for the person once the attempts are used up, else nothing."""
    gate = gate_for(a.url)
    if not gate:
        return 0
    config, forge = load(gate), Forge(a.url, a.login)
    n = len(earlier_failures(gate, forge, a.url))
    if n < config["rules"].get("max_attempts", 3):
        return 0
    facts = {"title": forge.get(f"/pulls/{forge.number}", "title")}
    path = gate / "questions" / (re.sub(r"\W+", "-", a.url)[-80:].strip("-") + ".md")
    path.parent.mkdir(exist_ok=True)
    path.write_text(question(config, facts, [{"evidence": "attempts", "detail": f"still failing after {n} attempts", "paths": []}], [], a.url))
    print(f"gate-question: {path}")
    return EXIT["ASK"]


def cmd_rebut(a):
    gate = project_gate(a.project)
    kind = load(gate)["kinds"].get(a.kind)
    if not kind or kind.get("producer") != "assessment":
        sys.exit(f"error: {a.kind} is not an assessment in {a.project}")
    if not re.fullmatch(r"[0-9a-f]{40}", a.head):
        sys.exit("error: --head must be a full commit id")
    append(gate / "results.jsonl", {"kind": a.kind, "on": a.head, "producer": "worker", "by": a.by, "rebuttal": a.words,
                                    "proof": a.by, "at": now()})
    print(f"rebutted: {a.kind} on {a.head[:12]}" + ("; the person is asked" if kind.get("ask") else "; it still goes back"))
    return 0


def cmd_spend(a):
    rows = [r for r in jsonl(project_gate(a.project) / "results.jsonl")
            if r.get("producer") == "assessment" and "cost_usd" in r and r.get("at", "") >= (a.since or "")]
    heads = {r["on"] for r in rows}
    total = sum(r["cost_usd"] for r in rows)
    print(f"spend: {total:.2f} USD on {len(rows)} assessments of {len(heads)} heads"
          + (f", {total / len(heads):.2f} USD a head" if heads else "") + (f" since {a.since}" if a.since else ""))
    return 0


def row_id(row):
    return hashlib.sha256(json.dumps(row, sort_keys=True, separators=(",", ":")).encode()).hexdigest()[:10]


def audit_results(gate):
    """Every audit result results.jsonl keeps, with its id and the gate's newest answer and link for that head"""
    last = {r.get("on"): r for r in jsonl(gate / "decisions.jsonl")}
    return [dict(r, id=row_id(r), gate=last.get(r["on"], {}).get("answer", ""), link=last.get(r["on"], {}).get("link", ""))
            for r in jsonl(gate / "results.jsonl") if r.get("mode") == AUDIT]


def differs(r):
    return r["gate"] == LAND and r.get("would") in (REWORK, ASK)


def audit_queue(gate):
    done = {r["id"] for r in jsonl(gate / "audit-reviews.jsonl")}
    return [r for r in audit_results(gate) if r["id"] not in done and (r.get("findings") or differs(r))]


def tally(gate):
    """{kind: counts} over every audit result and review the gate keeps"""
    out = {}
    blank = lambda: dict.fromkeys(("results", "with_findings", "differed", "reviewed", *VERDICTS), 0)
    for r in audit_results(gate):
        t = out.setdefault(r["kind"], blank())
        t["results"] += 1
        t["with_findings"] += bool(r.get("findings"))
        t["differed"] += differs(r)
    for v in jsonl(gate / "audit-reviews.jsonl"):
        t = out.setdefault(v["kind"], blank())
        t["reviewed"] += 1
        for verdict in v["verdicts"]:
            t[verdict] += 1
    return out


def tally_line(kind, t):
    return (f"tally: {kind}: {t['results']} results, {t['with_findings']} with findings, {t['differed']} would have answered "
            f"otherwise; {t['reviewed']} reviewed: {t['confirmed']} confirmed, {t['false-alarm']} false alarms, "
            f"{t['cant-tell']} can't tell")


def harvest(gate, config):
    """Read the finished assessments of audit kinds: a change that landed before its audit came
    back is never judged again, so the sweep is where that result is kept."""
    decisions = {r.get("on"): r for r in jsonl(gate / "decisions.jsonl")}
    for pending in sorted((gate / "assessments").glob("*.json")):
        head, _, name = pending.stem.partition("-")
        kind, last = config["kinds"].get(name), decisions.get(head)
        facts = dict((last or {}).get("facts") or {}, calibrated=calibrated(gate, config))
        if (not re.fullmatch(r"[0-9a-f]{40}", head) or not isinstance(kind, dict) or kind.get("source") != "assessment"
                or name not in (audited(facts, config) if last else [n for n in config["kinds"] if is_audit(n, config)])):
            continue
        try:
            job = json.loads(pending.read_text())
            row = {"kind": name, "on": head, "producer": "assessment", "by": "firstmate", "version": job.get("version")}
            if not row["version"]:
                import fm_gate_assess as fa
                row["version"] = fa.version(job["models"], kind.get("effort") or fa.EFFORT)
            read_batch(gate, pending, row, lambda r: stamp(r, name, facts, config))
        except Exception as e:                             # read again on the next sweep
            print(f"{gate.name}: {pending.name} could not be read ({type(e).__name__})", file=sys.stderr)


def cmd_audit_queue(a):
    gate = project_gate(a.project)
    items = audit_queue(gate)
    if a.json:
        for r in items:
            print(json.dumps(r, separators=(",", ":")))
        return 0
    print(f"audit-queue: {a.project}: {len(items)} to review")
    for r in items:
        print(f"{r['id']} {r['kind']} on {r['on'][:12]}: gate {r['gate'] or 'none'}, would have answered {r.get('would', WAIT)}, "
              f"{r.get('findings', 0)} findings, at {r.get('at', '')} {r['link']}".rstrip())
        print("\n".join(f"  finding: {f}" for f in findings(r)) or "  no finding")
    for kind, t in sorted(tally(gate).items()):
        print(tally_line(kind, t))
    return 0


def cmd_audit_reviewed(a):
    gate = project_gate(a.project)
    row = next((r for r in audit_results(gate) if r["id"] == a.id), None)
    if not row:
        sys.exit(f"error: {a.project} has no audit result {a.id}")
    if any(r["id"] == a.id for r in jsonl(gate / "audit-reviews.jsonl")):
        sys.exit(f"error: {a.id} is already reviewed")
    append(gate / "audit-reviews.jsonl", {"at": now(), "id": a.id, "kind": row["kind"], "on": row["on"], "review": a.review,
                                          "verdicts": a.verdict})
    t = tally(gate)
    (gate / "audit-tally.json").write_text(json.dumps({"at": now(), "kinds": t}, indent=1) + "\n")
    print(f"reviewed: {a.id} ({row['kind']} on {row['on'][:12]})")
    print(tally_line(row["kind"], t[row["kind"]]))
    return 0


def cmd_audit_sweep(a):
    after = float(os.environ.get("FM_GATE_AUDIT_AFTER_HOURS") or 4) * 3600
    over = int(os.environ.get("FM_GATE_AUDIT_OVER") or 5)
    when = lambda r: dt.datetime.fromisoformat(r["at"]).timestamp() if r.get("at") else 0
    for gate in sorted(CHARTERS.glob("*.gate")):
        if not (gate / "rules.toml").exists():
            continue
        project = gate.name[:-len(".gate")]
        try:
            harvest(gate, load(gate))
            items = audit_queue(gate)
        except Exception as e:
            print(f"{project}: the audit queue could not be read ({type(e).__name__}: {e})", file=sys.stderr)
            continue
        clock = dt.datetime.now(dt.timezone.utc).timestamp()
        if not items or (len(items) <= over and all(clock - when(r) < after for r in items)):
            continue
        record = STATE / "gate-audit" / f"{project}.json"
        said = json.loads(record.read_text()) if record.exists() else {"ids": [], "at": now()}
        ids = sorted(r["id"] for r in items)
        if set(ids) <= set(said["ids"]) and clock - dt.datetime.fromisoformat(said["at"]).timestamp() < 86400:
            continue
        record.parent.mkdir(parents=True, exist_ok=True)
        record.write_text(json.dumps({"ids": ids, "at": now()}) + "\n")
        oldest = min((r.get("at", "") for r in items), default="")
        print(f"{project}: {len(items)} audit results to review, the oldest from {oldest or 'an unknown time'}; "
              f"bin/fm-landing-gate.py audit-queue {project}")
    return 0


def sha_of(path):
    return hashlib.sha256(Path(path).read_bytes()).hexdigest()


def cmd_file(a):
    gate = project_gate(a.project)
    config, path = load(gate), Path(a.path).resolve()
    sha = sha_of(path)
    facts = {"work": a.work, "on": sha, "title": path.name, "content": sha, "tested": sha, "authors": [a.author], "paths": [str(path)]}
    collect(gate, config, facts, sha, {}, {"GATE_FILE": str(path)})
    return finish(gate, config, facts, str(path))


def cmd_record(a):
    gate = project_gate(a.project)
    config, kind = load(gate), None
    target = next((t for t in config["plans"].get(a.plan, {}).get("target", []) if t["name"] == a.kind), None)
    kind = {"producer": "measurement", "source": "recorded", "ask": {}} if target else config["kinds"].get(a.kind)
    if kind is None:
        sys.exit(f"error: {a.project} defines no evidence named {a.kind}")
    producer = a.producer or kind["producer"]
    if producer == "person" and "ask" not in kind:
        sys.exit(f"error: {a.kind} is not the person's to settle")
    if producer != "person" and (kind.get("source") != "recorded" or producer != kind["producer"]):
        sys.exit(f"error: {a.kind} is read by the gate, not recorded")
    if a.head and not re.fullmatch(r"[0-9a-f]{40}", a.head):
        sys.exit("error: --head must be a full commit id")
    row = {"kind": a.kind, "on": a.head or sha_of(a.file), "result": a.result, "producer": producer, "by": a.by, "proof": a.proof, "at": now()}
    if a.version:
        row["version"] = a.version
    if not target and producer != "person" and is_audit(a.kind, config):
        row = stamp(row, a.kind, {"calibrated": calibrated(gate, config)}, config)
    if target and producer != "person":
        if a.value is None:
            sys.exit("error: a target needs --value")
        earlier = [r for r in jsonl(gate / "results.jsonl") if r["kind"] == a.kind and r.get("plan") == a.plan and r.get("values")]
        last = earlier[-1] if earlier else {"values": [], "guards": {}}
        row.update(plan=a.plan, values=last["values"] + [a.value], guards=dict(last["guards"]))
        for g in a.guard_value:
            name, value = g.split("=", 1)
            row["guards"][name] = row["guards"].get(name, []) + [float(value)]
        if a.ceiling is not None:
            row["ceiling_low"] = a.ceiling
    append(gate / "results.jsonl", row)
    print(f"recorded: {a.kind} {a.result} on {row['on'][:12]}")
    return 0


def looser(old, new):
    """Why `new` is not purely stricter than `old`. Anything not recognised here counts as looser."""
    out = []
    o, n = old["rules"], new["rules"]
    for work, kinds in o.get("work", {}).items():
        gone = set(kinds) - set(n.get("work", {}).get(work, []))
        out += [f"{work} work no longer needs {', '.join(sorted(gone))}"] if gone else []
    for rule in o.get("when", []):
        if not any(set(rule["paths"]) <= set(r["paths"]) and set(r.get("except", [])) <= set(rule.get("except", []))
                   and set(rule["needs"]) <= set(r["needs"]) for r in n.get("when", [])):
            out.append(f"the evidence for {', '.join(rule['paths'][:2])} changes")
    if n.get("max_attempts", 3) > o.get("max_attempts", 3):
        out.append("more attempts before asking")
    if any(o.get(k) != n.get(k) for k in (set(o) | set(n)) - {"work", "when", "max_attempts"}):
        out.append("other settings change")
    out += moves(old, new)
    bare = lambda v: {x: y for x, y in v.items() if x != "mode"} if isinstance(v, dict) else v
    out += [f"the definition of {k} changes" for k, v in old["kinds"].items() if k not in new["kinds"] or bare(new["kinds"][k]) != bare(v)]
    out += [f"the plan {k} is new or removed" for k in set(old["plans"]) ^ set(new["plans"])]
    for k in set(old["plans"]) & set(new["plans"]):
        a, b = old["plans"][k], new["plans"][k]
        if set(a.get("evidence", [])) - set(b.get("evidence", [])):
            out.append(f"the plan {k} needs less evidence")
        targets = {t["name"]: t for t in b.get("target", [])}
        for t in a.get("target", []):
            u = targets.get(t["name"], {})
            up = -1 if t.get("better") == "lower" else 1
            same = {x: v for x, v in t.items() if x not in ("bar", "close", "max_attempts")} \
                == {x: v for x, v in u.items() if x not in ("bar", "close", "max_attempts")}
            if not (same and up * (u["bar"] - t["bar"]) >= 0 and u.get("close", 0) <= t.get("close", 0)
                    and u.get("max_attempts", 5) <= t.get("max_attempts", 5)):
                out.append(f"the target {t['name']} in {k} is relaxed or changes")
    if old.get("checks") != new.get("checks"):
        out.append("a check script changes")
    return out


def modes(config):
    """{kind: its mode}; a kind the deprecated [digest] table lists is audit"""
    digest = {k for kinds in config["rules"].get("digest", {}).values() for k in kinds}
    return {k: AUDIT if is_audit(k, config) or k in digest else ENFORCED for k in config["kinds"]}


def moves(old, new):
    """Each kind whose mode changes, said plainly"""
    a, b = modes(old), modes(new)
    return [f"{k} moves from {a[k]} to {b[k]}" for k in sorted(set(a) & set(b)) if a[k] != b[k]]


def as_collected(case, config):
    """The decision on a saved case, from only the evidence these rules would have asked for."""
    config = dict(config, plan=config["plans"].get(next(iter(case.get("authors", [])[1:]), None), {}))
    wanted = set(needed(case, config)) | {t["name"] for t in config["plan"].get("target", [])}
    ev = case.get("evidence", []) + case.get("reported", [])     # what was only reported counts once it is wanted
    return decide(dict(case, evidence=[e for e in ev if e["kind"] in wanted]), config)


def replay(old, new, cases, bad):
    """What a rule change does to the saved cases -> (summary, why it may not be adopted by itself)"""
    moved, good, unknown, caught, held, to_land = 0, 0, 0, [], [], []
    for c in cases:
        a, b = (as_collected(c, config) for config in (old, new))
        name = str(c.get("id", c.get("on")))
        good += a["answer"] == LAND and name not in bad
        if a["answer"] == b["answer"]:
            continue
        moved += 1
        if b["answer"] == LAND:
            to_land.append(name)
        elif a["answer"] == LAND and b.get("wait"):            # the check would have run; history cannot say
            unknown += 1
        elif name in bad and (a["answer"] == LAND or b["answer"] == REWORK):
            caught.append(name)
        elif a["answer"] == LAND:
            held.append(name)
    why = [f"{len(to_land)} past cases move to LAND"] if to_land else []
    if not why and not caught:
        why = ["it stops no landing known to be bad"]
    if not why and len(held) * 20 > good:
        why = [f"it holds up {len(held)} of {good} good landings"]
    return (f"{len(cases)} cases: {moved} answers change; to LAND {len(to_land)}; bad landings stopped {len(caught)}; "
            f"good landings held up {len(held)} of {good}; {unknown} more have no recorded result"), why


def cmd_adopt(a):
    gate, source = CHARTERS / f"{a.project}.gate", Path(a.candidate).resolve()
    if not re.fullmatch(r"[\w-]+", a.project):
        sys.exit("error: invalid project name")
    def whole(d):
        return dict(load(d), checks={p.name: p.read_bytes() for p in d.glob("checks/*") if p.is_file()})
    new, first = whole(source), not (gate / "rules.toml").exists()
    missing = {k for c in [*new["rules"].get("work", {}).values(), *(r["needs"] for r in new["rules"].get("when", [])),
                           *new["rules"].get("digest", {}).values(), *(p.get("evidence", []) for p in new["plans"].values())]
               for k in c} - set(new["kinds"])
    if missing:
        sys.exit(f"error: no definition file for {', '.join(sorted(missing))}")
    unknown = sorted(f"{k} ({v['mode']!r})" for k, v in new["kinds"].items() if v.get("mode", ENFORCED) not in MODES)
    if unknown:
        sys.exit(f"error: unknown mode for {', '.join(unknown)}: a kind's mode is enforced or audit")
    stray = sorted(f"{k} [{t}]" for k, v in new["kinds"].items() for t, w in v.items() if isinstance(w, dict) and "mode" in w)
    if stray:                                              # a mode under a table would be read as enforced
        sys.exit(f"error: mode is set inside a table for {', '.join(stray)}: put it above the first table")
    if new["rules"].get("digest"):
        print('note: [digest] is the old spelling of audit mode: list the kind where it is needed and give its definition mode = "audit"')
    if first:
        why, summary = ["this is a new gate"], ""
    else:
        old = whole(gate)
        bad = json.loads((gate / "known-bad.json").read_text()) if (gate / "known-bad.json").exists() else {}
        cases = json.loads((gate / "cases.json").read_text()) if (gate / "cases.json").exists() else []
        cases += [r["facts"] for r in jsonl(gate / "decisions.jsonl") if r["answer"] == LAND]
        why = looser(old, new) if adopted(gate, old) else ["the rules in force were never adopted"]
        for line in moves(old, new):
            print(line)
        summary, held = replay(old, new, cases, bad)
        why += held
    if summary:
        print(summary)
    if why and not a.words:
        print("PERSON: " + "; ".join(why))
        return EXIT["ASK"]
    gate.mkdir(parents=True, exist_ok=True)
    if source != gate:
        for part in ("evidence", "plans", "checks"):
            if (gate / part).is_dir():
                shutil.rmtree(gate / part)
            if (source / part).is_dir():
                shutil.copytree(source / part, gate / part)
        shutil.copy2(source / "rules.toml", gate / "rules.toml")
        for saved in ("cases.json", "known-bad.json"):         # the saved cases only ever start here
            if (source / saved).exists() and not (gate / saved).exists():
                shutil.copy2(source / saved, gate / saved)
        for run in source.glob("calibration/*.json"):          # so does a kind's calibration
            if not (gate / "calibration" / run.name).exists():
                (gate / "calibration").mkdir(exist_ok=True)
                shutil.copy2(run, gate / "calibration" / run.name)
    row = {"at": now(), "digest": load(gate)["digest"], "why": why, "words": a.words or "", "replay": summary}
    append(gate / "adoptions.jsonl", row)
    (gate / "adopted.json").write_text(json.dumps(row, indent=1) + "\n")
    print("ADOPTED" + (" on the person's word" if why else ""))
    return 0


def main():
    if len(sys.argv) < 2 or sys.argv[1] in ("-h", "--help"):
        print(__doc__)
        return 0 if len(sys.argv) > 1 else 2
    p = argparse.ArgumentParser(add_help=False)
    sub = p.add_subparsers(dest="cmd", required=True)
    c = sub.add_parser("pr")
    c.add_argument("url")
    for o in ("--login", "--head", "--base", "--repo"):
        c.add_argument(o, required=True)
    c.add_argument("--guard")
    c.add_argument("--person-said")
    c = sub.add_parser("attempts")
    c.add_argument("url")
    c.add_argument("--login", required=True)
    c = sub.add_parser("file")
    for o in ("project", "work", "path"):
        c.add_argument(o)
    c.add_argument("--author", required=True)
    c = sub.add_parser("record")
    c.add_argument("project")
    c.add_argument("kind")
    on = c.add_mutually_exclusive_group(required=True)
    on.add_argument("--head")
    on.add_argument("--file")
    c.add_argument("--result", choices=(PASS, FAIL), required=True)
    for o in ("--by", "--proof"):
        c.add_argument(o, required=True)
    c.add_argument("--producer", choices=("person",))
    c.add_argument("--version")
    c.add_argument("--plan")
    c.add_argument("--value", type=float)
    c.add_argument("--guard-value", action="append", default=[])
    c.add_argument("--ceiling", type=float)
    c = sub.add_parser("adopt")
    c.add_argument("project")
    c.add_argument("candidate")
    c.add_argument("--words")
    c = sub.add_parser("undo")
    c.add_argument("url")
    for o in ("--head", "--base", "--repo"):
        c.add_argument(o, required=True)
    c = sub.add_parser("resume")
    c.add_argument("project")
    c.add_argument("--words", required=True)
    c = sub.add_parser("rebut")
    c.add_argument("project")
    c.add_argument("kind")
    for o in ("--head", "--by", "--words"):
        c.add_argument(o, required=True)
    c = sub.add_parser("spend")
    c.add_argument("project")
    c.add_argument("--since")
    c = sub.add_parser("audit-queue")
    c.add_argument("project")
    c.add_argument("--json", action="store_true")
    c = sub.add_parser("audit-reviewed")
    c.add_argument("project")
    c.add_argument("id")
    c.add_argument("--review", required=True)
    c.add_argument("--verdict", action="append", choices=VERDICTS, required=True)
    sub.add_parser("audit-sweep")
    sub.add_parser("selftest")
    a = p.parse_args()
    if a.cmd == "selftest":
        selftest()
        return 0
    return {"pr": cmd_pr, "attempts": cmd_attempts, "file": cmd_file, "record": cmd_record, "adopt": cmd_adopt,
            "undo": cmd_undo, "resume": cmd_resume, "rebut": cmd_rebut, "spend": cmd_spend, "audit-queue": cmd_audit_queue,
            "audit-reviewed": cmd_audit_reviewed, "audit-sweep": cmd_audit_sweep}[a.cmd](a)


if __name__ == "__main__":
    sys.exit(main())
