#!/usr/bin/env python3
"""The landing gate's decision: facts and rules in, LAND, REWORK or ASK out.

    fm_gate_decide.py selftest        check the properties below on random facts

This file is the decision and nothing else. It reads no network, runs no model,
starts no process and writes nothing. bin/fm-landing-gate.py collects the facts,
and its header owns the rules, evidence and plan files.

Evidence is the one concept. One piece of evidence is
    {kind, result: pass|fail|unknown, content, producer, by, detail, proof}
and it counts only for the exact content it names. What a change needs is the
union of the standard set for its kind of work, the sets its changed paths
trigger, and what its approved plan lists. Each needed kind is then judged:

    pass      a passing result, from the producer its definition names, that
              somebody other than the author made, with a pointer to proof
    fail      any failing result on this content, whoever reported it
    ask       only the person can settle it: the kind's producer is the person,
              or it failed and its definition carries an [ask] question; an
              assessment's failure only once the worker has rebutted it here
    unknown   anything else: no result, no definition, an unreadable one

LAND needs every one of them to pass. A fail is REWORK. An unknown is REWORK with
wait=true, meaning the evidence has to be produced, not the change fixed.

Each kind has a mode. Enforced (the default) is all of the above. An audit kind
(mode = "audit" in its definition, or listed in the deprecated [digest] table for
the kind of work) is collected wherever it would be needed but never needed: its
results, a failure included, never reach the answer. decide() judges it on its own
as if it were enforced and returns that as "audit": what it would have answered.

Properties (selftest):
  1. Missing, unreadable, stale or self-made evidence never gives LAND.
  2. Adding an assessment's result never turns REWORK or ASK into LAND, and a
     required assessment that never ran, or was never calibrated, blocks. Its
     failure is REWORK; a rebuttal makes it a question, never a pass.
  3. The person's answer settles questions only. It never sets aside a failure.
  4. An undo needs both the exact earlier content and a recorded failure.
  5. An audit kind never changes the answer, whatever its result; it reports
     what it would have answered.
"""
import fnmatch
import random
import sys

LAND, REWORK, ASK, WAIT = "LAND", "REWORK", "ASK", "WAIT"
PASS, FAIL, ASKS, UNKNOWN = "pass", "fail", "ask", "unknown"
ENFORCED, AUDIT = "enforced", "audit"
MODES = (ENFORCED, AUDIT)


def hits(patterns, paths):
    return [p for p in paths if any(fnmatch.fnmatchcase(p, g) for g in patterns)]


def is_audit(name, config):
    """A kind whose definition says mode = "audit". Any other value is enforced, the stricter reading."""
    kind = config["kinds"].get(name)
    return isinstance(kind, dict) and kind.get("mode") == AUDIT


def needed(facts, config):
    """{kind: the changed paths that call for it} - the enforced kinds of wanted()"""
    return {k: v for k, v in wanted(facts, config).items() if not is_audit(k, config)}


def audited(facts, config):
    """{kind: the changed paths that call for it} - the audit kinds of wanted(), and the
    [digest] kinds of this kind of work that are not needed"""
    want = wanted(facts, config)
    out = {k: v for k, v in want.items() if is_audit(k, config)}
    for k in config["rules"].get("digest", {}).get(facts.get("work"), []):
        if k not in want or k in out:
            out.setdefault(k, [])
    return out


def alone(name, facts, config):
    """What one kind would have answered on its own, judged as if it were enforced"""
    kinds = dict(config["kinds"])
    if isinstance(kinds.get(name), dict):
        kinds[name] = dict(kinds[name], mode=ENFORCED)
    state, detail = judge(name, facts, dict(config, kinds=kinds))
    return {PASS: LAND, FAIL: REWORK, ASKS: ASK}.get(state, WAIT), detail


def wanted(facts, config):
    """{kind: the changed paths that call for it} - the standard, triggered and planned sets"""
    rules, paths = config["rules"], facts.get("paths") or []
    need = {k: [] for k in rules.get("work", {}).get(facts.get("work"), [])}
    for rule in rules.get("when", []):
        touched = [p for p in hits(rule["paths"], paths) if not hits(rule.get("except", []), [p])]
        if touched:
            for kind in rule["needs"]:
                need[kind] = sorted(set(need.get(kind, []) + touched))
    for kind in config.get("plan", {}).get("evidence", []):
        need.setdefault(kind, [])
    return need


def on_content(name, facts):
    return [e for e in facts.get("evidence") or [] if e.get("kind") == name
            and facts.get("content") and e.get("content") == facts["content"]]


def others_made(e, facts):
    return bool(e.get("by")) and e["by"] not in facts["authors"] and bool(e.get("proof"))


