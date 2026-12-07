--!strict
--[[
	EffectsController (client, cosmetic): hit sparks, a flash and a sound, the glowing
	bolts ranged pets and enemies fire (Net.PetShot / Net.EnemyShot), and the ring of an
	enemy's shout or an elite's blast (Net.AreaRing).

	EXPERIMENTAL (ExperimentConfig, not final): damage numbers (Net.DamageNumber),
	hit-stop on your own hits (Net.HitConfirm: both fighters' animations freeze for a
	split second), the perfect-dodge flash (Net.PerfectDodge), and screen shake on all of
	those plus when you get hurt. The shake itself is done by CameraController.
	Also crit numbers (big, red, "42!") and pet skill looks (Net.PetSkillFx).

	The server fires Net.HitEffect(position, sound) to every client when a hit lands; each
	client draws it locally. The remote is "unreliable" (may drop under bad network), which
	is fine for a 0.3-second spark. Values from the network are checked before use: a bad
	one is ignored, never an error.

	Adapted from the combat-game project (block/parry/posture looks removed).

	EXPERIMENT wave enemies (2026-12-06): flaps the wings of every enemy that has them
	(EnemyService builds the wings and their joints; attribute "Wings" = true).
]]

local CollectionService = game:GetService("CollectionService")
local Players = game:GetService("Players")
local ReplicatedStorage = game:GetService("ReplicatedStorage")
local RunService = game:GetService("RunService")
local TweenService = game:GetService("TweenService")
local Workspace = game:GetService("Workspace")

local Shared = ReplicatedStorage:WaitForChild("Shared")
local Net = require(Shared:WaitForChild("Net"))
local Tags = require(Shared:WaitForChild("Tags"))
local EffectsConfig = require(Shared:WaitForChild("Config"):WaitForChild("EffectsConfig"))
local ExperimentConfig = require(Shared:WaitForChild("Config"):WaitForChild("ExperimentConfig"))

local CameraController = require(script.Parent:WaitForChild("CameraController"))
local HudController = require(script.Parent:WaitForChild("HudController"))

-- How a hit looks. Cosmetic, so constants here (not Config).
local SPARK_COLOR = Color3.fromRGB(255, 235, 190)
local SPARK_COUNT = 14
local SPARK_SPEED = 28
local SPARK_SIZE = 0.45
local LIGHT_RANGE = 6
local SPARK_TEXTURE = "rbxasset://textures/particles/sparkles_main.dds"
local EFFECT_LIFETIME = 0.6 -- seconds before the effect part is removed
local LIGHT_SECONDS = 0.08
local MAX_SOUND_SECONDS = 0.6 -- long sound files are cut off after this
local SOUND_MAX_DISTANCE = 120
local BOLT_COLOR = Color3.fromRGB(150, 220, 255) -- pet bolts
local ENEMY_BOLT_COLOR = Color3.fromRGB(200, 80, 255) -- Hex Caster bolts
-- Wing flapping (EXPERIMENT wave flyers).
local WING_JOINTS = { "WingLJoint", "WingRJoint" } -- left, right (EnemyService names)
local WING_FLAPS_PER_SECOND = 3
local WING_FLAP_ANGLE = math.rad(40) -- up and down from the resting angle
local WING_REST_ANGLE = math.rad(15) -- wings sit a bit raised
local RING_COLORS: { [string]: Color3 } = {
	Shout = Color3.fromRGB(255, 220, 60),
	Blast = Color3.fromRGB(255, 70, 30),
	Shield = Color3.fromRGB(120, 190, 255), -- a Glowmoth shielding its allies (EXPERIMENT)
	-- EXPERIMENTAL block / heavy (ExperimentConfig)
	Parry = Color3.fromRGB(240, 250, 255),
	Block = Color3.fromRGB(120, 170, 255),
	Heavy = Color3.fromRGB(255, 150, 40),
}
local SHOUT_SECONDS = 0.35 -- how long the ring takes to grow to its radius
local SHOUT_MAX_RADIUS = 100 -- anything bigger is a bad value: ignore it
local BLAST_SHAKE_REACH = 1.5 -- a blast shakes your screen within this x its radius
-- Pet skills (EXPERIMENTAL): colour per skill Id (ExperimentConfig.PetSkills).
local SKILL_COLORS: { [string]: Color3 } = {
	EmberBurst = Color3.fromRGB(255, 120, 30),
	ChainSpark = Color3.fromRGB(255, 240, 90),
}
local SKILL_MAX_POINTS = 12 -- a longer path is a bad value: ignore it
local CHAIN_STEP_SECONDS = 0.07 -- each jump of a chain starts a moment after the last
-- Damage numbers (EXPERIMENTAL).
local NUMBER_COLORS: { [string]: Color3 } = {
	Player = Color3.fromRGB(255, 255, 255),
	Pet = Color3.fromRGB(255, 180, 110),
	Bonus = Color3.fromRGB(255, 220, 60), -- hit on a staggered enemy, or while empowered
	Shield = Color3.fromRGB(120, 190, 255), -- soaked by an elite's shield
	Crit = Color3.fromRGB(255, 40, 40), -- critical hit: bright red, nothing else uses it
}
local NUMBER_SIZE = Vector2.new(90, 36) -- pixels
local NUMBER_BONUS_SCALE = 1.35 -- bonus numbers are bigger
local NUMBER_CRIT_SCALE = 1.8 -- crit numbers are biggest
local CRIT_SUFFIX = "!" -- "42!" reads as a crit even for colour-blind players
local NUMBER_RISE = 3 -- studs it floats up
local NUMBER_SPREAD = 1.2 -- studs of random sideways offset, so numbers don't stack
local NUMBER_SECONDS = 0.8
local NUMBER_MAX = 100000 -- anything bigger is a bad value: ignore it
local NUMBER_STROKE = Color3.fromRGB(20, 20, 28)
-- Perfect-dodge flash (EXPERIMENTAL).
local FLASH_COLOR = Color3.fromRGB(255, 240, 190)
local FLASH_START_TRANSPARENCY = 0.55
local FLASH_FADE = TweenInfo.new(0.35)
local PERFECT_DODGE_TEXT = "PERFECT DODGE!"
local PARRY_TEXT = "PARRY!"
local GOT_PARRIED_TEXT = "PARRIED!"
local BOLT_SIZE = 0.7
local BOLT_SPEED = 120 -- studs/s; only the look: the server already dealt the damage
local BOLT_MAX_DISTANCE = 200 -- anything longer is a bad value: ignore it

