class_name GSPaths
extends RefCounted

## Filesystem helpers with the cross-platform sharp edges handled.
## Web needs an explicit flush (every write helper syncs); server-supplied paths are attacker-controlled ([method safe_relative]);
## and [code]user://[/code] is not a disk path on mobile or web, so never hand it to an OS call.

# Failures return a GSResult: the caller knows whether a missing file matters (bindings: normal; ban list: not).
# The one thing logged here is a write that did not land whole, which is data loss whoever the caller is.
const CHANNEL := "gs.paths"

## Test seam, -1 off: [method write_bytes] stores only this many bytes, as a full disk does, to prove the old file survives.
static var _fault_short_write := -1

## Path segments that are never legal in content-supplied relative paths, on any
## platform. Checked case-insensitively without extension because Windows
## resolves [code]NUL.txt[/code] to the device too.
const WINDOWS_RESERVED: Array[String] = [
	"CON", "PRN", "AUX", "NUL",
	"COM1", "COM2", "COM3", "COM4", "COM5", "COM6", "COM7", "COM8", "COM9",
	"LPT1", "LPT2", "LPT3", "LPT4", "LPT5", "LPT6", "LPT7", "LPT8", "LPT9",
]

## Characters no platform in the target set accepts in a filename.
const ILLEGAL_CHARS := "\\:*?\"<>|"



## Validates a relative path from an untrusted source and returns it normalised.
## Fails rather than guess: rewriting [code]../../etc/passwd[/code] would write an attacker's file somewhere valid.
## Refused: absolute, [code]..[/code], drive letters, control chars, reserved device names, trailing dots or spaces, over-length.
# hot-script: rules runs at load, on an event or for tools. Per-tick work here: WRITE IT IN RUST.
static func safe_relative(path: String, max_length: int = 1024) -> GSResult:
	if path.is_empty():
		return GSResult.fail(GSError.CODE_INVALID, "Empty path.")

	if path.length() > max_length:
		return GSResult.fail(
			GSError.CODE_INVALID,
			"Path is too long.",
			"%d > %d" % [path.length(), max_length]
		)

	# Backslashes are normalised first so a Windows-style traversal cannot slip
	# past the ".." check below.
	var p := path.replace("\\", "/")

	if p.begins_with("/"):
		return GSResult.fail(
			GSError.CODE_INVALID, "Path must be relative.", path
		)

	# A Godot scheme or a Windows drive letter both mean "not relative".
	if p.contains("://") or (p.length() >= 2 and p[1] == ":"):
		return GSResult.fail(
			GSError.CODE_INVALID, "Path must be relative.", path
		)

	for i in range(p.length()):
		var c := p.unicode_at(i)
		if c < 32 or c == 127:
			return GSResult.fail(
				GSError.CODE_INVALID,
				"Path contains a control character.",
				path
			)

	var out := PackedStringArray()
	for seg in p.split("/", false):
		if seg == ".":
			continue
		var bad := _check_segment(seg, path)
		if not bad.ok:
			return bad
		out.append(seg)

	if out.is_empty():
		return GSResult.fail(
			GSError.CODE_INVALID, "Path resolves to nothing.", path
		)

	return GSResult.success("/".join(out))


## One path segment against traversal, illegal characters, Windows drop rules and reserved names.
# hot-script: rules runs at load, on an event or for tools. Per-tick work here: WRITE IT IN RUST.
static func _check_segment(seg: String, path: String) -> GSResult:
	if seg == "..":
		return GSResult.fail(GSError.CODE_INVALID, "Path traversal is not allowed.", path)

	for ch in ILLEGAL_CHARS:
		if seg.contains(ch):
			return GSResult.fail(
				GSError.CODE_INVALID, "Path contains an illegal character '%s'." % ch, path
			)

	# Windows drops trailing dots and spaces, so "a." and "a" would collide.
	if seg.ends_with(".") or seg.ends_with(" ") or seg.begins_with(" "):
		return GSResult.fail(
			GSError.CODE_INVALID,
			"Path segment has leading or trailing whitespace or a trailing dot.",
			path
		)

	var stem := seg.get_basename().to_upper()
	if WINDOWS_RESERVED.has(stem):
		return GSResult.fail(
			GSError.CODE_INVALID, "Path uses the reserved device name '%s'." % stem, path
		)
	return GSResult.success(seg)


