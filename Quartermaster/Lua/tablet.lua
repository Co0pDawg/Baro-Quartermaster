-- Quartermaster Tablet window. The tablet item (Items/quartermastertablet.xml) carries an ItemComponent with
-- drawhudwhenequipped and its own GuiFrame (style ItemUI), like the Logbook's Terminal: the game itself shows that
-- frame while the tablet is in a hand slot (CharacterHUD.AddToGUIUpdateList) and gives it the native drag handle. This
-- file fills the frame and keeps it current. The tablet is also an item finder (a MiniMap with a frame of the same size
-- and place): the window has two tabs of its own, Manifest and Item Finder, then the Outpost menu tab (outpost_menu.lua,
-- an is_menu tab module; the tab contract below) on the Manifest's frame, with the other tab modules (Sell, Buy, Heal,
-- and any add-on's) reached through it (falling back to every non-menu_only tab module on the top bar when no menu tab
-- is active), and shows one frame while it hides the other. The
-- hotkey (mod settings, on by default) opens the same window without holding the tablet, in a frame of the same style, while a tablet is
-- aboard (or without one, as a setting allows); that tablet's finder is the window's. Each row ends with a Locate
-- button that runs the game's Item Finder search for its item type (locate.lua), on the window's own finder first, and
-- a star that pins the item type to the top of the list (item_prefs.lua). Each of these has a switch in the mod
-- settings. The window closes with the close button on either frame, or with Escape (on_escape). Client-side only.
-- Loaded by Lua/Autorun/init.lua via dofile; attaches to the Quartermaster table.
--
-- Frame budget: a scan pass reads at most ITEMS_PER_FRAME items per frame (manifest.step) and only while a window
-- is open (the New view's own counts, new_items.lua, run at the same budget with none open too, never in the same
-- frame); the pass is then finished (its records grouped, sorted and signed) at most FINISH_PER_FRAME units of
-- work per frame (manifest.finish_step), and the window keeps showing the last complete list until the new one is
-- ready. A redraw walks at most WALK_PER_FRAME rows of the list per frame, builds at most ROWS_PER_FRAME new rows
-- or holder lines per frame, writes only the texts that changed, and rearranges the list only once the walk is
-- done and the rows shown, or their order, changed.
--
-- Tab contract. A tab module (a module list entry with parent "tablet", modules.lua) adds its tab from its install with
-- M.add_tab(tab), where tab has:
--   id            string: its buttons' UserData "qm_tab:<id>", the view's view.tab while shown, its buttons at
--                 view.tab_buttons[id] and its panel at view[id]; not a name the window uses (RESERVED_IDS).
--   name          string: the context its errors are logged under ("<name>.render", ...).
--   label()       its button's text, read when a window's buttons are built.
--   state(now)    once a frame while a window is open, the tab's only cost while it is not shown: "hidden" (its
--                 switch off in the settings: the button and menu line hidden), "greyed" (on but not usable now:
--                 greyed in the bar/strip and dimmed on the menu) or "ok", the tooltip (why, when greyed), and an
--                 optional short note for the Outpost menu line's right side (greyed with no note shows the tooltip
--                 cut to the column, ui.cut_text, with the whole text as tooltip).
--   unavailable() the tooltip once the window has turned the tab off.
--   build(view)   its panel, built the first time view shows it (not needed when menu_only is true): a table whose
--                 panel is a GUI component in view.body beside the category column (size 1 - CATEGORY_COLUMN_WIDTH by
--                 1, or 1 by 1 when plain is true), built hidden with IgnoreLayoutGroups; the window shows it in place
--                 of the Manifest's list. Its list, when it has one, is scrolled to the top when the category changes.
--   render(view, panel)  one frame of its panel's redraw while view shows it (not needed when menu_only is true),
--                 within its own time budget; returns whether the redraw is left to finish.
--   Optional:
--   is_on()       whether its switch is on in the settings, asked once a frame only after the window turned the tab
--                 off: false hides its button and menu line, as state's "hidden" would.
--   is_menu       true for the Outpost menu tab: the top bar shows Manifest, Item Finder and it, hiding every other
--                 tab module's bar button; if no menu tab loaded or it broke, the bar falls back to showing every
--                 non-menu_only tab module on the top bar.
--   menu_order    number ordering lines on the Outpost menu and sibling buttons on the strip (sell 1, buy 2, heal 3,
--                 transfer 4, trade 5, manager 6; absent: after numbered tabs, in add order).
--   menu_label()  the line's label on the Outpost menu (absent: label() in capitals).
--   strip_label() the button's label on the sub-screen strip (absent: menu_label(), else label() in capitals).
--   plain         true to hide the search row and category column (taking no space) while this tab is shown.
--   menu_only     true for an action on the Outpost menu that is never a screen (no build/render needed, never in the
--                 top bar or strip).
--   back_key      true when key 0 returns to the Outpost menu from this tab (strip back button reads "< [0] OUTPOST").
--   menu_read(now, shown)  called while any window shows the menu (for non-hidden tabs, within their own budget), then
--                 once with shown false when no window shows the menu or the tab hides.
--   menu_status() list of { name, value } entries shown in the Outpost menu's status area (nil/empty when none).
--   ask()         for a menu_only action: returns question_text, opaque offer[, cancel_text], or nil and a reason.
--   refresh_ask(offer)  each frame the menu is drawn while ask's question is open: nil when offer still stands, false
--                 when the action cannot run any more (answered No), else a new question_text, offer[, cancel_text];
--                 Yes by key waits until the new question is drawn.
--   confirm(offer, pressed)  runs the offer in the question as drawn; pressed is the offer drawn when the mouse button
--                 went down on Yes (nil for a key): do no more than both allow. Returns log_line and whether it is a
--                 warning.
--   read(now, shown)     after state, each frame the tab is the one that reads, with shown true (a window shows it,
--                 its state is "ok" and its view needs no Manifest count; only one tab reads in a frame, and two such
--                 tabs, in two windows, take turns a frame each; a frame a tab reads counts no Manifest for it), within
--                 its own time budget; then once with shown false, the first frame no window shows it to read (drop a
--                 read in progress; a frame that is merely another tab's turn is not that). Never called while the tab
--                 is not shown, so it costs nothing then.
--   wants_count() whether, while shown, it waits for a complete Manifest count (the window finishes a count in flight
--                 that has none yet before the tab reads; the Outpost menu, whose lines do not need the count, reads
--                 meanwhile).
--   count(flag, view)    how many entries of its list in view have the category flag (its category buttons; 0 greys
--                 one). The window asks only when the view's tab or category changes: a tab whose counts change otherwise (a new read)
--                 calls window.update_category_buttons(view) for each view showing it.
--   tick(any_open)       every frame, with a window open or not, the one call besides state while the tab is not shown:
--                 cheap (closing a yes/no box whose feature went off; any_open false: drop a read in progress).
--   on_open()     a window opens while none was open.
--   on_close(view)       view, showing the tab, is put away or closed (the window then shows the Manifest).
--   round_end()   round end.
--   close_box()   tears down its open yes/no box as No; returns whether one was open (Escape closes that first).
-- Every call is guarded: a tab that throws is logged once ("tablet error (logged once) in <name>.<call>"), turned off
-- for the load (greyed with unavailable(), its yes/no box closed), the windows on it go back to the Manifest, and every
-- other tab keeps working; a box or button left on screen must then do nothing (window.is_tab_broken(id)). The window
-- gives tabs: try(context, fn), log_error_once(context, err), get_texts() (partial), quality_names(), counted() (rows,
-- rows by identifier, count_seq, items left out), update_category_buttons(view), is_tab_broken(id), request_count(id,
-- view) (a fresh Manifest count for the tab shown in view: a pass in flight is dropped and a new one starts at once,
-- run while view shows the tab within the usual per-frame limits, the tab not reading meanwhile; returns a request
-- whose state is "counting", then "done" (seq: its count_seq; skipped: how many items the count could not read and left
-- out; the count is counted()'s) or "failed", or "dropped" when view is closed or leaves the tab, the round ends or
-- another request replaces it), count_busy() (whether a request is still "counting", in any window: a tab that asks
-- for a count of its own accord, not for a click, checks it first, since a new request replaces the one waiting),
-- text_colors(block) and apply_short_color(block, colors, short) (a text block's colours kept, and given back or the
-- Manifest's orange for a type short of its desired amount),
-- find_switches(names, defaults) (the bool settings by name, looked up once at install, a missing one said once:
-- { [name] = setting }; defaults[name] == false means off when missing) and read_switch(found, defaults, name) (a switch
-- read live, its default when missing or unreadable), ui (ui.lua: rows,
-- text blocks, cut text, pickers, the footer, the yes/no box; its placeholder, note, apply_layout and append_layout keep
-- their state on an owner table with the fields list (the panel's GUIListBox), placeholders ({}), note and layout),
-- manifest, clock, ROWS_PER_FRAME, WALK_PER_FRAME, CATEGORY_COLUMN_WIDTH and ROW_ICON_SIZE; read them through this
-- module at call time. Two plug-in points act on a window a tab was given (its view): show_tab(view, id) shows the tab
-- id in view, as a click on its button does (the Manifest, the Item Finder or a tab module; one that cannot be shown
-- now, or an id no tab has, leaves view where it was; one whose first build fails goes to the Manifest, as its button
-- does), and returns whether view now shows it; close_view(view) closes view, as its close
-- button does (a fixed device's is deselected). Outpost checks (in a campaign, docked at a friendly outpost with a
-- store, a merchant in reach, remote interactions) are in outpost.lua: a tab loads its own copy (dofile) and calls its
-- install. A tab's master switch is a bool setting in Config/Settings.xml whose DisplayCategory (Texts/English.xml) is
-- "Features", so the mod settings list it with the other master switches; its other settings go under "Quartermaster".
--
-- Places. The Manifest lists one place at a time, the same for every window: the submarine (M.PLACE_SUB, the count as
-- above) or a place an add-on adds with M.add_place(place), where place has:
--   id            string: its switch button's UserData "qm_place:<id>"; not M.PLACE_SUB nor one added before.
--   label()       its button's text, read when a window's switch is built.
--   state(now)    once a frame while a window is open: "ok", or anything else for hidden.
--   sub()         read in each frame its state is "ok": the Submarine to list (its sub.GetItems(true), the crew read only
--                 for their finders: manifest.new_pass's source); nil counts as hidden.
--   finder()      optional, read in each frame its state is "ok": an item on the place's sub whose MiniMap shows the
--                 place (a fixed device, M.add_device), or nil. While the place is listed the hotkey's window shows
--                 that device's finder on its Item Finder tab (with or without a tablet) when it is not removed, has a
--                 finder and counts for the controlled character (locate.is_fixed_finder_allowed: the team's, and from
--                 the device's sub or one docked to it of any type); else the hotkey tablet's, as without it. Locate
--                 counts that device across the dock too (locate.set_place_finder). Held and fixed devices' windows keep
--                 their own item's finder.
-- Each call is guarded: a place that throws is logged once ("tablet error (logged once) in place <id>.<call>") and hidden
-- for the load. While at least one place is "ok" the Manifest's search row has a switch right of a shortened search box
-- (Submarine | <label>, the listed place's button selected). The row is built when a place is first "ok" or New is first
-- shown; New and, with New on, Mark all seen sit between the search box and the place buttons, and update_search_row
-- shows what applies and sets the widths (the box alone, at full width, while a tab module shows). Picking a place drops the pass in flight
-- and the rows shown ("Counting..."), counts the new place at once and scrolls the list to the top; the search text and
-- the category stay. The window goes
-- back to the submarine when a window opens, a tab module is shown, a tab asks request_count, at round end, and when the
-- listed place is no longer "ok": so counted() and every tab module only ever see the submarine's count (counted() gives
-- no rows while another place is listed or counted), and Locate searches only devices on a sub of the listed place's sub's
-- type (locate.set_place). M.place() is the listed place's id. No place added: no place is polled and no place button
-- is ever shown.
--
-- Fixed devices. M.add_device(identifier): while the controlled character has selected (Character.SelectedItem) an
-- attached (its Holdable's Attached) item of that type, the window opens for it as for a held tablet: its own view in
-- its own frame (the item's first component with a GuiFrame that is not its MiniMap: selectable, not
-- drawhudwhenequipped), its MiniMap as its finder, the same tabs; deselected (the game's keys, walking away), it closes
-- as a tablet put away does. Its close button, Escape and the hotkey close it by deselecting it (Character.Controlled.
-- SelectedItem = nil, after the Deselect input in multiplayer, as the game's client does, Character.cs:3068-3075), so
-- selecting it again opens it again. A selected device's window is the one window: a held tablet's is hidden meanwhile
-- and the hotkey's closes; the held window's HUD rule (is_held_window_hidden) is not its. Its finder counts as a
-- tablet's (manifest.FINDER_IDS: the Item Finder switch and Locate's own-sub rule) but it is never the hotkey's tablet;
-- the window's row of tabs takes the place of that finder's mode buttons, which are hidden: give it the finder mode only.
-- No device added: one nil check a frame.

local SBQ = Quartermaster
local core = SBQ.core
local shared = SBQ.shared
local manifest = dofile(SBQ.Path .. "/Lua/manifest.lua")
local locate = dofile(SBQ.Path .. "/Lua/locate.lua")
local item_prefs = dofile(SBQ.Path .. "/Lua/item_prefs.lua")
local new_items = dofile(SBQ.Path .. "/Lua/new_items.lua")
local ui = dofile(SBQ.Path .. "/Lua/ui.lua")
local terminal = dofile(SBQ.Path .. "/Lua/terminal.lua")
ui.set_separator(manifest.HEADER_SEPARATOR)

local M = {}
M.manifest = manifest
M.locate = locate
M.item_prefs = item_prefs
M.new_items = new_items
M.ui = ui
M.terminal = terminal
SBQ.terminal = terminal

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
M.WINDOW_PATCH_ID = "Quartermaster.tablet.window"
M.HOTKEY_ENABLED_SETTING = "HotkeyEnabled"
M.HOTKEY_SETTING = "Hotkey"
-- The feature switches (Config/Settings.xml), each read while the game runs; one not found counts as on.
M.NEEDS_TABLET_SETTING = "HotkeyNeedsTablet"
M.FINDER_SETTING = "FinderTab"
M.LOCATE_SETTING = "LocateButton"
M.PINS_SETTING = "ManifestPins"
M.AMOUNTS_SETTING = "DesiredAmountsEnabled"
M.NEW_SETTING = "ManifestNew"
M.SWITCHES = { M.NEEDS_TABLET_SETTING, M.FINDER_SETTING, M.LOCATE_SETTING, M.PINS_SETTING, M.AMOUNTS_SETTING,
    M.NEW_SETTING, }
-- A switch's value when its setting is not found or cannot be read: on, except these (none of the window's own).
M.SWITCH_DEFAULTS = {}
-- The window's own tabs; the tab modules' follow (M.add_tab).
M.TAB_MANIFEST = "manifest"
M.TAB_FINDER = "finder"
-- Seconds between checks that the hotkey's tablet is still aboard, while its window is open.
M.TABLET_CHECK_INTERVAL = 1.0
-- The no-tablet message's colour: GUIStyle.Red (GUIStyle.cs:273), passed as a Color (GUI.AddMessage, GUI.cs:2647).
M.MESSAGE_COLOR = { 245, 105, 105, 255, }
-- Desired-amount shortage colour: GUIStyle.Orange (GUIStyle.cs:272).
M.SHORT_COLOR = { 243, 162, 50, 255, }
-- The finder's row (the title, the tab buttons and the close button, built as the Manifest's header is: build_tab_row):
-- its share of the finder's frame, top right, and its inset from the corner, so that it lies where the Manifest's header
-- does and nothing moves on a change of tab: as wide as the Manifest's root, inset by its margins ((1 - 0.92) / 2 and
-- (1 - 0.9) / 2), as high as the header (0.08 of the root, stretched by 1 / 1.03 for the root's two 0.015 gaps, of 0.9 of
-- the frame: 0.07). It lies over the finder's own mode buttons (top left, MiniMap.cs:241-263), which are hidden
-- (locate.hide_mode_buttons): the tablet's finder has one mode. The finder's search bar is at its bottom.
M.FINDER_TABS_SIZE = { 0.92, 0.07, }
M.FINDER_TABS_OFFSET = { 0.04, 0.05, }
-- The Manifest's root (its share of the frame), and the header: the title, the tabs and the close button, shares of
-- the row. A tab's share is HEADER_TAB_WIDTH times its label's weight: its width at the game's font plus a button's
-- padding (ui.button_px), over the mean of all the tabs' (add_tab_buttons), so a long label gets the room a short one
-- does not need and the row's sum is what equal tabs would take. With the Outpost menu active, three tabs fill the
-- row (Manifest, Item Finder, Outpost): 0.36 + 3 * 0.18 + 0.1 = 1 (hidden tabs leave the row and the others stretch,
-- GUILayoutGroup.Recalculate, GUILayoutGroup.cs:124-196; layout_row). In fallback (no active menu tab), every
-- non-menu_only tab module shows in the row, stretching it proportionally with AutoScaleHorizontal keeping labels
-- readable; the window scales with the screen, its font too, so 1280x720 and 2560x1440 show the same.
M.ROOT_SIZE = { 0.92, 0.9, }
M.HEADER_HEIGHT = 0.08
M.STRIP_HEIGHT = 0.055
M.SEARCH_HEIGHT = 0.07
M.HEADER_TITLE_WIDTH = 0.36
M.HEADER_TAB_WIDTH = 0.18
M.HEADER_CLOSE_WIDTH = 0.1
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
-- The window's own place (M.add_place), and the search row while the place switch shows: the search box's share of the
-- row, each switch button's, and the gap between them (as the game's own filter box beside its buttons,
-- CampaignSetupUI.cs:265).
M.PLACE_SUB = "sub"
M.PLACE_SEARCH_WIDTH = 0.6
M.PLACE_BUTTON_WIDTH = 0.2
M.PLACE_SPACING = 0.01
M.NEW_BUTTON_WIDTH = 0.11
M.MARK_ALL_WIDTH = 0.21
M.MARK_ALL_CONFIRM_SECONDS = 3.0
M.NEW_BADGE_WIDTH = 0.08
M.HOLDABLE_CLASS = "Barotrauma.Items.Components.Holdable"

local ROOT_TAG = "qm_root"
local TABS_TAG = "qm_finder_tabs"
-- A row's item icon, in the Manifest and on a tab module's list: its share of the row's width and height.
M.ROW_ICON_SIZE = { 0.07, 0.9, }
local ROW_ICON_SIZE = M.ROW_ICON_SIZE
-- Names a tab module's id may not take: the view's own fields and the button sets' keys (view[id] is its panel,
-- view.tab_buttons[id] its button).
local RESERVED_IDS = {}
for _, name in ipairs({ "manifest", "finder", "close", "shown", "item", "frame", "query", "expanded", "category", "closed",
    "is_hotkey", "look", "tab", "finder_state", "locate_on", "pins_on", "amounts_on", "amounts_left", "entries", "placeholders", "note",
    "layout", "layout_full", "width",
    "walk", "dirty", "rendered_version", "rendered_query", "rendered_state", "rendered_category", "rendered_locate",
    "rendered_pins", "root", "header", "strip", "strip_group", "strip_back", "strip_buttons", "strip_row", "strip_laid_px",
    "strip_back_text", "root_strip_on", "root_search_on",
    "tab_buttons", "tab_seen", "close_button", "row", "group", "laid_px", "search", "body", "category_column",
    "category_buttons", "list",
    "column_width", "column_height", "is_device", "suppressed", "place_row", "place_buttons", "place_modes", "place_ids",
    "new_on", "new_only", "new_btn", "mark_all_btn", "mark_all_confirm_until",
    "rendered_new_ver", "rendered_new_only", "rendered_new_counting", "rendered_rows", "search_row_state", }) do
    RESERVED_IDS[name] = true
end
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
-- Manifest display list (pinned rows first, plus 0 rows for kept types absent from rows), built when rows, the saved
-- pins and desired amounts, or their switches change; never exposed through counted() or rows_by_pid.
local display_rows = nil
local display_categories = nil
local display_rows_ver = nil
local display_pins_ver = nil
local display_pins_on = nil
local display_amounts_on = nil
local count_failed = false -- the last pass failed and there is no manifest yet
local last_scan = nil -- when the last pass ended
local pass = nil -- the pass in progress (manifest.new_pass; pass.finish once its lists are read)
-- { frames, total, worst } (milliseconds) of the frames timed for the console line, from the pass's first frame
-- until its rows are on screen; ended: the pass, once it ended complete.
local stats = nil
local report_pending = false -- a window opened and its console line is not printed yet
-- A tab's request for a fresh count (M.request_count): { tab = id, view, state = "counting", "done", "failed" or
-- "dropped", seq = count_seq once done }; nil when none was made.
local count_request = nil
local was_open = false
local texts_cache = nil
local labels_cache = nil
local gene_words_cache = nil
local logged_errors = {}
-- The tab modules (M.add_tab), in the order they were added; by id; this frame's state of each ({ [id] = { state,
-- tip, note } }, while a window is open); the ones turned off for this load ({ [id] = the tooltip they show }); the one that
-- read last frame (nil when none did); and the ones a window showed to read last frame ({ [module] = true }).
local tabs = {}
local tab_by_id = {}
local tab_status = {}
local broken = {}
local last_reader = nil
local last_readers = {}
local last_menu_readers = {}
local strip = { ordered = nil, menu_a = {}, menu_b = {}, labels = {}, } -- menu/strip helpers (kept in one table for Lua's 200-local limit)
-- The places (M.add_place), in the order added; by id; each one's this-frame status ({ [id] = { ok, sub, finder } }); the ones
-- that threw ({ [id] = true }); the listed place's id and its sub (nil for the submarine); whether any place is "ok"; and
-- a version bumped whenever which places are "ok", or the listed one, changes (each window's switch follows it).
local places = {}
local place_by_id = {}
local place_status = {}
local broken_places = {}
local place_id = M.PLACE_SUB
local place_sub = nil
-- The listed place's finder device (finder(), update_place_device): its item and item ID, nil when none.
local place_device, place_device_id = nil, nil
local any_place_ok = false
local places_version = 0
-- Back on the submarine from another place, until a pass ends: the submarine is to be counted again, so a tab that waits
-- for a count (wants_count) has it counted while it shows.
local place_recount = false
-- The fixed devices' identifiers (M.add_device: { [identifier] = true }), nil while none was added; and each selected
-- device's Holdable, looked up once per item ({ [item ID] = { item, comp (false: none) } }).
local device_ids = nil
local device_holdables = {}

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

-- Whether a switch (a bool setting among found, find_switches's) is on, read live (a change in the settings applies at
-- once); one not found, or that cannot be read, has its default (defaults[name], else on).
local function read_switch(found, defaults, name)
    local default = defaults[name] ~= false
    local setting = found[name]
    if setting == nil then return default end
    local ok, value = pcall(value_of, setting)
    if not ok then
        log_error_once("reading " .. name, value)
        return default
    end
    if default then return value ~= false end
    return value == true
end

-- Whether one of the window's own switches (M.SWITCHES) is on.
local function switch_on(name)
    return read_switch(switches, M.SWITCH_DEFAULTS, name)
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
                elsewhere = text("quartermaster.locateelsewhere",
                    "The Item Finder only shows the place the tablet is in."),
                empty = text("quartermaster.locateempty", "Nothing here to locate."),
            },
            -- The star button on each Manifest row (ManifestPins).
            pin = text("quartermaster.pin", "Pin to the top"),
            unpin = text("quartermaster.unpin", "Unpin"),
            pin_cap = text("quartermaster.pincap", "At most [count] items can be pinned."),
            -- Desired amounts on each expanded Manifest row (DesiredAmountsEnabled).
            desired_label = text("quartermaster.desiredlabel", "Desired amount:"),
            desired_tooltip = text("quartermaster.desiredtooltip",
                "Suggest on the Buy tab buys up to this, and Suggest on the Sell tab offers what is above it. "
                .. "Empty items do not count."),
            desired_clear = text("quartermaster.desiredclear", "Clear"),
            desired_cap = text("quartermaster.desiredcap", "At most [count] desired amounts can be set."),
            desired_empty = text("quartermaster.desiredempty", "[count] empty not counted."),
            -- The place switch's own button (M.add_place).
            place_sub = text("quartermaster.placesub", "Submarine"),
            -- The Manifest "New" view (ManifestNew).
            new_button = text("quartermaster.newbutton", "New"),
            new_tooltip = text("quartermaster.newtooltip",
                "Show only items gained since you last marked them seen."),
            mark_all = text("quartermaster.markall", "Mark all seen"),
            mark_all_sure = text("quartermaster.markallsure", "Sure?"),
            mark_all_tooltip = text("quartermaster.markalltooltip",
                "Mark everything aboard as seen, also what the search or category hides."),
            mark_seen = text("quartermaster.markseen", "Mark seen"),
            new_count = text("quartermaster.newcount", "[count] new"),
            new_empty = text("quartermaster.newempty", "Nothing new since you last marked everything seen."),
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
            -- A tab module's tooltip once the window turned it off, when the tab gives none.
            tab_unavailable = text("quartermaster.tabunavailable", "Not available. See the console (F3)."),
            -- The sub-screen strip's back button ("< OUTPOST", or "< [0] OUTPOST" on Manage).
            strip_back = text("quartermaster.stripback", "< OUTPOST"),
            strip_back_key = text("quartermaster.stripbackkey", "< [0] OUTPOST"),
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
-- (a MiniMap), which is drawn while held as well. device: a fixed device (M.add_device), whose components are
-- selectable, not drawn while held: its first such component with a GuiFrame.
local function find_frame(item, device)
    for comp in iter_clr(item.Components) do
        if comp ~= nil and (device or comp.DrawHudWhenEquipped == true) and comp.GuiFrame ~= nil
            and not is_finder_comp(comp) then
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
    -- A fixed device's window (M.add_device) shows the device's own finder: Locate holds it to a status monitor's rule.
    local prefab = item.Prefab
    local fixed = device_ids ~= nil and prefab ~= nil and prefab.Identifier ~= nil
        and device_ids[tostring(prefab.Identifier)] == true
    f = { item = item, id = id, comp = comp, frame = frame,
        dev = { item = item, comp = comp, id = id, tablet = true, fixed = fixed, }, }
    finders[id] = f
    return f
end

-- item when it can be a place's finder device: not removed, a fixed device (M.add_device) with a finder; else nil.
local function place_device_of(item)
    if item == nil or item.Removed == true or device_ids == nil then return nil end
    local prefab = item.Prefab
    if prefab == nil or prefab.Identifier == nil or not device_ids[tostring(prefab.Identifier)] then return nil end
    if get_finder(item) == nil then return nil end
    return item
end

-- The listed place's finder device (its finder(), kept in its status) brought up to date, and Locate told its item ID
-- when that changed; none while the submarine is listed. A device that throws is logged once and counts as none.
local function update_place_device()
    local st = place_id ~= M.PLACE_SUB and place_status[place_id] or nil
    local ok, item = pcall(place_device_of, st ~= nil and st.finder or nil)
    if not ok then
        log_error_once("place finder", item)
        item = nil
    end
    place_device = item
    local id = item ~= nil and item.ID or nil
    if id ~= place_device_id then
        place_device_id = id
        try("Locate.place finder", function() locate.set_place_finder(id) end)
    end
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

-- The fixed device (M.add_device) the controlled character has selected, when it is attached (its Holdable's Attached,
-- the component found once per item); else nil.
local function selected_device()
    local ctl = Character ~= nil and Character.Controlled or nil
    local item = ctl ~= nil and ctl.SelectedItem or nil
    if item == nil or item.Removed == true or item.ID == nil then return nil end
    local prefab = item.Prefab
    if prefab == nil or prefab.Identifier == nil or not device_ids[tostring(prefab.Identifier)] then return nil end
    local found = device_holdables[item.ID]
    if found == nil or found.item.Removed == true then
        found = { item = item, comp = false, }
        for comp in iter_clr(item.Components) do
            if comp ~= nil and LuaUserData.IsTargetType(comp, M.HOLDABLE_CLASS) == true then
                found.comp = comp
                break
            end
        end
        device_holdables[item.ID] = found
    end
    if not found.comp or found.comp.Attached ~= true then return nil end
    return item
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

local row_height = ui.row_height
local line_height = ui.line_height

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
    place_recount = false
    local request = count_request ~= nil and count_request.state == "counting" and count_request or nil
    if request ~= nil and not done.complete then request.state = "failed" end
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
    -- Bumped per complete count of the submarine only (a place's pass ends only while it is listed: set_place drops it).
    if place_id == M.PLACE_SUB then count_seq = count_seq + 1 end
    local job = done.finish
    if rows == nil or job.changed or done.skipped ~= rows_skipped then
        rows = job.rows
        rows_by_pid = job.g.by_pid
        row_categories = job.category_rows
        rows_skipped = done.skipped
        count_failed = false
        rows_version = rows_version + 1
    end
    -- The rows, new or the same, now count what was aboard as this pass started.
    try("new_items.rows_counted", function() new_items.rows_counted(rows, done.credit_mark) end)
    if request ~= nil then request.state, request.seq, request.skipped = "done", count_seq, done.skipped end
    return done
end

-- A count request still waiting is dropped (its window closed or left the tab, the round ended, a new one).
local function drop_count_request()
    if count_request ~= nil and count_request.state == "counting" then count_request.state = "dropped" end
    count_request = nil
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

-- Display list, pins & desired amounts ----------------------------------------------------------------

local function clear_display()
    display_rows = nil
    display_categories = nil
    display_rows_ver = nil
    display_pins_ver = nil
    display_pins_on = nil
    display_amounts_on = nil
end

local function prefs_version()
    local v = try("pins.version", item_prefs.version)
    return type(v) == "number" and v or 0
end

local function is_pinned(pid)
    return try("pins.is_pinned", function() return item_prefs.is_pinned(pid) end) == true
end

local amounts = {} -- desired-amount UI helpers (kept in one table for Lua's 200-local limit)
local new_ui = {} -- Manifest "New" view and search-row UI helpers (kept in one table for Lua's 200-local limit)

function new_ui.clear_cache()
    new_ui.cats_cache = nil
    new_ui.cats_rows_ver = nil
    new_ui.cats_new_ver = nil
end

function new_ui.is_on()
    if place_id ~= M.PLACE_SUB then return false end
    local ok, avail = pcall(new_items.is_available)
    if not ok then
        log_error_once("new_items.available", avail)
        return false
    end
    return avail == true
end

function new_ui.version()
    local ok, v = pcall(new_items.version)
    if not ok then
        log_error_once("new_items.version", v)
        return 0
    end
    return type(v) == "number" and v or 0
end

function new_ui.is_counting()
    if place_id ~= M.PLACE_SUB then return false end
    local ok, counting = pcall(new_items.is_counting)
    if not ok then
        log_error_once("new_items.counting", counting)
        return false
    end
    return counting == true
end

function new_ui.row_new(row)
    local ok, n = pcall(new_items.row_new, row)
    if not ok then
        log_error_once("new_items.row_new", n)
        return 0
    end
    return type(n) == "number" and n or 0
end

function new_ui.categories()
    if rows == nil or new_ui.is_counting() then return {} end
    local nv = new_ui.version()
    if new_ui.cats_cache ~= nil and new_ui.cats_rows_ver == rows_version and new_ui.cats_new_ver == nv then
        return new_ui.cats_cache
    end
    local cats = {}
    for i = 1, #rows do
        local row = rows[i]
        if row.total > 0 and new_ui.row_new(row) > 0 then
            for flag in pairs(row.categories) do
                cats[flag] = (cats[flag] or 0) + 1
            end
        end
    end
    new_ui.cats_cache, new_ui.cats_rows_ver, new_ui.cats_new_ver = cats, rows_version, nv
    return cats
end

function new_ui.reset_confirm(view)
    if view ~= nil then view.mark_all_confirm_until = nil end
end

function new_ui.show_badge(view, entry, row)
    if entry.new_block == nil then return end
    local n = view.new_on and new_ui.row_new(row) or 0
    local value = n > 0 and ("+" .. tostring(n)) or ""
    ui.set_scaled(entry, "new_text", entry.new_block, value)
end

function new_ui.add_line(view, pid, texts, width)
    return try("new_items.line", function()
        local content = view.list.Content
        local layout = GUI.LayoutGroup(GUI.RectTransform(Point(width, line_height()), content.RectTransform), true,
            GUI.Anchor.CenterLeft)
        layout.RectTransform.Parent = nil
        layout.Stretch = true
        layout.RelativeSpacing = 0.01
        layout.CanBeFocused = false
        layout.UserData = "qm_new_line:" .. pid

        ui.block(layout, 0.08, nil)
        local label = ui.text_block(layout.RectTransform, Vector2(0.28, 1.0), "", "qm_new_label")
        pcall(function() label.AutoScaleHorizontal = true end)

        local btn = ui.button(layout, 0.24, texts.mark_seen, "qm_mark_seen", function()
            local entry = view.entries[pid]
            local shown = entry ~= nil and entry.shown_row or nil
            if shown ~= nil then new_items.mark_pid_seen(shown) end
        end, try)
        pcall(function() btn.TextBlock.AutoScaleHorizontal = true end)

        ui.block(layout, 0.40, nil)
        layout.Recalculate()
        return { comp = layout, label = label, button = btn, text = "", }
    end)
end

function new_ui.sync_line(entry, count, texts)
    local nl = entry.new_line
    if type(nl) ~= "table" then return end
    ui.set_scaled(nl, "text", nl.label, ui.fill(texts.new_count, count))
end

function amounts.get(pid)
    local v = try("amounts.get", function() return item_prefs.amount(pid) end)
    return type(v) == "number" and v or nil
end

local function row_before(a, b)
    if a.lower_name ~= b.lower_name then return a.lower_name < b.lower_name end
    return a.pid_key < b.pid_key
end

-- The sorted rows list (n of them) with the zero_n rows of zeros put in their places: only zeros is sorted, as sorting
-- 300 rows again takes a frame's time on MoonSharp.
local function with_zero_rows(list, n, zeros, zero_n)
    if zero_n == 0 then return list, n end
    table.sort(zeros, row_before)
    local out, i, j = {}, 1, 1
    for k = 1, n + zero_n do
        if j > zero_n or (i <= n and not row_before(zeros[j], list[i])) then
            out[k] = list[i]
            i = i + 1
        else
            out[k] = zeros[j]
            j = j + 1
        end
    end
    return out, n + zero_n
end

local function make_zero_row(info)
    local pid = info.pid
    local name = info.name
    return {
        pid = pid,
        name = name,
        lower_name = string.lower(name),
        pid_key = tostring(pid),
        icon = info.icon,
        prefab = info.prefab,
        categories = info.categories or {},
        total = 0,
        by_variant = {},
        by_condition = {},
        variant_labels = {},
        has_split = false,
        holders = {},
        split_text = "",
        holders_sig = "",
        sig = "\0zero|" .. tostring(pid) .. "|" .. tostring(name),
    }
end

-- The type's 0 row, made once and kept with item_prefs' description of it (gone when that is forgotten).
local function zero_row_of(info)
    if info.zero_row == nil then info.zero_row = make_zero_row(info) end
    return info.zero_row
end

-- Partitions the finished rows (pinned first, by name, then the others, by name) and adds 0 rows for kept types
-- absent from rows (item_prefs.kept_rows). Rebuilt only when rows, prefs or switches change, never per frame and
-- never touching rows, rows_by_pid or counted(). Any error is logged once and falls back to plain rows.
local function ensure_display(pins_on, amounts_on)
    if rows == nil then
        clear_display()
        return
    end
    local pver = (pins_on or amounts_on) and prefs_version() or 0
    if display_rows ~= nil and display_rows_ver == rows_version and display_pins_ver == pver
        and display_pins_on == pins_on and display_amounts_on == amounts_on then
        return
    end
    if not pins_on and not amounts_on then
        display_rows = rows
        display_categories = row_categories
        display_rows_ver, display_pins_ver, display_pins_on, display_amounts_on = rows_version, pver, pins_on, amounts_on
        return
    end
    local ok, built_rows, built_cats = pcall(function()
        local pinned = pins_on and item_prefs.pinned_set() or {}
        local kept = item_prefs.kept_rows(pins_on, amounts_on)
        if next(pinned) == nil and (kept == nil or kept[1] == nil) then
            return rows, row_categories
        end
        -- Counted by hand, not by #: MoonSharp counts a list again after each append, and 300 of them cost 2 ms.
        local pinned_rows, pinned_n = {}, 0
        local other_rows, other_n = {}, 0
        local seen_lower = {}
        for _, row in ipairs(rows) do
            local key = string.lower(tostring(row.pid))
            seen_lower[key] = true
            if pinned[key] then
                pinned_n = pinned_n + 1
                pinned_rows[pinned_n] = row
            else
                other_n = other_n + 1
                other_rows[other_n] = row
            end
        end
        local zero_pinned, zero_pinned_n = {}, 0
        local zero_other, zero_other_n = {}, 0
        for _, kept_pid in ipairs(kept or {}) do
            local key = string.lower(tostring(kept_pid))
            if not seen_lower[key] then
                seen_lower[key] = true
                local info = item_prefs.describe_pid(key, manifest.category_set)
                if info ~= nil then
                    local zrow = zero_row_of(info)
                    if pinned[key] then
                        zero_pinned_n = zero_pinned_n + 1
                        zero_pinned[zero_pinned_n] = zrow
                    else
                        zero_other_n = zero_other_n + 1
                        zero_other[zero_other_n] = zrow
                    end
                end
            end
        end
        pinned_rows, pinned_n = with_zero_rows(pinned_rows, pinned_n, zero_pinned, zero_pinned_n)
        other_rows, other_n = with_zero_rows(other_rows, other_n, zero_other, zero_other_n)
        local out
        if pinned_n == 0 then
            out = other_rows
        else
            out = pinned_rows
            for i = 1, other_n do out[pinned_n + i] = other_rows[i] end
        end
        local cats = row_categories
        if zero_pinned_n + zero_other_n > 0 then
            cats = {}
            for flag, count in pairs(row_categories or {}) do cats[flag] = count end
            for _, zeros in ipairs({ zero_pinned, zero_other, }) do
                for _, zrow in ipairs(zeros) do
                    for flag in pairs(zrow.categories) do cats[flag] = (cats[flag] or 0) + 1 end
                end
            end
        end
        return out, cats
    end)
    if ok then
        display_rows = built_rows
        display_categories = built_cats
    else
        log_error_once("pins.display", built_rows)
        display_rows = rows
        display_categories = row_categories
    end
    display_rows_ver, display_pins_ver, display_pins_on, display_amounts_on = rows_version, pver, pins_on, amounts_on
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
-- The window's tabs: Manifest (the view's frame), Item Finder (its tablet's finder frame, view.finder), then the tab
-- modules (the tab contract at the top of this file; each on the view's frame, its panel in place of the list). The
-- frame of the tab not shown is hidden; a held tablet's game draws both components (Item.cs:3215-3320) and a hidden
-- frame is left out of the GUI update list (GUIComponent.AddToGUIUpdateList, GUIComponent.cs:589-601). Each frame
-- carries the same tab buttons.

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

-- Shows or hides a tab button, out of its row while hidden (GUILayoutGroup skips only children with IgnoreLayoutGroups,
-- GUILayoutGroup.cs:131, 202; set.shown: { [id] = shown } as last set). Returns whether that changed.
local function show_button(set, id, shown)
    if set.shown[id] == shown then return false end
    set.shown[id] = shown
    local button = set[id]
    button.Visible = shown
    button.IgnoreLayoutGroups = not shown
    return true
end

-- Lays a row of tabs out again, from each part's own share (set.row: { { component, share }, ... }). The shares are set
-- first because GUILayoutGroup.Recalculate writes the stretched size over each child's RelativeSize
-- (GUILayoutGroup.cs:207-221, 240-244): a tab shown later would keep the share of a row with fewer tabs. Each label is
-- then fitted from its full size, as AutoScaleHorizontal only ever scales a text down (GUITextBlock.cs:476-480).
local function layout_row(set)
    set.laid_px = set.group.Rect.Width
    for _, part in ipairs(set.row) do part[1].RectTransform.RelativeSize = Vector2(part[2], 1.0) end
    set.group.Recalculate()
    for _, part in ipairs(set.row) do
        if part.is_tab and part[1].Visible then part[1].TextBlock.TextScale = 1.0 end
    end
end

-- The sets of tab buttons of view: its frame's, and its finder's once that has them.
local function tab_sets(view)
    local sets = { view.tab_buttons, }
    if view.finder ~= nil and view.finder.buttons ~= nil then sets[2] = view.finder.buttons end
    return sets
end

-- Lays the rows of tabs out again when their width changed (another resolution), or their labels would keep the smaller
-- size: one read of each row's width per open window per frame.
local function fit_tab_rows(view)
    for _, set in ipairs(tab_sets(view)) do
        if set.laid_px ~= set.group.Rect.Width then layout_row(set) end
    end
    if view.strip ~= nil and view.strip.Visible == true and view.strip_laid_px ~= view.strip_group.Rect.Width then
        strip.layout(view)
    end
end

-- The active menu tab (is_menu == true and not broken), or nil when none loaded or it broke (fallback to full bar).
function strip.active_menu()
    for i = 1, #tabs do
        local tab = tabs[i]
        if tab.is_menu == true and broken[tab.id] == nil then return tab end
    end
    return nil
end

-- Non-menu tabs sorted by menu_order ascending, with tabs lacking a numeric menu_order after them in add order.
-- Cached until M.add_tab adds a tab (or M.install resets).
function strip.ordered_tabs()
    if strip.ordered ~= nil then return strip.ordered end
    local list = {}
    local idx = {}
    local n = 0
    for i = 1, #tabs do
        local tab = tabs[i]
        if tab.is_menu ~= true then
            n = n + 1
            list[n] = tab
            idx[tab] = i
        end
    end
    table.sort(list, function(a, b)
        local oa = type(a.menu_order) == "number" and a.menu_order or math.huge
        local ob = type(b.menu_order) == "number" and b.menu_order or math.huge
        if oa ~= ob then return oa < ob end
        return idx[a] < idx[b]
    end)
    strip.ordered = list
    return list
end

local tab_call

-- What a broken tab shows: greyed with its tooltip, or hidden once its switch is off (is_on; one that raises: greyed).
function strip.broken_state(tab)
    if tab.is_on ~= nil then
        local ok, on = pcall(tab.is_on)
        if ok and on == false then return "hidden", "" end
    end
    return "greyed", broken[tab.id]
end

-- Calls a tab's label function (what: "label", "menu_label" or "strip_label") while live and caches the last good
-- string by tab id; for a broken tab, returns the cached string without calling it.
function strip.cached_label(tab, what)
    local c = strip.labels[tab.id]
    if broken[tab.id] ~= nil then
        return c ~= nil and c[what] or nil
    end
    if tab[what] == nil then return nil end
    local lbl = tab_call(tab, what)
    if type(lbl) == "string" and lbl ~= "" then
        if c == nil then
            c = {}
            strip.labels[tab.id] = c
        end
        c[what] = lbl
        return lbl
    end
    if broken[tab.id] ~= nil and c ~= nil then return c[what] end
    return nil
end

-- Label for a tab on the sub-screen strip: strip_label(), else menu_label(), else label() in capitals.
function strip.label_for(tab)
    local lbl = strip.cached_label(tab, "strip_label")
    if lbl ~= nil then return lbl end
    lbl = strip.cached_label(tab, "menu_label")
    if lbl ~= nil then return lbl end
    lbl = strip.cached_label(tab, "label")
    if lbl ~= nil then return string.upper(lbl) end
    return string.upper(tab.id)
end

-- Lays out the sub-screen strip from each part's share before Recalculate, resetting TextScale to 1.0.
function strip.layout(view)
    local group = view.strip_group
    if group == nil then return end
    view.strip_laid_px = group.Rect.Width
    for _, part in ipairs(view.strip_row) do
        part[1].RectTransform.RelativeSize = Vector2(part[2], 1.0)
    end
    group.Recalculate()
    for _, part in ipairs(view.strip_row) do
        if part.is_btn and part[1].Visible then
            pcall(function() part[1].TextBlock.TextScale = 1.0 end)
        end
    end
end

-- Updates the sub-screen strip's back label, sibling buttons (shown/dimmed/selected/tooltips) and layout.
function strip.update(view)
    if view.strip == nil then return end
    local texts = get_texts()
    local module = tab_by_id[view.tab]
    local back_text = (module ~= nil and module.back_key == true) and texts.strip_back_key or texts.strip_back
    local changed = false
    if view.strip_back_text ~= back_text then
        view.strip_back_text = back_text
        view.strip_back.Text = make_raw_lstring(back_text)
        changed = true
    end
    for _, entry in ipairs(view.strip_buttons) do
        local id = entry.id
        local seen = view.tab_seen[id]
        local state, tip = seen ~= nil and seen.state or "hidden", seen ~= nil and seen.tip or ""
        if broken[id] ~= nil then state, tip = strip.broken_state(tab_by_id[id]) end
        local visible = state ~= "hidden"
        if entry.visible ~= visible then
            entry.visible = visible
            entry.button.Visible = visible
            entry.button.IgnoreLayoutGroups = not visible
            changed = true
        end
        local on = view.tab == id
        entry.button.Selected = on
        entry.button.Enabled = state == "ok"
        if entry.tip ~= tip then
            entry.tip = tip
            entry.button.ToolTip = make_rich_string(tip, false)
        end
        ui.style_switch(entry, on and "on" or (state == "ok" and "ok" or "dim"))
    end
    if changed then try("strip.layout", function() strip.layout(view) end) end
end

-- Shows or hides the strip and the search row on view.root, resetting vertical shares before Recalculate so the header
-- keeps its height and body takes all freed space.
function strip.layout_root(view)
    local menu = strip.active_menu()
    local module = tab_by_id[view.tab]
    local strip_on = menu ~= nil and module ~= nil and module.is_menu ~= true
    local plain = module ~= nil and module.plain == true
    local search_on = not plain
    local search_comp = view.place_row or view.search
    if not search_on then pcall(function() view.search.Deselect() end) end
    view.strip.Visible = strip_on
    view.strip.IgnoreLayoutGroups = not strip_on
    search_comp.Visible = search_on
    search_comp.IgnoreLayoutGroups = not search_on
    if view.place_row ~= nil then view.search.Visible = search_on end
    view.header.RectTransform.RelativeSize = Vector2(1.0, M.HEADER_HEIGHT)
    view.strip.RectTransform.RelativeSize = Vector2(1.0, strip_on and M.STRIP_HEIGHT or 0)
    search_comp.RectTransform.RelativeSize = Vector2(1.0, search_on and M.SEARCH_HEIGHT or 0)
    local body_h = 1.0 - M.HEADER_HEIGHT - (strip_on and M.STRIP_HEIGHT or 0) - (search_on and M.SEARCH_HEIGHT or 0)
    view.body.RectTransform.RelativeSize = Vector2(1.0, body_h)
    view.root_strip_on, view.root_search_on = strip_on, search_on
    view.root.Recalculate()
end

-- Highlights the shown tab's button on both frames. The Item Finder's is greyed when it cannot be shown, with why, and
-- hidden with the FinderTab switch off. When an active menu tab (is_menu) is present, the top bar shows Manifest, Item
-- Finder and the menu tab (highlighted while on the menu or any sub-screen) and hides every other tab module's bar
-- button; if no menu tab loaded or it broke, every non-menu_only tab module's bar button shows as a fallback.
local function update_tab_buttons(view)
    local texts = get_texts()
    local menu = strip.active_menu()
    for _, set in ipairs(tab_sets(view)) do
        set.manifest.Selected = view.tab == M.TAB_MANIFEST
        set.finder.Selected = view.tab == M.TAB_FINDER
        set.finder.Enabled = view.finder_state == "ok"
        set.finder.ToolTip = make_rich_string(texts.finder[view.finder_state] or texts.finder.none, false)
        local changed = show_button(set, "finder", view.finder_state ~= "off")
        for _, tab in ipairs(tabs) do
            local id = tab.id
            local seen = view.tab_seen[id]
            local state, tip = seen.state, seen.tip
            if broken[id] ~= nil then state, tip = strip.broken_state(tab) end
            local button = set[id]
            if button ~= nil then
                local visible
                if menu ~= nil then
                    if tab == menu then
                        button.Selected = view.tab == id or tab_by_id[view.tab] ~= nil
                        visible = state ~= "hidden"
                    else
                        button.Selected = view.tab == id
                        visible = false
                    end
                else
                    button.Selected = view.tab == id
                    visible = tab.is_menu ~= true and state ~= "hidden"
                end
                button.Enabled = state == "ok"
                button.ToolTip = make_rich_string(tip, false)
                if show_button(set, id, visible) then changed = true end
            end
        end
        if changed then try("tabs.layout", function() layout_row(set) end) end
    end
    strip.update(view)
end

-- A tab module's panel shown in place of the Manifest's list while view shows that tab, else the list again. Plain
-- tabs hide the search row and category column (taking no space); non-menu tab modules show the strip under the header.
local function show_panels(view)
    local module = tab_by_id[view.tab]
    local on_module = module ~= nil
    local plain = on_module and module.plain == true
    view.category_column.Visible = not plain
    view.category_column.IgnoreLayoutGroups = plain
    view.category_column.RectTransform.RelativeSize = Vector2(M.CATEGORY_COLUMN_WIDTH, 1.0)
    view.list.Visible = not on_module
    view.list.IgnoreLayoutGroups = on_module
    view.list.RectTransform.RelativeSize = Vector2(1.0 - M.CATEGORY_COLUMN_WIDTH, 1.0)
    for _, tab in ipairs(tabs) do
        local p = view[tab.id]
        if p ~= nil then
            local on = view.tab == tab.id
            p.panel.Visible = on
            p.panel.IgnoreLayoutGroups = not on
            p.panel.RectTransform.RelativeSize = Vector2(tab.plain == true and 1.0 or (1.0 - M.CATEGORY_COLUMN_WIDTH), 1.0)
        end
    end
    strip.layout_root(view)
    view.body.Recalculate()
    strip.update(view)
end

local update_category_buttons
local break_tab
local set_place

-- Calls a tab module's function (the contract's what) under the window's guard: one that throws turns the tab off for
-- this load (break_tab). Nothing for a tab turned off, or one without that (optional) function.
tab_call = function(tab, what, ...)
    local fn = tab[what]
    if fn == nil or broken[tab.id] ~= nil then return nil end
    local ok, a, b, c = pcall(fn, ...)
    if ok then return a, b, c end
    break_tab(tab, what, a)
    return nil
end

-- Shows a tab: the Item Finder's only when the view's finder can be shown (finder_state "ok"), a tab module's only when
-- its state is "ok" and it is not menu_only (its panel built the first time: the contract's build), else the Manifest.
local function show_tab(view, tab)
    local f = view.finder
    if tab == M.TAB_FINDER and (f == nil or view.finder_state ~= "ok") then tab = M.TAB_MANIFEST end
    local module = tab_by_id[tab]
    if module ~= nil and (module.menu_only == true or broken[tab] ~= nil or view.tab_seen[tab].state ~= "ok") then
        tab, module = M.TAB_MANIFEST, nil
    end
    if module ~= nil and view[tab] == nil then
        local panel = tab_call(module, "build", view)
        if type(panel) == "table" and panel.panel ~= nil then
            view[tab] = panel
        else
            if broken[tab] == nil then break_tab(module, "build", "its build gave no panel") end
            tab, module = M.TAB_MANIFEST, nil
        end
    end
    if module == nil and tab ~= M.TAB_FINDER then tab = M.TAB_MANIFEST end
    local was = view.tab
    if was == M.TAB_MANIFEST and tab ~= M.TAB_MANIFEST then
        amounts.commit_view(view, true)
        new_ui.reset_confirm(view)
    end
    view.tab = tab
    -- A tab module only ever sees the submarine's count (the places, at the top of this file).
    if module ~= nil then set_place(M.PLACE_SUB) end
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
    if was ~= tab and (module ~= nil or tab_by_id[was] ~= nil) then
        show_panels(view)
        update_category_buttons(view)
    end
    update_tab_buttons(view)
end

-- A tab module that threw: logged once (its name and the call), turned off for this load (greyed with its unavailable
-- tooltip), its yes/no box closed, and every window on it back on the Manifest; the other tabs keep working. If the
-- menu module breaks, every window falls back to the full top bar and hides the strip.
break_tab = function(tab, what, err)
    if broken[tab.id] ~= nil then return end
    log_error_once(tab.name .. "." .. what, err)
    terminal.disarm(tab.id)
    local ok, tip = pcall(tab.unavailable)
    broken[tab.id] = (ok and type(tip) == "string") and tip or get_texts().tab_unavailable
    tab_status[tab.id] = nil
    if tab.close_box ~= nil then pcall(tab.close_box) end
    local all = {}
    for _, view in pairs(views) do all[#all + 1] = view end
    if hotkey_view ~= nil then all[#all + 1] = hotkey_view end
    for _, view in ipairs(all) do
        if view.tab == tab.id then
            show_tab(view, M.TAB_MANIFEST)
        else
            update_tab_buttons(view)
            if tab.is_menu == true then strip.layout_root(view) end
        end
    end
end

-- A window put away or closed: a tab module it shows is told (on_close), and it goes back to the Manifest.
local function leave_tab(view)
    local module = tab_by_id[view.tab]
    if module ~= nil then tab_call(module, "on_close", view) end
    if view.tab ~= M.TAB_MANIFEST then show_tab(view, M.TAB_MANIFEST) end
end

-- A tab button clicked on either frame.
local function pick_tab(view, tab)
    if view == nil or tab == view.tab then return end
    show_tab(view, tab)
end

-- The tab buttons (style GUITabButton) in a horizontal layout group: Manifest, Item Finder, then each non-menu_only tab
-- module's (its label; with an active menu tab only the menu tab's button is shown, and the rest stay hidden unless
-- the bar falls back); on_pick(tab) handles a click. Each is HEADER_TAB_WIDTH times its label's weight (the label's
-- width at the game's font with a button's padding, ui.button_px, over the mean of all the labels'). A label still too
-- long for its button is scaled down to fit, as the game's own buttons do (GUITextBlock.AutoScaleHorizontal;
-- CampaignMode.cs:386). The buttons go in set by tab id, and in set.row with their shares.
local function add_tab_buttons(set, parent_rt, on_pick)
    local texts = get_texts()
    local specs = { { M.TAB_MANIFEST, texts.tab_manifest, }, { M.TAB_FINDER, texts.tab_finder, }, }
    for _, tab in ipairs(tabs) do
        if tab.menu_only ~= true then
            local label = strip.cached_label(tab, "label")
            specs[#specs + 1] = { tab.id, label or tab.id, }
        end
    end
    local total = 0
    for _, spec in ipairs(specs) do
        spec[3] = ui.button_px(spec[2])
        total = total + spec[3]
    end
    for _, spec in ipairs(specs) do
        local tab = spec[1]
        local weight = total > 0 and spec[3] * #specs / total or 1
        local share = M.HEADER_TAB_WIDTH * weight
        local button = GUI.Button(GUI.RectTransform(Vector2(share, 1.0), parent_rt), make_raw_lstring(spec[2]),
            GUI.Alignment.Center, "GUITabButton")
        button.UserData = "qm_tab:" .. tab
        pcall(function() button.TextBlock.AutoScaleHorizontal = true end)
        button.OnClicked = function()
            try("tab.OnClicked", function() on_pick(tab) end)
            return true
        end
        set[tab] = button
        set.row[#set.row + 1] = { button, share, is_tab = true, }
    end
end

-- A row of tabs in group (a horizontal layout group): the title, the tab buttons, then the close button. The Manifest's
-- header and the finder's row are both built here, so a tab has the same place and size in each. on_pick(tab) and
-- on_close() handle the clicks. Returns the button set: { [tab id] = its button, close, shown, row, group } (and laid_px
-- once laid out, layout_row).
local function build_tab_row(group, on_pick, on_close)
    group.Stretch = true
    local title = GUI.TextBlock(
        GUI.RectTransform(Vector2(M.HEADER_TITLE_WIDTH, 1.0), group.RectTransform),
        make_rich_string(get_texts().title, false),
        nil,
        GUI.Style.SubHeadingFont or GUI.Style.Font,
        GUI.Alignment.CenterLeft
    )
    title.CanBeFocused = false
    local set = { shown = {}, row = { { title, M.HEADER_TITLE_WIDTH, }, }, group = group, }
    add_tab_buttons(set, group.RectTransform, on_pick)
    local close_button = GUI.Button(GUI.RectTransform(Vector2(M.HEADER_CLOSE_WIDTH, 1.0), group.RectTransform),
        make_raw_lstring(""), GUI.Alignment.Center, "GUICancelButton")
    close_button.UserData = "qm_close"
    close_button.OnClicked = function()
        try("close.OnClicked", on_close)
        return true
    end
    set.close = close_button
    set.row[#set.row + 1] = { close_button, M.HEADER_CLOSE_WIDTH, }
    return set
end

local close_view

-- The row of tabs on the finder's frame, as the Manifest's header and in the same place (M.FINDER_TABS_OFFSET), its close
-- button closing the window that shows this finder (f.view); the finder's own mode buttons under it hidden. The finder's
-- own CreateGUI clears its frame's children (MiniMap.cs:223-225), again whenever the frame's size changes
-- (MiniMap.cs:731-733), and a cleared child's Parent is null (RectTransform.ClearChildren, RectTransform.cs:807-813):
-- the kept group is then put back and the new mode buttons hidden, one read a frame.
local function ensure_finder_tabs(f)
    local group = f.group
    if group ~= nil and group.RectTransform.Parent ~= nil then return end
    try("finder.mode_buttons", function() locate.hide_mode_buttons(f.comp) end)
    if group ~= nil then
        group.RectTransform.Parent = f.frame.RectTransform
        return
    end
    group = GUI.LayoutGroup(GUI.RectTransform(Vector2(M.FINDER_TABS_SIZE[1], M.FINDER_TABS_SIZE[2]),
        f.frame.RectTransform, GUI.Anchor.TopRight), true, GUI.Anchor.CenterLeft)
    group.UserData = TABS_TAG
    pcall(function()
        group.RectTransform.RelativeOffset = Vector2(M.FINDER_TABS_OFFSET[1], M.FINDER_TABS_OFFSET[2])
    end)
    f.group = group
    f.buttons = build_tab_row(group, function(tab) pick_tab(f.view, tab) end, function()
        if f.view ~= nil then close_view(f.view) end
    end) -- laid out by the first update_tab_buttons
end

-- The state of a view's Item Finder tab: "off" (the switch), "none" (no tablet, or one without a finder), "away"
-- (the tablet's own-sub rule, locate.is_tablet_finder_allowed) or "ok"; and the finder. Reads nothing when off. The
-- hotkey's window shows the listed place's finder device instead while it counts for ctl (the places at the top of
-- this file; locate.is_fixed_finder_allowed, one that throws logged once and not counted).
local function finder_state(view, finder_on, ctl)
    if not finder_on then return "off", nil end
    if view.is_hotkey and place_device ~= nil then
        local ok, allowed = pcall(locate.is_fixed_finder_allowed, place_device, ctl)
        if not ok then log_error_once("place finder", allowed) end
        if ok and allowed == true then return "ok", get_finder(place_device) end
    end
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
    amounts.commit_view(view, true)
    new_ui.reset_confirm(view)
    pcall(function() view.search.Deselect() end)
    leave_tab(view)
    if view.is_hotkey then
        hotkey_open = false
        -- A place's finder device (finder_state) is let go: its own window may show that finder next, and the closed
        -- window would still write its tab row (break_tab). The next open takes its finder again.
        local f = view.finder
        if f ~= nil and (hotkey_tablet == nil or f.id ~= hotkey_tablet.ID) then
            hide_finder(f)
            view.finder, view.finder_state = nil, nil
        end
        return
    end
    view.closed = true
    view.frame.Visible = false
    if view.is_device then
        -- Deselected, as the game's client deselects (Character.cs:3068-3075): its screen goes with the window, and
        -- selecting it again opens it again. In multiplayer the server is told with the Deselect input; without it the
        -- server's next state would select the device again.
        try("device.deselect", function()
            local ctl = Character ~= nil and Character.Controlled or nil
            local selected = ctl ~= nil and ctl.SelectedItem or nil
            if selected ~= nil and selected.ID == view.item.ID then
                if Game.IsMultiplayer == true then ctl.EmulateInput(InputType.Deselect) end
                ctl.SelectedItem = nil
            end
        end)
    end
end

local function toggle_row(view, pid)
    if view.expanded[pid] then
        amounts.commit_row(view, pid, true)
        view.expanded[pid] = nil
    else
        view.expanded[pid] = true
    end
    view.walk = nil
    render(view)
end

-- Highlights the selected category's button (All's when none is) and disables each category with no row
-- listed, except the selected one, which stays clickable when its category empties. Eleven buttons, no rows read.
-- On a tab module the same for its list (its count).
update_category_buttons = function(view)
    local module = tab_by_id[view.tab]
    if module ~= nil and module.plain == true then return end
    for _, cb in ipairs(view.category_buttons) do
        local selected = cb.flag == view.category
        cb.button.Selected = selected
        if cb.flag ~= nil then
            local listed
            if module ~= nil then
                listed = (tonumber(tab_call(module, "count", cb.flag, view)) or 0) > 0
                -- A count that threw turned the tab off and put the window back on the Manifest, whose buttons that
                -- call set; nothing more to do here.
                if broken[module.id] ~= nil then return end
            else
                local cats = (view.new_on and view.new_only) and new_ui.categories()
                    or (display_categories or row_categories)
                listed = rows ~= nil and cats ~= nil and (cats[cb.flag] or 0) > 0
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
        for _, tab in ipairs(tabs) do
            local p = view[tab.id]
            if p ~= nil and p.list ~= nil then p.list.BarScroll = 0 end
        end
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
    if view.category_column.Visible ~= true then return end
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
        ui.style_icon(button)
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

-- Calls a tab's state(now) and updates its tab_status entry in place (hoisted out of tick: zero closures per frame).
function strip.poll_state(tab, now)
    local state, tip, note = tab_call(tab, "state", now)
    local st = tab_status[tab.id]
    if st == nil then
        st = {}
        tab_status[tab.id] = st
    end
    if broken[tab.id] ~= nil then
        -- Its switch still decides whether its buttons show; a change of it updates them (tab_seen).
        st.state, st.tip = strip.broken_state(tab)
        st.note = nil
        return
    end
    if state ~= "ok" and state ~= "greyed" then state = "hidden" end
    st.state = state
    st.tip = type(tip) == "string" and tip or ""
    st.note = type(note) == "string" and note or nil
end

-- Builds the sub-screen strip (under the header, hidden on Manifest/Outpost/fallback): "< OUTPOST" on the left, a
-- spacer, and one button per non-menu_only tab module in menu_order on the right. Built at STRIP_HEIGHT and hidden
-- afterwards so no label is sized against a zero-height parent.
function strip.build(view)
    local texts = get_texts()
    local c = terminal.colors()
    local font = terminal.mono_font()
    local bar = GUI.Frame(GUI.RectTransform(Vector2(1.0, M.STRIP_HEIGHT), view.root.RectTransform), nil)
    bar.UserData = "qm_strip"
    bar.CanBeFocused = false
    pcall(function()
        bar.Color = c.BACKGROUND
        bar.HoverColor = c.BACKGROUND
    end)
    local group = GUI.LayoutGroup(GUI.RectTransform(Vector2(0.98, 1.0), bar.RectTransform, GUI.Anchor.Center), true,
        GUI.Anchor.CenterLeft)
    group.Stretch = true
    group.RelativeSpacing = 0.01
    group.CanBeFocused = false
    group.UserData = "qm_strip_row"

    local back_px = ui.button_px(texts.strip_back_key, 4)
    local siblings = {}
    local sibling_total = 0
    for _, tab in ipairs(strip.ordered_tabs()) do
        if tab.menu_only ~= true then
            local lbl = strip.label_for(tab)
            local px = ui.button_px(lbl, 4)
            siblings[#siblings + 1] = { tab = tab, label = lbl, px = px, }
            sibling_total = sibling_total + px
        end
    end
    local total_px = math.max(1, back_px + sibling_total)
    local spacer_share = 0.12
    local btns_share = 1.0 - spacer_share

    local back_share = btns_share * (back_px / total_px)
    local back = GUI.Button(GUI.RectTransform(Vector2(back_share, 1.0), group.RectTransform),
        make_raw_lstring(texts.strip_back), GUI.Alignment.CenterLeft, nil)
    back.UserData = "qm_strip:back"
    pcall(function()
        back.TextBlock.Font = font
        back.TextBlock.AutoScaleHorizontal = true
    end)
    ui.style_switch({ button = back, }, "ok")
    back.OnClicked = function()
        try("strip.back", function()
            local menu = strip.active_menu()
            if menu ~= nil then pick_tab(view, menu.id) end
        end)
        return true
    end

    local spacer = GUI.TextBlock(GUI.RectTransform(Vector2(spacer_share, 1.0), group.RectTransform),
        make_rich_string("", false))
    spacer.CanBeFocused = false

    local row = { { back, back_share, is_btn = true, }, { spacer, spacer_share, }, }
    local buttons = {}
    for _, s in ipairs(siblings) do
        local tab = s.tab
        local id = tab.id
        local share = btns_share * (s.px / total_px)
        local btn = GUI.Button(GUI.RectTransform(Vector2(share, 1.0), group.RectTransform),
            make_raw_lstring(s.label), GUI.Alignment.Center, nil)
        btn.UserData = "qm_strip:" .. id
        btn.Visible = false
        btn.IgnoreLayoutGroups = true
        pcall(function()
            btn.TextBlock.Font = font
            btn.TextBlock.AutoScaleHorizontal = true
        end)
        btn.OnClicked = function()
            try("strip.OnClicked", function()
                if btn.Enabled then pick_tab(view, id) end
            end)
            return true
        end
        local entry = { id = id, button = btn, visible = false, mode = nil, tip = nil, }
        buttons[#buttons + 1] = entry
        row[#row + 1] = { btn, share, is_btn = true, }
    end

    bar.Visible = false
    bar.IgnoreLayoutGroups = true
    view.strip = bar
    view.strip_group = group
    view.strip_back = back
    view.strip_back_text = texts.strip_back
    view.strip_buttons = buttons
    view.strip_row = row
    view.strip_laid_px = nil
end

-- view: { item (nil for the hotkey's window), frame, root, header, strip, strip_group, strip_back, strip_back_text,
-- strip_buttons, strip_row, strip_laid_px, root_strip_on, root_search_on, list, search, body, close_button, tab_buttons
-- (build_tab_row's set), tab (M.TAB_MANIFEST, M.TAB_FINDER or a tab module's id), finder (the finder of its tablet,
-- get_finder), finder_state (finder_state's), [tab id] (a tab module's panel, its build's, once built), tab_seen =
-- { [tab id] = { state, tip, note } } (a tab module's state as its buttons show it), locate_on (the rows were built
-- with Locate buttons), pins_on, amounts_on (with stars, with room for desired amounts), amounts_left (not shown, and a
-- number being typed in it already saved), place_row (the search row, once built: build_search_row), place_buttons,
-- place_modes, place_ids, new_on (New can be used), new_only (New is on), new_btn, mark_all_btn, mark_all_confirm_until
-- (Sure? shows until then), search_row_state (what the search row was last written for), rendered_rows (the count the
-- list shows), query, expanded = { [pid] }, category (the selected category's flag, nil for All), category_column,
-- category_buttons = { { flag, button } }, column_width, column_height (the column's size the buttons were sized for),
-- closed, is_hotkey, is_device, suppressed, look (ui.look_version it was built with), entries = { [pid] = cached row },
-- placeholders = { [tag] = block }, note (the partial-count note's block), layout (what the list holds, in order),
-- layout_full (the layout came from a finished walk and shows rows), width, walk (the redraw in progress), dirty (a
-- redraw is left to finish), rendered_version, rendered_query, rendered_state, rendered_category, rendered_locate
-- (locate.version), rendered_pins (item_prefs.version), rendered_new_ver (new_items.version), rendered_new_only,
-- rendered_new_counting (what the redraw in progress, or the last one, was for) }.
local function build_view(item, frame)
    remove_stale_roots(frame)
    ui.measure_look()
    -- A new frame can come from a language change: a 0 row's name is looked up again.
    try("pins.forget_prefabs", item_prefs.forget_prefabs)
    local view = {
        item = item,
        frame = frame,
        query = "",
        expanded = {},
        category = nil,
        closed = false,
        is_hotkey = false,
        look = ui.look_version(),
        tab = M.TAB_MANIFEST,
        finder = nil,
        finder_state = nil,
        tab_seen = {},
        locate_on = true,
        pins_on = true,
        amounts_on = true,
        new_on = new_ui.is_on(),
        new_only = false,
        mark_all_confirm_until = nil,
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
        rendered_pins = nil,
        rendered_new_ver = nil,
        rendered_new_only = nil,
        rendered_new_counting = nil,
        rendered_rows = nil,
        search_row_state = nil,
    }

    local root = GUI.LayoutGroup(GUI.RectTransform(Vector2(M.ROOT_SIZE[1], M.ROOT_SIZE[2]), frame.RectTransform,
        GUI.Anchor.Center), false)
    for _, tab in ipairs(tabs) do view.tab_seen[tab.id] = { state = "hidden", tip = "", note = nil, } end

    root.UserData = ROOT_TAG
    root.RelativeSpacing = 0.015
    root.Stretch = true
    view.root = root

    local header = GUI.LayoutGroup(GUI.RectTransform(Vector2(1.0, M.HEADER_HEIGHT), root.RectTransform), true,
        GUI.Anchor.CenterLeft)
    view.header = header
    view.tab_buttons = build_tab_row(header, function(tab) pick_tab(view, tab) end, function() close_view(view) end)
    view.close_button = view.tab_buttons.close

    strip.build(view)

    local search = make_search_box(GUI.RectTransform(Vector2(1.0, M.SEARCH_HEIGHT), root.RectTransform))
    search.UserData = "qm_search"
    ui.style_box(search)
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

    view.list = ui.list(body.RectTransform, Vector2(1.0 - M.CATEGORY_COLUMN_WIDTH, 1.0), "qm_list")

    strip.layout_root(view)
    body.Recalculate()
    -- Sized from the column once the layout has its height.
    add_category_buttons(view)
    frame.Visible = true
    -- A held tablet's game draws its finder's frame too: hidden until the Item Finder tab shows it.
    if item ~= nil then hide_finder(get_finder(item)) end
    update_tab_buttons(view)
    return view
end

local set_text = ui.set_text
local fit_of = ui.fit_of
local show_cut = ui.show_cut
local set_fit = ui.set_fit

-- The row's header split: the one the finishing work wrote (manifest.new_finish with names), else made here.
-- words: the condition states' words.
local function row_split(row, names, words)
    if row.split_text ~= nil then return row.split_text end
    return manifest.row_split_text(row, names, words)
end

-- Locate buttons ------------------------------------------------------------------------------------------
-- A row's last column before the star: a button (the status monitor's own Item Finder mode button) that runs the game's
-- Item Finder search for the row's item type (locate.lua), on the window's own tablet finder first. With the LocateButton
-- switch off the rows have no such column and the split takes its width.

-- The split's share of a row, with and without the Locate and Pin columns (whose widths it gives up).
local SPLIT_WIDTH, LOCATE_WIDTH, PIN_WIDTH = 0.34, 0.10, 0.05

-- Desired amounts (the number line on each expanded row, and the row's total column) ----------------------

amounts.NAME_WIDTH, amounts.TOTAL_WIDTH, amounts.TOTAL_EXTRA = 0.37, 0.08, 0.03

function amounts.sanitize(raw)
    if type(raw) ~= "string" then return "" end
    return raw:gsub("%D", ""):sub(1, 4)
end

-- Parses a text box string as a desired amount: "" -> (nil, true); 1 to 4 digits in 0..9999 -> (n, true);
-- anything else -> (nil, false).
function amounts.parse(value)
    if type(value) ~= "string" then return nil, false end
    if value == "" then return nil, true end
    if not value:match("^%d+$") or #value > 4 then return nil, false end
    local n = tonumber(value)
    if n == nil or n < item_prefs.MIN_AMOUNT or n > item_prefs.MAX_AMOUNT then return nil, false end
    return n, true
end

function amounts.text_for(value)
    return value ~= nil and tostring(value) or ""
end

-- Setting GUITextBox.Text moves the caret to the end (GUITextBox.cs:315): write only when it differs.
function amounts.set_box_text(box, value)
    if box.Text ~= value then box.Text = value end
end

-- Lets go of the box: the keyboard given back, and nothing left for the poll to save.
function amounts.release(al)
    if al.box.Selected == true then pcall(function() al.box.Deselect() end) end
    al.was_selected = false
end

function amounts.commit_value(al, pid, value)
    local ok, saved, capped = pcall(item_prefs.set_amount, pid, value)
    if not ok then
        log_error_once("amounts.set", saved)
        amounts.set_box_text(al.box, amounts.text_for(amounts.get(pid)))
        al.was_selected = false
        return
    end
    if capped then
        ui.say(ui.fill(get_texts().desired_cap, item_prefs.MAX_AMOUNTS), M.MESSAGE_COLOR)
        amounts.set_box_text(al.box, amounts.text_for(amounts.get(pid)))
    else
        amounts.set_box_text(al.box, amounts.text_for(saved))
    end
    al.was_selected = false
end

function amounts.commit_box(al, pid, text_override)
    local raw = text_override ~= nil and text_override or al.box.Text
    local value, valid = amounts.parse(raw)
    if not valid then
        amounts.set_box_text(al.box, amounts.text_for(amounts.get(pid)))
        al.was_selected = false
        return
    end
    amounts.commit_value(al, pid, value)
end

-- Starts from what the box currently shows (so clicking -/+ while typing uses the typed digits and focus loss
-- before or after does not undo it or save twice). + on none gives 1; - stops at 0 (on none stays none: a number just
-- blanked is cleared, as leaving the blank box does).
function amounts.step(al, pid, delta)
    local base, valid = amounts.parse(al.box.Text)
    if not valid then base = amounts.get(pid) end
    local next_val
    if delta > 0 then
        next_val = base == nil and 1 or math.min(item_prefs.MAX_AMOUNT, base + delta)
    else
        next_val = base ~= nil and math.max(item_prefs.MIN_AMOUNT, base + delta) or nil
    end
    amounts.commit_value(al, pid, next_val)
    amounts.release(al)
end

function amounts.clear(al, pid)
    amounts.commit_value(al, pid, nil)
    amounts.release(al)
end

function amounts.sync_box(entry, pid)
    local al = entry.amount_line
    if type(al) ~= "table" then return end
    if al.was_selected or al.box.Selected == true then return end
    amounts.set_box_text(al.box, amounts.text_for(amounts.get(pid)))
end

function amounts.commit_row(view, pid, commit_valid)
    if view == nil or view.entries == nil then return end
    local entry = view.entries[pid]
    local al = entry ~= nil and entry.amount_line or nil
    if type(al) ~= "table" then return end
    if al.was_selected or al.box.Selected == true then
        if commit_valid then
            try("amounts.commit", function() amounts.commit_box(al, pid) end)
        end
        amounts.release(al)
    end
end

function amounts.commit_view(view, commit_valid)
    if view == nil or view.expanded == nil then return end
    for pid in pairs(view.expanded) do
        amounts.commit_row(view, pid, commit_valid)
    end
end

-- A window that is no longer shown: a number being typed is saved, once until it is shown again (tick).
function amounts.leave_view(view)
    if view.amounts_left then return end
    view.amounts_left = true
    amounts.commit_view(view, true)
end

-- Polls only expanded rows' boxes in an open Manifest window: strips non-digits / >4 chars while typing and commits
-- when it loses the keyboard: GUITextBox.Selected (GUITextBox.cs:128) drops, or the box is no longer drawn (scrolled
-- away, or its row left the list), when the game takes the keyboard from it (GUI.cs:781) but it stays Selected.
function amounts.poll(view)
    for pid in pairs(view.expanded) do
        local entry = view.entries[pid]
        local al = entry ~= nil and entry.amount_line or nil
        if type(al) == "table" then
            local sel = al.box.Selected == true
            if sel and al.was_selected and GUI.KeyboardDispatcher.Subscriber == nil then
                amounts.commit_row(view, pid, true)
            elseif sel then
                local raw = al.box.Text
                if type(raw) ~= "string" then raw = "" end
                local clean = amounts.sanitize(raw)
                if clean ~= raw then al.box.Text = clean end
                al.was_selected = true
            elseif al.was_selected then
                al.was_selected = false
                amounts.commit_box(al, pid)
            end
        end
    end
end

-- The text colours a block has when built (every state's), kept to give back when it stops being short; nil when they
-- cannot be read.
function amounts.text_colors(block)
    local ok, def = pcall(function()
        return {
            text = block.TextColor,
            hover = block.HoverTextColor,
            pressed = block.PressedTextColor,
            selected = block.SelectedTextColor,
            hover_selected = block.HoverSelectedTextColor,
            disabled = block.DisabledTextColor,
        }
    end)
    return ok and def or nil
end

-- Orange while short, else the colours text_colors kept (def; nil leaves the block as it is). Shared with the Buy tab's
-- aboard column, which shows a short type as the Manifest's total column does.
function amounts.apply_color(block, def, short)
    if short then
        pcall(function()
            -- GUIStyle.Orange (GUIStyle.cs:272); OverrideTextColor + pressed/hover-selected so button hover keeps it
            -- (GUITextBlock.cs:277-345, 538-544).
            local c = Color(M.SHORT_COLOR[1], M.SHORT_COLOR[2], M.SHORT_COLOR[3], M.SHORT_COLOR[4])
            block.OverrideTextColor(c)
            block.PressedTextColor = c
            block.HoverSelectedTextColor = c
        end)
    elseif def ~= nil then
        pcall(function()
            block.TextColor = def.text
            block.HoverTextColor = def.hover
            block.PressedTextColor = def.pressed
            block.SelectedTextColor = def.selected
            block.HoverSelectedTextColor = def.hover_selected
            block.DisabledTextColor = def.disabled
        end)
    end
end

-- A row's colours, written only when they change: its total orange while short, a 0 row (entry.empty_row) dim, else
-- green.
function amounts.show_colors(entry, short)
    local dim = entry.empty_row == true
    if entry.shown_dim ~= dim then
        for _, block in ipairs({ entry.marker, entry.name_block, entry.split_block, }) do
            ui.paint(block, dim and "DIM" or "GREEN")
        end
    end
    if entry.shown_dim ~= dim or entry.total_short ~= short then
        amounts.apply_color(entry.total_block, entry.total_default_colors, short)
        if dim and not short then ui.paint(entry.total_block, "DIM") end
    end
    entry.shown_dim, entry.total_short = dim, short
end

-- Numbers are what the player wants aboard: with another place listed (the outpost) its rows show plain totals, no
-- number line and no 0 rows from numbers.
function amounts.shown(on)
    return on == true and place_id == M.PLACE_SUB
end

-- Brings a row's total column to plain total or usable/desired (orange while short, tooltip when empty copies exist).
function amounts.show_total(view, entry, pid, texts)
    local desired = amounts.shown(view.amounts_on) and amounts.get(pid) or nil
    local empty = entry.row_empty or 0
    -- The rule the Buy tab's aboard column shares (item_prefs.have_text).
    local value, short = item_prefs.have_text(entry.row_total, empty, desired)
    local tip = (desired ~= nil and empty > 0) and ui.fill(texts.desired_empty, empty) or nil
    ui.set_scaled(entry, "total_text", entry.total_block, value)
    amounts.show_colors(entry, short)
    if entry.total_tip ~= tip then
        if tip ~= nil then
            entry.total_block.ToolTip = make_rich_string(tip, false)
            entry.total_block.CanBeFocused = true
        else
            entry.total_block.ToolTip = make_rich_string("", false)
            entry.total_block.CanBeFocused = false
        end
        entry.total_tip = tip
    end
end

-- Every holder of the row is a crew member: the game's search skips character inventories (MiniMap.cs:991).
local function is_crew_only(row)
    for _, line in ipairs(row.holders) do
        if line.kind ~= manifest.HOLDER_CREW then return false end
    end
    return true
end

-- Brings a row's Locate button to its state (locate.row_state), writing only when the state changed. A 0 row (no
-- copies aboard) disables Locate while still allowing an active search to be cleared.
local function show_locate(entry, pid, texts)
    if entry.locate_button == nil then return end
    local state
    if entry.empty_row then
        state = locate.row_state(pid, false)
        if state == "ready" then state = "empty" end
    else
        state = locate.row_state(pid, entry.crew_only)
    end
    if entry.locate_state == state then return end
    locate.apply(entry.locate_button, state, texts.locate[state])
    entry.locate_state = state
end

-- Brings a row's pin star button to its pinned state, writing only when it changed.
local function show_pin(entry, pid, texts)
    if entry.pin_button == nil then return end
    local pinned = is_pinned(pid)
    if entry.pin_state == pinned then return end
    try("pins.show", function()
        entry.pin_button.Selected = pinned
        entry.pin_button.ToolTip = make_rich_string(pinned and texts.unpin or texts.pin, false)
    end)
    entry.pin_state = pinned
end

-- The mouse is on a child button of the row (Locate or Pin): GUIButton.Update clicks a button whenever GUI.IsMouseOn
-- counts it, which a click on a child button also does (GUI.cs:912-921), so the row leaves the click to the button.
local function is_on_button(button)
    if button == nil then return false end
    local ok, on = pcall(function() return GUI.IsMouseOn(button) end)
    return ok and on == true
end

local function is_on_row_button(entry)
    return is_on_button(entry.locate_button) or is_on_button(entry.pin_button)
end

-- Builds a row's header (a button that expands it) and returns its cache entry.
local function add_row(view, row, names, width, texts)
    local content = view.list.Content
    local entry = {}
    local button = GUI.Button(
        GUI.RectTransform(Point(width, row_height()), content.RectTransform),
        make_raw_lstring(""),
        GUI.Alignment.Left,
        nil
    )
    ui.style_row(button)
    -- Out of the list until the redraw places it (render): at once, so a build that throws leaves nothing behind.
    button.RectTransform.Parent = nil
    button.UserData = "qm_row:" .. row.pid
    local pid = row.pid
    button.OnClicked = function()
        if is_on_row_button(entry) then return true end
        try("row.OnClicked", function() toggle_row(view, pid) end)
        return true
    end
    entry.button = button

    local layout = GUI.LayoutGroup(GUI.RectTransform(Vector2(1.0, 1.0), button.RectTransform), true, GUI.Anchor.CenterLeft)
    layout.Stretch = true
    layout.RelativeSpacing = 0.01
    layout.CanBeFocused = false

    entry.marker_text = view.expanded[pid] and "-" or "+"
    entry.marker = ui.text_block(layout.RectTransform, Vector2(0.04, 1.0), entry.marker_text, "qm_marker",
        GUI.Alignment.Center, true)

    if row.icon ~= nil then
        pcall(function()
            local image = GUI.Image(GUI.RectTransform(Vector2(ROW_ICON_SIZE[1], ROW_ICON_SIZE[2]), layout.RectTransform),
                row.icon, true)
            image.CanBeFocused = false
        end)
    end

    -- The name and the split are written once the layout has sized them, cut to fit (set_fit).
    local name_width = amounts.NAME_WIDTH - (view.amounts_on and amounts.TOTAL_EXTRA or 0)
    local name_block = ui.block(layout, name_width, "qm_name", nil, true)
    entry.name_block = name_block

    local total_width = amounts.TOTAL_WIDTH + (view.amounts_on and amounts.TOTAL_EXTRA or 0)
    local total_block = ui.block(layout, total_width, "qm_total", GUI.Alignment.CenterRight, true)
    pcall(function() total_block.AutoScaleHorizontal = true end)
    entry.total_default_colors = amounts.text_colors(total_block)
    entry.total_block = total_block
    entry.row_total = row.total
    entry.row_empty = manifest.empty_count(row)
    entry.total_short = false
    entry.total_tip = nil
    entry.shown_row = row

    if view.new_on then
        local new_block = ui.block(layout, M.NEW_BADGE_WIDTH, "qm_new_badge", GUI.Alignment.CenterLeft, true)
        pcall(function() new_block.AutoScaleHorizontal = true end)
        entry.new_block = new_block
        entry.new_text = ""
    end

    local split_width = SPLIT_WIDTH + (view.locate_on and 0 or LOCATE_WIDTH) - (view.pins_on and PIN_WIDTH or 0)
        - (view.new_on and M.NEW_BADGE_WIDTH or 0)
    local split_block = ui.block(layout, split_width, "qm_split")
    entry.split_block = split_block

    entry.prefab = row.prefab
    entry.empty_row = row.total == 0
    entry.shown_dim = false
    amounts.show_total(view, entry, pid, texts)
    new_ui.show_badge(view, entry, row)
    entry.crew_only = not entry.empty_row and is_crew_only(row)
    if view.locate_on then
        -- Its width taken from the split's; the style's sprite (102x48, maintainaspectratio) fits about 0.1 of a row.
        local locate_button = GUI.Button(GUI.RectTransform(Vector2(LOCATE_WIDTH, 0.9), layout.RectTransform),
            make_raw_lstring(""), GUI.Alignment.Center, "StatusMonitorButton.ItemFinder")
        locate_button.UserData = "qm_locate"
        ui.style_action_icon(locate_button)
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
    if view.pins_on then
        -- Star button after Locate (Content/UI/style.xml GUIServerListFavoriteTickBox: star sprite, grey, green when
        -- Selected, maintainaspectratio); its width taken from the split's.
        local pin_button = try("pins.button", function()
            local btn = GUI.Button(GUI.RectTransform(Vector2(PIN_WIDTH, 0.9), layout.RectTransform),
                make_raw_lstring(""), GUI.Alignment.Center, "GUIServerListFavoriteTickBox")
            btn.UserData = "qm_pin"
            ui.style_icon(btn)
            btn.OnClicked = function()
                try("pin.OnClicked", function()
                    local _, capped = item_prefs.toggle_pin(pid)
                    if capped then
                        ui.say(ui.fill(get_texts().pin_cap, item_prefs.MAX_PINS), M.MESSAGE_COLOR)
                    end
                end)
                return true
            end
            return btn
        end)
        entry.pin_button = pin_button
        show_pin(entry, pid, texts)
    end

    entry.row_sig = row.sig
    layout.Recalculate()
    set_fit(entry, "name_text", name_block, fit_of(name_block), row.name)
    entry.split_fit = fit_of(split_block)
    set_fit(entry, "split_text", split_block, entry.split_fit, row_split(row, names, texts.conditions))
    return entry
end

-- Brings a built row's header up to date, writing only the texts that changed; a row whose signature
-- (manifest.finish_step) is unchanged only has its marker, total, amount box, Locate button and pin star checked.
local function update_row(view, entry, row, names, texts)
    set_text(entry, "marker_text", entry.marker, view.expanded[row.pid] and "-" or "+")
    if row.sig == nil or entry.row_sig ~= row.sig then
        entry.row_total = row.total
        entry.row_empty = manifest.empty_count(row)
        set_fit(entry, "split_text", entry.split_block, entry.split_fit, row_split(row, names, texts.conditions))
        entry.empty_row = row.total == 0
        entry.crew_only = not entry.empty_row and is_crew_only(row)
        entry.row_sig = row.sig
    end
    entry.shown_row = row
    amounts.show_total(view, entry, row.pid, texts)
    new_ui.show_badge(view, entry, row)
    amounts.sync_box(entry, row.pid)
    entry.prefab = row.prefab
    show_locate(entry, row.pid, texts)
    show_pin(entry, row.pid, texts)
end

-- An expanded row's first line (above its holders): Desired amount label with tooltip, text box (0..9999), -, +,
-- Clear. Kept on entry.amount_line apart from entry.holder_lines so counts/holder updates never rebuild it.
function amounts.add_line(view, pid, texts, width)
    return try("amounts.line", function()
        local content = view.list.Content
        local layout = GUI.LayoutGroup(GUI.RectTransform(Point(width, line_height()), content.RectTransform), true,
            GUI.Anchor.CenterLeft)
        layout.RectTransform.Parent = nil
        layout.Stretch = true
        layout.RelativeSpacing = 0.01
        layout.CanBeFocused = false
        layout.UserData = "qm_amount_line:" .. pid

        ui.block(layout, 0.08, nil)
        local label = ui.text_block(layout.RectTransform, Vector2(0.28, 1.0), texts.desired_label, "qm_amount_label")
        label.CanBeFocused = true -- required for tooltip on hover (GUI.MouseOn)
        label.ToolTip = make_rich_string(texts.desired_tooltip, false)
        pcall(function() label.AutoScaleHorizontal = true end)

        local initial = amounts.text_for(amounts.get(pid))
        local box = GUI.TextBox(GUI.RectTransform(Vector2(0.14, 0.9), layout.RectTransform), initial)
        box.UserData = "qm_amount_box"
        ui.style_box(box)
        -- GUITextBox.MaxTextLength (GUITextBox.cs:163-178); per-frame polling also enforces 4 digits.
        pcall(function() box.MaxTextLength = 4 end)

        local al = { comp = layout, label = label, box = box, was_selected = false, }
        -- GUITextBox.OnEnterPressed (GUITextBox.cs:56, 589; LuaConverters.cs:192-197): commits and deselects.
        box.OnEnterPressed = function(_, text_val)
            try("amounts.enter", function()
                amounts.commit_box(al, pid, text_val)
                pcall(function() box.Deselect() end)
            end)
            return true
        end

        al.less = ui.button(layout, 0.07, "-", "qm_amount_less", function() amounts.step(al, pid, -1) end, try)
        al.more = ui.button(layout, 0.07, "+", "qm_amount_more", function() amounts.step(al, pid, 1) end, try)
        al.clear = ui.button(layout, 0.14, texts.desired_clear, "qm_amount_clear", function() amounts.clear(al, pid) end,
            try)

        ui.block(layout, 0.22, nil)
        layout.Recalculate()
        return al
    end)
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
    ui.block(layout, 0.08, nil)
    -- Written once the layout has sized them, cut to fit; a line is built again when it changes (walk_row).
    local name_block = ui.block(layout, 0.47, "qm_holder_name")
    local detail_block = ui.block(layout, 0.45, "qm_holder_detail")
    layout.Recalculate()
    show_cut(name_block, fit_of(name_block), label, false)
    show_cut(detail_block, fit_of(detail_block), detail, false)
    return layout
end

-- The text shown when no row is: "qm_failed" when the first count failed, "qm_scanning" while it runs or, in the New
-- view, the opening count does, "qm_new_empty" when the New view has nothing new, else "qm_empty".
local function placeholder(view, tag, message, width)
    return ui.placeholder(view, tag, message, width)
end

-- The note above the rows when the count left out items that could not be read ("qm_partial").
local function partial_note(view, count, width)
    return ui.note(view, ui.fill(get_texts().partial, count), width)
end

local apply_layout = ui.apply_layout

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
    local row_new = view.new_on and new_ui.row_new(row) or 0
    local with_new_line = row_new > 0
    if with_new_line then
        if entry.new_line == nil then
            if walk.built >= M.ROWS_PER_FRAME then return false end
            entry.new_line = new_ui.add_line(view, row.pid, texts, width) or false
            walk.built = walk.built + 1
        end
        new_ui.sync_line(entry, row_new, texts)
    end
    local with_line = amounts.shown(view.amounts_on)
    if with_line and entry.amount_line == nil then
        if walk.built >= M.ROWS_PER_FRAME then return false end
        entry.amount_line = amounts.add_line(view, row.pid, texts, width) or false
        walk.built = walk.built + 1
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
    with_new_line = with_new_line and type(entry.new_line) == "table"
    if with_new_line then
        walk.placed[#walk.placed + 1] = entry.new_line.comp
    end
    with_line = with_line and type(entry.amount_line) == "table"
    if with_line then
        walk.placed[#walk.placed + 1] = entry.amount_line.comp
    end
    for _, line_block in ipairs(entry.holder_lines) do
        walk.placed[#walk.placed + 1] = line_block
    end
    walk.keys[#walk.keys + 1] = row.pid .. "\1" .. (with_new_line and "1" or "0") .. "\1"
        .. (with_line and "1" or "0") .. "\1" .. sig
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
        amounts.commit_view(view, true)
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
        ensure_display(view.pins_on, amounts.shown(view.amounts_on))
        local new_only = view.new_on == true and view.new_only == true
        local new_counting = new_only and new_ui.is_counting()
        walk = {
            next = 1, shown = 0, placed = {}, keys = {},
            q = manifest.query_key(view.query), cat = view.category,
            new_only = new_only, new_counting = new_counting, any_new = false,
            source_rows = rows,
        }
        view.walk = walk
        -- Dirty until the walk is done, so a walk that throws part way goes on next frame.
        view.dirty = true
        view.rendered_version = rows_version
        view.rendered_query = view.query
        view.rendered_state = list_state()
        view.rendered_category = view.category
        view.rendered_locate = view.locate_on and locate.version() or 0
        view.rendered_pins = (view.pins_on or view.amounts_on) and prefs_version() or 0
        view.rendered_new_ver = view.new_on and new_ui.version() or 0
        view.rendered_new_only = new_only
        view.rendered_new_counting = new_counting
        update_category_buttons(view)
    end
    walk.built = 0
    local texts = get_texts()
    local names = get_quality_names()
    local list_rows = display_rows or rows or {}
    if walk.new_counting then
        walk.next = #list_rows + 1
    end
    local walked = 0
    while walk.next <= #list_rows do
        if walked >= M.WALK_PER_FRAME then break end
        walked = walked + 1
        local row = list_rows[walk.next]
        local ok_new = not walk.new_only or (row.total > 0 and new_ui.row_new(row) > 0)
        if walk.new_only and ok_new then walk.any_new = true end
        if ok_new and manifest.matches_key(row, walk.q) and manifest.matches_category(row, walk.cat) then
            if not walk_row(view, walk, row, names, texts) then break end
            walk.shown = walk.shown + 1
        end
        walk.next = walk.next + 1
    end
    if walk.next <= #list_rows then
        view.dirty = true
        if not view.layout_full and #walk.placed > 0 then
            apply_layout(view, walk.placed, table.concat(walk.keys, "\n"))
            view.rendered_rows = walk.source_rows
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
        if state == "failed" then
            tag, message = "qm_failed", texts.failed
        elseif state == "scanning" or walk.new_counting then
            tag, message = "qm_scanning", texts.scanning
        elseif walk.new_only and not walk.any_new then
            tag, message = "qm_new_empty", texts.new_empty
        end
        placed[#placed + 1] = placeholder(view, tag, message, width)
        keys[#keys + 1] = "\2" .. tag
    end
    apply_layout(view, placed, table.concat(keys, "\n"))
    view.rendered_rows = walk.source_rows
    view.layout_full = walk.shown > 0
    view.walk = nil
    view.dirty = false
end

-- Places ----------------------------------------------------------------------------------------------
-- The place the Manifest lists (the places at the top of this file).

-- Calls a place's function (what) under the window's guard: one that throws is logged once and hidden for this load.
local function place_call(place, what, ...)
    if broken_places[place.id] then return nil end
    local ok, value = pcall(place[what], ...)
    if ok then return value end
    broken_places[place.id] = true
    log_error_once("place " .. place.id .. "." .. what, value)
    return nil
end

-- Every window built (the held tablets', the devices' and the hotkey's).
local function all_views()
    local all = {}
    for _, view in pairs(views) do all[#all + 1] = view end
    if hotkey_view ~= nil then all[#all + 1] = hotkey_view end
    return all
end

-- Lists the place id (M.PLACE_SUB or an added place's): the pass in flight and the rows shown are dropped ("Counting..."
-- until the new place's count), a count request too when leaving the submarine, the new place is counted at once, every
-- window's list is scrolled to the top, and Locate is told the place's sub. Nothing when it is listed already.
set_place = function(id)
    if id == place_id then return end
    place_id = id
    local st = place_status[id]
    place_sub = st ~= nil and st.sub or nil
    if id ~= M.PLACE_SUB then drop_count_request() end
    place_recount = id == M.PLACE_SUB
    pass = nil
    stats = nil
    rows = nil
    rows_by_pid = nil
    row_categories = nil
    clear_display()
    rows_skipped = 0
    count_failed = false
    rows_version = rows_version + 1
    last_scan = nil
    places_version = places_version + 1
    for _, view in ipairs(all_views()) do
        view.list.BarScroll = 0
        view.rendered_rows = nil
    end
    try("Locate.place", function() locate.set_place(place_sub) end)
    update_place_device()
end

-- A switch button clicked: the place listed when it is "ok" (the submarine always).
local function pick_place(id)
    if id ~= M.PLACE_SUB then
        local st = place_status[id]
        if st == nil or not st.ok then return end
    end
    set_place(id)
end

-- Ensures every registered place (and Submarine) has a switch button in view.place_row.
function new_ui.ensure_place_buttons(view)
    local row = view.place_row
    local buttons = view.place_buttons
    local modes = view.place_modes
    local ids = view.place_ids
    local function add_one(id, label)
        if buttons[id] ~= nil then return end
        local entry = ui.switch_button(row.RectTransform, M.PLACE_BUTTON_WIDTH, label, "qm_place:" .. id)
        local button = entry.button
        button.OnClicked = function()
            try("place.OnClicked", function() pick_place(id) end)
            return true
        end
        button.Visible = false
        button.IgnoreLayoutGroups = true
        buttons.shown[id] = false
        buttons[id], modes[id] = button, entry
        ids[#ids + 1] = id
    end
    add_one(M.PLACE_SUB, get_texts().place_sub)
    for _, place in ipairs(places) do
        if buttons[place.id] == nil then
            local label = place_call(place, "label")
            add_one(place.id, type(label) == "string" and label or place.id)
        end
    end
end

-- Builds the Manifest search row once (the first time a place is "ok" or the New switch is shown): moves view.search
-- into a horizontal layout group in its place, followed by New, Mark all seen (visible only while New is on) and the
-- place switch buttons (Submarine | <place>, visible only while a place is "ok").
function new_ui.build_search_row(view)
    local root = view.root
    local texts = get_texts()
    local row = GUI.LayoutGroup(GUI.RectTransform(Vector2(1.0, M.SEARCH_HEIGHT), root.RectTransform), true,
        GUI.Anchor.CenterLeft)
    row.UserData = "qm_search_row"
    row.Stretch = true
    row.RelativeSpacing = M.PLACE_SPACING
    row.RectTransform.RepositionChildInHierarchy(root.RectTransform.GetChildIndex(view.search.RectTransform))
    local search_rt = view.search.RectTransform
    search_rt.Parent = row.RectTransform
    -- The root's layout placed the box down the window (its vertical offsets), and a horizontal row keeps a child's
    -- vertical offsets (GUILayoutGroup.cs:209-212): without this the box is drawn a row too low, behind the list.
    search_rt.RelativeOffset = Vector2(0, 0)
    search_rt.AbsoluteOffset = Point(0, 0)

    local new_btn = ui.switch_button(row.RectTransform, M.NEW_BUTTON_WIDTH, texts.new_button, "qm_new")
    new_btn.button.ToolTip = make_rich_string(texts.new_tooltip, false)
    new_btn.button.Visible = false
    new_btn.button.IgnoreLayoutGroups = true
    new_btn.button.OnClicked = function()
        try("new.OnClicked", function()
            view.new_only = not view.new_only
            view.mark_all_confirm_until = nil
            view.list.BarScroll = 0
            new_ui.update_search_row(view, get_time())
        end)
        return true
    end

    local mark_btn = ui.switch_button(row.RectTransform, M.MARK_ALL_WIDTH, texts.mark_all, "qm_mark_all")
    mark_btn.button.ToolTip = make_rich_string(texts.mark_all_tooltip, false)
    mark_btn.button.Visible = false
    mark_btn.button.IgnoreLayoutGroups = true
    mark_btn.label_text = texts.mark_all
    mark_btn.button.OnClicked = function()
        try("mark_all.OnClicked", function()
            local now = get_time()
            if not new_ui.can_mark_all(view) then
                view.mark_all_confirm_until = nil
            elseif view.mark_all_confirm_until ~= nil and now < view.mark_all_confirm_until then
                view.mark_all_confirm_until = nil
                new_items.mark_all_seen(view.rendered_rows)
            else
                view.mark_all_confirm_until = now + M.MARK_ALL_CONFIRM_SECONDS
            end
            new_ui.update_search_row(view, now)
        end)
        return true
    end

    view.new_btn = new_btn
    view.mark_all_btn = mark_btn
    view.place_row = row
    view.place_buttons = { shown = {}, }
    view.place_modes = {}
    view.place_ids = {}
    new_ui.ensure_place_buttons(view)
end

-- Whether Mark all seen has something to mark: the New view's rows are on screen and the opening count has ended.
function new_ui.can_mark_all(view)
    return view.new_on == true and view.new_only == true and view.rendered_rows ~= nil and not new_ui.is_counting()
end

-- The one owner of the Manifest search row's buttons and child widths (strip.layout_root shows or hides the row itself):
-- covers no places, places shown (Submarine | Outpost), and New on or off (with Mark all seen / 3-second Sure?
-- confirmation, greyed while it has nothing to mark).
function new_ui.update_search_row(view, now)
    local on_module = view.tab ~= M.TAB_MANIFEST and view.tab ~= M.TAB_FINDER
    local places_on = any_place_ok and not on_module
    local new_shown = view.new_on == true and not on_module
    local new_only = new_shown and view.new_only == true
    local mark_shown = new_only
    local mark_ok = mark_shown and new_ui.can_mark_all(view)
    if not mark_ok or (view.mark_all_confirm_until ~= nil and now >= view.mark_all_confirm_until) then
        view.mark_all_confirm_until = nil
    end
    local confirm_on = mark_ok and view.mark_all_confirm_until ~= nil
    local prev = view.search_row_state
    if prev ~= nil and prev.places_ver == places_version and prev.on_module == on_module
        and prev.places_on == places_on and prev.new_shown == new_shown and prev.new_only == new_only
        and prev.mark_shown == mark_shown and prev.mark_ok == mark_ok and prev.confirm_on == confirm_on
        and prev.place_id == place_id then
        return
    end
    local state = { places_ver = places_version, on_module = on_module, places_on = places_on, new_shown = new_shown,
        new_only = new_only, mark_shown = mark_shown, mark_ok = mark_ok, confirm_on = confirm_on, place_id = place_id, }
    local ok, err = pcall(new_ui.write_search_row, view, state)
    if not ok then
        -- Written again next frame, with no confirmation the player may not have seen; a row that could not be built
        -- waits for the next change, or each try would leave another.
        log_error_once("search row", err)
        view.mark_all_confirm_until = nil
        if view.place_row ~= nil then state = nil end
    end
    view.search_row_state = state
end

-- Writes the search row's state (update_search_row's) to its widgets, the row built first when something of it shows.
-- Resets every visible child's share before Recalculate because GUILayoutGroup writes stretched sizes back over
-- RelativeSize.
function new_ui.write_search_row(view, state)
    local places_on, new_shown, new_only = state.places_on, state.new_shown, state.new_only
    local mark_shown, confirm_on = state.mark_shown, state.confirm_on
    if view.place_row == nil then
        if not places_on and not new_shown then return end
        new_ui.build_search_row(view)
    else
        new_ui.ensure_place_buttons(view)
    end
    local texts = get_texts()
    local nb = view.new_btn.button
    nb.Visible = new_shown
    nb.IgnoreLayoutGroups = not new_shown
    nb.Selected = new_only
    ui.style_switch(view.new_btn, new_only and "on" or "ok")
    if new_shown then nb.RectTransform.RelativeSize = Vector2(M.NEW_BUTTON_WIDTH, 1.0) end

    local mb = view.mark_all_btn.button
    mb.Visible = mark_shown
    mb.IgnoreLayoutGroups = not mark_shown
    mb.Enabled = state.mark_ok
    mb.Selected = confirm_on
    local mark_label = confirm_on and texts.mark_all_sure or texts.mark_all
    if view.mark_all_btn.label_text ~= mark_label then
        mb.Text = make_raw_lstring(mark_label)
        view.mark_all_btn.label_text = mark_label
        pcall(function() ui.cap_scale(mb.TextBlock) end)
    end
    ui.style_switch(view.mark_all_btn, confirm_on and "on" or (mark_shown and not state.mark_ok and "dim" or "ok"))
    if mark_shown then mb.RectTransform.RelativeSize = Vector2(M.MARK_ALL_WIDTH, 1.0) end

    local set = view.place_buttons
    local n_places = 0
    for _, id in ipairs(view.place_ids) do
        local st = place_status[id]
        local vis = places_on and (id == M.PLACE_SUB or (st ~= nil and st.ok))
        show_button(set, id, vis)
        set[id].Selected = id == place_id
        ui.style_switch(view.place_modes[id], id == place_id and "on" or "ok")
        if vis then
            n_places = n_places + 1
            set[id].RectTransform.RelativeSize = Vector2(M.PLACE_BUTTON_WIDTH, 1.0)
        end
    end

    local search_w
    if not new_shown and not mark_shown and n_places == 0 then
        search_w = 1.0
    elseif not new_shown and not mark_shown and n_places == 2 then
        search_w = M.PLACE_SEARCH_WIDTH
    else
        local used = (new_shown and M.NEW_BUTTON_WIDTH or 0) + (mark_shown and M.MARK_ALL_WIDTH or 0)
            + n_places * M.PLACE_BUTTON_WIDTH
        search_w = math.max(0.20, 1.0 - used)
    end
    view.search.RectTransform.RelativeSize = Vector2(search_w, 1.0)
    view.place_row.Recalculate()
end

-- Once a frame while a window is open, with places added: each place's state (and sub and finder while "ok"; a finder
-- that throws hides the place at once); the listed place no longer "ok" goes back to the submarine, else its finder
-- device is brought up to date.
local function update_places(now)
    local any = false
    for _, place in ipairs(places) do
        local ok, sub, finder = false, nil, nil
        if place_call(place, "state", now) == "ok" then
            sub = place_call(place, "sub")
            if sub ~= nil and place.finder ~= nil then finder = place_call(place, "finder") end
            ok = sub ~= nil and not broken_places[place.id]
        end
        local st = place_status[place.id]
        if st.ok ~= ok then
            st.ok = ok
            places_version = places_version + 1
        end
        st.sub = sub
        st.finder = ok and finder or nil
        if ok then any = true end
    end
    any_place_ok = any
    if place_id ~= M.PLACE_SUB then
        local st = place_status[place_id]
        if st.ok then
            place_sub = st.sub
            update_place_device()
        else
            set_place(M.PLACE_SUB)
        end
    end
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

-- Switches (names, bool settings), as organize.lua finds its settings: { [name] = setting } of those found; one not
-- found, or whose lookup throws, has its default (on, except defaults[name] == false), said once in the console.
-- Without LuaCs's mod settings (find_hotkey said so) all have their default, said nothing more. The window's own
-- (M.SWITCHES) and each tab module's (its install).
local function find_switches(names, defaults)
    local found = {}
    if ConfigService == nil or SettingBase == nil or SBQ.Package == nil then return found end
    local missing_on, missing_off = {}, {}
    for _, name in ipairs(names) do
        local ok, has, setting = pcall(function()
            return ConfigService.TryGetConfig(SettingBase.Boolean, SBQ.Package, name)
        end)
        if ok and has == true and setting ~= nil then
            found[name] = setting
        elseif not ok then
            SBQ.log("reading the setting " .. name .. " failed (" .. (tostring(has):match("^[^\r\n]*") or "")
                .. "); treated as " .. (defaults[name] == false and "off." or "on."))
        elseif defaults[name] == false then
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
-- On the Item Finder tab its finder (the tablet's, or the listed place's device's) is added instead, as the game adds a
-- held item's component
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
    local ok, view = pcall(function()
        -- The handle item windows get (ItemComponent.TryCreateDragHandle): drag the window by its frame.
        pcall(function()
            GUI.DragHandle(GUI.RectTransform(Vector2(1.0, 1.0), frame.RectTransform, GUI.Anchor.Center),
                frame.RectTransform, nil)
        end)
        local v = build_view(nil, frame)
        v.is_hotkey = true
        return v
    end)
    if not ok then
        pcall(function()
            frame.Visible = false
            frame.RectTransform.Parent = nil
        end)
        error(view, 0)
    end
    return view
end

-- The hotkey's window built again in place of the one there is, whose look is out of date (ui.look_version): builds
-- the new view before dropping the old one; if building raises, the half-built frame leaves the canvas, the old window
-- closes, the error is logged once, and the next press tries again. An open one goes on open, on the Manifest.
function strip.renew_hotkey_view()
    local old = hotkey_view
    local ok, fresh = pcall(build_hotkey_view)
    if not ok then
        log_error_once("hotkey.rebuild", fresh)
        close_view(old)
        return false
    end
    amounts.commit_view(old, true)
    leave_tab(old)
    old.frame.Visible = false
    old.frame.RectTransform.Parent = nil
    hotkey_view = fresh
    return true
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
        local ok, fresh = pcall(build_hotkey_view)
        if not ok then
            log_error_once("hotkey.build", fresh)
            return
        end
        hotkey_view = fresh
    elseif hotkey_view.look ~= ui.look_version(true) then
        if not strip.renew_hotkey_view() then return end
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

-- GUI.TogglePauseMenu() about to run: an Escape with a window shown closes a tab module's open yes/no box as No (its
-- close_box) when one is open, else the window, and the pause menu is not opened.
local function on_escape(ptable)
    local targets = escape_targets()
    if #targets == 0 or GUI.PauseMenuOpen == true or GUI.SettingsMenuOpen == true
        or PlayerInput.KeyHit(Keys.Escape) ~= true then
        return
    end
    local box_closed = false
    for _, tab in ipairs(tabs) do
        if not box_closed and tab_call(tab, "close_box") == true then box_closed = true end
    end
    if not box_closed then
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

-- Per-frame check ("think"): cheap unless a window is open or the New view counts (new_items.tick). While a window is
-- open, a pass reads at most ITEMS_PER_FRAME items per frame, then does at most FINISH_PER_FRAME units of finishing
-- work per frame; a new pass starts REFRESH_INTERVAL after the last one ended, and a window redraws only when the
-- manifest, its search text, its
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
    -- A selected fixed device (M.add_device) is the one window shown: it wins over a held tablet.
    local shown_items, device = held, nil
    if device_ids ~= nil then
        device = try("device", selected_device)
        if device ~= nil then shown_items = { [device.ID] = device, } end
    end

    for id, view in pairs(views) do
        if shown_items[id] == nil then
            amounts.leave_view(view)
            if view.item == nil or view.item.Removed == true then
                -- Left as when put away: its open question is No, and its keys are given back.
                try("removed", function() leave_tab(view) end)
                views[id] = nil
            else
                -- Put away (or deselected): the window opens on the Manifest the next time the tablet is held.
                if view.tab ~= M.TAB_MANIFEST then leave_tab(view) end
                if held[id] ~= nil then
                    -- Still held while a selected device's window shows: hidden meanwhile.
                    view.frame.Visible = false
                    view.suppressed = true
                elseif view.closed or view.suppressed then
                    -- Closed with the close button: the window comes back the next time the tablet is held.
                    view.closed = false
                    view.suppressed = false
                    view.frame.Visible = true
                end
            end
        end
    end

    local open = {}
    for id, item in pairs(shown_items) do
        local view = views[id]
        if view ~= nil and (view.item == nil or view.item.Removed == true) then
            -- A new tablet reusing a removed one's ID (a new round) gets its own window.
            local gone = view
            try("removed", function() leave_tab(gone) end)
            view = nil
        end
        if view ~= nil and not view.closed and view.look ~= ui.look_version() then
            -- The fonts or the game's scale changed (the resolution, a mod): built again, on the Manifest.
            local frame = find_frame(item, device ~= nil)
            if frame ~= nil then
                local ok, fresh = pcall(build_view, item, frame)
                if ok then
                    amounts.commit_view(view, true)
                    leave_tab(view)
                    fresh.is_device = device ~= nil
                    views[id] = fresh
                    view = fresh
                else
                    log_error_once("tablet.rebuild", fresh)
                    pcall(remove_stale_roots, frame)
                    -- Its old contents are gone: closed (so not tried again every frame), and with no look, so the
                    -- next time it is held or selected it is built again.
                    view.look = nil
                    close_view(view)
                end
            end
        end
        if view == nil then
            local frame = find_frame(item, device ~= nil)
            if frame ~= nil then
                view = build_view(item, frame)
                view.is_device = device ~= nil
                views[id] = view
            end
        end
        if view ~= nil and view.suppressed then
            view.suppressed = false
            if not view.closed then view.frame.Visible = true end
        end
        if view ~= nil and not view.closed and (view.is_device or not held_hidden) then
            open[#open + 1] = view
        elseif view ~= nil and not view.closed and held_hidden then
            amounts.leave_view(view)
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
    if hotkey_open and not hotkey_shown then amounts.leave_view(hotkey_view) end
    if hotkey_open and hotkey_shown then
        if hotkey_view.look ~= ui.look_version() then
            if not strip.renew_hotkey_view() then hotkey_shown = false end
        end
        if hotkey_open then open[#open + 1] = hotkey_view end
    end
    hotkey_shown = false
    if is_campaign_ui_open() then
        for _, view in ipairs(open) do amounts.leave_view(view) end
        open = {}
    end
    for _, view in ipairs(open) do view.amounts_left = nil end
    -- What Escape closes (on_escape).
    shown_views = open

    -- Each tab module's every-frame step, with a window shown or not (a yes/no box whose feature was switched or turned
    -- off is closed as No; with none shown a read in progress is dropped).
    for _, tab in ipairs(tabs) do tab_call(tab, "tick", #open > 0) end
    if #open == 0 then
        -- Closed: the window counts nothing (the New view's own counts go on: new_items.tick). A pass in progress,
        -- finishing work included, is dropped (a tab's read by its tick), and so is a count request.
        local close_now = get_time()
        for tab in pairs(last_menu_readers) do
            tab_call(tab, "menu_read", close_now, false)
            last_menu_readers[tab] = nil
        end
        terminal.disarm()
        drop_count_request()
        pass = nil
        stats = nil
        was_open = false
        last_reader, last_readers = nil, {}
        local ok_ni, err_ni = pcall(new_items.tick, close_now, false)
        if not ok_ni then log_error_once("new_items.tick", err_ni) end
        return
    end
    local started = M.clock()
    local now = get_time()
    if not was_open then
        -- A window opens: count afresh at once, showing "Counting..." rather than rows from an earlier open, of the
        -- submarine.
        set_place(M.PLACE_SUB)
        was_open = true
        report_pending = true
        texts_cache = nil
        rows = nil
        clear_display()
        for _, view in ipairs(all_views()) do view.rendered_rows = nil end
        rows_skipped = 0
        count_failed = false
        rows_version = rows_version + 1
        last_scan = nil
        -- The tab modules read afresh too.
        for _, tab in ipairs(tabs) do tab_call(tab, "on_open") end
    end

    -- Each tab module's state, once a frame: non-menu tabs first so is_menu sees their current frame state.
    for i = 1, #tabs do
        local tab = tabs[i]
        if tab.is_menu ~= true then strip.poll_state(tab, now) end
    end
    for i = 1, #tabs do
        local tab = tabs[i]
        if tab.is_menu == true then strip.poll_state(tab, now) end
    end
    -- Each place's state, once a frame (none added: nothing).
    if places[1] ~= nil then update_places(now) end
    -- The manifest is counted only while a window shows the Manifest or the Item Finder: a window on a tab module reads
    -- for that tab instead, and only one tab reads in a frame (the first shown; a second waits). A tab that waits for a
    -- complete count (wants_count) has a pass in flight while this open of the window has no complete count yet
    -- finished first, and its reads start when it ends; so does one shown just after another place was listed (its rows
    -- dropped, place_recount).
    -- A tab's count request (M.request_count) counts while its window shows the tab, that tab not reading meanwhile;
    -- the window closed or on another tab drops it.
    local counting = rows == nil and (pass ~= nil or place_recount)
    local request = count_request
    if request ~= nil and request.state == "counting" then
        local shown = false
        for _, view in ipairs(open) do
            if view == request.view and view.tab == request.tab then shown = true end
        end
        if not shown then
            drop_count_request()
            request = nil
        end
    else
        request = nil
    end
    -- The tabs shown to read (in the tabs' order), and this frame's reader: the one after last frame's, so two reading
    -- tabs in two windows take turns.
    local manifest_needed, readers, reader, after_last = false, {}, nil, nil
    for _, view in ipairs(open) do
        local module = tab_by_id[view.tab]
        local st = module ~= nil and tab_status[module.id] or nil
        if st == nil or st.state ~= "ok" then
            manifest_needed = true
        elseif counting and tab_call(module, "wants_count") == true then
            manifest_needed = true
            if module.is_menu == true then readers[module] = true end
        elseif request ~= nil and module.id == request.tab then
            manifest_needed = true
        else
            readers[module] = true
        end
    end
    local passed_last = last_reader == nil
    for _, tab in ipairs(tabs) do
        if readers[tab] then
            if reader == nil then reader = tab end
            if passed_last and after_last == nil and tab ~= last_reader then after_last = tab end
        end
        if tab == last_reader then passed_last = true end
    end
    reader = after_last or reader
    -- Only the reader reads; a tab no window shows to read any more is told once, to drop its read.
    for tab in pairs(last_readers) do
        if not readers[tab] then tab_call(tab, "read", now, false) end
    end
    if reader ~= nil then tab_call(reader, "read", now, true) end
    last_reader, last_readers = reader, readers
    -- While any window shows the active menu tab, non-hidden tabs with menu_read run within their own budget; once
    -- no window shows the menu (or a tab hides), each gets one menu_read(now, false) call.
    local menu_shown = false
    local menu_mod = strip.active_menu()
    if menu_mod ~= nil then
        for i = 1, #open do
            if open[i].tab == menu_mod.id then
                local st = tab_status[menu_mod.id]
                if st ~= nil and st.state == "ok" then menu_shown = true end
            end
        end
    end
    local menu_readers = last_menu_readers == strip.menu_a and strip.menu_b or strip.menu_a
    for tab in pairs(menu_readers) do menu_readers[tab] = nil end
    if menu_shown then
        for i = 1, #tabs do
            local tab = tabs[i]
            if tab.is_menu ~= true and tab.menu_read ~= nil and broken[tab.id] == nil then
                local st = tab_status[tab.id]
                if st ~= nil and st.state ~= "hidden" then menu_readers[tab] = true end
            end
        end
    end
    for tab in pairs(last_menu_readers) do
        if not menu_readers[tab] then tab_call(tab, "menu_read", now, false) end
    end
    for i = 1, #tabs do
        local tab = tabs[i]
        if menu_readers[tab] then tab_call(tab, "menu_read", now, true) end
    end
    last_menu_readers = menu_readers
    -- A pass that started before a delivery starts again: it may have read only some of the goods.
    if not manifest_needed or (pass ~= nil and pass.credit_mark ~= new_items.credit_mark()) then
        pass = nil
        stats = nil
    end

    -- Time-gated only, so a scan that keeps failing is retried once per interval, not every frame.
    if manifest_needed and pass == nil and (last_scan == nil or now - last_scan >= M.REFRESH_INTERVAL) then
        pass = manifest.new_pass(try, get_gene_words(), place_id ~= M.PLACE_SUB and { sub = place_sub, } or nil)
        pass.credit_mark = new_items.credit_mark()
        if report_pending and stats == nil then
            stats = { frames = 0, total = 0, worst = 0, ended = nil, }
        end
    end
    local stepped_pass = false
    if pass ~= nil then
        stepped_pass = true
        local ended = step_pass(now)
        if ended ~= nil and stats ~= nil then
            if ended.complete then
                stats.ended = ended
            else
                stats = nil
            end
        end
    end
    local ok_ni, err_ni = pcall(new_items.tick, now, stepped_pass)
    if not ok_ni then log_error_once("new_items.tick", err_ni) end

    -- The switches, read once a frame.
    local locate_on = switch_on(M.LOCATE_SETTING)
    local finder_on = switch_on(M.FINDER_SETTING)
    local pins_on = switch_on(M.PINS_SETTING)
    local amounts_on = switch_on(M.AMOUNTS_SETTING)
    local new_on = new_ui.is_on()
    local new_ver = new_on and new_ui.version() or 0
    local new_counting = new_on and new_ui.is_counting() or false
    -- The Item Finder tab off hides every tablet's finder: a row located on one is dropped, its search cleared, and
    -- Locate no longer searches on one (at once, from the last pass's devices).
    if finder_on ~= devices_finder_on then hand_devices(finder_on) end
    if not finder_on then locate.drop_tablet() end
    local locate_version = 0
    if locate_on then
        locate.check()
        locate_version = locate.version()
    end
    if amounts_on then
        for _, view in ipairs(open) do
            if view.tab == M.TAB_MANIFEST and view.amounts_on then
                try("amounts.poll", function() amounts.poll(view) end)
            end
        end
    end
    ensure_display(pins_on, amounts.shown(amounts_on))
    local pins_version = (pins_on or amounts_on) and prefs_version() or 0
    local state = list_state()
    local drawing = false
    for _, view in ipairs(open) do
        if view.is_hotkey and view.tab == M.TAB_FINDER then
            try("finder", function() run_hotkey_finder(view, ctl, dt, now, held) end)
        end
        update_finder(view, finder_on, ctl)
        -- A tab module's state changed: its buttons show it, and a window on it that can no longer use it goes back
        -- to the Manifest.
        for _, tab in ipairs(tabs) do
            local st = tab_status[tab.id]
            local seen = view.tab_seen[tab.id]
            if st ~= nil and (seen.state ~= st.state or seen.tip ~= st.tip or seen.note ~= st.note) then
                local btn_changed = seen.state ~= st.state or seen.tip ~= st.tip
                seen.state, seen.tip, seen.note = st.state, st.tip, st.note
                if view.tab == tab.id and st.state ~= "ok" then
                    show_tab(view, M.TAB_MANIFEST)
                elseif btn_changed then
                    update_tab_buttons(view)
                end
            end
        end
        if view.locate_on ~= locate_on or view.pins_on ~= pins_on or view.amounts_on ~= amounts_on
            or view.new_on ~= new_on then
            -- Column visibility or widths changed: the rows are built again (as for a new width).
            if view.amounts_on and not amounts_on then amounts.commit_view(view, false) end
            if view.new_on and not new_on then new_ui.reset_confirm(view) end
            view.locate_on = locate_on
            view.pins_on = pins_on
            view.amounts_on = amounts_on
            view.new_on = new_on
            view.width = nil
            if not locate_on then locate.drop() end
        end
        new_ui.update_search_row(view, now)
        fit_category_buttons(view)
        try("tabs.layout", function() fit_tab_rows(view) end)
        local query = view.search.Text
        if type(query) ~= "string" then query = "" end
        if query ~= view.query and view.category ~= nil then
            -- Typed in the search box: the search covers everything, as the store's does (Store.cs:714-718). The
            -- redraw this starts highlights All.
            view.category = nil
        end
        view.query = query
        local module = tab_by_id[view.tab]
        local view_new_only = view.new_on and view.new_only == true
        local view_new_counting = view_new_only and new_counting
        if module ~= nil then
            -- The manifest's list is hidden: only the tab's panel is brought up to date. A redraw that throws turns the
            -- tab off for this load (break_tab): logged once, the window back on the Manifest.
            drawing = tab_call(module, "render", view, view[module.id]) == true or drawing
        elseif view.rendered_version ~= rows_version or view.rendered_query ~= query or view.rendered_state ~= state
            or view.rendered_category ~= view.category or view.rendered_locate ~= locate_version
            or view.rendered_pins ~= pins_version or view.rendered_new_ver ~= new_ver
            or view.rendered_new_only ~= view_new_only or view.rendered_new_counting ~= view_new_counting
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
    for _, view in ipairs(all_views()) do
        amounts.commit_view(view, true)
        new_ui.reset_confirm(view)
        view.rendered_rows = nil
    end
    try("new_items.round_end", new_items.round_end)
    locate.reset()
    if hotkey_open then close_view(hotkey_view) end
    hotkey_tablet = nil
    finders = {}
    scan_tablets = {}
    scan_tablets_version = scan_tablets_version + 1
    pass_finders = {}
    drop_count_request()
    pass = nil
    stats = nil
    was_open = false
    rows = nil
    clear_display()
    rows_skipped = 0
    count_failed = false
    rows_version = rows_version + 1
    last_scan = nil
    -- The next round lists the submarine.
    place_id, place_sub, place_recount = M.PLACE_SUB, nil, false
    place_device, place_device_id = nil, nil
    places_version = places_version + 1
    device_holdables = {}
    for tab in pairs(strip.menu_a) do strip.menu_a[tab] = nil end
    for tab in pairs(strip.menu_b) do strip.menu_b[tab] = nil end
    last_menu_readers = strip.menu_a
    terminal.round_end()
    -- The tab modules forget this round's too.
    for _, tab in ipairs(tabs) do tab_call(tab, "round_end") end
end

-- The tab contract's window side (the comment block at the top of this file) ---------------------------------------

-- Adds a tab module's tab (the contract's fields), after the window's own and those added before. Raises when a
-- required field is missing or its id is taken (the module's install then fails, logged by init.lua).
function M.add_tab(tab)
    if type(tab) ~= "table" or type(tab.id) ~= "string" or tab.id == "" or type(tab.name) ~= "string" then
        error("a tab needs an id and a name", 0)
    end
    if RESERVED_IDS[tab.id] or tab_by_id[tab.id] ~= nil then error("the tab id " .. tab.id .. " is taken", 0) end
    local req = tab.menu_only == true and { "label", "state", "unavailable", }
        or { "label", "state", "unavailable", "build", "render", }
    for _, what in ipairs(req) do
        if type(tab[what]) ~= "function" then error("the tab " .. tab.id .. " has no " .. what, 0) end
    end
    tabs[#tabs + 1] = tab
    tab_by_id[tab.id] = tab
    strip.ordered = nil
    return true
end

-- Adds a place the Manifest can list (the places at the top of this file), after those added before. Raises when a
-- field is missing or its id is taken.
function M.add_place(place)
    if type(place) ~= "table" or type(place.id) ~= "string" or place.id == "" then error("a place needs an id", 0) end
    if place.id == M.PLACE_SUB or place_by_id[place.id] ~= nil then error("the place id " .. place.id .. " is taken", 0) end
    for _, what in ipairs({ "label", "state", "sub", }) do
        if type(place[what]) ~= "function" then error("the place " .. place.id .. " has no " .. what, 0) end
    end
    places[#places + 1] = place
    place_by_id[place.id] = place
    place_status[place.id] = { ok = false, sub = nil, finder = nil, }
    places_version = places_version + 1
    return true
end

-- The listed place's id: M.PLACE_SUB, or an added place's.
function M.place()
    return place_id
end

-- Adds a fixed device the window opens for while it is selected (the fixed devices at the top of this file); its finder
-- counts as a tablet's. Raises when the identifier is not a string.
function M.add_device(identifier)
    if type(identifier) ~= "string" or identifier == "" then error("a device needs an item identifier", 0) end
    device_ids = device_ids or {}
    device_ids[identifier] = true
    manifest.FINDER_IDS[identifier] = true
    return true
end

-- Whether a tab module was turned off for this load (it threw).
function M.is_tab_broken(id)
    return broken[id] ~= nil
end

-- The tab contract's plug-in points on a view (the comment block at the top of this file): show_tab(view, id) does what
-- a click on the tab's button does and returns whether view now shows it (a tab that cannot be shown now, or an id no
-- tab has, leaves view where it was; one whose first build fails goes to the Manifest); close_view(view) does what its
-- close button does.
function M.show_tab(view, id)
    if view == nil then return false end
    if id == M.TAB_FINDER and (view.finder == nil or view.finder_state ~= "ok") then return view.tab == id end
    if id ~= M.TAB_MANIFEST and id ~= M.TAB_FINDER then
        local mod = tab_by_id[id]
        local seen = view.tab_seen[id]
        if mod == nil or mod.menu_only == true or broken[id] ~= nil or seen == nil or seen.state ~= "ok" then
            return view.tab == id
        end
    end
    pick_tab(view, id)
    return view.tab == id
end

function M.close_view(view)
    if view ~= nil then close_view(view) end
end

-- The registered tab modules (for the menu tab), sorted for the menu, a tab's current status, guarded call, and
-- whether an active menu tab is loaded and not broken.
function M.get_tabs()
    return tabs
end

function M.menu_tabs()
    return strip.ordered_tabs()
end

function M.tab_status(id)
    if broken[id] ~= nil then
        local state, tip = strip.broken_state(tab_by_id[id])
        return state, tip, nil, true
    end
    local st = tab_status[id]
    if st == nil then return "hidden", "", nil, false end
    return st.state, st.tip, st.note, false
end

M.tab_call = tab_call
M.tab_label = strip.cached_label

function M.has_menu()
    return strip.active_menu() ~= nil
end

M.try = try
M.log_error_once = log_error_once
M.get_texts = get_texts
M.quality_names = get_quality_names
M.update_category_buttons = function(view) update_category_buttons(view) end
M.find_switches = find_switches
M.read_switch = read_switch

-- Whether DesiredAmountsEnabled is on, read live (shared with materials.lua).
function M.is_amounts_enabled()
    return switch_on(M.AMOUNTS_SETTING)
end

-- The last complete Manifest count of the submarine: its rows (nil before the first, and while another place is listed
-- or counted), { [pid] = row }, its sequence number (bumped at each complete pass of the submarine) and how many items
-- it could not read and left out (rows_skipped: totals are short by them).
function M.counted()
    if place_id ~= M.PLACE_SUB then return nil, nil, count_seq end
    return rows, rows_by_pid, count_seq, rows_skipped
end

-- A fresh count for the tab id shown in view (the contract at the top of this file): a request made before and still
-- waiting is dropped, and so is the pass in flight; the new pass starts at the next frame, whatever REFRESH_INTERVAL.
function M.request_count(id, view)
    set_place(M.PLACE_SUB)
    drop_count_request()
    count_request = { tab = id, view = view, state = "counting", seq = nil, }
    pass = nil
    stats = nil
    last_scan = nil
    return count_request
end

-- Whether a count request is still counting (any tab's, in any window). A tab that asks for a count of its own accord
-- (the Buy tab's aboard column) checks this first: request_count replaces the request waiting, which would end a click
-- (Suggest's) quietly that waits for its count.
function M.count_busy()
    return count_request ~= nil and count_request.state == "counting"
end

-- The colours text_colors read and apply_short_color writes (the Manifest's total column in orange while short).
M.text_colors = amounts.text_colors
M.apply_short_color = amounts.apply_color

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
    clear_display()
    rows_skipped = 0
    count_failed = false
    rows_version = 0
    last_scan = nil
    pass = nil
    stats = nil
    report_pending = false
    count_request = nil
    was_open = false
    texts_cache = nil
    labels_cache = nil
    gene_words_cache = nil
    logged_errors = {}
    tabs, tab_by_id, tab_status, broken = {}, {}, {}, {}
    strip.ordered, strip.menu_a, strip.menu_b, strip.labels = nil, {}, {}, {}
    last_reader, last_readers, last_menu_readers = nil, {}, strip.menu_a
    SBQ.terminal = terminal
    terminal.install(M)
    places, place_by_id, place_status, broken_places = {}, {}, {}, {}
    place_id, place_sub, any_place_ok, places_version, place_recount = M.PLACE_SUB, nil, false, 0, false
    place_device, place_device_id = nil, nil
    device_ids, device_holdables = nil, {}
    manifest.FINDER_IDS = { [M.TABLET_ID] = true, }
    -- The Locate buttons reach MiniMap's private members once; a failure is logged once and greys them.
    locate.install(try)
    -- Saved per-item preferences (pins and desired amounts): read once per load; a failure is logged once and leaves
    -- the Manifest working without them.
    try("item_prefs.install", function() item_prefs.install() end)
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
    switches = find_switches(M.SWITCHES, M.SWITCH_DEFAULTS)
    new_ui.clear_cache()
    try("new_items.install", function()
        new_items.install({
            manifest = manifest,
            items_per_frame = M.ITEMS_PER_FRAME,
            get_gene_words = get_gene_words,
            is_enabled = function() return switch_on(M.NEW_SETTING) end,
            try = try,
        })
    end)
    Hook.Add("think", M.HOOK_NAME, M.tick)
    Hook.Add("roundEnd", M.ROUND_END_HOOK_NAME, function()
        local ok, err = pcall(M.round_end)
        if not ok then log_error_once("roundEnd", err) end
    end)
    active = true
    return true
end

return M
