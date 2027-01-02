-- --- Modules ---
local Config = require("config")
local Movement = require("movement")
local Registry = require("registry")
local State = require("state")
local Watcher = require("watcher")
local CombatService = require("services/combat_service")
local GearService = require("services/gear_service")
local QuestService = require("services/quest_service")
local TrainService = require("services/train_service")
local UpgradeService = require("services/upgrade_service")
local Theme = require("ui/theme")
local Telemetry = require("ui/telemetry")

-- --- Module ---
local TabProgression = {}

-- --- Formatters ---
function TabProgression.formatQuestPriorityRichText()
    local nextTarget = QuestService.getNextPrioritizedTarget()
    local okSum, sum = pcall(QuestService.getPeriodicFilterSummary)
    local pSum = (okSum and type(sum) == "table") and sum or nil
    local skipped = (pSum and tonumber(pSum.totalSkipped)) or 0
    local alivePending = (pSum and tonumber(pSum.alivePending)) or 0
    local mobPending = (pSum and tonumber(pSum.disabledMobPending)) or 0
    local metaLoading = (pSum and pSum.metadataLoading == true)
    local pendingParts = {}
    if skipped > 0 then
        table.insert(pendingParts, string.format("ETA Filter skipped D:%d / W:%d", tonumber(pSum.dailySkipped) or 0, tonumber(pSum.weeklySkipped) or 0))
    end
    if pSum and type(pSum.promotedDailyKey) == "string" and #pSum.promotedDailyKey > 0 then
        table.insert(pendingParts, string.format("Promoted: %s", pSum.promotedDailyKey))
    end
    if alivePending > 0 then
        table.insert(pendingParts, string.format("AL:%d pending", alivePending))
    end
    if mobPending > 0 then
        table.insert(pendingParts, string.format("MK:%d off", mobPending))
    end
    local skippedReasonLine = ""
    if skipped > 0 and pSum and type(pSum.skippedDetails) == "table" and #pSum.skippedDetails > 0 then
        local detailParts = {}
        for _, d in ipairs(pSum.skippedDetails) do
            if type(d) == "table" then
                local qKey = tostring(d.questKey or d.statCode or "?")
                local etaTxt = (tonumber(d.etaSec) and tonumber(d.etaSec) < math.huge)
                    and State.formatDuration(tonumber(d.etaSec))
                    or "Inf"
                if d.skipReason == "reset_deadline" and (tonumber(d.resetSec) or 0) > 0 then
                    table.insert(detailParts, string.format("%s (%s > %s reset)", qKey, etaTxt, State.formatDuration(tonumber(d.resetSec))))
                else
                    local capTxt = State.formatDuration((tonumber(d.capMin) or 0) * 60)
                    table.insert(detailParts, string.format("%s (%s > %s)", qKey, etaTxt, capTxt))
                end
            end
        end
        if #detailParts > 0 then
            skippedReasonLine = "\nSkipped: " .. Theme.escapeRichText(table.concat(detailParts, ", "))
        end
    end
    if not nextTarget then
        if metaLoading then
            return '<font color="#F5B82E"><b>Quest Priority Router</b></font>\nActive Target: Loading Quest Data...'
        end
        if #pendingParts > 0 then
            return string.format(
                '<font color="#F5B82E"><b>Quest Priority Router</b></font>\nActive Target: Fallback (%s)%s',
                Theme.escapeRichText(table.concat(pendingParts, " | ")),
                skippedReasonLine
            )
        end
        return '<font color="#34D399"><b>Quest Priority Router</b></font>\nActive Target: All eligible quests complete'
    end
    local okEta, eta = pcall(QuestService.getActiveTrainingEta, nextTarget.statCode or State.activeTrainStat)
    local line = "Quest Goal: Active"
    if not okEta then
        line = "Goal: ETA unavailable (" .. Theme.escapeRichText(tostring(eta)) .. ")"
    elseif type(eta) == "table" and eta.metadataLoading == true then
        line = "Goal: Loading Quest Data..."
    elseif type(eta) == "table" and eta.stat then
        local rateHr = (tonumber(eta.ratePerSec) or 0) * 3600
        local pctVal = (tonumber(eta.req) or 0) > 0 and ((tonumber(eta.current) or 0) / tonumber(eta.req) * 100) or 0
        line = string.format(
            "Goal: %s %s / %s (%s) | %s/h | ETA: %s",
            Theme.escapeRichText(eta.stat),
            State.formatNumber(eta.current),
            State.formatNumber(eta.req),
            State.formatPct(pctVal),
            State.formatNumber(rateHr),
            Theme.escapeRichText(eta.etaText or "?")
        )
    end
    if #pendingParts > 0 then
        line = line .. "\nPeriodic: " .. Theme.escapeRichText(table.concat(pendingParts, " | "))
    end
    line = line .. skippedReasonLine
    return string.format(
        '<font color="#F5B82E"><b>Quest Priority Router</b></font>\nActive: [%s] %s (%s)\n%s',
        Theme.escapeRichText(nextTarget.questType),
        Theme.escapeRichText(nextTarget.name),
        Theme.escapeRichText(nextTarget.statCode or "Mob"),
        line
    )
end

function TabProgression.formatLiveEventsRichText()
    local snap = Registry.getLiveEventsSnapshot()
    local evList = snap.activeEvents or {}
    local evBanner = #evList > 0 and (table.concat(evList, ", ") .. " Event: LIVE") or "No Active Live Events"
    local hasChristmas = false
    for _, evName in ipairs(evList) do
        if string.find(string.lower(tostring(evName)), "christmas", 1, true) then
            hasChristmas = true
            break
        end
    end
    local tcInfo = (type(State.getTimeCoinInfo) == "function" and State.getTimeCoinInfo()) or {}
    local rankTokMin = (type(State.getRankTokenPerMin) == "function" and State.getRankTokenPerMin()) or 0
    local tcRate = tonumber(tcInfo.coinsPerHour) or 1
    local bonusLine = string.format(
        "Training x2: %s | Time Coin: %d/hr | Token/min: %s",
        Theme.escapeRichText(snap.weekendStatus or "Unknown"),
        tcRate,
        rankTokMin > 0 and State.formatNumber(rankTokMin) or "Measuring..."
    )
    local lines = {
        string.format('<font color="#F87171"><b>%s</b></font>', Theme.escapeRichText(evBanner)),
        hasChristmas and (bonusLine .. " (Christmas)") or bonusLine,
    }
    local pilot = CombatService.getChristmasEventPilotStatus()
    if type(pilot) == "table" and pilot.active == true then
        table.insert(lines, string.format('<font color="#F5B82E"><b>Event Pilot:</b> %s</font>', Theme.escapeRichText(pilot.status or "Running")))
    end
    local set101 = nil
    for _, s in ipairs(Registry.getHuntIndexStatus() or {}) do
        if tonumber(s.id) == 101 then
            set101 = s
            break
        end
    end
    if set101 then
        local sTag = set101.claimed and "Claimed" or "Farming"
        table.insert(lines, string.format(
            "Krampus Armor Set 101: %d/%d [%s]",
            tonumber(set101.owned) or 0,
            tonumber(set101.total) or 5,
            sTag
        ))
    end
    local npcs = snap.npcs or {}
    if #npcs > 0 then
        local npcNames = {}
        for _, n in ipairs(npcs) do
            table.insert(npcNames, string.format("%s (%s)", n.name, n.kind))
        end
        table.insert(lines, "Event NPCs: " .. Theme.escapeRichText(table.concat(npcNames, ", ")))
    end
    for _, q in ipairs(snap.quests or {}) do
        local _, statusTxt = QuestService.getSpecialQuestStatus(q)
        local badge = "[FREE]"
        if q.claimed == true or q.done == true then
            badge = "[DONE]"
        elseif q.readyToClaim == true or (q.started == true and q.allMet == true) then
            badge = "[READY]"
        elseif q.started == true then
            badge = "[Active]"
        elseif q.isPaid == true then
            badge = string.format("[%d TC]", tonumber(q.price) or 0)
        end
        table.insert(lines, string.format(
            "<b>%s</b> %s [%s] (Readiness: %.2f%%)",
            Theme.escapeRichText(q.name),
            Theme.escapeRichText(badge),
            Theme.escapeRichText(statusTxt),
            tonumber(q.readinessPct) or 0
        ))
        for _, g in ipairs(q.goals or {}) do
            local goalName = g.monsterName or g.statCode or g.kind or "Goal"
            table.insert(lines, string.format(
                "  %s: %s / %s (%.2f%%)",
                Theme.escapeRichText(goalName),
                State.formatNumber(g.current),
                State.formatNumber(g.req),
                tonumber(g.pct) or 0
            ))
        end
    end
    return table.concat(lines, "\n")
