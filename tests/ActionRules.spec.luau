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

print(`{passed} passed, {failed} failed`)
if failed > 0 then
	error(`{failed} test(s) failed`)
end
