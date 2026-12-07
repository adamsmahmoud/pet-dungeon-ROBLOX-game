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

-- EXPERIMENT wave enemies (2026-12-06, a test, not final): each has at most ONE special
-- move. One flat type for all of them; the comment says which kind reads which field.
--   Beam    red strip towards the target, then everything in it is hit (Moss Golem).
--           Length, Width, Damage. Red = dash i-frames don't help.
--   Blink   vanishes and reappears BehindDistance studs behind its target, then attacks.
--   Burrow  digs in (can't be shot or targeted), a red circle (Radius) appears under its
--           target for Warn seconds, then it bursts out there for Damage. Travel = time
--           underground before the red circle shows.
--   Shield  gives every other enemy within Radius a shield of Amount x its max health.
--   Summon  calls Adds around itself (Spread studs) while it has fewer than MaxAdds out.
export type SpecialKind = "Beam" | "Blink" | "Burrow" | "Shield" | "Summon"
export type SpecialSpec = {
	Kind: SpecialKind,
	MinRange: number, -- used only when its target is between these distances
	MaxRange: number,
	Windup: number,
	Cooldown: number,
	Length: number?,
	Width: number?,
	Damage: number?,
	Radius: number?,
	BehindDistance: number?,
	Travel: number?,
	Warn: number?,
	Amount: number?,
	Adds: { string }?,
	MaxAdds: number?,
	Spread: number?,
}

-- A ranged enemy with a Projectile fires a slow, visible thorn instead of an instant
-- bolt. It flies straight at where the target was, can be dodged and SHOT DOWN.
export type ProjectileSpec = {
	Speed: number, -- studs/s
	HitRadius: number, -- hits a player/pet whose centre is this close to the thorn
	MaxDistance: number, -- gone after flying this far
}

-- Becomes `Count` enemies of type `Id` when it dies (Bloat Tick).
export type SplitSpec = { Id: string, Count: number }

-- Extra look on top of the tinted blocky body (cosmetic, but part of what makes a type
-- recognisable). Hover = studs it floats above the ground (flyers): it's still a walking
-- Humanoid, just with a tall HipHeight, so bullets and pets reach it in the air.
export type LookSpec = {
	Hover: number?,
	Wings: boolean?, -- two wings the clients flap (EffectsController)
	WidthScale: number?, -- times its body width (a fat Bloat Tick)
	-- A glowing crystal on its back: a weak point. Bullets that hit it count as a headshot
	-- for damage, skip BodyArmor, and build stagger much faster (GunConfig.Stagger).
	Crystal: boolean?,
	Light: Color3?, -- a glow around it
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
	-- EXPERIMENT wave enemies (see the types above):
	Special: SpecialSpec?,
	Projectile: ProjectileSpec?,
	SplitInto: SplitSpec?,
	Look: LookSpec?,
	-- Fraction of BULLET damage blocked unless the bullet hits the weak point (Look.Crystal):
	-- 0.75 = body shots deal only 25%. Pets' hits ignore it (they can't aim).
	BodyArmor: number?,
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
		-- Playtest 2026-12-06: a glowing core on its back. Shooting it is the real way to
		-- stagger the boss; body shots still build stagger, just slowly (GunConfig.Stagger).
		Look = { Crystal = true },
	},

	-- EXPERIMENT wave enemies (2026-12-06): a TEST of the user's picks, not final.
	-- Numbers assume the rifle's ~112 damage/s (14 x 8): a Nibbler dies to 2 bullets, a
	-- Moss Golem takes ~3.3 s of steady fire on its crystal, ~20 s on its armoured body.
	Nibbler = { -- swarm fodder: comes in packs (WaveConfig Roster Pack)
		DisplayName = "Nibbler",
		Kind = "Melee",
		Color = Color3.fromRGB(205, 170, 120),
		Scale = 0.6,
		MaxHealth = 22,
		WalkSpeed = 19, -- faster than you walk: you have to shoot them, not outrun them
		AggroRange = 70,
		Damage = 4,
		AttackRange = 4,
		AttackWindup = 0.35,
		AttackCooldown = 1,
	},
	Puffbat = { -- fast flyer that swoops in (its Dash is the swoop)
		DisplayName = "Puffbat",
		Kind = "Melee",
		Color = Color3.fromRGB(185, 110, 200),
		Scale = 0.7,
		MaxHealth = 30,
		WalkSpeed = 17,
		AggroRange = 70,
		Damage = 7,
		AttackRange = 5,
		AttackWindup = 0.4,
		AttackCooldown = 1.6,
		Dash = { MinRange = 8, MaxRange = 28, Windup = 0.5, Speed = 55, Duration = 0.35, Cooldown = 4, Damage = 9 },
		Look = { Hover = 6, Wings = true },
	},
	Thornspitter = { -- slow thorns you can dodge or shoot down
		DisplayName = "Thornspitter",
		Kind = "Ranged",
		Color = Color3.fromRGB(90, 150, 60),
		Scale = 0.9,
		MaxHealth = 60,
		WalkSpeed = 11,
		AggroRange = 70,
		Damage = 10,
		AttackRange = 45,
		AttackWindup = 0.7,
		AttackCooldown = 2.2,
		RetreatDistance = 18,
		Projectile = { Speed = 32, HitRadius = 2.5, MaxDistance = 70 },
	},
	MossGolem = { -- slow tank: charged beam, crystal weak point on its back
		DisplayName = "Moss Golem",
		Kind = "Melee",
		Color = Color3.fromRGB(80, 110, 70),
		Scale = 1.6,
		-- Playtest 2026-12-06: too easy, shooting it anywhere worked. Now armoured (body
		-- shots deal 25%), tougher and hits harder: flank it (or let pets hold its
		-- attention) and shoot the crystal. Was: 420 health, speed 8, 16 damage, 1.8 s
		-- cooldown, beam 24 damage every 7 s.
		MaxHealth = 550,
		WalkSpeed = 10,
		AggroRange = 70,
		Damage = 24,
		AttackRange = 7,
		AttackWindup = 0.9,
		AttackCooldown = 1.4,
		Special = {
			Kind = "Beam",
			MinRange = 10,
			MaxRange = 45,
			Windup = 1.2,
			Cooldown = 5,
			Length = 50,
			Width = 5,
			Damage = 35,
		},
		Look = { Crystal = true },
		BodyArmor = 0.75,
	},
	BlinkImp = { -- teleports behind you, then strikes
		DisplayName = "Blink Imp",
		Kind = "Melee",
		Color = Color3.fromRGB(150, 35, 45),
		Scale = 0.85,
		MaxHealth = 55,
		WalkSpeed = 14,
		AggroRange = 70,
		Damage = 11,
		AttackRange = 5,
		AttackWindup = 0.5, -- after a blink: your window to turn and shoot or dash
		AttackCooldown = 1.4,
		Special = { Kind = "Blink", MinRange = 12, MaxRange = 80, Windup = 0.4, Cooldown = 6, BehindDistance = 4 },
	},
	Glowmoth = { -- flying support: shields its allies, keeps its distance
		DisplayName = "Glowmoth",
		Kind = "Ranged",
		Color = Color3.fromRGB(240, 220, 140),
		Scale = 0.8,
		MaxHealth = 45,
		WalkSpeed = 13,
		AggroRange = 70,
		Damage = 5,
		AttackRange = 35,
		AttackWindup = 0.6,
		AttackCooldown = 2,
		RetreatDistance = 22,
		Special = {
			Kind = "Shield",
			MinRange = 0,
			MaxRange = 1000,
			Windup = 0.9,
			Cooldown = 9,
			Radius = 22,
			Amount = 0.4,
		},
		Look = { Hover = 8, Wings = true, Light = Color3.fromRGB(255, 240, 160) },
	},
	BloatTick = { -- splits into 3 Ticklings when it dies
		DisplayName = "Bloat Tick",
		Kind = "Melee",
		Color = Color3.fromRGB(160, 60, 110),
		Scale = 1.1,
		MaxHealth = 90,
		WalkSpeed = 10,
		AggroRange = 70,
		Damage = 9,
		AttackRange = 5,
		AttackWindup = 0.6,
		AttackCooldown = 1.6,
		SplitInto = { Id = "Tickling", Count = 3 },
		Look = { WidthScale = 1.6 },
	},
	Tickling = { -- only from a Bloat Tick (not in the wave roster)
		DisplayName = "Tickling",
		Kind = "Melee",
		Color = Color3.fromRGB(190, 90, 140),
		Scale = 0.55,
		MaxHealth = 18,
		WalkSpeed = 18,
		AggroRange = 70,
		Damage = 4,
		AttackRange = 4,
		AttackWindup = 0.35,
		AttackCooldown = 1,
	},
	Burrower = { -- digs under you and bursts out of a red circle
		DisplayName = "Burrower",
		Kind = "Melee",
		Color = Color3.fromRGB(130, 90, 50),
		Scale = 1,
		MaxHealth = 80,
		WalkSpeed = 12,
		AggroRange = 70,
		Damage = 10,
		AttackRange = 5,
		AttackWindup = 0.55,
		AttackCooldown = 1.5,
		Special = {
			Kind = "Burrow",
			MinRange = 10,
			MaxRange = 80,
			Windup = 0.6,
			Cooldown = 8,
			Travel = 1.2,
			Warn = 1,
			Radius = 7,
			Damage = 18,
		},
	},
	HiveMother = { -- flying mini-boss: keeps calling Puffbats
		DisplayName = "Hive Mother",
		Kind = "Ranged",
		Color = Color3.fromRGB(220, 170, 60),
		Scale = 1.8,
		MaxHealth = 900,
		WalkSpeed = 9,
		AggroRange = 70,
		Damage = 8,
		AttackRange = 40,
		AttackWindup = 0.8,
		AttackCooldown = 2,
		RetreatDistance = 18,
		Special = {
			Kind = "Summon",
			MinRange = 0,
			MaxRange = 1000,
			Windup = 1,
			Cooldown = 10,
			Adds = { "Puffbat", "Puffbat", "Puffbat" },
			MaxAdds = 6,
			Spread = 8,
		},
		Look = { Hover = 9, Wings = true, Light = Color3.fromRGB(255, 200, 80) },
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
	-- Studs a pet must be CLOSER than the nearest player to be picked as the target.
	-- 0 = whichever is closest (the dungeon); the wave arena overrides it (WaveConfig).
	PetTargetPenalty = 0,
	CorpseTime = 2, -- seconds a dead enemy stays before it's removed
	HitSound = "Punch", -- EffectsConfig.Sounds key for melee hits and dashes
}

return EnemyConfig
