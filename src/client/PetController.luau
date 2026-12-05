--!strict
--[[
	PetController (client): the R pet command, and the name + health bar over every pet.

	R command
	  PC: R | Gamepad: X | Mobile: the SIC 'EM button (TouchControlsController)
	  Locked on (LockOnController) -> asks the server to send your pets at that enemy.
	  Not locked on -> a top-centre message, and pets keep their default behaviour.
	The client only ASKS: the server checks the target is a living enemy in range before
	any pet listens (PetService).

	Name tags: every Model tagged Tags.Pet (CollectionService) gets a BillboardGui, a GUI
	that floats over a part in the 3D world and always faces the camera. It reads the
	Attributes the server keeps on the pet (PetName, Level, Health, MaxHealth), so it
	updates by itself. Built on the client because it's purely cosmetic; the GUIs live in
	this player's PlayerGui with Adornee pointing at the pet (Adornee = "draw over this
	part"), so nothing is added to the server's pet model.
]]

local CollectionService = game:GetService("CollectionService")
local Players = game:GetService("Players")
local ReplicatedStorage = game:GetService("ReplicatedStorage")
local UserInputService = game:GetService("UserInputService")

local Shared = ReplicatedStorage:WaitForChild("Shared")
local Net = require(Shared:WaitForChild("Net"))
local Tags = require(Shared:WaitForChild("Tags"))

local HudController = require(script.Parent:WaitForChild("HudController"))
local LockOnController = require(script.Parent:WaitForChild("LockOnController"))

-- Key bindings and look (not gameplay values).
local KEY_COMMAND = Enum.KeyCode.R
local PAD_COMMAND = Enum.KeyCode.ButtonX
local NOT_LOCKED_MESSAGE = "You must be locked on an enemy to target them!"
local TAG_SIZE = UDim2.fromOffset(110, 34)
local TAG_OFFSET = Vector3.new(0, 2.6, 0) -- studs above the pet's centre
local TAG_MAX_DISTANCE = 80 -- studs: tags further than this are hidden
local MY_PET_COLOR = Color3.fromRGB(90, 220, 110)
local OTHER_PET_COLOR = Color3.fromRGB(110, 170, 255)
local BAR_BACK_COLOR = Color3.fromRGB(40, 20, 25)
local OUTLINE_COLOR = Color3.fromRGB(20, 20, 28)

local PetController = {}

local player = Players.LocalPlayer
local tags: { [Instance]: BillboardGui } = {}

function PetController.command()
	local target = LockOnController.getTarget()
	if not target then
		HudController.showMessage(NOT_LOCKED_MESSAGE)
		return
	end
	Net.RequestPetCommand:FireServer(target)
end

---------------------------------------------------------------------------------------
-- Name tags
---------------------------------------------------------------------------------------

local function numberAttribute(model: Instance, name: string): number
	local value = model:GetAttribute(name)
	return if typeof(value) == "number" then value else 0
end

local function addTag(model: Instance)
	if tags[model] or not model:IsA("Model") then
		return
	end
	local root = model:WaitForChild("Root", 10)
	-- Checked again after the wait: the pet may have been removed meanwhile, or another
	-- thread may have built its tag already.
	if not (root and root:IsA("BasePart")) or tags[model] or not CollectionService:HasTag(model, Tags.Pet) then
		return
	end

	local gui = Instance.new("BillboardGui")
	gui.Name = "PetTag"
	gui.Adornee = root
	gui.Size = TAG_SIZE
	gui.StudsOffsetWorldSpace = TAG_OFFSET
	gui.MaxDistance = TAG_MAX_DISTANCE
	gui.AlwaysOnTop = true
	gui.ResetOnSpawn = false

	local name = Instance.new("TextLabel")
	name.Size = UDim2.fromScale(1, 0.6)
	name.BackgroundTransparency = 1
	name.Font = Enum.Font.FredokaOne
	name.TextScaled = true
	name.TextColor3 = Color3.new(1, 1, 1)
	name.Parent = gui
	local nameStroke = Instance.new("UIStroke")
	nameStroke.Color = OUTLINE_COLOR
	nameStroke.Thickness = 1.5
	nameStroke.Parent = name

	local bar = Instance.new("Frame")
	bar.Position = UDim2.fromScale(0.1, 0.68)
	bar.Size = UDim2.fromScale(0.8, 0.26)
	bar.BackgroundColor3 = BAR_BACK_COLOR
	bar.BorderSizePixel = 0
	bar.Parent = gui
	local barCorner = Instance.new("UICorner")
	barCorner.CornerRadius = UDim.new(0, 4)
	barCorner.Parent = bar
	local barStroke = Instance.new("UIStroke")
	barStroke.Color = OUTLINE_COLOR
	barStroke.Thickness = 1.5
	barStroke.Parent = bar

	local fill = Instance.new("Frame")
	fill.BorderSizePixel = 0
	fill.BackgroundColor3 = if model:GetAttribute("OwnerId") == player.UserId then MY_PET_COLOR else OTHER_PET_COLOR
	fill.Parent = bar
	local fillCorner = Instance.new("UICorner")
	fillCorner.CornerRadius = UDim.new(0, 4)
	fillCorner.Parent = fill

	local function refresh()
		local petName = model:GetAttribute("PetName")
		name.Text = `{if typeof(petName) == "string" then petName else "Pet"}  Lv.{numberAttribute(model, "Level")}`
		local maxHealth = numberAttribute(model, "MaxHealth")
		local fraction = if maxHealth > 0 then math.clamp(numberAttribute(model, "Health") / maxHealth, 0, 1) else 0
		fill.Size = UDim2.fromScale(fraction, 1)
	end
	refresh()
	-- Connections on the pet die with it when the server destroys the model.
	model.AttributeChanged:Connect(refresh)

	gui.Parent = player:WaitForChild("PlayerGui")
	tags[model] = gui
end

local function removeTag(model: Instance)
	local gui = tags[model]
	if gui then
		gui:Destroy()
		tags[model] = nil
	end
end

function PetController.init()
	UserInputService.InputBegan:Connect(function(input, gameProcessed)
		if gameProcessed then
			return -- typing in chat, clicking UI
		end
		if input.KeyCode == KEY_COMMAND or input.KeyCode == PAD_COMMAND then
			PetController.command()
		end
	end)

	-- Tags for pets that exist now and every pet that appears later.
	CollectionService:GetInstanceAddedSignal(Tags.Pet):Connect(function(model)
		task.spawn(addTag, model) -- addTag may wait for the Root part
	end)
	CollectionService:GetInstanceRemovedSignal(Tags.Pet):Connect(removeTag)
	for _, model in CollectionService:GetTagged(Tags.Pet) do
		task.spawn(addTag, model)
	end
end

return PetController
