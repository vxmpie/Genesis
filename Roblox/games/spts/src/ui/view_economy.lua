-- --- Modules ---
local Config = require("config")
local Registry = require("registry")
local State = require("state")
local CombatService = require("services/combat_service")
local GearService = require("services/gear_service")
local QuestService = require("services/quest_service")
local TrainService = require("services/train_service")
local UpgradeService = require("services/upgrade_service")
local Telemetry = require("ui/telemetry")
local TelemetrySnapshot = require("ui/telemetry_snapshot")
local Theme = require("ui/theme")

-- --- Constants ---
local STAT_CODES = { "FS", "BT", "PP", "MS", "JF" }

-- --- Module ---
local ViewEconomy = {}

-- --- Helpers ---
local function notifyUser(ctx, title, text, dur, accent)
    local host = (type(ctx) == "table") and (ctx.os or ctx.kernel) or nil
    if host and type(host.notify) == "function" then
        pcall(host.notify, host, title, text, dur or 2.5, accent or "accent")
    end
end

local function buildPackOptions()
    local opts = {}
    local ok, packs = pcall(Registry.getPacks)
    if ok and type(packs) == "table" then
        for _, p in ipairs(packs) do
            if type(p) == "table" and p.label then
                table.insert(opts, tostring(p.label))
            end
        end
    end
    if #opts == 0 then
        table.insert(opts, "#1 Default Pack")
    end
    return opts
end

local function buildShopOptions()
    local opts = {}
    local lookup = {}
    local ok, items = pcall(Registry.getShopItems)
    if ok and type(items) == "table" then
        for _, it in ipairs(items) do
            if type(it) == "table" and it.label then
                local lbl = tostring(it.label)
                table.insert(opts, lbl)
                lookup[lbl] = it.id
            end
        end
    end
    if #opts == 0 then
        table.insert(opts, "(No Shop Items Loaded)")
    end
    return opts, lookup
end

local function buildSkinOptions()
    local opts = {}
    local lookup = {}
    local ok, items = pcall(GearService.getEquippableSkinItems)
    if ok and type(items) == "table" then
        for _, item in ipairs(items) do
            local opt = string.format("%s | %s [%s]", tostring(item.uid), tostring(item.name), tostring(item.slotName))
            lookup[opt] = {
                uid = tostring(item.uid),
                slotName = tostring(item.slotName),
            }
            table.insert(opts, opt)
        end
    end
    if #opts == 0 then
        table.insert(opts, "(No Skins Found)")
    end
    return opts, lookup
end

local function buildEventNpcOptions()
    local opts = {}
    local lookup = {}
    local ok, snap = pcall(Registry.getLiveEventsSnapshot)
    local npcs = (ok and type(snap) == "table" and type(snap.npcs) == "table") and snap.npcs or {}
    for _, n in ipairs(npcs) do
        if type(n) == "table" and type(n.key) == "string" and #n.key > 0 then
            local lbl = string.format("%s (%s)", tostring(n.name or n.key), tostring(n.kind or "NPC"))
            table.insert(opts, lbl)
            lookup[lbl] = n.key
        end
    end
    if #opts == 0 then
        table.insert(opts, "(No Live Event NPCs)")
    end
    return opts, lookup
end

local function formatQuestPriorityText()
    local nextTarget = QuestService.getNextPrioritizedTarget()
    local okSum, pSum = pcall(QuestService.getPeriodicFilterSummary)
    local sum = (okSum and type(pSum) == "table") and pSum or {}
    local lines = {}
    if nextTarget then
        local okEta, eta = pcall(QuestService.getActiveTrainingEta, nextTarget.statCode or State.activeTrainStat)
        local goalLine = "Goal: Active"
        if okEta and type(eta) == "table" and eta.stat then
            local req = math.max(1, tonumber(eta.req) or 1)
            local cur = tonumber(eta.current) or 0
            local rateHr = (tonumber(eta.ratePerSec) or 0) * 3600
            goalLine = string.format(
                "%s %s / %s (%s) | %s/h | ETA %s",
                Theme.escapeRichText(eta.stat),
                State.formatNumber(cur),
                State.formatNumber(req),
                State.formatPct((cur / req) * 100),
                State.formatNumber(rateHr),
                Theme.escapeRichText(eta.etaText or "?")
            )
        end
        table.insert(lines, string.format(
            '<font color="#F5B82E"><b>Active [%s]:</b></font> %s (%s)\n%s',
            Theme.escapeRichText(nextTarget.questType),
            Theme.escapeRichText(nextTarget.name),
            Theme.escapeRichText(nextTarget.statCode or "Mob"),
            goalLine
        ))
    else
        table.insert(lines, '<font color="#34D399"><b>Quest Priority Router:</b></font> All eligible quests complete / fallback')
    end
    local extras = {}
    local skipped = tonumber(sum.totalSkipped) or 0
    if skipped > 0 then
        table.insert(extras, string.format("Skipped D:%d/W:%d", tonumber(sum.dailySkipped) or 0, tonumber(sum.weeklySkipped) or 0))
    end
    if type(sum.promotedDailyKey) == "string" and #sum.promotedDailyKey > 0 then
        table.insert(extras, "Promoted: " .. sum.promotedDailyKey)
    end
    if (tonumber(sum.alivePending) or 0) > 0 then
        table.insert(extras, "AL:" .. tostring(sum.alivePending) .. " pending")
    end
    if #extras > 0 then
        table.insert(lines, Theme.escapeRichText(table.concat(extras, " | ")))
    end
    return table.concat(lines, "\n")
