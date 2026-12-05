--!strict
--[[
	PetSkillController (client): EXPERIMENTAL pet skills (ExperimentConfig.PetSkills, not
	final). Keys 1-5 fire the skill of your pet in equip slot 1-5, and a row of buttons
	above your health bar shows each skill and its cooldown. The buttons can be clicked or
	TAPPED, so this also works on mobile for now (the real mobile design is still open).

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

-- Keys and look (not gameplay values). Key N = slot N.
local SLOT_KEYS: { [Enum.KeyCode]: number } = {
	[Enum.KeyCode.One] = 1,
	[Enum.KeyCode.Two] = 2,
	[Enum.KeyCode.Three] = 3,
	[Enum.KeyCode.Four] = 4,
	[Enum.KeyCode.Five] = 5,
}
local BUTTON_SIZE = Vector2.new(130, 46) -- pixels
local BUTTON_GAP = 8
local BAR_BOTTOM_GAP = 56 -- pixels from the bottom: just above HudController's health bar
local READY_COLOR = Color3.fromRGB(255, 150, 50)
local COOLDOWN_COLOR = Color3.fromRGB(70, 70, 80)
local TEXT_COLOR = Color3.fromRGB(255, 255, 255)
local STROKE_COLOR = Color3.fromRGB(20, 20, 28)

local PetSkillController = {}

local player = Players.LocalPlayer
local bar: Frame
local buttons: { [number]: TextButton } = {} -- slot -> button

local function numberAttribute(model: Instance, name: string): number
	local value = model:GetAttribute(name)
	return if typeof(value) == "number" then value else 0
end

-- Asks the server to fire slot `slot`'s skill. Skipped while the button shows a
-- cooldown, only to save a pointless request: the server checks again anyway.
local function fire(slot: number)
	local button = buttons[slot]
	if button and button:GetAttribute("Ready") then
		Net.RequestPetSkill:FireServer(slot)
	end
end

local function makeButton(slot: number): TextButton
	local button = Instance.new("TextButton")
	button.Name = `Slot{slot}`
	button.LayoutOrder = slot -- the UIListLayout sorts by this: slot 1 on the left
	button.Size = UDim2.fromOffset(BUTTON_SIZE.X, BUTTON_SIZE.Y)
	button.AutoButtonColor = true
	button.Font = Enum.Font.FredokaOne
	button.TextScaled = true
	button.TextColor3 = TEXT_COLOR
	button.BorderSizePixel = 0
	local corner = Instance.new("UICorner")
	corner.Parent = button
	local stroke = Instance.new("UIStroke")
	stroke.Color = STROKE_COLOR
	stroke.Thickness = 1.5
	stroke.ApplyStrokeMode = Enum.ApplyStrokeMode.Contextual -- outlines the text only
	stroke.Parent = button
	-- Activated fires for a mouse click AND a touch tap.
	button.Activated:Connect(function()
		fire(slot)
	end)
	button.Parent = bar
	return button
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
		local button = buttons[slot] or makeButton(slot)
		buttons[slot] = button
		local left = numberAttribute(model, "SkillReadyAt") - t
		local ready = left <= 0
		button:SetAttribute("Ready", ready)
		button.BackgroundColor3 = if ready then READY_COLOR else COOLDOWN_COLOR
		button.Text = if ready then `[{slot}] {skill.DisplayName}` else `[{slot}] {string.format("%.1f", left)}s`
	end
	-- Pet gone (dead, unequipped): remove its button.
	for slot, button in buttons do
		if not seen[slot] then
			button:Destroy()
			buttons[slot] = nil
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
	frame.Size = UDim2.fromOffset(BUTTON_SIZE.X * 5 + BUTTON_GAP * 4, BUTTON_SIZE.Y)
	frame.BackgroundTransparency = 1
	frame.Parent = gui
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
