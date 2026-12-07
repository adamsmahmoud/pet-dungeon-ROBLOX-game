--!strict
--[[
	ShopController (client): the wave arena's Critter Shop (2026-12-06), the stall's
	animation and the shop panel.

	WaveService (server) decides everything: when the shop opens (after every
	WaveConfig.ShopEvery-th wave), what each item costs YOU, whether a purchase goes
	through. It shows the stall by moving the model ServerStorage.ShopStall into
	Workspace.Arena, and hides it by moving it back. This file only:
	  - ANIMATES the stall when it appears: a glowing ring on the ground first (so
	    everyone looks there), then it rises out of the ground with a springy overshoot,
	    dust and coins fly, the camera shakes if you're close; while open its sign bobs
	    and a marker shows how far away it is; in the last seconds it blinks; then it
	    sinks back down just before the server puts it away.
	  - opens the SHOP PANEL when you use the stall's ProximityPrompt ("Hold E" pop-up;
	    a tap on mobile): a slate panel with a gold rim (like the perk pick, 2026-12-07)
	    showing this visit's STOCK (rolled by the server, Net.WaveState ShopStock) as
	    cards coloured by rarity (Epic and Legendary shine), with YOUR prices (green =
	    you can afford it, red = not yet), a Ready button, a close button.
	    Buying = Net.RequestBuyItem; Ready = Net.RequestShopReady.

	Why the animation is local: the server only parents the model; moving it every frame
	on the server would replicate choppily. Each client moves its own copy, smoothly, and
	the server's copy sits at the final spot (which is where buying is checked from).

	Everything visual here is cosmetic: it runs in protected wrappers and a failure only
	warns. Look values are constants here, not Config.
]]

local Players = game:GetService("Players")
local ProximityPromptService = game:GetService("ProximityPromptService")
local ReplicatedStorage = game:GetService("ReplicatedStorage")
local RunService = game:GetService("RunService")
local TweenService = game:GetService("TweenService")
local Workspace = game:GetService("Workspace")

local Shared = ReplicatedStorage:WaitForChild("Shared")
local Net = require(Shared:WaitForChild("Net"))
local WaveConfig = require(Shared:WaitForChild("Config"):WaitForChild("WaveConfig"))

local CameraController = require(script.Parent:WaitForChild("CameraController"))
local UiKit = require(script.Parent:WaitForChild("UiKit"))

