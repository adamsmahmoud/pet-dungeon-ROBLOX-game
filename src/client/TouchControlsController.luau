--!strict
--[[
	TouchControlsController (client, phones and tablets only): the on-screen ATTACK, DASH,
	SPRINT buttons, plus the EXPERIMENTAL BLOCK and HEAVY buttons (ExperimentConfig.Block /
	HeavyAttack), which you hold instead of tap. (The SIC 'EM pet button was removed
	2026-12-06: pets now follow your lock-on, and tapping an enemy locks on.)

	Why our own buttons instead of ContextActionService's built-in touch buttons: those
	are positioned inside Roblox's small button frame next to the jump button, not on the
	screen, so the positions given before put them in odd places (seen in the device
	emulator). Our own ScreenGui gives full control over size and position.

	Layout: a cluster around Roblox's jump button (bottom right), reachable with the right
	thumb. Roblox draws the jump button in one of two sizes depending on the screen
	(small phones vs bigger screens), so the cluster uses the same rule: a screen whose
	shorter side is 500 pixels or less counts as small.

	EXPERIMENT wave arena: while the Player attribute Tags.InArena is true, ATTACK, BLOCK and
	HEAVY are hidden (no melee there) and FIRE (hold), AIM (toggle) and RELOAD appear in
	their places; they call GunController. Pet recall is a button in the arena HUD itself.

	The buttons only call ActionController; all rules (cooldowns, combos) live there.
	Sizes and colours are cosmetic constants, not Config. Placeholder look until a
	ui-mockup pass designs the real HUD.
]]

local Players = game:GetService("Players")
local ReplicatedStorage = game:GetService("ReplicatedStorage")
local UserInputService = game:GetService("UserInputService")
local Workspace = game:GetService("Workspace")

local Tags = require(ReplicatedStorage:WaitForChild("Shared"):WaitForChild("Tags"))
local ActionController = require(script.Parent:WaitForChild("ActionController"))
local GunController = require(script.Parent:WaitForChild("GunController"))

-- Small-screen rule, matching Roblox's own touch controls.
local SMALL_SCREEN_SIDE = 500

-- Button layout per screen size. Offsets are pixels from the bottom-right corner to the
-- button's bottom-right corner. Roblox's jump button sits at about (25, 20) size 70 on a
-- small screen and (50, 90) size 120 on a bigger one; these go left of and above it.
type Layout = {
	size: number,
	smallSize: number,
	attack: Vector2,
	dash: Vector2,
	sprint: Vector2,
	block: Vector2,
	heavy: Vector2,
}
local SMALL_LAYOUT: Layout = {
	size = 76, -- ATTACK (the button pressed most, so the biggest)
	smallSize = 58, -- DASH and SPRINT
	attack = Vector2.new(105, 15),
	dash = Vector2.new(30, 100),
	sprint = Vector2.new(110, 105),
	block = Vector2.new(190, 100), -- left of SPRINT
	heavy = Vector2.new(30, 180), -- above DASH
}
local LARGE_LAYOUT: Layout = {
	size = 120,
	smallSize = 88,
	attack = Vector2.new(185, 80),
	dash = Vector2.new(60, 220),
	sprint = Vector2.new(190, 215),
	block = Vector2.new(320, 215), -- left of SPRINT
	heavy = Vector2.new(60, 340), -- above DASH
}

local BUTTON_COLOR = Color3.fromRGB(25, 25, 35)
local BUTTON_TRANSPARENCY = 0.35
local SPRINT_ON_COLOR = Color3.fromRGB(60, 160, 255)
local AIM_ON_COLOR = Color3.fromRGB(255, 170, 40)
local TEXT_COLOR = Color3.new(1, 1, 1)

local TouchControlsController = {}

local player = Players.LocalPlayer

