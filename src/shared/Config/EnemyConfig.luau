--!strict
--[[
	EnemyConfig: every enemy type and every tunable number of enemy AI.

	Difficulty target (user, 2026-12-04): hard work for the player, but a level-1 pet must
	not be wiped instantly. Rough maths at level 1, solo, 1 pet:
	  - Your damage: Ember Pup ~13/s + your M1s ~14/s = ~27/s, so a Brute (110 HP) dies in ~4 s.
	  - Their damage: one Brute ~6/s on whoever it targets (12 per 0.5 + 1.4 s) plus a
	    15-damage dash every ~6 s. Two Brutes on an Ember Pup (120 HP) kill it in ~9 s
	    (too harsh for room 1 in playtest, so room 1 has one Brute), and a dead pet is gone
	    for the rest of the stage, so you must keep enemies off it.
	Each type has one "make the player work" trick:
	  - Brute dashes across the gap: walking away doesn't save you, dashing out (i-frames)
	    or killing it does.
	  - Hex Caster shoots from range and backs off when you close in.
	  - Warcaller shouts to stun every pet near it: pull it away from your pets first.
	Every attack is TELEGRAPHED (the enemy glows for its wind-up), so it's always fair:
	white = attack, orange = dash, yellow = shout.

	The boss (M5), the Stone Warden, guards the room after Room 5. Its big attacks show
	a GLOWING RED SHAPE ON THE GROUND during the wind-up, and dash i-frames don't help
	against them (design decisions): walk out of the red. At half health it enrages
	(faster, shorter wind-ups) and starts calling Brutes. Rough maths, solo level 1:
	1400 HP at ~27/s = ~50 s of pure damage, so a 1-2 minute fight with dodging.

	Times are seconds, distances studs (flat, ignoring height), speeds studs/second.
	Colours and Scale are the enemy's look; they live here because they're part of what
	makes each type recognisable, not UI styling.
]]

export type EnemyKind = "Melee" | "Ranged"

export type DashSpec = {
	MinRange: number, -- only dashes when its target is at least this far...
	MaxRange: number, -- ...and at most this far
	Windup: number, -- glows orange this long before lunging
	Speed: number,
	Duration: number, -- Speed x Duration = how far it lunges
	Cooldown: number, -- after the dash ends
	Damage: number, -- dealt if it ends the dash next to its target
}

export type ShoutSpec = {
	Radius: number, -- pets inside this radius get stunned
	Windup: number, -- glows yellow this long before the shout lands
	StunDuration: number, -- stunned pets can't move or attack for this long
	Cooldown: number,
}

-- Red circle around the boss; everything inside when it lands is hit.
export type SlamSpec = {
	Trigger: number, -- slams when its target is this close
	Radius: number, -- the red circle (bigger than Trigger, so you must really move)
	Windup: number,
	Damage: number,
	Cooldown: number,
}

-- Red strip from the boss towards its target; everything inside when it ends is hit,
-- then the boss charges down the strip.
export type ChargeSpec = {
	MinRange: number, -- charges at targets between these distances
	MaxRange: number,
	Length: number, -- the strip
	Width: number,
	Windup: number,
	Speed: number, -- studs/s of the charge itself (Length / Speed = how long it runs)
	Damage: number,
	Cooldown: number,
}

export type SummonSpec = {
	Adds: { string }, -- enemy types called each time (EnemyConfig.Enemies keys)
	MaxAdds: number, -- no summon while this many adds are alive
	Windup: number,
	Cooldown: number,
	Spread: number, -- studs from the boss the adds appear
}

