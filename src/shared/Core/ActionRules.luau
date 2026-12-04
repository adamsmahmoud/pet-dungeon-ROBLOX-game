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

	Adapted from the combat-game project's CombatRules (block/parry/posture left out:
	this game has none of those).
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

return ActionRules
