// node tools/gs_web_idbfs_test.mjs: gs_web.js's IDBFS key-walk cache against a mocked IndexedDB,
// driven the way Emscripten 4's IDBFS.getRemoteSet and reconcile drive it. No browser needed.
// Checks: the first save walks, later saves are answered from memory with the same set, committed
// put/delete keep it right, a count() mismatch (another tab) walks again, an abort changes nothing, the saves are
// numbered, a file over the per-value limit is stored in parts that get() joins again, and a value the
// browser cannot read loads as an empty file dated 0.
import fs from 'node:fs';
import vm from 'node:vm';
import path from 'node:path';
import { fileURLToPath } from 'node:url';

const here = path.dirname(fileURLToPath(import.meta.url));
const src = fs.readFileSync(path.join(here, '../addons/gs_core/web/gs_web.js'), 'utf8');

const tick = (fn) => setImmediate(fn);
class Req { constructor() { this.onsuccess = null; this.onerror = null; this.result = undefined; this.error = null; } }
class KeyRange { constructor(lo, hi) { this.lo = lo; this.hi = hi; } has(k) { return k >= this.lo && k <= this.hi; } }
const IDBKeyRange = { bound: (lo, hi) => new KeyRange(lo, hi) };
const inIndex = (v) => v && v.timestamp instanceof Date;
class Tx {
  constructor(db, mode) { this.db = db; this.mode = mode; this.l = { complete: [], abort: [] }; this.pending = 0; this.fail = false; this.ops = []; this.oncomplete = null; this.onabort = null; this.onerror = null; tick(() => this._maybeEnd()); }
  addEventListener(t, f) { this.l[t].push(f); }
  objectStore() { return new IDBObjectStore(this); }
  _req(work) { const r = new Req(); this.pending++; tick(() => { r.result = work(); this.pending--; if (r.onsuccess) r.onsuccess({ target: r }); tick(() => this._maybeEnd()); }); return r; }
  _maybeEnd() {
    if (this.pending || this.ended) return; this.ended = true; const t = this.fail ? 'abort' : 'complete';
    if (!this.fail) for (const [k, v] of this.ops) { if (k instanceof KeyRange) { for (const x of Object.keys(this.db.data)) if (k.has(x)) delete this.db.data[x]; } else if (v === undefined) delete this.db.data[k]; else this.db.data[k] = v; }
    this.l[t].forEach((f) => f({})); const h = this.fail ? this.onabort : this.oncomplete; if (h) h({ target: { error: 'x' }, preventDefault() {} });
  }
}
const unreadableKeys = new Set(); let lastReadEvent = null;
let maxValue = Infinity; // like Chrome's per-value limit: a bigger put aborts the transaction
class IDBObjectStore {
  constructor(tx) { this.transaction = tx; this.name = 'FILE_DATA'; }
  index(name) { return new IDBIndex(this, name); }
  count() { return this.transaction._req(() => Object.keys(this.transaction.db.data).length); }
  put(value, key) {
    const tx = this.transaction; const c = value && (value.contents || value.part);
    const size = c && c.buffer ? c.buffer.byteLength : 0;
    if (size > maxValue) tx.fail = true;
    tx.ops.push([key, value]); return tx._req(() => undefined);
  }
  delete(key) { const tx = this.transaction; tx.ops.push([key, undefined]); return tx._req(() => undefined); }
  get(key) {
    const d = this.transaction.db.data;
    if (!unreadableKeys.has(key)) return this.transaction._req(() => d[key]);
    // Chrome's "Failed to read large IndexedDB value": the request errors, and the error bubbles to the transaction.
    const r = new Req(); const tx = this.transaction; tx.pending++;
    tick(() => { tx.pending--; r.error = { name: 'DataError', message: 'Failed to read large IndexedDB value' }; const ev = { target: r, stopped: false, prevented: false, preventDefault() { this.prevented = true; }, stopPropagation() { this.stopped = true; } }; if (r.onerror) r.onerror(ev); lastReadEvent = ev; if (!ev.stopped && tx.onerror) tx.onerror(ev); tick(() => tx._maybeEnd()); });
    return r;
  }
  getAll(range) { const d = this.transaction.db.data; return this.transaction._req(() => Object.keys(d).sort().filter((k) => range.has(k)).map((k) => d[k])); }
}
let realSteps = 0;
class IDBIndex {
  constructor(store, name) { this.objectStore = store; this.name = name; }
  count() { const d = this.objectStore.transaction.db.data; return this.objectStore.transaction._req(() => Object.keys(d).filter((k) => inIndex(d[k])).length); }
  openKeyCursor() {
    const r = new Req(); const tx = this.objectStore.transaction; const data = tx.db.data;
    const keys = Object.keys(data).filter((k) => inIndex(data[k])).sort(); let i = 0;
    const fire = () => { tx.pending++; tick(() => { tx.pending--; realSteps++; r.result = i < keys.length ? { primaryKey: keys[i], key: data[keys[i]].timestamp, continue() { i++; fire(); } } : null; r.onsuccess({ target: r }); tick(() => tx._maybeEnd()); }); };
    fire();
    return r;
  }
}

