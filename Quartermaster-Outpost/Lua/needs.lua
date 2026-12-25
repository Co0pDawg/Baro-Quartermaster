-- Quartermaster H&H - Outpost: what the own outpost needs, as pure rules. Counts in, amounts out: no game object is
-- touched here (transfer_tab.lua reads the game and hands the counts over), so every rule is tested offline.
--
-- Each item type is matched by its lower-case identifier or by one of its tags to at most one row of the table below
-- (M.classify); a type in no row is suggested only for a desired amount (below the table). The numbers come from Home &
-- Harbor's own economy
-- (DLC Content/Economy/Resources.xml and Items/Workstations.xml, cited per list):
--   row          kept at the outpost (target, times the scale s)              taken when above it
--   food         P x 13/3 units, at most max(79, 2P), over all food kinds      never
--   fuel         4 units per reactor; 0 with none                              never
--   plant        10 each, only with its workstation there                      never
--   ingredient   5 each with the electrician's workstation, else 0             yes
--   bench        10 each with the security ammo bench, else a material (0)     yes
--   ore          10 each with the miner's workstation, else no row             never
--   turret       6 items in all, x max(1, P/20), at least 3                    the ids the outpost makes
--   hand         60 items in all, x max(1, P/20), at least 30                  the ids the outpost makes
--   gun          9 guns in all, x max(1, P/20), at least 6 (no melee weapon)    the generated guns, normal quality
--   medicine     P/2 each, at least 4                                          yes
--   tank         max(8, P/2) each                                              yes
--   small        4 each                                                        yes
--   creature     2 each                                                        yes
--   material     0 (any other type with a materials keep level)                yes
-- A type in no row is never sent, and taken only while the sub is short of the player's desired amount of it.
-- Order of operations, one rule for all rows: the target's expression is worked out, multiplied by s (and for the
-- military rows by max(1, P/20)), rounded up, and only then raised to its minimum; a minimum is not scaled. The food cap
-- is inside the expression, so s scales it too.
-- Below a target the sub may send what it can spare (M.suggest); above it the outpost gives the surplus (full-condition
-- copies in storage that hold nothing), first "for you" up to what the sub is short of its desired amount (Quartermaster
-- 0.4.0's, the player's number for a type) or else its materials keep level, the rest "to sell".
-- Pure Lua: loaded by transfer_tab.lua with dofile, and by the tests.

local M = {}

-- The OutpostKeep setting's scale (Less, Normal, More).
M.SCALES = { Less = 0.5, Normal = 1, More = 2, }

-- The workstations whose presence changes a target (DLC Items/Workstations.xml: :172, :210, :250, :427, :27).
M.DOCTOR = "doctorsworkstation"
M.MECHANIC = "mechanicsworkstation"
M.ELECTRICIAN = "electriciansworkstation"
M.MINER = "minerworkstation"
M.AMMO_BENCH = "securityammoworkstation"
M.STATIONS = { M.DOCTOR, M.MECHANIC, M.ELECTRICIAN, M.MINER, M.AMMO_BENCH, }
-- A reactor: any item with this tag (DLC Items/Extensions/ItemExtensions.xml:45-52 burns fuel for each).
M.REACTOR_TAG = "reactor"

-- The reason a line shows after Suggest, by row (the Send side) or by share (the Take side).
M.REASONS = { food = "food", fuel = "fuel", turret = "ammo", hand = "ammo", gun = "guns", plant = "workstations",
    ingredient = "workstations", bench = "workstations", ore = "workstations", }
M.FOR_YOU = "for you"
M.TO_SELL = "to sell"

-- Lists ------------------------------------------------------------------------------------------------------------

local function set_of(list)
    local s = {}
    for _, v in ipairs(list) do s[v] = true end
    return s
end

-- Food kinds, units per item; an item of several kinds counts as the highest (Resources.xml:690-761).
M.FOOD = {
    -- luxuryfood, itemratio 0.2: the generated ids (:753-758) and the Allow tags (:760-761).
    { units = 5, ids = set_of({ "hammerheadspawnmeat_cooked", "mudraptorexhausttubes_cooked", "crawlertorso_cooked",
        "mantisroe_cooked", "potroast", "bananapudding", }), tags = set_of({ "luxuryfooditem", "mixedfooditem", }), },
    -- basicfood, itemratio 0.5 (:743-745).
    { units = 2, ids = {}, tags = set_of({ "basicfooditem", "cookedplantitem", "cookedfishitem", }), },
    -- rawplant, itemratio 1 (:700-705).
    { units = 1, ids = set_of({ "proteinbar", "energydrink", "beerbottle1", "beerbottle2", "rum", }),
        tags = set_of({ "rawplantitem", }), },
    -- rawfish, itemratio 1 (:717).
    { units = 1, ids = {}, tags = set_of({ "rawfishitem", }), },
}

