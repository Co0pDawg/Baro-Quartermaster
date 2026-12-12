-- Quartermaster: lets the player choose how many copies of each quality to sell at an outpost
-- store (character inventory tab and sell-from-sub tab). Client-side only; does nothing on server.
--
-- Lua/Autorun (STANDARDS.md): runs only while the mod is enabled. Safe to re-run on cl_reloadlua.

Quartermaster = {}
Quartermaster.Path = ...
Quartermaster.VERSION = "0.1.0"

function Quartermaster.log(message)
    print("[Quartermaster] " .. tostring(message))
end

local SBQ = Quartermaster

-- S5: SERVER side does nothing. CLIENT side works in single player and multiplayer (client/host).
if SERVER or not CLIENT then
    return
end

SBQ.core = dofile(SBQ.Path .. "/Lua/core.lua")
SBQ.store = dofile(SBQ.Path .. "/Lua/store.lua")

local ok = SBQ.store.install()
if not ok then
    -- store.install() already rolled back all patches and logged one clear reason (S4).
    return
end

-- B4: drop all per-quality choices between rounds.
Hook.Add("roundEnd", "Quartermaster.roundEnd", function()
    SBQ.store.reset_round()
end)

SBQ.log("loaded (v" .. SBQ.VERSION .. ").")
