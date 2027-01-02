-- --- Modules ---
local Config = require("config")
local Registry = require("registry")
local State = require("state")
local Watcher = require("watcher")
local CombatService = require("services/combat_service")
local QuestService = require("services/quest_service")
local RepService = require("services/rep_service")
local Theme = require("ui/theme")
local Telemetry = require("ui/telemetry")

-- --- Module ---
local TabCombat = {}

-- --- Helpers ---
local function buildHuntTargetOpts()
    local opts = { "Auto Lowest" }
    local zList = Registry.getMonsterZones()
    if #zList > 0 then
        for _, z in ipairs(zList) do
            table.insert(opts, string.format("Zone %d: %s", z.id, tostring(z.monsterName or z.name)))
        end
    else
        for i = 1, 10 do
            table.insert(opts, "Zone " .. tostring(i))
        end
    end
    return opts
end

local function buildMobBlitzSubTab(ctx, box)
    local hub = ctx.hub
    hub:addSectionHeader(box, "TARGETING")
    Theme.addToggle(box, "cb_enabled", "Enable Auto-Mob Farm", "Target monster zones and rotate unlocked skills")
    local zModeDd = box:AddDropdown("cb_zone_mode", {
        Values = { "Auto Best Safe", "Shard Blitz (All Safe)", "Manual" },
        Default = Config.get("cb_zone_mode"),
        Text = "Monster Zone Mode",
        Callback = function(val)
            Config.set("cb_zone_mode", tostring(val))
        end,
    })

    local function buildManualZoneOpts()
        local list = {}
        for _, z in ipairs(Registry.getMonsterZones()) do
            table.insert(list, z.label)
        end
        if #list == 0 then
            table.insert(list, "Zone 1")
        end
        return list
    end
    local zoneOpts = buildManualZoneOpts()
    ctx.combatZoneOpts = zoneOpts
    local manualZoneDep = hub:addDependencyBox(box)
    local manualZoneDd = manualZoneDep:AddDropdown("cb_manual_zone_dd", {
        Values = zoneOpts,
        Default = Theme.findOptionByPattern(zoneOpts, Config.get("cb_manual_zone"), "Zone (%d+)"),
        Text = "Manual Monster Zone",
        Callback = function(val)
            if ctx.suppressDynamicCallback then
                return
            end
            local id = tonumber(string.match(tostring(val), "Zone (%d+)")) or 1
            Config.set("cb_manual_zone", id)
        end,
    })
    Theme.bindDependency(hub, manualZoneDep, { { zModeDd or "cb_zone_mode", "Manual" } })
    if type(ctx.dynamicRefreshers) == "table" then
        table.insert(ctx.dynamicRefreshers, function()
            local fresh = buildManualZoneOpts()
            ctx.combatZoneOpts = fresh
            local dd = manualZoneDd or (ctx.hub and ctx.hub.Options and ctx.hub.Options.cb_manual_zone_dd)
            if dd and type(dd.SetValues) == "function" then
                pcall(dd.SetValues, dd, fresh)
                pcall(dd.SetValue, dd, Theme.findOptionByPattern(fresh, Config.get("cb_manual_zone"), "Zone (%d+)"))
            end
        end)
    end

    local sweepMaxZone = math.max(10, #Registry.getMonsterZones() + 5)
    local sweepExpertDep = hub:addDependencyBox(box)
    Theme.addSlider(sweepExpertDep, "cb_sweep_min_zone", "Min Zone ID (1=All)", 1, sweepMaxZone, 0, "", nil, "Lowest zone ID to sweep or blitz down to (1 = all safe zones)")
    Theme.bindDependency(hub, sweepExpertDep, { { "ui_expert_mode", true } })

    local blitzDep = hub:addDependencyBox(box)
    Theme.addToggle(blitzDep, "cb_blitz_adaptive_yield", "Adaptive Yield Priority", "Rank Shard Blitz zones by live EWMA Shards/hr after an initial baseline pass")
    Theme.addToggle(blitzDep, "cb_blitz_prune_low_yield", "Prune Low-Yield Zones", "35% Relative Yield Floor + Marginal-Yield Optimizer (>2% net cycle shards/s gain)")
    Theme.bindDependency(hub, blitzDep, { { zModeDd or "cb_zone_mode", "Shard Blitz (All Safe)" } })

    local blitzExpertDep = hub:addDependencyBox(box)
    Theme.addToggle(blitzExpertDep, "cb_blitz_autofill_lower", "Blitz Auto-Fill Lower Zones", "Farm lower safe zones when all primary Shard Blitz zones are on respawn cooldown")
    Theme.addToggle(blitzExpertDep, "cb_blitz_dual_perch", "Dual-Zone Sniper Perch", "Anchor on higher-yield primary zone or midpoint perch to snipe paired zones <= 260 studs without warping")
    Theme.addToggle(blitzExpertDep, "cb_blitz_sniper_weave", "Weave Sniper Zones in Blitz (Risky)", "Opt-in: weave unsafe Glass-Cannon Sniper zones (Zone 10 Overlord) into Shard Blitz (OFF = 100% Safe Zones only)")
    Theme.addToggle(blitzExpertDep, "cb_blitz_idle_bt_dip", "Blitz Idle BT+FS Dip", "Opt-in: dip into best 0-damage BT area during long Shard Blitz idle gaps (OFF by default for max Shards/hr and minimal map warping)")
    Theme.bindDependency(hub, blitzExpertDep, { { zModeDd or "cb_zone_mode", "Shard Blitz (All Safe)" }, { "ui_expert_mode", true } })

    local autoSafeDep = hub:addDependencyBox(box)
    Theme.addToggle(autoSafeDep, "cb_multi_zone_sweep", "Multi-Zone Sweep", "Sweep lower safe zones when primary zone is empty and snap back on respawn")
    Theme.bindDependency(hub, autoSafeDep, { { zModeDd or "cb_zone_mode", "Auto Best Safe" } })

    hub:addSectionHeader(box, "PRIORITY & FLOW")
    Theme.addToggle(box, "cb_quest_override", "Quest Mob Override", "Auto-target Sath quest mob zone when quest needs mob eliminations")
    Theme.addToggle(box, "cb_prioritize_mob_over_train", "Prioritize Mob Farm Over Train", "When both Auto-Train and Mob Farm are ON, farm mobs first and fall back to training during respawn or HP retreat")
    Theme.addToggle(box, "cb_train_during_respawn", "Train While Respawning", "Run Auto-Train while waiting for zone mobs to respawn")
end

local function buildHuntIndexSubTab(ctx, box)
    local hub = ctx.hub
    local initSets = Registry.getHuntIndexStatus()
    local totalSets = type(initSets) == "table" and #initSets or 0
    ctx.huntIndexBar = hub:addProgressBar(box, {
        label = "Hunt Index Sets",
        valueText = string.format("0/%d Sets", totalSets),
        progress = 0,
        state = "gold",
    })
    local okIdx, idxInitText = pcall(CombatService.getHuntIndexTelemetryText)
    if hub and type(hub.ensureIdentity) == "function" then
        hub:ensureIdentity()
    end
    ctx.huntIndexLabel = Theme.enableRichText(box:AddLabel({
        Text = (okIdx and type(idxInitText) == "string") and idxInitText or "<b>Hunt Index:</b> Ready",
        DoesWrap = true,
    }))
    Theme.addToggle(box, "cb_hunt_index_enabled", "Enable Auto Hunt Index", "Farm Hunt Index sets until 5/5, auto-claim reward, and advance")
    Theme.addToggle(box, "cb_hunt_index_safe_only", "Safe Zones Only (No Sniper)", "Keep Hunt Index strictly in 100% safe tankable zones (never use Glass-Cannon Sniper)")
    Theme.addToggle(box, "cb_auto_finish_safe_index", "Auto-Finish Safe Incomplete Sets", "Opt-in: pause Training automatically once an incomplete set zone (e.g. Zone 10) becomes 100% safe, farm missing pieces, claim bonus, then resume Training")

    local targetOpts = buildHuntTargetOpts()
    ctx.huntIndexTargetOpts = targetOpts
    local savedTarget = tostring(Config.get("cb_hunt_index_target") or "Auto Lowest")
    local savedZoneId = tonumber(string.match(savedTarget, "Zone (%d+)"))
    box:AddDropdown("cb_hunt_index_target", {
        Values = targetOpts,
        Default = Theme.findOptionByPattern(targetOpts, savedZoneId, "Zone (%d+)"),
        Text = "Target Hunt Index",
        Callback = function(val)
            if ctx.suppressDynamicCallback then
                return
            end
            local id = tonumber(string.match(tostring(val), "Zone (%d+)"))
            Config.set("cb_hunt_index_target", id and ("Zone " .. tostring(id)) or "Auto Lowest")
        end,
    })
    if type(ctx.dynamicRefreshers) == "table" then
        table.insert(ctx.dynamicRefreshers, function()
            local fresh = buildHuntTargetOpts()
            ctx.huntIndexTargetOpts = fresh
            local dd = ctx.hub and ctx.hub.Options and ctx.hub.Options.cb_hunt_index_target
            if dd and type(dd.SetValues) == "function" then
                pcall(dd.SetValues, dd, fresh)
                local saved = tostring(Config.get("cb_hunt_index_target") or "Auto Lowest")
                local zid = tonumber(string.match(saved, "Zone (%d+)"))
                local matched = zid and Theme.findOptionByPattern(fresh, zid, "Zone (%d+)") or "Auto Lowest"
                pcall(dd.SetValue, dd, matched)
            end
        end)
    end
    box:AddDropdown("cb_hunt_index_after", {
        Values = { "Continue Next Index", "Switch to Training", "Stop" },
        Default = Config.get("cb_hunt_index_after"),
        Text = "After Set Complete",
        Callback = function(val)
            Config.set("cb_hunt_index_after", tostring(val))
        end,
    })
    box:AddButton({
        Text = "Start Hunt Index Now",
        Func = function()
            Config.set("cb_hunt_index_enabled", true)
            local tog = hub.Toggles and hub.Toggles.cb_hunt_index_enabled
            if tog and type(tog.SetValue) == "function" then
                pcall(tog.SetValue, tog, true)
            end
            local claimed = QuestService.claimIndexSetsNow()
            local msg = claimed > 0
                and ("Claimed " .. tostring(claimed) .. " set(s) and started Hunt Index")
                or "Auto Hunt Index started"
            hub:notify("Hunt Index", msg, 3, "trophy")
        end,
    })
end

local function buildPvpRepSubTab(ctx, box)
    local hub = ctx.hub
    local okRep, repVal = pcall(RepService.getTelemetryText)
    if hub and type(hub.ensureIdentity) == "function" then
        hub:ensureIdentity()
    end
    local repInitText = (okRep and type(repVal) == "string" and #repVal > 0) and repVal or "Rep: Loading..."
    ctx.repLabel = box:AddLabel({
        Text = repInitText,
        DoesWrap = true,
    })
    hub:addPairedButtons(box, {
        Text = "Hero Hunter",
        Tooltip = "1-click: hunt Villains (+Rep), disable prox/crowd hop, hop High-Pop when empty",
        Func = function()
            local okAb, ab = pcall(require, "services/auto_best")
            if okAb and ab then
                local res = ab.apply(hub, ctx, "hero_hunter")
                hub:notify("Hero Hunter", tostring(res.summary or "Active"), 3, "crosshair")
            end
        end,
    }, {
        Text = "PvP Rampage",
        Risky = true,
        Tooltip = "1-click: hunt ALL players (safe anti-reflect), disable prox/crowd hop, hop High-Pop when empty",
        Func = function()
            local okAb, ab = pcall(require, "services/auto_best")
            if okAb and ab then
                local res = ab.apply(hub, ctx, "pvp_rampage")
                hub:notify("PvP Rampage", tostring(res.summary or "Active"), 3, "crosshair")
            end
        end,
    })
    Theme.addToggle(box, "rep_enabled", "Enable Auto Rep Farm", "Hunt Villain or Hero players automatically with safety checks")
    box:AddDropdown("rep_side", {
        Values = { "Villain Farm", "Hero Farm", "All Players (Rampage)" },
        Default = Config.get("rep_side"),
        Text = "Reputation Side",
        Tooltip = "Villain Farm hunts Innocents/Heroes; Hero Farm hunts Villains with DmgVillains only; All Players (Rampage) hunts everyone",
        Callback = function(val)
            Config.set("rep_side", tostring(val))
        end,
    })
    Theme.addToggle(box, "rep_include_innocent", "Include Innocents", "Allow hunting Innocent players when in Villain Farm mode")
    Theme.addToggle(box, "rep_skip_friends", "Skip Friends", "Never attack players on your Roblox friends list")
    Theme.addToggle(box, "rep_skip_allies", "Skip Ally Squads", "Never attack Ally Squad members (Update 1.24)")
    Theme.addToggle(box, "rep_prioritize_revenge", "Prioritize Revenge", "Prefer KillLog Revenge / Squad Revenge targets first")
    Theme.addToggle(box, "surv_nemesis_guard", "Nemesis 0ms APEX Guard", "Instant server hop if a dangerous past killer from KillLog enters the server")
    Theme.addToggle(box, "surv_nemesis_auto_bounty", "Nemesis Auto-Bounty (Opt-In)", "Opportunistically hunt weaker past killers from KillLog (disabled during DEFCON 1; respects Good Rep guard)")

    local safeTog = Theme.addToggle(box, "rep_safe_only", "Anti-Reflect Safe Only", "Only engage players whose MaxHealth is safely below your FS/PP")
    local safeDep = hub:addDependencyBox(box)
    Theme.addSlider(safeDep, "rep_fs_safety_mult", "FS Safety Multiplier", 1.0, 5.0, 1, "x")
    Theme.bindDependency(hub, safeDep, { { safeTog or "rep_safe_only", true } })

    box:AddDropdown("rep_position_mode", {
        Values = { "Natural Sniper", "Stick Behind", "Hover Above" },
        Default = Config.get("rep_position_mode"),
        Text = "PvP Positioning Mode",
        Callback = function(val)
            Config.set("rep_position_mode", tostring(val))
        end,
    })
    Theme.addToggle(box, "rep_train_when_empty", "Train When No Targets", "Yield cleanly to Combat/Training when no valid PvP targets exist")
    local hopTog = Theme.addToggle(box, "rep_hop_when_empty", "Auto-Hop When Empty", "Server hop if no valid PvP targets appear before cooldown")
    local hopDep = hub:addDependencyBox(box)
    Theme.addSlider(hopDep, "rep_hop_cooldown", "Empty-Server Hop Delay", 3, 180, 0, "s")
    Theme.addSlider(hopDep, "rep_early_hop_sec", "Early Hop (0 Targets)", 2, 20, 0, "s")
    Theme.addSlider(hopDep, "rep_safezone_ambush_sec", "SafeZone Ambush Wait", 4, 30, 0, "s")
    Theme.bindDependency(hub, hopDep, { { hopTog or "rep_hop_when_empty", true } })
    Theme.addSlider(box, "rep_hero_target_tier", "Hero Target Tier (1-22)", 1, 22, 0, "")
    Theme.addToggle(box, "rep_hero_opportunist", "Hero Rep Opportunist (+5%/tier)", "Opportunistically hunt safe villains for Hero Rep token bonus")
    Theme.addToggle(box, "rep_hero_opp_wait_alive_rank", "Hold Hero Opp During Rank AliveTime", "Keep Hero Opp in STANDBY_RANK while TP is met and waiting on AliveTime for next Rank")
    hub:addSectionHeader(box, "APEX HERO ENGINE (v10.1)")
    Theme.addToggle(box, "rep_idle_dumbbell", "Idle Dumbbell Lift While Scanning/Ambush", "Lift your best Dumbbell safely while scanning or waiting on SafeZone ambush")
    Theme.addToggle(box, "rep_auto_pivot_on_target", "Auto-Pivot to Best AFK at Target Tier", "Automatically switch back to Best AFK once target Hero Rep Tier is reached")
    Theme.addToggle(box, "rep_oneshot_only", "One-Shot Only (Zero-Risk)", "Only engage guaranteed one-shot PvP targets and skip burst probes")
    Theme.addToggle(box, "rep_yield_to_periodic_quests", "Yield Hero Farm to Daily & Weekly Quests", "Temporarily detour Hero Farm to complete actionable Daily and Weekly quests")
    Theme.addToggle(box, "rep_predator_shield", "APEX Chaser Predator Shield (450m/700m)", "Evade to SafeZone and hop if a deadly APEX chaser approaches within 450m/700m")
    Theme.addToggle(box, "rep_safezone_staging", "SafeZone Staging When APEX In Server", "Stage inside SafeZone while monitoring villains when a deadly APEX player is present")
    hub:addSectionHeader(box, "PHANTOM ASSASSIN (v9.2)")
    Theme.addToggle(box, "rep_ghost_escape", "Ghost Escape After Kill / Abort", "Instantly warp to a randomized safe decoy point and re-cloak after 1-shot kills or tank aborts")
    local apexVetoTog = Theme.addToggle(box, "rep_apex_bystander_veto", "APEX Bystander Veto", "Skip PvP targets when a dangerous APEX player is within bystander radius")
    local apexDep = hub:addDependencyBox(box)
    Theme.addSlider(apexDep, "rep_bystander_radius", "Bystander Veto Radius", 150, 600, 0, " studs")
    Theme.bindDependency(hub, apexDep, { { apexVetoTog or "rep_apex_bystander_veto", true } })
    Theme.addSlider(box, "rep_oneshot_mult", "1-Shot FS Multiplier", 2.0, 10.0, 1, "x")
    Theme.addSlider(box, "rep_abort_hp_pct", "PvP Abort HP Threshold", 20, 80, 0, "%")
    local pvpExpertDep = hub:addDependencyBox(box)
    Theme.addSlider(pvpExpertDep, "rep_burst_probe_sec", "Burst Probe Timeout", 0.4, 2.5, 1, "s")
    Theme.addSlider(pvpExpertDep, "rep_burst_stall_sec", "Burst Stall Timeout", 0.8, 4.5, 1, "s")
    Theme.addSlider(pvpExpertDep, "rep_burst_ttk_sec", "Burst Max TTK Cap", 1.5, 8.0, 1, "s")
    Theme.bindDependency(hub, pvpExpertDep, { { "ui_expert_mode", true } })
end

local function buildStanceSkillsSubTab(ctx, box)
    local hub = ctx.hub
    hub:addSectionHeader(box, "STANCE")
    box:AddDropdown("cb_position_mode", {
        Values = { "Auto Smart (Hover / FS Orbit)", "Hover Above", "FS Orbit (Close)", "Bullet Kite (Far)", "Melee Dip" },
        Default = Config.get("cb_position_mode"),
        Text = "Positioning Mode",
        Callback = function(val)
            Config.set("cb_position_mode", tostring(val))
        end,
    })
    local hoverExpertDep = hub:addDependencyBox(box)
    Theme.addSlider(hoverExpertDep, "cb_hover_height", "Hover Height", 18, 48, 0, " studs", nil, "Used by Hover Above and Auto Smart when hovering")
    Theme.bindDependency(hub, hoverExpertDep, { { "ui_expert_mode", true } })
    hub:addSectionHeader(box, "SKILL ROTATION")
    local skillModeDd = box:AddDropdown("cb_skill_mode", {
        Values = { "Auto Smart", "Manual" },
        Default = Config.get("cb_skill_mode"),
        Text = "Skill Rotation Mode",
        Callback = function(val)
            Config.set("cb_skill_mode", tostring(val))
        end,
    })
    local manualSkillDep = hub:addDependencyBox(box)
    manualSkillDep:AddDropdown("cb_manual_skills", {
        Values = { "SwordRain", "SlamHammer", "DragonBreath", "QuickSlash", "PoisonBubble", "SpecialSkills", "Hellfire", "SoulAttack", "SpherePunch", "BulletPunch", "Punch" },
        Default = Theme.multiMapToArray(Config.get("cb_manual_skills")),
        Multi = true,
        Text = "Manual Skills",
        Callback = function(val)
            Config.set("cb_manual_skills", Theme.cleanMultiMap(val))
        end,
    })
    Theme.bindDependency(hub, manualSkillDep, { { skillModeDd or "cb_skill_mode", "Manual" } })

    Theme.addToggle(box, "cb_use_killing_intent", "Auto Killing Intent (PvE)", "Disables Invisibility while active; defeats monsters within 30 studs when PP > 1,000x zone PP (auto-suppresses when a Stealth visual witness is within radius)")
    Theme.addToggle(box, "cb_ki_passive_blitz", "Passive KI During Blitz", "Keep Killing Intent pulsing passively during safe Shard Blitz passes")
    Theme.addToggle(box, "cb_auto_max_skill_lvl", "Auto Max Skill LVL", "Automatically level up BulletPunch (10), SpherePunch (21), and SoulAttack (20) to max unlocked tier if you own Skill LVL Selector pass")
    Theme.addToggle(box, "cb_hold_dumbbell", "Hold Dumbbell While Farming", "Equip your best Dumbbell (FS) while casting AoE skills on mobs, and lift at Dumbbell Fallback Spot during respawns or HP retreat")
    local skillExpertDep = hub:addDependencyBox(box)
    Theme.addToggle(skillExpertDep, "cb_use_punch_fallback", "Punch Dip-In Fallback", "Dip in to punch if ranged skills are locked or on cooldown")
    Theme.addToggle(skillExpertDep, "cb_predictive_combat", "Predictive Combat (0.65s Soft-Dead)", "Parallel cooldown target splitting with 0.65s Soft-Dead Lock on guaranteed 1-shot casts")
    Theme.bindDependency(hub, skillExpertDep, { { "ui_expert_mode", true } })

    local modeLookup = {}
    local function buildSpecialModeOpts()
        local opts = {}
        modeLookup = {}
        local skills = Registry.getUnlockedSkills()
        local specialList = type(skills) == "table" and skills.SpecialSkills or {}
        if type(specialList) == "table" and #specialList > 0 then
            local sCfg = Registry.getSpecialSkillConfig()
            for _, skillId in ipairs(specialList) do
                local modes = nil
                if type(sCfg) == "table" and type(sCfg.GetModes) == "function" then
                    local okM, resM = pcall(sCfg.GetModes, skillId)
                    if okM and type(resM) == "table" then
                        modes = resM
                    end
                end
                if type(modes) == "table" then
                    for k, v in pairs(modes) do
                        local mName = (type(v) == "string" and #v > 0 and v) or (type(k) == "string" and v == true and k) or nil
                        if mName then
                            local opt = string.format("%s: %s", tostring(skillId), tostring(mName))
                            table.insert(opts, opt)
                            modeLookup[opt] = { skillId = tostring(skillId), mode = tostring(mName) }
                        end
                    end
                end
            end
            table.sort(opts)
        end
        return opts, specialList
    end

    local NO_SPECIAL_MODES_OPT = "(No Special Skills Unlocked)"
    local modeOpts = buildSpecialModeOpts()
    if #modeOpts == 0 then
        modeOpts = { NO_SPECIAL_MODES_OPT }
    end
    local modeDd = box:AddDropdown("special_skill_mode_dd", {
        Values = modeOpts,
        Default = modeOpts[1],
        Text = "Special Skill Mode",
        Callback = function(val)
            if ctx.suppressDynamicCallback then
                return
            end
            if tostring(val) == NO_SPECIAL_MODES_OPT then
                return
            end
            local item = modeLookup[tostring(val)]
            if item then
                State.fireRemote({ "Setting", item.skillId .. "Mode", item.mode })
            end
        end,
    })
    if type(ctx.dynamicRefreshers) == "table" then
        table.insert(ctx.dynamicRefreshers, function()
            local prevSup = ctx.suppressDynamicCallback
            ctx.suppressDynamicCallback = true
            pcall(function()
                local fresh = buildSpecialModeOpts()
                if #fresh == 0 then
                    fresh = { NO_SPECIAL_MODES_OPT }
                end
                local dd = modeDd or (ctx.hub and ctx.hub.Options and ctx.hub.Options.special_skill_mode_dd)
                if dd and type(dd.SetValues) == "function" then
                    pcall(dd.SetValues, dd, fresh)
                end
            end)
            ctx.suppressDynamicCallback = prevSup == true
        end)
    end

    hub:addSectionHeader(box, "LIVE COOLDOWNS")
    if type(hub.addSkillCdStrip) == "function" then
        ctx.skillCdStrip = hub:addSkillCdStrip(box, { maxSkills = 6 })
        local okCd, cdItems = pcall(CombatService.getSkillCooldownStrip)
        if okCd and type(cdItems) == "table" then
            pcall(ctx.skillCdStrip.setSkills, ctx.skillCdStrip, cdItems)
        end
    end

    local okStrat, stratInitText = pcall(CombatService.getStrategySummary)
    if hub and type(hub.ensureIdentity) == "function" then
        hub:ensureIdentity()
    end
    if type(box.AddDivider) == "function" then
        box:AddDivider()
    end
    ctx.combatStrategyLabel = Theme.enableRichText(box:AddLabel({
        Text = (okStrat and type(stratInitText) == "string") and stratInitText or "<b>Strategy:</b> Auto Smart",
        DoesWrap = true,
    }))
end

local function buildSafetySubTab(ctx, box)
    local hub = ctx.hub
    Theme.addToggle(box, "cb_mob_auto_dodge", "Mob Attack Auto-Dodge", "Auto Micro-Blink 0.35s to dodge mob punches, laser beams, projectiles, and skills")
    Theme.addToggle(box, "cb_protect_alive_time", "Protect Alive Time (Skip Fast-Kill Zones)", "Skip zones where mobs can kill you in <= 20 hits (Update 1.26 orange warning / Alive Time reset)")
    Theme.addToggle(box, "cb_glass_cannon_sniper", "Glass-Cannon Sniper (High-Risk)", "Opt-in: snipe tank-locked zones (e.g., Tier 10 Overlord) using long-range Special Skills + Invis + instant Sky Perch retreat")
    Theme.addToggle(box, "cb_avoid_unsafe_neighbor", "Avoid Unsafe Neighbor Aggro", "Dynamically prevents targeting or splashing stronger unsafe neighboring zones; adapts automatically as your stats grow")
    local stealthTog = Theme.addToggle(box, "cb_stealth_mode", "Stealth Combat (Ring 1: Anti-Report)", "Hides loud VFX (KillingIntent/Void Ball), prefers ground-level FS Orbit, and sidesteps visual witnesses without hopping")
    local stealthDep = hub:addDependencyBox(box)
    Theme.addToggle(stealthDep, "cb_stealth_witness_sidestep", "Sidestep Witnessed Zone", "Skip to another witness-free safe mob zone for 45s when any stranger enters Witness Radius (never hops)")
    Theme.bindDependency(hub, stealthDep, { { stealthTog or "cb_stealth_mode", true } })
    local stealthExpertDep = hub:addDependencyBox(box)
    Theme.addSlider(stealthExpertDep, "cb_stealth_witness_radius", "Witness Sidestep Radius", 200, 700, 0, " studs", nil, "Proactively sidestep to a witness-free safe zone when a stranger enters this radius")
    Theme.bindDependency(hub, stealthExpertDep, { { stealthTog or "cb_stealth_mode", true }, { "ui_expert_mode", true } })
    local hpRetreatTog = Theme.addToggle(box, "cb_hp_retreat_enabled", "Combat HP Retreat", "Retreat to Auto-Train or SafeZone when HP drops below threshold, then return when recovered")
    local hpRetreatDep = hub:addDependencyBox(box)
    hpRetreatDep:AddDropdown("cb_hp_retreat_mode", {
        Values = { "Safe Train (No-Dmg)", "Sky Perch (In-Bounds)" },
        Default = Config.get("cb_hp_retreat_mode") or "Safe Train (No-Dmg)",
        Text = "While Regenerating HP",
        Tooltip = "Safe Train (No-Dmg) trains at zero-damage spots while regenerating HP (with <=15% emergency SafeZone override) and returns automatically at Return HP Threshold",
        Callback = function(val)
            Config.set("cb_hp_retreat_mode", tostring(val))
        end,
    })
    Theme.addSlider(hpRetreatDep, "cb_hp_retreat_pct", "Retreat HP Threshold", 5, 70, 0, "%")
    Theme.addSlider(hpRetreatDep, "cb_hp_return_pct", "Return HP Threshold", 50, 100, 0, "%")
    Theme.bindDependency(hub, hpRetreatDep, { { hpRetreatTog or "cb_hp_retreat_enabled", true } })
end

-- --- Tactical Deck Helpers ---
local function updateCombatHero(ctx)
    if not ctx or not ctx.combatHeroCard then
        return
    end
    local mode = tostring(Config.get("cb_zone_mode") or "Auto Best Safe")
    local title = "Combat Standby"
    local tag, stState, accent = "IDLE", "idle", "muted"
    if State.isDumbbellMobSync == true then
        title, tag, stState, accent = "Dumbbell + Blitz", "SYNC", "blitz", "blitz"
    elseif Config.get("cb_hunt_index_enabled") == true then
        title, tag, stState, accent = "Hunt Index Pilot", "INDEX", "gold", "gold"
    elseif Config.get("cb_enabled") == true then
        if string.find(mode, "Blitz", 1, true) then
            title, tag, stState, accent = "Shard Blitz", "BLITZ", "blitz", "blitz"
        else
            title, tag, stState, accent = "Auto Mob Farm", "ACTIVE", "active", "active"
        end
    end
    local gains = State.getSessionGains() or {}
    local elapsed = math.max(1, tonumber(gains.elapsedSec) or 1)
    local killHr = ((tonumber(gains.Kills) or 0) / elapsed) * 3600
    local shardSec = tonumber(State.getRollingRatePerSec("Shards")) or 0
    local shardHr = (Theme.isFiniteNum(shardSec) and shardSec > 0) and (shardSec * 3600) or 0
    local rawHp = tonumber(State.getHpPercent())
    local hpPct = Theme.isFiniteNum(rawHp) and math.clamp(math.floor(rawHp + 0.5), 0, 100) or 100
    local hpCol = hpPct >= 60 and Theme.GREEN or (hpPct >= 30 and Theme.GOLD or Theme.RED)
    local shortZone = Telemetry.shortenZoneLabel(State.currentZone)
    local metrics = string.format(
        "Zone: %s | Stance: %s\n%s K/hr | +%s Shd/hr | <font color=\"%s\">HP %d%%</font>",
        Theme.escapeRichText(shortZone),
        Theme.escapeRichText(tostring(Config.get("cb_position_mode") or "Auto Smart")),
        State.formatNumber(killHr),
        State.formatNumber(shardHr),
        hpCol,
        hpPct
    )
    pcall(function()
        ctx.combatHeroCard:setTitle(title)
        ctx.combatHeroCard:setStatus(tag, stState)
        ctx.combatHeroCard:setAccent(accent)
        ctx.combatHeroCard:setMetrics(metrics)
    end)
end

local function updateCombatChips(ctx)
    if not ctx or not ctx.combatStatusChips or type(ctx.combatStatusChips.setChips) ~= "function" then
        return
    end
    local hub = ctx.hub
    local function makeChip(label, key, onCol, extraKey)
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
                if extraKey then
                    local extTog = hub and hub.Toggles and hub.Toggles[extraKey]
                    if extTog and type(extTog.SetValue) == "function" then
                        pcall(extTog.SetValue, extTog, nextVal)
                    end
                end
                if hub and type(hub.notify) == "function" then
                    hub:notify("Combat", label .. ": " .. (nextVal and "ON" or "OFF"), 2, "swords")
                end
            end,
        }
    end
    pcall(ctx.combatStatusChips.setChips, ctx.combatStatusChips, {
        makeChip("MOB", "cb_enabled", "blitz", "dash_cb_enabled"),
        makeChip("INDEX", "cb_hunt_index_enabled", "gold"),
        makeChip("STEALTH", "cb_stealth_mode", "active"),
        makeChip("DODGE", "cb_mob_auto_dodge", "active"),
        makeChip("DUMBBELL", "cb_hold_dumbbell", "info"),
        makeChip("KI", "cb_use_killing_intent", "danger"),
    })
end

local function updateCombatRadarTable(ctx)
    if not ctx or not ctx.combatDashTable or type(ctx.combatDashTable.setRows) ~= "function" then
        return
    end
    local activeId = (ctx.combatDashTabs and type(ctx.combatDashTabs.getActive) == "function" and ctx.combatDashTabs:getActive())
        or ctx.combatDashTabId
        or "YIELD"
    local ok, rows
    if activeId == "ZONES" then
        ok, rows = pcall(Telemetry.getZoneSafetyRows, 6)
    else
        ok, rows = pcall(Telemetry.getBlitzYieldRows, 6)
    end
    if ok and type(rows) == "table" then
        pcall(ctx.combatDashTable.setRows, ctx.combatDashTable, rows)
    end
end

local function buildCombatDecks(ctx, tab)
    local hub = ctx.hub
    local deckLeft = hub:addLeftGroupbox(tab, "Combat Tactical Deck", "swords")
    ctx.combatHeroCard = hub:addHeroCard(deckLeft, {
        title = "Combat Standby",
        statusTag = "IDLE",
        statusState = "idle",
        accent = "muted",
        metrics = "Zone: None | 0 K/hr",
    })
    ctx.combatKpiGrid = hub:addKpiGrid(deckLeft, {})
    local okKpi, cells = pcall(Telemetry.getCombatKpiCells)
    if okKpi and type(cells) == "table" then
        pcall(ctx.combatKpiGrid.setCells, ctx.combatKpiGrid, cells)
    end
    ctx.combatStatusChips = hub:addStatusChips(deckLeft, { maxChips = 6, columns = 3, chipHeight = 24 })
    updateCombatHero(ctx)
    updateCombatChips(ctx)

    local deckRight = hub:addRightGroupbox(tab, "Tactical Yield & Safety Radar", "radar")
    ctx.combatDashTabId = "YIELD"
    ctx.combatDashTabs = hub:addSegmentedTabs(deckRight, {
        { id = "YIELD", label = "YIELD" },
        { id = "ZONES", label = "ZONES" },
    }, {
        height = 24,
        activeId = "YIELD",
        onSelect = function(segId)
            ctx.combatDashTabId = segId
            updateCombatRadarTable(ctx)
        end,
    })
    ctx.combatDashTable = hub:addMetricTable(deckRight, { maxRows = 6, rowHeight = 26, showBars = true })
    updateCombatRadarTable(ctx)
end

-- --- Public API ---
function TabCombat.build(ctx)
    local hub = ctx.hub
    local tab = hub:addTab("Combat", "swords")
    ctx.combatTab = tab

    local function safeSection(name, fn)
        Theme.safeSection(hub, Watcher, "Combat/" .. tostring(name), fn)
    end

    safeSection("TacticalDeck", function()
        buildCombatDecks(ctx, tab)
    end)

    local leftTabbox = hub:addLeftTabbox(tab, "Targets")
    local mobBox = (leftTabbox and leftTabbox:AddTab("Mobs")) or hub:addLeftGroupbox(tab, "Mobs", "crosshair")
    local idxBox = (leftTabbox and leftTabbox:AddTab("Index")) or hub:addLeftGroupbox(tab, "Index", "trophy")
    local repBox = (leftTabbox and leftTabbox:AddTab("PvP")) or hub:addLeftGroupbox(tab, "PvP", "skull")

    safeSection("Mobs", function()
        buildMobBlitzSubTab(ctx, mobBox)
    end)
    safeSection("Index", function()
        buildHuntIndexSubTab(ctx, idxBox)
    end)
    safeSection("PvP", function()
        buildPvpRepSubTab(ctx, repBox)
    end)

    local rightTabbox = hub:addRightTabbox(tab, "Combat Engine")
    local stanceBox = (rightTabbox and rightTabbox:AddTab("Skills")) or hub:addRightGroupbox(tab, "Skills", "sliders")
    local safetyBox = (rightTabbox and rightTabbox:AddTab("Safety")) or hub:addRightGroupbox(tab, "Safety", "shield")

    safeSection("Skills", function()
        buildStanceSkillsSubTab(ctx, stanceBox)
    end)
    safeSection("Safety", function()
        buildSafetySubTab(ctx, safetyBox)
    end)
end

function TabCombat.refresh(ctx, now, lastRefreshAt)
    if ctx.skillCdStrip and type(ctx.skillCdStrip.setSkills) == "function" then
        local okCd, cdItems = pcall(CombatService.getSkillCooldownStrip)
        if okCd and type(cdItems) == "table" then
            pcall(ctx.skillCdStrip.setSkills, ctx.skillCdStrip, cdItems)
        end
    end
    if (now - (lastRefreshAt["combatTier2"] or 0)) < 2.0 then
        return
    end
    lastRefreshAt["combatTier2"] = now

    updateCombatHero(ctx)
    updateCombatChips(ctx)
    if ctx.combatKpiGrid and type(ctx.combatKpiGrid.setCells) == "function" then
        local okKpi, cells = pcall(Telemetry.getCombatKpiCells)
        if okKpi and type(cells) == "table" then
            pcall(ctx.combatKpiGrid.setCells, ctx.combatKpiGrid, cells)
        end
    end
    updateCombatRadarTable(ctx)

    if ctx.repLabel and Theme.isLabelVisible(ctx.repLabel) then
        local ok, txt = pcall(RepService.getTelemetryText)
        if ok and type(txt) == "string" then
            ctx.setLabelIfChanged("rep", ctx.repLabel, txt)
        end
    end
    if ctx.combatStrategyLabel and Theme.isLabelVisible(ctx.combatStrategyLabel) then
        local ok, txt = pcall(CombatService.getStrategySummary)
        if ok and type(txt) == "string" then
            ctx.setLabelIfChanged("combatStrategy", ctx.combatStrategyLabel, txt)
        end
    end
    if ctx.huntIndexLabel and Theme.isLabelVisible(ctx.huntIndexLabel) then
        local ok, txt = pcall(CombatService.getHuntIndexTelemetryText)
        if ok and type(txt) == "string" then
            ctx.setLabelIfChanged("huntIndex", ctx.huntIndexLabel, txt)
            if ctx.huntIndexBar then
                local done, total = string.match(txt, "(%d+)/(%d+)")
                if done and total and tonumber(total) > 0 then
                    local pct = math.clamp((tonumber(done) / tonumber(total)) * 100, 0, 100)
                    pcall(ctx.huntIndexBar.setProgress, ctx.huntIndexBar, pct, "Hunt Index Sets", string.format("%s/%s Sets", done, total), "gold")
                end
            end
        end
    end
    if ctx.hub and ctx.hub.Options and type(ctx.huntIndexTargetOpts) == "table" then
        local idxDd = ctx.hub.Options.cb_hunt_index_target
        local savedIdx = tostring(Config.get("cb_hunt_index_target") or "Auto Lowest")
        local zoneNum = tonumber(string.match(savedIdx, "Zone (%d+)"))
        local targetOpt = zoneNum and Theme.findOptionByPattern(ctx.huntIndexTargetOpts, zoneNum, "Zone (%d+)") or "Auto Lowest"
        if idxDd and targetOpt and idxDd.Value ~= targetOpt and type(idxDd.SetValue) == "function" then
            pcall(idxDd.SetValue, idxDd, targetOpt)
        end
    end
end

return TabCombat
