--!strict
--[[
	EnemyService (server): spawns stage enemies and runs their AI: picking a target,
	walking, and their telegraphed attacks (hit, shot, dash, shout).

	Who asks for enemies: StageService, one "group" per room (spawnGroup / aliveCount /
	clearAll). EnemyService doesn't know about rooms or doors; it only counts enemies per
	group name, so the boss in M5 can reuse it.

	Enemies are R15 rigs (same as the training dummies) tinted per type and tagged
	Tags.Enemy, so player hits, pet targeting and lock-on all work on them unchanged.
	The server owns their physics (network owner = server), so no client can move them.

	The AI, every ThinkInterval seconds per enemy:
	  1. Target = the closest living player OR pet within AggroRange.
	  2. Core/EnemyRules.decide() picks an Action from the facts.
	  3. This file does it. Attacks are two-step: a WIND-UP (the enemy stops and glows)
	     and then the hit, checked again at that moment, so stepping out of reach or
	     dashing through it (i-frames) during the glow dodges it.
	While winding up the enemy is "busy" and doesn't think.

	Animations: the rig comes with Roblox's default Animate script, but it's a LocalScript,
	and LocalScripts never run on a server-made NPC, so enemies used to slide around. This
	service plays Roblox's default walk and idle itself instead (switching on the enemy's
	real speed every frame), plus the player's Dash_Front clip when a Brute dashes.
	Animations played by the server on a part it owns replicate to every client.

	The boss (M5, EnemyConfig.Enemies.Warden, an EnemyDef with a Boss spec) runs on the same
	machinery with its own decisions (Core/BossRules): a white-glow punch like everyone
	else, plus a Slam and a Charge shown as a GLOWING RED SHAPE ON THE GROUND that dash
	i-frames don't protect from (design decision: walk out of the red). Below half health
	it enrages (faster) and calls Brutes into its own group, so the room only counts as
	cleared once the adds are dead too. The rig is scaled up with Model:ScaleTo.

	EXPERIMENTAL (ExperimentConfig, not final): enemies get a stagger bar (DamageService
	fills it; a staggered enemy kneels and this service stops its AI), some spawn as
	elites (Shielded / Swift / Volatile), and an attack blocked by a player's dash
	i-frames counts as a perfect dodge (PlayerCombatService.perfectDodge).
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
local AnimationConfig = require(Shared:WaitForChild("Config"):WaitForChild("AnimationConfig"))
local EnemyConfig = require(Shared:WaitForChild("Config"):WaitForChild("EnemyConfig"))
local ExperimentConfig = require(Shared:WaitForChild("Config"):WaitForChild("ExperimentConfig"))

local Core = script.Parent:WaitForChild("Core")
local BossRules = require(Core:WaitForChild("BossRules"))
local EnemyRules = require(Core:WaitForChild("EnemyRules"))
local PetService = require(script.Parent:WaitForChild("PetService"))
local PlayerCombatService = require(script.Parent:WaitForChild("PlayerCombatService"))

-- Non-gameplay constants.
local ENEMIES_FOLDER_NAME = "Enemies" -- Workspace folder holding every spawned enemy
local SPAWN_SPREAD = 2 -- studs of random offset, so two enemies on one marker don't overlap
local SPAWN_HEIGHT = 3 -- studs above the spawn marker (the rig's root sits ~3 above its feet)
local RETREAT_STEP = 10 -- studs: how far a "Retreat" walks away per think
-- Wind-up glow colours (cosmetic): white = attack, orange = dash, yellow = shout.
local TELEGRAPH_COLORS = {
	Attack = Color3.fromRGB(255, 255, 255),
	Dash = Color3.fromRGB(255, 140, 0),
	Shout = Color3.fromRGB(255, 220, 60),
	Blast = Color3.fromRGB(255, 50, 30), -- a Volatile elite's fuse (EXPERIMENTAL)
}
local RANGED_HIT_SOUND = "" -- no bolt sound yet: sparks only
-- Boss red paths on the ground (cosmetic look; their sizes are gameplay, in EnemyConfig).
local RED_PATH_COLOR = Color3.fromRGB(255, 40, 30)
local RED_PATH_TRANSPARENCY = 0.15 -- playtest: 0.35 was hard to see on the dark arena floor
local RED_PATH_THICKNESS = 0.3
local GROUND_RAY_LENGTH = 80 -- studs down from the boss to find the floor
local ENRAGE_LIGHT_COLOR = Color3.fromRGB(255, 60, 40)
-- Collision group the boss is in while charging: it doesn't collide with players, so it
-- runs the WHOLE red strip instead of stopping at (or shoving) whoever it just hit.
local CHARGING_GROUP = "DC_BossCharging"
local ENRAGE_LIGHT_RANGE = 24
local ENRAGE_MESSAGE = "%s is enraged! It calls for help!"
local TELEGRAPH_NAME = "Telegraph" -- the wind-up glow's Highlight
local ENEMY_STRIKE_ANIM = "Enemy_Strike" -- every enemy's normal attack (hand-keyed, Studio-only)
-- EXPERIMENTAL elites: a coloured light in the chest marks the variant (cosmetic).
local ELITE_COLORS: { [string]: Color3 } = {
	Shielded = Color3.fromRGB(90, 170, 255),
	Swift = Color3.fromRGB(90, 255, 160),
	Volatile = Color3.fromRGB(255, 80, 40),
}
local ELITE_LIGHT_RANGE = 10
local ELITE_LIGHT_BRIGHTNESS = 3
-- Walk/idle switching (cosmetic tuning).
local MOVING_SPEED = 0.5 -- studs/s: faster than this counts as walking
-- Speed the default walk clip is authored for: playing it at speed/this keeps the feet
-- from skating (Roblox's own Animate script scales its walk the same way).
local WALK_CLIP_SPEED = 16
local LOCOMOTION_FADE = 0.2 -- seconds to blend between walk and idle
type EnemyDef = EnemyConfig.EnemyDef
type BossSpec = EnemyConfig.BossSpec

-- One spawned enemy.
type Enemy = {
	def: EnemyDef,
	model: Model,
	humanoid: Humanoid,
	root: BasePart,
	group: string,
	alive: boolean,
	busyUntil: number, -- winding up / dashing: no thinking until then
	nextThinkAt: number,
	attackReadyAt: number,
	dashReadyAt: number,
	shoutReadyAt: number,
	-- Boss only (unused otherwise):
	slamReadyAt: number,
	chargeReadyAt: number,
	summonReadyAt: number,
	enraged: boolean, -- phase 2
	partySize: number, -- for the health of the adds it summons
	token: number, -- bumped on death, so a scheduled hit from a dead enemy never lands
	-- Cosmetic: looping walk/idle clips and which one is on. Nil if they failed to load.
	walkTrack: AnimationTrack?,
	idleTrack: AnimationTrack?,
	moving: boolean,
	-- EXPERIMENTAL (ExperimentConfig):
	staggered: boolean, -- kneeling right now
	elite: string?, -- "Shielded" | "Swift" | "Volatile", nil = normal
}

-- Something an enemy can attack: a player's character or a pet.
type Target = {
	model: Model,
	root: BasePart,
	humanoid: Humanoid?, -- players only
	player: Player?, -- players only
}

local EnemyService = {}

local enemies: { [Model]: Enemy } = {}
-- Enemies asked for but still being built (building a rig yields), per group. Counted
-- as alive, or a room would look "cleared" for the moment before its enemies appear.
local pending: { [string]: number } = {}
-- Bumped by clearAll(), so an enemy that finishes building after a clear is thrown away.
local generation = 0
-- Enemies killed since the last clearAll() (one run): the results screen's
-- "Enemies defeated" number. Boss adds count too.
local defeated = 0
local folder: Folder
local random = Random.new()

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

local function flat(v: Vector3): Vector3
	return Vector3.new(v.X, 0, v.Z)
end

local function flatDistance(a: Vector3, b: Vector3): number
	return flat(a - b).Magnitude
end

local function isCurrent(enemy: Enemy, token: number): boolean
	return enemy.alive and enemy.token == token
end

---------------------------------------------------------------------------------------
-- Targets
---------------------------------------------------------------------------------------

-- True while the target can still be hit (alive, in the world).
local function targetAlive(target: Target): boolean
	if not target.model:IsDescendantOf(Workspace) then
		return false
	end
	local humanoid = target.humanoid
	if humanoid then
		return humanoid.Health > 0
	end
	return (target.model:GetAttribute("Health") :: number? or 0) > 0
end

-- The closest living player character or pet within `range` (flat) of `position`.
local function closestTarget(position: Vector3, range: number): Target?
	local best: Target? = nil
	local bestDistance = range
	for _, player in Players:GetPlayers() do
		local character = player.Character
		if not character then
			continue
		end
		local humanoid = character:FindFirstChildOfClass("Humanoid")
		local root = character:FindFirstChild("HumanoidRootPart")
		if humanoid and humanoid.Health > 0 and root and root:IsA("BasePart") then
			local distance = flatDistance(root.Position, position)
			if distance <= bestDistance then
				best = { model = character, root = root, humanoid = humanoid, player = player }
				bestDistance = distance
			end
		end
	end
	for _, pet in CollectionService:GetTagged(Tags.Pet) do
		if not (pet:IsA("Model") and pet:IsDescendantOf(Workspace)) then
			continue
		end
		local root = pet.PrimaryPart
		if root and (pet:GetAttribute("Health") :: number? or 0) > 0 then
			local distance = flatDistance(root.Position, position)
			if distance <= bestDistance then
				best = { model = pet, root = root, humanoid = nil, player = nil }
				bestDistance = distance
			end
		end
	end
	return best
end

-- Every living pet within `radius` (flat) of `position`.
local function petsWithin(position: Vector3, radius: number): { Model }
	local found = {}
	for _, pet in CollectionService:GetTagged(Tags.Pet) do
		if pet:IsA("Model") and pet:IsDescendantOf(Workspace) and pet.PrimaryPart then
			if flatDistance(pet.PrimaryPart.Position, position) <= radius then
				table.insert(found, pet)
			end
		end
	end
	return found
end

-- Deals damage to a target. Returns true if it landed. Player hits respect dash i-frames
-- and (EXPERIMENTAL) blocking, except the boss's red paths (`dodgeable` = false; design
-- decision: walk out of the red). `origin` = where the hit comes from, so a block only
-- works facing it; `attacker` = the enemy a parry staggers (nil for a blast).
local function hurt(target: Target, amount: number, dodgeable: boolean?, origin: Vector3?, attacker: Model?): boolean
	local humanoid = target.humanoid
	if humanoid then
		local player = target.player
		if dodgeable ~= false and player and PlayerCombatService.isInvulnerable(player) then
			-- Dodged THROUGH an attack that was in reach (callers only call hurt() when the
			-- target is in reach): a perfect dodge. EXPERIMENTAL, see ExperimentConfig.
			PlayerCombatService.perfectDodge(player)
			return false
		end
		if humanoid.Health <= 0 then
			return false
		end
		local damage = amount
		if dodgeable ~= false and player and origin then
			damage = PlayerCombatService.defend(player, amount, origin, attacker)
			if damage <= 0 then
				return false -- parried
			end
		end
		humanoid:TakeDamage(damage)
		return true
	end
	PetService.damage(target.model, amount)
	return true
end

---------------------------------------------------------------------------------------
-- Moving and looking
---------------------------------------------------------------------------------------

local function stop(enemy: Enemy)
	-- MoveTo its own position = stand still (Humanoids keep walking to the last goal).
	enemy.humanoid:MoveTo(enemy.root.Position)
end

local function face(enemy: Enemy, position: Vector3)
	local look = flat(position - enemy.root.Position)
	if look.Magnitude > 1e-3 then
		local from = enemy.root.Position
		enemy.root.CFrame = CFrame.lookAt(from, from + look)
	end
end

local function telegraph(enemy: Enemy, kind: "Attack" | "Dash" | "Shout" | "Blast", seconds: number)
	playCosmetic("enemyTelegraph", function()
		local glow = Instance.new("Highlight")
		glow.Name = TELEGRAPH_NAME
		glow.FillColor = TELEGRAPH_COLORS[kind]
		glow.OutlineColor = TELEGRAPH_COLORS[kind]
		glow.FillTransparency = 0.4
		glow.Parent = enemy.model
		task.delay(seconds, function()
			glow:Destroy()
		end)
	end)
end

-- EXPERIMENTAL (ExperimentConfig.ParryFlash): a normal attack's tell. A faint glow for
-- the wind-up, then a bright FLASH `Lead` seconds before the hit (your parry cue), and
-- the Enemy_Strike clip timed so its smash lands with the damage.
local function attackTell(enemy: Enemy, windup: number)
	local settings = ExperimentConfig.ParryFlash
	if not settings.Enabled then
		telegraph(enemy, "Attack", windup)
	else
		local token = enemy.token
		playCosmetic("enemyAttackTell", function()
			local color = TELEGRAPH_COLORS.Attack
			local glow = Instance.new("Highlight")
			glow.Name = TELEGRAPH_NAME
			glow.FillColor = color
			glow.OutlineColor = color
			glow.FillTransparency = settings.DimTransparency
			glow.OutlineTransparency = settings.DimTransparency
			glow.Parent = enemy.model
			task.delay(math.max(windup - settings.Lead, 0), function()
				-- Not if it was staggered meanwhile (that removes the glow and bumps the token).
				if glow.Parent and enemy.token == token then
					glow.FillTransparency = 0
					glow.OutlineTransparency = 0
					task.wait(settings.Duration)
				end
				glow:Destroy()
			end)
		end)
	end
	playCosmetic("enemyStrikeAnim", function()
		Animations.play(enemy.model, ENEMY_STRIKE_ANIM, { hitTime = windup })
	end)
end

local function hitEffect(enemy: Enemy, target: Target, sound: string)
	-- Sparks between the two, like a player's punch.
	local toward = flat(target.root.Position - enemy.root.Position)
	local contact = if toward.Magnitude > 1e-3 then target.root.Position - toward.Unit * 1.2 else target.root.Position
	Net.HitEffect:FireAllClients(contact, sound)
end

---------------------------------------------------------------------------------------
-- Actions (each starts a wind-up; the result is checked when it ends)
---------------------------------------------------------------------------------------

local function startAttack(enemy: Enemy, target: Target, t: number)
	local def = enemy.def
	enemy.busyUntil = t + def.AttackWindup
	enemy.model:SetAttribute("BusyUntil", enemy.busyUntil) -- EXPERIMENTAL enemy parry reads it
	enemy.attackReadyAt = t + def.AttackWindup + def.AttackCooldown
	stop(enemy)
	face(enemy, target.root.Position)
	attackTell(enemy, def.AttackWindup)

	local token = enemy.token
	task.delay(def.AttackWindup, function()
		if not isCurrent(enemy, token) or not targetAlive(target) then
			return
		end
		local distance = flatDistance(target.root.Position, enemy.root.Position)
		if def.Kind == "Ranged" then
			-- The bolt always flies (so you see the shot you dodged); damage only in reach.
			Net.EnemyShot:FireAllClients(enemy.root.Position, target.root.Position)
			local inReach = distance <= def.AttackRange * EnemyConfig.RangedReachFactor
			if inReach and hurt(target, def.Damage, nil, enemy.root.Position, enemy.model) then
				Net.HitEffect:FireAllClients(target.root.Position, RANGED_HIT_SOUND)
			end
		elseif
			distance <= def.AttackRange + EnemyConfig.MeleeReachSlack
			and hurt(target, def.Damage, nil, enemy.root.Position, enemy.model)
		then
			hitEffect(enemy, target, EnemyConfig.HitSound)
		end
	end)
end

local function startDash(enemy: Enemy, target: Target, t: number)
	local dash = enemy.def.Dash
	if not dash then
		return
	end
	enemy.busyUntil = t + dash.Windup + dash.Duration
	enemy.model:SetAttribute("BusyUntil", enemy.busyUntil) -- EXPERIMENTAL enemy parry reads it
	enemy.dashReadyAt = t + dash.Windup + dash.Duration + dash.Cooldown
	stop(enemy)
	face(enemy, target.root.Position)
	telegraph(enemy, "Dash", dash.Windup)

	local token = enemy.token
	task.delay(dash.Windup, function()
		if not isCurrent(enemy, token) or not targetAlive(target) then
			return
		end
		-- Aimed where the target is NOW (end of the glow), not where it was: moving
		-- sideways during the glow is how you make it miss.
		local direction = flat(target.root.Position - enemy.root.Position)
		if direction.Magnitude < 1e-3 then
			return
		end
		face(enemy, target.root.Position)
		-- Stops early only for a PLAYER right ahead (that's who it's dashing at). Other
		-- enemies don't count: found in playtest (2026-12-06), a Brute's 21-stud dash ended
		-- after 4.7 studs because its allies stood next to it.
		Motion.push(
			enemy.root,
			direction.Unit * dash.Speed,
			dash.Duration,
			{ exclude = folder :: Instance, distance = EnemyConfig.DashStopDistance }
		)
		-- The same forward-dash clip players use, stretched to the dash's length, so a dash
		-- reads as a dash and not a teleport.
		playCosmetic("enemyDashAnim", function()
			Animations.play(enemy.model, AnimationConfig.Dash.Front, { duration = dash.Duration })
		end)
		task.delay(dash.Duration, function()
			if not isCurrent(enemy, token) or not targetAlive(target) then
				return
			end
			local distance = flatDistance(target.root.Position, enemy.root.Position)
			local inReach = distance <= enemy.def.AttackRange + EnemyConfig.MeleeReachSlack
			if inReach and hurt(target, dash.Damage, nil, enemy.root.Position, enemy.model) then
				hitEffect(enemy, target, EnemyConfig.HitSound)
			end
		end)
	end)
end

local function startShout(enemy: Enemy, t: number)
	local shout = enemy.def.Shout
	if not shout then
		return
	end
	enemy.busyUntil = t + shout.Windup
	enemy.model:SetAttribute("BusyUntil", enemy.busyUntil) -- EXPERIMENTAL enemy parry reads it
	enemy.shoutReadyAt = t + shout.Windup + shout.Cooldown
	stop(enemy)
	telegraph(enemy, "Shout", shout.Windup)

	local token = enemy.token
	task.delay(shout.Windup, function()
		if not isCurrent(enemy, token) then
			return
		end
		-- Pets inside the radius when the shout LANDS (pull your pets out during the glow).
		for _, pet in petsWithin(enemy.root.Position, shout.Radius) do
			PetService.stun(pet, shout.StunDuration)
		end
		Net.AreaRing:FireAllClients(enemy.root.Position, shout.Radius, "Shout")
	end)
end

---------------------------------------------------------------------------------------
-- The boss (M5)
---------------------------------------------------------------------------------------

-- Forward declarations: defined further down (spawning), used by the boss's Summon.
local targetsWithin: (position: Vector3, radius: number) -> { Target }
local spawnAt: (group: string, typeIds: { string }, positions: { Vector3 }, partySize: number) -> ()

-- Height of the floor under `position` (so red shapes lie ON the ground, whatever the
-- boss's size). Ignores enemies, characters and pets.
local function groundY(position: Vector3): number
	local ignore: { Instance } = { folder }
	for _, player in Players:GetPlayers() do
		if player.Character then
			table.insert(ignore, player.Character)
		end
	end
	local pets = Workspace:FindFirstChild("Pets")
	if pets then
		table.insert(ignore, pets)
	end
	local params = RaycastParams.new()
	params.FilterType = Enum.RaycastFilterType.Exclude
	params.FilterDescendantsInstances = ignore
	local hit = Workspace:Raycast(position, Vector3.new(0, -GROUND_RAY_LENGTH, 0), params)
	return if hit then hit.Position.Y else position.Y - 3
end

-- A glowing red shape on the ground for `seconds` (the boss's wind-up). Made by the
-- server, so every client sees the same thing at the same time with no remote needed.
-- "Disc" = a circle of diameter size.X; "Strip" = size.X wide, size.Z long.
local function redMarker(shape: "Disc" | "Strip", cframe: CFrame, size: Vector3, seconds: number)
	playCosmetic("bossRedPath", function()
		local part = Instance.new("Part")
		part.Name = "RedPath"
		part.Anchored = true
		part.CanCollide = false
		part.CanQuery = false
		part.CanTouch = false
		part.CastShadow = false
		part.Material = Enum.Material.Neon
		part.Color = RED_PATH_COLOR
		part.Transparency = RED_PATH_TRANSPARENCY
		if shape == "Disc" then
			-- A cylinder's round faces point along its X axis: turn it to lie flat.
			part.Shape = Enum.PartType.Cylinder
			part.Size = Vector3.new(RED_PATH_THICKNESS, size.X, size.X)
			part.CFrame = cframe * CFrame.Angles(0, 0, math.rad(90))
		else
			part.Size = Vector3.new(size.X, RED_PATH_THICKNESS, size.Z)
			part.CFrame = cframe
		end
		part.Parent = folder
		task.delay(seconds, part.Destroy, part)
	end)
end

-- Phase 2 copy of the boss's def: faster walk, shorter wind-ups and cooldowns.
-- (A copy, so the shared EnemyConfig table is never changed.)
local function enragedDef(def: EnemyDef, boss: BossSpec): EnemyDef
	local copy = table.clone(def)
	copy.WalkSpeed = def.WalkSpeed * boss.EnragedWalkSpeed
	copy.AttackWindup = def.AttackWindup * boss.EnragedWindup
	copy.AttackCooldown = def.AttackCooldown * boss.EnragedCooldown
	local fast = table.clone(boss)
	local slam, charge, summon = table.clone(boss.Slam), table.clone(boss.Charge), table.clone(boss.Summon)
	slam.Windup *= boss.EnragedWindup
	slam.Cooldown *= boss.EnragedCooldown
	charge.Windup *= boss.EnragedWindup
	charge.Cooldown *= boss.EnragedCooldown
	summon.Windup *= boss.EnragedWindup
	fast.Slam, fast.Charge, fast.Summon = slam, charge, summon
	copy.Boss = fast
	return copy
end

local function enrage(enemy: Enemy, boss: BossSpec, t: number)
	enemy.enraged = true
	enemy.def = enragedDef(enemy.def, boss)
	enemy.humanoid.WalkSpeed = enemy.def.WalkSpeed
	enemy.summonReadyAt = t -- calls its first adds right away
	enemy.model:SetAttribute("Enraged", true)
	Net.Notify:FireAllClients(string.format(ENRAGE_MESSAGE, enemy.def.DisplayName))
	playCosmetic("bossEnrage", function()
		local light = Instance.new("PointLight")
		light.Color = ENRAGE_LIGHT_COLOR
		light.Range = ENRAGE_LIGHT_RANGE
		light.Brightness = ELITE_LIGHT_BRIGHTNESS
		light.Parent = enemy.root
	end)
end

local function startSlam(enemy: Enemy, boss: BossSpec, t: number)
	local slam = boss.Slam
	enemy.busyUntil = t + slam.Windup
	enemy.model:SetAttribute("BusyUntil", enemy.busyUntil) -- EXPERIMENTAL enemy parry reads it
	enemy.slamReadyAt = t + slam.Windup + slam.Cooldown
	stop(enemy)
	local center = enemy.root.Position
	local floor = Vector3.new(center.X, groundY(center), center.Z)
	telegraph(enemy, "Blast", slam.Windup)
	redMarker("Disc", CFrame.new(floor), Vector3.new(slam.Radius * 2, 0, slam.Radius * 2), slam.Windup)

	local token = enemy.token
	task.delay(slam.Windup, function()
		if not isCurrent(enemy, token) then
			return
		end
		for _, target in targetsWithin(center, slam.Radius) do
			hurt(target, slam.Damage, false) -- red: i-frames don't help
		end
		Net.AreaRing:FireAllClients(floor, slam.Radius, "Blast")
		Net.HitEffect:FireAllClients(floor, EnemyConfig.HitSound)
	end)
end

local function startCharge(enemy: Enemy, boss: BossSpec, target: Target, t: number)
	local charge = boss.Charge
	local start = enemy.root.Position
	local direction = flat(target.root.Position - start)
	if direction.Magnitude < 1e-3 then
		return
	end
	direction = direction.Unit
	local runTime = charge.Length / charge.Speed
	enemy.busyUntil = t + charge.Windup + runTime
	enemy.model:SetAttribute("BusyUntil", enemy.busyUntil) -- EXPERIMENTAL enemy parry reads it
	enemy.chargeReadyAt = t + charge.Windup + runTime + charge.Cooldown
	stop(enemy)
	face(enemy, target.root.Position)
	-- The strip is fixed when the glow starts: that's what makes it dodgeable by walking.
	local middle = start + direction * (charge.Length / 2)
	local floorMiddle = Vector3.new(middle.X, groundY(start), middle.Z)
	telegraph(enemy, "Blast", charge.Windup)
	redMarker(
		"Strip",
		CFrame.lookAt(floorMiddle, floorMiddle + direction),
		Vector3.new(charge.Width, 0, charge.Length),
		charge.Windup
	)

	local token = enemy.token
	task.delay(charge.Windup, function()
		if not isCurrent(enemy, token) then
			return
		end
		-- Everyone inside the strip NOW is hit (they had the whole glow to walk out).
		local reach = charge.Length / 2 + charge.Width
		for _, victim in targetsWithin(middle, reach) do
			local p = victim.root.Position
			if
				BossRules.inPath(p.X, p.Z, start.X, start.Z, direction.X, direction.Z, charge.Length, charge.Width / 2)
			then
				hurt(victim, charge.Damage, false)
				hitEffect(enemy, victim, EnemyConfig.HitSound)
			end
		end
		-- Then it really runs the WHOLE strip: the hit was already decided above, so it
		-- passes through players (collision group) and nothing stops it but a wall. Found
		-- in playtest (2026-12-06): it used to stop at the first character in its path.
		local parts: { BasePart } = {}
		for _, part in enemy.model:GetDescendants() do
			if part:IsA("BasePart") and part.CollisionGroup == "Default" then
				part.CollisionGroup = CHARGING_GROUP
				table.insert(parts, part)
			end
		end
		Motion.push(enemy.root, direction * charge.Speed, runTime)
		task.delay(runTime, function()
			for _, part in parts do
				if part.Parent then
					part.CollisionGroup = "Default"
				end
			end
		end)
		playCosmetic("bossChargeAnim", function()
			Animations.play(enemy.model, AnimationConfig.Dash.Front, { duration = runTime })
		end)
	end)
end

local function startSummon(enemy: Enemy, boss: BossSpec, t: number)
	local summon = boss.Summon
	enemy.busyUntil = t + summon.Windup
	enemy.model:SetAttribute("BusyUntil", enemy.busyUntil) -- EXPERIMENTAL enemy parry reads it
	enemy.summonReadyAt = t + summon.Windup + summon.Cooldown
	stop(enemy)
	telegraph(enemy, "Shout", summon.Windup)
	local token = enemy.token
	task.delay(summon.Windup, function()
		if not isCurrent(enemy, token) then
			return
		end
		-- Adds appear in a circle around the boss, on the floor.
		local center = enemy.root.Position
		local floorY = groundY(center)
		local positions: { Vector3 } = {}
		for i = 1, #summon.Adds do
			local angle = (i / #summon.Adds) * math.pi * 2
			local offset = Vector3.new(math.cos(angle), 0, math.sin(angle)) * summon.Spread
			table.insert(positions, Vector3.new(center.X + offset.X, floorY, center.Z + offset.Z))
		end
		spawnAt(enemy.group, summon.Adds, positions, enemy.partySize)
		Net.AreaRing:FireAllClients(Vector3.new(center.X, floorY, center.Z), summon.Spread, "Shout")
	end)
end

local function thinkBoss(enemy: Enemy, boss: BossSpec, t: number)
	local def = enemy.def
	local position = enemy.root.Position
	local target = closestTarget(position, def.AggroRange)
	-- Adds alive = everything in its group but itself.
	local adds = EnemyService.aliveCount(enemy.group) - 1

	local action = BossRules.decide({
		distance = if target then flatDistance(target.root.Position, position) else nil,
		now = t,
		attackReadyAt = enemy.attackReadyAt,
		slamReadyAt = enemy.slamReadyAt,
		chargeReadyAt = enemy.chargeReadyAt,
		summonReadyAt = enemy.summonReadyAt,
		attackRange = def.AttackRange,
		slamTrigger = boss.Slam.Trigger,
		chargeMin = boss.Charge.MinRange,
		chargeMax = boss.Charge.MaxRange,
		canSummon = enemy.enraged and adds < boss.Summon.MaxAdds,
	})

	if action == "Idle" or not target then
		stop(enemy)
	elseif action == "Chase" then
		enemy.humanoid:MoveTo(target.root.Position)
	elseif action == "Hold" then
		stop(enemy)
		face(enemy, target.root.Position)
	elseif action == "Attack" then
		startAttack(enemy, target, t)
	elseif action == "Slam" then
		startSlam(enemy, boss, t)
	elseif action == "Charge" then
		startCharge(enemy, boss, target, t)
	elseif action == "Summon" then
		startSummon(enemy, boss, t)
	end
end

---------------------------------------------------------------------------------------
-- Thinking
---------------------------------------------------------------------------------------

local function think(enemy: Enemy, t: number)
	local def = enemy.def
	local boss = def.Boss
	if boss then
		-- Phase 2 the first time it's at or below the threshold.
		if
			not enemy.enraged
			and BossRules.phase(enemy.humanoid.Health, enemy.humanoid.MaxHealth, boss.EnrageAt) == 2
		then
			enrage(enemy, boss, t)
			boss = enemy.def.Boss :: BossSpec
		end
		thinkBoss(enemy, boss, t)
		return
	end
	local position = enemy.root.Position
	local target = closestTarget(position, def.AggroRange)
	local shout = def.Shout
	local dash = def.Dash

	local action = EnemyRules.decide({
		distance = if target then flatDistance(target.root.Position, position) else nil,
		now = t,
		attackReadyAt = enemy.attackReadyAt,
		dashReadyAt = enemy.dashReadyAt,
		shoutReadyAt = enemy.shoutReadyAt,
		attackRange = def.AttackRange,
		retreatDistance = def.RetreatDistance,
		dashMin = if dash then dash.MinRange else nil,
		dashMax = if dash then dash.MaxRange else nil,
		-- Only counted when the shout is ready (it's a few lookups per think otherwise).
		petsInShout = if shout and t >= enemy.shoutReadyAt then #petsWithin(position, shout.Radius) else 0,
	})

	if action == "Idle" or not target then
		stop(enemy)
	elseif action == "Chase" then
		enemy.humanoid:MoveTo(target.root.Position)
	elseif action == "Retreat" then
		local away = flat(position - target.root.Position)
		if away.Magnitude > 1e-3 then
			enemy.humanoid:MoveTo(position + away.Unit * RETREAT_STEP)
		end
	elseif action == "Hold" then
		stop(enemy)
		face(enemy, target.root.Position)
	elseif action == "Attack" then
		startAttack(enemy, target, t)
	elseif action == "Dash" then
		startDash(enemy, target, t)
	elseif action == "Shout" then
		startShout(enemy, t)
	end
end

-- Walk while actually moving, idle otherwise; the walk clip speeds up with the enemy.
-- While busy (winding up, dashing) it counts as standing: the wind-up is a standstill,
-- and a dash plays its own clip over the top.
local function animateMovement(enemy: Enemy, t: number): ...any
	local walk, idle = enemy.walkTrack, enemy.idleTrack
	if not (walk and idle) then
		return
	end
	local velocity = enemy.root.AssemblyLinearVelocity
	local speed = Vector3.new(velocity.X, 0, velocity.Z).Magnitude
	local moving = speed > MOVING_SPEED and t >= enemy.busyUntil
	if moving ~= enemy.moving then
		enemy.moving = moving
		if moving then
			walk:Play(LOCOMOTION_FADE)
			idle:Stop(LOCOMOTION_FADE)
		else
			idle:Play(LOCOMOTION_FADE)
			walk:Stop(LOCOMOTION_FADE)
		end
	end
	if moving then
		walk:AdjustSpeed(speed / WALK_CLIP_SPEED)
	end
	return
end

local warnedLocomotion = false -- warn once, not 60 times a second

local function update()
	local t = now()
	for _, enemy in enemies do
		if not enemy.alive then
			continue
		end
		-- Cosmetic, so protected: a broken animation must never stop the AI below.
		local ok, err = pcall(animateMovement, enemy, t)
		if not ok and not warnedLocomotion then
			warnedLocomotion = true
			warn(`[cosmetic:enemyWalk] {err}`)
		end
		-- EXPERIMENTAL stagger (DamageService sets StaggeredUntil): kneeling enemies don't
		-- act. Entering a stagger cancels whatever it was winding up or dashing.
		local staggeredUntil = enemy.model:GetAttribute("StaggeredUntil")
		if typeof(staggeredUntil) == "number" and t < staggeredUntil then
			if not enemy.staggered then
				enemy.staggered = true
				enemy.token += 1 -- the hit it was winding up never lands
				stop(enemy)
				Motion.cancel(enemy.root)
				for _, child in enemy.model:GetChildren() do
					if child.Name == TELEGRAPH_NAME then
						child:Destroy() -- no glow for an attack that won't come
					end
				end
			end
			enemy.busyUntil = math.max(enemy.busyUntil, staggeredUntil)
			enemy.model:SetAttribute("BusyUntil", enemy.busyUntil) -- EXPERIMENTAL enemy parry reads it
		elseif enemy.staggered then
			enemy.staggered = false
		end
		if t >= enemy.busyUntil and t >= enemy.nextThinkAt then
			enemy.nextThinkAt = t + EnemyConfig.ThinkInterval
			think(enemy, t)
		end
	end
end

---------------------------------------------------------------------------------------
-- Spawning
---------------------------------------------------------------------------------------

-- EXPERIMENTAL elites (ExperimentConfig.Elites, not final): which variant, if any.
local function rollElite(): string?
	local settings = ExperimentConfig.Elites
	if not settings.Enabled or random:NextNumber() >= settings.Chance then
		return nil
	end
	return settings.Kinds[random:NextInteger(1, #settings.Kinds)]
end

-- A Swift elite's copy of its type: faster walk, shorter wind-ups and cooldowns.
-- (A copy, so the shared EnemyConfig table is never changed.)
local function swiftDef(def: EnemyDef): EnemyDef
	local swift = ExperimentConfig.Elites.Swift
	local copy = table.clone(def)
	copy.WalkSpeed = def.WalkSpeed * swift.WalkSpeedMultiplier
	copy.AttackWindup = def.AttackWindup * swift.WindupMultiplier
	copy.AttackCooldown = def.AttackCooldown * swift.CooldownMultiplier
	local dash = def.Dash
	if dash then
		local fast = table.clone(dash)
		fast.Windup *= swift.WindupMultiplier
		fast.Cooldown *= swift.CooldownMultiplier
		copy.Dash = fast
	end
	local shout = def.Shout
	if shout then
		local fast = table.clone(shout)
		fast.Windup *= swift.WindupMultiplier
		fast.Cooldown *= swift.CooldownMultiplier
		copy.Shout = fast
	end
	return copy
end

-- Every living player and pet within `radius` (flat) of `position`.
function targetsWithin(position: Vector3, radius: number): { Target }
	local found: { Target } = {}
	for _, player in Players:GetPlayers() do
		local character = player.Character
		local humanoid = character and character:FindFirstChildOfClass("Humanoid")
		local root = character and character:FindFirstChild("HumanoidRootPart")
		if character and humanoid and humanoid.Health > 0 and root and root:IsA("BasePart") then
			if flatDistance(root.Position, position) <= radius then
				table.insert(found, { model = character, root = root, humanoid = humanoid, player = player })
			end
		end
	end
	for _, pet in petsWithin(position, radius) do
		local root = pet.PrimaryPart
		if root then
			table.insert(found, { model = pet, root = root, humanoid = nil, player = nil })
		end
	end
	return found
end

-- A Volatile elite's death: red glow, then a blast that hurts players (dash through it
-- for a perfect dodge) and pets around where it fell.
local function volatileBlast(enemy: Enemy)
	local settings = ExperimentConfig.Elites.Volatile
	local gen = generation
	local fallback = enemy.root.Position
	telegraph(enemy, "Blast", settings.FuseTime)
	task.delay(settings.FuseTime, function()
		if gen ~= generation then
			return -- the run ended meanwhile
		end
		local position = if enemy.root.Parent then enemy.root.Position else fallback
		for _, target in targetsWithin(position, settings.Radius) do
			hurt(target, settings.Damage, nil, position) -- blockable facing it, never parried
		end
		Net.AreaRing:FireAllClients(position, settings.Radius, "Blast")
		Net.HitEffect:FireAllClients(position, EnemyConfig.HitSound)
	end)
end

-- Builds one enemy of type `id` at `position`. Yields (building a rig loads its parts).
local function spawnOne(group: string, id: string, position: Vector3, partySize: number, gen: number)
	local baseDef = EnemyConfig.Enemies[id] :: EnemyDef?
	if not baseDef then
		warn(`[EnemyService] unknown enemy type "{id}"`)
		return
	end
	local elite = if baseDef.Boss then nil else rollElite() -- the boss is special enough
	local def: EnemyDef = if elite == "Swift" then swiftDef(baseDef) else baseDef
	local eliteSettings = ExperimentConfig.Elites
	local scale = if elite then def.Scale * eliteSettings.ScaleMultiplier else def.Scale

	-- A blank description gives the plain blocky body; colour and size it per type.
	local description = Instance.new("HumanoidDescription")
	description.HeadColor = def.Color
	description.TorsoColor = def.Color
	description.LeftArmColor = def.Color
	description.RightArmColor = def.Color
	description.LeftLegColor = def.Color
	description.RightLegColor = def.Color
	description.HeightScale = scale
	description.WidthScale = scale
	description.DepthScale = scale
	description.HeadScale = scale
	local model = Players:CreateHumanoidModelFromDescription(description, Enum.HumanoidRigType.R15)

	if gen ~= generation then
		model:Destroy() -- the run ended while this one was being built
		return
	end
	local humanoid = model:FindFirstChildOfClass("Humanoid")
	local root = model:FindFirstChild("HumanoidRootPart")
	if not (humanoid and root and root:IsA("BasePart")) then
		warn("[EnemyService] the built rig has no Humanoid/HumanoidRootPart")
		model:Destroy()
		return
	end

	local name = if elite then `{elite} {def.DisplayName}` else def.DisplayName
	model.Name = name
	humanoid.DisplayName = name -- shown over its head with its health bar
	model:SetAttribute("EnemyType", id) -- EXPERIMENTAL enemy parry looks up its chance by type
	local maxHealth = EnemyRules.scaledHealth(def.MaxHealth, partySize, EnemyConfig.HealthPerExtraPlayer)
	if elite then
		maxHealth = math.floor(maxHealth * eliteSettings.HealthMultiplier)
	end
	local boss = def.Boss
	if boss then
		-- Scales every part, joint and the Humanoid's hip height together.
		model:ScaleTo(boss.ModelScale)
		model:SetAttribute("Boss", true) -- the client draws the big boss health bar
	end
	humanoid.MaxHealth = maxHealth
	humanoid.Health = maxHealth
	humanoid.WalkSpeed = def.WalkSpeed

	-- EXPERIMENTAL (ExperimentConfig): stagger bar size, elite marker and shield. Set
	-- before the model enters the world, so clients see them from the first frame.
	local staggerMax = ExperimentConfig.Stagger.Max[id]
	if ExperimentConfig.Stagger.Enabled and staggerMax then
		local multiplier = if elite then eliteSettings.StaggerMaxMultiplier else 1
		model:SetAttribute("StaggerMax", staggerMax * multiplier)
		model:SetAttribute("Stagger", 0)
	end
	if elite then
		model:SetAttribute("Elite", elite)
		if elite == "Shielded" then
			local shield = math.floor(maxHealth * eliteSettings.Shielded.ShieldFraction)
			model:SetAttribute("Shield", shield)
			model:SetAttribute("ShieldMax", shield)
		end
		playCosmetic("eliteLight", function()
			local light = Instance.new("PointLight")
			light.Color = ELITE_COLORS[elite]
			light.Range = ELITE_LIGHT_RANGE
			light.Brightness = ELITE_LIGHT_BRIGHTNESS
			light.Parent = root
		end)
	end

	local bodyScale = if boss then scale * boss.ModelScale else scale
	local offset = Vector3.new(
		random:NextNumber(-SPAWN_SPREAD, SPAWN_SPREAD),
		SPAWN_HEIGHT * bodyScale,
		random:NextNumber(-SPAWN_SPREAD, SPAWN_SPREAD)
	)
	model:PivotTo(CFrame.new(position + offset))
	model.Parent = folder
	-- The server simulates enemies, so a nearby player's machine can't move them.
	root:SetNetworkOwner(nil)
	CollectionService:AddTag(model, Tags.Enemy)

	local t = now()
	local enemy: Enemy = {
		def = def,
		model = model,
		humanoid = humanoid,
		root = root,
		group = group,
		alive = true,
		busyUntil = 0,
		nextThinkAt = 0,
		-- A short grace period so a room doesn't hit you the instant it spawns.
		attackReadyAt = t + EnemyConfig.SpawnGrace,
		dashReadyAt = t + EnemyConfig.SpawnGrace,
		shoutReadyAt = t + EnemyConfig.SpawnGrace,
		slamReadyAt = t + EnemyConfig.SpawnGrace,
		chargeReadyAt = t + EnemyConfig.SpawnGrace,
		summonReadyAt = t + EnemyConfig.SpawnGrace,
		enraged = false,
		partySize = partySize,
		token = 0,
		walkTrack = nil,
		idleTrack = nil,
		moving = false,
		staggered = false,
		elite = elite,
	}
	enemies[model] = enemy

	-- Load walk + idle and start idling. Cosmetic: a failure only warns.
	local function loadLocomotion(): ...any
		enemy.walkTrack = Animations.load(model, "Walk")
		local idle = Animations.load(model, "Idle")
		enemy.idleTrack = idle
		if idle then
			idle:Play(LOCOMOTION_FADE)
		end
		return
	end
	local ok, err = pcall(loadLocomotion)
	if not ok then
		warn(`[cosmetic:enemyLocomotion] {err}`)
	end

	humanoid.Died:Connect(function()
		if enemy.alive then
			defeated += 1 -- only a real kill; clearAll() already marked its enemies dead
		end
		enemy.alive = false
		enemy.token += 1 -- cancels a wind-up in progress
		enemies[model] = nil
		playCosmetic("enemyStopAnims", function()
			Animations.stopActions(model)
		end)
		if enemy.elite == "Volatile" then
			volatileBlast(enemy)
		end
		task.delay(EnemyConfig.CorpseTime, function()
			model:Destroy()
		end)
	end)
end

-- Spawns one enemy per entry of `typeIds` (EnemyConfig.Enemies keys) under `group`,
-- cycling through the `spawnPoints` markers. Health is scaled for `partySize` players.
-- Returns at once; the enemies appear over the next moment (they count as alive already).
function EnemyService.spawnGroup(group: string, typeIds: { string }, spawnPoints: { BasePart }, partySize: number)
	if #spawnPoints == 0 then
		warn(`[EnemyService] no spawn points for group {group}`)
		return
	end
	local positions: { Vector3 } = {}
	for _, point in spawnPoints do
		table.insert(positions, point.Position)
	end
	spawnAt(group, typeIds, positions, partySize)
end

-- Same, from plain positions (floor level). Also used by the boss's Summon.
function spawnAt(group: string, typeIds: { string }, positions: { Vector3 }, partySize: number)
	if #positions == 0 then
		return
	end
	local gen = generation
	pending[group] = (pending[group] or 0) + #typeIds
	for i, id in typeIds do
		local position = positions[(i - 1) % #positions + 1]
		task.spawn(function()
			-- Wrapped so pcall sees a `() -> ...any` function (spawnOne returns nothing,
			-- which the type checker won't unpack into `ok, err`).
			local function run(): ...any
				spawnOne(group, id, position, partySize, gen)
				return
			end
			local ok, err = pcall(run)
			if not ok then
				warn(`[EnemyService] spawning {id} failed: {err}`)
			end
			-- Only if no clearAll() happened meanwhile (it already reset the count).
			if gen == generation then
				pending[group] -= 1
			end
		end)
	end
end

-- Living enemies in `group`, plus ones still being built.
function EnemyService.aliveCount(group: string): number
	local count = pending[group] or 0
	for _, enemy in enemies do
		if enemy.alive and enemy.group == group then
			count += 1
		end
	end
	return count
end

-- Enemies killed since the last clearAll(), i.e. in the current run.
function EnemyService.defeatedCount(): number
	return defeated
end

-- Removes every enemy at once (a run ended or failed).
function EnemyService.clearAll()
	generation += 1
	defeated = 0
	table.clear(pending)
	for model, enemy in enemies do
		enemy.alive = false
		enemy.token += 1
		model:Destroy()
	end
	table.clear(enemies)
end

function EnemyService.init()
	local f = Instance.new("Folder")
	f.Name = ENEMIES_FOLDER_NAME
	f.Parent = Workspace
	folder = f
	-- A charging boss passes through players (but still hits walls and the floor).
	if not PhysicsService:IsCollisionGroupRegistered(CHARGING_GROUP) then
		PhysicsService:RegisterCollisionGroup(CHARGING_GROUP)
	end
	PhysicsService:CollisionGroupSetCollidable(CHARGING_GROUP, PlayerCombatService.COLLISION_GROUP, false)
	RunService.Heartbeat:Connect(update)
end

return EnemyService
