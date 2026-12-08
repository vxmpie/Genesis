-- --- Singleton Session Guard ---
_G.GenesisSessionToken = (_G.GenesisSessionToken or 0) + 1
local sessionToken = _G.GenesisSessionToken

-- --- Modules ---
local Config = require("config")
local Movement = require("movement")
local Registry = require("registry")
local State = require("state")
local Watcher = require("watcher")
local CombatService = require("services/combat_service")
local GearService = require("services/gear_service")
local PerfService = require("services/perf_service")
local QuestService = require("services/quest_service")
local TrainService = require("services/train_service")
local UpgradeService = require("services/upgrade_service")
local WebhookService = require("services/webhook_service")
local UI = require("ui")

-- --- Teardown ---
if type(_G.GenesisUnload) == "function" then
    pcall(_G.GenesisUnload)
end

local function unload()
    Config.flushIfDirty(true)
    State.destroy()
    TrainService.destroy()
    CombatService.destroy()
    QuestService.destroy()
    UpgradeService.destroy()
    GearService.destroy()
    PerfService.destroy()
    WebhookService.destroy()
    Watcher.destroy()
    Movement.cleanup()
    UI.destroy()
    if _G.GenesisUnload == unload then
        _G.GenesisUnload = nil
    end
end

_G.GenesisUnload = unload

-- --- Bootstrap ---
State.init()
Watcher.init()
Registry.ensurePopulated()
State.setPaused(Config.get("pause_all") == true)
PerfService.init()
GearService.setRareDropCallback(function(addedCount)
    WebhookService.notifyRareEvent(
        "SPTS New Equipment Drop",
        string.format("Inventory increased by +%d item(s).", addedCount)
    )
end)
UI.init(unload)

if _G.GenesisSessionToken ~= sessionToken then
    pcall(unload)
    return
end

task.wait(0.35)

if _G.GenesisSessionToken ~= sessionToken or not State.running then
    pcall(unload)
    return
end

State.setPaused(Config.get("pause_all") == true)

local function profileCall(bucket, fn)
    local t0 = os.clock()
    local ok, err = pcall(fn)
    Watcher.recordTiming(bucket, os.clock() - t0)
    return ok, err
end

-- --- Fast Loop (0.50s) ---
task.spawn(function()
    while State.running and _G.GenesisSessionToken == sessionToken do
        if not State.paused then
            profileCall("perf_fast", PerfService.stepFast)
            profileCall("quests", QuestService.stepAuto)
            profileCall("upgrades", UpgradeService.stepAuto)
            profileCall("gear", GearService.stepAuto)
            profileCall("webhook", function()
                WebhookService.stepSummary(Watcher.getPerfSnapshot().fps)
            end)
        end
        profileCall("diag_dump", Watcher.stepAutoDump)
        profileCall("config_save", function()
            Config.flushIfDirty(false)
        end)
        task.wait(0.50)
    end
end)

-- --- Action & World Loop (0.35s) ---
task.spawn(function()
    while State.running and _G.GenesisSessionToken == sessionToken do
        if not State.paused then
            local survivalBusy = false
            profileCall("survival", function()
                survivalBusy = TrainService.stepSurvival() == true
            end)

            if not survivalBusy then
                local combatActive = CombatService.hasActiveWork()
                if combatActive then
                    profileCall("combat", CombatService.step)
                    if Config.get("cb_pause_train_when_mob") ~= true and Config.get("tr_enabled") == true then
                        profileCall("train", TrainService.step)
                    end
                elseif Config.get("tr_enabled") == true then
                    profileCall("train", TrainService.step)
                else
                    State.setDoing("Idle", "Idle")
                end

                profileCall("concurrent_ms_jf", TrainService.stepConcurrentMsJf)
            end
        end
        task.wait(0.35)
    end
end)
