--!strict
--[[
	Tags: CollectionService tag names, written once.

	A "tag" is a label you attach to any Instance (CollectionService:AddTag). Code can then
	ask "give me every Instance with this tag" or "does this model have the tag?". It's how
	the game knows a model is an enemy without hard-coding names or folders.

	Shared because the server (hits, pets in M2) and the client (lock-on in M3) both need
	the same name; a typo in one copy would silently break the other.
]]

local Tags = {
	-- Anything players and pets may attack. Must be a Model with a Humanoid.
	Enemy = "Enemy",
	-- A spawned pet Model (server-made). Enemies use it to find pets to attack; the client
	-- uses it to draw each pet's name and health bar.
	Pet = "Pet",

	-- Not tags but ATTRIBUTE names (values stored on an Instance that replicate to
	-- clients), kept here for the same reason: both sides must spell them the same.
	-- Set by WaveService on the Player (EXPERIMENT wave arena):
	InArena = "InArena", -- true while in a wave run: gun instead of melee, no lock-on
	Spectating = "Spectating", -- true while downed: watching a teammate until next wave
}

return Tags
