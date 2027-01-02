-- --- Services ---
local HttpService = game:GetService("HttpService")
local Players = game:GetService("Players")

-- --- Modules ---
local Config = require("config")
local KillLogService = require("services/killlog_service")
local Movement = require("movement")
local Registry = require("registry")
local State = require("state")
local TrainService = require("services/train_service")

-- --- Constants ---
local LocalPlayer = Players.LocalPlayer

-- --- Module ---
local RepIntel = {}

local ctx = {
    blacklistUntil = {},
    writeState = {},
}

local repKillCd = {
    path = "GenesisHub/cache/rep_kill_cooldowns.json",
    ttl = 86400,
    loaded = false,
    map = {},
}

local tankState = {
    path = "GenesisHub/cache/pvp_tank_cache.json",
    ttlSec = 1800,
    loaded = false,
    map = {},
}

local heroSessionState = {
    path = "GenesisHub/cache/rep_session_stats.json",
    windowSec = 3600,
    loaded = false,
    events = {},
}

-- --- Context ---
function RepIntel.bind(subCtx)
    if type(subCtx) == "table" and type(subCtx.blacklistUntil) == "table" then
        ctx.blacklistUntil = subCtx.blacklistUntil
    end
end

-- --- Persistence Helpers ---
local function writeJsonAsync(path, tbl)
    if type(writefile) ~= "function" then
        return
    end
    local ws = ctx.writeState
    if type(ws) ~= "table" then
        ws = {}
        ctx.writeState = ws
    end
    local slot = ws[path]
    if type(slot) ~= "table" then
        slot = { gen = 0, inFlight = false, pendingJson = nil }
        ws[path] = slot
    end
    local okEnc, json = pcall(function()
        return HttpService:JSONEncode(tbl)
    end)
    if not okEnc or type(json) ~= "string" then
        return
    end
    slot.gen = slot.gen + 1
    slot.pendingJson = json
    if slot.inFlight then
        return
    end
    slot.inFlight = true
    task.spawn(function()
        while slot.pendingJson ~= nil do
            local myGen = slot.gen
            local payload = slot.pendingJson
            slot.pendingJson = nil
            pcall(function()
                if type(makefolder) == "function" then
                    if type(isfolder) ~= "function" or not isfolder("GenesisHub") then
                        makefolder("GenesisHub")
                    end
                    if type(isfolder) ~= "function" or not isfolder("GenesisHub/cache") then
                        makefolder("GenesisHub/cache")
                    end
                end
                if slot.gen == myGen then
                    writefile(path, payload)
                end
            end)
        end
        slot.inFlight = false
    end)
end

local function loadExpiryMap(store)
    if store.loaded == true then
        return
    end
    store.loaded = true
    if type(isfile) ~= "function" or type(readfile) ~= "function" then
        return
    end
    pcall(function()
        local okEx, exists = pcall(isfile, store.path)
        if not okEx or not exists then
            return
        end
        local okRd, raw = pcall(readfile, store.path)
        if not okRd or type(raw) ~= "string" or #raw == 0 then
            return
        end
        local decoded = HttpService:JSONDecode(raw)
        if type(decoded) == "table" then
            local nowSec = os.time()
            for uid, exp in pairs(decoded) do
                local expNum = tonumber(exp)
                if expNum and expNum > nowSec then
                    store.map[tostring(uid)] = expNum
                end
            end
        end
    end)
end

local function isOnExpiryMap(store, userId)
    loadExpiryMap(store)
    local key = tostring(userId or "")
    local exp = tonumber(store.map[key])
    if not exp then
        return false
    end
    if os.time() >= exp then
        store.map[key] = nil
        return false
    end
    return true
end

local function recordExpiryMap(store, userId)
    loadExpiryMap(store)
    local nowSec = os.time()
    local clean = {}
    for uid, exp in pairs(store.map) do
        local expNum = tonumber(exp)
        if expNum and expNum > nowSec then
            clean[tostring(uid)] = expNum
        end
    end
    clean[tostring(userId or "")] = nowSec + (store.ttl or store.ttlSec or 1800)
    store.map = clean
    writeJsonAsync(store.path, clean)
