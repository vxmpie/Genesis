-- --- Services ---
local GuiService = game:GetService("GuiService")
local PathfindingService = game:GetService("PathfindingService")
local Players = game:GetService("Players")
local ReplicatedStorage = game:GetService("ReplicatedStorage")
local Workspace = game:GetService("Workspace")
local VirtualInputManager = nil
pcall(function()
    VirtualInputManager = game:GetService("VirtualInputManager")
end)

-- --- Modules ---
local Config = require("config")
local Movement = require("movement")
local Registry = require("registry")
local State = require("state")
local Watcher = require("watcher")

-- --- Constants ---
local LocalPlayer = Players.LocalPlayer
local STAT_QUEST_ORDER = { BT = 1, FS = 2, PP = 3, MS = 4, JF = 5 }

-- --- Module ---
local QuestService = {}

local lastMainAttemptAt = 0
local isClaimingMain = false
local mainBackoffUntil = 0
local mainFailStreak = 0
local lastDailyAttemptAt = 0
local lastCollectionAttemptAt = 0
local lastIndexAttemptAt = 0
local isClaimingCollections = false
local isClaimingIndex = false
local isClaimingSpecial = false
local isAcceptingSpecial = false
local lastTutorialAttemptAt = 0
local tutorialAllDone = false
local tutorialInFlight = false
local periodicClaimAttemptAt = {}
local isClaimingPeriodic = {}
local collectionClaimBackoffUntil = {}
local lastSpecialNpcTalkAt = 0
local lastSpecialClaimAt = 0
local lastSpecialAcceptAt = 0
local specialAcceptBackoffUntil = {}
local specialClaimBackoffUntil = {}
local promoState = {
    starterPackDismissAt = 0,
    tokenGiftClaimAt = 0,
    tokenGiftAskForClaimAt = 0,
    legacyTrophyAt = 0,
    mobFarmableChecker = nil,
}
local prioritizedCacheByStat = {}

function QuestService.setMobFarmableChecker(fn)
    promoState.mobFarmableChecker = type(fn) == "function" and fn or nil
end
local lastPromotedDailyKey = nil
local lastStickyPeriodic = { key = nil, questType = nil, at = 0, cacheKeyBase = "" }
local sprintState = {
    active = false,
    questType = nil,
    questKey = nil,
    stat = nil,
    resetSec = nil,
    etaSec = nil,
}

local function clearSprintState()
    sprintState.active = false
    sprintState.questType = nil
    sprintState.questKey = nil
    sprintState.stat = nil
    sprintState.resetSec = nil
    sprintState.etaSec = nil
end

function QuestService.getSprintStatus()
    return {
        active = sprintState.active == true,
        questType = sprintState.questType,
        questKey = sprintState.questKey,
        stat = sprintState.stat,
        resetSec = sprintState.resetSec,
        etaSec = sprintState.etaSec,
    }
end

local function isPreResetSprintCandidate(t)
    if type(t) ~= "table" or t.eligible ~= true or t.met == true then
        return false
    end
    if t.questType ~= "Daily" and t.questType ~= "Weekly" then
        return false
    end
    local rSec = tonumber(t.resetSec) or 0
    local eSec = tonumber(t.etaSec) or 0
    return rSec > 0 and rSec <= 21600 and eSec > 0 and eSec <= (rSec * 0.88)
end

local function pickPreResetSprintTarget(bucketTargets, skipMsJf, concurrentMsJfBlocked, filterStat)
    if Config.get("q_pre_reset_sprint") == false then
        return nil
    end
    local best = nil
    for _, pBucket in ipairs({ "Daily", "Weekly" }) do
        local rows = bucketTargets[pBucket]
        if type(rows) == "table" then
            for _, t in ipairs(rows) do
                local isSkippedMsJf = skipMsJf
                    and (t.statCode == "MS" or t.statCode == "JF")
                    and not concurrentMsJfBlocked
                if (not isSkippedMsJf)
                    and (filterStat == nil or t.statCode == filterStat)
                    and isPreResetSprintCandidate(t)
                then
                    if best == nil then
                        best = t
                    else
                        local rNew = tonumber(t.resetSec) or math.huge
                        local rBest = tonumber(best.resetSec) or math.huge
                        local evNew = tonumber(t.evTokensPerHr) or 0
                        local evBest = tonumber(best.evTokensPerHr) or 0
                        if rNew ~= rBest then
                            if rNew < rBest then
                                best = t
                            end
                        elseif evNew ~= evBest then
                            if evNew > evBest then
                                best = t
                            end
                        elseif (tonumber(t.etaSec) or math.huge) < (tonumber(best.etaSec) or math.huge) then
                            best = t
                        end
                    end
                end
            end
        end
    end
    return best
end

local function invalidatePrioritizedCache()
    prioritizedCacheByStat = {}
    lastPromotedDailyKey = nil
    lastStickyPeriodic.key = nil
    lastStickyPeriodic.questType = nil
    lastStickyPeriodic.at = 0
    lastStickyPeriodic.cacheKeyBase = ""
    clearSprintState()
end

local function unwrapItemQty(raw)
    if type(raw) == "number" then
        return raw
    end
    if type(raw) == "table" then
        return tonumber(raw.Amount or raw.Count or raw.Value or raw.Qty) or 0
    end
    return tonumber(raw) or 0
end

local function isBodyChainEquipped()
    local char = State.getCharacter()
    if char and char:FindFirstChild("BTWeight") ~= nil then
        return true
    end
    local btAttr = LocalPlayer and tonumber(LocalPlayer:GetAttribute("SPTS_BT_Weight")) or 0
    if btAttr > 0 then
        return true
    end
    local charAttr = char and tonumber(char:GetAttribute("SPTS_BT_Weight")) or 0
    if charAttr > 0 then
        return true
    end
    local data = State.getClientData()
    local eqBt = type(data) == "table" and (tonumber(data.EquippedBTWeight or data.BTWeight) or 0) or 0
    return eqBt > 0
end

local function isSurvivalBusy()
    return State.isDead == true
        or State.isEvading == true
        or State.isCombatRetreating == true
        or State.isUltraInstinctDodging == true
        or State.uiDodgeHopRequested == true
end

-- --- Main Quest Inspection ---
local function getNextMainQuest()
    local qInfo = Registry.getQuestInfo()
    local curNo = State.getStat("MainQuestNo")
    local nextNo = curNo + 1
    local q = type(qInfo) == "table" and (qInfo[nextNo] or qInfo[tostring(nextNo)]) or nil
    return nextNo, q
end

local function isMainQuestReady(q)
    if q == nil then
        return false
    end
    if State.getStat("MainQuestNo") == 0 then
        return true
    end
    local data = State.getClientData()
    local qd = type(data) == "table" and data.QuestData or nil
    local mq = type(qd) == "table" and qd.MainQuest or nil
    if type(mq) == "table" then
        if tonumber(mq.No) == 0 or mq.Done == true then
            return true
        end
    end
    local reqs = Registry.parseMainQuestReqs(q)
    if #reqs == 0 then
        return false
    end
    for _, r in ipairs(reqs) do
        if r.met ~= true then
            return false
        end
    end
    return true
end

function QuestService.isMainQuestReady()
    local _, q = getNextMainQuest()
    return isMainQuestReady(q)
end

