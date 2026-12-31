#!/usr/bin/env node
// Snapshot a checkout with uncommitted work as a commit, for --working-tree runs (Node 18+, git; no dependencies).
//
//   node snapshot.mjs [--repo DIR] [--base REV]
//
// Commits HEAD + staged, unstaged and untracked (not ignored) files to an unreferenced commit, through a temporary
// index: the user's files, index, branch, refs and stash do not change. The skill's worktree checks that SHA out, so
// a working-tree run is installed, built and cached exactly like a PR head. The same content gives the same SHA.
// A clean checkout gives HEAD itself. Never included: .device-test/runs/, .task-loop/, .claude/worktrees/.
// base: --base, else HEAD when dirty, else the merge base with origin's default branch (null when there is none).
// Prints {"sha","head","base","branch","dirty","files":[{"status","path"}],"untracked":[]}: files = base..sha,
// untracked = new files the snapshot added (check them for credentials). Exit 1 on a real error, 2 on usage.
import { spawnSync } from 'node:child_process';
import { copyFileSync, existsSync, mkdtempSync, readFileSync, rmSync, statSync, utimesSync } from 'node:fs';
import { tmpdir } from 'node:os';
import { join, resolve } from 'node:path';
import { fileURLToPath } from 'node:url';

const out = (o) => console.log(JSON.stringify(o));
let tmp = null;
process.on('exit', () => tmp && rmSync(tmp, { recursive: true, force: true }));
const fail = (msg, code = 1) => {
  out({ error: msg });
  process.exit(code);
};
process.on('uncaughtException', (e) => fail(e.message));

const args = process.argv.slice(2);
if (args.includes('--help') || args.includes('-h')) {
  console.log(readFileSync(fileURLToPath(import.meta.url), 'utf8').split('\n').slice(1, 12).join('\n').replace(/^\/\/ ?/gm, ''));
  process.exit(0);
}
const opts = {};
for (let i = 0; i < args.length; i += 2) {
  if (!['--repo', '--base'].includes(args[i])) fail(`unknown argument: ${args[i]}`, 2);
  if (!args[i + 1] || args[i + 1].startsWith('--')) fail(`${args[i]} needs a value`, 2);
  opts[args[i].slice(2)] = args[i + 1];
}
const start = resolve(opts.repo ?? '.');
if (!existsSync(start)) fail(`no such directory: ${start}`);

let cwd = start;
const run = (a, env = {}, input) => spawnSync('git', a, { cwd, input, env: { ...process.env, ...env }, encoding: 'utf8', maxBuffer: 1 << 28 });
const git = (a, env, input) => {
  const r = run(a, env, input);
  if (r.status !== 0) fail(`git ${a[0]}: ${(r.stderr || r.error?.message || '').trim().split('\n')[0]}`);
  return r.stdout;
};
const line = (a, env) => git(a, env).trim();
const maybe = (a) => {
  const r = run(a);
  return r.status === 0 ? r.stdout.trim() || null : null;
};
const zlist = (s) => s.split('\0').filter(Boolean);

cwd = line(['rev-parse', '--show-toplevel']);
const head = maybe(['rev-parse', '-q', '--verify', 'HEAD^{commit}']) ?? fail('the repository has no commits');
if (git(['ls-files', '-u']).trim()) fail('the checkout has unresolved merge conflicts');

tmp = mkdtempSync(join(tmpdir(), 'device-test-snapshot-'));
const index = join(tmp, 'index');
const userIndex = resolve(cwd, line(['rev-parse', '--git-path', 'index']));
if (existsSync(userIndex)) {
  copyFileSync(userIndex, index);
  // Keep the index's own time: git compares it with file times to spot an edit made in the same second as the last
  // commit or checkout. With a newer copy such an edit of equal size would be missed, and the old code tested.
  const { atime, mtime } = statSync(userIndex);
  utimesSync(index, atime, mtime);
}
const env = { GIT_INDEX_FILE: index };
if (!existsSync(index)) git(['read-tree', 'HEAD'], env);
// Not `git add -A` with these excludes: it refuses a path that is also git-ignored, and .device-test/runs usually is.
// A name ending in / is a nested repository (not part of this one's content).
const changed = zlist(git(['ls-files', '-z', '-m', '-d', '-o', '--exclude-standard', '--', '.', ':(exclude).device-test/runs', ':(exclude).task-loop', ':(exclude).claude/worktrees'], env)).filter((p) => !p.endsWith('/'));
if (changed.length) git(['update-index', '--add', '--remove', '--replace', '-z', '--stdin'], env, changed.join('\0') + '\0');
const tree = line(['write-tree'], env);
const dirty = tree !== line(['rev-parse', 'HEAD^{tree}']);
let sha = head;
if (dirty) {
  // Fixed author and HEAD's date: the same content on the same HEAD always gives the same SHA.
  const date = line(['log', '-1', '--format=%cI', 'HEAD']);
  const who = (p) => ({ [`GIT_${p}_NAME`]: 'device-test', [`GIT_${p}_EMAIL`]: 'device-test@localhost', [`GIT_${p}_DATE`]: date });
  sha = line(['commit-tree', tree, '-p', 'HEAD', '-m', 'device-test snapshot of uncommitted changes'], { ...who('AUTHOR'), ...who('COMMITTER') });
}

let base = null;
if (opts.base) base = maybe(['rev-parse', '-q', '--verify', `${opts.base}^{commit}`]) ?? fail(`unknown --base ${opts.base}`);
else if (dirty) base = head;
else for (const r of ['origin/HEAD', 'origin/main', 'origin/master']) if ((base = maybe(['merge-base', r, 'HEAD']))) break;

const files = [];
if (base) {
  const f = zlist(git(['diff', '--name-status', '--no-renames', '-z', base, sha]));
  for (let i = 0; i < f.length; i += 2) files.push({ status: f[i], path: f[i + 1] });
}
const untracked = dirty ? zlist(git(['diff', '--name-only', '--no-renames', '--diff-filter=A', '-z', 'HEAD', sha])) : [];
out({ sha, head, base, branch: maybe(['symbolic-ref', '-q', '--short', 'HEAD']), dirty, files, untracked });
