--!strict
--[[
	GunService (server): the wave arena's rifle (EXPERIMENT 2026-12-06, not final).

	WaveService hands a rifle to each run member with equip(player, perks) and takes it
	back with unequip(player). While equipped, the player's character carries a rifle model
	in its right hand (arm raised forward) and this service answers two requests:

	  RequestFire(origin, direction)  "I fired": the client's CAMERA position and the
	                                  bullet's direction (with spread already applied).
	  RequestReload()                 "reload".

	Authority (references/security.md, "Combat hit checks"): the client never says WHAT it
	hit. The server checks the shot is allowed (alive, ammo, fire rate, not reloading, the
	camera really is near the character's head) and then casts the bullet ITSELF:
	  1. From the camera along the direction: what's under the crosshair (and, with the
	     Piercing perk, the enemies behind it). A thin "sphere cast" against enemies only
	     forgives the small lag between what the shooter saw and where the server's enemy is.
	  2. From the rifle's MUZZLE to that point: if a rock is in the way (you're behind cover
	     but your camera peeks over it), the bullet hits the rock. Same rule as Fortnite.
	Damage then goes through DamageService like every other hit (crits, numbers, stagger).

	The client PREDICTS its own gun with the same GunRules (fires at once, counts ammo,
	draws its own tracer); GunState snaps it back if the server disagrees.

	Perk-changed gun numbers the client needs (fire rate, mag size, reload time, spread)
	are put on the Player as attributes: GunFireRate, GunMagSize, GunReloadTime, GunSpread.
	The rest (damage, pierce...) stays on the server.
]]

local CollectionService = game:GetService("CollectionService")
local Players = game:GetService("Players")
local ReplicatedStorage = game:GetService("ReplicatedStorage")
local Workspace = game:GetService("Workspace")

local Shared = ReplicatedStorage:WaitForChild("Shared")
local Net = require(Shared:WaitForChild("Net"))
local Tags = require(Shared:WaitForChild("Tags"))
local GunRules = require(Shared:WaitForChild("Core"):WaitForChild("GunRules"))
local Config = Shared:WaitForChild("Config")
local GunConfig = require(Config:WaitForChild("GunConfig"))
local NetConfig = require(Config:WaitForChild("NetConfig"))
local WaveConfig = require(Config:WaitForChild("WaveConfig"))

local RateLimit = require(script.Parent:WaitForChild("Core"):WaitForChild("RateLimit"))
local DamageService = require(script.Parent:WaitForChild("DamageService"))
local EnemyService = require(script.Parent:WaitForChild("EnemyService"))
local PetService = require(script.Parent:WaitForChild("PetService"))

-- Non-gameplay constants.
local RIFLE_NAME = "Rifle"
local PETS_FOLDER_NAME = "Pets" -- PetService's Workspace folder (bullets fly through pets)
local DIRECTION_SLACK = 0.1 -- a "unit" direction may be 0.9..1.1 long (float rounding)
local BLOCKED_SLACK = 0.5 -- studs: the muzzle ray stopping this close to the aim point isn't "blocked"
-- Where a bullet leaves the gun, in the HEAD's space (X right, Y up, -Z forward): about
-- where the raised rifle's barrel tip is. Not the rifle's Muzzle attachment: the arm is
-- raised by each CLIENT (GunController), so on the server the arm hangs down and the
-- muzzle points at the ground (playtest 2026-12-06: 4 studs under the character).
local SHOT_START = Vector3.new(1.1, 0, -4.5) -- measured in the playtest with the arm raised
-- Rifle look (cosmetic). Parts are placed along the hand's -Y axis, which points
-- forward once the arm is raised. Sizes are X (width), Y (height), Z (length).
local RIFLE_COLOR = Color3.fromRGB(45, 45, 52)
local RIFLE_ACCENT = Color3.fromRGB(230, 140, 40)
-- The rifle's own "forward" is -Z; this turns it so -Z lines up with the hand's -Y.
local RIFLE_IN_HAND = CFrame.new(0, -0.6, -0.1) * CFrame.Angles(math.rad(-90), 0, 0)

