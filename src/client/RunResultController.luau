--!strict
--[[
	RunResultController (client): the screen at the end of YOUR run (M6).

	  Died     Souls-style (design decision): the screen darkens and a red "YOU DIED"
	           fades in across a dark band. Then your run's numbers and a "Back to hub"
	           button that just closes it (you've already respawned in the hub).
	  Cleared  "STAGE CLEARED" in gold, the time, and the chest's rewards. "Back to hub"
	           asks the server to send you home (Net.RequestLeaveRun); the server sends
	           everyone home after StageConfig.VictoryTime anyway.

	The server decides the outcome and the numbers (Net.RunResult); this only draws them.
	Values from the network are checked before use, and a bad one is ignored.
	While the screen is up the mouse is freed (CameraController.setMouseFree), or the
	always-on shift-lock would keep the cursor stuck in the middle and the button could
	never be clicked.
]]

local Players = game:GetService("Players")
local ReplicatedStorage = game:GetService("ReplicatedStorage")
local TweenService = game:GetService("TweenService")

local Shared = ReplicatedStorage:WaitForChild("Shared")
local Net = require(Shared:WaitForChild("Net"))

local CameraController = require(script.Parent:WaitForChild("CameraController"))

-- Look (cosmetic).
local DIM_TRANSPARENCY = 0.45 -- the whole screen darkens to this
local BAND_TRANSPARENCY = 0.25
local BAND_HEIGHT = 0.22 -- fraction of the screen
local TITLE_FONT = Enum.Font.Garamond -- a serif, like the Souls games' death text
local BODY_FONT = Enum.Font.GothamMedium
local DIED_COLOR = Color3.fromRGB(170, 20, 25)
local CLEARED_COLOR = Color3.fromRGB(240, 195, 70)
local TEXT_COLOR = Color3.fromRGB(235, 230, 220)
local BUTTON_COLOR = Color3.fromRGB(45, 40, 38)
local BUTTON_TEXT_COLOR = Color3.fromRGB(240, 225, 190)
local FADE_IN = TweenInfo.new(1.6, Enum.EasingStyle.Sine)
local DETAILS_DELAY = 1.8 -- seconds before the numbers and the button appear
local MAX_NUMBER = 1e7 -- anything bigger from the network is a bad value
local DIED_TEXT = "YOU DIED"
local CLEARED_TEXT = "STAGE CLEARED"
local BUTTON_TEXT = "Back to hub"

local RunResultController = {}

local gui: ScreenGui? = nil -- the screen on display, if any

-- A number field from the server's stats table, or 0 if missing or bad.
local function field(stats: { [unknown]: unknown }, key: string): number
	local value = stats[key]
	if typeof(value) ~= "number" or value ~= value or value < 0 or value > MAX_NUMBER then
		return 0
	end
	return math.floor(value)
end

local function close()
	if gui then
		gui:Destroy()
		gui = nil
	end
	CameraController.setMouseFree(false)
end

local function label(
	parent: Instance,
	text: string,
	font: Enum.Font,
	color: Color3,
	y: number,
	height: number
): TextLabel
	local l = Instance.new("TextLabel")
	l.AnchorPoint = Vector2.new(0.5, 0.5)
	l.Position = UDim2.fromScale(0.5, y)
	l.Size = UDim2.fromScale(0.9, height)
	l.BackgroundTransparency = 1
	l.Font = font
	l.TextScaled = true
	l.TextColor3 = color
	l.Text = text
	l.Parent = parent
	return l
end

local function formatTime(seconds: number): string
	return string.format("%d:%02d", seconds // 60, seconds % 60)
end

local function show(outcome: "Died" | "Cleared", stats: { [unknown]: unknown })
	close() -- one screen at a time
	local died = outcome == "Died"

	local screen = Instance.new("ScreenGui")
	screen.Name = "RunResult"
	screen.ResetOnSpawn = false -- dying respawns you; the screen must survive that
	screen.IgnoreGuiInset = true -- cover the whole screen, Roblox's top bar area too
	screen.DisplayOrder = 50 -- above the HUD and menus

	local dim = Instance.new("Frame")
	dim.Size = UDim2.fromScale(1, 1)
	dim.BackgroundColor3 = Color3.new(0, 0, 0)
	dim.BackgroundTransparency = 1
	dim.BorderSizePixel = 0
	dim.Parent = screen

	local band = Instance.new("Frame")
	band.AnchorPoint = Vector2.new(0.5, 0.5)
	band.Position = UDim2.fromScale(0.5, 0.45)
	band.Size = UDim2.fromScale(1, BAND_HEIGHT)
	band.BackgroundColor3 = Color3.new(0, 0, 0)
	band.BackgroundTransparency = 1
	band.BorderSizePixel = 0
	band.Parent = screen

	local title = label(
		band,
		if died then DIED_TEXT else CLEARED_TEXT,
		TITLE_FONT,
		if died then DIED_COLOR else CLEARED_COLOR,
		0.5,
		0.7
	)
	title.TextTransparency = 1

	screen.Parent = Players.LocalPlayer:WaitForChild("PlayerGui")
	gui = screen
	CameraController.setMouseFree(true)

	TweenService:Create(dim, FADE_IN, { BackgroundTransparency = DIM_TRANSPARENCY }):Play()
	TweenService:Create(band, FADE_IN, { BackgroundTransparency = BAND_TRANSPARENCY }):Play()
	TweenService:Create(title, FADE_IN, { TextTransparency = 0 }):Play()

	-- The numbers and the button a moment later, so the title lands first.
	task.delay(DETAILS_DELAY, function()
		if gui ~= screen then
			return -- closed or replaced meanwhile
		end
		local rooms, total = field(stats, "Rooms"), field(stats, "TotalRooms")
		local line = `Rooms cleared: {rooms} / {total}    Time: {formatTime(field(stats, "Seconds"))}`
		label(screen, line, BODY_FONT, TEXT_COLOR, 0.62, 0.04)
		if not died then
			local coins, petXp = field(stats, "Coins"), field(stats, "PetXp")
			label(screen, `+{coins} coins    +{petXp} pet XP`, BODY_FONT, CLEARED_COLOR, 0.67, 0.045)
		end

		local button = Instance.new("TextButton")
		button.AnchorPoint = Vector2.new(0.5, 0.5)
		button.Position = UDim2.fromScale(0.5, 0.76)
		button.Size = UDim2.fromOffset(220, 54)
		button.BackgroundColor3 = BUTTON_COLOR
		button.Font = TITLE_FONT
		button.TextScaled = true
		button.TextColor3 = BUTTON_TEXT_COLOR
		button.Text = BUTTON_TEXT
		local corner = Instance.new("UICorner")
		corner.Parent = button
		local stroke = Instance.new("UIStroke")
		stroke.Color = if died then DIED_COLOR else CLEARED_COLOR
		stroke.Thickness = 2
		stroke.ApplyStrokeMode = Enum.ApplyStrokeMode.Border
		stroke.Parent = button
		-- Activated = a click OR a tap, so this works on mobile too.
		button.Activated:Connect(function()
			if not died then
				Net.RequestLeaveRun:FireServer() -- the server sends you home
			end
			close()
		end)
		button.Parent = screen
	end)
end

function RunResultController.init()
	Net.RunResult.OnClientEvent:Connect(function(outcome: unknown, stats: unknown)
		if (outcome ~= "Died" and outcome ~= "Cleared") or typeof(stats) ~= "table" then
			return
		end
		-- Cosmetic: a broken screen must never break anything else.
		-- Wrapped so pcall sees a `() -> ...any` function (show returns nothing).
		local function run(): ...any
			show(outcome, stats :: { [unknown]: unknown })
			return
		end
		local ok, err = pcall(run)
		if not ok then
			warn(`[cosmetic:runResult] {err}`)
		end
	end)
end

return RunResultController
