-- --- Modules ---
local Config = require("config")
local Registry = require("registry")
local State = require("state")
local Watcher = require("watcher")

-- --- Module ---
local AutoBest = {}

local VALID_PROFILES = {
    best_afk = true,
    auto_optimal = true,
    max_shards = true,
    ultra_stealth = true,
    hero_hunter = true,
    pvp_rampage = true,
}

-- --- Helpers ---
local function isPrivateServer()
    local okTs, ts = pcall(require, "services/train_service")
    if okTs and type(ts) == "table" and type(ts.getPrivateServerInfo) == "function" then
        local okInfo, info = pcall(ts.getPrivateServerInfo, false)
        if okInfo and type(info) == "table" then
            return info.isReserved == true
        end
    end
    return false
end

local function buildOptimalBasePatch(isPrivate)
    local patch = {
        pause_all = false,
        tr_enabled = true,
        tr_mode = "Quest Priority Auto",
        tr_bt_mode = "Death-Train",
        tr_fallback_stat = "BT",
        tr_auto_weight = true,
        tr_auto_chain = true,
        tr_bt_hp_retreat = true,
        tr_bt_hp_retreat_pct = 40,
        tr_bt_hp_deep_retreat_pct = 25,
        tr_bt_hp_emergency_pct = 15,
        tr_bt_hp_return_pct = 85,
        tr_bt_same_chain_oscillator = true,
        tr_dual_bt_fs = false,
        tr_dual_bt_pp_fly = false,
        tr_auto_dumbbell = true,
        tr_dumbbell_farm_mobs = true,
        tr_dumbbell_fallback_spot = "Best Safe BT Zone (BT+FS)",
        tr_concurrent_ms_jf = true,
        tr_concurrent_ms_jf_allow_stationary = true,
        tr_ms_jf_smart_pacing = false,
        tr_ms_jf_method = "Remote",
        tr_auto_push_next_zone = false,
        tr_auto_snipe_breakpoint = true,
        tr_weekend_x2_pivot = false,

        cb_enabled = false,
        cb_zone_mode = "Shard Blitz (All Safe)",
        cb_hunt_index_enabled = false,
        cb_auto_finish_safe_index = true,
        cb_auto_finish_max_missing = 1,
        cb_glass_cannon_sniper = false,
        event_xmas_auto_enabled = false,
        event_xmas_farm_armor = false,
        cb_blitz_adaptive_yield = true,
        cb_blitz_prune_low_yield = true,
        cb_blitz_dual_perch = true,
        cb_blitz_sniper_weave = false,
        cb_blitz_idle_bt_dip = false,
        cb_hold_dumbbell = true,
        cb_prioritize_mob_over_train = true,
        cb_stealth_mode = true,
        cb_stealth_witness_radius = 450,
        cb_stealth_witness_sidestep = true,
        cb_use_killing_intent = true,
        cb_ki_passive_blitz = true,
        cb_protect_alive_time = true,
        cb_avoid_unsafe_neighbor = true,
        cb_auto_max_skill_lvl = true,
        cb_mob_auto_dodge = true,
        cb_hp_retreat_enabled = true,
        cb_hp_retreat_pct = 50,
        cb_hp_return_pct = 95,

        q_auto_daily = true,
        q_auto_weekly = true,
        q_auto_main = true,
        q_auto_collection = true,
        q_auto_index = true,
        q_auto_token_gift = true,
        q_auto_claim_legacy_trophy = true,
        q_periodic_eta_filter = false,
        q_periodic_reset_gate = true,
        q_periodic_ev_routing = true,
        q_auto_periodic_mob = true,
        brain_super_domino_enabled = true,
        rep_enabled = false,
        rep_hero_opportunist = true,
        rep_hero_opp_wait_alive_rank = true,
        event_auto_accept_enabled = true,
        event_auto_claim_enabled = true,
        up_auto_multi = true,
        up_buy_mode = "Smart ROI (Min ETA)",
        up_strict_priority = true,
        up_auto_buy_x2_skill_speed = true,
        gear_auto_best = true,
        gear_auto_best_on_stat_switch = true,
        gear_smart_loadout_enabled = true,

        surv_strict_stealth = true,
        surv_auto_invis = true,
        surv_auto_conceal_aura = true,
        surv_bloxy_guard = true,
        surv_f2p_guard = true,
        surv_admin_guard = true,
        surv_admin_action = "Server Hop",
        surv_threat_alert_action = "Server Hop",
        surv_delta_key_lock_enabled = true,
        surv_delta_key_lock_min = 30,
        surv_ui_dodge = true,
        surv_low_hp_evade = true,
        surv_auto_respawn = true,
        surv_auto_rejoin = true,
        surv_block_game_rejoin = true,
        surv_human_input_ping = true,
        surv_keep_outside_safezone = true,
        surv_auto_guard_squad = true,
        surv_auto_power_sense = true,
        surv_prox_train_enabled = true,
        surv_prox_train_radius = 140,
        surv_prox_train_action = "Server Hop",
        surv_prox_train_smart_only = true,
        surv_prox_train_allow_friends = true,
        surv_prox_train_allow_squad = true,
        surv_prox_farm_enabled = true,
        surv_prox_farm_radius = 160,
        surv_prox_farm_action = "Server Hop",
        surv_prox_farm_smart_only = true,
        surv_prox_farm_allow_friends = true,
        surv_prox_farm_allow_squad = true,
        surv_prox_farm_zone_sidestep = true,
        surv_prox_hop_grace_sec = 30,
        surv_threat_tiered_prox = true,
        surv_alive_insurance = true,
        surv_nemesis_guard = true,
        surv_low_pop_hop = true,
        surv_hop_max_players = 6,
        surv_crowd_hop_enabled = true,
        surv_crowd_hop_grace = 20,
        surv_crowd_hop_fallback = "Smart (Lower Only)",
        surv_travel_mode = "Instant (Fast)",
        surv_ghost_comet_sleigh = false,
        surv_native_skill_tp = true,

        perf_extreme_afk = true,
        perf_adaptive_fps = true,
        perf_vfx_nuke = true,
        perf_hide_drop_vfx = true,
        perf_hide_xp_popups = false,
        perf_silence_game_popups = false,
        perf_auto_save = true,
        wh_auto_recover = true,
        remote_cmd_bridge_enabled = true,
    }
    if isPrivate then
        patch.surv_private_suppress_hops = true
        patch.surv_private_auto_rejoin = true
    end
    return patch
