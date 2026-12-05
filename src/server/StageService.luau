--!strict
--[[
	StageService (server): runs the stage: start pad -> 5 rooms -> back to the lobby.

	The map is HAND-BUILT in Studio (user's choice) and saved in the place file, not in
	git. This service finds it by name and checks it on start. What it expects:

	  Workspace.Stage (Folder)
	    StartPad     Part   step on it to start a run (a short countdown first)
	    LobbyReturn  Part   where the party is sent after clearing the stage
	    Rooms (Folder)
	      Room1 .. RoomN (Model or Folder), N = #StageConfig.Rooms
	        Zone         Part   invisible box covering the room; walking in wakes its enemies
	        Door         Part   blocks the way to the next room (every room but the last)
	        Entry        Part   where the party appears (Room1 only)
	        EnemySpawns  Folder of Parts (invisible markers) where enemies appear

	A run (one at a time; solo or a party of everyone on the pad):
	  1. Countdown, then everyone on the pad is teleported to Room1's Entry. Their pets
	     enter "stage mode" (dead pets stay dead, no equip changes).
	  2. Room 1's enemies spawn at once. Clearing a room opens its door and fully heals the
	     surviving pets. The next room's enemies spawn when someone walks into its Zone.
	  3. Last room cleared: "Stage cleared!", then everyone goes back to LobbyReturn.
	  A member who dies leaves the run (they respawn in the lobby); when nobody is left
	  the run fails and the stage resets. (Death screen + "Back to lobby" come in M6.)

	No remotes are needed: the server sees who stands on the pad and who is in which
	room from its own copy of the characters, so a client can't skip a room.
]]

local Players = game:GetService("Players")
local ReplicatedStorage = game:GetService("ReplicatedStorage")
local RunService = game:GetService("RunService")
local TweenService = game:GetService("TweenService")
local Workspace = game:GetService("Workspace")

local Shared = ReplicatedStorage:WaitForChild("Shared")
local Net = require(Shared:WaitForChild("Net"))
local StageConfig = require(Shared:WaitForChild("Config"):WaitForChild("StageConfig"))

local StageRules = require(script.Parent:WaitForChild("Core"):WaitForChild("StageRules"))
local EnemyService = require(script.Parent:WaitForChild("EnemyService"))
local PetService = require(script.Parent:WaitForChild("PetService"))

-- Non-gameplay constants.
local STAGE_NAME = "Stage"
local TELEPORT_HEIGHT = 3 -- studs above a marker part, so feet land on the floor
local TELEPORT_SPACING = 4 -- studs between party members placed on one marker

type Room = {
	index: number,
	zone: BasePart,
	door: BasePart?,
	doorTransparency: number, -- the door's look in the map, restored when it closes
	entry: BasePart?,
	spawns: { BasePart },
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

local function now(): number
	return Workspace:GetServerTimeNow()
end

local function roomGroup(index: number): string
	return `Room{index}` -- EnemyService group name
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
			elseif i < count and not door then "Door"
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
	EnemyService.clearAll()
	closeAllDoors()
	roomIndex = 0
	roomActive = false
	state = "Idle"
end

local function activateRoom(index: number)
	roomActive = true
	local typeIds = StageRules.spawnList(StageConfig.Rooms[index], StageConfig.EnemyOrder)
	EnemyService.spawnGroup(roomGroup(index), typeIds, rooms[index].spawns, memberCount())
	notifyMembers(`Room {index} of {#rooms}: defeat every enemy!`)
end

local function startRun(party: { Player })
	resetStage() -- a clean stage, whatever happened before
	state = "Running"
	roomIndex = 1
	local entry = rooms[1].entry :: BasePart -- loadMap guarantees Room1 has one
	for slot, player in party do
		members[player] = true
		teleport(player, entry, slot)
		PetService.setInStage(player, true) -- after the teleport: pets regroup next to them
	end
	activateRoom(1)
end

local function finishRun()
	if state ~= "Ending" then
		return -- the run failed (everyone died) during the victory wait
	end
	local slot = 0
	for player in members do
		slot += 1
		teleport(player, lobbyReturn, slot)
	end
	resetStage() -- after the teleport, so pets regroup in the lobby
end

-- Members who died, left or lost their character drop out of the run.
local function pruneMembers()
	for player in members do
		if player.Parent ~= Players or not livingRoot(player) then
			local left = memberCount() == 1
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
		for player in members do
			PetService.healAll(player)
		end
		notifyMembers(`Stage cleared! Back to the lobby in {StageConfig.ReturnDelay}s.`)
		task.delay(StageConfig.ReturnDelay, finishRun)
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
	end)
	RunService.Heartbeat:Connect(update)
end

return StageService
