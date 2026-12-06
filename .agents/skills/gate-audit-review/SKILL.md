---
name: gate-audit-review
description: Load on a `check: gate-audit` wake, and before marking a landing gate's audit result reviewed or recommending a change to an evidence kind's mode.
user-invocable: false
metadata:
  internal: true
---

# Gate audit review

A landing gate's audit kind runs on every change it would cover and records what it found and what it would have answered, but never changes the gate's answer.
`bin/fm-landing-gate.py --help` owns modes, the audit records, the queue, the tally, and every command named here.
This skill owns what firstmate does with a project's queue, so audit results are judged rather than left to pile up.
The review needs no word from the captain; only a change to the gate itself does.

## On the wake

A `check: gate-audit:` line names a project whose queue is due.
For each project, run `bin/fm-landing-gate.py audit-queue <project>`.
If a review scout for that project is already under way, do nothing more: the new items stay queued and are reviewed in the next batch.
Otherwise file one backlog item and dispatch one scout for the whole queue of that project, every kind in it, at low effort, or medium when any item would have sent back or asked about a change the gate landed.

The scout's instructions name the project, its gate directory, the queue (`audit-queue <project> --json` gives each item's id and full result), and the report shape below.
The scout reads each queued result, the pull request it judged, and that change's later history: later commits to the same code, reverts, follow-up fixes, the gate's `landings.jsonl` rows, and issues that cite it.
It also reads the kind's definition and calibration in the gate directory and, for an assessment, the prompt and context rules in `bin/fm_gate_assess.py`.
The scout changes nothing in the gate, the project, or firstmate.

## The report

The report has these sections:

- **Verdicts:** for each finding of each queued item, confirmed, false alarm, or can't tell, with the evidence from the change, what happened after it landed, and any later fix; list the verdicts per item id so they can be recorded.
- **What let it through:** for each confirmed problem, a proposed change to what builds the work, such as the brief scaffold, a skill, or the project's tests or checks, each written as one backlog item with its project, title and reason.
- **What made it wrong:** for each false alarm, a proposed change to the evidence itself, such as its prompt, its context, its settings, or a calibration case, written as a candidate gate directory copied from the live gate with that change made; the scout never adopts it.
- **Tally and recommendation:** the kind's tally from `audit-queue` with this batch's verdicts added, and a recommendation to move the kind to enforced, keep it in audit, or drop it.

Recommend enforced only when the reviewed results show it catches real problems and its false alarms on changes that were fine stay under the gate's own adopt bar of 1 good landing in 20 held up, and, for an assessment, only for a calibrated version, because an uncalibrated pass never counts.
Recommend dropping a kind whose false alarms keep dominating after its evidence was revised, or that confirms nothing over many results.

## After the scout reports

Follow `scout-completion` for the report itself, then:

1. Mark each reviewed item with `bin/fm-landing-gate.py audit-reviewed <project> <id> --review <report path> --verdict <verdict>`, one `--verdict` per finding judged; this keeps the tally in `audit-tally.json` beside `results.jsonl`.
2. File each proposed change to what builds the work as an ordinary backlog item for its project, and a confirmed problem that landed as a fix for that project; load `firstmate-self-repo` first when an item targets the firstmate repository.
3. Put the report on the captain's reading list with a note naming the kind and the recommendation.
4. Tell the captain only the recommendation, with the tally behind it, and any candidate gate change that needs their words.
   A candidate changes the gate only through `bin/fm-landing-gate.py adopt <project> <candidate> --words "<the captain's words>"`, and a change of mode always needs those words; hold that decision under `captain-hold-lifecycle` until the captain answers.

Do not relay individual results, verdicts, or a routine review-finished notice to the captain.
