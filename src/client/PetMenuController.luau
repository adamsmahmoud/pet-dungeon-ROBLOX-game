--!strict
--[[
	PetMenuController (client): the PETS button and the pets panel, where you equip and
	unequip the pets you own.

	Flow:
	  1. On start it asks the server for your pets (Net.RequestPetInventory). Asking,
	     rather than waiting for the server to send them, means it doesn't matter whether
	     this script or your save loaded first.
	  2. The server answers with Net.PetInventory (and sends it again whenever your pets
	     change: equip, XP, level up). The panel is rebuilt from that list.
	  3. EQUIP / UNEQUIP buttons only ASK (Net.RequestEquipPet). Nothing changes on screen
	     until the server's new list arrives, so the panel always shows the truth.

	Opening: the PETS button (phones, gamepad) or P on a keyboard. On PC the camera keeps
	the mouse locked to the middle of the screen (always shift-lock), and a locked cursor
	can't click the button, so P opens the menu and the mouse is freed while it's open.

	Equipping when every slot is full swaps out the pet equipped longest ago (with 1 slot:
	a straight swap). Placeholder look until a ui-mockup pass; sizes and colours are
	cosmetic constants here, not Config.
]]

local Players = game:GetService("Players")
local ReplicatedStorage = game:GetService("ReplicatedStorage")
local UserInputService = game:GetService("UserInputService")

local Shared = ReplicatedStorage:WaitForChild("Shared")
local Net = require(Shared:WaitForChild("Net"))
local PetRules = require(Shared:WaitForChild("Core"):WaitForChild("PetRules"))
local PetConfig = require(Shared:WaitForChild("Config"):WaitForChild("PetConfig"))

local CameraController = require(script.Parent:WaitForChild("CameraController"))

local KEY_MENU = Enum.KeyCode.P -- key binding, not a gameplay value

-- Look (cosmetic).
local PANEL_SIZE = UDim2.new(0.5, 0, 0.6, 0)
local PANEL_MIN = Vector2.new(300, 240)
local PANEL_MAX = Vector2.new(520, 460)
local ROW_HEIGHT = 56
local OPEN_BUTTON_SIZE = UDim2.fromOffset(110, 40)
local OPEN_BUTTON_POSITION = UDim2.new(0, 12, 0.4, 0) -- left edge, above the thumbstick area
local DARK = Color3.fromRGB(25, 25, 35)
local ROW_COLOR = Color3.fromRGB(45, 45, 60)
local EQUIP_COLOR = Color3.fromRGB(70, 190, 90)
local UNEQUIP_COLOR = Color3.fromRGB(200, 70, 60)
local XP_COLOR = Color3.fromRGB(120, 170, 255)
local TEXT_COLOR = Color3.new(1, 1, 1)

local PetMenuController = {}

local player = Players.LocalPlayer

local panel: Frame
local list: ScrollingFrame
local slotsLabel: TextLabel
local entries: { PetRules.InventoryEntry } = {}

local function corner(parent: Instance, radius: number)
	local c = Instance.new("UICorner")
	c.CornerRadius = UDim.new(0, radius)
	c.Parent = parent
end

local function text(parent: Instance, value: string, size: UDim2, position: UDim2): TextLabel
	local label = Instance.new("TextLabel")
	label.BackgroundTransparency = 1
	label.Font = Enum.Font.FredokaOne
	label.TextScaled = true
	label.TextColor3 = TEXT_COLOR
	label.TextXAlignment = Enum.TextXAlignment.Left
	label.Text = value
	label.Size = size
	label.Position = position
	label.Parent = parent
	return label
end

local function slotCount(): number
	local slots = player:GetAttribute("PetSlots") -- published by DataService
	return if typeof(slots) == "number" then slots else 0
end