## Rewrites a string so it is safe as a single filename component.
## Unlike [method safe_relative] this mangles its input (a label, not a path); never use it on a path.
# hot-script: rules runs at load, on an event or for tools. Per-tick work here: WRITE IT IN RUST.
static func slugify(s: String, max_length: int = 64) -> String:
	var out := ""
	for i in range(s.length()):
		var c := s[i]
		if c.is_valid_identifier() or c.is_valid_int() or c == "-" or c == "_":
			out += c.to_lower()
		elif c == " " or c == "." or c == "/":
			out += "_"
		# Everything else is dropped rather than substituted: a name that is
		# all punctuation should come out empty and be rejected, not become
		# a row of underscores that collides with every other such name.

	while out.contains("__"):
		out = out.replace("__", "_")
	out = out.trim_prefix("_").trim_suffix("_")

	if out.length() > max_length:
		out = out.substr(0, max_length)

	return out



## Creates a directory and every missing parent.
# hot-script: rules runs once at load or setup: file IO on load, save and download. Per-tick work here: WRITE IT IN RUST.
static func ensure_dir(path: String) -> GSResult:
	if DirAccess.dir_exists_absolute(path):
		return GSResult.success(path)

	var err := DirAccess.make_dir_recursive_absolute(path)
	if err != OK:
		return GSResult.failure(
			GSError.from_engine(err, "creating directory '%s'" % path)
		)

	return GSResult.success(path)


## Creates the parent directory of a file path.
# hot-script: rules runs once at load or setup: file IO on load, save and download. Per-tick work here: WRITE IT IN RUST.
static func ensure_parent_dir(file_path: String) -> GSResult:
	return ensure_dir(file_path.get_base_dir())


## Removes a directory and everything under it, depth-first.
## Reports the first failure but keeps going, so one locked file does not leave a cache behind.
static func remove_tree(path: String) -> GSResult:
	if not DirAccess.dir_exists_absolute(path):
		return GSResult.success(0)

	var removed := 0
	var first_error: GSError = null

	var dir := DirAccess.open(path)
	if dir == null:
		return GSResult.failure(
			GSError.from_engine(
				DirAccess.get_open_error(), "opening '%s'" % path
			)
		)

	dir.list_dir_begin()
	var name := dir.get_next()
	while name != "":
		var child := path.path_join(name)
		if dir.current_is_dir():
			var sub := remove_tree(child)
			if sub.ok:
				removed += int(sub.value_or(0))
			elif first_error == null:
				first_error = sub.error
		else:
			var err := DirAccess.remove_absolute(child)
			if err == OK:
				removed += 1
			elif first_error == null:
				first_error = GSError.from_engine(err, "removing '%s'" % child)
		name = dir.get_next()
	dir.list_dir_end()

	var err2 := DirAccess.remove_absolute(path)
	if err2 != OK and first_error == null:
		first_error = GSError.from_engine(err2, "removing '%s'" % path)

	GSWeb.sync_filesystem()

	if first_error != null:
		return GSResult.failure(first_error)
	return GSResult.success(removed)


## Every file under [param path], as paths relative to it.
static func list_files_recursive(
	path: String,
	prefix: String = ""
) -> PackedStringArray:
	var out := PackedStringArray()

	var dir := DirAccess.open(path)
	if dir == null:
		return out

	dir.list_dir_begin()
	var name := dir.get_next()
	while name != "":
		var rel := name if prefix == "" else prefix + "/" + name
		if dir.current_is_dir():
			out.append_array(
				list_files_recursive(path.path_join(name), rel)
			)
		else:
			out.append(rel)
		name = dir.get_next()
	dir.list_dir_end()

	return out



