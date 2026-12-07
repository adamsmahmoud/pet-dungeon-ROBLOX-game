--!strict
--[[
	PetSkillController (client): YOUR PETS' CARD, bottom left of the screen (moved there
	2026-12-06 after playtesting: pet health was only on the floating name tags, which are
	hard to read mid-fight). One row per pet of yours, stacked upwards:

	  [skill icon]  Ember Pup  Lv.5
	   1 (key)      [=========----] 86 / 100     <- health bar, red when low
	   cooldown     Ember Burst 3.2s             <- skill name + seconds left, or "ready"
	  G  Recall pets                            <- wave arena only (setRecall)

	No background behind the rows (playtest 2026-12-06: like the icons, it reads better
	floating); every text has its own black outline so it stays readable on any scene.
	The recall line replaced a big Recall button on the wave HUD: the key on keyboards,
	and the whole line is tappable on phones.

	EXPERIMENTAL pet skills (ExperimentConfig.PetSkills, not final): keys 1-5 fire the skill
	of your pet in equip slot 1-5. The row's icon is also a button that can be clicked or
	TAPPED, so this works on mobile too. A pet without a skill shows a paw instead.

	The client only ASKS (Net.RequestPetSkill(slot)); PetService checks the cooldown, stun,
	target and range and deals the damage. Everything shown comes from the Attributes the
	server keeps on each pet model:
	  OwnerId        whose pet it is (only YOUR pets get a row)
	  Slot           its equip slot = which key fires it, and the row order
	  PetId          its type, to look up its skill in ExperimentConfig
	  PetName, Level, Health, MaxHealth
	  SkillReadyAt   server time the skill is ready again
	  Uid            which owned pet it is
	A dead pet's model is removed. In the wave arena its row STAYS (playtest 2026-12-07),
	marked dead: the name struck through in red, an empty "DEAD" health bar, a grey icon.
	WaveHudController passes the arena's dead-pet list (setDeadPets) so a row knows its
	pet died rather than was unequipped; a revive brings the live row back. Outside the
	arena nothing says a pet died, so its row just disappears as before.
]]

local CollectionService = game:GetService("CollectionService")
local Players = game:GetService("Players")
local ReplicatedStorage = game:GetService("ReplicatedStorage")
local RunService = game:GetService("RunService")
local UserInputService = game:GetService("UserInputService")
local Workspace = game:GetService("Workspace")

local Shared = ReplicatedStorage:WaitForChild("Shared")
local Net = require(Shared:WaitForChild("Net"))
local Tags = require(Shared:WaitForChild("Tags"))
local ExperimentConfig = require(Shared:WaitForChild("Config"):WaitForChild("ExperimentConfig"))

local UiKit = require(script.Parent:WaitForChild("UiKit"))

-- Keys (not gameplay values). Key N = slot N.
local SLOT_KEYS: { [Enum.KeyCode]: number } = {
	[Enum.KeyCode.One] = 1,
	[Enum.KeyCode.Two] = 2,
	[Enum.KeyCode.Three] = 3,
	[Enum.KeyCode.Four] = 4,
	[Enum.KeyCode.Five] = 5,
}
local MAX_ROWS = 5

-- Look (cosmetic). Sizes are reference px on a 1280x720 screen (UiKit.autoScale).
local MARGIN = 16 -- from the left and bottom edges
-- On a touch-only screen Roblox's thumbstick lives in the bottom left, so the card sits
-- higher there (fraction of the screen height from the bottom). UNTESTED on a phone.
local TOUCH_LIFT = 0.4
local ROW_SIZE = Vector2.new(330, 80)
local ROW_GAP = 8
local ICON_SIZE = 64
local ICON_X = 8
local INFO_X = ICON_X + ICON_SIZE + 12 -- where the name, bar and skill line start
local INFO_WIDTH = ROW_SIZE.X - INFO_X - 10
local NAME_SIZE = 22
local KEY_SIZE = 22
local TIMER_SIZE = 24
local SKILL_SIZE = 16
local BAR_HEIGHT = 18
local BAR_TEXT_SIZE = 14
local RECALL_HEIGHT = 32
local RECALL_KEY_SIZE = 24
local RECALL_TEXT_SIZE = 20
local RECALL_WAIT_COLOR = Color3.fromRGB(200, 200, 210) -- on cooldown
local DEAD_COLOR = Color3.fromRGB(255, 90, 80) -- a dead pet's name and status
local DEAD_ICON_TINT = Color3.fromRGB(70, 70, 78)
-- Seconds a row waits after its pet's model vanished before it's removed: the server's
-- dead-pet list (sent a few times a second) can arrive just after the model is gone.
local MISSING_GRACE = 1.5
local BAR_BACK = Color3.fromRGB(60, 25, 30)
local BAR_FULL = Color3.fromRGB(90, 220, 110)
local BAR_LOW = Color3.fromRGB(235, 70, 60)
local LOW_FRACTION = 0.3 -- below this the bar turns red
local SKILL_READY_COLOR = Color3.fromRGB(120, 255, 140)
local SKILL_WAIT_COLOR = Color3.fromRGB(200, 200, 210)
local COOLDOWN_TINT = Color3.fromRGB(110, 110, 120) -- the icon goes grey while cooling down
local COOLDOWN_SHADE = 0.45 -- transparency of the dark sweep over a cooling icon

