--!strict
--[[
	PlayerCombatService (server): the authority on what each player's character does:
	M1 attacks, dashes, sprinting, health and walk speed.

	The pattern (same as the combat-game project, where it was playtested):
	- The CLIENT predicts its own actions for instant feedback (plays the punch, moves the
	  dash) and sends only intent: "I pressed M1", "I pressed dash", "sprint on/off".
	- The SERVER checks the action is allowed (cooldowns, busy, alive, rate limit), and for
	  attacks it runs its OWN hitbox from its own copy of the character's position. The
	  client never says who it hit or for how much.
	- If the server refuses, it tells the client (ActionRejected) so it can undo the prediction.

	State the client needs (dash cooldown) is published as Attributes on the character.
	Times use workspace:GetServerTimeNow(), the clock server and clients share; os.clock()
	would mean nothing on another machine (lesson from combat-game).

	Who can be hit: any Model tagged Tags.Enemy with a living Humanoid. Players can't hit
	each other (no PvP).
]]

local CollectionService = game:GetService("CollectionService")
local Players = game:GetService("Players")
local ReplicatedStorage = game:GetService("ReplicatedStorage")
local RunService = game:GetService("RunService")
local Workspace = game:GetService("Workspace")

local Shared = ReplicatedStorage:WaitForChild("Shared")
local Motion = require(Shared:WaitForChild("Motion"))
local Net = require(Shared:WaitForChild("Net"))
local Tags = require(Shared:WaitForChild("Tags"))
local ActionRules = require(Shared:WaitForChild("Core"):WaitForChild("ActionRules"))
local Config = Shared:WaitForChild("Config")
local AttackConfig = require(Config:WaitForChild("AttackConfig"))
local CharacterConfig = require(Config:WaitForChild("CharacterConfig"))
local ExperimentConfig = require(Config:WaitForChild("ExperimentConfig"))
local NetConfig = require(Config:WaitForChild("NetConfig"))

local RateLimit = require(script.Parent:WaitForChild("Core"):WaitForChild("RateLimit"))
local DamageService = require(script.Parent:WaitForChild("DamageService"))

local EMPOWER_COLOR = Color3.fromRGB(255, 200, 60) -- perfect-dodge buff glow (cosmetic)

-- Debug: draw every hitbox as a red box for a moment. Off for normal play.
local DEBUG_HITBOXES = false
local DEBUG_HITBOX_SECONDS = 0.25

-- One player's current life. A respawn is a new Model and Humanoid, so a new record.
type Fighter = {
	player: Player,
	model: Model,
	humanoid: Humanoid,
	root: BasePart,
	alive: boolean,

	comboIndex: number,
	lastM1At: number,
	comboCooldownUntil: number,
	busyUntil: number, -- mid-attack/dash: no new action until then
	actionWalkSpeed: number, -- walk speed while busy
	actionToken: number, -- bumped to cancel a scheduled hit (player died, etc.)
	iframeEnd: number,
	dashReadyAt: number,
	empoweredUntil: number, -- EXPERIMENTAL perfect-dodge buff (ExperimentConfig)

	connections: { RBXScriptConnection },
}

local PlayerCombatService = {}

local fighters: { [Player]: Fighter } = {}
-- Sprint on/off per PLAYER (not per life), so holding Shift through a respawn keeps running.
local sprintHeld: { [Player]: boolean } = {}

-- One rate limiter per Request* remote (anti-spam, separate from gameplay cooldowns).
local limiters: { [string]: RateLimit.Limiter } = {
	RequestM1 = RateLimit.new(NetConfig.RateLimit.RequestM1),
	RequestDash = RateLimit.new(NetConfig.RateLimit.RequestDash),
	RequestSprint = RateLimit.new(NetConfig.RateLimit.RequestSprint),
}

local function now(): number
	return Workspace:GetServerTimeNow()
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

local function isCurrent(f: Fighter): boolean
	return f.alive and fighters[f.player] == f
end

---------------------------------------------------------------------------------------
-- Hits
---------------------------------------------------------------------------------------

