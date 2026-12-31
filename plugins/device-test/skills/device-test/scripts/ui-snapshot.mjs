#!/usr/bin/env node
// Filtered UI hierarchy: one line per meaningful element (id, text, label, hint, role, bounds, flags).
// Cross-platform (Node 18+). Prints JSON on stdout; exit 1 on a real error ({"error":...}), 2 on bad usage.
import { spawnSync } from 'node:child_process';
import { readFileSync, writeFileSync } from 'node:fs';

const USAGE = `Usage: node ui-snapshot.mjs [--device ID] [--all] [--raw FILE] [--input FILE]

  --device ID   adb serial or simulator UDID (passed to \`maestro --device ID hierarchy\`)
  --all         keep system UI (status bar) and elements without id/text/label/hint
  --raw FILE    also save the unfiltered hierarchy JSON to FILE (evidence; do not read it)
  --input FILE  filter a saved hierarchy JSON instead of calling maestro
  --secrets A,B replace the values of these env vars with [REDACTED:NAME] in the output (use config auth.secrets)

Output: {"device","platform","count","elements":[...]} with one element per line:
  {"id","text","label","hint","role","bounds":[x1,y1,x2,y2],"flags":[...]} (empty fields omitted)
Android: id = resource-id (testID), role = widget class. iOS: id = accessibilityIdentifier (testID), label = accessibility label.`;

const args = process.argv.slice(2);
const flag = (n) => args.includes(n);
const opt = (n) => (args.includes(n) ? args[args.indexOf(n) + 1] : undefined);
const fail = (msg, code = 1) => {
  console.log(JSON.stringify({ error: msg }));
  process.exit(code);
};
// Any uncaught error still ends as one JSON line on stdout (v1 B2), never a stack trace.
process.on('uncaughtException', (e) => fail(e.message));
process.on('unhandledRejection', (e) => fail(e instanceof Error ? e.message : String(e)));
if (flag('--help') || flag('-h')) {
  console.log(USAGE);
  process.exit(0);
}
const known = new Set(['--device', '--all', '--raw', '--input', '--secrets']);
for (let i = 0; i < args.length; i++) {
  if (!known.has(args[i])) fail(`unknown argument: ${args[i]}`, 2);
  if (args[i] !== '--all' && (i + 1 >= args.length || args[i + 1].startsWith('--'))) fail(`${args[i]} needs a value`, 2);
  if (args[i] !== '--all') i++;
}

const device = opt('--device');
let raw;
if (opt('--input')) {
  try {
    raw = readFileSync(opt('--input'), 'utf8');
  } catch (e) {
    fail(`cannot read --input: ${e.message}`);
  }
} else {
  const cmd = ['hierarchy'];
  if (device) cmd.unshift('--device', device);
  const r = spawnSync('maestro', cmd, { encoding: 'utf8', maxBuffer: 64 * 1024 * 1024, shell: process.platform === 'win32' });
  if (r.error) fail(`cannot run maestro: ${r.error.message}`);
  if (r.status !== 0) fail(`maestro hierarchy exited ${r.status}: ${(r.stderr || r.stdout).trim().split('\n').slice(-3).join(' | ')}`);
  raw = r.stdout;
}
const start = raw.indexOf('{');
if (start < 0) fail('no JSON in maestro hierarchy output');
let tree;
try {
  tree = JSON.parse(raw.slice(start));
} catch (e) {
  fail(`cannot parse hierarchy JSON: ${e.message}`);
}
if (opt('--raw')) writeFileSync(opt('--raw'), JSON.stringify(tree));

const nodes = [];
(function walk(n) {
  if (n.attributes) nodes.push(n.attributes);
  for (const c of n.children ?? []) walk(c);
})(tree);

const platform = nodes.some((a) => 'class' in a) ? 'android' : 'ios';
const parseBounds = (b) => (b?.match(/-?\d+/g) ?? []).map(Number);
const screenH = Math.max(0, ...nodes.map((a) => parseBounds(a.bounds)[3] ?? 0));
const statusBand = screenH * 0.06; // status bar: top ~6% of the screen

const keepAll = flag('--all');
const seen = new Set();
const elements = [];
for (const a of nodes) {
  const bounds = parseBounds(a.bounds);
  if (bounds.length !== 4 || bounds[2] <= bounds[0] || bounds[3] <= bounds[1]) continue;
  const id = a['resource-id'] || '';
  const text = a.text || a.value || '';
  const label = a.accessibilityText && a.accessibilityText !== text ? a.accessibilityText : '';
  const hint = a.hintText && a.hintText !== text ? a.hintText : '';
  const clickable = a.clickable === 'true';
  if (!keepAll) {
    const frameworkId = id.startsWith('android:id/') || id.startsWith('com.android.systemui:');
    if (!text && !label && !hint && !clickable && (!id || frameworkId)) continue;
    if (id.startsWith('com.android.systemui:') || bounds[3] <= statusBand) continue;
  }
  const el = {};
  if (id) el.id = id;
  if (text) el.text = text;
  if (label) el.label = label;
  if (hint) el.hint = hint;
  if (a.class) el.role = a.class.split('.').pop();
  el.bounds = bounds;
  const flags = [];
  if (clickable) flags.push('clickable');
  if (a.enabled === 'false') flags.push('disabled');
  for (const f of ['focused', 'checked', 'selected']) if (a[f] === 'true') flags.push(f);
  if (flags.length) el.flags = flags;
  const key = JSON.stringify(el);
  if (seen.has(key)) continue;
  seen.add(key);
  elements.push(el);
}

const secrets = (opt('--secrets') ?? '').split(/[\s,]+/).filter(Boolean)
  .map((n) => [n, process.env[n]]).filter(([, v]) => v);
// Case-insensitive like the run-directory sweeps; values shorter than 4 characters only exactly.
const redact = (t) =>
  secrets.reduce((acc, [n, v]) => acc.replace(new RegExp(v.replace(/[.*+?^${}()|[\]\\]/g, '\\$&'), v.length < 4 ? 'g' : 'gi'), `[REDACTED:${n}]`), t);
for (const el of elements) for (const k of ['id', 'text', 'label', 'hint']) if (el[k]) el[k] = redact(el[k]);
const head = JSON.stringify({ device: device ?? null, platform, count: elements.length }).slice(0, -1);
console.log(`${head},"elements":[\n${elements.map((e) => JSON.stringify(e)).join(',\n')}\n]}`);
