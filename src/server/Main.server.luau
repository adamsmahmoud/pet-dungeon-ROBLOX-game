--!strict
--[[
	Server entry point: the ONLY server Script (the `.server.luau` ending makes Rojo
	create a Script; plain `.luau` files become ModuleScripts, which don't run on their own).
	It requires every service and calls its init() in a fixed order, so there's one place
	that shows what runs on the server and in what order.

	Adding a service: create src/server/<Name>Service.luau with an init() that doesn't
	yield, then require it here and call init() below.
]]

local ReplicatedStorage = game:GetService("ReplicatedStorage")

-- Net first: requiring it on the server creates the RemoteEvents, so they exist
-- before any client's Net starts waiting for them.
require(ReplicatedStorage:WaitForChild("Shared"):WaitForChild("Net"))

local DataService = require(script.Parent:WaitForChild("DataService"))
local PetService = require(script.Parent:WaitForChild("PetService"))
local PlayerCombatService = require(script.Parent:WaitForChild("PlayerCombatService"))
local TrainingDummyService = require(script.Parent:WaitForChild("TrainingDummyService"))

-- Data first, so later systems (pets) can rely on DataService.onLoaded.
DataService.init()
PlayerCombatService.init()
PetService.init()
TrainingDummyService.init()

print("[Server] started")