-- Where the stall appears (WaveService's names).
local ARENA_NAME = "Arena"
local STALL_NAME = "ShopStall"
local SIGN_NAME = "Sign" -- the part that bobs (optional)
local ARENA_WAIT = 30 -- seconds to wait for the arena to load before giving up quietly

-- Animation timing (seconds) and sizes (studs).
local WARN_TIME = 1 -- the ground ring before the rise
local RISE_TIME = 0.8
local SINK_TIME = 0.7 -- starts this long before the shop closes
local BLINK_TIME = 5 -- blinks during the last seconds
local BLINK_RATE = 4 -- blinks per second
local SINK_DEPTH = 14 -- how far under the ground it starts / ends
local RING_START = 2
local RING_END = 16
local RING_COLOR = Color3.fromRGB(255, 214, 90)
local SHAKE_RANGE = 50 -- studs: closer players feel the rise
local SHAKE_AMPLITUDE = 0.35
local SHAKE_DURATION = 0.4
local BOB_HEIGHT = 0.35
local BOB_SPEED = 2.2 -- radians per second
local DUST_COLOR = Color3.fromRGB(196, 170, 128)
local COIN_COLOR = Color3.fromRGB(255, 200, 40)
local DUST_BURST = 40
local COIN_BURST = 14
local MARKER_HIDE_DISTANCE = 22 -- studs: close enough to see it, no marker
local PANEL_REACH_SLACK = 4 -- studs past ShopReach before the panel closes itself

-- Panel look.
local PANEL_SIZE = Vector2.new(940, 470)
local CARD_SIZE = Vector2.new(205, 250)
local CARD_GAP = 22
local TITLE_TEXT = 44
local CARD_TITLE = 26
local CARD_BODY = 20
local PRICE_TEXT = 26
local SMALL_TEXT = 24
local CARD_RARITY = 18
local PRICE_OK = Color3.fromHex("#9dff7a") -- you can afford it
local PRICE_SHORT = Color3.fromHex("#ff7a7a") -- not enough gold
local PRICE_SOLD = Color3.fromHex("#c8ccd4")
local MAX_STOCK = 8 -- more ids than this from the network = bad data, ignored
local BLUE = { top = Color3.fromHex("#6ec3ff"), bottom = Color3.fromHex("#2f7dff"), shadow = Color3.fromHex("#16397a") }
local GREY = { top = Color3.fromHex("#9aa3ad"), bottom = Color3.fromHex("#6b747e"), shadow = Color3.fromHex("#33393f") }
local RED = { top = Color3.fromHex("#ff7a7a"), bottom = Color3.fromHex("#e83b3b"), shadow = Color3.fromHex("#6e1515") }

-- The parts of WaveState this file uses.
type ShopState = {
	Phase: string,
	PhaseEndsAt: number,
	Gold: number,
	Stock: { string }, -- item ids on sale this visit, in card order
	Prices: { [string]: number }, -- -1 = sold out
	Ready: boolean,
	ReadyCount: number,
	PartySize: number,
}

-- One appearance of the stall (from appearing to being put away).
type Show = {
	model: Model,
	up: CFrame, -- the server's spot (final position)
	alpha: number, -- 0 = sunk, 1 = up (can overshoot past 1 while rising)
	sinking: boolean,
	fx: Folder, -- everything this file made for it (destroyed at the end)
	sign: BasePart?,
	signOffset: CFrame?, -- the sign relative to the stall's pivot
	marker: TextLabel?,
	highlight: Highlight?,
}

local ShopController = {}

local player = Players.LocalPlayer
local state: ShopState? = nil
local show: Show? = nil

-- Panel pieces.
local gui: ScreenGui
local panel: Frame? = nil
local goldLabel: UiKit.Text? = nil
local readyButton: UiKit.DepthButton? = nil
local cards: { [string]: { button: UiKit.DepthButton, price: UiKit.Text } } = {}
local cardsKey = "" -- the prices the cards last showed
local showWarned = false

local function now(): number
	return Workspace:GetServerTimeNow()
end

local function playCosmetic(label: string, fn: () -> ...any)
	task.spawn(function()
		local ok, err = pcall(fn)
		if not ok then
			warn(`[cosmetic:{label}] {err}`)
		end
	end)
end

-- Shop items by id (the stock arrives as ids).
local SHOP_ITEMS: { [string]: WaveConfig.ShopItem } = {}
for _, item in WaveConfig.ShopItems do
	SHOP_ITEMS[item.Id] = item
end

local function readState(raw: { [string]: unknown }): ShopState
	local function number(key: string): number
		local v = raw[key]
		return if typeof(v) == "number" and math.isfinite(v) then v else 0
	end
	-- Only ids that are real shop items, each once.
	local stock: { string } = {}
	local rawStock = raw.ShopStock
	if typeof(rawStock) == "table" then
		for i, id in rawStock :: { unknown } do
			if i > MAX_STOCK then
				break
			end
			if typeof(id) == "string" and SHOP_ITEMS[id] and not table.find(stock, id) then
				table.insert(stock, id)
			end
		end
	end
	local prices: { [string]: number } = {}
	local rawPrices = raw.ShopPrices
	if typeof(rawPrices) == "table" then
		for _, item in WaveConfig.ShopItems do
			local price = (rawPrices :: { [string]: unknown })[item.Id]
			if typeof(price) == "number" and math.isfinite(price) then
				prices[item.Id] = price
			end
		end
	end
	return {
		Phase = if typeof(raw.Phase) == "string" then raw.Phase :: string else "",
		PhaseEndsAt = number("PhaseEndsAt"),
		Gold = number("Gold"),
		Stock = stock,
		Prices = prices,
		Ready = raw.Ready == true,
		ReadyCount = number("ReadyCount"),
		PartySize = number("PartySize"),
	}
end

---------------------------------------------------------------------------------------
-- The stall's animation
---------------------------------------------------------------------------------------

-- Moves the local copy of the stall to `alpha` of the way up (0 = sunk, 1 = up).
local function placeStall(s: Show)
	-- Pre-multiplying moves it straight down in WORLD space, whatever its rotation.
	s.model:PivotTo(CFrame.new(0, -SINK_DEPTH * (1 - s.alpha), 0) * s.up)
end

-- Tweens a number from `from` to `to`, calling `step` with each value; yields until done.
local function animate(
	from: number,
	to: number,
	seconds: number,
	style: Enum.EasingStyle,
	direction: Enum.EasingDirection,
	step: (number) -> ()
)
	local value = Instance.new("NumberValue")
	value.Value = from
	local connection = value.Changed:Connect(step)
	local tween = TweenService:Create(value, TweenInfo.new(seconds, style, direction), { Value = to })
	tween:Play()
	tween.Completed:Wait()
	connection:Disconnect()
	value:Destroy()
	step(to)
end

-- A particle emitter for one-off bursts (Emit), on an invisible part at `position`.
local function burstEmitter(fx: Folder, position: Vector3, color: Color3, size: number, speed: number): ParticleEmitter
	local anchor = Instance.new("Part")
	anchor.Anchored = true
	anchor.CanCollide = false
	anchor.CanQuery = false
	anchor.CanTouch = false
	anchor.Transparency = 1
	anchor.Size = Vector3.new(1, 1, 1)
	anchor.Position = position
	anchor.Parent = fx
	local emitter = Instance.new("ParticleEmitter")
	emitter.Color = ColorSequence.new(color)
	emitter.Size = NumberSequence.new(size, 0)
	emitter.Transparency = NumberSequence.new(0.2, 1)
	emitter.Lifetime = NumberRange.new(0.6, 1.1)
	emitter.Speed = NumberRange.new(speed * 0.5, speed)
	emitter.SpreadAngle = Vector2.new(70, 70)
	emitter.Acceleration = Vector3.new(0, -30, 0)
	emitter.Rate = 0 -- bursts only
	emitter.Parent = anchor
	return emitter
end

-- The ground under the stall's final spot (its bounding box's bottom).
local function groundPoint(s: Show): Vector3
	local box, size = s.model:GetBoundingBox()
	-- The box is measured where the model is NOW (sunk); shift it back up.
	local up = box.Position + Vector3.new(0, SINK_DEPTH * (1 - s.alpha), 0)
	return Vector3.new(up.X, up.Y - size.Y / 2, up.Z)
