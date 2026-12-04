--!strict
--[[
	EffectsConfig: asset ids and volumes for combat sounds.

	Free Creator Store audio from ProSoundEffects (Roblox's licensed sound library), so it
	can be used in any game. Asset ids are "rbxassetid://<number>" strings: a bare number
	loads nothing, often without an error.

	Spark colours and sizes are cosmetic, so they live as named constants at the top of
	client/EffectsController instead (they're not gameplay values).
]]

export type SoundSpec = {
	Id: string,
	Volume: number,
	PlaybackSpeed: number,
}

local EffectsConfig: { Sounds: { [string]: SoundSpec } } = {
	Sounds = {
		-- "Video Game Effects 13 (SFX)": fight punches and kicks
		Punch = { Id = "rbxassetid://9120419946", Volume = 0.8, PlaybackSpeed = 1.1 },
	},
}

return EffectsConfig
