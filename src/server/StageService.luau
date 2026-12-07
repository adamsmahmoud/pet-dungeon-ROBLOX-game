--!strict
--[[
	StageService (server): runs the stage: portal pad in the hub -> 5 rooms -> the boss
	-> a treasure chest -> results screen -> back to the hub.

	The map is HAND-BUILT in Studio (user's choice) and saved in the place file, not in
	git. This service finds it by name and checks it on start. What it expects:

	  Workspace.Stage (Folder)
	    StartPad     Part   the hub's portal pad: step on it to start a run (countdown first)
	    LobbyReturn  Part   where the party is sent back to in the hub
	    Rooms (Folder)
	      Room1 .. RoomN (Model or Folder), N = #StageConfig.Rooms
	        Zone         Part   invisible box covering the room; walking in wakes its enemies
	        Door         Part   blocks the way to the next room (every room but the last)
	        Entry        Part   where the party appears (Room1 only)
	        EnemySpawns  Folder of Parts (invisible markers) where enemies appear
	    BossRoom (Model or Folder), optional: the boss fight after the last room
	      Zone, EnemySpawns   as in a room (the boss appears on the first marker)
	      ChestSpot    Part   where the treasure chest appears when the boss falls
	    With a BossRoom, the last room needs a Door too.

	A run (one at a time; solo or a party of everyone on the pad):
	  1. Countdown, then everyone on the pad is teleported to Room1's Entry. Their pets
	     enter "stage mode" (dead pets stay dead, no equip changes).
	  2. Room 1's enemies spawn at once. Clearing a room opens its door and fully heals the
	     surviving pets. The next room's enemies spawn when someone walks into its Zone.
	  3. The boss room works like a room (walk in to wake the Stone Warden). When the boss
	     and its adds are dead, a treasure chest appears: opening it gives each member
	     StageConfig.Chest (coins + pet XP) once and shows their results screen, whose
	     "Back to hub" button sends them home (Net.RequestLeaveRun). After VictoryTime
	     everyone still inside gets the rewards anyway and is sent home.
	  A member who dies leaves the run (they respawn in the hub) and gets the "YOU DIED"
	  screen (Net.RunResult "Died"); when nobody is left the run fails and resets.

	The server sees who stands on the pad and who is in which room from its own copy of
	the characters, so a client can't skip a room; the only request is "leave" after a win.
]]

local Players = game:GetService("Players")
local ReplicatedStorage = game:GetService("ReplicatedStorage")
local RunService = game:GetService("RunService")
local TweenService = game:GetService("TweenService")
local Workspace = game:GetService("Workspace")

local Shared = ReplicatedStorage:WaitForChild("Shared")
local Net = require(Shared:WaitForChild("Net"))
local NetConfig = require(Shared:WaitForChild("Config"):WaitForChild("NetConfig"))
local StageConfig = require(Shared:WaitForChild("Config"):WaitForChild("StageConfig"))

local Core = script.Parent:WaitForChild("Core")
local RateLimit = require(Core:WaitForChild("RateLimit"))
local StageRules = require(Core:WaitForChild("StageRules"))
local DataService = require(script.Parent:WaitForChild("DataService"))
local EnemyService = require(script.Parent:WaitForChild("EnemyService"))
local PetService = require(script.Parent:WaitForChild("PetService"))

-- Non-gameplay constants.
local STAGE_NAME = "Stage"
local TELEPORT_HEIGHT = 3 -- studs above a marker part, so feet land on the floor
local TELEPORT_SPACING = 4 -- studs between party members placed on one marker
local BOSS_ROOM_NAME = "BossRoom"
local BOSS_MESSAGE = "The Stone Warden awakens! Stay out of the RED: dashing won't save you."
local BOSS_DOWN_MESSAGE = "The Stone Warden falls! Open the chest (E) for your reward."
local CHEST_LOOTED_MESSAGE = "You already took your share of this chest."
-- The chest's look (cosmetic, built in code so there's no map part to forget).
local CHEST_WOOD = Color3.fromRGB(125, 80, 45)
local CHEST_GOLD = Color3.fromRGB(240, 190, 60)
local CHEST_SIZE = Vector3.new(5, 3, 3.5)
local CHEST_LID_HEIGHT = 1.2
local CHEST_LIGHT_RANGE = 14
local CHEST_PROMPT_DISTANCE = 12
local CHEST_HOLD_SECONDS = 0.5
local CHEST_LID_OPEN = TweenInfo.new(0.5, Enum.EasingStyle.Back)

