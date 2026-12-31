#!/usr/bin/env node
// Start and stop what a device-test run shares between platforms (Node 18+, no dependencies).
//
//   node services.mjs start <run> --cwd DIR [--metro CMD --metro-port N]
//                                  [--backend CMD --health URL] [--strip-secrets A,B] [--timeout SEC]
//   node services.mjs stop <run> [--lock FILE] [--keep-device]
//
// start: refuses a busy port (never touches a process it did not start), starts Metro and the backend detached with
// output to <run>/logs/metro.log and backend.log, records their pids in <run>/logs/services.json, and waits for
// Metro's /status and the health URL (bundles are prewarmed by run-platform.sh --prewarm, during the builds).
// stop: kills the recorded process trees (a pid that now belongs to another process is left alone) and checks the ports are free; removes adb reverse rules a platform added
// (summary.json adb_reverse_before); shuts down devices whose <run>/logs/boot-<platform>.json says started:true
// (unless --keep-device); writes "state": "released" into the lock file. Prints JSON; exit 1 on a real error, 2 on usage.
import { spawn, spawnSync } from 'node:child_process';
import { openSync, readFileSync, writeFileSync, existsSync, readdirSync, mkdirSync, statSync, realpathSync } from 'node:fs';
import { createConnection } from 'node:net';
import { join, resolve } from 'node:path';
import { fileURLToPath } from 'node:url';

const out = (o) => console.log(JSON.stringify(o));
const fail = (msg, code = 1) => {
  out({ error: msg });
  process.exit(code);
};
// Any uncaught error still ends as one JSON line on stdout (v1 B2), never a stack trace.
process.on('uncaughtException', (e) => fail(e.message));
process.on('unhandledRejection', (e) => fail(e instanceof Error ? e.message : String(e)));
const sleep = (ms) => new Promise((r) => setTimeout(r, ms));
const ADB = [process.env.ANDROID_HOME, process.env.ANDROID_SDK_ROOT].filter(Boolean).map((d) => join(d, 'platform-tools', process.platform === 'win32' ? 'adb.exe' : 'adb')).find(existsSync) ?? 'adb';
const readJson = (p) => (existsSync(p) ? JSON.parse(readFileSync(p, 'utf8')) : null);
const portBusy = (port) =>
  new Promise((res) => {
    const s = createConnection({ host: '127.0.0.1', port }, () => (s.destroy(), res(true)));
    s.on('error', () => res(false));
  });

async function waitFor(check, timeoutMs) {
  const end = Date.now() + timeoutMs;
  while (Date.now() < end) {
    if (await check().catch(() => false)) return true;
    await sleep(1000);
  }
  return false;
}

function killTree(pid) {
  if (process.platform === 'win32') return spawnSync('taskkill', ['/T', '/F', '/PID', String(pid)]).status === 0;
  const kids = spawnSync('pgrep', ['-P', String(pid)], { encoding: 'utf8' }).stdout.split('\n').filter(Boolean);
  kids.forEach((k) => killTree(Number(k)));
  try {
    process.kill(pid);
    return true;
  } catch {
    return false;
  }
}

// Is this pid still the process the run started? A run can be stopped days later, when the system may have given the
// pid to something else. Compares the process's start time (now - ps etime) with the recorded one. Windows: not checked.
function sameProcess(pid, from, to) {
  if (process.platform === 'win32') return true;
  const m = (spawnSync('ps', ['-o', 'etime=', '-p', String(pid)], { encoding: 'utf8' }).stdout ?? '').trim().match(/^(?:(?:(\d+)-)?(\d+):)?(\d+):(\d+)$/);
  if (!m) return false; // no such process
  const [d, h, min, s] = m.slice(1).map((x) => Number(x ?? 0));
  const started = Date.now() - (((d * 24 + h) * 60 + min) * 60 + s) * 1000;
  return started >= from - 60000 && started <= to + 60000;
}

async function start(run, o) {
  const logs = join(run, 'logs');
  mkdirSync(logs, { recursive: true });
  const env = { ...process.env, CI: '1' };
  for (const n of o.strip) delete env[n];
  const services = readJson(join(logs, 'services.json')) ?? {};
  const want = [];
  if (o.metro) want.push({ name: 'metro', cmd: o.metro, port: Number(o.metroPort), ready: async () => (await (await fetch(`http://localhost:${o.metroPort}/status`)).text()).includes('packager-status:running') });
  if (o.backend) {
    if (!o.health) fail('--backend needs --health URL', 2);
    want.push({ name: 'backend', cmd: o.backend, port: Number(new URL(o.health).port || 80), ready: async () => (await fetch(o.health)).ok });
  }
  for (const s of want) if (!s.port) fail(`${s.name}: no port (--metro-port or the health URL's port)`, 2);
  for (const s of want) if (await portBusy(s.port)) fail(`${s.name}: port ${s.port} is already in use; not starting (never stop a process this run did not start)`);
  const result = {};
  for (const s of want) {
    const log = join(logs, `${s.name}.log`);
    const fd = openSync(log, 'a');
    const child = spawn(s.cmd, { cwd: o.cwd, env, shell: true, detached: process.platform !== 'win32', stdio: ['ignore', fd, fd] });
    child.unref();
    services[s.name] = { pid: child.pid, port: s.port, cmd: s.cmd, log: `logs/${s.name}.log`, started_at: new Date().toISOString() };
    writeFileSync(join(logs, 'services.json'), JSON.stringify(services, null, 2) + '\n');
  }
  for (const s of want) {
    const t0 = Date.now();
    const ok = await waitFor(s.ready, o.timeout * 1000);
    result[s.name] = { pid: services[s.name].pid, port: s.port, ready: ok, seconds: Math.round((Date.now() - t0) / 100) / 10 };
    if (!ok) result[s.name].log_tail = readFileSync(join(logs, `${s.name}.log`), 'utf8').split('\n').slice(-20);
  }
  out(result);
  if (Object.values(result).some((r) => r.ready === false)) process.exit(1);
}

