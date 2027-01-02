extends Node

## Exercises GSHttp and the filesystem helpers it leans on, against a real loopback socket, headless; exits non-zero on failure.
## The server lives here because [method GSHttp.download_to_file]'s resume cases (206, a 200 ignoring Range, 416, a 500 mid-resume) are reachable
## only over a socket; [HTTPRequest] has no append mode, so a resume writing only the tail passes any check of the response rather than the bytes.

const PORT_FIRST := 28230
const PORT_LAST := 28330

# Long enough that a truncated result is obvious in a byte count rather than
# needing a diff, and not so long that the server has to think about framing.
const BODY := "0123456789ABCDEFGHIJKLMNOPQRSTUVWXYZ\
abcdefghijklmnopqrstuvwxyz0123456789ABCDEFGHIJKLMNOPQRSTUVWXYZ"

const CHECKS := 76

## The scratch directory. Removed at the start of every run and at the end.
const SCRATCH := "user://http_selftest"

## Sections entered against sections that ran to their last line, and against this: a runtime error aborts a section silently,
## and a section that bailed after a failed guard counts as unfinished on purpose. The CHECKS total is the other half (docs/testing.md).
const SECTIONS := 14

var _passed := 0
var _failed := 0
var _failures := PackedStringArray()
var _entered := 0
var _completed := 0

var _server := TCPServer.new()
var _clients: Array[StreamPeerTCP] = []
var _port := 0

## What the next request gets. Set per case.
var _mode := "range"
var _requests: Array[Dictionary] = []

var _http: GSHttp
var _stall_reply := PackedByteArray()


func _ready() -> void:
	GSLog.set_level(GSLog.Level.ERROR)
	_run()


func _run() -> void:
	print("gs-core HTTP self-test")
	print("")

	if not _listen():
		print("  FAIL  could not bind a loopback port in %d-%d" % [PORT_FIRST, PORT_LAST])
		get_tree().quit(1)
		return

	# Every file is written fresh each run: a leftover `replace_absent.bin` made "works when there is
	# nothing to replace" replace something (docs/testing.md).
	GSPaths.remove_tree(SCRATCH)

	_http = GSHttp.new()
	# Retries would turn a deliberate 500 into three of them and hide which
	# attempt the assertions are about.
	_http.max_retries = 0
	add_child(_http)

	_test_transfer_defaults()
	await _test_plain_download()
	await _test_resume_joins()
	await _test_resume_ignored_range()
	await _test_resume_failure_preserves_partial()
	await _test_range_not_satisfiable()
	await _test_retry_after()
	await _test_write_retries()
	await _test_max_bytes()
	await _test_stall()
	_test_append_file()
	_test_replace_file()
	_test_atomic_write()
	_test_short_write()
	GSPaths.remove_tree(SCRATCH)

	print("")
	print("%d passed, %d failed" % [_passed, _failed])

	for line in _failures:
		print("  FAIL  %s" % line)

	print("%d of %d sections ran to their last line" % [_completed, _entered])
	if _entered != SECTIONS or _completed != _entered:
		print("ERROR: %d sections entered and %d completed, %d expected. One aborted or was skipped." % [
			_entered, _completed, SECTIONS
		])
		get_tree().quit(1)
		return
	# The total the section counter cannot be. A runtime error inside a section aborts
	# that function, and the counter is satisfied because the section had already
	# announced itself. See docs/testing.md.
	if _passed + _failed != CHECKS:
		print("ERROR: %d checks ran, %d expected. A section aborted part-way." % [
			_passed + _failed, CHECKS
		])
		get_tree().quit(1)
		return
	get_tree().quit(1 if _failed > 0 else 0)


# Downloads

func _test_transfer_defaults() -> void:
	_entered += 1
	print("transfer defaults")
	var h := GSHttp.new()
	_check(h.download_chunk_size >= 1048576, "chunk size defaults to 1 MiB or more", str(h.download_chunk_size))
	_check(h.download_chunk_size <= GSHttp.MAX_CHUNK_SIZE, "and stays within HTTPRequest's 16 MiB limit")
	_check(not h.use_threads, "threaded reads are opt-in")
	add_child(h)
	var req := h._acquire()
	_check(req != null and req.download_chunk_size == h.download_chunk_size, "pooled requests carry the chunk size")
	h.queue_free()
	_completed += 1


