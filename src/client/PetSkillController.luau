--!strict
--[[
	PetSkillController (client): EXPERIMENTAL pet skills (ExperimentConfig.PetSkills, not
	final). Keys 1-5 fire the skill of your pet in equip slot 1-5, and a row of buttons
	above your health bar shows each skill and its cooldown: the skill's icon (its Icon in
	ExperimentConfig) with its name underneath, its key on the corner, and a dark sweep plus
	seconds over the icon while it recharges (restyled 2026-12-06, house style). The buttons
	can be clicked or TAPPED, so this also works on mobile for now.

	The client only ASKS (Net.RequestPetSkill(slot)); PetService checks the cooldown,
	stun, target and range and deals the damage. The buttons read the Attributes the
	server keeps on each pet model:
	  OwnerId        whose pet it is (only YOUR pets get buttons)
	  Slot           its equip slot = which key fires it
	  PetId          its type, to look up the skill's name in ExperimentConfig
	  SkillReadyAt   server time the skill is ready again
	A dead pet's model is removed, so its button disappears with it.
]]

local CollectionService = game:GetService("CollectionService")
local Players = game:GetService("Players")
local ReplicatedStorage = game:GetService("ReplicatedStorage")
local RunService = game:GetService("RunService")
local UserInputService = game:GetService("UserInputService")
local Workspace = game:GetService("Workspace")

local Shared = ReplicatedStorage:WaitForChild("Shared")
local Net = require(Shared:WaitForChild("Net"))
local Tags = require(Shared:WaitForChild("Tags"))
local ExperimentConfig = require(Shared:WaitForChild("Config"):WaitForChild("ExperimentConfig"))

local UiKit = require(script.Parent:WaitForChild("UiKit"))

-- Keys and look (not gameplay values). Key N = slot N.
local SLOT_KEYS: { [Enum.KeyCode]: number } = {
	[Enum.KeyCode.One] = 1,
	[Enum.KeyCode.Two] = 2,
	[Enum.KeyCode.Three] = 3,
	[Enum.KeyCode.Four] = 4,
	[Enum.KeyCode.Five] = 5,
}
-- The look: one floating icon per skill with its name underneath and its key number on
-- the icon's corner (house style HUD, mockup ui-mockups/Hud_Touch.json). Sizes are
-- reference px, scaled to the screen by UiKit.autoScale. The whole icon + name area is the
-- button, so it's easy to tap on a phone.
local SLOT_WIDTH = 160
local ICON_SIZE = 80
local LABEL_HEIGHT = 36
local LABEL_SIZE = 24
local KEY_SIZE = 26
local TIMER_SIZE = 30
local SLOT_HEIGHT = ICON_SIZE + 4 + LABEL_HEIGHT
local BUTTON_GAP = 10
local BAR_BOTTOM_GAP = 54 -- screen pixels from the bottom: just above HudController's health bar
local COOLDOWN_TINT = Color3.fromRGB(110, 110, 120) -- the icon goes grey while cooling down
local COOLDOWN_SHADE = 0.45 -- transparency of the dark sweep over a cooling icon

local PetSkillController = {}

local player = Players.LocalPlayer
local bar: Frame

type Slot = {
	button: TextButton,
	petId: string, -- the pet type it was built for; a different pet in the slot = rebuild
	icon: ImageLabel,
	shade: Frame, -- the dark sweep: its height = the fraction of the cooldown left
	timer: UiKit.Text, -- seconds left, over the icon
}
local slots: { [number]: Slot } = {} -- slot number -> its button

local function numberAttribute(model: Instance, name: string): number
	local value = model:GetAttribute(name)
	return if typeof(value) == "number" then value else 0
end

-- Asks the server to fire slot `slot`'s skill. Skipped while the button shows a
-- cooldown, only to save a pointless request: the server checks again anyway.
local function fire(slot: number)
	local entry = slots[slot]
	if entry and entry.button:GetAttribute("Ready") then
		Net.RequestPetSkill:FireServer(slot)
	end
end

