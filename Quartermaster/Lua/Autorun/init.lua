-- Quartermaster: three features, each loaded on its own. The store: choose how many copies of each quality to sell at
-- an outpost store (character inventory tab and sell-from-sub tab). The Quartermaster Tablet: a window with the
-- manifest of the ship's items by quality and holder, an Item Finder tab and a Sell tab, opened by the held tablet or
-- a hotkey. Organize: buttons on storage cabinets that sort them. Client-side only; does nothing on server.
--
-- Lua/Autorun (STANDARDS.md): runs only while the mod is enabled. Safe to re-run on cl_reloadlua.

Quartermaster = {}
Quartermaster.Path = ...
-- LuaCs passes the mod's folder and a table describing the mod; its Package (ContentPackage) finds the mod's
-- settings (Config/Settings.xml) for every feature's switches.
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

-- Each feature loads on its own: an error in one leaves the others working.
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
local organize_ok = false
if SBQ.organize ~= nil then
    local ok_call, ok = pcall(SBQ.organize.install)
    if not ok_call then
        SBQ.log("organize disabled: " .. tostring(ok))
    end
    organize_ok = ok_call and ok == true
end

-- One load line: plain with every feature, else naming the ones that loaded and the ones disabled (each logged why).
local loaded, disabled = {}, {}
for _, f in ipairs({ { "store", store_ok, }, { "tablet", tablet_ok, }, { "organize", organize_ok, }, }) do
    if f[2] then loaded[#loaded + 1] = f[1] else disabled[#disabled + 1] = f[1] end
end
if #disabled == 0 then
    SBQ.log("loaded (v" .. SBQ.VERSION .. ").")
elseif #loaded == 0 then
    SBQ.log("nothing loaded (v" .. SBQ.VERSION .. "); disabled: " .. table.concat(disabled, ", ") .. ".")
else
    SBQ.log("loaded (v" .. SBQ.VERSION .. "): " .. table.concat(loaded, ", ") .. "; disabled: "
        .. table.concat(disabled, ", ") .. ".")
end
