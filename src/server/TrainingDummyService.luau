--!strict
--[[
	TrainingDummyService (server): spawns a training dummy to hit, so the M1 attack (and
	the pets in M2) can be tested before real enemies exist (M4).

	The dummy is a normal R15 character built from a blank HumanoidDescription and tagged
	Tags.Enemy, so it goes through exactly the same hit code a real enemy will. It heals to
	full a moment after it stops taking damage, and respawns a few seconds after dying.

	This is a test fixture, not gameplay, so its numbers are named constants here rather
	than Config values. It may become the hub's training dummy later.
]]

local CollectionService = game:GetService("CollectionService")
local Players = game:GetService("Players")
local ReplicatedStorage = game:GetService("ReplicatedStorage")
local Workspace = game:GetService("Workspace")

local Tags = require(ReplicatedStorage:WaitForChild("Shared"):WaitForChild("Tags"))

-- Test-fixture values (not gameplay).
local DUMMY_NAME = "Training Dummy"
local DUMMY_POSITION = Vector3.new(0, 4, -20) -- 20 studs in front of the default spawn
local DUMMY_MAX_HEALTH = 200
local HEAL_DELAY = 3 -- seconds without damage before it heals to full
local RESPAWN_DELAY = 3 -- seconds after dying before a new one appears

local TrainingDummyService = {}

local function spawnDummy()
	-- Builds a default R15 character (blocky grey body). Server-only API.
	local dummy =
		Players:CreateHumanoidModelFromDescription(Instance.new("HumanoidDescription"), Enum.HumanoidRigType.R15)
	dummy.Name = DUMMY_NAME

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
	humanoid.DisplayName = DUMMY_NAME

	dummy:PivotTo(CFrame.new(DUMMY_POSITION) * CFrame.Angles(0, math.pi, 0)) -- facing the spawn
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

	humanoid.Died:Connect(function()
		task.delay(RESPAWN_DELAY, function()
			dummy:Destroy()
			spawnDummy()
		end)
	end)
end

function TrainingDummyService.init()
	-- Building the rig yields (it loads the body parts), and init() must never yield.
	task.spawn(spawnDummy)
end

return TrainingDummyService
