#!/usr/bin/env node
// Put one commit into the skill's worktree, ready to build (Node 18+, git; no dependencies).
//
//   node checkout.mjs <sha> --repo DIR --worktree DIR --state DIR --config FILE [--platforms android,ios]
//                     [--untrusted] [--log FILE]
//
// 1. Creates the worktree, or moves it to <sha>: tracked files are reset, untracked ones removed, ignored ones
//    (node_modules, generated android/ios, build outputs) kept. Git hooks do not run.
// 2. Copies the config's localFiles from the checkout into it; with --untrusted removes earlier copies instead.
// 3. Installs dependencies with the frozen-lockfile command (with --untrusted without the config's auth.secrets in the
//    environment), unless lockfiles, package.json files, patches, Node and package manager are those of the last
//    successful install (<state>/deps-key) and node_modules exists. Output: --log, default <state>/install.log.
// 4. Expo with generated native folders: says per platform whether `expo prebuild` must run again, and why. It compares
//    what the native project is generated from (references/project-types.md, "Prebuild triggers") with the record the
//    last prebuild left in android/ or ios/ (.device-test-prebuild.json).
//    With more than one platform the prebuilds run here, one after the other: `expo prebuild --platform ios` also reads
//    and rewrites files under android/ (and the other way round), so none may run next to a pipeline. Output:
//    <log without .log>-prebuild-<platform>.log. When one fails, only that platform's build command fails (it prints
//    the log). With one platform the prebuild stays in front of the build command.
// Prints {"sha","previous_sha","worktree","local_files","install":{"ran","reason",...},"prebuild":{"android":[reasons]},
// "build":{"android":CMD},"release_build":{...}}. build.* is the config's command, for a single platform with the prebuild
// in front when it is needed: pass it to run-platform.sh --build as is. Exit 1 on a real error ({"error","log_tail"}), 2 on usage.
import { spawnSync } from 'node:child_process';
import { createHash } from 'node:crypto';
import { closeSync, existsSync, mkdirSync, openSync, readFileSync, readdirSync, realpathSync, writeFileSync } from 'node:fs';
import { dirname, join, posix, resolve } from 'node:path';
import { fileURLToPath } from 'node:url';

const out = (o) => console.log(JSON.stringify(o));
const fail = (msg, code = 1, extra = {}) => {
  out({ error: msg, ...extra });
  process.exit(code);
};
process.on('uncaughtException', (e) => fail(e.message));

const args = process.argv.slice(2);
if (!args.length || args.includes('--help') || args.includes('-h')) {
  const lines = readFileSync(fileURLToPath(import.meta.url), 'utf8').split('\n').slice(1);
  console.log(lines.slice(0, lines.findIndex((l) => !l.startsWith('//'))).join('\n').replace(/^\/\/ ?/gm, ''));
  process.exit(0);
}
const o = { platforms: 'android,ios' };
const wantSha = args[0].startsWith('--') ? fail('missing <sha>', 2) : args[0];
for (let i = 1; i < args.length; i++) {
  const n = args[i];
  if (n === '--untrusted') o.untrusted = true;
  else if (['--repo', '--worktree', '--state', '--config', '--platforms', '--log'].includes(n)) {
    const v = args[++i];
    if (!v || v.startsWith('--')) fail(`${n} needs a value`, 2);
    o[n.slice(2)] = v;
  } else fail(`unknown argument: ${n}`, 2);
}
for (const n of ['repo', 'worktree', 'state', 'config']) if (!o[n]) fail(`--${n} is required`, 2);
const platforms = o.platforms.split(',').filter(Boolean);
for (const p of platforms) if (!['android', 'ios'].includes(p)) fail(`unknown platform: ${p}`, 2);

const [repo, wt, state] = [resolve(o.repo), resolve(o.worktree), resolve(o.state)];
const run = (cwd, a) => spawnSync('git', ['-c', 'core.hooksPath=/dev/null', ...a], { cwd, encoding: 'utf8', maxBuffer: 1 << 28 });
const git = (cwd, a) => {
  const r = run(cwd, a);
  if (r.status !== 0) fail(`git ${a[0]}: ${(r.stderr || r.error?.message || '').trim().split('\n').pop()}`);
  return r.stdout;
};
const maybe = (cwd, a) => {
  const r = run(cwd, a);
  return r.status === 0 ? r.stdout.trim() || null : null;
};
const sha256 = (x) => createHash('sha256').update(x).digest('hex');
if (!existsSync(repo)) fail(`no such directory: ${repo}`);
const sha = maybe(repo, ['rev-parse', '-q', '--verify', `${wantSha}^{commit}`]) ?? fail(`unknown commit ${wantSha} (fetch it first)`);
const config = JSON.parse(readFileSync(o.config, 'utf8'));
mkdirSync(state, { recursive: true });

