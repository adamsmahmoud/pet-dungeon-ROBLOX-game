--!strict
--[[
	GunController (client): the wave arena's rifle on YOUR side (EXPERIMENT 2026-12-06).

	Active while the server says you're in the arena (Player attribute Tags.InArena), alive,
	not spectating, and GunService has given you a rifle (the Gun* attributes exist).

	Controls (PC):     hold left-click = fire (fully automatic), hold right-click = aim,
	                   R = reload (also automatic when you pull the trigger on empty).
	Gamepad:           R2 fire, L2 aim, X reload.
	Touch:             FIRE / AIM / RELOAD buttons (TouchControlsController calls the
	                   functions at the bottom of this file).

	Prediction: like punches, a shot happens on your screen the instant you click: the
	tracer, the recoil, the ammo count. The server gets only "I fired from here in this
	direction" (Net.RequestFire) and decides what it hit. Its answer comes back as a
	hitmarker (Net.GunHit); if it disagrees about ammo or reloading, Net.GunState snaps our
	numbers to its own.

	Aim direction: from the CAMERA through the middle of the screen (where the crosshair
	is), with a random spread inside the crosshair's circle (GunRules.spreadAngle: wider
	while moving or after a burst, tighter while aiming).

	Look (crosshair, hitmarker, tracers, ammo text) is cosmetic: constants here, not Config.
]]

local Players = game:GetService("Players")
local ReplicatedStorage = game:GetService("ReplicatedStorage")
local RunService = game:GetService("RunService")
local TweenService = game:GetService("TweenService")
local UserInputService = game:GetService("UserInputService")
local Workspace = game:GetService("Workspace")

local Shared = ReplicatedStorage:WaitForChild("Shared")
local Net = require(Shared:WaitForChild("Net"))
local Tags = require(Shared:WaitForChild("Tags"))
local GunRules = require(Shared:WaitForChild("Core"):WaitForChild("GunRules"))
local GunConfig = require(Shared:WaitForChild("Config"):WaitForChild("GunConfig"))

local CameraController = require(script.Parent:WaitForChild("CameraController"))
local UiKit = require(script.Parent:WaitForChild("UiKit"))

-- Input.
local KEY_RELOAD = Enum.KeyCode.R
local PAD_FIRE = Enum.KeyCode.ButtonR2
local PAD_AIM = Enum.KeyCode.ButtonL2
local PAD_RELOAD = Enum.KeyCode.ButtonX
-- After the camera (Camera + 1) and lock-on (Camera + 2): shots use this frame's final view.
local RENDER_STEP_NAME = "DC_Gun"
local MOVING_THRESHOLD = 0.1 -- MoveDirection length that counts as "moving"
local LOCAL_RAY_LENGTH = GunConfig.Rifle.Range -- our own tracer's length if it hits nothing
-- Arm pose for EVERY player holding a rifle (GunService names the model "Rifle"): the
-- right arm points forward, 90 degrees up from hanging down.
local RIFLE_NAME = "Rifle"
local ARM_RAISE = CFrame.Angles(math.rad(90), 0, 0)

-- Crosshair look.
local CROSS_COLOR = Color3.new(1, 1, 1)
local CROSS_OUTLINE = Color3.fromRGB(10, 10, 10)
local CROSS_LENGTH = 9 -- px, each of the 4 lines
local CROSS_THICKNESS = 2
local CROSS_MIN_GAP = 4 -- px from the centre, even with zero spread
local DOT_SIZE = 3
-- Hitmarker look: 4 short diagonal lines, coloured by what happened.
local HIT_COLORS = {
	Hit = Color3.new(1, 1, 1),
	Head = Color3.fromRGB(255, 215, 60),
	Kill = Color3.fromRGB(255, 60, 60),
}
local HIT_SIZE = 10 -- px
local HIT_GAP = 7 -- px from the centre
local HIT_SHOW_TIME = 0.18 -- seconds before it fades
-- Tracer look.
local TRACER_COLOR = Color3.fromRGB(255, 230, 150)
local TRACER_OTHERS_COLOR = Color3.fromRGB(200, 220, 255)
local TRACER_WIDTH = 0.08
local TRACER_FADE = 0.09 -- seconds
local FLASH_SIZE = 0.6
local FLASH_TIME = 0.05
-- Ammo text (house style, reference px on a 1280x720 screen).
local AMMO_TEXT_SIZE = 34
local AMMO_LOW_COLOR = Color3.fromRGB(255, 90, 80)
local AMMO_LOW_FRACTION = 0.2 -- the count turns red at or below this share of the magazine
local RELOAD_BAR_COLOR = Color3.fromRGB(255, 200, 60)

