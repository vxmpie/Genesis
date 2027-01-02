-- --- Services ---
local HttpService = game:GetService("HttpService")
local RunService = game:GetService("RunService")
local Stats = game:GetService("Stats")
local Workspace = game:GetService("Workspace")

-- --- Modules ---
local Config = require("config")
local KillLogService = require("services/killlog_service")
local Registry = require("registry")
local State = require("state")
local okBi, BuildInfo = pcall(require, "build_info")

-- --- Constants ---
local HUB_DIR = "GenesisHub"
local DIAG_DIR = "GenesisHub/diagnostics"
local DIAG_PATH = "GenesisHub/diagnostics/spts_diag.json"
local SELFTEST_PATH = "GenesisHub/diagnostics/spts_selftest.json"
local DEATH_REPORT_PATH = "GenesisHub/diagnostics/last_death.json"
local GROWTH_LEDGER_PATH = "GenesisHub/diagnostics/spts_growth_history.json"
local REMOTE_CMD_PATH = "GenesisHub/diagnostics/spts_cmd.json"
local REMOTE_CMD_ACK_PATH = "GenesisHub/diagnostics/spts_cmd_ack.json"
local AUTO_DUMP_INTERVAL = 30
local GROWTH_SAMPLE_INTERVAL = 300
local GROWTH_SETTLE_DELAY = 60
local MAX_GROWTH_ENTRIES = 288
local REMOTE_CMD_POLL_INTERVAL = 2.0
local REMOTE_CMD_MAX_AGE_SEC = 300
local MAX_ACTIONS = 40
local MAX_HIGH_SIGNAL = 30
local FPS_SLOTS = 60
local TREND_INTERVAL = 60
local MAX_TREND_ENTRIES = 15

-- --- Module ---
local Watcher = {}

local frameTimes = {}
local frameIdx = 0
local frameCount = 0
local renderConn = nil
local buckets = {}
local recentActions = {}
local highSignalActions = {}
local runtimeErrors = {}
local runtimeErrorLastLogAt = {}
local lastDumpAt = 0
local autoDumpInFlight = false
local perfMetaProvider = nil
local recoveryHandlers = nil
local deathForensicsState = {
    maxEvents = 24,
    events = {},
    lastReport = nil,
    lastDodgeReason = "None",
}
local trendState = {
    lastSampleAt = 0,
    entries = {},
}
local growthLedgerState = {
    loaded = false,
    lastSampleAt = 0,
    entries = {},
}
local remoteCmdState = {
    lastPollAt = 0,
    lastProcessedCmdId = nil,
    asyncInFlight = false,
}

local rateWatchdog = {
    stat = nil,
    sessionStartedAt = 0,
    peakRatePerSec = 0,
    ringCap = 600,
    peakRing = { buf = {}, head = 1, count = 0, cap = 600 },
    lastSampleAt = 0,
    degradedSinceAt = 0,
    lastAlertAt = 0,
    softHealAttemptedAt = 0,
    lastHopRecoveryAt = 0,
    hopRecoveryGraceUntil = 0,
    btStepLabel = "",
    lastKeyLockLogAt = 0,
    lastCadenceSampleAt = 0,
    statStableSinceAt = 0,
    lastCadenceZone = "",
    lastCadenceGive = 0,
    status = "OK",
    currentRatePerSec = 0,
    ratioPct = 100,
    stalledSec = 0,
    reason = "Healthy",
    dualKills = {
        peakRatePerSec = 0,
        peakRing = { buf = {}, head = 1, count = 0, cap = 600 },
        lastSampleAt = 0,
        degradedSinceAt = 0,
        currentRatePerSec = 0,
        ratioPct = 100,
        stalledSec = 0,
    },
    dualShards = {
        peakRatePerSec = 0,
        peakRing = { buf = {}, head = 1, count = 0, cap = 600 },
        lastSampleAt = 0,
        currentRatePerSec = 0,
        ratioPct = 100,
    },
}

function rateWatchdog.resetRing(ring)
    if type(ring) ~= "table" then
        return
    end
    ring.buf = {}
    ring.head = 1
    ring.count = 0
end

function rateWatchdog.pushRing(ring, t, rate)
    local cap = ring.cap or rateWatchdog.ringCap
    if ring.count < cap then
        local tail = ((ring.head - 1 + ring.count) % cap) + 1
        ring.buf[tail] = { t = t, rate = rate }
        ring.count = ring.count + 1
    else
        ring.buf[ring.head] = { t = t, rate = rate }
        ring.head = (ring.head % cap) + 1
    end
end

function rateWatchdog.pruneAndPeakRing(ring, now, maxAgeSec)
    local cap = ring.cap or rateWatchdog.ringCap
    local buf = ring.buf
    while ring.count > 0 do
        local headEntry = buf[ring.head]
        if headEntry and (now - headEntry.t) <= maxAgeSec then
            break
        end
        buf[ring.head] = nil
        ring.head = (ring.head % cap) + 1
        ring.count = ring.count - 1
    end
    local peak = 0
    for i = 0, ring.count - 1 do
        local idx = ((ring.head - 1 + i) % cap) + 1
        local entry = buf[idx]
        if entry and entry.rate > peak then
            peak = entry.rate
        end
    end
    return peak
end

-- --- Helpers ---
local function ensureDirs()
    if type(makefolder) == "function" then
        pcall(makefolder, HUB_DIR)
        pcall(makefolder, DIAG_DIR)
    end
end

local function computeFps()
    if frameCount == 0 then
        return 0
    end
    local sum = 0
    for i = 1, frameCount do
        sum = sum + (frameTimes[i] or 0)
    end
    if sum <= 0 then
        return 0
    end
    return math.floor((frameCount / sum) + 0.5)
end

local function getRamMB()
    local ok, mem = pcall(function()
        return Stats:GetTotalMemoryUsageMb()
    end)
    if ok and type(mem) == "number" then
        return math.floor(mem * 10) / 10
    end
    return 0
end

-- --- Public API ---
function Watcher.init()
    if renderConn then
        return
    end
    renderConn = RunService.RenderStepped:Connect(function(dt)
        frameIdx = (frameIdx % FPS_SLOTS) + 1
        frameTimes[frameIdx] = dt
        if frameCount < FPS_SLOTS then
            frameCount = frameCount + 1
        end
    end)
end

function Watcher.recordTiming(bucket, elapsedSec)
    local b = buckets[bucket]
    if not b then
        b = { count = 0, totalMs = 0, maxMs = 0 }
        buckets[bucket] = b
    end
    local ms = (tonumber(elapsedSec) or 0) * 1000
    b.count = b.count + 1
    b.totalMs = b.totalMs + ms
    if ms > b.maxMs then
        b.maxMs = ms
    end
end

function Watcher.recordRuntimeError(bucket, err)
    local key = tostring(bucket or "unknown")
    local msg = string.sub(tostring(err or "unknown"), 1, 180)
    local prev = (runtimeErrors[key] and runtimeErrors[key].count) or 0
    runtimeErrors[key] = {
        count = prev + 1,
        lastError = msg,
        lastAt = os.date("%H:%M:%S"),
    }
    local now = os.clock()
    if (now - (runtimeErrorLastLogAt[key] or 0)) >= 10 then
        runtimeErrorLastLogAt[key] = now
        Watcher.recordAction("RUNTIME_ERR", key .. ": " .. msg)
    end
end

function Watcher.recordAction(tag, detail)
    local tagStr = tostring(tag or "SYS")
    local msg = string.sub(tostring(detail or ""), 1, 160)
    local entry = {
        t = os.date("%H:%M:%S"),
        tag = tagStr,
        detail = msg,
    }
    table.insert(recentActions, entry)
    if #recentActions > MAX_ACTIONS then
        table.remove(recentActions, 1)
    end
    if tagStr ~= "KILL" then
        table.insert(highSignalActions, entry)
        if #highSignalActions > MAX_HIGH_SIGNAL then
            table.remove(highSignalActions, 1)
        end
    end
end

function Watcher.getRecentActions(limit)
    local out = {}
    local total = #recentActions
    local maxCount = tonumber(limit)
    local startIdx = (maxCount and maxCount > 0) and math.max(1, total - maxCount + 1) or 1
    for i = startIdx, total do
        local e = recentActions[i]
        if type(e) == "table" then
            table.insert(out, {
                t = e.t,
                tag = e.tag,
                detail = e.detail,
            })
        end
    end
    return out
end

function Watcher.getHighSignalActions(limit)
    local maxCount = tonumber(limit) or 6
    local out = {}
    local total = #highSignalActions
    if total == 0 or maxCount <= 0 then
        return out
    end
    local startIdx = math.max(1, total - maxCount + 1)
    for i = total, startIdx, -1 do
        local e = highSignalActions[i]
        if type(e) == "table" then
            table.insert(out, {
                t = tostring(e.t or ""),
                tag = tostring(e.tag or "SYS"),
                detail = tostring(e.detail or ""),
            })
        end
    end
    return out
end

function Watcher.getHighSignalActionsText(limit)
    local maxLines = tonumber(limit) or 6
    local lines = {}
    local kills = tonumber(State.mobKills) or 0
    if kills > 0 then
        local elapsedSec = math.max(1, os.clock() - (State.startedAt or os.clock()))
        local killRateHr = (kills / elapsedSec) * 3600
        table.insert(lines, string.format(
            "Combat Kills: %s (%s/hr) | Non-kill events below",
            State.formatNumber(kills),
            State.formatNumber(killRateHr)
        ))
    end
    local total = #highSignalActions
    if total == 0 then
        if #lines == 0 then
            return "No high-signal events recorded yet."
        end
        table.insert(lines, "No non-kill events recorded yet.")
        return table.concat(lines, "\n")
    end
    local startIdx = math.max(1, total - maxLines + 1)
    for i = total, startIdx, -1 do
        local entry = highSignalActions[i]
        table.insert(lines, string.format("[%s] [%s] %s", tostring(entry.t), tostring(entry.tag), tostring(entry.detail)))
    end
    return table.concat(lines, "\n")
