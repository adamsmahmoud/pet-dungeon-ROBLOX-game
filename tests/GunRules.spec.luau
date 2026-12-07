--!strict
--[[
	Lune tests for shared/Core/GunRules:
	    lune run tests/GunRules.spec.luau
]]

local GunRules = require("../src/shared/Core/GunRules")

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
	if math.abs(actual - expected) > 1e-6 then
		error(`{what}: expected {expected}, got {actual}`, 2)
	end
end

print("GunRules")

test("8 bullets per second = 0.125 s apart", function()
	near(GunRules.interval(8), 0.125, "interval")
end)

test("can't fire with an empty magazine", function()
	eq(GunRules.canFire(10, 0, 0.125, 0, 0, 1), false, "empty")
end)

test("can't fire while reloading", function()
	eq(GunRules.canFire(10, 0, 0.125, 30, 10.5, 1), false, "reloading")
end)

test("can fire again once the reload is over", function()
	eq(GunRules.canFire(10.5, 0, 0.125, 30, 10.5, 1), true, "reload done")
end)

test("a second bullet too soon is refused", function()
	eq(GunRules.canFire(10.1, 10, 0.125, 29, 0, 1), false, "too soon")
end)

test("the server's tolerance accepts a slightly early bullet", function()
	-- 0.1 s apart is under 0.125, but over 0.125 * 0.7 = 0.0875
	eq(GunRules.canFire(10.1, 10, 0.125, 29, 0, 0.7), true, "lag slack")
end)

test("plain body shot", function()
	near(GunRules.shotDamage(14, 0, false, 1.5, 1, 5, 0), 14, "damage")
end)

test("damage bonus and headshot stack", function()
	-- 14 * 1.1 * 1.5
	near(GunRules.shotDamage(14, 0.1, true, 1.5, 1, 5, 0), 23.1, "damage")
end)

test("every 5th bullet gets the Fifth Shot bonus", function()
	near(GunRules.shotDamage(10, 0, false, 1.5, 5, 5, 2), 30, "5th")
	near(GunRules.shotDamage(10, 0, false, 1.5, 10, 5, 2), 30, "10th")
	near(GunRules.shotDamage(10, 0, false, 1.5, 4, 5, 2), 10, "4th")
end)

test("no Fifth Shot perk = no bonus on the 5th bullet", function()
	near(GunRules.shotDamage(10, 0, false, 1.5, 5, 5, 0), 10, "no perk")
end)

test("hip spread = hip angle + bloom", function()
	near(GunRules.spreadAngle(1, false, false, 1.2, 0.3, 1, 0.5, 0), 2.2, "hip")
end)

test("aiming = small angle and half the bloom", function()
	near(GunRules.spreadAngle(1, true, false, 1.2, 0.3, 1, 0.5, 0), 0.8, "aim")
end)

test("moving widens the spread", function()
	near(GunRules.spreadAngle(0, false, true, 1.2, 0.3, 1, 0.5, 0), 2.2, "moving")
end)

test("Steady Aim perk tightens it, never below 0", function()
	near(GunRules.spreadAngle(0, false, false, 1.2, 0.3, 1, 0.5, -0.15), 1.02, "perk")
	near(GunRules.spreadAngle(0, false, false, 1.2, 0.3, 1, 0.5, -2), 0, "floor")
end)

test("bloom grows per shot up to the max and shrinks over time", function()
	near(GunRules.addBloom(2.9, 0.35, 3), 3, "capped")
	near(GunRules.decayBloom(1, 6, 0.1), 0.4, "decay")
	near(GunRules.decayBloom(0.2, 6, 0.1), 0, "floor")
end)

test("spread offset stays inside the cone", function()
	for _, r in { 0, 0.25, 0.5, 0.999 } do
		local right, up = GunRules.spreadOffset(2, r, r)
		local size = math.sqrt(right * right + up * up)
		if size > math.rad(2) + 1e-9 then
			error(`offset {size} is outside the 2 degree cone`)
		end
	end
	local right, up = GunRules.spreadOffset(0, 0.7, 0.3)
	near(right, 0, "no spread right")
	near(up, 0, "no spread up")
end)

test("reload speed perk shortens the reload", function()
	near(GunRules.reloadTime(1.8, 0), 1.8, "base")
	near(GunRules.reloadTime(1.8, 0.5), 1.2, "50% faster")
end)

print(`{passed} passed, {failed} failed`)
if failed > 0 then
	error("GunRules tests failed")
end
