-- Quartermaster materials: how many of an item type to keep (M.target): the player's desired amount (item_prefs.lua),
-- else a crafting material's recommended level. Shared by the Sell tab's Suggest (what is above it is offered for
-- sale), the Buy tab's (what is below it is bought) and the Outpost add-on's. The recommended level: of each item type with the Material
-- category that the game's fabrication recipes use, N, the recipes that use it (by its identifier or by a tag it has,
-- each recipe counted once per type), sets the level: N >= 40 keeps 64, 20 to 39 keeps 32, 9 to 19 keeps 16, 1 to 8
-- keeps 8; a type no recipe uses has none, and neither has a source: a type meant to be broken down for what it gives
-- (an ore, a plant, a gland; count_material), which counts as used by none. An alien material (the Alien category too:
-- physicorium, dementonite) is not counted at all: there are few enough to keep track of by hand. A few creature drops
-- that are no such material have a target on the Sell tab alone (M.DROPS, M.sell_target). The SellSuggestKeep
-- setting scales the level (Less: half, More: double, rounded up). The recipes are read once per load, a frame at a
-- time, by whichever tab asks first (step); the scan's state is this file's, so it works with either tab alone. Loaded
-- by each tab with dofile; the first load of a mod load is kept on the Quartermaster table (Quartermaster.materials)
-- and every later dofile gives that one, so both tabs share one scan (init.lua builds the table afresh on each load).
-- Client-side only.
-- luacheck: globals Quartermaster
-- luacheck: read globals LuaUserData ItemPrefab ConfigService SettingBase SettingList

local SBQ = Quartermaster
if SBQ.materials ~= nil then return SBQ.materials end
local iter_clr = SBQ.shared.iter_clr

local M = {}
SBQ.materials = M

M.SUGGEST_TIERS = { { min = 40, keep = 64, }, { min = 20, keep = 32, }, { min = 9, keep = 16, }, { min = 1, keep = 8, }, }
M.SUGGEST_SCALES = { Less = 0.5, Normal = 1, More = 2, }
-- The keep setting (a list setting: Less, Normal, More), read live; Normal when not found.
M.KEEP_SETTING = "SellSuggestKeep"
-- A material used by this many recipes or more is a common one (the Buy tab's Suggest fills only those, and the types
-- with a desired amount).
M.COMMON_RECIPES = 20
-- A material that breaks down into other items and that no recipe makes is a source when fewer recipes than this use it
-- (the lowest tier). Such a use is often a recipe that takes any plant (biofuel), or a mod's that packs many copies into
-- one, and says nothing of a need for it.
M.SOURCE_RECIPES = 9
-- Creature drops the Sell tab's Suggest handles whatever their category (vanilla's Items/CreatureLoot/creatureloot.xml).
-- "ingredient": the recipe level, as a material's. "sell": all offered while no recipe uses it, else the recipe level.
-- "food": Home & Harbor cooks it (its Items/FoodItems.xml); while it has FOOD_TAG or a recipe uses it, left alone or,
-- with SellSuggestFood on, all offered; without either, as "sell". Left out on purpose: watchershell and endwormshell
-- (they break down into dementonite and physicorium), eggs and wearables.
M.DROPS = {
    alienblood = "ingredient",
    molochbone = "sell", spinelingspikeloot = "sell", hammerheadribs = "sell",
    molochmilk = "food", hammerheadspawnmeat = "food", mudraptorexhausttubes = "food", mantisroe = "food",
    crawlertorso = "food", tigerthresherbreastfillet = "food",
}
M.FOOD_TAG = "fooditem"
-- Item types one frame of the recipe scan reads at most, and the mod's time one frame of it may take (seconds, on
-- M.clock): a frame stops once it has passed, after one item type at least.
M.SCAN_PER_FRAME = 50
M.SCAN_BUDGET = 0.002
-- The mod's clock for the scan's budget: MoonSharp's os.clock reads DateTime.UtcNow.
M.clock = os.clock
-- FabricationRecipe (FabricationRecipe.cs:11) is not registered by LuaCs; its two required-item classes are
-- (DefaultLuaRegistrar.cs:157-158), registered again here at no cost.
M.RECIPE_CLASS = "Barotrauma.FabricationRecipe"
M.BY_IDENTIFIER_CLASS = "Barotrauma.FabricationRecipe+RequiredItemByIdentifier"
M.BY_TAG_CLASS = "Barotrauma.FabricationRecipe+RequiredItemByTag"
-- What an item type breaks down into (DeconstructItem.cs), a struct LuaCs does not register.
M.DECONSTRUCT_CLASS = "Barotrauma.DeconstructItem"

