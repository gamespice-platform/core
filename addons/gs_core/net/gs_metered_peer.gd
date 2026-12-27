class_name GSMeteredPeer
extends RefCounted

## What a client's transport has carried: payload bytes and packets each way per channel, plus [method transport_stats]. A view of
## [code]GSSimMeteredPeer[/code] (GameSpice Sim), the [MultiplayerPeer] that [method wrap] puts around any other and that counts, queues
## and forgives a freeze with no script in a packet's way. Totals, never rates. A view made with [method new] holds numbers of its own.

const NATIVE := &"GSSimMeteredPeer"

## The native peer, or a Dictionary of the same names for a view of no peer.
var _m: Variant

## The peer underneath.
var inner: MultiplayerPeer:
	get:
		return _m.inner

var bytes_in: int:
	get:
		return _m.bytes_in
	set(value):
		_m.bytes_in = value

var bytes_out: int:
	get:
		return _m.bytes_out
	set(value):
		_m.bytes_out = value

var packets_in: int:
	get:
		return _m.packets_in
	set(value):
		_m.packets_in = value

var packets_out: int:
	get:
		return _m.packets_out
	set(value):
		_m.packets_out = value

## Indexed by channel number. Grown on demand, so a game that sends on channel 6 is counted
## rather than dropped; see [constant GSTransport.CHANNEL_COUNT] for the family's four.
var bytes_in_by_channel: PackedInt64Array:
	get:
		return _m.bytes_in_by_channel
	set(value):
		_m.bytes_in_by_channel = value

var bytes_out_by_channel: PackedInt64Array:
	get:
		return _m.bytes_out_by_channel
	set(value):
		_m.bytes_out_by_channel = value

## The largest packet received, in bytes. A packet near the transport's limit is a
## snapshot that is about to be split or refused.
var largest_in: int:
	get:
		return _m.largest_in
	set(value):
		_m.largest_in = value

## Round trip in milliseconds as the application measured it ([method note_rtt]); -1 is
## not measured yet. ENet measures its own continuously, and [method rtt] prefers it.
var rtt_ms: float:
	get:
		return _m.rtt_ms
	set(value):
		_m.rtt_ms = value

## How far apart the application's recent round trips are, in milliseconds: the mean
## absolute difference between consecutive samples, which is what a player feels as jitter.
var rtt_jitter_ms: float:
	get:
		return _m.rtt_jitter_ms
	set(value):
		_m.rtt_jitter_ms = value

## What the other end said about itself, as it said it (a server's frame rate, its tick).
## Opaque here: [method note_remote] stores and a reader interprets.
var remote: Dictionary:
	get:
		return _m.remote
	set(value):
		_m.remote = value

## When [member remote] last changed, in [method Time.get_ticks_msec].
var remote_at_ms: int:
	get:
		return _m.remote_at_ms
	set(value):
		_m.remote_at_ms = value

## When the transport last flushed after [method request_flush_stamp], in [method Time.get_ticks_usec]; 0 until then.
var flush_usec: int:
	get:
		return _m.flush_usec
	set(value):
		_m.flush_usec = value

## How long after this process's own freeze the transport's ordinary timeouts stay lifted, so the acknowledgements that
## waited can be read.
var stall_recovery_ms: int:
	get:
		return _m.stall_recovery_ms
	set(value):
		_m.stall_recovery_ms = value


func _init(native: Object = null) -> void:
	if native != null:
		_m = native
		return
	_m = {
		"inner": null,
		"bytes_in": 0,
		"bytes_out": 0,
		"packets_in": 0,
		"packets_out": 0,
		"bytes_in_by_channel": PackedInt64Array([0, 0, 0, 0]),
		"bytes_out_by_channel": PackedInt64Array([0, 0, 0, 0]),
		"largest_in": 0,
		"rtt_ms": -1.0,
		"rtt_jitter_ms": 0.0,
		"remote": {},
		"remote_at_ms": 0,
		"flush_usec": 0,
		"stall_recovery_ms": 10000,
	}


## [param peer] behind a meter. A peer that is already one is returned as it is, so a caller that wraps twice counts once.
## Without the library, [param peer] itself: the game plays and nothing is counted.
static func wrap(peer: MultiplayerPeer) -> MultiplayerPeer:
	if peer == null or peer.is_class(NATIVE):
		return peer
	var native := GSNativeHooks.make(NATIVE, "a client's traffic is not counted, and its own long freeze can drop the server")
	if native == null:
		return peer
	native.call(&"setup", peer)  # perf-lint: allow dynamic_call optional native class, a call per link event at most
	return native as MultiplayerPeer


## The numbers of [param peer], or null when it is not metered. For a reader that holds a [MultiplayerAPI] and must not
## assume. Two views of one peer read and write the same numbers.
static func of(peer: Object) -> GSMeteredPeer:
	return GSMeteredPeer.new(peer) if peer != null and peer.is_class(NATIVE) else null


