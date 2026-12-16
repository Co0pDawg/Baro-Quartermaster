-- Quartermaster H&H - Outpost: where the add-on shows, and the outpost place of the Manifest. It shows only in a
-- campaign, at the crew's own outpost (Level.IsLoadedTeam1Outpost, Level.cs:598-620; the outpost is
-- Level.Loaded.StartOutpost, Level.cs:488) with the main sub docked to it (Quartermaster's outpost.lua,
-- docked_to_outpost). There it looks for attached Quartermaster Terminals: on the outpost, and on the main sub or a
-- same-type sub docked to it. The walk (each side's GetItems(true), Submarine.cs:2482-2565) runs while a window is
-- open, at most once a second and at once when a window opens, spread over frames (at most SCAN_PER_FRAME items and
-- SCAN_BUDGET seconds a frame), and notes too the outpost's workstations and reactors (needs.lua's rules); an item
-- that throws is logged once and skipped. Away from the own outpost nothing is walked. Also counts the outpost's
-- population. Loaded by Lua/Autorun/init.lua via dofile. Client-side only.
-- luacheck: read globals LuaUserData Submarine Character

local M = {}

-- The outpost place (Quartermaster's tablet.add_place): its id.
M.PLACE_ID = "outpost"
-- Seconds between the starts of two terminal walks while a window is open.
M.SCAN_INTERVAL = 1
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

-- Module state (reset on install) ------------------------------------------------------------------------------------

local QO, qm, outpost, Level = nil, nil, nil, nil
local texts = nil -- { label }: the place's button text, read once
local iter_clr = nil
-- This frame's answer (M.frame): { here, outpost (the Submarine), found }, and who asked for it this frame ({ [who] =
-- true }): a caller asking again starts a new frame.
local frame_callers, frame_where = {}, nil
-- The last complete walk's findings: terminals on each side, the outpost's workstations ({ [id] = true }) and its
-- reactors; and the walk in progress, and when the last one started.
local found = nil
local scan, scan_started = nil, nil
-- Per item ID: { item, comp } of a terminal's Holdable (found once per item); per item type: whether it is a reactor.
local holdables, reactor_pids = {}, {}

local function empty_found()
    return { outpost = false, sub = false, stations = {}, reactors = 0, }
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
    frame_callers, frame_where = {}, nil
    found, scan, scan_started = empty_found(), nil, nil
    holdables, reactor_pids = {}, {}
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
        if attached(item) then s.found[side] = true end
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

-- Once a frame while a window is open (the place's and the tab's state call it, each once a frame, who naming the
-- caller; the first call of a frame does the work, a caller's second call starts the next frame): where the crew is,
-- and one frame of the terminal walk there, a new walk starting at most every SCAN_INTERVAL. Away from the own outpost
-- the findings are forgotten. Returns { here, outpost, found }.
function M.frame(now, who)
    if frame_where ~= nil and not frame_callers[who] then
        frame_callers[who] = true
        return frame_where
    end
    frame_callers = { [who] = true, }
    local here, sub = M.where()
    if not here then
        found, scan, scan_started = empty_found(), nil, nil
    else
        if scan ~= nil and scan.outpost ~= sub then scan = nil end
        if scan == nil and (scan_started == nil or now - scan_started >= M.SCAN_INTERVAL) then
            STATION_SET = STATION_SET or {}
            for _, id in ipairs(QO.needs.STATIONS) do STATION_SET[id] = true end
            scan = { outpost = sub, stage = "outpost", next = nil, found = empty_found(), }
            scan_started = now
        end
        if scan ~= nil then
            local ok, done = pcall(scan_step, scan)
            if not ok then
                -- Logged once; the last findings stay, and the next walk starts as usual.
                scan = nil
                qm.tablet.log_error_once("Outpost.terminals", done)
            elseif done then
                found = scan.found
                scan = nil
            end
        end
    end
    frame_where = { here = here, outpost = sub, found = found, }
    return frame_where
end

-- A window opened (none was): the next frame starts a new walk at once (the last findings stay until it ends).
function M.window_opened()
    scan, scan_started = nil, nil
end

-- Round end: everything found is forgotten.
function M.round_end()
    found, scan, scan_started = empty_found(), nil, nil
    frame_callers, frame_where = {}, nil
    holdables = {}
end

-- The last walk's findings: { outpost, sub (terminals attached there), stations, reactors }.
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

return M
