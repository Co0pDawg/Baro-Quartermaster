-- Quartermaster: features as modules, each loaded on its own from the module list (Lua/modules.lua): the store's
-- quality lines (choose how many copies of each quality to sell at an outpost store), the Quartermaster Tablet's
-- window (the manifest of the ship's items by quality and holder, an Item Finder tab, opened by the held tablet or a
-- hotkey) and its tab modules (Outpost menu, Sell, Buy, Heal), and Organize (buttons on storage cabinets that sort them). Each but the
-- window has a master switch in the mod settings (the window is opt-in by crafting the tablet, and HotkeyEnabled gates
-- its hotkey: modules.lua). Client-side only; does nothing on server.
--
-- Lua/Autorun (STANDARDS.md): runs only while the mod is enabled. Safe to re-run on cl_reloadlua.

Quartermaster = {}
Quartermaster.Path = ...
-- LuaCs passes the mod's folder and a table describing the mod; its Package (ContentPackage) finds the mod's
-- settings (Config/Settings.xml) for every feature's switches.
local mod_info = select(2, ...)
Quartermaster.Package = type(mod_info) == "table" and mod_info.Package or nil
Quartermaster.VERSION = "0.7.0"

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

-- Each module loads on its own: an error in one, or a file that gives no module table, leaves the others working.
local function load_module(name)
    local ok, module = pcall(dofile, SBQ.Path .. "/Lua/" .. name .. ".lua")
    if not ok then
        SBQ.log(name .. " disabled: " .. tostring(module))
        return nil
    end
    if type(module) ~= "table" then
        SBQ.log(name .. " disabled: its file gave " .. type(module) .. ", not a module table.")
        return nil
    end
    return module
end

-- Loads and installs one entry of the list (modules.lua); returns whether it works. A file that fails to load or an
-- install that throws is logged with its name; an install that returns false has said why itself.
local function install_module(entry, parent)
    local name = entry.name
    local module = load_module(name)
    SBQ[name] = module
    if module == nil then return false end
    local ok_call, ok = pcall(module.install, parent)
    if not ok_call then
        SBQ.log(name .. " disabled: " .. tostring(ok))
        return false
    end
    if ok ~= true then return false end
    local round_end = entry.round_end
    if round_end ~= nil then
        Hook.Add("roundEnd", round_end.hook, function()
            SBQ[name][round_end.call]()
        end)
    end
    return true
end

local ok_list, modules = pcall(dofile, SBQ.Path .. "/Lua/modules.lua")
if not ok_list or type(modules) ~= "table" then
    SBQ.log("nothing loaded (v" .. SBQ.VERSION .. "): the module list could not be read: " .. tostring(modules))
    return
end

-- One load line: plain with every module, else naming the ones that loaded and the ones disabled (each logged why). A
-- module plugged into another (parent) is named only when it is disabled itself; one whose parent did not load is
-- skipped and not named (its parent is).
local works, loaded, disabled = {}, {}, {}
for _, entry in ipairs(modules) do
    local parent_name = entry.parent
    if parent_name == nil or works[parent_name] then
        local ok = install_module(entry, parent_name ~= nil and SBQ[parent_name] or nil)
        works[entry.name] = ok
        if not ok then
            disabled[#disabled + 1] = entry.name
        elseif parent_name == nil then
            loaded[#loaded + 1] = entry.name
        end
    end
end
-- Which modules work, for add-ons ({ [module name] = true or false }; a module skipped because its parent did not load
-- is absent).
SBQ.works = works
if #disabled == 0 then
    SBQ.log("loaded (v" .. SBQ.VERSION .. ").")
elseif #loaded == 0 then
    SBQ.log("nothing loaded (v" .. SBQ.VERSION .. "); disabled: " .. table.concat(disabled, ", ") .. ".")
    return
else
    SBQ.log("loaded (v" .. SBQ.VERSION .. "): " .. table.concat(loaded, ", ") .. "; disabled: "
        .. table.concat(disabled, ", ") .. ".")
end

-- The loaded signal, for add-ons whichever loads first (all mods share one Lua state, their autoruns run one after
-- another): Quartermaster.loaded is set, then the hook "Quartermaster.loaded" is called. An add-on that loads first
-- waits for the hook; one that loads after finds the flag. Not on a server, and not when nothing loaded. A hook that
-- throws is logged and leaves the mod working.
SBQ.loaded = true
local ok_hook, err_hook = pcall(Hook.Call, "Quartermaster.loaded")
if not ok_hook then SBQ.log("the Quartermaster.loaded hook failed: " .. tostring(err_hook)) end
