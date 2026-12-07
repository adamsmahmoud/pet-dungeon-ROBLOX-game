--!strict
--[[
	LockOnController (client): picks and keeps a lock-on target.

	Controls
	  PC:      T = lock onto the enemy nearest the middle of your screen; T again = unlock
	  Gamepad: press the right stick (R3) = same as T
	  Mobile:  tap an enemy = lock onto it; tap the locked enemy again = unlock

	While locked:
	- the target gets a red Highlight (a glowing outline Roblox draws around a model);
	- CameraController keeps the camera behind you, looking toward the target, and turns
	  your character to face it, so A/D circle around it;
	- ActionController curves dashes around it, so A + Q goes strictly to its left.

	The lock ends when the target dies or disappears, gets further than
	LockOnConfig.BreakDistance, or you die.

	Your pets attack whatever you're locked onto (design decision 2026-12-06: this replaced
	the R pet command, which the user found they never pressed). Every lock and unlock
	is sent to the server (Net.RequestPetCommand), which checks the target (an enemy,
	alive, within range) before any pet acts on it. Unlocked = pets go back to the enemy
	closest to you.

	EXPERIMENT wave arena: no lock-on there (the Player attribute Tags.InArena is true).
	Aiming with the mouse replaces it, and a lock would turn the camera away from your aim.
]]

local CollectionService = game:GetService("CollectionService")
local Players = game:GetService("Players")
local ReplicatedStorage = game:GetService("ReplicatedStorage")
local RunService = game:GetService("RunService")
local UserInputService = game:GetService("UserInputService")
local Workspace = game:GetService("Workspace")

local Shared = ReplicatedStorage:WaitForChild("Shared")
local Net = require(Shared:WaitForChild("Net"))
local Tags = require(Shared:WaitForChild("Tags"))
local LockOnConfig = require(Shared:WaitForChild("Config"):WaitForChild("LockOnConfig"))

local CameraController = require(script.Parent:WaitForChild("CameraController"))

local KEY_LOCK = Enum.KeyCode.T
local PAD_LOCK = Enum.KeyCode.ButtonR3
local RENDER_STEP_NAME = "DC_LockOnFacing"
local TAP_RAY_LENGTH = 500
local TAP_MAX_MOVE = 12 -- pixels a finger may slide and still count as a tap
local TAP_MAX_SECONDS = 0.35 -- a longer press is a hold, not a tap

-- Highlight look (cosmetic).
local HIGHLIGHT_COLOR = Color3.fromRGB(255, 40, 40)
local HIGHLIGHT_FILL_TRANSPARENCY = 0.75
local HIGHLIGHT_OUTLINE_TRANSPARENCY = 0

local LockOnController = {}

local player = Players.LocalPlayer

local target: Model? = nil
local targetRoot: BasePart? = nil
local highlight: Highlight? = nil
-- Touches in progress: where and when each finger went down.
local touchStarts: { [InputObject]: { position: Vector2, time: number } } = {}

-- A tagged enemy Model with a living Humanoid and a root part, or nil.
local function enemyParts(model: Model): (Humanoid?, BasePart?)
	if not CollectionService:HasTag(model, Tags.Enemy) or not model:IsDescendantOf(Workspace) then
		return nil, nil
	end
	local humanoid = model:FindFirstChildOfClass("Humanoid")
	local root = model:FindFirstChild("HumanoidRootPart")
	if humanoid and humanoid.Health > 0 and root and root:IsA("BasePart") then
		return humanoid, root
	end
	return nil, nil
end

local function myRoot(): BasePart?
	local character = player.Character
	local root = character and character:FindFirstChild("HumanoidRootPart")
	if root and root:IsA("BasePart") then
		return root
	end
	return nil
end

local function myHumanoid(): Humanoid?
	local character = player.Character
	return character and character:FindFirstChildOfClass("Humanoid")
end

-- Drops the current target without telling the server (lock() switches straight to a
-- new one, so one message is enough).
local function clear()
	target = nil
	targetRoot = nil
	if highlight then
		highlight:Destroy()
		highlight = nil
	end
	CameraController.setLockTarget(nil)
end

function LockOnController.unlock()
	local had = target ~= nil
	clear()
	if had then
		Net.RequestPetCommand:FireServer(nil) -- pets: back to default targeting
	end
end

local function lock(model: Model)
	local _, root = enemyParts(model)
	local mine = myRoot()
	if not root or not mine or (root.Position - mine.Position).Magnitude > LockOnConfig.MaxDistance then
		return
	end
	clear() -- the old target's highlight goes first
	target = model
	targetRoot = root

	-- Created on this client only, so only you see your own lock-on outline.
	local h = Instance.new("Highlight")
	h.Name = "LockOnHighlight"
	h.FillColor = HIGHLIGHT_COLOR
	h.OutlineColor = HIGHLIGHT_COLOR
	h.FillTransparency = HIGHLIGHT_FILL_TRANSPARENCY
	h.OutlineTransparency = HIGHLIGHT_OUTLINE_TRANSPARENCY
	h.DepthMode = Enum.HighlightDepthMode.AlwaysOnTop -- visible even behind a wall
	h.Adornee = model
	h.Parent = model
	highlight = h

	CameraController.setLockTarget(root)
	Net.RequestPetCommand:FireServer(model) -- pets: attack this one
