import { closeSync, fchmodSync, fsyncSync, mkdirSync, openSync, readFileSync, renameSync, rmSync, writeFileSync } from 'node:fs';
import { randomUUID } from 'node:crypto';
import { join } from 'node:path';

const STAGES = Object.freeze(['Reported', 'Reproduced', 'Fixed', 'Verified', 'Released']);
const MAX_NOTE = 4000;
const isObject = value => value !== null && typeof value === 'object' && !Array.isArray(value);
const isEntry = value => isObject(value)
  && STAGES.includes(value.stage)
  && typeof value.note === 'string'
  && typeof value.at === 'string'
  && Number.isSafeInteger(value.revision) && value.revision > 0
  && Array.isArray(value.history);

// Synchronous I/O keeps each read-check-write indivisible within one process.
// Only one process may write to a folder; there is no cross-process lock.
export function tracker(folder) {
  const file = join(folder, 'triage.json');

  function all() {
    let text;
    try {
      text = readFileSync(file, 'utf8');
    } catch (error) {
      if (error.code === 'ENOENT') return Object.create(null);
      throw error;
    }
    const data = JSON.parse(text);
    // Fail on damaged data rather than overwrite it on the next post.
    if (!isObject(data) || !Object.values(data).every(isEntry)) throw new Error(`Invalid triage data: ${file}`);
    return Object.assign(Object.create(null), Object.fromEntries(Object.entries(data)));
  }

  function save(data) {
    mkdirSync(folder, { recursive: true, mode: 0o700 });
    const temporary = join(folder, `.triage-${randomUUID()}.tmp`);
    try {
      const fd = openSync(temporary, 'wx', 0o600);
      try {
        fchmodSync(fd, 0o600);
        writeFileSync(fd, JSON.stringify(data));
        fsyncSync(fd);
      } finally {
        closeSync(fd);
      }
      renameSync(temporary, file);
    } finally {
      rmSync(temporary, { force: true });
    }
    const directory = openSync(folder, 'r');
    try {
      fsyncSync(directory);
    } finally {
      closeSync(directory);
    }
  }

  function post(input, reports) {
    const { id, stage, note, revision } = input ?? {};
    if (typeof id !== 'string' || !id || !Array.isArray(reports) || !reports.some(report => report?.id === id)) return null;
    if (!STAGES.includes(stage) || typeof note !== 'string' || note.length > MAX_NOTE || note.includes('\0')) return null;
    if (!Number.isSafeInteger(revision) || revision < 0) return null;

    const data = all();
    // data has no prototype, so ids such as "constructor" or "__proto__" are ordinary keys.
    const current = data[id];
    if (revision !== (current?.revision ?? 0)) return null;

    const change = { stage, note, at: new Date().toISOString(), revision: revision + 1 };
    const entry = { ...change, history: [...(current?.history ?? []), change] };
    data[id] = entry;
    save(data);
    return entry;
  }

  return { all, post };
}
