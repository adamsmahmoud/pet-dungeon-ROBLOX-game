--!strict
--[[
	WaveHudController (client, cosmetic + requests): the wave arena's screen
	(EXPERIMENT 2026-12-06, not final).

	Everything here only DRAWS what the server sends and ASKS for things; WaveService
	decides. What it shows, while you're in a run (Net.WaveState):
	  top centre    "WAVE 3", what's happening ("7 enemies left", "Next wave in 2")
	                (moved from the top left 2026-12-06: it overlapped the Pets button)
	  above health  your gold, on the health bar's top-left corner (2026-12-07), so your
	                numbers sit together where you already look
	  left          a Revive button per fallen pet (costs gold; RequestRevivePet)
	  bottom left   the recall line "G Recall pets" on your pets' card (PetSkillController
	                draws it; this file says what it reads and handles the G key). It was a
	                big button here until the 2026-12-06 playtest: too much space.
	  middle        the perk cards after each wave (Net.PerkOffer) on a slate panel with a
	                gold rim: they start face down and flip over one by one (Epic and
	                Legendary cards shine, more for Legendary); click one to pick it
	                (RequestPickPerk), with the seconds left before one is picked for you
	  while down    "You're down" and the camera follows a teammate (spectating)

	Placement avoids the existing HUD: saved coins top right, the Pets menu button middle
	left, health bottom centre, your pets' card bottom left. HudController's top-centre
	messages and boss bar are pushed down under the wave block (HudController.setTopReserve).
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
local ExperimentConfig = require(Shared:WaitForChild("Config"):WaitForChild("ExperimentConfig"))

local CameraController = require(script.Parent:WaitForChild("CameraController"))
local HudController = require(script.Parent:WaitForChild("HudController"))
local PetSkillController = require(script.Parent:WaitForChild("PetSkillController"))
local UiKit = require(script.Parent:WaitForChild("UiKit"))

local KEY_RECALL = Enum.KeyCode.G
local PAD_RECALL = Enum.KeyCode.DPadUp
local MAX_DEAD_PETS = 6 -- more rows than this from the network = bad data, ignored

-- Look (cosmetic).
local MARGIN = 20
local TOP_GAP = 4 -- reference px between Roblox's top bar and the wave block
local TOP_WIDTH = 460 -- the wave block's width (reference px)
local RESERVE_GAP = 6 -- screen px between the wave block and the messages under it
local WAVE_TEXT = 46
local SUB_TEXT = 24
local GOLD_TEXT = 28
local GOLD_COLOR = Color3.fromHex("#ffd43b")
local PANEL_TEXT = 22
local CARD_SIZE = Vector2.new(250, 320)
local CARD_GAP = 30
local CARD_TITLE = 30
local CARD_BODY = 22
local CARD_RARITY = 24
local PICK_TITLE = 44
local PANEL_PAD = 30 -- reference px between the slate panel's rim and the cards
local CARD_BACK_FILL = Color3.fromHex("#3b4158") -- the blank side of a card
local CARD_BACK_MARK = 90 -- the "?" on it
local GREEN = {
	top = Color3.fromHex("#5dfe1f"),
	bottom = Color3.fromHex("#2fd81a"),
	shadow = Color3.fromHex("#13560a"),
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
local topBlock: Frame
local waveText: UiKit.Text
local subText: UiKit.Text
local goldText: UiKit.Text
local goldHolder: Frame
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
	CameraController.setMouseFree("PerkPick", false)
end

-- The blank back of a perk card: covers the card's real face until it flips over.
local function cardBack(card: UiKit.DepthButton): Frame
	local back = UiKit.framed(card.visual, CARD_BACK_FILL)
	back.Name = "Back"
	back.Size = UDim2.fromScale(1, 1)
	back.ZIndex = 5 -- above the face (siblings: ZIndexBehavior Sibling)
	local mark = UiKit.text(back, "?", CARD_BACK_MARK)
	mark.holder.Size = UDim2.fromScale(1, 1)
	mark.label.TextColor3 = Color3.fromHex("#ffc93c") -- the panel's gold
	return back
end

local function showPerks(offer: { string }, endsAt: number)
	closePerks()
	perkEndsAt = endsAt
	local count = #offer
	local cardsWidth = count * CARD_SIZE.X + (count - 1) * CARD_GAP
	local holder = Instance.new("Frame")
	holder.Name = "PerkPick"
	holder.AnchorPoint = Vector2.new(0.5, 0.5)
	holder.Position = UDim2.fromScale(0.5, 0.54)
	holder.Size = UDim2.fromOffset(cardsWidth + 2 * PANEL_PAD, CARD_SIZE.Y + 110 + PANEL_PAD)
	holder.BackgroundTransparency = 1
	holder.Parent = gui
	UiKit.autoScale(holder)
	-- Motion goes on an inner frame (UiKit: one UIScale per element).
	local content = Instance.new("Frame")
	content.Size = UDim2.fromScale(1, 1)
	content.BackgroundTransparency = 1
	content.Parent = holder
	local panel, body = UiKit.slatePanel(content)
	panel.Size = UDim2.fromScale(1, 1)

	local title = UiKit.text(body, "Pick a perk!", PICK_TITLE)
	title.holder.Size = UDim2.new(1, 0, 0, 56)
	title.holder.Position = UDim2.fromOffset(0, 8)
	local timer = UiKit.text(body, "", SUB_TEXT)
	timer.holder.Size = UDim2.new(1, 0, 0, 30)
	timer.holder.Position = UDim2.fromOffset(0, 62)
	perkTimer = timer

	-- Cards start face down and turn over left to right once the panel has popped in.
	local motion = ExperimentConfig.UiMotion
	local firstFlip = if motion.PopIn.Enabled then motion.PopIn.Duration else 0
	local left = (holder.Size.X.Offset - cardsWidth) / 2 - 6 -- body starts inside the 6 px rim
	for i, id in offer do
		local perk = WaveConfig.Perks[id]
		if not perk then
			continue -- unknown id from the network: skip that card
		end
		local look = UiKit.RarityColors[perk.Rarity] or GREY
		local card = UiKit.depthButton(body, "", CARD_TITLE, look)
		card.button.Size = UDim2.fromOffset(CARD_SIZE.X, CARD_SIZE.Y)
		card.button.Position = UDim2.fromOffset(left + (i - 1) * (CARD_SIZE.X + CARD_GAP), 100)
		-- The card's words, laid out top to bottom on its face.
		local rarity = UiKit.text(card.face, string.upper(perk.Rarity), CARD_RARITY)
		rarity.holder.Size = UDim2.new(1, -20, 0, 34)
		rarity.holder.Position = UDim2.fromOffset(10, 16)
		local name = UiKit.text(card.face, perk.Name, CARD_TITLE)
		name.holder.Size = UDim2.new(1, -20, 0, 80)
		name.holder.Position = UDim2.fromOffset(10, 60)
		name.label.TextWrapped = true
		name.shadow.TextWrapped = true
		local text = UiKit.text(card.face, perk.Description, CARD_BODY)
		text.holder.Size = UDim2.new(1, -24, 0, 130)
		text.holder.Position = UDim2.fromOffset(12, 150)
		text.label.TextWrapped = true
		text.shadow.TextWrapped = true

		-- Face down until it has flipped: a click on a blank card does nothing.
		local revealed = false
		local back = cardBack(card)
		UiKit.flipReveal(card.visual, back, firstFlip + (i - 1) * motion.CardFlip.Gap, function()
			revealed = true
			UiKit.rarityFlair(card, perk.Rarity) -- Epic / Legendary shine
		end)
		local index = i
		card.button.Activated:Connect(function()
			if revealed then
				Net.RequestPickPerk:FireServer(index)
			end
		end)
	end
	UiKit.popIn(content)
	perkScreen = holder
	-- Cards need clicking: free the mouse while they're up.
	CameraController.setMouseFree("PerkPick", true)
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
	goldHolder.Visible = s ~= nil -- lives in HudController's ScreenGui, not ours
	updateSpectate(s)
	-- Keep HudController's top-centre messages and boss bar clear of the wave block.
	-- AbsoluteSize is in real screen pixels, so this follows the screen scale too.
	HudController.setTopReserve(if s then topBlock.AbsolutePosition.Y + topBlock.AbsoluteSize.Y + RESERVE_GAP else 0)
	if not s then
		PetSkillController.setRecall(nil, false) -- out of the arena: no recall line
		PetSkillController.setDeadPets({})
		return
	end
	-- Dead pets stay on the pets' card, struck through, until revived.
	local deadUids: { string } = {}
	for _, pet in s.DeadPets do
		table.insert(deadUids, pet.Uid)
	end
	PetSkillController.setDeadPets(deadUids)
	local t = now()
	UiKit.setText(waveText, if s.Wave > 0 then `WAVE {s.Wave}` else "WAVE ARENA")
	UiKit.setText(subText, phaseLine(s, t))
	UiKit.setText(goldText, `{s.Gold} gold`)

	local cooldown = math.max(math.ceil(s.RecallReadyAt - t), 0)
	local label = if s.Stowed then "Send out pets" else "Recall pets"
	if cooldown > 0 then
		label = `{label} {cooldown}s`
	end
	PetSkillController.setRecall(label, cooldown > 0)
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
	-- Sibling: ZIndex only compares elements with the same parent (a card's blank back
	-- covers just its own card).
	screen.ZIndexBehavior = Enum.ZIndexBehavior.Sibling
	screen.Enabled = false
	screen.Parent = player:WaitForChild("PlayerGui")
	gui = screen

	-- Top centre: "WAVE 3", then the phase line under it.
	local top = Instance.new("Frame")
	top.Name = "WaveInfo"
	top.AnchorPoint = Vector2.new(0.5, 0)
	top.Position = UDim2.new(0.5, 0, 0, TOP_GAP)
	top.Size = UDim2.fromOffset(TOP_WIDTH, 90)
	top.BackgroundTransparency = 1
	top.Parent = screen
	UiKit.autoScale(top) -- scales around its anchor: the top centre stays put
	topBlock = top
	waveText = UiKit.text(top, "WAVE 1", WAVE_TEXT)
	waveText.holder.Size = UDim2.new(1, 0, 0, 52)
	subText = UiKit.text(top, "", SUB_TEXT)
	subText.holder.Size = UDim2.new(1, 0, 0, 36)
	subText.holder.Position = UDim2.fromOffset(0, 52)

	-- Gold: coin + amount, sitting on the health bar's top-left corner. Parented to the
	-- bar itself (HudController), so it follows the bar wherever the bar is resized.
	local gold = Instance.new("Frame")
	gold.Name = "ArenaGold"
	gold.AnchorPoint = Vector2.new(0, 1) -- bottom-left corner on the bar's top-left
	gold.Position = UDim2.new(0, 0, 0, -6)
	gold.Size = UDim2.fromOffset(220, 34)
	gold.BackgroundTransparency = 1
	gold.Visible = false
	gold.Parent = HudController.healthBar()
	UiKit.autoScale(gold) -- scales around its anchor: stays on the bar's corner
	local coin = UiKit.icon(gold, "Coin")
	coin.Size = UDim2.fromOffset(30, 30)
	coin.Position = UDim2.fromOffset(0, 2)
	goldText = UiKit.text(gold, "0 gold", GOLD_TEXT, Enum.TextXAlignment.Left)
	goldText.label.TextColor3 = GOLD_COLOR -- yellow, like the coin
	goldText.holder.Size = UDim2.fromOffset(180, 34)
	goldText.holder.Position = UDim2.fromOffset(36, 0)
	goldHolder = gold

	-- Left edge (the Pets menu button that used to sit there is hidden in the arena):
	-- one revive button per fallen pet.
	local corner = Instance.new("Frame")
	corner.Name = "RevivePanel"
	corner.Position = UDim2.fromOffset(MARGIN, MARGIN)
	corner.Size = UDim2.fromOffset(320, 400)
	corner.BackgroundTransparency = 1
	corner.Parent = screen
	UiKit.autoScale(corner)
	local list = Instance.new("Frame")
	list.Name = "Revives"
	list.Position = UDim2.fromOffset(0, 140)
	list.Size = UDim2.fromOffset(270, 260)
	list.BackgroundTransparency = 1
	list.Parent = corner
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
	PetSkillController.onRecall(recall) -- tapping the recall line on the pets' card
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