local EffectsController = {}

local function spawnEffect(position: Vector3, soundName: string)
	-- An invisible anchored part to hold the particles, light and sound at the hit point.
	local part = Instance.new("Part")
	part.Anchored = true
	part.CanCollide = false
	part.CanQuery = false
	part.CanTouch = false
	part.Transparency = 1
	part.Size = Vector3.one * 0.2
	part.Position = position

	local emitter = Instance.new("ParticleEmitter")
	emitter.Texture = SPARK_TEXTURE
	emitter.Color = ColorSequence.new(SPARK_COLOR)
	emitter.LightEmission = 1
	emitter.Lifetime = NumberRange.new(0.12, 0.25)
	emitter.Speed = NumberRange.new(SPARK_SPEED * 0.5, SPARK_SPEED)
	emitter.SpreadAngle = Vector2.new(180, 180)
	emitter.Size = NumberSequence.new(SPARK_SIZE, 0)
	emitter.Drag = 6
	emitter.Rate = 0 -- only bursts via Emit()
	emitter.Parent = part

	local light = Instance.new("PointLight")
	light.Color = SPARK_COLOR
	light.Brightness = 3
	light.Range = LIGHT_RANGE
	light.Parent = part

	part.Parent = Workspace
	emitter:Emit(SPARK_COUNT)
	task.delay(LIGHT_SECONDS, function()
		light.Enabled = false
	end)

	local spec = EffectsConfig.Sounds[soundName]
	if spec then
		local sound = Instance.new("Sound")
		sound.SoundId = spec.Id
		sound.Volume = spec.Volume
		sound.PlaybackSpeed = spec.PlaybackSpeed
		sound.RollOffMaxDistance = SOUND_MAX_DISTANCE
		sound.Parent = part
		sound:Play()
		task.delay(MAX_SOUND_SECONDS, function()
			sound:Stop()
		end)
	end

	task.delay(EFFECT_LIFETIME, part.Destroy, part)
end

-- Runs a cosmetic right now, warning (never erroring) if it fails.
local function protect(label: string, fn: () -> ...any)
	local ok, err = pcall(fn)
	if not ok then
		warn(`[cosmetic:{label}] {err}`)
	end
end

local function localRoot(): BasePart?
	local character = Players.LocalPlayer.Character
	local root = character and character:FindFirstChild("HumanoidRootPart")
	if root and root:IsA("BasePart") then
		return root
	end
	return nil
end

-- EXPERIMENTAL screen shake: one of the ExperimentConfig.ScreenShake presets.
local function shake(preset: { Amplitude: number, Duration: number })
	if ExperimentConfig.ScreenShake.Enabled then
		CameraController.shake(preset.Amplitude, preset.Duration)
	end
end