# hot-script: rules runs once at load or setup: file IO on load, save and download. Per-tick work here: WRITE IT IN RUST.
static func read_bytes(path: String) -> GSResult:
	if not FileAccess.file_exists(path):
		return GSResult.fail(
			GSError.CODE_IO, "File not found.", path
		)

	var f := FileAccess.open(path, FileAccess.READ)
	if f == null:
		return GSResult.failure(
			GSError.from_engine(
				FileAccess.get_open_error(), "opening '%s'" % path
			)
		)

	var bytes := f.get_buffer(f.get_length())
	f.close()
	return GSResult.success(bytes)


# hot-script: rules runs once at load or setup: file IO on load, save and download. Per-tick work here: WRITE IT IN RUST.
static func read_text(path: String) -> GSResult:
	var res := read_bytes(path)
	if not res.ok:
		return res
	var bytes: PackedByteArray = res.value
	return GSResult.success(bytes.get_string_from_utf8())


# hot-script: rules runs once at load or setup: file IO on load, save and download. Per-tick work here: WRITE IT IN RUST.
static func read_json(path: String) -> GSResult:
	var res := read_text(path)
	if not res.ok:
		return res

	var text: String = res.value
	var json := JSON.new()
	var err := json.parse(text)
	if err != OK:
		return GSResult.fail(
			GSError.CODE_PARSE,
			"Malformed JSON in '%s'." % path,
			"line %d: %s" % [json.get_error_line(), json.get_error_message()]
		)

	return GSResult.success(json.data)


## Appends bytes to a file, creating it if absent.
## For a resumed download: WRITE would truncate the head already on disk. No [param atomic]: the file is hash-verified before use.
static func append_bytes(path: String, bytes: PackedByteArray) -> GSResult:
	var parent := ensure_parent_dir(path)
	if not parent.ok:
		return parent

	var existing := file_size(path)
	var f := FileAccess.open(
		path, FileAccess.READ_WRITE if existing >= 0 else FileAccess.WRITE
	)

	if f == null:
		return GSResult.failure(GSError.from_engine(
			FileAccess.get_open_error(), "opening '%s' to append to" % path
		))

	f.seek_end()
	f.store_buffer(bytes)
	f.close()

	GSWeb.sync_filesystem()

	return GSResult.success(file_size(path))


## Writes bytes, creating parents and flushing the web filesystem. [param atomic] writes a sibling temporary and renames it over the target: a crash or a reader sees the old file or the new one, never half.
## The temporary is per process and thread ([method atomic_temp_path]): a shared [code].tmp[/code] let a second writer truncate the file the first had just renamed in.
## A short or failed write (a full disk wrote PH's progress file as 0 bytes) is logged as an error, its temporary removed and the old file left as it was.
static func write_bytes(  # hot-script: rules runs once at load or setup: file IO on load, save and download. Per-tick work here: WRITE IT IN RUST.
	path: String,
	bytes: PackedByteArray,
	atomic: bool = true
) -> GSResult:
	var parent := ensure_parent_dir(path)
	if not parent.ok:
		return parent

	var target := atomic_temp_path(path) if atomic else path

	var f := FileAccess.open(target, FileAccess.WRITE)
	if f == null:
		return GSResult.failure(
			GSError.from_engine(
				FileAccess.get_open_error(), "opening '%s' for write" % target
			)
		)

	var data := bytes
	if _fault_short_write >= 0 and _fault_short_write < bytes.size():
		data = bytes.slice(0, _fault_short_write)
	var stored := f.store_buffer(data)
	var write_err := f.get_error()
	if stored and write_err == OK:
		f.flush()
		write_err = f.get_error()
	f.close()

	# The length on disk is the check that counts: a full disk can fail inside close() with no error reported.
	var written := file_size(target)
	if not stored or write_err != OK or written != bytes.size():
		return _short_write(path, target, atomic, bytes.size(), written, write_err)

	if atomic:
		var dir := DirAccess.open(path.get_base_dir())
		if dir == null:
			var _dropped := DirAccess.remove_absolute(target)
			return GSResult.failure(
				GSError.from_engine(
					DirAccess.get_open_error(),
					"opening '%s'" % path.get_base_dir()
				)
			)
		# Renamed straight over the target: there is never a moment with no file, which a reader took
		# for a fresh player. Only where rename() will not replace is the target cleared and the rename retried.
		var err := dir.rename(target.get_file(), path.get_file())
		if err != OK and FileAccess.file_exists(path):
			dir.remove(path.get_file())
			err = dir.rename(target.get_file(), path.get_file())
		if err != OK:
			var _dropped := dir.remove(target.get_file())
			return GSResult.failure(
				GSError.from_engine(err, "renaming '%s'" % target)
			)

	GSWeb.sync_filesystem()
	return GSResult.success(bytes.size())


