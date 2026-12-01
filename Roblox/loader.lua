-- ================= BOOTSTRAP =================
if not game:IsLoaded() then
    game.Loaded:Wait()
end

local HttpService = game:GetService("HttpService")
local AUTOSTART_FILE = "GenesisHub/autostart.json"

local function shouldAllowTeleportAutoStart()
    if type(isfile) ~= "function" or type(readfile) ~= "function" then
        return false
    end
    local okExists, exists = pcall(isfile, AUTOSTART_FILE)
    if not okExists or not exists then
        return false
    end
    local okRead, raw = pcall(readfile, AUTOSTART_FILE)
    if not okRead or type(raw) ~= "string" or #raw == 0 then
        return false
    end
    local okDec, decoded = pcall(function()
        return HttpService:JSONDecode(raw)
    end)
    if not okDec or type(decoded) ~= "table" then
        return false
    end
    if decoded.mode == "All Games" then
        return true
    end
    if decoded.mode == "This Game" then
        return tonumber(decoded.placeId) == game.PlaceId
    end
    return false
end

if _G.GenesisFromTeleport then
    _G.GenesisFromTeleport = nil
    if not shouldAllowTeleportAutoStart() then
        return
    end
end

-- ================= SINGLETON SESSION GUARD =================
_G.GenesisSessionToken = (_G.GenesisSessionToken or 0) + 1
local myToken = _G.GenesisSessionToken

if type(_G.GenesisUnload) == "function" then
    pcall(_G.GenesisUnload)
end

print("[GENESIS] Initializing Genesis Core...")

pcall(function()
    game:GetService("StarterGui"):SetCore("SendNotification", {
        Title = "GENESIS",
        Text = "Loading Genesis Hub...",
        Duration = 3,
    })
end)

-- ================= RECONNECT MODULE =================
local UTILS_URL = "https://raw.githubusercontent.com/vxmpie/Genesis/main/Roblox/utils/reconnect.lua"
task.spawn(function()
    pcall(function()
        local recCode = game:HttpGet(UTILS_URL .. "?t=" .. tostring(os.time()) .. "_" .. tostring(math.random(1000, 9999)))
        if _G.GenesisSessionToken ~= myToken then
            return
        end
        local recFn = loadstring(recCode)
        if recFn then
            local recMod = recFn()
            if recMod and recMod.Start then
                recMod.Start()
            end
        end
    end)
end)

-- ================= GAME DISPATCH =================
local BASE = "https://raw.githubusercontent.com/vxmpie/Genesis/main/Roblox/games/"

local games = {
    [9640154] = "storage_hunter/main.lua",
    [98800969324557] = "storage_hunter/main.lua",
    [113290951185459] = "anime_dice/main.lua",
    [10708913337] = "anime_dice/main.lua",
    [106267220422944] = "warnetopia/main.lua",
    [10774759040] = "warnetopia/main.lua",
}

local file = games[game.PlaceId] or games[game.GameId] or games[game.CreatorId]

if file then
    local url = BASE .. file .. "?t=" .. tostring(os.time()) .. "_" .. tostring(math.random(1000, 9999))
    local code = game:HttpGet(url)
    if _G.GenesisSessionToken ~= myToken then
        return
    end
    local fn = loadstring(code)
    if fn then
        fn()
    end
else
    warn("[GENESIS] Game not supported! PlaceId:", game.PlaceId, "GameId:", game.GameId)
    pcall(function()
        game:GetService("StarterGui"):SetCore("SendNotification", {
            Title = "GENESIS",
            Text = "Game not supported (" .. tostring(game.PlaceId) .. ")",
            Duration = 5,
        })
    end)
end
