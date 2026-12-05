--!strict
--[[
	Animations (shared, cosmetic): loads and plays combat animations by NAME.

	Who plays what (a Roblox rule, not a choice):
	- A client plays animations on ITS OWN character. Those replicate to everyone, and
	  starting them locally means zero delay between the click and the punch.
	- The server plays animations on characters no client owns: enemies and dummies.
	So both sides use this module.

	Where an animation comes from:
	- In Studio: the hand-keyed KeyframeSequence in ReplicatedStorage.Shared.Anims
	  (made for the combat-game project and copied here). KeyframeSequenceProvider gives
	  it a temporary id that only works in Studio, which is all a playtest needs.
	- Live game: the published id in AnimationConfig.Published.

	Copied unchanged (apart from this comment) from combat-game, where it was playtested.

	Not in Core/: it touches Instances. It decides nothing about combat; callers wrap
	every call in their own pcall so a broken animation can never stop a fight.
]]

local KeyframeSequenceProvider = game:GetService("KeyframeSequenceProvider")
local RunService = game:GetService("RunService")

local AnimationConfig = require(script.Parent.Config.AnimationConfig)

local ANIM_FOLDER_NAME = "Anims"

local Animations = {}

export type PlayOptions = {
	-- Re-time the clip so its "Hit" keyframe lands this many seconds after it starts.
	hitTime: number?,
	-- Or: re-time the whole clip to last this long.
	duration: number?,
	fade: number?,
}

-- Authored timing of a clip, read once per name.
type Timing = { length: number, hitAt: number? }

-- name -> playable id (a KeyframeSequence registered twice would get a second id).
local resolvedIds: { [string]: string } = {}
local timings: { [string]: Timing } = {}
local warned: { [string]: boolean } = {}

-- One track per animation per Animator. LoadAnimation makes a NEW track every call, so
-- each is loaded once and reused. A normal (strong) table cleared when the Animator leaves
-- the game: a weak table can drop a still-playing track (a stuck-pose bug seen before).
local caches: { [Animator]: { [string]: AnimationTrack } } = {}
-- Which reaction variant played last per Animator, to alternate Flinch_1 / Flinch_2.
local reactionTurn: { [Animator]: number } = {}

local function warnOnce(name: string, message: string)
	if not warned[name] then
		warned[name] = true
		warn(`[Animations] {name}: {message}`)
	end
end

local function findSequence(name: string): KeyframeSequence?
	local folder = script.Parent:FindFirstChild(ANIM_FOLDER_NAME)
	local sequence = folder and folder:FindFirstChild(name)
	if sequence and sequence:IsA("KeyframeSequence") then
		return sequence
	end
	return nil
end

local function resolveId(name: string): string?
	local cached = resolvedIds[name]
	if cached then
		return cached
	end
	if RunService:IsStudio() then
		local sequence = findSequence(name)
		if sequence then
			local ok, result = pcall(function()
				return KeyframeSequenceProvider:RegisterKeyframeSequence(sequence)
			end)
			if ok then
				resolvedIds[name] = result
				return result
			end
			warnOnce(name, `couldn't register the KeyframeSequence ({result}); trying the published id`)
		end
	end
	local id = AnimationConfig.Published[name]
	if id and id ~= "" then
		resolvedIds[name] = id
		return id
	end
	warnOnce(name, "no KeyframeSequence in Shared.Anims and no id in AnimationConfig.Published")
	return nil
end

-- Reads the clip's length and Hit time. From the KeyframeSequence when we have it (exact,
-- available instantly); otherwise from the loaded track.
local function getTiming(name: string, track: AnimationTrack): Timing
	local cached = timings[name]
	if cached then
		return cached
	end
	local timing: Timing = { length = track.Length, hitAt = nil }
	local sequence = findSequence(name)
	if sequence then
		local length = 0
		for _, child in sequence:GetChildren() do
			if child:IsA("Keyframe") then
				length = math.max(length, child.Time)
				if child.Name == AnimationConfig.HitKeyframe then
					timing.hitAt = child.Time
				end
			end
		end
		timing.length = length
	else
		local ok, hitAt = pcall(function()
			return track:GetTimeOfKeyframe(AnimationConfig.HitKeyframe)
		end)
		if ok then
			timing.hitAt = hitAt
		end
	end
	-- A published track reports Length 0 until it has downloaded: don't cache a guess.
	if timing.length > 0 then
		timings[name] = timing
	end
	return timing
