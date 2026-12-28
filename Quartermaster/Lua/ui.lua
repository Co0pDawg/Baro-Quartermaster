-- Quartermaster window UI helpers, shared by the window (tablet.lua: the Manifest) and its list-with-cart tabs
-- (sell_tab.lua and buy_tab.lua): row heights, text blocks written only when their text changed, text cut to its
-- column, a list's layout kept or appended, placeholders and notes, row layouts, buttons and their labels' widths, a
-- quantity picker, a footer, item icons, money and template texts, the game's yes/no box and the game's short messages;
-- and the look of all of them ("The look" below): green terminal text on near-black.
-- Nothing here depends on selling or on the store feature. Loaded by tablet.lua via dofile; tabs reach it as the
-- window's ui (Quartermaster.tablet.ui). Client-side only.
-- luacheck: read globals Quartermaster GUI Vector2 Point TextManager Color LuaUserData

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

-- The look ----------------------------------------------------------------------------------------------------------
-- How the Manifest, Sell, Buy, Transfer and Trades screens look, decided here alone: the colours are terminal.lua's (by
-- name: "GREEN", "DIM", ...), the font the game's terminal font (GUI.Style.MonospacedFont) scaled so that a digit is as
-- wide as in the small font, which the number columns were measured for (docs/development.md, "The terminal look").
-- Everything is styled when it is built or when its state changes, never per frame. A write the game refuses leaves
-- that part as the game draws it.

-- font: the terminal font, nil when it is missing or cannot measure (each text then keeps the font it had before the
-- look, at its own scale); scale: its text scale; char: a character's width in pixels at that scale; version: bumped when
-- one of them or the game's scale changed (the windows are built again then); small, mono: the two fonts' sizes when
-- measured; x, y: the game's scale then; asked: how often look_version was asked since it last looked at them.
local look = { font = nil, scale = 1, char = 0, version = 0, small = nil, mono = nil, x = nil, y = nil, asked = 0, }
-- The sizes are looked at every so many times the version is asked for (once a frame by an open window).
M.LOOK_FRAMES = 60

local function colors()
    return SBQ.terminal ~= nil and SBQ.terminal.colors() or {}
end

-- GUIFont.Size (GUIFont.cs): it follows the resolution and mods that resize fonts.
local function font_size(name)
    local ok, size = pcall(function() return GUI.Style[name].Size end)
    return ok and size or nil
end

-- GUI.xScale and yScale (GUI.cs:168): they follow the resolution and the HUD scale. Two resolutions can share their fonts'
-- sizes and still give a window other widths, which its texts were fitted to when it was built.
local function gui_scale()
    local x, y = nil, nil
    pcall(function() x, y = GUI.xScale, GUI.yScale end)
    return x, y
end

-- The game's terminal font when a digit measures wider than 0, and the width of 10 digits; nil when missing,
-- unreadable or measuring zero (a font with no prefab draws nothing: GUIStyle.cs:236, GUIFont.cs:35-93).
function M.measure_mono()
    local font, width = nil, 0
    pcall(function()
        local mono = GUI.Style.MonospacedFont
        local x = mono.MeasureString(make_raw_lstring("0000000000")).X
        if type(x) == "number" and x > 0 then
            font, width = mono, x
        end
    end)
    return font, width
end

-- Measures the fonts: when a window is built, and when a size changed (look_version).
function M.measure_look()
    local font, scale, char = nil, 1, 0
    local x, y = gui_scale()
    local mono, now = M.measure_mono()
    if mono ~= nil then
        pcall(function()
            local was = GUI.Style.SmallFont.MeasureString(make_raw_lstring("0000000000")).X
            if type(was) == "number" and was > 0 then
                scale = math.min(1, was / now)
                char = now * scale / 10
                font = mono
            end
        end)
    end
    if look.version == 0 or (look.font == nil) ~= (font == nil) or look.scale ~= scale or look.char ~= char
        or look.x ~= x or look.y ~= y then
        look.version = look.version + 1
    end
    look.font, look.scale, look.char = font, scale, char
    look.small, look.mono = font_size("SmallFont"), font_size("MonospacedFont")
    look.x, look.y = x, y
end

-- The look's version, measured again when a font's size or the game's scale changed (looked at every LOOK_FRAMES calls, or now).
function M.look_version(now)
    look.asked = look.asked + 1
    if now or look.asked >= M.LOOK_FRAMES then
        look.asked = 0
        local x, y = gui_scale()
        if font_size("SmallFont") ~= look.small or font_size("MonospacedFont") ~= look.mono or x ~= look.x or y ~= look.y then
            M.measure_look()
        end
    end
    return look.version
