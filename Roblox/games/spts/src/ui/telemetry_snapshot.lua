-- --- Services ---
local RunService = game:GetService("RunService")

-- --- Modules ---
local Config = require("config")
local Registry = require("registry")
local State = require("state")
local Watcher = require("watcher")
local BrainService = require("services/brain_service")
local CombatService = require("services/combat_service")
local GearService = require("services/gear_service")
local QuestService = require("services/quest_service")
local RepService = require("services/rep_service")
local TrainService = require("services/train_service")
local UpgradeService = require("services/upgrade_service")

-- --- Constants ---
local TelemetrySnapshot = {
    COMPACT_TTL = 3.0,
    FULL_TTL = 1.0,
}

local ALL_STATS = { "FS", "BT", "PP", "MS", "JF" }
local BREAKPOINT_STATS = { "BT", "FS", "PP" }
local RATE_KEYS = { "FS", "BT", "PP", "MS", "JF", "Shards", "Tokens" }

-- --- Cache & Cheap FPS State ---
local compactCache = nil
local compactAt = -1
local fullCache = nil
local fullAt = -1

local fpsConn = nil
local fpsFrames = 0
local fpsWindowStart = 0
local fpsValue = 0

-- --- Helpers ---
local function isFinite(n)
    return type(n) == "number" and n == n and n ~= math.huge and n ~= -math.huge
end

local function ensureFpsCounter()
    if fpsConn ~= nil then
        return
    end
    fpsWindowStart = os.clock()
    fpsFrames = 0
    local ok, conn = pcall(function()
        return RunService.RenderStepped:Connect(function()
            fpsFrames = fpsFrames + 1
        end)
    end)
    if ok and conn then
        fpsConn = conn
    end
end

local function getCheapFps()
    ensureFpsCounter()
    local now = os.clock()
    local dt = now - fpsWindowStart
    if dt >= 0.5 then
        if fpsFrames > 0 and dt > 0 then
            fpsValue = math.floor((fpsFrames / dt) + 0.5)
        end
        fpsFrames = 0
        fpsWindowStart = now
    end
    return fpsValue
end

local function shortenZoneLabel(zoneStr)
    local s = tostring(zoneStr or "")
    s = string.gsub(s, "^%s+", "")
    s = string.gsub(s, "%s+$", "")
    if s == "" then
        return "None"
    end
    s = string.gsub(s, "^%[[%w_]+%]%s*", "")
    s = string.gsub(s, "%s*%(TP:[^)]*%)", "")
    s = string.gsub(s, "%s*%(BT:[^)]*%)", "")
    s = string.gsub(s, "%s*%(FS:[^)]*%)", "")
    s = string.gsub(s, "%s*%(PP:[^)]*%)", "")
    s = string.gsub(s, "%s*%(x[^)]*%)", "")
    local zNum, zName = string.match(s, "^Zone%s+(%d+)%s*:%s*([^%-]+)")
    if zNum and zName then
        zName = string.gsub(zName, "%s+$", "")
        return "Z" .. zNum .. " " .. zName
    end
    s = string.gsub(s, "%s+%-%s+.*$", "")
    s = string.gsub(s, "%s+$", "")
    return s ~= "" and s or "None"
end

local function readHpPct()
    local rawHp = tonumber(State.getHpPercent())
    if isFinite(rawHp) then
        return math.clamp(math.floor(rawHp + 0.5), 0, 100)
    end
    return 100
end

local function readAliveDefcon()
    local ok, ins = pcall(TrainService.getAliveInsuranceStatus)
    if ok and type(ins) == "table" and tonumber(ins.defcon) == 1 then
        return 1
    end
    return 2
end

local function readF2pVerified()
    local ok, data = pcall(State.getClientData)
    if ok and type(data) == "table" and type(data.Settings) == "table" then
        return data.Settings.AcceptGifts == false
    end
    return false
end

