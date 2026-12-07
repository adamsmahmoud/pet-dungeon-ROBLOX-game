--!strict
--[[
	CharacterConfig: the player character's health and movement (walk, sprint, dash).
	The player's attack lives in AttackConfig.

	Times are in seconds, distances in studs, speeds in studs per second.
	(1 stud is Roblox's distance unit; a default character is about 5 studs tall.)
]]

local CharacterConfig = {
	Health = {
		Max = 100,
		-- Our own regen replaces Roblox's default one (1% of max health per second, any
		-- time), which playtesting (2026-12-06) found too fast: sprinting away from a
		-- crowd gave back 10-15 health. Now it waits RegenDelay seconds after the last
		-- hit, then heals slowly. Applies everywhere (dungeon and wave arena).
		RegenPerSecond = 0.5,
		RegenDelay = 5, -- seconds without taking damage before regen starts
	},

	Movement = {
		WalkSpeed = 16, -- Roblox's default
		SprintSpeed = 26, -- sprint is unlimited (no stamina), per the design
		JumpHeight = 7.2, -- Roblox's default
	},

	Dash = {
		Speed = 72,
		Duration = 0.17, -- 72 x 0.17 = ~12 studs
		-- Invincible for this long at the start of the dash. Enemy attacks (M4+) ask
		-- PlayerCombatService.isInvulnerable; the boss's red-path attacks will ignore it.
		IFrames = 0.15,
		Cooldown = 1.5,
		-- The dash ends early if a character is this close ahead, so you never ram into an
		-- enemy at an angle (that once started Roblox's climbing animation in combat-game).
		StopDistance = 3.2,
		NoInputDirection = "Front", -- dash this way when no movement key is held
	},

	-- Small step forward on every attack so the combo "chases" the target.
	Lunge = {
		StopDistance = 3.0, -- never step closer than this to a character in front
		-- The lunge finishes this long BEFORE the hit, so the server (which checks the hitbox)
		-- has already received the player's final position. See ActionRules.lungeDelay.
		ClientLead = 0.1,
	},

	Input = {
		BufferWindow = 0.2, -- a click this long before you're free is queued, not dropped
		-- The server accepts a request this much earlier than its own timers say, because
		-- network jitter can bring two quick presses closer together than the player made them.
		ServerTolerance = 0.08,
	},
}

return CharacterConfig
