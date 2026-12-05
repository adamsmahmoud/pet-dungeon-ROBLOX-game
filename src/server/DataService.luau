--!strict
--[[
	DataService (server): loads, holds and saves every player's data with ProfileStore.

	What ProfileStore does for us (so we don't write it ourselves):
	- "Session locking": only ONE server can have a player's profile open at a time. If the
	  player hops servers before the old one finished saving, the new server waits instead
	  of loading stale data. This is what stops item duplication and lost progress.
	- Auto-saves every few minutes, and saves when the session ends (player leaves or the
	  server shuts down).

	How the rest of the game uses it:
	- DataService.get(player) returns the player's data table (nil while still loading).
	  Gameplay reads and changes that table directly; ProfileStore saves whatever is in it.
	- Values the client must SEE (coins, crystals, level) are copied onto the Player as
	  Attributes by DataService.publish(player). Attributes replicate to clients
	  automatically; clients can read them but can't change the server's copy.

	Studio: by default playtests use ProfileStore.Mock, a throwaway store that's forgotten
	when the test ends, so testing can never damage real saves (ProfileStore's docs
	recommend this). Set USE_LIVE_DATA_IN_STUDIO = true to test real saving in Studio; that
	also needs "Enable Studio Access to API Services" on in Game Settings > Security.
]]

local Players = game:GetService("Players")
local RunService = game:GetService("RunService")
local ServerScriptService = game:GetService("ServerScriptService")

local ProfileStore = require(ServerScriptService:WaitForChild("ServerPackages"):WaitForChild("ProfileStore"))
local DataConfig = require(script.Parent:WaitForChild("Config"):WaitForChild("DataConfig"))

-- Debug switch, not a gameplay value: see the header comment.
local USE_LIVE_DATA_IN_STUDIO = false
-- Shown to a player whose data couldn't be loaded safely.
local KICK_MESSAGE = "Your data couldn't be loaded. Please rejoin in a moment."

-- Exported so other services can name these types (e.g. DataService.PetRecord).
export type PlayerData = DataConfig.PlayerData
export type PetRecord = DataConfig.PetRecord
-- The parts of a ProfileStore Profile we use. (Its own exported type is generic and
-- mixes the data with a JSON type, which makes strict mode noisy; this is the same object.)
type Profile = {
	Data: PlayerData,
	AddUserId: (self: Profile, userId: number) -> (),
	Reconcile: (self: Profile) -> (),
	EndSession: (self: Profile) -> (),
	OnSessionEnd: { Connect: (self: any, listener: () -> ()) -> any },
}

local DataService = {}

local profiles: { [Player]: Profile } = {}
local loadedListeners: { (Player, PlayerData) -> () } = {}

local playerStore = ProfileStore.New(DataConfig.StoreName, DataConfig.Template)
local store = if RunService:IsStudio() and not USE_LIVE_DATA_IN_STUDIO then playerStore.Mock else playerStore

-- The player's data, or nil if it hasn't loaded yet (or the player is leaving).
-- Always nil-check: a request can arrive in the second before the data has loaded.
function DataService.get(player: Player): PlayerData?
	local profile = profiles[player]
	return if profile then profile.Data else nil
end

-- Runs `listener` once a player's data is ready (immediately for players already loaded).
function DataService.onLoaded(listener: (Player, PlayerData) -> ())
	table.insert(loadedListeners, listener)
	for player, profile in profiles do
		task.spawn(listener, player, profile.Data)
	end
end

-- Copies the values the client needs to see onto the Player as Attributes.
-- Call it after changing any of them.
function DataService.publish(player: Player)
	local data = DataService.get(player)
	if not data then
		return
	end
	player:SetAttribute("Coins", data.Coins)
	player:SetAttribute("Crystals", data.Crystals)
	player:SetAttribute("Level", data.Level)
	player:SetAttribute("PetSlots", data.PetSlots)
end

-- Adds (or with a negative amount, removes) coins and shows the new total to the client.
-- Returns false if the player's data isn't loaded (nothing changed then).
function DataService.addCoins(player: Player, amount: number): boolean
	local data = DataService.get(player)
	if not data or amount ~= amount then -- `amount ~= amount` = NaN
		return false
	end
	data.Coins = math.max(data.Coins + math.floor(amount), 0)
	DataService.publish(player)
	return true
end

local function onPlayerAdded(player: Player)
	-- StartSessionAsync waits (yields) until the profile is free and loaded. `Cancel` is
	-- asked repeatedly while waiting: returning true gives up, here when the player left.
	-- (Cast to `any`: ProfileStore's type for these params forgot to list `Cancel`, which
	-- its docs describe.)
	local params: any = {
		Cancel = function()
			return player.Parent ~= Players
		end,
	}
	local profile: Profile? = store:StartSessionAsync(`Player_{player.UserId}`, params) :: any

	if profile == nil then
		-- Another server still holds the session, or the load was cancelled. Kicking is
		-- ProfileStore's recommended answer: playing on with blank data could overwrite the
		-- real save later.
		if player.Parent == Players then
			player:Kick(KICK_MESSAGE)
		end
		return
	end

	profile:AddUserId(player.UserId) -- links the save to the player's account (GDPR requests)
	profile:Reconcile() -- fills in any keys added to the Template since this save was made

	-- The session can end without the player leaving (e.g. another server took it over).
	-- Then this server must stop using the data at once.
	profile.OnSessionEnd:Connect(function()
		profiles[player] = nil
		if player.Parent == Players then
			player:Kick(KICK_MESSAGE)
		end
	end)

	if player.Parent ~= Players then
		-- Left while loading: close the session right away.
		profile:EndSession()
		return
	end

	profiles[player] = profile
	DataService.publish(player)
	print(`[DataService] loaded {player.Name} (Level {profile.Data.Level}, {profile.Data.Coins} coins)`)
	for _, listener in loadedListeners do
		task.spawn(listener, player, profile.Data)
	end
end

local function onPlayerRemoving(player: Player)
	local profile = profiles[player]
	if profile then
		-- Final save + releases the session lock so the next server can load it.
		profile:EndSession()
	end
end

function DataService.init()
	if store == playerStore then
		print("[DataService] using the LIVE data store")
	else
		print("[DataService] Studio: using ProfileStore.Mock (nothing is saved after this test)")
	end
	Players.PlayerAdded:Connect(onPlayerAdded)
	Players.PlayerRemoving:Connect(onPlayerRemoving)
	-- Players who joined before this script ran (common in Studio playtests).
	for _, player in Players:GetPlayers() do
		task.spawn(onPlayerAdded, player)
	end
	-- No BindToClose needed: ProfileStore ends every session and saves on shutdown itself.
end

return DataService
