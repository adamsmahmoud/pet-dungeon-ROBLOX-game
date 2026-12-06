--!strict
--[[
	AnimationConfig: which animation plays for what, and their published ids.

	Where animations come from (see shared/Animations):
	- In Studio: the hand-keyed KeyframeSequences in ReplicatedStorage.Shared.Anims play
	  directly (Studio-only temporary ids), so nothing needs publishing to test.
	- Live game: the uploaded Animation asset ids below.

	The fist/dash/flinch clips were made and uploaded for the combat-game project; the
	experimental combat clips were uploaded for this game (owner: your Roblox account).
	An animation asset plays in any experience owned by the same account, so Dungeon
	Critters can reuse them. If this game is ever moved to a group, they have to be
	re-uploaded to that group.
]]

local AnimationConfig = {
	Published = {
		Dash_Back = "rbxassetid://128863673745815",
		Dash_Front = "rbxassetid://83088215706651",
		Dash_Left = "rbxassetid://125352876284673",
		Dash_Right = "rbxassetid://133114418754214",
		Fists_M1_1 = "rbxassetid://114413357129041",
		Fists_M1_2 = "rbxassetid://103498757326655",
		Fists_M1_3 = "rbxassetid://83199594870573",
		Flinch_1 = "rbxassetid://71900688132697",
		Flinch_2 = "rbxassetid://71200372140083",
		-- Roblox's own default R15 walk and idle (public, usable in any game). Read from
		-- the Animate script inside a rig built by CreateHumanoidModelFromDescription
		-- (2026-12-04). Played by the server on enemies, which have no running Animate.
		Walk = "rbxassetid://913402848",
		Idle = "rbxassetid://507766388",
		-- EXPERIMENTAL combat clips (ExperimentConfig), hand-keyed in Shared.Anims and
		-- uploaded 2026-12-06 through Open Cloud from build/anims (rojo build of each
		-- .model.json), so the live game shows exactly what the Studio playtest showed.
		-- Re-upload and replace the id whenever a .model.json changes.
		Stagger_Kneel = "rbxassetid://127766773287769",
		Block_Guard = "rbxassetid://135095062927761",
		Heavy_Charge = "rbxassetid://95758962903800",
		Heavy_Swing = "rbxassetid://127070113263694",
		Enemy_Strike = "rbxassetid://85896325248833",
	} :: { [string]: string },

	-- Reaction name -> animation(s). A list = alternate between them, so two flinches in a
	-- row don't look identical.
	Reactions = {
		Flinch = { "Flinch_1", "Flinch_2" },
		-- EXPERIMENTAL stagger (ExperimentConfig, not final). Hand-keyed kneel.
		Stagger = { "Stagger_Kneel" },
	} :: { [string]: { string } },

	-- Dash animation per direction (shared/Core/DashDirection picks the direction).
	Dash = {
		Front = "Dash_Front",
		Back = "Dash_Back",
		Left = "Dash_Left",
		Right = "Dash_Right",
	} :: { [string]: string },

	-- Name of the keyframe where an attack connects. Animations are re-timed so this
	-- keyframe lands exactly at the attack's Startup.
	HitKeyframe = "Hit",
	-- Blend time between animations. Short = snappy.
	FadeTime = 0.05,
}

return AnimationConfig