end

local function syncHubControls(hub, ctx, patch)
    if type(hub) ~= "table" then
        return
    end
    local prevSup = type(ctx) == "table" and ctx.suppressDynamicCallback or false
    if type(ctx) == "table" then
        ctx.suppressDynamicCallback = true
    end
    pcall(function()
        for k, v in pairs(patch) do
            if type(hub.setControlValue) == "function" then
                pcall(hub.setControlValue, hub, k, v, true)
            elseif type(v) == "boolean" then
                local tog = hub.Toggles and hub.Toggles[k]
                if tog and type(tog.SetValue) == "function" then
                    pcall(tog.SetValue, tog, v)
                end
            elseif type(v) == "number" or type(v) == "string" then
                local opt = hub.Options and hub.Options[k]
                if opt and type(opt.SetValue) == "function" then
                    pcall(opt.SetValue, opt, v)
                end
            end
        end
        if type(hub.refreshVisibility) == "function" then
            pcall(hub.refreshVisibility, hub)
        end
        if hub.Toggles then
            if patch.tr_enabled ~= nil and hub.Toggles.dash_tr_enabled and type(hub.Toggles.dash_tr_enabled.SetValue) == "function" then
                pcall(hub.Toggles.dash_tr_enabled.SetValue, hub.Toggles.dash_tr_enabled, patch.tr_enabled == true)
            end
            if patch.cb_enabled ~= nil and hub.Toggles.dash_cb_enabled and type(hub.Toggles.dash_cb_enabled.SetValue) == "function" then
                pcall(hub.Toggles.dash_cb_enabled.SetValue, hub.Toggles.dash_cb_enabled, patch.cb_enabled == true)
            end
        end
    end)
    if type(ctx) == "table" then
        ctx.suppressDynamicCallback = prevSup == true
    end
