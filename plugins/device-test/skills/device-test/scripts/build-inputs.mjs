#!/usr/bin/env node
// What the app's build needs besides the commit: env vars and git-ignored files (Node 18+, git; no dependencies).
//
//   node build-inputs.mjs scan <app dir>
//   node build-inputs.mjs check --config FILE --repo DIR
//   node build-inputs.mjs copy --config FILE --repo DIR --worktree DIR
//   node build-inputs.mjs remove --config FILE --worktree DIR
//
// scan (setup): env names read by app.config.*, app.json, eas.json, .env.example, Gradle files and Podfile, whether
//   each is set now, where it is read, and which docs mention it; plus local files such as google-services.json that
//   exist but are git-ignored, so a worktree lacks them. Reads no .env file and prints no values.
// check (preflight): config buildEnv names without a value and localFiles missing in the checkout (exit 0; "ok").
// copy: copies localFiles from the checkout into the worktree (own/member PRs only). remove: deletes those copies
//   from the worktree, before an untrusted PR is installed there. Exit 1 on a real error, 2 on usage.
import { spawnSync } from 'node:child_process';
import { copyFileSync, existsSync, lstatSync, mkdirSync, readFileSync, readdirSync, realpathSync, rmSync, statSync } from 'node:fs';
import { basename, dirname, isAbsolute, join, relative, resolve, sep } from 'node:path';
import { fileURLToPath } from 'node:url';

const out = (o) => console.log(JSON.stringify(o));
const fail = (msg, code = 1) => {
  out({ error: msg });
  process.exit(code);
};
process.on('uncaughtException', (e) => fail(e.message));

const [cmd, ...rest] = process.argv.slice(2);
if (!cmd || cmd === '--help' || cmd === '-h' || rest.includes('--help')) {
  console.log(readFileSync(fileURLToPath(import.meta.url), 'utf8').split('\n').slice(1, 15).join('\n').replace(/^\/\/ ?/gm, ''));
  process.exit(0);
}
const NEEDS = { scan: [], check: ['config', 'repo'], copy: ['config', 'repo', 'worktree'], remove: ['config', 'worktree'] };
if (!NEEDS[cmd]) fail(`unknown subcommand: ${cmd}`, 2);

const LOCAL = /^(google-services\.json|GoogleService-Info\.plist|\.env(\..+)?|local\.properties|sentry\.properties|.*\.keystore|.*\.jks)$/;
const SKIP = new Set(['node_modules', '.git', 'Pods', 'build', 'dist', '.expo', '.gradle', '.device-test', '.claude']);
function walk(dir, depth, acc = []) {
  for (const e of readdirSync(dir, { withFileTypes: true })) {
    if (e.isDirectory()) {
      if (depth > 0 && !SKIP.has(e.name)) walk(join(dir, e.name), depth - 1, acc);
    } else if (e.isFile()) acc.push(join(dir, e.name));
  }
  return acc;
}

