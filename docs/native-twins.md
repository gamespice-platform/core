<p align="right"><a href="README.md">← Back to docs</a></p>

How an addon keeps an older script path and its native (Rust GDExtension) twin giving the same answers. The library, [GameSpice Sim](../../gs-sim/README.md), is required; the helper is `GSNativeParity` (API level 40). New per-tick and per-frame code gets no script twin (see **No script version** below), and the rules up to there apply only to twins that still exist.

**The rules.** Where a twin still exists, the script original is the specification and the fallback. The twin gives the same answer to the bit. A caller reaches the native class only by name through `ClassDB` (`GSNativeParity.available(&"GSSimCrc")`, `ClassDB.instantiate`), never as a typed class, so scripts compile and run with no library. The library is never committed, and a web export made with the plain template never carries it, so such an export has only the script paths that remain; nothing else selects them.

**The pattern.**

```gdscript
static var _native: Object = null  # set once, null on web or with no library

static func crc32(data: PackedByteArray) -> int:
	if _native == null and GSNativeParity.available(&"GSSimCrc"):
		_native = ClassDB.instantiate(&"GSSimCrc")
	return _native.crc32(data) if _native != null else crc32_script(data)
```

Keep `crc32_script` public: the parity suite calls both.

**The parity suite.** Same inputs through both paths, compared with `GSNativeParity.same` (type and bytes: -0.0 differs from 0.0, a NaN equals itself, a Packed*Array differs by length):

```gdscript
var p := GSNativeParity.new("crc")
var r := p.compare(&"GSSimCrc", inputs, Mine.crc32_script, func(x): return Mine.crc32(x))
assert(r.status != GSNativeParity.FAIL, r.first)
```

Use seeded random inputs plus the edge cases (empty, one element, the largest), and `GSNativeParity.bench(fn, inputs)` for the before and after microseconds a commit message quotes.

**A game's override wins.** Games extend the addons in GDScript, so a twin that replaces methods a game may override asks first, once per object, and stays in script when one is overridden (logged once, naming the methods):

```gdscript
if GSNativeHooks.overridden(self, GSHumanoidCarryPose, ["step", "fired"], "carry eases"):
	return null  # the script path, which calls the override
```

Methods the twin does not replace need no check, and signals, exported settings and resources keep working on both paths. Say in the addon's docs which methods put an object back on the script path.

**No script version.** Code that runs every tick or frame is written in Rust alone, and an old fallback goes when its code moves. Such a system makes its object with `GSNativeHooks.make(&"GSSimCameraFade", "characters at the camera do not fade")`: null without the library, logged once with what is missing. A method a game overrides is then called from Rust instead of putting the object back on script (the camera probe and fade do this).

**Skips are visible.** With the class absent `compare` returns `skipped`, so the suite passes on a machine without the library and says the native half did not run. On a machine that must have it (CI after `ci/install.sh`) set `GS_NATIVE_REQUIRED=1`: a skip then fails.

**Where the code goes.** The kernel in a pure crate under gs-sim's `rust/crates` (plain arrays in and out, covered by `cargo test`), engine types only in `gs-sim-gdext`, a row in gs-sim's `GSSim.MODULES` and `docs/design.md`, and the parity suite beside the script original.

**A step that has no place left.** `GSNativeHooks.moved(owner, stock, methods, system, instead)` reports as an error, once per script, the overrides of methods the native loop cannot call any more, and what to override instead; `GSNativeHooks.stock(owner, file)` finds the stock script by file name. An override is called, or it is reported; it is never dropped without a word.