end

local function countExpiryMap(store)
    loadExpiryMap(store)
    local nowSec = os.time()
    local count = 0
    for _, exp in pairs(store.map) do
        if (tonumber(exp) or 0) > nowSec then
            count = count + 1
        end
    end
    return count
end

-- --- 24h Kill Cooldown ---
function RepIntel.loadRepKillCooldowns()
    loadExpiryMap(repKillCd)
end

function RepIntel.isOnRepKillCooldown(userId)
    return isOnExpiryMap(repKillCd, userId)
end

function RepIntel.recordRepKillCooldown(userId)
    recordExpiryMap(repKillCd, userId)
end

function RepIntel.getRepKillCooldownCount()
    return countExpiryMap(repKillCd)
end

-- --- Tank Cache ---
function RepIntel.loadTankCache()
    loadExpiryMap(tankState)
end

function RepIntel.isOnTankCache(userId)
    return isOnExpiryMap(tankState, userId)
end

function RepIntel.recordTankCache(userId, _reason)
    recordExpiryMap(tankState, userId)
end

function RepIntel.getTankCacheCount()
    return countExpiryMap(tankState)
end

-- --- Cross-Session Hero Rep/hr Stats ---
local function loadHeroSessionStats()
    if heroSessionState.loaded == true then
        return
    end
    heroSessionState.loaded = true
    heroSessionState.events = {}
    if type(isfile) ~= "function" or type(readfile) ~= "function" then
        return
    end
    pcall(function()
        local okEx, exists = pcall(isfile, heroSessionState.path)
        if not okEx or not exists then
            return
        end
        local okRd, raw = pcall(readfile, heroSessionState.path)
        if not okRd or type(raw) ~= "string" or #raw == 0 then
            return
        end
        local decoded = HttpService:JSONDecode(raw)
        if type(decoded) == "table" then
            local cutoff = os.time() - heroSessionState.windowSec
            for _, row in ipairs(decoded) do
                local ts = type(row) == "table" and tonumber(row.ts) or 0
                if ts >= cutoff then
                    table.insert(heroSessionState.events, {
                        ts = ts,
                        repDelta = math.max(0, tonumber(row.repDelta) or 0),
                        kills = math.max(0, tonumber(row.kills) or 0),
                    })
                end
            end
        end
    end)
end

function RepIntel.recordHeroSessionEvent(repDelta, isKill)
    loadHeroSessionStats()
    local nowSec = os.time()
    local cutoff = nowSec - heroSessionState.windowSec
    local kept = {}
    for _, row in ipairs(heroSessionState.events) do
        if (tonumber(row.ts) or 0) >= cutoff then
            table.insert(kept, row)
        end
    end
    table.insert(kept, {
        ts = nowSec,
        repDelta = math.max(0, tonumber(repDelta) or 0),
        kills = (isKill == true) and 1 or 0,
    })
    heroSessionState.events = kept
    writeJsonAsync(heroSessionState.path, kept)
end

function RepIntel.getHeroSessionRollup()
    loadHeroSessionStats()
    local nowSec = os.time()
    local cutoff = nowSec - heroSessionState.windowSec
    local kept = {}
    local kills1h = 0
    local repGain1h = 0
    local oldestTs = nowSec
    for _, row in ipairs(heroSessionState.events) do
        local ts = tonumber(row.ts) or 0
        if ts >= cutoff then
            table.insert(kept, row)
            kills1h = kills1h + (tonumber(row.kills) or 0)
            repGain1h = repGain1h + (tonumber(row.repDelta) or 0)
            if ts < oldestTs then
                oldestTs = ts
            end
        end
    end
    heroSessionState.events = kept
    local spanSec = math.max(60, math.min(heroSessionState.windowSec, nowSec - oldestTs))
    local repPerHr = (repGain1h > 0) and math.floor((repGain1h / spanSec) * 3600 + 0.5) or 0
    return {
        kills1h = kills1h,
        repGain1h = repGain1h,
        repPerHr = repPerHr,
        windowMin = math.floor((spanSec / 60) + 0.5),
    }