func _test_plain_download() -> void:
	_section("a download with no range at all")

	var dest := _scratch("plain.bin")
	_mode = "range"

	var res := await _http.download_to_file(_url(), dest)

	_check(res.ok, "succeeds", "" if res.ok else res.error.message)
	if res.ok:
		var d: Dictionary = res.value
		_check(int(d["status"]) == 200, "answers 200")
		_check(not bool(d["resumed"]), "and does not claim to have resumed")
	_check(_read(dest) == BODY, "and writes the whole body")
	_check(not FileAccess.file_exists(dest + ".resume"), "leaving no sibling behind")
	_done()


func _test_resume_joins() -> void:
	_section("a resumed download")

	# The shape GameSpice Cloud produces: an interrupted transfer left a prefix on
	# disk and its length is the offset asked for.
	var dest := _scratch("resume.bin")
	var have := 40
	_write(dest, BODY.substr(0, have))
	_mode = "range"

	var res := await _http.download_to_file(_url(), dest, have)

	_check(res.ok, "succeeds", "" if res.ok else res.error.message)
	_check(_requests.size() > 0 and str(_requests[-1].get("range", "")) == "bytes=%d-" % have,
		"asks for exactly the bytes it is missing",
		str(_requests[-1].get("range", "")) if _requests.size() > 0 else "no request")

	if res.ok:
		var d: Dictionary = res.value
		_check(int(d["status"]) == 206, "and is answered 206")
		_check(bool(d["resumed"]), "and reports resumed")
		_check(int(d["size"]) == BODY.length(),
			"and reports the size of the whole file, not of the range",
			"%d vs %d" % [int(d["size"]), BODY.length()])

	# The assertion this file exists for. HTTPRequest truncates download_file,
	# so the naive implementation leaves the tail of the file where the file
	# should be — the right length is not enough, the prefix has to survive.
	var got := _read(dest)
	_check(got == BODY,
		"and the bytes already on disk are still in front of the ones that arrived",
		"got %d bytes: %s" % [got.length(), got.substr(0, 24)])
	_check(not FileAccess.file_exists(dest + ".resume"),
		"and the sibling it staged through is cleaned up")
	_done()


func _test_resume_ignored_range() -> void:
	_section("a resume against a host that ignores Range")

	# Plenty of static hosts and proxies answer 200 with the whole body. The
	# response is a complete file, so appending it would give the prefix twice.
	var dest := _scratch("ignored.bin")
	var have := 40
	_write(dest, BODY.substr(0, have))
	_mode = "ignore-range"

	var res := await _http.download_to_file(_url(), dest, have)

	_check(res.ok, "succeeds", "" if res.ok else res.error.message)
	if res.ok:
		var d: Dictionary = res.value
		_check(int(d["status"]) == 200, "is answered 200")
		_check(not bool(d["resumed"]),
			"and does NOT report resumed, so a caller hashing the result knows why")

	var got := _read(dest)
	_check(got == BODY,
		"and the file is the resource once, not its prefix twice",
		"got %d bytes, expected %d" % [got.length(), BODY.length()])
	_check(not FileAccess.file_exists(dest + ".resume"), "leaving no sibling behind")
	_done()


func _test_resume_failure_preserves_partial() -> void:
	_section("a resume that fails mid-transfer")

	# The reason the staging file is worth its complexity: a resume that writes
	# straight into the partial destroys it on the way to failing, and the next
	# attempt has neither the bytes nor a way to know they are gone.
	var dest := _scratch("failed.bin")
	var have := 40
	_write(dest, BODY.substr(0, have))
	_mode = "error"

	var res := await _http.download_to_file(_url(), dest, have)

	_check(not res.ok, "fails")
	_check(_read(dest) == BODY.substr(0, have),
		"and the partial it was extending is byte-for-byte what it was",
		"%d bytes" % _read(dest).length())
	_check(not FileAccess.file_exists(dest + ".resume"),
		"and the staging file does not accumulate beside it")
	_done()


