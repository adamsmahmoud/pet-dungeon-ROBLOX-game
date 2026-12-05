--!strict
--[[
	TrainingDummyService (server): spawns three training dummies to hit, so the M1 attack,
	lock-on and the pets in M2 (auto-target vs. the R command) can be tested before real
	enemies exist (M4).

	The dummy is a normal R15 character built from a blank HumanoidDescription and tagged
	Tags.Enemy, so it goes through exactly the same hit code a real enemy will. It heals to
	full a moment after it stops taking damage, and respawns a few seconds after dying.

	It also hits back at PETS (never players): every few seconds it damages the nearest pet
	in reach, so pet health bars, pet death and pet respawning can be tested before real
	enemies arrive in M4.

	This is a test fixture, not gameplay, so its numbers are named constants here rather
	than Config values. It may become the hub's training dummy later.
]]

local CollectionService = game:GetService("CollectionService")
local Players = game:GetService("Players")
local ReplicatedStorage = game:GetService("ReplicatedStorage")
local Workspace = game:GetService("Workspace")

local Net = require(ReplicatedStorage:WaitForChild("Shared"):WaitForChild("Net"))
local Tags = require(ReplicatedStorage:WaitForChild("Shared"):WaitForChild("Tags"))
local ExperimentConfig =
	require(ReplicatedStorage:WaitForChild("Shared"):WaitForChild("Config"):WaitForChild("ExperimentConfig"))

local PetService = require(script.Parent:WaitForChild("PetService"))

-- Test-fixture values (not gameplay).
local DUMMY_NAME = "Training Dummy"
-- Three dummies in a row 20 studs in front of the default spawn, 15 studs apart: far
-- enough apart that T (nearest the middle of the screen) clearly picks one, and that
-- pets on one dummy aren't in reach of the next one's swings (PET_ATTACK_RANGE).
local DUMMY_POSITIONS = {
	Vector3.new(-15, 4, -20),
	Vector3.new(0, 4, -20),
	Vector3.new(15, 4, -20),
}
local FACE_TOWARD = Vector3.new(0, 4, 0) -- every dummy turns to face the spawn
local DUMMY_MAX_HEALTH = 200
local HEAL_DELAY = 3 -- seconds without damage before it heals to full
local RESPAWN_DELAY = 3 -- seconds after dying before a new one appears
local PET_ATTACK_INTERVAL = 2 -- seconds between its swings at pets
local PET_ATTACK_RANGE = 10 -- studs: only pets this close get hit
local PET_ATTACK_DAMAGE = 15 -- an Ember Pup (120 HP) survives 8 hits at level 1
local PET_HIT_SOUND = "Punch" -- EffectsConfig.Sounds key
-- EXPERIMENTAL stagger (ExperimentConfig, not final): same bar as a Brute, so you can
-- practise filling it in the lobby. Two full M1 combos knock a dummy to its knees.
local DUMMY_STAGGER_MAX = 60

local TrainingDummyService = {}

-- Spawns dummy number `index` at DUMMY_POSITIONS[index]. When it dies, the same number
-- respawns at the same spot, so there are always three.
local function spawnDummy(index: number)
	local position = DUMMY_POSITIONS[index]
	local name = `{DUMMY_NAME} {index}` -- numbered, so you can tell them apart in play

	-- Builds a default R15 character (blocky grey body). Server-only API.
	local dummy =
		Players:CreateHumanoidModelFromDescription(Instance.new("HumanoidDescription"), Enum.HumanoidRigType.R15)
	dummy.Name = name

	local humanoid = dummy:FindFirstChildOfClass("Humanoid")
	local root = dummy:FindFirstChild("HumanoidRootPart")
	if not (humanoid and root and root:IsA("BasePart")) then
		warn("[TrainingDummyService] the built rig has no Humanoid/HumanoidRootPart")
		dummy:Destroy()
		return
	end

	humanoid.MaxHealth = DUMMY_MAX_HEALTH
	humanoid.Health = DUMMY_MAX_HEALTH
	humanoid.WalkSpeed = 0 -- it just stands there
	humanoid.DisplayName = name -- the name Roblox shows over its head
	if ExperimentConfig.Stagger.Enabled then
		dummy:SetAttribute("StaggerMax", DUMMY_STAGGER_MAX)
		dummy:SetAttribute("Stagger", 0)
	end

	-- CFrame.lookAt(from, at) = stand at `from`, facing `at`. FACE_TOWARD shares the
	-- dummies' height, so they turn without tilting.
	dummy:PivotTo(CFrame.lookAt(position, FACE_TOWARD))
	dummy.Parent = Workspace
	-- "Network ownership": Roblox lets a nearby player's computer simulate unanchored parts
	-- to save server work. Then pushes from the server would be ignored, so the server
	-- keeps ownership of the dummy. (Only allowed once the parts are in Workspace.)
	root:SetNetworkOwner(nil)
	CollectionService:AddTag(dummy, Tags.Enemy)

	-- Heal to full once it hasn't been hit for HEAL_DELAY seconds.
	local lastHealth = humanoid.Health
	local hitCount = 0
	humanoid.HealthChanged:Connect(function(health)
		if health < lastHealth and health > 0 then
			hitCount += 1
			local myHit = hitCount
			task.delay(HEAL_DELAY, function()
				-- Only the most recent hit's timer heals (an older one would cut a combo short).
				if hitCount == myHit and humanoid.Health > 0 then
					humanoid.Health = humanoid.MaxHealth
				end
			end)
		end
		lastHealth = health
	end)

	-- Hit back at the nearest pet in reach, while alive.
	task.spawn(function()
		while dummy.Parent and humanoid.Health > 0 do
			task.wait(PET_ATTACK_INTERVAL)
			if humanoid.Health <= 0 or not dummy.Parent then
				break
			end
			local nearest: Model? = nil
			local nearestDistance = PET_ATTACK_RANGE
			for _, pet in CollectionService:GetTagged(Tags.Pet) do
				if pet:IsA("Model") and pet:IsDescendantOf(Workspace) then
					local distance = (pet:GetPivot().Position - root.Position).Magnitude
					if distance <= nearestDistance then
						nearest = pet
						nearestDistance = distance
					end
				end
			end
			if nearest then
				Net.HitEffect:FireAllClients(nearest:GetPivot().Position, PET_HIT_SOUND)
				PetService.damage(nearest, PET_ATTACK_DAMAGE)
			end
		end
	end)

	humanoid.Died:Connect(function()
		task.delay(RESPAWN_DELAY, function()
			dummy:Destroy()
			spawnDummy(index)
		end)
	end)
end

function TrainingDummyService.init()
	-- Building a rig yields (it loads the body parts), and init() must never yield.
	-- One thread per dummy, so they're built side by side instead of one after another.
	for index in DUMMY_POSITIONS do
		task.spawn(spawnDummy, index)
	end
end

return TrainingDummyService
