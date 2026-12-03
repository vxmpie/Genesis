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

-- ================= FAST REMOTE LOOP =================
task.spawn(function()
    while State.running and _G.GenesisSessionToken == sessionToken do
        if not State.paused then
            profileCall("cafe_fast", CafeService.stepFast)
            profileCall("customer_fast", CustomerService.stepFast)
            profileCall("upgrade", UpgradeService.step)
            profileCall("sell", SellService.step)
            profileCall("town_fast", TownService.stepFast)
        end
        task.wait(0.50)
    end
end)

-- ================= WORLD MOVEMENT LOOP =================
task.spawn(function()
    local lastReturnCafeAt = 0
    while State.running and _G.GenesisSessionToken == sessionToken do
        if not State.paused then
            local insideLot = Movement.isInsideMyLot()
            local hasOutdoorWork = false
            if not insideLot then
                hasOutdoorWork = StoreService.hasPendingWork()
                    or ByteService.hasPendingWork()
                    or TownService.hasPendingWork()
            end

            if insideLot or not hasOutdoorWork then
                profileCall("cafe_world", CafeService.stepWorld)
                profileCall("customer_world", CustomerService.stepWorld)
            end

            profileCall("store", StoreService.step)
            profileCall("byte", ByteService.step)
            profileCall("town_world", TownService.stepWorld)

            if Config.get("m_return_cafe") == true and State.running and not State.paused then
                local stillOutside = not insideLot
                if insideLot then
                    stillOutside = not Movement.isInsideMyLot()
                end
                local shouldLockSpot = (not stillOutside)
                    and Config.get("m_return_lock") == true
                    and not Movement.isNearReturnSpot(10)
                    and not CafeService.hasPendingWork()
                if stillOutside or shouldLockSpot then
                    local pendingAfter = hasOutdoorWork
                    if hasOutdoorWork or insideLot then
                        pendingAfter = StoreService.hasPendingWork()
                            or TownService.hasPendingWork()
                            or ByteService.hasPendingWork()
                    end
                    if not pendingAfter then
                        local now = os.clock()
                        if (now - lastReturnCafeAt) >= 4.0 then
                            lastReturnCafeAt = now
                            State.setDoing("Returning to cafe (all outdoor tasks complete)")
                            profileCall("return_cafe", function()
                                Movement.returnToCafe(Config.get("m_town"))
                            end)
                        end
                    end
                end
            end
        end
        task.wait(0.50)
    end
end)
