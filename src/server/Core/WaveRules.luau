--!strict
--[[
	WaveRules (server pure logic): what each wave contains, gold, and the perk rolls
	(EXPERIMENT, wave arena).

	In server/Core, not shared, because perk rolls are loot rolls: players never download
	this file (the perk names and odds themselves are in shared WaveConfig, like published
	drop rates).

	Pure: randomness comes in as a `rand` function returning a number in [0, 1), so tests
	can pass a fixed sequence and get the same result every time.
]]

-- Pack = how many appear together each time this entry is drawn (default 1); MaxPerWave
-- = at most this many draws per wave (e.g. 1 for a mini-boss; default no limit).
export type RosterEntry = { Id: string, FromWave: number, Weight: number, Pack: number?, MaxPerWave: number? }

export type WaveSettings = {
	BaseEnemies: number,
	EnemiesPerWave: number,
	MaxEnemies: number,
	HealthPerWave: number,
	BossEvery: number,
	BossWaveEnemyFraction: number,
	BossId: string,
	Roster: { RosterEntry },
}

-- Perks are passed in as two plain maps (built once from WaveConfig.Perks):
--   rarities: perk id -> rarity name ("Common", ...)
--   perkStats: perk id -> { stat name -> amount }

local WaveRules = {}

-- Is wave `wave` a boss wave?
function WaveRules.isBossWave(wave: number, bossEvery: number): boolean
	return bossEvery > 0 and wave % bossEvery == 0
end

-- How many normal enemies wave `wave` has.
function WaveRules.enemyCount(wave: number, s: WaveSettings): number
	local count = math.min(s.BaseEnemies + s.EnemiesPerWave * wave, s.MaxEnemies)
	if WaveRules.isBossWave(wave, s.BossEvery) then
		count = math.max(math.floor(count * s.BossWaveEnemyFraction), 1)
	end
	return count
end

-- Enemy multiplier for wave `wave` (wave 1 = 1), growing by `perWave` each wave. Used
-- for health (HealthPerWave) and damage (DamagePerWave).
function WaveRules.healthMultiplier(wave: number, perWave: number): number
	return 1 + perWave * math.max(wave - 1, 0)
end

-- Picks one entry from `weights` (a list of numbers > 0) with a roll in [0, 1).
-- Returns its index.
function WaveRules.weightedIndex(weights: { number }, roll: number): number
	local total = 0
	for _, w in weights do
		total += w
	end
	local point = roll * total
	for i, w in weights do
		point -= w
		if point < 0 then
			return i
		end
	end
	return #weights -- roll == 1 edge case (or rounding): the last one
end

-- The enemy type ids for wave `wave`: the boss first on boss waves, then the normal
-- enemies drawn by weight from those unlocked by this wave. A Pack entry adds its whole
-- pack per draw (every member counts towards enemyCount, so a pack may overshoot it by
-- up to Pack - 1). An entry that reached its MaxPerWave drops out of later draws.
function WaveRules.spawnList(wave: number, s: WaveSettings, rand: () -> number): { string }
	local list: { string } = {}
	if WaveRules.isBossWave(wave, s.BossEvery) then
		table.insert(list, s.BossId)
	end
	local entries: { RosterEntry } = {}
	for _, entry in s.Roster do
		if wave >= entry.FromWave and entry.Weight > 0 then
			table.insert(entries, entry)
		end
	end
	local draws: { [RosterEntry]: number } = {}
	local count = WaveRules.enemyCount(wave, s)
	local added = 0
	while added < count do
		-- Only entries still under their per-wave limit can be drawn.
		local open: { RosterEntry } = {}
		local weights: { number } = {}
		for _, entry in entries do
			local limit = entry.MaxPerWave
			if limit == nil or (draws[entry] or 0) < limit then
				table.insert(open, entry)
				table.insert(weights, entry.Weight)
			end
		end
		if #open == 0 then
			break
		end
		local entry = open[WaveRules.weightedIndex(weights, rand())]
		draws[entry] = (draws[entry] or 0) + 1
		local pack = entry.Pack or 1
		for _ = 1, pack do
			table.insert(list, entry.Id)
		end
		added += pack
	end
	return list
end

-- Gold for clearing wave `wave`, with the Gold perk total (0.15 = +15%). Whole number.
function WaveRules.goldForWave(wave: number, base: number, perWave: number, goldBonus: number): number
	return math.floor((base + perWave * wave) * (1 + goldBonus))
end

