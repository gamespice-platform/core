@tool
class_name GSHttp
extends "res://addons/gs_core/net/gs_http_base.gd"

## An HTTP client that works identically on desktop, mobile and the browser: [HTTPRequest], not [HTTPClient] (absent on web).
## Retries (jittered backoff) cover transport failures, 5xx and 429 only, never 4xx. On web a failure with no useful error is almost always CORS.
## [code]await http.get_json("/api/app/v1/me", {"Authorization": "Bearer …"})[/code].

const CHANNEL := "http"

## The [signal HTTPRequest.request_completed] result a stalled request ends with ([member stall_timeout_sec]).
## Past the engine's [enum HTTPRequest.Result] so it cannot collide with one.
const RESULT_STALLED := 1000

## Meta key on a pooled [HTTPRequest] naming the request its stall watchdog belongs to.
const _WATCH_META := &"gs_http_watch"

var _watch_seq: int = 0


## GET, parsing the response as JSON.
func get_json(path: String, headers: Dictionary = {}) -> GSResult:
	var res := await request(HTTPClient.METHOD_GET, path, PackedByteArray(), headers)
	if not res.ok:
		return res
	return _parse_json(res.value)


## POST a JSON body, parsing the response as JSON.
# hot-script: rules runs at load, on an event or for tools. Per-tick work here: WRITE IT IN RUST.
func post_json(
	path: String,
	body: Variant,
	headers: Dictionary = {}
) -> GSResult:
	var merged := headers.duplicate()
	merged["Content-Type"] = "application/json"

	var res := await request(
		HTTPClient.METHOD_POST,
		path,
		JSON.stringify(body).to_utf8_buffer(),
		merged
	)
	if not res.ok:
		return res
	return _parse_json(res.value)


func put_json(
	path: String,
	body: Variant,
	headers: Dictionary = {}
) -> GSResult:
	var merged := headers.duplicate()
	merged["Content-Type"] = "application/json"

	var res := await request(
		HTTPClient.METHOD_PUT,
		path,
		JSON.stringify(body).to_utf8_buffer(),
		merged
	)
	if not res.ok:
		return res
	return _parse_json(res.value)


## GET raw bytes. [param max_bytes] > 0 refuses a longer body (as does [member max_response_bytes]).
func get_bytes(path: String, headers: Dictionary = {}, max_bytes: int = 0) -> GSResult:
	var res := await _capped(max_bytes, HTTPClient.METHOD_GET, path, PackedByteArray(), headers, true)
	if not res.ok:
		return res
	var response: Dictionary = res.value
	return GSResult.success(response["body"])


## Performs a request, retrying a GET or HEAD (anything with [member retry_writes]). The value is [code]{status, headers, body, body_text,
## attempts}[/code]; a failure carries the status and the first 512 bytes of the body.
# hot-script: rules runs at load, on an event or for tools. Per-tick work here: WRITE IT IN RUST.
func request(
	method: int,
	path: String,
	body: PackedByteArray = PackedByteArray(),
	headers: Dictionary = {},
	decode_text: bool = true
) -> GSResult:
	return await _request(method, path, body, headers, decode_text, 0)


## [method request] when uncapped, so a subclass overriding it still sees every call it saw before.
func _capped(max_bytes: int, method: int, path: String, body: PackedByteArray, headers: Dictionary, decode_text: bool) -> GSResult:
	if max_bytes <= 0:
		return await request(method, path, body, headers, decode_text)
	return await _request(method, path, body, headers, decode_text, max_bytes)


