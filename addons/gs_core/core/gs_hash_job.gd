class_name GSHashJob
extends GSJob

## Hashes a file in chunks so a multi-gigabyte verify does not drop frames: on a worker thread,
## or sliced against the frame budget on single-threaded web. Result: lowercase hex SHA-256.

## Chunks read per [method _step]. One 256 KiB read per step keeps a slice at
## roughly a third of a millisecond on desktop.
const CHUNKS_PER_STEP := 1

var path: String
var expected: String

var _file: FileAccess = null
var _ctx: HashingContext = null
var _total: int = 0
var _read: int = 0


## [param p_expected] is optional; when given a mismatch is a [constant GSError.CODE_INTEGRITY]
## failure, so no call site can forget to compare.
func _init(p_path: String, p_expected: String = "") -> void:
	path = p_path
	expected = p_expected.to_lower()
	name = "hash %s" % path.get_file()


func _setup() -> void:
	if not FileAccess.file_exists(path):
		_finish(GSResult.fail(GSError.CODE_IO, "File not found.", path))
		return

	_file = FileAccess.open(path, FileAccess.READ)
	if _file == null:
		_finish(GSResult.failure(
			GSError.from_engine(
				FileAccess.get_open_error(), "opening '%s'" % path
			)
		))
		return

	if not _file.is_open():
		_finish(GSResult.fail(
			GSError.CODE_IO, "The file closed as it was opened.", path
		))
		return

	_total = _file.get_length()

	_ctx = HashingContext.new()
	var err := _ctx.start(HashingContext.HASH_SHA256)
	if err != OK:
		_finish(GSResult.failure(
			GSError.from_engine(err, "starting SHA-256")
		))


func _step() -> bool:
	if _file == null or _ctx == null:
		return false

	for _i in range(CHUNKS_PER_STEP):
				# Never `eof_reached()`: the one FileAccess call the engine does not null-check, so on a
				# closed file the process dies with signal 11. An empty read is the end just as well.
		if not _file.is_open():
			_finish(GSResult.fail(
				GSError.CODE_IO,
				"The file was closed while it was being hashed.",
				path
			))
			return false

		var chunk := _file.get_buffer(GSHash.CHUNK_SIZE)
		if chunk.is_empty():
			return _complete()

		_ctx.update(chunk)
		_read += chunk.size()

	return true


func _complete() -> bool:
	var digest := _ctx.finish().hex_encode()

	if expected != "" and not GSHash.constant_time_equal_hex(digest, expected):
		_finish(GSResult.fail(
			GSError.CODE_INTEGRITY,
			"Content does not match its expected hash.",
			"%s: expected %s, got %s" % [
				path.get_file(), expected.substr(0, 16), digest.substr(0, 16)
			]
		))
		return false

	_finish(GSResult.success(digest))
	return false


func _progress() -> float:
	if _total <= 0:
		return -1.0
	return clampf(float(_read) / float(_total), 0.0, 1.0)


func _teardown() -> void:  # hot-script: rules not on a traced tick path (events, setup or a script override). Per-tick work here: WRITE IT IN RUST.
	if _file != null:
		_file.close()
		_file = null
	_ctx = null
