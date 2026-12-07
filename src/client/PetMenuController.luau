--!strict
--[[
	PetMenuController (client): the PETS button and the pets panel, where you equip and
	unequip the pets you own.

	Flow:
	  1. On start it asks the server for your pets (Net.RequestPetInventory). Asking,
	     rather than waiting for the server to send them, means it doesn't matter whether
	     this script or your save loaded first.
	  2. The server answers with Net.PetInventory (and sends it again whenever your pets
	     change: equip, XP, level up). The cards are rebuilt from that list.
	  3. EQUIP / UNEQUIP buttons only ASK (Net.RequestEquipPet). Nothing changes on screen
	     until the server's new list arrives, so the panel always shows the truth.

	Opening: the PETS button (phones, gamepad) or P on a keyboard. The button is hidden in
	the wave arena (Player attribute Tags.InArena; playtest 2026-12-06: clutter there,
	where the bottom-left pet card shows your pets instead). On PC the camera keeps
	the mouse locked to the middle of the screen (always shift-lock), and a locked cursor
	can't click the button, so P opens the menu and the mouse is freed while it's open.

	Equipping when every slot is full swaps out the pet equipped longest ago (with 1 slot:
	a straight swap).

	Look: house style, mockup ui-mockups/PetMenu.json, colour variant G (charcoal card
	strip on a warm grey panel, gold rim). Every size below is a reference pixel on a
	1280x720 screen (UiKit.autoScale scales the whole panel), copied from that spec.
	Colours and sizes are cosmetic constants here, not Config.
]]

local Players = game:GetService("Players")
local ReplicatedStorage = game:GetService("ReplicatedStorage")
local UserInputService = game:GetService("UserInputService")

local Shared = ReplicatedStorage:WaitForChild("Shared")
local Net = require(Shared:WaitForChild("Net"))
local Tags = require(Shared:WaitForChild("Tags"))
local PetRules = require(Shared:WaitForChild("Core"):WaitForChild("PetRules"))
local PetConfig = require(Shared:WaitForChild("Config"):WaitForChild("PetConfig"))

local CameraController = require(script.Parent:WaitForChild("CameraController"))
local UiKit = require(script.Parent:WaitForChild("UiKit"))

local KEY_MENU = Enum.KeyCode.P -- key binding, not a gameplay value
local MENU_DISPLAY_ORDER = 10 -- above the HUD (0), below the results screen (50)

-- The Pets button: a floating paw icon with "Pets" under it (house style HUD, mockup
-- ui-mockups/Hud_Touch.json). High on the left edge, clear of the phone thumbstick area.
local OPEN_BUTTON_POSITION = UDim2.new(0, 10, 0.22, 0)
local OPEN_ICON = 80
local OPEN_LABEL_HEIGHT = 38
local OPEN_LABEL_SIZE = 26
local OPEN_WIDTH = 100
local KEY_BADGE_SIZE = 26

-- Panel colours: variant G.
local PANEL_RIM = Color3.fromHex("#bb7b0a") -- gold band inside the black outline
local PANEL_BODY = Color3.fromHex("#4a4340") -- warm grey
local STRIP_COLOR = Color3.fromHex("#2b2624") -- charcoal tray behind the cards
local CARD_COLOR = Color3.new(1, 1, 1)
local XP_BACK = Color3.fromHex("#2b2b3a")
local XP_FILL = Color3.fromHex("#5ab4ff")
local TAG_TOP = Color3.fromHex("#5dfe1f") -- the green "Equipped" tag
local TAG_BOTTOM = Color3.fromHex("#2fd81a")
local EQUIP_LOOK: UiKit.ButtonLook = { -- green = the house style's "go" colour
	top = Color3.fromHex("#5dfe1f"),
	bottom = Color3.fromHex("#2fd81a"),
	shadow = Color3.fromHex("#13560a"),
}
local UNEQUIP_LOOK: UiKit.ButtonLook = {
	top = Color3.fromHex("#ffc23d"),
	bottom = Color3.fromHex("#ff8a00"),
	shadow = Color3.fromHex("#663700"),
}
local CLOSE_LOOK: UiKit.ButtonLook = {
	top = Color3.fromHex("#ff7682"),
	bottom = Color3.fromHex("#ff0a0f"),
	shadow = Color3.fromHex("#660406"),
}