end

-- --- Target Safety & Classification ---
function RepIntel.isProtectedTarget(plr)
    local char = plr and plr.Character
    if not char then
        return true
    end
    local hum = char:FindFirstChildOfClass("Humanoid")
    local hrp = char:FindFirstChild("HumanoidRootPart")
    if not hum or not hrp or hum.Health <= 0 then
        return true
    end
    if char:FindFirstChild("SafeZoneShield") or char:FindFirstChildOfClass("ForceField") then
        return true
    end
    local safePart = Registry.getSafeZonePart()
    if safePart and Movement.isInsideBox(hrp.Position, safePart, 1.5) then
        return true
    end
    return false
end

function RepIntel.hasApexBystander(targetPlr, targetPos, radius)
    if Config.get("rep_apex_bystander_veto") == false or typeof(targetPos) ~= "Vector3" then
        return false, nil
    end
    local cfgRad = tonumber(Config.get("rep_bystander_radius")) or 240
    local rad = tonumber(radius) or math.min(cfgRad, 240)
    local skipFriends = Config.get("rep_skip_friends") ~= false
    local skipAllies = Config.get("rep_skip_allies") ~= false
    local rawPP = tonumber(State.getStat("PP")) or 0
    local myFS = (tonumber(State.getStat("FS")) or 0) * (tonumber(State.getDamageMultiplier()) or 1)
    local myMaxHp = tonumber(State.getEffectiveMaxHp()) or 0
    local safePart = Registry.getSafeZonePart()
    for _, other in ipairs(Players:GetPlayers()) do
        if other ~= LocalPlayer and other ~= targetPlr then
            local skipO = (skipFriends and State.isFriendCached(other, false))
                or (skipAllies and KillLogService.isAllySquadMember(other))
            if not skipO then
                local oChar = other.Character
                local oHum = oChar and oChar:FindFirstChildOfClass("Humanoid")
                local oHrp = oChar and oChar:FindFirstChild("HumanoidRootPart")
                local oSafe = oChar ~= nil and (
                    oChar:FindFirstChild("SafeZoneShield") ~= nil
                    or oChar:FindFirstChildOfClass("ForceField") ~= nil
                    or (safePart ~= nil and oHrp ~= nil and Movement.isInsideBox(oHrp.Position, safePart, 1.5))
                )
                if oChar and oHum and oHrp and oHum.Health > 0 and (not oSafe) and (oHrp.Position - targetPos).Magnitude <= rad then
                    local oIntel = (type(State.getPlayerPowerIntel) == "function") and State.getPlayerPowerIntel(other) or nil
                    local oRatio = (type(oIntel) == "table" and oIntel.powerRatio ~= nil) and oIntel.powerRatio or State.getPlayerPowerRatio(other)
                    local oInvis = tonumber(other:GetAttribute("SPTS_Invisible")) or 0
                    local oIntelPP = (type(oIntel) == "table" and tonumber(oIntel.pp) and tonumber(oIntel.pp) > 0) and tonumber(oIntel.pp) or 0
                    local oKnownPP = math.max(oInvis, oIntelPP)
                    local oLb = State.getPlayerLeaderboardTag(other)
                    local oLbPlace = (type(oIntel) == "table" and tonumber(oIntel.lbPlace)) or (type(oLb) == "table" and tonumber(oLb.place)) or 9999
                    local oLbPower = (type(oIntel) == "table" and oIntel.lbPlace ~= nil) and (oIntel.isPowerBoard ~= false) or (type(oLb) == "table" and oLb.isPowerBoard ~= false)
                    local oMaxHp = State.getPlayerRealMaxHp(oHum)
                    if (oRatio ~= nil and oRatio >= 1.25)
                        or (type(oIntel) == "table" and oIntel.isGlassCannon == true)
                        or (rawPP > 0 and oKnownPP >= (rawPP * 10))
                        or (oLbPlace <= 100 and oLbPower)
                        or (myMaxHp > 0 and oMaxHp >= (myMaxHp * 1.50))
                        or (myFS > 0 and oMaxHp >= (myFS * 0.85))
                    then
                        return true, other
                    end
                end
            end
        end
    end
    return false, nil
