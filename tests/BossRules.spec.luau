--!strict
--[[
	Lune tests for server/Core/BossRules:
	    lune run tests/BossRules.spec.luau
]]

local BossRules = require("../src/server/Core/BossRules")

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

-- Everything ready, target at `distance`; override fields per test.
local function situation(distance: number?, overrides: { [string]: any }?): BossRules.Situation
	local s: BossRules.Situation = {
		distance = distance,
		now = 100,
		attackReadyAt = 0,
		slamReadyAt = 0,
		chargeReadyAt = 0,
		summonReadyAt = 0,
		attackRange = 9,
		slamTrigger = 12,
		chargeMin = 18,
		chargeMax = 50,
		canSummon = false,
	}
	for key, value in overrides or {} do
		(s :: any)[key] = value
	end
	return s
end

print("BossRules")

test("no target: idle", function()
	eq(BossRules.decide(situation(nil)), "Idle", "action")
end)

test("summon beats everything when allowed and ready", function()
	eq(BossRules.decide(situation(5, { canSummon = true })), "Summon", "action")
end)

test("no summon in phase 1", function()
	eq(BossRules.decide(situation(5, { canSummon = false })), "Slam", "action")
end)

test("close target: slam when ready", function()
	eq(BossRules.decide(situation(10)), "Slam", "action")
end)

test("close target, slam on cooldown: punch", function()
	eq(BossRules.decide(situation(8, { slamReadyAt = 200 })), "Attack", "action")
end)

test("in punch range, both on cooldown: hold", function()
	eq(BossRules.decide(situation(8, { slamReadyAt = 200, attackReadyAt = 200 })), "Hold", "action")
end)

test("far target in the band: charge", function()
	eq(BossRules.decide(situation(30)), "Charge", "action")
end)

test("far target, charge on cooldown: chase", function()
	eq(BossRules.decide(situation(30, { chargeReadyAt = 200 })), "Chase", "action")
end)

test("beyond the charge band: chase", function()
	eq(BossRules.decide(situation(60)), "Chase", "action")
end)

test("phase 1 above the threshold, 2 at or below it", function()
	eq(BossRules.phase(800, 1400, 0.5), 1, "above")
	eq(BossRules.phase(700, 1400, 0.5), 2, "at")
	eq(BossRules.phase(10, 1400, 0.5), 2, "below")
end)

test("phase with no max health stays 1", function()
	eq(BossRules.phase(0, 0, 0.5), 1, "phase")
end)

test("point on the strip's centre line is inside", function()
	eq(BossRules.inPath(10, 0, 0, 0, 1, 0, 40, 4), true, "inside")
end)

test("point beside the strip is outside", function()
	eq(BossRules.inPath(10, 5, 0, 0, 1, 0, 40, 4), false, "beside")
end)

test("point behind the start or past the end is outside", function()
	eq(BossRules.inPath(-1, 0, 0, 0, 1, 0, 40, 4), false, "behind")
	eq(BossRules.inPath(41, 0, 0, 0, 1, 0, 40, 4), false, "past")
end)

test("a diagonal strip works, and direction need not be unit length", function()
	-- Strip along (1, 1); the point (10, 10) is ~14 studs down its centre line.
	eq(BossRules.inPath(10, 10, 0, 0, 3, 3, 40, 2), true, "on diagonal")
	eq(BossRules.inPath(10, 0, 0, 0, 3, 3, 40, 2), false, "off diagonal")
end)

test("a zero direction matches nothing", function()
	eq(BossRules.inPath(0, 0, 0, 0, 0, 0, 40, 4), false, "zero")
end)

print(`{passed} passed, {failed} failed`)
if failed > 0 then
	error("BossRules tests failed")
end