-- Panel layout (from PetMenu.json).
local PANEL_SIZE = Vector2.new(820, 500)
local PANEL_DROP = 24 -- the panel sits this far below the screen centre (room for the title)
local RIM = 5
local INNER_LINE = 1.3
local TITLE_SIZE = 70
local TITLE_BOX = Vector2.new(220, 100)
local TITLE_X = 420 -- title centre, from the panel's left edge (it sits ON the top edge)
local TITLE_ICON = 96
local TITLE_ICON_X = 254
local CLOSE_SIZE = 96
local CLOSE_CENTRE = Vector2.new(800, 20) -- pokes out of the top-right corner
local CLOSE_TEXT_SIZE = 48
local SLOTS_TEXT_SIZE = 30
local SLOTS_BOX = Vector2.new(300, 44)
local SLOTS_RIGHT = 30 -- gap from the panel's right edge
local SLOTS_Y = 58
local STRIP_SIZE = Vector2.new(760, 350)
local STRIP_Y = 112
local STRIP_PADDING = 12 -- around the cards inside the strip

-- Card layout (from PetMenu.json). Four 172px cards + 16px gaps + padding = 760, the
-- strip's width; more pets wrap to new rows and the strip scrolls.
local CARD_SIZE = Vector2.new(172, 326)
local CARD_GAP = 16
local CARD_ART = 92
local CARD_ART_Y = 6
local NAME_SIZE = 28
local NAME_BOX = Vector2.new(160, 42)
local NAME_Y = 106
local LEVEL_SIZE = 24
local LEVEL_BOX = Vector2.new(160, 34)
local LEVEL_Y = 152
local XP_BAR = Vector2.new(140, 16)
local XP_Y = 194
local CARD_BUTTON = Vector2.new(148, 96)
local CARD_BUTTON_BOTTOM = 12
local CARD_BUTTON_TEXT = 30
local TAG_SIZE = Vector2.new(130, 40)
local TAG_TEXT_SIZE = 24
-- The tag sits on the card's top edge. The mockup centres it on the edge; here it's 8px
-- lower so it stays inside the scrolling strip (a ScrollingFrame cuts off anything that
-- sticks out of it).
local TAG_TOP_OFFSET = -STRIP_PADDING

local PetMenuController = {}

local player = Players.LocalPlayer

local root: Frame -- the whole panel; Visible = open
local content: Frame -- inside root, what pops in
local cards: ScrollingFrame
local slotsText: UiKit.Text
local entries: { PetRules.InventoryEntry } = {}

local function slotCount(): number
	local slots = player:GetAttribute("PetSlots") -- published by DataService
	return if typeof(slots) == "number" then slots else 0
end

-- A text placed at (x, y) with box (w, h) inside `parent`, centred.
local function placedText(parent: Instance, text: string, size: number, x: number, y: number, box: Vector2)
	local t = UiKit.text(parent, text, size)
	t.holder.Position = UDim2.fromOffset(x, y)
	t.holder.Size = UDim2.fromOffset(box.X, box.Y)
	return t
end

