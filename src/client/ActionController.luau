--!strict
--[[
	ActionController (client): turns input into actions for YOUR character.

	Controls
	  PC:      Left click = attack | Q = dash | hold Left Shift = sprint
	  Mobile:  ATTACK, DASH and SPRINT buttons (drawn by TouchControlsController; sprint is
	           a toggle there, since holding a button while steering is awkward)
	  Gamepad: R2 = attack | B = dash | press L3 (left stick) = sprint toggle

	While locked on (LockOnController), a dash curves around the target so "left" stays
	exactly left of you the whole way (DashDirection.aroundTarget explains why).

	"Client prediction": when you press a key, this checks the same rules the server will
	(shared/Core/ActionRules, plus the server's published dash cooldown) and, if the action
	should be allowed, plays its animation and movement IMMEDIATELY, then tells the server.
	Waiting for the server's answer first would add your ping to every punch, which is what
	makes combat feel floaty. The server still decides everything that matters (damage, who
	got hit); if it refuses, it fires ActionRejected and the prediction is undone here.

	Sprint is NOT predicted: the server is the only thing that sets WalkSpeed (two owners
	= a character fighting its own movement). The cost is your ping before you speed up.

	Every animation/effect call is wrapped (playCosmetic) so a broken animation can't stop
	input handling. Adapted from the combat-game project's CombatController.
]]

local Players = game:GetService("Players")
local ReplicatedStorage = game:GetService("ReplicatedStorage")
local RunService = game:GetService("RunService")
local UserInputService = game:GetService("UserInputService")
local Workspace = game:GetService("Workspace")

local Shared = ReplicatedStorage:WaitForChild("Shared")
local Animations = require(Shared:WaitForChild("Animations"))
local Motion = require(Shared:WaitForChild("Motion"))
local Net = require(Shared:WaitForChild("Net"))
local Core = Shared:WaitForChild("Core")
local ActionRules = require(Core:WaitForChild("ActionRules"))
local DashDirection = require(Core:WaitForChild("DashDirection"))
local Config = Shared:WaitForChild("Config")
local AnimationConfig = require(Config:WaitForChild("AnimationConfig"))
local AttackConfig = require(Config:WaitForChild("AttackConfig"))
local CharacterConfig = require(Config:WaitForChild("CharacterConfig"))

local LockOnController = require(script.Parent:WaitForChild("LockOnController"))

-- Key bindings (not gameplay values, so constants here).
local KEY_DASH = Enum.KeyCode.Q
local KEY_SPRINT = Enum.KeyCode.LeftShift
local PAD_ATTACK = Enum.KeyCode.ButtonR2
local PAD_DASH = Enum.KeyCode.ButtonB
local PAD_SPRINT = Enum.KeyCode.ButtonL3

local ActionController = {}

local player = Players.LocalPlayer

-- The local prediction of this character's state. Reset on every respawn.
type LocalState = {
	character: Model?,
	humanoid: Humanoid?,
	root: BasePart?,
	comboIndex: number,
	lastM1At: number,
	comboCooldownUntil: number,
	busyUntil: number,
	dashReadyAt: number,
	actionToken: number, -- bumped to cancel a scheduled lunge
	bufferedM1At: number?, -- a click slightly too early, waiting to fire
}

local state: LocalState = {
	character = nil,
	humanoid = nil,
	root = nil,
	comboIndex = 0,
	lastM1At = 0,
	comboCooldownUntil = 0,
	busyUntil = 0,
	dashReadyAt = 0,
	actionToken = 0,
	bufferedM1At = nil,
}

-- Sprint lives outside LocalState: it belongs to the player, not one life, so holding
-- Shift through a respawn keeps you running (the server keeps it per player too).
local sprinting = false

-- The clock the server and every client share (lesson from combat-game: os.clock()
-- would differ per machine, so the server's cooldown times would be meaningless here).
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

local function numberAttribute(name: string): number
	local character = state.character
	local value = character and character:GetAttribute(name)
	return if typeof(value) == "number" then value else 0
end

local function alive(): boolean
	local humanoid = state.humanoid
	return humanoid ~= nil and humanoid.Health > 0 and state.root ~= nil
end

-- Same rule as the server, but with no tolerance on the client.
local function canAct(t: number): boolean
	return alive() and ActionRules.canAct(t, state.busyUntil, 0)
end

---------------------------------------------------------------------------------------
-- Attack
---------------------------------------------------------------------------------------

-- Small step forward that ENDS a little before the server checks the hitbox (lesson from
-- combat-game: otherwise the server sees you mid-step and the hit misses).
local function scheduleLunge(spec: AttackConfig.AttackSpec)
	local token = state.actionToken
	local delay = ActionRules.lungeDelay(spec.Startup, spec.LungeDuration, CharacterConfig.Lunge.ClientLead)
	task.delay(delay, function()
		local root, character = state.root, state.character
		if state.actionToken ~= token or not root or not character or not alive() then
			return
		end
		Motion.push(root, root.CFrame.LookVector * spec.LungeSpeed, spec.LungeDuration, {
			exclude = character,
			distance = CharacterConfig.Lunge.StopDistance,
		})
	end)
end

local function tryM1(): boolean
	local t = now()
	if not canAct(t) or t < state.comboCooldownUntil then
		return false
	end
	local combo = AttackConfig.Combo
	local index = ActionRules.nextComboIndex(state.comboIndex, state.lastM1At, t, #combo, AttackConfig.ComboResetTime)
	local spec = combo[index]
	state.comboIndex = index
	state.lastM1At = t
	state.busyUntil = t + spec.Recovery
	if index == #combo then
		state.comboCooldownUntil = t + spec.Recovery + AttackConfig.ComboEndCooldown
	end

	state.actionToken += 1
	local character = state.character
	if character then
		playCosmetic("attackAnim", function()
			-- Re-timed so the punch's "Hit" pose lands exactly when the server deals damage.
			Animations.play(character, spec.Anim, { hitTime = spec.Startup })
		end)
	end
	scheduleLunge(spec)
	Net.RequestM1:FireServer()
	return true
end

local function pressM1()
	if not tryM1() then
		-- Too early? Queue it so a slightly early click still lands on time.
		state.bufferedM1At = now()
	end
end

---------------------------------------------------------------------------------------
-- Dash
---------------------------------------------------------------------------------------

-- The movement input as the player pressed it (X = right, Z = back; A = exactly left).
-- Roblox turns the keys to match the camera to make MoveDirection, so measuring
-- MoveDirection from the camera's own (flat) facing undoes that turn.
-- Returns nil with no input.
local function rawMoveVector(moveDirection: Vector3): Vector3?
	local camera = Workspace.CurrentCamera
	local flatMove = Vector3.new(moveDirection.X, 0, moveDirection.Z)
	if not camera or flatMove.Magnitude < 0.1 then
		return nil
	end
	local look = camera.CFrame.LookVector
	local flatLook = Vector3.new(look.X, 0, look.Z)
	if flatLook.Magnitude < 1e-3 then
		return nil -- camera looking straight down: no facing to measure from
	end
	local cameraYaw = CFrame.lookAt(Vector3.zero, flatLook)
	return cameraYaw:VectorToObjectSpace(flatMove).Unit
end

local function tryDash()
	local t = now()
	local root, humanoid, character = state.root, state.humanoid, state.character
	if not root or not humanoid or not character or not canAct(t) then
		return
	end
	-- The later of our own prediction and the server's published cooldown.
	if t < math.max(state.dashReadyAt, numberAttribute("DashReadyAt")) then
		return
	end

	-- Direction = where you're moving, already turned to match the camera by Roblox
	-- (MoveDirection), so it works the same with keys, a thumbstick or a gamepad.
	local move = humanoid.MoveDirection
	local direction = Vector3.new(move.X, 0, move.Z)
	if direction.Magnitude < 0.1 then
		local look = root.CFrame.LookVector
		direction = if CharacterConfig.Dash.NoInputDirection == "Back" then -look else look
		direction = Vector3.new(direction.X, 0, direction.Z)
	end
	direction = direction.Unit

	state.dashReadyAt = t + CharacterConfig.Dash.Cooldown
	state.busyUntil = t + CharacterConfig.Dash.Duration
	state.comboIndex = 0
	state.bufferedM1At = nil
	state.actionToken += 1 -- cancels a pending lunge

	-- The dash direction relative to where you face. Locked on, you always face the target,
	-- so use the RAW input instead (A = exactly left): MoveDirection is turned to match the
	-- CAMERA, and the lock camera eases along behind you, so "left of the camera" came out
	-- a few degrees back-left (found in playtest: the dash drifted away from the target).
	local localDir = root.CFrame:VectorToObjectSpace(direction)
	local lockedTarget = LockOnController.getTarget()
	local raw = if lockedTarget then rawMoveVector(humanoid.MoveDirection) else nil
	if raw then
		localDir = raw
	end
	-- Config holds a plain string; turn it into one of the 4 directions the type allows.
	local noInput: DashDirection.Dir = if CharacterConfig.Dash.NoInputDirection == "Back" then "Back" else "Front"
	local animName = AnimationConfig.Dash[DashDirection.clipFor(localDir.X, localDir.Z, noInput)]
	playCosmetic("dashAnim", function()
		Animations.stopActions(character) -- a dash cuts off a punch in progress
		Animations.play(character, animName)
	end)
	-- Locked on: re-aim every frame so the dash keeps the same direction RELATIVE TO THE
	-- TARGET (left stays left as you turn to keep facing it). Otherwise: a straight line.
	local steer: ((dt: number) -> Vector3?)? = nil
	local targetRoot = lockedTarget and lockedTarget:FindFirstChild("HumanoidRootPart")
	if targetRoot and targetRoot:IsA("BasePart") then
		local lockedRoot: BasePart = targetRoot
		-- Flat distance at the start: the dash keeps to this circle around the target.
		local startOffset = lockedRoot.Position - root.Position
		local holdDistance = Vector3.new(startOffset.X, 0, startOffset.Z).Magnitude
		steer = function(dt: number): Vector3?
			if not lockedRoot:IsDescendantOf(Workspace) then
				return nil -- target gone mid-dash: carry on in the last direction
			end
			local to = lockedRoot.Position - root.Position
			local speed = CharacterConfig.Dash.Speed
			local x, z = DashDirection.aroundTarget(localDir.X, localDir.Z, to.X, to.Z, speed * dt, holdDistance)
			-- The forward/back part of a diagonal dash (W+A, S+A) is meant to change the
			-- distance, so the circle we hold to moves with it (+Z = back = further away).
			holdDistance = math.max(holdDistance + localDir.Unit.Z * speed * dt, 0)
			return Vector3.new(x, 0, z) * speed
		end
	end
	-- Motion stops dead at the end (snappy, not floaty), stops short of anyone in front
	-- (no ramming into enemies), and turns off Climbing meanwhile (lessons from combat-game).
	Motion.push(root, direction * CharacterConfig.Dash.Speed, CharacterConfig.Dash.Duration, {
		exclude = character,
		distance = CharacterConfig.Dash.StopDistance,
	}, steer)
	Net.RequestDash:FireServer()
end

---------------------------------------------------------------------------------------
-- Sprint
---------------------------------------------------------------------------------------

local function setSprint(on: boolean)
	if sprinting == on then
		return
	end
	sprinting = on
	Net.RequestSprint:FireServer(on)
end

---------------------------------------------------------------------------------------
-- Server answers and respawns
---------------------------------------------------------------------------------------

local function onRejected(kind: unknown)
	if kind == "M1" then
		-- The server said no: undo our prediction so the next click isn't blocked.
		state.busyUntil = 0
		state.comboIndex = 0
		state.actionToken += 1
		local character = state.character
		if character then
			playCosmetic("rejectStop", function()
				Animations.stopActions(character)
			end)
		end
	end
	-- "Dash": the movement already happened; the server's DashReadyAt attribute keeps
	-- the cooldown honest, so there's nothing to undo.
end

local function onCharacterAdded(character: Model)
	state.character = character
	state.humanoid = nil
	state.root = nil
	state.comboIndex = 0
	state.lastM1At = 0
	state.comboCooldownUntil = 0
	state.busyUntil = 0
	state.dashReadyAt = 0
	state.actionToken += 1
	state.bufferedM1At = nil

	local humanoid = character:WaitForChild("Humanoid", 10)
	local root = character:WaitForChild("HumanoidRootPart", 10)
	if state.character ~= character then
		return -- respawned again while waiting
	end
	if humanoid and humanoid:IsA("Humanoid") then
		state.humanoid = humanoid
	end
	if root and root:IsA("BasePart") then
		state.root = root
	end
end

---------------------------------------------------------------------------------------
-- Input
---------------------------------------------------------------------------------------

local function onInputBegan(input: InputObject, gameProcessed: boolean)
	-- gameProcessed = the input went to the UI (typing in chat, clicking a button): ignore.
	if gameProcessed then
		return
	end
	if input.UserInputType == Enum.UserInputType.MouseButton1 or input.KeyCode == PAD_ATTACK then
		pressM1()
	elseif input.KeyCode == KEY_DASH or input.KeyCode == PAD_DASH then
		tryDash()
	elseif input.KeyCode == KEY_SPRINT then
		setSprint(true)
	elseif input.KeyCode == PAD_SPRINT then
		setSprint(not sprinting)
	end
end

local function onInputEnded(input: InputObject)
	-- Not filtered by gameProcessed: a release must always count, or sprint could stick.
	if input.KeyCode == KEY_SPRINT then
		setSprint(false)
	end
end

-- For the on-screen mobile buttons (TouchControlsController).
ActionController.attack = pressM1
ActionController.dash = tryDash
function ActionController.toggleSprint()
	setSprint(not sprinting)
end
function ActionController.isSprinting(): boolean
	return sprinting
end

-- Fires a buffered click on the first frame it's allowed.
local function onRenderStep()
	local buffered = state.bufferedM1At
	if buffered then
		-- Expired, or fired successfully: either way the buffer is used up.
		if now() - buffered > CharacterConfig.Input.BufferWindow or tryM1() then
			state.bufferedM1At = nil
		end
	end
end

function ActionController.init()
	player.CharacterAdded:Connect(onCharacterAdded)
	if player.Character then
		task.spawn(onCharacterAdded, player.Character)
	end
	UserInputService.InputBegan:Connect(onInputBegan)
	UserInputService.InputEnded:Connect(onInputEnded)
	RunService.RenderStepped:Connect(onRenderStep)
	Net.ActionRejected.OnClientEvent:Connect(onRejected)
	-- EXPERIMENTAL perfect dodge (ExperimentConfig, not final): the server refreshed our
	-- dash, so drop the local cooldown prediction too (or the next press would be blocked
	-- here before it ever reached the server).
	Net.PerfectDodge.OnClientEvent:Connect(function()
		state.dashReadyAt = 0
	end)
end

return ActionController
