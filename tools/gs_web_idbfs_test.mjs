// node tools/gs_web_idbfs_test.mjs: gs_web.js's IDBFS key-walk cache against a mocked IndexedDB,
// driven the way Emscripten 4's IDBFS.getRemoteSet and reconcile drive it. No browser needed.
// Checks: the first save walks, later saves are answered from memory with the same set, committed
// put/delete keep it right, a count() mismatch (another tab) walks again, an abort changes nothing, the saves are
// numbered, a file over the per-value limit is stored in parts that get() joins again, and a value the
// browser cannot read loads as an empty file dated 0. gs-cloud objects stay out of the IDBFS store: the
// load does not list them, saves send them to gs_objects, old copies move there, and downloads are served
// from it after a hash check.
import fs from 'node:fs';
import vm from 'node:vm';
import path from 'node:path';
import { fileURLToPath } from 'node:url';
import { createHash } from 'node:crypto';

const here = path.dirname(fileURLToPath(import.meta.url));
const src = fs.readFileSync(process.env.GS_WEB_JS || path.join(here, '../addons/gs_core/web/gs_web.js'), 'utf8');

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
// gs_objects: a second database with 'blobs' and 'meta'; writes land when the transaction commits.
const objStores = { blobs: new Map(), meta: new Map() };
const objHold = { on: false, waiting: [], release() { this.on = false; const l = this.waiting; this.waiting = []; l.forEach((f) => f()); } }; // a slow gs_objects commit
const objQuota = { fail: 0 }; // the next n blob writes abort with QuotaExceededError
class OTx {
  constructor() { this.l = { complete: [], abort: [], error: [] }; this.pending = 0; this.ops = []; tick(() => this._end()); }
  addEventListener(t, f) { this.l[t].push(f); }
  _req(work) { const r = new Req(); this.pending++; tick(() => { r.result = work(); this.pending--; if (r.onsuccess) r.onsuccess({ target: r }); tick(() => this._end()); }); return r; }
  _end() { if (this.pending || this.ended) return; if (objHold.on) { objHold.waiting.push(() => this._end()); return; } this.ended = true; if (this.failErr) { this.l.abort.forEach((f) => f({ target: { error: this.failErr } })); return; } this.ops.forEach((f) => f()); this.l.complete.forEach((f) => f({})); }
  objectStore(n) {
    const tx = this; const m = objStores[n];
    return { put(v, k) { if (n === 'blobs' && objQuota.fail > 0) { objQuota.fail--; tx.failErr = { name: 'QuotaExceededError', message: 'quota' }; } tx.ops.push(() => m.set(k, v)); return tx._req(() => k); }, delete(k) { tx.ops.push(() => m.delete(k)); return tx._req(() => undefined); },
      clear() { tx.ops.push(() => m.clear()); return tx._req(() => undefined); },
      get(k) { return tx._req(() => m.get(k)); }, getAll() { return tx._req(() => [...m.values()]); }, getAllKeys() { return tx._req(() => [...m.keys()]); } };
  }
}
// A stored database version: opening at a higher one fires onupgradeneeded with the old version, like a browser.
const objDbState = { version: 0, upgrades: [] };
const indexedDB = { open(name, version) { const r = new Req(); tick(() => {
  const old = objDbState.version; r.transaction = new OTx();
  r.result = { objectStoreNames: { contains: () => true }, createObjectStore() {}, transaction: () => new OTx(), close() {} };
  if (version > old) { objDbState.version = version; objDbState.upgrades.push([old, version]); if (r.onupgradeneeded) r.onupgradeneeded({ oldVersion: old, newVersion: version }); }
  r.onsuccess({ target: r }); }); return r; } };
const fetchCalls = [];
const fetchMock = async (url) => { fetchCalls.push(url); return { status: 404, headers: new Headers({ 'content-length': '0' }), arrayBuffer: async () => new ArrayBuffer(0) }; };
const ctx = { window: {}, console: { error() {}, log() {}, warn(m) { warned.push(String(m)); } }, IDBFactory, IDBDatabase, performance, IDBIndex, IDBObjectStore, IDBKeyRange, WeakMap, Date, Object, Math, document: { addEventListener() {} }, navigator: {}, setTimeout, clearTimeout, indexedDB, Blob, crypto, fetch: fetchMock, AbortController };
ctx.window.addEventListener = () => {};
vm.createContext(ctx);
vm.runInContext(src, ctx);
// The object store is on by default; a page that sets window.gsWebObjectStore = false keeps every object in FILE_DATA.
const offCtx = { ...ctx, window: { gsWebObjectStore: false, addEventListener() {} }, IDBFactory: class {}, IDBDatabase: class {}, IDBIndex: class { openKeyCursor() {} },
  IDBObjectStore: class { put() {} delete() {} get() {} } };
