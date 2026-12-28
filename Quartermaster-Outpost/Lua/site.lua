-- Quartermaster H&H - Outpost: where the add-on's lines are active, and the outpost place of the Manifest. The
-- add-on's lines show everywhere on the Outpost menu (dimmed away from the crew's own outpost); they and the outpost
-- place are active only in a campaign, at the crew's own outpost (Level.IsLoadedTeam1Outpost, Level.cs:598-620; the
-- outpost is Level.Loaded.StartOutpost, Level.cs:488) with the main sub docked to it (Quartermaster's outpost.lua,
-- docked_to_outpost). There it looks for attached Quartermaster Terminals: on the outpost, and on the main sub or a
-- same-type sub docked to it. The walk (each side's GetItems(true), Submarine.cs:2482-2565) runs while a window is
-- open: at once when a window opens, then every SCAN_INTERVAL seconds once a terminal was found on both sides, every
-- SCAN_INTERVAL_MISSING seconds otherwise, spread over frames (at most SCAN_PER_FRAME items and SCAN_BUDGET seconds a
-- frame); it notes too the outpost's workstations and reactors (needs.lua's rules); an item that throws is logged once
-- and skipped. Between walks, every CHECK_INTERVAL seconds, the terminals the last walk found are checked directly
-- (still attached, not removed, still on their side): one that is not starts a walk at once. Away from the own outpost
-- nothing is walked. Also counts the outpost's population, and keeps the add-on tabs' worst frame for the timing line
-- (M.timed). Loaded by Lua/Autorun/init.lua via dofile. Client-side only.
-- luacheck: read globals LuaUserData Submarine Character

local M = {}

-- The outpost place (Quartermaster's tablet.add_place): its id.
M.PLACE_ID = "outpost"
-- Seconds between the starts of two terminal walks while a window is open: once a terminal was found on both sides,
-- and while one is missing; and between two checks of the terminals found.
M.SCAN_INTERVAL = 10
M.SCAN_INTERVAL_MISSING = 3
M.CHECK_INTERVAL = 1
-- Items one frame of the walk reads at most, and the time it may take (seconds, on M.clock): a frame stops once it
-- has passed, after one item at least.
M.SCAN_PER_FRAME = 100
M.SCAN_BUDGET = 0.001
-- The Holdable component's class: Quartermaster's (tablet.HOLDABLE_CLASS) once installed, else this.
M.HOLDABLE_CLASS = "Barotrauma.Items.Components.Holdable"
-- CharacterTeamType.FriendlyNPC (CharacterTeamType.cs:3-9): an enum LuaCs hands over as its number.
M.FRIENDLY_NPC = 3
-- The mod's clock for the walk's budget: MoonSharp's os.clock reads DateTime.UtcNow.
M.clock = os.clock
-- The timing line: said when a window closes after it ran add-on screen or menu work and its worst frame of add-on
-- work took at least this many seconds.
M.SLOW_FRAME = 0.008

-- Module state (reset on install) ------------------------------------------------------------------------------------

local QO, qm, outpost, Level = nil, nil, nil, nil
local texts = nil -- { label }: the place's button text, read once
local iter_clr = nil
-- This frame's answer (M.frame): { here, outpost (the Submarine), found }, kept while none of them changes; the frame's
-- number, and the frame each caller last asked in ({ [who] = frame }): a caller asking again starts a new frame.
local frame_callers, frame_where, frame_no = {}, nil, 0
-- The last complete walk's findings: terminals on each side, the outpost's workstations ({ [id] = true }) and its
-- reactors, and the attached terminals found on each side; whether they are the empty findings; the walk in progress,
-- when the last one started, and when the terminals were last checked.
local found, found_empty = nil, true
local scan, scan_started, checked_at = nil, nil, nil
-- The timing line: the worst frame of add-on work since the window opened and its longest step; the frame being added
-- up; whether an add-on tab or menu read ran.
local worst, worst_stage = 0, nil
local frame_total, frame_top, frame_stage = 0, 0, nil
local tab_shown = false
-- Per item ID: { item, comp } of a terminal's Holdable (found once per item); per item type: whether it is a reactor.
local holdables, reactor_pids = {}, {}

local function empty_found()
    return { outpost = false, sub = false, stations = {}, reactors = 0, terminals = { outpost = {}, sub = {}, }, }
end

local function forget_found()
    if not found_empty then found, found_empty = empty_found(), true end
    scan, scan_started, checked_at = nil, nil, nil
end

local function reset_timing()
    worst, worst_stage = 0, nil
    frame_total, frame_top, frame_stage = 0, 0, nil
    tab_shown = false
end

-- Setup -------------------------------------------------------------------------------------------------------------

-- qm: the Quartermaster table; addon: QuartermasterOutpost. Loads Quartermaster's own outpost checks (a copy, as its
-- tabs do) and reaches the Level static; raises when they are not found (init.lua logs it and stays off).
function M.install(quartermaster, addon)
    qm, QO = quartermaster, addon
    iter_clr = qm.shared.iter_clr
    if type(qm.tablet.HOLDABLE_CLASS) == "string" then M.HOLDABLE_CLASS = qm.tablet.HOLDABLE_CLASS end
    outpost = dofile(qm.Path .. "/Lua/outpost.lua")
    outpost.install()
    Level = LuaUserData.CreateStatic("Barotrauma.Level")
    if Level == nil then error("the Level type was not found", 0) end
    texts = nil
    frame_callers, frame_where, frame_no = {}, nil, 0
    found, found_empty = empty_found(), true
    scan, scan_started, checked_at = nil, nil, nil
    holdables, reactor_pids = {}, {}
    reset_timing()
    return true
