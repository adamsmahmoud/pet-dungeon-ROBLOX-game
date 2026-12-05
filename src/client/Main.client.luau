--!strict
--[[
	Client entry point: the ONLY LocalScript (the `.client.luau` ending makes Rojo
	create a LocalScript). It lives in StarterPlayerScripts, so it runs once per player
	when they join, and keeps running across respawns.

	Adding a controller: create src/client/<Name>Controller.luau with an init() that
	doesn't yield, then require it here and call init() below.
]]

local ActionController = require(script.Parent:WaitForChild("ActionController"))
local CameraController = require(script.Parent:WaitForChild("CameraController"))
local EffectsController = require(script.Parent:WaitForChild("EffectsController"))
local EnemyBarsController = require(script.Parent:WaitForChild("EnemyBarsController"))
local HudController = require(script.Parent:WaitForChild("HudController"))
local LockOnController = require(script.Parent:WaitForChild("LockOnController"))
local PetController = require(script.Parent:WaitForChild("PetController"))
local PetMenuController = require(script.Parent:WaitForChild("PetMenuController"))
local PetSkillController = require(script.Parent:WaitForChild("PetSkillController"))
local RunResultController = require(script.Parent:WaitForChild("RunResultController"))
local TouchControlsController = require(script.Parent:WaitForChild("TouchControlsController"))

HudController.init()
EffectsController.init()
EnemyBarsController.init()
CameraController.init()
LockOnController.init()
ActionController.init()
PetController.init()
PetMenuController.init()
PetSkillController.init()
RunResultController.init()
TouchControlsController.init()

print("[Client] started")
