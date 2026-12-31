#!/usr/bin/env node
// Run bookkeeping for device-test (Node 18+, no dependencies). `node report.mjs <subcommand> --help` for details.
//
//   mark <run> <phase>=start|end[@ISO]... [--mode parallel|sequential] [--reason TEXT]
//   summarize <run> <platform> [--tag T]        (called by run-platform.sh)
//   wait <run> [--platforms android,ios] [--tag T] [--timeout SEC]
//   build <run> [--secrets A,B]
//   hash FLOW...                                (called by run-platform.sh)
//   redact --secrets A,B <path>...              (called by run-platform.sh)
//
// Prints JSON on stdout; exit 1 on a real error ({"error":...}), 2 on bad usage.
import { readFileSync, writeFileSync, existsSync, readdirSync, statSync, realpathSync } from 'node:fs';
import { join, relative, basename, dirname, resolve } from 'node:path';
import { createHash } from 'node:crypto';
import { fileURLToPath } from 'node:url';

const HELP = {
  mark: `node report.mjs mark <run> <phase>=start|end[@ISO]... [--mode parallel|sequential] [--reason TEXT]
  Records agent phases in <run>/timings.json (marks.<phase>.start|end, UTC ISO 8601; now when @ISO is left out).
  Phases: preflight (includes trust_gate), trust_gate, plan; report=end only to move the end of the run on purpose
  (build sets it once). --mode/--reason record a sequential run and why.`,
  summarize: `node report.mjs summarize <run> <platform> [--tag T]
  Called by run-platform.sh at its end: reads logs/<platform>/state[-T].tsv, the junit files and each attempt's
  commands.json, and writes logs/<platform>/summary[-T].json. Prints {"platform","summary","status",counts...}.`,
  wait: `node report.mjs wait <run> [--platforms android,ios] [--tag T] [--timeout SEC]
  Waits (default 1200 s) until every listed platform has logs/<platform>/summary[-T].json (run-platform.sh is done),
  then prints each platform's status, counts and session/smoke line. Exit 1 on timeout.`,
  build: `node report.mjs build <run> [--secrets A,B]
  Final step (run it after writing report.json, and again whenever report.json changes): redaction sweep of the whole
  run directory (plan.md, flows/, logs/, artifacts/, junit/, report.json, ...) for the secrets named by the pipelines'
  summaries, --secrets, and auth.secrets of <run>/../../config.json (.device-test/config.json); exit 1 with {"error"}
  and nothing written when one of them has no value in the environment. Then writes
  <run>/summary.json, <run>/timings.json and <run>/report.md. report.md's "Findings and verdict" section is rendered
  from report.json (status, status_reason, findings, scenarios, observations, open_questions, not_tested). The first
  build that finds report.json sets marks.report.end (the end of the run; later builds do not move it) and
  report.json duration_seconds = first phase start to that mark, plus timings; without report.json it writes
  report.draft.json (platforms and scenarios prefilled from summary.json and the flows' "# device-test" lines):
  a failure followed by a pass of the unchanged flow is class flaky, of a changed flow test_bug; runs with --settings or
  --variant are scenarios <id>@<variant>; --baseline runs fill baseline and baseline_detail of their scenario.
  "warnings" in the output name runs that do not fit together (for example a rerun on another commit).`,
  hash: `node report.mjs hash FLOW...
  Prints "<hash><TAB><flow>" per flow file: its content with every subflow and script it runs, without comments and
  blank lines, so "# device-test" lines do not count as a change.`,
  redact: `node report.mjs redact --secrets A,B <path>...
  Replaces the values of these env vars with [REDACTED:NAME] in the files and folders: as they are, and as JSON, XML and
  URLs write them. Case-insensitive; a value shorter than 4 characters only in its own letter case. Prints counts, never
  a value. Exit 1 with nothing changed when a name has no value in the environment, and exit 1 with their names when some
  files could not be swept (the others were). build runs it on the whole run directory.`,
};

const out = (o) => console.log(JSON.stringify(o));
const fail = (msg, code = 1) => {
  out({ error: msg });
  process.exit(code);
};
// Any uncaught error still ends as one JSON line on stdout (v1 B2), never a stack trace.
process.on('uncaughtException', (e) => fail(e.message));
process.on('unhandledRejection', (e) => fail(e instanceof Error ? e.message : String(e)));
const readJson = (p, fallback = null) => (existsSync(p) ? JSON.parse(readFileSync(p, 'utf8')) : fallback);
const writeJson = (p, o) => writeFileSync(p, JSON.stringify(o, null, 2) + '\n');
const iso = (sec) => (sec == null ? null : new Date(sec * 1000).toISOString());
const secs = (a, b) => (a == null || b == null ? null : Math.round((b - a) * 10) / 10);
const toSec = (isoStr) => (isoStr ? Date.parse(isoStr) / 1000 : null);
const secretList = (s) => (s ?? '').split(/[\s,]+/).filter(Boolean); // "A,B" or "A, B"
const median = (xs) => {
  const s = [...xs].sort((a, b) => a - b);
  const m = s.length >> 1;
  return s.length % 2 ? s[m] : Math.round((s[m - 1] + s[m]) / 2);
};
const unxml = (s) => s.replace(/&lt;/g, '<').replace(/&gt;/g, '>').replace(/&quot;/g, '"').replace(/&apos;/g, "'").replace(/&amp;/g, '&');
const dirs = (p) => (existsSync(p) ? readdirSync(p).filter((d) => statSync(join(p, d)).isDirectory()).sort() : []);
const files = (p) => (existsSync(p) ? readdirSync(p).filter((f) => statSync(join(p, f)).isFile()).sort() : []);

// ---------- flow files ----------

