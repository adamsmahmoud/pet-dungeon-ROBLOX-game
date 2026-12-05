--!strict
--[[
	Lune tests for server/Core/StageRules:
	    lune run tests/StageRules.spec.luau
]]

local StageRules = require("../src/server/Core/StageRules")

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

local ORDER = { "Brute", "Caster", "Warcaller" }

print("StageRules")

test("spawnList interleaves types in EnemyOrder", function()
	local list = StageRules.spawnList({ Brute = 3, Caster = 2, Warcaller = 1 }, ORDER)
	eq(table.concat(list, ","), "Brute,Caster,Warcaller,Brute,Caster,Brute", "list")
end)

test("spawnList with one type", function()
	eq(table.concat(StageRules.spawnList({ Brute = 2 }, ORDER), ","), "Brute,Brute", "list")
end)

test("spawnList skips types not in the order", function()
	eq(#StageRules.spawnList({ Brute = 1, Ghost = 4 }, ORDER), 1, "count")
end)

test("spawnList of an empty room is empty", function()
	eq(#StageRules.spawnList({}, ORDER), 0, "count")
end)

test("progress: no members = Failed, even mid-fight", function()
	eq(StageRules.progress(0, 3, true, 2, 5), "Failed", "progress")
end)

test("progress: room not woken yet = Waiting", function()
	eq(StageRules.progress(1, 0, false, 2, 5), "Waiting", "progress")
end)

test("progress: enemies left = Fighting", function()
	eq(StageRules.progress(2, 1, true, 2, 5), "Fighting", "progress")
end)

test("progress: room empty, more rooms = RoomCleared", function()
	eq(StageRules.progress(1, 0, true, 4, 5), "RoomCleared", "progress")
end)

test("progress: last room empty = StageCleared", function()
	eq(StageRules.progress(1, 0, true, 5, 5), "StageCleared", "progress")
end)

print(`{passed} passed, {failed} failed`)
if failed > 0 then
	error("StageRules tests failed")
end
