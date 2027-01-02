-- --- Services ---
local HttpService = game:GetService("HttpService")

-- --- Constants ---
local HUB_DIR = "GenesisHub"
local SETTINGS_DIR = "GenesisHub/settings"
local SETTINGS_PATH = "GenesisHub/settings/spts.json"
local SETTINGS_BAK_PATH = "GenesisHub/settings/spts.json.bak"
local SAVE_DEBOUNCE = 2.0
local SAVE_RETRY_BACKOFF = 10.0

local DEFAULTS = {
    -- --- Training ---
    tr_enabled = false,
    tr_mode = "Single Stat",
    tr_stat = "FS",
    tr_fallback_stat = "BT",
    tr_zone_mode = "Auto Best",
    tr_manual_zone_fs = "",
    tr_manual_zone_bt = "",
    tr_manual_zone_pp = "",
    tr_bt_mode = "Safe AFK",
    tr_bt_safety_mult = 2.5,
    tr_bt_hp_retreat = false,
    tr_bt_hp_retreat_pct = 35,
    tr_bt_hp_deep_retreat_pct = 25,
    tr_bt_hp_emergency_pct = 15,
    tr_bt_hp_return_pct = 80,
    tr_bt_same_chain_oscillator = true,
    tr_bt_thermal_governor = true,
    tr_auto_weight = true,
    tr_manual_weight = 0,
    tr_auto_chain = true,
    tr_manual_chain = 0,
    tr_auto_dumbbell = true,
    tr_manual_dumbbell = 0,
    tr_dumbbell_farm_mobs = true,
    tr_dumbbell_fallback_spot = "Best Safe BT Zone (BT+FS)",
    tr_dual_bt_fs = false,
    tr_dual_bt_pp_fly = false,
    tr_concurrent_ms_jf = false,
    tr_concurrent_ms_jf_allow_stationary = true,
    tr_ms_jf_smart_pacing = false,
    tr_ms_jf_method = "Remote",
    tr_ms_jf_use_afk_pad = true,
    tr_target_fs = "1B",
    tr_target_bt = "1B",
    tr_target_pp = "1B",
    tr_target_ms = "1M",
    tr_target_jf = "1M",
    tr_auto_push_next_zone = false,
    tr_zone_push_min_pct = 80,
    tr_auto_snipe_breakpoint = false,
    tr_auto_snipe_min_pct = 90,
    tr_weekend_x2_pivot = false,

    -- --- Respawn & Anti-PvP ---
    surv_auto_skip_intro = true,
    surv_auto_dismiss_restart = true,
    surv_bloxy_guard = true,
    surv_auto_respawn = true,
    surv_auto_rejoin = true,
    surv_native_skill_tp = true,
    surv_travel_mode = "Instant (Fast)",
    surv_ghost_temp_unequip_weight = true,
    surv_ghost_fly_glide = true,
    surv_private_auto_rejoin = true,
    surv_private_suppress_hops = true,
    surv_private_auto_fortress = false,
    surv_private_pvp_off = true,
    surv_delta_key_lock_enabled = true,
    surv_delta_key_lock_min = 30,
    surv_return_spot = true,
    surv_auto_invis = true,
    surv_auto_conceal_aura = true,
    surv_low_hp_evade = true,
    surv_low_hp_pct = 35,
    surv_evade_dest = "Sky Perch (In-Bounds)",
    surv_prox_train_enabled = true,
    surv_prox_train_radius = 140,
    surv_prox_train_action = "Server Hop",
    surv_prox_train_allow_friends = true,
    surv_prox_train_allow_squad = true,
    surv_prox_train_smart_only = true,
    surv_prox_farm_enabled = true,
    surv_prox_farm_radius = 160,
    surv_prox_farm_action = "Server Hop",
    surv_prox_farm_allow_friends = true,
    surv_prox_farm_allow_squad = true,
    surv_prox_farm_smart_only = true,
    surv_prox_farm_zone_sidestep = true,
    surv_prox_hop_grace_sec = 30,
    surv_threat_tiered_prox = true,
    surv_alive_insurance = true,
    surv_alive_defcon_min = 1440,
    surv_nemesis_guard = true,
    surv_nemesis_auto_bounty = false,
    surv_ui_dodge = true,
    surv_ui_endurance_pct = 50,
    surv_ui_return_delay = 1.8,
    surv_auto_counter = true,
    surv_auto_counter_timeout = 6,
    surv_counter_protect_good_rep = true,
    surv_low_pop_hop = true,
    surv_hop_yield_memory = true,
    surv_hop_max_players = 10,
    surv_crowd_hop_enabled = false,
    surv_crowd_hop_grace = 20,
    surv_crowd_hop_fallback = "Smart (Lower Only)",
    surv_keep_outside_safezone = false,
    surv_hop_on_grief = false,
    surv_grief_deaths = 3,
    surv_grief_window = 120,
    surv_human_input_ping = true,
    surv_block_game_rejoin = true,
    surv_admin_guard = true,
    surv_admin_action = "Server Hop",
    surv_strict_stealth = true,
    surv_threat_alert_action = "Alert Only",
    surv_f2p_guard = true,
    surv_auto_guard_squad = false,
    surv_auto_guard_public_m2 = false,
    surv_auto_dismiss_stranger_guardian = true,
    surv_auto_power_sense = true,
    lb_deep_page_enabled = true,
    squad_prevent_ally_dmg = true,
    squad_hide_online = false,
    squad_hide_power = false,

    -- --- Combat & Mob Farm ---
    cb_enabled = false,
    cb_zone_mode = "Auto Best Safe",
    cb_manual_zone = 1,
    cb_quest_override = true,
    cb_hunt_index_enabled = false,
    cb_hunt_index_target = "Auto Lowest",
    cb_hunt_index_after = "Continue Next Index",
    cb_hunt_index_safe_only = true,
    cb_auto_finish_safe_index = false,
    cb_auto_finish_max_missing = 1,
    cb_position_mode = "Auto Smart (Hover / FS Orbit)",
    cb_hover_height = 26,
    cb_multi_zone_sweep = true,
    cb_sweep_min_zone = 1,
    cb_blitz_autofill_lower = false,
    cb_blitz_adaptive_yield = true,
    cb_blitz_prune_low_yield = true,
    cb_blitz_dual_perch = true,
    cb_blitz_idle_bt_dip = false,
    cb_auto_max_skill_lvl = true,
    cb_stealth_mode = true,
    cb_stealth_witness_radius = 450,
    cb_stealth_witness_sidestep = true,
    cb_train_during_respawn = true,
    cb_skill_mode = "Auto Smart",
    cb_manual_skills = {
        SwordRain = true,
        SlamHammer = true,
        DragonBreath = true,
        QuickSlash = true,
        PoisonBubble = true,
        SpecialSkills = true,
        Hellfire = true,
        SoulAttack = true,
        SpherePunch = true,
        BulletPunch = true,
        Punch = true,
    },
    cb_use_punch_fallback = true,
    cb_use_killing_intent = false,
    cb_ki_passive_blitz = true,
    cb_prioritize_mob_over_train = true,
    cb_hp_retreat_enabled = true,
    cb_hp_retreat_mode = "Safe Train (No-Dmg)",
    cb_hp_retreat_pct = 25,
    cb_hp_return_pct = 95,
    cb_mob_auto_dodge = true,
    cb_protect_alive_time = true,
    cb_avoid_unsafe_neighbor = true,
    cb_hold_dumbbell = false,
    cb_predictive_combat = true,
    cb_glass_cannon_sniper = false,
    cb_blitz_sniper_weave = false,

    -- --- Auto Reputation / PvP Hunter ---
    rep_enabled = false,
    rep_side = "Villain Farm",
    rep_include_innocent = true,
    rep_skip_friends = true,
    rep_skip_allies = true,
    rep_prioritize_revenge = true,
    rep_safe_only = true,
    rep_fs_safety_mult = 1.5,
    rep_position_mode = "Natural Sniper",
    rep_train_when_empty = true,
    rep_hop_when_empty = false,
    rep_hop_cooldown = 45,
    rep_idle_dumbbell = true,
    rep_early_hop_sec = 4,
    rep_safezone_ambush_sec = 10,
    rep_first_kill_min_sec = 8,
    rep_conceal_rank_tag = true,
    rep_auto_pivot_on_target = true,
    rep_oneshot_only = false,
    rep_yield_to_periodic_quests = true,
    rep_predator_shield = true,
    rep_safezone_staging = true,
    rep_hero_opportunist = false,
    rep_hero_target_tier = 10,
    rep_hero_opp_wait_alive_rank = true,
    rep_oneshot_mult = 5.0,
    rep_burst_probe_sec = 0.9,
    rep_burst_stall_sec = 1.8,
    rep_burst_ttk_sec = 3.5,
    rep_abort_hp_pct = 55,
    rep_ghost_escape = true,
    rep_apex_bystander_veto = true,
    rep_bystander_radius = 500,

    -- --- Quests & Upgrades ---
    q_auto_main = true,
    q_auto_tutorial = true,
    q_auto_daily = true,
    q_auto_weekly = true,
    q_auto_collection = true,
    q_auto_index = true,
    q_auto_token_gift = true,
    q_auto_claim_legacy_trophy = true,
    q_periodic_eta_filter = false,
    q_periodic_reset_gate = true,
    q_periodic_ev_routing = true,
    q_pre_reset_sprint = true,
    brain_domino_enabled = true,
    brain_super_domino_enabled = true,
    q_daily_max_eta_min = 120,
    q_weekly_max_eta_min = 720,
    q_auto_periodic_mob = false,
    q_priority_1 = "Daily",
    q_priority_2 = "Main",
    q_priority_3 = "Weekly",
    q_priority_4 = "Special",
    event_auto_farm_enabled = false,
    event_auto_accept_enabled = true,
    event_auto_claim_enabled = true,
    event_min_readiness_pct = 1,
    event_xmas_auto_enabled = false,
    event_xmas_farm_armor = true,
    up_auto_multi = false,
    up_auto_buy_x2_skill_speed = false,
    up_auto_buy_event_gear = false,
    up_buy_mode = "Match Active Training",
    up_strict_priority = true,
    up_smart_detour_enabled = true,
    up_priority_1 = "PP",
    up_priority_2 = "BT",
    up_priority_3 = "FS",
    up_priority_4 = "None",
    up_priority_5 = "None",
    up_multi_stats = {
        FS = true,
        BT = true,
        PP = true,
        MS = false,
        JF = false,
    },
    up_token_reserve = 0,
    up_partial_pay_enabled = true,
    up_partial_min_tokens = 50000,
    tr_pure_grind_boost = false,

    -- --- Gear, Packs & Shop ---
    gear_auto_best = false,
    gear_auto_best_on_stat_switch = true,
    gear_smart_loadout_enabled = true,
    gear_auto_buy_shop_collection = false,
    gear_skin_preset = {},
    pack_auto_roll = false,
    pack_id = 1,
    pack_roll_count = 1,
    pack_shard_reserve = 0,
    pack_suppress_popup = true,
    pack_stop_when_owned = false,
    pack_auto_advance = false,
    pack_smart_collection = false,
    pack_require_top_wing = true,
    _v4_multi_migrated = true,
    _v125_world_edge_migrated = true,
    _prox_profiles_migrated = true,
    _v7_blitz_prune_migrated = true,
    _v796_no_safezone_trap_migrated = true,
    _v797_hp_retreat_migrated = true,
    _v800_stealth_defaults_migrated = true,
    _v811_instant_tp_restored = true,
    _v861_clean_travel_migrated = true,
    _v862_restore_xp_popups_migrated = true,
    config_schema_version = 1100,

    -- --- Performance & Watchdog ---
    perf_vfx_nuke = false,
    perf_hide_drop_vfx = false,
    perf_hide_xp_popups = false,
    perf_silence_game_popups = false,
    perf_extreme_afk = false,
    perf_3d_disabled = false,
    perf_adaptive_fps = false,
    perf_streamer_privacy = false,
    perf_auto_save = true,
    wh_stall_drop_pct = 60,
    wh_stall_min_sec = 300,
    wh_auto_recover = true,
    remote_cmd_bridge_enabled = true,
    ui_expert_mode = false,
    pause_all = false,
    ui_mini_hud = true,
    ui_boot_collapsed = true,
    ui_tactical_radar = true,
    ui_ar_beacons = false,
}