func _test_range_not_satisfiable() -> void:
	_section("a resume the server answers 416")

	var dest := _scratch("over.bin")
	_write(dest, BODY)
	_mode = "416"

	var res := await _http.download_to_file(_url(), dest, BODY.length())

	_check(not res.ok, "fails rather than being taken for an empty success")
	if not res.ok:
		_check(res.error.code == GSError.CODE_INVALID,
			"with a code the caller can branch on", res.code())
	_check(_read(dest) == BODY, "and leaves the local file alone")
	_check(not FileAccess.file_exists(dest + ".resume"), "leaving no sibling behind")
	_done()


func _test_retry_after() -> void:
	_section("a 429 with Retry-After on the file path")

	var dest := _scratch("throttled.bin")
	_mode = "429"

	var res := await _http.download_to_file(_url(), dest)

	_check(not res.ok, "fails")
	if not res.ok:
		_check(res.error.retry_after == 7.0,
			"carries the server's Retry-After", str(res.error.retry_after))
		_check(res.error.is_retryable(), "and is retryable")
	_done()


func _test_write_retries() -> void:
	_section("only reads are retried unless a caller asks")

	_mode = "error"
	_http.max_retries = 1
	var base := _http.retry_base_sec
	_http.retry_base_sec = 0.05

	_requests.clear()
	await _http.request(HTTPClient.METHOD_GET, _url())
	_check(_requests.size() == 2, "a failed GET is sent again", str(_requests.size()))
	_requests.clear()
	await _http.post_json(_url(), {})
	_check(_requests.size() == 1, "a failed POST is sent once", str(_requests.size()))
	_http.retry_writes = true
	_requests.clear()
	await _http.post_json(_url(), {})
	_check(_requests.size() == 2, "and again when retry_writes is on", str(_requests.size()))

	_http.retry_writes = false
	_http.max_retries = 0
	_http.retry_base_sec = base
	_done()


## A connection that sends headers and part of the body, then nothing, held open: the Windows FC client sat on one for minutes.
func _test_stall() -> void:
	_section("a download that stops sending bytes")
	_stall_reply = ("HTTP/1.1 200 OK\r\nContent-Length: %d\r\n\r\n" % BODY.length()).to_utf8_buffer()
	_stall_reply.append_array(BODY.substr(0, int(BODY.length() / 3.0)).to_utf8_buffer())
	_http.stall_timeout_sec = 0.6
	_http.timeout_sec = 30.0
	_mode = "stall"
	var dest := _scratch("stalled.bin")
	GSLoadProgress.reset()
	var t0 := Time.get_ticks_msec()
	var res := await _http.download_to_file(_url(), dest)
	var took := Time.get_ticks_msec() - t0
	_check(GSLoadProgress.arrived_msec() >= t0, "the bytes that did arrive were noted for a loading gate")
	_check(Time.get_ticks_msec() - GSLoadProgress.arrived_msec() >= 400, "and not the silence after them")
	_check(not res.ok, "fails instead of waiting out the 30 s total timeout")
	_check(took < 5000, "within a few stall windows", "%d ms" % took)
	if not res.ok:
		_check(res.error.code == GSError.CODE_TIMEOUT, "as a timeout", res.code())
		_check(res.error.is_retryable(), "which is retryable")
	t0 = Time.get_ticks_msec()
	var got := await _http.get_bytes(_url())
	_check(not got.ok and got.error.code == GSError.CODE_TIMEOUT, "get_bytes stalls out the same way", got.code() if not got.ok else "ok")
	_check(Time.get_ticks_msec() - t0 < 5000, "just as quickly", "%d ms" % (Time.get_ticks_msec() - t0))
	_drop_clients()
	_mode = "range"
	res = await _http.download_to_file(_url(), dest)
	_check(res.ok and _read(dest) == BODY, "a healthy download with the watchdog on still completes", "" if res.ok else res.error.message)
	_check(_http._in_flight == 0, "and nothing is left counted in flight", str(_http._in_flight))
	# A pooled node keeps the timeout it was made with unless _acquire re-applies it.
	_http.timeout_sec = 3.5
	var req := _http._acquire()
	_check(req != null and is_equal_approx(req.timeout, 3.5), "a reused pooled request takes the current timeout_sec",
		str(req.timeout) if req != null else "no node")
	if req != null:
		_http._release(req)
	_http.stall_timeout_sec = 0.0
	_http.timeout_sec = 20.0
	_done()