local PetSkillController = {}

local player = Players.LocalPlayer
local card: Frame
local recallLine: TextButton
local recallText: UiKit.Text
local recallPressed: (() -> ())? = nil
local deadUids: { [string]: boolean } = {} -- pets the server says are dead (wave arena)

type Row = {
	frame: Frame,
	petId: string, -- the pet type it was built for; a different pet in the slot = rebuild
	uid: string?, -- which owned pet (to know a missing pet is dead, not unequipped)
	dead: boolean, -- showing the "dead" look right now
	missingSince: number?, -- when its pet's model vanished (nil = it's there)
	skill: ExperimentConfig.PetSkillDef?, -- nil = no skill (paw icon, nothing to fire)
	button: TextButton, -- the icon: click/tap fires the skill
	icon: ImageLabel,
	shade: Frame, -- the dark sweep: its height = the fraction of the cooldown left
	timer: UiKit.Text, -- seconds left, over the icon
	name: UiKit.Text,
	fill: Frame, -- health bar fill
	healthText: TextLabel,
	skillText: TextLabel,
}
local rows: { [number]: Row } = {} -- slot number -> its row

local function numberAttribute(model: Instance, name: string): number
	local value = model:GetAttribute(name)
	return if typeof(value) == "number" and value == value then value else 0
end

-- Asks the server to fire slot `slot`'s skill. Skipped while the row shows a cooldown,
-- only to save a pointless request: the server checks again anyway.
local function fire(slot: number)
	local row = rows[slot]
	if row and row.skill and row.button:GetAttribute("Ready") then
		Net.RequestPetSkill:FireServer(slot)
	end
end

