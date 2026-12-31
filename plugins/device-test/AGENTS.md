# device-test

## Purpose and boundary
`/device-test`: the rules in [skills/device-test/SKILL.md](skills/device-test/SKILL.md), seven step files in
`skills/device-test/steps/`, the scripts in `skills/device-test/scripts/` and the references the steps load. It runs
a mobile change on an emulator or simulator and reports. It never fixes, and it posts a PR comment only when the user
asks. Independent of the other plugins: task-loop finds it through the skill list. Never reference files of another
plugin from here.

## Checks
```sh
sh plugins/device-test/tests/skill-files.test.sh && bash plugins/device-test/tests/device-free.test.sh && bash plugins/device-test/tests/redaction.test.sh
```
`sh`, `bash`, `git` and Node 18 or newer; no device. The two `bash` tests leave their work folders in the temp
directory and print the path. Behavior is judged by the evals in [evaluation.md](evaluation.md), which need an
Android emulator, an iOS simulator and the harness in the development repository.
`claude plugin validate plugins/device-test` checks the manifest.

## Constraints
- The files in `SKILL.md`, `steps/`, `scripts/` and `references/` are the ones an eval pass ran on.
  `evaluated-files.sha256` holds their SHA-256 sums, and `tests/skill-files.test.sh` compares. A change to any of them
  needs a new pass of all nine evals on the changed files, in a new workspace; then
  `sh plugins/device-test/tests/skill-files.test.sh --write`, a version bump, and the pass recorded in `evaluation.md`.
  When a pass is not possible yet, `evaluation.md` and the README say which files changed after the last pass; the
  list is never rewritten without that.
- `SKILL.md` stays short. After a context compaction Claude Code re-attaches only the first 5,000 tokens of a skill,
  so the rules are there and each step is a file that is read right before it runs. Don't move step text back.
- The hard rules are numbered, and the steps, the references and `evaluation.md` cite them by number (rule 2, rule 6,
  rule 11, rule 12). Renumbering means editing every citation.
- Every script prints JSON on stdout, explains itself with `--help`, and exits non-zero only on a real error: a
  missing toolchain reported by `doctor` is exit 0. The Node scripts have no dependencies.
- `scripts/*.sh` keep LF and the executable bit. The steps start `doctor.sh`, `boot-android.sh`, `boot-ios.sh` and
  `run-platform.sh` directly, without an interpreter.
- Never write `$0`, `$1`, … in `SKILL.md` (root `AGENTS.md`). The steps use the placeholders `<skill>`, `<repo>`,
  `<run>` and `<state>`.
- Expected outcomes of the evals stay out of `SKILL.md` and the steps, so an eval agent never sees them.
- Trust is never read from the repository under test. Secrets are named, never written: the values come from the
  environment and are swept from the run folder. A change that weakens either is a defect, whatever the evals say.
- The `.ps1` scripts have never run on Windows. The README says so until someone runs them there.
- Two pointers in the skill's files lead to the development repository: `SKILL.md`'s last line names
  `evals/README.md`, and the `.ps1` files say "see README.md". `skills/device-test/README.md` says where that content
  is in this repository.
