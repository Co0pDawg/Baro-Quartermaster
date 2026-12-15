-- Quartermaster Tablet window. The tablet item (Items/quartermastertablet.xml) carries an ItemComponent with
-- drawhudwhenequipped and its own GuiFrame (style ItemUI), like the Logbook's Terminal: the game itself shows that
-- frame while the tablet is in a hand slot (CharacterHUD.AddToGUIUpdateList) and gives it the native drag handle. This
-- file fills the frame and keeps it current. The tablet is also an item finder (a MiniMap with a frame of the same size
-- and place): the window has three tabs, Manifest, Item Finder and Sell (sell.lua: the sub's items sold to the
-- outpost's stores, on the Manifest's frame), and shows one frame while it hides the other. The hotkey (mod settings,
-- on by default) opens the same window without holding the tablet, in a frame of the same style, while a tablet is
-- aboard (or without one, as a setting allows); that tablet's finder is the window's. Each row ends with a Locate
-- button that runs the game's Item Finder search for its item type (locate.lua), on the window's own finder first. Each
-- of these has a switch in the mod settings. The window closes with the close button on either frame, or with Escape
-- (on_escape). Client-side only.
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
local sell = dofile(SBQ.Path .. "/Lua/sell.lua")

local M = {}
M.manifest = manifest
M.locate = locate
M.sell = sell

M.TABLET_ID = manifest.TABLET_ID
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
-- The Sell list's work one frame does at most (seconds of M.clock): building rows and lines and bringing their texts
-- up to date stop once it has passed, after one row at least.
M.SELL_FRAME_BUDGET = 0.003
-- The Sell footer's cart text width (a share of the footer): the full width while the Suggest button is hidden, less
-- the button's width while it is shown.
M.SELL_CART_WIDTH = 0.56
M.SELL_SUGGEST_WIDTH = 0.16
M.WINDOW_PATCH_ID = "Quartermaster.tablet.window"
M.HOTKEY_ENABLED_SETTING = "HotkeyEnabled"
M.HOTKEY_SETTING = "Hotkey"
-- The feature switches (Config/Settings.xml), each read while the game runs; one not found counts as on.
M.NEEDS_TABLET_SETTING = "HotkeyNeedsTablet"
M.FINDER_SETTING = "FinderTab"
M.LOCATE_SETTING = "LocateButton"
M.SELL_SETTING = "SellFromWindow"
M.QUICK_SELL_SETTING = "QuickSell"
M.SELL_MERCHANT_SETTING = "SellNeedsMerchant"
M.SUGGEST_SETTING = "SellSuggest"
M.SWITCHES = { M.NEEDS_TABLET_SETTING, M.FINDER_SETTING, M.LOCATE_SETTING, M.SELL_SETTING, M.QUICK_SELL_SETTING,
    M.SELL_MERCHANT_SETTING, M.SUGGEST_SETTING, }
-- The Suggest button's keep levels (sell.SUGGEST_SCALES: Less, Normal, More), a list setting; Normal when not found.
M.SUGGEST_KEEP_SETTING = "SellSuggestKeep"
-- A switch's value when its setting is not found or cannot be read: on, except these (quick selling sells with no
-- question asked, so it is never on unless the player turned it on).
M.SWITCH_DEFAULTS = { [M.QUICK_SELL_SETTING] = false, [M.SELL_MERCHANT_SETTING] = false, }
-- The window's tabs.
M.TAB_MANIFEST = "manifest"
M.TAB_FINDER = "finder"
M.TAB_SELL = "sell"
-- Seconds between checks whether a sale may be made now (sell.status), while a window is open and selling is on.
M.SELL_STATUS_INTERVAL = 0.5
-- The sale messages' colour: a green of the mod's own (the game's GUIStyle.Green is 154,213,163, style.xml:7).
M.SELL_MESSAGE_COLOR = { 117, 211, 86, 255, }
-- Seconds between checks that the hotkey's tablet is still aboard, while its window is open.
M.TABLET_CHECK_INTERVAL = 1.0
-- The no-tablet message's colour: GUIStyle.Red (GUIStyle.cs:273), passed as a Color (GUI.AddMessage, GUI.cs:2647).
M.MESSAGE_COLOR = { 245, 105, 105, 255, }
-- The tab buttons and the close button on the finder's frame, in one row: its share of the frame, top right (the
-- finder's own mode buttons are at its top left, its search bar at its bottom, MiniMap.cs:241-316), and its inset from
-- the corner. The row ends where the Manifest's header does, so its close button is in the Manifest's close button's
-- place: inset by the Manifest root's margins ((1 - 0.92) / 2 and (1 - 0.9) / 2), as high as the header (0.08 of the
-- root, stretched by 1 / 1.03 for the root's two 0.015 gaps, of 0.9 of the frame: 0.07).
M.FINDER_TABS_SIZE = { 0.55, 0.07, }
M.FINDER_TABS_OFFSET = { 0.04, 0.05, }
-- The close button's share of that row, beside three tabs of 0.32 and three gaps of 0.02: the row stretches by
-- 1 / 1.225, so the button is 0.205 / 1.225 * 0.55 = 0.092 of the frame wide, as the Manifest's (0.1 of the header,
-- which is 0.92 of the frame).
M.FINDER_CLOSE_WIDTH = 0.205
M.ESCAPE_PATCH_ID = "Quartermaster.tablet.escape"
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
-- A row's item icon, in the Manifest and on the Sell tab: its share of the row's width and height.
local ROW_ICON_SIZE = { 0.07, 0.9, }
local iter_clr = shared.iter_clr
local make_raw_lstring = shared.make_raw_lstring
local make_rich_string = shared.make_rich_string

-- Module state (reset on install / cl_reloadlua) ----------------------------------------------------

