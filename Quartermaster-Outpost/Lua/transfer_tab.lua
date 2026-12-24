-- Quartermaster H&H - Outpost: the window's Transfer tab (the tab contract at the top of Quartermaster/Lua/tablet.lua).
-- At the crew's own outpost, with a Quartermaster Terminal attached at the outpost and one on the submarine (site.lua),
-- it moves items between the two: two sides, Take to sub (the outpost's movable items) and Send to outpost (the sub's),
-- one line per item type and quality with its icon, name, how many are on this side, how many the other side has, a
-- picker (-, +, all, none), the reason Suggest gave, and a Locate button while Quartermaster's LocateButton is on.
-- Search and the category buttons filter the shown side. Footer: "Take N, send M", Suggest (fills both sides from
-- needs.lua's rules and narrows the list to the cart, then reads Show all), Clear and Transfer (a yes/no box; Yes moves
-- them, move.lua). Single player only: in multiplayer the list and Suggest work and Transfer is greyed.
--
-- Reading: both sides with Quartermaster's manifest.new_pass (the outpost, then the main sub, each sub.GetItems(true)),
-- then each record sorted into lines and the counts needs.lua takes, then each side's lines sorted and the rest worked
-- out, each its own unit of work, within READ_BUDGET seconds a frame for the first read and one after a transfer, and
-- READ_BUDGET_ROUTINE for the others; a read starts when the tab is shown, after a transfer, and READ_INTERVAL seconds
-- after the last one ended (or failed). A read that shows the same as the last one (the same lines, counts, labels,
-- categories, other-side counts and items left out) replaces it without a new version, so nothing is walked or written
-- again. A read that fails (a pass, or working out the lines) keeps the last list and says so once per run of
-- failures. Items the
-- read could not read, and records that raise while their line is worked out (logged once), are left out with the
-- window's partial note above the list. A copy at full condition that holds nothing is a line's clean full copy, the
-- only kind Suggest counts and picks; one that holds something (a loaded gun) is listed after them with the part-used
-- ones. After each read the cart is cut to what is there, a suggested line to its clean full copies. The recipe scan
-- that gives the keep levels (Quartermaster's materials.lua) runs in the frames that read nothing; while it has failed,
-- Suggest is greyed with the Sell tab's text.
--
-- Locate: on the Take side the window's Locate (tablet.locate) is pointed at the outpost and its finders (the outpost
-- read's, the terminal there among them); on the Send side, and once the tab is left, back at the submarine and the
-- sub read's finders, which are those the window's own count hands it.
-- Loaded by Lua/Autorun/init.lua via dofile. Client-side only.
-- luacheck: read globals Quartermaster QuartermasterOutpost GUI Vector2 Color LuaUserData ConfigService SettingBase
-- luacheck: read globals SettingList Game Submarine Character

local M = {}

M.id = "outpost_transfer"
M.name = "Transfer"
M.TRANSFER_SETTING = "OutpostTransfer"
M.KEEP_SETTING = "OutpostKeep"
M.SIDE_TAKE, M.SIDE_SEND = "take", "send"
-- Each side's items come from: the outpost (Take to sub) or the sub (Send to outpost).
M.FROM = { take = "outpost", send = "sub", }
-- Seconds of reading one frame may take (on win.clock), after one unit of work at least: the first read and one after a
-- transfer, and the others; the items one manifest.step reads between two looks at the clock; seconds from the end of
-- one read to the next.
M.READ_BUDGET = 0.003
M.READ_BUDGET_ROUTINE = 0.0015
M.PASS_CHUNK = 20
M.READ_INTERVAL = 10
-- Seconds of list building and text writing one frame may take, after one line at least.
M.RENDER_BUDGET = 0.003
-- Message colours: GUIStyle.Green-like for done, GUIStyle.Red (GUIStyle.cs:273) for a problem.
M.MESSAGE_COLOR = { 117, 211, 86, 255, }
M.WARN_COLOR = { 255, 102, 102, 255, }
-- Genetic material is in no rule; its lines need no words.
M.GENE_WORDS = { clean = "", tainted = "", combined = "", }
-- A line's columns (shares of the row): icon (the window's ROW_ICON_SIZE), name, here, other side, the picker (0.29,
-- ui.picker), reason and Locate; without Locate the reason takes its share. The other side's count ("Outpost: 102")
-- and the reason ("for you, to sell") have the room their longest usual text needs at 1920x1080, and shrink to fit
-- past it (build_entry): a text wider than its column ran under the buttons beside it.
M.COLUMNS = { name = 0.26, here = 0.06, other = 0.11, reason = 0.14, locate = 0.07, }
-- The side row and the footer: shares of the panel; the footer's text and buttons.
M.FOOTER = { text = 0.34, suggest = 0.2, clear = 0.18, transfer = 0.2, }

-- Module state (reset on install) ------------------------------------------------------------------------------------

local qm, QO, win, ui, manifest, locate, materials, needs, site, move, shared = nil, nil, nil, nil, nil, nil, nil, nil,
    nil, nil, nil
local qm_switches = {} -- Quartermaster's LocateButton and FinderTab, found once
local own_switch, keep_setting = nil, nil -- OutpostTransfer and OutpostKeep, found once (nil: missing)
local texts_cache = nil
local frame_ok = false -- this frame's state is "ok"
local frame_no = 0
local result, result_version = nil, 0 -- the last complete read
local read_job, read_at, want_read = nil, nil, true
-- Whether the last read failed (the next counts as changed), and whether the next read follows a transfer.
local read_failed_said, last_read_failed, after_transfer = false, false, false
local cart, cart_version = { take = {}, send = {}, }, 0
-- What Suggest gave each line it filled ({ for_you, to_sell } on the Take side, { reason } on the Send side); a line
-- changed by hand loses it (its copies then count as picked by hand).
local split = { take = {}, send = {}, }
local narrow_epoch = 0
local box = nil -- the open yes/no box ({ box, close })
-- What the tab pointed Locate at (nil: left to the window), and when: the read (its result table), the finder switch,
-- the window's count running.
local locate_side, locate_result, locate_finder, locate_scanning = nil, nil, nil, false

-- Helpers -----------------------------------------------------------------------------------------------------------

local function text(tag, fallback)
    return shared.text(win.try, tag, fallback)
end

-- template with each [name] filled from values.
local function fill(template, values)
    return (template:gsub("%[(%w+)%]", function(name)
        local v = values[name]
        if v == nil then return nil end
        return tostring(v)
    end))
end
M.fill = fill

local function say(message, color)
    ui.say(message, color or M.MESSAGE_COLOR)
end

