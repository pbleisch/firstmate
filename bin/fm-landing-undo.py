#!/usr/bin/env python3
"""Undo a landing that broke the target branch: re-run its failed checks once, then put back the tree from before it.

    fm-landing-undo.py sweep

bin/fm-watch.sh runs "sweep" in every check sweep while a landing gate exists, and turns
what it prints into one "check: landing-undo" notification. It acts only for a gate whose
rules name undo work ([work] undo = [...] in rules.toml, adopted like any rule), and only
in one narrow case; anything else is reported once as not undone and left to the person:

  1. The newest pull request the gate answered LAND for has merged, the target branch's head
     is still its merge commit L, and L's second parent is exactly the head the gate passed.
  2. A check on L failed that passed on L's first parent P, the target branch just before.
     A check that was already failing on P is not this landing's doing.
  3. The failed jobs are re-run once (Forgejo's rerun-failed-jobs). Passing on the re-run
     keeps the landing, with one line saying so.
  4. Failing again, the landing is recorded broken, with the failing job names and any
     "--- FAIL: <test>" lines from their logs, and the undo is made in a private clone with
     git revert of L. Its tree must be exactly P's tree, or nothing is pushed. It is pushed
     as branch fm-undo/<number>, opened as a pull request, and merged through
     bin/fm-pr-merge.sh --landing-undo, where every merge check still applies and
     bin/fm-landing-gate.py's undo check is the one exception to the stale-tree guard.
  5. Merged, it prints the line for the digest,
        undid <landed pr>: the target branch failed <names> after it landed; restored <tree> by <undo pr>
     and the line that sends the change back to the task that made it,
        back: <landed pr> branch <branch> failing: <names>
     and adds a REWORK row for that pull request to the gate's decisions.jsonl.
  6. Two undos in a row, with no landing kept and no "resume" between them, write the gate's
     paused.json and the five-line question, and print
        paused: <project> ... gate-question: <file>
     While paused, the gate answers ASK and this sweep does nothing for that project;
     bin/fm-landing-gate.py resume clears it on the person's words.

A landing outside that case prints, once,
        the target branch of <project> is red after <landed pr> landed; not undone: <why>
and a re-run that passes prints that the landing was kept. Waiting (checks still running, a re-run not finished, the undo's own checks pending) prints
nothing. The push uses the project clone's origin (projects/<project>) when there is one,
else the gate's repository over https; the pull request and merge use the tea login for
that host.

Rows this writes to the gate's landings.jsonl, one JSON object each, keyed by landing:
    state rerun       runs = {run id: [attempt, finished]} as they were when re-run
    state kept        the checks passed, at first or on the re-run
    state broken      failing, restores (P's tree), link, branch, proof
    state undo-open   undo (its pull request), record
    state undone      undo, failing
    state not-undone  why: outside the narrow case above
    state superseded  something else landed first, so this landing is no longer the head
    state resumed     the person's words (bin/fm-landing-gate.py resume)
Records under state/landing-undo/: <project>/ the private clone, and per undo the
<record-id>.meta (kind=landing-undo, reported_pr=, landing=, landed_pr=, restores=,
worktree=, branch=) that bin/fm-pr-merge.sh --landing-undo reads, with the binding,
guard and authority records it and bin/fm-pr-check.sh write beside it.
"""
import importlib.util
import json
import os
import re
import subprocess
import sys
from pathlib import Path

BIN = Path(__file__).resolve().parent
spec = importlib.util.spec_from_file_location("fm_landing_gate", BIN / "fm-landing-gate.py")
gate_lib = importlib.util.module_from_spec(spec)
sys.dont_write_bytecode = True
spec.loader.exec_module(gate_lib)
PASS, FAIL = gate_lib.PASS, gate_lib.FAIL
jsonl, append, now = gate_lib.jsonl, gate_lib.append, gate_lib.now

HOME = gate_lib.HOME
STATE = Path(os.environ.get("FM_STATE_OVERRIDE") or HOME / "state")
RECORDS = STATE / "landing-undo"
SETTLED = ("kept", "undone", "not-undone", "superseded")


def run(*argv, cwd=None):
    return subprocess.run(list(argv), capture_output=True, text=True, cwd=cwd, timeout=120)


def forge_login(host):
    r = run("tea", "login", "list", "--output", "json")
    names = [x.get("name") for x in json.loads(r.stdout or "[]")
             if re.sub(r"^[a-z][a-z0-9+.-]*://|[/?#].*$|^.*@|:\d+$", "", x.get("url", ""), flags=re.I) == host]
    return names[0] if len(names) == 1 else None