-- Reactor fuel, units per full rod (Resources.xml:512-533): the ids, or the resource's own name as a tag.
M.FUEL = {
    { units = 5, ids = set_of({ "fulguriumfuelrodvolatile", }), tags = set_of({ "superfuelrod", }), },
    { units = 2, ids = set_of({ "thoriumfuelrod", "fulguriumfuelrod", }), tags = set_of({ "advancedfuelrod", }), },
    { units = 1, ids = set_of({ "fuelrod", }), tags = set_of({ "basicfuelrod", }), },
}

-- Raw plants the workstations convert (Workstations.xml:182-232), each with its workstation.
M.PLANTS = { fiberplant = M.DOCTOR, elastinplant = M.DOCTOR, aquaticpoppy = M.DOCTOR, slimebacteria = M.DOCTOR,
    yeastshroom = M.MECHANIC, }
-- Fuel ingredients the electrician's workstation turns into rods (Workstations.xml:250-290).
M.INGREDIENTS = { uranium = M.ELECTRICIAN, thorium = M.ELECTRICIAN, fulgurium = M.ELECTRICIAN, }
-- The security ammo bench's plain materials (Workstations.xml:39-125).
M.BENCH = { aluminium = M.AMMO_BENCH, steel = M.AMMO_BENCH, iron = M.AMMO_BENCH, phosphorus = M.AMMO_BENCH, }
-- The ores the miner's workstation consumes (Workstations.xml:516-641).
M.ORES = set_of({ "uraniumore", "ilmenite", "stannite", "chalcopyrite", "esperite", "titanite", "brockite", "thorianite",
    "amblygonite", "sphalerite", "pyromorphite", "quartz", "chrysoprase", "diamond", "hydroxyapatite", "galena",
    "triphylite", "langbeinite", "chamosite", "ironore", "polyhalite", "graphite", "sylvite", "lazulite", "bornite",
    "cassiterite", "cryolite", "aragonite", })

-- Military (Resources.xml:891-1013). Turret ammo: the Allow tags (:910-911).
M.TURRET_TAGS = set_of({ "ammobox", "railgunammo", })
-- Hand ammo: the generated ids (:942-961) and the Allow tags (:963-964).
M.HAND_IDS = set_of({ "revolverround", "riflebullet", "smgmagazine", "assaultriflemagazine", "shotgunshell", "scrap",
    "gloopcontainer", "kineticcarbineammocontainer", })
M.HAND_TAGS = set_of({ "handheldammo", "handgrenade", })
-- Guns: the generated ids (:990-1011), or a gun's tags: gun, rangedweapon (the harpoon gun has no gun tag) or pistolitem.
-- Not the Allow tag weapon (:1013): knives, batons, swords and axes have it too, so a melee weapon is in no row (never
-- suggested, never counted). Grenades (tag handgrenade) go to the hand row first.
M.GUN_IDS = set_of({ "revolver", "rifle", "smg", "assaultrifle", "machinepistol", "shotgun", "scrapcannon", "glooplobber",
    "gloopshotgun", "kineticcarbine", })
M.GUN_TAGS = set_of({ "gun", "rangedweapon", "pistolitem", })
-- Ammo the outpost makes itself, so its surplus may be taken: the generated ids of security_turretammo (:895-908) and
-- security_weaponammo (:942-961), and what the security ammo bench makes (Workstations.xml:39-125).
M.MAKES = set_of({ "coilgunammoboxpiercing", "coilgunammobox", "cuttinglaserammo_antiarmor", "cuttinglaserammo_basic",
    "revolverround", "riflebullet", "smgmagazine", "assaultriflemagazine", "shotgunshell", "scrap", "gloopcontainer",
    "kineticcarbineammocontainer",
    "coilgunammoboxexplosive", "chaingunammobox", "chaingunammoboxshredder", "flakcannonammobox",
    "flakcannondirectionalammobox", "flakcannonammoboxexplosive", "railgunshell", "railguncanistershell", "spear", })