-- One player's gun.
type Gunner = {
	player: Player,
	perks: WaveConfig.PerkStats,
	-- Numbers worked out from the base rifle + perks (see applyPerks):
	fireInterval: number,
	magSize: number,
	reloadTime: number,
	-- Live state (reset each life):
	ammo: number,
	reloadingUntil: number, -- server time; 0 = not reloading
	lastShotAt: number,
	shotCount: number, -- bullets fired this life (for the Fifth Shot perk)
	character: Model?,
	head: BasePart?,
	humanoid: Humanoid?,
	rifle: Model?,
}

local GunService = {}

local gunners: { [Player]: Gunner } = {}
local fireLimiter = RateLimit.new(NetConfig.RateLimit.RequestFire)
local reloadLimiter = RateLimit.new(NetConfig.RateLimit.RequestReload)

local function now(): number
	return Workspace:GetServerTimeNow()
end

local function finiteVector(v: Vector3): boolean
	return math.isfinite(v.X) and math.isfinite(v.Y) and math.isfinite(v.Z)
end

-- The enemy Model a hit part belongs to (any depth, e.g. an accessory), or nil.
local function enemyFromPart(part: Instance): Model?
	local model = part:FindFirstAncestorOfClass("Model")
	while model do
		if CollectionService:HasTag(model, Tags.Enemy) then
			local humanoid = model:FindFirstChildOfClass("Humanoid")
			if humanoid and humanoid.Health > 0 then
				return model
			end
			return nil
		end
		model = model:FindFirstAncestorOfClass("Model")
	end
	return nil
end

local function sendState(g: Gunner)
	Net.GunState:FireClient(g.player, g.ammo, g.reloadingUntil)
end

-- A finished reload fills the magazine. Called before anything reads the ammo.
local function settleReload(g: Gunner, t: number)
	if g.reloadingUntil > 0 and t >= g.reloadingUntil then
		g.ammo = g.magSize
		g.reloadingUntil = 0
	end
end

---------------------------------------------------------------------------------------
-- The rifle on the character (cosmetic: shots start from SHOT_START, not the model)
---------------------------------------------------------------------------------------

local function rifleBlock(model: Model, name: string, size: Vector3, offset: CFrame, color: Color3): Part
	local part = Instance.new("Part")
	part.Name = name
	part.Size = size
	part.Color = color
	part.Material = Enum.Material.SmoothPlastic
	part.CFrame = offset
	-- Pure decoration: no collisions, no weight, invisible to raycasts and touches.
	part.CanCollide = false
	part.CanQuery = false
	part.CanTouch = false
	part.Massless = true
	part.Parent = model
	return part
end

-- Builds the rifle (in its own space: -Z = forward) and returns it with its muzzle
-- (clients draw tracers and flashes from the muzzle).
local function buildRifle(): (Model, BasePart, Attachment)
	local model = Instance.new("Model")
	model.Name = RIFLE_NAME
	local body = rifleBlock(model, "Body", Vector3.new(0.35, 0.5, 2.4), CFrame.new(0, 0, -0.6), RIFLE_COLOR)
	rifleBlock(model, "Barrel", Vector3.new(0.18, 0.18, 1.3), CFrame.new(0, 0.08, -2.4), RIFLE_COLOR)
	rifleBlock(model, "Stock", Vector3.new(0.3, 0.55, 0.9), CFrame.new(0, -0.1, 0.95), RIFLE_ACCENT)
	rifleBlock(model, "Mag", Vector3.new(0.25, 0.7, 0.35), CFrame.new(0, -0.55, -0.6), RIFLE_COLOR)
	rifleBlock(model, "Sight", Vector3.new(0.2, 0.2, 0.6), CFrame.new(0, 0.35, -0.5), RIFLE_ACCENT)
	model.PrimaryPart = body
	-- Glue every part to the body where it is now.
	for _, part in model:GetChildren() do
		if part:IsA("BasePart") and part ~= body then
			local weld = Instance.new("WeldConstraint")
			weld.Part0 = body
			weld.Part1 = part
			weld.Parent = part
		end
	end
	local muzzle = Instance.new("Attachment")
	muzzle.Name = "Muzzle"
	muzzle.Position = Vector3.new(0, 0.08, -2.5) -- the barrel's tip, in the body's space
	muzzle.Parent = body
	return model, body, muzzle