end

function TabProgression.formatChristmasShopRichText()
    local snap = Registry.getLiveEventsSnapshot() or {}
    local shop = snap.eventShop or {}
    if #shop == 0 then
        return "No Event Shop items discovered yet."
    end
    local autoLines = { '<font color="#34D399"><b>AUTO-COMPLETABLE (FREE / PILOT)</b></font>' }
    table.insert(autoLines, "  Krampus Armor Set 101 (Zone 101): 5 pieces (+5% MaxHP)")
    local manualLines = { '<font color="#F5B82E"><b>MANUAL TIME COINS / ROBUX SHOP</b></font>' }
    for _, item in ipairs(shop) do
        local status = item.owned and "[OWNED]" or (item.started and "[STARTED]" or "[MANUAL]")
        local priceStr = (tonumber(item.price) or 0) > 0 and (tostring(item.price) .. " TC") or "FREE"
        local effectStr = (item.line and #item.line > 0) and item.line or tostring(item.kind or "Item")
        local row = string.format(
            "  <b>%s</b> | %s | %s | %s",
            Theme.escapeRichText(item.name or item.npcKey),
            Theme.escapeRichText(priceStr),
            status,
            Theme.escapeRichText(effectStr)
        )
        if item.questId ~= nil then
            table.insert(autoLines, row .. " (Pilot farms kills after unlock)")
        else
            table.insert(manualLines, row)
        end
    end
    return table.concat(autoLines, "\n") .. "\n\n" .. table.concat(manualLines, "\n")
end

function TabProgression.formatRankProgressRichText()
    local s = State.getAllStats()
    local aliveMin = math.max(0, math.floor(tonumber(s.AliveTime) or 0))
    local aliveTxt = State.formatDuration(aliveMin * 60) .. string.format(" (%dm)", aliveMin)
    local sq = State.getSquadPointsInfo()
    local squadExtra = ""
    local okGang, gStr = pcall(function()
        local data = State.getClientData()
        local gang = type(data) == "table" and data.Gang or nil
        local info = type(gang) == "table" and gang.Info or nil
        if type(info) ~= "table" then
            return ""
        end
        local members = 0
        if type(info.Members) == "table" then
            for _ in pairs(info.Members) do
                members = members + 1
            end
        end
        if members == 0 then
            members = tonumber(info.MemberCount) or 0
        end
        local squadTp = tonumber(info.TotalPower or info.TP) or 0
        if members > 0 or squadTp > 0 then
            return string.format(" (%d members | TP %s)", members, State.formatNumber(squadTp))
        end
        return ""
    end)
    if okGang and type(gStr) == "string" then
        squadExtra = gStr
    end
    local zoneState = Movement.isInSafeZone() and '<font color="#F87171">In SafeZone (Paused)</font>' or '<font color="#34D399">Outside SafeZone (Active)</font>'
    local rankTokMin = (type(State.getRankTokenPerMin) == "function" and State.getRankTokenPerMin()) or 0
    local repBonus = (type(State.getReputationBonusInfo) == "function" and State.getReputationBonusInfo()) or { text = "None" }
    local gInfo = (type(State.getGuardianInfo) == "function" and State.getGuardianInfo()) or nil
    local gLine = "Guardian: Syncing..."
    if type(gInfo) == "table" then
        local m1Pts = math.floor(tonumber(gInfo.mission1Pts) or 0)
        local m1Goal = math.floor(tonumber(gInfo.mission1Goal) or 500)
        local m2Min = math.floor(tonumber(gInfo.mission2Min) or 0)
        local m2Goal = math.floor(tonumber(gInfo.mission2Goal) or 300)
        local m1 = string.format("M1 %d/%d", m1Pts, m1Goal)
        local m2 = string.format("M2 %d/%dm", m2Min, m2Goal)
        local psTag = (gInfo.powerSenseUnlocked == true) and "UNLOCKED" or "Locked"
        gLine = string.format("Guardian: %s | %s | PowerSense: %s", m1, m2, psTag)
        if gInfo.unlocked ~= true then
            local needPts = math.max(0, m1Goal - m1Pts)
            gLine = gLine .. string.format(" (Need %d Squad Pts)", needPts)
        elseif type(gInfo.guardingName) == "string" and #gInfo.guardingName > 0 then
            gLine = gLine .. " | Guarding: " .. gInfo.guardingName
        elseif gInfo.powerSenseUnlocked ~= true then
            gLine = gLine .. " | Ready (<=56m squadmate)"
        end
    end
    local heroOppLine = ""
    local okRep, repSvc = pcall(require, "services/rep_service")
    if okRep and type(repSvc) == "table" and type(repSvc.getHeroOppStatus) == "function" then
        local okHs, hs = pcall(repSvc.getHeroOppStatus)
        if okHs and type(hs) == "table" and type(hs.state) == "string" then
            heroOppLine = string.format("\nHero Opp: [%s] %s", Theme.escapeRichText(hs.state), Theme.escapeRichText(tostring(hs.reason or "")))
        end
    end
    return string.format(
        '<font color="#C084FC"><b>Rank, Squad &amp; Alive-Time</b></font>\nCurrent Rank: %s (#%d) | %s Tok/min\nRep Bonus: %s\n%s\nAlive Time: %s | Total Power: %s\nSquad: %s%s | Ticks: %s\n%s%s',
        Theme.escapeRichText(s.Rank),
        State.getRankNumber(),
        rankTokMin > 0 and State.formatNumber(rankTokMin) or "N/A",
        Theme.escapeRichText(repBonus.text or "None"),
        Theme.escapeRichText(gLine),
        Theme.escapeRichText(aliveTxt),
        State.formatNumber(s.TP),
        Theme.escapeRichText(sq.gangName),
        Theme.escapeRichText(squadExtra),
        zoneState,
        Theme.escapeRichText(TrainService.getNextRankETA()),
        heroOppLine
    )
end

-- --- Sub-Tab Builders ---
local function buildQuestsSubTab(ctx, box)
    local hub = ctx.hub
    ctx.questBar = hub:addProgressBar(box, {
        label = "Sath Main Quest",
        valueText = "0%",
        progress = 0,
        state = "gold",
    })
    ctx.questLabel = Theme.enableRichText(box:AddLabel({
        Text = QuestService.getDetailedMainQuestText(),
        DoesWrap = true,
    }))
    hub:addSectionHeader(box, "AUTO CLAIMS")
    Theme.addToggle(box, "q_auto_main", "Auto Claim Main Quest", "Automatically turn in Sath Main Quest when every requirement is met")
    Theme.addToggle(box, "q_auto_daily", "Auto Claim Daily Quests", "Claim completed Daily Quests automatically")
    Theme.addToggle(box, "q_auto_weekly", "Auto Claim Weekly Quests", "Claim completed Weekly Quests automatically")
    Theme.addToggle(box, "q_auto_collection", "Auto Claim Collections", "Claim newly discovered Item Collection rewards")
    Theme.addToggle(box, "q_auto_index", "Auto Claim Index Sets", "Claim completed 5-piece Hunt Index set rewards")
    Theme.addToggle(box, "q_auto_token_gift", "Auto Claim 4x Token Gift (v1.38)", "Automatically claim pending v1.38 4x Token Gift rewards")
    Theme.addToggle(box, "q_auto_claim_legacy_trophy", "Legacy Trophy Auto-Raise (v1672)", "Trigger verified LegacyTrophyEvent Raise when holding a LegacyTier tool (45s cooldown)")
    local tutExpertDep = hub:addDependencyBox(box)
    Theme.addToggle(tutExpertDep, "q_auto_tutorial", "Auto Complete Tutorial", "Complete safe unfinished TutorialRemote steps every 15s")
    Theme.bindDependency(hub, tutExpertDep, { { "ui_expert_mode", true } })

    hub:addSectionHeader(box, "MANUAL ACTIONS")
    hub:addPairedButtons(box, {
        Text = "Claim Main",
        Tooltip = "Claim Sath Main Quest now",
        Func = function()
            local ok = QuestService.claimMainNow(true)
            hub:notify("Quests", ok and "Claimed Sath Main Quest" or "Sath turn-in did not advance quest", 2, ok and "check" or "alert-triangle")
        end,
    }, {
        Text = "Daily/Wk",
        Tooltip = "Claim completed Daily and Weekly quests",
        Func = function()
            local c = QuestService.claimDailyNow() + QuestService.claimWeeklyNow()
            hub:notify("Quests", "Claimed " .. tostring(c) .. " periodic quest(s)", 2, "check")
        end,
    })

    hub:addPairedButtons(box, {
        Text = "Claim Coll",
        Tooltip = "Claim discovered Item Collection rewards",
        Func = function()
            local c = QuestService.claimCollectionsNow()
            hub:notify("Collection", "Claimed " .. tostring(c) .. " item reward(s)", 2, "sparkles")
        end,
    }, {
        Text = "Claim Idx",
        Tooltip = "Claim completed 5-piece Hunt Index set rewards",
        Func = function()
            local c = QuestService.claimIndexSetsNow()
            hub:notify("Hunt Index", "Claimed " .. tostring(c) .. " set reward(s)", 2, "sparkles")
        end,
    })
end

local function buildPrioritySubTab(ctx, box)
    local hub = ctx.hub
    ctx.questPriorityLabel = Theme.enableRichText(box:AddLabel({
        Text = TabProgression.formatQuestPriorityRichText(),
        DoesWrap = true,
    }))
    ctx.progPeriodicTable = hub:addMetricTable(box, { maxRows = 6, rowHeight = 26, showBars = true })
    local okPer, perRows = pcall(Telemetry.getPeriodicQuestRows, 6)
    if okPer and type(perRows) == "table" then
        pcall(ctx.progPeriodicTable.setRows, ctx.progPeriodicTable, perRows)
    end
    local choices = { "Daily", "Main", "Weekly", "Special", "None" }
    for idx = 1, 4 do
        local key = "q_priority_" .. tostring(idx)
        box:AddDropdown(key, {
            Values = choices,
            Default = Config.get(key),
            Text = "Quest Priority #" .. tostring(idx),
            Callback = function(val)
                Config.set(key, tostring(val))
                if ctx.questPriorityLabel then
                    ctx.setLabelIfChanged("questPriority", ctx.questPriorityLabel, TabProgression.formatQuestPriorityRichText())
                end
            end,
        })
    end
    hub:addSectionHeader(box, "PERIODIC QUEST GUARD (v1.38)")
    local etaTog = Theme.addToggle(box, "q_periodic_eta_filter", "Skip Unreachable Daily/Weekly", "Skip Daily/Weekly quests whose estimated ETA exceeds max threshold (prevents Oc/No quests blocking Special/Main quests)")
    local etaDep = hub:addDependencyBox(box)
    Theme.addSlider(etaDep, "q_daily_max_eta_min", "Max Daily ETA", 15, 720, 0, " min")
    Theme.addSlider(etaDep, "q_weekly_max_eta_min", "Max Weekly ETA", 60, 2880, 0, " min")
    Theme.bindDependency(hub, etaDep, { { etaTog or "q_periodic_eta_filter", true }, { "ui_expert_mode", true } })
    Theme.addToggle(box, "q_periodic_reset_gate", "Skip Quests Past UTC Reset", "Skip Daily/Weekly quests whose ETA exceeds time remaining until 05:00 UTC reset")
    Theme.addToggle(box, "q_periodic_ev_routing", "EV-per-Hour Quest Routing", "Rank completable Daily and Weekly quests by estimated Tokens/hr instead of fixed bucket order")
    Theme.addToggle(box, "q_auto_periodic_mob", "Auto Periodic Mob Quests (MK1-4)", "Allow Quest Priority Router to farm Daily/Weekly Monster Kill quests (MK1-MK4) in safe zones")
end

local function buildLiveEventsSubTab(ctx, box)
    local hub = ctx.hub
    ctx.liveEventsBar = hub:addProgressBar(box, {
        label = "Event Readiness",
        valueText = "0%",
        progress = 0,
        state = "blitz",
    })
    ctx.liveEventsLabel = Theme.enableRichText(box:AddLabel({
        Text = TabProgression.formatLiveEventsRichText(),
        DoesWrap = true,
    }))
    hub:addSectionHeader(box, "CHRISTMAS EVENT 1-CLICK PILOT")
    Theme.addToggle(box, "event_xmas_auto_enabled", "Auto Christmas Event (1-Click)", "Farm Krampus kills + 5/5 Armor Set, auto-claim Nutcracker/Tokens/Index, then auto-return to Frost Wraith / Training")
    Theme.addToggle(box, "event_xmas_farm_armor", "Also Farm Free 5/5 Krampus Armor", "Complete Set 101 (+5% MaxHP) before returning to training")
    hub:addPairedButtons(box, {
        Text = "Start Xmas",
        Tooltip = "Start Xmas Auto: Enable 1-click Christmas Event Pilot without touching Auto-Train or Quest Priority",
        Func = function()
            Config.set("event_xmas_auto_enabled", true)
            local tog = hub.Toggles and hub.Toggles.event_xmas_auto_enabled
            if tog and type(tog.SetValue) == "function" then
                pcall(tog.SetValue, tog, true)
            end
            local snap = Registry.getLiveEventsSnapshot() or {}
            local qState = "Quest locked (49 TC) - farming free armor if enabled"
            for _, q in ipairs(snap.quests or {}) do
                if q.id == "Xmas2026Step3Quest" then
                    if q.claimed == true then
                        qState = "Krampus Quest complete - checking Set 101"
                    elseif q.started == true then
                        qState = "Krampus Quest active - farming kills + Set 101"
                    end
                    break
                end
            end
            hub:notify("Christmas Event", qState, 4, "flame")
        end,
    }, {
        Text = "Unlock 49 TC",
        Tooltip = "Unlock Krampus (49 TC) - Manual purchase ONLY: spend 49 Time Coins to unlock Krampus King's Hunt",
        Func = function()
            local ok, msg = UpgradeService.buyEventNpcWithTimeCoins("KrampusKing")
            hub:notify("Event Shop", tostring(msg), 4, ok and "check" or "alert-triangle")
        end,
    })
    local showShopTog = box:AddToggle("event_show_xmas_shop", {
        Text = "Show Christmas 8-NPC Shop (Manual)",
        Default = false,
        Tooltip = "Expand or collapse the manual 8-NPC Christmas Event Shop checklist",
    })
    local shopDep = hub:addDependencyBox(box)
    ctx.xmasShopLabel = Theme.enableRichText(shopDep:AddLabel({
        Text = TabProgression.formatChristmasShopRichText(),
        DoesWrap = true,
    }))
    Theme.bindDependency(hub, shopDep, { { showShopTog or "event_show_xmas_shop", true } })
    hub:addSectionHeader(box, "SPECIAL QUEST ROUTING")
    Theme.addToggle(box, "event_auto_farm_enabled", "Auto-Farm Event Quest (When Eligible)", "Allow Quest Priority Router to train Special Event goals once readiness meets minimum")
    Theme.addSlider(box, "event_min_readiness_pct", "Min Readiness % to Auto-Farm", 0, 100, 0, "%")
    Theme.addToggle(box, "event_auto_accept_enabled", "Auto-Accept Special Quests", "Automatically talk to released Special Event NPCs to start unaccepted quests")
    Theme.addToggle(box, "event_auto_claim_enabled", "Auto-Claim Event Quest", "Automatically talk to Special NPC when all Event Quest goals are met")
    local npcLookup = {}
    local function buildEventNpcOpts()
        local opts = {}
        npcLookup = {}
        local snap = Registry.getLiveEventsSnapshot() or {}
        for _, n in ipairs(snap.npcs or {}) do
            if type(n) == "table" and type(n.key) == "string" and #n.key > 0 then
                local lbl = string.format("%s (%s)", tostring(n.name or n.key), tostring(n.kind or "NPC"))
                table.insert(opts, lbl)
                npcLookup[lbl] = n.key
            end
        end
        if #opts == 0 then
            table.insert(opts, "(No Live Event NPCs)")
        end
        return opts
    end
    local npcOpts = buildEventNpcOpts()
    ctx.eventNpcOpts = npcOpts
    local selectedEventNpc = npcOpts[1]
    local eventNpcDd = box:AddDropdown("event_npc_dd", {
        Values = npcOpts,
        Default = npcOpts[1],
        Text = "Live Event NPC",
        Callback = function(val)
            selectedEventNpc = tostring(val)
        end,
    })
    local function refreshEventNpcDropdown()
        local fresh = buildEventNpcOpts()
        ctx.eventNpcOpts = fresh
        if not npcLookup[selectedEventNpc] then
            selectedEventNpc = fresh[1]
        end
        local dd = eventNpcDd or (ctx.hub and ctx.hub.Options and ctx.hub.Options.event_npc_dd)
        if dd and type(dd.SetValues) == "function" then
            pcall(dd.SetValues, dd, fresh)
            pcall(dd.SetValue, dd, selectedEventNpc)
        end
    end
    if type(ctx.dynamicRefreshers) == "table" then
        table.insert(ctx.dynamicRefreshers, refreshEventNpcDropdown)
    end
    hub:addPairedButtons(box, {
        Text = "Warp NPC",
        Tooltip = "Teleport to selected live event NPC",
        Func = function()
            local npcKey = npcLookup[tostring(selectedEventNpc)]
            if not npcKey then
                hub:notify("Live Event", "No live event NPC selected", 2, "alert-triangle")
                return
            end
            local ok, err = QuestService.tpToSpecialNpc(npcKey)
            hub:notify("Live Event", ok and ("Warped to " .. tostring(selectedEventNpc)) or tostring(err), 2, ok and "compass" or "alert-triangle")
        end,
    }, {
        Text = "Refresh NPCs",
        Tooltip = "Re-scan live event NPCs from SPTS modules",
        Func = function()
            Registry.refresh()
            refreshEventNpcDropdown()
            local cnt = 0
            for _ in pairs(npcLookup) do
                cnt = cnt + 1
            end
            hub:notify("Live Event", string.format("Found %d live event NPC(s)", cnt), 2, "refresh-cw")
        end,
    })
end

local function buildRankSquadSubTab(ctx, box)
    ctx.rankLabel = Theme.enableRichText(box:AddLabel({
        Text = TabProgression.formatRankProgressRichText(),
        DoesWrap = true,
    }))
end

function TabProgression.formatUpgradeSummaryText()
    local baseTxt = tostring(UpgradeService.getAutoStatusText() or "")
    if type(State.getMultiplierBreakdown) ~= "function" then
        return baseTxt
    end
    local activeStat = tostring(State.activeTrainStat or Config.get("tr_stat") or "FS")
    local okBd, bd = pcall(State.getMultiplierBreakdown, activeStat)
    if okBd and type(bd) == "table" and bd.isPartial == true then
        local pct = math.clamp((tonumber(bd.paidRatio) or 0) * 100, 0, 100)
        return string.format("%s | Partial-Pay %s: %.1f%%", baseTxt, activeStat, pct)
    end
    return baseTxt
end

local function buildMultipliersSubTab(ctx, box)
    local hub = ctx.hub
    Theme.addToggle(box, "up_auto_multi", "Auto Buy Multipliers", "Automatically upgrade stat multipliers using Tokens")
    ctx.upgradeStatusLabel = box:AddLabel({
        Text = TabProgression.formatUpgradeSummaryText(),
        DoesWrap = true,
    })
    Theme.addToggle(box, "up_strict_priority", "Strict Priority Saving", "Save tokens for highest-priority enabled stat first")
    Theme.addToggle(box, "up_smart_detour_enabled", "Smart ROI Detours & Quest Loans", "Allow Smart ROI mode to detour-buy cheap high-ROI multipliers or Weekly Quest Loans even when Strict Priority Saving is ON")
    Theme.addToggle(box, "up_partial_pay_enabled", "Enable Partial-Pay Upgrades (v1.41)", "Spend available Tokens toward active multiplier upgrades immediately")
    box:AddInput("up_partial_min_tokens", {
        Default = tostring(Config.get("up_partial_min_tokens") or 50000),
        Text = "Partial-Pay Min Tokens",
        Numeric = true,
        Finished = true,
        Callback = function(val)
            Config.set("up_partial_min_tokens", math.max(0, tonumber(val) or 0))
        end,
    })
    hub:addPairedButtons(box, {
        Text = "Partial-Pay",
        Tooltip = "Partial-Pay Active Stat: Spend Tokens on active training stat multiplier using v1.41 partial-pay",
        Func = function()
            local st = tostring(State.activeTrainStat or Config.get("tr_stat") or "FS")
            local ok, kind = UpgradeService.upgradeStat(st, { allowPartial = true })
            if ctx.upgradeStatusLabel then
                ctx.setLabelIfChanged("upgradeStatus", ctx.upgradeStatusLabel, TabProgression.formatUpgradeSummaryText())
            end
            hub:notify(
                "Partial-Pay Active Stat",
                ok and (st .. " " .. tostring(kind or "upgraded")) or ("Skipped: " .. tostring(kind or "insufficient tokens")),
                2.5,
                ok and "check" or "alert-triangle"
            )
        end,
    }, {
        Text = "Claim Top-Up",
        Tooltip = "Claim pending v1.41 Token Top-Up reward gift",
        Func = function()
            local giftKind = nil
            if type(State.getPendingTokenGiftInfo) == "function" then
                local okG, gi = pcall(State.getPendingTokenGiftInfo)
                if okG and type(gi) == "table" and type(gi.kind) == "string" and #gi.kind > 0 then
                    giftKind = gi.kind
                end
            end
            local okFire = State.fireRemote(giftKind and { "TokenGift_Request", "Claim", giftKind } or { "TokenGift_Request", "Claim" })
            hub:notify("Token Top-Up", okFire and ("Claim sent (" .. tostring(giftKind or "default") .. ")") or "Claim failed", 2.5, okFire and "check" or "alert-triangle")
        end,
    })
    local buyModeDd = box:AddDropdown("up_buy_mode", {
        Values = { "Match Active Training", "Smart ROI (Min ETA)", "Priority Order", "Cheapest First" },
        Default = Config.get("up_buy_mode"),
        Text = "Auto-Buy Mode",
        Callback = function(val)
            Config.set("up_buy_mode", tostring(val))
        end,
    })

    local cheapestDep = hub:addDependencyBox(box)
    cheapestDep:AddDropdown("up_multi_stats", {
        Values = { "FS", "BT", "PP", "MS", "JF" },
        Default = Theme.multiMapToArray(Config.get("up_multi_stats")),
        Multi = true,
        Text = "Cheapest-Mode Stats",
        Callback = function(val)
            Config.set("up_multi_stats", Theme.cleanMultiMap(val))
        end,
    })
    Theme.bindDependency(hub, cheapestDep, { { buyModeDd or "up_buy_mode", "Cheapest First" } })

    local showPrioTog = box:AddToggle("up_show_prio_ui", {
        Text = "Show Priority Order (#1-#5)",
        Default = false,
        Tooltip = "Expand or collapse custom multiplier priority order (#1-#5)",
    })
    local prioDep = hub:addDependencyBox(box)
    local prioChoices = { "PP", "BT", "FS", "MS", "JF", "None" }
    for idx = 1, 5 do
        local key = "up_priority_" .. tostring(idx)
        prioDep:AddDropdown(key, {
            Values = prioChoices,
            Default = Config.get(key),
            Text = "Priority #" .. tostring(idx),
            Callback = function(val)
                Config.set(key, tostring(val))
            end,
        })
    end
    Theme.bindDependency(hub, prioDep, { { showPrioTog or "up_show_prio_ui", true } })

    local upExpertDep = hub:addDependencyBox(box)
    upExpertDep:AddInput("up_token_reserve", {
        Default = tostring(Config.get("up_token_reserve") or 0),
        Text = "Keep Tokens Buffer",
        Numeric = true,
        Finished = true,
        Callback = function(val)
            Config.set("up_token_reserve", math.max(0, tonumber(val) or 0))
        end,
    })
    Theme.bindDependency(hub, upExpertDep, { { "ui_expert_mode", true } })

    hub:addSectionHeader(box, "MULTIPLIER MATRIX (TAP TO BUY)")
    ctx.progMultiTable = hub:addMetricTable(box, { maxRows = 5, rowHeight = 26, showBars = true })
    local okMult, multRows = pcall(Telemetry.getMultiplierMatrixRows)
    if okMult and type(multRows) == "table" then
        for _, r in ipairs(multRows) do
            local statCode = tostring(r.code or r.left or "")
            if statCode ~= "" then
                r.onTap = function()
                    local price = UpgradeService.getUpgradeInfo(statCode)
                    local ok = UpgradeService.upgradeStat(statCode)
                    hub:notify(
                        "Multiplier",
                        ok and ("Upgraded " .. statCode .. " (" .. State.formatNumber(price) .. " Tokens)") or ("Cannot upgrade " .. statCode .. " (need " .. State.formatNumber(price) .. ")"),
                        2,
                        ok and "check" or "alert-triangle"
                    )
                end
            end
        end
        pcall(ctx.progMultiTable.setRows, ctx.progMultiTable, multRows)
    end

    hub:addSectionHeader(box, "MANUAL UPGRADES")
    ctx.upgradeBtns = {}
    local function makeUpgradeBtnSpec(code)
        return {
            Text = UpgradeService.getButtonLabel(code),
            Tooltip = "Upgrade " .. code .. " multiplier using Tokens",
            Func = function()
                local price = UpgradeService.getUpgradeInfo(code)
                local ok = UpgradeService.upgradeStat(code)
                hub:notify(
                    "Multiplier",
                    ok and ("Upgraded " .. code .. " (" .. State.formatNumber(price) .. " Tokens)") or ("Cannot upgrade " .. code .. " (need " .. State.formatNumber(price) .. ")"),
                    2,
                    ok and "check" or "alert-triangle"
                )
            end,
        }
    end
    ctx.upgradeBtns.FS, ctx.upgradeBtns.BT = hub:addPairedButtons(box, makeUpgradeBtnSpec("FS"), makeUpgradeBtnSpec("BT"))
    ctx.upgradeBtns.PP, ctx.upgradeBtns.MS = hub:addPairedButtons(box, makeUpgradeBtnSpec("PP"), makeUpgradeBtnSpec("MS"))
    ctx.upgradeBtns.JF = select(1, hub:addPairedButtons(box, makeUpgradeBtnSpec("JF"), {
        Text = "Buy All",
        Tooltip = "Purchase all affordable enabled multiplier upgrades now",
        Func = function()
            local n = UpgradeService.upgradeAllAffordable()
            hub:notify("Multiplier", "Purchased " .. tostring(n) .. " multiplier upgrade(s)", 2, "coins")
        end,
    }))

    hub:addSectionHeader(box, "TIME COINS PASS")
    ctx.timeCoinStatusLabel = box:AddLabel({
        Text = UpgradeService.getTimeCoinStatusText(),
        DoesWrap = true,
    })
    Theme.addToggle(box, "up_auto_buy_x2_skill_speed", "Auto-Buy x2 Skill Speed (799 TC)", "Automatically buy x2SkillSpeed via TimeCoinRemote once Time Coins reach price")
    box:AddButton({
        Text = "Buy x2 Skill Speed",
        Tooltip = "Purchase x2SkillSpeed pass now using Time Coins",
        Func = function()
            local ok, msg = UpgradeService.buyX2SkillSpeedNow()
            hub:notify("Time Coins", ok and "Purchased x2 Skill Speed!" or tostring(msg), 3, ok and "check" or "alert-triangle")
        end,
    })
end

local function buildGearSkinsSubTab(ctx, box)
    local hub = ctx.hub
    hub:addSectionHeader(box, "EQUIPMENT")
    ctx.loadoutLabel = box:AddLabel({
        Text = Theme.getEquippedLoadoutText(),
        DoesWrap = true,
    })
    Theme.addToggle(box, "gear_auto_best", "Auto Equip Best Gear", "Monitors data.Items (excluding Shard) and auto-equips best")
    Theme.addToggle(box, "gear_auto_best_on_stat_switch", "Auto Equip Best on Stat Switch (Presence)", "Syncs 1.25 Presence gear 1.5s after training stat switches")
    Theme.addToggle(box, "gear_smart_loadout_enabled", "Smart Context Gear Loadout", "Auto-swaps verified Armor/Wing slots for Combat Damage vs BT/FS/PP training (>=6s debounce)")
    ctx.smartLoadoutLabel = box:AddLabel({
        Text = "Smart Gear: Standby",
        DoesWrap = true,
    })
    hub:addPairedButtons(box, {
        Text = "Equip Best",
        Tooltip = "Equip best available equipment now",
        Func = function()
            GearService.equipBestNow()
            hub:notify("Gear", "Equipped best equipment", 2, "check")
        end,
    }, {
        Text = "Unequip",
        Tooltip = "Unequip all equipment slots",
        Risky = true,
        Func = function()
            GearService.unequipAllNow()
            hub:notify("Gear", "Unequipped all equipment", 2, "trash-2")
        end,
    })

    hub:addSectionHeader(box, "SKIN SLOTS")
    local showSkinsTog = box:AddToggle("gear_show_skins_ui", {
        Text = "Show Skin Slot Manager",
        Default = false,
        Tooltip = "Expand or collapse Skin Slot Manager controls",
    })
    local skinDep = hub:addDependencyBox(box)

    local skinLookup = {}
    local function buildSkinOpts()
        local opts = {}
        skinLookup = {}
        for _, item in ipairs(GearService.getEquippableSkinItems()) do
            local opt = string.format("%s | %s [%s]", tostring(item.uid), item.name, item.slotName)
            skinLookup[opt] = {
                uid = tostring(item.uid),
                slotName = tostring(item.slotName),
            }
            table.insert(opts, opt)
        end
        if #opts == 0 then
            table.insert(opts, "(No Skins Found)")
        end
        return opts
    end
    local skinOpts = buildSkinOpts()
    local selectedSkinOpt = skinOpts[1]
    local skinDd = skinDep:AddDropdown("gear_skin_select_dd", {
        Values = skinOpts,
        Default = skinOpts[1],
        Text = "Select Skin Item",
        Callback = function(val)
            if ctx.suppressDynamicCallback then
                return
            end
            selectedSkinOpt = tostring(val)
        end,
    })
    hub:addPairedButtons(skinDep, {
        Text = "Equip Skin",
        Tooltip = "Equip selected skin item",
        Func = function()
            local entry = skinLookup[tostring(selectedSkinOpt)]
            if entry and entry.uid and #entry.uid > 0 then
                local ok = GearService.equipSkin(entry.uid)
                hub:notify("Skins", ok and ("Equipped skin " .. entry.uid) or "Equip skin failed/throttled", 2, ok and "check" or "alert-triangle")
            end
        end,
    }, {
        Text = "Unequip",
        Tooltip = "Unequip selected skin slot",
        Func = function()
            local entry = skinLookup[tostring(selectedSkinOpt)]
            if entry and entry.slotName and #entry.slotName > 0 then
                local ok = GearService.unequipSkin(entry.slotName)
                hub:notify("Skins", ok and ("Unequipped slot " .. entry.slotName) or "Unequip failed/throttled", 2, ok and "check" or "alert-triangle")
            end
        end,
    })
    hub:addPairedButtons(skinDep, {
        Text = "Save Set",
        Tooltip = "Save current skin preset",
        Func = function()
            local count = GearService.saveSkinPreset()
            hub:notify("Skins", string.format("Saved %d skin slot(s)", count), 2, "save")
        end,
    }, {
        Text = "Apply Set",
        Tooltip = "Apply saved skin preset",
        Func = function()
            task.spawn(function()
                local count = GearService.applySkinPreset()
                hub:notify("Skins", string.format("Applied %d skin slot(s)", count), 2, "check")
            end)
        end,
    })
    skinDep:AddButton({
        Text = "Refresh Skins List",
        Func = function()
            local fresh = buildSkinOpts()
            selectedSkinOpt = fresh[1]
            if skinDd and type(skinDd.SetValues) == "function" then
                pcall(skinDd.SetValues, skinDd, fresh)
                pcall(skinDd.SetValue, skinDd, fresh[1])
            end
        end,
    })
    skinDep:AddButton({
        Text = "Unequip All Skins",
        Risky = true,
        Func = function()
            local ok = GearService.unequipAllSkinsNow()
            hub:notify("Skins", ok and "Unequipped all skins" or "Unequip all skins failed/throttled", 2, ok and "trash-2" or "alert-triangle")
        end,
    })
    Theme.bindDependency(hub, skinDep, { { showSkinsTog or "gear_show_skins_ui", true } })
    if type(ctx.dynamicRefreshers) == "table" then
        table.insert(ctx.dynamicRefreshers, function()
            local prevSup = ctx.suppressDynamicCallback
            ctx.suppressDynamicCallback = true
            pcall(function()
                local fresh = buildSkinOpts()
                selectedSkinOpt = fresh[1]
                if skinDd and type(skinDd.SetValues) == "function" then
                    pcall(skinDd.SetValues, skinDd, fresh)
                    pcall(skinDd.SetValue, skinDd, fresh[1])
                end
            end)
            ctx.suppressDynamicCallback = prevSup == true
        end)
    end
end

local function formatTimeCoinShopSummary()
    local sum = (type(State.getTimeCoinOfferSummary) == "function") and State.getTimeCoinOfferSummary() or nil
    local f2pText = (Config.get("surv_f2p_guard") == true) and "F2P Guard ON" or "F2P Guard OFF"
    if not sum or sum.loaded ~= true then
        return string.format("TimeCoin Shop: Syncing... | %s", f2pText)
    end
    local offers = type(sum.activeOffers) == "table" and sum.activeOffers or {}
    local affordableCount = 0
    for _, o in ipairs(offers) do
        if o.affordable == true then
            affordableCount = affordableCount + 1
        end
    end
    local x2Txt = sum.x2Owned and "x2: OWNED" or string.format("x2: -%s TC", State.formatNumber(sum.x2Shortfall or 0))
    return string.format(
        "TC: %s (+%s/hr) | %s | Offers: %d (%d buyable) | %s",
        State.formatNumber(sum.coins or 0),
        State.formatNumber(sum.coinsPerHour or 1),
        x2Txt,
        #offers,
        affordableCount,
        f2pText
    )
end

local function buildPacksShopSubTab(ctx, box)
    local hub = ctx.hub
    ctx.progPackBar = hub:addProgressBar(box, {
        label = "Shard Packs",
        valueText = "0/0",
        progress = 0,
        state = "gold",
    })
    local okPlan, initPlanTxt = pcall(function()
        return select(1, GearService.getPackPlannerSummary())
    end)
    ctx.packPlannerLabel = Theme.enableRichText(box:AddLabel({
        Text = (okPlan and type(initPlanTxt) == "string") and initPlanTxt or "<b>Pack Planner:</b> Loading...",
        DoesWrap = true,
    }))
    local function buildPackOpts()
        local list = {}
        for _, p in ipairs(Registry.getPacks()) do
            table.insert(list, p.label)
        end
        if #list == 0 then
            table.insert(list, "#1 Default Pack")
        end
        return list
    end
    local packOpts = buildPackOpts()
    ctx.packOpts = packOpts
    local packDd = box:AddDropdown("pack_select_dd", {
        Values = packOpts,
        Default = Theme.findOptionByPattern(packOpts, Config.get("pack_id"), "^#(%d+)"),
        Text = "Shard Collector Pack",
        Callback = function(val)
            if ctx.suppressDynamicCallback then
                return
            end
            local id = tonumber(string.match(tostring(val), "^#(%d+)")) or 1
            Config.set("pack_id", id)
        end,
    })
    if type(ctx.dynamicRefreshers) == "table" then
        table.insert(ctx.dynamicRefreshers, function()
            local fresh = buildPackOpts()
            ctx.packOpts = fresh
            local dd = packDd or (ctx.hub and ctx.hub.Options and ctx.hub.Options.pack_select_dd)
            if dd and type(dd.SetValues) == "function" then
                pcall(dd.SetValues, dd, fresh)
                pcall(dd.SetValue, dd, Theme.findOptionByPattern(fresh, Config.get("pack_id"), "^#(%d+)"))
            end
        end)
    end
    box:AddDropdown("pack_roll_count_dd", {
        Values = { "1", "3", "9" },
        Default = tostring(Config.get("pack_roll_count") or 1),
        Text = "Roll Count",
        Callback = function(val)
            Config.set("pack_roll_count", tonumber(val) or 1)
        end,
    })
    Theme.addToggle(box, "pack_auto_roll", "Auto Roll Selected Pack", "Roll selected pack automatically while Shards exceed reserve")
    Theme.addToggle(box, "pack_suppress_popup", "Hide Roll Popup", "Automatically hide pack claim modal and CraftFrame during rolls")
    Theme.addToggle(box, "pack_stop_when_owned", "Stop When Pack 100% Owned", "Pause auto-roll once every non-Shard item in the selected pack is owned")
    Theme.addToggle(box, "pack_auto_advance", "Auto Advance Next Pack", "Automatically switch to the next unowned pack when current pack is complete")
    Theme.addToggle(box, "pack_smart_collection", "Smart Cheapest-Incomplete Pack", "Auto-roll cheapest incomplete Shard Pack first with adaptive x9/x3/x1 sizing to maximize Collection Damage Bonus")
    Theme.addToggle(box, "pack_require_top_wing", "Require Top Wing Before Packs", "Hold Shard Pack auto-roll until top wing tier is acquired")
    box:AddInput("pack_shard_reserve", {
        Default = tostring(Config.get("pack_shard_reserve") or 0),
        Text = "Shard Reserve Floor",
        Numeric = true,
        Finished = true,
        Callback = function(val)
            Config.set("pack_shard_reserve", math.max(0, tonumber(val) or 0))
        end,
    })
    hub:addPairedButtons(box, {
        Text = "Roll Pack",
        Tooltip = "Roll the currently selected Shard Collector pack now",
        Func = function()
            local id = tonumber(Config.get("pack_id")) or 1
            local cnt = tonumber(Config.get("pack_roll_count")) or 1
            task.spawn(function()
                local ok = GearService.rollPack(id, cnt, { force = true })
                hub:notify(
                    "Shard Pack",
                    ok and string.format("Rolled Pack #%d x%d", id, cnt) or string.format("Roll Pack #%d x%d did not deduct Shards", id, cnt),
                    2,
                    ok and "sparkles" or "alert-triangle"
                )
            end)
        end,
    }, {
        Text = "Next Unowned",
        Tooltip = "Select the lowest incomplete Shard Pack automatically",
        Func = function()
            local summaryTxt, nextId = GearService.getPackPlannerSummary()
            if type(summaryTxt) == "string" and ctx.packPlannerLabel then
                ctx.setLabelIfChanged("packPlanner", ctx.packPlannerLabel, summaryTxt)
            end
            if not nextId then
                hub:notify("Shard Pack", "All Shard Packs are 100% owned!", 3, "check")
                return
            end
            Config.set("pack_id", nextId)
            local targetOpt = Theme.findOptionByPattern(ctx.packOpts, nextId, "^#(%d+)")
            local dd = hub.Options and hub.Options.pack_select_dd
            if dd and targetOpt and type(dd.SetValue) == "function" then
                pcall(dd.SetValue, dd, targetOpt)
            end
            hub:notify("Shard Pack", string.format("Selected Pack #%d", nextId), 2, "sparkles")
        end,
    })

    if type(box.AddDivider) == "function" then
        box:AddDivider()
    end

    local shopLookup = {}
    local function buildShopOpts()
        local opts = {}
        shopLookup = {}
        for _, it in ipairs(Registry.getShopItems()) do
            table.insert(opts, it.label)
            shopLookup[it.label] = it.id
        end
        if #opts == 0 then
            table.insert(opts, "(No Shop Items Loaded)")
        end
        return opts
    end
    local shopOpts = buildShopOpts()
    ctx.shopOpts = shopOpts
    local selectedShopLabel = shopOpts[1]
    local shopDd = box:AddDropdown("shop_item_dd", {
        Values = shopOpts,
        Default = shopOpts[1],
        Text = "Exclusive Shop Item",
        Callback = function(val)
            if ctx.suppressDynamicCallback then
                return
            end
            selectedShopLabel = tostring(val)
        end,
    })
    if type(ctx.dynamicRefreshers) == "table" then
        table.insert(ctx.dynamicRefreshers, function()
            local prevSup = ctx.suppressDynamicCallback
            ctx.suppressDynamicCallback = true
            pcall(function()
                local fresh = buildShopOpts()
                ctx.shopOpts = fresh
                if not shopLookup[selectedShopLabel] then
                    selectedShopLabel = fresh[1]
                end
                local dd = shopDd or (ctx.hub and ctx.hub.Options and ctx.hub.Options.shop_item_dd)
                if dd and type(dd.SetValues) == "function" then
                    pcall(dd.SetValues, dd, fresh)
                    pcall(dd.SetValue, dd, selectedShopLabel)
                end
            end)
            ctx.suppressDynamicCallback = prevSup == true
        end)
    end
    box:AddButton({
        Text = "Buy Selected Shop Item",
        Func = function()
            local id = shopLookup[selectedShopLabel]
            if id then
                GearService.buyShopItem(id)
                hub:notify("Shop", "Requested purchase: " .. selectedShopLabel, 3, "shopping-bag")
            else
                hub:notify("Shop", "No valid shop item selected", 2, "alert-triangle")
            end
        end,
    })
    Theme.addToggle(box, "gear_auto_buy_shop_collection", "Auto-Buy Unowned Shop Collection", "Opt-in: spend Shards above Reserve to buy unowned Exclusive Shop items cheapest-first for permanent Collection bonuses")
    box:AddButton({
        Text = "Buy Next Unowned Shop Item",
        Func = function()
            local ok, item = GearService.buyNextUnownedShopItem(true)
            if ok and type(item) == "table" then
                hub:notify("Shop", "Requested purchase: " .. tostring(item.name or item.id), 3, "shopping-bag")
            else
                hub:notify("Shop", "All owned / insufficient Shards", 3, "alert-triangle")
            end
        end,
    })

    hub:addSectionHeader(box, "TIMECOIN SHOP (F2P-SAFE)")
    ctx.tcShopStatusLabel = box:AddLabel({
        Text = formatTimeCoinShopSummary(),
        DoesWrap = true,
    })
    Theme.addToggle(box, "up_auto_buy_event_gear", "Auto-Buy Event DMG Gear", "Automatically purchase event DMG gear NPCs with Time Coins when affordable")
    local function makeNpcBuySpec(npcKey)
        return {
            Text = npcKey,
            Tooltip = "Buy " .. npcKey .. " using Time Coins (F2P-safe)",
            Func = function()
                local ok, msg = UpgradeService.buyEventNpcWithTimeCoins(npcKey)
                hub:notify("TimeCoin Shop", ok and ("Purchased " .. npcKey) or (npcKey .. ": " .. tostring(msg)), 3, ok and "check" or "alert-triangle")
            end,
        }
    end
    hub:addPairedButtons(box, makeNpcBuySpec("MerryYeti"), makeNpcBuySpec("KrampusKing"))
    hub:addPairedButtons(box, makeNpcBuySpec("MrFlurry"), makeNpcBuySpec("NorthStarSeller"))
    box:AddButton(makeNpcBuySpec("CandyReaper"))
    box:AddButton({
        Text = "Buy Offer",
        Tooltip = "Trigger F2P-safe SetBuy for the current active TimeCoin Offer",
        Func = function()
            local snap = (type(State.getTimeCoinShopSnapshot) == "function") and State.getTimeCoinShopSnapshot() or {}
            if type(snap.offers) ~= "table" or next(snap.offers) == nil or (tonumber(snap.lastOfferAt) or 0) <= 0 then
                hub:notify("TimeCoin Offer", "No active TimeCoin offer", 2, "alert-triangle")
                return
            end
            local offerKey = tostring(snap.offers.Name or snap.offers.Title or "active_offer")
            local ok, msg = UpgradeService.buyTimeCoinOffer(offerKey, false)
            hub:notify("TimeCoin Offer", ok and "Offer purchase sent!" or ("Blocked: " .. tostring(msg)), 3, ok and "check" or "alert-triangle")
        end,
    })
end

-- --- Progression Deck Helpers ---
local function updateMultiMatrix(ctx)
    if not ctx or not ctx.progMultiTable or type(ctx.progMultiTable.setRows) ~= "function" then
        return
    end
    local hub = ctx.hub
    local okMult, multRows = pcall(Telemetry.getMultiplierMatrixRows)
    if not okMult or type(multRows) ~= "table" then
        return
    end
    for _, r in ipairs(multRows) do
        local statCode = tostring(r.code or r.left or "")
        if statCode ~= "" then
            r.onTap = function()
                local price = UpgradeService.getUpgradeInfo(statCode)
                local ok = UpgradeService.upgradeStat(statCode)
                hub:notify(
                    "Multiplier",
                    ok and ("Upgraded " .. statCode .. " (" .. State.formatNumber(price) .. " Tokens)") or ("Cannot upgrade " .. statCode .. " (need " .. State.formatNumber(price) .. ")"),
                    2,
                    ok and "check" or "alert-triangle"
                )
            end
        end
    end
    pcall(ctx.progMultiTable.setRows, ctx.progMultiTable, multRows)
end

local function updatePackBar(ctx)
    if not ctx or not ctx.progPackBar then
        return
    end
    local packs = Registry.getPacks() or {}
    local totalPacks = #packs
    if totalPacks <= 0 then
        pcall(ctx.progPackBar.setProgress, ctx.progPackBar, 0, "Shard Packs", "Loading...", "muted")
        return
    end
    local completed = 0
    for _, p in ipairs(packs) do
        local okOwn, isDone = pcall(GearService.isPackOwned, p.id)
        if okOwn and isDone == true then
            completed = completed + 1
        end
    end
    local pct = math.clamp((completed / totalPacks) * 100, 0, 100)
    pcall(
        ctx.progPackBar.setProgress,
        ctx.progPackBar,
        pct,
        "Shard Packs",
        string.format("%d/%d (%.0f%%)", completed, totalPacks, pct),
        completed >= totalPacks and "active" or "gold"
    )
end

local function buildProgressionDeck(ctx, tab)
    local hub = ctx.hub
    local deckBox = hub:addLeftGroupbox(tab, "Progression Overview Deck", "award")
    ctx.progKpiGrid = hub:addKpiGrid(deckBox, {})
    local okKpi, cells = pcall(Telemetry.getProgressionKpiCells)
    if okKpi and type(cells) == "table" then
        pcall(ctx.progKpiGrid.setCells, ctx.progKpiGrid, cells)
    end
end

-- --- Public API ---
function TabProgression.build(ctx)
    local hub = ctx.hub
    local tab = hub:addTab("Progression", "award")
    ctx.progressionTab = tab

    Theme.safeSection(hub, Watcher, "Progression/OverviewDeck", function()
        buildProgressionDeck(ctx, tab)
    end)

    local leftTabbox = hub:addLeftTabbox(tab, "Quests")
    local qBox = (leftTabbox and leftTabbox:AddTab("Quests")) or hub:addLeftGroupbox(tab, "Quests", "check-circle")
    local prioBox = (leftTabbox and leftTabbox:AddTab("Priority")) or hub:addLeftGroupbox(tab, "Priority", "list-ordered")
    local evBox = (leftTabbox and leftTabbox:AddTab("Events")) or hub:addLeftGroupbox(tab, "Events", "flame")

    Theme.safeSection(hub, Watcher, "Progression/Quests", function()
        buildQuestsSubTab(ctx, qBox)
    end)
    Theme.safeSection(hub, Watcher, "Progression/Priority", function()
        buildPrioritySubTab(ctx, prioBox)
    end)
    Theme.safeSection(hub, Watcher, "Progression/Events", function()
        buildLiveEventsSubTab(ctx, evBox)
    end)

    local rankBox = hub:addLeftGroupbox(tab, "Rank & Squad", "crown")
    Theme.safeSection(hub, Watcher, "Progression/RankSquad", function()
        buildRankSquadSubTab(ctx, rankBox)
    end)

    local rightTabbox = hub:addRightTabbox(tab, "Economy & Gear")
    local upBox = (rightTabbox and rightTabbox:AddTab("Stats")) or hub:addRightGroupbox(tab, "Stats", "trending-up")
    local gearBox = (rightTabbox and rightTabbox:AddTab("Gear")) or hub:addRightGroupbox(tab, "Gear", "package")
    local packBox = (rightTabbox and rightTabbox:AddTab("Shop")) or hub:addRightGroupbox(tab, "Shop", "shopping-bag")

    Theme.safeSection(hub, Watcher, "Progression/Stats", function()
        buildMultipliersSubTab(ctx, upBox)
    end)
    Theme.safeSection(hub, Watcher, "Progression/Gear", function()
        buildGearSkinsSubTab(ctx, gearBox)
    end)
    Theme.safeSection(hub, Watcher, "Progression/Shop", function()
        buildPacksShopSubTab(ctx, packBox)
    end)
end

function TabProgression.refresh(ctx, now, lastRefreshAt)
    if (now - (lastRefreshAt["progTier2"] or 0)) >= 2.0 then
        lastRefreshAt["progTier2"] = now

        if ctx.progKpiGrid and type(ctx.progKpiGrid.setCells) == "function" then
            local okKpi, cells = pcall(Telemetry.getProgressionKpiCells)
            if okKpi and type(cells) == "table" then
                pcall(ctx.progKpiGrid.setCells, ctx.progKpiGrid, cells)
            end
        end
        if ctx.progPeriodicTable and type(ctx.progPeriodicTable.setRows) == "function" then
            local okPer, perRows = pcall(Telemetry.getPeriodicQuestRows, 6)
            if okPer and type(perRows) == "table" then
                pcall(ctx.progPeriodicTable.setRows, ctx.progPeriodicTable, perRows)
            end
        end
        updateMultiMatrix(ctx)

        if ctx.questLabel and Theme.isLabelVisible(ctx.questLabel) then
            local ok, txt = pcall(QuestService.getDetailedMainQuestText)
            if ok and type(txt) == "string" then
                ctx.setLabelIfChanged("quest", ctx.questLabel, txt)
                if ctx.questBar then
                    local okT, targets = pcall(QuestService.getMainQuestTargets)
                    if okT and type(targets) == "table" and #targets > 0 then
                        local sumPct = 0
                        for _, t in ipairs(targets) do
                            local req = math.max(1, tonumber(t.req) or 1)
                            sumPct = sumPct + math.clamp(((tonumber(t.current) or 0) / req) * 100, 0, 100)
                        end
                        local avgPct = sumPct / #targets
                        pcall(ctx.questBar.setProgress, ctx.questBar, avgPct, "Sath Main Quest", State.formatPct(avgPct), avgPct >= 100 and "active" or "gold")
                    else
                        local okQds, qds = pcall(Registry.getQuestDataStatus)
                        local curNo = tonumber(State.getStat("MainQuestNo")) or 0
                        if okQds and type(qds) == "table" and qds.questInfoLoaded == true and curNo > 0 then
                            pcall(ctx.questBar.setProgress, ctx.questBar, 100, "Sath Main Quest", string.format("All Complete (#%d)", curNo), "active")
                        else
                            pcall(ctx.questBar.setProgress, ctx.questBar, 0, "Sath Main Quest", "Syncing...", "muted")
                        end
                    end
                end
            end
        end
        if ctx.questPriorityLabel and Theme.isLabelVisible(ctx.questPriorityLabel) then
            local ok, txt = pcall(TabProgression.formatQuestPriorityRichText)
            if ok and type(txt) == "string" then
                ctx.setLabelIfChanged("questPriority", ctx.questPriorityLabel, txt)
            end
        end
        if ctx.liveEventsLabel and Theme.isLabelVisible(ctx.liveEventsLabel) then
            local ok, txt = pcall(TabProgression.formatLiveEventsRichText)
            if ok and type(txt) == "string" then
                ctx.setLabelIfChanged("liveEvents", ctx.liveEventsLabel, txt)
                if ctx.liveEventsBar then
                    local snap = Registry.getLiveEventsSnapshot() or {}
                    local qList = type(snap.quests) == "table" and snap.quests or {}
                    local activeQ = nil
                    for _, item in ipairs(qList) do
                        if type(item) == "table" and item.claimed ~= true and item.done ~= true then
                            activeQ = item
                            break
                        end
                    end
                    if activeQ then
                        local pct = tonumber(activeQ.readinessPct) or 0
                        local qName = tostring(activeQ.name or "Event")
                        pcall(ctx.liveEventsBar.setProgress, ctx.liveEventsBar, pct, qName, State.formatPct(pct), pct >= 100 and "active" or "blitz")
                    elseif #qList > 0 then
                        pcall(ctx.liveEventsBar.setProgress, ctx.liveEventsBar, 100, "Live Events", "All Events Complete", "active")
                    else
                        pcall(ctx.liveEventsBar.setProgress, ctx.liveEventsBar, 0, "No Active Event", "0%", "muted")
                    end
                end
            end
        end
        if ctx.xmasShopLabel and Theme.isLabelVisible(ctx.xmasShopLabel) then
            local okS, shopTxt = pcall(TabProgression.formatChristmasShopRichText)
            if okS and type(shopTxt) == "string" then
                ctx.setLabelIfChanged("xmasShop", ctx.xmasShopLabel, shopTxt)
            end
        end
        if ctx.rankLabel and Theme.isLabelVisible(ctx.rankLabel) then
            local ok, txt = pcall(TabProgression.formatRankProgressRichText)
            if ok and type(txt) == "string" then
                ctx.setLabelIfChanged("rank", ctx.rankLabel, txt)
            end
        end
        if ctx.upgradeStatusLabel and Theme.isLabelVisible(ctx.upgradeStatusLabel) then
            local ok, txt = pcall(TabProgression.formatUpgradeSummaryText)
            if ok and type(txt) == "string" then
                ctx.setLabelIfChanged("upgradeStatus", ctx.upgradeStatusLabel, txt)
            end
        end
        if ctx.timeCoinStatusLabel and Theme.isLabelVisible(ctx.timeCoinStatusLabel) then
            local ok, txt = pcall(UpgradeService.getTimeCoinStatusText)
            if ok and type(txt) == "string" then
                ctx.setLabelIfChanged("timeCoinStatus", ctx.timeCoinStatusLabel, txt)
            end
        end
        if ctx.tcShopStatusLabel and Theme.isLabelVisible(ctx.tcShopStatusLabel) then
            local okTc, tcTxt = pcall(formatTimeCoinShopSummary)
            if okTc and type(tcTxt) == "string" then
                ctx.setLabelIfChanged("tcShopStatus", ctx.tcShopStatusLabel, tcTxt)
            end
        end
    end

    if (now - (lastRefreshAt["progTier3"] or 0)) >= 4.0 then
        lastRefreshAt["progTier3"] = now
        updatePackBar(ctx)
        if ctx.loadoutLabel and Theme.isLabelVisible(ctx.loadoutLabel) then
            local ok, txt = pcall(Theme.getEquippedLoadoutText)
            if ok and type(txt) == "string" then
                ctx.setLabelIfChanged("loadout", ctx.loadoutLabel, txt)
            end
        end
        if ctx.smartLoadoutLabel and Theme.isLabelVisible(ctx.smartLoadoutLabel) and type(GearService.getSmartLoadoutStatus) == "function" then
            local okSm, sm = pcall(GearService.getSmartLoadoutStatus)
            if okSm and type(sm) == "table" then
                local smTxt = string.format("Smart Gear [%s]: %s", tostring(sm.context or "Idle"), tostring(sm.equippedSummary or "Standby"))
                ctx.setLabelIfChanged("smartLoadout", ctx.smartLoadoutLabel, smTxt)
            end
        end
        if type(ctx.upgradeBtns) == "table" and ctx.upgradeStatusLabel and Theme.isLabelVisible(ctx.upgradeStatusLabel) then
            for code, btn in pairs(ctx.upgradeBtns) do
                if type(btn) == "table" and type(btn.SetText) == "function" then
                    local txt = UpgradeService.getButtonLabel(code)
                    if ctx.lastBtnTexts[code] ~= txt then
                        ctx.lastBtnTexts[code] = txt
                        pcall(btn.SetText, btn, txt)
                    end
                end
            end
        end
        if ctx.packPlannerLabel and Theme.isLabelVisible(ctx.packPlannerLabel) then
            local okP, planTxt = pcall(function()
                return select(1, GearService.getPackPlannerSummary())
            end)
            if okP and type(planTxt) == "string" then
                ctx.setLabelIfChanged("packPlanner", ctx.packPlannerLabel, planTxt)
            end
        end
        if ctx.hub and ctx.hub.Options and type(ctx.packOpts) == "table" then
            local dd = ctx.hub.Options.pack_select_dd
            local targetOpt = Theme.findOptionByPattern(ctx.packOpts, Config.get("pack_id"), "^#(%d+)")
            if dd and targetOpt and dd.Value ~= targetOpt and type(dd.SetValue) == "function" then
                local prevSup = ctx.suppressDynamicCallback
                ctx.suppressDynamicCallback = true
                pcall(dd.SetValue, dd, targetOpt)
                ctx.suppressDynamicCallback = prevSup
            end
        end
    end
end

return TabProgression
