-- --- Modules ---
local Config = require("config")
local Registry = require("registry")
local State = require("state")
local Watcher = require("watcher")
local GearService = require("services/gear_service")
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

return Telemetry