end

function RepIntel.isGuardianTrap(plr)
    if not plr then
        return false
    end
    local guardianPlr = State.getPlayerGuardian(plr)
    if not guardianPlr or guardianPlr == LocalPlayer then
        return false
    end
    local gChar = guardianPlr.Character
    local gHum = gChar and gChar:FindFirstChildOfClass("Humanoid")
    if not gHum or gHum.Health <= 0 then
        return false
    end
    local rawPP = tonumber(State.getStat("PP")) or 0
    local gIntel = (type(State.getPlayerPowerIntel) == "function") and State.getPlayerPowerIntel(guardianPlr) or nil
    if type(gIntel) == "table" and (gIntel.isGlassCannon == true or (tonumber(gIntel.observedDmg) or 0) > 0) then
        return true
    end
    local gInvisAttr = guardianPlr:GetAttribute("SPTS_Invisible")
    local gInvisPP = (type(gInvisAttr) == "number" and gInvisAttr > 0) and gInvisAttr or nil
    local gIntelPP = (type(gIntel) == "table" and tonumber(gIntel.pp) and tonumber(gIntel.pp) > 0) and tonumber(gIntel.pp) or nil
    local gKnownPP = (gInvisPP and gIntelPP) and math.max(gInvisPP, gIntelPP) or (gInvisPP or gIntelPP)
    local enemyCanMeltUs = (gKnownPP ~= nil and rawPP > 0 and gKnownPP >= (rawPP * 10))
    if enemyCanMeltUs then
        return true
    end
    local gPowerRatio = (type(gIntel) == "table" and gIntel.powerRatio ~= nil) and gIntel.powerRatio or State.getPlayerPowerRatio(guardianPlr)
    if gPowerRatio ~= nil and gPowerRatio >= 1.25 then
        return true
    end
    local gLbTag = State.getPlayerLeaderboardTag(guardianPlr)
    if type(gLbTag) == "table" and gLbTag.isPowerBoard ~= false and (tonumber(gLbTag.place) or 9999) <= 100 then
        return true
    end
    if type(gIntel) == "table" and gIntel.lbPlace ~= nil and gIntel.isPowerBoard ~= false and (tonumber(gIntel.lbPlace) or 9999) <= 100 then
        return true
    end
    local gMaxHp = State.getPlayerRealMaxHp(gHum)
    if gMaxHp <= 0 then
        return true
    end
    local safetyMult = tonumber(Config.get("rep_fs_safety_mult")) or 1.5
    local myFS = State.getStat("FS") * State.getDamageMultiplier()
    return myFS < (gMaxHp * safetyMult)
end