local GunController = {}

local player = Players.LocalPlayer
local random = Random.new()

local active = false
local triggerHeld = false
local aimHeld = false
local touchAimOn = false -- the touch AIM button is a toggle
local ammo = 0
local reloadingUntil = 0 -- server time; 0 = not reloading
local lastShotAt = 0
local bloom = 0

-- UI (built in init).
local gui: ScreenGui
local crossLines: { Frame } = {}
local hitLines: { Frame } = {}
local hitToken = 0
local ammoText: UiKit.Text
local reloadBar: Frame
local reloadFill: Frame

local function now(): number
	return Workspace:GetServerTimeNow() -- the server's clock: reloadingUntil comes from it
end

-- Cosmetics never break gameplay: each effect runs in its own protected thread.
local function playCosmetic(label: string, fn: () -> ...any)
	task.spawn(function()
		local ok, err = pcall(fn)
		if not ok then
			warn(`[cosmetic:{label}] {err}`)
		end
	end)
end

-- A rifle number GunService put on the Player, or nil if we have no rifle.
local function gunStat(name: string): number?
	local value = player:GetAttribute(name)
	return if typeof(value) == "number" then value else nil
end

local function humanoid(): Humanoid?
	local character = player.Character
	local h = character and character:FindFirstChildOfClass("Humanoid")
	if h and h.Health > 0 then
		return h
	end
	return nil
end

local function shouldBeActive(): boolean
	return player:GetAttribute(Tags.InArena) == true
		and player:GetAttribute(Tags.Spectating) ~= true
		and gunStat("GunMagSize") ~= nil
		and humanoid() ~= nil
end

local function isAiming(): boolean
	return active and (aimHeld or touchAimOn)
end

---------------------------------------------------------------------------------------
-- Effects
---------------------------------------------------------------------------------------

-- A thin glowing line from `from` to `to` that fades out fast. Client-only parts: they
-- exist on this screen alone, so 8 a second cost the server nothing.
local function drawTracer(from: Vector3, to: Vector3, color: Color3)
	playCosmetic("gunTracer", function()
		local length = (to - from).Magnitude
		if length < 0.1 then
			return
		end
		local beam = Instance.new("Part")
		beam.Name = "Tracer"
		beam.Anchored = true
		beam.CanCollide = false
		beam.CanQuery = false
		beam.CanTouch = false
		beam.CastShadow = false
		beam.Material = Enum.Material.Neon
		beam.Color = color
		beam.Size = Vector3.new(TRACER_WIDTH, TRACER_WIDTH, length)
		beam.CFrame = CFrame.lookAt((from + to) / 2, to)
		beam.Parent = Workspace
		local fade = TweenService:Create(beam, TweenInfo.new(TRACER_FADE), { Transparency = 1 })
		fade.Completed:Connect(function()
			beam:Destroy()
		end)
		fade:Play()
	end)
end

local function muzzleFlash(at: Vector3)
	playCosmetic("gunFlash", function()
		local flash = Instance.new("Part")
		flash.Name = "MuzzleFlash"
		flash.Shape = Enum.PartType.Ball
		flash.Anchored = true
		flash.CanCollide = false
		flash.CanQuery = false
		flash.CanTouch = false
		flash.CastShadow = false
		flash.Material = Enum.Material.Neon
		flash.Color = TRACER_COLOR
		flash.Size = Vector3.one * FLASH_SIZE
		flash.Position = at
		flash.Parent = Workspace
		task.delay(FLASH_TIME, function()
			flash:Destroy()
		end)
	end)
