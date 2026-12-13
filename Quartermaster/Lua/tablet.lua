-- Quartermaster Tablet window. The tablet item (Items/quartermastertablet.xml) carries an ItemComponent with
-- drawhudwhenequipped and its own GuiFrame (style ItemUI), like the Logbook's Terminal: the game itself shows
-- that frame while the tablet is in a hand slot (CharacterHUD.AddToGUIUpdateList) and gives it the native drag
-- handle. This file fills the frame and keeps it current. An optional hotkey (mod settings, off by default) opens
-- the same window without the tablet, in a frame of the same style. Client-side only.
-- Loaded by Lua/Autorun/init.lua via dofile; attaches to the Quartermaster table.
--
-- Frame budget: a scan pass reads at most ITEMS_PER_FRAME items per frame (manifest.step) and only while a window
-- is open; a redraw touches only the rows whose text changed, and rebuilds the list's order only when the rows
-- shown change. New rows are built at most ROWS_PER_FRAME per frame.

local SBQ = Quartermaster
local core = SBQ.core
local shared = SBQ.shared
local manifest = dofile(SBQ.Path .. "/Lua/manifest.lua")

local M = {}
M.manifest = manifest

M.TABLET_ID = "quartermastertablet"
M.REFRESH_INTERVAL = 1.0 -- seconds from the end of one scan pass to the start of the next, while a window is open
M.HOOK_NAME = "Quartermaster.tablet"
M.ROUND_END_HOOK_NAME = "Quartermaster.tablet.roundEnd"
-- Items one frame reads at most. The largest vanilla sub (Berilia: 1008 items, 107 item types) and its crew are
-- read in about 28 frames, under half a second at 60 frames per second.
M.ITEMS_PER_FRAME = 40
-- New rows one frame builds at most (each is a button and about six child components).
M.ROWS_PER_FRAME = 25
M.WINDOW_PATCH_ID = "Quartermaster.tablet.window"
M.HOTKEY_ENABLED_SETTING = "HotkeyEnabled"
M.HOTKEY_SETTING = "Hotkey"
M.WINDOW_SIZE = { 0.4, 0.55, } -- the tablet's own GuiFrame (relativesize in Items/quartermastertablet.xml)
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
local rows_sig = nil
local rows_version = 0 -- bumped whenever rows change
local last_scan = nil -- when the last scan pass ended
local pass = nil -- the scan pass in progress (manifest.new_pass)
local stats = nil -- { frames, total, worst } (milliseconds) of the pass timed for the console line
local report_pending = false -- a window opened and its console line is not printed yet
local was_open = false
local texts_cache = nil
local labels_cache = nil
local gene_words_cache = nil
local logged_errors = {}

-- Helpers ---------------------------------------------------------------------------------------------

local function get_time()
    if Timer ~= nil and Timer.GetTime ~= nil then
        local ok, t = pcall(function() return Timer.GetTime() end)
        if ok and type(t) == "number" then
            return t
        end
    end
    return os.clock()
end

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
    local value = try("TextManager.Get", function()
        return shared.localized_value(TextManager.Get(tag))
    end)
    if type(value) ~= "string" or value == "" or value == tag then
        return fallback
    end
    return value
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
            dead = text("quartermaster.dead", "[name] (dead)"),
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

local function row_height()
    local y_scale = (GUI ~= nil and GUI.yScale) or 1.0
    return math.max(24, math.floor(y_scale * 32))
end

local function line_height()
    local y_scale = (GUI ~= nil and GUI.yScale) or 1.0
    return math.max(20, math.floor(y_scale * 24))
end

-- Manifest --------------------------------------------------------------------------------------------

-- Ends the pass: a complete pass whose manifest differs from the shown one replaces it; an incomplete one keeps
-- the last complete manifest. The next pass starts REFRESH_INTERVAL later either way.
local function finish_pass(now)
    local done = pass
    pass = nil
    last_scan = now
    if not done.complete then return end
    local new_rows = manifest.build(done.records)
    local sig = manifest.signature(new_rows)
    if sig ~= rows_sig then
        rows = new_rows
        rows_sig = sig
        rows_version = rows_version + 1
    end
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
    render(view)
