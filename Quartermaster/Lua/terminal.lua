-- Quartermaster terminal screen and key machinery, shared by the Outpost menu (outpost_menu.lua) and the Outpost
-- add-on's Manager tab (Quartermaster-Outpost/Lua/manager_tab.lua): near-black panel with green monospaced text
-- (GUI.Style.MonospacedFont), colours, show/block/row/line_button, the layout (title, rule, status columns, numbered
-- command lines, log, prompt with Y/N and blinking cursor), and number/Y/N/0 key handling.
--
-- Key timing and guards: order inside one game tick is PlayerInput, the hotbar (CharacterInventory.UpdateSlotInput),
-- then the think hook. While a terminal screen shows and nothing else wants the keys (no text box typing, no menu that
-- blocks input, no command menu, no conversation, no covering message box), render arms keys for ARM_SECONDS; the next
-- tick the ONE Before patch on UpdateSlotInput skips the hotbar (PreventExecution) only when a key that screen takes
-- (numbers 1..count, 0 row/numpad when has_back is set, and Y/N while asking) is hit and nothing else took the keys
-- since, and the screen's tick acts on that press: one press never does both. A press is dropped only in the one tick
-- that also hides the screen or gives the keys to something else (a click landing with it), and with another slot's
-- key pressed in the very same tick. What the patch acts on expires by itself after ARM_SECONDS once the screen stops
-- refreshing it (closed, put away, broken, round over, think not running). Y/N never act until the question has been
-- drawn at least once (so Y landing in the same tick as the click that asked does nothing).
--
-- Installed with the window (tablet.lua); reached by add-ons as Quartermaster.terminal. Client-side only.
-- luacheck: read globals Quartermaster GUI Vector2 Point Color LuaUserData Hook PlayerInput Keys

local M = {}

-- Seconds the keys stay a terminal screen's after the last frame that found them free (what the hotbar patch acts on).
M.ARM_SECONDS = 0.25
-- Seconds the cursor is shown, then hidden.
M.BLINK_SECONDS = 0.5
-- Log lines shown at least (on a low panel every line gets lower first, lay_out), and kept.
M.MIN_LOG = 4
M.LOG_KEEP = 50
-- The panel's inner area (share of the panel), status column spacing, command columns and prompt columns.
M.INSET = 0.94
M.STATUS_DOTS = 2
M.STATUS_GAP = 3
M.COLUMNS = { command = 0.52, note = 0.48, }
M.PROMPT_COLUMNS = { text = 0.6, yes = 0.2, no = 0.2, }
M.RULE = string.rep("-", 48)
-- The one hotbar patch's identifier (Hook.Patch replaces one of the same identifier on the same method).
M.HOTBAR_PATCH_ID = "Quartermaster.terminal.hotbar"
-- The colours: the panel, the text, a dimmed line, a picture button at rest (brighter than a
-- dimmed line, well below GREEN), a warning, a hovered line, clear, and dark text on green highlight.
M.BACKGROUND = { 6, 14, 8, 245, }
M.GREEN = { 90, 230, 110, 255, }
M.DIM = { 60, 140, 74, 255, }
M.IDLE = { 62, 165, 80, 255, }
M.WARN = { 235, 190, 80, 255, }
M.HOVER = { 22, 60, 30, 200, }
M.CLEAR = { 0, 0, 0, 0, }
M.ON_TEXT = { 6, 16, 8, 255, }

-- Module state (reset on install) -------------------------------------------------------------------------------------

local qm, win, ui, shared = nil, nil, nil, nil
local armed_until, armed_view, armed_tab, armed_handler = nil, nil, nil, nil
local hotbar_took = false
local keys_at, keys_free_now = nil, false
local keys = nil
local patched = false
local statics = nil
local colors = nil
local keys_failed_logged = false
local mono_ver, mono_cached = nil, nil

local COLOR_NAMES = { "BACKGROUND", "GREEN", "DIM", "IDLE", "WARN", "HOVER", "CLEAR", "ON_TEXT", }

-- Colours & text helpers ----------------------------------------------------------------------------------------------