end

-- --- Public API ---
function AutoBest.computeBestPatch(profileName)
    local key = (profileName == nil or profileName == "") and "best_afk" or tostring(profileName)
    if not VALID_PROFILES[key] then
        return nil, "unknown_profile"
    end
    local canonical = (key == "auto_optimal") and "best_afk" or key

    local weekendStatus = "Unknown"
    if type(Registry.detectWeekendStatsStatus) == "function" then
        local okW, resW = pcall(Registry.detectWeekendStatsStatus)
        if okW and type(resW) == "string" then
            weekendStatus = resW
        end
    end
    local isPrivate = isPrivateServer()
    local patch = buildOptimalBasePatch(isPrivate)

    if canonical == "max_shards" then
        patch.cb_enabled = true
        patch.cb_prioritize_mob_over_train = true
        patch.tr_weekend_x2_pivot = false
    elseif canonical == "ultra_stealth" then
        patch.surv_travel_mode = "Ghost-Step (Safe)"
        patch.perf_extreme_afk = true
        patch.cb_stealth_mode = true
        patch.surv_strict_stealth = true
        patch.tr_concurrent_ms_jf_allow_stationary = false
    elseif canonical == "hero_hunter" then
        patch.tr_enabled = false
        patch.cb_enabled = false
        patch.cb_hunt_index_enabled = false
        patch.event_xmas_auto_enabled = false
        patch.rep_enabled = true
        patch.rep_side = "Hero Farm"
        patch.rep_include_innocent = false
        patch.rep_skip_friends = true
        patch.rep_skip_allies = true
        patch.rep_prioritize_revenge = true
        patch.rep_safe_only = true
        patch.rep_fs_safety_mult = 1.5
        patch.rep_position_mode = "Natural Sniper"
        patch.rep_train_when_empty = false
        patch.rep_hop_when_empty = true
        patch.rep_hop_cooldown = 12
        patch.rep_hero_target_tier = 10
        patch.rep_idle_dumbbell = true
        patch.rep_early_hop_sec = 4
        patch.rep_safezone_ambush_sec = 10
        patch.rep_auto_pivot_on_target = true
        patch.rep_oneshot_only = false
        patch.rep_yield_to_periodic_quests = true
        patch.rep_predator_shield = true
        patch.rep_safezone_staging = true
        patch.tr_concurrent_ms_jf = true
        patch.tr_concurrent_ms_jf_allow_stationary = true
        patch.tr_ms_jf_smart_pacing = false
        patch.rep_oneshot_mult = 5.0
        patch.rep_ghost_escape = true
        patch.rep_apex_bystander_veto = true
        patch.rep_bystander_radius = 500
        patch.rep_abort_hp_pct = 55
        patch.surv_prox_train_enabled = false
        patch.surv_prox_farm_enabled = false
        patch.surv_crowd_hop_enabled = false
        patch.surv_low_pop_hop = false
        patch.surv_auto_guard_squad = false
        patch.surv_threat_alert_action = "Alert Only"
        patch.surv_ui_dodge = true
        patch.surv_low_hp_evade = true
        patch.surv_admin_guard = true
        patch.surv_auto_respawn = true
    elseif canonical == "pvp_rampage" then
        patch.tr_enabled = false
        patch.cb_enabled = false
        patch.cb_hunt_index_enabled = false
        patch.event_xmas_auto_enabled = false
        patch.rep_enabled = true
        patch.rep_side = "All Players (Rampage)"
        patch.rep_include_innocent = true
        patch.rep_skip_friends = true
        patch.rep_skip_allies = true
        patch.rep_prioritize_revenge = true
        patch.rep_safe_only = true
        patch.rep_fs_safety_mult = 1.2
        patch.rep_position_mode = "Stick Behind"
        patch.rep_train_when_empty = false
        patch.rep_hop_when_empty = true
        patch.rep_hop_cooldown = 12
        patch.rep_oneshot_mult = 4.0
        patch.rep_ghost_escape = true
        patch.rep_apex_bystander_veto = true
        patch.rep_bystander_radius = 300
        patch.rep_abort_hp_pct = 50
        patch.surv_prox_train_enabled = false
        patch.surv_prox_farm_enabled = false
        patch.surv_crowd_hop_enabled = false
        patch.surv_low_pop_hop = false
        patch.surv_auto_guard_squad = false
        patch.surv_threat_alert_action = "Alert Only"
        patch.surv_ui_dodge = true
        patch.surv_low_hp_evade = true
        patch.surv_admin_guard = true
        patch.surv_auto_respawn = true
    end

    return patch, {
        profile = canonical,
        fallbackStat = "BT",
        fallbackReason = "fixed_bt",
        weekendStatus = weekendStatus,
        x2Active = (weekendStatus == "Active (x2)"),
        isPrivate = isPrivate,
    }