// The engine's "IndexedDB not available: " line carries err.message, often empty; gs_web.js names the error.
const warned = [];
class FakeTx { constructor() { this.l = {}; } addEventListener(t, f) { (this.l[t] = this.l[t] || []).push(f); } fire(t, e) { (this.l[t] || []).forEach((f) => f(e)); } }
class IDBFactory { open() { return new FakeTx(); } }
class IDBDatabase { constructor(name) { this.name = name; } transaction() { return new FakeTx(); } }
const ctx = { window: {}, console: { error() {}, log() {}, warn(m) { warned.push(String(m)); } }, IDBFactory, IDBDatabase, performance, IDBIndex, IDBObjectStore, IDBKeyRange, WeakMap, Date, Object, Math, document: { addEventListener() {} }, navigator: {}, setTimeout, clearTimeout };
ctx.window.addEventListener = () => {};
vm.createContext(ctx);
vm.runInContext(src, ctx);
const w = ctx.window.gsWeb;

// IDBFS, as in Emscripten 4.0.20 (getRemoteSet + reconcile, local -> remote).
function getRemoteSet(db, cb) {
  const entries = {}; const tx = new Tx(db, 'readonly'); const index = tx.objectStore('FILE_DATA').index('timestamp');
  index.openKeyCursor().onsuccess = (event) => { const c = event.target.result; if (!c) return cb({ db, entries }); entries[c.primaryKey] = { timestamp: c.key }; c.continue(); };
}
function sync(db, local, contents = {}) {
  return new Promise((resolve) => getRemoteSet(db, (remote) => {
    const create = Object.keys(local).filter((k) => !remote.entries[k] || remote.entries[k].timestamp.getTime() !== local[k].getTime());
    const remove = Object.keys(remote.entries).filter((k) => !local[k]);
    if (!create.length && !remove.length) return resolve(remote);
    const tx = new Tx(db, 'readwrite'); const store = tx.objectStore('FILE_DATA');
    tx.oncomplete = () => resolve(remote); tx.onabort = () => resolve(remote);
    for (const p of create) store.put({ timestamp: local[p], mode: 33188, contents: contents[p] || 1 }, p);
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
// A save whose transaction aborts leaves the store and the remembered set as they were.
const origPut = IDBObjectStore.prototype.put;
local['/userfs/f5'] = T(7);
IDBObjectStore.prototype.put = function (v, k) { this.transaction.fail = true; return origPut.call(this, v, k); };
const walksBefore = w.idbWalks;
await sync(db, local);
IDBObjectStore.prototype.put = origPut;
check(w.idbSyncFailed === 1 && w.idbSyncDone < w.idbSyncStarted, 'an aborted save is counted and not complete');
const beforeRetry = { data: { ...db.data } };
r = await sync(db, local);
check(w.idbWalks === walksBefore && sameSet(r, beforeRetry), 'an aborted save changed nothing, so the retry is served from memory and matches the store');
r = await sync(db, local);
check(sameSet(r, db) && db.data['/userfs/f5'].timestamp.getTime() === 7000, 'and the retried write landed');

// A file bigger than the per-value limit (the 273 MiB pack) is stored in parts and read back whole.
const load = (key) => new Promise((resolve, reject) => { const g = new Tx(db, 'readonly').objectStore('FILE_DATA').get(key); g.onsuccess = (e) => resolve(e.target.result); g.onerror = reject; });
w.idbPartBytes = 1024; maxValue = 1500;
const big = new Uint8Array(5000); for (let i = 0; i < big.length; i++) big[i] = (i * 7) & 255;
const backing = new Uint8Array(5600); backing.set(big); const view = backing.subarray(0, 5000); // MEMFS spare capacity
const small = new Uint8Array(1000); small.fill(3); const smallView = new Uint8Array(1120).subarray(0, 1000); smallView.set(small);
local['/userfs/pack.pck'] = T(20); local['/userfs/index.json'] = T(20);
const failedBefore = w.idbSyncFailed; const walksBig = w.idbWalks;
await sync(db, local, { '/userfs/pack.pck': view, '/userfs/index.json': smallView });
check(w.idbSyncFailed === failedBefore && db.data['/userfs/index.json'], 'an oversize file no longer aborts the save, and the other file in it lands');
const partKeys = Object.keys(db.data).filter((k) => k.startsWith('/userfs/pack.pck\u0001'));
check(partKeys.length === 5 && db.data['/userfs/pack.pck'].parts === 5 && db.data['/userfs/pack.pck'].contents.length === 0, 'the big file is a head plus 5 parts');
let got = await load('/userfs/pack.pck');
check(got.contents.length === 5000 && got.contents.every((b, i) => b === big[i]) && got.timestamp.getTime() === 20000 && got.mode === 33188, 'get() returns the parted file whole, with its date and mode');
check(db.data['/userfs/index.json'].contents.buffer.byteLength === 1000, 'a small file is stored without MEMFS spare capacity');
r = await sync(db, local);
check(w.idbWalks === walksBig && !r.entries['/userfs/pack.pck\u0001000000'] && sameSet(r, { data: Object.fromEntries(Object.entries(db.data).filter(([, v]) => v.timestamp)) }), 'parts are not files: no walk, no part keys in the remote set');
// The file shrinks below the limit: its parts go.
local['/userfs/pack.pck'] = T(21);
await sync(db, local, { '/userfs/pack.pck': new Uint8Array(10) });
check(!Object.keys(db.data).some((k) => k.startsWith('/userfs/pack.pck\u0001')) && (await load('/userfs/pack.pck')).contents.length === 10, 'a file that shrinks leaves no parts behind');
// Grow it again, then delete it: head and parts go.
local['/userfs/pack.pck'] = T(22);
await sync(db, local, { '/userfs/pack.pck': big });
delete local['/userfs/pack.pck'];
await sync(db, local);
check(!Object.keys(db.data).some((k) => k.startsWith('/userfs/pack.pck')), 'deleting a parted file removes its parts');
// A head whose parts went missing loads as an empty, undated file, so the next save writes it again.
local['/userfs/pack.pck'] = T(23);
await sync(db, local, { '/userfs/pack.pck': big });
delete db.data['/userfs/pack.pck\u0001000002'];
got = await load('/userfs/pack.pck');
check(got.contents.length === 0 && got.timestamp.getTime() === 0, 'a head with missing parts loads empty and dated 0');
// A value the browser can no longer read loads as an empty file dated 0 instead of failing the whole load
// (which made the engine drop IndexedDB for the session), and the transaction never sees the error.
db.data['/userfs/bad.bin'] = { timestamp: T(30), mode: 33188, contents: new Uint8Array(4) };
unreadableKeys.add('/userfs/bad.bin');
const readFailedBefore = w.idbReadFailed;
const loadTx = (key) => new Promise((resolve) => { const tx = new Tx(db, 'readonly'); let txError = null; tx.onerror = (e) => { txError = e; }; const g = tx.objectStore('FILE_DATA').get(key); g.onsuccess = (e) => resolve({ value: e.target.result, txError: () => txError }); g.onerror = (e) => resolve({ error: e, txError: () => txError }); });
const bad = await loadTx('/userfs/bad.bin');
await new Promise((res) => setImmediate(res));
check(bad.value && bad.value.contents.length === 0 && bad.value.timestamp.getTime() === 0 && bad.value.mode === 33188, 'an unreadable value loads empty, dated 0, as a file');
check(!bad.txError() && lastReadEvent.prevented && lastReadEvent.stopped, 'and its error is handled, so the transaction does not fail');
check(w.idbReadFailed === readFailedBefore + 1 && w.idbReadFailedLast.indexOf('/userfs/bad.bin') === 0, 'and it is counted with its path');
unreadableKeys.clear();

// An empty-message DOMException aborts the load's transaction: the engine's line names nothing, the warning names it.
const loadTx2 = new IDBDatabase('/userfs').transaction(['FILE_DATA'], 'readwrite');
loadTx2.error = { name: 'UnknownError', code: 0, message: '' };
loadTx2.fire('abort', {});
ctx.console.log('IndexedDB not available: ');
const named = warned.find((m) => m.indexOf('gs_web: IndexedDB not available because') === 0) || '';
check(named.indexOf('readwrite transaction on /userfs aborted: UnknownError') > 0 && named.indexOf('storage unknown') > 0 && named.indexOf('reads=') > 0, 'an empty "IndexedDB not available" line is followed by a warning naming the DOMException, storage and reads');
const before = warned.length; ctx.console.log('ordinary line');
check(warned.length === before, 'other log lines add no warning');

console.log(`${passed} passed, ${failed} failed`);
process.exit(failed ? 1 : 0);
