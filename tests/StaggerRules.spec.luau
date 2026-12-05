--!strict
--[[
	Lune tests for server/Core/StaggerRules:
	    lune run tests/StaggerRules.spec.luau
]]

local StaggerRules = require("../src/server/Core/StaggerRules")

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

print("StaggerRules")

test("add fills the bar without staggering below max", function()
	local value, broke = StaggerRules.add(10, 20, 60, 5, 0)
	eq(value, 30, "value")
	eq(broke, false, "staggered")
end)

test("reaching max exactly staggers and resets to 0", function()
	local value, broke = StaggerRules.add(50, 10, 60, 5, 0)
	eq(value, 0, "value")
	eq(broke, true, "staggered")
end)

test("overshooting max still staggers once", function()
	local value, broke = StaggerRules.add(55, 40, 60, 5, 0)
	eq(value, 0, "value")
	eq(broke, true, "staggered")
end)

test("immune: nothing added", function()
	local value, broke = StaggerRules.add(10, 100, 60, 5, 6)
	eq(value, 10, "value")
	eq(broke, false, "staggered")
end)

test("NaN or negative amounts add nothing", function()
	eq((StaggerRules.add(10, 0 / 0, 60, 5, 0)), 10, "NaN")
	eq((StaggerRules.add(10, -5, 60, 5, 0)), 10, "negative")
end)

test("no max (not staggerable) adds nothing", function()
	local _, broke = StaggerRules.add(0, 1000, 0, 5, 0)
	eq(broke, false, "staggered")
end)

test("decay waits for the delay", function()
	eq(StaggerRules.decay(40, 1, 0.5, 2.5, 20), 40, "value")
end)

test("decay drains after the delay, never below 0", function()
	eq(StaggerRules.decay(40, 3, 0.5, 2.5, 20), 30, "value")
	eq(StaggerRules.decay(5, 3, 1, 2.5, 20), 0, "floor")
end)

test("shield soaks part of a hit", function()
	local shield, through = StaggerRules.absorb(10, 25)
	eq(shield, 0, "shield")
	eq(through, 15, "through")
end)

test("shield soaks a whole small hit", function()
	local shield, through = StaggerRules.absorb(30, 5)
	eq(shield, 25, "shield")
	eq(through, 0, "through")
end)

test("no shield lets everything through", function()
	local shield, through = StaggerRules.absorb(0, 7)
	eq(shield, 0, "shield")
	eq(through, 7, "through")
end)

print(`{passed} passed, {failed} failed`)
if failed > 0 then
	error("StaggerRules tests failed")
end
