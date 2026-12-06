---
name: ship-landing
description: Load when a ship reports a PR or ready branch, when deciding or monitoring landing, and before task cleanup.
user-invocable: false
metadata:
  internal: true
---

# Ship landing

For PR-based ship tasks, the ready signal depends on mode: `no-mistakes` reports `done [at=<epoch>]: PR <url> checks green` after CI is green, while `direct-PR` reports `done [at=<epoch>]: PR <url>` after opening the PR, each only for a non-draft PR; a lane that deliberately holds a draft declares a wait instead, and `bin/fm-pr-check.sh` refuses to arm merge monitoring on a draft.
Run `bin/fm-pr-check.sh <id> <PR url>` with the URL copied from that ready signal or the resolved checks-green `fm-crew-state.sh` line - it records `pr=` and the forge's `pr_head=` when available in the task's meta and arms the watcher's merge poll.
With `config/pr-register-scan` present, the watcher's check sweep also records a PR that a `done:` line names when no `pr=` exists, and reports a refused registration as a `check: pr-register:` notification; handle that refusal as you would a refusal from a manual run.
`bin/fm-dod-lib.sh` owns the named-head gate on that ready signal: a ship `done:` whose named head exists only in the worker's disposable copy is not ready (`bin/fm-crew-state.sh` reports blocked, `bin/fm-pr-check.sh` refuses to register, and a secondmate does not publish that done upstream).
That blocked reading is the gate working, not a stuck worker, so steer the worker on the commit the refusal names rather than waiting.
A `forge=external` task reports `done [at=<epoch>]: review <url> uploaded for review` instead: run `bin/fm-review-check.sh <id> <review url>` rather than `bin/fm-pr-check.sh`, which arms no merge watch, then always escalate the review URL to the captain whatever the yolo setting, because firstmate can neither observe nor perform its approval or merge.
A direct-PR worker pushes that commit to its PR branch, and a local-only worker commits it on its ship branch.
A no-mistakes worker re-validates it with /no-mistakes so the pipeline stays the one publisher; it never pushes from its copy.
In no-mistakes mode the earlier `done [at=<epoch>]: {summary}` is the pipeline handoff and is not gated.
Tell the captain the PR's full `https://...` URL copied from the worker's ready line, the resolved checks-green crew-state line, or the task's `pr=` metadata, a concise outcome summary, and the no-mistakes risk level when applicable.
Every merge ask also carries the substance of the PR state block `bin/fm-review-diff.sh <id> --stat` prints, in captain language: what the PR changes, any guard finding, each earlier commit whose work it would revert or that there are none, its checks and reviews, and whether it is a draft or unmergeable.
A captain instruction to merge is explicit authority; `yolo` is the only standing routine merge authority.
That authority covers the content presented, so `bin/fm-pr-check.sh` is the only way a task's PR binding changes; never edit `pr=` or `pr_head=` in `state/<id>.meta` by hand.
When a PR is re-created or its content changes after it was presented - a new head, a rebuilt branch, or a different PR - present the new PR's full URL and its state block (`bin/fm-review-diff.sh <id> --stat`) to the captain again before any merge, describe a rebuilt branch as rebuilt rather than as a clean rebase, and bind a task to a different, unmerged PR only after that presentation, with `bin/fm-pr-check.sh <id> <url> --rebind "<reason>"`.
`bin/fm-pr-merge.sh` refuses a hand-edited binding, a moved head, and a content-guard finding (its header and `bin/fm-merge-guard-lib.sh` own the guards); relay the printed diff stat and findings, pass `--allow-content <guard>` only on the captain's explicit instruction naming that guard, and route conflicts or rebuilding to the worker rather than fixing a refusal from firstmate's own shell.
A Forgejo PR a second mate reported on its routed status channel belongs to a task in the mate's home, so on the captain's explicit word naming that PR, record the instruction with `bin/fm-secondmate-pr-merge.sh arm`, which merges it through `bin/fm-pr-merge.sh` once checks are green at the presented head and reports a refusal; its header owns the record, the arming conditions, and every outcome.
When the captain grants standing auto-merge for a second mate's repository, record the grant in `config/secondmate-pr-auto-merge` (`docs/configuration.md`), after which the watcher arms each reported PR there without a per-PR word; relay each automatic merge to the captain as a one-line outcome with the PR's full URL, and treat a reported dependency change or merge-gate refusal as a merge ask for that PR.
A project with a landing gate (`data/charters/<project>.gate/`; `bin/fm-landing-gate.py --help` owns it) merges only when every piece of required evidence passed on exactly the content that lands.
Send a change reported for rework back to its worker with the printed reasons and tell the captain nothing; supply missing evidence, such as a measurement somebody other than the author made, with `bin/fm-landing-gate.py record`; and put a reported question file's five lines to the captain unchanged.
When a worker disputes a security assessment's block, record its rebuttal with `bin/fm-landing-gate.py rebut`; the block stands, and the gate's next answer is the question for the captain.
The captain's yes to a second mate's PR is recorded by arming it again with those words, and for a task's own PR with `record --producer person` for each kind the gate named.
Change a gate's rules only through `bin/fm-landing-gate.py adopt`, with `--words` only for words the captain said, and include the notes a gated merge prints in the next digest, with each gated project's `bin/fm-landing-gate.py spend` total since the last digest; file each `follow-up` note of a landed change as a follow-up task for that project.
An `audit:` note is never a follow-up: that result waits for the audit review the `gate-audit-review` skill owns.
On a `check: landing-undo` notification (`bin/fm-landing-undo.py --help` owns the undo and its lines), put each line other than `back:` in the next digest, send each `back:` line's failing tests to the task or second mate that owns that branch, and put a `paused:` line's question file to the captain unchanged; when the captain chooses to resume, record those words with `bin/fm-landing-gate.py resume <project> --words`.
For any custom `state/<id>.check.sh` you write yourself, keep it an ordinary single-link mode-`0700` file, print one line only when firstmate should wake, print nothing otherwise, finish before `FM_CHECK_TIMEOUT`, then bind its current bytes with `bin/fm-check-register.sh <id>` before the watcher may execute it.
Retire a custom check only through `bin/fm-check-unregister.sh <id>` (or `bin/fm-teardown.sh` for a spawned task); never hand-compose an `rm` with `$STATE`/`$ID`.

Tear down a ship task only after landing is confirmed.
A teardown refusal for uncommitted or unlanded work is a stop-and-investigate result, never an obstacle to bypass.
Never force teardown without explicit discard authority.
After successful teardown, record completion, retain only the configured recent Done history, and re-evaluate queued work whose blockers and time gates have cleared.

A secondmate is persistent and an empty queue is healthy.
Retire one only on an explicit captain or main-firstmate decision, after loading `secondmate-provisioning`; its home must contain no work under way, and forced discard still requires explicit captain authority.