# hot-script: rules runs at load, on an event or for tools. Per-tick work here: WRITE IT IN RUST.
func _request(
	method: int,
	path: String,
	body: PackedByteArray,
	headers: Dictionary,
	decode_text: bool,
	max_bytes: int,
	whole_body: bool = false
) -> GSResult:
	var url := resolve_url(path)
	var header_list := _build_headers(headers)

	var attempt := 0
	var last: GSResult = null
	var repeatable := retry_writes or method == HTTPClient.METHOD_GET or method == HTTPClient.METHOD_HEAD
	var retries := max_retries if repeatable else 0

	while attempt <= retries:
		attempt += 1

		if whole_body:
			last = await _attempt_whole(url, header_list, decode_text, max_bytes)
		else:
			last = await _attempt(method, url, body, header_list, decode_text, max_bytes)

		if last.ok:
			var v: Dictionary = last.value
			v["attempts"] = attempt
			return GSResult.success(v)

		if attempt > retries or not last.is_retryable():
			break

		var delay := _backoff_delay(attempt, last.error)
		GSLog.debug(
			CHANNEL,
			"retrying",
			{
				"url": _redact(url),
				"attempt": attempt,
				"in": "%.2fs" % delay,
				"why": last.code(),
			}
		)

		var timer := get_tree().create_timer(delay)
		await timer.timeout

	return last


# hot-script: rules runs at load, on an event or for tools. Per-tick work here: WRITE IT IN RUST.
func _attempt(
	method: int,
	url: String,
	body: PackedByteArray,
	header_list: PackedStringArray,
	decode_text: bool = true,
	max_bytes: int = 0
) -> GSResult:
	var req := _acquire()
	if req == null:
		return GSResult.fail(
			GSError.CODE_STATE,
			"Too many concurrent HTTP requests.",
			"pool limit is %d" % MAX_POOL
		)
	req.body_size_limit = _limit_for(max_bytes)

	_in_flight += 1

	var out: GSResult
	# request_raw takes a PackedByteArray; request() takes a String and would
	# mangle a binary body through UTF-8 conversion.
	var err := req.request_raw(url, header_list, method, body)

	if err != OK:
		out = GSResult.failure(
			GSError.from_engine(err, "starting request to %s" % _redact(url))
		)
	else:
		var completed: Array = await _await_done(req, url)
		out = _interpret(completed, url, decode_text)

	_in_flight -= 1
	_release(req)
	return out


## [method _attempt] as one browser fetch read whole ([method GSWeb.fetch_bytes]); GET only.
# hot-script: rules runs at load, on an event or for tools. Per-tick work here: WRITE IT IN RUST.
func _attempt_whole(url: String, header_list: PackedStringArray, decode_text: bool, max_bytes: int) -> GSResult:
	var res := await GSWeb.fetch_bytes(url, header_list, timeout_sec, maxi(_limit_for(max_bytes), 0))
	if not res.ok:
		return res
	var r: Dictionary = res.value
	return _interpret([HTTPRequest.RESULT_SUCCESS, r["status"], r["headers"], r["body"]], url, decode_text)


## Awaits [param req]'s [signal HTTPRequest.request_completed], with the stall watchdog running when [member stall_timeout_sec] > 0.
## The watchdog cancels a request that received no bytes and changed no client state for that long, and completes it as
## [constant RESULT_STALLED] itself: [method HTTPRequest.cancel_request] emits nothing, so a bare await would hang forever.
# hot-script: rules runs at load, on an event or for tools. Per-tick work here: WRITE IT IN RUST.
func _await_done(req: HTTPRequest, url: String) -> Array:
	if stall_timeout_sec <= 0.0 or not is_inside_tree():
		return await req.request_completed
	_watch_seq += 1
	var token: int = _watch_seq
	req.set_meta(_WATCH_META, token)
	_watch_stall(req, url, token)
	var completed: Array = await req.request_completed
	# Ends the watchdog: it checks the token every tick and the node may serve another request next.
	if is_instance_valid(req):
		req.set_meta(_WATCH_META, 0)
	return completed