end

local function text(tag, fallback)
    return qm.shared.text(qm.tablet.try, tag, fallback)
end

-- Where the crew is --------------------------------------------------------------------------------------------------

-- Whether the crew is at its own outpost now: in a campaign, the level the own outpost, the main sub docked to it.
-- Returns that and the outpost (a Submarine).
function M.where()
    if outpost.campaign() == nil then return false, nil end
    if Level.IsLoadedTeam1Outpost ~= true then return false, nil end
    local loaded = Level.Loaded
    local start = loaded ~= nil and loaded.StartOutpost or nil
    if start == nil or not outpost.docked_to_outpost() then return false, nil end
    return true, start
end

-- The terminal walk ----------------------------------------------------------------------------------------------------

-- Whether a terminal is attached (its Holdable's Attached; the component found once per item).
local function attached(item)
    local f = holdables[item.ID]
    if f == nil or f.item ~= item then
        f = { item = item, comp = false, }
        for comp in iter_clr(item.Components) do
            if comp ~= nil and LuaUserData.IsTargetType(comp, M.HOLDABLE_CLASS) == true then
                f.comp = comp
                break
            end
        end
        holdables[item.ID] = f
    end
    return f.comp and f.comp.Attached == true
end

-- Whether an item type is a reactor (its tags, Item.Tags: the prefab's and the item's own, read once per type).
local function is_reactor(item, pid)
    local r = reactor_pids[pid]
    if r == nil then
        r = QO.move.tags_of(item)[QO.needs.REACTOR_TAG] == true
        reactor_pids[pid] = r
    end
    return r
end

local STATION_SET = nil

-- One item of the walk: a terminal attached on either side, and the outpost's workstations and reactors.
local function scan_item(s, item, side)
    if item == nil or item.Removed == true then return end
    local prefab = item.Prefab
    if prefab == nil or prefab.Identifier == nil then return end
    local pid = string.lower(tostring(prefab.Identifier))
    if pid == QO.TERMINAL_ID then
        if attached(item) then
            s.found[side] = true
            local list = s.found.terminals[side]
            list[#list + 1] = item
        end
    elseif side == "outpost" then
        if STATION_SET[pid] then
            s.found.stations[pid] = true
        elseif is_reactor(item, pid) then
            s.found.reactors = s.found.reactors + 1
        end
    end
end

-- One frame of the walk: the outpost's items, then the main sub's (and its same-type docked subs'). Returns whether
-- it is done. An item that throws is logged once and skipped; a GetItems that throws raises (M.frame ends the walk).
local function scan_step(s)
    local deadline = M.clock() + M.SCAN_BUDGET
    local read = 0
    while true do
        if s.next == nil then
            if s.stage == "outpost" then
                s.next = iter_clr(s.outpost.GetItems(true))
            elseif s.stage == "sub" then
                local main = Submarine ~= nil and Submarine.MainSub or nil
                if main == nil then return true end
                s.next = iter_clr(main.GetItems(true))
            else
                return true
            end
        end
        if read >= M.SCAN_PER_FRAME or (read > 0 and M.clock() >= deadline) then return false end
        local item = s.next()
        if item == nil then
            s.next = nil
            s.stage = s.stage == "outpost" and "sub" or "done"
        else
            read = read + 1
            local ok, err = pcall(scan_item, s, item, s.stage)
            if not ok then qm.tablet.log_error_once("Outpost.terminal item", err) end
        end
    end
end

-- Whether a terminal the last walk found is gone from side_sub: removed, no longer attached, or no longer on that sub or
-- one docked to it of its type (Submarine.IsEntityFoundOnThisSub with connected subs: the test GetItems(true) uses).
local function terminal_gone(item, side_sub)
    if item == nil or item.Removed == true or not attached(item) then return true end
    return side_sub == nil or side_sub.IsEntityFoundOnThisSub(item, true) ~= true
end

-- Whether a terminal the last walk found is gone (terminal_gone) from the outpost (outpost_sub) or the main sub.
local function terminals_gone(outpost_sub)
    for _, item in ipairs(found.terminals.outpost) do
        if terminal_gone(item, outpost_sub) then return true end
    end
    local main = Submarine ~= nil and Submarine.MainSub or nil
    for _, item in ipairs(found.terminals.sub) do
        if terminal_gone(item, main) then return true end
    end
    return false
end

-- The timing line ------------------------------------------------------------------------------------------------------

-- The frame added up so far is done: the worst frame when it took longest.
local function end_timing_frame()
    if frame_total > worst then worst, worst_stage = frame_total, frame_stage end
    frame_total, frame_top, frame_stage = 0, 0, nil
end

-- An add-on step of this frame took seconds on the window's clock (stage: "walk", "transfer read", "transfer list",
-- "transfer layout", "manager read", "manager draw", "trade read", "trade draw"); any step but the walk (including
-- Manager's menu_read) counts as add-on screen or menu work for the timing line.
function M.timed(stage, seconds)
    frame_total = frame_total + seconds
    if seconds > frame_top then frame_top, frame_stage = seconds, stage end
    if stage ~= "walk" then tab_shown = true end
end

-- No window is open (each add-on tab's tick, every frame then): once after a window that ran add-on screen or menu
-- work, one console line with its worst frame of add-on work and that frame's longest step, when it took SLOW_FRAME
-- or more.
function M.windows_closed()
    end_timing_frame()
    if tab_shown and worst >= M.SLOW_FRAME then
        QO.log(string.format("outpost tabs: worst frame %.1f ms (%s)", worst * 1000, tostring(worst_stage)))
    end
    reset_timing()
end

-- The frame --------------------------------------------------------------------------------------------------------------

-- Starts a full walk of the outpost sub.
local function start_scan(sub, now)
    STATION_SET = STATION_SET or {}
    for _, id in ipairs(QO.needs.STATIONS) do STATION_SET[id] = true end
    scan = { outpost = sub, stage = "outpost", next = nil, found = empty_found(), }
    scan_started = now
end

-- Once a frame while a window is open (the place's and the tab's state call it, each once a frame, who naming the
-- caller; the first call of a frame does the work, a caller's second call starts the next frame): where the crew is,
-- and there one frame of the terminal walk when one runs or is due (at once when a window opened, SCAN_INTERVAL after
-- the last started once a terminal was found on both sides, SCAN_INTERVAL_MISSING otherwise); between walks, every
-- CHECK_INTERVAL, the terminals found checked (terminals_gone), one gone (or a check that raises, logged once) starting
-- a walk at once. Away from the own outpost the findings are forgotten. Returns { here, outpost, found }.
function M.frame(now, who)
    if frame_where ~= nil and frame_callers[who] ~= frame_no then
        frame_callers[who] = frame_no
        return frame_where
    end
    frame_no = frame_no + 1
    frame_callers[who] = frame_no
    end_timing_frame()
    local here, sub = M.where()
    if not here then
        forget_found()
    else
        if scan ~= nil and scan.outpost ~= sub then scan = nil end
        if scan == nil then
            local interval = (found.outpost and found.sub) and M.SCAN_INTERVAL or M.SCAN_INTERVAL_MISSING
            if scan_started == nil or now - scan_started >= interval then
                start_scan(sub, now)
            elseif checked_at == nil or now - checked_at >= M.CHECK_INTERVAL then
                checked_at = now
                local ok, gone = pcall(terminals_gone, sub)
                if not ok then qm.tablet.log_error_once("Outpost.terminal check", gone) end
                if not ok or gone then start_scan(sub, now) end
            end
        end
        if scan ~= nil then
            local started = qm.tablet.clock()
            local ok, done = pcall(scan_step, scan)
            if not ok then
                -- Logged once; the last findings stay, and the next walk starts as usual.
                scan = nil
                qm.tablet.log_error_once("Outpost.terminals", done)
            elseif done then
                found, found_empty = scan.found, false
                scan, checked_at = nil, now
            end
            M.timed("walk", qm.tablet.clock() - started)
        end
    end
    local w = frame_where
    if w == nil or w.here ~= here or w.outpost ~= sub or w.found ~= found then
        frame_where = { here = here, outpost = sub, found = found, }
    end
    return frame_where
end

-- A window opened (none was): the next frame starts a new walk at once (the last findings stay until it ends), and the
-- timing line starts afresh.
function M.window_opened()
    scan, scan_started, checked_at = nil, nil, nil
    reset_timing()
end

-- Round end: everything found is forgotten.
function M.round_end()
    found, found_empty = empty_found(), true
    scan, scan_started, checked_at = nil, nil, nil
    frame_callers, frame_where = {}, nil
    holdables = {}
end

-- The last walk's findings: { outpost, sub (terminals attached there), stations, reactors, terminals = { outpost, sub
-- (the attached terminals found there) } }.
function M.found()
    return found
end

-- The outpost's population: living humans of team FriendlyNPC on the outpost (Character.CharacterList), at least 1.
function M.population(sub)
    local n = 0
    local id = sub ~= nil and sub.ID or nil
    for c in iter_clr(Character.CharacterList) do
        if c ~= nil and c.Removed ~= true and c.IsDead ~= true and c.IsHuman == true then
            local team = tostring(c.TeamID)
            local on = c.Submarine
            if (team == tostring(M.FRIENDLY_NPC) or team == "FriendlyNPC") and on ~= nil and on.ID == id then
                n = n + 1
            end
        end
    end
    return math.max(1, n)
end

-- The outpost place (tablet.add_place) ------------------------------------------------------------------------------

M.place = { id = M.PLACE_ID, }

function M.place.label()
    if texts == nil then texts = { label = text("qmoutpost.place", "Outpost"), } end
    return texts.label
end

-- "ok" at the own outpost with a terminal attached there; else hidden.
function M.place.state(now)
    local w = M.frame(now, "place")
    if w.here and w.found.outpost then return "ok" end
    return "hidden"
end

function M.place.sub()
    local w = frame_where
    return w ~= nil and w.here and w.outpost or nil
end

-- The outpost's finder device (the place's finder()): the first terminal the last walk found attached at the outpost
-- that is not removed and still attached; nil when there is none or away from the own outpost (M.frame forgets the
-- findings there). No walk.
function M.place.finder()
    for _, item in ipairs(found.terminals.outpost) do
        if item.Removed ~= true and attached(item) then return item end
    end
    return nil
end

return M
