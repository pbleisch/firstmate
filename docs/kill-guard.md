# Worker kill guard

This document is the authoritative human-readable contract for the worker kill guard.
`bin/fm-kill-command-policy.mjs` is the single decision owner.
`bin/fm-kill-pretool-check.sh` is the Claude PreToolUse transport and output renderer.
`bin/fm-spawn.sh` registers it on worker launches, and the generated worker brief (`bin/fm-brief.sh`, rule 9) carries the matching instruction to every harness.

## Purpose and boundary

`pkill` and `killall` select processes by name or command line across the whole machine, not just the caller's process tree.
On a desktop, `pkill -f <text>` matches every process whose full command line contains `<text>`, which includes every app under `/Applications`, the terminal multiplexer that hosts the fleet, and every other worker session.
One such command from a worker has taken down the owner's whole desktop session.

The guard denies those forms before they run.
It is not a general sandbox: like the cd-guard ([`cd-guard.md`](cd-guard.md)), it classifies shell command positions only, never evaluates or expands the command, and its threat model is agent mistakes rather than deliberate obfuscation.
`kill <pid>`, `pgrep`, and every other command are out of its scope.

## The BSD pkill argument-order trap

macOS ships BSD `pkill`, which stops reading options at the first non-option argument.
Every word after the first pattern is another pattern, so a filter written after the pattern is silently dropped rather than applied.
`pkill -f "cat" -P $$` therefore does not mean "children of this shell whose command line contains cat".
It means "every process whose command line contains `cat`, `-P`, or this shell's PID", and `cat` alone matches anything under `/Applications` whose path contains those letters, because `/Applications` itself contains those letters.
GNU procps `pkill` on Linux reorders options and would apply `-P`, so a command that behaves narrowly on Linux can be machine-wide on macOS.
This difference is why the guard denies `-f` and every pattern outright instead of trying to judge whether a filter narrows them.

## Block vs allow

`pkill` is allowed only when every argument is a signal (`-9`, `-TERM`), `-L`, or a selector naming a PID the caller already holds: `-P <ppid>` or `-F <pidfile>`, attached or separate.
`-P 0` and `-P 1` are denied, because every process on the machine descends from PID 1.
Any positional pattern, `-f`, or any other selector or matcher option (`-U`, `-u`, `-G`, `-g`, `-s`, `-t`, `-x`, and the rest) is denied with `broad-pkill`.

`killall` always selects by name, so every `killall` is denied with `broad-killall` except the signal-list query `killall -l`.
A `pkill` or `killall` run through `xargs` is denied with `xargs-kill`, because its patterns arrive from stdin.

Recognition follows the executed command position through path-qualified names, prefix assignments, `env`, `sudo`, `command`, `exec`, `nohup`, `timeout`, subshells, brace groups, command substitutions, `sh -c`/`bash -c`/`zsh -c` payloads, `eval`, and simple loop and conditional bodies.
Quoted data such as `echo 'pkill -f cat'` or `grep -rn "pkill -f" bin` is not a command position and is allowed.
Syntax the shared tokenizer cannot model, such as a `case` arm, is checked raw: any `pkill` or `killall` at a plausible command position is denied with `unparsed-kill`.
A false block costs the worker one retry; a false allow can kill the owner's session.

Every refusal names the safe alternative: record the PID when starting a process (`cmd & PID=$!`), kill that PID (`kill "$PID"`, or `pkill -P "$PID"` for its children), and leave the process running and report it when the PID was lost.

## Scope and harness coverage

The guard is scoped by launch, not by checkout.
`bin/fm-spawn.sh` adds it to the inline `--settings` JSON of every Claude crewmate and scout launch as a `PreToolUse` hook on the `Bash` tool, beside the feedback and attribution keys that value already carries.
Claude runs `PreToolUse` hooks under every permission mode, including `--dangerously-skip-permissions`, and exit 2 blocks the call and shows the reason to the model.
A secondmate is a supervisor, so its launch does not carry the hook, and no primary-home registration exists: firstmate's own supervision paths, including the home-scoped watcher repair, are unaffected.

Other worker harnesses receive no per-launch `PreToolUse` registration from firstmate today, so on them the brief's rule 9 is the only protection.
Extending the policy to another harness means adding its per-launch hook wiring in `bin/fm-spawn.sh` and a transport mode here, the way the primary-home guards render per-harness responses.

The transport fails open on malformed or empty stdin, missing `jq` for stdin transport, missing Node or policy file, or an invalid policy response, matching the other PreToolUse guards.

## Verification

[`tests/fm-kill-pretool-check.test.sh`](../tests/fm-kill-pretool-check.test.sh) pins the decision matrix through the transport, including the exact incident command, the refusal text, and fail-open behavior.
[`tests/fm-spawn-dispatch-profile.test.sh`](../tests/fm-spawn-dispatch-profile.test.sh) pins the launch wiring: a Claude crewmate and scout launch register a hook whose command denies the incident command and allows a PID-scoped kill, and a secondmate launch registers none.
[`tests/fm-brief.test.sh`](../tests/fm-brief.test.sh) pins rule 9 in the ship and scout briefs.
