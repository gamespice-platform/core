class_name GSResult
extends RefCounted

## The return type of every fallible operation in the gs-* family. Not null (loses the
## reason) or an Array pair (loses types); reading [member value] on a failure pushes an error.
## [code]if not res.ok: GSLog.warn("store", res.error); return[/code]

var ok: bool = false
var error: GSError = null

var _value: Variant = null


static func success(p_value: Variant = null) -> GSResult:
	var r := GSResult.new()
	r.ok = true
	r._value = p_value
	return r


# hot-script: rules runs at load, on an event or for tools. Per-tick work here: WRITE IT IN RUST.
static func failure(p_error: GSError) -> GSResult:
	var r := GSResult.new()
	r.ok = false
	r.error = p_error
	return r


## Shorthand for [code]failure(GSError.make(code, message, detail))[/code].
# hot-script: rules runs at setup or on an event: config, files, results and logs. Per-tick work here: WRITE IT IN RUST.
static func fail(
	code: String,
	message: String,
	detail: String = ""
) -> GSResult:
	return GSResult.failure(GSError.make(code, message, detail))


## The success payload. Reading it on a failed result is a programming error (the [member ok]
## check was skipped): it complains and returns null so any crash is at the real call site.
var value: Variant:
	get:
		if not ok:
			push_error(
				"GSResult.value read on a failed result: %s"
				% (str(error) if error != null else "<no error>")
			)
		return _value
	set(_v):
		push_error("GSResult.value is read-only; build a new result instead.")


## The payload, or [param default] when this result failed.
func value_or(default: Variant) -> Variant:
	return _value if ok else default


## The failure code, or [code]""[/code] on success. Safe to call either way.
# hot-script: rules runs at load, on an event or for tools. Per-tick work here: WRITE IT IN RUST.
func code() -> String:
	return "" if ok or error == null else error.code


# hot-script: rules runs at load, on an event or for tools. Per-tick work here: WRITE IT IN RUST.
func is_retryable() -> bool:
	return (not ok) and error != null and error.is_retryable()


## Re-wraps a failure with a new message, keeping the original as detail.
# hot-script: rules runs at load, on an event or for tools. Per-tick work here: WRITE IT IN RUST.
func wrap(message: String) -> GSResult:
	if ok:
		return self

	var e := GSError.make(
		error.code if error != null else GSError.CODE_INTERNAL,
		message,
		str(error) if error != null else ""
	)
	if error != null:
		e.retry_after = error.retry_after
		e.http_status = error.http_status
		e.context = error.context
	return GSResult.failure(e)


func _to_string() -> String:
	return "GSResult(ok)" if ok else "GSResult(%s)" % str(error)