end

-- Our rifle's barrel tip (GunService builds the rifle on the server; it replicates).
local function muzzlePosition(): Vector3?
	local character = player.Character
	local rifle = character and character:FindFirstChild(RIFLE_NAME)
	local body = rifle and rifle:FindFirstChild("Body")
	local muzzle = body and body:FindFirstChild("Muzzle")
	if muzzle and muzzle:IsA("Attachment") then
		return muzzle.WorldPosition
	end
	local head = character and character:FindFirstChild("Head")
	return if head and head:IsA("BasePart") then head.Position else nil
end

local function showHitmarker(kind: string)
	local color = HIT_COLORS[kind]
	if not color then
		return
	end
	hitToken += 1
	local token = hitToken
	for _, line in hitLines do
		line.BackgroundColor3 = color
		line.BackgroundTransparency = 0
		line.Visible = true
	end
	task.delay(HIT_SHOW_TIME, function()
		if hitToken ~= token then
			return -- a newer hit is showing
		end
		for _, line in hitLines do
			TweenService:Create(line, TweenInfo.new(0.1), { BackgroundTransparency = 1 }):Play()
		end
	end)
end

---------------------------------------------------------------------------------------
-- Shooting
---------------------------------------------------------------------------------------

local function currentSpread(): number
	local h = humanoid()
	local moving = h ~= nil and h.MoveDirection.Magnitude > MOVING_THRESHOLD
	local s = GunConfig.Spread
	local bonus = gunStat("GunSpread")
	return GunRules.spreadAngle(
		bloom,
		isAiming(),
		moving,
		s.Hip,
		s.Aim,
		s.Moving,
		s.AimBloomMultiplier,
		if bonus then bonus else 0 -- attribute not there yet: no perk change (0 = +0%)
	)
end

local function requestReload()
	local magSize = gunStat("GunMagSize")
	local reloadTime = gunStat("GunReloadTime")
	if not (active and magSize and reloadTime) then
		return
	end
	if reloadingUntil > 0 or ammo >= magSize then
		return
	end
	reloadingUntil = now() + reloadTime -- predicted; GunState corrects it
	Net.RequestReload:FireServer()
end

local function fireOnce(camera: Camera, t: number)
	-- Direction: through the crosshair, nudged by a random spread inside the cone.
	local right, up = GunRules.spreadOffset(currentSpread(), random:NextNumber(), random:NextNumber())
	local view = camera.CFrame
	local direction = (view * CFrame.Angles(up, -right, 0)).LookVector
	local origin = view.Position
	Net.RequestFire:FireServer(origin, direction)

	ammo -= 1
	lastShotAt = t
	bloom = GunRules.addBloom(bloom, GunConfig.Spread.PerShot, GunConfig.Spread.MaxBloom)

	-- Recoil: a small, PREDICTABLE kick straight up (less while aiming). Playtest
	-- 2026-12-06: random sideways jitter read as erratic, so it's 0 in GunConfig; the
	-- code still supports it for experiments.
	local recoil = GunConfig.Recoil
	local multiplier = if isAiming() then recoil.AimMultiplier else 1
	local yaw = if recoil.YawJitter > 0 then random:NextNumber(-recoil.YawJitter, recoil.YawJitter) else 0
	CameraController.kick(recoil.Pitch * multiplier, yaw * multiplier)

	-- Our own tracer, right now: to whatever is under the crosshair on OUR screen.
	local muzzle = muzzlePosition()
	if muzzle then
		local params = RaycastParams.new()
		params.FilterType = Enum.RaycastFilterType.Exclude
		params.FilterDescendantsInstances = if player.Character then { player.Character } else {}
		local hit = Workspace:Raycast(origin, direction * LOCAL_RAY_LENGTH, params)
		local stop = if hit then hit.Position else origin + direction * LOCAL_RAY_LENGTH
		drawTracer(muzzle, stop, TRACER_COLOR)
		muzzleFlash(muzzle)
	end
