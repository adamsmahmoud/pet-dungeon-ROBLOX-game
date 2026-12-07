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

local DamageService = require(script.Parent:WaitForChild("DamageService"))
local DataService = require(script.Parent:WaitForChild("DataService"))
local EnemyService = require(script.Parent:WaitForChild("EnemyService"))
local GunService = require(script.Parent:WaitForChild("GunService"))
local PetService = require(script.Parent:WaitForChild("PetService"))
local PlayerCombatService = require(script.Parent:WaitForChild("PlayerCombatService"))
local StageService = require(script.Parent:WaitForChild("StageService"))
local TrainingDummyService = require(script.Parent:WaitForChild("TrainingDummyService"))
local WaveService = require(script.Parent:WaitForChild("WaveService"))

-- Data first, so later systems (pets) can rely on DataService.onLoaded.
DataService.init()
DamageService.init()
PlayerCombatService.init()
PetService.init()
TrainingDummyService.init()
-- Enemies before the stage, which asks EnemyService for them.
EnemyService.init()
StageService.init()
-- EXPERIMENT wave arena: the rifle first, then the runs that hand it out.
GunService.init()
WaveService.init()

print("[Server] started")
