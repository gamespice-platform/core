class_name GSContent
extends Object

## The one place the family asks for downloadable content. GameSpice Cloud is found through [GSRegistry]
## under [constant SERVICE] and duck-typed, never imported (a build that ships its content installs no
## cloud client). Static; the client's [code]ensure/resolve/is_mounted[/code] interface is the cloud's to keep.

## Registry name GameSpice Cloud publishes itself under.
const SERVICE := &"gs_cloud_client"

const CHANNEL := "gs.content"


## The cloud client, or null when this deployment has none; null is a supported answer.
# hot-script: rules runs while loading, connecting or on a web request. Per-tick work here: WRITE IT IN RUST.
static func client() -> Object:
	return GSRegistry.get_service(SERVICE)


## Whether anything here can actually fetch.
static func available() -> bool:
	var cloud := client()
	return cloud != null and cloud.has_method("ensure")


## Download, verify and mount [param content_id] unless it is already there. With no cloud
## client this SUCCEEDS carrying false (assume it is in the build); a client that does not
## speak the interface is a failure, because that is a configuration mistake.
static func ensure(
	content_id: StringName,
	version: String = "",
	groups: PackedStringArray = PackedStringArray(),
	manifest_url: String = ""
) -> GSResult:
	if content_id == &"":
		return GSResult.fail(GSError.CODE_INVALID, "No content id to ensure.")

	var cloud := client()

	if cloud == null:
		GSLog.debug(CHANNEL, "no cloud client; assuming it ships in the build", {
			"content": String(content_id)
		})
		return GSResult.success(false)

	if not cloud.has_method("ensure"):
		return GSResult.fail(
			GSError.CODE_UNSUPPORTED,
			"The registered cloud client does not speak the content interface.",
			"no ensure() on %s, registered as %s" % [cloud.get_class(), String(SERVICE)]
		)

	GSLog.info(CHANNEL, "fetching content", {
		"content": String(content_id),
		"version": version if version != "" else "(default)",
		"url": manifest_url if manifest_url != "" else "(derived)",
	})

	var got: Variant = await cloud.call(
		"ensure", content_id, version, groups, manifest_url
	)

	if got is GSResult:
		return got

	# A client that answered with something else is a configuration error rather than a
	# fetch failure, and saying which is what makes it findable.
	return GSResult.fail(
		GSError.CODE_INTERNAL,
		"The cloud client returned something that is not a GSResult.",
		str(got)
	)


## Fetch every id in [param content_ids]; one failure neither stops the others nor fails the
## call. Returns [code]{wanted, fetched, failed: PackedStringArray}[/code] so a server logs
## failures once at boot. Duplicates are collapsed.
static func ensure_all(content_ids: PackedStringArray) -> GSResult:
	var wanted := PackedStringArray()

	for raw in content_ids:
		var id := String(raw).strip_edges()

		if id != "" and not wanted.has(id):
			wanted.append(id)

	var failed := PackedStringArray()
	var fetched := 0

	for id in wanted:
		var res := await ensure(StringName(id))

		if res.ok:
			fetched += 1
		else:
			failed.append(id)
			GSLog.warn(CHANNEL, "content did not arrive", {
				"content": id,
				"code": res.error.code if res.error != null else "",
				"message": res.error.message if res.error != null else "",
			})

	if not failed.is_empty():
		GSLog.warn(CHANNEL, "some content did not arrive", {
			"wanted": wanted.size(), "failed": failed.size(),
		})

	return GSResult.success({
		"wanted": wanted.size(), "fetched": fetched, "failed": failed,
	})


## Where mounted content lives, or "" when it is not mounted. Does not fetch.
static func resolve(content_id: StringName) -> String:
	if content_id == &"":
		return ""

	var cloud := client()

	if cloud == null or not cloud.has_method("resolve"):
		return ""

	var got: Variant = cloud.call("resolve", content_id)

	return str(got) if got != null else ""
