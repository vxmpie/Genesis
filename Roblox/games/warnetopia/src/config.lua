-- ================= SERVICES =================
local HttpService = game:GetService("HttpService")

-- ================= CONFIG MODULE =================
local Config = {}
local CONFIG_FILE = "Genesis_Warnetopia_Config.json"

Config.Defaults = {
    pause_all = false,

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
    s_select_all = true,
    s_mode = "Rare / Town-Exclusive Only",
    s_tiers = { T1 = true, T2 = true, T3 = true, T4 = true },
    s_rarities = { Common = true, Rare = true, ["Very Rare"] = true, Exclusive = true },
    s_mahakarya_only = false,
    s_whitelist = {},
    s_computer = true,
    s_furniture = true,
    s_decor = true,
    s_kitchen = false,
    s_minimart = false,
    s_home = true,

    t_cards = true,
    t_gifts = true,
    t_cat = true,

    b_claim = true,
    b_craft = false,
    b_resume = false,

    ui_watermark = true,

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

function Config.save()
    if not writefile then
        return false
    end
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
    if not (isfile and readfile and isfile(CONFIG_FILE)) then
        return false
    end
    local ok, decoded = pcall(function()
        return HttpService:JSONDecode(readfile(CONFIG_FILE))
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