end

function Watcher.recordCombatEvent(kind, detail)
    local kindStr = tostring(kind or "EVENT")
    if kindStr == "UI_DODGE" and type(detail) == "table" and detail.reason then
        deathForensicsState.lastDodgeReason = tostring(detail.reason)
    end
    local entry = {
        t = os.clock(),
        clockStr = os.date("%H:%M:%S"),
        kind = kindStr,
        detail = detail,
    }
    table.insert(deathForensicsState.events, entry)
    if #deathForensicsState.events > deathForensicsState.maxEvents then
        table.remove(deathForensicsState.events, 1)
    end
end

function Watcher.captureDeathReport(extra)
    local now = os.clock()
    local playersSvc = nil
    pcall(function()
        playersSvc = game:GetService("Players")
    end)
    local localPlr = playersSvc and playersSvc.LocalPlayer or nil
    local hrp = State.getHRP()
    local char = State.getCharacter()
    local posTbl = nil
    if hrp and hrp.Parent then
        local p = hrp.Position
        posTbl = {
            x = math.floor(p.X * 10) / 10,
            y = math.floor(p.Y * 10) / 10,
            z = math.floor(p.Z * 10) / 10,
        }
    end
    local hasShield = char ~= nil and char:FindFirstChild("SafeZoneShield") ~= nil
    local inSafeZone = hasShield
    local okMov, mov = pcall(require, "movement")
    if okMov and type(mov) == "table" and type(mov.isInSafeZone) == "function" then
        local okSz, szVal = pcall(mov.isInSafeZone)
        if okSz then
            inSafeZone = szVal == true
        end
    end
    local lastDodge = deathForensicsState.lastDodgeReason
    local okDs, ds = pcall(require, "services/dodge_service")
    if okDs and type(ds) == "table" and type(ds.getStats) == "function" then
        local okStats, st = pcall(ds.getStats)
        if okStats and type(st) == "table" and type(st.lastReason) == "string" and #st.lastReason > 0 then
            lastDodge = st.lastReason
        end
    end
    local nearestPlayers = {}
    if playersSvc and hrp and hrp.Parent then
        local myPos = hrp.Position
        for _, plr in ipairs(playersSvc:GetPlayers()) do
            if plr ~= localPlr and plr.Character then
                local pHrp = plr.Character:FindFirstChild("HumanoidRootPart")
                if pHrp then
                    local d = (pHrp.Position - myPos).Magnitude
                    if d <= 650 then
                        local pInSafe = plr.Character:FindFirstChild("SafeZoneShield") ~= nil
                            or plr.Character:FindFirstChildOfClass("ForceField") ~= nil
                        table.insert(nearestPlayers, {
                            name = plr.Name,
                            dist = math.floor(d * 10) / 10,
                            rep = State.getPlayerReputation(plr),
                            maxHp = State.getPlayerRealMaxHp(plr),
                            inSafe = pInSafe,
                        })
                    end
                end
            end
        end
        table.sort(nearestPlayers, function(a, b)
            return a.dist < b.dist
        end)
    end
    local recentEvents = {}
    for _, ev in ipairs(deathForensicsState.events) do
        local age = now - (tonumber(ev.t) or 0)
        if age <= 8.0 then
            table.insert(recentEvents, {
                agoSec = math.floor(age * 100) / 100,
                time = ev.clockStr,
                kind = ev.kind,
                detail = ev.detail,
            })
        end
    end
    local report = {
        timestamp = os.date("%Y-%m-%d %H:%M:%S"),
        doing = (type(extra) == "table" and extra.doing) or tostring(State.doing or ""),
        currentZone = (type(extra) == "table" and extra.currentZone) or tostring(State.currentZone or ""),
        pos = posTbl,
        inSafeZone = inSafeZone,
        hasSafeZoneShield = hasShield,
        hpPct = (type(extra) == "table" and extra.hpPct) or State.getHpPercent(),
        lastDodgeReason = lastDodge,
        nearestPlayers = nearestPlayers,
        recentEvents = recentEvents,
        recentDefeats = KillLogService.getRecentDefeats(5),
    }
    deathForensicsState.lastReport = report
    if type(writefile) == "function" then
        ensureDirs()
        local okEnc, json = pcall(function()
            return HttpService:JSONEncode(report)
        end)
        if okEnc and type(json) == "string" then
            pcall(writefile, DEATH_REPORT_PATH, json)
        end
    end
    return report
end

function Watcher.setPerfMetaProvider(fn)
    perfMetaProvider = fn
end

function Watcher.setRecoveryHandlers(handlers)
    recoveryHandlers = type(handlers) == "table" and handlers or nil
end

function Watcher.getPerfSnapshot()
    local bucketSummary = {}
    for k, b in pairs(buckets) do
        bucketSummary[k] = {
            count = b.count,
            avgMs = b.count > 0 and (math.floor((b.totalMs / b.count) * 100) / 100) or 0,
            maxMs = math.floor(b.maxMs * 100) / 100,
        }
    end
    local okInst, instCount = pcall(function()
        return #Workspace:GetChildren()
    end)
    return {
        fps = computeFps(),
        ramMB = getRamMB(),
        workspaceChildren = okInst and instCount or 0,
        buckets = bucketSummary,
    }
end

function Watcher.getRateHealth()
    return {
        status = rateWatchdog.status,
        stat = rateWatchdog.stat,
        currentRatePerSec = rateWatchdog.currentRatePerSec,
        peakRatePerSec = rateWatchdog.peakRatePerSec,
        ratioPct = rateWatchdog.ratioPct,
        stalledSec = rateWatchdog.stalledSec,
        reason = rateWatchdog.reason,
        dualKills = {
            currentRatePerSec = rateWatchdog.dualKills.currentRatePerSec,
            peakRatePerSec = rateWatchdog.dualKills.peakRatePerSec,
            ratioPct = rateWatchdog.dualKills.ratioPct,
            stalledSec = rateWatchdog.dualKills.stalledSec,
        },
    }
end

function Watcher.getRuntimeErrorTotal()
    local total = 0
    local buckets = 0
    for _, entry in pairs(runtimeErrors) do
        buckets = buckets + 1
        total = total + (tonumber(type(entry) == "table" and entry.count) or 0)
    end
    return total, buckets
end

local milestoneState = {
    initialized = false,
    lastActiveMode = nil,
    lastQuestNo = nil,
    lastRankName = nil,
    lastFastSkillSpeed = nil,
    lastMulti = {},
    lastBaseMulti = {},
}

function milestoneState.readMulti(code)
    if type(State.getMultiplierBreakdown) == "function" then
        local bd = State.getMultiplierBreakdown(code)
        if type(bd) == "table" then
            return tonumber(bd.base) or 0, tonumber(bd.effectiveMulti) or 0
        end
    end
    local eff = tonumber(State.getMultiplier(code)) or 0
    return 0, eff
end

local function isValidRankName(name)
    if type(name) ~= "string" then
        return false
    end
    return name ~= "" and name ~= "Unknown" and name ~= "Offline" and name ~= "Loading"
end

local function notifyMilestone(_title, detail)
    Watcher.recordAction("MILESTONE", detail)
end

local function stepMilestones()
    local curMode = tostring(State.activeMode or "")
    local curQuest = tonumber(State.getStat("MainQuestNo")) or 0
    local curRank = tostring(State.getRankName() or "")
    local stats = { "FS", "BT", "PP", "MS", "JF" }

    if not milestoneState.initialized then
        milestoneState.initialized = true
        if curMode ~= "" and curMode ~= "Idle" then
            milestoneState.lastActiveMode = curMode
        end
        milestoneState.lastQuestNo = curQuest
        if isValidRankName(curRank) then
            milestoneState.lastRankName = curRank
        end
        if State.isSaveLoaded() == true then
            milestoneState.lastFastSkillSpeed = State.hasFastSkillSpeed() == true
        end
        for _, code in ipairs(stats) do
            local curBase, curEff = milestoneState.readMulti(code)
            milestoneState.lastBaseMulti[code] = curBase
            milestoneState.lastMulti[code] = curEff
        end
        return
    end

    if curMode ~= "" and curMode ~= "Idle" then
        if milestoneState.lastActiveMode ~= nil and milestoneState.lastActiveMode ~= curMode then
            Watcher.recordAction(
                "MILESTONE",
                string.format("Mode Switch: %s -> %s", tostring(milestoneState.lastActiveMode), tostring(curMode))
            )
        end
        milestoneState.lastActiveMode = curMode
    end

    if milestoneState.lastQuestNo ~= nil and curQuest > milestoneState.lastQuestNo then
        notifyMilestone(
            "SPTS Quest Milestone",
            string.format("Main Quest #%d -> #%d", milestoneState.lastQuestNo, curQuest)
        )
    end
    milestoneState.lastQuestNo = curQuest

    if isValidRankName(curRank) then
        local prevRank = milestoneState.lastRankName
        if isValidRankName(prevRank) and prevRank ~= curRank then
            notifyMilestone(
                "SPTS Rank Graduation",
                string.format("Rank Graduation: %s -> %s", prevRank, curRank)
            )
            State.resetRollingSamples()
            local okRs, repSvc = pcall(require, "services/rep_service")
            if okRs and type(repSvc) == "table" and type(repSvc.notifyRankChanged) == "function" then
                pcall(repSvc.notifyRankChanged)
            end
            task.spawn(Watcher.dumpNow)
        end
        milestoneState.lastRankName = curRank
    end

    if State.isSaveLoaded() == true then
        local curFast = State.hasFastSkillSpeed() == true
        if milestoneState.lastFastSkillSpeed == false and curFast == true then
            notifyMilestone(
                "SPTS x2SkillSpeed Unlocked",
                "x2SkillSpeed UNLOCKED: recalibrated Combat Blitz & Watchdog (640/m)"
            )
            State.resetRollingSamples()
            rateWatchdog.resetRing(rateWatchdog.peakRing)
            rateWatchdog.peakRatePerSec = 0
            rateWatchdog.degradedSinceAt = 0
            rateWatchdog.stalledSec = 0
            local okCs, combatSvc = pcall(require, "services/combat_service")
            if okCs and type(combatSvc) == "table" and type(combatSvc.resetBlitzYield) == "function" then
                pcall(combatSvc.resetBlitzYield)
            end
            task.spawn(Watcher.dumpNow)
        end
        milestoneState.lastFastSkillSpeed = curFast
    end

    for _, code in ipairs(stats) do
        local curBase, curEff = milestoneState.readMulti(code)
        local prevBase = milestoneState.lastBaseMulti[code] or 0
        local prevEff = milestoneState.lastMulti[code]
        local baseGrew = (prevBase > 0 and curBase > prevBase)
        local effGrewOnePct = (prevEff ~= nil and prevEff > 0 and curEff >= prevEff * 1.01)
        if baseGrew or effGrewOnePct then
            State.resetRollingSamples()
            if code == rateWatchdog.stat then
                rateWatchdog.peakRatePerSec = 0
                rateWatchdog.resetRing(rateWatchdog.peakRing)
                rateWatchdog.degradedSinceAt = 0
                rateWatchdog.stalledSec = 0
            end
            notifyMilestone(
                "SPTS Multiplier Upgrade",
                string.format("%s Multiplier: x%s -> x%s", code, State.formatNumber(prevEff or 0), State.formatNumber(curEff))
            )
            milestoneState.lastBaseMulti[code] = curBase
            milestoneState.lastMulti[code] = curEff
        else
            if curBase > 0 and prevBase <= 0 then
                milestoneState.lastBaseMulti[code] = curBase
            end
            if prevEff == nil or prevEff <= 0 then
                milestoneState.lastMulti[code] = curEff
            end
        end
    end
