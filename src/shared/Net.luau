--!strict
--[[
	Net: every RemoteEvent in the game, declared once.

	A RemoteEvent is the only way the client and the server talk to each other.
	Naming rule: Request* = the client asks the server; everything else = the server tells clients.

	How it works:
	- On the SERVER, requiring this module creates a Folder "Remotes" in ReplicatedStorage
	  with one RemoteEvent per entry below.
	- On the CLIENT, requiring it waits (WaitForChild) for those same remotes to replicate.
	Both sides get the same typed table, so `Net.RequestSomething` autocompletes and
	type-checks, and no other file ever creates a remote or finds one by a string name.

	Adding a remote = adding one line to the table at the bottom, e.g.
	    RequestJump = remote("RequestJump"), -- () client asks to jump
	Every Request* handler on the server is rate-limited (see server/Core/RateLimit).
]]

local ReplicatedStorage = game:GetService("ReplicatedStorage")
local RunService = game:GetService("RunService")

local FOLDER_NAME = "Remotes"
local IS_SERVER = RunService:IsServer()

local folder: Instance
if IS_SERVER then
	folder = Instance.new("Folder")
	folder.Name = FOLDER_NAME
	-- Parented at the very end, once every remote exists, so a client can never see
	-- a half-filled folder.
else
	-- If this ever hangs, Studio prints "Infinite yield possible": the server Main
	-- script didn't run or didn't require Net.
	folder = ReplicatedStorage:WaitForChild(FOLDER_NAME)
end

local function remote(name: string): RemoteEvent
	if IS_SERVER then
		local r = Instance.new("RemoteEvent")
		r.Name = name
		r.Parent = folder
		return r
	end
	return folder:WaitForChild(name) :: RemoteEvent
end

-- Same as remote(), but an UnreliableRemoteEvent: may be dropped or arrive out of order,
-- in exchange for less network cost. Only for cosmetics where a missing one doesn't matter.
local function unreliable(name: string): UnreliableRemoteEvent
	if IS_SERVER then
		local r = Instance.new("UnreliableRemoteEvent")
		r.Name = name
		r.Parent = folder
		return r
	end
	return folder:WaitForChild(name) :: UnreliableRemoteEvent
end