# A write that did not land whole: its temporary goes and the old file stays (a non-atomic write has already truncated it).
# hot-script: rules runs once at load or setup: file IO on load, save and download. Per-tick work here: WRITE IT IN RUST.
static func _short_write(path: String, target: String, atomic: bool, wanted: int, written: int, err: int) -> GSResult:
	if atomic:
		var _dropped := DirAccess.remove_absolute(target)
	if err == OK:
		err = ERR_FILE_CANT_WRITE
	var kept := "the existing file is left as it was" if atomic else "the file is torn"
	GSLog.error(CHANNEL, "short write: %s" % kept, {
		"path": path, "wanted": wanted, "written": written, "error": error_string(err),
	})
	var e := GSError.from_engine(err, "writing '%s'" % path)
	e.detail = "%d of %d bytes written; %s" % [maxi(written, 0), wanted, e.detail]
	return GSResult.failure(e)


## The temporary [method write_bytes] writes [param path] through: a sibling ending in [code].tmp[/code],
## named for this process and thread, so no two writers that can run at once share one.
# hot-script: rules runs once at load or setup: file IO on load, save and download. Per-tick work here: WRITE IT IN RUST.
static func atomic_temp_path(path: String) -> String:
	return "%s.%d-%d.tmp" % [path, OS.get_process_id(), OS.get_thread_caller_id()]


# hot-script: rules runs once at load or setup: file IO on load, save and download. Per-tick work here: WRITE IT IN RUST.
static func write_text(
	path: String,
	text: String,
	atomic: bool = true
) -> GSResult:
	return write_bytes(path, text.to_utf8_buffer(), atomic)


# hot-script: rules runs once at load or setup: file IO on load, save and download. Per-tick work here: WRITE IT IN RUST.
static func write_json(
	path: String,
	data: Variant,
	pretty: bool = true,
	atomic: bool = true
) -> GSResult:
	var text := JSON.stringify(data, "\t" if pretty else "")
	return write_text(path, text, atomic)


## Writes bytes encrypted with a passphrase (GameSpice Auth's token store).
## On web the key sits in the same origin: tamper-evidence, not confidentiality.
static func write_encrypted(
	path: String,
	bytes: PackedByteArray,
	passphrase: String
) -> GSResult:
	var parent := ensure_parent_dir(path)
	if not parent.ok:
		return parent

	var f := FileAccess.open_encrypted_with_pass(
		path, FileAccess.WRITE, passphrase
	)
	if f == null:
		return GSResult.failure(
			GSError.from_engine(
				FileAccess.get_open_error(),
				"opening '%s' for encrypted write" % path
			)
		)

	f.store_buffer(bytes)
	f.close()

	GSWeb.sync_filesystem()
	return GSResult.success(bytes.size())


## Reads a file written by [method write_encrypted].
## A wrong passphrase and a corrupt file both fail to open; callers treat that as "no stored credential" and re-authenticate.
static func read_encrypted(path: String, passphrase: String) -> GSResult:
	if not FileAccess.file_exists(path):
		return GSResult.fail(GSError.CODE_IO, "File not found.", path)

	var f := FileAccess.open_encrypted_with_pass(
		path, FileAccess.READ, passphrase
	)
	if f == null:
		return GSResult.fail(
			GSError.CODE_INTEGRITY,
			"Could not decrypt '%s'." % path,
			"wrong key or corrupt file"
		)

	var bytes := f.get_buffer(f.get_length())
	f.close()
	return GSResult.success(bytes)


