class_name GSBoundedBuffer
extends GSSimBoundedBuffer

## A first-in first-out queue that cannot grow without limit, and says so when it sheds. A backed-up collector must cost history, never memory.
## [member capacity] bounds the item count and [member max_weight] an optional cost [member weigher] estimates per item; 0 means unlimited. Over the bound, [constant Policy.DROP_OLDEST] discards from the front and [constant Policy.REFUSE] turns the new item away; every loss is counted.
## Taking moves a head index instead of shifting the array; the array is compacted when half of it is dead space.

enum Policy {
	DROP_OLDEST,  ## Discard from the front; keeps the most recent.
	REFUSE,  ## Turn the incoming item away; keeps the earliest.
}

## Most items held; 0 is unlimited.
var capacity: int = 0
## Most total weight held; 0 is unlimited. Needs [member weigher].
var max_weight: int = 0
## Maps an item to its weight (an int). Empty means every item weighs 0 and [member max_weight] does nothing.
var weigher: Callable = Callable():
	set(value):
		weigher = value
		_weighed = weigher.is_valid()
var policy: Policy = Policy.DROP_OLDEST

## Items discarded from the front since the counters were last reset.
var dropped: int = 0
## Weight of those items.
var dropped_weight: int = 0
## Items turned away by [constant Policy.REFUSE].
var refused: int = 0
## Weight of those items.
var refused_weight: int = 0
## Most items ever held at once.
var high_water: int = 0

var _items: Array = []
var _head: int = 0
var _weight: int = 0
var _weighed: bool = false


func _init(p_capacity: int = 0, p_policy: Policy = Policy.DROP_OLDEST) -> void:
	capacity = maxi(0, p_capacity)
	policy = p_policy


## Zeroes the drop and refusal counters ([member high_water] is kept).
func reset_counters() -> void:
	dropped = 0
	dropped_weight = 0
	refused = 0
	refused_weight = 0


func describe() -> Dictionary:
	return {
		"size": size(), "weight": _weight, "capacity": capacity, "max_weight": max_weight,
		"high_water": high_water, "dropped": dropped, "dropped_weight": dropped_weight, "refused": refused,
		"policy": "drop_oldest" if policy == Policy.DROP_OLDEST else "refuse",
	}
