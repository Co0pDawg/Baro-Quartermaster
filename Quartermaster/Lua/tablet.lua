-- Quartermaster Tablet window. The tablet item (Items/quartermastertablet.xml) carries an ItemComponent with
-- drawhudwhenequipped and its own GuiFrame (style ItemUI), like the Logbook's Terminal: the game itself shows
-- that frame while the tablet is in a hand slot (CharacterHUD.AddToGUIUpdateList) and gives it the native drag
-- handle. This file fills the frame and keeps it current. An optional hotkey (mod settings, off by default) opens
-- the same window without the tablet, in a frame of the same style. Each row ends with a Locate button that runs
-- the game's Item Finder search for its item type (locate.lua). Client-side only.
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
M.WINDOW_SIZE = { 0.4, 0.55, } -- the tablet's own GuiFrame (relativesize in Items/quartermastertablet.xml)
-- The category buttons' column, left of the list: its share of the width, and the pixels between buttons. The
-- buttons are square, as wide as the column unless all of them would then not fit its height.
M.CATEGORY_COLUMN_WIDTH = 0.06
M.CATEGORY_SPACING = 2
-- Wall clock for the frame times in the console line: MoonSharp's os.clock reads DateTime.UtcNow.
M.clock = os.clock

local ROOT_TAG = "qm_root"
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

-- The tablet's component that owns the frame the game draws while the tablet is held.
local function find_frame(item)
    for comp in iter_clr(item.Components) do
        if comp ~= nil and comp.DrawHudWhenEquipped == true and comp.GuiFrame ~= nil then
            return comp.GuiFrame
        end
    end
    return nil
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
-- there is none. A finished pass also hands its finder devices to locate. The next pass starts REFRESH_INTERVAL
-- later either way.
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
    try("Locate.devices", function() locate.set_devices(done.finders) end)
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

local function close_view(view)
    pcall(function() view.search.Deselect() end)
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

-- view: { item (nil for the hotkey's window), frame, root, list, search, close_button, query, expanded = { [pid] },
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
        GUI.RectTransform(Vector2(0.9, 1.0), header.RectTransform),
        make_rich_string(texts.title, false),
        nil,
        GUI.Style.SubHeadingFont or GUI.Style.Font,
        GUI.Alignment.CenterLeft
    )
    title.CanBeFocused = false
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
-- Finder search for the row's item type (locate.lua).

-- Every holder of the row is a crew member: the game's search skips character inventories (MiniMap.cs:991).
local function is_crew_only(row)
    for _, line in ipairs(row.holders) do
        if line.kind ~= manifest.HOLDER_CREW then return false end
    end
    return true
end

-- Brings a row's Locate button to its state (locate.row_state), writing only when the state changed.
local function show_locate(entry, pid, texts)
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

    local split_block = GUI.TextBlock(GUI.RectTransform(Vector2(0.34, 1.0), layout.RectTransform),
        make_rich_string("", false), nil, GUI.Style.SmallFont or GUI.Style.Font, GUI.Alignment.CenterLeft)
    split_block.CanBeFocused = false
    split_block.UserData = "qm_split"
    entry.split_block = split_block

    -- Its width taken from the split's; the style's sprite (102x48, maintainaspectratio) fits about 0.1 of a row.
    local locate_button = GUI.Button(GUI.RectTransform(Vector2(0.10, 0.9), layout.RectTransform),
        make_raw_lstring(""), GUI.Alignment.Center, "StatusMonitorButton.ItemFinder")
    locate_button.UserData = "qm_locate"
    entry.prefab = row.prefab
    locate_button.OnClicked = function()
        try("locate.OnClicked", function() locate.click(pid, entry.prefab) end)
        return true
    end
    entry.locate_button = locate_button
    entry.crew_only = is_crew_only(row)
    show_locate(entry, pid, texts)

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
        view.rendered_locate = locate.version()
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
local function add_hotkey_window()
    hotkey_shown = false
    if not hotkey_open or hotkey_view == nil or GUI.DisableHUD == true or is_campaign_ui_open() then return end
    hotkey_view.frame.AddToGUIUpdateList(false, 0)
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

-- One frame of the hotkey: the setting turned off closes the window and removes the patch; a press (not while
-- typing or in a menu) closes an open tablet window, else opens or closes the hotkey's window.
local function hotkey_step(tablet_open)
    if hotkey.enabled.Value ~= true then
        hotkey_open = false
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
    elseif Game ~= nil and Game.GameSession ~= nil and add_window_patch() then
        if hotkey_view == nil then
            hotkey_view = build_hotkey_view()
        end
        hotkey_open = true
    end
end

-- Per frame -------------------------------------------------------------------------------------------

-- Per-frame check ("think"): cheap unless a window is open. While one is, a pass reads at most ITEMS_PER_FRAME
-- items per frame, then does at most FINISH_PER_FRAME units of finishing work per frame; a new pass starts
-- REFRESH_INTERVAL after the last one ended, and a window redraws only when the manifest, its search text, its
-- category, the list's state or the Locate buttons' state (locate.version; locate.check drops a located row whose
-- search is gone) changed, or a redraw is left to finish. An open window's category buttons are sized again when
-- their column's size changed.
local function tick()
    if not active then return end
    local held = held_tablets()
    local held_hidden = next(held) ~= nil and is_held_window_hidden()

    for id, view in pairs(views) do
        if held[id] == nil then
            if view.item == nil or view.item.Removed == true then
                views[id] = nil
            elseif view.closed then
                -- Closed with the close button: the window comes back the next time the tablet is held.
                view.closed = false
                view.frame.Visible = true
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

    if hotkey ~= nil then
        local ok, err = pcall(hotkey_step, open)
        if not ok then
            log_error_once("hotkey (the hotkey is now off until cl_reloadlua)", err)
            hotkey = nil
            hotkey_open = false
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
    if #open > 0 or Game == nil or Game.GameSession == nil then
        hotkey_open = false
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

    locate.check()
    local state = list_state()
    local locate_version = locate.version()
    local drawing = false
    for _, view in ipairs(open) do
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
            or view.rendered_category ~= view.category or view.rendered_locate ~= locate_version then
            view.walk = nil
            render(view)
        elseif view.dirty then
            render(view)
        end
        drawing = drawing or view.dirty
    end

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

function M.tick()
    local ok, err = pcall(tick)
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

-- True while a pass is in progress: reading items, or finishing (grouping, sorting, signing).
function M.is_scanning()
    return pass ~= nil
end

-- Round end ("roundEnd"): the hotkey's window closes and the manifest is forgotten, so the next round never shows
-- this round's counts (a campaign keeps its GameSession between rounds). A pass in progress is dropped, and so are
-- the located row and the finder devices (locate.reset).
function M.round_end()
    locate.reset()
    hotkey_open = false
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
    Hook.Add("think", M.HOOK_NAME, M.tick)
    Hook.Add("roundEnd", M.ROUND_END_HOOK_NAME, function()
        local ok, err = pcall(M.round_end)
        if not ok then log_error_once("roundEnd", err) end
    end)
    active = true
    return true
end

return M