end

function AutoBest.apply(hub, ctx, profileName)
    local patch, metaOrErr = AutoBest.computeBestPatch(profileName)
    if not patch then
        return {
            ok = false,
            profile = tostring(profileName or ""),
            changedCount = 0,
            error = tostring(metaOrErr or "unknown_profile"),
            summary = "Best AFK Farm failed: " .. tostring(metaOrErr or "unknown_profile"),
        }
    end

    local changedCount = 0
    for k, v in pairs(patch) do
        if Config.get(k) ~= v then
            Config.set(k, v)
            changedCount = changedCount + 1
        end
    end

    if patch.pause_all ~= nil then
        State.setPaused(patch.pause_all == true or State.updateGuardPaused == true)
    end
    syncHubControls(hub, ctx, patch)

    local meta = type(metaOrErr) == "table" and metaOrErr or {}
    if patch.rep_enabled ~= true then
        local okRs, rs = pcall(require, "services/rep_service")
        if okRs and type(rs) == "table" and type(rs.restoreSafeDamageSwitches) == "function" then
            pcall(rs.restoreSafeDamageSwitches)
        end
    end
    local okTs, ts = pcall(require, "services/train_service")
    if okTs and type(ts) == "table" then
        if meta.profile == "best_afk" and type(ts.syncOptimalGameSettingsIfNeeded) == "function" then
            pcall(ts.syncOptimalGameSettingsIfNeeded)
        end
        if type(ts.applySilencePopupSettings) == "function" then
            pcall(ts.applySilencePopupSettings, patch.perf_silence_game_popups == true)
        end
    end
    local okPs, ps = pcall(require, "services/perf_service")
    if okPs and type(ps) == "table" then
        if type(ps.applyExtremeAfk) == "function" then
            pcall(ps.applyExtremeAfk, patch.perf_extreme_afk == true)
        end
        if type(ps.applyHideXpPopups) == "function" then
            pcall(ps.applyHideXpPopups, patch.perf_hide_xp_popups == true)
        end
    end

    Config.flushIfDirty(true)

    local summary = string.format(
        "Best AFK (%s) | %d changed | Fallback=BT | Travel=%s | X2=%s | %s",
        tostring(meta.profile or "best_afk"),
        changedCount,
        tostring(patch.surv_travel_mode or "Instant (Fast)"),
        meta.x2Active and "ON" or "OFF",
        meta.isPrivate and "Private" or "Public"
    )
    Watcher.recordAction("AUTO_BEST", summary)

    return {
        ok = true,
        profile = tostring(meta.profile or "best_afk"),
        changedCount = changedCount,
        summary = summary,
        meta = meta,
    }
end

return AutoBest
