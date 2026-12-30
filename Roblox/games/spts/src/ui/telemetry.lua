-- --- Services ---
local Players = game:GetService("Players")
local Workspace = game:GetService("Workspace")

-- --- Modules ---
local Config = require("config")
local Registry = require("registry")
local State = require("state")
local Watcher = require("watcher")
local CombatService = require("services/combat_service")
local GearService = require("services/gear_service")
local KillLogService = require("services/killlog_service")
local PerfService = require("services/perf_service")
local QuestService = require("services/quest_service")
local TrainService = require("services/train_service")
local UpgradeService = require("services/upgrade_service")
local Theme = require("ui/theme")

-- --- Constants ---
local STAT_CODES = { "FS", "BT", "PP", "MS", "JF" }
local STAT_COLORS = {
    FS = "danger",
    BT = "gold",
    PP = "blitz",
    MS = "active",
    JF = "info",
}

-- --- Module ---
local Telemetry = {}

-- --- Zone Formatting ---
function Telemetry.shortenZoneLabel(zoneStr)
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

-- --- Decision Pipeline ---
local function resolveGearBadge()
    local auraName = nil
    local okAura, auraInfo = pcall(GearService.getActivePresenceInfo)
    if okAura and type(auraInfo) == "table" and type(auraInfo.itemName) == "string" then
        local nm = auraInfo.itemName
        if nm ~= "" and nm ~= "None" then
            nm = string.gsub(nm, "^SPTS_InvAcc_", "")
            nm = string.gsub(nm, "%s+Aura$", "")
            if #nm > 10 then
                nm = string.sub(nm, 1, 10)
            end
            auraName = nm
        end
    end
    if auraName then
        return auraName
    end
    local okCd, cdText = pcall(TrainService.getChainDumbbellStatus)
    if okCd and type(cdText) == "string" then
        local dbTier = string.match(cdText, "Dumbbell:%s*#(%d+)")
        if dbTier then
            return "DB#" .. dbTier
        end
        local chTier = string.match(cdText, "Live Chain:%s*#(%d+)")
        if chTier then
            return "C#" .. chTier
        end
    end
    return "Base"
end

