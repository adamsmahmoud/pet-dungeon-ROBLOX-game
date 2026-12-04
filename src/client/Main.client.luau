--!strict
--[[
	Client entry point: the ONLY LocalScript (the `.client.luau` ending makes Rojo
	create a LocalScript). It lives in StarterPlayerScripts, so it runs once per player
	when they join, and keeps running across respawns.

	Adding a controller: create src/client/<Name>Controller.luau with an init() that
	doesn't yield, then require it here and call init() below.
]]

print("[Client] started")
