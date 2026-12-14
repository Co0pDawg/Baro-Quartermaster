-- Quartermaster Tablet window. The tablet item (Items/quartermastertablet.xml) carries an ItemComponent with
-- drawhudwhenequipped and its own GuiFrame (style ItemUI), like the Logbook's Terminal: the game itself shows
-- that frame while the tablet is in a hand slot (CharacterHUD.AddToGUIUpdateList) and gives it the native drag
-- handle. This file fills the frame and keeps it current. The tablet is also an item finder (a MiniMap with a frame
-- of the same size and place): the window has two tabs, Manifest and Item Finder, and shows one frame while it hides
-- the other. The hotkey (mod settings, on by default) opens the same window without holding the tablet, in a frame
-- of the same style, while a tablet is aboard (or without one, as a setting allows); that tablet's finder is the
-- window's. Each row ends with a Locate button that runs the game's Item Finder search for its item type
-- (locate.lua), on the window's own finder first. Each of these has a switch in the mod settings. Client-side only.
-- Loaded by Lua/Autorun/init.lua via dofile; attaches to the Quartermaster table.
--
-- Frame budget: a scan pass reads at most ITEMS_PER_FRAME items per frame (manifest.step) and only while a window
-- is open; the pass is then finished (its records grouped, sorted and signed) at most FINISH_PER_FRAME units of
-- work per frame (manifest.finish_step), and the window keeps showing the last complete list until the new one is
-- ready. A redraw walks at most WALK_PER_FRAME rows of the list per frame, builds at most ROWS_PER_FRAME new rows
-- or holder lines per frame, writes only the texts that changed, and rearranges the list only once the walk is
-- done and the rows shown, or their order, changed.

local SBQ = Quartermaster
local core = SBQ.core
local shared = SBQ.shared
local manifest = dofile(SBQ.Path .. "/Lua/manifest.lua")
local locate = dofile(SBQ.Path .. "/Lua/locate.lua")

local M = {}
M.manifest = manifest
M.locate = locate

M.TABLET_ID = "quartermastertablet"
M.REFRESH_INTERVAL = 1.0 -- seconds from the end of one pass (finishing included) to the next, while a window is open
M.HOOK_NAME = "Quartermaster.tablet"
M.ROUND_END_HOOK_NAME = "Quartermaster.tablet.roundEnd"
-- Items one frame reads at most. The largest vanilla sub (Berilia: 1008 items, 107 item types) and its crew are
-- read in about 28 frames, under half a second at 60 frames per second.
M.ITEMS_PER_FRAME = 40
-- New rows or holder lines one frame builds at most (a row is a button and about six child components).
M.ROWS_PER_FRAME = 25
-- Units of finishing work one frame does at most (manifest.finish_step; a unit is about 2 to 4 microseconds on
-- MoonSharp offline). 1,000 items of 150 types finish in about 22 frames.
M.FINISH_PER_FRAME = 600
-- Rows of the list one frame walks at most when bringing a window up to date.
M.WALK_PER_FRAME = 100
M.WINDOW_PATCH_ID = "Quartermaster.tablet.window"
M.HOTKEY_ENABLED_SETTING = "HotkeyEnabled"
M.HOTKEY_SETTING = "Hotkey"
-- The feature switches (Config/Settings.xml), each read while the game runs; one not found counts as on.
M.NEEDS_TABLET_SETTING = "HotkeyNeedsTablet"
M.FINDER_SETTING = "FinderTab"
M.LOCATE_SETTING = "LocateButton"
M.SWITCHES = { M.NEEDS_TABLET_SETTING, M.FINDER_SETTING, M.LOCATE_SETTING, }
-- The window's tabs.
M.TAB_MANIFEST = "manifest"
M.TAB_FINDER = "finder"
-- Seconds between checks that the hotkey's tablet is still aboard, while its window is open.
M.TABLET_CHECK_INTERVAL = 1.0
-- The no-tablet message's colour: GUIStyle.Red (GUIStyle.cs:273), passed as a Color (GUI.AddMessage, GUI.cs:2647).
M.MESSAGE_COLOR = { 245, 105, 105, 255, }
-- The tab buttons on the finder's frame: their share of its size, top right (the finder's own mode buttons are at
-- its top left, its search bar at its bottom, MiniMap.cs:241-316), and their inset from the corner.
M.FINDER_TABS_SIZE = { 0.4, 0.06, }
M.FINDER_TABS_OFFSET = { 0.03, 0.035, }
-- A frame's time when the think hook gives none (seconds).
M.DEFAULT_DT = 1 / 60
M.WINDOW_SIZE = { 0.4, 0.55, } -- the tablet's own GuiFrames (relativesize in Items/quartermastertablet.xml)
-- The category buttons' column, left of the list: its share of the width, and the pixels between buttons. The
-- buttons are square, as wide as the column unless all of them would then not fit its height.
M.CATEGORY_COLUMN_WIDTH = 0.06
M.CATEGORY_SPACING = 2
-- Wall clock for the frame times in the console line: MoonSharp's os.clock reads DateTime.UtcNow.
M.clock = os.clock

local ROOT_TAG = "qm_root"
local TABS_TAG = "qm_finder_tabs"
local iter_clr = shared.iter_clr
local make_raw_lstring = shared.make_raw_lstring
local make_rich_string = shared.make_rich_string

-- Module state (reset on install / cl_reloadlua) ----------------------------------------------------

