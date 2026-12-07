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

	EXPERIMENTAL (ExperimentConfig.Block / HeavyAttack, 2026-12-06, not final):
	- Block: hold to take less damage from hits in front of you. EnemyService asks
	  PlayerCombatService.defend() before every hit; a hit in the first moment of a block
	  is a PARRY: no damage, and the attacker's stagger bar fills (DamageService.addStagger).
	- Heavy attack: the client says "started charging" and "let go"; the SERVER times the
	  hold itself (it never trusts a charge amount from the client), then swings a wide hit.
	- A dash cancels both.
]]

local CollectionService = game:GetService("CollectionService")
local PhysicsService = game:GetService("PhysicsService")
local Players = game:GetService("Players")
local ReplicatedStorage = game:GetService("ReplicatedStorage")
local RunService = game:GetService("RunService")
local Workspace = game:GetService("Workspace")

local Shared = ReplicatedStorage:WaitForChild("Shared")
local Animations = require(Shared:WaitForChild("Animations"))
local Motion = require(Shared:WaitForChild("Motion"))
local Net = require(Shared:WaitForChild("Net"))
local Tags = require(Shared:WaitForChild("Tags"))
local ActionRules = require(Shared:WaitForChild("Core"):WaitForChild("ActionRules"))
local Config = Shared:WaitForChild("Config")
local AttackConfig = require(Config:WaitForChild("AttackConfig"))
local CharacterConfig = require(Config:WaitForChild("CharacterConfig"))
local ExperimentConfig = require(Config:WaitForChild("ExperimentConfig"))
local NetConfig = require(Config:WaitForChild("NetConfig"))

local ServerCore = script.Parent:WaitForChild("Core")
local HitRules = require(ServerCore:WaitForChild("HitRules"))
local RateLimit = require(ServerCore:WaitForChild("RateLimit"))
local DamageService = require(script.Parent:WaitForChild("DamageService"))

local EMPOWER_COLOR = Color3.fromRGB(255, 200, 60) -- perfect-dodge buff glow (cosmetic)
-- EXPERIMENTAL block / heavy look (cosmetic).
local CHARGE_GLOW_NAME = "HeavyChargeGlow"
local CHARGE_COLOR = Color3.fromRGB(255, 150, 40)
local CHARGE_TRANSPARENCY = 0.75 -- while charging...
local CHARGE_FULL_TRANSPARENCY = 0.3 -- ...and brighter once fully charged
local PARRY_RING_RADIUS = 6
local ENEMY_PARRY_RING_RADIUS = 4
local BLOCK_RING_RADIUS = 3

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
	-- EXPERIMENTAL block / heavy (ExperimentConfig.Block / HeavyAttack)
	blocking: boolean,
	blockStartedAt: number,
	blockReadyAt: number, -- block can't start again before this (ReblockDelay)
	charging: boolean,
	chargeStartedAt: number,
	heavyReadyAt: number,
	-- Health regen (CharacterConfig.Health): regen waits for a quiet spell after a hit.
	lastHurtAt: number,
	lastHealth: number,

	connections: { RBXScriptConnection },
}

local PlayerCombatService = {}

-- Every part of every player's character is in this collision group, so other systems
-- can choose what passes through players (EnemyService: a charging boss).
PlayerCombatService.COLLISION_GROUP = "DC_Players"

local fighters: { [Player]: Fighter } = {}
-- Sprint on/off per PLAYER (not per life), so holding Shift through a respawn keeps running.
local sprintHeld: { [Player]: boolean } = {}

-- One rate limiter per Request* remote (anti-spam, separate from gameplay cooldowns).
-- EXPERIMENTAL enemy parries: rolls, and when each enemy may parry again.
local parryRandom = Random.new()
local enemyParryReadyAt: { [Model]: number } = {}