-- A small plain label (the bar's numbers, the skill line): too small for UiKit's drop
-- shadow, so just text with a thin outline.
local function smallText(parent: Instance, size: number, align: Enum.TextXAlignment): TextLabel
	local label = Instance.new("TextLabel")
	label.BackgroundTransparency = 1
	label.Font = UiKit.Font
	label.TextSize = size
	label.TextColor3 = Color3.new(1, 1, 1)
	label.TextXAlignment = align
	label.Text = ""
	label.ZIndex = 3
	local stroke = Instance.new("UIStroke")
	stroke.Color = UiKit.Outline
	stroke.Thickness = 1.5
	stroke.Parent = label
	label.Parent = parent
	return label
end

local function makeRow(slot: number, petId: string, skill: ExperimentConfig.PetSkillDef?): Row
	local frame = Instance.new("Frame") -- no background: only its contents show
	frame.Name = `Pet{slot}`
	frame.LayoutOrder = slot -- slot 1 at the top (the list is pushed to the bottom edge)
	frame.Size = UDim2.fromOffset(ROW_SIZE.X, ROW_SIZE.Y)
	frame.BackgroundTransparency = 1
	frame.Parent = card

	-- The icon is the skill button (Activated = mouse click AND touch tap).
	local button = Instance.new("TextButton")
	button.Name = "Skill"
	button.Text = ""
	button.AutoButtonColor = false
	button.BackgroundTransparency = 1
	button.Position = UDim2.fromOffset(ICON_X, (ROW_SIZE.Y - ICON_SIZE) / 2)
	button.Size = UDim2.fromOffset(ICON_SIZE, ICON_SIZE)
	button.Parent = frame
	local visual = Instance.new("Frame") -- what squishes (one UIScale per element)
	visual.Name = "Visual"
	visual.AnchorPoint = Vector2.new(0.5, 0.5)
	visual.Position = UDim2.fromScale(0.5, 0.5)
	visual.Size = UDim2.fromScale(1, 1)
	visual.BackgroundTransparency = 1
	visual.Parent = button

	local icon = UiKit.icon(visual, if skill then skill.Icon else "Paw")
	icon.Size = UDim2.fromScale(1, 1)

	-- The cooldown sweep: a dark rounded box over the icon, anchored at the bottom, that
	-- shrinks as the cooldown runs out.
	local shade = Instance.new("Frame")
	shade.Name = "Cooldown"
	shade.AnchorPoint = Vector2.new(0, 1)
	shade.Position = UDim2.fromScale(0, 1)
	shade.Size = UDim2.fromScale(1, 0)
	shade.BackgroundColor3 = Color3.new(0, 0, 0)
	shade.BackgroundTransparency = COOLDOWN_SHADE
	shade.BorderSizePixel = 0
	shade.ZIndex = 2
	local corner = Instance.new("UICorner")
	corner.CornerRadius = UDim.new(0, 12)
	corner.Parent = shade
	shade.Parent = icon

	local timer = UiKit.text(visual, "", TIMER_SIZE)
	timer.holder.Size = UDim2.fromScale(1, 1)
	timer.holder.ZIndex = 3

	-- Key number on the icon's top-left corner (also tells touch players the slot).
	local key = UiKit.text(visual, tostring(slot), KEY_SIZE)
	key.holder.Position = UDim2.fromOffset(-10, -10)
	key.holder.Size = UDim2.fromOffset(28, 30)
	key.holder.ZIndex = 3
	if skill then
		UiKit.squish(button, visual)
		button.Activated:Connect(function()
			fire(slot)
		end)
	end

	-- Name + level. RichText, so a dead pet's name can be struck through (<s>).
	local name = UiKit.text(frame, "", NAME_SIZE, Enum.TextXAlignment.Left)
	name.label.RichText = true
	name.shadow.RichText = true
	name.holder.Position = UDim2.fromOffset(INFO_X, 4)
	name.holder.Size = UDim2.fromOffset(INFO_WIDTH, 28)

	-- Health bar with its numbers on it.
	local back = Instance.new("Frame")
	back.Name = "Health"
	back.Position = UDim2.fromOffset(INFO_X, 34)
	back.Size = UDim2.fromOffset(INFO_WIDTH, BAR_HEIGHT)
	back.BackgroundColor3 = BAR_BACK
	back.BorderSizePixel = 0
	local backCorner = Instance.new("UICorner")
	backCorner.CornerRadius = UDim.new(0, 6)
	backCorner.Parent = back
	local backStroke = Instance.new("UIStroke")
	backStroke.Color = UiKit.Outline
	backStroke.Thickness = 2
	backStroke.Parent = back
	back.Parent = frame
	local fill = Instance.new("Frame")
	fill.Name = "Fill"
	fill.Size = UDim2.fromScale(1, 1)
	fill.BackgroundColor3 = BAR_FULL
	fill.BorderSizePixel = 0
	local fillCorner = Instance.new("UICorner")
	fillCorner.CornerRadius = UDim.new(0, 6)
	fillCorner.Parent = fill
	fill.Parent = back
	local healthText = smallText(back, BAR_TEXT_SIZE, Enum.TextXAlignment.Center)
	healthText.Size = UDim2.fromScale(1, 1)

	-- Skill line: its name and cooldown.
	local skillText = smallText(frame, SKILL_SIZE, Enum.TextXAlignment.Left)
	skillText.Position = UDim2.fromOffset(INFO_X + 2, 56)
	skillText.Size = UDim2.fromOffset(INFO_WIDTH, 20)

	return {
		frame = frame,
		petId = petId,
		uid = nil,
		dead = false,
		missingSince = nil,
		skill = skill,
		button = button,
		icon = icon,
		shade = shade,
		timer = timer,
		name = name,
		fill = fill,
		healthText = healthText,
		skillText = skillText,
	}
end

-- A row whose pet just died: keep it, struck through. Stays until the pet is revived
-- (its model comes back and update() redraws it alive) or leaves the dead list.
local function showDead(row: Row)
	row.dead = true
	row.button:SetAttribute("Ready", false)
	local plain = row.name.label.ContentText -- the name without any markup
	UiKit.setText(row.name, `<s>{plain}</s>`)
	row.name.label.TextColor3 = DEAD_COLOR
	row.fill.Size = UDim2.fromScale(0, 1)
	row.healthText.Text = "DEAD"
	row.icon.ImageColor3 = DEAD_ICON_TINT
	row.shade.Size = UDim2.fromScale(1, 0)
	UiKit.setText(row.timer, "")
	row.skillText.Text = "Knocked out"
	row.skillText.TextColor3 = DEAD_COLOR
end

-- Called by WaveHudController with the arena's dead pets (owned-pet ids); {} = none.
function PetSkillController.setDeadPets(uids: { string })
	local set: { [string]: boolean } = {}
	for _, uid in uids do
		set[uid] = true
	end
	deadUids = set
end

-- Every frame: one row per pet of yours, showing its health and skill cooldown.
local function update()
	local t = Workspace:GetServerTimeNow()
	local skillsOn = ExperimentConfig.PetSkills.Enabled
	local seen: { [number]: boolean } = {}
	for _, model in CollectionService:GetTagged(Tags.Pet) do
		local slot = numberAttribute(model, "Slot")
		local petId = model:GetAttribute("PetId")
		if
			numberAttribute(model, "OwnerId") ~= player.UserId
			or slot < 1
			or slot > MAX_ROWS
			or typeof(petId) ~= "string"
		then
			continue
		end
		local skill: ExperimentConfig.PetSkillDef? = if skillsOn then ExperimentConfig.PetSkills.Skills[petId] else nil
		seen[slot] = true
		local old: Row? = rows[slot]
		if old and old.petId ~= petId then
			old.frame:Destroy() -- a different pet moved into this slot
			old = nil
		end
		local row = old or makeRow(slot, petId, skill)
		rows[slot] = row
		local uid = model:GetAttribute("Uid")
		row.uid = if typeof(uid) == "string" then uid else nil
		row.missingSince = nil
		if row.dead then
			row.dead = false -- revived: back to the live look
			row.name.label.TextColor3 = Color3.new(1, 1, 1)
		end

		-- Name, level, health.
		local petName = model:GetAttribute("PetName")
		local level = numberAttribute(model, "Level")
		local label = if typeof(petName) == "string" then petName else petId
		UiKit.setText(row.name, if level > 0 then `{label}  Lv.{level}` else label)
		local health = math.max(numberAttribute(model, "Health"), 0)
		local maxHealth = numberAttribute(model, "MaxHealth")
		local fraction = if maxHealth > 0 then math.clamp(health / maxHealth, 0, 1) else 0
		row.fill.Size = UDim2.fromScale(fraction, 1)
		row.fill.BackgroundColor3 = if fraction <= LOW_FRACTION then BAR_LOW else BAR_FULL
		row.healthText.Text = `{math.ceil(health)} / {math.floor(maxHealth)}`

		-- Skill cooldown.
		local rowSkill = row.skill
		if rowSkill then
			local left = numberAttribute(model, "SkillReadyAt") - t
			local ready = left <= 0
			row.button:SetAttribute("Ready", ready)
			row.icon.ImageColor3 = if ready then Color3.new(1, 1, 1) else COOLDOWN_TINT
			row.shade.Size = UDim2.fromScale(1, if ready then 0 else math.clamp(left / rowSkill.Cooldown, 0, 1))
			UiKit.setText(row.timer, if ready then "" else string.format("%.1f", left))
			row.skillText.Text = if ready
				then `{rowSkill.DisplayName}: ready`
				else `{rowSkill.DisplayName}: {string.format("%.1f", left)}s`
			row.skillText.TextColor3 = if ready then SKILL_READY_COLOR else SKILL_WAIT_COLOR
		else
			row.skillText.Text = ""
		end
	end
	-- Pet gone: a dead one keeps its row (struck through), an unequipped one loses it.
	for slot, row in rows do
		if seen[slot] then
			continue
		end
		local uid = row.uid
		if uid and deadUids[uid] then
			if not row.dead then
				showDead(row)
			end
		else
			local since = row.missingSince or os.clock()
			row.missingSince = since
			if os.clock() - since >= MISSING_GRACE then
				row.frame:Destroy()
				rows[slot] = nil
			end
		end
	end
end

-- The recall line under the pets (WaveHudController calls these). `text` = what it says
-- ("Recall pets", "Send out pets 3s"), nil = hide it (outside the arena). `waiting` greys
-- it out while the recall is on cooldown.
function PetSkillController.setRecall(text: string?, waiting: boolean)
	recallLine.Visible = text ~= nil
	if text then
		UiKit.setText(recallText, text)
		recallText.label.TextColor3 = if waiting then RECALL_WAIT_COLOR else Color3.new(1, 1, 1)
	end
end

-- What a tap/click on the recall line does (the G key itself is handled by the caller).
function PetSkillController.onRecall(callback: () -> ())
	recallPressed = callback
end

-- The recall line: a key badge + its text, at the very bottom of the card.
local function buildRecallLine()
	local line = Instance.new("TextButton")
	line.Name = "Recall"
	line.Text = ""
	line.AutoButtonColor = false
	line.BackgroundTransparency = 1
	line.LayoutOrder = MAX_ROWS + 1 -- under every pet row
	line.Size = UDim2.fromOffset(ROW_SIZE.X, RECALL_HEIGHT)
	line.Visible = false
	line.Parent = card
	-- The key sits where the skill icons are, so it lines up with them. On a touch-only
	-- screen there's no G key: the line itself is the button.
	local touchOnly = UserInputService.TouchEnabled and not UserInputService.KeyboardEnabled
	local key = UiKit.text(line, if touchOnly then "" else "G", RECALL_KEY_SIZE)
	key.holder.Position = UDim2.fromOffset(ICON_X, 0)
	key.holder.Size = UDim2.fromOffset(ICON_SIZE, RECALL_HEIGHT)
	recallText = UiKit.text(line, "", RECALL_TEXT_SIZE, Enum.TextXAlignment.Left)
	recallText.holder.Position = UDim2.fromOffset(INFO_X, 0)
	recallText.holder.Size = UDim2.fromOffset(INFO_WIDTH, RECALL_HEIGHT)
	line.Activated:Connect(function()
		local callback = recallPressed
		if callback then
			callback()
		end
	end)
	recallLine = line
end

function PetSkillController.init()
	local gui = Instance.new("ScreenGui")
	gui.Name = "PetCard"
	gui.ResetOnSpawn = false -- keep it across respawns (it rebuilds from the pets anyway)
	local frame = Instance.new("Frame")
	frame.Name = "Rows"
	frame.AnchorPoint = Vector2.new(0, 1) -- positioned by its bottom-left corner
	local touchOnly = UserInputService.TouchEnabled and not UserInputService.KeyboardEnabled
	frame.Position = if touchOnly then UDim2.new(0, MARGIN, 1 - TOUCH_LIFT, 0) else UDim2.new(0, MARGIN, 1, -MARGIN)
	frame.Size = UDim2.fromOffset(ROW_SIZE.X, ROW_SIZE.Y * MAX_ROWS + ROW_GAP * MAX_ROWS + RECALL_HEIGHT)
	frame.BackgroundTransparency = 1
	frame.Parent = gui
	UiKit.autoScale(frame) -- scales around its anchor: the bottom-left corner stays put
	local layout = Instance.new("UIListLayout")
	layout.FillDirection = Enum.FillDirection.Vertical
	layout.VerticalAlignment = Enum.VerticalAlignment.Bottom
	layout.SortOrder = Enum.SortOrder.LayoutOrder
	layout.Padding = UDim.new(0, ROW_GAP)
	layout.Parent = frame
	card = frame
	buildRecallLine()
	gui.Parent = player:WaitForChild("PlayerGui")

	UserInputService.InputBegan:Connect(function(input, gameProcessed)
		-- gameProcessed = typing in chat etc.: "1" in a chat message mustn't fire a skill.
		if gameProcessed then
			return
		end
		local slot = SLOT_KEYS[input.KeyCode]
		if slot then
			fire(slot)
		end
	end)
	RunService.RenderStepped:Connect(update)
end

return PetSkillController
