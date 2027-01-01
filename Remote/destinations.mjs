// Release destinations: read-only readiness checks for locally registered distribution targets.
// Never publishes, uses the network, or executes artifacts.
//
// Input schema: config = Array (max 64) of
//   { name: string(1-80), platform: 'macOS'|'web'|'CLI'|'internal', channel: string(1-40),
//     path: absolute string(max 1024), version: string(1-64, [0-9A-Za-z.+_-]),
//     sha256?: 64 hex chars (regular files only; not .app bundles or directories) }
// Output schema: Array, in input order, of
//   { name, platform, channel, version, status: 'prepared'|'blocked', detail: string(max 600) }
// Throws TypeError if config is not an array, RangeError if it is too long. Bad entries become 'blocked'.
import { createHash } from 'node:crypto';
import { execFile } from 'node:child_process';
import { constants, createReadStream } from 'node:fs';
import { access, lstat, readdir, stat } from 'node:fs/promises';
import { extname, isAbsolute, join, normalize } from 'node:path';
import { promisify } from 'node:util';

const run = promisify(execFile);
const MAX_TARGETS = 64, MAX_BYTES = 8 * 1024 ** 3, MAX_DETAIL = 600;
const TOOL_TIMEOUT_MS = 120_000, HASH_TIMEOUT_MS = 300_000;
const PLATFORMS = new Set(['macOS', 'web', 'CLI', 'internal']);
const MAC_TYPES = new Set(['.app', '.dmg', '.pkg']);

class Blocked extends Error {}
const block = (message) => { throw new Blocked(message); };
const clean = (value, max) => String(value).replace(/[\p{Cc}\p{Cf}\s]+/gu, ' ').trim().slice(0, max);
const label = (value, max) => (typeof value === 'string' ? clean(value, max) : '');

function text(value, field, max) {
  if (typeof value !== 'string' || !value.trim()) block(`${field} must be a non-empty string`);
  if (value.length > max) block(`${field} exceeds ${max} characters`);
  if (/\p{Cc}/u.test(value)) block(`${field} contains control characters`);
  return value;
}

function validate(entry) {
  if (!entry || typeof entry !== 'object' || Array.isArray(entry)) block('entry must be an object');
  text(entry.name, 'name', 80);
  text(entry.channel, 'channel', 40);
  if (!PLATFORMS.has(entry.platform)) block('platform must be macOS, web, CLI or internal');
  if (!/^[0-9A-Za-z.+_-]+$/.test(text(entry.version, 'version', 64))) block('version has invalid characters');
  if (!isAbsolute(text(entry.path, 'path', 1024))) block('path must be absolute');
  const { sha256 } = entry;
  if (sha256 !== undefined && (typeof sha256 !== 'string' || !/^[0-9a-f]{64}$/i.test(sha256))) block('sha256 must be 64 hex characters');
  return { platform: entry.platform, version: entry.version, path: normalize(entry.path).replace(/(.)\/+$/, '$1'), sha256: sha256?.toLowerCase() };
}

async function fingerprint(path) {
  const hash = createHash('sha256');
  const signal = AbortSignal.timeout(HASH_TIMEOUT_MS);
  for await (const chunk of createReadStream(path, { signal })) hash.update(chunk);
  return hash.digest('hex');
}

async function tool(file, args, failure) {
  try {
    const { stdout, stderr } = await run(file, args, { timeout: TOOL_TIMEOUT_MS, maxBuffer: 1024 * 1024, env: { PATH: '/usr/bin:/bin:/usr/sbin:/sbin', LC_ALL: 'C' } });
    return `${stdout}\n${stderr}`.trim();
  } catch (error) {
    return block(`${failure}: ${error.killed ? 'timed out' : clean(error.stderr || error.stdout || error.message, 300)}`);
  }
}

