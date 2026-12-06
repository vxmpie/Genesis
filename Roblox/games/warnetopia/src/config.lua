-- ================= CONFIG MODULE =================
local Config = {}

Config.Defaults = {
    pause_all = false,

    m_cafe = "Walk (Pathfind)",
    m_stores = "Walk (Pathfind)",
    m_town = "Walk (Pathfind)",
    m_return_cafe = true,
    m_return_dest = "Floor 3 (Home)",
    m_return_custom = nil,
    m_return_interact = true,
    m_return_lock = false,
    m_walk_speed = 36,

    f_open = true,
    f_day = true,
    f_price = true,
    f_offline = true,
    f_tut = true,
    f_group = false,
    f_repair = true,
    f_clean = true,

    f_serve = true,
    f_food = false,

    q_accept = true,
    q_complete = true,

    u_rooms = false,
    u_net = false,
    u_games = false,
    u_staff = false,
    u_stock = true,
    u_stock_min = 5,
    u_kitchen = false,
    u_keep = 0,

    s_enabled = false,
    s_remote_buy = false,
    s_mk_max_qty = 3,
    s_edit_store = "Toko Komputer (computer)",
    s_dash_view = "All Stores",
    s_tiers_computer = { T4 = true },

    s_mode_computer = "Smart Filter",
    s_rarity_computer = "Rare+",
    s_mk_computer = false,
    s_blacklist_computer = {},
    s_whitelist_computer = {},

    s_mode_decor = "Smart Filter",
    s_rarity_decor = "Rare+",
    s_mk_decor = false,
    s_blacklist_decor = {},
    s_whitelist_decor = {},

    s_mode_furniture = "Smart Filter",
    s_rarity_furniture = "Rare+",
    s_mk_furniture = false,
    s_blacklist_furniture = {},
    s_whitelist_furniture = {},

    s_mode_kitchen = "Off",
    s_rarity_kitchen = "Rare+",
    s_mk_kitchen = false,
    s_blacklist_kitchen = {},
    s_whitelist_kitchen = {},

    s_mode_minimart = "Off",
    s_rarity_minimart = "Rare+",
    s_mk_minimart = false,
    s_blacklist_minimart = {},
    s_whitelist_minimart = {},

    s_mode_home = "Smart Filter",
    s_rarity_home = "Rare+",
    s_mk_home = false,
    s_blacklist_home = {},
    s_whitelist_home = {},

    wh_url = "",
    wh_stock = false,
    wh_buy = false,
    wh_byte = false,
    wh_min_rarity = "Very Rare+",

    sell_auto = false,
    sell_tiers = { T1 = true, T2 = false, T3 = false, T4 = false },
    sell_cats = { furniture = false, decor = false, kitchen = false, home = false },
    sell_protect_rare = true,
    sell_protect_mk = true,
    sell_keep_qty = 0,

    t_cards = true,
    t_gifts = false,
    t_cat = true,

    b_claim = true,
    b_craft = false,
    b_resume = false,
    b_priority = "Tip% First, Then Others",
    b_priority_items = {},

    p_hide_npcs = false,
    p_hide_traffic = false,
    p_hide_other_lots = false,
    p_kill_fx_loops = false,
    p_extreme_afk = false,
    f_autosave = true,
    f_autosave_min = 5,
    f_clean_popups = true,
    f_alert_chime = false,
    ui_mini_hud = true,
    wh_summary = false,
    wh_summary_min = 60,
}

local function cloneValue(val)
    if type(val) ~= "table" then
        return val
    end
    local copy = {}
    for k, v in pairs(val) do
        copy[k] = v
    end
    return copy
end

Config.State = {}
for k, v in pairs(Config.Defaults) do
    Config.State[k] = cloneValue(v)
end

function Config.set(key, value)
    Config.State[key] = value
end

function Config.get(key)
    return Config.State[key]
end

return Config