-- A flat neon ring that grows out to `radius`, then fades: shows exactly what was caught
-- (pets in a shout, anyone in a blast).
local function spawnRing(position: Vector3, radius: number, color: Color3)
	local ring = Instance.new("Part")
	ring.Shape = Enum.PartType.Cylinder
	ring.Material = Enum.Material.Neon
	ring.Color = color
	ring.Transparency = 0.3
	ring.Anchored = true
	ring.CanCollide = false
	ring.CanQuery = false
	ring.CanTouch = false
	-- A cylinder's round faces point along its X axis, so turn it 90 degrees to lie flat.
	ring.Size = Vector3.new(0.2, 1, 1)
	ring.CFrame = CFrame.new(position) * CFrame.Angles(0, 0, math.rad(90))
	ring.Parent = Workspace
	local tween = TweenService:Create(ring, TweenInfo.new(SHOUT_SECONDS, Enum.EasingStyle.Quad), {
		Size = Vector3.new(0.2, radius * 2, radius * 2),
		Transparency = 1,
	})
	tween.Completed:Connect(function()
		ring:Destroy()
	end)
	tween:Play()
end

-- A small neon ball that flies from the shooter to the target, then disappears.
local function spawnBolt(from: Vector3, to: Vector3, color: Color3)
	local distance = (to - from).Magnitude
	if distance > BOLT_MAX_DISTANCE then
		return
	end
	local bolt = Instance.new("Part")
	bolt.Shape = Enum.PartType.Ball
	bolt.Material = Enum.Material.Neon
	bolt.Color = color
	bolt.Size = Vector3.one * BOLT_SIZE
	bolt.Anchored = true
	bolt.CanCollide = false
	bolt.CanQuery = false
	bolt.CanTouch = false
	bolt.Position = from
	bolt.Parent = Workspace
	local tween = TweenService:Create(bolt, TweenInfo.new(distance / BOLT_SPEED, Enum.EasingStyle.Linear), {
		Position = to,
	})
	tween.Completed:Connect(function()
		bolt:Destroy()
	end)
	tween:Play()
end

-- EXPERIMENTAL damage number: pops up at `position`, floats up and fades.
-- A BillboardGui keeps the same pixel size at any distance, so it's readable far away.
local function spawnNumber(position: Vector3, amount: number, kind: string)
	local color = NUMBER_COLORS[kind]
	if not color then
		return -- unknown kind: a bad value
	end
	local holder = Instance.new("Part")
	holder.Anchored = true
	holder.CanCollide = false
	holder.CanQuery = false
	holder.CanTouch = false
	holder.Transparency = 1
	holder.Size = Vector3.one * 0.2
	local spread = Vector3.new((math.random() - 0.5) * 2 * NUMBER_SPREAD, 1, (math.random() - 0.5) * 2 * NUMBER_SPREAD)
	holder.Position = position + spread

	local scale = if kind == "Crit" then NUMBER_CRIT_SCALE elseif kind == "Bonus" then NUMBER_BONUS_SCALE else 1
	local gui = Instance.new("BillboardGui")
	gui.Size = UDim2.fromOffset(NUMBER_SIZE.X * scale, NUMBER_SIZE.Y * scale)
	gui.AlwaysOnTop = true -- never hidden behind the enemy's own body
	gui.Parent = holder
	local label = Instance.new("TextLabel")
	label.Size = UDim2.fromScale(1, 1)
	label.BackgroundTransparency = 1
	label.Font = Enum.Font.FredokaOne
	label.TextScaled = true
	label.TextColor3 = color
	label.Text = if kind == "Crit" then `{amount}{CRIT_SUFFIX}` else tostring(amount)
	label.Parent = gui
	local stroke = Instance.new("UIStroke")
	stroke.Color = NUMBER_STROKE
	stroke.Thickness = 2
	stroke.Parent = label

	holder.Parent = Workspace
	local info = TweenInfo.new(NUMBER_SECONDS, Enum.EasingStyle.Quad, Enum.EasingDirection.Out)
	TweenService:Create(holder, info, { Position = holder.Position + Vector3.new(0, NUMBER_RISE, 0) }):Play()
	TweenService:Create(label, info, { TextTransparency = 1 }):Play()
	TweenService:Create(stroke, info, { Transparency = 1 }):Play()
	task.delay(NUMBER_SECONDS, holder.Destroy, holder)
end