class Forge(gate_lib.Forge):
    def send(self, method, endpoint, **fields):
        argv = ["tea", "api", "--login", self.login, "--repo", self.path, "-X", method, "/repos/{owner}/{repo}" + endpoint]
        for k, v in fields.items():
            argv += ["-f", f"{k}={v}"]
        r = run(*argv)
        return json.loads(r.stdout) if r.stdout.strip() else {}

    def failing(self, runs):
        """The failed jobs of these runs, each with the failed tests its log names."""
        names = []
        for run_ in runs:
            for job in self.get(f"/actions/runs/{run_['id']}/jobs", "jobs"):
                if job.get("conclusion") != "failure":
                    continue
                log = run("tea", "api", "--login", self.login, "--repo", self.path,
                          f"/repos/{{owner}}/{{repo}}/actions/jobs/{job['id']}/logs").stdout
                tests = sorted(set(re.findall(r"--- FAIL: (\S+)", log)))[:8]
                names.append(job["name"] + (f" ({', '.join(tests)})" if tests else ""))
        return sorted(names)


def stamp(run_):
    """What a re-run changes on a run: its attempt, and when it finished."""
    return [run_.get("run_attempt"), run_.get("completed_at") or run_.get("updated_at")]


class Landing:
    def __init__(self, gate, row, pr, forge):
        self.gate, self.row, self.pr, self.forge = gate, row, pr, forge
        self.project = gate.name[:-len(".gate")]
        self.link, self.sha, self.base = row["link"], pr["merge_commit_sha"], pr["base"]["ref"]
        self.rows = [r for r in jsonl(gate / "landings.jsonl") if r.get("landing") == self.sha]

    def record(self, state, **more):
        row = dict(landing=self.sha, link=self.link, state=state, at=now(), **more)
        append(self.gate / "landings.jsonl", row)
        self.rows.append(row)
        return row

    def last(self, state):
        return next((r for r in reversed(self.rows) if r["state"] == state), None)

    def not_undone(self, why):
        self.record("not-undone", why=why)
        return [f"the target branch of {self.project} is red after {self.link} landed; not undone: {why}"]


def newest_landing(gate, forge):
    """The newest pull request the gate let land and that merged, with its forge record, or None when settled."""
    done = {r["link"] for r in jsonl(gate / "landings.jsonl") if r.get("state") in SETTLED}
    seen = set()
    for row in reversed([r for r in jsonl(gate / "decisions.jsonl") if r.get("answer") == "LAND"][-20:]):
        if row["link"] in seen:
            continue
        seen.add(row["link"])
        if row["link"] in done:
            return None
        m = re.fullmatch(r"https://[^/]+/[^/]+/[^/]+/pulls/(\d+)", row["link"])
        if not m or not row["link"].startswith(forge_root(gate)):
            continue
        pr = forge.get(f"/pulls/{m[1]}")
        if pr.get("merged") and pr.get("merge_commit_sha"):
            return row, pr
    return None


def forge_root(gate):
    return gate_lib.load(gate)["rules"].get("repository", "").rstrip("/") + "/pulls/"


