--!strict
--[[
	Motion (shared): short, snappy physics pushes for dashes, lunges and knockback.

	How a push works:
	- A LinearVelocity constraint forces the character's HORIZONTAL speed to a fixed
	  velocity for `duration` seconds. "Plane" mode leaves the vertical axis alone, so
	  gravity still works (no floating).
	- The velocity is also set directly at the start, which wakes a "sleeping" (idle) body
	  that would otherwise ignore the new constraint.
	- When the push ends, horizontal speed is zeroed at once. That's the "snappy" part:
	  the character stops dead instead of sliding on, which is what felt floaty before.
	- If `stopNear` is given, the push ends early when another character is right in front,
	  so a dash or lunge never rams into someone at an odd angle.
	- While pushing, the Humanoid's Climbing state is switched off, so clipping a ledge or a
	  character during a dash can't start the climbing animation.

	Who calls it (Roblox physics rule: the machine that OWNS a part simulates it):
	- The client pushes its own character (dash, lunge): instant, no network wait.
	- The server pushes the bot (owns it) and knockback on anyone. A constraint the server
	  adds to a player's character replicates and that player's machine simulates it.

	Only one push per character at a time: a new push cancels the old one.

	Optional `steer`: called every frame (with the frame time) to give a new velocity (only X and Z are used),
	e.g. a locked-on dash that curves around its target. Returning nil keeps the last one.
]]

local RunService = game:GetService("RunService")
local Workspace = game:GetService("Workspace")

-- Big enough to beat a Humanoid walking against it; small enough to not fling anyone.
-- This is the force for a normal character (~13 mass units); heavier bodies get more in
-- proportion (see MASS_BASELINE). Found in playtest (2026-12-06): the 2.5x-scaled boss
-- (mass 223) slowed from 90 to its walk speed mid-charge, covering 17 of its 45 studs,
-- because its own Humanoid out-pushed a force sized for a normal character.
local MAX_FORCE = 400000
local MASS_BASELINE = 13
-- Radius of the ball swept ahead to look for characters in the way.
local PROBE_RADIUS = 1.2

local Motion = {}

