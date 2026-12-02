-- ================= SINGLETON SESSION GUARD =================
_G.GenesisSessionToken = (_G.GenesisSessionToken or 0) + 1
local sessionToken = _G.GenesisSessionToken

-- ================= MODULES =================
local Config = require("config")
local Movement = require("movement")
local State = require("state")
local Watcher = require("watcher")
local ByteService = require("services/byte_service")
local CafeService = require("services/cafe_service")
local CustomerService = require("services/customer_service")
local SellService = require("services/sell_service")
local UpgradeService = require("services/upgrade_service")
local StoreService = require("services/store_service")
local TownService = require("services/town_service")
local UI = require("ui")

-- ================= TEARDOWN =================
if type(_G.GenesisUnload) == "function" then
    pcall(_G.GenesisUnload)
end

local function unload()
    State.destroy()
    CafeService.destroy()
    CustomerService.destroy()
    UpgradeService.destroy()
    StoreService.destroy()
    TownService.destroy()
    ByteService.destroy()
    SellService.destroy()
    Watcher.destroy()
    Movement.clearCache()
    UI.destroy()
    if _G.GenesisUnload == unload then
        _G.GenesisUnload = nil
    end
end

_G.GenesisUnload = unload

-- ================= BOOTSTRAP =================
State.init()
State.setPaused(Config.get("pause_all") == true)
CafeService.init()
CustomerService.init()
UI.init(unload)

if _G.GenesisSessionToken ~= sessionToken then
    pcall(unload)
    return
end

-- ================= FAST REMOTE LOOP =================
task.spawn(function()
    while State.running and _G.GenesisSessionToken == sessionToken do
        if not State.paused then
            pcall(CafeService.stepFast)
            pcall(CustomerService.stepFast)
            pcall(UpgradeService.step)
            pcall(SellService.step)
            pcall(TownService.stepFast)
        end
        task.wait(0.35)
    end
end)

-- ================= WORLD MOVEMENT LOOP =================
task.spawn(function()
    local lastReturnCafeAt = 0
    while State.running and _G.GenesisSessionToken == sessionToken do
        if not State.paused then
            local outdoorActive = (not Movement.isInsideMyLot())
                and (StoreService.hasPendingWork() or ByteService.hasPendingWork() or TownService.hasPendingWork())

            if not outdoorActive then
                pcall(CafeService.stepWorld)
                pcall(CustomerService.stepWorld)
            end

            pcall(StoreService.step)
            pcall(ByteService.step)
            pcall(TownService.stepWorld)

            if Config.get("m_return_cafe") == true
                and State.running
                and not State.paused
                and not Movement.isInsideMyLot()
                and not StoreService.hasPendingWork()
                and not TownService.hasPendingWork()
                and not ByteService.hasPendingWork()
            then
                local now = os.clock()
                if (now - lastReturnCafeAt) >= 4.0 then
                    lastReturnCafeAt = now
                    State.setDoing("Returning to cafe (all outdoor tasks complete)")
                    pcall(Movement.returnToCafe, Config.get("m_town"))
                end
            end
        end
        task.wait(0.35)
    end
end)
