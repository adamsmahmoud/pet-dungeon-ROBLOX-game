--!strict
--[[
	PetService (server): owns every pet: who owns what (with DataService), spawning the
	equipped pets next to their player, moving them, picking targets, attacking,
	health/death, XP and levels, and the three pet requests (inventory, equip, R command).

	Authority: the server decides everything. The client may only ASK: "send me my pets",
	"equip pet <uid>", "attack this enemy" (R). Each ask is type-checked, rate-limited and
	checked against the server's own data (owns that pet? is that really a living enemy
	in range?). Damage, XP and levels never come from the client.

	Movement (placeholder, to be revisited): pets FLOAT. Each pet's root part has an
	AlignPosition (pulls it towards a goal point, at most MoveSpeed studs/s) and an
	AlignOrientation (turns it to face a direction). Every frame this service only moves
	the GOAL; Roblox's physics does the smooth motion, and because the server owns the
	physics of the pets (network owner = server), every client sees the same smooth
	movement. Pets don't collide with anything, so for now they pass through walls.

	Targets (design decisions):
	  - Default: the living enemy closest to the PLAYER, within AggroRange of the player.
	  - R command: the player's locked-on enemy, until it dies or leaves LeashRange.
	A pet never chases further than LeashRange from its player.

	Health lives on the pet Model as Attributes (Health, MaxHealth), which replicate, so
	the client can draw health bars. Enemies hurt a pet through PetService.damage().
]]

local CollectionService = game:GetService("CollectionService")
local HttpService = game:GetService("HttpService")
local Players = game:GetService("Players")
local ReplicatedStorage = game:GetService("ReplicatedStorage")
local RunService = game:GetService("RunService")
local Workspace = game:GetService("Workspace")

local Shared = ReplicatedStorage:WaitForChild("Shared")
local Animations = require(Shared:WaitForChild("Animations"))
local Net = require(Shared:WaitForChild("Net"))
local Tags = require(Shared:WaitForChild("Tags"))
local PetRules = require(Shared:WaitForChild("Core"):WaitForChild("PetRules"))
local Config = Shared:WaitForChild("Config")
local AttackConfig = require(Config:WaitForChild("AttackConfig"))
local NetConfig = require(Config:WaitForChild("NetConfig"))
local PetConfig = require(Config:WaitForChild("PetConfig"))

local DataService = require(script.Parent:WaitForChild("DataService"))
local RateLimit = require(script.Parent:WaitForChild("Core"):WaitForChild("RateLimit"))
local PetModels = script.Parent:WaitForChild("PetModels")

-- Non-gameplay constants.
local PETS_FOLDER_NAME = "Pets" -- Workspace folder holding every spawned pet
local MAX_UID_LENGTH = 64 -- a GUID is 36 characters; anything longer is junk
local ALIGN_MAX_FORCE = 1e6 -- "strong enough to always win"; speed is capped by MaxVelocity
local ALIGN_RESPONSIVENESS = 25 -- how snappily the goal is chased (physics tuning, not balance)
local GROUND_RAY_UP = 8 -- the ground ray starts this far above the goal...
local GROUND_RAY_LENGTH = 40 -- ...and looks this far down
local ATTACK_SLACK = 1 -- studs: a pet parked at its range still counts as in range
local RANGED_HIT_SOUND = "" -- no EffectsConfig sound for bolts yet: sparks only

type PetDef = PetConfig.PetDef

-- One spawned pet (one life of it: a respawn is a new record).
type ActivePet = {
	uid: string,
	def: PetDef,
	owner: Player,
	model: Model,
	root: BasePart,
	align: AlignPosition,
	orient: AlignOrientation,
	level: number,
	damage: number,
	maxHealth: number,
	health: number,
	nextAttackAt: number,
	alive: boolean,
}

-- Per player: their character's root and their spawned pets.
type Owner = {
	player: Player,
	root: BasePart?, -- nil while dead / no character
	pets: { [string]: ActivePet }, -- uid -> spawned pet
	commandTarget: Model?, -- set by R; nil = default targeting
}