end

local function make_search_box(rect)
    if GUI.CreateFilterBox ~= nil then
        local ok, box = pcall(function() return GUI.CreateFilterBox(rect) end)
        if ok and box ~= nil then return box end
    end
    return GUI.TextBox(rect, "")
end

-- view: { item (nil for the hotkey's window), frame, root, list, search, close_button, query, expanded = { [pid] },
-- closed, is_hotkey, entries = { [pid] = cached row }, placeholders = { [tag] = block }, layout (what the list
-- holds, in order), width, dirty (rows left to build), rendered_version, rendered_query, rendered_scanning }.
local function build_view(item, frame)
    remove_stale_roots(frame)
    local texts = get_texts()
    local view = {
        item = item,
        frame = frame,
        query = "",
        expanded = {},
        closed = false,
        is_hotkey = false,
        entries = {},
        placeholders = {},
        layout = nil,
        width = nil,
        dirty = false,
        rendered_version = nil,
        rendered_query = nil,
        rendered_scanning = nil,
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

    local list = GUI.ListBox(GUI.RectTransform(Vector2(1.0, 0.85), root.RectTransform))
    list.UserData = "qm_list"
    view.list = list

    root.Recalculate()
    frame.Visible = true
    return view
end

-- Sets a text block's text only when it changed (entry[field] holds the text last set).
local function set_text(entry, field, block, value)
    if entry[field] == value then return end
    block.Text = make_rich_string(value, false)
    entry[field] = value
end

local function row_split(row, names)
    if not row.has_split then return "" end
    return manifest.format_split(row.by_variant, names, manifest.HEADER_SEPARATOR, row.variant_labels)
end

-- Builds a row's header (a button that expands it) and returns its cache entry.
local function add_row(view, row, names, width)
    local content = view.list.Content
    local entry = {}
    local button = GUI.Button(
        GUI.RectTransform(Point(width, row_height()), content.RectTransform),
        make_raw_lstring(""),
        GUI.Alignment.Left,
        "ListBoxElement"
    )
    button.UserData = "qm_row:" .. row.pid
    local pid = row.pid
    button.OnClicked = function()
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

    local name_block = GUI.TextBlock(GUI.RectTransform(Vector2(0.37, 1.0), layout.RectTransform),
        make_rich_string(row.name, false), nil, GUI.Style.Font, GUI.Alignment.CenterLeft)
    name_block.CanBeFocused = false
    name_block.UserData = "qm_name"

    entry.total_text = tostring(row.total)
    local total_block = GUI.TextBlock(GUI.RectTransform(Vector2(0.08, 1.0), layout.RectTransform),
        make_rich_string(entry.total_text, false), nil, GUI.Style.Font, GUI.Alignment.CenterRight)
    total_block.CanBeFocused = false
    total_block.UserData = "qm_total"
    entry.total_block = total_block

    entry.split_text = row_split(row, names)
    local split_block = GUI.TextBlock(GUI.RectTransform(Vector2(0.44, 1.0), layout.RectTransform),
        make_rich_string(entry.split_text, false), nil, GUI.Style.SmallFont or GUI.Style.Font, GUI.Alignment.CenterLeft)
    split_block.CanBeFocused = false
    split_block.AutoScaleHorizontal = true
    split_block.UserData = "qm_split"
    entry.split_block = split_block
    layout.Recalculate()
    return entry
end

-- Brings a built row's header up to date, writing only the texts that changed.
local function update_row(view, entry, row, names)
    set_text(entry, "marker_text", entry.marker, view.expanded[row.pid] and "-" or "+")
    set_text(entry, "total_text", entry.total_block, tostring(row.total))
    set_text(entry, "split_text", entry.split_block, row_split(row, names))
end

local function add_holder_line(view, row, line, names, texts, width)
    local content = view.list.Content
    local label = manifest.holder_label(line, texts)
    local detail = tostring(line.total)
    if row.has_split then
        detail = manifest.format_split(line.by_variant, names, manifest.HOLDER_SEPARATOR, row.variant_labels)
    end
    local layout = GUI.LayoutGroup(GUI.RectTransform(Point(width, line_height()), content.RectTransform), true,
        GUI.Anchor.CenterLeft)
    layout.Stretch = true
    layout.CanBeFocused = false
    layout.UserData = "qm_holder:" .. row.pid .. ":" .. tostring(line.key)
    local indent = GUI.TextBlock(GUI.RectTransform(Vector2(0.08, 1.0), layout.RectTransform), make_rich_string("", false))
    indent.CanBeFocused = false
    local name_block = GUI.TextBlock(GUI.RectTransform(Vector2(0.47, 1.0), layout.RectTransform),
        make_rich_string(label, false), nil, GUI.Style.SmallFont or GUI.Style.Font, GUI.Alignment.CenterLeft)
    name_block.CanBeFocused = false
    name_block.UserData = "qm_holder_name"
    local detail_block = GUI.TextBlock(GUI.RectTransform(Vector2(0.45, 1.0), layout.RectTransform),
        make_rich_string(detail, false), nil, GUI.Style.SmallFont or GUI.Style.Font, GUI.Alignment.CenterLeft)
    detail_block.CanBeFocused = false
    detail_block.AutoScaleHorizontal = true
    detail_block.UserData = "qm_holder_detail"
    layout.Recalculate()
    return layout
end

-- The text shown when no row is: "qm_scanning" while the first scan runs, else "qm_empty".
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

-- Brings the list up to date with the current manifest, the search text and the expanded rows, keeping the
-- scroll position (the search box itself is never rebuilt). Rows are built once and kept per item type; a row
-- whose counts changed gets only its changed texts. The list is cleared and refilled from the kept rows only
-- when what it shows, or its order, changed (a row shown or hidden, expanded or collapsed, or an expanded row's
-- holder lines changed); changes inside collapsed rows touch nothing.
render = function(view)
    local list = view.list
    local content = list.Content
    local width = content.Rect.Width
    if width <= 0 then
        width = math.floor(view.frame.Rect.Width * 0.8)
    end
    if view.width ~= width then
        -- Rows are sized in pixels: a new width builds them again.
        view.width = width
        view.entries = {}
        view.placeholders = {}
        view.layout = nil
    end
    local texts = get_texts()
    local names = get_quality_names()
    local scanning = rows == nil and pass ~= nil
    local shown = manifest.filter(rows or {}, view.query)
    local placed = {}
    local keys = {}
    local built = 0
    local dirty = false
    for _, row in ipairs(shown) do
        local entry = view.entries[row.pid]
        if entry == nil then
            if built >= M.ROWS_PER_FRAME then
                dirty = true
                break
            end
            entry = add_row(view, row, names, width)
            view.entries[row.pid] = entry
            built = built + 1
        else
            update_row(view, entry, row, names)
        end
        placed[#placed + 1] = entry.button
        if view.expanded[row.pid] then
            local sig = manifest.holders_signature(row)
            if entry.holders_sig ~= sig then
                entry.holder_lines = {}
                for _, line in ipairs(row.holders) do
                    entry.holder_lines[#entry.holder_lines + 1] = add_holder_line(view, row, line, names, texts, width)
                end
                entry.holders_sig = sig
            end
            for _, line_block in ipairs(entry.holder_lines) do
                placed[#placed + 1] = line_block
            end
            keys[#keys + 1] = row.pid .. "\1" .. sig
        else
            keys[#keys + 1] = row.pid
        end
    end
    if #shown == 0 then
        local tag = scanning and "qm_scanning" or "qm_empty"
        placed[1] = placeholder(view, tag, scanning and texts.scanning or texts.empty, width)
        keys[1] = "\2" .. tag
    end
    local layout = table.concat(keys, "\n")
    if layout ~= view.layout then
        local scroll = list.BarScroll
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
    view.dirty = dirty
    view.rendered_version = rows_version
    view.rendered_query = view.query
    view.rendered_scanning = scanning
end

-- Hotkey ----------------------------------------------------------------------------------------------

local function find_setting(kind, name)
    local ok, found, setting = pcall(function()
        return ConfigService.TryGetConfig(kind, SBQ.Package, name)
    end)
    if ok and found == true and setting ~= nil then return setting end
    return nil
end

-- The hotkey's two settings (Config/Settings.xml), or nil when LuaCs did not load them.
local function find_hotkey()
    if ConfigService == nil or SettingBase == nil or SettingControl == nil or SBQ.Package == nil then
        return nil
    end
    local enabled = find_setting(SettingBase.Boolean, M.HOTKEY_ENABLED_SETTING)
    local key = find_setting(SettingControl, M.HOTKEY_SETTING)
    if enabled == nil or key == nil then return nil end
    return { enabled = enabled, key = key, }
end

-- Typing in the chat, the console or any text box (the search box included) holds the keyboard: the hotkey
-- is then a letter being typed (CharacterHealth, CrewManager and DebugConsole check the same). A menu that blocks
-- the game's input (GUI.InputBlockingMenuOpen: the pause or settings menu, the console, the tab menu, the campaign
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

-- Per-frame check ("think"): cheap unless a window is open. While one is, a scan pass reads at most
-- ITEMS_PER_FRAME items per frame, a new pass starts REFRESH_INTERVAL after the last one ended, and a window
-- redraws only when the manifest, its search text or the scan state changed.
local function tick()
    if not active then return end
    local held = held_tablets()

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
        if view ~= nil and not view.closed then
            open[#open + 1] = view
        end
    end

    if hotkey ~= nil then
        local ok, err = pcall(hotkey_step, open)
        if not ok then
            log_error_once("hotkey", err)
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
        -- Closed: no scanning. A pass in progress is dropped.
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
        rows_sig = nil
        rows_version = rows_version + 1
        last_scan = nil
    end

    -- Time-gated only, so a scan that keeps failing is retried once per interval, not every frame.
    if pass == nil and (last_scan == nil or now - last_scan >= M.REFRESH_INTERVAL) then
        pass = manifest.new_pass(try, get_gene_words())
        stats = report_pending and { frames = 0, total = 0, worst = 0, } or nil
    end
    local finished = nil
    if pass ~= nil and manifest.step(pass, M.ITEMS_PER_FRAME) then
        finished = pass
        finish_pass(now)
    end

    local scanning = rows == nil and pass ~= nil
    for _, view in ipairs(open) do
        local query = view.search.Text
        if type(query) ~= "string" then query = "" end
        view.query = query
        if view.dirty or view.rendered_version ~= rows_version or view.rendered_query ~= query
            or view.rendered_scanning ~= scanning then
            render(view)
        end
    end

    if stats ~= nil then
        local ms = (M.clock() - started) * 1000
        stats.frames = stats.frames + 1
        stats.total = stats.total + ms
        if ms > stats.worst then stats.worst = ms end
        if finished ~= nil then
            if finished.complete then
                SBQ.log(string.format("manifest: %d items read, %d rows, scan %.1f ms over %d frames, worst frame %.1f ms",
                    finished.items_read, #(rows or {}), stats.total, stats.frames, stats.worst))
                report_pending = false
            end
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

-- True while a scan pass is in progress.
function M.is_scanning()
    return pass ~= nil
end

-- Round end ("roundEnd"): the hotkey's window closes and the manifest is forgotten, so the next round never shows
-- this round's counts (a campaign keeps its GameSession between rounds).
function M.round_end()
    hotkey_open = false
    pass = nil
    stats = nil
    was_open = false
    rows = nil
    rows_sig = nil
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
    rows_sig = nil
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
    remove_window_patch()
    -- The crew walk reads GameSession.CrewManager. Registering a type twice is harmless, and the store may not
    -- have loaded; a failure here shows up later as one logged scan error.
    for _, type_name in ipairs({ "Barotrauma.GameSession", "Barotrauma.CrewManager", "Barotrauma.CampaignMode", }) do
        pcall(function() LuaUserData.RegisterType(type_name) end)
    end
    hotkey = find_hotkey()
    if hotkey == nil then
        SBQ.log("hotkey setting not found (needs Lua For Barotrauma with mod settings); the hotkey is off.")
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