-- The enemy Model a part belongs to (walks up past accessories), if it's a living enemy.
local function enemyFromPart(part: BasePart): (Model?, Humanoid?)
	local node: Instance? = part.Parent
	while node and node ~= Workspace do
		if node:IsA("Model") and CollectionService:HasTag(node, Tags.Enemy) then
			local humanoid = node:FindFirstChildOfClass("Humanoid")
			if humanoid and humanoid.Health > 0 then
				return node, humanoid
			end
			return nil, nil
		end
		node = node.Parent
	end
	return nil, nil
end

-- Every living enemy inside the box in front of the player (server-side positions only).
local function queryHitbox(f: Fighter, reach: number, width: number): { [Model]: Humanoid }
	local size = Vector3.new(width, AttackConfig.HitboxHeight, reach)
	-- Box from the player's centre forward to `reach` (Roblox's forward is -Z).
	local cframe = f.root.CFrame * CFrame.new(0, 0, -reach / 2)
	local params = OverlapParams.new()
	params.FilterType = Enum.RaycastFilterType.Exclude
	params.FilterDescendantsInstances = { f.model }

	if DEBUG_HITBOXES then
		local box = Instance.new("Part")
		box.Anchored = true
		box.CanCollide = false
		box.CanQuery = false
		box.CanTouch = false
		box.Transparency = 0.7
		box.Color = Color3.new(1, 0, 0)
		box.Size = size
		box.CFrame = cframe
		box.Parent = Workspace
		task.delay(DEBUG_HITBOX_SECONDS, box.Destroy, box)
	end

	-- A table keyed by model, so an enemy touching the box with 10 parts is hit once.
	local found: { [Model]: Humanoid } = {}
	for _, part in Workspace:GetPartBoundsInBox(cframe, size, params) do
		local model, humanoid = enemyFromPart(part)
		if model and humanoid then
			found[model] = humanoid
		end
	end
	return found
end

local function isEmpowered(f: Fighter): boolean
	return ExperimentConfig.PerfectDodge.Enabled and now() < f.empoweredUntil
end

local function performHit(f: Fighter, spec: AttackConfig.AttackSpec, heavy: boolean)
	local empowered = isEmpowered(f)
	local dodge = ExperimentConfig.PerfectDodge
	local damage = if empowered then spec.Damage * dodge.DamageMultiplier else spec.Damage
	for model in queryHitbox(f, spec.Reach, spec.Width) do
		-- DamageService also plays the flinch, damage numbers, stagger and hit-stop.
		DamageService.hitEnemy(model, damage, "Player", {
			attacker = f.player,
			heavy = heavy,
			empowered = empowered,
			staggerMultiplier = if empowered then dodge.StaggerMultiplier else 1,
		})

		local root = model:FindFirstChild("HumanoidRootPart")
		if root and root:IsA("BasePart") then
			-- Sparks between the two, at chest height.
			local away = root.Position - f.root.Position
			local flat = Vector3.new(away.X, 0, away.Z)
			local contact = if flat.Magnitude > 1e-3 then root.Position - flat.Unit * 1.2 else root.Position
			Net.HitEffect:FireAllClients(contact, AttackConfig.HitSound)

			-- Small shove away from the player so the hit has weight. Motion also sets the
			-- velocity directly, because a standing enemy is "asleep" in the physics engine
			-- and ignores a new constraint (lesson from combat-game).
			if flat.Magnitude > 1e-3 then
				Motion.push(root, flat.Unit * spec.PushSpeed, spec.PushDuration)
			end
		end
	end
end

---------------------------------------------------------------------------------------
-- Actions
---------------------------------------------------------------------------------------

local function canAct(f: Fighter, t: number): boolean
	return f.alive and ActionRules.canAct(t, f.busyUntil, CharacterConfig.Input.ServerTolerance)
end