local function makeSlot(slot: number, petId: string, skill: ExperimentConfig.PetSkillDef): Slot
	local button = Instance.new("TextButton")
	button.Name = `Slot{slot}`
	button.LayoutOrder = slot -- the UIListLayout sorts by this: slot 1 on the left
	button.Size = UDim2.fromOffset(SLOT_WIDTH, SLOT_HEIGHT)
	button.Text = ""
	button.AutoButtonColor = false
	button.BackgroundTransparency = 1

	local visual = Instance.new("Frame") -- what squishes (one UIScale per element)
	visual.Name = "Visual"
	visual.AnchorPoint = Vector2.new(0.5, 0.5)
	visual.Position = UDim2.fromScale(0.5, 0.5)
	visual.Size = UDim2.fromScale(1, 1)
	visual.BackgroundTransparency = 1
	visual.Parent = button

	local icon = UiKit.icon(visual, skill.Icon)
	icon.Position = UDim2.fromOffset((SLOT_WIDTH - ICON_SIZE) / 2, 0)
	icon.Size = UDim2.fromOffset(ICON_SIZE, ICON_SIZE)

	-- The cooldown sweep: a dark rounded box over the icon, anchored at the bottom, that
	-- shrinks as the cooldown runs out.
	local shade = Instance.new("Frame")
	shade.Name = "Cooldown"
	shade.AnchorPoint = Vector2.new(0, 1)
	shade.Position = UDim2.fromScale(0, 1)
	shade.Size = UDim2.fromScale(1, 0)
	shade.BackgroundColor3 = Color3.new(0, 0, 0)
	shade.BackgroundTransparency = COOLDOWN_SHADE
	shade.BorderSizePixel = 0
	shade.ZIndex = 2
	local corner = Instance.new("UICorner")
	corner.CornerRadius = UDim.new(0, 12)
	corner.Parent = shade
	shade.Parent = icon

	local timer = UiKit.text(visual, "", TIMER_SIZE)
	timer.holder.Position = icon.Position
	timer.holder.Size = icon.Size
	timer.holder.ZIndex = 3

	local name = UiKit.text(visual, skill.DisplayName, LABEL_SIZE)
	name.holder.Position = UDim2.fromOffset(0, ICON_SIZE + 4)
	name.holder.Size = UDim2.fromOffset(SLOT_WIDTH, LABEL_HEIGHT)

	-- Key number on the icon's top-left corner (shown on every device: it also tells
	-- touch players which pet slot this is).
	local key = UiKit.text(visual, tostring(slot), KEY_SIZE)
	key.holder.Position = UDim2.fromOffset((SLOT_WIDTH - ICON_SIZE) / 2 - 22, -4)
	key.holder.Size = UDim2.fromOffset(34, 38)
	key.holder.ZIndex = 3

	UiKit.squish(button, visual)
	-- Activated fires for a mouse click AND a touch tap.
	button.Activated:Connect(function()
		fire(slot)
	end)
	button.Parent = bar
	return { button = button, petId = petId, icon = icon, shade = shade, timer = timer }
end

-- Every frame: one button per pet of yours that has a skill, showing its cooldown.
local function update()
	local t = Workspace:GetServerTimeNow()
	local seen: { [number]: boolean } = {}
	for _, model in CollectionService:GetTagged(Tags.Pet) do
		local slot = numberAttribute(model, "Slot")
		local petId = model:GetAttribute("PetId")
		if numberAttribute(model, "OwnerId") ~= player.UserId or slot < 1 or typeof(petId) ~= "string" then
			continue
		end
		local skill: ExperimentConfig.PetSkillDef? = ExperimentConfig.PetSkills.Skills[petId]
		if not skill then
			continue
		end
		seen[slot] = true
		local old: Slot? = slots[slot]
		if old and old.petId ~= petId then
			old.button:Destroy() -- a different pet moved into this slot
			old = nil
		end
		local entry = old or makeSlot(slot, petId, skill)
		slots[slot] = entry
		local left = numberAttribute(model, "SkillReadyAt") - t
		local ready = left <= 0
		entry.button:SetAttribute("Ready", ready)
		entry.icon.ImageColor3 = if ready then Color3.new(1, 1, 1) else COOLDOWN_TINT
		entry.shade.Size = UDim2.fromScale(1, if ready then 0 else math.clamp(left / skill.Cooldown, 0, 1))
		UiKit.setText(entry.timer, if ready then "" else string.format("%.1f", left))
	end
	-- Pet gone (dead, unequipped): remove its button.
	for slot, entry in slots do
		if not seen[slot] then
			entry.button:Destroy()
			slots[slot] = nil
		end
	end
end

function PetSkillController.init()
	if not ExperimentConfig.PetSkills.Enabled then
		return
	end
	local gui = Instance.new("ScreenGui")
	gui.Name = "PetSkills"
	gui.ResetOnSpawn = false -- keep it across respawns (it rebuilds from the pets anyway)
	local frame = Instance.new("Frame")
	frame.AnchorPoint = Vector2.new(0.5, 1)
	frame.Position = UDim2.new(0.5, 0, 1, -BAR_BOTTOM_GAP)
	frame.Size = UDim2.fromOffset(SLOT_WIDTH * 5 + BUTTON_GAP * 4, SLOT_HEIGHT)
	frame.BackgroundTransparency = 1
	frame.Parent = gui
	UiKit.autoScale(frame) -- scales around its anchor: the bottom centre stays put
	local layout = Instance.new("UIListLayout")
	layout.FillDirection = Enum.FillDirection.Horizontal
	layout.HorizontalAlignment = Enum.HorizontalAlignment.Center
	layout.SortOrder = Enum.SortOrder.LayoutOrder
	layout.Padding = UDim.new(0, BUTTON_GAP)
	layout.Parent = frame
	bar = frame
	gui.Parent = player:WaitForChild("PlayerGui")

	UserInputService.InputBegan:Connect(function(input, gameProcessed)
		-- gameProcessed = typing in chat etc.: "1" in a chat message mustn't fire a skill.
		if gameProcessed then
			return
		end
		local slot = SLOT_KEYS[input.KeyCode]
		if slot then
			fire(slot)
		end
	end)
	RunService.RenderStepped:Connect(update)
end

return PetSkillController