end

---------------------------------------------------------------------------------------
-- HUD
---------------------------------------------------------------------------------------

local function line(parent: Instance, size: UDim2): Frame
	local frame = Instance.new("Frame")
	frame.AnchorPoint = Vector2.new(0.5, 0.5)
	frame.Size = size
	frame.BackgroundColor3 = CROSS_COLOR
	frame.BorderSizePixel = 0
	local stroke = Instance.new("UIStroke")
	stroke.Color = CROSS_OUTLINE
	stroke.Thickness = 1
	stroke.ApplyStrokeMode = Enum.ApplyStrokeMode.Border
	stroke.Parent = frame
	frame.Parent = parent
	return frame
end

local function buildHud()
	local screen = Instance.new("ScreenGui")
	screen.Name = "GunHud"
	screen.ResetOnSpawn = false
	-- The crosshair must sit at the exact middle of the CAMERA's view, which includes the
	-- top bar area, so the GUI ignores the top inset.
	screen.IgnoreGuiInset = true
	screen.Enabled = false
	screen.Parent = player:WaitForChild("PlayerGui")
	gui = screen

	-- Crosshair: a dot and 4 lines (right, left, down, up) pushed out by the spread.
	local centre = Instance.new("Frame")
	centre.Name = "Crosshair"
	centre.AnchorPoint = Vector2.new(0.5, 0.5)
	centre.Position = UDim2.fromScale(0.5, 0.5)
	centre.Size = UDim2.fromOffset(0, 0)
	centre.BackgroundTransparency = 1
	centre.Parent = screen
	line(centre, UDim2.fromOffset(DOT_SIZE, DOT_SIZE))
	for i = 1, 4 do
		local horizontal = i <= 2
		local size = if horizontal
			then UDim2.fromOffset(CROSS_LENGTH, CROSS_THICKNESS)
			else UDim2.fromOffset(CROSS_THICKNESS, CROSS_LENGTH)
		table.insert(crossLines, line(centre, size))
	end
	-- Hitmarker: 4 diagonal lines, hidden until a hit.
	for i = 1, 4 do
		local hit = line(centre, UDim2.fromOffset(HIT_SIZE, CROSS_THICKNESS))
		local angle = 45 + (i - 1) * 90
		local rad = math.rad(angle)
		hit.Rotation = angle
		hit.Position = UDim2.fromOffset(math.cos(rad) * HIT_GAP, math.sin(rad) * HIT_GAP)
		hit.Visible = false
		table.insert(hitLines, hit)
	end

	-- Ammo, bottom right (house style text, scaled with the screen).
	local corner = Instance.new("Frame")
	corner.Name = "Ammo"
	corner.AnchorPoint = Vector2.new(1, 1)
	corner.Position = UDim2.new(1, -30, 1, -30)
	corner.Size = UDim2.fromOffset(200, 70)
	corner.BackgroundTransparency = 1
	corner.Parent = screen
	UiKit.autoScale(corner)
	ammoText = UiKit.text(corner, "30 / 30", AMMO_TEXT_SIZE, Enum.TextXAlignment.Right)
	ammoText.holder.Size = UDim2.new(1, 0, 0, 44)
	reloadBar = UiKit.framed(corner, Color3.fromRGB(30, 30, 30), nil, 6)
	reloadBar.AnchorPoint = Vector2.new(1, 0)
	reloadBar.Position = UDim2.new(1, 0, 0, 50)
	reloadBar.Size = UDim2.fromOffset(140, 12)
	reloadBar.Visible = false
	local fill = Instance.new("Frame")
	fill.BackgroundColor3 = RELOAD_BAR_COLOR
	fill.BorderSizePixel = 0
	fill.Size = UDim2.fromScale(0, 1)
	local fillCorner = Instance.new("UICorner")
	fillCorner.CornerRadius = UDim.new(0, 6)
	fillCorner.Parent = fill
	fill.Parent = reloadBar
	reloadFill = fill