async function verifyMac(path, type, version) {
  if (process.platform !== 'darwin') block('macOS verification requires a macOS host');
  if (type === '.pkg') await tool('/usr/sbin/pkgutil', ['--check-signature', path], 'package signature check failed');
  else await tool('/usr/bin/codesign', ['--verify', '--deep', '--strict', path], 'code signature invalid');
  if (type === '.app') {
    const found = await tool('/usr/bin/plutil', ['-extract', 'CFBundleShortVersionString', 'raw', '-o', '-', join(path, 'Contents/Info.plist')], 'cannot read app version');
    if (found !== version) block(`app version is ${found}, expected ${version}`);
  }
  const mode = { '.app': ['execute'], '.pkg': ['install'], '.dmg': ['open', '--context', 'context:primary-signature'] }[type];
  const verdict = await tool('/usr/sbin/spctl', ['--assess', '--verbose=2', '--type', ...mode, path], 'Gatekeeper rejected');
  return `signature valid; Gatekeeper accepted (${/source=(.+)/.exec(verdict)?.[1] ?? 'source not reported'})`;
}

async function inspect({ platform, path, version, sha256 }) {
  if ((await lstat(path)).isSymbolicLink()) block('artifact is a symbolic link; register the real path');
  const info = await stat(path), type = extname(path).toLowerCase(), notes = [];
  if (!info.isFile() && !info.isDirectory()) block('artifact is not a regular file or directory');
  if (platform === 'macOS' && !MAC_TYPES.has(type)) block('macOS artifact must be .app, .dmg or .pkg');
  if (platform === 'macOS' && info.isDirectory() !== (type === '.app')) block(`${type} artifact has the wrong file type`);
  if (platform === 'CLI' && !info.isFile()) block('CLI artifact must be a file');
  await access(path, info.isDirectory() ? constants.R_OK | constants.X_OK : constants.R_OK);
  if (info.isDirectory()) {
    if (sha256) block('sha256 applies to files only; register an archive to pin a fingerprint');
    if (!(await readdir(path)).length) block('artifact directory is empty');
    notes.push('directory present; no fingerprint');
  } else {
    if (!info.size || info.size > MAX_BYTES) block(info.size ? 'artifact exceeds 8 GiB' : 'artifact is empty');
    const actual = await fingerprint(path), after = await stat(path);
    if (after.size !== info.size || after.mtimeMs !== info.mtimeMs) block('artifact changed while being checked');
    if (sha256 && actual !== sha256) block(`sha256 mismatch: expected ${sha256}, got ${actual}`);
    notes.push(`${info.size} bytes; sha256 ${actual} (${sha256 ? 'matches' : 'not pinned'})`);
  }
  if (platform === 'macOS') notes.push(await verifyMac(path, type, version));
  if (type !== '.app') notes.push('version as declared, not read from artifact');
  return notes.join('; ');
}

function explain(error) {
  if (error instanceof Blocked) return error.message;
  const known = { ENOENT: 'artifact not found', ENOTDIR: 'artifact not found', EACCES: 'artifact not readable', EPERM: 'artifact not readable', ABORT_ERR: 'fingerprint timed out' };
  return known[error?.code] ?? `check failed: ${error?.code ?? error?.message ?? 'unknown error'}`;
}

export async function destinations(config) {
  if (!Array.isArray(config)) throw new TypeError('config must be an array');
  if (config.length > MAX_TARGETS) throw new RangeError(`config exceeds ${MAX_TARGETS} targets`);
  const results = [];
  for (const entry of config) { // Sequential: hashing and Gatekeeper checks are disk-heavy.
    let status = 'prepared', detail;
    try { detail = await inspect(validate(entry)); } catch (error) { status = 'blocked'; detail = explain(error); }
    results.push({ name: label(entry?.name, 80) || '(unnamed)', platform: PLATFORMS.has(entry?.platform) ? entry.platform : 'unknown',
      channel: label(entry?.channel, 40), version: label(entry?.version, 64), status, detail: clean(detail, MAX_DETAIL) });
  }
  return results;
}
