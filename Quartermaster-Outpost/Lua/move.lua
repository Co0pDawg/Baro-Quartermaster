-- Quartermaster H&H - Outpost: which items may move between the own outpost and the submarine, and moving them.
--
-- Movable: in a container whose whole chain of containers is plain storage, the outermost not carried by anyone, or
-- loose on the floor of a room (in no inventory, CurrentHull set). Plain storage: an item tagged container, locker,
-- crate or cargocontainer (no device, reactor, turret, planter or workstation has one of these: scanned over the game's
-- and the DLC's items), none of the skip tags (donttakeitems, dontsellitems, donttakeitemsunlessemergency,
-- poweredcontainer, mobilecontainer, hidden), interactable for the player's team (Item.IsPlayerTeamInteractable,
-- Item.cs:993: neither NonInteractable nor NPC-only), not hidden (MapEntity.IsHidden, MapEntity.cs:445), with an
-- ItemContainer whose inventory shows (DrawInventory, ItemContainer.cs:247), opens (IsAccessible(), ItemContainer.cs:
-- 1641) for the controlled character, who has what it requires (ItemContainer.HasRequiredItems, ItemContainer.cs:1628:
-- an ID card for a secure cabinet; not asked with no controlled character), and is not locked (Inventory.Locked,
-- Inventory.cs:588). So an item in a device, a turret, a weapon, a suit, a tank holder, a planter, anyone's inventory or
-- a container the player could not open never moves, on either side. The game's TryPutItem checks none of this
-- (Inventory.cs:249-288, ItemInventory.cs:115-134 check only slot rules): this file must.
--
-- Sides: an item is on the outpost's side when the outpost finds it on itself or a part of it
-- (Submarine.IsEntityFoundOnThisSub with connected subs, Submarine.cs:2540-2565: the test GetItems(true) uses), on the
-- sub's when the main sub does; so a shuttle undocked since the read is on neither.
--
-- Moving (one transfer at a time): the destination's plain storage is found by walking that side's items, then each
-- item, checked again just before it moves (not removed, still listed by Quartermaster's manifest.check_item, so not
-- attached, wired or made non-interactable since, still on its side, still movable, same type and quality, and for a
-- copy Suggest picked still full and holding nothing),
-- goes into the best destination container with room: for its type (ranked once per transfer, Item.IsContainerPreferred,
-- Item.cs:4677) its primary preferred containers, then its secondary ones, then crates, then any other plain storage;
-- within a rank a container already holding the type first; in a container its stacks before empty slots
-- (Inventory.TryPutItem's slot overload, as Quartermaster's organize.lua puts items: no user, so no stealing alarm,
-- and item.Submarine follows the container, ItemContainer.cs:1938). A destination is checked again before each put (a
-- bot may have carried a crate off), and a container that is itself to move never takes an item, since what it holds
-- goes with it; such containers move last, after the items picked from them. What finds no room stays where it is; so
-- does an item whose move raises an error (logged once; one whose mark does has moved, and counts as moved). The work
-- runs over frames within BUDGET seconds a frame, one item at least, and while an item finds no room, one destination
-- at least. Marks: an item moved with mark gets Quartermaster's sell mark (sell_tab.MARK_TAG, Item.AddTag(string),
-- Item.cs:5266), any other has it removed (Item.RemoveTag(Identifier), Item.cs:5279), and every item a moved item holds
-- (Item.ContainedItemsRecursive, Item.cs:1669: each of its inventories, all levels) has it removed, each on its own.
-- Never in multiplayer.
-- Loaded by Lua/Autorun/init.lua via dofile. Client-side only.
-- luacheck: read globals Quartermaster QuartermasterOutpost Submarine Game Character

local M = {}

M.STORAGE_TAGS = { "container", "locker", "crate", "cargocontainer", }
M.SKIP_TAGS = { "donttakeitems", "dontsellitems", "donttakeitemsunlessemergency", "poweredcontainer", "mobilecontainer",
    "hidden", }
