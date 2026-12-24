-- Quartermaster manifest: what the tablet lists. The grouping half is pure logic (item records in, rows
-- sorted by name out, each with its holders); the scan half walks the crew's items in the game and turns
-- them into records. Loaded by Lua/Autorun/init.lua's tablet feature via dofile.

local SBQ = Quartermaster
local shared = SBQ.shared

local M = {}

M.HOLDER_CREW = "crew"
M.HOLDER_CONTAINER = "container"
M.HOLDER_LOOSE = "loose"
-- The Quartermaster Tablet's identifier (Items/quartermastertablet.xml): its finder is noted as a tablet's.
M.TABLET_ID = "quartermastertablet"
-- The item types whose finder is noted as a tablet's (note_finder): the tablet, and the fixed devices the window opens
-- for (tablet.add_device adds them).
M.FINDER_IDS = { [M.TABLET_ID] = true, }

local KIND_ORDER = { crew = 1, container = 2, loose = 3, }

-- Non-ASCII separators are literals, never byte escapes (MoonSharp strings are .NET strings).
M.HEADER_SEPARATOR = " · "
M.HOLDER_SEPARATOR = ", "

-- Grouping (pure) ---------------------------------------------------------------------------------------

local function lower(s)
    return string.lower(tostring(s or ""))
end

local function add_count(by_variant, v)
    by_variant[v] = (by_variant[v] or 0) + 1
end

-- Condition states, coarse on purpose so that a shot fired changes nothing shown unless the state changes: empty
-- (0), low (up to 25), partial (below full). Full copies have no state. Shown in this order, after the full copies.
M.CONDITION_STATES = { "empty", "low", "partial", }
M.CONDITION_WORDS = { empty = "empty", low = "low", partial = "partial", }

-- The state of a copy at pct (Item.ConditionPercentage): nil when full (99.5 and up) or not a number.
function M.condition_state(pct)
    if type(pct) ~= "number" then return nil end
    if pct <= 0 then return "empty" end
    if pct <= 25 then return "low" end
    if pct < 99.5 then return "partial" end
    return nil
end

-- by_condition = { [variant] = { [state] = n } }: the copies of each variant with a state.
local function add_condition(by_condition, v, state)
    local states = by_condition[v]
    if states == nil then
        states = {}
        by_condition[v] = states
    end
    states[state] = (states[state] or 0) + 1
end

-- Variant keys are quality numbers, or strings for genetic material ("clean", "tainted|<combined gene>"):
-- numbers first, highest first, then strings in order.
local function variant_before(a, b)
    local an, bn = type(a) == "number", type(b) == "number"
    if an and bn then return a > b end
    if an ~= bn then return an end
    return tostring(a) < tostring(b)
end

-- Sort order, read once per row and holder line so sorting lowers no name: rows by name (case-insensitive), then
-- item type; holders crew first, then containers, then loose items, each by name, then room, then key. The
-- same comparisons as ever, field by field (MoonSharp compares strings by culture, so joined keys would not
-- order as their parts).
local function row_before(a, b)
    if a.lower_name ~= b.lower_name then return a.lower_name < b.lower_name end
    return a.pid_key < b.pid_key
end

local function holder_order(line)
    return { kind = KIND_ORDER[line.kind] or 9, name = lower(line.name), room = lower(line.room),
        key = tostring(line.key), }
end

local function holder_before(a, b)
    local x, y = a.order, b.order
    if x.kind ~= y.kind then return x.kind < y.kind end
    if x.name ~= y.name then return x.name < y.name end
    if x.room ~= y.room then return x.room < y.room end
    return x.key < y.key
end

