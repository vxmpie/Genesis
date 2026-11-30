-- ================= MODULES =================
local Config = require("config")
local State = require("state")
local CafeService = require("services/cafe_service")
local CustomerService = require("services/customer_service")
local UpgradeService = require("services/upgrade_service")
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
    PlayerService.destroy()
    UI.destroy()
    _G.GenesisUnload = nil
end

_G.GenesisUnload = unload

-- ================= BOOTSTRAP =================
Config.load()
State.init()
PlayerService.init()
UI.init(unload)

-- ================= MAIN LOOP =================
task.spawn(function()
    while State.running do
        pcall(CafeService.step)
        pcall(CustomerService.step)
        pcall(UpgradeService.step)
        pcall(PlayerService.step)
        task.wait(0.35)
    end
end)