-- `count` perk ids for one offer. Each card rolls a rarity first (by `rarityWeights`),
-- then a perk of that rarity not already on the table. If a rarity has run out of
-- unused perks, it falls back to any unused perk.
function WaveRules.rollOffer(
	rarities: { [string]: string },
	rarityOrder: { string },
	rarityWeights: { [string]: number },
	count: number,
	rand: () -> number
): { string }
	-- Sorted ids, so the same rolls always give the same perks (pairs() order is random).
	local allIds: { string } = {}
	for id in rarities do
		table.insert(allIds, id)
	end
	table.sort(allIds)

	local weights: { number } = {}
	for _, rarity in rarityOrder do
		table.insert(weights, rarityWeights[rarity] or 0) -- a rarity with no weight never rolls
	end

	local offer: { string } = {}
	for _ = 1, math.min(count, #allIds) do
		local rarity = rarityOrder[WaveRules.weightedIndex(weights, rand())]
		local pool: { string } = {}
		for _, id in allIds do
			if rarities[id] == rarity and not table.find(offer, id) then
				table.insert(pool, id)
			end
		end
		-- That rarity ran out: any unused perk of a rarity that CAN roll (so a crate with
		-- Common at weight 0 never falls back to a Common)...
		if #pool == 0 then
			for _, id in allIds do
				if (rarityWeights[rarities[id]] or 0) > 0 and not table.find(offer, id) then
					table.insert(pool, id)
				end
			end
		end
		-- ...and only if those are gone too, any unused perk at all.
		if #pool == 0 then
			for _, id in allIds do
				if not table.find(offer, id) then
					table.insert(pool, id)
				end
			end
		end
		table.insert(offer, pool[math.floor(rand() * #pool) + 1] or pool[#pool])
	end
	return offer
end

-- One shop visit's stock: every `always` id first, then `slots` ids rolled from
-- `rarities` (id -> rarity, the items that CAN be rolled) exactly like a perk offer:
-- a rarity per slot by `weights`, then an item of it not already in the stock.
function WaveRules.rollShopStock(
	always: { string },
	rarities: { [string]: string },
	rarityOrder: { string },
	weights: { [string]: number },
	slots: number,
	rand: () -> number
): { string }
	local stock = table.clone(always)
	for _, id in WaveRules.rollOffer(rarities, rarityOrder, weights, slots, rand) do
		table.insert(stock, id)
	end
	return stock
end

-- The time ran out: which card (index) to pick for the player. The rarest card wins;
-- if several share the best rarity, one of them at random.
function WaveRules.autoPick(
	offer: { string },
	rarities: { [string]: string },
	rarityOrder: { string },
	rand: () -> number
): number
	local bestRank = -1
	local best: { number } = {}
	for i, id in offer do
		local rank = table.find(rarityOrder, rarities[id]) or 0
		if rank > bestRank then
			bestRank = rank
			best = { i }
		elseif rank == bestRank then
			table.insert(best, i)
		end
	end
	return best[math.floor(rand() * #best) + 1] or best[#best] or 1
end

-- A player's perk totals: `base` (every stat at 0) plus each picked perk's stats.
-- Stat names not in `base` are ignored. Returns a new table; `base` is not changed.
function WaveRules.totalStats(
	base: { [string]: number },
	picked: { string },
	perkStats: { [string]: { [string]: number } }
): { [string]: number }
	local totals = table.clone(base)
	for _, id in picked do
		local stats = perkStats[id]
		if stats then
			for stat, amount in stats do
				local current = totals[stat]
				if current ~= nil then
					totals[stat] = current + amount
				end
			end
		end
	end
	return totals
end

-- Is there a shop after wave `wave`? (every `every`-th wave; 0 or less = never)
function WaveRules.isShopWave(wave: number, every: number): boolean
	return every > 0 and wave > 0 and wave % every == 0
end

-- What a shop item costs after it has been bought `bought` times already.
function WaveRules.shopPrice(price: number, growth: number, bought: number): number
	return price + growth * bought
end

-- Can a player with `gold` buy an item costing `price` that they've bought `bought` of
-- (at most `maxBuys`)? The second value says why not: "SoldOut" or "NoGold".
function WaveRules.canBuy(gold: number, price: number, bought: number, maxBuys: number): (boolean, string?)
	if bought >= maxBuys then
		return false, "SoldOut"
	end
	if not (gold >= price) then -- written this way so NaN is "no"
		return false, "NoGold"
	end
	return true, nil
end

return WaveRules