vm.createContext(offCtx);
vm.runInContext(src, offCtx);
const w = ctx.window.gsWeb;
w.objMigrateDelayMs = 150; w.objMigratePauseMs = 1; // the move of old objects starts 150 ms after a listing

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
check(offCtx.window.gsWeb.objState === 'off', 'with window.gsWebObjectStore = false the object store stays off (objState ' + offCtx.window.gsWeb.objState + ')');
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
check(w.idbSyncFailed === 1 && w.idbSyncDone === w.idbSyncStarted, 'an aborted save is counted as failed and ends, so it does not hold back the saves after it');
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

// gs-cloud objects stay out of the IDBFS store, so the engine does not read every game's packs at start.
const sha = (b) => createHash('sha256').update(b).digest('hex');
const bytesOf = (n, seed) => { const b = new Uint8Array(n); for (let i = 0; i < n; i++) b[i] = (i * seed + 11) & 255; return b; };
const OP = (h) => `/lazy/godot/app_userdata/G/gs_cloud/objects/${h.slice(0, 2)}/${h}`;
const URL_OF = (h) => `https://cdn.test/g/objects/${h.slice(0, 2)}/${h}`;
const pause = (ms) => new Promise((res) => setTimeout(res, ms));
const fetched = async (id) => { for (let i = 0; i < 2000; i++) { const s = w.fetchPoll(id); if (s) return { info: JSON.parse(s), body: w.fetchTake(id) }; await pause(1); } return null; };
const A = bytesOf(3000, 13); const B = bytesOf(2500, 29); const C = bytesOf(1200, 5);
const a = sha(A); const b = sha(B); const c = sha(C);
const IDX = '/lazy/godot/app_userdata/G/gs_cloud/index.json';
const db2 = { name: '/lazy', data: {}, transaction(stores, mode) { return new Tx(this, mode); } }; // tx.db is the IDBDatabase
// What an older shell left in FILE_DATA: the index, object A whole, object B as a head plus 3 parts.
db2.data[IDX] = { timestamp: T(5), mode: 33188, contents: new Uint8Array(40) };
db2.data[OP(a)] = { timestamp: T(5), mode: 33188, contents: A };
db2.data[OP(b)] = { timestamp: T(5), mode: 33188, contents: new Uint8Array(0), parts: 3, size: B.length };
for (let i = 0; i < 3; i++) db2.data[OP(b) + '\u0001' + String(i).padStart(6, '0')] = { part: B.slice(i * 1024, Math.min((i + 1) * 1024, B.length)) };
await pause(5);
check(w.objState === 'ready', 'gs_objects opens');
const readsBefore = w.idbReadBytes;
const loaded = await new Promise((res) => getRemoteSet(db2, res));
check(loaded.entries[IDX] && !loaded.entries[OP(a)] && !loaded.entries[OP(b)], 'the load lists the index but not the objects, so the engine does not read them');
check(w.objHidden === 2, 'the two objects left out are counted');
const walks2 = w.idbWalks;
let r2 = await sync(db2, { [IDX]: T(5) });
check(w.idbWalks === walks2 && !r2.entries[OP(a)], 'the next save is served from memory: the count check allows for the objects left out');
let got2 = await fetched(w.fetchStart(URL_OF(a), '{}', 0, 0));
check(got2 && got2.info.status === 200 && got2.info.headers.includes('x-gs-object-cache: hit') && fetchCalls.length === 0, 'downloading an object still in FILE_DATA is served locally, no network');
check(got2 && got2.body.length === A.length && got2.body.every((x, i) => x === A[i]), 'with its exact bytes');
await pause(1);
check(!db2.data[OP(a)] && objStores.blobs.has(a), 'and it moved to gs_objects at once, leaving FILE_DATA');
await pause(400);
check(!Object.keys(db2.data).some((k) => k.startsWith(OP(b))) && objStores.blobs.has(b) && w.objMigrated === 2, 'the other old object (parted) moves in the background, head and parts deleted');
check(Object.keys(db2.data).join() === IDX && w.objHidden === 0, 'FILE_DATA now holds only the index');
check(w.idbReadBytes === readsBefore + 0, 'moving objects is not counted as the engine reading the store');
got2 = await fetched(w.fetchStart(URL_OF(b), '{}', 0, 0));
check(got2 && got2.info.status === 200 && got2.body.length === B.length && got2.body.every((x, i) => x === B[i]) && fetchCalls.length === 0, 'the moved parted object is served whole');
// The game saves objects it downloaded: they go to gs_objects (once per hash), not FILE_DATA, and are not put again.
const storedBefore = w.objStored;
const local2 = { [IDX]: T(5), [OP(a)]: T(6), [OP(c)]: T(6) };
const walks3 = w.idbWalks;
await sync(db2, local2, { [OP(a)]: A, [OP(c)]: new Uint8Array(1300).subarray(0, 1200).map((_, i) => C[i]) });
await pause(5);
check(Object.keys(db2.data).join() === IDX, 'a save puts no object into FILE_DATA');
check(objStores.blobs.has(c) && w.objStored === storedBefore + 1, 'the new object is stored in gs_objects, the one already there is not written again');
check(w.idbSyncDone === w.idbSyncStarted, 'the save completes once gs_objects has the object');
// A save whose objects are still being written to gs_objects is not done because a later, empty save ended first
// (deathrun lost 169 of 318 objects to that when the page closed, 2026-12-15).
const SLOW = bytesOf(1700, 41); const dsha = sha(SLOW);
const localD = { ...local2, [OP(dsha)]: T(7) };
const putsBefore = w.objPutCalls;
objHold.on = true;
const slow = sync(db2, localD, { [OP(dsha)]: SLOW });
await pause(5);
const slowSeq = w.idbSyncStarted;
await sync(db2, localD);
await pause(5);
check(w.objPutCalls === putsBefore + 1 && w.objPutPending === 1, 'the object write is counted while it is in flight');
check(w.idbSyncStarted === slowSeq + 1 && w.idbSyncDone === slowSeq - 1, 'a later empty save does not mark the slow one done (done ' + w.idbSyncDone + ', started ' + w.idbSyncStarted + ')');
objHold.release();
await slow; await pause(5);
check(objStores.blobs.has(dsha) && w.objPutPending === 0 && w.idbSyncDone === w.idbSyncStarted, 'both are done once gs_objects commits');
r2 = await sync(db2, local2);
check(w.idbWalks === walks3 && r2.entries[OP(a)] && r2.entries[OP(c)].timestamp.getTime() === 6000, 'the next save lists them with their dates, so IDBFS does not put them again');
delete local2[OP(c)];
r2 = await sync(db2, local2);
r2 = await sync(db2, local2);
check(!r2.entries[OP(c)] && objStores.blobs.has(c), 'a deleted object leaves the listing and stays in gs_objects for other games');
// A damaged cached object is not served: dropped and downloaded.
objStores.blobs.set(c, new Blob([new Uint8Array(1200)]));
got2 = await fetched(w.fetchStart(URL_OF(c), '{}', 0, 0));
check(got2 && got2.info.status === 404 && fetchCalls.length === 1 && w.objCacheBadHash === 1, 'an object whose hash does not match goes to the network');
await pause(5);
check(!objStores.blobs.has(c), 'and is deleted from gs_objects');
got2 = await fetched(w.fetchStart(URL_OF(sha(bytesOf(9, 3))), '{}', 0, 0));
check(got2 && fetchCalls.length === 2, 'an object not cached goes to the network');
got2 = await fetched(w.fetchStart(URL_OF(a), '{}', 0, 100));
check(got2 && got2.info.error === 'too_large', 'a cached object over max_bytes is refused like a download');
// What gs-cloud asks: is the object held (so a missing heap file is not a missing object), and forget it.
const D = bytesOf(900, 17); const d = sha(D);
check(w.objectStoreState() === 'ready' && w.objectHeld(a) === true && w.objectHeld(b) === true, 'objectHeld: objects in gs_objects are held although not in the heap');
check(w.objectHeld(d) === false && w.objectHeld('nothex') === false && w.objectHeld(undefined) === false, 'objectHeld: an unknown hash or a bad argument is not held');
objStores.blobs.set(d, new Blob([D])); objStores.meta.set(d, { size: D.length, used: Date.now() });
check(w.objectHeld(d) === false, 'objectHeld: the answer is the opened index, a stray blob is not claimed');
const heldBefore = w.objectHeldCount();
check(heldBefore >= 2, 'objectHeldCount counts the held objects (' + heldBefore + ')');
check(w.objectDrop(a) === true && w.objectHeld(a) === false, 'objectDrop: a dropped object is no longer held');
await pause(5);
check(!objStores.blobs.has(a) && !objStores.meta.has(a), 'objectDrop: deleted from gs_objects (blob and meta)');
got2 = await fetched(w.fetchStart(URL_OF(a), '{}', 0, 0));
check(got2 && got2.info.status === 404 && fetchCalls.length === 3, 'a dropped object goes to the network again, the cache does not resurrect it');
check(w.objectDrop(a) === false && w.objectHeldCount() === heldBefore - 1, 'dropping twice is harmless');
check(w.objectClear() >= 1 && w.objectHeld(b) === false && w.objectHeldCount() === 0, 'objectClear forgets every held object');
await pause(5);
check(!objStores.blobs.has(b), 'objectClear: deleted from gs_objects');
// An old copy still in FILE_DATA is held, and dropping it removes it for good (no migrate on the next listing).
const dbP = { name: '/lazyp', data: {}, transaction(stores, mode) { return new Tx(this, mode); } };
dbP.data['/lazyp/godot/app_userdata/G/gs_cloud/index.json'] = { timestamp: T(5), mode: 33188, contents: new Uint8Array(40) };
dbP.data[OP(a)] = { timestamp: T(5), mode: 33188, contents: A };
await new Promise((res) => getRemoteSet(dbP, res));
check(w.objectHeld(a) === true, 'objectHeld: an object an older shell left in FILE_DATA is held too');
w.objectDrop(a);
await pause(400);
check(!w.objectHeld(a) && !Object.keys(dbP.data).some((k) => k.endsWith(a)) && !objStores.blobs.has(a), 'dropping it removes it from FILE_DATA and gs_objects');
w.objState = 'off';
check(w.objectHeld(c) === false && w.objectDrop(c) === false && w.objectClear() === 0 && w.objectStoreState() === 'off', 'with the store off nothing is held, dropped or cleared');
w.objState = 'ready';
// Without gs_objects nothing is left out.
w.objState = 'off';
const db3 = { name: '/off', data: { [OP(a)]: { timestamp: T(1), mode: 33188, contents: A } } };
const off = await new Promise((res) => getRemoteSet(db3, res));
check(off.entries[OP(a)], 'without gs_objects the objects stay in the IDBFS store as before');
w.objState = 'ready';

