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
			},
		} :: { [string]: PetSkillDef },
	},
}

return ExperimentConfig
