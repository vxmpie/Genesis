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
    Config.set(key, val == true)
    local tog = hub and hub.Toggles and hub.Toggles[key]
    if tog and type(tog.SetValue) == "function" then
        pcall(tog.SetValue, tog, val == true)
    end
end

local function syncOption(hub, key, val)
    Config.set(key, val)
    local opt = hub and hub.Options and hub.Options[key]
    if opt and type(opt.SetValue) == "function" then
        pcall(opt.SetValue, opt, tostring(val))
    end
end

local function addBreakpointCandidates(list)
    for _, stat in ipairs(TRAIN_STATS) do
        local okBp, bp = pcall(Registry.getNextTrainingBreakpoint, stat)
        if okBp and type(bp) == "table" then
            local pct = tonumber(bp.progressPct) or 0
            local jump = tonumber(bp.jumpMult) or 1
            if pct >= 75 and jump >= 2 then
                local need = math.max(0, (tonumber(bp.req) or 0) - (tonumber(bp.current) or 0))
                local rateSec = tonumber(State.getRollingRatePerSec(stat)) or 0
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
    local giftAmt = tonumber((snap and snap.pendingTokenGift) or (type(State.getPendingTokenGift) == "function" and State.getPendingTokenGift()) or 0) or 0
    local mainReady = false
    pcall(function()
        mainReady = QuestService.isMainQuestReady() == true
    end)

    local specialReadyName = nil
    pcall(function()
        local evSnap = Registry.getLiveEventsSnapshot()
        if type(evSnap) == "table" and type(evSnap.quests) == "table" then
            for _, q in ipairs(evSnap.quests) do
                if type(q) == "table" and q.claimed ~= true and q.readyToClaim == true then
                    specialReadyName = tostring(q.name or q.id or "Special Quest")
                    break
                end
            end
        end
    end)

    if giftAmt <= 0 and (not mainReady) and (not specialReadyName) then
        return
    end

    local parts = {}
    if giftAmt > 0 then
        table.insert(parts, "4x Gift +" .. State.formatNumber(giftAmt) .. " Tok")
    end
    if mainReady then
        table.insert(parts, "Main Quest Ready")
    end
    if specialReadyName then
        table.insert(parts, specialReadyName)
    end
    table.insert(list, {
        id = "claim_rewards",
        score = (giftAmt > 0) and 98 or 93,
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

local function addUpgradeCandidate(list)
    local okAllowed, allowed = pcall(UpgradeService.getAllowedStats)
    if not okAllowed or type(allowed) ~= "table" or #allowed == 0 then
        return
    end
    local tokens = tonumber(State.getStat("Tokens")) or 0
    local reserve = math.max(0, tonumber(Config.get("up_token_reserve")) or 0)
    local bestSave = nil

    for _, code in ipairs(allowed) do
        local okInfo, price, nextMulti = pcall(UpgradeService.getUpgradeInfo, code)
        price = okInfo and (tonumber(price) or 0) or 0
        nextMulti = okInfo and (tonumber(nextMulti) or 0) or 0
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

local function addPackCandidate(list)
    local okSum, _, nextId = pcall(GearService.getPackPlannerSummary)
    if not okSum or nextId == nil then
        return
    end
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
    local x9Cost = price * 9
    local shards = tonumber(State.getStat("Shards")) or 0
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
    addBreakpointCandidates(candidates)
    addClaimCandidate(candidates, snap)
    addUpgradeCandidate(candidates)
    addPackCandidate(candidates)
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
