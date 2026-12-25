# Templates for `.task-loop/<id>/`

Keep files short and factual. Update `state.md` at the end of every phase. `timings.log` is append-only, one line per event: `<label> start|end <unix seconds>`; a label may occur more than once (`run` and `manual` again after a review round). `scripts/timing.sh` reads `timings.log` and the `depth`, `phase` and `rounds` lines of `state.md`: keep those formats as shown.

## state.md

```markdown
id: pr-123-20261130
source: GitHub PR #123 <url>
branch: feature/login-validation
base: <sha at start>
checks: npm run check
dual_review: dual-review | dual-review:dual-review | code-review
code_review: code-review | review | none
acceptance: acceptance.md (3 tests) | none (<why: docs only, no observable behaviour>)
risky_paths: src/auth/ (AGENTS.md human review), .github/workflows/ (CODEOWNERS) | none
depth: standard (recommended: standard, because <reason>; chosen by: user | --depth flag | recommendation, unattended)
models: sonnet,sonnet | default | <a,b from --models>
worktree: none | .claude/worktrees/task-loop-<id> (branch task-loop/<id>)
max_rounds: 3
second_opinion: no | yes
budget: none | 30m
push_branch: none | task-loop/<id>
push_trusted: yes | no (<which requirement has an author who isn't OWNER, MEMBER or COLLABORATOR>)
started: <unix seconds>
phase: intake | plan | acceptance | implement | manual | review-1 | review-2 | review-3 | final | done | aborted
rounds: 1:dual-review/standard FIXED(3) 2:dual-review/quick VERIFIED(1)
manual: not-needed | pending | passed | problem-fixed | skipped | not-checked
open_questions: Q1 (review-1), Q2 (review-2)
```

## task.md

```markdown
# <title>

Source: <PR/issue/Jira URL, or "user request">
Fetched: <date>

## Requirements
- R1: <requirement in plain words> (source: <quote or thread URL>, at path:line)
- R2: …

## Answer needed (questions from reviewers, no change requested)
- A1: <question> (thread URL)

## Acceptance criteria
- <observable result that shows the task is done>

## Already addressed / out of scope
- <outdated thread already fixed, or what this task deliberately does not cover>

## Source text
<verbatim issue body or PR thread text, trimmed of noise>
```

## plan.md

```markdown
# Plan

## Approach
<2–5 sentences>

## Steps
1. <step>, covering R1 (files: …)
2. …

## Acceptance tests
- <path>: proves R1 (<end-to-end | property | differential | unit>), or "none: <why>"

## Other tests
- <test to add or update, and what it proves>

## Checks
`<command(s)>`

## Risks
- <what could break, and how we'd notice>
- risky here: <every path AGENTS.md, CODEOWNERS or REVIEW.md marks as risky>, or "no risky paths marked"

## Manual verification
- <step → expected result>, or "none"

## Open questions
- <question>, or "none"
```

## acceptance.md

Written before any code, then frozen. Only the orchestrator writes it, and only after the user agrees to change a test.

```markdown
# Acceptance tests

They define done. The implementation makes them pass without editing them; a change needs the user's OK.

- <git hash-object output> tests/acceptance/signup_email.test.ts: R1, rejects an address without "@" (end-to-end; before the code: fails, form accepts it)
- <hash> tests/report_diff.test.ts: R2, new report matches the old for the fixture set (differential; before the code: passes)
```

## impl.md

```markdown
# Implementation notes

## Per requirement
- R1: <what changed, where>

## Deviations from plan
- <what and why>, or "none"

## Checks
- `<command>` → pass | fail (pre-existing? why we think so)

## Not verified
- <what, and why>
```

## manual.md

```markdown
# Run it and manual checks
- <date> before review, verify skill: <what was exercised, the failing case tried> → works | problem: <output>
- <date> before review, device check: <skill, steps> → works | problem: <description>
- <date> asked the user: <steps> → result: works | problem: <description> → fixed in <files> | skipped
- <date> not checked (unattended): <steps the user would have run>
- <date> after round 2, verify skill again: <the parts round 2 changed> → works
- or: not needed: <why: docs, comments, copy or tests only>
```

## summary.md

```markdown
# <title>: ready to commit | not ready

## Requirements
- R1: done | partly | not done. <where, one line>

## Acceptance tests
- unchanged and passing (3) | changed with the user's OK: <path, why> | none: <why>

## Depth
standard (chosen by the user; recommended: standard)

## Needs a human reviewer
- <risky path touched, and where it is marked: AGENTS.md / CODEOWNERS / REVIEW.md>, or "none"

## Review rounds
- Round 1 (dual-review, standard): FIXED, 3 fixes (one not approved by its verify)
- Round 2 (dual-review, quick): VERIFIED, 1 fix

## Checks
- `<command>` → pass

## Time
<output of timing.sh table: one line per phase and round, then the total>
Budget: none | 30m, used 24m | 30m, stopped before round 3

## Run it and manual checks
- verify skill: works (before review; again after round 2) | not needed
- the user: passed | skipped | not checked, unattended: <steps>

## Open items
- Q1: <decision the user still has to make>
- <non-blocking findings / pre-existing issues worth a ticket>

## Files changed
- path (+added/-removed)

## Proposed commit message
<message; subject starts with WIP: when not ready>

## Branch
not pushed | committed, not pushed: <why> | pushed task-loop/<id> at <sha> (open a pull request with: gh pr create --head task-loop/<id>)
```
