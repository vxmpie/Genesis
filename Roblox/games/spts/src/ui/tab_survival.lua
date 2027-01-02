-- --- Services ---
local Players = game:GetService("Players")

-- --- Modules ---
local Config = require("config")
local Movement = require("movement")
local Registry = require("registry")
local State = require("state")
local Watcher = require("watcher")
local KillLogService = require("services/killlog_service")
local QuestService = require("services/quest_service")
local RadarService = require("services/radar_service")
local TrainService = require("services/train_service")
local Theme = require("ui/theme")
local Telemetry = require("ui/telemetry")

-- --- Module ---
local TabSurvival = {}

-- --- Helpers ---
local function buildStealthBootSubTab(ctx, box)
    local hub = ctx.hub
    hub:addSectionHeader(box, "STEALTH & AURA")
    Theme.addToggle(box, "surv_auto_invis", "Auto Invisibility", "Keep Skill_Invisible active when unlocked")
    Theme.addToggle(box, "surv_auto_conceal_aura", "Auto Conceal Aura", "Conceal visible SPTS_*_AURA and legacy Aura1/2/3 when unlocked (MQ #13+)")
    Theme.addToggle(box, "surv_strict_stealth", "Strict Stealth", "Enforce strict zero-exposure stealth rules against strangers and loud VFX")
    box:AddButton({
        Text = "Toggle Conceal Aura Now",
        Func = function()
            local ok = TrainService.toggleConcealAuraNow()
            hub:notify("Aura", ok and "Fired ConcealRevealAura" or "Failed to fire remote", 2, ok and "check" or "alert-triangle")
        end,
    })
    Theme.addToggle(box, "surv_bloxy_guard", "Bloxy Stealth Guard", "Prevent Bloxy Trophy from equipping while stealthed")

    hub:addSectionHeader(box, "RECOVERY & TRAVEL")
    Theme.addToggle(box, "surv_auto_respawn", "Auto Respawn", "Fire Respawn remote immediately when defeated")
    Theme.addToggle(box, "surv_auto_rejoin", "Auto-Rejoin on Disconnect", "Reconnect automatically after Roblox disconnect/error (pair with executor autoexec)", function(val)
        if ctx.universalCtrl and type(ctx.universalCtrl.setAutoRejoin) == "function" then
            ctx.universalCtrl.setAutoRejoin(val)
        end
    end)
    Theme.addToggle(box, "surv_return_spot", "Auto Return Farm Spot", "Warp back to last farm anchor and re-equip tool after respawn")
    local ghostDepRef = nil
    local function isGhostTravelMode(val)
        local mode = tostring(val or Config.get("surv_travel_mode") or "")
        return mode == "Ghost-Step (Safe)"
    end
    local savedTravel = tostring(Config.get("surv_travel_mode") or "Instant (Fast)")
    if savedTravel ~= "Instant (Fast)" and savedTravel ~= "Ghost-Step (Safe)" then
        savedTravel = "Instant (Fast)"
    end
    local travelModeDd = box:AddDropdown("surv_travel_mode", {
        Values = { "Instant (Fast)", "Ghost-Step (Safe)" },
        Default = savedTravel,
        Text = "Travel Mode",
        Tooltip = "Instant (Fast) uses direct teleports; Ghost-Step (Safe) uses Skill_Teleport and Fly Glide",
        Callback = function(val)
            Config.set("surv_travel_mode", tostring(val))
            if ghostDepRef and type(ghostDepRef.Update) == "function" then
                pcall(ghostDepRef.Update, ghostDepRef)
            end
        end,
    })
    local ghostDep = hub:addDependencyBox(box)
    ghostDepRef = ghostDep
    Theme.addToggle(ghostDep, "surv_native_skill_tp", "Native Skill_Teleport Movement", "Route mid/long travel through SPTS Skill_Teleport remote when ready, with CFrame fallback")
    Theme.addToggle(ghostDep, "surv_ghost_temp_unequip_weight", "Ghost Unequip Weight", "Temporarily unequip leg weights during Ghost-Step travel")
    Theme.addToggle(ghostDep, "surv_ghost_fly_glide", "Ghost Fly Glide", "Use fly glide on eligible mid-range Ghost-Step legs")
    if ghostDep and ghostDep ~= box then
        ghostDep.Update = function(self)
            local show = isGhostTravelMode()
            if self.Holder then
                self.Holder.Visible = show
            end
            if type(self.Resize) == "function" then
                pcall(self.Resize, self)
            end
        end
        pcall(ghostDep.Update, ghostDep)
    else
        Theme.bindDependency(hub, ghostDep, { { travelModeDd or "surv_travel_mode", "Ghost-Step (Safe)" } })
    end
    Theme.addToggle(box, "surv_auto_guard_squad", "Auto-Guard Squadmate (Mission 2)", "Automatically guard a nearby squadmate to advance Guardian Mission 2")
    Theme.addToggle(box, "surv_auto_guard_public_m2", "Auto-Guard Public Innocent/Hero (M2 Power Sense)", "Only targets safe non-Villain, non-Nemesis players within 56m outside SafeZone and auto-stops once Power Sense (300m) unlocks")
    Theme.addToggle(box, "surv_auto_power_sense", "Auto PowerSense Intel", "Automatically activate PowerSense once unlocked and feed intel into RadarService")
    Theme.addToggle(box, "surv_keep_outside_safezone", "Keep Outside SafeZone", "Step outside SafeZone automatically for Rank/Token/Squad ticks")

    hub:addSectionHeader(box, "BOOT & WORLD (ONE-TIME)")
    local showBootTog = box:AddToggle("surv_show_boot_ui", {
        Text = "Show Boot & World Toggles",
        Default = false,
        Tooltip = "Expand or collapse one-time boot, anti-AFK, and F2P guard toggles",
    })
    local bootDep = hub:addDependencyBox(box)
    Theme.addToggle(bootDep, "surv_auto_skip_intro", "Auto-Skip IntroGui", "Auto-skip PLAY screen and respawn after rejoin once save loads")
    Theme.addToggle(bootDep, "surv_auto_dismiss_restart", "Auto-Dismiss Restart", "Auto-dismiss RestartNoticeGui and claim reward if shown")
    Theme.addToggle(bootDep, "surv_f2p_guard", "F2P Leaderboard Guard (Block Gifts)", "Keep server setting AcceptGifts = false to protect F2P Leaderboard eligibility", function(val)
        TrainService.applyF2pGiftGuard(val)
    end)
    Theme.addToggle(bootDep, "surv_human_input_ping", "Humanized InputPing", "Send humanized InputPing every 14-32s while farming to match the new SPTS activity check")
    Theme.addToggle(bootDep, "surv_block_game_rejoin", "Block SPTS 15m Auto-Rejoin", "Drop SPTS built-in 15-minute Rejoin_Request remote and keep activity timer reset")
    Theme.bindDependency(hub, bootDep, { { showBootTog or "surv_show_boot_ui", true } })