def make_undo(land, broken):
    """Push the revert of the landing and open its pull request -> (url, record id) or a reason it was not."""
    git = lambda *c: run("git", "-C", str(clone), "-c", "core.quotePath=false", *c)
    number = land.link.rsplit("/", 1)[1]
    clone, branch, rid = RECORDS / land.project, f"fm-undo/{number}", f"undo-{land.project}-{number}"
    project = HOME / "projects" / land.project
    remote = run("git", "-C", str(project), "remote", "get-url", "origin").stdout.strip() if project.is_dir() else ""
    remote = remote or forge_root(land.gate)[:-len("/pulls/")] + ".git"
    RECORDS.mkdir(parents=True, exist_ok=True)
    if not (clone / ".git").is_dir():
        run("git", "init", "-q", str(clone))
        git("remote", "add", "origin", remote)
    if git("fetch", "-q", "origin", f"+refs/heads/{land.base}:refs/remotes/origin/{land.base}").returncode != 0:
        return None, f"could not fetch {land.base} from {remote}"
    if git("rev-parse", f"refs/remotes/origin/{land.base}").stdout.strip() != land.sha:
        return None, f"{land.base} moved past the landing"
    if git("ls-remote", "--exit-code", "origin", f"refs/heads/{branch}").returncode == 0:
        git("fetch", "-q", "origin", f"+refs/heads/{branch}:refs/remotes/origin/{branch}")
        head = git("rev-parse", f"refs/remotes/origin/{branch}").stdout.strip()
    else:
        git("checkout", "-q", "--detach", land.sha)
        parents = len(git("rev-list", "--parents", "-n1", land.sha).stdout.split()) - 1
        if git("revert", "--no-edit", *(["-m", "1"] if parents == 2 else []), land.sha).returncode != 0:
            git("revert", "--abort")
            return None, "git revert of the landing did not apply"
        head = git("rev-parse", "HEAD").stdout.strip()
    tree, parent = git("rev-parse", head + "^{tree}").stdout.strip(), git("rev-parse", head + "^1").stdout.strip()
    if tree != broken["restores"] or parent != land.sha:
        return None, f"the undo would hold tree {tree[:12]}, not {broken['restores'][:12]} from before the landing"
    if git("push", "-q", "origin", f"{head}:refs/heads/{branch}").returncode != 0:
        return None, f"could not push {branch}"
    names = ", ".join(broken["failing"])
    pr = next((p for p in land.forge.get("/pulls?state=open&limit=50")
               if p["head"]["ref"] == branch and p["base"]["ref"] == land.base), None) or land.forge.send("POST", "/pulls", title=f"Undo {land.pr['title']}", head=branch, base=land.base,
                         body=f"{land.base} failed {names} after {land.link} landed, and again on a re-run.\n"
                              f"This restores exactly the tree {land.base} held before it ({tree}).")
    if not pr.get("html_url"):
        return None, f"the forge did not open the undo pull request ({pr.get('message', 'no answer')})"
    meta = RECORDS / f"{rid}.meta"
    meta.write_text("".join(f"{k}={v}\n" for k, v in (
        ("kind", "landing-undo"), ("reported_pr", pr["html_url"]), ("landing", land.sha), ("landed_pr", land.link),
        ("restores", tree), ("worktree", clone), ("branch", branch))))
    meta.chmod(0o600)
    env = dict(os.environ, FM_HOME=str(HOME), FM_STATE_OVERRIDE=str(RECORDS), FM_PR_CHECK_MERGE="1")
    if subprocess.run([str(BIN / "fm-pr-check.sh"), rid, pr["html_url"]], capture_output=True, env=env).returncode != 0:
        return None, f"could not record the binding for {pr['html_url']}"
    return (pr["html_url"], rid), None


def merge_undo(land, opened, broken):
    url, rid = opened["undo"], opened["record"]
    env = dict(os.environ, FM_HOME=str(HOME), FM_STATE_OVERRIDE=str(STATE))
    merged = land.forge.get(f"/pulls/{url.rsplit('/', 1)[1]}").get("merged")
    r = merged or subprocess.run([str(BIN / "fm-pr-merge.sh"), rid, url, "--landing-undo"], capture_output=True, text=True, env=env)
    if not merged and r.returncode != 0:
        out = r.stdout + r.stderr
        refusals = [l for l in out.splitlines() if l.startswith("  - ")]
        if refusals and all(re.search(r'combined commit status is "(pending|none)"', l) for l in refusals):
            return []
        said = RECORDS / f"{rid}.said"
        why = "; ".join(l.strip() for l in out.splitlines() if l.startswith(("error:", "  - ", "gate-why:")))[:400]
        if said.exists() and said.read_text() == why:
            return []
        said.write_text(why)
        return [f"the undo {url} of {land.link} could not merge: {why}"]
    names = ", ".join(broken["failing"])
    land.record("undone", undo=url, failing=broken["failing"])
    append(land.gate / "decisions.jsonl", {
        "link": land.link, "on": land.row["on"], "answer": "REWORK", "rules": land.row.get("rules"), "at": now(),
        "why": [{"evidence": "main-green", "state": FAIL, "paths": [],
                 "detail": f"the target branch failed {names} after it landed; undone by {url}"}]})
    out = [f"undid {land.link}: the target branch failed {names} after it landed; restored {broken['restores'][:12]} by {url}",
           f"back: {land.link} branch {land.pr['head']['ref']} failing: {names}"]
    rows, outcomes = jsonl(land.gate / "landings.jsonl"), []
    undos = {r.get("undo") for r in rows if r["state"] == "undo-open"}
    for r in rows:
        if r["state"] == "resumed":
            outcomes = []
        elif r["state"] in ("kept", "undone") and r["link"] not in undos:     # an undo's own landing is no new landing
            outcomes.append(r)
    if len(outcomes) >= 2 and all(r["state"] == "undone" for r in outcomes[-2:]):
        path = gate_lib.pause(land.gate, outcomes[-2:])
        out.append(f"paused: {land.project} lands nothing until the person answers; two landings in a row were undone; "
                   f"gate-question: {path}")
    return out