local function rebuild()
	for _, child in list:GetChildren() do
		if child:IsA("Frame") then
			child:Destroy()
		end
	end

	-- Equipped first, then by name, so the list doesn't jump around between updates.
	local sorted = table.clone(entries)
	table.sort(sorted, function(a, b)
		if a.Equipped ~= b.Equipped then
			return a.Equipped
		end
		if a.Id ~= b.Id then
			return a.Id < b.Id
		end
		return a.Uid < b.Uid
	end)

	local equippedCount = 0
	for i, entry in sorted do
		local def = PetConfig.Pets[entry.Id] :: PetConfig.PetDef?
		if not def then
			continue -- a pet type this client version doesn't know: skip, don't error
		end
		if entry.Equipped then
			equippedCount += 1
		end
		local level = PetRules.levelForXp(entry.Xp, PetConfig.XpForLevel)
		local toNext = PetRules.xpToNextLevel(entry.Xp, PetConfig.XpForLevel)

		local row = Instance.new("Frame")
		row.LayoutOrder = i
		row.Size = UDim2.new(1, -8, 0, ROW_HEIGHT)
		row.BackgroundColor3 = ROW_COLOR
		row.BorderSizePixel = 0
		row.Parent = list
		corner(row, 8)

		text(row, `{def.DisplayName}  Lv.{level}`, UDim2.new(0.62, 0, 0.45, 0), UDim2.new(0.03, 0, 0.08, 0))
		local xpText = if toNext then `{def.Kind}  ·  {toNext} XP to next level` else `{def.Kind}  ·  MAX LEVEL`
		text(row, xpText, UDim2.new(0.62, 0, 0.3, 0), UDim2.new(0.03, 0, 0.58, 0))

		-- XP bar: progress inside the current level.
		local xpBack = Instance.new("Frame")
		xpBack.Position = UDim2.new(0.03, 0, 0.92, 0)
		xpBack.Size = UDim2.new(0.6, 0, 0, 3)
		xpBack.BackgroundColor3 = DARK
		xpBack.BorderSizePixel = 0
		xpBack.Parent = row
		local thisLevelXp = PetConfig.XpForLevel[level]
		local nextLevelXp = PetConfig.XpForLevel[level + 1]
		local progress = if nextLevelXp
			then math.clamp((entry.Xp - thisLevelXp) / (nextLevelXp - thisLevelXp), 0, 1)
			else 1
		local xpFill = Instance.new("Frame")
		xpFill.Size = UDim2.fromScale(progress, 1)
		xpFill.BackgroundColor3 = XP_COLOR
		xpFill.BorderSizePixel = 0
		xpFill.Parent = xpBack

		local button = Instance.new("TextButton")
		button.AnchorPoint = Vector2.new(1, 0.5)
		button.Position = UDim2.new(0.97, 0, 0.5, 0)
		button.Size = UDim2.new(0.3, 0, 0.7, 0)
		button.BackgroundColor3 = if entry.Equipped then UNEQUIP_COLOR else EQUIP_COLOR
		button.Font = Enum.Font.FredokaOne
		button.TextScaled = true
		button.TextColor3 = TEXT_COLOR
		button.Text = if entry.Equipped then "UNEQUIP" else "EQUIP"
		button.Parent = row
		corner(button, 8)
		local uid, equip = entry.Uid, not entry.Equipped
		button.Activated:Connect(function()
			Net.RequestEquipPet:FireServer(uid, equip)
		end)
	end

	slotsLabel.Text = `Equipped {equippedCount} / {slotCount()}`
end

