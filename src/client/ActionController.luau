--!strict
--[[
	ActionController (client): turns input into actions for YOUR character.

	Controls
	  PC:      Left click = attack | Q = dash | hold Left Shift = sprint
	           hold F = block (tap just before a hit = parry) | hold R, let go = heavy attack
	  Mobile:  ATTACK, DASH, SPRINT, BLOCK and HEAVY buttons (drawn by
	           TouchControlsController; sprint is a toggle there, since holding a button
	           while steering is awkward; BLOCK and HEAVY are held)
	  Gamepad: R2 = attack | B = dash | press L3 (left stick) = sprint toggle
	           hold L2 = block | hold Y, let go = heavy attack
	Block and heavy are EXPERIMENTAL (ExperimentConfig.Block / HeavyAttack, not final).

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
local Tags = require(Shared:WaitForChild("Tags"))
local Core = Shared:WaitForChild("Core")
local ActionRules = require(Core:WaitForChild("ActionRules"))
local DashDirection = require(Core:WaitForChild("DashDirection"))
local Config = Shared:WaitForChild("Config")
local AnimationConfig = require(Config:WaitForChild("AnimationConfig"))
local AttackConfig = require(Config:WaitForChild("AttackConfig"))
local CharacterConfig = require(Config:WaitForChild("CharacterConfig"))
local ExperimentConfig = require(Config:WaitForChild("ExperimentConfig"))

local LockOnController = require(script.Parent:WaitForChild("LockOnController"))

-- Key bindings (not gameplay values, so constants here).
local KEY_DASH = Enum.KeyCode.Q
local KEY_SPRINT = Enum.KeyCode.LeftShift
local PAD_ATTACK = Enum.KeyCode.ButtonR2
local PAD_DASH = Enum.KeyCode.ButtonB
local PAD_SPRINT = Enum.KeyCode.ButtonL3
local KEY_BLOCK = Enum.KeyCode.F
local PAD_BLOCK = Enum.KeyCode.ButtonL2
local KEY_HEAVY = Enum.KeyCode.R -- was E; R freed up when the pet command was removed
local PAD_HEAVY = Enum.KeyCode.ButtonY
-- Hold-pose clips (EXPERIMENTAL, hand-keyed in Shared.Anims).
local ANIM_BLOCK = "Block_Guard"
local ANIM_CHARGE = "Heavy_Charge"
local ANIM_SWING = "Heavy_Swing"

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
	-- EXPERIMENTAL block / heavy
	blocking: boolean,
	blockReadyAt: number,
	charging: boolean,
	chargeStartedAt: number,
	heavyReadyAt: number,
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
	blocking = false,
	blockReadyAt = 0,
	charging = false,
	chargeStartedAt = 0,
	heavyReadyAt = 0,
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
-- Any table with these fields: an M1's AttackSpec, or ExperimentConfig.HeavyAttack.
type LungeSpec = { Startup: number, LungeSpeed: number, LungeDuration: number }

local function scheduleLunge(spec: LungeSpec)
	local token = state.actionToken
	local delay = ActionRules.lungeDelay(spec.Startup, spec.LungeDuration, CharacterConfig.Lunge.ClientLead)
	task.delay(delay, function()
		local root, character = state.root, state.character
		if state.actionToken ~= token or not root or not character or not alive() then
			return
		end
		Motion.push(root, root.CFrame.LookVector * spec.LungeSpeed, spec.LungeDuration, {
			exclude = character :: Instance,
			distance = CharacterConfig.Lunge.StopDistance,
		})
	end)
end

local function tryM1(): boolean
	local t = now()
	if state.blocking or state.charging then
		return false
	end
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

-- EXPERIMENT wave arena: there the rifle (GunController) owns left-click and R, so
-- punches, block and the heavy are off. Dash and sprint still work. (The server
-- refuses them too; this just stops the client playing a punch that won't happen.)
local function meleeOff(): boolean
	return player:GetAttribute(Tags.InArena) == true
end

local function pressM1()
	if state.blocking or state.charging or meleeOff() then
		return -- not buffered either: letting go of block shouldn't throw a punch
	end
	if not tryM1() then
		-- Too early? Queue it so a slightly early click still lands on time.
		state.bufferedM1At = now()
	end
end

---------------------------------------------------------------------------------------
-- EXPERIMENTAL block / parry and heavy attack (ExperimentConfig, not final)
-- Predicted like the M1: the pose plays at once; the server decides what a block or a
-- swing actually does, and times the heavy's charge with its own clock.
---------------------------------------------------------------------------------------

local function startBlock()
	local t = now()
	local character = state.character
	if not ExperimentConfig.Block.Enabled or state.blocking or state.charging or meleeOff() then
		return
	end
	if not character or not alive() or t < state.blockReadyAt then
		return
	end
	-- Interrupts a punch or heavy swing in progress (same rule as the server).
	state.blocking = true
	state.comboIndex = 0
	state.bufferedM1At = nil
	state.actionToken += 1
	state.busyUntil = 0
	playCosmetic("blockAnim", function()
		Animations.stopActions(character)
		Animations.play(character, ANIM_BLOCK)
	end)
	Net.RequestBlock:FireServer(true)
end

local function stopBlock()
	if not state.blocking then
		return
	end
	state.blocking = false
	state.blockReadyAt = now() + ExperimentConfig.Block.ReblockDelay
	local character = state.character
	if character then
		playCosmetic("blockAnimStop", function()
			Animations.stop(character, ANIM_BLOCK)
		end)
	end
	Net.RequestBlock:FireServer(false)
end

local function startCharge()
	local t = now()
	local character = state.character
	if not ExperimentConfig.HeavyAttack.Enabled or state.blocking or state.charging or meleeOff() then
		return
	end
	if not character or not canAct(t) or t < state.comboCooldownUntil then
		return
	end
	-- The later of our own prediction and the server's published cooldown.
	if t < math.max(state.heavyReadyAt, numberAttribute("HeavyReadyAt")) then
		return
	end
	state.charging = true
	state.chargeStartedAt = t
	state.comboIndex = 0
	state.bufferedM1At = nil
	state.actionToken += 1
	playCosmetic("chargeAnim", function()
		Animations.stopActions(character)
		Animations.play(character, ANIM_CHARGE)
	end)
	Net.RequestHeavy:FireServer(true)
end

local function releaseCharge()
	if not state.charging then
		return
	end
	local settings = ExperimentConfig.HeavyAttack
	local t = now()
	state.charging = false
	state.busyUntil = t + settings.Recovery
	state.heavyReadyAt = t + settings.Cooldown
	state.actionToken += 1
	local character = state.character
	if character then
		playCosmetic("swingAnim", function()
			Animations.stop(character, ANIM_CHARGE)
			-- Re-timed so the swing's "Hit" pose lands when the server deals the damage.
			Animations.play(character, ANIM_SWING, { hitTime = settings.Startup })
		end)
	end
	scheduleLunge(settings)
	Net.RequestHeavy:FireServer(false)
end

-- A dash drops a block or a charging heavy (the server does the same on its side).
local function dropGuardAndCharge()
	if state.blocking then
		state.blocking = false
		state.blockReadyAt = now() + ExperimentConfig.Block.ReblockDelay
		Net.RequestBlock:FireServer(false)
	end
	state.charging = false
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

	dropGuardAndCharge()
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
		exclude = character :: Instance,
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
	if kind == "Block" or kind == "Heavy" then
		-- The server never started it: drop the pose so we don't look stuck in it.
		if kind == "Block" then
			state.blocking = false
		else
			state.charging = false
		end
		local character = state.character
		if character then
			playCosmetic("rejectStop", function()
				Animations.stop(character, if kind == "Block" then ANIM_BLOCK else ANIM_CHARGE)
			end)
		end
	end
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
	-- A new life starts with nothing held. (The server forgot the old life's block and
	-- charge when it died, so there's nothing to tell it.)
	state.blocking = false
	state.blockReadyAt = 0
	state.charging = false
	state.heavyReadyAt = 0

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
	elseif input.KeyCode == KEY_BLOCK or input.KeyCode == PAD_BLOCK then
		startBlock()
	elseif input.KeyCode == KEY_HEAVY or input.KeyCode == PAD_HEAVY then
		startCharge()
	end
end

local function onInputEnded(input: InputObject)
	-- Not filtered by gameProcessed: a release must always count, or sprint could stick.
	if input.KeyCode == KEY_SPRINT then
		setSprint(false)
	elseif input.KeyCode == KEY_BLOCK or input.KeyCode == PAD_BLOCK then
		stopBlock()
	elseif input.KeyCode == KEY_HEAVY or input.KeyCode == PAD_HEAVY then
		releaseCharge()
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
-- Held buttons (EXPERIMENTAL): true = pressed, false = let go.
function ActionController.setBlock(held: boolean)
	if held then
		startBlock()
	else
		stopBlock()
	end
end
function ActionController.setHeavy(held: boolean)
	if held then
		startCharge()
	else
		releaseCharge()
	end
end

-- Fires a buffered click on the first frame it's allowed.
local function onRenderStep()
	-- Held the heavy too long: swing (the server does the same at the same moment).
	if state.charging and now() - state.chargeStartedAt >= ExperimentConfig.HeavyAttack.MaxHold then
		releaseCharge()
	end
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
	-- EXPERIMENTAL enemy parry: the server stunned us. Match it here, or our predicted
	-- punches would play during the stun and then get rejected one by one.
	Net.GotParried.OnClientEvent:Connect(function(stunSeconds: unknown)
		if typeof(stunSeconds) ~= "number" or not (stunSeconds >= 0 and stunSeconds <= 5) then
			return
		end
		state.busyUntil = now() + stunSeconds
		state.comboIndex = 0
		state.bufferedM1At = nil
		state.actionToken += 1
	end)
end

return ActionController
