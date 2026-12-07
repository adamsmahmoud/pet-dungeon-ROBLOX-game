--!strict
--[[
	WaveHudController (client, cosmetic + requests): the wave arena's screen
	(EXPERIMENT 2026-12-06, not final).

	Everything here only DRAWS what the server sends and ASKS for things; WaveService
	decides. What it shows, while you're in a run (Net.WaveState):
	  top left      "WAVE 3", what's happening ("7 enemies left", "Next wave in 2"), gold
	  under that    your pets panel: the RECALL button (also key G) and a Revive button
	                per fallen pet (costs gold; RequestRevivePet)
	  middle        the perk cards after each wave (Net.PerkOffer): click one to pick it
	                (RequestPickPerk), with the seconds left before one is picked for you
	  while down    "You're down" and the camera follows a teammate (spectating)

	Placement avoids the existing HUD: messages and the boss bar are top centre, saved
	coins top right, the Pets menu button middle left, health and skills bottom centre.
	House style (UiKit). Sizes are reference px on a 1280x720 screen (UiKit.autoScale).
]]

local Players = game:GetService("Players")
local ReplicatedStorage = game:GetService("ReplicatedStorage")
local RunService = game:GetService("RunService")
local UserInputService = game:GetService("UserInputService")
local Workspace = game:GetService("Workspace")

local Shared = ReplicatedStorage:WaitForChild("Shared")
local Net = require(Shared:WaitForChild("Net"))
local Tags = require(Shared:WaitForChild("Tags"))
local WaveConfig = require(Shared:WaitForChild("Config"):WaitForChild("WaveConfig"))

local CameraController = require(script.Parent:WaitForChild("CameraController"))
local UiKit = require(script.Parent:WaitForChild("UiKit"))

local KEY_RECALL = Enum.KeyCode.G
local PAD_RECALL = Enum.KeyCode.DPadUp
local MAX_DEAD_PETS = 6 -- more rows than this from the network = bad data, ignored

-- Look (cosmetic).
local MARGIN = 20
-- The Pets menu button sits on the left edge (PetMenuController: x 10, 100 wide), so
-- the wave block starts to its right instead of on top of it.
local LEFT = 130
local WAVE_TEXT = 46
local SUB_TEXT = 24
local GOLD_TEXT = 28
local PANEL_TEXT = 22
local CARD_SIZE = Vector2.new(250, 320)
local CARD_GAP = 30
local CARD_TITLE = 30
local CARD_BODY = 22
local CARD_RARITY = 24
local PICK_TITLE = 44
local RARITY_COLORS: { [string]: { top: Color3, bottom: Color3, shadow: Color3 } } = {
	Common = {
		top = Color3.fromHex("#c9d3dd"),
		bottom = Color3.fromHex("#8d9aa8"),
		shadow = Color3.fromHex("#4a545e"),
	},
	Rare = { top = Color3.fromHex("#6ec3ff"), bottom = Color3.fromHex("#2f7dff"), shadow = Color3.fromHex("#16397a") },
	Epic = { top = Color3.fromHex("#d39bff"), bottom = Color3.fromHex("#9b45f2"), shadow = Color3.fromHex("#4b1d7a") },
	Legendary = {
		top = Color3.fromHex("#ffe14d"),
		bottom = Color3.fromHex("#ffb800"),
		shadow = Color3.fromHex("#8a5a00"),
	},
}
local GREEN = {
	top = Color3.fromHex("#5dfe1f"),
	bottom = Color3.fromHex("#2fd81a"),
	shadow = Color3.fromHex("#13560a"),
}
local BLUE = {
	top = Color3.fromHex("#6ec3ff"),
	bottom = Color3.fromHex("#2f7dff"),
	shadow = Color3.fromHex("#16397a"),
}
local GREY = {
	top = Color3.fromHex("#9aa3ad"),
	bottom = Color3.fromHex("#6b747e"),
	shadow = Color3.fromHex("#33393f"),
}

-- What the server last sent (see WaveService.sendState).
type DeadPet = { Uid: string, Name: string }
type State = {
	Phase: string,
	Wave: number,
	EnemiesLeft: number,
	Gold: number,
	PhaseEndsAt: number,
	DeadPets: { DeadPet },
	ReviveCost: number,
	Stowed: boolean,
	RecallReadyAt: number,
	Down: boolean,
}

local WaveHudController = {}

local player = Players.LocalPlayer
local state: State? = nil

