-- Quartermaster window UI helpers, shared by the window (tablet.lua: the Manifest) and its list-with-cart tabs
-- (sell_tab.lua and buy_tab.lua): row heights, text blocks written only when their text changed, text cut to its
-- column, a list's layout kept or appended, placeholders and notes, row layouts, buttons and their labels' widths, a
-- quantity picker, a footer, item icons, money and template texts, the game's yes/no box and the game's short messages.
-- Nothing here depends on selling or on the store feature. Loaded by tablet.lua via dofile; tabs reach it as the
-- window's ui (Quartermaster.tablet.ui). Client-side only.
-- luacheck: read globals Quartermaster GUI Vector2 Point TextManager Color

local SBQ = Quartermaster
local shared = SBQ.shared
local iter_clr = shared.iter_clr
local make_raw_lstring = shared.make_raw_lstring
local make_rich_string = shared.make_rich_string

local M = {}

-- Sizes ---------------------------------------------------------------------------------------------------------

function M.row_height()
    local y_scale = (GUI ~= nil and GUI.yScale) or 1.0
    return math.max(24, math.floor(y_scale * 32))
end

function M.line_height()
    local y_scale = (GUI ~= nil and GUI.yScale) or 1.0
    return math.max(20, math.floor(y_scale * 24))
end

-- Texts written only when they change ------------------------------------------------------------------------

-- Sets a text block's text only when it changed (entry[field] holds the text last set).
function M.set_text(entry, field, block, value)
    if entry[field] == value then return end
    block.Text = make_rich_string(value, false)
    entry[field] = value
end

-- Sets a button's Enabled only when it changed (entry[field] holds the value last set).
function M.set_enabled(entry, field, button, value)
    if entry[field] == value then return end
    button.Enabled = value
    entry[field] = value
end

-- Cut text ---------------------------------------------------------------------------------------------
-- A row's name and split, and a holder line's label and detail, are cut to their column with "..." at the end
-- (store.lua measures its owned text the same way), the whole text in the block's tooltip.

local ELLIPSIS = "..."
-- The separator in the split texts ("·", manifest.HEADER_SEPARATOR, set by the window: set_separator), dropped with
-- spaces before a "...". It is two bytes under reference Lua, whose strings are UTF-8 bytes, and one character under
-- MoonSharp, whose are UTF-16.
local SEPARATOR = "·"
local BYTE_STRINGS = #SEPARATOR > 1

function M.set_separator(separator)
    SEPARATOR = (separator:gsub("%s", ""))
    BYTE_STRINGS = #SEPARATOR > 1
end

-- What fitting a text into a block needs, read once the block's layout is recalculated: its usable width in
-- pixels (its Rect less its padding), its font and its text scale (GUITextBlock draws Font.MeasureString's size
-- times TextScale).
function M.fit_of(block)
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
function M.cut_text(fit, value)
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
function M.show_cut(block, fit, value, was_cut)
    local shown, cut = M.cut_text(fit, value)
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
function M.set_fit(entry, field, block, fit, value)
    if entry[field] == value then return end
    local cut_field = field .. "_cut"
    entry[cut_field] = M.show_cut(block, fit, value, entry[cut_field] == true)
    entry[field] = value
end