end

-- The current target, or nil.
function LockOnController.getTarget(): Model?
	return target
end

-- The enemy in range closest to the middle of the screen. Off-screen enemies only count
-- if nothing is on screen (then the nearest one wins).
local function bestTarget(): Model?
	local camera = Workspace.CurrentCamera
	local mine = myRoot()
	if not camera or not mine then
		return nil
	end
	local centre = camera.ViewportSize / 2
	local bestOnScreen: Model? = nil
	local bestScreenDistance = math.huge
	local bestOffScreen: Model? = nil
	local bestWorldDistance = math.huge

	for _, instance in CollectionService:GetTagged(Tags.Enemy) do
		if not instance:IsA("Model") then
			continue
		end
		local _, root = enemyParts(instance)
		if not root then
			continue
		end
		local worldDistance = (root.Position - mine.Position).Magnitude
		if worldDistance > LockOnConfig.MaxDistance then
			continue
		end
		local screenPoint, onScreen = camera:WorldToViewportPoint(root.Position)
		if onScreen then
			local screenDistance = (Vector2.new(screenPoint.X, screenPoint.Y) - centre).Magnitude
			if screenDistance < bestScreenDistance then
				bestScreenDistance = screenDistance
				bestOnScreen = instance
			end
		elseif worldDistance < bestWorldDistance then
			bestWorldDistance = worldDistance
			bestOffScreen = instance
		end
	end
	return bestOnScreen or bestOffScreen
end

-- True while in the wave arena, where lock-on is off.
local function inArena(): boolean
	return player:GetAttribute(Tags.InArena) == true
end

local function toggle()
	if inArena() then
		return
	end
	if target then
		LockOnController.unlock()
	else
		local best = bestTarget()
		if best then
			lock(best)
		end
	end
end

-- The tagged enemy Model a part belongs to, if any.
local function enemyFromPart(part: Instance): Model?
	local node: Instance? = part
	while node and node ~= Workspace do
		if node:IsA("Model") and CollectionService:HasTag(node, Tags.Enemy) then
			return node
		end
		node = node.Parent
	end
	return nil
end

-- Locks onto (or off) the enemy under a screen point.
local function tapAt(position: Vector2)
	local camera = Workspace.CurrentCamera
	if not camera or inArena() then
		return
	end
	local ray = camera:ViewportPointToRay(position.X, position.Y)
	local params = RaycastParams.new()
	params.FilterType = Enum.RaycastFilterType.Exclude
	params.FilterDescendantsInstances = if player.Character then { player.Character } else {}
	local hit = Workspace:Raycast(ray.Origin, ray.Direction * TAP_RAY_LENGTH, params)
	local model = hit and enemyFromPart(hit.Instance)
	if not model then
		return -- tapping empty ground keeps the current lock
	end
	if model == target then
		LockOnController.unlock()
	else
		lock(model)
	end
end

-- Every frame while locked: check the lock is still valid.
local function step()
	local model = target
	if not model then
		return
	end
	local _, root = enemyParts(model)
	local mine = myRoot()
	local humanoid = myHumanoid()
	if not root or not mine or not humanoid or humanoid.Health <= 0 then
		LockOnController.unlock()
		return
	end
	if (root.Position - mine.Position).Magnitude > LockOnConfig.BreakDistance then
		LockOnController.unlock()
		return
	end
	if root ~= targetRoot then
		-- Same model, new root part (rebuilt): follow the new one.
		targetRoot = root
		CameraController.setLockTarget(root)
	end
end

function LockOnController.init()
	UserInputService.InputBegan:Connect(function(input, gameProcessed)
		if gameProcessed then
			return
		end
		if input.KeyCode == KEY_LOCK or input.KeyCode == PAD_LOCK then
			toggle()
		end
	end)
	-- A "tap" = a touch that ends quickly without moving much. Tracked by hand instead of
	-- with UserInputService.TouchTap: in the playtest TouchTap never locked on (the camera's
	-- own touch handling seems to claim it), and a drag to turn the camera must not count.
	UserInputService.InputBegan:Connect(function(input, gameProcessed)
		if input.UserInputType == Enum.UserInputType.Touch and not gameProcessed then
			touchStarts[input] = { position = Vector2.new(input.Position.X, input.Position.Y), time = os.clock() }
		end
	end)
	UserInputService.InputEnded:Connect(function(input)
		local start = touchStarts[input]
		touchStarts[input] = nil
		if not start then
			return
		end
		local position = Vector2.new(input.Position.X, input.Position.Y)
		if (position - start.position).Magnitude <= TAP_MAX_MOVE and os.clock() - start.time <= TAP_MAX_SECONDS then
			tapAt(position)
		end
	end)
	-- A new life starts unlocked (the old character's AutoRotate setting died with it).
	player.CharacterAdded:Connect(function()
		LockOnController.unlock()
	end)
	-- Entering the arena drops any lock you had.
	player:GetAttributeChangedSignal(Tags.InArena):Connect(function()
		if inArena() then
			LockOnController.unlock()
		end
	end)
	-- Right after the camera, so the character turns using this frame's positions.
	RunService:BindToRenderStep(RENDER_STEP_NAME, Enum.RenderPriority.Camera.Value + 2, step)
end

return LockOnController