-- Module state (one per mod load) ----------------------------------------------------------------------------------

local win = nil -- the window (tablet.lua's module), set by install
-- The scan in progress (M.new_recipe_scan), its state ("idle" until a tab first steps it, "working", "done",
-- "failed"), and once done N per Material type ({ [lower-case pid] = N }) and each one's ItemPrefab, and the DROPS the
-- game has ({ [lower-case pid] = { n = recipes that use it, food = has FOOD_TAG } }).
local scan, state, counts, prefabs, drops = nil, "idle", nil, nil, nil
local material_flag, alien_flag = nil, nil -- the Material and Alien categories' flags (manifest.CATEGORIES)
local keep_setting, keep_looked = nil, false -- the keep setting, when found; whether it was looked up

-- Levels -----------------------------------------------------------------------------------------------------------

-- The copies of a type with n recipes to keep at the keep setting scale ("Less", "Normal", "More"; another: "Normal");
-- nil when n < 1.
function M.keep_level(n, scale)
    if type(n) ~= "number" or n < 1 then return nil end
    local keep = 0
    for _, tier in ipairs(M.SUGGEST_TIERS) do
        if n >= tier.min then
            keep = tier.keep
            break
        end
    end
    return math.ceil(keep * (M.SUGGEST_SCALES[scale] or 1))
end

-- Whether DesiredAmountsEnabled is on and item_prefs is available (isolated: an error logs once and turns it off).
function M.amounts_enabled()
    if win == nil or win.item_prefs == nil or win.is_amounts_enabled == nil then return false end
    local ok, on = pcall(win.is_amounts_enabled)
    if not ok then
        win.log_error_once("DesiredAmounts.switch", on)
        return false
    end
    return on == true
end

-- A key that changes whenever DesiredAmountsEnabled toggles or any desired amount changes (false while off or failing),
-- so tabs refresh tooltips only on a change and never per frame.
function M.amounts_key()
    if not M.amounts_enabled() then return false end
    local ok, v = pcall(win.item_prefs.version)
    if not ok then
        win.log_error_once("DesiredAmounts.version", v)
        return false
    end
    return type(v) == "number" and v or 0
end

-- Read-only { [lower-case pid] = desired amount } while DesiredAmountsEnabled is on, else {}.
function M.desired_amounts()
    if not M.amounts_enabled() then return {} end
    local ok, map = pcall(win.item_prefs.amounts)
    if not ok then
        win.log_error_once("DesiredAmounts.amounts", map)
        return {}
    end
    return type(map) == "table" and map or {}
end

-- Target of an item type and whether it is the player's own desired amount: the player's number as typed (never scaled
-- by SellSuggestKeep) when DesiredAmountsEnabled is on and one is set, else keep_level(counts[lpid], scale), else nil.
-- Shared by Sell, Buy and the Outpost add-on.
function M.target(pid, scale)
    if pid == nil then return nil, false end
    local lpid = string.lower(tostring(pid))
    if M.amounts_enabled() then
        local ok, num = pcall(win.item_prefs.amount, lpid)
        if not ok then
            win.log_error_once("DesiredAmounts.target", num)
        elseif type(num) == "number" then
            return num, true
        end
    end
    if counts == nil then return nil, false end
    return M.keep_level(counts[lpid], scale or M.scale()), false
end

-- The Sell tab's target of an item type: M.target's, but a drop's own rule (M.DROPS) in place of its recipe level. Kept
-- apart so that neither the Buy tab nor the Outpost add-on ever moves a type for being a drop. sell_food: the
-- SellSuggestFood setting. Returns the target (nil: none), whether it is a desired amount, the recipes that use the
-- type, and for a drop with no level "unused" (no recipe uses it), "food" (a cooking ingredient, all offered) or
-- "food_kept" (one left alone).
function M.sell_target(pid, scale, sell_food)
    local keep, custom = M.target(pid, scale)
    if pid == nil or custom or counts == nil then return keep, custom end
    local lpid = string.lower(tostring(pid))
    local drop = drops[lpid]
    if drop == nil then return keep, false, counts[lpid] end
    local kind = M.DROPS[lpid]
    if kind == "food" and (drop.food or drop.n > 0) then
        if sell_food then return 0, false, drop.n, "food" end
        return nil, false, drop.n, "food_kept"
    end
    if kind ~= "ingredient" and drop.n == 0 then return 0, false, 0, "unused" end
    return M.keep_level(drop.n, scale or M.scale()), false, drop.n
end

-- The recipe scan --------------------------------------------------------------------------------------------------

local function lower_id(id)
    return string.lower(tostring(id))
end

-- A new scan of the game's recipes. is_material(prefab): whether the type is one to count (M.is_material); M.DROPS are
-- counted too, apart. Reaches every
-- item type through ItemPrefab.Prefabs (the LuaCs ItemPrefab static, DefaultLib/LibShared.lua:82; a PrefabCollection
-- LuaCs registers, DefaultLuaRegistrar.cs:196): its GetEnumerator (PrefabCollection.cs:547) returns an enumerator of
-- no registered type, which MoonSharp hands over as a callable iterator (ClrToScriptConversions.EnumerationToDynValue,
-- EnumerableWrapper's __call), so the scan takes one type per call, a frame at a time.
function M.new_recipe_scan(is_material)
    for _, name in ipairs({ M.RECIPE_CLASS, M.BY_IDENTIFIER_CLASS, M.BY_TAG_CLASS, M.DECONSTRUCT_CLASS, }) do
        LuaUserData.RegisterType(name)
    end
    return {
        next_prefab = ItemPrefab.Prefabs.GetEnumerator(),
        is_material = is_material,
        reading = true,
        recipes = 0,
        by_id = {}, -- lower-case identifier -> { recipe numbers }
        by_tag = {}, -- lower-case tag -> { recipe numbers }
        -- { { pid (lower case), tags = { lower-case tags }, prefab, raw (read_prefab), material = is_material's answer } }
        materials = {},
        mi = 1,
        counts = {}, -- lower-case identifier -> N (0 for a source), for every type counted
        prefab_of = {}, -- lower-case identifier -> ItemPrefab, for every type counted
        drops = {}, -- lower-case identifier -> { n, food }, for every type of M.DROPS
        prefabs = 0, -- item types read
        done = false,
    }
end

-- Adds a recipe to the index; returns whether it needs any item (a vending machine's takes only money).
local function index_recipe(s, recipe)
    -- FabricationRecipe.RequiredItems (FabricationRecipe.cs:178), an ImmutableArray of no registered type: an IList,
    -- which MoonSharp turns into a table from 1 (TableConversions.ConvertIListToTable). A required item names a type
    -- (RequiredItemByIdentifier.ItemPrefabIdentifier, :68) or a tag (RequiredItemByTag.Tag, :131). Told apart by
    -- LuaUserData.TypeOf, the object's own type name (obj.GetType().FullName, LuaUserDataService.cs:91-98, also on the
    -- sandboxed service, SafeLuaUserDataService.cs:158-161), not IsTargetType, which looks the type up by name in every
    -- loaded assembly on each call (LuaUserDataService.cs:76-88, PluginManagementService.GetType).
    local ids, tags = {}, {}
    for _, req in ipairs(recipe.RequiredItems) do
        local class = LuaUserData.TypeOf(req)
        if class == M.BY_IDENTIFIER_CLASS then
            ids[lower_id(req.ItemPrefabIdentifier)] = true
        elseif class == M.BY_TAG_CLASS then
            tags[lower_id(req.Tag)] = true
        end
    end
    s.recipes = s.recipes + 1
    local r = s.recipes
    for id in pairs(ids) do
        local list = s.by_id[id] or {}
        list[#list + 1] = r
        s.by_id[id] = list
    end
    for tag in pairs(tags) do
        local list = s.by_tag[tag] or {}
        list[#list + 1] = r
        s.by_tag[tag] = list
    end
    return next(ids) ~= nil or next(tags) ~= nil
end

-- Whether an item type breaks down into another one: ItemPrefab.DeconstructItems (ItemPrefab.cs:238), an ImmutableArray,
-- a table in Lua as RequiredItems above. One that cannot be read does not, said once in the console.
local function breaks_down(prefab, pid)
    local ok, found = pcall(function()
        for _, d in ipairs(prefab.DeconstructItems) do
            if lower_id(d.ItemIdentifier) ~= pid then return true end
        end
        return false
    end)
    if not ok then
        win.log_error_once("Suggest.deconstruct", found)
        return false
    end
    return found
end

local function read_prefab(s, prefab)
    s.prefabs = s.prefabs + 1
    -- ItemPrefab.FabricationRecipes (ItemPrefab.cs:240), an ImmutableDictionary of no registered type: an IDictionary,
    -- which MoonSharp turns into a table keyed by recipe hash (ClrToScriptConversions.cs:135-137).
    local made = false
    for _, recipe in pairs(prefab.FabricationRecipes) do
        if index_recipe(s, recipe) then made = true end
    end
    local pid = lower_id(prefab.Identifier)
    local material = s.is_material(prefab)
    if material or M.DROPS[pid] ~= nil then
        -- ItemPrefab.Tags (ItemPrefab.cs:280; the tags attribute, ItemPrefab.cs:1055-1064), an ImmutableHashSet: a
        -- callable iterator, as above. A recipe's tag matches a type that has it (RequiredItemByTag.ItemPrefabs,
        -- FabricationRecipe.cs:146).
        local tags = {}
        for tag in iter_clr(prefab.Tags) do tags[#tags + 1] = lower_id(tag) end
        -- raw: it breaks down and no recipe makes it from other items.
        s.materials[#s.materials + 1] = { pid = pid, tags = tags, prefab = prefab, material = material,
            raw = material and not made and breaks_down(prefab, pid), }
    end
end

-- A Material type's N; 0 for a source (raw and used by fewer than SOURCE_RECIPES recipes). A drop's (M.DROPS), never
-- taken for a source.
local function count_material(s, m)
    local seen, n = {}, 0
    local function add(list)
        for _, r in ipairs(list or {}) do
            if not seen[r] then
                seen[r] = true
                n = n + 1
            end
        end
    end
    add(s.by_id[m.pid])
    local food = false
    for _, tag in ipairs(m.tags) do
        add(s.by_tag[tag])
        if tag == M.FOOD_TAG then food = true end
    end
    if M.DROPS[m.pid] ~= nil then s.drops[m.pid] = { n = n, food = food, } end
    if not m.material then return end
    if m.raw and n < M.SOURCE_RECIPES then n = 0 end
    s.counts[m.pid] = n
    s.prefab_of[m.pid] = m.prefab
end

-- One frame of the scan: at most SCAN_PER_FRAME item types read, then the Material types counted, stopping once
-- M.clock reaches deadline (nil: no time limit), after one item type at least. Returns whether it is done; s.counts
-- then holds N for every Material type (lower-case identifier), s.prefab_of its ItemPrefab.
function M.recipe_scan_step(s, deadline)
    local clock = M.clock
    local n = 0
    while s.reading do
        if n > 0 and (n >= M.SCAN_PER_FRAME or (deadline ~= nil and clock() >= deadline)) then return false end
        local prefab = s.next_prefab()
        if prefab == nil then
            s.reading = false
        else
            read_prefab(s, prefab)
            n = n + 1
        end
    end
    while s.mi <= #s.materials do
        if n > 0 and deadline ~= nil and clock() >= deadline then return false end
        count_material(s, s.materials[s.mi])
        s.mi = s.mi + 1
        n = n + 1
    end
    s.done = true
    return true
end

-- Whether Suggest handles an item type: it has the Material category and not the Alien one (manifest.category_set; one
-- that cannot be read is not handled). The game's alien materials have both.
function M.is_material(prefab)
    local ok, set = pcall(win.manifest.category_set, prefab.Category)
    return ok and set[material_flag] == true and not set[alien_flag]
end

-- One frame of the recipe scan (M.recipe_scan_step, M.SCAN_BUDGET of M.clock), started on the first call; nothing
-- once it is done or failed. context: the asking tab's name for the console ("Sell.suggest", "Buy.suggest"). One that
-- throws, or ends with no Material type used by any recipe, is logged once under it and leaves Suggest off for this
-- load, on both tabs.
function M.step(context)
    if state == "done" or state == "failed" then return end
    local ok, done = pcall(function()
        if scan == nil then
            scan = M.new_recipe_scan(M.is_material)
            state = "working"
        end
        return M.recipe_scan_step(scan, M.clock() + M.SCAN_BUDGET)
    end)
    if not ok then
        win.log_error_once(context, done)
        scan, state = nil, "failed"
        return
    end
    if done then
        local any = false
        for _, n in pairs(scan.counts) do
            if n >= 1 then
                any = true
                break
            end
        end
        if not any then
            win.log_error_once(context, "the recipes gave no counts (no Material type is used in a recipe)")
            scan, state = nil, "failed"
            return
        end
        counts, prefabs, drops = scan.counts, scan.prefab_of, scan.drops
        scan, state = nil, "done"
    end
end

-- The scan's state: "idle", "working", "done" or "failed".
function M.state()
    return state
end

-- N per Material type ({ [lower-case pid] = N }) and each one's ItemPrefab ({ [lower-case pid] = prefab }) once the
-- scan is done; nil before.
function M.counts()
    return counts, prefabs
end

-- The keep setting ----------------------------------------------------------------------------------------------------

-- The keep setting (a list setting, else a string one, as organize.lua finds its sort order), or nil: one not found or
-- whose lookup throws gives Normal keep levels, said once in the console.
local function find_keep()
    if ConfigService == nil or SBQ.Package == nil then return nil end
    local why = "not found"
    for _, kind in ipairs({ SettingList ~= nil and SettingList.String or false, SettingBase ~= nil and SettingBase.String or false, }) do
        if kind then
            local ok, has, setting = pcall(function()
                return ConfigService.TryGetConfig(kind, SBQ.Package, M.KEEP_SETTING)
            end)
            if ok and has == true and setting ~= nil then return setting end
            if not ok then why = "could not be read (" .. (tostring(has):match("^[^\r\n]*") or "") .. ")" end
        end
    end
    SBQ.log("setting " .. M.KEEP_SETTING .. " " .. why .. "; Suggest keeps the Normal levels.")
    return nil
end

local function value_of(setting)
    return setting.Value
end

-- The keep setting's scale (a name in M.SUGGEST_SCALES), read live; Normal when the setting is missing, unreadable or
-- another (each said once in the console).
function M.scale()
    if keep_setting == nil then return "Normal" end
    local ok, value = pcall(value_of, keep_setting)
    if not ok then
        win.log_error_once("reading " .. M.KEEP_SETTING, value)
        return "Normal"
    end
    if M.SUGGEST_SCALES[value] == nil then
        win.log_error_once("reading " .. M.KEEP_SETTING, "the value " .. tostring(value)
            .. " is not Less, Normal or More; Suggest keeps the Normal levels")
        return "Normal"
    end
    return value
end

-- window: the window's module (tablet.lua), loaded and installed. Called by each tab's install; the first call of a
-- load finds the two categories and the keep setting (said once when missing). The scan is never reset here.
function M.install(window)
    win = window
    if material_flag == nil then
        for _, c in ipairs(window.manifest.CATEGORIES) do
            if c.name == "Material" then material_flag = c.flag end
            if c.name == "Alien" then alien_flag = c.flag end
        end
    end
    if not keep_looked then
        keep_looked = true
        keep_setting = find_keep()
    end
end

return M