end

-- A text block's colour in every state, a colour's name; greyed (Enabled off) it is DIM.
function M.paint(block, color)
    pcall(function()
        local c = colors()
        block.OverrideTextColor(c[color])
        block.PressedTextColor = c[color]
        block.HoverSelectedTextColor = c[color]
        block.DisabledTextColor = c.DIM
    end)
end

-- A text block in the look: size ({ X, Y } shares, or pixels) in parent_rt, green, not focusable; align defaults to
-- centre-left. is_title: one that has the normal font, not the small one, without the terminal font. With no user_data
-- it is a blank spacer, which needs no colour.
function M.text_block(parent_rt, size, value, user_data, align, is_title)
    local font = look.font or not is_title and GUI.Style.SmallFont or GUI.Style.Font
    local block = GUI.TextBlock(GUI.RectTransform(size, parent_rt), make_rich_string(value, false), nil, font,
        align or GUI.Alignment.CenterLeft)
    block.CanBeFocused = false
    block.UserData = user_data
    if user_data ~= nil then
        if look.font ~= nil then block.TextScale = look.scale end
        M.paint(block, "GREEN")
    end
    return block
end

-- A button's sprite tinted: idle, greyed (off), and green while hovered or selected. GUIButton hands every colour but
-- the disabled one on to the frame that draws the sprite (GUIButton.Frame).
local function tint(button, idle, off)
    pcall(function()
        local c = colors()
        button.Color = c[idle]
        button.HoverColor = c.GREEN
        button.SelectedColor = c.GREEN
        button.PressedColor = c[idle]
        button.DisabledColor = c[off]
        button.Frame.DisabledColor = c[off]
    end)
end