## The watchdog behind [method _await_done]; returns when the request finishes or is cancelled as stalled.
# hot-script: rules runs at load, on an event or for tools. Per-tick work here: WRITE IT IN RUST.
func _watch_stall(req: HTTPRequest, url: String, token: int) -> void:
	var limit_ms: int = int(stall_timeout_sec * 1000.0)
	var tick: float = clampf(stall_timeout_sec / 8.0, 0.05, 1.0)
	var last_bytes: int = -1
	var last_status: int = -1
	var since_ms: int = Time.get_ticks_msec()
	while true:
		# process_always: a paused tree must not pause the watchdog of a request it also paused.
		await get_tree().create_timer(tick, true, false, true).timeout
		if not is_instance_valid(req) or int(req.get_meta(_WATCH_META, 0)) != token:
			return
		var got: int = req.get_downloaded_bytes()
		var status: int = req.get_http_client_status()
		var now: int = Time.get_ticks_msec()
		if got > maxi(last_bytes, 0):
			GSLoadProgress.note_arrival()
		if got != last_bytes or status != last_status:
			last_bytes = got
			last_status = status
			since_ms = now
			continue
		if now - since_ms < limit_ms:
			continue
		req.set_meta(_WATCH_META, 0)
		GSLog.warn(CHANNEL, "request stalled; cancelled", {
			"url": _redact(url),
			"bytes": got,
			"body_size": req.get_body_size(),
			"stalled_sec": stall_timeout_sec,
			"client_status": status,
			"processing": req.can_process(),
		})
		req.cancel_request()
		req.request_completed.emit(RESULT_STALLED, 0, PackedStringArray(), PackedByteArray())
		return


## Turns [signal HTTPRequest.request_completed]'s four arguments into a result.
# hot-script: rules runs at load, on an event or for tools. Per-tick work here: WRITE IT IN RUST.
func _interpret(
	completed: Array, url: String, decode_text: bool = true
) -> GSResult:
	var result: int = completed[0]
	var status: int = completed[1]
	var raw_headers: PackedStringArray = completed[2]
	var body: PackedByteArray = completed[3]

	if result != HTTPRequest.RESULT_SUCCESS:
		return GSResult.failure(_transport_error(result, url))

	var headers := _parse_headers(raw_headers)

	if status < 200 or status >= 300:
		var e := GSError.from_http(status, body.get_string_from_utf8().substr(0, 512))
		if headers.has("retry-after"):
			var ra := str(headers["retry-after"]).strip_edges()
			if ra.is_valid_float():
				e.retry_after = ra.to_float()
		# 5xx and 429 are worth retrying; from_http maps them to codes that
		# is_retryable() already accepts, so nothing more is needed here.
		return GSResult.failure(e)

	if max_response_bytes > 0 and body.size() > max_response_bytes:
		return GSResult.fail(
			GSError.CODE_INVALID,
			"Response is larger than the configured limit.",
			"%d > %d bytes" % [body.size(), max_response_bytes]
		)

	# body_text is skipped for binary callers: UTF-8 decoding a PNG doubles its memory and
	# logs an engine error per file. Default on because existing callers read it.
	var out := {
		"status": status,
		"headers": headers,
		"body": body,
	}

	if decode_text:
		out["body_text"] = body.get_string_from_utf8()

	return GSResult.success(out)


## Maps [enum HTTPRequest.Result] to a [GSError], keeping retryable apart from not. On web
## these collapse to CANT_CONNECT because [code]fetch()[/code] will not say why (often CORS).
# hot-script: rules runs at load, on an event or for tools. Per-tick work here: WRITE IT IN RUST.
func _transport_error(result: int, url: String) -> GSError:
	var e := GSError.new()
	e.context = {"url": _redact(url), "result": result}

	match result:
		HTTPRequest.RESULT_TIMEOUT:
			e.code = GSError.CODE_TIMEOUT
			e.message = "The request timed out."
		RESULT_STALLED:
			e.code = GSError.CODE_TIMEOUT
			e.message = "The download stalled."
			e.detail = "no bytes for %s s" % stall_timeout_sec
		HTTPRequest.RESULT_CANT_CONNECT:
			e.code = GSError.CODE_NETWORK
			e.message = "Could not connect."
			if GSPlatform.is_web():
				e.detail = "in a browser this is usually a CORS or mixed-content block"
		HTTPRequest.RESULT_CANT_RESOLVE:
			e.code = GSError.CODE_NETWORK
			e.message = "Could not resolve the host."
		HTTPRequest.RESULT_CONNECTION_ERROR:
			e.code = GSError.CODE_NETWORK
			e.message = "The connection failed."
		HTTPRequest.RESULT_TLS_HANDSHAKE_ERROR:
			# Not retryable: a bad certificate is bad every time, and retrying
			# hides a real misconfiguration behind a slow failure.
			e.code = GSError.CODE_INVALID
			e.message = "The secure connection could not be established."
			e.detail = "certificate rejected"
		HTTPRequest.RESULT_REDIRECT_LIMIT_REACHED:
			e.code = GSError.CODE_INVALID
			e.message = "Too many redirects."
		HTTPRequest.RESULT_BODY_SIZE_LIMIT_EXCEEDED:
			e.code = GSError.CODE_INVALID
			e.message = "The response was too large."
		HTTPRequest.RESULT_DOWNLOAD_FILE_CANT_OPEN, \
		HTTPRequest.RESULT_DOWNLOAD_FILE_WRITE_ERROR:
			e.code = GSError.CODE_IO
			e.message = "Could not write the downloaded file."
		_:
			e.code = GSError.CODE_NETWORK
			e.message = "The request failed."
			e.detail = "HTTPRequest result %d" % result

	return e