local active = false
local views = {} -- tablet item ID -> view (see build_view)
local hotkey_view = nil -- the hotkey's window, built on its first open
local hotkey_open = false
local hotkey_shown = false -- the window patch added the hotkey window to this frame's GUI update list
local hotkey = nil -- { enabled = ISettingBase<bool>, key = ISettingControl } when the settings were found
local switches = {} -- setting name -> ISettingBase<bool>, for the feature switches found (M.SWITCHES)
local hotkey_tablet = nil -- the hotkey window's tablet, when one was found
local tablet_checked = nil -- when the hotkey's tablet was last checked to be aboard
local finders = {} -- tablet item ID -> its finder (see get_finder)
local scan_tablets = {} -- the tablets' finders the last complete pass noted (manifest: pass.finders, tablet)
local scan_tablets_version = 0 -- bumped with scan_tablets
local pass_finders = {} -- every finder device the last complete pass noted (manifest: pass.finders)
local devices_finder_on = true -- the Item Finder tab switch the devices handed to Locate were filtered for
local picked_version = nil -- scan_tablets_version the hotkey's window last picked its tablet from
local last_tick = nil -- when the last tick ran, for a frame's time when the think hook gives none
local window_patched = false
local rows = nil -- last complete manifest (array of rows), nil before the first complete scan
local rows_skipped = 0 -- items that threw and were left out of rows
local row_categories = nil -- { [category flag] = rows with it } for rows (manifest.new_finish's category_rows)
local rows_version = 0 -- bumped whenever rows (or rows_skipped, or count_failed) change
local count_failed = false -- the last pass failed and there is no manifest yet
local last_scan = nil -- when the last pass ended
local pass = nil -- the pass in progress (manifest.new_pass; pass.finish once its lists are read)
-- { frames, total, worst } (milliseconds) of the frames timed for the console line, from the pass's first frame
-- until its rows are on screen; ended: the pass, once it ended complete.
local stats = nil
local report_pending = false -- a window opened and its console line is not printed yet
local was_open = false
local texts_cache = nil
local labels_cache = nil
local gene_words_cache = nil
local logged_errors = {}

-- Helpers ---------------------------------------------------------------------------------------------

local get_time = shared.get_time

local function log_error_once(context, err)
    local msg = context .. ": " .. (tostring(err):match("^[^\r\n]*") or "")
    if logged_errors[msg] then return end
    logged_errors[msg] = true
    SBQ.log("tablet error (logged once) in " .. msg)
end

local function try(context, fn)
    local ok, value = pcall(fn)
    if ok then return value end
    log_error_once(context, value)
    return nil
end

local function value_of(setting)
    return setting.Value
end

-- Whether a feature switch (M.SWITCHES, found by find_switches) is on, read live (a change in the settings applies
-- at once); one not found is on.
local function switch_on(name)
    local setting = switches[name]
    if setting == nil then return true end
    local ok, value = pcall(value_of, setting)
    if not ok then
        log_error_once("reading " .. name, value)
        return true
    end
    return value ~= false
end

local function text(tag, fallback)
    return shared.text(try, tag, fallback)
end

-- The window's texts, read again each time a window opens.
local function get_texts()
    if texts_cache == nil then
        texts_cache = {
            title = text("quartermaster.title", "Quartermaster"),
            loose = text("quartermaster.loose", "Loose in [room]"),
            outside = text("quartermaster.outside", "Outside"),
            unnamed_room = text("quartermaster.unnamedroom", "Unnamed room"),
            empty = text("quartermaster.empty", "Nothing found."),
            scanning = text("quartermaster.scanning", "Counting..."),
            failed = text("quartermaster.failed", "Could not count the items. See the console (F3)."),
            partial = text("quartermaster.partial", "[count] items could not be read, so totals may be short."),
            dead = text("quartermaster.dead", "[name] (dead)"),
            -- The Locate button's tooltips, by its state (locate.row_state).
            locate = {
                ready = text("quartermaster.locate", "Show where these are on the Item Finder."),
                located = text("quartermaster.located", "Shown on the Item Finder. Click again to clear."),
                none = text("quartermaster.locatenodevice",
                    "Needs a powered status monitor on this sub, or an item finder you carry."),
                no_map = text("quartermaster.locatenomap", "Open a status monitor or hold an item finder once."),
                carried = text("quartermaster.locatecarried", "The Item Finder cannot show items the crew carries."),
                off = text("quartermaster.locateoff", "Locating is not available. See the console (F3)."),
            },
            -- The tab buttons, and the Item Finder tab's tooltips by its state (finder_state).
            tab_manifest = text("quartermaster.tabmanifest", "Manifest"),
            tab_finder = text("quartermaster.tabfinder", "Item Finder"),
            finder = {
                ok = text("quartermaster.findertab", "Show this tablet's Item Finder."),
                away = text("quartermaster.findernotaboard",
                    "The Item Finder works only while the tablet is aboard your crew's sub."),
                off = text("quartermaster.finderoff", "The Item Finder tab is turned off in the mod settings."),
                none = text("quartermaster.findernotablet", "No Quartermaster Tablet aboard to use as an Item Finder."),
            },
            need_tablet = text("quartermaster.needtablet", "A Quartermaster Tablet is needed aboard."),
            -- The condition states' words (manifest.CONDITION_STATES).
            conditions = {
                empty = text("quartermaster.condempty", "empty"),
                low = text("quartermaster.condlow", "low"),
                partial = text("quartermaster.condpartial", "partial"),
            },
        }
    end
    return texts_cache
end

-- Short quality names ("Normal", "Good", ...) from the game's text, cached once every quality resolved.
local function get_quality_names()
    if labels_cache ~= nil then return labels_cache end
    local labels, complete = shared.load_quality_labels(core, try)
    if complete then
        labels_cache = labels.short
    end
    return labels.short
end

-- Words for genetic material's variants ("Tainted", "Clean"), read from the game's text once per load.
local function get_gene_words()
    if gene_words_cache == nil then
        gene_words_cache = shared.load_gene_words(try, text)
    end
    return gene_words_cache
end

local function is_tablet(item)
    if item == nil or item.Removed == true then return false end
    local prefab = item.Prefab
    return prefab ~= nil and prefab.Identifier ~= nil and tostring(prefab.Identifier) == M.TABLET_ID
end

local function is_finder_comp(comp)
    return LuaUserData.IsTargetType(comp, locate.MINIMAP_CLASS) == true
end

-- The tablet's component that owns the manifest's frame the game draws while the tablet is held: not its finder
-- (a MiniMap), which is drawn while held as well.
local function find_frame(item)
    for comp in iter_clr(item.Components) do
        if comp ~= nil and comp.DrawHudWhenEquipped == true and comp.GuiFrame ~= nil and not is_finder_comp(comp) then
            return comp.GuiFrame
        end
    end
    return nil
end

-- A tablet's finder, found once per tablet: { item, id, comp (its MiniMap), frame (the MiniMap's GuiFrame), dev
-- (the device locate.click takes first), group (the tab buttons on its frame, once built), buttons, view (the window
-- showing it) }, or nil when the tablet has no MiniMap with a frame (a tablet some other mod redefined; its window
-- then has no Item Finder tab). Tab buttons an earlier load left on the frame (cl_reloadlua) are removed.
local function get_finder(item)
    local id = item.ID
    if id == nil then return nil end
    local f = finders[id]
    if f ~= nil and f.item.Removed ~= true then
        if f.none then return nil end
        return f
    end
    local comp = nil
    for c in iter_clr(item.Components) do
        if c ~= nil and is_finder_comp(c) then
            comp = c
            break
        end
    end
    if comp == nil or comp.GuiFrame == nil then
        finders[id] = { item = item, none = true, }
        return nil
    end
    local frame = comp.GuiFrame
    local stale = {}
    for child in iter_clr(frame.Children) do
        if child ~= nil and child.UserData == TABS_TAG then stale[#stale + 1] = child end
    end
    for _, child in ipairs(stale) do frame.RemoveChild(child) end
    f = { item = item, id = id, comp = comp, frame = frame, dev = { item = item, comp = comp, id = id, tablet = true, }, }
    finders[id] = f
    return f
end

-- The controlled character, nil when none or dead.
local function controlled_character()
    local ctl = Character ~= nil and Character.Controlled or nil
    if ctl == nil or ctl.Removed == true or ctl.IsDead == true then return nil end
    return ctl
end

-- Whether a tablet counts as aboard for ctl, for the hotkey, measured from the crew's sub, wherever ctl is (on a
-- docked outpost, outside, on a wreck): carried by ctl, or on the crew's sub (Submarine.MainSub) or a same-team sub
-- docked to it (Submarine.IsEntityFoundOnThisSub, Submarine.cs:2540-2565) while that sub is of ctl's team: in a
-- cabinet, on the floor or on a character of ctl's team there (not one an enemy boarder carries).
local function is_aboard(item, ctl)
    if item == nil or item.Removed == true or ctl == nil then return false end
    local owner = item.GetRootInventoryOwner()
    if owner ~= nil and owner.ID == ctl.ID then return true end
    if owner ~= nil and owner ~= item and LuaUserData.IsTargetType(owner, locate.CHARACTER_CLASS) == true
        and tostring(owner.TeamID) ~= tostring(ctl.TeamID) then
        return false
    end
    local sub = item.Submarine
    local main_sub = Submarine ~= nil and Submarine.MainSub or nil
    if sub == nil or main_sub == nil or tostring(sub.TeamID) ~= tostring(ctl.TeamID) then return false end
    return main_sub.IsEntityFoundOnThisSub(item, true) == true
end

-- The best of the tablets aboard for ctl (is_aboard): one ctl carries, else the nearest. items: an iterator.
local function best_tablet(items, ctl)
    local pos = ctl.WorldPosition
    local best, best_dist = nil, nil
    for item in items do
        if is_tablet(item) and is_aboard(item, ctl) then
            local owner = item.GetRootInventoryOwner()
            if owner ~= nil and owner.ID == ctl.ID then return item end
            local p = item.WorldPosition
            local dx, dy = p.X - pos.X, p.Y - pos.Y
            local dist = dx * dx + dy * dy
            if best_dist == nil or dist < best_dist then best, best_dist = item, dist end
        end
    end
    return best
end

-- The hotkey's tablet, looked for on a key press: one the player carries (their inventory), else the nearest aboard
-- among the main sub's items with those of the subs docked to it (Submarine.GetItems(true), as the count reads them),
-- which include the crew's. nil when there is none.
local function find_hotkey_tablet(ctl)
    if ctl == nil then return nil end
    return try("hotkey tablet", function()
        local inventory = ctl.Inventory
        if inventory ~= nil then
            for item in iter_clr(inventory.FindAllItems(nil, true)) do
                if is_tablet(item) then return item end
            end
        end
        local main_sub = Submarine ~= nil and Submarine.MainSub or nil
        if main_sub == nil then return nil end
        return best_tablet(iter_clr(main_sub.GetItems(true)), ctl)
    end)
end

-- Tablets in the controlled character's hands, by item ID.
local function held_tablets()
    local held = {}
    local controlled = Character ~= nil and Character.Controlled or nil
    if controlled == nil then return held end
    for item in iter_clr(controlled.HeldItems) do
        if is_tablet(item) and item.ID ~= nil then
            held[item.ID] = item
        end
    end
    return held
end

-- The game leaves a held item's window out with the HUD hidden, or while the controlled character is
-- incapacitated or stunned (CharacterHUD.AddToGUIUpdateList); a held tablet's window is then not counted for.
local function is_held_window_hidden()
    local ok, hidden = pcall(function()
        if GUI.DisableHUD == true then return true end
        local controlled = Character ~= nil and Character.Controlled or nil
        if controlled == nil then return false end
        local stun = controlled.Stun
        return controlled.IsIncapacitated == true or (type(stun) == "number" and stun > 0)
    end)
    if not ok then
        log_error_once("HUD", hidden)
        return false
    end
    return hidden
end

local function row_height()
    local y_scale = (GUI ~= nil and GUI.yScale) or 1.0
    return math.max(24, math.floor(y_scale * 32))
end

local function line_height()
    local y_scale = (GUI ~= nil and GUI.yScale) or 1.0
    return math.max(20, math.floor(y_scale * 24))
end

-- Manifest --------------------------------------------------------------------------------------------