local function resolveGoalSummary(activeMode, activeStat, breakpoints)
    local isCombat = (activeMode == "Combat")
    if isCombat then
        if Config.get("cb_hunt_index_enabled") == true then
            local okIdx, idxTxt = pcall(CombatService.getHuntIndexTelemetryText)
            if okIdx and type(idxTxt) == "string" then
                local done, total = string.match(idxTxt, "(%d+)/(%d+)")
                if done and total and tonumber(total) > 0 then
                    local pct = math.clamp((tonumber(done) / tonumber(total)) * 100, 0, 100)
                    return {
                        kind = "hunt_index",
                        label = "Hunt Index",
                        pct = pct,
                        etaText = string.format("%s/%s", done, total),
                        stat = activeStat,
                    }
                end
            end
        end
        return {
            kind = "combat",
            label = shortenZoneLabel(State.currentZone),
            pct = readHpPct(),
            etaText = "Live",
            stat = activeStat,
        }
    end

    local okEta, eta = pcall(QuestService.getActiveTrainingEta, activeStat)
    if okEta and type(eta) == "table" then
        local etaSec = tonumber(eta.etaSec)
        local etaText = (isFinite(etaSec) and etaSec >= 0) and State.formatDuration(etaSec) or "?"
        local pct = math.clamp(tonumber(eta.progressPct) or 0, 0, 100)
        return {
            kind = "quest",
            label = tostring(eta.questLabel or "Active Quest"),
            pct = pct,
            etaSec = etaSec,
            etaText = etaText,
            stat = tostring(eta.stat or activeStat or "FS"),
            rawEta = eta,
        }
    end

    local bp = (type(breakpoints) == "table" and activeStat) and breakpoints[activeStat] or nil
    if bp == nil and activeStat then
        local okBp, fetched = pcall(Registry.getNextTrainingBreakpoint, activeStat)
        if okBp and type(fetched) == "table" then
            bp = fetched
        end
    end
    if type(bp) == "table" then
        local pct = math.clamp(tonumber(bp.progressPct) or 0, 0, 100)
        local rem = math.max(0, (tonumber(bp.req) or 0) - (tonumber(bp.current) or 0))
        local rateSec = tonumber(State.getRollingRatePerSec(activeStat)) or 0
        local etaSec = (isFinite(rateSec) and rateSec > 0 and rem > 0) and (rem / rateSec) or nil
        return {
            kind = "breakpoint",
            label = tostring(bp.label or (tostring(activeStat) .. " Breakpoint")),
            pct = pct,
            etaSec = etaSec,
            etaText = etaSec and State.formatDuration(etaSec) or "?",
            stat = activeStat,
        }
    end

    return {
        kind = "idle",
        label = tostring(State.doing or "Idle"),
        pct = 0,
        etaText = "--",
        stat = activeStat,
    }
end

