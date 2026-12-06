--!strict
--[[
	ActionRules (shared pure logic): the player-action decisions that are easy to get wrong.

	Pure = plain numbers/booleans in, plain values out. No `game`, Instances, `task` or
	services, so Lune can test every rule on the PC (tests/ActionRules.spec.luau).
	`now` is always passed in instead of read here, so tests control time.

	It's in shared/ (not server/) because the client uses the same rules to PREDICT its
	own actions (play the punch the instant you click instead of waiting a round trip to
	the server). Nothing here is secret: the server still makes the real decision with
	its own copy of the state.

	Adapted from the combat-game project's CombatRules. Block, parry and the charged heavy
	attack were added later as EXPERIMENTS (ExperimentConfig.Block / HeavyAttack, 2026-12-06).
]]

local ActionRules = {}

-- Can the player start a new action (attack, dash)? Not while a previous action is still
-- running (`busyEnd`). `tolerance` lets the SERVER accept a request slightly early,
-- because network jitter can bunch up two quick presses; the client passes 0.
function ActionRules.canAct(now: number, busyEnd: number, tolerance: number): boolean
	return now >= busyEnd - tolerance
end

-- Which combo hit comes next (1-based). Restarts at 1 after the last hit, or when the
-- player waited longer than `resetTime` since the previous click.
function ActionRules.nextComboIndex(
	lastIndex: number,
	lastPressAt: number,
	now: number,
	comboLength: number,
	resetTime: number
): number
	if lastIndex <= 0 or lastIndex >= comboLength or now - lastPressAt > resetTime then
		return 1
	end
	return lastIndex + 1
end

-- When a lunge must START so it ends `lead` seconds before the hit lands (never before
-- the click). A player's client moves its own character, and the server only sees the
-- new position a moment later (replication), so the lunge has to finish early or the
-- server's hitbox runs from where the player was mid-lunge.
-- (Lesson from combat-game: a dash-attack missed every time until this lead was added.)
function ActionRules.lungeDelay(startup: number, lungeDuration: number, lead: number): number
	return math.max(startup - lungeDuration - lead, 0)
end

-- The one rule for how fast the character walks right now. The server is the only
-- thing that sets WalkSpeed, and it asks this function every frame.
--   - mid-attack: the attack's own (slow) speed, so you plant your feet while punching
--   - sprinting:  sprint speed
--   - otherwise:  normal walk speed
function ActionRules.walkSpeed(
	now: number,
	busyUntil: number,
	actionWalkSpeed: number,
	sprinting: boolean,
	walkSpeed: number,
	sprintSpeed: number
): number
	if now < busyUntil then
		return actionWalkSpeed
	end
	if sprinting then
		return sprintSpeed
	end
	return walkSpeed
end

---------------------------------------------------------------------------------------
-- EXPERIMENTAL block / parry and heavy attack (ExperimentConfig, not final)
---------------------------------------------------------------------------------------

--   None   the hit lands normally (not blocking, or it came from behind/the side)
--   Block  blocked: only part of the damage gets through
--   Parry  block pressed just in time: no damage, and the attacker gets staggered
export type Guard = "None" | "Block" | "Parry"

-- How directly the player faces the attack, as the cosine of the flat angle between where
-- they look (lookX, lookZ) and the direction to the attack's origin (toX, toZ):
-- 1 = dead ahead, 0 = beside them, -1 = straight behind. An attack from the exact same
-- spot (no direction) counts as dead ahead.
function ActionRules.facingCos(lookX: number, lookZ: number, toX: number, toZ: number): number
	local lookSize = math.sqrt(lookX * lookX + lookZ * lookZ)
	local toSize = math.sqrt(toX * toX + toZ * toZ)
	if not (lookSize > 1e-6) or not (toSize > 1e-6) then
		return 1
	end
	return (lookX * toX + lookZ * toZ) / (lookSize * toSize)
end

-- What a hit does to a blocking player. `minCos` = cos(the block's half-angle): attacks
-- from further round the side or behind ignore the block. A hit within `parryWindow`
-- seconds of pressing block is a parry (so mashing block can't parry everything: the
-- server also makes you wait a moment between blocks, see ExperimentConfig.Block).
-- NaN facing never blocks.
function ActionRules.guard(
	blocking: boolean,
	blockStartedAt: number,
	now: number,
	parryWindow: number,
	facingCos: number,
	minCos: number
): Guard
	if not blocking or not (facingCos >= minCos) then
		return "None"
	end
	if now - blockStartedAt <= parryWindow then
		return "Parry"
	end
	return "Block"
end

-- How charged a heavy attack is, 0 (tapped) to 1 (held `maxCharge` seconds or more).
function ActionRules.heavyCharge(startedAt: number, now: number, maxCharge: number): number
	if not (maxCharge > 0) then
		return 1
	end
	return math.clamp((now - startedAt) / maxCharge, 0, 1)
end

-- Damage for a charge (0-1): straight line from `minDamage` to `maxDamage`.
function ActionRules.heavyDamage(minDamage: number, maxDamage: number, charge: number): number
	local c = math.clamp(charge, 0, 1)
	if c ~= c then
		c = 0 -- NaN charge = a tap
	end
	return minDamage + (maxDamage - minDamage) * c
end

return ActionRules
