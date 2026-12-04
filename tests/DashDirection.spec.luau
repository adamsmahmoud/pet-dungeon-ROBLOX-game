--!strict
--[[
	Lune tests for shared/Core/DashDirection:
	    lune run tests/DashDirection.spec.luau
]]

local DashDirection = require("../src/shared/Core/DashDirection")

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

print("DashDirection")

test("the four keys map to the four animations", function()
	eq(DashDirection.clipFor(0, -1, "Front"), "Front", "W")
	eq(DashDirection.clipFor(0, 1, "Front"), "Back", "S")
	eq(DashDirection.clipFor(-1, 0, "Front"), "Left", "A")
	eq(DashDirection.clipFor(1, 0, "Front"), "Right", "D")
end)

test("exact diagonals use the forward/back animation", function()
	eq(DashDirection.clipFor(-0.707, -0.707, "Front"), "Front", "W+A")
	eq(DashDirection.clipFor(0.707, 0.707, "Front"), "Back", "S+D")
end)

test("mostly-sideways angles use the side animation", function()
	eq(DashDirection.clipFor(-0.9, -0.3, "Front"), "Left", "left, a bit forward")
end)

test("no input uses the configured default", function()
	eq(DashDirection.clipFor(0, 0, "Front"), "Front", "default Front")
	eq(DashDirection.clipFor(0.01, 0, "Back"), "Back", "inside dead zone")
end)

local function near(actual: number, expected: number, what: string)
	if math.abs(actual - expected) > 1e-6 then
		error(`{what}: expected {expected}, got {actual}`, 2)
	end
end

test("aroundTarget: forward goes straight at the target", function()
	local x, z = DashDirection.aroundTarget(0, -1, 0, -10, 0) -- target straight ahead (-Z)
	near(x, 0, "x")
	near(z, -1, "z")
end)

test("aroundTarget: left is 90 degrees left of the target direction", function()
	-- Target ahead at -Z: left is -X.
	local x, z = DashDirection.aroundTarget(-1, 0, 0, -10, 0)
	near(x, -1, "x")
	near(z, 0, "z")
	-- Target to the east (+X): facing east, left is north (-Z).
	x, z = DashDirection.aroundTarget(-1, 0, 10, 0, 0)
	near(x, 0, "x (east)")
	near(z, -1, "z (east)")
end)

test("aroundTarget: left stays perpendicular as the target direction turns", function()
	-- Whatever the angle to the target, a left dash never has a backward part.
	for angle = 0, 350, 10 do
		local tx, tz = math.cos(math.rad(angle)), math.sin(math.rad(angle))
		local x, z = DashDirection.aroundTarget(-1, 0, tx, tz, 0)
		near(x * tx + z * tz, 0, `toward-target part at {angle} deg`)
	end
end)

test("aroundTarget: a whole left dash in frame-sized steps keeps its distance", function()
	-- Simulate the real dash: 72 studs/s for 0.17 s at 60 frames/s, 8 studs from the target.
	local px, pz = 0, 0
	local tx, tz = 0, -8
	local step = 72 / 60
	for _ = 1, 10 do
		local x, z = DashDirection.aroundTarget(-1, 0, tx - px, tz - pz, step)
		-- Never any part moving away from the target.
		local toX, toZ = tx - px, tz - pz
		local d = math.sqrt(toX * toX + toZ * toZ)
		if (x * toX + z * toZ) / d < -1e-9 then
			error("a step moved away from the target")
		end
		px, pz = px + x * step, pz + z * step
	end
	local final = math.sqrt((tx - px) ^ 2 + (tz - pz) ^ 2)
	if math.abs(final - 8) > 0.05 then
		error(`distance drifted from 8 to {final}`)
	end
end)

test("aroundTarget: drift beyond the start distance is steered back in", function()
	-- 9 studs away but the dash started at 8: the step must point partly toward the target.
	local x, z = DashDirection.aroundTarget(-1, 0, 0, -9, 1.2, 8)
	if z >= -0.1 then
		error(`expected a clear pull toward the target (-Z), got z = {z}`)
	end
	-- Still mostly sideways.
	if x > -0.8 then
		error(`expected mostly left, got x = {x}`)
	end
end)

test("aroundTarget: drift correction still keeps distance when the physics lags", function()
	-- Fake physics that pushes every step 0.09 studs outward (what the playtest showed).
	local px, pz = 0, 0
	local step = 1.2
	for _ = 1, 10 do
		local x, z = DashDirection.aroundTarget(-1, 0, -px, -8 - pz, step, 8)
		px, pz = px + x * step, pz + z * step
		local d = math.sqrt(px * px + (pz + 8) ^ 2)
		px, pz = px * (d + 0.09) / d, -8 + (pz + 8) * (d + 0.09) / d
	end
	local final = math.sqrt(px * px + (pz + 8) ^ 2)
	if math.abs(final - 8) > 0.15 then
		error(`distance drifted from 8 to {final}`)
	end
end)

test("aroundTarget: back goes straight away from the target", function()
	local x, z = DashDirection.aroundTarget(0, 1, 10, 0, 1.2)
	near(x, -1, "x")
	near(z, 0, "z")
end)

print(`\n{passed} passed, {failed} failed`)
if failed > 0 then
	error(`{failed} test(s) failed`)
end