local function buildCompact(now)
    local activeMode = tostring(State.activeMode or "Idle")
    local doing = tostring(State.doing or "Idle")
    local activeStat = tostring(State.activeTrainStat or Config.get("tr_stat") or "FS")
    local hpPct = readHpPct()
    local deltaKey = (type(State.getDeltaKeyStatus) == "function") and State.getDeltaKeyStatus(false) or nil

    local rawRank = tostring(State.getStat("Rank") or "")
    local stats = {
        TP = tonumber(State.getStat("TP")) or 0,
        FS = tonumber(State.getStat("FS")) or 0,
        BT = tonumber(State.getStat("BT")) or 0,
        PP = tonumber(State.getStat("PP")) or 0,
        Tokens = tonumber(State.getStat("Tokens")) or 0,
        Shards = tonumber(State.getStat("Shards")) or 0,
        Rank = (#rawRank > 0) and rawRank or tostring(State.getRankName() or "Unknown"),
        hpPct = hpPct,
    }

    local goal = resolveGoalSummary(activeMode, activeStat, nil)
    local isPaused = (State.paused == true) or (State.updateGuardPaused == true)
    local isCombatEngaged = (State.isCombatEngaged == true) or (activeMode == "Combat")

    return {
        compact = true,
        ts = now,
        stats = stats,
        hpPct = hpPct,
        activeMode = activeMode,
        doing = doing,
        activeStat = activeStat,
        currentZoneShort = shortenZoneLabel(State.currentZone),
        goal = goal,
        deltaKey = deltaKey,
        fps = getCheapFps(),
        aliveDefcon = readAliveDefcon(),
        isPaused = isPaused,
        isCombatEngaged = isCombatEngaged,
    }
end

local function buildFull(now)
    local activeMode = tostring(State.activeMode or "Idle")
    local doing = tostring(State.doing or "Idle")
    local activeStat = tostring(State.activeTrainStat or Config.get("tr_stat") or "FS")
    local hpPct = readHpPct()
    local stats = State.getAllStats() or {}
    if tostring(stats.Rank or "") == "" then
        stats.Rank = tostring(State.getRankName() or "Unknown")
    end
    stats.hpPct = hpPct

    local multipliers = {}
    local upgrades = {}
    for _, stat in ipairs(ALL_STATS) do
        local okBd, bd = pcall(State.getMultiplierBreakdown, stat)
        if okBd and type(bd) == "table" then
            multipliers[stat] = bd
        end
        local okUp, price, nextMulti, upBd = pcall(UpgradeService.getUpgradeInfo, stat)
        if okUp then
            upgrades[stat] = {
                price = tonumber(price) or 0,
                nextMulti = tonumber(nextMulti) or 0,
                breakdown = type(upBd) == "table" and upBd or multipliers[stat],
            }
        end
    end

    local breakpoints = {}
    for _, stat in ipairs(BREAKPOINT_STATS) do
        local okBp, bp = pcall(Registry.getNextTrainingBreakpoint, stat)
        if okBp and type(bp) == "table" then
            breakpoints[stat] = bp
        end
    end

    local okGroups, ownedPackGroups = pcall(GearService.buildOwnedItemGroups)
    if not okGroups or type(ownedPackGroups) ~= "table" then
        ownedPackGroups = {}
    end

    local packOwnedCount = 0
    local packTotalCount = 0
    local nextPackId = nil
    local nextPackPrice = 0
    local okPacks, packs = pcall(Registry.getPacks)
    if okPacks and type(packs) == "table" then
        packTotalCount = #packs
        for _, p in ipairs(packs) do
            if type(p) == "table" and p.id ~= nil then
                local okOwn, isDone = pcall(GearService.isPackOwned, p.id, ownedPackGroups)
                if okOwn and isDone == true then
                    packOwnedCount = packOwnedCount + 1
                elseif nextPackId == nil then
                    nextPackId = p.id
                    nextPackPrice = tonumber(p.price) or 0
                end
            end
        end
    end

    local okEv, liveEvents = pcall(Registry.getLiveEventsSnapshot)
    if not okEv or type(liveEvents) ~= "table" then
        liveEvents = nil
    end

    local goal = resolveGoalSummary(activeMode, activeStat, breakpoints)
    local activeEta = type(goal) == "table" and goal.rawEta or nil

    local okRoi, tokenRoi = pcall(UpgradeService.getTokenRoiInfo, activeStat, activeEta)
    if not okRoi or type(tokenRoi) ~= "table" then
        tokenRoi = nil
    end

    local pendingGift = nil
    if type(State.getPendingTokenGiftInfo) == "function" then
        local okGift, gInfo = pcall(State.getPendingTokenGiftInfo)
        if okGift and type(gInfo) == "table" then
            pendingGift = gInfo
        end
    end
    if not pendingGift then
        pendingGift = { amount = 0, kind = nil, claimed = false }
    end

    local guardian = {}
    if type(State.getGuardianInfo) == "function" then
        local okGi, gi = pcall(State.getGuardianInfo)
        if okGi and type(gi) == "table" then
            guardian = gi
        end
    end
    local okAp, ap = pcall(TrainService.getGuardianAutopilotStatus)
    if okAp and type(ap) == "table" then
        guardian.autopilot = ap
    end

    local okBrain, brainDecision = pcall(BrainService.getDecisionSummary)
    if not okBrain then
        brainDecision = nil
    end

    local okHero, heroGrind = pcall(RepService.getHeroGrindStats)
    if not okHero or type(heroGrind) ~= "table" then
        heroGrind = nil
    end

    local okPerf, perf = pcall(Watcher.getPerfSnapshot)
    if not okPerf or type(perf) ~= "table" then
        perf = { fps = getCheapFps(), ramMB = 0, workspaceChildren = 0, buckets = {} }
    end

    local rates = {}
    for _, key in ipairs(RATE_KEYS) do
        local sec = tonumber(State.getRollingRatePerSec(key)) or 0
        rates[key] = isFinite(sec) and sec or 0
    end
    local gains = State.getSessionGains() or {}
    local elapsedSec = math.max(1, tonumber(gains.elapsedSec) or 1)
    local killHr = ((tonumber(gains.Kills) or 0) / elapsedSec) * 3600
    local shardHr = (rates.Shards or 0) * 3600
    local rankTokMin = (type(State.getRankTokenPerMin) == "function" and tonumber(State.getRankTokenPerMin())) or 0
    rates.sessionGains = gains
    rates.killHr = isFinite(killHr) and killHr or 0
    rates.shardHr = isFinite(shardHr) and shardHr or 0
    rates.rankTokMin = isFinite(rankTokMin) and rankTokMin or 0

    local deltaKey = (type(State.getDeltaKeyStatus) == "function") and State.getDeltaKeyStatus(false) or nil
    local isPaused = (State.paused == true) or (State.updateGuardPaused == true)
    local isCombatEngaged = (State.isCombatEngaged == true) or (activeMode == "Combat")

    return {
        compact = false,
        ts = now,
        stats = stats,
        hpPct = hpPct,
        activeMode = activeMode,
        doing = doing,
        activeStat = activeStat,
        currentZoneShort = shortenZoneLabel(State.currentZone),
        goal = goal,
        multipliers = multipliers,
        upgrades = upgrades,
        breakpoints = breakpoints,
        ownedPackGroups = ownedPackGroups,
        packCompletion = {
            owned = packOwnedCount,
            total = packTotalCount,
            nextId = nextPackId,
            nextPrice = nextPackPrice,
            x9Cost = nextPackPrice * 9,
        },
        liveEvents = liveEvents,
        tokenRoi = tokenRoi,
        pendingGift = pendingGift,
        pendingTokenGift = tonumber(pendingGift.amount) or 0,
        guardian = guardian,
        brainDecision = brainDecision,
        heroGrind = heroGrind,
        perf = perf,
        fps = math.floor(tonumber(perf.fps) or getCheapFps()),
        rates = rates,
        deltaKey = deltaKey,
        f2pVerified = readF2pVerified(),
        aliveDefcon = readAliveDefcon(),
        isPaused = isPaused,
        isCombatEngaged = isCombatEngaged,
    }
end

-- --- Public API ---
function TelemetrySnapshot.get(opts)
    local options = type(opts) == "table" and opts or {}
    local isCompact = options.compact == true
    local force = options.force == true
    local now = os.clock()

    if isCompact then
        if (not force) and compactCache ~= nil and (now - compactAt) < TelemetrySnapshot.COMPACT_TTL then
            return compactCache
        end
        if (not force) and fullCache ~= nil and (now - fullAt) < TelemetrySnapshot.FULL_TTL then
            return fullCache
        end
        compactCache = buildCompact(now)
        compactAt = now
        return compactCache
    end

    if (not force) and fullCache ~= nil and (now - fullAt) < TelemetrySnapshot.FULL_TTL then
        return fullCache
    end
    fullCache = buildFull(now)
    fullAt = now
    compactCache = fullCache
    compactAt = now
    return fullCache
end

function TelemetrySnapshot.invalidate()
    compactCache = nil
    compactAt = -1
    fullCache = nil
    fullAt = -1
end

function TelemetrySnapshot.formatQuestEtaRichText(override)
    local ov = type(override) == "table" and override or nil
    if ov and ov.etaError ~= nil then
        return "ETA Error: " .. tostring(ov.etaError)
    end
    local eta = ov and ov.eta or nil
    if eta == nil then
        local okEta, fetched = pcall(QuestService.getActiveTrainingEta, State.activeTrainStat)
        if not okEta then
            return "ETA Error: " .. tostring(fetched)
        end
        eta = fetched
    end
    if type(eta) ~= "table" then
        return "No active quest ETA"
    end
    if eta.metadataLoading == true or tostring(eta.questType or "") == "Loading" then
        return tostring(eta.questLabel or "Loading Quest Data")
    end
    local etaSec = tonumber(eta.etaSec)
    local etaTxt = (isFinite(etaSec) and etaSec >= 0) and State.formatDuration(etaSec) or "?"
    return string.format("%s | %.0f%% | ETA %s", tostring(eta.questLabel or "Quest"), tonumber(eta.progressPct) or 0, etaTxt)
end

function TelemetrySnapshot.formatQuestEtaLine()
    return TelemetrySnapshot.formatQuestEtaRichText()
end

function TelemetrySnapshot.formatQuestPriorityRichText()
    return TelemetrySnapshot.formatQuestEtaRichText()
end

function TelemetrySnapshot.resolveHeroState(snap)
    local s = type(snap) == "table" and snap or TelemetrySnapshot.get({ compact = true })
    local stats = type(s.stats) == "table" and s.stats or {}
    local tpStr = State.formatNumber(tonumber(stats.TP) or 0)
    local rawRank = tostring(stats.Rank or "")
    local rankStr = (#rawRank > 0) and rawRank or tostring(State.getRankName() or "Unknown")
    return {
        title = tostring(s.doing or s.activeMode or "Idle"),
        metrics = string.format("TP %s | %s | HP %d%%", tpStr, rankStr, tonumber(s.hpPct) or 100),
    }
end

function TelemetrySnapshot.destroy()
    TelemetrySnapshot.invalidate()
    if fpsConn ~= nil then
        pcall(function()
            fpsConn:Disconnect()
        end)
        fpsConn = nil
    end
end

return TelemetrySnapshot