end

local function buildPeriodicRowsWithBadges(maxRows)
    local ok, rows = pcall(Telemetry.getPeriodicQuestRows, maxRows or 6)
    local list = (ok and type(rows) == "table") and rows or {}
    local okSp, sprint = pcall(QuestService.getSprintStatus)
    local sprintKey = (okSp and type(sprint) == "table" and sprint.active == true) and tostring(sprint.questKey or "") or ""
    for _, r in ipairs(list) do
        if type(r) == "table" then
            if r.mid == "PROMO" then
                r.mid = "[Promoted]"
                r.color = "active"
            end
            if sprintKey ~= "" and string.find(tostring(r.left or ""), sprintKey, 1, true) then
                r.mid = (r.mid == "[Promoted]") and "[Promoted][Sprint]" or "[Sprint]"
                r.color = "gold"
            end
        end
    end
    return list
end

local function buildPartialMultiplierRows(snap, ctx)
    local stats = (type(snap) == "table" and type(snap.stats) == "table") and snap.stats or {}
    local tokens = tonumber(stats.Tokens) or tonumber(State.getStat("Tokens")) or 0
    local multis = (type(snap) == "table" and type(snap.multipliers) == "table") and snap.multipliers or {}
    local rows = {}

    for _, code in ipairs(STAT_CODES) do
        local bd = multis[code]
        if type(bd) ~= "table" and type(State.getMultiplierBreakdown) == "function" then
            local okBd, fetched = pcall(State.getMultiplierBreakdown, code)
            if okBd and type(fetched) == "table" then
                bd = fetched
            end
        end
        local base = tonumber(bd and bd.base) or tonumber(State.getMultiplier(code)) or 1
        local eff = tonumber(bd and bd.effectiveMulti) or base
        local paid = math.max(0, tonumber(bd and bd.paid) or 0)
        local fullPrice = tonumber(bd and bd.fullPrice) or 0
        local remPrice = math.max(0, tonumber(bd and bd.remainingPrice) or (fullPrice > 0 and math.max(0, fullPrice - paid) or 0))
        local paidRatio = math.clamp(tonumber(bd and bd.paidRatio) or ((fullPrice > 0) and (paid / fullPrice) or 0), 0, 1)
        local isMaxed = (bd and bd.isMaxed == true) or (fullPrice <= 0)
        local isPartial = (bd and bd.isPartial == true) or (paid > 0 and remPrice > 0)
        local gainPct = (base > 0 and eff > base) and (((eff / base) - 1) * 100) or 0

        local midTxt
        local rightTxt
        local subTxt
        local barPct
        local col

        if isMaxed then
            midTxt = "x" .. State.formatNumber(base)
            rightTxt = "MAX"
            subTxt = "Max Multiplier Tier"
            barPct = 100
            col = "active"
        elseif isPartial then
            midTxt = string.format("x%s -> x%s (+%.1f%%)", State.formatNumber(base), State.formatNumber(eff), gainPct)
            rightTxt = State.formatNumber(remPrice) .. " left"
            subTxt = string.format("Paid %s / %s (%.1f%%) | Tap: Partial Buy", State.formatNumber(paid), State.formatNumber(fullPrice), paidRatio * 100)
            barPct = paidRatio * 100
            col = "orange"
        else
            local nextMulti = tonumber(bd and bd.nextMulti) or 0
            local affordable = (remPrice > 0 and tokens >= remPrice)
            midTxt = (nextMulti > base)
                and string.format("x%s -> x%s", State.formatNumber(base), State.formatNumber(nextMulti))
                or ("x" .. State.formatNumber(base))
            rightTxt = State.formatNumber(remPrice) .. " Tok"
            subTxt = string.format(
                "Paid 0 / %s | %s",
                State.formatNumber(fullPrice),
                affordable and "READY (Tap to Buy)" or string.format("%.0f%% funded (Tap: Partial)", math.clamp((tokens / math.max(1, fullPrice)) * 100, 0, 100))
            )
            barPct = math.clamp((tokens / math.max(1, fullPrice)) * 100, 0, 100)
            col = affordable and "active" or "gold"
        end

        local statCode = code
        table.insert(rows, {
            code = statCode,
            left = statCode,
            mid = midTxt,
            right = rightTxt,
            sub = subTxt,
            pct = barPct,
            color = col,
            active = isPartial,
            onTap = isMaxed and nil or function()
                local okBuy, reasonOrKind = UpgradeService.upgradeStat(statCode, { allowPartial = true })
                TelemetrySnapshot.invalidate()
                if okBuy then
                    notifyUser(ctx, "Multiplier", string.format("%s %s upgrade confirmed", statCode, tostring(reasonOrKind or "buy")), 2.5, "active")
                else
                    notifyUser(ctx, "Multiplier", string.format("%s: %s", statCode, tostring(reasonOrKind or "Skipped")), 2.5, "amber")
                end
                ViewEconomy.refresh(TelemetrySnapshot.get({ force = true }), ctx)
            end,
        })
    end
    return rows
end