-- One pet card: picture, name, level, XP bar and its Equip/Unequip button.
local function card(entry: PetRules.InventoryEntry, def: PetConfig.PetDef, order: number)
	local level = PetRules.levelForXp(entry.Xp, PetConfig.XpForLevel)

	local frame = UiKit.framed(cards, CARD_COLOR)
	frame.Name = `{entry.Id}Card`
	frame.LayoutOrder = order -- UIGridLayout places cards in this order

	local art = UiKit.icon(frame, def.Icon)
	art.Position = UDim2.fromOffset((CARD_SIZE.X - CARD_ART) / 2, CARD_ART_Y)
	art.Size = UDim2.fromOffset(CARD_ART, CARD_ART)

	placedText(frame, def.DisplayName, NAME_SIZE, (CARD_SIZE.X - NAME_BOX.X) / 2, NAME_Y, NAME_BOX)
	placedText(frame, `Lv {level}`, LEVEL_SIZE, (CARD_SIZE.X - LEVEL_BOX.X) / 2, LEVEL_Y, LEVEL_BOX)

	-- XP bar: progress inside the current level (full at max level).
	local xpBack = UiKit.framed(frame, XP_BACK, nil, XP_BAR.Y / 2)
	xpBack.Name = "XpBar"
	xpBack.Position = UDim2.fromOffset((CARD_SIZE.X - XP_BAR.X) / 2, XP_Y)
	xpBack.Size = UDim2.fromOffset(XP_BAR.X, XP_BAR.Y)
	local thisLevelXp = PetConfig.XpForLevel[level]
	local nextLevelXp = PetConfig.XpForLevel[level + 1]
	local progress = if nextLevelXp then math.clamp((entry.Xp - thisLevelXp) / (nextLevelXp - thisLevelXp), 0, 1) else 1
	local xpFill = Instance.new("Frame")
	xpFill.Name = "Fill"
	xpFill.Size = UDim2.fromScale(progress, 1)
	xpFill.BackgroundColor3 = XP_FILL
	xpFill.BorderSizePixel = 0
	xpFill.Visible = progress > 0 -- a 0-wide rounded frame still draws a dot
	local fillCorner = Instance.new("UICorner")
	fillCorner.CornerRadius = UDim.new(0, XP_BAR.Y / 2)
	fillCorner.Parent = xpFill
	xpFill.Parent = xpBack

	local look = if entry.Equipped then UNEQUIP_LOOK else EQUIP_LOOK
	local action = UiKit.depthButton(frame, if entry.Equipped then "Unequip" else "Equip", CARD_BUTTON_TEXT, look)
	action.button.Name = "EquipButton"
	action.button.Position =
		UDim2.fromOffset((CARD_SIZE.X - CARD_BUTTON.X) / 2, CARD_SIZE.Y - CARD_BUTTON_BOTTOM - CARD_BUTTON.Y)
	action.button.Size = UDim2.fromOffset(CARD_BUTTON.X, CARD_BUTTON.Y)
	local uid, equip = entry.Uid, not entry.Equipped
	action.button.Activated:Connect(function()
		Net.RequestEquipPet:FireServer(uid, equip) -- a request: the server decides
	end)

	if entry.Equipped then
		local tag = UiKit.framed(frame, TAG_TOP, TAG_BOTTOM)
		tag.Name = "EquippedTag"
		tag.AnchorPoint = Vector2.new(0.5, 0)
		tag.Position = UDim2.new(0.5, 0, 0, TAG_TOP_OFFSET)
		tag.Size = UDim2.fromOffset(TAG_SIZE.X, TAG_SIZE.Y)
		tag.ZIndex = 3 -- above the picture
		local tagText = UiKit.text(tag, "Equipped", TAG_TEXT_SIZE)
		tagText.holder.Size = UDim2.fromScale(1, 1)
		tagText.holder.ZIndex = 3
	end
end

local function rebuild()
	for _, child in cards:GetChildren() do
		if child:IsA("Frame") then
			child:Destroy()
		end
	end

	-- Equipped first, then by name, so cards don't jump around between updates.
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
		card(entry, def, i)
	end

	UiKit.setText(slotsText, `Equipped {equippedCount} / {slotCount()}`)
end

