class_name GSHttpServer
extends GSSimHttpServer

## A small HTTP/1.1 server on [TCPServer] for admin pages and JSON endpoints; the host calls [method poll] every frame.
## Desktop and dedicated server only ([method GSPlatform.can_listen]); one request per connection, no keep-alive, chunking or pipelining, handlers synchronous.
## Strict: a malformed request gets 400, 408, 413, 414, 431, 501 or 505 and never reaches a route.

const CHANNEL := "http_server"
const LOOPBACK := "127.0.0.1"

## Largest request line plus headers.
var max_head_bytes := 8192
var max_request_line := 2048
var max_headers := 64
var max_body_bytes := 1048576
## Seconds from accept to a complete request, and again from response start to the last byte sent.
var read_timeout_sec := 10.0
var write_timeout_sec := 10.0
var max_connections := 64
## Largest file [method serve_dir] will send.
var max_static_bytes := 16777216

var requests := 0
var rejected := 0

var _conn_script: Script = Conn
var _request_script: Script = GSHttpRequest
var _response_script: Script = GSHttpResponse
var _log_script: Script = GSLog
var _server: TCPServer
var _tls_options: TLSOptions
var _conns: Array[Conn] = []
var _routes: Dictionary = {}
var _prefixes: Array[Dictionary] = []
var _bind := ""


class Conn:
	extends RefCounted
	var tcp: StreamPeerTCP
	var tls: StreamPeerTLS
	var stream: StreamPeer
	var buf := PackedByteArray()
	var scanned := 0
	var head: Dictionary = {}
	var head_end := -1
	var need := 0
	var out := PackedByteArray()
	var sent := 0
	var writing := false
	var head_only := false
	var started_msec := 0
	var write_started_msec := 0
	var remote := ""


## Binds and listens. Empty [param cert_path] and [param key_path] mean plain HTTP; give both for TLS.
## Paths only: key material is read from the files here and never from environment or argv.
func start(port: int, bind_address: String = LOOPBACK, cert_path: String = "", key_path: String = "") -> GSResult:
	if not GSPlatform.can_listen():
		return GSResult.fail(GSError.CODE_UNSUPPORTED, "an HTTP server cannot listen on this platform")
	if _server != null:
		return GSResult.fail(GSError.CODE_STATE, "already listening")
	if cert_path.is_empty() != key_path.is_empty():
		return GSResult.fail(GSError.CODE_INVALID, "TLS needs both a certificate path and a key path")
	_tls_options = null
	if not cert_path.is_empty():
		if not FileAccess.file_exists(cert_path) or not FileAccess.file_exists(key_path):
			return GSResult.fail(GSError.CODE_IO, "TLS certificate or key file missing", "%s, %s" % [cert_path, key_path])
		var cert := X509Certificate.new()
		if cert.load(cert_path) != OK:
			return GSResult.fail(GSError.CODE_IO, "cannot read TLS certificate", cert_path)
		var key := CryptoKey.new()
		if key.load(key_path) != OK:
			return GSResult.fail(GSError.CODE_IO, "cannot read TLS key", key_path)
		_tls_options = TLSOptions.server(key, cert)
	var srv := TCPServer.new()
	var err := srv.listen(port, bind_address)
	if err != OK:
		return GSResult.failure(GSError.from_engine(err, "listen %s:%d" % [bind_address, port]))
	_server = srv
	_bind = bind_address
	if _tls_options == null and not is_loopback(bind_address):
		GSLog.warn(CHANNEL, "plain HTTP on a non-loopback address; put TLS in front", {"bind": bind_address})
	GSLog.info(CHANNEL, "listening", {"bind": bind_address, "port": srv.get_local_port(), "tls": _tls_options != null})
	return GSResult.success(srv.get_local_port())


## Applies a config dictionary: bind, port, tls_mode ("native" uses cert and key paths), cert, key.
func start_from_config(cfg: Dictionary) -> GSResult:
	var native := str(cfg.get("tls_mode", "proxy")) == "native"
	return start(int(cfg.get("port", 8080)), str(cfg.get("bind", LOOPBACK)),
		str(cfg.get("cert", "")) if native else "", str(cfg.get("key", "")) if native else "")


# hot-script: rules runs while loading, connecting or on a web request. Per-tick work here: WRITE IT IN RUST.
func stop() -> void:
	for c in _conns:
		_close(c)
	_conns.clear()
	if _server != null:
		_server.stop()
		GSLog.info(CHANNEL, "stopped", {"requests": requests, "rejected": rejected})
	_server = null