local function formatPresenceAuraText()
    local eqTxt = Theme.getEquippedLoadoutText()
    local data = State.getClientData()
    local inv = (type(data) == "table" and type(data.Inventory) == "table") and data.Inventory or {}
    local aura = inv.Aura or inv.EquippedAura
    local presence = (type(data) == "table" and data.Presence) or inv.Presence
    local auraStr = (aura ~= nil and tostring(aura) ~= "") and tostring(aura) or "Auto"
    local presStr = (presence ~= nil and tostring(presence) ~= "") and tostring(presence) or "Standard"
    return string.format("%s\nPresence Aura: %s | Mode: %s", eqTxt, auraStr, presStr)
end

local function formatTimeCoinSummaryText()
    local sum = (type(State.getTimeCoinOfferSummary) == "function") and State.getTimeCoinOfferSummary() or nil
    if not sum or sum.loaded ~= true then
        return "TimeCoin Shop: Syncing..."
    end
    local offers = type(sum.activeOffers) == "table" and sum.activeOffers or {}
    local buyable = 0
    for _, o in ipairs(offers) do
        if type(o) == "table" and o.affordable == true then
            buyable = buyable + 1
        end
    end
    local x2Txt = sum.x2Owned and "x2SkillSpeed: OWNED" or string.format("x2SkillSpeed: -%s TC", State.formatNumber(sum.x2Shortfall or 0))
    return string.format(
        "TC: %s (+%s/hr) | %s | Offers: %d (%d buyable)",
        State.formatNumber(sum.coins or 0),
        State.formatNumber(sum.coinsPerHour or 1),
        x2Txt,
        #offers,
        buyable
    )
end

local function formatEventsSummaryText(snap)
    local evSnap = (type(snap) == "table" and type(snap.liveEvents) == "table") and snap.liveEvents or (Registry.getLiveEventsSnapshot() or {})
    local evList = evSnap.activeEvents or {}
    local header = #evList > 0 and (table.concat(evList, ", ") .. " Event: LIVE") or "No Active Live Events"
    local pilot = CombatService.getChristmasEventPilotStatus()
    local pilotLine = (type(pilot) == "table" and pilot.active == true)
        and ("\nPilot: " .. Theme.escapeRichText(tostring(pilot.status or "Running")))
        or ""
    local lines = {
        string.format('<font color="#F87171"><b>%s</b></font>', Theme.escapeRichText(header)),
        string.format("Training x2: %s%s", Theme.escapeRichText(tostring(evSnap.weekendStatus or "Unknown")), pilotLine),
    }
    for _, q in ipairs(evSnap.quests or {}) do
        if type(q) == "table" then
            local _, st = QuestService.getSpecialQuestStatus(q)
            table.insert(lines, string.format(
                "%s [%s] (%.1f%%)",
                Theme.escapeRichText(tostring(q.name or q.id or "Quest")),
                Theme.escapeRichText(tostring(st or "?")),
                tonumber(q.readinessPct) or 0
            ))
        end
    end
    return table.concat(lines, "\n")
end

local function formatRankSquadText()
    local s = State.getAllStats() or {}
    local sq = State.getSquadPointsInfo() or { gangName = "None" }
    local aliveMin = math.max(0, math.floor(tonumber(s.AliveTime) or 0))
    local tokMin = (type(State.getRankTokenPerMin) == "function" and tonumber(State.getRankTokenPerMin())) or 0
    local repBonus = (type(State.getReputationBonusInfo) == "function" and State.getReputationBonusInfo()) or { text = "None" }
    return string.format(
        "Rank: %s (#%d) | %s Tok/min\nRep Bonus: %s | Alive: %s\nSquad: %s | TP: %s\n%s",
        Theme.escapeRichText(tostring(s.Rank or "Unknown")),
        tonumber(State.getRankNumber()) or 0,
        tokMin > 0 and State.formatNumber(tokMin) or "N/A",
        Theme.escapeRichText(tostring(repBonus.text or "None")),
        State.formatDuration(aliveMin * 60),
        Theme.escapeRichText(tostring(sq.gangName or "None")),
        State.formatNumber(tonumber(s.TP) or 0),
        Theme.escapeRichText(tostring(TrainService.getNextRankETA() or ""))
    )
end

-- --- Sub-View Refreshers ---
local function refreshQuestsSubView(v)
    if v.overviewKpi then
        local okKpi, cells = pcall(Telemetry.getProgressionKpiCells)
        if okKpi and type(cells) == "table" then
            v.overviewKpi:setCells(cells)
        end
    end
    if v.periodicTable then
        v.periodicTable:setRows(buildPeriodicRowsWithBadges(6))
    end
    if v.questPriorityPara then
        v.questPriorityPara:setText(formatQuestPriorityText())
    end
    if v.mainQuestBar then
        local okT, targets = pcall(QuestService.getMainQuestTargets)
        if okT and type(targets) == "table" and #targets > 0 then
            local sumPct = 0
            for _, t in ipairs(targets) do
                local req = math.max(1, tonumber(t.req) or 1)
                sumPct = sumPct + math.clamp(((tonumber(t.current) or 0) / req) * 100, 0, 100)
            end
            local avg = sumPct / #targets
            v.mainQuestBar:setProgress(avg, "Sath Main Quest", State.formatPct(avg), avg >= 100 and "active" or "gold")
        else
            local curNo = tonumber(State.getStat("MainQuestNo")) or 0
            v.mainQuestBar:setProgress(curNo > 0 and 100 or 0, "Sath Main Quest", curNo > 0 and ("#" .. tostring(curNo)) or "Syncing...", curNo > 0 and "active" or "muted")
        end
    end