def judge(name, facts, config):
    """One kind of evidence on this content -> (state, detail)"""
    kind, got = config["kinds"].get(name), on_content(name, facts)
    failed = [e for e in got if e.get("result") == FAIL]
    if not isinstance(kind, dict):
        return (FAIL, failed[0].get("detail", "failed")) if failed else (UNKNOWN, "no definition file for this kind")
    askable = isinstance(kind.get("ask"), dict)
    rebuttal = next((e["rebuttal"] for e in got if e.get("rebuttal")), "")
    if askable and kind.get("producer") == "assessment":   # its block goes to the person only when disputed
        askable = bool(rebuttal)
    if askable:
        answers = [e for e in got if e.get("producer") == "person" and others_made(e, facts)]
        if any(e.get("result") == FAIL for e in answers):
            return FAIL, "the person said no"
        # A yes settles a question that was asked; it never stands in for a check that has not run.
        if any(e.get("result") == PASS for e in answers) and (failed or kind.get("producer") == "person"):
            return PASS, "answered by the person"
    if failed:
        detail = failed[0].get("detail") or "failed"
        return (ASKS, detail + (f"; the worker's rebuttal: {rebuttal}" if rebuttal else "")) if askable else (FAIL, detail)
    for e in got:
        if e.get("result") == PASS and e.get("producer") == kind.get("producer") and others_made(e, facts):
            if kind["producer"] == "assessment" and e.get("version") not in facts.get("calibrated", {}).get(name, []):
                return UNKNOWN, "no calibration run is recorded for this version of the assessment"
            return PASS, e.get("detail", "")
    if kind.get("producer") == "person" and askable:
        return ASKS, ""
    return UNKNOWN, next((e["detail"] for e in got if e.get("detail")), "no result on this content")


def judge_target(t, m):
    """One measured target against its attempts so far. m: {values, guards, ceiling_low}"""
    vals = [v for v in m.get("values", []) if isinstance(v, (int, float))]
    if not vals:
        return UNKNOWN, "no measurement on this content"
    up = -1 if t.get("better") == "lower" else 1
    need = t["bar"] - up * t.get("close", 0)           # the bar less the allowed closeness
    now = vals[-1]
    for g in t.get("guards", []):                       # must not get worse than where it started
        gv = [v for v in m.get("guards", {}).get(g["measure"], []) if isinstance(v, (int, float))]
        if not gv:
            return UNKNOWN, f"guard {g['measure']} not measured"
        gup = -1 if g.get("better") == "lower" else 1
        if gup * (gv[-1] - gv[0]) < -g.get("slack", 0):
            return FAIL, f"guard {g['measure']} got worse: {gv[0]} -> {gv[-1]}"
    if up * (now - need) >= 0:
        return PASS, f"{now} against {t['bar']}"
    where = f"{now} against {t['bar']} after {len(vals)} attempts"
    ceiling = m.get("ceiling_low")                      # the best any solution is sure to reach
    if ceiling is not None and up * (ceiling - need) < 0:
        return ASKS, f"{where}; the bar may be out of reach, the best possible is only sure of {ceiling}"
    if len(vals) >= t.get("max_attempts", 5):
        return ASKS, f"{where}; the attempt limit is used up"
    p = t.get("patience", 2)
    if len(vals) > p:
        gain = max(up * v for v in vals[-p:]) - max(up * v for v in vals[:-p])
        if gain < t.get("min_gain", 0):
            return ASKS, f"{where}; the last {p} attempts gained {gain:.1f}"
    return FAIL, "keep driving: " + where


def target_state(t, facts):
    got = [e for e in on_content(t["name"], facts) if e.get("by")]
    answer = next((e for e in got if e.get("producer") == "person"), None)
    measured = next((e for e in got if e.get("producer") != "person" and others_made(e, facts)), {})
    state, detail = judge_target(t, measured)
    if state == ASKS and answer:
        return (PASS, "accepted by the person") if answer.get("result") == PASS else (FAIL, "the person said no")
    return state, detail