-- Lists ---------------------------------------------------------------------------------------------------------
-- A list's owner (the window's view, a tab's panel) holds: list (the GUIListBox), layout (what the list holds, a
-- key), placeholders ({ [tag] = block }) and note (the partial-count note's { block, text }).

-- A list keeps its scroll bar's space whether the bar shows or not (GUIListBox.UpdateDimensions, GUIListBox.cs:531). Its
-- rows are sized in pixels to its content, which the game otherwise widens when the bar hides (the rows fit) and
-- narrows when it shows: a list shown as its rows come (append_layout) would be built again from nothing each time
-- its bar came or went, without end.
function M.keep_bar_space(list)
    list.KeepSpaceForScrollBar = true
end

-- The text shown when no row is, by tag (kept in owner.placeholders).
function M.placeholder(owner, tag, message, width)
    local block = owner.placeholders[tag]
    if block == nil then
        block = GUI.TextBlock(GUI.RectTransform(Point(width, M.row_height()), owner.list.Content.RectTransform),
            make_rich_string(message, false), nil, GUI.Style.Font, GUI.Alignment.Center)
        block.CanBeFocused = false
        block.UserData = tag
        owner.placeholders[tag] = block
    end
    return block
end

-- The note above the rows ("qm_partial"): message, written only when it changed.
function M.note(owner, message, width)
    local note = owner.note
    if note == nil then
        local block = GUI.TextBlock(GUI.RectTransform(Point(width, M.row_height()), owner.list.Content.RectTransform),
            make_rich_string(message, false), nil, GUI.Style.SmallFont or GUI.Style.Font, GUI.Alignment.Center)
        block.CanBeFocused = false
        block.UserData = "qm_partial"
        note = { block = block, text = message, }
        owner.note = note
    end
    M.set_text(note, "text", note.block, message)
    return note.block
end

-- Puts placed (GUI components, in order) into the list when layout (a key for them) differs from what it holds,
-- keeping the scroll position.
function M.apply_layout(owner, placed, layout)
    if layout == owner.layout then return end
    local list = owner.list
    local content = list.Content
    local scroll = list.BarScroll
    owner.layout = nil -- cleared: a throw below must not leave it matching what the list no longer holds
    content.ClearChildren()
    local content_rt = content.RectTransform
    for _, comp in ipairs(placed) do
        comp.RectTransform.Parent = content_rt
    end
    list.RecalculateChildren()
    list.UpdateScrollBarSize()
    list.BarScroll = scroll
    owner.layout = layout
end

-- While a list shows no rows yet, the rows its walk has placed so far (walk.placed, walk.n), shown as they come: the
-- list is cleared once when the walk first shows some, and after that only the rows new since the last frame are added
-- (walk.applied), so a long first walk is not laid out again every frame.
function M.append_layout(owner, walk)
    local list = owner.list
    local scroll = list.BarScroll
    if walk.applied == nil then
        owner.layout = nil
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

-- Whether the frame may build one more row or line: the first of the frame always, then while fewer than limit are
-- built and the frame's budget (deadline, on clock) has not passed.
function M.may_build(walk, deadline, clock, limit)
    return walk.built == 0 or (walk.built < limit and clock() < deadline)
end

-- Rows ----------------------------------------------------------------------------------------------------------

-- A row of a list: a horizontal layout group width pixels wide and height high, out of the list until the redraw
-- places it (at once, so a build that throws leaves nothing behind); not focusable, so the list never hovers or
-- selects it.
function M.row(list, width, height, user_data)
    local layout = GUI.LayoutGroup(GUI.RectTransform(Point(width, height), list.Content.RectTransform), true,
        GUI.Anchor.CenterLeft)
    layout.RectTransform.Parent = nil
    layout.Stretch = true
    layout.CanBeFocused = false
    layout.UserData = user_data
    return layout
end

-- A text block in a row: width of the row, not focusable (show_cut makes a cut one focusable); align and font
-- default to centre-left and the small font.
function M.block(layout, width, user_data, align, font)
    local block = GUI.TextBlock(GUI.RectTransform(Vector2(width, 1.0), layout.RectTransform), make_rich_string("", false),
        nil, font or GUI.Style.SmallFont or GUI.Style.Font, align or GUI.Alignment.CenterLeft)
    block.CanBeFocused = false
    block.UserData = user_data
    return block
end

-- A small button in a row; a click runs on_click under try(context, fn) (the caller's error handling, logged once;
-- the context is user_data).
function M.button(layout, width, label, user_data, on_click, try)
    local button = GUI.Button(GUI.RectTransform(Vector2(width, 0.9), layout.RectTransform), make_raw_lstring(label),
        GUI.Alignment.Center, "GUIButtonSmall")
    button.UserData = user_data
    button.OnClicked = function()
        try(user_data, on_click)
        return true
    end
    return button
end

-- GUIButtonSmall's padding each side (Content/UI/style.xml:334-346).
M.BUTTON_PAD = 10

-- A label's width in pixels on a GUIButtonSmall: its text in capitals at GUIStyle.Font (the style names none), which is
-- generous for a label set when its button is built (it keeps its case), and pad pixels each side (BUTTON_PAD when
-- nil). A font that cannot measure counts 10 pixels a character.
function M.button_px(label, pad)
    local caps = string.upper(label)
    local ok, x = pcall(function() return GUI.Style.Font.MeasureString(make_raw_lstring(caps)).X end)
    if not ok or type(x) ~= "number" then x = 10 * #caps end
    return x + 2 * (pad or M.BUTTON_PAD)
end

-- A quantity picker in a row: less ("-"), the quantity, more ("+"), all and none, each button's UserData prefix ..
-- "less", "more", "all", "none" and the quantity's prefix .. "qty". on: { less, more, all, none } click handlers.
-- Returns { less, qty, more, all, none }.
function M.picker(layout, prefix, all_label, none_label, on, try)
    local p = {}
    p.less = M.button(layout, 0.05, "-", prefix .. "less", on.less, try)
    p.qty = M.block(layout, 0.05, prefix .. "qty", GUI.Alignment.Center)
    p.more = M.button(layout, 0.05, "+", prefix .. "more", on.more, try)
    p.all = M.button(layout, 0.07, all_label, prefix .. "all", on.all, try)
    p.none = M.button(layout, 0.07, none_label, prefix .. "none", on.none, try)
    return p
end

-- An item's icon in a row, size (a share of the row's width and height), the sprite scaled to fit. Returns false,
-- leaving nothing in the row, when there is no icon or it cannot be shown.
function M.icon(layout, sprite, size, user_data)
    if sprite == nil then return false end
    local rt = nil
    local ok = pcall(function()
        rt = GUI.RectTransform(Vector2(size[1], size[2]), layout.RectTransform)
        local image = GUI.Image(rt, sprite, true)
        image.CanBeFocused = false
        image.UserData = user_data
    end)
    if not ok and rt ~= nil then pcall(function() rt.Parent = nil end) end
    return ok