M.CRATE_TAG = "crate"
-- Seconds of moving work one frame may take (on M.clock): a frame stops once it has passed, after one item at least.
M.BUDGET = 0.003
-- A destination's rank for an item type: its primary preferred containers, its secondary ones, crates, other storage.
M.RANK_PRIMARY, M.RANK_SECONDARY, M.RANK_CRATE, M.RANK_OTHER = 1, 2, 3, 4
-- The mod's clock for the budget: MoonSharp's os.clock reads DateTime.UtcNow.
M.clock = os.clock

local function set_of(list)
    local s = {}
    for _, v in ipairs(list) do s[v] = true end
    return s
end
local STORAGE, SKIP = set_of(M.STORAGE_TAGS), set_of(M.SKIP_TAGS)

-- Module state (reset on install) ------------------------------------------------------------------------------------

local qm, QO, win, manifest = nil, nil, nil, nil
local iter_clr = nil
local mark_tag, mark_id = nil, nil -- the sell mark and its Identifier (built once, the first time one is removed)
local identifier = nil -- Quartermaster's Identifier builder (sell_tab.sell.identifier)
local job = nil -- the transfer in progress (M.begin)

function M.install(quartermaster, addon)
    qm, QO = quartermaster, addon
    win = qm.tablet
    manifest = win.manifest
    iter_clr = qm.shared.iter_clr
    mark_tag = qm.sell_tab.MARK_TAG
    identifier = qm.sell_tab.sell.identifier
    mark_id = nil
    job = nil
    return true
end

-- Storage -----------------------------------------------------------------------------------------------------------

-- A cache for one read or one transfer: what each container was found to be.
function M.new_cache()
    return { containers = {}, }
end

-- The lower-case tags of an item (Item.Tags, Item.cs:1549: the prefab's and the item's own, comma-separated), as a set.
local function tags_of(item)
    local set = {}
    for tag in string.gmatch(string.lower(tostring(item.Tags or "")), "[^,%s]+") do set[tag] = true end
    return set
end
M.tags_of = tags_of

-- Whether the controlled character has what a container requires (ItemContainer.HasRequiredItems(character,
-- addMessage, msg), every argument given; true with no controlled character).
local function may_open(comp)
    local ctl = Character ~= nil and Character.Controlled or nil
    if ctl == nil then return true end
    return comp.HasRequiredItems(ctl, false, nil) == true
end

-- Whether a container item is plain storage (the rules above); { ok, inv, crate } once per container per cache. Its
-- lock and whether it is hidden are read again each time (either can change while a transfer runs).
function M.storage(cache, c)
    local id = c.ID
    local info = id ~= nil and cache.containers[id] or nil
    if info == nil then
        info = { ok = false, }
        local tags = tags_of(c)
        local storage, skip = false, false
        for tag in pairs(tags) do
            if STORAGE[tag] then storage = true end
            if SKIP[tag] then skip = true end
        end
        if storage and not skip and c.IsPlayerTeamInteractable == true and c.IsHidden ~= true then
            local inv = c.OwnInventory
            local comp = inv ~= nil and inv.Container or nil
            if comp ~= nil and comp.DrawInventory ~= false and comp.IsAccessible() ~= false and may_open(comp) then
                info = { ok = true, inv = inv, crate = tags[M.CRATE_TAG] == true, }
            end
        end
        if id ~= nil then cache.containers[id] = info end
    end
    if info.ok and (info.inv.Locked == true or c.IsHidden == true) then return { ok = false, } end
    return info
end