func _drop_clients() -> void:
	for c in _clients:
		c.disconnect_from_host()
	_clients.clear()


# The filesystem primitive

func _test_max_bytes() -> void:
	_section("max_bytes: a body longer than the caller allows is refused")
	_mode = "range"
	var dest := _scratch("capped.bin")
	var res := await _http.download_to_file(_url(), dest, 0, {}, 10)
	_check(not res.ok, "a download over its cap fails")
	_mode = "no-length"
	res = await _http.download_to_file(_url(), dest, 0, {}, 10)
	_check(not res.ok, "and so does one with no Content-Length that streams past it")
	_mode = "range"
	var got := await _http.get_bytes(_url(), {}, 10)
	_check(not got.ok, "get_bytes over its cap fails")
	got = await _http.get_bytes(_url(), {}, 1000)
	_check(got.ok and (got.value as PackedByteArray).size() == BODY.length(), "and under it succeeds")
	res = await _http.download_to_file(_url(), dest)
	_check(res.ok and _read(dest) == BODY, "the next uncapped request is not held to the last cap")
	_done()


func _test_append_file() -> void:
	_section("GSPaths.append_file")

	var dest := _scratch("append.bin")
	var src := _scratch("append.src")

	_write(dest, "AAAA")
	_write(src, "BBBB")
	var res := GSPaths.append_file(dest, src)
	_check(res.ok and _read(dest) == "AAAABBBB", "appends at the end by default", _read(dest))

	# A partial longer than the offset that was requested. Without the truncate
	# the tail of the old content survives past the join and the file is a
	# splice of two attempts.
	_write(dest, "AAAAXXXXXXXX")
	_write(src, "BBBB")
	res = GSPaths.append_file(dest, src, 4)
	_check(res.ok and _read(dest) == "AAAABBBB",
		"truncates to the offset first, so stale bytes past the join cannot survive",
		_read(dest))

	_write(dest, "AAAA")
	res = GSPaths.append_file(dest, src, 99)
	_check(not res.ok, "refuses an offset past the end rather than punching a hole")
	if not res.ok:
		_check(res.error.code == GSError.CODE_INVALID, "with CODE_INVALID", res.code())
	_check(_read(dest) == "AAAA", "and leaves the destination untouched when it refuses")

	res = GSPaths.append_file(_scratch("nope.bin"), _scratch("missing.src"))
	_check(not res.ok, "reports a missing source instead of creating an empty file")

	# Bigger than one chunk, because the loop is the part that can drop bytes.
	var big := "z".repeat(300000)
	_write(dest, "AAAA")
	_write(src, big)
	res = GSPaths.append_file(dest, src, 4, 4096)
	_check(res.ok and GSPaths.file_size(dest) == 4 + big.length(),
		"streams a source larger than its chunk without losing any of it",
		"%d bytes" % GSPaths.file_size(dest))
	_done()


func _test_replace_file() -> void:
	_section("GSPaths.replace_file")

	var dest := _scratch("replace.bin")
	var src := _scratch("replace.src")

	_write(dest, "old")
	_write(src, "new")

	var res := GSPaths.replace_file(dest, src)
	_check(res.ok, "succeeds over an existing destination",
		"" if res.ok else res.error.message)
	_check(_read(dest) == "new", "with the source's contents", _read(dest))
	_check(not FileAccess.file_exists(src), "and consumes the source")

	_write(src, "fresh")
	var absent := _scratch("replace_absent.bin")
	_check(not FileAccess.file_exists(absent), "there really is nothing there to replace")
	res = GSPaths.replace_file(absent, src)
	_check(res.ok and _read(absent) == "fresh", "and works when there is nothing to replace")
	_done()