def decide(facts, config):
    """-> {answer, wait, why: [{evidence, state, detail, paths}], passed, ask_now,
           audit: [{evidence, would, detail, paths}]}"""
    why, passed = [], []

    def note(name, state, detail, paths=()):
        if state == PASS:
            passed.append({"evidence": name, "detail": detail})
        else:
            why.append({"evidence": name, "state": state, "detail": detail, "paths": list(paths)})

    facts = dict(facts)
    audit = []
    if isinstance(facts.get("evidence"), list):         # an audit kind's results never reach the answer
        kinds = audited(facts, config)
        seen = facts["evidence"] + [e for e in facts.get("reported") or [] if isinstance(e, dict)]
        for name in sorted(kinds):
            would, detail = alone(name, dict(facts, evidence=[e for e in seen if e.get("kind") == name],
                                             authors=facts.get("authors") or []), config)
            audit.append({"evidence": name, "would": would, "detail": detail, "paths": kinds[name]})
        facts["evidence"] = [e for e in facts["evidence"] if e.get("kind") not in kinds]
    if not isinstance(facts.get("authors"), list) or not facts["authors"]:
        note("facts", UNKNOWN, "who made this change could not be read")
        facts["authors"] = []
    for key, what in (("paths", "the changed paths"), ("evidence", "the collected evidence")):
        if not isinstance(facts.get(key), list):
            note("facts", UNKNOWN, what + " could not be read")
    for problem in facts.get("problems", []):
        note("facts", UNKNOWN, problem)

    # The content that was tested must be the content that lands.
    if not facts.get("content"):
        note("content", UNKNOWN, "what would land could not be read")
    elif facts.get("tested") != facts["content"]:
        return {"answer": REWORK, "wait": False, "passed": [], "audit": audit, "why": [{"evidence": "content", "state": "behind",
                "paths": [], "detail": "the tested content is not what would land: merge the target branch in and test again"}]}

    need = needed(facts, config)
    if not config["rules"].get("work", {}).get(facts.get("work")):
        note("rules", UNKNOWN, f"the rules name no evidence for {facts.get('work')!r} work")
    for e in facts.get("evidence") or []:               # a failure counts even when nobody asked for it
        if e.get("result") == FAIL and e.get("kind") not in need and e in on_content(e.get("kind"), facts):
            need[e["kind"]] = []
    targets = config.get("plan", {}).get("target", [])
    for name in sorted(set(need) - {t["name"] for t in targets}):
        note(name, *judge(name, facts, config), need[name])
    for t in targets:
        note(t["name"], *target_state(t, facts))

    fails = [w for w in why if w["state"] == FAIL]
    asks = [w for w in why if w["state"] == ASKS]
    if fails and facts.get("attempts", 0) >= config["rules"].get("max_attempts", 3):
        asks = [{"evidence": "attempts", "state": ASKS, "paths": [],
                 "detail": f"still failing after {facts['attempts']} attempts: {fails[0]['evidence']}"}]
        return {"answer": ASK, "wait": False, "why": asks + fails, "passed": passed, "audit": audit}
    if len(why) > len(asks):
        stalled = {t["name"] for t in targets}           # asked about now; the rest of the work goes on
        return {"answer": REWORK, "wait": not fails, "why": why, "passed": passed, "audit": audit,
                "ask_now": [w for w in asks if w["evidence"] in stalled]}
    if asks:
        return {"answer": ASK, "wait": False, "why": asks, "passed": passed, "audit": audit}
    return {"answer": LAND, "wait": False, "why": [], "passed": passed, "audit": audit}


