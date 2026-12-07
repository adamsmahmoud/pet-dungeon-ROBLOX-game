--!strict
--[[
	UiKit (client, cosmetic): the building blocks of the house UI style (brain REF-2026-002),
	shared by RunResultController, PetMenuController and PetSkillController so every
	screen looks and moves the same way.

	Sizes are "reference pixels" on a 1280x720 screen, the same unit as the ui-mockup specs
	in ui-mockups/*.json. UiKit.autoScale puts a UIScale on a top-level element and keeps it
	at min(width / 1280, height / 720), so a 600px panel is 600px on a 1280x720 window,
	300px on a 640x360 phone and 900px on a 1920x1080 monitor: the same proportions the
	mockup checked at every size.

	Look:
	  text      white heavy rounded text, a thick black outline (UIStroke) and a black drop
	            shadow (a second black copy behind it, nudged down)
	  icon      an IconConfig picture (ImageLabel, ScaleType Fit)
	  framed    a rounded box with the chunky black outline
  depthButton  a gradient button on a darker strip, so it looks pressable

	Motion (each can be switched off in ExperimentConfig.UiMotion):
	  popIn, countUp, squish, shine, rarityFlair, flipReveal (see each function).

	Shared looks (2026-12-07): RarityColors (Common grey .. Legendary gold, used by the perk
	cards and the shop) and slatePanel (dark slate with a gold rim: perk pick, shop).
]]

local ReplicatedStorage = game:GetService("ReplicatedStorage")
local TweenService = game:GetService("TweenService")
local Workspace = game:GetService("Workspace")

local Config = ReplicatedStorage:WaitForChild("Shared"):WaitForChild("Config")
local ExperimentConfig = require(Config:WaitForChild("ExperimentConfig"))
local IconConfig = require(Config:WaitForChild("IconConfig"))

-- Look constants (cosmetic, from the house style file ui-mockup/styles/house.json).
local REFERENCE = Vector2.new(1280, 720)
local FONT = Enum.Font.FredokaOne
local OUTLINE = Color3.fromRGB(5, 5, 5)
local TEXT_STROKE = 0.11 -- outline thickness, as a fraction of the text size
local TEXT_DROP = 0.08 -- drop shadow offset, as a fraction of the text size
local STROKE = 3.3 -- box outline, reference px
local RADIUS = 12 -- corner rounding, reference px

local UiKit = {}

UiKit.Font = FONT
UiKit.Outline = OUTLINE

-- The scale for the current screen size: 1 at 1280x720.
function UiKit.screenScale(): number
	local camera = Workspace.CurrentCamera
	local size = if camera then camera.ViewportSize else REFERENCE
	return math.min(size.X / REFERENCE.X, size.Y / REFERENCE.Y)
end

-- Adds a UIScale to `object` that follows the screen size (see the header). Returns it,
-- so motion (popIn, squish) can multiply on top through a second, inner UIScale.
function UiKit.autoScale(object: GuiObject): UIScale
	local scale = Instance.new("UIScale")
	scale.Name = "ScreenScale"
	scale.Scale = UiKit.screenScale()
	scale.Parent = object
	local camera = Workspace.CurrentCamera
	if camera then
		local connection = camera:GetPropertyChangedSignal("ViewportSize"):Connect(function()
			scale.Scale = UiKit.screenScale()
		end)
		-- Disconnect when the element goes away, so dead screens don't pile up connections.
		object.Destroying:Connect(function()
			connection:Disconnect()
		end)
	end
	return scale
end

-- The card colours for each rarity (perk cards, shop items): a ButtonLook each.
UiKit.RarityColors = {
	Common = {
		top = Color3.fromHex("#c9d3dd"),
		bottom = Color3.fromHex("#8d9aa8"),
		shadow = Color3.fromHex("#4a545e"),
	},
	Rare = { top = Color3.fromHex("#6ec3ff"), bottom = Color3.fromHex("#2f7dff"), shadow = Color3.fromHex("#16397a") },
	Epic = { top = Color3.fromHex("#d39bff"), bottom = Color3.fromHex("#9b45f2"), shadow = Color3.fromHex("#4b1d7a") },
	Legendary = {
		top = Color3.fromHex("#ffe14d"),
		bottom = Color3.fromHex("#ffb800"),
		shadow = Color3.fromHex("#8a5a00"),
	},
}

export type Text = {
	holder: Frame, -- position and size this
	label: TextLabel, -- the visible text (set .Text on both through UiKit.setText)
	shadow: TextLabel,
}

-- Outlined text with a drop shadow. `size` = text size in reference px; `align` =
-- Left/Center/Right. The holder is transparent and positioned by the caller.
function UiKit.text(parent: Instance, text: string, size: number, align: Enum.TextXAlignment?): Text
	local holder = Instance.new("Frame")
	holder.BackgroundTransparency = 1
	holder.BorderSizePixel = 0

	local function make(name: string, color: Color3, offsetY: number, z: number): TextLabel
		local label = Instance.new("TextLabel")
		label.Name = name
		label.ZIndex = z
		label.Size = UDim2.fromScale(1, 1)
		label.Position = UDim2.fromOffset(0, offsetY)
		label.BackgroundTransparency = 1
		label.Font = FONT
		label.TextSize = size
		label.TextColor3 = color
		label.Text = text
		label.TextXAlignment = align or Enum.TextXAlignment.Center
		label.TextYAlignment = Enum.TextYAlignment.Center
		local stroke = Instance.new("UIStroke")
		stroke.Color = OUTLINE
		stroke.Thickness = size * TEXT_STROKE
		stroke.LineJoinMode = Enum.LineJoinMode.Round
		stroke.Parent = label
		if align == Enum.TextXAlignment.Left or align == Enum.TextXAlignment.Right then
			-- The outline is drawn OUTSIDE the letters: pad the aligned side by its width
			-- so it isn't cut off at the box edge (the mockup's text_clip rule).
			local padding = Instance.new("UIPadding")
			local pad = UDim.new(0, math.ceil(size * TEXT_STROKE))
			if align == Enum.TextXAlignment.Left then
				padding.PaddingLeft = pad
			else
				padding.PaddingRight = pad
			end
			padding.Parent = label
		end
		label.Parent = holder
		return label
	end

	-- The real text draws on top of its shadow (higher ZIndex among the two).
	local shadow = make("Shadow", OUTLINE, math.ceil(size * TEXT_DROP), 1)
	local label = make("Text", Color3.new(1, 1, 1), 0, 2)
	holder.Parent = parent
	return { holder = holder, label = label, shadow = shadow }
end

function UiKit.setText(t: Text, text: string)
	t.label.Text = text
	t.shadow.Text = text
end

-- An IconConfig picture. A name with no uploaded id yet shows nothing (and says so once).
local warnedIcons: { [string]: boolean } = {}
function UiKit.icon(parent: Instance, name: string): ImageLabel
	local image = Instance.new("ImageLabel")
	image.Name = `{name}Icon`
	image.BackgroundTransparency = 1
	image.ScaleType = Enum.ScaleType.Fit
	local id: string? = IconConfig.Images[name]
	if id and id ~= "" then
		image.Image = id
	elseif not warnedIcons[name] then
		warnedIcons[name] = true
		warn(`[UiKit] icon "{name}" has no uploaded image id in IconConfig yet`)
	end
	image.Parent = parent
	return image
end

-- A rounded box with the chunky black outline. `fill` is one colour, or a top and bottom
-- colour for a vertical gradient.
function UiKit.framed(parent: Instance, fill: Color3, fillBottom: Color3?, radius: number?): Frame
	local frame = Instance.new("Frame")
	frame.BackgroundColor3 = fill
	frame.BorderSizePixel = 0
	local corner = Instance.new("UICorner")
	corner.CornerRadius = UDim.new(0, radius or RADIUS)
	corner.Parent = frame
	local stroke = Instance.new("UIStroke")
	stroke.Color = OUTLINE
	stroke.Thickness = STROKE
	stroke.ApplyStrokeMode = Enum.ApplyStrokeMode.Border
	stroke.Parent = frame
	if fillBottom then
		frame.BackgroundColor3 = Color3.new(1, 1, 1) -- the gradient supplies the colour
		local gradient = Instance.new("UIGradient")
		gradient.Color = ColorSequence.new(fill, fillBottom)
		gradient.Rotation = 90 -- top to bottom
		gradient.Parent = frame
	end
	frame.Parent = parent
	return frame
end

-- Slate panel with a gold rim (perk pick, shop). Built like the results panel: the
-- black outline, a gold band, a thin black line, then the slate body. Returns the outer
-- frame (position and size it) and the body (put the contents there; it fills the
-- inside of the rim).
-- Darkened 2026-12-07 (was #525a75 -> #2f3447): the cards stand out more on it.
local SLATE_TOP = Color3.fromHex("#2c3142")
local SLATE_BOTTOM = Color3.fromHex("#161924")
local GOLD_RIM = Color3.fromHex("#ffc93c")
local PANEL_RIM = 6 -- reference px of gold band
function UiKit.slatePanel(parent: Instance): (Frame, Frame)
	local outer = UiKit.framed(parent, GOLD_RIM)
	outer.Name = "SlatePanel"
	local body = Instance.new("Frame")
	body.Name = "Body"
	body.Position = UDim2.fromOffset(PANEL_RIM, PANEL_RIM)
	body.Size = UDim2.new(1, -2 * PANEL_RIM, 1, -2 * PANEL_RIM)
	body.BackgroundColor3 = Color3.new(1, 1, 1) -- the gradient supplies the colour
	body.BorderSizePixel = 0
	local corner = Instance.new("UICorner")
	corner.CornerRadius = UDim.new(0, RADIUS - 3)
	corner.Parent = body
	local line = Instance.new("UIStroke")
	line.Color = OUTLINE
	line.Thickness = 1.3
	line.ApplyStrokeMode = Enum.ApplyStrokeMode.Border
	line.Parent = body
	local gradient = Instance.new("UIGradient")
	gradient.Color = ColorSequence.new(SLATE_TOP, SLATE_BOTTOM)
	gradient.Rotation = 90
	gradient.Parent = body
	body.Parent = outer
	return outer, body
end

export type ButtonLook = {
	top: Color3, -- face gradient, top colour
	bottom: Color3, -- face gradient, bottom colour
	shadow: Color3, -- the dark strip under the face that makes it look pressable
}

export type DepthButton = {
	button: TextButton, -- position and size this; connect .Activated
	visual: Frame, -- what squish scales
	face: Frame,
	label: Text,
}

local BUTTON_DEPTH = 7.68 -- reference px of dark strip showing under the face (house.json)
local BUTTON_FACE_RADIUS = 10

-- A house-style button: a gradient face sitting on a darker strip, one black outline
-- round both. The caller positions/sizes `button` (reference px) and connects Activated.
-- The squish motion is already hooked up.
function UiKit.depthButton(parent: Instance, text: string, textSize: number, look: ButtonLook): DepthButton
	local button = Instance.new("TextButton")
	button.Text = ""
	button.AutoButtonColor = false -- the squish is the hover/press feedback instead
	button.BackgroundTransparency = 1

	-- Everything you see goes in `visual`, centred, so squish scales it from the middle.
	local visual = Instance.new("Frame")
	visual.Name = "Visual"
	visual.AnchorPoint = Vector2.new(0.5, 0.5)
	visual.Position = UDim2.fromScale(0.5, 0.5)
	visual.Size = UDim2.fromScale(1, 1)
	visual.BackgroundTransparency = 1
	visual.Parent = button

	local shadow = UiKit.framed(visual, look.shadow)
	shadow.Name = "Shadow"
	shadow.Size = UDim2.fromScale(1, 1)

	local face = Instance.new("Frame")
	face.Name = "Face"
	face.BackgroundColor3 = Color3.new(1, 1, 1) -- the gradient supplies the colour
	face.BorderSizePixel = 0
	face.Size = UDim2.new(1, 0, 1, -BUTTON_DEPTH)
	face.ClipsDescendants = true -- keeps a shine (if added) inside the face
	local corner = Instance.new("UICorner")
	corner.CornerRadius = UDim.new(0, BUTTON_FACE_RADIUS)
	corner.Parent = face
	local gradient = Instance.new("UIGradient")
	gradient.Color = ColorSequence.new(look.top, look.bottom)
	gradient.Rotation = 90
	gradient.Parent = face
	face.Parent = shadow

	local label = UiKit.text(face, text, textSize)
	label.holder.Size = UDim2.fromScale(1, 1)
	label.holder.ZIndex = 2 -- above a shine

	button.Parent = parent
	UiKit.squish(button, visual)
	return { button = button, visual = visual, face = face, label = label }
end

---------------------------------------------------------------------------------------
-- Motion
---------------------------------------------------------------------------------------

local Motion = ExperimentConfig.UiMotion

-- The UIScale that motion animates. An object should only have ONE UIScale, so motion
-- never goes on an element that already has its ScreenScale: callers pass an inner
-- element instead, and Roblox multiplies the two (a UIScale also scales everything
-- inside). Made on first use.
local function motionScale(object: GuiObject): UIScale
	local existing = object:FindFirstChild("MotionScale")
	if existing and existing:IsA("UIScale") then
		return existing
	end
	local scale = Instance.new("UIScale")
	scale.Name = "MotionScale"
	scale.Parent = object
	return scale
end

-- `object` grows from nothing with a small overshoot. Needs its own UIScale slot: pass an
-- element that has no ScreenScale (e.g. the panel's inner content frame).
function UiKit.popIn(object: GuiObject)
	if not Motion.PopIn.Enabled then
		return
	end
	local scale = motionScale(object)
	scale.Scale = 0
	TweenService
		:Create(
			scale,
			TweenInfo.new(Motion.PopIn.Duration, Enum.EasingStyle.Back, Enum.EasingDirection.Out),
			{ Scale = 1 }
		)
		:Play()
end

-- Counts `t`'s number from 0 up to `target` (format turns a number into its text), then
-- bumps `icon` for a moment. Without CountUp the final text appears at once. Yields for
-- the count's duration, so call it from a spawned thread to run rows one after another.
function UiKit.countUp(t: Text, target: number, format: (number) -> string, icon: GuiObject?)
	if not Motion.CountUp.Enabled or target <= 0 then
		UiKit.setText(t, format(target))
		return
	end
	local started = os.clock()
	local duration = Motion.CountUp.Duration
	while true do
		local alpha = math.min((os.clock() - started) / duration, 1)
		UiKit.setText(t, format(math.floor(target * alpha)))
		if alpha >= 1 then
			break
		end
		task.wait()
	end
	if icon then
		local scale = motionScale(icon)
		scale.Scale = Motion.CountUp.IconBump
		TweenService:Create(scale, TweenInfo.new(0.25, Enum.EasingStyle.Back), { Scale = 1 }):Play()
	end
end

-- The button grows a little under the mouse and shrinks while held down. `button` is the
-- clickable element; `visual` is what scales (the button itself if it has no ScreenScale).
function UiKit.squish(button: GuiButton, visual: GuiObject)
	if not Motion.ButtonSquish.Enabled then
		return
	end
	local settings = Motion.ButtonSquish
	local scale = motionScale(visual)
	local hovering, pressed = false, false
	local function refresh()
		local target = if pressed then settings.Press elseif hovering then settings.Hover else 1
		TweenService:Create(scale, TweenInfo.new(settings.Duration), { Scale = target }):Play()
	end
	button.MouseEnter:Connect(function()
		hovering = true
		refresh()
	end)
	button.MouseLeave:Connect(function()
		hovering, pressed = false, false
		refresh()
	end)
	button.MouseButton1Down:Connect(function()
		pressed = true
		refresh()
	end)
	button.MouseButton1Up:Connect(function()
		pressed = false
		refresh()
	end)
end

-- A light sweep crosses `face` (a rounded frame) every few seconds until it's destroyed.
-- `every` (seconds between sweeps) and `strength` (0-1 brightness of the band) default
-- to ExperimentConfig.UiMotion.IdleShine; rarityFlair passes its own.
function UiKit.shine(face: GuiObject, every: number?, strength: number?)
	if not Motion.IdleShine.Enabled then
		return
	end
	local band = 1 - math.clamp(strength or 0.45, 0, 1) -- transparency at the band's middle
	local wait = every or Motion.IdleShine.Every
	local sweep = Instance.new("Frame")
	sweep.Name = "Shine"
	sweep.Size = UDim2.fromScale(1, 1)
	sweep.BackgroundColor3 = Color3.new(1, 1, 1)
	sweep.BorderSizePixel = 0
	sweep.ZIndex = face.ZIndex
	local corner = Instance.new("UICorner")
	corner.CornerRadius = UDim.new(0, RADIUS - 3)
	corner.Parent = sweep
	-- A narrow bright band in the middle of a see-through gradient; moving the gradient's
	-- Offset slides the band across.
	local gradient = Instance.new("UIGradient")
	gradient.Rotation = 20
	gradient.Transparency = NumberSequence.new({
		NumberSequenceKeypoint.new(0, 1),
		NumberSequenceKeypoint.new(0.42, 1),
		NumberSequenceKeypoint.new(0.5, band),
		NumberSequenceKeypoint.new(0.58, 1),
		NumberSequenceKeypoint.new(1, 1),
	})
	gradient.Offset = Vector2.new(-1, 0)
	gradient.Parent = sweep
	sweep.Parent = face
	task.spawn(function()
		local sweepTween = TweenInfo.new(Motion.IdleShine.Duration, Enum.EasingStyle.Sine)
		while sweep.Parent do
			gradient.Offset = Vector2.new(-1, 0)
			TweenService:Create(gradient, sweepTween, { Offset = Vector2.new(1, 0) }):Play()
			task.wait(wait)
		end
	end)
end

-- Rarity flair on a depthButton card (perk cards, shop items): Epic gets a light sweep,
-- Legendary a brighter, more frequent sweep plus a pulsing golden glow around the card
-- (ExperimentConfig.UiMotion.RarityShine). Common and Rare: nothing. Everything made
-- here lives inside the card, so it goes away with it.
function UiKit.rarityFlair(card: DepthButton, rarity: string)
	local settings = Motion.RarityShine
	if not settings.Enabled then
		return
	end
	local flair = if rarity == "Legendary" then settings.Legendary elseif rarity == "Epic" then settings.Epic else nil
	if not flair then
		return
	end
	UiKit.shine(card.face, flair.Every, flair.Strength)
	if flair.Glow then
		-- A rounded outline a little outside the card, behind it, fading in and out.
		local glow = Instance.new("Frame")
		glow.Name = "Glow"
		glow.AnchorPoint = Vector2.new(0.5, 0.5)
		glow.Position = UDim2.fromScale(0.5, 0.5)
		glow.Size = UDim2.new(1, 12, 1, 12)
		glow.BackgroundTransparency = 1
		glow.ZIndex = 0 -- behind the card's own frames
		local corner = Instance.new("UICorner")
		corner.CornerRadius = UDim.new(0, RADIUS + 4)
		corner.Parent = glow
		local stroke = Instance.new("UIStroke")
		stroke.Color = Color3.fromHex("#ffe680")
		stroke.Thickness = 5
		stroke.Transparency = 0.7
		stroke.Parent = glow
		glow.Parent = card.visual
		local pulse = TweenInfo.new(0.7, Enum.EasingStyle.Sine, Enum.EasingDirection.InOut, -1, true)
		TweenService:Create(stroke, pulse, { Transparency = 0.05 }):Play()
	end
end

-- A card turns over: after `delay` seconds `visual` narrows to edge-on, `back` (a cover
-- drawn on top of the card's real face) is hidden, and it widens again showing the
-- front. Roblox UI is flat, so the "turn" is the width shrinking and growing, which
-- reads as a flip. `onRevealed` runs once the front is fully showing (also right away
-- when CardFlip is off). Safe if the card is destroyed meanwhile.
function UiKit.flipReveal(visual: GuiObject, back: GuiObject, delay: number, onRevealed: () -> ())
	local settings = Motion.CardFlip
	if not settings.Enabled then
		back.Visible = false
		onRevealed()
		return
	end
	local half = settings.Flip / 2
	task.delay(delay, function()
		if not visual.Parent then
			return
		end
		local close = TweenService:Create(
			visual,
			TweenInfo.new(half, Enum.EasingStyle.Quad, Enum.EasingDirection.In),
			{ Size = UDim2.fromScale(0, 1) }
		)
		close:Play()
		close.Completed:Wait()
		if not visual.Parent then
			return
		end
		back.Visible = false
		local open = TweenService:Create(
			visual,
			TweenInfo.new(half, Enum.EasingStyle.Back, Enum.EasingDirection.Out),
			{ Size = UDim2.fromScale(1, 1) }
		)
		open:Play()
		open.Completed:Wait()
		if visual.Parent then
			onRevealed()
		end
	end)
end

-- Blurs the game behind a screen. Returns a function that removes the blur.
function UiKit.blur(): () -> ()
	local camera = Workspace.CurrentCamera
	if not Motion.Blur.Enabled or not camera then
		return function() end
	end
	local blur = Instance.new("BlurEffect")
	blur.Name = "UiBlur"
	blur.Size = 0
	blur.Parent = camera -- a client-only effect: only this player's view blurs
	TweenService:Create(blur, TweenInfo.new(Motion.Blur.Duration), { Size = Motion.Blur.Size }):Play()
	return function()
		blur:Destroy()
	end
end

return UiKit
