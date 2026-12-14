-- Quartermaster: lets the player choose how many copies of each quality to sell at an outpost
-- store (character inventory tab and sell-from-sub tab), and adds the Quartermaster Tablet, a held item
-- that shows a manifest of the ship's items by quality and holder. Client-side only; does nothing on server.
--
-- Lua/Autorun (STANDARDS.md): runs only while the mod is enabled. Safe to re-run on cl_reloadlua.

Quartermaster = {}
Quartermaster.Path = ...
-- LuaCs passes the mod's folder and a table describing the mod; its Package (ContentPackage) finds the mod's
-- settings (Config/Settings.xml) for the tablet's hotkey.
local mod_info = select(2, ...)
Quartermaster.Package = type(mod_info) == "table" and mod_info.Package or nil
Quartermaster.VERSION = "0.2.0"

function Quartermaster.log(message)
    print("[Quartermaster] " .. tostring(message))
end

local SBQ = Quartermaster

-- S5: SERVER side does nothing. CLIENT side works in single player and multiplayer (client/host).
if SERVER or not CLIENT then
    return
end

SBQ.core = dofile(SBQ.Path .. "/Lua/core.lua")
SBQ.shared = dofile(SBQ.Path .. "/Lua/shared.lua")

-- Each feature loads on its own: an error in one leaves the other working.
local function load_feature(name)
    local ok, feature = pcall(dofile, SBQ.Path .. "/Lua/" .. name .. ".lua")
    if not ok then
        SBQ.log(name .. " disabled: " .. tostring(feature))
        return nil
    end
    return feature
end

-- Store feature -------------------------------------------------------------------------------------

SBQ.store = load_feature("store")
local store_ok = false
if SBQ.store ~= nil then
    local ok_call, ok = pcall(SBQ.store.install)
    if not ok_call then
        SBQ.log("store disabled: " .. tostring(ok))
    end
    -- store.install() rolls back all patches and logs one clear reason itself when it returns false (S4).
    store_ok = ok_call and ok == true
end

if store_ok then
    -- B4: drop all per-quality choices between rounds.
    Hook.Add("roundEnd", "Quartermaster.roundEnd", function()
        SBQ.store.reset_round()
    end)
end

-- Quartermaster Tablet feature ------------------------------------------------------------------------

SBQ.tablet = load_feature("tablet")
local tablet_ok = false
if SBQ.tablet ~= nil then
    local ok_call, ok = pcall(SBQ.tablet.install)
    if not ok_call then
        SBQ.log("tablet disabled: " .. tostring(ok))
    end
    tablet_ok = ok_call and ok == true
end

-- Organize feature (storage cabinets' Organize and sort-order buttons) ---------------------------------

SBQ.organize = load_feature("organize")
if SBQ.organize ~= nil then
    local ok_call, err = pcall(SBQ.organize.install)
    if not ok_call then
        SBQ.log("organize disabled: " .. tostring(err))
    end
end

-- One load line: plain with both features, naming the one that loaded otherwise (the other logged why not).
if store_ok and tablet_ok then
    SBQ.log("loaded (v" .. SBQ.VERSION .. ").")
elseif store_ok then
    SBQ.log("loaded (v" .. SBQ.VERSION .. "), store only.")
elseif tablet_ok then
    SBQ.log("loaded (v" .. SBQ.VERSION .. "), tablet only.")
end