local function build()
	local gui = Instance.new("ScreenGui")
	gui.Name = "PetMenu"
	gui.ResetOnSpawn = false -- survives respawns (lesson from combat-game)

	local open = Instance.new("TextButton")
	open.Name = "PetsButton"
	open.AnchorPoint = Vector2.new(0, 0.5)
	open.Position = OPEN_BUTTON_POSITION
	open.Size = OPEN_BUTTON_SIZE
	open.BackgroundColor3 = DARK
	open.BackgroundTransparency = 0.2
	open.Font = Enum.Font.FredokaOne
	open.TextScaled = true
	open.TextColor3 = TEXT_COLOR
	open.Text = "PETS"
	open.Parent = gui
	corner(open, 10)

	panel = Instance.new("Frame")
	panel.Name = "Panel"
	panel.AnchorPoint = Vector2.new(0.5, 0.5)
	panel.Position = UDim2.fromScale(0.5, 0.5)
	panel.Size = PANEL_SIZE
	panel.BackgroundColor3 = DARK
	panel.BorderSizePixel = 0
	panel.Visible = false
	panel.Parent = gui
	corner(panel, 12)
	local limits = Instance.new("UISizeConstraint")
	limits.MinSize = PANEL_MIN
	limits.MaxSize = PANEL_MAX
	limits.Parent = panel

	text(panel, "Your Pets", UDim2.new(0.6, 0, 0, 30), UDim2.new(0.04, 0, 0, 8))
	slotsLabel = text(panel, "", UDim2.new(0.5, 0, 0, 20), UDim2.new(0.04, 0, 0, 40))

	local close = Instance.new("TextButton")
	close.AnchorPoint = Vector2.new(1, 0)
	close.Position = UDim2.new(1, -8, 0, 8)
	close.Size = UDim2.fromOffset(34, 34)
	close.BackgroundColor3 = UNEQUIP_COLOR
	close.Font = Enum.Font.FredokaOne
	close.TextScaled = true
	close.TextColor3 = TEXT_COLOR
	close.Text = "X"
	close.Parent = panel
	corner(close, 8)

	-- A scrolling list, so any number of pets fits (eggs will add many later).
	list = Instance.new("ScrollingFrame")
	list.Position = UDim2.new(0.04, 0, 0, 70)
	list.Size = UDim2.new(0.92, 0, 1, -80)
	list.BackgroundTransparency = 1
	list.BorderSizePixel = 0
	list.ScrollBarThickness = 6
	list.AutomaticCanvasSize = Enum.AutomaticSize.Y -- canvas grows with the rows
	list.CanvasSize = UDim2.new()
	list.Parent = panel
	local layout = Instance.new("UIListLayout")
	layout.Padding = UDim.new(0, 6)
	layout.SortOrder = Enum.SortOrder.LayoutOrder
	layout.Parent = list

	open.Activated:Connect(function()
		PetMenuController.setOpen(not panel.Visible)
	end)
	close.Activated:Connect(function()
		PetMenuController.setOpen(false)
	end)
	-- Tell keyboard players the key (with a locked mouse the button can't be clicked).
	if UserInputService.KeyboardEnabled then
		open.Text = "PETS [P]"
	end

	gui.Parent = player:WaitForChild("PlayerGui")
end

function PetMenuController.setOpen(isOpen: boolean)
	panel.Visible = isOpen
	CameraController.setMouseFree(isOpen) -- a free cursor to click with while it's open
	if isOpen then
		Net.RequestPetInventory:FireServer() -- fresh numbers each time it opens
	end
end

function PetMenuController.init()
	build()
	UserInputService.InputBegan:Connect(function(input, gameProcessed)
		if not gameProcessed and input.KeyCode == KEY_MENU then
			PetMenuController.setOpen(not panel.Visible)
		end
	end)
	Net.PetInventory.OnClientEvent:Connect(function(received: unknown)
		-- From the server, so trusted, but still checked so a bad list can't error the UI.
		if typeof(received) ~= "table" then
			return
		end
		local clean: { PetRules.InventoryEntry } = {}
		for _, e in received :: { any } do
			if
				typeof(e) == "table"
				and typeof(e.Uid) == "string"
				and typeof(e.Id) == "string"
				and typeof(e.Xp) == "number"
				and typeof(e.Equipped) == "boolean"
			then
				table.insert(clean, { Uid = e.Uid, Id = e.Id, Xp = e.Xp, Equipped = e.Equipped })
			end
		end
		entries = clean
		rebuild()
	end)
	player:GetAttributeChangedSignal("PetSlots"):Connect(rebuild)
	Net.RequestPetInventory:FireServer()
end

return PetMenuController