end

function Watcher.stepRateWatchdog()
    stepMilestones()
    local now = os.clock()
    local trEnabled = Config.get("tr_enabled") == true
    local pureCombat = (not trEnabled) and (Config.get("cb_enabled") == true or Config.get("cb_hunt_index_enabled") == true)
    if ((not trEnabled) and (not pureCombat)) or State.paused == true then
        rateWatchdog.degradedSinceAt = 0
        rateWatchdog.stalledSec = 0
        rateWatchdog.statStableSinceAt = now
        rateWatchdog.status = "OK"
        rateWatchdog.reason = State.paused == true and "Paused" or "Training Off"
        return
    end

    local monitorKills = pureCombat or (trEnabled and State.activeMode == "Combat" and State.isDumbbellMobSync ~= true)
    local nonTrainReason = nil
    if State.isEvading == true then
        nonTrainReason = "Paused (Evading)"
    elseif State.isCombatRetreating == true then
        nonTrainReason = "Paused (Combat Retreat)"
    elseif State.isQuestTalking == true then
        nonTrainReason = "Paused (Quest Dialogue)"
    elseif State.isRollingPack == true then
        nonTrainReason = "Paused (Rolling Pack)"
    elseif State.isDead == true then
        nonTrainReason = "Paused (Dead)"
    elseif State.isProxDodgeActive == true then
        nonTrainReason = "Paused (Prox Dodge Hold)"
    elseif State.isHopShieldActive == true then
        nonTrainReason = "Paused (Hop Shield)"
    elseif State.isBtRetreating == true then
        nonTrainReason = "Paused (BT Retreat)"
    end
    if nonTrainReason then
        rateWatchdog.degradedSinceAt = 0
        rateWatchdog.stalledSec = 0
        rateWatchdog.statStableSinceAt = now
        rateWatchdog.status = "OK"
        rateWatchdog.reason = nonTrainReason
        return
    end

    local activeStat = monitorKills and "Kills" or (State.activeTrainStat or Config.get("tr_stat") or "FS")
    local sessStart = tonumber(State.startedAt) or now
    if activeStat ~= rateWatchdog.stat or sessStart ~= rateWatchdog.sessionStartedAt then
        rateWatchdog.stat = activeStat
        rateWatchdog.sessionStartedAt = sessStart
        rateWatchdog.btStepLabel = (activeStat == "BT") and tostring(State.activeBtStepLabel or "None") or ""
        rateWatchdog.peakRatePerSec = 0
        rateWatchdog.resetRing(rateWatchdog.peakRing)
        rateWatchdog.lastSampleAt = 0
        rateWatchdog.degradedSinceAt = 0
        rateWatchdog.softHealAttemptedAt = 0
        rateWatchdog.stalledSec = 0
        rateWatchdog.statStableSinceAt = now
        rateWatchdog.lastCadenceZone = tostring(State.currentZone or "")
        rateWatchdog.lastCadenceGive = 0
        rateWatchdog.status = "OK"
        rateWatchdog.currentRatePerSec = 0
        rateWatchdog.ratioPct = 100
        rateWatchdog.reason = "Warming up"
        return
    end
    if activeStat == "BT" then
        local curBtStep = tostring(State.activeBtStepLabel or "None")
        if rateWatchdog.btStepLabel ~= "" and curBtStep ~= rateWatchdog.btStepLabel then
            rateWatchdog.btStepLabel = curBtStep
            rateWatchdog.peakRatePerSec = 0
            rateWatchdog.resetRing(rateWatchdog.peakRing)
            rateWatchdog.lastSampleAt = 0
            rateWatchdog.degradedSinceAt = 0
            rateWatchdog.stalledSec = 0
            rateWatchdog.statStableSinceAt = now
        elseif rateWatchdog.btStepLabel == "" then
            rateWatchdog.btStepLabel = curBtStep
        end
    else
        rateWatchdog.btStepLabel = ""
    end
    if activeStat == "FS" or activeStat == "BT" or activeStat == "PP" then
        if (rateWatchdog.statStableSinceAt or 0) <= 0 then
            rateWatchdog.statStableSinceAt = now
        end
        local curZoneStr = tostring(State.currentZone or "")
        if curZoneStr ~= rateWatchdog.lastCadenceZone then
            rateWatchdog.lastCadenceZone = curZoneStr
            rateWatchdog.statStableSinceAt = now
        end
        if type(Registry.computeTheoreticalBaseRate) == "function" then
            local _, curGive = Registry.computeTheoreticalBaseRate(activeStat)
            if curGive and curGive > 0 and rateWatchdog.lastCadenceGive > 0 and curGive ~= rateWatchdog.lastCadenceGive then
                rateWatchdog.statStableSinceAt = now
            end
            rateWatchdog.lastCadenceGive = curGive or 0
        end
    end

    local curRate = tonumber(State.getRollingRatePerSec(activeStat, true)) or 0
    if curRate ~= curRate or curRate == math.huge or curRate < 0 then
        curRate = 0
    end

    if (now - rateWatchdog.lastSampleAt) >= 1.0 then
        rateWatchdog.lastSampleAt = now
        rateWatchdog.pushRing(rateWatchdog.peakRing, now, curRate)
    end
    local peakRate = rateWatchdog.pruneAndPeakRing(rateWatchdog.peakRing, now, 600)
    if curRate > peakRate then
        peakRate = curRate
    end

    rateWatchdog.currentRatePerSec = curRate
    rateWatchdog.peakRatePerSec = peakRate
    local ratioPct = (peakRate > 0) and ((curRate / peakRate) * 100) or (curRate > 0 and 100 or 0)
    rateWatchdog.ratioPct = math.floor(ratioPct * 10) / 10

    local monitorDualKills = (State.isDumbbellMobSync == true)
    local dropThresholdPct = tonumber(Config.get("wh_stall_drop_pct")) or 60
    local minStallSec = tonumber(Config.get("wh_stall_min_sec")) or 300

    local ds = rateWatchdog.dualShards
    local shardsHealthy = false
    if State.isDumbbellMobSync == true or State.activeMode == "Combat" then
        local curShardRate = tonumber(State.getRollingRatePerSec("Shards", true)) or 0
        if curShardRate ~= curShardRate or curShardRate == math.huge or curShardRate < 0 then
            curShardRate = 0
        end
        if (now - ds.lastSampleAt) >= 1.0 then
            ds.lastSampleAt = now
            rateWatchdog.pushRing(ds.peakRing, now, curShardRate)
        end
        local sPeak = rateWatchdog.pruneAndPeakRing(ds.peakRing, now, 600)
        if curShardRate > sPeak then
            sPeak = curShardRate
        end
        ds.currentRatePerSec = curShardRate
        ds.peakRatePerSec = sPeak
        local sRatio = (sPeak > 0) and ((curShardRate / sPeak) * 100) or (curShardRate > 0 and 100 or 0)
        ds.ratioPct = math.floor(sRatio * 10) / 10
        shardsHealthy = (sPeak > 0 and curShardRate > 0 and ds.ratioPct >= 65)
    else
        ds.peakRatePerSec = 0
        rateWatchdog.resetRing(ds.peakRing)
        ds.lastSampleAt = 0
        ds.currentRatePerSec = 0
        ds.ratioPct = 100
    end

    local zeroAfterWarmup = (curRate == 0) and ((now - sessStart) >= 45 or peakRate > 0)
    local rateDropped = (peakRate > 0) and (ratioPct < dropThresholdPct)
    local killsShiftedHealthy = false
    if activeStat == "Kills" and shardsHealthy and (zeroAfterWarmup or rateDropped) then
        zeroAfterWarmup = false
        rateDropped = false
        killsShiftedHealthy = true
    end

    local dk = rateWatchdog.dualKills
    local dualStalled = false
    local dualDegraded = false
    local dualReason = nil
    if monitorDualKills then
        local curKillRate = tonumber(State.getRollingRatePerSec("Kills", true)) or 0
        if curKillRate ~= curKillRate or curKillRate == math.huge or curKillRate < 0 then
            curKillRate = 0
        end
        if (now - dk.lastSampleAt) >= 1.0 then
            dk.lastSampleAt = now
            rateWatchdog.pushRing(dk.peakRing, now, curKillRate)
        end
        local kPeak = rateWatchdog.pruneAndPeakRing(dk.peakRing, now, 600)
        if curKillRate > kPeak then
            kPeak = curKillRate
        end
        dk.currentRatePerSec = curKillRate
        dk.peakRatePerSec = kPeak
        local kRatio = (kPeak > 0) and ((curKillRate / kPeak) * 100) or (curKillRate > 0 and 100 or 0)
        dk.ratioPct = math.floor(kRatio * 10) / 10
        local kZero = (curKillRate == 0) and ((now - sessStart) >= 45 or kPeak > 0)
        local kDrop = (kPeak > 0) and (dk.ratioPct < dropThresholdPct)
        if kZero or kDrop then
            if shardsHealthy then
                dk.degradedSinceAt = 0
                dk.stalledSec = 0
                killsShiftedHealthy = true
            else
                if dk.degradedSinceAt == 0 then
                    dk.degradedSinceAt = now
                end
                dk.stalledSec = math.floor(now - dk.degradedSinceAt)
                if dk.stalledSec >= minStallSec then
                    dualStalled = (curKillRate <= 0)
                    dualDegraded = not dualStalled
                    dualReason = string.format("Kills rate %.1f%% of 10m peak for %ds", dk.ratioPct, dk.stalledSec)
                end
            end
        else
            dk.degradedSinceAt = 0
            dk.stalledSec = 0
        end
    else
        dk.peakRatePerSec = 0
        rateWatchdog.resetRing(dk.peakRing)
        dk.lastSampleAt = 0
        dk.degradedSinceAt = 0
        dk.currentRatePerSec = 0
        dk.ratioPct = 100
        dk.stalledSec = 0
    end

    if zeroAfterWarmup or rateDropped or dualStalled or dualDegraded or dk.degradedSinceAt > 0 then
        if zeroAfterWarmup or rateDropped then
            if rateWatchdog.degradedSinceAt == 0 then
                rateWatchdog.degradedSinceAt = now
            end
            rateWatchdog.stalledSec = math.floor(now - rateWatchdog.degradedSinceAt)
        else
            rateWatchdog.degradedSinceAt = 0
            rateWatchdog.stalledSec = dk.stalledSec
        end
        local primaryStallReady = (zeroAfterWarmup or rateDropped) and (rateWatchdog.stalledSec >= minStallSec)
        if primaryStallReady or dualStalled or dualDegraded then
            local primaryStatus = primaryStallReady and ((curRate <= 0) and "STALLED" or "DEGRADED") or "OK"
            local dualStatus = dualStalled and "STALLED" or (dualDegraded and "DEGRADED" or "OK")
            if primaryStatus == "STALLED" or dualStatus == "STALLED" then
                rateWatchdog.status = "STALLED"
            else
                rateWatchdog.status = "DEGRADED"
            end
            local effectiveRatioPct = rateWatchdog.ratioPct
            if dualStalled or dualDegraded then
                if (not primaryStallReady) or dk.ratioPct < effectiveRatioPct then
                    effectiveRatioPct = dk.ratioPct
                end
            end
            if primaryStallReady and (dualStalled or dualDegraded) then
                rateWatchdog.reason = string.format("%s rate %.1f%% | %s", tostring(activeStat), rateWatchdog.ratioPct, tostring(dualReason))
            elseif dualStalled or dualDegraded then
                rateWatchdog.reason = tostring(dualReason)
            else
                rateWatchdog.reason = string.format("%s rate %.1f%% of 10m peak for %ds", tostring(activeStat), rateWatchdog.ratioPct, rateWatchdog.stalledSec)
            end
            if (now - rateWatchdog.lastAlertAt) >= 900 then
                rateWatchdog.lastAlertAt = now
                local logCur = curRate
                local logPeak = peakRate
                if (dualStalled or dualDegraded) and not primaryStallReady then
                    logCur = dk.currentRatePerSec
                    logPeak = dk.peakRatePerSec
                end
                Watcher.recordAction(
                    "WATCHDOG",
                    string.format("%s: %s (cur=%s/s, peak=%s/s)", rateWatchdog.status, rateWatchdog.reason, State.formatNumber(logCur), State.formatNumber(logPeak))
                )
            end
            local severeDegraded = (rateWatchdog.status == "DEGRADED" and effectiveRatioPct < 15)
            if Config.get("wh_auto_recover") == true
                and (rateWatchdog.status == "STALLED" or severeDegraded)
                and now >= (rateWatchdog.hopRecoveryGraceUntil or 0)
            then
                if rateWatchdog.softHealAttemptedAt == 0 or (now - rateWatchdog.softHealAttemptedAt) >= 300 then
                    rateWatchdog.softHealAttemptedAt = now
                    Watcher.recordAction("WATCHDOG", "Stage-1 Soft-Heal triggered for " .. tostring(activeStat))
                    if recoveryHandlers and type(recoveryHandlers.onSoftHeal) == "function" then
                        task.spawn(recoveryHandlers.onSoftHeal)
                    end
                elseif rateWatchdog.softHealAttemptedAt > 0
                    and (now - rateWatchdog.softHealAttemptedAt) >= 180
                    and (rateWatchdog.lastHopRecoveryAt == 0 or (now - rateWatchdog.lastHopRecoveryAt) >= 900)
                then
                    if State.isDeltaKeyLocked() == true then
                        if (now - (rateWatchdog.lastKeyLockLogAt or 0)) >= 60 then
                            rateWatchdog.lastKeyLockLogAt = now
                            Watcher.recordAction("KEYLOCK", "Skipped Stage-2 Watchdog hop (Delta Key-Lock active)")
                        end
                    else
                        rateWatchdog.lastHopRecoveryAt = now
                        rateWatchdog.softHealAttemptedAt = now
                        rateWatchdog.hopRecoveryGraceUntil = now + 60
                        Watcher.recordAction("WATCHDOG", "Stage-2 Server Hop escalation (stall persisted 180s)")
                        if recoveryHandlers and type(recoveryHandlers.onServerHop) == "function" then
                            task.spawn(recoveryHandlers.onServerHop, "Watchdog Stall Escalation")
                        end
                    end
                end
            end
        else
            rateWatchdog.status = "OK"
            if (not (zeroAfterWarmup or rateDropped)) and dk.degradedSinceAt > 0 then
                rateWatchdog.reason = string.format("Monitoring Kills drop (%.1f%% for %ds/%ds)", dk.ratioPct, dk.stalledSec, minStallSec)
            else
                rateWatchdog.reason = string.format("Monitoring drop (%.1f%% for %ds/%ds)", rateWatchdog.ratioPct, rateWatchdog.stalledSec, minStallSec)
            end
        end
    else
        rateWatchdog.degradedSinceAt = 0
        rateWatchdog.softHealAttemptedAt = 0
        rateWatchdog.stalledSec = 0
        rateWatchdog.status = "OK"
        rateWatchdog.reason = killsShiftedHealthy and "Kills shifted (Shards healthy)" or "Healthy"
    end

    if rateWatchdog.status == "OK"
        and (activeStat == "FS" or activeStat == "BT" or activeStat == "PP")
        and curRate > 0
        and State.isBtRetreating ~= true
        and State.isEvading ~= true
        and State.isDead ~= true
        and State.isCombatRetreating ~= true
        and (activeStat == "FS" or State.isCombatEngaged ~= true)
        and (now - (rateWatchdog.statStableSinceAt or now)) >= 35.0
        and (now - (rateWatchdog.lastCadenceSampleAt or 0)) >= 30.0
        and type(Registry.recordEmpiricalCadence) == "function"
    then
        local btModeClean = true
        if activeStat == "BT" then
            btModeClean = false
            local okTs, ts = pcall(require, "services/train_service")
            if okTs and type(ts) == "table" and type(ts.getBtLadderTelemetry) == "function" then
                local okLad, lad = pcall(ts.getBtLadderTelemetry)
                if okLad and type(lad) == "table" then
                    local st = tostring(lad.overclockState or "")
                    if st == "DIRECT" or st == "SAFE" then
                        btModeClean = true
                    end
                end
            end
        end
        if btModeClean then
            rateWatchdog.lastCadenceSampleAt = now
            pcall(Registry.recordEmpiricalCadence, activeStat, curRate)
        end
    end
