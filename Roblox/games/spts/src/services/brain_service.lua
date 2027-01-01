-- --- Modules ---
local Config = require("config")
local Registry = require("registry")
local State = require("state")
local Watcher = require("watcher")

-- --- Module ---
local BrainService = {}

local brainState = {
    lastDecision = {
        kind = "IDLE",
        stat = nil,
        label = nil,
        rationale = "Standby",
        dominoSavedSec = 0,
        overlapCount = 0,
        overlapTokens = 0,
        score = 0,
        superDomino = false,
        updatedAt = 0,
    },
    lastLoggedSig = "",
    lastLoggedAt = 0,
    dominoCache = {
        at = 0,
        key = "",
        result = nil,
    },
}

-- --- Helpers ---
local function statLogBucket(statCode)
    local v = tonumber(State.getStat(statCode)) or 0
    if v <= 0 or v ~= v or v == math.huge then
        return "0"
    end
    return tostring(math.floor(math.log10(v) * 20 + 0.5))
end

local function isFinitePositive(v)
    return type(v) == "number" and v == v and v > 0 and v < math.huge
end

-- --- Domino Breakpoint Evaluator ---
function BrainService.evaluateDominoSnipe(opts)
    local o = type(opts) == "table" and opts or {}
    if Config.get("brain_domino_enabled") == false and o.bypassConfig ~= true then
        return nil
    end

    local dailyTargets = type(o.dailyTargets) == "table" and o.dailyTargets or {}
    local weeklyTargets = type(o.weeklyTargets) == "table" and o.weeklyTargets or {}
    local superDominoEnabled = (Config.get("brain_super_domino_enabled") ~= false) or (o.bypassConfig == true)
    local now = os.clock()
    local x2Active = (type(Registry.detectWeekendStatsStatus) == "function"
        and Registry.detectWeekendStatsStatus() == "Active (x2)") and "1" or "0"
    local cData = (type(State.getClientData) == "function") and State.getClientData() or nil
    local mainQuestNo = (type(cData) == "table" and tonumber(cData.MainQuestNo)) or 0
    local completedQuestCount = 0
    for _, list in ipairs({ dailyTargets, weeklyTargets }) do
        if type(list) == "table" then
            for _, q in ipairs(list) do
                if type(q) == "table" and q.met == true then
                    completedQuestCount = completedQuestCount + 1
                end
            end
        end
    end
    local cacheKey = statLogBucket("FS")
        .. "|" .. statLogBucket("BT")
        .. "|" .. statLogBucket("PP")
        .. "|" .. tostring(math.floor(tonumber(State.getMultiplier("FS")) or 0))
        .. ":" .. tostring(math.floor(tonumber(State.getMultiplier("BT")) or 0))
        .. ":" .. tostring(math.floor(tonumber(State.getMultiplier("PP")) or 0))
        .. "|" .. x2Active
        .. "|" .. tostring(mainQuestNo)
        .. "|" .. tostring(completedQuestCount)
        .. "|" .. (o.hasDumbbellMobSync == true and "1" or "0")
        .. "|" .. (o.concurrentMsJf == true and "1" or "0")
        .. "|" .. tostring(#dailyTargets) .. ":" .. tostring(#weeklyTargets)
        .. "|" .. (superDominoEnabled and "1" or "0")

    if o.bypassCache ~= true
        and brainState.dominoCache.key == cacheKey
        and (now - (tonumber(brainState.dominoCache.at) or 0)) < 1.0
    then
        return brainState.dominoCache.result
    end

    if type(Registry.getNextTrainingBreakpoint) ~= "function" then
        if o.bypassCache ~= true then
            brainState.dominoCache = { at = now, key = cacheKey, result = nil }
        end
        return nil
    end

    local best = nil
    for _, stat in ipairs({ "FS", "BT", "PP" }) do
        local okBp, bp = pcall(Registry.getNextTrainingBreakpoint, stat)
        if okBp and type(bp) == "table" then
            local req = tonumber(bp.req) or 0
            local cur = tonumber(bp.current) or (tonumber(State.getStat(stat)) or 0)
            local jm = tonumber(bp.jumpMult) or 1
            local pct = tonumber(bp.progressPct) or 0
            local label = tostring(bp.label or (stat .. " Next Tier"))

            local areaOk = true
            if type(o.isAreaUnlocked) == "function" then
                local okUnl, unl = pcall(o.isAreaUnlocked, stat)
                areaOk = okUnl and (unl == true)
            end

            if req > cur and jm >= 2 and areaOk then
                local curRate = 0
                if type(o.getStatRate) == "function" then
                    local okR, r = pcall(o.getStatRate, stat)
                    curRate = (okR and tonumber(r)) or 0
                elseif type(Registry.estimateStatRatePerSec) == "function" then
                    local okR, r = pcall(Registry.estimateStatRatePerSec, stat, { useColdEstimate = true })
                    curRate = (okR and tonumber(r)) or 0
                end
                if not isFinitePositive(curRate) then
                    curRate = 0
                end

                local investSec = nil
                if type(o.getPwEta) == "function" then
                    local okPw, pw = pcall(o.getPwEta, stat, req)
                    if okPw then
                        investSec = tonumber(pw)
                    end
                else
                    local estRate = curRate
                    if estRate <= 0 and type(Registry.estimateStatRatePerSec) == "function" then
                        local okR, r = pcall(Registry.estimateStatRatePerSec, stat, { useColdEstimate = true })
                        estRate = (okR and tonumber(r)) or 0
                    end
                    if isFinitePositive(estRate) then
                        if type(Registry.estimatePiecewiseEta) == "function" then
                            local okPw, pw = pcall(Registry.estimatePiecewiseEta, stat, req, estRate)
                            if okPw and type(pw) == "number" and pw == pw and pw >= 0 then
                                investSec = pw
                            end
                        end
                        if investSec == nil then
                            investSec = math.max(0, (req - cur) / estRate)
                        end
                    end
                end

                local maxHorizonSec = (superDominoEnabled and jm >= 50) and 28800 or 14400
                if isFinitePositive(investSec) and investSec <= maxHorizonSec then
                    local minOtherQuestEtaSec = tonumber(o.minOtherQuestEtaSec) or math.huge
                    if o.minOtherQuestEtaSec == nil then
                        for _, list in ipairs({ dailyTargets, weeklyTargets }) do
                            if type(list) == "table" then
                                for _, q in ipairs(list) do
                                    if type(q) == "table"
                                        and q.met ~= true
                                        and q.eligible == true
                                        and (
                                            (q.kind == "stat" and q.statCode ~= nil and q.statCode ~= stat)
                                            or q.kind == "extra"
                                        )
                                    then
                                        local qEta = tonumber(q.etaSec)
                                        if isFinitePositive(qEta) and qEta < minOtherQuestEtaSec then
                                            minOtherQuestEtaSec = qEta
                                        end
                                    end
                                end
                            end
                        end
                    end

                    local needDelta = math.max(0, req - cur)
                    local dominoSavedSec = 0
                    local overlapCount = 0
                    local overlapTokens = 0
                    local etaFilterEnabled = (Config.get("q_periodic_eta_filter") == true)

                    for _, list in ipairs({ dailyTargets, weeklyTargets }) do
                        if type(list) == "table" then
                            for _, q in ipairs(list) do
                                if type(q) == "table"
                                    and q.kind == "stat"
                                    and q.statCode == stat
                                    and q.met ~= true
                                    and (tonumber(q.remaining) or 0) > 0
                                then
                                    local rem = tonumber(q.remaining) or 0
                                    local rSec = tonumber(q.resetSec) or math.huge
                                    local postRem = math.max(0, rem - needDelta)
                                    local qAfter = 0
                                    local etaAllowed = true
                                    if postRem > 0 and curRate > 0 then
                                        local qBeforePost = math.min(postRem / curRate, 30 * 24 * 3600)
                                        qAfter = postRem / (curRate * jm)
                                        if type(Registry.estimatePiecewiseEta) == "function" then
                                            local okPw, pwSec = pcall(Registry.estimatePiecewiseEta, stat, cur + rem, curRate)
                                            if okPw and isFinitePositive(pwSec) then
                                                local pwPost = pwSec - investSec
                                                if isFinitePositive(pwPost) then
                                                    qAfter = math.min(qAfter, pwPost)
                                                end
                                            end
                                        end
                                        local maxEtaMin = tonumber(q.capMin)
                                            or (tostring(q.questType or "") == "Weekly"
                                                and (tonumber(Config.get("q_weekly_max_eta_min")) or 720)
                                                or (tonumber(Config.get("q_daily_max_eta_min")) or 120))
                                        if etaFilterEnabled and maxEtaMin > 0 and qAfter > (maxEtaMin * 60) then
                                            etaAllowed = false
                                        end
                                        if etaAllowed and (investSec + qAfter) <= (rSec * 0.92) then
                                            dominoSavedSec = math.min(
                                                14 * 24 * 3600,
                                                dominoSavedSec + math.min(7 * 24 * 3600, math.max(0, qBeforePost - qAfter))
                                            )
                                        end
                                    end
                                    local overlapDeadlineOk = (postRem <= 0)
                                        and (investSec <= (rSec * 0.92))
                                        or ((investSec + qAfter) <= (rSec * 0.92))
                                    if etaAllowed and rem <= (needDelta * 1.15) and overlapDeadlineOk then
                                        overlapCount = overlapCount + 1
                                        overlapTokens = overlapTokens + (tonumber(q.rewardTokens) or 0)
                                    end
                                end
                            end
                        end
                    end

                    local synergyMult = 1.0
                    if stat == "FS" and o.hasDumbbellMobSync == true then
                        synergyMult = synergyMult * 1.25
                    end
                    if stat == "PP" and o.concurrentMsJf == true and jm < 10 then
                        synergyMult = synergyMult * 0.85
                    end
                    if overlapCount > 0 then
                        synergyMult = synergyMult + math.min(0.40, overlapCount * 0.15)
                    end

                    local courtesyBlocked = (minOtherQuestEtaSec <= 3600)
                    local isQuickCliff = (jm >= 2 and investSec <= 1200 and pct >= 75)
                    local isMegaCliff = (not courtesyBlocked) and (jm >= 20 and investSec <= 14400 and pct >= 20)
                    local isDominoWin = (jm >= 5 and investSec <= 10800 and dominoSavedSec >= (investSec * 1.25))
                    local isSuperDomino = superDominoEnabled
                        and (not courtesyBlocked)
                        and (jm >= 50)
                        and (investSec <= 28800)
                        and (dominoSavedSec >= (investSec * 3.0))

                    if isQuickCliff or isMegaCliff or isDominoWin or isSuperDomino then
                        local score = ((jm + (dominoSavedSec / 1800)) * synergyMult) / math.max(investSec / 60, 1)
                        local origCap = isSuperDomino and 28800 or (isMegaCliff and 14400 or (isDominoWin and 10800 or 1200))
                        local rationale
                        if isSuperDomino and (not isQuickCliff) and (not isMegaCliff) and (not isDominoWin) then
                            rationale = string.format(
                                "Super-Domino %s %s (x%s): %s invest",
                                stat,
                                label,
                                State.formatNumber(jm),
                                State.formatDuration(investSec)
                            )
                        else
                            rationale = string.format(
                                "Snipe %s %s (x%s): %s invest",
                                stat,
                                label,
                                State.formatNumber(jm),
                                State.formatDuration(investSec)
                            )
                        end
                        if dominoSavedSec >= 300 then
                            rationale = rationale .. string.format(" saves %s", State.formatDuration(dominoSavedSec))
                        end
                        if overlapCount > 0 then
                            rationale = rationale .. string.format(" +%dQ overlap", overlapCount)
                        end

                        local better = false
                        if best == nil then
                            better = true
                        elseif score ~= best.score then
                            better = score > best.score
                        elseif dominoSavedSec ~= best.dominoSavedSec then
                            better = dominoSavedSec > best.dominoSavedSec
                        elseif jm ~= best.jumpMult then
                            better = jm > best.jumpMult
                        else
                            better = stat < best.stat
                        end

                        if better then
                            best = {
                                stat = stat,
                                targetReq = req,
                                label = label,
                                jumpMult = jm,
                                pct = pct,
                                etaSec = investSec,
                                origCap = origCap,
                                dominoSavedSec = dominoSavedSec,
                                overlapCount = overlapCount,
                                overlapTokens = overlapTokens,
                                synergyMult = synergyMult,
                                score = score,
                                rationale = rationale,
                                isSuperDomino = isSuperDomino == true,
                            }
                        end
                    end
                end
            end
        end
    end

    if o.bypassCache ~= true then
        brainState.dominoCache = {
            at = now,
            key = cacheKey,
            result = best,
        }
    end
    return best
end

-- --- Live Snipe Rationale Formatter ---
function BrainService.formatLiveSnipeRationale(activeInfo)
    if type(activeInfo) ~= "table" then
        return "Standby"
    end
    local stat = tostring(activeInfo.stat or "")
    local label = tostring(activeInfo.label or (stat .. " Next Tier"))
    local jm = tonumber(activeInfo.jumpMult) or 1
    local targetReq = tonumber(activeInfo.targetReq) or 0
    local curVal = (stat ~= "" and tonumber(State.getStat(stat))) or 0
    local remStat = math.max(0, targetReq - curVal)
    local liveInvestSec = tonumber(activeInfo.etaSec) or 0
    if stat ~= "" and remStat > 0 then
        local curRate = 0
        if type(Registry.estimateStatRatePerSec) == "function" then
            local rawRate = Registry.estimateStatRatePerSec(stat, { useColdEstimate = true })
            curRate = tonumber(rawRate) or 0
        end
        if isFinitePositive(curRate) then
            if type(Registry.estimatePiecewiseEta) == "function" then
                local okPw, pw = pcall(Registry.estimatePiecewiseEta, stat, targetReq, curRate)
                if okPw and type(pw) == "number" and pw == pw and pw >= 0 then
                    liveInvestSec = pw
                else
                    liveInvestSec = remStat / curRate
                end
            else
                liveInvestSec = remStat / curRate
            end
        end
    elseif targetReq > 0 and remStat <= 0 then
        liveInvestSec = 0
    end
    local prefix = (activeInfo.isSuperDomino == true) and "Super-Domino" or "Snipe"
    local rationale = string.format(
        "%s %s %s (x%s): %s left",
        prefix,
        stat,
        label,
        State.formatNumber(jm),
        State.formatDuration(liveInvestSec)
    )
    local dominoSavedSec = tonumber(activeInfo.dominoSavedSec) or 0
    if dominoSavedSec >= 300 then
        rationale = rationale .. string.format(" saves %s", State.formatDuration(dominoSavedSec))
    end
    local overlapCount = tonumber(activeInfo.overlapCount) or 0
    if overlapCount > 0 then
        rationale = rationale .. string.format(" +%dQ overlap", overlapCount)
    end
    return rationale
end

-- --- Quest-Funded Token Loan Evaluator ---
function BrainService.evaluateQuestLoanUpgrade(anchorStat, activePrice, candidates, tokens, reserve, tokenRatePerSec, periodicTargets, getUpgradeInfoFn)
    if Config.get("brain_domino_enabled") == false then
        return nil
    end
    local aPrice = tonumber(activePrice) or 0
    local tok = tonumber(tokens)
    local res = tonumber(reserve)
    if aPrice <= 0 or tok == nil or res == nil then
        return nil
    end
    if type(candidates) ~= "table" or type(periodicTargets) ~= "table" or type(getUpgradeInfoFn) ~= "function" then
        return nil
    end
    if aPrice <= (tok - res) then
        return nil
    end

    local best = nil
    local seen = {}
    for _, c in ipairs(candidates) do
        local code = (type(c) == "table") and tostring(c.code or "") or tostring(c or "")
        if code ~= anchorStat and (code == "FS" or code == "BT" or code == "PP") and not seen[code] then
            seen[code] = true
            local bd = (type(State.getMultiplierBreakdown) == "function")
                and State.getMultiplierBreakdown(code)
                or nil
            local okInfo, rawPrice, rawNextMulti, infoBd = pcall(getUpgradeInfoFn, code)
            if type(infoBd) == "table" then
                bd = infoBd
            end
            local secPrice = (okInfo and tonumber(rawPrice))
                or ((type(bd) == "table" and tonumber(bd.remainingPrice)) or 0)
            local secNextMulti = (okInfo and tonumber(rawNextMulti))
                or ((type(bd) == "table" and tonumber(bd.nextMulti)) or 0)
            if secPrice > 0 and (tok - secPrice) >= res and secPrice <= (aPrice * 0.35) then
                local effectiveMulti = (type(bd) == "table" and tonumber(bd.effectiveMulti))
                    or (tonumber(State.getMultiplier(code)) or 0)
                local factor = (effectiveMulti > 0 and secNextMulti > effectiveMulti)
                    and (secNextMulti / math.max(1, effectiveMulti))
                    or 2
                if factor > 1.01 then
                    for _, q in ipairs(periodicTargets) do
                        local isEligible = (type(q) == "table" and q.eligible == true)
                        local isUnlockableInfeasible = (type(q) == "table"
                            and q.eligible == false
                            and (q.skipReason == "eta_cap" or q.skipReason == "reset_deadline"))
                        if type(q) == "table"
                            and q.kind == "stat"
                            and q.statCode == code
                            and q.met ~= true
                            and (isEligible or isUnlockableInfeasible)
                        then
                            local rewardTokens = tonumber(q.rewardTokens) or 0
                            local qEtaSec = tonumber(q.etaSec) or math.huge
                            local resetSec = tonumber(q.resetSec) or math.huge
                            local capMin = tonumber(q.capMin)
                                or (tostring(q.questType or "") == "Weekly"
                                    and (tonumber(Config.get("q_weekly_max_eta_min")) or 720)
                                    or (tonumber(Config.get("q_daily_max_eta_min")) or 120))
                            local capSec = (capMin > 0) and (capMin * 60) or 14400
                            if rewardTokens >= (secPrice * 1.5) and isFinitePositive(qEtaSec) then
                                local qNewEtaSec = qEtaSec / factor
                                local qSavedSec = qEtaSec - qNewEtaSec
                                local feasibleAfterBoost
                                if isUnlockableInfeasible then
                                    feasibleAfterBoost = (qNewEtaSec <= capSec and qNewEtaSec <= (resetSec * 0.92))
                                else
                                    feasibleAfterBoost = (qEtaSec <= 14400 and qNewEtaSec <= (resetSec * 0.92))
                                end
                                if qSavedSec >= 300 and feasibleAfterBoost then
                                    local score = (rewardTokens - secPrice) / math.max(qNewEtaSec / 60, 1)
                                    local questKey = tostring(q.questKey or q.name or (code .. "_" .. tostring(q.questType or "Periodic")))
                                    if best == nil
                                        or score > best.score
                                        or (score == best.score and qSavedSec > best.savedSec)
                                        or (score == best.score and qSavedSec == best.savedSec and code < best.code)
                                    then
                                        best = {
                                            code = code,
                                            questKey = questKey,
                                            rewardTokens = rewardTokens,
                                            price = secPrice,
                                            savedSec = qSavedSec,
                                            score = score,
                                        }
                                    end
                                end
                            end
                        end
                    end
                end
            end
        end
    end

    if best ~= nil then
        return {
            decision = "QUEST_LOAN_BUY",
            detourStat = best.code,
            questKey = best.questKey,
            rewardTokens = best.rewardTokens,
            price = best.price,
            savedSec = best.savedSec,
            reason = string.format(
                "loan %s (%s Tok -> %s +%s)",
                best.code,
                State.formatNumber(best.price),
                tostring(best.questKey),
                State.formatNumber(best.rewardTokens)
            ),
        }
    end
    return nil
end

-- --- Explainability Journal ---
function BrainService.recordDecision(kind, stat, rationale, meta)
    local m = type(meta) == "table" and meta or {}
    local kindStr = tostring(kind or "IDLE")
    local statStr = stat ~= nil and tostring(stat) or nil
    local labelStr = m.label ~= nil and tostring(m.label) or nil
    local rationaleStr = tostring(rationale or kindStr)

    brainState.lastDecision = {
        kind = kindStr,
        stat = statStr,
        label = labelStr,
        rationale = rationaleStr,
        dominoSavedSec = tonumber(m.dominoSavedSec) or 0,
        overlapCount = tonumber(m.overlapCount) or 0,
        overlapTokens = tonumber(m.overlapTokens) or 0,
        score = tonumber(m.score) or 0,
        superDomino = (m.isSuperDomino == true or m.superDomino == true),
        updatedAt = os.time(),
    }

    local sig = tostring(kind or "")
        .. "|" .. tostring(stat or "")
        .. "|" .. tostring((type(meta) == "table" and meta.label) or rationale or "")
    local now = os.clock()
    if sig ~= "" and (sig ~= brainState.lastLoggedSig or (now - (tonumber(brainState.lastLoggedAt) or 0)) >= 600.0) then
        brainState.lastLoggedSig = sig
        brainState.lastLoggedAt = now
        Watcher.recordAction("BRAIN", string.sub(tostring(rationale or kind), 1, 140))
    end
end

function BrainService.getDecisionSummary()
    local d = brainState.lastDecision
    return {
        kind = tostring(d.kind or "IDLE"),
        stat = d.stat ~= nil and tostring(d.stat) or nil,
        label = d.label ~= nil and tostring(d.label) or nil,
        rationale = tostring(d.rationale or "Standby"),
        dominoSavedSec = tonumber(d.dominoSavedSec) or 0,
        overlapCount = tonumber(d.overlapCount) or 0,
        overlapTokens = tonumber(d.overlapTokens) or 0,
        score = tonumber(d.score) or 0,
        superDomino = (d.superDomino == true),
        updatedAt = tonumber(d.updatedAt) or 0,
    }
end

-- --- Lifecycle ---
function BrainService.destroy()
    brainState.lastDecision = {
        kind = "IDLE",
        stat = nil,
        label = nil,
        rationale = "Standby",
        dominoSavedSec = 0,
        overlapCount = 0,
        overlapTokens = 0,
        score = 0,
        superDomino = false,
        updatedAt = 0,
    }
    brainState.lastLoggedSig = ""
    brainState.lastLoggedAt = 0
    brainState.dominoCache = {
        at = 0,
        key = "",
        result = nil,
    }
end

return BrainService
