-- Quartermaster manifest: what the tablet lists. The grouping half is pure logic (item records in, rows
-- sorted by name out, each with its holders); the scan half walks the crew's items in the game and turns
-- them into records. Loaded by Lua/Autorun/init.lua's tablet feature via dofile.

local SBQ = Quartermaster
local shared = SBQ.shared

local M = {}

M.HOLDER_CREW = "crew"
M.HOLDER_CONTAINER = "container"
M.HOLDER_LOOSE = "loose"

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

-- Variant keys are quality numbers, or strings for genetic material ("clean", "tainted|<combined gene>"):
-- numbers first, highest first, then strings in order.
local function variant_before(a, b)
    local an, bn = type(a) == "number", type(b) == "number"
    if an and bn then return a > b end
    if an ~= bn then return an end
    return tostring(a) < tostring(b)
end

local function compare_rows(a, b)
    local an, bn = lower(a.name), lower(b.name)
    if an ~= bn then return an < bn end
    return tostring(a.pid) < tostring(b.pid)
end

local function compare_holders(a, b)
    local ak, bk = KIND_ORDER[a.kind] or 9, KIND_ORDER[b.kind] or 9
    if ak ~= bk then return ak < bk end
    local an, bn = lower(a.name), lower(b.name)
    if an ~= bn then return an < bn end
    local ar, br = lower(a.room), lower(b.room)
    if ar ~= br then return ar < br end
    return tostring(a.key) < tostring(b.key)
end

