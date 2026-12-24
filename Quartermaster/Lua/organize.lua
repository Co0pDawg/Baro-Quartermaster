-- Quartermaster Organize: two buttons in the top bar of a storage cabinet's window (any container whose sub slots
-- take mobile containers, such as the steel cabinet's five bottom slots): Organize after the game's Merge and, on the
-- player's own sub, the container-tags button, at the left end of the game's buttons; the sort-order button takes the
-- place and style of the game's Sort button, which is hidden there while the mod's buttons are on. Organize combines
-- stacks, keeps the best stack of each item type in the cabinet's main slots, moves the extras into the containers
-- sitting in its bottom slots, and lays everything out in the chosen sort order, leaving the
-- last OrganizeFreeSlots main slots empty when the containers have room; the sort-order button picks the next order
-- and sorts the main slots again at once. With OrganizeOnClose on, closing a cabinet whose contents changed while it
-- was open organizes it. Client-side only. Loaded by Lua/Autorun/init.lua via dofile; attaches to the Quartermaster
-- table.
--
-- A click reads the cabinet into plain tables (read_state), plans the target layout with a pure function (M.plan:
-- state in, layout out, no game objects), then carries it out (execute) by asking the game's inventories to take each
-- moving item. Nothing is ever left on the floor in single player: a put the game refuses falls back to any free slot,
-- then the item's own slot, and if anything is still out every moved item goes back where it was.

local SBQ = Quartermaster
local shared = SBQ.shared
local manifest = dofile(SBQ.Path .. "/Lua/manifest.lua")

local M = {}

M.ORDERS = { "Name", "Category", "Quantity", "Quality", "Condition", }
M.DEFAULT_ORDER = "Name"
M.DEFAULT_KEEP = 1
M.MAX_KEEP = 5
M.CLASS = "Barotrauma.Items.Components.ItemContainer"
M.PATCH_ID = "Quartermaster.organize.gui"
M.HOOK_NAME = "Quartermaster.organize"
M.STOP_HOOK_NAME = "Quartermaster.organize.stop"
M.ROUND_END_HOOK_NAME = "Quartermaster.organize.roundEnd"
-- Seconds after a multiplayer click before the moved items are checked for any the server dropped on the floor.
M.CHECK_DELAY = 1.5
-- A second look at the click's items, for a server answer slower than the first check (ping over ~0.5 s): the client
-- shows the server's inventory only after its own event is acknowledged and 1 s after it (Inventory.cs:2264-2297,
-- 3095). Clicks wait for the first check only.
M.LATE_CHECK_DELAY = 4
M.ORGANIZE_TAG = "qm_organize"
M.SORT_TAG = "qm_organize_sort"
-- Vanilla button styles (Content/UI/style.xml:438 circular arrows, :466 vertical arrow); no new art.
M.ORGANIZE_STYLE = "GUIButtonRefresh"
M.SORT_STYLE = "GUIButtonVerticalArrow"
M.ENABLED_SETTING = "OrganizeEnabled"
M.KEEP_SETTING = "OrganizeKeepStacks"
M.SORT_SETTING = "OrganizeSort"
M.PACK_SETTING = "OrganizePackSmall"
M.ON_CLOSE_SETTING = "OrganizeOnClose"
M.FREE_SETTING = "OrganizeFreeSlots"
M.MAX_FREE = 10
-- The game's Sort button's style (ItemContainer.cs:489): the sort-order button takes it, and its place, on a cabinet
-- whose Sort it hides.
M.GAME_SORT_STYLE = "SortItemsButton"
-- Said once per load when a bar's first button passed every check for the game's Sort but its style could not be read.
M.NO_STYLE_LINE = "organize: the game's Sort button's style could not be read, so Sort is left as it is and the two "
    .. "buttons are added beside it."
-- The tag a sub slot's Containable must list for its items to count as the cabinet's inner containers
-- (Content/Items/Containers/containers.xml: <SubContainer> <Containable items="mobilecontainer" />).
M.MOBILE_TAG = "mobilecontainer"
-- ScaleBasis.Smallest (ScaleBasis.cs:3-10), as the game's own top-bar buttons use (ItemContainer.cs:489).
M.SCALE_SMALLEST = 3
-- ItemSlot.CanBePut treats a condition this close to 0 as empty (MathUtils.NearlyEqual).
M.EMPTY_EPSILON = 0.0001
M.clock = os.clock

local INT_MAX = 2147483647
local iter_clr = shared.iter_clr
local make_raw_lstring = shared.make_raw_lstring
local make_rich_string = shared.make_rich_string
local get_time = shared.get_time

-- Planner (pure) -----------------------------------------------------------------------------------------------
-- state = {
--   containers = { [c] = { slots = n, limit = { [pid] = { [s] = how many of that type slot s takes, 0: refused } } } }
--     c = 1 is the cabinet's main slots, c = 2.. the inner containers in the order of the slots holding them;
--   units = { { id, pid, lname (lower-case name), cat (category rank), quality, cls ("full", "partial", "empty"),
--               pct (condition percent), c, s (where it is now) } },
-- }
-- opts = { keep = stacks kept per type, order = one of M.ORDERS, main_only = sort the main slots only, pack_small =
--   small stacks into the containers when that frees slots (pack_small, the full plan only), free = the cabinet's
--   last main slots to leave empty (the full plan only; 0 or nil: none; at most all but one main slot is left) }
-- Returns { layout = { [c] = { [s] = { units } } }, mode = "full" | "safe" | "main" | "none", packed = swaps made,
-- reserved = how many of the last main slots the plan left out (fewer than opts.free when the containers below
-- cannot take what that needs, or opts.free is not below the main slots), free = how many of those are empty in the
-- layout (a pinned unit can sit in one)
-- (packed, reserved and free nil for the sort) }: every unit in
-- exactly one stack, no stack over its slot's limit, one kind of unit per stack (the game stacks only the same type
-- and quality, all at full condition or all empty; a partly used one stands alone).

local CLS_RANK = { full = 0, partial = 1, empty = 2, }

-- What the game stacks together (Inventory.cs:257-284).
local function unit_key(u)
    if u.cls == "partial" then return u.pid .. "|" .. u.quality .. "|p" .. u.id end
    return u.pid .. "|" .. u.quality .. "|" .. u.cls
end
M.unit_key = unit_key

-- Best first: highest quality, then full before partly used before empty (more left first), then one already in
-- the main slots (it need not move), then the oldest.
local function better(a, b)
    if a.quality ~= b.quality then return a.quality > b.quality end
    if a.cls ~= b.cls then return CLS_RANK[a.cls] < CLS_RANK[b.cls] end
    if a.pct ~= b.pct then return a.pct > b.pct end
    local am, bm = a.c == 1, b.c == 1
    if am ~= bm then return am end
    return a.id < b.id
end

-- The chosen sort order over units (a stack's or a type's first unit): the order's own key, then name.
local function make_before(order, copies)
    return function(a, b)
        if order == "Category" then
            if a.cat ~= b.cat then return a.cat < b.cat end
        elseif order == "Quantity" then
            local ca, cb = copies[a.pid], copies[b.pid]
            if ca ~= cb then return ca > cb end
        elseif order == "Quality" then
            if a.quality ~= b.quality then return a.quality > b.quality end
        elseif order == "Condition" then
            if a.pct ~= b.pct then return a.pct < b.pct end
        end
        if a.lname ~= b.lname then return a.lname < b.lname end
        if a.pid ~= b.pid then return a.pid < b.pid end
        return better(a, b)
    end
end

-- state.blocked (optional): { [c] = { [s] = true } } slots the plan leaves alone (they hold pinned units).
local function new_bins(state)
    local bins = {}
    for c, cont in ipairs(state.containers) do
        bins[c] = { c = c, n = cont.slots, limit = cont.limit, slots = {},
            blocked = state.blocked ~= nil and state.blocked[c] or nil, }
    end
    return bins
end

local function lim(bin, pid, s)
    local per = bin.limit[pid]
    return per ~= nil and per[s] or 0
end

