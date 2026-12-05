--!strict
--[[
	HudController (client, cosmetic): the gameplay HUD. For now, a health bar at the
	bottom centre of the screen, replacing Roblox's default top-right health bar, and
	short top-centre messages (HudController.showMessage, e.g. "You must be locked on...").

	How it stays correct across respawns:
	- The ScreenGui sets ResetOnSpawn = false. Otherwise Roblox deletes any GUI in
	  PlayerGui on every respawn, and the reference kept here would point at a dead
	  object (lesson from combat-game).
	- On every new character it disconnects the old Humanoid's connections and listens
	  to the new one's HealthChanged.

	Sizes use Scale (a fraction of the screen) with pixel limits, so the bar reads well on
	a phone and doesn't stretch absurdly on a wide monitor. Colours and sizes are
	cosmetic constants here, not Config (Config is for gameplay values). This is a working
	placeholder; the final look comes from a ui-mockup pass later.
]]

local Players = game:GetService("Players")
local ReplicatedStorage = game:GetService("ReplicatedStorage")
local StarterGui = game:GetService("StarterGui")
local TweenService = game:GetService("TweenService")

local Net = require(ReplicatedStorage:WaitForChild("Shared"):WaitForChild("Net"))

-- Look (cosmetic).
local BAR_WIDTH_SCALE = 0.32 -- fraction of the screen width
local BAR_MIN_WIDTH = 220 -- pixels
local BAR_MAX_WIDTH = 420
local BAR_HEIGHT = 22
local BAR_BOTTOM_GAP = 24 -- pixels from the bottom edge
local FRAME_COLOR = Color3.fromRGB(20, 20, 28)
local EMPTY_COLOR = Color3.fromRGB(60, 25, 30)
local FULL_COLOR = Color3.fromRGB(90, 220, 110)
local LOW_COLOR = Color3.fromRGB(235, 70, 60)
local LOW_FRACTION = 0.3 -- below this the bar turns red
local FILL_TWEEN = TweenInfo.new(0.15, Enum.EasingStyle.Quad, Enum.EasingDirection.Out)
local MESSAGE_TOP_GAP = 70 -- pixels below the top edge (clear of Roblox's top bar)
local MESSAGE_HEIGHT = 34
local MESSAGE_WIDTH_SCALE = 0.8
local MESSAGE_SECONDS = 2.5 -- how long a message stays before fading
local MESSAGE_FADE = TweenInfo.new(0.4)
local MESSAGE_COLOR = Color3.fromRGB(255, 225, 120)
local MAX_NOTIFY_LENGTH = 200 -- longer server messages are ignored (a bad value, not text)

local HudController = {}

local player = Players.LocalPlayer

local fill: Frame
local label: TextLabel
local message: TextLabel
local messageStroke: UIStroke
local messageCount = 0 -- bumped per message, so an older message's timer can't hide a newer one
local humanoidConnections: { RBXScriptConnection } = {}

local function build()
	local gui = Instance.new("ScreenGui")
	gui.Name = "Hud"
	gui.ResetOnSpawn = false -- survives respawns (see header)
	gui.IgnoreGuiInset = false

	local bar = Instance.new("Frame")
	bar.Name = "HealthBar"
	bar.AnchorPoint = Vector2.new(0.5, 1) -- positioned by its bottom-centre point
	bar.Position = UDim2.new(0.5, 0, 1, -BAR_BOTTOM_GAP)
	bar.Size = UDim2.new(BAR_WIDTH_SCALE, 0, 0, BAR_HEIGHT)
	bar.BackgroundColor3 = EMPTY_COLOR
	bar.BorderSizePixel = 0
	bar.Parent = gui

	-- Keeps the Scale width between two pixel limits.
	local limits = Instance.new("UISizeConstraint")
	limits.MinSize = Vector2.new(BAR_MIN_WIDTH, BAR_HEIGHT)
	limits.MaxSize = Vector2.new(BAR_MAX_WIDTH, BAR_HEIGHT)
	limits.Parent = bar

	local corner = Instance.new("UICorner")
	corner.CornerRadius = UDim.new(0, 6)
	corner.Parent = bar

	local stroke = Instance.new("UIStroke")
	stroke.Color = FRAME_COLOR
	stroke.Thickness = 3
	stroke.Parent = bar

	fill = Instance.new("Frame")
	fill.Name = "Fill"
	fill.Size = UDim2.fromScale(1, 1)
	fill.BackgroundColor3 = FULL_COLOR
	fill.BorderSizePixel = 0
	fill.Parent = bar
	local fillCorner = Instance.new("UICorner")
	fillCorner.CornerRadius = UDim.new(0, 6)
	fillCorner.Parent = fill

	label = Instance.new("TextLabel")
	label.Name = "Value"
	label.Size = UDim2.fromScale(1, 1)
	label.BackgroundTransparency = 1
	label.Font = Enum.Font.FredokaOne
	label.TextScaled = true
	label.TextColor3 = Color3.new(1, 1, 1)
	label.Text = ""
	label.ZIndex = 2
	label.Parent = bar
	local labelStroke = Instance.new("UIStroke")
	labelStroke.Color = FRAME_COLOR
	labelStroke.Thickness = 2
	labelStroke.Parent = label

	-- Top-centre message line, hidden until showMessage().
	message = Instance.new("TextLabel")
	message.Name = "Message"
	message.AnchorPoint = Vector2.new(0.5, 0)
	message.Position = UDim2.new(0.5, 0, 0, MESSAGE_TOP_GAP)
	message.Size = UDim2.new(MESSAGE_WIDTH_SCALE, 0, 0, MESSAGE_HEIGHT)
	message.BackgroundTransparency = 1
	message.Font = Enum.Font.FredokaOne
	message.TextScaled = true
	message.TextColor3 = MESSAGE_COLOR
	message.Text = ""
	message.Visible = false
	message.Parent = gui
	messageStroke = Instance.new("UIStroke")
	messageStroke.Color = FRAME_COLOR
	messageStroke.Thickness = 2
	messageStroke.Parent = message

	gui.Parent = player:WaitForChild("PlayerGui")
end

-- Shows `text` at the top centre for a few seconds, replacing any message already there.
function HudController.showMessage(text: string)
	messageCount += 1
	local mine = messageCount
	message.Text = text
	message.TextTransparency = 0
	messageStroke.Transparency = 0
	message.Visible = true
	task.delay(MESSAGE_SECONDS, function()
		if messageCount ~= mine then
			return -- a newer message took over
		end
		-- The outline fades with the text (it has its own transparency).
		TweenService:Create(messageStroke, MESSAGE_FADE, { Transparency = 1 }):Play()
		local fade = TweenService:Create(message, MESSAGE_FADE, { TextTransparency = 1 })
		fade.Completed:Connect(function()
			if messageCount == mine then
				message.Visible = false
			end
		end)
		fade:Play()
	end)
end

local function show(health: number, maxHealth: number)
	local fraction = if maxHealth > 0 then math.clamp(health / maxHealth, 0, 1) else 0
	TweenService:Create(fill, FILL_TWEEN, { Size = UDim2.fromScale(fraction, 1) }):Play()
	fill.BackgroundColor3 = if fraction <= LOW_FRACTION then LOW_COLOR else FULL_COLOR
	label.Text = `{math.ceil(health)} / {math.ceil(maxHealth)}`
end

local function onCharacterAdded(character: Model)
	for _, c in humanoidConnections do
		c:Disconnect()
	end
	humanoidConnections = {}

	local humanoid = character:WaitForChild("Humanoid", 10)
	if not (humanoid and humanoid:IsA("Humanoid")) or player.Character ~= character then
		return
	end
	local function refresh()
		show(humanoid.Health, humanoid.MaxHealth)
	end
	table.insert(humanoidConnections, humanoid.HealthChanged:Connect(refresh))
	-- MaxHealth is set by the server a moment after spawning, so watch it too.
	table.insert(humanoidConnections, humanoid:GetPropertyChangedSignal("MaxHealth"):Connect(refresh))
	refresh()
end

function HudController.init()
	-- Hide Roblox's built-in health bar; ours replaces it. SetCoreGuiEnabled can fail if
	-- called before the core scripts are ready, hence the pcall (with a warning, never silent).
	local ok, err = pcall(function()
		StarterGui:SetCoreGuiEnabled(Enum.CoreGuiType.Health, false)
	end)
	if not ok then
		warn(`[HudController] couldn't hide the default health bar: {err}`)
	end

	build()
	-- Server messages ("Room 2 cleared!", "Ember Pup fell!"). Checked like any network value.
	Net.Notify.OnClientEvent:Connect(function(text: unknown)
		if typeof(text) == "string" and #text <= MAX_NOTIFY_LENGTH then
			HudController.showMessage(text)
		end
	end)
	player.CharacterAdded:Connect(onCharacterAdded)
	if player.Character then
		task.spawn(onCharacterAdded, player.Character)
	end
end

return HudController
