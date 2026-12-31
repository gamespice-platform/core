class_name GSUdpDemux
extends GSSimUdpDemuxHost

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


## Whether [param data] is a datagram of a client that has no ENet peer id yet.
static func is_enet_connect(data: PackedByteArray) -> bool:
	return ClassDB.class_exists(NATIVE) and ClassDB.class_call_static(NATIVE, &"is_enet_connect", data)
