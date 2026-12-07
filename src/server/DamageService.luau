--!strict
--[[
	DamageService (server): the ONE way anything hurts an enemy (Tags.Enemy: stage
	enemies and the training dummies). PlayerCombatService (your M1s) and PetService
	(pet attacks) both call DamageService.hitEnemy instead of Humanoid:TakeDamage.

	Why one place: everything that should happen on EVERY hit lives here once, instead of
	being copied into each attacker:
	  - the flinch animation
	  - EXPERIMENTAL (ExperimentConfig, not final): critical hits, damage numbers, the
	    stagger bar (fill, drain, kneel, bonus damage), elite shields, and telling the
	    attacking player their hit landed (hit-stop + screen shake on their screen).

	State the clients need is put on the enemy Model as Attributes (they replicate):
	  Stagger, StaggerMax     the bar (StaggerMax is set by whoever spawns the enemy;
	                          an enemy without it can't be staggered)
	  StaggeredUntil          server time; staggered while now < this
	  Shield, ShieldMax       Shielded elites only
	EnemyService reads StaggeredUntil to stop the enemy's AI while it kneels.

	Burning (wave arena, 2026-12-06): DamageService.ignite sets an enemy on fire (Ember
	Pup's passive). Every tick is an ordinary pet hit through hitEnemy, so crits, numbers
	and stagger all still apply. A burning enemy shows Roblox's built-in Fire effect.
]]

local CollectionService = game:GetService("CollectionService")
local ReplicatedStorage = game:GetService("ReplicatedStorage")
local RunService = game:GetService("RunService")
local Workspace = game:GetService("Workspace")

local Shared = ReplicatedStorage:WaitForChild("Shared")
local Animations = require(Shared:WaitForChild("Animations"))
local Net = require(Shared:WaitForChild("Net"))
local Tags = require(Shared:WaitForChild("Tags"))
local ExperimentConfig = require(Shared:WaitForChild("Config"):WaitForChild("ExperimentConfig"))

local Core = script.Parent:WaitForChild("Core")
local HitRules = require(Core:WaitForChild("HitRules"))
local StaggerRules = require(Core:WaitForChild("StaggerRules"))

export type Source = "Player" | "Pet"

-- Extra facts about a hit, from the attacker.
export type HitOptions = {
	attacker: Player?, -- the player to send HitConfirm to (your own M1s only)
	heavy: boolean?, -- combo ender: a longer hit-stop and bigger shake
	empowered: boolean?, -- the attacker's perfect-dodge buff boosted it (shown as a bonus number)
	staggerMultiplier: number?, -- e.g. the perfect-dodge buff doubles stagger build-up
}

-- Damage number colours are picked on the client from this kind.
type NumberKind = "Player" | "Pet" | "Bonus" | "Shield" | "Crit"

-- Per-enemy stagger bookkeeping that clients don't need (the bar itself is an Attribute).
type StaggerState = {
	lastHitAt: number,
	immuneUntil: number,
}

local DamageService = {}

local states: { [Model]: StaggerState } = {}
-- Crit rolls. A Random object (instead of math.random) keeps its own sequence, so nothing
-- else drawing random numbers can disturb it.
local critRandom = Random.new()

local function now(): number
	return Workspace:GetServerTimeNow()
end

-- Cosmetics never break gameplay: each effect runs in its own protected thread.
local function playCosmetic(label: string, fn: () -> ...any)
	task.spawn(function()
		local ok, err = pcall(fn)
		if not ok then
			warn(`[cosmetic:{label}] {err}`)
		end
	end)
end

-- Burn look (cosmetic).
local FIRE_SIZE = 4
local FIRE_HEAT = 6
local FIRE_NAME = "Burning"

-- One burning enemy.
type Burn = {
	damage: number, -- per tick
	ticksLeft: number,
	interval: number, -- seconds between ticks
	nextTickAt: number, -- server time
	fire: Fire?, -- the flames (cosmetic; nil until made, or if making them failed)
}
local burns: { [Model]: Burn } = {}

local function numberAttribute(model: Model, name: string): number
	local value = model:GetAttribute(name)
	return if typeof(value) == "number" then value else 0
end

local function stateFor(model: Model): StaggerState
	local state = states[model]
	if not state then
		state = { lastHitAt = 0, immuneUntil = 0 }
		states[model] = state
		-- Forget it when the enemy is removed, so the table doesn't grow forever.
		model.Destroying:Connect(function()
			states[model] = nil
		end)
	end
	return state
end

-- True while the enemy kneels from a stagger.
function DamageService.isStaggered(model: Model): boolean
	return now() < numberAttribute(model, "StaggeredUntil")
end

-- Knocks the enemy down: it kneels, can't act (EnemyService checks StaggeredUntil) and
-- its shield (if any) breaks.
local function stagger(model: Model, state: StaggerState, t: number)
	local settings = ExperimentConfig.Stagger
	model:SetAttribute("StaggeredUntil", t + settings.Duration)
	model:SetAttribute("Stagger", 0)
	state.immuneUntil = t + settings.Duration + settings.ImmunityAfter
	if numberAttribute(model, "Shield") > 0 then
		model:SetAttribute("Shield", 0) -- a stagger breaks an elite's shield
	end
	playCosmetic("staggerKneel", function()
		Animations.playReaction(model, "Stagger", settings.Duration)
	end)
end

-- Adds `amount` to the enemy's stagger bar (an enemy without StaggerMax can't be staggered,
-- and the bar ignores hits while immune). Returns true if this filled it and knocked the
-- enemy down. The caller checks the enemy isn't already down.
local function buildStagger(model: Model, amount: number, t: number): boolean
	local max = numberAttribute(model, "StaggerMax")
	if max <= 0 then
		return false
	end
	local state = stateFor(model)
	local value, broke = StaggerRules.add(numberAttribute(model, "Stagger"), amount, max, t, state.immuneUntil)
	state.lastHitAt = t
	if broke then
		stagger(model, state, t)
	else
		model:SetAttribute("Stagger", value)
	end
	return broke
end

-- Hurts an enemy. `amount` is the attacker's damage (already including its own buffs).
-- Returns the damage that reached its health, and true if this hit killed it.
function DamageService.hitEnemy(model: Model, amount: number, source: Source, options: HitOptions?): (number, boolean)
	local humanoid = model:FindFirstChildOfClass("Humanoid")
	if not humanoid or humanoid.Health <= 0 or not CollectionService:HasTag(model, Tags.Enemy) then
		return 0, false
	end
	if not (amount > 0) then
		return 0, false -- also rejects NaN
	end
	local opts: HitOptions = options or {}
	local t = now()
	local staggerOn = ExperimentConfig.Stagger.Enabled
	local wasStaggered = staggerOn and DamageService.isStaggered(model)

	-- Critical hit (EXPERIMENTAL): rolled here, on the server, so a client can't fake one.
	local crit = false
	local boosted = amount
	if ExperimentConfig.Crits.Enabled then
		local odds = if source == "Player" then ExperimentConfig.Crits.Player else ExperimentConfig.Crits.Pet
		local multiplier
		multiplier, crit = HitRules.rollCrit(odds.Chance, odds.Multiplier, critRandom:NextNumber())
		boosted = amount * multiplier
	end

	-- Staggered enemies take extra damage (the payoff for filling the bar).
	local damage = boosted
	if wasStaggered then
		damage *= ExperimentConfig.Stagger.DamageTakenMultiplier
	end

	-- Elite shield soaks damage first.
	local shield = numberAttribute(model, "Shield")
	local shieldHit = false
	if shield > 0 then
		local left, through = StaggerRules.absorb(shield, damage)
		model:SetAttribute("Shield", left)
		shieldHit = through <= 0
		damage = through
	end

	local before = humanoid.Health
	if damage > 0 then
		humanoid:TakeDamage(damage)
	end
	local killed = before > 0 and humanoid.Health <= 0

	-- Stagger build-up (not while already down: that's what ImmunityAfter is for too).
	-- A crit builds more stagger too (boosted), and so do perfect-dodge M1s and heavy hits
	-- (staggerMultiplier). Fixed 2026-12-06: the multiplier had been commented out by
	-- mistake, so the perfect-dodge "x2 stagger" never applied.
	local staggeredNow = false
	if staggerOn and not killed and not wasStaggered then
		local perDamage = if source == "Player"
			then ExperimentConfig.Stagger.FromPlayer
			else ExperimentConfig.Stagger.FromPet
		staggeredNow = buildStagger(model, boosted * perDamage * (opts.staggerMultiplier or 1), t)
	end

	-- Flinch, unless it's kneeling (a flinch would cancel the kneel animation).
	if not killed and not wasStaggered and not staggeredNow then
		playCosmetic("enemyFlinch", function()
			Animations.playReaction(model, "Flinch")
		end)
	end

	local root = model:FindFirstChild("HumanoidRootPart")
	local position = if root and root:IsA("BasePart") then root.Position else model:GetPivot().Position
	if ExperimentConfig.DamageNumbers.Enabled then
		local kind: NumberKind = if shieldHit
			then "Shield"
			elseif crit then "Crit" -- the biggest news wins: a crit beats a bonus
			elseif wasStaggered or opts.empowered then "Bonus"
			elseif source == "Pet" then "Pet"
			else "Player"
		-- Shield hits show what the shield soaked; others show what health lost.
		local shown = if shieldHit then boosted else damage
		Net.DamageNumber:FireAllClients(position, math.floor(shown + 0.5), kind)
	end
	local attacker = opts.attacker
	if attacker then
		-- A crit lands with the heavy hit-stop and shake.
		local kind = if staggeredNow then "Stagger" elseif opts.heavy or crit then "Heavy" else "Hit"
		Net.HitConfirm:FireClient(attacker, model, kind)
	end
	return damage, killed
end

-- EXPERIMENTAL parry (ExperimentConfig.Block): fills a living enemy's stagger bar with no
-- damage. `attacker` gets the hit-stop + shake (the big "Stagger" one if it broke).
-- Returns true if the enemy was knocked down.
function DamageService.addStagger(model: Model, amount: number, attacker: Player?): boolean
	local humanoid = model:FindFirstChildOfClass("Humanoid")
	if not ExperimentConfig.Stagger.Enabled or not (amount > 0) then
		return false
	end
	if not humanoid or humanoid.Health <= 0 or not CollectionService:HasTag(model, Tags.Enemy) then
		return false
	end
	if DamageService.isStaggered(model) then
		return false -- already kneeling
	end
	local broke = buildStagger(model, amount, now())
	if attacker then
		Net.HitConfirm:FireClient(attacker, model, if broke then "Stagger" else "Heavy")
	end
	return broke
end

---------------------------------------------------------------------------------------
-- Burning
---------------------------------------------------------------------------------------

local function stopBurn(model: Model)
	local burn = burns[model]
	burns[model] = nil
	local fire = if burn then burn.fire else nil
	if fire then
		fire:Destroy()
	end
end

-- Sets a living enemy on fire: `damagePerTick` every `interval` seconds for `duration`
-- seconds. If it's already burning, the clock restarts (it doesn't stack) and the
-- stronger of the two burns is kept.
function DamageService.ignite(model: Model, damagePerTick: number, duration: number, interval: number)
	local humanoid = model:FindFirstChildOfClass("Humanoid")
	if not humanoid or humanoid.Health <= 0 or not CollectionService:HasTag(model, Tags.Enemy) then
		return
	end
	if not (damagePerTick > 0 and duration > 0 and interval > 0) then
		return -- also rejects NaN
	end
	local ticks = math.max(math.floor(duration / interval + 0.5), 1)
	local existing = burns[model]
	if existing then
		existing.damage = math.max(existing.damage, damagePerTick)
		existing.ticksLeft = ticks
		existing.interval = interval
		return
	end
	local burn: Burn = {
		damage = damagePerTick,
		ticksLeft = ticks,
		interval = interval,
		nextTickAt = now() + interval,
		fire = nil,
	}
	burns[model] = burn
	playCosmetic("burnFlames", function()
		local root = model:FindFirstChild("HumanoidRootPart")
		if root and burns[model] == burn then
			local fire = Instance.new("Fire")
			fire.Name = FIRE_NAME
			fire.Size = FIRE_SIZE
			fire.Heat = FIRE_HEAT
			fire.Parent = root
			burn.fire = fire
		end
	end)
end

-- Deals the burn ticks that are due. (Clearing a table entry while looping over the
-- table is allowed in Luau; adding new ones is not, and nothing here adds.)
local function updateBurns(t: number)
	for model, burn in burns do
		if t < burn.nextTickAt then
			continue
		end
		local humanoid = model:FindFirstChildOfClass("Humanoid")
		if not humanoid or humanoid.Health <= 0 or not model:IsDescendantOf(Workspace) then
			stopBurn(model) -- died or despawned
			continue
		end
		burn.ticksLeft -= 1
		burn.nextTickAt += burn.interval
		if burn.ticksLeft <= 0 then
			stopBurn(model) -- before the hit, so a kill below doesn't find it again
		end
		DamageService.hitEnemy(model, burn.damage, "Pet")
	end
end

-- Drains stagger bars that haven't been hit for a while, and ticks burns.
local function update(dt: number)
	local t = now()
	updateBurns(t)
	if not ExperimentConfig.Stagger.Enabled then
		return
	end
	local settings = ExperimentConfig.Stagger
	for model, state in states do
		local value = numberAttribute(model, "Stagger")
		if value > 0 then
			local drained =
				StaggerRules.decay(value, t - state.lastHitAt, dt, settings.DecayDelay, settings.DecayPerSecond)
			if drained ~= value then
				model:SetAttribute("Stagger", drained)
			end
		end
	end
end

function DamageService.init()
	RunService.Heartbeat:Connect(update)
end

return DamageService