end

local function detachRifle(g: Gunner)
	local rifle = g.rifle
	if rifle then
		rifle:Destroy()
	end
	g.rifle = nil
end

-- Puts the rifle in the character's right hand. The arm is raised by every client
-- (GunController), so the rifle is welded to the hand and simply follows it.
local function attachRifle(g: Gunner, character: Model)
	detachRifle(g)
	local hand = character:FindFirstChild("RightHand")
	if not (hand and hand:IsA("BasePart")) then
		warn(`[GunService] {g.player.Name}'s character has no RightHand (R15 only)`)
		return
	end
	local rifle, body = buildRifle()
	rifle:PivotTo(hand.CFrame * RIFLE_IN_HAND)
	local weld = Instance.new("WeldConstraint")
	weld.Part0 = hand
	weld.Part1 = body
	weld.Parent = body
	rifle.Parent = character
	g.rifle = rifle
end

---------------------------------------------------------------------------------------
-- Equip / perks
---------------------------------------------------------------------------------------

-- Works out the perk-changed numbers and tells the client the ones it predicts with.
local function applyPerks(g: Gunner)
	local rifle = GunConfig.Rifle
	g.fireInterval = GunRules.interval(rifle.FireRate * (1 + g.perks.FireRate))
	g.magSize = rifle.MagSize + g.perks.MagSize
	g.reloadTime = GunRules.reloadTime(rifle.ReloadTime, g.perks.ReloadSpeed)
	local player = g.player
	player:SetAttribute("GunFireRate", rifle.FireRate * (1 + g.perks.FireRate))
	player:SetAttribute("GunMagSize", g.magSize)
	player:SetAttribute("GunReloadTime", g.reloadTime)
	player:SetAttribute("GunSpread", g.perks.Spread)
end

-- A fresh life (or a fresh rifle): full magazine, nothing in progress.
local function resetLife(g: Gunner, character: Model?)
	g.ammo = g.magSize
	g.reloadingUntil = 0
	g.lastShotAt = 0
	g.shotCount = 0
	g.character = character
	g.head = nil
	g.humanoid = nil
	if not character then
		return
	end
	local head = character:FindFirstChild("Head")
	local humanoid = character:FindFirstChildOfClass("Humanoid")
	if head and head:IsA("BasePart") then
		g.head = head
	end
	g.humanoid = humanoid
	attachRifle(g, character)
	sendState(g)
end

-- Gives `player` the rifle (or updates its perks if they already have it).
function GunService.equip(player: Player, perks: WaveConfig.PerkStats)
	local existing = gunners[player]
	if existing then
		existing.perks = perks
		local oldMag = existing.magSize
		applyPerks(existing)
		-- A bigger magazine from a perk is filled straight away (the extra bullets).
		existing.ammo = math.min(existing.ammo + math.max(existing.magSize - oldMag, 0), existing.magSize)
		sendState(existing)
		return
	end
	local g: Gunner = {
		player = player,
		perks = perks,
		fireInterval = 1,
		magSize = 0,
		reloadTime = 0,
		ammo = 0,
		reloadingUntil = 0,
		lastShotAt = 0,
		shotCount = 0,
		character = nil,
		head = nil,
		humanoid = nil,
		rifle = nil,
	}
	gunners[player] = g
	applyPerks(g)
	resetLife(g, player.Character)
end