local PetService = {}

local owners: { [Player]: Owner } = {}
local petByModel: { [Model]: ActivePet } = {}
local petsFolder: Folder

local limiters: { [string]: RateLimit.Limiter } = {
	RequestPetInventory = RateLimit.new(NetConfig.RateLimit.RequestPetInventory),
	RequestEquipPet = RateLimit.new(NetConfig.RateLimit.RequestEquipPet),
	RequestPetCommand = RateLimit.new(NetConfig.RateLimit.RequestPetCommand),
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

local function getOwner(player: Player): Owner
	local owner = owners[player]
	if not owner then
		owner = { player = player, root = nil, pets = {}, commandTarget = nil }
		owners[player] = owner
	end
	return owner
end

local function flat(v: Vector3): Vector3
	return Vector3.new(v.X, 0, v.Z)
end

---------------------------------------------------------------------------------------
-- Enemies
---------------------------------------------------------------------------------------

-- The enemy's root part if `model` is a living enemy in the world, else nil.
local function enemyRoot(model: Model): BasePart?
	if not CollectionService:HasTag(model, Tags.Enemy) or not model:IsDescendantOf(Workspace) then
		return nil
	end
	local humanoid = model:FindFirstChildOfClass("Humanoid")
	local root = model:FindFirstChild("HumanoidRootPart")
	if humanoid and humanoid.Health > 0 and root and root:IsA("BasePart") then
		return root
	end
	return nil
end

-- The living enemy closest to `position`, within `range` studs.
local function closestEnemy(position: Vector3, range: number): Model?
	local best: Model? = nil
	local bestDistance = range
	for _, instance in CollectionService:GetTagged(Tags.Enemy) do
		if instance:IsA("Model") then
			local root = enemyRoot(instance)
			if root then
				local distance = (root.Position - position).Magnitude
				if distance <= bestDistance then
					best = instance
					bestDistance = distance
				end
			end
		end
	end
	return best
end

---------------------------------------------------------------------------------------
-- Inventory (saved data) and what the owner's client sees
---------------------------------------------------------------------------------------

local function sendInventory(player: Player)
	local data = DataService.get(player)
	if not data then
		return
	end
	local entries: { PetRules.InventoryEntry } = {}
	for uid, record in data.OwnedPets do
		table.insert(entries, {
			Uid = uid,
			Id = record.Id,
			Xp = record.Xp,
			Equipped = table.find(data.EquippedPets, uid) ~= nil,
		})
	end
	Net.PetInventory:FireClient(player, entries)
end

-- Gives a new pet of type `id` to the player's saved data. Returns its uid.
-- (Eggs in M6 will call this too.)
function PetService.grantPet(player: Player, id: string): string?
	local data = DataService.get(player)
	if not data or not PetConfig.Pets[id] then
		return nil
	end
	-- A GUID ("globally unique id") is practically guaranteed never to repeat.
	local uid = HttpService:GenerateGUID(false)
	data.OwnedPets[uid] = { Id = id, Xp = 0 }
	return uid
end

---------------------------------------------------------------------------------------
-- Spawning and despawning
---------------------------------------------------------------------------------------

local function despawn(pet: ActivePet)
	if not pet.alive then
		return
	end
	pet.alive = false
	petByModel[pet.model] = nil
	local owner = owners[pet.owner]
	if owner and owner.pets[pet.uid] == pet then
		owner.pets[pet.uid] = nil
	end
	pet.model:Destroy()
end

local function despawnAll(owner: Owner)
	for _, pet in owner.pets do
		despawn(pet)
	end
end

local function applyLevel(pet: ActivePet, xp: number)
	pet.level = PetRules.levelForXp(xp, PetConfig.XpForLevel)
	local stats = PetRules.statsFor(pet.def, pet.level)
	pet.damage = stats.Damage
	pet.maxHealth = stats.MaxHealth
	pet.health = stats.MaxHealth -- spawning or levelling up heals to full
	pet.model:SetAttribute("Level", pet.level)
	pet.model:SetAttribute("MaxHealth", pet.maxHealth)
	pet.model:SetAttribute("Health", pet.health)
end

local function spawnPet(owner: Owner, uid: string)
	local data = DataService.get(owner.player)
	local root = owner.root
	if not data or not root or owner.pets[uid] then
		return -- no data yet, no character, or already out
	end
	local record = data.OwnedPets[uid]
	local def: PetDef? = if record then PetConfig.Pets[record.Id] else nil
	if not (record and def) then
		warn(`[PetService] {owner.player.Name} has equipped an unknown pet {uid}`)
		return
	end
	local template = PetModels:FindFirstChild(def.Model)
	if not (template and template:IsA("Model")) then
		warn(`[PetService] no model "{def.Model}" in PetModels`)
		return
	end

	local model = template:Clone()
	local petRoot = model:FindFirstChild("Root")
	if not (petRoot and petRoot:IsA("BasePart")) then
		warn(`[PetService] pet model "{def.Model}" has no part named Root`)
		model:Destroy()
		return
	end
	model.Name = def.DisplayName
	model.PrimaryPart = petRoot
	-- Glue every other part to Root (they're placed around it in the model file).
	for _, part in model:GetDescendants() do
		if part:IsA("BasePart") and part ~= petRoot then
			local weld = Instance.new("WeldConstraint")
			weld.Part0 = petRoot
			weld.Part1 = part
			weld.Parent = part
		end
	end

	-- The physics "movers". OneAttachment mode = pull this attachment to a world goal
	-- (align.Position / orient.CFrame), which is all a floating pet needs.
	local attachment = Instance.new("Attachment")
	attachment.Parent = petRoot
	local align = Instance.new("AlignPosition")
	align.Mode = Enum.PositionAlignmentMode.OneAttachment
	align.Attachment0 = attachment
	align.MaxForce = ALIGN_MAX_FORCE
	align.MaxVelocity = PetConfig.MoveSpeed
	align.Responsiveness = ALIGN_RESPONSIVENESS
	align.Parent = petRoot
	local orient = Instance.new("AlignOrientation")
	orient.Mode = Enum.OrientationAlignmentMode.OneAttachment
	orient.Attachment0 = attachment
	orient.MaxTorque = ALIGN_MAX_FORCE
	orient.Responsiveness = ALIGN_RESPONSIVENESS
	orient.Parent = petRoot

	local pet: ActivePet = {
		uid = uid,
		def = def,
		owner = owner.player,
		model = model,
		root = petRoot,
		align = align,
		orient = orient,
		level = 1,
		damage = 0,
		maxHealth = 1,
		health = 1,
		nextAttackAt = 0,
		alive = true,
	}
	-- Read by the client for the name tag and health bar.
	model:SetAttribute("PetName", def.DisplayName)
	model:SetAttribute("OwnerId", owner.player.UserId)
	applyLevel(pet, record.Xp)

	-- Start right behind the player, then hand it to physics.
	local start = root.CFrame * CFrame.new(0, PetConfig.HoverHeight, PetConfig.FollowDistance)
	model:PivotTo(start)
	align.Position = start.Position
	orient.CFrame = root.CFrame.Rotation
	model.Parent = petsFolder
	-- The server simulates pets, so they move the same for everyone and a client can't
	-- drag them around. (Allowed only once the parts are in Workspace.)
	petRoot:SetNetworkOwner(nil)
	CollectionService:AddTag(model, Tags.Pet)

	owner.pets[uid] = pet
	petByModel[model] = pet
end

-- Makes the spawned pets match the saved equipped list.
local function syncSpawned(owner: Owner)
	local data = DataService.get(owner.player)
	if not data then
		return
	end
	for uid, pet in owner.pets do
		if not table.find(data.EquippedPets, uid) then
			despawn(pet)
		end
	end
	for _, uid in data.EquippedPets do
		spawnPet(owner, uid)
	end
end

---------------------------------------------------------------------------------------
-- Health, death, XP
---------------------------------------------------------------------------------------

local function onPetKilled(pet: ActivePet)
	local owner = owners[pet.owner]
	local uid = pet.uid
	despawn(pet)
	-- Outside a stage a dead pet comes back after a while (M4 will keep it dead for the
	-- rest of a stage instead). Only if it's still equipped and nothing respawned it.
	task.delay(PetConfig.RespawnDelay, function()
		if owner and owners[owner.player] == owner then
			local data = DataService.get(owner.player)
			if data and table.find(data.EquippedPets, uid) then
				spawnPet(owner, uid)
			end
		end
	end)
end

-- Hurts a spawned pet. For enemies (and the training dummy). Returns true if it died.
function PetService.damage(model: Model, amount: number): boolean
	local pet = petByModel[model]
	if not pet or not pet.alive or not (amount > 0) then
		return false
	end
	pet.health = math.max(pet.health - amount, 0)
	model:SetAttribute("Health", pet.health)
	if pet.health <= 0 then
		onPetKilled(pet)
		return true
	end
	return false
end

local function grantXp(pet: ActivePet, amount: number)
	local data = DataService.get(pet.owner)
	local record = if data then data.OwnedPets[pet.uid] else nil
	if not record then
		return
	end
	local maxXp = PetConfig.XpForLevel[#PetConfig.XpForLevel]
	-- Capped at max level, so the saved number doesn't grow forever.
	record.Xp = math.min(record.Xp + amount, maxXp)
	if pet.alive and PetRules.levelForXp(record.Xp, PetConfig.XpForLevel) ~= pet.level then
		applyLevel(pet, record.Xp)
	end
	sendInventory(pet.owner)
end

---------------------------------------------------------------------------------------
-- Every frame: targets, movement, attacks
---------------------------------------------------------------------------------------

local function attack(pet: ActivePet, target: Model, targetRoot: BasePart)
	local humanoid = target:FindFirstChildOfClass("Humanoid")
	if not humanoid or humanoid.Health <= 0 then
		return
	end
	local before = humanoid.Health
	humanoid:TakeDamage(pet.damage)
	if before > 0 and humanoid.Health <= 0 then
		grantXp(pet, PetConfig.XpPerKill) -- this pet landed the killing blow
	end

	local from = pet.root.Position
	if pet.def.Kind == "Ranged" then
		Net.PetShot:FireAllClients(from, targetRoot.Position)
		Net.HitEffect:FireAllClients(targetRoot.Position, RANGED_HIT_SOUND)
	else
		local toward = flat(targetRoot.Position - from)
		local contact = if toward.Magnitude > 1e-3 then targetRoot.Position - toward.Unit * 1.2 else targetRoot.Position
		Net.HitEffect:FireAllClients(contact, AttackConfig.HitSound)
	end
	-- Enemies are animated by the server (no client owns them).
	playCosmetic("petHitFlinch", function()
		Animations.playReaction(target, "Flinch")
	end)
end

-- The point `distance` studs from `targetPos`, on the pet's side of the target.
local function parkingSpot(petPos: Vector3, targetPos: Vector3, playerPos: Vector3, distance: number): Vector3
	local away = flat(petPos - targetPos)
	if away.Magnitude < 1e-3 then
		away = flat(playerPos - targetPos) -- pet exactly on top: approach from the player's side
	end
	if away.Magnitude < 1e-3 then
		away = Vector3.new(0, 0, 1)
	end
	return targetPos + away.Unit * distance
end

local function update()
	local t = now()
	local folderChildren = petsFolder:GetChildren()
	if #folderChildren == 0 then
		return
	end

	-- One ray filter for this frame: pets, characters and enemies are not "ground",
	-- or a pet would float on top of someone's head.
	local ignore: { Instance } = { petsFolder }
	for _, player in Players:GetPlayers() do
		if player.Character then
			table.insert(ignore, player.Character)
		end
	end
	for _, enemy in CollectionService:GetTagged(Tags.Enemy) do
		table.insert(ignore, enemy)
	end
	local rayParams = RaycastParams.new()
	rayParams.FilterType = Enum.RaycastFilterType.Exclude
	rayParams.FilterDescendantsInstances = ignore

	local function hover(point: Vector3, fallbackY: number): Vector3
		local hit = Workspace:Raycast(
			point + Vector3.new(0, GROUND_RAY_UP, 0),
			Vector3.new(0, -GROUND_RAY_LENGTH, 0),
			rayParams
		)
		local groundY = if hit then hit.Position.Y else fallbackY
		return Vector3.new(point.X, groundY + PetConfig.HoverHeight, point.Z)
	end

	for _, owner in owners do
		local playerRoot = owner.root
		if not playerRoot or next(owner.pets) == nil then
			continue
		end
		local playerPos = playerRoot.Position
		-- The player's feet, roughly: the fallback "ground" when a ray finds nothing.
		local floorY = playerPos.Y - 3

		-- R target first, while it's alive and within the leash; else the default target.
		local target: Model? = nil
		local command = owner.commandTarget
		if command then
			local root = enemyRoot(command)
			if root and (root.Position - playerPos).Magnitude <= PetConfig.LeashRange then
				target = command
			else
				owner.commandTarget = nil -- dead or too far: back to default targeting
			end
		end
		if not target then
			target = closestEnemy(playerPos, PetConfig.AggroRange)
		end
		local targetRoot = if target then enemyRoot(target) else nil

		-- Follow slots in equip order, so pets don't swap places every frame.
		local data = DataService.get(owner.player)
		local order: { string } = if data then data.EquippedPets else {}
		local count = 0
		for _ in owner.pets do
			count += 1
		end
		local slot = 0
		for _, uid in order do
			local pet = owner.pets[uid]
			if not pet then
				continue
			end
			slot += 1
			local petPos = pet.root.Position

			if target and targetRoot then
				local fraction = if pet.def.Kind == "Ranged"
					then PetConfig.RangedParkFraction
					else PetConfig.MeleeParkFraction
				local spot = parkingSpot(petPos, targetRoot.Position, playerPos, pet.def.AttackRange * fraction)
				pet.align.Position = hover(spot, targetRoot.Position.Y - 3)
				local look = flat(targetRoot.Position - petPos)
				if look.Magnitude > 1e-3 then
					pet.orient.CFrame = CFrame.lookAt(Vector3.zero, look)
				end
				-- Range is measured flat: the pet floats, the enemy stands.
				local distance = flat(targetRoot.Position - petPos).Magnitude
				if distance <= pet.def.AttackRange + ATTACK_SLACK and t >= pet.nextAttackAt then
					pet.nextAttackAt = t + pet.def.AttackCooldown
					attack(pet, target, targetRoot)
				end
			else
				local right, back =
					PetRules.followOffset(slot, count, PetConfig.FollowDistance, PetConfig.FollowSpacing)
				-- Offsets are relative to where the player faces (+Z = behind in Roblox).
				local point = (playerRoot.CFrame * CFrame.new(right, 0, back)).Position
				pet.align.Position = hover(point, floorY)
				pet.orient.CFrame = playerRoot.CFrame.Rotation
			end
		end
	end
end

---------------------------------------------------------------------------------------
-- Players, characters, data
---------------------------------------------------------------------------------------

local function onCharacterAdded(player: Player, character: Model)
	local owner = getOwner(player)
	despawnAll(owner) -- a fresh life: pets come back fresh with it
	owner.root = nil
	owner.commandTarget = nil

	local humanoid = character:WaitForChild("Humanoid", 10)
	local root = character:WaitForChild("HumanoidRootPart", 10)
	if not (humanoid and humanoid:IsA("Humanoid") and root and root:IsA("BasePart")) then
		warn(`[PetService] {player.Name}'s character has no Humanoid/HumanoidRootPart`)
		return
	end
	if player.Character ~= character or owners[player] ~= owner then
		return -- respawned again or left while we waited
	end
	owner.root = root
	humanoid.Died:Connect(function()
		-- Pets leave with their player (and return with the next character).
		if owner.root == root then
			owner.root = nil
			despawnAll(owner)
		end
	end)
	syncSpawned(owner)
end

local function onDataLoaded(player: Player, data: DataService.PlayerData)
	if not data.StarterPetsGiven then
		data.StarterPetsGiven = true
		for i, id in PetConfig.StarterPets do
			local uid = PetService.grantPet(player, id)
			if uid and i == 1 then
				data.EquippedPets = PetRules.equip(data.EquippedPets, uid, data.PetSlots)
			end
		end
	end
	sendInventory(player)
	local owner = owners[player]
	if owner then
		syncSpawned(owner) -- the character may have spawned before the data loaded
	end
end

local function allowed(player: Player, name: string): boolean
	return RateLimit.allow(limiters[name], player, os.clock())
end

function PetService.init()
	local folder = Instance.new("Folder")
	folder.Name = PETS_FOLDER_NAME
	folder.Parent = Workspace
	petsFolder = folder

	local function watch(player: Player)
		getOwner(player)
		player.CharacterAdded:Connect(function(character)
			onCharacterAdded(player, character)
		end)
		if player.Character then
			task.spawn(onCharacterAdded, player, player.Character)
		end
	end
	Players.PlayerAdded:Connect(watch)
	for _, player in Players:GetPlayers() do
		watch(player)
	end
	Players.PlayerRemoving:Connect(function(player)
		local owner = owners[player]
		if owner then
			despawnAll(owner)
			owners[player] = nil
		end
		for _, limiter in limiters do
			RateLimit.forget(limiter, player)
		end
	end)
	DataService.onLoaded(onDataLoaded)

	-- () "send me my pets": nothing to validate beyond the rate limit.
	Net.RequestPetInventory.OnServerEvent:Connect(function(player)
		if allowed(player, "RequestPetInventory") then
			sendInventory(player)
		end
	end)

	-- (uid: string, equip: boolean)
	Net.RequestEquipPet.OnServerEvent:Connect(function(player, uid: unknown, equip: unknown)
		-- Types first, then bounded string, then rate limit, then ownership.
		if typeof(uid) ~= "string" or typeof(equip) ~= "boolean" then
			return
		end
		if #uid > MAX_UID_LENGTH or utf8.len(uid) == nil then
			return
		end
		if not allowed(player, "RequestEquipPet") then
			return
		end
		local data = DataService.get(player)
		-- Indexing with a client string: the result may be nil, so check it.
		local record: DataService.PetRecord? = if data then data.OwnedPets[uid] else nil
		if not (data and record) then
			return
		end
		data.EquippedPets = if equip
			then PetRules.equip(data.EquippedPets, uid, data.PetSlots)
			else PetRules.unequip(data.EquippedPets, uid)
		local owner = owners[player]
		if owner then
			syncSpawned(owner)
		end
		sendInventory(player)
	end)

	-- (target: Model) R: "my pets attack this enemy".
	Net.RequestPetCommand.OnServerEvent:Connect(function(player, target: unknown)
		-- A real Instance, really a Model (a client can send look-alike tables).
		if typeof(target) ~= "Instance" or not target:IsA("Model") then
			return
		end
		if not allowed(player, "RequestPetCommand") then
			return
		end
		local owner = owners[player]
		local playerRoot = if owner then owner.root else nil
		-- enemyRoot checks it's tagged Enemy, in the world and alive.
		local root = enemyRoot(target)
		if not (owner and playerRoot and root) then
			return
		end
		-- Range from the SERVER's copy of the character.
		if (root.Position - playerRoot.Position).Magnitude > PetConfig.CommandRange then
			return
		end
		owner.commandTarget = target
	end)

	RunService.Heartbeat:Connect(update)
end

return PetService