function RepIntel.classifyPvpTarget(plr, unlocked, opts)
    local o = type(opts) == "table" and opts or {}
    if (not plr) or plr == LocalPlayer or (not plr.Parent) then
        return { tier = "HARD_SKIP", reason = "invalid", canOneShot = false, attackMode = "NONE", maxHp = 0 }
    end
    if (o.ignoreProtected ~= true) and RepIntel.isProtectedTarget(plr) then
        return { tier = "HARD_SKIP", reason = "protected", canOneShot = false, attackMode = "NONE", maxHp = 0 }
    end
    if RepIntel.isGuardianTrap(plr) then
        return { tier = "HARD_SKIP", reason = "guardian_trap", canOneShot = false, attackMode = "NONE", maxHp = 0 }
    end
    if RepIntel.isOnTankCache(plr.UserId) then
        return { tier = "HARD_SKIP", reason = "tank_cache", canOneShot = false, attackMode = "NONE", maxHp = 0 }
    end
    local char = plr.Character
    local hum = char and char:FindFirstChildOfClass("Humanoid")
    local hrp = char and char:FindFirstChild("HumanoidRootPart")
    if (not hum) or (not hrp) or hum.Health <= 0 then
        return { tier = "HARD_SKIP", reason = "dead_or_missing", canOneShot = false, attackMode = "NONE", maxHp = 0 }
    end

    local intel = (type(State.getPlayerPowerIntel) == "function") and State.getPlayerPowerIntel(plr) or nil
    local maxHp = State.getPlayerRealMaxHp(hum)
    local myFS = (tonumber(State.getStat("FS")) or 0) * (tonumber(State.getDamageMultiplier()) or 1)
    local rawPP = tonumber(State.getStat("PP")) or 0
    local hasSoul = type(unlocked) == "table" and unlocked.SoulAttack == true
    local hasSwordOrSoul = type(unlocked) == "table" and (unlocked.SwordRain == true or unlocked.SoulAttack == true)
    local invisAttr = plr:GetAttribute("SPTS_Invisible")
    local enemyInvisPP = (type(invisAttr) == "number" and invisAttr > 0) and invisAttr or nil
    local intelPP = (type(intel) == "table" and tonumber(intel.pp) and tonumber(intel.pp) > 0) and tonumber(intel.pp) or nil
    local enemyKnownPP = (enemyInvisPP and intelPP) and math.max(enemyInvisPP, intelPP) or (enemyInvisPP or intelPP)
    local enemyCanMeltUs = (enemyKnownPP ~= nil and rawPP > 0 and enemyKnownPP >= (rawPP * 10))
    local pRatio = (type(intel) == "table" and intel.powerRatio ~= nil) and intel.powerRatio or State.getPlayerPowerRatio(plr)
    local lbTag = State.getPlayerLeaderboardTag(plr)
    local lbPlace = (type(intel) == "table" and tonumber(intel.lbPlace)) or (type(lbTag) == "table" and tonumber(lbTag.place)) or 9999
    local lbIsPower = (type(intel) == "table" and intel.lbPlace ~= nil) and (intel.isPowerBoard ~= false) or (type(lbTag) == "table" and lbTag.isPowerBoard ~= false)
    local isGlassCannon = (type(intel) == "table" and intel.isGlassCannon == true)
    local observedDmg = (type(intel) == "table" and tonumber(intel.observedDmg)) or 0
    local isNemesis = (type(KillLogService.isNemesis) == "function") and (select(1, KillLogService.isNemesis(plr)) == true) or false
    local safeOnly = (Config.get("rep_safe_only") == true)
    local safetyMult = math.max(1.0, tonumber(Config.get("rep_fs_safety_mult")) or 1.5)
    local oneShotMult = math.max(safetyMult, tonumber(Config.get("rep_oneshot_mult")) or 5.0)
    local fsOneShot = (maxHp > 0) and (myFS >= (maxHp * oneShotMult))
    local ppOneShot = hasSoul and (enemyKnownPP ~= nil) and (rawPP >= (enemyKnownPP * 250))
    local fsSafe = (maxHp > 0) and (myFS >= (maxHp * safetyMult))
    local ppMelt = hasSwordOrSoul and (enemyKnownPP ~= nil) and (rawPP >= (enemyKnownPP * 111))
    local senseAlpha = hasSoul and State.getPowerSenseAlpha(plr) or nil
    local senseWeak = (senseAlpha ~= nil and senseAlpha > 0 and not enemyCanMeltUs)

    if safeOnly then
        if enemyCanMeltUs then
            return { tier = "HARD_SKIP", reason = "enemy_soul_melt", canOneShot = false, attackMode = "NONE", maxHp = maxHp }
        end
        if isGlassCannon then
            return { tier = "HARD_SKIP", reason = "glass_cannon", canOneShot = false, attackMode = "NONE", maxHp = maxHp }
        end
        if observedDmg > 0 then
            return { tier = "HARD_SKIP", reason = "observed_dmg", canOneShot = false, attackMode = "NONE", maxHp = maxHp }
        end
        if isNemesis then
            return { tier = "HARD_SKIP", reason = "nemesis", canOneShot = false, attackMode = "NONE", maxHp = maxHp }
        end
        if pRatio ~= nil and pRatio >= 1.25 then
            return { tier = "HARD_SKIP", reason = "high_power_ratio", canOneShot = false, attackMode = "NONE", maxHp = maxHp }
        end
        if lbPlace <= 100 and lbIsPower then
            return { tier = "HARD_SKIP", reason = "top100_lb", canOneShot = false, attackMode = "NONE", maxHp = maxHp }
        end
        if maxHp <= 0 and (not senseWeak) then
            return { tier = "HARD_SKIP", reason = "unknown_hp", canOneShot = false, attackMode = "NONE", maxHp = maxHp }
        end
        if (not fsSafe) and (not ppMelt) and (not senseWeak) then
            return { tier = "HARD_SKIP", reason = "unsafe_reflect", canOneShot = false, attackMode = "NONE", maxHp = maxHp }
        end
        if o.skipBystanderCheck ~= true then
            local hasApex, apexPlr = RepIntel.hasApexBystander(plr, hrp.Position)
            if hasApex then
                return {
                    tier = "HARD_SKIP",
                    reason = "apex_bystander:" .. tostring(apexPlr and apexPlr.Name or "APEX"),
                    canOneShot = false,
                    attackMode = "NONE",
                    maxHp = maxHp,
                }
            end
        end
    end

    if fsOneShot or ppOneShot then
        return {
            tier = "ONE_SHOT",
            reason = fsOneShot and "fs_oneshot" or "pp_oneshot",
            canOneShot = true,
            attackMode = fsOneShot and "FS_FAST" or "PP_FAST",
            maxHp = maxHp,
        }
    end
    return {
        tier = "FULL_BURST",
        reason = fsSafe and "fs_burst" or (ppMelt and "pp_melt" or (senseWeak and "power_sense" or "unsafe_override")),
        canOneShot = false,
        attackMode = (fsSafe or not safeOnly) and "FULL_MIXED" or "PP_MELT",
        maxHp = maxHp,
    }
