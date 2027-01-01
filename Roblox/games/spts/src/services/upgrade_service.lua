-- --- Services ---
local ReplicatedStorage = game:GetService("ReplicatedStorage")

-- --- Modules ---
local Config = require("config")
local Registry = require("registry")
local State = require("state")
local Watcher = require("watcher")

-- --- Constants ---
local STAT_CODES = { "FS", "BT", "PP", "MS", "JF" }
local VALID_STAT_SET = { FS = true, BT = true, PP = true, MS = true, JF = true }
local PRIORITY_KEYS = { "up_priority_1", "up_priority_2", "up_priority_3", "up_priority_4", "up_priority_5" }

-- --- Module ---
local UpgradeService = {}

local lastUpgradeAt = 0
local isUpgrading = false
local upgradeBackoffUntil = {}
local tcBuyState = {
    lastBuyAttemptAt = 0,
    lastStateRefreshAt = 0,
    lastEventGearAttemptAt = 0,
    lastItemBuyAt = {},
    buyInFlight = false,
}

-- --- Helpers ---
local function parseNumeric(val)
    if type(val) == "number" then
        return val
    end
    if type(val) == "string" then
        local direct = tonumber(val)
        if direct then
            return direct
        end
        return State.parseShorthand(val) or 0
    end
    return 0
end

local function isOrderedBuyMode(buyMode)
    return buyMode == "Priority Order" or buyMode == "Match Active Training" or buyMode == "Smart ROI (Min ETA)"
end

local function appendPriorityStats(allowed, seen)
    for _, pKey in ipairs(PRIORITY_KEYS) do
        local code = tostring(Config.get(pKey) or "None")
        if VALID_STAT_SET[code] and not seen[code] then
            seen[code] = true
            table.insert(allowed, code)
        end
    end
end

local function getPriorityWhitelist()
    local whitelist = {}
    for _, pKey in ipairs(PRIORITY_KEYS) do
        local code = tostring(Config.get(pKey) or "None")
        if VALID_STAT_SET[code] then
            whitelist[code] = true
        end
    end
    return whitelist
end

local function resolveLongTermFallback()
    local trMode = tostring(Config.get("tr_mode") or "")
    if trMode == "Quest Priority Auto" or trMode == "Main Quest Auto" or trMode == "Main Quest Only" then
        local okQ, qSvc = pcall(require, "services/quest_service")
        if okQ and type(qSvc) == "table" and type(qSvc.getUnderlyingLongTermStat) == "function" then
            local okStat, qStat, isRealQuest = pcall(qSvc.getUnderlyingLongTermStat)
            if okStat and VALID_STAT_SET[qStat] then
                return qStat, (isRealQuest == true)
            end
        end
    end
    if VALID_STAT_SET[State.lastLongTermTrainStat] then
        return State.lastLongTermTrainStat, true
    end
    return nil, false
end

local function getSteadyTokenRatePerSecSafe()
    local rate = (type(State.getSteadyTokenRatePerSec) == "function")
        and (tonumber(State.getSteadyTokenRatePerSec()) or 0)
        or 0
    if rate <= 0 and type(State.getRankTokenPerMin) == "function" then
        local rankRate = (tonumber(State.getRankTokenPerMin()) or 0) / 60
        if rankRate > 0 then
            rate = rankRate
        end
    end
    if rate <= 0 then
        local rates = State.getSessionRates()
        local sessRate = (type(rates) == "table" and tonumber(rates.Tokens) or 0) / 3600
        rate = (sessRate > 0) and sessRate or 0
    end
    if rate ~= rate or rate == math.huge or rate < 0 then
        return 0
    end
    return rate
end

local function estimateStatUpgradeSavedSec(statCode, price, nextMulti, lazyQuestSvc)
    if not VALID_STAT_SET[statCode] or (tonumber(price) or 0) <= 0 then
        return 0
    end
    local curMulti = tonumber(State.getMultiplier(statCode)) or 0
    local factor = (curMulti > 0 and (tonumber(nextMulti) or 0) > curMulti) and (nextMulti / curMulti) or 2
    if factor <= 1.01 then
        return 0
    end
    local baseEtaSec = 0
    if lazyQuestSvc and type(lazyQuestSvc.getActiveTrainingEta) == "function" then
        local okEta, etaInfo = pcall(lazyQuestSvc.getActiveTrainingEta, statCode)
        if okEta and type(etaInfo) == "table" and tostring(etaInfo.stat or "") == statCode then
            local v = tonumber(etaInfo.etaSec) or 0
            if v > 0 and v == v and v ~= math.huge then
                baseEtaSec = math.min(v, 86400 * 14)
            end
        end
    end
    if baseEtaSec <= 0 and type(Registry.getNextTrainingBreakpoint) == "function" then
        local okBp, bp = pcall(Registry.getNextTrainingBreakpoint, statCode)
        if okBp and type(bp) == "table" and (tonumber(bp.req) or 0) > 0 then
            local liveRate = (type(State.getRollingRatePerSec) == "function")
                and (tonumber(State.getRollingRatePerSec(statCode)) or 0)
                or 0
            if liveRate <= 0 and type(Registry.estimateStatRatePerSec) == "function" then
                local rawEst = Registry.estimateStatRatePerSec(statCode, { useColdEstimate = true })
                liveRate = tonumber(rawEst) or 0
            end
            if liveRate > 0 and type(Registry.estimatePiecewiseEta) == "function" then
                local targetVal = (tonumber(bp.req) or 0) * 2
                local okCur, pwCur = pcall(Registry.estimatePiecewiseEta, statCode, targetVal, liveRate)
                local okUp, pwUp = pcall(Registry.estimatePiecewiseEta, statCode, targetVal, liveRate * factor)
                if okCur and okUp and type(pwCur) == "number" and type(pwUp) == "number" and pwCur > pwUp then
                    return math.min(pwCur - pwUp, 86400 * 14)
                end
            end
            local rem = math.max(0, (tonumber(bp.req) or 0) - (tonumber(bp.current) or 0))
            if liveRate > 0 and rem > 0 then
                baseEtaSec = math.min(rem / liveRate, 86400 * 14)
            end
        end
    end
    if baseEtaSec <= 0 then
        return 0
    end
    return baseEtaSec * (1 - (1 / factor))
end

local function collectCliffCandidates(anchorStat)
    local out = {}
    local seen = {}
    if VALID_STAT_SET[anchorStat] then
        seen[anchorStat] = true
        table.insert(out, anchorStat)
    end
    appendPriorityStats(out, seen)
    for _, activeCode in ipairs({ State.activeTrainStat, State.activeTrainDualStat }) do
        if VALID_STAT_SET[activeCode] and not seen[activeCode] then
            seen[activeCode] = true
            table.insert(out, activeCode)
        end
    end
    return out
end

