"""Every !`command` in a plugin SKILL.md must exit 0 and be allowed to run.

Claude Code runs these commands with bash before the skill loads. A non-zero
exit (beyond exit 1 from a few search commands) or a permission check that
isn't "allow" aborts the whole skill invocation, so Claude never sees the
skill. This runs each command in an empty git repository and in a populated
one, and checks that every program in it is a read-only command Claude Code
runs without a prompt or is covered by the skill's allowed-tools.

Run from anywhere: python3 -B tests/skill-injections.test.py
"""

import fnmatch
import os
import re
import shlex
import shutil
import subprocess
import sys
import tempfile
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent
INJECTION = re.compile(r"!`([^`]+)`")
OPERATORS = {";", "&&", "||", "|", "&", "|&"}
# Documented read-only set (permissions docs, "Read-only commands"), plus
# `true`, which the skills docs recommend appending as `|| true`.
READ_ONLY = {"ls", "cat", "echo", "pwd", "head", "tail", "grep", "find", "wc",
             "which", "diff", "stat", "du", "cd", "true"}
READ_ONLY_GIT = {"log", "status", "diff", "show", "ls-files", "rev-parse",
                 "branch", "blame", "grep"}


def frontmatter(text):
    if not text.startswith("---\n"):
        return ""
    end = text.find("\n---", 4)
    return text[4:end] if end != -1 else ""


def allowed_patterns(text):
    for line in frontmatter(text).splitlines():
        if line.startswith("allowed-tools:"):
            return [m.strip() for m in re.findall(r"Bash\(([^)]*)\)", line)]
    return []


def segments(command):
    lexer = shlex.shlex(command, posix=True, punctuation_chars=True)
    lexer.whitespace_split = True
    current = []
    for token in lexer:
        if token in OPERATORS:
            if current:
                yield current
            current = []
        else:
            current.append(token)
    if current:
        yield current


def not_allowed(command, patterns):
    bad = []
    for seg in segments(command):
        words = [w for w in seg if not re.fullmatch(r"\d*[<>].*", w)]
        if not words:
            continue
        prog = words[0]
        if prog in READ_ONLY:
            continue
        if prog == "git" and len(words) > 1 and words[1] in READ_ONLY_GIT:
            continue
        text = " ".join(words)
        if any(fnmatch.fnmatchcase(text, p) or p == prog for p in patterns):
            continue
        bad.append(prog)
    return bad


def git(repo, *args):
    env = dict(os.environ, GIT_AUTHOR_NAME="t", GIT_AUTHOR_EMAIL="t@t",
               GIT_COMMITTER_NAME="t", GIT_COMMITTER_EMAIL="t@t")
    subprocess.run(["git", *args], cwd=repo, env=env, check=True,
                   stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)


def make_repos(base):
    empty = base / "empty"
    empty.mkdir()
    git(empty, "init", "-q")
    full = base / "populated"
    files = {
        "AGENTS.md": "# Agents\n\nRun `make test`.\n",
        "CLAUDE.md": "@AGENTS.md\n",
        "package.json": '{"scripts": {"test": "node t.js", "release": "x"}, "workspaces": ["a"]}\n',
        "Cargo.toml": "[package]\nname = \"x\"\n",
        "Makefile": "test:\n\techo ok\n",
        ".github/workflows/ci.yml": "on: [pull_request]\njobs:\n  t:\n    if: always()\n    runs-on: ubuntu-latest\n    steps: []\n",
        ".claude/settings.json": '{"permissions": {"deny": []}}\n',
        "docs/HANDOFF.yaml": "goal: x\n",
    }
    for name, body in files.items():
        path = full / name
        path.parent.mkdir(parents=True, exist_ok=True)
        path.write_text(body)
    git(full, "init", "-q")
    git(full, "add", "-A")
    git(full, "commit", "-q", "-m", "init")
    return [empty, full]


def main():
    if not shutil.which("bash"):
        print("FAIL: bash not found; Claude Code runs injections with bash")
        return 1
    skills = sorted(ROOT.glob("plugins/*/skills/*/SKILL.md"))
    if not skills:
        print("FAIL: no plugins/*/skills/*/SKILL.md found")
        return 1
    failures, count = [], 0
    with tempfile.TemporaryDirectory() as tmp:
        repos = make_repos(Path(tmp))
        for skill in skills:
            text = skill.read_text()
            patterns = allowed_patterns(text)
            plugin_root = skill.parents[2]
            env = dict(os.environ, CLAUDE_PLUGIN_ROOT=str(plugin_root),
                       CLAUDE_SKILL_DIR=str(skill.parent))
            for lineno, line in enumerate(text.splitlines(), 1):
                for command in INJECTION.findall(line):
                    count += 1
                    where = f"{skill.relative_to(ROOT)}:{lineno}"
                    bad = not_allowed(command, patterns)
                    if bad:
                        failures.append(f"{where}: needs a permission prompt for {', '.join(bad)} "
                                        f"(add it to allowed-tools): {command}")
                    for repo in repos:
                        try:
                            rc = subprocess.run(["bash", "-c", command], cwd=repo, env=env,
                                                stdin=subprocess.DEVNULL, stdout=subprocess.DEVNULL,
                                                stderr=subprocess.DEVNULL, timeout=30).returncode
                        except subprocess.TimeoutExpired:
                            rc = "timeout"
                        if rc != 0:
                            failures.append(f"{where}: exit {rc} in the {repo.name} repo "
                                            f"(append || true): {command}")
    for failure in failures:
        print("FAIL:", failure)
    if failures:
        print("A failed injection aborts the whole skill; every !`command` must exit 0 without a prompt.")
        return 1
    print(f"skill-injections: OK ({count} commands, {len(skills)} files, 2 repos)")
    return 0


if __name__ == "__main__":
    sys.exit(main())
