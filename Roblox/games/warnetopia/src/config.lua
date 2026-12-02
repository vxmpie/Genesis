-- ================= SERVICES =================
local HttpService = game:GetService("HttpService")

-- ================= CONFIG MODULE =================
local Config = {}
local HUB_DIR = "GenesisHub"
local CONFIG_DIR = "GenesisHub/Warnetopia"
local CONFIG_FILE = CONFIG_DIR .. "/config.json"
local LEGACY_CONFIG_FILE = "Genesis_Warnetopia_Config.json"

Config.Defaults = {
    pause_all = false,

    m_cafe = "Walk (Pathfind)",
    m_stores = "Safe Slide (Noclip)",
    m_town = "Safe Slide (Noclip)",
    m_return_cafe = true,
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
    u_build = false,
    u_quality = "Best I Can Afford",
    u_keep = 0,

    s_enabled = false,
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

    sell_auto = false,
    sell_tiers = { T1 = true, T2 = false, T3 = false, T4 = false },
    sell_cats = { furniture = false, decor = false, kitchen = false, home = false },
    sell_protect_rare = true,
    sell_protect_mk = true,
    sell_keep_qty = 0,

    t_cards = true,
    t_gifts = true,
    t_cat = true,

    b_claim = true,
    b_craft = false,
    b_resume = false,

    p_afk = true,
    p_speed = false,
    p_speed_v = 24,
    p_fly = false,
    p_fly_v = 50,
    p_infjump = false,
    p_noclip = false,
    p_lowgfx = false,
    p_render3d = false,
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

local function ensureConfigDir()
    if type(makefolder) ~= "function" then
        return
    end
    pcall(makefolder, HUB_DIR)
    pcall(makefolder, CONFIG_DIR)
end

function Config.save()
    if not writefile then
        return false
    end
    ensureConfigDir()
    local ok, encoded = pcall(function()
        return HttpService:JSONEncode(Config.State)
    end)
    if not ok or not encoded then
        return false
    end
    local writeOk = pcall(function()
        writefile(CONFIG_FILE, encoded)
    end)
    return writeOk
end

function Config.load()
    if not (isfile and readfile) then
        return false
    end
    local targetFile = nil
    if isfile(CONFIG_FILE) then
        targetFile = CONFIG_FILE
    elseif isfile(LEGACY_CONFIG_FILE) then
        targetFile = LEGACY_CONFIG_FILE
    end
    if not targetFile then
        return false
    end
    local ok, decoded = pcall(function()
        return HttpService:JSONDecode(readfile(targetFile))
    end)
    if not ok or type(decoded) ~= "table" then
        return false
    end
    for k, defaultVal in pairs(Config.Defaults) do
        if decoded[k] ~= nil and type(decoded[k]) == type(defaultVal) then
            Config.State[k] = decoded[k]
        end
    end
    return true
end

function Config.reset()
    for k, v in pairs(Config.Defaults) do
        Config.State[k] = cloneValue(v)
    end
    Config.save()
end

return Config