end

function RepIntel.isSafeToEngage(hum, unlocked, plr)
    if plr ~= nil then
        local cls = RepIntel.classifyPvpTarget(plr, unlocked)
        return cls.tier ~= "HARD_SKIP"
    end
    if Config.get("rep_safe_only") ~= true then
        return true
    end
    local maxHp = State.getPlayerRealMaxHp(hum)
    if maxHp <= 0 then
        return false
    end
    local safetyMult = tonumber(Config.get("rep_fs_safety_mult")) or 1.5
    local mult = State.getDamageMultiplier()
    local myFS = State.getStat("FS") * mult
    return myFS >= (maxHp * safetyMult)
end

-- --- Candidate Scanners ---
function RepIntel.findHeroOppCandidate(unlocked)
    local now = os.clock()
    local blacklistUntil = ctx.blacklistUntil
    local skipFriends = Config.get("rep_skip_friends") ~= false
    local skipAllies = Config.get("rep_skip_allies") ~= false
    local myFS = State.getStat("FS") * State.getDamageMultiplier()
    local rawPP = State.getStat("PP")
    local myMaxHp = State.getEffectiveMaxHp()
    local hasSoul = unlocked and unlocked.SoulAttack == true
    local safePart = Registry.getSafeZonePart()
    for _, plr in ipairs(Players:GetPlayers()) do
        if plr ~= LocalPlayer then
            local blUntil = blacklistUntil[plr.UserId]
            local isAlly = skipAllies and KillLogService.isAllySquadMember(plr)
            if (not blUntil or now >= blUntil)
                and (not RepIntel.isOnTankCache(plr.UserId))
                and (not RepIntel.isOnRepKillCooldown(plr.UserId))
                and (not skipFriends or not State.isFriendCached(plr, false))
                and (not isAlly)
                and (not RepIntel.isGuardianTrap(plr))
                and State.getPlayerReputation(plr) < 0
                and not RepIntel.isProtectedTarget(plr)
            then
                local char = plr.Character
                local hum = char and char:FindFirstChildOfClass("Humanoid")
                local hrp = char and char:FindFirstChild("HumanoidRootPart")
                if hum and hrp and hum.Health > 0 then
                    local intel = (type(State.getPlayerPowerIntel) == "function") and State.getPlayerPowerIntel(plr) or nil
                    local maxHp = State.getPlayerRealMaxHp(hum)
                    local invisAttr = plr:GetAttribute("SPTS_Invisible")
                    local enemyInvisPP = (type(invisAttr) == "number" and invisAttr > 0) and invisAttr or nil
                    local intelPP = (type(intel) == "table" and tonumber(intel.pp) and tonumber(intel.pp) > 0) and tonumber(intel.pp) or nil
                    local enemyKnownPP = (enemyInvisPP and intelPP) and math.max(enemyInvisPP, intelPP) or (enemyInvisPP or intelPP)
                    local enemyCanMeltUs = (enemyKnownPP ~= nil and rawPP > 0 and enemyKnownPP >= rawPP * 10)
                    local pRatio = (type(intel) == "table" and intel.powerRatio ~= nil) and intel.powerRatio or State.getPlayerPowerRatio(plr)
                    local lbTag = State.getPlayerLeaderboardTag(plr)
                    local blockedByIntel = (type(intel) == "table" and (intel.isGlassCannon == true or (tonumber(intel.observedDmg) or 0) > 0))
                        or ((type(KillLogService.isNemesis) == "function") and (select(1, KillLogService.isNemesis(plr)) == true))
                    local blockedByPower = (pRatio ~= nil and pRatio >= 1.25)
                    local blockedByLb = (lbTag ~= nil and (tonumber(lbTag.place) or 9999) <= 100 and (lbTag.isPowerBoard ~= false or not (maxHp > 0 and myFS >= maxHp * 3)))
                    if (not enemyCanMeltUs) and (not blockedByIntel) and (not blockedByPower) and (not blockedByLb) then
                        local fsOneShot = (maxHp > 0 and myFS >= maxHp * 5)
                        local ppMelt = hasSoul and (
                            (enemyKnownPP ~= nil and rawPP >= (enemyKnownPP * 111))
                            or ((State.getPowerSenseAlpha(plr) or 0) > 0 and not enemyCanMeltUs)
                        )
                        if fsOneShot or ppMelt then
                            local bystanderUnsafe = false
                            for _, other in ipairs(Players:GetPlayers()) do
                                if other ~= LocalPlayer and other ~= plr then
                                    local skipO = (skipFriends and State.isFriendCached(other, false))
                                        or (skipAllies and KillLogService.isAllySquadMember(other))
                                    if not skipO then
                                        local oChar = other.Character
                                        local oHum = oChar and oChar:FindFirstChildOfClass("Humanoid")
                                        local oHrp = oChar and oChar:FindFirstChild("HumanoidRootPart")
                                        local oSafe = oChar ~= nil and (
                                            oChar:FindFirstChild("SafeZoneShield") ~= nil
                                            or oChar:FindFirstChildOfClass("ForceField") ~= nil
                                            or (safePart ~= nil and oHrp ~= nil and Movement.isInsideBox(oHrp.Position, safePart, 1.5))
                                        )
                                        if oChar and oHum and oHrp and oHum.Health > 0 and (not oSafe) and (oHrp.Position - hrp.Position).Magnitude <= 450 then
                                            local oIntel = (type(State.getPlayerPowerIntel) == "function") and State.getPlayerPowerIntel(other) or nil
                                            local oRatio = (type(oIntel) == "table" and oIntel.powerRatio ~= nil) and oIntel.powerRatio or State.getPlayerPowerRatio(other)
                                            local oInvis = tonumber(other:GetAttribute("SPTS_Invisible")) or 0
                                            local oIntelPP = (type(oIntel) == "table" and tonumber(oIntel.pp) and tonumber(oIntel.pp) > 0) and tonumber(oIntel.pp) or 0
                                            local oKnownPP = math.max(oInvis, oIntelPP)
                                            local oLb = State.getPlayerLeaderboardTag(other)
                                            local oMaxHp = State.getPlayerRealMaxHp(oHum)
                                            if (oRatio ~= nil and oRatio >= 0.5)
                                                or (type(oIntel) == "table" and oIntel.isGlassCannon == true)
                                                or (rawPP > 0 and oKnownPP >= rawPP * 5)
                                                or (oLb ~= nil and (tonumber(oLb.place) or 9999) <= 100 and oLb.isPowerBoard ~= false)
                                                or (oMaxHp <= 0)
                                                or (myMaxHp > 0 and oMaxHp >= myMaxHp * 0.5)
                                            then
                                                bystanderUnsafe = true
                                                break
                                            end
                                        end
                                    end
                                end
                            end
                            if not bystanderUnsafe then
                                return plr
                            end
                        end
                    end
                end
            end
        end
    end
    return nil
