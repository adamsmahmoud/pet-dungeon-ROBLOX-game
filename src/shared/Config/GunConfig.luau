--!strict
--[[
	GunConfig: the wave arena's rifle (EXPERIMENT, 2026-12-06: testing how a third-person
	shooter plays against our enemies; not final).

	The gun only exists inside the wave arena (WaveService gives it out, GunService runs it).
	Everything here is the BASE rifle: perks picked between waves change some of these
	numbers per player (WaveConfig.Perks), and GunService tells each client its own result
	through Player attributes.

	Units: damage in health points, angles in DEGREES, times in seconds, distances in studs.
]]

local GunConfig = {
	Rifle = {
		Damage = 14, -- per bullet, before perks and crits
		HeadshotMultiplier = 1.5, -- a bullet that hits the enemy's Head part
		FireRate = 8, -- bullets per second while the trigger is held (fully automatic)
		MagSize = 30,
		ReloadTime = 1.8,
		Range = 300, -- studs: further than this, a bullet hits nothing
	},

	-- Spread = how far from the crosshair a bullet may go (a random point inside a cone).
	-- It's "bloom" style: every shot adds a little, and it shrinks back when you stop.
	Spread = {
		Hip = 1.2, -- degrees of cone while NOT aiming and standing still
		Aim = 0.3, -- while holding right-click (aim)
		Moving = 1.0, -- added while walking/running
		-- Playtest 2026-12-06: bullets landing randomly read as "erratic", so bloom was
		-- roughly halved (was 0.35 per shot, max 3).
		PerShot = 0.18, -- bloom added by each shot...
		MaxBloom = 1.5, -- ...up to this much
		BloomRecovery = 6, -- degrees of bloom lost per second
		AimBloomMultiplier = 0.5, -- aiming halves the bloom too
	},

	-- Recoil: each shot tips the camera up a little; it eases back down on its own.
	-- User request: keep it mild, and (playtest 2026-12-06) predictable: straight up only,
	-- so players learn to pull down against it. Random sideways jitter felt erratic.
	Recoil = {
		Pitch = 0.6, -- degrees up per shot
		YawJitter = 0, -- up to this many degrees left or right, at random (was 0.2)
		MaxPitch = 5, -- the kick never builds up past this
		Recovery = 9, -- how fast it eases back (higher = faster)
		AimMultiplier = 0.6, -- aiming = 40% less kick
	},

	-- Stagger from bullets (playtest 2026-12-06: the rifle used the melee rate, ~2 stagger
	-- per damage point, so 112 damage/s filled the boss's bar in ~1.3 s and it could be
	-- stun-locked). These multiply ExperimentConfig.Stagger.FromPlayer per bullet.
	--   Body       a normal hit: builds stagger slowly
	--   WeakPoint  a glowing weak point (Moss Golem crystal, Stone Warden core): the
	--              intended way to stagger. Plain headshots count as Body here.
	-- With these numbers (no perks), steady fire fills the Warden's 300 bar in ~13 s on
	-- the body, ~2.5 s on its core.
	Stagger = {
		Body = 0.1,
		WeakPoint = 0.35,
	},

	-- The shooter camera (Risk of Rain 2 / Fortnite style over-the-shoulder view).
	Camera = {
		Distance = 10, -- studs behind the character (zoom is fixed in the arena)
		HipOffset = Vector3.new(2.3, 0.9, 0), -- right / up, in the camera's own directions
		AimOffset = Vector3.new(2.6, 0.6, 0),
		HipFov = 70, -- field of view in degrees (Roblox's default is 70)
		AimFov = 48, -- aiming narrows the view = a zoom
		FovEase = 14, -- how fast the FOV moves between the two (higher = snappier)
	},

	-- Server-side checks on each shot (anti-cheat tolerances, see GunService).
	Server = {
		MaxOriginDistance = 25, -- the client's camera may be at most this far from its head
		FireIntervalTolerance = 0.7, -- accept shots this fraction of the interval apart (lag bunches them)
		HitRadius = 0.6, -- studs: bullets are thin spheres, not lines, to forgive a bit of lag
		ReloadTolerance = 0.15, -- seconds: a shot this early after a reload ends still counts
	},
}

return GunConfig
