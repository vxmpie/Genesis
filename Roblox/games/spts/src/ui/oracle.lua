-- --- Modules ---
local Config = require("config")
local Registry = require("registry")
local State = require("state")
local GearService = require("services/gear_service")
local QuestService = require("services/quest_service")
local UpgradeService = require("services/upgrade_service")

-- --- Module ---
local Oracle = {}

local MAX_RECS = 3
local TRAIN_STATS = { "FS", "BT", "PP" }
local X2_SPEED_DEFAULT_PRICE = 799

-- --- Helpers ---
local function isFinite(n)
    return type(n) == "number" and n == n and n ~= math.huge and n ~= -math.huge
end

local function syncToggle(hub, key, val)
    local boolVal = val == true
    Config.set(key, boolVal)
    if hub and type(hub.setControlValue) == "function" then
        pcall(hub.setControlValue, hub, key, boolVal, true)
        return
    end
    local tog = hub and hub.Toggles and hub.Toggles[key]
    if tog and type(tog.SetValue) == "function" then
        pcall(tog.SetValue, tog, boolVal)
    end
end

local function syncOption(hub, key, val)
    Config.set(key, val)
    if hub and type(hub.setControlValue) == "function" then
        pcall(hub.setControlValue, hub, key, val, true)
        return
    end
    local opt = hub and hub.Options and hub.Options[key]
    if opt and type(opt.SetValue) == "function" then
        pcall(opt.SetValue, opt, tostring(val))
    end
end

local function addBreakpointCandidates(list, snap)
    local snapBps = type(snap) == "table" and type(snap.breakpoints) == "table" and snap.breakpoints or nil
    for _, stat in ipairs(TRAIN_STATS) do
        local bp = snapBps and snapBps[stat] or nil
        if bp == nil then
            local okBp, fetched = pcall(Registry.getNextTrainingBreakpoint, stat)
            if okBp and type(fetched) == "table" then
                bp = fetched
            end
        end
        if type(bp) == "table" then
            local pct = tonumber(bp.progressPct) or 0
            local jump = tonumber(bp.jumpMult) or 1
            if pct >= 75 and jump >= 2 then
                local need = math.max(0, (tonumber(bp.req) or 0) - (tonumber(bp.current) or 0))
                local rateSec = (type(snap) == "table" and type(snap.rates) == "table" and tonumber(snap.rates[stat]))
                    or (tonumber(State.getRollingRatePerSec(stat)) or 0)
                local etaOrNeed
                if isFinite(rateSec) and rateSec > 0 and need > 0 then
                    etaOrNeed = State.formatDuration(need / rateSec)
                else
                    etaOrNeed = "Need " .. State.formatNumber(need)
                end
                table.insert(list, {
                    id = "snipe_" .. stat,
                    score = 90 + (pct * 0.1),
                    left = "SNIPE " .. stat,
                    mid = tostring(bp.label or (stat .. " Next Tier")),
                    right = string.format("x%s | %s", State.formatNumber(jump), etaOrNeed),
                    sub = "Tap: Switch to " .. stat .. " push",
                    pct = math.clamp(pct, 0, 100),
                    color = "gold",
                    actionKind = "push_stat",
                    actionArg = stat,
                })
            end
        end
    end
end

