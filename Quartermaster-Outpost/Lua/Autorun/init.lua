-- Quartermaster H&H - Outpost: an add-on to Quartermaster's window for Home & Harbor's own outpost. At the crew's own
-- outpost, with a Quartermaster Terminal attached there (and one on the submarine for the Transfer tab), the window's
-- Manifest can list the outpost (Submarine | Outpost) and a Transfer tab moves items between the outpost's storage and
-- the submarine's, with a Suggest button that leaves the outpost what it needs and takes its surplus. The Manifest's New
-- view learns when the crew is there (new_items.set_home, when Quartermaster has it). Needs
-- Quartermaster 0.6.0 or later (its plug-in points: the loaded signal, tablet.add_place, add_device, add_tab,
-- Quartermaster.terminal and the Sell tab's marks), Lua For Barotrauma and the DLC. Client-side only; does nothing
-- on a server. At the own outpost,
-- with a terminal attached there, a Trade tab arranges the outpost manager's trades (trade_tab.lua) and a Manager tab
-- runs the outpost manager's other services from a terminal-style screen (manager_tab.lua, after Trade; it also needs
-- the window's show_tab and close_view); each is installed on its own after the rest, so a failure there leaves the rest
-- of the add-on working.
--
-- Loading works whichever of the two autoruns runs first (all mods share one Lua state and their autoruns run one after
-- another): Quartermaster sets Quartermaster.loaded and calls the hook "Quartermaster.loaded" once it has loaded. Found
-- loaded: installed now; else installed when the hook comes. An older Quartermaster (no signal, or a plug-in point
-- missing) gets one console line naming 0.6.0 and the add-on stays off; with no Quartermaster nothing happens. A
-- Quartermaster new enough whose window or Sell tab did not load (Quartermaster.works) gets one line naming those,
-- and the add-on stays off.
--
-- Lua/Autorun (STANDARDS.md): runs only while the mod is enabled. Safe to re-run on cl_reloadlua.
-- luacheck: globals QuartermasterOutpost
-- luacheck: read globals Quartermaster Hook Timer CLIENT SERVER

QuartermasterOutpost = {}
local QO = QuartermasterOutpost
QO.Path = ...
-- LuaCs passes the mod's folder and a table describing the mod; its Package (ContentPackage) finds the add-on's own
-- settings (Config/Settings.xml).
local mod_info = select(2, ...)
QO.Package = type(mod_info) == "table" and mod_info.Package or nil
QO.VERSION = "0.4.1"
-- The Quartermaster version whose plug-in points the add-on needs.
QO.NEEDS = "0.6.0"
-- The terminal's identifier (Items/quartermasterterminal.xml).
QO.TERMINAL_ID = "quartermasterterminal"
-- Seconds after the autorun before an older Quartermaster that loaded later is looked for (it never sends the signal).
QO.OLD_CHECK_DELAY_MS = 1000

function QO.log(message)
    print("[Quartermaster H&H - Outpost] " .. tostring(message))
end

-- S5: the server does nothing.
if SERVER or not CLIENT then
    return
end

QO.installed = false

-- Whether version string a is older than b ("0.2.4" < "0.3.0"); a missing or unreadable one is older.
local function older(a, b)
    if type(a) ~= "string" then return true end
    local pa, pb = {}, {}
    for n in a:gmatch("%d+") do pa[#pa + 1] = tonumber(n) end
    for n in b:gmatch("%d+") do pb[#pb + 1] = tonumber(n) end
    for i = 1, math.max(#pa, #pb) do
        local x, y = pa[i] or 0, pb[i] or 0
        if x ~= y then return x < y end
    end
    return false
end
QO.older = older

-- The plug-in points the add-on uses, by name; returns the names of those missing from qm (the Quartermaster table).
function QO.missing(qm)
    local missing = {}
    local function need(ok, name) if not ok then missing[#missing + 1] = name end end
    local tablet = type(qm) == "table" and qm.tablet or nil
    local sell_tab = type(qm) == "table" and qm.sell_tab or nil
    local terminal = type(qm) == "table" and qm.terminal or nil
    need(type(tablet) == "table", "tablet")
    if type(tablet) == "table" then
        for _, name in ipairs({ "add_place", "add_device", "add_tab", "place", "try", "find_switches", "read_switch", }) do
            need(type(tablet[name]) == "function", "tablet." .. name)
        end
        local manifest = tablet.manifest
        need(type(manifest) == "table" and type(manifest.new_pass) == "function" and type(manifest.item_of) == "function",
            "tablet.manifest.item_of")
        need(type(manifest) == "table" and type(manifest.check_item) == "function", "tablet.manifest.check_item")
        need(type(tablet.locate) == "table" and type(tablet.locate.set_place) == "function", "tablet.locate")
        need(type(tablet.ui) == "table" and type(tablet.ui.picker) == "function", "tablet.ui")
    end
    need(type(terminal) == "table", "terminal")
    if type(terminal) == "table" then
        for _, name in ipairs({ "build_panel", "lay_out", "show", "format_columns", "draw_log", "draw_prompt", "arm",
            "disarm", "step_keys", "ensure_patch", "are_keys_free", "armed_until", "keys", }) do
            need(type(terminal[name]) == "function", "terminal." .. name)
        end
    end
    need(type(sell_tab) == "table", "sell_tab")
    if type(sell_tab) == "table" then
        need(type(sell_tab.MARK_TAG) == "string", "sell_tab.MARK_TAG")
        need(type(sell_tab.use_marks) == "function", "sell_tab.use_marks")
        local sell = sell_tab.sell
        need(type(sell) == "table" and type(sell.identifier) == "function", "sell_tab.sell.identifier")
        local materials = sell_tab.materials
        need(type(materials) == "table" and type(materials.counts) == "function"
            and type(materials.keep_level) == "function" and type(materials.scale) == "function"
            and type(materials.step) == "function" and type(materials.state) == "function", "sell_tab.materials")
    end
    need(type(qm) == "table" and type(qm.shared) == "table" and type(qm.Path) == "string", "shared")
    return missing
end

-- Says once that Quartermaster is too old (found: its version, missing: the plug-in points it lacks, or nil).
local said_old = false
local function say_old(qm, missing)
    if said_old then return end
    said_old = true
    local found = type(qm) == "table" and type(qm.VERSION) == "string" and qm.VERSION or "an older version"
    local what = missing ~= nil and ("; missing: " .. table.concat(missing, ", ")) or ""
    QO.log("needs Quartermaster " .. QO.NEEDS .. " or later (found " .. found .. what .. "); the add-on is off.")
end

-- The window's modules (Quartermaster.works) that did not load, by name; none when works is not a table.
local WINDOW_MODULES = { "tablet", "sell_tab", }
local function not_working(qm)
    local out = {}
    if type(qm.works) ~= "table" then return out end
    for _, name in ipairs(WINDOW_MODULES) do
        if qm.works[name] ~= true then out[#out + 1] = name end
    end
    return out
end

-- Says once that Quartermaster's window did not load (names: the modules).
local said_window = false
local function say_window(names)
    if said_window then return end
    said_window = true
    QO.log("Quartermaster's window did not load (" .. table.concat(names, ", ")
        .. "); see its console lines above. The add-on is off.")
end

-- An older Quartermaster never sends the loaded signal: one found loaded without it says so. A 0.6.0 or later one that
-- is not loaded has said why itself (nothing loaded), so nothing more is said.
function QO.check_old()
    if QO.installed then return end
    local qm = Quartermaster
    if type(qm) ~= "table" or qm.loaded == true then return end
    if older(qm.VERSION, QO.NEEDS) then say_old(qm, nil) end
end

-- Installs the Trade tab (its rules and the tab) into qm, guarded on its own: a failure is said once and the tab is not
-- added; the rest of the add-on stays. Returns whether it is added.
function QO.install_trade(qm)
    local ok, err = pcall(function()
        QO.trade = dofile(QO.Path .. "/Lua/trade.lua")
        QO.trade_tab = dofile(QO.Path .. "/Lua/trade_tab.lua")
        QO.trade.install(qm)
        QO.trade_tab.install(qm, QO)
        qm.tablet.add_tab(QO.trade_tab)
    end)
    if not ok then
        QO.trade_tab = nil
        QO.log("the Trade tab is off: " .. tostring(err))
        return false
    end
    return true
end

-- Installs the Manager tab (its rules, which reuse the Trade tab's walk and stock helpers, and the tab) into qm, guarded
-- on its own as the Trade tab is. Returns whether it is added.
function QO.install_manager(qm)
    local ok, err = pcall(function()
        -- Installed here too: a Trade tab that failed to load may have left its rules loaded but not installed.
        if QO.trade == nil then QO.trade = dofile(QO.Path .. "/Lua/trade.lua") end
        QO.trade.install(qm)
        QO.manager = dofile(QO.Path .. "/Lua/manager.lua")
        QO.manager_tab = dofile(QO.Path .. "/Lua/manager_tab.lua")
        QO.manager.install(qm, QO.trade)
        QO.manager_tab.install(qm, QO)
        qm.tablet.add_tab(QO.manager_tab)
    end)
    if not ok then
        QO.manager_tab = nil
        QO.log("the Manager tab is off: " .. tostring(err))
        return false
    end
    return true
end

-- Installs the add-on into a loaded Quartermaster, once: its files, the outpost place, the terminal, the Transfer tab
-- and the Sell tab's marks. Returns whether it is installed.
function QO.install()
    if QO.installed then return true end
    local qm = Quartermaster
    if type(qm) ~= "table" or qm.loaded ~= true then return false end
    if not older(qm.VERSION, QO.NEEDS) then
        local broken = not_working(qm)
        if #broken > 0 then
            say_window(broken)
            return false
        end
    end
    local missing = QO.missing(qm)
    if #missing > 0 then
        say_old(qm, missing)
        return false
    end
    local ok, err = pcall(function()
        QO.needs = dofile(QO.Path .. "/Lua/needs.lua")
        QO.move = dofile(QO.Path .. "/Lua/move.lua")
        QO.site = dofile(QO.Path .. "/Lua/site.lua")
        QO.transfer_tab = dofile(QO.Path .. "/Lua/transfer_tab.lua")
        QO.site.install(qm, QO)
        QO.move.install(qm, QO)
        QO.transfer_tab.install(qm, QO)
        qm.tablet.add_device(QO.TERMINAL_ID)
        qm.tablet.add_place(QO.site.place)
        qm.tablet.add_tab(QO.transfer_tab)
        qm.sell_tab.use_marks(true)
        -- Quartermaster 0.7.0's New view: nothing brought aboard at the own outpost counts as new. 0.6.0 has no such view.
        local new_items = qm.tablet.new_items
        if type(new_items) == "table" and type(new_items.set_home) == "function" then
            new_items.set_home(function() return (QO.site.where()) end)
        end
    end)
    if not ok then
        QO.log("not loaded: " .. tostring(err))
        return false
    end
    QO.installed = true
    QO.install_trade(qm)
    QO.install_manager(qm)
    QO.log("loaded (v" .. QO.VERSION .. ").")
    return true
end

if type(Quartermaster) == "table" and Quartermaster.loaded == true then
    QO.install()
else
    Hook.Add("Quartermaster.loaded", "QuartermasterOutpost.install", function() QO.install() end)
    if type(Quartermaster) == "table" then
        QO.check_old()
    else
        Timer.Wait(function() QO.check_old() end, QO.OLD_CHECK_DELAY_MS)
    end
end
