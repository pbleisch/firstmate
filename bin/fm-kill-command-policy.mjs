#!/usr/bin/env node
// Semantic policy for the worker kill guard: does a shell command run `pkill`
// or `killall` in a form that can match processes the worker did not start?
//
// Name- and command-line-pattern kills are machine-wide. `pkill -f <text>`
// matches every process whose full command line contains <text>, which on a
// desktop includes every app under /Applications, the terminal multiplexer, and
// every other worker session. On macOS, BSD pkill also stops reading options at
// the first pattern, so `pkill -f cat -P $$` never applies the `-P` filter:
// `-P` and the PID become two more patterns. This policy denies those forms;
// the worker-launch scoping lives in bin/fm-spawn.sh and the harness transport
// in bin/fm-kill-pretool-check.sh. See docs/kill-guard.md for the contract.
//
// Every process on the machine descends from PID 1 (launchd or init), and PID 0
// is the kernel, so `-P 0`, `-P 1`, or a list naming either is machine-wide.
function ppidIsNarrow(value) {
  return !value.split(",").some((part) => /^0*[01]$/.test(part.trim()));
}

// pkill is allowed only when it selects processes by a PID the caller already
// holds: `-P <ppid>` (children of a recorded parent) or `-F <pidfile>`, plus a
// signal and `-L`. Any positional pattern, `-f`, or any other selector option
// is denied, because those match by name, user, group, session, or terminal.
// killall always selects by name, so every killall is denied except the
// signal-list query `killall -l`. A pkill or killall reached through xargs is
// denied, because its pattern arrives from stdin.
//
// The shell tokenizer and command-position analysis are imported from
// bin/fm-arm-command-policy.mjs, the sole owner of firstmate's shell
// classification. This policy never evaluates, expands, sources, or runs any
// byte of the submitted command. Syntax the tokenizer cannot model falls back
// to a raw check: a command-position-looking pkill or killall is denied rather
// than allowed, because a false block costs one retry while a false allow can
// take down the owner's desktop session.

import { Lexer, splitProgram, commandPosition } from "./fm-arm-command-policy.mjs";
import { realpathSync } from "node:fs";
import { fileURLToPath } from "node:url";

const SAFE_HOW =
  "Kill only processes you started, by the PID you recorded when you started them: `cmd & PID=$!` and later `kill \"$PID\"` (or `pkill -P \"$PID\"` for its children). If you lost the PID, leave the process running and say so in your report.";

const REASONS = {
  "broad-pkill":
    `pkill with -f, a name pattern, or a name/user/group/session/terminal selector matches processes you did not start - on a desktop that is every app under /Applications, the terminal multiplexer, and every other worker session. On macOS, BSD pkill also stops reading options at the first pattern, so \`pkill -f cat -P $$\` drops the -P filter and kills everything whose command line contains "cat". ${SAFE_HOW}`,
  "broad-killall":
    `killall selects processes by name across the whole machine, so it can kill the owner's apps, the terminal multiplexer, and every other worker session. ${SAFE_HOW}`,
  "xargs-kill":
    `pkill or killall through xargs takes its patterns from stdin, so it can match processes you did not start. ${SAFE_HOW}`,
  "unparsed-kill":
    `this command runs pkill or killall in shell syntax the guard cannot fully parse, so it is refused rather than risk a machine-wide kill. ${SAFE_HOW}`,
};

const KILL_COMMANDS = new Set(["pkill", "killall"]);
// Reserved words that may precede a simple command inside a compound command
// the tokenizer leaves flat, such as `for x in 1; do pkill -f x; done`.
const RESERVED_PREFIXES = new Set(["!", "do", "then", "else", "elif", "if", "while", "until", "time"]);
// xargs options that consume the next word as their argument.
const XARGS_ARGUMENT_OPTIONS = new Set(["-E", "-I", "-J", "-L", "-n", "-P", "-R", "-S", "-s", "-a", "-d", "-e", "-i", "-l", "--arg-file", "--delimiter", "--eof", "--replace", "--max-lines", "--max-args", "--max-procs", "--max-chars", "--process-slot-var"]);

function basename(value) {
  return value.split("/").filter(Boolean).at(-1) || value;
}

function deny(code) {
  return { decision: "deny", code, reason: REASONS[code] };
}

// A signal option: -9, -KILL, -SIGTERM, -s/--signal is NOT here because BSD
// pkill's -s is a session selector.
function isSignalOption(value) {
  return /^-(?:[0-9]+|[A-Z][A-Z0-9+-]*)$/.test(value);
}

// pkill is allowed only when every argument is a signal, -L, or a PID-held
// selector (-P <ppid>, -F <pidfile>, attached or separate).
function pkillIsNarrow(args) {
  let selectors = 0;
  for (let i = 0; i < args.length; i += 1) {
    const value = args[i].value;
    // Selectors first: -P and -F also look like one-letter signal names.
    if (value === "-P" || value === "-F") {
      if (!args[i + 1]) return false;
      if (value === "-P" && !ppidIsNarrow(args[i + 1].value)) return false;
      selectors += 1;
      i += 1;
      continue;
    }
    if (/^-[PF]./.test(value)) {
      if (value.startsWith("-P") && !ppidIsNarrow(value.slice(2))) return false;
      selectors += 1;
      continue;
    }
    if (value === "-L") continue;
    // Any other one-letter option is a selector or matcher flag (-f, -U, -x,
    // -g, -s, -t, ...), never a signal.
    if (/^-[A-Za-z]$/.test(value)) return false;
    if (isSignalOption(value)) continue;
    return false;
  }
  return selectors > 0;
}

