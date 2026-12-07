--!strict
--[[
	WaveConfig: the wave survival arena (EXPERIMENT, 2026-12-06; not final).

	A run: step on the arena pad in the hub -> countdown -> wave 1 -> pick a perk -> wave 2
	-> ... forever, each wave bigger and tougher, a boss every BossEvery waves. A downed
	player watches a teammate and comes back at the start of the next wave; the run ends
	when every member is down at once.

	Gold is earned per cleared wave, lives only inside the run (not saved) and buys
	pet revives. Perks are each player's own.
]]

-- Perk stats. Every perk adds to some of these; a player's totals start at 0.
-- Fractions are "+x%": Damage = 0.10 means +10% damage.
export type PerkStats = {
	Damage: number, -- gun damage
	FireRate: number, -- bullets per second
	ReloadSpeed: number, -- 0.15 = reloads take 1/1.15 of the time
	MagSize: number, -- extra bullets (a count, not a fraction)
	Spread: number, -- NEGATIVE = tighter (-0.15 = 15% less spread)
	Headshot: number, -- added to GunConfig.Rifle.HeadshotMultiplier
	PetDamage: number,
	PetHealth: number,
	Gold: number, -- gold earned per wave
	NthShot: number, -- extra damage multiplier on every NthShotEvery-th bullet (0 = off)
	KillHeal: number, -- health you regain per kill
	Pierce: number, -- enemies a bullet passes THROUGH (and still hits the next)
	KillExplode: number, -- damage of a blast where an enemy dies (0 = off)
}

export type Rarity = "Common" | "Rare" | "Epic" | "Legendary"

-- One thing the shop sells (2026-12-06). Kinds:
--   Stats      adds `Stats` (PerkStats keys) to your totals, like a perk; can be bought
--              again up to MaxBuys, each time for Price + PriceGrowth x (times bought)
--   Heal       heals you to full health
--   PerkCrate  an extra perk pick, Rare or better (ShopCrateWeights)
-- One wave enemy type: from which wave, how often (relative weight), Pack = how many come
-- together per draw (default 1), MaxPerWave = draw limit per wave (default none).
export type RosterEntry = { Id: string, FromWave: number, Weight: number, Pack: number?, MaxPerWave: number? }

export type ShopItemKind = "Stats" | "Heal" | "PerkCrate"
export type ShopItem = {
	Id: string,
	Name: string,
	Description: string,
	Kind: ShopItemKind,
	Price: number, -- gold
	PriceGrowth: number, -- gold added per earlier purchase of this item
	MaxBuys: number, -- per run
	Stats: { [string]: number }, -- Stats kind only ({} for the others)
}

export type PerkDef = {
	Name: string,
	Description: string, -- shown on the card
	Rarity: Rarity,
	Stats: { [string]: number }, -- PerkStats keys -> what this perk adds
}

local Perks: { [string]: PerkDef } = {
	-- Common
	Sharpened = {
		Name = "Sharpened Rounds",
		Description = "+10% gun damage",
		Rarity = "Common",
		Stats = { Damage = 0.10 },
	},
	QuickHands = {
		Name = "Quick Hands",
		Description = "+15% reload speed",
		Rarity = "Common",
		Stats = { ReloadSpeed = 0.15 },
	},
	ExtendedMag = {
		Name = "Extended Mag",
		Description = "+6 bullets per magazine",
		Rarity = "Common",
		Stats = { MagSize = 6 },
	},
	SteadyAim = {
		Name = "Steady Aim",
		Description = "15% less bullet spread",
		Rarity = "Common",
		Stats = { Spread = -0.15 },
	},
	PocketChange = {
		Name = "Pocket Change",
		Description = "+15% gold per wave",
		Rarity = "Common",
		Stats = { Gold = 0.15 },
	},
	-- Rare
	HairTrigger = {
		Name = "Hair Trigger",
		Description = "+20% fire rate",
		Rarity = "Rare",
		Stats = { FireRate = 0.20 },
	},
	PackLeader = {
		Name = "Pack Leader",
		Description = "Your pets deal +25% damage",
		Rarity = "Rare",
		Stats = { PetDamage = 0.25 },
	},
	ThickFur = {
		Name = "Thick Fur",
		Description = "Your pets get +30% health",
		Rarity = "Rare",
		Stats = { PetHealth = 0.30 },
	},
	EagleEye = {
		Name = "Eagle Eye",
		Description = "Headshots deal +0.5x more damage",
		Rarity = "Rare",
		Stats = { Headshot = 0.5 },
	},
	-- Epic
	FifthShot = {
		Name = "Fifth Shot",
		Description = "Every 5th bullet deals 3x damage",
		Rarity = "Epic",
		Stats = { NthShot = 2 }, -- 1 + 2 = 3x
	},
	VampireRounds = {
		Name = "Vampire Rounds",
		Description = "Each kill heals you 5 health",
		Rarity = "Epic",
		Stats = { KillHeal = 5 },
	},
	DrumMag = {
		Name = "Drum Mag",
		Description = "+15 bullets per magazine and +10% reload speed",
		Rarity = "Epic",
		Stats = { MagSize = 15, ReloadSpeed = 0.10 },
	},
	-- Legendary
	Piercing = {
		Name = "Piercing Rounds",
		Description = "Bullets pass through 2 enemies",
		Rarity = "Legendary",
		Stats = { Pierce = 2 },
	},
	VolatileKills = {
		Name = "Volatile Kills",
		Description = "Enemies you kill explode for 25 damage around them",
		Rarity = "Legendary",
		Stats = { KillExplode = 25 },
	},
	BulletStorm = {
		Name = "Bullet Storm",
		Description = "+40% fire rate and +20% gun damage",
		Rarity = "Legendary",
		Stats = { FireRate = 0.40, Damage = 0.20 },
	},
}

