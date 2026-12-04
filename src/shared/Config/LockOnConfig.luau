--!strict
--[[
	LockOnConfig: how far lock-on reaches.

	Gameplay values (they decide what you can target, and the R pet command will use the
	same range), so they live here. The camera's look while locked (distance, height,
	smoothing) is cosmetic and lives as constants in client/CameraController.
]]

local LockOnConfig = {
	MaxDistance = 60, -- studs: T / tap can only lock onto an enemy this close
	-- The lock breaks if the target gets further than this. Larger than MaxDistance so a
	-- target backing off a little doesn't flicker the lock on and off.
	BreakDistance = 80,
}

return LockOnConfig