def selftest():
    ask = {"question": "ok?"}
    kinds = {"build": {"producer": "ci"}, "perf": {"producer": "measurement"}, "access": {"producer": "person", "ask": ask},
             "schema": {"producer": "firstmate", "ask": ask}, "security": {"producer": "assessment"},
             "restores": {"producer": "firstmate"}, "broken": {"producer": "firstmate"}}
    rules = {"work": {"code": ["build"], "undo": ["restores", "broken"]}, "max_attempts": 3,
             "when": [{"paths": ["hot/*"], "needs": ["perf"]}, {"paths": ["auth/*"], "needs": ["access"]},
                      {"paths": ["db/*"], "needs": ["schema"]}]}
    config = {"rules": rules, "kinds": kinds}
    r = random.Random(1)

    def record(kind, result, **more):
        return dict({"kind": kind, "result": result, "content": "t", "producer": kinds.get(kind, {}).get("producer"),
                     "by": "someone", "proof": "link"}, **more)

    def answer(facts, c=config):
        return decide(facts, c)["answer"]

    count = {LAND: 0, REWORK: 0, ASK: 0}
    for _ in range(20000):
        f = {"work": "code", "content": "t", "tested": r.choice(["t"] * 5 + ["u"]), "authors": ["author"],
             "paths": r.sample(["hot/x", "auth/y", "db/z", "docs/d"], r.randint(1, 3)), "attempts": r.randint(0, 4),
             "evidence": [record(k, r.choice([PASS] * 6 + [FAIL, UNKNOWN])) for k in ("build", "perf", "schema")]
             + [record("access", PASS, producer="person")] * r.randint(0, 1)}
        base = answer(f)
        count[base] += 1
        # 1: drop any fact, or make any needed evidence missing, stale, self-made, unproved or another producer's
        for k in ("work", "content", "tested", "authors", "paths", "evidence"):
            assert answer({x: v for x, v in f.items() if x != k}) != LAND, k
        for kind in needed(f, config):
            for change in (None, {"content": "u"}, {"by": "author"}, {"proof": ""}, {"result": UNKNOWN}, {"producer": "x"}):
                ev = [dict(e, **(change or {})) if e["kind"] == kind else e for e in f["evidence"]
                      if change is not None or e["kind"] != kind]
                assert answer(dict(f, evidence=ev)) != LAND, (kind, change)
        assert answer(f, {"rules": {"work": {}}, "kinds": kinds}) != LAND
        assert answer(f, {"rules": rules, "kinds": {}}) != LAND
        # 2: an assessment only ever makes the answer stricter
        for result in (PASS, FAIL, UNKNOWN):
            g = dict(f, evidence=f["evidence"] + [record("security", result, version="1")])
            if base != LAND or result == FAIL:
                assert answer(g) != LAND
        must = dict(config, plan={"evidence": ["security"]})
        ran = dict(f, evidence=f["evidence"] + [record("security", PASS, version="1")])
        assert answer(f, must) != LAND and answer(ran, must) != LAND
        assert answer(dict(ran, calibrated={"security": ["1"]}), must) == base
        # an assessment's block goes back; a rebuttal asks the person and never passes it
        asked = dict(config, kinds=dict(kinds, security={"producer": "assessment", "ask": ask}), plan={"evidence": ["security"]})
        blocked = dict(f, attempts=0, calibrated={"security": ["1"]}, evidence=f["evidence"] + [record("security", FAIL, version="1")])
        assert decide(blocked, asked)["answer"] == REWORK
        assert all(w["state"] != ASKS for w in decide(blocked, asked)["why"] if w["evidence"] == "security")
        disputed = dict(blocked, evidence=blocked["evidence"] + [record("security", None, producer="worker", by="author", rebuttal="no")])
        assert answer(disputed, asked) != LAND
        assert f["tested"] != "t" or any(w["evidence"] == "security" and w["state"] == ASKS for w in decide(disputed, asked)["why"])
        settled = dict(disputed, evidence=disputed["evidence"] + [record("security", PASS, producer="person", by="person")])
        assert answer(settled, asked) == answer(dict(f, attempts=0, calibrated={"security": ["1"]}, evidence=f["evidence"]
                                                    + [record("security", PASS, version="1")]), asked)
        assert answer(dict(blocked, evidence=blocked["evidence"] + settled["evidence"][-1:]), asked) != LAND
        # 3: the person's answer settles questions only
        said = [record(k, PASS, producer="person", by="person") for k in kinds]
        if any(w["state"] != ASKS for w in decide(f, config)["why"]):
            assert answer(dict(f, evidence=f["evidence"] + said)) != LAND
        # 4: an undo needs the exact earlier content and a recorded failure
        u = dict(f, work="undo", tested="t", paths=[])
        u["evidence"] = [record("restores", PASS), record("broken", PASS)]
        assert answer(u) == LAND
        assert answer(dict(u, evidence=u["evidence"][:1])) != LAND and answer(dict(u, evidence=u["evidence"][1:])) != LAND
        # targets: an unmeasured or missed one never lands
        plan = dict(config, plan={"target": [{"name": "m", "bar": 10}]})
        for m in ({"values": []}, {"values": [9]}, {"values": [9], "ceiling_low": 8}):
            assert answer(dict(f, evidence=f["evidence"] + [record("m", PASS, producer="measurement", **m)]), plan) != LAND
        assert answer(f, plan) != LAND
        assert answer(dict(f, evidence=f["evidence"] + [record("m", PASS, producer="measurement", values=[11])]), plan) == base
        # 5: an audit kind never changes the answer, and says what it would have answered
        audit = dict(config, kinds=dict(kinds, security={"producer": "assessment", "mode": AUDIT}),
                     rules=dict(rules, work=dict(rules["work"], code=["build", "security"])))
        digest = dict(config, rules=dict(rules, digest={"code": ["security"]}))
        for result in (PASS, FAIL, UNKNOWN):
            g = dict(f, calibrated={"security": ["1"]}, evidence=f["evidence"] + [record("security", result, version="1")])
            for c in (audit, digest):
                d = decide(g, c)
                assert d["answer"] == base, (result, c["rules"])
                assert [(a["evidence"], a["would"]) for a in d["audit"]] == [("security", {PASS: LAND, FAIL: REWORK}.get(result, WAIT))]
        assert answer(f, audit) == base and answer(dict(f, evidence=f["evidence"] + [record("security", FAIL)]), audit) == base
    assert min(count.values()) > 500, count
    print("selftest ok:", count)


if __name__ == "__main__":
    if sys.argv[1:] == ["selftest"]:
        selftest()
    else:
        print(__doc__)
        sys.exit(2)
