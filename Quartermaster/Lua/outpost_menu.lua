-- Quartermaster Outpost menu: a tab module (tablet.lua's tab contract, is_menu = true, plain = true) that replaces
-- the row of outpost tabs with one terminal-style menu using terminal.lua. Lists every non-hidden tab module in
-- menu_order (Sell, Buy, Heal Crew, Transfer Items, Arrange Trades, Manage Outpost, then any others in add order);
-- greyed modules stay in their place dimmed with their note (or cut tooltip), and picking a dimmed line logs its
-- reason. Picking a screen module opens it; picking a menu_only module with ask()/confirm() asks in the prompt with
-- Y/N (click or key). Number keys 1..N (row or numpad) and Y/N while asking are taken from the hotbar through
-- terminal.lua. Hidden only when no module has a line. Loaded by Lua/Autorun/init.lua from modules.lua. Client-side.
-- luacheck: read globals Quartermaster LuaUserData Game

local SBQ = Quartermaster
local shared = SBQ.shared

local M = {}

M.id = "outpost"
M.name = "Outpost"
M.is_menu = true
M.plain = true
-- Seconds between reads of the docked location and balance while the menu is shown.
M.STATUS_INTERVAL = 0.5

-- Module state (reset on install) -------------------------------------------------------------------------------------

local win, ui, term, outpost = nil, nil, nil, nil
local Level = nil
local texts_cache = nil
local frame_ok = false
local header_status, header_version, status_at = nil, 0, nil -- { docked, location, balance }, version, and when read
local stat_cache = nil -- cached status columns and formatted lines (zero alloc while unchanged)
local lines_cache = nil -- cached menu line descriptors and keys (zero alloc while unchanged)
local log, log_version = {}, 0
local question = nil -- { view, tab, text, offer, cancel, shown, drawn, drawn_offer }
-- The last press of Yes: the question it was made on and the offer drawn then (nil once its click has come).
local pressed_question, pressed_offer = nil, nil
local warned = {}
local last_lines = nil -- the menu's current line descriptors (for picking by index and tests)

-- Both versions carry on: the hotkey's window keeps its panel, and the versions it drew, across rounds, so one starting
-- over would match what that panel last drew and leave last round's lines on it.
local function reset_caches()
    local stat_version = stat_cache ~= nil and stat_cache.version or 0
    local lines_version = lines_cache ~= nil and lines_cache.version or 0
    stat_cache = { texts = nil, header_ver = nil, col2_n = 0, names = {}, vals = {}, lines = nil,
        version = stat_version, }
    lines_cache = { texts = nil, lines = nil, keys = {}, n = 0, version = lines_version, }
end

-- Helpers -------------------------------------------------------------------------------------------------------------

local function text(tag, fallback)
    return shared.text(win.try, tag, fallback)
end

local function fill(template, values)
    return (template:gsub("%[(%w+)%]", function(name)
        local v = values[name]
        if v == nil then return nil end
        return tostring(v)
    end))
end

local function get_texts()
    if texts_cache == nil then
        texts_cache = {
            tab = text("quartermaster.taboutpost", "Outpost"),
            tab_tip = text("quartermaster.outposttab", "Open the Outpost terminal."),
            unavailable = text("quartermaster.outpostunavailable",
                "The Outpost menu is off until the next load after an error. See the console (F3)."),
            title = text("quartermaster.outposttitle", "OUTPOST TERMINAL"),
            docked_at = text("quartermaster.outpostdocked", "DOCKED AT"),
            not_docked = text("quartermaster.outpostnotdocked", "NOT DOCKED"),
            docked_unknown = text("quartermaster.outpostdockedunknown", "DOCKED ?"),
            balance = text("quartermaster.outpostbalance", "BALANCE"),
            unknown = text("quartermaster.outpostunknown", "?"),
            numbered = text("quartermaster.outpostnumbered", "[[n]] [command]"),
            dimmed = text("quartermaster.outpostdimmed", "[command]: [reason]."),
            yes = text("quartermaster.outpostyes", "[Y] YES"),
            no = text("quartermaster.outpostno", "[N] NO"),
            cancelled = text("quartermaster.outpostcancelled", "Cancelled."),
            not_shown = text("quartermaster.outpostnotshown", "[command] could not be opened."),
            keys_off = text("quartermaster.outpostkeysoff",
                "The number keys may not work (F3): click the commands instead."),
            not_available = text("quartermaster.outpostnotavailable", "not available"),
        }
    end
    return texts_cache
end

local function is_live()
    return Quartermaster == SBQ and SBQ.tablet == win and not win.is_tab_broken(M.id)
end

local function add_log(line, warn)
    log[#log + 1] = { text = line, warn = warn == true, }
    while #log > term.LOG_KEEP do table.remove(log, 1) end
    log_version = log_version + 1
end

local function warn_once(what, line)
    if warned[what] then return end
    warned[what] = true
    add_log(line, true)
end

local function on_keys_off()
    warn_once("keys", get_texts().keys_off)
end

-- Header status (DOCKED AT / NOT DOCKED, BALANCE) ---------------------------------------------------------------------

local function read_display_name(location)
    return location.DisplayName
end

local function read_plain_name(location)
    return location.Name
end

local function location_name(location)
    if location == nil then return nil end
    local ok, raw = pcall(read_display_name, location)
    local name = ok and shared.localized_value(raw) or ""
    if name == "" then
        local ok2, raw2 = pcall(read_plain_name, location)
        name = ok2 and shared.localized_value(raw2) or ""
    end
    return name ~= "" and name or nil
end

local function read_balance(campaign)
    return campaign.GetBalance()
end

local function read_campaign()
    local session = Game ~= nil and Game.GameSession or nil
    return session ~= nil and session.Campaign or nil
end

local function probe_docking(campaign)
    if Level.IsLoadedOutpost == true and outpost.docked_to_outpost() then
        local location = campaign.Map ~= nil and campaign.Map.CurrentLocation or nil
        return true, location_name(location)
    end
    return false, nil
end

local function read_header()
    local docked, loc, bal = nil, nil, nil
    local ok_c, campaign = pcall(read_campaign)
    if not ok_c then
        win.log_error_once("Outpost.header", campaign)
    elseif campaign ~= nil then
        local ok_b, b = pcall(read_balance, campaign)
        if ok_b then
            local num = tonumber(b)
            if num ~= nil then bal = num end
        else
            win.log_error_once("Outpost.balance", b)
        end
        if outpost ~= nil and Level ~= nil then
            local ok_d, d, l = pcall(probe_docking, campaign)
            if ok_d then
                docked, loc = d, l
            else
                win.log_error_once("Outpost.docking", d)
            end
        end
    elseif outpost ~= nil and Level ~= nil then
        docked = false
    end
    if header_status == nil then
        header_status = { docked = docked, location = loc, balance = bal, }
        header_version = header_version + 1
    elseif header_status.docked ~= docked or header_status.location ~= loc or header_status.balance ~= bal then
        header_status.docked = docked
        header_status.location = loc
        header_status.balance = bal
        header_version = header_version + 1
    end
end

-- Builds the status lines for the menu (column 1: docked/location and balance; column 2: any module's menu_status()).
-- Cached on texts, header_version and each module's menu_status() values: zero allocations when nothing changed.
local function build_status(texts)
    local cache = stat_cache
    local dirty = cache.lines == nil or cache.texts ~= texts or cache.header_ver ~= header_version
    local j = 0
    local menu_tabs = win.menu_tabs()
    for i = 1, #menu_tabs do
        local tab = menu_tabs[i]
        if tab.menu_status ~= nil then
            local st, _, _, is_broken = win.tab_status(tab.id)
            if not is_broken and st ~= "hidden" then
                local list = win.tab_call(tab, "menu_status")
                if type(list) == "table" then
                    for k = 1, #list do
                        local entry = list[k]
                        if type(entry) == "table" and type(entry.name) == "string" then
                            j = j + 1
                            local v = entry.value
                            if not dirty and (cache.names[j] ~= entry.name or cache.vals[j] ~= v) then
                                dirty = true
                            end
                            if dirty then
                                cache.names[j] = entry.name
                                cache.vals[j] = v
                            end
                        end
                    end
                end
            end
        end
    end
    if not dirty and j ~= cache.col2_n then dirty = true end
    if not dirty then return cache.lines, cache.version end
    for m = j + 1, cache.col2_n do
        cache.names[m] = nil
        cache.vals[m] = nil
    end
    cache.col2_n = j
    cache.texts = texts
    cache.header_ver = header_version
    local h = header_status
    local col1 = {}
    if h ~= nil and h.docked == true then
        col1[1] = { name = texts.docked_at, value = string.upper(h.location or texts.unknown), }
    elseif h ~= nil and h.docked == false then
        col1[1] = { name = texts.not_docked, }
    else
        col1[1] = { name = texts.docked_unknown, }
    end
    col1[2] = {
        name = texts.balance,
        value = (h ~= nil and h.balance ~= nil) and ui.format_money(h.balance) or texts.unknown,
    }
    local columns
    if j > 0 then
        local col2 = {}
        for k = 1, j do
            local v = cache.vals[k]
            col2[k] = { name = cache.names[k], value = v ~= nil and tostring(v) or nil, }
        end
        columns = { col1, col2, }
    else
        columns = { col1, }
    end
    cache.lines = term.format_columns(columns)
    cache.version = cache.version + 1
    return cache.lines, cache.version
end

-- Menu lines ----------------------------------------------------------------------------------------------------------

-- Returns raw label string and whether it still needs upper-casing (deferred until rebuild: zero allocs when cached).
local function raw_label_for(tab)
    local lbl = win.tab_label(tab, "menu_label")
    if lbl ~= nil then return lbl, false end
    lbl = win.tab_label(tab, "label")
    if lbl ~= nil then return lbl, true end
    return tab.id, true
end

-- Collects visible (non-hidden) menu lines in menu_order; cached while tab order, states, tips, notes and labels
-- match (zero allocations on idle frames).
local function collect_lines(texts)
    local cache = lines_cache
    local menu_tabs = win.menu_tabs()
    local dirty = cache.texts ~= texts or cache.lines == nil
    if not dirty then
        local prev_lines = cache.lines
        local n = 0
        for i = 1, #menu_tabs do
            local tab = menu_tabs[i]
            local st, tip, note = win.tab_status(tab.id)
            if st ~= "hidden" then
                n = n + 1
                local prev = prev_lines[n]
                if prev == nil or prev.tab ~= tab or prev.state ~= st or prev.raw_tip ~= tip
                    or prev.orig_note ~= note then
                    dirty = true
                    break
                end
                local raw_lbl, is_upper = raw_label_for(tab)
                if prev.raw_label ~= raw_lbl or prev.label_upper ~= is_upper then
                    dirty = true
                    break
                end
                -- Re-check status in case raw_label_for threw and broke the tab.
                local st2, tip2, note2 = win.tab_status(tab.id)
                if st2 ~= st or tip2 ~= tip or note2 ~= note then
                    dirty = true
                    break
                end
            end
        end
        if not dirty and n ~= cache.n then dirty = true end
    end
    if not dirty then
        return cache.lines, cache.keys, cache.n, cache.version
    end
    local lines, keys, n = {}, cache.keys, 0
    for i = 1, #menu_tabs do
        local tab = menu_tabs[i]
        local st = win.tab_status(tab.id)
        if st ~= "hidden" then
            n = n + 1
            local raw_lbl, is_upper = raw_label_for(tab)
            local lbl = is_upper and string.upper(raw_lbl) or raw_lbl
            -- Re-read status in case raw_label_for threw and broke the tab.
            local tip, note
            st, tip, note = win.tab_status(tab.id)
            local raw_note, cut_note = note, false
            if st == "greyed" and (raw_note == nil or raw_note == "") then
                raw_note = tip
                cut_note = true
            end
            raw_note = raw_note or ""
            local color = st == "ok" and "GREEN" or "DIM"
            local left = fill(texts.numbered, { n = n, command = lbl, })
            lines[n] = {
                tab = tab,
                id = tab.id,
                label = lbl,
                raw_label = raw_lbl,
                label_upper = is_upper,
                left = left,
                state = st,
                raw_tip = tip,
                orig_note = note,
                tip = tip or "",
                raw_note = raw_note,
                cut_note = cut_note,
                color = color,
            }
            keys[n] = tab.id
        end
    end
    for m = n + 1, cache.n do keys[m] = nil end
    cache.texts = texts
    cache.lines = lines
    cache.n = n
    cache.version = cache.version + 1
    return lines, keys, n, cache.version
end

-- Picking & questions -------------------------------------------------------------------------------------------------

local function answer_no()
    if question == nil then return end
    local cancel = question.cancel or get_texts().cancelled
    question = nil
    add_log(cancel, false)
end

-- offer: the one drawn in the question; pressed: the one drawn when the mouse button went down on Yes (nil: none, or a
-- key).
local function confirm_question(q, offer, pressed)
    question = nil
    local texts = get_texts()
    if not frame_ok or not is_live() or win.is_tab_broken(q.tab.id) then
        add_log(q.cancel or texts.cancelled, false)
        return
    end
    local st = win.tab_status(q.tab.id)
    if st ~= "ok" then
        add_log(q.cancel or texts.cancelled, false)
        return
    end
    local line, warn = win.tab_call(q.tab, "confirm", offer, pressed)
    status_at = nil
    if type(line) == "string" and line ~= "" then
        add_log(line, warn == true)
    else
        add_log(q.cancel or texts.cancelled, false)
    end
end

local function on_yes_down()
    local q = question
    if q == nil then return end
    pressed_question, pressed_offer = q, q.drawn_offer
end

-- A click ends a press: one made on an earlier question (held while that was answered No and another asked) answers
-- nothing.
local function answer_yes_click()
    local q, on, offer = question, pressed_question, pressed_offer
    pressed_question, pressed_offer = nil, nil
    if q == nil or not q.drawn or (on ~= nil and on ~= q) or (on == nil and q.shown ~= true) then return end
    confirm_question(q, q.drawn_offer, offer)
end

local function answer_yes_key()
    local q = question
    if q == nil or q.shown ~= true then return end
    confirm_question(q, q.drawn_offer)
end

local function refresh_question()
    local q = question
    if q == nil or q.tab.refresh_ask == nil then return end
    local a, b, c = win.tab_call(q.tab, "refresh_ask", q.offer)
    if question ~= q then return end
    if a == false or win.is_tab_broken(q.tab.id) then
        answer_no()
        return
    end
    if type(a) == "string" then
        q.text, q.offer, q.cancel, q.shown = a, b, c, false
    end
end

local function pick(view, i)
    if question ~= nil or not frame_ok or not is_live() then return end
    local lines = last_lines
    local entry = lines ~= nil and lines[i] or nil
    if entry == nil then return end
    local tab = entry.tab
    local texts = get_texts()
    local st, tip, note = win.tab_status(tab.id)
    if st == "hidden" then return end
    if st ~= "ok" then
        local reason = (note ~= nil and note ~= "") and note or tip
        if reason == nil or reason == "" then reason = texts.not_available end
        add_log(fill(texts.dimmed, { command = entry.label, reason = (reason:gsub("%.$", "")), }), true)
        return
    end
    if tab.ask ~= nil then
        local q_text, offer, cancel_text = win.tab_call(tab, "ask")
        if win.is_tab_broken(tab.id) then return end
        if q_text == nil then
            local reason = (type(offer) == "string" and offer ~= "") and offer or tip
            if reason == nil or reason == "" then reason = texts.not_available end
            add_log(fill(texts.dimmed, { command = entry.label, reason = (reason:gsub("%.$", "")), }), true)
            return
        end
        question = { view = view, tab = tab, text = q_text, offer = offer, cancel = cancel_text, shown = false,
            drawn = false, drawn_offer = nil, }
        return
    end
    if win.show_tab(view, tab.id) ~= true then
        add_log(fill(texts.not_shown, { command = entry.label, }), true)
    end
end

-- Rendering -----------------------------------------------------------------------------------------------------------

local function render(view, sv)
    local texts = get_texts()
    local now = shared.get_time()
    -- Cancel an open question at once if its module broke or is no longer ok (e.g. undocked, switch off),
    -- else refresh it when its quote changed.
    if question ~= nil then
        local q_st = win.tab_status(question.tab.id)
        if q_st ~= "ok" or win.is_tab_broken(question.tab.id) then
            answer_no()
        else
            refresh_question()
        end
    end
    local stats, stat_ver = build_status(texts)
    local lines, keys, line_n, cmd_ver = collect_lines(texts)
    last_lines = lines
    if sv.layout_spec == nil then
        sv.layout_spec = {
            prefix = "qm_outpost",
            on_pick = function(idx) pick(view, idx) end,
            on_yes = answer_yes_click,
            on_yes_down = on_yes_down,
            on_no = answer_no,
            is_live = is_live,
            context = "Outpost.click",
        }
    end
    sv.layout_spec.status_n = #stats
    sv.layout_spec.keys = keys
    sv.layout_spec.keys_n = line_n
    local rebuilt = term.lay_out(sv, sv.layout_spec)
    if rebuilt or sv.drawn_stat_ver ~= stat_ver or sv.drawn_cmd_ver ~= cmd_ver then
        sv.drawn_stat_ver, sv.drawn_cmd_ver = stat_ver, cmd_ver
        term.show(sv.title, texts.title, "GREEN")
        term.show(sv.rule, term.RULE, "GREEN")
        for r = 1, #sv.stats do term.show(sv.stats[r], stats[r], "GREEN") end
        for i = 1, line_n do
            local line = lines[i]
            local entry = sv.cmd_list[i]
            term.show(entry.left, line.left, line.color)
            local shown_note = line.raw_note
            if line.cut_note and shown_note ~= "" then
                shown_note = (ui.cut_text(ui.fit_of(entry.right.block), shown_note))
            end
            term.show(entry.right, shown_note, line.color)
            local tip_str = line.cut_note and line.raw_note or line.tip
            if entry.tip ~= tip_str then
                entry.tip = tip_str
                entry.button.ToolTip = shared.make_rich_string(tip_str, false)
            end
        end
    end
    term.draw_log(sv, log, log_version)
    term.draw_prompt(sv, question, question ~= nil and question.text or "", texts.yes, texts.no, now)
    if question ~= nil then
        question.drawn = true
        question.drawn_offer = question.offer
    end
    if frame_ok and is_live() then
        local handler = sv.key_handler
        if handler == nil then
            handler = {
                has_back = false,
                is_asking = function() return question ~= nil end,
                is_question_shown = function() return question ~= nil and question.shown == true end,
                on_number = pick,
                on_yes = answer_yes_key,
                on_no = answer_no,
                is_live = is_live,
                on_keys_off = on_keys_off,
            }
            sv.key_handler = handler
        end
        handler.count = line_n
        term.arm(view, M.id, handler, now)
    end
    return false
end

-- The tab (tablet.lua's tab contract) ---------------------------------------------------------------------------------

function M.label()
    return get_texts().tab
end

function M.unavailable()
    return get_texts().unavailable
end

-- Hidden only when no non-menu tab module has a line; ok otherwise.
function M.state(_now)
    frame_ok = false
    local all_tabs = win.get_tabs()
    for i = 1, #all_tabs do
        local tab = all_tabs[i]
        if tab.is_menu ~= true then
            local st = win.tab_status(tab.id)
            if st ~= "hidden" then
                frame_ok = true
                return "ok", get_texts().tab_tip
            end
        end
    end
    return "hidden", ""
end

-- Lets an in-flight first Manifest count finish while the menu shows so BUY can show "[n] below desired",
-- without starting a recount once a complete count exists.
function M.wants_count()
    if not win.is_amounts_enabled() then return false end
    local st, _, _, is_broken = win.tab_status("buy")
    return not is_broken and st ~= "hidden"
end

function M.read(now, shown)
    if not shown then
        answer_no()
        status_at = nil
        return
    end
    if status_at == nil or now - status_at >= M.STATUS_INTERVAL then
        status_at = now
        read_header()
    end
end

function M.build(view)
    term.ensure_patch(on_keys_off)
    return term.build_panel(view, "qm_outpost_panel")
end

function M.render(view, sv)
    return render(view, sv)
end

function M.tick(any_open)
    if question ~= nil then
        if not any_open or not frame_ok or question.view.tab ~= M.id or win.is_tab_broken(question.tab.id) then
            answer_no()
        else
            refresh_question()
        end
    end
    term.step_keys(M.id, any_open)
end

function M.on_open()
    texts_cache = nil
    status_at = nil
end

function M.on_close(view)
    if question ~= nil and question.view == view then answer_no() end
end

function M.round_end()
    question, pressed_question, pressed_offer = nil, nil, nil
    header_status, header_version, status_at = nil, header_version + 1, nil
    reset_caches()
    log, log_version = {}, log_version + 1
    last_lines = nil
    term.disarm(M.id)
end

function M.close_box()
    if question ~= nil then
        answer_no()
        return true
    end
    return false
end

-- For tests and the console.
function M.get_state()
    return {
        log = log,
        question = question,
        header_status = header_status,
        armed_until = term.armed_until(M.id),
        lines = last_lines,
    }
end

function M.install(window)
    win = window
    ui = window.ui
    term = window.terminal
    texts_cache = nil
    frame_ok = false
    header_status, header_version, status_at = nil, 0, nil
    reset_caches()
    log, log_version = {}, 0
    question, pressed_question, pressed_offer = nil, nil, nil
    warned = {}
    last_lines = nil
    outpost, Level = nil, nil
    win.try("Outpost.setup", function()
        local o = dofile(SBQ.Path .. "/Lua/outpost.lua")
        o.install()
        local lvl = LuaUserData.CreateStatic("Barotrauma.Level")
        if lvl == nil then error("the Level type was not found", 0) end
        outpost = o
        Level = lvl
    end)
    return win.add_tab(M)
end

return M
