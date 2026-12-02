-- ================= SINGLETON SESSION GUARD =================
_G.GenesisSessionToken = (_G.GenesisSessionToken or 0) + 1
local sessionToken = _G.GenesisSessionToken

if type(_G.GenesisUnload) == "function" then
    pcall(_G.GenesisUnload)
end

-- ================= REMOTE MODULE LOADER =================
local BASE_UTILS = "https://raw.githubusercontent.com/vxmpie/Genesis/main/Roblox/utils/"

local function loadRemoteModule(filename)
    local url = BASE_UTILS .. filename .. "?t=" .. tostring(os.time()) .. "_" .. tostring(math.random(1000, 9999))
    local okGet, body = pcall(function()
        return game:HttpGet(url)
    end)
    if not okGet or type(body) ~= "string" or #body == 0 then
        return nil
    end
    local fn = loadstring(body)
    if not fn then
        return nil
    end
    local okRun, mod = pcall(fn)
    if not okRun then
        return nil
    end
    return mod
end

local UIHub = loadRemoteModule("ui_hub.lua")
local UniversalDumper = loadRemoteModule("universal_dumper.lua")
local UniversalTab = loadRemoteModule("universal_tab.lua")

if _G.GenesisSessionToken ~= sessionToken then
    return
end

if type(UIHub) ~= "table" or type(UniversalTab) ~= "table" then
    warn("[GENESIS] Failed to load Universal Hub modules")
    return
end

-- ================= TEARDOWN =================
local hub = nil
local universalCtrl = nil

local function unload()
    if universalCtrl and type(universalCtrl.destroy) == "function" then
        pcall(function()
            universalCtrl:destroy()
        end)
    end
    universalCtrl = nil

    if hub and type(hub.destroy) == "function" then
        pcall(function()
            hub:destroy()
        end)
    end
    hub = nil

    if _G.GenesisUnload == unload then
        _G.GenesisUnload = nil
    end
end

_G.GenesisUnload = unload

-- ================= BOOTSTRAP =================
local info = (type(UniversalDumper) == "table" and type(UniversalDumper.getGameInfo) == "function")
    and UniversalDumper.getGameInfo()
    or { gameName = "Place " .. tostring(game.PlaceId) }

hub = UIHub.create({
    title = "GENESIS",
    footer = "Universal Hub - " .. tostring(info.gameName),
    folder = "GenesisHub",
    subFolder = "Universal",
    onUnload = unload,
})

if _G.GenesisSessionToken ~= sessionToken then
    pcall(unload)
    return
end

if hub and not hub.isFallback then
    universalCtrl = UniversalTab.attach(hub, {
        dumper = UniversalDumper,
    })
    hub:attachSettingsTab({
        folder = "GenesisHub",
        subFolder = "Universal",
        onUnload = unload,
    })
    hub:notify("GENESIS", "Universal Hub loaded for " .. tostring(info.gameName), 4, "globe")
end