-- UI pieces (built in init).
local gui: ScreenGui
local waveText: UiKit.Text
local subText: UiKit.Text
local goldText: UiKit.Text
local recallButton: UiKit.DepthButton
local reviveList: Frame
local downText: UiKit.Text
local perkScreen: Frame? = nil -- the cards on display, if any
local perkTimer: UiKit.Text? = nil
local perkEndsAt = 0
local reviveKey = "" -- the dead-pet list the revive buttons were built for

local function now(): number
	return Workspace:GetServerTimeNow()
end

local function number(t: { [string]: unknown }, key: string): number
	local v = t[key]
	return if typeof(v) == "number" and math.isfinite(v) then v else 0
end

-- Turns the network table into a State, dropping anything malformed.
local function readState(raw: { [string]: unknown }): State
	local dead: { DeadPet } = {}
	local rawDead = raw.DeadPets
	if typeof(rawDead) == "table" then
		for i, entry in rawDead :: { unknown } do
			if i > MAX_DEAD_PETS then
				break
			end
			if typeof(entry) == "table" then
				local e = entry :: { [string]: unknown }
				if typeof(e.Uid) == "string" and typeof(e.Name) == "string" then
					table.insert(dead, { Uid = e.Uid :: string, Name = e.Name :: string })
				end
			end
		end
	end
	return {
		Phase = if typeof(raw.Phase) == "string" then raw.Phase :: string else "",
		Wave = number(raw, "Wave"),
		EnemiesLeft = number(raw, "EnemiesLeft"),
		Gold = number(raw, "Gold"),
		PhaseEndsAt = number(raw, "PhaseEndsAt"),
		DeadPets = dead,
		ReviveCost = number(raw, "ReviveCost"),
		Stowed = raw.Stowed == true,
		RecallReadyAt = number(raw, "RecallReadyAt"),
		Down = raw.Down == true,
	}
end

---------------------------------------------------------------------------------------
-- Pets panel: recall + revives
---------------------------------------------------------------------------------------

local function recall()
	if state then
		Net.RequestRecallPets:FireServer()
	end
end

local function rebuildRevives(s: State)
	local keyParts = {}
	for _, pet in s.DeadPets do
		table.insert(keyParts, pet.Uid)
	end
	local key = table.concat(keyParts, ",")
	if key == reviveKey then
		return -- same pets as last time: keep the buttons
	end
	reviveKey = key
	for _, child in reviveList:GetChildren() do
		if child:IsA("GuiObject") then
			child:Destroy()
		end
	end
	for i, pet in s.DeadPets do
		local button = UiKit.depthButton(reviveList, `Revive {pet.Name} ({s.ReviveCost}g)`, PANEL_TEXT - 4, GREEN)
		button.button.Size = UDim2.fromOffset(260, 46)
		button.button.Position = UDim2.fromOffset(0, (i - 1) * 54)
		local uid = pet.Uid
		button.button.Activated:Connect(function()
			Net.RequestRevivePet:FireServer(uid)
		end)
	end
end

---------------------------------------------------------------------------------------
-- Perk cards
---------------------------------------------------------------------------------------

local function closePerks()
	local screen = perkScreen
	if screen then
		screen:Destroy()
	end
	perkScreen = nil
	perkTimer = nil
	CameraController.setMouseFree(false)
end