-- The Pets button on the HUD (unchanged look: paw + "Pets", P badge on keyboards).
local function buildOpenButton(gui: ScreenGui): TextButton
	-- The whole icon + label area is the button, so it's easy to tap on a phone.
	local open = Instance.new("TextButton")
	open.Name = "PetsButton"
	open.Text = ""
	open.AutoButtonColor = false
	open.BackgroundTransparency = 1
	open.AnchorPoint = Vector2.new(0, 0.5)
	open.Position = OPEN_BUTTON_POSITION
	open.Size = UDim2.fromOffset(OPEN_WIDTH, OPEN_ICON + 2 + OPEN_LABEL_HEIGHT)
	open.Parent = gui
	UiKit.autoScale(open)
	local visual = Instance.new("Frame") -- what squishes (one UIScale per element)
	visual.Name = "Visual"
	visual.AnchorPoint = Vector2.new(0.5, 0.5)
	visual.Position = UDim2.fromScale(0.5, 0.5)
	visual.Size = UDim2.fromScale(1, 1)
	visual.BackgroundTransparency = 1
	visual.Parent = open
	local paw = UiKit.icon(visual, "Paw")
	paw.Position = UDim2.fromOffset((OPEN_WIDTH - OPEN_ICON) / 2, 0)
	paw.Size = UDim2.fromOffset(OPEN_ICON, OPEN_ICON)
	local openLabel = UiKit.text(visual, "Pets", OPEN_LABEL_SIZE)
	openLabel.holder.Position = UDim2.fromOffset(0, OPEN_ICON + 2)
	openLabel.holder.Size = UDim2.fromOffset(OPEN_WIDTH, OPEN_LABEL_HEIGHT)
	UiKit.squish(open, visual)
	-- Tell keyboard players the key (with a locked mouse the button can't be clicked):
	-- a small "P" on the paw's top-left corner, like the skill buttons' numbers.
	if UserInputService.KeyboardEnabled then
		local badge = UiKit.text(visual, "P", KEY_BADGE_SIZE)
		badge.holder.Position = UDim2.fromOffset(0, -6)
		badge.holder.Size = UDim2.fromOffset(KEY_BADGE_SIZE + 8, KEY_BADGE_SIZE + 12)
		badge.holder.ZIndex = 2
	end
	return open
end

local function buildPanel(gui: ScreenGui)
	-- root: centred and scaled to the screen. content: the same box, animated by popIn
	-- (an element takes only one UIScale, so the two scales live on two frames).
	root = Instance.new("Frame")
	root.Name = "Panel"
	root.AnchorPoint = Vector2.new(0.5, 0.5)
	root.Size = UDim2.fromOffset(PANEL_SIZE.X, PANEL_SIZE.Y)
	root.BackgroundTransparency = 1
	root.Visible = false
	root.Parent = gui
	local screenScale = UiKit.autoScale(root)
	-- A UIScale shrinks the frame and everything inside it, but not the frame's own
	-- Position, so the drop below centre is scaled here by hand.
	local function place()
		root.Position = UDim2.new(0.5, 0, 0.5, PANEL_DROP * screenScale.Scale)
	end
	place()
	screenScale:GetPropertyChangedSignal("Scale"):Connect(place)

	content = Instance.new("Frame")
	content.Name = "Content"
	content.AnchorPoint = Vector2.new(0.5, 0.5)
	content.Position = UDim2.fromScale(0.5, 0.5)
	content.Size = UDim2.fromScale(1, 1)
	content.BackgroundTransparency = 1
	content.Parent = root

	-- The panel: black outline, gold rim, thin black line, warm grey body.
	local rim = UiKit.framed(content, PANEL_RIM)
	rim.Name = "Rim"
	rim.Size = UDim2.fromScale(1, 1)
	local body = Instance.new("Frame")
	body.Name = "Body"
	body.Position = UDim2.fromOffset(RIM, RIM)
	body.Size = UDim2.new(1, -2 * RIM, 1, -2 * RIM)
	body.BackgroundColor3 = PANEL_BODY
	body.BorderSizePixel = 0
	local bodyCorner = Instance.new("UICorner")
	bodyCorner.CornerRadius = UDim.new(0, 8)
	bodyCorner.Parent = body
	local bodyLine = Instance.new("UIStroke")
	bodyLine.Color = UiKit.Outline
	bodyLine.Thickness = INNER_LINE
	bodyLine.Parent = body
	body.Parent = rim

	-- Title sticker on the top edge: paw icon + "Pets".
	local titleIcon = UiKit.icon(content, "Paw")
	titleIcon.AnchorPoint = Vector2.new(0.5, 0.5)
	titleIcon.Position = UDim2.fromOffset(TITLE_ICON_X, 0)
	titleIcon.Size = UDim2.fromOffset(TITLE_ICON, TITLE_ICON)
	titleIcon.ZIndex = 2
	local title = UiKit.text(content, "Pets", TITLE_SIZE)
	title.holder.AnchorPoint = Vector2.new(0.5, 0.5)
	title.holder.Position = UDim2.fromOffset(TITLE_X, 0)
	title.holder.Size = UDim2.fromOffset(TITLE_BOX.X, TITLE_BOX.Y)
	title.holder.ZIndex = 2

	-- "Equipped x / y", top right, right-aligned.
	slotsText = UiKit.text(content, "", SLOTS_TEXT_SIZE, Enum.TextXAlignment.Right)
	slotsText.holder.AnchorPoint = Vector2.new(1, 0)
	slotsText.holder.Position = UDim2.fromOffset(PANEL_SIZE.X - SLOTS_RIGHT, SLOTS_Y)
	slotsText.holder.Size = UDim2.fromOffset(SLOTS_BOX.X, SLOTS_BOX.Y)

	-- The charcoal strip, and inside it a scrolling grid of cards (eggs will add many).
	local strip = UiKit.framed(content, STRIP_COLOR)
	strip.Name = "Strip"
	strip.AnchorPoint = Vector2.new(0.5, 0)
	strip.Position = UDim2.fromOffset(PANEL_SIZE.X / 2, STRIP_Y)
	strip.Size = UDim2.fromOffset(STRIP_SIZE.X, STRIP_SIZE.Y)

	cards = Instance.new("ScrollingFrame")
	cards.Name = "Cards"
	cards.Size = UDim2.fromScale(1, 1)
	cards.BackgroundTransparency = 1
	cards.BorderSizePixel = 0
	cards.ScrollBarThickness = 6
	cards.ScrollingDirection = Enum.ScrollingDirection.Y
	cards.AutomaticCanvasSize = Enum.AutomaticSize.Y -- the canvas grows with the rows
	cards.CanvasSize = UDim2.new()
	cards.Parent = strip
	local padding = Instance.new("UIPadding")
	local pad = UDim.new(0, STRIP_PADDING)
	padding.PaddingTop, padding.PaddingBottom, padding.PaddingLeft, padding.PaddingRight = pad, pad, pad, pad
	padding.Parent = cards
	-- UIGridLayout: lays its siblings out in rows of equal cells, left to right.
	local grid = Instance.new("UIGridLayout")
	grid.CellSize = UDim2.fromOffset(CARD_SIZE.X, CARD_SIZE.Y)
	grid.CellPadding = UDim2.fromOffset(CARD_GAP, CARD_GAP)
	grid.SortOrder = Enum.SortOrder.LayoutOrder
	grid.Parent = cards

	-- The red X, poking out of the top-right corner.
	local close = UiKit.depthButton(content, "X", CLOSE_TEXT_SIZE, CLOSE_LOOK)
	close.button.Name = "CloseButton"
	close.button.AnchorPoint = Vector2.new(0.5, 0.5)
	close.button.Position = UDim2.fromOffset(CLOSE_CENTRE.X, CLOSE_CENTRE.Y)
	close.button.Size = UDim2.fromOffset(CLOSE_SIZE, CLOSE_SIZE)
	close.button.ZIndex = 2
	close.button.Activated:Connect(function()
		PetMenuController.setOpen(false)
	end)
end

local function build()
	local gui = Instance.new("ScreenGui")
	gui.Name = "PetMenu"
	gui.ResetOnSpawn = false -- survives respawns (lesson from combat-game)
	-- DisplayOrder decides which ScreenGui draws (and takes clicks) on top. The HUD guis
	-- are 0: without this the skill buttons could sit over the open panel and steal
	-- clicks. Below the results screen (50).
	gui.DisplayOrder = MENU_DISPLAY_ORDER
	-- Sibling: ZIndex only compares elements with the same parent, so each card's tag and
	-- button stack inside their own card.
	gui.ZIndexBehavior = Enum.ZIndexBehavior.Sibling

	local open = buildOpenButton(gui)
	buildPanel(gui)
	open.Activated:Connect(function()
		PetMenuController.setOpen(not root.Visible)
	end)
	-- Hidden while you're in a wave run, back when you leave it.
	local function showOpenButton()
		open.Visible = player:GetAttribute(Tags.InArena) ~= true
	end
	player:GetAttributeChangedSignal(Tags.InArena):Connect(showOpenButton)
	showOpenButton()

	gui.Parent = player:WaitForChild("PlayerGui")
end

function PetMenuController.setOpen(isOpen: boolean)
	local wasOpen = root.Visible
	root.Visible = isOpen
	CameraController.setMouseFree("PetMenu", isOpen) -- a free cursor to click with while it's open
	if isOpen then
		Net.RequestPetInventory:FireServer() -- fresh numbers each time it opens
		if not wasOpen then
			UiKit.popIn(content)
		end
	end
end

function PetMenuController.init()
	build()
	UserInputService.InputBegan:Connect(function(input, gameProcessed)
		if not gameProcessed and input.KeyCode == KEY_MENU then
			PetMenuController.setOpen(not root.Visible)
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