async function stop(run, o) {
  const logs = join(run, 'logs');
  const res = { stopped: [], ports_free: {}, reverse_removed: [], devices_shut_down: [], lock: null };
  const services = readJson(join(logs, 'services.json')) ?? {};
  for (const [name, s] of Object.entries(services)) {
    if (s.stopped_at) continue;
    const t = Date.parse(s.started_at);
    if (Number.isNaN(t) || sameProcess(s.pid, t, t)) res.stopped.push({ name, pid: s.pid, killed: killTree(s.pid) });
    else res.stopped.push({ name, pid: s.pid, killed: false, reason: 'not running any more, or the pid now belongs to another process' });
  }
  for (const [name, s] of Object.entries(services)) {
    res.ports_free[name] = await waitFor(async () => !(await portBusy(s.port)), 10000);
    s.stopped_at ??= new Date().toISOString();
  }
  if (Object.keys(services).length) writeFileSync(join(logs, 'services.json'), JSON.stringify(services, null, 2) + '\n');

  // adb reverse rules this run added (the build adds tcp:<metro port>). Only the untagged pipeline's summary knows the
  // rules from before the run: a --tag pipeline starts later and records the rules the main pipeline added as "before".
  const android = existsSync(join(logs, 'android')) ? readdirSync(join(logs, 'android')).filter((f) => /^summary.*\.json$/.test(f)).map((f) => readJson(join(logs, 'android', f))) : [];
  const main = android.find((s) => !s.tag);
  const before = main?.adb_reverse_before;
  const serial = main?.device?.id;
  if (serial && Array.isArray(before)) {
    const now = spawnSync(ADB, ['-s', serial, 'reverse', '--list'], { encoding: 'utf8' }).stdout ?? '';
    for (const remote of now.split('\n').map((l) => l.trim().split(/\s+/)[1]).filter(Boolean))
      if (!before.includes(remote)) res.reverse_removed.push({ remote, ok: spawnSync(ADB, ['-s', serial, 'reverse', '--remove', remote]).status === 0 });
  }

  if (!o.keepDevice)
    for (const p of ['android', 'ios']) {
      const b = readJson(join(logs, `boot-${p}.json`));
      if (!b?.started) continue;
      // The same serial may be another emulator by now: only stop the process this run booted.
      if (p === 'android' && b.pid) {
        const written = statSync(join(logs, 'boot-android.json')).mtimeMs;
        if (!sameProcess(b.pid, written - ((b.boot_seconds ?? 0) + 5) * 1000, written)) {
          res.devices_shut_down.push({ platform: p, id: b.serial, ok: false, reason: 'the emulator this run started is gone' });
          continue;
        }
      }
      const r = p === 'android' ? spawnSync(ADB, ['-s', b.serial, 'emu', 'kill']) : spawnSync('xcrun', ['simctl', 'shutdown', b.udid]);
      res.devices_shut_down.push({ platform: p, id: b.serial ?? b.udid, ok: r.status === 0 });
    }

  if (o.lock) {
    const l = readJson(o.lock);
    if (!l) fail(`cannot read lock ${o.lock}`);
    l.state = 'released';
    writeFileSync(o.lock, JSON.stringify(l) + '\n');
    res.lock = 'released';
  }
  out(res);
}

// realpathSync: installed through a symlink, argv[1] is the link and import.meta.url the real file.
if (process.argv[1] && realpathSync(process.argv[1]) === fileURLToPath(import.meta.url)) {
  const [cmd, ...rest] = process.argv.slice(2);
  const help = readFileSync(fileURLToPath(import.meta.url), 'utf8').split('\n').slice(1, 13).join('\n').replace(/^\/\/ ?/gm, '');
  if (!cmd || cmd === '--help' || cmd === '-h' || rest.includes('--help') || rest.includes('-h')) {
    console.log(help);
    process.exit(0);
  }
  if (!['start', 'stop'].includes(cmd)) fail(`unknown subcommand: ${cmd}`, 2);
  const runArg = rest.shift();
  if (!runArg) fail('missing <run> directory', 2);
  // A value flag with no value, or one that starts with --, is a usage error (exit 2) before anything is started or
  // written; --metro-port and --timeout need a positive number as start's Number() reads them (07, 1.5).
  for (let i = 0; i < rest.length; i++) {
    if (!['--cwd', '--metro', '--metro-port', '--backend', '--health', '--strip-secrets', '--timeout', '--lock'].includes(rest[i])) continue;
    const [n, v] = [rest[i], rest[++i]];
    if (v === undefined || v.startsWith('--')) fail(`${n} needs a value`, 2);
    if ((n === '--metro-port' || n === '--timeout') && !(Number(v) > 0 && Number.isFinite(Number(v)))) fail(`${n} needs a positive number`, 2);
  }
  const opt = (n) => (rest.includes(n) ? rest[rest.indexOf(n) + 1] ?? fail(`${n} needs a value`, 2) : undefined);
  const run = resolve(runArg);
  if (cmd === 'start')
    await start(run, {
      cwd: opt('--cwd') ?? fail('--cwd is required', 2),
      metro: opt('--metro'),
      metroPort: opt('--metro-port') ?? '8081',
      backend: opt('--backend'),
      health: opt('--health'),
      strip: (opt('--strip-secrets') ?? '').split(/[\s,]+/).filter(Boolean),
      timeout: Number(opt('--timeout') ?? 120),
    });
  else await stop(run, { lock: opt('--lock'), keepDevice: rest.includes('--keep-device') });
}