func is_listening() -> bool:
	return _server != null and _server.is_listening()


func port() -> int:
	return _server.get_local_port() if _server != null else 0


## Registers an exact route. [param handler] is Callable(GSHttpRequest) -> GSHttpResponse. HEAD uses the GET route.
func route(method: String, path: String, handler: Callable) -> void:
	_routes["%s %s" % [method.to_upper(), path]] = handler


## Registers a handler for every path under [param prefix] (matched on whole segments; the remainder is request.rest).
func route_prefix(method: String, prefix: String, handler: Callable) -> void:
	_prefixes.append({"method": method.to_upper(), "prefix": prefix.rstrip("/"), "handler": handler})


## Serves files from [param dir] (res:// or user://) under [param url_prefix]. Traversal and dotfiles are refused.
func serve_dir(url_prefix: String, dir: String, index: String = "index.html") -> void:
	# A weak reference: a lambda capturing self would keep the server alive through its own route table.
	var me := weakref(self)
	route_prefix("GET", url_prefix, func(req: GSHttpRequest) -> GSHttpResponse:
		var srv := me.get_ref() as GSHttpServer
		return GSHttpServer.static_response(dir, req.rest, index, srv.max_static_bytes if srv != null else 16777216))


## The file response for [param rel] under [param dir]: 403 for any traversal, 404 for missing, hidden or a directory without index.
static func static_response(dir: String, rel: String, index: String = "index.html", max_bytes: int = 16777216) -> GSHttpResponse:
	if rel.contains("\\") or rel.contains(":"):
		return GSHttpResponse.error(403)
	var parts: PackedStringArray = []
	for seg in rel.split("/"):
		if seg == "..":
			return GSHttpResponse.error(403)
		if seg == "" or seg == ".":
			continue
		if seg.begins_with("."):
			return GSHttpResponse.error(404)
		parts.append(seg)
	var path := dir.rstrip("/")
	if not parts.is_empty():
		path += "/" + "/".join(parts)
	if DirAccess.dir_exists_absolute(path):
		path += "/" + index
	if not FileAccess.file_exists(path):
		return GSHttpResponse.error(404)
	var f := FileAccess.open(path, FileAccess.READ)
	if f == null:
		return GSHttpResponse.error(404)
	if f.get_length() > max_bytes:
		return GSHttpResponse.error(403, "file too large")
	return GSHttpResponse.make(200, f.get_buffer(f.get_length()), content_type_for(path))


static func content_type_for(path: String) -> String:
	match path.get_extension().to_lower():
		"html", "htm": return "text/html; charset=utf-8"
		"css": return "text/css; charset=utf-8"
		"js", "mjs": return "text/javascript; charset=utf-8"
		"json": return "application/json; charset=utf-8"
		"txt", "md": return "text/plain; charset=utf-8"
		"svg": return "image/svg+xml"
		"png": return "image/png"
		"jpg", "jpeg": return "image/jpeg"
		"webp": return "image/webp"
		"ico": return "image/x-icon"
		"wasm": return "application/wasm"
	return "application/octet-stream"


## Reads a one-line secret (token) from a file; the only way a secret should reach the server's host.
static func read_secret_file(path: String) -> GSResult:
	if not FileAccess.file_exists(path):
		return GSResult.fail(GSError.CODE_IO, "secret file missing", path)
	var text := FileAccess.get_file_as_string(path).strip_edges()
	if text.is_empty():
		return GSResult.fail(GSError.CODE_INVALID, "secret file is empty", path)
	return GSResult.success(text)


static func is_loopback(address: String) -> bool:
	return address == "127.0.0.1" or address == "::1" or address == "localhost" or address.begins_with("127.")


func describe() -> Dictionary:
	return {
		"listening": is_listening(), "bind": _bind, "port": port(), "tls": _tls_options != null,
		"connections": _conns.size(), "requests": requests, "rejected": rejected,
		"routes": _routes.size() + _prefixes.size(),
		"limits": {"head": max_head_bytes, "body": max_body_bytes, "read_sec": read_timeout_sec, "connections": max_connections},
	}


func describe_lines() -> PackedStringArray:
	var d := describe()
	return PackedStringArray(["http server %s:%d tls=%s connections=%d requests=%d rejected=%d" % [
		d["bind"], d["port"], d["tls"], d["connections"], d["requests"], d["rejected"]]])
