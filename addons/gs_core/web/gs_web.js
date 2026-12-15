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

  function installIdbfsRemoteCache() {
    if (typeof IDBIndex === 'undefined' || typeof IDBObjectStore === 'undefined' || typeof IDBKeyRange === 'undefined') { return; }
    var origPut = IDBObjectStore.prototype.put;
    var origDelete = IDBObjectStore.prototype.delete;
    var origGet = IDBObjectStore.prototype.get;
    var origKeyCursor = IDBIndex.prototype.openKeyCursor;

    IDBObjectStore.prototype.put = function (value, key) {
      if (this.name !== STORE || typeof key !== 'string') { return origPut.apply(this, arguments); }
      var data = value && value.contents;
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
        w.idbReads++;
        if (head && head.contents && head.contents.byteLength) { w.idbReadBytes += head.contents.byteLength; }
        if (head && head.parts) { w.idbReadBytes += head.size || 0; }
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
      var dbName = index.objectStore.transaction.db.name;
      var save = { seq: ++w.idbSyncStarted, t0: performance.now(), tx: null };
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

      function serveKnown(set) {
        w.idbCacheServed++;
        var paths = Object.keys(set);
        var i = 0;
        var more = true;
        var step = function () { more = true; };
        while (more) {
          more = false;
          if (i >= paths.length) { deliver(null); return; }
          var p = paths[i++];
          deliver({ primaryKey: p, key: set[p], continue: step });
        }
      }

      function walk() {
        w.idbWalks++;
        var seen = {};
        var req = origKeyCursor.call(index);
        req.onsuccess = function (event) {
          var cursor = event.target.result;
          if (cursor) {
            seen[cursor.primaryKey] = cursor.key;
            deliver(cursor);
            return;
          }
          known[dbName] = seen;
          deliver(null);
        };
        req.onerror = function (event) {
          forget(dbName);
          if (fake.onerror) { fake.onerror(event); }
        };
      }

      var set = known[dbName];
      if (!set) {
        walk();
      } else {
        var count = index.count(); // the index, not the store: parts have no timestamp and are not files
        count.onsuccess = function () {
          var now = known[dbName];
          if (now && Object.keys(now).length === count.result) { serveKnown(now); return; }
          forget(dbName);
          walk();
        };
      }
      return fake;
    };
  }

  /* A save is complete once its reconcile transaction commits, or at once when it had nothing to write. */
  function finishSave(save) {
    var done = function () {
      w.idbSyncDone = Math.max(w.idbSyncDone, save.seq);
      w.idbSyncLastMs = Math.round(performance.now() - save.t0);
    };
    if (!save.tx) { done(); return; }
    save.tx.addEventListener('complete', done);
    save.tx.addEventListener('abort', function () { w.idbSyncFailed++; });
  }

  try { installIdbfsRemoteCache(); } catch (err) { /* the engine's own walk still works */ }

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
    return id;
  };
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
  w.publish = function (key, text) { w.published[key] = text; w.publishedAt[key] = performance.now(); };
})();