local function addClaimCandidate(list, snap)
    local giftInfo = type(snap) == "table" and type(snap.pendingGift) == "table" and snap.pendingGift or nil
    if not giftInfo and type(State.getPendingTokenGiftInfo) == "function" then
        local okGift, fetched = pcall(State.getPendingTokenGiftInfo)
        if okGift and type(fetched) == "table" then
            giftInfo = fetched
        end
    end
    local giftAmt = tonumber((giftInfo and giftInfo.amount) or (snap and snap.pendingTokenGift) or (type(State.getPendingTokenGift) == "function" and State.getPendingTokenGift()) or 0) or 0
    local giftKind = (giftInfo and type(giftInfo.kind) == "string" and #giftInfo.kind > 0) and giftInfo.kind or nil

    if giftAmt > 0 then
        table.insert(list, {
            id = "claim_token_gift",
            score = 99,
            left = "TOP-UP",
            mid = "Claim +" .. State.formatNumber(giftAmt) .. " Top-Up (" .. tostring(giftKind or "Gift") .. ")",
            right = "READY",
            sub = "Tap: Claim Rank Token Top-Up now",
            pct = 100,
            color = "active",
            actionKind = "claim_token_gift",
            actionArg = giftKind,
        })
    end

    local mainReady = false
    pcall(function()
        mainReady = QuestService.isMainQuestReady() == true
    end)

    local specialReadyName = nil
    local evSnap = type(snap) == "table" and type(snap.liveEvents) == "table" and snap.liveEvents or nil
    if not evSnap then
        pcall(function()
            evSnap = Registry.getLiveEventsSnapshot()
        end)
    end
    if type(evSnap) == "table" and type(evSnap.quests) == "table" then
        for _, q in ipairs(evSnap.quests) do
            if type(q) == "table" and q.claimed ~= true and q.readyToClaim == true then
                specialReadyName = tostring(q.name or q.id or "Special Quest")
                break
            end
        end
    end

    if (not mainReady) and (not specialReadyName) then
        return
    end

    local parts = {}
    if mainReady then
        table.insert(parts, "Main Quest Ready")
    end
    if specialReadyName then
        table.insert(parts, specialReadyName)
    end
    table.insert(list, {
        id = "claim_rewards",
        score = 93,
        left = "CLAIM",
        mid = table.concat(parts, " | "),
        right = "READY",
        sub = "Tap: Claim ready quest, gift & collection rewards",
        pct = 100,
        color = "active",
        actionKind = "claim_rewards",
        actionArg = nil,
    })
end

local function addUpgradeCandidate(list, snap)
    local okAllowed, allowed = pcall(UpgradeService.getAllowedStats)
    if not okAllowed or type(allowed) ~= "table" or #allowed == 0 then
        return
    end
    local snapStats = type(snap) == "table" and type(snap.stats) == "table" and snap.stats or nil
    local snapUps = type(snap) == "table" and type(snap.upgrades) == "table" and snap.upgrades or nil
    local tokens = tonumber(snapStats and snapStats.Tokens) or tonumber(State.getStat("Tokens")) or 0
    local reserve = math.max(0, tonumber(Config.get("up_token_reserve")) or 0)
    local bestSave = nil

    for _, code in ipairs(allowed) do
        local cached = snapUps and snapUps[code] or nil
        local price, nextMulti
        if type(cached) == "table" then
            price = tonumber(cached.price) or 0
            nextMulti = tonumber(cached.nextMulti) or 0
        else
            local okInfo, p, nm = pcall(UpgradeService.getUpgradeInfo, code)
            price = okInfo and (tonumber(p) or 0) or 0
            nextMulti = okInfo and (tonumber(nm) or 0) or 0
        end
        if price > 0 then
            if tokens >= (price + reserve) then
                table.insert(list, {
                    id = "buy_multi_" .. tostring(code),
                    score = 95,
                    left = "BUY " .. tostring(code),
                    mid = "Multi x" .. State.formatNumber(nextMulti),
                    right = State.formatNumber(price) .. " Tok",
                    sub = "Tap: Upgrade " .. tostring(code) .. " multiplier now",
                    pct = 100,
                    color = "active",
                    actionKind = "buy_multi",
                    actionArg = tostring(code),
                })
                return
            end
            local pct = math.clamp((tokens / price) * 100, 0, 99.9)
            if (not bestSave) or pct > bestSave.pct then
                bestSave = {
                    code = tostring(code),
                    price = price,
                    nextMulti = nextMulti,
                    pct = pct,
                }
            end
        end
    end

    if bestSave then
        table.insert(list, {
            id = "save_multi_" .. bestSave.code,
            score = 52 + math.min(24, bestSave.pct * 0.24),
            left = "SAVE " .. bestSave.code,
            mid = string.format("x%s (%s/%s)", State.formatNumber(bestSave.nextMulti), State.formatNumber(tokens), State.formatNumber(bestSave.price)),
            right = string.format("%.0f%%", bestSave.pct),
            sub = "Tap: Try " .. bestSave.code .. " upgrade once affordable",
            pct = bestSave.pct,
            color = "blitz",
            actionKind = "buy_multi",
            actionArg = bestSave.code,
        })
    end
end

local function addPartialPayCandidate(list, snap)
    local partialDisabled = (Config.get("up_partial_pay_enabled") == false)
    local manualMode = (Config.get("up_auto_multi") ~= true)
    if not (partialDisabled or manualMode) then
        return
    end
    local snapStats = type(snap) == "table" and type(snap.stats) == "table" and snap.stats or nil
    local tokens = tonumber(snapStats and snapStats.Tokens) or tonumber(State.getStat("Tokens")) or 0
    local minTokens = tonumber(Config.get("up_partial_min_tokens")) or 50000
    if tokens < minTokens then
        return
    end
    local stat = tostring((type(snap) == "table" and snap.activeStat) or State.activeTrainStat or Config.get("tr_stat") or "FS")
    local bd = (type(snap) == "table" and type(snap.multipliers) == "table" and snap.multipliers[stat]) or nil
    if type(bd) ~= "table" and type(State.getMultiplierBreakdown) == "function" then
        local okBd, fetched = pcall(State.getMultiplierBreakdown, stat)
        if okBd and type(fetched) == "table" then
            bd = fetched
        end
    end
    if type(bd) ~= "table" or bd.isMaxed == true then
        return
    end
    local fullPrice = tonumber(bd.fullPrice) or 0
    local remainingPrice = tonumber(bd.remainingPrice) or 0
    local base = tonumber(bd.base) or 1
    local nextMulti = tonumber(bd.nextMulti) or 0
    local paid = tonumber(bd.paid) or 0
    local paidRatio = tonumber(bd.paidRatio) or 0
    local effectiveMulti = tonumber(bd.effectiveMulti) or base
    if fullPrice <= 0 or remainingPrice <= tokens or nextMulti <= base or effectiveMulti <= 0 then
        return
    end
    local deltaRatio = math.clamp(tokens / fullPrice, 0, math.max(0, 1 - paidRatio))
    local newEffective = math.min(nextMulti, effectiveMulti + (nextMulti - base) * deltaRatio)
    local boostPct = ((newEffective - effectiveMulti) / effectiveMulti) * 100
    if not isFinite(boostPct) or boostPct <= 0 then
        return
    end
    table.insert(list, {
        id = "partial_pay_" .. stat,
        score = 91.5,
        left = "Partial-Pay " .. stat,
        mid = string.format("+%.1f%% speed now! (%s/%s)", boostPct, State.formatNumber(tokens), State.formatNumber(remainingPrice)),
        right = State.formatNumber(tokens) .. " Tok",
        sub = "Tap: Partial-Pay " .. stat .. " (v1.41 instant boost)",
        pct = math.clamp(((paid + tokens) / fullPrice) * 100, 0, 100),
        color = "gold",
        actionKind = "partial_pay_multi",
        actionArg = stat,
    })
end

local function addPackCandidate(list, snap)
    local nextId = nil
    local x9Cost = 0
    local pc = type(snap) == "table" and type(snap.packCompletion) == "table" and snap.packCompletion or nil
    if pc and pc.nextId ~= nil and (tonumber(pc.x9Cost) or 0) > 0 then
        nextId = pc.nextId
        x9Cost = tonumber(pc.x9Cost) or 0
    else
        local okSum, _, idFromSum = pcall(GearService.getPackPlannerSummary)
        if not okSum or idFromSum == nil then
            return
        end
        nextId = idFromSum
        local okPacks, packs = pcall(Registry.getPacks)
        if not okPacks or type(packs) ~= "table" then
            return
        end
        local price = 0
        for _, p in ipairs(packs) do
            if type(p) == "table" and p.id == nextId then
                price = tonumber(p.price) or 0
                break
            end
        end
        if price <= 0 then
            return
        end
        x9Cost = price * 9
    end
    local snapStats = type(snap) == "table" and type(snap.stats) == "table" and snap.stats or nil
    local shards = tonumber(snapStats and snapStats.Shards) or tonumber(State.getStat("Shards")) or 0
    if shards >= x9Cost then
        table.insert(list, {
            id = "pack_x9_" .. tostring(nextId),
            score = 92,
            left = "PACK #" .. tostring(nextId),
            mid = "x9 Ready (+DMG Coll)",
            right = State.formatNumber(x9Cost) .. " Shd",
            sub = "Tap: Roll Pack #" .. tostring(nextId) .. " (x9)",
            pct = 100,
            color = "gold",
            actionKind = "roll_pack",
            actionArg = nextId,
        })
    end
end

local function addShopCollectionCandidate(list)
    local okUn, unowned = pcall(GearService.getUnownedShopCollectionItems)
    if not okUn or type(unowned) ~= "table" or #unowned == 0 then
        return
    end
    local item = unowned[1]
    if type(item) ~= "table" then
        return
    end
    local price = tonumber(item.price) or 0
    local shards = tonumber(State.getStat("Shards")) or 0
    local reserve = math.max(0, tonumber(Config.get("pack_shard_reserve")) or 0)
    if price > 0 and (shards - price) >= reserve then
        table.insert(list, {
            id = "buy_shop_" .. tostring(item.id),
            score = 91,
            left = "SHOP ITEM",
            mid = tostring(item.name) .. " (+Coll)",
            right = State.formatNumber(price) .. " Shd",
            sub = "Tap: Buy " .. tostring(item.name) .. " for permanent bonus",
            pct = 100,
            color = "gold",
            actionKind = "buy_shop_item",
            actionArg = item.id,
        })
    end
end

local function addTimeCoinAndGuardianCandidate(list)
    local okTc, tc = pcall(State.getTimeCoinInfo)
    if okTc and type(tc) == "table" then
        local coins = tonumber(tc.coins) or 0
        local x2 = type(tc.x2SkillSpeed) == "table" and tc.x2SkillSpeed or nil
        if x2 and x2.owned ~= true then
            local price = (tonumber(x2.price) or 0) > 0 and tonumber(x2.price) or X2_SPEED_DEFAULT_PRICE
            if coins >= price then
                table.insert(list, {
                    id = "buy_x2_speed",
                    score = 94,
                    left = "BUY x2 SPD",
                    mid = "TimeCoin x2 Skill Speed",
                    right = State.formatNumber(price) .. " TC",
                    sub = "Tap: Purchase x2 Skill Speed pass",
                    pct = 100,
                    color = "gold",
                    actionKind = "buy_x2_speed",
                    actionArg = nil,
                })
                return
            end
            if tc.loaded == true then
                local pct = math.clamp((coins / price) * 100, 0, 99.9)
                table.insert(list, {
                    id = "save_x2_speed",
                    score = 45,
                    left = "TIMECOINS",
                    mid = "x2 Skill Speed Target",
                    right = string.format("%d/%d TC", math.floor(coins), math.floor(price)),
                    sub = string.format("Passive +%d TC/hr | Need %d more", tonumber(tc.coinsPerHour) or 1, math.max(0, math.floor(price - coins))),
                    pct = pct,
                    color = "muted",
                    actionKind = "none",
                    actionArg = nil,
                })
                return
            end
        end
    end

    local okG, gInfo = pcall(State.getGuardianInfo)
    if okG and type(gInfo) == "table" and gInfo.powerSenseUnlocked ~= true then
        local ptsNeed = tonumber(gInfo.pointsNeeded) or tonumber(gInfo.shortfall) or 0
        local label = (ptsNeed > 0) and ("Need " .. State.formatNumber(ptsNeed) .. " Squad Pts") or "Unlock Guardian Sense"
        table.insert(list, {
            id = "guardian_pts",
            score = 35,
            left = "GUARDIAN",
            mid = label,
            right = "POWER SENSE",
            sub = "Stay active in squad to earn points",
            pct = tonumber(gInfo.progressPct) or 0,
            color = "muted",
            actionKind = "none",
            actionArg = nil,
        })
    end
end

-- --- Public API ---
function Oracle.getAutoSnipeTarget(minPct)
    local threshold = tonumber(minPct) or tonumber(Config.get("tr_auto_snipe_min_pct")) or 90
    if type(Registry.getNextTrainingBreakpoint) ~= "function" then
        return nil
    end
    local best = nil
    local bestScore = -1
    for _, stat in ipairs(TRAIN_STATS) do
        local okBp, bp = pcall(Registry.getNextTrainingBreakpoint, stat)
        if okBp and type(bp) == "table" and bp.unlocked ~= false then
            local pct = tonumber(bp.progressPct) or 0
            local jm = tonumber(bp.jumpMult) or 1
            local req = tonumber(bp.req) or 0
            local cur = tonumber(bp.current) or (tonumber(State.getStat(stat)) or 0)
            if pct >= threshold and jm >= 2 and req > cur then
                local areaUnlocked = true
                if type(Registry.getTrainingAreas) == "function" then
                    local okAreas, areas = pcall(Registry.getTrainingAreas, stat)
                    if okAreas and type(areas) == "table" and #areas > 0 then
                        areaUnlocked = false
                        for _, a in ipairs(areas) do
                            if type(a) == "table" and a.verified == true then
                                if type(Registry.canUseTrainingArea) ~= "function" or Registry.canUseTrainingArea(a, stat) then
                                    areaUnlocked = true
                                    break
                                end
                            end
                        end
                    end
                end
                if areaUnlocked then
                    local score = 90 + (pct * 0.1) + math.min(5, jm * 0.1)
                    if score > bestScore then
                        bestScore = score
                        best = {
                            stat = stat,
                            targetReq = req,
                            label = tostring(bp.label or (stat .. " Next Tier")),
                            jumpMult = jm,
                            pct = pct,
                        }
                    end
                end
            end
        end
    end
    return best
end

function Oracle.getRecommendations(snap, _ctx)
    local candidates = {}
    addBreakpointCandidates(candidates, snap)
    addClaimCandidate(candidates, snap)
    addUpgradeCandidate(candidates, snap)
    addPartialPayCandidate(candidates, snap)
    addPackCandidate(candidates, snap)
    addShopCollectionCandidate(candidates)
    addTimeCoinAndGuardianCandidate(candidates)

    table.sort(candidates, function(a, b)
        if (a.score or 0) ~= (b.score or 0) then
            return (a.score or 0) > (b.score or 0)
        end
        return tostring(a.id) < tostring(b.id)
    end)

    local top = {}
    for i = 1, math.min(MAX_RECS, #candidates) do
        top[i] = candidates[i]
    end
    return top
end

function Oracle.execute(rec, hub, ctx)
    if type(rec) ~= "table" then
        return false, "Invalid recommendation"
    end
    local kind = tostring(rec.actionKind or "none")
    local arg = rec.actionArg

    if kind == "push_stat" then
        local stat = tostring(arg or "FS")
        if ctx and type(ctx.onOraclePushStat) == "function" then
            local okCb, okRes, msg = pcall(ctx.onOraclePushStat, stat)
            if okCb then
                return okRes == true, tostring(msg or ("Switched to " .. stat .. " push"))
            end
        end
        syncToggle(hub, "pause_all", false)
        syncToggle(hub, "cb_enabled", false)
        syncToggle(hub, "tr_enabled", true)
        syncToggle(hub, "dash_cb_enabled", false)
        syncToggle(hub, "dash_tr_enabled", true)
        syncOption(hub, "tr_mode", "Single Stat")
        syncOption(hub, "tr_stat", stat)
        if stat == "BT" then
            syncOption(hub, "tr_bt_mode", "Death-Train")
            syncToggle(hub, "tr_bt_hp_retreat", true)
            syncToggle(hub, "tr_auto_chain", true)
        end
        State.setPaused(State.updateGuardPaused == true)
        Config.flushIfDirty(true)
        return true, "Switched to " .. stat .. " push"
    end

    if kind == "claim_token_gift" then
        local giftKind = (type(arg) == "string" and #arg > 0) and arg or nil
        local okCall, okFire = pcall(State.fireRemote, giftKind and { "TokenGift_Request", "Claim", giftKind } or { "TokenGift_Request", "Claim" })
        if not okCall then
            return false, "Token Top-Up error: " .. tostring(okFire)
        end
        return okFire == true, okFire and ("Claiming Token Top-Up (" .. tostring(giftKind or "Gift") .. ")") or "Token Top-Up claim failed"
    end

    if kind == "partial_pay_multi" then
        local code = tostring(arg or "")
        if code == "" then
            return false, "No stat code specified"
        end
        local okCall, okUp, msg = pcall(UpgradeService.upgradeStat, code, { allowPartial = true })
        if not okCall then
            return false, "Partial-Pay error: " .. tostring(okUp)
        end
        return okUp == true, tostring(msg or (okUp and ("Partial-Paid " .. code .. " multiplier") or (code .. " partial-pay failed")))
    end

    if kind == "claim_rewards" then
        task.spawn(function()
            pcall(QuestService.claimMainNow, true)
            pcall(QuestService.claimDailyNow)
            pcall(QuestService.claimWeeklyNow)
            pcall(QuestService.claimCollectionsNow)
            pcall(QuestService.claimIndexSetsNow)
        end)
        return true, "Claiming ready quests & rewards"
    end

    if kind == "buy_multi" then
        local code = tostring(arg or "")
        if code == "" then
            return false, "No stat code specified"
        end
        local okCall, okUp = pcall(UpgradeService.upgradeStat, code)
        if not okCall then
            return false, "Upgrade error: " .. tostring(okUp)
        end
        return okUp == true, okUp and ("Upgraded " .. code .. " multiplier") or (code .. " upgrade not ready yet")
    end

    if kind == "roll_pack" then
        local packId = tonumber(arg)
        if not packId then
            return false, "Invalid pack ID"
        end
        task.spawn(function()
            pcall(GearService.rollPack, packId, 9, { force = true })
        end)
        return true, "Rolling Pack #" .. tostring(packId) .. " (x9)"
    end

    if kind == "buy_shop_item" then
        local itemId = tostring(arg or "")
        if itemId == "" then
            return false, "No shop item specified"
        end
        local okCall, okBuy = pcall(GearService.buyShopItem, itemId)
        if not okCall then
            return false, "Shop error: " .. tostring(okBuy)
        end
        return okBuy == true, okBuy and ("Purchased shop item " .. itemId) or ("Shop purchase failed: " .. itemId)
    end

    if kind == "buy_x2_speed" then
        local okCall, okBuy, msg = pcall(UpgradeService.buyX2SkillSpeedNow)
        if not okCall then
            return false, "TimeCoin error: " .. tostring(okBuy)
        end
        return okBuy == true, tostring(msg or (okBuy and "Purchased x2 Skill Speed" or "x2 Skill Speed purchase failed"))
    end

    return false, "Informational only: " .. tostring(rec.left or "Oracle")
end

return Oracle
