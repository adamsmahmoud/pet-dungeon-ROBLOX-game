--!strict
--[[
	Lune tests for server/Core/RateLimit (runs on the PC, no Studio needed):
	    lune run tests/RateLimit.spec.luau
]]

local RateLimit = require("../src/server/Core/RateLimit")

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

local SETTINGS = { Burst = 3, PerSecond = 2 }

print("RateLimit")

test("a full bucket allows Burst requests at once, then refuses", function()
	local l = RateLimit.new(SETTINGS)
	eq(RateLimit.allow(l, "a", 0), true, "1st")
	eq(RateLimit.allow(l, "a", 0), true, "2nd")
	eq(RateLimit.allow(l, "a", 0), true, "3rd")
	eq(RateLimit.allow(l, "a", 0), false, "4th (bucket empty)")
end)

test("tokens refill over time at PerSecond", function()
	local l = RateLimit.new(SETTINGS)
	for _ = 1, 3 do
		RateLimit.allow(l, "a", 0)
	end
	eq(RateLimit.allow(l, "a", 0.25), false, "0.25 s = half a token")
	eq(RateLimit.allow(l, "a", 0.5), true, "0.5 s = one token")
end)

test("refill never goes above Burst", function()
	local l = RateLimit.new(SETTINGS)
	RateLimit.allow(l, "a", 0)
	-- A long idle refills to Burst (3), not to 3 + 100 * 2.
	local allowed = 0
	for _ = 1, 10 do
		if RateLimit.allow(l, "a", 100) then
			allowed += 1
		end
	end
	eq(allowed, 3, "allowed after long idle")
end)

test("spamming every frame is mostly refused", function()
	local l = RateLimit.new(SETTINGS)
	local allowed = 0
	for frame = 0, 59 do -- one second at 60 fps
		if RateLimit.allow(l, "a", frame / 60) then
			allowed += 1
		end
	end
	-- At most Burst (3) + one second of refill (2) = 5, out of 60 tries. A range, not
	-- an exact number, because float rounding can land a refill a frame early or late.
	if allowed < 3 or allowed > 5 then
		error(`allowed in one spammed second: expected 3 to 5, got {allowed}`)
	end
end)

test("each key has its own bucket", function()
	local l = RateLimit.new(SETTINGS)
	for _ = 1, 3 do
		RateLimit.allow(l, "a", 0)
	end
	eq(RateLimit.allow(l, "a", 0), false, "a is empty")
	eq(RateLimit.allow(l, "b", 0), true, "b is untouched")
end)

test("forget resets a key", function()
	local l = RateLimit.new(SETTINGS)
	for _ = 1, 3 do
		RateLimit.allow(l, "a", 0)
	end
	RateLimit.forget(l, "a")
	eq(RateLimit.allow(l, "a", 0), true, "fresh bucket after forget")
end)

print(`\n{passed} passed, {failed} failed`)
if failed > 0 then
	error(`{failed} test(s) failed`)
end