function M.colors()
    if colors == nil then
        colors = {}
        for _, name in ipairs(COLOR_NAMES) do
            local c = M[name]
            pcall(function() colors[name] = Color(c[1], c[2], c[3], c[4]) end)
        end
    end
    return colors
end

function M.mono_font()
    local ver = ui ~= nil and ui.look_version() or 0
    if mono_ver ~= ver then
        mono_ver = ver
        mono_cached = ui ~= nil and (ui.measure_mono()) or nil
    end
    if mono_cached ~= nil then return mono_cached end
    return GUI.Style.Font
end

-- A text block's text and colour, each written only when it changed (entry: the block's cache). The colour goes to
-- every state: a button hands its own (hovered, pressed) down to its text, whose default then is black
-- (GUIButton.cs:413).
function M.show(entry, value, color)
    if entry.text ~= value then
        entry.text = value
        entry.block.Text = shared.make_rich_string(value, false)
    end
    if entry.color ~= color then
        entry.color = color
        local c = M.colors()[color]
        if c ~= nil then
            pcall(function()
                entry.block.OverrideTextColor(c)
                entry.block.PressedTextColor = c
                entry.block.HoverSelectedTextColor = c
            end)
        end
    end
end

function M.block(parent_rt, share, user_data, font)
    local b = GUI.TextBlock(GUI.RectTransform(Vector2(share, 1.0), parent_rt), shared.make_rich_string("", false), nil,
        font, GUI.Alignment.CenterLeft)
    b.CanBeFocused = false
    b.UserData = user_data
    -- Too long for its place: scaled down to fit, never drawn over the next.
    pcall(function() b.AutoScaleHorizontal = true end)
    return { block = b, text = "", color = nil, }
end

function M.row(sv, height, user_data)
    local r = GUI.LayoutGroup(GUI.RectTransform(Point(sv.width, height), sv.content.RectTransform), true,
        GUI.Anchor.CenterLeft)
    r.Stretch = true
    r.CanBeFocused = false
    r.UserData = user_data
    return r
end

-- A line that can be clicked: a button with no style (no sprite: only its colours, clear until hovered).
function M.line_button(parent_rt, size, user_data, on_click, is_live, context)
    local b = GUI.Button(GUI.RectTransform(size, parent_rt), shared.make_raw_lstring(""), GUI.Alignment.CenterLeft, nil)
    b.UserData = user_data
    local c = M.colors()
    pcall(function()
        b.Color = c.CLEAR
        b.HoverColor = c.HOVER
        b.PressedColor = c.HOVER
        b.SelectedColor = c.CLEAR
    end)
    b.OnClicked = function()
        if is_live == nil or is_live() then win.try(context or "Terminal.click", on_click) end
        return true
    end
    return b
end