type Room = {
	index: number,
	zone: BasePart,
	door: BasePart?,
	doorTransparency: number, -- the door's look in the map, restored when it closes
	entry: BasePart?,
	spawns: { BasePart },
	counts: { [string]: number }, -- enemy type -> how many (StageConfig)
	isBoss: boolean,
	chestSpot: BasePart?, -- boss room only
}

type State = "Disabled" | "Idle" | "Countdown" | "Running" | "Ending"

local StageService = {}

local state: State = "Disabled"
local pad: BasePart
local lobbyReturn: BasePart
local rooms: { Room } = {}
local members: { [Player]: boolean } = {}
local roomIndex = 0
local roomActive = false -- the current room's enemies have been spawned
local countdownEndsAt = 0
local lastBusyNotice: { [Player]: number } = {}
local runStartedAt = 0
local victoryEndsAt = 0 -- "Ending": when everyone still inside is sent home
local chest: Model? = nil
local chestLidOpened = false
local rewarded: { [Player]: boolean } = {} -- took (or were given) the chest's rewards this run
local leaveLimiter = RateLimit.new(NetConfig.RateLimit.RequestLeaveRun)

local function now(): number
	return Workspace:GetServerTimeNow()
end

local ROOM_GROUP_PREFIX = "Room" -- every room's EnemyService group name starts with this

local function roomGroup(index: number): string
	return `{ROOM_GROUP_PREFIX}{index}` -- EnemyService group name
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

