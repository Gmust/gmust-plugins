#!/bin/sh
# device-test ships the files an eval pass ran on. ../evaluated-files.sha256 is
# the list of SHA-256 sums taken before the first eval of that pass. This fails
# when a listed file is missing or differs, when a file in the skill's SKILL.md,
# steps/, scripts/ or references/ is not listed, when a script the steps start
# directly is not executable, and when a script does not parse or exits non-zero
# on --help. Sums are taken with CR bytes removed: the .ps1 files are checked
# out with CRLF.
#
# After a new eval pass on changed files: sh tests/skill-files.test.sh --write
cd "$(dirname "$0")/.." || exit 1
skill=skills/device-test
list=evaluated-files.sha256

if command -v sha256sum >/dev/null 2>&1; then
  sum() { tr -d '\r' < "$1" | sha256sum | cut -d' ' -f1; }
elif command -v shasum >/dev/null 2>&1; then
  sum() { tr -d '\r' < "$1" | shasum -a 256 | cut -d' ' -f1; }
else
  echo "FAIL: neither sha256sum nor shasum found"
  exit 1
fi

files() {
  for f in "$skill"/SKILL.md "$skill"/steps/* "$skill"/scripts/* "$skill"/references/*; do
    [ -f "$f" ] && echo "${f#"$skill"/}"
  done
}

if [ "${1:-}" = "--write" ]; then
  files | while read -r rel; do
    printf '%s  %s\n' "$(sum "$skill/$rel")" "$rel"
  done > "$list"
  echo "skill-files: wrote $list ($(wc -l < "$list" | tr -d ' ') files)"
  exit 0
fi

fail=0
bad() { echo "FAIL: $1"; fail=1; }

[ -f "$list" ] || { echo "FAIL: $list is missing"; exit 1; }
n=0
while read -r want rel; do
  [ -n "$want" ] || continue
  n=$((n + 1))
  if [ ! -f "$skill/$rel" ]; then
    bad "$rel is listed in $list but missing"
  elif [ "$(sum "$skill/$rel")" != "$want" ]; then
    bad "$rel differs from the file the evals ran on"
  fi
done < "$list"
[ "$n" -gt 0 ] || bad "$list lists no files"

for rel in $(files); do
  awk -v p="$rel" '$2 == p { found = 1 } END { exit !found }' "$list" || bad "$rel is not listed in $list"
done

if [ "$fail" -ne 0 ]; then
  echo "A skill file changed since the eval pass. Run the evals on the new files, then: sh tests/skill-files.test.sh --write"
fi

# The steps start these four as <skill>/scripts/<name>, without an interpreter.
for s in boot-android.sh boot-ios.sh doctor.sh run-platform.sh; do
  [ -x "$skill/scripts/$s" ] || bad "scripts/$s is not executable"
done

for f in "$skill"/scripts/*.sh; do
  bash -n "$f" 2>/dev/null || bad "bash -n ${f#"$skill"/}"
  bash "$f" --help >/dev/null 2>&1 || bad "${f#"$skill"/} --help exits non-zero"
done

if command -v node >/dev/null 2>&1; then
  for f in "$skill"/scripts/*.mjs; do
    node --check "$f" 2>/dev/null || bad "node --check ${f#"$skill"/}"
    node "$f" --help >/dev/null 2>&1 || bad "${f#"$skill"/} --help exits non-zero"
  done
  for f in "$skill"/references/*.json; do
    node -e 'JSON.parse(require("fs").readFileSync(process.argv[1], "utf8"))' "$f" 2>/dev/null || bad "${f#"$skill"/} is not valid JSON"
  done
else
  echo "skill-files: node not found, .mjs and .json checks skipped"
fi

# Parsed only: nothing here runs them. GitHub's Ubuntu and macOS runners have pwsh.
if command -v pwsh >/dev/null 2>&1; then
  for f in "$skill"/scripts/*.ps1; do
    F="$f" pwsh -NoProfile -Command '$e = $null; [void][System.Management.Automation.Language.Parser]::ParseFile((Resolve-Path $env:F).Path, [ref]$null, [ref]$e); $e | ForEach-Object { $_.ToString() }; exit $e.Count' || bad "${f#"$skill"/} does not parse"
  done
else
  echo "skill-files: pwsh not found, .ps1 files not parsed"
fi

[ "$fail" -eq 0 ] || exit 1
echo "skill-files: OK ($n files)"