// gs_objects housekeeping: an age prune, a size cap that evicts the least recently opened, an eviction when the browser
// refuses a write for quota, and an emptied database when the layout version changes.
{
  objStores.blobs.clear(); objStores.meta.clear();
  const db4 = { name: '/lazy4', data: {}, transaction(stores, mode) { return new Tx(this, mode); } };
  const IDX4 = '/lazy4/godot/app_userdata/G/gs_cloud/index.json';
  const O4 = (h) => `/lazy4/godot/app_userdata/G/gs_cloud/objects/${h.slice(0, 2)}/${h}`;
  const objs = [1, 2, 3, 4].map((i) => { const bytes = bytesOf(1000, 40 + i); return { bytes, h: sha(bytes) }; });
  const local4 = { [IDX4]: T(5) }; const cont4 = {};
  for (const o of objs) { local4[O4(o.h)] = T(6); cont4[O4(o.h)] = o.bytes; }
  db4.data[IDX4] = { timestamp: T(5), mode: 33188, contents: new Uint8Array(40) };
  await sync(db4, local4, cont4); await pause(10);
  check(objs.every((o) => objStores.blobs.has(o.h) && w.objectHeld(o.h)), 'prune: four 1000-byte objects stored');
  const DAY = 86400000; const now = Date.now();
  const age = (o, days) => objStores.meta.set(o.h, { size: 1000, used: now - days * DAY });
  age(objs[0], 40); age(objs[1], 10); age(objs[2], 20); age(objs[3], 5);
  w.objCacheMaxAgeDays = 30; w.objCacheMaxMiB = 0;
  const prunedBefore = w.objPruned;
  let n = await w.objectPrune();
  await pause(5);
  check(n === 1 && w.objPruned === prunedBefore + 1 && !objStores.blobs.has(objs[0].h) && !w.objectHeld(objs[0].h), 'prune: an object no game opened for 30 days is dropped (blob, meta, held)');
  check(w.objPrunedBytes >= 1000 && [1, 2, 3].every((i) => objStores.blobs.has(objs[i].h)), 'prune: younger ones stay, bytes are counted');
  w.objCacheMaxMiB = 2500 / 1048576;
  n = await w.objectPrune(); await pause(5);
  check(n === 1 && !objStores.blobs.has(objs[2].h) && !objStores.meta.has(objs[2].h) && objStores.blobs.has(objs[1].h) && objStores.blobs.has(objs[3].h), 'cap: 3000 bytes over a 2500 cap drops the least recently opened (20 days), keeps the 10 and 5 day ones');
  w.objCacheMaxMiB = 0;
  w.objCacheMaxAgeDays = 0;
  age(objs[1], 400);
  n = await w.objectPrune(); await pause(5);
  check(n === 0 && objStores.blobs.has(objs[1].h), 'age 0 and cap 0 mean unlimited: nothing is dropped');
  // Opened or stored since the page started: never evicted for size, even over the cap.
  objStores.meta.set(objs[3].h, { size: 1000, used: Date.now() });
  w.objCacheMaxMiB = 1 / 1048576;
  n = await w.objectPrune(); await pause(5);
  check(n === 1 && !objStores.blobs.has(objs[1].h) && objStores.blobs.has(objs[3].h), 'cap: an object opened this session stays although the total is over the cap');
  w.objCacheMaxMiB = 0;
  // A write over the cap schedules a prune.
  w.objCacheMaxMiB = 1500 / 1048576; w.objPruneDelayMs = 20;
  const E = bytesOf(1000, 77); const e = sha(E);
  objStores.meta.set(objs[3].h, { size: 1000, used: Date.now() - 3 * DAY });
  local4[O4(e)] = T(7); local4[O4(objs[3].h)] = T(6);
  await sync(db4, local4, { ...cont4, [O4(e)]: E }); await pause(60);
  check(objStores.blobs.has(e) && !objStores.blobs.has(objs[3].h), 'cap: a write that puts the store over the cap is followed by a prune of the oldest');
  w.objCacheMaxMiB = 0;
  // The browser refuses a write for quota: the oldest are evicted and the write is tried once more.
  objStores.meta.set(e, { size: 1000, used: Date.now() - 2 * DAY });
  const F = bytesOf(1000, 91); const f = sha(F);
  local4[O4(f)] = T(8);
  objQuota.fail = 1;
  const q0 = w.objQuotaEvictions; const failed0 = w.objPutFailed;
  await sync(db4, local4, { ...cont4, [O4(f)]: F }); await pause(40);
  check(w.objQuotaEvictions === q0 + 1 && !objStores.blobs.has(e), 'quota: the refused write evicts the oldest object');
  check(objStores.blobs.has(f) && w.objectHeld(f) && w.objPutFailed === failed0, 'quota: and the write is retried and lands, not counted as failed');
  objQuota.fail = 2;
  const G = bytesOf(1000, 93); const g = sha(G); local4[O4(g)] = T(9);
  await sync(db4, local4, { ...cont4, [O4(g)]: G }); await pause(40);
  check(!objStores.blobs.has(g) && w.objPutFailed === failed0 + 1 && w.objError.indexOf('store ' + g) === 0, 'quota: a second refusal fails the write once, with its error named');
  objQuota.fail = 0;
}
// A database of another layout version is emptied on open, once.
{
  objStores.blobs.set('stale', new Blob([new Uint8Array(10)])); objStores.meta.set('stale', { size: 10, used: Date.now() });
  const upgrades = objDbState.upgrades.length;
  const verCtx = { ...ctx, window: { gsWebObjDbVersion: 7, addEventListener() {} }, IDBFactory: class {}, IDBDatabase: class {}, IDBIndex: class { openKeyCursor() {} },
    IDBObjectStore: class { put() {} delete() {} get() {} } };
  vm.createContext(verCtx); vm.runInContext(src, verCtx);
  await pause(20);
  check(verCtx.window.gsWeb.objDbVersion === 7 && verCtx.window.gsWeb.objState === 'ready', 'version: a page can name the layout version, the store opens');
  check(objDbState.upgrades.length === upgrades + 1 && objDbState.upgrades.at(-1)[0] >= 1 && objDbState.upgrades.at(-1)[1] === 7, 'version: the open was an upgrade from an existing database');
  check(verCtx.window.gsWeb.objCleared === 1 && objStores.blobs.size === 0 && objStores.meta.size === 0, 'version: the old contents were cleared (blobs and meta)');
  const again = { ...verCtx, window: { gsWebObjDbVersion: 7, addEventListener() {} } };
  objStores.blobs.set('keep', new Blob([new Uint8Array(10)])); objStores.meta.set('keep', { size: 10, used: Date.now() });
  vm.createContext(again); vm.runInContext(src, again); await pause(20);
  check(again.window.gsWeb.objCleared === 0 && objStores.blobs.has('keep'), 'version: opening at the same version keeps everything');
  objStores.blobs.clear(); objStores.meta.clear();
}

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
