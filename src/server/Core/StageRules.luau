--!strict
--[[
	StageRules (server-only pure logic): the stage run's bookkeeping, in one tested place
	(tests/StageRules.spec.luau).

	- spawnList: turns a room's enemy counts from StageConfig into the order they spawn in.
	- progress: given the run's state, what happens next (room cleared, stage cleared,
	  run failed...). StageService asks this every frame and does the Roblox side.
]]

local StageRules = {}

export type Progress =
	"Failed" -- every party member is dead or gone
	| "Waiting" -- the current room's enemies haven't been woken yet (nobody walked in)
	| "Fighting" -- enemies are still alive in the current room
	| "RoomCleared" -- current room done, more rooms to go
	| "StageCleared" -- the last room is done

-- The enemy type ids to spawn, as a list. `counts` is a room from StageConfig.Rooms
-- (type id -> how many), `order` is StageConfig.EnemyOrder.
-- The types are interleaved (A, B, A, B, A) rather than grouped (A, A, A, B, B), so
-- consecutive spawn points get a mix of melee and ranged instead of a clump of one kind.
-- Types missing from `order` are skipped (a table's key order is random in Luau, so the
-- list order must come from `order`, or two runs would spawn differently).
function StageRules.spawnList(counts: { [string]: number }, order: { string }): { string }
	local most = 0
	for _, id in order do
		most = math.max(most, counts[id] or 0)
	end
	local list = {}
	for round = 1, most do
		for _, id in order do
			if (counts[id] or 0) >= round then
				table.insert(list, id)
			end
		end
	end
	return list
end

-- What the run should do now. `roomIndex` is the current room (1-based) of `roomCount`.
function StageRules.progress(
	membersAlive: number,
	enemiesLeft: number,
	roomActive: boolean,
	roomIndex: number,
	roomCount: number
): Progress
	if membersAlive <= 0 then
		return "Failed"
	end
	if not roomActive then
		return "Waiting"
	end
	if enemiesLeft > 0 then
		return "Fighting"
	end
	if roomIndex >= roomCount then
		return "StageCleared"
	end
	return "RoomCleared"
end

return StageRules
