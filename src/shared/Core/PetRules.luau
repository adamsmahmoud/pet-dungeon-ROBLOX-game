--!strict
--[[
	PetRules (shared pure logic): the pet maths that's easy to get wrong, in one tested place.

	"Pure" = plain values in, plain values out. It never touches `game`, an Instance or
	`task`, and it doesn't even require PetConfig: the caller passes the numbers in. That
	way Lune can run it on the PC (tests/PetRules.spec.luau) without Roblox.

	Shared because both sides use it: the server for the real rules, the client to show
	a pet's level and XP bar in the menu.
]]

local PetRules = {}

-- Just the stat fields of a PetConfig.PetDef (a structural type: any table with these
-- fields fits, so this file doesn't need to require PetConfig).
export type StatDef = {
	BaseDamage: number,
	DamagePerLevel: number,
	BaseHealth: number,
	HealthPerLevel: number,
}

export type Stats = { Damage: number, MaxHealth: number }

-- One row of the pet list the server sends to its owner (Net.PetInventory). Only what
-- the menu needs; the level is worked out on the client from Xp with levelForXp.
export type InventoryEntry = {
	Uid: string,
	Id: string, -- PetConfig.Pets key
	Xp: number,
	Equipped: boolean,
}

-- The level a pet with `xp` total XP is at. `xpForLevel[n]` = total XP to reach level n,
-- so the table's length is the max level. Negative or NaN XP counts as level 1.
function PetRules.levelForXp(xp: number, xpForLevel: { number }): number
	local level = 1
	for n = 2, #xpForLevel do
		-- `xp >= ...` is false for NaN, so NaN stays at level 1.
		if xp >= xpForLevel[n] then
			level = n
		else
			break
		end
	end
	return level
end

-- XP still needed for the next level, or nil at max level.
function PetRules.xpToNextLevel(xp: number, xpForLevel: { number }): number?
	local level = PetRules.levelForXp(xp, xpForLevel)
	if level >= #xpForLevel then
		return nil
	end
	return xpForLevel[level + 1] - math.max(xp, 0)
end

-- A pet's damage and max health at a level (level 1 = the base values).
function PetRules.statsFor(def: StatDef, level: number): Stats
	local steps = math.max(level - 1, 0)
	return {
		Damage = def.BaseDamage + def.DamagePerLevel * steps,
		MaxHealth = def.BaseHealth + def.HealthPerLevel * steps,
	}
end

-- The equipped list after equipping `uid`, as a NEW table (the input isn't changed).
-- Already equipped = no change. Slots full = the pet equipped longest ago is swapped out,
-- so with 1 slot, equipping another pet simply swaps them. 0 slots = nothing changes.
function PetRules.equip(equipped: { string }, uid: string, slots: number): { string }
	local result = table.clone(equipped)
	if table.find(result, uid) or slots < 1 then
		return result
	end
	while #result >= slots do
		table.remove(result, 1) -- index 1 = the oldest equip
	end
	table.insert(result, uid)
	return result
end

-- The equipped list without `uid`, as a NEW table.
function PetRules.unequip(equipped: { string }, uid: string): { string }
	local result = {}
	for _, v in equipped do
		if v ~= uid then
			table.insert(result, v)
		end
	end
	return result
end

-- Where pet number `index` (1..count) floats when following, relative to the player:
-- returns (right, back) in studs. Pets stand in a row behind the player, centred, so
-- 1 pet is straight behind, 2 pets sit left and right of the middle, and so on.
function PetRules.followOffset(index: number, count: number, behind: number, spacing: number): (number, number)
	local middle = (count + 1) / 2
	return (index - middle) * spacing, behind
end

return PetRules
