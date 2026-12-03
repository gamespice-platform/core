extends RefCounted
## The pipeline key and relative first-draw cost of a warm-up item, for [GSRenderWarmup] (preloaded, no class name: a new global class needs a re-import first): its dedupe and its
## dearest-first order.


## What decides the pipeline [param item] compiles. A [BaseMaterial3D]: its class, int and bool properties and which textures it has. A [ShaderMaterial]: its shader. A [Mesh]: each surface's primitive, vertex format and material key.
## "" for anything else: never merged. [param cache] holds material keys by instance id across calls.
static func item_key(item: Variant, cache: Dictionary = {}) -> String:
	if item is BaseMaterial3D:
		return _material_key(item as BaseMaterial3D, cache)
	if item is ShaderMaterial:
		var sm := item as ShaderMaterial
		if sm.shader == null:
			return ""
		var next := ""
		if sm.next_pass != null:
			next = item_key(sm.next_pass, cache)
			if next == "":
				return ""
		return "shader:%d;next=%s" % [sm.shader.get_instance_id(), next]
	if item is Mesh:
		var mesh := item as Mesh
		var parts := PackedStringArray([mesh.get_class(), "shapes%d" % (mesh as ArrayMesh).get_blend_shape_count() if mesh is ArrayMesh else 0])
		for i in mesh.get_surface_count():
			var mat := mesh.surface_get_material(i)
			var mat_key := "default" if mat == null else item_key(mat, cache)
			if mat_key == "":
				return ""
			parts.append("%s/%s" % [_surface_layout(mesh, i), mat_key])
		return "mesh:" + "#".join(parts)
	if item is MultiMesh:
		# Instanced draws are their own shader variant; the instance data format is part of the vertex format.
		var mm := item as MultiMesh
		if mm.mesh == null:
			return ""
		var inner := item_key(mm.mesh, cache)
		if inner == "":
			return ""
		return "multimesh:%d/%d/%d;%s" % [mm.transform_format, int(mm.use_colors), int(mm.use_custom_data), inner]
	return ""


## The vertex layout and primitive of one surface: an [ArrayMesh]'s own format and primitive; any other mesh (a
## [PrimitiveMesh]) by which vertex arrays it fills, its class fixing the primitive.
static func _surface_layout(mesh: Mesh, surface: int) -> String:
	if mesh is ArrayMesh:
		var am := mesh as ArrayMesh
		return "%d/%d" % [am.surface_get_primitive_type(surface), am.surface_get_format(surface)]
	# A built-in solid primitive fills the same arrays whatever its size, so its layout is read once per class and
	# uv2 setting: surface_get_arrays builds the whole mesh, and a map rebuild of fresh boxes paid that per mesh.
	var cache_key := ""
	if mesh.get_script() == null and _FIXED_LAYOUT.has(mesh.get_class()):
		cache_key = "%s/%d/%d" % [mesh.get_class(), int((mesh as PrimitiveMesh).add_uv2), surface]
		var known: String = _primitive_layouts.get(cache_key, "")
		if known != "":
			return known
	var arrays := mesh.surface_get_arrays(surface)
	var filled := ""
	for i in arrays.size():
		filled += "1" if arrays[i] != null and arrays[i].size() > 0 else "0"
	var layout := "arrays" + filled
	if cache_key != "":
		_primitive_layouts[cache_key] = layout
	return layout


## The [PrimitiveMesh] classes that always fill the same vertex arrays (not [TextMesh], whose empty text fills none).
const _FIXED_LAYOUT := {"BoxMesh": true, "CapsuleMesh": true, "CylinderMesh": true, "PlaneMesh": true,
	"QuadMesh": true, "PrismMesh": true, "SphereMesh": true, "TorusMesh": true}
## Their layouts by class, uv2 setting and surface; see [method _surface_layout].
static var _primitive_layouts := {}


## Per material class, the names of every stored int and bool property, and of every stored object property
## (next_pass aside), that decide a pipeline: read once per class, not once per material (47k materials on a big map took 23 s).
static var _key_props := {}


static func _key_props_of(mat: BaseMaterial3D, cls: String) -> Array:
	if _key_props.has(cls):
		return _key_props[cls]
	var plain := PackedStringArray()
	var objs := PackedStringArray()
	for prop: Dictionary in mat.get_property_list():
		if not int(prop["usage"]) & PROPERTY_USAGE_STORAGE:
			continue
		match int(prop["type"]):
			TYPE_BOOL, TYPE_INT:
				plain.append(prop["name"])
			TYPE_OBJECT:
				if prop["name"] != "next_pass":
					objs.append(prop["name"])
	# StringName, not String: Object.get converts a String to a StringName on every call (a third of the cost of a key).
	var plain_names: Array[StringName] = []
	var obj_names: Array[StringName] = []
	for n in plain:
		plain_names.append(StringName(n))
	for n in objs:
		obj_names.append(StringName(n))
	_key_props[cls] = [plain_names, obj_names]
	return _key_props[cls]


static func _material_key(mat: BaseMaterial3D, cache: Dictionary) -> String:
	var id := mat.get_instance_id()
	if cache.has(id):
		return cache[id]
	var cls := mat.get_class()
	var names: Array = _key_props_of(mat, cls)
	var plain: Array[StringName] = names[0]
	var objs: Array[StringName] = names[1]
	var values := PackedInt32Array()
	values.resize(plain.size() + objs.size())
	var i := 0
	for name: StringName in plain:
		# A stored int/bool property can read back as null (listed by the class, not served): 0, not an error per material.
		var stored: Variant = mat.get(name)
		values[i] = 0 if stored == null else int(stored)
		i += 1
	for name: StringName in objs:
		values[i] = 0 if mat.get(name) == null else 1
		i += 1
	var key := "mat:" + cls + ";" + values.to_byte_array().hex_encode()
	var next := mat.next_pass
	if next != null:
		var next_key := item_key(next, cache)
		key += ";next=" + (next_key if next_key != "" else "id%d" % next.get_instance_id())
	cache[id] = key
	return key


## A relative estimate of what [param item] costs the frame that first draws it (no unit, only the order matters).
## A particle process material compiles a transform-feedback program, a [ShaderMaterial] a whole shader (longer code,
## more cost), a [BaseMaterial3D] by the features that grow its shader, a mesh only its vertex format's pipeline.
static func item_cost(item: Variant) -> float:
	if item is ParticleProcessMaterial:
		return 40.0
	if item is ShaderMaterial:
		var sm := item as ShaderMaterial
		var cost := 20.0
		if sm.shader != null:
			cost += float(sm.shader.code.length()) / 200.0
			if sm.shader.get_mode() == Shader.MODE_PARTICLES:
				cost += 20.0
		if sm.next_pass != null:
			cost += item_cost(sm.next_pass)
		return cost
	if item is BaseMaterial3D:
		var mat := item as BaseMaterial3D
		var cost := 4.0
		for prop: Dictionary in mat.get_property_list():
			if int(prop["type"]) == TYPE_OBJECT and int(prop["usage"]) & PROPERTY_USAGE_STORAGE \
					and prop["name"] != "next_pass" and mat.get(prop["name"]) != null:
				cost += 1.0
		if mat.shading_mode == BaseMaterial3D.SHADING_MODE_PER_PIXEL:
			cost += 2.0
		if mat.next_pass != null:
			cost += item_cost(mat.next_pass)
		return cost
	if item is Mesh:
		return 2.0
	return 1.0
