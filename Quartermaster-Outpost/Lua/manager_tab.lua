-- Quartermaster H&H - Outpost: the window's Manager tab (the tab contract at the top of Quartermaster/Lua/tablet.lua),
-- a plain terminal-style screen (Quartermaster.terminal) that runs Home & Harbor's outpost manager's services. At the
-- crew's own outpost, with a Quartermaster Terminal attached there (site.lua), it shows the outpost's status
-- (population, uncollected taxes and each resource that is not hidden, as the manager's status report lists them),
-- five numbered commands (collect taxes, send an expedition, outpost layout, the device and the decoration catalog),
-- the log of their results and a prompt with a blinking cursor. A command that cannot run now is dimmed with its
-- reason at its right; picking it says that reason and does nothing. Key 0 (row or numpad) returns to the Outpost
-- menu. Single player only.
--
-- Also feeds POPULATION, TAXES DUE and WEALTH to the Outpost menu (menu_read / menu_status) from the same budgeted
-- status read (only at the own outpost with a terminal), and exposes Wealth for the Trade line's note (menu_wealth).
--
-- The commands are read from an event instance of the tab's own, built the first time the tab is shown in a round
-- (manager.build); one of another shape is dimmed "not available", said once. The status is read while the tab (or the
-- Outpost menu) is shown, at most every STATUS_INTERVAL seconds and right after a command. The resources are synced with
-- the outpost's items first when the tab or the menu is shown and the last sync is MENU_SYNC_INTERVAL old, and after a
-- command or a transfer changed them; a value that cannot be read shows "?", said once. A read is
-- spread over frames (manager.read_step, within STATUS_BUDGET a frame) and shown once complete; which resources are
-- listed, and their names, are read once a showing. The status lines are worked out again only when the status, the
-- texts or the commands changed, a command's line only when what it depends on changed. The log is shared by every
-- window and kept until round end. Nothing of the DLC is touched until the tab or the Outpost menu is shown. Loaded by
-- Lua/Autorun/init.lua via dofile. Client-side only.
-- luacheck: read globals Quartermaster QuartermasterOutpost ConfigService SettingBase Game

local M = {}

M.id = "manager"
M.name = "Manager"
M.menu_order = 6
M.plain = true
M.back_key = true
M.SETTING = "OutpostManager"
-- Seconds between two reads of the status while shown, and of a read one frame may take (on the window's clock),
-- after one step at least.
M.STATUS_INTERVAL = 2
M.STATUS_BUDGET = 0.001
-- Seconds after a good resource sync before returning to the menu or switching between menu and Manage syncs again.
M.MENU_SYNC_INTERVAL = 10
-- Seconds after a catalog is issued, or its issue raised, in which the same command issues no other (give).
M.ISSUE_SECONDS = 0.1
-- The status columns, left to right, each in shown order: the people, the place, and the stores, which also takes
-- every resource named in none. "#population" and "#taxes" are the manager's own values; the rest are resource ids.
M.STATUS_COLUMNS = {
    { "#population", "bunks", "happiness", "security", },
    { "wealth", "#taxes", "reactor", "researchstation", },
    { "food", },
}
-- The commands, in shown order; a number key picks the same place.
M.COMMANDS = { "collect", "expedition", "manage", "device", "decoration", }

-- Module state (reset on install) ------------------------------------------------------------------------------------

local qm, QO, win, ui, term, shared, site, rules, trade = nil, nil, nil, nil, nil, nil, nil, nil, nil
local own_switch, switch_looked = nil, false
local texts_cache = nil
local frame_ok = false
-- The commands (manager.build), or why they could not be read (latched until round end).
local built, build_failed = nil, nil
local said_left_out = {}
-- The status: the outpost data static (nil until first read; false once its types were found missing), the last read
-- (manager.read_step's, with researched, tech_name, can_manage and with_commands), when it was read (nil: at the next
-- read), and whether the next read syncs first.
local api, status, status_at, sync_due = nil, nil, nil, true
local synced_at, menu_shown_now, tab_shown_now = nil, false, false
-- The status read in progress ({ r: manager.new_read's, stage }), and the resources' list kept for this showing
-- (manager.read_step's cache).
local status_job, res_cache = nil, nil
local said_unread = {}
local tech_name = nil
-- The log ({ { text, warn } }, oldest first), and its version (one more at each line).
local log, log_version = {}, 0
-- The open question ({ view, shown: drawn at least once, so a key can answer it }), nil when none.
local question = nil
local pressed_question = nil -- the question the last press of Yes was made on, nil once its click has come
local issued_at = {} -- catalog command -> when it last issued one, or raised doing so (give)
local note_taxes_val, note_taxes_texts, note_taxes_str = nil, nil, nil
local menu_status_cache, menu_status_st, menu_status_texts = nil, false, nil

-- Helpers -----------------------------------------------------------------------------------------------------------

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
            tab = text("qmmanager.tab", "Manager"),
            menu_label = text("qmmanager.menulabel", "MANAGE OUTPOST"),
            strip_label = text("qmmanager.striplabel", "MANAGE"),
            tab_tip = text("qmmanager.tabtip", "Run the outpost manager's services from a terminal."),
            own_outpost = text("qmmanager.ownoutpost", "Outpost management works only at your own outpost."),
            note_own_outpost = text("qmmanager.noteownoutpost", "your own outpost only"),
            note_missing_outpost = text("qmmanager.notemissingoutpost", "needs outpost terminal"),
            note_taxes = text("qmmanager.notetaxes", "[money] taxes due"),
            unavailable = text("qmmanager.unavailable",
                "The Manager tab is off until the next load after an error. See the console (F3)."),
            missing_outpost = text("qmoutpost.missingoutpost",
                "Attach a Quartermaster Terminal at the outpost to use this screen."),
            title = text("qmmanager.title", "OUTPOST MANAGEMENT TERMINAL"),
            population = text("qmmanager.population", "POPULATION"),
            taxes = text("qmmanager.taxes", "TAXES DUE"),
            wealth = text("qmmanager.wealth", "WEALTH"),
            resources_unknown = text("qmmanager.resourcesunknown", "RESOURCES ?"),
            unknown = text("qmmanager.unknown", "?"),
            commands = {
                collect = text("qmmanager.collect", "COLLECT TAXES"),
                expedition = text("qmmanager.expedition", "SEND EXPEDITION"),
                manage = text("qmmanager.manage", "OUTPOST LAYOUT"),
                device = text("qmmanager.device", "GET DEVICE CATALOG"),
                decoration = text("qmmanager.decoration", "GET DECORATION CATALOG"),
            },
            numbered = text("qmmanager.numbered", "[[n]] [command]"),
            taxes_ready = text("qmmanager.taxesready", "[money] ready"),
            price = text("qmmanager.price", "[price] [resource]"),
            opens_manage = text("qmmanager.opensmanage", "opens the game's own screen"),
            single_player = text("qmmanager.singleplayer", "single player only"),
            not_available = text("qmmanager.notavailable", "not available"),
            reading = text("qmmanager.reading", "reading..."),
            nothing_due = text("qmmanager.nothingdue", "nothing due"),
            not_enough = text("qmmanager.notenough", "not enough [resource]"),
            unreadable = text("qmmanager.unreadable", "cannot be read"),
            needs_research = text("qmmanager.needsresearch", "needs research"),
            needs_tech = text("qmmanager.needstech", "needs [tech]"),
            not_now = text("qmmanager.notnow", "not available now"),
            dimmed = text("qmmanager.dimmed", "[command]: [reason]."),
            collected = text("qmmanager.collected", "Taxes collected: [money] added to the crew's account."),
            collect_none = text("qmmanager.collectnone", "No taxes are due: nothing collected."),
            collect_notowned = text("qmmanager.collectnotowned", "The outpost is not the crew's: nothing collected."),
            collect_failed = text("qmmanager.collectfailed",
                "Collecting the taxes failed (F3). Some may have been moved: check the crew's account."),
            question = text("qmmanager.question", "SEND AN EXPEDITION FOR [price] [resource]?"),
            yes = text("qmmanager.yes", "[Y] YES"),
            no = text("qmmanager.no", "[N] NO"),
            not_sent = text("qmmanager.notsent", "Expedition not sent."),
            sent = text("qmmanager.sent", "Expedition sent: [price] [resource] paid."),
            short = text("qmmanager.short", "Not enough [resource]: no expedition sent."),
            no_destination = text("qmmanager.nodestination",
                "No destination in reach: no expedition sent, nothing paid."),
            maybe = text("qmmanager.maybe",
                "The expedition may have left (F3). Nothing was paid: check the map before sending another."),
            unpaid = text("qmmanager.unpaid", "The expedition left, but may not have been paid for (F3)."),
            check_error = text("qmmanager.checkerror", "The expedition's check gave no answer (F3): no expedition sent."),
            expedition_failed = text("qmmanager.expeditionfailed",
                "Sending the expedition failed (F3): no expedition sent."),
            managed = text("qmmanager.managed", "Outpost management opened."),
            manage_failed = text("qmmanager.managefailed", "Opening outpost management failed (F3)."),
            items = {
                device = text("qmmanager.deviceitem", "a device catalog"),
                decoration = text("qmmanager.decorationitem", "a decoration catalog"),
            },
            given = text("qmmanager.given",
                "Issued [item] to [name] (at their feet if the inventory is full)."),
            carrying = text("qmmanager.carrying", "[name] already carries [item]: none issued."),
            just_issued = text("qmmanager.justissued", "One was asked for just now: no second one issued."),
            give_failed = text("qmmanager.givefailed",
                "Issuing [item] failed (F3). It may have been issued: check the inventory and the floor."),
            no_character = text("qmmanager.nocharacter", "No character to issue it to."),
            read_failed = text("qmmanager.readfailed", "The outpost manager's services could not be read (F3)."),
            sync_failed = text("qmmanager.syncfailed",
                "The outpost's items could not be counted (F3): the amounts may be old."),
            value_unread = text("qmmanager.valueunread", "A value could not be read (F3): it shows ?."),
            keys_off = text("qmmanager.keysoff", "The number keys may not work (F3): click the commands instead."),
        }
    end
    return texts_cache
end

local function get_time()
    return shared.get_time()
end

-- A number as the terminal shows it: to two decimals, a whole one without (15 as 15, 4.5 as 4.5).
local function number_text(n)
    local r = math.floor(n * 100 + 0.5) / 100
    if r == math.floor(r) then return tostring(math.floor(r)) end
    return tostring(r)
end

local function is_multiplayer()
    return Game ~= nil and Game.IsMultiplayer == true
end

-- The same Lua state and the tab not turned off: a button or key left from before does nothing otherwise.
local function is_live()
    return Quartermaster == qm and QuartermasterOutpost == QO and qm.tablet == win and not win.is_tab_broken(M.id)
end

-- A log line (warn: a failure), newest last.
local function add_log(line, warn)
    log[#log + 1] = { text = line, warn = warn == true, }
    while #log > term.LOG_KEEP do table.remove(log, 1) end
    log_version = log_version + 1
end

-- A failure's log line beside its console line, once per what (as the console's is, log_error_once).
local warned = {}
local function warn_once(what, line)
    if warned[what] then return end
    warned[what] = true
    add_log(line, true)
end

local function on_keys_off()
    warn_once("keys", get_texts().keys_off)
end

-- Settings ----------------------------------------------------------------------------------------------------------

local function switch_value()
    return own_switch.Value
end

-- OutpostManager, looked up once at the first state (the add-on's own package), read live: on when missing or
-- unreadable.
local function manager_on()
    if not switch_looked then
        switch_looked = true
        if ConfigService ~= nil and QO.Package ~= nil and SettingBase ~= nil then
            local ok, has, setting = pcall(function()
                return ConfigService.TryGetConfig(SettingBase.Boolean, QO.Package, M.SETTING)
            end)
            if ok and has == true and setting ~= nil then own_switch = setting end
        end
        if own_switch == nil then QO.log("setting " .. M.SETTING .. " not found; its default is used.") end
    end
    if own_switch == nil then return true end
    local ok, value = pcall(switch_value)
    return not ok or value ~= false
end

-- The commands and the status ---------------------------------------------------------------------------------------

-- The commands, built once a round (guarded): a failure is said once; each command left out is said once.
local function ensure_built()
    if built ~= nil or build_failed ~= nil then return built end
    local ok, result = pcall(rules.build)
    if not ok then
        build_failed = tostring(result)
        QO.log("the outpost manager's services could not be read: " .. build_failed)
        add_log(get_texts().read_failed, true)
        return nil
    end
    built = result
    for _, left in ipairs(result.left_out) do
        if not said_left_out[left.key] then
            said_left_out[left.key] = true
            QO.log("the manager's " .. left.key .. " command is not available: " .. tostring(left.why) .. ".")
        end
    end
    return built
end

local function command(key)
    return built ~= nil and built.commands[key] or nil
end

local function say_unread(field, why)
    if said_unread[field] then return end
    said_unread[field] = true
    QO.log("the outpost's " .. field .. " could not be read (" .. tostring(why) .. "); it shows ?.")
    add_log(get_texts().value_unread, true)
end

-- Starts a status read (synced first when due): manager.new_read's, then (step_status) whether the decoration catalog's
-- research passes (single player: the command is off in multiplayer) and whether the game's management screen exists.
-- A failure leaves "?", each said once; a sync that raised is said once and tried again at the next read.
local function start_status()
    local ok, err = pcall(function()
        if api == false then error("its types were not found", 0) end
        if api == nil then
            local ok_open, opened = pcall(rules.open_status)
            if not ok_open then
                api = false
                error(opened, 0)
            end
            api = opened
        end
        status_job = { r = rules.new_read(api, sync_due, command("expedition"), res_cache), stage = "rules",
            with_commands = built ~= nil, }
    end)
    if not ok then
        status = nil
        say_unread("status", err)
    end
end

-- The read's last step: the research and management checks, then the read becomes the status.
local function finish_status(job)
    local st = job.r.st
    local ok, err = pcall(function()
        local deco = command("decoration")
        if deco ~= nil and not is_multiplayer() then
            local ok_r, passed = pcall(rules.researched, deco)
            if ok_r and passed ~= nil then
                st.researched = passed
            else
                st.unread.research = ok_r and "the check gave no answer" or tostring(passed)
            end
            if tech_name == nil then
                local ok_n, name = pcall(rules.tech_name, deco)
                tech_name = ok_n and name or false
            end
        end
        local ok_m, can = pcall(rules.can_manage)
        if ok_m then st.can_manage = can else st.unread.management = tostring(can) end
    end)
    status_job = nil
    if not ok then
        status = nil
        say_unread("status", err)
        return
    end
    res_cache = job.r.cache
    if job.r.sync and st.synced == true then
        sync_due = false
        synced_at = get_time()
    end
    st.with_commands = job.with_commands
    status = st
    for field, why in pairs(status.unread) do
        if field ~= "synced" then
            say_unread(field, why)
        elseif not said_unread.synced then
            said_unread.synced = true
            QO.log("the outpost's items could not be counted into its resources (" .. tostring(why)
                .. "); the amounts may be old.")
            add_log(get_texts().sync_failed, true)
        end
    end
end

-- One frame of the status read: its steps within STATUS_BUDGET (one at least), the status replaced once it is complete.
-- A step that raises (no current location or outpost data) leaves "?", said once.
local function step_status()
    local job = status_job
    local deadline = win.clock() + M.STATUS_BUDGET
    local first = true
    while status_job == job do
        if not first and win.clock() >= deadline then return end
        first = false
        if job.stage == "rules" then
            local ok, done = pcall(rules.read_step, job.r)
            if not ok then
                status_job, status = nil, nil
                say_unread("status", done)
                return
            end
            if done then job.stage = "checks" end
        else
            finish_status(job)
        end
    end
end

-- Whether command key can run now, and the note at its right: what it gives when it can, why not when not.
local function ready(key)
    local texts = get_texts()
    if is_multiplayer() then return false, texts.single_player end
    if built == nil then return false, build_failed ~= nil and texts.not_available or texts.reading end
    local cmd = command(key)
    if cmd == nil then return false, texts.not_available end
    local st = status
    if key == "collect" then
        local due = st ~= nil and st.taxes or nil
        if due == nil then return false, texts.unreadable end
        if due <= 0 then return false, texts.nothing_due end
        return true, fill(texts.taxes_ready, { money = ui.format_money(due), })
    elseif key == "expedition" then
        local have = st ~= nil and st.check_amount or nil
        local name = st ~= nil and st.check_name or cmd.resource_id
        if have == nil then return false, texts.unreadable end
        if have < cmd.threshold then return false, fill(texts.not_enough, { resource = name, }) end
        return true, fill(texts.price, { price = number_text(cmd.price), resource = name, })
    elseif key == "manage" then
        local can = nil
        if st ~= nil then can = st.can_manage end
        if can == nil then return false, texts.unreadable end
        if can ~= true then return false, texts.not_now end
        return true, texts.opens_manage
    elseif key == "decoration" then
        local passed = nil
        if st ~= nil then passed = st.researched end
        if passed == nil then return false, texts.unreadable end
        if passed ~= true then
            if type(tech_name) == "string" then return false, fill(texts.needs_tech, { tech = tech_name, }) end
            return false, texts.needs_research
        end
    end
    return true, ""
end

-- Whether the tab can be used at this very moment (state's answer is the last frame's): a command is never run, nor a
-- question answered Yes, once the setting is off or the crew is away from its outpost.
local function usable()
    return frame_ok and manager_on() and (site.where()) == true
end

-- The commands ---------------------------------------------------------------------------------------------------------

local RUN = {}

-- A command that raised: one console line and one log line saying what may have happened.
local function failed(context, err, line)
    win.log_error_once("Manager." .. context, err)
    add_log(line, true)
end

function RUN.collect()
    local texts = get_texts()
    local ok, err = pcall(function()
        local data, location = rules.place(api)
        local moved, why = rules.collect(command("collect"), data, location)
        if moved == nil then
            add_log(why == "notowned" and texts.collect_notowned or texts.collect_none)
        elseif moved <= 0 then
            add_log(texts.collect_none)
        else
            synced_at, sync_due = nil, true
            add_log(fill(texts.collected, { money = ui.format_money(moved), }))
        end
    end)
    if not ok then
        synced_at, sync_due = nil, true
        failed("collect", err, texts.collect_failed)
    end
end

-- The expedition asks first: the prompt becomes the question.
function RUN.expedition(view)
    question = { view = view, }
end

local function send_expedition()
    local texts = get_texts()
    local cmd = command("expedition")
    local name = status ~= nil and status.check_name or cmd.resource_id
    local ok, result, detail = pcall(rules.expedition, cmd, function()
        return (trade.amount(trade.manager(api), cmd.resource))
    end)
    if not ok then
        synced_at, sync_due = nil, true
        return failed("expedition", result, texts.expedition_failed)
    end
    if result == "sent" then
        synced_at, sync_due = nil, true
        add_log(fill(texts.sent, { price = number_text(detail), resource = name, }))
    elseif result == "short" then
        add_log(fill(texts.short, { resource = name, }))
    elseif result == "nodest" then
        add_log(texts.no_destination)
    elseif result == "maybe" then
        synced_at, sync_due = nil, true
        failed("expedition", detail, texts.maybe)
    elseif result == "unpaid" then
        synced_at, sync_due = nil, true
        failed("expedition.charge", detail, texts.unpaid)
    else
        failed("expedition.check", detail, texts.check_error)
    end
end

-- A dimmed command picked: its reason.
local function say_dimmed(key, reason)
    local texts = get_texts()
    add_log(fill(texts.dimmed, { command = texts.commands[key], reason = (reason:gsub("%.$", "")), }))
end

-- The game's screen: this window closes first. Asked again whether it exists (the status is up to STATUS_INTERVAL old):
-- the action only writes a console error without it.
function RUN.manage(view)
    local texts = get_texts()
    local ok_can, can = pcall(rules.can_manage)
    if not ok_can then return failed("manage", can, texts.manage_failed) end
    if can ~= true then return say_dimmed("manage", texts.not_now) end
    win.close_view(view)
    local ok, err = pcall(rules.manage, command("manage"))
    if ok then
        synced_at, sync_due = nil, true
        add_log(texts.managed)
    else
        failed("manage", err, texts.manage_failed)
    end
end

local function give(key)
    local texts = get_texts()
    local item = texts.items[key]
    local ctl = shared.controlled_character()
    if ctl == nil then return add_log(texts.no_character, true) end
    -- The game spawns the item a moment later (SpawnAction queues it), so the check for one already carried cannot see
    -- a catalog issued in this same moment, by a key and a click together.
    local now = get_time()
    if issued_at[key] ~= nil and now - issued_at[key] < M.ISSUE_SECONDS then return add_log(texts.just_issued, true) end
    issued_at[key] = now
    local name = tostring(ctl.Name)
    local ok, result = pcall(rules.give, command(key), built.event, ctl)
    if ok and result ~= "given" then issued_at[key] = nil end
    if not ok then
        synced_at = nil
        return failed("give." .. key, result, fill(texts.give_failed, { item = item, }))
    end
    if result == "carrying" then
        add_log(fill(texts.carrying, { name = name, item = item, }))
    else
        synced_at = nil
        add_log(fill(texts.given, { name = name, item = item, }))
    end
end

function RUN.device()
    give("device")
end

function RUN.decoration()
    give("decoration")
end

-- Picks command i (1-based) in view: a dimmed one says why; nothing while the question is open or once the tab cannot
-- be used. The status is read again right after a command.
local function pick(view, i)
    local key = M.COMMANDS[i]
    if key == nil or question ~= nil or not usable() then return end
    local ok, note = ready(key)
    if not ok then return say_dimmed(key, note) end
    RUN[key](view)
    status_at, status_job = nil, nil
end

-- The question's answers: Yes checks everything again, then sends; No (and Escape, leaving, closing, ...) says so.
local function answer_no()
    if question == nil then return end
    question = nil
    add_log(get_texts().not_sent)
end

local function answer_yes()
    local q = question
    if q == nil then return end
    question = nil
    if not usable() then return add_log(get_texts().not_sent) end
    local ok, note = ready("expedition")
    if not ok then return say_dimmed("expedition", note) end
    send_expedition()
    status_at, status_job = nil, nil
end

local function on_yes_down()
    pressed_question = question
end

-- A click ends a press: one made on an earlier question (held while that was answered and another asked) answers nothing.
local function answer_yes_click()
    local on = pressed_question
    pressed_question = nil
    if on == nil or on == question then answer_yes() end
end

local function go_back(view)
    if win.has_menu() then win.show_tab(view, "outpost") end
end

-- The panel -----------------------------------------------------------------------------------------------------------

-- The status columns (M.STATUS_COLUMNS): lists of { name, value }; value nil is a line without one.
local function status_columns()
    local st = status
    local texts = get_texts()
    local unknown = texts.unknown
    local known = {
        ["#population"] = { name = texts.population, value = tostring(st ~= nil and st.population or unknown), },
        ["#taxes"] = { name = texts.taxes, value = (st ~= nil and st.taxes ~= nil) and ui.format_money(st.taxes)
            or unknown, },
    }
    local listed = st ~= nil and st.resources or {}
    for _, r in ipairs(listed) do known[r.id] = { name = string.upper(r.name), value = string.upper(r.text), } end
    local columns, placed = {}, {}
    for c, ids in ipairs(M.STATUS_COLUMNS) do
        columns[c] = {}
        for _, id in ipairs(ids) do
            placed[id] = true
            columns[c][#columns[c] + 1] = known[id]
        end
    end
    local last = columns[#columns]
    for _, r in ipairs(listed) do
        if not placed[r.id] then last[#last + 1] = known[r.id] end
    end
    if st == nil or st.resources == nil then last[#last + 1] = { name = texts.resources_unknown, } end
    return columns
end

-- The commands' lines (left: number and name; ok and note: ready's answer), worked out again only when what ready reads
-- changed: the texts, the commands, the status, multiplayer and the research's name.
local function command_lines(sv, texts)
    local mp = is_multiplayer()
    local c = sv.commands
    if c ~= nil and c.texts == texts and c.built == built and c.build_failed == build_failed and c.status == status
        and c.mp == mp and c.tech_name == tech_name then
        return c
    end
    c = { texts = texts, built = built, build_failed = build_failed, status = status, mp = mp, tech_name = tech_name, }
    for i, key in ipairs(M.COMMANDS) do
        local ok, note = ready(key)
        c[i] = { left = fill(texts.numbered, { n = i, command = texts.commands[key], }), note = note or "",
            color = ok and "GREEN" or "DIM", }
    end
    sv.commands = c
    return c
end

local function render(view, sv)
    local texts = get_texts()
    local now = get_time()
    -- The status lines, again only when the status, the texts or the commands changed.
    if sv.lines == nil or sv.lines_status ~= status or sv.lines_texts ~= texts or sv.lines_built ~= built then
        sv.lines = term.format_columns(status_columns())
        sv.lines_status, sv.lines_texts, sv.lines_built = status, texts, built
    end
    local stats = sv.lines
    if sv.layout_spec == nil then
        sv.layout_spec = {
            prefix = "qm_manager",
            keys = M.COMMANDS,
            on_pick = function(i) pick(view, i) end,
            on_yes = answer_yes_click,
            on_yes_down = on_yes_down,
            on_no = answer_no,
            is_live = is_live,
            context = "Manager.click",
        }
    end
    sv.layout_spec.status_n = #stats
    term.lay_out(sv, sv.layout_spec)
    local lines = command_lines(sv, texts)
    -- The title, the status and the commands, written again only when their lines or the layout changed.
    if sv.drawn_content ~= sv.content or sv.drawn_stats ~= stats or sv.drawn_cmds ~= lines then
        sv.drawn_content, sv.drawn_stats, sv.drawn_cmds = sv.content, stats, lines
        term.show(sv.title, texts.title, "GREEN")
        term.show(sv.rule, term.RULE, "GREEN")
        for r, entry in ipairs(sv.stats) do term.show(entry, stats[r], "GREEN") end
        for i, key in ipairs(M.COMMANDS) do
            local entry, line = sv.cmd[key], lines[i]
            term.show(entry.left, line.left, line.color)
            term.show(entry.right, line.note, line.color)
        end
    end
    term.draw_log(sv, log, log_version)
    local q_text = ""
    if question ~= nil then
        if question.text == nil or question.texts ~= texts or question.status ~= status or question.built ~= built then
            local cmd = command("expedition")
            local name = status ~= nil and status.check_name or (cmd ~= nil and cmd.resource_id or "")
            question.text = fill(texts.question, { price = cmd ~= nil and number_text(cmd.price) or "?",
                resource = string.upper(name), })
            question.texts, question.status, question.built = texts, status, built
        end
        q_text = question.text
    end
    term.draw_prompt(sv, question, q_text, texts.yes, texts.no, now)
    -- The keys are this tab's for ARM_SECONDS while this window shows it and nothing else wants them.
    if frame_ok and is_live() then
        local handler = sv.key_handler
        if handler == nil then
            handler = {
                count = #M.COMMANDS,
                is_asking = function() return question ~= nil end,
                is_question_shown = function() return question ~= nil and question.shown == true end,
                on_number = pick,
                on_back = go_back,
                on_yes = answer_yes,
                on_no = answer_no,
                is_live = is_live,
                on_keys_off = on_keys_off,
            }
            sv.key_handler = handler
        end
        handler.has_back = win.has_menu()
        term.arm(view, M.id, handler, now)
    end
    return false
end

-- The tab (tablet.lua's tab contract) -----------------------------------------------------------------------------------

function M.label()
    return get_texts().tab
end

function M.menu_label()
    return get_texts().menu_label
end

function M.strip_label()
    return get_texts().strip_label
end

function M.unavailable()
    return get_texts().unavailable
end

M.is_on = manager_on

-- Items moved between the outpost and the submarine (the Transfer tab): the next read syncs the resources first; one in
-- progress, which may have counted them before they moved, is dropped.
function M.items_moved()
    synced_at, sync_due = nil, true
    status_at, status_job = nil, nil
end

-- Hidden only with OutpostManager off; greyed away from the own outpost or without a terminal attached there; else ok
-- with uncollected taxes as its note when above 0.
function M.state(now)
    frame_ok = false
    if not manager_on() then return "hidden", "" end
    local w = site.frame(now, "manager")
    local texts = get_texts()
    if not w.here then return "greyed", texts.own_outpost, texts.note_own_outpost end
    if not w.found.outpost then return "greyed", texts.missing_outpost, texts.note_missing_outpost end
    frame_ok = true
    local taxes = status ~= nil and status.taxes or nil
    local note = ""
    if taxes ~= nil and taxes > 0 then
        if note_taxes_val ~= taxes or note_taxes_texts ~= texts then
            note_taxes_val, note_taxes_texts = taxes, texts
            note_taxes_str = fill(texts.note_taxes, { money = ui.format_money(taxes), })
        end
        note = note_taxes_str
    end
    return "ok", texts.tab_tip, note
end

-- Status read while the Outpost menu shows: same budget and interval, only at the own outpost with a terminal.
function M.menu_read(now, shown)
    if not shown then
        menu_shown_now = false
        if not tab_shown_now then
            status_at = nil
            status_job, res_cache = nil, nil
        end
        return
    end
    if not menu_shown_now then
        menu_shown_now = true
        if synced_at == nil or now - synced_at >= M.MENU_SYNC_INTERVAL then
            sync_due = true
        end
    end
    if not frame_ok then return end
    local started = win.clock()
    if status_job == nil and (status_at == nil or now - status_at >= M.STATUS_INTERVAL) then
        status_at = now
        start_status()
    end
    if status_job ~= nil then step_status() end
    site.timed("manager read", win.clock() - started)
end

-- POPULATION, TAXES DUE and WEALTH for the Outpost menu's status lines, only at the own outpost with a terminal.
-- Cached on status and texts: zero allocations on idle frames.
function M.menu_status()
    if not frame_ok then return nil end
    local texts = get_texts()
    local st = status
    if menu_status_cache ~= nil and menu_status_st == st and menu_status_texts == texts then
        return menu_status_cache
    end
    local unknown = texts.unknown
    local wealth_name, wealth_val = texts.wealth, unknown
    if st ~= nil and st.resources ~= nil and (st.unread == nil or st.unread.synced == nil) then
        local resources = st.resources
        for i = 1, #resources do
            local r = resources[i]
            if r.id == "wealth" then
                wealth_name = string.upper(r.name)
                wealth_val = string.upper(r.text)
                break
            end
        end
    end
    menu_status_cache = {
        { name = texts.population, value = tostring(st ~= nil and st.population or unknown), },
        { name = texts.taxes, value = (st ~= nil and st.taxes ~= nil) and ui.format_money(st.taxes) or unknown, },
        { name = wealth_name, value = wealth_val, },
    }
    menu_status_st, menu_status_texts = st, texts
    return menu_status_cache
end

-- The outpost's Wealth text from the last status read (for the Trade menu line's note), and whether Manager is active
-- (at the own outpost with a terminal, not broken): nil when unreadable or resource sync failed.
function M.menu_wealth()
    if not frame_ok or win.is_tab_broken(M.id) then return nil, false end
    if status == nil or status.resources == nil or (status.unread ~= nil and status.unread.synced ~= nil) then
        return nil, true
    end
    local resources = status.resources
    for i = 1, #resources do
        local r = resources[i]
        if r.id == "wealth" then return r.text, true end
    end
    return nil, true
end

-- Shown: the commands built (once a round), then the status read when due, a step of it each frame until complete (the
-- time: the timing line's "manager read"). Not shown (the tab left): the question is No, and when the menu is not
-- showing either, a read in progress is dropped.
function M.read(now, shown)
    if not shown then
        answer_no()
        tab_shown_now = false
        if not menu_shown_now then
            status_at = nil
            status_job, res_cache = nil, nil
        end
        return
    end
    if not tab_shown_now then
        tab_shown_now = true
        if synced_at == nil or now - synced_at >= M.MENU_SYNC_INTERVAL then
            sync_due = true
        end
    end
    local started = win.clock()
    ensure_built()
    -- Read by the menu before the commands were built: again at once. Commands that cannot be built change nothing.
    if status ~= nil and status.with_commands ~= (built ~= nil) and status_job == nil then
        status_at = nil
    end
    if status_job == nil and (status_at == nil or now - status_at >= M.STATUS_INTERVAL) then
        status_at = now
        start_status()
    end
    if status_job ~= nil then step_status() end
    site.timed("manager read", win.clock() - started)
end

function M.build(view)
    ensure_built()
    term.ensure_patch(on_keys_off)
    return term.build_panel(view, "qm_manager_panel")
end

function M.render(view, sv)
    local started = win.clock()
    local drawing = render(view, sv)
    site.timed("manager draw", win.clock() - started)
    return drawing
end

-- Every frame: the question is No once no window is shown, or the tab can no longer be used or was left; with no window
-- open a status read in progress is dropped (and the timing line said, once: site.windows_closed). Then terminal.lua
-- acts on any key press held for this tab.
function M.tick(any_open)
    if question ~= nil and (not any_open or not frame_ok or question.view.tab ~= M.id) then answer_no() end
    if not any_open then
        status_job = nil
        menu_shown_now, tab_shown_now = false, false
        site.windows_closed()
    end
    term.step_keys(M.id, any_open)
end

function M.on_open()
    texts_cache = nil
    sync_due, status_at, synced_at = true, nil, nil
    status_job, res_cache = nil, nil
    menu_shown_now, tab_shown_now = false, false
end

-- A window showing the tab put away or closed: its question is No.
function M.on_close(view)
    if question ~= nil and question.view == view then answer_no() end
end

-- Round end: the round's commands, status, question and log are forgotten, and the keys let go.
function M.round_end()
    question, pressed_question = nil, nil
    issued_at = {}
    built, build_failed = nil, nil
    status, status_at, sync_due = nil, nil, true
    synced_at, menu_shown_now, tab_shown_now = nil, false, false
    status_job, res_cache = nil, nil
    note_taxes_val, note_taxes_texts, note_taxes_str = nil, nil, nil
    menu_status_cache, menu_status_st, menu_status_texts = nil, false, nil
    tech_name = nil
    log, log_version = {}, log_version + 1
    term.disarm(M.id)
end

-- Escape, or the tab broken: the open question is No.
function M.close_box()
    if question ~= nil then
        answer_no()
        return true
    end
    return false
end

-- The tab's state for tests and the console.
function M.get_state()
    return {
        built = built,
        build_failed = build_failed,
        status = status,
        log = log,
        question = question,
        armed_until = term.armed_until(M.id),
        keys = term.keys(),
        reading = status_job ~= nil,
    }
end

-- qm: the Quartermaster table; addon: QuartermasterOutpost (its site, trade and manager loaded). Raises without the
-- window's plug-in points (tablet.show_tab, tablet.close_view and Quartermaster.terminal); else resets the tab,
-- touching no game type.
function M.install(quartermaster, addon)
    qm, QO = quartermaster, addon
    win = qm.tablet
    term = qm.terminal
    if type(win.show_tab) ~= "function" or type(win.close_view) ~= "function" or type(term) ~= "table" then
        error("needs Quartermaster's tablet.show_tab, tablet.close_view and terminal (Quartermaster 0.6.0)", 0)
    end
    M.ARM_SECONDS = term.ARM_SECONDS
    M.BLINK_SECONDS = term.BLINK_SECONDS
    M.MIN_LOG = term.MIN_LOG
    M.LOG_KEEP = term.LOG_KEEP
    ui, shared = win.ui, qm.shared
    site, rules, trade = QO.site, QO.manager, QO.trade
    own_switch, switch_looked = nil, false
    texts_cache = nil
    frame_ok = false
    built, build_failed, said_left_out = nil, nil, {}
    api, status, status_at, sync_due = nil, nil, nil, true
    synced_at, menu_shown_now, tab_shown_now = nil, false, false
    status_job, res_cache = nil, nil
    note_taxes_val, note_taxes_texts, note_taxes_str = nil, nil, nil
    menu_status_cache, menu_status_st, menu_status_texts = nil, false, nil
    said_unread, tech_name, warned = {}, nil, {}
    log, log_version = {}, 0
    question, pressed_question = nil, nil
    return true
end

return M