-- Whether a container item and every container around it are plain storage, the outermost lying in the world (not in
-- anyone's inventory).
local function storage_chain(cache, c)
    while c ~= nil do
        if not M.storage(cache, c).ok then return false end
        local parent = c.Container
        if parent == nil then return c.ParentInventory == nil end
        c = parent
    end
    return false
end

-- Whether an item may move (the rules above).
function M.movable(cache, item)
    if item == nil or item.Removed == true then return false end
    local c = item.Container
    if c == nil then return item.ParentInventory == nil and item.CurrentHull ~= nil end
    return storage_chain(cache, c)
end

-- Moving ------------------------------------------------------------------------------------------------------------

local function sub_of(side, outpost)
    if side == "outpost" then return outpost end
    return Submarine ~= nil and Submarine.MainSub or nil
end

-- Whether an item is on side ("outpost" or "sub"; the rule above).
local function on_side(item, side, outpost)
    local sub = sub_of(side, outpost)
    return sub ~= nil and sub.IsEntityFoundOnThisSub(item, true) == true
end

-- Whether an item holds anything the player can see in it (Item.ContainedItems, Item.cs:1641: every inventory's items),
-- read only when it has an inventory. What is in an inventory that never shows (ItemContainer.DrawInventory false) does
-- not count: a magazine, a fuel rod or a canister shell holds its own round there from the start.
function M.holds_items(item)
    if item.OwnInventory == nil then return false end
    for x in iter_clr(item.ContainedItems) do
        if x ~= nil then
            local inv = x.ParentInventory
            local comp = inv ~= nil and inv.Container or nil
            if comp == nil or comp.DrawInventory ~= false then return true end
        end
    end
    return false
end

-- Whether a transfer is running.
function M.running()
    return job ~= nil
end

-- Starts a transfer. plan: { outpost (the Submarine), items = { { item, pid, q, from ("outpost" or "sub"), mark, clean
-- (a copy Suggest picked: it must still be full and hold nothing) }, ... } in the order they move (plain storage
-- containers after the rest), holds }. holds: the containers each side's last read found holding each type,
-- { outpost = { [pid] = { [container ID] = true } }, sub = ... }. Refused (nil and why) in multiplayer or while one
-- runs.
function M.begin(plan)
    if Game ~= nil and Game.IsMultiplayer == true then return nil, "multiplayer" end
    if job ~= nil then return nil, "running" end
    local need, cache = {}, M.new_cache()
    local items, containers, planned = {}, {}, {}
    for _, m in ipairs(plan.items) do
        need[m.from == "outpost" and "sub" or "outpost"] = true
        local item = m.item
        if item ~= nil and item.Removed ~= true and item.OwnInventory ~= nil and M.storage(cache, item).ok then
            containers[#containers + 1] = m
            planned[item.ID] = true
        else
            items[#items + 1] = m
        end
    end
    for _, m in ipairs(containers) do items[#items + 1] = m end
    job = {
        plan = plan, items = items, planned = planned, cache = cache,
        stage = "dests", sides = {}, next_side = 1, list = nil,
        dests = { outpost = {}, sub = {}, }, ranked = {}, full = {}, dropped = {}, i = 1, ranking = nil,
        taken = 0, sent = 0, no_room = 0, stopped = nil, window = win, addon = QO, quartermaster = qm,
    }
    if need.sub then job.sides[#job.sides + 1] = "sub" end
    if need.outpost then job.sides[#job.sides + 1] = "outpost" end
    return job
end

-- Stops the transfer in progress (why: "round", "undocked", or "reloaded": Quartermaster's or this add-on's table
-- replaced, their autorun run again in this Lua state); returns it, or nil when none ran.
function M.stop(why)
    local j = job
    if j == nil then return nil end
    j.stopped = why
    job = nil
    return j
end

-- One frame of the destination walk: plain storage containers on each needed side. Returns whether it is done.
local function step_dests(j, deadline)
    local n = 0
    while true do
        if j.list == nil then
            local side = j.sides[j.next_side]
            if side == nil then return true end
            local sub = sub_of(side, j.plan.outpost)
            j.list_side = side
            j.list = sub ~= nil and iter_clr(sub.GetItems(true)) or function() return nil end
        end
        if n > 0 and M.clock() >= deadline then return false end
        local item = j.list()
        if item == nil then
            j.list = nil
            j.next_side = j.next_side + 1
        else
            n = n + 1
            if item.Removed ~= true and item.OwnInventory ~= nil and storage_chain(j.cache, item) then
                local info = M.storage(j.cache, item)
                local list = j.dests[j.list_side]
                list[#list + 1] = { item = item, id = item.ID, inv = info.inv, crate = info.crate, order = #list + 1, }
            end
        end
    end
end

-- The rank of a destination for an item (its type's preferred containers, Item.IsContainerPreferred: a call with the
-- out parameters returned after the result; one that throws is logged once and counts as no preference).
local function rank_of(item, dest)
    local ok, preferred, defined, secondary = pcall(function()
        return item.IsContainerPreferred(dest.inv.Container)
    end)
    if not ok then
        win.log_error_once("Outpost.preferred", preferred)
        defined = false
    end
    if ok and defined == true and preferred == true then
        return secondary == true and M.RANK_SECONDARY or M.RANK_PRIMARY
    end
    return dest.crate and M.RANK_CRATE or M.RANK_OTHER
end

-- Ranks the destinations of a type on a side (resumable over frames: one destination per unit). Returns the ranked
-- list, or nil when the frame's time is up first.
local function rank_type(j, item, to, pid, deadline)
    local key = to .. "|" .. pid
    if j.ranked[key] ~= nil then return j.ranked[key] end
    local r = j.ranking
    if r == nil or r.key ~= key then
        r = { key = key, i = 1, list = {}, }
        j.ranking = r
    end
    local dests = j.dests[to]
    local holds = (j.plan.holds[to] or {})[pid] or {}
    local done = 0
    while r.i <= #dests do
        if done > 0 and M.clock() >= deadline then return nil end
        done = done + 1
        local d = dests[r.i]
        r.list[#r.list + 1] = { dest = d, rank = rank_of(item, d), holds = holds[d.id] == true, }
        r.i = r.i + 1
    end
    table.sort(r.list, function(a, b)
        if a.rank ~= b.rank then return a.rank < b.rank end
        if a.holds ~= b.holds then return a.holds end
        return a.dest.order < b.dest.order
    end)
    j.ranked[key] = r.list
    j.ranking = nil
    return r.list
end

-- Inventory.TryPutItem's slot overload (Inventory.cs:2693; ItemInventory.cs:219), every argument given, as organize.lua
-- puts items: into slot i (0-based), no swap or combine, no user, no network event.
local function put_at(inv, item, i)
    return inv.TryPutItem(item, i, false, false, nil, false, false, true, false, false) == true
end

-- Whether a destination can still take items: there, on the side to, still plain storage, and neither it nor a container
-- around it is one this transfer moves. One that cannot is left out for the rest of the transfer.
local function still_dest(j, dest, to)
    if j.dropped[dest.id] then return false end
    local item = dest.item
    local ok = not j.planned[dest.id] and item.Removed ~= true and on_side(item, to, j.plan.outpost)
        and storage_chain(j.cache, item)
    local c = ok and item.Container or nil
    while c ~= nil do
        if j.planned[c.ID] then ok = false end
        c = c.Container
    end
    if not ok then j.dropped[dest.id] = true end
    return ok
end

-- Puts an item into a destination: its stacks of the type and quality first, then empty slots. Returns whether it went.
local function put_into(dest, item, pid, q)
    local inv = dest.inv
    if inv.Locked == true then return false end
    local cap = tonumber(inv.Capacity) or 0
    local empty = {}
    for i = 0, cap - 1 do
        local there = inv.GetItemAt(i)
        if there == nil then
            empty[#empty + 1] = i
        elseif there.Prefab ~= nil and string.lower(tostring(there.Prefab.Identifier)) == pid and there.Quality == q then
            if put_at(inv, item, i) then return true end
        end
    end
    for _, i in ipairs(empty) do
        if put_at(inv, item, i) then return true end
    end
    return false
end

-- The sell mark set (mark) or removed.
local function set_mark(item, mark)
    if mark then
        item.AddTag(mark_tag)
    else
        -- Built once by Quartermaster's sell.identifier (Identifier(string)): RemoveTag takes an Identifier.
        if mark_id == nil then mark_id = identifier(mark_tag) end
        item.RemoveTag(mark_id)
    end
end

-- The sell mark removed from every item a moved item holds (Item.ContainedItemsRecursive), each in its own guarded
-- step, so one that raises leaves the rest unmarked.
local function unmark_contents(item)
    if item.OwnInventory == nil then return end
    for x in iter_clr(item.ContainedItemsRecursive) do
        if x ~= nil then win.try("Outpost.mark", function() set_mark(x, false) end) end
    end
end

-- Whether a plan entry's item is still what the read found (the checks above).
local function still_same(j, m, item)
    if item == nil or manifest.check_item(item) == nil or not M.movable(j.cache, item)
        or not on_side(item, m.from, j.plan.outpost) or item.Prefab == nil
        or string.lower(tostring(item.Prefab.Identifier)) ~= m.pid or (m.q ~= nil and item.Quality ~= m.q) then
        return false
    end
    if m.clean then
        return manifest.condition_state(item.ConditionPercentage) == nil and not M.holds_items(item)
    end
    return true
end

-- Moves one item of the plan, checked again first. Returns false when the frame's time ran out before it was done (it
-- is tried again next frame, at the destinations not yet found full).
local function move_one(j, m, deadline)
    local item = m.item
    local to = m.from == "outpost" and "sub" or "outpost"
    if not still_same(j, m, item) then
        j.gone = (j.gone or 0) + 1
        return true
    end
    local ranked = rank_type(j, item, to, m.pid, deadline)
    if ranked == nil then return false end
    local full_key = m.pid .. "|" .. tostring(m.q) .. "|" .. tostring(item.ConditionPercentage)
    for _, r in ipairs(ranked) do
        local fk = r.dest.id .. "|" .. full_key
        if not j.full[fk] and still_dest(j, r.dest, to) then
            if put_into(r.dest, item, m.pid, m.q) then
                -- Counted before its mark, so that a mark that raises does not count the moved item as left behind.
                if to == "sub" then j.taken = j.taken + 1 else j.sent = j.sent + 1 end
                win.try("Outpost.mark", function() set_mark(item, m.mark == true) end)
                win.try("Outpost.mark", function() unmark_contents(item) end)
                return true
            end
            j.full[fk] = true
            if M.clock() >= deadline then return false end
        end
    end
    j.no_room = j.no_room + 1
    return true
end

-- One frame of the transfer, checked first: the window's mod table (Quartermaster or this add-on) replaced, or the sub
-- no longer docked at the outpost (still_docked() false), stops it. Returns the finished transfer once it has ended
-- (stopped set when it was stopped: "reloaded", "undocked", or "failed": the destinations could not be read), else nil.
-- A cl_reloadlua drops this Lua state with the transfer in it: that transfer simply ends, with no message.
function M.tick(still_docked)
    local j = job
    if j == nil then return nil end
    if Quartermaster ~= j.quartermaster or Quartermaster.tablet ~= j.window or QuartermasterOutpost ~= j.addon then
        return M.stop("reloaded")
    end
    if not still_docked() then return M.stop("undocked") end
    local deadline = M.clock() + M.BUDGET
    if j.stage == "dests" then
        local done = win.try("Outpost.destinations", function() return step_dests(j, deadline) end)
        if done == nil then return M.stop("failed") end
        if not done then return nil end
        j.stage = "move"
    end
    local items = j.items
    local moved = 0
    while j.i <= #items do
        if moved > 0 and M.clock() >= deadline then return nil end
        local done = win.try("Outpost.move", function() return move_one(j, items[j.i], deadline) end)
        if done == false then return nil end
        if done == nil then j.no_room = j.no_room + 1 end
        moved = moved + 1
        j.i = j.i + 1
    end
    job = nil
    return j
end

return M
