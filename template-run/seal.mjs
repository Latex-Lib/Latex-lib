// Seals and opens what travels through the public runner repository: a tar, zstd, then AES-256-CBC with a key from
// PBKDF2 (SHA-256, 200,000 rounds), in `openssl enc`'s own form (`Salted__`, the salt, the bytes), as pack.sh and the
// 200-class check seal theirs. So `openssl enc -d -aes-256-cbc -pbkdf2 -iter 200000` opens it too. The same file on
// both sides: remote.mjs here, job.mjs on GitHub's machine.
import { spawn } from 'node:child_process';
import { createCipheriv, createDecipheriv, pbkdf2Sync, randomBytes } from 'node:crypto';
import { createReadStream, createWriteStream, existsSync, mkdirSync, openSync, readSync, closeSync, rmSync, statSync } from 'node:fs';
import { join } from 'node:path';
import { Readable } from 'node:stream';
import { pipeline } from 'node:stream/promises';
import { constants, createZstdCompress, createZstdDecompress } from 'node:zlib';

/** GitHub refuses a file over 100 MB. */
const PART = 90 * 1024 * 1024;
// Windows' own tar: Git Bash's reads `C:` as a machine's name.
const TAR = process.platform === 'win32' ? 'C:/Windows/System32/tar.exe' : 'tar';

const secrets = (key, salt) => { const made = pbkdf2Sync(key, salt, 200000, 48, 'sha256'); return [made.subarray(0, 32), made.subarray(32)]; };
const ended = (child, what) => new Promise((ok, no) => {
  let said = '';
  child.stderr.on('data', (part) => { said += part; });
  child.once('error', no).once('close', (code) => (code === 0 ? ok() : no(new Error(`${what} ended with ${code}: ${said.slice(0, 400)}`))));
});

/** The files `list` names (one a line, relative to `from`) sealed as `<to>.00`, `<to>.01`, …; returns their bytes together. */
export async function seal(from, list, to, key, level = 9) {
  const tar = spawn(TAR, ['-cf', '-', '-C', from, '-T', list], { stdio: ['ignore', 'pipe', 'pipe'] });
  const done = ended(tar, 'tar');
  const salt = randomBytes(8);
  const whole = `${to}.whole`;
  const out = createWriteStream(whole);
  out.write(Buffer.concat([Buffer.from('Salted__'), salt]));
  await Promise.all([done, pipeline(tar.stdout, createZstdCompress({ params: { [constants.ZSTD_c_compressionLevel]: level } }), createCipheriv('aes-256-cbc', ...secrets(key, salt)), out)]);
  const size = statSync(whole).size;
  for (let at = 0, n = 0; at < size; at += PART, n++) await pipeline(createReadStream(whole, { start: at, end: Math.min(size, at + PART) - 1 }), createWriteStream(`${to}.${String(n).padStart(2, '0')}`));
  rmSync(whole);
  return size;
}

/** Opens `<from>.00`, … into the folder `to`. */
export async function open(from, to, key) {
  const parts = [];
  for (let n = 0; existsSync(`${from}.${String(n).padStart(2, '0')}`); n++) parts.push(`${from}.${String(n).padStart(2, '0')}`);
  if (parts.length === 0) throw new Error(`nothing sealed at ${from}`);
  const head = Buffer.alloc(16);
  const file = openSync(parts[0], 'r');
  readSync(file, head, 0, 16, 0);
  closeSync(file);
  if (head.toString('latin1', 0, 8) !== 'Salted__') throw new Error(`${from} is not sealed`);
  mkdirSync(to, { recursive: true });
  const tar = spawn(TAR, ['-xf', '-', '-C', to], { stdio: ['pipe', 'ignore', 'pipe'] });
  const done = ended(tar, 'tar');
  const bytes = async function* () { for (const [n, part] of parts.entries()) yield* createReadStream(part, { start: n === 0 ? 16 : 0 }); };
  await Promise.all([done, pipeline(Readable.from(bytes()), createDecipheriv('aes-256-cbc', ...secrets(key, head.subarray(8))), createZstdDecompress(), tar.stdin)]);
}

/** The key, from a file or the environment, without its line end. */
export const keyOf = (text) => { const key = (text ?? '').trim(); if (key.length < 32) throw new Error('no key, or one too short'); return key; };
export const partsAt = (folder, name) => { const found = []; for (let n = 0; existsSync(join(folder, `${name}.${String(n).padStart(2, '0')}`)); n++) found.push(`${name}.${String(n).padStart(2, '0')}`); return found; };