-- Groups records { id, pid, name, icon, variant, variant_label, has_quality, holder = { key, kind, name, room } }
-- (variant: shared.item_variant's key; a record without one uses its quality number) into one row per item
-- type: { pid, name, icon, total, by_variant = { [variant] = n }, variant_labels = { [variant] = label },
-- has_split, holders = { line, ... } }, where each holder line is { key, kind, name, room, total, by_variant }.
-- has_split: the row shows its split (the item has quality, or is genetic material). Rows are sorted by
-- name; holders put crew first, then containers, then loose items, each by name. A row's total is the sum
-- of its holder lines.
function M.build(records)
    local by_pid = {}
    local rows = {}
    local holder_index = {}
    for _, rec in ipairs(records or {}) do
        local pid = rec.pid
        if pid ~= nil then
            local row = by_pid[pid]
            if row == nil then
                row = {
                    pid = pid,
                    name = rec.name or tostring(pid),
                    icon = rec.icon,
                    total = 0,
                    by_variant = {},
                    variant_labels = {},
                    has_split = false,
                    holders = {},
                }
                by_pid[pid] = row
                holder_index[pid] = {}
                rows[#rows + 1] = row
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
            local line = holder_index[pid][key]
            if line == nil then
                line = {
                    key = key,
                    kind = holder.kind or M.HOLDER_LOOSE,
                    name = holder.name or "",
                    room = holder.room,
                    dead = holder.dead == true,
                    total = 0,
                    by_variant = {},
                }
                holder_index[pid][key] = line
                row.holders[#row.holders + 1] = line
            end
            line.total = line.total + 1
            add_count(line.by_variant, v)
        end
    end
    table.sort(rows, compare_rows)
    for _, row in ipairs(rows) do
        table.sort(row.holders, compare_holders)
    end
    return rows
end

local function label_for(labels, q, variant_labels)
    if variant_labels ~= nil and variant_labels[q] ~= nil then return variant_labels[q] end
    if type(q) ~= "number" then return tostring(q) end
    if labels ~= nil then
        if labels[q] ~= nil then return labels[q] end
        -- Qualities above 3 use quality 3's name, as vanilla does (Inventory.cs:159).
        if q > 3 and labels[3] ~= nil then return labels[3] end
    end
    return "Q" .. tostring(q)
end

-- "3 Masterwork · 2 Good · 2 Normal": every variant with a copy, highest quality first, then gene variants.
-- labels: quality names by number; variant_labels (optional): a row's labels for its gene variants.
function M.format_split(by_variant, labels, separator, variant_labels)
    local variants = {}
    for v, count in pairs(by_variant or {}) do
        if type(count) == "number" and count > 0 then
            variants[#variants + 1] = v
        end
    end
    table.sort(variants, variant_before)
    local parts = {}
    for _, v in ipairs(variants) do
        parts[#parts + 1] = tostring(by_variant[v]) .. " " .. label_for(labels, v, variant_labels)
    end
    return table.concat(parts, separator or M.HEADER_SEPARATOR)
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
function M.matches(row, query)
    local q = lower(query):gsub("^%s+", ""):gsub("%s+$", "")
    if q == "" then return true end
    return lower(row.name):find(q, 1, true) ~= nil
end

function M.filter(rows, query)
    local out = {}
    for _, row in ipairs(rows or {}) do
        if M.matches(row, query) then
            out[#out + 1] = row
        end
    end
    return out
end

local function counts_key(by_variant, variant_labels)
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

-- A row's holder lines as one string: it changes whenever an expanded row's lines would.
function M.holders_signature(row)
    local parts = {}
    for _, line in ipairs(row.holders) do
        parts[#parts + 1] = tostring(line.key) .. "|" .. tostring(line.name) .. "|"
            .. tostring(line.room) .. "|" .. tostring(line.dead) .. "|" .. counts_key(line.by_variant)
    end
    return table.concat(parts, "\n  ")
end

-- A string that changes whenever anything the window shows changes, so an unchanged scan redraws nothing.
function M.signature(rows)
    local parts = {}
    for _, row in ipairs(rows or {}) do
        parts[#parts + 1] = tostring(row.pid) .. "|" .. tostring(row.name) .. "|"
            .. counts_key(row.by_variant, row.variant_labels) .. "|" .. tostring(row.has_split)
        if #row.holders > 0 then
            parts[#parts + 1] = "  " .. M.holders_signature(row)
        end
    end
    return table.concat(parts, "\n")
end

-- Scan (game objects) ---------------------------------------------------------------------------------
-- A scan pass reads the crew's inventories, then the items of the ship, at most a budget of items per frame
-- (M.new_pass, M.step), so no single frame reads the whole ship.

local PICKABLE_CLASS = "Barotrauma.Items.Components.Pickable"
local QUALITY_CLASS = "Barotrauma.Items.Components.Quality"

local iter_clr = shared.iter_clr

-- LuaUserData.IsTargetType resolves the type by name on every call (LuaUserDataService.GetType, no cache), so
-- the component types are looked up once per prefab, on its first item, and reused: every item of a prefab has
-- the same components in the same order. pid -> { pickable, has_quality, kinds, fittable, gene_slot } (kinds:
-- shared.is_fitting; fittable: some component can make the item a fitting; gene_slot: shared.gene_slot).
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
            if LuaUserData.IsTargetType(comp, QUALITY_CLASS) then
                info.has_quality = true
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
    return shared.is_nested_gene(item, info.gene_slot, prefab_flags(container, container_pid).gene_slot)
end

-- Returns the item's prefab info (see prefab_cache) and prefab identifier when it is listed, else nil. Listed =
-- loose stock the crew can use: not removed, can be picked up, not an attached or wired fitting, not a gene
-- combined into another, interactable for the player team with every container, in no container the crew
-- cannot see or open, and not hidden.
function M.check_item(item)
    if item == nil or item.Removed == true then return nil end
    local pid = prefab_id(item)
    if pid == nil then return nil end
    local info = prefab_flags(item, pid)
    if not info.pickable then return nil end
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
    shown = { name = name, icon = prefab.InventoryIcon or prefab.Sprite, }
    pass.prefabs[pid] = shown
    return shown
end

local function make_record(pass, item, id, pid, info, holder)
    local shown = prefab_display(pass, item, pid)
    -- An item whose variant cannot be read is still counted, as "?", rather than failing the whole scan.
    local read = pass.try("Manifest.variant", function()
        local key, gene = shared.item_variant(item, info.gene_slot)
        return { key, gene, }
    end) or { "?", }
    local variant, gene = read[1], read[2]
    return {
        id = id,
        pid = pid,
        name = shown.name,
        icon = shown.icon,
        variant = variant,
        variant_label = shared.gene_variant_label(gene, pass.gene_words),
        has_quality = info.has_quality,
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
function M.new_pass(try, gene_words)
    return {
        try = try,
        gene_words = gene_words,
        records = {},
        seen = {}, -- item ID -> { item, index (in records) } of each item counted
        crew_holders = {}, -- character ID -> crew holder, for the crew the crew stage read
        items_read = 0,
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
-- item, and the removed one's record is dropped (manifest.build skips a record without pid).
local function add_item(pass, item, holder_fn)
    local id = item.ID
    local counted = id ~= nil and pass.seen[id] or nil
    if counted ~= nil then
        if counted.item.Removed ~= true then return end
        pass.records[counted.index] = {}
        pass.seen[id] = nil
    end
    local info, pid = M.check_item(item)
    if info == nil then return end
    local holder = holder_fn(pass, item, id)
    if holder == nil then return end
    local rec = make_record(pass, item, id, pid, info, holder)
    pass.records[#pass.records + 1] = rec
    if id ~= nil then pass.seen[id] = { item = item, index = #pass.records, } end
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
            pass.holder_fn = sub_holder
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
-- (logged once by try) and the pass goes on. pass.records holds the records, pass.items_read the items read.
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
                pass.try("Manifest.item", function() add_item(pass, item, pass.holder_fn) end)
            end
        end
    end
    return true
end

return M