-- --- State ---
local Config = {}
local values = {}
local dirty = false
local lastChangeAt = 0
local saveRetryAt = 0

-- --- Helpers ---
local function deepCopy(val)
    if type(val) ~= "table" then
        return val
    end
    local out = {}
    for k, v in pairs(val) do
        out[k] = deepCopy(v)
    end
    return out
end

local function deepMergeDefaults(loaded, defTbl)
    if type(loaded) ~= "table" or type(defTbl) ~= "table" then
        return deepCopy(loaded)
    end
    local out = deepCopy(loaded)
    if next(out) == nil then
        return out
    end
    for dk, dv in pairs(defTbl) do
        if out[dk] == nil then
            out[dk] = deepCopy(dv)
        elseif type(out[dk]) == "table" and type(dv) == "table" then
            out[dk] = deepMergeDefaults(out[dk], dv)
        end
    end
    return out
end

local function normalizeMultiMap(val, defTbl)
    if type(val) ~= "table" then
        return deepCopy(defTbl)
    end
    if next(val) == nil then
        return {}
    end
    local map = {}
    for k, v in pairs(val) do
        if type(k) == "string" and #k > 0 then
            map[k] = v == true
        elseif type(k) == "number" and type(v) == "string" and #v > 0 then
            map[v] = true
        end
    end
    return map