-- Reads Workspace.Stage into `rooms`. Returns false (and warns what's missing) if the
-- map doesn't match the layout in the header.
local function loadMap(): boolean
	local stage = Workspace:FindFirstChild(STAGE_NAME)
	if not stage then
		warn(`[StageService] no Workspace.{STAGE_NAME}: stages are off`)
		return false
	end
	local startPad = findPart(stage, "StartPad")
	local returnPoint = findPart(stage, "LobbyReturn")
	local roomsFolder = stage:FindFirstChild("Rooms")
	if not (startPad and returnPoint and roomsFolder) then
		warn("[StageService] Stage needs StartPad, LobbyReturn and Rooms: stages are off")
		return false
	end
	pad = startPad
	lobbyReturn = returnPoint

	local count = #StageConfig.Rooms
	local bossRoom = stage:FindFirstChild(BOSS_ROOM_NAME)
	for i = 1, count do
		local room = roomsFolder:FindFirstChild(`Room{i}`)
		local zone = if room then findPart(room, "Zone") else nil
		local door = if room then findPart(room, "Door") else nil
		local entry = if room then findPart(room, "Entry") else nil
		local spawnFolder = if room then room:FindFirstChild("EnemySpawns") else nil
		local spawns: { BasePart } = {}
		if spawnFolder then
			for _, child in spawnFolder:GetChildren() do
				if child:IsA("BasePart") then
					table.insert(spawns, child)
				end
			end
		end
		local missing = if not room
			then "the room itself"
			elseif not zone then "Zone"
			elseif (i < count or bossRoom) and not door then "Door"
			elseif i == 1 and not entry then "Entry"
			elseif #spawns == 0 then "EnemySpawns markers"
			else nil
		if missing or not zone then
			warn(`[StageService] Room{i} is missing {missing}: stages are off`)
			return false
		end
		table.insert(rooms, {
			index = i,
			zone = zone,
			door = door,
			doorTransparency = if door then door.Transparency else 0,
			entry = entry,
			spawns = spawns,
			counts = StageConfig.Rooms[i],
			isBoss = false,
			chestSpot = nil,
		})
	end
	if bossRoom then
		local zone = findPart(bossRoom, "Zone")
		local chestSpot = findPart(bossRoom, "ChestSpot")
		local spawnFolder = bossRoom:FindFirstChild("EnemySpawns")
		local spawns: { BasePart } = {}
		if spawnFolder then
			for _, child in spawnFolder:GetChildren() do
				if child:IsA("BasePart") then
					table.insert(spawns, child)
				end
			end
		end
		if not (zone and chestSpot and #spawns > 0) then
			warn(`[StageService] {BOSS_ROOM_NAME} needs Zone, ChestSpot and EnemySpawns: stages are off`)
			return false
		end
		table.insert(rooms, {
			index = #rooms + 1,
			zone = zone,
			door = nil,
			doorTransparency = 0,
			entry = nil,
			spawns = spawns,
			counts = StageConfig.BossRoom,
			isBoss = true,
			chestSpot = chestSpot,
		})
	end
	if roomsFolder:FindFirstChild(`Room{count + 1}`) then
		warn(`[StageService] the map has more rooms than StageConfig.Rooms ({count}); extras are unused`)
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

-- True if `position` is inside `box` (a Part), measured in the part's own axes so a
-- rotated zone still works. `extraHeight` stretches the box upwards (for the pad).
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
		if root and not members[player] and inside(pad, root.Position, StageConfig.PadHeight) then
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
		-- Keep the marker's facing, so everyone arrives looking into the room.
		character:PivotTo(CFrame.new(spot) * marker.CFrame.Rotation)
	end
end

---------------------------------------------------------------------------------------
-- Doors
---------------------------------------------------------------------------------------

local function openDoor(room: Room)
	local door = room.door
	if not door then
		return
	end
	door.CanCollide = false -- gameplay first: the way is open right now
	local ok, err = pcall(function()
		TweenService:Create(door, TweenInfo.new(StageConfig.DoorOpenTime), { Transparency = 1 }):Play()
	end)
	if not ok then
		warn(`[cosmetic:doorFade] {err}`)
		door.Transparency = 1
	end
end

local function closeAllDoors()
	for _, room in rooms do
		local door = room.door
		if door then
			door.CanCollide = true
			door.Transparency = room.doorTransparency
		end
	end
end

---------------------------------------------------------------------------------------
-- Rewards, the chest, results
---------------------------------------------------------------------------------------

-- The numbers for `player`'s results screen.
local function stats(coins: number, petXp: number): { [string]: number }
	return {
		Rooms = math.max(roomIndex - 1, 0), -- rooms fully cleared before this moment
		TotalRooms = #rooms,
		Seconds = math.floor(now() - runStartedAt),
		Enemies = EnemyService.defeatedCount(ROOM_GROUP_PREFIX), -- the whole party's kills this run
		Coins = coins,
		PetXp = petXp,
	}
end

-- Gives `player` the chest's rewards (once per run) and shows their results screen.
local function reward(player: Player)
	if rewarded[player] or not members[player] then
		return
	end
	rewarded[player] = true
	local chestConfig = StageConfig.Chest
	local coins = if DataService.addCoins(player, chestConfig.Coins) then chestConfig.Coins else 0
	local pets = PetService.grantXpToSpawned(player, chestConfig.PetXp)
	local result = stats(coins, if pets > 0 then chestConfig.PetXp else 0)
	result.Rooms = #rooms -- a win: every room, boss included
	Net.RunResult:FireClient(player, "Cleared", result)
end

local function openLid()
	local model = chest
	if chestLidOpened or not model then
		return
	end
	chestLidOpened = true
	local ok, err = pcall(function()
		local lid = model:FindFirstChild("Lid")
		if lid and lid:IsA("BasePart") then
			-- Hinge at the back edge: tip the lid open backwards.
			local hinge = lid.CFrame * CFrame.new(0, -lid.Size.Y / 2, lid.Size.Z / 2)
			local open = hinge * CFrame.Angles(math.rad(-70), 0, 0) * hinge:Inverse() * lid.CFrame
			TweenService:Create(lid, CHEST_LID_OPEN, { CFrame = open }):Play()
		end
	end)
	if not ok then
		warn(`[cosmetic:chestLid] {err}`)
	end
end

local function chestPart(
	model: Model,
	name: string,
	size: Vector3,
	cframe: CFrame,
	color: Color3,
	material: Enum.Material
)
	local part = Instance.new("Part")
	part.Name = name
	part.Anchored = true
	part.Size = size
	part.CFrame = cframe
	part.Color = color
	part.Material = material
	part.TopSurface = Enum.SurfaceType.Smooth
	part.BottomSurface = Enum.SurfaceType.Smooth
	part.Parent = model
	return part
end

-- Builds the treasure chest on the boss room's ChestSpot.
local function spawnChest(spot: BasePart)
	local model = Instance.new("Model")
	model.Name = "TreasureChest"
	local base = spot.CFrame * CFrame.new(0, spot.Size.Y / 2 + CHEST_SIZE.Y / 2, 0)
	local body = chestPart(model, "Body", CHEST_SIZE, base, CHEST_WOOD, Enum.Material.WoodPlanks)
	local lidSize = Vector3.new(CHEST_SIZE.X + 0.2, CHEST_LID_HEIGHT, CHEST_SIZE.Z + 0.2)
	local lidCFrame = base * CFrame.new(0, CHEST_SIZE.Y / 2 + CHEST_LID_HEIGHT / 2, 0)
	chestPart(model, "Lid", lidSize, lidCFrame, CHEST_WOOD, Enum.Material.WoodPlanks)
	-- Gold bands and a lock (cosmetic).
	for _, x in { -1.6, 1.6 } do
		chestPart(
			model,
			"Band",
			Vector3.new(0.4, CHEST_SIZE.Y + 0.05, CHEST_SIZE.Z + 0.1),
			base * CFrame.new(x, 0, 0),
			CHEST_GOLD,
			Enum.Material.Metal
		)
	end
	chestPart(
		model,
		"Lock",
		Vector3.new(0.8, 0.9, 0.3),
		base * CFrame.new(0, CHEST_SIZE.Y / 2 - 0.3, -CHEST_SIZE.Z / 2 - 0.15),
		CHEST_GOLD,
		Enum.Material.Metal
	)
	model.PrimaryPart = body
	local light = Instance.new("PointLight")
	light.Color = CHEST_GOLD
	light.Range = CHEST_LIGHT_RANGE
	light.Parent = body

	-- A ProximityPrompt is Roblox's built-in "press E / tap to interact" button. It shows
	-- on PC, mobile and gamepad by itself, and Triggered fires ON THE SERVER with the
	-- player who used it, so no remote is needed.
	local prompt = Instance.new("ProximityPrompt")
	prompt.ActionText = "Open"
	prompt.ObjectText = "Treasure Chest"
	prompt.HoldDuration = CHEST_HOLD_SECONDS
	prompt.MaxActivationDistance = CHEST_PROMPT_DISTANCE
	prompt.RequiresLineOfSight = false
	prompt.Parent = body
	prompt.Triggered:Connect(function(player)
		if not members[player] then
			return -- only the party that beat the boss
		end
		if rewarded[player] then
			Net.Notify:FireClient(player, CHEST_LOOTED_MESSAGE)
			return
		end
		openLid()
		reward(player)
	end)

	model.Parent = Workspace
	chest = model
end

---------------------------------------------------------------------------------------
-- The run
---------------------------------------------------------------------------------------

local function removeMember(player: Player, message: string?)
	if not members[player] then
		return
	end
	members[player] = nil
	PetService.setInStage(player, false)
	if message and player.Parent then
		Net.Notify:FireClient(player, message)
	end
end

-- Back to "no run": no enemies, doors shut, nobody inside.
local function resetStage()
	for player in members do
		removeMember(player, nil)
	end
	EnemyService.clearGroups(ROOM_GROUP_PREFIX) -- only the dungeon's enemies, never the arena's
	closeAllDoors()
	if chest then
		chest:Destroy()
		chest = nil
	end
	chestLidOpened = false
	table.clear(rewarded)
	roomIndex = 0
	roomActive = false
	state = "Idle"
end

local function activateRoom(index: number)
	roomActive = true
	local room = rooms[index]
	local typeIds = StageRules.spawnList(room.counts, StageConfig.EnemyOrder)
	EnemyService.spawnGroup(roomGroup(index), typeIds, room.spawns, memberCount())
	notifyMembers(if room.isBoss then BOSS_MESSAGE else `Room {index} of {#rooms}: defeat every enemy!`)
end

local function startRun(party: { Player })
	resetStage() -- a clean stage, whatever happened before
	state = "Running"
	runStartedAt = now()
	roomIndex = 1
	local entry = rooms[1].entry :: BasePart -- loadMap guarantees Room1 has one
	for slot, player in party do
		members[player] = true
		teleport(player, entry, slot)
		PetService.setInStage(player, true) -- after the teleport: pets regroup next to them
	end
	activateRoom(1)
end

-- Victory time is up: everyone still inside gets their rewards (if they didn't open the
-- chest) and goes home.
local function finishRun()
	local slot = 0
	for player in members do
		reward(player)
		slot += 1
		teleport(player, lobbyReturn, slot)
	end
	resetStage() -- after the teleport, so pets regroup in the hub
end

-- "Back to hub" on the results screen (after a win only; mid-run there's no way out
-- but winning or dying, like most dungeon games).
local function onLeaveRequest(player: Player)
	if state ~= "Ending" or not members[player] then
		return
	end
	if not RateLimit.allow(leaveLimiter, player, os.clock()) then
		return
	end
	reward(player) -- in case they skipped the chest
	teleport(player, lobbyReturn, 1)
	removeMember(player, nil)
	if memberCount() == 0 then
		resetStage()
	end
end

-- Members who died, left or lost their character drop out of the run.
local function pruneMembers()
	for player in members do
		if player.Parent ~= Players or not livingRoot(player) then
			local left = memberCount() == 1
			if player.Parent == Players and not rewarded[player] then
				-- Died (not left the game): the "YOU DIED" screen. Nothing earned: the
				-- rewards are in the chest at the end.
				Net.RunResult:FireClient(player, "Died", stats(0, 0))
			end
			removeMember(player, if left then "You fell! The run has failed." else "You fell! Your party fights on.")
		end
	end
end

local function update()
	if state == "Disabled" then
		return
	end
	local t = now()

	if state == "Idle" then
		local party = playersOnPad()
		if #party > 0 then
			state = "Countdown"
			countdownEndsAt = t + StageConfig.StartCountdown
			for _, player in party do
				Net.Notify:FireClient(
					player,
					`Stage starts in {StageConfig.StartCountdown}s! Stay on the pad (friends can hop on).`
				)
			end
		end
		return
	end

	if state == "Countdown" then
		if t >= countdownEndsAt then
			local party = playersOnPad()
			if #party > 0 then
				startRun(party)
			else
				state = "Idle" -- everyone stepped off
			end
		end
		return
	end

	-- Running or Ending: someone stepping on the pad meanwhile is told to wait.
	for _, player in playersOnPad() do
		if t - (lastBusyNotice[player] or 0) >= StageConfig.BusyNoticeInterval then
			lastBusyNotice[player] = t
			Net.Notify:FireClient(player, "A run is in progress. Wait for it to end.")
		end
	end

	pruneMembers()
	if state == "Ending" then
		if memberCount() == 0 then
			resetStage()
		elseif t >= victoryEndsAt then
			finishRun()
		end
		return
	end

	local progress =
		StageRules.progress(memberCount(), EnemyService.aliveCount(roomGroup(roomIndex)), roomActive, roomIndex, #rooms)
	if progress == "Failed" then
		resetStage()
	elseif progress == "Waiting" then
		-- Wake the room when any member walks into it.
		local zone = rooms[roomIndex].zone
		for player in members do
			local root = livingRoot(player)
			if root and inside(zone, root.Position, 0) then
				activateRoom(roomIndex)
				break
			end
		end
	elseif progress == "RoomCleared" then
		openDoor(rooms[roomIndex])
		for player in members do
			PetService.healAll(player)
		end
		notifyMembers(`Room {roomIndex} cleared! Your pets are healed. The door is open.`)
		roomIndex += 1
		roomActive = false
	elseif progress == "StageCleared" then
		state = "Ending"
		roomIndex += 1 -- so the results count the boss room as cleared
		victoryEndsAt = t + StageConfig.VictoryTime
		for player in members do
			PetService.healAll(player)
		end
		local spot = rooms[#rooms].chestSpot
		if spot then
			spawnChest(spot)
			notifyMembers(BOSS_DOWN_MESSAGE)
		else
			-- No boss room in the map: the old ending, rewards straight away.
			for player in members do
				reward(player)
			end
		end
	end
end

function StageService.init()
	if not loadMap() then
		return -- warned already; the rest of the game still works without stages
	end
	state = "Idle"
	Players.PlayerRemoving:Connect(function(player)
		members[player] = nil -- pets are cleaned up by PetService's own PlayerRemoving
		lastBusyNotice[player] = nil
		rewarded[player] = nil
		RateLimit.forget(leaveLimiter, player)
	end)
	Net.RequestLeaveRun.OnServerEvent:Connect(onLeaveRequest)
	RunService.Heartbeat:Connect(update)
end

return StageService