-- EXPERIMENTAL hit-stop: freezes every playing animation on these models for `seconds`,
-- then lets them carry on at their old speed. Only on THIS screen (it's a feel effect,
-- not gameplay: the server's timings don't pause).
local function freezeAnimations(models: { Model }, seconds: number)
	for _, model in models do
		local humanoid = model:FindFirstChildOfClass("Humanoid")
		local animator = humanoid and humanoid:FindFirstChildOfClass("Animator")
		if not animator then
			continue
		end
		for _, track in animator:GetPlayingAnimationTracks() do
			local speed = track.Speed
			if speed ~= 0 then
				track:AdjustSpeed(0)
				task.delay(seconds, function()
					-- Only if nothing else changed it meanwhile (e.g. a new punch started).
					if track.IsPlaying and track.Speed == 0 then
						track:AdjustSpeed(speed)
					end
				end)
			end
		end
	end
end

-- EXPERIMENTAL perfect-dodge / parry flash: a quick full-screen tint plus the message.
local flashFrame: Frame? = nil
local function rewardFlash(text: string)
	local frame = flashFrame
	if not frame then
		local gui = Instance.new("ScreenGui")
		gui.Name = "DodgeFlash"
		gui.ResetOnSpawn = false -- or a respawn would delete it under our cached reference
		gui.IgnoreGuiInset = true -- cover the top bar too
		local newFrame = Instance.new("Frame")
		newFrame.Size = UDim2.fromScale(1, 1)
		newFrame.BackgroundColor3 = FLASH_COLOR
		newFrame.BackgroundTransparency = 1
		newFrame.BorderSizePixel = 0
		newFrame.Parent = gui
		gui.Parent = Players.LocalPlayer:WaitForChild("PlayerGui")
		flashFrame = newFrame
		frame = newFrame
	end
	if frame then
		frame.BackgroundTransparency = FLASH_START_TRANSPARENCY
		TweenService:Create(frame, FLASH_FADE, { BackgroundTransparency = 1 }):Play()
	end
	HudController.showMessage(text)
end

-- Shakes the screen when YOUR health drops (EXPERIMENTAL).
local hurtConnection: RBXScriptConnection? = nil
local function watchHealth(character: Model)
	if hurtConnection then
		hurtConnection:Disconnect()
		hurtConnection = nil
	end
	local humanoid = character:WaitForChild("Humanoid", 10)
	if not (humanoid and humanoid:IsA("Humanoid")) or Players.LocalPlayer.Character ~= character then
		return
	end
	local last = humanoid.Health
	hurtConnection = humanoid.HealthChanged:Connect(function(health)
		if health < last and health > 0 then
			shake(ExperimentConfig.ScreenShake.Hurt)
		end
		last = health
	end)
end

-- Flaps every winged enemy's wings. Each client does this itself (a joint's Transform
-- never replicates, and sending 60 updates a second per flyer would be wasteful). The
-- server never sees the flap; it's purely a look. Each enemy flaps at its own phase.
local flapPhases: { [Instance]: number } = setmetatable({}, { __mode = "k" }) :: any
local flapRandom = Random.new()

local function flapWings(): ...any
	local t = os.clock()
	for _, enemy in CollectionService:GetTagged(Tags.Enemy) do
		if enemy:GetAttribute("Wings") ~= true then
			continue
		end
		-- A random phase per enemy (picked once), so a flock doesn't flap in lockstep.
		-- Weak keys: a removed enemy's entry goes away by itself.
		local phase = flapPhases[enemy]
		if not phase then
			phase = flapRandom:NextNumber()
			flapPhases[enemy] = phase
		end
		local angle = WING_REST_ANGLE + math.sin((t * WING_FLAPS_PER_SECOND + phase) * math.pi * 2) * WING_FLAP_ANGLE
		for i, jointName in WING_JOINTS do
			local wing = enemy:FindFirstChild(if i == 1 then "WingL" else "WingR")
			local joint = wing and wing:FindFirstChild(jointName)
			if joint and joint:IsA("Motor6D") then
				-- Roll around the body's forward axis: the left wing turns one way, the
				-- right the other, so both tips rise together.
				local side = if i == 1 then -1 else 1
				joint.Transform = CFrame.Angles(0, 0, side * angle)
			end
		end
	end
end

local flapWarned = false