export type BossSpec = {
	ModelScale: number, -- the whole rig is scaled by this after it's built (Model:ScaleTo)
	Slam: SlamSpec,
	Charge: ChargeSpec,
	Summon: SummonSpec,
	EnrageAt: number, -- fraction of max health: phase 2 at or below this
	-- Phase 2 multipliers (like a Swift elite's).
	EnragedWalkSpeed: number,
	EnragedWindup: number,
	EnragedCooldown: number,
}

export type EnemyDef = {
	DisplayName: string,
	Kind: EnemyKind,
	Color: Color3,
	Scale: number, -- body size (1 = a normal character)
	MaxHealth: number, -- solo; more players scale it (HealthPerExtraPlayer)
	WalkSpeed: number, -- players walk at 16 and sprint at 26, so they can kite
	AggroRange: number, -- notices players and pets this close
	Damage: number,
	AttackRange: number,
	AttackWindup: number, -- glows white this long before the hit/shot lands
	AttackCooldown: number, -- after the hit/shot lands
	RetreatDistance: number?, -- ranged only: backs off from targets closer than this
	Dash: DashSpec?,
	Shout: ShoutSpec?,
	Boss: BossSpec?, -- only the boss: replaces the normal AI with the boss's
}

local Enemies: { [string]: EnemyDef } = {
	Brute = {
		DisplayName = "Brute",
		Kind = "Melee",
		Color = Color3.fromRGB(170, 60, 50),
		Scale = 1.15,
		MaxHealth = 110,
		WalkSpeed = 13,
		AggroRange = 70,
		Damage = 12,
		AttackRange = 5.5,
		AttackWindup = 0.5,
		AttackCooldown = 1.4,
		Dash = {
			MinRange = 12,
			MaxRange = 32,
			Windup = 0.45,
			Speed = 70,
			Duration = 0.3, -- ~21 studs
			Cooldown = 5,
			Damage = 15,
		},
	},
	Caster = {
		DisplayName = "Hex Caster",
		Kind = "Ranged",
		Color = Color3.fromRGB(110, 60, 170),
		Scale = 1,
		MaxHealth = 70,
		WalkSpeed = 12,
		AggroRange = 70,
		Damage = 9,
		AttackRange = 34,
		AttackWindup = 0.8,
		AttackCooldown = 1.8,
		RetreatDistance = 14,
	},
	Warcaller = {
		DisplayName = "Warcaller",
		Kind = "Melee",
		Color = Color3.fromRGB(200, 160, 40),
		Scale = 1.25,
		MaxHealth = 160,
		WalkSpeed = 11,
		AggroRange = 70,
		Damage = 10,
		AttackRange = 5.5,
		AttackWindup = 0.6,
		AttackCooldown = 1.6,
		Shout = {
			Radius = 24,
			Windup = 0.9,
			StunDuration = 2.5,
			Cooldown = 9,
		},
	},
	-- M5 boss. Its punch is a normal white-glow attack (dashable); Slam and Charge are red.
	Warden = {
		DisplayName = "Stone Warden",
		Kind = "Melee",
		Color = Color3.fromRGB(120, 128, 145),
		Scale = 1,
		MaxHealth = 1400,
		WalkSpeed = 10,
		AggroRange = 120,
		Damage = 18,
		AttackRange = 9, -- it's huge: its punch reaches far
		AttackWindup = 0.8,
		AttackCooldown = 1.6,
		Boss = {
			ModelScale = 2.5,
			Slam = { Trigger = 12, Radius = 16, Windup = 1.3, Damage = 30, Cooldown = 6 },
			Charge = {
				MinRange = 18,
				MaxRange = 55,
				Length = 45,
				Width = 10,
				Windup = 1.2,
				Speed = 90, -- 45 studs in 0.5 s
				Damage = 25,
				Cooldown = 8,
			},
			Summon = { Adds = { "Brute", "Brute" }, MaxAdds = 3, Windup = 1, Cooldown = 25, Spread = 10 },
			EnrageAt = 0.5,
			EnragedWalkSpeed = 1.3,
			EnragedWindup = 0.8,
			EnragedCooldown = 0.75,
		},
	},
}

local EnemyConfig = {
	Enemies = Enemies,

	ThinkInterval = 0.15, -- seconds between AI decisions (not every frame: saves server work)
	SpawnGrace = 1.5, -- no attacks, dashes or shouts this long after spawning
	-- A melee hit/dash lands if the target is still within AttackRange + this when the
	-- wind-up ends; step further away during the glow and it misses.
	MeleeReachSlack = 1.5,
	-- A ranged shot lands if the target is within AttackRange x this when it fires.
	RangedReachFactor = 1.25,
	DashStopDistance = 3, -- a dash ends early when a character is this close ahead
	HealthPerExtraPlayer = 0.6, -- +60% enemy health per extra party member
	CorpseTime = 2, -- seconds a dead enemy stays before it's removed
	HitSound = "Punch", -- EffectsConfig.Sounds key for melee hits and dashes
}

return EnemyConfig
