#!/usr/bin/env node
// What earlier runs learned and nobody saved yet: failure patterns and flows (Node 18+, no dependencies).
//
//   node remember.mjs list --repo DIR
//   node remember.mjs save ID... --repo DIR [--checkout DIR]
//
// list: reads the report.json of every run in <repo>/.device-test/runs and prints
//   issues: known_issue_proposals that .device-test/known-issues.md does not have yet;
//   flows: promotable_flows with a passed scenario that are not in flowsDir yet (the newest version of each file);
//   open: scenarios of the last 5 runs whose newest result is failed, flaky or not_run;
//   session: the newest login flow that passed, to start from instead of writing one (id "session" when flowsDir lacks
//   it). File paths are relative to "dir".
// save (only after the user said yes to these ids): appends issues to known-issues.md; copies flows with the subflows
//   they run into flowsDir (of --checkout, default --repo), without their "draft", "retry-of" and "fixes" lines, and
//   lists them in app-map.json. It never overwrites a file: a different file of that name refuses the flow.
// Prints JSON. Exit 1 on a real error, 2 on usage.
import { existsSync, mkdirSync, readFileSync, readdirSync, writeFileSync } from 'node:fs';
import { createHash } from 'node:crypto';
import { basename, dirname, join, relative, resolve, sep } from 'node:path';
import { fileURLToPath } from 'node:url';
import { flowHash, flowMeta, subflows } from './report.mjs';

const out = (o) => console.log(JSON.stringify(o));
const fail = (msg, code = 1) => {
  out({ error: msg });
  process.exit(code);
};
process.on('uncaughtException', (e) => fail(e.message));

const [cmd, ...rest] = process.argv.slice(2);
if (!cmd || cmd === '--help' || cmd === '-h' || rest.includes('--help')) {
  const lines = readFileSync(fileURLToPath(import.meta.url), 'utf8').split('\n').slice(1);
  console.log(lines.slice(0, lines.findIndex((l) => !l.startsWith('//'))).join('\n').replace(/^\/\/ ?/gm, ''));
  process.exit(0);
}
if (!['list', 'save'].includes(cmd)) fail(`unknown subcommand: ${cmd}`, 2);
const o = {}, ids = [];
for (let i = 0; i < rest.length; i++) {
  if (['--repo', '--checkout'].includes(rest[i])) {
    const v = rest[i + 1];
    if (!v || v.startsWith('--')) fail(`${rest[i]} needs a value`, 2);
    o[rest[i++].slice(2)] = v;
  } else if (cmd === 'save' && !rest[i].startsWith('--')) ids.push(...rest[i].split(',').filter(Boolean));
  else fail(`unknown argument: ${rest[i]}`, 2);
}
if (!o.repo) fail('--repo is required', 2);
if (cmd === 'save' && !ids.length) fail('save needs the ids that list printed', 2);

const repo = resolve(o.repo);
const checkout = resolve(o.checkout ?? o.repo);
const dir = join(repo, '.device-test');
const json = (p) => (existsSync(p) ? JSON.parse(readFileSync(p, 'utf8')) : null);
const flowsDir = resolve(checkout, json(join(dir, 'config.json'))?.flowsDir ?? '.maestro');
if (flowsDir !== checkout && !flowsDir.startsWith(checkout + sep)) fail('flowsDir leaves the repository');
const issuesFile = join(dir, 'known-issues.md');
const id = (kind, text) => `${kind}-${createHash('sha256').update(text).digest('hex').slice(0, 5)}`;
const plain = (t) => t.toLowerCase().replace(/[^\p{L}\p{N}]+/gu, ' ').trim();
const posixRel = (from, to) => relative(from, to).split(sep).join('/');
const here = (p) => (p ? posixRel(dir, p) : null);

// Newest first. A run without a readable report.json (stopped early, still running) has nothing to offer.
const runsDir = join(dir, 'runs');
const runs = (existsSync(runsDir) ? readdirSync(runsDir) : [])
  .map((name) => {
    try {
      return { name, path: join(runsDir, name), report: json(join(runsDir, name, 'report.json')) };
    } catch {
      return { name, report: null };
    }
  })
  .filter((r) => r.report)
  .sort((a, b) => (Date.parse(b.report.started_at) || 0) - (Date.parse(a.report.started_at) || 0));