-- Medicine and essentials, tanks, small goods and creature products (Resources.xml goods_essentials, workstation goods,
-- tools and creature products).
M.MEDICINE = set_of({ "antibiotics", "opium", "elastin", "organicfiber", "antibloodloss1", "antibleeding1", "antidama1", })
M.TANKS = set_of({ "oxygentank", "weldingfueltank", })
M.SMALL_IDS = set_of({ "weldingtool", "divingmask", "batterycell", })
-- Electrical wire by its tag (every colour of wire has it; signalitems.xml:80).
M.SMALL_TAGS = set_of({ "electricalwire", })
M.CREATURE = set_of({ "mucusball", "hallucinogenicbufotoxin", "chitin", "smallmudraptoregg", "peanutegg", "psilotoadegg",
    "orangeboyegg", "balloonegg", })

-- Never in any row, unless named by identifier above (fulgurium is an alien material and a fuel ingredient): genes,
-- husk eggs, alien trinkets and materials, ethanol, creature feed, diving suits, plasma cutters, screwdrivers, wrenches.
M.EXCLUDED_IDS = set_of({ "ethanol", "compactedmeatchunk", "food", "plasmacutter", "geneticmaterial_unresearched", })
M.EXCLUDED_PREFIXES = { "geneticmaterial", "huskegg", "alientrinket", }
M.EXCLUDED_TAGS = set_of({ "geneticmaterial", "smallalienartifact", "alienore", "deepdiving", "screwdriveritem",
    "wrenchitem", })

-- Classification ---------------------------------------------------------------------------------------------------

local function any_tag(tags, wanted)
    for tag in pairs(tags) do
        if wanted[tag] then return true end
    end
    return false
end

local function food_units(pid, tags)
    local best = nil
    for _, kind in ipairs(M.FOOD) do
        if (kind.ids[pid] or any_tag(tags, kind.tags)) and (best == nil or kind.units > best) then best = kind.units end
    end
    return best
end

local function fuel_units(pid, tags)
    for _, kind in ipairs(M.FUEL) do
        if kind.ids[pid] or any_tag(tags, kind.tags) then return kind.units end
    end
    return nil
end