end

local function updateHud(camera: Camera, t: number)
	-- Crosshair gap = how far the spread cone's edge is from the middle, in pixels.
	local halfHeight = camera.ViewportSize.Y / 2
	local halfFov = math.rad(camera.FieldOfView / 2)
	local gap = math.max(CROSS_MIN_GAP, math.tan(math.rad(currentSpread())) / math.tan(halfFov) * halfHeight)
	local offset = gap + CROSS_LENGTH / 2
	crossLines[1].Position = UDim2.fromOffset(offset, 0)
	crossLines[2].Position = UDim2.fromOffset(-offset, 0)
	crossLines[3].Position = UDim2.fromOffset(0, offset)
	crossLines[4].Position = UDim2.fromOffset(0, -offset)

	local magSize = gunStat("GunMagSize")
	local reloadTime = gunStat("GunReloadTime")
	if not (magSize and reloadTime) then
		return
	end
	local reloading = reloadingUntil > 0
	UiKit.setText(ammoText, if reloading then "RELOADING" else `{ammo} / {magSize}`)
	ammoText.label.TextColor3 = if not reloading and ammo <= magSize * AMMO_LOW_FRACTION
		then AMMO_LOW_COLOR
		else Color3.new(1, 1, 1)
	reloadBar.Visible = reloading
	if reloading then
		local progress = 1 - math.clamp((reloadingUntil - t) / reloadTime, 0, 1)
		reloadFill.Size = UDim2.fromScale(progress, 1)
	end
end

---------------------------------------------------------------------------------------
-- On / off and the per-frame loop
---------------------------------------------------------------------------------------

local function setActive(on: boolean)
	if on == active then
		return
	end
	active = on
	triggerHeld = false
	aimHeld = false
	touchAimOn = false
	CameraController.setAiming(false)
	if gui then
		gui.Enabled = on
	end
	if on then
		local magSize = gunStat("GunMagSize")
		ammo = if magSize then magSize else 0
		reloadingUntil = 0
		bloom = 0
	end
end

local function step(dt: number)
	-- Shooter camera for the whole run, even while downed and spectating, so the view
	-- doesn't jump in and out between lives. (No-op when it's already right.)
	CameraController.setShooterMode(player:GetAttribute(Tags.InArena) == true)
	setActive(shouldBeActive())
	-- The crosshair replaces the mouse cursor while shooting, but a menu (perk cards,
	-- shop, results) needs a VISIBLE cursor to click with. Set every frame, because
	-- menus open and close on their own. (Fixed 2026-12-06: the cursor stayed hidden
	-- under the perk cards, so they were clicked blind.)
	local menuOpen = CameraController.isMouseFree()
	UserInputService.MouseIconEnabled = not active or menuOpen
	if not active then
		return
	end
	if menuOpen then
		-- No shooting while a menu is up: a held trigger or aim is dropped so it can't
		-- keep firing behind the cards.
		triggerHeld = false
		if aimHeld then
			aimHeld = false
			CameraController.setAiming(isAiming())
		end
	end
	local camera = Workspace.CurrentCamera
	if not camera then
		return
	end
	local t = now()
	bloom = GunRules.decayBloom(bloom, GunConfig.Spread.BloomRecovery, dt)

	-- A predicted reload finishing: full magazine.
	local magSize = gunStat("GunMagSize")
	local fireRate = gunStat("GunFireRate")
	if reloadingUntil > 0 and t >= reloadingUntil and magSize then
		ammo = magSize
		reloadingUntil = 0
	end

	if triggerHeld and fireRate then
		if ammo <= 0 then
			requestReload() -- pulling the trigger on empty reloads
		elseif GunRules.canFire(t, lastShotAt, GunRules.interval(fireRate), ammo, reloadingUntil, 1) then
			fireOnce(camera, t)
		end
	end
	updateHud(camera, t)
end

---------------------------------------------------------------------------------------
-- For the touch buttons (TouchControlsController)
---------------------------------------------------------------------------------------

function GunController.setTrigger(held: boolean)
	triggerHeld = held and active