-- Formats columns (array of arrays of { name, value }; value nil is a line without one) into aligned monospaced lines,
-- each column's names at its left and values at its right with dots between. Every line has the same character length.
function M.format_columns(columns)
    local widths, count = {}, 0
    for c, column in ipairs(columns) do
        local w = 0
        for _, stat in ipairs(column) do
            local sw = #stat.name
            if stat.value ~= nil then sw = sw + #stat.value + M.STATUS_DOTS + 2 end
            if sw > w then w = sw end
        end
        widths[c] = w
        if #column > count then count = #column end
    end
    local gap = string.rep(" ", M.STATUS_GAP)
    local lines = {}
    for r = 1, count do
        local parts = {}
        for c, column in ipairs(columns) do
            local stat = column[r]
            if stat == nil then
                parts[c] = string.rep(" ", widths[c])
            elseif stat.value ~= nil then
                local dots = math.max(M.STATUS_DOTS, widths[c] - #stat.name - #stat.value - 2)
                parts[c] = stat.name .. " " .. string.rep(".", dots) .. " " .. stat.value
            else
                parts[c] = stat.name .. string.rep(" ", math.max(0, widths[c] - #stat.name))
            end
        end
        lines[r] = table.concat(parts, gap)
    end
    return lines
end

-- Screen layout -------------------------------------------------------------------------------------------------------

-- The dark terminal panel, built hidden in view.body (plain tabs stretch it to full width).
function M.build_panel(view, user_data)
    local panel = GUI.Frame(GUI.RectTransform(Vector2(1.0, 1.0), view.body.RectTransform), nil)
    panel.UserData = user_data
    panel.Visible = false
    panel.IgnoreLayoutGroups = true
    panel.CanBeFocused = false
    local c = M.colors()
    pcall(function()
        panel.Color = c.BACKGROUND
        panel.HoverColor = c.BACKGROUND
    end)
    return { panel = panel, content = nil, width = nil, cmd = {}, cmd_list = {}, logs = {}, }
end

-- Lays out a terminal screen inside sv.panel when its size, status line count or command list changed.
-- spec: { prefix, status_n, keys = { key1, ... }, keys_n (optional), on_pick = function(i), on_yes, on_no, is_live,
-- context }. Returns true when rebuilt.
function M.lay_out(sv, spec)
    local w, h = sv.panel.Rect.Width, sv.panel.Rect.Height
    local status_n = spec.status_n
    local cmd_keys = spec.keys
    local cmd_n = spec.keys_n or #cmd_keys
    if sv.laid_w == w and sv.laid_h == h and sv.laid_n == status_n and sv.laid_keys_n == cmd_n then
        local same = true
        local prev = sv.laid_keys
        for i = 1, cmd_n do
            if prev[i] ~= cmd_keys[i] then
                same = false
                break
            end
        end
        if same then return false end
    end
    sv.laid_w, sv.laid_h, sv.laid_n = w, h, status_n
    local keys_copy = {}
    for i = 1, cmd_n do keys_copy[i] = cmd_keys[i] end
    sv.laid_keys, sv.laid_keys_n = keys_copy, cmd_n
    sv.logs_version = nil
    if sv.content ~= nil then
        local old = sv.content
        pcall(function() old.RectTransform.Parent = nil end)
    end
    local prefix = spec.prefix
    local content = GUI.LayoutGroup(GUI.RectTransform(Vector2(M.INSET, M.INSET), sv.panel.RectTransform,
        GUI.Anchor.Center), false)
    content.CanBeFocused = false
    content.UserData = prefix .. "_content"
    sv.content = content
    sv.width = math.max(1, math.floor(w * M.INSET))
    local inner_h = math.max(1, math.floor(h * M.INSET))
    local fixed = 2 + status_n + 1 + cmd_n + 1 + 1
    local line_h = math.max(1, math.min(ui.line_height(), math.floor(inner_h / (fixed + M.MIN_LOG))))
    local log_n = math.max(0, math.floor(inner_h / line_h) - fixed)
    local font = M.mono_font()
    sv.title = M.block(M.row(sv, line_h, prefix .. "_title").RectTransform, 1.0, prefix .. "_title_text", font)
    sv.rule = M.block(M.row(sv, line_h, prefix .. "_rule").RectTransform, 1.0, prefix .. "_rule_text", font)
    sv.stats = {}
    for r = 1, status_n do
        sv.stats[r] = M.block(M.row(sv, line_h, prefix .. "_status:" .. r).RectTransform, 1.0,
            prefix .. "_status_text", font)
    end
    M.row(sv, line_h, prefix .. "_gap")
    sv.cmd = {}
    sv.cmd_list = {}
    local on_pick = spec.on_pick
    for i = 1, cmd_n do
        local key = cmd_keys[i]
        local idx = i
        local b = M.line_button(content.RectTransform, Point(sv.width, line_h), prefix .. "_cmd:" .. key,
            function() on_pick(idx) end, spec.is_live, spec.context)
        local inner = GUI.LayoutGroup(GUI.RectTransform(Vector2(1.0, 1.0), b.RectTransform), true, GUI.Anchor.CenterLeft)
        inner.Stretch = true
        inner.CanBeFocused = false
        local entry = {
            button = b,
            left = M.block(inner.RectTransform, M.COLUMNS.command, prefix .. "_cmd_text", font),
            right = M.block(inner.RectTransform, M.COLUMNS.note, prefix .. "_cmd_note", font),
        }
        sv.cmd[key] = entry
        sv.cmd_list[i] = entry
    end
    M.row(sv, line_h, prefix .. "_gap")
    sv.logs = {}
    for i = 1, log_n do
        sv.logs[i] = M.block(M.row(sv, line_h, prefix .. "_log:" .. i).RectTransform, 1.0, prefix .. "_log_text", font)
    end
    local prompt = M.row(sv, line_h, prefix .. "_prompt")
    sv.prompt = M.block(prompt.RectTransform, M.PROMPT_COLUMNS.text, prefix .. "_prompt_text", font)
    local yes = M.line_button(prompt.RectTransform, Vector2(M.PROMPT_COLUMNS.yes, 1.0), prefix .. "_yes",
        spec.on_yes, spec.is_live, spec.context)
    if spec.on_yes_down ~= nil then
        pcall(function()
            yes.OnButtonDown = function()
                if spec.is_live == nil or spec.is_live() then
                    win.try(spec.context or "Terminal.click", spec.on_yes_down)
                end
                return true
            end
        end)
    end
    local no = M.line_button(prompt.RectTransform, Vector2(M.PROMPT_COLUMNS.no, 1.0), prefix .. "_no",
        spec.on_no, spec.is_live, spec.context)
    sv.yes = { block = yes.TextBlock, text = nil, color = nil, button = yes, }
    sv.no = { block = no.TextBlock, text = nil, color = nil, button = no, }
    pcall(function()
        yes.TextBlock.Font = font
        no.TextBlock.Font = font
        yes.TextBlock.AutoScaleHorizontal = true
        no.TextBlock.AutoScaleHorizontal = true
    end)
    sv.asking = nil
    pcall(function() content.Recalculate() end)
    return true
end

-- Writes the newest log lines to sv.logs only when log_version changed.
function M.draw_log(sv, log, log_version)
    local n = #sv.logs
    if sv.logs_version == log_version then return end
    sv.logs_version = log_version
    local total = #log
    for i = 1, n do
        local item = log[total - n + i]
        M.show(sv.logs[i], item ~= nil and ("> " .. item.text) or "", (item ~= nil and item.warn) and "WARN" or "GREEN")
    end
end

-- Draws the prompt: the question with [Y] YES / [N] NO (marking question.shown = true once drawn), or a blinking "> _".
function M.draw_prompt(sv, question, question_text, yes_text, no_text, now)
    local asking = question ~= nil
    if sv.asking ~= asking then
        sv.asking = asking
        sv.yes.button.Visible = asking
        sv.no.button.Visible = asking
    end
    if asking then
        M.show(sv.prompt, question_text, "GREEN")
        M.show(sv.yes, yes_text, "GREEN")
        M.show(sv.no, no_text, "GREEN")
        question.shown = true
    else
        local on = math.floor(now / M.BLINK_SECONDS) % 2 == 0
        M.show(sv.prompt, on and "> _" or ">", "GREEN")
    end
end

-- Keys & hotbar patch -------------------------------------------------------------------------------------------------

local function notify_keys_off(on_keys_off)
    if on_keys_off ~= nil then pcall(on_keys_off) end
end

-- The engine's statics the key check reads, and the keys (0..9 row and numpad, Y and N), looked up once (a failure:
-- the keys stay off, said once).
function M.ensure_keys(on_keys_off)
    if keys ~= nil then
        if keys == false then notify_keys_off(on_keys_off) end
        return keys ~= false
    end
    local ok, err = pcall(function()
        local k = {}
        for i = 0, 9 do
            local row_k, pad_k = Keys["D" .. i], Keys["NumPad" .. i]
            if row_k == nil or pad_k == nil then error("the number keys are not readable", 0) end
            k[i] = { row_k, pad_k, }
        end
        k.yes, k.no = Keys.Y, Keys.N
        if k.yes == nil or k.no == nil then error("Y and N are not readable", 0) end
        statics = {
            crew = LuaUserData.CreateStatic("Barotrauma.CrewManager"),
            conversation = LuaUserData.CreateStatic("Barotrauma.ConversationAction"),
            box_types = { GUI.MessageBox.Type.InGame, GUI.MessageBox.Type.Vote, GUI.MessageBox.Type.Hint, },
        }
        if statics.crew == nil or statics.conversation == nil then error("the key checks' types were not found", 0) end
        keys = k
    end)
    if not ok then
        keys = false
        if not keys_failed_logged then
            keys_failed_logged = true
            qm.log("the terminal number keys are off: " .. tostring(err))
        end
        notify_keys_off(on_keys_off)
    end
    return keys ~= false
end

local function read_box_closed(box)
    return box.Closed
end

local function read_box_type(box)
    return box.MessageBoxType
end

local function is_box_covering(box)
    if box == nil then return false end
    local has_closed, closed = pcall(read_box_closed, box)
    if has_closed and closed == true then return false end
    local ok, kind = pcall(read_box_type, box)
    if ok then
        local types = statics.box_types
        for i = 1, #types do
            if kind == types[i] then return false end
        end
    end
    return true
end

-- A message box that covers the screen: any but an in-game notification, a vote or a hint (a conversation's own box is
-- in-game; the conversation itself is ruled out with IsDialogOpen). The list also holds plain frames, with no Closed
-- and no type (the round summary, GameSession.cs:1613; the death prompt, DeathPrompt.cs:402): reading those raises,
-- and they cover the screen.
local function is_covered()
    local boxes = GUI.MessageBox.MessageBoxes
    if type(boxes) == "table" then
        for i = 1, #boxes do
            if is_box_covering(boxes[i]) then return true end
        end
        return false
    end
    for box in shared.iter_clr(boxes) do
        if is_box_covering(box) then return true end
    end
    return false
end

local function is_nothing_on_keys()
    if GUI.KeyboardDispatcher.Subscriber ~= nil or GUI.InputBlockingMenuOpen == true then return false end
    if statics.crew.IsCommandInterfaceOpen == true then return false end
    if statics.conversation.IsDialogOpen == true then return false end
    return not is_covered()
end

-- Whether nothing else wants the keys now, once a frame; unreadable: not, said once.
function M.are_keys_free(now, on_keys_off)
    if keys_at == now then return keys_free_now end
    keys_at = now
    keys_free_now = false
    if not M.ensure_keys(on_keys_off) then return false end
    local ok, free = pcall(is_nothing_on_keys)
    if not ok then
        win.log_error_once("Terminal.keys", free)
        notify_keys_off(on_keys_off)
        return false
    end
    keys_free_now = free == true
    return keys_free_now
end

local function is_hit(key)
    return PlayerInput.KeyHit(key) == true
end

-- Whether the keys are the armed screen's now: published by a window showing it (render) and still showing it, not yet
-- expired, the keys read, the same Lua state and the tab not broken.
local function keys_ours(now)
    if armed_until == nil or armed_view == nil or armed_tab == nil or armed_handler == nil then return false end
    if armed_view.tab ~= armed_tab or now > armed_until or type(keys) ~= "table" then return false end
    if Quartermaster ~= qm or qm.tablet ~= win or win.is_tab_broken(armed_tab) then return false end
    if armed_handler.is_live ~= nil and armed_handler.is_live() ~= true then return false end
    return true
end

-- Whether a key the armed screen takes is hit: 1..count, 0 when has_back, and Y or N while asking.
local function is_own_key_hit()
    local count = math.min(armed_handler.count or 0, 9)
    for i = 1, count do
        if is_hit(keys[i][1]) or is_hit(keys[i][2]) then return true end
    end
    if armed_handler.has_back == true and (is_hit(keys[0][1]) or is_hit(keys[0][2])) then
        return true
    end
    if armed_handler.is_asking ~= nil and armed_handler.is_asking() == true then
        return is_hit(keys.yes) or is_hit(keys.no)
    end
    return false
end

-- Before CharacterInventory.UpdateSlotInput: the hotbar skipped (PreventExecution) in a tick a key the armed terminal
-- screen takes is hit while the keys are its own and still nothing else wants them; the screen's tick then acts on it.
local function hotbar(ptable)
    local now = shared.get_time()
    if not keys_ours(now) or not is_own_key_hit() or not M.are_keys_free(now, armed_handler.on_keys_off) then return end
    ptable.PreventExecution = true
    hotbar_took = true
end

-- The ONE hotbar patch, put in the first time a terminal screen is built (a failure: the keys stay off, said once).
function M.ensure_patch(on_keys_off)
    if patched then
        if keys == false then notify_keys_off(on_keys_off) end
        return
    end
    patched = true
    local ok, err = pcall(function()
        Hook.Patch(M.HOTBAR_PATCH_ID, "Barotrauma.CharacterInventory", "UpdateSlotInput", function(_, ptable)
            local ok_hot, err_hot = pcall(hotbar, ptable)
            if not ok_hot then
                win.log_error_once("Terminal.hotbar", err_hot)
                if armed_handler ~= nil then notify_keys_off(armed_handler.on_keys_off) end
            end
        end, Hook.HookMethodType.Before)
    end)
    if not ok then
        keys = false
        if not keys_failed_logged then
            keys_failed_logged = true
            qm.log("the terminal number keys are off: the hotbar could not be patched (" .. tostring(err) .. ").")
        end
        notify_keys_off(on_keys_off)
    end
end

local function is_asking(handler)
    return handler.is_asking ~= nil and handler.is_asking() == true
end

-- Arms the keys for ARM_SECONDS for tab_id showing in view, when nothing else wants them. With two terminal screens
-- open (two tablets) the last one drawn has them, but one with an open question keeps them (both asking: the last
-- one drawn; each shows its own question and price).
function M.arm(view, tab_id, handler, now)
    if armed_view ~= view and keys_ours(now) and is_asking(armed_handler) and not is_asking(handler) then return end
    if M.are_keys_free(now, handler.on_keys_off) then
        armed_until, armed_view, armed_tab, armed_handler = now + M.ARM_SECONDS, view, tab_id, handler
    end
end

-- Releases armed keys (all, or only those armed for tab_id).
function M.disarm(tab_id)
    if tab_id == nil or armed_tab == tab_id then
        armed_until, armed_view, armed_tab, armed_handler, hotbar_took = nil, nil, nil, nil, false
    end
end

-- Acts on a key press held for tab_id (called from that tab's tick): checks again that the window still shows tab_id
-- and nothing else wants the keys (GUI clicks ran since the hotbar), then disarms until render arms again.
function M.step_keys(tab_id, any_open)
    if armed_tab ~= tab_id then return end
    local now = shared.get_time()
    local view, handler = armed_view, armed_handler
    keys_at = nil
    local ours = any_open and view ~= nil and view.tab == tab_id and (hotbar_took or keys_ours(now))
        and M.are_keys_free(now, handler.on_keys_off)
    hotbar_took = false
    armed_until, armed_view, armed_tab, armed_handler = nil, nil, nil, nil
    if not ours then return end
    if handler.is_asking ~= nil and handler.is_asking() == true then
        if handler.is_question_shown ~= nil and handler.is_question_shown() ~= true then return end
        if is_hit(keys.yes) then
            if handler.on_yes ~= nil then handler.on_yes(view) end
        elseif is_hit(keys.no) then
            if handler.on_no ~= nil then handler.on_no(view) end
        end
        return
    end
    if handler.has_back == true and (is_hit(keys[0][1]) or is_hit(keys[0][2])) then
        if handler.on_back ~= nil then handler.on_back(view) end
        return
    end
    local count = math.min(handler.count or 0, 9)
    for i = 1, count do
        if is_hit(keys[i][1]) or is_hit(keys[i][2]) then
            if handler.on_number ~= nil then handler.on_number(view, i) end
            return
        end
    end
end

function M.armed_until(tab_id)
    if tab_id ~= nil and armed_tab ~= tab_id then return nil end
    return armed_until
end

function M.keys()
    return keys
end

function M.round_end()
    M.disarm()
end

-- Installed with the window (tablet.lua). Resets state, touching no game type until a terminal screen is built.
function M.install(window)
    qm = Quartermaster
    win = window
    ui = window.ui
    shared = qm.shared
    armed_until, armed_view, armed_tab, armed_handler = nil, nil, nil, nil
    hotbar_took = false
    keys_at, keys_free_now = nil, false
    keys, patched, statics, colors = nil, false, nil, nil
    keys_failed_logged = false
    mono_ver, mono_cached = nil, nil
    return true
end

return M
