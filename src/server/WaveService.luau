--!strict
--[[
	WaveService (server): the wave survival arena (EXPERIMENT 2026-12-06, not final).

	The map is HAND-BUILT in Studio (user's choice: a big grass meadow with rocks) and
	saved in the place file, not in git. This service finds it by name on start:

	  Workspace.Arena (Folder)
	    StartPad     Part   in the hub: step on it to start a wave run (countdown first)
	    LobbyReturn  Part   in the hub: where players are sent when the run ends
	    PlayerSpawn  Part   in the meadow: where the party appears (and comes back each wave)
	    EnemySpawns  Folder of Parts (invisible markers on the ground) where enemies appear

	A run (one at a time; everyone on the pad joins):
	  1. Countdown, then the party is teleported into the meadow. Each member gets the
	     rifle (GunService; melee and lock-on are off while the Player attribute InArena is
	     true) and their pets enter arena mode (PetService.setArena: tougher pets).
	  2. Wave N: its enemies (Core/WaveRules) appear at markers away from the players and
	     hunt them across the whole meadow. Every 5th wave adds the Stone Warden.
	  3. Wave cleared: every member gets gold and an offer of 3 random perks. They have
	     PerkPickTime seconds to pick; then the best rarity is picked for them. Surviving
	     pets are healed. When everyone has picked (or time is up), a short pause, then N+1.
	  4. Shop (every ShopEvery-th wave, after the pick): the merchant stall
	     (ServerStorage.ShopStall, a model built in Studio at its spot next to PlayerSpawn)
	     is moved into Workspace.Arena for ShopTime seconds. Downed members come back for
	     it. Walking up to it shows a ProximityPrompt that opens the shop on the client;
	     buying is RequestBuyItem, checked here (in the shop phase, close to the stall,
	     enough gold, not sold out). Everyone pressing Ready (RequestShopReady) closes it
	     early. Clients animate the stall rising and sinking (ShopController).
	A member who dies is "down": their new character waits far above the arena (anchored,
	  Player attribute Spectating = true, enemies ignore them) while their camera watches a
	  teammate, and they're brought back at the start of the next wave. When every member
	  is down at the same time, the run fails: everyone gets the results screen (waves
	  survived) and goes back to the hub.

	Gold lives only inside the run (not saved). It buys pet revives (RequestRevivePet).
	G (RequestRecallPets) stows / sends out your pets, with a cooldown.

	Requests from clients: RequestPickPerk, RequestRevivePet, RequestRecallPets,
	RequestBuyItem, RequestShopReady. Each is
	type-checked, rate-limited and checked against the server's own state.
]]

local Players = game:GetService("Players")
local ReplicatedStorage = game:GetService("ReplicatedStorage")
local RunService = game:GetService("RunService")
local ServerStorage = game:GetService("ServerStorage")
local Workspace = game:GetService("Workspace")

local Shared = ReplicatedStorage:WaitForChild("Shared")
local Net = require(Shared:WaitForChild("Net"))
local Tags = require(Shared:WaitForChild("Tags"))
local Config = Shared:WaitForChild("Config")
local NetConfig = require(Config:WaitForChild("NetConfig"))
local WaveConfig = require(Config:WaitForChild("WaveConfig"))

local Core = script.Parent:WaitForChild("Core")
local RateLimit = require(Core:WaitForChild("RateLimit"))
local WaveRules = require(Core:WaitForChild("WaveRules"))
local EnemyService = require(script.Parent:WaitForChild("EnemyService"))
local GunService = require(script.Parent:WaitForChild("GunService"))
local PetService = require(script.Parent:WaitForChild("PetService"))

-- Non-gameplay constants.
local ARENA_NAME = "Arena"
local GROUP_PREFIX = "Wave" -- EnemyService group names: "Wave1", "Wave2", ...
local TELEPORT_HEIGHT = 3 -- studs above a marker part, so feet land on the floor
local TELEPORT_SPACING = 4 -- studs between party members placed on one marker
local SPECTATE_HEIGHT = 400 -- studs above PlayerSpawn where downed players wait (out of sight)
local STATE_SEND_INTERVAL = 0.2 -- seconds: most often a member's WaveState is resent
local MAX_UID_LENGTH = 64 -- a pet uid is a 36-character GUID; anything longer is junk
local STALL_NAME = "ShopStall" -- the stall model in ServerStorage (built in Studio)
local MAX_ITEM_ID_LENGTH = 32

type Phase = "Disabled" | "Idle" | "Countdown" | "Starting" | "Wave" | "Picking" | "Shopping" | "NextWave"

type Member = {
	player: Player,
	gold: number,
	perks: { string }, -- perk ids picked, in order (repeats allowed: they stack)
	stats: WaveConfig.PerkStats, -- totals of `perks`
	down: boolean, -- died this wave: spectating until the next one
	offer: { string }?, -- the perk cards on the table right now (nil = none)
	lastStateKey: string, -- the WaveState last sent (only resend when it changes)
	lastStateAt: number,
	recallReadyAt: number,
	bought: { [string]: number }, -- shop item id -> times bought this run
	shopStats: { string }, -- Stats-kind items bought, one entry per purchase (they stack)
	ready: boolean, -- pressed Ready in this shop
}

local WaveService = {}

local phase: Phase = "Disabled"
local pad: BasePart
local lobbyReturn: BasePart
local playerSpawn: BasePart
local enemySpawns: { BasePart } = {}
local arenaFolder: Instance
local stall: Model? = nil -- nil = no stall built: the shop is skipped
local shopStock: { string } = {} -- item ids on sale in the shop that's open (rolled per visit)
local members: { [Player]: Member } = {}
local wave = 0 -- the current (or last started) wave
local cleared = 0 -- waves fully cleared this run
local phaseEndsAt = 0
local runStartedAt = 0
local lastBusyNotice: { [Player]: number } = {}
local random = Random.new()
local function rand(): number
	return random:NextNumber()
end

local limiters: { [string]: RateLimit.Limiter } = {
	RequestPickPerk = RateLimit.new(NetConfig.RateLimit.RequestPickPerk),
	RequestRevivePet = RateLimit.new(NetConfig.RateLimit.RequestRevivePet),
	RequestRecallPets = RateLimit.new(NetConfig.RateLimit.RequestRecallPets),
	RequestBuyItem = RateLimit.new(NetConfig.RateLimit.RequestBuyItem),
	RequestShopReady = RateLimit.new(NetConfig.RateLimit.RequestShopReady),
}

-- Every perk stat at 0: a fresh player's totals.
local ZERO_STATS: WaveConfig.PerkStats = {
	Damage = 0,
	FireRate = 0,
	ReloadSpeed = 0,
	MagSize = 0,
	Spread = 0,
	Headshot = 0,
	PetDamage = 0,
	PetHealth = 0,
	Gold = 0,
	NthShot = 0,
	KillHeal = 0,
	Pierce = 0,
	KillExplode = 0,
}

-- WaveConfig.Perks as the two plain maps WaveRules works with (id -> rarity, id -> stats).
local PERK_RARITIES: { [string]: string } = {}
local PERK_STATS: { [string]: { [string]: number } } = {}
for id, perk in WaveConfig.Perks do
	PERK_RARITIES[id] = perk.Rarity
	PERK_STATS[id] = perk.Stats
end

-- Shop items by id, and the Stats items as the plain map WaveRules.totalStats works with.
local SHOP_ITEMS: { [string]: WaveConfig.ShopItem } = {}
local SHOP_STATS: { [string]: { [string]: number } } = {}
-- For the stock roll: the Always items, and the rest by rarity (WaveRules.rollShopStock).
local SHOP_ALWAYS: { string } = {}
local SHOP_RARITIES: { [string]: string } = {}
for _, item in WaveConfig.ShopItems do
	SHOP_ITEMS[item.Id] = item
	SHOP_STATS[item.Id] = item.Stats
	if item.Always then
		table.insert(SHOP_ALWAYS, item.Id)
	else
		SHOP_RARITIES[item.Id] = item.Rarity
	end
end

-- The wave-size settings WaveRules needs, copied out of WaveConfig once.
local WAVE_SETTINGS: WaveRules.WaveSettings = {
	BaseEnemies = WaveConfig.BaseEnemies,
	EnemiesPerWave = WaveConfig.EnemiesPerWave,
	MaxEnemies = WaveConfig.MaxEnemies,
	HealthPerWave = WaveConfig.HealthPerWave,
	BossEvery = WaveConfig.BossEvery,
	BossWaveEnemyFraction = WaveConfig.BossWaveEnemyFraction,
	BossId = WaveConfig.BossId,
	Roster = WaveConfig.Roster,
}

local function now(): number
	return Workspace:GetServerTimeNow()
end

local function waveGroup(n: number): string
	return `{GROUP_PREFIX}{n}`
end

---------------------------------------------------------------------------------------
-- Map lookup (once, at start)
---------------------------------------------------------------------------------------

local function findPart(parent: Instance, name: string): BasePart?
	local found = parent:FindFirstChild(name)
	if found and found:IsA("BasePart") then
		return found
	end
	return nil
end

local function loadMap(): boolean
	local arena = Workspace:FindFirstChild(ARENA_NAME)
	if not arena then
		warn(`[WaveService] no Workspace.{ARENA_NAME}: the wave arena is off`)
		return false
	end
	local startPad = findPart(arena, "StartPad")
	local returnPoint = findPart(arena, "LobbyReturn")
	local spawnPoint = findPart(arena, "PlayerSpawn")
	local spawnFolder = arena:FindFirstChild("EnemySpawns")
	if spawnFolder then
		for _, child in spawnFolder:GetChildren() do
			if child:IsA("BasePart") then
				table.insert(enemySpawns, child)
			end
		end
	end
	if not (startPad and returnPoint and spawnPoint and #enemySpawns > 0) then
		warn("[WaveService] Arena needs StartPad, LobbyReturn, PlayerSpawn and EnemySpawns markers: arena is off")
		return false
	end
	pad = startPad
	lobbyReturn = returnPoint
	playerSpawn = spawnPoint
	arenaFolder = arena
	local stallModel = ServerStorage:FindFirstChild(STALL_NAME)
	if stallModel and stallModel:IsA("Model") then
		stall = stallModel
	else
		warn(`[WaveService] no ServerStorage.{STALL_NAME}: waves run without the shop`)
	end
	return true
end

---------------------------------------------------------------------------------------
-- Helpers
---------------------------------------------------------------------------------------

-- The character's root if `player` is alive, else nil.
local function livingRoot(player: Player): BasePart?
	local character = player.Character
	if not character then
		return nil
	end
	local humanoid = character:FindFirstChildOfClass("Humanoid")
	local root = character:FindFirstChild("HumanoidRootPart")
	if humanoid and humanoid.Health > 0 and root and root:IsA("BasePart") then
		return root
	end
	return nil
end

-- True if `position` is inside `box`, in the box's own axes; `extraHeight` stretches it up.
local function inside(box: BasePart, position: Vector3, extraHeight: number): boolean
	local localPoint = box.CFrame:PointToObjectSpace(position)
	local half = box.Size / 2
	return math.abs(localPoint.X) <= half.X
		and math.abs(localPoint.Z) <= half.Z
		and localPoint.Y >= -half.Y
		and localPoint.Y <= half.Y + extraHeight
end

local function playersOnPad(): { Player }
	local list = {}
	for _, player in Players:GetPlayers() do
		local root = livingRoot(player)
		if root and not members[player] and inside(pad, root.Position, WaveConfig.PadHeight) then
			table.insert(list, player)
		end
	end
	return list
end

local function memberCount(): number
	local count = 0
	for _ in members do
		count += 1
	end
	return count
end

local function notifyMembers(text: string)
	for player in members do
		Net.Notify:FireClient(player, text)
	end
end

local function teleport(player: Player, marker: BasePart, slot: number)
	local character = player.Character
	if character then
		local spot = marker.Position + Vector3.new(0, TELEPORT_HEIGHT, (slot - 1) * TELEPORT_SPACING)
		character:PivotTo(CFrame.new(spot) * marker.CFrame.Rotation)
	end
end

-- Anchors (true) or frees (false) the character's root: a downed player waiting in the
-- sky must not fall.
local function setAnchored(player: Player, anchored: boolean)
	local character = player.Character
	local root = if character then character:FindFirstChild("HumanoidRootPart") else nil
	if root and root:IsA("BasePart") then
		root.Anchored = anchored
	end
end

-- Pushes the member's perk totals to the rifle and their pets.
local function applyStats(m: Member)
	-- totalStats works on plain { name -> number } maps; PerkStats is the same shape with
	-- named fields, so the casts only tell the type checker what we already know.
	local fromPerks = WaveRules.totalStats(ZERO_STATS :: any, m.perks, PERK_STATS)
	m.stats = WaveRules.totalStats(fromPerks, m.shopStats, SHOP_STATS) :: any -- + shop upgrades
	GunService.equip(m.player, m.stats)
	PetService.setArena(m.player, true, WaveConfig.PetHealthMultiplier * (1 + m.stats.PetHealth), 1 + m.stats.PetDamage)
end

---------------------------------------------------------------------------------------
-- Telling clients
---------------------------------------------------------------------------------------

-- Sends `m` their run state if anything in it changed (at most every STATE_SEND_INTERVAL).
local function sendState(m: Member, force: boolean?)
	local t = now()
	if not force and t - m.lastStateAt < STATE_SEND_INTERVAL then
		return
	end
	local deadPets = PetService.deadPets(m.player)
	local state = {
		Phase = phase,
		Wave = wave,
		EnemiesLeft = if phase == "Wave" then EnemyService.aliveCount(waveGroup(wave)) else 0,
		Gold = m.gold,
		PhaseEndsAt = phaseEndsAt,
		DeadPets = deadPets,
		ReviveCost = WaveConfig.ReviveCost,
		Stowed = PetService.isStowed(m.player),
		RecallReadyAt = m.recallReadyAt,
		Down = m.down,
		ShopStock = shopStock, -- the ids on sale, in card order
		ShopPrices = {},
		Ready = m.ready,
		ReadyCount = 0,
		PartySize = memberCount(),
	}
	-- Shop prices for THIS member, for the items in stock (each pays more for what they
	-- bought before); -1 = sold out. The ids go into the change key too, so a new stock
	-- is always sent.
	local priceParts = {}
	for _, id in shopStock do
		local item = SHOP_ITEMS[id]
		local bought = m.bought[item.Id] or 0
		local price = if bought >= item.MaxBuys then -1 else WaveRules.shopPrice(item.Price, item.PriceGrowth, bought)
		state.ShopPrices[item.Id] = price
		table.insert(priceParts, `{item.Id}={price}`)
	end
	for _, other in members do
		if other.ready then
			state.ReadyCount += 1
		end
	end
	-- A cheap "did anything change" check: the same fields joined into one string.
	local names = {}
	for _, pet in deadPets do
		table.insert(names, pet.Uid)
	end
	local key = `{state.Phase}|{state.Wave}|{state.EnemiesLeft}|{state.Gold}|{state.PhaseEndsAt}|{table.concat(
		names,
		","
	)}|{state.Stowed}|{state.RecallReadyAt}|{state.Down}|{table.concat(priceParts, ",")}|{state.Ready}|{state.ReadyCount}|{state.PartySize}`
	if key == m.lastStateKey and not force then
		return
	end
	m.lastStateKey = key
	m.lastStateAt = t
	Net.WaveState:FireClient(m.player, state)
end

local function sendAllStates(force: boolean?)
	for _, m in members do
		sendState(m, force)
	end
end

---------------------------------------------------------------------------------------
-- Members joining, going down, coming back, leaving
---------------------------------------------------------------------------------------

-- Undoes everything the run did to this player (they left the run or the game).
local function cleanupMember(player: Player)
	members[player] = nil
	if player.Parent ~= Players then
		return -- left the game: their character and pets are already gone
	end
	player:SetAttribute(Tags.InArena, nil)
	player:SetAttribute(Tags.Spectating, nil)
	setAnchored(player, false)
	GunService.unequip(player)
	PetService.setArena(player, false, 1, 1)
	PetService.setInStage(player, false)
	Net.PerkOffer:FireClient(player, nil, 0)
	Net.WaveState:FireClient(player, nil)
end

-- Back to "no run": no enemies, nobody inside.
local function resetArena()
	for player in members do
		cleanupMember(player)
	end
	EnemyService.clearGroups(GROUP_PREFIX)
	local shop = stall
	if shop then
		shop.Parent = ServerStorage -- put away (a run can end mid-shop, e.g. everyone leaves)
	end
	shopStock = {}
	wave = 0
	cleared = 0
	phase = "Idle"
end

-- `m` died: they're down until the next wave starts.
local function goDown(m: Member)
	m.down = true
	m.player:SetAttribute(Tags.Spectating, true)
	-- Their pets come back with the waiting (sky) character; stowed, so no enemy goes for
	-- them there (enemies measure distance flat, ignoring height).
	PetService.setStowed(m.player, true)
	Net.Notify:FireClient(m.player, "You're down! You'll be back when the next wave starts.")
	sendState(m, true)
end

-- Places a member's (new) character: in the sky while down, in the meadow otherwise.
local function placeCharacter(m: Member)
	if m.down then
		local character = m.player.Character
		if character then
			character:PivotTo(CFrame.new(playerSpawn.Position + Vector3.new(0, SPECTATE_HEIGHT, 0)))
		end
		setAnchored(m.player, true)
	else
		setAnchored(m.player, false)
		teleport(m.player, playerSpawn, 1)
		PetService.regroup(m.player)
	end
end

-- A downed member returns for the new wave.
local function bringBack(m: Member)
	m.down = false
	m.player:SetAttribute(Tags.Spectating, false)
	PetService.setStowed(m.player, false) -- back in the fight together
	if livingRoot(m.player) then
		placeCharacter(m)
	else
		-- Still dead (Roblox hasn't respawned them yet): respawn now. CharacterAdded
		-- then places the new character in the meadow (see init).
		-- LoadCharacterAsync YIELDS until the character is built, so it gets its own
		-- thread (this runs inside the Heartbeat update), and a failure (e.g. the player
		-- left that same moment) only warns.
		local player = m.player
		task.spawn(function()
			local ok, err = pcall(function()
				player:LoadCharacterAsync()
			end)
			if not ok then
				warn(`[WaveService] respawning {player.Name} failed: {err}`)
			end
		end)
	end
end

---------------------------------------------------------------------------------------
-- The run
---------------------------------------------------------------------------------------

-- Spawn markers at a fair distance from every living member (not on top of them, not
-- miles away). Falls back to every marker if none qualify.
local function spawnPositions(): { Vector3 }
	local living: { Vector3 } = {}
	for player, m in members do
		local root = livingRoot(player)
		if root and not m.down then
			table.insert(living, root.Position)
		end
	end
	local good: { Vector3 } = {}
	for _, marker in enemySpawns do
		local nearest = math.huge
		for _, position in living do
			nearest = math.min(nearest, (marker.Position - position).Magnitude)
		end
		if nearest >= WaveConfig.MinSpawnDistance and nearest <= WaveConfig.MaxSpawnDistance then
			table.insert(good, marker.Position)
		end
	end
	if #good == 0 then
		for _, marker in enemySpawns do
			table.insert(good, marker.Position)
		end
	end
	-- Shuffle (Fisher-Yates), so enemies don't always fill the same markers first.
	for i = #good, 2, -1 do
		local j = random:NextInteger(1, i)
		good[i], good[j] = good[j], good[i]
	end
	return good
end

local function startWave(n: number)
	wave = n
	phase = "Wave"
	phaseEndsAt = 0
	for _, m in members do
		if m.down then
			bringBack(m)
		end
	end
	local ids = WaveRules.spawnList(n, WAVE_SETTINGS, rand)
	EnemyService.spawnAtPositions(waveGroup(n), ids, spawnPositions(), memberCount(), {
		aggroRange = WaveConfig.EnemyAggroRange,
		healthMultiplier = WaveRules.healthMultiplier(n, WaveConfig.HealthPerWave),
		damageMultiplier = WaveRules.healthMultiplier(n, WaveConfig.DamagePerWave),
		petPenalty = WaveConfig.PetTargetPenalty,
	})
	local boss = WaveRules.isBossWave(n, WaveConfig.BossEvery)
	notifyMembers(if boss then `Wave {n}: the Stone Warden is coming!` else `Wave {n}!`)
	sendAllStates(true)
end

local function startRun(party: { Player })
	resetArena()
	runStartedAt = now()
	for slot, player in party do
		local m: Member = {
			player = player,
			gold = 0,
			perks = {},
			stats = table.clone(ZERO_STATS),
			down = false,
			offer = nil,
			lastStateKey = "",
			lastStateAt = 0,
			recallReadyAt = 0,
			bought = {},
			shopStats = {},
			ready = false,
		}
		members[player] = m
		player:SetAttribute(Tags.InArena, true)
		player:SetAttribute(Tags.Spectating, false)
		teleport(player, playerSpawn, slot)
		PetService.setInStage(player, true) -- after the teleport: pets regroup next to them
		applyStats(m) -- rifle + arena pets
	end
	phase = "Starting"
	phaseEndsAt = now() + WaveConfig.FirstWaveDelay
	notifyMembers("Survive the waves! Left-click shoots, right-click aims, R reloads, G recalls pets.")
	sendAllStates(true)
end

-- The wave's enemies are all dead: gold, heal pets, perk offers.
local function waveCleared()
	cleared = wave
	phase = "Picking"
	phaseEndsAt = now() + WaveConfig.PerkPickTime
	for player, m in members do
		m.gold += WaveRules.goldForWave(wave, WaveConfig.BaseGold, WaveConfig.GoldPerWave, m.stats.Gold)
		PetService.healAll(player)
		m.offer = WaveRules.rollOffer(
			PERK_RARITIES,
			WaveConfig.RarityOrder,
			WaveConfig.RarityWeights,
			WaveConfig.PerkChoices,
			rand
		)
		Net.PerkOffer:FireClient(player, m.offer, phaseEndsAt)
	end
	notifyMembers(`Wave {wave} cleared! Pick a perk.`)
	sendAllStates(true)
end

local function pickPerk(m: Member, index: number)
	local offer = m.offer
	if not offer then
		return
	end
	local id = offer[index]
	local perk = if id then WaveConfig.Perks[id] else nil
	if not (id and perk) then
		return
	end
	m.offer = nil
	table.insert(m.perks, id)
	applyStats(m)
	Net.PerkOffer:FireClient(m.player, nil, 0)
	Net.Notify:FireClient(m.player, `{perk.Rarity} perk: {perk.Name}! {perk.Description}`)
end

-- Time's up: everyone who hasn't picked gets the best card offered.
local function autoPickAll()
	for _, m in members do
		local offer = m.offer
		if offer then
			pickPerk(m, WaveRules.autoPick(offer, PERK_RARITIES, WaveConfig.RarityOrder, rand))
		end
	end
end

local function everyonePicked(): boolean
	for _, m in members do
		if m.offer then
			return false
		end
	end
	return true
end

-- The perk pick after a shop wave is over: the stall comes up.
local function openShop(t: number)
	local shop = stall
	if not shop then
		return
	end
	phase = "Shopping"
	phaseEndsAt = t + WaveConfig.ShopTime
	-- A fresh stock every visit, the same for the whole party (one stall).
	shopStock = WaveRules.rollShopStock(
		SHOP_ALWAYS,
		SHOP_RARITIES,
		WaveConfig.RarityOrder,
		WaveConfig.ShopRarityWeights,
		WaveConfig.ShopSlots,
		rand
	)
	for _, m in members do
		m.ready = false
		if m.down then
			bringBack(m) -- everyone gets to shop
		end
	end
	shop.Parent = arenaFolder
	notifyMembers("The Critter Shop is open! Walk up to the stall to spend your gold.")
	sendAllStates(true)
end

local function closeShop(t: number)
	local shop = stall
	if shop then
		shop.Parent = ServerStorage
	end
	autoPickAll() -- a Perk Crate bought but not picked yet
	phase = "NextWave"
	phaseEndsAt = t + WaveConfig.NextWaveDelay
	notifyMembers(`Shop closed. Wave {wave + 1} in {WaveConfig.NextWaveDelay}s...`)
	sendAllStates(true)
end

local function everyoneReady(): boolean
	for _, m in members do
		if not m.ready and not m.down then
			return false
		end
	end
	return true
end

-- Every member down at once: the run fails.
local function failRun()
	local seconds = math.floor(now() - runStartedAt)
	local kills = EnemyService.defeatedCount(GROUP_PREFIX)
	local slot = 0
	for player in members do
		-- The results screen's numbers. Waves is new; Rooms/TotalRooms keep the screen's
		-- older fields filled for any code that still reads them.
		Net.RunResult:FireClient(player, "Died", {
			Waves = cleared,
			Rooms = cleared,
			TotalRooms = 0,
			Seconds = seconds,
			Enemies = kills,
			Coins = 0,
			PetXp = 0,
		})
		slot += 1
		bringBack(members[player]) -- unanchor / respawn before the teleport
		teleport(player, lobbyReturn, slot)
	end
	resetArena()
end

local function update()
	if phase == "Disabled" then
		return
	end
	local t = now()

	if phase == "Idle" then
		local party = playersOnPad()
		if #party > 0 then
			phase = "Countdown"
			phaseEndsAt = t + WaveConfig.StartCountdown
			for _, player in party do
				Net.Notify:FireClient(
					player,
					`Wave arena starts in {WaveConfig.StartCountdown}s! Stay on the pad (friends can hop on).`
				)
			end
		end
		return
	end

	if phase == "Countdown" then
		if t >= phaseEndsAt then
			local party = playersOnPad()
			if #party > 0 then
				startRun(party)
			else
				phase = "Idle" -- everyone stepped off
			end
		end
		return
	end

	-- A run is on. Someone stepping on the pad meanwhile is told to wait.
	for _, player in playersOnPad() do
		if t - (lastBusyNotice[player] or 0) >= WaveConfig.BusyNoticeInterval then
			lastBusyNotice[player] = t
			Net.Notify:FireClient(player, "A wave run is in progress. Wait for it to end.")
		end
	end

	-- Who went down this frame?
	local anyUp = false
	for player, m in members do
		if not m.down and not livingRoot(player) then
			goDown(m)
		end
		if not m.down then
			anyUp = true
		end
	end
	if not anyUp then
		failRun()
		return
	end

	if phase == "Starting" or phase == "NextWave" then
		if t >= phaseEndsAt then
			startWave(wave + 1)
		end
	elseif phase == "Wave" then
		if EnemyService.aliveCount(waveGroup(wave)) == 0 then
			waveCleared()
		end
	elseif phase == "Picking" then
		if t >= phaseEndsAt then
			autoPickAll()
		end
		if everyonePicked() then
			if stall and WaveRules.isShopWave(wave, WaveConfig.ShopEvery) then
				openShop(t)
			else
				phase = "NextWave"
				phaseEndsAt = t + WaveConfig.NextWaveDelay
				notifyMembers(`Wave {wave + 1} in {WaveConfig.NextWaveDelay}s...`)
			end
		end
	elseif phase == "Shopping" then
		if t >= phaseEndsAt then
			closeShop(t)
		elseif everyoneReady() and phaseEndsAt > t + WaveConfig.ShopReadyCloseDelay then
			-- Close soon (not instantly), so clients have time to sink the stall.
			phaseEndsAt = t + WaveConfig.ShopReadyCloseDelay
			sendAllStates(true)
		end
	end
	sendAllStates(false)
end

---------------------------------------------------------------------------------------
-- Requests
---------------------------------------------------------------------------------------

local function memberForRequest(player: Player, limiterName: string): Member?
	if not RateLimit.allow(limiters[limiterName], player, os.clock()) then
		return nil
	end
	return members[player]
end

-- (index: number) card 1-3 of my offer.
local function onPickPerk(player: Player, index: unknown)
	-- A whole number in range (rejects NaN, 1.5, -3, 1e9).
	if typeof(index) ~= "number" or index % 1 ~= 0 or index < 1 or index > WaveConfig.PerkChoices then
		return
	end
	local m = memberForRequest(player, "RequestPickPerk")
	-- Shopping too: a Perk Crate is picked during the shop.
	if m and (phase == "Picking" or phase == "Shopping") then
		pickPerk(m, index)
		sendState(m, true)
	end
end

-- (uid: string) revive this fallen pet for gold.
local function onRevivePet(player: Player, uid: unknown)
	if typeof(uid) ~= "string" or #uid > MAX_UID_LENGTH or utf8.len(uid) == nil then
		return
	end
	local m = memberForRequest(player, "RequestRevivePet")
	if not m then
		return
	end
	-- Only pets the SERVER knows died this run.
	local isDead = false
	for _, pet in PetService.deadPets(player) do
		if pet.Uid == uid then
			isDead = true
		end
	end
	if not isDead then
		return
	end
	local cost = WaveConfig.ReviveCost
	if m.gold < cost then
		Net.Notify:FireClient(player, `Reviving costs {cost} gold. You have {m.gold}.`)
		return
	end
	if PetService.revive(player, uid) then
		m.gold -= cost
		Net.Notify:FireClient(player, "Pet revived!")
	end
	sendState(m, true)
end

-- () G: stow or send out my pets.
local function onRecallPets(player: Player)
	local m = memberForRequest(player, "RequestRecallPets")
	if not m or m.down then
		return
	end
	local t = now()
	if t < m.recallReadyAt then
		return
	end
	m.recallReadyAt = t + WaveConfig.RecallCooldown
	PetService.setStowed(player, not PetService.isStowed(player))
	sendState(m, true)
end

-- (itemId: string) buy one shop item.
local function onBuyItem(player: Player, itemId: unknown)
	if typeof(itemId) ~= "string" or #itemId > MAX_ITEM_ID_LENGTH then
		return
	end
	local m = memberForRequest(player, "RequestBuyItem")
	local item: WaveConfig.ShopItem? = SHOP_ITEMS[itemId]
	local shop = stall
	if not (m and item and shop) or phase ~= "Shopping" or m.down then
		return
	end
	if not table.find(shopStock, item.Id) then
		return -- not on sale this visit (a client can send any id)
	end
	-- Close to the stall, on the SERVER's copy of the character.
	local root = livingRoot(player)
	if not root or (root.Position - shop:GetPivot().Position).Magnitude > WaveConfig.ShopReach then
		return
	end
	local bought = m.bought[item.Id] or 0
	local price = WaveRules.shopPrice(item.Price, item.PriceGrowth, bought)
	local ok, why = WaveRules.canBuy(m.gold, price, bought, item.MaxBuys)
	if not ok then
		Net.Notify:FireClient(
			player,
			if why == "SoldOut"
				then `{item.Name} is sold out.`
				else `{item.Name} costs {price} gold. You have {m.gold}.`
		)
		return
	end

	-- What it does. A kind can still refuse here; nothing is charged then.
	if item.Kind == "Heal" then
		local character = player.Character
		local humanoid = if character then character:FindFirstChildOfClass("Humanoid") else nil
		if not humanoid or humanoid.Health >= humanoid.MaxHealth then
			Net.Notify:FireClient(player, "You're already at full health.")
			return
		end
		humanoid.Health = humanoid.MaxHealth
	elseif item.Kind == "PerkCrate" then
		if m.offer then
			Net.Notify:FireClient(player, "Pick your perk first.")
			return
		end
		m.offer = WaveRules.rollOffer(
			PERK_RARITIES,
			WaveConfig.RarityOrder,
			item.CrateWeights or WaveConfig.ShopCrateWeights,
			WaveConfig.PerkChoices,
			rand
		)
		Net.PerkOffer:FireClient(player, m.offer, phaseEndsAt)
	else
		table.insert(m.shopStats, item.Id)
	end

	m.gold -= price
	m.bought[item.Id] = bought + 1
	if item.Kind == "Stats" then
		applyStats(m) -- rifle and pets get the new totals
	end
	Net.Notify:FireClient(player, `Bought {item.Name}!`)
	sendState(m, true)
end

-- () I'm done shopping.
local function onShopReady(player: Player)
	local m = memberForRequest(player, "RequestShopReady")
	if m and phase == "Shopping" and not m.ready then
		m.ready = true
		sendAllStates(true) -- everyone's "Ready 2/3" changes
	end
end

function WaveService.init()
	if not loadMap() then
		return -- warned already; the rest of the game works without the arena
	end
	phase = "Idle"

	local function watch(player: Player)
		player.CharacterAdded:Connect(function()
			local m = members[player]
			if m then
				-- Wait a frame so the character is fully in the world before moving it.
				task.defer(function()
					if members[player] == m and player.Character then
						placeCharacter(m)
					end
				end)
			end
		end)
	end
	Players.PlayerAdded:Connect(watch)
	for _, player in Players:GetPlayers() do
		watch(player)
	end
	Players.PlayerRemoving:Connect(function(player)
		if members[player] then
			cleanupMember(player)
		end
		lastBusyNotice[player] = nil
		for _, limiter in limiters do
			RateLimit.forget(limiter, player)
		end
	end)

	Net.RequestPickPerk.OnServerEvent:Connect(onPickPerk)
	Net.RequestRevivePet.OnServerEvent:Connect(onRevivePet)
	Net.RequestRecallPets.OnServerEvent:Connect(onRecallPets)
	Net.RequestBuyItem.OnServerEvent:Connect(onBuyItem)
	Net.RequestShopReady.OnServerEvent:Connect(onShopReady)
	RunService.Heartbeat:Connect(update)
end

return WaveService
