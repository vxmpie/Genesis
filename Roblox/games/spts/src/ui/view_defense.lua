-- --- Services ---
local Players = game:GetService("Players")

-- --- Modules ---
local Config = require("config")
local Movement = require("movement")
local Registry = require("registry")
local State = require("state")
local KillLogService = require("services/killlog_service")
local QuestService = require("services/quest_service")
local RadarService = require("services/radar_service")
local TrainService = require("services/train_service")
local Telemetry = require("ui/telemetry")
local TelemetrySnapshot = require("ui/telemetry_snapshot")
local Theme = require("ui/theme")

-- --- Module ---
local ViewDefense = {}

-- --- Helpers ---
local function notifyUser(ctx, title, text, dur, accent)
    local host = (type(ctx) == "table") and (ctx.os or ctx.kernel) or nil
    if host and type(host.notify) == "function" then
        pcall(host.notify, host, title, text, dur or 2.5, accent or "accent")
    end
end

local function readLiveF2pAcceptGiftsDisabled()
    local ok, data = pcall(State.getClientData)
    if ok and type(data) == "table" and type(data.Settings) == "table" then
        return data.Settings.AcceptGifts == false, true
    end
    return false, false
end

local function formatDeltaKeySummary(dk)
    local d = type(dk) == "table" and dk or State.getDeltaKeyStatus(false)
    local st = tostring(d and d.state or "UNTRACKED")
    local col = "#94A3B8"
    if st == "ARMED" then
        col = "#34D399"
    elseif st == "WARNING" then
        col = "#F59E0B"
    elseif st == "LOCKED" or st == "EXPIRED_LOCKED" then
        col = "#EF4444"
    end
    local bufMin = math.floor((tonumber(d and d.lockBufferSec) or 1800) / 60)
    return string.format(
        '<font color="%s"><b>[%s]</b></font> %s | Lock %dm | %s',
        col,
        Theme.escapeRichText(st),
        Theme.escapeRichText(tostring(d and d.shortText or "Untracked")),
        bufMin,
        Theme.escapeRichText(tostring(d and d.source or "untracked"))
    )
end

local function buildPlayerOptions()
    local ok, list = pcall(RadarService.getPlayerList)
    local opts = {}
    if ok and type(list) == "table" then
        for _, item in ipairs(list) do
            if type(item) == "table" and item.label then
                table.insert(opts, tostring(item.label))
            end
        end
    else
        list = {}
    end
    if #opts == 0 then
        table.insert(opts, "(No Other Players)")
    end
    return opts, list
end

local function resolveRadarHeroState(plr)
    local info = RadarService.inspectPlayer(plr)
    if not info then
        return {
            title = "No Target Selected",
            tag = "IDLE",
            state = "idle",
            accent = "muted",
            metrics = '<font color="#94A3B8">Select a player to inspect live telemetry.</font>',
        }
    end
    local distStr = (tonumber(info.dist) and info.dist >= 0) and (tostring(info.dist) .. "m") or "?"
    local title = string.format("%s (%s) - %s", tostring(info.name), tostring(info.displayName), distStr)
    local tag, state, accent = "UNKNOWN", "idle", "muted"
    if info.verdict == "YOU CAN 1-SHOT (FS)" then
        tag, state, accent = "1-SHOT (FS)", "active", "active"
    elseif info.verdict == "YOU CAN MELT (PP)" then
        tag, state, accent = "MELT (PP)", "active", "active"
    elseif info.verdict == "EVEN FIGHT" then
        tag, state, accent = "CAUTION", "warn", "amber"
    elseif info.verdict == "HIGH REFLECT / DANGER" then
        tag, state, accent = "DANGER", "danger", "danger"
    elseif info.verdict == "SAFE ZONE" then
        tag, state, accent = "SAFE ZONE", "info", "cyan"
    end
    local repStr = info.realRep ~= nil and State.formatNumber(info.realRep) or "Unknown"
    local estTpStr = info.estTotalPower ~= nil and State.formatNumber(info.estTotalPower)
        or ((info.estBT and info.estBT > 0) and ("~" .. State.formatNumber(info.estBT) .. " BT") or "?")
    local extraTag = (info.guardedBy and ' <font color="#EF4444"><b>[GUARDED]</b></font>' or "")
        .. (((tonumber(info.powerSenseAlpha) or 0) > 0) and ' <font color="#38BDF8"><b>[SENSE]</b></font>' or "")
    local metrics = string.format(
        "Status: %s | Rep: %s | SafeZone: %s | Invis: %s\nHP: %d%% (Max %s) | Est. TP: %s%s",
        Theme.escapeRichText(tostring(info.status or "?")),
        Theme.escapeRichText(repStr),
        info.inSafeZone and "Yes" or "No",
        info.isInvisible and "Yes" or "No",
        tonumber(info.hpPct) or 0,
        State.formatNumber(tonumber(info.maxHp) or 0),
        estTpStr,
        extraTag
    )
    return { title = title, tag = tag, state = state, accent = accent, metrics = metrics }