## Downloads to a file, not memory. [param range_start] resumes a partial file (the caller
## verified its bytes); [param max_bytes] > 0 caps the body. Value: [code]{status, headers, size, resumed}[/code].
func download_to_file(
	url_or_path: String,
	dest_path: String,
	range_start: int = 0,
	headers: Dictionary = {},
	max_bytes: int = 0
) -> GSResult:
	var url := resolve_url(url_or_path)

	var parent := GSPaths.ensure_parent_dir(dest_path)
	if not parent.ok:
		return parent

	# On web a 2xx can leave no file behind. Detect it once (see below) and fall back
	# to memory, rather than keeping a list of platforms that would go stale.
	if not _engine_writes_downloads:
		return await _download_in_memory(url, dest_path, range_start, headers, max_bytes)

	var merged := headers.duplicate()

	# HTTPRequest truncates download_file, so a ranged body goes to a sibling and is
	# joined on: a failed resume then leaves the partial untouched.
	var resume_target := ""

	if range_start > 0:
		merged["Range"] = "bytes=%d-" % range_start
		resume_target = dest_path + ".resume"

	var header_list := _build_headers(merged)

	var req := _acquire()
	if req == null:
		return GSResult.fail(
			GSError.CODE_STATE, "Too many concurrent HTTP requests."
		)

	req.download_file = resume_target if resume_target != "" else dest_path
	req.body_size_limit = _limit_for(max_bytes)
	req.download_chunk_size = download_chunk_size if download_chunk_size > 0 else DEFAULT_CHUNK_SIZE

	_in_flight += 1

	var out: GSResult
	var err := req.request(url, header_list, HTTPClient.METHOD_GET)

	if err != OK:
		out = GSResult.failure(
			GSError.from_engine(err, "downloading %s" % _redact(url))
		)
	else:
		var completed: Array = await _await_done(req, url)
		var status: int = completed[1]
		var result: int = completed[0]

		if result != HTTPRequest.RESULT_SUCCESS:
			out = GSResult.failure(_transport_error(result, url))
		elif status == 416:
			# Local partial is at least as long as the resource: fail so the caller restarts from zero.
			out = GSResult.fail(
				GSError.CODE_INVALID,
				"The server rejected the resume range.",
				"local partial may be longer than the remote file"
			)
		elif status < 200 or status >= 300:
			var http_err := GSError.from_http(status)
			# Same as _request: a server's Retry-After beats a guessed backoff (429/503).
			var rh := _parse_headers(completed[2])
			if rh.has("retry-after"):
				var ra := str(rh["retry-after"]).strip_edges()
				if ra.is_valid_float():
					http_err.retry_after = ra.to_float()
			out = GSResult.failure(http_err)
		else:
			# Only 206 continues what is on disk; 200 is the whole body.
			var resumed := status == 206
			var joined := GSResult.success(0)

			if resume_target != "":
				if resumed:
					joined = GSPaths.append_file(
						dest_path, resume_target, range_start
					)
					if joined.ok:
						DirAccess.remove_absolute(resume_target)
					else:
						joined = joined.wrap(
							"joining the resumed range onto '%s'" % dest_path
						)
				else:
					# Whole resource: replace, or the prefix lands twice.
					GSLog.debug(
						CHANNEL,
						"server ignored Range; restarted from zero",
						{"url": _redact(url)}
					)
					joined = GSPaths.replace_file(dest_path, resume_target)

			if not joined.ok:
				out = joined
			else:
								# No flush: web `user://` sync is async and overlapping calls lose files; a partial
								# costs one re-download and GSCloudStore flushes per committed object. A 2xx with
								# no file on disk is a failure: HTTPRequest does not say whether its write landed.
				var written := GSPaths.file_size(dest_path)

				if not FileAccess.file_exists(dest_path):
					# Said once: parallel downloads each find the same thing.
					if _engine_writes_downloads:
						GSLog.warn(
							CHANNEL,
							"this platform's HTTP client does not write downloads to "
							+ "a file; fetching into memory from here on",
							{"status": status, "claimed_bytes": written}
						)

					_engine_writes_downloads = false
					out = GSResult.success({"retry_in_memory": true})
				else:
					out = GSResult.success({
						"status": status,
						"headers": _parse_headers(completed[2]),
						"size": written,
						"resumed": resumed,
					})

	_in_flight -= 1
	req.download_file = ""
	_release(req)

	# A failed attempt keeps nothing resumable; the next one re-requests the range.
	if resume_target != "" and FileAccess.file_exists(resume_target):
		DirAccess.remove_absolute(resume_target)

	if out.ok and (out.value as Dictionary).get("retry_in_memory", false):
		return await _download_in_memory(url, dest_path, range_start, headers, max_bytes)

	return out