function QuestService.getMainQuestSummary()
    local nextNo, q = getNextMainQuest()
    if not q then
        return string.format("Main Quest #%d (Complete / Loading)", State.getStat("MainQuestNo"))
    end
    if State.getStat("MainQuestNo") == 0 then
        return "Quest #1: Talk to Sath (Intro) [READY]"
    end
    local reqs = Registry.parseMainQuestReqs(q)
    local parts = {}
    for _, r in ipairs(reqs) do
        local label = r.statCode or r.key
        table.insert(parts, string.format("%s: %s/%s", tostring(label), State.formatNumber(r.current), State.formatNumber(r.req)))
    end
    local readyStr = isMainQuestReady(q) and " [READY]" or ""
    return string.format("Quest #%d%s (%s)", nextNo, readyStr, #parts > 0 and table.concat(parts, ", ") or "No Reqs")
end

function QuestService.getDetailedMainQuestText()
    local curNo = State.getStat("MainQuestNo")
    local nextNo, q = getNextMainQuest()
    if not q then
        return string.format('<font color="#4ADE80"><b>Sath Main Quest #%d</b></font>\nAll Main Quests Completed (or loading data).', curNo)
    end
    if curNo == 0 then
        return '<font color="#4ADE80"><b>Sath Main Quest #1 [READY TO CLAIM]</b></font>\nTalk to Sath (Intro) [READY]'
    end
    local reqs = Registry.parseMainQuestReqs(q)
    local ready = isMainQuestReady(q)
    local headerColor = ready and "#4ADE80" or "#F5B82E"
    local statusTag = ready and " [READY TO CLAIM]" or ""
    local lines = {
        string.format('<font color="%s"><b>Sath Main Quest #%d%s</b></font>', headerColor, nextNo, statusTag),
    }
    if #reqs == 0 then
        table.insert(lines, "Waiting for quest requirement metadata...")
    else
        for _, r in ipairs(reqs) do
            local pct = (r.req > 0) and math.min(100, math.floor((r.current / r.req) * 100)) or 0
            local name = (r.headerTxt and #r.headerTxt > 0) and r.headerTxt or tostring(r.statCode or r.key)
            local tag = r.met and "[DONE]" or "[IN PROGRESS]"
            table.insert(lines, string.format(
                "%s: %s / %s (%d%%) %s",
                State.escapeRichText(name),
                State.formatNumber(r.current),
                State.formatNumber(r.req),
                pct,
                tag
            ))
        end
    end
    if mainBackoffUntil > os.clock() then
        table.insert(lines, string.format("Retry cooldown: %ds", math.ceil(mainBackoffUntil - os.clock())))
    end
    return table.concat(lines, "\n")
end

function QuestService.getSpecialQuestStatus(q)
    if type(q) ~= "table" then
        return "[Locked]", "Unavailable"
    end
    if q.claimed == true or q.done == true then
        return "[DONE]", "Completed"
    end
    if q.readyToClaim == true then
        return "[READY]", "Ready to Claim"
    end
    if q.started ~= true then
        return "[Not Accepted]", "Not Accepted"
    end
    if q.allMet == true then
        return "[READY]", "Ready to Claim"
    end
    local minReady = tonumber(Config.get("event_min_readiness_pct")) or 1
    local pct = tonumber(q.readinessPct) or 0
    local detail = (pct >= minReady) and "Active - Eligible to Farm" or "Active - Need More Power"
    return "[Active]", detail
end

function QuestService.getSpecialQuestText()
    local snap = Registry.getLiveEventsSnapshot()
    local quests = type(snap) == "table" and snap.quests or nil
    local lines = {}
    if type(quests) == "table" and #quests > 0 then
        for _, q in ipairs(quests) do
            local status = QuestService.getSpecialQuestStatus(q)
            local pct = tonumber(q.readinessPct) or 0
            table.insert(lines, string.format("%s: %.1f%% %s", tostring(q.name or q.id), pct, status))
        end
        return table.concat(lines, "\n")
    end

    local data = State.getClientData()
    local qd = type(data) == "table" and type(data.QuestData) == "table" and data.QuestData or nil
    local sqData = qd and qd.SpecialQuest or nil
    local sqCfg = Registry.getSpecialQuestConfig()
    if type(sqData) ~= "table" then
        return "Special Quest: None active"
    end
    for qId, entry in pairs(sqData) do
        if type(entry) == "table" then
            local title = tostring(entry.Name or entry.Title or qId)
            if type(sqCfg) == "table" then
                local meta = (type(sqCfg.Quests) == "table" and sqCfg.Quests[qId]) or sqCfg[qId]
                if type(meta) == "table" and (meta.Name or meta.Title) then
                    title = tostring(meta.Name or meta.Title)
                end
            end
            local prog = tonumber(entry.Progress or entry.Cur or entry.Value) or 0
            local req = tonumber(entry.Req or entry.Goal or entry.Max) or 0
            local status = entry.Claim == true and " [DONE]" or (req > 0 and prog >= req and " [READY]" or "")
            if req > 0 then
                table.insert(lines, string.format("%s: %s/%s%s", title, State.formatNumber(prog), State.formatNumber(req), status))
            else
                table.insert(lines, string.format("%s%s", title, status))
            end
        end
    end
    if #lines == 0 then
        return "Special Quest: None active"
    end
    table.sort(lines)
    return table.concat(lines, "\n")
end

-- --- Natural Sath Dialog Helpers ---
local function getQuestScreenGui()
    local pg = LocalPlayer and LocalPlayer:FindFirstChild("PlayerGui")
    return pg and pg:FindFirstChild("ScreenGui") or nil
end

local function getSathTalkButton()
    local sg = getQuestScreenGui()
    local btn = sg and sg:FindFirstChild("QuestTalkBtn") or nil
    if btn and btn.Visible == true then
        local npcVal = btn:FindFirstChild("Npc")
        if npcVal and tostring(npcVal.Value) == "Sath" then
            return btn
        end
    end
    return nil
end

local function getQuestMsgFrame()
    local sg = getQuestScreenGui()
    local frame = sg and sg:FindFirstChild("QuestMsgFrame") or nil
    if frame and frame.Visible == true then
        return frame
    end
    return nil
end

local function fireSignalConnections(sig, checkFn)
    if type(getconnections) ~= "function" or not sig then
        return 0, nil
    end
    local okConns, conns = pcall(getconnections, sig)
    if not okConns or type(conns) ~= "table" then
        return 0, okConns and nil or tostring(conns)
    end
    local count = #conns
    local lastErr = nil
    for _, conn in ipairs(conns) do
        if conn then
            local firedOk = false
            if type(conn.Fire) == "function" then
                local okFire, errFire = pcall(function()
                    conn:Fire()
                end)
                if okFire then
                    firedOk = true
                else
                    lastErr = tostring(errFire)
                end
                if checkFn and checkFn() then
                    return count, lastErr
                end
            end
            if (not firedOk) and type(conn.Function) == "function" then
                local okFn, errFn = pcall(conn.Function)
                if not okFn then
                    lastErr = tostring(errFn)
                end
                if checkFn and checkFn() then
                    return count, lastErr
                end
            end
        end
    end
    return count, lastErr
end

local function clickGuiButton(btn)
    if not btn then
        return false
    end
    local clicked = false
    if select(1, fireSignalConnections(btn.Activated)) > 0 then
        clicked = true
    end
    if not clicked and select(1, fireSignalConnections(btn.MouseButton1Click)) > 0 then
        clicked = true
    end
    if not clicked and type(firesignal) == "function" then
        if pcall(firesignal, btn.Activated) or pcall(firesignal, btn.MouseButton1Click) then
            clicked = true
        end
    end
    if not clicked and VirtualInputManager then
        pcall(function()
            local pos = btn.AbsolutePosition
            local size = btn.AbsoluteSize
            local sg = btn:FindFirstAncestorOfClass("ScreenGui")
            local insetY = (sg and sg.IgnoreGuiInset) and 0 or GuiService:GetGuiInset().Y
            local cx = pos.X + (size.X * 0.5)
            local cy = pos.Y + (size.Y * 0.5) + insetY
            VirtualInputManager:SendMouseButtonEvent(cx, cy, 0, true, game, 1)
            task.wait(0.05)
            VirtualInputManager:SendMouseButtonEvent(cx, cy, 0, false, game, 1)
            clicked = true
        end)
    end
    return clicked
end

local function advanceQuestDialogPage(liveFrame, nextBtn)
    if not (liveFrame and nextBtn) then
        return false
    end
    local pageVal = liveFrame:FindFirstChild("Page")
    local beforePage = pageVal and tonumber(pageVal.Value) or nil

    local function didAdvance()
        if getQuestMsgFrame() == nil then
            return true
        end
        if pageVal ~= nil and tonumber(pageVal.Value) ~= beforePage then
            return true
        end
        return false
    end

    local buttons = {}
    for _, child in ipairs(liveFrame:GetChildren()) do
        if child.Name == "Btn" then
            table.insert(buttons, child)
        end
    end
    if #buttons == 0 then
        table.insert(buttons, nextBtn)
    end

    local lastErr = nil
    for _, btn in ipairs(buttons) do
        local _, err = fireSignalConnections(btn.Activated, didAdvance)
        if err then
            lastErr = err
        end
        if didAdvance() then
            return true, nil
        end
    end
    task.wait(0.06)
    if didAdvance() then
        return true, nil
    end

    for _, btn in ipairs(buttons) do
        local _, err2 = fireSignalConnections(btn.MouseButton2Click, didAdvance)
        if err2 then
            lastErr = err2
        end
        if didAdvance() then
            return true, nil
        end
        local _, err1 = fireSignalConnections(btn.MouseButton1Click, didAdvance)
        if err1 then
            lastErr = err1
        end
        if didAdvance() then
            return true, nil
        end
    end
    task.wait(0.06)
    if didAdvance() then
        return true, nil
    end

    if type(firesignal) == "function" then
        for _, btn in ipairs(buttons) do
            pcall(firesignal, btn.Activated)
            pcall(firesignal, btn.MouseButton2Click)
        end
        task.wait(0.06)
        if didAdvance() then
            return true
        end
    end

    if VirtualInputManager then
        pcall(function()
            local sg = getQuestScreenGui()
            local insetY = (sg and sg.IgnoreGuiInset) and 0 or GuiService:GetGuiInset().Y
            local pos = nextBtn.AbsolutePosition
            local size = nextBtn.AbsoluteSize
            local cx = pos.X + (size.X * 0.5)
            local cy = pos.Y + (size.Y * 0.5) + insetY
            VirtualInputManager:SendMouseButtonEvent(cx, cy, 0, true, game, 1)
            task.wait(0.05)
            VirtualInputManager:SendMouseButtonEvent(cx, cy, 0, false, game, 1)
        end)
        task.wait(0.06)
        if didAdvance() then
            return true
        end

        pcall(function()
            VirtualInputManager:SendKeyEvent(true, Enum.KeyCode.Space, false, game)
            task.wait(0.05)
            VirtualInputManager:SendKeyEvent(false, Enum.KeyCode.Space, false, game)
        end)
        task.wait(0.06)
        if didAdvance() then
            return true, nil
        end
    end

    return didAdvance(), lastErr
end

local function walkToSathNatural(sathPos)
    local liveWeight = State.getServerMovementStats()
    if (tonumber(liveWeight) or 0) > 0 then
        State.fireRemote({ "EquipWeight_Request", 0 })
        task.wait(0.15)
    end
    local walkDeadline = os.clock() + 10.0
    local nudged = false
    local hrp = State.getHRP()
    local hum = State.getHumanoid()
    if not (hrp and hum) then
        return getSathTalkButton() ~= nil
    end

    local path = PathfindingService:CreatePath({
        AgentRadius = 2,
        AgentHeight = 5,
        AgentCanJump = true,
    })
    local okPath = pcall(function()
        path:ComputeAsync(hrp.Position, sathPos)
    end)

    if okPath and path.Status == Enum.PathStatus.Success then
        local waypoints = path:GetWaypoints()
        for idx, wp in ipairs(waypoints) do
            if not State.running or isSurvivalBusy() or os.clock() >= walkDeadline then
                break
            end
            if getSathTalkButton() then
                break
            end
            if idx > 1 or (wp.Position - hrp.Position).Magnitude > 2.5 then
                if wp.Action == Enum.PathWaypointAction.Jump then
                    hum.Jump = true
                end
                hum:MoveTo(wp.Position)
                local wpDeadline = math.min(walkDeadline, os.clock() + 3.0)
                while os.clock() < wpDeadline and State.running and (not isSurvivalBusy()) do
                    if getSathTalkButton() then
                        break
                    end
                    local curHrp = State.getHRP()
                    if not curHrp or (curHrp.Position - wp.Position).Magnitude <= 4.0 then
                        break
                    end
                    task.wait(0.12)
                end
            end
        end
    end

    while os.clock() < walkDeadline and State.running and (not isSurvivalBusy()) do
        if getSathTalkButton() then
            break
        end
        local curHrp = State.getHRP()
        local curHum = State.getHumanoid()
        if not (curHrp and curHum) then
            break
        end
        local dist = (curHrp.Position - sathPos).Magnitude
        if dist <= 5.0 and not nudged then
            nudged = true
            curHum:MoveTo(sathPos + Vector3.new(2, 0, 0))
            task.wait(0.24)
            curHum:MoveTo(sathPos)
        else
            curHum:MoveTo(sathPos)
        end
        task.wait(0.12)
    end

    local stopHrp = State.getHRP()
    local stopHum = State.getHumanoid()
    if stopHrp and stopHum then
        stopHum:MoveTo(stopHrp.Position)
    end
    if isSurvivalBusy() then
        return false
    end
    return getSathTalkButton() ~= nil
end

-- --- Manual & Auto Claimers ---
function QuestService.claimMainNow(force)
    if State.isQuestTalking or State.isRollingPack == true then
        return false
    end
    local nextNo, q = getNextMainQuest()
    if (not force) and State.getStat("MainQuestNo") == 0 and State.isSaveLoaded() ~= true then
        return false
    end
    if (not force) and (not isMainQuestReady(q)) then
        return false
    end
    if (not force) and (State.isCombatEngaged == true or isSurvivalBusy()) then
        return false
    end

    local sathNpc = nil
    for _, npc in ipairs(Registry.getNPCs()) do
        if string.find(string.lower(npc.name), "sath", 1, true) then
            sathNpc = npc
            break
        end
    end
    if not sathNpc then
        return false
    end

    local beforeNo = State.getStat("MainQuestNo")
    local succeeded = false
    local clicksSent = 0
    local lastAdvErr = nil

    State.isQuestTalking = true
    State.questTalkTarget = "Sath"
    local okRun, runErr = pcall(function()
        Movement.setNoclip(false)
        Movement.hideSkyPad()

        local char = State.getCharacter()
        if char and (char:FindFirstChild("Meditate") or char:FindFirstChild("Meditating")) then
            State.fireRemote({ "Meditation_Request", false })
        end
        local hum = State.getHumanoid()
        if isBodyChainEquipped() then
            State.fireRemote({ "BTWeight_Request", 0 }, { priority = true })
            task.wait(0.12)
        end
        if hum then
            pcall(function()
                hum:UnequipTools()
            end)
        end

        Movement.tpToSafeZone()
        task.wait(0.25)

        if walkToSathNatural(sathNpc.position) then
            task.wait(0.35 + (math.random() * 0.20))
            local curHrp = State.getHRP()
            local sathPart = Workspace:FindFirstChild("SathPart", true)
            local refPos = (sathPart and sathPart:IsA("BasePart")) and sathPart.Position or sathNpc.position
            local distOk = (curHrp ~= nil and refPos ~= nil and (curHrp.Position - refPos).Magnitude <= 18)
            local touchOk = true
            local rc = (type(Registry.getRemoteController) == "function") and Registry.getRemoteController() or nil
            local rcStorage = (type(rc) == "table" and type(rc.Storage) == "table") and rc.Storage or nil
            if rcStorage and rcStorage.TouchingQuestPart ~= nil then
                touchOk = (rcStorage.TouchingQuestPart == true)
            end
            if not touchOk then
                local touchDeadline = os.clock() + 0.50
                while os.clock() < touchDeadline and State.running and (not isSurvivalBusy()) do
                    local liveRc = (type(Registry.getRemoteController) == "function") and Registry.getRemoteController() or nil
                    local liveStorage = (type(liveRc) == "table" and type(liveRc.Storage) == "table") and liveRc.Storage or nil
                    if liveStorage and liveStorage.TouchingQuestPart == true then
                        touchOk = true
                        break
                    end
                    task.wait(0.10)
                end
            end
            local talkBtn = (distOk and touchOk) and getSathTalkButton() or nil
            if talkBtn then
                clickGuiButton(talkBtn)
            end

            local msgDeadline = os.clock() + 2.5
            local msgFrame = nil
            while os.clock() < msgDeadline and State.running do
                msgFrame = getQuestMsgFrame()
                if msgFrame then
                    break
                end
                task.wait(0.12)
            end

            if msgFrame then
                local clickDeadline = os.clock() + 35.0
                local stallCount = 0
                for _ = 1, 60 do
                    if not State.running or os.clock() >= clickDeadline then
                        break
                    end
                    if State.getStat("MainQuestNo") > beforeNo then
                        succeeded = true
                        break
                    end
                    local liveFrame = getQuestMsgFrame()
                    if not liveFrame then
                        break
                    end
                    local nextBtn = liveFrame:FindFirstChild("Btn")
                    if nextBtn then
                        local advanced, advErr = advanceQuestDialogPage(liveFrame, nextBtn)
                        if advErr then
                            lastAdvErr = advErr
                        end
                        clicksSent = clicksSent + 1
                        if advanced then
                            stallCount = 0
                        else
                            stallCount = stallCount + 1
                            if stallCount >= 4 then
                                break
                            end
                        end
                    else
                        stallCount = stallCount + 1
                        if stallCount >= 4 then
                            break
                        end
                    end
                    if getQuestMsgFrame() == nil then
                        break
                    end
                    task.wait(0.18 + (math.random() * 0.12))
                end
            end

            local settleDeadline = os.clock() + 3.5
            while os.clock() < settleDeadline and State.running do
                if State.getStat("MainQuestNo") > beforeNo then
                    succeeded = true
                    local cam = Workspace.CurrentCamera
                    if (not cam) or cam.CameraType ~= Enum.CameraType.Scriptable then
                        break
                    end
                end
                task.wait(0.15)
            end
            if State.getStat("MainQuestNo") > beforeNo then
                succeeded = true
            end
        end
    end)
    State.isQuestTalking = false
    State.questTalkTarget = nil

    if not okRun then
        Watcher.recordAction("QUEST_ERR", tostring(runErr))
    end

    if succeeded then
        mainFailStreak = 0
        mainBackoffUntil = 0
        invalidatePrioritizedCache()
        Watcher.recordAction("QUEST", "Claimed Sath Main Quest #" .. tostring(nextNo))
        return true
    end

    if not succeeded then
        local liveFrame = getQuestMsgFrame()
        if liveFrame then
            pcall(function()
                liveFrame.Visible = false
            end)
        end
        local hum = State.getHumanoid()
        if hum then
            pcall(function()
                if hum.WalkSpeed == 0 then
                    hum.WalkSpeed = 16
                end
                if hum.JumpPower == 0 then
                    hum.JumpPower = 50
                end
            end)
        end
        local cam = Workspace.CurrentCamera
        if cam and cam.CameraType == Enum.CameraType.Scriptable then
            pcall(function()
                cam.CameraType = Enum.CameraType.Custom
                if hum then
                    cam.CameraSubject = hum
                end
            end)
        end
    end

    mainFailStreak = mainFailStreak + 1
    local backoffSec = math.min(30, mainFailStreak * 10)
    mainBackoffUntil = os.clock() + backoffSec
    local remFrame = getQuestMsgFrame()
    local remPageVal = remFrame and remFrame:FindFirstChild("Page")
    local hasGC = type(getconnections) == "function"
    local actConns = 0
    local m2Conns = 0
    local msgPreview = ""
    if remFrame then
        local remBtn = remFrame:FindFirstChild("Btn")
        if hasGC and remBtn then
            pcall(function()
                actConns = #getconnections(remBtn.Activated)
                m2Conns = #getconnections(remBtn.MouseButton2Click)
            end)
        end
        local msgTxt = remFrame:FindFirstChild("MsgTxt")
        if msgTxt and type(msgTxt.Text) == "string" then
            msgPreview = string.sub(msgTxt.Text, 1, 24)
        end
    end
    Watcher.recordAction(
        "QUEST",
        string.format(
            "Sath Quest #%d turn-in unchanged (clicks=%d, frameOpen=%s, page=%s, hasGC=%s, actConns=%d, m2Conns=%d, msg=%q, err=%s); backoff %ds",
            nextNo,
            clicksSent,
            tostring(remFrame ~= nil),
            tostring(remPageVal and remPageVal.Value or nil),
            tostring(hasGC),
            actConns,
            m2Conns,
            msgPreview,
            tostring(lastAdvErr or "none"),
            backoffSec
        )
    )
    return false
end

local function findPeriodicReq(info, dataKey, qKey)
    if type(info) ~= "table" then
        return 0
    end
    local qKeyStr = tostring(qKey)
    for _, statBucket in pairs(info) do
        if type(statBucket) == "table" then
            local sub = statBucket[dataKey]
            if type(sub) == "table" then
                local meta = sub[qKey] or sub[qKeyStr]
                if type(meta) == "table" then
                    local req = tonumber(meta.req or meta.Req or meta.Goal or meta.Max) or 0
                    if req > 0 then
                        return req
                    end
                end
            end
        end
    end
    local topMeta = info[qKey] or info[qKeyStr]
    if type(topMeta) == "table" then
        return tonumber(topMeta.req or topMeta.Req or topMeta.Goal or topMeta.Max) or 0
    end
    return 0
end

function QuestService.getSecondsUntilPeriodicReset(questType, nowUtcEpoch)
    local nowServer = nil
    if nowUtcEpoch == nil then
        local okSrv, srvTime = pcall(function()
            return Workspace:GetServerTimeNow()
        end)
        if okSrv and type(srvTime) == "number" and srvTime > 0 then
            nowServer = math.floor(srvTime)
        end
    end
    local epoch = tonumber(nowUtcEpoch) or nowServer or os.time()
    local t = os.date("!*t", epoch)
    local secOfDay = (t.hour * 3600) + (t.min * 60) + t.sec
    local targetSec = 5 * 3600
    if questType == "Weekly" then
        local daysUntilSat = (7 - t.wday) % 7
        if daysUntilSat == 0 and secOfDay >= targetSec then
            daysUntilSat = 7
        end
        return math.max(1, (daysUntilSat * 86400) + (targetSec - secOfDay))
    end
    if secOfDay < targetSec then
        return math.max(1, targetSec - secOfDay)
    end
    return math.max(1, (86400 - secOfDay) + targetSec)
end

local function parsePeriodicRewardValue(val)
    if type(val) == "number" then
        return (val > 0 and val == val and val ~= math.huge) and val or 0
    elseif type(val) == "string" then
        local parsed = (type(State.parseShorthand) == "function") and State.parseShorthand(val) or (tonumber(val) or 0)
        return (type(parsed) == "number" and parsed > 0 and parsed == parsed and parsed ~= math.huge) and parsed or 0
    elseif type(val) == "table" then
        local nested = val.Token or val.Tokens
        if nested ~= nil then
            return parsePeriodicRewardValue(nested)
        end
    end
    return 0
end

local function readRewardFromMeta(meta)
    if type(meta) ~= "table" then
        return 0
    end
    for _, field in ipairs({ "reward", "Reward", "Token", "Tokens", "RewardToken", "RewardTokens" }) do
        local v = parsePeriodicRewardValue(meta[field])
        if v > 0 then
            return v
        end
    end
    return 0
end

local function extractPeriodicRewardTokens(info, dataKey, qKey, questType)
    if type(info) == "table" then
        local qKeyStr = tostring(qKey)
        for _, statBucket in pairs(info) do
            if type(statBucket) == "table" then
                local sub = statBucket[dataKey]
                if type(sub) == "table" then
                    local meta = sub[qKey] or sub[qKeyStr]
                    local reward = readRewardFromMeta(meta)
                    if reward > 0 then
                        return reward
                    end
                end
            end
        end
        local topReward = readRewardFromMeta(info[qKey] or info[qKeyStr])
        if topReward > 0 then
            return topReward
        end
    end
    local tier = tonumber(string.match(tostring(qKey or ""), "(%d+)$")) or 1
    local exp = math.clamp(tier - 1, 0, 5)
    local base = (questType == "Weekly") and 50000 or 10000
    return math.min(25000000, base * (3 ^ exp))
end

local function claimPeriodic(remoteTag, dataKey)
    if isClaimingPeriodic[dataKey] == true then
        return 0
    end
    local data = State.getClientData()
    local qd = data and data.QuestData or nil
    local bag = type(qd) == "table" and qd[dataKey] or nil
    if type(bag) ~= "table" then
        return 0
    end
    local info = Registry.getDailyWeeklyInfo()
    local now = os.clock()
    local readyKeys = {}
    for qKey, entry in pairs(bag) do
        local cdKey = remoteTag .. ":" .. tostring(qKey)
        if type(entry) == "table" and entry.Claim ~= true and (periodicClaimAttemptAt[cdKey] or 0) <= now then
            local prog = tonumber(entry.Progress or entry.Cur or entry.Value) or 0
            local req = tonumber(entry.req or entry.Req or entry.Max or entry.Goal) or 0
            if req <= 0 then
                req = findPeriodicReq(info, dataKey, qKey)
            end
            if req > 0 and prog >= req then
                table.insert(readyKeys, qKey)
            end
        end
    end
    if #readyKeys == 0 then
        return 0
    end
    isClaimingPeriodic[dataKey] = true
    task.spawn(function()
        local claimed = 0
        local ok, err = pcall(function()
            for idx, qKey in ipairs(readyKeys) do
                if not State.running then
                    break
                end
                local cdKey = remoteTag .. ":" .. tostring(qKey)
                if State.fireRemote({ remoteTag, qKey, "Claim" }) then
                    periodicClaimAttemptAt[cdKey] = os.clock() + 15.0
                    claimed = claimed + 1
                end
                if idx < #readyKeys then
                    task.wait(0.45)
                end
            end
            if claimed > 0 then
                invalidatePrioritizedCache()
                Watcher.recordAction("QUEST", string.format("Claimed %d %s quest(s)", claimed, remoteTag))
            end
        end)
        isClaimingPeriodic[dataKey] = false
        if not ok then
            Watcher.recordAction("QUEST", "claimPeriodic err: " .. tostring(err))
        end
    end)
    return #readyKeys
end

local function extractPeriodicStatCode(qKey)
    local prefix = string.match(tostring(qKey or ""), "^([A-Z]+)")
    if prefix == "FS" or prefix == "BT" or prefix == "PP" or prefix == "MS" or prefix == "JF" then
        return prefix
    end
    return nil
end

local function collectPeriodicTargets(questType, dataKey)
    local out = {}
    local meta = {
        metadataLoading = false,
        alivePending = 0,
        disabledMobPending = 0,
    }
    local data = State.getClientData()
    local qd = type(data) == "table" and data.QuestData or nil
    if type(qd) ~= "table" then
        meta.metadataLoading = true
        return out, meta
    end
    local bag = qd[dataKey]
    if type(bag) ~= "table" then
        return out, meta
    end
    local info = Registry.getDailyWeeklyInfo()
    local infoMissing = (type(info) ~= "table" or next(info) == nil)
    local hasUnclaimed = false
    for _, entry in pairs(bag) do
        if type(entry) == "table" and entry.Claim ~= true then
            hasUnclaimed = true
            break
        end
    end
    if infoMissing and hasUnclaimed then
        meta.metadataLoading = true
    end
    local etaFilter = Config.get("q_periodic_eta_filter") ~= false
    local resetGateEnabled = Config.get("q_periodic_reset_gate") ~= false
    local resetSec = QuestService.getSecondsUntilPeriodicReset(questType)
    local maxEtaMin = (questType == "Weekly")
        and (tonumber(Config.get("q_weekly_max_eta_min")) or 720)
        or (tonumber(Config.get("q_daily_max_eta_min")) or 120)
    local allowMob = Config.get("q_auto_periodic_mob") == true
    for qKey, entry in pairs(bag) do
        if type(entry) == "table" and entry.Claim ~= true then
            local keyStr = tostring(qKey)
            local isAliveQuest = string.match(keyStr, "^AL%d*$") ~= nil
            local isMobQuest = (not isAliveQuest) and string.sub(keyStr, 1, 2) == "MK"
            local statCode = (isMobQuest or isAliveQuest) and nil or extractPeriodicStatCode(qKey)
            if isAliveQuest then
                local prog = tonumber(entry.Progress or entry.Cur or entry.Value) or 0
                local req = tonumber(entry.req or entry.Req or entry.Max or entry.Goal) or 0
                if req <= 0 then
                    req = findPeriodicReq(info, dataKey, qKey)
                end
                if req > 0 then
                    local met = prog >= req
                    local remaining = math.max(0, req - prog)
                    local pct = math.clamp((prog / req) * 100, 0, 100)
                    if not met then
                        meta.alivePending = meta.alivePending + 1
                    end
                    table.insert(out, {
                        questType = questType,
                        kind = "alive",
                        questKey = keyStr,
                        name = string.format("%s (%s)", questType, keyStr),
                        statCode = nil,
                        current = prog,
                        req = req,
                        remaining = remaining,
                        etaSec = remaining * 60,
                        resetSec = resetSec,
                        met = met,
                        inProgress = not met,
                        eligible = false,
                        infeasible = false,
                        rateSource = "alive_timer",
                        readinessPct = pct,
                    })
                elseif infoMissing then
                    meta.metadataLoading = true
                end
            elseif isMobQuest then
                local prog = tonumber(entry.Progress or entry.Cur or entry.Value) or 0
                local req = tonumber(entry.req or entry.Req or entry.Max or entry.Goal) or 0
                if req <= 0 then
                    req = findPeriodicReq(info, dataKey, qKey)
                end
                if allowMob and req > 0 then
                    local met = prog >= req
                    local remaining = math.max(0, req - prog)
                    local rollingKills = tonumber(State.getRollingRatePerSec("Kills", false)) or 0
                    if rollingKills ~= rollingKills or rollingKills == math.huge or rollingKills < 0 then
                        rollingKills = 0
                    end
                    local killRate = (rollingKills > 0.1) and rollingKills or 0.75
                    local rateSrc = (rollingKills > 0.1) and "rolling_kills" or "mob_est"
                    local estSec = (remaining <= 0) and 0 or (remaining / killRate)
                    local etaCapFeasible = (not etaFilter) or (maxEtaMin <= 0) or (estSec <= (maxEtaMin * 60))
                    local resetFeasible = (not resetGateEnabled) or (estSec <= (resetSec * 0.92))
                    local mobFarmable = true
                    if type(promoState.mobFarmableChecker) == "function" then
                        local okMf, resMf = pcall(promoState.mobFarmableChecker)
                        mobFarmable = (not okMf) or (resMf == true)
                    end
                    local feasible = etaCapFeasible and resetFeasible and mobFarmable
                    local skipReason = (not mobFarmable) and "no_safe_zone"
                        or ((not resetFeasible) and "reset_deadline"
                        or ((not etaCapFeasible) and "eta_cap" or nil))
                    local rewardTokens = extractPeriodicRewardTokens(info, dataKey, keyStr, questType)
                    local evTokensPerHr = (estSec < math.huge) and (rewardTokens / math.max(estSec / 3600, 0.05)) or 0
                    local pct = math.clamp((prog / req) * 100, 0, 100)
                    table.insert(out, {
                        questType = questType,
                        kind = "extra",
                        isPeriodicMob = true,
                        questKey = keyStr,
                        name = string.format("%s (%s)", questType, keyStr),
                        statCode = nil,
                        current = prog,
                        req = req,
                        remaining = remaining,
                        etaSec = estSec,
                        resetSec = resetSec,
                        rewardTokens = rewardTokens,
                        evTokensPerHr = evTokensPerHr,
                        skipReason = skipReason,
                        met = met,
                        eligible = (not met) and feasible,
                        infeasible = (not met) and (not feasible),
                        capMin = maxEtaMin,
                        rateSource = rateSrc,
                        readinessPct = pct,
                    })
                elseif (not allowMob) and req > 0 and prog < req then
                    meta.disabledMobPending = meta.disabledMobPending + 1
                elseif infoMissing and req <= 0 then
                    meta.metadataLoading = true
                end
            elseif statCode then
                local prog = tonumber(entry.Progress or entry.Cur or entry.Value) or 0
                local req = tonumber(entry.req or entry.Req or entry.Max or entry.Goal) or 0
                if req <= 0 then
                    req = findPeriodicReq(info, dataKey, qKey)
                end
                if req > 0 then
                    local met = prog >= req
                    local remaining = math.max(0, req - prog)
                    local estRate, rateSrc = 0, "none"
                    if type(Registry.estimateStatRatePerSec) == "function" then
                        local r, src = Registry.estimateStatRatePerSec(statCode, { useColdEstimate = true })
                        estRate = tonumber(r) or 0
                        rateSrc = tostring(src or "estimated")
                    end
                    if estRate <= 0 then
                        estRate = tonumber(State.getRollingRatePerSec(statCode, false)) or 0
                        rateSrc = estRate > 0 and "session" or "none"
                    end
                    local curStatVal = tonumber(State.getStat(statCode)) or 0
                    local etaSec = (remaining <= 0) and 0 or ((estRate > 0) and (remaining / estRate) or math.huge)
                    if estRate > 0 and remaining > 0 and type(Registry.estimatePiecewiseEta) == "function" then
                        local okPw, pwSec = pcall(Registry.estimatePiecewiseEta, statCode, curStatVal + remaining, estRate)
                        if okPw and type(pwSec) == "number" and pwSec >= 0 and pwSec == pwSec then
                            etaSec = pwSec
                        end
                    end
                    local etaCapFeasible = (not etaFilter) or (maxEtaMin <= 0) or (etaSec <= (maxEtaMin * 60))
                    local resetFeasible = (not resetGateEnabled) or (etaSec <= (resetSec * 0.92))
                    local feasible = etaCapFeasible and resetFeasible
                    local skipReason = (not resetFeasible) and "reset_deadline" or ((not etaCapFeasible) and "eta_cap" or nil)
                    local rewardTokens = extractPeriodicRewardTokens(info, dataKey, keyStr, questType)
                    local evTokensPerHr = (etaSec < math.huge) and (rewardTokens / math.max(etaSec / 3600, 0.05)) or 0
                    local pct = math.clamp((prog / req) * 100, 0, 100)
                    table.insert(out, {
                        questType = questType,
                        kind = "stat",
                        questKey = keyStr,
                        name = string.format("%s (%s)", questType, keyStr),
                        statCode = statCode,
                        current = prog,
                        req = req,
                        remaining = remaining,
                        etaSec = etaSec,
                        resetSec = resetSec,
                        rewardTokens = rewardTokens,
                        evTokensPerHr = evTokensPerHr,
                        skipReason = skipReason,
                        met = met,
                        eligible = (not met) and feasible,
                        infeasible = (not met) and (not feasible),
                        capMin = maxEtaMin,
                        rateSource = rateSrc,
                        readinessPct = pct,
                    })
                elseif infoMissing then
                    meta.metadataLoading = true
                end
            end
        end
    end
    table.sort(out, function(a, b)
        if a.eligible ~= b.eligible then
            return a.eligible == true
        end
        local oa = STAT_QUEST_ORDER[a.statCode] or 6
        local ob = STAT_QUEST_ORDER[b.statCode] or 6
        if oa ~= ob then
            return oa < ob
        end
        local ea = tonumber(a.etaSec) or math.huge
        local eb = tonumber(b.etaSec) or math.huge
        if ea ~= eb then
            return ea < eb
        end
        if a.remaining ~= b.remaining then
            return a.remaining < b.remaining
        end
        if a.req ~= b.req then
            return a.req < b.req
        end
        return a.name < b.name
    end)
    return out, meta
end

function QuestService.getDailyQuestTargets()
    local out = collectPeriodicTargets("Daily", "DailyQuest")
    return out
end

function QuestService.getWeeklyQuestTargets()
    local out = collectPeriodicTargets("Weekly", "WeeklyQuest")
    return out
end

function QuestService.hasActionablePeriodicQuest()
    local allowMob = Config.get("q_auto_periodic_mob") ~= false
    local buckets = {
        { enabled = Config.get("q_auto_daily") ~= false, list = QuestService.getDailyQuestTargets() },
        { enabled = Config.get("q_auto_weekly") ~= false, list = QuestService.getWeeklyQuestTargets() },
    }
    for _, bucket in ipairs(buckets) do
        if bucket.enabled and type(bucket.list) == "table" then
            for _, row in ipairs(bucket.list) do
                if type(row) == "table" and row.eligible == true and row.met ~= true and row.kind ~= "alive" then
                    local keyLow = string.lower(tostring(row.questKey or row.name or ""))
                    local isIgnored = string.find(keyLow, "alive", 1, true) ~= nil
                        or string.find(keyLow, "playtime", 1, true) ~= nil
                        or string.find(keyLow, "pvp", 1, true) ~= nil
                        or string.find(keyLow, "killplayer", 1, true) ~= nil
                        or string.find(keyLow, "reputation", 1, true) ~= nil
                    if not isIgnored then
                        if (row.kind == "extra" or row.isPeriodicMob == true) and allowMob then
                            return true, "Mob", tostring(row.name or row.questKey or "Periodic Mob"), nil
                        elseif row.kind == "stat" and type(row.statCode) == "string" and #row.statCode > 0 then
                            return true, "Stat", tostring(row.name or row.questKey or row.statCode), row.statCode
                        end
                    end
                end
            end
        end
    end
    return false, nil, "", nil
end

function QuestService.getPeriodicFilterSummary()
    local daily, dailyMeta = collectPeriodicTargets("Daily", "DailyQuest")
    local weekly, weeklyMeta = collectPeriodicTargets("Weekly", "WeeklyQuest")
    local dailyEligible, dailySkipped = 0, 0
    local weeklyEligible, weeklySkipped = 0, 0
    local skippedDetails = {}
    local dailyCapMin = tonumber(Config.get("q_daily_max_eta_min")) or 120
    local weeklyCapMin = tonumber(Config.get("q_weekly_max_eta_min")) or 720
    for _, row in ipairs(daily) do
        if type(row) == "table" then
            if row.eligible == true then
                dailyEligible = dailyEligible + 1
            elseif row.infeasible == true then
                dailySkipped = dailySkipped + 1
                if row.kind == "stat" then
                    table.insert(skippedDetails, {
                        questType = "Daily",
                        questKey = tostring(row.questKey or row.name or ""),
                        statCode = row.statCode,
                        etaSec = tonumber(row.etaSec) or math.huge,
                        capMin = tonumber(row.capMin) or dailyCapMin,
                        skipReason = row.skipReason,
                        resetSec = tonumber(row.resetSec) or nil,
                    })
                end
            end
        end
    end
    for _, row in ipairs(weekly) do
        if type(row) == "table" then
            if row.eligible == true then
                weeklyEligible = weeklyEligible + 1
            elseif row.infeasible == true then
                weeklySkipped = weeklySkipped + 1
                if row.kind == "stat" then
                    table.insert(skippedDetails, {
                        questType = "Weekly",
                        questKey = tostring(row.questKey or row.name or ""),
                        statCode = row.statCode,
                        etaSec = tonumber(row.etaSec) or math.huge,
                        capMin = tonumber(row.capMin) or weeklyCapMin,
                        skipReason = row.skipReason,
                        resetSec = tonumber(row.resetSec) or nil,
                    })
                end
            end
        end
    end
    table.sort(skippedDetails, function(a, b)
        local ea = tonumber(a.etaSec) or math.huge
        local eb = tonumber(b.etaSec) or math.huge
        if ea ~= eb then
            return ea < eb
        end
        return tostring(a.questKey) < tostring(b.questKey)
    end)
    while #skippedDetails > 6 do
        table.remove(skippedDetails)
    end
    local alivePending = ((dailyMeta and dailyMeta.alivePending) or 0) + ((weeklyMeta and weeklyMeta.alivePending) or 0)
    local disabledMobPending = ((dailyMeta and dailyMeta.disabledMobPending) or 0) + ((weeklyMeta and weeklyMeta.disabledMobPending) or 0)
    local metadataLoading = ((dailyMeta and dailyMeta.metadataLoading) == true) or ((weeklyMeta and weeklyMeta.metadataLoading) == true)
    return {
        dailyEligible = dailyEligible,
        dailySkipped = dailySkipped,
        weeklyEligible = weeklyEligible,
        weeklySkipped = weeklySkipped,
        totalSkipped = dailySkipped + weeklySkipped,
        skippedDetails = skippedDetails,
        promotedDailyKey = lastPromotedDailyKey,
        alivePending = alivePending,
        disabledMobPending = disabledMobPending,
        metadataLoading = metadataLoading,
    }
end

function QuestService.getMainQuestTargets()
    local out = {}
    local curNo = State.getStat("MainQuestNo")
    local nextNo, q = getNextMainQuest()
    if not q or curNo == 0 then
        return out
    end
    local reqs = Registry.parseMainQuestReqs(q)
    for _, r in ipairs(reqs) do
        local reqVal = tonumber(r.req) or 0
        local curVal = tonumber(r.current) or 0
        local pct = reqVal > 0 and math.clamp((curVal / reqVal) * 100, 0, 100) or 100
        table.insert(out, {
            questType = "Main",
            kind = r.kind,
            key = tostring(r.key or ""),
            name = string.format("Main #%d", nextNo),
            statCode = r.statCode,
            current = curVal,
            req = reqVal,
            remaining = math.max(0, reqVal - curVal),
            met = r.met == true,
            eligible = r.met ~= true,
            readinessPct = pct,
        })
    end
    table.sort(out, function(a, b)
        if a.met ~= b.met then
            return a.met ~= true
        end
        local oa = STAT_QUEST_ORDER[a.statCode] or 6
        local ob = STAT_QUEST_ORDER[b.statCode] or 6
        if oa ~= ob then
            return oa < ob
        end
        if a.req ~= b.req then
            return a.req < b.req
        end
        return tostring(a.key or "") < tostring(b.key or "")
    end)
    return out
end

function QuestService.getUnderlyingLongTermStat()
    local order = {
        tostring(Config.get("q_priority_1") or "Daily"),
        tostring(Config.get("q_priority_2") or "Main"),
        tostring(Config.get("q_priority_3") or "Weekly"),
        tostring(Config.get("q_priority_4") or "Special"),
    }
    for _, bucket in ipairs(order) do
        if bucket == "Main" or bucket == "Special" then
            local targets = (bucket == "Main") and QuestService.getMainQuestTargets() or QuestService.getSpecialQuestTargets()
            for _, t in ipairs(targets) do
                if t.eligible == true and type(t.statCode) == "string" and #t.statCode > 0 and t.statCode ~= "MS" and t.statCode ~= "JF" then
                    return t.statCode, true
                end
            end
        end
    end
    return tostring(Config.get("tr_fallback_stat") or "BT"), false
end

function QuestService.getSpecialQuestTargets()
    local out = {}
    if Config.get("event_auto_farm_enabled") ~= true then
        return out
    end
    local snap = Registry.getLiveEventsSnapshot()
    if type(snap) ~= "table" then
        return out
    end
    local hasActiveEvent = #(snap.activeEvents or {}) > 0
    local minReady = tonumber(Config.get("event_min_readiness_pct")) or 1
    local orderedQuests = {}
    for _, q in ipairs(snap.quests or {}) do
        table.insert(orderedQuests, q)
    end
    table.sort(orderedQuests, function(a, b)
        local aStartedStat = (a.started == true and a.isPaid ~= true)
        local bStartedStat = (b.started == true and b.isPaid ~= true)
        if aStartedStat ~= bStartedStat then
            return aStartedStat
        end
        if (a.isPaid == true) ~= (b.isPaid == true) then
            return a.isPaid ~= true
        end
        return tostring(a.id or "") < tostring(b.id or "")
    end)
    for _, q in ipairs(orderedQuests) do
        local skipUnacceptedPaid = (q.isPaid == true and q.started ~= true)
        local readyPct = (q.started == true) and (q.readinessPct or 0) or (q.statReadinessPct or q.readinessPct or 0)
        if (not skipUnacceptedPaid) and q.claimed ~= true and q.done ~= true and q.readyToClaim ~= true and (q.started == true or hasActiveEvent) and readyPct >= minReady then
            for _, g in ipairs(q.goals or {}) do
                if g.met ~= true then
                    local isUnacceptedFromStart = (g.fromStart == true and q.started ~= true)
                    local isPvpKills = (g.kind == "Kills")
                    local hasStat = (type(g.statCode) == "string" and #g.statCode > 0)
                    local kind = isPvpKills and "pvp_kills" or (hasStat and "stat" or "extra")
                    table.insert(out, {
                        questType = "Special",
                        kind = kind,
                        name = tostring(q.name or q.id),
                        statCode = hasStat and g.statCode or nil,
                        current = g.current,
                        req = g.req,
                        remaining = math.max(0, (g.req or 0) - (g.current or 0)),
                        met = false,
                        fromStart = (g.fromStart == true),
                        eligible = (not isUnacceptedFromStart) and (not isPvpKills),
                        readinessPct = q.readinessPct or 0,
                    })
                end
            end
        end
    end
    return out
end

local function findPrioritizedTarget(filterStat, skipConcurrentRemoteMsJf)
    local now = os.clock()
    local order = {
        tostring(Config.get("q_priority_1") or "Daily"),
        tostring(Config.get("q_priority_2") or "Main"),
        tostring(Config.get("q_priority_3") or "Weekly"),
        tostring(Config.get("q_priority_4") or "Special"),
    }
    local qds = (type(Registry.getQuestDataStatus) == "function") and Registry.getQuestDataStatus() or nil
    local metadataLoading = type(qds) == "table" and (qds.periodicInfoLoaded ~= true or qds.questInfoLoaded ~= true or qds.clientDataLoaded ~= true)
    local cacheKey = table.concat({
        tostring(filterStat or "*"),
        tostring(skipConcurrentRemoteMsJf == true),
        table.concat(order, ","),
        tostring(Config.get("tr_concurrent_ms_jf") == true),
        tostring(Config.get("tr_concurrent_ms_jf_allow_stationary") == true),
        tostring(Config.get("surv_strict_stealth") == true),
        tostring(Config.get("tr_ms_jf_method") or "Remote"),
        tostring(Config.get("tr_fallback_stat") or "BT"),
        tostring(Config.get("event_auto_farm_enabled") == true),
        tostring(Config.get("q_auto_periodic_mob") == true),
        tostring(Config.get("q_periodic_eta_filter") ~= false),
        tostring(Config.get("q_periodic_reset_gate") ~= false),
        tostring(Config.get("q_periodic_ev_routing") ~= false),
        tostring(Config.get("q_pre_reset_sprint") ~= false),
        tostring(tonumber(Config.get("q_daily_max_eta_min")) or 120),
        tostring(tonumber(Config.get("q_weekly_max_eta_min")) or 720),
        tostring(tonumber(Config.get("event_min_readiness_pct")) or 1),
        tostring(metadataLoading),
        tostring(State.getStat("MainQuestNo")),
    }, "|")
    local cacheSlotKey = tostring(filterStat or "__ALL__")
    local slotCache = prioritizedCacheByStat[cacheSlotKey]
    if slotCache and slotCache.key == cacheKey and slotCache.at > 0 and (now - slotCache.at) < 1.0 then
        return slotCache.result
    end
    local getterMap = {
        Daily = QuestService.getDailyQuestTargets,
        Main = QuestService.getMainQuestTargets,
        Weekly = QuestService.getWeeklyQuestTargets,
        Special = QuestService.getSpecialQuestTargets,
    }
    local bucketTargets = {}
    for _, bucket in ipairs(order) do
        local getter = getterMap[bucket]
        if getter then
            bucketTargets[bucket] = getter()
        end
    end
    local function isUrgentDaily(t)
        if type(t) ~= "table" or t.questType ~= "Daily" then
            return false
        end
        local etaSec = tonumber(t.etaSec) or math.huge
        local resetSecNum = tonumber(t.resetSec) or 0
        local resetSecLim = tonumber(t.resetSec) or math.huge
        return etaSec <= (resetSecNum * 0.92) and resetSecLim <= (etaSec + 7200)
    end
    local evRoutingEnabled = Config.get("q_periodic_ev_routing") ~= false
    local underlyingStat = tostring(Config.get("tr_fallback_stat") or "BT")
    for _, bucket in ipairs(order) do
        local isPeriodicBucket = (bucket == "Daily" or bucket == "Weekly")
        if evRoutingEnabled and isPeriodicBucket then
            local evPool = {}
            for _, pBucket in ipairs({ "Daily", "Weekly" }) do
                local pRows = bucketTargets[pBucket]
                if type(pRows) == "table" then
                    for _, t in ipairs(pRows) do
                        if t.eligible == true and t.statCode ~= nil and t.statCode ~= "MS" and t.statCode ~= "JF" then
                            table.insert(evPool, t)
                        end
                    end
                end
            end
            if #evPool > 0 then
                table.sort(evPool, function(a, b)
                    local ua = isUrgentDaily(a)
                    local ub = isUrgentDaily(b)
                    if ua ~= ub then
                        return ua
                    end
                    local eva = tonumber(a.evTokensPerHr) or 0
                    local evb = tonumber(b.evTokensPerHr) or 0
                    if eva ~= evb then
                        return eva > evb
                    end
                    local ea = tonumber(a.etaSec) or math.huge
                    local eb = tonumber(b.etaSec) or math.huge
                    if ea ~= eb then
                        return ea < eb
                    end
                    if a.questType ~= b.questType then
                        return a.questType == "Daily"
                    end
                    return tostring(a.questKey or "") < tostring(b.questKey or "")
                end)
                underlyingStat = tostring(evPool[1].statCode)
                break
            end
        else
            local targets = bucketTargets[bucket]
            if targets then
                local found = false
                for _, t in ipairs(targets) do
                    if t.eligible == true and t.statCode ~= nil and t.statCode ~= "MS" and t.statCode ~= "JF" then
                        underlyingStat = tostring(t.statCode)
                        found = true
                        break
                    end
                end
                if found then
                    break
                end
            end
        end
    end
    local concurrentMsJfBlocked = (underlyingStat == "PP")
    local skipMsJf = skipConcurrentRemoteMsJf == true
        and (Config.get("surv_strict_stealth") ~= true or Config.get("tr_concurrent_ms_jf_allow_stationary") == true)
        and Config.get("tr_concurrent_ms_jf") == true
        and tostring(Config.get("tr_ms_jf_method") or "Remote") == "Remote"
    local weeklyBucketIdx = nil
    for i, b in ipairs(order) do
        if b == "Weekly" then
            weeklyBucketIdx = i
            break
        end
    end
    local nonPeriodicBeforeWeeklyEligible = false
    if weeklyBucketIdx ~= nil then
        for i = 1, weeklyBucketIdx - 1 do
            local b = order[i]
            if b == "Main" or b == "Special" then
                local rows = bucketTargets[b]
                if type(rows) == "table" then
                    local isExemptB = (b == "Main")
                    for _, t in ipairs(rows) do
                        local skippedB = skipMsJf
                            and isExemptB
                            and (t.statCode == "MS" or t.statCode == "JF")
                            and not (concurrentMsJfBlocked and isExemptB)
                        if t.eligible == true and not skippedB and (filterStat == nil or t.statCode == filterStat) then
                            nonPeriodicBeforeWeeklyEligible = true
                            break
                        end
                    end
                end
            end
            if nonPeriodicBeforeWeeklyEligible then
                break
            end
        end
    end
    local chosen = nil
    local chosenBucket = nil
    local chosenBucketIdx = nil
    local dailyBucketIdx = nil
    local sprintTarget = pickPreResetSprintTarget(bucketTargets, skipMsJf, concurrentMsJfBlocked, filterStat)
    if sprintTarget ~= nil then
        sprintTarget.preResetSprint = true
        chosen = sprintTarget
        chosenBucket = tostring(sprintTarget.questType or "Daily")
        for bIdx, bucket in ipairs(order) do
            if bucket == "Daily" and dailyBucketIdx == nil then
                dailyBucketIdx = bIdx
            end
            if bucket == chosenBucket and chosenBucketIdx == nil then
                chosenBucketIdx = bIdx
            end
        end
    else
        for bIdx, bucket in ipairs(order) do
            if bucket == "Daily" and dailyBucketIdx == nil then
                dailyBucketIdx = bIdx
            end
            local isPeriodicBucket = (bucket == "Daily" or bucket == "Weekly")
            if evRoutingEnabled and isPeriodicBucket then
                local evPool = (bucket == "Daily" and nonPeriodicBeforeWeeklyEligible)
                    and { "Daily" }
                    or { "Daily", "Weekly" }
                local evCandidates = {}
                for _, pBucket in ipairs(evPool) do
                    local pRows = bucketTargets[pBucket]
                    if type(pRows) == "table" then
                        for _, t in ipairs(pRows) do
                            local isSkippedMsJf = skipMsJf
                                and (t.statCode == "MS" or t.statCode == "JF")
                                and not concurrentMsJfBlocked
                            if t.eligible == true and not isSkippedMsJf and (filterStat == nil or t.statCode == filterStat) then
                                table.insert(evCandidates, t)
                            end
                        end
                    end
                end
                if #evCandidates > 0 then
                    table.sort(evCandidates, function(a, b)
                        local ua = isUrgentDaily(a)
                        local ub = isUrgentDaily(b)
                        if ua ~= ub then
                            return ua
                        end
                        local eva = tonumber(a.evTokensPerHr) or 0
                        local evb = tonumber(b.evTokensPerHr) or 0
                        if eva ~= evb then
                            return eva > evb
                        end
                        local ea = tonumber(a.etaSec) or math.huge
                        local eb = tonumber(b.etaSec) or math.huge
                        if ea ~= eb then
                            return ea < eb
                        end
                        if a.questType ~= b.questType then
                            return a.questType == "Daily"
                        end
                        return tostring(a.questKey or "") < tostring(b.questKey or "")
                    end)
                    chosen = evCandidates[1]
                    chosenBucket = tostring(chosen.questType or bucket)
                    chosenBucketIdx = bIdx
                    break
                end
            else
                local targets = bucketTargets[bucket]
                if targets then
                    for _, t in ipairs(targets) do
                        local isExemptBucket = (bucket == "Daily" or bucket == "Weekly" or bucket == "Main")
                        local isSkippedMsJf = skipMsJf
                            and isExemptBucket
                            and (t.statCode == "MS" or t.statCode == "JF")
                            and not (concurrentMsJfBlocked and isExemptBucket)
                        if t.eligible == true and not isSkippedMsJf and (filterStat == nil or t.statCode == filterStat) then
                            chosen = t
                            chosenBucket = bucket
                            chosenBucketIdx = bIdx
                            break
                        end
                    end
                end
                if chosen then
                    break
                end
            end
        end
    end
    local promotedDailyKey = nil
    local etaFilterEnabled = Config.get("q_periodic_eta_filter") ~= false
    local dailyMaxSec = (tonumber(Config.get("q_daily_max_eta_min")) or 120) * 60
    local weeklyMaxSec = (tonumber(Config.get("q_weekly_max_eta_min")) or 720) * 60
    local dailyPromoCapSec = math.min(20 * 3600, math.max(dailyMaxSec, weeklyMaxSec))
    local canCheckDailyPromo = etaFilterEnabled
        and dailyBucketIdx ~= nil
        and type(bucketTargets.Daily) == "table"
        and (
            (chosen ~= nil and chosenBucket == "Weekly" and chosenBucketIdx ~= nil and dailyBucketIdx < chosenBucketIdx)
            or (chosen == nil)
        )
    if canCheckDailyPromo then
        local weeklyEtaSec = (chosen ~= nil) and (tonumber(chosen.etaSec) or math.huge) or math.huge
        local maxAllowedEta = (chosen ~= nil) and math.min(20 * 3600, weeklyEtaSec) or dailyPromoCapSec
        local bestDaily = nil
        local bestDailyEta = math.huge
        for _, d in ipairs(bucketTargets.Daily) do
            if type(d) == "table"
                and d.kind == "stat"
                and d.infeasible == true
                and d.skipReason ~= "reset_deadline"
                and d.met ~= true
                and (filterStat == nil or d.statCode == filterStat)
            then
                local dEta = tonumber(d.etaSec) or math.huge
                local isSkippedMsJf = skipMsJf
                    and (d.statCode == "MS" or d.statCode == "JF")
                    and (not concurrentMsJfBlocked)
                if (not isSkippedMsJf)
                    and dEta > dailyMaxSec
                    and dEta <= maxAllowedEta
                    and ((chosen == nil) or (dEta < weeklyEtaSec))
                    and dEta < bestDailyEta
                then
                    bestDaily = d
                    bestDailyEta = dEta
                end
            end
        end
        if bestDaily ~= nil then
            bestDaily.promotedFromFilter = true
            chosen = bestDaily
            chosenBucket = "Daily"
            promotedDailyKey = tostring(bestDaily.questKey or "")
        end
    end
    if filterStat == nil then
        local stickyHeld = false
        if lastStickyPeriodic.key ~= nil
            and lastStickyPeriodic.cacheKeyBase == cacheKey
            and (now - lastStickyPeriodic.at) < 30.0
        then
            local higherNonPeriodic = (chosen ~= nil and chosen.questType ~= "Daily" and chosen.questType ~= "Weekly")
            local fasterUnskippedDaily = (chosen ~= nil and chosen.questType == "Daily" and chosen.promotedFromFilter ~= true and lastStickyPeriodic.questType ~= "Daily")
            if (not higherNonPeriodic) and (not fasterUnskippedDaily) then
                local stickyMatch = nil
                for _, pBucket in ipairs({ "Daily", "Weekly" }) do
                    local pRows = bucketTargets[pBucket]
                    if type(pRows) == "table" then
                        for _, row in ipairs(pRows) do
                            if type(row) == "table" and tostring(row.questKey or "") == lastStickyPeriodic.key and row.met ~= true and (row.eligible == true or row.promotedFromFilter == true) then
                                stickyMatch = row
                                break
                            end
                        end
                    end
                    if stickyMatch then
                        break
                    end
                end
                if stickyMatch ~= nil then
                    chosen = stickyMatch
                    promotedDailyKey = stickyMatch.promotedFromFilter and tostring(stickyMatch.questKey or "") or promotedDailyKey
                    stickyHeld = true
                end
            end
        end
        if not stickyHeld then
            if chosen ~= nil and (chosen.questType == "Daily" or chosen.questType == "Weekly") and chosen.questKey ~= nil then
                if lastStickyPeriodic.key ~= tostring(chosen.questKey) or lastStickyPeriodic.cacheKeyBase ~= cacheKey then
                    lastStickyPeriodic.at = now
                end
                lastStickyPeriodic.key = tostring(chosen.questKey)
                lastStickyPeriodic.questType = tostring(chosen.questType)
                lastStickyPeriodic.cacheKeyBase = cacheKey
            else
                lastStickyPeriodic.key = nil
                lastStickyPeriodic.questType = nil
                lastStickyPeriodic.at = 0
                lastStickyPeriodic.cacheKeyBase = ""
            end
        end
        lastPromotedDailyKey = promotedDailyKey
        if chosen ~= nil and Config.get("q_pre_reset_sprint") ~= false and isPreResetSprintCandidate(chosen) then
            sprintState.active = true
            sprintState.questType = chosen.questType
            sprintState.questKey = chosen.questKey
            sprintState.stat = chosen.statCode
            sprintState.resetSec = tonumber(chosen.resetSec)
            sprintState.etaSec = tonumber(chosen.etaSec)
        else
            clearSprintState()
        end
    end
    prioritizedCacheByStat[cacheSlotKey] = {
        at = now,
        key = cacheKey,
        result = chosen,
        promotedDailyKey = promotedDailyKey,
    }
    return chosen
end

function QuestService.getNextPrioritizedTarget()
    return findPrioritizedTarget(nil, true)
end

local function buildStatEtaPayload(statCode, questType, questLabel, current, req, isAbsoluteGoal)
    local curNum = tonumber(current) or 0
    local reqNum = tonumber(req) or 0
    local remaining = math.max(0, reqNum - curNum)
    local ratePerSec = tonumber(State.getRollingRatePerSec(statCode)) or 0
    local rawEstRate = (type(Registry.estimateStatRatePerSec) == "function")
        and Registry.estimateStatRatePerSec(statCode, { useColdEstimate = true })
        or 0
    local estRate = tonumber(rawEstRate) or 0
    if ratePerSec <= 0 or (estRate > 0 and ((State.activeTrainStat ~= statCode and State.activeTrainDualStat ~= statCode) or ratePerSec < estRate * 0.25)) then
        ratePerSec = math.max(ratePerSec, estRate)
    end
    local curStatVal = tonumber(State.getStat(statCode)) or 0
    local absTargetVal = isAbsoluteGoal and reqNum or (curStatVal + remaining)
    local linearEtaSec = (ratePerSec > 0) and (remaining / ratePerSec) or nil
    local etaSec = linearEtaSec
    local jumpCount = 0
    local nextJumpLabel = nil
    local nextJumpMult = nil
    local nextJumpReq = nil
    local pwSavedSec = 0

    if ratePerSec > 0 and absTargetVal > curStatVal and type(Registry.estimatePiecewiseEta) == "function" then
        local okPw, pwSec, pwInfo = pcall(Registry.estimatePiecewiseEta, statCode, absTargetVal, ratePerSec)
        if okPw and type(pwSec) == "number" and pwSec >= 0 and pwSec == pwSec and pwSec ~= math.huge then
            etaSec = pwSec
            if type(pwInfo) == "table" then
                jumpCount = tonumber(pwInfo.jumpCount) or 0
                nextJumpLabel = pwInfo.nextJumpLabel
                nextJumpMult = pwInfo.nextJumpMult
                nextJumpReq = pwInfo.nextJumpReq
                pwSavedSec = tonumber(pwInfo.savedSec) or 0
            end
        end
    end

    local etaShortText = etaSec and State.formatDuration(etaSec) or "Calculating..."
    local etaText = etaShortText
    if etaSec and jumpCount > 0 and pwSavedSec >= 300 and type(nextJumpLabel) == "string" and #nextJumpLabel > 0 then
        local jumpReqNum = tonumber(nextJumpReq)
        if jumpReqNum and jumpReqNum > 0 then
            etaText = string.format("%s (next x%s: %s @ %s)", etaShortText, State.formatNumber(tonumber(nextJumpMult) or 1), nextJumpLabel, State.formatNumber(jumpReqNum))
        else
            etaText = string.format("%s (next x%s: %s)", etaShortText, State.formatNumber(tonumber(nextJumpMult) or 1), nextJumpLabel)
        end
    end
    return {
        stat = statCode,
        questType = questType,
        questLabel = questLabel,
        current = curNum,
        req = reqNum,
        remaining = remaining,
        absTargetVal = absTargetVal,
        ratePerSec = ratePerSec,
        etaSec = etaSec,
        linearEtaSec = linearEtaSec,
        jumpCount = jumpCount,
        nextJumpLabel = nextJumpLabel,
        nextJumpMult = nextJumpMult,
        nextJumpReq = nextJumpReq,
        etaShortText = etaShortText,
        etaText = etaText,
        metadataLoading = false,
    }
end

local function buildFallbackEta(activeStat)
    local trMode = tostring(Config.get("tr_mode") or "")
    if trMode == "Target Queue" then
        local queue = {
            { stat = "FS", key = "tr_target_fs" },
            { stat = "BT", key = "tr_target_bt" },
            { stat = "PP", key = "tr_target_pp" },
            { stat = "MS", key = "tr_target_ms" },
            { stat = "JF", key = "tr_target_jf" },
        }
        for _, item in ipairs(queue) do
            local targetVal = State.parseShorthand(Config.get(item.key))
            local curVal = tonumber(State.getStat(item.stat)) or 0
            if targetVal > 0 and curVal < targetVal then
                return buildStatEtaPayload(item.stat, "TargetQueue", "Target Queue (" .. item.stat .. ")", curVal, targetVal, true)
            end
        end
    end
    local fallbackStat = activeStat or tostring(Config.get("tr_fallback_stat") or "BT")
    if fallbackStat and type(Registry.getNextTrainingBreakpoint) == "function" then
        local okBp, bp = pcall(Registry.getNextTrainingBreakpoint, fallbackStat)
        if okBp and type(bp) == "table" and (tonumber(bp.req) or 0) > 0 then
            local bpLabel = (type(bp.label) == "string" and #bp.label > 0) and bp.label or ("Next " .. tostring(fallbackStat) .. " Breakpoint")
            return buildStatEtaPayload(fallbackStat, "Breakpoint", "Breakpoint: " .. bpLabel, tonumber(bp.current) or State.getStat(fallbackStat), tonumber(bp.req) or 0, true)
        end
    end
    return nil
end

function QuestService.getActiveTrainingEta(activeStat)
    local target = nil
    if activeStat ~= nil then
        target = findPrioritizedTarget(activeStat, true)
    end
    if not target then
        target = QuestService.getNextPrioritizedTarget()
    end
    if not target then
        local pSum = QuestService.getPeriodicFilterSummary()
        local qds = (type(Registry.getQuestDataStatus) == "function") and Registry.getQuestDataStatus() or nil
        local isMetaLoading = (type(pSum) == "table" and pSum.metadataLoading == true)
            or (type(qds) == "table" and (qds.periodicInfoLoaded ~= true or qds.questInfoLoaded ~= true))
        if tostring(Config.get("tr_mode") or "") == "Target Queue" then
            local tqEta = buildFallbackEta(activeStat)
            if tqEta then
                return tqEta
            end
        end
        if isMetaLoading then
            return {
                stat = nil,
                questType = "Loading",
                questLabel = "Loading Quest Data",
                current = 0,
                req = 0,
                remaining = 0,
                ratePerSec = 0,
                etaSec = nil,
                etaShortText = "Loading...",
                etaText = "Loading Quest Data...",
                metadataLoading = true,
            }
        end
        local fbEta = buildFallbackEta(activeStat)
        if fbEta then
            fbEta.periodicFilter = pSum
            return fbEta
        end
        return nil
    end
    local statCode = target.statCode
    if not statCode then
        local etaSec = nil
        local etaShortText = "Mob Kills"
        local etaText = "Mob Kills"
        local rawEta = tonumber(target.etaSec)
        if target.kind == "alive" and target.etaSec then
            etaSec = target.etaSec
            etaShortText = State.formatDuration(target.etaSec)
            etaText = "Alive " .. State.formatDuration(target.etaSec)
        elseif target.kind == "extra" and rawEta and rawEta == rawEta and rawEta < math.huge and rawEta > 0 then
            etaSec = rawEta
            etaShortText = State.formatDuration(target.etaSec)
            etaText = State.formatDuration(target.etaSec) .. " (Mobs)"
        end
        return {
            stat = nil,
            questType = target.questType,
            questLabel = target.name,
            current = target.current or 0,
            req = target.req or 0,
            remaining = target.remaining or 0,
            ratePerSec = 0,
            etaSec = etaSec,
            etaShortText = etaShortText,
            etaText = etaText,
            metadataLoading = false,
        }
    end
    local isAbsoluteGoal = (target.questType == "Main")
        or (target.questType == "Special" and target.fromStart ~= true)
    return buildStatEtaPayload(statCode, target.questType, target.name, target.current, target.req, isAbsoluteGoal)
end

-- --- Special NPC Interaction ---
local function getSpecialNpcRemote()
    local mods = ReplicatedStorage:FindFirstChild("Modules")
    local sn = mods and mods:FindFirstChild("SpecialNpc")
    local rem = sn and sn:FindFirstChild("SpecialNpcRemote")
    if rem and rem:IsA("RemoteEvent") then
        return rem
    end
    return nil
end

function QuestService.tpToSpecialNpc(npcKey)
    local _, part = Registry.findSpecialNpcModel(npcKey)
    if not part then
        return false, "NPC model not found in Workspace"
    end
    Movement.tpTo(CFrame.new(part.Position + Vector3.new(0, 3, 4)), { skyPlatform = false })
    return true
end

local function getSpecialNpcMsgFrame()
    local sg = getQuestScreenGui()
    local frame = sg and sg:FindFirstChild("SpecialNpcMsgFrame") or nil
    if frame and frame.Visible == true then
        return frame
    end
    return nil
end

local function isSpecialQuestStateSatisfied(questId, expectClaim)
    if not questId then
        return false
    end
    local data = State.getClientData()
    local qd = type(data) == "table" and type(data.QuestData) == "table" and data.QuestData or nil
    local sq = qd and type(qd.SpecialQuest) == "table" and qd.SpecialQuest or nil
    local qEntry = sq and type(sq[questId]) == "table" and sq[questId] or nil
    if not qEntry then
        return false
    end
    local no = tonumber(qEntry.No) or 0
    if expectClaim == true then
        return no >= 2
    end
    return no >= 1
end

local function getSpecialNpcTalkButton(npcModel)
    if npcModel then
        local qBtn = npcModel:FindFirstChild("QuestTalkBtn", true)
        if qBtn and qBtn:IsA("GuiButton") then
            return qBtn
        end
    end
    local pg = LocalPlayer and LocalPlayer:FindFirstChild("PlayerGui")
    if pg then
        for _, guiName in ipairs({ "SpecialNpcGui", "SpecialNpcUI", "ScreenGui" }) do
            local gui = pg:FindFirstChild(guiName)
            if gui then
                local btn = gui:FindFirstChild("QuestTalkBtn", true)
                if btn and btn:IsA("GuiButton") and btn.Visible then
                    return btn
                end
            end
        end
    end
    return nil
end

local function advanceSpecialNpcDialogPage(frame, btn)
    local msgLbl = frame and frame:FindFirstChild("MsgTxt")
    local beforeText = (msgLbl and msgLbl:IsA("TextLabel")) and tostring(msgLbl.Text or "") or nil
    local function didAdvance()
        local live = getSpecialNpcMsgFrame()
        if not live then
            return true
        end
        if beforeText ~= nil and msgLbl and msgLbl:IsA("TextLabel") and tostring(msgLbl.Text or "") ~= beforeText then
            return true
        end
        return false
    end
    if btn and btn:IsA("GuiButton") then
        fireSignalConnections(btn.Activated, didAdvance)
        if didAdvance() then
            return true
        end
        task.wait(0.08)
        if didAdvance() then
            return true
        end
        fireSignalConnections(btn.MouseButton1Click, didAdvance)
        if didAdvance() then
            return true
        end
        fireSignalConnections(btn.MouseButton2Click, didAdvance)
        if didAdvance() then
            return true
        end
        if type(firesignal) == "function" then
            pcall(firesignal, btn.Activated)
            pcall(firesignal, btn.MouseButton1Click)
            task.wait(0.06)
            if didAdvance() then
                return true
            end
        end
    end
    if VirtualInputManager then
        pcall(function()
            VirtualInputManager:SendKeyEvent(true, Enum.KeyCode.Space, false, game)
            task.wait(0.04)
            VirtualInputManager:SendKeyEvent(false, Enum.KeyCode.Space, false, game)
        end)
        task.wait(0.06)
        if didAdvance() then
            return true
        end
        if btn and btn:IsA("GuiButton") then
            clickGuiButton(btn)
        end
    end
    return didAdvance()
end

local function runSpecialNpcTalkSequence(npcKey, talkDistance, questId, expectClaim)
    if State.isRollingPack == true then
        return false, "pack_roll_in_progress"
    end
    local rem = getSpecialNpcRemote()
    if not rem then
        return false, "SpecialNpcRemote not found"
    end
    local npcModel, part = Registry.findSpecialNpcModel(npcKey)
    if not part then
        return false, "NPC model not found in Workspace"
    end
    local hrp = State.getHRP()
    local prevCf = hrp and hrp.CFrame or nil
    local prevAirborne = (prevCf ~= nil and prevCf.Position.Y >= 40)
    local talkDist = tonumber(talkDistance) or 7.5
    local safeDist = math.max(3, math.min(talkDist - 1.5, 8))
    State.isQuestTalking = true
    State.questTalkTarget = tostring(npcKey)
    local okSeq, seqErr = pcall(function()
        local char = State.getCharacter()
        if char and (char:FindFirstChild("Meditate") or char:FindFirstChild("Meditating")) then
            State.fireRemote({ "Meditation_Request", false })
            task.wait(0.08)
        end
        local hum = State.getHumanoid()
        if isBodyChainEquipped() then
            State.fireRemote({ "BTWeight_Request", 0 }, { priority = true })
            task.wait(0.12)
        end
        if hum then
            pcall(function()
                hum:UnequipTools()
            end)
        end
        local liveWeight = State.getServerMovementStats()
        if (tonumber(liveWeight) or 0) > 0 then
            State.fireRemote({ "EquipWeight_Request", 0 })
            task.wait(0.12)
        end

        local curHrp = State.getHRP()
        if not curHrp or (curHrp.Position - part.Position).Magnitude > safeDist then
            Movement.tpTo(CFrame.new(part.Position + Vector3.new(0, 3, math.min(4, safeDist))), { skyPlatform = false })
            task.wait(0.20)
        end
        lastSpecialNpcTalkAt = os.clock()

        local sg = getQuestScreenGui()
        local talkBtn = nil
        local btnWaitDeadline = os.clock() + 0.8
        local targetKeyStr = tostring(npcKey)
        while os.clock() < btnWaitDeadline and (not isSurvivalBusy()) do
            local candidate = sg and sg:FindFirstChild("QuestTalkBtn") or nil
            if candidate and candidate:IsA("GuiButton") and candidate.Visible == true then
                local npcVal = candidate:FindFirstChild("Npc")
                if npcVal and tostring(npcVal.Value) == targetKeyStr then
                    talkBtn = candidate
                    break
                end
            end
            task.wait(0.10)
        end
        local triggeredBtn = false
        if talkBtn then
            triggeredBtn = (clickGuiButton(talkBtn) == true)
        end
        if not triggeredBtn then
            rem:FireServer({ "Talk", targetKeyStr })
            State.remoteCount = State.remoteCount + 1
        end

        local talkDeadline = os.clock() + 20.0
        local frame = nil
        local talkFallbackSent = false
        local waitDeadline = os.clock() + 3.5
        while os.clock() < waitDeadline and os.clock() < talkDeadline do
            if isSurvivalBusy() then
                break
            end
            frame = getSpecialNpcMsgFrame()
            if frame or isSpecialQuestStateSatisfied(questId, expectClaim) then
                break
            end
            if triggeredBtn == true and (not talkFallbackSent) and os.clock() >= (lastSpecialNpcTalkAt + 1.2) then
                rem:FireServer({ "Talk", targetKeyStr })
                State.remoteCount = State.remoteCount + 1
                talkFallbackSent = true
            end
            task.wait(0.10)
        end
        if frame and not isSurvivalBusy() then
            task.wait(0.15)
            local pageCount = 0
            while os.clock() < talkDeadline and pageCount < 24 do
                if isSurvivalBusy() then
                    break
                end
                frame = getSpecialNpcMsgFrame()
                if isSpecialQuestStateSatisfied(questId, expectClaim) then
                    break
                end
                if not frame then
                    if pageCount >= 1 and State.running then
                        local maxWait = (pageCount < 10) and 16.0 or 2.0
                        if os.clock() >= (talkDeadline - 1.0) then
                            talkDeadline = os.clock() + maxWait + 4.0
                        end
                        local showWaitStart = os.clock()
                        local showDeadline = showWaitStart + maxWait
                        while State.running and os.clock() < showDeadline do
                            if isSurvivalBusy() or isSpecialQuestStateSatisfied(questId, expectClaim) then
                                break
                            end
                            frame = getSpecialNpcMsgFrame()
                            if frame then
                                talkDeadline = math.max(talkDeadline, os.clock() + 12.0)
                                break
                            end
                            task.wait(0.20)
                        end
                    end
                    if (not State.running) or (not frame) or isSurvivalBusy() or isSpecialQuestStateSatisfied(questId, expectClaim) then
                        break
                    end
                end
                pageCount = pageCount + 1
                local btn = frame:FindFirstChild("Btn")
                advanceSpecialNpcDialogPage(frame, btn)
                task.wait(0.26)
            end
        end
        if getSpecialNpcMsgFrame() ~= nil or (not frame and not isSpecialQuestStateSatisfied(questId, expectClaim)) then
            rem:FireServer({ "TalkEnd", tostring(npcKey) })
            State.remoteCount = State.remoteCount + 1
        end
        if questId then
            local repDeadline = os.clock() + 1.5
            while os.clock() < repDeadline do
                if isSurvivalBusy() or isSpecialQuestStateSatisfied(questId, expectClaim) then
                    break
                end
                task.wait(0.10)
            end
        else
            task.wait(0.35)
        end
        if prevCf and (not isSurvivalBusy()) then
            Movement.tpTo(prevCf, { skyPlatform = prevAirborne })
        end
    end)
    State.isQuestTalking = false
    State.questTalkTarget = nil
    if not okSeq then
        return false, tostring(seqErr)
    end
    return true
end

function QuestService.purchaseSpecialNpcWithTimeCoins(npcKey)
    local okUp, upSvc = pcall(require, "services/upgrade_service")
    if not okUp or type(upSvc) ~= "table" or type(upSvc.buyEventNpcWithTimeCoins) ~= "function" then
        return false, "UpgradeService unavailable"
    end
    return upSvc.buyEventNpcWithTimeCoins(npcKey)
end

function QuestService.acceptSpecialQuestNow()
    local now = os.clock()
    if isAcceptingSpecial or State.isQuestTalking == true or State.isRollingPack == true or State.isCombatEngaged == true or isSurvivalBusy() then
        return false
    end
    if (now - lastSpecialAcceptAt) < 5.0 then
        return false
    end
    lastSpecialAcceptAt = now
    local snap = Registry.getLiveEventsSnapshot()
    local targetQuest = nil
    local targetNpc = nil
    for _, q in ipairs(snap.quests or {}) do
        if q.isPaid ~= true and q.claimed ~= true and q.done ~= true and q.started ~= true and q.readyToClaim ~= true and (specialAcceptBackoffUntil[q.id] or 0) <= now then
            for _, npc in ipairs(snap.npcs or {}) do
                if npc.questId == q.id and (specialAcceptBackoffUntil[npc.key] or 0) <= now then
                    targetQuest = q
                    targetNpc = npc
                    break
                end
            end
        end
        if targetQuest and targetNpc then
            break
        end
    end
    if not targetQuest or not targetNpc then
        return false
    end
    local _, npcPart = Registry.findSpecialNpcModel(targetNpc.key)
    if not npcPart then
        local untilAt = os.clock() + 30.0
        specialAcceptBackoffUntil[targetQuest.id] = untilAt
        specialAcceptBackoffUntil[targetNpc.key] = untilAt
        Watcher.recordAction("EVENT_QUEST", "Special NPC " .. tostring(targetNpc.key) .. " not found in Workspace")
        return false
    end

    isAcceptingSpecial = true
    local okTalk, talkErr = runSpecialNpcTalkSequence(targetNpc.key, targetNpc.talkDistance, targetQuest.id, false)
    isAcceptingSpecial = false
    if okTalk and type(Registry.invalidateLiveEventsCache) == "function" then
        Registry.invalidateLiveEventsCache()
    end
    if not okTalk then
        local untilAt = os.clock() + 30.0
        specialAcceptBackoffUntil[targetQuest.id] = untilAt
        specialAcceptBackoffUntil[targetNpc.key] = untilAt
        Watcher.recordAction("EVENT_QUEST", "Special Quest " .. tostring(targetQuest.name) .. " accept failed: " .. tostring(talkErr))
        return false
    end

    local data = State.getClientData()
    local qd = type(data) == "table" and type(data.QuestData) == "table" and data.QuestData or nil
    local sq = qd and type(qd.SpecialQuest) == "table" and qd.SpecialQuest or nil
    local qEntry = sq and type(sq[targetQuest.id]) == "table" and sq[targetQuest.id] or nil
    local started = qEntry and (tonumber(qEntry.No) or 0) > 0 or false
    if started then
        Watcher.recordAction("EVENT_QUEST", "Accepted Special Quest " .. tostring(targetQuest.name) .. " via " .. tostring(targetNpc.key))
        return true
    end
    local untilAt = os.clock() + 30.0
    specialAcceptBackoffUntil[targetQuest.id] = untilAt
    specialAcceptBackoffUntil[targetNpc.key] = untilAt
    Watcher.recordAction("EVENT_QUEST", "Special Quest " .. tostring(targetQuest.name) .. " accept pending (No=0), backing off 30s")
    return false
end

function QuestService.claimSpecialQuestNow(targetQuestId)
    local now = os.clock()
    if isClaimingSpecial or (now - lastSpecialClaimAt) < 10.0 or State.isQuestTalking == true or State.isRollingPack == true or State.isCombatEngaged == true or isSurvivalBusy() then
        return false
    end
    lastSpecialClaimAt = now
    local snap = Registry.getLiveEventsSnapshot()
    local readyNpc = nil
    local readyQuestId = nil
    local filterId = targetQuestId and tostring(targetQuestId) or nil
    for _, q in ipairs(snap.quests or {}) do
        local matchesFilter = (filterId == nil) or (tostring(q.id) == filterId)
        if matchesFilter and q.claimed ~= true and q.done ~= true and (q.readyToClaim == true or (q.started == true and q.allMet == true)) and (specialClaimBackoffUntil[q.id] or 0) <= now then
            for _, npc in ipairs(snap.npcs or {}) do
                if npc.questId == q.id and (specialClaimBackoffUntil[npc.key] or 0) <= now then
                    readyNpc = npc
                    readyQuestId = q.id
                    break
                end
            end
        end
        if readyNpc then
            break
        end
    end
    if not readyNpc then
        return false
    end
    isClaimingSpecial = true
    local okTalk = runSpecialNpcTalkSequence(readyNpc.key, readyNpc.talkDistance, readyQuestId, true)
    isClaimingSpecial = false
    if okTalk and type(Registry.invalidateLiveEventsCache) == "function" then
        Registry.invalidateLiveEventsCache()
    end
    if okTalk and isSpecialQuestStateSatisfied(readyQuestId, true) then
        invalidatePrioritizedCache()
        Watcher.recordAction("EVENT_QUEST", "Claimed Special Quest via " .. tostring(readyNpc.key))
        return true
    end
    local untilAt = os.clock() + 30.0
    specialClaimBackoffUntil[readyQuestId] = untilAt
    specialClaimBackoffUntil[readyNpc.key] = untilAt
    Watcher.recordAction("EVENT_QUEST", "Special Quest claim pending (No<2), backing off 30s")
    return false
end

function QuestService.claimDailyNow()
    return claimPeriodic("DLQ", "DailyQuest")
end

function QuestService.claimWeeklyNow()
    return claimPeriodic("WLQ", "WeeklyQuest")
end

function QuestService.claimCollectionsNow()
    local data = State.getClientData()
    if type(data) ~= "table" then
        return 0
    end
    local itemCfg = Registry.getItemConfig()
    local cfgItems = type(itemCfg) == "table" and itemCfg.Items or nil
    local owned = type(data.Items) == "table" and data.Items or {}
    local unlocks = type(data.UnlocksLog) == "table" and data.UnlocksLog.ItemIndex or {}
    local claimed = 0
    local sentGroup = {}
    local now = os.clock()

    if type(cfgItems) == "table" then
        for itemKey, qty in pairs(owned) do
            if unwrapItemQty(qty) > 0 then
                local meta = cfgItems[itemKey]
                if type(meta) == "table" and (meta.Type == "Wing" or meta.Type == "Aura" or meta.Type == "Armor") then
                    local hasGroup = (meta.ItemGroup ~= nil and tostring(meta.ItemGroup) ~= "")
                    local groupKey = hasGroup and tostring(meta.ItemGroup) or tostring(itemKey)
                    local isWingTierVariant = (meta.Type == "Wing" and hasGroup and tostring(meta.ItemGroup) ~= tostring(itemKey))
                    if isWingTierVariant or meta.NotCollectable ~= true then
                        local alreadyUnlocked = type(unlocks) == "table" and (unlocks[groupKey] == true or unlocks[itemKey] == true)
                        if not alreadyUnlocked and not sentGroup[groupKey] and (collectionClaimBackoffUntil[groupKey] or 0) <= now then
                            if claimed > 0 then
                                task.wait(0.15)
                            end
                            sentGroup[groupKey] = true
                            collectionClaimBackoffUntil[groupKey] = os.clock() + 30.0
                            if unwrapItemQty(owned[groupKey]) > 0 then
                                State.fireRemote({ "Claim_Collection_Reward", groupKey })
                            elseif isWingTierVariant then
                                State.fireRemote({ "Claim_Collection_Reward", groupKey, tostring(itemKey) })
                            else
                                State.fireRemote({ "Claim_Collection_Reward", groupKey })
                            end
                            claimed = claimed + 1
                            if claimed >= 8 then
                                break
                            end
                        end
                    end
                end
            end
        end
    end
    if claimed > 0 then
        Watcher.recordAction("COLLECTION", string.format("Claimed %d collection reward(s)", claimed))
    end
    return claimed
end

function QuestService.claimIndexSetsNow()
    if isClaimingIndex then
        return 0
    end
    local data = State.getClientData()
    local setInfo = Registry.getSetInfo()
    local evHub = Registry.getEventHub()
    local evSets = type(evHub) == "table" and type(evHub.Sets) == "table" and evHub.Sets or nil
    if type(data) ~= "table" or (type(setInfo) ~= "table" and type(evSets) ~= "table") then
        return 0
    end
    isClaimingIndex = true
    local claimed = 0
    local okRun, errRun = pcall(function()
        local claimedSets = type(data.UnlocksLog) == "table" and data.UnlocksLog.SetItemLog or {}
        local ownedItems = type(data.Items) == "table" and data.Items or {}
        local seenSetIds = {}

        local function tryClaimSetTable(tbl, isEventSet)
            if type(tbl) ~= "table" then
                return
            end
            for setId, meta in pairs(tbl) do
                if claimed >= 3 then
                    break
                end
                local idKey = tostring(setId)
                if not seenSetIds[idKey] and type(meta) == "table" and (not isEventSet or meta.Show ~= false) then
                    seenSetIds[idKey] = true
                    local already = type(claimedSets) == "table" and (claimedSets[idKey] == true or claimedSets[setId] == true)
                    if not already then
                        local reqItems = meta.SetItems or meta.Items or meta.Req
                        if type(reqItems) == "table" then
                            local allOwned = true
                            local count = 0
                            for _, reqKey in pairs(reqItems) do
                                count = count + 1
                                if unwrapItemQty(ownedItems[reqKey]) <= 0 then
                                    allOwned = false
                                    break
                                end
                            end
                            if count > 0 and allOwned then
                                if claimed > 0 then
                                    task.wait(0.15)
                                end
                                local payloadSetId = tonumber(setId) or setId
                                State.fireRemote({ "Claim_SetItem_Reward", payloadSetId })
                                claimed = claimed + 1
                            end
                        end
                    end
                end
            end
        end

        tryClaimSetTable(setInfo, false)
        tryClaimSetTable(evSets, true)
    end)
    isClaimingIndex = false
    if not okRun then
        Watcher.recordAction("INDEX", "claimIndexSetsNow err: " .. tostring(errRun))
    end
    if claimed > 0 then
        Watcher.recordAction("INDEX", string.format("Claimed %d Hunt Index set(s)", claimed))
    end
    return claimed
end

function QuestService.stepTutorial()
    if Config.get("q_auto_tutorial") ~= true or tutorialAllDone or tutorialInFlight or State.isSaveLoaded() ~= true then
        return false
    end
    local now = os.clock()
    if (now - lastTutorialAttemptAt) < 15.0 then
        return false
    end
    lastTutorialAttemptAt = now

    local tutRemote = ReplicatedStorage:FindFirstChild("TutorialRemote")
    if not tutRemote or not tutRemote:IsA("RemoteFunction") then
        return false
    end

    tutorialInFlight = true
    task.spawn(function()
        pcall(function()
            local okGet, tutData = pcall(function()
                return tutRemote:InvokeServer("get")
            end)
            if not okGet or type(tutData) ~= "table" then
                return
            end

            local completedMap = type(tutData.Completed) == "table" and tutData.Completed
                or (type(tutData.Steps) == "table" and tutData.Steps or tutData)
            local cfgSteps = nil
            pcall(function()
                local mods = ReplicatedStorage:FindFirstChild("Modules")
                local tutCfgMod = mods and mods:FindFirstChild("Tutorial_Config")
                if tutCfgMod and tutCfgMod:IsA("ModuleScript") then
                    local getter = getthreadidentity or getidentity or get_thread_identity or (syn and syn.get_thread_identity)
                    local setter = setthreadidentity or setidentity or set_thread_identity or (syn and syn.set_thread_identity)
                    local prevId = nil
                    if type(getter) == "function" then
                        local okId, id = pcall(getter)
                        if okId and type(id) == "number" then
                            prevId = id
                        end
                    end
                    local okReq, tutCfg = pcall(require, tutCfgMod)
                    if type(setter) == "function" then
                        local target = math.max(prevId or 8, 8)
                        if not pcall(setter, target) then
                            if prevId and prevId ~= target then
                                pcall(setter, prevId)
                            else
                                pcall(setter, 8)
                            end
                        end
                    end
                    if okReq and type(tutCfg) == "table" and type(tutCfg.Steps) == "table" then
                        cfgSteps = tutCfg.Steps
                    end
                end
            end)
            local foundPending = false
            if type(cfgSteps) == "table" then
                for k, v in pairs(cfgSteps) do
                    local stepId = (type(v) == "table" and (v.Id or v.id or v.StepId or v.stepId or v.Name)) or (type(v) == "string" and v) or k
                    if stepId ~= nil and completedMap[stepId] ~= true then
                        local lowId = string.lower(tostring(stepId))
                        if not string.find(lowId, "buy", 1, true) and not string.find(lowId, "robux", 1, true) then
                            foundPending = true
                            local okDone, resDone = pcall(function()
                                return tutRemote:InvokeServer("done", stepId)
                            end)
                            if okDone and resDone == true then
                                State.remoteCount = State.remoteCount + 1
                                Watcher.recordAction("TUTORIAL", "Completed tutorial step: " .. tostring(stepId))
                            end
                            return
                        end
                    end
                end
            else
                for k, v in pairs(completedMap) do
                    local stepId = nil
                    local isDone = true
                    if type(v) == "boolean" then
                        isDone = v
                        stepId = k
                    elseif type(v) == "table" then
                        isDone = (v.Done == true or v.Completed == true or v.done == true or v.completed == true)
                        stepId = v.Id or v.id or v.StepId or v.stepId or v.Name or k
                    end
                    if not isDone and stepId ~= nil then
                        local lowId = string.lower(tostring(stepId))
                        if not string.find(lowId, "buy", 1, true) and not string.find(lowId, "robux", 1, true) then
                            foundPending = true
                            local okDone, resDone = pcall(function()
                                return tutRemote:InvokeServer("done", stepId)
                            end)
                            if okDone and resDone == true then
                                State.remoteCount = State.remoteCount + 1
                                Watcher.recordAction("TUTORIAL", "Completed tutorial step: " .. tostring(stepId))
                            end
                            return
                        end
                    end
                end
            end

            if not foundPending then
                tutorialAllDone = true
                Watcher.recordAction("TUTORIAL", "All tutorial steps complete; paused polling")
            end
        end)
        tutorialInFlight = false
    end)
    return false
end

-- --- Auto Step ---
local function dismissStarterPackPopupIfVisible(now)
    if (now - promoState.starterPackDismissAt) < 5.0 then
        return
    end
    promoState.starterPackDismissAt = now
    pcall(function()
        local sg = getQuestScreenGui()
        local pg = LocalPlayer and LocalPlayer:FindFirstChild("PlayerGui")
        for _, frameName in ipairs({ "StarterPackFrame", "StarterPackFrame_Dark" }) do
            local spFrame = (sg and sg:FindFirstChild(frameName)) or (pg and pg:FindFirstChild(frameName, true)) or nil
            local popup = spFrame and spFrame:FindFirstChild("Popup") or nil
            if popup and popup:IsA("GuiObject") and popup.Visible == true then
                popup.Visible = false
            end
        end
    end)
end

local function stepLegacyTrophy(now)
    if Config.get("q_auto_claim_legacy_trophy") ~= true then
        return false
    end
    if Config.get("surv_auto_invis") == true
        or Config.get("surv_strict_stealth") == true
        or Config.get("surv_bloxy_guard") == true
        or State.isLocalInvisible() == true
    then
        return false
    end
    if isSurvivalBusy() or State.isRollingPack or State.isQuestTalking then
        return false
    end
    if (now - promoState.legacyTrophyAt) < 45.0 then
        return false
    end
    local ev = ReplicatedStorage:FindFirstChild("LegacyTrophyEvent")
    if not ev or not ev:IsA("RemoteEvent") then
        return false
    end
    local bp = LocalPlayer and LocalPlayer:FindFirstChildOfClass("Backpack")
    local char = State.getCharacter()
    local trophyTool = nil
    for _, container in ipairs({ char, bp }) do
        if container then
            for _, child in ipairs(container:GetChildren()) do
                if child:IsA("Tool") and child:GetAttribute("LegacyTier") ~= nil then
                    trophyTool = child
                    break
                end
            end
        end
        if trophyTool then
            break
        end
    end
    if not trophyTool then
        return false
    end
    promoState.legacyTrophyAt = now
    local okFire = pcall(function()
        ev:FireServer("Raise")
    end)
    if okFire then
        Watcher.recordAction("TROPHY", "LegacyTrophyEvent Raise triggered (" .. trophyTool.Name .. ")")
    end
    return okFire
end

function QuestService.stepAuto()
    local now = os.clock()
    dismissStarterPackPopupIfVisible(now)
    stepLegacyTrophy(now)
    if Config.get("q_auto_token_gift") ~= false then
        local giftInfo = State.getPendingTokenGiftInfo()
        local amt = type(giftInfo) == "table" and (tonumber(giftInfo.amount) or 0) or 0
        local giftKind = (type(giftInfo) == "table" and type(giftInfo.kind) == "string" and #giftInfo.kind > 0) and giftInfo.kind or nil
        local lastClaimedAt = type(giftInfo) == "table" and (tonumber(giftInfo.lastClaimedAt) or 0) or 0
        if amt > 0 and (now - promoState.tokenGiftClaimAt) >= 15.0 then
            local ok = State.fireRemote(giftKind and { "TokenGift_Request", "Claim", giftKind } or { "TokenGift_Request", "Claim" })
            if ok then
                promoState.tokenGiftClaimAt = now
                Watcher.recordAction("TOKEN_GIFT", string.format("Claiming v1.41 Token Gift (+%s%s)", State.formatNumber(amt), giftKind and (", " .. giftKind) or ""))
            end
        elseif lastClaimedAt > 0 and promoState.tokenGiftAskForClaimAt ~= lastClaimedAt and (now - lastClaimedAt) >= 3.2 then
            local ok = State.fireRemote({ "TokenGift_Request", "Ask" })
            if ok then
                promoState.tokenGiftAskForClaimAt = lastClaimedAt
                Watcher.recordAction("TOKEN_GIFT", "Re-asking TokenGift_Request after claim")
            end
        end
    end
    if Config.get("q_auto_main") == true and (not isClaimingMain) and (not State.isRollingPack) and (not isSurvivalBusy()) and now >= mainBackoffUntil and (now - lastMainAttemptAt) >= 4.0 then
        local _, q = getNextMainQuest()
        local mq0Unsaved = (State.getStat("MainQuestNo") == 0 and State.isSaveLoaded() ~= true)
        if (not mq0Unsaved) and isMainQuestReady(q) then
            lastMainAttemptAt = now
            isClaimingMain = true
            task.spawn(function()
                pcall(QuestService.claimMainNow, false)
                isClaimingMain = false
            end)
        end
    end
    if Config.get("q_auto_tutorial") == true then
        QuestService.stepTutorial()
    end
    if (now - lastDailyAttemptAt) >= 8.0 then
        lastDailyAttemptAt = now
        if Config.get("q_auto_daily") == true then
            QuestService.claimDailyNow()
        end
        if Config.get("q_auto_weekly") == true then
            QuestService.claimWeeklyNow()
        end
    end
    if Config.get("q_auto_collection") == true and (not isClaimingCollections) and (now - lastCollectionAttemptAt) >= 12.0 then
        lastCollectionAttemptAt = now
        isClaimingCollections = true
        task.spawn(function()
            pcall(QuestService.claimCollectionsNow)
            isClaimingCollections = false
        end)
    end
    if Config.get("q_auto_index") == true and (not isClaimingIndex) and (now - lastIndexAttemptAt) >= 15.0 then
        lastIndexAttemptAt = now
        task.spawn(function()
            pcall(QuestService.claimIndexSetsNow)
        end)
    end
    if Config.get("event_auto_accept_enabled") == true and (not isAcceptingSpecial) and (not State.isQuestTalking) and (not State.isRollingPack) and (not isSurvivalBusy()) and (now - lastSpecialAcceptAt) >= 15.0 then
        task.spawn(function()
            pcall(QuestService.acceptSpecialQuestNow)
        end)
    end
    if Config.get("event_auto_claim_enabled") == true and (not isClaimingSpecial) and (not State.isQuestTalking) and (not State.isRollingPack) and (not isSurvivalBusy()) and (now - lastSpecialClaimAt) >= 15.0 then
        task.spawn(function()
            pcall(QuestService.claimSpecialQuestNow)
        end)
    end
end

function QuestService.destroy()
    mainFailStreak = 0
    mainBackoffUntil = 0
    isClaimingMain = false
    isClaimingCollections = false
    isClaimingIndex = false
    isClaimingSpecial = false
    isAcceptingSpecial = false
    tutorialAllDone = false
    tutorialInFlight = false
    periodicClaimAttemptAt = {}
    isClaimingPeriodic = {}
    collectionClaimBackoffUntil = {}
    lastSpecialNpcTalkAt = 0
    lastSpecialClaimAt = 0
    lastSpecialAcceptAt = 0
    specialAcceptBackoffUntil = {}
    specialClaimBackoffUntil = {}
    promoState.starterPackDismissAt = 0
    promoState.tokenGiftClaimAt = 0
    promoState.tokenGiftAskForClaimAt = 0
    promoState.legacyTrophyAt = 0
    invalidatePrioritizedCache()
end

return QuestService
