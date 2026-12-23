-- Quartermaster Locate: the button at the far right of each row of the window. It runs the game's own Item
-- Finder search (MiniMap.SearchItems) for the row's item type on a finder device, as the finder's autocomplete
-- pick does (MiniMap.cs:335-341), so the device's map (and the "Where is my items" mod, which follows that
-- search) shows where the copies are. Client-side only. Loaded by tablet.lua via dofile.
-- luacheck: read globals Quartermaster LuaUserData Character Color Submarine

local shared = Quartermaster.shared
local make_rich_string = shared.make_rich_string

local M = {}

M.MINIMAP_CLASS = "Barotrauma.Items.Components.MiniMap"
-- MiniMap's private members a click uses (MiniMap.cs): the search's prefab, its bar, the blips it found, the map
-- frame it places them in (set only by RefreshHUD), the search itself, the map's build, and the device's
-- portability rule.
M.FIELDS = { "searchedPrefab", "searchBar", "MiniMapBlips", "miniMapFrame", }
M.METHODS = { "SearchItems", "RefreshHUD", }
M.PROPERTIES = { "IsPortableItemAllowed", }
-- The autocomplete popup the bar's text-changed handler shows; hidden again after a clear. Optional.
M.POPUP_FIELD = "searchAutoComplete"
-- The device's tab and its tab buttons (MiniMap.cs:88-90, 248-291): a status monitor starts on Hull Status, where
-- neither the search nor its marks are drawn (MiniMap.cs:1036, 1317). Optional: without them the tab is left as it is.
M.TAB_FIELDS = { "currentMode", "modeSwitchButtons", }
-- The Item Finder tab's button: the third (MiniMap.cs:248-263, 761-763); its UserData is MiniMapMode.ItemFinder.
M.FINDER_TAB = 3
M.FINDER_MODE = "ItemFinder"
M.FINDER_MODE_VALUE = 3 -- MiniMapMode.ItemFinder's value, as the enum reaches Lua while its type is unregistered
-- The located row's button: selected, plus an outline in this colour (the style's selected look is faint).
M.OUTLINE = { 90, 200, 110, 255, }
M.OUTLINE_THICKNESS = 2
-- Seconds the located row's device may be unable to search (a power dip) before the row is dropped.
M.GRACE = 0.5
M.CHARACTER_CLASS = "Barotrauma.Character"

-- Module state (reset on install, round end) -------------------------------------------------------------