local function showPerks(offer: { string }, endsAt: number)
	closePerks()
	perkEndsAt = endsAt
	local holder = Instance.new("Frame")
	holder.Name = "PerkPick"
	holder.AnchorPoint = Vector2.new(0.5, 0.5)
	holder.Position = UDim2.fromScale(0.5, 0.52)
	local width = #offer * CARD_SIZE.X + (#offer - 1) * CARD_GAP
	holder.Size = UDim2.fromOffset(width, CARD_SIZE.Y + 110)
	holder.BackgroundTransparency = 1
	holder.Parent = gui
	UiKit.autoScale(holder)
	-- Motion goes on an inner frame (UiKit: one UIScale per element).
	local content = Instance.new("Frame")
	content.Size = UDim2.fromScale(1, 1)
	content.BackgroundTransparency = 1
	content.Parent = holder

	local title = UiKit.text(content, "Pick a perk!", PICK_TITLE)
	title.holder.Size = UDim2.new(1, 0, 0, 56)
	local timer = UiKit.text(content, "", SUB_TEXT)
	timer.holder.Size = UDim2.new(1, 0, 0, 30)
	timer.holder.Position = UDim2.fromOffset(0, 56)
	perkTimer = timer

	for i, id in offer do
		local perk = WaveConfig.Perks[id]
		if not perk then
			continue -- unknown id from the network: skip that card
		end
		local look = RARITY_COLORS[perk.Rarity] or GREY
		local card = UiKit.depthButton(content, "", CARD_TITLE, look)
		card.button.Size = UDim2.fromOffset(CARD_SIZE.X, CARD_SIZE.Y)
		card.button.Position = UDim2.fromOffset((i - 1) * (CARD_SIZE.X + CARD_GAP), 100)
		-- The card's words, laid out top to bottom on its face.
		local rarity = UiKit.text(card.face, string.upper(perk.Rarity), CARD_RARITY)
		rarity.holder.Size = UDim2.new(1, -20, 0, 34)
		rarity.holder.Position = UDim2.fromOffset(10, 16)
		local name = UiKit.text(card.face, perk.Name, CARD_TITLE)
		name.holder.Size = UDim2.new(1, -20, 0, 80)
		name.holder.Position = UDim2.fromOffset(10, 60)
		name.label.TextWrapped = true
		name.shadow.TextWrapped = true
		local body = UiKit.text(card.face, perk.Description, CARD_BODY)
		body.holder.Size = UDim2.new(1, -24, 0, 130)
		body.holder.Position = UDim2.fromOffset(12, 150)
		body.label.TextWrapped = true
		body.shadow.TextWrapped = true
		local index = i
		card.button.Activated:Connect(function()
			Net.RequestPickPerk:FireServer(index)
		end)
	end
	UiKit.popIn(content)
	perkScreen = holder
	-- Cards need clicking: free the mouse while they're up.
	CameraController.setMouseFree(true)
end

---------------------------------------------------------------------------------------
-- Spectating while down
---------------------------------------------------------------------------------------

-- A teammate still fighting in the arena, or nil.
local function teammateToWatch(): Player?
	for _, other in Players:GetPlayers() do
		if
			other ~= player
			and other:GetAttribute(Tags.InArena) == true
			and other:GetAttribute(Tags.Spectating) ~= true
		then
			local character = other.Character
			local humanoid = character and character:FindFirstChildOfClass("Humanoid")
			if humanoid and humanoid.Health > 0 then
				return other
			end
		end
	end
	return nil
end

local function updateSpectate(s: State?)
	local camera = Workspace.CurrentCamera
	if not camera then
		return
	end
	local down = s ~= nil and s.Down
	local character = player.Character
	local own = character and character:FindFirstChildOfClass("Humanoid")
	if down then
		local other = teammateToWatch()
		local theirs = other and other.Character and other.Character:FindFirstChildOfClass("Humanoid")
		if theirs and camera.CameraSubject ~= theirs then
			camera.CameraSubject = theirs
		end
		UiKit.setText(
			downText,
			if other then `You're down! Watching {other.DisplayName}. Back next wave.` else "You're down!"
		)
		downText.holder.Visible = true
	else
		if own and camera.CameraSubject ~= own then
			camera.CameraSubject = own -- back to watching yourself
		end
		downText.holder.Visible = false
	end
end

---------------------------------------------------------------------------------------
-- Per frame
---------------------------------------------------------------------------------------

local function phaseLine(s: State, t: number): string
	local left = math.max(math.ceil(s.PhaseEndsAt - t), 0)
	if s.Phase == "Wave" then
		return `{s.EnemiesLeft} enemies left`
	elseif s.Phase == "Starting" then
		return `Get ready... {left}`
	elseif s.Phase == "Picking" then
		return "Picking perks..."
	elseif s.Phase == "Shopping" then
		return `Shop open: {left}s`
	elseif s.Phase == "NextWave" then
		return `Next wave in {left}`
	end
	return ""
end

local function update()
	local s = state
	gui.Enabled = s ~= nil
	updateSpectate(s)
	if not s then
		return
	end
	local t = now()
	UiKit.setText(waveText, if s.Wave > 0 then `WAVE {s.Wave}` else "WAVE ARENA")
	UiKit.setText(subText, phaseLine(s, t))
	UiKit.setText(goldText, `{s.Gold} gold`)

	local cooldown = math.max(math.ceil(s.RecallReadyAt - t), 0)
	local label = if s.Stowed then "Send out pets (G)" else "Recall pets (G)"
	if cooldown > 0 then
		label = `{label} {cooldown}s`
	end
	UiKit.setText(recallButton.label, label)
	rebuildRevives(s)

	local timer = perkTimer
	if timer then
		local left = math.max(math.ceil(perkEndsAt - t), 0)
		UiKit.setText(timer, `{left}s left, then the rarest card is picked for you`)
	end
