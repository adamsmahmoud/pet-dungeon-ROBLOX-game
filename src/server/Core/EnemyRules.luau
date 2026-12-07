--!strict
--[[
	EnemyRules (server-only pure logic): what an enemy decides to do next, and how much
	health it gets for the party size.

	"Pure" = plain values in, plain values out: no `game`, no Instances, no `task`, so Lune
	can test it on the PC (tests/EnemyRules.spec.luau). EnemyService gathers the facts
	(distance to the target, which cooldowns are ready, how many pets are close), asks
	decide(), and then does the Roblox side (moving, telegraphing, dealing damage).

	Server-only (src/server/Core) because only the server runs enemy AI; clients just see
	the enemies move.
]]

local EnemyRules = {}

-- Everything an enemy can choose to do on one "think".
--   Idle    no target in range: stand still
--   Chase   walk towards the target
--   Retreat step away from a target that got too close (ranged enemies)
--   Hold    in range but the attack is on cooldown: stand and face the target
--   Attack  wind up, then hit (melee) or shoot (ranged)
--   Dash    wind up, then lunge across the gap (enemies with a Dash)
--   Shout   wind up, then stun every pet close by (enemies with a Shout)
--   Special the enemy's one special move (EnemyConfig Special: Beam, Blink, Burrow,
--           Shield or Summon; EXPERIMENT wave enemies, 2026-12-06)
export type Action = "Idle" | "Chase" | "Retreat" | "Hold" | "Attack" | "Dash" | "Shout" | "Special"

-- The facts decide() needs. Optional fields are nil when the enemy doesn't have that
-- ability (no Dash = dashMin/dashMax nil, not ranged = retreatDistance nil).
export type Situation = {
	distance: number?, -- flat studs to its target; nil = no target
	now: number,
	attackReadyAt: number,
	dashReadyAt: number,
	shoutReadyAt: number,
	attackRange: number,
	retreatDistance: number?,
	dashMin: number?,
	dashMax: number?,
	petsInShout: number, -- pets inside the shout radius (0 if it has no Shout)
	-- The special move (nil fields = it has none). It's used when ready, the target is
	-- between specialMin and specialMax, and specialWanted isn't false (e.g. a Shield
	-- with no ally to shield, or a Summon with too many adds out already).
	specialReadyAt: number?,
	specialMin: number?,
	specialMax: number?,
	specialWanted: boolean?,
}

-- Priority order, top wins:
--   1. Shout, if it's ready and would stun at least one pet (the nastiest move first).
--   1b. Special, if ready, wanted and the target is in its range band.
--   2. Dash, if it's ready and the target is in the "gap" band (too far to hit, close
--      enough to lunge at). This is what stops players simply walking away.
--   3. In attack range: attack if ready; else a ranged enemy backs off from a target
--      that's too close; else hold still.
--   4. Otherwise chase.
function EnemyRules.decide(s: Situation): Action
	local distance = s.distance
	if distance == nil then
		return "Idle"
	end
	if s.petsInShout > 0 and s.now >= s.shoutReadyAt then
		return "Shout"
	end
	local specialAt, specialMin, specialMax = s.specialReadyAt, s.specialMin, s.specialMax
	if
		specialAt
		and specialMin
		and specialMax
		and s.specialWanted ~= false
		and s.now >= specialAt
		and distance >= specialMin
		and distance <= specialMax
	then
		return "Special"
	end
	local dashMin, dashMax = s.dashMin, s.dashMax
	if dashMin and dashMax and distance >= dashMin and distance <= dashMax and s.now >= s.dashReadyAt then
		return "Dash"
	end
	if distance <= s.attackRange then
		if s.now >= s.attackReadyAt then
			return "Attack"
		end
		local retreat = s.retreatDistance
		if retreat and distance < retreat then
			return "Retreat"
		end
		return "Hold"
	end
	return "Chase"
end

-- Enemy max health for a party of `partySize` players: each player past the first adds
-- `perExtraPlayer` (a fraction) of the base. Rounded down to a whole number.
-- Example: base 100, 2 players, 0.6 -> 160.
function EnemyRules.scaledHealth(base: number, partySize: number, perExtraPlayer: number): number
	local extra = math.max(partySize - 1, 0)
	return math.floor(base * (1 + perExtraPlayer * extra))
end

return EnemyRules
