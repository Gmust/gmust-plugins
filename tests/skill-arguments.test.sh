#!/bin/sh
# Claude Code replaces $0, $1, ... in a SKILL.md with the skill's arguments,
# inside code blocks too, so a literal $N breaks the command it is part of
# (task-loop 1.1.1's awk timing table). $ARGUMENTS is the intended placeholder
# and passes. An escaped \$1 fails too: the docs don't say it holds in code.
cd "$(dirname "$0")/.." || exit 1

set -- plugins/*/skills/*/SKILL.md
if [ ! -f "$1" ]; then
  echo "FAIL: no plugins/*/skills/*/SKILL.md found"
  exit 1
fi

grep -nE '[$][0-9]' "$@"
case $? in
  0)
    echo "FAIL: \$N in a SKILL.md is replaced by the skill's arguments; pass values as awk operands (read through ARGV), or move the code to a script"
    exit 1
    ;;
  1)
    echo "skill-arguments: OK ($# files)"
    ;;
  *)
    echo "FAIL: grep error"
    exit 1
    ;;
esac
