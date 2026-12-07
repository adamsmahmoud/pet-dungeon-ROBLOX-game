--!strict
--[[
	NetConfig: anti-spam limits for client requests (the server enforces them with
	server/Core/RateLimit). One entry per Request* remote, added with the remote.

	These are not gameplay cooldowns: they only stop an exploiter firing a remote every
	frame. Keep them above what a fast human can do, or real players get ignored.
	Burst = most requests allowed back to back; PerSecond = long-run rate.
]]

local NetConfig = {
	RateLimit = {
		-- Starting point for a new Request* remote; tune per remote.
		Default = { Burst = 10, PerSecond = 10 },
		RequestM1 = { Burst = 8, PerSecond = 8 }, -- a fast clicker manages ~6-7 per second
		RequestDash = { Burst = 4, PerSecond = 3 }, -- the dash cooldown allows < 1 per second
		RequestSprint = { Burst = 10, PerSecond = 10 }, -- press + release = 2 per tap
		RequestPetInventory = { Burst = 3, PerSecond = 1 }, -- sent on join and when the menu opens
		RequestEquipPet = { Burst = 5, PerSecond = 3 }, -- menu clicks
		RequestPetCommand = { Burst = 6, PerSecond = 4 }, -- every lock-on and unlock (T / taps)
		RequestPetSkill = { Burst = 5, PerSecond = 4 }, -- keys 1-N (skills have 8 s cooldowns anyway)
		RequestLeaveRun = { Burst = 3, PerSecond = 1 }, -- one button press per run
		-- Only the PRESS is limited; a release always counts (like sprint). EXPERIMENTAL.
		RequestBlock = { Burst = 6, PerSecond = 4 }, -- ReblockDelay allows ~2 blocks a second
		RequestHeavy = { Burst = 3, PerSecond = 2 }, -- 3 s cooldown anyway
		-- EXPERIMENT wave arena. The rifle fires 8/s, and fire-rate perks stack (3 picks
		-- of Hair Trigger + Bullet Storm is ~16/s), so this sits well above that.
		RequestFire = { Burst = 30, PerSecond = 25 },
		RequestReload = { Burst = 3, PerSecond = 2 },
		RequestPickPerk = { Burst = 3, PerSecond = 2 },
		RequestRevivePet = { Burst = 4, PerSecond = 2 },
		RequestRecallPets = { Burst = 3, PerSecond = 2 }, -- 5 s cooldown anyway
		RequestBuyItem = { Burst = 5, PerSecond = 3 }, -- shop clicks
		RequestShopReady = { Burst = 3, PerSecond = 1 },
	},
}

return NetConfig
