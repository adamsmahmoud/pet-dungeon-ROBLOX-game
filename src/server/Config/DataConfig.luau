--!strict
--[[
	DataConfig (server-only): what a player's save file looks like, and its starting values.

	The Template is the save file a brand-new player gets. ProfileStore's Reconcile() also
	uses it to fill in any key an OLDER save is missing, so adding a field here later is
	safe: existing players simply get the default value for it.

	Rules for the template (ProfileStore saves it as JSON):
	- Only numbers, strings, booleans and tables of those. No Instances, Vector3s or Color3s.
	- Never rename or remove a key once real players have saved data: their old value
	  would be lost (renamed) or left behind as junk (removed).

	Server-only (src/server/Config) because no client needs it: clients only see the few
	values DataService copies onto the Player as Attributes.
]]

-- One owned pet. Saved under a unique id ("uid", a GUID made when the pet is granted),
-- not under its type, so a player can own two of the same pet later (eggs, M6).
-- The level isn't saved: it's worked out from Xp (Core/PetRules.levelForXp), so the two
-- can never disagree.
export type PetRecord = {
	Id: string, -- the pet type, a key of PetConfig.Pets
	Xp: number, -- total XP earned
}

-- Everything one player saves. Grows as systems arrive (loot in M5, ...).
export type PlayerData = {
	Coins: number, -- general currency, spent in the hub shops
	Crystals: number, -- premium currency for high-tier purchases and rerolls
	Level: number,
	XP: number,
	PetSlots: number, -- how many pets can be equipped at once (raised by milestones)
	OwnedPets: { [string]: PetRecord }, -- uid -> pet
	EquippedPets: { string }, -- uids of owned pets, at most PetSlots long, oldest first
	StarterPetsGiven: boolean, -- so starters are granted once, not every time the list is empty
}

local Template: PlayerData = {
	Coins = 0,
	Crystals = 0,
	Level = 1,
	XP = 0,
	PetSlots = 1, -- every player starts with 1 pet slot (design decision)
	OwnedPets = {},
	EquippedPets = {},
	StarterPetsGiven = false,
}

local DataConfig = {
	-- The DataStore name. Changing it starts everyone from a fresh save (a new, empty
	-- store), which is how you "reset" all data before release.
	StoreName = "PlayerData_v1",
	Template = Template,
}

return DataConfig
