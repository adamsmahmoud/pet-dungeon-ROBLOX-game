--!strict
--[[
	DashDirection (shared pure logic): which of the 4 dash animations fits a dash direction.

	The dash itself MOVES at the exact angle the player is holding (W+A = 45 degrees
	front-left); this only picks the closest-looking animation, because keying an
	animation for every angle isn't worth it.

	Input is the dash direction in the CHARACTER's own space (Roblox: -Z = forward,
	+X = right). Pure, so Lune tests it (tests/DashDirection.spec.luau).
]]

local DashDirection = {}

export type Dir = "Front" | "Back" | "Left" | "Right"

-- Below this length the input counts as "no direction held".
local DEAD_ZONE = 0.05

function DashDirection.clipFor(localX: number, localZ: number, noInput: Dir): Dir
	if math.abs(localX) < DEAD_ZONE and math.abs(localZ) < DEAD_ZONE then
		return noInput
	end
	-- Mostly forward/back (ties, i.e. exact diagonals, go to forward/back so a W+A dash
	-- looks like a forward dash veering left rather than a sideways one).
	if math.abs(localZ) >= math.abs(localX) then
		return if localZ < 0 then "Front" else "Back"
	end
	return if localX < 0 then "Left" else "Right"
end

-- Most of a step that drift correction may turn toward/away from the target.
local MAX_PULL = 0.5

--[[
	Dash direction while locked on, recomputed every frame of the dash.

	A dash that keeps one fixed world direction drifts BEHIND you when you're locked on:
	you keep turning to face the target, so "left" at the start becomes "back-left" by the
	end (found in playtest). Instead, the dash keeps the same direction RELATIVE TO THE
	TARGET the whole time: a left dash stays exactly to your left and curves around it.

	Re-aiming once per frame isn't quite enough on its own: each frame is a short straight
	step along the tangent, and a straight step always ends a little further from the
	centre (playtest: 8.0 -> 9.1 studs over one dash). So the sideways part is also turned
	toward the target by half the angle this step covers around it, which makes each step a
	chord of the circle instead of a tangent: the distance to the target stays the same.

	(localX, localZ): the dash direction in "facing the target" space, fixed at the start
	(Roblox: -Z = forward, +X = right). (toTargetX, toTargetZ): where the target is now.
	stepLength: how far this frame's step goes (speed x frame time).
	holdDistance: the distance to the target when the dash started. In a real playtest the
	physics still let the dash drift ~0.09 studs outward per frame even with the chord
	correction, so any drift beyond this distance is also steered back in, each frame.
	That "measure the error, correct it" loop fixes drift whatever its cause.
	Returns the world-space direction (x, z), length 1.
]]
function DashDirection.aroundTarget(
	localX: number,
	localZ: number,
	toTargetX: number,
	toTargetZ: number,
	stepLength: number,
	holdDistance: number?
): (number, number)
	local localLength = math.sqrt(localX * localX + localZ * localZ)
	local distance = math.sqrt(toTargetX * toTargetX + toTargetZ * toTargetZ)
	if localLength < 1e-6 then
		localX, localZ, localLength = 0, -1, 1
	end
	local lx, lz = localX / localLength, localZ / localLength
	if distance < 1e-6 then
		-- Standing on the target: no "facing" to steer by, use the local direction as is.
		return lx, lz
	end
	-- Forward = toward the target; right = forward turned 90 degrees clockwise (seen from above).
	local fx, fz = toTargetX / distance, toTargetZ / distance
	local rx, rz = -fz, fx
	-- localZ is negative when moving forward (Roblox's -Z = forward).
	local x = rx * lx + fx * -lz
	local z = rz * lx + fz * -lz

	-- Chord correction for the sideways part (see above). Angle covered around the target
	-- by the sideways movement this step, halved; capped so a huge step can't over-turn.
	local sideways = math.abs(lx)
	local half = math.min(stepLength * sideways / distance, math.pi / 2) / 2
	if half > 0 then
		local c, s = math.cos(half), math.sin(half)
		x, z = x * c + fx * s * sideways, z * c + fz * s * sideways
	end

	-- Drift correction (see holdDistance above): close the gap over this one step, at most
	-- half the step, so the dash still mostly goes sideways.
	if holdDistance and stepLength > 0 then
		local pull = math.clamp((distance - holdDistance) / stepLength, -MAX_PULL, MAX_PULL) * sideways
		x, z = x + fx * pull, z + fz * pull
	end

	local l = math.sqrt(x * x + z * z)
	if l < 1e-6 then
		return fx, fz
	end
	return x / l, z / l
end

return DashDirection
