--!strict
--[[
	MinimapController (client, cosmetic): a square minimap in the top right corner (it was
	round, under the saved coins, until those were removed 2026-12-07), while you're in
	the wave arena (Player attribute Tags.InArena). Added 2026-12-07.

	What it shows, as dots around you (you are the white dot in the middle):
	  red          enemies (bigger dark red = the boss, orange = an elite)
	  green        your pets
	  blue         teammates
	  gold         the Critter Shop's stall while it's up
	Anything further than RANGE studs (to the map's edge, straight ahead or sideways) is
	pinned to the edge as a faded dot, so you still know which way it is.

	"Heads-up" map: it turns with your camera, so UP on the map is where you're looking.
	That's the usual choice for a third-person shooter: an enemy dot on the left of the
	map is on your left on screen, no mental rotation needed.

	Only reads what every client already sees (tagged models in Workspace), so it gives
	nothing away. A burrowed enemy loses its Enemy tag on the server while underground,
	so it vanishes from the map too, as it should. Look values are constants here
	(cosmetic, not Config).
]]

local CollectionService = game:GetService("CollectionService")
local Players = game:GetService("Players")
local ReplicatedStorage = game:GetService("ReplicatedStorage")
local RunService = game:GetService("RunService")
local Workspace = game:GetService("Workspace")

local Shared = ReplicatedStorage:WaitForChild("Shared")
local Tags = require(Shared:WaitForChild("Tags"))

local UiKit = require(script.Parent:WaitForChild("UiKit"))

-- Look. Sizes are reference px (UiKit.autoScale); the position is real screen px.
local SIZE = 170 -- the map's width and height
local EDGE_GAP = 12 -- from the screen's right edge
local TOP = 12 -- from the top (below Roblox's top bar)
local CORNER = 10 -- slight rounding, like the house-style boxes
local RANGE = 120 -- studs from you to the map's edge (straight ahead or sideways)
local RIM_INSET = 6 -- px: out-of-range dots sit this far inside the edge
local BACK_COLOR = Color3.fromHex("#161924") -- the panels' dark slate
local BACK_TRANSPARENCY = 0.3
local RIM_COLOR = Color3.fromHex("#ffc93c") -- the panels' gold
local RIM_THICKNESS = 3
local FAR_TRANSPARENCY = 0.5 -- out-of-range dots are faded

type DotStyle = { size: number, color: Color3 }
local STYLES: { [string]: DotStyle } = {
	Enemy = { size = 8, color = Color3.fromRGB(235, 60, 55) },
	Elite = { size = 10, color = Color3.fromRGB(255, 150, 40) },
	Boss = { size = 16, color = Color3.fromRGB(170, 20, 30) },
	Pet = { size = 7, color = Color3.fromRGB(90, 220, 110) },
	Teammate = { size = 9, color = Color3.fromRGB(90, 160, 255) },
	Shop = { size = 12, color = RIM_COLOR },
}

local MinimapController = {}

local player = Players.LocalPlayer
local map: Frame
local dots: { Frame } = {} -- reused every frame; extras are hidden
local used = 0 -- dots placed this frame

-- A round frame of `size` reference px with an outline (dots, the "you" marker).
local function circle(parent: Instance, size: number, color: Color3): Frame
	local frame = Instance.new("Frame")
	frame.AnchorPoint = Vector2.new(0.5, 0.5)
	frame.Size = UDim2.fromOffset(size, size)
	frame.BackgroundColor3 = color
	frame.BorderSizePixel = 0
	local corner = Instance.new("UICorner")
	corner.CornerRadius = UDim.new(0.5, 0)
	corner.Parent = frame
	local stroke = Instance.new("UIStroke")
	stroke.Color = UiKit.Outline
	stroke.Thickness = 1.5
	stroke.Parent = frame
	frame.Parent = parent
	return frame
end

-- Puts the next pooled dot for a thing at `position` (world), drawn as `style`.
-- `forward` and `right` are the camera's flat directions; `origin` is you.
local function place(position: Vector3, style: DotStyle, origin: Vector3, forward: Vector3, right: Vector3)
	local offset = position - origin
	-- Map coordinates: x = how far to your right, y = how far AHEAD (screen up = ahead).
	local x = offset:Dot(right)
	local y = offset:Dot(forward)
	local radius = SIZE / 2
	local scale = radius / RANGE
	local px, py = x * scale, -y * scale -- GUI y grows downwards
	-- Square map: something is off the map when EITHER coordinate passes the edge. It's
	-- pulled straight back towards you until it touches the edge, keeping its direction.
	local limit = radius - RIM_INSET
	local biggest = math.max(math.abs(px), math.abs(py))
	local far = biggest > limit
	if far then
		local pinned = limit / biggest
		px, py = px * pinned, py * pinned
	end

	used += 1
	local dot: Frame
	local pooled: Frame? = dots[used]
	if pooled then
		dot = pooled
	else
		dot = circle(map, style.size, style.color)
		dots[used] = dot
	end
	dot.Visible = true
	dot.Size = UDim2.fromOffset(style.size, style.size)
	dot.BackgroundColor3 = style.color
	dot.BackgroundTransparency = if far then FAR_TRANSPARENCY else 0
	dot.Position = UDim2.new(0.5, px, 0.5, py)
	-- The boss is drawn over the rest (it matters most).
	dot.ZIndex = if style == STYLES.Boss then 3 else 2
end

local function rootOf(model: Instance): BasePart?
	local root = model:FindFirstChild("HumanoidRootPart") or model:FindFirstChild("Root")
	return if root and root:IsA("BasePart") then root else nil
end

local function update()
	local inArena = player:GetAttribute(Tags.InArena) == true
	map.Visible = inArena
	used = 0
	local camera = Workspace.CurrentCamera
	local character = player.Character
	local myRoot = character and rootOf(character)
	if inArena and camera and myRoot then
		local origin = myRoot.Position
		-- The camera's look direction, flattened onto the ground.
		local look = camera.CFrame.LookVector
		local forward = Vector3.new(look.X, 0, look.Z)
		if forward.Magnitude < 1e-3 then
			forward = Vector3.new(0, 0, -1) -- looking straight down: any direction will do
		end
		forward = forward.Unit
		local right = forward:Cross(Vector3.yAxis) -- 90° clockwise from forward, seen from above

		-- The shop stall (only in the arena while the shop is open).
		local arena = Workspace:FindFirstChild("Arena")
		local stall = arena and arena:FindFirstChild("ShopStall")
		if stall and stall:IsA("Model") then
			place(stall:GetPivot().Position, STYLES.Shop, origin, forward, right)
		end
		-- Teammates.
		for _, other in Players:GetPlayers() do
			if other ~= player and other:GetAttribute(Tags.InArena) == true then
				local root = other.Character and rootOf(other.Character)
				if root then
					place(root.Position, STYLES.Teammate, origin, forward, right)
				end
			end
		end
		-- Your pets.
		for _, pet in CollectionService:GetTagged(Tags.Pet) do
			if pet:GetAttribute("OwnerId") == player.UserId and pet:GetAttribute("Stowed") ~= true then
				local root = rootOf(pet)
				if root then
					place(root.Position, STYLES.Pet, origin, forward, right)
				end
			end
		end
		-- Enemies last, so they draw over pets and teammates.
		for _, enemy in CollectionService:GetTagged(Tags.Enemy) do
			local humanoid = enemy:FindFirstChildOfClass("Humanoid")
			local root = rootOf(enemy)
			if root and humanoid and humanoid.Health > 0 then
				local style = if enemy:GetAttribute("Boss") == true
					then STYLES.Boss
					elseif enemy:GetAttribute("Elite") ~= nil then STYLES.Elite
					else STYLES.Enemy
				place(root.Position, style, origin, forward, right)
			end
		end
	end
	for i = used + 1, #dots do
		dots[i].Visible = false
	end
end

function MinimapController.init()
	local gui = Instance.new("ScreenGui")
	gui.Name = "Minimap"
	gui.ResetOnSpawn = false
	gui.ZIndexBehavior = Enum.ZIndexBehavior.Sibling

	local frame = circle(gui, SIZE, BACK_COLOR)
	frame.Name = "Map"
	local mapCorner = frame:FindFirstChildOfClass("UICorner")
	if mapCorner then
		mapCorner.CornerRadius = UDim.new(0, CORNER) -- square map (the dots stay round)
	end
	frame.AnchorPoint = Vector2.new(1, 0) -- by its top-right corner
	frame.Position = UDim2.new(1, -EDGE_GAP, 0, TOP)
	frame.BackgroundTransparency = BACK_TRANSPARENCY
	frame.Visible = false
	local rim = frame:FindFirstChildOfClass("UIStroke")
	if rim then
		rim.Color = RIM_COLOR
		rim.Thickness = RIM_THICKNESS
	end
	UiKit.autoScale(frame) -- scales around its anchor: the top-right corner stays put
	map = frame

	-- You: a white dot in the middle with a short tick pointing up (= where you look).
	local me = circle(frame, 12, Color3.new(1, 1, 1))
	me.Position = UDim2.fromScale(0.5, 0.5)
	me.ZIndex = 4
	local tick = Instance.new("Frame")
	tick.AnchorPoint = Vector2.new(0.5, 1)
	tick.Position = UDim2.new(0.5, 0, 0.5, -7)
	tick.Size = UDim2.fromOffset(3, 10)
	tick.BackgroundColor3 = Color3.new(1, 1, 1)
	tick.BorderSizePixel = 0
	tick.ZIndex = 4
	tick.Parent = frame

	gui.Parent = player:WaitForChild("PlayerGui")
	RunService.RenderStepped:Connect(update)
end

return MinimapController
