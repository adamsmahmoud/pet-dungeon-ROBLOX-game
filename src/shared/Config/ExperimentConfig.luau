--!strict
--[[
	ExperimentConfig: EXPERIMENTAL combat-feel features (added 2026-12-04).

	!! NOT FINAL DESIGN !!  Everything in this file is being TESTED to see whether it makes
	combat more fun. None of it is a decision yet. Each feature has `Enabled`: set it to
	false to play without it and compare. Whatever is kept later moves into its proper
	Config file (AttackConfig, EnemyConfig, ...) and is removed from here; whatever isn't
	kept is deleted along with its code.

	The experiments:
	  HitStop        your hits freeze both animations for a split second (weight)
	  ScreenShake    the camera shakes on hits, getting hurt, staggers, perfect dodges
	  DamageNumbers  numbers pop off enemies when they take damage
	  PerfectDodge   dashing THROUGH an enemy attack (i-frames) = a short damage buff
	                 and your dash cooldown refreshed
	  Stagger        hits fill an enemy's stagger bar; full = it kneels, can't act and
	                 takes extra damage (Souls-style). Your M1s fill it fastest.
	  Elites         some enemies spawn as a rare variant: Shielded, Swift or Volatile
	  Crits          (added later 2026-12-04) any hit by you or a pet may crit: more damage,
	                 a big red number
	  PetSkills      (added later 2026-12-04) each pet type's FIRST skill, fired with key 1-N
	                 (N = that pet's equip slot) or by tapping its button
	  Block          (2026-12-06) hold F to block hits from the front; press it just before
	                 a hit lands to PARRY: no damage and the attacker's stagger bar fills
	  EnemyParry     (2026-12-06) enemies sometimes parry your PUNCHES (never the heavy):
	                 no damage, and you're stunned for a moment. For extra difficulty
	  HeavyAttack    (2026-12-06) hold R to charge, release to swing a wide heavy hit that
	                 hits groups and builds lots of stagger. Longer hold = more damage
]]

export type PetSkillDef = {
	Id: string, -- the look the client draws (EffectsController SKILL_COLORS)
	DisplayName: string,
	Cooldown: number, -- seconds
	Range: number, -- studs from the pet to its target
	DamageMultiplier: number, -- x the pet's own damage
	Radius: number, -- > 0: also hits every enemy this close to the target
	ChainCount: number, -- > 0: then jumps to this many more enemies
	ChainRange: number, -- studs between one chained enemy and the next
	-- Auto-cast (wave arena, 2026-12-06): the pet uses the skill BY ITSELF when it's ready.
	--   "BestCluster" aims at the enemy (in Range of the pet) with the most enemies within
	--                 Radius of it, and only fires if that catches AutoMinTargets or more
	--   "MostHealth"  aims at the enemy in Range with the most health left
	AutoTarget: "BestCluster" | "MostHealth",
	AutoMinTargets: number,
	Icon: string, -- its HUD button picture: an IconConfig.Images key
}

local ExperimentConfig = {
	HitStop = {
		Enabled = true,
		Duration = 0.06, -- seconds, for a normal M1 hit
		HeavyDuration = 0.11, -- the combo ender, and the hit that staggers
	},

	-- Amplitude = how far the camera jolts (studs), Duration = how long it takes to settle.
	ScreenShake = {
		Enabled = true,
		Hit = { Amplitude = 0.12, Duration = 0.12 }, -- your M1 lands
		HeavyHit = { Amplitude = 0.25, Duration = 0.18 }, -- combo ender lands
		Hurt = { Amplitude = 0.45, Duration = 0.25 }, -- you take damage
		Stagger = { Amplitude = 0.5, Duration = 0.3 }, -- your hit staggers an enemy
		PerfectDodge = { Amplitude = 0.3, Duration = 0.2 },
		Blast = { Amplitude = 0.6, Duration = 0.35 }, -- a Volatile elite explodes near you
	},

	DamageNumbers = {
		Enabled = true,
	},

	PerfectDodge = {
		Enabled = true,
		-- A dodge counts when an enemy attack that WOULD have hit you is blocked by your
		-- dash i-frames (CharacterConfig.Dash.IFrames, 0.15 s): dash late, not early.
		BuffDuration = 3, -- seconds of "empowered" afterwards
		DamageMultiplier = 1.5, -- your M1 damage while empowered
		StaggerMultiplier = 2, -- your stagger build-up while empowered
		RefreshDash = true, -- dash is ready again at once
	},

	Stagger = {
		Enabled = true,
		-- Stagger added per point of damage dealt. Your M1s build it 4x faster than pets
		-- do, which gives your punches a job besides damage.
		FromPlayer = 2,
		FromPet = 0.5,
		-- Bar size per enemy type (EnemyConfig.Enemies keys). Brute: ~2 full M1 combos.
		Max = {
			Brute = 60,
			Caster = 40,
			Warcaller = 90,
			Warden = 300, -- the boss: ~5 full combos, so a stagger is a real reward
		} :: { [string]: number },
		DecayDelay = 2.5, -- seconds without a hit before the bar starts draining
		DecayPerSecond = 20,
		Duration = 2.5, -- seconds an enemy stays down (kneeling)
		DamageTakenMultiplier = 1.5, -- staggered enemies take this much more damage
		ImmunityAfter = 3, -- seconds after getting up before the bar can fill again (no stun-lock)
	},

	Elites = {
		Enabled = true,
		Chance = 0.25, -- per spawned enemy (high for testing; a real game would use less)
		HealthMultiplier = 1.4,
		ScaleMultiplier = 1.1, -- a little bigger than normal
		StaggerMaxMultiplier = 1.4,
		Kinds = { "Shielded", "Swift", "Volatile" },
		-- A shield that soaks damage before health. Staggering it breaks the shield.
		Shielded = { ShieldFraction = 0.5 }, -- shield = this x max health
		-- Faster everything (still telegraphed, just shorter glows).
		Swift = {
			WalkSpeedMultiplier = 1.5,
			WindupMultiplier = 0.75,
			CooldownMultiplier = 0.7,
		},
		-- Explodes when it dies, after a short red glow: get away (or dash through it).
		Volatile = { FuseTime = 1.2, Radius = 10, Damage = 20 },
	},

	-- Rolled by the server on every hit (server/Core/HitRules.rollCrit). A crit also builds
	-- that much more stagger, and your crits get the heavy hit-stop + shake.
	Crits = {
		Enabled = true,
		Player = { Chance = 0.15, Multiplier = 1.75 }, -- your M1s
		Pet = { Chance = 0.1, Multiplier = 1.75 }, -- pet attacks AND pet skills
	},

	-- One skill per pet TYPE (PetConfig.Pets keys). Damage = the pet's own damage at its
	-- level x DamageMultiplier, so skills grow as the pet levels. Range = how far from the
	-- PET its target may be. Target = whatever the pet is already fighting (your R target,
	-- else the enemy closest to you).
	PetSkills = {
		Enabled = true,
		-- In the wave arena pets fire their skill by themselves (players were too busy
		-- shooting to press the key). The key still works there, to fire one early.
		AutoCastInArena = true,
		Skills = {
			-- Ember Pup lobs a fireball that bursts on its target, hitting everything near it.
			EmberPup = {
				Id = "EmberBurst",
				DisplayName = "Ember Burst",
				Cooldown = 8,
				Range = 30,
				DamageMultiplier = 3, -- level 1 pup: 12 x 3 = 36 to each enemy caught
				Radius = 10, -- studs around the target
				ChainCount = 0,
				ChainRange = 0,
				AutoTarget = "BestCluster",
				AutoMinTargets = 3, -- waits for a crowd: a burst on one enemy wastes it
				Icon = "Fire",
			},
			-- Sparkwing's bolt jumps from its target to the next-closest enemies.
			Sparkwing = {
				Id = "ChainSpark",
				DisplayName = "Chain Spark",
				Cooldown = 8,
				Range = 35,
				DamageMultiplier = 2.5, -- level 1 Sparkwing: 8 x 2.5 = 20 per enemy
				Radius = 0,
				ChainCount = 2, -- jumps to up to 2 more enemies...
				ChainRange = 14, -- ...each within this many studs of the last one hit
				AutoTarget = "MostHealth", -- starts the chain on the toughest enemy
				AutoMinTargets = 1,
				Icon = "Lightning",
			},
		} :: { [string]: PetSkillDef },
	},

	-- Only attacks that glow white/orange/yellow can be blocked. The boss's RED attacks
	-- can't (same rule as the dash: walk out of the red).
	Block = {
		Enabled = true,
		DamageTaken = 0.3, -- a blocked hit still does this fraction of its damage
		FrontAngle = 75, -- degrees either side of where you face that the block covers
		-- Seconds after pressing block in which a hit is parried. 0.2 felt far too generous
		-- (playtest 2026-12-06).
		ParryWindow = 0.12,
		-- Stagger a parry adds to the attacker. Brute 60 / Caster 40 / Warcaller 90 =
		-- instantly staggered; the boss (300) needs three parries.
		ParryStagger = 100,
		ParryReach = 14, -- studs: only attackers this close get staggered (not a far bolt)
		-- After letting go, block can't start again for this long. Without it, mashing the
		-- key would keep the parry window open almost all the time.
		ReblockDelay = 0.4,
		WalkSpeed = 8, -- while blocking (no sprinting)
	},

	-- How an enemy's normal attack tells you WHEN to parry. The enemy plays a wind-up clip
	-- (fist raised, held a beat, then a fast smash: Enemy_Strike) while glowing faintly;
	-- `Lead` seconds before the hit the glow FLASHES bright: that's your cue. Lead must be
	-- longer than Block.ParryWindow, or you'd have to press before the flash.
	ParryFlash = {
		Enabled = true,
		Lead = 0.3, -- seconds before the hit lands
		Duration = 0.15, -- how long the bright flash lasts
		-- Glow before the flash (0 = solid, 1 = invisible). With Enabled off, the old
		-- steady glow (0.4) is used for the whole wind-up instead.
		DimTransparency = 0.75,
	},

	-- Enemies parrying YOU. Only your M1 punches (the heavy breaks through: it's the
	-- answer to an enemy that keeps parrying), only from the front, and never while the
	-- enemy is mid-attack or kneeling. Turn Enabled off to compare difficulty.
	EnemyParry = {
		Enabled = true,
		-- Chance per punch that lands on that enemy type (EnemyConfig.Enemies keys).
		Chance = {
			Brute = 0.12,
			Caster = 0.05,
			Warcaller = 0.1,
			Warden = 0.08,
		} :: { [string]: number },
		FrontAngle = 70, -- degrees either side of where the enemy faces
		Cooldown = 4, -- seconds before the same enemy can parry again
		PlayerStun = 0.7, -- seconds you can't act after being parried
		StunWalkSpeed = 6,
	},

	HeavyAttack = {
		Enabled = true,
		MaxCharge = 1.0, -- seconds of holding for full damage
		MaxHold = 2.5, -- held this long, it swings on its own
		MinDamage = 12, -- a tap (a full M1 combo is 17)
		MaxDamage = 32, -- fully charged
		Startup = 0.2, -- seconds from letting go to the hit landing
		Recovery = 0.55, -- seconds from letting go until you can act again
		Cooldown = 3, -- seconds from letting go until the next heavy
		Reach = 7, -- studs in front of you (M1 reaches 5)
		Width = 11, -- studs wide: a sweep that catches groups (M1 is 5)
		StaggerMultiplier = 2.5, -- stagger build-up compared with an M1 of the same damage
		ChargeWalkSpeed = 7, -- while charging and swinging
		PushSpeed = 35, -- enemies hit are knocked back this fast...
		PushDuration = 0.15, -- ...for this long (~5 studs)
		LungeSpeed = 30, -- your step into the swing (~3 studs)
		LungeDuration = 0.1,
	},

	-- The house style's motion (brain REF-2026-002), tried on the results screens and the
	-- HUD's Pets / skill buttons. Cosmetic: switching one off just skips that effect.
	UiMotion = {
		-- Panels grow from nothing with a small overshoot (EasingStyle.Back).
		PopIn = { Enabled = true, Duration = 0.4 },
		-- Results numbers count up from 0, one row after another, each icon bumping
		-- bigger for a moment as its number lands.
		CountUp = { Enabled = true, Duration = 0.5, Gap = 0.12, IconBump = 1.3 },
		-- Buttons grow a little under the mouse and shrink while pressed.
		ButtonSquish = { Enabled = true, Hover = 1.06, Press = 0.9, Duration = 0.08 },
		-- A light sweep crosses the results screen's main button every few seconds.
		IdleShine = { Enabled = true, Every = 2.5, Duration = 0.6 },
		-- The game behind the results screen blurs (BlurEffect.Size).
		Blur = { Enabled = true, Size = 14, Duration = 0.4 },
		-- Perk cards turn over one after another, from a blank back to the perk
		-- (2026-12-07). Flip = seconds per card (half to edge-on, half back), Gap =
		-- seconds between cards, after the panel's pop-in.
		-- Gap was 0.25; 2026-12-07: slower, so each reveal lands on its own.
		CardFlip = { Enabled = true, Flip = 0.35, Gap = 0.55 },
		-- Rarer perk cards and shop items shine more (2026-12-07). Every = seconds between
		-- light sweeps (lower = more often), Strength = how bright the band is (0-1),
		-- Glow = a pulsing golden outline around the card.
		RarityShine = {
			Enabled = true,
			Epic = { Every = 2.4, Strength = 0.45, Glow = false },
			Legendary = { Every = 1.1, Strength = 0.75, Glow = true },
		},
	},
}

return ExperimentConfig