local function m1(f: Fighter): boolean
	local t = now()
	if not canAct(f, t) or t < f.comboCooldownUntil - CharacterConfig.Input.ServerTolerance then
		return false
	end
	local combo = AttackConfig.Combo
	local index = ActionRules.nextComboIndex(f.comboIndex, f.lastM1At, t, #combo, AttackConfig.ComboResetTime)
	local spec = combo[index]
	f.comboIndex = index
	f.lastM1At = t
	f.busyUntil = t + spec.Recovery
	f.actionWalkSpeed = spec.WalkSpeed
	if index == #combo then
		f.comboCooldownUntil = t + spec.Recovery + AttackConfig.ComboEndCooldown
	end

	f.actionToken += 1
	local token = f.actionToken
	task.delay(spec.Startup, function()
		-- Cancelled if the player died or respawned during the wind-up.
		if isCurrent(f) and f.actionToken == token then
			performHit(f, spec, index == #combo) -- the combo ender is a "heavy" hit
		end
	end)
	return true
end

local function dash(f: Fighter): boolean
	local t = now()
	if not canAct(f, t) or t < f.dashReadyAt - CharacterConfig.Input.ServerTolerance then
		return false
	end
	-- The client moves its own character (instant, no network wait); the server only
	-- grants the i-frames and starts the cooldown.
	f.comboIndex = 0
	f.actionToken += 1 -- a dash cancels a scheduled hit
	f.dashReadyAt = t + CharacterConfig.Dash.Cooldown
	f.model:SetAttribute("DashReadyAt", f.dashReadyAt)
	f.iframeEnd = t + CharacterConfig.Dash.IFrames
	f.busyUntil = t + CharacterConfig.Dash.Duration
	-- Keep running speed during the dash itself; Motion overrides movement anyway.
	f.actionWalkSpeed = if sprintHeld[f.player]
		then CharacterConfig.Movement.SprintSpeed
		else CharacterConfig.Movement.WalkSpeed
	return true
end

-- For enemy attacks (M4+): true while this player's dash i-frames are active.
-- Attacks that can't be dodged by dashing (the boss's red paths) simply don't ask.
function PlayerCombatService.isInvulnerable(player: Player): boolean
	local f = fighters[player]
	return f ~= nil and f.alive and now() < f.iframeEnd
end

-- EXPERIMENTAL (ExperimentConfig.PerfectDodge, not final): called by EnemyService when
-- an enemy attack that was in reach got blocked by this player's dash i-frames.
-- Empowers the player's M1s for a few seconds and (optionally) refreshes their dash.
function PlayerCombatService.perfectDodge(player: Player)
	local settings = ExperimentConfig.PerfectDodge
	local f = fighters[player]
	if not settings.Enabled or not f or not f.alive then
		return
	end
	local t = now()
	f.empoweredUntil = t + settings.BuffDuration
	f.model:SetAttribute("EmpoweredUntil", f.empoweredUntil)
	if settings.RefreshDash then
		f.dashReadyAt = t
		f.model:SetAttribute("DashReadyAt", t)
	end
	Net.PerfectDodge:FireClient(player)
	-- A gold glow for the buff's length, seen by everyone. A newer dodge replaces it.
	playCosmetic("empowerGlow", function()
		local old = f.model:FindFirstChild("EmpowerGlow")
		if old then
			old:Destroy()
		end
		local glow = Instance.new("Highlight")
		glow.Name = "EmpowerGlow"
		glow.FillColor = EMPOWER_COLOR
		glow.OutlineColor = EMPOWER_COLOR
		glow.FillTransparency = 0.7
		glow.Parent = f.model
		task.delay(settings.BuffDuration, function()
			if glow.Parent then
				glow:Destroy()
			end
		end)
	end)
end

---------------------------------------------------------------------------------------
-- Registration (one Fighter per life)
---------------------------------------------------------------------------------------

local function unregister(f: Fighter)
	if not f.alive then
		return
	end
	f.alive = false
	f.actionToken += 1
	if fighters[f.player] == f then
		fighters[f.player] = nil
	end
	for _, c in f.connections do
		c:Disconnect()
	end
end

local function onCharacterAdded(player: Player, character: Model)
	local humanoid = character:WaitForChild("Humanoid", 10)
	local root = character:WaitForChild("HumanoidRootPart", 10)
	if not (humanoid and humanoid:IsA("Humanoid") and root and root:IsA("BasePart")) then
		warn(`[PlayerCombatService] {player.Name}'s character has no Humanoid/HumanoidRootPart`)
		return
	end
	if player.Character ~= character then
		return -- respawned again while we waited
	end
	local old = fighters[player]
	if old then
		unregister(old)
	end

	local f: Fighter = {
		player = player,
		model = character,
		humanoid = humanoid,
		root = root,
		alive = true,
		comboIndex = 0,
		lastM1At = 0,
		comboCooldownUntil = 0,
		busyUntil = 0,
		actionWalkSpeed = CharacterConfig.Movement.WalkSpeed,
		actionToken = 0,
		iframeEnd = 0,
		dashReadyAt = 0,
		empoweredUntil = 0,
		connections = {},
	}
	fighters[player] = f

	humanoid.MaxHealth = CharacterConfig.Health.Max
	humanoid.Health = CharacterConfig.Health.Max
	humanoid.UseJumpPower = false
	humanoid.JumpHeight = CharacterConfig.Movement.JumpHeight
	humanoid.WalkSpeed = CharacterConfig.Movement.WalkSpeed
	character:SetAttribute("DashReadyAt", 0)

	table.insert(
		f.connections,
		humanoid.Died:Connect(function()
			unregister(f)
		end)
	)
	table.insert(
		f.connections,
		character.AncestryChanged:Connect(function()
			if not character:IsDescendantOf(Workspace) then
				unregister(f)
			end
		end)
	)
end

---------------------------------------------------------------------------------------
-- Every frame: the ONE place that sets WalkSpeed (two owners = a character that fights
-- its own movement; lesson from combat-game).
---------------------------------------------------------------------------------------

local function update()
	local t = now()
	local movement = CharacterConfig.Movement
	for _, f in fighters do
		if not f.alive then
			continue
		end
		local speed = ActionRules.walkSpeed(
			t,
			f.busyUntil,
			f.actionWalkSpeed,
			sprintHeld[f.player] == true,
			movement.WalkSpeed,
			movement.SprintSpeed
		)
		if f.humanoid.WalkSpeed ~= speed then
			f.humanoid.WalkSpeed = speed
		end
	end
end

---------------------------------------------------------------------------------------
-- Remotes
---------------------------------------------------------------------------------------

-- Common checks for every request: rate limit first (cheapest), then a live fighter.
local function fighterForRequest(player: Player, limiterName: string): Fighter?
	if not RateLimit.allow(limiters[limiterName], player, os.clock()) then
		return nil
	end
	local f = fighters[player]
	if f and f.alive then
		return f
	end
	return nil
end

function PlayerCombatService.init()
	Players.PlayerAdded:Connect(function(player)
		player.CharacterAdded:Connect(function(character)
			onCharacterAdded(player, character)
		end)
	end)
	-- Players already in the game before this ran (common in Studio).
	for _, player in Players:GetPlayers() do
		player.CharacterAdded:Connect(function(character)
			onCharacterAdded(player, character)
		end)
		if player.Character then
			task.spawn(onCharacterAdded, player, player.Character)
		end
	end
	Players.PlayerRemoving:Connect(function(player)
		local f = fighters[player]
		if f then
			unregister(f)
		end
		fighters[player] = nil
		sprintHeld[player] = nil
		for _, limiter in limiters do
			RateLimit.forget(limiter, player)
		end
	end)

	-- No arguments: nothing to validate beyond the rate limit and the fighter's state.
	Net.RequestM1.OnServerEvent:Connect(function(player)
		local f = fighterForRequest(player, "RequestM1")
		if f and not m1(f) then
			Net.ActionRejected:FireClient(player, "M1")
		end
	end)
	Net.RequestDash.OnServerEvent:Connect(function(player)
		local f = fighterForRequest(player, "RequestDash")
		if f and not dash(f) then
			Net.ActionRejected:FireClient(player, "Dash")
		end
	end)
	Net.RequestSprint.OnServerEvent:Connect(function(player, held: unknown)
		-- Remote arguments can be anything an exploiter sends: check the type first.
		if typeof(held) ~= "boolean" then
			return
		end
		-- A release always counts, even past the rate limit: a dropped "stop" would leave
		-- the player stuck sprinting (same rule combat-game used for releasing block).
		-- Setting a boolean costs nothing, so spamming it gains an exploiter nothing.
		if held and not RateLimit.allow(limiters.RequestSprint, player, os.clock()) then
			return
		end
		sprintHeld[player] = held
	end)

	RunService.Heartbeat:Connect(update)
end

return PlayerCombatService
