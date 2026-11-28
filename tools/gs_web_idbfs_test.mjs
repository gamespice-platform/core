// node tools/gs_web_idbfs_test.mjs: gs_web.js's IDBFS key-walk cache against a mocked IndexedDB,
// driven the way Emscripten 4's IDBFS.getRemoteSet and reconcile drive it. No browser needed.
// Checks: the first save walks, later saves are answered from memory with the same set, committed
// put/delete keep it right, a count() mismatch (another tab) or an abort walks again, and the saves are numbered.
import fs from 'node:fs';
import vm from 'node:vm';
import path from 'node:path';
import { fileURLToPath } from 'node:url';

const here = path.dirname(fileURLToPath(import.meta.url));
const src = fs.readFileSync(path.join(here, '../addons/gs_core/web/gs_web.js'), 'utf8');

const tick = (fn) => setImmediate(fn);
class Req { constructor() { this.onsuccess = null; this.onerror = null; this.result = undefined; } }
class Tx {
  constructor(db, mode) { this.db = db; this.mode = mode; this.l = { complete: [], abort: [] }; this.pending = 0; this.fail = false; this.oncomplete = null; this.onabort = null; this.onerror = null; tick(() => this._maybeEnd()); }
  addEventListener(t, f) { this.l[t].push(f); }
  objectStore() { return new IDBObjectStore(this); }
  _req(work) { const r = new Req(); this.pending++; tick(() => { r.result = work(); this.pending--; if (r.onsuccess) r.onsuccess({ target: r }); tick(() => this._maybeEnd()); }); return r; }
  _maybeEnd() { if (this.pending || this.ended) return; this.ended = true; const t = this.fail ? 'abort' : 'complete'; if (!this.fail) Object.assign(this.db.data, this.staged || {}); for (const k of this.deleted || []) delete this.db.data[k]; this.l[t].forEach((f) => f({})); const h = this.fail ? this.onabort : this.oncomplete; if (h) h({ target: { error: 'x' }, preventDefault() {} }); }
}
class IDBObjectStore {
  constructor(tx) { this.transaction = tx; this.name = 'FILE_DATA'; }
  index(name) { return new IDBIndex(this, name); }
  count() { return this.transaction._req(() => Object.keys(this.transaction.db.data).length); }
  put(value, key) { const tx = this.transaction; tx.staged = tx.staged || {}; return tx._req(() => { tx.staged[key] = value; }); }
  delete(key) { const tx = this.transaction; tx.deleted = tx.deleted || []; return tx._req(() => { tx.deleted.push(key); }); }
}
let realSteps = 0;
class IDBIndex {
  constructor(store, name) { this.objectStore = store; this.name = name; }
  openKeyCursor() {
    const r = new Req(); const keys = Object.keys(this.objectStore.transaction.db.data).sort(); let i = 0;
    const tx = this.objectStore.transaction; const data = tx.db.data;
    const fire = () => { tx.pending++; tick(() => { tx.pending--; realSteps++; r.result = i < keys.length ? { primaryKey: keys[i], key: data[keys[i]].timestamp, continue() { i++; fire(); } } : null; r.onsuccess({ target: r }); tick(() => tx._maybeEnd()); }); };
    fire();
    return r;
  }
}

const ctx = { window: {}, console: { error() {}, log: console.log }, performance, IDBIndex, IDBObjectStore, WeakMap, Date, Object, Math, document: { addEventListener() {} }, navigator: {}, setTimeout, clearTimeout };
ctx.window.addEventListener = () => {};
vm.createContext(ctx);
vm.runInContext(src, ctx);
const w = ctx.window.gsWeb;

// IDBFS, as in Emscripten 4.0.20 (getRemoteSet + reconcile, local -> remote).
function getRemoteSet(db, cb) {
  const entries = {}; const tx = new Tx(db, 'readonly'); const index = tx.objectStore('FILE_DATA').index('timestamp');
  index.openKeyCursor().onsuccess = (event) => { const c = event.target.result; if (!c) return cb({ db, entries }); entries[c.primaryKey] = { timestamp: c.key }; c.continue(); };
}
function sync(db, local) {
  return new Promise((resolve) => getRemoteSet(db, (remote) => {
    const create = Object.keys(local).filter((k) => !remote.entries[k] || remote.entries[k].timestamp.getTime() !== local[k].getTime());
    const remove = Object.keys(remote.entries).filter((k) => !local[k]);
    if (!create.length && !remove.length) return resolve(remote);
    const tx = new Tx(db, 'readwrite'); const store = tx.objectStore('FILE_DATA');
    tx.oncomplete = () => resolve(remote); tx.onabort = () => resolve(remote);
    for (const p of create) store.put({ timestamp: local[p], contents: 1 }, p);
    for (const p of remove) store.delete(p);
  }));
}

let failed = 0; let passed = 0;
const check = (ok, what) => { if (ok) passed++; else { failed++; console.log('FAIL', what); } };
const sameSet = (remote, db) => { const a = Object.keys(remote.entries).sort(); const b = Object.keys(db.data).sort(); return a.join() === b.join() && a.every((k) => remote.entries[k].timestamp.getTime() === db.data[k].timestamp.getTime()); };
const db = { name: '/userfs', data: {} };
const T = (n) => new Date(1000 * n);
const local = {}; for (let i = 0; i < 50; i++) local['/userfs/f' + i] = T(1);

let r = await sync(db, local);
check(w.idbWalks === 1 && w.idbCacheServed === 0, 'the first save walks the store');
check(Object.keys(db.data).length === 50, 'and writes 50 files');
check(w.idbSyncStarted === 1 && w.idbSyncDone === 1, 'save 1 is numbered and complete');
const stepsAfterFirst = realSteps;
local['/userfs/f3'] = T(2); delete local['/userfs/f4']; local['/userfs/new'] = T(3);
r = await sync(db, local);
check(realSteps === stepsAfterFirst && w.idbCacheServed === 1, 'the second save is answered from memory, no cursor step');
r = await sync(db, local);
check(sameSet(r, db), 'the remembered set matches the store after a put and a delete');
check(r.entries['/userfs/f3'].timestamp.getTime() === 2000 && !r.entries['/userfs/f4'], 'with the new timestamp and without the deleted file');
check(w.idbSyncDone === w.idbSyncStarted && w.idbSyncStarted === 3, 'every save completed and numbered');
// Another tab adds a file: count() differs, so the next save walks.
db.data['/userfs/other'] = { timestamp: T(9) };
r = await sync(db, local);
check(w.idbWalks === 2 && r.entries['/userfs/other'], 'a count mismatch walks again and sees the other file');
// A save whose transaction aborts drops the copy.
const origPut = IDBObjectStore.prototype.put;
local['/userfs/f5'] = T(7);
IDBObjectStore.prototype.put = function (v, k) { this.transaction.fail = true; return origPut.call(this, v, k); };
const walksBefore = w.idbWalks;
await sync(db, local);
IDBObjectStore.prototype.put = origPut;
check(w.idbSyncFailed === 1 && w.idbSyncDone < w.idbSyncStarted, 'an aborted save is counted and not complete');
const beforeRetry = { data: { ...db.data } };
r = await sync(db, local);
check(w.idbWalks === walksBefore + 1 && sameSet(r, beforeRetry), 'after an abort the next save walks and reads the store as it is');
r = await sync(db, local);
check(sameSet(r, db) && db.data['/userfs/f5'].timestamp.getTime() === 7000, 'and the retried write landed');

console.log(`${passed} passed, ${failed} failed`);
process.exit(failed ? 1 : 0);