function killallIsNarrow(args) {
  return args.length > 0 && args.every((word) => word.value === "-l");
}

function xargsRunsKill(words, index) {
  for (let i = index + 1; i < words.length; i += 1) {
    const value = words[i].value;
    if (value === "--") return KILL_COMMANDS.has(basename(words[i + 1]?.value || ""));
    if (XARGS_ARGUMENT_OPTIONS.has(value)) {
      i += 1;
      continue;
    }
    if (value.startsWith("-")) continue;
    return KILL_COMMANDS.has(basename(value));
  }
  return false;
}

function shellPayload(words, index) {
  if (!["sh", "bash", "zsh", "dash", "ksh"].includes(basename(words[index].value))) return null;
  for (let i = index + 1; i < words.length; i += 1) {
    if (/^-[A-Za-z]*c[A-Za-z]*$/.test(words[i].value)) {
      let payload = i + 1;
      if (words[payload]?.value === "--") payload += 1;
      return words[payload]?.value ?? null;
    }
  }
  return null;
}

// Raw fallback for syntax the tokenizer rejects: a pkill or killall word at a
// plausible command position.
function rawMentionsKill(command) {
  return /(?:^|[\s;&|(`{!]|\$\()(?:[^\s;&|()`'"]*\/)?(?:pkill|killall)(?=$|[\s;&|)`'"])/.test(command.replace(/\\\r?\n/g, ""));
}

function analyze(command, depth) {
  if (depth > 12) return rawMentionsKill(command) ? deny("unparsed-kill") : null;
  const lexed = new Lexer(command).tokenize();
  if (lexed.error) return rawMentionsKill(command) ? deny("unparsed-kill") : null;
  const { nodes } = splitProgram(lexed.tokens);
  for (let tokens of nodes) {
    // Nested programs first: groups, substitutions, and wrapper payloads.
    for (const token of tokens) {
      if (token.type === "group") {
        const nested = analyze(token.content, depth + 1);
        if (nested) return nested;
      }
      if (token.type === "word") {
        for (const substitution of token.subs) {
          const nested = analyze(substitution.content, depth + 1);
          if (nested) return nested;
        }
      }
    }
    let position = commandPosition(tokens);
    while (position.command && RESERVED_PREFIXES.has(position.command.value)) {
      const skip = tokens.indexOf(position.command);
      tokens = tokens.slice(skip + 1);
      position = commandPosition(tokens);
    }
    for (const payload of position.wrapperPayloads) {
      const nested = analyze(payload, depth + 1);
      if (nested) return nested;
    }
    const { words, index, command: word } = position;
    if (!word) continue;
    const name = basename(word.value);
    const args = words.slice(index + 1);
    if (name === "pkill" && !pkillIsNarrow(args)) return deny("broad-pkill");
    if (name === "killall" && !killallIsNarrow(args)) return deny("broad-killall");
    if (name === "xargs" && xargsRunsKill(words, index)) return deny("xargs-kill");
    if (name === "eval") {
      const nested = analyze(args.map((arg) => arg.value).join(" "), depth + 1);
      if (nested) return nested;
    }
    const payload = shellPayload(words, index);
    if (payload !== null) {
      const nested = analyze(payload, depth + 1);
      if (nested) return nested;
    }
  }
  return null;
}

function decision(command) {
  return analyze(command, 0) || { decision: "allow" };
}

function parseArguments(argv) {
  const result = { command: "", commandSet: false };
  for (let i = 0; i < argv.length; i += 1) {
    const name = argv[i];
    if (name === "--command") {
      if (i + 1 >= argv.length) throw new Error("--command requires a value");
      result.command = argv[i + 1];
      result.commandSet = true;
      i += 1;
      continue;
    }
    if (name.startsWith("--command=")) {
      result.command = name.slice("--command=".length);
      result.commandSet = true;
      continue;
    }
    throw new Error(`unknown argument: ${name}`);
  }
  return result;
}

function invokedDirectly() {
  const entry = process.argv[1];
  if (!entry) return false;
  const self = fileURLToPath(import.meta.url);
  try {
    return realpathSync(entry) === realpathSync(self);
  } catch {
    return entry === self;
  }
}

if (invokedDirectly()) {
  try {
    const args = parseArguments(process.argv.slice(2));
    const result = args.commandSet && args.command ? decision(args.command) : { decision: "allow" };
    if (result.decision === "allow") {
      process.stdout.write("allow\n");
    } else {
      process.stdout.write(`deny\t${result.code}\t${result.reason}\n`);
    }
  } catch (error) {
    process.stderr.write(`${error.message}\n`);
    process.exitCode = 1;
  }
}

export { decision };
