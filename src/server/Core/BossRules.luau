--!strict
--[[
	BossRules (server-only pure logic): what the boss decides to do next, which phase it
	is in, and whether a point is inside one of its red-path attacks.
	Tested by tests/BossRules.spec.luau.

	The boss's big attacks are shown as a GLOWING RED SHAPE ON THE GROUND during their
	wind-up (design decision): a circle for the Slam, a long strip for the Charge.
	Dash i-frames do NOT protect from them (design decision): you have to walk out of the
	red shape. Its normal punch still glows white like every other enemy's and can be
	dashed through.

	Positions here are plain X/Z numbers (flat, height ignored) so Lune can test without
	Roblox's Vector3.
]]

local BossRules = {}

--   Idle    no target in range
--   Chase   walk to the target
--   Hold    in punch range, punch on cooldown
--   Attack  normal punch (white glow, dashable)
--   Slam    red circle around itself, then everything inside is hit
--   Charge  red strip towards the target, then it charges down it hitting everything inside
--   Summon  calls adds (phase 2 only)
export type Action = "Idle" | "Chase" | "Hold" | "Attack" | "Slam" | "Charge" | "Summon"

export type Situation = {
	distance: number?, -- flat studs to its target; nil = no target
	now: number,
	attackReadyAt: number,
	slamReadyAt: number,
	chargeReadyAt: number,
	summonReadyAt: number,
	attackRange: number,
	slamTrigger: number, -- slams when its target is this close (inside the circle)
	chargeMin: number, -- charges at targets between these distances
	chargeMax: number,
	canSummon: boolean, -- phase 2 and room for more adds
}

-- Priority, top wins:
--   1. Summon, when allowed and ready (adds pull your pets' attention: a real threat).
--   2. Slam, when ready and the target is close: punishes standing next to it.
--   3. Charge, when ready and the target is in the band: punishes kiting from afar.
--   4. In punch range: punch if ready, else hold.
--   5. Chase.
function BossRules.decide(s: Situation): Action
	local distance = s.distance
	if distance == nil then
		return "Idle"
	end
	if s.canSummon and s.now >= s.summonReadyAt then
		return "Summon"
	end
	if distance <= s.slamTrigger and s.now >= s.slamReadyAt then
		return "Slam"
	end
	if distance >= s.chargeMin and distance <= s.chargeMax and s.now >= s.chargeReadyAt then
		return "Charge"
	end
	if distance <= s.attackRange then
		return if s.now >= s.attackReadyAt then "Attack" else "Hold"
	end
	return "Chase"
end

-- 1 while health is above `threshold` (a fraction of max), 2 at or below it.
function BossRules.phase(health: number, maxHealth: number, threshold: number): number
	if maxHealth <= 0 then
		return 1
	end
	return if health / maxHealth <= threshold then 2 else 1
end

-- True if point (px, pz) is inside the strip that starts at (sx, sz), runs `length`
-- studs along direction (dx, dz), and is `halfWidth` studs wide on each side.
-- The direction doesn't need to be unit length; a zero direction matches nothing.
function BossRules.inPath(
	px: number,
	pz: number,
	sx: number,
	sz: number,
	dx: number,
	dz: number,
	length: number,
	halfWidth: number
): boolean
	local size = math.sqrt(dx * dx + dz * dz)
	if not (size > 0) then
		return false
	end
	local ux, uz = dx / size, dz / size
	local rx, rz = px - sx, pz - sz
	local along = rx * ux + rz * uz -- how far down the strip
	local across = math.abs(rx * -uz + rz * ux) -- how far off its centre line
	return along >= 0 and along <= length and across <= halfWidth
end

return BossRules