// ---------- issues ----------
const titleOf = (t) => (t.match(/^\s*#+\s*(.+)$/m)?.[1] ?? t.split(/\.\s|\n|\s(?=Symptom:)/)[0]).replace(/\.$/, '').trim();
const known = new Set((existsSync(issuesFile) ? readFileSync(issuesFile, 'utf8') : '').split('\n').filter((l) => /^#{2,}\s/.test(l)).map((l) => plain(l)));
const issues = new Map();
for (const r of runs)
  for (const text of r.report.known_issue_proposals ?? []) {
    const title = titleOf(text);
    const key = plain(title);
    if (!key || known.has(key) || issues.has(key)) continue;
    issues.set(key, { id: id('issue', key), title, text, run: r.name, date: r.report.started_at?.slice(0, 10) ?? null });
  }
function entry(i) {
  if (/^\s*#+\s/.test(i.text)) return i.text.trim().replace(/^#+\s*/, '### ') + (/seen:/i.test(i.text) ? '' : `\n- Seen: ${i.run} (${i.date})`);
  const parts = i.text.slice(i.text.indexOf(i.title) + i.title.length).replace(/^\.\s*/, '').split(/\s*\b(?=(?:Symptom|Class|Why|Fix|Prevention|Seen):)/).map((x) => x.trim()).filter(Boolean);
  if (!parts.some((x) => x.startsWith('Seen:'))) parts.push(`Seen: ${i.run} (${i.date})`);
  return [`### ${i.title}`, ...parts.map((x) => `- ${x}`)].join('\n');
}

// ---------- flows ----------
const inRun = (r, p) => {
  const f = resolve(r.path, p);
  return f.startsWith(join(r.path, 'flows') + sep) && existsSync(f) ? f : null;
};
const saved = new Set((existsSync(flowsDir) ? readdirSync(flowsDir, { recursive: true }) : []).map(String).filter((f) => /\.ya?ml$/.test(f)).map((f) => flowHash(join(flowsDir, f))));
const flows = new Map();
const seenFlow = new Set();
for (const r of runs)
  for (const p of r.report.promotable_flows ?? []) {
    const file = inRun(r, p);
    const s = (r.report.scenarios ?? []).find((x) => x.flow === p && x.result === 'passed');
    if (!file || !s || seenFlow.has(basename(p))) continue;
    seenFlow.add(basename(p));
    if (saved.has(flowHash(file))) continue;
    flows.set(id('flow', p + flowHash(file)), { file, run: r.name, runPath: r.path, title: s.title, area: s.area, covers: s.covers, condition: s.variant ?? undefined });
  }

// ---------- open scenarios, login flow ----------
const open = [];
const seenScenario = new Set();
for (const r of runs.slice(0, 5))
  for (const s of r.report.scenarios ?? []) {
    if (seenScenario.has(s.id)) continue;
    seenScenario.add(s.id);
    if (['failed', 'flaky', 'not_run'].includes(s.result)) open.push({ id: s.id, title: s.title, result: s.result, class: s.class ?? null, run: r.name, flow: here(inRun(r, s.flow ?? '')), actual: s.actual?.slice(0, 160) });
  }
let session = null;
for (const r of runs) {
  const p = json(join(r.path, 'summary.json'))?.platforms?.find((x) => !x.tag && x.session?.flow && /^passed/.test(x.session.smoke));
  const file = p && inRun(r, p.session.flow);
  if (file) {
    session = { file: here(file), run: r.name };
    if (!saved.has(flowHash(file))) {
      session.id = 'session';
      flows.set('session', { file, runPath: r.path });
    }
    break;
  }
}

if (cmd === 'list') {
  const top = (xs, n) => ({ items: xs.slice(0, n), ...(xs.length > n ? { more: xs.length - n } : {}) });
  out({
    dir,
    issues: top([...issues.values()], 15),
    flows: top([...flows].filter(([k]) => k !== 'session').map(([k, f]) => ({ id: k, file: here(f.file), area: f.area, title: f.title, condition: f.condition, covers: f.covers?.slice(0, 160) })), 15),
    open: top(open, 10),
    session,
  });
  process.exit(0);
}

// ---------- save ----------
const res = { issues: [], flows: [], app_map: [], refused: [] };
const byId = new Map([...issues.values()].map((i) => [i.id, i]));
for (const x of ids) if (!byId.has(x) && !flows.has(x)) res.refused.push({ id: x, reason: 'no such id (run list again; saved items are not listed)' });

const chosen = ids.map((x) => byId.get(x)).filter(Boolean);
if (chosen.length) {
  const before = existsSync(issuesFile) ? readFileSync(issuesFile, 'utf8').trimEnd() : '# Known issues\n\nFailure patterns of this app for device-test: symptom, class, fix.';
  writeFileSync(issuesFile, [before, ...chosen.map(entry)].join('\n\n') + '\n');
  res.issues = chosen.map((i) => i.title);
}

for (const x of ids.filter((k) => flows.has(k))) {
  const f = flows.get(x);
  const root = join(f.runPath, 'flows');
  // The flow and everything it runs, each at the same place under flowsDir.
  const need = new Set();
  const collect = (p) => {
    if (need.has(p) || !existsSync(p)) return;
    need.add(p);
    for (const q of subflows(readFileSync(p, 'utf8'))) collect(resolve(dirname(p), q));
  };
  collect(f.file);
  const outside = [...need].find((p) => !p.startsWith(root + sep));
  const broken = [...need].find((p) => readFileSync(p, 'utf8').includes('[REDACTED:'));
  const target = (p) => join(flowsDir, relative(root, p));
  const conflict = [...need].find((p) => existsSync(target(p)) && flowHash(target(p)) !== flowHash(p));
  const reason = outside ? `it runs a file outside the run's flows/: ${basename(outside)}` : broken ? `${basename(broken)} contains a redacted secret value` : conflict ? `${posixRel(checkout, target(conflict))} exists with other content: ask the user, then copy by hand under a new name` : null;
  if (reason) {
    res.refused.push({ id: x, reason });
    continue;
  }
  const also = [];
  for (const p of need) {
    const to = target(p);
    if (existsSync(to)) continue;
    let text = readFileSync(p, 'utf8').replace(/^#\s*device-test\s+(draft|retry-of|fixes):.*\n/gm, '');
    if (x !== 'session' && p === f.file && !/runFlow:.*session/.test(text) && /stopApp:\s*false/.test(text)) text = text.replace(/^---\s*$/m, '# Needs the running app, signed in: run the login flow first (device-test: --session).\n---');
    if (p === f.file && f.condition) text = text.replace(/^---\s*$/m, `# device-test condition: ${f.condition}\n---`);
    mkdirSync(dirname(to), { recursive: true });
    writeFileSync(to, text);
    if (p !== f.file) also.push(posixRel(checkout, to));
  }
  const path = posixRel(checkout, target(f.file));
  res.flows.push({ from: posixRel(repo, f.file), to: path, ...(also.length ? { also } : {}) });

  // app-map.json: add the flow to its area, as a small text edit so the file keeps its formatting.
  const mapFile = join(dir, 'app-map.json');
  const area = f.area ?? flowMeta(readFileSync(f.file, 'utf8')).area;
  const map = json(mapFile);
  const a = map?.areas?.find((y) => y.id === area);
  if (!a || (a.flows ?? []).includes(path)) continue;
  const want = structuredClone(map);
  (want.areas.find((y) => y.id === area).flows ??= []).push(path);
  const text = readFileSync(mapFile, 'utf8');
  const start = text.search(new RegExp(`"id"\\s*:\\s*${JSON.stringify(area)}`));
  const list = /("flows"\s*:\s*\[)([^\]]*?)(\s*\])/g;
  list.lastIndex = Math.max(0, start);
  const m = list.exec(text);
  let edited = m ? `${text.slice(0, m.index)}${m[1]}${m[2]}${m[2].trim() ? ', ' : ''}${JSON.stringify(path)}${m[3]}${text.slice(m.index + m[0].length)}` : '';
  try {
    if (JSON.stringify(JSON.parse(edited)) !== JSON.stringify(want)) edited = '';
  } catch {
    edited = '';
  }
  writeFileSync(mapFile, edited || JSON.stringify(want, null, 2) + '\n');
  res.app_map.push(`${area}: ${path}`);
}
out(res);
if (!res.issues.length && !res.flows.length) process.exit(1);