-- The tab's texts (Texts/English.xml), read again each time a window opens.
local function get_texts()
    if texts_cache == nil then
        texts_cache = {
            tab = text("qmoutpost.tab", "Transfer"),
            tab_tip = text("qmoutpost.tabtip", "Move items between the outpost and the submarine."),
            missing_outpost = text("qmoutpost.missingoutpost",
                "Attach a Quartermaster Terminal at the outpost to use this tab."),
            missing_sub = text("qmoutpost.missingsub", "Attach a Quartermaster Terminal on the submarine to use this tab."),
            missing_both = text("qmoutpost.missingboth",
                "Attach a Quartermaster Terminal at the outpost and one on the submarine to use this tab."),
            unavailable = text("qmoutpost.unavailable",
                "The Transfer tab is off until the next load after an error. See the console (F3)."),
            side_take = text("qmoutpost.sidetake", "Take to sub"),
            side_send = text("qmoutpost.sidesend", "Send to outpost"),
            other_take = text("qmoutpost.othertake", "Sub: [count]"),
            other_send = text("qmoutpost.othersend", "Outpost: [count]"),
            all = text("qmoutpost.all", "All"),
            none = text("qmoutpost.none", "None"),
            cart = text("qmoutpost.cart", "Take [take], send [send]"),
            suggest = text("qmoutpost.suggest", "Suggest"),
            suggest_tip = text("qmoutpost.suggesttip",
                "Leave the outpost what it needs, send it what it lacks, and take its surplus."),
            suggest_working = text("qmoutpost.suggestworking", "Reading the game's recipes..."),
            suggest_none = text("qmoutpost.suggestnone", "Nothing to suggest."),
            -- The Sell tab's own text for a recipe scan that failed (Quartermaster's English.xml).
            suggest_failed = text("quartermaster.sellsuggestfailed", "Could not read the recipes. See the console (F3)."),
            show_all = text("qmoutpost.showall", "Show all"),
            show_all_tip = text("qmoutpost.showalltip", "Show every line again."),
            clear = text("qmoutpost.clear", "Clear"),
            transfer = text("qmoutpost.transfer", "Transfer"),
            single_player = text("qmoutpost.singleplayer", "Transfers work in single player only."),
            box_header = text("qmoutpost.boxheader", "Transfer"),
            box_text = text("qmoutpost.boxtext",
                "Take [take] items to the submarine and send [send] to the outpost?"),
            yes = text("qmoutpost.yes", "Yes"),
            no = text("qmoutpost.no", "No"),
            reading = text("qmoutpost.reading", "Reading the outpost and the submarine..."),
            read_failed = text("qmoutpost.readfailed", "Could not read the items. See the console (F3)."),
            empty = text("qmoutpost.empty", "Nothing here can be moved."),
            done = text("qmoutpost.done", "Taken: [taken], sent: [sent], no room: [noroom]."),
            gone = text("qmoutpost.gone", "Changed or gone: [gone]."),
            partial = win.get_texts().partial,
            stopped_round = text("qmoutpost.stoppedround",
                "Transfer stopped: the round ended. Taken: [taken], sent: [sent]."),
            stopped_undocked = text("qmoutpost.stoppedundocked",
                "Transfer stopped: the submarine undocked. Taken: [taken], sent: [sent]."),
            stopped_failed = text("qmoutpost.stoppedfailed",
                "Transfer stopped: an error, see the console (F3). Taken: [taken], sent: [sent]."),
            stopped_reloaded = text("qmoutpost.stoppedreloaded",
                "Transfer stopped: the mod was reloaded. Taken: [taken], sent: [sent]."),
            changed = text("qmoutpost.changed", "The cart changed, so nothing was moved."),
            reloaded = text("qmoutpost.reloaded", "The mod was reloaded, so nothing was moved."),
            running = text("qmoutpost.running", "A transfer is still under way."),
            split = text("qmoutpost.split", "[foryou] for you, [tosell] to sell"),
            reason = {
                [needs.FOR_YOU] = text("qmoutpost.reasonforyou", "for you"),
                [needs.TO_SELL] = text("qmoutpost.reasontosell", "to sell"),
                both = text("qmoutpost.reasonboth", "for you, to sell"),
                food = text("qmoutpost.reasonfood", "food"),
                fuel = text("qmoutpost.reasonfuel", "fuel"),
                ammo = text("qmoutpost.reasonammo", "ammo"),
                guns = text("qmoutpost.reasonguns", "guns"),
                workstations = text("qmoutpost.reasonworkstations", "workstations"),
            },
        }
    end
    return texts_cache
end

-- Settings ----------------------------------------------------------------------------------------------------------

-- A setting of the add-on's own package by name, of the first kind that has it; nil when none does (said once).
local function find_setting(name, kinds)
    if ConfigService == nil or QO.Package == nil then return nil end
    for _, kind in ipairs(kinds) do
        if kind then
            local ok, has, setting = pcall(function() return ConfigService.TryGetConfig(kind, QO.Package, name) end)
            if ok and has == true and setting ~= nil then return setting end
        end
    end
    QO.log("setting " .. name .. " not found; its default is used.")
    return nil
end

local function switch_value()
    return own_switch.Value
end

-- OutpostTransfer, read live: on when missing or unreadable.
local function transfer_on()
    if own_switch == nil then return true end
    local ok, value = pcall(switch_value)
    return not ok or value ~= false
end

-- OutpostKeep's scale (needs.SCALES), read live: Normal when missing, unreadable or another value.
local function keep_scale()
    if keep_setting == nil then return needs.SCALES.Normal end
    local ok, value = pcall(function() return keep_setting.Value end)
    return ok and needs.SCALES[value] or needs.SCALES.Normal
end

local function qm_switch(name)
    return win.read_switch(qm_switches, {}, name)
end

-- Reading -----------------------------------------------------------------------------------------------------------

local function new_side()
    return { all = 0, cond = 0, full = {}, }
end

-- Starts a read of both sides (none when the crew is not at its own outpost).
local function start_read()
    local here, outpost = site.where()
    if not here then return end
    read_job = {
        stage = "outpost", outpost = outpost, passes = {}, cache = move.new_cache(), types = {},
        lines = { outpost = {}, sub = {}, }, other = { outpost = {}, sub = {}, }, holds = { outpost = {}, sub = {}, },
        ri = 1, rside = "outpost", skipped = 0, sorted = {}, cats = {},
        budget = (result == nil or after_transfer) and M.READ_BUDGET or M.READ_BUDGET_ROUTINE,
    }
    after_transfer = false
    read_job.pass = manifest.new_pass(win.try, M.GENE_WORDS, { sub = outpost, })
end