## Two writers of one file at once (FC's suites all play as one player, four to a machine):
## a shared fixed .tmp had a reader see half a JSON file, "Could not read achievement progress".
func _test_atomic_write() -> void:
	_section("GSPaths.write_bytes atomic")

	var dest := _scratch("atomic.json")
	_write(dest, "old")
	var res := GSPaths.write_text(dest, "new")
	_check(res.ok and _read(dest) == "new", "replaces an existing file", _read(dest))

	var main_tmp := GSPaths.atomic_temp_path(dest)
	var worker_tmp := [""]
	var task := WorkerThreadPool.add_task(func() -> void: worker_tmp[0] = GSPaths.atomic_temp_path(dest))
	WorkerThreadPool.wait_for_task_completion(task)
	_check(main_tmp.ends_with(".tmp") and worker_tmp[0] != main_tmp, "each thread writes through a temporary of its own",
			"%s / %s" % [main_tmp, worker_tmp[0]])

	const WRITERS := 4
	const ROUNDS := 40
	var payload := {"steps": range(2000)}
	# Seeded first: "new" above is not JSON, and a read before the first writer finishes would see it.
	GSPaths.write_json(dest, payload)
	var failed := [0]
	var writer := func(_i: int) -> void:
		for _r in ROUNDS:
			if not GSPaths.write_json(dest, payload).ok:
				failed[0] += 1
	var group := WorkerThreadPool.add_group_task(writer, WRITERS)
	var reads := 0
	var bad := 0
	var detail := ""
	while not WorkerThreadPool.is_group_task_completed(group) or reads == 0:
		reads += 1
		var got := GSPaths.read_json(dest)
		if not got.ok or typeof(got.value) != TYPE_DICTIONARY:
			bad += 1
			detail = "%s; %d bytes" % [got.code() if not got.ok else "not an object", FileAccess.get_file_as_bytes(dest).size()]
	WorkerThreadPool.wait_for_group_task_completion(group)
	_check(failed[0] == 0, "%d writers x %d rounds all succeed" % [WRITERS, ROUNDS], "%d failed" % failed[0])
	_check(bad == 0, "a reader during them only ever sees a whole file", "%d of %d reads bad: %s" % [bad, reads, detail])
	var left := Array(DirAccess.get_files_at(ProjectSettings.globalize_path(SCRATCH))).filter(func(f: String) -> bool: return f.ends_with(".tmp"))
	_check(left.is_empty(), "and no temporary is left behind", str(left))
	_done()


## A full disk on PH stored 0 of a progress file's bytes and the rename put the empty temporary over the good file.
func _test_short_write() -> void:
	_section("GSPaths.write_bytes short write")

	var dest := _scratch("progress.json")
	var good := JSON.stringify({"unlocked": ["first_blood", "survivor"], "points": 120})
	_write(dest, good)
	var before := FileAccess.get_file_as_bytes(dest)
	var errors: Array[Dictionary] = []
	var sink := func(r: Dictionary) -> void:
		if int(r["level"]) >= GSLog.Level.ERROR and r["channel"] == GSPaths.CHANNEL:
			errors.append(r)
	GSLog.add_sink(sink)

	var payload := JSON.stringify({"unlocked": ["first_blood", "survivor", "marksman"], "points": 180})
	for keep: int in [0, 7]:
		GSPaths._fault_short_write = keep
		var res := GSPaths.write_text(dest, payload)
		GSPaths._fault_short_write = -1
		_check(not res.ok, "a write that stores %d of %d bytes fails" % [keep, payload.length()])
		_check(FileAccess.get_file_as_bytes(dest) == before, "and the old file survives byte-identical", _read(dest))
		_check(not FileAccess.file_exists(GSPaths.atomic_temp_path(dest)), "and its temporary is removed")
	_check(errors.size() == 2, "each one is logged as an error on %s" % GSPaths.CHANNEL, str(errors.size()))
	var last := errors[-1] if not errors.is_empty() else {}
	_check(not last.is_empty() and int(last["fields"].get("written", -1)) == 7 and last["fields"].get("path", "") == dest,
			"naming the file and the bytes that landed", str(last.get("fields", {})))
	GSLog.remove_sink(sink)

	var whole := GSPaths.write_text(dest, payload)
	_check(whole.ok and _read(dest) == payload, "with the seam off the same write lands whole", "" if whole.ok else whole.error.message)
	_done()