local WaveConfig = {
	StartCountdown = 5, -- seconds on the pad before the run starts
	PadHeight = 6, -- studs above the pad that still count as "on it"
	BusyNoticeInterval = 4, -- seconds between "a run is in progress" messages per player

	-- Waves. Enemy count for wave N = min(BaseEnemies + EnemiesPerWave * N, MaxEnemies).
	BaseEnemies = 4,
	EnemiesPerWave = 2,
	MaxEnemies = 30, -- past this, waves only get tougher, not bigger (server performance)
	HealthPerWave = 0.12, -- +12% enemy health for every wave after the first
	BossEvery = 5, -- every 5th wave adds the Stone Warden
	BossWaveEnemyFraction = 0.5, -- a boss wave has only this share of the normal enemies
	BossId = "Warden",
	-- Which enemies can appear, from which wave, and how often (relative weights).
	-- TEST 2026-12-06: the new enemies unlock early so a short run shows them all.
	Roster = {
		{ Id = "Brute", FromWave = 1, Weight = 5 },
		{ Id = "Nibbler", FromWave = 1, Weight = 4, Pack = 5 },
		{ Id = "Puffbat", FromWave = 2, Weight = 4 },
		{ Id = "Thornspitter", FromWave = 2, Weight = 3 },
		{ Id = "Caster", FromWave = 3, Weight = 3 },
		{ Id = "BlinkImp", FromWave = 3, Weight = 3 },
		{ Id = "Burrower", FromWave = 4, Weight = 3 },
		{ Id = "BloatTick", FromWave = 4, Weight = 3 },
		{ Id = "Glowmoth", FromWave = 5, Weight = 2 },
		-- From wave 6, not 4: its shout stuns pets, which costs gold in revives.
		{ Id = "Warcaller", FromWave = 6, Weight = 2 },
		{ Id = "MossGolem", FromWave = 6, Weight = 2 },
		{ Id = "HiveMother", FromWave = 7, Weight = 1, MaxPerWave = 1 }, -- mini-boss
	} :: { RosterEntry },
	-- Arena enemies notice players anywhere in the meadow (the dungeon's 70 is too short).
	EnemyAggroRange = 1000,
	-- Enemies attack a pet only if it's this many studs CLOSER than the nearest player,
	-- so pets get hit when they're in an enemy's face, not as the default target.
	PetTargetPenalty = 15,
	-- Enemies appear at the arena's spawn markers that are this far from every player.
	MinSpawnDistance = 40,
	MaxSpawnDistance = 160,
	FirstWaveDelay = 3, -- seconds after arriving before wave 1
	NextWaveDelay = 3, -- seconds between the perk pick ending and the next wave

	-- Gold (per player, per cleared wave): BaseGold + GoldPerWave * N, x (1 + Gold perks).
	BaseGold = 25,
	GoldPerWave = 5,
	ReviveCost = 60, -- gold to bring one fallen pet back

	-- Pets in the arena.
	PetHealthMultiplier = 1.5, -- tougher than in the dungeon (before Thick Fur perks)
	RecallCooldown = 5, -- seconds between G presses (stow / send out)

	-- Perk pick between waves.
	PerkChoices = 3,
	PerkPickTime = 30, -- seconds; then the best rarity offered is picked for you
	-- How likely each rarity is, per card (relative weights).
	RarityWeights = { Common = 60, Rare = 27, Epic = 10, Legendary = 3 },
	RarityOrder = { "Common", "Rare", "Epic", "Legendary" }, -- worst to best
	NthShotEvery = 5, -- the "Fifth Shot" perk's N
	KillExplodeRadius = 8, -- studs

	-- The shop: after every ShopEvery-th wave (the boss waves), once the perk pick is
	-- over, a merchant stall rises next to PlayerSpawn. Downed players come back for it.
	ShopEvery = 5,
	ShopTime = 40, -- seconds it stays open (everyone pressing Ready closes it sooner)
	ShopReadyCloseDelay = 2, -- seconds between "everyone's ready" and the next wave's countdown
	ShopReach = 16, -- studs from the stall a player must be to buy (checked by the server)
	-- Perk Crate card odds: never Common.
	ShopCrateWeights = { Common = 0, Rare = 70, Epic = 24, Legendary = 6 },
	-- Prices assume ~200 gold by the first shop (waves 1-5 pay 30+35+40+45+50).
	ShopItems = {
		{
			Id = "TuneUp",
			Name = "Rifle Tune-Up",
			Description = "+10% gun damage",
			Kind = "Stats",
			Price = 80,
			PriceGrowth = 40,
			MaxBuys = 5,
			Stats = { Damage = 0.10 },
		},
		{
			Id = "PetTreat",
			Name = "Pet Treat",
			Description = "+15% pet damage and health",
			Kind = "Stats",
			Price = 70,
			PriceGrowth = 35,
			MaxBuys = 5,
			Stats = { PetDamage = 0.15, PetHealth = 0.15 },
		},
		{
			Id = "MedKit",
			Name = "Med Kit",
			Description = "Heal to full health",
			Kind = "Heal",
			Price = 40,
			PriceGrowth = 0,
			MaxBuys = 99,
			Stats = {},
		},
		{
			Id = "PerkCrate",
			Name = "Perk Crate",
			Description = "Pick an extra perk: Rare or better",
			Kind = "PerkCrate",
			Price = 150,
			PriceGrowth = 75,
			MaxBuys = 3,
			Stats = {},
		},
	} :: { ShopItem },

	Perks = Perks,
}

return WaveConfig
