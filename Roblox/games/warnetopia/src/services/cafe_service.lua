-- ================= SERVICES =================
local Players = game:GetService("Players")

-- ================= MODULES =================
local Config = require("config")
local Movement = require("movement")
local State = require("state")

-- ================= CAFE SERVICE =================
local CafeService = {}
local LocalPlayer = Players.LocalPlayer

local function newWeakKeyTable()
    return setmetatable({}, { __mode = "k" })
end

local promptCooldowns = newWeakKeyTable()
local lastCooldownPruneAt = 0
local indexedLotFolder = nil
local lotPrompts = newWeakKeyTable()
local lotAddedConn = nil
local lotRemovingConn = nil

local function disconnectLotIndex()
    if lotAddedConn then
        pcall(function()
            lotAddedConn:Disconnect()
        end)
        lotAddedConn = nil
    end
    if lotRemovingConn then
        pcall(function()
            lotRemovingConn:Disconnect()
        end)
        lotRemovingConn = nil
    end
    indexedLotFolder = nil
    lotPrompts = newWeakKeyTable()
end

local function ensureLotPromptIndex(lotFolder)
    if lotFolder == indexedLotFolder and lotFolder ~= nil and lotFolder.Parent ~= nil then
        return lotPrompts
    end

    disconnectLotIndex()
    if not lotFolder then
        return lotPrompts
    end

    indexedLotFolder = lotFolder
    for _, inst in ipairs(lotFolder:GetDescendants()) do
        if inst:IsA("ProximityPrompt") then
            lotPrompts[inst] = true
        end
    end

    lotAddedConn = lotFolder.DescendantAdded:Connect(function(inst)
        if inst:IsA("ProximityPrompt") then
            lotPrompts[inst] = true
        end
    end)

    lotRemovingConn = lotFolder.DescendantRemoving:Connect(function(inst)
        if lotPrompts[inst] then
            lotPrompts[inst] = nil
        end
    end)

    return lotPrompts
end

local function prunePromptCooldowns(now)
    if (now - lastCooldownPruneAt) < 30 then
        return
    end
    lastCooldownPruneAt = now
    for inst, ts in pairs(promptCooldowns) do
        if (now - ts) > 60 then
            promptCooldowns[inst] = nil
        end
    end
end

local function getRootPart()
    local char = LocalPlayer and LocalPlayer.Character
    return char and char:FindFirstChild("HumanoidRootPart")
end

local function matchesKeyword(text, keywords)
    if type(text) ~= "string" or #text == 0 then
        return false
    end
    local lower = string.lower(text)
    for _, kw in ipairs(keywords) do
        if string.find(lower, kw, 1, true) then
            return true
        end
    end
    return false
end

local function handleDayReportData(_data)
    if State.paused or not Config.get("f_day") then
        return
    end
    if State.send("dayContinue", {}, 1.0) then
        State.lastDayReport = nil
        task.defer(State.dismissDayReportModal)
        State.setDoing("Continued to next day")
    end
end

local REPAIR_KEYWORDS = { "repair", "fix", "perbaiki", "memperbaiki", "benerin", "rusak" }
local CLEAN_KEYWORDS = { "clean", "trash", "mop", "sweep", "bersih", "bersihkan", "sampah", "pel" }

local function hasMatchingLotPrompt(lotFolder, keywords, now)
    local prompts = ensureLotPromptIndex(lotFolder)
    for inst in pairs(prompts) do
        if not inst or not inst.Parent then
            prompts[inst] = nil
        elseif inst.Enabled and inst:GetAttribute("Visitor") ~= true then
            local last = promptCooldowns[inst]
            if not last or (now - last) >= 2.0 then
                local textMatch = matchesKeyword(inst.ActionText, keywords)
                    or matchesKeyword(inst.ObjectText, keywords)
                    or matchesKeyword(inst.Name, keywords)
                if textMatch and Movement.getPromptPosition(inst) then
                    return true
                end
            end
        end
    end
    return false
end