local limiters: { [string]: RateLimit.Limiter } = {
	RequestM1 = RateLimit.new(NetConfig.RateLimit.RequestM1),
	RequestDash = RateLimit.new(NetConfig.RateLimit.RequestDash),
	RequestSprint = RateLimit.new(NetConfig.RateLimit.RequestSprint),
	RequestBlock = RateLimit.new(NetConfig.RateLimit.RequestBlock),
	RequestHeavy = RateLimit.new(NetConfig.RateLimit.RequestHeavy),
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

-- The size and shove of one swing. An M1's AttackSpec has these fields (and more), and so
-- does ExperimentConfig.HeavyAttack, so both can be passed straight in.
type HitShape = {
	Reach: number,
	Width: number,
	PushSpeed: number,
	PushDuration: number,
}

-- EXPERIMENTAL (ExperimentConfig.EnemyParry): does this enemy parry the player's punch?
-- If so: no damage to it, a white ring on it, and the player is stunned for a moment.
local function enemyParried(f: Fighter, model: Model): boolean
	local settings = ExperimentConfig.EnemyParry
	if not settings.Enabled then
		return false
	end
	local root = model:FindFirstChild("HumanoidRootPart")
	local enemyType = model:GetAttribute("EnemyType")
	if not (root and root:IsA("BasePart")) or typeof(enemyType) ~= "string" then
		return false -- training dummies have no type: they never parry
	end
	local chance: number? = settings.Chance[enemyType]
	if not chance then
		return false
	end
	local t = now()
	local look = root.CFrame.LookVector
	local toPlayer = f.root.Position - root.Position
	local busyUntil = model:GetAttribute("BusyUntil")
	local busy = DamageService.isStaggered(model) or (typeof(busyUntil) == "number" and t < busyUntil)
	local parried = HitRules.enemyParries(
		chance,
		parryRandom:NextNumber(),
		ActionRules.facingCos(look.X, look.Z, toPlayer.X, toPlayer.Z),
		math.cos(math.rad(settings.FrontAngle)),
		t,
		enemyParryReadyAt[model] or 0,
		busy
	)
	if not parried then
		return false
	end
	if not enemyParryReadyAt[model] then
		-- Forget the enemy when it's removed, so the table doesn't grow forever.
		model.Destroying:Connect(function()
			enemyParryReadyAt[model] = nil
		end)
	end
	enemyParryReadyAt[model] = t + settings.Cooldown
	-- Stunned: can't act, slow walk, combo reset. A dash can't get you out either
	-- (canAct is false until the stun ends): that's the punishment.
	f.busyUntil = t + settings.PlayerStun
	f.actionWalkSpeed = settings.StunWalkSpeed
	f.comboIndex = 0
	f.actionToken += 1
	Net.GotParried:FireClient(f.player, settings.PlayerStun)
	Net.AreaRing:FireAllClients(root.Position, ENEMY_PARRY_RING_RADIUS, "Parry")
	playCosmetic("parriedFlinch", function()
		-- Played by the server on a player's character, so everyone sees the recoil.
		Animations.playReaction(f.model, "Flinch")
	end)
	return true
end

-- Hits every enemy in the swing's box for `baseDamage`. `staggerMultiplier` scales how
-- much stagger it builds (the heavy attack's job). `parryable` = enemies may parry it
-- (EXPERIMENTAL; punches yes, the heavy no).
local function performHit(
	f: Fighter,
	shape: HitShape,
	baseDamage: number,
	heavy: boolean,
	staggerMultiplier: number,
	parryable: boolean
)
	local empowered = isEmpowered(f)
	local dodge = ExperimentConfig.PerfectDodge
	local damage = if empowered then baseDamage * dodge.DamageMultiplier else baseDamage
	for model in queryHitbox(f, shape.Reach, shape.Width) do
		if parryable and enemyParried(f, model) then
			continue
		end
		-- DamageService also plays the flinch, damage numbers, stagger and hit-stop.
		DamageService.hitEnemy(model, damage, "Player", {
			attacker = f.player,
			heavy = heavy,
			empowered = empowered,
			staggerMultiplier = staggerMultiplier * (if empowered then dodge.StaggerMultiplier else 1),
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
				Motion.push(root, flat.Unit * shape.PushSpeed, shape.PushDuration)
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

-- EXPERIMENT wave arena: there you fight with the rifle (GunService), so punches, the
-- block and the heavy are off. Dash and sprint still work.
local function meleeAllowed(f: Fighter): boolean
	return f.player:GetAttribute(Tags.InArena) ~= true
end

local function m1(f: Fighter): boolean
	local t = now()
	if f.blocking or f.charging or not meleeAllowed(f) then
		return false -- let go of block / the heavy first (or: no melee in the arena)
	end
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
			performHit(f, spec, spec.Damage, index == #combo, 1, true) -- the combo ender is a "heavy" hit
		end
	end)
	return true
end

---------------------------------------------------------------------------------------
-- EXPERIMENTAL block / parry and heavy attack (ExperimentConfig, not final)
---------------------------------------------------------------------------------------

local function removeChargeGlow(f: Fighter)
	playCosmetic("chargeGlowOff", function()
		local glow = f.model:FindFirstChild(CHARGE_GLOW_NAME)
		if glow then
			glow:Destroy()
		end
	end)
end

local function startBlock(f: Fighter): boolean
	local t = now()
	if not ExperimentConfig.Block.Enabled or f.charging or not meleeAllowed(f) then
		return false
	end
	if f.blocking then
		return true -- already blocking: nothing to do
	end
	if not f.alive or t < f.blockReadyAt - CharacterConfig.Input.ServerTolerance then
		return false
	end
	-- Block may interrupt a punch or a heavy swing (it cancels that hit). Otherwise a block
	-- pressed during a punch's recovery would be ignored, and parries would feel eaten.
	f.blocking = true
	f.blockStartedAt = t
	f.comboIndex = 0
	f.actionToken += 1
	f.busyUntil = t
	return true
end

local function stopBlock(f: Fighter)
	if not f.blocking then
		return
	end
	f.blocking = false
	f.blockReadyAt = now() + ExperimentConfig.Block.ReblockDelay
end

local function startCharge(f: Fighter): boolean
	local t = now()
	local settings = ExperimentConfig.HeavyAttack
	if not settings.Enabled or f.blocking or f.charging or not meleeAllowed(f) then
		return false
	end
	local tolerance = CharacterConfig.Input.ServerTolerance
	if not canAct(f, t) or t < f.heavyReadyAt - tolerance or t < f.comboCooldownUntil - tolerance then
		return false
	end
	f.charging = true
	f.chargeStartedAt = t
	f.comboIndex = 0
	f.actionToken += 1
	local token = f.actionToken
	-- An orange glow everyone sees while you wind up; brighter once fully charged.
	playCosmetic("chargeGlow", function()
		local old = f.model:FindFirstChild(CHARGE_GLOW_NAME)
		if old then
			old:Destroy()
		end
		local glow = Instance.new("Highlight")
		glow.Name = CHARGE_GLOW_NAME
		glow.FillColor = CHARGE_COLOR
		glow.OutlineColor = CHARGE_COLOR
		glow.FillTransparency = CHARGE_TRANSPARENCY
		glow.Parent = f.model
		task.delay(settings.MaxCharge, function()
			if f.charging and f.actionToken == token and glow.Parent then
				glow.FillTransparency = CHARGE_FULL_TRANSPARENCY
			end
		end)
	end)
	return true
end

-- Let go of the heavy: the server works out the charge from ITS OWN clock, then swings.
local function releaseCharge(f: Fighter)
	if not f.charging then
		return
	end
	local settings = ExperimentConfig.HeavyAttack
	local t = now()
	f.charging = false
	removeChargeGlow(f)
	local charge = ActionRules.heavyCharge(f.chargeStartedAt, t, settings.MaxCharge)
	local damage = ActionRules.heavyDamage(settings.MinDamage, settings.MaxDamage, charge)
	f.busyUntil = t + settings.Recovery
	f.actionWalkSpeed = settings.ChargeWalkSpeed
	f.heavyReadyAt = t + settings.Cooldown
	f.model:SetAttribute("HeavyReadyAt", f.heavyReadyAt)

	f.actionToken += 1
	local token = f.actionToken
	task.delay(settings.Startup, function()
		if not (isCurrent(f) and f.actionToken == token) then
			return -- died or dashed during the swing
		end
		performHit(f, settings, damage, true, settings.StaggerMultiplier, false) -- can't be parried
		-- A ring on the ground where the sweep landed, seen by everyone.
		local look = f.root.CFrame.LookVector
		local centre = f.root.Position + Vector3.new(look.X, 0, look.Z) * (settings.Reach / 2)
		Net.AreaRing:FireAllClients(centre, settings.Width / 2, "Heavy")
	end)
end

-- Dropped without swinging (a dash, or dying).
local function cancelCharge(f: Fighter)
	if f.charging then
		f.charging = false
		removeChargeGlow(f)
	end
end

local function dash(f: Fighter): boolean
	local t = now()
	if not canAct(f, t) or t < f.dashReadyAt - CharacterConfig.Input.ServerTolerance then
		return false
	end
	-- A dash breaks a block and drops a charging heavy.
	stopBlock(f)
	cancelCharge(f)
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

-- EXPERIMENTAL (ExperimentConfig.Block, not final): EnemyService calls this before an
-- enemy hit (one the boss's red attacks skip, like i-frames) lands on `player`.
-- `origin` = where the hit comes from (the attacker, or a blast's centre); `attacker` =
-- the enemy to stagger on a parry, if any. Returns the damage that gets through:
-- the full amount (not blocking, or hit from behind), a fraction (blocked) or 0 (parried).
function PlayerCombatService.defend(player: Player, amount: number, origin: Vector3, attacker: Model?): number
	local settings = ExperimentConfig.Block
	local f = fighters[player]
	if not settings.Enabled or not f or not f.alive or not f.blocking then
		return amount
	end
	local look = f.root.CFrame.LookVector
	local to = origin - f.root.Position
	local facing = ActionRules.facingCos(look.X, look.Z, to.X, to.Z)
	local result = ActionRules.guard(
		true,
		f.blockStartedAt,
		now(),
		settings.ParryWindow,
		facing,
		math.cos(math.rad(settings.FrontAngle))
	)
	if result == "None" then
		return amount
	end
	local position = f.root.Position
	if result == "Parry" then
		if attacker then
			local root = attacker:FindFirstChild("HumanoidRootPart")
			if root and root:IsA("BasePart") then
				local gap = root.Position - position
				if Vector3.new(gap.X, 0, gap.Z).Magnitude <= settings.ParryReach then
					DamageService.addStagger(attacker, settings.ParryStagger, player)
				end
			end
		end
		Net.Parried:FireClient(player)
		Net.AreaRing:FireAllClients(position, PARRY_RING_RADIUS, "Parry")
		return 0
	end
	Net.AreaRing:FireAllClients(position, BLOCK_RING_RADIUS, "Block")
	return amount * settings.DamageTaken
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
	f.blocking = false
	cancelCharge(f)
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
		blocking = false,
		blockStartedAt = 0,
		blockReadyAt = 0,
		charging = false,
		chargeStartedAt = 0,
		heavyReadyAt = 0,
		lastHurtAt = 0,
		lastHealth = CharacterConfig.Health.Max,
		connections = {},
	}
	fighters[player] = f

	-- Roblox puts a Script called "Health" into every character: its built-in regen
	-- (1% of max health per second). It's removed so ours (update, below) is the only
	-- one. Checked now and for anything added later, in case it arrives after us.
	local function removeDefaultRegen(child: Instance)
		if child.Name == "Health" and child:IsA("Script") then
			child:Destroy()
		end
	end
	for _, child in character:GetChildren() do
		removeDefaultRegen(child)
	end
	table.insert(f.connections, character.ChildAdded:Connect(removeDefaultRegen))

	humanoid.MaxHealth = CharacterConfig.Health.Max
	humanoid.Health = CharacterConfig.Health.Max
	humanoid.UseJumpPower = false
	humanoid.JumpHeight = CharacterConfig.Movement.JumpHeight
	humanoid.WalkSpeed = CharacterConfig.Movement.WalkSpeed
	character:SetAttribute("DashReadyAt", 0)
	character:SetAttribute("HeavyReadyAt", 0)
	-- Into the players' collision group: the parts there now and any added later
	-- (accessories load in a moment after the character appears).
	local function group(part: Instance)
		if part:IsA("BasePart") then
			part.CollisionGroup = PlayerCombatService.COLLISION_GROUP
		end
	end
	for _, part in character:GetDescendants() do
		group(part)
	end
	table.insert(f.connections, character.DescendantAdded:Connect(group))

	table.insert(
		f.connections,
		humanoid.Died:Connect(function()
			unregister(f)
		end)
	)
	-- Any drop in health counts as a hit and restarts the regen delay.
	table.insert(
		f.connections,
		humanoid.HealthChanged:Connect(function(health: number)
			if health < f.lastHealth then
				f.lastHurtAt = now()
			end
			f.lastHealth = health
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

local function update(dt: number)
	local t = now()
	local movement = CharacterConfig.Movement
	local heavy = ExperimentConfig.HeavyAttack
	local regen = CharacterConfig.Health
	for _, f in fighters do
		if not f.alive then
			continue
		end
		-- Slow regen, only after RegenDelay seconds without being hurt.
		local humanoid = f.humanoid
		if humanoid.Health > 0 and humanoid.Health < humanoid.MaxHealth and t - f.lastHurtAt >= regen.RegenDelay then
			humanoid.Health = math.min(humanoid.Health + regen.RegenPerSecond * dt, humanoid.MaxHealth)
		end
		-- Held the heavy too long: it swings on its own (so nobody walks around charged).
		if f.charging and t - f.chargeStartedAt >= heavy.MaxHold then
			releaseCharge(f)
		end
		local speed = if f.blocking
			then ExperimentConfig.Block.WalkSpeed
			elseif f.charging then heavy.ChargeWalkSpeed
			else ActionRules.walkSpeed(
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
	if not PhysicsService:IsCollisionGroupRegistered(PlayerCombatService.COLLISION_GROUP) then
		PhysicsService:RegisterCollisionGroup(PlayerCombatService.COLLISION_GROUP)
	end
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

	-- EXPERIMENTAL block / heavy. Same rule as sprint: only a PRESS is rate-limited; a
	-- release always counts, or a dropped "let go" would leave you stuck blocking.
	Net.RequestBlock.OnServerEvent:Connect(function(player, held: unknown)
		if typeof(held) ~= "boolean" then
			return
		end
		if not held then
			local f = fighters[player]
			if f then
				stopBlock(f)
			end
			return
		end
		local f = fighterForRequest(player, "RequestBlock")
		if f and not startBlock(f) then
			Net.ActionRejected:FireClient(player, "Block")
		end
	end)
	Net.RequestHeavy.OnServerEvent:Connect(function(player, held: unknown)
		if typeof(held) ~= "boolean" then
			return
		end
		if not held then
			-- Letting go can only swing a heavy the server itself saw start charging.
			local f = fighters[player]
			if f and f.alive then
				releaseCharge(f)
			end
			return
		end
		local f = fighterForRequest(player, "RequestHeavy")
		if f and not startCharge(f) then
			Net.ActionRejected:FireClient(player, "Heavy")
		end
	end)

	RunService.Heartbeat:Connect(update)
end

return PlayerCombatService