end

-- Only the SERVER may create a missing Animator: one made on a client doesn't replicate,
-- so everyone else would see nothing.
local function getAnimator(model: Model): Animator?
	local humanoid = model:FindFirstChildOfClass("Humanoid")
	if not humanoid then
		return nil
	end
	local animator = humanoid:FindFirstChildOfClass("Animator")
	if not animator and RunService:IsServer() then
		local created = Instance.new("Animator")
		created.Parent = humanoid
		animator = created
	end
	return animator
end

local function getTrack(model: Model, name: string): AnimationTrack?
	local animator = getAnimator(model)
	if not animator then
		return nil
	end
	local tracks = caches[animator]
	if not tracks then
		local newTracks: { [string]: AnimationTrack } = {}
		tracks = newTracks
		caches[animator] = newTracks
		local owner = animator
		owner.AncestryChanged:Connect(function()
			if not owner:IsDescendantOf(game) then
				caches[owner] = nil
				reactionTurn[owner] = nil
			end
		end)
	end
	local existing = tracks[name]
	if existing then
		return existing
	end
	local id = resolveId(name)
	if not id then
		return nil
	end
	local animation = Instance.new("Animation")
	animation.AnimationId = id
	local track = animator:LoadAnimation(animation)
	tracks[name] = track
	return track
end

-- Plays `name` from the start. Returns the track (nil if it couldn't load).
function Animations.play(model: Model, name: string, options: PlayOptions?): AnimationTrack?
	local track = getTrack(model, name)
	if not track then
		return nil
	end
	local opts: PlayOptions = options or {}
	local speed = 1
	local timing = getTiming(name, track)
	if opts.hitTime and timing.hitAt and timing.hitAt > 0 and opts.hitTime > 0 then
		speed = timing.hitAt / opts.hitTime
	elseif opts.duration and timing.length > 0 and opts.duration > 0 then
		speed = timing.length / opts.duration
	end
	-- Play() restarts a track that's already playing (two flinches in a row).
	track:Play(opts.fade or AnimationConfig.FadeTime, 1, speed)
	return track
end

-- Loads `name` WITHOUT playing it, for looping clips (walk, idle) whose caller starts,
-- stops and speeds them up itself. Nil if it couldn't load.
function Animations.load(model: Model, name: string): AnimationTrack?
	return getTrack(model, name)
end

function Animations.stop(model: Model, name: string)
	local animator = getAnimator(model)
	local tracks = animator and caches[animator]
	local track = tracks and tracks[name]
	if track and track.IsPlaying then
		track:Stop(AnimationConfig.FadeTime)
	end
end

function Animations.isPlaying(model: Model, name: string): boolean
	local animator = getAnimator(model)
	local tracks = animator and caches[animator]
	local track = tracks and tracks[name]
	return track ~= nil and track.IsPlaying
end

-- Stops every attack, skill, block and dash animation on this character (anything at
-- Action or Action2 priority). Used when the character gets hit or parried, so the
-- reaction isn't fighting a half-finished punch.
function Animations.stopActions(model: Model)
	local animator = getAnimator(model)
	local tracks = animator and caches[animator]
	if not tracks then
		return
	end
	for _, track in tracks do
		local p = track.Priority
		if track.IsPlaying and (p == Enum.AnimationPriority.Action or p == Enum.AnimationPriority.Action2) then
			track:Stop(AnimationConfig.FadeTime)
		end
	end
end

-- Plays the reaction named by the server (AnimationConfig.Reactions), after stopping any
-- attack in progress. `duration` re-times it (e.g. a posture break lasts BreakStun).
function Animations.playReaction(model: Model, kind: string, duration: number?)
	local names = AnimationConfig.Reactions[kind]
	if not names or #names == 0 then
		return
	end
	Animations.stopActions(model)
	local animator = getAnimator(model)
	local turn = 1
	if animator then
		turn = ((reactionTurn[animator] or 0) % #names) + 1
		reactionTurn[animator] = turn
	end
	Animations.play(model, names[turn], { duration = duration })
end

return Animations