end

local function readDecodedJson(path)
    local okExists, exists = pcall(isfile, path)
    if not okExists or not exists then
        return nil
    end
    local okRead, raw = pcall(readfile, path)
    if not okRead or type(raw) ~= "string" or #raw == 0 then
        return nil
    end
    local okDec, decoded = pcall(function()
        return HttpService:JSONDecode(raw)
    end)
    if not okDec or type(decoded) ~= "table" then
        return nil
    end
    return decoded
end

local function ensureDirs()
    if type(makefolder) == "function" then
        pcall(makefolder, HUB_DIR)
        pcall(makefolder, SETTINGS_DIR)
    end
end

local function resetToDefaults()
    values = deepCopy(DEFAULTS)
end

-- --- Public API ---
function Config.load()
    resetToDefaults()
    if type(isfile) ~= "function" or type(readfile) ~= "function" then
        return values
    end
    local decoded = readDecodedJson(SETTINGS_PATH)
    if type(decoded) ~= "table" then
        decoded = readDecodedJson(SETTINGS_BAK_PATH)
    end
    if type(decoded) ~= "table" then
        return values
    end
    for k, defVal in pairs(DEFAULTS) do
        local loadedVal = decoded[k]
        if loadedVal ~= nil and type(loadedVal) == type(defVal) then
            if type(defVal) == "table" then
                if k == "up_multi_stats" or k == "cb_manual_skills" then
                    local norm = normalizeMultiMap(loadedVal, defVal)
                    if next(norm) ~= nil and #loadedVal == 0 then
                        values[k] = deepMergeDefaults(norm, defVal)
                    else
                        values[k] = norm
                    end
                else
                    values[k] = deepMergeDefaults(loadedVal, defVal)
                end
            else
                values[k] = deepCopy(loadedVal)
            end
        end
    end
    dirty = false
    values.up_multi_stats = normalizeMultiMap(values.up_multi_stats, DEFAULTS.up_multi_stats)
    values.cb_manual_skills = normalizeMultiMap(values.cb_manual_skills, DEFAULTS.cb_manual_skills)
    if decoded._v4_multi_migrated ~= true then
        values._v4_multi_migrated = true
        dirty = true
        lastChangeAt = os.clock()
    end
    if decoded._v125_world_edge_migrated ~= true then
        if values.cb_position_mode == "Underground Hide" or values.cb_position_mode == "Auto Smart (PP Hide / FS Orbit)" then
            values.cb_position_mode = "Auto Smart (Hover / FS Orbit)"
        end
        if values.surv_evade_dest == "High Sky" then
            values.surv_evade_dest = "SafeZone"
        end
        if values.tr_dumbbell_fallback_spot == "High Sky (Safe)" then
            values.tr_dumbbell_fallback_spot = "Sky Perch (In-Bounds)"
        end
        values._v125_world_edge_migrated = true
        dirty = true
        lastChangeAt = os.clock()
    end
    if decoded._prox_profiles_migrated ~= true then
        if decoded.surv_prox_dodge ~= nil then
            values.surv_prox_train_enabled = decoded.surv_prox_dodge == true
        end
        if decoded.surv_prox_radius ~= nil then
            local r = tonumber(decoded.surv_prox_radius)
            if r then
                values.surv_prox_train_radius = math.clamp(r, 40, 300)
            end
        end
        if decoded.surv_prox_smart_only ~= nil then
            values.surv_prox_train_smart_only = decoded.surv_prox_smart_only == true
        end
        if decoded.surv_prox_action ~= nil then
            local legacyAct = tostring(decoded.surv_prox_action)
            if legacyAct == "High Sky" then
                legacyAct = "SafeZone"
            end
            if legacyAct == "Server Hop" then
                values.surv_prox_train_action = "SafeZone"
                values.surv_prox_farm_action = "Server Hop"
            elseif legacyAct == "SafeZone" or legacyAct == "Sky Perch (In-Bounds)" then
                values.surv_prox_train_action = legacyAct
            end
        end
        values._prox_profiles_migrated = true
        dirty = true
        lastChangeAt = os.clock()
    end
    if decoded._v7_blitz_prune_migrated ~= true then
        values.cb_blitz_prune_low_yield = true
        values._v7_blitz_prune_migrated = true
        dirty = true
        lastChangeAt = os.clock()
    end
    if decoded._v796_no_safezone_trap_migrated ~= true then
        if values.surv_evade_dest == "SafeZone" then
            values.surv_evade_dest = "Sky Perch (In-Bounds)"
        end
        if values.surv_prox_train_action == "SafeZone" then
            values.surv_prox_train_action = "Server Hop"
        end
        if values.surv_prox_farm_action == "SafeZone" then
            values.surv_prox_farm_action = "Server Hop"
        end
        values._v796_no_safezone_trap_migrated = true
        dirty = true
        lastChangeAt = os.clock()
    end
    if decoded._v797_hp_retreat_migrated ~= true then
        if values.cb_hp_retreat_mode == "SafeZone" then
            values.cb_hp_retreat_mode = "Sky Perch (In-Bounds)"
        end
        values._v797_hp_retreat_migrated = true
        dirty = true
        lastChangeAt = os.clock()
    end
    if decoded._v800_stealth_defaults_migrated ~= true then
        if values.surv_admin_action == "Pause & Alert" then
            values.surv_admin_action = "Server Hop"
        end
        values._v800_stealth_defaults_migrated = true
        dirty = true
        lastChangeAt = os.clock()
    end
    if decoded._v811_instant_tp_restored ~= true then
        values.surv_travel_mode = "Instant (Fast)"
        values._v811_instant_tp_restored = true
        dirty = true
        lastChangeAt = os.clock()
    end
    if decoded._v861_clean_travel_migrated ~= true then
        if values.surv_travel_mode == "Hybrid (Fast Short / Ghost Long)" then
            values.surv_travel_mode = "Instant (Fast)"
        end
        values.tr_fallback_stat = "BT"
        values.q_periodic_eta_filter = false
        values._v861_clean_travel_migrated = true
        dirty = true
        lastChangeAt = os.clock()
    end
    if decoded._v862_restore_xp_popups_migrated ~= true then
        values.perf_silence_game_popups = false
        values.perf_hide_xp_popups = false
        values._v862_restore_xp_popups_migrated = true
        dirty = true
        lastChangeAt = os.clock()
    end
    local loadedSchemaVer = tonumber(decoded.config_schema_version) or 0
    if loadedSchemaVer < 910 then
        if values.perf_extreme_afk == true and decoded.perf_adaptive_fps == nil then
            values.perf_adaptive_fps = true
        end
        if decoded.tr_concurrent_ms_jf_allow_stationary == nil then
            values.tr_concurrent_ms_jf_allow_stationary = true
        end
        if decoded.cb_ki_passive_blitz == nil then
            values.cb_ki_passive_blitz = true
        end
        if decoded.tr_ms_jf_smart_pacing == nil then
            values.tr_ms_jf_smart_pacing = true
        end
        if decoded.brain_super_domino_enabled == nil then
            values.brain_super_domino_enabled = true
        end
        if decoded.surv_nemesis_guard == nil then
            values.surv_nemesis_guard = true
        end
        values.config_schema_version = 910
        dirty = true
        lastChangeAt = os.clock()
    end
    if loadedSchemaVer < 920 then
        if decoded.rep_oneshot_mult == nil then
            values.rep_oneshot_mult = DEFAULTS.rep_oneshot_mult
        end
        if decoded.rep_burst_probe_sec == nil then
            values.rep_burst_probe_sec = DEFAULTS.rep_burst_probe_sec
        end
        if decoded.rep_burst_stall_sec == nil then
            values.rep_burst_stall_sec = DEFAULTS.rep_burst_stall_sec
        end
        if decoded.rep_burst_ttk_sec == nil then
            values.rep_burst_ttk_sec = DEFAULTS.rep_burst_ttk_sec
        end
        if decoded.rep_abort_hp_pct == nil then
            values.rep_abort_hp_pct = DEFAULTS.rep_abort_hp_pct
        end
        if decoded.rep_ghost_escape == nil then
            values.rep_ghost_escape = DEFAULTS.rep_ghost_escape
        end
        if decoded.rep_apex_bystander_veto == nil then
            values.rep_apex_bystander_veto = DEFAULTS.rep_apex_bystander_veto
        end
        if decoded.rep_bystander_radius == nil then
            values.rep_bystander_radius = DEFAULTS.rep_bystander_radius
        end
        if decoded.up_smart_detour_enabled == nil then
            values.up_smart_detour_enabled = DEFAULTS.up_smart_detour_enabled
        end
        values.config_schema_version = 920
        dirty = true
        lastChangeAt = os.clock()
    end
    if loadedSchemaVer < 1000 then
        if decoded.up_partial_pay_enabled == nil then
            values.up_partial_pay_enabled = true
        end
        if decoded.up_partial_min_tokens == nil then
            values.up_partial_min_tokens = 50000
        end
        if decoded.tr_pure_grind_boost == nil then
            values.tr_pure_grind_boost = false
        end
        if decoded.pack_require_top_wing == nil then
            values.pack_require_top_wing = true
        end
        values.config_schema_version = 1000
        dirty = true
        lastChangeAt = os.clock()
    end
    if loadedSchemaVer < 1001 then
        decoded.tr_ms_jf_smart_pacing = false
        values.tr_ms_jf_smart_pacing = false
        values.config_schema_version = 1001
        dirty = true
        lastChangeAt = os.clock()
    end
    if loadedSchemaVer < 1002 then
        if decoded.rep_idle_dumbbell == nil then
            values.rep_idle_dumbbell = true
        end
        if decoded.rep_early_hop_sec == nil then
            values.rep_early_hop_sec = 4
        end
        if decoded.rep_safezone_ambush_sec == nil then
            values.rep_safezone_ambush_sec = 10
        end
        if decoded.rep_auto_pivot_on_target == nil then
            values.rep_auto_pivot_on_target = true
        end
        if decoded.rep_oneshot_only == nil then
            values.rep_oneshot_only = false
        end
        values.config_schema_version = 1002
        dirty = true
        lastChangeAt = os.clock()
    end
    if loadedSchemaVer < 1003 then
        if decoded.rep_yield_to_periodic_quests == nil then
            values.rep_yield_to_periodic_quests = true
        end
        if decoded.rep_predator_shield == nil then
            values.rep_predator_shield = true
        end
        if decoded.rep_safezone_staging == nil then
            values.rep_safezone_staging = true
        end
        values.rep_bystander_radius = math.max(500, tonumber(values.rep_bystander_radius) or 0)
        if decoded.rep_position_mode == nil or decoded.rep_position_mode == "Stick Behind" then
            values.rep_position_mode = "Natural Sniper"
        end
        values.config_schema_version = 1003
        dirty = true
        lastChangeAt = os.clock()
    end
    if loadedSchemaVer < 1100 then
        if decoded.surv_alive_defcon_min == nil then
            values.surv_alive_defcon_min = DEFAULTS.surv_alive_defcon_min
        end
        if decoded.rep_first_kill_min_sec == nil then
            values.rep_first_kill_min_sec = DEFAULTS.rep_first_kill_min_sec
        end
        if decoded.rep_conceal_rank_tag == nil then
            values.rep_conceal_rank_tag = DEFAULTS.rep_conceal_rank_tag
        end
        if decoded.surv_auto_dismiss_stranger_guardian == nil then
            values.surv_auto_dismiss_stranger_guardian = DEFAULTS.surv_auto_dismiss_stranger_guardian
        end
        if decoded.surv_private_pvp_off == nil then
            values.surv_private_pvp_off = DEFAULTS.surv_private_pvp_off
        end
        if decoded.lb_deep_page_enabled == nil then
            values.lb_deep_page_enabled = DEFAULTS.lb_deep_page_enabled
        end
        values.config_schema_version = 1100
        dirty = true
        lastChangeAt = os.clock()
    end
    return values