end

-- Footer ----------------------------------------------------------------------------------------------------------

-- A panel's footer: a horizontal row 0.08 of the panel high, its children stretched to its width.
function M.footer(parent_rt, user_data)
    local footer = GUI.LayoutGroup(GUI.RectTransform(Vector2(1.0, 0.08), parent_rt), true, GUI.Anchor.CenterLeft)
    footer.Stretch = true
    footer.RelativeSpacing = 0.02
    footer.UserData = user_data
    return footer
end

-- The footer's text (a cart's count and total): width of the footer, the normal font.
function M.footer_text(footer, width, user_data)
    local block = GUI.TextBlock(GUI.RectTransform(Vector2(width, 1.0), footer.RectTransform), make_rich_string("", false),
        nil, GUI.Style.Font, GUI.Alignment.CenterLeft)
    block.CanBeFocused = false
    block.UserData = user_data
    return block
end

-- A button in the footer, as tall as it; a click runs on_click under try(context, fn), context the given one.
function M.footer_button(footer, width, label, user_data, context, on_click, try)
    local button = GUI.Button(GUI.RectTransform(Vector2(width, 1.0), footer.RectTransform), make_raw_lstring(label),
        GUI.Alignment.Center, "GUIButtonSmall")
    button.UserData = user_data
    button.OnClicked = function()
        try(context, on_click)
        return true
    end
    return button
end

-- Texts ---------------------------------------------------------------------------------------------------------

function M.format_money(amount)
    local ok, value = pcall(function() return shared.localized_value(TextManager.FormatCurrency(amount)) end)
    if ok and type(value) == "string" and value ~= "" then return value end
    return tostring(amount) .. " mk"
end

-- An amount of money without its currency ("1,500"; TextManager.FormatCurrency's second argument, includeCurrencySymbol),
-- for a column whose title says the unit. The amount alone when the game cannot format it.
function M.format_amount(amount)
    local ok, value = pcall(function() return shared.localized_value(TextManager.FormatCurrency(amount, false)) end)
    if ok and type(value) == "string" and value ~= "" then return value end
    return tostring(amount)
end

-- template with [count] and [money] filled in.
function M.fill(template, count, money)
    local s = template:gsub("%[count%]", tostring(count))
    if money ~= nil then s = s:gsub("%[money%]", (money:gsub("%%", "%%%%"))) end
    return s
end

-- A short message in the game's own style (GUI.AddMessage(string, Color), GUI.cs:2647), in colour c ({ r, g, b, a }).
function M.say(message, c)
    pcall(function() GUI.AddMessage(message, Color(c[1], c[2], c[3], c[4])) end)
end

-- The game's yes/no box ---------------------------------------------------------------------------------------------

-- A GUIMessageBox's button i (1-based): Buttons reaches Lua as a table, or as a 0-based list once its type is
-- registered.
function M.box_button(box, i)
    local buttons = box.Buttons
    if type(buttons) == "table" then return buttons[i] end
    return buttons[i - 1]
end

-- Whether the yes/no box is provably still open: not Closed (GUIMessageBox.cs:89) and still in the game's list of
-- boxes (GUIMessageBox.MessageBoxes, :23, reached as GUI.MessageBox.MessageBoxes through LuaCs's GUI.MessageBox
-- static, DefaultLib/LibClient.lua:57). GUIMessageBox.CloseAll only clears that list and leaves Closed false
-- (:734-736), so a box it closed is not open; one that cannot be read is not provably open either. Returns whether
-- it is open, and whether that could be read.
function M.box_open(box)
    local ok, open = pcall(function()
        if box.Closed == true then return false end
        for b in iter_clr(GUI.MessageBox.MessageBoxes) do
            if b == box then return true end
        end
        return false
    end)
    return ok and open == true, ok
end

return M
