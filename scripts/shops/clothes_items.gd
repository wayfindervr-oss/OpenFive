extends RefCounted
## The story scripts' clothing item numbers (missions round 23). A story script names a character's item of a
## component by one number: the texture variations of the drawables before it, summed in drawable order, plus its
## texture (lester1 0x382B9 over GET_NUMBER_OF_PED_DRAWABLE_VARIATIONS / _TEXTURE_VARIATIONS; -99 when none). lester1's
## outfit check (0x400C7) wants Michael's torso items 70-75 and legs items 41-44. The counts are the model's own
## (its YMT: ScriptHost.ped_variation_count).

## The item number of drawable `d` / texture `t` of component `comp` on the ped's model; -99 past the last drawable.
static func item_index(host, ped: int, comp: int, d: int, t: int) -> int:
	var n: int = host.ped_variation_count(ped, comp, -1)
	var acc := 0
	for i in n:
		if i != d:
			acc += int(host.ped_variation_count(ped, comp, i))
		else:
			return acc + t
	return -99

## The drawable / texture of item `item` of component `comp` on the ped's model: [d, t], [] when out of range.
static func item_variation(host, ped: int, comp: int, item: int) -> Array:
	var n: int = host.ped_variation_count(ped, comp, -1)
	var acc := 0
	for d in n:
		var tc := int(host.ped_variation_count(ped, comp, d))
		if item < acc + tc:
			return [d, item - acc]
		acc += tc
	return []
