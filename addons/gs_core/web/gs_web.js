/* gs-core's page side of GSWeb. Load before index.js (export-web copies it beside the build).
 * Why a file: the game origin's CSP has no 'unsafe-eval', so JavaScriptBridge.eval throws EvalError.
 * First-party script is allowed, so every browser call GSWeb makes is a named function here,
 * reached through get_interface("gsWeb"). Do not add a path that evaluates a string. */
(function () {
  'use strict';
  if (window.gsWeb) { return; }

  var w = {
    version: 2, fsSyncFailures: 0, storageEstimate: '', published: {}, publishedAt: {},
    /* IndexedDB saves of user:// (see installIdbfsRemoteCache): started, the last one known complete, failed, and how. */
    idbSyncStarted: 0, idbSyncDone: 0, idbSyncFailed: 0, idbSyncLastMs: 0, idbCacheServed: 0, idbWalks: 0
  };
  window.gsWeb = w;

  /* The engine only prints a failed IndexedDB save; counting the print is the one way to see it. */
  var origError = console.error;
  console.error = function () {
    if (arguments.length && String(arguments[0]).indexOf('Failed to save IDB file system') >= 0) {
      w.fsSyncFailures++;
    }
    return origError.apply(console, arguments);
  };

  /* Emscripten's IDBFS starts every save of user:// by walking the whole store with a key cursor, one
   * cursor.continue() per file. Each step is one browser task, and while the game's main loop is busy
   * Chrome answers about one per frame: a 900-file cache took 20-27 s per save in the release smoke,
   * against 0.1 s idle. Saves run one at a time, so what a game wrote during a slow save (the content
   * index, the last objects) waited for the next equally slow one and was lost when the page closed.
   * This keeps the store's {path: timestamp} set in memory, learned from one real walk and updated from
   * the saves' own committed put/delete calls, and answers the walk from it. A store whose count() no
   * longer matches (another tab wrote it) drops the copy, and the next save walks. An aborted save changed
   * nothing, so the copy stays right and the retry is as fast as the save before it.
   * It also numbers the saves, so GSWeb.flush_filesystem can wait for one that began after its writes.
   *
   * Chrome refuses a single IndexedDB value over its message limit (about 127 MiB: "The serialized keys
   * and/or value are too large"). IDBFS stores each file as one value and writes every changed file in one
   * transaction, so a single large user:// file (a 273 MiB game pack in the release smoke) aborted every
   * save for good, taking the content index and every downloaded object with it. A file over
   * gsWeb.idbPartBytes is stored as a head record plus parts under "<path>\u0001<n>" keys. The parts have
   * no timestamp, so they stay out of the timestamp index that IDBFS lists, and get() joins them again. */
  var STORE = 'FILE_DATA';
  var PART = '\u0001';
  w.idbPartBytes = 32 * 1024 * 1024;
  w.idbPartedFiles = 0;
  w.idbReadFailed = 0;       // values get() could not read and loaded as empty (see unreadable below)
  w.idbReadFailedLast = '';
  var known = {};            // db name -> {path: Date}, or absent when it must be walked
  var txOps = new WeakMap(); // readwrite transaction -> [[path, Date | null, request]]
  var current = null;        // the save whose remote set is being handed to IDBFS

  function forget(dbName) { delete known[dbName]; }
  function partRange(path) { return IDBKeyRange.bound(path + PART, path + PART + '￿'); }
  function partKey(path, i) { return path + PART + ('00000' + i).slice(-6); }

  function noteWrite(store, path, stamp, req) {
    var tx = store.transaction;
    var db = tx.db.name;
    if (current) { current.tx = tx; }
    if (typeof path !== 'string' || (stamp !== null && !(stamp instanceof Date))) { forget(db); return; }
    var ops = txOps.get(tx);
    if (!ops) {
      ops = [];
      txOps.set(tx, ops);
      /* Only a committed write that succeeded changes the store (IDBFS lets one failed put pass with preventDefault). */
      tx.addEventListener('complete', function () {
        var set = known[db];
        if (!set) { return; }
        for (var i = 0; i < ops.length; i++) {
          if (ops[i][2].error) { continue; }
          if (ops[i][1] === null) { delete set[ops[i][0]]; } else { set[ops[i][0]] = ops[i][1]; }
        }
      });
    }
    ops.push([path, stamp, req]);
  }

  /* Game objects live outside the IDBFS store. Emscripten loads every file of the IDBFS store into memory
   * when the engine starts, and every game on the origin shares that store (/userfs), so each game read
   * every game's downloaded packs at start: 1.5-2.8 GiB read and a 2-4.3 GiB heap in the release smoke,
   * then Playlot hung. gs-cloud's objects (user://gs_cloud/objects/<aa>/<sha256>, content-addressed and
   * verified before they land there) are kept in their own database, gs_objects, instead:
   *   - the IDBFS listing leaves them out, so the engine never loads them at start;
   *   - a save's put of one goes to gs_objects (once per hash, shared by every game) and not to FILE_DATA;
   *   - gs-cloud then finds the object missing and downloads it through fetchStart, which serves it from
   *     gs_objects after checking its SHA-256, so only the objects a game opens are read, when it opens them;
   *   - objects an older shell stored in FILE_DATA move to gs_objects in the background one at a time (or at
   *     once when a download asks for one) and leave FILE_DATA, so the store shrinks.
   * When gs_objects cannot be opened, nothing changes: objects stay in FILE_DATA as before.
   * ON unless the page sets window.gsWebObjectStore = false (or ?gs_object_store=0) before this file loads.
   * gs-cloud (API 47) asks GSWeb.object_held before it drops an index entry or bundles an object, so a held
   * object is neither forgotten nor downloaded again. An older gs-cloud does not know this: pair them. */
  var objEnabled = true;
  try {
    objEnabled = window.gsWebObjectStore !== false
      && !/[?&]gs_object_store=0(?:&|$)/.test((window.location && window.location.search) || '');
  } catch (err) { objEnabled = true; }
  var OBJ_DB = 'gs_objects';
  w.idbLazyPattern = /\/gs_cloud\/objects\/([0-9a-f]{2})\/([0-9a-f]{64})$/;
  w.objUrlPattern = /\/([0-9a-f]{2})\/([0-9a-f]{64})(?:[?#].*)?$/;
  w.objOpenTimeoutMs = 3000;   // the IDBFS listing waits this long for gs_objects, then goes on without it
  w.objMigrateDelayMs = 5000;  // after the first listing, so moving old objects does not compete with the load
  w.objMigratePauseMs = 50;
  w.objCacheMaxAgeDays = 30;   // objects no game opened for this long are dropped (0 = keep them all)
  w.objCacheMaxMiB = 0;        // gs_objects holds at most this many MiB: the least recently opened go first (0 = unlimited)
  w.objPruneDelayMs = 5000;    // a write that put gs_objects over objCacheMaxMiB is followed by a prune this much later
  w.objDbVersion = 1;          // bump when the stored layout changes: an older database is emptied on open
  try {
    var cfgAge = Number(window.gsWebObjectMaxAgeDays);
    if (window.gsWebObjectMaxAgeDays !== undefined && cfgAge >= 0) { w.objCacheMaxAgeDays = cfgAge; }
    var cfgMiB = Number(window.gsWebObjectMaxMiB);
    if (window.gsWebObjectMaxMiB !== undefined && cfgMiB >= 0) { w.objCacheMaxMiB = cfgMiB; }
    var cfgVer = Math.floor(Number(window.gsWebObjDbVersion));
    if (cfgVer >= 1) { w.objDbVersion = cfgVer; }
  } catch (err) { /* defaults */ }
  w.objState = 'opening';
  w.objError = '';
  w.objHidden = 0; w.objMigrated = 0; w.objMigratedBytes = 0; w.objStored = 0; w.objStoredBytes = 0;
  w.objCacheHits = 0; w.objCacheMisses = 0; w.objCacheBadHash = 0; w.objPruned = 0; w.objPrunedBytes = 0; w.objQuotaEvictions = 0; w.objCleared = 0;
  var objSessionStart = Date.now();  // what a game opened or stored since the page started is never evicted for size
  /* Saves' object writes: asked for, already held (no write), in flight now, failed. */
  w.objPutCalls = 0; w.objPutHeld = 0; w.objPutPending = 0; w.objPutFailed = 0;
  var objDb = null;
  var objWaiters = [];
  var objHave = {};          // sha -> true: stored in gs_objects
  var objWriting = {};       // sha -> Promise of the write in flight
  var hidden = {};           // IDBFS db name -> objects the last listing left out (still in FILE_DATA)
  var lazyLocal = {};        // IDBFS db name -> {path: Date}: objects this page's saves sent to gs_objects
  var pending = {};          // FILE_DATA path -> {db, dbName, sha, promise}: still to move
  var pendingBySha = {};     // sha -> one pending path holding it
  var migrateQueue = [];
  var migrateScheduled = false;
  var migrateReading = false;
  var idbOrig = null;        // the unhooked put/delete/get, set by installIdbfsRemoteCache

  function objFail(where, err) { w.objError = where + ': ' + String((err && (err.message || err.name)) || err); }
  function objSettle(db, err) {
    if (w.objState !== 'opening') { if (db) { db.close(); } return; }
    objDb = db;
    w.objState = db ? 'ready' : 'off';
    if (err) { objFail('open', err); }
    var list = objWaiters;
    objWaiters = [];
    for (var i = 0; i < list.length; i++) { list[i](); }
  }
  function whenObj(fn) { if (w.objState === 'opening') { objWaiters.push(fn); } else { fn(); } }
  function objOpen() {
    if (typeof indexedDB === 'undefined' || !indexedDB) { objSettle(null, 'no indexedDB'); return; }
    var req;
    try { req = indexedDB.open(OBJ_DB, w.objDbVersion); } catch (err) { objSettle(null, err); return; }
    var timer = setTimeout(function () { objSettle(null, 'open timed out'); }, w.objOpenTimeoutMs);
    req.onupgradeneeded = function (ev) {
      var d = req.result;
      var hadOld = !!(ev && ev.oldVersion > 0);   // a layout of another version: nothing in it can be trusted, start empty
      if (!d.objectStoreNames.contains('blobs')) { d.createObjectStore('blobs'); }
      if (!d.objectStoreNames.contains('meta')) { d.createObjectStore('meta'); }
      if (hadOld) {
        try {
          var utx = req.transaction;
          utx.objectStore('blobs').clear();
          utx.objectStore('meta').clear();
          w.objCleared++;
        } catch (err) { objFail('upgrade', err); }
      }
    };
    req.onerror = function () { clearTimeout(timer); objSettle(null, req.error); };
    req.onsuccess = function () {
      var d = req.result;
      try {
        var keys = d.transaction(['meta'], 'readonly').objectStore('meta').getAllKeys();
        keys.onsuccess = function () {
          clearTimeout(timer);
          var list = keys.result || [];
          for (var i = 0; i < list.length; i++) { objHave[list[i]] = true; }
          objSettle(d, null);
        };
        keys.onerror = function () { clearTimeout(timer); d.close(); objSettle(null, keys.error); };
      } catch (err) { clearTimeout(timer); d.close(); objSettle(null, err); }
    };
  }
  function objTx(mode, done, fail) {
    var tx = objDb.transaction(['blobs', 'meta'], mode);
    if (done) { tx.addEventListener('complete', done); }
    if (fail) { tx.addEventListener('abort', fail); tx.addEventListener('error', fail); }
    return tx;
  }
  function toBlob(bytes) { return typeof Blob === 'function' ? new Blob([bytes]) : bytes.slice(); }
  function asBytes(v) {
    if (!v) { return Promise.resolve(null); }
    if (typeof v.arrayBuffer === 'function') { return v.arrayBuffer().then(function (b) { return new Uint8Array(b); }); }
    if (v.byteLength !== undefined) { return Promise.resolve(new Uint8Array(v.buffer || v, v.byteOffset || 0, v.byteLength)); }
    return Promise.resolve(null);
  }
  /* Resolves true once the object is in gs_objects, false when the write failed. A write the browser refuses for quota
   * evicts the least recently opened objects (twice the object's size, at least 64 MiB) and tries once more. */
  function objPut(sha, blob, size) {
    w.objPutCalls++;
    if (objHave[sha]) { w.objPutHeld++; return Promise.resolve(true); }
    if (objWriting[sha]) { return objWriting[sha]; }
    w.objPutPending++;
    var attempt = function (again) {
      return new Promise(function (resolve) {
        var failed = false;
        var fail = function (e) {
          if (failed) { return; }
          failed = true;
          var err = (e && e.target && e.target.error) || 'aborted';
          if (again && err && err.name === 'QuotaExceededError') {
            objSweep({ freeBytes: Math.max(size * 2, 64 * 1048576) }).then(function (n) {
              w.objQuotaEvictions += n;
              resolve(attempt(false));
            });
            return;
          }
          w.objPutFailed++;
          objFail('store ' + sha, err);
          resolve(false);
        };
        try {
          var tx = objTx('readwrite', function () {
            objHave[sha] = true;
            w.objStored++;
            w.objStoredBytes += size;
            resolve(true);
          }, fail);
          tx.objectStore('blobs').put(blob, sha);
          tx.objectStore('meta').put({ size: size, used: Date.now() }, sha);
        } catch (err) { fail({ target: { error: err } }); }
      });
    };
    var p = attempt(true).then(function (ok) {
      delete objWriting[sha]; w.objPutPending--;
      if (ok) { schedulePrune(); }
      return ok;
    });
    objWriting[sha] = p;
    return p;
  }
  function objGet(sha) {
    return new Promise(function (resolve) {
      try {
        var g = objTx('readonly').objectStore('blobs').get(sha);
        g.onsuccess = function () { asBytes(g.result).then(resolve, function () { resolve(null); }); };
        g.onerror = function () { resolve(null); };
      } catch (err) { resolve(null); }
    });
  }
  function objTouch(sha, size) {
    try { objTx('readwrite').objectStore('meta').put({ size: size, used: Date.now() }, sha); } catch (err) { /* only the age */ }
  }
  function objDelete(sha) {
    delete objHave[sha];
    try {
      var tx = objTx('readwrite');
      tx.objectStore('blobs').delete(sha);
      tx.objectStore('meta').delete(sha);
    } catch (err) { /* stays until the next prune */ }
  }
  /* One pass over gs_objects' meta store. Drops what no game opened for objCacheMaxAgeDays, then the least recently
   * opened until the total is within objCacheMaxMiB, then (opts.freeBytes) enough more to free that many bytes. An
   * object opened or stored since this page started, or being written, is kept. Resolves how many it removed. */
  function objSweep(opts) {
    return new Promise(function (resolve) {
      if (w.objState !== 'ready') { resolve(0); return; }
      var removed = 0;
      try {
        var tx = objTx('readwrite', function () { resolve(removed); }, function () { resolve(0); });
        var meta = tx.objectStore('meta');
        var keys = meta.getAllKeys();
        var vals = meta.getAll();
        vals.onsuccess = function () {
          var k = keys.result || [];
          var v = vals.result || [];
          var days = w.objCacheMaxAgeDays;
          var cut = days > 0 ? Date.now() - days * 86400000 : -1;
          var keep = [];
          var total = 0;
          var drop = function (sha, size) {
            meta.delete(sha);
            tx.objectStore('blobs').delete(sha);
            delete objHave[sha];
            removed++; w.objPruned++; w.objPrunedBytes += size;
          };
          for (var i = 0; i < k.length && i < v.length; i++) {
            var m = v[i] || {};
            var size = m.size > 0 ? m.size : 0;
            if (m.used < cut && !objWriting[k[i]]) { drop(k[i], size); } else { total += size; keep.push({ sha: k[i], size: size, used: m.used || 0 }); }
          }
          var limit = w.objCacheMaxMiB > 0 ? w.objCacheMaxMiB * 1048576 : Infinity;
          if (opts && opts.freeBytes > 0) { limit = Math.min(limit, total - opts.freeBytes); }
          if (total > limit) {
            keep.sort(function (x, y) { return x.used - y.used; });
            for (var j = 0; j < keep.length && total > limit; j++) {
              if (keep[j].used >= objSessionStart || objWriting[keep[j].sha]) { continue; }
              drop(keep[j].sha, keep[j].size);
              total -= keep[j].size;
            }
          }
        };
      } catch (err) { objFail('prune', err); resolve(0); }
    });
  }
  function objPrune() { return objSweep(null); }
  var prunePending = false;
  /* After a write, when a size cap is set, one prune a little later (not one per object). */
  function schedulePrune() {
    if (prunePending || !(w.objCacheMaxMiB > 0)) { return; }
    prunePending = true;
    setTimeout(function () { prunePending = false; objPrune(); }, w.objPruneDelayMs);
  }
  function sha256hex(bytes) {
    var subtle = typeof crypto !== 'undefined' && crypto && crypto.subtle;
    if (!subtle) { return Promise.resolve(''); }
    return subtle.digest('SHA-256', bytes).then(function (buf) {
      var b = new Uint8Array(buf);
      var s = '';
      for (var i = 0; i < b.length; i++) { s += (b[i] < 16 ? '0' : '') + b[i].toString(16); }
      return s;
    });
  }
  /* The sha256 of an IDBFS path under gs_cloud/objects, or '' (also when gs_objects is not open). */
  function lazySha(path) {
    if (w.objState !== 'ready' || typeof path !== 'string') { return ''; }
    var m = w.idbLazyPattern.exec(path);
    return m && m[2].slice(0, 2) === m[1] ? m[2] : '';
  }

  /* Moves one object an older shell stored in FILE_DATA to gs_objects, then deletes it from FILE_DATA. */
  function migrateOne(path) {
    var entry = pending[path];
    if (!entry) { return Promise.resolve(false); }
    if (entry.promise) { return entry.promise; }
    entry.promise = new Promise(function (resolve) {
      var forgetEntry = function () {
        delete pending[path];
        if (pendingBySha[entry.sha] === path) { delete pendingBySha[entry.sha]; }
      };
      var fail = function (where, err) { objFail(where + ' ' + path, err); forgetEntry(); resolve(false); };
      var size = 0;
      var drop = function () {
        try {
          var tx = entry.db.transaction([STORE], 'readwrite');
          var s = tx.objectStore(STORE);
          idbOrig.del.call(s, path);
          idbOrig.del.call(s, partRange(path));
          tx.addEventListener('complete', function () {
            forgetEntry();
            hidden[entry.dbName] = Math.max(0, (hidden[entry.dbName] || 0) - 1);
            w.objHidden = Math.max(0, w.objHidden - 1);
            w.objMigrated++;
            w.objMigratedBytes += size;
            resolve(true);
          });
          tx.addEventListener('abort', function () { fail('delete', tx.error || 'aborted'); });
        } catch (err) { fail('delete', err); }
      };
      try {
        var store = entry.db.transaction([STORE], 'readonly').objectStore(STORE);
        migrateReading = true;
        var g;
        try { g = store.get(path); } finally { migrateReading = false; }
        g.onsuccess = function () {
          var v = g.result;
          var data = v && v.contents;
          size = data && data.byteLength ? data.byteLength : 0;
          /* Empty: unreadable, or its parts are gone. gs-cloud downloads it again when it needs it. */
          if (!size || objHave[entry.sha]) { drop(); return; }
          objPut(entry.sha, toBlob(data), size).then(function (ok) { if (ok) { drop(); } else { fail('move', w.objError); } });
        };
        g.onerror = function () { fail('read', g.error); };
      } catch (err) { fail('read', err); }
    });
    return entry.promise;
  }
  function migrateNext() {
    while (migrateQueue.length && !pending[migrateQueue[0]]) { migrateQueue.shift(); }
    if (!migrateQueue.length) { migrateScheduled = false; objPrune(); return; }
    migrateOne(migrateQueue.shift()).then(function () { setTimeout(migrateNext, w.objMigratePauseMs); });
  }
  function scheduleMigrate() {
    if (migrateScheduled || w.objState !== 'ready') { return; }
    migrateScheduled = true;
    setTimeout(migrateNext, w.objMigrateDelayMs);
  }

  /* The object's bytes from gs_objects for a download URL ending in /<aa>/<sha256>, checked against the
   * hash; null when it is not there or does not match (the download then goes to the network). */
  function cachedObject(url) {
    var m = w.objState === 'ready' && typeof url === 'string' ? w.objUrlPattern.exec(url) : null;
    if (!m || m[2].slice(0, 2) !== m[1]) { return Promise.resolve(null); }
    var sha = m[2];
    var ready = objHave[sha] ? Promise.resolve(true) : (pendingBySha[sha] ? migrateOne(pendingBySha[sha]) : null);
    if (!ready) { w.objCacheMisses++; return Promise.resolve(null); }
    return ready.then(function () { return objHave[sha] ? objGet(sha) : null; }).then(function (bytes) {
      if (!bytes) { w.objCacheMisses++; return null; }
      return sha256hex(bytes).then(function (h) {
        if (h === sha) { w.objCacheHits++; objTouch(sha, bytes.byteLength); return bytes; }
        if (h) { w.objCacheBadHash++; objDelete(sha); } else { w.objCacheMisses++; }
        return null;
      });
    }).catch(function () { return null; });
  }

  /* A request IDBFS can wait on for a write that went to gs_objects; it always succeeds, like FILE_DATA's would. */
  function sideRequest(store, key, p) {
    var req = { onsuccess: null, onerror: null, result: undefined, error: null, readyState: 'pending', source: store, transaction: store.transaction };
    p.then(function () {
      req.readyState = 'done';
      req.result = key;
      if (req.onsuccess) { req.onsuccess({ target: req, preventDefault: function () {} }); }
    });
    return req;
  }

  function installIdbfsRemoteCache() {
    if (typeof IDBIndex === 'undefined' || typeof IDBObjectStore === 'undefined' || typeof IDBKeyRange === 'undefined') { return; }
    var origPut = IDBObjectStore.prototype.put;
    var origDelete = IDBObjectStore.prototype.delete;
    var origGet = IDBObjectStore.prototype.get;
    var origKeyCursor = IDBIndex.prototype.openKeyCursor;
    idbOrig = { put: origPut, del: origDelete, get: origGet };

    IDBObjectStore.prototype.put = function (value, key) {
      if (this.name !== STORE || typeof key !== 'string') { return origPut.apply(this, arguments); }
      var data = value && value.contents;
      var sha = lazySha(key);
      if (sha && data && data.byteLength !== undefined) {
        var dbName = this.transaction.db.name;
        var stamp = value.timestamp;
        var local = lazyLocal[dbName] = lazyLocal[dbName] || {};
        local[key] = stamp;
        var view = new Uint8Array(data.buffer || data, data.byteOffset || 0, data.byteLength);
        var stored = objPut(sha, toBlob(view), view.byteLength).then(function (ok) {
          /* Not stored: the next save offers it again. */
          if (!ok && local[key] === stamp) { delete local[key]; }
        });
        if (current) { current.tx = this.transaction; current.waits.push(stored); }
        return sideRequest(this, key, stored);
      }
      if (data && data.byteLength !== undefined) {
        origDelete.call(this, partRange(key)); // the parts of an earlier, larger version
        var limit = w.idbPartBytes;
        if (limit > 0 && data.byteLength > limit) {
          var bytes = new Uint8Array(data.buffer || data, data.byteOffset || 0, data.byteLength);
          var n = Math.ceil(bytes.byteLength / limit);
          for (var i = 0; i < n; i++) {
            /* slice, not subarray: a view would clone its whole backing buffer, which is what passed the limit. */
            origPut.call(this, { part: bytes.slice(i * limit, Math.min((i + 1) * limit, bytes.byteLength)) }, partKey(key, i));
          }
          /* contents stays an empty array so an older shell loads an empty file instead of failing the whole load. */
          value = { timestamp: value.timestamp, mode: value.mode, contents: new Uint8Array(0), parts: n, size: bytes.byteLength };
          w.idbPartedFiles++;
        } else if (data.buffer && data.byteLength < data.buffer.byteLength) {
          /* MEMFS hands over a view into a buffer up to 1/8 larger than the file; store only the file. */
          value = { timestamp: value.timestamp, mode: value.mode, contents: data.slice() };
        }
      }
      var req = origPut.call(this, value, key);
      noteWrite(this, key, value && value.timestamp, req);
      return req;
    };
    IDBObjectStore.prototype.delete = function (key) {
      if (this.name === STORE && lazySha(key)) {
        /* Only a path this page sent to gs_objects is listed, so only one of those is deleted here. The
         * object stays in gs_objects for other games until objPrune ages it out. */
        var set = lazyLocal[this.transaction.db.name];
        if (set) { delete set[key]; }
        return sideRequest(this, key, Promise.resolve());
      }
      var req = origDelete.apply(this, arguments);
      if (this.name === STORE && typeof key === 'string') {
        origDelete.call(this, partRange(key));
        noteWrite(this, key, null, req);
      }
      return req;
    };
    /* IDBFS reads a file with get(path) when it loads user://; a parted file comes back whole. A head whose
     * parts are missing loads as an empty file dated 0, so the next save writes the file again. */
    IDBObjectStore.prototype.get = function (key) {
      var req = origGet.apply(this, arguments);
      if (this.name !== STORE || typeof key !== 'string') { return req; }
      var store = this;
      var counted = !migrateReading; // a move to gs_objects is not part of the engine's load
      var fake = { onsuccess: null, onerror: null, result: undefined, error: null, readyState: 'pending', source: store, transaction: store.transaction };
      var succeed = function (result) {
        fake.result = result;
        fake.readyState = 'done';
        if (fake.onsuccess) { fake.onsuccess({ target: fake }); }
      };
      /* A value Chrome can no longer read ("Failed to read large IndexedDB value": its blob file is gone or
       * damaged, seen after a page reload during a save) used to fail the whole IDBFS load. The engine then
       * printed "IndexedDB not available", kept user:// in memory only and never saved again, so every later
       * page load downloaded the whole cache again. The file loads as empty and dated 0 instead, like a head
       * with missing parts, and the next save overwrites the bad record. */
      var unreadable = function (event, error) {
        if (event && event.preventDefault) { event.preventDefault(); }
        if (event && event.stopPropagation) { event.stopPropagation(); }
        w.idbReadFailed++;
        w.idbReadFailedLast = key + ': ' + String((error && (error.message || error.name)) || error);
        succeed({ timestamp: new Date(0), mode: 33188, contents: new Uint8Array(0) });
      };
      req.onsuccess = function () {
        var head = req.result;
        if (counted) {
          w.idbReads++;
          if (head && head.contents && head.contents.byteLength) { w.idbReadBytes += head.contents.byteLength; }
          if (head && head.parts) { w.idbReadBytes += head.size || 0; }
        }
        if (!head || !head.parts) { succeed(head); return; }
        var all = store.getAll(partRange(key));
        all.onsuccess = function () {
          var parts = all.result || [];
          var out = new Uint8Array(head.size);
          var at = 0;
          for (var i = 0; i < parts.length && at <= head.size; i++) {
            var p = parts[i].part;
            if (!p || at + p.byteLength > head.size) { at = -1; break; }
            out.set(p instanceof Uint8Array ? p : new Uint8Array(p), at);
            at += p.byteLength;
          }
          if (parts.length !== head.parts || at !== head.size) {
            succeed({ timestamp: new Date(0), mode: head.mode, contents: new Uint8Array(0) });
            return;
          }
          succeed({ timestamp: head.timestamp, mode: head.mode, contents: out });
        };
        all.onerror = function (event) { unreadable(event, all.error); };
      };
      req.onerror = function (event) { unreadable(event, req.error); };
      return fake;
    };

    IDBIndex.prototype.openKeyCursor = function () {
      if (arguments.length || this.name !== 'timestamp' || this.objectStore.name !== STORE) {
        return origKeyCursor.apply(this, arguments);
      }
      var index = this;
      var idb = index.objectStore.transaction.db;
      var dbName = idb.name;
      var save = { seq: ++w.idbSyncStarted, t0: performance.now(), tx: null, waits: [] };
      var fake = { onsuccess: null, onerror: null, result: null, readyState: 'pending' };

      /* Hands IDBFS one cursor; the last call (cursor null) is where it starts the readwrite reconcile. */
      function deliver(cursor) {
        fake.result = cursor;
        if (cursor) { fake.onsuccess({ target: fake }); return; }
        fake.readyState = 'done';
        current = save;
        try { fake.onsuccess({ target: fake }); } finally { current = null; }
        finishSave(save);
      }

      /* Hands over a remembered set, then calls then(). Objects this page sent to gs_objects are listed
       * too, so IDBFS does not put them again; objects in FILE_DATA never are, so it never loads them. */
      function serveSet(set, then) {
        var paths = Object.keys(set);
        var i = 0;
        var more = true;
        var step = function () { more = true; };
        while (more) {
          more = false;
          if (i >= paths.length) { then(); return; }
          var p = paths[i++];
          deliver({ primaryKey: p, key: set[p], continue: step });
        }
      }
      function finishListing() { serveSet(lazyLocal[dbName] || {}, function () { deliver(null); }); }

      function walk() {
        w.idbWalks++;
        var seen = {};
        var left = 0;
        var req = origKeyCursor.call(index);
        req.onsuccess = function (event) {
          var cursor = event.target.result;
          if (cursor) {
            var path = cursor.primaryKey;
            var sha = lazySha(path);
            if (!sha) {
              seen[path] = cursor.key;
              deliver(cursor);
              return;
            }
            left++;
            if (!pending[path]) {
              pending[path] = { db: idb, dbName: dbName, sha: sha, promise: null };
              migrateQueue.push(path);
            }
            if (!pendingBySha[sha]) { pendingBySha[sha] = path; }
            cursor.continue();
            return;
          }
          known[dbName] = seen;
          w.objHidden += left - (hidden[dbName] || 0);
          hidden[dbName] = left;
          if (w.objState === 'ready') { scheduleMigrate(); }
          finishListing();
        };
        req.onerror = function (event) {
          forget(dbName);
          saveEnded(save.seq); // the save never starts; it must not hold back the ones after it
          if (fake.onerror) { fake.onerror(event); }
        };
      }

      /* The first listing (the engine's load) waits for gs_objects to open, so it knows what to leave out. */
      whenObj(function () {
        var set = known[dbName];
        if (!set) { walk(); return; }
        var count = index.count(); // the index, not the store: parts have no timestamp and are not files
        count.onsuccess = function () {
          var now = known[dbName];
          if (now && Object.keys(now).length + (hidden[dbName] || 0) === count.result) {
            w.idbCacheServed++;
            serveSet(now, finishListing);
            return;
          }
          forget(dbName);
          walk();
        };
      });
      return fake;
    };
  }

  /* A save is complete once its reconcile transaction commits and its objects are in gs_objects, or at
   * once when it had nothing to write. */
  function finishSave(save) {
    var done = function () {
      w.idbSyncLastMs = Math.round(performance.now() - save.t0);
      saveEnded(save.seq);
    };
    var settle = function () {
      if (!save.waits.length) { done(); return; }
      Promise.all(save.waits).then(done, done);
    };
    if (!save.tx) { settle(); return; }
    save.tx.addEventListener('complete', settle);
    save.tx.addEventListener('abort', function () { w.idbSyncFailed++; settle(); });
  }
  /* idbSyncDone is the highest save number with every save up to it ended. It used to be the highest that
   * ended: a save with nothing new ends at once (the objects an earlier save is still writing to gs_objects
   * are already listed), so done reached started while that earlier save's gs_objects writes were still in
   * flight. The release smoke then closed the page and the browser dropped them: deathrun kept 167 of the
   * 318 objects its first launch unpacked and fetched the other 169 again (2026-12-15). */
  var savesEnded = {};
  function saveEnded(seq) {
    savesEnded[seq] = true;
    while (savesEnded[w.idbSyncDone + 1]) { delete savesEnded[w.idbSyncDone + 1]; w.idbSyncDone++; }
  }

  try { installIdbfsRemoteCache(); } catch (err) { /* the engine's own walk still works */ }
  if (!objEnabled) {
    objSettle(null, 'off (window.gsWebObjectStore = false)');
  } else if (idbOrig) {
    try { objOpen(); } catch (err) { objSettle(null, err); }
  } else {
    objSettle(null, 'no IDBFS hooks');
  }

  /* When the engine cannot load user:// it prints "IndexedDB not available: " + err.message and keeps user:// in memory
   * only, so nothing saves for the rest of the page. Chrome's DOMException for an aborted transaction or an internal
   * failure often has an empty message, so that line named nothing (release smoke, 2026-12-15). This records the last
   * IndexedDB failure the page saw (an open, a request or a transaction abort) by DOMException name and code, and
   * prints it, with the storage usage and what the load had read, as a warning right after the engine's line. */
  w.idbLastError = '';
  w.idbReads = 0;
  w.idbReadBytes = 0;
  w.idbUnavailable = '';
  function describeError(err) {
    if (!err) { return 'no error object'; }
    var s = String(err.name || (err.constructor && err.constructor.name) || typeof err);
    if (err.code) { s += ' code=' + err.code; }
    if (err.errno !== undefined) { s += ' errno=' + err.errno; }
    s += ' message="' + String(err.message === undefined ? err : err.message) + '"';
    return s;
  }
  function noteIdbError(where, err) { w.idbLastError = where + ': ' + describeError(err); }
  function installIdbDiagnostics() {
    if (typeof IDBFactory === 'undefined' || typeof IDBDatabase === 'undefined') { return; }
    var origOpen = IDBFactory.prototype.open;
    IDBFactory.prototype.open = function (name) {
      var req = origOpen.apply(this, arguments);
      try {
        req.addEventListener('error', function () { noteIdbError('open ' + name, req.error); });
        req.addEventListener('blocked', function () { noteIdbError('open ' + name, { name: 'blocked', message: 'another connection did not close for the version change' }); });
      } catch (err) { /* diagnostics only */ }
      return req;
    };
    var origTx = IDBDatabase.prototype.transaction;
    IDBDatabase.prototype.transaction = function (stores, mode) {
      var tx = origTx.apply(this, arguments);
      var label = (mode || 'readonly') + ' transaction on ' + this.name;
      try {
        tx.addEventListener('error', function (e) { noteIdbError('request in ' + label, e && e.target && e.target.error); });
        tx.addEventListener('abort', function () { noteIdbError(label + ' aborted', tx.error || { name: 'AbortError', message: 'aborted with no error' }); });
      } catch (err) { /* diagnostics only */ }
      return tx;
    };
  }
  try { installIdbDiagnostics(); } catch (err) { /* diagnostics only */ }

  function reportUnavailable() {
    var why = w.idbLastError || 'no IndexedDB error was seen on this page';
    var tail = '; reads=' + w.idbReads + ' read_mib=' + Math.round(w.idbReadBytes / 1048576) + ' read_failed=' + w.idbReadFailed;
    w.idbUnavailable = why + tail;
    var say = function (storage) { console.warn('gs_web: IndexedDB not available because ' + why + '; storage ' + storage + tail); };
    if (!(navigator.storage && navigator.storage.estimate)) { say('unknown'); return; }
    navigator.storage.estimate().then(function (e) {
      say(Math.round((e.usage || 0) / 1048576) + '/' + Math.round((e.quota || 0) / 1048576) + ' MiB');
    }, function () { say('unknown'); });
  }
  var origLog = console.log;
  console.log = function () {
    var r = origLog.apply(console, arguments);
    if (arguments.length && String(arguments[0]).indexOf('IndexedDB not available') === 0) {
      try { reportUnavailable(); } catch (err) { /* diagnostics only */ }
    }
    return r;
  };

  /* Ctrl+W/T/N cannot be cancelled by a page; the leave prompt covers them while armed. */
  var guard = window.__gsTabGuard = window.__gsTabGuard || { armed: false };
  window.addEventListener('beforeunload', function (e) {
    if (!guard.armed) { return; }
    e.preventDefault();
    e.returnValue = '';
    return '';
  });

  w.lockKeyboard = function () {
    var k = navigator.keyboard;
    if (!k || !k.lock) { return false; }
    try { var p = k.lock(); if (p && p.catch) { p.catch(function () {}); } } catch (err) { return false; }
    return true;
  };
  w.unlockKeyboard = function () {
    var k = navigator.keyboard;
    try { if (k && k.unlock) { k.unlock(); } } catch (err) { /* nothing to release */ }
  };
  /* Escape must not leave fullscreen, so lock whenever the page enters it, however it got there. */
  document.addEventListener('fullscreenchange', function () {
    if (document.fullscreenElement) { w.lockKeyboard(); } else { w.unlockKeyboard(); }
  });

  /* JSON text in, because only primitives cross the bridge cheaply. */
  w.postToParent = function (json) {
    try {
      if (!window.parent || window.parent === window) { return false; }
      window.parent.postMessage(JSON.parse(json), '*');
      return true;
    } catch (err) { return false; }
  };

  w.isMetered = function () {
    var c = navigator.connection;
    return !!(c && (c.saveData === true || c.type === 'cellular'));
  };

  /* The WebAssembly heap in bytes (0 when the page exposes none): the global HEAP8 of a plain emscripten build, else Module.HEAP8. */
  w.heapBytes = function () {
    try {
      if (typeof HEAP8 !== 'undefined' && HEAP8 && HEAP8.length) { return HEAP8.length; }
      var m = window.Module;
      if (m && m.HEAP8 && m.HEAP8.length) { return m.HEAP8.length; }
    } catch (err) { return 0; }
    return 0;
  };

  w.downloadText = function (text, filename) {
    var b = new Blob([text], { type: 'text/plain' });
    var a = document.createElement('a');
    a.href = URL.createObjectURL(b);
    a.download = filename;
    document.body.appendChild(a);
    a.click();
    a.remove();
  };

  /* A Promise cannot be awaited from GDScript: start it, then poll the property. '' means pending. */
  w.startStorageEstimate = function () {
    w.storageEstimate = '';
    if (!(navigator.storage && navigator.storage.estimate)) { return false; }
    navigator.storage.estimate().then(function (e) {
      w.storageEstimate = JSON.stringify({ usage: e.usage || 0, quota: e.quota || 0 });
    }).catch(function () {
      w.storageEstimate = '{"usage":0,"quota":0}';
    });
    return true;
  };
  w.requestPersistentStorage = function () {
    if (navigator.storage && navigator.storage.persist) {
      navigator.storage.persist().catch(function () {});
    }
  };

  /* Whole-body GET for GSWeb.fetch_bytes. The engine's HTTPRequest reads one stream chunk per frame
   * (~0.4 MB/s at 60 fps); arrayBuffer() lets the browser read at line speed and hands over one buffer. */
  var fetches = {};
  var fetchNext = 1;
  w.fetchStart = function (url, headersJson, timeoutMs, maxBytes) {
    if (typeof fetch !== 'function' || typeof AbortController !== 'function') { return 0; }
    var id = fetchNext++;
    var f = { done: false, info: '', body: null, ctl: new AbortController(), timer: 0 };
    fetches[id] = f;
    var finish = function (info, body) {
      if (f.done) { return; }
      f.done = true;
      f.info = JSON.stringify(info);
      f.body = body;
      if (f.timer) { clearTimeout(f.timer); }
    };
    if (timeoutMs > 0) {
      f.timer = setTimeout(function () { finish({ error: 'timeout' }, null); f.ctl.abort(); }, timeoutMs);
    }
    var headers = {};
    try { headers = JSON.parse(headersJson) || {}; } catch (e) { headers = {}; }
    /* A gs-cloud object already in gs_objects is answered from there as a whole 200 (which replaces any
     * partial, so a Range header does not matter); gs-cloud checks the hash again before using it. */
    cachedObject(url).then(function (bytes) {
      if (f.done) { return; }
      if (!bytes) { fetchNet(f, finish, url, headers, maxBytes); return; }
      if (maxBytes > 0 && bytes.byteLength > maxBytes) { finish({ error: 'too_large', status: 200, size: bytes.byteLength }, null); return; }
      finish({ status: 200, headers: ['content-length: ' + bytes.byteLength, 'x-gs-object-cache: hit'], size: bytes.byteLength }, bytes);
    });
    return id;
  };
  function fetchNet(f, finish, url, headers, maxBytes) {
    fetch(url, { method: 'GET', headers: headers, signal: f.ctl.signal }).then(function (resp) {
      var list = [];
      resp.headers.forEach(function (v, k) { list.push(k + ': ' + v); });
      var len = Number(resp.headers.get('content-length') || 0);
      if (maxBytes > 0 && len > maxBytes) {
        finish({ error: 'too_large', status: resp.status, size: len }, null);
        f.ctl.abort();
        return null;
      }
      return resp.arrayBuffer().then(function (buf) {
        if (maxBytes > 0 && buf.byteLength > maxBytes) {
          finish({ error: 'too_large', status: resp.status, size: buf.byteLength }, null);
          return;
        }
        finish({ status: resp.status, headers: list, size: buf.byteLength }, new Uint8Array(buf));
      });
    }).catch(function (e) {
      finish({ error: 'network', detail: String(e && e.message || e) }, null);
    });
  }
  /* '' while in flight, then the JSON {status, headers, size} or {error, detail}. */
  w.fetchPoll = function (id) {
    var f = fetches[id];
    if (!f) { return '{"error":"unknown"}'; }
    return f.done ? f.info : '';
  };
  /* The body as a Uint8Array (null when there is none); forgets the fetch. */
  w.fetchTake = function (id) {
    var f = fetches[id];
    delete fetches[id];
    return f ? f.body : null;
  };
  w.fetchDrop = function (id) {
    var f = fetches[id];
    delete fetches[id];
    if (f && !f.done) { f.done = true; f.ctl.abort(); }
  };

  /* A named string for a harness (Playwright) to read: window.gsWeb.published[key] and its performance.now() in publishedAt[key]. */
  // The object store as the page's caches see it. A held object is not in MEMFS (the heap) but gs_objects has it, and
  // fetchStart serves its URL from there, so a caller may treat it as present: it loads without a download.
  w.objectStoreState = function () { return w.objState; };
  w.objectHeld = function (sha) {
    return w.objState === 'ready' && typeof sha === 'string' && !!(objHave[sha] || pendingBySha[sha]);
  };
  w.objectHeldCount = function () {
    if (w.objState !== 'ready') { return 0; }
    var n = 0;
    var k;
    for (k in objHave) { if (objHave[k]) { n++; } }
    for (k in pendingBySha) { if (!objHave[k]) { n++; } }
    return n;
  };
  // Forgets one object everywhere: gs_objects, and a copy still waiting in FILE_DATA to be moved.
  w.objectDrop = function (sha) {
    if (typeof sha !== 'string' || w.objState !== 'ready') { return false; }
    var had = !!(objHave[sha] || pendingBySha[sha]);
    /* An old copy still in FILE_DATA: move it out first (that deletes the original), or the next listing would find it again. */
    if (pendingBySha[sha]) { migrateOne(pendingBySha[sha]).then(function () { objDelete(sha); }); }
    objDelete(sha);
    return had;
  };
  w.objectClear = function () {
    if (w.objState !== 'ready') { return 0; }
    var all = {};
    var k;
    for (k in objHave) { all[k] = true; }
    for (k in pendingBySha) { all[k] = true; }
    var n = 0;
    for (k in all) { w.objectDrop(k); n++; }
    return n;
  };
  // Runs the age and size prune now; resolves how many objects it removed.
  w.objectPrune = function () { return objPrune(); };
  w.publish = function (key, text) { w.published[key] = text; w.publishedAt[key] = performance.now(); };
})();