end

---------------------------------------------------------------------------------------
-- Setup
---------------------------------------------------------------------------------------

local function buildHud()
	local screen = Instance.new("ScreenGui")
	screen.Name = "WaveHud"
	screen.ResetOnSpawn = false
	screen.DisplayOrder = 5 -- under the Pets menu (10)
	screen.Enabled = false
	screen.Parent = player:WaitForChild("PlayerGui")
	gui = screen

	-- Top left: wave, phase line, gold.
	local corner = Instance.new("Frame")
	corner.Name = "WaveInfo"
	corner.Position = UDim2.fromOffset(LEFT, MARGIN)
	corner.Size = UDim2.fromOffset(320, 400)
	corner.BackgroundTransparency = 1
	corner.Parent = screen
	UiKit.autoScale(corner)
	waveText = UiKit.text(corner, "WAVE 1", WAVE_TEXT, Enum.TextXAlignment.Left)
	waveText.holder.Size = UDim2.new(1, 0, 0, 52)
	subText = UiKit.text(corner, "", SUB_TEXT, Enum.TextXAlignment.Left)
	subText.holder.Size = UDim2.new(1, 0, 0, 30)
	subText.holder.Position = UDim2.fromOffset(0, 52)
	local coin = UiKit.icon(corner, "Coin")
	coin.Size = UDim2.fromOffset(34, 34)
	coin.Position = UDim2.fromOffset(0, 90)
	goldText = UiKit.text(corner, "0 gold", GOLD_TEXT, Enum.TextXAlignment.Left)
	goldText.holder.Size = UDim2.new(1, -42, 0, 36)
	goldText.holder.Position = UDim2.fromOffset(42, 89)

	-- Pets panel under it: recall, then one revive button per fallen pet.
	local panel = Instance.new("Frame")
	panel.Name = "Pets"
	panel.Position = UDim2.fromOffset(0, 140)
	panel.Size = UDim2.fromOffset(270, 260)
	panel.BackgroundTransparency = 1
	panel.Parent = corner
	recallButton = UiKit.depthButton(panel, "Recall pets (G)", PANEL_TEXT, BLUE)
	recallButton.button.Size = UDim2.fromOffset(260, 50)
	recallButton.button.Activated:Connect(recall)
	local list = Instance.new("Frame")
	list.Name = "Revives"
	list.Position = UDim2.fromOffset(0, 62)
	list.Size = UDim2.fromOffset(270, 200)
	list.BackgroundTransparency = 1
	list.Parent = panel
	reviveList = list

	-- "You're down" line, upper middle (under the top-centre messages).
	local downHolder = Instance.new("Frame")
	downHolder.AnchorPoint = Vector2.new(0.5, 0)
	downHolder.Position = UDim2.fromScale(0.5, 0.22)
	downHolder.Size = UDim2.fromOffset(800, 50)
	downHolder.BackgroundTransparency = 1
	downHolder.Parent = screen
	UiKit.autoScale(downHolder)
	downText = UiKit.text(downHolder, "", 34)
	downText.holder.Size = UDim2.fromScale(1, 1)
	downText.holder.Visible = false
end

function WaveHudController.init()
	buildHud()
	-- On a touch screen the Recall button (left) is the way in; G and D-pad up otherwise.
	UserInputService.InputBegan:Connect(function(input, gameProcessed)
		if gameProcessed then
			return
		end
		if input.KeyCode == KEY_RECALL or input.KeyCode == PAD_RECALL then
			recall()
		end
	end)

	Net.WaveState.OnClientEvent:Connect(function(raw: unknown)
		if typeof(raw) ~= "table" then
			state = nil -- left the run (or bad data): hide everything
			closePerks()
			reviveKey = ""
			return
		end
		state = readState(raw :: { [string]: unknown })
	end)
	Net.PerkOffer.OnClientEvent:Connect(function(offer: unknown, endsAt: unknown)
		if typeof(offer) ~= "table" or typeof(endsAt) ~= "number" then
			closePerks() -- nil offer = the pick is over
			return
		end
		local ids: { string } = {}
		for i, id in offer :: { unknown } do
			if i > WaveConfig.PerkChoices then
				break
			end
			if typeof(id) == "string" then
				table.insert(ids, id)
			end
		end
		showPerks(ids, endsAt)
	end)
	RunService.RenderStepped:Connect(update)
end

return WaveHudController
