--!strict
--[[
	CameraController (client): the ONE script that moves the camera AND turns your
	character. (One owner per thing, the same rule as WalkSpeed: two scripts turning the
	character or moving the camera fight each other and jitter.)

	Every frame, right after Roblox's own camera script has placed the camera:

	1. Facing ("always shift-lock"). Your character always faces where the camera looks
	   (or, while locked on, the target). Turning only around the vertical axis ("yaw"),
	   so you never tilt. Humanoid.AutoRotate (Roblox turning you toward where you walk)
	   is switched off, or it would fight this every frame. Result: A/D strafe sideways
	   instead of turning you, and attacks go where you look.
	   On PC the mouse is also locked to the middle of the screen (MouseBehavior.LockCenter),
	   so moving the mouse turns the camera, like Roblox's Shift-lock. (Roblox's own
	   Shift-lock toggle is disabled in default.project.json; Shift is sprint here.)
	   A menu that needs clicking (the pets menu) frees the mouse while it's open with
	   CameraController.setMouseFree(true), or its buttons could never be clicked.

	2. Shoulder camera (not locked on). The camera is slid a little to the right, in the
	   CAMERA's own directions, so your character doesn't block the middle of the screen.
	   Done after Roblox's camera update rather than with Humanoid.CameraOffset: in the
	   combat-game project CameraOffset lagged a frame behind fast mouse flicks and made
	   the camera wobble (lesson learned there). A short raycast stops the slide at walls.

	3. Lock-on camera (Elden Ring style). While LockOnController has a target, the camera
	   sits behind you on the line from you to the target, above your head, looking toward
	   the target. The camera is switched to "Scriptable" (Roblox's camera script stops
	   moving it) and back to "Custom" when the lock ends.

	4. Sprint FOV. FOV ("field of view") is how wide the camera sees, in degrees. It widens
	   while you're actually sprinting (the server gave you sprint speed AND you're moving)
	   and eases back when you stop.

	5. Screen shake (EXPERIMENTAL, ExperimentConfig.ScreenShake, not final). Other scripts
	   call CameraController.shake(); the jolt is added last, on top of everything above,
	   and fades to nothing over its duration. Done here because this is the one script
	   that moves the camera.

	Camera numbers are cosmetic, so they're constants here, not Config.
]]

local Players = game:GetService("Players")
local ReplicatedStorage = game:GetService("ReplicatedStorage")
local RunService = game:GetService("RunService")
local UserInputService = game:GetService("UserInputService")
local Workspace = game:GetService("Workspace")

local CharacterConfig =
	require(ReplicatedStorage:WaitForChild("Shared"):WaitForChild("Config"):WaitForChild("CharacterConfig"))

local RENDER_STEP_NAME = "DC_Camera"

-- Shoulder camera (not locked on): offset in the camera's own axes (X = right, Y = up).
local SHOULDER_OFFSET = Vector3.new(1.75, 0.4, 0)
local FIRST_PERSON_DISTANCE = 1 -- zoomed in closer than this = first person, no slide

-- Sprint FOV.
local DEFAULT_FOV = 70 -- Roblox's default
local SPRINT_FOV = 82
local FOV_EASE = 8 -- higher = reaches the target FOV faster
local MOVING_THRESHOLD = 0.1 -- MoveDirection length that counts as "moving"