end

local function buildEvadeCounterSubTab(ctx, box)
    local hub = ctx.hub
    hub:addSectionHeader(box, "ADMIN & HP EVADE")
    Theme.addToggle(box, "surv_admin_guard", "Admin / Mod Auto-Guard", "Detect staff or CST_Admin_FF in server and pause or hop automatically")
    box:AddDropdown("surv_admin_action", {
        Values = { "Pause & Alert", "Server Hop" },
        Default = Config.get("surv_admin_action"),
        Text = "Admin Guard Action",
        Callback = function(val)
            Config.set("surv_admin_action", tostring(val))
        end,
    })

    local lowHpTog = Theme.addToggle(box, "surv_low_hp_evade", "Low-HP Evade", "Evade to Sky Perch when HP drops below threshold")
    Theme.addToggle(box, "surv_alive_insurance", "AliveTime Insurance", "Escalate defense posture when high AliveTime streak is at risk")
    local lowHpDep = hub:addDependencyBox(box)
    Theme.addSlider(lowHpDep, "surv_low_hp_pct", "Evade HP Threshold", 10, 80, 0, "%")
    Theme.bindDependency(hub, lowHpDep, { { lowHpTog or "surv_low_hp_evade", true } })

    box:AddDropdown("surv_evade_dest", {
        Values = { "Sky Perch (In-Bounds)" },
        Default = Config.get("surv_evade_dest"),
        Text = "Evade Destination",
        Tooltip = "Sky Perch (In-Bounds) avoids SafeZone stalls during automated evasion",
        Callback = function(val)
            Config.set("surv_evade_dest", tostring(val))
        end,
    })

    hub:addSectionHeader(box, "ULTRA INSTINCT & COUNTER")
    local uiDodgeTog = Theme.addToggle(box, "surv_ui_dodge", "Ultra Instinct Player Dodge", "Detect incoming player Spheres/Bullets/Skills, compute endurance vs MaxHealth, Sky Blink if lethal, and return after attack ends")
    local uiDodgeDep = hub:addDependencyBox(box)
    Theme.addSlider(uiDodgeDep, "surv_ui_endurance_pct", "UI Endurance Ratio", 10, 200, 0, "%")
    Theme.addSlider(uiDodgeDep, "surv_ui_return_delay", "UI Sky Return Delay", 0.8, 4.0, 1, "s")
    Theme.bindDependency(hub, uiDodgeDep, { { uiDodgeTog or "surv_ui_dodge", true }, { "ui_expert_mode", true } })

    local counterTog = Theme.addToggle(box, "surv_auto_counter", "Auto-Counter Weaker PKers", "Counter-attack PKers rated 1-Shot (FS) or Melt (PP) instead of fleeing")
    local counterDep = hub:addDependencyBox(box)
    Theme.addToggle(counterDep, "surv_counter_protect_good_rep", "Protect Good Rep in Auto-Counter", "Skip Auto-Counter on Innocent/Hero attackers to avoid Lawbreaker status in 1.25")
    Theme.addSlider(counterDep, "surv_auto_counter_timeout", "Auto-Counter Max Chase (s)", 3, 12, 0, "s")
    Theme.bindDependency(hub, counterDep, { { counterTog or "surv_auto_counter", true } })
end

local function buildProximitySubTab(ctx, box)
    local hub = ctx.hub
    Theme.addToggle(box, "surv_threat_tiered_prox", "Tiered Threat Proximity", "Scale proximity response based on attacker power tier and threat level")
    for _, proxProf in ipairs({
        { title = "WHILE TRAINING", prefix = "surv_prox_train_", enableTip = "React when a player enters radius while training outside SafeZone" },
        { title = "WHILE FARMING MOBS (RING 2: ANTI-PK)", prefix = "surv_prox_farm_", enableTip = "React when a player enters radius while farming monsters" },
    }) do
        hub:addSectionHeader(box, proxProf.title)
        local pTog = Theme.addToggle(box, proxProf.prefix .. "enabled", "Enable Proximity Response", proxProf.enableTip)
        local pDep = hub:addDependencyBox(box)
        Theme.addSlider(pDep, proxProf.prefix .. "radius", "Proximity Radius", 40, 500, 0, " studs")
        pDep:AddDropdown(proxProf.prefix .. "action", {
            Values = { "Server Hop", "Sky Perch (In-Bounds)" },
            Default = Config.get(proxProf.prefix .. "action"),
            Text = "When Player In Radius",
            Tooltip = "Server Hop = instantly hop to a lower-population server; Sky Perch (In-Bounds) = evade upward in-bounds without SafeZone stalls",
            Callback = function(val)
                Config.set(proxProf.prefix .. "action", tostring(val))
            end,
        })
        if proxProf.prefix == "surv_prox_farm_" then
            Theme.addToggle(pDep, "surv_prox_farm_zone_sidestep", "Sidestep Occupied Zone (45s)", "Skip to another safe mob zone for 45s before hopping when non-hostile player enters radius")
        end
        Theme.bindDependency(hub, pDep, { { pTog or (proxProf.prefix .. "enabled"), true } })
        local pExpertDep = hub:addDependencyBox(box)
        Theme.addToggle(pExpertDep, proxProf.prefix .. "allow_friends", "Allow Friends Nearby", "Ignore Roblox friends inside radius")
        Theme.addToggle(pExpertDep, proxProf.prefix .. "allow_squad", "Allow Squad Nearby", "Ignore ally squad members inside radius")
        Theme.addToggle(pExpertDep, proxProf.prefix .. "smart_only", "Smart Only (>=50% MaxHP or TP)", "Ignore players under 50% of your MaxHP or Total Power; always react to BlackList/Enemy/Revenge")
        Theme.bindDependency(hub, pExpertDep, { { pTog or (proxProf.prefix .. "enabled"), true }, { "ui_expert_mode", true } })
    end