-- Takes the rifle away (the run ended or the player left it).
function GunService.unequip(player: Player)
	local g = gunners[player]
	if not g then
		return
	end
	gunners[player] = nil
	detachRifle(g)
	for _, name in { "GunFireRate", "GunMagSize", "GunReloadTime", "GunSpread" } do
		player:SetAttribute(name, nil)
	end
end

---------------------------------------------------------------------------------------
-- Shooting
---------------------------------------------------------------------------------------

type BulletHit = { model: Model, part: BasePart, position: Vector3 }

-- Things bullets fly through: every player character (and their rifles) and every pet.
local function passThrough(): { Instance }
	local list: { Instance } = {}
	for _, other in Players:GetPlayers() do
		if other.Character then
			table.insert(list, other.Character)
		end
	end
	local pets = Workspace:FindFirstChild(PETS_FOLDER_NAME)
	if pets then
		table.insert(list, pets)
	end
	return list
end

-- Casts one bullet from `origin` along `direction` (unit) for `range` studs. Returns the
-- enemies it hit in order (at most `maxEnemies`; more than 1 = Piercing perk) and where
-- the bullet stopped.
local function castBullet(
	origin: Vector3,
	direction: Vector3,
	range: number,
	maxEnemies: number
): ({ BulletHit }, Vector3)
	local hits: { BulletHit } = {}
	local exclude = passThrough()
	local worldParams = RaycastParams.new()
	worldParams.FilterType = Enum.RaycastFilterType.Exclude
	worldParams.IgnoreWater = true
	local enemyParams = RaycastParams.new()
	enemyParams.FilterType = Enum.RaycastFilterType.Include

	local start = origin
	local remaining = range
	local stop = origin + direction * range
	while #hits < maxEnemies and remaining > 0 do
		worldParams.FilterDescendantsInstances = exclude
		local result = Workspace:Raycast(start, direction * remaining, worldParams)
		local model = if result then enemyFromPart(result.Instance) else nil
		local hitPart: Instance? = if result then result.Instance else nil
		local hitPosition = if result then result.Position else start + direction * remaining
		if not model then
			-- Forgive a near miss: a thin sphere along the same line, against living
			-- enemies not hit yet, no further than whatever the line hit first.
			local targets: { Instance } = {}
			for _, enemy in CollectionService:GetTagged(Tags.Enemy) do
				if enemy:IsA("Model") and not table.find(exclude, enemy) then
					table.insert(targets, enemy)
				end
			end
			if #targets > 0 then
				enemyParams.FilterDescendantsInstances = targets
				local reach = if result then result.Distance else remaining
				local near = Workspace:Spherecast(start, GunConfig.Server.HitRadius, direction * reach, enemyParams)
				if near then
					model = enemyFromPart(near.Instance)
					hitPart = near.Instance
					hitPosition = near.Position
				end
			end
		end
		if not (model and hitPart and hitPart:IsA("BasePart")) then
			stop = hitPosition -- a wall, the ground, or nothing within range
			break
		end
		table.insert(hits, { model = model, part = hitPart, position = hitPosition })
		table.insert(exclude, model) -- the next cast goes through this enemy
		stop = hitPosition
		remaining -= (hitPosition - start).Magnitude
		start = hitPosition
	end
	return hits, stop
end

-- True if something solid (not an enemy, character or pet) is between the muzzle and
-- `point`. Returns where it was hit.
local function blockedFromMuzzle(from: Vector3, point: Vector3): (boolean, Vector3)
	local offset = point - from
	if offset.Magnitude < BLOCKED_SLACK then
		return false, point
	end
	local exclude = passThrough()
	for _, enemy in CollectionService:GetTagged(Tags.Enemy) do
		table.insert(exclude, enemy)
	end
	local params = RaycastParams.new()
	params.FilterType = Enum.RaycastFilterType.Exclude
	params.FilterDescendantsInstances = exclude
	params.IgnoreWater = true
	local result = Workspace:Raycast(from, offset, params)
	if result and result.Distance < offset.Magnitude - BLOCKED_SLACK then
		return true, result.Position
	end
	return false, point