end

local function refreshMultipliersSubView(v, snap, ctx)
    if v.upgradeStatusPara then
        local ok, txt = pcall(UpgradeService.getAutoStatusText)
        if ok and type(txt) == "string" then
            v.upgradeStatusPara:setText(txt)
        end
    end
    if v.multiTable then
        v.multiTable:setRows(buildPartialMultiplierRows(snap, ctx))
    end
end

local function refreshGearSubView(v, snap)
    if v.presencePara then
        v.presencePara:setText(formatPresenceAuraText())
    end
    if v.smartLoadoutPara and type(GearService.getSmartLoadoutStatus) == "function" then
        local okSm, sm = pcall(GearService.getSmartLoadoutStatus)
        if okSm and type(sm) == "table" then
            v.smartLoadoutPara:setText(string.format("Smart Gear [%s]: %s", tostring(sm.context or "Idle"), tostring(sm.equippedSummary or "Standby")))
        end
    end
    if v.packBar then
        local ownedGroups = (type(snap) == "table" and type(snap.ownedPackGroups) == "table") and snap.ownedPackGroups or nil
        local okPacks, packs = pcall(Registry.getPacks)
        local packList = (okPacks and type(packs) == "table") and packs or {}
        local total = #packList
        local done = 0
        if ownedGroups ~= nil then
            for _, p in ipairs(packList) do
                if type(p) == "table" and p.id ~= nil then
                    local okOwn, isDone = pcall(GearService.isPackOwned, p.id, ownedGroups)
                    if okOwn and isDone == true then
                        done = done + 1
                    end
                end
            end
        elseif type(snap) == "table" and type(snap.packCompletion) == "table" then
            done = tonumber(snap.packCompletion.owned) or 0
            total = tonumber(snap.packCompletion.total) or total
        end
        local pct = total > 0 and math.clamp((done / total) * 100, 0, 100) or 0
        v.packBar:setProgress(pct, "Shard Packs", string.format("%d/%d (%.0f%%)", done, total, pct), (total > 0 and done >= total) and "active" or "gold")
    end
    if v.packPlannerPara then
        local okP, planTxt = pcall(function()
            return select(1, GearService.getPackPlannerSummary())
        end)
        if okP and type(planTxt) == "string" then
            v.packPlannerPara:setText(planTxt)
        end
    end
end