// --- 1. worktree ---
let previous = null;
if (existsSync(join(wt, '.git'))) {
  const common = (d) => realpathSync(git(d, ['rev-parse', '--path-format=absolute', '--git-common-dir']).trim());
  const top = (d) => realpathSync(git(d, ['rev-parse', '--show-toplevel']).trim());
  if (common(wt) !== common(repo)) fail(`${wt} belongs to another repository`);
  if (top(wt) === top(repo)) fail("--worktree is the checkout itself: use the skill's own worktree");
  previous = maybe(wt, ['rev-parse', 'HEAD']);
  git(wt, ['checkout', '-q', '--detach', '--force', sha]);
  git(wt, ['clean', '-fdq']);
} else {
  mkdirSync(dirname(wt), { recursive: true });
  // --force: a worktree folder that was removed by hand leaves a record that would block "add".
  git(repo, ['worktree', 'add', '-q', '--force', '--detach', wt, sha]);
}
const appRoot = resolve(wt, config.appRoot ?? '.');
if (!existsSync(appRoot)) fail(`appRoot ${config.appRoot} does not exist at ${sha.slice(0, 7)}`);

// --- 2. git-ignored files the build needs ---
let localFiles = [];
if ((config.localFiles ?? []).length) {
  const tool = join(dirname(fileURLToPath(import.meta.url)), 'build-inputs.mjs');
  const a = o.untrusted ? ['remove', '--config', resolve(o.config), '--worktree', wt] : ['copy', '--config', resolve(o.config), '--repo', repo, '--worktree', wt];
  const res = JSON.parse(spawnSync(process.execPath, [tool, ...a], { encoding: 'utf8' }).stdout || '{"error":"build-inputs.mjs printed nothing"}');
  if (res.error) fail(res.error);
  localFiles = res.copied ?? [];
}

// --- 3. dependencies ---
const log = o.log ? resolve(o.log) : join(state, 'install.log');
// The install and the prebuilds run PR code: with --untrusted no secret reaches them.
const childEnv = { ...process.env };
if (o.untrusted) for (const n of config.auth?.secrets ?? []) delete childEnv[n];
const tree = new Map(git(wt, ['ls-tree', '-r', '-z', sha]).split('\0').filter(Boolean).map((l) => [l.slice(l.indexOf('\t') + 1), l.split(/[ \t]/)[2]]));
const LOCKS = { npm: ['package-lock.json', 'npm-shrinkwrap.json'], yarn: ['yarn.lock'], pnpm: ['pnpm-lock.yaml'], bun: ['bun.lock', 'bun.lockb'] };
const lockedIn = (dir, pm) => LOCKS[pm].some((f) => existsSync(join(dir, f)));
const pm = config.packageManager ?? Object.keys(LOCKS).find((k) => lockedIn(wt, k) || lockedIn(appRoot, k)) ?? 'none';
const install = { ran: false, reason: 'no package manager' };
if (LOCKS[pm]) {
  // The install runs where the lockfile is: the app root, or a parent directory in a monorepo.
  let dir = appRoot;
  while (dir !== wt && !lockedIn(dir, pm)) dir = dirname(dir);
  const frozen = lockedIn(dir, pm);
  if (!frozen) dir = appRoot;
  const pkg = existsSync(join(dir, 'package.json')) ? JSON.parse(readFileSync(join(dir, 'package.json'), 'utf8')) : {};
  const berry = existsSync(join(dir, '.yarnrc.yml')) || /^yarn@([2-9]|\d\d)/.test(pkg.packageManager ?? '');
  const command = !frozen ? `${pm} install` : { npm: 'npm ci', pnpm: 'pnpm install --frozen-lockfile', bun: 'bun install --frozen-lockfile', yarn: berry ? 'yarn install --immutable' : 'yarn install --frozen-lockfile' }[pm];
  const isInput = /(^|\/)(package-lock\.json|npm-shrinkwrap\.json|yarn\.lock|pnpm-lock\.yaml|pnpm-workspace\.yaml|\.pnpmfile\.c?js|bun\.lockb?|package\.json|\.npmrc|\.yarnrc\.yml|(patches|\.yarn\/patches)\/.+)$/;
  const key = sha256([pm, process.version, ...[...tree].filter(([p]) => isInput.test(p)).map(([p, b]) => `${b} ${p}`)].join('\n'));
  const keyFile = join(state, 'deps-key');
  const same = existsSync(keyFile) && readFileSync(keyFile, 'utf8').trim() === key;
  if (!frozen) Object.assign(install, { frozen: false, note: `no ${LOCKS[pm][0]} is committed: a plain install may pick other versions than the author has` });
  if (same && existsSync(join(dir, 'node_modules'))) install.reason = 'same lockfiles, package.json files, patches and Node as the last install';
  else {
    const env = { ...childEnv, CI: '1' };
    mkdirSync(dirname(log), { recursive: true });
    const fd = openSync(log, 'a');
    const t0 = Date.now();
    const r = spawnSync(command, { cwd: dir, env, shell: true, stdio: ['ignore', fd, fd] });
    closeSync(fd);
    if (r.status !== 0) fail(`${command} failed (exit ${r.status ?? r.signal})`, 1, { log, log_tail: readFileSync(log, 'utf8').split('\n').slice(-40) });
    writeFileSync(keyFile, key + '\n');
    Object.assign(install, { ran: true, reason: same ? 'node_modules is missing' : 'lockfiles, package.json files, patches or Node changed', command, seconds: Math.round((Date.now() - t0) / 100) / 10, log });
  }
}