function Telemetry.getDecisionPipeline(snap)
    local s = type(snap) == "table" and snap or {}
    local dk = type(s.deltaKey) == "table" and s.deltaKey or {}

    local survVal, survCol = "OK", "active"
    if State.updateGuardPaused == true or State.paused == true then
        survVal, survCol = "PAUSED", "danger"
    elseif dk.locked == true then
        survVal, survCol = "LOCKED", "danger"
    elseif State.isEvading == true or State.isCombatRetreating == true or s.mode == "Evade" then
        survVal, survCol = "EVADE", "gold"
    elseif dk.state == "WARNING" then
        survVal, survCol = "WARN", "gold"
    end

    local goalVal, goalCol = "FB:" .. tostring(s.activeStat or Config.get("tr_fallback_stat") or "FS"), "muted"
    if Config.get("event_xmas_auto_enabled") == true then
        goalVal, goalCol = "XMAS", "blitz"
    elseif type(s.syncEta) == "table" and type(s.syncEta.questKey) == "string" and #s.syncEta.questKey > 0 then
        goalVal, goalCol = tostring(s.syncEta.questKey), "gold"
    elseif type(s.eta) == "table" and type(s.eta.questLabel) == "string" then
        local ql = s.eta.questLabel
        local paren = string.match(ql, "%(([^%)]+)%)")
        local mq = string.match(ql, "#(%d+)")
        if string.find(ql, "Main", 1, true) and mq then
            goalVal, goalCol = "MQ#" .. mq, "gold"
        elseif paren then
            local pSum = type(s.eta.periodicFilter) == "table" and s.eta.periodicFilter or nil
            local isPromoted = pSum and tostring(pSum.promotedDailyKey or "") == paren
            goalVal = paren .. (isPromoted and "*" or "")
            goalCol = isPromoted and "active" or "gold"
        elseif string.find(ql, "Breakpoint", 1, true) then
            goalVal, goalCol = "BP:" .. tostring(s.eta.stat or s.activeStat or "FS"), "info"
        elseif #ql > 0 and ql ~= "Loading Quest Data" then
            goalVal, goalCol = (#ql > 8) and string.sub(ql, 1, 8) or ql, "gold"
        end
    end

    local engVal, engCol = "IDLE", "muted"
    if State.isDumbbellMobSync == true then
        engVal, engCol = "DB+BLITZ", "blitz"
    elseif s.isCombat == true then
        engVal, engCol = "BLITZ", "blitz"
    elseif string.sub(tostring(s.mode or ""), 1, 5) == "Train" then
        if tostring(s.activeStat or "") == "BT" and string.find(tostring(Config.get("tr_bt_mode") or ""), "Death", 1, true) then
            engVal, engCol = "BT-DT", "gold"
        else
            engVal, engCol = "TRAIN", "active"
        end
    end

    local gearVal = resolveGearBadge()
    return {
        { tag = "SURV", value = survVal, color = survCol },
        { tag = "GOAL", value = goalVal, color = goalCol },
        { tag = "ENGINE", value = engVal, color = engCol },
        { tag = "GEAR", value = gearVal, color = "info" },
    }
end

-- --- Power Matrix ---
function Telemetry.getPowerMatrixRows(activeStat, selectedStat, isCombat)
    local stats = State.getAllStats() or {}
    local gains = State.getSessionGains() or {}
    local elapsedHr = math.max(1, tonumber(gains.elapsedSec) or 1) / 3600
    local act = tostring(activeStat or State.activeTrainStat or "")
    local sel = tostring(selectedStat or "")
    local rows = {}
    local tpVal = tonumber(stats.TP) or 0
    local rankName = tostring(stats.Rank or State.getRankName() or "Unknown")
    local tpGainHr = (tonumber(gains.TP) or 0) / elapsedHr
    local tpSub = (Theme.isFiniteNum(tpGainHr) and tpGainHr > 0)
        and ("Total Power | +" .. State.formatNumber(tpGainHr) .. "/h")
        or "Total Power"
    table.insert(rows, {
        code = "TP",
        left = "TP",
        mid = State.formatNumber(tpVal),
        right = rankName,
        sub = tpSub,
        pct = 100,
        color = "gold",
        active = true,
    })
    for _, code in ipairs(STAT_CODES) do
        local curVal = tonumber(stats[code]) or 0
        local liveSec = tonumber(State.getRollingRatePerSec(code)) or 0
        local rateHr = (Theme.isFiniteNum(liveSec) and liveSec > 0) and (liveSec * 3600) or 0
        local rateLabel
        if rateHr > 0 then
            rateLabel = "+" .. State.formatNumber(rateHr) .. "/h"
        else
            local avgHr = (tonumber(gains[code]) or 0) / elapsedHr
            rateLabel = (Theme.isFiniteNum(avgHr) and avgHr > 0) and ("~" .. State.formatNumber(avgHr) .. "/h") or "--"
        end
        local multi = tonumber(State.getMultiplier(code)) or 1
        local bpSub = string.format("x%s", State.formatNumber(multi))
        local bpPct = 100
        if type(Registry.getNextTrainingBreakpoint) == "function" then
            local okBp, bp = pcall(Registry.getNextTrainingBreakpoint, code)
            if okBp and type(bp) == "table" then
                bpPct = tonumber(bp.progressPct) or 0
                bpSub = string.format("x%s | Next: %s (%.0f%%)", State.formatNumber(multi), tostring(bp.label or code), bpPct)
            else
                bpSub = string.format("x%s | Max tier", State.formatNumber(multi))
            end
        end
        local isActive = (code == act) or (sel ~= "" and code == sel)
        local rowColor = (code == act) and ((isCombat == true) and "blitz" or "gold") or (STAT_COLORS[code] or "muted")
        table.insert(rows, {
            code = code,
            left = code,
            mid = State.formatNumber(curVal),
            right = rateLabel,
            sub = bpSub,
            pct = bpPct,
            color = rowColor,
            active = isActive,
        })
    end
    return rows
end

-- --- Milestone Roadmap ---
function Telemetry.getMilestoneRoadmapRows(snap)
    local s = type(snap) == "table" and snap or {}
    local rows = {}
    local actStat = tostring(s.activeStat or State.activeTrainStat or "FS")

    local bp = type(s.nextBreakpoint) == "table" and s.nextBreakpoint or nil
    if not bp and type(Registry.getNextTrainingBreakpoint) == "function" then
        local okBp, fetched = pcall(Registry.getNextTrainingBreakpoint, actStat)
        if okBp and type(fetched) == "table" then
            bp = fetched
        end
    end
    if bp and (tonumber(bp.req) or 0) > 0 then
        local bpPct = math.clamp(tonumber(bp.progressPct) or 0, 0, 100)
        local rem = math.max(0, (tonumber(bp.req) or 0) - (tonumber(bp.current) or 0))
        local liveSec = tonumber(State.getRollingRatePerSec(actStat)) or 0
        local rightTxt = (Theme.isFiniteNum(liveSec) and liveSec > 0)
            and State.formatDuration(rem / liveSec)
            or ("Need " .. State.formatNumber(rem))
        table.insert(rows, {
            left = "BP " .. actStat,
            mid = tostring(bp.label or "Next Tier"),
            right = rightTxt,
            sub = string.format("%.1f%% | x%s jump", bpPct, State.formatNumber(tonumber(bp.jumpMult) or 1)),
            pct = bpPct,
            color = "blitz",
        })
    else
        table.insert(rows, {
            left = "BP " .. actStat,
            mid = "Max unlocked tier",
            right = "DONE",
            sub = "100% unlocked",
            pct = 100,
            color = "active",
        })
    end

    local roiStat = tostring(s.roiStat or actStat)
    local tokens = tonumber(State.getStat("Tokens")) or 0
    local okUp, upPrice, upNext = pcall(UpgradeService.getUpgradeInfo, roiStat)
    if okUp and (tonumber(upPrice) or 0) > 0 then
        local p = tonumber(upPrice)
        local pct = math.clamp((tokens / p) * 100, 0, 100)
        local tokMin = tonumber(s.rankTokMin) or (type(State.getRankTokenPerMin) == "function" and tonumber(State.getRankTokenPerMin()) or 0)
        local rightTxt
        if tokens >= p then
            rightTxt = "READY"
        elseif tokMin > 0 then
            rightTxt = State.formatDuration(((p - tokens) / tokMin) * 60)
        else
            rightTxt = string.format("%.0f%%", pct)
        end
        table.insert(rows, {
            left = "ROI " .. roiStat,
            mid = "Next x" .. State.formatNumber(tonumber(upNext) or 1),
            right = rightTxt,
            sub = string.format("%s / %s Tok", State.formatNumber(tokens), State.formatNumber(p)),
            pct = pct,
            color = (tokens >= p) and "active" or "gold",
        })
    else
        table.insert(rows, {
            left = "ROI " .. roiStat,
            mid = "Max multi reached",
            right = "MAX",
            sub = State.formatNumber(tokens) .. " Tok banked",
            pct = 100,
            color = "active",
        })
    end

    local okNr, nextRank = pcall(State.getNextRankReqs)
    if okNr and type(nextRank) == "table" then
        local req = type(nextRank.req) == "table" and nextRank.req or {}
        local tpReq = tonumber(req.TotalPower or req.TP) or 0
        local aliveReq = tonumber(req.AliveTime) or 0
        local tpPct = (tpReq > 0) and math.clamp(((tonumber(State.getStat("TP")) or 0) / tpReq) * 100, 0, 100) or 100
        local alivePct = (aliveReq > 0) and math.clamp(((tonumber(State.getStat("AliveTime")) or 0) / aliveReq) * 100, 0, 100) or 100
        local rankPct = math.min(tpPct, alivePct)
        local etaTxt = "Ready"
        local okEta, rawEta = pcall(TrainService.getNextRankETA)
        if okEta and type(rawEta) == "string" then
            etaTxt = string.gsub(rawEta, "^Next Rank%s*%b():%s*", "")
            if #etaTxt > 18 then
                etaTxt = string.sub(etaTxt, 1, 18)
            end
        end
        table.insert(rows, {
            left = "RANK",
            mid = tostring(nextRank.nickname or ("#" .. tostring(nextRank.nextRankNum or "?"))),
            right = string.format("%.0f%%", rankPct),
            sub = string.format("TP %.0f%% | Alive %.0f%% | %s", tpPct, alivePct, etaTxt),
            pct = rankPct,
            color = (rankPct >= 100) and "active" or "gold",
        })
    else
        table.insert(rows, {
            left = "RANK",
            mid = "Max / Syncing",
            right = "--",
            sub = "Current: " .. tostring(State.getStat("Rank") or "?"),
            pct = 100,
            color = "muted",
        })
    end

    local tc = (type(State.getTimeCoinInfo) == "function") and (State.getTimeCoinInfo() or {}) or {}
    if tc.loaded == true then
        local coins = tonumber(tc.coins) or 0
        local x2 = type(tc.x2SkillSpeed) == "table" and tc.x2SkillSpeed or {}
        if x2.owned == true then
            table.insert(rows, {
                left = "TC SHOP",
                mid = "x2 Skill Speed",
                right = "OWNED",
                sub = State.formatNumber(coins) .. " TC available",
                pct = 100,
                color = "active",
            })
        else
            local target = tonumber(x2.price) or 799
            if target <= 0 then
                target = 799
            end
            local pct = math.clamp((coins / target) * 100, 0, 100)
            local rightTxt = (coins >= target) and "BUY" or string.format("%s/%s", State.formatNumber(coins), State.formatNumber(target))
            table.insert(rows, {
                left = "TC SHOP",
                mid = "x2 Skill Speed",
                right = rightTxt,
                sub = string.format("+%d TC/hr | %.0f%%", tonumber(tc.coinsPerHour) or 0, pct),
                pct = pct,
                color = (coins >= target) and "active" or "info",
            })
        end
    else
        table.insert(rows, {
            left = "TC SHOP",
            mid = "Time Coins",
            right = "SYNC",
            sub = "Waiting for TimeCoinRemote...",
            pct = 0,
            color = "muted",
        })
    end

    return rows
end

-- --- Activity Feed ---
local function resolveActivityColor(tag)
    local t = string.upper(tostring(tag or ""))
    if string.find(t, "UPGRADE", 1, true) or string.find(t, "PACK", 1, true) or string.find(t, "QUEST", 1, true) or string.find(t, "PRESET", 1, true) then
        return "gold"
    end
    if string.find(t, "KILL", 1, true) or string.find(t, "BLITZ", 1, true) then
        return "blitz"
    end
    if string.find(t, "ERR", 1, true) or string.find(t, "DEATH", 1, true) or string.find(t, "HOP", 1, true) or string.find(t, "WATCHDOG", 1, true) then
        return "danger"
    end
    if string.find(t, "WARP", 1, true) or string.find(t, "BOOT", 1, true) or string.find(t, "SELFTEST", 1, true) then
        return "active"
    end
    return "muted"
end

function Telemetry.getActivityFeedRows(limit)
    local maxRows = tonumber(limit) or 6
    local items = {}
    if type(Watcher.getHighSignalActions) == "function" then
        local ok, res = pcall(Watcher.getHighSignalActions, maxRows)
        if ok and type(res) == "table" then
            items = res
        end
    end
    local rows = {}
    for _, entry in ipairs(items) do
        if type(entry) == "table" then
            local tag = tostring(entry.tag or "SYS")
            table.insert(rows, {
                left = "[" .. tag .. "]",
                mid = tostring(entry.detail or ""),
                right = tostring(entry.t or ""),
                color = resolveActivityColor(tag),
            })
        end
    end
    if #rows == 0 then
        table.insert(rows, {
            left = "[SYS]",
            mid = "No high-signal events recorded yet.",
            right = "--:--",
            color = "muted",
        })
    end
    return rows
end

-- --- Chart Series & Samples ---
local function buildTrendDeltaSeries(field, maxBars)
    local ok, hist = pcall(Watcher.getTrendHistory)
    if not ok or type(hist) ~= "table" or #hist == 0 then
        return nil
    end
    local out = {}
    if field == "fps" then
        local startIdx = math.max(1, #hist - maxBars + 1)
        for i = startIdx, #hist do
            table.insert(out, math.max(0, tonumber(hist[i].fps) or 0))
        end
        return out
    end
    if #hist >= 2 then
        local startIdx = math.max(2, #hist - maxBars + 1)
        for i = startIdx, #hist do
            local prev = hist[i - 1]
            local cur = hist[i]
            local dtMin = math.max(0.1, (tonumber(cur.tMin) or 0) - (tonumber(prev.tMin) or 0))
            local dv = math.max(0, (tonumber(cur[field]) or 0) - (tonumber(prev[field]) or 0))
            table.insert(out, (dv / dtMin) * 60)
        end
    end
    return (#out > 0) and out or nil
end

function Telemetry.getChartMetricSample(metricId, snap)
    local id = string.upper(tostring(metricId or "AUTO"))
    local s = type(snap) == "table" and snap or {}
    if id == "FS" or id == "BT" then
        local liveSec = tonumber(State.getRollingRatePerSec(id)) or 0
        local rateHr = (Theme.isFiniteNum(liveSec) and liveSec > 0) and (liveSec * 3600) or 0
        return {
            value = rateHr,
            readout = string.format("%s +%s/hr", id, State.formatNumber(rateHr)),
            color = (id == "FS") and "danger" or "gold",
            title = id .. " Rate",
            series = { rateHr },
        }
    end
    if id == "SHD" then
        local shardSec = tonumber(State.getRollingRatePerSec("Shards")) or 0
        local shardHr = (Theme.isFiniteNum(shardSec) and shardSec > 0) and (shardSec * 3600) or (tonumber(s.shardHr) or 0)
        local hist = buildTrendDeltaSeries("shards", 14)
        if hist then
            table.insert(hist, shardHr)
        end
        return {
            value = shardHr,
            readout = string.format("+%s Shd/hr", State.formatNumber(shardHr)),
            color = "blitz",
            title = "Shard Yield",
            series = hist or { shardHr },
        }
    end
    if id == "KILLS" then
        local gains = State.getSessionGains() or {}
        local elapsed = math.max(1, tonumber(gains.elapsedSec) or 1)
        local killHr = (tonumber(s.killHr) or 0)
        if killHr <= 0 then
            killHr = ((tonumber(gains.Kills) or 0) / elapsed) * 3600
        end
        local hist = buildTrendDeltaSeries("kills", 14)
        if hist then
            table.insert(hist, killHr)
        end
        return {
            value = killHr,
            readout = string.format("%s K/hr", State.formatNumber(killHr)),
            color = "blitz",
            title = "Kills Rate",
            series = hist or { killHr },
        }
    end
    if id == "FPS" then
        local perf = Watcher.getPerfSnapshot() or {}
        local fps = math.floor(tonumber(perf.fps) or 0)
        local hist = buildTrendDeltaSeries("fps", 14)
        if hist then
            table.insert(hist, fps)
        end
        return {
            value = fps,
            readout = string.format("%d FPS", fps),
            color = (fps >= 45) and "active" or ((fps >= 25) and "gold" or "danger"),
            title = "FPS History",
            series = hist or { fps },
        }
    end
    local val = tonumber(s.sampleVal) or 0
    return {
        value = val,
        readout = tostring(s.readout or "0/hr"),
        color = tostring(s.barColor or "gold"),
        title = "Live Rate",
        series = { val },
    }
end

-- --- Contextual Alert Banner ---
function Telemetry.resolveAlertBanner(snap)
    if State.updateGuardPaused == true then
        return {
            visible = true,
            title = "UPDATE GUARD PAUSED",
            text = "Game PlaceVersion changed. Automation paused for safety; review Universal tab.",
        }
    end
    local dk = (type(snap) == "table" and type(snap.deltaKey) == "table") and snap.deltaKey
        or ((type(State.getDeltaKeyStatus) == "function") and State.getDeltaKeyStatus(false) or nil)
    if type(dk) == "table" then
        if dk.locked == true then
            return {
                visible = true,
                title = "DELTA KEY-LOCK ACTIVE",
                text = "Delta key expired or locked. Renew key and click Sync Key.",
            }
        elseif dk.state == "WARNING" then
            local wm = math.max(0, math.floor((tonumber(dk.remainingSec) or 0) / 60))
            return {
                visible = true,
                title = "DELTA KEY EXPIRING SOON",
                text = string.format("Key expires in ~%dm. Renew before lock engages.", wm),
            }
        end
    end
    local wd = (type(Watcher.getRateHealth) == "function") and Watcher.getRateHealth() or nil
    if type(wd) == "table" and (wd.status == "STALLED" or wd.status == "DEGRADED") then
        return {
            visible = true,
            title = "WATCHDOG ALERT",
            text = string.format("%s: %s", tostring(wd.status), tostring(wd.reason or "Yield dropped")),
        }
    end
    return {
        visible = false,
        title = "",
        text = "",
    }
end

-- --- Training Tab Telemetry ---
function Telemetry.getTrainingKpiCells()
    local stat = tostring(State.activeTrainStat or Config.get("tr_stat") or "FS")
    local liveSec = tonumber(State.getRollingRatePerSec(stat)) or 0
    local rateHr = (Theme.isFiniteNum(liveSec) and liveSec > 0) and (liveSec * 3600) or 0
    local statCol = STAT_COLORS[stat] or "active"

    local okBt, btTel = pcall(TrainService.getBtLadderTelemetry)
    local btState = "SAFE"
    local btRatio = 0
    if okBt and type(btTel) == "table" then
        btState = tostring(btTel.overclockState or btTel.btMode or "SAFE")
        btRatio = tonumber(btTel.hpBtRatio) or 0
    end
    local btCol = (btState == "OFF") and "muted"
        or ((btState == "SAFE" or btState == "ACTIVE") and "active" or "gold")

    local okCd, cdText = pcall(TrainService.getChainDumbbellStatus)
    local dbNum = "0"
    local chNum = "0"
    if okCd and type(cdText) == "string" then
        dbNum = string.match(cdText, "Dumbbell:%s*#(%d+)") or "0"
        chNum = string.match(cdText, "Live Chain:%s*#(%d+)") or "0"
    end
    local eqW, ws, jp = 0, 16, 50
    local okMv, wVal, wsVal, jpVal = pcall(State.getServerMovementStats)
    if okMv then
        eqW = math.floor(tonumber(wVal) or 0)
        ws = math.floor(tonumber(wsVal) or 16)
        jp = math.floor(tonumber(jpVal) or 50)
    end

    local okZp, zp = pcall(TrainService.getActiveZonePushInfo)
    local zpVal = "Standby"
    local zpSub = (Config.get("tr_auto_push_next_zone") == true) and "Armed" or "OFF"
    local zpCol = "muted"
    if okZp and type(zp) == "table" and zp.stat then
        zpVal = string.format("Z%s %d%%", tostring(zp.zoneId or "?"), tonumber(zp.pct) or 0)
        zpSub = "Push " .. tostring(zp.stat)
        zpCol = "blitz"
    end

    return {
        {
            label = "ACTIVE STAT",
            value = stat,
            sub = rateHr > 0 and ("+" .. State.formatNumber(rateHr) .. "/hr") or "Idle",
            color = statCol,
        },
        {
            label = "BT LADDER",
            value = btState,
            sub = string.format("HP/BT %.2fx", btRatio),
            color = btCol,
        },
        {
            label = "LOADOUT",
            value = string.format("DB#%s / C#%s / W#%d", dbNum, chNum, eqW),
            sub = string.format("WS %d | JP %d", ws, jp),
            color = "info",
        },
        {
            label = "ZONE PUSH",
            value = zpVal,
            sub = zpSub,
            color = zpCol,
        },
    }
end

function Telemetry.getBreakpointLadderRows(activeStat)
    local act = tostring(activeStat or State.activeTrainStat or "")
    local rows = {}
    for _, stat in ipairs({ "FS", "BT", "PP" }) do
        local okBp, bp = pcall(Registry.getNextTrainingBreakpoint, stat)
        local isAct = (stat == act)
        if okBp and type(bp) == "table" and (tonumber(bp.req) or 0) > 0 then
            local cur = tonumber(bp.current) or 0
            local req = tonumber(bp.req) or 0
            local pct = math.clamp(tonumber(bp.progressPct) or 0, 0, 100)
            local jumpMult = tonumber(bp.jumpMult) or 1
            local rem = math.max(0, req - cur)
            local liveSec = tonumber(State.getRollingRatePerSec(stat)) or 0
            local rightTxt
            if Theme.isFiniteNum(liveSec) and liveSec > 0 then
                rightTxt = string.format("x%s | %s", State.formatNumber(jumpMult), State.formatDuration(rem / liveSec))
            else
                rightTxt = string.format("x%s | Need %s", State.formatNumber(jumpMult), State.formatNumber(rem))
            end
            table.insert(rows, {
                code = stat,
                left = stat,
                mid = tostring(bp.label or "Next Tier"),
                right = rightTxt,
                sub = string.format("%s / %s", State.formatNumber(cur), State.formatNumber(req)),
                pct = pct,
                active = isAct,
                color = isAct and "gold" or (STAT_COLORS[stat] or "muted"),
            })
        else
            table.insert(rows, {
                code = stat,
                left = stat,
                mid = "Max Tier",
                right = "MAX",
                sub = "All unlocked",
                pct = 100,
                active = isAct,
                color = "active",
            })
        end
    end
    return rows
end

-- --- Combat Tab Telemetry ---
function Telemetry.getCombatKpiCells()
    local gains = State.getSessionGains() or {}
    local elapsed = math.max(1, tonumber(gains.elapsedSec) or 1)
    local killHr = ((tonumber(gains.Kills) or 0) / elapsed) * 3600
    local shardSec = tonumber(State.getRollingRatePerSec("Shards")) or 0
    local shardHr = (Theme.isFiniteNum(shardSec) and shardSec > 0) and (shardSec * 3600) or 0
    local shortZone = Telemetry.shortenZoneLabel(State.currentZone)

    local okSnip, ss = pcall(CombatService.getSniperStats)
    local pairVal = "None"
    local perchSub = "PRI | Pre:0"
    local perchCol = "muted"
    if okSnip and type(ss) == "table" then
        if ss.dualPerchPair and tostring(ss.dualPerchPair) ~= "" then
            pairVal = tostring(ss.dualPerchPair)
            perchCol = "blitz"
        end
        perchSub = string.format(
            "%s | Pre:%d",
            (ss.dualPerchMidpoint == true) and "MID" or "PRI",
            tonumber(ss.preWarpCount) or 0
        )
    end

    local okSafe, readyTxt = pcall(CombatService.getNextLockedZoneReadiness)
    local safeVal = "SYNC"
    local safeSub = "Loading"
    local safeCol = "muted"
    if okSafe and type(readyTxt) == "string" then
        if string.find(readyTxt, "All Monster Zones Safe", 1, true) then
            safeVal = "ALL SAFE"
            safeSub = "All Tankable"
            safeCol = "active"
        elseif string.find(readyTxt, "Loading", 1, true) then
            safeVal = "SYNC"
            safeSub = "Loading zones"
            safeCol = "muted"
        else
            local zid = string.match(readyTxt, "Zone (%d+)") or "?"
            local tPct = tonumber(string.match(readyTxt, "Tank (%d+)%%")) or 0
            local dPct = tonumber(string.match(readyTxt, "DPS (%d+)%%")) or 0
            safeVal = "Z" .. zid .. " LOCK"
            safeSub = string.format("T:%d%% D:%d%%", tPct, dPct)
            safeCol = (math.min(tPct, dPct) >= 85) and "gold" or "danger"
        end
    end

    return {
        {
            label = "KILL RATE",
            value = State.formatNumber(killHr) .. "/hr",
            sub = string.format("%d total", tonumber(State.mobKills) or 0),
            color = "blitz",
        },
        {
            label = "SHARD YIELD",
            value = "+" .. State.formatNumber(shardHr) .. "/hr",
            sub = shortZone,
            color = "gold",
        },
        {
            label = "DUAL PERCH",
            value = pairVal,
            sub = perchSub,
            color = perchCol,
        },
        {
            label = "ZONE SAFETY",
            value = safeVal,
            sub = safeSub,
            color = safeCol,
        },
    }
end

function Telemetry.getBlitzYieldRows(maxRows)
    local limit = tonumber(maxRows) or 6
    local okSum, summary = pcall(CombatService.getBlitzYieldSummary)
    local okZones, zones = pcall(Registry.getMonsterZones)
    local zoneMap = {}
    if okZones and type(zones) == "table" then
        for _, z in ipairs(zones) do
            if type(z) == "table" and z.id ~= nil then
                zoneMap[z.id] = z
            end
        end
    end
    local items = {}
    if okSum and type(summary) == "table" then
        for _, entry in ipairs(summary) do
            if type(entry) == "table" then
                table.insert(items, entry)
            end
        end
    end
    if #items == 0 then
        return {
            {
                left = "NO SAMPLES",
                mid = "Run Shard Blitz",
                right = "--/h",
                sub = "0 samples",
                pct = 0,
                color = "muted",
            },
        }
    end
    table.sort(items, function(a, b)
        return (tonumber(a.shardsPerHr) or 0) > (tonumber(b.shardsPerHr) or 0)
    end)
    local topYield = math.max(1, tonumber(items[1].shardsPerHr) or 1)
    local rows = {}
    for i = 1, math.min(limit, #items) do
        local e = items[i]
        local z = zoneMap[e.zoneId]
        local rawName = z and tostring(z.monsterName or z.name or "") or ""
        local shortName = Telemetry.shortenZoneLabel(rawName)
        if shortName == "None" then
            shortName = "Zone " .. tostring(e.zoneId)
        end
        if #shortName > 12 then
            shortName = string.sub(shortName, 1, 12)
        end
        local yield = tonumber(e.shardsPerHr) or 0
        local waveTxt = e.waveRespawnSec and string.format("%.1fs wave", tonumber(e.waveRespawnSec)) or "-- wave"
        table.insert(rows, {
            left = "Z" .. tostring(e.zoneId) .. " " .. shortName,
            mid = waveTxt,
            right = State.formatNumber(yield) .. "/h",
            sub = string.format("%d samples", tonumber(e.samples) or 0),
            pct = math.clamp((yield / topYield) * 100, 0, 100),
            color = (i <= 2 and "blitz") or (yield > 0 and "gold") or "muted",
        })
    end
    return rows
end

function Telemetry.getZoneSafetyRows(maxRows)
    local limit = tonumber(maxRows) or 6
    local okZones, zones = pcall(Registry.getMonsterZones)
    if not okZones or type(zones) ~= "table" or #zones == 0 then
        return {
            {
                left = "ZONES",
                mid = "Loading...",
                right = "SYNC",
                pct = 0,
                color = "muted",
            },
        }
    end
    local bt = math.max(1, tonumber(State.getStat("BT")) or 0)
    local fs = math.max(1, tonumber(State.getStat("FS")) or 0)
    local pp = math.max(1, tonumber(State.getStat("PP")) or 0)

    local prioritized = {}
    local others = {}
    for _, z in ipairs(zones) do
        if type(z) == "table" and z.id ~= nil then
            local zid = tonumber(z.id) or 0
            if (zid >= 6 and zid <= 10) or zid >= 100 or z.isEventZone == true then
                table.insert(prioritized, z)
            else
                table.insert(others, z)
            end
        end
    end
    table.sort(prioritized, function(a, b)
        return (tonumber(a.id) or 0) > (tonumber(b.id) or 0)
    end)
    table.sort(others, function(a, b)
        return (tonumber(a.id) or 0) > (tonumber(b.id) or 0)
    end)
    local picked = {}
    for _, z in ipairs(prioritized) do
        if #picked < limit then
            table.insert(picked, z)
        end
    end
    for _, z in ipairs(others) do
        if #picked < limit then
            table.insert(picked, z)
        end
    end

    local rows = {}
    for _, z in ipairs(picked) do
        local okSafe, isSafe = pcall(CombatService.isZoneSafe, z)
        local safeFlag = okSafe and isSafe == true
        local zoneFs = tonumber(z.fs) or 0
        local zoneBt = (tonumber(z.bt) or 0) > 0 and tonumber(z.bt) or (tonumber(z.tp) or 0)
        local zonePp = tonumber(z.pp) or 0
        local btRatio = (zoneFs > 0) and (bt / zoneFs) or ((zoneBt > 0) and (bt / zoneBt) or 10)
        local ppRatio = (zonePp > 0) and (pp / zonePp) or ((zoneBt > 0) and (fs / zoneBt) or 10)
        local shortName = Telemetry.shortenZoneLabel(tostring(z.monsterName or z.name or ("Zone " .. tostring(z.id))))
        if #shortName > 11 then
            shortName = string.sub(shortName, 1, 11)
        end
        local rightTxt = "LOCKED"
        local col = "danger"
        local pct = math.clamp(math.floor(math.min(btRatio, ppRatio) * 100), 5, 95)
        if safeFlag then
            rightTxt = "SAFE"
            col = "active"
            pct = 100
        elseif ppRatio >= 1.0 or (zoneBt > 0 and fs > zoneBt) then
            rightTxt = "SNIPER"
            col = "gold"
            pct = math.clamp(math.floor(math.min(95, (btRatio / 10) * 55 + 35)), 25, 95)
        end
        table.insert(rows, {
            left = "Z" .. tostring(z.id) .. " " .. shortName,
            mid = string.format("BT %sx | PP %sx", State.formatNumber(btRatio), State.formatNumber(ppRatio)),
            right = rightTxt,
            pct = pct,
            color = col,
        })
    end
    return rows
end

-- --- Survival Tab Telemetry ---
function Telemetry.getSurvivalKpiCells()
    local dk = (type(State.getDeltaKeyStatus) == "function") and State.getDeltaKeyStatus(false) or {}
    local dkState = tostring(dk.state or "UNTRACKED")
    local dkCol = "muted"
    if dk.locked == true then
        dkCol = "danger"
    elseif dkState == "WARNING" then
        dkCol = "gold"
    elseif dkState == "ARMED" then
        dkCol = "active"
    end

    local pDodge = tonumber(State.proxDodgeCount) or 0
    local uDodge = tonumber(State.uiDodgeCount) or 0
    local mDodge = tonumber(State.mobDodgeCount) or 0
    local totDodge = pDodge + uDodge + mDodge

    local deaths = tonumber(State.deaths) or 0
    local grief = tonumber(State.griefDeaths) or 0

    local plrCount = 0
    pcall(function()
        plrCount = #Players:GetPlayers()
    end)
    local okPs, psInfo = pcall(TrainService.getPrivateServerInfo, false)
    local isPriv = okPs and type(psInfo) == "table" and psInfo.isReserved == true
    local srvType = isPriv and "Private" or "Public"

    return {
        {
            label = "DELTA KEY",
            value = tostring(dk.shortText or "Untracked"),
            sub = "[" .. dkState .. "]",
            color = dkCol,
        },
        {
            label = "DODGES",
            value = tostring(totDodge),
            sub = string.format("P:%d / U:%d / M:%d", pDodge, uDodge, mDodge),
            color = totDodge > 0 and "blitz" or "muted",
        },
        {
            label = "DEATHS",
            value = tostring(deaths),
            sub = tostring(grief) .. " grief",
            color = deaths > 0 and "danger" or "active",
        },
        {
            label = "SERVER",
            value = tostring(plrCount) .. " plrs",
            sub = srvType,
            color = isPriv and "active" or "info",
        },
    }
end

function Telemetry.getRecentDefeatRows(maxRows)
    local limit = tonumber(maxRows) or 4
    local ok, list = pcall(KillLogService.getRecentDefeats, limit)
    if not ok or type(list) ~= "table" or #list == 0 then
        return {
            {
                left = "No recent defeats",
                mid = "Clean",
                right = "0m",
                color = "active",
            },
        }
    end
    local rows = {}
    for _, r in ipairs(list) do
        if type(r) == "table" then
            local lost = tonumber(r.aliveLostMin) or 0
            local lostTxt = (lost >= 1000) and ("-" .. State.formatNumber(lost) .. "m") or string.format("-%.0fm", lost)
            local isAfk = r.isAfk == true
            table.insert(rows, {
                left = tostring(r.name or r.cause or "Unknown"),
                mid = string.format("x%d %s", tonumber(r.count) or 0, isAfk and "AFK" or "Live"),
                right = lostTxt,
                color = isAfk and "gold" or "danger",
            })
        end
    end
    if #rows == 0 then
        return {
            {
                left = "No recent defeats",
                mid = "Clean",
                right = "0m",
                color = "active",
            },
        }
    end
    return rows
end

-- --- Progression Tab Telemetry ---
function Telemetry.getProgressionKpiCells()
    local curNo = tonumber(State.getStat("MainQuestNo")) or 0
    local okMq, mqTargets = pcall(QuestService.getMainQuestTargets)
    local mqVal = "#" .. tostring(curNo)
    local mqSub = "Syncing"
    local mqCol = "muted"
    if okMq and type(mqTargets) == "table" and #mqTargets > 0 then
        local sumPct = 0
        for _, t in ipairs(mqTargets) do
            local req = math.max(1, tonumber(t.req) or 1)
            sumPct = sumPct + math.clamp(((tonumber(t.current) or 0) / req) * 100, 0, 100)
        end
        local avgPct = sumPct / #mqTargets
        mqVal = string.format("#%d", curNo + 1)
        mqSub = string.format("%.0f%% ready", avgPct)
        mqCol = avgPct >= 100 and "active" or "gold"
    else
        local okQds, qds = pcall(Registry.getQuestDataStatus)
        if okQds and type(qds) == "table" and qds.questInfoLoaded == true and curNo > 0 then
            mqVal = string.format("#%d Done", curNo)
            mqSub = "All Complete"
            mqCol = "active"
        end
    end

    local okSum, pSum = pcall(QuestService.getPeriodicFilterSummary)
    local promo = "Fallback"
    local dSkip = 0
    local wSkip = 0
    if okSum and type(pSum) == "table" then
        if type(pSum.promotedDailyKey) == "string" and #pSum.promotedDailyKey > 0 then
            promo = pSum.promotedDailyKey
        end
        dSkip = tonumber(pSum.dailySkipped) or 0
        wSkip = tonumber(pSum.weeklySkipped) or 0
    end

    local tokens = tonumber(State.getStat("Tokens")) or 0
    local tokMin = (type(State.getRankTokenPerMin) == "function" and tonumber(State.getRankTokenPerMin())) or 0

    local tc = (type(State.getTimeCoinInfo) == "function" and State.getTimeCoinInfo()) or {}
    local coins = tonumber(tc.coins) or 0
    local x2 = type(tc.x2SkillSpeed) == "table" and tc.x2SkillSpeed or {}
    local targetPrice = ((tonumber(x2.price) or 0) > 0) and tonumber(x2.price) or 799
    local tcVal = (x2.owned == true) and "x2 OWNED" or string.format("%s/%s", State.formatNumber(coins), State.formatNumber(targetPrice))
    local tcCol = (x2.owned == true) and "active" or ((coins >= targetPrice) and "blitz" or "info")

    return {
        {
            label = "MAIN QUEST",
            value = mqVal,
            sub = mqSub,
            color = mqCol,
        },
        {
            label = "PERIODIC",
            value = promo,
            sub = string.format("D:%d W:%d skip", dSkip, wSkip),
            color = (promo ~= "Fallback") and "active" or "gold",
        },
        {
            label = "TOKENS",
            value = State.formatNumber(tokens),
            sub = tokMin > 0 and ("+" .. State.formatNumber(tokMin) .. "/m") or "Measuring",
            color = "gold",
        },
        {
            label = "TIME COINS",
            value = tcVal,
            sub = string.format("+%d TC/hr", tonumber(tc.coinsPerHour) or 0),
            color = tcCol,
        },
    }
end

function Telemetry.getPeriodicQuestRows(maxRows)
    local limit = tonumber(maxRows) or 6
    local okSum, pSum = pcall(QuestService.getPeriodicFilterSummary)
    local promotedKey = (okSum and type(pSum) == "table" and type(pSum.promotedDailyKey) == "string") and pSum.promotedDailyKey or ""
    local okD, daily = pcall(QuestService.getDailyQuestTargets)
    local okW, weekly = pcall(QuestService.getWeeklyQuestTargets)
    local merged = {}

    local function pushList(list, prefix, isDaily)
        if type(list) ~= "table" then
            return
        end
        for _, q in ipairs(list) do
            if type(q) == "table" then
                local qKey = tostring(q.questKey or q.name or "?")
                local status = "SKIP"
                local col = "muted"
                local rank = 4
                if q.kind == "alive" or q.rateSource == "alive_timer" then
                    status = "ALIVE"
                    col = "gold"
                    rank = 3
                elseif isDaily and promotedKey ~= "" and qKey == promotedKey then
                    status = "PROMO"
                    col = "active"
                    rank = 1
                elseif q.met == true then
                    status = "DONE"
                    col = "active"
                    rank = 5
                elseif q.eligible == true then
                    status = "ELIG"
                    col = "active"
                    rank = 2
                end
                local etaSec = tonumber(q.etaSec) or math.huge
                local rightTxt = (etaSec >= 0 and etaSec < math.huge and Theme.isFiniteNum(etaSec))
                    and State.formatDuration(etaSec)
                    or "Inf"
                local cur = tonumber(q.current) or 0
                local req = tonumber(q.req) or 0
                table.insert(merged, {
                    _rank = rank,
                    left = prefix .. qKey,
                    mid = status,
                    right = rightTxt,
                    sub = string.format("%s / %s", State.formatNumber(cur), State.formatNumber(req)),
                    pct = math.clamp(tonumber(q.readinessPct) or 0, 0, 100),
                    color = col,
                })
            end
        end
    end

    if okD then
        pushList(daily, "[D] ", true)
    end
    if okW then
        pushList(weekly, "[W] ", false)
    end
    if #merged == 0 then
        return {
            {
                left = "NO QUESTS",
                mid = "SYNC",
                right = "--",
                sub = "Waiting for periodic data",
                pct = 0,
                color = "muted",
            },
        }
    end
    table.sort(merged, function(a, b)
        if a._rank ~= b._rank then
            return a._rank < b._rank
        end
        return a.pct > b.pct
    end)
    local out = {}
    for i = 1, math.min(limit, #merged) do
        out[i] = merged[i]
    end
    return out
end

function Telemetry.getMultiplierMatrixRows()
    local tokens = tonumber(State.getStat("Tokens")) or 0
    local rows = {}
    for _, code in ipairs(STAT_CODES) do
        local okUp, price, nextMulti = pcall(UpgradeService.getUpgradeInfo, code)
        local p = (okUp and tonumber(price)) or 0
        local nm = (okUp and tonumber(nextMulti)) or 0
        local curMulti = tonumber(State.getMultiplier(code)) or 1
        local affordable = (p > 0 and tokens >= p)
        local pct = (p > 0) and math.clamp((tokens / p) * 100, 0, 100) or 100
        table.insert(rows, {
            code = code,
            left = code,
            mid = (p > 0) and string.format("x%s -> x%s", State.formatNumber(curMulti), State.formatNumber(nm)) or string.format("x%s", State.formatNumber(curMulti)),
            right = (p > 0) and State.formatNumber(p) or "MAX",
            sub = (p <= 0 and "Max Tier") or (affordable and "READY (Tap to Buy)" or string.format("%.0f%% funded", pct)),
            pct = pct,
            color = (p <= 0 or affordable) and "active" or "gold",
        })
    end
    return rows
end

-- --- System Tab Telemetry ---
function Telemetry.getSystemKpiCells()
    local perf = Watcher.getPerfSnapshot() or {}
    local fps = math.floor(tonumber(perf.fps) or 0)
    local ram = math.floor(tonumber(perf.ramMB) or 0)
    local ws = math.floor(tonumber(perf.workspaceChildren) or 0)
    local elapsedMin = math.max(1 / 60, (os.clock() - (State.startedAt or os.clock())) / 60)
    local remRate = math.floor((tonumber(State.remoteCount) or 0) / elapsedMin)
    local hookOk = (State.rejoinHookActive == true)
    local pStats = PerfService.getStats() or {}

    return {
        {
            label = "LIVE FPS",
            value = tostring(fps) .. " FPS",
            sub = (fps >= 45 and "Healthy") or (fps >= 25 and "Moderate") or "Low FPS",
            color = (fps >= 45 and "active") or (fps >= 25 and "gold") or "danger",
        },
        {
            label = "MEMORY",
            value = tostring(ram) .. " MB",
            sub = tostring(ws) .. " ws",
            color = (ram < 1500 and "active") or (ram < 2200 and "gold") or "danger",
        },
        {
            label = "REMOTES",
            value = tostring(remRate) .. "/m",
            sub = hookOk and "Hook: OK" or "Hook: FB",
            color = hookOk and "info" or "gold",
        },
        {
            label = "VFX PURGED",
            value = tostring(tonumber(pStats.nukedCount) or 0),
            sub = tostring(tonumber(pStats.staleEffectsPurged) or 0) .. " stale",
            color = "blitz",
        },
    }
end

function Telemetry.getSystemPerfSeries(metricId)
    local id = string.upper(tostring(metricId or "FPS"))
    local perf = Watcher.getPerfSnapshot() or {}
    local okHist, hist = pcall(Watcher.getTrendHistory)
    local entries = (okHist and type(hist) == "table") and hist or {}
    local startIdx = math.max(1, #entries - 13)
    local series = {}

    if id == "RAM" then
        local ram = math.floor(tonumber(perf.ramMB) or 0)
        for i = startIdx, #entries do
            table.insert(series, math.max(0, tonumber(entries[i].ramMB) or 0))
        end
        table.insert(series, ram)
        return {
            value = ram,
            readout = tostring(ram) .. " MB",
            color = (ram < 1500 and "info") or (ram < 2200 and "gold") or "danger",
            title = "Memory (MB)",
            series = series,
        }
    end
    if id == "FX" then
        local fxCount = 0
        pcall(function()
            local fx = Workspace:FindFirstChild("Effects")
            if fx then
                fxCount = #fx:GetChildren()
            end
        end)
        for i = startIdx, #entries do
            table.insert(series, math.max(0, tonumber(entries[i].effectsCount) or 0))
        end
        table.insert(series, fxCount)
        return {
            value = fxCount,
            readout = tostring(fxCount) .. " fx",
            color = (fxCount < 40 and "active") or (fxCount < 120 and "gold") or "danger",
            title = "Effects Count",
            series = series,
        }
    end

    local fps = math.floor(tonumber(perf.fps) or 0)
    for i = startIdx, #entries do
        table.insert(series, math.max(0, tonumber(entries[i].fps) or 0))
    end
    table.insert(series, fps)
    return {
        value = fps,
        readout = tostring(fps) .. " FPS",
        color = (fps >= 45 and "active") or (fps >= 25 and "gold") or "danger",
        title = "FPS History",
        series = series,
    }
end

function Telemetry.getLoopLatencyRows(maxRows)
    local limit = tonumber(maxRows) or 6
    local perf = Watcher.getPerfSnapshot() or {}
    local buckets = type(perf.buckets) == "table" and perf.buckets or {}
    local items = {}
    for name, b in pairs(buckets) do
        if type(b) == "table" then
            table.insert(items, {
                name = tostring(name),
                avgMs = tonumber(b.avgMs) or 0,
                maxMs = tonumber(b.maxMs) or 0,
            })
        end
    end
    if #items == 0 then
        return {
            {
                left = "profiler",
                mid = "0.00ms avg",
                right = "0.0ms max",
                pct = 2,
                color = "muted",
            },
        }
    end
    table.sort(items, function(a, b)
        return a.avgMs > b.avgMs
    end)
    local rows = {}
    for i = 1, math.min(limit, #items) do
        local it = items[i]
        table.insert(rows, {
            left = it.name,
            mid = string.format("%.2fms avg", it.avgMs),
            right = string.format("%.1fms max", it.maxMs),
            pct = math.clamp((it.avgMs / 16.6) * 100, 2, 100),
            color = (it.avgMs < 2.0 and "active") or (it.avgMs < 8.0 and "gold") or "danger",
        })
    end
    return rows
end

return Telemetry