end

function Config.save()
    if type(writefile) ~= "function" then
        return false
    end
    ensureDirs()
    local okEnc, encoded = pcall(function()
        return HttpService:JSONEncode(values)
    end)
    if not okEnc or type(encoded) ~= "string" then
        saveRetryAt = os.clock() + SAVE_RETRY_BACKOFF
        return false
    end
    local bakPayload = encoded
    if type(isfile) == "function" and type(readfile) == "function" then
        local okEx, exists = pcall(isfile, SETTINGS_PATH)
        if okEx and exists then
            local okPrev, prevRaw = pcall(readfile, SETTINGS_PATH)
            if okPrev and type(prevRaw) == "string" and #prevRaw > 0 then
                local okDec, decodedPrev = pcall(HttpService.JSONDecode, HttpService, prevRaw)
                if okDec and type(decodedPrev) == "table" then
                    bakPayload = prevRaw
                end
            end
        end
    end
    pcall(writefile, SETTINGS_BAK_PATH, bakPayload)
    local okWrite = pcall(writefile, SETTINGS_PATH, encoded)
    if okWrite then
        dirty = false
        saveRetryAt = 0
    else
        saveRetryAt = os.clock() + SAVE_RETRY_BACKOFF
    end
    return okWrite
end

function Config.get(key)
    if values[key] ~= nil then
        return values[key]
    end
    return DEFAULTS[key]
end

function Config.set(key, val)
    if type(val) == "number" and (val ~= val or val == math.huge or val == -math.huge) then
        return
    end
    if type(val) == "table" then
        values[key] = deepCopy(val)
    else
        if values[key] == val then
            return
        end
        values[key] = val
    end
    dirty = true
    lastChangeAt = os.clock()
end

function Config.getAll()
    return deepCopy(values)
end

function Config.reset()
    resetToDefaults()
    dirty = true
    lastChangeAt = os.clock()
    Config.save()
end

function Config.flushIfDirty(force)
    if not dirty then
        return false
    end
    if not force and values.perf_auto_save ~= true then
        return false
    end
    if not force and os.clock() < saveRetryAt then
        return false
    end
    if force or (os.clock() - lastChangeAt) >= SAVE_DEBOUNCE then
        return Config.save()
    end
    return false
end

Config.load()

return Config