## Appends one file onto another without reading either into memory.
## For resumed downloads: [HTTPRequest] has no append mode, so a ranged response lands in a sibling and is joined here.
## [param at_offset] truncates [param dest_path] first so stale bytes cannot survive; negative appends at the end.
static func append_file(
	dest_path: String,
	src_path: String,
	at_offset: int = -1,
	chunk_bytes: int = 1 << 20
) -> GSResult:
	var parent := ensure_parent_dir(dest_path)
	if not parent.ok:
		return parent

	var src := FileAccess.open(src_path, FileAccess.READ)
	if src == null:
		return GSResult.failure(GSError.from_engine(
			FileAccess.get_open_error(), "opening '%s' for read" % src_path
		))

	# READ_WRITE preserves what is already there; WRITE would truncate it, which
	# is the exact behaviour this function exists to work around.
	var existing := file_size(dest_path)
	var dst := FileAccess.open(
		dest_path,
		FileAccess.READ_WRITE if existing >= 0 else FileAccess.WRITE
	)
	if dst == null:
		src.close()
		return GSResult.failure(GSError.from_engine(
			FileAccess.get_open_error(), "opening '%s' to append to" % dest_path
		))

	if at_offset > max(existing, 0):
		# Seeking past the end would punch a hole and call it a file. The caller
		# has mismatched its own bookkeeping; say so rather than write garbage.
		src.close()
		dst.close()
		return GSResult.fail(
			GSError.CODE_INVALID,
			"Cannot append past the end of the destination.",
			"offset %d, '%s' is %d bytes" % [at_offset, dest_path, max(existing, 0)]
		)

	if at_offset >= 0:
		if at_offset < max(existing, 0):
			dst.resize(at_offset)
		dst.seek(at_offset)
	else:
		dst.seek_end()

	var written := 0
	var step := maxi(chunk_bytes, 4096)

	while not src.eof_reached():
		var buf := src.get_buffer(step)
		if buf.is_empty():
			break
		dst.store_buffer(buf)
		written += buf.size()

	var err := dst.get_error()
	src.close()
	dst.close()

	if err != OK and err != ERR_FILE_EOF:
		return GSResult.failure(
			GSError.from_engine(err, "appending to '%s'" % dest_path)
		)

	GSWeb.sync_filesystem()
	return GSResult.success(written)


## Replaces [param dest_path] with [param src_path], removing the source.
## A rename, not a copy, so a large finished download costs nothing.
static func replace_file(dest_path: String, src_path: String) -> GSResult:
	var dir := DirAccess.open(src_path.get_base_dir())
	if dir == null:
		return GSResult.failure(GSError.from_engine(
			DirAccess.get_open_error(), "opening '%s'" % src_path.get_base_dir()
		))

	# rename() does not overwrite on every platform, so clear the target first.
	if FileAccess.file_exists(dest_path):
		dir.remove(dest_path)

	var err := dir.rename(src_path, dest_path)
	if err != OK:
		return GSResult.failure(
			GSError.from_engine(err, "renaming '%s'" % src_path)
		)

	GSWeb.sync_filesystem()
	return GSResult.success(file_size(dest_path))


# hot-script: rules runs once at load or setup: file IO on load, save and download. Per-tick work here: WRITE IT IN RUST.
static func file_size(path: String) -> int:
	var f := FileAccess.open(path, FileAccess.READ)
	if f == null:
		return -1
	var n := f.get_length()
	f.close()
	return n



## A human-readable byte count for progress UI and log lines.
# hot-script: rules runs at load, on an event or for tools. Per-tick work here: WRITE IT IN RUST.
static func format_bytes(n: int) -> String:
	if n < 0:
		return "?"
	if n < 1024:
		return "%d B" % n

	var units := ["KiB", "MiB", "GiB", "TiB"]
	var v := float(n) / 1024.0
	var i := 0
	while v >= 1024.0 and i < units.size() - 1:
		v /= 1024.0
		i += 1

	return "%.1f %s" % [v, units[i]]


## Where user data actually lives, for support messages.
## On web it is a virtual path with no disk, hence labelled.
static func describe_user_dir() -> String:
	var base := OS.get_user_data_dir()
	if GSPlatform.is_web():
		return "%s (browser storage — not a real directory)" % base
	return base