-- A button's label in the look, in the case it was written in: with a new font the label would take GUIButtonSmall's
-- capitals (style.xml's forceuppercase; GUITextBlock.Font, GUITextBlock.Text).
local no_capitals = nil -- the enum's No, looked up once
local function style_label(button)
    if look.font ~= nil then
        pcall(function()
            no_capitals = no_capitals or LuaUserData.CreateEnumTable("Barotrauma.ForceUpperCase").No
            button.ForceUpperCase = no_capitals
            button.TextBlock.Font = look.font
            button.TextBlock.TextScale = look.scale
        end)
    end
    M.paint(button.TextBlock, "GREEN")
end

-- A GUIButtonSmall: its sprite and its label green, greyed DIM.
function M.style_button(button)
    tint(button, "GREEN", "DIM")
    style_label(button)
end

-- A picture button that can be chosen (a category, the pin star): IDLE, green while chosen or hovered.
function M.style_icon(button)
    tint(button, "IDLE", "HOVER")
end

-- A picture button that does something (Locate): green, greyed DIM.
function M.style_action_icon(button)
    tint(button, "GREEN", "DIM")
end

-- A list's row that is a button (built with no style, so only its colours are drawn): clear until hovered or pressed.
function M.style_row(button)
    pcall(function()
        local c = colors()
        button.Color = c.CLEAR
        button.HoverColor = c.HOVER
        button.PressedColor = c.HOVER
        button.SelectedColor = c.CLEAR
    end)
end

-- A switch's button (built with no style) by its state (entry.mode, the one last shown): "on" (chosen) dark text on
-- green, "ok" green text, lit while hovered, "dim" (cannot be chosen) dim text. Each: idle, hovered, text.
local SWITCH_COLORS = {
    on = { "GREEN", "GREEN", "ON_TEXT", },
    ok = { "CLEAR", "HOVER", "GREEN", },
    dim = { "CLEAR", "CLEAR", "DIM", },
}

function M.style_switch(entry, mode)
    if entry.mode == mode then return end
    entry.mode = mode
    local b, names = entry.button, SWITCH_COLORS[mode]
    pcall(function()
        local c = colors()
        b.Color = c[names[1]]
        b.HoverColor = c[names[2]]
        b.PressedColor = c[names[2]]
        b.SelectedColor = c[names[1]]
    end)
    M.paint(b.TextBlock, names[3])
end

-- A switch's button, width of parent_rt and as tall as it; a label too long is scaled down to fit. Returns the entry
-- style_switch takes ({ button, mode }).
function M.switch_button(parent_rt, width, label, user_data)
    local button = GUI.Button(GUI.RectTransform(Vector2(width, 1.0), parent_rt), make_raw_lstring(label),
        GUI.Alignment.Center, nil)
    button.UserData = user_data
    pcall(function() button.TextBlock.AutoScaleHorizontal = true end)
    style_label(button)
    local entry = { button = button, mode = nil, }
    M.style_switch(entry, "ok")
    return entry
end

-- A text box: border, text and caret green, a hint in it (the search box's) dim.
function M.style_box(box)
    pcall(function()
        local c = colors()
        local frame = box.Frame
        frame.Color = c.GREEN
        frame.HoverColor = c.GREEN
        frame.SelectedColor = c.GREEN
        frame.PressedColor = c.GREEN
        frame.DisabledColor = c.DIM
        box.CaretColor = c.GREEN
    end)
    pcall(function()
        if look.font ~= nil then
            box.Font = look.font
            box.TextBlock.TextScale = look.scale
        end
        M.paint(box.TextBlock, "GREEN")
        for hint in iter_clr(box.TextBlock.Children) do
            if look.font ~= nil then
                hint.Font = look.font
                hint.TextScale = look.scale
            end
            M.paint(hint, "DIM")
        end
    end)
end

-- Near-black behind what parent_rt holds (a footer, a header row): its first child, out of its layout.
function M.backdrop(parent_rt)
    local frame = GUI.Frame(GUI.RectTransform(Vector2(1.0, 1.0), parent_rt), nil)
    frame.CanBeFocused = false
    frame.IgnoreLayoutGroups = true
    frame.UserData = "qm_backdrop"
    pcall(function()
        local c = colors()
        frame.Color = c.BACKGROUND
        frame.HoverColor = c.BACKGROUND
    end)
    return frame
end

-- A list near-black with a dim border. Its background's sprite is black and would hide the colour, so it is taken off
-- (GUIFrame then draws its rectangle in its colour); the padding is the list's own and stays.
local function style_list(list)
    pcall(function()
        local c = colors()
        local back = list.ContentBackground
        back.Color = c.BACKGROUND
        back.HoverColor = c.BACKGROUND
        back.SelectedColor = c.BACKGROUND
        back.PressedColor = c.BACKGROUND
        back.DisabledColor = c.BACKGROUND
        back.OutlineColor = c.DIM
        back.OutlineThickness = 1
        back.sprites = nil
    end)
end

-- Text scales ---------------------------------------------------------------------------------------------------------
-- Every character of the terminal font is as wide as a digit, so a number with commas, a slash or " mk", and a short
-- word, can be wider than in the font it had, where those are narrow. Such a text (never cut) is drawn a little smaller
-- when it does not fit its room: only while it does not fit, and never narrower than it was before the look.

-- The scale value needs in room pixels, and whether it is whole there; is_title as text_block's. nil: no terminal font.
function M.scale_for(value, room, is_title)
    local font, scale = look.font, look.scale
    if font ~= nil and #value * look.char <= room then return scale, true end
    local text = make_raw_lstring(value)
    local old = not is_title and GUI.Style.SmallFont or GUI.Style.Font
    if font == nil then return nil, old.MeasureString(text).X <= room end
    local full = font.MeasureString(text).X
    if full * scale <= room then return scale, true end
    local was = old.MeasureString(text).X
    return math.min(scale, math.max(room, was) / full), was <= room
end

-- Gives a block a scale (nil: the look's), writing it only when it is not the one it has (entry[field .. "_scale"]).
function M.set_scale(entry, field, block, scale)
    if look.font == nil then return end
    local key = field .. "_scale"
    scale = scale or look.scale
    if (entry[key] or look.scale) == scale then return end
    block.TextScale = scale
    entry[key] = scale
end

-- Gives a block the scale for value (scale_for), its room the block's width less trim pixels.
function M.fit_scale(entry, field, block, value, trim, is_title)
    if look.font == nil then return end
    M.set_scale(entry, field, block, (M.scale_for(value, block.Rect.Width - (trim or 0), is_title)))
end

-- Texts written only when they change ------------------------------------------------------------------------

-- Sets a text block's text only when it changed (entry[field] holds the text last set).
function M.set_text(entry, field, block, value)
    if entry[field] == value then return end
    block.Text = make_rich_string(value, false)
    entry[field] = value
end

-- set_text for a number or a short text that is never cut: scaled down while it does not fit (fit_scale). Once the
-- block's layout is recalculated.
function M.set_number(entry, field, block, value, trim, is_title)
    if entry[field] == value then return end
    M.set_text(entry, field, block, value)
    M.fit_scale(entry, field, block, value, trim, is_title)
end

-- fit_of for a name with a right-aligned number (just written: set_number) in the block after it: the name's own room, less
-- what the number runs left into it, so gap pixels at least stay between the two.
function M.fit_before(name, number, value, gap)
    local fit = M.fit_of(name)
    local pad, name_pad = number.Padding, name.Padding
    local right = pad ~= nil and pad.Z or 0
    local drawn = number.Font.MeasureString(make_raw_lstring(value)).X * number.TextScale
    local over = drawn + right + gap - number.Rect.Width
    fit.width = math.max(math.min(fit.width, fit.width + (name_pad ~= nil and name_pad.Z or 0) - over), 1)
    return fit
end

-- set_text for a block that scales itself (AutoScaleHorizontal): the game starts each new text at scale 1 and only
-- shrinks what is too wide (GUITextBlock.Text, SetTextPos), so the look's scale is put back as its upper limit.
function M.set_scaled(entry, field, block, value)
    if entry[field] == value then return end
    M.set_text(entry, field, block, value)
    M.cap_scale(block)
end

function M.cap_scale(block)
    if look.font ~= nil and block.TextScale > look.scale then block.TextScale = look.scale end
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
-- when its row is built or the text changes, never per frame. is_whole: a text of the mod's own that was whole in the
-- font it had (is_title as text_block's) is drawn smaller, not cut (scale_for).
function M.set_fit(entry, field, block, fit, value, is_whole, is_title)
    if entry[field] == value then return end
    local cut_field = field .. "_cut"
    local scale = nil
    if is_whole and look.font ~= nil and fit.width > 0 then
        local small, whole = M.scale_for(value, fit.width, is_title)
        if whole then scale, fit = small, { width = math.huge, font = fit.font, scale = small, } end
    end
    M.set_scale(entry, field, block, scale)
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

-- A list in the look, size of parent_rt.
function M.list(parent_rt, size, user_data)
    local list = GUI.ListBox(GUI.RectTransform(size, parent_rt))
    list.UserData = user_data
    M.keep_bar_space(list)
    style_list(list)
    return list
end

-- The text shown when no row is, by tag (kept in owner.placeholders): dim, a warning for a "..._failed" tag.
function M.placeholder(owner, tag, message, width)
    local block = owner.placeholders[tag]
    if block == nil then
        block = M.text_block(owner.list.Content.RectTransform, Point(width, M.row_height()), message, tag,
            GUI.Alignment.Center, true)
        M.paint(block, tag:find("_failed", 1, true) ~= nil and "WARN" or "DIM")
        M.fit_scale({}, "text", block, message, 0, true)
        owner.placeholders[tag] = block
    end
    return block
end

-- The note above the rows ("qm_partial"): message, written only when it changed.
function M.note(owner, message, width)
    local note = owner.note
    if note == nil then
        local block = M.text_block(owner.list.Content.RectTransform, Point(width, M.row_height()), "", "qm_partial",
            GUI.Alignment.Center)
        M.paint(block, "WARN")
        note = { block = block, text = "", }
        owner.note = note
    end
    M.set_number(note, "text", note.block, message)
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

-- A text block in a row: width of the row, not focusable (show_cut makes a cut one focusable); align and is_title as
-- text_block's.
function M.block(layout, width, user_data, align, is_title)
    return M.text_block(layout.RectTransform, Vector2(width, 1.0), "", user_data, align, is_title)
end

-- A small button in a row; a click runs on_click under try(context, fn) (the caller's error handling, logged once;
-- the context is user_data).
function M.button(layout, width, label, user_data, on_click, try)
    local button = GUI.Button(GUI.RectTransform(Vector2(width, 0.9), layout.RectTransform), make_raw_lstring(label),
        GUI.Alignment.Center, "GUIButtonSmall")
    button.UserData = user_data
    M.style_button(button)
    button.OnClicked = function()
        try(user_data, on_click)
        return true
    end
    return button
end

-- GUIButtonSmall's padding each side (Content/UI/style.xml:334-346).
M.BUTTON_PAD = 10

-- A label's width in pixels on a GUIButtonSmall: its text in capitals at GUIStyle.Font, which is as good as always
-- generous for a label in the look (its case is kept; docs/development.md, "The terminal look"), and pad pixels each
-- side (BUTTON_PAD when nil). A font that cannot measure counts 10 pixels a character.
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
    M.backdrop(footer.RectTransform)
    return footer
end

-- The footer's text (a cart's count and total): width of the footer.
function M.footer_text(footer, width, user_data)
    return M.block(footer, width, user_data, nil, true)
end

-- A button in the footer, as tall as it; a click runs on_click under try(context, fn), context the given one.
function M.footer_button(footer, width, label, user_data, context, on_click, try)
    local button = GUI.Button(GUI.RectTransform(Vector2(width, 1.0), footer.RectTransform), make_raw_lstring(label),
        GUI.Alignment.Center, "GUIButtonSmall")
    button.UserData = user_data
    M.style_button(button)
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