// --- 4. does Expo have to generate the native project again? ---
const RECORD = '.device-test-prebuild.json';
// Everything the generated project depends on: {"file <path>": blob, "dependency <name>": version, ...}.
function prebuildInputs(platform) {
  const app = posix.normalize(`${config.appRoot ?? '.'}/`).replace(/^\.\//, '');
  const inputs = {};
  const add = (p) => (inputs[`file ${p}`] = tree.get(p));
  const paths = [...tree.keys()];
  const configs = paths.filter((p) => p.startsWith(app) && /^app\.(json|config\.[cm]?[jt]s)$/.test(p.slice(app.length)));
  for (const c of configs) {
    add(c);
    // Files the app config names or imports: icons, splash images, fonts, local plugins.
    for (const [, s] of readFileSync(join(wt, c), 'utf8').matchAll(/["'`]([^"'`\n]+)["'`]/g)) {
      const p = posix.normalize(app + s);
      if (tree.has(p)) add(p);
      else if (/^\.\.?\/./.test(s)) for (const q of paths) if (q.startsWith(`${p.replace(/\/$/, '')}/`) || (q.startsWith(`${p}.`) && /^\.([cm]?[jt]sx?|json)$/.test(q.slice(p.length)))) add(q);
    }
  }
  for (const p of paths) {
    const own = p.startsWith(app) ? p.slice(app.length) : '';
    if (/^plugins?\//.test(own) || /^with[A-Z]\w*\.[cm]?[jt]s$/.test(own) || /(^|\/)app\.plugin\.[cm]?[jt]s$/.test(p) || /(^|\/)expo-module\.config\.json$/.test(p) || (platform === 'ios' && p.endsWith('.podspec'))) add(p);
  }
  // Local modules: only which native files exist. The incremental build compiles edits to them.
  const roots = new Set(paths.filter((p) => /(^|\/)expo-module\.config\.json$|\.podspec$/.test(p)).map((p) => posix.dirname(p)));
  for (const p of paths) for (const r of roots) if (p.startsWith(`${r}/${platform}/`)) inputs[`native module file ${p}`] ??= 'present';
  for (const name of Object.keys(JSON.parse(readFileSync(join(appRoot, 'package.json'), 'utf8')).dependencies ?? {})) {
    const d = [appRoot, dirname(appRoot), dirname(dirname(appRoot)), wt].map((x) => join(x, 'node_modules', name)).find((x) => x.startsWith(wt) && existsSync(x));
    if (!d) inputs[`dependency ${name}`] = 'not installed';
    else if (readdirSync(d).some((f) => ['android', 'ios', 'expo-module.config.json', 'app.plugin.js'].includes(f) || f.endsWith('.podspec'))) inputs[`dependency ${name}`] = JSON.parse(readFileSync(join(d, 'package.json'), 'utf8')).version ?? '?';
  }
  for (const f of localFiles) inputs[`local file ${f}`] = sha256(readFileSync(join(wt, f)));
  // Build env the app config or a plugin reads (others, such as EXPO_PUBLIC_*, only reach the bundle or Gradle). Never a
  // value: only whether it is set, and four hex digits to notice a change.
  const code = Object.keys(inputs).filter((k) => /^file .*\.([cm]?[jt]sx?|json)$/.test(k)).map((k) => readFileSync(join(wt, k.slice(5)), 'utf8')).join('\n');
  for (const n of config.buildEnv ?? []) if (code.includes(n)) inputs[`env ${n}`] = process.env[n] ? `set ${sha256(process.env[n]).slice(0, 4)}` : 'not set';
  return inputs;
}
const quote = (s) => `'${s.replaceAll("'", `'\\''`)}'`;
const generated = ['expo-prebuild', 'expo-dev-client'].includes(config.projectType);
const runner = { npm: 'npx', pnpm: 'pnpm exec', yarn: 'yarn', bun: 'bunx' }[pm] ?? 'npx';
// VAR=value in front of the build command (GOOGLE_SERVICES_JSON=./google-services.json …) is meant for the prebuild too.
const leadingEnv = (cmd) => /^\s*(?:[A-Za-z_]\w*=(?:'[^']*'|"[^"]*"|[^\s'"`;&|]*)\s+)+/.exec(cmd)?.[0].trimStart() ?? '';
const prebuild = {}, build = {}, releaseBuild = {};
const targets = platforms.filter((x) => config[x]);
// Read for all platforms before the first prebuild: it edits package.json in the worktree.
const inputsOf = generated ? Object.fromEntries(targets.map((p) => [p, prebuildInputs(p)])) : {};
for (const p of targets) {
  let prefix = () => '';
  prebuild[p] = [];
  if (generated) {
    const now = inputsOf[p];
    const record = join(appRoot, p, RECORD);
    if (!existsSync(join(appRoot, p))) prebuild[p].push(`no generated ${p} project yet`);
    else if (!existsSync(record)) prebuild[p].push(`no record of what the ${p} project was generated from`);
    else {
      const last = JSON.parse(readFileSync(record, 'utf8'));
      const shown = (k, v) => (k.startsWith('dependency ') ? ` ${v ?? 'none'}` : '');
      for (const k of new Set([...Object.keys(last), ...Object.keys(now)])) {
        if (last[k] === now[k]) continue;
        prebuild[p].push(k.startsWith('dependency ') ? `${k}:${shown(k, last[k])} →${shown(k, now[k])}` : `${k} ${last[k] === undefined ? 'added' : now[k] === undefined ? 'removed' : 'changed'}`);
      }
      if (prebuild[p].length > 10) prebuild[p].splice(9, Infinity, `and ${prebuild[p].length - 9} more`);
    }
    if (prebuild[p].length) {
      const wanted = join(state, `prebuild-${p}.json`);
      writeFileSync(wanted, JSON.stringify(now, null, 1) + '\n');
      const generate = (cmd) => `${leadingEnv(cmd)}${runner} expo prebuild --clean --platform ${p} && cp ${quote(wanted)} ${p}/${RECORD}`;
      // "cmp": the release build runs later in the same worktree and then finds the project already generated.
      prefix = (cmd) => `(${appRoot === wt ? '' : `cd ${quote(config.appRoot)} && `}cmp -s ${quote(wanted)} ${p}/${RECORD} || { ${generate(cmd)}; }) && `;
      if (targets.length > 1) {
        const plog = `${log.replace(/\.log$/, '')}-prebuild-${p}.log`;
        mkdirSync(dirname(plog), { recursive: true });
        const fd = openSync(plog, 'w');
        const r = spawnSync('bash', ['-c', generate(config[p].build)], { cwd: appRoot, env: childEnv, stdio: ['ignore', fd, fd] });
        closeSync(fd);
        // A failure stops only this platform: its pipeline then ends as build_failed, with this output in its log.
        prefix = () => (r.status === 0 ? '' : `cat ${quote(plog)}; echo 'expo prebuild --platform ${p} failed'; exit 1; `);
      }
    }
  }
  build[p] = prefix(config[p].build) + config[p].build;
  if (config[p].releaseBuild) releaseBuild[p] = prefix(config[p].releaseBuild) + config[p].releaseBuild;
}
out({ sha, previous_sha: previous, worktree: wt, local_files: localFiles, install, prebuild, build, ...(Object.keys(releaseBuild).length ? { release_build: releaseBuild } : {}) });