function EffectsController.init()
	RunService.PreSimulation:Connect(function()
		local ok, err = pcall(flapWings)
		if not ok and not flapWarned then
			flapWarned = true
			warn(`[cosmetic:flapWings] {err}`)
		end
	end)

	Net.PetShot.OnClientEvent:Connect(function(from: unknown, to: unknown)
		if typeof(from) == "Vector3" and typeof(to) == "Vector3" then
			protect("petShot", function()
				spawnBolt(from, to, BOLT_COLOR)
			end)
		end
	end)
	Net.EnemyShot.OnClientEvent:Connect(function(from: unknown, to: unknown)
		if typeof(from) == "Vector3" and typeof(to) == "Vector3" then
			protect("enemyShot", function()
				spawnBolt(from, to, ENEMY_BOLT_COLOR)
			end)
		end
	end)
	Net.AreaRing.OnClientEvent:Connect(function(position: unknown, radius: unknown, kind: unknown)
		if typeof(position) ~= "Vector3" or typeof(radius) ~= "number" or typeof(kind) ~= "string" then
			return
		end
		-- `radius ~= radius` is true only for NaN.
		local color = RING_COLORS[kind]
		if radius ~= radius or radius <= 0 or radius > SHOUT_MAX_RADIUS or not color then
			return
		end
		protect("areaRing", function()
			spawnRing(position, radius, color)
			local root = localRoot()
			if kind == "Blast" and root and (root.Position - position).Magnitude <= radius * BLAST_SHAKE_REACH then
				shake(ExperimentConfig.ScreenShake.Blast)
			end
		end)
	end)
	Net.HitEffect.OnClientEvent:Connect(function(position: unknown, sound: unknown)
		if typeof(position) == "Vector3" and typeof(sound) == "string" then
			protect("hitEffect", function()
				spawnEffect(position, sound)
			end)
		end
	end)

	-- EXPERIMENTAL (ExperimentConfig, not final) from here on.
	Net.DamageNumber.OnClientEvent:Connect(function(position: unknown, amount: unknown, kind: unknown)
		if not ExperimentConfig.DamageNumbers.Enabled then
			return
		end
		if typeof(position) ~= "Vector3" or typeof(amount) ~= "number" or typeof(kind) ~= "string" then
			return
		end
		if amount ~= amount or amount < 0 or amount > NUMBER_MAX then
			return
		end
		protect("damageNumber", function()
			spawnNumber(position, amount, kind)
		end)
	end)
	Net.HitConfirm.OnClientEvent:Connect(function(target: unknown, kind: unknown)
		if typeof(target) ~= "Instance" or not target:IsA("Model") or typeof(kind) ~= "string" then
			return
		end
		protect("hitConfirm", function()
			local settings = ExperimentConfig.HitStop
			local character = Players.LocalPlayer.Character
			if settings.Enabled and character then
				local seconds = if kind == "Hit" then settings.Duration else settings.HeavyDuration
				freezeAnimations({ character, target }, seconds)
			end
			local shakes = ExperimentConfig.ScreenShake
			shake(if kind == "Stagger" then shakes.Stagger elseif kind == "Heavy" then shakes.HeavyHit else shakes.Hit)
		end)
	end)
	Net.PetSkillFx.OnClientEvent:Connect(function(skillId: unknown, points: unknown, radius: unknown)
		if typeof(skillId) ~= "string" or typeof(points) ~= "table" or typeof(radius) ~= "number" then
			return
		end
		local color = SKILL_COLORS[skillId]
		if not color or radius ~= radius or radius < 0 or radius > SHOUT_MAX_RADIUS then
			return
		end
		-- Copy out only real Vector3s: a table from the network could hold anything.
		local path: { Vector3 } = {}
		for _, point in points :: { unknown } do
			if typeof(point) == "Vector3" then
				table.insert(path, point)
			end
		end
		if #path < 2 or #path > SKILL_MAX_POINTS then
			return
		end
		protect("petSkill", function()
			-- One bolt per jump: pet -> first enemy -> next enemy ...
			for i = 1, #path - 1 do
				task.delay((i - 1) * CHAIN_STEP_SECONDS, spawnBolt, path[i], path[i + 1], color)
			end
			if radius > 0 then
				spawnRing(path[#path], radius, color) -- the burst
			end
		end)
	end)
	Net.PerfectDodge.OnClientEvent:Connect(function()
		protect("perfectDodge", function()
			rewardFlash(PERFECT_DODGE_TEXT)
			shake(ExperimentConfig.ScreenShake.PerfectDodge)
		end)
	end)

	Net.GotParried.OnClientEvent:Connect(function()
		protect("gotParried", function()
			HudController.showMessage(GOT_PARRIED_TEXT)
			shake(ExperimentConfig.ScreenShake.Hurt)
		end)
	end)
	Net.Parried.OnClientEvent:Connect(function()
		protect("parry", function()
			rewardFlash(PARRY_TEXT)
			-- The hit-stop and shake come from DamageService's HitConfirm on the attacker.
		end)
	end)

	local player = Players.LocalPlayer
	player.CharacterAdded:Connect(watchHealth)
	if player.Character then
		task.spawn(watchHealth, player.Character)
	end
end

return EffectsController
