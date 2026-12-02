-- ================= SERVICES =================
local CollectionService = game:GetService("CollectionService")
local HttpService = game:GetService("HttpService")
local MarketplaceService = game:GetService("MarketplaceService")
local Players = game:GetService("Players")
local ReplicatedStorage = game:GetService("ReplicatedStorage")
local StarterGui = game:GetService("StarterGui")
local Stats = game:GetService("Stats")
local Workspace = game:GetService("Workspace")

-- ================= CONSTANTS =================
local HUB_DIR = "GenesisHub"
local DUMPS_ROOT = "GenesisHub/dumps"
local MAX_SPY_DEPTH = 4
local MAX_SPY_TABLE_ENTRIES = 50
local MAX_SPY_STRING_LEN = 512
local MAX_SAMPLES_PER_REMOTE = 8
local MAX_CALLS_PER_SEC = 30
local MAX_TOTAL_LOGGED = 600

-- ================= MODULE =================
local UniversalDumper = {}
local LocalPlayer = Players.LocalPlayer

local cachedGameName = nil
local cachedCleanName = nil
local dumpRunning = false
local blockBindToClose = false
local namecallHookInstalled = false

local spyEnabled = false
local spyTotalSeen = 0
local spyTotalLogged = 0
local spyRemotes = {}
local spyRateWindowStart = os.clock()
local spyRateWindowCount = 0

-- ================= HELPERS =================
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

local function resolveGameNames()
    if cachedGameName and cachedCleanName then
        return cachedGameName, cachedCleanName
    end

    local rawName = "Place_" .. tostring(game.PlaceId)
    pcall(function()
        local info = MarketplaceService:GetProductInfo(game.PlaceId)
        if type(info) == "table" and type(info.Name) == "string" and #info.Name > 0 then
            rawName = info.Name
        end
    end)

    local clean = string.gsub(rawName, "[^%w_%- ]", "")
    clean = string.gsub(clean, "%s+", "_")
    clean = string.gsub(clean, "_+", "_")
    clean = string.gsub(clean, "^_+", "")
    clean = string.gsub(clean, "_+$", "")
    if #clean == 0 then
        clean = "Place_" .. tostring(game.PlaceId)
    end
    if #clean > 48 then
        clean = string.sub(clean, 1, 48)
    end

    cachedGameName = rawName
    cachedCleanName = clean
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
    return {
        gameName = rawName,
        cleanName = cleanName,
        placeId = game.PlaceId,
        gameId = game.GameId,
        jobId = game.JobId,
        executor = execName,
        dumpDir = DUMPS_ROOT .. "/" .. cleanName,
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
    local limitDepth = maxDepth or 4
    local limitEntries = maxTableEntries or 300
    local limitStr = maxStringLen or 2048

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
    elseif t == "EnumItem" or t == "UDim2" then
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

-- ================= SAFE NAMECALL HOOK =================
local function ensureNamecallHook()
    if namecallHookInstalled then
        return true
    end
    if type(hookmetamethod) ~= "function" or type(newcclosure) ~= "function" or type(getnamecallmethod) ~= "function" then
        return false
    end

    local ok = pcall(function()
        local oldNamecall
        oldNamecall = hookmetamethod(game, "__namecall", newcclosure(function(self, ...)
            local method = getnamecallmethod()
            if blockBindToClose and self == game and (method == "BindToClose" or method == "bindToClose") then
                return nil
            end

            if not spyEnabled or spyTotalLogged >= MAX_TOTAL_LOGGED then
                return oldNamecall(self, ...)
            end

            if (method == "FireServer" or method == "InvokeServer") and typeof(self) == "Instance" then
                local isEvent = (method == "FireServer" and self:IsA("RemoteEvent"))
                local isFunc = (method == "InvokeServer" and self:IsA("RemoteFunction"))
                if isEvent or isFunc then
                    spyTotalSeen = spyTotalSeen + 1
                    local path = safeFullName(self)
                    local key = path .. "|" .. method
                    local entry = spyRemotes[key]
                    if not entry then
                        entry = {
                            name = self.Name,
                            className = self.ClassName,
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
                        local isExec = false
                        if type(checkcaller) == "function" then
                            local okCaller, res = pcall(checkcaller)
                            if okCaller then
                                isExec = res == true
                            end
                        end
                        table.insert(entry.samples, {
                            t = math.floor(now * 1000) / 1000,
                            isExecutor = isExec,
                            args = serializeSpyArgs(...),
                        })
                    end
                end
            end

            return oldNamecall(self, ...)
        end))
    end)

    if ok then
        namecallHookInstalled = true
    end
    return ok
end

-- ================= REMOTE SPY API =================
function UniversalDumper.setSpyEnabled(enabled)
    local want = enabled == true
    if want then
        if not ensureNamecallHook() then
            spyEnabled = false
            return false, "hookmetamethod unavailable"
        end
        spyEnabled = true
        return true, "Remote Spy active"
    end
    spyEnabled = false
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
        unique = unique,
    }
end

function UniversalDumper.clearSpy()
    spyTotalSeen = 0
    spyTotalLogged = 0
    spyRemotes = {}
end

function UniversalDumper.flushSpy()
    local dir = UniversalDumper.getDumpDir()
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
        remotes = spyRemotes,
    })
    return ok, outPath, bytes
