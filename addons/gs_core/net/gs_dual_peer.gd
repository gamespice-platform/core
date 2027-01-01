class_name GSDualPeer
extends RefCounted

## A server peer that is two, WebSocket for browsers and ENet for native clients, presented to [SceneMultiplayer] as one: a view of
## [code]GSSimDualPeer[/code] (GameSpice Sim), whose [member peer] the engine calls for every packet with no script in the way.
## Colliding ids (random 31-bit) disconnect the later peer. Behind [member demux] or [member screen] [method get_peer_address] maps back.

const NATIVE := &"GSSimDualPeer"

enum Backend { NONE = 0, WEBSOCKET = 1, ENET = 2 }

const BACKEND_NAMES: Array[String] = ["", "websocket", "enet"]

## The [MultiplayerPeer] to give the engine: a [code]GSSimDualPeer[/code].
var peer: MultiplayerPeer = null
## The UDP demultiplexer in front of [member enet], or null when ENet binds its port directly.
var demux: GSUdpDemux = null
## The TCP screen in front of [member websocket], or null when WebSocket binds its port directly.
var screen: GSTcpScreen = null

## The WebSocket server peer, or null when it could not be created.
var websocket: MultiplayerPeer:
	get:
		return peer.get(&"websocket") if peer != null else null

## The ENet server peer, or null when ENet is unavailable here.
var enet: MultiplayerPeer:
	get:
		return peer.get(&"enet") if peer != null else null


## Joins two server peers, either of them null, into one. Null without GameSpice Sim's library.
# hot-script: rules runs while loading, connecting or on a web request. Per-tick work here: WRITE IT IN RUST.
static func join(
	p_websocket: MultiplayerPeer, p_enet: MultiplayerPeer, p_demux: GSUdpDemux, p_screen: GSTcpScreen = null
) -> GSDualPeer:
	var native := GSNativeHooks.make(NATIVE, "no server for browsers and native clients at once")
	if native == null:
		return null
	var out := GSDualPeer.new()
	out.peer = native as MultiplayerPeer
	out.demux = p_demux
	out.screen = p_screen
	native.set(&"warn", GSLog.warn)
	native.set(&"debug", GSLog.debug)
	native.call(
		&"setup", p_websocket, p_enet,
		p_demux.native if p_demux != null else null, p_screen.native if p_screen != null else null
	)
	return out


## Which backend a peer arrived on. [constant Backend.NONE] for an unknown id.
func backend_of(peer_id: int) -> int:
	return maxi(0, BACKEND_NAMES.find(backend_name(peer_id)))


## "websocket", "enet" or "".
func backend_name(peer_id: int) -> String:
	return peer.call(&"backend_name", peer_id)  # perf-lint: allow dynamic_call optional native class, a call per link event at most


## The remote address of a peer, whichever backend it is on.
func get_peer_address(peer_id: int) -> String:
	return peer.call(&"get_peer_address", peer_id)


## The remote port of a peer, whichever backend it is on.
func get_peer_port(peer_id: int) -> int:
	return peer.call(&"get_peer_port", peer_id)


func peer_counts() -> Dictionary:
	return peer.call(&"peer_counts")


func describe() -> Dictionary:
	return peer.call(&"describe")


func describe_lines() -> PackedStringArray:
	var counts := peer_counts()
	var lines := PackedStringArray()
	lines.append("websocket: %s, %d peer(s)" % ["on" if websocket != null else "off", counts["websocket"]])
	lines.append("enet: %s, %d peer(s)" % ["on" if enet != null else "off", counts["enet"]])
	if demux != null:
		var dm := demux.describe()
		lines.append(
			"udp %d shared: %d relay(s), %d in / %d out relayed, %d handled, %d dropped"
			% [dm["port"], dm["relays"], dm["relayed_in"], dm["relayed_out"], dm["handled"], dm["dropped"]]
		)
	if screen != null:
		var sc := screen.describe()
		lines.append(
			"tcp %d screened: %d link(s), %d relayed, %d refused (%d TLS, %d HTTP), %d timed out, %d over limit"
			% [sc["port"], sc["links"], sc["relayed"], sc["refused"], sc["refused_tls"], sc["refused_http"], sc["timed_out"], sc["over_limit"]]
		)
	return lines