end

function RepIntel.findNemesisBountyCandidate(unlocked)
    if Config.get("surv_nemesis_auto_bounty") ~= true or Config.get("rep_enabled") == true then
        return nil
    end
    local ins = (type(TrainService.getAliveInsuranceStatus) == "function") and TrainService.getAliveInsuranceStatus() or nil
    if type(ins) == "table" and ins.defcon == 1 then
        return nil
    end
    if type(KillLogService.getOnlineNemeses) ~= "function" then
        return nil
    end
    local now = os.clock()
    local blacklistUntil = ctx.blacklistUntil
    local protectGoodRep = (Config.get("surv_counter_protect_good_rep") ~= false)
    local myFS = State.getStat("FS") * State.getDamageMultiplier()
    local rawPP = State.getStat("PP")
    local hasSoul = unlocked and unlocked.SoulAttack == true
    local list = KillLogService.getOnlineNemeses()
    if type(list) ~= "table" then
        return nil
    end
    for _, row in ipairs(list) do
        local plr = row.player
        if plr and plr.Parent and plr ~= LocalPlayer then
            local blUntil = blacklistUntil[plr.UserId]
            if (not blUntil or now >= blUntil)
                and (not RepIntel.isOnTankCache(plr.UserId))
                and (not RepIntel.isProtectedTarget(plr))
                and State.getPlayerGuardian(plr) == nil
                and (not protectGoodRep or State.getPlayerReputation(plr) < 0)
            then
                local char = plr.Character
                local hum = char and char:FindFirstChildOfClass("Humanoid")
                local hrp = char and char:FindFirstChild("HumanoidRootPart")
                if hum and hrp and hum.Health > 0 then
                    local maxHp = State.getPlayerRealMaxHp(hum)
                    if maxHp > 0 then
                        local invisAttr = plr:GetAttribute("SPTS_Invisible")
                        local enemyInvisPP = (type(invisAttr) == "number" and invisAttr > 0) and invisAttr or nil
                        local pRatio = State.getPlayerPowerRatio(plr)
                        local enemyCanMeltUs = (enemyInvisPP ~= nil and rawPP > 0 and enemyInvisPP >= (rawPP * 5))
                        local tooStrong = (pRatio ~= nil and pRatio >= 0.80)
                        if (not enemyCanMeltUs) and (not tooStrong) then
                            local canOneShot = (myFS >= (maxHp * 3)) or (hasSoul and enemyInvisPP ~= nil and rawPP >= (enemyInvisPP * 111))
                            if canOneShot and (not RepIntel.hasApexBystander(plr, hrp.Position)) then
                                return plr
                            end
                        end
                    end
                end
            end
        end
    end
    return nil
end

-- --- Lifecycle ---
function RepIntel.reset()
    tankState.loaded = false
    tankState.map = {}
end

return RepIntel
