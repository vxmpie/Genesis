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

local function resolveLatestCommitSha()
    if type(_G.GenesisReloadCommit) == "string" and string.match(_G.GenesisReloadCommit, "^[0-9a-fA-F]+$") and #_G.GenesisReloadCommit >= 7 then
        local pinned = _G.GenesisReloadCommit
        _G.GenesisReloadCommit = nil
        return pinned
    end
    local apiUrl = "https://api.github.com/repos/vxmpie/Genesis/commits/main?t=" .. tostring(os.time()) .. "_" .. tostring(math.random(1000, 9999))
    local reqFn = (type(request) == "function" and request)
        or (type(http_request) == "function" and http_request)
        or (syn and type(syn.request) == "function" and syn.request)
        or (http and type(http.request) == "function" and http.request)
    local rawBody = nil
    if type(reqFn) == "function" then
        local okReq, res = pcall(reqFn, {
            Url = apiUrl,
            Method = "GET",
            Headers = {
                ["User-Agent"] = "GenesisHub",
                ["Accept"] = "application/vnd.github+json",
            },
        })
        if okReq and type(res) == "table" and tonumber(res.StatusCode) == 200 and type(res.Body) == "string" then
            rawBody = res.Body
        end
    end
    if not rawBody then
        local okGet, body = pcall(function()
            return game:HttpGet(apiUrl)
        end)
        if okGet and type(body) == "string" then
            rawBody = body
        end
    end
    if type(rawBody) == "string" and #rawBody > 0 then
        local okDec, decoded = pcall(function()
            return HttpService:JSONDecode(rawBody)
        end)
        local sha = (okDec and type(decoded) == "table" and type(decoded.sha) == "string") and decoded.sha or nil
        if sha and string.match(sha, "^[0-9a-fA-F]+$") and #sha >= 7 then
            return sha
        end
    end
    return nil
end

local function fetchAndCompile(primaryUrl, fallbackUrl, cachePath, extraUrls)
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

    local urls = {}
    if type(extraUrls) == "table" then
        for _, u in ipairs(extraUrls) do
            if type(u) == "string" and #u > 0 then
                table.insert(urls, { url = u, attempts = 2 })
            end
        end
    end
    if type(primaryUrl) == "string" and #primaryUrl > 0 then
        table.insert(urls, { url = primaryUrl, attempts = 3 })
    end
    if type(fallbackUrl) == "string" and #fallbackUrl > 0 then
        table.insert(urls, { url = fallbackUrl, attempts = 2 })
    end

    for _, entry in ipairs(urls) do
        local fn, err, superseded = tryUrl(entry.url, entry.attempts)
        if superseded then
            return nil, "Superseded", false
        end
        if type(fn) == "function" then
            return fn, nil, false
        end
        lastErr = err or lastErr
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

local latestSha = resolveLatestCommitSha()
if _G.GenesisLoaderToken ~= myToken then
    return
end

-- ================= RECONNECT MODULE =================
local UTILS_URL = latestSha
    and ("https://raw.githubusercontent.com/vxmpie/Genesis/" .. latestSha .. "/Roblox/utils/reconnect.lua")
    or "https://raw.githubusercontent.com/vxmpie/Genesis/main/Roblox/utils/reconnect.lua"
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
                if type(_G.GenesisReconnectStop) == "function" then
                    pcall(_G.GenesisReconnectStop)
                end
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

local pinnedUrls = nil
if latestSha then
    pinnedUrls = {
        "https://raw.githubusercontent.com/vxmpie/Genesis/" .. latestSha .. "/Roblox/games/" .. file,
        "https://cdn.jsdelivr.net/gh/vxmpie/Genesis@" .. latestSha .. "/Roblox/games/" .. file,
    }
end

local fn, loadErr, usedCache = fetchAndCompile(BASE .. file, CDN_BASE .. file, cachePath, pinnedUrls)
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
