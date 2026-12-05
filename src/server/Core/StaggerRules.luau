--!strict
--[[
	StaggerRules (server-only pure logic): the EXPERIMENTAL stagger bar and elite shield
	maths (see ExperimentConfig: not final design). Tested by tests/StaggerRules.spec.luau.

	The stagger bar: hits add to it; when it reaches the enemy's max the enemy is
	staggered and the bar empties. After a few quiet seconds it drains on its own.
]]

local StaggerRules = {}

-- Adds `amount` to a stagger bar holding `value` (max `max`).
-- Returns the new value and true if this hit filled it (the bar resets to 0 then).
-- Nothing is added while immune (just got up from a stagger), or for a bad amount.
function StaggerRules.add(
	value: number,
	amount: number,
	max: number,
	now: number,
	immuneUntil: number
): (number, boolean)
	if now < immuneUntil or max <= 0 or not (amount > 0) then
		return value, false
	end
	local filled = value + amount
	if filled >= max then
		return 0, true
	end
	return filled, false
end

-- The bar after `dt` seconds of draining: nothing until `delay` seconds have passed
-- since the last hit, then `perSecond`, never below 0.
function StaggerRules.decay(value: number, sinceLastHit: number, dt: number, delay: number, perSecond: number): number
	if sinceLastHit < delay then
		return value
	end
	return math.max(value - perSecond * dt, 0)
end

-- A shield soaks damage before health. Returns (shield left, damage that gets through).
function StaggerRules.absorb(shield: number, amount: number): (number, number)
	local soaked = math.clamp(shield, 0, math.max(amount, 0))
	return shield - soaked, amount - soaked
end

return StaggerRules