end

-- An enemy died to `g`'s bullet: kill perks.
local function onKill(g: Gunner, position: Vector3)
	local humanoid = g.humanoid
	if g.perks.KillHeal > 0 and humanoid and humanoid.Health > 0 then
		humanoid.Health = math.min(humanoid.Health + g.perks.KillHeal, humanoid.MaxHealth)
	end
	if g.perks.KillExplode > 0 then
		local radius = WaveConfig.KillExplodeRadius
		for _, enemy in CollectionService:GetTagged(Tags.Enemy) do
			local root = if enemy:IsA("Model") then enemy:FindFirstChild("HumanoidRootPart") else nil
			if enemy:IsA("Model") and root and root:IsA("BasePart") then
				if (root.Position - position).Magnitude <= radius then
					-- One level only: a blast kill doesn't explode again (no chain reactions).
					DamageService.hitEnemy(
						enemy,
						g.perks.KillExplode,
						"Player",
						{ staggerMultiplier = GunConfig.Stagger.Body } -- gun stagger rate, not melee
					)
				end
			end
		end
		Net.AreaRing:FireAllClients(position, radius, "Blast")
	end
end

local function fire(g: Gunner, origin: Vector3, direction: Vector3)
	local t = now()
	local server = GunConfig.Server
	settleReload(g, t)
	local head = g.head
	local humanoid = g.humanoid
	if not (head and g.rifle and humanoid and humanoid.Health > 0) then
		return -- dead, or the rifle isn't on (yet)
	end
	if g.player:GetAttribute(Tags.Spectating) == true then
		return
	end
	-- A reload that's about to end lets the shot through (lag), but only once it has
	-- really ended, so the magazine is full again first.
	if g.reloadingUntil > 0 and t >= g.reloadingUntil - server.ReloadTolerance then
		g.ammo = g.magSize
		g.reloadingUntil = 0
	end
	if
		not GunRules.canFire(t, g.lastShotAt, g.fireInterval, g.ammo, g.reloadingUntil, server.FireIntervalTolerance)
	then
		sendState(g) -- the client's prediction is off: snap it back
		return
	end
	-- The camera must be near this player's head on the SERVER's copy of the character.
	if (origin - head.Position).Magnitude > server.MaxOriginDistance then
		sendState(g)
		return
	end

	g.ammo -= 1
	g.lastShotAt = t
	g.shotCount += 1

	local rifle = GunConfig.Rifle
	local hits, stop = castBullet(origin, direction, rifle.Range, 1 + g.perks.Pierce)
	local from = head.CFrame:PointToWorldSpace(SHOT_START)
	local firstPoint = if hits[1] then hits[1].position else stop
	local blocked, blockedAt = blockedFromMuzzle(from, firstPoint)
	if blocked then
		hits = {} -- behind cover: the bullet hits the cover instead
		stop = blockedAt
	end

	-- Everyone else draws the tracer; the shooter drew their own already.
	Net.GunShot:FireAllClients(g.player, from, stop)

	local marker: "Hit" | "Head" | "Kill" | nil = nil
	-- EXPERIMENT: thorns (Thornspitter) can be shot down. A thorn blocks the bullet in
	-- the world raycast, so this only matters when no enemy was hit first.
	if #hits == 0 and EnemyService.shootProjectile(origin, direction, (stop - origin).Magnitude + 1) then
		marker = "Hit"
	end
	for _, hit in hits do
		-- A weak point (the Moss Golem's crystal, the Stone Warden's core) counts as a
		-- headshot for damage, and is the only place that gets past BodyArmor and builds
		-- stagger fast (playtest 2026-12-06).
		local weakPoint = hit.part:GetAttribute("WeakPoint") == true
		local headshot = hit.part.Name == "Head" or weakPoint
		local damage = GunRules.shotDamage(
			rifle.Damage,
			g.perks.Damage,
			headshot,
			rifle.HeadshotMultiplier + g.perks.Headshot,
			g.shotCount,
			WaveConfig.NthShotEvery,
			g.perks.NthShot
		)
		-- No `attacker` option: that would trigger melee hit-stop and shake 8 times a
		-- second. The hitmarker (GunHit) is the rifle's feedback instead.
		if not weakPoint then
			local armor = hit.model:GetAttribute("BodyArmor")
			if typeof(armor) == "number" then
				damage *= 1 - math.clamp(armor, 0, 1)
			end
		end
		local staggerRate = if weakPoint then GunConfig.Stagger.WeakPoint else GunConfig.Stagger.Body
		local _, killed = DamageService.hitEnemy(hit.model, damage, "Player", { staggerMultiplier = staggerRate })
		-- Your pets' passives ride on your bullets (ignite, chain lightning).
		PetService.onBulletHit(g.player, hit.model, hit.position)
		if killed then
			marker = "Kill"
			onKill(g, hit.position)
		elseif headshot and marker ~= "Kill" then
			marker = "Head"
		elseif marker == nil then
			marker = "Hit"
		end
	end
	if marker then
		Net.GunHit:FireClient(g.player, marker)
	end
