-- ================= SERVICES =================
local Players = game:GetService("Players")
local Workspace = game:GetService("Workspace")

-- ================= MODULE =================
local Blink = require("blink")
local Config = require("config")
local State = require("state")

local CafeService = {}
local LocalPlayer = Players.LocalPlayer
local promptCooldowns = {}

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

local function triggerMatchingPrompts(keywords, doingLabel)
    if not fireproximityprompt then
        return
    end
    local root = getRootPart()
    if not root then
        return
    end

    local now = os.clock()
    local myLotId = LocalPlayer and LocalPlayer:GetAttribute("LotId")

    for _, inst in ipairs(Workspace:GetDescendants()) do
        if inst:IsA("ProximityPrompt") and inst.Enabled and Blink.isPromptOnMyLot(inst) then
            local last = promptCooldowns[inst]
            if not last or (now - last) >= 1.5 then
                local textMatch = matchesKeyword(inst.ActionText, keywords)
                    or matchesKeyword(inst.ObjectText, keywords)
                    or matchesKeyword(inst.Name, keywords)
                if textMatch then
                    local pos = Blink.getPromptPosition(inst)
                    if pos then
                        local dist = (pos - root.Position).Magnitude
                        local lotId = inst:GetAttribute("LotId")
                        local onLotOrNear = (myLotId ~= nil and lotId == myLotId) or (dist <= 80)
                        if onLotOrNear then
                            promptCooldowns[inst] = now
                            if Blink.triggerPrompt(inst, 0.35) and doingLabel then
                                State.setDoing(doingLabel)
                            end
                            return
                        end
                    end
                end
            end
        end
    end
end

function CafeService.init()
    State.setDayReportHandler(handleDayReportData)
    State.setDayReportSuppress(Config.get("f_day") == true)
end

function CafeService.step()
    local dayEnabled = Config.get("f_day") == true
    State.setDayReportSuppress(dayEnabled)

    if State.paused then
        return
    end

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

    if Config.get("f_repair") then
        triggerMatchingPrompts({ "repair", "fix", "perbaiki", "memperbaiki", "benerin", "rusak" }, "Repairing station")
    end

    if Config.get("f_clean") then
        triggerMatchingPrompts({ "clean", "trash", "mop", "sweep", "bersih", "bersihkan", "sampah", "pel" }, "Cleaning trash")
    end
end

function CafeService.destroy()
    promptCooldowns = {}
    State.setDayReportHandler(nil)
    State.setDayReportSuppress(false)
end

return CafeService
