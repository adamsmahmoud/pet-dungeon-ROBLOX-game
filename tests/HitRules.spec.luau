--!strict
--[[
	Lune tests for server/Core/HitRules:
	    lune run tests/HitRules.spec.luau
]]

local HitRules = require("../src/server/Core/HitRules")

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

-- Targets on a number line: the distance is just the gap between two numbers.
local function gap(a: number, b: number): number
	return math.abs(a - b)
end

print("HitRules")

test("a roll under the chance crits", function()
	local mult, crit = HitRules.rollCrit(0.15, 1.75, 0.1)
	eq(crit, true, "crit")
	eq(mult, 1.75, "multiplier")
end)

test("a roll at or over the chance does not crit", function()
	local mult, crit = HitRules.rollCrit(0.15, 1.75, 0.15)
	eq(crit, false, "crit")
	eq(mult, 1, "multiplier")
end)

test("chance 0 never crits, even on a roll of 0", function()
	local _, crit = HitRules.rollCrit(0, 2, 0)
	eq(crit, false, "crit")
end)

test("NaN chance, multiplier or roll never crits", function()
	local nan = 0 / 0
	local _, a = HitRules.rollCrit(nan, 2, 0)
	local _, b = HitRules.rollCrit(0.5, nan, 0)
	local _, c = HitRules.rollCrit(0.5, 2, nan)
	eq(a or b or c, false, "any crit")
end)

test("chain jumps to the closest target in range each time", function()
	local hit = HitRules.chainTargets(0, { 30, 10, 5, 18 }, 3, 14, gap)
	-- 0 -> 5 (closest) -> 10 -> 18; 30 is 12 from 18 but extra=3 is used up.
	eq(#hit, 4, "count")
	eq(hit[1], 0, "first")
	eq(hit[2], 5, "second")
	eq(hit[3], 10, "third")
	eq(hit[4], 18, "fourth")
end)

test("chain stops early when nothing is in range", function()
	local hit = HitRules.chainTargets(0, { 50, 80 }, 2, 14, gap)
	eq(#hit, 1, "count")
end)

test("chain never hits the same target twice", function()
	local hit = HitRules.chainTargets(0, { 0, 3 }, 5, 14, gap)
	eq(#hit, 2, "count")
	eq(hit[2], 3, "second")
end)

test("chain with extra 0 hits only the first target", function()
	local hit = HitRules.chainTargets(0, { 1, 2 }, 0, 14, gap)
	eq(#hit, 1, "count")
end)

print(`{passed} passed, {failed} failed`)
if failed > 0 then
	error("HitRules tests failed")
end