end

-- ================= FULL GAME DUMP =================
local function safeRequireModule(modScript)
    local lowerName = string.lower(modScript.Name)
    local lowerPath = string.lower(safeFullName(modScript))
    if string.find(lowerName, "server", 1, true)
        or string.find(lowerPath, "server", 1, true)
        or string.find(lowerName, "datastore", 1, true)
        or string.find(lowerPath, "datastore", 1, true)
        or string.find(lowerName, "backend", 1, true)
        or string.find(lowerPath, "backend", 1, true)
        or string.find(lowerName, "savemanager", 1, true)
        or string.find(lowerPath, "savemanager", 1, true)
        or string.find(lowerName, "bindtoclose", 1, true)
    then
        return false, "<Skipped_ServerOnlyModule>"
    end

    local result = nil
    local finished = false
    local err = nil

    local th = task.spawn(function()
        local ok, res = pcall(function()
            return require(modScript)
        end)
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
        return false, "<TimedOut>"
    end
    if err then
        return false, tostring(err)
    end
    return true, result
end

local function inspectWorkspaceNode(inst, depth, maxD)
    depth = depth or 0
    if depth > (maxD or 3) then
        return { Name = inst.Name, Class = inst.ClassName }
    end

    local node = {
        Name = inst.Name,
        Class = inst.ClassName,
        Attributes = inst:GetAttributes(),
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
                Health = hum.Health,
                MaxHealth = hum.MaxHealth,
                WalkSpeed = hum.WalkSpeed,
            }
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

    local children = inst:GetChildren()
    if #children > 0 and depth < (maxD or 3) then
        node.Children = {}
        for idx, child in ipairs(children) do
            if idx > 80 then
                table.insert(node.Children, { Name = "...truncated " .. tostring(#children - 80) .. " children" })
                break
            end
            table.insert(node.Children, inspectWorkspaceNode(child, depth + 1, maxD))
        end
    end

    return node
end

function UniversalDumper.isDumping()
    return dumpRunning
end

function UniversalDumper.runFullDump(onStatus)
    if dumpRunning then
        return false, "Dump already running"
    end
    if type(writefile) ~= "function" then
        return false, "writefile unavailable"
    end

    dumpRunning = true
    local function report(msg)
        if type(onStatus) == "function" then
            pcall(onStatus, msg)
        end
    end

    local okRun, outDirOrErr = pcall(function()
        ensureNamecallHook()
        blockBindToClose = true

        local info = UniversalDumper.getGameInfo()
        local dumpDir = UniversalDumper.getDumpDir()
        report("Scanning memory & remotes...")

        local totalRAM = 0
        local luaHeap = 0
        pcall(function()
            totalRAM = Stats:GetTotalMemoryUsageMb()
        end)
        pcall(function()
            luaHeap = Stats:GetMemoryUsageMbForTag(Enum.DeveloperMemoryTag.LuaHeap)
        end)

        local remotesTree = {}
        local remoteCount = 0
        local targetServices = { ReplicatedStorage, StarterGui, Players, Workspace }
        for _, svc in ipairs(targetServices) do
            if svc then
                for _, obj in ipairs(svc:GetDescendants()) do
                    if obj:IsA("RemoteEvent")
                        or obj:IsA("RemoteFunction")
                        or obj:IsA("BindableEvent")
                        or obj:IsA("BindableFunction")
                    then
                        remoteCount = remoteCount + 1
                        local category = (obj.Parent and obj.Parent.Name) or "Root"
                        remotesTree[category] = remotesTree[category] or {}
                        table.insert(remotesTree[category], {
                            Name = obj.Name,
                            Type = obj.ClassName,
                            Path = safeFullName(obj),
                            Attributes = obj:GetAttributes(),
                        })
                    end
                end
            end
        end

        report("Scanning ModuleScripts...")
        local moduleCandidates = {}
        local seenModules = {}
        local function addModuleCandidate(obj)
            if obj:IsA("ModuleScript") and not seenModules[obj] then
                seenModules[obj] = true
                table.insert(moduleCandidates, obj)
            end
        end

        for _, obj in ipairs(ReplicatedStorage:GetDescendants()) do
            addModuleCandidate(obj)
        end
        local playerScripts = LocalPlayer and LocalPlayer:FindFirstChild("PlayerScripts")
        if playerScripts then
            for _, obj in ipairs(playerScripts:GetDescendants()) do
                addModuleCandidate(obj)
            end
        end
        if type(getloadedmodules) == "function" then
            pcall(function()
                local loaded = getloadedmodules()
                if type(loaded) == "table" then
                    for _, mod in ipairs(loaded) do
                        if typeof(mod) == "Instance" then
                            addModuleCandidate(mod)
                        end
                    end
                end
            end)
        end

        local allModules = {}
        for idx, mod in ipairs(moduleCandidates) do
            local modPath = safeFullName(mod)
            local okReq, res = safeRequireModule(mod)
            if okReq and res ~= nil then
                if type(res) == "table" then
                    allModules[mod.Name] = {
                        Path = modPath,
                        Type = "table",
                        KeysCount = #res > 0 and #res or nil,
                        Data = deepSerialize(res, 3, 0, {}),
                    }
                else
                    allModules[mod.Name] = {
                        Path = modPath,
                        Type = typeof(res),
                        Value = tostring(res),
                    }
                end
            elseif not okReq and res == "<Skipped_ServerOnlyModule>" then
                allModules[mod.Name] = {
                    Path = modPath,
                    Type = "ServerModule_Skipped",
                }
            end
            if idx % 15 == 0 then
                task.wait()
            end
        end

        report("Scanning Workspace & PlayerGui...")
        local wsTree = {}
        for _, child in ipairs(Workspace:GetChildren()) do
            if child ~= (LocalPlayer and LocalPlayer.Character) and child.Name ~= "Camera" and child.Name ~= "Terrain" then
                wsTree[child.Name] = inspectWorkspaceNode(child, 0, 3)
            end
        end

        local guiTree = {}
        local pg = LocalPlayer and LocalPlayer:FindFirstChild("PlayerGui")
        if pg then
            for _, screen in ipairs(pg:GetChildren()) do
                if screen:IsA("ScreenGui") and not string.find(screen.Name, "Genesis", 1, true) then
                    local elements = {}
                    for _, desc in ipairs(screen:GetDescendants()) do
                        if desc:IsA("GuiButton") or desc:IsA("TextBox") or desc:IsA("TextLabel") then
                            local elem = {
                                Name = desc.Name,
                                Class = desc.ClassName,
                                Path = safeFullName(desc),
                            }
                            if desc:IsA("TextLabel") and desc.Text and #desc.Text > 0 and #desc.Text < 80 then
                                elem.Text = desc.Text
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
        end

        report("Decompiling client scripts...")
        local decompileData = {
            gameName = info.gameName,
            placeId = info.placeId,
            gameId = info.gameId,
            available = type(decompile) == "function",
            scanned = 0,
            succeeded = 0,
            scripts = {},
        }
        if type(decompile) == "function" then
            local roots = { ReplicatedStorage }
            if playerScripts then
                table.insert(roots, playerScripts)
            end
            for _, root in ipairs(roots) do
                for _, inst in ipairs(root:GetDescendants()) do
                    if inst:IsA("ModuleScript") or inst:IsA("LocalScript") then
                        decompileData.scanned = decompileData.scanned + 1
                        local okDec, src = pcall(decompile, inst)
                        local valid = okDec and type(src) == "string"
                        if valid then
                            decompileData.succeeded = decompileData.succeeded + 1
                        end
                        table.insert(decompileData.scripts, {
                            name = inst.Name,
                            className = inst.ClassName,
                            path = safeFullName(inst),
                            ok = valid,
                            source = valid and src or tostring(src),
                        })
                        if decompileData.scanned % 10 == 0 then
                            task.wait()
                        end
                    end
                end
            end
        end

        local masterDump = {
            DumpInfo = {
                Timestamp = os.date("%Y-%m-%d %X"),
                GameName = info.gameName,
                CleanGameName = info.cleanName,
                PlaceId = info.placeId,
                GameId = info.gameId,
                JobId = info.jobId,
                PlayerName = LocalPlayer and LocalPlayer.Name or "Unknown",
                UserId = LocalPlayer and LocalPlayer.UserId or 0,
                Executor = info.executor,
                RemoteCount = remoteCount,
                DecompiledCount = decompileData.succeeded,
            },
            SystemMemory = {
                TotalGameRAM_MB = math.floor(totalRAM * 100) / 100,
                LuaHeap_MB = math.floor(luaHeap * 100) / 100,
            },
            RemotesHierarchy = remotesTree,
            ModulesDatabase = allModules,
            WorkspaceMap = wsTree,
            PlayerGuiSummary = guiTree,
        }

        report("Writing JSON files to " .. dumpDir .. "...")
        saveJson(dumpDir .. "/MasterDump.json", masterDump)
        saveJson(dumpDir .. "/Remotes.json", remotesTree)
        saveJson(dumpDir .. "/Modules.json", allModules)
        saveJson(dumpDir .. "/Workspace.json", wsTree)
        saveJson(dumpDir .. "/Decompile.json", decompileData)
        UniversalDumper.flushSpy()

        return dumpDir
    end)

    blockBindToClose = false
    dumpRunning = false

    if not okRun then
        return false, tostring(outDirOrErr)
    end
    return true, outDirOrErr
end

function UniversalDumper.destroy()
    spyEnabled = false
    blockBindToClose = false
    if spyTotalLogged > 0 then
        pcall(UniversalDumper.flushSpy)
    end
end

return UniversalDumper
