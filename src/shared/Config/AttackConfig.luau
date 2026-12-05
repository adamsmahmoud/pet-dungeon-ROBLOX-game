--!strict
--[[
	AttackConfig: the player's basic M1 attack, a 3-hit combo.

	Pets are the main damage in this game, so the player's own hits are deliberately weak:
	they keep you busy in a fight, nothing more. Class skills can grow out of this later.

	Timing of one combo hit, from the moment the player clicks:
	  0 ---- Startup ----> HIT (damage dealt here) ---- ... ----> Recovery (next click accepted)
	- Startup: wind-up before the hit lands. The animation is sped up or slowed down
	  automatically so its "Hit" pose lands exactly at Startup.
	- Recovery: time from the click until the NEXT click is accepted.
	Kept short on purpose: combat must feel snappy, not floaty (lesson from combat-game).
]]

export type AttackSpec = {
	Anim: string, -- animation name (KeyframeSequence in Shared.Anims / AnimationConfig.Published)
	Startup: number,
	Recovery: number,
	Damage: number,
	Reach: number, -- how far in front of the player the hitbox reaches
	Width: number,
	-- Small step forward, timed to END just before the hit lands.
	LungeSpeed: number,
	LungeDuration: number,
	WalkSpeed: number, -- the player's walk speed while this hit plays
	-- Hit enemies are nudged this far back so the hit has weight (not a knockback).
	PushSpeed: number,
	PushDuration: number,
}

local function hit(
	anim: string,
	startup: number,
	recovery: number,
	damage: number,
	reach: number,
	width: number
): AttackSpec
	return {
		Anim = anim,
		Startup = startup,
		Recovery = recovery,
		Damage = damage,
		Reach = reach,
		Width = width,
		LungeSpeed = 20,
		LungeDuration = 0.07,
		WalkSpeed = 6,
		-- Keep the shove SHORTER than the lunge (20 x 0.07 = 1.4 studs): otherwise every hit
		-- leaves the enemy further away and the combo ender whiffs at the edge of its reach
		-- (found in playtest: the gap grew 4.0 -> 5.2 -> 5.5 studs over the 3 hits).
		PushSpeed = 12,
		PushDuration = 0.08, -- 12 x 0.08 = ~1 stud
	}
end

local AttackConfig = {
	-- Three visibly different hits (lesson from combat-game: punches that all look the
	-- same feel bad). Animations reused from that project: jab, cross, hook.
	-- Damage history: 3/3/4 (~8/s) felt like it did nothing against stage enemies
	-- (playtest 2026-12-04); 5/5/7 = 17 per combo, ~14/s, about an Ember Pup's damage, so
	-- the player matters in a fight without replacing pets.
	Combo = {
		--  anim         startup recov dmg reach width
		hit("Fists_M1_1", 0.14, 0.34, 5, 5, 5), -- left jab
		hit("Fists_M1_2", 0.14, 0.34, 5, 5, 5), -- right cross
		-- Same recovery as the others, so hit 1 follows the hook with no extra wait.
		hit("Fists_M1_3", 0.16, 0.34, 7, 5.5, 6), -- left hook (combo ender)
	} :: { AttackSpec },
	ComboResetTime = 0.9, -- wait longer than this between clicks and the combo restarts at hit 1
	-- Extra pause after the last hit before the combo can restart, so nobody can lock an
	-- enemy (or the boss) down with endless M1s. History: 0.35 (+0.06 slower hook) felt
	-- sluggish, 0 allowed spamming; 0.2 is the in-between the user asked for (2026-12-04).
	ComboEndCooldown = 0.2,
	HitboxHeight = 6, -- every hitbox is this tall
	HitSound = "Punch", -- EffectsConfig.Sounds key
}

return AttackConfig
