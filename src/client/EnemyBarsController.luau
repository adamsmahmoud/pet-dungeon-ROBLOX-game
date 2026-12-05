--!strict
--[[
	EnemyBarsController (client, cosmetic): EXPERIMENTAL (ExperimentConfig, not final).
	Over every enemy's head, under Roblox's own name + health bar:
	  - an elite tag ("SHIELDED", "SWIFT", "VOLATILE") for elite variants
	  - a blue shield bar, while a Shielded elite still has shield
	  - a yellow stagger bar while it has build-up, and "STAGGERED" while it kneels

	Everything is read from Attributes the server puts on the enemy Model (DamageService,
	EnemyService), so this script decides nothing. Enemies are found by their tag
	(Tags.Enemy), the same way lock-on finds them.

	The BillboardGuis live in PlayerGui (with Adornee = the enemy's head) rather than
	inside the enemy, because a client can't add things to a server-owned model for
	everyone anyway, and ResetOnSpawn = false keeps them alive when you respawn.
]]

local CollectionService = game:GetService("CollectionService")
local Players = game:GetService("Players")
local ReplicatedStorage = game:GetService("ReplicatedStorage")
local RunService = game:GetService("RunService")
local Workspace = game:GetService("Workspace")

local Shared = ReplicatedStorage:WaitForChild("Shared")
local Tags = require(Shared:WaitForChild("Tags"))
local ExperimentConfig = require(Shared:WaitForChild("Config"):WaitForChild("ExperimentConfig"))

-- Look (cosmetic).
local GUI_SIZE = Vector2.new(120, 40) -- pixels
local GUI_HEIGHT = 4.2 -- studs above the head's centre (clear of Roblox's name + health bar)
local GUI_MAX_DISTANCE = 90 -- studs: hidden further away than this
local BAR_HEIGHT = 0.22 -- fraction of the gui's height per bar
local BAR_BACK = Color3.fromRGB(25, 25, 32)
local STAGGER_COLOR = Color3.fromRGB(255, 205, 60)
local SHIELD_COLOR = Color3.fromRGB(110, 185, 255)
local TEXT_STROKE = Color3.fromRGB(20, 20, 28)
local ELITE_COLORS: { [string]: Color3 } = {
	Shielded = Color3.fromRGB(110, 185, 255),
	Swift = Color3.fromRGB(110, 255, 170),
	Volatile = Color3.fromRGB(255, 100, 60),
}
local STAGGERED_TEXT = "STAGGERED"

local EnemyBarsController = {}

type Bars = {
	gui: BillboardGui,
	tag: TextLabel,
	shieldBack: Frame,
	shieldFill: Frame,
	staggerBack: Frame,
	staggerFill: Frame,
}

local bars: { [Model]: Bars } = {}
local playerGui: Instance

local function numberAttribute(model: Model, name: string): number
	local value = model:GetAttribute(name)
	return if typeof(value) == "number" then value else 0
end

local function makeBar(parent: Instance, y: number, color: Color3): (Frame, Frame)
	local back = Instance.new("Frame")
	back.AnchorPoint = Vector2.new(0.5, 0)
	back.Position = UDim2.fromScale(0.5, y)
	back.Size = UDim2.fromScale(0.85, BAR_HEIGHT)
	back.BackgroundColor3 = BAR_BACK
	back.BorderSizePixel = 0
	back.Visible = false
	back.Parent = parent
	local fill = Instance.new("Frame")
	fill.Size = UDim2.fromScale(0, 1)
	fill.BackgroundColor3 = color
	fill.BorderSizePixel = 0
	fill.Parent = back
	return back, fill
end

local function makeText(parent: Instance): TextLabel
	local label = Instance.new("TextLabel")
	label.Size = UDim2.fromScale(1, 0.4)
	label.BackgroundTransparency = 1
	label.Font = Enum.Font.FredokaOne
	label.TextScaled = true
	label.Text = ""
	label.Parent = parent
	local stroke = Instance.new("UIStroke")
	stroke.Color = TEXT_STROKE
	stroke.Thickness = 1.5
	stroke.Parent = label
	return label