export type StopNear = {
	-- Never "in the way": the pushed character itself, or a whole folder of characters
	-- (enemies pass the Enemies folder, so a dash isn't stopped by its own allies).
	exclude: Instance,
	distance: number, -- stop when a character is this close ahead
}

-- root -> function that ends that root's current push
local active: { [BasePart]: () -> () } = {}

-- True if another character is within `distance` studs ahead along `direction`.
local function characterAhead(root: BasePart, direction: Vector3, stop: StopNear): boolean
	if direction.Magnitude < 1e-3 then
		return false
	end
	local params = RaycastParams.new()
	params.FilterType = Enum.RaycastFilterType.Exclude
	params.FilterDescendantsInstances = { stop.exclude }
	local result = Workspace:Spherecast(root.Position, PROBE_RADIUS, direction.Unit * stop.distance, params)
	if not result then
		return false
	end
	local model = result.Instance:FindFirstAncestorOfClass("Model")
	-- Walk up past accessories/weapon models to the character that owns the Humanoid.
	while model and not model:FindFirstChildOfClass("Humanoid") do
		model = model:FindFirstAncestorOfClass("Model")
	end
	return model ~= nil
end

-- Pushes `root` at `velocity` (only X and Z are used) for `duration` seconds.
-- Returns a function that ends the push early.
function Motion.push(
	root: BasePart,
	velocity: Vector3,
	duration: number,
	stopNear: StopNear?,
	steer: ((dt: number) -> Vector3?)?
): () -> ()
	local previous = active[root]
	if previous then
		previous()
	end

	local humanoid: Humanoid? = nil
	local character = root.Parent
	if character then
		humanoid = character:FindFirstChildOfClass("Humanoid")
	end

	local horizontal = Vector3.new(velocity.X, 0, velocity.Z)
	if steer then
		-- Steered from the very first frame, so the first frame isn't a step the old way.
		local first = steer(0)
		if first then
			horizontal = Vector3.new(first.X, 0, first.Z)
		end
	end
	if stopNear and characterAhead(root, horizontal, stopNear) then
		-- Already face to face: don't push at all.
		return function() end
	end

	local attachment = Instance.new("Attachment")
	attachment.Name = "MotionAttachment"
	attachment.Parent = root

	local constraint = Instance.new("LinearVelocity")
	constraint.Name = "MotionPush"
	constraint.Attachment0 = attachment
	constraint.RelativeTo = Enum.ActuatorRelativeTo.World
	constraint.VelocityConstraintMode = Enum.VelocityConstraintMode.Plane
	constraint.PrimaryTangentAxis = Vector3.xAxis
	constraint.SecondaryTangentAxis = Vector3.zAxis
	constraint.PlaneVelocity = Vector2.new(horizontal.X, horizontal.Z)
	constraint.MaxForce = MAX_FORCE * math.max(root.AssemblyMass / MASS_BASELINE, 1)
	constraint.Parent = root

	-- Start moving NOW, by setting the velocity directly as well. Why: a character that
	-- has stood still for a moment is put to "sleep" by the physics engine, and a sleeping
	-- body ignores a newly added constraint (found in playtest: about half of all flinch
	-- pushes on an idle bot did nothing). Setting the velocity wakes it up.
	local current = root.AssemblyLinearVelocity
	root.AssemblyLinearVelocity = Vector3.new(horizontal.X, current.Y, horizontal.Z)

	if humanoid then
		humanoid:SetStateEnabled(Enum.HumanoidStateType.Climbing, false)
	end

	local ended = false
	local connection: RBXScriptConnection? = nil
	local extraConnection: RBXScriptConnection? = nil -- the steering one, if any
	local function finish()
		if ended then
			return
		end
		ended = true
		if connection then
			connection:Disconnect()
		end
		if extraConnection then
			extraConnection:Disconnect()
		end
		constraint:Destroy()
		attachment:Destroy()
		if active[root] == finish then
			active[root] = nil
		end
		if root:IsDescendantOf(game) then
			-- Stop dead: keep vertical speed (falling), drop the horizontal speed.
			local v = root.AssemblyLinearVelocity
			root.AssemblyLinearVelocity = Vector3.new(0, v.Y, 0)
		end
		if humanoid and humanoid.Parent then
			humanoid:SetStateEnabled(Enum.HumanoidStateType.Climbing, true)
		end
	end
	active[root] = finish

	local elapsed = 0
	connection = RunService.Heartbeat:Connect(function(dt)
		elapsed += dt
		local done = elapsed >= duration or not root:IsDescendantOf(game)
		if done or (stopNear and characterAhead(root, horizontal, stopNear)) then
			finish()
		end
	end)

	-- Steering runs on PreSimulation (right BEFORE physics moves the body), not Heartbeat
	-- (right after). Found in playtest: steering on Heartbeat aimed from the position one
	-- frame before the one physics then moved from, so a dash curving around a target
	-- drifted ~0.08 studs outward every frame.
	if steer then
		local steerConnection = RunService.PreSimulation:Connect(function(dt)
			if ended then
				return
			end
			local steered = steer(dt)
			if steered then
				horizontal = Vector3.new(steered.X, 0, steered.Z)
				constraint.PlaneVelocity = Vector2.new(horizontal.X, horizontal.Z)
				-- Also set the velocity itself: the constraint alone only turns the body's
				-- velocity toward the new direction during the step (found in playtest).
				local v = root.AssemblyLinearVelocity
				root.AssemblyLinearVelocity = Vector3.new(horizontal.X, v.Y, horizontal.Z)
			end
		end)
		extraConnection = steerConnection
	end

	return finish
end

-- Ends any push on this root (e.g. the character got hit mid-dash).
function Motion.cancel(root: BasePart)
	local finish = active[root]
	if finish then
		finish()
	end
end

return Motion
