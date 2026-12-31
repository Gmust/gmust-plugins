# Gmust Plugins

[![tests](https://github.com/Gmust/gmust-plugins/actions/workflows/tests.yml/badge.svg)](https://github.com/Gmust/gmust-plugins/actions/workflows/tests.yml)
![license](https://img.shields.io/badge/license-MIT-lightgrey)

A Claude Code plugin marketplace, `gmust-plugins`, with four plugins for
working with coding agents: one prepares a repository, one reviews a change
with two reviewers, one takes a task all the way to code that is ready to
commit, and one runs a mobile change on an emulator or simulator and reports
what it saw. Install any of them on its own; each has its own version, README
and release notes.

<img src="docs/assets/cat-walk.gif" width="96" alt="">

## Plugins

| Plugin | Version | What it does | Runs in |
| --- | --- | --- | --- |
| [setup-agentic-workflow](plugins/setup-agentic-workflow/README.md) | ![setup-agentic-workflow](https://img.shields.io/badge/dynamic/json?url=https%3A%2F%2Fraw.githubusercontent.com%2FGmust%2Fgmust-plugins%2Fmain%2Fplugins%2Fsetup-agentic-workflow%2F.claude-plugin%2Fplugin.json&query=%24.version&label=) | Prepares a repository for coding agents: short `AGENTS.md`/`CLAUDE.md` holding only what the code doesn't show, one check command and CI, deny rules for what can't be undone, `REVIEW.md` when you use AI review, a verify skill for apps an agent can start, a threat model from your answers, and a living `docs/HANDOFF.yaml` that hooks keep in context across compaction. `/recurring-bugs` turns problems that keep coming back in review into tests or rules; `/prune-rules` takes instruction lines out on trial, with a way back. | Claude Code, Codex |
| [dual-review](plugins/dual-review/README.md) | ![dual-review](https://img.shields.io/badge/dynamic/json?url=https%3A%2F%2Fraw.githubusercontent.com%2FGmust%2Fgmust-plugins%2Fmain%2Fplugins%2Fdual-review%2F.claude-plugin%2Fplugin.json&query=%24.version&label=) | `/dual-review`: two reviewers, each in a fresh session, review the change in parallel and re-review one numbered fix list until both agree. Depth follows the risk; the security pass starts from your threat model; `--fix` applies the agreed fixes and has fresh reviewers verify them. | Claude Code |
| [task-loop](plugins/task-loop/README.md) | ![task-loop](https://img.shields.io/badge/dynamic/json?url=https%3A%2F%2Fraw.githubusercontent.com%2FGmust%2Fgmust-plugins%2Fmain%2Fplugins%2Ftask-loop%2F.claude-plugin%2Fplugin.json&query=%24.version&label=) | `/task-loop`: a PR's review comments, an issue or a plain-text task → plan → acceptance tests → implementation → run it with the verify skill → review rounds in fresh sessions, a follow-up only for unverified changes → ready to commit. `/task-loop stats` shows where the time goes. Asks before committing (`--push-branch` is that yes in advance, for one branch); a hook blocks commits and pushes while it runs. | Claude Code (installs dual-review with it) |
| [device-test](plugins/device-test/README.md) | ![device-test](https://img.shields.io/badge/dynamic/json?url=https%3A%2F%2Fraw.githubusercontent.com%2FGmust%2Fgmust-plugins%2Fmain%2Fplugins%2Fdevice-test%2F.claude-plugin%2Fplugin.json&query=%24.version&label=) | `/device-test`: runs a pull request, a branch or the uncommitted work of a mobile app on a local Android emulator or iOS simulator and checks the changed behaviour with Maestro flows. A verdict comes only from a recorded run with a repro command; expected results never come from the code under test; failures are classed, and `--baseline` tells a regression from an older bug. Asks before a PR's code runs on your machine; tests and never fixes. Expo and React Native end to end; the Windows scripts are untested. | Claude Code |

## Install

In Claude Code:

```
/plugin marketplace add Gmust/gmust-plugins
/plugin install setup-agentic-workflow@gmust-plugins
/plugin install dual-review@gmust-plugins
/plugin install task-loop@gmust-plugins
/plugin install device-test@gmust-plugins
```

Pick the ones you want. To update, run `claude plugin marketplace update
gmust-plugins`, then `claude plugin update <plugin>@gmust-plugins`, and restart
Claude Code; a plugin updates only when its version changes. Codex can install
setup-agentic-workflow from the same marketplace; see [its
README](plugins/setup-agentic-workflow/README.md#codex--plugin). Other install
routes (a checkout, copied skills, dual-review's `install.sh`) are in each
plugin's README.

## How they fit together

Each one works alone. Together they share files, not code: what setup writes
is what dual-review and task-loop read, and task-loop finds device-test in
your skill list.

```mermaid
flowchart LR
    S["setup-agentic-workflow<br/>AGENTS.md: human-review paths, check command<br/>REVIEW.md · THREAT_MODEL.md · CODEOWNERS · verify skill · deny rules"]
    T["task-loop<br/>plan → acceptance tests → implement<br/>→ run it → review rounds → ready to commit"]
    D["dual-review<br/>two reviewers, fresh sessions,<br/>one agreed fix list"]
    S -- "risky paths set the review depth;<br/>the gate and verify skill check the work" --> T
    S -- "REVIEW.md: what matters here;<br/>THREAT_MODEL.md: what is untrusted" --> D
    T -- "runs it in every review round" --> D
    M["device-test<br/>the change on an emulator or simulator,<br/>verdicts from recorded runs"]
    T -- "runs it before review,<br/>when the checks are about a mobile app" --> M
```

## Versions, releases and issues

- Each plugin's version is in `plugins/<plugin>/.claude-plugin/plugin.json`.
- Releases are tagged per plugin, `<plugin>-v<version>` (for example
  `dual-review-v2.3.1`), with their own notes on the
  [Releases](https://github.com/Gmust/gmust-plugins/releases) page.
- To report a bug or suggest something, open an
  [issue](https://github.com/Gmust/gmust-plugins/issues/new/choose) and pick
  the plugin's form; it labels the issue `plugin: <name>`.

This repository was called `setup-agentic-workflow-plugin` until December 2026,
and dual-review used to live in the now archived
[Gmust/dual-review](https://github.com/Gmust/dual-review). GitHub redirects the
old repository address, and the marketplace name `gmust-plugins` hasn't
changed, so existing installs keep updating.

## Repository layout

```
.claude-plugin/marketplace.json   lists the four plugins
plugins/setup-agentic-workflow/   skills, shared templates and helpers, hooks
plugins/dual-review/              skill and the read-only reviewer agent
plugins/task-loop/                skill, review-session agent, commit-guard hook, timing script
plugins/device-test/              skill (rules, steps, scripts, references), eval notes, file and script tests
bench/                            real bugs from this repository's history, replayed to measure reviews
.github/ISSUE_TEMPLATE/           one issue form per plugin
docs/HANDOFF.yaml                 current state of work in this repository
AGENTS.md                         rules for agents working on this repository
```

## Development

```sh
python3 -B -m unittest discover -s plugins/setup-agentic-workflow/shared/tests -v
sh plugins/setup-agentic-workflow/hooks/test.sh
sh plugins/task-loop/tests/guard-git.test.sh
sh plugins/task-loop/tests/timing.test.sh
sh plugins/device-test/tests/skill-files.test.sh
bash plugins/device-test/tests/device-free.test.sh
sh tests/skill-arguments.test.sh
python3 -B tests/skill-injections.test.py
sh bench/bench.sh check
```

CI runs the Python suite on Ubuntu, macOS and Windows against Python 3.10 and
3.13; the hooks self-check, task-loop's commit-guard and timing tests,
device-test's file check and the skill injection check on Ubuntu and macOS;
and the `$N` check, the bench case check (with full history) and device-test's
device-free script test on Ubuntu. The two
skill checks fail when a `SKILL.md` contains `$0`, `$1`, … (Claude Code
replaces them with the skill's arguments) or an injected `` !`command` `` that
doesn't exit 0 (it aborts the skill). These cover mechanics only. Each
plugin's behaviour is judged by the scenarios in its `evaluation.md`, run by
hand in disposable repositories (device-test's by agents, on an emulator and a
simulator), and review quality by the [bench](bench/README.md):
`sh bench/bench.sh run <case>` replays a bug this repository shipped and reports
whether a review caught it, how long it took and what it cost.
Working rules for changes here, for people and agents: [AGENTS.md](AGENTS.md).

## Credits

The walking cat is a 32×32 sprite from a royalty-free pixel-art pack; its
palette is Zenit-241.

## License

MIT. See [LICENSE](LICENSE).