end

local function reload(g: Gunner)
	local t = now()
	settleReload(g, t)
	local humanoid = g.humanoid
	if not humanoid or humanoid.Health <= 0 then
		return
	end
	if g.reloadingUntil > 0 or g.ammo >= g.magSize then
		sendState(g) -- already reloading or full: nothing to do
		return
	end
	g.reloadingUntil = t + g.reloadTime
	sendState(g)
end

---------------------------------------------------------------------------------------
-- Players and characters
---------------------------------------------------------------------------------------

local function onCharacterAdded(player: Player, character: Model)
	local g = gunners[player]
	if not g then
		return
	end
	-- Parts load in over a moment; wait for the ones the rifle needs.
	character:WaitForChild("RightHand", 10)
	character:WaitForChild("Head", 10)
	character:WaitForChild("Humanoid", 10)
	if player.Character ~= character or gunners[player] ~= g then
		return -- respawned again, or lost the rifle, while we waited
	end
	resetLife(g, character)
end

function GunService.init()
	local function watch(player: Player)
		player.CharacterAdded:Connect(function(character)
			onCharacterAdded(player, character)
		end)
	end
	Players.PlayerAdded:Connect(watch)
	for _, player in Players:GetPlayers() do
		watch(player)
	end
	Players.PlayerRemoving:Connect(function(player)
		gunners[player] = nil -- the character (and rifle) is removed by Roblox
		RateLimit.forget(fireLimiter, player)
		RateLimit.forget(reloadLimiter, player)
	end)

	-- (origin: Vector3, direction: Vector3)
	Net.RequestFire.OnServerEvent:Connect(function(player, origin: unknown, direction: unknown)
		-- 1-2. Types, and every number finite (NaN would slip past range checks).
		if typeof(origin) ~= "Vector3" or typeof(direction) ~= "Vector3" then
			return
		end
		if not (finiteVector(origin) and finiteVector(direction)) then
			return
		end
		-- 5. A direction, not a distance: about 1 stud long.
		local length = direction.Magnitude
		if length < 1 - DIRECTION_SLACK or length > 1 + DIRECTION_SLACK then
			return
		end
		-- 6. Anti-spam, separate from the fire rate (which fire() checks itself).
		if not RateLimit.allow(fireLimiter, player, os.clock()) then
			return
		end
		local g = gunners[player]
		if g then
			fire(g, origin, direction.Unit)
		end
	end)

	-- () no arguments: rate limit and state only.
	Net.RequestReload.OnServerEvent:Connect(function(player)
		if not RateLimit.allow(reloadLimiter, player, os.clock()) then
			return
		end
		local g = gunners[player]
		if g then
			reload(g)
		end
	end)
end

return GunService
