-- --- Services ---
local CollectionService = game:GetService("CollectionService")
local HttpService = game:GetService("HttpService")
local Lighting = game:GetService("Lighting")
local MarketplaceService = game:GetService("MarketplaceService")
local Players = game:GetService("Players")
local ReplicatedFirst = game:GetService("ReplicatedFirst")
local ReplicatedStorage = game:GetService("ReplicatedStorage")
local StarterGui = game:GetService("StarterGui")
local StarterPack = game:GetService("StarterPack")
local StarterPlayer = game:GetService("StarterPlayer")
local Stats = game:GetService("Stats")
local Teams = game:GetService("Teams")
local Workspace = game:GetService("Workspace")

-- --- Constants ---
local HUB_DIR = "GenesisHub"
local DUMPS_ROOT = "GenesisHub/dumps"
local UPDATE_GUARD_PATH = "GenesisHub/update_guard.json"
local DUMP_SCHEMA_VERSION = "v3"
local DEFAULT_KEEP_VERSIONS = 2
local MAX_FALLBACK_CONSTANTS = 120
local MAX_ATTR_VALUE_ENTRIES = 400
local MAX_MODULE_DEPTH = 8
local MAX_MODULE_ENTRIES = 500
local MAX_MODULE_STR_LEN = 4096
local MAX_SPY_DEPTH = 4
local MAX_SPY_TABLE_ENTRIES = 50
local MAX_SPY_STRING_LEN = 512
local MAX_SAMPLES_PER_REMOTE = 8
local MAX_CALLS_PER_SEC = 30
local MAX_TOTAL_LOGGED = 600

local HIGH_VALUE_WS_KEYWORDS = {
    "map", "zone", "area", "spawn", "monster", "mob", "npc", "quest",
    "shop", "train", "tycoon", "plot", "interact", "drop", "loot",
    "boss", "afk", "safe", "portal", "egg", "pet", "ore", "craft",
}

-- --- Module ---
local UniversalDumper = {}
local LocalPlayer = Players.LocalPlayer

local cachedGameName = nil
local cachedCleanName = nil
local cachedNameFailedAt = 0
local cachedUpdatedIso = ""
local cachedCreatorId = 0
local dumpRunning = false
local lastGuardStatus = nil
local blockBindToClose = false
local namecallHookInstalled = false

local spyEnabled = false
local spyTotalSeen = 0
local spyTotalLogged = 0
local spyC2SCount = 0
local spyS2CCount = 0
local spyRemotes = {}
local spyRateWindowStart = os.clock()
local spyRateWindowCount = 0
local incomingConns = {}

-- --- Helpers ---
local function ensureDir(path)
    if type(makefolder) ~= "function" then
        return
    end
    pcall(makefolder, path)
end

local function safeFullName(inst)
    local ok, res = pcall(function()
        return inst:GetFullName()
    end)
    return ok and res or tostring(inst)
end

local function safeGetAttributes(inst)
    local ok, attrs = pcall(function()
        return inst:GetAttributes()
    end)
    if ok and type(attrs) == "table" and next(attrs) ~= nil then
        return attrs
    end
    return nil
end

local function isRemoteEventLike(inst)
    return inst:IsA("RemoteEvent") or inst:IsA("UnreliableRemoteEvent")
end

local function stripEventTitlePrefixes(rawName)
    local s = tostring(rawName or "")
    local changed = true
    while changed do
        changed = false
        local stripped = string.gsub(s, "^%s*%b[]%s*", "")
        if stripped ~= s then
            s = stripped
            changed = true
        end
        stripped = string.gsub(s, "^%s*%b()%s*", "")
        if stripped ~= s then
            s = stripped
            changed = true
        end
    end
    return s
end

local function readJson(path)
    if type(isfile) ~= "function" or type(readfile) ~= "function" then
        return nil
    end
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
    if okDec and type(decoded) == "table" then
        return decoded
    end
    return nil
end

local function resolveGameNames()
    local fallbackClean = "Place_" .. tostring(game.PlaceId)
    if cachedGameName and cachedCleanName then
        if cachedCleanName ~= fallbackClean or (os.clock() - cachedNameFailedAt) < 30.0 then
            return cachedGameName, cachedCleanName
        end
    end

    local rawName = fallbackClean
    local gotInfo = false
    pcall(function()
        local info = MarketplaceService:GetProductInfo(game.PlaceId)
        if type(info) == "table" then
            if type(info.Name) == "string" and #info.Name > 0 then
                rawName = info.Name
                gotInfo = true
            end
            if type(info.Updated) == "string" then
                cachedUpdatedIso = info.Updated
            end
            if type(info.Creator) == "table" and tonumber(info.Creator.CreatorTargetId) then
                cachedCreatorId = tonumber(info.Creator.CreatorTargetId) or 0
            end
        end
    end)

    local canonical = nil
    local guardCfg = readJson(UPDATE_GUARD_PATH)
    if type(guardCfg) == "table" and type(guardCfg.places) == "table" then
        local placeEntry = guardCfg.places[tostring(game.PlaceId)]
        if type(placeEntry) == "table" then
            local cand = placeEntry.canonicalCleanName or placeEntry.cleanName
            if type(cand) == "string" and #cand > 0 and string.sub(cand, 1, 6) ~= "Place_" then
                canonical = cand
            end
        end
    end

    local clean = canonical
    if not clean then
        clean = stripEventTitlePrefixes(rawName)
        clean = string.gsub(clean, "[^%w_%- ]", "")
        clean = string.gsub(clean, "%s+", "_")
        clean = string.gsub(clean, "_+", "_")
        clean = string.gsub(clean, "^_+", "")
        clean = string.gsub(clean, "_+$", "")
        if #clean == 0 then
            clean = fallbackClean
        end
        if #clean > 48 then
            clean = string.sub(clean, 1, 48)
        end
    end

    cachedGameName = rawName
    cachedCleanName = clean
    if not gotInfo or clean == fallbackClean then
        cachedNameFailedAt = os.clock()
    else
        cachedNameFailedAt = 0
    end
    return cachedGameName, cachedCleanName
end

function UniversalDumper.getGameInfo()
    local rawName, cleanName = resolveGameNames()
    local execName = "Unknown"
    if type(identifyexecutor) == "function" then
        local ok, name = pcall(identifyexecutor)
        if ok and type(name) == "string" and #name > 0 then
            execName = name
        end
    end
    local placeVer = tonumber(game.PlaceVersion) or 0
    local creatorId = tonumber(game.CreatorId) or cachedCreatorId or 0
    return {
        gameName = rawName,
        cleanName = cleanName,
        placeId = game.PlaceId,
        gameId = game.GameId,
        jobId = game.JobId,
        placeVersion = placeVer,
        creatorId = creatorId,
        updatedIso = cachedUpdatedIso,
        executor = execName,
        dumpDir = DUMPS_ROOT .. "/" .. cleanName,
        versionedDumpDir = DUMPS_ROOT .. "/" .. cleanName .. "/v" .. tostring(math.max(0, math.floor(placeVer))),
        dumperVersion = DUMP_SCHEMA_VERSION,
    }
end

function UniversalDumper.getDumpDir()
    local _, cleanName = resolveGameNames()
    ensureDir(HUB_DIR)
    ensureDir(DUMPS_ROOT)
    local dir = DUMPS_ROOT .. "/" .. cleanName
    ensureDir(dir)
    return dir
end

function UniversalDumper.getVersionedDumpDir(placeVersion)
    local ver = math.max(0, math.floor(tonumber(placeVersion) or tonumber(game.PlaceVersion) or 0))
    local baseDir = UniversalDumper.getDumpDir()
    local verDir = baseDir .. "/v" .. tostring(ver)
    ensureDir(verDir)
    return verDir
end

local function fnv1a32(str)
    if type(str) ~= "string" then
        return "00000000"
    end
    local hash = 2166136261
    local bxor = type(bit32) == "table" and bit32.bxor or nil
    local len = #str
    for i = 1, len do
        local b = string.byte(str, i)
        if bxor then
            hash = bxor(hash, b)
        else
            hash = (hash + b * 131) % 4294967296
        end
        local lo = hash % 65536
        local hi = (hash - lo) / 65536
        local pLo = lo * 403
        local pMid = (hi * 403 + lo * 256) % 65536
        hash = (pLo + pMid * 65536) % 4294967296
    end
    return string.format("%08x", hash)
end

local function saveJson(path, tbl)
    if type(writefile) ~= "function" then
        return false, 0
    end
    local okEnc, encoded = pcall(function()
        return HttpService:JSONEncode(tbl)
    end)
    if not okEnc or type(encoded) ~= "string" then
        return false, 0
    end
    local okWrite = pcall(writefile, path, encoded)
    if not okWrite then
        return false, 0
    end
    return true, #encoded
end