// "# device-test <key>: <value>" lines: clean-state (why the flow restarts the app), and scenario fields for the draft
// (area, title, covers, oracle "<source>: <ref>", auth, expected).
export function flowMeta(text) {
  const m = {};
  for (const [, k, v] of text.matchAll(/^#\s*device-test\s+([a-z_-]+):\s*(.*)$/gm)) m[k] = v.trim();
  return m;
}
// Files a flow runs: runFlow / runScript, as "runFlow: x.yaml", "file: x.yaml" or "{file: x.yaml}".
export const subflows = (text) =>
  [...text.replace(/^\s*#.*$/gm, '').matchAll(/(?:runFlow|runScript|file):\s*["']?([^\s"'{}#][^"'{}#\n,]*?\.(?:ya?ml|js))["']?\s*(?=[,}\n]|$)/g)].map((m) => m[1]);
export function flowHash(path, seen = new Set()) {
  const file = resolve(path);
  if (seen.has(file) || !existsSync(file)) return seen.has(file) ? '' : `missing ${basename(file)}`;
  seen.add(file);
  const text = readFileSync(file, 'utf8');
  const lines = text.split('\n').map((l) => l.trimEnd()).filter((l) => l && !/^\s*#/.test(l));
  return createHash('sha256').update([...lines, ...subflows(text).map((f) => flowHash(join(dirname(file), f), seen))].join('\n')).digest('hex').slice(0, 12);
}
// Does the flow start the app fresh (and so lose an in-memory session)?
function restartsApp(text, sessionBase) {
  if (new RegExp(`runFlow:.*${sessionBase.replace(/[.*+?^${}()|[\]\\]/g, '\\$&')}`).test(text) || /^\s*file:.*session/m.test(text)) return 'calls the session subflow';
  if (/clearState:\s*true/.test(text)) return 'clearState: true';
  if (/^\s*-\s*launchApp\s*$/m.test(text) || (/launchApp:/.test(text) && !/stopApp:\s*false/.test(text))) return 'launchApp restarts the app';
  return null;
}

// ---------- summarize ----------

export function parseJunit(path) {
  if (!existsSync(path)) return [];
  const xml = readFileSync(path, 'utf8');
  return [...xml.matchAll(/<testcase\b([^>]*?)(?:\/>|>([\s\S]*?)<\/testcase>)/g)].map((m) => {
    const a = Object.fromEntries([...m[1].matchAll(/(\w+)="([^"]*)"/g)].map(([, k, v]) => [k, unxml(v)]));
    const f = m[2]?.match(/<failure[^>]*>([\s\S]*?)<\/failure>/);
    return { name: a.name, file: a.file, seconds: Number(a.time), status: a.status, failure: f ? unxml(f[1]).trim() : null };
  });
}

const CONTAINERS = new Set(['runFlowCommand', 'repeatCommand', 'retryCommand']);
function condText(c) {
  if (!c) return null;
  const sel = (s) => s && (s.textRegex ?? s.idRegex ?? JSON.stringify(s));
  return [c.platform && `platform ${c.platform}`, c.visible && `visible ${sel(c.visible)}`, c.notVisible && `notVisible ${sel(c.notVisible)}`, c.scriptCondition && `true ${c.scriptCondition}`]
    .filter(Boolean)
    .join(', ');
}

// Per-attempt facts from Maestro's commands.json.
export function analyzeCommands(path, sessionBase) {
  const cmds = JSON.parse(readFileSync(path, 'utf8'));
  const key = (c) => Object.keys(c.command ?? {})[0] ?? '';
  return {
    taps: cmds.filter((c) => key(c).startsWith('tapOn') && c.metadata?.status === 'COMPLETED').map((c) => c.metadata.duration),
    failed_check_ms: cmds.filter((c) => c.metadata?.status === 'FAILED' && !CONTAINERS.has(key(c))).reduce((n, c) => n + (c.metadata.duration ?? 0), 0),
    session_subflows: cmds.filter((c) => key(c) === 'runFlowCommand' && c.metadata?.status !== 'SKIPPED' && basename(c.command.runFlowCommand.sourceDescription ?? '') === sessionBase).length,
    conditional_steps: cmds
      .filter((c) => key(c) === 'runFlowCommand' && c.command.runFlowCommand.condition)
      .map((c) => ({ when: condText(c.command.runFlowCommand.condition), status: c.metadata?.status, ms: c.metadata?.duration })),
  };
}

const ADDR_IN_USE = /address already in use|EADDRINUSE|BindException/i;
const DRIVER_ERR = /driver did not start|failed to connect|connection refused|UNAVAILABLE|io exception|could not connect/i;
function scanErrors(paths) {
  const found = { address_in_use: [], driver_connection: [] };
  for (const p of paths.filter((x) => x && existsSync(x)))
    for (const line of readFileSync(p, 'utf8').split('\n')) {
      if (ADDR_IN_USE.test(line)) found.address_in_use.push(line.trim().slice(0, 200));
      else if (DRIVER_ERR.test(line)) found.driver_connection.push(line.trim().slice(0, 200));
    }
  return { address_in_use: found.address_in_use.length, driver_connection: found.driver_connection.length, examples: [...found.address_in_use, ...found.driver_connection].slice(0, 3) };
}

function summarize(run, platform, tag) {
  const sfx = tag ? `-${tag}` : '';
  const logd = join(run, 'logs', platform);
  const statePath = join(logd, `state${sfx}.tsv`);
  if (!existsSync(statePath)) fail(`missing ${statePath}`);
  const rel = (p) => (p ? relative(run, p) : null);
  const meta = {}, flows = [], phases = [], runs = [], settings = {}, ports = new Set(), logs = {}, notes = [];
  const hashes = {};
  let build = null, prewarm = null;
  for (const [k, ...v] of readFileSync(statePath, 'utf8').split('\n').filter(Boolean).map((l) => l.split('\t'))) {
    if (k === 'meta') meta[v[0]] = v[1] ?? '';
    else if (k === 'flow') flows.push(v[0]);
    else if (k === 'hash') hashes[v[0]] = v[1];
    else if (k === 'phase') phases.push({ phase: v[0], start: +v[1], end: +v[2] });
    else if (k === 'build') (build ??= {})[v[0]] = Number(v[1]);
    else if (k === 'run') runs.push({ kind: v[0], flow: v[1], junit: v[2], artifacts: v[3], stdout: v[4], exit: +v[5], start: +v[6], end: +v[7], timed_out: v[8] === '1' });
    else if (k === 'settings') settings[v[0]] = Object.fromEntries((v[1] ?? '').split(' ').filter(Boolean).map((p) => [p.split('=')[0], p.split('=')[1]]));
    else if (k === 'port') ports.add(Number(v[1]));
    else if (k === 'log') logs[v[0]] = { path: rel(v[1]), note: v[2], ...(existsSync(v[1]) ? { lines: readFileSync(v[1], 'utf8').split('\n').filter(Boolean).length } : {}) };
    else if (k === 'note') notes.push(v[0]);
    else if (k === 'prewarm') prewarm = { http_status: Number(v[0]), seconds: secs(+v[1], +v[2]) };
  }
  const session = meta.session || null;
  const sessionBase = basename(session ?? 'session.yaml');

  // One attempt = one junit testcase plus its artifact folder (<artifacts>/<timestamp>/<flow name>/).
  const allStats = [];
  const attempt = (r, tc) => {
    const dir = dirs(r.artifacts).map((t) => join(r.artifacts, t, tc.name)).findLast(existsSync) ?? null; // the newest, when a pipeline was repeated
    const cmd = dir && existsSync(join(dir, 'commands.json')) ? join(dir, 'commands.json') : null;
    const stats = cmd ? analyzeCommands(cmd, sessionBase) : null;
    if (stats) allStats.push(stats);
    const ok = tc.status === 'SUCCESS';
    const devLog = dir && files(join(dir, 'logs')).find((f) => f.startsWith('device-'));
    const a = { status: ok ? 'passed' : 'failed', seconds: tc.seconds, failure: ok ? null : tc.failure, junit: rel(r.junit), artifacts: rel(dir), commands: rel(cmd), session_subflow_runs: stats?.session_subflows ?? 0 };
    if (dir) {
      a.log = existsSync(join(dir, 'logs', 'maestro.log')) ? rel(join(dir, 'logs', 'maestro.log')) : null;
      a.device_log = devLog ? rel(join(dir, 'logs', devLog)) : null;
      a.screenshots = files(join(dir, 'takeScreenshot')).map((f) => rel(join(dir, 'takeScreenshot', f)));
      if (!ok) {
        const shot = files(join(dir, 'screenshots')).pop();
        const hier = files(join(dir, 'screen-hierarchy')).pop();
        a.screenshot = shot ? rel(join(dir, 'screenshots', shot)) : null;
        a.hierarchy = hier ? rel(join(dir, 'screen-hierarchy', hier)) : null;
      }
    }
    if (stats) a.conditional_steps = stats.conditional_steps;
    return a;
  };
  // junit `file=` is relative to Maestro's working directory; run-platform.sh keeps flow file names unique.
  const sameFile = (c, f) => basename(c.file ?? '') === basename(f);
  for (const r of runs) r.cases = parseJunit(r.junit);
  const main = runs.find((r) => r.kind === 'main');
  const envNames = (meta.env || '').split(',').filter(Boolean);
  const repro = (f, text) =>
    ['maestro', '--device', meta.device, 'test', ...(session && !text.includes(sessionBase) ? [session] : []), f]
      .map((x) => (/[\s"$]/.test(x) ? JSON.stringify(x) : x))
      .concat(envNames.map((n) => `-e ${n}="$${n}"`))
      .join(' ');

  const flowResults = flows.map((f) => {
    const text = existsSync(f) ? readFileSync(f, 'utf8') : '';
    const fm = flowMeta(text);
    const restarts = restartsApp(text, sessionBase);
    const tc1 = main?.cases.find((c) => sameFile(c, f));
    const retry = runs.find((r) => r.kind === 'retry' && r.flow === f);
    const tc2 = retry?.cases.find((c) => sameFile(c, f));
    const attempts = [tc1 && attempt(main, tc1), tc2 && attempt(retry, tc2)].filter(Boolean);
    const [a1, a2] = [tc1 && attempts[0], tc2 && attempts[attempts.length - 1]];
    const status = !a1 && !a2 ? 'not_run' : a1?.status === 'passed' ? 'passed' : a2?.status === 'passed' ? 'passed_on_retry' : a2 ? 'failed_twice' : 'failed';
    return {
      name: tc1?.name ?? tc2?.name ?? basename(f).replace(/\.ya?ml$/, ''),
      file: rel(f),
      hash: hashes[f] ?? null,
      status,
      note: { passed_on_retry: 'passed on retry', failed_twice: 'failed twice' }[status] ?? null,
      duration_seconds: attempts[0]?.seconds ?? null,
      failure_message: status === 'passed' ? null : attempts.find((a) => a.failure)?.failure ?? null,
      clean_state: { restarts_app: restarts, declared: fm['clean-state'] ?? null, ok: !restarts || Boolean(fm['clean-state']) },
      meta: fm,
      attempts,
      repro: repro(f, text),
    };
  });

  // Session accounting (F1): 1 base run (the --session flow, first in the main Maestro process) + one run per
  // declared clean-state flow + runs for retries (the smoke retry and the session before a flow retry).
  const sessionTop = runs.flatMap((r) => r.cases.filter((c) => session && sameFile(c, session)).map((c) => ({ kind: r.kind, ...attempt(r, c) })));
  const firstAttemptSubflows = flowResults.reduce((n, f) => n + (f.attempts[0]?.session_subflow_runs ?? 0), 0);
  const retryAttemptSubflows = flowResults.reduce((n, f) => n + f.attempts.slice(1).reduce((m, a) => m + a.session_subflow_runs, 0), 0);
  const base = sessionTop.filter((a) => a.kind === 'main');
  const smokeRuns = sessionTop.filter((a) => a.kind === 'main' || a.kind === 'session_retry');
  const smoke = !session ? 'no_session' : !smokeRuns.length ? 'not_run' : smokeRuns[0].status === 'passed' ? 'passed' : smokeRuns.some((a) => a.status === 'passed') ? 'passed_on_retry' : smokeRuns.length > 1 ? 'failed_twice' : 'failed';
  const sessionInfo = {
    flow: rel(session),
    hash: hashes[session] ?? null,
    smoke,
    base_runs: base.length,
    declared_clean_state_runs: firstAttemptSubflows,
    retry_runs: sessionTop.length - base.length + retryAttemptSubflows,
    total_runs: sessionTop.length + firstAttemptSubflows + retryAttemptSubflows,
    clean_state_flows: flowResults.filter((f) => f.clean_state.restarts_app).map((f) => ({ flow: f.file, declared: f.clean_state.declared })),
    undeclared_restarts: flowResults.filter((f) => !f.clean_state.ok).map((f) => f.file),
    top_level: sessionTop.map((a) => ({ kind: a.kind, status: a.status, seconds: a.seconds, failure: a.failure, screenshot: a.screenshot ?? null, conditional_steps: a.conditional_steps ?? [] })),
  };
  sessionInfo.summary = `${sessionInfo.base_runs} base + ${sessionInfo.declared_clean_state_runs} declared clean-state + ${sessionInfo.retry_runs} for retries = ${sessionInfo.total_runs}`;

  const nullReasons = {};
  const taps = allStats.flatMap((s) => s.taps);
  if (!allStats.length) nullReasons.median_tap_ms = nullReasons.failed_check_ms = 'no commands.json was written (Maestro did not run a flow)';
  else if (!taps.length) nullReasons.median_tap_ms = 'no completed tapOn commands in commands.json';
  const maestroPhase = phases.find((p) => p.phase === 'maestro');
  const stdouts = runs.map((r) => r.stdout);
  const flowLogs = runs.flatMap((r) => dirs(r.artifacts).flatMap((t) => dirs(join(r.artifacts, t)).map((n) => join(r.artifacts, t, n, 'logs', 'maestro.log'))));
  const driverPorts = [...ports].filter((p) => p !== 5037).sort((a, b) => a - b);
  const count = (s) => flowResults.filter((f) => f.status === s).length;
  const bp = phases.find((p) => p.phase === 'build_install');

  const summary = {
    platform,
    tag: tag || null,
    variant: meta.variant || null,
    baseline: Boolean(meta.baseline),
    sha: meta.sha || null,
    device: { id: meta.device, name: meta.device_name || null },
    status: build && build.exit !== 0 ? 'build_failed' : !main ? 'not_run' : main.timed_out ? 'maestro_timed_out' : smoke === 'failed_twice' ? 'smoke_failed' : 'completed',
    build: build && {
      exit_code: build.exit,
      timed_out: build.timed_out === 1,
      seconds: secs(bp?.start, bp?.end),
      log: rel(join(logd, `build${sfx}.log`)),
      log_tail: build.exit !== 0 && existsSync(join(logd, `build${sfx}.log`)) ? readFileSync(join(logd, `build${sfx}.log`), 'utf8').split('\n').slice(-80) : undefined,
    },
    session: sessionInfo,
    counts: { flows: flows.length, passed: count('passed'), passed_on_retry: count('passed_on_retry'), failed_twice: count('failed_twice'), failed: count('failed'), not_run: count('not_run') },
    flows: flowResults,
    timing: {
      flows: flows.length,
      median_tap_ms: taps.length ? median(taps) : null,
      failed_check_ms: allStats.length ? allStats.reduce((n, s) => n + s.failed_check_ms, 0) : null,
      junit_seconds: Math.round(runs.flatMap((r) => r.cases).reduce((n, c) => n + (c.seconds || 0), 0) * 10) / 10,
      null_reasons: nullReasons,
    },
    phases: phases.map((p) => ({ phase: p.phase, start: iso(p.start), end: iso(p.end), seconds: secs(p.start, p.end), ...(p.phase === 'maestro' ? { maestro_runs: runs.length } : {}) })),
    maestro_wall_seconds: maestroPhase ? secs(maestroPhase.start, maestroPhase.end) : null,
    ports: {
      metro: meta.metro_port ? Number(meta.metro_port) : null,
      backend: meta.backend_port ? Number(meta.backend_port) : null,
      maestro_driver: driverPorts,
      adb_server: ports.has(5037) ? 5037 : null,
      null_reasons: driverPorts.length ? {} : { maestro_driver: notes.find((n) => n.startsWith('lsof')) ?? (platform === 'android' && ports.has(5037) ? 'Android: Maestro reaches its on-device driver through the adb server (5037); no separate host port' : 'no localhost connection of the Maestro process was sampled') },
    },
    prewarm,
    adb_reverse_before: platform === 'android' ? (meta.reverse_before || '').split(',').filter(Boolean) : null,
    log_errors: scanErrors([...stdouts, ...flowLogs]),
    device_settings: Object.keys(settings).length ? settings : null,
    logs: { run: rel(join(logd, `run${sfx}.log`)), maestro: stdouts.map(rel), ...logs },
    maestro_env: envNames,
    secrets: secretList(meta.secrets),
    notes,
  };
  writeJson(join(logd, `summary${sfx}.json`), summary);
  out({ platform, summary: rel(join(logd, `summary${sfx}.json`)), status: summary.status, smoke, ...summary.counts });
}

// ---------- mark ----------

function mark(run, args) {
  const path = join(run, 'timings.json');
  const t = readJson(path, {});
  t.marks ??= {};
  for (let i = 0; i < args.length; i++) {
    if (args[i] === '--mode') t.mode = args[++i] ?? fail('--mode needs a value', 2);
    else if (args[i] === '--reason') t.mode_reason = args[++i] ?? fail('--reason needs a value', 2);
    else {
      const m = args[i].match(/^([a-z_]+)=(start|end)(?:@(.+))?$/);
      if (!m) fail(`bad mark: ${args[i]} (expected <phase>=start|end[@ISO])`, 2);
      const when = m[3] ? new Date(m[3]) : new Date();
      if (Number.isNaN(when.getTime())) fail(`bad time: ${m[3]}`, 2);
      (t.marks[m[1]] ??= {})[m[2]] = when.toISOString();
    }
  }
  writeJson(path, t);
  out({ timings: path, marks: t.marks });
}

// ---------- wait ----------

async function wait(run, platforms, tag, timeoutSec) {
  const sfx = tag ? `-${tag}` : '';
  const paths = platforms.map((p) => join(run, 'logs', p, `summary${sfx}.json`));
  const deadline = Date.now() + timeoutSec * 1000;
  while (!paths.every(existsSync)) {
    if (Date.now() > deadline) fail(`timeout after ${timeoutSec}s; missing ${paths.filter((p) => !existsSync(p)).map((p) => relative(run, p)).join(', ')}`);
    await new Promise((r) => setTimeout(r, 2000));
  }
  for (const p of paths) {
    const s = readJson(p);
    out({ platform: s.platform, status: s.status, smoke: s.session?.smoke, session_runs: s.session?.summary, ...s.counts });
  }
}

// ---------- build ----------

// The pattern of a secret value, for text read as latin1 (one character per byte, so it matches the value's UTF-8 bytes).
// Every character except ASCII letters and digits also matches the way JSON, XML and URLs write it: Maestro's
// commands.json and junit files hold the typed value escaped. Case-insensitive for ASCII letters, so a case variant of a
// value (an upper-cased email quoted from the PR) is caught too; a value shorter than 4 characters matches only in its
// own letter case, so it cannot wipe ordinary words.
const XML_NAME = { '&': 'amp', '<': 'lt', '>': 'gt', '"': 'quot', "'": 'apos' };
const JSON_SHORT = { '\n': 'n', '\r': 'r', '\t': 't', '\b': 'b', '\f': 'f' };
function secretPattern(value) {
  const hex = (n, width) => n.toString(16).padStart(width, '0');
  const anyCase = (s) => s.replace(/[a-z]/gi, (c) => `[${c.toLowerCase()}${c.toUpperCase()}]`);
  const char = (c) => {
    if (/[a-z0-9]/i.test(c)) return value.length >= 4 ? anyCase(c) : c;
    const code = c.codePointAt(0);
    const bytes = [...Buffer.from(c)].map((b) => hex(b, 2));
    const forms = [
      `\\\\*${bytes.map((b) => `\\x${b}`).join('')}`, // as it is, or after backslashes (JSON, JSON inside JSON)
      c.split('').map((u) => `\\\\+u${anyCase(hex(u.charCodeAt(0), 4))}`).join(''), // \u0026
      `&(?:#0*${code}|#[xX]0*${anyCase(hex(code, 1))}${XML_NAME[c] ? `|${XML_NAME[c]}` : ''});`,
      bytes.map((b) => `%${anyCase(b)}`).join(''),
    ];
    if (JSON_SHORT[c]) forms.push(`\\\\+${JSON_SHORT[c]}`);
    if (c === ' ') forms.push('\\+'); // form bodies
    return `(?:${forms.join('|')})`;
  };
  return new RegExp([...value].map(char).join(''), 'g');
}
// Byte-level replacement, safe for binary files: run-platform.sh runs it on its own output, build on the run directory.
function redactSweep(paths, names) {
  const secrets = names.map((n) => [n, process.env[n]]).filter(([, v]) => v);
  const patterns = secrets.map(([n, v]) => [n, secretPattern(v)]);
  let checked = 0, redacted = 0;
  const failed = [];
  const sweep = (p) => {
    if (!existsSync(p)) return;
    try {
      if (!statSync(p).isFile()) return readdirSync(p).forEach((c) => sweep(join(p, c)));
      checked++;
      const text = readFileSync(p).toString('latin1');
      const swept = patterns.reduce((t, [n, re]) => t.replace(re, `[REDACTED:${n}]`), text);
      if (swept === text) return;
      writeFileSync(p, Buffer.from(swept, 'latin1'));
      redacted++;
    } catch (e) {
      failed.push(`${p} (${e.code ?? e.message})`);
    }
  };
  paths.forEach(sweep);
  if (failed.length) fail(`secrets may be left in what could not be swept: ${failed.join(', ')}; everything else was swept`);
  return { secrets: secrets.map(([n]) => n), files_checked: checked, files_redacted: redacted };
}

const fmt = (v) => (v == null ? '-' : String(v));
const cell = (s) => fmt(s).replace(/\|/g, '\\|').replace(/\n/g, ' ');
const SMOKE = { passed: 'passed', passed_on_retry: 'passed', failed_twice: 'failed', failed: 'failed' };

const BASELINE = {
  regression: 'regression: the old code passes',
  'pre-existing': 'pre-existing: the old code fails the same way',
  fix_proven: 'fix proven: the old code fails',
  fix_not_proven: 'no proof of the fix: the old code passes too',
  unclear: 'unclear',
};
// "Findings and verdict", from the judgment fields of report.json.
function verdictSection(r) {
  if (!r) return ['_No report.json yet: write it (start from report.draft.json), then run `report.mjs build` again._'];
  const L = [`**Status: ${r.status}.** ${r.status_reason ?? ''}`.trim(), ''];
  const f = r.findings ?? [];
  L.push(f.length ? '| Severity | Class | Finding | Platforms | Suspected cause (hypothesis) |' : 'No findings.');
  if (f.length) L.push('|---|---|---|---|---|');
  for (const x of f) L.push(`| ${x.severity} | ${x.class} | ${cell(x.title)} | ${cell((x.platforms ?? []).join(', '))} | ${cell([x.suspected_cause?.location, x.suspected_cause?.hypothesis].filter(Boolean).join(': '))} |`);
  const sc = r.scenarios ?? [];
  if (sc.length) {
    const old = sc.some((s) => s.baseline);
    L.push('', `| Scenario | Platform | Result | Class | Attempts |${old ? ' Old code |' : ''} Expected | Actual |`, `|---|---|---|---|---|---|---|${old ? '---|' : ''}`);
    for (const s of sc) L.push(`| ${cell(s.title ?? s.id)} | ${s.platform} | ${s.result} | ${fmt(s.class)} | ${fmt(s.attempts)} |${old ? ` ${cell(BASELINE[s.baseline] ?? s.baseline)} |` : ''} ${cell(s.expected)} | ${cell(s.actual)} |`);
  }
  for (const [label, items] of [['Observations', r.observations], ['Open questions', r.open_questions]])
    if (items?.length) L.push('', `${label}:`, ...items.map((x) => `- ${x}`));
  if (r.not_tested?.length) L.push('', 'Not tested:', ...r.not_tested.map((x) => `- ${x.what}: ${x.why}`));
  return L;
}

function build(run, opts) {
  const readSummaries = () =>
    dirs(join(run, 'logs')).flatMap((p) =>
      files(join(run, 'logs', p)).filter((f) => /^summary(-.+)?\.json$/.test(f)).map((f) => readJson(join(run, 'logs', p, f))),
    );
  // Project files in <repo>/.device-test/, two levels above runs/<run-id>: config.json (secrets, keepRuns, flowsDir)
  // and app-map.json (areas of copied repo flows).
  const project = (f) => {
    const p = join(run, '..', '..', f);
    try {
      return readJson(p) ?? {};
    } catch (e) {
      fail(`cannot read ${p}: ${e.message}`);
    }
  };
  const config = project('config.json');
  // Names from the pipelines, --secrets, and the project config, so an early stop without pipelines is swept too.
  const configured = config.auth?.secrets ?? [];
  const secretNames = [...new Set([...readSummaries().flatMap((s) => s.secrets ?? []), ...(opts.secrets ?? []), ...configured])];
  const missing = secretNames.filter((n) => !process.env[n]);
  if (missing.length) fail(`no value in the environment for secret(s) ${missing.join(', ')}: source the env file and run build again (nothing was redacted or written)`);
  // Everything in the run directory, plan.md, flows/ and report.json included; the files written below come from
  // these redacted inputs.
  const redaction = redactSweep([run], secretNames);
  const summaries = readSummaries();

  // Run folders beyond keepRuns (config, default 20), oldest first: by the run's start time (report.json started_at,
  // else its earliest timings.json mark; unknown sorts first), then by folder name. The current run always counts as
  // kept. Listed only, never deleted here: step 9 (steps/8-9-report.md) asks first.
  const runsDir = join(run, '..');
  const startOf = (d) => {
    const json = (f) => {
      try {
        return readJson(join(runsDir, d, f));
      } catch {
        return null;
      }
    };
    const started = Date.parse(json('report.json')?.started_at ?? '');
    const marks = Object.values(json('timings.json')?.marks ?? {}).map((m) => Date.parse(m?.start ?? '')).filter(Number.isFinite);
    return Number.isFinite(started) ? started : marks.length ? Math.min(...marks) : -Infinity;
  };
  const keepRuns = config.keepRuns ?? 20;
  const others = dirs(runsDir).filter((d) => d !== basename(run)).map((d) => [startOf(d), d]);
  others.sort(([a, x], [b, y]) => a - b || (x < y ? -1 : 1));
  const pruneCandidates = others.slice(0, Math.max(0, others.length + 1 - keepRuns)).map(([, d]) => d);

  const reportPath = join(run, 'report.json');
  const t = readJson(join(run, 'timings.json'), {});
  const marks = (t.marks ??= {});
  // The run ends at the first build that finds report.json; rebuilds (report.json fixes) do not move it.
  if (existsSync(reportPath) && !marks.report?.end) (marks.report ??= {}).end = new Date().toISOString();
  const doctor = readJson(join(run, 'logs', 'doctor.json'));
  const phase = (name, extra = {}) => {
    const m = marks[name] ?? {};
    const s = toSec(m.start), e = toSec(m.end);
    return { phase: name, platform: null, start: m.start ?? null, end: m.end ?? null, seconds: secs(s, e), ...(s == null || e == null ? { reason: `not marked (report.mjs mark ${name}=start/end)` } : {}), ...extra };
  };
  const platformPhases = summaries.flatMap((s) =>
    (s.phases ?? []).map((p) => ({ ...p, platform: s.platform, ...(s.tag ? { tag: s.tag } : {}), ...(p.phase === 'maestro' ? { junit_seconds: s.timing.junit_seconds } : {}), ...(p.phase === 'logs' ? { includes: "device logs, redaction of this platform's files (run-platform.sh)" } : {}) })),
  );
  const mains = summaries.filter((s) => !s.tag);
  const ofPlatform = (p, name) => platformPhases.find((x) => x.platform === p && x.phase === name && !x.tag);
  const overlapOf = (a, b) => (a && b && a.start && b.start ? Math.max(0, Math.min(toSec(a.end), toSec(b.end)) - Math.max(toSec(a.start), toSec(b.start))) : null);
  const overlap = overlapOf(ofPlatform('android', 'maestro'), ofPlatform('ios', 'maestro'));
  // report phase: from the end of the last pipeline (early stop: of the last agent phase) to marks.report.end.
  const ends = platformPhases.length ? platformPhases.map((p) => p.end) : Object.entries(marks).filter(([k]) => k !== 'report').map(([, m]) => m.end);
  const lastEnd = Math.max(0, ...ends.map(toSec).filter((x) => x != null)) || null;
  const reportEnd = toSec(marks.report?.end);
  const noEnd = 'no report.json yet: the first report.mjs build after it is written sets marks.report.end';
  const starts = [marks.preflight?.start, marks.trust_gate?.start, ...platformPhases.map((p) => p.start)].map(toSec).filter((x) => x != null);
  const totalStart = starts.length ? Math.min(...starts) : null;
  const mode = t.mode ?? (overlap > 0 ? 'parallel' : mains.length > 1 ? 'sequential' : mains.length ? 'single platform' : 'no platform ran');
  const modeReason = t.mode_reason ?? (doctor?.host?.parallel && !doctor.host.parallel.ok ? doctor.host.parallel.reason : null);
  const planPhase = phase('plan', { includes: 'scope, oracle, plan.md, writing and checking flows (overlaps the builds)' });
  const planBuild = Object.fromEntries(mains.map((s) => [s.platform, overlapOf(planPhase, ofPlatform(s.platform, 'build_install'))]));

  const timings = {
    run_id: basename(run),
    marks,
    mode,
    mode_reason: modeReason,
    phases: [
      phase('preflight', { includes: 'trust gate, doctor, checkout, dependency install' }),
      phase('trust_gate'),
      planPhase,
      ...platformPhases,
      {
        phase: 'report',
        platform: null,
        start: iso(lastEnd),
        end: marks.report?.end ?? null,
        seconds: secs(lastEnd, reportEnd),
        includes: 'reading summary.json, judgments, report.json, redaction sweep of the run directory, report build; ends at marks.report.end (a rebuild does not move it)',
        ...(reportEnd == null ? { reason: noEnd } : lastEnd == null ? { reason: 'no earlier phase ended' } : {}),
      },
    ],
    concurrency:
      'Phases are wall-clock intervals and may overlap: build_install, wait_flows and maestro run per platform in parallel, and the builds start before planning (plan overlaps build_install). total is first start to marks.report.end; the sum of phase seconds is larger.',
    plan_build_overlap_seconds: planBuild,
    platforms: Object.fromEntries(mains.map((s) => [s.platform, { ...s.timing, session_runs: s.session?.summary ?? null, smoke: s.session?.smoke ?? null, maestro_wall_seconds: s.maestro_wall_seconds }])),
    overlap: { android_ios_maestro_seconds: overlap == null ? null : Math.round(overlap * 10) / 10, ...(overlap == null ? { reason: mains.length ? 'needs a Maestro phase on both platforms' : 'no platform ran' } : {}) },
    preflight_cache: doctor?.cache ?? null,
    ...(doctor?.cache ? {} : { preflight_cache_reason: doctor ? 'doctor.sh ran without --cache' : 'no logs/doctor.json (preflight did not run or was not saved)' }),
    redaction,
    total: { start: iso(totalStart), end: marks.report?.end ?? null, seconds: secs(totalStart, reportEnd), ...(totalStart == null ? { reason: 'no phase was marked' } : reportEnd == null ? { reason: noEnd } : {}) },
  };
  writeJson(join(run, 'timings.json'), { ...t, ...timings });
  writeJson(join(run, 'summary.json'), { run_id: basename(run), platforms: summaries });

  // One scenario per platform, condition (--settings / --variant) and flow: its main run and retry, --tag runs of the
  // same file, and a fixed copy that declares "# device-test retry-of: <flow file>" (as listed in flows/run.txt) merge,
  // attempts in order (the untagged pipeline first, then tagged ones by start). flows/updated/ replacements of outdated
  // repo flows stay separate. --baseline runs (the old code) are kept apart as the scenario's baseline.
  const norm = (p) => p.replace(/\\/g, '/').replace(/^\.\//, '');
  // Without a login, step 5 lists flows/smoke.yaml first in place of a session: the platform's smoke check, not a
  // scenario. Every other flow is a scenario, whatever its name says.
  const isSmoke = (s, f) => !s.session?.flow && norm(f.file) === 'flows/smoke.yaml';
  const rootOf = (f) => norm(f.meta?.['retry-of'] && !norm(f.file).startsWith('flows/updated/') ? relative(run, join(run, 'flows', f.meta['retry-of'])) : f.file);
  const rank = (s) => `${s.platform}\t${s.tag ? `1\t${s.phases?.[0]?.start ?? ''}\t${s.tag}` : '0'}`;
  const groups = new Map();
  const ordered = [...summaries].sort((a, b) => (rank(a) < rank(b) ? -1 : rank(a) > rank(b) ? 1 : 0));
  for (const s of ordered)
    for (const f of s.flows.filter((x) => !isSmoke(s, x))) {
      const k = [s.platform, s.variant ?? '', rootOf(f)].join('\t');
      if (!groups.has(k)) groups.set(k, { head: [], base: [] });
      groups.get(k)[s.baseline ? 'base' : 'head'].push({ s, f });
    }
  const ran = (p) => p.s.status !== 'smoke_failed';
  // key: the flow's and the session flow's content; the same key means an identical rerun.
  const tries = (parts) => parts.filter(ran).flatMap(({ s, f }) => f.attempts.map((a) => ({ ...a, key: f.hash && `${f.hash} ${s.session?.hash ?? ''}` })));
  const outcome = (parts) => {
    const last = parts.at(-1);
    const all = tries(parts);
    const failed = all.filter((a) => a.status === 'failed');
    const failure = last.f.failure_message ?? null;
    if (!ran(last) || last.f.status === 'not_run') return { result: 'not_run', cls: null, failure };
    if (last.f.status === 'passed_on_retry') return { result: 'flaky', cls: 'flaky', failure };
    if (last.f.status !== 'passed') return { result: 'failed', cls: null, failure };
    const key = all.at(-1)?.key;
    const same = key && failed.findLast((a) => a.key === key);
    if (same) return { result: 'flaky', cls: 'flaky', failure: same.failure };
    return { result: 'passed', cls: failed.length && key && failed.every((a) => a.key) ? 'test_bug' : null, failure };
  };
  const oneLine = (t) => (t ?? '').replace(/\s+/g, ' ').trim();
  const baselineOf = (head, base) => {
    const all = tries(base);
    const failed = all.filter((a) => a.status === 'failed');
    const result = !all.length ? 'not_run' : !failed.length ? 'passed' : failed.length === all.length ? 'failed' : 'flaky';
    const now = outcome(head);
    const actual = failed.at(-1)?.failure ?? null;
    const [a, b] = [head.at(-1), base.at(-1)];
    const sameFlow = a.f.hash === b.f.hash && (a.s.session?.hash ?? null) === (b.s.session?.hash ?? null);
    let label = 'unclear';
    if (sameFlow && now.result === 'failed') label = result === 'passed' ? 'regression' : result === 'failed' && oneLine(actual) === oneLine(now.failure) ? 'pre-existing' : 'unclear';
    if (sameFlow && now.result === 'passed') label = result === 'failed' ? 'fix_proven' : result === 'passed' ? 'fix_not_proven' : 'unclear';
    return {
      baseline: b.s.sha && head.some((p) => p.s.sha === b.s.sha) ? null : label,
      baseline_detail: { sha: b.s.sha ?? null, result, runs: all.length, failed: failed.length, actual, evidence: failed.flatMap((x) => [x.screenshot, x.hierarchy].filter(Boolean)), ...(sameFlow ? {} : { note: 'the flow or the session flow changed between the run on the new code and this one' }) },
    };
  };
  // Commands that recreate a --settings run before its flow.
  const reproSetup = (s) => {
    const { before = {}, during = {} } = s.variant ? s.device_settings ?? {} : {};
    const d = s.device.id;
    return Object.keys(during)
      .filter((k) => during[k] !== before[k] && k !== 'hide_error_dialogs')
      .map((k) => (s.platform === 'ios' ? `xcrun simctl ui ${d} ${k} ${during[k]}` : k === 'night_mode' ? `adb -s ${d} shell cmd uimode night ${during[k]}` : `adb -s ${d} shell settings put ${k === 'font_scale' ? 'system' : 'global'} ${k} ${during[k]}`) + ' && ')
      .join('');
  };
  const warnings = [];
  const short = (x) => x.slice(0, 7);
  for (const p of new Set(ordered.map((s) => s.platform))) {
    const mine = ordered.filter((s) => s.platform === p);
    const main = mine.find((s) => !s.baseline && s.sha);
    for (const s of mine.filter((x) => main && x.sha)) {
      if (!s.baseline && s.sha !== main.sha) warnings.push(`${p} ${s.tag ?? 'main'} ran on ${short(s.sha)}, the first run on ${short(main.sha)}: check out and build ${short(main.sha)} again, then repeat it`);
      if (s.baseline && s.sha === main.sha) warnings.push(`${p} ${s.tag} ran on the same commit as the first run (${short(s.sha)}): it says nothing about the old code`);
    }
  }
  for (const [k, g] of groups) if (!g.head.length) warnings.push(`${k.split('\t').filter(Boolean).join(' ')}: ran on the old code only, under this condition there is no run on the new code to compare with`);

  // report.json: patch duration and timings, or write a draft with everything a script can fill.
  const compactTimings = {
    phases: timings.phases.map(({ phase: p, platform, start, end, seconds, junit_seconds, tag }) => ({ phase: p, platform, ...(tag ? { tag } : {}), start, end, seconds, ...(junit_seconds != null ? { junit_seconds } : {}) })),
    platforms: timings.platforms,
    overlap_seconds: timings.overlap.android_ios_maestro_seconds,
    mode,
  };
  const reportJson = readJson(reportPath);
  if (reportJson) {
    if (timings.total.seconds != null) reportJson.duration_seconds = Math.round(timings.total.seconds);
    reportJson.timings = compactTimings;
    reportJson.prune_candidates = pruneCandidates;
    writeJson(reportPath, reportJson);
  } else {
    const oracle = (v) => {
      if (!v) return undefined;
      const [source, ...ref] = v.split(':');
      return { source: source.trim(), ...(ref.length ? { ref: ref.join(':').trim() } : {}), structural: source.trim() === 'code_structure' };
    };
    // A copied repo flow (its path under flows/ is a flowsDir flow listed in the app map or present in the repo) gets
    // the schema's required fields even without "# device-test" lines: area from the app map (null and an
    // observation when no area lists it), covers = its name:, oracle existing_test, auth from what it runs or types.
    const appMap = project('app-map.json');
    const flowsDir = norm(config.flowsDir ?? '.maestro').replace(/\/$/, '');
    const observations = [];
    const repoFields = (file, s) => {
      if (!file.startsWith('flows/') || file.startsWith('flows/updated/')) return {};
      const path = `${flowsDir}/${file.slice('flows/'.length)}`;
      const areas = (appMap.areas ?? []).filter((a) => (a.flows ?? []).some((x) => norm(x) === path));
      if (!areas.length && !existsSync(join(run, '..', '..', '..', path))) return {};
      const text = existsSync(join(run, file)) ? readFileSync(join(run, file), 'utf8') : '';
      const typesSecret = [...text.matchAll(/inputText:.*\$\{(\w+)\}/g)].some(([, n]) => secretNames.includes(n));
      return {
        area: areas[0]?.id ?? null,
        covers: text.match(/^name:\s*["']?(.*?)["']?\s*$/m)?.[1] || basename(file).replace(/\.ya?ml$/, ''),
        oracle: { source: 'existing_test', ref: path, structural: false },
        auth: restartsApp(text, basename(s.session?.flow ?? 'session.yaml')) === 'calls the session subflow' ? 'shortcut' : typesSecret ? 'real_ui' : 'none',
      };
    };
    const promotable = new Set();
    const scenarios = [...groups].filter(([, g]) => g.head.length).map(([k, g]) => {
      const [platform, variant, root] = k.split('\t');
      const parts = g.head;
      const last = parts.at(-1);
      const id = `${platform}-${basename(root).replace(/\.ya?ml$/, '')}${variant ? `@${variant}` : ''}`;
      const m = Object.assign({}, ...parts.map((p) => p.f.meta));
      const d = repoFields(root, parts[0].s);
      if (m.area == null && d.area === null) observations.push(`${id}: no app-map area lists the repo flow ${d.oracle.ref}, so area is null; set it in report.json`);
      const { result, cls, failure } = outcome(parts);
      // New flows that passed; a condition's run only counts for a flow that ran under no other.
      if (result === 'passed' && !Object.keys(d).length && (!variant || !groups.get([platform, '', root].join('\t'))?.head.length)) promotable.add(last.f.file);
      return {
        id,
        area: m.area ?? d.area,
        title: (m.title ?? parts[0].f.name) + (variant ? ` (${variant})` : ''),
        platform,
        ...(variant ? { variant } : {}),
        covers: m.covers ?? d.covers,
        oracle: oracle(m.oracle) ?? d.oracle,
        auth: m.auth ?? d.auth,
        preconditions: m['clean-state'] ? [`clean state: ${m['clean-state']}`] : undefined,
        result,
        class: cls,
        attempts: tries(parts).length,
        ...(g.base.length ? baselineOf(parts, g.base) : {}),
        expected: m.expected,
        actual: failure ?? undefined,
        flow: last.f.file,
        evidence: parts.flatMap((p) => p.f.attempts.flatMap((x) => [...(x.screenshots ?? []), x.screenshot, x.hierarchy].filter(Boolean))),
        repro: reproSetup(last.s) + last.f.repro,
      };
    });
    writeJson(join(run, 'report.draft.json'), {
      schema_version: 1,
      run_id: basename(run),
      duration_seconds: timings.total.seconds == null ? undefined : Math.round(timings.total.seconds),
      platforms: mains.map((s) => ({
        platform: s.platform,
        status: s.status === 'build_failed' ? 'build_failed' : 'tested',
        device: { id: s.device.id, name: s.device.name ?? s.device.id },
        build_mode: s.build ? 'full' : 'none',
        build_seconds: s.build?.seconds ?? null,
        smoke: SMOKE[s.session?.smoke] ?? SMOKE[s.flows.find((f) => isSmoke(s, f))?.status] ?? 'not_run',
      })),
      scenarios,
      ...(observations.length ? { observations } : {}),
      promotable_flows: [...promotable],
      timings: compactTimings,
      prune_candidates: pruneCandidates,
    });
  }

  // report.md
  const L = [`# Device test report: ${basename(run)}`, '', '## Findings and verdict', '', ...verdictSection(reportJson), '', '## Results', ''];
  if (!summaries.length) L.push('No platform ran (early stop): see the status above.', '');
  if (warnings.length) L.push('Warnings:', ...warnings.map((w) => `- ${w}`), '');
  for (const s of ordered) {
    L.push(`### ${s.platform}${s.tag ? ` (${s.tag})` : ''}: ${s.status}`, '');
    if (s.sha) L.push(`Commit \`${s.sha}\`${s.baseline ? ' (old code)' : ''}${s.variant ? `, condition ${s.variant}` : ''}.`);
    L.push(`Device \`${s.device.id}\`${s.device.name ? ` (${s.device.name})` : ''}.` + (s.build ? ` Build + install: exit ${s.build.exit_code}${s.build.timed_out ? ' (timed out)' : ''}, ${fmt(s.build.seconds)} s, log \`${s.build.log}\`.` : ' No build in this run.'));
    if (s.build?.log_tail) L.push('', '```', ...s.build.log_tail.slice(-20), '```');
    const se = s.session;
    if (se?.flow) L.push('', `Session flow \`${se.flow}\`: smoke **${se.smoke.replace(/_/g, ' ')}**; session runs ${se.summary}.${se.undeclared_restarts?.length ? ` Restarts without a clean-state declaration: ${se.undeclared_restarts.map((x) => `\`${x}\``).join(', ')}.` : ''}`);
    L.push('', '| Flow | Result | Duration (s) | Attempts | Clean state | Failure | Evidence |', '|---|---|---|---|---|---|---|');
    for (const f of s.flows) {
      const failed = f.status === 'passed' ? null : f.attempts.filter((a) => a.status === 'failed').at(-1);
      const ev = failed ? [failed.screenshot, failed.hierarchy, failed.log].filter(Boolean).map((p) => `\`${p}\``).join('<br>') : (f.attempts.find((a) => a.status === 'passed')?.screenshots ?? []).map((p) => `\`${p}\``).join('<br>');
      L.push(`| ${cell(f.name)} | ${f.status}${f.note ? ` (**${f.note}**)` : ''} | ${fmt(f.duration_seconds)} | ${f.attempts.length} | ${cell(f.clean_state?.declared ?? (f.clean_state?.restarts_app ? `undeclared (${f.clean_state.restarts_app})` : 'reuses state'))} | ${cell(f.failure_message)} | ${ev || '-'} |`);
    }
    L.push('');
  }
  L.push('## Timings', '', `Mode: **${mode}**${modeReason ? ` (${modeReason})` : ''}; Android/iOS Maestro overlap: ${fmt(timings.overlap.android_ios_maestro_seconds)} s; total ${fmt(timings.total.seconds)} s (first start to the report end mark ${fmt(timings.total.end)}). \`logs\` = device logs + redaction per platform; \`report\` = summary reading, judgments, final redaction sweep and report build. Phases overlap (builds run while the flows are planned), so their seconds add up to more than the total.`, '');
  L.push('| Phase | Platform | Start | End | Seconds | Junit sum (s) |', '|---|---|---|---|---|---|');
  for (const p of timings.phases) L.push(`| ${p.phase}${p.tag ? ` (${p.tag})` : ''} | ${fmt(p.platform)} | ${fmt(p.start)} | ${fmt(p.end)} | ${p.seconds == null ? `- (${p.reason ?? 'n/a'})` : p.seconds} | ${fmt(p.junit_seconds)} |`);
  L.push('', '| Platform | Flows | Median tap (ms) | Failed-check time (ms) | Session runs | Null reasons |', '|---|---|---|---|---|---|');
  for (const [p, v] of Object.entries(timings.platforms)) L.push(`| ${p} | ${v.flows} | ${fmt(v.median_tap_ms)} | ${fmt(v.failed_check_ms)} | ${fmt(v.session_runs)} | ${cell(Object.entries(v.null_reasons ?? {}).map(([k, r]) => `${k}: ${r}`).join('; ')) || '-'} |`);
  L.push('', '## Environment', '', '| Platform | Metro port | Backend port | Maestro driver ports | "address already in use" | Driver connection errors |', '|---|---|---|---|---|---|');
  for (const s of mains) L.push(`| ${s.platform} | ${fmt(s.ports.metro)} | ${fmt(s.ports.backend)} | ${s.ports.maestro_driver.join(', ') || cell(s.ports.null_reasons.maestro_driver)} | ${s.log_errors.address_in_use} | ${s.log_errors.driver_connection} |`);
  for (const s of mains.filter((x) => x.device_settings)) L.push('', `Android device settings (restored at the end): before \`${JSON.stringify(s.device_settings.before ?? {})}\`, during \`${JSON.stringify(s.device_settings.during ?? {})}\`, after \`${JSON.stringify(s.device_settings.after ?? {})}\`. ANR events during the run: ${fmt(s.logs?.anr?.lines)} (\`${s.logs?.anr?.path ?? '-'}\`).`);
  const c = timings.preflight_cache;
  L.push('', `Preflight cache: ${c ? `${c.hit ? '**hit**' : 'miss'}, key \`${c.key}\`` : `not used (${timings.preflight_cache_reason})`}. Trust gate: ${marks.trust_gate?.end ? `ran ${marks.trust_gate.start ?? '?'} to ${marks.trust_gate.end} (never cached)` : 'not marked'}.`);
  L.push('', `Run folders beyond keepRuns (${keepRuns}), oldest first: ${pruneCandidates.map((d) => `\`${d}\``).join(', ') || 'none'}${pruneCandidates.length ? ' (prune candidates; not deleted: cleanup asks first)' : ''}.`);
  L.push('', `Redaction: ${redaction.files_redacted} of ${redaction.files_checked} files in the run directory (plan.md, flows/, logs/, artifacts/, junit/, summary.json, report.json, report.draft.json, report.md) still contained a secret value and were redacted in the final sweep (${redaction.secrets.join(', ') || 'no secrets set'}).`);
  if (mains.length) {
    L.push('', '## Repro', '', "Start the run's Metro and backend first (commands: `logs/services.json`), then:", '');
    for (const s of ordered.filter((x) => !x.baseline && (!x.tag || x.variant))) for (const f of s.flows) L.push(`- ${s.platform} ${f.name}${s.variant ? ` (${s.variant})` : ''}: \`${reproSetup(s)}${f.repro}\``);
  }
  writeFileSync(join(run, 'report.md'), L.join('\n') + '\n');
  out({ report: join(run, 'report.md'), summary: 'summary.json', timings: 'timings.json', report_json: reportJson ? 'patched' : 'report.draft.json', total_seconds: timings.total.seconds, overlap_seconds: timings.overlap.android_ios_maestro_seconds, redaction, ...(warnings.length ? { warnings } : {}) });
}

// ---------- CLI ----------

// realpathSync: installed through a symlink, argv[1] is the link and import.meta.url the real file.
if (process.argv[1] && realpathSync(process.argv[1]) === fileURLToPath(import.meta.url)) {
  const [cmd, ...rest] = process.argv.slice(2);
  const top = readFileSync(fileURLToPath(import.meta.url), 'utf8').split('\n').slice(1, 10).join('\n').replace(/^\/\/ ?/gm, '');
  if (!cmd || cmd === '--help' || cmd === '-h') {
    console.log(top);
    process.exit(0);
  }
  if (!HELP[cmd]) fail(`unknown subcommand: ${cmd}`, 2);
  if (rest.includes('--help') || rest.includes('-h')) {
    console.log(HELP[cmd]);
    process.exit(0);
  }
  if (cmd === 'hash') {
    if (!rest.length || rest.some((f) => f.startsWith('--'))) fail('hash needs flow files', 2);
    for (const f of rest) console.log(`${flowHash(f)}\t${f}`);
    process.exit(0);
  }
  if (cmd === 'redact') {
    const [flag, list, ...paths] = rest;
    if (flag !== '--secrets' || !list || list.startsWith('--') || !paths.length) fail('redact needs --secrets A,B and then files or folders', 2);
    const names = secretList(list);
    const missing = names.filter((n) => !process.env[n]);
    if (missing.length) fail(`no value in the environment for secret(s) ${missing.join(', ')}: source the env file (nothing was redacted)`);
    out(redactSweep(paths, names));
    process.exit(0);
  }
  const runArg = rest.shift();
  if (!runArg) fail('missing <run> directory', 2);
  // A value flag with no value, or one that starts with --, is a usage error (exit 2) before anything is read or
  // written; --timeout needs a positive number as wait's Number() reads it (07, 1.5). mark --reason takes any text (steps/4-build.md passes "--sequential").
  const VALUE_FLAGS = { mark: ['--mode', '--reason'], summarize: ['--tag'], wait: ['--platforms', '--tag', '--timeout'], build: ['--secrets'] };
  for (let i = 0; i < rest.length; i++) {
    if (!VALUE_FLAGS[cmd].includes(rest[i])) continue;
    const [n, v] = [rest[i], rest[++i]];
    if (v === undefined || (n !== '--reason' && v.startsWith('--'))) fail(`${n} needs a value`, 2);
    if (n === '--timeout' && !(Number(v) > 0 && Number.isFinite(Number(v)))) fail(`${n} needs a positive number`, 2);
  }
  const run = resolve(runArg);
  const opt = (n) => (rest.includes(n) ? rest[rest.indexOf(n) + 1] ?? fail(`${n} needs a value`, 2) : undefined);
  if (cmd === 'summarize') summarize(run, rest[0] ?? fail('missing <platform>', 2), opt('--tag'));
  else {
    if (!existsSync(run)) fail(`no such run directory: ${run}`);
    if (cmd === 'mark') mark(run, rest);
    else if (cmd === 'wait') {
      // Default: the platforms whose pipeline started (it creates logs/<platform>), so an Android-only run never waits for iOS.
      const started = ['android', 'ios'].filter((p) => existsSync(join(run, 'logs', p)));
      await wait(run, opt('--platforms')?.split(',').filter(Boolean) ?? (started.length ? started : ['android', 'ios']), opt('--tag'), Number(opt('--timeout') ?? 1200));
    }
    else build(run, { secrets: secretList(opt('--secrets')) });
  }
}
