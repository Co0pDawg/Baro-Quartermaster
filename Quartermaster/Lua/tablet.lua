-- Quartermaster Tablet window. The tablet item (Items/quartermastertablet.xml) carries an ItemComponent with
-- drawhudwhenequipped and its own GuiFrame (style ItemUI), like the Logbook's Terminal: the game itself shows
-- that frame while the tablet is in a hand slot (CharacterHUD.AddToGUIUpdateList) and gives it the native drag
-- handle. This file only fills the frame and keeps it current. Client-side only.
-- Loaded by Lua/Autorun/init.lua via dofile; attaches to the Quartermaster table.

local SBQ = Quartermaster
local core = SBQ.core
local shared = SBQ.shared
local manifest = dofile(SBQ.Path .. "/Lua/manifest.lua")

local M = {}
M.manifest = manifest

M.TABLET_ID = "quartermastertablet"
M.REFRESH_INTERVAL = 1.0 -- seconds between rescans while a tablet window is open
M.HOOK_NAME = "Quartermaster.tablet"

local ROOT_TAG = "qm_root"
local iter_clr = shared.iter_clr
local make_raw_lstring = shared.make_raw_lstring
local make_rich_string = shared.make_rich_string

-- Module state (reset on install / cl_reloadlua) ----------------------------------------------------

local active = false
local views = {} -- tablet item ID -> view { item, frame, root, list, search, query, expanded, closed, rendered_sig }
local rows = nil -- last complete manifest (array of rows), nil before the first complete scan
local rows_sig = nil
local last_scan = nil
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

local function get_texts()
    return {
        title = text("quartermaster.title", "Quartermaster"),
        loose = text("quartermaster.loose", "Loose in [room]"),
        outside = text("quartermaster.outside", "Outside"),
        unnamed_room = text("quartermaster.unnamedroom", "Unnamed room"),
        empty = text("quartermaster.empty", "Nothing found."),
        dead = text("quartermaster.dead", "[name] (dead)"),
    }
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

-- Rescans the crew's items. A scan that did not complete keeps the last complete manifest.
local function rescan(now)
    last_scan = now
    local records, complete = manifest.scan(try, get_gene_words())
    if not complete then return end
    rows = manifest.build(records)
    rows_sig = manifest.signature(rows)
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
    view.closed = true
    pcall(function() view.search.Deselect() end)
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

local function build_view(item, frame)
    remove_stale_roots(frame)
    local texts = get_texts()
    local view = {
        item = item,
        frame = frame,
        query = "",
        expanded = {},
        closed = false,
        rendered_sig = nil,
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

local function add_row(view, row, names, width)
    local content = view.list.Content
    local expanded = view.expanded[row.pid] == true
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

    local layout = GUI.LayoutGroup(GUI.RectTransform(Vector2(1.0, 1.0), button.RectTransform), true, GUI.Anchor.CenterLeft)
    layout.Stretch = true
    layout.RelativeSpacing = 0.01
    layout.CanBeFocused = false

    local marker = GUI.TextBlock(GUI.RectTransform(Vector2(0.04, 1.0), layout.RectTransform),
        make_rich_string(expanded and "-" or "+", false), nil, GUI.Style.Font, GUI.Alignment.Center)
    marker.CanBeFocused = false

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

    local total_block = GUI.TextBlock(GUI.RectTransform(Vector2(0.08, 1.0), layout.RectTransform),
        make_rich_string(tostring(row.total), false), nil, GUI.Style.Font, GUI.Alignment.CenterRight)
    total_block.CanBeFocused = false
    total_block.UserData = "qm_total"

    local split = row.has_split
        and manifest.format_split(row.by_variant, names, manifest.HEADER_SEPARATOR, row.variant_labels) or ""
    local split_block = GUI.TextBlock(GUI.RectTransform(Vector2(0.44, 1.0), layout.RectTransform),
        make_rich_string(split, false), nil, GUI.Style.SmallFont or GUI.Style.Font, GUI.Alignment.CenterLeft)
    split_block.CanBeFocused = false
    split_block.AutoScaleHorizontal = true
    split_block.UserData = "qm_split"
    layout.Recalculate()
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
end

-- Redraws the rows from the current manifest, keeping the scroll position, the expanded rows and the search
-- text (the search box itself is never rebuilt). Called only when the manifest or the search changed.
render = function(view)
    local list = view.list
    local scroll = list.BarScroll
    list.Content.ClearChildren()
    local texts = get_texts()
    local names = get_quality_names()
    local width = list.Content.Rect.Width
    if width <= 0 then
        width = math.floor(view.frame.Rect.Width * 0.8)
    end
    local shown = manifest.filter(rows or {}, view.query)
    if #shown == 0 then
        local empty = GUI.TextBlock(GUI.RectTransform(Point(width, row_height()), list.Content.RectTransform),
            make_rich_string(texts.empty, false), nil, GUI.Style.Font, GUI.Alignment.Center)
        empty.CanBeFocused = false
        empty.UserData = "qm_empty"
    end
    for _, row in ipairs(shown) do
        add_row(view, row, names, width)
        if view.expanded[row.pid] then
            for _, line in ipairs(row.holders) do
                add_holder_line(view, row, line, names, texts, width)
            end
        end
    end
    list.RecalculateChildren()
    list.UpdateScrollBarSize()
    list.BarScroll = scroll
    view.rendered_sig = rows_sig
    view.rendered_query = view.query
end

-- Per-frame check ("think"): cheap unless a tablet window is open. Rescans at most once per
-- REFRESH_INTERVAL, and redraws only when the manifest or the search text changed.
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
    if #open == 0 then return end

    local now = get_time()
    -- Time-gated only, so a scan that keeps failing is retried once per interval, not every frame.
    if last_scan == nil or now - last_scan >= M.REFRESH_INTERVAL then
        rescan(now)
    end
    for _, view in ipairs(open) do
        local query = view.search.Text
        if type(query) ~= "string" then query = "" end
        view.query = query
        if view.rendered_sig ~= rows_sig or view.rendered_query ~= query then
            render(view)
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

-- Registers the per-frame check. Re-running it (cl_reloadlua) replaces the hook under the same name, and the
-- first tick of the new load removes the previous load's window content from each tablet's frame.
function M.install()
    active = false
    views = {}
    rows = nil
    rows_sig = nil
    last_scan = nil
    labels_cache = nil
    gene_words_cache = nil
    logged_errors = {}
    -- The crew walk reads GameSession.CrewManager. Registering a type twice is harmless, and the store may not
    -- have loaded; a failure here shows up later as one logged scan error.
    for _, type_name in ipairs({ "Barotrauma.GameSession", "Barotrauma.CrewManager", }) do
        pcall(function() LuaUserData.RegisterType(type_name) end)
    end
    Hook.Add("think", M.HOOK_NAME, M.tick)
    active = true
    return true
end

return M
