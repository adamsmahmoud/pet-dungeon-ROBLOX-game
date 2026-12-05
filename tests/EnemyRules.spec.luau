--!strict
--[[
	Lune tests for server/Core/EnemyRules:
	    lune run tests/EnemyRules.spec.luau
]]

local EnemyRules = require("../src/server/Core/EnemyRules")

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

-- A melee enemy with a dash, everything off cooldown at time 10. Each test changes
-- only what it's about.
local function situation(overrides: { [string]: any }): EnemyRules.Situation
	local s: { [string]: any } = {
		distance = 20,
		now = 10,
		attackReadyAt = 0,
		dashReadyAt = 0,
		shoutReadyAt = 0,
		attackRange = 5,
		retreatDistance = nil,
		dashMin = 12,
		dashMax = 30,
		petsInShout = 0,
	}
	for k, v in overrides do
		s[k] = v
	end
	return (s :: any) :: EnemyRules.Situation
end

print("EnemyRules")

test("no target = Idle (even with a shout ready and pets close)", function()
	local s = situation({ petsInShout = 2 })
	s.distance = nil
	eq(EnemyRules.decide(s), "Idle", "action")
end)

test("shout beats everything when ready and a pet is close", function()
	eq(EnemyRules.decide(situation({ distance = 3, petsInShout = 1 })), "Shout", "action")
end)

test("shout on cooldown is skipped", function()
	eq(EnemyRules.decide(situation({ distance = 3, petsInShout = 1, shoutReadyAt = 11 })), "Attack", "action")
end)

test("target in the dash band and dash ready = Dash", function()
	eq(EnemyRules.decide(situation({ distance = 20 })), "Dash", "action")
end)

test("dash band edges count (12 and 30)", function()
	eq(EnemyRules.decide(situation({ distance = 12 })), "Dash", "at min")
	eq(EnemyRules.decide(situation({ distance = 30 })), "Dash", "at max")
end)

test("beyond the dash band = Chase", function()
	eq(EnemyRules.decide(situation({ distance = 31 })), "Chase", "action")
end)

test("dash on cooldown = Chase", function()
	eq(EnemyRules.decide(situation({ distance = 20, dashReadyAt = 15 })), "Chase", "action")
end)

test("no dash ability = Chase", function()
	eq(EnemyRules.decide(situation({ distance = 20, dashMin = false, dashMax = false })), "Chase", "action")
end)

test("in range and attack ready = Attack", function()
	eq(EnemyRules.decide(situation({ distance = 5 })), "Attack", "action")
end)

test("in range, attack on cooldown, melee = Hold", function()
	eq(EnemyRules.decide(situation({ distance = 4, attackReadyAt = 12 })), "Hold", "action")
end)

test("ranged: target too close and attack on cooldown = Retreat", function()
	local s = situation({ distance = 8, attackRange = 34, retreatDistance = 14, attackReadyAt = 12 })
	eq(EnemyRules.decide(s), "Retreat", "action")
end)

test("ranged: too close but attack ready = Attack (shoots point-blank)", function()
	local s = situation({ distance = 8, attackRange = 34, retreatDistance = 14, dashMin = false, dashMax = false })
	eq(EnemyRules.decide(s), "Attack", "action")
end)

test("ranged: far enough, on cooldown = Hold", function()
	local s = situation({
		distance = 20,
		attackRange = 34,
		retreatDistance = 14,
		attackReadyAt = 12,
		dashMin = false,
		dashMax = false,
	})
	eq(EnemyRules.decide(s), "Hold", "action")
end)

test("scaledHealth: solo is the base", function()
	eq(EnemyRules.scaledHealth(110, 1, 0.6), 110, "health")
end)

test("scaledHealth: 2 players adds 60%", function()
	eq(EnemyRules.scaledHealth(110, 2, 0.6), 176, "health")
end)

test("scaledHealth: 0 players never goes below the base", function()
	eq(EnemyRules.scaledHealth(110, 0, 0.6), 110, "health")
end)

print(`{passed} passed, {failed} failed`)
if failed > 0 then
	error("EnemyRules tests failed")
end
