#!/usr/bin/env bash
# Device-free checks of the fixes in device-test 1.4.2: secret values that a file format escapes, a sweep that cannot
# finish, and scenario flows with "smoke" in their name. maestro and adb are stubs; it needs bash, node and git.
# Usage: redaction.test.sh [WORKDIR]   Exit 0 only when every check passes. Not as root: it uses unreadable files.
set -u
SKILL=$(cd "$(dirname "$0")/../skills/device-test" && pwd -P); S="$SKILL/scripts"
W=${1:-$(mktemp -d "${TMPDIR:-/tmp}/redaction.XXXXXX")}; mkdir -p "$W"; W=$(cd "$W" && pwd -P)
P=0; F=0
is() { if [ "$2" = "$3" ]; then P=$((P+1)); echo "PASS $1"; else F=$((F+1)); echo "FAIL $1: got '$2', want '$3'"; fi; }
J() { node -e 'const o=JSON.parse(require("fs").readFileSync(process.argv[1],"utf8"));let v;try{v=eval("o"+process.argv[2])}catch(e){v="ERR "+e.message}console.log(typeof v==="string"?v:JSON.stringify(v)??"")' "$1" "$2"; }
B="$W/bin"; mkdir -p "$B" "$W/sdk/platform-tools"; export PATH="$B:$PATH" ANDROID_HOME="$W/sdk"
printf '#!/bin/sh\necho device\n' > "$W/sdk/platform-tools/adb"