-- One record of a side's pass: its type's counts for needs.lua, and its line when it is movable.
local function add_record(r, from, pass, rec)
    if rec.pid == nil then return end
    local item = manifest.item_of(pass, rec)
    if item == nil then return end
    local pid = string.lower(rec.pid)
    local t = r.types[pid]
    if t == nil then
        t = { tags = move.tags_of(item), outpost = new_side(), sub = new_side(), }
        t.rule = needs.classify(pid, t.tags)
        r.types[pid] = t
    end
    local side = t[from]
    local q = rec.variant
    local key = pid .. "|" .. tostring(q)
    if rec.condition ~= "empty" then
        side.all = side.all + 1
        if t.rule ~= nil and t.rule.row == "fuel" then
            side.cond = side.cond + (tonumber(item.ConditionPercentage) or 0) / 100
        end
        r.other[from][key] = (r.other[from][key] or 0) + 1
    end
    if not move.movable(r.cache, item) then return end
    local clean = rec.condition == nil and not move.holds_items(item) -- read before the line counts the copy: it can raise
    local line = r.lines[from][key]
    if line == nil then
        line = { key = key, pid = pid, q = q, name = rec.name, lower_name = string.lower(rec.name or ""), icon = rec.icon,
            prefab = rec.prefab, categories = rec.categories, label = rec.variant_label, has_quality = rec.has_quality,
            full = {}, partial = {}, count = 0, sort_q = type(q) == "number" and q or tostring(q), }
        r.lines[from][key] = line
    end
    line.count = line.count + 1
    if clean then
        line.full[#line.full + 1] = item
        if type(q) == "number" then side.full[q] = (side.full[q] or 0) + 1 end
    else
        line.partial[#line.partial + 1] = item
    end
    local container = item.Container
    if container ~= nil and container.ID ~= nil then
        local holds = r.holds[from]
        holds[pid] = holds[pid] or {}
        holds[pid][container.ID] = true
    end
end

-- Two lines of one name: by quality as a number, else by its text (line.sort_q, worked out once a line).
local function quality_before(a, b)
    local qa, qb = a.sort_q, b.sort_q
    if type(qa) == type(qb) then return qa < qb end
    return tostring(qa) < tostring(qb)
end

-- The crew's size: the living characters CrewManager lists.
local function crew_size()
    local n = 0
    local session = Game ~= nil and Game.GameSession or nil
    local crew = session ~= nil and session.CrewManager or nil
    if crew == nil then return 0 end
    for c in shared.iter_clr(crew.GetCharacters()) do
        if c ~= nil and c.IsDead ~= true then n = n + 1 end
    end
    return n
end

-- A read's lines for a side, by name, then quality as a number (quality_before), and its category counts. The names
-- are sorted as strings by the interpreter itself (with no comparator: the same < a comparator would use, which under
-- MoonSharp compares by culture), and each name's few lines by quality.
local function side_lines(map)
    local groups, names, n_names = {}, {}, 0
    for _, line in pairs(map) do
        local name = line.name or ""
        local group = groups[name]
        if group == nil then
            group = { n = 0, }
            groups[name] = group
            n_names = n_names + 1
            names[n_names] = name
        end
        group.n = group.n + 1
        group[group.n] = line
    end
    table.sort(names)
    local list, cats, n = {}, {}, 0
    for i = 1, n_names do
        local group = groups[names[i]]
        group.n = nil
        if group[2] ~= nil then table.sort(group, quality_before) end
        for _, line in ipairs(group) do
            n = n + 1
            list[n] = line
            for flag in pairs(line.categories or {}) do cats[flag] = (cats[flag] or 0) + 1 end
        end
    end
    return list, cats
end
M.side_lines = side_lines

-- Whether two flag sets ({ [flag] = true }, nil as none) hold the same flags.
local function same_flags(a, b)
    a, b = a or {}, b or {}
    for k, v in pairs(a) do
        if b[k] ~= v then return false end
    end
    for k in pairs(b) do
        if a[k] == nil then return false end
    end
    return true
end

-- Whether two counts by line key hold the same counts.
local function same_counts(a, b)
    for k, v in pairs(a) do
        if b[k] ~= v then return false end
    end
    for k in pairs(b) do
        if a[k] == nil then return false end
    end
    return true
end

-- Whether a side's new lines show what the last read's did: the same lines in the same order, each with the same name,
-- label, count and categories.
local function same_lines(old, new)
    if #old ~= #new then return false end
    for i, a in ipairs(new) do
        local b = old[i]
        if a.key ~= b.key or a.name ~= b.name or a.label ~= b.label or a.has_quality ~= b.has_quality
            or a.count ~= b.count or not same_flags(a.categories, b.categories) then
            return false
        end
    end
    return true
end

-- The most of a line the cart may hold: a line Suggest filled, its clean full copies; else all its copies.
local function line_max(side, key)
    local line = result.by_key[side][key]
    if line == nil then return 0 end
    if split[side][key] ~= nil then return #line.full end
    return line.count
end

-- The cart cut to what the new read has (a line gone is dropped; Suggest's split is cut with it).
local function clamp_cart()
    local changed = false
    for side, c in pairs(cart) do
        for key, qty in pairs(c) do
            local max = line_max(side, key)
            if qty > max then
                c[key] = max > 0 and max or nil
                local s = split[side][key]
                if s ~= nil and s.to_sell ~= nil then
                    if max <= 0 then
                        split[side][key] = nil
                    else
                        s.to_sell = math.min(s.to_sell, max)
                        s.for_you = max - s.to_sell
                    end
                elseif max <= 0 then
                    split[side][key] = nil
                end
                changed = true
            end
        end
    end
    if changed then cart_version = cart_version + 1 end
end

-- The read's end, each stage its own unit of work, each started at the top of a frame (step_read): the Take side's lines
-- sorted, the Send side's, whether each side shows the same as the last read (r.changed), then the rest, and the result
-- replaces the last one (r.skipped: records that raised); a new version only when it changed, or the last read failed.
local FINISH = {}

function FINISH.sort_take(r)
    r.sorted.take, r.cats.take = side_lines(r.lines.outpost)
    r.stage = "sort_send"
end

function FINISH.sort_send(r)
    r.sorted.send, r.cats.send = side_lines(r.lines.sub)
    r.stage = "compare_take"
end

function FINISH.compare_take(r)
    local skipped = r.passes.outpost.skipped + r.passes.sub.skipped + r.skipped
    r.changed = last_read_failed or result == nil or result.skipped ~= skipped
        or not same_lines(result.lines.take, r.sorted.take) or not same_counts(result.other.take, r.other.sub)
    r.stage = "compare_send"
end

function FINISH.compare_send(r)
    r.changed = r.changed or not same_lines(result.lines.send, r.sorted.send)
        or not same_counts(result.other.send, r.other.outpost)
    r.stage = "finish"
end

function FINISH.finish(r)
    local found = site.found()
    local stations = {}
    for id in pairs(found.stations) do stations[id] = true end
    result = {
        lines = { take = r.sorted.take, send = r.sorted.send, },
        by_key = { take = r.lines.outpost, send = r.lines.sub, },
        cats = { take = r.cats.take, send = r.cats.send, },
        -- How many the other side has, by line key.
        other = { take = r.other.sub, send = r.other.outpost, },
        types = r.types,
        holds = r.holds,
        population = site.population(r.outpost),
        reactors = found.reactors,
        stations = stations,
        crew = crew_size(),
        outpost = r.outpost,
        finders = { take = r.passes.outpost.finders, send = r.passes.sub.finders, },
        skipped = r.passes.outpost.skipped + r.passes.sub.skipped + r.skipped,
    }
    if r.changed then result_version = result_version + 1 end
    clamp_cart()
    read_failed_said, last_read_failed = false, false
    r.stage = "done"
end

-- A read that failed: the last list kept, said once per run of failures, tried again READ_INTERVAL from now (M.read).
local function read_failed(now)
    read_job, read_at, want_read = nil, now, false
    last_read_failed = true
    if not read_failed_said then
        read_failed_said = true
        say(get_texts().read_failed, M.WARN_COLOR)
    end
    result_version = result_version + 1
end

-- One frame of the read. Returns whether it did any work.
local function step_read(now)
    local r = read_job
    local deadline = win.clock() + r.budget
    local units = 0
    while read_job == r do
        if units > 0 and win.clock() >= deadline then return true end
        units = units + 1
        if r.stage == "outpost" or r.stage == "sub" then
            if manifest.step(r.pass, M.PASS_CHUNK) then
                if not r.pass.complete then
                    read_failed(now)
                    return true
                end
                r.passes[r.stage] = r.pass
                if r.stage == "outpost" then
                    local main = Submarine ~= nil and Submarine.MainSub or nil
                    r.stage = "sub"
                    r.pass = manifest.new_pass(win.try, M.GENE_WORDS, { sub = main, })
                else
                    r.stage = "records"
                end
            end
        elseif r.stage == "records" then
            local pass = r.passes[r.rside]
            local rec = pass.records[r.ri]
            if r.ri > pass.record_count then
                if r.rside == "outpost" then
                    r.rside, r.ri = "sub", 1
                else
                    r.stage = "sort_take"
                end
            else
                r.ri = r.ri + 1
                local ok, err = pcall(add_record, r, r.rside, pass, rec)
                if not ok then
                    win.log_error_once("Outpost.record", err)
                    r.skipped = r.skipped + 1
                end
            end
        else
            -- An end stage is a few ms on a big station: it starts a frame, not after the budget's other work.
            if units > 1 then return true end
            local last = result
            local ok, err = pcall(FINISH[r.stage], r)
            if not ok then
                result = last
                win.log_error_once("Outpost.read", err)
                read_failed(now)
            elseif r.stage == "done" then
                read_job, read_at, want_read = nil, now, false
            end
        end
    end
    return true
end

-- The cart -----------------------------------------------------------------------------------------------------------

local function cart_total(side)
    local n = 0
    for _, qty in pairs(cart[side]) do n = n + qty end
    return n
end

-- A line's quantity set by hand (clamped to the line); Suggest's split for it is dropped.
local function set_qty(side, key, qty)
    local line = result ~= nil and result.by_key[side][key] or nil
    local max = line ~= nil and line.count or 0
    qty = math.max(0, math.min(max, qty))
    local new = qty > 0 and qty or nil
    if cart[side][key] == new and split[side][key] == nil then return end
    cart[side][key] = new
    split[side][key] = nil
    cart_version = cart_version + 1
end

-- The copies the crew carries that are not empty, of the types with a desired amount ({ [pid] = n }): a read of the sub
-- leaves carried items out (manifest.new_pass's source), and a number counts them, as on the Manifest: the crew's
-- wherever they are, and what is on the bodies of the sub's team aboard (manifest.lua's next_list). Read at the click,
-- and only when a number is set. An item that cannot be read is left out (logged once); a list that cannot raises.
local function carried_copies()
    local numbers = materials.desired_amounts ~= nil and materials.desired_amounts() or {}
    local carried, seen = {}, {}
    if next(numbers) == nil then return carried end
    -- on_sub (optional): only the items on this sub, or one docked to it.
    local function count(character, on_sub)
        if character == nil or character.Inventory == nil then return end
        for item in shared.iter_clr(character.Inventory.FindAllItems(nil, true)) do
            win.try("Outpost.carried item", function()
                if item == nil or seen[item.ID] then return end
                seen[item.ID] = true
                local info, id = manifest.check_item(item)
                if info == nil then return end
                local pid = string.lower(id)
                if numbers[pid] == nil or manifest.condition_state(item.ConditionPercentage) == "empty"
                    or (on_sub ~= nil and on_sub.IsEntityFoundOnThisSub(item, true) ~= true) then
                    return
                end
                carried[pid] = (carried[pid] or 0) + 1
            end)
        end
    end
    local session = Game ~= nil and Game.GameSession or nil
    local crew = session ~= nil and session.CrewManager or nil
    if crew ~= nil then
        for c in shared.iter_clr(crew.GetCharacters()) do count(c, nil) end
    end
    local main = Submarine ~= nil and Submarine.MainSub or nil
    if main ~= nil then
        local team = tostring(main.TeamID) -- by name: enum userdata need not compare equal with ==
        for c in shared.iter_clr(Character.CharacterList) do
            if c ~= nil and c.IsDead == true and tostring(c.TeamID) == team then count(c, main) end
        end
    end
    return carried
end

-- Suggest: needs.lua's suggestion for both sides fills the cart (replacing it) and narrows sv's list to it. Returns
-- whether anything was suggested, or nil when what the crew carries could not be read: a number then cannot be told
-- from a shortage, so the cart is left as it was.
local function suggest_fill()
    if result == nil then return false end
    local counts = materials.state() == "done" and materials.counts() or nil
    local scale_name = materials.scale()
    -- Quartermaster 0.4.0+ exposes materials.target (desired amounts + keep levels); 0.3.0 has only keep_level.
    local has_target = type(materials.target) == "function"
    local carried = nil
    if has_target then
        carried = win.try("Outpost.carried", carried_copies)
        if carried == nil then return nil end
    end
    local out = needs.suggest({
        population = result.population, reactors = result.reactors, stations = result.stations, scale = keep_scale(),
        crew = result.crew, types = result.types,
        carried = carried,
        keep = function(pid)
            local n = counts ~= nil and counts[pid] or nil
            local mat = n ~= nil and materials.keep_level(n, scale_name) or nil
            if has_target then
                local target, custom = materials.target(pid, scale_name)
                return target, custom, mat ~= nil
            end
            return mat, false, mat ~= nil
        end,
    })
    cart, split = { take = {}, send = {}, }, { take = {}, send = {}, }
    local any = false
    for pid, qs in pairs(out.take) do
        for q, s in pairs(qs) do
            local key = pid .. "|" .. tostring(q)
            local line = result.by_key.take[key]
            local n = line ~= nil and math.min((s.for_you or 0) + (s.to_sell or 0), #line.full) or 0
            if n > 0 then
                local to_sell = math.min(s.to_sell or 0, n)
                cart.take[key] = n
                split.take[key] = { for_you = n - to_sell, to_sell = to_sell, }
                any = true
            end
        end
    end
    for pid, qs in pairs(out.send) do
        for q, s in pairs(qs) do
            local key = pid .. "|" .. tostring(q)
            local line = result.by_key.send[key]
            local n = line ~= nil and math.min(s.n, #line.full) or 0
            if n > 0 then
                cart.send[key] = n
                split.send[key] = { reason = s.reason, }
                any = true
            end
        end
    end
    cart_version = cart_version + 1
    return any
end

local function click_suggest(view, sv)
    if sv.narrow ~= nil then
        sv.narrow = nil
        sv.list.BarScroll = 0
        return
    end
    local filled = suggest_fill()
    if not filled then
        if filled == nil then
            say(get_texts().read_failed, M.WARN_COLOR)
        else
            say(get_texts().suggest_none)
        end
        return
    end
    local keys = { take = {}, send = {}, }
    for side, c in pairs(cart) do
        for key in pairs(c) do keys[side][key] = true end
    end
    sv.narrow = { keys = keys, epoch = narrow_epoch, }
    view.search.Text = ""
    view.query, view.category = "", nil
    sv.list.BarScroll = 0
end

-- The transfer's plan from the cart: each line's clean full copies first, then the rest; a line Suggest filled takes
-- only its clean full copies (each entry clean, checked again before it moves), its "to sell" copies marked.
local function build_plan()
    local items = {}
    for _, side in ipairs({ M.SIDE_TAKE, M.SIDE_SEND, }) do
        local keys = {}
        for key in pairs(cart[side]) do keys[#keys + 1] = key end
        table.sort(keys)
        for _, key in ipairs(keys) do
            local qty = cart[side][key]
            local line = result.by_key[side][key]
            if line ~= nil then
                local s = split[side][key]
                local marks = side == M.SIDE_TAKE and s ~= nil and s.to_sell or 0
                local copies = {}
                for _, it in ipairs(line.full) do copies[#copies + 1] = it end
                if s == nil then
                    for _, it in ipairs(line.partial) do copies[#copies + 1] = it end
                end
                for i = 1, math.min(qty, #copies) do
                    items[#items + 1] = { item = copies[i], pid = line.pid, q = type(line.q) == "number" and line.q or nil,
                        from = M.FROM[side], mark = i <= marks, clean = s ~= nil, }
                end
            end
        end
    end
    return { outpost = result.outpost, items = items, holds = result.holds, }
end

local function start_transfer()
    if result == nil then return end
    if move.running() then
        say(get_texts().running, M.WARN_COLOR)
        return
    end
    local job = move.begin(build_plan())
    if job == nil then return end
    read_job = nil -- a read in progress would show what was there before
    cart, split = { take = {}, send = {}, }, { take = {}, send = {}, }
    cart_version = cart_version + 1
    narrow_epoch = narrow_epoch + 1
end

local function close_box_now()
    if box ~= nil then box.close() end
end

local function confirm()
    if box ~= nil and ui.box_open(box.box) then return end
    if box ~= nil then pcall(function() box.box.Close() end) end
    box = nil
    if Game ~= nil and Game.IsMultiplayer == true then return end
    local take, send = cart_total(M.SIDE_TAKE), cart_total(M.SIDE_SEND)
    if take + send <= 0 then return end
    local texts = get_texts()
    local at_version = cart_version
    local b = GUI.MessageBox(shared.make_rich_string(texts.box_header, false),
        shared.make_rich_string(fill(texts.box_text, { take = take, send = send, }), false),
        { shared.make_raw_lstring(texts.yes), shared.make_raw_lstring(texts.no), })
    local pending = { box = b, }
    box = pending
    local function close()
        if box == pending then box = nil end
        pcall(function() b.Close() end)
    end
    pending.close = close
    ui.box_button(b, 1).OnClicked = function()
        close()
        if Quartermaster ~= qm or QuartermasterOutpost ~= QO or qm.tablet ~= win then
            say(texts.reloaded, M.WARN_COLOR)
            return true
        end
        win.try("Transfer.Yes", function()
            if cart_version ~= at_version then
                say(texts.changed, M.WARN_COLOR)
            else
                start_transfer()
            end
        end)
        return true
    end
    ui.box_button(b, 2).OnClicked = function()
        close()
        return true
    end
end

-- A finished transfer's message, naming the items found changed or gone at their re-check when there are any.
local function report(job)
    local texts = get_texts()
    local values = { taken = job.taken, sent = job.sent, noroom = job.no_room, }
    local gone = (job.gone or 0) > 0 and (" " .. fill(texts.gone, { gone = job.gone, })) or ""
    if job.stopped ~= nil then
        say(fill(texts["stopped_" .. job.stopped] or texts.stopped_round, values) .. gone, M.WARN_COLOR)
    else
        say(fill(texts.done, values) .. gone)
    end
end

-- Locate --------------------------------------------------------------------------------------------------------------

local function finders_for(list, finder_on)
    local out = {}
    for _, dev in ipairs(list or {}) do
        if finder_on or not dev.tablet then out[#out + 1] = dev end
    end
    return out
end

-- Points Locate at the shown side's place and finders (only when that changed, or the window's own count has just
-- handed it the sub's finders again).
local function sync_locate(side)
    if result == nil then return end
    local finder_on = qm_switch(win.FINDER_SETTING)
    local scanning = win.is_scanning() == true
    local rehand = locate_scanning and not scanning
    locate_scanning = scanning
    if locate_side == side and locate_result == result and locate_finder == finder_on and not rehand then return end
    if side == M.SIDE_TAKE or locate_side ~= nil then
        locate.set_place(side == M.SIDE_TAKE and result.outpost or nil)
        locate.set_devices(finders_for(result.finders[side], finder_on))
        locate_side = side
    end
    locate_result, locate_finder = result, finder_on
end

-- Locate back at the submarine and the sub's finders, which drops a search on the outpost.
local function restore_locate()
    if locate_side == nil then return end
    locate_side, locate_result = nil, nil
    win.try("Transfer.locate", function()
        locate.set_place(nil)
        if result ~= nil then locate.set_devices(finders_for(result.finders.send, qm_switch(win.FINDER_SETTING))) end
    end)
end

-- Whether a window shows a tab (one put away or closed is back on the Manifest).
local function a_window_shows(tab)
    for _, view in pairs(win.get_views()) do
        if view.tab == tab then return true end
    end
    local hotkey_view = win.get_hotkey_view()
    return hotkey_view ~= nil and hotkey_view.tab == tab
end

-- Every frame: once no window shows the tab, Locate goes back to the submarine, but not while an outpost item is located
-- and its search may be what the player is looking at: in a window on the Item Finder tab (where a Locate click leads),
-- or with no window open (an outpost status monitor). The next window opened, or one back on the Manifest, ends it, as
-- the window's own place switch does.
local function release_locate(any_open)
    if locate_side == nil or a_window_shows(M.id) then return end
    if locate_side == M.SIDE_TAKE and locate.located_pid() ~= nil then
        if not any_open or a_window_shows(win.TAB_FINDER) then
            -- The window's own count may hand Locate the sub's finders meanwhile: pointed again when the tab is back.
            locate_result = nil
            return
        end
    end
    restore_locate()
end

-- The panel -----------------------------------------------------------------------------------------------------------

local function build_panel(view)
    local texts = get_texts()
    local panel = GUI.LayoutGroup(GUI.RectTransform(Vector2(1.0 - win.CATEGORY_COLUMN_WIDTH, 1.0), view.body.RectTransform),
        false)
    panel.UserData = "qm_xfer_panel"
    panel.RelativeSpacing = 0.01
    panel.Stretch = true
    panel.Visible = false
    panel.IgnoreLayoutGroups = true
    local sv = nil
    local sides = ui.footer(panel.RectTransform, "qm_xfer_sides")
    local take = ui.footer_button(sides, 0.5, texts.side_take, "qm_xfer_side:take", "Transfer.side", function()
        sv.side = M.SIDE_TAKE
    end, win.try)
    local send = ui.footer_button(sides, 0.5, texts.side_send, "qm_xfer_side:send", "Transfer.side", function()
        sv.side = M.SIDE_SEND
    end, win.try)
    local list = GUI.ListBox(GUI.RectTransform(Vector2(1.0, 0.82), panel.RectTransform))
    list.UserData = "qm_xfer_list"
    ui.keep_bar_space(list)
    local footer = ui.footer(panel.RectTransform, "qm_xfer_footer")
    local cart_block = ui.footer_text(footer, M.FOOTER.text, "qm_xfer_cart")
    local suggest = ui.footer_button(footer, M.FOOTER.suggest, texts.suggest, "qm_xfer_suggest", "Transfer.Suggest",
        function() click_suggest(view, sv) end, win.try)
    win.try("Transfer.Suggest label", function()
        suggest.ForceUpperCase = LuaUserData.CreateEnumTable("Barotrauma.ForceUpperCase").No
    end)
    local clear = ui.footer_button(footer, M.FOOTER.clear, texts.clear, "qm_xfer_clear", "Transfer.Clear", function()
        cart, split = { take = {}, send = {}, }, { take = {}, send = {}, }
        cart_version = cart_version + 1
        narrow_epoch = narrow_epoch + 1
    end, win.try)
    local transfer = ui.footer_button(footer, M.FOOTER.transfer, texts.transfer, "qm_xfer_confirm", "Transfer.Confirm",
        confirm, win.try)
    footer.Recalculate()
    sides.Recalculate()
    panel.Recalculate()
    sv = { panel = panel, list = list, footer = footer, cart_block = cart_block, suggest = suggest, clear = clear,
        transfer = transfer, side_buttons = { take = take, send = send, }, side = M.SIDE_TAKE, entries = {},
        placeholders = {}, layout = nil, width = nil, walk = nil, narrow = nil, touched = {}, pass = nil, gen = 0, }
    return sv
end

-- A line's quality, as the Sell tab names it (the window's quality names).
local function line_label(line)
    if line.label ~= nil then return line.label end
    local q = line.q
    if type(q) ~= "number" then return tostring(q) end
    if not line.has_quality and q == 0 then return nil end
    local names = win.quality_names()
    return names[q] or (q > 3 and names[3]) or ("Q" .. tostring(q))
end

local function line_name(line)
    local label = line_label(line)
    if label == nil or label == "" then return line.name or line.pid end
    return (line.name or line.pid) .. " (" .. label .. ")"
end

-- The reason Suggest gave a line, and its tooltip ("" when none).
local function line_reason(side, key, texts)
    local s = split[side][key]
    if s == nil then return "", "" end
    if s.reason ~= nil then return texts.reason[s.reason] or s.reason, "" end
    local tip = fill(texts.split, { foryou = s.for_you, tosell = s.to_sell, })
    if s.for_you > 0 and s.to_sell > 0 then return texts.reason.both, tip end
    if s.to_sell > 0 then return texts.reason[needs.TO_SELL], tip end
    return texts.reason[needs.FOR_YOU], tip
end

local function build_entry(view, sv, side, line, width, texts, locate_on)
    local key = line.key
    local layout = ui.row(sv.list, width, ui.row_height(), "qm_xfer_row:" .. key)
    local entry = { layout = layout, key = key, side = side, pid = line.pid, prefab = line.prefab, }
    if not ui.icon(layout, line.icon, win.ROW_ICON_SIZE, "qm_xfer_icon") then
        ui.block(layout, win.ROW_ICON_SIZE[1], "qm_xfer_noicon")
    end
    local cols = M.COLUMNS
    entry.name_block = ui.block(layout, cols.name, "qm_xfer_name")
    entry.here = ui.block(layout, cols.here, "qm_xfer_here", GUI.Alignment.Center)
    entry.other = ui.block(layout, cols.other, "qm_xfer_other", GUI.Alignment.Center)
    entry.other.AutoScaleHorizontal = true
    -- A click: the line's texts are written first at the next frame (render).
    local function on_qty(fn)
        return function()
            local now = cart[side][key] or 0
            set_qty(side, key, fn(now))
            sv.touched[#sv.touched + 1] = entry
        end
    end
    entry.picker = ui.picker(layout, "qm_xfer_", texts.all, texts.none, {
        less = on_qty(function(n) return n - 1 end),
        more = on_qty(function(n) return n + 1 end),
        all = on_qty(function() return math.huge end),
        none = on_qty(function() return 0 end),
    }, win.try)
    entry.reason = ui.block(layout, locate_on and cols.reason or cols.reason + cols.locate, "qm_xfer_reason")
    entry.reason.AutoScaleHorizontal = true
    if locate_on then
        local button = GUI.Button(GUI.RectTransform(Vector2(cols.locate, 0.9), layout.RectTransform),
            shared.make_raw_lstring(""), GUI.Alignment.Center, "StatusMonitorButton.ItemFinder")
        button.UserData = "qm_locate"
        button.OnClicked = function()
            win.try("Transfer.locate", function()
                local first = view.finder_state == "ok" and view.finder ~= nil and view.finder.dev or nil
                if locate.click(entry.pid, entry.prefab, first) == true then
                    local tab = view.tab_buttons ~= nil and view.tab_buttons[win.TAB_FINDER] or nil
                    if tab ~= nil then tab.OnClicked(tab, nil) end
                end
            end)
            return true
        end
        entry.locate = button
    end
    layout.Recalculate()
    entry.name_fit = ui.fit_of(entry.name_block)
    return entry
end

-- Writes a line's texts and buttons where they changed.
local function update_entry(entry, line, side, texts)
    local qty = cart[side][entry.key] or 0
    ui.set_fit(entry, "name_text", entry.name_block, entry.name_fit, line_name(line))
    ui.set_text(entry, "here_text", entry.here, tostring(line.count))
    local other = result.other[side][entry.key] or 0
    ui.set_text(entry, "other_text", entry.other, fill(side == M.SIDE_TAKE and texts.other_take or texts.other_send,
        { count = other, }))
    ui.set_text(entry, "qty_text", entry.picker.qty, tostring(qty))
    ui.set_enabled(entry, "less_on", entry.picker.less, qty > 0)
    ui.set_enabled(entry, "none_on", entry.picker.none, qty > 0)
    ui.set_enabled(entry, "more_on", entry.picker.more, qty < line.count)
    ui.set_enabled(entry, "all_on", entry.picker.all, qty < line.count)
    local reason, tip = line_reason(side, entry.key, texts)
    ui.set_text(entry, "reason_text", entry.reason, reason)
    if entry.reason_tip ~= tip then
        entry.reason_tip = tip
        entry.reason.ToolTip = shared.make_rich_string(tip, false)
        entry.reason.CanBeFocused = tip ~= ""
    end
    if entry.locate ~= nil then
        local state = locate.row_state(entry.pid, false)
        if entry.locate_state ~= state then
            local tips = win.get_texts().locate or {}
            locate.apply(entry.locate, state, tips[state] or "")
            entry.locate_state = state
        end
    end
end

-- The shown lines' texts, a few a frame: the pass over sv.shown that writes each line not yet written since what the
-- texts show last changed (sv.gen), from where it is, until it has been once round them all (pass.left), checking the
-- clock (deadline) after each line written, so a frame writes one at least.
local function step_pass(sv, texts, deadline)
    local pass, shown = sv.pass, sv.shown
    local n = sv.shown_n or 0
    if n == 0 then
        sv.pass = nil
        return
    end
    local wrote = false
    while pass.left > 0 do
        local entry = sv.entries[shown[pass.i]]
        if entry ~= nil and entry.gen ~= sv.gen then
            if wrote and win.clock() >= deadline then return end
            local line = result.by_key[entry.side][entry.key]
            if line ~= nil then
                update_entry(entry, line, entry.side, texts)
                wrote = true
            end
            entry.gen = sv.gen
        end
        pass.i = pass.i % n + 1
        pass.left = pass.left - 1
    end
    sv.pass = nil
end

-- The seconds this frame's list layout took (apply_layout, append_layout): the timing line's "transfer layout".
local layout_seconds = 0

-- The list's layout calls, timed (layout_seconds).
local function append_now(sv, walk)
    local started = win.clock()
    ui.append_layout(sv, walk)
    layout_seconds = layout_seconds + win.clock() - started
end

local function apply_now(sv, placed, layout)
    local started = win.clock()
    ui.apply_layout(sv, placed, layout)
    layout_seconds = layout_seconds + win.clock() - started
end

-- A walk shown as its lines come: the lines placed since the last frame added (the first time, the list cleared:
-- another side's lines or the reading text go at once), and the lines shown so far are the text pass's (sv.shown): a
-- pass in progress goes round the lines added too, and one starts when a line placed was not written since what the
-- texts show changed.
local function append_lines(sv, walk)
    if walk.applied ~= nil and walk.n <= walk.applied then return end
    local before = walk.applied or 0
    if walk.applied == nil then
        sv.layout_full, sv.layout_side, sv.pass = false, walk.side, nil
    end
    append_now(sv, walk)
    sv.shown, sv.shown_n = walk.keys, walk.applied
    if sv.pass ~= nil then sv.pass.left = sv.pass.left + walk.applied - before end
    if walk.stale then
        walk.stale = false
        if sv.pass ~= nil then
            sv.pass.left = sv.shown_n
        else
            sv.pass = { i = 1, left = sv.shown_n, }
        end
    end
end

-- One frame of the panel: the side buttons, the footer, the lines clicked since the last frame, the list walked again
-- when what it shows changed (building at most ROWS_PER_FRAME rows a frame within RENDER_BUDGET, each with its texts),
-- and the shown lines' texts where the cart, the read or Locate changed (step_pass, within what is left of the budget).
-- While the list shows no lines, or another side's, the walk's lines show as they come (append_lines, as the Buy tab
-- does); a walk of the side already shown keeps what is shown until it ends, then lays the list out once.
local function render(view, sv)
    local texts = get_texts()
    local deadline = win.clock() + M.RENDER_BUDGET
    local locate_on = qm_switch(win.LOCATE_SETTING)
    local width = sv.list.Content.Rect.Width
    if width <= 0 then width = math.floor(view.frame.Rect.Width * 0.8) end
    if sv.width ~= width or sv.locate_on ~= locate_on then
        sv.width, sv.locate_on = width, locate_on
        sv.entries, sv.placeholders, sv.note = {}, {}, nil
        sv.layout, sv.walk, sv.shown_result, sv.layout_full = nil, nil, nil, false
        sv.touched, sv.pass = {}, nil
    end
    -- Suggest's narrowed view ends with narrow_epoch (Clear, a transfer) or a frame this panel was not shown.
    if sv.narrow ~= nil and (sv.narrow.epoch ~= narrow_epoch or sv.shown_frame ~= frame_no - 1) then sv.narrow = nil end
    sv.shown_frame = frame_no
    local side = sv.side
    if locate_on then sync_locate(side) end
    for s, button in pairs(sv.side_buttons) do
        if button.Selected ~= (s == side) then button.Selected = s == side end
    end
    -- Footer.
    local multiplayer = Game ~= nil and Game.IsMultiplayer == true
    if sv.footer_cart ~= cart_version then
        sv.footer_cart = cart_version
        sv.take_n, sv.send_n = cart_total(M.SIDE_TAKE), cart_total(M.SIDE_SEND)
        ui.set_text(sv, "cart_text", sv.cart_block, fill(texts.cart, { take = sv.take_n, send = sv.send_n, }))
    end
    local take, send = sv.take_n, sv.send_n
    ui.set_enabled(sv, "clear_on", sv.clear, take + send > 0)
    ui.set_enabled(sv, "transfer_on", sv.transfer, not multiplayer and take + send > 0 and not move.running())
    local transfer_tip = multiplayer and texts.single_player or ""
    if sv.transfer_tip ~= transfer_tip then
        sv.transfer_tip = transfer_tip
        sv.transfer.ToolTip = shared.make_rich_string(transfer_tip, false)
    end
    local mstate = materials.state()
    local suggest_shown = sv.narrow ~= nil and "narrow" or mstate == "failed" and "failed"
        or (result == nil or mstate == "idle" or mstate == "working") and "working" or "on"
    if sv.suggest_shown ~= suggest_shown then
        sv.suggest.Text = shared.make_raw_lstring(suggest_shown == "narrow" and texts.show_all or texts.suggest)
        sv.suggest.Enabled = suggest_shown == "on" or suggest_shown == "narrow"
        sv.suggest.ToolTip = shared.make_rich_string(suggest_shown == "narrow" and texts.show_all_tip
            or suggest_shown == "failed" and texts.suggest_failed
            or suggest_shown == "working" and texts.suggest_working or texts.suggest_tip, false)
        sv.suggest_shown = suggest_shown
    end
    -- What the lines' texts show changed (the cart, the read, Locate): each shown line is written again, by the pass
    -- going on from where it is once round them all.
    local locate_now = locate.version()
    if sv.gen_cart ~= cart_version or sv.gen_result ~= result_version or sv.gen_locate ~= locate_now then
        sv.gen_cart, sv.gen_result, sv.gen_locate = cart_version, result_version, locate_now
        sv.gen = sv.gen + 1
        if sv.pass ~= nil then
            sv.pass.left = sv.shown_n or 0
        else
            sv.pass = { i = 1, left = sv.shown_n or 0, }
        end
    end
    -- The lines clicked since the last frame, first.
    if sv.touched[1] ~= nil then
        local touched = sv.touched
        sv.touched = {}
        for _, entry in ipairs(touched) do
            local line = result ~= nil and result.by_key[entry.side][entry.key] or nil
            if line ~= nil and entry.gen ~= sv.gen then
                update_entry(entry, line, entry.side, texts)
                entry.gen = sv.gen
            end
        end
    end
    -- The list.
    local query = view.query or ""
    if sv.shown_result ~= result_version or sv.shown_side ~= side or sv.shown_query ~= query
        or sv.shown_category ~= view.category or sv.shown_narrow ~= sv.narrow then
        sv.shown_result, sv.shown_side, sv.shown_query = result_version, side, query
        sv.shown_category, sv.shown_narrow = view.category, sv.narrow
        local walk = { next = 1, built = 0, n = 0, lines = 0, placed = {}, keys = {}, q = manifest.query_key(query),
            cat = view.category, narrow = sv.narrow ~= nil and sv.narrow.keys[side] or nil, side = side,
            append = not sv.layout_full or sv.layout_side ~= side, }
        if walk.q ~= "" then walk.narrow = nil end
        -- Items that could not be read: the window's note above the lines, and never "nothing here can be moved". Made
        -- now for lines shown as they come, else at the walk's end (the list on screen must not get it early).
        walk.skipped = result ~= nil and result.skipped or 0
        if walk.skipped > 0 and walk.append then
            walk.placed[1], walk.keys[1], walk.n = ui.note(sv, ui.fill(texts.partial, walk.skipped), width),
                "\3qm_partial", 1
        end
        sv.walk = walk
        win.update_category_buttons(view)
    end
    local walk = sv.walk
    local walked = false
    if walk ~= nil then
        walk.built = 0
        local lines = result ~= nil and result.lines[side] or {}
        local count = #lines
        while walk.next <= count do
            local line = lines[walk.next]
            if (walk.narrow == nil or walk.narrow[line.key]) and manifest.matches_key(line, walk.q)
                and manifest.matches_category(line, walk.cat) then
                local ekey = side .. "\1" .. line.key
                local entry = sv.entries[ekey]
                if entry == nil then
                    if not ui.may_build(walk, deadline, win.clock, win.ROWS_PER_FRAME) then break end
                    entry = build_entry(view, sv, side, line, width, texts, locate_on)
                    sv.entries[ekey] = entry
                    walk.built = walk.built + 1
                    update_entry(entry, line, side, texts)
                    entry.gen = sv.gen
                elseif entry.gen ~= sv.gen then
                    walk.stale = true
                end
                walk.lines = walk.lines + 1
                walk.n = walk.n + 1
                walk.placed[walk.n] = entry.layout
                walk.keys[walk.n] = ekey
            end
            walk.next = walk.next + 1
        end
        walked = walk.next > count
        if walk.append and not walked then append_lines(sv, walk) end
    end
    if walked then
        local placed, keys = walk.placed, walk.keys
        if walk.skipped > 0 and not walk.append then
            table.insert(placed, 1, ui.note(sv, ui.fill(texts.partial, walk.skipped), width))
            table.insert(keys, 1, "\3qm_partial")
            walk.n = walk.n + 1
        end
        if walk.n == 0 then
            local tag, message = "qm_xfer_empty", texts.empty
            if result == nil then
                tag, message = "qm_xfer_reading", texts.reading
                if read_failed_said and read_job == nil then tag, message = "qm_xfer_failed", texts.read_failed end
            end
            placed[1] = ui.placeholder(sv, tag, message, width)
            keys[1] = "\2" .. tag
        end
        local layout = table.concat(keys, "\n")
        if walk.append and walk.n > 0 then
            -- Shown as they came: the last lines added make the list what apply_layout would, which it then leaves.
            append_now(sv, walk)
            sv.layout = layout
        end
        apply_now(sv, placed, layout)
        sv.layout_full, sv.layout_side = walk.lines > 0, side
        sv.walk = nil
        sv.shown, sv.shown_n = keys, #keys
        -- The lines placed but not written since the last change (kept from before), once round.
        sv.pass = { i = 1, left = sv.shown_n, }
    end
    if sv.pass ~= nil and result ~= nil then step_pass(sv, texts, deadline) end
    return sv.walk ~= nil or sv.pass ~= nil
end

-- The tab (tablet.lua's tab contract) -----------------------------------------------------------------------------------

function M.label()
    return get_texts().tab
end

function M.unavailable()
    return get_texts().unavailable
end

-- Hidden with OutpostTransfer off or away from the own outpost; greyed, naming where a terminal is missing, until one
-- is attached at the outpost and one on the submarine.
function M.state(now)
    frame_no = frame_no + 1
    frame_ok = false
    if not transfer_on() then return "hidden", "" end
    local w = site.frame(now, "tab")
    if not w.here then return "hidden", "" end
    local texts = get_texts()
    local f = w.found
    if f.outpost and f.sub then
        frame_ok = true
        return "ok", texts.tab_tip
    end
    if not f.outpost and not f.sub then return "greyed", texts.missing_both end
    return "greyed", f.outpost and texts.missing_sub or texts.missing_outpost
end

-- Shown: reads (when due: the tab shown, a window opened or a transfer ended, the first read, or READ_INTERVAL after the
-- last read ended or failed) within its budget, else steps the recipe scan. Not shown: the read in progress is dropped.
-- The time it took is the timing line's "transfer read" (site.timed); a frame of the panel's, its "transfer list", and
-- the list's layout in it, its "transfer layout".
function M.read(now, shown)
    if not shown then
        read_job = nil
        want_read = true
        return
    end
    local started = win.clock()
    if read_job == nil and not move.running()
        and (want_read or read_at == nil or now - read_at >= M.READ_INTERVAL) then
        start_read()
    end
    if read_job ~= nil then
        step_read(now)
    else
        materials.step("Outpost.suggest")
    end
    site.timed("transfer read", win.clock() - started)
end

function M.build(view)
    return build_panel(view)
end

function M.render(view, sv)
    local started = win.clock()
    layout_seconds = 0
    local drawing = render(view, sv)
    local layout = layout_seconds
    site.timed("transfer list", win.clock() - started - layout)
    if layout > 0 then site.timed("transfer layout", layout) end
    return drawing
end

-- The category buttons: the shown side's lines with the category (only those Suggest narrowed to, while it lasts).
function M.count(flag, view)
    if result == nil then return 0 end
    local sv = view ~= nil and view[M.id] or nil
    local side = sv ~= nil and sv.side or M.SIDE_TAKE
    local narrow = sv ~= nil and sv.narrow ~= nil and sv.narrow.keys[side] or nil
    if narrow == nil then return result.cats[side][flag] or 0 end
    local n = 0
    for key in pairs(narrow) do
        local line = result.by_key[side][key]
        if line ~= nil and line.categories[flag] then n = n + 1 end
    end
    return n
end

-- Every frame: a transfer in progress takes its frame (and says how it ended); an open yes/no box closes as No once
-- the tab is no longer usable; with no window open a read in progress is dropped (and the timing line said, once:
-- site.windows_closed); Locate goes back once the tab is left.
function M.tick(any_open)
    local done = move.tick(function() return site.where() end)
    if done ~= nil then
        report(done)
        want_read, after_transfer = true, true
    end
    if box ~= nil and (not frame_ok or win.is_tab_broken(M.id)) then close_box_now() end
    if not any_open then
        read_job = nil
        site.windows_closed()
    end
    release_locate(any_open)
end

function M.on_open()
    texts_cache = nil
    want_read = true
    restore_locate()
    site.window_opened()
end

-- Round end: a transfer in progress stops (said), and the round's read and cart are forgotten.
function M.round_end()
    local stopped = move.stop("round")
    if stopped ~= nil then report(stopped) end
    close_box_now()
    result, read_job, read_at, want_read = nil, nil, nil, true
    result_version = result_version + 1
    cart, split = { take = {}, send = {}, }, { take = {}, send = {}, }
    cart_version = cart_version + 1
    narrow_epoch = narrow_epoch + 1
    locate_side, locate_result = nil, nil
    site.round_end()
end

function M.close_box()
    if box ~= nil and ui.box_open(box.box) then
        box.close()
        return true
    end
    return false
end

-- The tab's state for tests and the console: { result, cart, split, reading, version, read_budget (the read in
-- progress's) }.
function M.get_state()
    return { result = result, cart = cart, split = split, reading = read_job ~= nil, version = result_version,
        read_budget = read_job ~= nil and read_job.budget or nil, }
end

-- qm: the Quartermaster table; addon: QuartermasterOutpost (its needs, site and move loaded). Resets the tab and finds
-- its settings. The caller adds it to the window (tablet.add_tab).
function M.install(quartermaster, addon)
    qm, QO = quartermaster, addon
    win = qm.tablet
    ui, manifest, locate = win.ui, win.manifest, win.locate
    materials = qm.sell_tab.materials
    shared = qm.shared
    needs, site, move = QO.needs, QO.site, QO.move
    texts_cache = nil
    frame_ok, frame_no = false, 0
    result, result_version, read_job, read_at, want_read = nil, 0, nil, nil, true
    read_failed_said, last_read_failed, after_transfer = false, false, false
    cart, split, cart_version = { take = {}, send = {}, }, { take = {}, send = {}, }, 0
    narrow_epoch, box = 0, nil
    locate_side, locate_result, locate_finder, locate_scanning = nil, nil, nil, false
    qm_switches = win.find_switches({ win.LOCATE_SETTING, win.FINDER_SETTING, }, {})
    own_switch = find_setting(M.TRANSFER_SETTING, { SettingBase ~= nil and SettingBase.Boolean or false, })
    keep_setting = find_setting(M.KEEP_SETTING, { SettingList ~= nil and SettingList.String or false,
        SettingBase ~= nil and SettingBase.String or false, })
    return true
end

return M
