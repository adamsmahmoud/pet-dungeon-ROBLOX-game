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
	},
}

return NetConfig
