--!strict
--[[
	Lune tests for server/Core/WaveRules:
	    lune run tests/WaveRules.spec.luau
]]

local WaveRules = require("../src/server/Core/WaveRules")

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

-- A fake random source that returns these numbers in turn, then repeats the last one.
local function sequence(values: { number }): () -> number
	local i = 0
	return function()
		i = math.min(i + 1, #values)
		return values[i]
	end
end

local SETTINGS: WaveRules.WaveSettings = {
	BaseEnemies = 4,
	EnemiesPerWave = 2,
	MaxEnemies = 30,
	HealthPerWave = 0.12,
	BossEvery = 5,
	BossWaveEnemyFraction = 0.5,
	BossId = "Warden",
	Roster = {
		{ Id = "Brute", FromWave = 1, Weight = 6 },
		{ Id = "Caster", FromWave = 3, Weight = 3 },
		{ Id = "Warcaller", FromWave = 6, Weight = 2 },
	},
}

local RARITIES: { [string]: string } = {
	C1 = "Common",
	C2 = "Common",
	R1 = "Rare",
	E1 = "Epic",
	L1 = "Legendary",
}
local PERK_STATS: { [string]: { [string]: number } } = {
	C1 = { Damage = 0.1 },
	C2 = { MagSize = 6 },
	R1 = { FireRate = 0.2 },
	E1 = { Damage = 0.2, MagSize = 15 },
	L1 = { Pierce = 2 },
}
local ORDER = { "Common", "Rare", "Epic", "Legendary" }
local WEIGHTS = { Common = 60, Rare = 27, Epic = 10, Legendary = 3 }

print("WaveRules")

test("enemy count grows by 2 a wave", function()
	eq(WaveRules.enemyCount(1, SETTINGS), 6, "wave 1")
	eq(WaveRules.enemyCount(4, SETTINGS), 12, "wave 4")
end)

test("enemy count is capped", function()
	eq(WaveRules.enemyCount(101, SETTINGS), 30, "wave 101") -- not a boss wave (101 % 5 ~= 0)
end)

test("boss waves have half the normal enemies", function()
	eq(WaveRules.isBossWave(5, 5), true, "5 is a boss wave")
	eq(WaveRules.isBossWave(6, 5), false, "6 is not")
	eq(WaveRules.enemyCount(5, SETTINGS), 7, "wave 5: floor(14 * 0.5)")
end)

test("health grows 12% a wave, wave 1 is normal", function()
	near(WaveRules.healthMultiplier(1, 0.12), 1, "wave 1")
	near(WaveRules.healthMultiplier(11, 0.12), 2.2, "wave 11")
end)

test("weighted pick lands in the right bucket", function()
	eq(WaveRules.weightedIndex({ 6, 3, 2 }, 0), 1, "start")
	eq(WaveRules.weightedIndex({ 6, 3, 2 }, 0.6), 2, "6.6 of 11 = second")
	eq(WaveRules.weightedIndex({ 6, 3, 2 }, 0.99), 3, "end")
	eq(WaveRules.weightedIndex({ 6, 3, 2 }, 1), 3, "edge")
end)

test("wave 1 is only Brutes (others aren't unlocked yet)", function()
	local list = WaveRules.spawnList(1, SETTINGS, sequence({ 0.99 }))
	eq(#list, 6, "count")
	for _, id in list do
		eq(id, "Brute", "type")
	end
end)

test("a boss wave starts with the boss", function()
	local list = WaveRules.spawnList(5, SETTINGS, sequence({ 0 }))
	eq(list[1], "Warden", "boss first")
	eq(#list, 8, "boss + 7")
end)

test("later waves can draw unlocked types", function()
	local list = WaveRules.spawnList(6, SETTINGS, sequence({ 0.99 }))
	eq(list[1], "Warcaller", "highest roll = last unlocked type")
end)

test("a pack entry adds its whole pack per draw", function()
	local settings = table.clone(SETTINGS)
	settings.Roster = { { Id = "Nibbler", FromWave = 1, Weight = 1, Pack = 4 } }
	local list = WaveRules.spawnList(1, settings, sequence({ 0 }))
	-- wave 1 wants 6: two packs of 4 = 8 (overshoot of up to Pack - 1 allowed)
	eq(#list, 8, "two packs")
end)

test("MaxPerWave stops an entry after its limit", function()
	local settings = table.clone(SETTINGS)
	settings.Roster = {
		{ Id = "HiveMother", FromWave = 1, Weight = 100, MaxPerWave = 1 },
		{ Id = "Brute", FromWave = 1, Weight = 1 },
	}
	local list = WaveRules.spawnList(1, settings, sequence({ 0 }))
	local mothers = 0
	for _, id in list do
		if id == "HiveMother" then
			mothers += 1
		end
	end
	eq(mothers, 1, "one mother")
	eq(#list, 6, "rest are Brutes")
end)

test("gold per wave with the Gold perk", function()
	eq(WaveRules.goldForWave(1, 25, 5, 0), 30, "wave 1")
	eq(WaveRules.goldForWave(4, 25, 5, 0.15), 51, "wave 4 +15%: floor(45 * 1.15)")
end)

test("an offer has no duplicate perks", function()
	-- Every roll 0 = always Common, always the first Common left.
	local offer = WaveRules.rollOffer(RARITIES, ORDER, WEIGHTS, 3, sequence({ 0 }))
	eq(#offer, 3, "three cards")
	eq(offer[1], "C1", "first common")
	eq(offer[2], "C2", "second common")
	-- Commons ran out: falls back to any unused perk (sorted: E1 first).
	eq(offer[3], "E1", "fallback")
end)

test("a high rarity roll gives a legendary", function()
	local offer = WaveRules.rollOffer(RARITIES, ORDER, WEIGHTS, 1, sequence({ 0.999, 0 }))
	eq(offer[1], "L1", "legendary")
end)

test("time out picks the rarest card", function()
	eq(WaveRules.autoPick({ "C1", "L1", "R1" }, RARITIES, ORDER, sequence({ 0 })), 2, "legendary")
end)

test("time out picks randomly between equally rare cards", function()
	eq(WaveRules.autoPick({ "C1", "C2", "R1" }, RARITIES, ORDER, sequence({ 0 })), 3, "single best")
	eq(WaveRules.autoPick({ "C1", "C2" }, RARITIES, ORDER, sequence({ 0 })), 1, "tie, low roll")
	eq(WaveRules.autoPick({ "C1", "C2" }, RARITIES, ORDER, sequence({ 0.9 })), 2, "tie, high roll")
end)

test("perk totals add up and stack", function()
	local base = { Damage = 0, MagSize = 0, Pierce = 0 }
	local totals = WaveRules.totalStats(base, { "C1", "E1", "C1" }, PERK_STATS)
	near(totals.Damage, 0.4, "damage")
	eq(totals.MagSize, 15, "mag")
	eq(totals.Pierce, 0, "pierce untouched")
	eq(base.Damage, 0, "base not changed")
end)

test("the shop comes after every 5th wave", function()
	eq(WaveRules.isShopWave(5, 5), true, "5")
	eq(WaveRules.isShopWave(10, 5), true, "10")
	eq(WaveRules.isShopWave(4, 5), false, "4")
	eq(WaveRules.isShopWave(0, 5), false, "0: before any wave")
	eq(WaveRules.isShopWave(5, 0), false, "every 0 = never")
end)

test("shop prices grow with each purchase", function()
	eq(WaveRules.shopPrice(80, 40, 0), 80, "first")
	eq(WaveRules.shopPrice(80, 40, 2), 160, "third")
	eq(WaveRules.shopPrice(40, 0, 7), 40, "no growth")
end)

test("buying needs gold and stock", function()
	eq(WaveRules.canBuy(100, 80, 0, 5), true, "enough")
	eq(WaveRules.canBuy(80, 80, 0, 5), true, "exactly enough")
	local ok, why = WaveRules.canBuy(79, 80, 0, 5)
	eq(ok, false, "short")
	eq(why, "NoGold", "reason")
	ok, why = WaveRules.canBuy(999, 80, 5, 5)
	eq(ok, false, "sold out")
	eq(why, "SoldOut", "sold-out reason wins")
	eq(WaveRules.canBuy(0 / 0, 80, 0, 5), false, "NaN gold")
end)

test("a crate never offers a common", function()
	local weights = { Common = 0, Rare = 70, Epic = 24, Legendary = 6 }
	for _, roll in { 0, 0.3, 0.99 } do
		local offer = WaveRules.rollOffer(RARITIES, ORDER, weights, 2, sequence({ roll }))
		for _, id in offer do
			if RARITIES[id] == "Common" then
				error(`roll {roll} gave a common ({id})`)
			end
		end
	end
end)

test("shop stock: always items first, then rolled items without repeats", function()
	-- Rolls of 0 = always Common, always the first Common left.
	local stock = WaveRules.rollShopStock({ "Med" }, RARITIES, ORDER, WEIGHTS, 2, sequence({ 0 }))
	eq(#stock, 3, "1 always + 2 rolled")
	eq(stock[1], "Med", "always item first")
	eq(stock[2], "C1", "first common")
	eq(stock[3], "C2", "second common, not C1 again")
end)

test("shop stock: a high roll can bring a legendary", function()
	local stock = WaveRules.rollShopStock({}, RARITIES, ORDER, WEIGHTS, 1, sequence({ 0.999, 0 }))
	eq(stock[1], "L1", "legendary")
end)

print(`{passed} passed, {failed} failed`)
if failed > 0 then
	error("WaveRules tests failed")
end
