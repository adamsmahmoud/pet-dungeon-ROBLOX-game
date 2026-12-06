--!strict
--[[
	IconConfig: the uploaded Roblox image id of every UI icon, by short name.

	The pictures come from the gvesster "Free Icon Pack" (C:/AI-Lab/assets/icons, licence
	in the pack: free for commercial games; never edit, recolour or resell them). Each is
	copied into build/icons/<Name>.png and uploaded as its own Roblox image asset, the same
	way as the animations, so the live game shows exactly what the Studio playtest shows.
	An ImageLabel can only show an uploaded "rbxassetid://" image, never a file on your PC.

	Uploaded 2026-12-06 through Open Cloud as Decal assets (owner: your Roblox account).
	A Decal upload returns the DECAL's id; an ImageLabel needs the IMAGE id inside it, read
	from the Decal's Texture (InsertService:LoadAsset in Studio). The ids below are the
	image ids. Re-upload and replace an id whenever its picture changes.

	An empty id ("") means "not uploaded yet": the icon is simply blank, nothing breaks.

	| Name      | Pack file                       | Used by                            |
	| --------- | ------------------------------- | ---------------------------------- |
	| Clock     | Item/Clock 1st Outline          | results screen: Time               |
	| Key       | Item/Golden Key 1st Outline     | results screen: Rooms cleared      |
	| Sword     | Item/Sword 1st Outline          | results screen: Enemies defeated   |
	| Chest     | Item/Chest 1st Outline          | results screen: Rewards            |
	| Coin      | Currency/Golden Coin 1st Outline| results screen: coins earned       |
	| Paw       | Main/Paw 1st Outline            | results pet XP, HUD Pets button    |
	| Fire      | Main/Fire 1st Outline_1 (*)     | HUD: Ember Burst                   |
	| Lightning | Main/Lighting 1st Outline       | HUD: Chain Spark                   |

	(*) The pack names this file the wrong way round: "Fire 1st Outline" has NO dark outline,
	"Fire 1st Outline_1" has it.
]]

local IconConfig = {
	Images = {
		Clock = "rbxassetid://116231399106277",
		Key = "rbxassetid://95716474066660",
		Sword = "rbxassetid://96976617291666",
		Chest = "rbxassetid://87273307894980",
		Coin = "rbxassetid://84619048775652",
		Paw = "rbxassetid://73941480665934",
		Fire = "rbxassetid://72242231259571",
		Lightning = "rbxassetid://74670609778054",
	} :: { [string]: string },
}

return IconConfig