end

local function refreshRadarInspectAndThreats(v)
    if v.radarHero then
        local ok, h = pcall(resolveRadarHeroState, v.selectedPlayer)
        if ok and type(h) == "table" then
            v.radarHero:setTitle(h.title)
            v.radarHero:setStatus(h.tag, h.state)
            v.radarHero:setAccent(h.accent)
            v.radarHero:setMetrics(h.metrics)
        end
    end
    if v.threatList then
        local okList, rawList = pcall(RadarService.getPlayerList)
        if okList and type(rawList) == "table" then
            local rows = {}
            for _, item in ipairs(rawList) do
                local plr = item and item.player
                if plr and plr.Parent then
                    local okInfo, info = pcall(RadarService.inspectPlayer, plr)
                    info = okInfo and info or nil
                    local isHostile = false
                    local tag, color = "", "muted"
                    if plr:GetAttribute("IsModerator") == true then
                        tag, isHostile, color = "[MOD]", true, "danger"
                    elseif type(info) == "table" and info.guardedBy then
                        tag, isHostile, color = "[GUARDED]", true, "danger"
                    elseif type(info) == "table" and info.verdict == "HIGH REFLECT / DANGER" then
                        tag, isHostile, color = "[DANGER]", true, "danger"
                    elseif type(info) == "table" and info.verdict == "YOU CAN 1-SHOT (FS)" then
                        tag, color = "[1-SHOT]", "active"
                    elseif type(info) == "table" and info.verdict == "EVEN FIGHT" then
                        tag, color = "[EVEN]", "amber"
                    end
                    local distNum = tonumber(item.dist) or 99999
                    local selPlr = plr
                    local selLabel = tostring(item.label or plr.Name)
                    table.insert(rows, {
                        _hostile = isHostile and 0 or 1,
                        _dist = distNum,
                        name = tostring(item.name or plr.Name),
                        tag = tag,
                        verdict = (type(info) == "table" and tostring(info.verdict or "")) or "",
                        distText = (distNum < 99999) and (tostring(distNum) .. "m") or "?",
                        color = color,
                        onTap = function()
                            v.selectedPlayer = selPlr
                            if v.playerDd and type(v.playerDd.setValue) == "function" then
                                v.playerDd:setValue(selLabel, true)
                            end
                            refreshRadarInspectAndThreats(v)
                        end,
                    })
                end
            end
            table.sort(rows, function(a, b)
                if a._hostile ~= b._hostile then
                    return a._hostile < b._hostile
                end
                return a._dist < b._dist
            end)
            local top5 = {}
            for i = 1, math.min(5, #rows) do
                top5[i] = rows[i]
            end
            v.threatList:setRows(top5)
        end
    end
end

-- --- Sub-View Refreshers ---
local function refreshStealthSubView(v, snap)
    if v.survKpi then
        local okKpi, cells = pcall(Telemetry.getSurvivalKpiCells)
        if okKpi and type(cells) == "table" then
            v.survKpi:setCells(cells)
        end
    end
    if v.f2pHero then
        local liveVerified, dataReady = readLiveF2pAcceptGiftsDisabled()
        local cfgGuard = Config.get("surv_f2p_guard") == true
        local badge = liveVerified and "[F2P]" or "[PG]"
        local badgeCol = liveVerified and "active" or "danger"
        local stTag = liveVerified and "VERIFIED" or (dataReady and "OPEN" or "SYNCING")
        local stState = liveVerified and "active" or (dataReady and "danger" or "idle")
        v.f2pHero:setTitle("Verified F2P Guard")
        v.f2pHero:setStatus(stTag, stState)
        v.f2pHero:setAccent(badgeCol)
        v.f2pHero:setBadge(badge, badgeCol)
        v.f2pHero:setMetrics(string.format(
            "Server AcceptGifts: %s | Config Guard: %s\nAliveTime DEFCON: %s",
            liveVerified and '<font color="#34D399"><b>BLOCKED (false)</b></font>' or '<font color="#F87171"><b>OPEN</b></font>',
            cfgGuard and "ON" or "OFF",
            (tonumber(snap.aliveDefcon) == 1) and '<font color="#FBBF24"><b>DEFCON 1 (PROTECTED)</b></font>' or "DEFCON 2 (Normal)"
        ))
    end
    if v.guardianHero then
        local g = type(snap.guardian) == "table" and snap.guardian or {}
        local ap = type(g.autopilot) == "table" and g.autopilot or {}
        local m1 = tonumber(g.mission1Pts or ap.mission1Pts) or 0
        local m1g = math.max(1, tonumber(g.mission1Goal or ap.mission1Goal) or 500)
        local m2 = tonumber(g.mission2Min or ap.mission2Min) or 0
        local m2g = math.max(1, tonumber(g.mission2Goal or ap.mission2Goal) or 300)
        local shatterAgo = g.lastShatterAt and string.format("%.0fs ago", math.max(0, os.clock() - tonumber(g.lastShatterAt))) or "None"
        local psState = (ap.powerSenseActive == true) and ("ACTIVE (" .. tostring(ap.powerSenseTargets or 0) .. ")") or (g.powerSenseUnlocked and "READY" or "LOCKED")
        local gTag = (g.unlocked == true) and "UNLOCKED" or "PROGRESS"
        v.guardianHero:setTitle("Guardian & PowerSense")
        v.guardianHero:setStatus(gTag, (g.unlocked == true) and "active" or "info")
        v.guardianHero:setAccent((g.unlocked == true) and "active" or "cyan")
        v.guardianHero:setMetrics(string.format(
            "M1: %d/%d pts | M2: %d/%d min | Guarding: %s\nShatter: %s | Links: %d | PowerSense: %s",
            m1, m1g, m2, m2g,
            Theme.escapeRichText(tostring(g.guardingName or ap.targetName or "None")),
            shatterAgo,
            tonumber(g.activeLinkCount) or 0,
            psState
        ))
    end
end

local function refreshProxSubView(v, snap)
    if v.deltaKeyPara then
        v.deltaKeyPara:setText(formatDeltaKeySummary(snap.deltaKey))
    end
    if v.lastHopPara then
        local okH, hTxt = pcall(Theme.getLastHopSummary)
        if okH and type(hTxt) == "string" then
            v.lastHopPara:setText(hTxt)
        end
    end
end

local function refreshRadarSubView(v)
    refreshRadarInspectAndThreats(v)
    if v.defeatTable then
        local okDef, rows = pcall(Telemetry.getRecentDefeatRows, 4)
        if okDef and type(rows) == "table" then
            v.defeatTable:setRows(rows)
        end
    end
    if v.killLogPara then
        local okKl, txt = pcall(KillLogService.getSummaryText)
        if okKl and type(txt) == "string" then
            v.killLogPara:setText(txt)
        end
    end
end

-- --- Sub-View Builders ---
local function mountStealthPanel(v, p, ctx)
    local kpiCard = p:addCard("Defense Telemetry", {})
    v.survKpi = kpiCard:addKpiGrid({})

    local f2pCard = p:addCard("Verified F2P Guard", {})
    v.f2pHero = f2pCard:addHeroCard({
        title = "Verified F2P Guard",
        statusTag = "SYNCING",
        statusState = "idle",
        accent = "muted",
        badge = "[PG]",
        badgeColor = "danger",
        metrics = "Checking ClientPlrData.Settings.AcceptGifts...",
    })
    f2pCard:addToggle("surv_f2p_guard", {
        label = "F2P Leaderboard Guard (Block Gifts)",
        onChange = function(val)
            pcall(TrainService.applyF2pGiftGuard, val)
            TelemetrySnapshot.invalidate()
        end,
    })

    local guardCard = p:addCard("Guardian & PowerSense", {})
    v.guardianHero = guardCard:addHeroCard({
        title = "Guardian & PowerSense",
        statusTag = "PROGRESS",
        statusState = "info",
        accent = "cyan",
        metrics = "M1: 0/500 | M2: 0/300 | Shatter: None",
    })
    guardCard:addToggle("surv_auto_guard_squad", { label = "Auto-Guard Squadmate (Mission 2)" })
    guardCard:addToggle("surv_auto_power_sense", { label = "Auto PowerSense Intel" })

    local stCard = p:addCard("Stealth, Evade & DEFCON", {})
    stCard:addToggle("surv_auto_invis", { label = "Auto Invisibility" })
    stCard:addToggle("surv_auto_conceal_aura", { label = "Auto Conceal Aura" })
    stCard:addToggle("surv_strict_stealth", { label = "Strict Stealth" })
    stCard:addButton({
        label = "Toggle Conceal Aura Now",
        variant = "secondary",
        onClick = function()
            local ok = TrainService.toggleConcealAuraNow()
            notifyUser(ctx, "Aura", ok and "Toggled aura visibility" or "Toggle failed", 2, ok and "active" or "danger")
        end,
    })
    stCard:addToggle("surv_ui_dodge", { label = "Ultra Instinct Player Dodge" })
    stCard:addSlider("surv_ui_endurance_pct", {
        label = "UI Endurance Ratio",
        min = 10,
        max = 200,
        step = 5,
        suffix = "%",
        visibleWhen = function() return Config.get("surv_ui_dodge") == true end,
    })
    stCard:addSlider("surv_ui_return_delay", {
        label = "UI Sky Return Delay",
        min = 0.8,
        max = 4.0,
        step = 0.1,
        decimals = 1,
        suffix = "s",
        visibleWhen = function() return Config.get("surv_ui_dodge") == true end,
    })
    stCard:addToggle("surv_auto_counter", { label = "Auto-Counter Weaker PKers" })
    stCard:addToggle("surv_counter_protect_good_rep", {
        label = "Protect Good Rep in Auto-Counter",
        visibleWhen = function() return Config.get("surv_auto_counter") == true end,
    })
    stCard:addSlider("surv_auto_counter_timeout", {
        label = "Auto-Counter Max Chase",
        min = 3,
        max = 12,
        step = 1,
        suffix = "s",
        visibleWhen = function() return Config.get("surv_auto_counter") == true end,
    })
    stCard:addToggle("surv_alive_insurance", { label = "AliveTime DEFCON 1 Insurance" })
    stCard:addToggle("surv_admin_guard", { label = "Admin / Mod Auto-Guard" })
    stCard:addDropdown("surv_admin_action", {
        label = "Admin Guard Action",
        options = { "Pause & Alert", "Server Hop" },
        default = tostring(Config.get("surv_admin_action") or "Server Hop"),
        visibleWhen = function() return Config.get("surv_admin_guard") == true end,
    })
    stCard:addToggle("surv_low_hp_evade", { label = "Low-HP Evade" })
    stCard:addSlider("surv_low_hp_pct", {
        label = "Evade HP Threshold",
        min = 10,
        max = 80,
        step = 1,
        suffix = "%",
        visibleWhen = function() return Config.get("surv_low_hp_evade") == true end,
    })

    local recAcc = stCard:addAccordion("Respawn & Anti-AFK", false)
    recAcc:addToggle("surv_bloxy_guard", { label = "Bloxy Stealth Guard" })
    recAcc:addToggle("surv_auto_respawn", { label = "Auto Respawn" })
    recAcc:addToggle("surv_auto_rejoin", { label = "Auto-Rejoin on Disconnect" })
    recAcc:addToggle("surv_return_spot", { label = "Auto Return Farm Spot" })
    recAcc:addToggle("surv_keep_outside_safezone", { label = "Keep Outside SafeZone" })
    recAcc:addToggle("surv_auto_skip_intro", { label = "Auto-Skip IntroGui" })
    recAcc:addToggle("surv_auto_dismiss_restart", { label = "Auto-Dismiss Restart" })
    recAcc:addToggle("surv_human_input_ping", { label = "Humanized InputPing" })
    recAcc:addToggle("surv_block_game_rejoin", { label = "Block SPTS 15m Auto-Rejoin" })
end

local function mountProxPanel(v, p, ctx)
    local proxCard = p:addCard("Proximity Profiles & Threat Tiers", {})
    proxCard:addToggle("surv_threat_tiered_prox", { label = "Threat-Tiered Proximity Scaling" })
    proxCard:addToggle("surv_nemesis_guard", { label = "Nemesis 0ms APEX Guard" })

    for _, prof in ipairs({
        { title = "WHILE TRAINING", prefix = "surv_prox_train_" },
        { title = "WHILE FARMING MOBS", prefix = "surv_prox_farm_" },
    }) do
        proxCard:addSectionHeader(prof.title)
        local keyEn = prof.prefix .. "enabled"
        proxCard:addToggle(keyEn, { label = "Enable Proximity Response" })
        proxCard:addSlider(prof.prefix .. "radius", {
            label = "Proximity Radius",
            min = 40,
            max = 500,
            step = 10,
            suffix = " studs",
            visibleWhen = function() return Config.get(keyEn) == true end,
        })
        proxCard:addDropdown(prof.prefix .. "action", {
            label = "When Player In Radius",
            options = { "Server Hop", "Sky Perch (In-Bounds)" },
            default = tostring(Config.get(prof.prefix .. "action") or "Server Hop"),
            visibleWhen = function() return Config.get(keyEn) == true end,
        })
        if prof.prefix == "surv_prox_farm_" then
            proxCard:addToggle("surv_prox_farm_zone_sidestep", {
                label = "Sidestep Occupied Zone (45s)",
                visibleWhen = function() return Config.get(keyEn) == true end,
            })
        end
        proxCard:addToggle(prof.prefix .. "allow_friends", {
            label = "Allow Friends Nearby",
            visibleWhen = function() return Config.get(keyEn) == true end,
        })
        proxCard:addToggle(prof.prefix .. "allow_squad", {
            label = "Allow Squad Nearby",
            visibleWhen = function() return Config.get(keyEn) == true end,
        })
        proxCard:addToggle(prof.prefix .. "smart_only", {
            label = "Smart Only (>=50% MaxHP or TP)",
            visibleWhen = function() return Config.get(keyEn) == true end,
        })
    end

    local hopCard = p:addCard("Server Hop, Fortress & Travel", {})
    hopCard:addToggle("surv_low_pop_hop", { label = "Prefer Low-Pop Hop" })
    hopCard:addToggle("surv_hop_yield_memory", { label = "Hop Yield Memory (Avoid Bad Servers)" })
    hopCard:addSlider("surv_hop_max_players", { label = "Low-Pop Max Players", min = 1, max = 18, step = 1, suffix = " plrs" })
    hopCard:addToggle("surv_crowd_hop_enabled", { label = "Auto-Hop When Crowded" })
    hopCard:addDropdown("surv_crowd_hop_fallback", {
        label = "Crowd Hop Fallback",
        options = { "Smart (Lower Only)", "Strict (<= Cap Only)", "Always Lowest" },
        default = tostring(Config.get("surv_crowd_hop_fallback") or "Smart (Lower Only)"),
        visibleWhen = function() return Config.get("surv_crowd_hop_enabled") == true end,
    })
    hopCard:addToggle("surv_hop_on_grief", { label = "Anti-Grief Server Hop" })
    hopCard:addToggle("surv_private_auto_fortress", { label = "Auto-Activate Private Fortress" })
    hopCard:addToggle("surv_private_auto_rejoin", { label = "Auto-Rejoin Private Code" })
    hopCard:addToggle("surv_private_suppress_hops", { label = "Suppress Public Hops in Private" })
    hopCard:addButton({
        label = "Activate Private Fortress Now",
        variant = "secondary",
        onClick = function()
            local ok, res = TrainService.activatePrivateFortress()
            local code = (type(res) == "table" and tostring(res.joinCode or "")) or ""
            notifyUser(ctx, "Private Fortress", ok and ("Locked & PvP OFF" .. (#code > 0 and (" (" .. code .. ")") or "")) or ("Unavailable: " .. tostring(res)), 3, ok and "active" or "amber")
        end,
    })

    hopCard:addSectionHeader("TRAVEL MODE")
    local savedTravel = tostring(Config.get("surv_travel_mode") or "Instant (Fast)")
    if savedTravel ~= "Instant (Fast)" and savedTravel ~= "Ghost-Step (Safe)" then
        savedTravel = "Instant (Fast)"
    end
    hopCard:addDropdown("surv_travel_mode", {
        label = "Travel Mode",
        options = { "Instant (Fast)", "Ghost-Step (Safe)" },
        default = savedTravel,
    })
    hopCard:addToggle("surv_native_skill_tp", {
        label = "Native Skill_Teleport Movement",
        visibleWhen = function() return Config.get("surv_travel_mode") == "Ghost-Step (Safe)" end,
    })
    hopCard:addToggle("surv_ghost_temp_unequip_weight", {
        label = "Ghost Unequip Weight",
        visibleWhen = function() return Config.get("surv_travel_mode") == "Ghost-Step (Safe)" end,
    })
    hopCard:addToggle("surv_ghost_fly_glide", {
        label = "Ghost Fly Glide",
        visibleWhen = function() return Config.get("surv_travel_mode") == "Ghost-Step (Safe)" end,
    })

    hopCard:addSectionHeader("DELTA KEY ARMOR")
    v.deltaKeyPara = hopCard:addParagraph(formatDeltaKeySummary(), { color = "text" })
    hopCard:addToggle("surv_delta_key_lock_enabled", { label = "Delta Key-Lock Fortress" })
    hopCard:addSlider("surv_delta_key_lock_min", {
        label = "Lock Before Expiry",
        min = 15,
        max = 180,
        step = 5,
        suffix = " min",
        visibleWhen = function() return Config.get("surv_delta_key_lock_enabled") == true end,
    })
    hopCard:addPairedButtons({
        label = "Reset Key",
        variant = "secondary",
        onClick = function()
            local ok, status = State.resetDeltaKeyTimer(86400, "manual_reset")
            TelemetrySnapshot.invalidate()
            if v.deltaKeyPara then
                v.deltaKeyPara:setText(formatDeltaKeySummary(status))
            end
            notifyUser(ctx, "Delta Key Armor", ok and ("Reset 24h (" .. tostring(status and status.shortText or "24h") .. ")") or "Reset failed", 3, ok and "active" or "danger")
        end,
    }, {
        label = "Sync Key",
        variant = "secondary",
        onClick = function()
            local status = State.getDeltaKeyStatus(true)
            TelemetrySnapshot.invalidate()
            if v.deltaKeyPara then
                v.deltaKeyPara:setText(formatDeltaKeySummary(status))
            end
            notifyUser(ctx, "Delta Key Armor", string.format("[%s] %s", tostring(status and status.state or "?"), tostring(status and status.shortText or "?")), 3, (status and status.locked) and "danger" or "active")
        end,
    })

    v.lastHopPara = hopCard:addParagraph(Theme.getLastHopSummary(), { color = "muted" })
    hopCard:addPairedButtons({
        label = "Evade Sky",
        variant = "secondary",
        onClick = function()
            Movement.tpToSkyPerch()
            notifyUser(ctx, "Defense", "Warped to Sky Perch (In-Bounds)", 2, "info")
        end,
    }, {
        label = "Hop Now",
        variant = "danger",
        onClick = function()
            TrainService.triggerServerHop("Manual Low-Pop Hop")
        end,
    })
end

local function mountRadarPanel(v, p, ctx)
    local radarCard = p:addCard("Player Radar & Threat List", {})
    local plrOpts = buildPlayerOptions()
    v.selectedPlayer = RadarService.findPlayerByName(plrOpts[1])

    v.playerDd = radarCard:addDropdown("radar_player_dd", {
        label = "Select Player",
        options = plrOpts,
        default = plrOpts[1],
        configKey = "",
        onChange = function(val)
            v.selectedPlayer = RadarService.findPlayerByName(tostring(val))
            if v.spectateOn == true then
                if v.selectedPlayer then
                    RadarService.setSpectate(v.selectedPlayer)
                else
                    RadarService.stopSpectate()
                end
            end
            if v.tabs and v.tabs:getActive() == "radar" then
                refreshRadarInspectAndThreats(v)
            end
        end,
    })

    v.radarHero = radarCard:addHeroCard({
        title = "No Target Selected",
        statusTag = "IDLE",
        statusState = "idle",
        accent = "muted",
        metrics = '<font color="#94A3B8">Select a player to inspect live telemetry.</font>',
    })

    radarCard:addSectionHeader("NEARBY THREATS (TAP INSPECT)")
    v.threatList = radarCard:addThreatList({ maxRows = 5 })

    radarCard:addToggle("radar_spectate", {
        label = "Spectate Selected Player",
        default = false,
        configKey = "",
        onChange = function(val)
            v.spectateOn = (val == true)
            if v.spectateOn and v.selectedPlayer then
                RadarService.setSpectate(v.selectedPlayer)
            else
                RadarService.stopSpectate()
            end
        end,
    })

    local function reloadPlayerList(notify)
        local fresh, rawList = buildPlayerOptions()
        if v.playerDd and type(v.playerDd.setOptions) == "function" then
            v.playerDd:setOptions(fresh, fresh[1])
        end
        v.selectedPlayer = RadarService.findPlayerByName(fresh[1])
        if v.tabs and v.tabs:getActive() == "radar" then
            refreshRadarInspectAndThreats(v)
        end
        if notify then
            notifyUser(ctx, "Radar", string.format("Refreshed: %d player(s)", #rawList), 2, "info")
        end
    end

    radarCard:addPairedButtons({
        label = "TP Player",
        variant = "secondary",
        onClick = function()
            if v.selectedPlayer and RadarService.tpToPlayer(v.selectedPlayer) then
                notifyUser(ctx, "Radar", "Teleported to " .. v.selectedPlayer.Name, 2, "active")
            else
                notifyUser(ctx, "Radar", "Target player unavailable", 2, "amber")
            end
        end,
    }, {
        label = "Refresh Plrs",
        variant = "secondary",
        onClick = function() reloadPlayerList(true) end,
    })

    local klCard = p:addCard("KillLog & Squad Relations", {})
    v.killLogPara = klCard:addParagraph(KillLogService.getSummaryText(), { color = "text" })
    v.defeatTable = klCard:addMetricTable({ maxRows = 4, rowHeight = 36, showBars = false })
    klCard:addToggle("squad_prevent_ally_dmg", { label = "Prevent Damage to Ally Squads" })
    klCard:addToggle("squad_hide_online", {
        label = "Hide Squad Online",
        onChange = function(val) KillLogService.setSquadPrivacy("HideSquadOnline", val) end,
    })
    klCard:addToggle("squad_hide_power", {
        label = "Hide Squad Power",
        onChange = function(val) KillLogService.setSquadPrivacy("HideSquadPower", val) end,
    })
    klCard:addDropdown("surv_threat_alert_action", {
        label = "KillLog Threat Action",
        options = { "Alert Only", "Evade", "Server Hop" },
        default = tostring(Config.get("surv_threat_alert_action") or "Alert Only"),
    })
    klCard:addPairedButtons({
        label = "RelCheck & Log",
        variant = "secondary",
        onClick = function()
            KillLogService.refresh()
            KillLogService.checkRelations()
            refreshRadarSubView(v)
            notifyUser(ctx, "KillLog", "Refreshed KillLog & squad relations", 2, "info")
        end,
    }, {
        label = "Warp Revenge",
        variant = "secondary",
        onClick = function()
            if v.selectedPlayer then
                local ok = KillLogService.warpToRevenge(v.selectedPlayer.UserId)
                notifyUser(ctx, "KillLog", ok and ("Warped to " .. v.selectedPlayer.Name) or "Warp failed/throttled", 2, ok and "active" or "amber")
            end
        end,
    })
    klCard:addPairedButtons({
        label = "Blacklist",
        variant = "danger",
        onClick = function()
            if v.selectedPlayer then
                local ok = KillLogService.saveToBlackList(v.selectedPlayer.UserId)
                notifyUser(ctx, "KillLog", ok and ("BlackListed " .. v.selectedPlayer.Name) or "Save failed", 2, ok and "active" or "amber")
            end
        end,
    }, {
        label = "Unblacklist",
        variant = "secondary",
        onClick = function()
            if v.selectedPlayer then
                local ok = KillLogService.removeFromBlackList(v.selectedPlayer.UserId)
                notifyUser(ctx, "KillLog", ok and ("Removed " .. v.selectedPlayer.Name) or "Remove failed", 2, ok and "active" or "amber")
            end
        end,
    })

    if type(v.radarConns) == "table" then
        for _, c in ipairs(v.radarConns) do
            pcall(function() c:Disconnect() end)
        end
    end
    v.radarConns = {
        Players.PlayerAdded:Connect(function()
            if v.tabs and v.tabs:getActive() == "radar" then
                task.defer(function() pcall(reloadPlayerList, false) end)
            end
        end),
        Players.PlayerRemoving:Connect(function()
            if v.tabs and v.tabs:getActive() == "radar" then
                task.defer(function() pcall(reloadPlayerList, false) end)
            end
        end),
    }
end

local function mountTravelPanel(v, p, ctx)
    local tpLookup = {}
    local function buildTpOptions()
        local opts = { "SafeZone", "Sky Perch (In-Bounds)", "Outside SafeZone" }
        tpLookup = {}
        for _, statKey in ipairs({ "FS", "BT", "PP" }) do
            for _, area in ipairs(Registry.getTrainingAreas(statKey) or {}) do
                if area and area.part then
                    table.insert(opts, area.label)
                    tpLookup[area.label] = { kind = "train", stat = statKey, area = area }
                end
            end
        end
        for _, z in ipairs(Registry.getMonsterZones() or {}) do
            local lbl = "[Mob] " .. tostring(z.label)
            table.insert(opts, lbl)
            tpLookup[lbl] = { kind = "mob", zone = z }
        end
        for _, padStat in ipairs({ "MS", "JF" }) do
            local pads = Registry.getAfkPads(padStat) or {}
            if pads[1] then
                local lbl = "[Gym] AFK " .. padStat .. " Pad"
                table.insert(opts, lbl)
                tpLookup[lbl] = { kind = "pad", part = pads[1] }
            end
        end
        for _, npc in ipairs(Registry.getNPCs() or {}) do
            local lbl = "[NPC] " .. tostring(npc.name)
            table.insert(opts, lbl)
            tpLookup[lbl] = { kind = "npc", npc = npc }
        end
        pcall(function()
            local evSnap = Registry.getLiveEventsSnapshot()
            for _, n in ipairs(type(evSnap) == "table" and evSnap.npcs or {}) do
                if type(n) == "table" and type(n.key) == "string" and #n.key > 0 then
                    local lbl = "[Event NPC] " .. tostring(n.name or n.key)
                    if not tpLookup[lbl] then
                        table.insert(opts, lbl)
                        tpLookup[lbl] = { kind = "event_npc", npcKey = n.key }
                    end
                end
            end
        end)
        return opts
    end

    local function warpBestTrainingArea(statKey)
        local areas = Registry.getTrainingAreas(statKey) or {}
        local bestArea = nil
        local bestGive = -1
        for _, area in ipairs(areas) do
            if type(area) == "table" and area.part then
                local canUse = true
                if type(Registry.canUseTrainingArea) == "function" then
                    local okU, resU = pcall(Registry.canUseTrainingArea, area, statKey)
                    canUse = okU and resU == true
                end
                local give = tonumber(area.give) or 0
                if canUse and give >= bestGive then
                    bestGive = give
                    bestArea = area
                end
            end
        end
        if not bestArea then
            notifyUser(ctx, "Quick Travel", "No usable " .. statKey .. " area found", 2, "amber")
            return
        end
        local cf, useSky = Registry.computeSafeStandCFrame(bestArea.part, statKey)
        local okTp = cf and Movement.tpTo(cf, { skyPlatform = useSky }) ~= false
        notifyUser(ctx, "Quick Travel", okTp and ("Warped to Top " .. statKey) or ("Failed Top " .. statKey), 2, okTp and "active" or "danger")
    end

    local function warpFirstEventNpc()
        local okEv, evSnap = pcall(Registry.getLiveEventsSnapshot)
        local npcs = (okEv and type(evSnap) == "table" and type(evSnap.npcs) == "table") and evSnap.npcs or {}
        for _, n in ipairs(npcs) do
            if type(n) == "table" and type(n.key) == "string" and #n.key > 0 then
                local okTp = QuestService.tpToSpecialNpc(n.key) == true
                notifyUser(ctx, "Quick Travel", okTp and ("Warped to " .. tostring(n.name or n.key)) or "Event NPC warp failed", 2, okTp and "active" or "amber")
                return
            end
        end
        notifyUser(ctx, "Quick Travel", "No active Event NPC found", 2, "amber")
    end

    local travelCard = p:addCard("Quick Travel (3x2)", {})
    v.travelGrid = travelCard:addPresetGrid({
        { id = "top_fs", label = "Top FS", accent = "danger", onClick = function() warpBestTrainingArea("FS") end },
        { id = "top_bt", label = "Top BT", accent = "gold", onClick = function() warpBestTrainingArea("BT") end },
        { id = "top_pp", label = "Top PP", accent = "blitz", onClick = function() warpBestTrainingArea("PP") end },
        { id = "safezone", label = "SafeZone", accent = "active", onClick = function()
            local okTp = Movement.tpToSafeZone() ~= false
            notifyUser(ctx, "Quick Travel", okTp and "Warped to SafeZone" or "SafeZone warp failed", 2, okTp and "active" or "danger")
        end },
        { id = "sky_perch", label = "Sky Perch", accent = "info", onClick = function()
            local okTp = Movement.tpToSkyPerch() ~= false
            notifyUser(ctx, "Quick Travel", okTp and "Warped to Sky Perch" or "Sky Perch warp failed", 2, okTp and "info" or "danger")
        end },
        { id = "event_npc", label = "Event NPC", accent = "gold", onClick = warpFirstEventNpc },
    }, { columns = 3, rowHeight = 38 })

    local tpOpts = buildTpOptions()
    v.selectedTp = tpOpts[1]
    travelCard:addDropdown("quick_tp_dd", {
        label = "Destination",
        options = tpOpts,
        default = tpOpts[1],
        configKey = "",
        onChange = function(val)
            v.selectedTp = tostring(val)
        end,
    })
    travelCard:addButton({
        label = "Teleport Now",
        variant = "primary",
        onClick = function()
            local dest = tostring(v.selectedTp or "SafeZone")
            local okTp = false
            if dest == "SafeZone" then
                okTp = Movement.tpToSafeZone() ~= false
            elseif dest == "Sky Perch (In-Bounds)" then
                okTp = Movement.tpToSkyPerch() ~= false
            elseif dest == "Outside SafeZone" then
                okTp = Movement.tpToOutsideSafeZone() ~= false
            else
                local entry = tpLookup[dest]
                if entry and entry.kind == "train" then
                    local cf, useSky = Registry.computeSafeStandCFrame(entry.area.part, entry.stat)
                    okTp = cf and Movement.tpTo(cf, { skyPlatform = useSky }) ~= false
                elseif entry and entry.kind == "mob" then
                    okTp = Movement.hoverAbove(entry.zone.position, tonumber(Config.get("cb_hover_height")) or 26) ~= false
                elseif entry and entry.kind == "pad" then
                    okTp = Movement.tpTo(CFrame.new(entry.part.Position + Vector3.new(0, 3.2, 0)), { skyPlatform = false }) ~= false
                elseif entry and entry.kind == "npc" then
                    okTp = Movement.tpTo(CFrame.new(entry.npc.position + Vector3.new(0, 3, 4)), { skyPlatform = false }) ~= false
                elseif entry and entry.kind == "event_npc" then
                    okTp = QuestService.tpToSpecialNpc(entry.npcKey) == true
                end
            end
            notifyUser(ctx, "Travel", okTp and ("Teleported to " .. dest) or ("Failed: " .. dest), 2, okTp and "active" or "danger")
        end,
    })
end

-- --- Public API ---
function ViewDefense.mount(ws, ctx)
    ctx = type(ctx) == "table" and ctx or {}
    local v = {
        spectateOn = false,
        selectedPlayer = nil,
        selectedTp = "SafeZone",
    }
    ctx.viewDefense = v

    v.tabs = ws:addSegmentedTabs({
        { id = "stealth", label = "Stealth" },
        { id = "prox", label = "Prox & Hop" },
        { id = "radar", label = "Radar" },
        { id = "travel", label = "Travel" },
    }, {
        activeId = "stealth",
        onChange = function()
            ViewDefense.refresh(TelemetrySnapshot.get(), ctx)
        end,
    })

    mountStealthPanel(v, v.tabs:getPanel("stealth"), ctx)
    mountProxPanel(v, v.tabs:getPanel("prox"), ctx)
    mountRadarPanel(v, v.tabs:getPanel("radar"), ctx)
    mountTravelPanel(v, v.tabs:getPanel("travel"), ctx)

    ViewDefense.refresh(TelemetrySnapshot.get({ force = true }), ctx)
    return v
end

function ViewDefense.refresh(snap, ctx)
    local v = type(ctx) == "table" and ctx.viewDefense or nil
    if not v or not v.tabs then
        return
    end
    local s = type(snap) == "table" and snap or TelemetrySnapshot.get()
    local activeSubView = v.tabs:getActive()
    if activeSubView == "stealth" then
        refreshStealthSubView(v, s)
    elseif activeSubView == "prox" then
        refreshProxSubView(v, s)
    elseif activeSubView == "radar" then
        refreshRadarSubView(v)
    end
end

function ViewDefense.destroy(ctx)
    local v = type(ctx) == "table" and ctx.viewDefense or nil
    if not v then
        return
    end
    if type(v.radarConns) == "table" then
        for _, c in ipairs(v.radarConns) do
            pcall(function() c:Disconnect() end)
        end
        v.radarConns = nil
    end
end

return ViewDefense