local function deepSerialize(val, maxDepth, currentDepth, seen, maxTableEntries, maxStringLen)
    currentDepth = currentDepth or 0
    seen = seen or {}
    local limitDepth = maxDepth or MAX_MODULE_DEPTH
    local limitEntries = maxTableEntries or MAX_MODULE_ENTRIES
    local limitStr = maxStringLen or MAX_MODULE_STR_LEN

    if currentDepth > limitDepth then
        return "<MaxDepthReached>"
    end

    local t = typeof(val)
    if t == "nil" or t == "boolean" then
        return val
    elseif t == "number" then
        if val ~= val then
            return "<NaN>"
        elseif val == math.huge then
            return "<Infinity>"
        elseif val == -math.huge then
            return "<-Infinity>"
        end
        return val
    elseif t == "string" then
        if #val > limitStr then
            return string.sub(val, 1, limitStr) .. "...[truncated]"
        end
        return val
    elseif t == "Vector3" then
        return {
            X = math.floor(val.X * 100) / 100,
            Y = math.floor(val.Y * 100) / 100,
            Z = math.floor(val.Z * 100) / 100,
        }
    elseif t == "Vector2" then
        return {
            X = math.floor(val.X * 100) / 100,
            Y = math.floor(val.Y * 100) / 100,
        }
    elseif t == "CFrame" then
        local p = val.Position
        local lv = val.LookVector
        return {
            Pos = {
                X = math.floor(p.X * 100) / 100,
                Y = math.floor(p.Y * 100) / 100,
                Z = math.floor(p.Z * 100) / 100,
            },
            Look = {
                X = math.floor(lv.X * 100) / 100,
                Y = math.floor(lv.Y * 100) / 100,
                Z = math.floor(lv.Z * 100) / 100,
            },
        }
    elseif t == "Color3" then
        return {
            R = math.floor(val.R * 255),
            G = math.floor(val.G * 255),
            B = math.floor(val.B * 255),
        }
    elseif t == "EnumItem" or t == "UDim2" or t == "UDim" then
        return tostring(val)
    elseif t == "Instance" then
        local instInfo = {
            Name = val.Name,
            Class = val.ClassName,
            Path = safeFullName(val),
        }
        if val:IsA("BasePart") then
            instInfo.Size = {
                X = math.floor(val.Size.X * 10) / 10,
                Y = math.floor(val.Size.Y * 10) / 10,
                Z = math.floor(val.Size.Z * 10) / 10,
            }
            instInfo.Transparency = val.Transparency
            instInfo.CanCollide = val.CanCollide
            instInfo.Material = tostring(val.Material)
        end
        return instInfo
    elseif t == "table" then
        if seen[val] then
            return "<CyclicRef>"
        end
        seen[val] = true
        local clean = {}
        local count = 0
        for k, v in pairs(val) do
            count = count + 1
            if count > limitEntries then
                clean["__truncated__"] = "...more items truncated"
                break
            end
            clean[tostring(k)] = deepSerialize(v, limitDepth, currentDepth + 1, seen, limitEntries, limitStr)
        end
        seen[val] = nil
        return clean
    else
        return tostring(val)
    end
end

local function serializeSpyArgs(...)
    local n = select("#", ...)
    local args = {}
    for i = 1, n do
        args[i] = deepSerialize(select(i, ...), MAX_SPY_DEPTH, 0, {}, MAX_SPY_TABLE_ENTRIES, MAX_SPY_STRING_LEN)
    end
    return args
end

local function recordSpyCall(self, method, direction, isExec, ...)
    spyTotalSeen = spyTotalSeen + 1
    if direction == "S->C" then
        spyS2CCount = spyS2CCount + 1
    else
        spyC2SCount = spyC2SCount + 1
    end

    local path = safeFullName(self)
    local key = direction .. "|" .. path .. "|" .. method
    local entry = spyRemotes[key]
    if not entry then
        entry = {
            name = self.Name,
            className = self.ClassName,
            direction = direction,
            method = method,
            path = path,
            count = 0,
            samples = {},
        }
        spyRemotes[key] = entry
    end
    entry.count = entry.count + 1

    local now = os.clock()
    if now - spyRateWindowStart >= 1 then
        spyRateWindowStart = now
        spyRateWindowCount = 0
    end

    if spyTotalLogged < MAX_TOTAL_LOGGED
        and #entry.samples < MAX_SAMPLES_PER_REMOTE
        and spyRateWindowCount < MAX_CALLS_PER_SEC
    then
        spyRateWindowCount = spyRateWindowCount + 1
        spyTotalLogged = spyTotalLogged + 1
        table.insert(entry.samples, {
            t = math.floor(now * 1000) / 1000,
            direction = direction,
            isExecutor = isExec == true,
            args = serializeSpyArgs(...),
        })
    end
end

-- --- Bidirectional Remote Spy ---
local function disconnectIncomingSpy()
    for _, conn in ipairs(incomingConns) do
        pcall(function()
            conn:Disconnect()
        end)
    end
    incomingConns = {}
end

local function attachIncomingSpy()
    disconnectIncomingSpy()
    local seen = {}
    local function hookRemote(obj)
        if not obj or seen[obj] or not isRemoteEventLike(obj) then
            return
        end
        seen[obj] = true
        local ok, conn = pcall(function()
            return obj.OnClientEvent:Connect(function(...)
                if not spyEnabled or spyTotalLogged >= MAX_TOTAL_LOGGED then
                    return
                end
                recordSpyCall(obj, "OnClientEvent", "S->C", false, ...)
            end)
        end)
        if ok and conn then
            table.insert(incomingConns, conn)
        end
    end

    local roots = { ReplicatedStorage, StarterGui, Players, Workspace }
    for _, root in ipairs(roots) do
        if root then
            for _, obj in ipairs(root:GetDescendants()) do
                if isRemoteEventLike(obj) then
                    hookRemote(obj)
                end
            end
        end
    end
    if type(getnilinstances) == "function" then
        pcall(function()
            for _, obj in ipairs(getnilinstances()) do
                if typeof(obj) == "Instance" and isRemoteEventLike(obj) then
                    hookRemote(obj)
                end
            end
        end)
    end
end

local function ensureNamecallHook()
    local state = _G.GenesisDumperNamecallState
    if type(state) ~= "table" then
        state = {
            installed = false,
            delegate = nil,
        }
        _G.GenesisDumperNamecallState = state
    end

    state.delegate = function(self, method, oldNamecall, ...)
        if blockBindToClose and self == game and (method == "BindToClose" or method == "bindToClose") then
            return true, nil
        end

        if not spyEnabled or spyTotalLogged >= MAX_TOTAL_LOGGED then
            return false, nil
        end

        if (method == "FireServer" or method == "InvokeServer") and typeof(self) == "Instance" then
            local isEvent = (method == "FireServer" and isRemoteEventLike(self))
            local isFunc = (method == "InvokeServer" and self:IsA("RemoteFunction"))
            if isEvent or isFunc then
                local isExec = false
                if type(checkcaller) == "function" then
                    local okCaller, res = pcall(checkcaller)
                    if okCaller then
                        isExec = res == true
                    end
                end
                recordSpyCall(self, method, "C->S", isExec, ...)
            end
        end

        return false, nil
    end

    if state.installed == true then
        namecallHookInstalled = true
        return true
    end
    if type(hookmetamethod) ~= "function" or type(newcclosure) ~= "function" or type(getnamecallmethod) ~= "function" then
        return false
    end

    local ok = pcall(function()
        local oldNamecall
        oldNamecall = hookmetamethod(game, "__namecall", newcclosure(function(self, ...)
            local method = getnamecallmethod()
            local curState = _G.GenesisDumperNamecallState
            local delegate = type(curState) == "table" and curState.delegate or nil
            if type(delegate) == "function" then
                local blocked, retVal = delegate(self, method, oldNamecall, ...)
                if blocked == true then
                    return retVal
                end
            end
            return oldNamecall(self, ...)
        end))
    end)

    if ok then
        state.installed = true
        namecallHookInstalled = true
    end
    return ok
end

