--!strict
--[[
	EffectsController (client, cosmetic): hit sparks, a flash and a sound.

	The server fires Net.HitEffect(position, sound) to every client when a hit lands; each
	client draws it locally. The remote is "unreliable" (may drop under bad network), which
	is fine for a 0.3-second spark. Values from the network are checked before use: a bad
	one is ignored, never an error.

	Adapted from the combat-game project (block/parry/posture looks removed).
]]

local ReplicatedStorage = game:GetService("ReplicatedStorage")
local Workspace = game:GetService("Workspace")

local Shared = ReplicatedStorage:WaitForChild("Shared")
local Net = require(Shared:WaitForChild("Net"))
local EffectsConfig = require(Shared:WaitForChild("Config"):WaitForChild("EffectsConfig"))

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

function EffectsController.init()
	Net.HitEffect.OnClientEvent:Connect(function(position: unknown, sound: unknown)
		if typeof(position) ~= "Vector3" or typeof(sound) ~= "string" then
			return
		end
		local function run(): ...any
			spawnEffect(position, sound)
			return
		end
		local ok, err = pcall(run)
		if not ok then
			warn(`[cosmetic:hitEffect] {err}`)
		end
	end)
end

return EffectsController
