-- Quartermaster Organize: two buttons in the top bar of a storage cabinet's window (any container whose sub slots
-- take mobile containers, such as the steel cabinet's five bottom slots), next to the game's Sort and Merge buttons.
-- Organize combines stacks, keeps the best stack of each item type in the cabinet's main slots, moves the extras into
-- the containers sitting in its bottom slots, and lays everything out in the chosen sort order; the sort-order button
-- picks the next order and sorts the main slots again at once. Client-side only. Loaded by Lua/Autorun/init.lua via
-- dofile; attaches to the Quartermaster table.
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
-- opts = { keep = stacks kept per type, order = one of M.ORDERS, main_only = sort the main slots only }
-- Returns { layout = { [c] = { [s] = { units } } }, mode = "full" | "safe" | "main" | "none" }: every unit in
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

-- The full plan: kept stacks up, overflow down. Returns bins, or nil when something found no slot.
local function attempt_full(state, opts, types)
    local bins = new_bins(state)
    local main = bins[1]
    local keep = opts.keep
    local priority = {}
    for _, t in ipairs(types) do
        if t.in_main then priority[#priority + 1] = t end
    end
    for _, t in ipairs(types) do
        if not t.in_main then priority[#priority + 1] = t end
    end
    local rest_of = {}
    for _, t in ipairs(types) do
        t.stacks, rest_of[t] = kept_stacks(t.units, keep, main_limit(main, t.pid))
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
    -- A type that did not fit: every unit stays in the container it is in.
    for _, t in ipairs(types) do
        if t.unfit then
            for _, u in ipairs(t.units) do
                u.kept = nil
                if #place(bins[u.c], { u, }) > 0 then return nil end
            end
            rest_of[t] = {}
        end
    end
    if #spread(bins, types, rest_of) > 0 then return nil end
    return bins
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

function M.plan(state, opts)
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
    local bins = attempt_full(work, opts, types)
    local mode = "full"
    if bins == nil then
        bins, mode = attempt_safe(work, opts, types), "safe"
    end
    if bins == nil then return { layout = identity(state), mode = "none", } end
    return { layout = with_pinned(layout_of(work, bins, before), pinned), mode = mode, }
end

-- Module state (reset on install / cl_reloadlua) -------------------------------------------------------------

local active = false
local logged_errors = {}
local settings = {} -- { enabled, keep, sort } (LuaCs settings found), each may be nil
local local_order = M.DEFAULT_ORDER -- the order when there is no sort setting, or it cannot be written
local entries = {} -- item ID -> { comp, layout, label, organize, sort, vanilla (game buttons), pushed }
local eligible = {} -- prefab identifier -> whether its window gets the buttons (decided at CreateGUI)
local shown = nil -- whether the buttons are shown (the enabled setting as last seen)
local last_selected = nil -- ID of the controlled character's selected item, as last seen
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

-- The three settings (Config/Settings.xml); the ones not found use their defaults, said once in the console.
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
    return nil
end

local function is_enabled()
    return setting_value(settings.enabled, "reading " .. M.ENABLED_SETTING) ~= false
end

local function keep_count()
    local n = tonumber(setting_value(settings.keep, "reading " .. M.KEEP_SETTING)) or M.DEFAULT_KEEP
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

local function current_order()
    local value = setting_value(settings.sort, "reading " .. M.SORT_SETTING)
    if type(value) == "string" and order_index(value) ~= nil then return value end
    if value == nil then return local_order end
    return M.DEFAULT_ORDER
end

-- Writes the order to the sort setting and saves it (ISettingBase<T>.TrySetValue, ISettingBase.cs:48;
-- ILuaConfigService.SaveConfigValue, ILuaConfigService.cs:13); without the setting, or when it cannot be written, the
-- order lasts until the Lua reloads.
local function set_order(order)
    local_order = order
    local setting = settings.sort
    if setting == nil then return end
    local ok, set = pcall(function() return setting.TrySetValue(order) end)
    if not ok or set ~= true then
        log_error_once("writing " .. M.SORT_SETTING, ok and "the setting refused " .. order or set)
        settings.sort = nil
        return
    end
    -- SaveConfigValue saves, then returns a FluentResults Result (ConfigService.cs:555), a type LuaCs does not
    -- register, so handing it back to Lua may fail after the save with MoonSharp's "cannot convert clr type"
    -- (ClrToScriptConversions.cs:95-144): that one is not a failure.
    local saved, err = pcall(function() ConfigService.SaveConfigValue(setting) end)
    if not saved and not tostring(err):find("cannot convert clr type", 1, true) then
        log_error_once("saving " .. M.SORT_SETTING .. " (the order lasts until the Lua reloads)", err)
    end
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
        send_events(st)
        SBQ.log("organize: " .. back .. " items the server left on the floor were put back"
            .. (lost > 0 and ("; " .. lost .. " could not be and are on the floor") or "") .. ".")
        say_floor(new_lost)
    end
end

-- Runs every pending multiplayer check now (M.stop: the Lua stopping or reloading would drop them).
local function run_pending_checks()
    local pending = checks or {}
    checks = {}
    for _, check in ipairs(pending) do
        local ok, err = pcall(run_check, check.st)
        if not ok then log_error_once("the check after the click", err) end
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
local function click(comp, main_only)
    if busy or blocked() or not active then return end
    local ctl = controlled()
    if ctl == nil or not can_access(ctl, comp.Inventory) then return end
    busy = true
    local started = M.clock()
    local st = nil
    local ok, err = pcall(function()
        st = read_state(comp, ctl)
        local plan = M.plan(st, { keep = keep_count(), order = current_order(), main_only = main_only, })
        local moved, out, elsewhere = execute(st, plan)
        send_events(st)
        if moved > 0 then schedule_checks(st) end
        SBQ.log(string.format("organize: %d items, %d moved (%s plan)%s%s, %.1f ms", #st.units, moved, plan.mode,
            elsewhere > 0 and (", " .. elsewhere .. " in another free slot") or "",
            out > 0 and (", " .. out .. " left out") or "", (M.clock() - started) * 1000))
    end)
    busy = false
    if not ok then
        log_error_once(main_only and "sort" or "organize", err)
        if rescue(st) then pcall(schedule_checks, st) end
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

-- Every entry's tooltips (the order changed).
local function refresh_tooltips()
    local order = current_order()
    last_order = order
    prune_entries()
    for _, entry in pairs(entries) do
        pcall(set_tooltips, entry, order)
    end
end

-- The sort-order button: the next order, saved, and the main slots sorted by it at once. Does nothing when a click
-- would not run (see click).
local function next_order(comp)
    if busy or blocked() or not active then return end
    local ctl = controlled()
    if ctl == nil or not can_access(ctl, comp.Inventory) then return end
    local i = order_index(current_order()) or 1
    set_order(M.ORDERS[i % #M.ORDERS + 1])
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

-- Adds the two buttons to comp's bar (removing any this mod left there before) and narrows the label for them.
local function add_buttons(comp)
    local bar = find_bar(comp)
    if bar == nil then return end
    local id = comp.Item.ID
    local old = entries[id]
    local removed, vanilla = remove_mine(bar.layout)
    local same = removed > 0 and old ~= nil
    local entry = { comp = comp, frame = bar.frame, content = bar.content, layout = bar.layout, label = bar.label,
        custom = bar.custom, vanilla = vanilla, pushed = same and old.pushed or false,
        saved = same and old.saved or nil, type_block = same and old.type_block or nil, }
    entry.organize = make_button(bar.layout, M.ORGANIZE_TAG, M.ORGANIZE_STYLE, function() click(comp, false) end)
    entry.sort = make_button(bar.layout, M.SORT_TAG, M.SORT_STYLE, function() next_order(comp) end)
    entries[id] = entry
    -- A bar that had them already has its label sized for them.
    if removed == 0 then fit_label(entry, vanilla + 2) end
    bar.layout.Recalculate()
    set_tooltips(entry, current_order())
end

local function remove_entry(entry)
    local removed = remove_mine(entry.layout)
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
-- loaded, or a rebuild the patch missed).
local function selected_container()
    local ctl = controlled()
    local sel = ctl ~= nil and ctl.SelectedItem or nil
    if sel == nil then return nil, nil end
    local own = sel.OwnInventory
    return sel.ID, own ~= nil and own.Container or nil
end

-- Per frame ("think"): the enabled setting turned off removes every button at once (on: the next open window gets
-- them); a pending multiplayer check runs when due; the open container's window gets the buttons when it changes;
-- the tooltips follow the sort setting. Cheap: a few reads unless something changed.
local function tick()
    if not active then return end
    local enabled = is_enabled()
    if enabled ~= shown then
        shown = enabled
        last_selected = nil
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
    local id, comp = selected_container()
    if id ~= last_selected then
        last_selected = id
        if comp ~= nil then
            prune_entries()
            ensure(comp)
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
-- (the next load starts with none), and no button stays bound to this load.
function M.stop()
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
    last_order = nil
    local_order = M.DEFAULT_ORDER
    settings = find_settings()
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
    -- Round end: entries of removed items are dropped.
    Hook.Add("roundEnd", M.ROUND_END_HOOK_NAME, function()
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
