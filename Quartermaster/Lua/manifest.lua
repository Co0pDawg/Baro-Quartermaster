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

-- A string that changes whenever anything the window shows changes, so an unchanged scan redraws nothing.
function M.signature(rows)
    local parts = {}
    for _, row in ipairs(rows or {}) do
        parts[#parts + 1] = tostring(row.pid) .. "|" .. tostring(row.name) .. "|"
            .. counts_key(row.by_variant, row.variant_labels) .. "|" .. tostring(row.has_split)
        for _, line in ipairs(row.holders) do
            parts[#parts + 1] = "  " .. tostring(line.key) .. "|" .. tostring(line.name) .. "|"
                .. tostring(line.room) .. "|" .. tostring(line.dead) .. "|" .. counts_key(line.by_variant)
        end
    end
    return table.concat(parts, "\n")
end

-- Scan (game objects) ---------------------------------------------------------------------------------

local PICKABLE_CLASS = "Barotrauma.Items.Components.Pickable"
local QUALITY_CLASS = "Barotrauma.Items.Components.Quality"

local iter_clr = shared.iter_clr

-- LuaUserData.IsTargetType resolves the type by name on every call (LuaUserDataService.GetType, no cache), so
-- the component types are looked up once per prefab, on its first item, and reused: every item of a prefab has
-- the same components in the same order. pid -> { pickable, has_quality, kinds, gene_slot } (kinds:
-- shared.is_fitting; gene_slot: shared.gene_slot).
local prefab_cache = {}

local function prefab_flags(item, pid)
    local info = prefab_cache[pid]
    if info ~= nil then return info end
    info = { pickable = false, has_quality = false, kinds = {}, }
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
        end
    end
    info.gene_slot = shared.gene_slot(item)
    prefab_cache[pid] = info
    return info
end

-- Hidden in game, disabled or hidden by a linked entity (MapEntity.IsHidden), itself or any container.
local function is_hidden(item)
    local cur = item
    while cur ~= nil do
        if cur.IsHidden == true then return true end
        cur = cur.Container
    end
    return false
end

local function prefab_id(item)
    local prefab = item.Prefab
    if prefab == nil or prefab.Identifier == nil then return nil end
    return tostring(prefab.Identifier)
end

-- In a container whose inventory the crew cannot see or open, like the store's sell rule
-- (CargoManager.cs:860-874): a magazine's round, a circuit box's parts, a combined gene's nest. Checks the
-- ItemContainer that holds each level (Item.ParentInventory: ItemInventory.Container), so an item with several
-- containers is judged by the one it is in. IsAccessible: AllowAccess, and AccessOnlyWhenBroken containers
-- (alien vats) only once broken.
local function in_closed_container(item)
    local cur = item
    while cur.Container ~= nil do
        local inventory = cur.ParentInventory
        local container = inventory ~= nil and inventory.Container or nil
        if container ~= nil and (container.DrawInventory == false or container.IsAccessible() == false) then
            return true
        end
        cur = cur.Container
    end
    return false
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

-- Returns the item's prefab info (see prefab_cache) when it is listed, else nil. Listed = loose stock the
-- crew can use: not removed, can be picked up, not an attached or wired fitting, not a gene combined into
-- another, interactable for the player team with every container, in no container the crew cannot see or
-- open, and not hidden.
function M.check_item(item)
    if item == nil or item.Removed == true then return nil end
    local pid = prefab_id(item)
    if pid == nil then return nil end
    local info = prefab_flags(item, pid)
    if not info.pickable then return nil end
    if shared.is_fitting(item, info.kinds) then return nil end
    if is_nested_gene(item, info) then return nil end
    if not shared.is_item_and_containers_interactable(item) then return nil end
    if in_closed_container(item) then return nil end
    if is_hidden(item) then return nil end
    return info
end

-- The room name the window shows: nil when there is no hull (outside), "" for an unnamed room.
local function hull_room(hull)
    if hull == nil then return nil end
    return shared.localized_value(hull.DisplayName)
end

-- gene_words: shared.load_gene_words, for the labels of genetic material's variants.
local function make_record(try, item, info, holder, gene_words)
    local pid = prefab_id(item)
    if pid == nil then return nil end
    local prefab = item.Prefab
    local name = shared.localized_value(prefab.Name)
    if name == "" then name = pid end
    -- An item whose variant cannot be read is still counted, as "?", rather than failing the whole scan.
    local read = try("Manifest.variant", function()
        local key, gene = shared.item_variant(item, info.gene_slot)
        return { key, gene, }
    end) or { "?", }
    local variant, gene = read[1], read[2]
    return {
        id = item.ID,
        pid = pid,
        name = name,
        icon = prefab.InventoryIcon or prefab.Sprite,
        variant = variant,
        variant_label = shared.gene_variant_label(gene, gene_words),
        has_quality = info.has_quality,
        holder = holder,
    }
end

-- Where a sub item is kept (Item.GetRootInventoryOwner: the item itself, a character, or the outermost
-- container): in a container, with that container's room, or loose in a room. When the outermost holder is a
-- character (character_ids: every character's ID) it returns that character's crew holder from bodies (dead
-- characters of the crew's team, by ID), else nil: the crew walk counts the living crew's items.
local function sub_holder(item, character_ids, bodies)
    local root = item.GetRootInventoryOwner()
    if root ~= nil and root.ID ~= item.ID then
        if character_ids[root.ID] then
            return bodies[root.ID]
        end
        return {
            key = "i:" .. tostring(root.ID),
            kind = M.HOLDER_CONTAINER,
            name = root.Name or "",
            room = hull_room(root.CurrentHull),
        }
    end
    local hull = item.CurrentHull
    return {
        key = "h:" .. (hull ~= nil and tostring(hull.ID) or "none"),
        kind = M.HOLDER_LOOSE,
        name = "",
        room = hull_room(hull),
    }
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

-- Walks the crew's inventories (CrewManager.GetCharacters: players and bots, wherever they are) and the items
-- of the main sub and the same-team, same-type subs docked to it (Submarine.GetItems(true)), each item once.
-- A dead crewmate leaves CrewManager's list; the items on a dead body of the sub's team aboard are listed
-- under that name, marked dead. An item that throws is skipped (logged once by try) and the walk goes on.
-- try(context, fn) runs fn under the caller's error handling; gene_words: shared.load_gene_words. Returns
-- (records, complete); complete is false when either walk failed, and the caller then keeps its last
-- complete manifest.
function M.scan(try, gene_words)
    local records = {}
    local seen = {}
    -- holder_fn(item) returns the item's holder, or nil to leave the item out.
    local function add_item(item, holder_fn)
        local id = item.ID
        if id ~= nil and seen[id] then return end
        local info = M.check_item(item)
        if info == nil then return end
        local holder = holder_fn(item)
        if holder == nil then return end
        local rec = make_record(try, item, info, holder, gene_words)
        if rec == nil then return end
        if id ~= nil then seen[id] = true end
        records[#records + 1] = rec
    end
    local function add(item, holder_fn)
        try("Manifest.item", function() add_item(item, holder_fn) end)
    end

    local crew_ok = try("Manifest.crew", function()
        local session = Game ~= nil and Game.GameSession or nil
        local crew_manager = session ~= nil and session.CrewManager or nil
        if crew_manager == nil then return true end
        for character in iter_clr(crew_manager.GetCharacters()) do
            if character ~= nil and character.Inventory ~= nil then
                local holder = crew_holder_of(character)
                local function crew_holder() return holder end
                for item in iter_clr(character.Inventory.FindAllItems(nil, true)) do
                    if item ~= nil then
                        add(item, crew_holder)
                    end
                end
            end
        end
        return true
    end) == true

    local sub_ok = try("Manifest.sub", function()
        local main_sub = Submarine ~= nil and Submarine.MainSub or nil
        if main_sub == nil then return true end
        local character_ids = {}
        local bodies = {}
        -- CharacterTeamType values compared by name: enum userdata need not compare equal with ==.
        local crew_team = tostring(main_sub.TeamID)
        for character in iter_clr(Character.CharacterList) do
            if character ~= nil then
                character_ids[character.ID] = true
                if character.IsDead == true and tostring(character.TeamID) == crew_team then
                    bodies[character.ID] = crew_holder_of(character)
                end
            end
        end
        local function holder_on_sub(item) return sub_holder(item, character_ids, bodies) end
        for item in iter_clr(main_sub.GetItems(true)) do
            if item ~= nil then
                add(item, holder_on_sub)
            end
        end
        return true
    end) == true

    return records, crew_ok and sub_ok
end

return M
