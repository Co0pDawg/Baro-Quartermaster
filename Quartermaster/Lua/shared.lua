-- Quartermaster shared glue, used by every feature (the store's quality lines, the tablet's window and Organize):
-- iteration over CLR collections, the rules for which items are the crew's loose stock rather than fittings, the
-- game's quality names, texts, the clock and the controlled character. Loaded by Lua/Autorun/init.lua via dofile
-- before any feature.

local M = {}

local HOLDABLE_CLASS = "Barotrauma.Items.Components.Holdable"
local WIRE_CLASS = "Barotrauma.Items.Components.Wire"

-- Iterates either a MoonSharp IEnumerable function/userdata iterator or a Lua array table
-- (MoonSharp converts CLR IList to a Lua table, while IEnumerable becomes a callable iterator).
function M.iter_clr(coll)
    if coll == nil then
        return function() return nil end
    end
    if type(coll) == "table" then
        local i = 0
        return function()
            i = i + 1
            return coll[i]
        end
    end
    return coll
end

-- The character the player controls, or nil when none, removed or dead.
function M.controlled_character()
    local ctl = Character ~= nil and Character.Controlled or nil
    if ctl == nil or ctl.Removed == true or ctl.IsDead == true then return nil end
    return ctl
end

function M.make_raw_lstring(s)
    if RawLString ~= nil then
        return RawLString(s)
    end
    return s
end

function M.make_rich_string(s, is_rich)
    if RichString ~= nil then
        local loc = M.make_raw_lstring(s)
        if is_rich then
            return RichString.Rich(loc)
        end
        return RichString.Plain(loc)
    end
    return s
end

function M.localized_value(loc)
    if loc == nil then return "" end
    if type(loc) == "string" then return loc end
    local ok, val = pcall(function() return loc.Value end)
    if ok and type(val) == "string" then return val end
    return tostring(loc)
end

-- The game's clock (Timer.GetTime, seconds), or os.clock when it cannot be read.
function M.get_time()
    if Timer ~= nil and Timer.GetTime ~= nil then
        local ok, t = pcall(function() return Timer.GetTime() end)
        if ok and type(t) == "number" then
            return t
        end
    end
    return os.clock()
end

-- The game's text for tag, or fallback when it has none. try(context, fn) runs fn under the caller's error
-- handling and returns nil on error.
function M.text(try, tag, fallback)
    local value = try("TextManager.Get", function()
        return M.localized_value(TextManager.Get(tag))
    end)
    if type(value) ~= "string" or value == "" or value == tag then
        return fallback
    end
    return value
end

-- Item rules shared with vanilla's owned-item scan (Store.UpdateOwnedItems, Store.cs:2026-2040) ----------

function M.is_item_and_containers_interactable(item)
    local cur = item
    while cur ~= nil do
        if cur.IsPlayerTeamInteractable ~= true then
            return false
        end
        cur = cur.Container
    end
    return true
end

-- Wire.Connections is a Connection[] whose slots may be null. An array reaches Lua as a table through
-- MoonSharp's IList conversion, where a null first slot is a hole that ends an index walk, so every
-- slot is checked, as vanilla's Connections.All(c => c == null) does (Store.cs:2031).
function M.has_any_connection(conns)
    if type(conns) == "table" then
        return next(conns) ~= nil
    end
    for conn in M.iter_clr(conns) do
        if conn ~= nil then
            return true
        end
    end
    return false
end

-- "holdable", "wire" or nil: which fitting check applies to a component.
function M.fitting_kind(comp)
    if LuaUserData.IsTargetType(comp, HOLDABLE_CLASS) then
        return "holdable"
    elseif LuaUserData.IsTargetType(comp, WIRE_CLASS) then
        return "wire"
    end
    return nil
end

-- True for a fitting rather than stock: an attached attachable holdable, or a wire with a connection.
-- kinds (optional) gives fitting_kind per component position for the item's prefab, so a caller that scans
-- many items of one prefab skips the type lookups; without it each component is looked up.
function M.is_fitting(item, kinds)
    local i = 0
    for comp in M.iter_clr(item.Components) do
        i = i + 1
        if comp ~= nil then
            local kind
            if kinds ~= nil then
                kind = kinds[i]
            else
                kind = M.fitting_kind(comp)
            end
            if kind == "holdable" then
                if comp.Attachable == true and comp.Attached == true then
                    return true
                end
            elseif kind == "wire" then
                if M.has_any_connection(comp.Connections) then
                    return true
                end
            end
        end
    end
    return false
end

-- Variants: what tells copies of one item type apart ---------------------------------------------------
-- Quality for most items; for genetic material, taint and the gene combined into it.

local GENETIC_CLASS = "Barotrauma.Items.Components.GeneticMaterial"

-- Position of the item's GeneticMaterial component among its components, or false when it has none.
-- Every item of a prefab has the same components in the same order, so a caller may keep it per prefab.
function M.gene_slot(item)
    local i = 0
    for comp in M.iter_clr(item.Components) do
        i = i + 1
        if comp ~= nil and LuaUserData.IsTargetType(comp, GENETIC_CLASS) then
            return i
        end
    end
    return false
