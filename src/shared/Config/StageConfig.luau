--!strict
--[[
	StageConfig: the stage run: how it starts and which enemies each room holds.

	The rooms themselves are hand-built in Studio (Workspace.Stage, see StageService for
	what each room must contain). This file only says what goes IN them, so balancing a
	room means editing one line here, not the map.

	Rooms get harder one by one. Enemy types are EnemyConfig.Enemies keys.
	After the last room comes the boss room (M5), then a treasure chest.
]]

local StageConfig = {
	-- Step on the StartPad and the run begins this many seconds later, taking everyone
	-- standing on the pad at that moment (so a second player can hop on to join).
	StartCountdown = 3,
	-- How tall the "on the pad" box is above the pad (so jumping on it still counts).
	PadHeight = 8,

	-- One entry per room, in order: enemy type -> how many. Must match the number of
	-- RoomN models in Workspace.Stage.Rooms (StageService warns if not).
	Rooms = {
		-- 1: learn to dodge the dash. One Brute, not two: playtest 2026-12-04, two at once
		-- shredded a level-1 Ember Pup before the player could help.
		{ Brute = 1 },
		{ Brute = 2, Caster = 1 }, -- 2: a shooter behind the melee
		{ Brute = 1, Caster = 2, Warcaller = 1 }, -- 3: first shout
		{ Brute = 2, Caster = 1, Warcaller = 1 }, -- 4
		{ Brute = 3, Caster = 2, Warcaller = 1 }, -- 5: everything
	} :: { { [string]: number } },
	-- The boss room (Workspace.Stage.BossRoom), after the last room. Its adds are summoned
	-- by the boss itself (EnemyConfig.Enemies.Warden.Boss.Summon).
	BossRoom = { Warden = 1 } :: { [string]: number },
	-- The order types are interleaved in when a room spawns (see StageRules.spawnList).
	EnemyOrder = { "Brute", "Caster", "Warcaller", "Warden" },

	-- The chest after the boss: what each surviving party member gets (once per run).
	Chest = {
		Coins = 150,
		PetXp = 100, -- to each of your pets still alive (a level-1 pet reaches level 2 at 50)
	},
	-- Seconds after the boss falls before anyone still in the stage is sent back to the
	-- hub. Anyone who didn't open the chest by then gets its rewards anyway.
	VictoryTime = 30,
	DoorOpenTime = 1, -- seconds the door takes to fade away
	BusyNoticeInterval = 3, -- seconds between "a run is in progress" messages per player
}

return StageConfig
