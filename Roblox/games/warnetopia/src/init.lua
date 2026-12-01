-- ================= MODULES =================
local Blink = require("blink")
local Config = require("config")
local Movement = require("movement")
local State = require("state")
local Watcher = require("watcher")
local ByteService = require("services/byte_service")
local CafeService = require("services/cafe_service")
local CustomerService = require("services/customer_service")
local UpgradeService = require("services/upgrade_service")
local StoreService = require("services/store_service")
local TownService = require("services/town_service")
local PlayerService = require("services/player_service")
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
    PlayerService.destroy()
    Watcher.destroy()
    Movement.clearCache()
    Blink.clearCache()
    UI.destroy()
    _G.GenesisUnload = nil
end

_G.GenesisUnload = unload

-- ================= BOOTSTRAP =================
Config.load()
State.init()
State.setPaused(Config.get("pause_all") == true)
CafeService.init()
CustomerService.init()
PlayerService.init()
UI.init(unload)

-- ================= MAIN LOOP =================
task.spawn(function()
    while State.running do
        if not State.paused then
            pcall(CafeService.step)
            pcall(CustomerService.step)
            pcall(UpgradeService.step)
            pcall(StoreService.step)
            pcall(TownService.step)
            pcall(ByteService.step)
        end
        pcall(PlayerService.step)
        task.wait(0.35)
    end
end)