end

local function formatDeltaKeySummary()
    local dk = State.getDeltaKeyStatus(false)
    local st = tostring(dk and dk.state or "UNTRACKED")
    local col = "#94A3B8"
    if st == "ARMED" then
        col = "#34D399"
    elseif st == "WARNING" then
        col = "#F59E0B"
    elseif st == "LOCKED" or st == "EXPIRED_LOCKED" then
        col = "#EF4444"
    end
    local bufMin = math.floor((tonumber(dk and dk.lockBufferSec) or 1800) / 60)
    local src = tostring(dk and dk.source or "untracked")
    local shortTxt = tostring(dk and dk.shortText or "Untracked")
    return string.format(
        '<font color="%s"><b>[%s]</b></font> %s | Lock %dm | %s',
        col,
        Theme.escapeRichText(st),
        Theme.escapeRichText(shortTxt),
        bufMin,
        Theme.escapeRichText(src)
    )
end

local function buildServerHopBox(ctx, box)
    local hub = ctx.hub
    Theme.addToggle(box, "surv_low_pop_hop", "Prefer Low-Pop Hop", "Pick smallest unvisited public server under max player cap")
    local hopExpertDep = hub:addDependencyBox(box)
    Theme.addSlider(hopExpertDep, "surv_prox_hop_grace_sec", "Post-Join Hop Grace", 5, 120, 0, "s")
    Theme.bindDependency(hub, hopExpertDep, { { "ui_expert_mode", true } })
    box:AddSlider("surv_hop_max_players", {
        Text = "Low-Pop Max Players",
        Default = math.clamp(tonumber(Config.get("surv_hop_max_players")) or 10, 1, 18),
        Min = 1,
        Max = 18,
        Rounding = 0,
        Suffix = " plrs",
        Compact = false,
        Tooltip = "Max players including yourself (e.g. 2 hops at 3+ players, 1 seeks solo)",
        Callback = function(val)
            Config.set("surv_hop_max_players", tonumber(val) or 10)
        end,
    })

    local crowdTog = Theme.addToggle(box, "surv_crowd_hop_enabled", "Auto-Hop When Crowded", "Auto-hop after grace period when server exceeds max player cap (skips combat & respawn)")
    local crowdDep = hub:addDependencyBox(box)
    crowdDep:AddDropdown("surv_crowd_hop_fallback", {
        Values = { "Smart (Lower Only)", "Strict (<= Cap Only)", "Always Lowest" },
        Default = Config.get("surv_crowd_hop_fallback"),
        Text = "Crowd Hop Fallback",
        Callback = function(val)
            Config.set("surv_crowd_hop_fallback", tostring(val))
        end,
    })
    Theme.bindDependency(hub, crowdDep, { { crowdTog or "surv_crowd_hop_enabled", true } })
    local crowdExpertDep = hub:addDependencyBox(box)
    Theme.addSlider(crowdExpertDep, "surv_crowd_hop_grace", "Crowd Grace Period", 5, 60, 0, "s")
    Theme.bindDependency(hub, crowdExpertDep, { { crowdTog or "surv_crowd_hop_enabled", true }, { "ui_expert_mode", true } })

    local griefTog = Theme.addToggle(box, "surv_hop_on_grief", "Anti-Grief Server Hop", "Server hop if defeated repeatedly outside BT Death-Train")
    local griefDep = hub:addDependencyBox(box)
    Theme.addSlider(griefDep, "surv_grief_deaths", "Grief Limit", 2, 10, 0, "x")
    Theme.addSlider(griefDep, "surv_grief_window", "Grief Window", 30, 300, 0, "s")
    Theme.bindDependency(hub, griefDep, { { griefTog or "surv_hop_on_grief", true }, { "ui_expert_mode", true } })

    hub:addSectionHeader(box, "PRIVATE SERVER FORTRESS")
    Theme.addToggle(box, "surv_private_auto_rejoin", "Auto-Rejoin Private Code", "Rejoin saved 6-digit Reserved Private Server JoinCode after unexpected disconnect")
    Theme.addToggle(box, "surv_private_suppress_hops", "Suppress Public Hops in Private", "Keep Crowd/Low-Pop/Witness hops paused while inside a Reserved Private Server")
    box:AddButton({
        Text = "Activate Private Fortress",
        Tooltip = "Lock Reserved Private Server and disable PvP (owner only)",
        Func = function()
            local ok, res = TrainService.activatePrivateFortress()
            if ok then
                local code = (type(res) == "table" and tostring(res.joinCode or "")) or ""
                hub:notify("Private Fortress", "Locked & PvP OFF" .. (#code > 0 and (" (Code " .. code .. ")") or ""), 3, "shield")
            else
                hub:notify("Private Fortress", "Unavailable: " .. tostring(res or "not owner"), 3, "alert-triangle")
            end
        end,
    })

    hub:addSectionHeader(box, "DELTA KEY ARMOR")
    ctx.deltaKeyLabel = Theme.enableRichText(box:AddLabel({
        Text = formatDeltaKeySummary(),
        DoesWrap = true,
    }))
    local dkTog = Theme.addToggle(box, "surv_delta_key_lock_enabled", "Delta Key-Lock Fortress", "Block automated Server Hops and SPTS 15m auto-rejoin before Delta key expires (Admin and Manual Hop still work)")
    local dkDep = hub:addDependencyBox(box)
    Theme.addSlider(dkDep, "surv_delta_key_lock_min", "Lock Before Expiry", 15, 180, 0, " min")
    Theme.bindDependency(hub, dkDep, { { dkTog or "surv_delta_key_lock_enabled", true } })
    hub:addPairedButtons(box, {
        Text = "Reset 24h Key",
        Tooltip = "Mark Delta key renewed now (saves 24h timer to delta_key_state.json)",
        Func = function()
            local ok, status = State.resetDeltaKeyTimer(86400, "manual_reset")
            if ctx.deltaKeyLabel then
                ctx.setLabelIfChanged("deltaKey", ctx.deltaKeyLabel, formatDeltaKeySummary())
            end
            hub:notify(
                "Delta Key Armor",
                ok and ("Reset 24h timer (" .. tostring(status and status.shortText or "24h left") .. ")") or "Failed to write delta_key_state.json",
                3,
                ok and "shield" or "alert-triangle"
            )
        end,
    }, {
        Text = "Sync Key File",
        Tooltip = "Reload delta_key_state.json from disk (synced by PC Watchdog ADB)",
        Func = function()
            local status = State.getDeltaKeyStatus(true)
            if ctx.deltaKeyLabel then
                ctx.setLabelIfChanged("deltaKey", ctx.deltaKeyLabel, formatDeltaKeySummary())
            end
            hub:notify(
                "Delta Key Armor",
                string.format("[%s] %s (%s)", tostring(status.state), tostring(status.shortText), tostring(status.source)),
                3,
                status.locked and "alert-triangle" or "check"
            )
        end,
    })

    ctx.lastHopLabel = box:AddLabel({
        Text = Theme.getLastHopSummary(),
        DoesWrap = true,
    })

    hub:addPairedButtons(box, {
        Text = "Evade Sky",
        Tooltip = "Evade to Sky Perch (In-Bounds)",
        Func = function()
            Movement.tpToSkyPerch()
            hub:notify("Survival", "Warped to Sky Perch (In-Bounds)", 2, "shield")
        end,
    }, {
        Text = "Hop Now",
        Tooltip = "Trigger manual Low-Pop Server Hop now",
        Func = function()
            TrainService.triggerServerHop("Manual Low-Pop Hop")
        end,
    })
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
    local distStr = (info.dist >= 0) and (tostring(info.dist) .. "m") or "?"
    local title = string.format("%s (%s) - %s", info.name, info.displayName, distStr)
    local tag = "UNKNOWN"
    local state = "idle"
    local accent = "muted"
    if info.verdict == "YOU CAN 1-SHOT (FS)" then
        tag, state, accent = "1-SHOT (FS)", "active", "active"
    elseif info.verdict == "YOU CAN MELT (PP)" then
        tag, state, accent = "MELT (PP)", "active", "active"
    elseif info.verdict == "EVEN FIGHT" then
        tag, state, accent = "CAUTION", "gold", "gold"
    elseif info.verdict == "HIGH REFLECT / DANGER" then
        tag, state, accent = "DANGER", "danger", "danger"
    elseif info.verdict == "SAFE ZONE" then
        tag, state, accent = "SAFE ZONE", "info", "info"
    end
    local repStr = info.realRep ~= nil and State.formatNumber(info.realRep) or "Unknown"
    local readableGear = {}
    for _, raw in ipairs(info.equipped or {}) do
        table.insert(readableGear, RadarService.humanizeGearName(raw))
    end
    local gearStr = (#readableGear > 0) and table.concat(readableGear, ", ") or "None"
    local hpPct = tonumber(info.hpPct) or 0
    local estTpStr = "?"
    if info.estTotalPower ~= nil then
        if info.powerSource == "SPTS_Invisible" then
            estTpStr = ">=" .. State.formatNumber(info.estTotalPower) .. " (BT+PP)"
        else
            estTpStr = State.formatNumber(info.estTotalPower)
        end
    elseif info.estBT ~= nil and info.estBT > 0 then
        estTpStr = "Est. BT: ~" .. State.formatNumber(info.estBT)
    end
    local gcTag = info.isGlassCannon == true and " [GLASS-CANNON]" or ""
    if info.guardedBy then
        gcTag = gcTag .. ' <font color="#EF4444"><b>[GUARDED]</b></font>'
    end
    if (tonumber(info.powerSenseAlpha) or 0) > 0 then
        gcTag = gcTag .. ' <font color="#60A5FA"><b>[SENSE]</b></font>'
    end
    local metrics = string.format(
        "Status: %s | Rep: %s | SafeZone: %s | Invis: %s\nHP: %d%% (Max %s) | Est. TP: %s%s | Gear: %s",
        Theme.escapeRichText(info.status),
        Theme.escapeRichText(repStr),
        info.inSafeZone and "Yes" or "No",
        info.isInvisible and "Yes" or "No",
        hpPct,
        State.formatNumber(info.maxHp),
        estTpStr,
        gcTag,
        Theme.escapeRichText(gearStr)
    )
    return {
        title = title,
        tag = tag,
        state = state,
        accent = accent,
        metrics = metrics,
    }
end

local function formatKillLogTargetBanner(ctx)
    local plr = ctx and ctx.selectedRadarPlayer
    if plr and plr.Parent then
        return string.format('<font color="#F5B82E"><b>Target:</b> %s</font>', Theme.escapeRichText(plr.Name))
    end
    return '<font color="#94A3B8"><b>Target:</b> None selected (pick in Radar)</font>'
end

local function updateRadarCard(ctx)
    if ctx.killLogTargetLabel then
        ctx.setLabelIfChanged("killLogTarget", ctx.killLogTargetLabel, formatKillLogTargetBanner(ctx))
    end
    if not ctx.radarHeroCard then
        return
    end
    local ok, h = pcall(resolveRadarHeroState, ctx.selectedRadarPlayer)
    if ok and type(h) == "table" then
        pcall(function()
            ctx.radarHeroCard:setTitle(h.title)
            ctx.radarHeroCard:setStatus(h.tag, h.state)
            ctx.radarHeroCard:setAccent(h.accent)
            ctx.radarHeroCard:setMetrics(h.metrics)
        end)
    end
end

local function updateThreatList(ctx)
    if not ctx.threatList or type(ctx.threatList.setRows) ~= "function" then
        return
    end
    local ok, rawList = pcall(RadarService.getPlayerList)
    if not ok or type(rawList) ~= "table" then
        return
    end
    local rows = {}
    for _, item in ipairs(rawList) do
        local plr = item and item.player
        if plr and plr.Parent then
            local okInfo, info = pcall(RadarService.inspectPlayer, plr)
            if not okInfo then
                info = nil
            end
            local okAlly, isAlly = pcall(KillLogService.isAllySquadMember, plr)
            local isAllySafe = okAlly and isAlly == true
            local okEnemy, isEnemy = pcall(KillLogService.isEnemySquadMember, plr)
            local okBlack, isBlack = pcall(KillLogService.isBlackListed, plr)
            local okRev, isRev = pcall(KillLogService.isRevengeTarget, plr)
            local tag = ""
            local isHostile = false
            local color = "muted"
            if plr:GetAttribute("IsModerator") == true then
                tag = "[MOD]"
                isHostile = true
                color = "danger"
            elseif type(info) == "table" and info.guardedBy then
                tag = "[GUARDED]"
                isHostile = true
                color = "danger"
            elseif (not isAllySafe) and ((okEnemy and isEnemy == true) or (okBlack and isBlack == true) or (okRev and isRev == true)) then
                tag = "[ENEMY]"
                isHostile = true
                color = "danger"
            elseif type(info) == "table" and (tonumber(info.powerSenseAlpha) or 0) > 0 then
                tag = "[SENSE]"
                color = "info"
            elseif type(info) == "table" and info.verdict == "YOU CAN 1-SHOT (FS)" then
                tag = "[1-SHOT]"
                color = "active"
            elseif type(info) == "table" and info.verdict == "HIGH REFLECT / DANGER" then
                isHostile = true
                color = "danger"
            elseif type(info) == "table" and info.verdict == "EVEN FIGHT" then
                color = "gold"
            end
            local shortVerdict = ""
            if type(info) == "table" then
                if info.verdict == "YOU CAN 1-SHOT (FS)" then
                    shortVerdict = "1-SHOT"
                elseif info.verdict == "YOU CAN MELT (PP)" then
                    shortVerdict = "MELT"
                elseif info.verdict == "SAFE ZONE" then
                    shortVerdict = "SAFE"
                elseif info.verdict == "EVEN FIGHT" then
                    shortVerdict = "EVEN"
                elseif info.verdict == "HIGH REFLECT / DANGER" then
                    shortVerdict = "DANGER"
                end
            end
            local distNum = tonumber(item.dist) or 99999
            local distText = (distNum < 99999) and (tostring(distNum) .. "m") or "?"
            local selectedRef = plr
            local selectedLabel = item.label
            table.insert(rows, {
                _hostile = isHostile and 0 or 1,
                _dist = distNum,
                name = tostring(item.name or plr.Name),
                tag = tag,
                verdict = shortVerdict,
                distText = distText,
                color = color,
                onTap = function()
                    pcall(function()
                        if ctx.hub and type(ctx.hub.ensureIdentity) == "function" then
                            ctx.hub:ensureIdentity()
                        end
                        ctx.selectedRadarPlayer = selectedRef
                        local dd = ctx.hub and ctx.hub.Options and ctx.hub.Options.radar_player_dd
                        if dd and type(dd.SetValue) == "function" then
                            local prevSup = ctx.suppressDynamicCallback
                            ctx.suppressDynamicCallback = true
                            pcall(dd.SetValue, dd, selectedLabel)
                            ctx.suppressDynamicCallback = prevSup == true
                        end
                        updateRadarCard(ctx)
                    end)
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
    pcall(ctx.threatList.setRows, ctx.threatList, top5)
end

local function buildPlayerRadarSubTab(ctx, box)
    local hub = ctx.hub
    local function buildPlayerOpts()
        local list = RadarService.getPlayerList()
        local opts = {}
        for _, item in ipairs(list) do
            table.insert(opts, item.label)
        end
        if #opts == 0 then
            table.insert(opts, "(No Other Players)")
        end
        return opts, list
    end

    local plrOpts = buildPlayerOpts()
    ctx.selectedRadarPlayer = RadarService.findPlayerByName(plrOpts[1])
    local plrDd = box:AddDropdown("radar_player_dd", {
        Values = plrOpts,
        Default = plrOpts[1],
        Text = "Select Player",
        Tooltip = RadarService.INSPECT_TOOLTIP,
        Callback = function(val)
            if ctx.suppressDynamicCallback then
                return
            end
            ctx.selectedRadarPlayer = RadarService.findPlayerByName(tostring(val))
            if hub.Toggles and hub.Toggles.radar_spectate and hub.Toggles.radar_spectate.Value == true then
                if ctx.selectedRadarPlayer then
                    RadarService.setSpectate(ctx.selectedRadarPlayer)
                else
                    RadarService.stopSpectate()
                end
            end
            updateRadarCard(ctx)
        end,
    })

    local function refreshPlayerDropdown(preserveCurrent, notifyUser)
        local fresh, rawList = buildPlayerOpts()
        local chosenLabel = fresh[1]
        local prevPlr = preserveCurrent and ctx.selectedRadarPlayer or nil
        if prevPlr and prevPlr.Parent then
            for _, item in ipairs(rawList) do
                if item.player == prevPlr then
                    chosenLabel = item.label
                    break
                end
            end
        end
        local prevSup = ctx.suppressDynamicCallback
        ctx.suppressDynamicCallback = true
        pcall(function()
            if plrDd and type(plrDd.SetValues) == "function" then
                pcall(plrDd.SetValues, plrDd, fresh)
                pcall(plrDd.SetValue, plrDd, chosenLabel)
            end
        end)
        ctx.suppressDynamicCallback = prevSup == true
        ctx.selectedRadarPlayer = RadarService.findPlayerByName(chosenLabel)
        if (not ctx.selectedRadarPlayer or not ctx.selectedRadarPlayer.Parent)
            and hub.Toggles and hub.Toggles.radar_spectate and hub.Toggles.radar_spectate.Value == true
        then
            RadarService.stopSpectate()
            pcall(hub.Toggles.radar_spectate.SetValue, hub.Toggles.radar_spectate, false)
        end
        updateRadarCard(ctx)
        updateThreatList(ctx)
        if notifyUser then
            hub:notify("Radar", string.format("Refreshed: %d other player(s) in server", #rawList), 2, "refresh-cw")
        end
    end
    ctx.refreshRadarPlayers = refreshPlayerDropdown
    if type(ctx.dynamicRefreshers) == "table" then
        table.insert(ctx.dynamicRefreshers, function()
            refreshPlayerDropdown(true, false)
        end)
    end
    if type(ctx.radarConns) == "table" then
        for _, c in ipairs(ctx.radarConns) do
            pcall(function() c:Disconnect() end)
        end
    end
    ctx.radarConns = {
        Players.PlayerAdded:Connect(function()
            task.defer(function()
                pcall(refreshPlayerDropdown, true, false)
            end)
        end),
        Players.PlayerRemoving:Connect(function()
            task.defer(function()
                pcall(refreshPlayerDropdown, true, false)
            end)
        end),
    }

    ctx.radarHeroCard = hub:addHeroCard(box, {
        title = "No Target Selected",
        statusTag = "IDLE",
        statusState = "idle",
        accent = "muted",
        metrics = '<font color="#94A3B8">Select a player to inspect live telemetry.</font>',
    })
    if type(hub.addThreatList) == "function" then
        hub:addSectionHeader(box, "NEARBY THREATS (TAP INSPECT)")
        ctx.threatList = hub:addThreatList(box, { maxRows = 5 })
    end
    task.defer(function()
        if type(hub.ensureIdentity) == "function" then
            hub:ensureIdentity()
        end
        pcall(updateRadarCard, ctx)
        pcall(updateThreatList, ctx)
    end)

    box:AddToggle("radar_spectate", {
        Text = "Spectate Selected Player",
        Default = false,
        Tooltip = "Focus camera on selected player; toggle off to restore",
        Callback = function(val)
            if val == true and ctx.selectedRadarPlayer then
                RadarService.setSpectate(ctx.selectedRadarPlayer)
            else
                RadarService.stopSpectate()
            end
        end,
    })

    hub:addPairedButtons(box, {
        Text = "TP Player",
        Tooltip = "Teleport to selected player",
        Func = function()
            if ctx.selectedRadarPlayer and RadarService.tpToPlayer(ctx.selectedRadarPlayer) then
                hub:notify("Radar", "Teleported to " .. ctx.selectedRadarPlayer.Name, 2, "compass")
            else
                hub:notify("Radar", "Target player unavailable", 2, "alert-triangle")
            end
        end,
    }, {
        Text = "Refresh Plrs",
        Tooltip = "Refresh player list in current server",
        Func = function()
            refreshPlayerDropdown(false, true)
        end,
    })
end

local function buildKillLogSquadSubTab(ctx, box)
    local hub = ctx.hub
    ctx.killLogTargetLabel = Theme.enableRichText(box:AddLabel({
        Text = formatKillLogTargetBanner(ctx),
        DoesWrap = true,
    }))
    ctx.killLogLabel = Theme.enableRichText(box:AddLabel({
        Text = KillLogService.getSummaryText(),
        DoesWrap = true,
    }))
    ctx.survDefeatTable = hub:addMetricTable(box, { maxRows = 4, rowHeight = 24, showBars = false })
    local okDef, defRows = pcall(Telemetry.getRecentDefeatRows, 4)
    if okDef and type(defRows) == "table" then
        pcall(ctx.survDefeatTable.setRows, ctx.survDefeatTable, defRows)
    end
    Theme.addToggle(box, "squad_prevent_ally_dmg", "Prevent Damage to Ally Squads", "Keep game AllyFriendlyFire setting enabled")
    Theme.addToggle(box, "squad_hide_online", "Hide Squad Online", "Hide your online status from squad members (opt-in)", function(val)
        KillLogService.setSquadPrivacy("HideSquadOnline", val)
    end)
    Theme.addToggle(box, "squad_hide_power", "Hide Squad Power", "Hide your power stat from squad members (opt-in)", function(val)
        KillLogService.setSquadPrivacy("HideSquadPower", val)
    end)
    box:AddDropdown("surv_threat_alert_action", {
        Values = { "Alert Only", "Evade", "Server Hop" },
        Default = Config.get("surv_threat_alert_action"),
        Text = "KillLog Threat Action",
        Tooltip = "Action when a Black List, Enemy Squad, or Revenge player is in server",
        Callback = function(val)
            Config.set("surv_threat_alert_action", tostring(val))
        end,
    })
    hub:addPairedButtons(box, {
        Text = "Refresh Log",
        Tooltip = "Refresh KillLog entries from server",
        Func = function()
            KillLogService.refresh()
            KillLogService.checkRelations()
            if ctx.killLogLabel then
                ctx.setLabelIfChanged("killlog", ctx.killLogLabel, KillLogService.getSummaryText())
            end
        end,
    }, {
        Text = "Warp Rev",
        Tooltip = "Warp to selected player for Revenge",
        Func = function()
            if ctx.selectedRadarPlayer then
                local ok = KillLogService.warpToRevenge(ctx.selectedRadarPlayer.UserId)
                hub:notify("KillLog", ok and ("Warped to " .. ctx.selectedRadarPlayer.Name) or "Warp failed/throttled", 2, ok and "compass" or "alert-triangle")
            end
        end,
    })
    hub:addPairedButtons(box, {
        Text = "Blacklist",
        Tooltip = "Save selected player to BlackList",
        Func = function()
            if ctx.selectedRadarPlayer then
                local ok = KillLogService.saveToBlackList(ctx.selectedRadarPlayer.UserId)
                hub:notify("KillLog", ok and ("BlackListed " .. ctx.selectedRadarPlayer.Name) or "Save failed/throttled", 2, ok and "check" or "alert-triangle")
            end
        end,
    }, {
        Text = "Unblacklist",
        Tooltip = "Remove selected player from BlackList",
        Func = function()
            if ctx.selectedRadarPlayer then
                local ok = KillLogService.removeFromBlackList(ctx.selectedRadarPlayer.UserId)
                hub:notify("KillLog", ok and ("Removed " .. ctx.selectedRadarPlayer.Name) or "Remove failed/throttled", 2, ok and "check" or "alert-triangle")
            end
        end,
    })
    box:AddButton({
        Text = "Toggle Player Tag",
        Func = function()
            if ctx.selectedRadarPlayer then
                local ok = KillLogService.toggleTag(ctx.selectedRadarPlayer.UserId)
                hub:notify("KillLog", ok and ("Toggled tag for " .. ctx.selectedRadarPlayer.Name) or "Tag failed/throttled", 2, ok and "tag" or "alert-triangle")
            end
        end,
    })
end

local function buildQuickTravelSubTab(ctx, box)
    local hub = ctx.hub
    local tpLookup = {}
    local function buildTpOptions()
        local opts = { "SafeZone", "Sky Perch (In-Bounds)", "Outside SafeZone" }
        tpLookup = {}
        for _, statKey in ipairs({ "FS", "BT", "PP" }) do
            for _, area in ipairs(Registry.getTrainingAreas(statKey)) do
                if area.part then
                    table.insert(opts, area.label)
                    tpLookup[area.label] = { kind = "train", stat = statKey, area = area }
                end
            end
        end
        for _, z in ipairs(Registry.getMonsterZones()) do
            local lbl = "[Mob] " .. z.label
            table.insert(opts, lbl)
            tpLookup[lbl] = { kind = "mob", zone = z }
        end
        for _, padStat in ipairs({ "MS", "JF" }) do
            local pads = Registry.getAfkPads(padStat)
            if pads[1] then
                local lbl = "[Gym] AFK " .. padStat .. " Pad"
                table.insert(opts, lbl)
                tpLookup[lbl] = { kind = "pad", part = pads[1] }
            end
        end
        for _, npc in ipairs(Registry.getNPCs()) do
            local lbl = "[NPC] " .. npc.name
            table.insert(opts, lbl)
            tpLookup[lbl] = { kind = "npc", npc = npc }
        end
        pcall(function()
            local snap = Registry.getLiveEventsSnapshot()
            for _, n in ipairs(type(snap) == "table" and snap.npcs or {}) do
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
                    local okU, resU = pcall(Registry.canUseTrainingArea, area)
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
            hub:notify("Quick Travel", "No usable " .. statKey .. " area found", 2, "alert-triangle")
            return
        end
        local cf, useSky = Registry.computeSafeStandCFrame(bestArea.part, statKey)
        local okTp = cf and Movement.tpTo(cf, { skyPlatform = useSky }) ~= false
        hub:notify("Quick Travel", okTp and ("Warped to Top " .. statKey) or ("Failed Top " .. statKey), 2, okTp and "compass" or "alert-triangle")
    end

    hub:addSectionHeader(box, "QUICK TRAVEL")
    ctx.survTravelGrid = hub:addPresetGrid(box, {
        { id = "safezone", label = "SafeZone", accent = "active", onClick = function()
            local okTp = Movement.tpToSafeZone() ~= false
            hub:notify("Quick Travel", okTp and "Warped to SafeZone" or "SafeZone warp failed", 2, okTp and "compass" or "alert-triangle")
        end },
        { id = "sky_perch", label = "Sky Perch", accent = "info", onClick = function()
            local okTp = Movement.tpToSkyPerch() ~= false
            hub:notify("Quick Travel", okTp and "Warped to Sky Perch" or "Sky Perch warp failed", 2, okTp and "compass" or "alert-triangle")
        end },
        { id = "outside_sz", label = "Outside SZ", accent = "gold", onClick = function()
            local okTp = Movement.tpToOutsideSafeZone() ~= false
            hub:notify("Quick Travel", okTp and "Warped Outside SafeZone" or "Outside SZ warp failed", 2, okTp and "compass" or "alert-triangle")
        end },
        { id = "top_fs", label = "Top FS", accent = "danger", onClick = function()
            warpBestTrainingArea("FS")
        end },
        { id = "top_bt", label = "Top BT", accent = "gold", onClick = function()
            warpBestTrainingArea("BT")
        end },
        { id = "top_pp", label = "Top PP", accent = "blitz", onClick = function()
            warpBestTrainingArea("PP")
        end },
    }, { columns = 3 })

    local tpOpts = buildTpOptions()
    local selectedTp = tpOpts[1]
    local tpDd = box:AddDropdown("quick_tp_dd", {
        Values = tpOpts,
        Default = tpOpts[1],
        Text = "Destination",
        Callback = function(val)
            selectedTp = tostring(val)
        end,
    })
    if type(ctx.dynamicRefreshers) == "table" then
        table.insert(ctx.dynamicRefreshers, function()
            local fresh = buildTpOptions()
            local found = false
            for _, opt in ipairs(fresh) do
                if opt == selectedTp then
                    found = true
                    break
                end
            end
            if not found then
                selectedTp = fresh[1]
            end
            local dd = tpDd or (ctx.hub and ctx.hub.Options and ctx.hub.Options.quick_tp_dd)
            if dd and type(dd.SetValues) == "function" then
                pcall(dd.SetValues, dd, fresh)
                pcall(dd.SetValue, dd, selectedTp)
            end
        end)
    end
    box:AddButton({
        Text = "Teleport Now",
        Func = function()
            local okTp = false
            if selectedTp == "SafeZone" then
                okTp = Movement.tpToSafeZone() ~= false
            elseif selectedTp == "Sky Perch (In-Bounds)" then
                okTp = Movement.tpToSkyPerch() ~= false
            elseif selectedTp == "Outside SafeZone" then
                okTp = Movement.tpToOutsideSafeZone() ~= false
            else
                local entry = tpLookup[selectedTp]
                if entry and entry.kind == "train" then
                    local cf, useSky = Registry.computeSafeStandCFrame(entry.area.part, entry.stat)
                    if cf then
                        okTp = Movement.tpTo(cf, { skyPlatform = useSky }) ~= false
                    end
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
            hub:notify("Travel", okTp and ("Teleported to " .. selectedTp) or ("Failed to teleport to " .. selectedTp), 2, okTp and "compass" or "alert-triangle")
        end,
    })
end

-- --- Defense Deck Helpers ---
local function updateSurvivalChips(ctx)
    if not ctx or not ctx.survStatusChips or type(ctx.survStatusChips.setChips) ~= "function" then
        return
    end
    local hub = ctx.hub
    local function makeChip(label, key, onCol)
        local isOn = Config.get(key) == true
        return {
            label = label,
            value = isOn and "ON" or "OFF",
            color = isOn and (onCol or "active") or "muted",
            onTap = function()
                local nextVal = not (Config.get(key) == true)
                Config.set(key, nextVal)
                local tog = hub and hub.Toggles and hub.Toggles[key]
                if tog and type(tog.SetValue) == "function" then
                    pcall(tog.SetValue, tog, nextVal)
                end
                if hub and type(hub.notify) == "function" then
                    hub:notify("Survival", label .. ": " .. (nextVal and "ON" or "OFF"), 2, "shield")
                end
            end,
        }
    end
    pcall(ctx.survStatusChips.setChips, ctx.survStatusChips, {
        makeChip("INVIS", "surv_auto_invis", "active"),
        makeChip("AURA", "surv_auto_conceal_aura", "active"),
        makeChip("UI-DODGE", "surv_ui_dodge", "blitz"),
        makeChip("PROX-TR", "surv_prox_train_enabled", "gold"),
        makeChip("PROX-FM", "surv_prox_farm_enabled", "gold"),
        makeChip("ADMIN", "surv_admin_guard", "danger"),
    })
end

local function buildDefenseDeck(ctx, tab)
    local hub = ctx.hub
    local deckBox = hub:addLeftGroupbox(tab, "Defense Telemetry Deck", "shield")
    ctx.survKpiGrid = hub:addKpiGrid(deckBox, {})
    local okKpi, cells = pcall(Telemetry.getSurvivalKpiCells)
    if okKpi and type(cells) == "table" then
        pcall(ctx.survKpiGrid.setCells, ctx.survKpiGrid, cells)
    end
    ctx.survStatusChips = hub:addStatusChips(deckBox, { maxChips = 6, columns = 3, chipHeight = 24 })
    updateSurvivalChips(ctx)
end

-- --- Public API ---
function TabSurvival.build(ctx)
    local hub = ctx.hub
    local tab = hub:addTab("Survival", "shield-alert")
    ctx.survivalTab = tab

    Theme.safeSection(hub, Watcher, "Survival/DefenseDeck", function()
        buildDefenseDeck(ctx, tab)
    end)

    local leftTabbox = hub:addLeftTabbox(tab, "Protection")
    local stealthBox = (leftTabbox and leftTabbox:AddTab("Stealth")) or hub:addLeftGroupbox(tab, "Stealth", "shield")
    local evadeBox = (leftTabbox and leftTabbox:AddTab("Evade")) or hub:addLeftGroupbox(tab, "Evade", "zap")
    local proxBox = (leftTabbox and leftTabbox:AddTab("Prox")) or hub:addLeftGroupbox(tab, "Prox", "radar")

    Theme.safeSection(hub, Watcher, "Survival/Stealth", function()
        buildStealthBootSubTab(ctx, stealthBox)
    end)
    Theme.safeSection(hub, Watcher, "Survival/Evade", function()
        buildEvadeCounterSubTab(ctx, evadeBox)
    end)
    Theme.safeSection(hub, Watcher, "Survival/Prox", function()
        buildProximitySubTab(ctx, proxBox)
    end)

    local hopBox = hub:addLeftGroupbox(tab, "Server Hop & Crowd Guard", "server")
    Theme.safeSection(hub, Watcher, "Survival/ServerHop", function()
        buildServerHopBox(ctx, hopBox)
    end)

    local rightTabbox = hub:addRightTabbox(tab, "Intel & Travel")
    local radarBox = (rightTabbox and rightTabbox:AddTab("Radar")) or hub:addRightGroupbox(tab, "Radar", "radar")
    local klBox = (rightTabbox and rightTabbox:AddTab("KillLog")) or hub:addRightGroupbox(tab, "KillLog", "shield")
    local tpBox = (rightTabbox and rightTabbox:AddTab("Travel")) or hub:addRightGroupbox(tab, "Travel", "map")

    Theme.safeSection(hub, Watcher, "Survival/Radar", function()
        buildPlayerRadarSubTab(ctx, radarBox)
    end)
    Theme.safeSection(hub, Watcher, "Survival/KillLog", function()
        buildKillLogSquadSubTab(ctx, klBox)
    end)
    Theme.safeSection(hub, Watcher, "Survival/Travel", function()
        buildQuickTravelSubTab(ctx, tpBox)
    end)
end

function TabSurvival.refresh(ctx, now, lastRefreshAt)
    if (now - (lastRefreshAt["survTier2"] or 0)) >= 2.0 then
        lastRefreshAt["survTier2"] = now
        if ctx.survKpiGrid and type(ctx.survKpiGrid.setCells) == "function" then
            local okKpi, cells = pcall(Telemetry.getSurvivalKpiCells)
            if okKpi and type(cells) == "table" then
                pcall(ctx.survKpiGrid.setCells, ctx.survKpiGrid, cells)
            end
        end
        updateSurvivalChips(ctx)
        if ctx.survDefeatTable and type(ctx.survDefeatTable.setRows) == "function" then
            local okDef, defRows = pcall(Telemetry.getRecentDefeatRows, 4)
            if okDef and type(defRows) == "table" then
                pcall(ctx.survDefeatTable.setRows, ctx.survDefeatTable, defRows)
            end
        end
        if ctx.selectedRadarPlayer and not ctx.selectedRadarPlayer.Parent and type(ctx.refreshRadarPlayers) == "function" then
            pcall(ctx.refreshRadarPlayers, false, false)
        elseif ctx.radarHeroCard
            and (not ctx.hub or type(ctx.hub.getActiveTabName) ~= "function" or ctx.hub:getActiveTabName() == "Survival")
            and (not ctx.radarHeroCard.card or ctx.radarHeroCard.card.Visible ~= false)
        then
            updateRadarCard(ctx)
            updateThreatList(ctx)
        end
        if ctx.killLogTargetLabel and Theme.isLabelVisible(ctx.killLogTargetLabel) then
            ctx.setLabelIfChanged("killLogTarget", ctx.killLogTargetLabel, formatKillLogTargetBanner(ctx))
        end
        if ctx.killLogLabel and Theme.isLabelVisible(ctx.killLogLabel) then
            local ok, txt = pcall(KillLogService.getSummaryText)
            if ok and type(txt) == "string" then
                ctx.setLabelIfChanged("killlog", ctx.killLogLabel, txt)
            end
        end
        if ctx.deltaKeyLabel and Theme.isLabelVisible(ctx.deltaKeyLabel) then
            local okDk, dkTxt = pcall(formatDeltaKeySummary)
            if okDk and type(dkTxt) == "string" then
                ctx.setLabelIfChanged("deltaKey", ctx.deltaKeyLabel, dkTxt)
            end
        end
    end

    if (now - (lastRefreshAt["survTier3"] or 0)) >= 4.0 then
        lastRefreshAt["survTier3"] = now
        if ctx.lastHopLabel and Theme.isLabelVisible(ctx.lastHopLabel) then
            local ok, txt = pcall(Theme.getLastHopSummary)
            if ok and type(txt) == "string" then
                ctx.setLabelIfChanged("lastHop", ctx.lastHopLabel, txt)
            end
        end
    end
end

return TabSurvival