function UniversalDumper.setSpyEnabled(enabled)
    local want = enabled == true
    if want then
        if not ensureNamecallHook() then
            spyEnabled = false
            disconnectIncomingSpy()
            return false, "hookmetamethod unavailable"
        end
        spyEnabled = true
        attachIncomingSpy()
        return true, string.format("Bidirectional Spy active (%d S->C hooks)", #incomingConns)
    end
    spyEnabled = false
    disconnectIncomingSpy()
    return true, "Remote Spy paused"
end

function UniversalDumper.isSpyEnabled()
    return spyEnabled
end

function UniversalDumper.getSpyStats()
    local unique = 0
    for _ in pairs(spyRemotes) do
        unique = unique + 1
    end
    return {
        enabled = spyEnabled,
        seen = spyTotalSeen,
        logged = spyTotalLogged,
        c2s = spyC2SCount,
        s2c = spyS2CCount,
        unique = unique,
        incomingHooks = #incomingConns,
    }
end

function UniversalDumper.clearSpy()
    spyTotalSeen = 0
    spyTotalLogged = 0
    spyC2SCount = 0
    spyS2CCount = 0
    spyRemotes = {}
end

function UniversalDumper.flushSpy(targetDir)
    local dir = (type(targetDir) == "string" and #targetDir > 0) and targetDir or UniversalDumper.getDumpDir()
    local info = UniversalDumper.getGameInfo()
    local outPath = dir .. "/RemoteSpy.json"
    local ok, bytes = saveJson(outPath, {
        gameName = info.gameName,
        placeId = info.placeId,
        gameId = info.gameId,
        jobId = info.jobId,
        capturedAt = os.time(),
        enabled = spyEnabled,
        totalSeen = spyTotalSeen,
        totalLogged = spyTotalLogged,
        c2sCount = spyC2SCount,
        s2cCount = spyS2CCount,
        remotes = spyRemotes,
    })
    return ok, outPath, bytes
end

-- --- Client Container Collector ---
local function getClientRoots()
    local roots = {
        ReplicatedStorage,
        ReplicatedFirst,
        StarterPlayer,
        StarterPack,
        StarterGui,
    }
    if LocalPlayer then
        local ps = LocalPlayer:FindFirstChild("PlayerScripts")
        local bp = LocalPlayer:FindFirstChild("Backpack")
        local pg = LocalPlayer:FindFirstChild("PlayerGui")
        if ps then
            table.insert(roots, ps)
        end
        if bp then
            table.insert(roots, bp)
        end
        if pg then
            table.insert(roots, pg)
        end
        if LocalPlayer.Character then
            table.insert(roots, LocalPlayer.Character)
        end
    end
    return roots
end

-- --- Stage 1: Remotes ---
local function collectRemotes()
    local remotesTree = {}
    local remoteCount = 0
    local seen = {}

    local function inspectRemote(obj)
        if not obj or seen[obj] then
            return
        end
        if obj:IsA("RemoteEvent")
            or obj:IsA("UnreliableRemoteEvent")
            or obj:IsA("RemoteFunction")
            or obj:IsA("BindableEvent")
            or obj:IsA("BindableFunction")
        then
            seen[obj] = true
            remoteCount = remoteCount + 1
            local category = (obj.Parent and obj.Parent.Name) or "NilParent"
            remotesTree[category] = remotesTree[category] or {}
            table.insert(remotesTree[category], {
                Name = obj.Name,
                Type = obj.ClassName,
                Path = safeFullName(obj),
                Attributes = safeGetAttributes(obj),
            })
        end
    end

    local services = { ReplicatedStorage, ReplicatedFirst, StarterGui, StarterPack, StarterPlayer, Players, Workspace }
    for _, svc in ipairs(services) do
        if svc then
            for _, obj in ipairs(svc:GetDescendants()) do
                inspectRemote(obj)
            end
        end
    end
    if type(getnilinstances) == "function" then
        pcall(function()
            for _, obj in ipairs(getnilinstances()) do
                if typeof(obj) == "Instance" then
                    inspectRemote(obj)
                end
            end
        end)
    end
    return remotesTree, remoteCount
end

-- --- Stage 2: Deep Modules ---
local function getThreadIdentity()
    local getter = getthreadidentity or getidentity or get_thread_identity or (syn and syn.get_thread_identity)
    if type(getter) == "function" then
        local okId, id = pcall(getter)
        if okId and type(id) == "number" then
            return id
        end
    end
    return nil
end

local function restoreThreadIdentity(prevId)
    local setter = setthreadidentity or setidentity or set_thread_identity or (syn and syn.set_thread_identity)
    if type(setter) ~= "function" then
        return
    end
    local target = math.max(prevId or 8, 8)
    if pcall(setter, target) then
        return
    end
    if prevId and prevId ~= target and pcall(setter, prevId) then
        return
    end
    pcall(setter, 8)
end

local function isServerOnlyModule(modScript)
    local lowerPath = string.lower(safeFullName(modScript))
    local lowerName = string.lower(modScript.Name)
    return string.find(lowerPath, "serverscriptservice", 1, true) ~= nil
        or string.find(lowerPath, "serverstorage", 1, true) ~= nil
        or string.find(lowerPath, "datastore", 1, true) ~= nil
        or string.find(lowerName, "datastore", 1, true) ~= nil
        or string.find(lowerName, "bindtoclose", 1, true) ~= nil
end

local function isUnsafeClientModule(modScript)
    local lowerPath = string.lower(safeFullName(modScript))
    return string.match(lowerPath, "^starterplayer%.") ~= nil
        or string.match(lowerPath, "^starterpack%.") ~= nil
        or string.match(lowerPath, "^startergui%.") ~= nil
        or string.find(lowerPath, "playermodule", 1, true) ~= nil
end

local function safeRequireModule(modScript)
    if isServerOnlyModule(modScript) then
        return false, "<Skipped_ServerOnlyModule>"
    end
    if isUnsafeClientModule(modScript) then
        return false, "<Skipped_UnsafeClientModule>"
    end
    local outerPrevId = getThreadIdentity()
    local result = nil
    local finished = false
    local err = nil

    local th = task.spawn(function()
        local prevId = getThreadIdentity()
        local ok, res = pcall(function()
            return require(modScript)
        end)
        restoreThreadIdentity(prevId)
        if ok then
            result = res
        else
            err = res
        end
        finished = true
    end)

    local t0 = os.clock()
    while not finished and (os.clock() - t0 < 0.25) do
        task.wait(0.01)
    end

    if not finished then
        pcall(task.cancel, th)
        restoreThreadIdentity(outerPrevId)
        return false, "<TimedOut>"
    end
    restoreThreadIdentity(outerPrevId)
    if err then
        return false, tostring(err)
    end
    return true, result
end

local function collectModules()
    local candidates = {}
    local seen = {}
    local function addMod(obj)
        if typeof(obj) == "Instance" and obj:IsA("ModuleScript") and not seen[obj] then
            seen[obj] = true
            table.insert(candidates, obj)
        end
    end

    for _, root in ipairs(getClientRoots()) do
        for _, obj in ipairs(root:GetDescendants()) do
            addMod(obj)
        end
    end
    if type(getloadedmodules) == "function" then
        pcall(function()
            for _, mod in ipairs(getloadedmodules()) do
                addMod(mod)
            end
        end)
    end
    if type(getnilinstances) == "function" then
        pcall(function()
            for _, obj in ipairs(getnilinstances()) do
                addMod(obj)
            end
        end)
    end

    local allModules = {}
    local extracted = 0
    for idx, mod in ipairs(candidates) do
        local modPath = safeFullName(mod)
        local key = allModules[mod.Name] == nil and mod.Name or modPath
        local okReq, res = safeRequireModule(mod)
        if okReq and res ~= nil then
            extracted = extracted + 1
            if type(res) == "table" then
                allModules[key] = {
                    Path = modPath,
                    Type = "table",
                    Data = deepSerialize(res, MAX_MODULE_DEPTH, 0, {}, MAX_MODULE_ENTRIES, MAX_MODULE_STR_LEN),
                }
            else
                allModules[key] = {
                    Path = modPath,
                    Type = typeof(res),
                    Value = tostring(res),
                }
            end
        elseif not okReq and res == "<Skipped_ServerOnlyModule>" then
            allModules[key] = {
                Path = modPath,
                Type = "ServerModule_Skipped",
            }
        elseif not okReq and res == "<Skipped_UnsafeClientModule>" then
            allModules[key] = {
                Path = modPath,
                Type = "ClientModule_Skipped",
            }
        end
        if idx % 12 == 0 then
            task.wait()
        end
    end
    return allModules, extracted
end

-- --- Stage 3: Runtime Globals & Player Data ---
local function dumpValueTree(inst, depth)
    depth = depth or 0
    if depth > 4 then
        return nil
    end
    local node = {
        Class = inst.ClassName,
        Attributes = safeGetAttributes(inst),
    }
    if inst:IsA("ValueBase") then
        local okVal, v = pcall(function()
            return inst.Value
        end)
        if okVal then
            node.Value = deepSerialize(v, 3, 0, {}, 50, 256)
        end
    end
    local children = inst:GetChildren()
    if #children > 0 and depth < 4 then
        local sub = {}
        for _, child in ipairs(children) do
            if child:IsA("Folder") or child:IsA("Configuration") or child:IsA("ValueBase") then
                sub[child.Name] = dumpValueTree(child, depth + 1)
            end
        end
        if next(sub) ~= nil then
            node.Children = sub
        end
    end
    return node
end

local function collectRuntimeGlobals()
    local out = {
        renv_G = {},
        renv_shared = {},
        localPlayer = {},
        environment = {},
        collectionTags = {},
    }

    if type(getrenv) == "function" then
        pcall(function()
            local renv = getrenv()
            if type(renv) == "table" and type(renv._G) == "table" then
                for k, v in pairs(renv._G) do
                    local ks = tostring(k)
                    if string.sub(ks, 1, 7) ~= "Genesis" then
                        out.renv_G[ks] = deepSerialize(v, MAX_MODULE_DEPTH, 0, {}, MAX_MODULE_ENTRIES, MAX_MODULE_STR_LEN)
                    end
                end
                local cpd = renv._G.ClientPlrData
                if type(cpd) == "table" and type(getrawmetatable) == "function" then
                    local okMt, mt = pcall(getrawmetatable, cpd)
                    if okMt and type(mt) == "table" then
                        out.clientPlrDataHasMeta = true
                        if type(mt.__index) == "table" then
                            local idxKeys = {}
                            for mk, _ in pairs(mt.__index) do
                                table.insert(idxKeys, tostring(mk))
                                if #idxKeys >= 64 then
                                    break
                                end
                            end
                            table.sort(idxKeys)
                            out.clientPlrDataMetaIndexKeys = idxKeys
                        end
                    end
                end
            end
            if type(renv) == "table" and type(renv.shared) == "table" then
                for k, v in pairs(renv.shared) do
                    local ks = tostring(k)
                    if string.sub(ks, 1, 7) ~= "Genesis" then
                        out.renv_shared[ks] = deepSerialize(v, 6, 0, {}, 300, 2048)
                    end
                end
            end
        end)
    end

    if LocalPlayer then
        local lpData = {
            Name = LocalPlayer.Name,
            UserId = LocalPlayer.UserId,
            Team = LocalPlayer.Team and LocalPlayer.Team.Name or nil,
            Attributes = safeGetAttributes(LocalPlayer),
            Containers = {},
        }
        for _, child in ipairs(LocalPlayer:GetChildren()) do
            if child:IsA("Folder") or child:IsA("Configuration") or child:IsA("ValueBase") then
                lpData.Containers[child.Name] = dumpValueTree(child, 0)
            end
        end
        out.localPlayer = lpData
    end

    local teamList = {}
    pcall(function()
        for _, t in ipairs(Teams:GetTeams()) do
            table.insert(teamList, { Name = t.Name, Color = tostring(t.TeamColor) })
        end
    end)

    out.environment = {
        StreamingEnabled = Workspace.StreamingEnabled,
        Gravity = Workspace.Gravity,
        ClockTime = Lighting.ClockTime,
        Brightness = Lighting.Brightness,
        GlobalShadows = Lighting.GlobalShadows,
        Teams = teamList,
    }

    pcall(function()
        local allTags = CollectionService:GetAllTags()
        if type(allTags) == "table" then
            for _, tagName in ipairs(allTags) do
                local tagged = CollectionService:GetTagged(tagName)
                local samples = {}
                for i = 1, math.min(5, #tagged) do
                    table.insert(samples, safeFullName(tagged[i]))
                end
                out.collectionTags[tagName] = {
                    count = #tagged,
                    samples = samples,
                }
            end
        end
    end)

    return out
end

-- --- Stage 4: Tools & Character ---
local function collectToolsAndChar(decompiledSeen)
    local out = {
        Backpack = {},
        Character = {},
        StarterPack = {},
        StarterCharacterScripts = {},
    }
    local canDecompile = type(decompile) == "function"

    local function inspectContainer(container, bucket)
        if not container then
            return
        end
        for _, child in ipairs(container:GetChildren()) do
            if child:IsA("Tool") or child:IsA("HopperBin") or child:IsA("LocalScript") or child:IsA("ModuleScript") then
                local entry = {
                    Name = child.Name,
                    Class = child.ClassName,
                    Path = safeFullName(child),
                    Attributes = safeGetAttributes(child),
                    Children = {},
                }
                for _, sub in ipairs(child:GetChildren()) do
                    table.insert(entry.Children, {
                        Name = sub.Name,
                        Class = sub.ClassName,
                        Attributes = safeGetAttributes(sub),
                    })
                end
                if canDecompile and (child:IsA("LocalScript") or child:IsA("ModuleScript")) then
                    local okDec, src = pcall(decompile, child)
                    if okDec and type(src) == "string" then
                        entry.Source = src
                        if type(decompiledSeen) == "table" then
                            decompiledSeen[entry.Path] = true
                        end
                    end
                end
                table.insert(bucket, entry)
            end
        end
    end

    if LocalPlayer then
        inspectContainer(LocalPlayer:FindFirstChild("Backpack"), out.Backpack)
        inspectContainer(LocalPlayer.Character, out.Character)
    end
    inspectContainer(StarterPack, out.StarterPack)
    inspectContainer(StarterPlayer:FindFirstChild("StarterCharacterScripts"), out.StarterCharacterScripts)
    return out
end

-- --- Stage 5: Smart Deep Workspace ---
local function isHighValueWsName(name)
    local lower = string.lower(tostring(name or ""))
    for _, kw in ipairs(HIGH_VALUE_WS_KEYWORDS) do
        if string.find(lower, kw, 1, true) then
            return true
        end
    end
    return false
end

local function inspectWorkspaceNode(inst, depth, maxD)
    depth = depth or 0
    local limitD = maxD or 5
    if depth == 0 and isHighValueWsName(inst.Name) then
        limitD = 8
    elseif limitD < 8 and isHighValueWsName(inst.Name) then
        limitD = 8
    end

    if depth > limitD then
        return { Name = inst.Name, Class = inst.ClassName }
    end

    local node = {
        Name = inst.Name,
        Class = inst.ClassName,
        Attributes = safeGetAttributes(inst),
    }

    local tags = CollectionService:GetTags(inst)
    if tags and #tags > 0 then
        node.Tags = tags
    end

    if inst:IsA("BasePart") then
        node.Position = {
            X = math.floor(inst.Position.X * 100) / 100,
            Y = math.floor(inst.Position.Y * 100) / 100,
            Z = math.floor(inst.Position.Z * 100) / 100,
        }
        node.Size = {
            X = math.floor(inst.Size.X * 100) / 100,
            Y = math.floor(inst.Size.Y * 100) / 100,
            Z = math.floor(inst.Size.Z * 100) / 100,
        }
        node.Transparency = inst.Transparency
        node.CanCollide = inst.CanCollide
        node.Material = tostring(inst.Material)
    elseif inst:IsA("Model") then
        local pp = inst.PrimaryPart or inst:FindFirstChild("HumanoidRootPart") or inst:FindFirstChild("Torso")
        if pp and pp:IsA("BasePart") then
            node.Position = {
                X = math.floor(pp.Position.X * 100) / 100,
                Y = math.floor(pp.Position.Y * 100) / 100,
                Z = math.floor(pp.Position.Z * 100) / 100,
            }
        end
        local hum = inst:FindFirstChildOfClass("Humanoid")
        if hum then
            node.Humanoid = {
                DisplayName = hum.DisplayName,
                Health = hum.Health,
                MaxHealth = hum.MaxHealth,
                WalkSpeed = hum.WalkSpeed,
            }
        end
    elseif inst:IsA("ValueBase") then
        local okVal, v = pcall(function()
            return inst.Value
        end)
        if okVal then
            node.Value = deepSerialize(v, 2, 0, {}, 20, 256)
        end
    elseif inst:IsA("BillboardGui") or inst:IsA("SurfaceGui") then
        local texts = {}
        for _, lbl in ipairs(inst:GetDescendants()) do
            if lbl:IsA("TextLabel") and lbl.Text and #lbl.Text > 0 then
                table.insert(texts, string.sub(lbl.Text, 1, 160))
            end
        end
        if #texts > 0 then
            node.Texts = texts
        end
    end

    local prompt = inst:FindFirstChildOfClass("ProximityPrompt")
    if prompt then
        node.Prompt = {
            Action = prompt.ActionText,
            Object = prompt.ObjectText,
            HoldDuration = prompt.HoldDuration,
            MaxDistance = prompt.MaxActivationDistance,
        }
    end
    local clickDet = inst:FindFirstChildOfClass("ClickDetector")
    if clickDet then
        node.ClickDetector = { MaxActivationDistance = clickDet.MaxActivationDistance }
    end
    if inst:FindFirstChildOfClass("TouchTransmitter") then
        node.HasTouchInterest = true
    end

    local children = inst:GetChildren()
    if #children > 0 and depth < limitD then
        node.Children = {}
        local visualCount = 0
        for idx, child in ipairs(children) do
            if idx > 120 then
                table.insert(node.Children, { Name = "...truncated " .. tostring(#children - 120) .. " children" })
                break
            end
            local isVisualLeaf = (child:IsA("MeshPart") or child:IsA("UnionOperation") or child:IsA("Part"))
                and #child:GetChildren() == 0
                and safeGetAttributes(child) == nil
                and not isHighValueWsName(child.Name)
            if isVisualLeaf then
                visualCount = visualCount + 1
                if visualCount <= 25 then
                    table.insert(node.Children, inspectWorkspaceNode(child, depth + 1, limitD))
                elseif visualCount == 26 then
                    table.insert(node.Children, { Name = "...visual leaves capped" })
                end
            else
                table.insert(node.Children, inspectWorkspaceNode(child, depth + 1, limitD))
            end
        end
    end

    return node
end

local function collectWorkspace()
    local wsTree = {}
    for _, child in ipairs(Workspace:GetChildren()) do
        if child ~= (LocalPlayer and LocalPlayer.Character) and child.Name ~= "Camera" and child.Name ~= "Terrain" then
            wsTree[child.Name] = inspectWorkspaceNode(child, 0, 5)
        end
    end
    return wsTree
end

-- --- Stage 6: Full PlayerGui ---
local function collectPlayerGui()
    local guiTree = {}
    local pg = LocalPlayer and LocalPlayer:FindFirstChild("PlayerGui")
    if not pg then
        return guiTree
    end
    for _, screen in ipairs(pg:GetChildren()) do
        if screen:IsA("ScreenGui") and not string.find(screen.Name, "Genesis", 1, true) then
            local elements = {}
            for _, desc in ipairs(screen:GetDescendants()) do
                local attrs = safeGetAttributes(desc)
                local keep = desc:IsA("GuiButton")
                    or desc:IsA("TextBox")
                    or desc:IsA("TextLabel")
                    or desc:IsA("ValueBase")
                    or (desc:IsA("Frame") and attrs ~= nil)
                if keep then
                    local elem = {
                        Name = desc.Name,
                        Class = desc.ClassName,
                        Path = safeFullName(desc),
                        Attributes = attrs,
                    }
                    if desc:IsA("GuiObject") then
                        elem.Visible = desc.Visible
                    end
                    if desc:IsA("TextLabel") or desc:IsA("TextButton") or desc:IsA("TextBox") then
                        local txt = tostring(desc.Text or "")
                        if #txt > 0 then
                            elem.Text = #txt > 256 and (string.sub(txt, 1, 256) .. "...[truncated]") or txt
                        end
                    elseif desc:IsA("ValueBase") then
                        local okVal, v = pcall(function()
                            return desc.Value
                        end)
                        if okVal then
                            elem.Value = deepSerialize(v, 2, 0, {}, 20, 256)
                        end
                    end
                    table.insert(elements, elem)
                end
            end
            guiTree[screen.Name] = {
                Enabled = screen.Enabled,
                ElementsCount = #elements,
                Elements = elements,
            }
        end
    end
    return guiTree
end

-- --- Stage 7: Universal Client Decompiler & Blind-Spot Capture ---
local function extractFallbackConstants(inst)
    if type(getscriptclosure) ~= "function" then
        return nil
    end
    local getConstsFn = (type(debug) == "table" and type(debug.getconstants) == "function" and debug.getconstants)
        or (type(getconstants) == "function" and getconstants)
        or nil
    if not getConstsFn then
        return nil
    end
    local okClosure, closure = pcall(getscriptclosure, inst)
    if not okClosure or type(closure) ~= "function" then
        return nil
    end
    local okConsts, consts = pcall(getConstsFn, closure)
    if not okConsts or type(consts) ~= "table" then
        return nil
    end
    local seen = {}
    local out = {}
    for _, val in pairs(consts) do
        local t = type(val)
        if t == "string" or t == "number" then
            local key = t .. ":" .. tostring(val)
            if not seen[key] then
                seen[key] = true
                local s = t == "string" and string.sub(val, 1, 200) or val
                table.insert(out, s)
                if #out >= MAX_FALLBACK_CONSTANTS then
                    break
                end
            end
        end
    end
    return #out > 0 and out or nil
end

local function getOtherPlayerNamesSet()
    local set = {}
    for _, plr in ipairs(Players:GetPlayers()) do
        if plr ~= LocalPlayer and type(plr.Name) == "string" and #plr.Name > 0 then
            set[plr.Name] = true
        end
    end
    return set
end

local function isNoisyScriptPath(path, otherPlayers)
    if type(path) ~= "string" or #path == 0 then
        return true
    end
    local lowerPath = string.lower(path)
    if string.find(lowerPath, "playermodule", 1, true) ~= nil then
        return true
    end
    if string.match(path, "^Players%.[^%.]+%.Backpack%.") then
        return true
    end
    local wsChild = string.match(path, "^Workspace%.([^%.]+)%.")
    if wsChild then
        if LocalPlayer and wsChild == LocalPlayer.Name then
            return true
        end
        if type(otherPlayers) == "table" and otherPlayers[wsChild] then
            return true
        end
        if Players:FindFirstChild(wsChild) ~= nil then
            return true
        end
    end
    return false
end

local function collectDecompiled(info, decompiledSeen)
    local canDecompile = type(decompile) == "function"
    local canConstants = type(getscriptclosure) == "function"
    local decompileData = {
        gameName = info.gameName,
        placeId = info.placeId,
        gameId = info.gameId,
        placeVersion = info.placeVersion,
        available = canDecompile,
        constantsFallbackAvailable = canConstants,
        scanned = 0,
        succeeded = 0,
        fallbackSucceeded = 0,
        scripts = {},
    }
    if not canDecompile and not canConstants then
        return decompileData
    end

    local seen = {}
    local targets = {}
    local function addScript(inst)
        if typeof(inst) == "Instance" and (inst:IsA("ModuleScript") or inst:IsA("LocalScript")) and not seen[inst] then
            seen[inst] = true
            table.insert(targets, inst)
        end
    end

    local roots = getClientRoots()
    table.insert(roots, Workspace)
    for _, root in ipairs(roots) do
        for _, inst in ipairs(root:GetDescendants()) do
            addScript(inst)
        end
    end
    if type(getnilinstances) == "function" then
        pcall(function()
            for _, inst in ipairs(getnilinstances()) do
                addScript(inst)
            end
        end)
    end

    local otherPlayers = getOtherPlayerNamesSet()
    local lpPsPrefix = LocalPlayer and ("Players." .. LocalPlayer.Name .. ".PlayerScripts.") or nil
    local spsPrefix = "StarterPlayer.StarterPlayerScripts."
    local livePsRelSet = {}
    if lpPsPrefix then
        for _, inst in ipairs(targets) do
            local p = safeFullName(inst)
            if string.sub(p, 1, #lpPsPrefix) == lpPsPrefix then
                livePsRelSet[string.sub(p, #lpPsPrefix + 1)] = true
            end
        end
    end

    for _, inst in ipairs(targets) do
        local instPath = safeFullName(inst)
        local wsChild = string.match(instPath, "^Workspace%.([^%.]+)%.")
        local skipTarget = false
        if wsChild and otherPlayers[wsChild] then
            skipTarget = true
        elseif type(decompiledSeen) == "table" and decompiledSeen[instPath] == true then
            skipTarget = true
        elseif string.sub(instPath, 1, #spsPrefix) == spsPrefix then
            local rel = string.sub(instPath, #spsPrefix + 1)
            if livePsRelSet[rel] then
                skipTarget = true
            end
        end

        if not skipTarget then
            decompileData.scanned = decompileData.scanned + 1
            local valid = false
            local src = ""
            if canDecompile then
                local okDec, resSrc = pcall(decompile, inst)
                valid = okDec and type(resSrc) == "string"
                src = valid and resSrc or tostring(resSrc or "")
            end
            if valid then
                decompileData.succeeded = decompileData.succeeded + 1
            end
            local fallbackConsts = nil
            if not valid or #src < 32 then
                fallbackConsts = extractFallbackConstants(inst)
                if fallbackConsts then
                    decompileData.fallbackSucceeded = decompileData.fallbackSucceeded + 1
                end
            end
            local hash = valid and fnv1a32(src) or (fallbackConsts and fnv1a32(table.concat(fallbackConsts, "|")) or "00000000")
            table.insert(decompileData.scripts, {
                name = inst.Name,
                className = inst.ClassName,
                path = instPath,
                ok = valid,
                len = valid and #src or 0,
                hash = hash,
                source = valid and src or tostring(src),
                fallbackConstants = fallbackConsts,
            })
            if decompileData.scanned % 10 == 0 then
                task.wait()
            end
        end
    end
    return decompileData
end

local function serializeAttrValue(val)
    local t = typeof(val)
    if t == "string" or t == "number" or t == "boolean" then
        return val
    end
    return tostring(val)
end

local function collectAttributesAndValues()
    local entries = {}
    local function scanRoot(rootInst, maxDepth)
        if not rootInst then
            return
        end
        local queue = { { inst = rootInst, depth = 0 } }
        local idx = 1
        while idx <= #queue and #entries < MAX_ATTR_VALUE_ENTRIES do
            local node = queue[idx]
            idx = idx + 1
            local obj = node.inst
            local depth = node.depth
            local attrs = safeGetAttributes(obj)
            local isVal = obj:IsA("ValueBase")
            if attrs or isVal then
                local cleanAttrs = nil
                if attrs then
                    cleanAttrs = {}
                    for k, v in pairs(attrs) do
                        cleanAttrs[tostring(k)] = serializeAttrValue(v)
                    end
                end
                local valOut = nil
                if isVal then
                    local okVal, rawVal = pcall(function()
                        return obj.Value
                    end)
                    if okVal then
                        valOut = serializeAttrValue(rawVal)
                    end
                end
                table.insert(entries, {
                    path = safeFullName(obj),
                    className = obj.ClassName,
                    value = valOut,
                    attributes = cleanAttrs,
                })
            end
            if depth < maxDepth then
                for _, child in ipairs(obj:GetChildren()) do
                    table.insert(queue, { inst = child, depth = depth + 1 })
                end
            end
        end
    end

    scanRoot(LocalPlayer, 3)
    scanRoot(ReplicatedStorage, 3)

    return {
        rootAttributes = {
            LocalPlayer = safeGetAttributes(LocalPlayer),
            ReplicatedStorage = safeGetAttributes(ReplicatedStorage),
            Workspace = safeGetAttributes(Workspace),
        },
        entriesCount = #entries,
        entries = entries,
    }
end

-- --- Signature, Diff & Version Pruning ---
local function buildRemotesSigMap(remotesTree)
    local remotesMap = {}
    for _, list in pairs(remotesTree or {}) do
        if type(list) == "table" then
            for _, item in ipairs(list) do
                if type(item) == "table" and item.Path then
                    remotesMap[item.Path] = item.Type or "Remote"
                end
            end
        end
    end
    return remotesMap
end

local function buildModulesSigMap(allModules)
    local modulesMap = {}
    for _, modEntry in pairs(allModules or {}) do
        if type(modEntry) == "table" and modEntry.Path then
            local allKeys = {}
            if type(modEntry.Data) == "table" then
                for k, _ in pairs(modEntry.Data) do
                    table.insert(allKeys, tostring(k))
                end
                table.sort(allKeys)
            end
            local keyCount = #allKeys
            local keys = {}
            local sliceEnd = math.min(keyCount, 60)
            for i = 1, sliceEnd do
                keys[i] = allKeys[i]
            end
            modulesMap[modEntry.Path] = {
                keyCount = keyCount,
                keys = keys,
            }
        end
    end
    return modulesMap
end

local function buildScriptsSigMap(decompileData)
    local otherPlayers = getOtherPlayerNamesSet()
    local scriptsMap = {}
    for _, scr in ipairs((decompileData and decompileData.scripts) or {}) do
        if type(scr) == "table" and scr.path and not isNoisyScriptPath(scr.path, otherPlayers) then
            scriptsMap[scr.path] = {
                ok = scr.ok == true,
                len = tonumber(scr.len) or 0,
                hash = tostring(scr.hash or "00000000"),
            }
        end
    end
    return scriptsMap
end

local function buildSignature(info, remotesTree, allModules, decompileData, attrData)
    return {
        schemaVersion = DUMP_SCHEMA_VERSION,
        placeId = info.placeId,
        placeVersion = info.placeVersion,
        updatedIso = info.updatedIso,
        timestamp = os.date("%Y-%m-%d %X"),
        remotes = buildRemotesSigMap(remotesTree),
        modules = buildModulesSigMap(allModules),
        scripts = buildScriptsSigMap(decompileData),
        attrCount = attrData and attrData.entriesCount or 0,
    }
end

local function computeUpdateDiff(prevSig, newSig)
    local remotesAdded, remotesRemoved = {}, {}
    local prevRemotes = (prevSig and prevSig.remotes) or {}
    local newRemotes = (newSig and newSig.remotes) or {}
    for path, _ in pairs(newRemotes) do
        if prevRemotes[path] == nil then
            table.insert(remotesAdded, path)
        end
    end
    for path, _ in pairs(prevRemotes) do
        if newRemotes[path] == nil then
            table.insert(remotesRemoved, path)
        end
    end
    table.sort(remotesAdded)
    table.sort(remotesRemoved)

    local modulesAdded, modulesRemoved, modulesChanged = {}, {}, {}
    local prevMods = (prevSig and prevSig.modules) or {}
    local newMods = (newSig and newSig.modules) or {}
    for path, newInfo in pairs(newMods) do
        local oldInfo = prevMods[path]
        if oldInfo == nil then
            table.insert(modulesAdded, path)
        else
            local oldSet, newSet = {}, {}
            for _, k in ipairs(oldInfo.keys or {}) do
                oldSet[k] = true
            end
            for _, k in ipairs(newInfo.keys or {}) do
                newSet[k] = true
            end
            local kAdded, kRemoved = {}, {}
            for k, _ in pairs(newSet) do
                if not oldSet[k] then
                    table.insert(kAdded, k)
                end
            end
            for k, _ in pairs(oldSet) do
                if not newSet[k] then
                    table.insert(kRemoved, k)
                end
            end
            if #kAdded > 0 or #kRemoved > 0 then
                table.sort(kAdded)
                table.sort(kRemoved)
                table.insert(modulesChanged, {
                    path = path,
                    keysAdded = kAdded,
                    keysRemoved = kRemoved,
                })
            end
        end
    end
    for path, _ in pairs(prevMods) do
        if newMods[path] == nil then
            table.insert(modulesRemoved, path)
        end
    end
    table.sort(modulesAdded)
    table.sort(modulesRemoved)

    local otherPlayers = getOtherPlayerNamesSet()
    local scriptsAdded, scriptsRemoved, scriptsChanged = {}, {}, {}
    local prevScripts = (prevSig and prevSig.scripts) or {}
    local newScripts = (newSig and newSig.scripts) or {}
    for path, newInfo in pairs(newScripts) do
        if not isNoisyScriptPath(path, otherPlayers) then
            local oldInfo = prevScripts[path]
            if oldInfo == nil then
                table.insert(scriptsAdded, { path = path, len = newInfo.len, hash = newInfo.hash })
            elseif oldInfo.hash ~= newInfo.hash or oldInfo.len ~= newInfo.len then
                table.insert(scriptsChanged, {
                    path = path,
                    prevLen = oldInfo.len,
                    newLen = newInfo.len,
                    prevHash = oldInfo.hash,
                    newHash = newInfo.hash,
                })
            end
        end
    end
    for path, oldInfo in pairs(prevScripts) do
        if not isNoisyScriptPath(path, otherPlayers) and newScripts[path] == nil then
            table.insert(scriptsRemoved, { path = path, len = oldInfo.len, hash = oldInfo.hash })
        end
    end

    return {
        prevVersion = prevSig and prevSig.placeVersion or 0,
        newVersion = newSig and newSig.placeVersion or 0,
        prevUpdatedIso = prevSig and prevSig.updatedIso or "",
        newUpdatedIso = newSig and newSig.updatedIso or "",
        detectedAt = os.date("%Y-%m-%d %X"),
        remotesAdded = remotesAdded,
        remotesRemoved = remotesRemoved,
        modulesAdded = modulesAdded,
        modulesRemoved = modulesRemoved,
        modulesChanged = modulesChanged,
        scriptsAdded = scriptsAdded,
        scriptsRemoved = scriptsRemoved,
        scriptsChanged = scriptsChanged,
        summaryCounts = {
            remotesAdded = #remotesAdded,
            remotesRemoved = #remotesRemoved,
            modulesAdded = #modulesAdded,
            modulesRemoved = #modulesRemoved,
            modulesChanged = #modulesChanged,
            scriptsAdded = #scriptsAdded,
            scriptsRemoved = #scriptsRemoved,
            scriptsChanged = #scriptsChanged,
        },
    }
end

local function pruneOldVersionDirs(baseDir, keepCount, activeVersion)
    if type(listfiles) ~= "function" or type(delfolder) ~= "function" then
        return
    end
    local limit = math.max(1, math.floor(tonumber(keepCount) or DEFAULT_KEEP_VERSIONS))
    local okList, items = pcall(listfiles, baseDir)
    if not okList or type(items) ~= "table" then
        return
    end
    local versions = {}
    for _, itemPath in ipairs(items) do
        local norm = string.gsub(tostring(itemPath), "\\", "/")
        local verStr = string.match(norm, "/v(%d+)$") or string.match(norm, "^v(%d+)$")
        local verNum = verStr and tonumber(verStr) or nil
        if verNum then
            table.insert(versions, { ver = verNum, path = itemPath })
        end
    end
    table.sort(versions, function(a, b)
        return a.ver > b.ver
    end)
    for i = limit + 1, #versions do
        local entry = versions[i]
        if entry.ver ~= activeVersion then
            pcall(delfolder, entry.path)
        end
    end
end

-- --- Full Dump Orchestrator ---
function UniversalDumper.isDumping()
    return dumpRunning
end

function UniversalDumper.runFullDump(onStatus, opts)
    if dumpRunning then
        return false, "Dump already running"
    end
    if type(writefile) ~= "function" then
        return false, "writefile unavailable"
    end

    opts = type(opts) == "table" and opts or {}
    local versioned = opts.versioned ~= false
    local keepVersions = tonumber(opts.keepVersions) or DEFAULT_KEEP_VERSIONS

    dumpRunning = true
    local function report(msg)
        if type(onStatus) == "function" then
            pcall(onStatus, msg)
        end
    end

    local diffSummaryOut = nil
    local okRun, outDirOrErr = pcall(function()
        ensureNamecallHook()
        blockBindToClose = true

        local info = UniversalDumper.getGameInfo()
        local baseDir = UniversalDumper.getDumpDir()
        local dumpDir = versioned and UniversalDumper.getVersionedDumpDir(info.placeVersion) or baseDir
        report("1/8 Scanning memory & remotes...")

        local totalRAM = 0
        local luaHeap = 0
        pcall(function()
            totalRAM = Stats:GetTotalMemoryUsageMb()
        end)
        pcall(function()
            luaHeap = Stats:GetMemoryUsageMbForTag(Enum.DeveloperMemoryTag.LuaHeap)
        end)

        local remotesTree, remoteCount = collectRemotes()
        local remotesSigMap = buildRemotesSigMap(remotesTree)
        saveJson(dumpDir .. "/Remotes.json", remotesTree)
        remotesTree = nil

        report("2/8 Extracting deep ModuleScripts (depth 8)...")
        local allModules, moduleCount = collectModules()
        local modulesSigMap = buildModulesSigMap(allModules)
        saveJson(dumpDir .. "/Modules.json", allModules)
        allModules = nil

        report("3/8 Capturing RuntimeGlobals & CollectionService...")
        local runtimeGlobals = collectRuntimeGlobals()
        saveJson(dumpDir .. "/RuntimeGlobals.json", runtimeGlobals)
        runtimeGlobals = nil

        report("4/8 Inspecting Tools & Character...")
        local decompiledSeen = {}
        local toolsAndChar = collectToolsAndChar(decompiledSeen)
        saveJson(dumpDir .. "/ToolsAndChar.json", toolsAndChar)
        toolsAndChar = nil

        report("5/8 Scanning Workspace (depth 5/8)...")
        local wsTree = collectWorkspace()
        saveJson(dumpDir .. "/Workspace.json", wsTree)
        wsTree = nil

        report("6/8 Inspecting full PlayerGui...")
        local guiTree = collectPlayerGui()
        saveJson(dumpDir .. "/PlayerGui.json", guiTree)
        guiTree = nil

        report("7/8 Decompiling scripts & fallback constants...")
        local decompileData = collectDecompiled(info, decompiledSeen)
        decompiledSeen = nil
        local decompileSucceeded = decompileData.succeeded
        local decompileFallbackSucceeded = decompileData.fallbackSucceeded
        local scriptsSigMap = buildScriptsSigMap(decompileData)
        saveJson(dumpDir .. "/Decompile.json", decompileData)

        report("8/8 Capturing Attributes, Values & Signature...")
        local attrData = collectAttributesAndValues()
        local attrCount = attrData and attrData.entriesCount or 0
        saveJson(dumpDir .. "/AttributesAndValues.json", attrData)
        attrData = nil

        local signature = {
            schemaVersion = DUMP_SCHEMA_VERSION,
            placeId = info.placeId,
            placeVersion = info.placeVersion,
            updatedIso = info.updatedIso,
            timestamp = os.date("%Y-%m-%d %X"),
            remotes = remotesSigMap,
            modules = modulesSigMap,
            scripts = scriptsSigMap,
            attrCount = attrCount,
        }
        remotesSigMap = nil
        modulesSigMap = nil
        scriptsSigMap = nil

        local prevSig = nil
        local prevVer = tonumber(opts.prevVersion)
        if not prevVer then
            local latestMeta = readJson(baseDir .. "/latest_meta.json")
            if type(latestMeta) == "table" and tonumber(latestMeta.placeVersion) and tonumber(latestMeta.placeVersion) ~= info.placeVersion then
                prevVer = tonumber(latestMeta.placeVersion)
            end
        end
        if prevVer and prevVer ~= info.placeVersion then
            prevSig = readJson(baseDir .. "/v" .. tostring(prevVer) .. "/Signature.json")
        end
        if type(prevSig) ~= "table" then
            local guardCfg = readJson(UPDATE_GUARD_PATH)
            local pEntry = type(guardCfg) == "table" and type(guardCfg.places) == "table" and guardCfg.places[tostring(info.placeId)] or nil
            if type(pEntry) == "table" and type(pEntry.lastDumpDir) == "string" and #pEntry.lastDumpDir > 0 then
                prevSig = readJson(pEntry.lastDumpDir .. "/Signature.json")
            end
        end

        local diffData = nil
        local changedScriptsPath = nil
        local existingDiffPath = dumpDir .. "/UpdateDiff.json"
        local existingChangedPath = dumpDir .. "/ChangedScripts.json"
        local hasExistingDiff = false
        local hasExistingChanged = false
        if type(isfile) == "function" then
            local okEx, ex = pcall(isfile, existingDiffPath)
            hasExistingDiff = okEx and ex == true
            local okCh, exCh = pcall(isfile, existingChangedPath)
            hasExistingChanged = okCh and exCh == true
        end
        local curVer = tonumber(info.placeVersion) or 0
        local effectivePrevVer = prevVer or (type(prevSig) == "table" and tonumber(prevSig.placeVersion)) or nil
        local preserveExistingDiff = (effectivePrevVer == curVer) and hasExistingDiff
        if not preserveExistingDiff and type(prevSig) == "table" then
            diffData = computeUpdateDiff(prevSig, signature)
            diffSummaryOut = diffData.summaryCounts
        end

        report("Writing Signature & diff files to " .. dumpDir .. "...")
        saveJson(dumpDir .. "/Signature.json", signature)
        signature = nil
        if preserveExistingDiff then
            changedScriptsPath = hasExistingChanged and existingChangedPath or nil
        elseif diffData then
            saveJson(existingDiffPath, diffData)
            local scriptByPath = {}
            for _, scr in ipairs(decompileData.scripts or {}) do
                if type(scr) == "table" and scr.path then
                    scriptByPath[scr.path] = scr
                end
            end
            local otherPlayers = getOtherPlayerNamesSet()
            local addedOut = {}
            for _, item in ipairs(diffData.scriptsAdded or {}) do
                if not isNoisyScriptPath(item.path, otherPlayers) then
                    local scr = scriptByPath[item.path]
                    table.insert(addedOut, {
                        path = item.path,
                        len = item.len,
                        hash = item.hash,
                        source = scr and scr.source or "",
                    })
                end
            end
            local changedOut = {}
            for _, item in ipairs(diffData.scriptsChanged or {}) do
                if not isNoisyScriptPath(item.path, otherPlayers) then
                    local scr = scriptByPath[item.path]
                    table.insert(changedOut, {
                        path = item.path,
                        len = item.newLen,
                        hash = item.newHash,
                        source = scr and scr.source or "",
                    })
                end
            end
            if #addedOut > 0 or #changedOut > 0 then
                changedScriptsPath = existingChangedPath
                saveJson(changedScriptsPath, {
                    prevVersion = diffData.prevVersion,
                    newVersion = diffData.newVersion,
                    added = addedOut,
                    changed = changedOut,
                })
            end
        end
        decompileData = nil
        UniversalDumper.flushSpy(dumpDir)

        local masterDump = {
            DumpInfo = {
                SchemaVersion = DUMP_SCHEMA_VERSION,
                Timestamp = os.date("%Y-%m-%d %X"),
                GameName = info.gameName,
                CleanGameName = info.cleanName,
                PlaceId = info.placeId,
                GameId = info.gameId,
                JobId = info.jobId,
                PlaceVersion = info.placeVersion,
                CreatorId = info.creatorId,
                UpdatedIso = info.updatedIso,
                PlayerName = LocalPlayer and LocalPlayer.Name or "Unknown",
                UserId = LocalPlayer and LocalPlayer.UserId or 0,
                Executor = info.executor,
                RemoteCount = remoteCount,
                ModuleCount = moduleCount,
                DecompiledCount = decompileSucceeded,
                FallbackConstantsCount = decompileFallbackSucceeded,
                AttributesValuesCount = attrCount,
            },
            SystemMemory = {
                TotalGameRAM_MB = math.floor(totalRAM * 100) / 100,
                LuaHeap_MB = math.floor(luaHeap * 100) / 100,
            },
            Files = {
                Remotes = dumpDir .. "/Remotes.json",
                Modules = dumpDir .. "/Modules.json",
                RuntimeGlobals = dumpDir .. "/RuntimeGlobals.json",
                ToolsAndChar = dumpDir .. "/ToolsAndChar.json",
                Workspace = dumpDir .. "/Workspace.json",
                PlayerGui = dumpDir .. "/PlayerGui.json",
                Decompile = dumpDir .. "/Decompile.json",
                AttributesAndValues = dumpDir .. "/AttributesAndValues.json",
                Signature = dumpDir .. "/Signature.json",
                UpdateDiff = (diffData or preserveExistingDiff) and existingDiffPath or nil,
                ChangedScripts = changedScriptsPath,
                RemoteSpy = dumpDir .. "/RemoteSpy.json",
            },
        }
        saveJson(dumpDir .. "/MasterDump.json", masterDump)
        saveJson(baseDir .. "/latest_meta.json", {
            placeVersion = info.placeVersion,
            updatedIso = info.updatedIso,
            dumpDir = dumpDir,
            timestamp = os.date("%Y-%m-%d %X"),
            schemaVersion = DUMP_SCHEMA_VERSION,
        })
        if versioned then
            pruneOldVersionDirs(baseDir, keepVersions, info.placeVersion)
        end
        return dumpDir
    end)

    blockBindToClose = false
    dumpRunning = false

    if not okRun then
        return false, tostring(outDirOrErr)
    end
    return true, outDirOrErr, diffSummaryOut
end

-- --- Update Guard Engine ---
function UniversalDumper.loadGuardConfig()
    ensureDir(HUB_DIR)
    local raw = readJson(UPDATE_GUARD_PATH)
    local cfg = type(raw) == "table" and raw or {}
    if type(cfg.enabled) ~= "boolean" then
        cfg.enabled = true
    end
    if type(cfg.autoDump) ~= "boolean" then
        cfg.autoDump = true
    end
    if type(cfg.autoPause) ~= "boolean" then
        cfg.autoPause = true
    end
    cfg.keepVersions = tonumber(cfg.keepVersions) or DEFAULT_KEEP_VERSIONS
    cfg.globalWebhookUrl = type(cfg.globalWebhookUrl) == "string" and cfg.globalWebhookUrl or ""
    if type(cfg.places) ~= "table" then
        cfg.places = {}
    end
    return cfg
end

function UniversalDumper.saveGuardConfig(cfg)
    ensureDir(HUB_DIR)
    return saveJson(UPDATE_GUARD_PATH, cfg)
end

function UniversalDumper.getGuardStatus()
    if lastGuardStatus then
        return lastGuardStatus
    end
    local cfg = UniversalDumper.loadGuardConfig()
    local info = UniversalDumper.getGameInfo()
    local placeEntry = cfg.places[tostring(info.placeId)]
    return {
        enabled = cfg.enabled,
        autoDump = cfg.autoDump,
        autoPause = cfg.autoPause,
        keepVersions = cfg.keepVersions,
        globalWebhookUrl = cfg.globalWebhookUrl,
        placeVersion = info.placeVersion,
        lastPlaceVersion = placeEntry and placeEntry.lastPlaceVersion or info.placeVersion,
        updated = false,
        pendingAudit = placeEntry and placeEntry.pendingAudit == true or false,
        lastDumpDir = placeEntry and placeEntry.lastDumpDir or nil,
    }
end

function UniversalDumper.setGuardSettings(partial)
    local cfg = UniversalDumper.loadGuardConfig()
    if type(partial) == "table" then
        if type(partial.enabled) == "boolean" then
            cfg.enabled = partial.enabled
        end
        if type(partial.autoDump) == "boolean" then
            cfg.autoDump = partial.autoDump
        end
        if type(partial.autoPause) == "boolean" then
            cfg.autoPause = partial.autoPause
        end
        if tonumber(partial.keepVersions) then
            cfg.keepVersions = math.max(1, math.floor(tonumber(partial.keepVersions)))
        end
        if type(partial.globalWebhookUrl) == "string" then
            cfg.globalWebhookUrl = partial.globalWebhookUrl
        end
    end
    UniversalDumper.saveGuardConfig(cfg)
    return cfg
end

function UniversalDumper.sendUpdateWebhook(webhookUrl, info, diffSummary, outDir)
    local url = tostring(webhookUrl or "")
    if #url < 12 or not string.find(url, "^https?://") then
        return false, "Invalid webhook URL"
    end
    local reqFn = request or http_request or (syn and syn.request) or (fluxus and fluxus.request)
    if type(reqFn) ~= "function" then
        return false, "HTTP request function unavailable"
    end

    local prevVer = diffSummary and diffSummary.prevVersion or (info and info.prevVersion) or "?"
    local newVer = (info and (info.newVersion or info.placeVersion)) or "?"
    local counts = (diffSummary and diffSummary.summaryCounts) or diffSummary or {}
    local diffText = string.format(
        "+%d / -%d Remotes\n+%d / -%d / ~%d Modules\n+%d / -%d / ~%d Scripts",
        tonumber(counts.remotesAdded) or 0,
        tonumber(counts.remotesRemoved) or 0,
        tonumber(counts.modulesAdded) or 0,
        tonumber(counts.modulesRemoved) or 0,
        tonumber(counts.modulesChanged) or 0,
        tonumber(counts.scriptsAdded) or 0,
        tonumber(counts.scriptsRemoved) or 0,
        tonumber(counts.scriptsChanged) or 0
    )

    local embed = {
        title = "Genesis Update Guard - Game Updated",
        color = 15105570,
        fields = {
            {
                name = "Game / PlaceId",
                value = string.format("%s (`%s`)", tostring(info and info.gameName or "Unknown"), tostring(info and info.placeId or game.PlaceId)),
                inline = false,
            },
            {
                name = "Version Change",
                value = string.format("`v%s` -> `v%s`\nUpdated: %s", tostring(prevVer), tostring(newVer), tostring(info and info.updatedIso or "")),
                inline = true,
            },
            {
                name = "Diff Summary",
                value = diffText,
                inline = true,
            },
            {
                name = "Dump Path",
                value = tostring(outDir or "Auto-dump disabled"),
                inline = false,
            },
        },
        footer = {
            text = "Genesis Hub Update Guard v3",
        },
    }

    local okEnc, body = pcall(function()
        return HttpService:JSONEncode({
            username = "Genesis Update Guard",
            embeds = { embed },
        })
    end)
    if not okEnc or type(body) ~= "string" then
        return false, "JSONEncode failed"
    end

    task.spawn(function()
        pcall(reqFn, {
            Url = url,
            Method = "POST",
            Headers = { ["Content-Type"] = "application/json" },
            Body = body,
        })
    end)
    return true, "Queued"
end

function UniversalDumper.checkAndGuardUpdate(opts)
    opts = type(opts) == "table" and opts or {}
    local cfg = UniversalDumper.loadGuardConfig()
    local info = UniversalDumper.getGameInfo()
    local placeKey = tostring(info.placeId)
    local curVer = tonumber(info.placeVersion) or 0

    local entry = cfg.places[placeKey]
    if type(entry) ~= "table" then
        cfg.places[placeKey] = {
            gameName = info.gameName,
            cleanName = info.cleanName,
            canonicalCleanName = info.cleanName,
            lastPlaceVersion = curVer,
            updatedIso = info.updatedIso,
            lastCheckedAt = os.date("%Y-%m-%d %X"),
            pendingAudit = false,
        }
        UniversalDumper.saveGuardConfig(cfg)
        lastGuardStatus = {
            enabled = cfg.enabled,
            autoDump = cfg.autoDump,
            autoPause = cfg.autoPause == true,
            placeVersion = curVer,
            lastPlaceVersion = curVer,
            updated = false,
            firstBaseline = true,
        }
        return lastGuardStatus
    end

    local prevVer = tonumber(entry.lastPlaceVersion) or curVer
    if curVer <= 0 or not cfg.enabled or curVer <= prevVer then
        entry.lastCheckedAt = os.date("%Y-%m-%d %X")
        entry.gameName = info.gameName
        entry.canonicalCleanName = entry.canonicalCleanName or entry.cleanName or info.cleanName
        entry.cleanName = entry.canonicalCleanName
        UniversalDumper.saveGuardConfig(cfg)
        if cfg.enabled == true and entry.pendingAudit == true and cfg.autoPause == true and type(opts.onUpdateDetected) == "function" then
            pcall(opts.onUpdateDetected, {
                updated = true,
                pendingAudit = true,
                placeId = info.placeId,
                gameName = info.gameName,
                cleanName = info.cleanName,
                prevVersion = tonumber(entry.prevVersion) or prevVer,
                newVersion = prevVer,
                updatedIso = entry.updatedIso or info.updatedIso,
                autoPause = true,
            })
        end
        lastGuardStatus = {
            enabled = cfg.enabled,
            autoDump = cfg.autoDump,
            autoPause = cfg.autoPause == true,
            placeVersion = curVer,
            lastPlaceVersion = prevVer,
            updated = false,
            pendingAudit = entry.pendingAudit == true,
            lastDumpDir = entry.lastDumpDir,
        }
        return lastGuardStatus
    end

    local event = {
        updated = true,
        placeId = info.placeId,
        gameName = info.gameName,
        cleanName = info.cleanName,
        prevVersion = prevVer,
        newVersion = curVer,
        updatedIso = info.updatedIso,
        autoPause = cfg.autoPause == true,
    }

    if type(opts.onUpdateDetected) == "function" then
        pcall(opts.onUpdateDetected, event)
    end

    entry.prevVersion = prevVer
    if cfg.autoDump ~= true then
        entry.lastPlaceVersion = curVer
    end
    entry.updatedIso = info.updatedIso
    entry.lastDetectedAt = os.date("%Y-%m-%d %X")
    entry.pendingAudit = true
    UniversalDumper.saveGuardConfig(cfg)

    lastGuardStatus = {
        enabled = cfg.enabled,
        autoDump = cfg.autoDump,
        autoPause = cfg.autoPause == true,
        placeVersion = curVer,
        prevVersion = prevVer,
        lastPlaceVersion = entry.lastPlaceVersion,
        updated = true,
        dumping = cfg.autoDump == true,
        pendingAudit = true,
    }

    local function pickWebhook()
        if type(cfg.globalWebhookUrl) == "string" and #cfg.globalWebhookUrl >= 12 then
            return cfg.globalWebhookUrl
        end
        if type(opts.fallbackWebhookUrl) == "function" then
            local okWh, resWh = pcall(opts.fallbackWebhookUrl)
            if okWh and type(resWh) == "string" and #resWh >= 12 then
                return resWh
            end
        elseif type(opts.fallbackWebhookUrl) == "string" and #opts.fallbackWebhookUrl >= 12 then
            return opts.fallbackWebhookUrl
        end
        return ""
    end

    if cfg.autoDump == true then
        task.spawn(function()
            local okDump, outDir, diffSummary = UniversalDumper.runFullDump(opts.onStatus, {
                versioned = true,
                prevVersion = prevVer,
                keepVersions = cfg.keepVersions,
            })
            local freshCfg = UniversalDumper.loadGuardConfig()
            local freshEntry = freshCfg.places[placeKey]
            if type(freshEntry) == "table" then
                if okDump == true then
                    freshEntry.lastPlaceVersion = curVer
                    freshEntry.lastDumpDir = outDir
                else
                    freshEntry.lastDumpDir = nil
                end
                freshEntry.lastDiffSummary = diffSummary
                UniversalDumper.saveGuardConfig(freshCfg)
            end
            lastGuardStatus.dumping = false
            if okDump == true then
                lastGuardStatus.lastPlaceVersion = curVer
                lastGuardStatus.lastDumpDir = outDir
            else
                lastGuardStatus.lastDumpDir = nil
            end
            lastGuardStatus.lastDiffSummary = diffSummary

            local wh = pickWebhook()
            if #wh > 0 then
                local whInfo = {
                    gameName = info.gameName,
                    placeId = info.placeId,
                    prevVersion = prevVer,
                    newVersion = curVer,
                    updatedIso = info.updatedIso,
                }
                UniversalDumper.sendUpdateWebhook(wh, whInfo, diffSummary, okDump and outDir or "Dump failed: " .. tostring(outDir))
            end
            if type(opts.onDumpComplete) == "function" then
                pcall(opts.onDumpComplete, okDump, outDir, diffSummary)
            end
        end)
    else
        local wh = pickWebhook()
        if #wh > 0 then
            UniversalDumper.sendUpdateWebhook(wh, event, nil, "Auto-dump disabled")
        end
    end

    return lastGuardStatus
end

function UniversalDumper.destroy()
    spyEnabled = false
    blockBindToClose = false
    disconnectIncomingSpy()
    if type(_G.GenesisDumperNamecallState) == "table" then
        _G.GenesisDumperNamecallState.delegate = nil
    end
    if spyTotalLogged > 0 then
        pcall(UniversalDumper.flushSpy)
    end
end

return UniversalDumper