-- Adds one record to the grouping state g = { rows, by_pid, holder_index, holder_orders, category_rows } (see
-- M.build). A holder's sort order is read once per holder (holder_orders, by holder key), not once per line.
-- category_rows counts each new row under every category it has.
local function group_record(g, rec)
    local pid = rec.pid
    if pid == nil then return end
    local row = g.by_pid[pid]
    if row == nil then
        local name = rec.name or tostring(pid)
        row = {
            pid = pid,
            name = name,
            lower_name = lower(name),
            pid_key = tostring(pid),
            icon = rec.icon,
            prefab = rec.prefab,
            categories = rec.categories or {},
            total = 0,
            by_variant = {},
            by_condition = {},
            variant_labels = {},
            has_split = false,
            holders = {},
        }
        g.by_pid[pid] = row
        g.holder_index[pid] = {}
        g.rows[#g.rows + 1] = row
        for flag in pairs(row.categories) do
            g.category_rows[flag] = (g.category_rows[flag] or 0) + 1
        end
    end
    local v = rec.variant
    if v == nil then
        v = type(rec.quality) == "number" and rec.quality or 0
    end
    row.total = row.total + 1
    add_count(row.by_variant, v)
    if rec.variant_label ~= nil then
        row.variant_labels[v] = rec.variant_label
    end
    if rec.has_quality == true or rec.variant_label ~= nil then
        row.has_split = true
    end
    local holder = rec.holder or {}
    local key = holder.key or "?"
    local line = g.holder_index[pid][key]
    if line == nil then
        line = {
            key = key,
            kind = holder.kind or M.HOLDER_LOOSE,
            name = holder.name or "",
            room = holder.room,
            dead = holder.dead == true,
            total = 0,
            by_variant = {},
            by_condition = {},
        }
        local order = g.holder_orders[key]
        if order == nil then
            order = holder_order(line)
            g.holder_orders[key] = order
        end
        line.order = order
        g.holder_index[pid][key] = line
        row.holders[#row.holders + 1] = line
    end
    line.total = line.total + 1
    add_count(line.by_variant, v)
    local state = rec.condition
    if state ~= nil then
        add_condition(row.by_condition, v, state)
        add_condition(line.by_condition, v, state)
    end
end

-- A bottom-up merge sort of list by before(a, b), ascending and stable, that runs a budget of work at a time:
-- sort_step moves at most budget elements and returns the moves made and whether the list is sorted, then in
-- s.src.
local function new_sorter(list, before)
    return { src = list, dst = {}, n = #list, before = before, width = 1, lo = 1, i = nil, }
end

local function sort_step(s, budget)
    local used = 0
    while s.width < s.n do
        if s.i == nil then
            if s.lo > s.n then
                s.src, s.dst = s.dst, s.src
                s.width = s.width * 2
                s.lo = 1
            else
                s.mid = math.min(s.lo + s.width - 1, s.n)
                s.hi = math.min(s.lo + 2 * s.width - 1, s.n)
                s.i, s.j, s.k = s.lo, s.mid + 1, s.lo
            end
        else
            if used >= budget then return used, false end
            local src, i, j = s.src, s.i, s.j
            -- The left run's element first unless the right one sorts before it: stable.
            if j > s.hi or (i <= s.mid and not s.before(src[j], src[i])) then
                s.dst[s.k] = src[i]
                s.i = i + 1
            else
                s.dst[s.k] = src[j]
                s.j = j + 1
            end
            s.k = s.k + 1
            used = used + 1
            if s.k > s.hi then
                s.i = nil
                s.lo = s.hi + 1
            end
        end
    end
    return used, true
end

local label_for
local counts_key
local condition_key

-- Finishing a pass: grouping its records, sorting, and signing the rows, as a job that does at most a budget
-- of work per call (M.finish_step), so no single frame does it all. Work is counted in units of about the same
-- time on MoonSharp (about 2 to 4 microseconds offline): GROUP_COST per record grouped, one per element a merge
-- sort moves (and one per list it starts), 1 + SORT_NOW_COST per line for a short holder list sorted in one go,
-- SIGN_COST per row or holder line signed.
local GROUP_COST = 5
local SIGN_COST = 4
local SORT_NOW_COST = 2
local SORT_NOW_MAX = 16 -- longest holder list sorted in one go; a longer one gets the merge sort

-- Starts a finishing job over records (a pass's). names (optional): quality names by number; with them each row
-- gets split_text, its header split (M.row_split_text), with words (optional): the condition states' words.
-- old_rows (optional): the rows shown now; job.changed tells whether the new rows show anything different.
-- job.category_rows: { [category flag] = rows with that category }, filled as the records are grouped.
function M.new_finish(records, names, old_rows, words)
    local category_rows = {}
    return {
        records = records or {},
        names = names,
        words = words,
        old_rows = old_rows,
        stage = "group",
        next = 1,
        g = { rows = {}, by_pid = {}, holder_index = {}, holder_orders = {}, category_rows = category_rows, },
        category_rows = category_rows,
        rows = nil,
        sorter = nil,
        changed = false,
        done = false,
    }
end

local holder_line_sig

-- A row's signature, once its holder lines' are in parts: a string that changes whenever anything the window
-- shows for the row changes.
local function sign_row(row, parts, names, words)
    row.holders_sig = table.concat(parts, "\n  ")
    if names ~= nil then
        row.split_text = M.row_split_text(row, names, words)
    end
    row.sig = tostring(row.pid) .. "|" .. tostring(row.name) .. "|"
        .. counts_key(row.by_variant, row.variant_labels) .. condition_key(row.by_condition) .. "|"
        .. tostring(row.has_split) .. "|" .. tostring(row.split_text) .. "\n  " .. row.holders_sig
end

-- Does at most budget units of the job's work (a budget below GROUP_COST or SIGN_COST still does one step).
-- Returns the units done and whether the job has ended: job.rows then holds the rows (as M.build gives them,
-- each with sig, holders_sig and, given names, split_text) and job.changed whether they differ from old_rows.
function M.finish_step(job, budget)
    local used = 0
    while not job.done and used < budget do
        local stage = job.stage
        if stage == "group" then
            local rec = job.records[job.next]
            if rec == nil then
                job.stage = "sort_holders"
                job.next = 1
            else
                if used > 0 and used + GROUP_COST > budget then return used, false end
                group_record(job.g, rec)
                job.next = job.next + 1
                used = used + GROUP_COST
            end
        elseif stage == "sort_holders" then
            local row = job.g.rows[job.next]
            if row == nil then
                job.stage = "sort_rows"
                job.sorter = new_sorter(job.g.rows, row_before)
            elseif job.sorter == nil and #row.holders <= SORT_NOW_MAX
                and 1 + #row.holders * SORT_NOW_COST <= budget then
                -- A short list is sorted in one go, at SORT_NOW_COST a line; when that does not fit what is left
                -- of this call, in the next.
                local cost = 1 + #row.holders * SORT_NOW_COST
                if cost > budget - used then return used, false end
                table.sort(row.holders, holder_before)
                used = used + cost
                job.next = job.next + 1
            else
                if job.sorter == nil then
                    job.sorter = new_sorter(row.holders, holder_before)
                    used = used + 1
                end
                local moved, sorted = sort_step(job.sorter, budget - used)
                used = used + moved
                if sorted then
                    row.holders = job.sorter.src
                    job.sorter = nil
                    job.next = job.next + 1
                end
            end
        elseif stage == "sort_rows" then
            local moved, sorted = sort_step(job.sorter, budget - used)
            used = used + moved
            if sorted then
                job.rows = job.sorter.src
                job.sorter = nil
                job.stage = "sign"
                job.next = 1
                local old = job.old_rows
                job.changed = old == nil or #old ~= #job.rows
            end
        else
            local row = job.rows[job.next]
            if row == nil then
                job.done = true
            else
                if used > 0 and used + SIGN_COST > budget then return used, false end
                local parts = job.parts or {}
                job.parts = parts
                local line = row.holders[#parts + 1]
                if line ~= nil then
                    parts[#parts + 1] = holder_line_sig(line)
                else
                    sign_row(row, parts, job.names, job.words)
                    job.parts = nil
                    if not job.changed then
                        local old = job.old_rows[job.next]
                        job.changed = old == nil or old.sig ~= row.sig
                    end
                    job.next = job.next + 1
                end
                used = used + SIGN_COST
            end
        end
    end
    return used, job.done
end

-- Groups records { id, pid, name, icon, prefab, categories, variant, variant_label, has_quality, condition, holder =
-- { key, kind, name, room } } (prefab: the ItemPrefab; variant: shared.item_variant's key; a record without one uses
-- its quality number; categories: M.category_set's set, none when absent; condition: M.condition_state's, nil when
-- full) into one row per item type: { pid, name, icon, prefab, categories, total, by_variant = { [variant] = n },
-- by_condition = { [variant] = { [state] = n } }, variant_labels = { [variant] = label }, has_split, holders = {
-- line, ... } }, where each holder line is { key, kind, name, room, total, by_variant, by_condition }. by_variant
-- counts every copy.
-- has_split: the row shows its split (the item has quality, or is genetic material). Rows are sorted by
-- name; holders put crew first, then containers, then loose items, each by name. A row's total is the sum
-- of its holder lines. All in one call: the tablet runs the same work a budget at a time (M.new_finish).
function M.build(records)
    local job = M.new_finish(records)
    while not job.done do
        M.finish_step(job, math.huge)
    end
    return job.rows
end

label_for = function(labels, q, variant_labels)
    if variant_labels ~= nil and variant_labels[q] ~= nil then return variant_labels[q] end
    if type(q) ~= "number" then return tostring(q) end
    if labels ~= nil then
        if labels[q] ~= nil then return labels[q] end
        -- Qualities above 3 use quality 3's name, as vanilla does (Inventory.cs:159).
        if q > 3 and labels[3] ~= nil then return labels[3] end
    end
    return "Q" .. tostring(q)
end

local function condition_word(words, state)
    return (words ~= nil and words[state]) or M.CONDITION_WORDS[state]
end

-- "3 Masterwork · 1 Masterwork (empty) · 2 Good · 2 Normal": every variant with a copy, highest quality first, then
-- gene variants; within a variant its full copies, then each condition state with a copy.
-- labels: quality names by number; variant_labels (optional): a row's labels for its gene variants;
-- by_condition (optional): the copies with a condition state (see M.build); words (optional): the states' words.
function M.format_split(by_variant, labels, separator, variant_labels, by_condition, words)
    local variants, nv = {}, 0
    for v, count in pairs(by_variant or {}) do
        if type(count) == "number" and count > 0 then
            nv = nv + 1
            variants[nv] = v
        end
    end
    table.sort(variants, variant_before)
    local parts, n = {}, 0
    for _, v in ipairs(variants) do
        local label = label_for(labels, v, variant_labels)
        local states = by_condition ~= nil and by_condition[v] or nil
        local full = by_variant[v]
        if states ~= nil then
            for _, state in ipairs(M.CONDITION_STATES) do full = full - (states[state] or 0) end
        end
        if full > 0 then
            n = n + 1
            parts[n] = tostring(full) .. " " .. label
        end
        if states ~= nil then
            for _, state in ipairs(M.CONDITION_STATES) do
                local count = states[state]
                if count ~= nil and count > 0 then
                    n = n + 1
                    parts[n] = tostring(count) .. " " .. label .. " (" .. condition_word(words, state) .. ")"
                end
            end
        end
    end
    return table.concat(parts, separator or M.HEADER_SEPARATOR)
end

-- "2 empty · 1 low": the copies in each condition state, every variant together; "" when every copy is full.
function M.format_conditions(by_condition, words, separator)
    if by_condition == nil or next(by_condition) == nil then return "" end
    local parts, n = {}, 0
    for _, state in ipairs(M.CONDITION_STATES) do
        local count = 0
        for _, states in pairs(by_condition) do count = count + (states[state] or 0) end
        if count > 0 then
            n = n + 1
            parts[n] = tostring(count) .. " " .. condition_word(words, state)
        end
    end
    return table.concat(parts, separator or M.HEADER_SEPARATOR)
end

-- A row's header split: by quality (or gene variant) and condition state when the row has a split
-- ("2 Masterwork · 1 Masterwork (empty) · 3 Good"), else only the states ("2 empty · 1 low", "" when all are full).
-- names: quality names by number; words (optional): the states' words.
function M.row_split_text(row, names, words)
    if row.has_split then
        return M.format_split(row.by_variant, names, M.HEADER_SEPARATOR, row.variant_labels, row.by_condition, words)
    end
    return M.format_conditions(row.by_condition, words, M.HEADER_SEPARATOR)
end

-- A holder line's detail: the same split as its row's header ("1 Masterwork (empty), 1 Good"), else the count and
-- then its states ("4 (1 empty, 1 low)"; the count alone when all are full).
function M.holder_detail_text(row, line, names, words)
    if row.has_split then
        return M.format_split(line.by_variant, names, M.HOLDER_SEPARATOR, row.variant_labels, line.by_condition, words)
    end
    local states = M.format_conditions(line.by_condition, words, M.HOLDER_SEPARATOR)
    if states == "" then return tostring(line.total) end
    return tostring(line.total) .. " (" .. states .. ")"
end

local function room_label(room, texts)
    if room == nil then return texts.outside end
    if room == "" then return texts.unnamed_room end
    return room
end

-- texts: { loose = "Loose in [room]", outside = ..., unnamed_room = ..., dead = "[name] (dead)" }.
function M.holder_label(line, texts)
    if line.kind == M.HOLDER_CREW then
        if line.dead then
            return ((texts.dead or "[name] (dead)"):gsub("%[name%]", (line.name:gsub("%%", "%%%%"))))
        end
        return line.name
    end
    local room = room_label(line.room, texts)
    if line.kind == M.HOLDER_CONTAINER then
        return line.name .. " (" .. room .. ")"
    end
    return (texts.loose:gsub("%[room%]", (room:gsub("%%", "%%%%"))))
end

-- Search: a case-insensitive plain substring of the item name; an empty query matches everything.
-- M.query_key trims and lowers a query once; M.matches_key tests a row against it.
function M.query_key(query)
    return (lower(query):gsub("^%s+", ""):gsub("%s+$", ""))
end

function M.matches_key(row, q)
    if q == "" then return true end
    return (row.lower_name or lower(row.name)):find(q, 1, true) ~= nil
end

function M.matches(row, query)
    return M.matches_key(row, M.query_key(query))
end

-- Categories: the store's category buttons after All, in its order (Store.cs:644-647, the MapEntityCategory
-- values items use), each with its MapEntityCategory flag (MapEntityCategory.cs).
M.CATEGORIES = {
    { name = "Machine", flag = 0x4, },
    { name = "Medical", flag = 0x8, },
    { name = "Weapon", flag = 0x10, },
    { name = "Diving", flag = 0x20, },
    { name = "Equipment", flag = 0x40, },
    { name = "Fuel", flag = 0x80, },
    { name = "Electrical", flag = 0x100, },
    { name = "Material", flag = 0x400, },
    { name = "Alien", flag = 0x800, },
    { name = "Misc", flag = 0x8000, },
}

-- The set { [flag] = true } of M.CATEGORIES flags in an item prefab's Category, a [Flags] MapEntityCategory.
-- It reaches Lua as a number (MoonSharp turns an enum that is not registered as userdata into its number; LuaCs
-- registers no top-level game enum (DefaultLuaRegistrar skips enums), and MapEntityCategory is not nested in a
-- registered type), and Lua 5.2 has no bitwise operators, so each flag is tested by division. Anything but a
-- number raises.
function M.category_set(category)
    if type(category) ~= "number" then
        error("item category is a " .. type(category) .. ", not a number", 0)
    end
    local set = {}
    for _, c in ipairs(M.CATEGORIES) do
        if math.floor(category / c.flag) % 2 == 1 then set[c.flag] = true end
    end
    return set
end

-- A row is listed under a category (a flag; nil: All) when its item type has that category.
function M.matches_category(row, flag)
    return flag == nil or row.categories[flag] == true
end

function M.filter(rows, query)
    local q = M.query_key(query)
    local out = {}
    for _, row in ipairs(rows or {}) do
        if M.matches_key(row, q) then
            out[#out + 1] = row
        end
    end
    return out
end

counts_key = function(by_variant, variant_labels)
    local only = next(by_variant)
    if only ~= nil and next(by_variant, only) == nil then
        -- One variant (most holder lines): nothing to sort.
        local label = variant_labels ~= nil and variant_labels[only] or nil
        return tostring(only) .. "=" .. tostring(by_variant[only]) .. (label ~= nil and ("~" .. label) or "")
    end
    local vs = {}
    for v in pairs(by_variant) do vs[#vs + 1] = v end
    table.sort(vs, variant_before)
    local parts = {}
    for _, v in ipairs(vs) do
        local label = variant_labels ~= nil and variant_labels[v] or nil
        parts[#parts + 1] = tostring(v) .. "=" .. tostring(by_variant[v]) .. (label ~= nil and ("~" .. label) or "")
    end
    return table.concat(parts, ",")
end

-- One variant's condition states as a key part: "<variant>:<empty>/<low>/<partial>".
local function states_key(v, states)
    return tostring(v) .. ":" .. tostring(states.empty or 0) .. "/" .. tostring(states.low or 0) .. "/"
        .. tostring(states.partial or 0)
end

-- The condition states' counts as a key ("" when every copy is full, as for most lines).
condition_key = function(by_condition)
    if by_condition == nil then return "" end
    local only = next(by_condition)
    if only == nil then return "" end
    if next(by_condition, only) == nil then
        -- One variant with marked copies (most lines): nothing to sort.
        return "#" .. states_key(only, by_condition[only])
    end
    local vs, nv = {}, 0
    for v in pairs(by_condition) do
        nv = nv + 1
        vs[nv] = v
    end
    table.sort(vs, variant_before)
    for i, v in ipairs(vs) do
        vs[i] = states_key(v, by_condition[v])
    end
    return "#" .. table.concat(vs, ",")
end

holder_line_sig = function(line)
    return tostring(line.key) .. "|" .. tostring(line.name) .. "|" .. tostring(line.room) .. "|"
        .. tostring(line.dead) .. "|" .. counts_key(line.by_variant) .. condition_key(line.by_condition)
end

-- A row's holder lines as one string: it changes whenever an expanded row's lines would.
function M.holders_signature(row)
    local parts = {}
    for _, line in ipairs(row.holders) do
        parts[#parts + 1] = holder_line_sig(line)
    end
    return table.concat(parts, "\n  ")
end

-- Scan (game objects) ---------------------------------------------------------------------------------
-- A scan pass reads the crew's inventories, then the items of the ship, at most a budget of items per frame
-- (M.new_pass, M.step), so no single frame reads the whole ship.

local PICKABLE_CLASS = "Barotrauma.Items.Components.Pickable"
local QUALITY_CLASS = "Barotrauma.Items.Components.Quality"
-- A door, hatch or duct block: part of the sub, though Door derives from Pickable (a crowbar forces it).
local DOOR_CLASS = "Barotrauma.Items.Components.Door"
-- A status monitor or an item finder: a device the window's Locate buttons can search on (locate.lua).
local MINIMAP_CLASS = "Barotrauma.Items.Components.MiniMap"

local iter_clr = shared.iter_clr

-- LuaUserData.IsTargetType resolves the type by name on every call (LuaUserDataService.GetType, no cache), so
-- the component types are looked up once per prefab, on its first item, and reused: every item of a prefab has
-- the same components in the same order. pid -> { pickable, door, has_quality, kinds, fittable, gene_slot,
-- categories, finder_slot } (door: a Door component, so part of the sub; kinds: shared.is_fitting; fittable: some
-- component can make the item a fitting; gene_slot: shared.gene_slot; categories: M.category_set's, read by
-- make_record on the type's first listed item; finder_slot: the position of its MiniMap component, nil when none).
local prefab_cache = {}

local function prefab_flags(item, pid)
    local info = prefab_cache[pid]
    if info ~= nil then return info end
    info = { pickable = false, has_quality = false, kinds = {}, fittable = false, }
    local i = 0
    for comp in iter_clr(item.Components) do
        i = i + 1
        if comp ~= nil then
            -- Holdable, Wearable, MeleeWeapon, Throwable and IdCard all derive from Pickable.
            if LuaUserData.IsTargetType(comp, PICKABLE_CLASS) then
                info.pickable = true
            end
            if LuaUserData.IsTargetType(comp, DOOR_CLASS) then
                info.door = true
            end
            if LuaUserData.IsTargetType(comp, QUALITY_CLASS) then
                info.has_quality = true
            end
            if info.finder_slot == nil and LuaUserData.IsTargetType(comp, MINIMAP_CLASS) then
                info.finder_slot = i
            end
            info.kinds[i] = shared.fitting_kind(comp)
            if info.kinds[i] ~= nil then
                info.fittable = true
            end
        end
    end
    info.gene_slot = shared.gene_slot(item)
    prefab_cache[pid] = info
    return info
end

-- Hidden, or in a container whose inventory the crew cannot see or open, in one walk up the containers.
-- Hidden: hidden in game, disabled or hidden by a linked entity (MapEntity.IsHidden), itself or any container.
-- Closed, like the store's sell rule (CargoManager.cs:860-874): a magazine's round, a circuit box's parts, a
-- combined gene's nest. Each level is judged by the ItemContainer that holds it (Item.ParentInventory:
-- ItemInventory.Container), so an item with several containers is judged by the one it is in. IsAccessible:
-- AllowAccess, and AccessOnlyWhenBroken containers (alien vats) only once broken.
local function is_hidden_or_closed_in(item)
    local cur = item
    while cur ~= nil do
        if cur.IsHidden == true then return true end
        local container = cur.Container
        if container ~= nil then
            local inventory = cur.ParentInventory
            local holder = inventory ~= nil and inventory.Container or nil
            if holder ~= nil and (holder.DrawInventory == false or holder.IsAccessible() == false) then
                return true
            end
        end
        cur = container
    end
    return false
end

local function prefab_id(item)
    local prefab = item.Prefab
    if prefab == nil or prefab.Identifier == nil then return nil end
    return tostring(prefab.Identifier)
end

-- A gene combined into another gene is part of that gene, listed with it rather than on its own.
local function is_nested_gene(item, info)
    if not info.gene_slot then return false end
    local container = item.Container
    if container == nil then return false end
    local container_pid = prefab_id(container)
    if container_pid == nil then return false end
    return prefab_flags(container, container_pid).gene_slot ~= false
end

-- Notes a finder device (an item with a MiniMap component, listed or not: a status monitor is a fixture) in
-- pass.finders, once per item: { item, comp (its MiniMap), id, tablet (a Quartermaster Tablet's finder, or a fixed
-- device's: FINDER_IDS), fixed (a fixed device's, tablet.add_device: Locate also holds it to a status monitor's rule) }.
-- The component is found by its position, with no type check.
local function note_finder(pass, item, slot, pid)
    local id = item.ID
    if id ~= nil and pass.finder_ids[id] then return end
    local i = 0
    for comp in iter_clr(item.Components) do
        i = i + 1
        if i == slot then
            if id ~= nil then pass.finder_ids[id] = true end
            local tablet = M.FINDER_IDS[pid] == true
            pass.finders[#pass.finders + 1] = { item = item, comp = comp, id = id, tablet = tablet,
                fixed = tablet and pid ~= M.TABLET_ID, }
            return
        end
    end
end

-- Returns the item's prefab info (see prefab_cache) and prefab identifier when it is listed, else nil. Listed =
-- loose stock the crew can use: not removed, can be picked up, not an attached or wired fitting, not a gene
-- combined into another, interactable for the player team with every container, in no container the crew
-- cannot see or open, and not hidden. pass (optional): a finder device among the items is noted in it.
function M.check_item(item, pass)
    if item == nil or item.Removed == true then return nil end
    local pid = prefab_id(item)
    if pid == nil then return nil end
    local info = prefab_flags(item, pid)
    if info.finder_slot ~= nil and pass ~= nil then note_finder(pass, item, info.finder_slot, pid) end
    if not info.pickable or info.door then return nil end
    -- Only a Holdable or a Wire makes an item a fitting, so an item type with neither skips the component walk.
    if info.fittable and shared.is_fitting(item, info.kinds) then return nil end
    if is_nested_gene(item, info) then return nil end
    if not shared.is_item_and_containers_interactable(item) then return nil end
    if is_hidden_or_closed_in(item) then return nil end
    return info, pid
end

-- The room name the window shows: nil when there is no hull (outside), "" for an unnamed room. Read once per
-- room per pass. hull_id: hull.ID.
local function hull_room(pass, hull, hull_id)
    if hull == nil then return nil end
    local room = hull_id ~= nil and pass.rooms[hull_id] or nil
    if room == nil then
        room = shared.localized_value(hull.DisplayName)
        if hull_id ~= nil then pass.rooms[hull_id] = room end
    end
    return room
end

-- An item type's name and icon, read once per type per pass.
local function prefab_display(pass, item, pid)
    local shown = pass.prefabs[pid]
    if shown ~= nil then return shown end
    local prefab = item.Prefab
    local name = shared.localized_value(prefab.Name)
    if name == "" then name = pid end
    shown = { name = name, icon = prefab.InventoryIcon or prefab.Sprite, prefab = prefab, }
    pass.prefabs[pid] = shown
    return shown
end

local function read_condition(item)
    return M.condition_state(item.ConditionPercentage)
end

local function make_record(pass, item, id, pid, info, holder)
    local shown = prefab_display(pass, item, pid)
    if info.categories == nil then
        -- Read once per item type (kept in prefab_cache). One that cannot be read is logged once and listed
        -- under All only, rather than failing the scan.
        info.categories = pass.try("Manifest.category", function()
            return M.category_set(item.Prefab.Category)
        end) or {}
    end
    -- An item whose variant cannot be read is still counted, as "?" (core.UNKNOWN_VARIANT), rather than failing
    -- the whole scan.
    local read = pass.try("Manifest.variant", function()
        local key, gene = shared.item_variant(item, info.gene_slot)
        return { key, gene, }
    end) or { SBQ.core.UNKNOWN_VARIANT, }
    local variant, gene = read[1], read[2]
    -- The copy's condition state (Item.ConditionPercentage: an ammo box's or a tank's contents, else its wear).
    -- Genetic material has none: it is split by taint. One that cannot be read counts as full, logged once.
    local condition = nil
    if not info.gene_slot then
        local ok, state = pcall(read_condition, item)
        if ok then
            condition = state
        else
            pass.try("Manifest.condition", function() error(state, 0) end)
        end
    end
    return {
        id = id,
        pid = pid,
        name = shown.name,
        icon = shown.icon,
        prefab = shown.prefab,
        categories = info.categories,
        variant = variant,
        variant_label = shared.gene_variant_label(gene, pass.gene_words),
        has_quality = info.has_quality,
        condition = condition,
        holder = holder,
    }
end

-- Where a sub item is kept (Item.GetRootInventoryOwner: the item itself, a character, or the outermost
-- container): in a container, with that container's room, or loose in a room. When the outermost holder is a
-- character (pass.character_ids: every character's ID) it returns that character's crew holder: from
-- pass.crew_holders (the crew the crew stage read; an item they picked up after their inventory was read is
-- counted here, pass.seen keeps the rest from counting twice) or pass.bodies (dead characters of the crew's team),
-- else nil (not crew). A container's or room's holder is built once per pass.
local function sub_holder(pass, item, id)
    local root = item.GetRootInventoryOwner()
    if root ~= nil then
        local root_id = root.ID
        if root_id ~= id then
            if pass.character_ids[root_id] then
                return pass.crew_holders[root_id] or pass.bodies[root_id]
            end
            local key = "i:" .. tostring(root_id)
            local holder = pass.holders[key]
            if holder == nil then
                local hull = root.CurrentHull
                holder = {
                    key = key,
                    kind = M.HOLDER_CONTAINER,
                    name = root.Name or "",
                    room = hull_room(pass, hull, hull ~= nil and hull.ID or nil),
                }
                pass.holders[key] = holder
            end
            return holder
        end
    end
    local hull = item.CurrentHull
    local hull_id = hull ~= nil and hull.ID or nil
    local key = "h:" .. (hull ~= nil and tostring(hull_id) or "none")
    local holder = pass.holders[key]
    if holder == nil then
        holder = {
            key = key,
            kind = M.HOLDER_LOOSE,
            name = "",
            room = hull_room(pass, hull, hull_id),
        }
        pass.holders[key] = holder
    end
    return holder
end

local function character_name(character)
    local name = character.DisplayName
    if type(name) ~= "string" or name == "" then
        name = character.Name
    end
    return type(name) == "string" and name or "?"
end

-- A place's pass that counts carried items (its source's carried): one more copy of the item's type in pass.carried,
-- unless it is empty. Each item once, whichever list it is met on first.
local function count_carried(pass, item, id, pid)
    if pass.carried_ids[id] ~= nil or M.condition_state(item.ConditionPercentage) == "empty" then return end
    local key = string.lower(pid)
    pass.carried_ids[id] = key
    pass.carried[key] = (pass.carried[key] or 0) + 1
end

-- A place's pass (M.new_pass with a source): an item any character holds is left out (pass.character_ids: every
-- character's ID; counted as carried when the crew or a body of the sub's team holds it, the ones the sub's pass
-- lists), else the item's container or room, as for the sub.
local function place_holder(pass, item, id)
    local root = item.GetRootInventoryOwner()
    if root ~= nil and root.ID ~= id and pass.character_ids[root.ID] then
        if pass.carried ~= nil and (pass.crew_ids[root.ID] or pass.bodies[root.ID] ~= nil) then
            count_carried(pass, item, id, prefab_id(item))
        end
        return nil
    end
    -- Put away since the crew's inventories were read: it is where it is now.
    local key = pass.carried_ids[id]
    if key ~= nil then
        pass.carried[key] = pass.carried[key] - 1
        pass.carried_ids[id] = nil
    end
    return sub_holder(pass, item, id)
end

-- A place's pass reads the crew's inventories only for their finder devices (a tablet in the player's hand at the
-- outpost), noted, and for what they carry when it counts that: never listed.
local function note_only(pass, item)
    if pass.carried ~= nil then
        if item == nil then return end
        local info, id = M.check_item(item, pass)
        if info ~= nil then count_carried(pass, item, item.ID, id) end
        return
    end
    if item == nil or item.Removed == true then return end
    local pid = prefab_id(item)
    if pid == nil then return end
    local info = prefab_flags(item, pid)
    if info.finder_slot ~= nil then note_finder(pass, item, info.finder_slot, pid) end
end

local function crew_holder_of(character)
    return {
        key = "c:" .. tostring(character.ID),
        kind = M.HOLDER_CREW,
        name = character_name(character),
        dead = character.IsDead == true,
    }
end

-- Starts a scan pass over the crew's inventories (CrewManager.GetCharacters: players and bots, wherever they
-- are) and the items of the main sub and the same-team, same-type subs docked to it (Submarine.GetItems(true)),
-- each item once. A dead crewmate leaves CrewManager's list; the items on a dead body of the sub's team aboard
-- are listed under that name, marked dead. try(context, fn) runs fn under the caller's error handling;
-- gene_words: shared.load_gene_words. The pass keeps its own caches (item type names and icons, rooms,
-- holders), so one read serves every item of the pass.
-- source (optional): { sub = <Submarine> } lists that sub's items (sub.GetItems(true)) in place of the main sub's; the
-- crew's inventories are then read only for their finder devices (pass.finders), never as records, and an item any
-- character holds is left out. With carried = true in it, pass.carried = { [lower-case pid] = copies the crew and the
-- bodies above hold that are not empty }: with the records, what the pass above would count. nil: the pass above.
function M.new_pass(try, gene_words, source)
    return {
        try = try,
        gene_words = gene_words,
        source = source,
        records = {},
        record_count = 0,
        seen = {}, -- item ID -> { item, index (in records) } of each item counted
        carried = source ~= nil and source.carried == true and {} or nil,
        carried_ids = {}, -- item ID -> its type, for each item counted in carried
        crew_ids = {}, -- character ID -> true, for the crew a place's pass read
        crew_holders = {}, -- character ID -> crew holder, for the crew the crew stage read
        items_read = 0,
        skipped = 0, -- items that threw and were left out, each counted once
        skipped_ids = {}, -- item ID -> true for each of them
        finish = nil, -- the caller's M.new_finish job once every list is read
        finders = {}, -- finder devices among the items read (note_finder)
        finder_ids = {},
        stage = "crew",
        done = false,
        complete = false,
        characters = nil,
        next_character = 0,
        next_item = nil,
        holder_fn = nil,
        list_context = nil, -- the error context of the list being read: "Manifest.crew" or "Manifest.sub"
        character_ids = {},
        bodies = {},
        prefabs = {},
        rooms = {},
        holders = {},
    }
end

-- holder_fn(pass, item, id) returns the item's holder, or nil to leave the item out. An item already counted is
-- skipped, unless the one counted under its ID has since been removed: the game reuses a freed ID, so this is a new
-- item, and the removed one's record is dropped (grouping skips a record without pid).
local function add_item(pass, item, holder_fn)
    local id = item.ID
    local counted = id ~= nil and pass.seen[id] or nil
    if counted ~= nil then
        if counted.item.Removed ~= true then return end
        pass.records[counted.index] = {}
        pass.seen[id] = nil
    end
    local info, pid = M.check_item(item, pass)
    if info == nil then return end
    local holder = holder_fn(pass, item, id)
    if holder == nil then return end
    local rec = make_record(pass, item, id, pid, info, holder)
    -- A count, not #pass.records: MoonSharp works out # again after each append, walking the whole list.
    pass.record_count = pass.record_count + 1
    pass.records[pass.record_count] = rec
    if id ~= nil then pass.seen[id] = { item = item, index = pass.record_count, } end
end

-- Moves the pass to its next item list: the next crew member's inventory, then the ship's items. Each list is a
-- snapshot (Inventory.FindAllItems and Submarine.GetItems build a new List, which reaches Lua as a table), so
-- it can be read over several frames; an item removed meanwhile is skipped (Item.Removed). The crew is copied
-- once at the start. Returns false when getting a list failed (logged once by try).
local function next_list(pass)
    if pass.stage == "crew" then
        return pass.try("Manifest.crew", function()
            if pass.characters == nil then
                pass.characters = {}
                local session = Game ~= nil and Game.GameSession or nil
                local crew_manager = session ~= nil and session.CrewManager or nil
                if crew_manager ~= nil then
                    for character in iter_clr(crew_manager.GetCharacters()) do
                        pass.characters[#pass.characters + 1] = character
                    end
                end
            end
            pass.next_character = pass.next_character + 1
            local character = pass.characters[pass.next_character]
            if character == nil then
                pass.stage = "sub"
            elseif character.Inventory ~= nil and pass.source ~= nil then
                pass.holder_fn = nil
                if character.ID ~= nil then pass.crew_ids[character.ID] = true end
                pass.list_context = "Manifest.crew"
                pass.next_item = iter_clr(character.Inventory.FindAllItems(nil, true))
            elseif character.Inventory ~= nil then
                local holder = crew_holder_of(character)
                if character.ID ~= nil then pass.crew_holders[character.ID] = holder end
                pass.holder_fn = function() return holder end
                pass.list_context = "Manifest.crew"
                pass.next_item = iter_clr(character.Inventory.FindAllItems(nil, true))
            end
            return true
        end) == true
    elseif pass.stage == "sub" then
        return pass.try("Manifest.sub", function()
            pass.stage = "end"
            local main_sub = Submarine ~= nil and Submarine.MainSub or nil
            if pass.source ~= nil then main_sub = pass.source.sub end
            if main_sub == nil then return true end
            -- CharacterTeamType values compared by name: enum userdata need not compare equal with ==.
            local crew_team = tostring(main_sub.TeamID)
            for character in iter_clr(Character.CharacterList) do
                if character ~= nil then
                    pass.character_ids[character.ID] = true
                    if character.IsDead == true and tostring(character.TeamID) == crew_team then
                        pass.bodies[character.ID] = crew_holder_of(character)
                    end
                end
            end
            pass.holder_fn = pass.source ~= nil and place_holder or sub_holder
            pass.list_context = "Manifest.sub"
            pass.next_item = iter_clr(main_sub.GetItems(true))
            return true
        end) == true
    end
    pass.done = true
    pass.complete = true
    return true
end

local function fail_pass(pass, context, err)
    pass.try(context, function() error(err, 0) end)
    pass.done = true
    pass.complete = false
end

-- Reads at most budget items of the pass (item lists and the crew are fetched as needed and not counted).
-- Returns true once the pass has ended: pass.complete is then true when every list was read, false when getting
-- or reading a list failed, and the caller keeps its last complete manifest. An item that throws is skipped
-- (logged once by try, counted in pass.skipped) and the pass goes on. pass.records holds the records,
-- pass.items_read the items read.
function M.step(pass, budget)
    local read = 0
    while not pass.done do
        if pass.next_item == nil then
            if not next_list(pass) then
                pass.done = true
                pass.complete = false
            end
        else
            if read >= budget then return false end
            local ok, item = pcall(pass.next_item)
            if not ok then
                fail_pass(pass, pass.list_context, item)
            elseif item == nil then
                pass.next_item = nil
            else
                read = read + 1
                pass.items_read = pass.items_read + 1
                local added = pass.try("Manifest.item", function()
                    if pass.holder_fn == nil then
                        note_only(pass, item)
                    else
                        add_item(pass, item, pass.holder_fn)
                    end
                    return true
                end)
                if added ~= true then
                    -- Counted once per item: a crewmate's item is on the sub's list too, so it is read twice.
                    local id_ok, id = pcall(function() return item.ID end)
                    if not id_ok then id = nil end
                    if id == nil or not pass.skipped_ids[id] then
                        if id ~= nil then pass.skipped_ids[id] = true end
                        pass.skipped = pass.skipped + 1
                    end
                end
            end
        end
    end
    return true
end

-- A row's empty copies (row.by_condition[variant].empty): the ones a desired amount does not count.
function M.empty_count(row)
    local empty = 0
    for _, states in pairs(row ~= nil and row.by_condition or {}) do
        empty = empty + (states.empty or 0)
    end
    return empty
end

-- The game item behind one of pass's records (pass.seen keeps it), so another module can act on what a pass listed; nil
-- when the record is not the pass's.
function M.item_of(pass, record)
    if pass == nil or type(record) ~= "table" or record.id == nil then return nil end
    local counted = pass.seen[record.id]
    if counted == nil or pass.records[counted.index] ~= record then return nil end
    return counted.item
end

return M