end

local function component_at(item, slot)
    local i = 0
    for comp in M.iter_clr(item.Components) do
        i = i + 1
        if i == slot then return comp end
    end
    return nil
end

-- The variant an item's copies are split by, as (key, gene). For genetic material the key is "clean" or
-- "tainted", plus "|<identifier of the gene combined into it>" for a combined gene, and gene is
-- { tainted, nested } (nested: that combined gene item, or nil). A gene counts as tainted when it or its
-- combined gene is, as the game's own name shows (GeneticMaterial.AddTooltipInfo). For any other item the key
-- is its quality number and gene is nil. gene_slot (optional): M.gene_slot for the item's prefab.
function M.item_variant(item, gene_slot)
    if gene_slot == nil then gene_slot = M.gene_slot(item) end
    local gene = gene_slot and component_at(item, gene_slot) or nil
    if gene == nil then
        local q = item.Quality
        return type(q) == "number" and q or 0, nil
    end
    local tainted = gene.Tainted == true
    local nested = nil
    -- GeneticMaterial.NestedMaterial: the first contained item that is itself genetic material.
    for contained in M.iter_clr(item.ContainedItems) do
        if contained ~= nil then
            local slot = M.gene_slot(contained)
            if slot then
                nested = contained
                local nested_gene = component_at(contained, slot)
                if nested_gene ~= nil and nested_gene.Tainted == true then
                    tainted = true
                end
                break
            end
        end
    end
    local key = tainted and "tainted" or "clean"
    if nested ~= nil and nested.Prefab ~= nil and nested.Prefab.Identifier ~= nil then
        key = key .. "|" .. tostring(nested.Prefab.Identifier)
    end
    return key, { tainted = tainted, nested = nested, }
end

local function replace_literal(s, tag, value)
    return (s:gsub(tag, (tostring(value):gsub("%%", "%%%%"))))
end

-- Words for gene variants: { tainted, clean, combined = "[state] + [gene]" }. "Tainted" comes from the game's
-- entityname.taintedgeneticmaterial ("Tainted [geneticmaterialname]") with the name taken out.
function M.load_gene_words(try, text)
    local tainted = try("TextManager.Get", function()
        local tag = "entityname.taintedgeneticmaterial"
        local val = M.localized_value(TextManager.Get(tag))
        if val == tag then return "" end
        val = val:gsub("%[[Gg][Ee][Nn][Ee][Tt][Ii][Cc][Mm][Aa][Tt][Ee][Rr][Ii][Aa][Ll][Nn][Aa][Mm][Ee]%]", "")
        val = val:gsub("^%s+", ""):gsub("%s+$", "")
        return val:match("^%((.*)%)$") or val
    end)
    if type(tainted) ~= "string" or tainted == "" then
        tainted = "Tainted"
    end
    return {
        tainted = tainted,
        clean = text("quartermaster.clean", "Clean"),
        combined = text("quartermaster.genecombined", "[state] + [gene]"),
    }
end

-- The label of a gene variant ("Tainted", "Clean + Genetic Material (Mudraptor)"); nil for a quality.
function M.gene_variant_label(gene, words)
    if gene == nil then return nil end
    local state = gene.tainted and words.tainted or words.clean
    if gene.nested == nil then return state end
    local prefab = gene.nested.Prefab
    local name = prefab ~= nil and M.localized_value(prefab.Name) or ""
    if name == "" and prefab ~= nil then name = tostring(prefab.Identifier) end
    return replace_literal(replace_literal(words.combined, "%[state%]", state), "%[gene%]", name)
end

-- Quality labels from the game's localized text (itemname.quality0..3) ---------------------------------

-- Returns { rich, plain, short } label maps and whether every quality resolved from the game's text (no
-- "Q<n>" fallback). try(context, fn) runs fn under the caller's error handling and returns nil on error.
function M.load_quality_labels(core, try)
    local rich_map = {}
    local plain_map = {}
    local complete = true
    for q = 0, 3 do
        local raw = try("TextManager.Get", function()
            local tag = "itemname.quality" .. tostring(q)
            local loc = TextManager.Get(tag)
            local val = M.localized_value(loc)
            if val == "" or val == tag then
                local empty_loc = LocalizedString ~= nil and LocalizedString.EmptyString or M.make_raw_lstring("")
                loc = TextManager.GetWithVariable(tag, "[itemname]", empty_loc)
                val = M.localized_value(loc)
            end
            if val == tag then
                return "" -- still unresolved: use the fallback label
            end
            return val
        end) or ""
        local parsed = core.parse_quality_label(raw, q)
        if parsed.fallback then
            complete = false
        end
        rich_map[q] = parsed.rich
        plain_map[q] = parsed.plain
    end
    local short_map = core.shorten_quality_labels(plain_map)
    return {
        rich = rich_map,
        plain = plain_map,
        short = short_map,
    }, complete
end

return M
