--!strict
--[[
	Lune tests for shared/Core/PetRules (runs on the PC, no Studio needed):
	    lune run tests/PetRules.spec.luau
]]

local PetRules = require("../src/shared/Core/PetRules")

local passed, failed = 0, 0

local function test(name: string, fn: () -> ())
	local ok, err = pcall(fn)
	if ok then
		passed += 1
		print(`  PASS {name}`)
	else
		failed += 1
		print(`  FAIL {name}\n       {err}`)
	end
end

local function eq(actual: any, expected: any, what: string)
	if actual ~= expected then
		error(`{what}: expected {tostring(expected)}, got {tostring(actual)}`, 2)
	end
end

local function list(t: { string }): string
	return "{" .. table.concat(t, ",") .. "}"
end

local XP = { 0, 50, 150, 300, 500 } -- same shape as PetConfig.XpForLevel

print("PetRules")

test("levels: 0 XP is level 1, thresholds are inclusive", function()
	eq(PetRules.levelForXp(0, XP), 1, "0 xp")
	eq(PetRules.levelForXp(49, XP), 1, "49 xp")
	eq(PetRules.levelForXp(50, XP), 2, "50 xp")
	eq(PetRules.levelForXp(299, XP), 3, "299 xp")
	eq(PetRules.levelForXp(500, XP), 5, "500 xp")
end)

test("levels: capped at max level, bad XP stays level 1", function()
	eq(PetRules.levelForXp(99999, XP), 5, "huge xp")
	eq(PetRules.levelForXp(-10, XP), 1, "negative xp")
	eq(PetRules.levelForXp(0 / 0, XP), 1, "NaN xp")
end)

test("xp to next level, nil at max", function()
	eq(PetRules.xpToNextLevel(0, XP), 50, "from 0")
	eq(PetRules.xpToNextLevel(60, XP), 90, "from 60 (level 2 -> 150)")
	eq(PetRules.xpToNextLevel(500, XP), nil, "max level")
end)

test("stats grow per level, level 1 = base", function()
	local def = { BaseDamage = 10, DamagePerLevel = 4, BaseHealth = 100, HealthPerLevel = 25 }
	local l1 = PetRules.statsFor(def, 1)
	eq(l1.Damage, 10, "l1 damage")
	eq(l1.MaxHealth, 100, "l1 health")
	local l5 = PetRules.statsFor(def, 5)
	eq(l5.Damage, 26, "l5 damage")
	eq(l5.MaxHealth, 200, "l5 health")
end)

test("equip: adds when a slot is free, ignores duplicates", function()
	eq(list(PetRules.equip({}, "a", 2)), "{a}", "into empty")
	eq(list(PetRules.equip({ "a" }, "b", 2)), "{a,b}", "second slot")
	eq(list(PetRules.equip({ "a" }, "a", 2)), "{a}", "already equipped")
end)

test("equip: full slots swap out the oldest", function()
	eq(list(PetRules.equip({ "a" }, "b", 1)), "{b}", "1 slot swaps")
	eq(list(PetRules.equip({ "a", "b" }, "c", 2)), "{b,c}", "2 slots drop the oldest")
	-- Slots lowered below what's equipped (e.g. a config change): trims down to fit.
	eq(list(PetRules.equip({ "a", "b", "c" }, "d", 2)), "{c,d}", "over-full list")
	eq(list(PetRules.equip({ "a" }, "b", 0)), "{a}", "0 slots changes nothing")
end)

test("equip and unequip never change the input table", function()
	local input = { "a" }
	PetRules.equip(input, "b", 1)
	PetRules.unequip(input, "a")
	eq(list(input), "{a}", "input")
end)

test("unequip removes only that pet", function()
	eq(list(PetRules.unequip({ "a", "b" }, "a")), "{b}", "remove a")
	eq(list(PetRules.unequip({ "a" }, "zzz")), "{a}", "unknown uid")
end)

test("follow offsets: centred row behind the player", function()
	local x, back = PetRules.followOffset(1, 1, 5, 4)
	eq(x, 0, "1 pet: centred")
	eq(back, 5, "1 pet: behind")
	local x1 = PetRules.followOffset(1, 2, 5, 4)
	local x2 = PetRules.followOffset(2, 2, 5, 4)
	eq(x1, -2, "2 pets: left")
	eq(x2, 2, "2 pets: right")
	eq(PetRules.followOffset(2, 3, 5, 4), 0, "3 pets: middle one centred")
end)

print(`{passed} passed, {failed} failed`)
if failed > 0 then
	error(`{failed} PetRules test(s) failed`)
end