local function triggerLotPrompts(keywords, doingLabel)
    local lotFolder = Movement.getMyLotFolder()
    if not lotFolder then
        return false
    end
    local root = getRootPart()
    if not root then
        return false
    end

    local now = os.clock()
    prunePromptCooldowns(now)
    local prompts = ensureLotPromptIndex(lotFolder)
    local candidates = {}

    for inst in pairs(prompts) do
        if not inst or not inst.Parent then
            prompts[inst] = nil
        elseif inst.Enabled and inst:GetAttribute("Visitor") ~= true then
            local last = promptCooldowns[inst]
            if not last or (now - last) >= 2.0 then
                local textMatch = matchesKeyword(inst.ActionText, keywords)
                    or matchesKeyword(inst.ObjectText, keywords)
                    or matchesKeyword(inst.Name, keywords)
                if textMatch then
                    local pos = Movement.getPromptPosition(inst)
                    if pos then
                        table.insert(candidates, {
                            prompt = inst,
                            dist = (pos - root.Position).Magnitude,
                        })
                    end
                end
            end
        end
    end

    if #candidates == 0 then
        return false
    end

    table.sort(candidates, function(a, b)
        return a.dist < b.dist
    end)

    local target = candidates[1].prompt
    promptCooldowns[target] = now
    if Movement.triggerPrompt(target, Config.get("m_cafe")) then
        if doingLabel then
            State.setDoing(doingLabel)
        end
        return true
    end
    return false
end

-- ================= LIFECYCLE =================
function CafeService.init()
    State.setDayReportHandler(handleDayReportData)
    State.setDayReportSuppress(Config.get("f_day") == true)
end

function CafeService.hasPendingWork()
    if State.paused then
        return false
    end
    local snap = State.snap
    if type(snap) ~= "table" then
        return false
    end
    local lotFolder = Movement.getMyLotFolder()
    if not lotFolder then
        return false
    end
    local now = os.clock()
    if Config.get("f_repair") and hasMatchingLotPrompt(lotFolder, REPAIR_KEYWORDS, now) then
        return true
    end
    if Config.get("f_clean") and hasMatchingLotPrompt(lotFolder, CLEAN_KEYWORDS, now) then
        return true
    end
    return false
end

function CafeService.stepFast()
    if State.paused then
        return
    end

    local dayEnabled = Config.get("f_day") == true
    State.setDayReportSuppress(dayEnabled)

    local snap = State.snap
    if type(snap) ~= "table" then
        return
    end

    if Config.get("f_tut") and (State.lastTutorial ~= nil or snap.tutorial) then
        if State.send("tutSkip", {}, 5) then
            State.lastTutorial = nil
            State.setDoing("Skipped tutorial")
        end
    end

    if dayEnabled and State.lastDayReport ~= nil then
        handleDayReportData(State.lastDayReport)
    end

    if Config.get("f_offline") and type(snap.offline) == "table" and (snap.offline.amount or 0) > 0 then
        if State.send("offlineClaim", {}, 10) then
            State.setDoing("Claimed offline cash")
        end
    end

    if Config.get("f_group") and snap.groupClaimed == false then
        if State.send("groupClaim", {}, 30) then
            State.setDoing("Claimed group reward")
        end
    end

    if Config.get("f_open") and snap.open == false then
        if State.send("setOpen", { open = true }, 3) then
            State.setDoing("Opened cafe")
        end
    end

    if Config.get("f_price") then
        State.send("priceFairAll", {}, 15)
    end
end

function CafeService.stepWorld()
    if State.paused then
        return
    end

    local snap = State.snap
    if type(snap) ~= "table" then
        return
    end

    if Config.get("f_repair") then
        if triggerLotPrompts(REPAIR_KEYWORDS, "Repairing station") then
            return
        end
    end

    if Config.get("f_clean") then
        triggerLotPrompts(CLEAN_KEYWORDS, "Cleaning trash")
    end
end

function CafeService.step()
    CafeService.stepFast()
    CafeService.stepWorld()
end

function CafeService.destroy()
    disconnectLotIndex()
    promptCooldowns = newWeakKeyTable()
    lastCooldownPruneAt = 0
    State.setDayReportHandler(nil)
    State.setDayReportSuppress(false)
end

return CafeService