function UpgradeService.evaluateMultiBuyCliff(activeStat, candidates, tokens, reserve, tokenRatePerSec)
    local buyMode = tostring(Config.get("up_buy_mode") or "Match Active Training")
    if buyMode ~= "Smart ROI (Min ETA)" then
        return { decision = "HOLD_ACTIVE", detourStat = nil, reason = "mode_not_smart_roi" }
    end
    if Config.get("up_smart_detour_enabled") == false then
        return { decision = "HOLD_ACTIVE", detourStat = nil, reason = "smart_detour_disabled" }
    end
    local anchorStat = tostring(activeStat or "")
    if not VALID_STAT_SET[anchorStat] then
        return { decision = "HOLD_ACTIVE", detourStat = nil, reason = "no_anchor" }
    end
    local activePrice, activeNextMulti = UpgradeService.getUpgradeInfo(anchorStat)
    if activePrice <= 0 then
        return { decision = "HOLD_ACTIVE", detourStat = nil, reason = "anchor_max" }
    end
    local tok = tonumber(tokens)
    if tok == nil then
        tok = tonumber(State.getStat("Tokens")) or 0
    end
    local res = tonumber(reserve)
    if res == nil then
        res = math.max(0, tonumber(Config.get("up_token_reserve")) or 0)
    end
    if activePrice <= (tok - res) then
        return { decision = "HOLD_ACTIVE", detourStat = nil, reason = "anchor_affordable" }
    end
    local rate = tonumber(tokenRatePerSec)
    if rate == nil then
        rate = getSteadyTokenRatePerSecSafe()
    end
    local okQ, qSvc = pcall(require, "services/quest_service")
    local lazyQuestSvc = (okQ and type(qSvc) == "table") and qSvc or nil
    local periodicTargets = {}
    local activeQuestStats = {}
    if lazyQuestSvc then
        if type(lazyQuestSvc.getDailyQuestTargets) == "function" then
            local okDt, dt = pcall(lazyQuestSvc.getDailyQuestTargets)
            if okDt and type(dt) == "table" then
                for _, q in ipairs(dt) do
                    table.insert(periodicTargets, q)
                    if type(q) == "table" and q.kind == "stat" and q.met ~= true and q.eligible == true and VALID_STAT_SET[q.statCode] then
                        activeQuestStats[q.statCode] = true
                    end
                end
            end
        end
        if type(lazyQuestSvc.getWeeklyQuestTargets) == "function" then
            local okWt, wt = pcall(lazyQuestSvc.getWeeklyQuestTargets)
            if okWt and type(wt) == "table" then
                for _, q in ipairs(wt) do
                    table.insert(periodicTargets, q)
                    if type(q) == "table" and q.kind == "stat" and q.met ~= true and q.eligible == true and VALID_STAT_SET[q.statCode] then
                        activeQuestStats[q.statCode] = true
                    end
                end
            end
        end
    end
    local now = os.clock()
    local activeSavedSec = estimateStatUpgradeSavedSec(anchorStat, activePrice, activeNextMulti, lazyQuestSvc)
    local activeRoi = activeSavedSec / activePrice
    local pool = (type(candidates) == "table" and #candidates > 0) and candidates or collectCliffCandidates(anchorStat)
    local eligibleLoanPool = {}
    local best = nil
    for _, cand in ipairs(pool) do
        local code = (type(cand) == "table") and tostring(cand.code or "") or tostring(cand or "")
        if VALID_STAT_SET[code] and code ~= anchorStat and (upgradeBackoffUntil[code] or 0) <= now then
            table.insert(eligibleLoanPool, code)
            local isRelevant = (code == activeStat or code == State.activeTrainStat or code == State.activeTrainDualStat or activeQuestStats[code] == true)
            if isRelevant then
                local secPrice, secNextMulti = UpgradeService.getUpgradeInfo(code)
                if secPrice > 0 and (tok - secPrice) >= res and secPrice <= (activePrice * 0.25) then
                    local delaySec = (rate > 0) and (secPrice / rate) or math.huge
                    local secSavedSec = estimateStatUpgradeSavedSec(code, secPrice, secNextMulti, lazyQuestSvc)
                    local secRoi = secSavedSec / secPrice
                    if secSavedSec > 0 and secSavedSec >= (delaySec * 1.5) and secRoi > activeRoi then
                        if best == nil or secRoi > best.roi or (secRoi == best.roi and secSavedSec > best.savedSec) then
                            best = {
                                code = code,
                                roi = secRoi,
                                savedSec = secSavedSec,
                                delaySec = delaySec,
                            }
                        end
                    end
                end
            end
        end
    end
    if best ~= nil then
        return {
            decision = "DETOUR_BUY",
            detourStat = best.code,
            reason = string.format(
                "detour %s (saves %s >= 1.5x %s delay)",
                best.code,
                State.formatDuration(best.savedSec),
                State.formatDuration(best.delaySec)
            ),
        }
    end
    if Config.get("brain_domino_enabled") ~= false then
        local okB, brain = pcall(require, "services/brain_service")
        if okB and type(brain) == "table" and type(brain.evaluateQuestLoanUpgrade) == "function" then
            local loan = brain.evaluateQuestLoanUpgrade(
                anchorStat,
                activePrice,
                eligibleLoanPool,
                tok,
                res,
                rate,
                periodicTargets,
                UpgradeService.getUpgradeInfo
            )
            if type(loan) == "table" and loan.decision == "QUEST_LOAN_BUY" and VALID_STAT_SET[loan.detourStat] then
                return {
                    decision = "DETOUR_BUY",
                    detourStat = loan.detourStat,
                    reason = loan.reason,
                    isQuestLoan = true,
                }
            end
        end
    end
    return {
        decision = "HOLD_ACTIVE",
        detourStat = nil,
        reason = "hold_" .. anchorStat,
    }
end

-- --- Inspection ---
function UpgradeService.getUpgradeInfo(statCode)
    local bd = (type(State.getMultiplierBreakdown) == "function")
        and State.getMultiplierBreakdown(statCode)
        or nil
    if type(bd) ~= "table" then
        return 0, 0, nil
    end
    if bd.isMaxed then
        return 0, 0, bd
    end
    return bd.remainingPrice, bd.nextMulti, bd
end

function UpgradeService.getButtonLabel(statCode)
    local price, nextMulti = UpgradeService.getUpgradeInfo(statCode)
    if price > 0 and nextMulti > 0 then
        return string.format("%s x%s (%s)", statCode, State.formatNumber(nextMulti), State.formatNumber(price))
    elseif price > 0 then
        return string.format("%s (%s)", statCode, State.formatNumber(price))
    end
    return string.format("%s: MAX", statCode)
end

function UpgradeService.getAllowedStats()
    local buyMode = tostring(Config.get("up_buy_mode") or "Match Active Training")
    local allowed = {}
    if buyMode == "Match Active Training" then
        local seen = {}
        local whitelist = getPriorityWhitelist()
        local primary, dual, trainReason, longTerm = State.getRecentTrainStats(20)
        local longTermIsQuest = VALID_STAT_SET[longTerm] == true
        if not VALID_STAT_SET[longTerm] then
            longTerm, longTermIsQuest = resolveLongTermFallback()
        end
        local syncLabel = "Idle->Priority"
        local isShortQuest = (trainReason == "priority_daily" or trainReason == "priority_weekly")
        if isShortQuest and longTermIsQuest == true and VALID_STAT_SET[longTerm] and whitelist[longTerm] and longTerm ~= primary then
            local ltPrice = UpgradeService.getUpgradeInfo(longTerm)
            if ltPrice > 0 then
                seen[longTerm] = true
                table.insert(allowed, longTerm)
                syncLabel = string.format("%s(ShortQ)->%s", tostring(primary or "?"), longTerm)
                if Config.get("up_strict_priority") ~= true then
                    appendPriorityStats(allowed, seen)
                end
            else
                syncLabel = string.format("%s(ShortQ)->%s(MAX)->Priority", tostring(primary or "?"), longTerm)
                appendPriorityStats(allowed, seen)
            end
        elseif VALID_STAT_SET[primary] then
            if whitelist[primary] then
                local primaryPrice = UpgradeService.getUpgradeInfo(primary)
                local dualPrice = (VALID_STAT_SET[dual] and whitelist[dual]) and UpgradeService.getUpgradeInfo(dual) or 0
                if primaryPrice > 0 then
                    seen[primary] = true
                    table.insert(allowed, primary)
                end
                if VALID_STAT_SET[dual] and whitelist[dual] and not seen[dual] and dualPrice > 0 then
                    seen[dual] = true
                    table.insert(allowed, dual)
                    syncLabel = (primaryPrice > 0) and (primary .. "+" .. dual) or dual
                elseif primaryPrice > 0 then
                    syncLabel = primary
                else
                    syncLabel = primary .. "(MAX)->Priority"
                end
                if Config.get("up_strict_priority") ~= true or #allowed == 0 then
                    appendPriorityStats(allowed, seen)
                end
            else
                syncLabel = primary .. "(Skip)->Priority"
                appendPriorityStats(allowed, seen)
            end
        elseif VALID_STAT_SET[longTerm] and whitelist[longTerm] then
            local ltPrice = UpgradeService.getUpgradeInfo(longTerm)
            if ltPrice > 0 then
                seen[longTerm] = true
                table.insert(allowed, longTerm)
                syncLabel = "LongTerm->" .. longTerm
                if Config.get("up_strict_priority") ~= true then
                    appendPriorityStats(allowed, seen)
                end
            else
                syncLabel = longTerm .. "(MAX)->Priority"
                appendPriorityStats(allowed, seen)
            end
        else
            appendPriorityStats(allowed, seen)
        end
        return allowed, buyMode, syncLabel
    end
    if buyMode == "Smart ROI (Min ETA)" then
        local seen = {}
        local primary, dual, trainReason, longTerm = State.getRecentTrainStats(20)
        local longTermIsQuest = VALID_STAT_SET[longTerm] == true
        if not VALID_STAT_SET[longTerm] then
            longTerm, longTermIsQuest = resolveLongTermFallback()
        end
        local isShortQuest = (trainReason == "priority_daily" or trainReason == "priority_weekly")
        local divertShortQuest = isShortQuest and longTermIsQuest == true and VALID_STAT_SET[longTerm] and longTerm ~= primary
        local anchorPrimary = divertShortQuest and longTerm or primary
        local syncLabel = "ROI"
        if divertShortQuest and syncLabel == "ROI" then
            syncLabel = string.format("%s(ShortQ)->%s", tostring(primary or "?"), longTerm)
        end
        if (not VALID_STAT_SET[primary]) and VALID_STAT_SET[longTerm] and syncLabel == "ROI" then
            syncLabel = "LongTerm->" .. longTerm
        end
        if (trainReason == "zone_push" or trainReason == "breakpoint_push" or trainReason == "breakpoint_snipe") and VALID_STAT_SET[primary] then
            local pushPrice = UpgradeService.getUpgradeInfo(primary)
            if pushPrice > 0 then
                seen[primary] = true
                table.insert(allowed, primary)
                syncLabel = ((trainReason == "breakpoint_push" or trainReason == "breakpoint_snipe") and "Breakpoint->" or "ZonePush->") .. primary
            end
        end
        local candidates = {}
        local candSeen = {}
        for _, pKey in ipairs(PRIORITY_KEYS) do
            local code = tostring(Config.get(pKey) or "None")
            if VALID_STAT_SET[code] and not candSeen[code] then
                candSeen[code] = true
                table.insert(candidates, code)
            end
        end
        for _, activeCode in ipairs({ State.activeTrainStat, State.activeTrainDualStat, primary, dual, longTerm }) do
            if VALID_STAT_SET[activeCode] and not candSeen[activeCode] then
                candSeen[activeCode] = true
                table.insert(candidates, activeCode)
            end
        end
        local lazyQuestSvc = nil
        local questSvcChecked = false
        local function getQuestEtaSec(statCode)
            if not questSvcChecked then
                questSvcChecked = true
                local okQ, qSvc = pcall(require, "services/quest_service")
                if okQ and type(qSvc) == "table" and type(qSvc.getActiveTrainingEta) == "function" then
                    lazyQuestSvc = qSvc
                end
            end
            if lazyQuestSvc then
                local okEta, etaInfo = pcall(lazyQuestSvc.getActiveTrainingEta, statCode)
                if okEta and type(etaInfo) == "table" and tostring(etaInfo.stat or "") == tostring(statCode) then
                    local etaVal = tonumber(etaInfo.etaSec) or 0
                    if etaVal > 0 and etaVal == etaVal and etaVal ~= math.huge then
                        return etaVal
                    end
                end
            end
            return nil
        end
        local scored = {}
        for idx, code in ipairs(candidates) do
            if VALID_STAT_SET[code] and not seen[code] then
                seen[code] = true
                local price, nextMulti = UpgradeService.getUpgradeInfo(code)
                if price > 0 then
                    local curMulti = tonumber(State.getMultiplier(code)) or 0
                    local factor = (curMulti > 0 and nextMulti > curMulti) and (nextMulti / curMulti) or 2
                    local activeTier = 0
                    if code == anchorPrimary or code == dual then
                        activeTier = 2
                    elseif (longTermIsQuest == true or not VALID_STAT_SET[primary]) and code == longTerm then
                        activeTier = 1
                    elseif divertShortQuest and code == primary and (code == "FS" or code == "BT" or code == "PP") then
                        activeTier = 1
                    end
                    local activeBoost = 1.0
                    if code == anchorPrimary then
                        activeBoost = 4.0
                    elseif code == dual then
                        activeBoost = 3.0
                    elseif (longTermIsQuest == true or not VALID_STAT_SET[primary]) and code == longTerm then
                        activeBoost = 2.5
                    elseif divertShortQuest and code == primary and (code == "FS" or code == "BT" or code == "PP") then
                        activeBoost = 2.0
                    end
                    local bpBoost = 1.0
                    local bp = (type(Registry.getNextTrainingBreakpoint) == "function")
                        and Registry.getNextTrainingBreakpoint(code)
                        or nil
                    local questEta = getQuestEtaSec(code)
                    local hasShortQuestEta = (questEta ~= nil and questEta > 0 and questEta < 3600)
                    local baseEtaSec = 3600
                    local hasHigherBp = (type(bp) == "table" and (tonumber(bp.jumpMult) or 1) >= 2)
                    if hasShortQuestEta then
                        baseEtaSec = questEta
                    elseif not hasHigherBp then
                        if questEta and questEta > 0 then
                            baseEtaSec = math.min(questEta, 86400 * 14)
                        end
                    end
                    local etaSavedSec = baseEtaSec * (1 - (1 / math.max(factor, 1.01)))
                    if hasHigherBp and not hasShortQuestEta then
                        local usedPiecewise = false
                        if activeTier >= 2 then
                            local liveRate = (type(State.getRollingRatePerSec) == "function")
                                and (tonumber(State.getRollingRatePerSec(code)) or 0)
                                or 0
                            if liveRate <= 0 then
                                local sessRates = (type(State.getSessionRates) == "function") and State.getSessionRates() or nil
                                liveRate = (type(sessRates) == "table" and (tonumber(sessRates[code]) or 0) / 3600) or 0
                            end
                            if liveRate > 0 and type(Registry.estimatePiecewiseEta) == "function" then
                                local targetVal = (tonumber(bp.req) or 0) * 2
                                local pwCur = Registry.estimatePiecewiseEta(code, targetVal, liveRate)
                                local pwUp = Registry.estimatePiecewiseEta(code, targetVal, liveRate * factor)
                                if pwCur and pwUp and pwCur > pwUp then
                                    etaSavedSec = math.min(pwCur - pwUp, 86400 * 14)
                                    usedPiecewise = true
                                end
                            end
                        end
                        if not usedPiecewise and (tonumber(bp.progressPct) or 0) >= 35 then
                            bpBoost = 1 + math.min(math.log10(bp.jumpMult) * 1.5, 2.5) * math.clamp((bp.progressPct - 30) / 70, 0.15, 1.0)
                        end
                    end
                    local roiScore = (etaSavedSec * activeBoost * bpBoost) / math.max(price, 1)
                    table.insert(scored, { code = code, activeTier = activeTier, score = roiScore, order = idx })
                end
            end
        end
        table.sort(scored, function(a, b)
            if a.activeTier ~= b.activeTier then
                return a.activeTier > b.activeTier
            end
            if a.score ~= b.score then
                return a.score > b.score
            end
            return a.order < b.order
        end)
        for _, item in ipairs(scored) do
            table.insert(allowed, item.code)
        end
        local allowSmartDetour = (Config.get("up_smart_detour_enabled") ~= false)
        if allowSmartDetour and #allowed > 1 then
            local cliff = UpgradeService.evaluateMultiBuyCliff(
                allowed[1],
                allowed,
                tonumber(State.getStat("Tokens")) or 0,
                math.max(0, tonumber(Config.get("up_token_reserve")) or 0),
                getSteadyTokenRatePerSecSafe()
            )
            if type(cliff) == "table" and cliff.decision == "DETOUR_BUY" and VALID_STAT_SET[cliff.detourStat] and cliff.detourStat ~= allowed[1] then
                for i = #allowed, 1, -1 do
                    if allowed[i] == cliff.detourStat then
                        table.remove(allowed, i)
                    end
                end
                table.insert(allowed, 1, cliff.detourStat)
                syncLabel = "CliffDetour->" .. cliff.detourStat
            end
        end
        return allowed, buyMode, syncLabel
    end
    if buyMode == "Priority Order" then
        appendPriorityStats(allowed, {})
        return allowed, buyMode, nil
    end

    local enabledMap = Config.get("up_multi_stats")
    if type(enabledMap) == "table" then
        for _, code in ipairs(STAT_CODES) do
            if enabledMap[code] == true then
                table.insert(allowed, code)
            end
        end
    end
    if #allowed == 0 then
        allowed = { "FS", "BT", "PP" }
        if type(enabledMap) == "table" and next(enabledMap) == nil then
            Config.set("up_multi_stats", { FS = true, BT = true, PP = true, MS = false, JF = false })
        end
    end
    return allowed, buyMode, nil
end

function UpgradeService.getAutoStatusText()
    local enabled = Config.get("up_auto_multi") == true
    local allowed, buyMode, syncLabel = UpgradeService.getAllowedStats()
    local tokens = State.getStat("Tokens")
    local reserve = tonumber(Config.get("up_token_reserve")) or 0
    local strict = Config.get("up_strict_priority") == true
    local isSyncMode = buyMode == "Match Active Training"
    local isRoiMode = buyMode == "Smart ROI (Min ETA)"
    local isOrdered = isOrderedBuyMode(buyMode)

    local prefix
    if isSyncMode then
        local syncText = syncLabel or "Idle->Priority"
        local modeTag
        if syncText == "Idle->Priority" then
            modeTag = strict and "Sync: Idle -> Priority | Strict" or "Sync: Idle -> Priority"
        elseif strict then
            modeTag = string.format("Sync: %s | Strict", syncText)
        else
            modeTag = string.format("Sync: %s -> Priority", syncText)
        end
        prefix = string.format("Auto-Buy [%s]:", modeTag)
    elseif isRoiMode then
        local roiTag = syncLabel and syncLabel ~= "ROI" and ("Smart ROI: " .. syncLabel) or "Smart ROI"
        local modeTag = strict and (roiTag .. " | Strict") or (roiTag .. " | Flexible")
        prefix = string.format("Auto-Buy [%s]:", modeTag)
    else
        local modeTag = buyMode == "Priority Order" and (strict and "Priority (Strict)" or "Priority (Flexible)") or "Cheapest First"
        if not enabled then
            return string.format("Auto-Buy: OFF | Mode: %s | Tokens: %s", modeTag, State.formatNumber(tokens))
        end
        prefix = string.format("Auto-Buy: ON (%s) |", modeTag)
    end

    if not enabled then
        return string.format("%s OFF | Tokens: %s", prefix, State.formatNumber(tokens))
    end
    if #allowed == 0 then
        return string.format("%s No stats enabled", prefix)
    end
    local nextTarget = nil
    local nextPrice = 0
    if isOrdered then
        local firstTarget, firstPrice = nil, 0
        for _, code in ipairs(allowed) do
            local p = UpgradeService.getUpgradeInfo(code)
            if p > 0 then
                if not firstTarget then
                    firstTarget = code
                    firstPrice = p
                end
                if (tokens - p) >= reserve or strict then
                    nextTarget = code
                    nextPrice = p
                    break
                end
            end
        end
        if not nextTarget then
            nextTarget = firstTarget
            nextPrice = firstPrice
        end
    else
        local bestP = math.huge
        for _, code in ipairs(allowed) do
            local p = UpgradeService.getUpgradeInfo(code)
            if p > 0 and p < bestP then
                bestP = p
                nextTarget = code
                nextPrice = p
            end
        end
    end
    if not nextTarget then
        return string.format("%s All MAX | Tokens: %s", prefix, State.formatNumber(tokens))
    end
    local stateStr = (tokens - nextPrice) >= reserve and "Ready" or "Saving"
    return string.format(
        "%s Next: %s (%s) | %s (%s Tokens)",
        prefix,
        nextTarget,
        State.formatNumber(nextPrice),
        stateStr,
        State.formatNumber(tokens)
    )
end

function UpgradeService.getTokenRoiInfo(activeStat, activeEta)
    local stat = tostring(activeStat or State.activeTrainStat or resolveLongTermFallback() or Config.get("tr_stat") or "PP")
    if not VALID_STAT_SET[stat] then
        stat = "PP"
    end
    local nextPrice, nextMulti, bd = UpgradeService.getUpgradeInfo(stat)
    local paid = (type(bd) == "table" and tonumber(bd.paid)) or 0
    local fullPrice = (type(bd) == "table" and tonumber(bd.fullPrice)) or nextPrice
    local remainingPrice = (type(bd) == "table" and tonumber(bd.remainingPrice)) or nextPrice
    local paidRatio = (type(bd) == "table" and tonumber(bd.paidRatio)) or 0
    local effectiveMulti = (type(bd) == "table" and tonumber(bd.effectiveMulti)) or (tonumber(State.getMultiplier(stat)) or 1)
    local baseMulti = (type(bd) == "table" and tonumber(bd.base)) or effectiveMulti
    local marginalSpeedPerToken = (nextMulti > baseMulti and fullPrice > 0)
        and ((nextMulti - baseMulti) / math.max(1, effectiveMulti * fullPrice))
        or 0
    local currentTokens = tonumber(State.getStat("Tokens")) or 0
    local reserve = math.max(0, tonumber(Config.get("up_token_reserve")) or 0)
    local neededTokens = nextPrice + reserve
    local canAfford = (nextPrice > 0) and ((currentTokens - nextPrice) >= reserve)
    local steadyRate = (type(State.getSteadyTokenRatePerSec) == "function")
        and (tonumber(State.getSteadyTokenRatePerSec()) or 0)
        or 0
    local tokensRatePerSec = (steadyRate > 0) and steadyRate or getSteadyTokenRatePerSecSafe()
    local tokensEtaSec = nil
    if nextPrice > 0 then
        if canAfford then
            tokensEtaSec = 0
        elseif tokensRatePerSec > 0 then
            tokensEtaSec = math.max(0, (neededTokens - currentTokens) / tokensRatePerSec)
        end
    end

    local etaStatMatch = type(activeEta) == "table" and (activeEta.stat == nil or tostring(activeEta.stat) == stat)
    local etaSec = (etaStatMatch and tonumber(activeEta.etaSec)) or nil
    local etaSavedSec = nil
    local effectiveEtaSec = nil
    if etaSec and etaSec > 0 and etaSec < math.huge and nextPrice > 0 then
        local curMulti = tonumber(State.getMultiplier(stat)) or 0
        local factor = 2
        if curMulti > 0 and nextMulti > curMulti then
            factor = nextMulti / curMulti
        elseif nextMulti > 1 and nextMulti <= 4 then
            factor = nextMulti
        end
        if factor > 1 and tokensEtaSec ~= nil then
            local compSec = nil
            local activeRate = (type(activeEta) == "table" and tonumber(activeEta.ratePerSec)) or 0
            if activeRate > 0 and type(Registry.estimatePiecewiseEtaWithBoost) == "function" then
                local absTarget = tonumber(activeEta.absTargetVal)
                    or ((tonumber(State.getStat(stat)) or 0) + (tonumber(activeEta.remaining) or 0))
                local okComp, resComp = pcall(
                    Registry.estimatePiecewiseEtaWithBoost,
                    stat,
                    absTarget,
                    activeRate,
                    math.max(0, tokensEtaSec),
                    factor
                )
                if okComp and type(resComp) == "number" and resComp >= 0 and resComp == resComp and resComp ~= math.huge then
                    compSec = resComp
                end
            end
            if compSec ~= nil then
                effectiveEtaSec = compSec
                etaSavedSec = math.max(0, etaSec - compSec)
            elseif tokensEtaSec <= 0 then
                effectiveEtaSec = etaSec / factor
                etaSavedSec = (effectiveEtaSec ~= nil and tokensEtaSec < etaSec) and math.max(0, etaSec - effectiveEtaSec) or 0
            elseif tokensEtaSec < etaSec then
                effectiveEtaSec = tokensEtaSec + ((etaSec - tokensEtaSec) / factor)
                etaSavedSec = (effectiveEtaSec ~= nil and tokensEtaSec < etaSec) and math.max(0, etaSec - effectiveEtaSec) or 0
            else
                effectiveEtaSec = etaSec
                etaSavedSec = 0
            end
        end
    end

    local tokTag = canAfford and " [READY]" or (tokensEtaSec and tokensEtaSec > 0 and (" | TokETA " .. State.formatDuration(tokensEtaSec)) or "")
    local effTag = (effectiveEtaSec and effectiveEtaSec > 0) and (" | EffETA " .. State.formatDuration(effectiveEtaSec)) or ""
    local summaryText
    if nextPrice <= 0 then
        summaryText = string.format("Next %s Multi: MAX", stat)
    elseif etaSavedSec ~= nil and etaSavedSec >= 60 then
        summaryText = string.format(
            "Next %s x%s (%s Tok) cuts ~%s%s%s",
            stat,
            State.formatNumber(nextMulti),
            State.formatNumber(nextPrice),
            State.formatDuration(etaSavedSec),
            effTag,
            tokTag
        )
    else
        summaryText = string.format(
            "Next %s x%s (%s Tok)%s",
            stat,
            State.formatNumber(nextMulti),
            State.formatNumber(nextPrice),
            tokTag
        )
    end

    local cliffEval = UpgradeService.evaluateMultiBuyCliff(
        stat,
        collectCliffCandidates(stat),
        currentTokens,
        reserve,
        tokensRatePerSec
    )

    return {
        stat = stat,
        nextPrice = nextPrice,
        nextMulti = nextMulti,
        paid = paid,
        fullPrice = fullPrice,
        remainingPrice = remainingPrice,
        paidRatio = paidRatio,
        effectiveMulti = effectiveMulti,
        marginalSpeedPerToken = marginalSpeedPerToken,
        currentTokens = currentTokens,
        canAfford = canAfford,
        etaSavedSec = etaSavedSec,
        tokensRatePerSec = tokensRatePerSec,
        tokensEtaSec = tokensEtaSec,
        effectiveEtaSec = effectiveEtaSec,
        linearEtaSec = etaStatMatch and activeEta.linearEtaSec or nil,
        nextJumpLabel = etaStatMatch and activeEta.nextJumpLabel or nil,
        cliffDecision = {
            decision = cliffEval.decision,
            detourStat = cliffEval.detourStat,
            reason = cliffEval.reason,
        },
        summaryText = summaryText,
    }
end

-- --- Manual & Auto Execution ---
function UpgradeService.upgradeStat(statCode, opts)
    if isUpgrading then
        return false, "Upgrade in flight"
    end
    opts = type(opts) == "table" and opts or {}
    local allowPartial = (opts.allowPartial == true)
    local bd = State.getMultiplierBreakdown(statCode)
    if type(bd) ~= "table" or bd.isMaxed or (tonumber(bd.remainingPrice) or 0) <= 0 then
        return false, "Maxed"
    end
    local tokens = tonumber(State.getStat("Tokens")) or 0
    if (not allowPartial) and tokens < bd.remainingPrice then
        return false, "Insufficient tokens"
    end
    if allowPartial and tokens < 1 then
        return false, "Insufficient tokens"
    end
    local beforeBase = tonumber(bd.base) or 1
    local beforePaid = tonumber(bd.paid) or 0
    local beforePrice = tonumber(bd.fullPrice) or 0
    local beforeTokens = tokens
    local remainingPrice = tonumber(bd.remainingPrice) or 0
    isUpgrading = true
    local okRun, verified, confirmKind = pcall(function()
        local ok = State.fireRemote({ "StatMultiplier", statCode })
        if not ok then
            return false, nil
        end
        for _ = 1, 4 do
            task.wait(0.15)
            local afterBd = State.getMultiplierBreakdown(statCode)
            local afterTokens = tonumber(State.getStat("Tokens")) or 0
            local baseUp = type(afterBd) == "table" and (tonumber(afterBd.base) or 0) > beforeBase
            local paidUp = type(afterBd) == "table" and (tonumber(afterBd.paid) or 0) > beforePaid
            local priceChanged = type(afterBd) == "table" and (tonumber(afterBd.fullPrice) or 0) ~= beforePrice
            local tokensDeducted = (beforeTokens - afterTokens) >= math.max(1, math.min(beforeTokens, remainingPrice) * 0.5)
            if baseUp or paidUp or priceChanged or tokensDeducted then
                return true, (baseUp or priceChanged) and "full" or "partial"
            end
        end
        return false, nil
    end)
    isUpgrading = false
    if not okRun then
        upgradeBackoffUntil[statCode] = os.clock() + 10.0
        return false, tostring(verified)
    end
    if verified then
        upgradeBackoffUntil[statCode] = nil
        if type(Registry.invalidateColdRateCache) == "function" then
            pcall(Registry.invalidateColdRateCache, statCode)
        end
        if confirmKind == "partial" then
            Watcher.recordAction("UPGRADE", string.format("Partial-paid %s multiplier (%s Tokens)", statCode, State.formatNumber(beforeTokens)))
        else
            Watcher.recordAction("UPGRADE", string.format("Upgraded %s multiplier (%s Tokens)", statCode, State.formatNumber(remainingPrice)))
        end
    else
        upgradeBackoffUntil[statCode] = os.clock() + 8.0
        Watcher.recordAction("UPGRADE", string.format("Upgrade %s unconfirmed (price/paid unchanged)", statCode))
    end
    return verified
end

function UpgradeService.upgradeAllAffordable()
    local reserve = tonumber(Config.get("up_token_reserve")) or 0
    local strictPriority = Config.get("up_strict_priority") == true
    local bought = 0
    local failedThisPass = {}
    for _ = 1, 10 do
        local now = os.clock()
        local allowed, buyMode = UpgradeService.getAllowedStats()
        if #allowed == 0 then
            break
        end
        local tokens = State.getStat("Tokens")
        local chosenStat = nil
        if isOrderedBuyMode(buyMode) then
            for _, code in ipairs(allowed) do
                if not failedThisPass[code] and (upgradeBackoffUntil[code] or 0) <= now then
                    local price = UpgradeService.getUpgradeInfo(code)
                    if price > 0 then
                        if (tokens - price) >= reserve then
                            chosenStat = code
                            break
                        elseif strictPriority then
                            break
                        end
                    end
                end
            end
        else
            local bestPrice = math.huge
            for _, code in ipairs(allowed) do
                if not failedThisPass[code] and (upgradeBackoffUntil[code] or 0) <= now then
                    local price = UpgradeService.getUpgradeInfo(code)
                    if price > 0 and (tokens - price) >= reserve and price < bestPrice then
                        bestPrice = price
                        chosenStat = code
                    end
                end
            end
        end
        if not chosenStat then
            break
        end
        if UpgradeService.upgradeStat(chosenStat) then
            bought = bought + 1
            task.wait(0.35)
        else
            failedThisPass[chosenStat] = true
        end
    end
    return bought
end

-- --- Time Coins Pass ---
function UpgradeService.getTimeCoinStatusText()
    local tc = State.getTimeCoinInfo()
    local x2 = type(tc) == "table" and tc.x2SkillSpeed or nil
    if State.hasFastSkillSpeed() or (x2 and x2.owned == true) then
        return "x2 Skill Speed: OWNED"
    end
    if type(tc) ~= "table" or tc.loaded ~= true then
        return "Time Coins: Loading..."
    end
    local price = (x2 and tonumber(x2.price) and x2.price > 0) and x2.price or 799
    local coins = math.max(0, tonumber(tc.coins) or 0)
    local shortfall = math.max(0, price - coins)
    local nextMin = math.max(0, tonumber(tc.nextCoinMin) or 0)
    return string.format("Time Coins: %d/%d (Need %d | Next %dm)", coins, price, shortfall, nextMin)
end

function UpgradeService.buyX2SkillSpeedNow()
    if tcBuyState.buyInFlight or State.hasFastSkillSpeed() then
        return false, "Already owned or buy in flight"
    end
    local tc = State.getTimeCoinInfo()
    if type(tc) ~= "table" or tc.loaded ~= true then
        return false, "Time Coin state not loaded"
    end
    local x2 = tc.x2SkillSpeed
    if x2 and x2.owned == true then
        return false, "x2 Skill Speed already owned"
    end
    local price = (x2 and tonumber(x2.price) and x2.price > 0) and x2.price or 799
    if (tonumber(tc.coins) or 0) < price then
        return false, string.format("Need %d TC (%d/%d)", price - (tonumber(tc.coins) or 0), tonumber(tc.coins) or 0, price)
    end
    local tcRemote = ReplicatedStorage:FindFirstChild("TimeCoinRemote")
    if not (tcRemote and tcRemote:IsA("RemoteEvent")) then
        return false, "TimeCoinRemote unavailable"
    end
    tcBuyState.buyInFlight = true
    tcBuyState.lastBuyAttemptAt = os.clock()
    local okFire, err = pcall(function()
        tcRemote:FireServer("BuyPass", "x2SkillSpeed")
    end)
    if okFire then
        State.remoteCount = (State.remoteCount or 0) + 1
        Watcher.recordAction("UPGRADE", string.format("Fired TimeCoinRemote BuyPass x2SkillSpeed (%d/%d TC)", tonumber(tc.coins) or 0, price))
        task.delay(1.5, function()
            pcall(function()
                if tcRemote.Parent then
                    tcRemote:FireServer("State")
                end
            end)
            tcBuyState.buyInFlight = false
        end)
        return true, "BuyPass sent"
    end
    tcBuyState.buyInFlight = false
    return false, tostring(err)
end

local function checkTimeCoinItemDebounce(debounceKey)
    local now = os.clock()
    local lastAt = tonumber(tcBuyState.lastItemBuyAt[debounceKey]) or 0
    if (now - lastAt) < 3.0 then
        return false
    end
    tcBuyState.lastItemBuyAt[debounceKey] = now
    return true
end

local function getSpecialNpcRemote()
    local mods = ReplicatedStorage:FindFirstChild("Modules")
    local sn = mods and mods:FindFirstChild("SpecialNpc")
    local rem = sn and sn:FindFirstChild("SpecialNpcRemote")
    if rem and rem:IsA("RemoteEvent") then
        return rem
    end
    local fallback = ReplicatedStorage:FindFirstChild("SpecialNpcRemote")
    if fallback and fallback:IsA("RemoteEvent") then
        return fallback
    end
    return nil
end

local function isRestrictedTimeCoinPayload(entry)
    if type(entry) ~= "table" then
        return false
    end
    for _, field in ipairs({ entry.Kind, entry.Name, entry.Title, entry.Id, entry.Pass }) do
        if field ~= nil then
            local low = string.lower(tostring(field))
            if string.find(low, "vip", 1, true) or string.find(low, "token", 1, true) then
                return true
            end
        end
    end
    return false
end

function UpgradeService.buyTimeCoinRow(rowIdx, allowNonF2p)
    local idx = tonumber(rowIdx)
    if not idx or idx <= 0 then
        return false, "invalid_row"
    end
    local shopSnap = (type(State.getTimeCoinShopSnapshot) == "function") and State.getTimeCoinShopSnapshot() or nil
    local rowEntry = (type(shopSnap) == "table" and type(shopSnap.rows) == "table") and (shopSnap.rows[idx] or shopSnap.rows[tostring(idx)]) or nil
    if Config.get("surv_f2p_guard") == true and (not allowNonF2p) then
        if (idx >= 1 and idx <= 9) or isRestrictedTimeCoinPayload(rowEntry) then
            return false, "f2p_guard_blocked"
        end
    end
    local debounceKey = "row:" .. tostring(idx)
    if not checkTimeCoinItemDebounce(debounceKey) then
        return false, "debounced"
    end
    local tcRemote = ReplicatedStorage:FindFirstChild("TimeCoinRemote")
    if not (tcRemote and tcRemote:IsA("RemoteEvent")) then
        return false, "TimeCoinRemote unavailable"
    end
    local okFire, err = pcall(function()
        tcRemote:FireServer("Buy", idx)
    end)
    if okFire then
        State.remoteCount = (State.remoteCount or 0) + 1
        Watcher.recordAction("UPGRADE", "Fired TimeCoinRemote Buy row " .. tostring(idx))
        return true, "Buy sent"
    end
    return false, tostring(err)
end

function UpgradeService.buyTimeCoinOffer(offerId, allowNonF2p)
    if offerId == nil or tostring(offerId) == "" then
        return false, "invalid_offer"
    end
    local shopSnap = (type(State.getTimeCoinShopSnapshot) == "function") and State.getTimeCoinShopSnapshot() or nil
    local offers = (type(shopSnap) == "table" and type(shopSnap.offers) == "table") and shopSnap.offers or {}
    if (tonumber(shopSnap and shopSnap.lastOfferAt) or 0) <= 0 or next(offers) == nil then
        return false, "no_active_offer"
    end
    local rawEntry = offers[offerId] or offers[tostring(offerId)]
    local offerEntry = (type(rawEntry) == "table") and rawEntry or nil
    if Config.get("surv_f2p_guard") == true and (not allowNonF2p) then
        local idLower = string.lower(tostring(offerId))
        if string.find(idLower, "vip", 1, true)
            or string.find(idLower, "token", 1, true)
            or isRestrictedTimeCoinPayload(offers)
            or isRestrictedTimeCoinPayload(offerEntry)
        then
            return false, "f2p_guard_blocked"
        end
    end
    local debounceKey = "offer:" .. tostring(offerId)
    if not checkTimeCoinItemDebounce(debounceKey) then
        return false, "debounced"
    end
    local tcRemote = ReplicatedStorage:FindFirstChild("TimeCoinRemote")
    if not (tcRemote and tcRemote:IsA("RemoteEvent")) then
        return false, "TimeCoinRemote unavailable"
    end
    local okFire, err = pcall(function()
        tcRemote:FireServer("SetBuy")
    end)
    if okFire then
        State.remoteCount = (State.remoteCount or 0) + 1
        Watcher.recordAction("UPGRADE", "Fired TimeCoinRemote SetBuy")
        return true, "SetBuy sent"
    end
    return false, tostring(err)
end

function UpgradeService.buyEventNpcWithTimeCoins(npcKey)
    if tcBuyState.buyInFlight then
        return false, "buy_in_flight"
    end
    local keyStr = tostring(npcKey or "")
    if #keyStr == 0 then
        return false, "invalid_npc"
    end
    local debounceKey = "npc:" .. keyStr
    if not checkTimeCoinItemDebounce(debounceKey) then
        return false, "debounced"
    end
    local snap = (type(Registry.getLiveEventsSnapshot) == "function") and Registry.getLiveEventsSnapshot() or nil
    if type(snap) ~= "table" or type(snap.eventShop) ~= "table" then
        return false, "event_unavailable"
    end
    local entry = nil
    for _, item in ipairs(snap.eventShop) do
        if item.npcKey == keyStr then
            entry = item
            break
        end
    end
    if not entry then
        return false, "npc_not_in_live_event"
    end
    if entry.owned == true or entry.started == true then
        return false, "already_owned"
    end
    local tc = State.getTimeCoinInfo() or {}
    local coins = tonumber(tc.coins) or 0
    local price = tonumber(entry.price) or 0
    if tc.loaded ~= true then
        return false, "timecoin_not_loaded"
    end
    if price > 0 and coins < price then
        return false, string.format("need_%d_tc", price - coins)
    end
    local rem = getSpecialNpcRemote()
    if not rem then
        return false, "SpecialNpcRemote unavailable"
    end
    local tcRemote = ReplicatedStorage:FindFirstChild("TimeCoinRemote")
    if not (tcRemote and tcRemote:IsA("RemoteEvent")) then
        return false, "TimeCoinRemote unavailable"
    end
    local preSnap = (type(State.getTimeCoinShopSnapshot) == "function") and State.getTimeCoinShopSnapshot() or {}
    local preOfferAt = tonumber(preSnap.lastOfferAt) or 0
    tcBuyState.buyInFlight = true
    local okFire, err = pcall(function()
        rem:FireServer({ "Buy", keyStr })
    end)
    if okFire then
        State.remoteCount = (State.remoteCount or 0) + 1
        Watcher.recordAction("EVENT_SHOP", string.format("TimeCoin unlock requested: %s (%d TC), awaiting Offer", keyStr, price))
        task.spawn(function()
            pcall(function()
                local keyLow = string.lower(keyStr)
                local deadline = os.clock() + 3.0
                while os.clock() < deadline do
                    task.wait(0.15)
                    local liveSnap = (type(State.getTimeCoinShopSnapshot) == "function") and State.getTimeCoinShopSnapshot() or nil
                    local curOfferAt = (type(liveSnap) == "table" and tonumber(liveSnap.lastOfferAt)) or 0
                    if curOfferAt > preOfferAt then
                        local liveOffers = type(liveSnap.offers) == "table" and liveSnap.offers or {}
                        local offerMatchesNpc = false
                        for k, v in pairs(liveOffers) do
                            if (type(k) == "string" and string.find(string.lower(k), keyLow, 1, true))
                                or (type(v) == "string" and string.find(string.lower(v), keyLow, 1, true))
                            then
                                offerMatchesNpc = true
                                break
                            elseif type(v) == "table" then
                                for _, subVal in pairs(v) do
                                    if type(subVal) == "string" and string.find(string.lower(subVal), keyLow, 1, true) then
                                        offerMatchesNpc = true
                                        break
                                    end
                                end
                                if offerMatchesNpc then
                                    break
                                end
                            end
                        end
                        local liveCoins = tonumber(liveSnap.coins) or coins
                        local offerPrice = tonumber(liveOffers.Price or liveOffers.Cost or liveOffers.Coins) or price
                        local f2pBlocked = (Config.get("surv_f2p_guard") == true) and isRestrictedTimeCoinPayload(liveOffers)
                        if offerMatchesNpc and (not f2pBlocked) and liveCoins >= offerPrice then
                            local okSet = pcall(function()
                                tcRemote:FireServer("SetBuy")
                            end)
                            if okSet then
                                State.remoteCount = (State.remoteCount or 0) + 1
                                Watcher.recordAction("EVENT_SHOP", string.format("Confirmed SetBuy for %s (%d TC)", keyStr, offerPrice))
                            end
                        end
                        return
                    end
                end
            end)
            tcBuyState.buyInFlight = false
        end)
        return true, "Offer requested"
    end
    tcBuyState.buyInFlight = false
    return false, tostring(err)
end

local function stepAutoTimeCoinPass(now)
    local wantX2 = (Config.get("up_auto_buy_x2_skill_speed") == true and (not State.hasFastSkillSpeed()))
    local wantEventGear = (Config.get("up_auto_buy_event_gear") == true)
    if (not wantX2) and (not wantEventGear) then
        return
    end
    local tc = State.getTimeCoinInfo()
    local x2 = type(tc) == "table" and tc.x2SkillSpeed or nil
    local needX2 = wantX2 and (not (x2 and x2.owned == true))
    if (not needX2) and (not wantEventGear) then
        return
    end
    local refreshInterval = (type(tc) == "table" and tc.loaded == true) and 60.0 or 15.0
    if (now - tcBuyState.lastStateRefreshAt) >= refreshInterval then
        tcBuyState.lastStateRefreshAt = now
        local tcRemote = ReplicatedStorage:FindFirstChild("TimeCoinRemote")
        if tcRemote and tcRemote:IsA("RemoteEvent") then
            pcall(function()
                tcRemote:FireServer("State")
            end)
        end
    end
    if needX2 and type(tc) == "table" and tc.loaded == true then
        local price = (x2 and tonumber(x2.price) and x2.price > 0) and x2.price or 799
        if (tonumber(tc.coins) or 0) >= price and (now - tcBuyState.lastBuyAttemptAt) >= 30.0 and (not tcBuyState.buyInFlight) then
            task.spawn(function()
                pcall(UpgradeService.buyX2SkillSpeedNow)
            end)
            return
        end
    end
    if wantEventGear and type(tc) == "table" and tc.loaded == true and (now - tcBuyState.lastEventGearAttemptAt) >= 30.0 then
        local snap = (type(Registry.getLiveEventsSnapshot) == "function") and Registry.getLiveEventsSnapshot() or nil
        if type(snap) == "table" and type(snap.eventShop) == "table" and #snap.eventShop > 0 then
            local coins = tonumber(tc.coins) or 0
            for _, item in ipairs(snap.eventShop) do
                if type(item) == "table" and item.npcKey and item.owned ~= true and item.started ~= true then
                    local price = tonumber(item.price) or 0
                    if price > 0 and coins >= price then
                        local npcKey = tostring(item.npcKey)
                        tcBuyState.lastEventGearAttemptAt = now
                        task.spawn(function()
                            pcall(UpgradeService.buyEventNpcWithTimeCoins, npcKey)
                        end)
                        break
                    end
                end
            end
        end
    end
end

function UpgradeService.stepAuto()
    local now = os.clock()
    stepAutoTimeCoinPass(now)
    if Config.get("up_auto_multi") ~= true or isUpgrading then
        return
    end
    if (now - lastUpgradeAt) < 1.2 then
        return
    end
    local allowed, buyMode = UpgradeService.getAllowedStats()
    if #allowed == 0 then
        return
    end
    local tokens = State.getStat("Tokens")
    local reserve = math.max(0, tonumber(Config.get("up_token_reserve")) or 0)

    local chosenStat = nil
    if isOrderedBuyMode(buyMode) then
        local strictPriority = Config.get("up_strict_priority") == true
        for _, code in ipairs(allowed) do
            local price = UpgradeService.getUpgradeInfo(code)
            if price > 0 and (upgradeBackoffUntil[code] or 0) <= now then
                if (tokens - price) >= reserve then
                    chosenStat = code
                    break
                elseif strictPriority then
                    break
                end
            end
        end
    else
        local bestPrice = math.huge
        for _, code in ipairs(allowed) do
            local price = UpgradeService.getUpgradeInfo(code)
            if price > 0 and (upgradeBackoffUntil[code] or 0) <= now and (tokens - price) >= reserve and price < bestPrice then
                bestPrice = price
                chosenStat = code
            end
        end
    end
    if chosenStat then
        lastUpgradeAt = now
        task.spawn(function()
            pcall(UpgradeService.upgradeStat, chosenStat)
        end)
        return
    end
    if Config.get("up_partial_pay_enabled") ~= false and reserve <= 0 then
        local partialCandidates = {}
        for _, code in ipairs(allowed) do
            if VALID_STAT_SET[code] and (upgradeBackoffUntil[code] or 0) <= now then
                local remPrice, _, bd = UpgradeService.getUpgradeInfo(code)
                if type(bd) == "table" and not bd.isMaxed and remPrice > 0 then
                    table.insert(partialCandidates, {
                        code = code,
                        remPrice = remPrice,
                        bd = bd,
                    })
                end
            end
        end
        if buyMode == "Cheapest First" and #partialCandidates > 1 then
            table.sort(partialCandidates, function(a, b)
                if a.remPrice ~= b.remPrice then
                    return a.remPrice < b.remPrice
                end
                return a.code < b.code
            end)
        end
        local picked = partialCandidates[1]
        if picked then
            local targetStat = picked.code
            local targetRemPrice = picked.remPrice
            local targetBd = picked.bd
            local minTokens = math.max(1, tonumber(Config.get("up_partial_min_tokens")) or 50000)
            local lastPartialPayAt = tonumber(UpgradeService._lastPartialPayAt) or 0
            if tokens >= math.max(minTokens, targetBd.remainingPrice * 0.01)
                or ((now - lastPartialPayAt) >= 120 and tokens >= 10000)
            then
                if Config.get("up_smart_detour_enabled") ~= false then
                    local steadyRate = getSteadyTokenRatePerSecSafe()
                    local projectedTok = (steadyRate > 0 and targetRemPrice > 1)
                        and math.min(targetRemPrice - 1, tokens + (steadyRate * 1200))
                        or tokens
                    local cliffDecision = UpgradeService.evaluateMultiBuyCliff(
                        targetStat,
                        allowed,
                        math.max(tokens, projectedTok),
                        reserve,
                        steadyRate
                    )
                    if type(cliffDecision) == "table"
                        and cliffDecision.decision == "DETOUR_BUY"
                        and VALID_STAT_SET[cliffDecision.detourStat]
                        and cliffDecision.detourStat ~= targetStat
                    then
                        local holdMaxPct = (cliffDecision.reason == "quest_loan"
                            or cliffDecision.isQuestLoan == true
                            or string.find(tostring(cliffDecision.reason or ""), "quest_loan", 1, true) ~= nil)
                            and 0.35
                            or 0.25
                        local detourRemainingPrice = UpgradeService.getUpgradeInfo(cliffDecision.detourStat)
                        if detourRemainingPrice > 0
                            and detourRemainingPrice <= (targetBd.remainingPrice * holdMaxPct)
                            and (tokens >= detourRemainingPrice or (steadyRate > 0 and ((detourRemainingPrice - tokens) / steadyRate) <= 1200))
                        then
                            return
                        end
                    end
                end
                lastUpgradeAt = now
                UpgradeService._lastPartialPayAt = now
                task.spawn(function()
                    pcall(UpgradeService.upgradeStat, targetStat, { allowPartial = true })
                end)
            end
        end
    end
end

function UpgradeService.destroy()
    isUpgrading = false
    upgradeBackoffUntil = {}
    tcBuyState.buyInFlight = false
    UpgradeService._lastPartialPayAt = 0
end

return UpgradeService
