--!strict
--[[
	Net: every RemoteEvent in the game, declared once.

	A RemoteEvent is the only way the client and the server talk to each other.
	Naming rule: Request* = the client asks the server; everything else = the server tells clients.

	How it works:
	- On the SERVER, requiring this module creates a Folder "Remotes" in ReplicatedStorage
	  with one RemoteEvent per entry below.
	- On the CLIENT, requiring it waits (WaitForChild) for those same remotes to replicate.
	Both sides get the same typed table, so `Net.RequestSomething` autocompletes and
	type-checks, and no other file ever creates a remote or finds one by a string name.

	Adding a remote = adding one line to the table at the bottom, e.g.
	    RequestJump = remote("RequestJump"), -- () client asks to jump
	Every Request* handler on the server is rate-limited (see server/Core/RateLimit).
]]

local ReplicatedStorage = game:GetService("ReplicatedStorage")
local RunService = game:GetService("RunService")

local FOLDER_NAME = "Remotes"
local IS_SERVER = RunService:IsServer()

local folder: Instance
if IS_SERVER then
	folder = Instance.new("Folder")
	folder.Name = FOLDER_NAME
	-- Parented at the very end, once every remote exists, so a client can never see
	-- a half-filled folder.
else
	-- If this ever hangs, Studio prints "Infinite yield possible": the server Main
	-- script didn't run or didn't require Net.
	folder = ReplicatedStorage:WaitForChild(FOLDER_NAME)
end

-- Unused until the first remote is added below. The comment tells selene (the linter)
-- that's on purpose; delete the comment once a remote uses this function.
-- selene: allow(unused_variable)
local function remote(name: string): RemoteEvent
	if IS_SERVER then
		local r = Instance.new("RemoteEvent")
		r.Name = name
		r.Parent = folder
		return r
	end
	return folder:WaitForChild(name) :: RemoteEvent
end

local Net = {
	-- Client -> server (Request*)

	-- Server -> client
}

if IS_SERVER then
	folder.Parent = ReplicatedStorage
end

return Net
