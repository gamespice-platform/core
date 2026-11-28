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
   * longer matches (another tab wrote it) or a save that aborted drops the copy, and the next save walks.
   * It also numbers the saves, so GSWeb.flush_filesystem can wait for one that began after its writes. */
  var STORE = 'FILE_DATA';
  var known = {};            // db name -> {path: Date}, or absent when it must be walked
  var txOps = new WeakMap(); // readwrite transaction -> [[path, Date | null]]
  var current = null;        // the save whose remote set is being handed to IDBFS

  function forget(dbName) { delete known[dbName]; }

  function noteWrite(store, path, stamp) {
    var tx = store.transaction;
    var db = tx.db.name;
    if (current) { current.tx = tx; }
    if (typeof path !== 'string' || (stamp !== null && !(stamp instanceof Date))) { forget(db); return; }
    var ops = txOps.get(tx);
    if (!ops) {
      ops = [];
      txOps.set(tx, ops);
      tx.addEventListener('complete', function () {
        var set = known[db];
        if (!set) { return; }
        for (var i = 0; i < ops.length; i++) {
          if (ops[i][1] === null) { delete set[ops[i][0]]; } else { set[ops[i][0]] = ops[i][1]; }
        }
      });
      tx.addEventListener('abort', function () { forget(db); });
    }
    ops.push([path, stamp]);
  }

  function installIdbfsRemoteCache() {
    if (typeof IDBIndex === 'undefined' || typeof IDBObjectStore === 'undefined') { return; }
    var origPut = IDBObjectStore.prototype.put;
    var origDelete = IDBObjectStore.prototype.delete;
    var origKeyCursor = IDBIndex.prototype.openKeyCursor;

    IDBObjectStore.prototype.put = function (value, key) {
      var req = origPut.apply(this, arguments);
      if (this.name === STORE) { noteWrite(this, key, value && value.timestamp); }
      return req;
    };
    IDBObjectStore.prototype.delete = function (key) {
      var req = origDelete.apply(this, arguments);
      if (this.name === STORE) { noteWrite(this, key, null); }
      return req;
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
        var count = index.objectStore.count();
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