end

local function add(model: Model)
	if bars[model] then
		return
	end
	local head = model:FindFirstChild("Head") or model:WaitForChild("Head", 5)
	if not (head and head:IsA("BasePart")) or not CollectionService:HasTag(model, Tags.Enemy) then
		return
	end
	local gui = Instance.new("BillboardGui")
	gui.Name = "EnemyBars"
	gui.Adornee = head
	gui.Size = UDim2.fromOffset(GUI_SIZE.X, GUI_SIZE.Y)
	gui.StudsOffset = Vector3.new(0, GUI_HEIGHT, 0)
	gui.MaxDistance = GUI_MAX_DISTANCE
	gui.ResetOnSpawn = false
	local tag = makeText(gui)
	local shieldBack, shieldFill = makeBar(gui, 0.45, SHIELD_COLOR)
	local staggerBack, staggerFill = makeBar(gui, 0.75, STAGGER_COLOR)
	gui.Parent = playerGui
	bars[model] = {
		gui = gui,
		tag = tag,
		shieldBack = shieldBack,
		shieldFill = shieldFill,
		staggerBack = staggerBack,
		staggerFill = staggerFill,
	}
end

local function remove(model: Model)
	local b = bars[model]
	if b then
		b.gui:Destroy()
		bars[model] = nil
	end
end

local function refresh(model: Model, b: Bars, t: number)
	-- Elite tag, or STAGGERED (which matters more) while it kneels.
	local staggered = t < numberAttribute(model, "StaggeredUntil")
	local elite = model:GetAttribute("Elite")
	if staggered then
		b.tag.Text = STAGGERED_TEXT
		b.tag.TextColor3 = STAGGER_COLOR
	elseif typeof(elite) == "string" and ELITE_COLORS[elite] then
		b.tag.Text = string.upper(elite)
		b.tag.TextColor3 = ELITE_COLORS[elite]
	else
		b.tag.Text = ""
	end

	local shieldMax = numberAttribute(model, "ShieldMax")
	local shield = numberAttribute(model, "Shield")
	b.shieldBack.Visible = shieldMax > 0 and shield > 0
	if b.shieldBack.Visible then
		b.shieldFill.Size = UDim2.fromScale(math.clamp(shield / shieldMax, 0, 1), 1)
	end

	local max = numberAttribute(model, "StaggerMax")
	local value = numberAttribute(model, "Stagger")
	b.staggerBack.Visible = max > 0 and (value > 0 or staggered)
	if b.staggerBack.Visible then
		-- Full while kneeling, so the bar reads as "maxed out".
		local fraction = if staggered then 1 else math.clamp(value / max, 0, 1)
		b.staggerFill.Size = UDim2.fromScale(fraction, 1)
	end
end

local function update()
	local t = Workspace:GetServerTimeNow()
	for model, b in bars do
		local humanoid = model:FindFirstChildOfClass("Humanoid")
		if not model:IsDescendantOf(Workspace) or not humanoid or humanoid.Health <= 0 then
			remove(model) -- dead or gone: no bars over a corpse
			continue
		end
		refresh(model, b, t)
	end
end

function EnemyBarsController.init()
	if not (ExperimentConfig.Stagger.Enabled or ExperimentConfig.Elites.Enabled) then
		return -- nothing to show
	end
	playerGui = Players.LocalPlayer:WaitForChild("PlayerGui")
	local function onTagged(instance: Instance)
		if instance:IsA("Model") then
			task.spawn(add, instance) -- add() may wait a moment for the head to replicate
		end
	end
	CollectionService:GetInstanceAddedSignal(Tags.Enemy):Connect(onTagged)
	CollectionService:GetInstanceRemovedSignal(Tags.Enemy):Connect(function(instance)
		if instance:IsA("Model") then
			remove(instance)
		end
	end)
	for _, instance in CollectionService:GetTagged(Tags.Enemy) do
		onTagged(instance)
	end
	RunService.Heartbeat:Connect(update)
end

return EnemyBarsController