## Whether [HTTPRequest] actually writes [code]download_file[/code]; demoted on the first success that leaves no file.
## Web starts demoted: the detecting download was the pack bundle, fetched twice on every join.
static var _engine_writes_downloads: bool = not OS.has_feature("web")


## [method download_to_file] for a platform whose HTTP client will not write a file: the body is held in memory and written through [GSPaths] (which flushes the web filesystem). Content objects are file-sized, so RAM is bounded.
func _download_in_memory(
	url: String,
	dest_path: String,
	range_start: int,
	headers: Dictionary,
	max_bytes: int = 0
) -> GSResult:
	var merged := headers.duplicate()

	if range_start > 0:
		merged["Range"] = "bytes=%d-" % range_start

	var res: GSResult
	if web_whole_body_fetch and GSWeb.can_fetch_bytes():
		res = await _request(HTTPClient.METHOD_GET, url, PackedByteArray(), merged, false, max_bytes, true)
	else:
		res = await _capped(max_bytes, HTTPClient.METHOD_GET, url, PackedByteArray(), merged, false)

	if not res.ok:
		return res

	var response: Dictionary = res.value
	var status := int(response.get("status", 0))
	var body: PackedByteArray = response.get("body", PackedByteArray())

	# 200 (Range ignored) REPLACES what is on disk; 206 continues it.
	var resumed := status == 206

	var written := (
		GSPaths.append_bytes(dest_path, body) if resumed and range_start > 0
		else GSPaths.write_bytes(dest_path, body)
	)

	if not written.ok:
		return written

	return GSResult.success({
		"status": status,
		"headers": response.get("headers", {}),
		"size": GSPaths.file_size(dest_path),
		"resumed": resumed,
	})


## Asks with a HEAD request whether a URL supports resuming: [code]{size, accepts_ranges, etag}[/code].
## On web false can mean the host does not expose the header through CORS.
func probe(url_or_path: String, headers: Dictionary = {}) -> GSResult:
	var res := await request(
		HTTPClient.METHOD_HEAD, url_or_path, PackedByteArray(), headers
	)
	if not res.ok:
		return res

	var response: Dictionary = res.value
	var h: Dictionary = response["headers"]

	return GSResult.success({
		"size": int(str(h.get("content-length", "-1"))),
		"accepts_ranges": str(h.get("accept-ranges", "")).to_lower() == "bytes",
		"etag": str(h.get("etag", "")),
		"content_type": str(h.get("content-type", "")),
	})


func describe() -> Dictionary:
	return {
		"base_url": base_url,
		"pool": _pool.size(),
		"in_flight": _in_flight,
		"timeout": timeout_sec,
		"retries": max_retries,
	}
