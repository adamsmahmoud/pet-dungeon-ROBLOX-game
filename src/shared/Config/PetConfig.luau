--!strict
--[[
	PetConfig: every pet type and every tunable number of the pet system.

	Shared (not server-only) because the client needs the display names and kinds for the
	pets menu and health bars. Nothing here is secret: egg odds (M6) will go in
	server/Config instead, since everything in shared/ is downloaded by every player.

	Stats grow linearly with level:
	    Damage    = BaseDamage + DamagePerLevel * (level - 1)
	    MaxHealth = BaseHealth + HealthPerLevel * (level - 1)
	(Core/PetRules.statsFor does the maths, so it's tested in one place.)
]]

export type PetKind = "Melee" | "Ranged"

export type PetDef = {
	DisplayName: string,
	Kind: PetKind,
	Icon: string, -- its picture in the pets menu: an IconConfig.Images key (element icon for now)
	Model: string, -- name of the model in ServerScriptService.Server.PetModels
	BaseDamage: number,
	DamagePerLevel: number,
	BaseHealth: number,
	HealthPerLevel: number,
	AttackRange: number, -- studs: attacks when the target's centre is this close
	AttackCooldown: number, -- seconds between attacks
}

local Pets: { [string]: PetDef } = {
	EmberPup = {
		DisplayName = "Ember Pup",
		Kind = "Melee",
		Icon = "Fire",
		Model = "EmberPup",
		BaseDamage = 12,
		DamagePerLevel = 4,
		BaseHealth = 120,
		HealthPerLevel = 30,
		AttackRange = 5,
		AttackCooldown = 0.9,
	},
	Sparkwing = {
		DisplayName = "Sparkwing",
		Kind = "Ranged",
		Icon = "Lightning",
		Model = "Sparkwing",
		BaseDamage = 8,
		DamagePerLevel = 3,
		BaseHealth = 80,
		HealthPerLevel = 20,
		AttackRange = 28,
		AttackCooldown = 1.2,
	},
}

local PetConfig = {
	Pets = Pets,

	-- Pet ids every new save starts with. The FIRST one is equipped automatically.
	StarterPets = { "EmberPup", "Sparkwing" },

	-- Levels: total XP needed to REACH each level (index = level). Length = max level.
	XpForLevel = { 0, 50, 150, 300, 500 },
	XpPerKill = 25, -- XP for the pet that lands the killing blow

	-- Targeting. Default target = the living enemy closest to the PLAYER (design decision).
	AggroRange = 40, -- studs from the player: enemies further away are ignored
	LeashRange = 60, -- studs from the player: a pet past this drops its target and returns
	-- R command: sends pets at the locked-on target. Same reach as lock-on itself,
	-- plus a little slack for the target moving while the request travels.
	CommandRange = 65,

	-- Death: outside a stage a killed pet comes back after this long. Inside a stage it
	-- stays gone until the run ends (PetService.setInStage).
	RespawnDelay = 8,

	-- Floating follow (placeholder movement, to be revisited).
	MoveSpeed = 34, -- studs/s, above sprint speed (26) so pets keep up
	HoverHeight = 2.5, -- studs above the ground under the pet
	FollowDistance = 5, -- studs behind the player
	FollowSpacing = 4, -- studs between pets side by side
	-- How close to a melee target a melee pet parks, as a fraction of its AttackRange,
	-- and how close a ranged pet keeps, as a fraction of its AttackRange.
	MeleeParkFraction = 0.6,
	RangedParkFraction = 0.75,
}

return PetConfig