-- Puts units[i..] (all one key) into bin: first on its stacks of that key, then in its free slots in order, each
-- as far as the slot takes. Returns the index of the first unit not placed.
local function fill(bin, key, pid, units, i)
    local n = #units
    for s = 1, bin.n do
        if i > n then return i end
        local st = bin.slots[s]
        if st ~= nil and st.key == key then
            local room = lim(bin, pid, s) - #st.units
            while room > 0 and i <= n do
                st.units[#st.units + 1] = units[i]
                i, room = i + 1, room - 1
            end
        end
    end
    for s = 1, bin.n do
        if i > n then return i end
        if bin.slots[s] == nil and not (bin.blocked ~= nil and bin.blocked[s]) then
            local room = lim(bin, pid, s)
            if room > 0 then
                local st = { key = key, pid = pid, units = {}, }
                bin.slots[s] = st
                while room > 0 and i <= n do
                    st.units[#st.units + 1] = units[i]
                    i, room = i + 1, room - 1
                end
            end
        end
    end
    return i
end

-- Puts units (any keys, in order) into bin, those already in it first within each key. Returns those not placed.
local function place(bin, units)
    local keys, by_key = {}, {}
    for _, u in ipairs(units) do
        local key = unit_key(u)
        local list = by_key[key]
        if list == nil then
            list = { home = {}, away = {}, }
            by_key[key] = list
            keys[#keys + 1] = key
        end
        local side = u.c == bin.c and list.home or list.away
        side[#side + 1] = u
    end
    local left = {}
    for _, key in ipairs(keys) do
        local list = by_key[key]
        local ordered = {}
        for _, u in ipairs(list.home) do ordered[#ordered + 1] = u end
        for _, u in ipairs(list.away) do ordered[#ordered + 1] = u end
        local i = fill(bin, key, ordered[1].pid, ordered, 1)
        for j = i, #ordered do left[#left + 1] = ordered[j] end
    end
    return left
end

-- Groups the units by type: { pid, units (best first), best, held = { [c] = count in inner container c }, in_main }.
local function group_types(units)
    local types, list = {}, {}
    for _, u in ipairs(units) do
        local t = types[u.pid]
        if t == nil then
            t = { pid = u.pid, units = {}, held = {}, in_main = false, }
            types[u.pid] = t
            list[#list + 1] = t
        end
        t.units[#t.units + 1] = u
        if u.c == 1 then t.in_main = true else t.held[u.c] = (t.held[u.c] or 0) + 1 end
    end
    for _, t in ipairs(list) do
        table.sort(t.units, better)
        t.best = t.units[1]
        -- The inner container that held most of the type (the first on a tie), or nil.
        local most = 0
        for c, n in pairs(t.held) do
            if n > most or (n == most and t.pref ~= nil and c < t.pref) then
                most, t.pref = n, c
            end
        end
    end
    return list
end

-- The kept stacks of a type: from its best units (units is best first), at most keep stacks, all of the type's
-- highest quality present, each one key and at most the main slots' limit; the first unit of another key starts the
-- next stack. Returns the stacks and the rest (best first).
local function kept_stacks(units, keep, klim)
    local stacks, rest = {}, {}
    local cur, cur_key = nil, nil
    local closed = klim <= 0
    local top = units[1] ~= nil and units[1].quality or nil
    for _, u in ipairs(units) do
        if not closed and u.quality ~= top then closed = true end
        if closed then
            rest[#rest + 1] = u
        else
            local key = unit_key(u)
            if cur ~= nil and key == cur_key and #cur < klim then
                cur[#cur + 1] = u
            elseif #stacks < keep then
                cur, cur_key = { u, }, key
                stacks[#stacks + 1] = cur
            else
                closed = true
                rest[#rest + 1] = u
            end
        end
    end
    return stacks, rest
end

-- The main slots' limit for a type: the first main slot that takes it (the main slots share one rule,
-- ItemContainer.cs:1103).
local function main_limit(bin, pid)
    for s = 1, bin.n do
        local l = lim(bin, pid, s)
        if l > 0 then return l end
    end
    return 0
end

local function append(list, more)
    for _, u in ipairs(more) do list[#list + 1] = u end
end

-- Overflow into the inner containers: a type's units go first to the container that held most of it, those already
-- there first, then to the first other container with room; what none takes goes to the main slots after the kept
-- stacks. Returns what is still left.
local function spread(bins, types, rest_of)
    local inner_n = #bins
    for _, t in ipairs(types) do
        if t.pref ~= nil and #rest_of[t] > 0 then
            local home, away = {}, {}
            for _, u in ipairs(rest_of[t]) do
                if u.c == t.pref then home[#home + 1] = u else away[#away + 1] = u end
            end
            local left = place(bins[t.pref], home)
            append(left, away)
            rest_of[t] = left
        end
    end
    for _, t in ipairs(types) do
        if t.pref ~= nil and #rest_of[t] > 0 then
            rest_of[t] = place(bins[t.pref], rest_of[t])
        end
    end
    for _, t in ipairs(types) do
        for c = 2, inner_n do
            if #rest_of[t] == 0 then break end
            if c ~= t.pref then rest_of[t] = place(bins[c], rest_of[t]) end
        end
    end
    local left = {}
    for _, t in ipairs(types) do
        if #rest_of[t] > 0 then
            for _, u in ipairs(place(bins[1], rest_of[t])) do left[#left + 1] = u end
        end
    end
    return left
end

-- Whether an inner container (bins[2..]) has a slot that takes the type: one place would fill (not blocked, limit > 0).
local function taken_below(bins, pid)
    for c = 2, #bins do
        local bin = bins[c]
        for s = 1, bin.n do
            if lim(bin, pid, s) > 0 and not (bin.blocked ~= nil and bin.blocked[s]) then return true end
        end
    end
    return false
end

-- The types sent down whole (send_down: free slots asked, opts.free): when more item types are in the main slots than
-- the main slots left, the fewest copies (in the cabinet and the containers below) first (ties: the last in the sort
-- order; types is in sort order), as many as it takes for the rest to fit. A type no inner container takes is never
-- picked; when too few others are left, fewer are picked (the plan then fails at this count). Returns { [type] = true }.
local function types_down(types, slots, bins)
    local held = {}
    for i, t in ipairs(types) do
        if t.in_main then held[#held + 1] = { t = t, i = i, } end
    end
    local down = {}
    if #held <= slots then return down end
    table.sort(held, function(a, b)
        if #a.t.units ~= #b.t.units then return #a.t.units < #b.t.units end
        return a.i > b.i
    end)
    local need = #held - slots
    for _, h in ipairs(held) do
        if need <= 0 then break end
        if taken_below(bins, h.t.pid) then
            down[h.t] = true
            need = need - 1
        end
    end
    return down
end

-- The full plan: kept stacks up, overflow down. Returns bins, or nil when something found no slot. send_down (free
-- slots asked): the types types_down picks, and those whose first kept stack finds no main slot, keep no stack up and
-- are left out of the bins; returned second ({ [type] = true }), for place_down to put in the containers once packing
-- is done.
local function attempt_full(state, opts, types, send_down)
    local bins = new_bins(state)
    local main = bins[1]
    local keep = opts.keep
    -- The kept marks are this plan's alone (pack_small reads them).
    for _, u in ipairs(state.units) do u.kept = nil end
    local down = send_down and types_down(types, main.n, bins) or {}
    local priority = {}
    for _, t in ipairs(types) do
        if t.in_main and not down[t] then priority[#priority + 1] = t end
    end
    for _, t in ipairs(types) do
        if not t.in_main and not down[t] then priority[#priority + 1] = t end
    end
    local rest_of = {}
    for _, t in ipairs(types) do
        if down[t] then
            t.stacks, rest_of[t] = {}, {}
        else
            t.stacks, rest_of[t] = kept_stacks(t.units, keep, main_limit(main, t.pid))
        end
        t.unfit = false
    end
    -- Kept stacks by round: every type's first, then every type's second, ...; types already in the main slots
    -- first. A type whose first does not fit stays where it is; a later one that does not fit is overflow. (Each kept
    -- stack is one key within the slot limit, so it takes exactly one free main slot or none.)
    for r = 1, keep do
        for _, t in ipairs(priority) do
            local st = t.stacks[r]
            if st ~= nil and not t.unfit then
                local left = place(main, st)
                for _, u in ipairs(st) do u.kept = true end
                for _, u in ipairs(left) do u.kept = nil end
                if #left > 0 then
                    if r == 1 and #left == #st then
                        t.unfit = true
                    else
                        append(rest_of[t], left)
                    end
                end
            end
        end
    end
    -- A type that did not fit: every unit stays in the container it is in; with free slots asked (send_down), it keeps
    -- nothing up and goes down with the types sent down (place_down), so the free slots do not depend on where it was.
    for _, t in ipairs(types) do
        if t.unfit and send_down then
            for _, u in ipairs(t.units) do u.kept = nil end
            down[t] = true
            rest_of[t] = {}
        elseif t.unfit then
            for _, u in ipairs(t.units) do
                u.kept = nil
                if #place(bins[u.c], { u, }) > 0 then return nil end
            end
            rest_of[t] = {}
        end
    end
    if #spread(bins, types, rest_of) > 0 then return nil end
    return bins, down
end

-- The types attempt_full sent down, into the containers by the rules for extras (spread: the container that held most
-- of the type first, else the first with room). Returns false when the containers cannot take them all (one would be
-- back in the main slots).
local function place_down(bins, types, down)
    local list, rest_of, pids = {}, {}, {}
    for _, t in ipairs(types) do
        if down[t] then
            list[#list + 1] = t
            local all = {}
            append(all, t.units)
            rest_of[t] = all
            pids[t.pid] = true
        end
    end
    if #list == 0 then return true end
    if #spread(bins, list, rest_of) > 0 then return false end
    local main = bins[1]
    for s = 1, main.n do
        local st = main.slots[s]
        if st ~= nil and pids[st.pid] then return false end
    end
    return true
end

-- The safe plan: the inner containers keep what they hold; only the main slots' overflow moves down, into room
-- they have left. Fits whenever the cabinet's own stacks are ones the game allows. Returns bins, or nil.
local function attempt_safe(state, opts, types)
    local bins = new_bins(state)
    local main = bins[1]
    local rest_of = {}
    for _, t in ipairs(types) do
        local mine = {}
        for _, u in ipairs(t.units) do
            u.kept = nil
            if u.c ~= 1 and #place(bins[u.c], { u, }) > 0 then return nil end
            if u.c == 1 then mine[#mine + 1] = u end
        end
        local stacks
        stacks, rest_of[t] = kept_stacks(mine, opts.keep, main_limit(main, t.pid))
        for _, st in ipairs(stacks) do
            for _, u in ipairs(st) do u.kept = true end
            append(rest_of[t], place(main, st))
        end
    end
    if #spread(bins, types, rest_of) > 0 then return nil end
    return bins
end

-- The main slots only, sorted (the sort-order button): nothing moves between containers.
local function attempt_main(state)
    local bins = new_bins(state)
    local mine = {}
    for _, u in ipairs(state.units) do
        u.kept = nil
        if u.c == 1 then mine[#mine + 1] = u end
    end
    if #place(bins[1], mine) > 0 then return nil end
    return bins
end

-- Small stacks into the containers (opts.pack_small), on the full plan only (the safe plan leaves the inner
-- containers as they are). A main slot takes a material 32 high and a Storage Container's slot 8 (maxstacksize and
-- maxstacksizecharacterinventory, ItemPrefab.GetMaxStackSize, ItemPrefab.cs:918-980; the limits are the planner's
-- own, read from the game), so a stack of 3 kept up wastes a slot a full stack could use. While a swap frees a slot:
-- the smallest kept stack in a main slot (below that slot's limit, so not a full stack, and of a type with nothing but
-- kept stacks up) goes down into one free slot of an inner container that takes it whole, its type's container first;
-- and in its main slot comes an extra of another type whose kept stack is up, as much as the slot takes, from its
-- smallest stacks first (so whole slots empty). A swap is made only when the extra's kinds then take at least two
-- inner slots fewer (one is the small stack's), so each swap frees one at least and the loop ends. Extras freeing the
-- most come first; equal ones by kind. Only inner containers whose slots all take the same of each type (a Storage
-- Container's main slots share one rule, ItemContainer.cs:1103) are touched: there the layout (layout_of) puts n of a
-- kind in exactly ceil(n / limit) slots whatever else is there, so the counts here are the layout's. Returns the
-- number of swaps.
local function pack_small(bins, types)
    local main = bins[1]
    local n_bins = #bins
    local pref_of = {}
    for _, t in ipairs(types) do pref_of[t.pid] = t.pref end
    -- Each inner container's one limit per type (its slots left free by the plan), or false when its slots differ.
    local one_limit = {}
    for c = 2, n_bins do
        local bin = bins[c]
        local per = {}
        for pid in pairs(bin.limit) do
            local l = nil
            for s = 1, bin.n do
                if not (bin.blocked ~= nil and bin.blocked[s]) then
                    local here = lim(bin, pid, s)
                    if l == nil then l = here elseif l ~= here then per = false break end
                end
            end
            if per == false then break end
            per[pid] = l or 0
        end
        one_limit[c] = per
    end
    local function slots_for(n, l)
        if n <= 0 then return 0 end
        return math.ceil(n / l)
    end
    local swaps = 0
    while n_bins >= 2 do
        local kept_up, loose_up, smalls = {}, {}, {}
        for s = 1, main.n do
            local st = main.slots[s]
            if st ~= nil and #st.units > 0 then
                local all_kept = true
                for _, u in ipairs(st.units) do
                    if not u.kept then all_kept = false end
                end
                if all_kept then
                    kept_up[st.pid] = true
                    if #st.units < lim(main, st.pid, s) then
                        local up = 0
                        for _, u in ipairs(st.units) do
                            if u.c == 1 then up = up + 1 end
                        end
                        smalls[#smalls + 1] = { s = s, st = st, up = up, }
                    end
                else
                    loose_up[st.pid] = true
                end
            end
        end
        local extras, by_key = {}, {}
        for c = 2, n_bins do
            local bin = bins[c]
            if one_limit[c] then
                for s = 1, bin.n do
                    local st = bin.slots[s]
                    if st ~= nil and #st.units > 0 and not st.packed and kept_up[st.pid] then
                        local e = by_key[st.key]
                        if e == nil then
                            e = { key = st.key, pid = st.pid, stacks = {}, }
                            by_key[st.key] = e
                            extras[#extras + 1] = e
                        end
                        e.stacks[#e.stacks + 1] = { c = c, s = s, st = st, }
                    end
                end
            end
        end
        local candidates = {}
        for _, e in ipairs(extras) do
            local mlim = main_limit(main, e.pid)
            if #e.stacks >= 2 and mlim > 0 then
                table.sort(e.stacks, function(a, b)
                    if #a.st.units ~= #b.st.units then return #a.st.units < #b.st.units end
                    if a.c ~= b.c then return a.c < b.c end
                    return a.s < b.s
                end)
                local have, left = {}, {}
                for _, x in ipairs(e.stacks) do
                    have[x.c] = (have[x.c] or 0) + #x.st.units
                    left[x.c] = have[x.c]
                end
                local taken, emptied = 0, {}
                for _, x in ipairs(e.stacks) do
                    local n = #x.st.units
                    if taken + n <= mlim then
                        taken = taken + n
                        emptied[#emptied + 1] = x
                        left[x.c] = left[x.c] - n
                    else
                        if taken < mlim then
                            e.part = { x = x, n = mlim - taken, }
                            left[x.c] = left[x.c] - (mlim - taken)
                        end
                        taken = mlim
                        break
                    end
                end
                local freed = 0
                for c, n in pairs(have) do
                    local l = one_limit[c][e.pid]
                    freed = freed + slots_for(n, l) - slots_for(left[c], l)
                end
                e.emptied, e.taken, e.freed = emptied, taken, freed
                if freed >= 2 then candidates[#candidates + 1] = e end
            end
        end
        if #candidates == 0 or #smalls == 0 then break end
        table.sort(candidates, function(a, b)
            if a.freed ~= b.freed then return a.freed > b.freed end
            return a.key < b.key
        end)
        table.sort(smalls, function(a, b)
            if #a.st.units ~= #b.st.units then return #a.st.units < #b.st.units end
            if a.up ~= b.up then return a.up < b.up end
            return a.s < b.s
        end)
        local swap = nil
        for _, sm in ipairs(smalls) do
            local pid, n = sm.st.pid, #sm.st.units
            if not loose_up[pid] then
                local order = {}
                if pref_of[pid] ~= nil then order[1] = pref_of[pid] end
                for c = 2, n_bins do
                    if c ~= pref_of[pid] then order[#order + 1] = c end
                end
                for _, e in ipairs(candidates) do
                    if e.pid ~= pid and lim(main, e.pid, sm.s) >= e.taken then
                        local gone = {}
                        for _, x in ipairs(e.emptied) do gone[x.c .. ":" .. x.s] = true end
                        for _, c in ipairs(order) do
                            local bin = bins[c]
                            if one_limit[c] and (one_limit[c][pid] or 0) >= n then
                                for s = 1, bin.n do
                                    if (bin.slots[s] == nil or gone[c .. ":" .. s])
                                        and not (bin.blocked ~= nil and bin.blocked[s]) then
                                        swap = { sm = sm, e = e, c = c, s = s, }
                                        break
                                    end
                                end
                            end
                            if swap ~= nil then break end
                        end
                    end
                    if swap ~= nil then break end
                end
            end
            if swap ~= nil then break end
        end
        if swap == nil then break end
        local e, sm = swap.e, swap.sm
        local up = {}
        for _, x in ipairs(e.emptied) do
            bins[x.c].slots[x.s] = nil
            append(up, x.st.units)
        end
        if e.part ~= nil then
            local list = e.part.x.st.units
            for _ = 1, e.part.n do
                up[#up + 1] = list[#list]
                list[#list] = nil
            end
        end
        for _, u in ipairs(up) do u.kept = nil end
        for _, u in ipairs(sm.st.units) do u.kept = nil end
        main.slots[sm.s] = { key = e.key, pid = e.pid, units = up, }
        bins[swap.c].slots[swap.s] = { key = sm.st.key, pid = sm.st.pid, units = sm.st.units, packed = true, }
        swaps = swaps + 1
    end
    return swaps
end

-- Lays each bin's stacks out in the sort order, kept stacks first, with no gaps; a bin whose slots differ (the
-- sorted layout leaves something out) keeps the layout the plan found.
local function layout_of(state, bins, before)
    local layout = {}
    local fresh = new_bins(state)
    for c, bin in ipairs(bins) do
        local lots, by_key = {}, {}
        for s = 1, bin.n do
            local st = bin.slots[s]
            if st ~= nil then
                for _, u in ipairs(st.units) do
                    local section = (c == 1 and u.kept) and 0 or 1
                    local key = section .. ":" .. st.key
                    local lot = by_key[key]
                    if lot == nil then
                        lot = { section = section, key = st.key, pid = st.pid, units = {}, }
                        by_key[key] = lot
                        lots[#lots + 1] = lot
                    end
                    lot.units[#lot.units + 1] = u
                end
            end
        end
        for _, lot in ipairs(lots) do table.sort(lot.units, better) end
        table.sort(lots, function(a, b)
            if a.section ~= b.section then return a.section < b.section end
            return before(a.units[1], b.units[1])
        end)
        local out = fresh[c]
        local ok = true
        for _, lot in ipairs(lots) do
            if fill(out, lot.key, lot.pid, lot.units, 1) <= #lot.units then
                ok = false
                break
            end
        end
        local source = ok and out or bin
        local slots = {}
        for s = 1, bin.n do
            local st = source.slots[s]
            if st ~= nil and #st.units > 0 then slots[s] = st.units end
        end
        layout[c] = slots
    end
    return layout
end

-- Everything where it is.
local function identity(state)
    local layout = {}
    for c = 1, #state.containers do layout[c] = {} end
    for _, u in ipairs(state.units) do
        local slots = layout[u.c]
        slots[u.s] = slots[u.s] or {}
        slots[u.s][#slots[u.s] + 1] = u
    end
    return layout
end

-- A unit its own slot no longer takes (limit 0 there: a content change, a console-placed item) is pinned: it stays
-- where it is, its slot is left alone, and the rest is planned around it.
local function split_pinned(state)
    local free_units, pinned, blocked = {}, {}, {}
    for c = 1, #state.containers do blocked[c] = {} end
    for _, u in ipairs(state.units) do
        local per = state.containers[u.c].limit[u.pid]
        if (per ~= nil and per[u.s] or 0) <= 0 then
            pinned[#pinned + 1] = u
            blocked[u.c][u.s] = true
        else
            free_units[#free_units + 1] = u
        end
    end
    return { containers = state.containers, units = free_units, blocked = blocked, }, pinned
end

local function with_pinned(layout, pinned)
    for _, u in ipairs(pinned) do
        local slots = layout[u.c]
        slots[u.s] = slots[u.s] or {}
        slots[u.s][#slots[u.s] + 1] = u
    end
    return layout
end

-- The plan's units of one kind (unit_key: the same type and quality, all full or all empty) are interchangeable, so
-- which of them goes where is chosen here: each planned stack takes first the units of its kind already in that slot,
-- then the rest of its kind in the order the plan gave them. The counts per slot and kind stay the plan's; a unit moves
-- only when its slot holds more of its kind than the plan leaves there (so a layout already in place moves nothing).
local function settle(state, layout)
    local kinds, order, n_kinds = {}, {}, 0 -- key -> { pool = units in plan order, np, stacks, ns, at }
    local slots_used, n_used = {}, 0 -- { c, s, stacks (each { n, k, units }) } for each planned slot
    for c = 1, #state.containers do
        local slots = layout[c]
        for s = 1, state.containers[c].slots do
            local list = slots ~= nil and slots[s] or nil
            if list ~= nil and #list > 0 then
                local used = { c = c, s = s, stacks = {}, n = 0, }
                n_used = n_used + 1
                slots_used[n_used] = used
                local mine = {}
                for _, u in ipairs(list) do
                    local key = unit_key(u)
                    local kind = kinds[key]
                    if kind == nil then
                        kind = { pool = {}, np = 0, stacks = {}, ns = 0, at = {}, }
                        kinds[key] = kind
                        n_kinds = n_kinds + 1
                        order[n_kinds] = kind
                    end
                    local st = mine[key]
                    if st == nil then
                        st = { n = 0, k = 0, units = {}, }
                        mine[key] = st
                        used.n = used.n + 1
                        used.stacks[used.n] = st
                        kind.ns = kind.ns + 1
                        kind.stacks[kind.ns] = st
                        kind.at[c * 65536 + s] = st
                    end
                    st.n = st.n + 1
                    kind.np = kind.np + 1
                    kind.pool[kind.np] = u
                end
            end
        end
    end
    for i = 1, n_kinds do
        local kind = order[i]
        local taken = {}
        -- First the units already in a slot that keeps some of their kind.
        for p = 1, kind.np do
            local u = kind.pool[p]
            local st = kind.at[u.c * 65536 + u.s]
            if st ~= nil and st.k < st.n then
                st.k = st.k + 1
                st.units[st.k] = u
                taken[u] = true
            end
        end
        -- Then the rest, in the plan's order.
        local p = 1
        for j = 1, kind.ns do
            local st = kind.stacks[j]
            while st.k < st.n do
                local u = kind.pool[p]
                p = p + 1
                if not taken[u] then
                    st.k = st.k + 1
                    st.units[st.k] = u
                end
            end
        end
    end
    for i = 1, n_used do
        local used = slots_used[i]
        local list = used.stacks[1].units
        for j = 2, used.n do append(list, used.stacks[j].units) end
        layout[used.c][used.s] = list
    end
    return layout
end

-- The state with the cabinet's last k main slots left out (opts.free): the plan sees the main slots 1..slots - k only.
local function without_last(state, k)
    local containers = {}
    for c, cont in ipairs(state.containers) do containers[c] = cont end
    local main = {}
    for key, v in pairs(state.containers[1]) do main[key] = v end
    main.slots = main.slots - k
    containers[1] = main
    return { containers = containers, units = state.units, blocked = state.blocked, }
end

-- One plan of a state, its units not yet assigned (settle does that). The walk below runs it again on its own result.
-- opts.free (the full plan only): the cabinet's last main slots to leave empty, at most all but one of them (one main
-- slot is always planned for use; a cabinet of one main slot frees none). The full plan is made as if they did
-- not exist, sending whole types down when the slots left cannot hold one stack of each type there (attempt_full),
-- into the containers once packing has made its room (place_down); when the containers below cannot take them, one
-- slot fewer is left free, the last slot last, down to none. The safe plan stays the last resort, with none free.
-- Returns reserved: how many of the last main slots the plan left out (k), and free: how many of those are empty in
-- the layout (a pinned unit, split_pinned, stays in its own slot even there).
local function plan_once(state, opts)
    local copies = {}
    for _, u in ipairs(state.units) do copies[u.pid] = (copies[u.pid] or 0) + 1 end
    local before = make_before(opts.order, copies)
    local work, pinned = split_pinned(state)
    if opts.main_only then
        local bins = attempt_main(work)
        local layout = identity(state)
        if bins == nil then return { layout = layout, mode = "none", } end
        local main = layout_of(work, bins, before)[1]
        for _, u in ipairs(pinned) do
            if u.c == 1 then
                main[u.s] = main[u.s] or {}
                main[u.s][#main[u.s] + 1] = u
            end
        end
        layout[1] = main
        return { layout = layout, mode = "main", }
    end
    local types = group_types(work.units)
    table.sort(types, function(a, b) return before(a.best, b.best) end)
    local main_n = state.containers[1].slots
    -- At most all but one of the cabinet's own slots: one stays in use (a 1-slot cabinet frees none).
    for k = math.min(opts.free or 0, math.max(main_n - 1, 0)), 0, -1 do
        local at = k > 0 and without_last(work, k) or work
        local bins, down = attempt_full(at, opts, types, k > 0)
        if bins ~= nil then
            local packed = opts.pack_small and pack_small(bins, types) or 0
            if place_down(bins, types, down) then
                local layout = with_pinned(layout_of(at, bins, before), pinned)
                local main, free = layout[1], 0
                for s = main_n - k + 1, main_n do
                    if main[s] == nil or #main[s] == 0 then free = free + 1 end
                end
                return { layout = layout, mode = "full", packed = packed, free = free, reserved = k, }
            end
        end
    end
    local bins = attempt_safe(work, opts, types)
    if bins == nil then return { layout = identity(state), mode = "none", packed = 0, free = 0, reserved = 0, } end
    return { layout = with_pinned(layout_of(work, bins, before), pinned), mode = "safe", packed = 0, free = 0,
        reserved = 0, }
end
M.plan_once = plan_once

-- The most plans one click makes while looking for a layout that repeats (see M.plan): measured once, with a cap of 20
-- over OG41's 6,000 random cabinets, packing on and off, the most any needed was 7 (recorded in OG41's comment); the
-- test itself walks 2,000 of them and allows 0.5% to reach no repeat. Most repeat within 2. The walk stops at the
-- first repeat, so only the rare cabinets make more plans.
M.MAX_PLANS = 8

-- A layout's signature: how many of each kind (unit_key of the unit as the cabinet holds it) each slot holds, slot by
-- slot; and how many slots it uses.
local function signature(state, layout)
    local parts, n, used = {}, 0, 0
    for c = 1, #state.containers do
        local slots = layout[c]
        if slots ~= nil then
            for s = 1, state.containers[c].slots do
                local list = slots[s]
                if list ~= nil and #list > 0 then
                    used = used + 1
                    local counts, keys, nk = {}, {}, 0
                    for _, u in ipairs(list) do
                        local key = unit_key(u.src or u)
                        if counts[key] == nil then
                            nk = nk + 1
                            keys[nk] = key
                            counts[key] = 0
                        end
                        counts[key] = counts[key] + 1
                    end
                    if nk > 1 then table.sort(keys) end
                    n = n + 1
                    parts[n] = c .. ":" .. s
                    for i = 1, nk do
                        n = n + 1
                        parts[n] = "=" .. keys[i] .. "*" .. counts[keys[i]]
                    end
                    n = n + 1
                    parts[n] = ";"
                end
            end
        end
    end
    return table.concat(parts), used
end

-- The state with every unit where layout puts it, as the cabinet would be read once it is carried out (reading
-- order, ids renumbered). Fresh unit tables (src: the cabinet's own unit), so planning it writes nothing on the
-- cabinet's units.
local function state_at(state, layout)
    local units, n = {}, 0
    for c = 1, #state.containers do
        local slots = layout[c]
        if slots ~= nil then
            for s = 1, state.containers[c].slots do
                local list = slots[s]
                if list ~= nil then
                    for _, u in ipairs(list) do
                        n = n + 1
                        local copy = {}
                        for k, v in pairs(u) do copy[k] = v end
                        copy.id, copy.c, copy.s, copy.src, copy.kept = n, c, s, u.src or u, nil
                        units[n] = copy
                    end
                end
            end
        end
    end
    return { containers = state.containers, units = units, }
end

-- The planner's plan of a cabinet is not always the plan of its own result (a tie can fall the other way once the
-- items have moved), so a second click would move items again. So the plan is run again on its own result, in memory,
-- until a layout repeats one already seen (by signature): a fixed point, or a cycle of layouts. The layout carried out
-- is the cycle's member using the fewest slots, then the smallest signature, a choice that depends only on the cycle,
-- so the next click walks the same cycle and chooses the same layout, moving nothing. With no repeat within
-- M.MAX_PLANS plans, the last plan is carried out and settled is false. The units are then assigned by settle.
-- Returns the plan as plan_once does, plus settled, plans (how many were made) and cycle (its length; 1: a fixed
-- point).
function M.plan(state, opts)
    local seen, plans = {}, {}
    local at = state
    local chosen
    local settled, n, cycle = false, 0, nil
    while true do
        n = n + 1
        local p = plan_once(at, opts)
        p.sig, p.used = signature(state, p.layout)
        local k = seen[p.sig]
        if k ~= nil then
            chosen = plans[k]
            for i = k + 1, n - 1 do
                local q = plans[i]
                if q.used < chosen.used or (q.used == chosen.used and q.sig < chosen.sig) then chosen = q end
            end
            settled, cycle = true, n - k
            break
        end
        plans[n] = p
        seen[p.sig] = n
        if n >= M.MAX_PLANS then
            chosen = p
            break
        end
        at = state_at(state, p.layout)
    end
    local layout = {}
    for c = 1, #state.containers do
        local out = {}
        local slots = chosen.layout[c]
        if slots ~= nil then
            for s, list in pairs(slots) do
                local own = {}
                for i, u in ipairs(list) do own[i] = u.src or u end
                out[s] = own
            end
        end
        layout[c] = out
    end
    return { layout = settle(state, layout), mode = chosen.mode, packed = chosen.packed, free = chosen.free,
        reserved = chosen.reserved, settled = settled, plans = n, cycle = cycle, }
end

-- Module state (reset on install / cl_reloadlua) -------------------------------------------------------------

local active = false
local logged_errors = {}
local settings = {} -- { enabled, keep, sort, pack, on_close, free, store } (LuaCs settings found), each may be nil
-- item ID -> { comp, layout, label, organize, sort, vanilla (game buttons), game_sort (the game's Sort, hidden), pushed }
local entries = {}
local eligible = {} -- prefab identifier -> whether its window gets the buttons (decided at CreateGUI)
local shown = nil -- whether the buttons are shown (the enabled setting as last seen)
local last_selected = nil -- ID of the controlled character's selected item, as last seen
local last_ctl = nil -- ID of the controlled character, as last seen
-- The open cabinet while OrganizeOnClose is on: { id, comp, ctl (the character's ID), sig (contents_signature) }.
local open_cab = nil
local last_order = nil
local checks = {} -- multiplayer clicks' checks: { at, st, blocking (clicks wait for it) }
local busy = false
local patched = false
local category_rank = {} -- prefab identifier -> rank in manifest.CATEGORIES (the count + 1 when in none)
local device_cache = {} -- inner container's prefab identifier -> { [slot] = true } its device slots
local texts_cache = nil

local function log_error_once(context, err)
    local msg = context .. ": " .. (tostring(err):match("^[^\r\n]*") or "")
    if logged_errors[msg] then return end
    logged_errors[msg] = true
    SBQ.log("organize error (logged once) in " .. msg)
end

local function try(context, fn)
    local ok, value = pcall(fn)
    if ok then return value end
    log_error_once(context, value)
    return nil
end

local function text(tag, fallback)
    return shared.text(try, tag, fallback)
end

local function get_texts()
    if texts_cache == nil then
        texts_cache = {
            organize = text("quartermaster.organize",
                "Organize: keep the best stack of each item here, put the extras in the containers in the bottom "
                .. "slots, and sort by [order]."),
            sort = text("quartermaster.organizesort",
                "Sort order: [order]. Click for the next order; sorts this cabinet again at once."),
            floor = text("quartermaster.organizefloor",
                "Organize: [count] items could not be put back and are on the floor. See the console (F3)."),
            orders = {},
        }
        for _, o in ipairs(M.ORDERS) do
            texts_cache.orders[o] = text("quartermaster.sortby." .. string.lower(o), string.lower(o))
        end
    end
    return texts_cache
end

-- The on-screen message when items are left on the floor (GUI.AddMessage(string, Color), GUI.cs:2647, as tablet.lua
-- says its messages), in GUIStyle.Red (GUIStyle.cs:273).
local function say_floor(count)
    if count <= 0 then return end
    pcall(function()
        local msg = get_texts().floor:gsub("%[count%]", tostring(count))
        GUI.AddMessage(msg, Color(245, 105, 105, 255))
    end)
end

local function with_order(s, order)
    local name = get_texts().orders[order] or order
    local at = s:find("[order]", 1, true)
    if at == nil then return s end
    return s:sub(1, at - 1) .. name .. s:sub(at + 7)
end

-- Settings ------------------------------------------------------------------------------------------------------

-- The setting, or nil and the lookup's error when it threw.
local function find_setting(kind, name)
    if not kind then return nil end
    local ok, found, setting = pcall(function()
        return ConfigService.TryGetConfig(kind, SBQ.Package, name)
    end)
    if ok and found == true and setting ~= nil then return setting end
    if not ok then return nil, (tostring(found):match("^[^\r\n]*") or "") end
    return nil
end

-- The settings (Config/Settings.xml); the ones not found use their defaults, said once in the console.
local function find_settings()
    if ConfigService == nil or SBQ.Package == nil then
        SBQ.log("organize settings not found (needs Lua For Barotrauma with mod settings); using the defaults.")
        return {}
    end
    -- The statics wrap ISettingBase<bool>, ISettingRangeBase<int> and ISettingList<string>
    -- (LuaScriptManagementService.cs:274-316); TryGetConfig matches the setting by `is T` (ConfigService.cs:643-668).
    -- A range or list setting is also an ISettingBase<int> / <string>, tried second.
    -- A lookup that throws is said with its error (the last one tried), not as a setting not found.
    local base = SettingBase or {}
    local found, missing = {}, {}
    local function look(key, name, first, second)
        local setting, err = find_setting(first, name)
        if setting == nil then
            local err2
            setting, err2 = find_setting(second, name)
            err = err2 or err
        end
        found[key] = setting
        if setting ~= nil then return end
        if err ~= nil then
            SBQ.log("reading the organize setting " .. name .. " failed (" .. err .. "); using the default.")
        else
            missing[#missing + 1] = name
        end
    end
    look("enabled", M.ENABLED_SETTING, base.Boolean, nil)
    look("keep", M.KEEP_SETTING, SettingRangeBase ~= nil and SettingRangeBase.Int32 or nil, base.Int32)
    look("sort", M.SORT_SETTING, SettingList ~= nil and SettingList.String or nil, base.String)
    look("pack", M.PACK_SETTING, base.Boolean, nil)
    look("on_close", M.ON_CLOSE_SETTING, base.Boolean, nil)
    look("free", M.FREE_SETTING, SettingRangeBase ~= nil and SettingRangeBase.Int32 or nil, base.Int32)
    look("store", M.STORE_SETTING, base.String, nil)
    if #missing > 0 then
        SBQ.log("organize setting not found: " .. table.concat(missing, ", ") .. "; using the default.")
    end
    return found
end

local function value_of(setting)
    return setting.Value
end

local function setting_value(setting, context)
    if setting == nil then return nil end
    local ok, value = pcall(value_of, setting)
    if ok then return value end
    log_error_once(context, value)
    return nil, false
end

local function is_enabled()
    return setting_value(settings.enabled, "reading " .. M.ENABLED_SETTING) ~= false
end

-- OrganizePackSmall: on unless the setting says off.
local function is_packing()
    return setting_value(settings.pack, "reading " .. M.PACK_SETTING) ~= false
end

-- OrganizeOnClose: off unless the setting says on.
local function is_on_close()
    return setting_value(settings.on_close, "reading " .. M.ON_CLOSE_SETTING) == true
end

-- OrganizeFreeSlots: 0 to M.MAX_FREE; a value it cannot read, or out of that range, is 0 (said once).
local function free_count()
    local value = setting_value(settings.free, "reading " .. M.FREE_SETTING)
    if value == nil then return 0 end
    local n = tonumber(value)
    if n == nil or n ~= math.floor(n) or n < 0 or n > M.MAX_FREE then
        log_error_once("reading " .. M.FREE_SETTING, "the value " .. tostring(value) .. " is not 0 to " .. M.MAX_FREE
            .. "; using 0")
        return 0
    end
    return n
end

local function keep_count()
    -- In parentheses: a failed read returns nil and false, and tonumber(nil, false) raises.
    local n = tonumber((setting_value(settings.keep, "reading " .. M.KEEP_SETTING))) or M.DEFAULT_KEEP
    n = math.floor(n)
    if n < 1 then return 1 end
    if n > M.MAX_KEEP then return M.MAX_KEEP end
    return n
end

local function order_index(order)
    for i, o in ipairs(M.ORDERS) do
        if o == order then return i end
    end
    return nil
end

-- The settings menu's order (OrganizeSort): the order of every cabinet whose sort-order button was never used.
local function current_order()
    local value = setting_value(settings.sort, "reading " .. M.SORT_SETTING)
    if type(value) == "string" and order_index(value) ~= nil then return value end
    return M.DEFAULT_ORDER
end

-- Sort order per cabinet. Client side only (the setting is each player's own). Each cabinet's choice is kept by a key
-- that lasts across rounds and saves, where entity IDs do not (they can be remapped on load): its sub's name
-- (Entity.Submarine, Entity.cs:85; Submarine.Info, Submarine.cs:140; SubmarineInfo.Name, SubmarineInfo.cs:120), its
-- prefab and its place in that sub rounded to whole units: Item.Position (Item.cs:1066, MapEntity.cs:457) less the sub's
-- HiddenSubPosition (Submarine.cs:144). Item.Position is not sub-local: on load every entity of a sub is moved by that
-- offset (Submarine.cs:2758), which depends on the level's height and on the subs loaded before it (Submarine.cs:2653-
-- 2662), so it changes from round to round; the difference does not. A cabinet moved in the sub editor is a new
-- cabinet (the default again); two subs of one name share the choice of a cabinet at the same place. A cabinet in no
-- sub keeps its choice until the round ends, by item ID. The choices are one hidden string setting
-- (OrganizeSortByCabinet, Type="string" ShowInMenus="false"), which LuaCs's ConfigService saves to
-- Data/Mods/Quartermaster/SettingsData.xml, outside the mod's folder: read once per load, written only when a choice
-- changes, at most MAX_CABINET_ORDERS entries (the least recently changed dropped). Its text: "1" (the format), then
-- ";<when changed>,<order>,<key>" per entry, the key's ";", "," and "%" (and anything but letters, digits, space,
-- ".", "_", "-") written %XX.
M.STORE_SETTING = "OrganizeSortByCabinet"
M.STORE_FORMAT = "1"
M.MAX_CABINET_ORDERS = 100
local stored = {} -- key -> { order, seq }
local stored_seq = 0
local session_orders = {} -- item ID -> order, for cabinets in no sub

local function escape_key_part(s)
    return (s:gsub("[^%w _%.%-]", function(ch) return string.format("%%%02X", ch:byte()) end))
end

-- A cabinet's key, or nil when it is in no sub.
local function cabinet_key(comp)
    local item = comp.Item
    local sub = item.Submarine
    if sub == nil then return nil end
    local info = sub.Info
    local name = info ~= nil and info.Name or nil
    if type(name) ~= "string" then return nil end
    local pos, hidden = item.Position, sub.HiddenSubPosition
    local x = math.floor(tonumber(pos.X) - tonumber(hidden.X) + 0.5)
    local y = math.floor(tonumber(pos.Y) - tonumber(hidden.Y) + 0.5)
    return escape_key_part(name) .. "/" .. escape_key_part(tostring(item.Prefab.Identifier)) .. "/" .. x .. "," .. y
end

-- The store's text read into stored. An entry that is not one this file writes is dropped and the others kept (said
-- once in the console: how many). A text that does not start with this file's format is left as it is: the store is
-- not written for this load (settings.store = nil), so the choices made now last until the Lua reloads (said once).
local function read_store()
    stored, stored_seq = {}, 0
    local text_value, readable = setting_value(settings.store, "reading " .. M.STORE_SETTING)
    -- Unreadable now but perhaps not at the next click, whose write would replace every saved order.
    if readable == false then settings.store = nil end
    if type(text_value) ~= "string" or text_value == "" then return end
    local format, rest = text_value:match("^(%d+)(.*)$")
    if format ~= M.STORE_FORMAT then
        SBQ.log("organize: the saved sort orders " .. (format ~= nil and "are from another version of the mod"
            or "could not be read") .. "; they are left as they are, every cabinet follows the default, and the "
            .. "choices made now last until the Lua reloads.")
        settings.store = nil
        return
    end
    local found, top, bad = {}, 0, 0
    -- Anything before the first entry is not one.
    if rest:match("^[^;]") then bad = bad + 1 end
    for entry in rest:gmatch(";([^;]*)") do
        local seq, order, key = entry:match("^(%d+),(%a+),([^,;]+,[^,;]+)$")
        if seq == nil or order_index(order) == nil then
            bad = bad + 1
        else
            seq = tonumber(seq)
            found[key] = { order = order, seq = seq, }
            if seq > top then top = seq end
        end
    end
    if bad > 0 then
        SBQ.log("organize: " .. bad .. " saved sort orders could not be read and were dropped; the others are kept.")
    end
    stored, stored_seq = found, top
end

local function store_text()
    local list = {}
    for key, e in pairs(stored) do list[#list + 1] = { key = key, order = e.order, seq = e.seq, } end
    table.sort(list, function(a, b) return a.seq < b.seq end)
    local parts = { M.STORE_FORMAT, }
    for _, e in ipairs(list) do parts[#parts + 1] = e.seq .. "," .. e.order .. "," .. e.key end
    return table.concat(parts, ";")
end

-- Writes the store and saves it (ISettingBase<T>.TrySetValue, ISettingBase.cs:48; ILuaConfigService.SaveConfigValue,
-- ILuaConfigService.cs:13); without the setting, or when it cannot be written, the choices last until the Lua reloads.
local function write_store()
    local setting = settings.store
    if setting == nil then return end
    local value = store_text()
    -- TrySetValue refuses a value equal to the current one (SettingEntry.TrySetValue): nothing to write then.
    local current, readable = setting_value(setting, "reading " .. M.STORE_SETTING)
    if readable == false then
        -- What is saved may be more than what this load knows: never written over unread.
        settings.store = nil
        return
    end
    if current == value then return end
    local ok, set = pcall(function() return setting.TrySetValue(value) end)
    if not ok or set ~= true then
        log_error_once("writing " .. M.STORE_SETTING .. " (the sort orders last until the Lua reloads)",
            ok and "the setting refused the value" or set)
        settings.store = nil
        return
    end
    -- SaveConfigValue saves, then returns a FluentResults Result (ConfigService.cs:555), a type LuaCs does not
    -- register, so handing it back to Lua may fail after the save with MoonSharp's "cannot convert clr type"
    -- (ClrToScriptConversions.cs:95-144): that one is not a failure.
    local saved, err = pcall(function() ConfigService.SaveConfigValue(setting) end)
    if not saved and not tostring(err):find("cannot convert clr type", 1, true) then
        log_error_once("saving " .. M.STORE_SETTING .. " (the sort orders last until the Lua reloads)", err)
    end
end

-- A cabinet's order: its own choice, else the settings menu's.
local function order_of(comp)
    local ok, key = pcall(cabinet_key, comp)
    if not ok then
        log_error_once("a cabinet's key", key)
        key = nil
    end
    local own
    if key ~= nil then
        own = stored[key] ~= nil and stored[key].order or nil
    else
        own = session_orders[comp.Item.ID]
    end
    if own ~= nil and order_index(own) ~= nil then return own end
    return current_order()
end
M.order_of = order_of

-- Sets a cabinet's order and saves the store (the least recently changed choices dropped past the cap).
local function set_cabinet_order(comp, order)
    local ok, key = pcall(cabinet_key, comp)
    if not ok or key == nil then
        session_orders[comp.Item.ID] = order
        return
    end
    stored_seq = stored_seq + 1
    stored[key] = { order = order, seq = stored_seq, }
    local n = 0
    for _ in pairs(stored) do n = n + 1 end
    while n > M.MAX_CABINET_ORDERS do
        local oldest, oldest_seq = nil, nil
        for k, e in pairs(stored) do
            if oldest_seq == nil or e.seq < oldest_seq then oldest, oldest_seq = k, e.seq end
        end
        stored[oldest] = nil
        n = n - 1
    end
    write_store()
end

-- Reading the cabinet (game side) ------------------------------------------------------------------------------

local controlled = shared.controlled_character

local function can_access(ctl, inv)
    return ctl.CanAccessInventory(inv) == true
end

-- Whether a container's window gets the buttons: it has sub slots (ItemContainer.Capacity counts them,
-- MainContainerCapacity does not; ItemContainer.cs:188-205) and one of them takes mobile containers
-- (AllSubContainableItems, ItemContainer.cs:402; RelatedItem.JoinedIdentifiers, RelatedItem.cs:163). Kept per prefab.
local function is_eligible(comp)
    local pid = tostring(comp.Item.Prefab.Identifier)
    local known = eligible[pid]
    if known ~= nil then return known end
    local yes = false
    if comp.Capacity > comp.MainContainerCapacity then
        for related in iter_clr(comp.AllSubContainableItems) do
            for word in tostring(related.JoinedIdentifiers):gmatch("[^,%s]+") do
                if string.lower(word) == M.MOBILE_TAG then yes = true end
            end
        end
    end
    eligible[pid] = yes
    return yes
end

local function cat_rank(prefab, pid)
    local rank = category_rank[pid]
    if rank ~= nil then return rank end
    rank = #manifest.CATEGORIES + 1
    local ok, set = pcall(manifest.category_set, prefab.Category)
    if ok then
        for i, c in ipairs(manifest.CATEGORIES) do
            if set[c.flag] then
                rank = i
                break
            end
        end
    end
    category_rank[pid] = rank
    return rank
end

local function read_unit(st, item, c, s)
    local prefab = item.Prefab
    local pid = tostring(prefab.Identifier)
    local full = item.IsFullCondition == true
    local condition = tonumber(item.Condition) or 0
    local cls, pct = "full", 100
    if not full then
        if math.abs(condition) < M.EMPTY_EPSILON then
            cls, pct = "empty", 0
        else
            cls, pct = "partial", tonumber(item.ConditionPercentage) or 0
        end
    end
    local quality = tonumber(item.Quality) or 0
    local u = {
        id = #st.units + 1,
        item = item,
        pid = pid,
        lname = string.lower(shared.localized_value(item.Name)),
        cat = cat_rank(prefab, pid),
        quality = quality,
        cls = cls,
        pct = pct,
        c = c,
        s = s,
    }
    st.units[#st.units + 1] = u
    st.prefabs[pid] = prefab
end

-- How many of a type slot i of inv takes, the items in it aside (ItemInventory.HowManyCanBePut, ItemInventory.cs:
-- 153-168: the container's slot rule and stack size, and the item's own stack size in that inventory).
local function how_many(inv, prefab, i)
    return tonumber(inv.HowManyCanBePut(prefab, i, nil, true)) or 0
end

-- Each container's limit per type and slot. The slots before MainContainerCapacity share one rule
-- (ItemContainer.cs:1103), so the first is asked for all of them; each sub slot is asked on its own. A device slot
-- takes nothing.
local function read_limits(st)
    for _, cont in ipairs(st.containers) do
        for pid, prefab in pairs(st.prefabs) do
            local per = {}
            local shared_n = math.min(cont.uniform, cont.slots)
            local first = nil
            for s = 1, cont.slots do
                if cont.device[s] then
                    per[s] = 0
                elseif s <= shared_n then
                    if first == nil then first = how_many(cont.inv, prefab, 0) end
                    per[s] = first
                else
                    per[s] = how_many(cont.inv, prefab, s - 1)
                end
            end
            cont.limit[pid] = per
        end
    end
end

local function has_effects(related_items)
    for related in iter_clr(related_items) do
        if related ~= nil then
            for effect in iter_clr(related.StatusEffects) do
                if effect ~= nil then return true end
            end
        end
    end
    return false
end

-- An inner container's device slots: slots that feed the item rather than store (a scooter's battery, a transport
-- case's battery). Organize reads nothing in them and puts nothing there. A slot is one when it is the container's
-- ContainedStateIndicatorSlot (ItemContainer.cs:167; an inventory index, main slots first: GetContainedIndicatorState
-- reads Inventory.GetItemsAt(slot), ItemContainer.cs:821-826). A container any of whose Containables carries status
-- effects (RelatedItem.StatusEffects, RelatedItem.cs:48), main (ContainableItems, ItemContainer.cs:400) or sub
-- (AllSubContainableItems, ItemContainer.cs:402), is a device as a whole: every slot is a device slot (a transport
-- case's battery drains while an artifact is inside). Kept per prefab.
local function device_slots(holder, container, cap)
    local pid = tostring(holder.Prefab.Identifier)
    local known = device_cache[pid]
    if known ~= nil then return known end
    local set = {}
    if container ~= nil then
        local ind = tonumber(container.ContainedStateIndicatorSlot) or -1
        if ind >= 0 and ind < cap then set[ind + 1] = true end
        if has_effects(container.ContainableItems) or has_effects(container.AllSubContainableItems) then
            for s = 1, cap do set[s] = true end
        end
    end
    device_cache[pid] = set
    return set
end

-- The items of slot s (1-based) of inv, copied: GetItemsAt is the slot's own list (Inventory.cs:2500-2507).
local function items_at(inv, s)
    local list = {}
    for it in iter_clr(inv.GetItemsAt(s - 1)) do
        if it ~= nil then list[#list + 1] = it end
    end
    return list
end

-- The cabinet as the planner reads it, plus the game objects the click needs: containers[c].inv, units[i].item.
-- Inner containers the character cannot use are left out, and so are the items in their device slots. The sort-order
-- button reads the inner containers too, so Quantity counts the copies Organize counts.
local function read_state(comp, ctl)
    local inv = comp.Inventory
    local main_n = comp.MainContainerCapacity
    local st = {
        containers = { { inv = inv, slots = main_n, uniform = main_n, limit = {}, owner_id = comp.Item.ID,
            device = {}, }, },
        units = {},
        prefabs = {},
    }
    for s = main_n, inv.Capacity - 1 do
        local holder = inv.GetItemAt(s)
        local own = holder ~= nil and holder.OwnInventory or nil
        if own ~= nil and can_access(ctl, own) then
            local container = own.Container
            local cap = own.Capacity
            st.containers[#st.containers + 1] = {
                inv = own,
                slots = cap,
                uniform = container ~= nil and container.MainContainerCapacity or 0,
                limit = {},
                owner_id = holder.ID,
                device = device_slots(holder, container, cap),
            }
        end
    end
    for c, cont in ipairs(st.containers) do
        for s = 1, cont.slots do
            if not cont.device[s] then
                for _, it in ipairs(items_at(cont.inv, s)) do read_unit(st, it, c, s) end
            end
        end
    end
    read_limits(st)
    return st
end

-- What the cabinet holds where, as text (OrganizeOnClose): the item IDs in each slot of the cabinet, then of the
-- inventory of each item in its sub slots, slot by slot, so an item added, removed or moved to another slot changes it.
-- Within a slot the IDs are sorted: the game reorders a stack when a copy taken off is put back (ItemSlot.Add inserts
-- by condition, Inventory.cs:406-413), and that is no change. Taken when the cabinet opens, after a click on it and
-- when it closes; never per frame.
local function contents_signature(comp)
    local parts, n = {}, 0
    local function add(inv)
        n = n + 1
        parts[n] = "#"
        for s = 0, inv.Capacity - 1 do
            n = n + 1
            parts[n] = ";"
            local ids, k = {}, 0
            for it in iter_clr(inv.GetItemsAt(s)) do
                if it ~= nil then
                    k = k + 1
                    ids[k] = it.ID
                end
            end
            if k > 1 then table.sort(ids) end
            for i = 1, k do
                n = n + 1
                parts[n] = ids[i] .. ","
            end
        end
    end
    local inv = comp.Inventory
    add(inv)
    for s = comp.MainContainerCapacity, inv.Capacity - 1 do
        local holder = inv.GetItemAt(s)
        local own = holder ~= nil and holder.OwnInventory or nil
        if own ~= nil then add(own) end
    end
    return table.concat(parts)
end
M.contents_signature = contents_signature

-- Carrying out a plan (game side) ------------------------------------------------------------------------------

-- Inventory.TryPutItem's slot overload (Inventory.cs:2693; ItemInventory.cs:219), every argument given: into slot i
-- (0-based), no swapping or combining, no user, no network event, condition checked, on-inserted effects as the
-- game's own Sort runs them (ItemContainer.cs:747). (Not the any-slot overload: it could fill a device slot.)
local function put_at(inv, item, i)
    return inv.TryPutItem(item, i, false, false, nil, false, false, true, false, false) == true
end

-- Takes an item out of its slot as the game's own Sort does (ItemContainer.cs:719): no event, position kept.
local function lift(item)
    item.Drop(nil, false, false, false)
end

-- The container index an item is in now, or nil when it is in none of the click's containers.
local function where(st, item)
    local parent = item.ParentInventory
    if parent == nil then return nil end
    local owner = parent.Owner
    local id = owner ~= nil and owner.ID or nil
    for c, cont in ipairs(st.containers) do
        if cont.owner_id == id then return c end
    end
    return nil
end

-- A unit whose put failed: any slot of the cabinet that takes it, then of each inner container, its own slot among
-- them (never a device slot).
local function place_anywhere(st, u)
    for _, cont in ipairs(st.containers) do
        for s = 1, cont.slots do
            if not cont.device[s] and put_at(cont.inv, u.item, s - 1) then return true end
        end
    end
    return false
end

local function touch(st, c)
    if c ~= nil then st.touched[c] = true end
end

-- Every moved item back where it was (the last resort when one is still out after its fallbacks). An item it cannot
-- put back is marked floor_said: the caller says it on screen, and the later checks do not say it again.
local function restore(st, moving)
    for _, u in ipairs(moving) do
        if u.item.ParentInventory ~= nil then pcall(lift, u.item) end
    end
    local lost = 0
    for _, u in ipairs(moving) do
        local ok, done = pcall(function()
            return put_at(st.containers[u.c].inv, u.item, u.s - 1) or place_anywhere(st, u)
        end)
        if not (ok and done) then
            lost = lost + 1
            u.floor_said = true
        end
        touch(st, where(st, u.item))
    end
    return lost
end

-- Moves the units the plan moves; returns how many moved, how many are left out (0 unless the game refused even
-- the way back) and how many went to another free slot than planned.
local function execute(st, plan)
    local moving = {}
    for c, slots in pairs(plan.layout) do
        for s, units in pairs(slots) do
            for _, u in ipairs(units) do
                if u.c ~= c or u.s ~= s then
                    u.tc, u.ts = c, s
                    moving[#moving + 1] = u
                end
            end
        end
    end
    table.sort(moving, function(a, b)
        if a.tc ~= b.tc then return a.tc < b.tc end
        if a.ts ~= b.ts then return a.ts < b.ts end
        return a.id < b.id
    end)
    st.touched = {}
    st.moving = moving
    if #moving == 0 then return 0, 0, 0 end
    for _, u in ipairs(moving) do
        touch(st, u.c)
        u.lifted = true
        lift(u.item)
    end
    local failed = {}
    for _, u in ipairs(moving) do
        if put_at(st.containers[u.tc].inv, u.item, u.ts - 1) then
            touch(st, u.tc)
        else
            failed[#failed + 1] = u
        end
    end
    local elsewhere = 0
    for _, u in ipairs(failed) do
        if place_anywhere(st, u) then elsewhere = elsewhere + 1 end
        touch(st, where(st, u.item))
    end
    local out = 0
    for _, u in ipairs(st.units) do
        if where(st, u.item) == nil then out = out + 1 end
    end
    if out > 0 then
        SBQ.log("organize: " .. out .. " items found no slot; putting everything moved back where it was.")
        local lost = restore(st, moving)
        if lost > 0 then
            SBQ.log("organize: " .. lost .. " items could not be put back and are on the floor.")
            say_floor(lost)
        end
        return #moving, lost, 0
    end
    return #moving, 0, elsewhere
end

-- The click's inventories that changed get a network event each, the inner containers first (in single player the
-- game's CreateNetworkEvent does nothing, Inventory.cs:3088-3093).
local function send_events(st)
    for c = #st.containers, 1, -1 do
        if st.touched[c] then st.containers[c].inv.CreateNetworkEvent() end
    end
end

-- After a failure part way: every lifted item still out goes back (its own slot, else any free slot); the ones that
-- cannot are counted, logged and said on screen. Returns whether anything was lifted (multiplayer then checks the
-- floor as after a click).
local function rescue(st)
    if st == nil or st.moving == nil then return false end
    local lifted, lost = false, 0
    for _, u in ipairs(st.moving) do
        if u.lifted then
            lifted = true
            local ok, back = pcall(function()
                if u.item.ParentInventory == nil and u.item.Removed ~= true then
                    if not put_at(st.containers[u.c].inv, u.item, u.s - 1) and not place_anywhere(st, u) then
                        return false
                    end
                end
                touch(st, where(st, u.item))
                return true
            end)
            if not (ok and back) then
                lost = lost + 1
                u.floor_said = true
            end
        end
    end
    pcall(send_events, st)
    if lost > 0 then
        SBQ.log("organize: after the error " .. lost .. " items could not be put back and are on the floor.")
        say_floor(lost)
    end
    return lifted
end

-- Multiplayer: the server applies each inventory's event on its own, dropping to the floor an item missing from
-- the one it reads first (an item moved both ways in one click may pass through the floor there). CHECK_DELAY
-- and LATE_CHECK_DELAY later, any item the click moved found on the floor is put back (its planned slot, else any
-- free slot) and logged; an item the click left in place is not (the player may have dropped it). An item still on the
-- floor is said on screen once only (floor_said), however many checks find it.
local function run_check(st)
    st.touched = {}
    local back, lost, new_lost = 0, 0, 0
    for _, u in ipairs(st.units) do
        local item = u.item
        -- Each item on its own: one that throws counts as lost, and the others' events are still sent.
        local ok, put = pcall(function()
            if u.tc == nil or item.Removed == true or item.ParentInventory ~= nil then return nil end
            if put_at(st.containers[u.tc].inv, item, u.ts - 1) or place_anywhere(st, u) then
                touch(st, where(st, item))
                return true
            end
            return false
        end)
        if not ok then log_error_once("the check after the click", put) end
        if put == true then
            back = back + 1
        elseif not ok or put == false then
            lost = lost + 1
            if not u.floor_said then
                u.floor_said = true
                new_lost = new_lost + 1
            end
        end
    end
    if back + lost > 0 then
        -- As in rescue: a send that throws is logged once, and the floor is still said.
        local sent, err = pcall(send_events, st)
        if not sent then log_error_once("the check after the click", err) end
        SBQ.log("organize: " .. back .. " items the server left on the floor were put back"
            .. (lost > 0 and ("; " .. lost .. " could not be and are on the floor") or "") .. ".")
        say_floor(new_lost)
    end
end

-- Runs every pending multiplayer check now (M.stop: the Lua stopping or reloading would drop them). A drop the server
-- has already applied is put back and said; one that reaches the client after the Lua stopped is not. Checks run
-- before their time are counted in one console line.
local function run_pending_checks()
    local pending = checks or {}
    checks = {}
    local now = get_time()
    local early = 0
    for _, check in ipairs(pending) do
        if check.at > now then early = early + 1 end
        local ok, err = pcall(run_check, check.st)
        if not ok then log_error_once("the check after the click", err) end
    end
    if early > 0 then
        SBQ.log("organize: the Lua stopped, so " .. early .. " floor checks ran before their time; an item the server "
            .. "drops after this is not put back.")
    end
end

-- Multiplayer: the two checks of a click that moved items (run_check).
local function schedule_checks(st)
    if Game == nil or Game.IsMultiplayer ~= true then return end
    local now = get_time()
    checks[#checks + 1] = { at = now + M.CHECK_DELAY, st = st, blocking = true, }
    checks[#checks + 1] = { at = now + M.LATE_CHECK_DELAY, st = st, blocking = false, }
end

-- Whether a multiplayer click's first check is still to come (clicks wait for it).
local function blocked()
    for _, check in ipairs(checks) do
        if check.blocking then return true end
    end
    return false
end

-- One click: Organize (main_only false) or the sort-order button's sort (main_only true). Does nothing while a
-- multiplayer click's first check is pending, without a controlled character, or when it cannot use the cabinet.
-- on_close: OrganizeOnClose runs it (its console line says so). Organize leaves the last OrganizeFreeSlots main slots
-- empty (as many as the containers below leave room for, and never every main slot; the line says when fewer).
local function click(comp, main_only, on_close)
    if busy or blocked() or not active then return end
    local ctl = controlled()
    if ctl == nil or not can_access(ctl, comp.Inventory) then return end
    busy = true
    local started = M.clock()
    local st = nil
    local ok, err = pcall(function()
        st = read_state(comp, ctl)
        local free = not main_only and free_count() or 0
        local plan = M.plan(st, { keep = keep_count(), order = order_of(comp), main_only = main_only,
            pack_small = not main_only and is_packing(), free = free, })
        local moved, out, elsewhere = execute(st, plan)
        send_events(st)
        if moved > 0 then schedule_checks(st) end
        SBQ.log(string.format("organize%s: %d items, %d moved (%s plan)%s%s%s%s, %.1f ms", on_close and " on close" or "",
            #st.units, moved, plan.mode,
            (plan.packed or 0) > 0 and (", " .. plan.packed .. " small stacks into the containers") or "",
            (plan.free or 0) < free and (", " .. (plan.free or 0) .. " of " .. free .. " slots left free") or "",
            elsewhere > 0 and (", " .. elsewhere .. " in another free slot") or "",
            out > 0 and (", " .. out .. " left out") or "", (M.clock() - started) * 1000)
            .. (plan.settled == false and ", not settled (a later click may move more)" or ""))
    end)
    busy = false
    if not ok then
        log_error_once(main_only and "sort" or "organize", err)
        if rescue(st) then pcall(schedule_checks, st) end
    end
    -- The open cabinet's contents as this click left them: closing it now organizes nothing more. After a click that
    -- failed the note made before stays, so closing still organizes what changed.
    local cab = open_cab
    if ok and cab ~= nil and cab.id == comp.Item.ID then
        local signed, sig = pcall(contents_signature, comp)
        if signed then
            cab.sig = sig
        else
            open_cab = nil
            log_error_once("organize on close", sig)
        end
    end
end

-- The buttons -----------------------------------------------------------------------------------------------------

-- The window's top bar (ItemContainer.CreateGUI, ItemContainer.cs:411-575): the content frame among the GuiFrame's
-- children (after the drag handle ReloadGuiFrame adds), its label, the button row and the inventory's area (a
-- GUICustomComponent), all locals there, found by type.
local function find_bar(comp)
    local frame = comp.GuiFrame
    if frame == nil then return nil end
    for child in iter_clr(frame.Children) do
        if child ~= nil and LuaUserData.IsTargetType(child, "Barotrauma.GUIFrame") then
            local layout, label, custom = nil, nil, nil
            for part in iter_clr(child.Children) do
                if part ~= nil then
                    if layout == nil and LuaUserData.IsTargetType(part, "Barotrauma.GUILayoutGroup") then
                        layout = part
                    elseif label == nil and LuaUserData.IsTargetType(part, "Barotrauma.GUITextBlock") then
                        label = part
                    elseif custom == nil and LuaUserData.IsTargetType(part, "Barotrauma.GUICustomComponent") then
                        custom = part
                    end
                end
            end
            if layout ~= nil then
                return { frame = frame, content = child, layout = layout, label = label, custom = custom, }
            end
        end
    end
    return nil
end

local function is_mine(child)
    return child ~= nil and (child.UserData == M.ORGANIZE_TAG or child.UserData == M.SORT_TAG)
end

-- Removes this mod's buttons (from any load) from a button row; returns how many it removed and how many are left.
local function remove_mine(layout)
    local mine, left = {}, 0
    for child in iter_clr(layout.Children) do
        if is_mine(child) then mine[#mine + 1] = child elseif child ~= nil then left = left + 1 end
    end
    for _, child in ipairs(mine) do layout.RemoveChild(child) end
    return #mine, left
end

local function longest_word_width(block)
    local font = block.Font
    local widest = 0
    local value = shared.localized_value(block.Text ~= nil and block.Text.SanitizedValue or "")
    for word in value:gmatch("%S+") do
        local w = font.MeasureString(make_raw_lstring(word)).X
        if w > widest then widest = w end
    end
    return widest
end

-- The label's share of the content frame's height, as CreateGUI's GetLabelAreaRelativeHeight works it out
-- (ItemContainer.cs:566-575).
local function label_area(entry)
    local content_h = math.max(entry.content.Rect.Height, 1)
    local rect = entry.label.RectTransform
    local y = rect.RelativeSize.Y + rect.AbsoluteOffset.Y / content_h
    if entry.type_block ~= nil then y = y + entry.type_block.Rect.Height / content_h end
    return y
end

-- A label moved below the bar: CreateGUI's follow-up (ItemContainer.cs:541-564) done again, so it does not overlap the
-- slots: the inventory's area shrinks to what the label leaves (at least half), and the window grows when the label
-- takes more than half. What it changed is kept to be undone.
local function relayout_for_label(entry)
    local custom = entry.custom
    if custom == nil or entry.content == nil or entry.frame == nil then return end
    local frame, content = entry.frame, entry.content
    local frame_rt = frame.RectTransform
    entry.saved = {
        min = frame_rt.MinSize, max = frame_rt.MaxSize,
        w = frame.Rect.Width, h = frame.Rect.Height,
        cw = content.Rect.Width, ch = content.Rect.Height,
        rel = custom.RectTransform.RelativeSize,
    }
    local h = label_area(entry)
    if h > 0.5 then
        local grown = math.floor(frame.Rect.Height + 2 * (h - 0.5) * content.Rect.Height)
        local max = frame_rt.MaxSize
        if grown > max.Y then frame_rt.MaxSize = Point(max.X, grown) end
        local min = frame_rt.MinSize
        frame_rt.MinSize = Point(min.X, math.max(min.Y, grown))
        frame_rt.Resize(Point(frame.Rect.Width, grown), true)
        local margin = GUI.Style.ItemFrameMargin
        content.RectTransform.Resize(Point(frame.Rect.Width - margin.X, frame.Rect.Height - margin.Y), true)
        entry.label.CalculateHeightFromText()
        if entry.type_block ~= nil then entry.type_block.CalculateHeightFromText() end
        h = label_area(entry)
    end
    custom.RectTransform.RelativeSize = Vector2(1, math.max(1 - h, 0.5))
end

local function undo_relayout(entry)
    local saved = entry.saved
    if saved == nil then return end
    entry.saved = nil
    local frame_rt = entry.frame.RectTransform
    frame_rt.MinSize = saved.min
    frame_rt.MaxSize = saved.max
    frame_rt.Resize(Point(saved.w, saved.h), true)
    entry.content.RectTransform.Resize(Point(saved.cw, saved.ch), true)
    entry.custom.RectTransform.RelativeSize = saved.rel
    entry.label.CalculateHeightFromText()
    if entry.type_block ~= nil then entry.type_block.CalculateHeightFromText() end
end

-- The label beside n buttons, as CreateGUI sizes it (ItemContainer.cs:526-540): narrowed to leave room for them
-- when its text fits on one line, else moved below the bar (and the window laid out again for it). A label the game
-- already moved below is left alone.
local function fit_label(entry, n)
    local label = entry.label
    if label == nil then return end
    local rect = label.RectTransform
    if rect.AbsoluteOffset.Y > 0 then return end
    local type_block = nil
    for part in iter_clr(label.Children) do
        if part ~= nil and LuaUserData.IsTargetType(part, "Barotrauma.GUITextBlock") then type_block = part end
    end
    entry.type_block = type_block
    if n <= 0 then
        rect.MaxSize = Point(INT_MAX, INT_MAX)
        return
    end
    local bar_height = GUI.Style.ItemFrameTopBarHeight
    local width = label.Parent.Rect.Width - n * bar_height
    local pad = label.Padding
    local fits = not shared.localized_value(label.WrappedText):find("\n", 1, true)
        and label.TextSize.X + pad.X + pad.Z < width
    if fits and type_block ~= nil then
        local tpad = type_block.Padding
        fits = longest_word_width(type_block) + tpad.X + tpad.Z < width
    end
    if fits then
        rect.MaxSize = Point(width, INT_MAX)
    else
        rect.AbsoluteOffset = Point(0, bar_height)
        entry.pushed = true
    end
    if type_block ~= nil then type_block.CalculateHeightFromText() end
    if entry.pushed then relayout_for_label(entry) end
end

-- The label back as the game left it with n buttons.
local function unfit_label(entry, n)
    if entry.label == nil then return end
    if entry.pushed then
        entry.label.RectTransform.AbsoluteOffset = Point(0, 0)
        entry.pushed = false
        undo_relayout(entry)
    end
    fit_label(entry, n)
end

local function set_tooltips(entry, order)
    local texts = get_texts()
    entry.organize.ToolTip = make_rich_string(with_order(texts.organize, order), false)
    entry.sort.ToolTip = make_rich_string(with_order(texts.sort, order), false)
end

-- Entries whose item is gone (removed during the round, or unloaded at its end) are dropped.
local function prune_entries()
    for id, entry in pairs(entries) do
        local ok, removed = pcall(function() return entry.comp.Item.Removed end)
        if not ok or removed == true then entries[id] = nil end
    end
end

-- Every entry's tooltips, each with its cabinet's order (the settings menu's order changed: the cabinets that follow
-- it).
local function refresh_tooltips()
    last_order = current_order()
    prune_entries()
    for _, entry in pairs(entries) do
        pcall(function() set_tooltips(entry, order_of(entry.comp)) end)
    end
end

-- The sort-order button: this cabinet's next order, saved, and its main slots sorted by it at once. Does nothing when
-- a click would not run (see click).
local function next_order(comp)
    if busy or blocked() or not active then return end
    local ctl = controlled()
    if ctl == nil or not can_access(ctl, comp.Inventory) then return end
    local i = order_index(order_of(comp)) or 1
    local order = M.ORDERS[i % #M.ORDERS + 1]
    set_cabinet_order(comp, order)
    -- Every tooltip: a choice dropped past the cap is another cabinet's default again.
    refresh_tooltips()
    click(comp, true)
end

local function make_button(layout, tag, style, on_click)
    local rect = GUI.RectTransform(Vector2(1, 1), layout.RectTransform, GUI.Anchor.TopLeft)
    -- The setter recalculates the size (RectTransform.cs:395-408); a number converts to the enum.
    rect.ScaleBasis = M.SCALE_SMALLEST
    local button = GUI.Button(rect, make_raw_lstring(""), GUI.Alignment.Center, style)
    button.UserData = tag
    button.OnClicked = function()
        local ok, err = pcall(on_click)
        if not ok then log_error_once(tag, err) end
        return true
    end
    return button
end

-- A button's style name (GUIComponent.Style, GUIComponent.cs:169: a GUIComponentStyle, whose Name is its element's
-- in the style file, GUIComponentStyle.cs:58, 95), or nil when it cannot be read.
local function style_name(child)
    local ok, name = pcall(function()
        local style = child.Style
        return style ~= nil and style.Name or nil
    end)
    if ok and type(name) == "string" then return name end
    return nil
end

-- The game's Sort button on comp's bar, or nil when it cannot be told for certain. CreateGUI adds it first, when
-- ShowSortButton is on and the inventory has more than one slot, then Merge when ShowMergeButton is on, then the
-- container-tags button at most when ShowContainerType is on (ItemContainer.cs:484-525). So the bar's first button not
-- this mod's is Sort when the game's buttons are as many as those flags give, it is a GUIButton with no UserData (the
-- game sets none), and its style is the game's sort style (the game's Sort always has it). A style that cannot be read
-- is not for certain Sort: nil, and true second when every other check passed (the caller says so once). The flags
-- are only read: they come from the item's prefab and CreateGUI reads them on every rebuild, so writing them would
-- change the game's own bar for that item.
local function find_game_sort(comp, layout)
    if comp.ShowSortButton ~= true or comp.Inventory.Capacity <= 1 then return nil end
    local first, n = nil, 0
    for child in iter_clr(layout.Children) do
        if child ~= nil and not is_mine(child) then
            n = n + 1
            if first == nil then first = child end
        end
    end
    local least = 1 + (comp.ShowMergeButton == true and 1 or 0)
    local most = least + (comp.ShowContainerType == true and 1 or 0)
    if first == nil or n < least or n > most then return nil end
    if not LuaUserData.IsTargetType(first, "Barotrauma.GUIButton") or first.UserData ~= nil then return nil end
    local name = style_name(first)
    if name == nil then return nil, true end
    if string.lower(name) ~= string.lower(M.GAME_SORT_STYLE) then return nil end
    return first
end

-- The game's Sort button shown again in its place.
local function show_game_sort(entry)
    local button = entry.game_sort
    if button == nil then return end
    button.IgnoreLayoutGroups = false
    button.Visible = true
end

-- Adds the two buttons to comp's bar (removing any this mod left there before) and narrows the label for them. Where
-- the game's Sort button is found, it is hidden and the sort-order button takes its place and style.
local function add_buttons(comp)
    local bar = find_bar(comp)
    if bar == nil then return end
    local id = comp.Item.ID
    local old = entries[id]
    local removed, vanilla = remove_mine(bar.layout)
    local same = removed > 0 and old ~= nil
    local found, game_sort, no_style = pcall(find_game_sort, comp, bar.layout)
    if not found then
        log_error_once("finding the game's Sort button", game_sort)
        game_sort = nil
    elseif no_style and not logged_errors[M.NO_STYLE_LINE] then
        logged_errors[M.NO_STYLE_LINE] = true
        SBQ.log(M.NO_STYLE_LINE)
    end
    if same and old.game_sort ~= game_sort then show_game_sort(old) end
    -- Sort found on one add and not on the other: the label is sized again, as a first add on this bar would.
    local flipped = same and (old.game_sort ~= nil) ~= (game_sort ~= nil)
    local entry = { comp = comp, frame = bar.frame, content = bar.content, layout = bar.layout, label = bar.label,
        custom = bar.custom, vanilla = vanilla, pushed = same and old.pushed or false,
        saved = same and old.saved or nil, type_block = same and old.type_block or nil, game_sort = game_sort, }
    entry.organize = make_button(bar.layout, M.ORGANIZE_TAG, M.ORGANIZE_STYLE, function() click(comp, false) end)
    entry.sort = make_button(bar.layout, M.SORT_TAG, game_sort ~= nil and M.GAME_SORT_STYLE or M.SORT_STYLE,
        function() next_order(comp) end)
    entries[id] = entry
    if game_sort ~= nil then
        local at = bar.layout.RectTransform.GetChildIndex(game_sort.RectTransform)
        entry.sort.RectTransform.RepositionChildInHierarchy(at)
        game_sort.Visible = false
        game_sort.IgnoreLayoutGroups = true
    end
    -- A bar that had them already has its label sized for them: the game's buttons that show and the two. When Sort
    -- flipped, the label goes back as the game left it (unfit_label undoes a move below, with what saved holds) and is
    -- sized for the buttons that now show.
    local shown_n = vanilla + (game_sort ~= nil and 1 or 2)
    if removed == 0 then
        fit_label(entry, shown_n)
    elseif flipped then
        unfit_label(entry, vanilla)
        fit_label(entry, shown_n)
    end
    bar.layout.Recalculate()
    set_tooltips(entry, order_of(comp))
end

local function remove_entry(entry)
    local removed = remove_mine(entry.layout)
    show_game_sort(entry)
    if removed > 0 then unfit_label(entry, entry.vanilla) end
    entry.layout.Recalculate()
end

-- Every bar's buttons removed (the setting turned off, or the Lua stopping).
local function remove_all()
    for id, entry in pairs(entries) do
        try("removing the buttons", function() remove_entry(entry) end)
        entries[id] = nil
    end
end

local function ensure(comp)
    if comp == nil or comp.GuiFrame == nil or not is_eligible(comp) then return end
    add_buttons(comp)
end

-- ItemContainer.CreateGUI (after): built at the item's creation, and again when the game rebuilds the window
-- (RefreshGUIIfOutdated, ItemContainer.cs:683-706; a resolution change, ItemComponent.OnResolutionChanged).
local function on_create_gui(comp)
    if not active or not shown then return end
    ensure(comp)
end

-- The controlled character's open container: the window it shows gets the buttons (bars built before the mod
-- loaded, or a rebuild the patch missed). Returns its ID, its ItemContainer and the character's ID.
local function selected_container()
    local ctl = controlled()
    if ctl == nil then return nil, nil, nil end
    local ctl_id = ctl.ID
    local sel = ctl.SelectedItem
    if sel == nil then return nil, nil, ctl_id end
    local own = sel.OwnInventory
    return sel.ID, own ~= nil and own.Container or nil, ctl_id
end

-- OrganizeOnClose: the cabinet that was open is no longer the selected item. Organize runs on it as its button would,
-- when its contents changed while it was open, the setting is still on, and a click would run now with the same
-- character; else nothing, and nothing is kept for later.
local function close_cabinet(cab)
    if not is_on_close() or busy or blocked() or not active then return end
    local ctl = controlled()
    if ctl == nil or ctl.ID ~= cab.ctl then return end
    local comp = cab.comp
    if comp.Item.Removed == true or not can_access(ctl, comp.Inventory) then return end
    if contents_signature(comp) == cab.sig then return end
    click(comp, false, true)
end

-- OrganizeOnClose: an Organize cabinet became the selected item; its contents are noted. Only a cabinet that has this
-- mod's buttons now (its entry, for this component and its window as it is now, with its Organize button): one whose
-- bar was not found, on this window, is never organized on close.
local function open_cabinet(id, comp)
    local entry = entries[id]
    if entry == nil or entry.comp ~= comp or entry.frame ~= comp.GuiFrame or entry.organize == nil
        or not is_on_close() then
        return
    end
    local ctl = controlled()
    if ctl == nil then return end
    open_cab = { id = id, comp = comp, ctl = ctl.ID, sig = contents_signature(comp), }
end

-- Per frame ("think"): the enabled setting turned off removes every button at once (on: the next open window gets
-- them); a pending multiplayer check runs when due; the open container's window gets the buttons when it changes;
-- the tooltips follow the sort setting. Cheap: a few reads unless something changed. When the selected item or the
-- controlled character changes, the cabinet closed is organized and the one opened noted (OrganizeOnClose; a session
-- noted for another character ends without organizing, close_cabinet).
local function tick()
    if not active then return end
    local enabled = is_enabled()
    if enabled ~= shown then
        shown = enabled
        last_selected = nil
        last_ctl = nil
        open_cab = nil
        if not enabled then remove_all() end
    end
    if #checks > 0 then
        local now = get_time()
        local due, rest = {}, {}
        for _, check in ipairs(checks) do
            if now >= check.at then due[#due + 1] = check else rest[#rest + 1] = check end
        end
        if #due > 0 then
            checks = rest
            for _, check in ipairs(due) do
                local ok, err = pcall(run_check, check.st)
                if not ok then log_error_once("the check after the click", err) end
            end
        end
    end
    if not enabled then return end
    if current_order() ~= last_order then refresh_tooltips() end
    local id, comp, ctl_id = selected_container()
    if id ~= last_selected or ctl_id ~= last_ctl then
        last_selected = id
        last_ctl = ctl_id
        local closed = open_cab
        open_cab = nil
        if closed ~= nil then try("organize on close", function() close_cabinet(closed) end) end
        if comp ~= nil then
            prune_entries()
            ensure(comp)
            try("organize on close", function() open_cabinet(id, comp) end)
        end
    end
end

-- Public ------------------------------------------------------------------------------------------------------

function M.tick()
    local ok, err = pcall(tick)
    if not ok then log_error_once("tick", err) end
end

function M.is_active()
    return active
end

function M.get_entries()
    return entries
end

function M.is_pending()
    return blocked()
end

function M.click(comp, main_only)
    click(comp, main_only)
end

function M.read_state(comp)
    return read_state(comp, controlled())
end

local function remove_patch()
    pcall(function() Hook.RemovePatch(M.PATCH_ID, M.CLASS, "CreateGUI", Hook.HookMethodType.After) end)
    patched = false
end

-- The Lua stopping (cl_reloadlua, LuaCs unloading; "stop", LuaCsSetup.cs:788): pending multiplayer checks run now
-- (the next load starts with none): drops the server has already applied are put back and said, a drop that arrives
-- after the Lua stopped is not. No button stays bound to this load, the game's Sort button shows again, and the open
-- cabinet is not organized on close.
function M.stop()
    open_cab = nil
    run_pending_checks()
    remove_all()
    remove_patch()
    active = false
end

-- Registers the patch and the per-frame check. Re-running it (cl_reloadlua) replaces both under the same names, and
-- every window already built gets this load's buttons at once (an earlier load's are replaced).
function M.install()
    active = false
    logged_errors = {}
    entries = {}
    eligible = {}
    category_rank = {}
    texts_cache = nil
    checks = {}
    device_cache = {}
    busy = false
    last_selected = nil
    last_ctl = nil
    open_cab = nil
    last_order = nil
    session_orders = {}
    settings = find_settings()
    -- The cabinets' sort orders, read once per load.
    read_store()
    shown = is_enabled()
    remove_patch()
    -- CreateGUI exists only in the client build; init.lua runs this file on clients only.
    local ok, err = pcall(function()
        Hook.Patch(M.PATCH_ID, M.CLASS, "CreateGUI", {}, function(instance)
            local done, why = pcall(on_create_gui, instance)
            if not done then log_error_once("CreateGUI", why) end
        end, Hook.HookMethodType.After)
    end)
    if ok then
        patched = true
    else
        -- Without it the open window still gets the buttons (tick); a rebuild while open loses them until reopened.
        log_error_once("Hook.Patch(ItemContainer.CreateGUI)", err)
    end
    -- Windows built before this load (cl_reloadlua mid-round) get the buttons now: every item's container (Item.ItemList,
    -- the LuaCs Item static, LibShared.lua:79; Item.OwnInventory, Item.cs:1685).
    if shown and Item ~= nil then
        try("adding the buttons to existing windows", function()
            for it in iter_clr(Item.ItemList) do
                local own = it ~= nil and it.OwnInventory or nil
                if own ~= nil then ensure(own.Container) end
            end
        end)
    end
    Hook.Add("think", M.HOOK_NAME, M.tick)
    Hook.Add("stop", M.STOP_HOOK_NAME, function()
        local done, why = pcall(M.stop)
        if not done then log_error_once("stop", why) end
    end)
    -- Round end: entries of removed items are dropped, and so are the orders of cabinets in no sub (kept by item ID,
    -- and IDs are used again in the next round); the open cabinet is not organized on close.
    Hook.Add("roundEnd", M.ROUND_END_HOOK_NAME, function()
        session_orders = {}
        open_cab = nil
        local done, why = pcall(prune_entries)
        if not done then log_error_once("roundEnd", why) end
    end)
    active = true
    return true
end

function M.is_patched()
    return patched
end

return M
