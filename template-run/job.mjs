// One job on GitHub's machine (.github/workflows/template-run.yml), in three calls:
//
//   job.mjs open          the sealed tree into $RUNNER_TEMP/flouest, its template lists written again from the folders
//                         it holds, and MODULES_KEY for the cache of its node_modules
//   job.mjs run <job>     the job's commands, one after another, as the tree's own remote-job.json names them
//   job.mjs seal <job>    what they wrote and said, sealed into $RUNNER_TEMP/result
//
// The runner repository is public and the tree is not. So the log says each command's number, how it ended and how long
// it took, and nothing of what it was or said: that comes back sealed.
import { spawnSync } from 'node:child_process';
import { createHash } from 'node:crypto';
import { appendFileSync, closeSync, existsSync, mkdirSync, openSync, readdirSync, readFileSync, statSync, writeFileSync } from 'node:fs';
import { cpus, freemem, totalmem } from 'node:os';
import { join, relative, sep } from 'node:path';
import { keyOf, open, seal } from './seal.mjs';

const TEMP = process.env.RUNNER_TEMP;
const TREE = join(TEMP, 'flouest');
const SAID = join(TREE, 'remote-said');
const [command, job] = process.argv.slice(2);
const jobs = () => JSON.parse(readFileSync(join(TREE, 'remote-job.json'), 'utf8')).jobs;

if (command === 'open') {
  const start = Date.now();
  await open('template-run/tree', TREE, keyOf(process.env.FLOUEST_KEY));
  const lists = spawnSync(process.execPath, ['Template/template-pipeline-journal/bundleFiles.mjs', '--write'], { cwd: TREE, encoding: 'utf8' });
  if (lists.status !== 0) { console.error('open: the template lists were not written'); process.exit(1); }
  const locks = createHash('sha256');
  for (const folder of ['app', 'mvp-editor-version-3']) locks.update(readFileSync(join(TREE, folder, 'package-lock.json')));
  appendFileSync(process.env.GITHUB_ENV, `MODULES_KEY=${locks.digest('hex').slice(0, 16)}-node${process.version}\n`);
  console.log(`open: ${((Date.now() - start) / 1000).toFixed(1)} s; ${cpus().length} processors, ${(totalmem() / 2 ** 30).toFixed(1)} GB, ${(freemem() / 2 ** 30).toFixed(1)} GB free`);
} else if (command === 'run') {
  mkdirSync(SAID, { recursive: true });
  const took = [];
  const missed = new Set();
  let whole = false;
  for (const [n, one] of jobs()[job].commands.entries()) {
    const start = Date.now();
    const once = () => {
      const out = openSync(join(SAID, `${job}-${n}.out`), 'w');
      const err = openSync(join(SAID, `${job}-${n}.err`), 'w');
      const made = spawnSync(process.execPath, one.args, { cwd: join(TREE, one.in ?? '.'), stdio: ['ignore', out, err], env: { ...process.env, FLOUEST_KEY: '', ZEROTEX_ARCHIVES: join(TEMP, 'caches/package-archives'), ...one.env, GH_TOKEN: '' } });
      closeSync(out); closeSync(err);
      return made;
    };
    let made = once();
    // The mirror refuses this machine, so a package that is not in the store fails with HTTP 403, whatever asked for it.
    const said = ['out', 'err'].map((end) => readFileSync(join(SAID, `${job}-${n}.${end}`), 'utf8')).join('\n');
    if (/HTTP 403/.test(said) && !whole) {
      for (const [, name] of said.matchAll(/download of ([\w.-]+) failed/g)) missed.add(name);
      console.log(`run ${job}: command ${n + 1} needs ${[...missed].join(', ') || 'a package'}, not in the store: every package fetched, and once more`);
      whole = spawnSync('bash', ['template-run/store.sh', 'all'], { stdio: 'inherit' }).status === 0;
      made = once();
    }
    const seconds = (Date.now() - start) / 1000;
    took.push({ n, status: made.status, seconds });
    console.log(`run ${job}: command ${n + 1} ended with ${made.status} after ${seconds.toFixed(1)} s`);
  }
  writeFileSync(join(SAID, `${job}.json`), JSON.stringify({ job, took, missed: [...missed], processors: cpus().length, memory: totalmem() }));
  // It ends well whatever the commands said, which is in the result: a job that fails keeps no cache for the next.
} else if (command === 'seal') {
  const wanted = existsSync(join(TREE, 'remote-job.json')) ? jobs()[job].bring ?? [] : [];
  const leave = new Set(['cache', 'node_modules', '_shared']);
  const files = [];
  const walk = (at) => { if (!existsSync(at)) return; if (statSync(at).isFile()) { files.push(relative(TREE, at).split(sep).join('/')); return; } for (const one of readdirSync(at, { withFileTypes: true })) if (!(one.isDirectory() && leave.has(one.name))) walk(join(at, one.name)); };
  for (const one of [...wanted, 'remote-said']) walk(join(TREE, one));
  mkdirSync(join(TEMP, 'result'), { recursive: true });
  writeFileSync(join(TEMP, 'result-files.txt'), `${files.join('\n')}\n`);
  const size = await seal(TREE, join(TEMP, 'result-files.txt'), join(TEMP, 'result', 'result'), keyOf(process.env.FLOUEST_KEY), 3);
  console.log(`seal ${job}: ${files.length} files, ${(size / 2 ** 20).toFixed(1)} MB`);
} else {
  console.error('job.mjs open | run <job> | seal <job>');
  process.exit(2);
}