end

function GunController.toggleAim(): boolean
	touchAimOn = active and not touchAimOn
	CameraController.setAiming(isAiming())
	return touchAimOn
end

GunController.reload = requestReload

function GunController.isActive(): boolean
	return active
end

---------------------------------------------------------------------------------------
-- Setup
---------------------------------------------------------------------------------------

-- Raises the right arm of every character holding a rifle, ours and other players'.
-- Why here and every frame: a joint's Transform is the animation's pose, which the
-- Animator rewrites each frame just before PreSimulation, so we add our turn on top
-- after it. It works on both joint types (Motor6D and the newer AnimationConstraint),
-- which both have Transform. Changing the joint's rest pose on the server does NOT work
-- on new avatars: their Animator cancels it out (playtest 2026-12-06).
-- Transform never replicates, so each client raises everyone's arm itself.
local armWarned = false
local function raiseArms(): ...any
	for _, other in Players:GetPlayers() do
		local character = other.Character
		if character and character:FindFirstChild(RIFLE_NAME) then
			local upperArm = character:FindFirstChild("RightUpperArm")
			local shoulder = upperArm and upperArm:FindFirstChild("RightShoulder")
			if shoulder and (shoulder:IsA("Motor6D") or shoulder:IsA("AnimationConstraint")) then
				shoulder.Transform = shoulder.Transform * ARM_RAISE
			end
		end
	end
end

function GunController.init()
	buildHud()

	-- Cosmetic, so a failure only warns (once, not every frame) and never stops shooting.
	RunService.PreSimulation:Connect(function()
		local ok, err = pcall(raiseArms)
		if not ok and not armWarned then
			armWarned = true
			warn(`[cosmetic:raiseArms] {err}`)
		end
	end)

	UserInputService.InputBegan:Connect(function(input, gameProcessed)
		if gameProcessed or not active then
			return
		end
		if input.UserInputType == Enum.UserInputType.MouseButton1 or input.KeyCode == PAD_FIRE then
			triggerHeld = true
		elseif input.UserInputType == Enum.UserInputType.MouseButton2 or input.KeyCode == PAD_AIM then
			aimHeld = true
			CameraController.setAiming(true)
		elseif input.KeyCode == KEY_RELOAD or input.KeyCode == PAD_RELOAD then
			requestReload()
		end
	end)
	-- Releases always count (not filtered by gameProcessed), or the trigger could stick.
	UserInputService.InputEnded:Connect(function(input)
		if input.UserInputType == Enum.UserInputType.MouseButton1 or input.KeyCode == PAD_FIRE then
			triggerHeld = false
		elseif input.UserInputType == Enum.UserInputType.MouseButton2 or input.KeyCode == PAD_AIM then
			aimHeld = false
			CameraController.setAiming(isAiming())
		end
	end)

	-- The server's view of our rifle: snap our prediction to it.
	Net.GunState.OnClientEvent:Connect(function(serverAmmo: unknown, serverReloadingUntil: unknown)
		if typeof(serverAmmo) ~= "number" or typeof(serverReloadingUntil) ~= "number" then
			return
		end
		ammo = serverAmmo
		reloadingUntil = serverReloadingUntil
	end)
	Net.GunHit.OnClientEvent:Connect(function(kind: unknown)
		if typeof(kind) == "string" and active then
			showHitmarker(kind)
		end
	end)
	-- Other players' bullets (ours were drawn when we clicked).
	Net.GunShot.OnClientEvent:Connect(function(shooter: unknown, from: unknown, to: unknown)
		if shooter == player or typeof(from) ~= "Vector3" or typeof(to) ~= "Vector3" then
			return
		end
		drawTracer(from, to, TRACER_OTHERS_COLOR)
		muzzleFlash(from)
	end)

	-- After the camera (+1) and lock-on (+2), so a shot uses this frame's final view.
	RunService:BindToRenderStep(RENDER_STEP_NAME, Enum.RenderPriority.Camera.Value + 3, step)
end

return GunController
