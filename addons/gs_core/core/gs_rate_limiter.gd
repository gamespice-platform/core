class_name GSRateLimiter
extends RefCounted

## Token-bucket rate limiting keyed by whatever you limit: bursts are allowed without 3x the rate across a window edge.
## [code]var chat := GSRateLimiter.new(3.0, 5.0)[/code] (3/sec sustained, burst of 5), then [code]chat.allow(peer_id)[/code].

## Refill rate, tokens per second.
var rate: float = 1.0

## Bucket capacity — the largest burst permitted from cold.
var burst: float = 1.0

## Buckets are dropped once idle for this long, so a server that has seen 50,000
## peers over a week is not still tracking all of them.
var idle_eviction_sec: float = 300.0

## key -> [tokens, last_seen_ticks_ms]
var _buckets: Dictionary = {}

## Least time between sweeps of idle buckets, in milliseconds; [method allow] sweeps while something is being checked.
var sweep_interval_ms: int = 30_000

var _last_sweep_ms: int = 0


func _init(p_rate: float = 1.0, p_burst: float = 1.0) -> void:
	rate = maxf(0.0001, p_rate)
	burst = maxf(1.0, p_burst)


## Consumes a token for [param key]; false means refuse. [param cost] charges expensive
## operations (an RCON attempt, a backbone round trip) more than a chat line.
func allow(key: Variant, cost: float = 1.0) -> bool:
	return GSSimRateLimit.allow(self, key, cost)


## Whether a call would be allowed, without consuming anything.
func peek(key: Variant, cost: float = 1.0) -> bool:
	if not _buckets.has(key):
		return burst >= cost

	var entry: Array = _buckets[key]
	var elapsed := float(Time.get_ticks_msec() - int(entry[1])) / 1000.0
	return minf(burst, float(entry[0]) + elapsed * rate) >= cost


## Seconds until [param cost] tokens are available, 0 when allowed now; feeds retry_after.
func retry_after(key: Variant, cost: float = 1.0) -> float:
	if not _buckets.has(key):
		return 0.0 if burst >= cost else (cost - burst) / rate

	var entry: Array = _buckets[key]
	var elapsed := float(Time.get_ticks_msec() - int(entry[1])) / 1000.0
	var tokens := minf(burst, float(entry[0]) + elapsed * rate)

	if tokens >= cost:
		return 0.0
	return (cost - tokens) / rate


## Forgets a key, restoring its full burst. Call on successful authentication so the
## failure budget does not also throttle legitimate use.
func reset(key: Variant) -> void:
	_buckets.erase(key)


func clear() -> void:
	_buckets.clear()


func tracked_count() -> int:
	return _buckets.size()


## Whether [param key] still has a bucket (one that has refilled and gone idle is dropped).
func is_tracked(key: Variant) -> bool:
	return _buckets.has(key)


func describe() -> Dictionary:
	return {
		"rate": rate,
		"burst": burst,
		"tracked": _buckets.size(),
	}
