--!strict
--[[
	Lune tests for shared/Core/ActionRules (runs on the PC, no Studio needed):
	    lune run tests/ActionRules.spec.luau
]]

local ActionRules = require("../src/shared/Core/ActionRules")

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

local function near(actual: number, expected: number, what: string)
	if math.abs(actual - expected) > 1e-9 then
		error(`{what}: expected {expected}, got {actual}`, 2)
	end
end

print("ActionRules")

test("canAct: blocked while busy, allowed once the action ends", function()
	eq(ActionRules.canAct(1.0, 1.5, 0), false, "mid-action")
	eq(ActionRules.canAct(1.5, 1.5, 0), true, "exactly at the end")
	eq(ActionRules.canAct(2.0, 1.5, 0), true, "after")
end)

test("canAct: server tolerance accepts a slightly early request, not a very early one", function()
	eq(ActionRules.canAct(1.45, 1.5, 0.08), true, "50 ms early with 80 ms tolerance")
	eq(ActionRules.canAct(1.3, 1.5, 0.08), false, "200 ms early")
end)

test("combo goes 1 -> 2 -> 3 on quick clicks, then wraps to 1", function()
	eq(ActionRules.nextComboIndex(0, 0, 1.0, 3, 0.9), 1, "first click")
	eq(ActionRules.nextComboIndex(1, 1.0, 1.4, 3, 0.9), 2, "second")
	eq(ActionRules.nextComboIndex(2, 1.4, 1.8, 3, 0.9), 3, "third")
	eq(ActionRules.nextComboIndex(3, 1.8, 2.2, 3, 0.9), 1, "after the last hit")
end)

test("combo resets to hit 1 after waiting longer than resetTime", function()
	eq(ActionRules.nextComboIndex(1, 1.0, 1.91, 3, 0.9), 1, "waited 0.91 s")
	eq(ActionRules.nextComboIndex(1, 1.0, 1.9, 3, 0.9), 2, "waited exactly 0.9 s")
end)

test("lungeDelay ends the lunge `lead` seconds before the hit", function()
	near(ActionRules.lungeDelay(0.2, 0.07, 0.05), 0.08, "0.2 - 0.07 - 0.05")
	near(ActionRules.lungeDelay(0.2, 0.07, 0), 0.13, "no lead")
end)

test("lungeDelay never goes negative (can't start before the click)", function()
	eq(ActionRules.lungeDelay(0.1, 0.07, 0.1), 0, "clamped to 0")
end)

test("walkSpeed: attacking beats sprinting, sprinting beats walking", function()
	eq(ActionRules.walkSpeed(1.0, 1.2, 6, true, 16, 26), 6, "attacking while sprinting")
	eq(ActionRules.walkSpeed(1.3, 1.2, 6, true, 16, 26), 26, "attack over, still sprinting")
	eq(ActionRules.walkSpeed(1.3, 1.2, 6, false, 16, 26), 16, "attack over, walking")
end)

test("facingCos: ahead 1, beside 0, behind -1", function()
	near(ActionRules.facingCos(0, -1, 0, -5), 1, "ahead")
	near(ActionRules.facingCos(0, -1, 3, 0), 0, "beside")
	near(ActionRules.facingCos(0, -1, 0, 2), -1, "behind")
end)

test("facingCos: an attack from your own spot counts as ahead", function()
	eq(ActionRules.facingCos(0, -1, 0, 0), 1, "same spot")
end)

-- Block covers 75 degrees either side; parry window 0.2 s; block pressed at t = 10.
local MIN_COS = math.cos(math.rad(75))

test("guard: not blocking = None", function()
	eq(ActionRules.guard(false, 10, 10.05, 0.2, 1, MIN_COS), "None", "not blocking")
end)

test("guard: hit inside the parry window = Parry", function()
	eq(ActionRules.guard(true, 10, 10.05, 0.2, 1, MIN_COS), "Parry", "early")
	eq(ActionRules.guard(true, 10, 10.2, 0.2, 1, MIN_COS), "Parry", "exactly at the window's end")
end)

test("guard: hit after the parry window = Block", function()
	eq(ActionRules.guard(true, 10, 10.21, 0.2, 1, MIN_COS), "Block", "late")
end)

test("guard: hits from behind or far round the side ignore the block", function()
	eq(ActionRules.guard(true, 10, 11, 0.2, -1, MIN_COS), "None", "behind")
	eq(ActionRules.guard(true, 10, 11, 0.2, 0, MIN_COS), "None", "90 degrees off")
	eq(ActionRules.guard(true, 10, 11, 0.2, math.cos(math.rad(70)), MIN_COS), "Block", "70 degrees off")
end)

test("guard: NaN facing never blocks", function()
	eq(ActionRules.guard(true, 10, 10, 0.2, 0 / 0, MIN_COS), "None", "NaN")
end)

test("heavyCharge: grows with hold time and stops at 1", function()
	near(ActionRules.heavyCharge(5, 5, 1), 0, "tap")
	near(ActionRules.heavyCharge(5, 5.5, 1), 0.5, "half")
	near(ActionRules.heavyCharge(5, 9, 1), 1, "held long")
	near(ActionRules.heavyCharge(5, 4, 1), 0, "clock went backwards")
end)

test("heavyDamage: min at a tap, max at full charge", function()
	near(ActionRules.heavyDamage(12, 32, 0), 12, "tap")
	near(ActionRules.heavyDamage(12, 32, 0.5), 22, "half")
	near(ActionRules.heavyDamage(12, 32, 1), 32, "full")
	near(ActionRules.heavyDamage(12, 32, 0 / 0), 12, "NaN = tap")
end)

print(`{passed} passed, {failed} failed`)
if failed > 0 then
	error(`{failed} test(s) failed`)
end