## A round trip the application measured (a heartbeat echoed back).
func note_rtt(ms: float) -> void:
	if ms < 0.0:
		return
	if rtt_ms >= 0.0:
		# Smoothed the way TCP smooths its own variance (RFC 6298's 1/4), so one late
		# heartbeat moves the number without becoming it.
		rtt_jitter_ms = lerpf(rtt_jitter_ms, absf(ms - rtt_ms), 0.25)
	rtt_ms = ms


## Stamp the next transport poll (where queued packets really leave) into [member flush_usec]. A round trip timed from there excludes the frame a packet waits in the send queue.
func request_flush_stamp() -> void:
	if _m is Object:
		_m.request_flush_stamp()


## What the other end reported about itself. Replaces what was there.
func note_remote(info: Dictionary) -> void:
	remote = info.duplicate(true)
	remote_at_ms = Time.get_ticks_msec()


## "enet", "websocket", or the inner peer's class.
func transport_name() -> String:
	if inner == null:
		return ""
	var cls := inner.get_class()
	if cls.begins_with("ENet"):
		return "enet"
	if cls.begins_with("WebSocket"):
		return "websocket"
	return cls


## The round trip worth showing: the transport's own where it keeps one (ENet times every
## acknowledged packet), else the application's. -1 when neither has measured.
func rtt() -> float:
	var t := transport_stats()
	if float(t.get("rtt_ms", 0.0)) > 0.0:
		return float(t["rtt_ms"])
	return rtt_ms


## What the transport underneath really knows about the link. ENet: rtt_ms, rtt_var_ms, loss
## and throttle (0..1). WebSocket: [code]queued[/code], bytes accepted and not yet sent.
## Empty for anything else and for a server (a link per client).
func transport_stats() -> Dictionary:
	if inner == null or not inner.has_method(&"get_peer"):
		return {}
	var link: Object = inner.call(&"get_peer", 1)
	if link == null:
		return {}

	if link.has_method(&"get_statistic") and ClassDB.class_exists(&"ENetPacketPeer"):
		var c := func(n: StringName) -> int: return ClassDB.class_get_integer_constant(&"ENetPacketPeer", n)
		var scale := float(maxi(1, c.call(&"PACKET_LOSS_SCALE")))
		var throttle_scale := float(maxi(1, c.call(&"PACKET_THROTTLE_SCALE")))
		return {
			"rtt_ms": float(link.call(&"get_statistic", c.call(&"PEER_ROUND_TRIP_TIME"))),
			"rtt_var_ms": float(link.call(&"get_statistic", c.call(&"PEER_ROUND_TRIP_TIME_VARIANCE"))),
			"loss": clampf(float(link.call(&"get_statistic", c.call(&"PEER_PACKET_LOSS"))) / scale, 0.0, 1.0),
			"throttle": clampf(float(link.call(&"get_statistic", c.call(&"PEER_PACKET_THROTTLE"))) / throttle_scale, 0.0, 1.0),
		}

	if link.has_method(&"get_current_outbound_buffered_amount"):
		return {"queued": int(link.call(&"get_current_outbound_buffered_amount"))}

	return {}


## The inner peer's [code]get_peer[/code], so code that reads ENet's per-peer statistics by
## duck typing (a game measuring its own clock lead) keeps working behind the meter.
func get_peer(id: int) -> Object:
	if inner != null and inner.has_method(&"get_peer"):
		return inner.call(&"get_peer", id)
	return null


func reset() -> void:
	bytes_in = 0
	bytes_out = 0
	packets_in = 0
	packets_out = 0
	bytes_in_by_channel = PackedInt64Array([0, 0, 0, 0])
	bytes_out_by_channel = PackedInt64Array([0, 0, 0, 0])
	largest_in = 0


func describe() -> Dictionary:
	var d := {
		"transport": transport_name(),
		"bytes_in": bytes_in,
		"bytes_out": bytes_out,
		"packets_in": packets_in,
		"packets_out": packets_out,
		"bytes_in_by_channel": Array(bytes_in_by_channel),
		"bytes_out_by_channel": Array(bytes_out_by_channel),
		"largest_in": largest_in,
		"rtt_ms": rtt(),
		"rtt_jitter_ms": rtt_jitter_ms,
	}
	d.merge(transport_stats())
	if not remote.is_empty():
		d["remote"] = remote
	return d


func describe_lines() -> PackedStringArray:
	var lines := PackedStringArray()
	lines.append("transport %s" % transport_name())
	lines.append("in  %s in %d packets" % [GSPaths.format_bytes(bytes_in), packets_in])
	lines.append("out %s in %d packets" % [GSPaths.format_bytes(bytes_out), packets_out])
	for ch in maxi(bytes_in_by_channel.size(), bytes_out_by_channel.size()):
		lines.append("  channel %d: %s in, %s out" % [
			ch, GSPaths.format_bytes(_at(bytes_in_by_channel, ch)), GSPaths.format_bytes(_at(bytes_out_by_channel, ch)),
		])
	var r := rtt()
	lines.append("rtt %s" % ("%.0f ms" % r if r >= 0.0 else "not measured"))
	var t := transport_stats()
	for k in t:
		lines.append("%s %s" % [k, str(t[k])])
	return lines


static func _at(a: PackedInt64Array, i: int) -> int:
	return a[i] if i < a.size() else 0