end

local function computeEfficiencyTelemetry()
    local stat = State.activeTrainStat
    if stat == "FS" or stat == "BT" or stat == "PP" then
        local actual = tonumber(State.getRollingRatePerSec(stat, true)) or 0
        local theo = 0
        if type(Registry.estimateStatRatePerSec) == "function" then
            local rawTheo = Registry.estimateStatRatePerSec(stat, { useColdEstimate = true })
            theo = tonumber(rawTheo) or 0
        end
        local cadVal = nil
        local isCalibrated = false
        if type(Registry.getEmpiricalCadence) == "function" then
            local rawCad, rawCal = Registry.getEmpiricalCadence(stat)
            local numCad = tonumber(rawCad)
            if numCad and numCad == numCad then
                cadVal = math.floor(numCad * 1000 + 0.5) / 1000
            end
            isCalibrated = rawCal == true
        end
        local ratio = (theo > 0) and math.min(200, math.floor((actual / theo) * 1000 + 0.5) / 10) or nil
        return {
            stat = stat,
            actualRatePerSec = actual,
            theoreticalRatePerSec = theo,
            ratioPct = ratio,
            cadence = cadVal,
            calibrated = isCalibrated,
        }
    end
    return nil
end

function Watcher.dumpNow()
    if type(writefile) ~= "function" then
        return false, "writefile unavailable"
    end
    ensureDirs()
    local data = State.getClientData()
    local nextQuestSummary = "N/A"
    local curMqNo = State.getStat("MainQuestNo")
    local qInfo = Registry.getQuestInfo()
    local nextNo = curMqNo + 1
    local nextQ = type(qInfo) == "table" and (qInfo[nextNo] or qInfo[tostring(nextNo)]) or nil
    local qStatus = (type(Registry.getQuestDataStatus) == "function") and Registry.getQuestDataStatus() or nil
    if type(nextQ) == "table" and type(Registry.parseMainQuestReqs) == "function" then
        local reqs = Registry.parseMainQuestReqs(nextQ)
        local parts = {}
        for _, r in ipairs(reqs) do
            table.insert(parts, string.format("%s %s/%s", tostring(r.statCode or r.key), State.formatNumber(r.current), State.formatNumber(r.req)))
        end
        nextQuestSummary = string.format("#%d: %s", nextNo, #parts > 0 and table.concat(parts, ", ") or "None")
    elseif type(qStatus) == "table" and qStatus.questInfoLoaded ~= true then
        nextQuestSummary = "Quest_INFO Loading"
    elseif type(qInfo) == "table" and next(qInfo) ~= nil then
        nextQuestSummary = string.format("All Main Quests Complete (#%d)", curMqNo)
    else
        nextQuestSummary = "Quest_INFO Loading"
    end

    local elapsedMin = math.max(1 / 60, (os.clock() - (State.startedAt or os.clock())) / 60)
    local remotesPerMin = math.floor(((State.remoteCount or 0) / elapsedMin) * 10) / 10
    local btRetreat = nil
    local btLadder = nil
    local serverYieldMemory = nil
    local aliveInsurance = nil
    local nemesisGuard = nil
    local msJfPacing = nil
    local okTs, ts = pcall(require, "services/train_service")
    if okTs and type(ts) == "table" then
        if type(ts.getBtRetreatState) == "function" then
            local okSt, st = pcall(ts.getBtRetreatState)
            if okSt then
                btRetreat = st
            end
        end
        if type(ts.getBtLadderTelemetry) == "function" then
            local okLad, lad = pcall(ts.getBtLadderTelemetry)
            if okLad then
                btLadder = lad
            end
        end
        if type(ts.getServerYieldMemorySummary) == "function" then
            local okYm, ymRes = pcall(ts.getServerYieldMemorySummary)
            if okYm then
                serverYieldMemory = ymRes
            end
        end
        if type(ts.getAliveInsuranceStatus) == "function" then
            local okAi, aiRes = pcall(ts.getAliveInsuranceStatus)
            if okAi then
                aliveInsurance = aiRes
            end
        end
        if type(ts.getNemesisGuardStatus) == "function" then
            local okNg, ngRes = pcall(ts.getNemesisGuardStatus)
            if okNg then
                nemesisGuard = ngRes
            end
        end
        if type(ts.getConcurrentMsJfPacingInfo) == "function" then
            local okMp, mpRes = pcall(ts.getConcurrentMsJfPacingInfo)
            if okMp then
                msJfPacing = mpRes
            end
        end
    end
    local trainingEta = nil
    if okTs and type(ts) == "table" and type(ts.getActiveZonePushEta) == "function" then
        local okZp, zpRes = pcall(ts.getActiveZonePushEta)
        if okZp and type(zpRes) == "table" then
            trainingEta = zpRes
        end
    end
    local okQs, qs = pcall(require, "services/quest_service")
    local sprintStatus = nil
    if okQs and type(qs) == "table" and type(qs.getSprintStatus) == "function" then
        local okSp, spRes = pcall(qs.getSprintStatus)
        if okSp and type(spRes) == "table" then
            sprintStatus = spRes
        end
    end
    if trainingEta == nil and okQs and type(qs) == "table" and type(qs.getActiveTrainingEta) == "function" then
        local okEta, etaRes = pcall(qs.getActiveTrainingEta, State.activeTrainStat)
        if okEta then
            trainingEta = etaRes
        end
    end
    local presenceAura = nil
    local okGs, gs = pcall(require, "services/gear_service")
    if okGs and type(gs) == "table" and type(gs.getActivePresenceInfo) == "function" then
        local okPr, prRes = pcall(gs.getActivePresenceInfo)
        if okPr then
            presenceAura = prRes
        end
    end
    local tokenRoi = nil
    local okUs, us = pcall(require, "services/upgrade_service")
    if okUs and type(us) == "table" and type(us.getTokenRoiInfo) == "function" then
        local roiStat = ((State.activeTrainReason == "priority_daily" or State.activeTrainReason == "priority_weekly") and State.longTermTrainStat)
            or State.activeTrainStat
        local roiEta = trainingEta
        if roiStat ~= nil and (type(trainingEta) ~= "table" or tostring(trainingEta.stat) ~= tostring(roiStat)) then
            if okQs and type(qs) == "table" and type(qs.getActiveTrainingEta) == "function" then
                local okRoiEta, rEta = pcall(qs.getActiveTrainingEta, roiStat)
                roiEta = okRoiEta and rEta or nil
            else
                roiEta = nil
            end
        end
        local okRoi, roiRes = pcall(us.getTokenRoiInfo, roiStat, roiEta)
        if okRoi then
            tokenRoi = roiRes
        end
    end
    local blitzYield = nil
    local nextZoneReadiness = nil
    local combatPhase5 = nil
    local perfStats = nil
    local okCs, cs = pcall(require, "services/combat_service")
    if okCs and type(cs) == "table" then
        if type(cs.getBlitzYieldSummary) == "function" then
            local okBy, byRes = pcall(cs.getBlitzYieldSummary)
            if okBy then
                blitzYield = byRes
            end
        end
        if type(cs.getNextLockedZoneReadiness) == "function" then
            local okNz, nzRes = pcall(cs.getNextLockedZoneReadiness)
            if okNz then
                nextZoneReadiness = nzRes
            end
        end
        if type(cs.getSniperStats) == "function" then
            local okP5, p5Res = pcall(cs.getSniperStats)
            if okP5 then
                combatPhase5 = p5Res
            end
        end
    end
    local okPs, ps = pcall(require, "services/perf_service")
    if okPs and type(ps) == "table" and type(ps.getStats) == "function" then
        local okPerf, perfRes = pcall(ps.getStats)
        if okPerf then
            perfStats = perfRes
        end
    end

    local guardianAutopilot = nil
    if okTs and type(ts) == "table" and type(ts.getGuardianAutopilotStatus) == "function" then
        local okGa, gaRes = pcall(ts.getGuardianAutopilotStatus)
        if okGa then
            guardianAutopilot = gaRes
        end
    end

    local klSummary = KillLogService.getThreatSummary()
    local klDefeatStats = KillLogService.getDefeatLogStats()
    local klSquadOnline = KillLogService.getSquadOnlineSummary()
    local payload = {
        app = "SPTS",
        version = (okBi and type(BuildInfo) == "table" and BuildInfo.version) or "v10.0.0",
        commit = (okBi and type(BuildInfo) == "table" and BuildInfo.commit) or "dev",
        timestamp = os.date("%Y-%m-%d %H:%M:%S"),
        placeId = game.PlaceId,
        gameId = game.GameId,
        stats = State.getAllStats(),
        dataDesynced = State.isDataDesynced(),
        damageMult = State.getDamageMultiplier(),
        rankName = State.getRankName(),
        nextQuestSummary = nextQuestSummary,
        trainingEta = trainingEta,
        timeCoins = State.getTimeCoinInfo(),
        timeCoinOffers = (type(State.getTimeCoinOfferSummary) == "function") and State.getTimeCoinOfferSummary() or nil,
        guardianAutopilot = guardianAutopilot,
        rates = State.getSessionRates(),
        activeMode = State.activeMode,
        doing = State.doing,
        currentZone = State.currentZone,
        combatTarget = State.combatTarget,
        equippedWeight = data and data.EquippedWeight or nil,
        equippedDumbbell = data and (data.EquippedFSWeight or data.FSWeight) or nil,
        equippedChain = data and (data.EquippedBTWeight or data.BTWeight) or nil,
        mobKills = State.mobKills,
        counterKills = State.counterKills or 0,
        repKills = State.repKills or 0,
        deaths = State.deaths,
        griefDeaths = State.griefDeaths,
        proxDodgeCount = State.proxDodgeCount,
        uiDodgeCount = State.uiDodgeCount,
        mobDodgeCount = State.mobDodgeCount,
        hopCount = State.hopCount or 0,
        isDumbbellMobSync = State.isDumbbellMobSync == true,
        combatStance = tostring(State.combatStance or "Idle"),
        fastSkillSpeed = State.hasFastSkillSpeed(),
        combatRetreating = State.isCombatRetreating == true,
        evading = State.isEvading,
        hpPct = State.getHpPercent(),
        isDead = State.isDead == true,
        rejoinHookActive = State.rejoinHookActive == true,
        strictStealth = Config.get("surv_strict_stealth") == true,
        deltaKey = State.getDeltaKeyStatus(false),
        updateGuard = {
            paused = State.updateGuardPaused == true,
            placeVersion = tonumber(game.PlaceVersion) or 0,
            info = State.updateGuardInfo,
        },
        remoteCount = State.remoteCount,
        remotesPerMin = remotesPerMin,
        btRetreat = btRetreat,
        btLadder = btLadder,
        serverYieldMemory = serverYieldMemory,
        aliveInsurance = aliveInsurance,
        nemesisGuard = nemesisGuard,
        msJfPacing = msJfPacing,
        rateHealth = Watcher.getRateHealth(),
        presenceAura = presenceAura,
        tokenRoi = tokenRoi,
        blitzYield = blitzYield,
        nextZoneReadiness = nextZoneReadiness,
        combatPhase5 = combatPhase5,
        antiBan = State.getAntiBanTelemetry(),
        v138Live = {
            rankTokensPerMin = State.getRankTokenPerMin(),
            repBonus = State.getReputationBonusInfo(),
            guardian = State.getGuardianInfo(),
            powerSense = State.getPowerSenseInfo(),
            pendingTokenGift = State.getPendingTokenGift(),
        },
        perfStats = perfStats,
        killLogSummary = {
            available = KillLogService.isAvailable(),
            revengeCount = klSummary.revengeCount or 0,
            blackListCount = klSummary.blackListCount or 0,
            allyCount = klSummary.allyCount or 0,
            enemyCount = klSummary.enemyCount or 0,
            defeatLogCount = #KillLogService.getDefeatLogEntries(),
            savedBlackListCount = #KillLogService.getBlackListEntries(),
            playerDefeatCount = klDefeatStats.playerDefeatCount or 0,
            envDefeatCount = klDefeatStats.envDefeatCount or 0,
            afkDefeatCount = klDefeatStats.afkDefeatCount or 0,
            maxAliveLostMin = klDefeatStats.maxAliveLostMin or 0,
            worstCause = klDefeatStats.worstCause or "",
            squadOnlineCount = klSquadOnline.onlineCount or 0,
            dataStatus = klSummary.dataStatus or "",
            relStatus = klSummary.relStatus or "",
            recentDefeats = KillLogService.getRecentDefeats(5),
        },
        lastDeathReport = deathForensicsState.lastReport,
        trendHistory = Watcher.getTrendHistory(),
        discoveredCounts = Registry.getDiscoveredCounts(),
        perf = Watcher.getPerfSnapshot(),
        meta = (type(perfMetaProvider) == "function") and select(2, pcall(perfMetaProvider)) or nil,
        runtimeErrors = runtimeErrors,
        recentActions = recentActions,
        nextRank = (type(State.getNextRankProgress) == "function") and State.getNextRankProgress() or nil,
        sprintStatus = sprintStatus,
        sprintActive = (type(sprintStatus) == "table" and sprintStatus.active == true),
        heroOpp = (function()
            local okRs, rs = pcall(require, "services/rep_service")
            if okRs and type(rs) == "table" and type(rs.getHeroOppStatus) == "function" then
                local okHs, hs = pcall(rs.getHeroOppStatus)
                if okHs then
                    return hs
                end
            end
            return nil
        end)(),
        pvpHunter = (function()
            local okRs, rs = pcall(require, "services/rep_service")
            if okRs and type(rs) == "table" and type(rs.getPvpHunterStats) == "function" then
                local okPs, ps = pcall(rs.getPvpHunterStats)
                if okPs then
                    return ps
                end
            end
            return nil
        end)(),
        heroGrind = (function()
            local okRs, rs = pcall(require, "services/rep_service")
            if okRs and type(rs) == "table" and type(rs.getHeroGrindStats) == "function" then
                local okHg, hg = pcall(rs.getHeroGrindStats)
                if okHg then
                    return hg
                end
            end
            return nil
        end)(),
        heroRepBreakdown = (function()
            if type(State.getHeroRepBreakdown) == "function" then
                local okHb, hb = pcall(State.getHeroRepBreakdown)
                if okHb then
                    return hb
                end
            end
            return nil
        end)(),
        partialMulti = (function()
            if type(State.getMultiplierBreakdown) == "function" then
                local activeStat = tostring(State.activeTrainStat or Config.get("tr_stat") or "FS")
                local okPm, bd = pcall(State.getMultiplierBreakdown, activeStat)
                if okPm and type(bd) == "table" then
                    return {
                        stat = activeStat,
                        base = tonumber(bd.base) or 1,
                        nextMulti = tonumber(bd.nextMulti) or 0,
                        paid = tonumber(bd.paid) or 0,
                        cost = tonumber(bd.fullPrice) or 0,
                        paidPct = math.floor(((tonumber(bd.paidRatio) or 0) * 1000) + 0.5) / 10,
                        effectiveMulti = tonumber(bd.effectiveMulti) or (tonumber(bd.base) or 1),
                    }
                end
            end
            return nil
        end)(),
        efficiency = computeEfficiencyTelemetry(),
        empiricalCadence = (type(Registry.getEmpiricalCadenceSnapshot) == "function") and Registry.getEmpiricalCadenceSnapshot() or nil,
        brainDecision = (function()
            local okBs, bs = pcall(require, "services/brain_service")
            if okBs and type(bs) == "table" and type(bs.getDecisionSummary) == "function" then
                local okBd, bd = pcall(bs.getDecisionSummary)
                if okBd then
                    return bd
                end
            end
            return nil
        end)(),
    }
    local okEnc, json = pcall(function()
        return HttpService:JSONEncode(payload)
    end)
    if not okEnc or type(json) ~= "string" then
        return false, "JSONEncode failed"
    end
    local okWrite, err = pcall(writefile, DIAG_PATH, json)
    if okWrite then
        lastDumpAt = os.clock()
        return true, DIAG_PATH
    end
    return false, tostring(err)
end

local function sampleTrendHistory()
    local now = os.clock()
    if trendState.lastSampleAt > 0 and (now - trendState.lastSampleAt) < TREND_INTERVAL then
        return
    end
    trendState.lastSampleAt = now
    local elapsedMin = math.floor((math.max(0, now - (State.startedAt or now)) / 60) * 10) / 10
    local okWs, wsCount = pcall(function()
        return #Workspace:GetChildren()
    end)
    local effectsCount = 0
    local okEf, efCount = pcall(function()
        local fx = Workspace:FindFirstChild("Effects")
        return fx and #fx:GetChildren() or 0
    end)
    if okEf and type(efCount) == "number" then
        effectsCount = efCount
    end
    local stalePurged = 0
    local okPs, ps = pcall(require, "services/perf_service")
    if okPs and type(ps) == "table" and type(ps.getStats) == "function" then
        local okSt, st = pcall(ps.getStats)
        if okSt and type(st) == "table" then
            stalePurged = tonumber(st.staleEffectsPurged) or 0
        end
    end
    table.insert(trendState.entries, {
        tMin = elapsedMin,
        fps = computeFps(),
        ramMB = getRamMB(),
        workspaceChildren = okWs and wsCount or 0,
        effectsCount = effectsCount,
        staleEffectsPurged = stalePurged,
        kills = tonumber(State.mobKills) or 0,
        shards = tonumber(State.getStat("Shards")) or 0,
    })
    if #trendState.entries > MAX_TREND_ENTRIES then
        table.remove(trendState.entries, 1)
    end
end

function Watcher.getTrendHistory()
    local copy = {}
    for i, entry in ipairs(trendState.entries) do
        copy[i] = {
            tMin = entry.tMin,
            fps = entry.fps,
            ramMB = entry.ramMB,
            workspaceChildren = entry.workspaceChildren,
            effectsCount = entry.effectsCount,
            staleEffectsPurged = entry.staleEffectsPurged,
            kills = entry.kills,
            shards = entry.shards,
        }
    end
    return copy
end

local function writeJsonAtomic(path, tbl)
    if type(writefile) ~= "function" then
        return false, "writefile unavailable"
    end
    ensureDirs()
    local okEnc, json = pcall(function()
        return HttpService:JSONEncode(tbl)
    end)
    if not okEnc or type(json) ~= "string" then
        return false, "JSONEncode failed"
    end
    local tmpPath = path .. ".tmp"
    local okTmp = pcall(writefile, tmpPath, json)
    local okWrite, err = pcall(writefile, path, json)
    if okTmp and type(delfile) == "function" then
        pcall(delfile, tmpPath)
    end
    if okWrite then
        return true, path
    end
    return false, tostring(err)
end

local function loadGrowthLedgerOnce()
    if growthLedgerState.loaded then
        return
    end
    growthLedgerState.loaded = true
    growthLedgerState.entries = {}
    if type(isfile) ~= "function" or type(readfile) ~= "function" then
        return
    end
    local okEx, exists = pcall(isfile, GROWTH_LEDGER_PATH)
    if not okEx or not exists then
        return
    end
    local okRead, raw = pcall(readfile, GROWTH_LEDGER_PATH)
    if not okRead or type(raw) ~= "string" or #raw == 0 then
        return
    end
    local okDec, decoded = pcall(function()
        return HttpService:JSONDecode(raw)
    end)
    if okDec and type(decoded) == "table" then
        growthLedgerState.entries = decoded
    end
end

local function sampleGrowthLedger()
    local now = os.clock()
    local uptimeSec = math.max(0, now - (State.startedAt or now))
    if growthLedgerState.lastSampleAt == 0 then
        if uptimeSec < GROWTH_SETTLE_DELAY then
            return
        end
    elseif (now - growthLedgerState.lastSampleAt) < GROWTH_SAMPLE_INTERVAL then
        return
    end
    growthLedgerState.lastSampleAt = now
    loadGrowthLedgerOnce()
    local stats = State.getAllStats() or {}
    local entry = {
        ts = os.date("%Y-%m-%d %H:%M:%S"),
        epoch = os.time(),
        fs = tonumber(stats.FS) or 0,
        bt = tonumber(stats.BT) or 0,
        pp = tonumber(stats.PP) or 0,
        tp = tonumber(stats.TP) or 0,
        tokens = tonumber(stats.Tokens) or 0,
        shards = tonumber(stats.Shards) or 0,
        kills = tonumber(State.mobKills) or 0,
        rank = tostring(stats.Rank or State.getRankName() or "Unknown"),
    }
    table.insert(growthLedgerState.entries, entry)
    while #growthLedgerState.entries > MAX_GROWTH_ENTRIES do
        table.remove(growthLedgerState.entries, 1)
    end
    writeJsonAtomic(GROWTH_LEDGER_PATH, growthLedgerState.entries)
end

local function writeBusyRemoteAck(cmdId, action)
    writeJsonAtomic(REMOTE_CMD_ACK_PATH, {
        id = cmdId,
        action = action,
        ok = false,
        detail = "async_cmd_busy",
        processedAt = os.time(),
    })
end

function Watcher.pollRemoteCommand(handler)
    if Config.get("remote_cmd_bridge_enabled") ~= true then
        return false
    end
    if type(handler) ~= "function" then
        return false
    end
    local now = os.clock()
    if (now - remoteCmdState.lastPollAt) < REMOTE_CMD_POLL_INTERVAL then
        return false
    end
    remoteCmdState.lastPollAt = now
    if type(isfile) ~= "function" or type(readfile) ~= "function" or type(writefile) ~= "function" then
        return false
    end
    local okEx, exists = pcall(isfile, REMOTE_CMD_PATH)
    if not okEx or not exists then
        return false
    end
    local okRead, raw = pcall(readfile, REMOTE_CMD_PATH)
    if not okRead or type(raw) ~= "string" or #raw == 0 then
        return false
    end
    local okDec, cmd = pcall(function()
        return HttpService:JSONDecode(raw)
    end)
    if not okDec or type(cmd) ~= "table" then
        return false
    end
    local cmdId = cmd.id
    local action = cmd.action
    if type(cmdId) ~= "string" or #cmdId == 0 or type(action) ~= "string" or #action == 0 then
        return false
    end
    if cmdId == remoteCmdState.lastProcessedCmdId then
        return false
    end
    local issuedAt = tonumber(cmd.issuedAt)
    if issuedAt and (os.time() - issuedAt) > REMOTE_CMD_MAX_AGE_SEC then
        remoteCmdState.lastProcessedCmdId = cmdId
        return false
    end
    remoteCmdState.lastProcessedCmdId = cmdId
    local args = type(cmd.args) == "table" and cmd.args or {}
    local okCall, okRes, detail = pcall(handler, action, args, cmd)
    if okCall and okRes == "async" and type(detail) == "function" then
        if remoteCmdState.asyncInFlight == true then
            writeBusyRemoteAck(cmdId, action)
            Watcher.recordAction("REMOTE_CMD", string.format("%s [FAIL] async_cmd_busy", action))
            return false, "async_cmd_busy"
        end
        remoteCmdState.asyncInFlight = true
        task.spawn(function()
            local okAsync, asyncResOk, asyncDetail = pcall(detail)
            local finalOk = okAsync and (asyncResOk == true)
            local finalDetail = okAsync and tostring(asyncDetail or "") or tostring(asyncResOk or "async_error")
            if finalOk == true then
                pcall(Watcher.dumpNow)
            end
            writeJsonAtomic(REMOTE_CMD_ACK_PATH, {
                id = cmdId,
                action = action,
                ok = finalOk,
                detail = finalDetail,
                processedAt = os.time(),
            })
            Watcher.recordAction("REMOTE_CMD", string.format("%s [%s] %s", action, finalOk and "OK" or "FAIL", finalDetail))
            remoteCmdState.asyncInFlight = false
        end)
        return true, "async_started"
    end
    local ackOk = okCall and (okRes == true)
    local ackDetail = okCall and tostring(detail or "") or tostring(okRes or "handler_error")
    if ackOk == true then
        pcall(Watcher.dumpNow)
    end
    writeJsonAtomic(REMOTE_CMD_ACK_PATH, {
        id = cmdId,
        action = action,
        ok = ackOk,
        detail = ackDetail,
        processedAt = os.time(),
    })
    Watcher.recordAction("REMOTE_CMD", string.format("%s [%s] %s", action, ackOk and "OK" or "FAIL", ackDetail))
    return ackOk, ackDetail
end

function Watcher.stepAutoDump()
    sampleTrendHistory()
    sampleGrowthLedger()
    if (not autoDumpInFlight) and (os.clock() - lastDumpAt) >= AUTO_DUMP_INTERVAL then
        autoDumpInFlight = true
        task.spawn(function()
            local okCall, okDump, dumpErr = pcall(Watcher.dumpNow)
            if (not okCall) or okDump == false then
                lastDumpAt = os.clock() - AUTO_DUMP_INTERVAL + 15
                Watcher.recordRuntimeError("auto_dump", okCall and tostring(dumpErr or "dumpNow returned false") or tostring(okDump))
            end
            autoDumpInFlight = false
        end)
    end
end

-- --- Live Non-Destructive Self-Test ---
function Watcher.runSelfTest(services)
    local svc = type(services) == "table" and services or {}
    local checks = {}
    local passed = 0
    local failed = 0

    local function record(name, ok, detail)
        if ok then
            passed = passed + 1
        else
            failed = failed + 1
        end
        table.insert(checks, {
            name = tostring(name),
            ok = ok == true,
            detail = detail,
        })
    end

    local stats = State.getAllStats()
    local desynced = State.isDataDesynced()
    local dmgMult = State.getDamageMultiplier()
    local zeroStatsWithTokens = (stats.FS == 0 and stats.BT == 0 and stats.PP == 0 and stats.Tokens > 0)
    local clientDataOk = (State.getClientData() ~= nil) and (not desynced) and (not zeroStatsWithTokens)
    record("State.ClientPlrData", clientDataOk, {
        saveLoaded = State.isSaveLoaded(),
        dataDesynced = desynced,
        damageMult = dmgMult,
        fs = stats.FS,
        bt = stats.BT,
        pp = stats.PP,
        mainQuestNo = stats.MainQuestNo,
        rank = stats.Rank,
        reputation = stats.Reputation,
        status = stats.Status,
        shards = stats.Shards,
        tokens = stats.Tokens,
    })

    local hpHum = State.getHumanoid()
    local hpPct = State.getHpPercent()
    local effMaxHp = State.getEffectiveMaxHp()
    local hpSanityOk = (not hpHum) or (hpHum.Health <= 0) or (hpPct > 0)
    record("State.HpSanity", hpSanityOk, {
        health = hpHum and hpHum.Health or 0,
        maxHealth = hpHum and hpHum.MaxHealth or 0,
        effectiveMaxHp = effMaxHp,
        hpPct = hpPct,
        isDead = State.isDead == true,
    })

    local counts = Registry.getDiscoveredCounts()
    local skills = Registry.getUnlockedSkills()
    local missingHighTpSkills = (stats.TP > 1e9)
        and (skills.Fly == false and skills.SoulAttack == false and skills.BulletPunch == false)
    local discOk = counts.fsAreas > 0 and counts.btAreas > 0 and counts.ppAreas > 0 and (not missingHighTpSkills)
    record("Registry.Discovery", discOk, {
        counts = counts,
        unlockedSkills = skills,
        missingHighTpSkills = missingHighTpSkills,
    })

    local ppAreas = Registry.getTrainingAreas("PP")
    local unverifiedZeroReq = 0
    for _, area in ipairs(ppAreas) do
        if area.verified == false and (tonumber(area.reqStat) or 0) == 0 then
            unverifiedZeroReq = unverifiedZeroReq + 1
        end
    end
    local rejectUnverified = Registry.canUseTrainingArea({
        verified = false,
        part = {},
        reqStat = 0,
        reqMainQuest = 0,
    }, "PP") == false
    record("Registry.VerifiedTrainingAreas", rejectUnverified and unverifiedZeroReq == 0, {
        rejectUnverified = rejectUnverified,
        unverifiedZeroReq = unverifiedZeroReq,
        ppTotal = #ppAreas,
    })

    if svc.Config then
        local upStats = svc.Config.get("up_multi_stats")
        local cbSkills = svc.Config.get("cb_manual_skills")
        local hasUpPriority = false
        for _, key in ipairs({ "up_priority_1", "up_priority_2", "up_priority_3", "up_priority_4", "up_priority_5" }) do
            local slotVal = svc.Config.get(key)
            if type(slotVal) == "string" and #slotVal > 0 and slotVal ~= "None" then
                hasUpPriority = true
                break
            end
        end
        local hasUp = hasUpPriority or (type(upStats) == "table" and next(upStats) ~= nil)
        local cbSkillMode = svc.Config.get("cb_skill_mode")
        local hasCb = (cbSkillMode == "Auto Smart") or (type(cbSkills) == "table" and next(cbSkills) ~= nil)
        record("Config.MultiDropdowns", hasUp and hasCb, {
            up_priority_1 = svc.Config.get("up_priority_1"),
            up_multi_stats = upStats,
            cb_skill_mode = cbSkillMode,
            cb_manual_skills = cbSkills,
            pack_shard_reserve = svc.Config.get("pack_shard_reserve"),
        })
    end

    if svc.TrainService and type(svc.TrainService.inspectCharacterAuras) == "function" then
        local auraInfo = svc.TrainService.inspectCharacterAuras()
        record("TrainService.Auras", true, auraInfo)
    end

    if svc.TrainService and type(svc.TrainService.getBtRetreatState) == "function" then
        local btState = svc.TrainService.getBtRetreatState()
        record("TrainService.ChainAndRetreat", type(btState) == "table", btState)
    end

    if svc.CombatService and type(svc.CombatService.selectTargetZone) == "function" then
        local z, reason = svc.CombatService.selectTargetZone(true)
        record("CombatService.Zone", true, {
            zone = z and z.label or "None",
            reason = reason,
            questMobZoneId = svc.CombatService.getQuestMobZoneId(),
        })
    end

    if svc.RepService and type(svc.RepService.getServerSummary) == "function" then
        local repSum = svc.RepService.getServerSummary()
        record("RepService.Targets", true, repSum)
    end

    if svc.QuestService and type(svc.QuestService.getMainQuestSummary) == "function" then
        record("QuestService.Main", true, {
            summary = svc.QuestService.getMainQuestSummary(),
            special = type(svc.QuestService.getSpecialQuestText) == "function" and svc.QuestService.getSpecialQuestText() or "N/A",
        })
    end

    if svc.QuestService and type(svc.QuestService.isMainQuestReady) == "function" then
        local curNo = State.getStat("MainQuestNo")
        local ready = svc.QuestService.isMainQuestReady()
        local q1FalseTrigger = (curNo == 0)
            and (stats.TP > 1e6 or (stats.Rank ~= "Innocent" and stats.Rank ~= "Unknown"))
        local okQ1 = (not q1FalseTrigger) and ((curNo ~= 0) or (ready == true))
        record("QuestService.Quest1Ready", okQ1, {
            mainQuestNo = curNo,
            isReady = ready,
            q1FalseTrigger = q1FalseTrigger,
        })
    end

    local klSvc = svc.KillLogService or KillLogService
    if klSvc and type(klSvc.isAvailable) == "function" then
        local avail = klSvc.isAvailable()
        record("KillLogService.RemoteAvailable", avail, {
            available = avail,
            relStatus = type(klSvc.getThreatSummary) == "function" and klSvc.getThreatSummary().relStatus or "",
        })
    end

    if svc.UpgradeService and type(svc.UpgradeService.getAllowedStats) == "function" then
        record("UpgradeService.Allowed", true, {
            allowed = svc.UpgradeService.getAllowedStats(),
        })
    end

    if svc.GearService and type(svc.GearService.inspectCraftMeta) == "function" then
        local craftMeta = svc.GearService.inspectCraftMeta(1)
        local dist = type(svc.GearService.getShardCollectorDistance) == "function" and svc.GearService.getShardCollectorDistance() or nil
        record("GearService.CraftAndNpc", true, {
            pack1CraftMeta = craftMeta,
            shardCollectorDist = dist and (math.floor(dist * 10) / 10) or nil,
        })
    end

    if svc.GearService and type(svc.GearService.isPackOwned) == "function" then
        local packs = Registry.getPacks()
        local pack1Items = Registry.getPackItems(1)
        local owned, ownedCount, totalCount = svc.GearService.isPackOwned(1)
        local okPack = (#packs == 0) or (#pack1Items > 0)
        record("GearService.PackOwnership", okPack, {
            pack1ItemCount = #pack1Items,
            pack1Owned = owned,
            pack1OwnedCount = ownedCount,
            pack1TotalCount = totalCount,
        })
    end

    if svc.GearService and type(svc.GearService.getActivePresenceInfo) == "function" then
        local okPr, info = pcall(svc.GearService.getActivePresenceInfo)
        if okPr and type(info) == "table" then
            local autoSwitch = Config.get("gear_auto_best_on_stat_switch") == true
            local st = tostring(info.stat or "")
            local isTrainStat = (st == "FS" or st == "BT" or st == "PP")
            local presenceOk = (not autoSwitch) or (not isTrainStat) or (info.verified == true)
            record("GearService.PresenceAura", presenceOk, info)
        else
            record("GearService.PresenceAura", false, { error = tostring(info) })
        end
    end

    if svc.RadarService and type(svc.RadarService.getPlayerList) == "function" then
        record("RadarService.Players", true, {
            otherPlayers = #svc.RadarService.getPlayerList(),
        })
    end

    if svc.PerfService and type(svc.PerfService.getStats) == "function" then
        record("PerfService.State", true, svc.PerfService.getStats())
    end

    local okDodgeMod, reqDodge = pcall(require, "services/dodge_service")
    local dodgeSvc = svc.DodgeService or (okDodgeMod and reqDodge or nil)
    if type(dodgeSvc) == "table" and type(dodgeSvc.getStats) == "function" then
        record("DodgeService.Status", true, dodgeSvc.getStats())
    end

    local uiVisible = true
    local uiRefresh = nil
    local perfMeta = nil
    local isFallbackHub = false
    if type(perfMetaProvider) == "function" then
        local okMeta, meta = pcall(perfMetaProvider)
        if okMeta and type(meta) == "table" then
            perfMeta = meta
            uiVisible = meta.uiVisible == true
            if type(meta.uiRefresh) == "table" then
                uiRefresh = meta.uiRefresh
            end
        end
    end

    if type(svc.getChromeDiagnostics) == "function" then
        local okChrome, chrome = pcall(svc.getChromeDiagnostics)
        if okChrome and type(chrome) == "table" then
            if chrome.isFallback == true then
                isFallbackHub = true
                record("UI.ChromeSanity", true, { skipped = "fallback_hub", uiVisible = uiVisible })
            else
                local rimOk = (not uiVisible) or (chrome.goldRimVisible == true)
                local chromeOk = (chrome.mainFrameFound == true)
                    and rimOk
                    and (chrome.titleFound == true)
                    and (chrome.titleTextFits == true)
                chrome.uiVisible = uiVisible
                record("UI.ChromeSanity", chromeOk, chrome)
            end
        else
            record("UI.ChromeSanity", false, { error = tostring(chrome), uiVisible = uiVisible })
        end
    end

    if type(svc.getUiRefreshHealth) == "function" then
        local okRh, rh = pcall(svc.getUiRefreshHealth)
        if okRh and type(rh) == "table" then
            uiRefresh = rh
        end
    end
    if type(uiRefresh) == "table" then
        local rfCount = tonumber(uiRefresh.count) or 0
        local rfHasErr = uiRefresh.lastErr ~= nil
        local rfOk = (not rfHasErr) and ((not uiVisible) or rfCount > 0)
        record("UI.RefreshAlive", rfOk, uiRefresh)
    end
    if not isFallbackHub and type(perfMeta) == "table" then
        record("UI.UniversalAlive", perfMeta.universalAlive == true, {
            universalAlive = perfMeta.universalAlive == true,
        })
    end

    local elapsedSec = math.max(0, os.clock() - (State.startedAt or os.clock()))
    local remotesPerMin = (State.remoteCount or 0) / math.max(1 / 60, elapsedSec / 60)
    local maxRate = 120
    if State.hasFastSkillSpeed() then
        maxRate = 640
    elseif Config.get("cb_enabled") == true
        or Config.get("cb_hunt_index_enabled") == true
        or State.isDumbbellMobSync == true
        or Config.get("tr_concurrent_ms_jf") == true
    then
        maxRate = 480
    end
    local okRemoteRate = (elapsedSec < 60) or (remotesPerMin <= maxRate)
    record("Watcher.RemoteRate", okRemoteRate, {
        remoteCount = State.remoteCount or 0,
        elapsedSec = math.floor(elapsedSec * 10) / 10,
        remotesPerMin = math.floor(remotesPerMin * 10) / 10,
        maxPerMin = maxRate,
    })

    local uiErrDetails = {}
    local seenUiErr = {}
    for _, list in ipairs({ recentActions, highSignalActions }) do
        for _, entry in ipairs(list) do
            if type(entry) == "table" and entry.tag == "UI_ERR" then
                local sig = tostring(entry.t or "") .. "|" .. tostring(entry.detail or "")
                if not seenUiErr[sig] then
                    seenUiErr[sig] = true
                    table.insert(uiErrDetails, tostring(entry.detail or "unknown"))
                end
            end
        end
    end
    record("Watcher.BootUiErrors", #uiErrDetails == 0, {
        count = #uiErrDetails,
        errors = uiErrDetails,
    })

    local runtimeErrTotal = 0
    for _, entry in pairs(runtimeErrors) do
        runtimeErrTotal = runtimeErrTotal + (tonumber(entry and entry.count) or 0)
    end
    record("Watcher.RuntimeErrors", runtimeErrTotal == 0, {
        total = runtimeErrTotal,
        buckets = runtimeErrors,
    })

    local report = {
        app = "SPTS",
        version = (okBi and type(BuildInfo) == "table" and BuildInfo.version) or "v10.0.0",
        timestamp = os.date("%Y-%m-%d %H:%M:%S"),
        passed = passed,
        failed = failed,
        checks = checks,
    }

    local savedPath = nil
    if type(writefile) == "function" then
        ensureDirs()
        local okEnc, json = pcall(function()
            return HttpService:JSONEncode(report)
        end)
        if okEnc and type(json) == "string" then
            local okW = pcall(writefile, SELFTEST_PATH, json)
            if okW then
                savedPath = SELFTEST_PATH
            end
        end
    end

    local summary = string.format("Self-Test: %d passed, %d failed%s", passed, failed, savedPath and (" -> " .. savedPath) or "")
    Watcher.recordAction("SELFTEST", summary)
    return failed == 0, summary, report
end

function Watcher.destroy()
    if renderConn then
        pcall(function()
            renderConn:Disconnect()
        end)
        renderConn = nil
    end
    highSignalActions = {}
    runtimeErrors = {}
    runtimeErrorLastLogAt = {}
    deathForensicsState.events = {}
    deathForensicsState.lastReport = nil
    deathForensicsState.lastDodgeReason = "None"
    trendState.lastSampleAt = 0
    trendState.entries = {}
    growthLedgerState.loaded = false
    growthLedgerState.lastSampleAt = 0
    remoteCmdState.lastPollAt = 0
    remoteCmdState.asyncInFlight = false
    perfMetaProvider = nil
    recoveryHandlers = nil
    if type(Registry.saveEmpiricalCadence) == "function" then
        pcall(Registry.saveEmpiricalCadence, true)
    end
    rateWatchdog.resetRing(rateWatchdog.peakRing)
    rateWatchdog.resetRing(rateWatchdog.dualShards.peakRing)
    rateWatchdog.resetRing(rateWatchdog.dualKills.peakRing)
    rateWatchdog.degradedSinceAt = 0
    rateWatchdog.softHealAttemptedAt = 0
    rateWatchdog.lastHopRecoveryAt = 0
    rateWatchdog.hopRecoveryGraceUntil = 0
    rateWatchdog.lastCadenceSampleAt = 0
    rateWatchdog.statStableSinceAt = 0
    rateWatchdog.lastCadenceZone = ""
    rateWatchdog.lastCadenceGive = 0
end

return Watcher