local function refreshEventsSubView(v, snap)
    local gift = (type(snap) == "table" and type(snap.pendingGift) == "table") and snap.pendingGift or nil
    if not gift and type(State.getPendingTokenGiftInfo) == "function" then
        local okG, gi = pcall(State.getPendingTokenGiftInfo)
        if okG and type(gi) == "table" then
            gift = gi
        end
    end
    gift = gift or { amount = 0, kind = nil, claimed = false }
    local amt = tonumber(gift.amount) or 0
    local kindStr = (type(gift.kind) == "string" and #gift.kind > 0) and gift.kind or "10x Top-Up"
    v.pendingGiftKind = gift.kind

    if v.giftHero then
        if amt > 0 then
            v.giftHero:setTitle("Token Top-Up Ready: +" .. State.formatNumber(amt))
            v.giftHero:setStatus("CLAIMABLE", "active")
            v.giftHero:setAccent("gold")
            v.giftHero:setBadge("10x TOP-UP", "gold")
            v.giftHero:setMetrics(string.format(
                'Kind: <b>%s</b> | Pending: <font color="#F5B82E"><b>%s Tokens</b></font>',
                Theme.escapeRichText(kindStr),
                State.formatNumber(amt)
            ))
        else
            v.giftHero:setTitle("Token Top-Up Banner")
            v.giftHero:setStatus("WAITING", "idle")
            v.giftHero:setAccent("muted")
            v.giftHero:setBadge(gift.claimed == true and "CLAIMED" or "STANDBY", gift.claimed == true and "active" or "muted")
            v.giftHero:setMetrics("No unclaimed Token Top-Up reward right now. Kind: " .. Theme.escapeRichText(kindStr))
        end
    end
    if v.eventsPara then
        v.eventsPara:setText(formatEventsSummaryText(snap))
    end
    if v.tcStatusPara then
        local okTc, txt = pcall(UpgradeService.getTimeCoinStatusText)
        v.tcStatusPara:setText((okTc and type(txt) == "string" and txt or "") .. "\n" .. formatTimeCoinSummaryText())
    end
    if v.rankSquadPara then
        v.rankSquadPara:setText(formatRankSquadText())
    end
end

-- --- Sub-View Builders ---
local function mountQuestsPanel(v, p, ctx)
    local overCard = p:addCard("Overview & Main Quest", {})
    v.overviewKpi = overCard:addKpiGrid({})
    v.mainQuestBar = overCard:addProgressBar({
        label = "Sath Main Quest",
        valueText = "0%",
        progress = 0,
        state = "gold",
    })
    overCard:addPairedButtons({
        label = "Claim Main",
        variant = "primary",
        onClick = function()
            local ok = QuestService.claimMainNow(true)
            notifyUser(ctx, "Quests", ok and "Claimed Sath Main Quest" or "Not ready to claim", 2, ok and "active" or "amber")
        end,
    }, {
        label = "Daily / Weekly",
        variant = "secondary",
        onClick = function()
            local c = QuestService.claimDailyNow() + QuestService.claimWeeklyNow()
            notifyUser(ctx, "Quests", "Claimed " .. tostring(c) .. " periodic quest(s)", 2, "active")
        end,
    })

    local perCard = p:addCard("Periodic Quests", {})
    v.periodicTable = perCard:addMetricTable({ maxRows = 6, rowHeight = 38, showBars = true })
    perCard:addPairedButtons({
        label = "Claim Collections",
        variant = "secondary",
        onClick = function()
            local c = QuestService.claimCollectionsNow()
            notifyUser(ctx, "Collections", "Claimed " .. tostring(c) .. " item reward(s)", 2, "active")
        end,
    }, {
        label = "Claim Index Sets",
        variant = "secondary",
        onClick = function()
            local c = QuestService.claimIndexSetsNow()
            notifyUser(ctx, "Hunt Index", "Claimed " .. tostring(c) .. " set reward(s)", 2, "active")
        end,
    })

    local routerCard = p:addCard("Quest Priority Router", {})
    v.questPriorityPara = routerCard:addParagraph("Loading...", { color = "text" })
    local choices = { "Daily", "Main", "Weekly", "Special", "None" }
    for idx = 1, 4 do
        local key = "q_priority_" .. tostring(idx)
        routerCard:addDropdown(key, {
            label = "Quest Priority #" .. tostring(idx),
            options = choices,
            default = tostring(Config.get(key) or choices[idx]),
        })
    end
    routerCard:addToggle("q_auto_main", { label = "Auto Claim Main Quest" })
    routerCard:addToggle("q_auto_daily", { label = "Auto Claim Daily Quests" })
    routerCard:addToggle("q_auto_weekly", { label = "Auto Claim Weekly Quests" })
    routerCard:addToggle("q_auto_collection", { label = "Auto Claim Collections" })
    routerCard:addToggle("q_auto_index", { label = "Auto Claim Index Sets" })
    routerCard:addToggle("q_auto_token_gift", { label = "Auto Claim Token Top-Up Gift" })
    routerCard:addToggle("q_auto_claim_legacy_trophy", { label = "Auto Raise Legacy Trophy" })
    routerCard:addToggle("q_pre_reset_sprint", { label = "Pre-Reset Sprint (Daily/Weekly)" })
    routerCard:addToggle("q_periodic_reset_gate", { label = "Skip Quests Past UTC Reset" })
    routerCard:addToggle("q_periodic_ev_routing", { label = "EV-per-Hour Quest Routing" })
    routerCard:addToggle("q_periodic_eta_filter", { label = "Skip Unreachable Periodic (ETA Filter)" })
    routerCard:addSlider("q_daily_max_eta_min", {
        label = "Max Daily ETA",
        min = 15,
        max = 720,
        step = 15,
        suffix = "m",
        visibleWhen = function() return Config.get("q_periodic_eta_filter") == true end,
    })
    routerCard:addSlider("q_weekly_max_eta_min", {
        label = "Max Weekly ETA",
        min = 60,
        max = 2880,
        step = 30,
        suffix = "m",
        visibleWhen = function() return Config.get("q_periodic_eta_filter") == true end,
    })
    routerCard:addToggle("q_auto_periodic_mob", { label = "Auto Periodic Mob Quests (MK1-4)" })

    local tutAcc = routerCard:addAccordion("Auto-Tutorial", false)
    tutAcc:addToggle("q_auto_tutorial", { label = "Auto Complete Tutorial Steps" })
end

local function mountMultipliersPanel(v, p, ctx)
    local ctrlCard = p:addCard("v1.41 Partial-Pay Controls", {})
    v.upgradeStatusPara = ctrlCard:addParagraph(UpgradeService.getAutoStatusText(), { color = "muted" })
    ctrlCard:addToggle("up_auto_multi", { label = "Auto Buy Multipliers" })
    ctrlCard:addToggle("up_partial_pay_enabled", { label = "Enable Partial-Pay Upgrades (v1.41)" })
    ctrlCard:addInput("up_partial_min_tokens", {
        label = "Partial-Pay Min Tokens",
        placeholder = "50000",
        numeric = true,
    })
    ctrlCard:addToggle("up_smart_detour_enabled", { label = "Smart ROI Detours & Quest Loans" })
    ctrlCard:addToggle("up_strict_priority", { label = "Strict Priority Saving" })
    ctrlCard:addDropdown("up_buy_mode", {
        label = "Auto-Buy Mode",
        options = { "Match Active Training", "Smart ROI (Min ETA)", "Priority Order", "Cheapest First" },
        default = tostring(Config.get("up_buy_mode") or "Match Active Training"),
    })
    ctrlCard:addMultiDropdown("up_multi_stats", {
        label = "Cheapest-Mode Stats",
        options = STAT_CODES,
        visibleWhen = function() return Config.get("up_buy_mode") == "Cheapest First" end,
    })
    ctrlCard:addInput("up_token_reserve", {
        label = "Keep Tokens Reserve",
        placeholder = "0",
        numeric = true,
    })

    local prioAcc = ctrlCard:addAccordion("Priority #1 - #5", false)
    local prioChoices = { "PP", "BT", "FS", "MS", "JF", "None" }
    for idx = 1, 5 do
        local key = "up_priority_" .. tostring(idx)
        prioAcc:addDropdown(key, {
            label = "Priority #" .. tostring(idx),
            options = prioChoices,
            default = tostring(Config.get(key) or "None"),
        })
    end

    local matrixCard = p:addCard("5-Stat Multiplier Matrix (Tap to Buy)", {})
    matrixCard:addParagraph("Tap any row to trigger Partial-Pay upgrade (orange bar = partial progress).", { color = "muted" })
    v.multiTable = matrixCard:addMetricTable({ maxRows = 5, rowHeight = 46, showBars = true })
end

local function mountGearPanel(v, p, ctx)
    local loadCard = p:addCard("Smart Loadout & Presence Aura", {})
    v.presencePara = loadCard:addParagraph(formatPresenceAuraText(), { color = "text" })
    v.smartLoadoutPara = loadCard:addParagraph("Smart Gear: Standby", { color = "muted" })
    loadCard:addToggle("gear_auto_best", { label = "Auto Equip Best Gear" })
    loadCard:addToggle("gear_auto_best_on_stat_switch", { label = "Auto Equip on Stat Switch (Presence)" })
    loadCard:addToggle("gear_smart_loadout_enabled", { label = "Smart Context Gear Loadout" })
    loadCard:addPairedButtons({
        label = "Equip Best",
        variant = "primary",
        onClick = function()
            GearService.equipBestNow()
            TelemetrySnapshot.invalidate()
            notifyUser(ctx, "Gear", "Equipped best equipment", 2, "active")
        end,
    }, {
        label = "Unequip All",
        variant = "danger",
        onClick = function()
            GearService.unequipAllNow()
            TelemetrySnapshot.invalidate()
            notifyUser(ctx, "Gear", "Unequipped all equipment", 2, "amber")
        end,
    })

    local packCard = p:addCard("Shard Packs", {})
    v.packBar = packCard:addProgressBar({
        label = "Shard Packs",
        valueText = "0/0",
        progress = 0,
        state = "gold",
    })
    v.packPlannerPara = packCard:addParagraph("Pack Planner: Loading...", { color = "muted" })
    local packOpts = buildPackOptions()
    local packDd = packCard:addDropdown("pack_select_dd", {
        label = "Shard Collector Pack",
        options = packOpts,
        default = Theme.findOptionByPattern(packOpts, Config.get("pack_id"), "^#(%d+)") or packOpts[1],
        configKey = "",
        onChange = function(val)
            Config.set("pack_id", tonumber(string.match(tostring(val), "^#(%d+)")) or 1)
        end,
    })
    packCard:addDropdown("pack_roll_count_dd", {
        label = "Roll Count",
        options = { "1", "3", "9" },
        default = tostring(Config.get("pack_roll_count") or 1),
        configKey = "",
        onChange = function(val)
            Config.set("pack_roll_count", tonumber(val) or 1)
        end,
    })
    packCard:addToggle("pack_auto_roll", { label = "Auto Roll Selected Pack" })
    packCard:addToggle("pack_smart_collection", { label = "Smart Cheapest-Incomplete Pack" })
    packCard:addToggle("pack_auto_advance", { label = "Auto Advance Next Pack" })
    packCard:addToggle("pack_require_top_wing", { label = "Require Top Wing Before Rolling" })
    packCard:addToggle("pack_stop_when_owned", { label = "Stop When Pack 100% Owned" })
    packCard:addToggle("pack_suppress_popup", { label = "Hide Roll Popup" })
    packCard:addInput("pack_shard_reserve", {
        label = "Shard Reserve Floor",
        placeholder = "0",
        numeric = true,
    })
    packCard:addPairedButtons({
        label = "Roll Pack",
        variant = "primary",
        onClick = function()
            local id = tonumber(Config.get("pack_id")) or 1
            local cnt = tonumber(Config.get("pack_roll_count")) or 1
            task.spawn(function()
                local ok = GearService.rollPack(id, cnt, { force = true })
                TelemetrySnapshot.invalidate()
                notifyUser(ctx, "Shard Pack", ok and string.format("Rolled Pack #%d x%d", id, cnt) or "Roll did not deduct Shards", 2.5, ok and "active" or "amber")
            end)
        end,
    }, {
        label = "Next Unowned",
        variant = "secondary",
        onClick = function()
            local _, nextId = GearService.getPackPlannerSummary()
            if not nextId then
                notifyUser(ctx, "Shard Pack", "All Shard Packs are 100% owned", 2.5, "active")
                return
            end
            Config.set("pack_id", nextId)
            local fresh = buildPackOptions()
            packDd:setOptions(fresh)
            packDd:setValue(Theme.findOptionByPattern(fresh, nextId, "^#(%d+)") or fresh[1], true)
            notifyUser(ctx, "Shard Pack", "Selected Pack #" .. tostring(nextId), 2, "gold")
        end,
    })

    local shopCard = p:addCard("Shop Collection Harvester", {})
    local shopOpts, shopLookup = buildShopOptions()
    local selectedShop = shopOpts[1]
    shopCard:addDropdown("shop_item_dd", {
        label = "Exclusive Shop Item",
        options = shopOpts,
        default = selectedShop,
        configKey = "",
        onChange = function(val)
            selectedShop = tostring(val)
        end,
    })
    shopCard:addToggle("gear_auto_buy_shop_collection", { label = "Auto-Buy Unowned Shop Collection" })
    shopCard:addPairedButtons({
        label = "Buy Selected",
        variant = "secondary",
        onClick = function()
            local id = shopLookup[selectedShop]
            if id then
                GearService.buyShopItem(id)
                notifyUser(ctx, "Shop", "Requested: " .. selectedShop, 2.5, "active")
            else
                notifyUser(ctx, "Shop", "No valid item selected", 2, "amber")
            end
        end,
    }, {
        label = "Buy Next Unowned",
        variant = "primary",
        onClick = function()
            local ok, item = GearService.buyNextUnownedShopItem(true)
            notifyUser(ctx, "Shop", ok and ("Requested: " .. tostring(item and item.name or "Item")) or "All owned / low Shards", 2.5, ok and "active" or "amber")
        end,
    })

    local skinAcc = shopCard:addAccordion("Skin Presets", false)
    local skinOpts, skinLookup = buildSkinOptions()
    local selectedSkin = skinOpts[1]
    local skinDd = skinAcc:addDropdown("gear_skin_select_dd", {
        label = "Select Skin Item",
        options = skinOpts,
        default = selectedSkin,
        configKey = "",
        onChange = function(val)
            selectedSkin = tostring(val)
        end,
    })
    skinAcc:addPairedButtons({
        label = "Equip Skin",
        variant = "secondary",
        onClick = function()
            local entry = skinLookup[selectedSkin]
            if entry and #entry.uid > 0 then
                local ok = GearService.equipSkin(entry.uid)
                notifyUser(ctx, "Skins", ok and ("Equipped " .. entry.uid) or "Equip failed", 2, ok and "active" or "amber")
            end
        end,
    }, {
        label = "Unequip Slot",
        variant = "secondary",
        onClick = function()
            local entry = skinLookup[selectedSkin]
            if entry and #entry.slotName > 0 then
                local ok = GearService.unequipSkin(entry.slotName)
                notifyUser(ctx, "Skins", ok and ("Unequipped " .. entry.slotName) or "Unequip failed", 2, ok and "active" or "amber")
            end
        end,
    })
    skinAcc:addPairedButtons({
        label = "Save Preset",
        variant = "secondary",
        onClick = function()
            local cnt = GearService.saveSkinPreset()
            notifyUser(ctx, "Skins", "Saved " .. tostring(cnt) .. " slot(s)", 2, "active")
        end,
    }, {
        label = "Apply Preset",
        variant = "primary",
        onClick = function()
            task.spawn(function()
                local cnt = GearService.applySkinPreset()
                notifyUser(ctx, "Skins", "Applied " .. tostring(cnt) .. " slot(s)", 2, "active")
            end)
        end,
    })
    skinAcc:addPairedButtons({
        label = "Refresh Skins",
        variant = "secondary",
        onClick = function()
            skinOpts, skinLookup = buildSkinOptions()
            selectedSkin = skinOpts[1]
            skinDd:setOptions(skinOpts)
            skinDd:setValue(selectedSkin, true)
        end,
    }, {
        label = "Unequip All",
        variant = "danger",
        onClick = function()
            local ok = GearService.unequipAllSkinsNow()
            notifyUser(ctx, "Skins", ok and "Unequipped all skins" or "Failed", 2, ok and "active" or "amber")
        end,
    })
end

local function mountEventsPanel(v, p, ctx)
    local giftCard = p:addCard("v1.41 Token Top-Up 10x Banner", {})
    v.giftHero = giftCard:addHeroCard({
        title = "Token Top-Up Banner",
        statusTag = "WAITING",
        statusState = "idle",
        accent = "muted",
        badge = "STANDBY",
        badgeColor = "muted",
        metrics = "Checking pending Token Top-Up gift...",
    })
    giftCard:addButton({
        label = "Claim Top-Up",
        variant = "primary",
        onClick = function()
            local giftKind = v.pendingGiftKind
            if not giftKind and type(State.getPendingTokenGiftInfo) == "function" then
                local okG, gi = pcall(State.getPendingTokenGiftInfo)
                if okG and type(gi) == "table" then
                    giftKind = gi.kind
                end
            end
            local okFire = State.fireRemote(giftKind and { "TokenGift_Request", "Claim", giftKind } or { "TokenGift_Request", "Claim" })
            TelemetrySnapshot.invalidate()
            notifyUser(ctx, "Token Top-Up", okFire and ("Claim sent (" .. tostring(giftKind or "default") .. ")") or "Claim failed", 2.5, okFire and "active" or "danger")
        end,
    })

    local evCard = p:addCard("Live Event Status & NPC Auto-Accept", {})
    v.eventsPara = evCard:addParagraph(formatEventsSummaryText(nil), { color = "text" })
    evCard:addToggle("event_xmas_auto_enabled", { label = "Auto Christmas Event Pilot" })
    evCard:addToggle("event_xmas_farm_armor", { label = "Farm Free 5/5 Krampus Armor" })
    evCard:addToggle("event_auto_farm_enabled", { label = "Auto-Farm Event Quest" })
    evCard:addSlider("event_min_readiness_pct", {
        label = "Min Readiness %",
        min = 0,
        max = 100,
        step = 1,
        suffix = "%",
    })
    evCard:addToggle("event_auto_accept_enabled", { label = "Auto-Accept Special Quests" })
    evCard:addToggle("event_auto_claim_enabled", { label = "Auto-Claim Special Quests" })

    local npcOpts, npcLookup = buildEventNpcOptions()
    local selectedNpc = npcOpts[1]
    local npcDd = evCard:addDropdown("event_npc_dd", {
        label = "Live Event NPC",
        options = npcOpts,
        default = selectedNpc,
        configKey = "",
        onChange = function(val)
            selectedNpc = tostring(val)
        end,
    })
    evCard:addPairedButtons({
        label = "Warp NPC",
        variant = "secondary",
        onClick = function()
            local npcKey = npcLookup[selectedNpc]
            if not npcKey then
                notifyUser(ctx, "Events", "No event NPC selected", 2, "amber")
                return
            end
            local ok, err = QuestService.tpToSpecialNpc(npcKey)
            notifyUser(ctx, "Events", ok and ("Warped to " .. selectedNpc) or tostring(err), 2, ok and "active" or "amber")
        end,
    }, {
        label = "Refresh NPCs",
        variant = "secondary",
        onClick = function()
            Registry.refresh()
            npcOpts, npcLookup = buildEventNpcOptions()
            selectedNpc = npcOpts[1]
            npcDd:setOptions(npcOpts)
            npcDd:setValue(selectedNpc, true)
            notifyUser(ctx, "Events", "Refreshed live event NPC list", 2, "info")
        end,
    })

    local tcCard = p:addCard("TimeCoin Shop & x2SkillSpeed", {})
    v.tcStatusPara = tcCard:addParagraph(formatTimeCoinSummaryText(), { color = "text" })
    tcCard:addToggle("up_auto_buy_x2_skill_speed", { label = "Auto-Buy x2SkillSpeed (799 TC)" })
    tcCard:addToggle("up_auto_buy_event_gear", { label = "Auto-Buy Event DMG Gear (TC)" })
    tcCard:addPairedButtons({
        label = "Buy x2SkillSpeed",
        variant = "primary",
        onClick = function()
            local ok, msg = UpgradeService.buyX2SkillSpeedNow()
            notifyUser(ctx, "Time Coins", ok and "Purchased x2SkillSpeed" or tostring(msg), 2.5, ok and "active" or "amber")
        end,
    }, {
        label = "Buy Active Offer",
        variant = "secondary",
        onClick = function()
            local snap = (type(State.getTimeCoinShopSnapshot) == "function") and State.getTimeCoinShopSnapshot() or {}
            if type(snap.offers) ~= "table" or next(snap.offers) == nil then
                notifyUser(ctx, "Time Coins", "No active TimeCoin offer", 2, "amber")
                return
            end
            local resolvedKey = snap.offers.Id or snap.offers.Name or snap.offers.Title
            if resolvedKey == nil then
                for k, entry in pairs(snap.offers) do
                    if type(entry) == "table" then
                        resolvedKey = k
                        break
                    end
                end
                if resolvedKey == nil then
                    resolvedKey = next(snap.offers)
                end
            end
            local key = tostring(resolvedKey or "active_offer")
            local ok, msg = UpgradeService.buyTimeCoinOffer(key, false)
            notifyUser(ctx, "Time Coins", ok and "Offer purchase sent" or tostring(msg), 2.5, ok and "active" or "amber")
        end,
    })

    local rankCard = p:addCard("Rank & Squad Summary", {})
    v.rankSquadPara = rankCard:addParagraph(formatRankSquadText(), { color = "text" })
end

-- --- Public API ---
function ViewEconomy.mount(ws, ctx)
    ctx = type(ctx) == "table" and ctx or {}
    local v = { pendingGiftKind = nil }
    ctx.viewEconomy = v

    v.tabs = ws:addSegmentedTabs({
        { id = "quests", label = "Quests" },
        { id = "multipliers", label = "Multipliers (1.41)" },
        { id = "gear", label = "Gear & Packs" },
        { id = "events", label = "Events & Coins" },
    }, {
        activeId = "quests",
        onChange = function()
            ViewEconomy.refresh(TelemetrySnapshot.get(), ctx)
        end,
    })

    mountQuestsPanel(v, v.tabs:getPanel("quests"), ctx)
    mountMultipliersPanel(v, v.tabs:getPanel("multipliers"), ctx)
    mountGearPanel(v, v.tabs:getPanel("gear"), ctx)
    mountEventsPanel(v, v.tabs:getPanel("events"), ctx)

    ViewEconomy.refresh(TelemetrySnapshot.get({ force = true }), ctx)
    return v
end

function ViewEconomy.refresh(snap, ctx)
    local v = type(ctx) == "table" and ctx.viewEconomy or nil
    if not v or not v.tabs then
        return
    end
    local s = type(snap) == "table" and snap or TelemetrySnapshot.get()
    local activeSub = v.tabs:getActive()
    if activeSub == "quests" then
        refreshQuestsSubView(v)
    elseif activeSub == "multipliers" then
        refreshMultipliersSubView(v, s, ctx)
    elseif activeSub == "gear" then
        refreshGearSubView(v, s)
    elseif activeSub == "events" then
        refreshEventsSubView(v, s)
    end
end

return ViewEconomy