# The server

func _listen() -> bool:
	for p in range(PORT_FIRST, PORT_LAST):
		if _server.listen(p, "127.0.0.1") == OK:
			_port = p
			return true
	return false


func _url() -> String:
	return "http://127.0.0.1:%d/content.bin" % _port


func _process(_delta: float) -> void:
	while _server.is_connection_available():
		_clients.append(_server.take_connection())

	for c in _clients:
		c.poll()
		if c.get_status() != StreamPeerTCP.STATUS_CONNECTED:
			continue
		if c.get_available_bytes() <= 0:
			continue
		var raw := c.get_utf8_string(c.get_available_bytes())
		if raw.strip_edges() == "":
			continue
		_answer(c, raw)


func _answer(c: StreamPeerTCP, raw: String) -> void:
	var range_header := ""
	for line in raw.split("\r\n"):
		if line.to_lower().begins_with("range:"):
			range_header = line.split(":", true, 1)[1].strip_edges()

	_requests.append({"range": range_header})

	var start := 0
	if range_header.begins_with("bytes="):
		start = int(range_header.substr(6).split("-")[0])

	var head := ""
	var body := ""

	match _mode:
		"error":
			head = "HTTP/1.1 500 Internal Server Error\r\n"
			body = "no"
		"429":
			head = "HTTP/1.1 429 Too Many Requests\r\nRetry-After: 7\r\n"
			body = "slow"
		"416":
			head = "HTTP/1.1 416 Range Not Satisfiable\r\n"
			head += "Content-Range: bytes */%d\r\n" % BODY.length()
		"stall":
			_answer_stall(c)
			return
		"ignore-range":
			# Answering 200 to a Range request: legal, common, and the case a
			# naive append turns into a duplicated prefix.
			head = "HTTP/1.1 200 OK\r\n"
			body = BODY
		_:
			if start > 0:
				head = "HTTP/1.1 206 Partial Content\r\n"
				head += "Content-Range: bytes %d-%d/%d\r\n" % [
					start, BODY.length() - 1, BODY.length()
				]
				body = BODY.substr(start)
			else:
				head = "HTTP/1.1 200 OK\r\n"
				body = BODY

	head += "Accept-Ranges: bytes\r\n"
	if _mode != "no-length":
		head += "Content-Length: %d\r\n" % body.length()
	head += "Connection: close\r\n\r\n"

	c.put_data((head + body).to_utf8_buffer())
	c.disconnect_from_host()


## Promises the whole body, sends a third of it and keeps the socket open. Built once in [method _test_stall], outside the frame.
func _answer_stall(c: StreamPeerTCP) -> void:
	c.put_data(_stall_reply)


# Scratch files

func _scratch(name: String) -> String:
	GSPaths.ensure_dir(SCRATCH)
	return SCRATCH.path_join(name)


func _write(path: String, text: String) -> void:
	var f := FileAccess.open(path, FileAccess.WRITE)
	f.store_string(text)
	f.close()


func _read(path: String) -> String:
	if not FileAccess.file_exists(path):
		return ""
	return FileAccess.get_file_as_string(path)


# Assertions

func _section(title: String) -> void:
	_entered += 1
	_group(title)


## A section reached its last line. See [constant SECTIONS].
func _done() -> void:
	_completed += 1


func _check(condition: bool, what: String, detail: String = "") -> bool:
	if condition:
		_passed += 1
		print("  ok    %s" % what)
	else:
		_failed += 1
		_failures.append(what if detail == "" else "%s — %s" % [what, detail])
		print("  FAIL  %s%s" % [what, "" if detail == "" else " — " + detail])
	return condition


func _group(title: String) -> void:
	print("")
	print("%s" % title)