local Net = {
	-- Client -> server (Request*). The client only says WHAT it pressed; the server decides
	-- whether it's allowed and what it hits, using its own state and Config.
	RequestM1 = remote("RequestM1"), -- () pressed attack
	RequestDash = remote("RequestDash"), -- () pressed dash (the client moves itself; the server grants i-frames)
	RequestSprint = remote("RequestSprint"), -- (held: boolean) started / stopped sprinting
	RequestPetInventory = remote("RequestPetInventory"), -- () send me my pets (menu opened / joined)
	RequestEquipPet = remote("RequestEquipPet"), -- (uid: string, equip: boolean) equip or unequip one pet
	RequestPetCommand = remote("RequestPetCommand"), -- (target: Model?) I locked onto this enemy (nil = unlocked): pets follow
	-- EXPERIMENTAL (ExperimentConfig.PetSkills): (slot: number) keys 1-N: fire the skill of
	-- my pet in equip slot N
	RequestPetSkill = remote("RequestPetSkill"),
	RequestLeaveRun = remote("RequestLeaveRun"), -- () results screen's "Back to hub" after a win
	-- EXPERIMENTAL (ExperimentConfig.Block / HeavyAttack):
	RequestBlock = remote("RequestBlock"), -- (held: boolean) started / stopped blocking
	RequestHeavy = remote("RequestHeavy"), -- (held: boolean) started charging / let go to swing
	-- EXPERIMENT: wave arena + rifle (WaveConfig / GunConfig):
	-- (origin: Vector3, direction: Vector3) I fired: my camera's position and the bullet's
	-- direction (spread already applied). The server checks it and finds what it hits.
	RequestFire = remote("RequestFire"),
	RequestReload = remote("RequestReload"), -- () reload my rifle
	RequestPickPerk = remote("RequestPickPerk"), -- (index: number) I picked card 1-3 of my perk offer
	RequestRevivePet = remote("RequestRevivePet"), -- (uid: string) spend gold to revive this fallen pet
	RequestRecallPets = remote("RequestRecallPets"), -- () G: stow my pets / send them out again
	RequestBuyItem = remote("RequestBuyItem"), -- (itemId: string) buy this at the shop stall
	RequestShopReady = remote("RequestShopReady"), -- () I'm done shopping: start the next wave sooner

	-- Server -> client
	ActionRejected = remote("ActionRejected"), -- (kind: string) the server refused an action the client predicted
	HitEffect = unreliable("HitEffect"), -- (position: Vector3, sound: string) sparks + sound, to everyone
	PetInventory = remote("PetInventory"), -- ({ PetEntry }) your pets changed (see PetService.inventoryFor)
	PetShot = unreliable("PetShot"), -- (from: Vector3, to: Vector3) a ranged pet fired: draw the bolt, to everyone
	Notify = remote("Notify"), -- (text: string) show a top-centre message ("Room 2 cleared!")
	-- (outcome: "Cleared" | "Died", stats: { Rooms, TotalRooms, Seconds, Coins, PetXp })
	-- your run ended: show the results / "YOU DIED" screen
	RunResult = remote("RunResult"),
	EnemyShot = unreliable("EnemyShot"), -- (from: Vector3, to: Vector3) a ranged enemy fired: draw its bolt
	-- (position: Vector3, radius: number, kind: "Shout" | "Blast" | "Parry" | "Block" |
	-- "Heavy") a shout, an elite's explosion, a parry/block or your heavy swing: draw the ring
	AreaRing = unreliable("AreaRing"),
	-- EXPERIMENTAL (ExperimentConfig, not final):
	DamageNumber = unreliable("DamageNumber"), -- (position: Vector3, amount: number, kind: string) to everyone
	-- (target: Model, kind: "Hit" | "Heavy" | "Stagger") YOUR hit landed: hit-stop + shake
	HitConfirm = unreliable("HitConfirm"),
	PerfectDodge = remote("PerfectDodge"), -- () you dashed through an attack: buff on, dash refreshed
	Parried = remote("Parried"), -- () you parried a hit: flash + "PARRY!" (ExperimentConfig.Block)
	-- (stunSeconds: number) an enemy parried your punch: you're stunned (ExperimentConfig.EnemyParry)
	GotParried = remote("GotParried"),
	-- (skillId: string, points: { Vector3 }, radius: number) a pet used its skill: draw a
	-- bolt through the points (pet first) and, if radius > 0, a burst ring at the last one
	PetSkillFx = unreliable("PetSkillFx"),
	-- EXPERIMENT: wave arena + rifle.
	-- (shooter: Player, from: Vector3, to: Vector3) a bullet's tracer, to everyone (the
	-- shooter skips their own: they drew it the moment they clicked)
	GunShot = unreliable("GunShot"),
	GunHit = unreliable("GunHit"), -- (kind: "Hit" | "Head" | "Kill") YOUR bullet landed: hitmarker
	-- (ammo: number, reloadingUntil: number) the server's view of your rifle; the client
	-- snaps its prediction to it (after a reload starts, or a refused shot)
	GunState = remote("GunState"),
	-- ({ Phase, Wave, EnemiesLeft, Gold, PhaseEndsAt, DeadPets = { { Uid, Name } },
	-- ReviveCost, Stowed, RecallReadyAt, Down, ShopPrices = { [itemId]: price, -1 = sold
	-- out }, Ready, ReadyCount, PartySize } | nil) your arena run's state; nil = you left it
	WaveState = remote("WaveState"),
	-- (offer: { string }?, endsAt: number) pick one of these perk ids before endsAt;
	-- nil offer = the pick is over (close the cards)
	PerkOffer = remote("PerkOffer"),
}

if IS_SERVER then
	folder.Parent = ReplicatedStorage
end

return Net