end

local function warningRing(s: Show, ground: Vector3)
	local ring = Instance.new("Part")
	ring.Shape = Enum.PartType.Cylinder
	ring.Anchored = true
	ring.CanCollide = false
	ring.CanQuery = false
	ring.CanTouch = false
	ring.Material = Enum.Material.Neon
	ring.Color = RING_COLOR
	ring.Transparency = 0.3
	-- A cylinder's length runs along X: lay it flat by turning it to point up.
	ring.CFrame = CFrame.new(ground + Vector3.new(0, 0.1, 0)) * CFrame.Angles(0, 0, math.rad(90))
	ring.Size = Vector3.new(0.2, RING_START, RING_START)
	ring.Parent = s.fx
	local info = TweenInfo.new(WARN_TIME + RISE_TIME, Enum.EasingStyle.Quad, Enum.EasingDirection.Out)
	TweenService:Create(ring, info, { Size = Vector3.new(0.2, RING_END, RING_END), Transparency = 1 }):Play()
	burstEmitter(s.fx, ground, DUST_COLOR, 2, 8):Emit(DUST_BURST // 2)
end

local function addMarker(s: Show)
	local attach = s.sign or s.model.PrimaryPart or s.model:FindFirstChildWhichIsA("BasePart", true)
	if not attach then
		return
	end
	local billboard = Instance.new("BillboardGui")
	billboard.Name = "ShopMarker"
	billboard.Adornee = attach
	billboard.AlwaysOnTop = true -- seen through rocks, from across the meadow
	billboard.Size = UDim2.fromOffset(220, 50)
	billboard.StudsOffset = Vector3.new(0, 6, 0)
	billboard.Parent = s.fx
	local label = Instance.new("TextLabel")
	label.BackgroundTransparency = 1
	label.Size = UDim2.fromScale(1, 1)
	label.Font = Enum.Font.FredokaOne
	label.TextScaled = true
	label.TextColor3 = COIN_COLOR
	label.TextStrokeTransparency = 0
	label.Text = "SHOP"
	label.Parent = billboard
	s.marker = label
end

-- The whole appearance: ring, rise, burst. Runs in its own (protected) thread.
local function playRise(s: Show)
	local ground = groundPoint(s)
	warningRing(s, ground)
	task.wait(WARN_TIME)
	if show ~= s or s.sinking then
		return
	end
	animate(0, 1, RISE_TIME, Enum.EasingStyle.Back, Enum.EasingDirection.Out, function(v)
		if show == s and not s.sinking then
			s.alpha = v
			placeStall(s)
		end
	end)
	if show ~= s or s.sinking then
		return
	end
	-- Landed: dust out of the ground, coins out of the counter, a thump if you're near.
	burstEmitter(s.fx, ground + Vector3.new(0, 1, 0), DUST_COLOR, 3, 14):Emit(DUST_BURST)
	burstEmitter(s.fx, s.up.Position + Vector3.new(0, 3, 0), COIN_COLOR, 0.8, 22):Emit(COIN_BURST)
	local character = player.Character
	local root = character and character:FindFirstChild("HumanoidRootPart")
	if root and root:IsA("BasePart") and (root.Position - ground).Magnitude <= SHAKE_RANGE then
		CameraController.shake(SHAKE_AMPLITUDE, SHAKE_DURATION)
	end
end

local function playSink(s: Show)
	s.sinking = true
	burstEmitter(s.fx, groundPoint(s) + Vector3.new(0, 1, 0), DUST_COLOR, 3, 10):Emit(DUST_BURST // 2)
	local from = s.alpha
	animate(from, 0, SINK_TIME, Enum.EasingStyle.Quad, Enum.EasingDirection.In, function(v)
		if show == s then
			s.alpha = v
			placeStall(s)
		end
	end)
end

local function closePanel()
	local p = panel
	if p then
		p:Destroy()
		CameraController.setMouseFree("Shop", false)
	end
	panel = nil
	goldLabel = nil
	readyButton = nil
	cards = {}
	cardsKey = ""
end

local function onStallAdded(model: Model)
	local old = show
	if old then
		old.fx:Destroy()
	end
	local fx = Instance.new("Folder")
	fx.Name = "ShopFx"
	fx.Parent = Workspace
	local up = model:GetPivot()
	local sign = model:FindFirstChild(SIGN_NAME, true)
	local s: Show = {
		model = model,
		up = up,
		alpha = 0,
		sinking = false,
		fx = fx,
		sign = if sign and sign:IsA("BasePart") then sign else nil,
		signOffset = if sign and sign:IsA("BasePart") then up:ToObjectSpace(sign.CFrame) else nil,
		marker = nil,
		highlight = nil,
	}
	show = s
	-- Hide it under the ground at once (this runs before the next frame is drawn).
	placeStall(s)
	playCosmetic("shopMarker", function()
		addMarker(s)
	end)
	playCosmetic("shopRise", function()
		playRise(s)
	end)
end

local function onStallRemoved()
	local s = show
	show = nil
	if s then
		s.fx:Destroy()
	end
	closePanel()
end

-- Every frame while the stall is out: sinking on time, bob, marker, blink.
local function updateShow(t: number): ...any
	local s = show
	local st = state
	if not s then
		return
	end
	if st and st.Phase == "Shopping" and not s.sinking and st.PhaseEndsAt - t <= SINK_TIME then
		playCosmetic("shopSink", function()
			playSink(s)
		end)
	end
	local sign, offset = s.sign, s.signOffset
	if sign and offset and s.alpha >= 1 and not s.sinking then
		local pivot = s.model:GetPivot()
		sign.CFrame = pivot * offset * CFrame.new(0, math.sin(t * BOB_SPEED) * BOB_HEIGHT, 0)
	end
	local marker = s.marker
	if marker then
		local character = player.Character
		local root = character and character:FindFirstChild("HumanoidRootPart")
		if root and root:IsA("BasePart") then
			local distance = (root.Position - s.up.Position).Magnitude
			marker.Visible = distance > MARKER_HIDE_DISTANCE
			marker.Text = `SHOP · {math.floor(distance)}m`
		end
	end
	-- Blink in the shop's last seconds (up, not sinking): a white glow switched on and off.
	local left = if st and st.Phase == "Shopping" then st.PhaseEndsAt - t else math.huge
	local blinkOn = left <= BLINK_TIME and s.alpha >= 1 and not s.sinking and math.floor(t * BLINK_RATE * 2) % 2 == 0
	if blinkOn and not s.highlight then
		local highlight = Instance.new("Highlight")
		highlight.Adornee = s.model
		highlight.FillColor = Color3.new(1, 1, 1)
		highlight.FillTransparency = 0.6
		highlight.OutlineTransparency = 1
		highlight.DepthMode = Enum.HighlightDepthMode.Occluded -- not through the ground
		highlight.Parent = s.fx
		s.highlight = highlight
	elseif not blinkOn and s.highlight then
		local highlight = s.highlight
		s.highlight = nil
		if highlight then
			highlight:Destroy()
		end
	end
end

---------------------------------------------------------------------------------------
-- The shop panel
---------------------------------------------------------------------------------------

local function refreshPanel(st: ShopState)
	local gold = goldLabel
	if gold then
		UiKit.setText(gold, `{st.Gold} gold`)
	end
	local ready = readyButton
	if ready then
		UiKit.setText(
			ready.label,
			if st.Ready then `Waiting... ({st.ReadyCount}/{st.PartySize})` else `Ready ({st.ReadyCount}/{st.PartySize})`
		)
	end
	-- Card prices and colours only change after a purchase: redo them only then.
	local keyParts = { tostring(st.Gold) }
	for _, id in st.Stock do
		table.insert(keyParts, tostring(st.Prices[id] or -1))
	end
	local key = table.concat(keyParts, ",")
	if key == cardsKey then
		return
	end
	cardsKey = key
	for id, card in cards do
		local price = st.Prices[id] or -1
		local soldOut = price < 0
		UiKit.setText(card.price, if soldOut then "SOLD OUT" else `{price} gold`)
		-- The card keeps its rarity colour; the PRICE says whether you can afford it.
		card.price.label.TextColor3 = if soldOut then PRICE_SOLD elseif st.Gold >= price then PRICE_OK else PRICE_SHORT
		if soldOut then
			-- Sold out: the card goes grey (and its shine stops mattering).
			local gradient = card.button.face:FindFirstChildOfClass("UIGradient")
			if gradient then
				gradient.Color = ColorSequence.new(GREY.top, GREY.bottom)
			end
		end
	end
end

local function openPanel()
	local st = state
	if panel or not st or st.Phase ~= "Shopping" then
		return
	end
	local holder = Instance.new("Frame")
	holder.Name = "Shop"
	holder.AnchorPoint = Vector2.new(0.5, 0.5)
	-- A little below the middle: the top-centre messages ("Bought ...!") stay visible.
	holder.Position = UDim2.fromScale(0.5, 0.57)
	holder.Size = UDim2.fromOffset(PANEL_SIZE.X, PANEL_SIZE.Y)
	holder.BackgroundTransparency = 1
	holder.Parent = gui
	UiKit.autoScale(holder)
	-- Motion goes on an inner frame (UiKit: one UIScale per element).
	local motion = Instance.new("Frame")
	motion.Size = UDim2.fromScale(1, 1)
	motion.BackgroundTransparency = 1
	motion.Parent = holder
	local outer, content = UiKit.slatePanel(motion)
	outer.Size = UDim2.fromScale(1, 1)
	local inner = PANEL_SIZE.X - 12 -- the body's width inside the 6 px gold rim

	local title = UiKit.text(content, "Critter Shop", TITLE_TEXT)
	title.holder.Size = UDim2.new(1, 0, 0, 60)
	title.holder.Position = UDim2.fromOffset(0, 10)
	local gold = UiKit.text(content, "", SMALL_TEXT)
	gold.holder.Size = UDim2.new(1, 0, 0, 30)
	gold.holder.Position = UDim2.fromOffset(0, 68)
	goldLabel = gold

	local count = #st.Stock
	local rowWidth = count * CARD_SIZE.X + (count - 1) * CARD_GAP
	local left = (inner - rowWidth) / 2
	for i, itemId in st.Stock do
		local item = SHOP_ITEMS[itemId]
		local card = UiKit.depthButton(content, "", CARD_TITLE, UiKit.RarityColors[item.Rarity] or GREY)
		card.button.Size = UDim2.fromOffset(CARD_SIZE.X, CARD_SIZE.Y)
		card.button.Position = UDim2.fromOffset(left + (i - 1) * (CARD_SIZE.X + CARD_GAP), 110)
		local rarity = UiKit.text(card.face, string.upper(item.Rarity), CARD_RARITY)
		rarity.holder.Size = UDim2.new(1, -16, 0, 24)
		rarity.holder.Position = UDim2.fromOffset(8, 8)
		local name = UiKit.text(card.face, item.Name, CARD_TITLE)
		name.holder.Size = UDim2.new(1, -16, 0, 62)
		name.holder.Position = UDim2.fromOffset(8, 28)
		name.label.TextWrapped = true
		name.shadow.TextWrapped = true
		local body = UiKit.text(card.face, item.Description, CARD_BODY)
		body.holder.Size = UDim2.new(1, -20, 0, 90)
		body.holder.Position = UDim2.fromOffset(10, 86)
		body.label.TextWrapped = true
		body.shadow.TextWrapped = true
		local price = UiKit.text(card.face, "", PRICE_TEXT)
		price.holder.Size = UDim2.new(1, -16, 0, 40)
		price.holder.Position = UDim2.new(0, 8, 1, -54)
		local id = item.Id
		card.button.Activated:Connect(function()
			Net.RequestBuyItem:FireServer(id)
		end)
		UiKit.rarityFlair(card, item.Rarity) -- Epic / Legendary shine
		cards[id] = { button = card, price = price }
	end

	local ready = UiKit.depthButton(content, "Ready", SMALL_TEXT, BLUE)
	ready.button.AnchorPoint = Vector2.new(0.5, 0)
	ready.button.Size = UDim2.fromOffset(300, 54)
	ready.button.Position = UDim2.new(0.5, 0, 0, PANEL_SIZE.Y - 78)
	ready.button.Activated:Connect(function()
		Net.RequestShopReady:FireServer()
	end)
	readyButton = ready

	local close = UiKit.depthButton(content, "X", SMALL_TEXT, RED)
	close.button.Size = UDim2.fromOffset(52, 52)
	close.button.Position = UDim2.new(1, -66, 0, 14)
	close.button.Activated:Connect(closePanel)

	panel = holder
	refreshPanel(st)
	UiKit.popIn(motion)
	CameraController.setMouseFree("Shop", true)
end

local function updatePanel()
	local p = panel
	local st = state
	local s = show
	if not p then
		return
	end
	if not st or st.Phase ~= "Shopping" or not s or s.sinking then
		closePanel()
		return
	end
	-- Walked away: close (buying would be refused out there anyway).
	local character = player.Character
	local root = character and character:FindFirstChild("HumanoidRootPart")
	if
		root
		and root:IsA("BasePart")
		and (root.Position - s.up.Position).Magnitude > WaveConfig.ShopReach + PANEL_REACH_SLACK
	then
		closePanel()
		return
	end
	refreshPanel(st)
end

---------------------------------------------------------------------------------------
-- Setup
---------------------------------------------------------------------------------------

local function watchArena(arena: Instance)
	arena.ChildAdded:Connect(function(child)
		if child.Name == STALL_NAME and child:IsA("Model") then
			onStallAdded(child)
		end
	end)
	arena.ChildRemoved:Connect(function(child)
		if show and child == show.model then
			onStallRemoved()
		end
	end)
	local existing = arena:FindFirstChild(STALL_NAME)
	if existing and existing:IsA("Model") then
		onStallAdded(existing) -- joined mid-shop
	end
end

function ShopController.init()
	local screen = Instance.new("ScreenGui")
	screen.Name = "ShopGui"
	screen.ResetOnSpawn = false
	screen.DisplayOrder = 6 -- above the wave HUD (5), under the Pets menu (10)
	screen.ZIndexBehavior = Enum.ZIndexBehavior.Sibling -- a card's glow stays behind its own card
	screen.Parent = player:WaitForChild("PlayerGui")
	gui = screen

	-- The arena is part of the place; wait for it without blocking the other controllers.
	task.spawn(function()
		local arena = Workspace:WaitForChild(ARENA_NAME, ARENA_WAIT)
		if arena then
			watchArena(arena)
		end
	end)

	ProximityPromptService.PromptTriggered:Connect(function(prompt, who)
		local s = show
		if who == player and s and prompt:IsDescendantOf(s.model) then
			openPanel()
		end
	end)

	Net.WaveState.OnClientEvent:Connect(function(raw: unknown)
		state = if typeof(raw) == "table" then readState(raw :: { [string]: unknown }) else nil
	end)

	RunService.RenderStepped:Connect(function()
		local t = now()
		local ok, err = pcall(updateShow, t)
		if not ok and not showWarned then
			showWarned = true -- once, not every frame
			warn(`[cosmetic:shopShow] {err}`)
		end
		updatePanel()
	end)
end

return ShopController
