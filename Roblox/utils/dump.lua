-- --- Standalone Genesis Universal Root Dumper v2 ---
local StarterGui = game:GetService("StarterGui")

local function notify(title, text, duration)
    pcall(function()
        StarterGui:SetCore("SendNotification", {
            Title = title or "GENESIS DUMP v2",
            Text = text or "",
            Duration = duration or 4,
        })
    end)
    print(string.format("[GENESIS DUMP v2] %s: %s", tostring(title), tostring(text)))
end

local function loadUniversalDumper()
    local okReq, mod = pcall(require, "universal_dumper")
    if okReq and type(mod) == "table" and type(mod.runFullDump) == "function" then
        return mod
    end
    local url = "https://raw.githubusercontent.com/vxmpie/Genesis/main/Roblox/utils/universal_dumper.lua?t=" .. tostring(os.time())
    local okGet, body = pcall(function()
        return game:HttpGet(url)
    end)
    if not okGet or type(body) ~= "string" then
        return nil, "Failed to fetch universal_dumper.lua"
    end
    local fn, err = loadstring(body)
    if type(fn) ~= "function" then
        return nil, "Compile error: " .. tostring(err)
    end
    local okRun, res = pcall(fn)
    if not okRun or type(res) ~= "table" then
        return nil, "Runtime error: " .. tostring(res)
    end
    return res
end

local dumper, err = loadUniversalDumper()
if not dumper then
    notify("GENESIS DUMP v2", "Loader failed: " .. tostring(err), 6)
    return
end

local info = dumper.getGameInfo()
notify("GENESIS DUMP v2", "Starting Root-of-Everything dump for: " .. tostring(info.gameName), 4)

local ok, outOrErr = dumper.runFullDump(function(statusMsg)
    print("[GENESIS DUMP v2] " .. tostring(statusMsg))
end)

if ok then
    notify("GENESIS DUMP v2", "Saved 9 JSON files to " .. tostring(outOrErr), 7)
else
    notify("GENESIS DUMP v2", "Dump failed: " .. tostring(outOrErr), 7)
end
