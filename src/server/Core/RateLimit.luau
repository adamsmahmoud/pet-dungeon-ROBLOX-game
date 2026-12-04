--!strict
--[[
	RateLimit (server-only pure logic): a "token bucket" per player.

	How a token bucket works:
	  - Each player has a bucket holding up to `Burst` tokens. It starts full.
	  - Every request spends 1 token. No token left = the request is refused.
	  - Tokens refill at `PerSecond` per second, never above `Burst`.
	So a human can do a quick flurry (up to Burst requests at once), but nobody can
	keep up more than PerSecond requests per second for long. An exploiter firing a
	remote every frame (60+/s) gets refused almost every time, so the server does
	almost no work for them.

	Why it lives in server/Core: it's pure logic (plain numbers in, boolean out, no
	`game`, no `task`), so Lune can test it on the PC. It sits on the server side
	because only the server enforces limits; nothing here would help a client.
]]

local RateLimit = {}

export type Settings = {
	Burst: number, -- most requests allowed back to back
	PerSecond: number, -- long-run requests per second
}

type Bucket = { tokens: number, updatedAt: number }

-- Keyed by `any` so the server can use the Player object and tests can use strings.
export type Limiter = {
	settings: Settings,
	buckets: { [any]: Bucket },
}

function RateLimit.new(settings: Settings): Limiter
	return { settings = settings, buckets = {} }
end

-- Spends one token for `key` if it has one. Returns true = allowed, false = refused.
-- `now` is passed in (instead of read from os.clock here) so tests control time.
function RateLimit.allow(limiter: Limiter, key: any, now: number): boolean
	local s = limiter.settings
	local bucket = limiter.buckets[key]
	if not bucket then
		-- First request from this key: a full bucket.
		bucket = { tokens = s.Burst, updatedAt = now }
		limiter.buckets[key] = bucket
	end

	-- Refill for the time since the last request, capped at Burst.
	-- math.max(..., 0) guards against `now` going backwards.
	local elapsed = math.max(now - bucket.updatedAt, 0)
	bucket.tokens = math.min(s.Burst, bucket.tokens + elapsed * s.PerSecond)
	bucket.updatedAt = now

	if bucket.tokens >= 1 then
		bucket.tokens -= 1
		return true
	end
	return false
end

-- Forget a key (call when the player leaves), so the table doesn't grow forever.
function RateLimit.forget(limiter: Limiter, key: any)
	limiter.buckets[key] = nil
end

return RateLimit