local function is_excluded(pid, tags)
    if M.EXCLUDED_IDS[pid] or any_tag(tags, M.EXCLUDED_TAGS) then return true end
    for _, prefix in ipairs(M.EXCLUDED_PREFIXES) do
        if pid:sub(1, #prefix) == prefix then return true end
    end
    return false
end

-- The row of an item type: pid its lower-case identifier, tags a set of its lower-case tags. Returns nil (no row) or
-- { row, units (food, fuel), station (plant, ingredient, bench, ore), makes (turret, hand: the outpost makes it),
-- generated (gun: one of the generated guns) }. Named identifiers first, then the exclusions, then the tags.
function M.classify(pid, tags)
    tags = tags or {}
    local units = food_units(pid, tags)
    if units ~= nil and not is_excluded(pid, tags) then return { row = "food", units = units, } end
    if M.PLANTS[pid] then return { row = "plant", station = M.PLANTS[pid], } end
    if M.INGREDIENTS[pid] then return { row = "ingredient", station = M.INGREDIENTS[pid], } end
    if M.BENCH[pid] then return { row = "bench", station = M.BENCH[pid], } end
    if M.ORES[pid] then return { row = "ore", station = M.MINER, } end
    if M.MEDICINE[pid] then return { row = "medicine", } end
    if M.TANKS[pid] then return { row = "tank", } end
    if M.SMALL_IDS[pid] then return { row = "small", } end
    if M.CREATURE[pid] then return { row = "creature", } end
    if M.HAND_IDS[pid] then return { row = "hand", makes = M.MAKES[pid] == true, } end
    if M.GUN_IDS[pid] then return { row = "gun", generated = true, } end
    if is_excluded(pid, tags) then return nil end
    units = fuel_units(pid, tags)
    if units ~= nil then return { row = "fuel", units = units, } end
    if any_tag(tags, M.TURRET_TAGS) then return { row = "turret", makes = M.MAKES[pid] == true, } end
    if any_tag(tags, M.HAND_TAGS) then return { row = "hand", makes = M.MAKES[pid] == true, } end
    if any_tag(tags, M.GUN_TAGS) then return { row = "gun", generated = false, } end
    if any_tag(tags, M.SMALL_TAGS) then return { row = "small", } end
    return nil
end

-- Targets ----------------------------------------------------------------------------------------------------------

local ceil = math.ceil

-- Rounds up, with a hair of slack so a product such as 0.5 * 6 that lands a rounding error above a whole number stays
-- that number; + 0 turns MoonSharp's -0 for nothing needed into 0.
local function up(x)
    return ceil(x - 1e-9) + 0
end

-- The military rows' multiplier: max(1, P / 20).
local function military(p)
    return math.max(1, p / 20)
end

-- A row's target for population p, scale s, with the stations present (stations: { [id] = true }) and reactors; nil
-- when the row has no target here (a plant or ore without its station). Per item type except food, fuel and the
-- military rows (turret, hand, gun), which are for the row as a whole.
function M.target(row, station, p, s, stations, reactors)
    if row == "food" then return up(s * math.min(p * 13 / 3, math.max(79, 2 * p))) end
    if row == "fuel" then return up(s * 4 * (reactors or 0)) end
    if row == "plant" or row == "ore" then
        if not stations[station] then return nil end
        return up(s * 10)
    end
    if row == "ingredient" then return stations[station] and up(s * 5) or 0 end
    if row == "bench" then return stations[station] and up(s * 10) or 0 end
    if row == "turret" then return math.max(3, up(6 * s * military(p))) end
    if row == "hand" then return math.max(30, up(60 * s * military(p))) end
    if row == "gun" then return math.max(6, up(9 * s * military(p))) end
    if row == "medicine" then return math.max(4, up(s * p / 2)) end
    if row == "tank" then return up(s * math.max(8, p / 2)) end
    if row == "small" then return up(s * 4) end
    if row == "creature" then return up(s * 2) end
    if row == "material" then return 0 end
    return nil
end

-- What the sub keeps of a row (the Send side): { total = items in all, each = items of each type }; keep_level: the
-- type's desired amount or materials keep level (or nil). nil: the row is never sent.
local function sub_keeps(row, crew, keep_level)
    if row == "food" then return { total = 2 * crew, each = 0, } end
    if row == "fuel" then return { total = 4, each = 0, } end
    if row == "turret" then return { total = 12, each = 4, } end
    if row == "hand" then return { total = 120, each = 24, } end
    if row == "gun" then return { total = crew + 2, each = 0, } end
    if row == "plant" then return { each = 4, } end
    if row == "ore" then return { each = 0, } end
    if row == "ingredient" or row == "bench" then return { each = keep_level or 0, } end
    return nil
end

-- Which rows are counted as a whole (one target for every type in them).
local WHOLE = { food = true, fuel = true, turret = true, hand = true, gun = true, }

-- Suggest ------------------------------------------------------------------------------------------------------------

-- A side's full-condition movable copies of a type by quality, as a sorted list of qualities: ascending or descending.
local function qualities(full, descending)
    local list = {}
    for q, n in pairs(full or {}) do
        if n > 0 then list[#list + 1] = q end
    end
    table.sort(list, function(a, b)
        if descending then return a > b end
        return a < b
    end)
    return list
end

local function count_full(full, only_normal)
    local n = 0
    for q, k in pairs(full or {}) do
        if not only_normal or q == 0 then n = n + k end
    end
    return n
end

local function add_line(out, pid, q)
    local lines = out[pid]
    if lines == nil then
        lines = {}
        out[pid] = lines
    end
    local line = lines[q]
    if line == nil then
        line = {}
        lines[q] = line
    end
    return line
end

-- Takes n copies of a type from the outpost's full copies (full: { [q] = count }): first "for you", up to short (what the
-- sub is short of its target), best quality first; the rest "to sell", normal quality only (no copy above normal
-- quality is ever suggested to sell), so fewer may be taken than n. only_normal: take normal quality only (the guns).
local function take_copies(out, pid, full, n, short, only_normal)
    local left = {}
    for q, k in pairs(full or {}) do
        if not only_normal or q == 0 then left[q] = k end
    end
    local mine = math.min(n, short)
    for _, q in ipairs(qualities(left, true)) do
        if mine <= 0 then break end
        local k = math.min(mine, left[q])
        if k > 0 then
            local line = add_line(out, pid, q)
            line.for_you = (line.for_you or 0) + k
            left[q] = left[q] - k
            mine = mine - k
            n = n - k
        end
    end
    local sell = math.min(n, left[0] or 0)
    if sell > 0 then
        local line = add_line(out, pid, 0)
        line.to_sell = (line.to_sell or 0) + sell
    end
end

-- Sends n copies of a type from the sub's full copies, lowest quality first (normal only for guns).
local function send_copies(out, pid, full, n, reason, only_normal)
    for _, q in ipairs(qualities(full, false)) do
        if n <= 0 then break end
        if not only_normal or q == 0 then
            local k = math.min(n, full[q])
            if k > 0 then
                local line = add_line(out, pid, q)
                line.n = (line.n or 0) + k
                line.reason = reason
                n = n - k
            end
        end
    end
end

-- The suggestion for both sides. input:
--   population  P (at least 1)
--   reactors    reactors at the outpost
--   stations    { [workstation id] = true } of those at the outpost
--   scale       s (M.SCALES)
--   crew        the crew's size
--   types       { [lower-case pid] = { tags = { [tag] = true }, outpost = side, sub = side } }, a side being
--               { all = copies not carried with condition above 0, cond = the sum of those copies' condition (0 to 1;
--               the fuel rows' units), full = { [quality] = full-condition copies in storage or loose in a room that
--               hold nothing } }
--   keep(pid)   the type's target, whether it is a player desired amount (optional), and whether it has a materials
--               keep level (optional, defaults to true when a non-custom target is given); nil when none.
--   carried     { [pid] = copies the crew and bodies aboard carry that are not empty }, of every type (nil: none). Only a
--               desired amount counts them, as the Manifest does; every other type's keep leaves them out.
-- Returns { take = { [pid] = { [q] = { for_you, to_sell } } }, send = { [pid] = { [q] = { n, reason } } }, rows =
-- { [pid] = { row, target (per type, or the row's for food, fuel and military) } } }.
function M.suggest(input)
    local p = math.max(1, input.population or 1)
    local s = input.scale or 1
    local stations = input.stations or {}
    local crew = input.crew or 0
    local keep = input.keep or function() return nil end
    local take, send, rows = {}, {}, {}
    local whole = {} -- row -> { pids }
    local custom_take, custom_take_n = {}, 0
    local pids, pids_n = {}, 0
    for pid in pairs(input.types) do
        pids_n = pids_n + 1
        pids[pids_n] = pid
    end
    table.sort(pids)
    for _, pid in ipairs(pids) do
        local t = input.types[pid]
        local k, custom, is_mat = keep(pid)
        local rule = M.classify(pid, t.tags)
        local has_mat = is_mat == true or (not custom and k ~= nil)
        if rule == nil and has_mat and not is_excluded(pid, t.tags or {}) then rule = { row = "material", } end
        local target = rule ~= nil and M.target(rule.row, rule.station, p, s, stations, input.reactors) or nil
        if rule ~= nil and target ~= nil then
            rows[pid] = { row = rule.row, target = target, rule = rule, }
            if WHOLE[rule.row] then
                whole[rule.row] = whole[rule.row] or {}
                local list = whole[rule.row]
                list[#list + 1] = pid
            end
        elseif rule == nil and custom == true and k ~= nil and k > 0 and not is_excluded(pid, t.tags or {}) then
            custom_take_n = custom_take_n + 1
            custom_take[custom_take_n] = pid
        end
    end

    local function side(pid, name)
        return input.types[pid][name] or { all = 0, cond = 0, full = {}, }
    end

    -- What the sub has of a type, against its target: the carried copies too when the target is a desired amount.
    local carried = input.carried or {}
    local function aboard(pid, custom)
        return (side(pid, "sub").all or 0) + (custom == true and carried[pid] or 0)
    end
    -- How many the sub is short of a type's target, and whether that is a desired amount.
    local function short_of(pid)
        local k, custom = keep(pid)
        return math.max(0, (k or 0) - aboard(pid, custom)), custom == true
    end
    -- The full copies the sub can spare of a type (may be negative): beyond its desired amount, else beyond each.
    local function spare_of(pid, each, only_normal)
        local k, custom = keep(pid)
        if custom == true and k ~= nil then each = k end
        return math.min(count_full(side(pid, "sub").full, only_normal), aboard(pid, custom) - each)
    end

    -- Per-type rows.
    for _, pid in ipairs(pids) do
        local r = rows[pid]
        if r ~= nil and not WHOLE[r.row] then
            local out, sub = side(pid, "outpost"), side(pid, "sub")
            local have = out.all or 0
            if have > r.target then
                if r.row ~= "plant" and r.row ~= "ore" then
                    local n = math.min(have - r.target, count_full(out.full, false))
                    if n > 0 then take_copies(take, pid, out.full, n, (short_of(pid)), false) end
                end
            elseif have < r.target then
                local keeps = sub_keeps(r.row, crew, (keep(pid)))
                if keeps ~= nil then
                    local n = math.min(r.target - have, spare_of(pid, keeps.each, false))
                    if n > 0 then send_copies(send, pid, sub.full, n, M.REASONS[r.row], false) end
                end
            end
        end
    end

    -- Types with a desired amount and no row of their own: taken only up to what the sub is short of, never to sell.
    for i = 1, custom_take_n do
        local pid = custom_take[i]
        local out = side(pid, "outpost")
        local n = math.min((short_of(pid)), count_full(out.full, false))
        if n > 0 then take_copies(take, pid, out.full, n, n, false) end
    end

    -- Whole rows: one target over every type in the row.
    for row, list in pairs(whole) do
        local target = rows[list[1]].target
        local have = 0
        for _, pid in ipairs(list) do
            local out = side(pid, "outpost")
            if row == "food" then
                have = have + (out.all or 0) * rows[pid].rule.units
            elseif row == "fuel" then
                have = have + (out.cond or 0) * rows[pid].rule.units
            else
                have = have + (out.all or 0)
            end
        end
        local only_normal = row == "gun"
        if have > target then
            -- The surplus, from the types the outpost makes itself (the generated guns for guns), most copies first;
            -- food and fuel make none, so they are never taken.
            local cands = {}
            for _, pid in ipairs(list) do
                local rule = rows[pid].rule
                if (row == "gun" and rule.generated) or (row ~= "gun" and rule.makes) then
                    local n = count_full(side(pid, "outpost").full, only_normal)
                    if n > 0 then cands[#cands + 1] = { pid = pid, n = n, } end
                end
            end
            table.sort(cands, function(a, b)
                if a.n ~= b.n then return a.n > b.n end
                return a.pid < b.pid
            end)
            -- First what the sub is short of the player's numbers, so no other type's copies to sell use it up; the
            -- rest in the same order.
            local surplus = have - target
            for _, c in ipairs(cands) do
                local short, custom = short_of(c.pid)
                c.short, c.take = short, custom and math.min(surplus, c.n, short) or 0
                surplus = surplus - c.take
            end
            for _, c in ipairs(cands) do
                local more = math.min(surplus, c.n - c.take)
                surplus = surplus - more
                local n = c.take + more
                if n > 0 then take_copies(take, c.pid, side(c.pid, "outpost").full, n, c.short, only_normal) end
            end
        elseif have < target then
            local keeps = sub_keeps(row, crew, nil)
            local total = 0
            local cands = {}
            for _, pid in ipairs(list) do
                local sub = side(pid, "sub")
                -- Fuel: the spare rods only. One in a reactor (or part burnt) is not one the sub has left in storage.
                -- Carried copies are in no row's total, with a desired amount or not: it keeps more aboard, not less.
                total = total + (row == "fuel" and count_full(sub.full, false) or sub.all or 0)
                local spare = spare_of(pid, keeps.each, only_normal)
                if spare > 0 then cands[#cands + 1] = { pid = pid, n = spare, units = rows[pid].rule.units or 1, } end
            end
            table.sort(cands, function(a, b)
                if a.n ~= b.n then return a.n > b.n end
                return a.pid < b.pid
            end)
            local spare_left = math.max(0, total - keeps.total)
            local short = target - have
            for _, c in ipairs(cands) do
                if short <= 0 or spare_left <= 0 then break end
                local n = math.min(c.n, spare_left, up(short / c.units))
                if n > 0 then
                    send_copies(send, c.pid, side(c.pid, "sub").full, n, M.REASONS[row], only_normal)
                    spare_left = spare_left - n
                    short = short - n * c.units
                end
            end
        end
    end
    return { take = take, send = send, rows = rows, }
end

return M