local try = function(_, fn) return fn() end
local available = false -- the private members were reached
local popup_ok = false
-- Finder devices from the last complete scan: { item, comp (its MiniMap), id (item ID), tablet (a Quartermaster
-- Tablet's finder) }.
local devices = {}
-- "off" (no members), "none" (no usable device), "elsewhere" (none usable, but one would be on the other place: the
-- listed place's sub is of another type), "no_map" (usable devices, none whose map could be built), "ok".
local status = "off"
-- The listed place's sub (tablet.lua's places); nil: the main sub (Submarine.MainSub).
local place_sub = nil
-- The listed place's finder device's item ID (tablet.lua's places: finder()), nil when none (M.set_place_finder).
local place_finder_id = nil
-- The located row: { pid, comp, item, id (device item ID), tablet, char_id (who located it), unusable_since (when
-- its device was first seen unable to search, nil while it can) }, or nil.
local located = nil
local refresh_failed = {} -- device item ID -> true: RefreshHUD threw or left the map unbuilt
local version = 0 -- bumped whenever a row's button would show differently
local outline_on, outline_off = nil, nil

local function bump()
    version = version + 1
end

local controlled = shared.controlled_character

-- The own-sub rule of a Quartermaster Tablet's finder. Its MiniMap has isusableoutsideplayersub, so that it works
-- while nobody holds the tablet (MiniMap.cs:168-187: a Pickable nobody holds has Picker == null); the flag also lets
-- it work on outposts and wrecks, which the vanilla finder does not, so the mod keeps that limit itself: the finder
-- counts only while the tablet is on a sub (Item.Submarine) of the controlled character's team. CharacterTeamType
-- values are compared by name (manifest.lua's sub stage does the same). One rule for the window's Item Finder tab
-- (tablet.lua) and for Locate's device check.
function M.is_tablet_finder_allowed(item, ctl)
    if item == nil or ctl == nil then return false end
    local sub = item.Submarine
    return sub ~= nil and tostring(sub.TeamID) == tostring(ctl.TeamID)
end

-- Where ctl must be for a status monitor's or a fixed device's finder to count: on the device's sub or on a same-team
-- sub of its type docked to it (Submarine.IsEntityFoundOnThisSub with connected subs, Submarine.cs:2540-2565). The
-- listed place's finder device (M.set_place_finder) counts across the dock whatever the sub's type, so the docked
-- outpost's from the main sub (the same call with allowDifferentType, Submarine.cs:2558; the team still checked).
local function is_in_reach(item, ctl)
    local ctl_sub = ctl.Submarine
    if ctl_sub == nil then return false end
    if place_finder_id ~= nil and item.ID == place_finder_id then
        return ctl_sub.IsEntityFoundOnThisSub(item, true, false, true) == true
    end
    return ctl_sub.IsEntityFoundOnThisSub(item, true) == true
end

-- A fixed device's finder (dev.fixed: an add-on's terminal) for ctl: the tablet's own-sub rule and where ctl is
-- (is_in_reach). One rule for Locate's device check and the hotkey window's Item Finder tab on a listed place (tablet.lua).
function M.is_fixed_finder_allowed(item, ctl)
    return M.is_tablet_finder_allowed(item, ctl) and is_in_reach(item, ctl)
end

-- A device the search can run on for ctl, as the plugin also demands (on a sub, EnableItemFinder, HasPower,
-- IsPortableItemAllowed), on ctl's sub or a same-team sub docked to it (Submarine.IsEntityFoundOnThisSub). A
-- tablet's finder instead follows its own-sub rule alone (M.is_tablet_finder_allowed), wherever ctl stands: the
-- hotkey's window shows it from a docked outpost or the water too. A fixed device's finder (dev.fixed: an add-on's
-- terminal, counted as a tablet's) follows both rules: players see only the one where they are
-- (M.is_fixed_finder_allowed; the listed place's finder device also from a sub docked to it). EnableItemFinder is
-- read from the item: a sub's editor can change it per instance.
-- The Item Finder only shows the sub or outpost the device is on: a device counts only when its sub is of the listed
-- place's sub's type (Submarine.Info.Type: the main sub's for the submarine, so a tablet held at the outpost does not
-- search the outpost for a submarine row). The test is skipped when either type is unknown. Returns false (the device
-- would work but shows the other place) as its second result for the "elsewhere" tooltip.
local function on_place(item)
    local want_sub = place_sub
    if want_sub == nil then want_sub = Submarine ~= nil and Submarine.MainSub or nil end
    local want_info = want_sub ~= nil and want_sub.Info or nil
    local want = want_info ~= nil and want_info.Type or nil
    local info = item.Submarine.Info
    local have = info ~= nil and info.Type or nil
    return want == nil or have == nil or tostring(want) == tostring(have)
end

local function is_usable(dev, ctl)
    local item = dev.item
    if item == nil or item.Removed == true or item.Submarine == nil then return false end
    if dev.fixed then
        if not M.is_fixed_finder_allowed(item, ctl) then return false end
    elseif dev.tablet then
        if not M.is_tablet_finder_allowed(item, ctl) then return false end
    elseif not is_in_reach(item, ctl) then
        return false
    end
    local comp = dev.comp
    if comp.EnableItemFinder ~= true or comp.HasPower ~= true or comp.IsPortableItemAllowed ~= true then
        return false
    end
    if not on_place(item) then return false, true end
    return true
end

-- Who holds a device, as its order: 1 ctl carries it, 2 nobody carries it (a status monitor, one in a cabinet or on
-- the floor), 3 another character carries it. owner: Item.GetRootInventoryOwner (the item itself when in no
-- inventory, else the character or outermost container holding it).
local function holder_rank(owner, ctl)
    if owner == nil then return 2 end
    if owner.ID == ctl.ID then return 1 end
    if LuaUserData.IsTargetType(owner, M.CHARACTER_CLASS) then return 3 end
    return 2
end

-- The usable devices for ctl, best first: one ctl carries, then ones nobody carries, then ones another character
-- carries; within each, one whose map is built (no RefreshHUD needed) first, then the nearest. A device that throws
-- is logged once and left out.
local function candidates(ctl)
    local list = {}
    local elsewhere = false
    local pos = ctl.WorldPosition
    for _, dev in ipairs(devices) do
        local entry = try("Locate.device", function()
            local usable, other_place = is_usable(dev, ctl)
            if other_place then elsewhere = true end
            if not usable then return nil end
            local p = dev.item.WorldPosition
            local dx, dy = p.X - pos.X, p.Y - pos.Y
            return {
                dev = dev,
                framed = dev.comp.miniMapFrame ~= nil,
                holder = holder_rank(dev.item.GetRootInventoryOwner(), ctl),
                dist = dx * dx + dy * dy,
            }
        end)
        if entry ~= nil then list[#list + 1] = entry end
    end
    table.sort(list, function(a, b)
        if a.holder ~= b.holder then return a.holder < b.holder end
        if a.framed ~= b.framed then return a.framed end
        return a.dist < b.dist
    end)
    return list, elsewhere
end

-- Works out status again from the devices; bumps the version when it changed.
local function recompute()
    local old = status
    if not available then
        status = "off"
    else
        status = "none"
        local ctl = controlled()
        if ctl ~= nil then
            local list, elsewhere = candidates(ctl)
            if elsewhere then status = "elsewhere" end
            for _, c in ipairs(list) do
                if c.framed or not refresh_failed[c.dev.id] then
                    status = "ok"
                    break
                end
                status = "no_map"
            end
        end
    end
    if status ~= old then bump() end
end

-- Whether a collection holds anything: MiniMapBlips (an ImmutableHashSet) reaches Lua as an iterator
-- (EnumerableWrapper) unless its type is registered, then as userdata with Count.
local function has_any(coll)
    if coll == nil then return false end
    if type(coll) == "table" then return next(coll) ~= nil end
    local ok, first = pcall(function() return coll() end)
    if ok then return first ~= nil end
    return (tonumber(coll.Count) or 0) > 0
end

-- The finder's autocomplete pick (MiniMap.cs:335-341): the prefab, its name written into the bar without firing
-- the bar's text-changed handler (GUITextBox.Text would: it drops the search), the bar deselected, then the
-- search. Returns whether it found anything.
local function search(comp, prefab)
    local name = shared.localized_value(prefab.Name)
    if name == "" then name = tostring(prefab.Identifier) end
    comp.searchedPrefab = prefab
    local bar = comp.searchBar
    bar.TextBlock.Text = make_rich_string(name, false)
    bar.Deselect()
    comp.SearchItems(name)
    return has_any(comp.MiniMapBlips)
end

-- The bar's own clear: setting its text fires UpdateSearchTooltip (and the plugin's reset, a postfix on it),
-- which returns early, leaving the blips, while the bar was never selected (MiniMap.cs:897); so the search and
-- its blips are dropped here too, and the popup the handler shows is hidden.
local function clear_search(comp)
    comp.searchBar.Text = ""
    comp.searchedPrefab = nil
    comp.MiniMapBlips = nil
    if popup_ok then
        pcall(function()
            local popup = comp[M.POPUP_FIELD]
            if popup ~= nil then popup.Visible = false end
        end)
    end
end

-- The tab buttons as a list: modeSwitchButtons (an ImmutableArray, an IList) reaches Lua as a table unless its type
-- is registered (then userdata, indexed from 0); an iterator is read through.
local function as_list(coll)
    if type(coll) == "table" then return coll end
    local list = {}
    if type(coll) == "function" then
        for b in coll do list[#list + 1] = b end
    else
        for i = 0, (tonumber(coll.Length) or 0) - 1 do list[#list + 1] = coll[i] end
    end
    return list
end

-- The device's Item Finder tab, as the player's click on its button sets it (MiniMap.cs:268-286): the mode, and
-- only that button selected. The mode is the button's own UserData, so it converts back whether the enum reaches
-- Lua as a number or as userdata (compared by name). Nothing is written when the tab is already shown. The click
-- also resets the map's zoom and offset; this keeps them.
local function show_finder_tab(comp)
    local buttons = as_list(comp.modeSwitchButtons)
    local finder = buttons[M.FINDER_TAB]
    local mode = finder ~= nil and finder.UserData or nil
    if tostring(mode) ~= M.FINDER_MODE and tonumber(mode) ~= M.FINDER_MODE_VALUE then
        error("the device's Item Finder tab button was not found", 0)
    end
    if tostring(comp.currentMode) == tostring(mode) then return end
    comp.currentMode = mode
    for _, b in ipairs(buttons) do b.Selected = false end
    finder.Selected = true
end

-- Hides a tablet's finder's own mode buttons (Hull Status, Electrical View, Item Finder; MiniMap.cs:241-263): it has the
-- last mode only, the window's tabs go in their place, and nothing in the game shows them again until CreateGUI builds
-- new ones (UpdateHUD sets only their Enabled, MiniMap.cs:761-763). The row they share is hidden with them.
function M.hide_mode_buttons(comp)
    local first = as_list(comp.modeSwitchButtons)[1]
    if first == nil then error("the device's mode buttons were not found", 0) end
    first.Parent.Visible = false
end

-- Drops the located row; clear: its device's search too (not when the device is gone).
local function drop_located(clear)
    local old = located
    located = nil
    bump()
    if clear and old.item.Removed ~= true then
        try("Locate.clear", function() clear_search(old.comp) end)
    end
end

-- The device's map, built once with RefreshHUD when nobody has shown it yet (SearchItems reads miniMapFrame,
-- MiniMap.cs:1005). A device whose build throws or leaves no map is logged once and not tried again.
local function ensure_map(dev)
    if dev.comp.miniMapFrame ~= nil then return true end
    if refresh_failed[dev.id] then return false end
    local built = try("Locate.RefreshHUD", function()
        dev.comp.RefreshHUD()
        if dev.comp.miniMapFrame == nil then error("RefreshHUD left the device's map unbuilt", 0) end
        return true
    end)
    if built ~= true then refresh_failed[dev.id] = true end
    return built == true
end

-- Public ----------------------------------------------------------------------------------------------------

-- Reaches MiniMap's private members once (LuaUserData), under try(context, fn) (the window's log-once helper).
-- Returns whether the Locate buttons can work; when not, they are greyed and the reason is logged once.
function M.install(try_fn)
    try = try_fn
    located = nil
    place_sub = nil
    place_finder_id = nil
    devices = {}
    refresh_failed = {}
    bump()
    local desc = nil
    available = try("Locate setup (the Locate buttons are off)", function()
        desc = LuaUserData.RegisterType(M.MINIMAP_CLASS)
        for _, field in ipairs(M.FIELDS) do LuaUserData.MakeFieldAccessible(desc, field) end
        for _, method in ipairs(M.METHODS) do LuaUserData.MakeMethodAccessible(desc, method) end
        for _, prop in ipairs(M.PROPERTIES) do LuaUserData.MakePropertyAccessible(desc, prop) end
        return true
    end) == true
    popup_ok = available and pcall(function() LuaUserData.MakeFieldAccessible(desc, M.POPUP_FIELD) end)
    -- The tab's fields: a missing one shows when a Locate tries the tab (logged once there, the search kept).
    if available then
        for _, field in ipairs(M.TAB_FIELDS) do
            pcall(function() LuaUserData.MakeFieldAccessible(desc, field) end)
        end
    end
    status = available and "none" or "off"
    pcall(function()
        outline_on = Color(M.OUTLINE[1], M.OUTLINE[2], M.OUTLINE[3], M.OUTLINE[4])
        outline_off = Color.Transparent
    end)
    return available
end

function M.is_available()
    return available
end

-- Round end: the located row and the devices are forgotten (the next round's are new items).
function M.reset()
    located = nil
    place_sub = nil
    place_finder_id = nil
    devices = {}
    refresh_failed = {}
    recompute()
    bump()
end

-- The place the window lists (tablet.lua): its sub, or nil for the main sub. A change drops the located row, its search
-- cleared, and works out the status again.
function M.set_place(sub)
    if sub == place_sub then return end
    place_sub = sub
    if located ~= nil then drop_located(true) end
    recompute()
    bump()
end

-- The listed place's finder device (tablet.lua's places: finder()): its item ID, or nil for none (the submarine
-- listed, the place left, or no such device). A change works out the status again.
function M.set_place_finder(id)
    if id == place_finder_id then return end
    place_finder_id = id
    recompute()
end

-- The finder devices a complete scan found (manifest: pass.finders), then the status again.
function M.set_devices(list)
    devices = list or {}
    recompute()
end

-- Per frame while a window is open: the located row stays located only while its device is there and its search
-- is still the row's (typing in the device's bar, or another pick, drops it, leaving the player's text and search
-- as they are), and is dropped with its device's search cleared (so the plugin's marks do not come back with the
-- power) when another character is controlled (at once) or the device has been unable to search for GRACE seconds
-- (power lost, finder mode off, the player off its sub; a shorter dip keeps it). Cheap: nothing unless a row is
-- located, then that one device.
function M.check()
    if located == nil then return end
    local verdict = try("Locate.check", function()
        if located.item.Removed == true then return "gone" end
        local prefab = located.comp.searchedPrefab
        if prefab == nil or tostring(prefab.Identifier) ~= located.pid then return "gone" end
        local ctl = controlled()
        if ctl == nil or ctl.ID ~= located.char_id then return "clear" end
        if is_usable(located, ctl) then
            located.unusable_since = nil
            return "keep"
        end
        local now = shared.get_time()
        if located.unusable_since == nil then located.unusable_since = now end
        if now - located.unusable_since >= M.GRACE then return "clear" end
        return "keep"
    end)
    if verdict ~= "keep" then drop_located(verdict == "clear") end
end

function M.version()
    return version
end

-- The located row's item type, or nil.
function M.located_pid()
    return located ~= nil and located.pid or nil
end

-- How a row's button shows: "off" (no members), "located" (even when the crew has since picked up every copy, so it
-- can still be cleared), "carried" (crew_only: the search skips character inventories), "none" (no usable device),
-- "elsewhere" (the devices show the other place: on_place), "no_map" (no device whose map could be built), or "ready".
function M.row_state(pid, crew_only)
    if not available then return "off" end
    if located ~= nil and located.pid == pid then return "located" end
    if crew_only then return "carried" end
    if status == "none" or status == "no_map" or status == "elsewhere" then return status end
    return "ready"
end

-- Applies state to button (a GUIButton): enabled only when ready or located, selected and outlined when located,
-- tooltip (a plain string).
function M.apply(button, state, tooltip)
    button.Enabled = state == "ready" or state == "located"
    button.Selected = state == "located"
    button.ToolTip = make_rich_string(tooltip, false)
    pcall(function()
        if state == "located" then
            button.OutlineThickness = M.OUTLINE_THICKNESS
            button.OutlineColor = outline_on
        elseif outline_off ~= nil then
            button.OutlineColor = outline_off
        end
    end)
end

-- A row's button clicked: the located row again clears its search; any other row is searched on the best device,
-- its map built first when needed, after clearing the search of a row located on another device. first (optional):
-- the open window's own tablet finder ({ item, comp, id, tablet = true }), tried before the others (candidates)
-- when it is usable. A search that finds nothing leaves no row located. No device: the buttons say why (status).
-- Returns true when the search ran on first, so the window can show its Item Finder tab.
function M.click(pid, prefab, first)
    if not available then return false end
    if located ~= nil and located.pid == pid then
        local old = located
        located = nil
        bump()
        try("Locate.clear", function() clear_search(old.comp) end)
        return false
    end
    local ctl = controlled()
    if ctl ~= nil and prefab ~= nil then
        local list = candidates(ctl)
        if first ~= nil and try("Locate.device", function() return is_usable(first, ctl) end) == true then
            table.insert(list, 1, { dev = first, })
        end
        for _, c in ipairs(list) do
            local dev = c.dev
            if ensure_map(dev) then
                local old = located
                located = nil
                if old ~= nil and old.id ~= dev.id then
                    try("Locate.clear", function() clear_search(old.comp) end)
                end
                if try("Locate.search", function() return search(dev.comp, prefab) end) == true then
                    located = { pid = pid, comp = dev.comp, item = dev.item, id = dev.id, tablet = dev.tablet == true,
                        fixed = dev.fixed == true, char_id = ctl.ID, }
                    try("Locate.tab", function() show_finder_tab(dev.comp) end)
                end
                bump()
                recompute()
                return dev == first
            end
        end
    end
    recompute()
    bump()
    return false
end

-- The located row dropped with its device's search cleared (the Locate buttons were switched off), if there is one.
function M.drop()
    if located ~= nil then drop_located(true) end
end

-- The located row dropped with its search cleared when its device is a Quartermaster Tablet's finder (the Item Finder
-- tab was switched off, so that finder is no longer shown). Cheap: nothing unless a row is located.
function M.drop_tablet()
    if located ~= nil and located.tablet then drop_located(true) end
end

return M