# Every way a tool may write a value into a file. Made-up values with the characters that get escaped.
export FAKE_PW=$'Zq"7\\k&9<w\'x>/p \xc3\xa9\nend' FAKE_MAIL='kate+qa@example.test' FAKE_PIN='a&b'
cat > "$W/forms.cjs" <<'X'
const json = (v) => JSON.stringify(v).slice(1, -1);
const xml = (v, q = '&apos;') => v.replace(/&/g, '&amp;').replace(/</g, '&lt;').replace(/>/g, '&gt;').replace(/"/g, '&quot;').replace(/'/g, q);
const u = (c) => '\\u' + c.charCodeAt(0).toString(16).padStart(4, '0');
exports.forms = {
  raw: (v) => v, json, xml,
  'xml, numeric': (v) => xml(v, '&#39;').replace(/\n/g, '&#xA;'),
  'xml, only & and < escaped': (v) => v.replace(/&/g, '&amp;').replace(/</g, '&lt;'),
  'json, ascii only': (v) => json(v).replace(/[^\x20-\x7e]/g, u),
  'json, html-safe': (v) => json(v).replace(/[&<>'=]/g, u),
  'json with \\/': (v) => json(v).replace(/\//g, '\\/'),
  'json inside json': (v) => json(json(v)),
  url: encodeURIComponent,
  'form body': (v) => new URLSearchParams({ v }).toString().slice(2),
  'json, upper case': (v) => json(v.replace(/[a-z]/g, (c) => c.toUpperCase())),
};
exports.names = ['FAKE_PW', 'FAKE_MAIL', 'FAKE_PIN'];
// The forms still readable in a file, as "<secret> <form>".
exports.left = (text) => exports.names.flatMap((n) => Object.entries(exports.forms).filter(([k, f]) => !(n === 'FAKE_PIN' && k.endsWith('upper case')) && text.includes(f(process.env[n]))).map(([k]) => `${n} ${k}`));
X
cat > "$W/leaks.cjs" <<'X'
const { left } = require('./forms.cjs'), { readdirSync, readFileSync, statSync } = require('node:fs'), { join } = require('node:path');
const walk = (p) => (statSync(p).isFile() ? [p] : readdirSync(p).flatMap((c) => walk(join(p, c))));
console.log([...new Set(process.argv.slice(2).flatMap(walk).flatMap((f) => left(readFileSync(f, 'utf8'))))].join(', '));
X
# The stub writes what Maestro writes: junit XML and a commands.json per flow, with the typed values in them. A flow
# that contains "Wrong" fails.
cat > "$B/maestro" <<X
#!/usr/bin/env node
const { forms, names } = require('$W/forms.cjs'), fs = require('node:fs'), path = require('node:path');
X
cat >> "$B/maestro" <<'X'
const a = process.argv.slice(2), after = (n) => a[a.indexOf(n) + 1];
const flows = a.slice(a.indexOf('test') + 1, a.indexOf('--format')), art = after('--test-output-dir');
const secret = Object.fromEntries(names.map((n) => [n, process.env[n]]));
const cases = flows.map((f) => {
  const text = fs.readFileSync(f, 'utf8'), name = /^name: *(.*)$/m.exec(text)?.[1] ?? path.basename(f, '.yaml'), bad = /Wrong/.test(text);
  const d = path.join(art, '2026-01-01_000000', name); fs.mkdirSync(path.join(d, 'logs'), { recursive: true });
  fs.writeFileSync(path.join(d, 'commands.json'), JSON.stringify(names.map((n) => ({ command: { inputTextCommand: { text: secret[n] } }, metadata: { status: 'COMPLETED', duration: 5 } })), null, 2));
  fs.writeFileSync(path.join(d, 'logs', 'maestro.log'), names.flatMap((n) => Object.values(forms).map((g) => `[${g(secret[n])}]`)).join('\n'));
  return `<testcase name="${name}" file="${path.basename(f)}" time="1.0" status="${bad ? 'ERROR' : 'SUCCESS'}">${bad ? `<failure>Assertion is false: ${names.map((n) => forms.xml(secret[n])).join(' ')} is visible</failure>` : ''}</testcase>`;
});
fs.mkdirSync(path.dirname(after('--output')), { recursive: true });
fs.writeFileSync(after('--output'), `<?xml version="1.0"?><testsuites><testsuite>\n${cases.join('\n')}\n</testsuite></testsuites>`);
if (process.env.STUB_LOCKED) { const p = path.join(art, '0-locked.log'); fs.writeFileSync(p, secret.FAKE_MAIL); fs.chmodSync(p, 0); }
process.exit(cases.some((c) => c.includes('ERROR')) ? 1 : 0);
X
chmod +x "$B/maestro" "$W/sdk/platform-tools/adb"
SECRETS=FAKE_PW,FAKE_MAIL,FAKE_PIN
flow() { mkdir -p "$(dirname "$1")"; printf 'appId: a\nname: %s\n%s---\n- launchApp:\n    stopApp: false\n- tapOn: "%s"\n' "$2" "${4:-}" "$3" > "$1"; }
RP() { local r=$1; shift; "$S/run-platform.sh" --platform android --device e --run "$r" "$@" > "$W/last.json" 2>&1; }
run() { echo "$W/$1/.device-test/runs/r"; }

# ===== 1. A secret value stays readable in no form a file format gives it =====
r=$(run a); flow "$r/flows/subflows/session.yaml" session Open; flow "$r/flows/pay.yaml" Pay Wrong
RP "$r" --session "$r/flows/subflows/session.yaml" --secrets $SECRETS "$r/flows/pay.yaml"
is "pipeline: no form of a value is left" "$(node "$W/leaks.cjs" "$r")" ""
c="$r/artifacts/android/2026-01-01_000000/Pay/commands.json"
is "pipeline: commands.json is still JSON, with the names" "$(J "$c" '.map(c=>c.command.inputTextCommand.text).join()')" "[REDACTED:FAKE_PW],[REDACTED:FAKE_MAIL],[REDACTED:FAKE_PIN]"
is "pipeline: the failure message in summary.json too" "$(J "$r/logs/android/summary.json" '.flows[0].failure_message')" "Assertion is false: [REDACTED:FAKE_PW] [REDACTED:FAKE_MAIL] [REDACTED:FAKE_PIN] is visible"

# By hand, after the pipelines: build sweeps the whole run directory.
node -e 'const {forms,names}=require(process.argv[1]+"/forms.cjs");require("fs").writeFileSync(process.argv[2],names.flatMap(n=>Object.values(forms).map(g=>"<"+g(process.env[n])+">")).join("\n"))' "$W" "$r/logs/by-hand.log"
n=$(wc -l < "$r/logs/by-hand.log"); echo 'Zq"7 and k&9, kate qa@example.test, A&B, a and b' > "$r/plan.md"; cp "$r/plan.md" "$W/plan.before"
cp "$r/logs/by-hand.log" "$W/by-hand.log"
node "$S/report.mjs" build "$r" --secrets $SECRETS > /dev/null
is "build: no form of a value is left" "$(node "$W/leaks.cjs" "$r")" ""
is "build: the text around the values stays" "$(grep -c '^<\[REDACTED:FAKE_[A-Z]*\]>$' "$r/logs/by-hand.log")" 35
is "build: text that only resembles a value stays" "$(cmp "$r/plan.md" "$W/plan.before" && echo same)" same
is "build: a short value is not matched in another letter case" "$(tail -1 "$r/logs/by-hand.log")" "<A&B>"

# The same sweep as a command, for what was run by hand (step 7).
mkdir -p "$W/hand"; cp "$W/by-hand.log" "$W/hand/x.log"
o=$(node "$S/report.mjs" redact --secrets $SECRETS "$W/hand" "$W/not-there" 2>&1); is "redact: exit 0, counts" "$? $(echo "$o" | grep -c '"files_checked":1,"files_redacted":1')" "0 1"
is "redact: no form of a value is left" "$(node "$W/leaks.cjs" "$W/hand")" ""
is "redact: prints no value" "$(printf %s "$o" > "$W/o.txt"; node "$W/leaks.cjs" "$W/o.txt")" ""
o=$(node "$S/report.mjs" redact --secrets FAKE_PW,NOT_SET "$W/hand"); is "redact: a name without a value is an error" "$? $(echo "$o" | grep -c 'no value in the environment.*NOT_SET')" "1 1"
node "$S/report.mjs" redact "$W/hand" > /dev/null; is "redact: without --secrets a usage error" $? 2
is "step 7 uses it, with no second copy of the sweep in the skill" "$(grep -c 'report.mjs redact --secrets' "$SKILL/steps/7-judge.md") $(grep -l 'perl -pi' "$SKILL"/steps/*.md "$S"/* | wc -l | tr -d ' ')" "1 0"

# A name list with spaces works, and a file that cannot be changed is an error that stops nothing else.
r=$(run spaces); flow "$r/flows/pay.yaml" Pay Wrong; RP "$r" --secrets "FAKE_PW, FAKE_MAIL ,FAKE_PIN" "$r/flows/pay.yaml"; rc=$?
is "pipeline: names with spaces between them" "$rc $(node "$W/leaks.cjs" "$r")" "0 "
node "$S/report.mjs" build "$r" --secrets "FAKE_PW, FAKE_MAIL" > /dev/null; is "build: the same" $? 0
cp "$W/by-hand.log" "$W/hand/x.log"; node "$S/report.mjs" redact --secrets "FAKE_PW, FAKE_MAIL, FAKE_PIN" "$W/hand" > /dev/null; is "redact: the same" "$? $(node "$W/leaks.cjs" "$W/hand")" "0 "
mkdir -p "$W/locked/a"; for f in a/1 b c; do cp "$W/by-hand.log" "$W/locked/$f"; done; chmod 0 "$W/locked/a" "$W/locked/b"
o=$(node "$S/report.mjs" redact --secrets $SECRETS "$W/locked"); rc=$?; chmod 700 "$W/locked/a"
is "redact: exit 1, names what it could not sweep" "$rc $(echo "$o" | grep -c '"error":.*locked/a.*locked/b')" "1 1"
is "redact: the other files are swept" "$(node "$W/leaks.cjs" "$W/locked/c")" ""
r=$(run locked); flow "$r/flows/pay.yaml" Pay Wrong; STUB_LOCKED=1 RP "$r" --secrets $SECRETS "$r/flows/pay.yaml"; rc=$?
is "pipeline: a file it cannot sweep makes it fail, with a note" "$rc $(J "$r/logs/android/summary.json" '.notes.filter(n=>/secrets were not redacted.*0-locked/.test(n)).length')" "1 1"
is "pipeline: the summary has no value" "$(node "$W/leaks.cjs" "$r/logs" "$r/junit")" ""
o=$(node "$S/report.mjs" build "$r"); is "build: refuses, no report" "$? $(echo "$o" | grep -c '"error":.*0-locked') $(ls "$r" | grep -c -E '^report|^summary')" "1 1 0"

# ===== 2. "smoke" in a flow's name does not take it out of the report =====
r=$(run b); flow "$r/flows/subflows/session.yaml" session Open; flow "$r/flows/checkout.yaml" "Checkout smoke" Wrong; flow "$r/flows/cart.yaml" "Cart smoke" Open
RP "$r" --session "$r/flows/subflows/session.yaml" "$r/flows/checkout.yaml" "$r/flows/cart.yaml"
RP "$r" --session "$r/flows/subflows/session.yaml" --baseline "$r/flows/checkout.yaml"
node "$S/report.mjs" build "$r" > /dev/null; d="$r/report.draft.json"
is "login: both are scenarios" "$(J "$d" '.scenarios.map(s=>s.id+" "+s.result+" "+s.attempts).join()')" "android-checkout failed 2,android-cart passed 1"
is "login: compared with the old code" "$(J "$d" '.scenarios[0]?.baseline')" pre-existing
is "login: a new one that passed can be saved" "$(J "$d" .promotable_flows)" '["flows/cart.yaml"]'
is "login: the session is the smoke check" "$(J "$d" '.platforms[0].smoke')" passed

# Without a login, step 5 lists flows/smoke.yaml first: that one is the smoke check and no scenario.
r=$(run c); flow "$r/flows/checkout.yaml" "Checkout smoke" Wrong; flow "$r/flows/smoke.yaml" "App starts" Open
RP "$r" "$r/flows/checkout.yaml" "$r/flows/smoke.yaml"
node "$S/report.mjs" build "$r" > /dev/null; d="$r/report.draft.json"
is "no login: flows/smoke.yaml is the smoke check, the other flow a scenario" "$(J "$d" '.platforms[0].smoke') $(J "$d" '.scenarios.map(s=>s.id+" "+s.result).join()')" "passed android-checkout failed"
is "no login: the smoke check is not offered for saving" "$(J "$d" .promotable_flows)" '[]'
is "step 5 names that file" "$(grep -c 'list `flows/smoke.yaml` first' "$SKILL/steps/5-plan.md")" 1

echo "$P passed, $F failed (work dir: $W)"; [ $F -eq 0 ]