-- Lock-on camera.
local LOCK_DISTANCE = 12 -- studs behind the character
-- High enough that the target shows ABOVE your head instead of behind it (at 4 studs
-- the playtest showed the dummy hidden behind the player's head).
local LOCK_HEIGHT = 6 -- studs above the character's root
local LOCK_FOCUS_HEIGHT = 1.5 -- the point between player and target we look at sits this high
local LOCK_LOOK_BLEND = 0.8 -- 0 = look at the player, 1 = look straight at the target
local LOCK_EASE = 14 -- higher = the camera swings over faster when a lock starts
-- After this long the camera follows exactly instead of easing. Why: Roblox turns your
-- movement keys to match the CAMERA, so a camera that trails behind as you circle the
-- target turned "left" into "back-left" (found in playtest: strafing and dashing left
-- drifted away from the target).
local LOCK_BLEND_TIME = 0.3
local WALL_MARGIN = 0.5 -- keep the camera this far in front of a wall
local MIN_FLAT_DISTANCE = 0.5 -- closer than this (horizontally) = keep the last direction

local CameraController = {}

local player = Players.LocalPlayer
local lockTarget: BasePart? = nil
local lastLockDirection = Vector3.new(0, 0, -1)
local wasLocked = false
local mouseFree = false -- true while a menu needs the cursor
local lockedFor = 0 -- seconds since the current lock started
-- Current shake: strength (studs), total length and time left (seconds).
local shakeAmplitude = 0
local shakeDuration = 0
local shakeLeft = 0
local shakeRandom = Random.new()

local wallParams = RaycastParams.new()
wallParams.FilterType = Enum.RaycastFilterType.Exclude
wallParams.IgnoreWater = true

-- Called by LockOnController: the part to keep in view (the target's root), or nil.
function CameraController.setLockTarget(part: BasePart?)
	if part ~= lockTarget then
		lockedFor = 0 -- a new target: swing over smoothly again
	end
	lockTarget = part
end

-- Called by menus: true = let the mouse move freely (to click buttons), false = lock it
-- to the middle again.
function CameraController.setMouseFree(free: boolean)
	mouseFree = free
end

-- Shakes the camera: `amplitude` studs at first, fading out over `duration` seconds.
-- A weaker shake never cuts a stronger one short.
function CameraController.shake(amplitude: number, duration: number)
	if not (amplitude > 0 and duration > 0) then
		return
	end
	local current = if shakeDuration > 0 then shakeAmplitude * (shakeLeft / shakeDuration) else 0
	if amplitude >= current then
		shakeAmplitude = amplitude
		shakeDuration = duration
		shakeLeft = duration
	end
end

-- Adds this frame's shake offset, sideways and up/down in the camera's own directions.
local function applyShake(camera: Camera, dt: number)
	if shakeLeft <= 0 then
		return
	end
	shakeLeft = math.max(shakeLeft - dt, 0)
	local strength = shakeAmplitude * (shakeLeft / shakeDuration)
	local offset = Vector3.new(shakeRandom:NextNumber(-1, 1), shakeRandom:NextNumber(-1, 1), 0) * strength
	camera.CFrame += camera.CFrame:VectorToWorldSpace(offset)
end

-- Frame-rate independent easing: how far to move toward a goal this frame.
local function easeAlpha(rate: number, dt: number): number
	return 1 - math.exp(-rate * dt)
end

-- Turns the character to face a horizontal direction, keeping its position.
local function face(root: BasePart, direction: Vector3)
	local flat = Vector3.new(direction.X, 0, direction.Z)
	if flat.Magnitude > 1e-3 then
		root.CFrame = CFrame.lookAt(root.Position, root.Position + flat)
	end
end

local function updateFov(camera: Camera, humanoid: Humanoid, dt: number)
	local sprinting = humanoid.WalkSpeed >= CharacterConfig.Movement.SprintSpeed - 0.01
		and humanoid.MoveDirection.Magnitude > MOVING_THRESHOLD
	local goal = if sprinting then SPRINT_FOV else DEFAULT_FOV
	camera.FieldOfView += (goal - camera.FieldOfView) * easeAlpha(FOV_EASE, dt)
end

-- Slides the camera over the right shoulder (camera-space), stopping short of walls.
local function applyShoulder(camera: Camera, character: Model)
	local base = camera.CFrame
	if (base.Position - camera.Focus.Position).Magnitude < FIRST_PERSON_DISTANCE then
		return
	end
	local slide = base:VectorToWorldSpace(SHOULDER_OFFSET)
	local length = slide.Magnitude
	wallParams.FilterDescendantsInstances = { character }
	local hit = Workspace:Raycast(base.Position, slide.Unit * (length + WALL_MARGIN), wallParams)
	if hit then
		slide = slide.Unit * math.min(math.max(hit.Distance - WALL_MARGIN, 0), length)
	end
	camera.CFrame = base + slide
end

local function updateLock(camera: Camera, root: BasePart, character: Model, target: BasePart, dt: number)
	-- Horizontal direction from you to the target.
	local toTarget = target.Position - root.Position
	local flat = Vector3.new(toTarget.X, 0, toTarget.Z)
	if flat.Magnitude > MIN_FLAT_DISTANCE then
		lastLockDirection = flat.Unit
	end
	face(root, lastLockDirection)

	local pivot = root.Position + Vector3.new(0, LOCK_HEIGHT, 0)
	local wanted = pivot - lastLockDirection * LOCK_DISTANCE

	-- Don't put the camera inside a wall behind you: stop just short of it.
	wallParams.FilterDescendantsInstances = { character }
	local hit = Workspace:Raycast(pivot, wanted - pivot, wallParams)
	if hit then
		wanted = hit.Position + (pivot - wanted).Unit * WALL_MARGIN
	end

	local playerFocus = root.Position + Vector3.new(0, LOCK_FOCUS_HEIGHT, 0)
	local lookAt = playerFocus:Lerp(target.Position, LOCK_LOOK_BLEND)
	local goal = CFrame.lookAt(wanted, lookAt)
	lockedFor += dt
	if lockedFor < LOCK_BLEND_TIME then
		camera.CFrame = camera.CFrame:Lerp(goal, easeAlpha(LOCK_EASE, dt))
	else
		camera.CFrame = goal
	end
end

local function step(dt: number)
	local camera = Workspace.CurrentCamera
	local character = player.Character
	local humanoid = character and character:FindFirstChildOfClass("Humanoid")
	local root = character and character:FindFirstChild("HumanoidRootPart")
	if not camera or not character or not humanoid or not (root and root:IsA("BasePart")) then
		return
	end

	-- Re-applied every frame: Roblox's own camera scripts reset MouseBehavior otherwise.
	-- Only with a mouse: on a phone there's no cursor to lock.
	if UserInputService.MouseEnabled then
		UserInputService.MouseBehavior = if mouseFree then Enum.MouseBehavior.Default else Enum.MouseBehavior.LockCenter
	end

	updateFov(camera, humanoid, dt)

	if humanoid.Health <= 0 then
		return -- let a dead body fall however it falls
	end
	humanoid.AutoRotate = false

	local target = lockTarget
	local locked = target ~= nil and target:IsDescendantOf(Workspace)
	if locked and target then
		if not wasLocked then
			camera.CameraType = Enum.CameraType.Scriptable
			lockedFor = 0
		end
		updateLock(camera, root, character, target, dt)
	else
		if wasLocked then
			-- Hand the camera back to Roblox's script, which carries on from the current view.
			camera.CameraType = Enum.CameraType.Custom
		end
		-- Face where the camera looks (read BEFORE the shoulder slide moves it sideways).
		face(root, camera.CFrame.LookVector)
		applyShoulder(camera, character)
	end
	wasLocked = locked
	applyShake(camera, dt) -- last, on top of everything else
end

function CameraController.init()
	-- Camera.Value + 1 = right after Roblox's own camera script has run this frame.
	RunService:BindToRenderStep(RENDER_STEP_NAME, Enum.RenderPriority.Camera.Value + 1, step)
end

return CameraController
