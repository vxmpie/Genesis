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

-- ================= SINGLETON LOADER GUARD =================
_G.GenesisLoaderToken = (_G.GenesisLoaderToken or 0) + 1
local myToken = _G.GenesisLoaderToken

local StarterGui = game:GetService("StarterGui")

local function notifyLoader(title, text, duration)
    pcall(function()
        StarterGui:SetCore("SendNotification", {
            Title = tostring(title or "GENESIS"),
            Text = tostring(text or ""),
            Duration = tonumber(duration) or 6,
        })
    end)
end

local function ensureCacheDir()
    if type(makefolder) ~= "function" then
        return
    end
    pcall(makefolder, "GenesisHub")
    pcall(makefolder, "GenesisHub/cache")
end

local function fetchAndCompile(primaryUrl, fallbackUrl, cachePath)
    local lastErr = "Unknown error"

    local function tryUrl(baseUrl, attempts)
        for attempt = 1, attempts do
            if _G.GenesisLoaderToken ~= myToken then
                return nil, "Superseded", true
            end
            local sep = string.find(baseUrl, "?", 1, true) and "&" or "?"
            local reqUrl = baseUrl .. sep .. "t=" .. tostring(os.time()) .. "_" .. tostring(math.random(1000, 9999)) .. "_" .. tostring(attempt)
            local ok, body = pcall(function()
                return game:HttpGet(reqUrl)
            end)
            if ok and type(body) == "string" and #body > 128 then
                local fn, compErr = loadstring(body)
                if type(fn) == "function" then
                    if cachePath and type(writefile) == "function" then
                        ensureCacheDir()
                        pcall(writefile, cachePath, body)
                    end
                    return fn, nil, false
                end
                lastErr = "Compile error: " .. tostring(compErr)
            else
                lastErr = "Fetch error: " .. tostring(body)
            end
            if attempt < attempts then
                task.wait(0.4 * attempt)
            end
        end
        return nil, lastErr, false
    end

    local fn, err, superseded = tryUrl(primaryUrl, 3)
    if superseded then
        return nil, "Superseded", false
    end
    if type(fn) == "function" then
        return fn, nil, false
    end

    if type(fallbackUrl) == "string" and #fallbackUrl > 0 then
        local cdnFn, cdnErr, cdnSuperseded = tryUrl(fallbackUrl, 2)
        if cdnSuperseded then
            return nil, "Superseded", false
        end
        if type(cdnFn) == "function" then
            return cdnFn, nil, false
        end
        lastErr = cdnErr or lastErr
    end

    if cachePath and type(isfile) == "function" and type(readfile) == "function" then
        local okExists, exists = pcall(isfile, cachePath)
        if okExists and exists == true then
            local okRead, cachedBody = pcall(readfile, cachePath)
            if okRead and type(cachedBody) == "string" and #cachedBody > 128 then
                local cacheFn, cacheErr = loadstring(cachedBody)
                if type(cacheFn) == "function" then
                    return cacheFn, nil, true
                end
                lastErr = "Cache compile error: " .. tostring(cacheErr)
            end
        end
    end

    return nil, lastErr, false
end

print("[GENESIS] Initializing Genesis Core...")

-- ================= RECONNECT MODULE =================
local UTILS_URL = "https://raw.githubusercontent.com/vxmpie/Genesis/main/Roblox/utils/reconnect.lua"
task.spawn(function()
    pcall(function()
        local recCode = game:HttpGet(UTILS_URL .. "?t=" .. tostring(os.time()) .. "_" .. tostring(math.random(1000, 9999)))
        if _G.GenesisLoaderToken ~= myToken then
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
local CDN_BASE = "https://cdn.jsdelivr.net/gh/vxmpie/Genesis@main/Roblox/games/"

local games = {
    [9640154] = "storage_hunter/main.lua",
    [98800969324557] = "storage_hunter/main.lua",
    [113290951185459] = "anime_dice/main.lua",
    [10708913337] = "anime_dice/main.lua",
    [106267220422944] = "warnetopia/main.lua",
    [10774759040] = "warnetopia/main.lua",
    [2202352383] = "spts/main.lua",
    [767752328] = "spts/main.lua",
}

local file = games[game.PlaceId] or games[game.GameId] or games[game.CreatorId] or "universal/main.lua"
local slug = string.gsub(string.gsub(file, "%.lua$", ""), "/", "_")
local cachePath = "GenesisHub/cache/" .. slug .. ".lua"

local fn, loadErr, usedCache = fetchAndCompile(BASE .. file, CDN_BASE .. file, cachePath)
if _G.GenesisLoaderToken ~= myToken then
    return
end

if type(fn) ~= "function" then
    local msg = "[GENESIS] Loader failed: " .. tostring(loadErr)
    warn(msg)
    notifyLoader("GENESIS Loader Failed", tostring(loadErr), 8)
    return
end

if usedCache then
    warn("[GENESIS] Network unavailable; loaded cached bundle: " .. cachePath)
    notifyLoader("GENESIS Offline Fallback", "Loaded cached bundle (" .. slug .. ")", 5)
end

if type(_G.GenesisUnload) == "function" then
    pcall(_G.GenesisUnload)
end

local okExec, execErr = xpcall(fn, debug.traceback)
if not okExec then
    warn("[GENESIS] Runtime error: " .. tostring(execErr))
    notifyLoader("GENESIS Runtime Error", tostring(execErr), 8)
end
