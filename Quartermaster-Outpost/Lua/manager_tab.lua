-- Quartermaster H&H - Outpost: the window's Manager tab (the tab contract at the top of Quartermaster/Lua/tablet.lua), a
-- terminal-style screen that runs Home & Harbor's outpost manager's services. At the crew's own outpost, with a
-- Quartermaster Terminal attached there (site.lua), a near-black panel in green monospaced text (GUI.Style.
-- MonospacedFont, as the game's own Terminal) shows the outpost's status (population, uncollected taxes and each resource
-- that is not hidden, as the manager's status report lists them), six numbered commands (collect taxes, send an
-- expedition, arrange trades, manage the outpost, the device and the decoration catalog), the log of their results and
-- a prompt with a blinking cursor. A command that cannot run now is dimmed with its reason at its right; picking it says
-- that reason and does nothing. Commands 1, 2, 4, 5 and 6 are the manager's own steps (manager.lua); 3 shows the Trade
-- tab in the same window. Single player only, but for 3. Search and the category buttons do not filter this tab.
--
-- Picking: a click on a command line, or its number (number row or numpad, 1 to 6) while a window shows this tab and
-- nothing else wants the keys (no text box typing, no menu that blocks input, no command menu, no conversation, no
-- other message box covering the screen). Order inside one game tick: PlayerInput, the hotbar (CharacterInventory.
-- UpdateSlotInput), then the think hook. So the window's think publishes for ARM_SECONDS that the keys are this tab's;
-- the next tick a Before patch on UpdateSlotInput skips the hotbar (PreventExecution) only when one of those number
-- keys (Y and N too while the question is open: a slot may be bound to them) is hit and nothing else took the keys
-- since, and the tab's tick acts on that press: one press never does both. A press is dropped only in the one tick that
-- also hides the tab or gives the keys to something else (a click landing with it), and with another slot's key pressed
-- in the very same tick, which the skipped hotbar does not see either. What the patch acts on expires by itself once
-- the tab stops refreshing it (closed, put away, broken, round over, think not running). The expedition asks first, in
-- place of the prompt (Y or N, or a click; Escape, leaving the tab, closing the window, undocking, round end and the
-- setting going off are No); Yes checks everything again.
--
-- The commands are read from an event instance of the tab's own, built the first time the tab is shown in a round
-- (manager.build); one of another shape is dimmed "not available", said once. The status is read while the tab is
-- shown, at most every STATUS_INTERVAL seconds and right after a command, the resources synced with the outpost's items
-- first each time the tab is shown (as the Trade tab does); a value that cannot be read shows "?", said once. A read is
-- spread over frames (manager.read_step, within STATUS_BUDGET a frame) and shown once complete; which resources are
-- listed, and their names, are read once a showing. The status lines are worked out again only when the status, the
-- texts or the commands changed, a command's line only when what it depends on changed. The log
-- is shared by every window and kept until round end. Nothing of the DLC is touched until the tab is shown. Every
-- button checks it is still live (the same Lua state, the tab not broken). Loaded by Lua/Autorun/init.lua via dofile.
-- Client-side only.
-- luacheck: read globals Quartermaster QuartermasterOutpost GUI Vector2 Point Color LuaUserData ConfigService
-- luacheck: read globals SettingBase Game Hook PlayerInput Keys

local M = {}

M.id = "manager"
M.name = "Manager"
M.SETTING = "OutpostManager"
-- Seconds between two reads of the status while the tab is shown, and of a read one frame may take (on the window's
-- clock), after one step at least.
M.STATUS_INTERVAL = 2
M.STATUS_BUDGET = 0.001
-- Seconds the keys stay this tab's after the last frame that found them free (what the hotbar patch acts on).
M.ARM_SECONDS = 0.25
-- Seconds after a catalog is issued, or its issue raised, in which the same command issues no other (give).
M.ISSUE_SECONDS = 0.1
-- Seconds the cursor is shown, then hidden.
M.BLINK_SECONDS = 0.5
-- Log lines shown at least (on a low panel every line gets lower first, lay_out), and kept.
M.MIN_LOG = 4
M.LOG_KEEP = 50
-- The panel's inner area (share of the panel), and a command line's two columns.
M.INSET = 0.94
-- The status columns, left to right, each in shown order: the people, the place, and the stores, which also takes every
-- resource named in none. "#population" and "#taxes" are the manager's own values; the rest are resource identifiers.
M.STATUS_COLUMNS = {
    { "#population", "bunks", "happiness", "security", },
    { "wealth", "#taxes", "reactor", "researchstation", },
    { "food", },
}
-- The fewest dots between a status name and its value, and the spaces between two status columns.
M.STATUS_DOTS = 2
M.STATUS_GAP = 3
M.COLUMNS = { command = 0.52, note = 0.48, }
M.PROMPT_COLUMNS = { text = 0.6, yes = 0.2, no = 0.2, }
-- The commands, in shown order; a number key picks the same place.
M.COMMANDS = { "collect", "expedition", "trade", "manage", "device", "decoration", }
-- The hotbar patch's identifier (Hook.Patch replaces one of the same identifier on the same method).
M.HOTBAR_PATCH_ID = "QuartermasterOutpost.manager.hotbar"
-- The colours: the panel, the text, a dimmed command, a failure, a hovered line.
M.BACKGROUND = { 6, 14, 8, 245, }
M.GREEN = { 90, 230, 110, 255, }
M.DIM = { 45, 110, 55, 255, }
M.WARN = { 235, 190, 80, 255, }
M.HOVER = { 30, 80, 40, 200, }
M.CLEAR = { 0, 0, 0, 0, }

-- Module state (reset on install) ------------------------------------------------------------------------------------

local qm, QO, win, ui, shared, site, rules, trade = nil, nil, nil, nil, nil, nil, nil, nil
local own_switch, switch_looked = nil, false
local texts_cache = nil
local frame_ok = false
-- The commands (manager.build), or why they could not be read (latched until round end).
local built, build_failed = nil, nil
local said_left_out = {}
-- The status: the outpost data static (nil until first read; false once its types were found missing), the last read
-- (manager.read_step's, with researched, tech_name and can_manage), when it was read (nil: at the next read), and
-- whether the next read syncs first.
local api, status, status_at, sync_due = nil, nil, nil, true
-- The status read in progress ({ r: manager.new_read's, stage }), and the resources' list kept for this showing
-- (manager.read_step's cache).
local status_job, res_cache = nil, nil
local said_unread = {}
local tech_name = nil
-- The log ({ { text, warn } }, oldest first), and its version (one more at each line).
local log, log_version = {}, 0
-- The open question ({ view, shown: drawn at least once, so a key can answer it }), nil when none.
local question = nil
local issued_at = {} -- catalog command -> when it last issued one, or raised doing so (give)
-- The keys: until when they are this tab's (nil: not), the view that took them, the frame they were last checked in
-- (keys_at) and its answer; the keys themselves (looked up once), and whether the hotbar patch is in.
local armed_until, armed_view = nil, nil
-- Whether the hotbar patch kept a number key from the hotbar this tick (the tab's tick then takes it, whatever the time).
local hotbar_took = false
local keys_at, keys_free_now = nil, false
local keys = nil
local patched = false
local statics = nil
local colors = nil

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
            tab_tip = text("qmmanager.tabtip", "Run the outpost manager's services from a terminal."),
            unavailable = text("qmmanager.unavailable",
                "The Manager tab is off until the next load after an error. See the console (F3)."),
            missing_outpost = text("qmoutpost.missingoutpost",
                "Attach a Quartermaster Terminal at the outpost to use this tab."),
            title = text("qmmanager.title", "OUTPOST MANAGEMENT TERMINAL"),
            population = text("qmmanager.population", "POPULATION"),
            taxes = text("qmmanager.taxes", "TAXES DUE"),
            resources_unknown = text("qmmanager.resourcesunknown", "RESOURCES ?"),
            unknown = text("qmmanager.unknown", "?"),
            commands = {
                collect = text("qmmanager.collect", "COLLECT TAXES"),
                expedition = text("qmmanager.expedition", "SEND EXPEDITION"),
                trade = text("qmmanager.trade", "ARRANGE TRADES"),
                manage = text("qmmanager.manage", "MANAGE OUTPOST"),
                device = text("qmmanager.device", "GET DEVICE CATALOG"),
                decoration = text("qmmanager.decoration", "GET DECORATION CATALOG"),
            },
            numbered = text("qmmanager.numbered", "[[n]] [command]"),
            taxes_ready = text("qmmanager.taxesready", "[money] ready"),
            price = text("qmmanager.price", "[price] [resource]"),
            opens_trade = text("qmmanager.openstrade", "opens the Trade tab"),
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
            trade_off = text("qmmanager.tradeoff", "the Trade tab is off"),
            trade_broken = text("qmmanager.tradebroken", "the Trade tab is off after an error"),
            trade_missing = text("qmmanager.trademissing", "the Trade tab did not load"),
            trade_greyed = text("qmmanager.tradegreyed", "the Trade tab cannot be used now"),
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
            trade_shown = text("qmmanager.tradeshown", "Trade tab opened."),
            trade_not_shown = text("qmmanager.tradenotshown", "The Trade tab could not be shown."),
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
    while #log > M.LOG_KEEP do table.remove(log, 1) end
    log_version = log_version + 1
end

-- A failure's log line beside its console line, once per what (as the console's is, log_error_once).
local warned = {}
local function warn_once(what, line)
    if warned[what] then return end
    warned[what] = true
    add_log(line, true)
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
        status_job = { r = rules.new_read(api, sync_due, command("expedition"), res_cache), stage = "rules", }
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
    if job.r.sync and st.synced == true then sync_due = false end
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

-- Whether command key can run now for view, and the note at its right: what it gives when it can, why not when not.
local function ready(key, view)
    local texts = get_texts()
    if key == "trade" then
        if QO.trade_tab == nil then return false, texts.trade_missing end
        if win.is_tab_broken("trade") then return false, texts.trade_broken end
        local seen = view ~= nil and view.tab_seen ~= nil and view.tab_seen.trade or nil
        if seen == nil or seen.state == "hidden" then return false, texts.trade_off end
        if seen.state ~= "ok" then return false, (seen.tip ~= nil and seen.tip ~= "") and seen.tip or texts.trade_greyed end
        return true, texts.opens_trade
    end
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
            add_log(fill(texts.collected, { money = ui.format_money(moved), }))
        end
    end)
    if not ok then failed("collect", err, texts.collect_failed) end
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
    if not ok then return failed("expedition", result, texts.expedition_failed) end
    if result == "sent" then
        add_log(fill(texts.sent, { price = number_text(detail), resource = name, }))
    elseif result == "short" then
        add_log(fill(texts.short, { resource = name, }))
    elseif result == "nodest" then
        add_log(texts.no_destination)
    elseif result == "maybe" then
        failed("expedition", detail, texts.maybe)
    elseif result == "unpaid" then
        failed("expedition.charge", detail, texts.unpaid)
    else
        failed("expedition.check", detail, texts.check_error)
    end
end

function RUN.trade(view)
    local texts = get_texts()
    if win.show_tab(view, "trade") == true then
        add_log(texts.trade_shown)
    else
        add_log(texts.trade_not_shown, true)
    end
end

-- A dimmed command picked: its reason (the Trade tab's own tooltip may end in a full stop).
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
    if ok then add_log(texts.managed) else failed("manage", err, texts.manage_failed) end
end

local function give(key)
    local texts = get_texts()
    local item = texts.items[key]
    local ctl = shared.controlled_character()
    if ctl == nil then return add_log(texts.no_character, true) end
    -- The game spawns the item a moment later (SpawnAction queues it), so the check for one already carried cannot see a
    -- catalog issued in this same moment, by a key and a click together.
    local now = get_time()
    if issued_at[key] ~= nil and now - issued_at[key] < M.ISSUE_SECONDS then return add_log(texts.just_issued, true) end
    issued_at[key] = now
    local name = tostring(ctl.Name)
    local ok, result = pcall(rules.give, command(key), built.event, ctl)
    if ok and result ~= "given" then issued_at[key] = nil end
    if not ok then return failed("give." .. key, result, fill(texts.give_failed, { item = item, })) end
    if result == "carrying" then
        add_log(fill(texts.carrying, { name = name, item = item, }))
    else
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
    local ok, note = ready(key, view)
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
    local ok, note = ready("expedition", q.view)
    if not ok then return say_dimmed("expedition", note) end
    send_expedition()
    status_at, status_job = nil, nil
end

-- The keys ------------------------------------------------------------------------------------------------------------

-- The engine's statics the key check reads, and the keys, looked up once (a failure: the keys stay off, said once).
local function ensure_keys()
    if keys ~= nil then return keys ~= false end
    local ok, err = pcall(function()
        local k = { numbers = {}, }
        for i = 1, #M.COMMANDS do
            local row, pad = Keys["D" .. i], Keys["NumPad" .. i]
            if row == nil or pad == nil then error("the number keys are not readable", 0) end
            k.numbers[#k.numbers + 1] = row
            k.numbers[#k.numbers + 1] = pad
            k[i] = { row, pad, }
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
        QO.log("the Manager tab's number keys are off: " .. tostring(err))
        warn_once("keys", get_texts().keys_off)
    end
    return keys ~= false
end

-- A message box that covers the screen: any but an in-game notification, a vote or a hint (a conversation's own box is
-- in-game; the conversation itself is ruled out with IsDialogOpen). The list also holds plain frames, with no Closed and
-- no type (the round summary, GameSession.cs:1613; the death prompt, DeathPrompt.cs:402): reading those raises, and
-- they cover the screen.
local function is_covered()
    for box in shared.iter_clr(GUI.MessageBox.MessageBoxes) do
        local has_closed, closed = pcall(function() return box.Closed end)
        if box ~= nil and not (has_closed and closed == true) then
            local ok, kind = pcall(function() return box.MessageBoxType end)
            local notice = false
            if ok then
                for _, t in ipairs(statics.box_types) do
                    if kind == t then notice = true end
                end
            end
            if not notice then return true end
        end
    end
    return false
end

local function is_nothing_on_keys()
    if GUI.KeyboardDispatcher.Subscriber ~= nil or GUI.InputBlockingMenuOpen == true then return false end
    if statics.crew.IsCommandInterfaceOpen == true then return false end
    if statics.conversation.IsDialogOpen == true then return false end
    return not is_covered()
end

-- Whether nothing else wants the keys now (the list at the top of this file), once a frame; unreadable: not, said once.
local function are_keys_free(now)
    if keys_at == now then return keys_free_now end
    keys_at = now
    keys_free_now = false
    if not ensure_keys() then return false end
    local ok, free = pcall(is_nothing_on_keys)
    if not ok then
        win.log_error_once("Manager.keys", free)
        warn_once("keys", get_texts().keys_off)
        return false
    end
    keys_free_now = free == true
    return keys_free_now
end

local function is_hit(key)
    return PlayerInput.KeyHit(key) == true
end

-- A tick in which the keys were this tab's (published the tick before): a number picks its command, or, while the
-- question is open, does nothing (the hotbar did not get it either); Y and N answer it once it has been drawn (not a key
-- that lands with the click that opened it).
local function take_keys(view)
    if question ~= nil then
        if not question.shown then return end
        if is_hit(keys.yes) then
            answer_yes()
        elseif is_hit(keys.no) then
            answer_no()
        end
        return
    end
    for i = 1, #M.COMMANDS do
        if is_hit(keys[i][1]) or is_hit(keys[i][2]) then return pick(view, i) end
    end
end

-- Whether the keys are this tab's now: published by a window showing it (render) and still showing it, not yet expired,
-- the keys read, the same Lua state and the tab not broken. The hotbar patch and the tab's tick both ask this one question.
local function keys_ours(now)
    return armed_until ~= nil and armed_view ~= nil and armed_view.tab == M.id and now <= armed_until
        and type(keys) == "table" and is_live()
end

-- Whether a key this tab takes is hit: a command's number, and Y or N too while the question is open.
local function is_own_key_hit()
    for _, key in ipairs(keys.numbers) do
        if is_hit(key) then return true end
    end
    return question ~= nil and (is_hit(keys.yes) or is_hit(keys.no))
end

-- Before CharacterInventory.UpdateSlotInput: the hotbar skipped (PreventExecution) in a tick a key this tab takes is hit
-- while the keys are its own (keys_ours) and still nothing else wants them; the tab's tick then takes that press.
local function hotbar(ptable)
    local now = get_time()
    if not keys_ours(now) or not is_own_key_hit() or not are_keys_free(now) then return end
    ptable.PreventExecution = true
    hotbar_took = true
end

-- The patch, put in the first time the tab is shown (a failure: the keys stay off, said once).
local function ensure_patch()
    if patched then return end
    patched = true
    local ok, err = pcall(function()
        Hook.Patch(M.HOTBAR_PATCH_ID, "Barotrauma.CharacterInventory", "UpdateSlotInput", function(_, ptable)
            local ok_hot, err_hot = pcall(hotbar, ptable)
            if not ok_hot then
                win.log_error_once("Manager.hotbar", err_hot)
                warn_once("keys", get_texts().keys_off)
            end
        end, Hook.HookMethodType.Before)
    end)
    if not ok then
        keys = false
        QO.log("the Manager tab's number keys are off: the hotbar could not be patched (" .. tostring(err) .. ").")
        warn_once("keys", get_texts().keys_off)
    end
end

-- The panel -----------------------------------------------------------------------------------------------------------

local function get_colors()
    if colors == nil then
        colors = {}
        for _, name in ipairs({ "BACKGROUND", "GREEN", "DIM", "WARN", "HOVER", "CLEAR", }) do
            local c = M[name]
            pcall(function() colors[name] = Color(c[1], c[2], c[3], c[4]) end)
        end
    end
    return colors
end

local function mono_font()
    local ok, font = pcall(function() return GUI.Style.MonospacedFont end)
    if ok and font ~= nil then return font end
    return GUI.Style.Font
end

-- A text block's text and colour, each written only when it changed (entry: the block's cache). The colour goes to every
-- state: a button hands its own (hovered, pressed) down to its text, whose default then is black (GUIButton.cs:413).
local function show(entry, value, color)
    if entry.text ~= value then
        entry.text = value
        entry.block.Text = shared.make_rich_string(value, false)
    end
    if entry.color ~= color then
        entry.color = color
        local c = get_colors()[color]
        if c ~= nil then
            pcall(function()
                entry.block.OverrideTextColor(c)
                entry.block.PressedTextColor = c
                entry.block.HoverSelectedTextColor = c
            end)
        end
    end
end

local function block(parent_rt, share, user_data, font)
    local b = GUI.TextBlock(GUI.RectTransform(Vector2(share, 1.0), parent_rt), shared.make_rich_string("", false), nil,
        font, GUI.Alignment.CenterLeft)
    b.CanBeFocused = false
    b.UserData = user_data
    -- Too long for its place: scaled down to fit, never drawn over the next.
    pcall(function() b.AutoScaleHorizontal = true end)
    return { block = b, text = "", color = nil, }
end

local function row(sv, height, user_data)
    local r = GUI.LayoutGroup(GUI.RectTransform(Point(sv.width, height), sv.content.RectTransform), true,
        GUI.Anchor.CenterLeft)
    r.Stretch = true
    r.CanBeFocused = false
    r.UserData = user_data
    return r
end

-- A line that can be clicked: a button with no style (no sprite: only its colours, clear until hovered).
local function line_button(parent_rt, size, user_data, on_click)
    local b = GUI.Button(GUI.RectTransform(size, parent_rt), shared.make_raw_lstring(""), GUI.Alignment.CenterLeft, nil)
    b.UserData = user_data
    local c = get_colors()
    pcall(function()
        b.Color = c.CLEAR
        b.HoverColor = c.HOVER
        b.PressedColor = c.HOVER
        b.SelectedColor = c.CLEAR
    end)
    b.OnClicked = function()
        if is_live() then win.try("Manager.click", on_click) end
        return true
    end
    return b
end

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

-- The status lines: each column's names at its left and values at its right, dots between. Every line has the same
-- number of characters, so in the monospaced font the columns line up and a narrow panel scales all of them alike
-- (a block scales by its own text's width).
local function status_lines()
    local columns = status_columns()
    local widths, count = {}, 0
    for c, column in ipairs(columns) do
        widths[c] = 0
        for _, stat in ipairs(column) do
            local w = #stat.name
            if stat.value ~= nil then w = w + #stat.value + M.STATUS_DOTS + 2 end
            widths[c] = math.max(widths[c], w)
        end
        count = math.max(count, #column)
    end
    local lines = {}
    for r = 1, count do
        local parts = {}
        for c, column in ipairs(columns) do
            local stat = column[r] or { name = "", }
            if stat.value ~= nil then
                parts[c] = stat.name .. " " .. string.rep(".", widths[c] - #stat.name - #stat.value - 2) .. " " .. stat.value
            else
                parts[c] = stat.name .. string.rep(" ", widths[c] - #stat.name)
            end
        end
        lines[r] = table.concat(parts, string.rep(" ", M.STATUS_GAP))
    end
    return lines
end

-- The lines, laid out again when the panel's size or the number of status lines changed: the title, a rule, the status
-- lines, the commands, the log (what is left, at least MIN_LOG lines when the panel is tall enough) and the prompt,
-- each line as high as the panel allows (at most the window's line height).
local function lay_out(view, sv, status_n)
    local w, h = sv.panel.Rect.Width, sv.panel.Rect.Height
    if sv.laid_w == w and sv.laid_h == h and sv.laid_n == status_n then return end
    sv.laid_w, sv.laid_h, sv.laid_n = w, h, status_n
    sv.logs_version = nil
    if sv.content ~= nil then
        local old = sv.content
        pcall(function() old.RectTransform.Parent = nil end)
    end
    local content = GUI.LayoutGroup(GUI.RectTransform(Vector2(M.INSET, M.INSET), sv.panel.RectTransform,
        GUI.Anchor.Center), false)
    content.CanBeFocused = false
    content.UserData = "qm_manager_content"
    sv.content = content
    sv.width = math.max(1, math.floor(w * M.INSET))
    local inner_h = math.max(1, math.floor(h * M.INSET))
    local fixed = 2 + status_n + 1 + #M.COMMANDS + 1 + 1
    local line_h = math.max(1, math.min(ui.line_height(), math.floor(inner_h / (fixed + M.MIN_LOG))))
    local log_n = math.max(0, math.floor(inner_h / line_h) - fixed)
    local font = mono_font()
    sv.title = block(row(sv, line_h, "qm_manager_title").RectTransform, 1.0, "qm_manager_title_text", font)
    sv.rule = block(row(sv, line_h, "qm_manager_rule").RectTransform, 1.0, "qm_manager_rule_text", font)
    sv.stats = {}
    for r = 1, status_n do
        sv.stats[r] = block(row(sv, line_h, "qm_manager_status:" .. r).RectTransform, 1.0, "qm_manager_status_text", font)
    end
    row(sv, line_h, "qm_manager_gap")
    sv.cmd = {}
    for i, cmd_key in ipairs(M.COMMANDS) do
        local b = line_button(content.RectTransform, Point(sv.width, line_h), "qm_manager_cmd:" .. cmd_key,
            function() pick(view, i) end)
        local inner = GUI.LayoutGroup(GUI.RectTransform(Vector2(1.0, 1.0), b.RectTransform), true, GUI.Anchor.CenterLeft)
        inner.Stretch = true
        inner.CanBeFocused = false
        sv.cmd[cmd_key] = { button = b, left = block(inner.RectTransform, M.COLUMNS.command, "qm_manager_cmd_text", font),
            right = block(inner.RectTransform, M.COLUMNS.note, "qm_manager_cmd_note", font), }
    end
    row(sv, line_h, "qm_manager_gap")
    sv.logs = {}
    for i = 1, log_n do
        sv.logs[i] = block(row(sv, line_h, "qm_manager_log:" .. i).RectTransform, 1.0, "qm_manager_log_text", font)
    end
    local prompt = row(sv, line_h, "qm_manager_prompt")
    sv.prompt = block(prompt.RectTransform, M.PROMPT_COLUMNS.text, "qm_manager_prompt_text", font)
    local yes = line_button(prompt.RectTransform, Vector2(M.PROMPT_COLUMNS.yes, 1.0), "qm_manager_yes", answer_yes)
    local no = line_button(prompt.RectTransform, Vector2(M.PROMPT_COLUMNS.no, 1.0), "qm_manager_no", answer_no)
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
end

local RULE = string.rep("-", 48)

-- The commands' lines (left: number and name; ok and note: ready's answer), worked out again only when what ready reads
-- changed: the texts, the commands, the status, multiplayer, the research's name and the Trade tab's state in view.
local function command_lines(view, sv, texts)
    local seen = view ~= nil and view.tab_seen ~= nil and view.tab_seen.trade or nil
    local seen_state, seen_tip = nil, nil
    if seen ~= nil then seen_state, seen_tip = seen.state, seen.tip end
    local mp, broken = is_multiplayer(), win.is_tab_broken("trade")
    local c = sv.commands
    if c ~= nil and c.texts == texts and c.built == built and c.build_failed == build_failed and c.status == status
        and c.mp == mp and c.tech_name == tech_name and c.trade_tab == QO.trade_tab and c.broken == broken
        and c.seen_state == seen_state and c.seen_tip == seen_tip then
        return c
    end
    c = { texts = texts, built = built, build_failed = build_failed, status = status, mp = mp, tech_name = tech_name,
        trade_tab = QO.trade_tab, broken = broken, seen_state = seen_state, seen_tip = seen_tip, }
    for i, key in ipairs(M.COMMANDS) do
        local ok, note = ready(key, view)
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
        sv.lines, sv.lines_status, sv.lines_texts, sv.lines_built = status_lines(), status, texts, built
    end
    local stats = sv.lines
    lay_out(view, sv, #stats)
    local lines = command_lines(view, sv, texts)
    -- The title, the status and the commands, written again only when their lines or the layout changed.
    if sv.drawn_content ~= sv.content or sv.drawn_stats ~= stats or sv.drawn_cmds ~= lines then
        sv.drawn_content, sv.drawn_stats, sv.drawn_cmds = sv.content, stats, lines
        show(sv.title, texts.title, "GREEN")
        show(sv.rule, RULE, "GREEN")
        for r, entry in ipairs(sv.stats) do show(entry, stats[r], "GREEN") end
        for i, key in ipairs(M.COMMANDS) do
            local entry, line = sv.cmd[key], lines[i]
            show(entry.left, line.left, line.color)
            show(entry.right, line.note, line.color)
        end
    end
    local n = #sv.logs
    if sv.logs_version ~= log_version then
        sv.logs_version = log_version
        for i = 1, n do
            local item = log[#log - n + i]
            show(sv.logs[i], item ~= nil and ("> " .. item.text) or "", (item ~= nil and item.warn) and "WARN" or "GREEN")
        end
    end
    local asking = question ~= nil
    if sv.asking ~= asking then
        sv.asking = asking
        sv.yes.button.Visible = asking
        sv.no.button.Visible = asking
    end
    if asking then
        local cmd = command("expedition")
        local name = status ~= nil and status.check_name or (cmd ~= nil and cmd.resource_id or "")
        show(sv.prompt, fill(texts.question, { price = cmd ~= nil and number_text(cmd.price) or "?",
            resource = string.upper(name), }), "GREEN")
        show(sv.yes, texts.yes, "GREEN")
        show(sv.no, texts.no, "GREEN")
        question.shown = true
    else
        local on = math.floor(now / M.BLINK_SECONDS) % 2 == 0
        show(sv.prompt, on and "> _" or ">", "GREEN")
    end
    -- The keys are this tab's for ARM_SECONDS while this window shows it and nothing else wants them.
    if frame_ok and is_live() and are_keys_free(now) then
        armed_until, armed_view = now + M.ARM_SECONDS, view
    end
    return false
end

local function build_panel(view)
    local panel = GUI.Frame(GUI.RectTransform(Vector2(1.0 - win.CATEGORY_COLUMN_WIDTH, 1.0), view.body.RectTransform),
        nil)
    panel.UserData = "qm_manager_panel"
    panel.Visible = false
    panel.IgnoreLayoutGroups = true
    panel.CanBeFocused = false
    local c = get_colors()
    pcall(function()
        panel.Color = c.BACKGROUND
        panel.HoverColor = c.BACKGROUND
    end)
    return { panel = panel, content = nil, layout_key = nil, width = nil, cells = {}, cmd = {}, logs = {}, }
end

-- The tab (tablet.lua's tab contract) -----------------------------------------------------------------------------------

function M.label()
    return get_texts().tab
end

function M.unavailable()
    return get_texts().unavailable
end

-- Hidden with OutpostManager off or away from the own outpost; greyed without a terminal attached at the outpost; else
-- ok.
function M.state(now)
    frame_ok = false
    if not manager_on() then return "hidden", "" end
    local w = site.frame(now, "manager")
    if not w.here then return "hidden", "" end
    local texts = get_texts()
    if not w.found.outpost then return "greyed", texts.missing_outpost end
    frame_ok = true
    return "ok", texts.tab_tip
end

-- Shown: the commands built (once a round), then the status read when due, a step of it each frame until complete (the
-- time: the timing line's "manager read"). Not shown (the tab left): the question is No, a read in progress dropped,
-- and the next show syncs, lists the resources and reads at once.
function M.read(now, shown)
    if not shown then
        answer_no()
        sync_due, status_at = true, nil
        status_job, res_cache = nil, nil
        return
    end
    local started = win.clock()
    ensure_built()
    if status_job == nil and (status_at == nil or now - status_at >= M.STATUS_INTERVAL) then
        status_at = now
        start_status()
    end
    if status_job ~= nil then step_status() end
    site.timed("manager read", win.clock() - started)
end

function M.build(view)
    ensure_built()
    ensure_patch()
    return build_panel(view)
end

function M.render(view, sv)
    local started = win.clock()
    local drawing = render(view, sv)
    site.timed("manager draw", win.clock() - started)
    return drawing
end

-- Every frame: the question is No once no window is shown, or the tab can no longer be used or was left; with no window
-- open a status read in progress is dropped (and the timing line said, once: site.windows_closed). Then a key
-- press the hotbar patch kept for this tab, or one in a tick the keys are this tab's, is acted on if its window still
-- shows the tab and still nothing else wants the keys (asked afresh: the GUI's clicks ran since the hotbar); then the
-- keys are no longer this tab's until a window showing it finds them free again (render).
function M.tick(any_open)
    local now = get_time()
    if question ~= nil and (not any_open or not frame_ok or question.view.tab ~= M.id) then answer_no() end
    if not any_open then
        status_job = nil
        site.windows_closed()
    end
    local view = armed_view
    keys_at = nil
    local ours = any_open and view ~= nil and view.tab == M.id and (hotbar_took or keys_ours(now)) and are_keys_free(now)
    hotbar_took = false
    armed_until, armed_view = nil, nil
    if ours then take_keys(view) end
end

function M.on_open()
    texts_cache = nil
    sync_due, status_at = true, nil
    status_job, res_cache = nil, nil
end

-- A window showing the tab put away or closed: its question is No.
function M.on_close(view)
    if question ~= nil and question.view == view then answer_no() end
end

-- Round end: the round's commands, status, question and log are forgotten, and the keys let go.
function M.round_end()
    question = nil
    issued_at = {}
    built, build_failed = nil, nil
    status, status_at, sync_due = nil, nil, true
    status_job, res_cache = nil, nil
    tech_name = nil
    log, log_version = {}, log_version + 1
    armed_until, armed_view, hotbar_took = nil, nil, false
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
    return { built = built, build_failed = build_failed, status = status, log = log, question = question,
        armed_until = armed_until, keys = keys, reading = status_job ~= nil, }
end

-- qm: the Quartermaster table; addon: QuartermasterOutpost (its site, trade and manager loaded). Raises without the
-- window's plug-in points (tablet.show_tab, tablet.close_view); else resets the tab, touching no game type.
function M.install(quartermaster, addon)
    qm, QO = quartermaster, addon
    win = qm.tablet
    if type(win.show_tab) ~= "function" or type(win.close_view) ~= "function" then
        error("needs Quartermaster's tablet.show_tab and tablet.close_view (Quartermaster 0.3.0)", 0)
    end
    ui, shared = win.ui, qm.shared
    site, rules, trade = QO.site, QO.manager, QO.trade
    own_switch, switch_looked = nil, false
    texts_cache = nil
    frame_ok = false
    built, build_failed, said_left_out = nil, nil, {}
    api, status, status_at, sync_due = nil, nil, nil, true
    status_job, res_cache = nil, nil
    said_unread, tech_name, warned = {}, nil, {}
    log, log_version = {}, 0
    question = nil
    armed_until, armed_view, keys_at, keys_free_now, hotbar_took = nil, nil, nil, false, false
    keys, patched, statics, colors = nil, false, nil, nil
    return true
end

return M