-- Ends the pass and returns it: a finished pass whose manifest differs from the shown one (or skipped a different
-- number of items) replaces it; a failed one keeps the last complete manifest, or marks the count failed when
-- there is none. A finished pass also hands its finder devices to locate, and keeps the tablets among them for the
-- hotkey's window (scan_tablets). The next pass starts REFRESH_INTERVAL later either way.
-- Hands Locate the last pass's finder devices; with the Item Finder tab off, none of the tablets' (a tablet's finder
-- is then never shown, so Locate does not search on one).
local function hand_devices(finder_on)
    devices_finder_on = finder_on
    local devices = {}
    for _, dev in ipairs(pass_finders) do
        if finder_on or not dev.tablet then devices[#devices + 1] = dev end
    end
    try("Locate.devices", function() locate.set_devices(devices) end)
end

local function end_pass(now)
    local done = pass
    pass = nil
    last_scan = now
    if not done.complete then
        if rows == nil and not count_failed then
            count_failed = true
            rows_version = rows_version + 1
        end
        return done
    end
    pass_finders = done.finders
    hand_devices(switch_on(M.FINDER_SETTING))
    -- The tablets the pass saw (their finders), for the hotkey's window when it has no tablet yet.
    local tablets = {}
    for _, dev in ipairs(done.finders) do
        if dev.tablet then tablets[#tablets + 1] = dev.item end
    end
    scan_tablets = tablets
    scan_tablets_version = scan_tablets_version + 1
    local job = done.finish
    if rows == nil or job.changed or done.skipped ~= rows_skipped then
        rows = job.rows
        row_categories = job.category_rows
        rows_skipped = done.skipped
        count_failed = false
        rows_version = rows_version + 1
    end
    return done
end

-- One frame of the pass in progress: a budget of items read, or once every list is read, a budget of finishing
-- work. Returns the pass once it has ended (end_pass), else nil. A step that throws (logged once) ends the pass
-- incomplete.
local function step_pass(now)
    local current = pass
    local ended = try("Manifest.pass", function()
        if current.finish == nil then
            if not manifest.step(current, M.ITEMS_PER_FRAME) then return false end
            if not current.complete then return true end
            current.finish = manifest.new_finish(current.records, get_quality_names(), rows, get_texts().conditions)
            return false
        end
        local _, done = manifest.finish_step(current.finish, M.FINISH_PER_FRAME)
        return done == true
    end)
    if ended == false then return nil end
    if ended == nil then current.complete = false end
    return end_pass(now)
end

-- What the list shows: "rows" (the manifest), "scanning" (counting, no manifest yet) or "failed" (the count
-- failed and there is no manifest yet).
local function list_state()
    if rows ~= nil then return "rows" end
    if count_failed then return "failed" end
    return "scanning"
end

-- Window ----------------------------------------------------------------------------------------------

-- A root left in the frame by an earlier load (cl_reloadlua) still calls that load's code: remove it.
local function remove_stale_roots(frame)
    local stale = {}
    for child in iter_clr(frame.Children) do
        if child ~= nil and child.UserData == ROOT_TAG then
            stale[#stale + 1] = child
        end
    end
    for _, child in ipairs(stale) do
        frame.RemoveChild(child)
    end
end

local render

-- Tabs ------------------------------------------------------------------------------------------------
-- The window's two tabs: Manifest (the view's frame) and Item Finder (its tablet's finder frame, view.finder). The
-- frame of the tab not shown is hidden; a held tablet's game draws both components (Item.cs:3215-3320) and a hidden
-- frame is left out of the GUI update list (GUIComponent.AddToGUIUpdateList, GUIComponent.cs:589-601). Each frame
-- carries the same two tab buttons.

-- The finder's frame hidden, its search bar left (MiniMap.AddToGUIUpdateList shows the bar's popup while the bar is
-- selected, MiniMap.cs:501-503).
local function hide_finder(f)
    if f == nil then return end
    f.frame.Visible = false
    pcall(function() f.comp.searchBar.Deselect() end)
end

-- Moves to frame the drag offset of from, so the frame shown next is where the one hidden was (each is dragged on
-- its own: ItemComponent's drag handle).
local function same_place(from, to)
    pcall(function() to.RectTransform.ScreenSpaceOffset = from.RectTransform.ScreenSpaceOffset end)
end

-- Highlights the shown tab's button on both frames and greys the Item Finder's when it cannot be shown, with why.
local function update_tab_buttons(view)
    local texts = get_texts()
    local sets = { view.tab_buttons, }
    if view.finder ~= nil and view.finder.buttons ~= nil then sets[2] = view.finder.buttons end
    for _, set in ipairs(sets) do
        set.manifest.Selected = view.tab == M.TAB_MANIFEST
        set.finder.Selected = view.tab == M.TAB_FINDER
        set.finder.Enabled = view.finder_state == "ok"
        set.finder.ToolTip = make_rich_string(texts.finder[view.finder_state] or texts.finder.none, false)
    end
end

-- Shows a tab: the Item Finder's only when the view's finder can be shown (finder_state "ok"), else the Manifest.
local function show_tab(view, tab)
    local f = view.finder
    if tab == M.TAB_FINDER and (f == nil or view.finder_state ~= "ok") then tab = M.TAB_MANIFEST end
    local was = view.tab
    view.tab = tab
    if tab == M.TAB_FINDER then
        if was ~= M.TAB_FINDER then same_place(view.frame, f.frame) end
        f.view = view
        view.frame.Visible = false
        f.frame.Visible = true
    else
        if f ~= nil then
            if was == M.TAB_FINDER then same_place(f.frame, view.frame) end
            hide_finder(f)
        end
        if not view.closed then view.frame.Visible = true end
    end
    update_tab_buttons(view)
end

-- A tab button clicked on either frame.
local function pick_tab(view, tab)
    if view == nil or tab == view.tab then return end
    show_tab(view, tab)
end

-- The two tab buttons (style GUITabButton) in a horizontal layout group; on_pick(tab) handles a click.
local function add_tab_buttons(parent_rt, width, on_pick)
    local texts = get_texts()
    local buttons = {}
    for _, spec in ipairs({ { M.TAB_MANIFEST, "manifest", texts.tab_manifest, }, { M.TAB_FINDER, "finder", texts.tab_finder, }, }) do
        local tab = spec[1]
        local button = GUI.Button(GUI.RectTransform(Vector2(width, 1.0), parent_rt), make_raw_lstring(spec[3]),
            GUI.Alignment.Center, "GUITabButton")
        button.UserData = "qm_tab:" .. tab
        button.OnClicked = function()
            try("tab.OnClicked", function() on_pick(tab) end)
            return true
        end
        buttons[spec[2]] = button
    end
    return buttons
end

-- The tab buttons on the finder's frame, top right. The finder's own CreateGUI clears its frame's children
-- (MiniMap.cs:223-225), again whenever the frame's size changes (MiniMap.cs:731-733), and a cleared child's Parent is
-- null (RectTransform.ClearChildren, RectTransform.cs:807-813): the kept group is then put back, one read a frame.
local function ensure_finder_tabs(f)
    local group = f.group
    if group ~= nil then
        if group.RectTransform.Parent == nil then group.RectTransform.Parent = f.frame.RectTransform end
        return
    end
    group = GUI.LayoutGroup(GUI.RectTransform(Vector2(M.FINDER_TABS_SIZE[1], M.FINDER_TABS_SIZE[2]),
        f.frame.RectTransform, GUI.Anchor.TopRight), true)
    group.UserData = TABS_TAG
    group.Stretch = true
    group.RelativeSpacing = 0.02
    pcall(function()
        group.RectTransform.RelativeOffset = Vector2(M.FINDER_TABS_OFFSET[1], M.FINDER_TABS_OFFSET[2])
    end)
    f.group = group
    f.buttons = add_tab_buttons(group.RectTransform, 0.49, function(tab) pick_tab(f.view, tab) end)
    group.Recalculate()
end

-- The state of a view's Item Finder tab: "off" (the switch), "none" (no tablet, or one without a finder), "away"
-- (the tablet's own-sub rule, locate.is_tablet_finder_allowed) or "ok"; and the finder. Reads nothing when off.
local function finder_state(view, finder_on, ctl)
    if not finder_on then return "off", nil end
    local tablet = view.is_hotkey and hotkey_tablet or view.item
    if tablet == nil or tablet.Removed == true then return "none", nil end
    local f = get_finder(tablet)
    if f == nil then return "none", nil end
    if not locate.is_tablet_finder_allowed(tablet, ctl) then return "away", f end
    return "ok", f
end

-- Per frame for an open view: its finder and the Item Finder tab's state brought up to date (a tab that can no
-- longer be shown goes back to the Manifest), and the finder's tab buttons put back when its frame was rebuilt.
local function update_finder(view, finder_on, ctl)
    local state, f = finder_state(view, finder_on, ctl)
    if view.finder ~= f then
        if view.finder ~= nil then
            if view.tab == M.TAB_FINDER then show_tab(view, M.TAB_MANIFEST) end
            hide_finder(view.finder)
        end
        view.finder = f
        view.finder_state = nil
        -- Hidden until the Item Finder tab shows it.
        if view.tab ~= M.TAB_FINDER then hide_finder(f) end
    end
    if f ~= nil then ensure_finder_tabs(f) end
    if view.finder_state ~= state then
        view.finder_state = state
        if view.tab == M.TAB_FINDER and state ~= "ok" then
            show_tab(view, M.TAB_MANIFEST)
        else
            update_tab_buttons(view)
        end
    end
end

local function close_view(view)
    pcall(function() view.search.Deselect() end)
    if view.tab == M.TAB_FINDER then show_tab(view, M.TAB_MANIFEST) end
    if view.is_hotkey then
        hotkey_open = false
        return
    end
    view.closed = true
    view.frame.Visible = false
end

local function toggle_row(view, pid)
    if view.expanded[pid] then
        view.expanded[pid] = nil
    else
        view.expanded[pid] = true
    end
    view.walk = nil
    render(view)
end

-- Highlights the selected category's button (All's when none is) and disables each category with no row
-- listed, except the selected one, which stays clickable when its category empties. Eleven buttons, no rows read.
local function update_category_buttons(view)
    for _, cb in ipairs(view.category_buttons) do
        local selected = cb.flag == view.category
        cb.button.Selected = selected
        if cb.flag ~= nil then
            cb.button.Enabled = selected or (rows ~= nil and (row_categories[cb.flag] or 0) > 0)
        end
    end
end

-- A category button clicked, as the store's (Store.cs:853-866): the selected one again shows everything; a
-- category clears the search box (and view.query with it, so tick does not take the cleared box for typing);
-- a change scrolls to the top. The redraw follows in tick (view.rendered_category).
local function pick_category(view, flag)
    local category = flag
    if flag == view.category then category = nil end
    if category ~= nil then
        view.search.Text = ""
        view.query = ""
    end
    if category ~= view.category then
        view.list.BarScroll = 0
    end
    view.category = category
    update_category_buttons(view)
end

-- The side of a category button in a column of that rect: the column's width, or less so that every button fits
-- its height.
local function category_side(rect)
    local n = #manifest.CATEGORIES + 1
    local fit = math.floor((rect.Height - M.CATEGORY_SPACING * (n - 1)) / n)
    return math.max(1, math.min(rect.Width, fit))
end

-- Sizes the category buttons again when their column's width or height changed (the window's size or the
-- resolution): one read of the column's size per open window per frame.
local function fit_category_buttons(view)
    local rect = view.category_column.Rect
    if rect.Width == view.column_width and rect.Height == view.column_height then return end
    view.column_width, view.column_height = rect.Width, rect.Height
    local side = category_side(rect)
    for _, cb in ipairs(view.category_buttons) do
        cb.button.RectTransform.Resize(Point(side, side))
    end
    view.category_column.Recalculate()
end

-- The column of category buttons (styles CategoryButton.<name>, tooltips MapEntityCategory.<name>): All, then
-- manifest.CATEGORIES.
local function add_category_buttons(view)
    view.category_buttons = {}
    local rect = view.category_column.Rect
    view.column_width, view.column_height = rect.Width, rect.Height
    local side = category_side(rect)
    local function add(flag, name)
        local button = GUI.Button(GUI.RectTransform(Point(side, side), view.category_column.RectTransform),
            make_raw_lstring(""), GUI.Alignment.Center, "CategoryButton." .. name)
        button.UserData = "qm_cat:" .. name
        button.ToolTip = make_rich_string(text("MapEntityCategory." .. name, name), false)
        button.OnClicked = function()
            try("category.OnClicked", function() pick_category(view, flag) end)
            return true
        end
        view.category_buttons[#view.category_buttons + 1] = { flag = flag, button = button, }
    end
    add(nil, "All")
    for _, c in ipairs(manifest.CATEGORIES) do
        add(c.flag, c.name)
    end
    view.category_column.Recalculate()
end

local function make_search_box(rect)
    if GUI.CreateFilterBox ~= nil then
        local ok, box = pcall(function() return GUI.CreateFilterBox(rect) end)
        if ok and box ~= nil then return box end
    end
    return GUI.TextBox(rect, "")
end

-- view: { item (nil for the hotkey's window), frame, root, list, search, close_button, tab_buttons = { manifest,
-- finder }, tab (M.TAB_MANIFEST or M.TAB_FINDER), finder (the finder of its tablet, get_finder), finder_state
-- (finder_state's), locate_on (the rows were built with Locate buttons), query, expanded = { [pid] },
-- category (the selected category's flag, nil for All), category_column, category_buttons = { { flag, button } },
-- column_width, column_height (the column's size the buttons were sized for), closed, is_hotkey, entries = { [pid] =
-- cached row }, placeholders = { [tag] = block }, note (the partial-count note's block), layout (what the list
-- holds, in order), layout_full (the layout came from a finished walk and shows rows), width, walk (the redraw in
-- progress), dirty (a redraw is left to finish), rendered_version, rendered_query, rendered_state, rendered_category,
-- rendered_locate (locate.version) (what the redraw in progress, or the last one, was for) }.
local function build_view(item, frame)
    remove_stale_roots(frame)
    local texts = get_texts()
    local view = {
        item = item,
        frame = frame,
        query = "",
        expanded = {},
        category = nil,
        closed = false,
        is_hotkey = false,
        tab = M.TAB_MANIFEST,
        finder = nil,
        finder_state = nil,
        locate_on = true,
        entries = {},
        placeholders = {},
        note = nil,
        layout = nil,
        layout_full = false,
        width = nil,
        walk = nil,
        dirty = false,
        rendered_version = nil,
        rendered_query = nil,
        rendered_state = nil,
        rendered_category = nil,
        rendered_locate = nil,
    }

    local root = GUI.LayoutGroup(GUI.RectTransform(Vector2(0.92, 0.9), frame.RectTransform, GUI.Anchor.Center), false)
    root.UserData = ROOT_TAG
    root.RelativeSpacing = 0.015
    root.Stretch = true
    view.root = root

    local header = GUI.LayoutGroup(GUI.RectTransform(Vector2(1.0, 0.08), root.RectTransform), true, GUI.Anchor.CenterLeft)
    header.Stretch = true
    local title = GUI.TextBlock(
        GUI.RectTransform(Vector2(0.5, 1.0), header.RectTransform),
        make_rich_string(texts.title, false),
        nil,
        GUI.Style.SubHeadingFont or GUI.Style.Font,
        GUI.Alignment.CenterLeft
    )
    title.CanBeFocused = false
    -- The two tab buttons, between the title and the close button (the finder's frame has the same two).
    view.tab_buttons = add_tab_buttons(header.RectTransform, 0.2, function(tab) pick_tab(view, tab) end)
    local close_button = GUI.Button(
        GUI.RectTransform(Vector2(0.1, 1.0), header.RectTransform),
        make_raw_lstring(""),
        GUI.Alignment.Center,
        "GUICancelButton"
    )
    close_button.UserData = "qm_close"
    close_button.OnClicked = function()
        try("close.OnClicked", function() close_view(view) end)
        return true
    end
    view.close_button = close_button

    local search = make_search_box(GUI.RectTransform(Vector2(1.0, 0.07), root.RectTransform))
    search.UserData = "qm_search"
    view.search = search

    -- The category buttons' column left of the list, as in the store.
    local body = GUI.LayoutGroup(GUI.RectTransform(Vector2(1.0, 0.85), root.RectTransform), true)
    body.RelativeSpacing = 0.015
    body.Stretch = true
    local column = GUI.LayoutGroup(GUI.RectTransform(Vector2(M.CATEGORY_COLUMN_WIDTH, 1.0), body.RectTransform), false,
        GUI.Anchor.TopCenter)
    column.AbsoluteSpacing = M.CATEGORY_SPACING
    column.UserData = "qm_categories"
    view.category_column = column

    local list = GUI.ListBox(GUI.RectTransform(Vector2(1.0 - M.CATEGORY_COLUMN_WIDTH, 1.0), body.RectTransform))
    list.UserData = "qm_list"
    view.list = list

    root.Recalculate()
    body.Recalculate()
    -- Sized from the column once the layout has its height.
    add_category_buttons(view)
    frame.Visible = true
    -- A held tablet's game draws its finder's frame too: hidden until the Item Finder tab shows it.
    if item ~= nil then hide_finder(get_finder(item)) end
    update_tab_buttons(view)
    return view
end

-- Sets a text block's text only when it changed (entry[field] holds the text last set).
local function set_text(entry, field, block, value)
    if entry[field] == value then return end
    block.Text = make_rich_string(value, false)
    entry[field] = value
end

-- Cut text ---------------------------------------------------------------------------------------------
-- A row's name and split, and a holder line's label and detail, are cut to their column with "..." at the end
-- (store.lua measures its owned text the same way), the whole text in the block's tooltip.

local ELLIPSIS = "..."

-- What fitting a text into a block needs, read once the block's layout is recalculated: its usable width in
-- pixels (its Rect less its padding), its font and its text scale (GUITextBlock draws Font.MeasureString's size
-- times TextScale).
local function fit_of(block)
    local pad = block.Padding
    local pad_x = (pad ~= nil and ((pad.X or 0) + (pad.Z or 0))) or 0
    local scale = block.TextScale
    if type(scale) ~= "number" or scale <= 0 then scale = 1 end
    return { width = block.Rect.Width - pad_x, font = block.Font, scale = scale, }
end

-- value as it fits fit.width, and whether it was cut: whole when it fits (one measure), else the longest start
-- that fits with "..." after it. The search starts at the length the text's average character width gives and
-- widens in doubling steps until the cut is bracketed, then halves: two or three more measures when the guess is
-- close, about twice log2 of the length at worst. Trailing spaces are dropped before the "...", and so are
-- characters \128 to \255 (under reference Lua the bytes of a part character; under MoonSharp, whose strings are
-- UTF-16, whole characters such as the separator "·"). A block with no width or font yet shows the whole text.
local function cut_text(fit, value)
    local font, width, scale = fit.font, fit.width, fit.scale
    if value == "" or font == nil or width <= 0 then return value, false end
    local function measure(s)
        return font.MeasureString(make_raw_lstring(s)).X * scale
    end
    local whole = measure(value)
    if whole <= width then return value, false end
    local n = #value
    -- Whether the first len characters and "..." fit ("..." alone is kept whatever its width).
    local function fits(len)
        return len == 0 or measure(value:sub(1, len) .. ELLIPSIS) <= width
    end
    -- lo: a length that fits; hi: the longest that may (every longer one does not).
    local guess = math.max(0, math.min(n - 1, math.floor(n * width / whole) - #ELLIPSIS))
    local lo, hi
    local step = 1
    if fits(guess) then
        lo, hi = guess, n - 1
        while lo + step <= hi do
            if not fits(lo + step) then
                hi = lo + step - 1
                break
            end
            lo = lo + step
            step = step * 2
        end
    else
        lo, hi = 0, guess - 1
        while guess - step > 0 do
            if fits(guess - step) then
                lo = guess - step
                break
            end
            hi = guess - step - 1
            step = step * 2
        end
    end
    while lo < hi do
        local mid = math.floor((lo + hi + 1) / 2)
        if fits(mid) then lo = mid else hi = mid - 1 end
    end
    return (value:sub(1, lo):gsub("[%s\128-\255]+$", "")) .. ELLIPSIS, true
end

-- Shows value in block (cut_text), with the whole text as the block's tooltip when it was cut; was_cut: the block
-- shows a cut text now. Returns whether value was cut. The game draws the tooltip of the component under the mouse
-- (GUI.MouseOn), and only a component that CanBeFocused can be that, so a cut block is made focusable. In a row a
-- click on it still reaches the row's button, since GUI.IsMouseOn counts the button's children; a holder line's
-- layout stays unfocusable, so the list still never hovers or selects the line (GUIListBox tests the line itself).
local function show_cut(block, fit, value, was_cut)
    local shown, cut = cut_text(fit, value)
    block.Text = make_rich_string(shown, false)
    if cut then
        block.ToolTip = make_rich_string(value, false)
        block.CanBeFocused = true
    elseif was_cut then
        block.ToolTip = make_rich_string("", false)
        block.CanBeFocused = false
    end
    return cut
end

-- show_cut only when the text changed (entry[field] holds the whole text last shown), so a text is measured only
-- when its row is built or the text changes, never per frame.
local function set_fit(entry, field, block, fit, value)
    if entry[field] == value then return end
    local cut_field = field .. "_cut"
    entry[cut_field] = show_cut(block, fit, value, entry[cut_field] == true)
    entry[field] = value
end

-- The row's header split: the one the finishing work wrote (manifest.new_finish with names), else made here.
-- words: the condition states' words.
local function row_split(row, names, words)
    if row.split_text ~= nil then return row.split_text end
    return manifest.row_split_text(row, names, words)
end

-- Locate buttons ------------------------------------------------------------------------------------------
-- A row's last column: a button (the status monitor's own Item Finder mode button) that runs the game's Item
-- Finder search for the row's item type (locate.lua), on the window's own tablet finder first. With the LocateButton
-- switch off the rows have no such column and the split takes its width.

-- The split's share of a row, with and without the Locate column (whose width it gives up).
local SPLIT_WIDTH, LOCATE_WIDTH = 0.34, 0.10

-- Every holder of the row is a crew member: the game's search skips character inventories (MiniMap.cs:991).
local function is_crew_only(row)
    for _, line in ipairs(row.holders) do
        if line.kind ~= manifest.HOLDER_CREW then return false end
    end
    return true
end

-- Brings a row's Locate button to its state (locate.row_state), writing only when the state changed.
local function show_locate(entry, pid, texts)
    if entry.locate_button == nil then return end
    local state = locate.row_state(pid, entry.crew_only)
    if entry.locate_state == state then return end
    locate.apply(entry.locate_button, state, texts.locate[state])
    entry.locate_state = state
end

-- The mouse is on the row's Locate button: GUIButton.Update clicks a button whenever GUI.IsMouseOn counts it,
-- which a click on a child button also does (GUI.cs:912-921), so the row then leaves the click to the button.
local function is_on_locate(entry)
    local button = entry.locate_button
    if button == nil then return false end
    local ok, on = pcall(function() return GUI.IsMouseOn(button) end)
    return ok and on == true
end

-- Builds a row's header (a button that expands it) and returns its cache entry.
local function add_row(view, row, names, width, texts)
    local content = view.list.Content
    local entry = {}
    local button = GUI.Button(
        GUI.RectTransform(Point(width, row_height()), content.RectTransform),
        make_raw_lstring(""),
        GUI.Alignment.Left,
        "ListBoxElement"
    )
    -- Out of the list until the redraw places it (render): at once, so a build that throws leaves nothing behind.
    button.RectTransform.Parent = nil
    button.UserData = "qm_row:" .. row.pid
    local pid = row.pid
    button.OnClicked = function()
        if is_on_locate(entry) then return true end
        try("row.OnClicked", function() toggle_row(view, pid) end)
        return true
    end
    entry.button = button

    local layout = GUI.LayoutGroup(GUI.RectTransform(Vector2(1.0, 1.0), button.RectTransform), true, GUI.Anchor.CenterLeft)
    layout.Stretch = true
    layout.RelativeSpacing = 0.01
    layout.CanBeFocused = false

    entry.marker_text = view.expanded[pid] and "-" or "+"
    local marker = GUI.TextBlock(GUI.RectTransform(Vector2(0.04, 1.0), layout.RectTransform),
        make_rich_string(entry.marker_text, false), nil, GUI.Style.Font, GUI.Alignment.Center)
    marker.CanBeFocused = false
    entry.marker = marker

    if row.icon ~= nil then
        pcall(function()
            local image = GUI.Image(GUI.RectTransform(Vector2(0.07, 0.9), layout.RectTransform), row.icon, true)
            image.CanBeFocused = false
        end)
    end

    -- The name and the split are written once the layout has sized them, cut to fit (set_fit).
    local name_block = GUI.TextBlock(GUI.RectTransform(Vector2(0.37, 1.0), layout.RectTransform),
        make_rich_string("", false), nil, GUI.Style.Font, GUI.Alignment.CenterLeft)
    name_block.CanBeFocused = false
    name_block.UserData = "qm_name"

    entry.total_text = tostring(row.total)
    local total_block = GUI.TextBlock(GUI.RectTransform(Vector2(0.08, 1.0), layout.RectTransform),
        make_rich_string(entry.total_text, false), nil, GUI.Style.Font, GUI.Alignment.CenterRight)
    total_block.CanBeFocused = false
    total_block.UserData = "qm_total"
    entry.total_block = total_block

    local split_width = view.locate_on and SPLIT_WIDTH or SPLIT_WIDTH + LOCATE_WIDTH
    local split_block = GUI.TextBlock(GUI.RectTransform(Vector2(split_width, 1.0), layout.RectTransform),
        make_rich_string("", false), nil, GUI.Style.SmallFont or GUI.Style.Font, GUI.Alignment.CenterLeft)
    split_block.CanBeFocused = false
    split_block.UserData = "qm_split"
    entry.split_block = split_block

    entry.prefab = row.prefab
    entry.crew_only = is_crew_only(row)
    if view.locate_on then
        -- Its width taken from the split's; the style's sprite (102x48, maintainaspectratio) fits about 0.1 of a row.
        local locate_button = GUI.Button(GUI.RectTransform(Vector2(LOCATE_WIDTH, 0.9), layout.RectTransform),
            make_raw_lstring(""), GUI.Alignment.Center, "StatusMonitorButton.ItemFinder")
        locate_button.UserData = "qm_locate"
        locate_button.OnClicked = function()
            try("locate.OnClicked", function()
                -- The window's own tablet finder first; a search run on it shows the Item Finder tab.
                local first = view.finder_state == "ok" and view.finder ~= nil and view.finder.dev or nil
                if locate.click(pid, entry.prefab, first) == true then show_tab(view, M.TAB_FINDER) end
            end)
            return true
        end
        entry.locate_button = locate_button
        show_locate(entry, pid, texts)
    end

    entry.row_sig = row.sig
    layout.Recalculate()
    set_fit(entry, "name_text", name_block, fit_of(name_block), row.name)
    entry.split_fit = fit_of(split_block)
    set_fit(entry, "split_text", split_block, entry.split_fit, row_split(row, names, texts.conditions))
    return entry
end

-- Brings a built row's header up to date, writing only the texts that changed; a row whose signature
-- (manifest.finish_step) is unchanged only has its marker and its Locate button checked.
local function update_row(view, entry, row, names, texts)
    set_text(entry, "marker_text", entry.marker, view.expanded[row.pid] and "-" or "+")
    if row.sig == nil or entry.row_sig ~= row.sig then
        set_text(entry, "total_text", entry.total_block, tostring(row.total))
        set_fit(entry, "split_text", entry.split_block, entry.split_fit, row_split(row, names, texts.conditions))
        entry.crew_only = is_crew_only(row)
        entry.row_sig = row.sig
    end
    entry.prefab = row.prefab
    show_locate(entry, row.pid, texts)
end

local function add_holder_line(view, row, line, names, texts, width)
    local content = view.list.Content
    local label = manifest.holder_label(line, texts)
    local detail = manifest.holder_detail_text(row, line, names, texts.conditions)
    local layout = GUI.LayoutGroup(GUI.RectTransform(Point(width, line_height()), content.RectTransform), true,
        GUI.Anchor.CenterLeft)
    -- Out of the list until the redraw places it (render): at once, as for a row.
    layout.RectTransform.Parent = nil
    layout.Stretch = true
    layout.CanBeFocused = false
    layout.UserData = "qm_holder:" .. row.pid .. ":" .. tostring(line.key)
    local indent = GUI.TextBlock(GUI.RectTransform(Vector2(0.08, 1.0), layout.RectTransform), make_rich_string("", false))
    indent.CanBeFocused = false
    -- Written once the layout has sized them, cut to fit; a line is built again when it changes (walk_row).
    local name_block = GUI.TextBlock(GUI.RectTransform(Vector2(0.47, 1.0), layout.RectTransform),
        make_rich_string("", false), nil, GUI.Style.SmallFont or GUI.Style.Font, GUI.Alignment.CenterLeft)
    name_block.CanBeFocused = false
    name_block.UserData = "qm_holder_name"
    local detail_block = GUI.TextBlock(GUI.RectTransform(Vector2(0.45, 1.0), layout.RectTransform),
        make_rich_string("", false), nil, GUI.Style.SmallFont or GUI.Style.Font, GUI.Alignment.CenterLeft)
    detail_block.CanBeFocused = false
    detail_block.UserData = "qm_holder_detail"
    layout.Recalculate()
    show_cut(name_block, fit_of(name_block), label, false)
    show_cut(detail_block, fit_of(detail_block), detail, false)
    return layout
end

-- The text shown when no row is: "qm_scanning" while the first count runs, "qm_failed" when it failed, else
-- "qm_empty".
local function placeholder(view, tag, message, width)
    local block = view.placeholders[tag]
    if block == nil then
        block = GUI.TextBlock(GUI.RectTransform(Point(width, row_height()), view.list.Content.RectTransform),
            make_rich_string(message, false), nil, GUI.Style.Font, GUI.Alignment.Center)
        block.CanBeFocused = false
        block.UserData = tag
        view.placeholders[tag] = block
    end
    return block
end

-- The note above the rows when the count left out items that could not be read ("qm_partial").
local function partial_note(view, count, width)
    local message = get_texts().partial:gsub("%[count%]", tostring(count))
    local note = view.note
    if note == nil then
        local block = GUI.TextBlock(GUI.RectTransform(Point(width, row_height()), view.list.Content.RectTransform),
            make_rich_string(message, false), nil, GUI.Style.SmallFont or GUI.Style.Font, GUI.Alignment.Center)
        block.CanBeFocused = false
        block.UserData = "qm_partial"
        note = { block = block, text = message, }
        view.note = note
    end
    set_text(note, "text", note.block, message)
    return note.block
end

-- Puts placed (GUI components, in order) into the list when layout (a key for them) differs from what it holds,
-- keeping the scroll position.
local function apply_layout(view, placed, layout)
    if layout == view.layout then return end
    local list = view.list
    local content = list.Content
    local scroll = list.BarScroll
    view.layout = nil -- cleared: a throw below must not leave it matching what the list no longer holds
    content.ClearChildren()
    local content_rt = content.RectTransform
    for _, comp in ipairs(placed) do
        comp.RectTransform.Parent = content_rt
    end
    list.RecalculateChildren()
    list.UpdateScrollBarSize()
    list.BarScroll = scroll
    view.layout = layout
end

-- Walks one row of the list for render: builds or updates its header and, when expanded, its holder lines, and
-- adds them to walk.placed. Returns false when the frame's build budget (walk.built) ran out first; the row is
-- then walked again next frame (holder lines already built are kept in entry.next_lines).
local function walk_row(view, walk, row, names, texts)
    local width = view.width
    local entry = view.entries[row.pid]
    if entry == nil then
        if walk.built >= M.ROWS_PER_FRAME then return false end
        entry = add_row(view, row, names, width, texts)
        view.entries[row.pid] = entry
        walk.built = walk.built + 1
    else
        update_row(view, entry, row, names, texts)
    end
    if not view.expanded[row.pid] then
        walk.placed[#walk.placed + 1] = entry.button
        walk.keys[#walk.keys + 1] = row.pid
        return true
    end
    local sig = row.holders_sig or manifest.holders_signature(row)
    if entry.holders_sig ~= sig then
        if entry.next_sig ~= sig then
            entry.next_lines = {}
            entry.next_sig = sig
        end
        local lines = entry.next_lines
        while #lines < #row.holders do
            if walk.built >= M.ROWS_PER_FRAME then return false end
            lines[#lines + 1] = add_holder_line(view, row, row.holders[#lines + 1], names, texts, width)
            walk.built = walk.built + 1
        end
        entry.holder_lines = lines
        entry.holders_sig = sig
        entry.next_lines = nil
        entry.next_sig = nil
    end
    walk.placed[#walk.placed + 1] = entry.button
    for _, line_block in ipairs(entry.holder_lines) do
        walk.placed[#walk.placed + 1] = line_block
    end
    walk.keys[#walk.keys + 1] = row.pid .. "\1" .. sig
    return true
end

-- Brings the list up to date with the current manifest, the search text, the category and the expanded rows,
-- keeping the scroll position (the search box itself is never rebuilt). A redraw is a walk over the list that may
-- span frames: each frame walks at most WALK_PER_FRAME rows and builds at most ROWS_PER_FRAME rows or holder lines,
-- and view.dirty stays true until the walk is done (view.walk = nil starts it again). Rows are built once and kept
-- per item type; a row whose signature changed gets only its changed texts. The list is cleared and refilled from
-- the kept rows only once the walk is done and what it shows, or its order, changed (a row shown or hidden,
-- expanded or collapsed, or an expanded row's holder lines changed); changes inside collapsed rows touch nothing.
-- Until then it keeps what it shows, except while it shows no rows yet: then each frame shows the rows walked
-- so far.
render = function(view)
    local width = view.list.Content.Rect.Width
    if width <= 0 then
        width = math.floor(view.frame.Rect.Width * 0.8)
    end
    if view.width ~= width then
        -- Rows are sized (and their texts cut) in pixels: a new width builds them again.
        view.width = width
        view.entries = {}
        view.placeholders = {}
        view.note = nil
        view.layout = nil
        view.layout_full = false
        view.walk = nil
    end
    local walk = view.walk
    if walk == nil then
        walk = { next = 1, shown = 0, placed = {}, keys = {}, q = manifest.query_key(view.query), cat = view.category, }
        view.walk = walk
        -- Dirty until the walk is done, so a walk that throws part way goes on next frame.
        view.dirty = true
        view.rendered_version = rows_version
        view.rendered_query = view.query
        view.rendered_state = list_state()
        view.rendered_category = view.category
        view.rendered_locate = view.locate_on and locate.version() or 0
        update_category_buttons(view)
    end
    walk.built = 0
    local texts = get_texts()
    local names = get_quality_names()
    local list_rows = rows or {}
    local walked = 0
    while walk.next <= #list_rows do
        if walked >= M.WALK_PER_FRAME then break end
        walked = walked + 1
        local row = list_rows[walk.next]
        if manifest.matches_key(row, walk.q) and manifest.matches_category(row, walk.cat) then
            if not walk_row(view, walk, row, names, texts) then break end
            walk.shown = walk.shown + 1
        end
        walk.next = walk.next + 1
    end
    if walk.next <= #list_rows then
        view.dirty = true
        if not view.layout_full and #walk.placed > 0 then
            apply_layout(view, walk.placed, table.concat(walk.keys, "\n"))
        end
        return
    end
    local placed, keys = {}, {}
    if rows ~= nil and rows_skipped > 0 then
        placed[1] = partial_note(view, rows_skipped, width)
        keys[1] = "\3qm_partial"
    end
    for _, comp in ipairs(walk.placed) do
        placed[#placed + 1] = comp
    end
    for _, key in ipairs(walk.keys) do
        keys[#keys + 1] = key
    end
    if walk.shown == 0 then
        local state = list_state()
        local tag, message = "qm_empty", texts.empty
        if state == "scanning" then
            tag, message = "qm_scanning", texts.scanning
        elseif state == "failed" then
            tag, message = "qm_failed", texts.failed
        end
        placed[#placed + 1] = placeholder(view, tag, message, width)
        keys[#keys + 1] = "\2" .. tag
    end
    apply_layout(view, placed, table.concat(keys, "\n"))
    view.layout_full = walk.shown > 0
    view.walk = nil
    view.dirty = false
end

-- Hotkey ----------------------------------------------------------------------------------------------

-- The setting, or nil and why not (the line the console shows).
local function find_setting(kind, name)
    local ok, found, setting = pcall(function()
        return ConfigService.TryGetConfig(kind, SBQ.Package, name)
    end)
    if not ok then
        return nil, "reading the hotkey setting " .. name .. " failed (" .. (tostring(found):match("^[^\r\n]*") or "")
            .. "); the hotkey is off."
    end
    if found == true and setting ~= nil then return setting end
    return nil, "hotkey setting not found: " .. name .. "; the hotkey is off."
end

-- The hotkey's two settings (Config/Settings.xml), or nil and why not when they cannot be used.
local function find_hotkey()
    if ConfigService == nil or SettingBase == nil or SettingControl == nil then
        return nil, "no ConfigService (needs Lua For Barotrauma with mod settings); the hotkey is off."
    end
    if SBQ.Package == nil then
        return nil, "hotkey setting not found: Lua For Barotrauma gave no mod package; the hotkey is off."
    end
    local enabled, why_enabled = find_setting(SettingBase.Boolean, M.HOTKEY_ENABLED_SETTING)
    if enabled == nil then return nil, why_enabled end
    local key, why_key = find_setting(SettingControl, M.HOTKEY_SETTING)
    if key == nil then return nil, why_key end
    return { enabled = enabled, key = key, }
end

-- The feature switches (M.SWITCHES, bool settings), as organize.lua finds its settings: one not found, or whose
-- lookup throws, counts as on, said once in the console. Without LuaCs's mod settings (find_hotkey said so) all are
-- on, said nothing more.
local function find_switches()
    local found = {}
    if ConfigService == nil or SettingBase == nil or SBQ.Package == nil then return found end
    local missing = {}
    for _, name in ipairs(M.SWITCHES) do
        local ok, has, setting = pcall(function()
            return ConfigService.TryGetConfig(SettingBase.Boolean, SBQ.Package, name)
        end)
        if ok and has == true and setting ~= nil then
            found[name] = setting
        else
            missing[#missing + 1] = name
        end
    end
    if #missing > 0 then
        SBQ.log("setting not found: " .. table.concat(missing, ", ") .. "; treated as on.")
    end
    return found
end

-- Typing in the chat, the console or any text box (the search box included) holds the keyboard: a press of the
-- hotkey then belongs to the typing (CharacterHealth, CrewManager and DebugConsole check the same). A menu that
-- blocks the game's input (GUI.InputBlockingMenuOpen: the pause or settings menu, the console, the tab menu, the campaign
-- interface) takes it too.
local function is_input_taken()
    local ok, taken = pcall(function()
        return GUI.KeyboardDispatcher.Subscriber ~= nil or GUI.InputBlockingMenuOpen == true
    end)
    if not ok then
        log_error_once("KeyboardDispatcher", taken)
        return true
    end
    return taken
end

-- A campaign screen (store, map, ...) covers the game: the game then leaves a held item's window out
-- (CharacterHUD.IsCampaignInterfaceOpen), and neither of this mod's windows is shown or counted for.
local function is_campaign_ui_open()
    local ok, open = pcall(function()
        local session = Game ~= nil and Game.GameSession or nil
        local campaign = session ~= nil and session.Campaign or nil
        return campaign ~= nil and (campaign.ShowCampaignUI == true or campaign.ForceMapUI == true)
    end)
    if not ok then
        log_error_once("Campaign", open)
        return false
    end
    return open
end

-- GameScreen.AddToGUIUpdateList (after): GUI.Update and GUI.Draw handle only what was added this frame, so the
-- hotkey's window, parented to the canvas like an item's window, is added here while it is open.
-- On the Item Finder tab the tablet's finder is added instead, as the game adds a held item's component
-- (CharacterHUD.AddToGUIUpdateList, CharacterHUD.cs:313-337): MiniMap.AddToGUIUpdateList adds its frame, its room
-- tooltip and, while its search bar is selected, the bar's popup (MiniMap.cs:497-505).
local function add_hotkey_window()
    hotkey_shown = false
    if not hotkey_open or hotkey_view == nil or GUI.DisableHUD == true or is_campaign_ui_open() then return end
    local f = hotkey_view.finder
    if hotkey_view.tab == M.TAB_FINDER and f ~= nil then
        f.comp.AddToGUIUpdateList(0)
    else
        hotkey_view.frame.AddToGUIUpdateList(false, 0)
    end
    hotkey_shown = true
end

local function remove_window_patch()
    pcall(function()
        Hook.RemovePatch(M.WINDOW_PATCH_ID, "Barotrauma.GameScreen", "AddToGUIUpdateList", Hook.HookMethodType.After)
    end)
    window_patched = false
end

local function add_window_patch()
    if window_patched then return true end
    local ok, err = pcall(function()
        Hook.Patch(M.WINDOW_PATCH_ID, "Barotrauma.GameScreen", "AddToGUIUpdateList", function()
            local ok_add, err_add = pcall(add_hotkey_window)
            if not ok_add then log_error_once("window", err_add) end
        end, Hook.HookMethodType.After)
    end)
    if not ok then
        log_error_once("Hook.Patch(GameScreen.AddToGUIUpdateList)", err)
        return false
    end
    window_patched = true
    return true
end

local function build_hotkey_view()
    local frame = GUI.Frame(GUI.RectTransform(Vector2(M.WINDOW_SIZE[1], M.WINDOW_SIZE[2]), GUI.Canvas.Instance,
        GUI.Anchor.Center), "ItemUI")
    -- The handle item windows get (ItemComponent.TryCreateDragHandle): drag the window by its frame.
    pcall(function()
        GUI.DragHandle(GUI.RectTransform(Vector2(1.0, 1.0), frame.RectTransform, GUI.Anchor.Center), frame.RectTransform,
            nil)
    end)
    local view = build_view(nil, frame)
    view.is_hotkey = true
    return view
end

-- The short message a press with no tablet aboard shows, in the game's own message style (GUI.AddMessage(string,
-- Color), GUI.cs:2647, which also leaves out a message already showing).
local function say_tablet_needed()
    local c = M.MESSAGE_COLOR
    GUI.AddMessage(get_texts().need_tablet, Color(c[1], c[2], c[3], c[4]))
end

-- Opens the hotkey's window, on the Manifest tab. With HotkeyNeedsTablet on it opens only when a tablet is aboard
-- (find_hotkey_tablet, looked for on this press only), else says so; that tablet is the window's. With it off the
-- window opens without one, and a tablet found now (when the Item Finder tab is on) is the window's.
local function open_hotkey_window(needs_tablet, finder_on)
    local tablet = nil
    if needs_tablet or finder_on then tablet = find_hotkey_tablet(controlled_character()) end
    if needs_tablet and tablet == nil then
        try("tablet message", say_tablet_needed)
        return
    end
    if not add_window_patch() then return end
    if hotkey_view == nil then
        hotkey_view = build_hotkey_view()
    end
    hotkey_tablet = tablet
    tablet_checked = get_time()
    picked_version = scan_tablets_version
    hotkey_open = true
    show_tab(hotkey_view, M.TAB_MANIFEST)
end

-- One frame of the hotkey: the setting turned off closes the window and removes the patch; a press (not while
-- typing or in a menu) closes an open tablet window, else opens or closes the hotkey's window.
local function hotkey_step(tablet_open)
    if hotkey.enabled.Value ~= true then
        if hotkey_open then close_view(hotkey_view) end
        if window_patched then remove_window_patch() end
        return
    end
    if hotkey.key.IsHit() ~= true or is_input_taken() then return end
    if #tablet_open > 0 then
        for _, view in ipairs(tablet_open) do
            close_view(view)
        end
    elseif hotkey_open then
        close_view(hotkey_view)
    elseif Game ~= nil and Game.GameSession ~= nil then
        open_hotkey_window(switch_on(M.NEEDS_TABLET_SETTING), switch_on(M.FINDER_SETTING))
    end
end

-- While the hotkey's window is open: its tablet removed closes it at once, and so does its tablet no longer aboard
-- (is_aboard, checked at most every TABLET_CHECK_INTERVAL), while HotkeyNeedsTablet is on; with it off the window
-- stays open and loses its Item Finder. A window with no tablet takes the nearest the count found aboard, once per
-- complete pass, and with HotkeyNeedsTablet on closes when there is none. Nothing is read while neither switch needs a
-- tablet.
local function check_hotkey_tablet(ctl, now)
    local needs_tablet = switch_on(M.NEEDS_TABLET_SETTING)
    if hotkey_tablet ~= nil then
        local lost = hotkey_tablet.Removed == true
        if not lost and (tablet_checked == nil or now - tablet_checked >= M.TABLET_CHECK_INTERVAL) then
            tablet_checked = now
            lost = not is_aboard(hotkey_tablet, ctl)
        end
        if not lost then return end
        hotkey_tablet = nil
        picked_version = scan_tablets_version
        if needs_tablet then close_view(hotkey_view) end
        return
    end
    if not needs_tablet and not switch_on(M.FINDER_SETTING) then return end
    if picked_version ~= scan_tablets_version and ctl ~= nil then
        picked_version = scan_tablets_version
        local i = 0
        hotkey_tablet = best_tablet(function()
            i = i + 1
            return scan_tablets[i]
        end, ctl)
        tablet_checked = now
    end
    if needs_tablet and hotkey_tablet == nil then close_view(hotkey_view) end
end

-- Per frame -------------------------------------------------------------------------------------------

-- The hotkey's window on the Item Finder tab runs its tablet's finder, which no one holds, as the game runs a held
-- item's: GameScreen.Update calls Item.UpdateHUD for each item the controlled character holds (GameScreen.cs:762-778),
-- which calls ItemComponent.UpdateHUD on each of its HUD components (Item.cs:3267-3270). ItemComponent.UpdateHUD
-- (Character, float, Camera) is public and runs the component's UpdateHUDComponentSpecific (Barotrauma.dll's
-- ItemComponent, decompiled; not in .ref): MiniMap's builds the map, zooms and drags it, builds its GUI again when the
-- frame's size changed and shows the search bar (MiniMap.cs:645-764). The camera is the game screen's (LuaGame's
-- GameScreen, GameScreen.Cam at GameScreen.cs:68), which MiniMap does not read. The window patch adds the finder to
-- the GUI update list (add_hotkey_window), so it is drawn: the map draws itself through its frame's children
-- (MiniMap.cs:228-237). Run only while the window is shown, before the tab buttons are put back. Not for a tablet the
-- player holds: the game already updates it (GameScreen.cs:762-778 updates each item ctl.HasEquippedItem, Character.cs:5797,
-- a slot other than Any; the tablet's slots are Any and the hands, so that is a tablet in held, Character.HeldItems,
-- Character.cs:2072-2086), and a second update would drag and zoom its map twice a frame (MiniMap.cs:695-714). Its
-- frame is still added (add_hotkey_window): the game keeps one copy of a component added twice (GUI.cs:809-822).
local function run_hotkey_finder(view, ctl, dt, now, held)
    local f = view.finder
    if f == nil or ctl == nil or held[f.id] ~= nil then return end
    local step = tonumber(dt)
    if step == nil or step <= 0 then
        step = (last_tick ~= nil and now > last_tick) and now - last_tick or M.DEFAULT_DT
    end
    local cam = nil
    pcall(function() cam = Game.GameScreen.Cam end)
    f.comp.UpdateHUD(ctl, step, cam)
end

-- Per-frame check ("think"): cheap unless a window is open. While one is, a pass reads at most ITEMS_PER_FRAME
-- items per frame, then does at most FINISH_PER_FRAME units of finishing work per frame; a new pass starts
-- REFRESH_INTERVAL after the last one ended, and a window redraws only when the manifest, its search text, its
-- category, the list's state or the Locate buttons' state (locate.version; locate.check drops a located row whose
-- search is gone) changed, or a redraw is left to finish. An open window's category buttons are sized again when
-- their column's size changed, its Item Finder tab is kept current (update_finder), and the hotkey's window on that
-- tab runs its tablet's finder as the game runs a held item's (run_hotkey_finder). The feature switches are read
-- each frame a window is open; one that is off costs nothing more.
local function tick(dt)
    if not active then return end
    local held = held_tablets()
    local held_hidden = next(held) ~= nil and is_held_window_hidden()

    for id, view in pairs(views) do
        if held[id] == nil then
            if view.item == nil or view.item.Removed == true then
                views[id] = nil
            else
                -- Put away: the window opens on the Manifest the next time the tablet is held.
                if view.tab == M.TAB_FINDER then show_tab(view, M.TAB_MANIFEST) end
                if view.closed then
                    -- Closed with the close button: the window comes back the next time the tablet is held.
                    view.closed = false
                    view.frame.Visible = true
                end
            end
        end
    end

    local open = {}
    for id, item in pairs(held) do
        local view = views[id]
        if view ~= nil and (view.item == nil or view.item.Removed == true) then
            -- A new tablet reusing a removed one's ID (a new round) gets its own window.
            view = nil
        end
        if view == nil then
            local frame = find_frame(item)
            if frame ~= nil then
                view = build_view(item, frame)
                views[id] = view
            end
        end
        if view ~= nil and not view.closed and not held_hidden then
            open[#open + 1] = view
        end
    end

    local ctl = controlled_character()
    if hotkey ~= nil then
        local ok, err = pcall(hotkey_step, open)
        if not ok then
            log_error_once("hotkey (the hotkey is now off until cl_reloadlua)", err)
            hotkey = nil
            if hotkey_open then close_view(hotkey_view) end
        end
        if #open > 0 then
            -- The tablet's window may have been closed by the hotkey.
            local still = {}
            for _, view in ipairs(open) do
                if not view.closed then still[#still + 1] = view end
            end
            open = still
        end
    end
    -- One window at a time: holding a tablet closes the hotkey's window; so does leaving the round.
    if hotkey_open and (#open > 0 or Game == nil or Game.GameSession == nil) then
        close_view(hotkey_view)
    end
    if hotkey_open then
        try("hotkey tablet", function() check_hotkey_tablet(ctl, get_time()) end)
    end
    -- The hotkey's window counts as open once the game shows it (on the game screen, with the HUD on).
    if hotkey_open and hotkey_shown then
        open[#open + 1] = hotkey_view
    end
    hotkey_shown = false
    if is_campaign_ui_open() then
        open = {}
    end

    if #open == 0 then
        -- Closed: no scanning. A pass in progress, finishing work included, is dropped.
        pass = nil
        stats = nil
        was_open = false
        return
    end
    local started = M.clock()
    local now = get_time()
    if not was_open then
        -- A window opens: count afresh at once, showing "Counting..." rather than rows from an earlier open.
        was_open = true
        report_pending = true
        texts_cache = nil
        rows = nil
        rows_skipped = 0
        count_failed = false
        rows_version = rows_version + 1
        last_scan = nil
    end

    -- Time-gated only, so a scan that keeps failing is retried once per interval, not every frame.
    if pass == nil and (last_scan == nil or now - last_scan >= M.REFRESH_INTERVAL) then
        pass = manifest.new_pass(try, get_gene_words())
        if report_pending and stats == nil then
            stats = { frames = 0, total = 0, worst = 0, ended = nil, }
        end
    end
    if pass ~= nil then
        local ended = step_pass(now)
        if ended ~= nil and stats ~= nil then
            if ended.complete then
                stats.ended = ended
            else
                stats = nil
            end
        end
    end

    -- The switches, read once a frame.
    local locate_on = switch_on(M.LOCATE_SETTING)
    local finder_on = switch_on(M.FINDER_SETTING)
    -- The Item Finder tab off hides every tablet's finder: a row located on one is dropped, its search cleared, and
    -- Locate no longer searches on one (at once, from the last pass's devices).
    if finder_on ~= devices_finder_on then hand_devices(finder_on) end
    if not finder_on then locate.drop_tablet() end
    local locate_version = 0
    if locate_on then
        locate.check()
        locate_version = locate.version()
    end
    local state = list_state()
    local drawing = false
    for _, view in ipairs(open) do
        if view.is_hotkey and view.tab == M.TAB_FINDER then
            try("finder", function() run_hotkey_finder(view, ctl, dt, now, held) end)
        end
        update_finder(view, finder_on, ctl)
        if view.locate_on ~= locate_on then
            -- The Locate column shown or hidden: the rows are built again (as for a new width).
            view.locate_on = locate_on
            view.width = nil
            if not locate_on then locate.drop() end
        end
        fit_category_buttons(view)
        local query = view.search.Text
        if type(query) ~= "string" then query = "" end
        if query ~= view.query and view.category ~= nil then
            -- Typed in the search box: the search covers everything, as the store's does (Store.cs:714-718). The
            -- redraw this starts highlights All.
            view.category = nil
        end
        view.query = query
        if view.rendered_version ~= rows_version or view.rendered_query ~= query or view.rendered_state ~= state
            or view.rendered_category ~= view.category or view.rendered_locate ~= locate_version
            or view.width == nil then
            view.walk = nil
            render(view)
        elseif view.dirty then
            render(view)
        end
        drawing = drawing or view.dirty
    end
    last_tick = now

    if stats ~= nil then
        local ms = (M.clock() - started) * 1000
        stats.frames = stats.frames + 1
        stats.total = stats.total + ms
        if ms > stats.worst then stats.worst = ms end
        -- The line covers every frame from the pass's first until its rows are on screen.
        if stats.ended ~= nil and not drawing then
            SBQ.log(string.format("manifest: %d items read, %d rows, scan %.1f ms over %d frames, worst frame %.1f ms",
                stats.ended.items_read, #(rows or {}), stats.total, stats.frames, stats.worst))
            report_pending = false
            stats = nil
        end
    end
end

-- Public ----------------------------------------------------------------------------------------------

-- dt: the think hook's frame time (LuaCs's IEventUpdate.OnUpdate passes CoroutineManager.DeltaTime).
function M.tick(dt)
    local ok, err = pcall(tick, dt)
    if not ok then
        log_error_once("tick", err)
    end
end

function M.is_active()
    return active
end

function M.get_views()
    return views
end

-- The hotkey's window (nil before its first open) and whether it is open.
function M.get_hotkey_view()
    return hotkey_view, hotkey_open
end

-- The hotkey window's tablet (its finder is the window's), nil when it has none.
function M.get_hotkey_tablet()
    return hotkey_tablet
end

-- True while a pass is in progress: reading items, or finishing (grouping, sorting, signing).
function M.is_scanning()
    return pass ~= nil
end

-- Round end ("roundEnd"): the hotkey's window closes and the manifest is forgotten, so the next round never shows
-- this round's counts (a campaign keeps its GameSession between rounds). A pass in progress is dropped, and so are
-- the located row and the finder devices (locate.reset).
function M.round_end()
    locate.reset()
    if hotkey_open then close_view(hotkey_view) end
    hotkey_tablet = nil
    finders = {}
    scan_tablets = {}
    scan_tablets_version = scan_tablets_version + 1
    pass_finders = {}
    pass = nil
    stats = nil
    was_open = false
    rows = nil
    rows_skipped = 0
    count_failed = false
    rows_version = rows_version + 1
    last_scan = nil
end

-- Registers the per-frame check. Re-running it (cl_reloadlua) replaces the hook under the same name, removes the
-- previous load's window patch (so its hotkey window is no longer shown), and the first tick of the new load
-- removes the previous load's window content from each tablet's frame.
function M.install()
    active = false
    views = {}
    hotkey_view = nil
    hotkey_open = false
    hotkey_shown = false
    hotkey_tablet = nil
    tablet_checked = nil
    finders = {}
    scan_tablets = {}
    scan_tablets_version = 0
    pass_finders = {}
    devices_finder_on = true
    picked_version = nil
    last_tick = nil
    rows = nil
    rows_skipped = 0
    count_failed = false
    rows_version = 0
    last_scan = nil
    pass = nil
    stats = nil
    report_pending = false
    was_open = false
    texts_cache = nil
    labels_cache = nil
    gene_words_cache = nil
    logged_errors = {}
    -- The Locate buttons reach MiniMap's private members once; a failure is logged once and greys them.
    locate.install(try)
    remove_window_patch()
    -- The crew walk reads GameSession.CrewManager. Registering a type twice is harmless, and the store may not
    -- have loaded; a failure here shows up later as one logged scan error.
    for _, type_name in ipairs({ "Barotrauma.GameSession", "Barotrauma.CrewManager", "Barotrauma.CampaignMode", }) do
        pcall(function() LuaUserData.RegisterType(type_name) end)
    end
    local why_off
    hotkey, why_off = find_hotkey()
    if hotkey == nil then
        SBQ.log(why_off)
    end
    switches = find_switches()
    Hook.Add("think", M.HOOK_NAME, M.tick)
    Hook.Add("roundEnd", M.ROUND_END_HOOK_NAME, function()
        local ok, err = pcall(M.round_end)
        if not ok then log_error_once("roundEnd", err) end
    end)
    active = true
    return true
end

return M