def sweep_gate(gate):
    config = gate_lib.load(gate)
    if "undo" not in config["rules"].get("work", {}) or gate_lib.paused(gate):
        return []
    root = forge_root(gate)
    m = re.fullmatch(r"https://([^/]+)/([^/]+/[^/]+)/pulls/", root)
    login = m and forge_login(m[1])
    if not login:
        return [f"the landing undo for {gate.name[:-5]} cannot reach its forge: no single tea login for {root}"]
    forge = Forge(f"{root}0", login)
    found = newest_landing(gate, forge)
    if not found:
        return []
    land = Landing(gate, *found, forge)
    opened = land.last("undo-open")
    broken = land.last("broken")
    if opened:
        return merge_undo(land, opened, broken)
    if forge.get(f"/branches/{land.base}")["commit"]["id"] != land.sha:
        land.record("superseded")
        return []
    if broken:
        return undo(land, broken)
    runs, jobs = forge.jobs(land.sha, "push")
    bad = sorted(n for n, (result, _) in jobs.items() if result != PASS)
    if not runs or any(r["status"] != "completed" for r in runs):
        return []
    rerun = land.last("rerun")
    if rerun and any(stamp(r) == rerun["runs"].get(str(r["id"])) for r in runs):
        return []
    if not bad:
        land.record("kept")
        return [f"{land.link} failed on the target branch, then passed on one re-run; kept"] if rerun else []
    commit = forge.get(f"/git/commits/{land.sha}")
    parents = [p["sha"] for p in commit.get("parents", [])]
    if len(parents) != 2 or parents[1] != land.row["on"]:
        return land.not_undone("the landing is not a merge of exactly the head the gate passed")
    before = forge.jobs(parents[0], "push")[1]
    if any(before.get(n, [None])[0] != PASS for n in bad):
        return land.not_undone(f"{', '.join(bad)} did not pass on the target branch just before it either")
    if not rerun:
        attempts = {}
        for r in runs:
            if r.get("conclusion") == "failure":
                answer = forge.send("POST", f"/actions/runs/{r['id']}/rerun-failed-jobs")
                if "message" in answer and "id" not in answer:
                    return land.not_undone(f"the failed checks could not be re-run ({answer['message'][:200]})")
                attempts[str(r["id"])] = stamp(r)
        land.record("rerun", runs=attempts)
        return []
    restores = forge.get(f"/git/commits/{parents[0]}")["commit"]["tree"]["sha"]
    return undo(land, land.record("broken", failing=forge.failing(runs) or bad, restores=restores, branch=land.pr["head"]["ref"],
                                  proof=runs[-1].get("html_url", "")))


def undo(land, broken):
    """Make the undo of a landing recorded broken, then try to merge it. A cut run resumes here."""
    made, why = make_undo(land, broken)
    if not made:
        return land.not_undone(why)
    return merge_undo(land, land.record("undo-open", undo=made[0], record=made[1]), broken)


def main():
    if len(sys.argv) != 2 or sys.argv[1] != "sweep":
        print(__doc__)
        return 0 if sys.argv[1:] in (["-h"], ["--help"]) else 2
    out = []
    for gate in sorted(gate_lib.CHARTERS.glob("*.gate")):
        trouble = RECORDS / f"{gate.name[:-5]}.trouble"
        try:
            out += sweep_gate(gate)
            trouble.unlink(missing_ok=True)
        except Exception as e:                      # one gate's trouble never stops another's sweep, and is said once
            line = f"the landing undo for {gate.name[:-5]} could not run: {type(e).__name__}: {str(e)[:200]}"
            if not trouble.exists() or trouble.read_text() != line:
                RECORDS.mkdir(parents=True, exist_ok=True)
                trouble.write_text(line)
                out.append(line)
    for line in out:
        print(line)
    return 0


if __name__ == "__main__":
    sys.exit(main())
