class_name GSUdpDemux
extends RefCounted

## One public UDP port shared by ENet and connectionless protocols (A2S, DQP): a view of [code]GSSimUdpDemux[/code] (GameSpice Sim).
## Handlers are asked first (FF FF FF FF); the rest goes to an ENet host on loopback via one relay socket per client, and only a
## datagram with ENet's "not yet connected" peer id opens one. [method remote_for_relay_port] maps back for bans and logs.

const NATIVE := &"GSSimUdpDemux"

## The native demux, or null without GameSpice Sim's library; [method open] fails then.
var native: RefCounted = GSNativeHooks.make(NATIVE, "no shared UDP port")

## Most relays allowed at once. Bounds the sockets a flood can open.
var max_relays: int = 128:
	set(value):
		max_relays = value
		if native != null:
			native.set(&"max_relays", value)


func _init() -> void:
	if native != null:
		native.set(&"warn", GSLog.warn)
		native.set(&"debug", GSLog.debug)


## Binds the public port. [param enet_port] is the loopback port the ENet host listens on.
func open(port: int, bind_address: String, enet_port: int) -> GSResult:
	if native == null:
		return GSResult.fail(GSError.CODE_UNSUPPORTED, "Sharing a UDP port needs GameSpice Sim's library.")
	var err: int = native.call(&"open", port, bind_address if bind_address != "" else "*", enet_port)
	if err != OK:
		return GSResult.failure(GSError.from_engine(err, "binding UDP port %d" % port))
	return GSResult.success(port)


func is_open() -> bool:
	return native != null and native.call(&"is_open")  # perf-lint: allow dynamic_call optional native class, a call per link event at most


func public_port() -> int:
	return native.call(&"public_port") if native != null else 0  # perf-lint: allow dynamic_call optional native class, a call per link event at most


## Registers a connectionless protocol on this port: [code]claim(data: PackedByteArray) -> bool[/code] and
## [code]handle(data, ip, port) -> Array[PackedByteArray][/code] (the replies).
func add_handler(claim: Callable, handle: Callable) -> void:
	if native != null:
		native.call(&"add_handler", claim, handle)


func remove_handler(handle: Callable) -> void:
	if native != null:
		native.call(&"remove_handler", handle)  # perf-lint: allow dynamic_call optional native class, a call per link event at most


## The real remote behind a relay's loopback port, or an empty dictionary.
func remote_for_relay_port(relay_port: int) -> Dictionary:
	return native.call(&"remote_for_relay_port", relay_port) if native != null else {}


## Closes the relay standing for a loopback port (its ENet peer has gone).
func release_relay_port(relay_port: int) -> void:
	if native != null:
		native.call(&"release_relay_port", relay_port)  # perf-lint: allow dynamic_call optional native class, a call per link event at most


func relay_count() -> int:
	return native.call(&"relay_count") if native != null else 0  # perf-lint: allow dynamic_call optional native class, a call per link event at most


func close() -> void:
	if native != null:
		native.call(&"close")  # perf-lint: allow dynamic_call optional native class, a call per link event at most


func describe() -> Dictionary:
	return native.call(&"describe") if native != null else {}


## Whether [param data] is a datagram of a client that has no ENet peer id yet.
static func is_enet_connect(data: PackedByteArray) -> bool:
	return ClassDB.class_exists(NATIVE) and ClassDB.class_call_static(NATIVE, &"is_enet_connect", data)