function scan(app) {
  const found = new Map();
  const add = (name, where) => (found.get(name) ?? found.set(name, new Set()).get(name)).add(where);
  // A git-ignored folder (Expo's generated android/ and ios/) is build output, not an input.
  const ignored = (f) => spawnSync('git', ['check-ignore', '-q', f], { cwd: app }).status === 0;
  const dirIgnored = new Map();
  const generated = (f) => {
    const d = dirname(f);
    if (d === app) return false;
    if (!dirIgnored.has(d)) dirIgnored.set(d, ignored(d));
    return dirIgnored.get(d);
  };
  const files = walk(app, 3).filter((f) => !generated(f));
  const rel = (f) => relative(app, f).split(sep).join('/');
  for (const f of files) {
    const b = basename(f);
    const read = () => readFileSync(f, 'utf8');
    if (/^app\.config\.[cm]?[jt]s$/.test(b)) {
      for (const m of read().matchAll(/process\.env(?:\.([A-Za-z_]\w*)|\[['"]([A-Za-z_]\w*)['"]\])/g)) add(m[1] ?? m[2], rel(f));
    } else if (/\.gradle(\.kts)?$/.test(b)) {
      for (const m of read().matchAll(/System\.getenv\(\s*['"]([A-Za-z_]\w*)['"]\s*\)|System\.env\.([A-Za-z_]\w*)/g)) add(m[1] ?? m[2], rel(f));
    } else if (b === 'Podfile') {
      for (const m of read().matchAll(/ENV\[['"]([A-Za-z_]\w*)['"]\]/g)) add(m[1], rel(f));
    } else if (/^\.env\.(example|sample|template)$/.test(b)) {
      for (const m of read().matchAll(/^\s*(?:export\s+)?([A-Za-z_]\w*)\s*=/gm)) add(m[1], rel(f));
    } else if (b === 'eas.json') {
      try {
        for (const p of Object.values(JSON.parse(read()).build ?? {})) for (const n of Object.keys(p?.env ?? {})) add(n, rel(f));
      } catch {} // a broken eas.json is the build's problem, not setup's
    }
  }
  const docs = files.filter((f) => /\.mdx?$/i.test(f)).map((f) => [rel(f), readFileSync(f, 'utf8')]);
  const env = [...found].map(([name, where]) => ({
    name,
    set: Boolean(process.env[name]),
    read_by: [...where].sort(),
    docs: docs.filter(([, t]) => new RegExp(`\\b${name}\\b`).test(t)).map(([p]) => p).slice(0, 5),
  }));
  env.sort((a, b) => a.name.localeCompare(b.name));
  const local_files = files.filter((f) => LOCAL.test(basename(f)) && !/\.(example|sample|template)$/.test(f) && ignored(f)).map(rel).sort();
  out({ app, env, local_files });
}

if (cmd === 'scan') {
  if (rest.length !== 1 || rest[0].startsWith('--')) fail('scan needs one <app dir>', 2);
  const app = resolve(rest[0]);
  if (!existsSync(app)) fail(`no such directory: ${app}`);
  scan(app);
} else {
  const o = {};
  for (let i = 0; i < rest.length; i += 2) {
    const n = rest[i].slice(2);
    if (!rest[i].startsWith('--') || !NEEDS[cmd].includes(n)) fail(`unknown argument: ${rest[i]}`, 2);
    if (!rest[i + 1] || rest[i + 1].startsWith('--')) fail(`${rest[i]} needs a value`, 2);
    o[n] = rest[i + 1];
  }
  for (const n of NEEDS[cmd]) if (!o[n]) fail(`--${n} is required`, 2);
  const config = JSON.parse(readFileSync(o.config, 'utf8'));
  const files = config.localFiles ?? [];
  // Paths come from a committable file: they must stay inside the checkout and the worktree, symlinks included.
  const inside = (root, p) => {
    const top = realpathSync(root);
    const full = resolve(top, p);
    if (isAbsolute(p) || !full.startsWith(top + sep)) fail(`localFiles path leaves the repository: ${p}`);
    let dir = dirname(full);
    while (!existsSync(dir)) dir = dirname(dir);
    const real = realpathSync(dir);
    if (real !== top && !real.startsWith(top + sep)) fail(`localFiles path goes through a symlink out of the repository: ${p}`);
    return full;
  };
  if (cmd === 'check') {
    const missing_env = (config.buildEnv ?? []).filter((n) => !process.env[n]);
    const missing_files = files.filter((p) => !existsSync(inside(o.repo, p)));
    out({ ok: !missing_env.length && !missing_files.length, missing_env, missing_files });
  } else if (cmd === 'copy') {
    const pairs = files.map((p) => [p, inside(o.repo, p), inside(o.worktree, p)]);
    for (const [p, from] of pairs) if (!existsSync(from) || !statSync(from).isFile()) fail(`localFiles: no file ${p} in the checkout`);
    for (const [, from, to] of pairs) {
      mkdirSync(dirname(to), { recursive: true });
      if (lstatSync(to, { throwIfNoEntry: false })?.isSymbolicLink()) rmSync(to);
      copyFileSync(from, to);
    }
    out({ copied: files });
  } else {
    const removed = files.filter((p) => {
      const to = inside(o.worktree, p);
      const there = Boolean(lstatSync(to, { throwIfNoEntry: false }));
      if (there) rmSync(to);
      return there;
    });
    out({ removed });
  }
}