local function makeButton(parent: Instance, text: string, size: number, offset: Vector2): TextButton
	local button = Instance.new("TextButton")
	button.Name = text
	button.AnchorPoint = Vector2.new(1, 1) -- positioned by its bottom-right corner
	button.Position = UDim2.new(1, -offset.X, 1, -offset.Y)
	button.Size = UDim2.fromOffset(size, size)
	button.BackgroundColor3 = BUTTON_COLOR
	button.BackgroundTransparency = BUTTON_TRANSPARENCY
	button.AutoButtonColor = true
	button.Font = Enum.Font.FredokaOne
	button.TextScaled = true
	button.TextColor3 = TEXT_COLOR
	button.Text = text

	local corner = Instance.new("UICorner")
	corner.CornerRadius = UDim.new(1, 0) -- fully round
	corner.Parent = button

	local padding = Instance.new("UIPadding")
	local pad = UDim.new(0.18, 0)
	padding.PaddingLeft = pad
	padding.PaddingRight = pad
	padding.PaddingTop = pad
	padding.PaddingBottom = pad
	padding.Parent = button

	button.Parent = parent
	return button
end

-- Fires on the finger going DOWN (not on release like Activated): attacks feel instant.
local function onPress(button: TextButton, action: () -> ())
	button.InputBegan:Connect(function(input)
		local kind = input.UserInputType
		if kind == Enum.UserInputType.Touch or kind == Enum.UserInputType.MouseButton1 then
			action()
		end
	end)
end

-- For HELD buttons: `action(true)` when the finger goes down, `action(false)` when THAT
-- finger lifts, even if it slid off the button first (a GuiButton's own InputEnded only
-- fires while the finger is still over it, which would leave you stuck blocking).
local function onHold(button: TextButton, action: (held: boolean) -> ())
	local holding: InputObject? = nil
	button.InputBegan:Connect(function(input)
		local kind = input.UserInputType
		if holding == nil and (kind == Enum.UserInputType.Touch or kind == Enum.UserInputType.MouseButton1) then
			holding = input
			action(true)
		end
	end)
	UserInputService.InputEnded:Connect(function(input)
		if input == holding then
			holding = nil
			action(false)
		end
	end)
end

function TouchControlsController.init()
	if not UserInputService.TouchEnabled then
		return -- PC and console: no on-screen buttons
	end
	local camera = Workspace.CurrentCamera
	local viewport = if camera then camera.ViewportSize else Vector2.new(1000, 1000)
	local layout = if math.min(viewport.X, viewport.Y) <= SMALL_SCREEN_SIDE then SMALL_LAYOUT else LARGE_LAYOUT

	local gui = Instance.new("ScreenGui")
	gui.Name = "TouchControls"
	gui.ResetOnSpawn = false -- survives respawns (lesson from combat-game)
	gui.Parent = player:WaitForChild("PlayerGui")

	local attack = makeButton(gui, "ATTACK", layout.size, layout.attack)
	local dash = makeButton(gui, "DASH", layout.smallSize, layout.dash)
	local sprint = makeButton(gui, "SPRINT", layout.smallSize, layout.sprint)
	local block = makeButton(gui, "BLOCK", layout.smallSize, layout.block)
	local heavy = makeButton(gui, "HEAVY", layout.smallSize, layout.heavy)

	onPress(attack, ActionController.attack)
	onPress(dash, ActionController.dash)
	onHold(block, ActionController.setBlock)
	onHold(heavy, ActionController.setHeavy)

	-- Arena buttons, in the melee buttons' places (only one set shows at a time).
	local fire = makeButton(gui, "FIRE", layout.size, layout.attack)
	local aim = makeButton(gui, "AIM", layout.smallSize, layout.block)
	local reload = makeButton(gui, "RELOAD", layout.smallSize, layout.heavy)
	onHold(fire, GunController.setTrigger)
	onPress(aim, function()
		local on = GunController.toggleAim()
		aim.BackgroundColor3 = if on then AIM_ON_COLOR else BUTTON_COLOR
	end)
	onPress(reload, GunController.reload)
	local function showArenaButtons()
		local inArena = player:GetAttribute(Tags.InArena) == true
		attack.Visible = not inArena
		block.Visible = not inArena
		heavy.Visible = not inArena
		fire.Visible = inArena
		aim.Visible = inArena
		reload.Visible = inArena
		aim.BackgroundColor3 = BUTTON_COLOR -- aim is off when the mode changes
	end
	showArenaButtons()
	player:GetAttributeChangedSignal(Tags.InArena):Connect(showArenaButtons)
	onPress(sprint, function()
		ActionController.toggleSprint()
		-- Sprint is a toggle on touch, so show whether it's on.
		sprint.BackgroundColor3 = if ActionController.isSprinting() then SPRINT_ON_COLOR else BUTTON_COLOR
	end)
end

return TouchControlsController
