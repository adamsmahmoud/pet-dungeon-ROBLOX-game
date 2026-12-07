--!strict
--[[
	GunRules (shared pure logic): the rifle's rules (EXPERIMENT, wave arena).

	Pure = numbers in, numbers out, so Lune tests every rule (tests/GunRules.spec.luau).
	Shared because the client PREDICTS its own gun with the same rules (fires the instant
	you click, counts its own ammo, draws the crosshair spread), while the server makes the
	real decision with its own copy of the state. Nothing here is secret.
]]

local GunRules = {}

-- Seconds between two bullets at `fireRate` bullets per second.
function GunRules.interval(fireRate: number): number
	return 1 / fireRate
end

-- Can a bullet be fired at `now`? Needs ammo, no reload in progress, and enough time since
-- the last bullet. `tolerance` (0..1) lets the SERVER accept bullets a bit early, because
-- lag can bunch two shots together; the client passes 1 (no slack).
function GunRules.canFire(
	now: number,
	lastShotAt: number,
	interval: number,
	ammo: number,
	reloadingUntil: number,
	tolerance: number
): boolean
	if ammo <= 0 or now < reloadingUntil then
		return false
	end
	return now - lastShotAt >= interval * tolerance
end

-- Damage of one bullet. `damageBonus` = the Damage perk total (0.1 = +10%). On a headshot
-- the head multiplier applies. `shotNumber` counts bullets fired this life (1, 2, 3, ...):
-- every `nthEvery`-th one gets `nthBonus` extra (the Fifth Shot perk; 0 = no perk).
function GunRules.shotDamage(
	base: number,
	damageBonus: number,
	headshot: boolean,
	headMultiplier: number,
	shotNumber: number,
	nthEvery: number,
	nthBonus: number
): number
	local damage = base * (1 + damageBonus)
	if headshot then
		damage *= headMultiplier
	end
	if nthBonus > 0 and nthEvery > 0 and shotNumber % nthEvery == 0 then
		damage *= 1 + nthBonus
	end
	return damage
end

-- The spread cone's angle in degrees, from the current bloom (shots fired lately),
-- whether you're aiming or moving, and the Spread perk total (negative = tighter).
-- Never below 0.
function GunRules.spreadAngle(
	bloom: number,
	aiming: boolean,
	moving: boolean,
	hip: number,
	aim: number,
	movingExtra: number,
	aimBloomMultiplier: number,
	spreadBonus: number
): number
	local angle = if aiming then aim + bloom * aimBloomMultiplier else hip + bloom
	if moving then
		angle += movingExtra
	end
	return math.max(angle * (1 + spreadBonus), 0)
end

-- Bloom after one more shot, capped at `maxBloom`.
function GunRules.addBloom(bloom: number, perShot: number, maxBloom: number): number
	return math.min(bloom + perShot, maxBloom)
end

-- Bloom after `dt` seconds of shrinking at `recovery` degrees per second.
function GunRules.decayBloom(bloom: number, recovery: number, dt: number): number
	return math.max(bloom - recovery * dt, 0)
end

-- A random direction inside a cone of `angle` degrees, as two turns in RADIANS
-- (right, up) to apply to the straight-ahead direction. `r1` and `r2` are random numbers
-- in [0, 1). The square root spreads hits evenly over the cone's circle instead of
-- bunching them in the middle.
function GunRules.spreadOffset(angle: number, r1: number, r2: number): (number, number)
	local radius = math.rad(angle) * math.sqrt(r1)
	local around = r2 * 2 * math.pi
	return radius * math.cos(around), radius * math.sin(around)
end

-- Seconds a reload takes with the ReloadSpeed perk total (0.15 = 15% faster).
function GunRules.reloadTime(base: number, reloadBonus: number): number
	return base / (1 + reloadBonus)
end

return GunRules
