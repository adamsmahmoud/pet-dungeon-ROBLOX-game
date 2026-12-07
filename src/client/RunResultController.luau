--!strict
--[[
	RunResultController (client): the screen at the end of YOUR run (M6, restyled
	2026-12-06 from the ui-mockup specs ui-mockups/RunResult_Defeated.json and
	RunResult_Victory.json, Figma "Dungeon Critters UI").

	  Died     "Defeated" on a dusky slate panel (was coral with a gold rim until the
	           2026-12-06 playtest: the gold felt out of place on a loss): time, rooms cleared, enemies defeated, and a
	           "Back to hub" button that just closes it (you've already respawned in the hub).
	  Cleared  "Victory!" on a yellow panel: the same numbers plus the chest's rewards
	           (coins and pet XP). "Back to hub" asks the server to send you home
	           (Net.RequestLeaveRun); the server sends everyone home after
	           StageConfig.VictoryTime anyway.

	The look is the house style (cute and playful, thick outlines, candy colours) built from
	UiKit. Its motion (pop-in, count-up, squishy button, shine, blur) can be switched off
	piece by piece in ExperimentConfig.UiMotion.

	The server decides the outcome and the numbers (Net.RunResult); this only draws them.
	Values from the network are checked before use, and a bad one shows as 0.
	While the screen is up the mouse is freed (CameraController.setMouseFree, Enter also works), or the
	always-on shift-lock would keep the cursor stuck in the middle and the button could
	never be clicked.
]]

local Players = game:GetService("Players")
local ReplicatedStorage = game:GetService("ReplicatedStorage")
local UserInputService = game:GetService("UserInputService")

local Shared = ReplicatedStorage:WaitForChild("Shared")
local Net = require(Shared:WaitForChild("Net"))
local ExperimentConfig = require(Shared:WaitForChild("Config"):WaitForChild("ExperimentConfig"))

local CameraController = require(script.Parent:WaitForChild("CameraController"))
local UiKit = require(script.Parent:WaitForChild("UiKit"))

-- Look (cosmetic). Sizes are reference px on a 1280x720 screen (see UiKit), copied from
-- the mockup specs so the game matches what was checked.
type Theme = {
	title: string,
	top: Color3, -- panel gradient
	bottom: Color3,
	rim: Color3, -- the coloured band inside the black outline
	row: Color3, -- the darker strip behind each stat
}
local DEFEATED: Theme = {
	title = "Defeated",
	top = Color3.fromHex("#6b7290"),
	bottom = Color3.fromHex("#40455e"),
	rim = Color3.fromHex("#a8384a"), -- a muted red band: a loss, but no gold
	row = Color3.fromHex("#2e3245"),
}
local VICTORY: Theme = {
	title = "Victory!",
	top = Color3.fromHex("#ffe14d"),
	bottom = Color3.fromHex("#ffb800"),
	rim = Color3.fromHex("#ff7a00"),
	row = Color3.fromHex("#d97a00"),
}
local BUTTON_TOP = Color3.fromHex("#5dfe1f") -- green = the house style's "go" colour
local BUTTON_BOTTOM = Color3.fromHex("#2fd81a")
local BUTTON_SHADOW = Color3.fromHex("#13560a")

local PANEL_WIDTH = 600
local RIM = 5 -- the coloured band's width
local INNER_LINE = 1.3 -- thin black line between the band and the panel's body
local ROW_WIDTH, ROW_HEIGHT, ROW_STEP, FIRST_ROW = 520, 64, 76, 78
local ROW_ICON = 48
local SMALL_ICON = 40 -- the coin and paw inside the Rewards row
local TEXT_SIZE = 32
local TITLE_SIZE = 70
local TITLE_BOX = Vector2.new(460, 100)
local BUTTON_SIZE = Vector2.new(300, 96)
local BUTTON_BOTTOM_GAP = 26
local BUTTON_DEPTH = 7.68 -- the dark strip under the button's face
local BUTTON_TEXT_SIZE = 38
local BUTTON_TEXT = "Back to hub"
local MAX_NUMBER = 1e7 -- anything bigger from the network is a bad value
-- Keys that press "Back to hub" too (a mouse isn't the only way out: lesson LES-2026-023).
local BACK_KEYS = { Enum.KeyCode.Return, Enum.KeyCode.KeypadEnter, Enum.KeyCode.ButtonA }

local RunResultController = {}

local gui: ScreenGui? = nil -- the screen on display, if any
local goBack: (() -> ())? = nil -- what "Back to hub" does on the screen on display
local removeBlur: (() -> ())? = nil

-- A number field from the server's stats table, or 0 if missing or bad.
local function field(stats: { [unknown]: unknown }, key: string): number
	local value = stats[key]
	if typeof(value) ~= "number" or value ~= value or value < 0 or value > MAX_NUMBER then
		return 0
	end
	return math.floor(value)
end

local function close()
	goBack = nil
	if gui then
		gui:Destroy()
		gui = nil
	end
	if removeBlur then
		removeBlur()
		removeBlur = nil
	end
	CameraController.setMouseFree("RunResult", false)
end

local function formatTime(seconds: number): string
	return string.format("%d:%02d", seconds // 60, seconds % 60)
end

local function plain(n: number): string
	return tostring(n)
end

local function plus(n: number): string
	return `+{n}`
end

-- One count-up job: a text, its final number, how to write it, and the icon to bump.
type Count = { text: UiKit.Text, target: number, format: (number) -> string, icon: ImageLabel }

-- A text holder placed at (x, y) with size (w, h) inside `parent`.
local function placedText(
	parent: Instance,
	text: string,
	size: number,
	align: Enum.TextXAlignment,
	x: number,
	y: number,
	w: number,
	h: number
): UiKit.Text
	local t = UiKit.text(parent, text, size, align)
	t.holder.Position = UDim2.fromOffset(x, y)
	t.holder.Size = UDim2.fromOffset(w, h)
	return t
end

local function placedIcon(parent: Instance, name: string, x: number, y: number, size: number): ImageLabel
	local image = UiKit.icon(parent, name)
	image.Position = UDim2.fromOffset(x, y)
	image.Size = UDim2.fromOffset(size, size)
	return image
end

-- One stat strip: icon, name on the left, value on the right (counted up later).
local function statRow(parent: Instance, theme: Theme, index: number, icon: string, name: string): (Frame, ImageLabel)
	local row = UiKit.framed(parent, theme.row)
	row.Name = `{name}Row`
	row.Position = UDim2.fromOffset((PANEL_WIDTH - ROW_WIDTH) / 2, FIRST_ROW + (index - 1) * ROW_STEP)
	row.Size = UDim2.fromOffset(ROW_WIDTH, ROW_HEIGHT)
	local image = placedIcon(row, icon, 12, (ROW_HEIGHT - ROW_ICON) / 2, ROW_ICON)
	return row, image
end

-- The green "Back to hub" button with the house style's depth look: a dark strip under
-- a gradient face, one outline round both.
local function backButton(parent: Instance, panelHeight: number, died: boolean)
	local button = Instance.new("TextButton")
	button.Name = "BackButton"
	button.Text = ""
	button.AutoButtonColor = false
	button.BackgroundTransparency = 1
	button.Position =
		UDim2.fromOffset((PANEL_WIDTH - BUTTON_SIZE.X) / 2, panelHeight - BUTTON_BOTTOM_GAP - BUTTON_SIZE.Y)
	button.Size = UDim2.fromOffset(BUTTON_SIZE.X, BUTTON_SIZE.Y)
	button.Parent = parent

	-- Everything you see goes in `visual`, centred, so squish scales it from the middle.
	local visual = Instance.new("Frame")
	visual.Name = "Visual"
	visual.AnchorPoint = Vector2.new(0.5, 0.5)
	visual.Position = UDim2.fromScale(0.5, 0.5)
	visual.Size = UDim2.fromScale(1, 1)
	visual.BackgroundTransparency = 1
	visual.Parent = button

	local shadow = UiKit.framed(visual, BUTTON_SHADOW)
	shadow.Name = "Shadow"
	shadow.Size = UDim2.fromScale(1, 1)

	local face = Instance.new("Frame")
	face.Name = "Face"
	face.BackgroundColor3 = Color3.new(1, 1, 1)
	face.BorderSizePixel = 0
	face.Size = UDim2.new(1, 0, 1, -BUTTON_DEPTH)
	face.ClipsDescendants = true -- keeps the shine inside the face
	local corner = Instance.new("UICorner")
	corner.CornerRadius = UDim.new(0, 10)
	corner.Parent = face
	local gradient = Instance.new("UIGradient")
	gradient.Color = ColorSequence.new(BUTTON_TOP, BUTTON_BOTTOM)
	gradient.Rotation = 90
	gradient.Parent = face
	face.Parent = shadow

	local label = UiKit.text(face, BUTTON_TEXT, BUTTON_TEXT_SIZE)
	label.holder.Size = UDim2.fromScale(1, 1)
	label.holder.ZIndex = 2 -- above the shine

	UiKit.squish(button, visual)
	UiKit.shine(face)

	-- Activated = a click OR a tap, so this works on mobile too; Enter does the same.
	local function back()
		if not died then
			Net.RequestLeaveRun:FireServer() -- the server sends you home
		end
		close()
	end
	button.Activated:Connect(back)
	goBack = back
end

local function show(outcome: "Died" | "Cleared", stats: { [unknown]: unknown })
	close() -- one screen at a time
	local died = outcome == "Died"
	local theme = if died then DEFEATED else VICTORY
	local rowCount = if died then 3 else 4
	local panelHeight = FIRST_ROW
		+ rowCount * ROW_STEP
		- (ROW_STEP - ROW_HEIGHT)
		+ 24
		+ BUTTON_SIZE.Y
		+ BUTTON_BOTTOM_GAP

	local screen = Instance.new("ScreenGui")
	screen.Name = "RunResult"
	screen.ResetOnSpawn = false -- dying respawns you; the screen must survive that
	screen.DisplayOrder = 50 -- above the HUD and menus
	screen.ZIndexBehavior = Enum.ZIndexBehavior.Sibling

	-- root: centred, scaled to the screen size. content: the same box, animated by popIn
	-- (an element takes only one UIScale, so the two scales live on two frames).
	local root = Instance.new("Frame")
	root.Name = "Root"
	root.AnchorPoint = Vector2.new(0.5, 0.5)
	root.Position = UDim2.fromScale(0.5, 0.5)
	root.Size = UDim2.fromOffset(PANEL_WIDTH, panelHeight)
	root.BackgroundTransparency = 1
	root.Parent = screen
	UiKit.autoScale(root)

	local content = Instance.new("Frame")
	content.Name = "Content"
	content.AnchorPoint = Vector2.new(0.5, 0.5)
	content.Position = UDim2.fromScale(0.5, 0.5)
	content.Size = UDim2.fromScale(1, 1)
	content.BackgroundTransparency = 1
	content.Parent = root

	-- The panel: black outline, coloured rim, thin black line, gradient body.
	local rim = UiKit.framed(content, theme.rim)
	rim.Name = "Panel"
	rim.Size = UDim2.fromScale(1, 1)
	local body = Instance.new("Frame")
	body.Name = "Body"
	body.Position = UDim2.fromOffset(RIM, RIM)
	body.Size = UDim2.new(1, -2 * RIM, 1, -2 * RIM)
	body.BackgroundColor3 = Color3.new(1, 1, 1)
	body.BorderSizePixel = 0
	local bodyCorner = Instance.new("UICorner")
	bodyCorner.CornerRadius = UDim.new(0, 8)
	bodyCorner.Parent = body
	local bodyLine = Instance.new("UIStroke")
	bodyLine.Color = UiKit.Outline
	bodyLine.Thickness = INNER_LINE
	bodyLine.Parent = body
	local bodyGradient = Instance.new("UIGradient")
	bodyGradient.Color = ColorSequence.new(theme.top, theme.bottom)
	bodyGradient.Rotation = 90
	bodyGradient.Parent = body
	body.Parent = rim

	-- The title sits on the panel's top edge like a sticker (house style).
	local title = UiKit.text(content, theme.title, TITLE_SIZE)
	title.holder.AnchorPoint = Vector2.new(0.5, 0.5)
	title.holder.Position = UDim2.fromScale(0.5, 0)
	title.holder.Size = UDim2.fromOffset(TITLE_BOX.X, TITLE_BOX.Y)
	title.holder.ZIndex = 2

	-- The stat rows. Values start empty and are counted up below.
	local counts: { Count } = {}
	local function addStat(index: number, icon: string, name: string, target: number, format: (number) -> string)
		local row, image = statRow(content, theme, index, icon, name)
		placedText(row, name, TEXT_SIZE, Enum.TextXAlignment.Left, 72, 8, 280, 48)
		local value = placedText(row, "", TEXT_SIZE, Enum.TextXAlignment.Right, ROW_WIDTH - 16 - 120, 8, 120, 48)
		table.insert(counts, { text = value, target = target, format = format, icon = image })
	end

	local totalRooms = field(stats, "TotalRooms")
	addStat(1, "Clock", "Time", field(stats, "Seconds"), formatTime)
	-- A wave arena run (EXPERIMENT) sends Waves instead of a room count.
	if stats.Waves ~= nil then
		addStat(2, "Key", "Waves survived", field(stats, "Waves"), plain)
	else
		addStat(2, "Key", "Rooms cleared", field(stats, "Rooms"), function(n: number): string
			return `{n} / {totalRooms}`
		end)
	end
	addStat(3, "Sword", "Enemies defeated", field(stats, "Enemies"), plain)

	if not died then
		-- Rewards: coins and pet XP side by side on the right.
		local row = statRow(content, theme, 4, "Chest", "Rewards")
		placedText(row, "Rewards", TEXT_SIZE, Enum.TextXAlignment.Left, 72, 8, 140, 48)
		local coinIcon = placedIcon(row, "Coin", 222, (ROW_HEIGHT - SMALL_ICON) / 2, SMALL_ICON)
		local coins = placedText(row, "", TEXT_SIZE, Enum.TextXAlignment.Right, 272, 8, 74, 48)
		local pawIcon = placedIcon(row, "Paw", 356, (ROW_HEIGHT - SMALL_ICON) / 2, SMALL_ICON)
		local petXp = placedText(row, "", TEXT_SIZE, Enum.TextXAlignment.Right, 406, 8, 100, 48)
		table.insert(counts, { text = coins, target = field(stats, "Coins"), format = plus, icon = coinIcon })
		table.insert(counts, { text = petXp, target = field(stats, "PetXp"), format = plus, icon = pawIcon })
	end

	backButton(content, panelHeight, died)

	screen.Parent = Players.LocalPlayer:WaitForChild("PlayerGui")
	gui = screen
	CameraController.setMouseFree("RunResult", true)
	removeBlur = UiKit.blur()
	UiKit.popIn(content)

	-- Numbers count up one after another once the panel has landed.
	local motion = ExperimentConfig.UiMotion
	task.spawn(function()
		if motion.PopIn.Enabled then
			task.wait(motion.PopIn.Duration)
		end
		for _, count in counts do
			if gui ~= screen then
				return -- closed or replaced meanwhile
			end
			UiKit.countUp(count.text, count.target, count.format, count.icon)
			if motion.CountUp.Enabled then
				task.wait(motion.CountUp.Gap)
			end
		end
	end)
end

function RunResultController.init()
	UserInputService.InputBegan:Connect(function(input, gameProcessed)
		-- gameProcessed = typing in chat: Enter there sends the message, not this.
		if gameProcessed or not table.find(BACK_KEYS, input.KeyCode) then
			return
		end
		local action = goBack
		if action then
			action()
		end
	end)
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