local active = false
local views = {} -- tablet item ID -> view (see build_view)
local hotkey_view = nil -- the hotkey's window, built on its first open
local hotkey_open = false
local hotkey_shown = false -- the window patch added the hotkey window to this frame's GUI update list
local NO_VIEWS = {} -- never changed: shown_views between a tick's start and its open windows, without garbage
local shown_views = NO_VIEWS -- the windows the last tick found open (shown, counted for), for Escape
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
-- { [pid] = row } of rows (the finishing job's grouping, g.by_pid), set with rows; read only while rows is set.
local rows_by_pid = nil
local count_seq = 0 -- bumped at each complete pass (Suggest's snapshot is taken once per complete count)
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
-- The Sell tab: whether a sale may be made now (sell.status: state, ctx) and when that was checked; the read in
-- progress, the last complete one (sell.read_step's result) and when the last read ended (sell_read_at); the cart ({
-- [line key] = qty }), shared by every window; and the allocation of the cart over the stores for that result and cart.
local sell_state, sell_ctx, sell_checked = "off", nil, nil
local sell_read, sell_result, sell_read_at = nil, nil, nil
local sell_version = 0 -- bumped with sell_result
local sell_read_failed = false -- the last read threw (sell_result is then nil): the list says it could not be read
local sell_list_time = 0 -- the last list call's duration (seconds, sell.clock), for the wait before the next read
local slow_list_said = false -- a slow list call was said in the console (once per load)
local cart, cart_version = {}, 0
-- The item types whose lines a click changed since the Sell list last started bringing its texts up to date: theirs
-- first ({ list of pids, [pid] = true }).
local sell_touched = {}
local sell_alloc, sell_alloc_key = nil, nil
local sell_categories = {} -- { [category flag] = item types of sell_result with it }
local sell_where = nil -- the stores the last status check may sell to (step_sell_status)
local sell_box = nil -- the open yes/no box ({ box, cart: the cart it was opened for, close: No's }), one at a time
-- The Suggest button (suggest): the recipe scan in progress (scan, sell.new_recipe_scan), its state ("idle" until the
-- Sell tab is first shown with the SellSuggest switch on, "working", "done", "failed"), its counts once done ({
-- [lower-case pid] = N }), read once per load; key: the keep scale while suggestions are shown (the switch on and the
-- scan done), else false, and version, bumped when it changes (the rows' tooltips are written again).
-- keep: the SellSuggestKeep setting, when found. snap: the copies aboard outside the Sell list ({ seq = count_seq of
-- the Manifest count it was taken for, extra = { [pid] = n } }, suggest.take_snapshot); shown_snap: the one the
-- tooltips were last written for (a new one bumps version too: the tooltips say how many are aboard). The Suggest
-- functions are its fields too.
local suggest = { scan = nil, state = "idle", counts = nil, key = false, version = 0, keep = nil, snap = nil,
    shown_snap = false, }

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
-- at once); one not found, or that cannot be read, has its default (M.SWITCH_DEFAULTS, else on).
local function switch_on(name)
    local default = M.SWITCH_DEFAULTS[name] ~= false
    local setting = switches[name]
    if setting == nil then return default end
    local ok, value = pcall(value_of, setting)
    if not ok then
        log_error_once("reading " .. name, value)
        return default
    end
    if default then return value ~= false end
    return value == true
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
                none = text("quartermaster.locatenodevice", "Needs a powered status monitor on this sub, an item finder "
                    .. "you carry, or a Quartermaster Tablet aboard with its Item Finder tab on."),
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
            tablet_lookup_failed = text("quartermaster.tabletlookupfailed",
                "Could not look for a Quartermaster Tablet. See the console (F3)."),
            -- The Sell tab's button and its tooltips by sell.status's state.
            tab_sell = text("quartermaster.tabsell", "Sell"),
            sell = {
                ok = text("quartermaster.selltab", "Sell items from the sub to this outpost's stores."),
                unavailable = text("quartermaster.sellunavailable",
                    "Selling from the window is not available. See the console (F3)."),
                campaign = text("quartermaster.sellcampaign", "Selling works only in a campaign."),
                outpost = text("quartermaster.selloutpost",
                    "Selling works only while the sub is docked at a friendly outpost with a store."),
                permission = text("quartermaster.sellpermission", "You do not have permission to sell the sub's items."),
                merchant = text("quartermaster.sellmerchant", "Stand next to a merchant to sell."),
            },
            sell_reading = text("quartermaster.sellreading", "Reading what can be sold..."),
            sell_read_failed = text("quartermaster.sellreadfailed", "Could not read what can be sold. See the console (F3)."),
            sell_empty = text("quartermaster.sellempty", "Nothing aboard can be sold here."),
            sell_sellable = text("quartermaster.sellsellable", "[count] sellable"),
            sell_no_price = text("quartermaster.sellnoprice", "No store here buys this."),
            sell_no_cash = text("quartermaster.sellnocash", "No store here can pay for this."),
            sell_left_out = text("quartermaster.sellleftout", "[count] left out: no store can pay"),
            sell_all = text("quartermaster.sellall", "All"),
            sell_none = text("quartermaster.sellnone", "None"),
            sell_clear = text("quartermaster.sellclear", "Clear"),
            sell_confirm = text("quartermaster.sellconfirm", "Sell"),
            sell_one = text("quartermaster.sellone", "Sell 1"),
            sell_everything = text("quartermaster.selleverything", "Sell all"),
            sell_cart = text("quartermaster.sellcart", "Cart: [count] items, [money]"),
            sell_box_header = text("quartermaster.sellboxheader", "Sell from the sub"),
            sell_box_text = text("quartermaster.sellboxtext", "Sell [count] items for [money]?"),
            sell_done = text("quartermaster.selldone", "Sold [count] items for [money]."),
            sell_sent = text("quartermaster.sellsent", "Sale sent: [count] items for [money]. The server confirms it."),
            sell_nothing = text("quartermaster.sellnothing", "Nothing was sold."),
            sell_failed = text("quartermaster.sellfailed", "The sale stopped. See the console (F3)."),
            sell_partial = text("quartermaster.sellpartial",
                "Sold [count] items for [money], then the sale stopped. See the console (F3)."),
            sell_partial_sent = text("quartermaster.sellpartialsent",
                "Sale sent: [count] items for [money], then the sale stopped. See the console (F3)."),
            sell_not_sent = text("quartermaster.sellnotsent",
                "Sold [count] items for [money] here, but the sale could not be sent to the server. See the console (F3)."),
            sell_changed = text("quartermaster.sellchanged", "The cart changed, so nothing was sold. Click Sell again."),
            sell_offer = text("quartermaster.selloffer", "The offer changed, so nothing was sold. Click Sell again."),
            sell_suggest = text("quartermaster.sellsuggest", "Suggest"),
            sell_suggest_tooltip = text("quartermaster.sellsuggesttooltip",
                "Fill the cart with the crafting materials beyond what is worth keeping. Other rows are left as they are; "
                .. "Clear empties the cart. Nothing is sold until you click Sell."),
            sell_suggest_working = text("quartermaster.sellsuggestworking",
                "Working out which materials the recipes use..."),
            sell_suggest_failed = text("quartermaster.sellsuggestfailed",
                "Could not read the recipes. See the console (F3)."),
            sell_suggest_tip = text("quartermaster.sellsuggesttip", "Used in [count] recipes; suggested keep [keep]."),
            sell_suggest_tip_one = text("quartermaster.sellsuggesttipone", "Used in 1 recipe; suggested keep [keep]."),
            sell_suggest_tip_aboard = text("quartermaster.sellsuggesttipaboard", "[count] aboard."),
            yes = text("Yes", "Yes"),
            no = text("No", "No"),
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
local controlled_character = shared.controlled_character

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
-- which include the crew's. nil when there is none; nil and true when the lookup threw (logged once).
local function find_hotkey_tablet(ctl)
    if ctl == nil then return nil end
    local ok, found = pcall(function()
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
    if ok then return found end
    log_error_once("hotkey tablet", found)
    return nil, true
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

-- Ends the pass and returns it: a finished pass whose manifest differs from the shown one (or skipped a different
-- number of items) replaces it; a failed one keeps the last complete manifest, or marks the count failed when
-- there is none. A finished pass also hands its finder devices to locate, and keeps the tablets among them for the
-- hotkey's window (scan_tablets). The next pass starts REFRESH_INTERVAL later either way.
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
    count_seq = count_seq + 1
    local job = done.finish
    if rows == nil or job.changed or done.skipped ~= rows_skipped then
        rows = job.rows
        rows_by_pid = job.g.by_pid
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
-- The window's three tabs: Manifest (the view's frame), Item Finder (its tablet's finder frame, view.finder) and Sell
-- (the view's frame, its Sell panel in place of the list). The frame of the tab not shown is hidden; a held tablet's
-- game draws both components (Item.cs:3215-3320) and a hidden frame is left out of the GUI update list
-- (GUIComponent.AddToGUIUpdateList, GUIComponent.cs:589-601). Each frame carries the same three tab buttons.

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

-- Highlights the shown tab's button on both frames and greys the Item Finder's when it cannot be shown, with why. The
-- Sell button is greyed the same way (view.sell_state, sell.status's), and with the SellFromWindow switch off it is
-- hidden and left out of its row (GUILayoutGroup skips only children with IgnoreLayoutGroups, GUILayoutGroup.cs:131,
-- 202), the row laid out again when that changes.
local function update_tab_buttons(view)
    local texts = get_texts()
    local sets = { view.tab_buttons, }
    if view.finder ~= nil and view.finder.buttons ~= nil then sets[2] = view.finder.buttons end
    local sell_shown = view.sell_state ~= nil and view.sell_state ~= "off"
    for _, set in ipairs(sets) do
        set.manifest.Selected = view.tab == M.TAB_MANIFEST
        set.finder.Selected = view.tab == M.TAB_FINDER
        set.finder.Enabled = view.finder_state == "ok"
        set.finder.ToolTip = make_rich_string(texts.finder[view.finder_state] or texts.finder.none, false)
        set.sell.Selected = view.tab == M.TAB_SELL
        set.sell.Enabled = view.sell_state == "ok"
        set.sell.ToolTip = make_rich_string(texts.sell[view.sell_state] or texts.sell.unavailable, false)
        if set.sell_shown ~= sell_shown then
            set.sell_shown = sell_shown
            set.sell.Visible = sell_shown
            set.sell.IgnoreLayoutGroups = not sell_shown
            pcall(function() set.sell.Parent.Recalculate() end)
        end
    end
end

-- The Sell tab's panel shown in place of the manifest's list (on), or the list again (off), in the same body row, so
-- the search box and the category buttons serve both.
local function show_sell_panel(view, on)
    local sv = view.sell
    if sv == nil then return end
    view.list.Visible = not on
    view.list.IgnoreLayoutGroups = on
    sv.panel.Visible = on
    sv.panel.IgnoreLayoutGroups = not on
    view.body.Recalculate()
end

local build_sell_panel
local update_category_buttons

-- Shows a tab: the Item Finder's only when the view's finder can be shown (finder_state "ok"), the Sell tab only when
-- a sale may be made (sell_state "ok"), else the Manifest.
local function show_tab(view, tab)
    local f = view.finder
    if tab == M.TAB_FINDER and (f == nil or view.finder_state ~= "ok") then tab = M.TAB_MANIFEST end
    if tab == M.TAB_SELL and view.sell_state ~= "ok" then tab = M.TAB_MANIFEST end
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
    if tab == M.TAB_SELL and view.sell == nil then build_sell_panel(view) end
    if (tab == M.TAB_SELL) ~= (was == M.TAB_SELL) then
        show_sell_panel(view, tab == M.TAB_SELL)
        update_category_buttons(view)
    end
    update_tab_buttons(view)
end

-- A tab button clicked on either frame.
local function pick_tab(view, tab)
    if view == nil or tab == view.tab then return end
    show_tab(view, tab)
end

-- The three tab buttons (style GUITabButton) in a horizontal layout group; on_pick(tab) handles a click.
local function add_tab_buttons(parent_rt, width, on_pick)
    local texts = get_texts()
    local buttons = {}
    for _, spec in ipairs({ { M.TAB_MANIFEST, "manifest", texts.tab_manifest, }, { M.TAB_FINDER, "finder", texts.tab_finder, },
        { M.TAB_SELL, "sell", texts.tab_sell, }, }) do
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

local close_view

-- The tab buttons on the finder's frame, top right, then the Manifest's close button (build_view): the same style, in
-- the same place (M.FINDER_TABS_OFFSET), closing the window that shows this finder (f.view). The finder's own
-- CreateGUI clears its frame's children (MiniMap.cs:223-225), again whenever the frame's size changes
-- (MiniMap.cs:731-733), and a cleared child's Parent is null (RectTransform.ClearChildren, RectTransform.cs:807-813):
-- the kept group, the close button in it, is then put back, one read a frame.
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
    f.buttons = add_tab_buttons(group.RectTransform, 0.32, function(tab) pick_tab(f.view, tab) end)
    local close_button = GUI.Button(GUI.RectTransform(Vector2(M.FINDER_CLOSE_WIDTH, 1.0), group.RectTransform),
        make_raw_lstring(""), GUI.Alignment.Center, "GUICancelButton")
    close_button.UserData = "qm_close"
    close_button.OnClicked = function()
        try("close.OnClicked", function()
            if f.view ~= nil then close_view(f.view) end
        end)
        return true
    end
    f.buttons.close = close_button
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

close_view = function(view)
    pcall(function() view.search.Deselect() end)
    if view.tab == M.TAB_FINDER or view.tab == M.TAB_SELL then show_tab(view, M.TAB_MANIFEST) end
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
-- On the Sell tab the same for the item types that can be sold.
update_category_buttons = function(view)
    local on_sell = view.tab == M.TAB_SELL
    for _, cb in ipairs(view.category_buttons) do
        local selected = cb.flag == view.category
        cb.button.Selected = selected
        if cb.flag ~= nil then
            local listed
            if on_sell then
                listed = sell_result ~= nil and (sell_categories[cb.flag] or 0) > 0
            else
                listed = rows ~= nil and (row_categories[cb.flag] or 0) > 0
            end
            cb.button.Enabled = selected or listed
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
        if view.sell ~= nil then view.sell.list.BarScroll = 0 end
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

-- A list keeps its scroll bar's space whether the bar shows or not (GUIListBox.UpdateDimensions, GUIListBox.cs:531). Its
-- rows are sized in pixels to its content, which the game otherwise widens when the bar hides (the rows fit) and
-- narrows when it shows: a list shown as its rows come (append_layout) would be built again from nothing each time
-- its bar came or went, without end.
local function keep_bar_space(list)
    list.KeepSpaceForScrollBar = true
end

-- view: { item (nil for the hotkey's window), frame, root, list, search, close_button, tab_buttons = { manifest,
-- finder, sell }, tab (M.TAB_MANIFEST, M.TAB_FINDER or M.TAB_SELL), finder (the finder of its tablet, get_finder),
-- finder_state (finder_state's), sell (the Sell panel, build_sell_panel: its list, footer, buttons and redraw state),
-- sell_state (sell.status's state as the tab button shows it), locate_on (the rows were built with Locate buttons),
-- query, expanded = { [pid] }, category (the selected category's flag, nil for All), category_column, category_buttons
-- = { { flag, button } }, column_width, column_height (the column's size the buttons were sized for), closed,
-- is_hotkey, entries = { [pid] = cached row }, placeholders = { [tag] = block }, note (the partial-count note's block),
-- layout (what the list holds, in order), layout_full (the layout came from a finished walk and shows rows), width,
-- walk (the redraw in progress), dirty (a redraw is left to finish), rendered_version, rendered_query, rendered_state,
-- rendered_category, rendered_locate (locate.version) (what the redraw in progress, or the last one, was for) }.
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
        sell = nil,
        sell_state = nil,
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
        GUI.RectTransform(Vector2(0.36, 1.0), header.RectTransform),
        make_rich_string(texts.title, false),
        nil,
        GUI.Style.SubHeadingFont or GUI.Style.Font,
        GUI.Alignment.CenterLeft
    )
    title.CanBeFocused = false
    -- The three tab buttons, between the title and the close button (the finder's frame has the same three).
    view.tab_buttons = add_tab_buttons(header.RectTransform, 0.18, function(tab) pick_tab(view, tab) end)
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
    view.body = body
    local column = GUI.LayoutGroup(GUI.RectTransform(Vector2(M.CATEGORY_COLUMN_WIDTH, 1.0), body.RectTransform), false,
        GUI.Anchor.TopCenter)
    column.AbsoluteSpacing = M.CATEGORY_SPACING
    column.UserData = "qm_categories"
    view.category_column = column

    local list = GUI.ListBox(GUI.RectTransform(Vector2(1.0 - M.CATEGORY_COLUMN_WIDTH, 1.0), body.RectTransform))
    list.UserData = "qm_list"
    keep_bar_space(list)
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
-- The separator in the split texts ("·", manifest.HEADER_SEPARATOR), dropped with spaces before a "...". It is two
-- bytes under reference Lua, whose strings are UTF-8 bytes, and one character under MoonSharp, whose are UTF-16.
local SEPARATOR = (manifest.HEADER_SEPARATOR:gsub("%s", ""))
local BYTE_STRINGS = #SEPARATOR > 1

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
-- close, about twice log2 of the length at worst. Trailing spaces and separators are dropped before the "..."; under
-- reference Lua the cut also never splits a character's bytes. A block with no width or font yet shows the whole
-- text.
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
    if BYTE_STRINGS then
        -- Back to the first byte of a character cut part way (UTF-8 continuation bytes are 128 to 191).
        while lo > 0 and (value:byte(lo + 1) or 0) >= 128 and value:byte(lo + 1) < 192 do lo = lo - 1 end
    end
    local kept, before = value:sub(1, lo), nil
    while kept ~= before do
        before = kept
        kept = kept:gsub("%s+$", "")
        if kept:sub(-#SEPARATOR) == SEPARATOR then kept = kept:sub(1, -#SEPARATOR - 1) end
    end
    return kept .. ELLIPSIS, true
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
            local image = GUI.Image(GUI.RectTransform(Vector2(ROW_ICON_SIZE[1], ROW_ICON_SIZE[2]), layout.RectTransform),
                row.icon, true)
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

-- Sell tab --------------------------------------------------------------------------------------------
-- The Manifest's frame with its search box and category buttons, the list replaced by the Sell panel: one row per
-- item type the game would sell from the sub (sell.read_step's groups), under it one line per variant (the store's
-- own sell lines' split), each with how many are sellable, the price each, the store that would buy, a quantity picker
-- (less, more, all, none) and the line's total; a footer with the cart's total, Suggest, Clear and Confirm. With QuickSell on
-- each line also gets Sell 1 and Sell all. The list is built and brought up to date as the Manifest's is: rows built
-- once and kept, at most ROWS_PER_FRAME built and WALK_PER_FRAME item types walked a frame and SELL_FRAME_BUDGET of
-- work done, only changed texts written; a cart change only brings texts up to date, the item types clicked first.

local function format_money(amount)
    local ok, value = pcall(function() return shared.localized_value(TextManager.FormatCurrency(amount)) end)
    if ok and type(value) == "string" and value ~= "" then return value end
    return tostring(amount) .. " mk"
end

-- template with [count] and [money] filled in.
local function fill(template, count, money)
    local s = template:gsub("%[count%]", tostring(count))
    if money ~= nil then s = s:gsub("%[money%]", (money:gsub("%%", "%%%%"))) end
    return s
end

-- An item type's name, icon and categories for the Sell list (sell.new_read's describe). The icon is a Manifest row's
-- (manifest.lua's prefab_display): the inventory icon, else the sprite; nil when it cannot be read, and the row then
-- shows none.
local function sell_describe(item, pid)
    local prefab = item.Prefab
    local name = shared.localized_value(prefab.Name)
    if name == "" then name = pid end
    local ok, categories = pcall(manifest.category_set, prefab.Category)
    local ok_icon, icon = pcall(function() return prefab.InventoryIcon or prefab.Sprite end)
    return { name = name, icon = ok_icon and icon or nil, categories = ok and categories or {}, }
end

-- A line's label: its gene variant's, else the quality's short name.
local function variant_label(line)
    if line.label ~= nil then return line.label end
    local v = line.variant
    if type(v) ~= "number" then return tostring(v) end
    local names = get_quality_names()
    return names[v] or (v > 3 and names[3]) or ("Q" .. tostring(v))
end

-- The cart spread over the stores (sell.allocate) for the shown read and the cart, computed again only when either
-- changed.
local function current_alloc()
    if sell_result == nil then return nil end
    if sell_alloc_key == nil or sell_alloc_key[1] ~= sell_version or sell_alloc_key[2] ~= cart_version then
        local counts = {}
        for pid, group in pairs(sell_result.by_pid) do counts[pid] = group.count_by_variant end
        sell_alloc = sell.allocate(sell.clamp_lines(sell_result.order, cart, counts), sell.alloc_stores(sell_result))
        sell_alloc_key = { sell_version, cart_version, }
    end
    return sell_alloc
end

-- An item type a click changed: its row and lines are brought up to date first.
local function touch(pid)
    if pid ~= nil and not sell_touched[pid] then
        sell_touched[pid] = true
        sell_touched[#sell_touched + 1] = pid
    end
end

-- The best price for an item type among the stores that can pay for a copy, and that store's name; priced: some store
-- here buys it at all.
local function best_store(pid)
    local best_price, best_name, priced = nil, nil, false
    local prices = sell_result.prices[pid] or {}
    for _, s in ipairs(sell_result.stores) do
        local price = prices[s.id]
        if price ~= nil then
            priced = true
            if s.balance >= price and (best_price == nil or price > best_price) then best_price, best_name = price, s.name end
        end
    end
    return best_price, best_name, priced
end

local function store_name(id)
    for _, s in ipairs(sell_result.stores) do
        if s.id == id then return s.name end
    end
    return id
end

-- Sets a line's quantity in the cart, kept within 0 and the copies the last read found.
local function set_cart(key, qty)
    local line = sell_result ~= nil and sell_result.lines[key] or nil
    if line == nil then return end
    qty = math.max(0, math.min(line.count, qty))
    if qty == 0 then qty = nil end
    if cart[key] ~= qty then
        cart[key] = qty
        cart_version = cart_version + 1
        touch(line.pid)
    end
end

-- An item type's quantity in the cart: the sum of its lines.
local function row_qty(group)
    local n = 0
    for _, line in ipairs(group.variants) do n = n + (cart[line.key] or 0) end
    return n
end

-- Sets an item type's quantity as a whole (its row's picker), kept within 0 and the copies the last read found: its
-- lines filled in the store's default sale order, lowest variants first, and emptied the reverse way, keeping what
-- the lines already hold where it fits (core.reconcile_choice, the store screen's own rule for a crate quantity).
local function set_row(pid, qty)
    local group = sell_result ~= nil and sell_result.by_pid[pid] or nil
    if group == nil then return end
    local prev = {}
    for _, line in ipairs(group.variants) do prev[line.variant] = cart[line.key] end
    local choice = core.reconcile_choice(group.count_by_variant, prev, math.max(0, math.min(group.total, qty))) or {}
    local changed = false
    for _, line in ipairs(group.variants) do
        local q = choice[line.variant]
        if q ~= nil and q <= 0 then q = nil end
        if cart[line.key] ~= q then
            cart[line.key] = q
            changed = true
        end
    end
    if changed then
        cart_version = cart_version + 1
        touch(pid)
    end
end

-- A new read's lines may hold fewer copies: the cart is cut to them, and lines gone are dropped.
local function clamp_cart()
    local changed = false
    for key, qty in pairs(cart) do
        local line = sell_result.lines[key]
        local max = line ~= nil and line.count or 0
        if qty > max then
            cart[key] = max > 0 and max or nil
            changed = true
        end
    end
    if changed then cart_version = cart_version + 1 end
end

-- The keep setting's scale (a name in sell.SUGGEST_SCALES), Normal when the setting is missing, unreadable or another
-- (each said once in the console).
function suggest.scale()
    if suggest.keep == nil then return "Normal" end
    local ok, value = pcall(value_of, suggest.keep)
    if not ok then
        log_error_once("reading " .. M.SUGGEST_KEEP_SETTING, value)
        return "Normal"
    end
    if sell.SUGGEST_SCALES[value] == nil then
        log_error_once("reading " .. M.SUGGEST_KEEP_SETTING, "the value " .. tostring(value)
            .. " is not Less, Normal or More; Suggest keeps the Normal levels")
        return "Normal"
    end
    return value
end

-- The snapshot for the window's latest complete Manifest count, once a Sell read has finished after it; else nil
-- (no count yet in this open of the window, or no read finished since the count).
function suggest.ready()
    local snap = suggest.snap
    if rows == nil or snap == nil or snap.seq ~= count_seq then return nil end
    return snap
end

-- Takes the snapshot from a Sell read that finished (result, sell.read_step's) when the latest complete Manifest count
-- has none yet: per item type of the read, the copies the store would not sell, max(0, Manifest total - Sell list
-- total). One loop over the read's groups, once per complete count.
function suggest.take_snapshot(result)
    if rows == nil or (suggest.snap ~= nil and suggest.snap.seq == count_seq) then return end
    local extra = {}
    for _, group in ipairs(result.groups) do
        local row = rows_by_pid[group.pid]
        extra[group.pid] = math.max(0, (row ~= nil and row.total or 0) - group.total)
    end
    suggest.snap = { seq = count_seq, extra = extra, }
end

-- The copies of an item type aboard, for Suggest: its copies on the Sell list shown now (sellable) plus those the
-- store would not sell, as the latest complete Manifest count found them (the sub, docked same-team craft and the
-- crew; the snapshot's; a type the snapshot's read did not list had none sellable then, so all its counted copies).
-- So a sale, or copies taken out of a cabinet, lower it with the next read; only the copies outside the Sell list wait
-- for the next count. nil while there is no snapshot (suggest.ready). One lookup: nothing is counted here.
function suggest.aboard(pid, sellable)
    local snap = suggest.ready()
    if snap == nil then return nil end
    local extra = snap.extra[pid]
    if extra == nil then
        local row = rows_by_pid[pid]
        extra = row ~= nil and row.total or 0
    end
    return extra + sellable
end

-- Suggest: each item type Suggest has a keep level for (a Material type some recipe uses) gets its suggestion for the
-- shown read (sell.suggest_choice, at the keep setting's scale: its copies aboard beyond the level, capped at the
-- sellable ones; none when it has none beyond); every other line of the cart stays as the player set it, in a row
-- shown or filtered out. Only the item types whose lines changed are touched; their rows are brought up to date first
-- and the rest over the next frames, as for a picker click. Does nothing while there is no snapshot (suggest.ready;
-- the button is greyed then). Sells nothing.
function suggest.fill_cart()
    if sell_result == nil or suggest.counts == nil or suggest.ready() == nil then return end
    local scale = suggest.scale()
    local changed = false
    for _, group in ipairs(sell_result.groups) do
        local keep = sell.keep_level(suggest.counts[string.lower(group.pid)], scale)
        if keep ~= nil then
            local choice = sell.suggest_choice(group.count_by_variant, group.total, keep,
                suggest.aboard(group.pid, group.total))
            for _, line in ipairs(group.variants) do
                local qty = choice[line.variant]
                if qty ~= nil and qty <= 0 then qty = nil end
                if cart[line.key] ~= qty then
                    cart[line.key] = qty
                    changed = true
                    touch(group.pid)
                end
            end
        end
    end
    if changed then cart_version = cart_version + 1 end
end

-- A row name's tooltip while suggestions are shown: how many recipes use the type, the copies Suggest keeps, and how
-- many are aboard (suggest.aboard, with its sellable copies) when there is a snapshot; nil for a type it never
-- suggests.
function suggest.tip(pid, texts, sellable)
    if not suggest.key or suggest.counts == nil then return nil end
    local n = suggest.counts[string.lower(pid)]
    local keep = sell.keep_level(n, suggest.key)
    if keep == nil then return nil end
    local template = n == 1 and texts.sell_suggest_tip_one or texts.sell_suggest_tip
    local tip = fill(template, n):gsub("%[keep%]", tostring(keep))
    local aboard = suggest.aboard(pid, sellable)
    if aboard ~= nil then tip = tip .. " " .. fill(texts.sell_suggest_tip_aboard, aboard) end
    return tip
end

-- The row name's tooltip: the whole name when set_fit cut it, and the suggestion's tip (tip, or nil) under it. Written
-- only when either changed.
function suggest.set_name_tip(entry, name, tip)
    local cut = entry.name_text_cut == true
    local key = tip ~= nil and (tostring(cut) .. "\1" .. name .. "\1" .. tip) or nil
    if entry.name_tip == key then return end
    if tip ~= nil then
        entry.name.ToolTip = make_rich_string(cut and (name .. "\n" .. tip) or tip, false)
        entry.name.CanBeFocused = true
    else
        -- Back to set_fit's own: the whole name when cut, else none.
        entry.name.ToolTip = make_rich_string(cut and name or "", false)
        entry.name.CanBeFocused = cut
    end
    entry.name_tip = key
end

-- Whether an item type has the Material category (manifest.category_set; one that cannot be read has not).
for _, c in ipairs(manifest.CATEGORIES) do
    if c.name == "Material" then suggest.material_flag = c.flag end
end

function suggest.is_material(prefab)
    local ok, set = pcall(manifest.category_set, prefab.Category)
    return ok and set[suggest.material_flag] == true
end

-- One frame of the recipe scan (sell.recipe_scan_step, sell.SCAN_BUDGET of sell.clock), started on the first call.
-- One that throws is logged once and leaves Suggest off for this load.
function suggest.step()
    if suggest.state == "done" or suggest.state == "failed" then return end
    local ok, done = pcall(function()
        if suggest.scan == nil then
            suggest.scan = sell.new_recipe_scan(suggest.is_material)
            suggest.state = "working"
        end
        return sell.recipe_scan_step(suggest.scan, sell.clock() + sell.SCAN_BUDGET)
    end)
    if not ok then
        log_error_once("Sell.suggest", done)
        suggest.scan, suggest.state = nil, "failed"
        return
    end
    if done then
        -- A scan in which no Material type has a recipe found nothing to suggest: failed, not done.
        local any = false
        for _, n in pairs(suggest.scan.counts) do
            if n >= 1 then
                any = true
                break
            end
        end
        if not any then
            log_error_once("Sell.suggest", "the recipes gave no counts (no Material type is used in a recipe)")
            suggest.scan, suggest.state = nil, "failed"
            return
        end
        suggest.counts = suggest.scan.counts
        suggest.scan, suggest.state = nil, "done"
    end
end

local function say(message)
    local c = M.SELL_MESSAGE_COLOR
    pcall(function() GUI.AddMessage(message, Color(c[1], c[2], c[3], c[4])) end)
end

-- Why nothing can be sold while no read is shown (sell_result nil: the sub undocked, the merchant left, the stores
-- changed, a read failed or one is under way): the status's own text when it is not "ok", else the could-not-read
-- text when the last read failed, else the reading text the list shows. A status check that throws is logged once and
-- says selling is not available.
local function say_why_unsold(texts)
    local ok, state = pcall(sell.status, switch_on(M.SELL_MERCHANT_SETTING))
    if not ok then
        log_error_once("Sell.status", state)
        say(texts.sell.unavailable)
    elseif state ~= "ok" then
        say(texts.sell[state] or texts.sell.unavailable)
    elseif sell_read_failed then
        say(texts.sell_read_failed)
    else
        -- Nothing failed: the list is being read again (as the list itself says).
        say(texts.sell_reading)
    end
end

-- Sells sale_cart (sell.sell) and says what was sold; empties: what sold leaves the cart (a sale from Confirm).
-- Nothing at all with the SellFromWindow switch off (read now). quote (Confirm's: { count, total } the box named):
-- handed to sell.sell, which sells nothing when the stores as they are at Yes no longer cover every copy quoted or
-- pay less; the tablet then says the offer changed. A sale no longer allowed
-- (sell.status not "ok": the merchant walked away from, the sub no longer docked at the outpost) sells nothing,
-- keeps the cart and says why; the tab shows it at once. So does a sale with no read shown (say_why_unsold). A sale
-- that sells nothing keeps the cart. The list is read again at once. An error is logged once and turns selling off for
-- this load (nothing more is sold); a sale that stopped part way says what sold before the stop (and when the server
-- was not told of it), and those lines leave the cart.
local function do_sell(sale_cart, empties, quote)
    if not switch_on(M.SELL_SETTING) then return end
    local texts = get_texts()
    if sell_result == nil then
        say_why_unsold(texts)
        return
    end
    local ok, summary = pcall(sell.sell, sell_result.order, sale_cart, switch_on(M.SELL_MERCHANT_SETTING), quote)
    sell_read, sell_read_at, sell_checked = nil, nil, nil
    if not ok then
        log_error_once("Sell", summary)
        sell.disable()
        say(texts.sell_failed)
        return
    end
    if summary.state == "offer" then
        say(texts.sell_offer)
        return
    end
    if summary.state ~= "ok" then
        say(texts.sell[summary.state] or texts.sell.unavailable)
        return
    end
    -- What sold leaves the cart (a line the box's quote left out, or copies not sold, stay).
    local function take_sold()
        if not empties then return end
        for key, n in pairs(summary.sold) do
            local left = (cart[key] or 0) - n
            cart[key] = left > 0 and left or nil
        end
        cart_version = cart_version + 1
    end
    if summary.error ~= nil then
        log_error_once("Sell", summary.error)
        sell.disable()
        if summary.count <= 0 then
            say(texts.sell_failed)
            return
        end
        take_sold()
        local template = summary.send_failed and texts.sell_not_sent
            or summary.multiplayer and texts.sell_partial_sent or texts.sell_partial
        say(fill(template, summary.count, format_money(summary.money)))
        return
    end
    if summary.count <= 0 then
        say(texts.sell_nothing)
        return
    end
    take_sold()
    if not empties then cart_version = cart_version + 1 end
    -- In multiplayer the server pays once it accepts the sale.
    local template = summary.multiplayer and texts.sell_sent or texts.sell_done
    say(fill(template, summary.count, format_money(summary.money)))
end

-- A GUIMessageBox's button i (1-based): Buttons reaches Lua as a table, or as a 0-based list once its type is
-- registered.
local function box_button(box, i)
    local buttons = box.Buttons
    if type(buttons) == "table" then return buttons[i] end
    return buttons[i - 1]
end

-- Whether two carts hold the same lines and quantities.
local function same_cart(a, b)
    for key, qty in pairs(a) do
        if b[key] ~= qty then return false end
    end
    for key in pairs(b) do
        if a[key] == nil then return false end
    end
    return true
end

-- Whether the yes/no box is provably still open: not Closed (GUIMessageBox.cs:89) and still in the game's list of
-- boxes (GUIMessageBox.MessageBoxes, :23, reached as GUI.MessageBox.MessageBoxes through LuaCs's GUI.MessageBox
-- static, DefaultLib/LibClient.lua:57). GUIMessageBox.CloseAll only clears that list and leaves Closed false
-- (:734-736), so a box it closed is not open; one that cannot be read is not provably open either. Returns whether
-- it is open, and whether that could be read.
local function box_open(box)
    local ok, open = pcall(function()
        if box.Closed == true then return false end
        for b in iter_clr(GUI.MessageBox.MessageBoxes) do
            if b == box then return true end
        end
        return false
    end)
    return ok and open == true, ok
end

-- Confirm: the game's yes/no box (as the store's Sell, Store.cs:2580-2592), naming the count and the total, one open
-- at a time. Yes sells what the box quoted: of each line, the copies the stores could pay for when it opened (a line
-- or part left out is not sold and stays in the cart), only if the stores at Yes offer no less (sell.sell); a cart
-- changed since only closes the box and says so.
local function confirm_sale()
    if sell_box ~= nil then
        local open, readable = box_open(sell_box.box)
        if open then return end
        -- Not provably open: closed (Close removes it from the list, GUIMessageBox.cs:710-724) before a new one opens,
        -- so there are never two. One that could not be read and will not close may still be on screen: no second
        -- box then (said once in the console).
        local stale = sell_box.box
        local closed = pcall(function() stale.Close() end)
        if not closed and not readable then
            log_error_once("sell.Confirm", "the open yes/no box could not be read or closed; no second box is opened")
            return
        end
    end
    sell_box = nil
    local alloc = current_alloc()
    if alloc == nil or alloc.count <= 0 then return end
    local texts = get_texts()
    local sale_cart, confirmed = {}, {}
    for key, qty in pairs(cart) do sale_cart[key] = qty end
    for key, line in pairs(alloc.lines) do
        if line.qty > 0 then confirmed[key] = line.qty end
    end
    local quote = { count = alloc.count, total = alloc.total, }
    local box = GUI.MessageBox(make_rich_string(texts.sell_box_header, false),
        make_rich_string(fill(texts.sell_box_text, alloc.count, format_money(alloc.total)), false),
        { make_raw_lstring(texts.yes), make_raw_lstring(texts.no), })
    local pending = { box = box, cart = sale_cart, }
    sell_box = pending
    local function close()
        if sell_box == pending then sell_box = nil end
        pcall(function() box.Close() end)
    end
    -- No's, for Escape too (on_escape).
    pending.close = close
    box_button(box, 1).OnClicked = function()
        close()
        try("sell.Yes", function()
            if same_cart(sale_cart, cart) then
                do_sell(confirmed, true, quote)
            else
                say(texts.sell_changed)
            end
        end)
        return true
    end
    box_button(box, 2).OnClicked = function()
        close()
        return true
    end
end

local function quick_sell(key, qty)
    if sell_result == nil then
        do_sell({}, false)
        return
    end
    local line = sell_result.lines[key]
    if line == nil then return end
    do_sell({ [key] = qty or line.count, }, false)
end

local function set_enabled(entry, field, button, value)
    if entry[field] == value then return end
    button.Enabled = value
    entry[field] = value
end

-- The Sell panel, built the first time a view shows the Sell tab: in the body row beside the category buttons, hidden
-- and left out of the row until shown (show_sell_panel).
build_sell_panel = function(view)
    local texts = get_texts()
    local panel = GUI.LayoutGroup(GUI.RectTransform(Vector2(1.0 - M.CATEGORY_COLUMN_WIDTH, 1.0), view.body.RectTransform),
        false)
    panel.UserData = "qm_sell_panel"
    panel.RelativeSpacing = 0.01
    panel.Stretch = true
    panel.Visible = false
    panel.IgnoreLayoutGroups = true
    local list = GUI.ListBox(GUI.RectTransform(Vector2(1.0, 0.9), panel.RectTransform))
    list.UserData = "qm_sell_list"
    keep_bar_space(list)
    local footer = GUI.LayoutGroup(GUI.RectTransform(Vector2(1.0, 0.08), panel.RectTransform), true, GUI.Anchor.CenterLeft)
    footer.Stretch = true
    footer.RelativeSpacing = 0.02
    footer.UserData = "qm_sell_footer"
    local cart_block = GUI.TextBlock(GUI.RectTransform(Vector2(M.SELL_CART_WIDTH, 1.0), footer.RectTransform),
        make_rich_string("", false),
        nil, GUI.Style.Font, GUI.Alignment.CenterLeft)
    cart_block.CanBeFocused = false
    cart_block.UserData = "qm_sell_cart"
    -- Beside Clear; shown only with the SellSuggest switch on (sell_render).
    local suggest_button = GUI.Button(GUI.RectTransform(Vector2(M.SELL_SUGGEST_WIDTH, 1.0), footer.RectTransform),
        make_raw_lstring(texts.sell_suggest), GUI.Alignment.Center, "GUIButtonSmall")
    suggest_button.UserData = "qm_sell_suggest"
    suggest_button.Visible = false
    suggest_button.IgnoreLayoutGroups = true
    suggest_button.Enabled = false
    suggest_button.OnClicked = function()
        try("sell.Suggest", suggest.fill_cart)
        return true
    end
    local clear = GUI.Button(GUI.RectTransform(Vector2(0.2, 1.0), footer.RectTransform), make_raw_lstring(texts.sell_clear),
        GUI.Alignment.Center, "GUIButtonSmall")
    clear.UserData = "qm_sell_clear"
    clear.OnClicked = function()
        try("sell.Clear", function()
            if next(cart) ~= nil then
                cart = {}
                cart_version = cart_version + 1
            end
        end)
        return true
    end
    local confirm = GUI.Button(GUI.RectTransform(Vector2(0.2, 1.0), footer.RectTransform),
        make_raw_lstring(texts.sell_confirm), GUI.Alignment.Center, "GUIButtonSmall")
    confirm.UserData = "qm_sell_confirm"
    confirm.OnClicked = function()
        try("sell.Confirm", confirm_sale)
        return true
    end
    footer.Recalculate()
    panel.Recalculate()
    view.sell = { panel = panel, list = list, footer = footer, cart_block = cart_block, suggest = suggest_button, clear = clear,
        confirm = confirm, entries = {},
        placeholders = {}, layout = nil, layout_full = false, width = nil, quick = nil, walk = nil, refresh = nil,
        need_walk = false, dirty = false, }
end

local function sell_block(layout, width, user_data, align, font)
    local block = GUI.TextBlock(GUI.RectTransform(Vector2(width, 1.0), layout.RectTransform), make_rich_string("", false),
        nil, font or GUI.Style.SmallFont or GUI.Style.Font, align or GUI.Alignment.CenterLeft)
    block.CanBeFocused = false
    block.UserData = user_data
    return block
end

local function sell_button(layout, width, label, user_data, on_click)
    local button = GUI.Button(GUI.RectTransform(Vector2(width, 0.9), layout.RectTransform), make_raw_lstring(label),
        GUI.Alignment.Center, "GUIButtonSmall")
    button.UserData = user_data
    button.OnClicked = function()
        try(user_data, on_click)
        return true
    end
    return button
end

-- The item's icon at the start of its Sell row, the size of a Manifest row's (ROW_ICON_SIZE, scaled to fit). Returns
-- false, leaving nothing in the row, when there is no icon or it cannot be shown.
local function add_sell_icon(layout, sprite)
    if sprite == nil then return false end
    local rt = nil
    local ok = pcall(function()
        rt = GUI.RectTransform(Vector2(ROW_ICON_SIZE[1], ROW_ICON_SIZE[2]), layout.RectTransform)
        local image = GUI.Image(rt, sprite, true)
        image.CanBeFocused = false
        image.UserData = "qm_sell_icon"
    end)
    if not ok and rt ~= nil then pcall(function() rt.Parent = nil end) end
    return ok
end

-- An item type's row: its icon, its name, how many are sellable, and its own picker (less, more, all, none) for the
-- item type as a whole (set_row), its quantity the sum of its lines, and the total of its lines. Not a button: its
-- buttons sit in it, as on a line, lined up with the lines' columns. The icon's width comes out of the name's, so the
-- row's widths still add up to its lines' (0.93, or 1.0 with the quick buttons) and the columns still line up; a row
-- with no icon keeps that width empty.
local function add_sell_head(sv, pid, icon, texts)
    local layout = GUI.LayoutGroup(GUI.RectTransform(Point(sv.width, row_height()), sv.list.Content.RectTransform), true,
        GUI.Anchor.CenterLeft)
    layout.RectTransform.Parent = nil
    layout.Stretch = true
    layout.CanBeFocused = false
    layout.UserData = "qm_sell_head:" .. pid
    local entry = { comp = layout, }
    if not add_sell_icon(layout, icon) then sell_block(layout, ROW_ICON_SIZE[1], "qm_sell_no_icon") end
    entry.name = sell_block(layout, (sv.quick and 0.31 or 0.38) - ROW_ICON_SIZE[1], "qm_sell_name", GUI.Alignment.CenterLeft,
        GUI.Style.Font)
    entry.count = sell_block(layout, 0.16, "qm_sell_count", GUI.Alignment.CenterRight)
    local function row_now()
        local group = sell_result ~= nil and sell_result.by_pid[pid] or nil
        return group ~= nil and row_qty(group) or 0, group
    end
    entry.less = sell_button(layout, 0.05, "-", "qm_sell_row_less", function() set_row(pid, row_now() - 1) end)
    entry.qty = sell_block(layout, 0.05, "qm_sell_row_qty", GUI.Alignment.Center)
    entry.more = sell_button(layout, 0.05, "+", "qm_sell_row_more", function() set_row(pid, row_now() + 1) end)
    entry.all = sell_button(layout, 0.07, texts.sell_all, "qm_sell_row_all", function()
        local _, group = row_now()
        if group ~= nil then set_row(pid, group.total) end
    end)
    entry.none = sell_button(layout, 0.07, texts.sell_none, "qm_sell_row_none", function() set_row(pid, 0) end)
    entry.total = sell_block(layout, 0.1, "qm_sell_row_total", GUI.Alignment.CenterRight)
    -- Under the lines' quick buttons: empty, so the columns line up.
    if sv.quick then sell_block(layout, 0.14, nil) end
    layout.Recalculate()
    entry.name_fit = fit_of(entry.name)
    return entry
end

-- A variant's line. The buttons act on the line's key, read against the shown read when clicked.
local function add_sell_line(sv, line, texts)
    local layout = GUI.LayoutGroup(GUI.RectTransform(Point(sv.width, line_height()), sv.list.Content.RectTransform), true,
        GUI.Anchor.CenterLeft)
    layout.RectTransform.Parent = nil
    layout.Stretch = true
    layout.CanBeFocused = false
    layout.UserData = "qm_sell_line:" .. line.key
    local key = line.key
    local entry = { comp = layout, }
    sell_block(layout, 0.03, nil)
    entry.label = sell_block(layout, 0.16, "qm_sell_label")
    entry.avail = sell_block(layout, 0.06, "qm_sell_avail", GUI.Alignment.CenterRight)
    entry.price = sell_block(layout, 0.1, "qm_sell_price", GUI.Alignment.CenterRight)
    entry.store = sell_block(layout, sv.quick and 0.12 or 0.19, "qm_sell_store")
    entry.less = sell_button(layout, 0.05, "-", "qm_sell_less", function() set_cart(key, (cart[key] or 0) - 1) end)
    entry.qty = sell_block(layout, 0.05, "qm_sell_qty", GUI.Alignment.Center)
    entry.more = sell_button(layout, 0.05, "+", "qm_sell_more", function() set_cart(key, (cart[key] or 0) + 1) end)
    entry.all = sell_button(layout, 0.07, texts.sell_all, "qm_sell_all", function()
        local l = sell_result ~= nil and sell_result.lines[key] or nil
        if l ~= nil then set_cart(key, l.count) end
    end)
    entry.none = sell_button(layout, 0.07, texts.sell_none, "qm_sell_none", function() set_cart(key, 0) end)
    entry.total = sell_block(layout, 0.1, "qm_sell_total", GUI.Alignment.CenterRight)
    if sv.quick then
        entry.one = sell_button(layout, 0.07, texts.sell_one, "qm_sell_one", function() quick_sell(key, 1) end)
        entry.every = sell_button(layout, 0.07, texts.sell_everything, "qm_sell_every", function() quick_sell(key, nil) end)
    end
    layout.Recalculate()
    entry.label_fit = fit_of(entry.label)
    entry.store_fit = fit_of(entry.store)
    return entry
end

-- A row's texts and buttons: its quantity the sum of its lines, its total theirs (alloc). Nothing is formatted or
-- written when the read, the texts, the quantity and the total are the ones it last showed.
local function update_sell_head(entry, group, texts, alloc)
    local qty, money = row_qty(group), 0
    for _, line in ipairs(group.variants) do
        local share = alloc ~= nil and alloc.lines[line.key] or nil
        if share ~= nil then
            local parts = share.parts
            for i = 1, #parts do money = money + parts[i].qty * parts[i].price end
        end
    end
    if entry.shown_version == sell_version and entry.shown_texts == texts and entry.shown_qty == qty
        and entry.shown_money == money and entry.shown_suggest == suggest.version then
        return
    end
    set_fit(entry, "name_text", entry.name, entry.name_fit, group.name)
    suggest.set_name_tip(entry, group.name, suggest.tip(group.pid, texts, group.total))
    set_text(entry, "count_text", entry.count, fill(texts.sell_sellable, group.total))
    local _, _, priced = best_store(group.pid)
    set_text(entry, "qty_text", entry.qty, tostring(qty))
    set_text(entry, "total_text", entry.total, format_money(money))
    set_enabled(entry, "less_on", entry.less, qty > 0)
    set_enabled(entry, "none_on", entry.none, qty > 0)
    set_enabled(entry, "more_on", entry.more, priced and qty < group.total)
    set_enabled(entry, "all_on", entry.all, priced and qty < group.total)
    entry.shown_version, entry.shown_texts, entry.shown_qty, entry.shown_money = sell_version, texts, qty, money
    entry.shown_suggest = suggest.version
end

-- Whether two shares of a line (alloc.lines[key], or nil) give it the same texts: the same quantity, left out and
-- parts (store, quantity, price). allocate's shares are never changed once made.
local function same_share(a, b)
    if a == b then return true end
    if a == nil or b == nil or a.qty ~= b.qty or a.short ~= b.short then return false end
    local pa, pb = a.parts, b.parts
    local n = #pa
    if n ~= #pb then return false end
    for i = 1, n do
        local x, y = pa[i], pb[i]
        if x.store ~= y.store or x.qty ~= y.qty or x.price ~= y.price then return false end
    end
    return true
end

-- A line's texts and buttons for the cart and its allocation over the stores (alloc). Nothing is formatted or written
-- when the read, the texts, the line's quantity in the cart and its share are the ones it last showed.
local function update_sell_line(entry, line, texts, alloc)
    local qty = cart[line.key] or 0
    local share = alloc ~= nil and alloc.lines[line.key] or nil
    if entry.shown_version == sell_version and entry.shown_texts == texts and entry.shown_qty == qty
        and same_share(entry.shown_share, share) then
        return
    end
    set_fit(entry, "label_text", entry.label, entry.label_fit, variant_label(line))
    set_text(entry, "avail_text", entry.avail, tostring(line.count))
    local price, store_text
    local total = 0
    local priced = true
    if share ~= nil and share.qty > 0 then
        local names = {}
        for i, part in ipairs(share.parts) do
            names[i] = store_name(part.store)
            total = total + part.qty * part.price
        end
        price = share.parts[1].price
        store_text = table.concat(names, " + ")
    else
        price, store_text, priced = best_store(line.pid)
        if not priced then
            store_text = texts.sell_no_price
        elseif price == nil then
            store_text = texts.sell_no_cash
        end
        -- In the cart but nothing of it allocated: the left-out mark says why.
        if share ~= nil and share.short > 0 and priced then store_text = nil end
    end
    if share ~= nil and share.short > 0 then
        local mark = fill(texts.sell_left_out, share.short)
        store_text = store_text ~= nil and (store_text .. "; " .. mark) or mark
    end
    set_text(entry, "price_text", entry.price, price ~= nil and format_money(price) or "-")
    set_fit(entry, "store_text", entry.store, entry.store_fit, store_text)
    set_text(entry, "qty_text", entry.qty, tostring(qty))
    set_text(entry, "total_text", entry.total, format_money(total))
    set_enabled(entry, "less_on", entry.less, qty > 0)
    set_enabled(entry, "none_on", entry.none, qty > 0)
    set_enabled(entry, "more_on", entry.more, priced and qty < line.count)
    set_enabled(entry, "all_on", entry.all, priced and qty < line.count)
    if entry.one ~= nil then
        set_enabled(entry, "one_on", entry.one, price ~= nil)
        set_enabled(entry, "every_on", entry.every, price ~= nil)
    end
    entry.shown_version, entry.shown_texts, entry.shown_qty, entry.shown_share = sell_version, texts, qty, share
end

-- While the Sell list shows no rows yet, the rows its walk has placed so far (walk.placed, walk.n), shown as they
-- come: the list is cleared once when the walk first shows some, and after that only the rows new since the last
-- frame are added (walk.applied), so a long first walk is not laid out again every frame.
local function append_layout(sv, walk)
    local list = sv.list
    local scroll = list.BarScroll
    if walk.applied == nil then
        sv.layout = nil
        list.Content.ClearChildren()
        walk.applied = 0
    end
    local content_rt = list.Content.RectTransform
    for i = walk.applied + 1, walk.n do
        walk.placed[i].RectTransform.Parent = content_rt
        walk.applied = i
    end
    list.RecalculateChildren()
    list.UpdateScrollBarSize()
    list.BarScroll = scroll
end

-- Whether the frame may build one more row or line: the first of the frame always, then while fewer than
-- ROWS_PER_FRAME are built and the frame's budget (deadline, on M.clock) has not passed.
local function may_build(walk, deadline)
    return walk.built == 0 or (walk.built < M.ROWS_PER_FRAME and M.clock() < deadline)
end

-- Walks one item type for sell_render: builds its row and lines (within the frame's build budget, may_build, else
-- false and it is walked again next frame) and brings them up to date.
local function walk_sell_group(sv, walk, group, texts, alloc, deadline)
    local head_key = "h\1" .. group.pid
    local head = sv.entries[head_key]
    if head == nil then
        if not may_build(walk, deadline) then return false end
        head = add_sell_head(sv, group.pid, group.icon, texts)
        sv.entries[head_key] = head
        walk.built = walk.built + 1
    end
    for _, line in ipairs(group.variants) do
        if sv.entries[line.key] == nil then
            if not may_build(walk, deadline) then return false end
            sv.entries[line.key] = add_sell_line(sv, line, texts)
            walk.built = walk.built + 1
        end
    end
    update_sell_head(head, group, texts, alloc)
    local n = walk.n + 1
    walk.placed[n], walk.keys[n] = head.comp, head_key
    for _, line in ipairs(group.variants) do
        local entry = sv.entries[line.key]
        update_sell_line(entry, line, texts, alloc)
        n = n + 1
        walk.placed[n], walk.keys[n] = entry.comp, line.key
    end
    walk.n = n
    return true
end

-- Brings an item type's row and lines already built up to date with the cart (none is built or placed).
local function refresh_sell_group(sv, group, texts, alloc)
    local head = sv.entries["h\1" .. group.pid]
    if head ~= nil then update_sell_head(head, group, texts, alloc) end
    for _, line in ipairs(group.variants) do
        local entry = sv.entries[line.key]
        if entry ~= nil then update_sell_line(entry, line, texts, alloc) end
    end
end

-- One frame of bringing the rows' texts up to date after the cart changed (sv.refresh: { touched (pids, clicked
-- first), ti, next, done = { [pid] = true } }): the item types a click changed first, then every other in the list's
-- order, until the frame's budget (deadline) has passed, after one item type at least. Returns whether it is done.
local function step_sell_refresh(sv, texts, alloc, deadline)
    local r = sv.refresh
    local groups = sell_result ~= nil and sell_result.groups or {}
    local by_pid = sell_result ~= nil and sell_result.by_pid or {}
    local did = false
    while r.ti <= #r.touched do
        if did and M.clock() >= deadline then return false end
        local pid = r.touched[r.ti]
        r.ti = r.ti + 1
        local group = by_pid[pid]
        if group ~= nil and not r.done[pid] then
            r.done[pid] = true
            refresh_sell_group(sv, group, texts, alloc)
            did = true
        end
    end
    while r.next <= #groups do
        if did and M.clock() >= deadline then return false end
        local group = groups[r.next]
        r.next = r.next + 1
        if not r.done[group.pid] then
            refresh_sell_group(sv, group, texts, alloc)
            did = true
        end
    end
    return true
end

-- Brings the Sell list up to date with the last read, the cart, the search text and the category, as render does for
-- the Manifest; and the footer with the cart's count and total. The footer is brought up to date in the first frame
-- after a change. A new read, search or category starts a walk over the list that builds and places the rows; a cart
-- change alone keeps the list as placed and only brings the texts up to date (step_sell_refresh), the item types
-- clicked first. Both are spread over frames by the frame's budget (M.SELL_FRAME_BUDGET of M.clock, one row or item
-- type at least), and view.sell.dirty stays true until both are done. The Suggest button is shown with suggest_on, live
-- once the recipe scan is done and a Sell read has finished after the window's latest complete Manifest count
-- (suggest.ready); suggestions shown or hidden, a new keep scale or a new snapshot bring every row's texts up to date.
local function sell_render(view, quick, suggest_on)
    local sv = view.sell
    local texts = get_texts()
    local deadline = M.clock() + M.SELL_FRAME_BUDGET
    local width = sv.list.Content.Rect.Width
    if width <= 0 then width = math.floor(view.frame.Rect.Width * 0.8) end
    if sv.width ~= width or sv.quick ~= quick then
        -- Sized in pixels, and the quick buttons are columns of the lines: built again.
        sv.width, sv.quick = width, quick
        sv.entries, sv.placeholders, sv.note = {}, {}, nil
        sv.layout, sv.layout_full, sv.walk, sv.refresh, sv.shown_version = nil, false, nil, nil, nil
    end
    local alloc = current_alloc()
    if sv.footer_version ~= sell_version or sv.footer_cart ~= cart_version then
        local count, money = alloc ~= nil and alloc.count or 0, alloc ~= nil and alloc.total or 0
        set_text(sv, "cart_text", sv.cart_block, fill(texts.sell_cart, count, format_money(money)))
        set_enabled(sv, "confirm_on", sv.confirm, count > 0)
        set_enabled(sv, "clear_on", sv.clear, next(cart) ~= nil)
        sv.footer_version, sv.footer_cart = sell_version, cart_version
    end
    -- Greyed ("waiting") also while there is no snapshot for the latest Manifest count (suggest.ready): Suggest counts
    -- every copy aboard.
    local suggest_shown = "off"
    if suggest_on then
        suggest_shown = suggest.state == "failed" and "failed" or suggest.state ~= "done" and "working"
            or sell_result ~= nil and suggest.ready() ~= nil and "on" or "waiting"
    end
    if sv.suggest_shown ~= suggest_shown then
        local visible = suggest_shown ~= "off"
        if sv.suggest.Visible ~= visible then
            sv.suggest.Visible = visible
            sv.suggest.IgnoreLayoutGroups = not visible
            local cart_width = visible and M.SELL_CART_WIDTH - M.SELL_SUGGEST_WIDTH or M.SELL_CART_WIDTH
            sv.cart_block.RectTransform.RelativeSize = Vector2(cart_width, 1.0)
            sv.footer.Recalculate()
        end
        sv.suggest.Enabled = suggest_shown == "on"
        local tip = texts.sell_suggest_tooltip
        if suggest_shown == "failed" then
            tip = texts.sell_suggest_failed
        elseif suggest_shown == "working" then
            tip = texts.sell_suggest_working
        end
        sv.suggest.ToolTip = make_rich_string(tip, false)
        sv.suggest_shown = suggest_shown
    end
    if sv.shown_suggest ~= suggest.version then
        sv.shown_suggest = suggest.version
        if sv.refresh == nil then sv.refresh = { touched = {}, ti = 1, next = 1, done = {}, } end
        sv.dirty = true
    end
    if sv.shown_version ~= sell_version or sv.shown_query ~= view.query or sv.shown_category ~= view.category then
        sv.shown_version, sv.shown_query, sv.shown_category, sv.shown_cart = sell_version, view.query, view.category,
            cart_version
        sv.walk, sv.refresh, sv.need_walk = nil, nil, true
        sell_touched = {}
    elseif sv.shown_cart ~= cart_version then
        sv.shown_cart = cart_version
        sv.refresh = { touched = sell_touched, ti = 1, next = 1, done = {}, }
        sell_touched = {}
        sv.dirty = true
    elseif not sv.dirty then
        return
    end
    if sv.refresh ~= nil and step_sell_refresh(sv, texts, alloc, deadline) then sv.refresh = nil end
    local walk = sv.walk
    if walk == nil and sv.need_walk then
        walk = { next = 1, shown = 0, placed = {}, keys = {}, n = 0, q = manifest.query_key(view.query),
            cat = view.category, }
        sv.walk = walk
        sv.dirty = true
        update_category_buttons(view)
    end
    if walk ~= nil then
        walk.built = 0
        local groups = sell_result ~= nil and sell_result.groups or {}
        local walked = 0
        while walk.next <= #groups do
            if walked >= M.WALK_PER_FRAME then break end
            if walked > 0 and M.clock() >= deadline then break end
            walked = walked + 1
            local group = groups[walk.next]
            if manifest.matches_key(group, walk.q) and manifest.matches_category(group, walk.cat) then
                if not walk_sell_group(sv, walk, group, texts, alloc, deadline) then break end
                walk.shown = walk.shown + 1
            end
            walk.next = walk.next + 1
        end
        if walk.next <= #groups then
            if not sv.layout_full and walk.n > (walk.applied or 0) then append_layout(sv, walk) end
            sv.dirty = true
            return
        end
        local placed, keys = walk.placed, walk.keys
        -- Items that could not be read: the note above the rows, and never "nothing can be sold".
        local skipped = sell_result ~= nil and sell_result.skipped or 0
        if skipped > 0 then
            table.insert(placed, 1, partial_note(sv, skipped, width))
            table.insert(keys, 1, "\3qm_partial")
        elseif walk.applied ~= nil and walk.shown > 0 then
            -- The rows shown as they came (append_layout) are the list: only the last frame's added, no new layout.
            append_layout(sv, walk)
            sv.layout = table.concat(keys, "\n")
        end
        if walk.shown == 0 and skipped == 0 then
            local tag, message = "qm_sell_empty", texts.sell_empty
            if sell_result == nil then
                tag, message = "qm_sell_reading", texts.sell_reading
                if sell_read_failed then tag, message = "qm_sell_read_failed", texts.sell_read_failed end
            end
            placed[#placed + 1] = placeholder(sv, tag, message, width)
            keys[#keys + 1] = "\2" .. tag
        end
        apply_layout(sv, placed, table.concat(keys, "\n"))
        sv.layout_full = walk.shown > 0
        sv.walk, sv.need_walk = nil, false
    end
    sv.dirty = sv.walk ~= nil or sv.refresh ~= nil
end

-- Whether two reads' results show the same: the same lines (keys, labels, counts) in the same order, the same stores
-- (ids, names, cash), the same prices and the same count of items left out. A line's key is its item type and
-- variant, and an item type's name, icon and categories (the rows' other fields) come from its prefab, which never
-- changes within a round; the shown result is dropped at round end and on a reload (reset_sell).
local function same_result(a, b)
    if a.skipped ~= b.skipped or #a.order ~= #b.order or #a.groups ~= #b.groups or #a.stores ~= #b.stores then
        return false
    end
    for i, line in ipairs(a.order) do
        local other = b.order[i]
        if line.key ~= other.key or line.count ~= other.count or line.label ~= other.label then return false end
    end
    for i, s in ipairs(a.stores) do
        local other = b.stores[i]
        if s.id ~= other.id or s.name ~= other.name or s.balance ~= other.balance then return false end
    end
    for pid, by_store in pairs(a.prices) do
        local other = b.prices[pid]
        if other == nil then return false end
        for id, price in pairs(by_store) do
            if other[id] ~= price then return false end
        end
        for id in pairs(other) do
            if by_store[id] == nil then return false end
        end
    end
    for pid in pairs(b.prices) do
        if a.prices[pid] == nil then return false end
    end
    return true
end

-- A new complete read: shown, the categories with a sellable item type counted, and the cart cut to it. A read that
-- shows the same as the shown one (same_result) changes nothing: no row is rebuilt and no text written.
local function take_sell_result(result)
    sell_read_failed = false
    if sell_result ~= nil and same_result(sell_result, result) then return end
    sell_result = result
    sell_version = sell_version + 1
    sell_categories = {}
    for _, group in ipairs(result.groups) do
        for flag in pairs(group.categories) do sell_categories[flag] = (sell_categories[flag] or 0) + 1 end
    end
    clamp_cart()
end

local function reset_sell()
    sell_state, sell_ctx, sell_checked = "off", nil, nil
    sell_read, sell_result, sell_read_at = nil, nil, nil
    sell_read_failed, sell_list_time = false, 0
    sell_version = sell_version + 1
    cart, cart_version = {}, cart_version + 1
    sell_alloc, sell_alloc_key = nil, nil
    sell_categories = {}
    sell_where = nil
    sell_box = nil
end

-- Whether a sale may be made now (sell.status), checked at most every SELL_STATUS_INTERVAL while a window is open and
-- the SellFromWindow switch is on. Where the sale would go changing (another location, or another merchant's store)
-- drops the read shown, so a price or a store is never shown for stores the sale would not reach. A check that throws
-- is logged once and turns selling off for this load.
local function step_sell_status(now)
    if sell_checked ~= nil and now - sell_checked < M.SELL_STATUS_INTERVAL then return end
    sell_checked = now
    local ok, state, ctx = pcall(sell.status, switch_on(M.SELL_MERCHANT_SETTING))
    if not ok then
        log_error_once("Sell.status", state)
        sell.disable()
        state, ctx = "unavailable", nil
    end
    local where = nil
    if ctx ~= nil then
        local ids = {}
        for _, info in ipairs(ctx.stores) do ids[#ids + 1] = tostring(info.Identifier) end
        -- The stores it may sell to (another location comes with a new round, which resets all this: M.round_end).
        where = table.concat(ids, "\1")
    end
    if where ~= sell_where then
        sell_where = where
        sell_read, sell_result, sell_read_at = nil, nil, nil
        sell_version = sell_version + 1
    end
    sell_state, sell_ctx = state, ctx
end

-- A list call slower than sell.SLOW_LIST, said once per load with the read's numbers.
local function say_slow_list(read)
    if slow_list_said or read.list_time == nil or read.list_time <= sell.SLOW_LIST then return end
    slow_list_said = true
    SBQ.log(string.format("sell: the game's list of sellable items took %.1f ms (%d items); the read took %.1f ms over %d "
        .. "frames; reads now wait %.1f s at least.", read.list_time * 1000, read.count, read.work * 1000, read.frames,
        math.max(sell.READ_INTERVAL, sell.LIST_SHARE * read.list_time)))
end

-- One frame of reading what can be sold, while a window shows the Sell tab: a read starts at once when there is none
-- yet (the window opened, or a sale made), else once READ_INTERVAL has passed since the last one ended and LIST_SHARE
-- times the last list call's duration (so the game's list call takes about 2% of the time at most). It goes on at most
-- sell.ITEMS_PER_FRAME items or sell.PRICES_PER_FRAME prices a frame, and stops once sell.READ_BUDGET of the mod's
-- time (sell.clock) has passed, after one item or price at least (sell.read_step). A read that throws is logged once,
-- the list says it could not be read, and it is tried again after the same wait. Returns whether it read this frame.
local function step_sell_read(now)
    if sell_read == nil then
        local wait = math.max(sell.READ_INTERVAL, sell.LIST_SHARE * sell_list_time)
        if sell_read_at ~= nil and now - sell_read_at < wait then return end
        sell_read = sell.new_read(sell_ctx, sell_describe)
        sell_read.frames, sell_read.work = 0, 0
    end
    local read = sell_read
    local started = sell.clock()
    local ok, done = pcall(sell.read_step, read, nil, nil, started + sell.READ_BUDGET)
    read.frames = read.frames + 1
    read.work = read.work + (sell.clock() - started)
    if read.list_time ~= nil then sell_list_time = read.list_time end
    if not ok then
        log_error_once("Sell.read", done)
        sell_read, sell_read_at = nil, now
        if sell_result ~= nil or not sell_read_failed then
            sell_result, sell_read_failed = nil, true
            sell_version = sell_version + 1
        end
        return true
    end
    if done then
        say_slow_list(read)
        take_sell_result(read.result)
        suggest.take_snapshot(read.result)
        sell_read = nil
        sell_read_at = now
    end
    return true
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
-- lookup throws, has its default (on, except M.SWITCH_DEFAULTS), said once in the console. Without LuaCs's mod settings
-- (find_hotkey said so) all have their default, said nothing more.
local function find_switches()
    local found = {}
    if ConfigService == nil or SettingBase == nil or SBQ.Package == nil then return found end
    local missing_on, missing_off = {}, {}
    for _, name in ipairs(M.SWITCHES) do
        local ok, has, setting = pcall(function()
            return ConfigService.TryGetConfig(SettingBase.Boolean, SBQ.Package, name)
        end)
        if ok and has == true and setting ~= nil then
            found[name] = setting
        elseif not ok then
            SBQ.log("reading the setting " .. name .. " failed (" .. (tostring(has):match("^[^\r\n]*") or "")
                .. "); treated as " .. (M.SWITCH_DEFAULTS[name] == false and "off." or "on."))
        elseif M.SWITCH_DEFAULTS[name] == false then
            missing_off[#missing_off + 1] = name
        else
            missing_on[#missing_on + 1] = name
        end
    end
    if #missing_on > 0 then
        SBQ.log("setting not found: " .. table.concat(missing_on, ", ") .. "; treated as on.")
    end
    if #missing_off > 0 then
        SBQ.log("setting not found: " .. table.concat(missing_off, ", ") .. "; treated as off.")
    end
    return found
end

-- The Suggest button's keep setting (a list setting, else a string one, as organize.lua finds its sort order), or nil:
-- one not found or whose lookup throws gives Normal keep levels, said once in the console.
function suggest.find_keep()
    if ConfigService == nil or SBQ.Package == nil then return nil end
    local why = "not found"
    for _, kind in ipairs({ SettingList ~= nil and SettingList.String or false, SettingBase ~= nil and SettingBase.String or false, }) do
        if kind then
            local ok, has, setting = pcall(function()
                return ConfigService.TryGetConfig(kind, SBQ.Package, M.SUGGEST_KEEP_SETTING)
            end)
            if ok and has == true and setting ~= nil then return setting end
            if not ok then why = "could not be read (" .. (tostring(has):match("^[^\r\n]*") or "") .. ")" end
        end
    end
    SBQ.log("setting " .. M.SUGGEST_KEEP_SETTING .. " " .. why .. "; Suggest keeps the Normal levels.")
    return nil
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
-- Color), GUI.cs:2647, which also leaves out a message already showing); failed: the lookup threw, said as such.
local function say_tablet_needed(failed)
    local c = M.MESSAGE_COLOR
    local texts = get_texts()
    GUI.AddMessage(failed and texts.tablet_lookup_failed or texts.need_tablet, Color(c[1], c[2], c[3], c[4]))
end

-- Opens the hotkey's window, on the Manifest tab. With HotkeyNeedsTablet on it opens only when a tablet is aboard
-- (find_hotkey_tablet, looked for on this press only), else says so; that tablet is the window's. With it off the
-- window opens without one, and a tablet found now (when the Item Finder tab is on) is the window's.
local function open_hotkey_window(needs_tablet, finder_on)
    local tablet, failed = nil, false
    if needs_tablet or finder_on then tablet, failed = find_hotkey_tablet(controlled_character()) end
    if needs_tablet and tablet == nil then
        try("tablet message", function() say_tablet_needed(failed) end)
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

-- Escape ----------------------------------------------------------------------------------------------
-- Escape closes the window, in place of the pause menu. The game handles Escape in GameMain.Update (GameMain.cs:723-786):
-- a text box with the keyboard is let go first (the search box: the next Escape closes the window), then the social
-- overlay, some message boxes, the tab menu and plugins take it; past those an open pause menu is closed (:768-771),
-- the campaign UI is closed (:775-778), and else GUI.TogglePauseMenu() opens the pause menu (:779-782) unless the
-- selected item's HUD, the health window or the command interface is open. A Before patch on that one call (the public
-- static TogglePauseMenu(), GUI.cs:2441; LuaPatcherService.Patch resolves static methods, LuaPatcherService.cs:546, and
-- PreventExecution skips the original, :728-735) closes the window instead while one is shown: every other Escape stays
-- the game's, and nothing depends on when the think hook runs. The other calls are let through: with the pause menu
-- open (its buttons, GUI.cs:2480; round end, GameSession.cs:1599; GameMain.cs:770), with the settings menu open (Escape
-- there goes back to the pause menu, GUI.cs:2447-2448; GUI.SettingsMenuOpen, GUI.cs:264, read as PauseMenuOpen is:
-- the two menus TogglePauseMenu itself acts on; the wider GUI.InputBlockingMenuOpen would also hand the console's and
-- the social overlay's Escape to the pause menu, where the window is to close), or with no Escape hit this frame
-- (focus loss, GameMain.cs:796: PlayerInput.KeyHit is false while the game's window is inactive, PlayerInput.cs:79-88,
-- 327-334). PlayerInput and Keys are LuaCs's statics (Lua/DefaultLib/LibClient.lua:36, 38).

-- The windows shown, as the last tick found them (shown_views), less any closed since.
local function escape_targets()
    local out = {}
    for _, view in ipairs(shown_views) do
        if view.is_hotkey then
            if hotkey_open and view == hotkey_view then out[#out + 1] = view end
        elseif not view.closed then
            out[#out + 1] = view
        end
    end
    return out
end

-- GUI.TogglePauseMenu() about to run: an Escape with a window shown closes the sale's yes/no box as No when it is
-- open, else the window, and the pause menu is not opened.
local function on_escape(ptable)
    local targets = escape_targets()
    if #targets == 0 or GUI.PauseMenuOpen == true or GUI.SettingsMenuOpen == true
        or PlayerInput.KeyHit(Keys.Escape) ~= true then
        return
    end
    if sell_box ~= nil and box_open(sell_box.box) then
        sell_box.close()
    else
        for _, view in ipairs(targets) do close_view(view) end
    end
    ptable.PreventExecution = true
end

-- The parameter types pick the public TogglePauseMenu() over its private (GUIButton, object) overload, which
-- LuaPatcherService.PickOverload would choose by its parameter count (LuaPatcherService.cs:578-596). A failure is logged
-- once and leaves Escape as the game's.
local function add_escape_patch()
    pcall(function()
        Hook.RemovePatch(M.ESCAPE_PATCH_ID, "Barotrauma.GUI", "TogglePauseMenu", {}, Hook.HookMethodType.Before)
    end)
    local ok, err = pcall(function()
        Hook.Patch(M.ESCAPE_PATCH_ID, "Barotrauma.GUI", "TogglePauseMenu", {}, function(_, ptable)
            local ok_esc, err_esc = pcall(on_escape, ptable)
            if not ok_esc then log_error_once("Escape", err_esc) end
        end, Hook.HookMethodType.Before)
    end)
    if not ok then log_error_once("Hook.Patch(GUI.TogglePauseMenu)", err) end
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
    -- None for Escape until this frame knows its open windows: a tick that fails on the way leaves none.
    shown_views = NO_VIEWS
    if not active then return end
    local held = held_tablets()
    local held_hidden = next(held) ~= nil and is_held_window_hidden()

    for id, view in pairs(views) do
        if held[id] == nil then
            if view.item == nil or view.item.Removed == true then
                views[id] = nil
            else
                -- Put away: the window opens on the Manifest the next time the tablet is held.
                if view.tab == M.TAB_FINDER or view.tab == M.TAB_SELL then show_tab(view, M.TAB_MANIFEST) end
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
    -- What Escape closes (on_escape).
    shown_views = open

    -- A yes/no box open when selling is switched off or turned off (an error) is closed as No, with a window shown
    -- or not.
    if sell_box ~= nil and (not switch_on(M.SELL_SETTING) or not sell.is_available()) then sell_box.close() end
    if #open == 0 then
        -- Closed: no scanning. A pass in progress, finishing work included, is dropped, and so is a Sell read.
        pass = nil
        stats = nil
        was_open = false
        sell_read = nil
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
        -- What can be sold is read again too (the cart is kept, cut to the new read).
        sell_result, sell_read_at, sell_checked = nil, nil, nil
        sell_version = sell_version + 1
    end

    local sell_on = switch_on(M.SELL_SETTING)
    if sell_on then
        step_sell_status(now)
    elseif sell_state ~= "off" then
        sell_state, sell_ctx, sell_read = "off", nil, nil
    end
    -- The manifest is counted only while a window shows a tab other than Sell: on the Sell tab a frame reads what can
    -- be sold instead, never both. Suggest needs a complete count: with its switch on, a pass in flight while this
    -- open of the window has no complete count yet is finished first, and the Sell tab's reads start when it ends.
    local suggest_on = sell_on and switch_on(M.SUGGEST_SETTING)
    local first_count = suggest_on and rows == nil and pass ~= nil
    local manifest_needed, sell_needed = false, false
    for _, view in ipairs(open) do
        if view.tab == M.TAB_SELL and sell_state == "ok" and not first_count then
            sell_needed = true
        else
            manifest_needed = true
        end
    end
    local read_frame = false
    if sell_needed then read_frame = step_sell_read(now) == true else sell_read = nil end
    -- Suggest: the recipes are read once per load, from the first frame a window shows the Sell tab with the switch on,
    -- in frames that read nothing to sell (never both in one frame).
    if sell_needed and suggest_on and not read_frame then suggest.step() end
    local scale = suggest_on and suggest.state == "done" and suggest.scale() or false
    -- A new snapshot, or none, while suggestions are shown: the tooltips' aboard numbers are written again.
    local snap = suggest.ready() or false
    if scale ~= suggest.key or (scale and suggest.shown_snap ~= snap) then
        suggest.key = scale
        suggest.shown_snap = snap
        suggest.version = suggest.version + 1
    end
    if not manifest_needed then
        pass = nil
        stats = nil
    end

    -- Time-gated only, so a scan that keeps failing is retried once per interval, not every frame.
    if manifest_needed and pass == nil and (last_scan == nil or now - last_scan >= M.REFRESH_INTERVAL) then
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
    local quick_on = sell_on and switch_on(M.QUICK_SELL_SETTING)
    local drawing = false
    for _, view in ipairs(open) do
        if view.is_hotkey and view.tab == M.TAB_FINDER then
            try("finder", function() run_hotkey_finder(view, ctl, dt, now, held) end)
        end
        update_finder(view, finder_on, ctl)
        if view.sell_state ~= sell_state then
            view.sell_state = sell_state
            if view.tab == M.TAB_SELL and sell_state ~= "ok" then
                show_tab(view, M.TAB_MANIFEST)
            else
                update_tab_buttons(view)
            end
        end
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
        if view.tab == M.TAB_SELL then
            -- The manifest's list is hidden: only the Sell list is brought up to date. A redraw that throws is logged
            -- once and turns selling off for this load; the window goes back to the Manifest.
            local ok, err = pcall(sell_render, view, quick_on, suggest_on)
            if not ok then
                log_error_once("Sell.render", err)
                sell.disable()
                sell_state, sell_ctx, sell_checked = "unavailable", nil, nil
                view.sell_state = sell_state
                show_tab(view, M.TAB_MANIFEST)
            end
            drawing = drawing or view.sell.dirty
        elseif view.rendered_version ~= rows_version or view.rendered_query ~= query or view.rendered_state ~= state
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
    -- The Sell tab forgets this round's read and cart.
    reset_sell()
end

-- The Sell tab's state for tests and the console: { state (sell.status's, "off" with the switch off), result (the
-- last complete read), cart ({ [line key] = qty }), reading (a read is in progress), suggest (the recipe scan's state),
-- suggest_counts ({ [lower-case pid] = N } once it is done) }.
function M.get_sell()
    return { state = sell_state, result = sell_result, cart = cart, reading = sell_read ~= nil, suggest = suggest.state,
        suggest_counts = suggest.counts, }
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
    shown_views = NO_VIEWS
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
    reset_sell()
    slow_list_said = false
    suggest.scan, suggest.state, suggest.counts = nil, "idle", nil
    suggest.key, suggest.version = false, 0
    -- The Locate buttons reach MiniMap's private members once; a failure is logged once and greys them.
    locate.install(try)
    -- The Sell tab's types, statics and enums; a failure is logged once and greys the tab.
    sell.install(try)
    remove_window_patch()
    -- Escape closes the window (on_escape); the patch runs only when the game is about to open the pause menu.
    add_escape_patch()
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
    suggest.keep = suggest.find_keep()
    Hook.Add("think", M.HOOK_NAME, M.tick)
    Hook.Add("roundEnd", M.ROUND_END_HOOK_NAME, function()
        local ok, err = pcall(M.round_end)
        if not ok then log_error_once("roundEnd", err) end
    end)
    active = true
    return true
end

return M
