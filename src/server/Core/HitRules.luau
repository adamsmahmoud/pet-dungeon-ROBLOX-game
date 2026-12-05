--!strict
--[[
	HitRules (server-only pure logic): EXPERIMENTAL hit maths (ExperimentConfig, not final).
	Tested by tests/HitRules.spec.luau.

	  rollCrit      is this hit a critical hit, and by how much does it multiply damage?
	  chainTargets  who a chaining attack (Sparkwing's Chain Spark) jumps to next

	Server-only (server/Core) because crit odds are the kind of number an exploiter would
	love to read or fake; nothing in here is downloaded by players.
	No randomness in here: the caller passes the random roll in, so a test can choose it.
]]

local HitRules = {}

-- `roll` is a random number in [0, 1) from the caller. A hit crits when roll < chance.
-- Returns the damage multiplier (`multiplier` on a crit, else 1) and whether it crit.
-- A bad chance or multiplier (NaN, negative) never crits.
function HitRules.rollCrit(chance: number, multiplier: number, roll: number): (number, boolean)
	-- `not (x > 0)` is also true for NaN, which fails every comparison.
	if not (chance > 0) or not (multiplier > 0) or not (roll >= 0) then
		return 1, false
	end
	if roll < chance then
		return multiplier, true
	end
	return 1, false
end

-- A chain attack hits `first`, then jumps to the closest target not hit yet within
-- `range` of the LAST one hit, up to `extra` more times. Generic over the target type so
-- it can be tested with plain numbers: `distance(a, b)` says how far apart two are.
-- Returns every target hit, in order, starting with `first`.
function HitRules.chainTargets<T>(
	first: T,
	candidates: { T },
	extra: number,
	range: number,
	distance: (T, T) -> number
): { T }
	local hit: { T } = { first }
	local used: { [T]: boolean } = { [first] = true }
	local last = first
	for _ = 1, math.max(math.floor(extra), 0) do
		local best: T? = nil
		local bestDistance = range
		for _, candidate in candidates do
			if not used[candidate] then
				local d = distance(last, candidate)
				if d <= bestDistance then
					best = candidate
					bestDistance = d
				end
			end
		end
		if best == nil then
			break -- nothing left in range: the chain stops early
		end
		table.insert(hit, best)
		used[best] = true
		last = best
	end
	return hit
end

return HitRules
