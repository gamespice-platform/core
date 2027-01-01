class_name GSTcpScreen
extends RefCounted

## The public TCP port of a plain WebSocket listener, answering a TLS ClientHello with a close instead of silence: a view of
## [code]GSSimTcpScreen[/code] (GameSpice Sim). A relay, not a peek: 'G' with a full Upgrade header goes to the inner port, "GET /"
## gets 426, a header over 4096 bytes (the engine's own limit) 431, anything else is closed.

const NATIVE := &"GSSimTcpScreen"

## The native screen, or null without GameSpice Sim's library; [method open] fails then.
var native: RefCounted = GSNativeHooks.make(NATIVE, "no TLS screen on the WebSocket port")

## Seconds a connection may stay silent before its first byte. Same default as the WebSocket handshake timeout, which governs it
## from there on.
var first_byte_timeout_sec: float = 5.0:
	set(value):
		first_byte_timeout_sec = value
		_set_native(&"first_byte_timeout_sec", value)

## Most connections at once, waiting or relayed. Bounds the sockets a flood can open.
var max_links: int = 256:
	set(value):
		max_links = value
		_set_native(&"max_links", value)

## Whether a connection from this machine is a reverse proxy whose X-Real-IP header names the real client. Off by default: a proxy
## that passes a client's own header on would let that client pick its address.
var trust_proxy_address: bool = false:
	set(value):
		trust_proxy_address = value
		_set_native(&"trust_proxy_address", value)

## Bytes held for one direction of one link before that side stops being read.
var max_buffered: int = 1 << 18:
	set(value):
		max_buffered = value
		_set_native(&"max_buffered", value)


func _init() -> void:
	_set_native(&"warn", GSLog.warn)
	_set_native(&"debug", GSLog.debug)


## Listens on the public [param port]. [param inner_port] is the loopback port the WebSocket server listens on.
func open(port: int, bind_address: String, inner_port: int) -> GSResult:
	if native == null:
		return GSResult.fail(GSError.CODE_UNSUPPORTED, "The TLS screen needs GameSpice Sim's library.")
	var bind := bind_address if bind_address != "" else "*"
	var err: int = native.call(&"open", port, bind, inner_port)
	if err != OK:
		return GSResult.failure(GSError.from_engine(err, "listening on TCP %s:%d" % [bind, port]))
	return GSResult.success(public_port())


func is_open() -> bool:
	return native != null and native.call(&"is_open")


func public_port() -> int:
	return native.get(&"public_port") if native != null else 0


func inner_port() -> int:
	return native.get(&"inner_port") if native != null else 0


## Sets the loopback port relayed connections go to. For a WebSocket server started after [method open], once the public port is held.
func set_inner_port(port: int) -> void:
	_set_native(&"inner_port", port)


## The real remote behind a relay's loopback port, or an empty dictionary.
func remote_for_inner_port(port: int) -> Dictionary:
	return native.call(&"remote_for_inner_port", port) if native != null else {}


func link_count() -> int:
	return native.call(&"link_count") if native != null else 0


func waiting_count() -> int:
	return native.call(&"waiting_count") if native != null else 0


# hot-script: rules runs while loading, connecting or on a web request. Per-tick work here: WRITE IT IN RUST.
func close() -> void:
	if native != null:
		native.call(&"close")


func describe() -> Dictionary:
	return native.call(&"describe") if native != null else {}


## The address a connection from [param host] with request header [param head] is known by. See [member trust_proxy_address].
func client_address(host: String, head: String) -> String:
	return native.call(&"client_address", host, head) if native != null else host


func _set_native(property: StringName, value: Variant) -> void:
	if native != null:
		native.set(property, value)
