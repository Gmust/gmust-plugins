# device-test (the skill folder)

`SKILL.md` holds the rules and `steps/` the steps; Claude reads them. This folder is all a standalone install needs:
copy it to `~/.claude/skills/device-test` or to `<repo>/.claude/skills/device-test`.

What the skill does, its requirements, options and known limits are in the plugin's README:
https://github.com/Gmust/gmust-plugins/tree/main/plugins/device-test#readme

Two pointers inside these files lead out of this folder:

- The `.ps1` scripts say "UNTESTED ON WINDOWS: see README.md". They have never run on Windows; the details are under
  "Platforms and status" in the README above.
- `SKILL.md` names `evals/README.md` for maintainers. The evals are described in `evaluation.md`, next to that README.
  The eval harness is not part of this folder.
