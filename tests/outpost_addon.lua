-- Offline tests for the add-on Quartermaster H&H - Outpost (Quartermaster-Outpost/). Run by tests/run_tests.lua, which
-- passes its harness (h): run_test (it obeys QM_PART), check, eq, the stub world helpers, and the paths.

return function(h)
    local run_test, check, eq = h.run_test, h.check, h.eq
    local addon_dir = h.addon_dir
    local needs = dofile(addon_dir .. "/Lua/needs.lua")

    -- =============================================================================================================
    -- needs.lua: the amounts table, row by row
    -- =============================================================================================================

    local function set_of(list)
        local s = {}
        for _, v in ipairs(list or {}) do s[v] = true end
        return s
    end

    -- A side: all copies (condition above 0, not carried), the condition sum (fuel units), and the full-condition
    -- movable copies by quality ({ [q] = n }; a number n means n of quality 0).
    local function side(all, full, cond)
        if type(full) == "number" then full = { [0] = full, } end
        return { all = all, full = full or {}, cond = cond or all, }
    end

    -- A suggestion as text: "take pid q for_you/to_sell; ... | send pid q n reason; ...", sorted.
    local function as_text(result)
        local function lines(tbl, fmt)
            local out = {}
            local pids = {}
            for pid in pairs(tbl) do pids[#pids + 1] = pid end
            table.sort(pids)
            for _, pid in ipairs(pids) do
                local qs = {}
                for q in pairs(tbl[pid]) do qs[#qs + 1] = q end
                table.sort(qs)
                for _, q in ipairs(qs) do out[#out + 1] = fmt(pid, q, tbl[pid][q]) end
            end
            return table.concat(out, "; ")
        end
        return "take " .. lines(result.take, function(pid, q, l)
            return pid .. " q" .. q .. " " .. (l.for_you or 0) .. "/" .. (l.to_sell or 0)
        end) .. " | send " .. lines(result.send, function(pid, q, l)
            return pid .. " q" .. q .. " " .. l.n .. " " .. l.reason
        end)
    end

    -- input: { p, s, crew, reactors, stations = { ids }, keep = { [pid] = level }, custom = { [pid] = n },
    -- types = { [pid] = { tags = { }, outpost = side, sub = side } } }
    local function suggest(input)
        local keep = input.keep or {}
        local custom = input.custom or {}
        local types = {}
        for pid, t in pairs(input.types) do
            types[pid] = { tags = set_of(t.tags), outpost = t.outpost, sub = t.sub, }
        end
        return needs.suggest({ population = input.p or 15, scale = input.s or 1, crew = input.crew or 4,
            reactors = input.reactors or 0, stations = set_of(input.stations), types = types, carried = input.carried,
            keep = function(pid)
                if custom[pid] ~= nil then return custom[pid], true, keep[pid] ~= nil end
                return keep[pid], false, keep[pid] ~= nil
            end, })
    end

    run_test("ON1 targets: every row at scales 0.5, 1 and 2 and populations 1, 15, 20 and 50, with its station there or "
        .. "not (the scale applies before the minimum, and to the food cap)", function()
        local all = set_of(needs.STATIONS)
        local none = {}
        local function t(row, station, p, s, stations, reactors)
            return tostring(needs.target(row, station, p, s, stations, reactors))
        end
        local function grid(row, station, stations, reactors)
            local out = {}
            for _, p in ipairs({ 1, 15, 20, 50, }) do
                local per = {}
                for _, s in ipairs({ 0.5, 1, 2, }) do per[#per + 1] = t(row, station, p, s, stations, reactors) end
                out[#out + 1] = "P" .. p .. ":" .. table.concat(per, ",")
            end
            return table.concat(out, " ")
        end
        -- Food: P x 13/3 units, at most max(79, 2P), times s, rounded up.
        eq("ON1 food", grid("food", nil, none), "P1:3,5,9 P15:33,65,130 P20:40,79,158 P50:50,100,200")
        -- Fuel: 4 units per reactor; 0 with none.
        eq("ON1 fuel, one reactor", grid("fuel", nil, none, 1), "P1:2,4,8 P15:2,4,8 P20:2,4,8 P50:2,4,8")
        eq("ON1 fuel, two reactors", t("fuel", nil, 15, 1, none, 2), "8")
        eq("ON1 fuel, no reactor", grid("fuel", nil, none, 0), "P1:0,0,0 P15:0,0,0 P20:0,0,0 P50:0,0,0")
        -- Raw plants and ores: 10 each with their station, else none.
        eq("ON1 plant, station", grid("plant", needs.DOCTOR, all), "P1:5,10,20 P15:5,10,20 P20:5,10,20 P50:5,10,20")
        eq("ON1 plant, no station", grid("plant", needs.DOCTOR, none), "P1:nil,nil,nil P15:nil,nil,nil P20:nil,nil,nil "
            .. "P50:nil,nil,nil")
        eq("ON1 ore, station", grid("ore", needs.MINER, all), "P1:5,10,20 P15:5,10,20 P20:5,10,20 P50:5,10,20")
        eq("ON1 ore, no station", t("ore", needs.MINER, 15, 1, none), "nil")
        -- Fuel ingredients: 5 each with the electrician's station, else 0; bench materials 10, else 0.
        eq("ON1 ingredient, station", grid("ingredient", needs.ELECTRICIAN, all), "P1:3,5,10 P15:3,5,10 P20:3,5,10 "
            .. "P50:3,5,10")
        eq("ON1 ingredient, no station", t("ingredient", needs.ELECTRICIAN, 15, 2, none), "0")
        eq("ON1 bench, station", grid("bench", needs.AMMO_BENCH, all), "P1:5,10,20 P15:5,10,20 P20:5,10,20 P50:5,10,20")
        eq("ON1 bench, no station", t("bench", needs.AMMO_BENCH, 15, 2, none), "0")
        -- Military: times s and max(1, P/20), rounded up, then the minimum (not scaled).
        eq("ON1 turret", grid("turret", nil, none), "P1:3,6,12 P15:3,6,12 P20:3,6,12 P50:8,15,30")
        eq("ON1 hand", grid("hand", nil, none), "P1:30,60,120 P15:30,60,120 P20:30,60,120 P50:75,150,300")
        eq("ON1 gun", grid("gun", nil, none), "P1:6,9,18 P15:6,9,18 P20:6,9,18 P50:12,23,45")
        -- Medicine P/2 each, at least 4; tanks max(8, P/2); small goods 4; creature products 2; materials 0.
        eq("ON1 medicine", grid("medicine", nil, none), "P1:4,4,4 P15:4,8,15 P20:5,10,20 P50:13,25,50")
        eq("ON1 tank", grid("tank", nil, none), "P1:4,8,16 P15:4,8,16 P20:5,10,20 P50:13,25,50")
        eq("ON1 small", grid("small", nil, none), "P1:2,4,8 P15:2,4,8 P20:2,4,8 P50:2,4,8")
        eq("ON1 creature", grid("creature", nil, none), "P1:1,2,4 P15:1,2,4 P20:1,2,4 P50:1,2,4")
        eq("ON1 material", grid("material", nil, none), "P1:0,0,0 P15:0,0,0 P20:0,0,0 P50:0,0,0")
        -- A minimum binds below the scales on offer: 3 turret items, 30 hand items, 6 guns.
        eq("ON1 military minimums at scale 0.25", t("turret", nil, 1, 0.25, none) .. "," .. t("hand", nil, 1, 0.25, none)
            .. "," .. t("gun", nil, 1, 0.25, none), "3,30,6")
        eq("ON1 the scales", needs.SCALES.Less .. "/" .. needs.SCALES.Normal .. "/" .. needs.SCALES.More, "0.5/1/2")
    end)

    run_test("ON2 rows: by identifier or tag, the highest food kind, the exclusions, named identifiers before them",
        function()
        local function row(pid, tags)
            local r = needs.classify(pid, set_of(tags))
            if r == nil then return "nil" end
            local extra = r.units or r.station or (r.makes ~= nil and tostring(r.makes)) or (r.generated ~= nil
                and tostring(r.generated)) or ""
            return r.row .. (extra ~= "" and (":" .. tostring(extra)) or "")
        end
        local cases = {
            { "potroast", { "mixedfooditem", }, "food:5", },
            { "hammerheadspawnmeat_cooked", { "luxuryfooditem", }, "food:5", },
            { "grainbowlfish", { "mixedfooditem", }, "food:5", },
            { "mantisroe", { "basicfooditem", "food", }, "food:2", },
            { "greengrasp_cooked", { "cookedplantitem", }, "food:2", },
            { "ferrulusflesh_cooked", { "cookedfishitem", }, "food:2", },
            { "banana", { "rawplantitem", }, "food:1", },
            { "proteinbar", { "medical", }, "food:1", },
            { "rum", {}, "food:1", },
            { "ashacleviscera", { "rawfishitem", }, "food:1", },
            -- A raw plant that is also cooked luxury: the highest kind.
            { "mixed", { "rawplantitem", "luxuryfooditem", }, "food:5", },
            { "fuelrod", { "reactorfuel", }, "fuel:1", },
            { "thoriumfuelrod", {}, "fuel:2", },
            { "fulguriumfuelrod", {}, "fuel:2", },
            { "fulguriumfuelrodvolatile", {}, "fuel:5", },
            { "modrod", { "superfuelrod", }, "fuel:5", },
            { "fiberplant", {}, "plant:doctorsworkstation", },
            { "yeastshroom", {}, "plant:mechanicsworkstation", },
            { "uranium", {}, "ingredient:electriciansworkstation", },
            -- An alien material, yet named as a fuel ingredient.
            { "fulgurium", { "alienore", "ore", }, "ingredient:electriciansworkstation", },
            { "steel", {}, "bench:securityammoworkstation", },
            { "ironore", { "ore", }, "ore:minerworkstation", },
            { "aragonite", {}, "ore:minerworkstation", },
            { "coilgunammobox", { "ammobox", }, "turret:true", },
            { "railgunshell", { "railgunammo", }, "turret:true", },
            { "pulselaserammobox", { "ammobox", }, "turret:false", },
            { "revolverround", { "handheldammo", }, "hand:true", },
            { "scrap", {}, "hand:true", },
            { "spear", { "handheldammo", }, "hand:true", },
            { "fraggrenade", { "handgrenade", "weapon", }, "hand:false", },
            { "stungundart", { "handheldammo", }, "hand:false", },
            { "revolver", { "weapon", }, "gun:true", },
            { "kineticcarbine", { "weapon", }, "gun:true", },
            -- A gun by its tags (gun, rangedweapon, pistolitem); the tag weapon alone is a melee weapon: no row.
            { "handcannon", { "weapon", "gun", "pistolitem", }, "gun:false", },
            { "harpoongun", { "weapon", "rangedweapon", "mountableweapon", }, "gun:false", },
            { "alienpistol", { "weapon", "pistolitem", }, "gun:false", },
            { "divingknife", { "weapon", }, "nil", },
            { "stunbaton", { "weapon", "mountableweapon", }, "nil", },
            { "antibiotics", {}, "medicine", },
            { "elastin", {}, "medicine", },
            { "oxygentank", {}, "tank", },
            { "weldingfueltank", {}, "tank", },
            { "weldingtool", { "mountableweapon", }, "small", },
            { "batterycell", {}, "small", },
            { "wire", { "electricalwire", }, "small", },
            { "redwire", { "electricalwire", }, "small", },
            { "balloonegg", { "monsterfood", }, "creature", },
            { "chitin", {}, "creature", },
            -- Never in a row.
            { "ethanol", { "medical", }, "nil", },
            { "compactedmeatchunk", {}, "nil", },
            { "food", {}, "nil", },
            { "geneticmaterialhusk", { "geneticmaterial", }, "nil", },
            { "geneticmaterial_unresearched", {}, "nil", },
            { "huskeggsbasic", {}, "nil", },
            { "alientrinket2", { "smallalienartifact", }, "nil", },
            { "physicorium", { "alienore", }, "nil", },
            { "divingsuit", { "deepdiving", }, "nil", },
            { "plasmacutter", {}, "nil", },
            -- Excluded before the tag rows: a plasma cutter tagged as a weapon is still in no row.
            { "plasmacutter", { "weapon", "tool", }, "nil", },
            { "screwdriver", { "screwdriveritem", }, "nil", },
            { "wrenchhardened", { "wrenchitem", }, "nil", },
            { "titanium", {}, "nil", },
        }
        for _, c in ipairs(cases) do eq("ON2 " .. c[1], row(c[1], c[2]), c[3]) end
    end)

    -- Each per-type row: below target the sub sends what it can spare, at target nothing, above it the outpost gives the
    -- surplus (for you up to the sub's keep shortfall, the rest to sell, normal quality only).
    run_test("ON3 per-type rows below, at and above target", function()
        local function one(pid, tags, outpost, sub, extra)
            local input = { p = 15, s = 1, crew = 4, stations = needs.STATIONS, types = {
                [pid] = { tags = tags, outpost = outpost, sub = sub, }, }, }
            for k, v in pairs(extra or {}) do input[k] = v end
            return as_text(suggest(input))
        end
        -- Raw plant (target 10 with the doctor's station; the sub keeps 4; never taken).
        eq("ON3 plant below", one("fiberplant", {}, side(6, 6), side(20, 20)), "take  | send fiberplant q0 4 workstations")
        eq("ON3 plant below, the sub keeps 4", one("fiberplant", {}, side(6, 6), side(7, 7)),
            "take  | send fiberplant q0 3 workstations")
        eq("ON3 plant at", one("fiberplant", {}, side(10, 10), side(20, 20)), "take  | send ")
        eq("ON3 plant above: never taken", one("fiberplant", {}, side(30, 30), side(0, 0)), "take  | send ")
        eq("ON3 plant, no station: no row", one("fiberplant", {}, side(0, 0), side(20, 20), { stations = {}, }),
            "take  | send ")
        -- Fuel ingredient (5 with the electrician's station, else 0; the sub keeps its keep level).
        eq("ON3 ingredient below", one("uranium", {}, side(2, 2), side(10, 10), { keep = { uranium = 8, }, }),
            "take  | send uranium q0 2 workstations")
        eq("ON3 ingredient at", one("uranium", {}, side(5, 5), side(10, 10)), "take  | send ")
        eq("ON3 ingredient above: for you up to the keep shortfall, the rest to sell",
            one("uranium", {}, side(12, 12), side(3, 3), { keep = { uranium = 8, }, }), "take uranium q0 5/2 | send ")
        eq("ON3 ingredient, no station: all of it", one("uranium", {}, side(4, 4), side(0, 0), { stations = {}, }),
            "take uranium q0 0/4 | send ")
        -- Bench material (10 with the bench, else the materials row).
        eq("ON3 bench below", one("steel", {}, side(4, 4), side(9, 9)), "take  | send steel q0 6 workstations")
        eq("ON3 bench at", one("steel", {}, side(10, 10), side(9, 9)), "take  | send ")
        eq("ON3 bench above", one("steel", {}, side(13, 13), side(0, 0)), "take steel q0 0/3 | send ")
        eq("ON3 bench, no bench: a material, all of it", one("steel", {}, side(3, 3), side(9, 9), { stations = {}, }),
            "take steel q0 0/3 | send ")
        -- Ore (10 with the miner's station; the sub keeps none; never taken).
        eq("ON3 ore below", one("ironore", { "ore", }, side(3, 3), side(4, 4)), "take  | send ironore q0 4 workstations")
        eq("ON3 ore at", one("ironore", { "ore", }, side(10, 10), side(4, 4)), "take  | send ")
        eq("ON3 ore above: never", one("ironore", { "ore", }, side(30, 30), side(4, 4)), "take  | send ")
        eq("ON3 ore, no station: not listed", one("ironore", { "ore", }, side(0, 0), side(4, 4), { stations = {}, }),
            "take  | send ")
        -- Medicine (P/2 = 8 at P 15; never sent).
        eq("ON3 medicine below: never sent", one("antibiotics", {}, side(1, 1), side(30, 30)), "take  | send ")
        eq("ON3 medicine at", one("antibiotics", {}, side(8, 8), side(0, 0)), "take  | send ")
        eq("ON3 medicine above", one("antibiotics", {}, side(11, 11), side(0, 0)), "take antibiotics q0 0/3 | send ")
        eq("ON3 medicine above at P 50: target 25", one("antibiotics", {}, side(30, 30), side(0, 0), { p = 50, }),
            "take antibiotics q0 0/5 | send ")
        -- Tanks (max(8, P/2)); small goods (4); creature products (2).
        eq("ON3 tank above", one("oxygentank", {}, side(10, 10), side(0, 0)), "take oxygentank q0 0/2 | send ")
        eq("ON3 tank at", one("oxygentank", {}, side(8, 8), side(0, 0)), "take  | send ")
        eq("ON3 tank below: never sent", one("oxygentank", {}, side(2, 2), side(30, 30)), "take  | send ")
        eq("ON3 small above", one("wire", { "electricalwire", }, side(9, 9), side(0, 0)), "take wire q0 0/5 | send ")
        eq("ON3 small at", one("weldingtool", {}, side(4, 4), side(0, 0)), "take  | send ")
        eq("ON3 small below: never sent", one("weldingtool", {}, side(0, 0), side(9, 9)), "take  | send ")
        eq("ON3 creature above", one("chitin", {}, side(5, 5), side(0, 0)), "take chitin q0 0/3 | send ")
        eq("ON3 creature at", one("chitin", {}, side(2, 2), side(0, 0)), "take  | send ")
        eq("ON3 creature below: never sent", one("chitin", {}, side(0, 0), side(9, 9)), "take  | send ")
        -- Materials (any other type with a keep level): target 0.
        eq("ON3 material: all of it, for you up to the keep shortfall", one("titanium", {}, side(10, 10), side(4, 4),
            { keep = { titanium = 8, }, }), "take titanium q0 4/6 | send ")
        eq("ON3 material, the sub at its keep: all to sell", one("titanium", {}, side(3, 3), side(8, 8),
            { keep = { titanium = 8, }, }), "take titanium q0 0/3 | send ")
        eq("ON3 a type in no row and no keep level: nothing", one("titanium", {}, side(10, 10), side(0, 0)), "take  | send ")
        -- Only full-condition copies in storage are taken; the target counts every copy.
        eq("ON3 surplus capped at the full copies", one("antibiotics", {}, side(20, 3), side(0, 0)),
            "take antibiotics q0 0/3 | send ")
        -- Quality: for you best first; above normal never to sell.
        eq("ON3 qualities: for you best first, to sell only normal", one("titanium", {}, side(10, { [0] = 4, [1] = 3,
            [3] = 3, }), side(0, 0), { keep = { titanium = 5, }, }), "take titanium q0 0/4; titanium q1 2/0; titanium q3 3/0 | send ")
        -- Sending: lowest quality first.
        eq("ON3 sending: lowest quality first", one("steel", {}, side(8, 8), side(10, { [0] = 1, [2] = 9, })),
            "take  | send steel q0 1 workstations; steel q2 1 workstations")
    end)

    run_test("ON4 food: units over every kind, the cap, the crew's keep, largest spare first, never past the shortfall",
        function()
        -- P 15, s 1: target 65 units. The outpost: 10 basic (20 units) + 5 luxury (25) = 45, so 20 units short.
        local base = {
            mantisroe = { tags = { "basicfooditem", }, outpost = side(10, 10), sub = side(0, 0), },
            potroast = { tags = { "mixedfooditem", }, outpost = side(5, 5), sub = side(10, 10), },
            banana = { tags = { "rawplantitem", }, outpost = side(0, 0), sub = side(20, 20), },
        }
        eq("ON4 below: the banana has the largest spare", as_text(suggest({ crew = 4, types = base, })),
            "take  | send banana q0 20 food")
        base.banana = nil
        eq("ON4 below: 20 units of luxury food is 4 items", as_text(suggest({ crew = 2, types = base, })),
            "take  | send potroast q0 4 food")
        -- The crew keeps 2 items each: 5 crew keep all 10.
        eq("ON4 the crew's keep", as_text(suggest({ crew = 5, types = base, })), "take  | send ")
        eq("ON4 the crew's keep, part", as_text(suggest({ crew = 4, p = 50, types = base, })), "take  | send potroast q0 2 food")
        -- At target (65 units): nothing; above: never taken.
        base.mantisroe.outpost = side(20, 20)
        eq("ON4 at", as_text(suggest({ crew = 0, types = base, })), "take  | send ")
        base.mantisroe.outpost = side(60, 60)
        eq("ON4 above: never taken", as_text(suggest({ crew = 0, types = base, })), "take  | send ")
        -- The cap at P 20: 79 units. 39 basic (78 units) is short by one: one banana.
        local capped = {
            mantisroe = { tags = { "basicfooditem", }, outpost = side(39, 39), sub = side(0, 0), },
            banana = { tags = { "rawplantitem", }, outpost = side(0, 0), sub = side(9, 9), },
        }
        eq("ON4 the cap", as_text(suggest({ p = 20, crew = 0, types = capped, })), "take  | send banana q0 1 food")
        eq("ON4 the cap at Less: 40 units, none short", as_text(suggest({ p = 20, s = 0.5, crew = 0, types = capped, })),
            "take  | send ")
    end)

    run_test("ON5 reactor fuel: condition counts, 4 units per reactor, the sub keeps 4 rods, never taken", function()
        local types = {
            fuelrod = { tags = { "reactorfuel", }, outpost = side(1, 0, 0.5), sub = side(3, 3), },
            thoriumfuelrod = { tags = {}, outpost = side(1, 1, 1), sub = side(3, 3), },
        }
        -- 0.5 + 2 = 2.5 of 4: 1.5 short; the sub may spare 2 of its 6; the fuel rods first (a tie, by name).
        eq("ON5 below", as_text(suggest({ reactors = 1, types = types, })), "take  | send fuelrod q0 2 fuel")
        eq("ON5 no reactor: nothing", as_text(suggest({ reactors = 0, types = types, })), "take  | send ")
        types.thoriumfuelrod.outpost = side(2, 2, 2)
        eq("ON5 at (4.5 of 4)", as_text(suggest({ reactors = 1, types = types, })), "take  | send ")
        types.thoriumfuelrod.outpost = side(9, 9, 9)
        eq("ON5 above: never taken", as_text(suggest({ reactors = 1, types = types, })), "take  | send ")
        types.thoriumfuelrod.outpost = side(0, 0, 0)
        types.fuelrod.sub = side(4, 4)
        types.thoriumfuelrod.sub = side(0, 0)
        eq("ON5 the sub keeps 4 rods", as_text(suggest({ reactors = 2, types = types, })), "take  | send ")
        -- 4 more in its reactor: the 4 in storage still stay; with 6 in storage, 2 may go.
        types.fuelrod.sub = side(8, 4)
        eq("ON5 rods in the reactor are not spares", as_text(suggest({ reactors = 2, types = types, })), "take  | send ")
        types.fuelrod.sub = side(10, 6)
        eq("ON5 two over the four spares", as_text(suggest({ reactors = 2, types = types, })),
            "take  | send fuelrod q0 2 fuel")
    end)

    run_test("ON6 the military rows: one target per row, the outpost's own ids taken, the sub's keeps", function()
        -- Turret ammo: target 6 at P 15.
        local turret = {
            coilgunammobox = { tags = { "ammobox", }, outpost = side(5, 5), sub = side(10, 10), },
            pulselaserammobox = { tags = { "ammobox", }, outpost = side(0, 0), sub = side(10, 10), },
        }
        eq("ON6 turret below: one, from the largest spare (a tie: by name)", as_text(suggest({ types = turret, })),
            "take  | send coilgunammobox q0 1 ammo")
        turret.coilgunammobox.outpost = side(6, 6)
        eq("ON6 turret at", as_text(suggest({ types = turret, })), "take  | send ")
        turret.coilgunammobox.outpost = side(9, 9)
        turret.pulselaserammobox.outpost = side(4, 4)
        eq("ON6 turret above: only what the outpost makes", as_text(suggest({ types = turret, })),
            "take coilgunammobox q0 0/7 | send ")
        turret.coilgunammobox.outpost = side(2, 2)
        turret.pulselaserammobox.outpost = side(0, 0)
        turret.coilgunammobox.sub = side(5, 5)
        turret.pulselaserammobox.sub = side(6, 6)
        -- 4 short; the sub keeps 4 of each and 12 in all: it can spare 0 in all (11 - 12).
        eq("ON6 turret: the sub keeps 12 in all", as_text(suggest({ types = turret, })), "take  | send ")
        turret.pulselaserammobox.sub = side(9, 9)
        -- 14 aboard: 2 to spare in all; spares 1 and 5: pulse laser first.
        eq("ON6 turret: 4 of each, 12 in all", as_text(suggest({ types = turret, })),
            "take  | send pulselaserammobox q0 2 ammo")
        -- The sub keeps 4 of each type: four types of 5 (20 aboard, 8 to spare in all) give 1 each.
        local four = {
            coilgunammobox = { tags = { "ammobox", }, outpost = side(2, 2), sub = side(5, 5), },
            flakammobox = { tags = { "ammobox", }, outpost = side(0, 0), sub = side(5, 5), },
            pulselaserammobox = { tags = { "ammobox", }, outpost = side(0, 0), sub = side(5, 5), },
            railgunshell = { tags = { "railgunammo", }, outpost = side(0, 0), sub = side(5, 5), },
        }
        eq("ON6 turret: 4 of each type kept", as_text(suggest({ types = four, })),
            "take  | send coilgunammobox q0 1 ammo; flakammobox q0 1 ammo; pulselaserammobox q0 1 ammo; "
            .. "railgunshell q0 1 ammo")
        -- At P 50 the target is 15.
        turret.coilgunammobox.outpost = side(15, 15)
        eq("ON6 turret at P 50: at", as_text(suggest({ p = 50, types = turret, })), "take  | send ")

        -- Hand ammo: target 60; the sub keeps 120 and 24 each.
        local hand = {
            revolverround = { tags = { "handheldammo", }, outpost = side(50, 50), sub = side(130, 130), },
            fraggrenade = { tags = { "handgrenade", "weapon", }, outpost = side(0, 0), sub = side(0, 0), },
        }
        eq("ON6 hand below", as_text(suggest({ types = hand, })), "take  | send revolverround q0 10 ammo")
        hand.revolverround.sub = side(125, 125)
        eq("ON6 hand: the sub keeps 120", as_text(suggest({ types = hand, })), "take  | send revolverround q0 5 ammo")
        hand.revolverround.outpost = side(60, 60)
        eq("ON6 hand at", as_text(suggest({ types = hand, })), "take  | send ")
        hand.revolverround.outpost = side(70, 70)
        hand.fraggrenade.outpost = side(5, 5)
        eq("ON6 hand above: grenades are not made there", as_text(suggest({ types = hand, })),
            "take revolverround q0 0/15 | send ")
        eq("ON6 hand above at Less: target 30", as_text(suggest({ s = 0.5, types = hand, })),
            "take revolverround q0 0/45 | send ")

        -- Guns: target 9; normal quality only, the generated ones only; the sub keeps crew + 2.
        local guns = {
            revolver = { tags = { "weapon", }, outpost = side(8, { [0] = 8, }), sub = side(10, { [0] = 3, [2] = 7, }), },
            divingknife = { tags = { "weapon", }, outpost = side(0, 0), sub = side(0, 0), },
        }
        eq("ON6 guns below: normal quality only", as_text(suggest({ crew = 4, types = guns, })),
            "take  | send revolver q0 1 guns")
        guns.revolver.sub = side(6, { [0] = 3, [2] = 3, })
        eq("ON6 guns: the sub keeps crew + 2", as_text(suggest({ crew = 4, types = guns, })), "take  | send ")
        guns.revolver.outpost = side(9, 9)
        eq("ON6 guns at", as_text(suggest({ crew = 4, types = guns, })), "take  | send ")
        guns.revolver.outpost = side(14, { [0] = 2, [1] = 9, })
        guns.divingknife.outpost = side(3, 3)
        eq("ON6 guns above: the generated ones, normal quality", as_text(suggest({ crew = 4, types = guns, })),
            "take revolver q0 0/2 | send ")
        -- Only normal-quality guns either way: 3 normal aboard of 20 are all sent for 9 short; for you, only the 2
        -- normal ones of 11 above target.
        local good = {
            revolver = { tags = { "weapon", }, outpost = side(0, 0), sub = side(20, { [0] = 3, [2] = 17, }), },
        }
        eq("ON6 guns sent: normal quality only", as_text(suggest({ crew = 4, types = good, })),
            "take  | send revolver q0 3 guns")
        good.revolver = { tags = { "weapon", }, outpost = side(14, { [0] = 2, [1] = 9, }), sub = side(0, 0), }
        eq("ON6 guns for you: normal quality only", as_text(suggest({ crew = 4, keep = { revolver = 5, }, types = good, })),
            "take revolver q0 2/0 | send ")
        eq("ON6 guns above at P 50: target 23", as_text(suggest({ p = 50, crew = 4, types = guns, })), "take  | send ")
        -- Knives are no guns: nine revolvers and nine knives are nine guns, at the target, so nothing to sell; a harpoon
        -- gun (no gun tag) is a gun, so with it the outpost has one revolver over.
        local armory = {
            revolver = { tags = { "weapon", "gun", }, outpost = side(9, 9), sub = side(0, 0), },
            divingknife = { tags = { "weapon", }, outpost = side(9, 9), sub = side(0, 0), },
        }
        eq("ON6 nine revolvers and nine knives: nothing taken", as_text(suggest({ crew = 4, types = armory, })),
            "take  | send ")
        armory.harpoongun = { tags = { "weapon", "rangedweapon", }, outpost = side(1, 1), sub = side(0, 0), }
        eq("ON6 a harpoon gun counts as a gun", as_text(suggest({ crew = 4, types = armory, })),
            "take revolver q0 0/1 | send ")
    end)

    run_test("ON7 desired amounts: sub keep and short on per-type and whole rows; non-material types with no row taken "
        .. "for you only; outpost targets, food/fuel/plant/ore and exclusions unchanged", function()
        -- Per-type send row (fiberplant with doctor station, target 10): desired 10 raises sub keep from 4 to 10.
        local plant = {
            fiberplant = { tags = {}, outpost = side(0, 0), sub = side(12, 12), },
        }
        eq("ON7 fiberplant send keeps desired 10 (sends 2, not 8)",
            as_text(suggest({ stations = { needs.DOCTOR, }, custom = { fiberplant = 10, }, types = plant, })),
            "take  | send fiberplant q0 2 workstations")
        -- Carried copies count towards a number, for what is sent, and never towards a keep level.
        eq("ON7 fiberplant: 3 more carried, sends 5",
            as_text(suggest({ stations = { needs.DOCTOR, }, custom = { fiberplant = 10, }, carried = { fiberplant = 3, },
                types = plant, })), "take  | send fiberplant q0 5 workstations")
        eq("ON7 fiberplant with no number: carried copies change nothing",
            as_text(suggest({ stations = { needs.DOCTOR, }, carried = { fiberplant = 3, }, types = plant, })),
            as_text(suggest({ stations = { needs.DOCTOR, }, types = plant, })))
        -- Per-type take row (oxygentank, target 8 at P 15): 12 at outpost (4 spare), 7 aboard, desired 10 -> 3/1.
        local oxy = {
            oxygentank = { tags = {}, outpost = side(12, 12), sub = side(7, 7), },
        }
        eq("ON7 oxygentank take splits 3 for you / 1 to sell",
            as_text(suggest({ crew = 4, custom = { oxygentank = 10, }, types = oxy, })),
            "take oxygentank q0 3/1 | send ")

        eq("ON7 oxygentank: 2 carried count, 1 for you / 3 to sell",
            as_text(suggest({ crew = 4, custom = { oxygentank = 10, }, carried = { oxygentank = 2, }, types = oxy, })),
            "take oxygentank q0 1/3 | send ")

        -- Material row: desired replaces keep_level for for-you split; desired 0 sends all to sell.
        local mat = {
            titanium = { tags = { "material", }, outpost = side(12, 12), sub = side(4, 4), },
        }
        eq("ON7 material desired 10: 6 for you, 6 to sell",
            as_text(suggest({ keep = { titanium = 8, }, custom = { titanium = 10, }, types = mat, })),
            "take titanium q0 6/6 | send ")
        eq("ON7 material desired 0: all 12 to sell",
            as_text(suggest({ keep = { titanium = 8, }, custom = { titanium = 0, }, types = mat, })),
            "take titanium q0 0/12 | send ")

        -- Whole rows (fuel, turret, gun): desired replaces sub's keep / short, outpost targets untouched.
        local fuel = {
            fuelrod = { tags = { "reactorfuel", }, outpost = side(0, 0, 0), sub = side(8, 8, 8), },
        }
        eq("ON7 fuel send keeps desired 6 (sends 2, not 4)",
            as_text(suggest({ reactors = 2, custom = { fuelrod = 6, }, types = fuel, })),
            "take  | send fuelrod q0 2 fuel")
        fuel.fuelrod.outpost = side(20, 20, 20)
        fuel.fuelrod.sub = side(2, 2, 2)
        eq("ON7 fuel still never taken even when short of desired",
            as_text(suggest({ reactors = 2, custom = { fuelrod = 10, }, types = fuel, })),
            "take  | send ")

        local turret = {
            coilgunammobox = { tags = { "ammobox", }, outpost = side(10, 10), sub = side(6, 6), },
        }
        eq("ON7 turret desired 10: 4 spare taken for you",
            as_text(suggest({ custom = { coilgunammobox = 10, }, types = turret, })),
            "take coilgunammobox q0 4/0 | send ")

        eq("ON7 turret: 3 carried count, 1 for you / 3 to sell",
            as_text(suggest({ custom = { coilgunammobox = 10, }, carried = { coilgunammobox = 3, }, types = turret, })),
            "take coilgunammobox q0 1/3 | send ")
        -- 4 to spare over the row (target 6), of two types: the one short of its number comes before the type with more.
        local two = {
            coilgunammobox = { tags = { "ammobox", }, outpost = side(7, 7), sub = side(0, 0), },
            chaingunammobox = { tags = { "ammobox", }, outpost = side(3, 3), sub = side(1, 1), },
        }
        eq("ON7 turret, no number: the most copies first", as_text(suggest({ types = two, })),
            "take coilgunammobox q0 0/4 | send ")
        eq("ON7 turret, a keep level is not a number: the most copies first",
            as_text(suggest({ keep = { chaingunammobox = 4, }, types = two, })), "take coilgunammobox q0 0/4 | send ")
        eq("ON7 turret, a number: what it is short of first, then the most copies",
            as_text(suggest({ custom = { chaingunammobox = 4, }, types = two, })),
            "take chaingunammobox q0 3/0; coilgunammobox q0 0/1 | send ")
        -- Sent: 1 carried box counts for the type's number, not for the 12 the row keeps in all.
        local spare = {
            coilgunammobox = { tags = { "ammobox", }, outpost = side(0, 0), sub = side(14, 14), },
        }
        eq("ON7 turret: 12 kept in all, whatever is carried",
            as_text(suggest({ custom = { coilgunammobox = 5, }, carried = { coilgunammobox = 1, }, types = spare, })),
            "take  | send coilgunammobox q0 2 ammo")
        eq("ON7 turret: 1 carried counts for its number",
            as_text(suggest({ custom = { coilgunammobox = 14, }, carried = { coilgunammobox = 1, }, types = spare, })),
            "take  | send coilgunammobox q0 1 ammo")

        -- Type with no row of its own (e.g. crowbar): taken for you ONLY up to short, never to sell.
        local misc = {
            crowbar = { tags = { "tool", }, outpost = side(6, 6), sub = side(2, 2), },
        }
        eq("ON7 non-material no-row type taken for you only (3/0)",
            as_text(suggest({ custom = { crowbar = 5, }, types = misc, })),
            "take crowbar q0 3/0 | send ")
        misc.crowbar.sub = side(5, 5)
        eq("ON7 non-material no-row type at desired: nothing taken",
            as_text(suggest({ custom = { crowbar = 5, }, types = misc, })),
            "take  | send ")
        eq("ON7 non-material no-row type desired 0: nothing taken",
            as_text(suggest({ custom = { crowbar = 0, }, types = misc, })),
            "take  | send ")

        -- Excluded items, plants, ores, food stay never taken even with a desired amount.
        local keep_out = {
            wrench = { tags = { "wrenchitem", }, outpost = side(5, 5), sub = side(0, 0), },
            divingsuit = { tags = { "deepdiving", }, outpost = side(4, 4), sub = side(0, 0), },
            fiberplant = { tags = {}, outpost = side(20, 20), sub = side(0, 0), },
            ironore = { tags = {}, outpost = side(20, 20), sub = side(0, 0), },
            proteinbar = { tags = { "rawplantitem", }, outpost = side(30, 30), sub = side(0, 0), },
        }
        eq("ON7 excluded, plant, ore, food never taken despite desired amounts",
            as_text(suggest({
                stations = { needs.DOCTOR, needs.MINER, },
                custom = { wrench = 5, divingsuit = 5, fiberplant = 10, ironore = 10, proteinbar = 10, },
                types = keep_out,
            })),
            "take  | send ")
        eq("ON7 plant and ore never taken even when their station is absent",
            as_text(suggest({
                custom = { fiberplant = 10, ironore = 10, },
                types = { fiberplant = keep_out.fiberplant, ironore = keep_out.ironore, },
            })),
            "take  | send ")
    end)

    -- =============================================================================================================
    -- The add-on in Quartermaster's window: loading, where it shows, the Transfer tab and moving
    -- =============================================================================================================

    local make_iter, QM_COMP, QM_CAT = h.make_iter, h.QM_COMP, h.QM_CAT
    local qm_frame, qm_find = h.qm_frame, h.qm_find
    local ADDON_LOG = "[Quartermaster H&H - Outpost] "

    local function logs_with(env, needle)
        local out = {}
        for _, line in ipairs(env.logs) do
            if line:find(needle, 1, true) then out[#out + 1] = line end
        end
        return out
    end

    local function remove_from(list, it)
        for i = #list, 1, -1 do
            if list[i] == it then table.remove(list, i) end
        end
    end

    -- The world: Quartermaster's stub world (qm_world: the captain holding his tablet, the main sub, the crew) with the
    -- main sub's items cleared but the tablet, in a campaign (GameSession.Campaign), at the crew's own outpost
    -- (Level.IsLoadedTeam1Outpost, Level.cs:598; Level.Loaded.StartOutpost, Level.cs:488) and docked to it
    -- (Submarine.GetConnectedSubs, Submarine.cs:1436-1458; W.docked). The outpost: a Submarine of type Outpost whose
    -- GetItems(true) gives W.outpost_items (W.outpost_scans counts the calls); the main sub's gives W.sub_items
    -- (W.sub_scans). Items know their Submarine. The add-on's package and settings (W.addon_settings) answer
    -- ConfigService.TryGetConfig as the game's would. opts.order: "qm_first" (default), "addon_first", "addon_only"
    -- (no Quartermaster), "none" (load nothing yet); opts.mp: multiplayer.
    local function ox_world(opts)
        opts = opts or {}
        -- Each load starts from a fresh Lua state, as cl_reloadlua does.
        Quartermaster, QuartermasterOutpost = nil, nil
        local env = h.new_env({ multiplayer = opts.mp == true, })
        local W = h.qm_world(env)
        W.env = env
        for i = #W.sub_items, 1, -1 do
            if W.sub_items[i] ~= W.tablet then table.remove(W.sub_items, i) end
        end
        local main = Submarine.MainSub
        main.ID, main.Info = 1, { Type = "Player", }
        W.main = main
        W.tablet.Submarine = main
        local outpost = { _clr_type = "Barotrauma.Submarine", ID = 900, TeamID = "Team1", Info = { Type = "Outpost", }, }
        W.outpost, W.outpost_items, W.outpost_scans = outpost, {}, 0
        function outpost.GetItems(_connected)
            W.outpost_scans = W.outpost_scans + 1
            local list = {}
            for _, it in ipairs(W.outpost_items) do list[#list + 1] = it end
            return make_iter(list)
        end
        W.docked = true
        -- Submarine.IsEntityFoundOnThisSub(entity, includingConnectedSubs) (Submarine.cs:2540-2565): on this sub, or with
        -- connected subs on one docked to it (the main sub and the outpost while W.docked, and W.links' pairs { a, b }
        -- while not pair.off; docking chains) of the same TeamID (any with allowDifferentTeam, the 3rd argument) and
        -- Info.Type (any with allowDifferentType, the 4th; Submarine.cs:2558).
        W.links = {}
        local function group(sub)
            local pairs_on = {}
            if W.docked then pairs_on[1] = { main, outpost, } end
            for _, l in ipairs(W.links) do
                if not l.off then pairs_on[#pairs_on + 1] = l end
            end
            local seen, queue = { [sub] = true, }, { sub, }
            local qi = 1
            while queue[qi] ~= nil do
                local at = queue[qi]
                qi = qi + 1
                for _, l in ipairs(pairs_on) do
                    local other = (l[1] == at and l[2]) or (l[2] == at and l[1]) or nil
                    if other ~= nil and not seen[other] then
                        seen[other] = true
                        queue[#queue + 1] = other
                    end
                end
            end
            return seen
        end
        function W.sub_rule(sub)
            sub.IsEntityFoundOnThisSub = function(entity, connected, any_team, any_type)
                local on = entity ~= nil and entity.Submarine or nil
                if on == nil then return false end
                if on == sub then return true end
                return connected == true and group(sub)[on] == true and (any_team == true or on.TeamID == sub.TeamID)
                    and (any_type == true or (on.Info ~= nil and sub.Info ~= nil and on.Info.Type == sub.Info.Type))
            end
        end
        W.sub_rule(main)
        W.sub_rule(outpost)
        -- The cards the controlled character carries (o.card on a container: ItemContainer.HasRequiredItems).
        W.captain._cards = {}
        function main.GetConnectedSubs()
            if W.docked then return make_iter({ main, outpost, }) end
            return make_iter({ main, })
        end
        env.level.IsLoadedTeam1Outpost = true
        env.level.Loaded = { _clr_type = "Barotrauma.Level", StartOutpost = outpost, }
        Game.GameSession.Campaign = { _clr_type = "Barotrauma.SinglePlayerCampaign", }
        W.store = { _clr_type = "Barotrauma.Hull", ID = 7201, DisplayName = RawLString("Outpost store"), }
        W.hold = { _clr_type = "Barotrauma.Hull", ID = 7202, DisplayName = RawLString("Cargo hold"), }
        -- The add-on's package and settings.
        W.addon_pkg = { Name = "Quartermaster H&H - Outpost", }
        W.addon_settings = {
            OutpostTransfer = { _kind = "bool", Value = true, },
            OutpostKeep = { _kind = "listString", Value = "Normal", },
        }
        local real_get = ConfigService.TryGetConfig
        ConfigService.TryGetConfig = function(kind, package, name)
            if package == W.addon_pkg then
                local setting = W.addon_settings[name]
                if setting == nil or kind == nil or kind._kind ~= setting._kind then return false, nil end
                return true, setting
            end
            return real_get(kind, package, name)
        end
        function W.load_addon()
            local chunk = assert(loadfile(addon_dir .. "/Lua/Autorun/init.lua"))
            chunk(addon_dir, { Package = W.addon_pkg, Name = W.addon_pkg.Name, Path = addon_dir, })
        end
        local order = opts.order or "qm_first"
        if order == "qm_first" then
            env.load_mod()
            W.load_addon()
        elseif order == "addon_first" then
            W.load_addon()
            env.load_mod()
        elseif order == "addon_only" then
            W.load_addon()
        end
        return W
    end

    -- Item types: W.type(id, name, category, o) with o.tags (Item.Tags, default "smallitem"), o.stack (the stack size a
    -- slot takes, default 1), o.prefers ({ primary = { tag, ... }, secondary = { ... } }: its PreferredContainers).
    local function ox_type(W, id, name, cat, o)
        o = o or {}
        local p = W.P[id] or W.prefab(id, name or id, cat)
        p._tags, p._stack, p._prefers = o.tags or "smallitem", o.stack or 1, o.prefers
        W.P[id] = p
        return p
    end

    local function tag_set(s)
        local set = {}
        for t in string.gmatch(string.lower(s or ""), "[^,%s]+") do set[t] = true end
        return set
    end

    local function side_list(W, sub)
        return sub == W.outpost and W.outpost_items or W.sub_items
    end

    -- Moves an item (and what it holds) to sub's item list, as item.Submarine follows its container.
    local relocate
    function relocate(W, it, sub)
        remove_from(W.sub_items, it)
        remove_from(W.outpost_items, it)
        local list = side_list(W, sub)
        list[#list + 1] = it
        it.Submarine = sub
        local inv = rawget(it, "OwnInventory")
        for _, slot in ipairs(inv ~= nil and inv._slots or {}) do
            for _, x in ipairs(slot) do relocate(W, x, sub) end
        end
    end

    -- Item tags (Item.cs:1549, 5266-5295): Tags the prefab's and the item's own, comma-separated; AddTag takes a string
    -- here (the string overload), HasTag and RemoveTag only an Identifier (a string raises, as the game has no such
    -- overload). W.tag_calls counts them.
    local function with_tags(W, it, base)
        local own = {}
        it.Tags = base
        W.tag_calls = W.tag_calls or { add = 0, remove = 0, has = 0, }
        local function rebuild()
            local parts = { base, }
            local names = {}
            for t in pairs(own) do names[#names + 1] = t end
            table.sort(names)
            for _, t in ipairs(names) do parts[#parts + 1] = t end
            it.Tags = table.concat(parts, ",")
        end
        function it.AddTag(tag)
            assert(type(tag) == "string", "AddTag: a string")
            W.tag_calls.add = W.tag_calls.add + 1
            own[string.lower(tag)] = true
            rebuild()
        end
        function it.RemoveTag(id)
            assert(type(id) == "table" and id._clr_type == "Barotrauma.Identifier", "RemoveTag: an Identifier")
            W.tag_calls.remove = W.tag_calls.remove + 1
            own[string.lower(id.Value)] = nil
            rebuild()
        end
        function it.HasTag(id)
            assert(type(id) == "table" and id._clr_type == "Barotrauma.Identifier", "HasTag: an Identifier")
            W.tag_calls.has = W.tag_calls.has + 1
            return own[string.lower(id.Value)] == true or tag_set(base)[string.lower(id.Value)] == true
        end
        it._own_tags = own
    end

    local function marked(it)
        return it._own_tags ~= nil and it._own_tags.qm_for_sale == true
    end

    -- The items an item holds (Item.ContainedItems, Item.cs:1641: each of its inventories' items, it._inventories or its
    -- OwnInventory) and, recursive, theirs (Item.ContainedItemsRecursive, Item.cs:1669, through
    -- Inventory.FindAllItems(null, true), Inventory.cs:3142: a held item's OwnInventory only).
    local function ox_contents(it, recursive, out)
        out = out or {}
        local invs = rawget(it, "_inventories") or { rawget(it, "OwnInventory"), }
        for _, inv in ipairs(invs) do
            for _, slot in ipairs(inv._slots) do
                for _, x in ipairs(slot) do
                    out[#out + 1] = x
                    if recursive and rawget(x, "OwnInventory") ~= nil then
                        ox_contents({ _inventories = { x.OwnInventory, }, }, true, out)
                    end
                end
            end
        end
        return out
    end

    -- An inventory of slots on an item (its OwnInventory, with an ItemContainer o.draw, o.access, o.card, o.locked;
    -- see ox_cab), and the item's ContainedItems and ContainedItemsRecursive read from it. Returns the inventory.
    local ox_inventory
    function ox_inventory(W, it, slots, o)
        o = o or {}
        local comp = { _clr_type = QM_COMP .. "ItemContainer", Item = it, DrawInventory = o.draw ~= false, }
        function comp.IsAccessible() return o.access ~= false end
        -- ItemContainer.HasRequiredItems(character, addMessage, msg) (ItemContainer.cs:1628, ItemComponent.cs:1771):
        -- false when not accessible; with a required card (o.card), whether the character carries one.
        function comp.HasRequiredItems(...)
            local n = select("#", ...)
            assert(n == 3, "HasRequiredItems: every argument given, got " .. n)
            local ch, add_message = ...
            assert(add_message == false, "HasRequiredItems: no message")
            W.required_asks = (W.required_asks or 0) + 1
            if not comp.IsAccessible() then return false end
            if o.card == nil then return true end
            return ch ~= nil and rawget(ch, "_cards") ~= nil and ch._cards[o.card] == true
        end
        local inv = { _clr_type = "Barotrauma.ItemInventory", Owner = it, Container = comp, Capacity = slots,
            Locked = o.locked == true, _slots = {}, }
        local mt = getmetatable(it)
        local base_index = mt.__index
        mt.__index = function(t, key)
            if key == "ContainedItems" then return make_iter(ox_contents(t, false)) end
            if key == "ContainedItemsRecursive" then return make_iter(ox_contents(t, true)) end
            return base_index(t, key)
        end
        for s = 1, slots do inv._slots[s] = {} end
        -- Inventory.AllItems (Inventory.cs:676, GetAllItems :2382): each slot's items in slot order, a stack's one by
        -- one, as a fresh iterator on each read (MoonSharp's EnumerableWrapper).
        setmetatable(inv, { __index = function(_, key)
            if key ~= "AllItems" then return nil end
            local list = {}
            for s = 1, slots do
                for _, x in ipairs(inv._slots[s]) do list[#list + 1] = x end
            end
            return make_iter(list)
        end, })
        it.OwnInventory, it._inventory = inv, inv
        function inv.GetItemAt(i)
            local list = inv._slots[i + 1]
            return list ~= nil and list[1] or nil
        end
        function inv._remove(x)
            for s = 1, slots do remove_from(inv._slots[s], x) end
        end
        local function takes(x, i)
            if i < 0 or i >= slots then return false end
            if W.refuse ~= nil and W.refuse(x, inv, i) then return false end
            local list = inv._slots[i + 1]
            if #list == 0 then return true end
            local first = list[1]
            return first.Prefab == x.Prefab and first.Quality == x.Quality
                and (first.ConditionPercentage >= 100) == (x.ConditionPercentage >= 100) and #list < (x.Prefab._stack or 1)
        end
        local function put(x, i)
            local from = x.Container
            if from ~= nil and from.OwnInventory ~= nil then from.OwnInventory._remove(x) end
            local list = inv._slots[i + 1]
            list[#list + 1] = x
            x.Container = it
            x._owner = it._owner
            x.CurrentHull = it.CurrentHull
            relocate(W, x, it.Submarine)
        end
        function inv.TryPutItem(...)
            local n = select("#", ...)
            assert(n == 10, "TryPutItem: the slot overload with every argument, got " .. n)
            local x, i = ...
            W.puts = (W.puts or 0) + 1
            if not takes(x, i) then return false end
            put(x, i)
            return true
        end
        function inv._place(x)
            for i = 0, slots - 1 do
                if takes(x, i) then
                    put(x, i)
                    return true
                end
            end
            error("world setup: no slot for " .. tostring(x.Prefab.Identifier))
        end
        return inv
    end

    -- A storage container on sub: W.cab(sub, o) with o.tags (default "container"), o.slots (default 6), o.hull,
    -- o.locked (Inventory.Locked), o.hidden (MapEntity.IsHidden), o.noninteractable (Item.NonInteractable), o.npc_only
    -- (Item.NonPlayerTeamInteractable; either makes Item.IsPlayerTeamInteractable false, Item.cs:993), o.card (an ID
    -- card the character must carry), o.draw (ItemContainer.DrawInventory, default true), o.access
    -- (ItemContainer.IsAccessible(), default true), o.into (inside another container), o.name. A crate (the tag crate)
    -- can be picked up (a Holdable, as the metal crate's, so Quartermaster lists it). Its inventory keeps the
    -- game's slot rules for TryPutItem's slot overload (every argument given; ItemInventory.cs:115-134,
    -- Inventory.cs:249-288: an empty slot, or one holding the same type and quality, all full or all not, below the
    -- type's stack size), moving the item from where it was; W.puts counts the calls, W.refuse(it, inv, i) refuses one.
    local function ox_cab(W, sub, o)
        o = o or {}
        local id = "cab_" .. (o.name or (o.tags or "container"):gsub("[^%w]", "_"))
        local p = W.P[id] or W.prefab(id, o.name or id)
        W.P[id] = p
        local comps = { { _clr_type = QM_COMP .. "ItemContainer", }, }
        if tag_set(o.tags).crate then
            table.insert(comps, 1, { _clr_type = QM_COMP .. "Holdable", _clr_bases = { [QM_COMP .. "Pickable"] = true, },
                Attachable = false, Attached = false, })
        end
        local it = W.item(p, comps, { hull = o.hull or W.store, })
        relocate(W, it, sub)
        with_tags(W, it, o.tags or "container")
        it.NonInteractable = o.noninteractable == true
        it.NonPlayerTeamInteractable = o.npc_only == true
        it.IsPlayerTeamInteractable = not it.NonInteractable and not it.NonPlayerTeamInteractable
        it.IsHidden = o.hidden == true
        ox_inventory(W, it, o.slots or 6, o)
        if o.into ~= nil then
            o.into.OwnInventory._place(it)
        end
        return it
    end

    -- An item of type p on sub: W.add(p, sub, o) with o.q (quality), o.cond (condition, default 100), o.into (a
    -- container), o.hull (loose in that room; default the outpost store or the cargo hold), o.carrier (in a character's
    -- hands: CharacterInventory), o.attached (an attached Holdable). Its Item.IsContainerPreferred(container) answers from
    -- p._prefers by the container's tags, as ItemPrefab.IsContainerPreferred (ItemPrefab.cs:1502-1524) does: the result,
    -- then isPreferencesDefined and isSecondary.
    local function ox_add(W, p, sub, o)
        o = o or {}
        local hold = { _clr_type = QM_COMP .. "Holdable", _clr_bases = { [QM_COMP .. "Pickable"] = true, },
            Attachable = o.attached ~= nil, Attached = o.attached == true, }
        local it = W.item(p, { hold, }, { quality = o.q or 0, hull = o.hull or (sub == W.outpost and W.store or W.hold), })
        relocate(W, it, sub)
        local cond = o.cond or 100
        it.ConditionPercentage, it.Condition = cond, cond
        with_tags(W, it, p._tags or "smallitem")
        function it.IsContainerPreferred(comp)
            local prefers = p._prefers
            if prefers == nil then return true, false, false end
            local tags = tag_set(comp.Item.Tags)
            for _, t in ipairs(prefers.primary or {}) do
                if tags[t] then return true, true, false end
            end
            for _, t in ipairs(prefers.secondary or {}) do
                if tags[t] then return true, true, true end
            end
            return false, true, true
        end
        if o.into ~= nil then o.into.OwnInventory._place(it) end
        if o.carrier ~= nil then
            it._owner = o.carrier
            rawset(it, "ParentInventory", { _clr_type = "Barotrauma.CharacterInventory", Owner = o.carrier, })
        end
        return it
    end

    -- A Quartermaster Terminal on sub (attached unless o.detached).
    local function ox_terminal(W, sub, o)
        o = o or {}
        local p = ox_type(W, "quartermasterterminal", "Quartermaster Terminal", QM_CAT.Equipment)
        return ox_add(W, p, sub, { attached = not o.detached, hull = sub == W.outpost and W.store or W.hold, })
    end

    -- Residents: n living humans of team FriendlyNPC (CharacterTeamType.FriendlyNPC = 3, a number) on the outpost.
    local function ox_residents(W, n)
        W.residents = W.residents or {}
        for _ = 1, n do
            local c = { _clr_type = "Barotrauma.Character", ID = 5000 + #W.residents, Name = "Resident",
                DisplayName = "Resident", TeamID = 3, IsHuman = true, IsDead = false, Submarine = W.outpost, }
            W.residents[#W.residents + 1] = c
            Character.CharacterList[#Character.CharacterList + 1] = c
        end
    end

    local function ox_tab()
        return QuartermasterOutpost.transfer_tab
    end

    -- Frames until the add-on found the terminals and the Transfer tab's read (when it is shown) has ended.
    local function ox_settle(W, max)
        for _ = 1, max or 60 do
            qm_frame(W.env)
            local st = ox_tab().get_state()
            if not st.reading and not Quartermaster.tablet.is_scanning() then
                qm_frame(W.env)
                if not ox_tab().get_state().reading then return end
            end
        end
    end

    -- The tablet's window showing the Transfer tab, settled.
    local function ox_open(W)
        ox_settle(W)
        local view = h.qm_tablet_view(W)
        local button = qm_find(view.root, "qm_tab:outpost_transfer")
        assert(button ~= nil, "no Transfer tab button")
        button.OnClicked()
        ox_settle(W)
        return view, view.outpost_transfer
    end

    -- A line's texts on the shown side: "here/other/qty/reason", or nil when the line is not listed.
    local function ox_line(sv, which, key)
        local entry = sv.entries[which .. "\1" .. key]
        if entry == nil then return nil end
        local shown = false
        for _, k in ipairs(sv.shown or {}) do
            if k == which .. "\1" .. key then shown = true end
        end
        if not shown then return nil end
        return entry.here_text .. "/" .. entry.other_text .. "/" .. entry.qty_text .. "/" .. (entry.reason_text or "")
    end

    run_test("OA1 loading: after Quartermaster, before it (the loaded hook), with an older one (one line naming 0.6.0, "
        .. "whichever loads first), with plug-in points missing, and without it", function()
        -- After Quartermaster: installed at once.
        local W = ox_world()
        eq("OA1 after: installed", QuartermasterOutpost.installed, true)
        eq("OA1 after: the load line", #logs_with(W.env, ADDON_LOG .. "loaded (v0.4.1)."), 1)
        eq("OA1 after: the place added", Quartermaster.tablet.place ~= nil, true)
        eq("OA1 after: the terminal a finder device", Quartermaster.tablet.manifest.FINDER_IDS.quartermasterterminal, true)
        W = ox_world({ order = "none", })
        W.env.load_mod()
        local marks = {}
        local real_marks = Quartermaster.sell_tab.use_marks
        Quartermaster.sell_tab.use_marks = function(on)
            marks[#marks + 1] = tostring(on)
            return real_marks(on)
        end
        W.load_addon()
        eq("OA1 after: the Sell tab's marks turned on", table.concat(marks, ","), "true")

        -- Before Quartermaster: waits for the hook, then installs; marks on after Quartermaster's own install reset them.
        W = ox_world({ order = "none", })
        W.load_addon()
        eq("OA1 before: not yet", QuartermasterOutpost.installed, false)
        check("OA1 before: waits on the hook", W.env.hooks["Quartermaster.loaded"] ~= nil
            and W.env.hooks["Quartermaster.loaded"]["QuartermasterOutpost.install"] ~= nil)
        W.env.load_mod()
        eq("OA1 before: installed by the hook", QuartermasterOutpost.installed, true)
        eq("OA1 before: one load line", #logs_with(W.env, ADDON_LOG .. "loaded"), 1)
        W.env.advance(W.env.now + 2)
        eq("OA1 before: nothing else said", #logs_with(W.env, ADDON_LOG), 1)

        -- An older Quartermaster that loaded first: no signal, so one line naming 0.6.0, and nothing installed.
        W = ox_world({ order = "none", })
        Quartermaster = { VERSION = "0.2.4", Path = "x", }
        W.load_addon()
        eq("OA1 older first: off", QuartermasterOutpost.installed, false)
        eq("OA1 older first: one line", #logs_with(W.env, ADDON_LOG .. "needs Quartermaster 0.6.0 or later (found 0.2.4)"), 1)
        W.env.advance(W.env.now + 2)
        eq("OA1 older first: said once", #logs_with(W.env, ADDON_LOG), 1)

        -- An older Quartermaster that loads after: found a second later.
        W = ox_world({ order = "none", })
        Quartermaster = nil
        W.load_addon()
        eq("OA1 older after: nothing said yet", #logs_with(W.env, ADDON_LOG), 0)
        Quartermaster = { VERSION = "0.2.4", }
        W.env.advance(W.env.now + 2)
        eq("OA1 older after: one line", #logs_with(W.env, ADDON_LOG .. "needs Quartermaster 0.6.0 or later"), 1)
        eq("OA1 older after: off", QuartermasterOutpost.installed, false)

        -- A Quartermaster that loaded without a plug-in point (including terminal.lua's): one line naming it, nothing installed.
        W = ox_world({ order = "none", })
        W.env.load_mod()
        Quartermaster.sell_tab.use_marks = nil
        Quartermaster.terminal.lay_out = nil
        W.load_addon()
        eq("OA1 missing point: off", QuartermasterOutpost.installed, false)
        eq("OA1 missing point: the line names it",
            #logs_with(W.env, "(found 0.7.0; missing: terminal.lay_out, sell_tab.use_marks); the add-on is off."), 1)

        -- Without Quartermaster: nothing happens, nothing throws, nothing is said.
        W = ox_world({ order = "none", })
        Quartermaster = nil
        local ok = pcall(W.load_addon)
        eq("OA1 without: no error", ok, true)
        W.env.advance(W.env.now + 2)
        eq("OA1 without: nothing said", #logs_with(W.env, ADDON_LOG), 0)
        eq("OA1 without: not installed", QuartermasterOutpost.installed, false)
    end)

    run_test("OA2 where it shows: the outpost place and the Transfer tab by terminals, away hidden, the setting, the walk "
        .. "every SCAN_INTERVAL with both terminals found and at once when a window opens", function()
        local W = ox_world()
        local tab, site = QuartermasterOutpost.transfer_tab, QuartermasterOutpost.site
        local function states()
            local t = tab.state(W.env.now)
            local p = site.place.state(W.env.now)
            return p .. "/" .. t
        end
        local function settle_scan()
            for _ = 1, 5 do
                W.env.advance(W.env.now + 1.1)
                states()
            end
        end
        settle_scan()
        eq("OA2 no terminal: place hidden, tab greyed", states(), "hidden/greyed")
        eq("OA2 no terminal: the tooltip names both", select(2, tab.state(W.env.now)),
            "Attach a Quartermaster Terminal at the outpost and one on the submarine to use this screen.")
        ox_terminal(W, W.outpost, { detached = true, })
        settle_scan()
        eq("OA2 a detached terminal does not count", states(), "hidden/greyed")
        local t_out = ox_terminal(W, W.outpost)
        settle_scan()
        eq("OA2 a terminal at the outpost: place ok, tab greyed", states(), "ok/greyed")
        eq("OA2 the tooltip names the sub", select(2, tab.state(W.env.now)),
            "Attach a Quartermaster Terminal on the submarine to use this screen.")
        eq("OA2 the place lists the outpost", site.place.sub(), W.outpost)
        ox_terminal(W, W.main)
        settle_scan()
        eq("OA2 both: ok", states(), "ok/ok")
        W.addon_settings.OutpostTransfer.Value = false
        eq("OA2 setting off: tab hidden", states(), "ok/hidden")
        W.addon_settings.OutpostTransfer.Value = true
        -- Away from the own outpost: place hidden, Transfer tab greyed (D4), and nothing walked.
        W.docked = false
        local scans = W.outpost_scans
        settle_scan()
        eq("OA2 undocked: place hidden, tab greyed", states(), "hidden/greyed")
        eq("OA2 undocked: nothing walked", W.outpost_scans, scans)
        W.docked = true
        W.env.level.IsLoadedTeam1Outpost = false
        settle_scan()
        eq("OA2 not the own outpost: place hidden, tab greyed", states(), "hidden/greyed")
        W.env.level.IsLoadedTeam1Outpost = true
        Game.GameSession.Campaign = nil
        settle_scan()
        eq("OA2 not a campaign: place hidden, tab greyed", states(), "hidden/greyed")
        Game.GameSession.Campaign = {}
        settle_scan()
        eq("OA2 back: ok", states(), "ok/ok")
        -- The walk, both terminals found: one every SCAN_INTERVAL (10 s) at most, over frames.
        eq("OA2 the interval", site.SCAN_INTERVAL .. "/" .. site.SCAN_INTERVAL_MISSING, "10/3")
        site.window_opened()
        states() -- a walk starts now, and ends in this frame
        scans = W.outpost_scans
        for _ = 1, 30 do states() end
        eq("OA2 frames within a second: no new walk", W.outpost_scans, scans)
        W.env.advance(W.env.now + site.SCAN_INTERVAL - 1)
        for _ = 1, 3 do states() end
        eq("OA2 a second short of SCAN_INTERVAL: no new walk", W.outpost_scans, scans)
        W.env.advance(W.env.now + 1)
        for _ = 1, 3 do states() end
        eq("OA2 SCAN_INTERVAL on: one new walk", W.outpost_scans, scans + 1)
        site.window_opened()
        states()
        eq("OA2 a window opens: a walk at once", W.outpost_scans, scans + 2)
        -- Detached later: the next walk drops it.
        for comp in t_out.Components do
            comp.Attached = false
        end
        settle_scan()
        eq("OA2 detached: the place goes", states(), "hidden/greyed")
    end)

    -- The outpost and the sub with terminals, a store room cabinet at the outpost and a cargo cabinet aboard.
    local function ox_station(opts)
        local W = ox_world(opts)
        ox_terminal(W, W.outpost)
        ox_terminal(W, W.main)
        W.out_cab = ox_cab(W, W.outpost, { name = "outcab", slots = 12, })
        W.sub_cab = ox_cab(W, W.main, { name = "subcab", slots = 12, hull = W.hold, })
        ox_type(W, "oxygentank", "Oxygen Tank", QM_CAT.Equipment)
        ox_type(W, "steel", "Steel Bar", QM_CAT.Material, { stack = 8, })
        return W
    end

    run_test("OA3 the Take side lists the outpost's movable items: in plain storage or loose in a room; never in a device, "
        .. "a turret, a resident's hands, a locked, hidden, closed or skip-tagged container or a toolbox", function()
        local W = ox_station()
        local P = W.P
        ox_add(W, P.oxygentank, W.outpost, { into = W.out_cab, })
        ox_add(W, P.oxygentank, W.outpost, { into = W.out_cab, })
        ox_add(W, P.oxygentank, W.outpost, { into = W.out_cab, q = 2, })
        ox_add(W, P.oxygentank, W.outpost, { hull = W.store, }) -- loose in the store
        -- Never: a device (a fabricator's tags), a turret's loader, an NPC's hands, a locked, hidden, non-interactable,
        -- closed (DrawInventory off) or not accessible cabinet, one tagged donttakeitems, and a toolbox in a cabinet.
        local fab = ox_cab(W, W.outpost, { name = "fab", tags = "fabricator,donttakeitems", })
        local loader = ox_cab(W, W.outpost, { name = "loader", tags = "turret", })
        ox_add(W, P.oxygentank, W.outpost, { into = fab, })
        ox_add(W, P.oxygentank, W.outpost, { into = loader, })
        ox_residents(W, 1)
        ox_add(W, P.oxygentank, W.outpost, { carrier = W.residents[1], })
        -- Not residents: a crew member visiting (team 1) and a dead resident.
        for _, o in ipairs({ { team = 1, dead = false, }, { team = 3, dead = true, }, }) do
            Character.CharacterList[#Character.CharacterList + 1] = { _clr_type = "Barotrauma.Character", ID = 5900 + o.team,
                Name = "Visitor", DisplayName = "Visitor", TeamID = o.team, IsHuman = true, IsDead = o.dead,
                Submarine = W.outpost, }
        end
        for _, o in ipairs({ { name = "locked", locked = true, }, { name = "hidden", hidden = true, },
            { name = "noint", noninteractable = true, }, { name = "closed", draw = false, }, { name = "noaccess", access = false, },
            { name = "skip", tags = "container,donttakeitems", }, { name = "mobile", tags = "container,mobilecontainer", }, }) do
            local c = ox_cab(W, W.outpost, o)
            ox_add(W, P.oxygentank, W.outpost, { into = c, })
        end
        local toolbox = ox_cab(W, W.outpost, { name = "toolbox", tags = "mobilecontainer,tool", into = W.out_cab, })
        ox_add(W, P.oxygentank, W.outpost, { into = toolbox, })
        -- Aboard: one tank in the cargo cabinet.
        ox_add(W, P.oxygentank, W.main, { into = W.sub_cab, })
        local view, sv = ox_open(W)
        check("OA3 the tab is shown", view.tab == "outpost_transfer" and sv ~= nil)
        local lines = QuartermasterOutpost.transfer_tab.get_state().result.by_key.take
        eq("OA3 normal tanks: the cabinet's two and the loose one", lines["oxygentank|0"].count, 3)
        eq("OA3 the good one", lines["oxygentank|2"].count, 1)
        eq("OA3 the line: here 3, the sub has 1, none in the cart", ox_line(sv, "take", "oxygentank|0"), "3/Sub: 1/0/")
        -- A text wider than its column runs under the buttons beside it: these two shrink to fit, and the row's shares
        -- (the icon, the columns and the picker's 0.29) leave no column outside the row.
        local shown = sv.entries["take\1oxygentank|0"]
        eq("OA3 the other side's count and the reason shrink to fit", tostring(shown.other.AutoScaleHorizontal) .. "/"
            .. tostring(shown.reason.AutoScaleHorizontal), "true/true")
        -- The look: everything styled.
        local seen = h.look_check("OA3 look", sv.panel)
        h.look_fits("OA3", { qm_xfer_here = "1234", qm_xfer_qty = "120", qm_xfer_cart = "Take 120, send 120", }, function(screen)
            for _ = 1, 2 do
                view, sv = ox_open(W)
                sv.list.Content.Rect = { X = 5, Y = 0, Width = screen.row, Height = 400, }
            end
        end)
        view, sv = ox_open(W)
        for _, what in ipairs({ "qm_xfer_side", "qm_xfer_list", "qm_xfer_name", "qm_xfer_here", "qm_xfer_other", "qm_xfer_reason",
            "qm_xfer_less", "qm_xfer_qty", "qm_xfer_none", "qm_locate", "qm_xfer_cart", "qm_xfer_suggest", "qm_xfer_clear",
            "qm_xfer_confirm", "qm_backdrop", }) do
            check("OA3 look: walked " .. what, seen[what] ~= nil)
        end
        local cols = QuartermasterOutpost.transfer_tab.COLUMNS
        local shares = Quartermaster.tablet.ROW_ICON_SIZE[1] + cols.name + cols.here + cols.other + 0.29 + cols.reason
            + cols.locate
        check("OA3 the row's shares fit the row", shares <= 1.0001 and cols.other >= 0.11 and cols.reason >= 0.14,
            tostring(shares))
        local types = QuartermasterOutpost.transfer_tab.get_state().result.types
        -- Counted for the rules: every tank not carried (the device's, the loader's and the closed ones' too, as the
        -- manifest lists them), and full movable copies by quality.
        eq("OA3 full movable normal tanks", types.oxygentank.outpost.full[0], 3)
        eq("OA3 the Send side's", types.oxygentank.sub.full[0], 1)
        eq("OA3 nothing logged", #h.qm_tablet_logs(W.env), 0)
        eq("OA3 population: the one resident", QuartermasterOutpost.transfer_tab.get_state().result.population, 1)
        -- The Send side.
        qm_find(view.root, "qm_xfer_side:send").OnClicked()
        qm_frame(W.env)
        -- The other side's count is every normal tank there not carried, movable or not, that Quartermaster lists (not
        -- the non-interactable cabinet's).
        eq("OA3 the Send side: the sub's tank, the outpost has 9 normal ones", ox_line(sv, "send", "oxygentank|0"),
            "1/Outpost: 9/0/")
    end)

    run_test("OA4 Suggest fills both sides and narrows the list; Transfer asks, then moves; to-sell copies marked, the rest "
        .. "unmarked; the end message", function()
        local W = ox_station()
        local P = W.P
        -- At the outpost (population 1): 10 oxygen tanks, target 8: 2 surplus, to sell. Aboard: a marked tank.
        for _ = 1, 10 do ox_add(W, P.oxygentank, W.outpost, { into = W.out_cab, }) end
        -- Food: the outpost has none (target 5 units at P 1), the sub has 4 cooked fish (2 units each), crew of 2 keeps 4.
        ox_type(W, "cookedfish", "Cooked Fish", QM_CAT.Medical, { tags = "smallitem,cookedfishitem", stack = 8, })
        local fish = {}
        for i = 1, 8 do fish[i] = ox_add(W, P.cookedfish, W.main, { into = W.sub_cab, }) end
        fish[1].AddTag("qm_for_sale")
        local view, sv = ox_open(W)
        qm_find(view.root, "qm_xfer_suggest").OnClicked()
        qm_frame(W.env)
        local st = QuartermasterOutpost.transfer_tab.get_state()
        eq("OA4 take: 2 tanks", st.cart.take["oxygentank|0"], 2)
        eq("OA4 take: both to sell", st.split.take["oxygentank|0"].to_sell, 2)
        eq("OA4 send: 3 fish (5 units short, 2 each)", st.cart.send["cookedfish|0"], 3)
        eq("OA4 the take line's reason", ox_line(sv, "take", "oxygentank|0"), "10/Sub: 0/2/to sell")
        eq("OA4 Show all", qm_find(view.root, "qm_xfer_suggest").Text.Value, "Show all")
        eq("OA4 the footer", sv.cart_text, "Take 2, send 3")
        -- Transfer: the box, then Yes.
        qm_find(view.root, "qm_xfer_confirm").OnClicked()
        local box = W.env.message_boxes[#W.env.message_boxes]
        check("OA4 a yes/no box", box ~= nil)
        eq("OA4 its text", box ~= nil and box.text.SanitizedValue or nil, "Take 2 items to the submarine and send 3 to the outpost?")
        local told, had = 0, QuartermasterOutpost.manager_tab
        QuartermasterOutpost.manager_tab = { items_moved = function() told = told + 1 end, }
        box.Buttons[1].OnClicked()
        for _ = 1, 5 do qm_frame(W.env) end
        local taken, marks = 0, 0
        for _, it in ipairs(W.sub_items) do
            if it.Prefab == P.oxygentank then
                taken = taken + 1
                if marked(it) then marks = marks + 1 end
            end
        end
        QuartermasterOutpost.manager_tab = had
        eq("OA4 the Manager was told once that items moved", told, 1)
        eq("OA4 two tanks aboard", taken, 2)
        eq("OA4 both marked for sale", marks, 2)
        local sent, sent_marked = 0, 0
        for _, it in ipairs(W.outpost_items) do
            if it.Prefab == P.cookedfish then
                sent = sent + 1
                if marked(it) then sent_marked = sent_marked + 1 end
            end
        end
        eq("OA4 three fish at the outpost", sent, 3)
        eq("OA4 the sent fish unmarked (the marked one was among them)", sent_marked, 0)
        eq("OA4 the sent fish in the outpost's cabinet", fish[1].Container, W.out_cab)
        eq("OA4 the message", W.env.messages[#W.env.messages].text, "Taken: 2, sent: 3, no room: 0.")
        eq("OA4 the cart is empty", next(QuartermasterOutpost.transfer_tab.get_state().cart.take), nil)
        eq("OA4 nothing logged", #h.qm_tablet_logs(W.env), 0)
    end)

    -- A transfer of the plan's items run to its end (at most 60 frames of move.tick); docked() as W.docked.
    local function ox_item_plan(it, from, mark)
        return { item = it, pid = it.Prefab.Identifier, q = it.Quality, from = from, mark = mark == true, }
    end
    local function ox_move(W, items, holds)
        local move = QuartermasterOutpost.move
        local job, why = move.begin({ outpost = W.outpost, items = items, holds = holds or { outpost = {}, sub = {}, }, })
        if job == nil then return nil, why end
        for _ = 1, 60 do
            local done = move.tick(function() return W.docked end)
            if done ~= nil then return done end
        end
        return nil, "never ended"
    end
    -- A clock that jumps past any budget at each read.
    local function slow_clock()
        local t = 0
        return function()
            t = t + 1
            return t
        end
    end

    run_test("OA5 multiplayer: the list and Suggest work, Transfer is greyed with why, and nothing moves", function()
        local W = ox_station({ mp = true, })
        for _ = 1, 10 do ox_add(W, W.P.oxygentank, W.outpost, { into = W.out_cab, }) end
        local view, sv = ox_open(W)
        qm_find(view.root, "qm_xfer_suggest").OnClicked()
        qm_frame(W.env)
        eq("OA5 Suggest fills the cart", QuartermasterOutpost.transfer_tab.get_state().cart.take["oxygentank|0"], 2)
        eq("OA5 Transfer greyed", sv.transfer.Enabled, false)
        eq("OA5 its tooltip", sv.transfer_tip, "Transfers work in single player only.")
        local boxes = #W.env.message_boxes
        sv.transfer.OnClicked()
        eq("OA5 no box", #W.env.message_boxes, boxes)
        local job, why = QuartermasterOutpost.move.begin({ outpost = W.outpost,
            items = { ox_item_plan(W.outpost_items[#W.outpost_items], "outpost"), }, holds = { outpost = {}, sub = {}, }, })
        eq("OA5 move refuses", tostring(job) .. "/" .. tostring(why), "nil/multiplayer")
        local aboard = 0
        for _, it in ipairs(W.sub_items) do if it.Prefab == W.P.oxygentank then aboard = aboard + 1 end end
        eq("OA5 nothing moved", aboard, 0)
    end)

    run_test("OA6 moving never touches an item in a device, a turret, a resident's hands, or a locked, hidden, closed, "
        .. "non-interactable or skip-tagged container; one gone or moved before its turn is skipped", function()
        local W = ox_station()
        local P = W.P
        local cases = {}
        local function case(name, it) cases[#cases + 1] = { name = name, it = it, home = it.Container, } end
        case("device", ox_add(W, P.oxygentank, W.outpost, { into = ox_cab(W, W.outpost, { name = "fab", tags = "fabricator", }), }))
        case("turret", ox_add(W, P.oxygentank, W.outpost, { into = ox_cab(W, W.outpost, { name = "loader", tags = "turret", }), }))
        ox_residents(W, 1)
        case("resident", ox_add(W, P.oxygentank, W.outpost, { carrier = W.residents[1], }))
        case("locked", ox_add(W, P.oxygentank, W.outpost, { into = ox_cab(W, W.outpost, { name = "l", locked = true, }), }))
        case("hidden", ox_add(W, P.oxygentank, W.outpost, { into = ox_cab(W, W.outpost, { name = "h", hidden = true, }), }))
        case("closed", ox_add(W, P.oxygentank, W.outpost, { into = ox_cab(W, W.outpost, { name = "c", draw = false, }), }))
        case("no access", ox_add(W, P.oxygentank, W.outpost, { into = ox_cab(W, W.outpost, { name = "a", access = false, }), }))
        case("non-interactable", ox_add(W, P.oxygentank, W.outpost,
            { into = ox_cab(W, W.outpost, { name = "n", noninteractable = true, }), }))
        case("donttakeitems", ox_add(W, P.oxygentank, W.outpost,
            { into = ox_cab(W, W.outpost, { name = "d", tags = "container,donttakeitems", }), }))
        case("mobilecontainer", ox_add(W, P.oxygentank, W.outpost,
            { into = ox_cab(W, W.outpost, { name = "m", tags = "container,mobilecontainer", }), }))
        local carried_crate = ox_cab(W, W.outpost, { name = "carriedcrate", tags = "crate", })
        rawset(carried_crate, "ParentInventory", { _clr_type = "Barotrauma.CharacterInventory", Owner = W.residents[1], })
        case("carried crate", ox_add(W, P.oxygentank, W.outpost, { into = carried_crate, }))
        local gone = ox_add(W, P.oxygentank, W.outpost, { into = W.out_cab, })
        local moved_before = ox_add(W, P.oxygentank, W.outpost, { into = W.out_cab, })
        local other_quality = ox_add(W, P.oxygentank, W.outpost, { into = W.out_cab, })
        local fine = ox_add(W, P.oxygentank, W.outpost, { into = W.out_cab, })
        local items = {}
        for _, c in ipairs(cases) do items[#items + 1] = ox_item_plan(c.it, "outpost") end
        items[#items + 1] = ox_item_plan(gone, "outpost")
        items[#items + 1] = ox_item_plan(moved_before, "outpost")
        items[#items + 1] = ox_item_plan(other_quality, "outpost")
        items[#items + 1] = ox_item_plan(fine, "outpost")
        gone.Removed = true
        W.sub_cab.OwnInventory._place(moved_before)
        other_quality.Quality = 3
        local done = ox_move(W, items)
        check("OA6 the transfer ended", done ~= nil)
        for _, c in ipairs(cases) do
            check("OA6 never touched: " .. c.name, c.it.Submarine == W.outpost and c.it.Container == c.home)
        end
        eq("OA6 the removed one stays out", gone.Container, W.out_cab)
        eq("OA6 the one already moved is not moved again (one put)", moved_before.Container, W.sub_cab)
        eq("OA6 the one whose quality changed stays", other_quality.Container, W.out_cab)
        eq("OA6 the fine one moved", fine.Container, W.sub_cab)
        eq("OA6 one taken", done.taken, 1)
        eq("OA6 none without room", done.no_room, 0)
    end)

    run_test("OA7 moving: no room leaves the rest where it is; ranking by preferred containers, crates, other storage, "
        .. "a container holding the type first, stacks before empty slots; sends too", function()
        local W = ox_station()
        local P = W.P
        local med = ox_type(W, "antibiotics", "Antibiotics", QM_CAT.Medical,
            { prefers = { primary = { "medcab", }, secondary = { "storagecab", }, }, stack = 2, })
        W.sub_cab.Tags = "container" -- plain storage, rank other
        local crate = ox_cab(W, W.main, { name = "crate", tags = "crate", slots = 1, hull = W.hold, })
        local storagecab = ox_cab(W, W.main, { name = "storagecab", tags = "container,storagecab", slots = 1, hull = W.hold, })
        local medcab = ox_cab(W, W.main, { name = "medcab", tags = "container,medcab", slots = 1, hull = W.hold, })
        local pills = {}
        for i = 1, 9 do pills[i] = ox_add(W, med, W.outpost, { into = W.out_cab, }) end
        local items = {}
        for i = 1, 9 do items[i] = ox_item_plan(pills[i], "outpost") end
        -- Room: medcab 2 (one slot, stack 2), storagecab 2, crate 2, the plain cabinet 12 slots x 2: all fit; then fill the
        -- plain cabinet so only 1 slot is left.
        for _ = 1, 11 do ox_add(W, P.oxygentank, W.main, { into = W.sub_cab, }) end
        local done = ox_move(W, items)
        local where = {}
        for i = 1, 9 do where[i] = pills[i].Container == medcab and "M" or pills[i].Container == storagecab and "S"
            or pills[i].Container == crate and "C" or pills[i].Container == W.sub_cab and "P" or "-" end
        eq("OA7 primary, secondary, crate, other, then no room", table.concat(where), "MMSSCCPP-")
        eq("OA7 counts", done.taken .. "/" .. done.no_room, "8/1")
        eq("OA7 the one without room stays at the outpost", pills[9].Submarine, W.outpost)

        -- Within a rank, a container the read found holding the type first; in a container its stack before an empty slot.
        W = ox_station()
        P = W.P
        ox_cab(W, W.outpost, { name = "a", slots = 3, })
        local b = ox_cab(W, W.outpost, { name = "b", slots = 3, })
        local held = ox_add(W, P.steel, W.outpost, { into = b, })
        b.OwnInventory._slots[3][1] = held -- the stack in b's third slot, its first empty
        b.OwnInventory._slots[1] = {}
        local bar = ox_add(W, P.steel, W.main, { into = W.sub_cab, })
        done = ox_move(W, { ox_item_plan(bar, "sub"), }, { outpost = { steel = { [b.ID] = true, }, }, sub = {}, })
        eq("OA7 sent into the container holding the type", bar.Container, b)
        eq("OA7 onto its stack", b.OwnInventory._slots[3][2], bar)
        eq("OA7 a send counts as sent", done.sent, 1)
    end)

    run_test("OA8 the budget: a frame past its time still moves one item, and only one; round end, undocking and a reload "
        .. "stop a transfer with a message", function()
        local W = ox_station()
        local P = W.P
        local tanks = {}
        for i = 1, 4 do tanks[i] = ox_add(W, P.oxygentank, W.outpost, { into = W.out_cab, }) end
        local move = QuartermasterOutpost.move
        local items = {}
        for i = 1, 4 do items[i] = ox_item_plan(tanks[i], "outpost") end
        move.begin({ outpost = W.outpost, items = items, holds = { outpost = {}, sub = {}, }, })
        move.clock = slow_clock()
        local steps, last, per_frame = 0, 0, {}
        local done = nil
        while done == nil and steps < 200 do
            steps = steps + 1
            done = move.tick(function() return W.docked end)
            local moved = 0
            for i = 1, 4 do if tanks[i].Submarine == W.main then moved = moved + 1 end end
            if moved ~= last then per_frame[#per_frame + 1] = moved - last end
            last = moved
        end
        move.clock = os.clock
        check("OA8 it ended", done ~= nil)
        eq("OA8 one item per frame", table.concat(per_frame, ","), "1,1,1,1")

        -- Through the tab, with the clock slowed: round end after the first item.
        local function start(W2)
            local view, sv = ox_open(W2)
            for _ = 1, 3 do qm_find(view.root, "qm_xfer_more"):OnClicked() end
            local tab_cart = QuartermasterOutpost.transfer_tab.get_state().cart.take
            eq("OA8 three in the cart", tab_cart["oxygentank|0"], 3)
            sv.transfer.OnClicked()
            QuartermasterOutpost.move.clock = slow_clock()
            W2.env.message_boxes[#W2.env.message_boxes].Buttons[1].OnClicked()
            return view, sv
        end
        local function aboard(W2)
            local n = 0
            for _, it in ipairs(W2.sub_items) do if it.Prefab == W2.P.oxygentank then n = n + 1 end end
            return n
        end
        local function until_one(W2)
            for _ = 1, 50 do
                if aboard(W2) >= 1 then return end
                qm_frame(W2.env)
            end
        end
        W = ox_station()
        for _ = 1, 4 do ox_add(W, W.P.oxygentank, W.outpost, { into = W.out_cab, }) end
        start(W)
        until_one(W)
        Quartermaster.tablet.round_end()
        eq("OA8 round end: stopped", QuartermasterOutpost.move.running(), false)
        eq("OA8 round end: the message", W.env.messages[#W.env.messages].text,
            "Transfer stopped: the round ended. Taken: 1, sent: 0.")
        for _ = 1, 5 do qm_frame(W.env) end
        eq("OA8 round end: no more moved", aboard(W), 1)

        W = ox_station()
        for _ = 1, 4 do ox_add(W, W.P.oxygentank, W.outpost, { into = W.out_cab, }) end
        start(W)
        until_one(W)
        W.docked = false
        qm_frame(W.env)
        eq("OA8 undocked: the message", W.env.messages[#W.env.messages].text,
            "Transfer stopped: the submarine undocked. Taken: 1, sent: 0.")
        eq("OA8 undocked: no more moved", aboard(W), 1)

        W = ox_station()
        for _ = 1, 4 do ox_add(W, W.P.oxygentank, W.outpost, { into = W.out_cab, }) end
        start(W)
        until_one(W)
        local tab = QuartermasterOutpost.transfer_tab
        Quartermaster.tablet = setmetatable({}, { __index = Quartermaster.tablet, })
        tab.tick(true)
        eq("OA8 reloaded: the message", W.env.messages[#W.env.messages].text,
            "Transfer stopped: the mod was reloaded. Taken: 1, sent: 0.")
        eq("OA8 reloaded: stopped", QuartermasterOutpost.move.running(), false)
        QuartermasterOutpost.move.clock = os.clock
    end)

    -- A crafting material the game's recipes use (Quartermaster's materials.lua: a Material type in one recipe keeps 8
    -- at Normal): W.P.titanium, its recipe on a product listed in ItemPrefab.Prefabs, as the Sell tab's Suggest tests
    -- give them (h.sg_prefab).
    local function ox_material(W)
        local p = ox_type(W, "titanium", "Titanium", QM_CAT.Material, { stack = 8, })
        h.sg_prefab(W.env, W.prefab("titaniumproduct", "Titanium Product", QM_CAT.Equipment), {}, { { "id:titanium", }, })
        h.sg_prefab(W.env, p, { "smallitem", })
        return p
    end

    -- Frames until the recipe scan has ended; its state.
    local function ox_recipes(W)
        local materials = Quartermaster.sell_tab.materials
        for _ = 1, 500 do
            local state = materials.state()
            if state == "done" or state == "failed" then return state end
            qm_frame(W.env)
        end
        return materials.state()
    end

    run_test("OA9 marks: Suggest on a material the recipes use splits the surplus into for-you and to-sell copies; right "
        .. "after the transfer the to-sell ones carry the sell mark and the for-you ones do not; a hand edit drops the "
        .. "split; a copy picked by hand loses its mark", function()
        local W = ox_station()
        local P = W.P
        ox_material(W)
        -- At the outpost 10 titanium, every one marked; aboard 4, short of the keep level 8 by 4: 4 for you, 6 to sell.
        local bars = {}
        for i = 1, 10 do
            bars[i] = ox_add(W, P.titanium, W.outpost, { into = W.out_cab, })
            bars[i].AddTag("qm_for_sale")
        end
        for _ = 1, 4 do ox_add(W, P.titanium, W.main, { into = W.sub_cab, }) end
        local view, sv = ox_open(W)
        eq("OA9 the recipes read", ox_recipes(W), "done")
        qm_frame(W.env)
        local tab = QuartermasterOutpost.transfer_tab
        qm_find(view.root, "qm_xfer_suggest").OnClicked()
        qm_frame(W.env)
        local st = tab.get_state()
        eq("OA9 Suggest: all 10", st.cart.take["titanium|0"], 10)
        local s = st.split.take["titanium|0"]
        eq("OA9 Suggest's split", s ~= nil and (s.for_you .. "/" .. s.to_sell) or nil, "4/6")
        eq("OA9 the line's reason", ox_line(sv, "take", "titanium|0"), "10/Sub: 4/10/for you, to sell")
        -- A hand edit drops the split; Suggest again sets it.
        qm_find(view.root, "qm_xfer_less"):OnClicked()
        eq("OA9 a hand edit drops the split", tab.get_state().split.take["titanium|0"], nil)
        qm_find(view.root, "qm_xfer_suggest").OnClicked() -- Show all
        qm_find(view.root, "qm_xfer_suggest").OnClicked()
        qm_frame(W.env)
        eq("OA9 Suggest again: the split", tab.get_state().split.take["titanium|0"] ~= nil, true)
        sv.transfer.OnClicked()
        W.env.message_boxes[#W.env.message_boxes].Buttons[1].OnClicked()
        for _ = 1, 5 do qm_frame(W.env) end
        local aboard, marks = 0, 0
        for _, it in ipairs(bars) do
            if it.Submarine == W.main then
                aboard = aboard + 1
                if marked(it) then marks = marks + 1 end
            end
        end
        eq("OA9 all 10 aboard: 6 marked to sell, the 4 for you unmarked", aboard .. "/" .. marks, "10/6")
        eq("OA9 RemoveTag took an Identifier", W.tag_calls.remove >= 4, true)
        -- Picked by hand: a marked tank taken with + loses its mark (added once the read after the transfer ended).
        ox_settle(W)
        local tank = ox_add(W, P.oxygentank, W.outpost, { into = W.out_cab, })
        tank.AddTag("qm_for_sale")
        W.env.advance(W.env.now + ox_tab().READ_INTERVAL + 1)
        ox_settle(W)
        qm_find(sv.list.Content, "qm_xfer_row:oxygentank|0").FindChild("qm_xfer_more", true):OnClicked()
        eq("OA9 by hand: no split", tab.get_state().split.take["oxygentank|0"], nil)
        sv.transfer.OnClicked()
        W.env.message_boxes[#W.env.message_boxes].Buttons[1].OnClicked()
        for _ = 1, 5 do qm_frame(W.env) end
        eq("OA9 by hand: aboard, unmarked", tostring(tank.Submarine == W.main) .. "/" .. tostring(marked(tank)), "true/false")
    end)

    run_test("OA10 a failed read keeps the last list and says so once; the cart is cut to a new read; Escape closes the "
        .. "box as No; Locate buttons follow the setting", function()
        local W = ox_station()
        for _ = 1, 3 do ox_add(W, W.P.oxygentank, W.outpost, { into = W.out_cab, }) end
        local view, sv = ox_open(W)
        local tab = QuartermasterOutpost.transfer_tab
        local first = tab.get_state().result
        W.env.fail_sub_scan = true
        W.env.advance(W.env.now + ox_tab().READ_INTERVAL + 1)
        ox_settle(W)
        W.env.advance(W.env.now + ox_tab().READ_INTERVAL + 1)
        ox_settle(W)
        eq("OA10 the last list kept", tab.get_state().result, first)
        local said = 0
        for _, m in ipairs(W.env.messages) do
            if m.text == "Could not read the items. See the console (F3)." then said = said + 1 end
        end
        eq("OA10 said once", said, 1)
        W.env.fail_sub_scan = false
        for _ = 1, 3 do qm_find(view.root, "qm_xfer_more"):OnClicked() end
        eq("OA10 three in the cart", tab.get_state().cart.take["oxygentank|0"], 3)
        -- The box is open while a read cuts the cart: Yes then moves nothing.
        sv.transfer.OnClicked()
        local stale = W.env.message_boxes[#W.env.message_boxes]
        local gone = W.outpost_items[#W.outpost_items]
        W.out_cab.OwnInventory._remove(gone)
        remove_from(W.outpost_items, gone)
        gone.Removed = true
        W.env.advance(W.env.now + ox_tab().READ_INTERVAL + 1)
        ox_settle(W)
        eq("OA10 cut to the two left", tab.get_state().cart.take["oxygentank|0"], 2)
        stale.Buttons[1].OnClicked()
        eq("OA10 Yes after the cut: nothing moves", QuartermasterOutpost.move.running(), false)
        eq("OA10 Yes after the cut: said", W.env.messages[#W.env.messages].text, "The cart changed, so nothing was moved.")
        sv.transfer.OnClicked()
        local box = W.env.message_boxes[#W.env.message_boxes]
        eq("OA10 Escape closes it", tab.close_box(), true)
        eq("OA10 closed", box.Closed, true)
        check("OA10 a Locate button with the setting on", qm_find(sv.list.Content, "qm_locate") ~= nil
            or qm_find(sv.panel, "qm_locate") ~= nil)
        eq("OA10 the tab still works", Quartermaster.tablet.is_tab_broken("outpost_transfer"), false)
    end)

    run_test("OA11 a located outpost item stays located while its search can be looked at (the Item Finder tab, then no "
        .. "window open), and is cleared back on the Manifest and at the next window", function()
        local W = ox_station()
        for _, o in ipairs({ W.main, W.outpost, }) do
            o.IsEntityFoundOnThisSub = function(entity) return entity.Submarine == o end -- MoonSharp: no function o.f() in a loop
        end
        -- The captain ashore with a finder tablet in hand.
        local mm = h.qm_finder_tablet(W.env, W, W.tablet, function() return W.outpost_items end)
        W.captain.Submarine = W.outpost
        relocate(W, W.tablet, W.outpost)
        W.captain.WorldPosition, W.tablet.WorldPosition = { X = 0, Y = 0, }, { X = 0, Y = 0, }
        ox_add(W, W.P.oxygentank, W.outpost, { into = W.out_cab, })
        local locate = Quartermaster.tablet.locate
        local function frames(n)
            for _ = 1, n do
                W.env.advance(W.env.now + 0.1)
                qm_frame(W.env)
            end
        end
        local view, sv = ox_open(W)
        local function click()
            local entry = sv.entries["take\1oxygentank|0"]
            eq("OA11 Locate ready", entry.locate.Enabled, true)
            entry.locate.OnClicked()
        end
        click()
        eq("OA11 the window shows the Item Finder", view.tab, Quartermaster.tablet.TAB_FINDER)
        eq("OA11 searched", #mm.searches, 1)
        frames(50)
        eq("OA11 still located after 5 s", locate.located_pid(), "oxygentank")
        check("OA11 its search still there", mm.searchedPrefab == W.P.oxygentank)
        -- Back on the tab: still located, and the button clears it and finds the outpost's finder again at once.
        qm_find(view.root, "qm_tab:outpost_transfer").OnClicked()
        qm_frame(W.env)
        eq("OA11 back on the tab: located", locate.located_pid(), "oxygentank")
        ox_settle(W)
        sv.entries["take\1oxygentank|0"].locate.OnClicked()
        eq("OA11 a second click clears it", locate.located_pid(), nil)
        qm_frame(W.env)
        click()
        -- The Manifest lists the submarine: the search goes.
        qm_find(view.root, "qm_tab:manifest").OnClicked()
        qm_frame(W.env)
        eq("OA11 on the Manifest: cleared", locate.located_pid(), nil)
        check("OA11 on the Manifest: its search too", mm.searchedPrefab == nil)
        -- The same with frames on the Item Finder tab in between, and the submarine's rows work again back aboard.
        ox_open(W)
        click()
        frames(3)
        eq("OA11 held on the Item Finder", locate.located_pid(), "oxygentank")
        qm_find(view.root, "qm_tab:manifest").OnClicked()
        frames(3)
        eq("OA11 on the Manifest later: cleared", locate.located_pid(), nil)
        W.captain.Submarine = W.main
        relocate(W, W.tablet, W.main)
        frames(60)
        eq("OA11 back aboard: a submarine row's Locate is ready", locate.row_state("steel"), "ready")
        W.captain.Submarine = W.outpost
        relocate(W, W.tablet, W.outpost)
        ox_settle(W)
        -- The window closed with an item located: kept, as the window's own, until a window opens.
        ox_open(W)
        click()
        W.put_away(W.captain)
        frames(5)
        eq("OA11 no window open: still located", locate.located_pid(), "oxygentank")
        W.captain._held = { W.tablet, }
        frames(2)
        eq("OA11 the next window: cleared", locate.located_pid(), nil)
        -- The hotkey's window, the tablet carried, not in hand.
        W.put_away(W.captain)
        W.give(W.captain, W.tablet)
        frames(2)
        h.qm_press(W.env)
        ox_settle(W)
        local hv, hotkey_open = Quartermaster.tablet.get_hotkey_view()
        eq("OA11 the hotkey's window", hotkey_open, true)
        qm_find(hv.root, "qm_tab:outpost_transfer").OnClicked()
        ox_settle(W)
        sv = hv.outpost_transfer
        click()
        eq("OA11 the hotkey's window shows the Item Finder", hv.tab, Quartermaster.tablet.TAB_FINDER)
        frames(20)
        eq("OA11 the hotkey's window: still located", locate.located_pid(), "oxygentank")
        hv.tab_buttons.manifest.OnClicked()
        frames(3)
        eq("OA11 the hotkey's window on the Manifest: cleared", locate.located_pid(), nil)
        eq("OA11 nothing logged", #h.qm_tablet_logs(W.env), 0)
    end)

    run_test("OA12 destinations are checked before each put: never a container the transfer moves (nor one inside it), one "
        .. "carried off, removed or gone to the other side; containers move last", function()
        local function station()
            local W = ox_station()
            W.pill = ox_type(W, "antibiotics", "Antibiotics", QM_CAT.Medical)
            ox_cab(W, W.main, { name = "shelf", tags = "container,cargocontainer", slots = 4, hull = W.hold, })
            ox_cab(W, W.outpost, { name = "oshelf", tags = "container,cargocontainer", slots = 4, })
            return W
        end
        -- A crate aboard is sent: a pill taken in the same transfer would rank it first.
        local W = station()
        local crate = ox_cab(W, W.main, { name = "metalcrate", tags = "crate", slots = 20, hull = W.hold, })
        local inner = ox_cab(W, W.main, { name = "innercrate", tags = "crate", slots = 2, into = crate, })
        local pill = ox_add(W, W.pill, W.outpost, { into = W.out_cab, })
        local done = ox_move(W, { ox_item_plan(pill, "outpost"), ox_item_plan(crate, "sub"), })
        eq("OA12 counts", done.taken .. "/" .. done.sent .. "/" .. done.no_room, "1/1/0")
        eq("OA12 the crate was sent", crate.Submarine, W.outpost)
        check("OA12 the pill is not in it, nor in the crate inside", pill.Container ~= crate and pill.Container ~= inner)
        eq("OA12 the pill is aboard", pill.Submarine, W.main)

        -- A crate to be sent is looked at once, not again for each item taken.
        W = station()
        crate = ox_cab(W, W.main, { name = "metalcrate", tags = "crate", slots = 20, hull = W.hold, })
        local plan = { ox_item_plan(crate, "sub"), }
        for _ = 1, 5 do
            plan[#plan + 1] = ox_item_plan(ox_add(W, W.pill, W.outpost, { into = W.out_cab, }), "outpost")
        end
        done = ox_move(W, plan)
        eq("OA12 five taken, the crate sent", done.taken .. "/" .. done.sent, "5/1")

        -- The other way: a crate taken, a pill sent.
        W = station()
        crate = ox_cab(W, W.outpost, { name = "metalcrate", tags = "crate", slots = 20, })
        pill = ox_add(W, W.pill, W.main, { into = W.sub_cab, })
        done = ox_move(W, { ox_item_plan(crate, "outpost"), ox_item_plan(pill, "sub"), })
        eq("OA12 other way: counts", done.taken .. "/" .. done.sent, "1/1")
        eq("OA12 other way: the crate aboard", crate.Submarine, W.main)
        check("OA12 other way: the pill at the outpost, not in the crate", pill.Submarine == W.outpost and pill.Container ~= crate)

        -- A crate and an item in it, the crate first in the plan: both counted.
        W = station()
        crate = ox_cab(W, W.outpost, { name = "metalcrate", tags = "crate", slots = 20, })
        pill = ox_add(W, W.pill, W.outpost, { into = crate, })
        done = ox_move(W, { ox_item_plan(crate, "outpost"), ox_item_plan(pill, "outpost"), })
        eq("OA12 a crate and its content: both taken", done.taken .. "/" .. (done.gone or 0), "2/0")

        -- A crate found as a destination, then changed before the first put.
        local function changed(name, change)
            W = station()
            crate = ox_cab(W, W.main, { name = "metalcrate", tags = "crate", slots = 20, hull = W.hold, })
            pill = ox_add(W, W.pill, W.outpost, { into = W.out_cab, })
            local move = QuartermasterOutpost.move
            move.begin({ outpost = W.outpost, items = { ox_item_plan(pill, "outpost"), },
                holds = { outpost = {}, sub = {}, }, })
            local docked_asked = 0
            move.clock = slow_clock()
            local ended = nil
            for _ = 1, 300 do
                ended = move.tick(function()
                    docked_asked = docked_asked + 1
                    return true
                end)
                if ended ~= nil then break end
                -- One item or one ranking a frame: the crate, the last of the five aboard, is listed by now.
                if docked_asked == 6 then change() end
            end
            move.clock = os.clock
            check("OA12 " .. name .. ": ended", ended ~= nil and docked_asked > 6, tostring(docked_asked))
            eq("OA12 " .. name .. ": another container took it", pill.Container ~= crate and pill.Submarine == W.main, true)
        end
        changed("carried off", function()
            rawset(crate, "ParentInventory", { _clr_type = "Barotrauma.CharacterInventory", Owner = W.captain, })
        end)
        changed("removed", function() crate.Removed = true end)
        changed("gone to the outpost", function() relocate(W, crate, W.outpost) end)
        changed("locked", function() crate.OwnInventory.Locked = true end)
        changed("hidden", function() crate.IsHidden = true end)
    end)

    run_test("OA13 moving: an error on one item is logged and the rest move; a container full for a part-used copy still "
        .. "takes full ones; an item on a part docked to the outpost moves; the destinations unreadable: stopped", function()
        local W = ox_station()
        local P = W.P
        local tanks = {}
        for i = 1, 3 do tanks[i] = ox_add(W, P.oxygentank, W.outpost, { into = W.out_cab, }) end
        local real = W.sub_cab.OwnInventory.TryPutItem
        W.sub_cab.OwnInventory.TryPutItem = function(x, ...)
            if x == tanks[1] then error("put failed") end
            return real(x, ...)
        end
        local done = ox_move(W, { ox_item_plan(tanks[1], "outpost"), ox_item_plan(tanks[2], "outpost"),
            ox_item_plan(tanks[3], "outpost"), })
        eq("OA13 the other two moved", done.taken .. "/" .. done.no_room, "2/1")
        eq("OA13 the failed one stays", tanks[1].Container, W.out_cab)
        eq("OA13 logged", #logs_with(W.env, "put failed"), 1)

        -- The mark raises once the item is aboard: it counts as taken, and the next one still moves.
        W = ox_station()
        local two = {}
        for i = 1, 2 do two[i] = ox_add(W, W.P.oxygentank, W.outpost, { into = W.out_cab, }) end
        two[1].AddTag = function() error("mark failed") end
        done = ox_move(W, { ox_item_plan(two[1], "outpost", true), ox_item_plan(two[2], "outpost", true), })
        eq("OA13 a failed mark: both taken", done.taken .. "/" .. done.no_room, "2/0")
        check("OA13 a failed mark: both aboard, the second marked", two[1].Submarine == W.main
            and two[2].Submarine == W.main and marked(two[2]))
        eq("OA13 a failed mark: logged", #logs_with(W.env, "mark failed"), 1)

        -- One slot with room for full copies only (a stack holds full or part-used ones, never both).
        W = ox_station()
        local pill = ox_type(W, "antibiotics", "Antibiotics", QM_CAT.Medical, { stack = 8, })
        W.sub_cab = nil
        for i = #W.sub_items, 1, -1 do
            if W.sub_items[i].OwnInventory ~= nil and W.sub_items[i] ~= W.tablet then table.remove(W.sub_items, i) end
        end
        local one = ox_cab(W, W.main, { name = "one", slots = 1, hull = W.hold, })
        ox_add(W, pill, W.main, { into = one, })
        local part = ox_add(W, pill, W.outpost, { into = W.out_cab, cond = 50, })
        local full = ox_add(W, pill, W.outpost, { into = W.out_cab, })
        done = ox_move(W, { ox_item_plan(part, "outpost"), ox_item_plan(full, "outpost"), })
        eq("OA13 the part-used one has no room, the full one goes", done.taken .. "/" .. done.no_room, "1/1")
        eq("OA13 the full one", full.Container, one)

        W = ox_station()
        local dock = { _clr_type = "Barotrauma.Submarine", ID = 901, TeamID = "Team1", Info = { Type = "Outpost", }, }
        local tank = ox_add(W, W.P.oxygentank, W.outpost, { into = W.out_cab, })
        tank.Submarine, W.out_cab.Submarine = dock, dock
        W.links[#W.links + 1] = { W.outpost, dock, }
        done = ox_move(W, { ox_item_plan(tank, "outpost"), })
        eq("OA13 from a docked part of the outpost", done.taken .. "/" .. (done.gone or 0), "1/0")

        W = ox_station()
        tank = ox_add(W, W.P.oxygentank, W.outpost, { into = W.out_cab, })
        W.main.GetItems = function() error("no items") end
        done = ox_move(W, { ox_item_plan(tank, "outpost"), })
        eq("OA13 unreadable destinations: stopped", done.stopped, "failed")
        eq("OA13 nothing runs on", QuartermasterOutpost.move.running(), false)
    end)

    run_test("OA14 full copies go before part-used ones; a cut line keeps its split right; the box closes as No on "
        .. "undocking; a transfer drops the read in progress; animals are no residents; the walk's item cap", function()
        local W = ox_station()
        local part = ox_add(W, W.P.oxygentank, W.outpost, { into = W.out_cab, cond = 50, })
        local full = ox_add(W, W.P.oxygentank, W.outpost, { into = W.out_cab, })
        local view, sv = ox_open(W)
        local tab = QuartermasterOutpost.transfer_tab
        local function boxed()
            sv.transfer.OnClicked()
            return W.env.message_boxes[#W.env.message_boxes]
        end
        qm_find(view.root, "qm_xfer_more"):OnClicked()
        -- A read starting as Yes is clicked: dropped, so the one after the transfer is fresh.
        W.env.advance(W.env.now + ox_tab().READ_INTERVAL + 1)
        local clock = Quartermaster.tablet.clock
        Quartermaster.tablet.clock = slow_clock()
        local box = boxed()
        qm_frame(W.env)
        eq("OA14 a read in progress", tab.get_state().reading, true)
        box.Buttons[1].OnClicked()
        eq("OA14 dropped by the transfer", tab.get_state().reading, false)
        Quartermaster.tablet.clock = clock
        ox_settle(W)
        eq("OA14 the full one went", full.Submarine, W.main)
        eq("OA14 the part-used one stayed", part.Submarine, W.outpost)

        local more = {}
        for i = 1, 3 do more[i] = ox_add(W, W.P.oxygentank, W.outpost, { into = W.out_cab, }) end
        W.env.advance(W.env.now + ox_tab().READ_INTERVAL + 1)
        ox_settle(W)
        for _ = 1, 4 do qm_find(view.root, "qm_xfer_more"):OnClicked() end
        tab.get_state().split.take["oxygentank|0"] = { for_you = 2, to_sell = 2, }
        W.out_cab.OwnInventory._remove(more[1])
        remove_from(W.outpost_items, more[1])
        more[1].Removed = true
        W.env.advance(W.env.now + ox_tab().READ_INTERVAL + 1)
        ox_settle(W)
        local s = tab.get_state().split.take["oxygentank|0"]
        -- Three copies are left, two of them clean and full: a line Suggest filled is cut to those two.
        eq("OA14 cut to its 2 clean full copies: to sell kept, for you the rest", s.for_you .. "/" .. s.to_sell, "0/2")

        box = boxed()
        W.docked = false
        qm_frame(W.env)
        qm_frame(W.env)
        eq("OA14 undocked: the box closed", box.Closed, true)
        W.docked = true

        ox_residents(W, 2)
        Character.CharacterList[#Character.CharacterList + 1] = { _clr_type = "Barotrauma.Character", ID = 5990,
            Name = "Pet", DisplayName = "Pet", TeamID = 3, IsHuman = false, IsDead = false, Submarine = W.outpost, }
        local site = QuartermasterOutpost.site
        eq("OA14 two residents, the animal not counted", site.population(W.outpost), 2)

        -- The walk reads SCAN_PER_FRAME items a frame at most, however fast.
        site.clock = function() return 0 end
        site.SCAN_PER_FRAME = 1
        site.round_end()
        local frames, here = 0, #W.outpost_items
        while not site.found().sub and frames < 500 do
            frames = frames + 1
            site.frame(1000 + frames * 0.001, "tab")
        end
        site.clock, site.SCAN_PER_FRAME = os.clock, 100
        check("OA14 an item a frame", frames > here and frames < 500, frames .. " frames, " .. here .. " items")
    end)

    run_test("OA15 install: Quartermaster's window or Sell tab not loaded (Quartermaster.works) gives one line naming them, "
        .. "never the needs line; an install that raises says not loaded and leaves the marks off; the server does "
        .. "nothing; each plug-in point missing is named", function()
        local window_line = ADDON_LOG .. "Quartermaster's window did not load (tablet, sell_tab); see its console lines "
            .. "above. The add-on is off."
        local W = ox_world({ order = "none", })
        W.env.load_mod()
        Quartermaster.works.tablet, Quartermaster.works.sell_tab = false, nil
        W.load_addon()
        eq("OA15 window not loaded: off", QuartermasterOutpost.installed, false)
        eq("OA15 window not loaded: the line", #logs_with(W.env, window_line), 1)
        QuartermasterOutpost.install()
        eq("OA15 window not loaded: said once", #logs_with(W.env, ADDON_LOG), 1)
        eq("OA15 window not loaded: never the needs line", #logs_with(W.env, "needs Quartermaster"), 0)
        W = ox_world({ order = "none", })
        W.env.load_mod()
        Quartermaster.works.sell_tab = false
        W.load_addon()
        eq("OA15 the Sell tab not loaded: named alone", #logs_with(W.env, ADDON_LOG .. "Quartermaster's window did not "
            .. "load (sell_tab); see its console lines above. The add-on is off."), 1)

        -- An install that raises part way: said, not installed, the marks never turned on.
        W = ox_world({ order = "none", })
        W.env.load_mod()
        local marks = {}
        local real_marks = Quartermaster.sell_tab.use_marks
        Quartermaster.sell_tab.use_marks = function(on)
            marks[#marks + 1] = tostring(on)
            return real_marks(on)
        end
        Quartermaster.tablet.add_tab = function() error("simulated add_tab failure", 0) end
        W.load_addon()
        eq("OA15 raising: off", QuartermasterOutpost.installed, false)
        eq("OA15 raising: said", #logs_with(W.env, ADDON_LOG .. "not loaded: simulated add_tab failure"), 1)
        eq("OA15 raising: the marks never on", table.concat(marks, ","), "")

        -- The server: nothing installed, no hook, nothing said.
        Quartermaster, QuartermasterOutpost = nil, nil
        local env = h.new_env({ server = true, })
        env.load_mod()
        local chunk = assert(loadfile(addon_dir .. "/Lua/Autorun/init.lua"))
        chunk(addon_dir, { Package = {}, Name = "Quartermaster H&H - Outpost", Path = addon_dir, })
        eq("OA15 server: nothing installed", tostring(QuartermasterOutpost.installed) .. "/"
            .. tostring(QuartermasterOutpost.transfer_tab), "nil/nil")
        eq("OA15 server: no hook", ((env.hooks or {})["Quartermaster.loaded"] or {})["QuartermasterOutpost.install"], nil)
        eq("OA15 server: nothing said", #logs_with(env, ADDON_LOG), 0)

        -- Each plug-in point taken away is named.
        ox_world()
        local qm = Quartermaster
        local missing = QuartermasterOutpost.missing
        eq("OA15 none missing", #missing(qm), 0)
        local cases = {
            { "tablet", qm, "tablet", },
            { "tablet.add_place", qm.tablet, "add_place", }, { "tablet.add_device", qm.tablet, "add_device", },
            { "tablet.add_tab", qm.tablet, "add_tab", }, { "tablet.place", qm.tablet, "place", },
            { "tablet.try", qm.tablet, "try", }, { "tablet.find_switches", qm.tablet, "find_switches", },
            { "tablet.read_switch", qm.tablet, "read_switch", },
            { "tablet.manifest.item_of", qm.tablet.manifest, "item_of", },
            { "tablet.manifest.item_of", qm.tablet.manifest, "new_pass", },
            { "tablet.manifest.check_item", qm.tablet.manifest, "check_item", },
            { "tablet.locate", qm.tablet.locate, "set_place", }, { "tablet.ui", qm.tablet.ui, "picker", },
            { "sell_tab", qm, "sell_tab", }, { "sell_tab.MARK_TAG", qm.sell_tab, "MARK_TAG", },
            { "sell_tab.use_marks", qm.sell_tab, "use_marks", },
            { "sell_tab.sell.identifier", qm.sell_tab.sell, "identifier", },
            { "sell_tab.materials", qm.sell_tab.materials, "counts", },
            { "sell_tab.materials", qm.sell_tab.materials, "keep_level", },
            { "sell_tab.materials", qm.sell_tab.materials, "scale", },
            { "sell_tab.materials", qm.sell_tab.materials, "step", },
            { "sell_tab.materials", qm.sell_tab.materials, "state", },
            { "shared", qm, "shared", }, { "shared", qm, "Path", },
        }
        for _, c in ipairs(cases) do
            local name, parent, key = c[1], c[2], c[3]
            local kept = parent[key]
            parent[key] = nil
            local got = missing(qm)
            parent[key] = kept
            local named = false
            for _, n in ipairs(got) do
                if n == name then named = true end
            end
            check("OA15 missing " .. key .. ": named " .. name, named, table.concat(got, ", "))
        end
    end)

    run_test("OA16 Suggest: greyed with the Sell tab's text while the recipe scan has failed; nothing to suggest says so; "
        .. "Outpost keeps Less, Normal and More, and missing (said once, Normal); items that could not be read: the "
        .. "window's note above the lines", function()
        -- A recipe scan that fails (a prefab's tags cannot be read).
        local W = ox_station()
        local bad = W.prefab("badrecipe", "Bad", QM_CAT.Material)
        h.sg_prefab(W.env, bad, {}, { { "id:steel", }, })
        getmetatable(bad).__index = function(_, k)
            if k == "Tags" then error("simulated tag read failure", 0) end
            return nil
        end
        local view, sv = ox_open(W)
        eq("OA16 the scan failed", ox_recipes(W), "failed")
        qm_frame(W.env)
        eq("OA16 failed: Suggest greyed", sv.suggest.Enabled, false)
        eq("OA16 failed: the Sell tab's text", sv.suggest.ToolTip.SanitizedValue,
            "Could not read the recipes. See the console (F3).")
        -- Nothing to suggest.
        qm_find(view.root, "qm_xfer_suggest").OnClicked()
        eq("OA16 nothing to suggest: said", W.env.messages[#W.env.messages].text, "Nothing to suggest.")

        -- The keep setting, read live: 20 tanks at the outpost (P 1): it keeps 8 (Normal), 4 (Less) or 16 (More).
        W = ox_station()
        for _ = 1, 20 do ox_add(W, W.P.oxygentank, W.outpost, { hull = W.store, }) end
        view, sv = ox_open(W)
        local function suggested()
            local button = qm_find(view.root, "qm_xfer_suggest")
            if sv.narrow ~= nil then button.OnClicked() end
            button.OnClicked()
            qm_frame(W.env)
            return QuartermasterOutpost.transfer_tab.get_state().cart.take["oxygentank|0"]
        end
        eq("OA16 Normal", suggested(), 12)
        W.addon_settings.OutpostKeep.Value = "Less"
        eq("OA16 Less", suggested(), 16)
        W.addon_settings.OutpostKeep.Value = "More"
        eq("OA16 More", suggested(), 4)
        W.addon_settings.OutpostKeep.Value = "Lots"
        eq("OA16 another value: Normal", suggested(), 12)
        -- The setting missing: said once, Normal.
        W = ox_station({ order = "none", })
        W.addon_settings.OutpostKeep = nil
        for _ = 1, 20 do ox_add(W, W.P.oxygentank, W.outpost, { hull = W.store, }) end
        W.env.load_mod()
        W.load_addon()
        view, sv = ox_open(W)
        eq("OA16 missing: said", #logs_with(W.env, ADDON_LOG .. "setting OutpostKeep not found; its default is used."), 1)
        eq("OA16 missing: Normal", suggested(), 12)

        -- An outpost item that cannot be read: the note, and never "nothing here can be moved".
        W = ox_station()
        local unreadable = ox_add(W, W.P.oxygentank, W.outpost, { into = W.out_cab, })
        unreadable.GetRootInventoryOwner = function() error("simulated item failure", 0) end
        view, sv = ox_open(W)
        eq("OA16 skipped: counted", QuartermasterOutpost.transfer_tab.get_state().result.skipped, 1)
        local note = qm_find(sv.list.Content, "qm_partial")
        eq("OA16 skipped: the note", note and note.Text.SanitizedValue,
            "1 items could not be read, so totals may be short.")
        eq("OA16 skipped: above the lines", sv.list.Content._children[1], note)
        eq("OA16 skipped: no empty line", qm_find(sv.list.Content, "qm_xfer_empty"), nil)
        -- Locate switched off: the lines are made again (as at a new width), the note with them.
        W.env.settings.LocateButton.Value = false
        for _ = 1, 3 do qm_frame(W.env) end
        local again = qm_find(sv.list.Content, "qm_partial")
        check("OA16 skipped: the note made again with the lines", again ~= nil and again ~= note)
    end)

    run_test("OA17 the transfer's messages: items changed or gone named at the end and when stopped; a transfer still "
        .. "under way; the mod reloaded with the box open; Escape closes the box as No; Locate off: no buttons", function()
        local W = ox_station()
        for _ = 1, 2 do ox_add(W, W.P.oxygentank, W.outpost, { into = W.out_cab, }) end
        local view, sv = ox_open(W)
        for _ = 1, 2 do qm_find(view.root, "qm_xfer_more"):OnClicked() end
        sv.transfer.OnClicked()
        QuartermasterOutpost.transfer_tab.get_state().result.by_key.take["oxygentank|0"].full[1].Quality = 3
        W.env.message_boxes[#W.env.message_boxes].Buttons[1].OnClicked()
        for _ = 1, 5 do qm_frame(W.env) end
        eq("OA17 done, one changed", W.env.messages[#W.env.messages].text,
            "Taken: 1, sent: 0, no room: 0. Changed or gone: 1.")

        -- Stopped (round end) after one changed and one taken.
        W = ox_station()
        for _ = 1, 4 do ox_add(W, W.P.oxygentank, W.outpost, { into = W.out_cab, }) end
        view, sv = ox_open(W)
        for _ = 1, 3 do qm_find(view.root, "qm_xfer_more"):OnClicked() end
        sv.transfer.OnClicked()
        QuartermasterOutpost.transfer_tab.get_state().result.by_key.take["oxygentank|0"].full[1].Quality = 3
        QuartermasterOutpost.move.clock = slow_clock()
        W.env.message_boxes[#W.env.message_boxes].Buttons[1].OnClicked()
        local function aboard()
            local n = 0
            for _, it in ipairs(W.sub_items) do if it.Prefab == W.P.oxygentank then n = n + 1 end end
            return n
        end
        for _ = 1, 50 do
            if aboard() >= 1 then break end
            qm_frame(W.env)
        end
        -- A second transfer asked for meanwhile: still under way.
        qm_find(view.root, "qm_xfer_more"):OnClicked()
        sv.transfer.OnClicked()
        W.env.message_boxes[#W.env.message_boxes].Buttons[1].OnClicked()
        eq("OA17 under way: said", W.env.messages[#W.env.messages].text, "A transfer is still under way.")
        Quartermaster.tablet.round_end()
        QuartermasterOutpost.move.clock = os.clock
        eq("OA17 stopped, one changed", W.env.messages[#W.env.messages].text,
            "Transfer stopped: the round ended. Taken: 1, sent: 0. Changed or gone: 1.")

        -- The box open while the mod's table is replaced: Yes moves nothing and says so.
        W = ox_station()
        for _ = 1, 2 do ox_add(W, W.P.oxygentank, W.outpost, { into = W.out_cab, }) end
        view, sv = ox_open(W)
        qm_find(view.root, "qm_xfer_more"):OnClicked()
        sv.transfer.OnClicked()
        local real_tablet = Quartermaster.tablet
        Quartermaster.tablet = setmetatable({}, { __index = real_tablet, })
        W.env.message_boxes[#W.env.message_boxes].Buttons[1].OnClicked()
        Quartermaster.tablet = real_tablet
        eq("OA17 reloaded: said", W.env.messages[#W.env.messages].text, "The mod was reloaded, so nothing was moved.")
        eq("OA17 reloaded: nothing runs", QuartermasterOutpost.move.running(), false)

        -- Escape with the box open (GameMain's Escape, env.press_escape): closed as No, no pause menu.
        sv.transfer.OnClicked()
        local box = W.env.message_boxes[#W.env.message_boxes]
        W.env.press_escape()
        eq("OA17 Escape: the box closed", box.Closed, true)
        eq("OA17 Escape: no pause menu", GUI.PauseMenuOpen, false)
        eq("OA17 Escape: nothing runs", QuartermasterOutpost.move.running(), false)

        -- Locate off (Quartermaster's LocateButton): no Locate buttons on the lines.
        W = ox_station()
        ox_add(W, W.P.oxygentank, W.outpost, { into = W.out_cab, })
        W.env.settings.LocateButton.Value = false
        local _
        _, sv = ox_open(W)
        check("OA17 Locate off: the line shown", ox_line(sv, "take", "oxygentank|0") ~= nil)
        eq("OA17 Locate off: no button", qm_find(sv.list.Content, "qm_locate"), nil)
    end)

    run_test("OA18 reading: none before READ_INTERVAL; a failed read is tried again READ_INTERVAL later (also with no "
        .. "list yet) and said once per run of failures; a transfer that ends in the wait reads at once", function()
        local function counting(W)
            local m = Quartermaster.tablet.manifest
            local real_new = m.new_pass
            local n = { reads = 0, }
            m.new_pass = function(try, words, opts)
                if opts ~= nil and opts.sub == W.outpost then n.reads = n.reads + 1 end
                return real_new(try, words, opts)
            end
            return n
        end
        local function said(W)
            local k = 0
            for _, m in ipairs(W.env.messages) do
                if m.text == "Could not read the items. See the console (F3)." then k = k + 1 end
            end
            return k
        end
        local function wait(W, seconds)
            W.env.advance(W.env.now + seconds)
            qm_frame(W.env)
        end
        -- No list yet: the first read fails, and is not tried again every frame.
        local W = ox_station()
        ox_add(W, W.P.oxygentank, W.outpost, { into = W.out_cab, })
        local n = counting(W)
        ox_settle(W) -- the terminals found first: the walk reads the sub too
        W.env.fail_sub_scan = true
        ox_open(W)
        local first = n.reads
        check("OA18 no list: read", first >= 1, tostring(first))
        for _ = 1, 5 do qm_frame(W.env) end
        eq("OA18 no list: not again at once", n.reads, first)
        wait(W, QuartermasterOutpost.transfer_tab.READ_INTERVAL)
        eq("OA18 no list: again after READ_INTERVAL", n.reads, first + 1)
        ox_settle(W)
        eq("OA18 no list: said once", said(W), 1)

        -- With a list: none before READ_INTERVAL, one at it.
        W = ox_station()
        for _ = 1, 3 do ox_add(W, W.P.oxygentank, W.outpost, { into = W.out_cab, }) end
        n = counting(W)
        local view, sv = ox_open(W)
        local at = n.reads
        local interval = QuartermasterOutpost.transfer_tab.READ_INTERVAL
        eq("OA18 READ_INTERVAL", interval, 10)
        for _ = 1, 5 do wait(W, (interval - 0.5) / 5) end
        eq("OA18 none before READ_INTERVAL", n.reads, at)
        wait(W, 0.6)
        eq("OA18 one at READ_INTERVAL", n.reads, at + 1)
        ox_settle(W)
        -- Failing: tried again READ_INTERVAL later, said once; a good read lets the next failure be said again.
        W.env.fail_sub_scan = true
        wait(W, interval + 0.1)
        ox_settle(W)
        at = n.reads
        for _ = 1, 5 do qm_frame(W.env) end
        wait(W, interval - 0.5)
        eq("OA18 failing: not again within READ_INTERVAL", n.reads, at)
        wait(W, 0.6)
        ox_settle(W)
        eq("OA18 failing: again after it", n.reads, at + 1)
        eq("OA18 failing: said once", said(W), 1)
        W.env.fail_sub_scan = false
        wait(W, interval + 0.1)
        ox_settle(W)
        W.env.fail_sub_scan = true
        wait(W, interval + 0.1)
        ox_settle(W)
        eq("OA18 a failure after a good read: said again", said(W), 2)
        -- A transfer that ends within the wait after a failure: the read after it starts at once.
        W.env.fail_sub_scan = false
        qm_find(view.root, "qm_xfer_more"):OnClicked()
        sv.transfer.OnClicked()
        W.env.message_boxes[#W.env.message_boxes].Buttons[1].OnClicked()
        at = n.reads
        for _ = 1, 5 do qm_frame(W.env) end
        eq("OA18 after the transfer: read at once", n.reads, at + 1)
        ox_settle(W)
        eq("OA18 after the transfer: the list shows it", QuartermasterOutpost.transfer_tab.get_state().result
            .by_key.take["oxygentank|0"].count, 2)
    end)

    run_test("OA19 the walk: an item that throws is logged once and skipped, a GetItems that throws keeps the last "
        .. "findings; moving: IsContainerPreferred that throws, the mark's Identifier not built, and a crate's contents "
        .. "losing the sell mark at every level", function()
        local W = ox_world()
        local tab, site = QuartermasterOutpost.transfer_tab, QuartermasterOutpost.site
        local bad = setmetatable({}, { __index = function() error("simulated item failure", 0) end, })
        table.insert(W.outpost_items, 1, bad)
        ox_terminal(W, W.outpost)
        ox_terminal(W, W.main)
        -- Five steps past SCAN_INTERVAL: a walk starts whatever was found.
        local function settle_scan()
            for _ = 1, 5 do
                W.env.advance(W.env.now + site.SCAN_INTERVAL / 5 + 0.1)
                tab.state(W.env.now)
                site.place.state(W.env.now)
            end
        end
        settle_scan()
        eq("OA19 an item that throws: the terminals found past it", site.place.state(W.env.now) .. "/"
            .. tab.state(W.env.now), "ok/ok")
        eq("OA19 an item that throws: logged once", #logs_with(W.env, "simulated item failure"), 1)
        W.outpost.GetItems = function() error("simulated walk failure", 0) end
        settle_scan()
        eq("OA19 GetItems throws: the last findings kept", site.place.state(W.env.now), "ok")
        eq("OA19 GetItems throws: logged once", #logs_with(W.env, "simulated walk failure"), 1)

        -- IsContainerPreferred that throws: logged once, the item still moves.
        W = ox_station()
        local pills = {}
        local pill = ox_type(W, "antibiotics", "Antibiotics", QM_CAT.Medical)
        for i = 1, 2 do
            pills[i] = ox_add(W, pill, W.outpost, { into = W.out_cab, })
            pills[i].IsContainerPreferred = function() error("simulated preference failure", 0) end
        end
        local done = ox_move(W, { ox_item_plan(pills[1], "outpost"), ox_item_plan(pills[2], "outpost"), })
        eq("OA19 preference throws: both taken", done.taken, 2)
        eq("OA19 preference throws: logged once", #logs_with(W.env, "simulated preference failure"), 1)

        -- The mark's Identifier cannot be built: logged once, each item still moved and counted.
        W = ox_station()
        Quartermaster.sell_tab.sell.identifier = function() error("simulated Identifier failure", 0) end
        QuartermasterOutpost.move.install(Quartermaster, QuartermasterOutpost)
        local tanks = {}
        for i = 1, 2 do tanks[i] = ox_add(W, W.P.oxygentank, W.outpost, { into = W.out_cab, }) end
        done = ox_move(W, { ox_item_plan(tanks[1], "outpost"), ox_item_plan(tanks[2], "outpost"), })
        eq("OA19 no Identifier: both taken", done.taken .. "/" .. tostring(tanks[2].Submarine == W.main), "2/true")
        eq("OA19 no Identifier: logged once", #logs_with(W.env, "simulated Identifier failure"), 1)

        -- A crate taken to sell: the crate marked, everything in it (a crate inside it too) unmarked, where it was.
        W = ox_station()
        local crate = ox_cab(W, W.outpost, { name = "metalcrate", tags = "crate", slots = 4, })
        local inner = ox_cab(W, W.outpost, { name = "innercrate", tags = "crate", slots = 2, into = crate, })
        local a = ox_add(W, W.P.oxygentank, W.outpost, { into = crate, })
        local b = ox_add(W, W.P.oxygentank, W.outpost, { into = inner, })
        for _, it in ipairs({ inner, a, b, }) do it.AddTag("qm_for_sale") end
        done = ox_move(W, { ox_item_plan(crate, "outpost", true), })
        eq("OA19 the crate taken", done.taken .. "/" .. tostring(crate.Submarine == W.main), "1/true")
        eq("OA19 the crate marked", marked(crate), true)
        eq("OA19 its contents unmarked", tostring(marked(inner)) .. "/" .. tostring(marked(a)) .. "/" .. tostring(marked(b)),
            "false/false/false")
        check("OA19 its contents where they were, aboard", a.Container == crate and b.Container == inner
            and a.Submarine == W.main and b.Submarine == W.main)
    end)

    run_test("OA20 the walk's workstations and reactors reach Suggest: plants for the doctor's station and fuel for the "
        .. "reactor are sent; without them, none", function()
        local function station(with)
            local W = ox_station()
            if with then
                -- The doctor's workstation (by identifier) and a reactor (by its tag), fixtures at the outpost.
                local doc = ox_type(W, QuartermasterOutpost.needs.DOCTOR, "Medical Fabricator", QM_CAT.Machine,
                    { tags = "fabricator", })
                local reactor = ox_type(W, "outpostreactor", "Reactor", QM_CAT.Machine, { tags = "reactor", })
                ox_add(W, doc, W.outpost, { hull = W.store, })
                ox_add(W, reactor, W.outpost, { hull = W.store, })
            end
            local plant = ox_type(W, "fiberplant", "Fiber Plant", QM_CAT.Material, { stack = 8, })
            local rod = ox_type(W, "fuelrod", "Fuel Rod", QM_CAT.Material, { tags = "smallitem,reactorfuel", })
            for _ = 1, 10 do ox_add(W, rod, W.main, { hull = W.hold, }) end
            for _ = 1, 20 do ox_add(W, plant, W.main, { hull = W.hold, }) end
            local view = ox_open(W)
            qm_find(view.root, "qm_xfer_suggest").OnClicked()
            qm_frame(W.env)
            local cart = QuartermasterOutpost.transfer_tab.get_state().cart.send
            return tostring(cart["fiberplant|0"]) .. "/" .. tostring(cart["fuelrod|0"])
        end
        eq("OA20 with the station and a reactor: 10 plants, 4 rods sent", station(true), "10/4")
        eq("OA20 without: none", station(false), "nil/nil")
    end)

    run_test("OA21 the add-on's package: the terminal's XML (recipe, skill, deconstruct, no Price), its texts the code's "
        .. "fallbacks, the filelist's dependency and files, the autorun ModConfig runs", function()
        local function read(path, strip)
            local f = assert(io.open(addon_dir .. "/" .. path, "rb"))
            local text = f:read("*a")
            f:close()
            if strip then text = text:gsub("<!%-%-.-%-%->", "") end
            return text
        end
        local xml = read("Items/quartermasterterminal.xml", true)
        eq("OA21 the identifier", xml:match('<Item%s[^>]-identifier="([^"]+)"'), "quartermasterterminal")
        local fab_attrs, fab_body = xml:match("<Fabricate%s+([^>]-)>(.-)</Fabricate>")
        eq("OA21 made at the fabricator", fab_attrs and fab_attrs:match('suitablefabricators="([^"]+)"'), "fabricator")
        local items, skills = {}, {}
        for kind, id, rest in (fab_body or ""):gmatch('<RequiredItem%s+(%l+)="([^"]+)"([^>]-)/>') do
            items[#items + 1] = kind .. ":" .. id .. "x" .. (rest:match('amount="(%d+)"') or "1")
        end
        for id, level in (fab_body or ""):gmatch('<RequiredSkill%s+identifier="([^"]+)"%s+level="([^"]+)"') do
            skills[#skills + 1] = id .. "=" .. level
        end
        -- Wire by its tag, so any color works (the game's own recipes ask for it the same way).
        eq("OA21 the recipe", table.concat(items, ","),
            "identifier:terminalx1,identifier:fpgacircuitx1,tag:electricalwirex2")
        eq("OA21 the skill", table.concat(skills, ","), "electrical=30")
        eq("OA21 deconstructs into a terminal", xml:match("<Deconstruct[^>]*>%s*<Item%s+identifier=\"([^\"]+)\""),
            "terminal")
        eq("OA21 no Price, so no store sells it", xml:find("<Price", 1, true), nil)
        check("OA21 attachable, attached by default", xml:find('attachable="true"', 1, true) ~= nil
            and xml:find('attachedbydefault="true"', 1, true) ~= nil)
        -- Every qmoutpost text the code reads, with the same English as its fallback, and nothing else.
        local english = read("Texts/English.xml", true)
        local code = read("Lua/transfer_tab.lua") .. read("Lua/site.lua")
        local n = 0
        for tag, fallback in code:gmatch('text%(%s*"(qmoutpost%.[%w]+)"%s*,%s*"([^"]*)"%s*%)') do
            n = n + 1
            local plain = tag:gsub("%.", "%%.")
            local xml_text = english:match("<" .. plain .. ">([^<]*)</" .. plain .. ">")
            if xml_text ~= nil then
                xml_text = xml_text:gsub("&lt;", "<"):gsub("&gt;", ">"):gsub("&amp;", "&")
            end
            eq("OA21 text " .. tag, xml_text, fallback)
        end
        local in_file = 0
        for _ in english:gmatch("<qmoutpost%.[%w]+>") do in_file = in_file + 1 end
        check("OA21 the texts read", n > 40, tostring(n))
        eq("OA21 no text the code does not read", in_file, n)
        eq("OA21 the terminal's name", english:match("<entityname%.quartermasterterminal>([^<]*)<"), "Quartermaster Terminal")
        -- The filelist: the DLC dependency, the item and text files; ModConfig runs the autorun.
        local filelist = read("filelist.xml", true)
        eq("OA21 depends on Home & Harbor", filelist:match('<Dependency%s+identifier="([^"]+)"'), "homeandharbor")
        check("OA21 lists the terminal and the texts", filelist:find('<Item file="%ModDir%/Items/quartermasterterminal.xml"',
            1, true) ~= nil and filelist:find('<Text file="%ModDir%/Texts/English.xml"', 1, true) ~= nil)
        local modconfig = read("ModConfig.xml", true)
        check("OA21 the autorun", modconfig:find('<Lua File="%ModDir%/Lua/Autorun/init.lua" IsAutorun="true"', 1, true) ~= nil)
    end)

    -- Suggest clicked on the shown tab, then Transfer: returns the yes/no box.
    local function ox_suggest_box(W, view, sv)
        qm_find(view.root, "qm_xfer_suggest").OnClicked()
        qm_frame(W.env)
        sv.transfer.OnClicked()
        return W.env.message_boxes[#W.env.message_boxes]
    end

    local function ox_yes(W, box)
        box.Buttons[1].OnClicked()
        for _ = 1, 5 do qm_frame(W.env) end
    end

    local function last_message(W)
        local m = W.env.messages[#W.env.messages]
        return m ~= nil and m.text or nil
    end

    run_test("OA22 only containers the player could open: an NPC-only cabinet is never a source or a destination; a card "
        .. "cabinet, and a crate inside one, only with the card (asked once per container per transfer; not asked with no "
        .. "controlled character)", function()
        local W = ox_station()
        local npc = ox_cab(W, W.outpost, { name = "npccab", npc_only = true, })
        local card = ox_cab(W, W.outpost, { name = "cardcab", card = "idcard", })
        local crate = ox_cab(W, W.outpost, { name = "crate", tags = "crate", into = card, })
        local t_npc = ox_add(W, W.P.oxygentank, W.outpost, { into = npc, })
        local t_card = ox_add(W, W.P.oxygentank, W.outpost, { into = card, })
        local t_nested = ox_add(W, W.P.oxygentank, W.outpost, { into = crate, })
        local function plan()
            return { ox_item_plan(t_npc, "outpost"), ox_item_plan(t_card, "outpost"), ox_item_plan(t_nested, "outpost"), }
        end
        local done = ox_move(W, plan())
        eq("OA22 sources, no card: none moves", done.taken .. "/" .. (done.gone or 0), "0/3")
        check("OA22 sources, no card: all where they were", t_npc.Container == npc and t_card.Container == card
            and t_nested.Container == crate)
        W.captain._cards.idcard = true
        W.required_asks = 0
        done = ox_move(W, plan())
        eq("OA22 sources with the card: the card cabinet's and the crate's taken, the NPC-only one's not",
            done.taken .. "/" .. (done.gone or 0), "2/1")
        eq("OA22 the NPC-only cabinet's tank stays", t_npc.Container, npc)
        eq("OA22 asked once per container: the card cabinet, the crate, the sub's cabinet", W.required_asks, 3)
        -- No controlled character: the requirement is not asked.
        W = ox_station()
        card = ox_cab(W, W.outpost, { name = "cardcab", card = "idcard", })
        t_card = ox_add(W, W.P.oxygentank, W.outpost, { into = card, })
        Character.Controlled = nil
        W.required_asks = 0
        done = ox_move(W, { ox_item_plan(t_card, "outpost"), })
        Character.Controlled = W.captain
        eq("OA22 no controlled character: taken, nothing asked", done.taken .. "/" .. W.required_asks, "1/0")

        -- Destinations: aboard only an NPC-only cabinet and a card cabinet.
        W = ox_station()
        remove_from(W.sub_items, W.sub_cab)
        local npc_s = ox_cab(W, W.main, { name = "npcsub", npc_only = true, hull = W.hold, })
        local card_s = ox_cab(W, W.main, { name = "cardsub", card = "idcard", hull = W.hold, })
        local tank = ox_add(W, W.P.oxygentank, W.outpost, { into = W.out_cab, })
        done = ox_move(W, { ox_item_plan(tank, "outpost"), })
        eq("OA22 destinations, no card: no room", done.taken .. "/" .. done.no_room, "0/1")
        eq("OA22 destinations, no card: still at the outpost", tank.Container, W.out_cab)
        W.captain._cards.idcard = true
        done = ox_move(W, { ox_item_plan(tank, "outpost"), })
        eq("OA22 destinations with the card: into the card cabinet", done.taken .. "/" .. tostring(tank.Container == card_s),
            "1/true")
        check("OA22 the NPC-only cabinet took nothing", npc_s.OwnInventory.GetItemAt(0) == nil)
    end)

    run_test("OA23 sides by the subs' own test: a shuttle docked to the sub gives and takes; once undocked after the read, "
        .. "neither", function()
        local function world()
            local W = ox_station()
            local shuttle = { _clr_type = "Barotrauma.Submarine", ID = 902, TeamID = "Team1", Info = { Type = "Player", }, }
            local link = { W.main, shuttle, }
            W.links[#W.links + 1] = link
            return W, shuttle, link
        end
        -- As a source.
        local W, shuttle, link = world()
        local cab = ox_cab(W, shuttle, { name = "shuttlecab", hull = W.hold, })
        local first = ox_add(W, W.P.oxygentank, shuttle, { into = cab, })
        local second = ox_add(W, W.P.oxygentank, shuttle, { into = cab, })
        local done = ox_move(W, { ox_item_plan(first, "sub"), })
        eq("OA23 docked: the shuttle's tank sent", done.sent .. "/" .. tostring(first.Submarine == W.outpost), "1/true")
        link.off = true
        done = ox_move(W, { ox_item_plan(second, "sub"), })
        eq("OA23 undocked: changed or gone, not sent", done.sent .. "/" .. (done.gone or 0), "0/1")
        eq("OA23 undocked: still on the shuttle", second.Container, cab)

        -- As a destination: the shuttle's cabinet the sub side's only one.
        W, shuttle, link = world()
        remove_from(W.sub_items, W.sub_cab)
        cab = ox_cab(W, shuttle, { name = "shuttlecab", hull = W.hold, })
        first = ox_add(W, W.P.oxygentank, W.outpost, { into = W.out_cab, })
        second = ox_add(W, W.P.oxygentank, W.outpost, { into = W.out_cab, })
        done = ox_move(W, { ox_item_plan(first, "outpost"), })
        eq("OA23 docked: taken into the shuttle", done.taken .. "/" .. tostring(first.Container == cab), "1/true")
        link.off = true
        done = ox_move(W, { ox_item_plan(second, "outpost"), })
        eq("OA23 undocked: no room", done.taken .. "/" .. done.no_room, "0/1")
        eq("OA23 undocked: still at the outpost", second.Container, W.out_cab)
    end)

    run_test("OA24 Suggest picks clean full copies only: a loaded gun is listed after them and never suggested (either "
        .. "way), and moves with its rounds when picked by hand; a suggested line is cut to its clean full copies; a "
        .. "copy worn or loaded after the box opened is changed or gone", function()
        local function guns(W)
            ox_type(W, "revolver", "Revolver", QM_CAT.Weapon, { tags = "smallitem,weapon,gun", })
            ox_type(W, "round", "Revolver Round", QM_CAT.Weapon, { tags = "smallitem,handheldammo", stack = 6, })
        end
        local function load(W, gun, sub)
            ox_inventory(W, gun, 1)
            return ox_add(W, W.P.round, sub, { into = gun, })
        end
        -- Take: ten revolvers at the outpost (target 9), the first loaded: the one surplus is a clean one.
        local W = ox_station()
        guns(W)
        local revs = {}
        for i = 1, 10 do revs[i] = ox_add(W, W.P.revolver, W.outpost, { into = W.out_cab, }) end
        local round = load(W, revs[1], W.outpost)
        local view, sv = ox_open(W)
        local line = ox_tab().get_state().result.by_key.take["revolver|0"]
        eq("OA24 take: ten listed, nine clean and full", line.count .. "/" .. #line.full, "10/9")
        eq("OA24 take: the loaded one with the rest", line.partial[1], revs[1])
        eq("OA24 take: counted as nine full", ox_tab().get_state().result.types.revolver.outpost.full[0], 9)
        local box = ox_suggest_box(W, view, sv)
        eq("OA24 take: one suggested", ox_tab().get_state().cart.take["revolver|0"], 1)
        ox_yes(W, box)
        eq("OA24 take: the loaded one stays", revs[1].Submarine, W.outpost)
        local aboard = 0
        for i = 2, 10 do
            if revs[i].Submarine == W.main then aboard = aboard + 1 end
        end
        eq("OA24 take: one clean one aboard", aboard, 1)
        -- By hand: every revolver, the loaded one with its round.
        W.env.advance(W.env.now + ox_tab().READ_INTERVAL)
        ox_settle(W)
        local entry = sv.entries["take\1revolver|0"]
        entry.picker.all.OnClicked(entry.picker.all)
        sv.transfer.OnClicked()
        ox_yes(W, W.env.message_boxes[#W.env.message_boxes])
        eq("OA24 by hand: the loaded one aboard with its round", tostring(revs[1].Submarine == W.main) .. "/"
            .. tostring(round.Container == revs[1]) .. "/" .. tostring(round.Submarine == W.main), "true/true/true")

        -- Send: ten revolvers aboard, the first loaded; the crew of 2 keeps 4, so 6 go, all clean.
        W = ox_station()
        guns(W)
        revs = {}
        for i = 1, 10 do revs[i] = ox_add(W, W.P.revolver, W.main, { into = W.sub_cab, }) end
        load(W, revs[1], W.main)
        view, sv = ox_open(W)
        qm_find(view.root, "qm_xfer_side:send").OnClicked()
        qm_frame(W.env)
        box = ox_suggest_box(W, view, sv)
        eq("OA24 send: six suggested", ox_tab().get_state().cart.send["revolver|0"], 6)
        ox_yes(W, box)
        eq("OA24 send: the loaded one stays aboard", revs[1].Submarine, W.main)
        local sent = 0
        for i = 2, 10 do
            if revs[i].Submarine == W.outpost then sent = sent + 1 end
        end
        eq("OA24 send: six clean ones sent", sent, 6)

        -- A suggested line cut to its clean full copies: the only full tank of nine replaced by a worn one.
        W = ox_station()
        local full = nil
        for i = 1, 9 do
            local t = ox_add(W, W.P.oxygentank, W.outpost, { into = W.out_cab, cond = i == 9 and 100 or 50, })
            if i == 9 then full = t end
        end
        view, sv = ox_open(W)
        qm_find(view.root, "qm_xfer_suggest").OnClicked()
        qm_frame(W.env)
        eq("OA24 the full one suggested", ox_tab().get_state().cart.take["oxygentank|0"], 1)
        -- The plan, too, takes only clean full copies for a suggested line (the cart set past them directly).
        ox_tab().get_state().cart.take["oxygentank|0"] = 3
        sv.transfer.OnClicked()
        ox_yes(W, W.env.message_boxes[#W.env.message_boxes])
        eq("OA24 only the full one taken", tostring(full.Submarine == W.main) .. "/" .. last_message(W),
            "true/Taken: 1, sent: 0, no room: 0.")
        W = ox_station()
        for i = 1, 9 do
            local t = ox_add(W, W.P.oxygentank, W.outpost, { into = W.out_cab, cond = i == 9 and 100 or 50, })
            if i == 9 then full = t end
        end
        view = ox_open(W)
        qm_find(view.root, "qm_xfer_suggest").OnClicked()
        qm_frame(W.env)
        W.out_cab.OwnInventory._remove(full)
        remove_from(W.outpost_items, full)
        full.Removed = true
        ox_add(W, W.P.oxygentank, W.outpost, { into = W.out_cab, cond = 50, })
        W.env.advance(W.env.now + ox_tab().READ_INTERVAL)
        ox_settle(W)
        eq("OA24 cut to no clean full copy: the line left out of the cart", ox_tab().get_state().cart.take["oxygentank|0"], nil)

        -- Suggest's fill itself never puts more of a line in the cart than its clean full copies, whatever needs.lua
        -- asks: two full and three worn tanks on each side, five asked of each.
        W = ox_station()
        for i = 1, 5 do
            ox_add(W, W.P.oxygentank, W.outpost, { into = W.out_cab, cond = i <= 2 and 100 or 50, })
            ox_add(W, W.P.oxygentank, W.main, { into = W.sub_cab, cond = i <= 2 and 100 or 50, })
        end
        view = ox_open(W)
        local rules = QuartermasterOutpost.needs
        local real_suggest = rules.suggest
        rules.suggest = function()
            return { take = { oxygentank = { [0] = { for_you = 1, to_sell = 5, }, }, },
                send = { oxygentank = { [0] = { n = 5, reason = "food", }, }, }, rows = {}, }
        end
        qm_find(view.root, "qm_xfer_suggest").OnClicked()
        rules.suggest = real_suggest
        eq("OA24 Suggest's fill cut to the clean full copies", ox_tab().get_state().cart.take["oxygentank|0"] .. "/"
            .. ox_tab().get_state().cart.send["oxygentank|0"], "2/2")
        local split = ox_tab().get_state().split.take["oxygentank|0"]
        eq("OA24 Suggest's fill: the shares within it", split.for_you .. "/" .. split.to_sell, "0/2")

        -- Checked again before the put: a suggested tank worn, a suggested revolver loaded, after the box opened.
        W = ox_station()
        for _ = 1, 9 do ox_add(W, W.P.oxygentank, W.outpost, { into = W.out_cab, }) end
        view, sv = ox_open(W)
        box = ox_suggest_box(W, view, sv)
        local planned = ox_tab().get_state().result.by_key.take["oxygentank|0"].full[1]
        planned.ConditionPercentage, planned.Condition = 50, 50
        ox_yes(W, box)
        eq("OA24 worn after the box opened: changed or gone", tostring(planned.Submarine == W.outpost) .. "/"
            .. last_message(W), "true/Taken: 0, sent: 0, no room: 0. Changed or gone: 1.")
        W = ox_station()
        guns(W)
        for _ = 1, 10 do ox_add(W, W.P.revolver, W.outpost, { into = W.out_cab, }) end
        view, sv = ox_open(W)
        box = ox_suggest_box(W, view, sv)
        planned = ox_tab().get_state().result.by_key.take["revolver|0"].full[1]
        load(W, planned, W.outpost)
        ox_yes(W, box)
        eq("OA24 loaded after the box opened: changed or gone", tostring(planned.Submarine == W.outpost) .. "/"
            .. last_message(W), "true/Taken: 0, sent: 0, no room: 0. Changed or gone: 1.")
        -- The Send side's suggested copies are checked again too.
        W = ox_station()
        guns(W)
        for _ = 1, 10 do ox_add(W, W.P.revolver, W.main, { into = W.sub_cab, }) end
        view, sv = ox_open(W)
        box = ox_suggest_box(W, view, sv)
        planned = ox_tab().get_state().result.by_key.send["revolver|0"].full[1]
        load(W, planned, W.main)
        ox_yes(W, box)
        eq("OA24 send, loaded after the box opened: changed or gone", tostring(planned.Submarine == W.main) .. "/"
            .. last_message(W), "true/Taken: 0, sent: 5, no room: 0. Changed or gone: 1.")

        -- A magazine's own round is in an inventory that never shows (weapons.xml: smgmagazine, drawinventory="false"):
        -- it is a clean copy, so the outpost's surplus above its 60 is suggested and moves.
        W = ox_station()
        ox_type(W, "smgmagazine", "SMG Magazine", QM_CAT.Weapon, { tags = "smallitem,smgammo,handheldammo", stack = 12, })
        ox_type(W, "smground", "SMG Round", QM_CAT.Weapon, { tags = "smground", })
        for _ = 1, 70 do
            local mag = ox_add(W, W.P.smgmagazine, W.outpost, { hull = W.store, })
            ox_inventory(W, mag, 1, { draw = false, })
            ox_add(W, W.P.smground, W.outpost, { into = mag, })
        end
        view, sv = ox_open(W)
        local mags = ox_tab().get_state().result.by_key.take["smgmagazine|0"]
        eq("OA24 magazines: clean with their hidden round", #mags.full .. "/" .. #mags.partial, "70/0")
        box = ox_suggest_box(W, view, sv)
        eq("OA24 magazines: the surplus suggested", ox_tab().get_state().cart.take["smgmagazine|0"], 10)
        ox_yes(W, box)
        eq("OA24 magazines: taken", last_message(W), "Taken: 10, sent: 0, no room: 0.")

        -- A copy whose contents cannot be read is skipped and not counted on its line.
        W = ox_station()
        guns(W)
        for i = 1, 3 do
            local gun = ox_add(W, W.P.revolver, W.outpost, { into = W.out_cab, })
            if i == 2 then
                ox_inventory(W, gun, 1)
                local meta = getmetatable(gun)
                local real_index = meta.__index
                meta.__index = function(g, key)
                    if key == "ContainedItems" then error("simulated contents failure", 0) end
                    if type(real_index) == "function" then return real_index(g, key) end
                    return real_index ~= nil and real_index[key] or nil
                end
            end
        end
        ox_open(W)
        line = ox_tab().get_state().result.by_key.take["revolver|0"]
        eq("OA24 contents not read: the line counts the other two", line.count .. "/" .. #line.full .. "/"
            .. ox_tab().get_state().result.skipped, "2/2/1")
    end)

    run_test("OA25 an item attached since the read (Quartermaster no longer lists it) stays and is changed or gone",
        function()
        local W = ox_station()
        local term = ox_terminal(W, W.outpost, { detached = true, })
        local _, sv = ox_open(W)
        local tab = QuartermasterOutpost.transfer_tab
        local key = nil
        for k, line in pairs(tab.get_state().result.by_key.take) do
            if line.pid == "quartermasterterminal" then key = k end
        end
        check("OA25 the detached terminal listed", key ~= nil)
        local entry = sv.entries["take\1" .. tostring(key)]
        entry.picker.all.OnClicked(entry.picker.all)
        sv.transfer.OnClicked()
        local box = W.env.message_boxes[#W.env.message_boxes]
        term._components[1].Attached = true
        ox_yes(W, box)
        eq("OA25 attached after the read: stays, changed or gone", tostring(term.Submarine == W.outpost) .. "/"
            .. last_message(W), "true/Taken: 0, sent: 0, no room: 0. Changed or gone: 1.")
    end)

    run_test("OA26 a moved item's contents lose the sell mark in every inventory (a circuit box's two), each on its own: "
        .. "one whose RemoveTag raises is logged once and the rest are still unmarked", function()
        local W = ox_station()
        local box = ox_cab(W, W.outpost, { name = "circuitbox", tags = "crate", slots = 1, })
        local a = ox_add(W, W.P.oxygentank, W.outpost, { into = box, })
        -- The second inventory (Item.OwnInventories[1]): another container's, its items held by the box.
        local other = ox_cab(W, W.outpost, { name = "second", slots = 2, })
        local b = ox_add(W, W.P.oxygentank, W.outpost, { into = other, })
        local c = ox_add(W, W.P.oxygentank, W.outpost, { into = other, })
        remove_from(W.outpost_items, other)
        rawset(box, "_inventories", { box.OwnInventory, other.OwnInventory, })
        b.Container, c.Container = box, box
        for _, it in ipairs({ a, b, c, }) do it.AddTag("qm_for_sale") end
        b.RemoveTag = function() error("simulated RemoveTag failure", 0) end
        local done = ox_move(W, { ox_item_plan(box, "outpost", true), })
        eq("OA26 the box taken and marked", done.taken .. "/" .. tostring(marked(box)), "1/true")
        eq("OA26 the first inventory's and the second's unmarked, the one that raised kept",
            tostring(marked(a)) .. "/" .. tostring(marked(b)) .. "/" .. tostring(marked(c)), "false/true/false")
        eq("OA26 logged once", #logs_with(W.env, "simulated RemoveTag failure"), 1)
    end)

    run_test("OA27 an error while the lines are worked out does not close the tab: a record that raises is logged once, "
        .. "left out and noted; the read's end raising is a failed read (the last list kept, said once per run, tried "
        .. "again after READ_INTERVAL)", function()
        local W = ox_station()
        ox_add(W, W.P.oxygentank, W.outpost, { into = W.out_cab, })
        ox_type(W, "oddity", "Oddity", QM_CAT.Equipment)
        local odd = ox_add(W, W.P.oddity, W.outpost, { into = W.out_cab, })
        rawset(odd, "Tags", nil)
        local mt = getmetatable(odd)
        local base_index = mt.__index
        mt.__index = function(t, key)
            if key == "Tags" then error("simulated Tags failure", 0) end
            return base_index(t, key)
        end
        local _, sv = ox_open(W)
        local tab = QuartermasterOutpost.transfer_tab
        local st = tab.get_state()
        eq("OA27 the tab still works", Quartermaster.tablet.is_tab_broken("outpost_transfer"), false)
        eq("OA27 the record logged once", #logs_with(W.env, "Outpost.record: simulated Tags failure"), 1)
        check("OA27 left out and counted", st.result ~= nil and st.result.by_key.take["oddity|0"] == nil
            and st.result.skipped == 1)
        eq("OA27 the note above the list", sv.shown[1], "\3qm_partial")
        check("OA27 the rest listed", ox_line(sv, "take", "oxygentank|0") ~= nil)

        local function said()
            local k = 0
            for _, m in ipairs(W.env.messages) do
                if m.text == "Could not read the items. See the console (F3)." then k = k + 1 end
            end
            return k
        end
        local site = QuartermasterOutpost.site
        local population = site.population
        local last = tab.get_state().result
        site.population = function() error("simulated finish failure", 0) end
        W.env.advance(W.env.now + tab.READ_INTERVAL)
        ox_settle(W)
        eq("OA27 the read's end raises: the tab still works", Quartermaster.tablet.is_tab_broken("outpost_transfer"), false)
        eq("OA27 the last list kept", tab.get_state().result, last)
        eq("OA27 said once", said(), 1)
        eq("OA27 logged once", #logs_with(W.env, "Outpost.read: simulated finish failure"), 1)
        for _ = 1, 3 do qm_frame(W.env) end
        eq("OA27 not tried again at once", tab.get_state().reading, false)
        W.env.advance(W.env.now + tab.READ_INTERVAL)
        ox_settle(W)
        eq("OA27 tried again after READ_INTERVAL, not said again", said(), 1)
        site.population = population
        W.env.advance(W.env.now + tab.READ_INTERVAL)
        ox_settle(W)
        check("OA27 a good read replaces the list", tab.get_state().result ~= last)
        site.population = function() error("simulated finish failure", 0) end
        W.env.advance(W.env.now + tab.READ_INTERVAL)
        ox_settle(W)
        site.population = population
        eq("OA27 a new run of failures said again", said(), 2)
    end)

    run_test("OA28 while an item finds no room, a frame stops after the destination that took it past the budget and goes "
        .. "on at the next one: forty full cabinets, then one with room", function()
        local W = ox_station()
        remove_from(W.sub_items, W.sub_cab)
        local junk = ox_type(W, "junk", "Junk", QM_CAT.Material)
        -- Each slot read costs D seconds on the transfer's clock.
        local D = 0.0001
        W.t = 0
        local cabs = {}
        for i = 1, 41 do
            local c = ox_cab(W, W.main, { name = "cab" .. i, slots = 20, hull = W.hold, })
            if i <= 40 then
                for _ = 1, 20 do ox_add(W, junk, W.main, { into = c, }) end
            end
            local get = c.OwnInventory.GetItemAt
            c.OwnInventory.GetItemAt = function(slot)
                W.t = W.t + D
                return get(slot)
            end
            cabs[i] = c
        end
        local tank = ox_add(W, W.P.oxygentank, W.outpost, { into = W.out_cab, })
        local move = QuartermasterOutpost.move
        move.clock = function() return W.t end
        move.begin({ outpost = W.outpost, items = { ox_item_plan(tank, "outpost"), }, holds = { outpost = {}, sub = {}, }, })
        local worst, frames, done = 0, 0, nil
        while done == nil and frames < 200 do
            local t0 = W.t
            done = move.tick(function() return true end)
            frames = frames + 1
            if W.t - t0 > worst then worst = W.t - t0 end
        end
        move.clock = os.clock
        check("OA28 ended", done ~= nil)
        eq("OA28 the tank in the cabinet with room", tostring(tank.Container == cabs[41]) .. "/" .. (done and done.taken or 0),
            "true/1")
        check("OA28 no frame over the budget by more than one destination's slots", worst <= move.BUDGET + 20 * D + 1e-9,
            tostring(worst))
        check("OA28 spread over frames", frames >= 10, tostring(frames))
    end)

    run_test("OA29 the list on a slow clock: a line built has its texts at once, one line a frame; a read's new texts "
        .. "reach the lines a few a frame; a clicked line shows its quantity the next frame, ahead of the rest; a click "
        .. "every frame leaves no line unwritten", function()
        local W = ox_station()
        local cab = ox_cab(W, W.outpost, { name = "bigcab", slots = 40, })
        local sub_cab = ox_cab(W, W.main, { name = "bigsubcab", slots = 40, hull = W.hold, })
        local types = {}
        for i = 1, 30 do
            types[i] = ox_type(W, "thing" .. i, string.format("Thing %02d", i), QM_CAT.Equipment)
            ox_add(W, types[i], W.outpost, { into = cab, })
        end
        local _, sv = ox_open(W)
        local tab = ox_tab()
        local function key(i) return "thing" .. i .. "|0" end
        local function entry(i) return sv.entries["take\1" .. key(i)] end
        local function count_entries()
            local n = 0
            for _ in pairs(sv.entries) do n = n + 1 end
            return n
        end
        for _ = 1, 100 do
            if sv.walk == nil and sv.pass == nil then break end
            qm_frame(W.env)
        end
        eq("OA29 listed", ox_line(sv, "take", key(30)), "1/Sub: 0/0/")
        local clock = Quartermaster.tablet.clock
        Quartermaster.tablet.clock = slow_clock()
        -- Built again (a new width): one line a frame, each with its texts in the frame it is built.
        sv.width = nil
        local frames, most, unwritten = 0, 0, 0
        repeat
            local before = frames == 0 and 0 or count_entries()
            qm_frame(W.env)
            frames = frames + 1
            local n = count_entries()
            if n - before > most then most = n - before end
            for _, e in pairs(sv.entries) do
                if e.here_text ~= "1" or e.other_text ~= "Sub: 0" or e.qty_text ~= "0" then unwritten = unwritten + 1 end
            end
        until sv.walk == nil or frames > 100
        eq("OA29 built again: one line a frame", most, 1)
        check("OA29 over frames", frames >= 30, tostring(frames))
        eq("OA29 each line written as it is built", unwritten, 0)
        eq("OA29 the walk's end: nothing left to write", sv.pass, nil)
        local right = 0
        for i = 1, 30 do
            if ox_line(sv, "take", key(i)) == "1/Sub: 0/0/" then right = right + 1 end
        end
        eq("OA29 every line listed and right", right, 30)
        -- A copy of each aboard: the read's new texts a few lines a frame.
        for i = 1, 30 do ox_add(W, types[i], W.main, { into = sub_cab, }) end
        local version = tab.get_state().version
        W.env.advance(W.env.now + tab.READ_INTERVAL + 1)
        for _ = 1, 2000 do
            qm_frame(W.env)
            if tab.get_state().version ~= version then break end
        end
        check("OA29 the read ended", tab.get_state().version ~= version and not tab.get_state().reading)
        local function sub_ones()
            local k = 0
            for i = 1, 30 do
                if entry(i).other_text == "Sub: 1" then k = k + 1 end
            end
            return k
        end
        check("OA29 the new texts: not all in one frame", sub_ones() <= 2, tostring(sub_ones()))
        -- The last line clicked: its quantity (and the rest of its texts) the next frame, before the pass gets there.
        qm_find(sv.list.Content, "qm_xfer_row:" .. key(30)).FindChild("qm_xfer_more", true):OnClicked()
        qm_frame(W.env)
        eq("OA29 the clicked line the next frame", entry(30).qty_text .. "/" .. entry(30).other_text, "1/Sub: 1")
        check("OA29 ahead of the rest", entry(29).other_text == "Sub: 0" and sub_ones() <= 5, tostring(sub_ones()))
        -- A click every frame (the first line, more and less in turn): the pass goes on round the lines all the same.
        for f = 1, 40 do
            local row = qm_find(sv.list.Content, "qm_xfer_row:" .. key(1))
            row.FindChild(f % 2 == 1 and "qm_xfer_more" or "qm_xfer_less", true):OnClicked()
            qm_frame(W.env)
            if f % 2 == 1 then eq("OA29 frame " .. f .. ": the clicked line", entry(1).qty_text, "1") end
        end
        eq("OA29 clicks every frame: every line written", sub_ones(), 30)
        for _ = 1, 40 do
            if sv.pass == nil then break end
            qm_frame(W.env)
        end
        Quartermaster.tablet.clock = clock
        right = 0
        for i = 1, 29 do
            if ox_line(sv, "take", key(i)) == "1/Sub: 1/0/" then right = right + 1 end
        end
        eq("OA29 in the end every line right", right .. "/" .. ox_line(sv, "take", key(30)), "29/1/Sub: 1/1/")
    end)

    run_test("OA30 the lines' order: by name, then quality, the same as the old comparator (name, then quality as a "
        .. "number) on names that differ in case, spaces, punctuation and digits", function()
        local W = ox_station()
        local cab = ox_cab(W, W.outpost, { name = "bigcab", slots = 100, })
        local names = { "Ab", "Ab c", "ab", "B", "a-b", "Zeta", "zeta", "Steel Bar", "Steel bar", "10 mm", "9 mm",
            "\195\137b\195\168ne", "_under", "a b", "a  b", "A", "Ab", "b", }
        local want_n = 0
        for i, name in ipairs(names) do
            local p = ox_type(W, "n" .. i, name, QM_CAT.Equipment)
            local qs = i % 2 == 1 and { 3, 0, 2, 1, } or { 2, 0, }
            for _, q in ipairs(qs) do ox_add(W, p, W.outpost, { into = cab, q = q, }) end
            want_n = want_n + #qs
        end
        ox_open(W)
        local lines = ox_tab().get_state().result.lines.take
        local function old_before(a, b)
            if a.name ~= b.name then return (a.name or "") < (b.name or "") end
            local qa, qb = a.q, b.q
            if type(qa) == "number" and type(qb) == "number" then return qa < qb end
            return tostring(qa) < tostring(qb)
        end
        local old = {}
        for i, line in ipairs(lines) do old[i] = line end
        table.sort(old, old_before)
        local function order(list)
            local out = {}
            for i, line in ipairs(list) do out[i] = tostring(line.name) .. "|" .. tostring(line.q) end
            return table.concat(out, "\n")
        end
        eq("OA30 every line", #lines, want_n)
        eq("OA30 the old comparator's order", order(lines), order(old))
    end)

    run_test("OA31 a read that shows the same: no new version, nothing written or laid out again, its fresh items kept "
        .. "(a transfer moves them); a read after a failed one is a new version", function()
        local W = ox_station()
        local old = ox_add(W, W.P.oxygentank, W.outpost, { into = W.out_cab, })
        ox_add(W, W.P.steel, W.outpost, { into = W.out_cab, })
        local _, sv = ox_open(W)
        local tab = ox_tab()
        local T = Quartermaster.tablet
        local counts, wrapped = {}, {}
        local function count(obj, name)
            local real = obj[name]
            wrapped[#wrapped + 1] = { obj, name, real, }
            obj[name] = function(...)
                counts[name] = (counts[name] or 0) + 1
                return real(...)
            end
        end
        count(T.ui, "set_text")
        count(T.ui, "set_fit")
        count(T.ui, "apply_layout")
        count(T, "update_category_buttons")
        local function written()
            return (counts.set_text or 0) .. "/" .. (counts.set_fit or 0) .. "/" .. (counts.apply_layout or 0) .. "/"
                .. (counts.update_category_buttons or 0)
        end
        -- The same lines from fresh copies: the old tank gone, a new one in its place.
        remove_from(W.outpost_items, old)
        old.Removed = true
        local fresh = ox_add(W, W.P.oxygentank, W.outpost, { into = W.out_cab, })
        local version = tab.get_state().version
        counts = {}
        W.env.advance(W.env.now + tab.READ_INTERVAL + 1)
        ox_settle(W)
        eq("OA31 the same: no new version", tab.get_state().version, version)
        eq("OA31 nothing written or laid out", written(), "0/0/0/0")
        eq("OA31 the fresh copy kept", tab.get_state().result.by_key.take["oxygentank|0"].full[1], fresh)
        qm_find(sv.list.Content, "qm_xfer_row:oxygentank|0").FindChild("qm_xfer_more", true):OnClicked()
        sv.transfer.OnClicked()
        W.env.message_boxes[#W.env.message_boxes].Buttons[1].OnClicked()
        ox_settle(W)
        eq("OA31 the transfer moved the fresh copy", tostring(fresh.Submarine == W.main) .. "/"
            .. tostring(old.Submarine == W.main), "true/false")
        -- A failed read, then one that shows the same as the last good one: a new version.
        local site = QuartermasterOutpost.site
        local population = site.population
        site.population = function() error("simulated finish failure", 0) end
        W.env.advance(W.env.now + tab.READ_INTERVAL + 1)
        ox_settle(W)
        site.population = population
        local failed = tab.get_state().version
        W.env.advance(W.env.now + tab.READ_INTERVAL + 1)
        ox_settle(W)
        check("OA31 a read after a failed one: a new version", tab.get_state().version > failed,
            tab.get_state().version .. " after " .. failed)
        version = tab.get_state().version
        W.env.advance(W.env.now + tab.READ_INTERVAL + 1)
        ox_settle(W)
        eq("OA31 the one after that shows the same: no new version", tab.get_state().version, version)
        for _, w in ipairs(wrapped) do w[1][w[2]] = w[3] end
    end)

    run_test("OA31b a read that differs from the last in any one thing the list shows is a new version, and the line's "
        .. "text follows; Locate gets a read's fresh finders with the version unchanged", function()
        local W = ox_station()
        ox_add(W, W.P.steel, W.outpost, { into = W.out_cab, })
        ox_add(W, W.P.steel, W.main, { into = W.sub_cab, })
        local _, sv = ox_open(W)
        local tab = ox_tab()
        local key = "steel|0"
        local locate = Quartermaster.tablet.locate
        local real, pointed = locate.set_devices, 0
        locate.set_devices = function(...)
            pointed = pointed + 1
            return real(...)
        end
        local function read_again()
            local version = tab.get_state().version
            W.env.advance(W.env.now + tab.READ_INTERVAL + 1)
            ox_settle(W)
            ox_settle(W)
            return tab.get_state().version - version
        end
        eq("OA31b the same: no new version", read_again(), 0)
        check("OA31b the same: Locate pointed at the fresh finders", pointed > 0, tostring(pointed))
        locate.set_devices = real
        -- The last result made to differ in one thing: the next read (the real items, unchanged) is a change from it.
        local function line(which)
            for _, l in ipairs(tab.get_state().result.lines[which]) do
                if l.key == key then return l end
            end
            error("no line " .. which)
        end
        local cases = {
            { "a Take line's count", function() line("take").count = 7 end, },
            { "a Take line's name", function() line("take").name = "x" end, },
            { "a Take line's label", function() line("take").label = "x" end, },
            { "a Take line's quality", function() line("take").has_quality = "x" end, },
            { "a Take line's categories", function() line("take").categories = { [99] = true, } end, },
            { "a Take line fewer", function() table.remove(tab.get_state().result.lines.take) end, },
            { "the sub's count on the Take side", function() tab.get_state().result.other.take[key] = 7 end, },
            { "a Send line's count", function() line("send").count = 7 end, },
            { "the outpost's count on the Send side", function() tab.get_state().result.other.send[key] = 7 end, },
            { "the items left out", function() tab.get_state().result.skipped = 3 end, },
        }
        for _, case in ipairs(cases) do
            case[2]()
            eq("OA31b " .. case[1] .. ": a new version", read_again(), 1)
            eq("OA31b " .. case[1] .. ": then the same", read_again(), 0)
        end
        eq("OA31b one on each side", ox_line(sv, "take", key), "1/Sub: 1/0/")
        ox_add(W, W.P.steel, W.main, { into = W.sub_cab, })
        eq("OA31b one more on the sub: a new version", read_again(), 1)
        eq("OA31b its text follows", ox_line(sv, "take", key), "1/Sub: 2/0/")
    end)

    run_test("OA32 the read's budget: READ_BUDGET for the first read and one after a transfer, READ_BUDGET_ROUTINE for "
        .. "the rest; a read at once when the tab is shown, after a transfer and when a window opens", function()
        local W = ox_station()
        ox_add(W, W.P.oxygentank, W.outpost, { into = W.out_cab, })
        ox_add(W, W.P.steel, W.outpost, { into = W.out_cab, })
        local tab = ox_tab()
        eq("OA32 the budgets", tab.READ_BUDGET .. "/" .. tab.READ_BUDGET_ROUTINE .. "/" .. tab.READ_INTERVAL,
            "0.003/0.0015/10")
        ox_settle(W)
        local view = h.qm_tablet_view(W)
        Quartermaster.tablet.clock = slow_clock()
        local function finish()
            for _ = 1, 500 do
                if not tab.get_state().reading then return end
                qm_frame(W.env)
            end
        end
        local function show()
            qm_find(view.root, "qm_tab:outpost_transfer").OnClicked()
            qm_frame(W.env)
        end
        show()
        eq("OA32 the first read: at once, READ_BUDGET", tab.get_state().read_budget, tab.READ_BUDGET)
        finish()
        W.env.advance(W.env.now + tab.READ_INTERVAL - 1)
        qm_frame(W.env)
        eq("OA32 none before READ_INTERVAL", tab.get_state().reading, false)
        W.env.advance(W.env.now + 1)
        qm_frame(W.env)
        eq("OA32 a routine read: READ_BUDGET_ROUTINE", tab.get_state().read_budget, tab.READ_BUDGET_ROUTINE)
        finish()
        qm_find(view.root, "qm_tab:manifest").OnClicked()
        qm_frame(W.env)
        show()
        eq("OA32 shown again: at once, READ_BUDGET_ROUTINE", tab.get_state().read_budget, tab.READ_BUDGET_ROUTINE)
        finish()
        -- A transfer: the read after it at once, with READ_BUDGET.
        local sv = view.outpost_transfer
        for _ = 1, 100 do
            if sv.walk == nil and sv.pass == nil then break end
            qm_frame(W.env)
        end
        qm_find(sv.list.Content, "qm_xfer_row:oxygentank|0").FindChild("qm_xfer_more", true):OnClicked()
        sv.transfer.OnClicked()
        W.env.message_boxes[#W.env.message_boxes].Buttons[1].OnClicked()
        for _ = 1, 60 do
            qm_frame(W.env)
            if tab.get_state().reading then break end
        end
        eq("OA32 after a transfer: READ_BUDGET", tostring(QuartermasterOutpost.move.running()) .. "/"
            .. tostring(tab.get_state().read_budget), "false/" .. tab.READ_BUDGET)
        finish()
        -- The window closed and opened again: at once.
        W.put_away(W.captain)
        for _ = 1, 3 do qm_frame(W.env) end
        W.captain._held = { W.tablet, }
        qm_frame(W.env)
        view = h.qm_tablet_view(W)
        if view.tab ~= "outpost_transfer" then show() end
        eq("OA32 a window opened: at once, READ_BUDGET_ROUTINE", tab.get_state().read_budget, tab.READ_BUDGET_ROUTINE)
    end)

    run_test("OA33 the walk's cadence: at once when a window opens, then every SCAN_INTERVAL with a terminal found on "
        .. "both sides, SCAN_INTERVAL_MISSING otherwise; between walks the terminals found are checked every "
        .. "CHECK_INTERVAL, one detached, removed or off its side starting a walk at once; a check that raises is "
        .. "logged once and starts a walk; a frame with nothing due walks and checks nothing", function()
        local W = ox_world()
        local site = QuartermasterOutpost.site
        local tab = ox_tab()
        local function frame()
            tab.state(W.env.now)
            site.place.state(W.env.now)
        end
        local checks = 0
        for _, sub in ipairs({ W.main, W.outpost, }) do
            local real = sub.IsEntityFoundOnThisSub
            sub.IsEntityFoundOnThisSub = function(...)
                checks = checks + 1
                if W.check_raises then error("simulated check failure", 0) end
                return real(...)
            end
        end
        local function walks() return W.outpost_scans + W.sub_scans end
        local function both() return site.found().outpost == true and site.found().sub == true end
        eq("OA33 the intervals", site.SCAN_INTERVAL .. "/" .. site.SCAN_INTERVAL_MISSING .. "/" .. site.CHECK_INTERVAL,
            "10/3/1")
        site.clock = function() return 0 end -- a whole walk fits in one frame, however busy the machine
        -- Only the outpost's terminal: a walk at once, then every SCAN_INTERVAL_MISSING.
        local t_out = ox_terminal(W, W.outpost)
        site.window_opened()
        local n = walks()
        frame()
        eq("OA33 a window opens: a walk at once", walks(), n + 2)
        eq("OA33 the outpost's terminal found", tostring(site.found().outpost) .. "/" .. tostring(site.found().sub),
            "true/false")
        n = walks()
        W.env.advance(W.env.now + site.SCAN_INTERVAL_MISSING - 0.5)
        frame()
        eq("OA33 one side missing: none before SCAN_INTERVAL_MISSING", walks(), n)
        W.env.advance(W.env.now + 0.5)
        frame()
        eq("OA33 one side missing: a walk at SCAN_INTERVAL_MISSING", walks(), n + 2)
        -- Both found: frames with nothing due do nothing; a check every CHECK_INTERVAL; a walk every SCAN_INTERVAL.
        local t_sub = ox_terminal(W, W.main)
        W.env.advance(W.env.now + site.SCAN_INTERVAL_MISSING)
        frame()
        eq("OA33 both found", both(), true)
        n, checks = walks(), 0
        for _ = 1, 30 do frame() end
        eq("OA33 frames with nothing due: nothing walked or checked", walks() .. "/" .. checks, n .. "/0")
        W.env.advance(W.env.now + site.CHECK_INTERVAL)
        frame()
        eq("OA33 a check: each terminal once, nothing walked", walks() .. "/" .. checks, n .. "/2")
        for _ = 1, 10 do frame() end
        eq("OA33 one check a CHECK_INTERVAL", checks, 2)
        for _ = 1, site.SCAN_INTERVAL - 2 do
            W.env.advance(W.env.now + 1)
            frame()
        end
        eq("OA33 both found: none before SCAN_INTERVAL", walks(), n)
        W.env.advance(W.env.now + 1)
        frame()
        eq("OA33 both found: a walk at SCAN_INTERVAL", walks(), n + 2)
        -- A terminal found that is gone: a walk at the next check, which finds it gone.
        local other = { _clr_type = "Barotrauma.Submarine", ID = 901, TeamID = "Team1", Info = { Type = "Player", }, }
        local cases = {
            { "detached", function() for comp in t_sub.Components do comp.Attached = false end end,
                function() for comp in t_sub.Components do comp.Attached = true end end, },
            { "removed", function() t_out.Removed = true end, function() t_out.Removed = false end, },
            { "off its side", function()
                remove_from(W.sub_items, t_sub)
                t_sub.Submarine = other
            end, function() relocate(W, t_sub, W.main) end, },
        }
        for _, case in ipairs(cases) do
            case[2]()
            n = walks()
            W.env.advance(W.env.now + site.CHECK_INTERVAL)
            frame()
            eq("OA33 " .. case[1] .. ": a walk at the next check", walks(), n + 2)
            eq("OA33 " .. case[1] .. ": found gone", both(), false)
            case[3]()
            W.env.advance(W.env.now + site.SCAN_INTERVAL_MISSING)
            frame()
            eq("OA33 " .. case[1] .. ": back, found again", both(), true)
        end
        -- A check that raises: logged once, and a walk.
        W.check_raises = true
        n = walks()
        W.env.advance(W.env.now + site.CHECK_INTERVAL)
        frame()
        eq("OA33 a check that raises: a walk", walks(), n + 2)
        W.env.advance(W.env.now + site.CHECK_INTERVAL)
        frame()
        W.check_raises = false
        site.clock = os.clock
        eq("OA33 logged once", #logs_with(W.env, "Outpost.terminal check: simulated check failure"), 1)
        eq("OA33 the findings kept", both(), true)
    end)

    run_test("OA34 the timing line: when no window is open any more after one showed an add-on tab, its worst frame of "
        .. "add-on work and that frame's longest step, once, at SLOW_FRAME or more only; never for a window that showed "
        .. "no add-on tab", function()
        local W = ox_station()
        ox_add(W, W.P.oxygentank, W.outpost, { into = W.out_cab, })
        local T = Quartermaster.tablet
        -- The window's clock stands still but for 18 ms at the read's first pass, and 20 ms at the outpost's walk.
        local t = 0
        T.clock = function() return t end
        local slow_pass, slow_walk = nil, nil
        local new_pass = T.manifest.new_pass
        T.manifest.new_pass = function(...)
            if slow_pass ~= nil then t, slow_pass = t + slow_pass, nil end
            return new_pass(...)
        end
        local get_items = W.outpost.GetItems
        W.outpost.GetItems = function(...)
            if slow_walk ~= nil then t = t + slow_walk end
            return get_items(...)
        end
        local function said() return logs_with(W.env, "outpost tabs: worst frame") end
        local function close()
            W.put_away(W.captain)
            for _ = 1, 3 do qm_frame(W.env) end
        end
        local function reopen()
            W.captain._held = { W.tablet, }
            ox_settle(W)
            return h.qm_tablet_view(W)
        end
        eq("OA34 SLOW_FRAME", QuartermasterOutpost.site.SLOW_FRAME, 0.008)
        ox_settle(W)
        local view = h.qm_tablet_view(W)
        slow_pass = 0.018
        qm_find(view.root, "qm_tab:outpost_transfer").OnClicked()
        ox_settle(W)
        eq("OA34 the slow pass ran", slow_pass, nil)
        eq("OA34 nothing said while open", #said(), 0)
        close()
        eq("OA34 closed: the line", said()[1] ~= nil and said()[1]:match("outpost tabs: .*$") or nil,
            "outpost tabs: worst frame 18.0 ms (transfer read)")
        for _ = 1, 5 do qm_frame(W.env) end
        eq("OA34 said once", #said(), 1)
        -- Opened again, nothing slow: no line.
        view = reopen()
        qm_find(view.root, "qm_tab:outpost_transfer").OnClicked()
        ox_settle(W)
        qm_find(view.root, "qm_tab:manifest").OnClicked()
        ox_settle(W)
        close()
        eq("OA34 under SLOW_FRAME: no line", #said(), 1)
        -- A window on the Manifest only, its walk slow: no line.
        slow_walk = 0.02
        view = reopen()
        slow_walk = nil
        eq("OA34 the window on the Manifest", view.tab, "manifest")
        close()
        eq("OA34 no add-on tab shown: no line", #said(), 1)
        T.manifest.new_pass = new_pass
        -- The list's layout slow (20 ms, once): its own step, "transfer layout".
        view = reopen()
        qm_find(view.root, "qm_tab:outpost_transfer").OnClicked()
        ox_settle(W)
        local slow_layout = nil
        local ui = T.ui
        local apply, append = ui.apply_layout, ui.append_layout
        local function slow() if slow_layout ~= nil then t, slow_layout = t + slow_layout, nil end end
        ui.apply_layout = function(...) slow() return apply(...) end
        ui.append_layout = function(...) slow() return append(...) end
        slow_layout = 0.02
        qm_find(view.root, "qm_xfer_side:send").OnClicked()
        for _ = 1, 5 do qm_frame(W.env) end
        eq("OA34 the slow layout ran", slow_layout, nil)
        close()
        ui.apply_layout, ui.append_layout = apply, append
        eq("OA34 the layout: its own step", said()[2] ~= nil and said()[2]:match("outpost tabs: .*$") or nil,
            "outpost tabs: worst frame 20.0 ms (transfer layout)")
    end)

    run_test("OA35 the list shown as its lines come while it shows none or another side's: the reading text and the old "
        .. "side's lines go at once, a shown line can be clicked and is kept written while the rest is built, the end "
        .. "clears nothing again and leaves the list as one layout would; a side already built shows in one frame",
        function()
        local W = ox_station()
        local cab = ox_cab(W, W.outpost, { name = "bigcab", slots = 40, })
        local sub_cab = ox_cab(W, W.main, { name = "bigsubcab", slots = 40, hull = W.hold, })
        for i = 1, 30 do
            local p = ox_type(W, "thing" .. i, string.format("Thing %02d", i), QM_CAT.Equipment)
            ox_add(W, p, W.outpost, { into = cab, })
            ox_add(W, p, W.main, { into = sub_cab, })
        end
        -- A record that raises: the partial note on top.
        ox_type(W, "oddity", "Oddity", QM_CAT.Equipment)
        local odd = ox_add(W, W.P.oddity, W.outpost, { into = cab, })
        rawset(odd, "Tags", nil)
        local mt = getmetatable(odd)
        local base_index = mt.__index
        mt.__index = function(tbl, key)
            if key == "Tags" then error("simulated Tags failure", 0) end
            return base_index(tbl, key)
        end
        ox_settle(W)
        local view = h.qm_tablet_view(W)
        local tab = ox_tab()
        Quartermaster.tablet.clock = slow_clock()
        qm_find(view.root, "qm_tab:outpost_transfer").OnClicked()
        qm_frame(W.env)
        local sv = view.outpost_transfer
        local content = sv.list.Content
        local function listed()
            local out = {}
            for _, c in ipairs(content._children) do out[#out + 1] = tostring(c.UserData) end
            return out
        end
        local function one_shot(which)
            local out = { "qm_partial", }
            for _, line in ipairs(tab.get_state().result.lines[which]) do out[#out + 1] = "qm_xfer_row:" .. line.key end
            return table.concat(out, ",")
        end
        local function on_list(entry)
            for _, c in ipairs(content._children) do
                if c == entry.layout then return true end
            end
            return false
        end
        -- The first list: the reading text until the read ends, then the lines as they come.
        eq("OA35 reading", table.concat(listed(), ","), "qm_xfer_reading")
        local clears = content.clear_calls or 0
        for _ = 1, 2000 do
            if tab.get_state().result ~= nil then break end
            qm_frame(W.env)
        end
        local frames = 0
        while sv.walk ~= nil and frames < 3 do
            qm_frame(W.env)
            frames = frames + 1
        end
        local shown = listed()
        check("OA35 the first lines shown before the walk ends", sv.walk ~= nil and #shown >= 2
            and shown[1] == "qm_partial" and shown[2]:find("^qm_xfer_row:") ~= nil, table.concat(shown, ","))
        -- A shown line clicked while the rest is built: its quantity the next frame; Clear writes it back.
        local first = sv.entries["take\1thing1|0"]
        first.picker.more:OnClicked()
        qm_frame(W.env)
        eq("OA35 clicked during the walk", tostring(sv.walk ~= nil) .. "/" .. first.qty_text, "true/1")
        sv.clear.OnClicked()
        for _ = 1, 10 do
            qm_frame(W.env)
            if first.qty_text == "0" then break end
        end
        eq("OA35 cleared during the walk", tostring(sv.walk ~= nil) .. "/" .. first.qty_text, "true/0")
        for _ = 1, 100 do
            if sv.walk == nil then break end
            qm_frame(W.env)
        end
        eq("OA35 the end: no second clear", (content.clear_calls or 0) - clears, 1)
        eq("OA35 the list as one layout makes it", table.concat(listed(), ","), one_shot("take"))
        -- The other side: no line of this one from the next frame on, its lines as they come.
        qm_find(view.root, "qm_xfer_side:send").OnClicked()
        qm_frame(W.env)
        local old = 0
        for key, entry in pairs(sv.entries) do
            if key:find("^take\1") and on_list(entry) then old = old + 1 end
        end
        eq("OA35 the other side: the old side's lines gone at once", old, 0)
        check("OA35 the other side: still walking, lines shown", sv.walk ~= nil and #listed() >= 2, tostring(#listed()))
        for _ = 1, 100 do
            if sv.walk == nil then break end
            qm_frame(W.env)
        end
        eq("OA35 the other side's list", table.concat(listed(), ","), one_shot("send"))
        -- Back to a side already built: in one frame.
        qm_find(view.root, "qm_xfer_side:take").OnClicked()
        qm_frame(W.env)
        eq("OA35 back: one frame", tostring(sv.walk == nil) .. " " .. table.concat(listed(), ","), "true " .. one_shot("take"))
    end)

    run_test("OA36 the outpost place's finder(): the first terminal the walk found attached at the outpost and still "
        .. "attached and not removed, checked without a walk; detached, removed or away: nil", function()
        local W = ox_world()
        local site = QuartermasterOutpost.site
        local function settle_scan()
            for _ = 1, 5 do
                W.env.advance(W.env.now + 1.1)
                site.place.state(W.env.now)
            end
        end
        settle_scan()
        eq("OA36 no terminal: nil", site.place.finder(), nil)
        ox_terminal(W, W.outpost, { detached = true, })
        local t1 = ox_terminal(W, W.outpost)
        local t2 = ox_terminal(W, W.outpost)
        ox_terminal(W, W.main)
        settle_scan()
        eq("OA36 the first attached at the outpost", site.place.finder(), t1)
        local scans = W.outpost_scans
        for comp in t1.Components do
            comp.Attached = false
        end
        eq("OA36 the first detached since: the next one, at once", site.place.finder(), t2)
        eq("OA36 no walk for it", W.outpost_scans, scans)
        t2.Removed = true
        eq("OA36 that one removed: nil", site.place.finder(), nil)
        for comp in t1.Components do
            comp.Attached = true
        end
        t2.Removed = false
        W.docked = false
        site.place.state(W.env.now + 0.1)
        eq("OA36 away from the outpost: nil", site.place.finder(), nil)
    end)

    run_test("OA37 end to end: F5 aboard the sub with the outpost listed, the Item Finder tab shows the outpost terminal's "
        .. "finder and Locate on an outpost row searches it; back on the submarine the tab has the tablet's again", function()
        local W = ox_world()
        local tablet = Quartermaster.tablet
        -- Each terminal with its MiniMap, as the add-on's XML has it (a prefab's components are read once).
        local function with_minimap(t, items)
            local m = W.env.new_minimap({ hud = true, framed = true, items = items, })
            m.DrawHudWhenEquipped = false
            m.Item = t
            t._components[#t._components + 1] = m
            return m
        end
        local t_out = ox_terminal(W, W.outpost)
        local mm = with_minimap(t_out, function() return W.outpost_items end)
        local t_sub = ox_terminal(W, W.main)
        with_minimap(t_sub, function() return W.sub_items end)
        local tablet_mm = h.qm_finder_tablet(W.env, W, W.tablet)
        ox_add(W, ox_type(W, "wrench", "Wrench", QM_CAT.Equipment), W.outpost)
        W.captain.Submarine = W.main
        for _, it in ipairs({ W.captain, W.tablet, t_out, t_sub, }) do it.WorldPosition = { X = 0, Y = 0, } end
        W.put_away(W.captain)
        ox_settle(W)
        h.qm_press(W.env)
        ox_settle(W)
        local hv, open = tablet.get_hotkey_view()
        eq("OA37 the hotkey's window", open, true)
        eq("OA37 the submarine listed: the tablet's finder", hv.finder ~= nil and hv.finder.comp == tablet_mm, true)
        qm_find(hv.root, "qm_place:outpost").OnClicked()
        ox_settle(W)
        eq("OA37 the outpost listed", tablet.place(), "outpost")
        check("OA37 the terminal's finder", hv.finder ~= nil and hv.finder.comp == mm and hv.finder_state == "ok")
        local row = qm_find(hv.list.Content, "qm_row:wrench")
        local button = row ~= nil and row.FindChild("qm_locate", true) or nil
        check("OA37 an outpost row's Locate ready", button ~= nil and button.Enabled == true,
            table.concat(h.qm_tablet_logs(W.env), " | "))
        GUI.MouseOn = button
        row.OnClicked()
        button.OnClicked()
        GUI.MouseOn = nil
        qm_frame(W.env)
        eq("OA37 searched on the terminal", #mm.searches .. "/" .. #tablet_mm.searches, "1/0")
        eq("OA37 the Item Finder tab", hv.tab, tablet.TAB_FINDER)
        eq("OA37 its frame shown", tostring(mm.GuiFrame.Visible) .. "/" .. tostring(tablet_mm.GuiFrame.Visible), "true/false")
        hv.tab_buttons.manifest.OnClicked()
        qm_find(hv.root, "qm_place:sub").OnClicked()
        ox_settle(W)
        check("OA37 back on the submarine: the tablet's finder", hv.finder ~= nil and hv.finder.comp == tablet_mm)
        eq("OA37 the terminal's frame hidden", mm.GuiFrame.Visible, false)
        eq("OA37 nothing logged", table.concat(h.qm_tablet_logs(W.env), " | "), "")
    end)

    run_test("OA40 the Manifest's New view at the own outpost: goods transferred or carried aboard there are not new, loot "
        .. "after undocking is; a Quartermaster without set_home still gets the add-on", function()
        local W = ox_station()
        local ni = Quartermaster.tablet.new_items
        Game.GameSession.Campaign.Map = { _clr_type = "Barotrauma.Map", Seed = "OWN", }
        Game.GameSession.IsRunning = true
        local tank = W.P.oxygentank
        for _ = 1, 3 do ox_add(W, tank, W.outpost, { into = W.out_cab, }) end
        W.docked = false
        local function time(seconds)
            for _ = 1, seconds * 5 do
                W.env.advance(W.env.now + 0.2)
                qm_frame(W.env)
            end
        end
        time(3)
        eq("OA40 counting done, away", tostring(ni.is_counting()) .. "/" .. tostring(ni.get_frozen()), "false/nil")
        ox_add(W, W.P.steel, W.main, { into = W.sub_cab, })
        W.docked = true
        time(3)
        check("OA40 docked: frozen", ni.get_frozen() ~= nil)
        local view, sv = ox_open(W)
        qm_find(sv.list.Content, "qm_xfer_row:oxygentank|0").FindChild("qm_xfer_all", true):OnClicked()
        sv.transfer.OnClicked()
        W.env.message_boxes[#W.env.message_boxes].Buttons[1].OnClicked()
        for _ = 1, 5 do qm_frame(W.env) end
        local function row_of(pid)
            local _, by_pid = Quartermaster.tablet.counted()
            return by_pid ~= nil and by_pid[pid] or nil
        end
        ox_add(W, tank, W.main, { into = W.sub_cab, }) -- carried aboard by hand
        view.tab_buttons.manifest.OnClicked()
        time(8)
        eq("OA40 four tanks aboard", row_of("oxygentank") ~= nil and row_of("oxygentank").total, 4)
        eq("OA40 none new", ni.row_new(row_of("oxygentank")), 0)
        eq("OA40 the loot of the trip still is", ni.row_new(row_of("steel")), 1)
        W.docked = false
        time(3)
        eq("OA40 undocked: no longer frozen", ni.get_frozen(), nil)
        ox_add(W, tank, W.main, { into = W.sub_cab, })
        time(8)
        eq("OA40 a tank found after undocking is new", ni.row_new(row_of("oxygentank")), 1)
        eq("OA40 the steel still is", ni.row_new(row_of("steel")), 1)

        W = ox_world({ order = "none", })
        W.env.load_mod()
        Quartermaster.tablet.new_items.set_home = nil
        W.load_addon()
        eq("OA40 without set_home: installed", QuartermasterOutpost.installed, true)
        W = ox_world({ order = "none", })
        W.env.load_mod()
        Quartermaster.tablet.new_items = nil
        W.load_addon()
        eq("OA40 without the New view: installed", QuartermasterOutpost.installed, true)
    end)

    run_test("OA41 Transfer's Suggest never takes the Sell tab's creature drops, nor marks them, with SellSuggestFood off "
        .. "or on", function()
        for _, on in ipairs({ false, true, }) do
            for _, tags in ipairs({ "smallitem", "smallitem,fooditem,basicfooditem", }) do
                local W = ox_station()
                ox_material(W)
                W.env.settings.SellSuggestFood.Value = on
                local pids = { "alienblood", "molochbone", "spinelingspikeloot", "hammerheadribs", "molochmilk",
                    "hammerheadspawnmeat", "mudraptorexhausttubes", "mantisroe", "crawlertorso", "tigerthresherbreastfillet", }
                local list = {}
                for t in tags:gmatch("[^,]+") do list[#list + 1] = t end
                W.big = ox_cab(W, W.outpost, { name = "bigcab", slots = 60, })
                for _, pid in ipairs(pids) do
                    local p = ox_type(W, pid, pid, QM_CAT.Misc, { tags = tags, stack = 32, })
                    h.sg_prefab(W.env, p, list)
                    for _ = 1, 6 do ox_add(W, p, W.outpost, { into = W.big, }) end
                end
                h.sg_prefab(W.env, W.prefab("dropuser", "Drop User", QM_CAT.Weapon), {}, { { "id:alienblood", }, })
                for _ = 1, 10 do ox_add(W, W.P.titanium, W.outpost, { into = W.out_cab, }) end
                local view = ox_open(W)
                local name = "OA41 " .. tostring(on) .. " " .. tags
                eq(name .. ": the recipes read", ox_recipes(W), "done")
                qm_frame(W.env)
                qm_find(view.root, "qm_xfer_suggest").OnClicked()
                qm_frame(W.env)
                local st = QuartermasterOutpost.transfer_tab.get_state()
                eq(name .. ": the titanium taken", st.cart.take["titanium|0"], 10)
                for _, pid in ipairs(pids) do
                    eq(name .. ": " .. pid, st.cart.take[pid .. "|0"], nil)
                end
            end
        end
    end)

    run_test("OA38 desired amounts in Transfer Suggest (Quartermaster 0.6.0)", function()
        local W = ox_station()
        local P = W.P
        ox_material(W)
        local crowbar_p = ox_type(W, "crowbar", "Crowbar", QM_CAT.Equipment, { tags = { "tool", }, })
        -- Titanium (material, keep 8): 10 at outpost, 4 aboard. Crowbar (no row): 6 at outpost, 2 aboard.
        for _ = 1, 10 do ox_add(W, P.titanium, W.outpost, { into = W.out_cab, }) end
        for _ = 1, 4 do ox_add(W, P.titanium, W.main, { into = W.sub_cab, }) end
        for _ = 1, 6 do ox_add(W, crowbar_p, W.outpost, { into = W.out_cab, }) end
        for _ = 1, 2 do ox_add(W, crowbar_p, W.main, { into = W.sub_cab, }) end

        local prefs = Quartermaster.tablet.item_prefs
        prefs.set_amount("titanium", 10) -- short 6 -> 6 for you, 4 to sell (instead of 4/6)
        prefs.set_amount("crowbar", 5)   -- short 3 -> 3 for you only (0 to sell)
        W.env.settings.SellSuggestKeep.Value = "Less" -- must NOT scale desired amounts

        local view, _ = ox_open(W)
        eq("OA38 recipes read", ox_recipes(W), "done")
        qm_frame(W.env)
        local logs_before = #logs_with(W.env, ADDON_LOG)
        local tab = QuartermasterOutpost.transfer_tab
        qm_find(view.root, "qm_xfer_suggest").OnClicked()
        qm_frame(W.env)
        local st = tab.get_state()
        local ts = st.split.take["titanium|0"]
        eq("OA38 titanium split follows desired 10 under Less",
            ts ~= nil and (ts.for_you .. "/" .. ts.to_sell) or nil, "6/4")
        local cs = st.split.take["crowbar|0"]
        eq("OA38 crowbar taken for you only (3/0)",
            cs ~= nil and (cs.for_you .. "/" .. cs.to_sell) or nil, "3/0")
        eq("OA38 crowbar cart quantity is 3", st.cart.take["crowbar|0"], 3)

        -- What the crew carries counts, except empty copies: 2 good crowbars and an empty one on the captain, 1 short.
        local on_captain = {}
        for i = 1, 3 do
            on_captain[i] = ox_add(W, crowbar_p, W.main, { cond = i == 3 and 0 or 100, })
            W.give(W.captain, on_captain[i])
        end
        -- Suggest's crowbars; read_first: after the next read of both sides.
        local function crowbars(read_first)
            if read_first ~= false then
                W.env.advance(W.env.now + ox_tab().READ_INTERVAL + 1)
                ox_settle(W)
            end
            local button = qm_find(view.root, "qm_xfer_suggest")
            if button.Text.Value == "Show all" then button.OnClicked() end
            button.OnClicked()
            qm_frame(W.env)
            return tab.get_state().cart.take["crowbar|0"]
        end
        eq("OA38 2 crowbars carried: 1 short", crowbars(), 1)
        -- One of the 2 stored ones picked up, then one put away, since the read: counted once, not twice or never.
        local stored = nil
        for _, it in ipairs(W.sub_items) do
            if it.Prefab == crowbar_p and it.Removed ~= true and it.GetRootInventoryOwner() ~= W.captain then stored = it end
        end
        local real_owner = stored._owner
        stored._owner = W.captain
        eq("OA38 picked up since the read: still 1 short", crowbars(false), 1)
        eq("OA38 picked up, read again: still 1 short", crowbars(), 1)
        stored._owner = real_owner
        eq("OA38 put away since the read: still 1 short", crowbars(false), 1)
        eq("OA38 put away, read again: still 1 short", crowbars(), 1)
        -- Held in a carried container's other inventory: the crew's lists leave it out, the sub's list has it.
        local inner = ox_add(W, crowbar_p, W.main, { carrier = W.captain, })
        eq("OA38 in a carried container's second inventory: counted", crowbars(), nil)
        inner.Removed = true
        eq("OA38 gone again", crowbars(), 1)
        for _, it in ipairs(on_captain) do it.Removed = true end
        -- So does what a body of the sub's team aboard holds (one crowbar), not one ashore, another team's or the living's.
        local on_bodies = {}
        for i, o in ipairs({ { dead = true, team = W.main.TeamID, sub = W.main, },
            { dead = true, team = W.main.TeamID, sub = W.outpost, }, { dead = true, team = 9, sub = W.main, },
            { dead = false, team = W.main.TeamID, sub = W.main, }, }) do
            local items = {}
            local c = { _clr_type = "Barotrauma.Character", ID = 5950 + i, Name = "Body", DisplayName = "Body",
                TeamID = o.team, IsHuman = true, IsDead = o.dead, Submarine = o.sub,
                Inventory = { FindAllItems = function() return make_iter(items) end, }, }
            items[1] = ox_add(W, crowbar_p, o.sub, { carrier = c, })
            on_bodies[i] = items[1]
            Character.CharacterList[#Character.CharacterList + 1] = c
        end
        eq("OA38 1 crowbar on a body aboard: 2 short", crowbars(), 2)
        for _, it in ipairs(on_bodies) do it.Removed = true end
        eq("OA38 bodies emptied: 3 short", crowbars(), 3)
        -- The crew's list cannot be read: the read fails and is said, and Suggest goes on from the last one.
        local crew = Game.GameSession.CrewManager
        local real_get = crew.GetCharacters
        W.give(W.captain, ox_add(W, crowbar_p, W.main))
        crew.GetCharacters = function() error("simulated crew failure", 0) end
        local messages = #W.env.messages
        W.env.advance(W.env.now + ox_tab().READ_INTERVAL + 1)
        for _ = 1, 30 do qm_frame(W.env) end
        eq("OA38 crew unreadable: said", W.env.messages[messages + 1] ~= nil and W.env.messages[messages + 1].text or nil,
            "Could not read the items. See the console (F3).")
        eq("OA38 crew unreadable: the last read's counts", crowbars(false), 3)
        crew.GetCharacters = real_get
        eq("OA38 crew read again: the new one counted", crowbars(), 2)
        local crew_logs = #logs_with(W.env, "simulated crew failure")
        check("OA38 crew unreadable: logged", crew_logs >= 1, tostring(crew_logs))
        -- Switch DesiredAmountsEnabled off: reverts to Quartermaster 0.3.0 suggestions.
        W.env.settings.DesiredAmountsEnabled.Value = false
        W.env.settings.SellSuggestKeep.Value = "Normal"
        qm_find(view.root, "qm_xfer_suggest").OnClicked() -- Show all
        qm_find(view.root, "qm_xfer_suggest").OnClicked() -- Suggest
        qm_frame(W.env)
        st = tab.get_state()
        ts = st.split.take["titanium|0"]
        eq("OA38 switch off: titanium back to 4/6",
            ts ~= nil and (ts.for_you .. "/" .. ts.to_sell) or nil, "4/6")
        eq("OA38 switch off: crowbar not suggested", st.cart.take["crowbar|0"], nil)

        -- Quartermaster 0.6.0 requirement (QO.NEEDS = 0.6.0).
        eq("OA38 QO.NEEDS is 0.6.0", QuartermasterOutpost.NEEDS, "0.6.0")
        eq("OA38 no errors logged", (#logs_with(W.env, ADDON_LOG) - logs_before) + #h.qm_tablet_logs(W.env), crew_logs)
    end)

    -- =============================================================================================================
    -- The Manager tab (manager.lua, manager_tab.lua)
    -- =============================================================================================================

    -- The world: ox_world at the crew's own outpost with a terminal attached there, in a campaign at W.location, and
    -- Home & Harbor's side as the game has it: the event outpostmanagerconversation built from XML (MG_EVENT_XML, a
    -- cut of DLC Content/Events/OutpostManagerConversation.xml with the same nesting; the real file in MG1) into
    -- userdata-like stubs (reading a member an object lacks raises; succeeded only once made accessible on the object's
    -- own type; CollectOutpostMoneyAction's protected BuildMessageAndApply only once made accessible, as probed on the
    -- installed MoonSharp), BinaryOptionAction's Update (its answer on the first call, its Success or Failure group
    -- after; Reset(false) clears the group below), the outpost's data and resources, and the engine statics the keys
    -- read. W.hit[name] makes PlayerInput.KeyHit(Keys[name]) true.
    local MG_EVENT_XML = [[
<?xml version="1.0" encoding="utf-8"?>
<Randomevents><EventPrefabs>
<ScriptedEvent identifier="outpostmanagerconversation">
  <Icon texture="Content/UI/MissionIcons.png" sourcerect="512,256,256,256" color="126,242,255"/>
  <WaitAction time="5" />
  <Label name="beginning"/>
  <ClearTagAction tag="triggerer_player" />
  <ConversationAction speakertag="outpostmanager" text="outpostmanagermenu.greeting">
    <Option text="outpostmanagermenu.collectmoney" forcesay="true" endconversation="true">
      <CollectOutpostMoneyAction speakertag="outpostmanager" targettag="triggerer_player" />
    </Option>
    <Option text="outpostmanagermenu.outpostmanagementinterface" forcesay="true" endconversation="true">
      <OpenOutpostManagementUIAction targettag="triggerer_player" />
    </Option>
    <Option text="outpostmanagermenu.catalogs" forcesay="true" endconversation="false">
      <CheckTechnologyAction TechnologyIdentifier="dwellerfacilities">
        <Success>
          <ConversationAction text="outpostmanagermenu.catalogs.decorationunlocked">
            <Option text="outpostmanagermenu.devicecatalog" forcesay="true" endconversation="true">
              <SpawnAction itemidentifier="devicecatalog" targetinventory="triggerer_player" />
            </Option>
            <Option text="outpostmanagermenu.decorationcatalog" forcesay="true" endconversation="true">
              <SpawnAction itemidentifier="decorationcatalog" targetinventory="triggerer_player" />
            </Option>
          </ConversationAction>
        </Success>
        <Failure>
          <ConversationAction text="outpostmanagermenu.catalogs.onlydevice">
            <Option text="outpostmanagermenu.devicecatalog" forcesay="true" endconversation="true">
              <SpawnAction itemidentifier="devicecatalog" targetinventory="triggerer_player" />
            </Option>
          </ConversationAction>
        </Failure>
      </CheckTechnologyAction>
    </Option>
    <Option forcesay="true" text="outpostmanagermenu.trade">
      <ConversationAction forcesay="true" text="outpostmanagermenu.trade.prompt">
        <Option forcesay="true" text="outpostmanagermenu.trade.buy">
          <ConversationAction forcesay="true" text="outpostmanagermenu.trade.buyprompt">
            <Option forcesay="true" text="outpostmanagermenu.trade.buyfood">
              <CheckResourceAction resource="wealth" condition="gte 4">
                <Success>
                  <TryTriggerResourceMissionAction Direction="ToCurrentLocation" MissionTag="[faction]playerimportfood">
                    <Conditional resource="currentpopulation" condition="gte 6"/>
                    <Success>
                      <ConversationAction forcesay="true" text="outpostmanagermenu.trade.importaccepted"/>
                    </Success>
                    <Failure>
                      <ConversationAction forcesay="true" text="outpostmanagermenu.trade.noseller"/>
                    </Failure>
                  </TryTriggerResourceMissionAction>
                </Success>
                <Failure>
                  <ConversationAction forcesay="true" text="outpostmanagermenu.trade.notenoughwealth"/>
                </Failure>
              </CheckResourceAction>
            </Option>
          </ConversationAction>
        </Option>
      </ConversationAction>
    </Option>
    <Option text="outpostmanagermenu.expedition" forcesay="true">
      <CheckResourceAction resource="wealth" condition="gte 15">
        <Success>
          <UnlockMissionToUnvisitedLocationAction MissionTag="playeroutpostexpedition" MinDistance="2" MaxDistance="4">
            <Success>
              <ModifyResourceAction Resource="wealth" Operation="Subtract" Value="15" TargetLocation="CurrentLocation"/>
              <ConversationAction forcesay="true" text="outpostmanagermenu.expedition.accepted"/>
            </Success>
            <Failure>
              <ConversationAction forcesay="true" text="outpostmanagermenu.expedition.nodestination"/>
            </Failure>
          </UnlockMissionToUnvisitedLocationAction>
        </Success>
        <Failure>
          <ConversationAction forcesay="true" text="outpostmanagermenu.expedition.notenoughwealth"/>
        </Failure>
      </CheckResourceAction>
    </Option>
    <Option text="outpostmanagermenu.goodbye" forcesay="true" endconversation="true" />
  </ConversationAction>
  <GoTo name="beginning" />
</ScriptedEvent>
</EventPrefabs></Randomevents>
]]
    local MG_DLC_XML = "D:/Steam Library/steamapps/common/Barotrauma/DLC/Home & Harbor/Content/Events/"
        .. "OutpostManagerConversation.xml"
    local MG_HH = { CheckResourceAction = true, UnlockMissionToUnvisitedLocationAction = true,
        ModifyResourceAction = true, CollectOutpostMoneyAction = true, OpenOutpostManagementUIAction = true,
        CheckTechnologyAction = true, TryTriggerResourceMissionAction = true, }
    local MG_COLLECT = "HomeAndHarbor.CollectOutpostMoneyAction"
    local MG_EVENT_TYPES = { ["Barotrauma.EventSet"] = true, ["Barotrauma.EventPrefab"] = true, ["Barotrauma.Event"] = true,
        ["Barotrauma.ScriptedEvent"] = true, ["Barotrauma.EventManager"] = true, ["Barotrauma.EventAction"] = true,
        ["Barotrauma.EventAction+SubactionGroup"] = true, ["Barotrauma.ConversationAction"] = true,
        ["Barotrauma.ConversationAction+OptionActionGroup"] = true, ["Barotrauma.BinaryOptionAction"] = true,
        ["Barotrauma.SpawnAction"] = true, }

    -- A small XML reader (elements and double-quoted attributes, names lower case; comments and declarations dropped).
    local function mg_parse_xml(s)
        s = s:gsub("^\239\187\191", ""):gsub("<!%-%-.-%-%->", ""):gsub("<%?.-%?>", "")
        local root = { name = "#root", attrs = {}, children = {}, }
        local stack = { root, }
        for close, name, attrs, self_close in s:gmatch("<(/?)([%w_:%.]+)(.-)(/?)>") do
            if close == "/" then
                local top = table.remove(stack)
                assert(top.name == name, "XML: </" .. name .. "> closes <" .. top.name .. ">")
            else
                local el = { name = name, attrs = {}, children = {}, }
                for k, v in attrs:gmatch('([%w_:]+)%s*=%s*"(.-)"') do el.attrs[k:lower()] = v end
                local parent = stack[#stack]
                parent.children[#parent.children + 1] = el
                if self_close ~= "/" then stack[#stack + 1] = el end
            end
        end
        assert(#stack == 1, "XML: unclosed elements")
        return root
    end

    local function mg_find(el, name)
        if el.name == name then return el end
        for _, c in ipairs(el.children) do
            local hit = mg_find(c, name)
            if hit ~= nil then return hit end
        end
        return nil
    end

    local function mg_identifier(value)
        return { _clr_type = "Barotrauma.Identifier", Value = value, }
    end

    -- A userdata-like object (see the world's comment).
    local function mg_userdata(W, obj)
        return setmetatable(obj, {
            __index = function(t, key)
                local class = rawget(t, "_clr_type")
                if key == "succeeded" then
                    if not W.exposed[class] then error("Cannot access field succeeded", 0) end
                    return rawget(t, "_s")
                end
                if key == "BuildMessageAndApply" and class == MG_COLLECT and W.method_exposed then
                    return rawget(t, "_build")
                end
                error("Cannot access field " .. tostring(key), 0)
            end,
        })
    end

    -- The answer a stub action gives on its first Update (W.answers[short class]: true, false, "none" (no answer) or
    -- "raise").
    local function mg_answer(W, short, default)
        local a = W.answers[short]
        if a == nil then a = default end
        if a == "raise" then error("simulated " .. short .. " failure", 0) end
        if a == "none" then return nil end
        return a
    end

    local mg_convert_list

    -- One action element as the game's object, with its behaviour.
    local function mg_convert(W, el)
        local short = el.name
        local class = (MG_HH[short] and "HomeAndHarbor." or "Barotrauma.") .. short
        local obj = { _clr_type = class, }
        local success, failure = nil, nil
        for _, c in ipairs(el.children) do
            if c.name == "Success" then success = c end
            if c.name == "Failure" then failure = c end
        end
        local a = el.attrs
        if short == "ConversationAction" then
            obj.Options = {}
            for _, c in ipairs(el.children) do
                if c.name == "Option" then
                    obj.Options[#obj.Options + 1] = { _clr_type = "Barotrauma.ConversationAction+OptionActionGroup",
                        Text = c.attrs.text, Actions = mg_convert_list(W, c.children), }
                end
            end
        end
        if a.resource ~= nil then obj.Resource = mg_identifier(a.resource) end
        if a.condition ~= nil then obj.Condition = a.condition end
        if a.itemidentifier ~= nil then obj.ItemIdentifier = mg_identifier(a.itemidentifier) end
        if a.targetinventory ~= nil then obj.TargetInventory = mg_identifier(a.targetinventory) end
        if a.technologyidentifier ~= nil then obj.TechnologyIdentifier = mg_identifier(a.technologyidentifier) end
        if a.value ~= nil then obj.Value = tonumber(a.value) end
        if a.operation ~= nil then
            -- ModifyResourceAction+OperationType, a nested enum: userdata whose tostring is its name (probed).
            obj.Operation = setmetatable({}, { __tostring = function() return a.operation end, })
        end
        if success ~= nil or failure ~= nil then
            obj._clr_bases = { ["Barotrauma.BinaryOptionAction"] = true, }
            obj.Success = { Actions = mg_convert_list(W, success ~= nil and success.children or {}), }
            obj.Failure = { Actions = mg_convert_list(W, failure ~= nil and failure.children or {}), }
        end
        if short == "UnlockMissionToUnvisitedLocationAction" then obj.CreateUnlockNotification = true end
        obj = mg_userdata(W, obj)
        local function call(what)
            W.calls[#W.calls + 1] = what
        end
        obj.Reset = function(flag)
            call("reset:" .. short .. ":" .. tostring(flag))
            obj._reset_quiet()
        end
        -- BinaryOptionAction.Reset resets its whole group, however deep; an action that finished runs again only then.
        obj._reset_quiet = function()
            rawset(obj, "_s", nil)
            rawset(obj, "_finished", nil)
            for _, group in ipairs({ rawget(obj, "Success"), rawget(obj, "Failure"), }) do
                for _, sub in ipairs(group.Actions) do
                    if type(sub) == "table" and rawget(sub, "_reset_quiet") ~= nil then sub._reset_quiet() end
                end
            end
        end
        if success ~= nil or failure ~= nil then
            obj.Update = function(dt)
                if rawget(obj, "_s") ~= nil then
                    call("group:" .. short)
                    local group = rawget(obj, "_s") and obj.Success or obj.Failure
                    for _, sub in ipairs(group.Actions) do sub.Update(dt) end
                    return
                end
                call("update:" .. short)
                local answer
                if short == "CheckResourceAction" then
                    answer = mg_answer(W, short, (W.amounts[a.resource] or 0) >= (tonumber(a.condition:match("%d+")) or 0))
                elseif short == "UnlockMissionToUnvisitedLocationAction" then
                    answer = mg_answer(W, short, true)
                    if answer == true then W.expeditions = W.expeditions + 1 end
                elseif short == "CheckTechnologyAction" then
                    answer = mg_answer(W, short, W.researched)
                else
                    answer = mg_answer(W, short, true)
                end
                rawset(obj, "_s", answer)
            end
        elseif short == "ModifyResourceAction" then
            obj.Update = function(_dt)
                call("update:" .. short)
                local how = W.answers.ModifyResourceAction
                if how == "raise" then error("simulated charge failure", 0) end
                if how == "noop" or rawget(obj, "_finished") then return end
                rawset(obj, "_finished", true)
                local sign = tostring(rawget(obj, "Operation")) == "Subtract" and -1 or 1
                W.amounts[a.resource] = (W.amounts[a.resource] or 0) + sign * (tonumber(a.value) or 0)
            end
        elseif short == "CollectOutpostMoneyAction" then
            obj.Update = function(_dt)
                call("update:" .. short)
                W.dialogs = W.dialogs + 1
            end
            -- BuildMessageAndApply(PersistentOutpostData, Location): the outpost's balance (W.collect_moves of it, all
            -- when nil) to the crew's account.
            rawset(obj, "_build", function(data, location)
                call("build:" .. short)
                assert(data == W.data, "BuildMessageAndApply: the outpost data")
                assert(location == W.location, "BuildMessageAndApply: the location")
                if W.answers.collect == "raise" then error("simulated collection failure", 0) end
                local moved = W.collect_moves or W.balance
                if W.answers.collect == "unread" then W.balance = nil return end
                W.balance = W.balance - moved
                W.crew_money = W.crew_money + moved
            end)
        elseif short == "OpenOutpostManagementUIAction" then
            obj.Update = function(_dt)
                call("update:" .. short)
                if W.answers.manage == "raise" then error("simulated management failure", 0) end
                W.managed = W.managed + 1
                W.window_closed_at_manage = W.view_closed()
            end
        elseif short == "SpawnAction" then
            obj.Update = function(_dt)
                call("update:" .. short)
                if W.answers.spawn == "raise" then error("simulated spawn failure", 0) end
                local who = W.targets[a.targetinventory]
                if who ~= nil then W.spawned[#W.spawned + 1] = a.itemidentifier .. ">" .. tostring(who.Name) end
            end
        elseif short == "ConversationAction" then
            obj.Update = function(_dt)
                call("update:" .. short)
                W.conversations = W.conversations + 1
            end
        else
            obj.Update = function(_dt) call("update:" .. short) end
        end
        return obj
    end

    mg_convert_list = function(W, children)
        local out = {}
        for _, c in ipairs(children) do
            if c.name ~= "Option" and c.name ~= "Success" and c.name ~= "Failure" then out[#out + 1] = mg_convert(W, c) end
        end
        return out
    end

    -- The event instance from xml (its ScriptedEvent's children), with AddTarget and RemoveTarget (Identifier, Entity: a
    -- nil one raises, as probed).
    local function mg_event(W, xml)
        local root = mg_parse_xml(xml)
        local se = assert(mg_find(root, "ScriptedEvent"), "no ScriptedEvent")
        local event = mg_userdata(W, { _clr_type = "Barotrauma.ScriptedEvent", Actions = mg_convert_list(W, se.children), })
        event.AddTarget = function(tag, entity)
            if tag == nil or entity == nil then error("ArgumentException: Value cannot be null.", 0) end
            assert(tag._clr_type == "Barotrauma.Identifier", "AddTarget: an Identifier")
            W.calls[#W.calls + 1] = "addtarget:" .. tag.Value
            W.targets[tag.Value] = entity
        end
        event.RemoveTarget = function(tag, entity)
            if tag == nil or entity == nil then error("ArgumentException: Value cannot be null.", 0) end
            W.calls[#W.calls + 1] = "removetarget:" .. tag.Value
            if W.targets[tag.Value] == entity then W.targets[tag.Value] = nil end
        end
        return event
    end

    -- opts: mp, xml (the event's XML; MG_EVENT_XML when nil), edit (a function of the XML), no_terminal,
    -- load = false (the add-on not loaded yet).
    local function mg_world(opts)
        opts = opts or {}
        local W = ox_world({ mp = opts.mp, order = "none", })
        local env = W.env
        if not opts.no_terminal then ox_terminal(W, W.outpost) end
        W.addon_settings.OutpostTrade = { _kind = "bool", Value = true, }
        W.addon_settings.OutpostManager = { _kind = "bool", Value = true, }
        W.location = { _clr_type = "Barotrauma.Location", Name = "Home", }
        Game.GameSession.Campaign.Map = { CurrentLocation = W.location, }
        Game.GameSession.EventManager = { RandomSeed = 1234, }
        Character.Controlled = W.captain
        W.calls, W.exposed, W.registered, W.missing_types, W.answers, W.targets = {}, {}, {}, {}, {}, {}
        W.spawned, W.dialogs, W.conversations, W.expeditions, W.managed, W.instances = {}, 0, 0, 0, 0, 0
        W.syncs, W.prefab_asks, W.method_exposed, W.researched = 0, 0, false, true
        W.balance, W.crew_money, W.population, W.owned = 1240, 0, 14, true
        W.amounts = { wealth = 62, food = 48, goods_military = 22, goods_essentials = 31, goods_mining = 17, secret = 5,
            currentpopulation = 14, }
        W.names = { wealth = "Wealth", food = "Food", goods_military = "Military Supplies", goods_essentials = "Essentials",
            goods_mining = "Ores and Minerals", secret = "Secret",
            currentpopulation = "Population", }
        W.order = { "wealth", "food", "goods_military", "goods_essentials", "goods_mining", "currentpopulation", "secret", }
        W.hidden = { secret = true, }
        W.tech_names = { dwellerfacilities = "Dweller Facilities", }
        W.ui_instance = nil
        W.hit = {}
        W.view_closed = function()
            local view = h.qm_tablet_view(W)
            return view == nil or view.closed == true
        end
        local xml = opts.xml or MG_EVENT_XML
        if opts.edit ~= nil then xml = opts.edit(xml) end
        W.event = mg_event(W, xml)
        -- The types: each Home & Harbor type and the event's (W.missing_types: those not found).
        local real_register, real_field, real_method = LuaUserData.RegisterType, LuaUserData.MakeFieldAccessible,
            LuaUserData.MakeMethodAccessible
        LuaUserData.RegisterType = function(name)
            if MG_EVENT_TYPES[name] or (type(name) == "string" and name:find("^HomeAndHarbor%.")) then
                W.registered[name] = (W.registered[name] or 0) + 1
                if W.missing_types[name] then error("unknown type " .. name, 0) end
                return { _type_name = name, _mg = true, }
            end
            return real_register(name)
        end
        LuaUserData.MakeFieldAccessible = function(desc, field)
            if desc._mg then
                if field ~= "succeeded" then error("field not found: " .. desc._type_name .. "." .. field, 0) end
                W.exposed[desc._type_name] = true
                return
            end
            return real_field(desc, field)
        end
        LuaUserData.MakeMethodAccessible = function(desc, method, params)
            if desc._mg then
                if W.no_method or desc._type_name ~= MG_COLLECT or method ~= "BuildMessageAndApply" then
                    error("method not found: " .. desc._type_name .. "." .. tostring(method), 0)
                end
                W.method_exposed = true
                return
            end
            return real_method(desc, method, params)
        end
        -- The statics.
        W.prefab_ev = { _clr_type = "Barotrauma.EventPrefab", }
        W.prefab_ev.CreateInstance = function(_seed)
            W.instances = W.instances + 1
            return W.event
        end
        env.statics["Barotrauma.EventSet"] = {
            GetEventPrefab = function(id)
                W.prefab_asks = W.prefab_asks + 1
                if id.Value ~= "outpostmanagerconversation" or W.no_prefab then return nil end
                return W.prefab_ev
            end,
        }
        -- A resource: one object per id for the world (the list ResourceManager.Resources keeps), its Hidden, name and
        -- amount read live; W.hidden_reads and W.name_reads count the reads of Hidden and of its prefab's Name.
        W.resources, W.hidden_reads, W.name_reads = {}, 0, 0
        local function resource(id)
            if W.resources[id] ~= nil then return W.resources[id] end
            local prefab = setmetatable({ Identifier = mg_identifier(id), }, { __index = function(_, key)
                if key ~= "Name" then return nil end
                W.name_reads = W.name_reads + 1
                return RawLString(W.names[id])
            end, })
            local r = setmetatable({ Prefab = prefab,
                GetAmountText = function(flag)
                    assert(flag == false, "GetAmountText(false)")
                    return RawLString(W.amounts[id] < 0 and "Unknown" or "Average")
                end, }, { __index = function(_, key)
                if key == "Hidden" then
                    W.hidden_reads = W.hidden_reads + 1
                    return W.hidden[id] == true
                end
                -- Resource.cs:83, 168-198: the number, and the words for it ("Unknown" below 0).
                if key == "DisplayedAmountInt" then return math.floor(W.amounts[id]) end
                return nil
            end, })
            W.resources[id] = r
            return r
        end
        W.manager = setmetatable({
            SyncResourcesWithLoadedOutpostItems = function()
                if W.answers.sync == "raise" then error("simulated sync failure", 0) end
                W.syncs = W.syncs + 1
            end,
            TryGetResource = function(id)
                assert(type(id) == "table" and id._clr_type == "Barotrauma.Identifier", "TryGetResource: an Identifier")
                local n = W.amounts[id.Value]
                if n == nil then return false, nil end
                return true, { Amount = n, DisplayName = RawLString(W.names[id.Value]), }
            end,
        }, { __index = function(_, key)
            if key == "Resources" then
                local list = {}
                for _, id in ipairs(W.order) do list[#list + 1] = resource(id) end
                return make_iter(list)
            end
            error("Cannot access field " .. tostring(key), 0)
        end, })
        W.dwellers = mg_userdata(W, { CurrentPopulation = 14, })
        W.data = setmetatable({}, { __index = function(_, key)
            if key == "DwellerManager" then return W.dwellers end
            if key == "OutpostWalletBalance" then return W.balance end
            if key == "IsPlayerOwned" then return W.owned end
            if key == "ResourceManager" then return W.manager end
            error("Cannot access field " .. tostring(key), 0)
        end, })
        env.statics["HomeAndHarbor.PersistentOutpostData"] = {
            GetPersistentOutpostData = function(location)
                assert(location == W.location, "the current location")
                return W.data
            end,
        }
        env.statics["HomeAndHarbor.OutpostManagementUI"] = setmetatable({}, { __index = function(_, key)
            if key == "Instance" then
                if W.answers.ui == "raise" then error("simulated management screen failure", 0) end
                return W.ui_instance
            end
            error("Cannot access field " .. tostring(key), 0)
        end, })
        env.statics["HomeAndHarbor.TechnologyPrefab"] = { Prefabs = {
            -- PrefabCollection.TryGet(Identifier, out prefab): the found flag, then the prefab (probed).
            TryGet = function(id)
                local name = W.tech_names[id.Value]
                if name == nil then return false, nil end
                return true, { Name = RawLString(name), }
            end, }, }
        env.statics["Barotrauma.CrewManager"] = setmetatable({}, { __index = function(_, key)
            if key == "IsCommandInterfaceOpen" then
                if W.answers.keys == "raise" then error("simulated key check failure", 0) end
                return W.command_menu == true
            end
            error("Cannot access field " .. tostring(key), 0)
        end, })
        env.statics["Barotrauma.ConversationAction"] = setmetatable({}, { __index = function(_, key)
            if key == "IsDialogOpen" then return W.dialog_open == true end
            error("Cannot access field " .. tostring(key), 0)
        end, })
        -- The keys (Microsoft.Xna.Framework.Input.Keys: D0 to D9, NumPad0 to NumPad9, Y, N; probed) and GUIMessageBox.Type
        -- (a nested enum: userdata, compared by ==; probed).
        local function key(name) return { _clr_type = "Microsoft.Xna.Framework.Input.Keys", name = name, } end
        for i = 0, 9 do
            Keys["D" .. i] = key("D" .. i)
            Keys["NumPad" .. i] = key("NumPad" .. i)
        end
        Keys.Y, Keys.N = key("Y"), key("N")
        local real_hit = PlayerInput.KeyHit
        PlayerInput.KeyHit = function(k)
            if k == nil then error("KeyHit(nil)") end
            if W.hit[k.name] then return true end
            return real_hit(k)
        end
        local function box_type(name) return setmetatable({}, { __tostring = function() return name end, }) end
        GUI.MessageBox.Type = { Default = box_type("Default"), InGame = box_type("InGame"), Vote = box_type("Vote"),
            Hint = box_type("Hint"), }
        -- ItemPrefab.GetItemPrefab (LuaCs, DefaultLuaRegistrar.cs): nil for an item the game does not know (W.no_item).
        ItemPrefab.GetItemPrefab = function(id)
            assert(type(id) == "string", "GetItemPrefab: a string")
            if W.no_item == id then return nil end
            return { _clr_type = "Barotrauma.ItemPrefab", }
        end
        W.mono = setmetatable({ monospaced = true, }, { __index = GUI.Style.Font, })
        GUI.Style.MonospacedFont = W.mono
        if opts.load ~= false then
            env.load_mod()
            W.load_addon()
            -- The mod's clock stands still, so a status read ends in one frame however busy the computer is (its budget is
            -- 1 ms of real time); a test of the budget sets a clock of its own.
            Quartermaster.tablet.clock = function() return 0 end
        end
        return W
    end

    local function mg_tab()
        return QuartermasterOutpost.manager_tab
    end

    -- n frames, each 1/60 s later.
    local function mg_frames(W, n)
        for _ = 1, n or 1 do
            W.env.advance(W.env.now + 1 / 60)
            qm_frame(W.env)
        end
    end

    -- The tablet's window showing the Manager tab.
    local function mg_open(W)
        ox_settle(W)
        local view = h.qm_tablet_view(W)
        assert(view ~= nil, "no tablet window")
        local button = qm_find(view.root, "qm_tab:manager")
        assert(button ~= nil, "no Manager tab button")
        button.OnClicked()
        mg_frames(W, 2)
        return view, view.manager
    end

    -- A command line as shown: "<left> | <right> | <colour>".
    local function mg_line(sv, key)
        local e = sv.cmd[key]
        return e.left.text .. " | " .. e.right.text .. " | " .. tostring(e.left.color)
    end

    local function mg_log(n)
        local log = mg_tab().get_state().log
        local e = log[#log - (n or 0)]
        return e ~= nil and e.text or nil
    end

    local function mg_log_count()
        return #mg_tab().get_state().log
    end

    -- A click on a command line, then a frame.
    local function mg_click(W, sv, key)
        sv.cmd[key].button.OnClicked()
        mg_frames(W, 1)
    end

    -- One tick with key name hit: the hotbar (CharacterInventory.UpdateSlotInput with its Before patches), then the
    -- think hook, as the game orders them. Returns whether the hotbar ran.
    -- clicks: run between the two, where the game's GUI handles a click (GameMain.cs:809-827).
    local function mg_press(W, name, clicks)
        W.hit[name] = true
        W.env.advance(W.env.now + 1 / 60)
        local ran = false
        W.env.call_patched("Barotrauma.CharacterInventory", "UpdateSlotInput", W.captain.Inventory, {}, function()
            ran = true
        end)
        if clicks ~= nil then clicks() end
        qm_frame(W.env)
        W.hit[name] = nil
        return ran
    end

    -- The calls made, but the research check's (every status read asks it).
    local function mg_calls(W)
        local out = {}
        for _, c in ipairs(W.calls) do
            if not c:find(":CheckTechnologyAction", 1, true) then out[#out + 1] = c end
        end
        return table.concat(out, ",")
    end

    local function mg_dlc_tags(W)
        local n = 0
        for _ in pairs(W.registered) do n = n + 1 end
        return n .. "/" .. W.prefab_asks .. "/" .. W.instances
    end

    run_test("MG1 data precondition: the DLC's real OutpostManagerConversation.xml, walked as the game's objects, gives "
        .. "all five commands of the expected shape (the device catalog's option found twice, one command; the "
        .. "decoration one under the research check's Success)", function()
        local f = io.open(MG_DLC_XML, "rb")
        if f == nil then
            print("MG1 SKIPPED (not evidence): the DLC's event XML was not found at " .. MG_DLC_XML)
            return
        end
        local xml = f:read("*a")
        f:close()
        local W = mg_world({ xml = xml, })
        local found = {}
        QuartermasterOutpost.trade.walk_options(W.event.Actions, function(_option, text, parents)
            found[text] = found[text] or {}
            local chain = {}
            for _, p in ipairs(parents) do
                chain[#chain + 1] = rawget(p.action, "_clr_type"):match("[%w]+$") .. ":" .. p.branch
            end
            found[text][#found[text] + 1] = table.concat(chain, ">")
        end)
        eq("MG1 collect found once", #(found["outpostmanagermenu.collectmoney"] or {}), 1)
        eq("MG1 collect at the top", table.concat(found["outpostmanagermenu.collectmoney"] or {}, ";"), "")
        eq("MG1 expedition found once", #(found["outpostmanagermenu.expedition"] or {}), 1)
        eq("MG1 manage found once", #(found["outpostmanagermenu.outpostmanagementinterface"] or {}), 1)
        eq("MG1 device found twice: the research check's Success and Failure",
            table.concat(found["outpostmanagermenu.devicecatalog"] or {}, ";"),
            "CheckTechnologyAction:success;CheckTechnologyAction:failure")
        eq("MG1 decoration found once, under its Success", table.concat(found["outpostmanagermenu.decorationcatalog"] or {},
            ";"), "CheckTechnologyAction:success")
        local built = QuartermasterOutpost.manager.build()
        eq("MG1 nothing left out", #built.left_out, 0)
        local c = built.commands
        eq("MG1 all five", tostring(c.collect ~= nil) .. tostring(c.expedition ~= nil) .. tostring(c.manage ~= nil)
            .. tostring(c.device ~= nil) .. tostring(c.decoration ~= nil), "truetruetruetruetrue")
        eq("MG1 the expedition's shape", c.expedition.resource_id .. " gte " .. c.expedition.threshold .. " charge "
            .. c.expedition.price, "wealth gte 15 charge 15")
        eq("MG1 its notification off", rawget(c.expedition.unlock, "CreateUnlockNotification"), false)
        eq("MG1 the catalogs", c.device.item_id .. "," .. c.decoration.item_id, "devicecatalog,decorationcatalog")
        eq("MG1 the research check", c.decoration.tech_id.Value, "dwellerfacilities")
        eq("MG1 the collection callable", W.method_exposed, true)
    end)

    run_test("MG2 the tab: after Trade, the same availability (setting off or away hidden, no terminal greyed), nothing of "
        .. "the DLC touched until shown, installed on its own (a failure or missing plug-in points: one line, the rest "
        .. "stays)", function()
        local W = mg_world()
        ox_settle(W)
        local view = h.qm_tablet_view(W)
        local row = qm_find(view.root, "qm_tab:trade").Parent
        local order = {}
        for _, c in ipairs(row._children) do
            local id = type(c.UserData) == "string" and c.UserData:match("^qm_tab:(.+)$") or nil
            if id ~= nil then order[#order + 1] = id end
        end
        eq("MG2 Manager after Trade", table.concat(order, ","):match("trade,manager") ~= nil, true)
        eq("MG2 ok with a terminal at the outpost", (mg_tab().state(W.env.now)), "ok")
        eq("MG2 nothing of the DLC touched while not shown", mg_dlc_tags(W), "0/0/0")
        W.addon_settings.OutpostManager.Value = false
        eq("MG2 setting off: hidden", (mg_tab().state(W.env.now)), "hidden")
        W.addon_settings.OutpostManager.Value = true
        W.docked = false
        mg_frames(W, 3)
        eq("MG2 undocked: greyed", (mg_tab().state(W.env.now)), "greyed")
        W.docked = true
        W = mg_world({ no_terminal = true, })
        ox_settle(W)
        local st, tip = mg_tab().state(W.env.now)
        eq("MG2 no terminal: greyed", st .. " / " .. tip, "greyed / Attach a Quartermaster Terminal at the outpost to use "
            .. "this screen.")
        -- Shown: the event built once, then not again.
        W = mg_world()
        mg_open(W)
        mg_frames(W, 5)
        eq("MG2 built once when shown", W.instances, 1)
        -- An install that raises: one line, the Manager tab left out, Transfer and Trade there.
        W = mg_world({ load = false, })
        W.env.load_mod()
        local real_show = Quartermaster.tablet.show_tab
        Quartermaster.tablet.show_tab = nil
        W.load_addon()
        eq("MG2 missing plug-in point: one line", #logs_with(W.env, ADDON_LOG .. "the Manager tab is off: needs "
            .. "Quartermaster's tablet.show_tab, tablet.close_view and terminal (Quartermaster 0.6.0)"), 1)
        eq("MG2 the rest stays", tostring(QuartermasterOutpost.manager_tab) .. "/"
            .. tostring(QuartermasterOutpost.trade_tab ~= nil) .. "/" .. tostring(QuartermasterOutpost.installed),
            "nil/true/true")
        Quartermaster.tablet.show_tab = real_show
        eq("MG2 one load line", #logs_with(W.env, ADDON_LOG .. "loaded (v0.4.1)."), 1)
    end)

    run_test("MG3 the look and the status: dark panel, green monospaced text, the status in three "
        .. "columns, numbers lined up, no Hidden resource; synced the first time; read every 2 s and right after a command; "
        .. "? said once; the cursor blinks; search does not filter; the log keeps 4 lines at every size", function()
        local W = mg_world()
        local view, sv = mg_open(W)
        local c = sv.panel.Color
        eq("MG3 the panel's colour", c.R .. "," .. c.G .. "," .. c.B, "6,14,8")
        eq("MG3 the title", sv.title.text .. " in " .. tostring(sv.title.block.Font == W.mono), "OUTPOST MANAGEMENT "
            .. "TERMINAL in true")
        local g = sv.title.block.TextColor
        eq("MG3 green", g.R .. "," .. g.G .. "," .. g.B, "90,230,110")
        local function stats()
            local out = {}
            for _, entry in ipairs(sv.stats) do out[#out + 1] = entry.text end
            return table.concat(out, "\n")
        end
        eq("MG3 the status, the Hidden resource left out", stats(), table.concat({
            "POPULATION .. 14   WEALTH .......... 62   FOOD ............... 48",
            "                   TAXES DUE .. 1240 mk   MILITARY SUPPLIES .. 22",
            "                                          ESSENTIALS ......... 31",
            "                                          ORES AND MINERALS .. 17", }, "\n"))
        eq("MG3 synced once", W.syncs, 1)
        eq("MG3 no trade command", sv.cmd.trade, nil)
        eq("MG3 the commands", mg_line(sv, "collect") .. " / " .. mg_line(sv, "expedition") .. " / "
            .. mg_line(sv, "device"),
            "[1] COLLECT TAXES | 1240 mk ready | GREEN / [2] SEND EXPEDITION | 15 Wealth | GREEN / "
            .. "[4] GET DEVICE CATALOG |  | GREEN")
        eq("MG3 manage dimmed without the game's screen", mg_line(sv, "manage"), "[3] OUTPOST LAYOUT | not available now | DIM")
        -- Read at most every 2 s (a read starts with manager.new_read).
        local reads = 0
        local real_read = QuartermasterOutpost.manager.new_read
        QuartermasterOutpost.manager.new_read = function(...)
            reads = reads + 1
            return real_read(...)
        end
        mg_frames(W, 60)
        eq("MG3 not read again within 2 s", reads, 0)
        mg_frames(W, 70)
        eq("MG3 read again after 2 s", reads, 1)
        mg_click(W, sv, "device")
        mg_frames(W, 1)
        eq("MG3 read right after a command", reads, 2)
        eq("MG3 not synced again while it stays shown", W.syncs, 1)
        -- Left and shown again (a Transfer may have moved items meanwhile): synced again, as the Trade tab does.
        W.amounts.food = 28
        qm_find(view.root, "qm_tab:manifest").OnClicked()
        mg_frames(W, 2)
        qm_find(view.root, "qm_tab:manager").OnClicked()
        mg_frames(W, 2)
        eq("MG3 shown again: synced again, the new amount", W.syncs .. " " .. sv.stats[1].text:sub(-23), "2 FOOD ............... 28")
        -- A value that cannot be read: ?, said once.
        W.dwellers = mg_userdata(W, {})
        mg_frames(W, 300)
        eq("MG3 ?", sv.stats[1].text:sub(1, 15), "POPULATION .. ?")
        eq("MG3 said once", #logs_with(W.env, "the outpost's population could not be read"), 1)
        eq("MG3 and one log line", mg_log(), "A value could not be read (F3): it shows ?.")
        QuartermasterOutpost.manager.new_read = real_read
        -- The cursor: shown, then hidden half a second later.
        local a = sv.prompt.text
        W.env.advance(W.env.now + 0.5)
        mg_frames(W, 1)
        eq("MG3 the cursor blinks", a .. "/" .. sv.prompt.text == "> _/>" or a .. "/" .. sv.prompt.text == ">/> _", true)
        -- Search does not filter this tab.
        view.search.Text = "zzz"
        mg_frames(W, 2)
        eq("MG3 search: the commands stay", mg_line(sv, "collect"), "[1] COLLECT TAXES | 1240 mk ready | GREEN")
        -- At three panel sizes (the window's body at 1280x720, 1920x1080, 2560x1440): at least 4 log lines, every line
        -- inside the panel.
        for _, size in ipairs({ { 560, 300, }, { 840, 450, }, { 1120, 600, }, }) do
            sv.panel.RectTransform.Resize({ X = size[1], Y = size[2], })
            mg_frames(W, 1)
            local rows = 2 + #sv.stats + 1 + 5 + 1 + #sv.logs + 1
            local line_h = sv.title.block.RectTransform.NonScaledSize.Y
            check("MG3 " .. size[2] .. ": at least 4 log lines", #sv.logs >= 4, tostring(#sv.logs))
            check("MG3 " .. size[2] .. ": inside the panel", rows * line_h <= math.floor(size[2] * 0.94),
                rows .. "x" .. line_h)
        end
        -- An amount of 0 is a number; one the game does not know (below 0) its word.
        W = mg_world()
        W.amounts.food, W.amounts.goods_military = 0, -1
        sv = select(2, mg_open(W))
        eq("MG3 none and unknown", sv.stats[1].text:sub(-28) .. "|" .. sv.stats[2].text:sub(-28),
            "FOOD ..................... 0|MILITARY SUPPLIES .. UNKNOWN")
        -- A grown outpost's whole list, in the game's order: the people, the place, the stores (food first, a resource
        -- named in no column last), and at every size each line of the same length and at the same scale.
        W = mg_world()
        W.amounts = { wealth = 763, reactor = 1, security = 52, researchstation = 1, goods_essentials = 94, happiness = 100,
            producedgoods = 1222, bunks = 26, goods_military = 31, goods_research = 21, food = 121, goods_mining = 97, }
        W.names = { wealth = "Wealth", reactor = "Reactor", security = "Security", researchstation = "Research Station",
            goods_essentials = "Basic Supplies (Essentials)", happiness = "Happiness", producedgoods = "Basic Supplies",
            bunks = "Bunks", goods_military = "Military Supplies", goods_research = "Research Supplies", food = "Food",
            goods_mining = "Ores and Materials", }
        W.order = { "wealth", "reactor", "security", "researchstation", "goods_essentials", "happiness", "producedgoods",
            "bunks", "goods_military", "goods_research", "food", "goods_mining", }
        W.balance = 0
        sv = select(2, mg_open(W))
        eq("MG3 a grown outpost", stats(), table.concat({
            "POPULATION .. 14   WEALTH .......... 763   FOOD ........................ 121",
            "BUNKS ....... 26   TAXES DUE ...... 0 mk   BASIC SUPPLIES (ESSENTIALS) .. 94",
            "HAPPINESS .. 100   REACTOR ........... 1   BASIC SUPPLIES ............. 1222",
            "SECURITY .... 52   RESEARCH STATION .. 1   MILITARY SUPPLIES ............ 31",
            "                                           RESEARCH SUPPLIES ............ 21",
            "                                           ORES AND MATERIALS ........... 97", }, "\n"))
        for _, size in ipairs({ { 560, 300, }, { 875, 450, }, { 1120, 600, }, }) do
            sv.panel.RectTransform.Resize({ X = size[1], Y = size[2], })
            mg_frames(W, 1)
            check("MG3 grown " .. size[2] .. ": at least 4 log lines", #sv.logs >= 4, tostring(#sv.logs))
            for r, entry in ipairs(sv.stats) do
                eq("MG3 grown " .. size[2] .. ": line " .. r .. " as long as the first", #entry.text, #sv.stats[1].text)
                eq("MG3 grown " .. size[2] .. ": line " .. r .. " shrinks to fit", entry.block.AutoScaleHorizontal, true)
            end
        end
    end)

    run_test("MG4 collect taxes: through BuildMessageAndApply, never its dialog; the amount actually moved; nothing due "
        .. "dimmed with nothing called; not the crew's; a raise is one console line and one log line; a method that "
        .. "cannot be made callable leaves the command not available, said once", function()
        local W = mg_world()
        local _, sv = mg_open(W)
        W.collect_moves = 1000
        mg_click(W, sv, "collect")
        eq("MG4 collected what moved", mg_log(), "Taxes collected: 1000 mk added to the crew's account.")
        eq("MG4 the crew's account", W.crew_money .. "/" .. W.balance, "1000/240")
        eq("MG4 never the dialog", W.dialogs, 0)
        W.collect_moves = nil
        W.balance = 0
        mg_frames(W, 130)
        eq("MG4 nothing due: dimmed", mg_line(sv, "collect"), "[1] COLLECT TAXES | nothing due | DIM")
        W.calls = {}
        mg_click(W, sv, "collect")
        eq("MG4 nothing due: its reason", mg_log(), "COLLECT TAXES: nothing due.")
        eq("MG4 nothing due: nothing called", mg_calls(W), "")
        W.balance = 300
        W.owned = false
        mg_frames(W, 130)
        mg_click(W, sv, "collect")
        eq("MG4 not the crew's", mg_log(), "The outpost is not the crew's: nothing collected.")
        W.owned = true
        W.answers.collect = "raise"
        mg_frames(W, 130)
        mg_click(W, sv, "collect")
        eq("MG4 a raise: the log line", mg_log(), "Collecting the taxes failed (F3). Some may have been moved: check the "
            .. "crew's account.")
        eq("MG4 a raise: one console line", #logs_with(W.env, "simulated collection failure"), 1)
        eq("MG4 the log line marked", mg_tab().get_state().log[mg_log_count()].warn, true)
        -- The method cannot be made callable.
        W = mg_world()
        W.no_method = true
        _, sv = mg_open(W)
        eq("MG4 no method: not available", mg_line(sv, "collect"), "[1] COLLECT TAXES | not available | DIM")
        mg_frames(W, 200)
        eq("MG4 said once", #logs_with(W.env, "the manager's collect command is not available"), 1)
        eq("MG4 the others work", mg_line(sv, "expedition"), "[2] SEND EXPEDITION | 15 Wealth | GREEN")
    end)

    run_test("TN30 the Outpost menu to Manage while the menu's read is in progress (begun before the commands were built): read "
        .. "again with the commands at once, not after STATUS_INTERVAL; synced once", function()
        local W = mg_world()
        ox_settle(W)
        local clock = Quartermaster.tablet.clock
        Quartermaster.tablet.clock = slow_clock() -- one step a frame
        local view = h.qm_tablet_view(W)
        Quartermaster.tablet.show_tab(view, "outpost")
        for _ = 1, 20 do
            if mg_tab().get_state().reading then break end
            mg_frames(W, 1)
        end
        eq("TN30 the menu's read in progress, no commands", tostring(mg_tab().get_state().reading) .. "/"
            .. tostring(mg_tab().get_state().built), "true/nil")
        Quartermaster.tablet.show_tab(view, "manager")
        for _ = 1, 60 do
            W.env.advance(W.env.now + 0.02)
            qm_frame(W.env)
        end
        eq("TN30 the expedition is ready within 1.2 s", mg_line(view.manager, "expedition"),
            "[2] SEND EXPEDITION | 15 Wealth | GREEN")
        eq("TN30 synced once", W.syncs, 1)
        Quartermaster.tablet.clock = clock
    end)

    run_test("TN33 the manager's services cannot be read: Manage still reads the status at most every STATUS_INTERVAL", function()
        local W = mg_world()
        W.no_prefab = true
        ox_settle(W)
        local data = W.env.statics["HomeAndHarbor.PersistentOutpostData"]
        local reads, real = 0, data.GetPersistentOutpostData
        data.GetPersistentOutpostData = function(...)
            reads = reads + 1
            return real(...)
        end
        mg_open(W)
        eq("TN33 no commands", tostring(mg_tab().get_state().built), "nil")
        reads = 0
        mg_frames(W, 360) -- 6 s
        check("TN33 a read every 2 s", reads >= 2 and reads <= 4, reads .. " reads")
    end)

    run_test("TN37 Yes held from one expedition question into another: its release sends nothing; a new press sends", function()
        local W = mg_world()
        local _, sv = mg_open(W)
        mg_click(W, sv, "expedition")
        sv.yes.button.OnButtonDown()
        sv.no.button.OnClicked()
        mg_frames(W, 1)
        mg_click(W, sv, "expedition")
        sv.yes.button.OnClicked()
        eq("TN37 the old press sends nothing", W.expeditions .. "/" .. W.amounts.wealth, "0/62")
        sv.yes.button.OnButtonDown()
        sv.yes.button.OnClicked()
        eq("TN37 a press on this question sends", W.expeditions .. "/" .. W.amounts.wealth, "1/47")
    end)

    run_test("MG5 the expedition: asks first; Yes checks again, then check, expedition and the one charge; not enough "
        .. "dimmed; no destination, an expedition that raises or gives no answer, a charge that raises or does not lower "
        .. "the Wealth: each said, never retried; shapes that differ are not available", function()
        local W = mg_world()
        local _, sv = mg_open(W)
        mg_click(W, sv, "expedition")
        eq("MG5 asks", sv.prompt.text .. " " .. sv.yes.text .. " " .. sv.no.text .. " " .. tostring(sv.yes.button.Visible),
            "SEND AN EXPEDITION FOR 15 WEALTH? [Y] YES [N] NO true")
        for _, state in ipairs({ "HoverTextColor", "PressedTextColor", "HoverSelectedTextColor", }) do
            local yes_c = sv.yes.block[state]
            eq("MG5 [Y] YES stays green: " .. state, yes_c ~= nil and yes_c.G or nil, 230)
        end
        eq("MG5 nothing run yet", mg_calls(W), "")
        local syncs = W.syncs
        local unlock = mg_tab().get_state().built.commands.expedition.unlock
        eq("MG5 its notification off", rawget(unlock, "CreateUnlockNotification"), false)
        sv.yes.button.OnClicked()
        mg_frames(W, 1)
        eq("MG5 the calls", mg_calls(W), "reset:CheckResourceAction:false,update:CheckResourceAction,"
            .. "update:UnlockMissionToUnvisitedLocationAction,update:ModifyResourceAction")
        eq("MG5 sent and paid", mg_log() .. " " .. W.amounts.wealth .. " " .. W.expeditions,
            "Expedition sent: 15 Wealth paid. 47 1")
        mg_frames(W, 2)
        eq("MG5 the resources synced again after it", W.syncs, syncs + 1)
        eq("MG5 never a conversation", W.conversations, 0)
        eq("MG5 the prompt back", sv.yes.button.Visible, false)
        -- Yes checks again: Wealth spent meanwhile.
        W.calls = {}
        mg_click(W, sv, "expedition")
        W.amounts.wealth = 10
        mg_frames(W, 130)
        sv.yes.button.OnClicked()
        eq("MG5 Yes checked again", mg_log(), "SEND EXPEDITION: not enough Wealth.")
        eq("MG5 nothing run", mg_calls(W), "")
        eq("MG5 not enough: dimmed", mg_line(sv, "expedition"), "[2] SEND EXPEDITION | not enough Wealth | DIM")
        -- Wealth spent since the last status read: the game's own check answers.
        W.amounts.wealth = 62
        mg_frames(W, 130)
        mg_click(W, sv, "expedition")
        W.amounts.wealth = 10
        W.calls = {}
        sv.yes.button.OnClicked()
        eq("MG5 Yes on an old status: the game's check says short", mg_log() .. " | " .. W.amounts.wealth .. " | "
            .. mg_calls(W), "Not enough Wealth: no expedition sent. | 10 | reset:CheckResourceAction:false,"
            .. "update:CheckResourceAction")
        local function send(answers)
            W.amounts.wealth = 62
            W.answers = answers
            W.calls = {}
            mg_frames(W, 130)
            mg_click(W, sv, "expedition")
            sv.yes.button.OnClicked()
            mg_frames(W, 1)
            return mg_log() .. " | " .. W.amounts.wealth .. " | " .. mg_calls(W)
        end
        eq("MG5 no destination", send({ UnlockMissionToUnvisitedLocationAction = false, }),
            "No destination in reach: no expedition sent, nothing paid. | 62 | reset:CheckResourceAction:false,"
            .. "update:CheckResourceAction,update:UnlockMissionToUnvisitedLocationAction")
        eq("MG5 the expedition raises", send({ UnlockMissionToUnvisitedLocationAction = "raise", }),
            "The expedition may have left (F3). Nothing was paid: check the map before sending another. | 62 | "
            .. "reset:CheckResourceAction:false,update:CheckResourceAction,update:UnlockMissionToUnvisitedLocationAction")
        eq("MG5 the expedition gives no answer", send({ UnlockMissionToUnvisitedLocationAction = "none", }):match("^[^|]+"),
            "The expedition may have left (F3). Nothing was paid: check the map before sending another. ")
        eq("MG5 the charge raises", send({ ModifyResourceAction = "raise", }),
            "The expedition left, but may not have been paid for (F3). | 62 | reset:CheckResourceAction:false,"
            .. "update:CheckResourceAction,update:UnlockMissionToUnvisitedLocationAction,update:ModifyResourceAction")
        eq("MG5 the charge does not lower the Wealth", send({ ModifyResourceAction = "noop", }):match("^[^|]+"),
            "The expedition left, but may not have been paid for (F3). ")
        eq("MG5 the check gives no answer", send({ CheckResourceAction = "none", }),
            "The expedition's check gave no answer (F3): no expedition sent. | 62 | reset:CheckResourceAction:false,"
            .. "update:CheckResourceAction")
        eq("MG5 the check raises", send({ CheckResourceAction = "raise", }),
            "Sending the expedition failed (F3): no expedition sent. | 62 | reset:CheckResourceAction:false,"
            .. "update:CheckResourceAction")
        eq("MG5 each failure a console line", #logs_with(W.env, "simulated UnlockMissionToUnvisitedLocationAction failure")
            + #logs_with(W.env, "simulated charge failure"), 2)
        -- Shapes that differ: each left out, said once, the rest working.
        local function shape(edit)
            local V = mg_world({ edit = edit, })
            local _, s = mg_open(V)
            return mg_line(s, "expedition") .. " / " .. mg_line(s, "collect")
        end
        local na = "[2] SEND EXPEDITION | not available | DIM / [1] COLLECT TAXES | 1240 mk ready | GREEN"
        eq("MG5 the charge of another resource", shape(function(x)
            return (x:gsub('Resource="wealth" Operation', 'Resource="food" Operation')) end), na)
        eq("MG5 an Add", shape(function(x) return (x:gsub('Operation="Subtract"', 'Operation="Add"')) end), na)
        eq("MG5 a charge above the threshold", shape(function(x) return (x:gsub('Value="15"', 'Value="20"')) end), na)
        eq("MG5 two charges", shape(function(x)
            return (x:gsub('(<ModifyResourceAction[^>]*/>)', '%1%1')) end), na)
        eq("MG5 no expedition option", shape(function(x)
            return (x:gsub('outpostmanagermenu%.expedition"', 'outpostmanagermenu.other"')) end), na)
    end)

    run_test("MG6 manage (OUTPOST LAYOUT) and the catalogs: the window closed before the game's screen; a catalog given "
        .. "with the character as triggerer_player, removed after; already carried: none; the decoration one only after "
        .. "its research (its name), a raise said", function()
        local W = mg_world()
        local _, sv = mg_open(W)
        -- Manage (OUTPOST LAYOUT): the window first, then Reset and Update.
        W.ui_instance = { _clr_type = "HomeAndHarbor.OutpostManagementUI", }
        mg_frames(W, 130)
        eq("MG6 manage ready", mg_line(sv, "manage"), "[3] OUTPOST LAYOUT | opens the game's own screen | GREEN")
        W.calls = {}
        mg_click(W, sv, "manage")
        eq("MG6 the window closed first", tostring(W.window_closed_at_manage) .. " " .. W.managed, "true 1")
        eq("MG6 reset then update", mg_calls(W), "reset:OpenOutpostManagementUIAction:false,"
            .. "update:OpenOutpostManagementUIAction")
        eq("MG6 said", mg_log(), "Outpost management opened.")
        -- The game's screen gone since the status was read: the window stays, the action is not run.
        W = mg_world()
        W.ui_instance = { _clr_type = "HomeAndHarbor.OutpostManagementUI", }
        local view
        view, sv = mg_open(W)
        W.ui_instance = nil
        sv.cmd.manage.button.OnClicked()
        eq("MG6 the game's screen gone: said, the window stays", mg_log() .. " " .. W.managed .. " "
            .. tostring(view.closed == true), "OUTPOST LAYOUT: not available now. 0 false")
        -- It cannot be asked: the failure is said, not a reason.
        W.ui_instance = { _clr_type = "HomeAndHarbor.OutpostManagementUI", }
        mg_frames(W, 130)
        W.answers.ui = "raise"
        sv.cmd.manage.button.OnClicked()
        eq("MG6 the game's screen cannot be asked", mg_log() .. " " .. W.managed .. " "
            .. #logs_with(W.env, "simulated management screen failure"), "Opening outpost management failed (F3). 0 1")
        W = mg_world()
        W.ui_instance = { _clr_type = "HomeAndHarbor.OutpostManagementUI", }
        sv = select(2, mg_open(W))
        W.answers.manage = "raise"
        mg_frames(W, 130)
        sv.cmd.manage.button.OnClicked()
        eq("MG6 manage raises: said", mg_log(), "Opening outpost management failed (F3).")
        eq("MG6 manage raises: one console line", #logs_with(W.env, "simulated management failure"), 1)
        -- The catalogs.
        W = mg_world()
        sv = select(2, mg_open(W))
        mg_click(W, sv, "device")
        eq("MG6 device given", table.concat(W.spawned, ",") .. " / " .. mg_calls(W), "devicecatalog>Captain / "
            .. "addtarget:triggerer_player,reset:SpawnAction:false,update:SpawnAction,removetarget:triggerer_player")
        eq("MG6 its line", mg_log(), "Issued a device catalog to Captain (at their feet if the inventory is full).")
        eq("MG6 no target left", next(W.targets), nil)
        -- No controlled character: said, nothing issued.
        Character.Controlled = nil
        sv.cmd.decoration.button.OnClicked()
        eq("MG6 no character: said", mg_log(), "No character to issue it to.")
        eq("MG6 no character: none issued", #W.spawned, 1)
        Character.Controlled = W.captain
        -- Again in the same moment, the item still to be spawned: none.
        W.calls = {}
        sv.cmd.device.button.OnClicked()
        eq("MG6 twice in one moment: one", #W.spawned .. " " .. mg_log(), "1 One was asked for just now: no second one "
            .. "issued.")
        W.captain._items[#W.captain._items + 1] = { Prefab = { Identifier = "devicecatalog", }, }
        W.env.advance(W.env.now + mg_tab().ISSUE_SECONDS + 0.01)
        W.calls = {}
        mg_click(W, sv, "device")
        eq("MG6 already carried", mg_log() .. " / " .. mg_calls(W), "Captain already carries a device catalog: none issued. / ")
        sv.cmd.device.button.OnClicked()
        eq("MG6 carried, picked twice in one moment: not \"issued just now\"", mg_log(),
            "Captain already carries a device catalog: none issued.")
        W.answers.spawn = "raise"
        mg_click(W, sv, "decoration")
        eq("MG6 a raise", mg_log(), "Issuing a decoration catalog failed (F3). It may have been issued: check the "
            .. "inventory and the floor.")
        eq("MG6 the target removed anyway", next(W.targets), nil)
        W.answers.spawn = nil
        W.researched = false
        mg_frames(W, 130)
        eq("MG6 decoration needs its research", mg_line(sv, "decoration"), "[5] GET DECORATION CATALOG | needs Dweller "
            .. "Facilities | DIM")
        eq("MG6 never its Success or Failure", W.conversations, 0)
        W = mg_world()
        W.researched = false
        W.tech_names = {}
        sv = select(2, mg_open(W))
        eq("MG6 its name unread: needs research", mg_line(sv, "decoration"), "[5] GET DECORATION CATALOG | needs research "
            .. "| DIM")
        W.spawned = {}
        mg_click(W, sv, "decoration")
        eq("MG6 dimmed: its reason, nothing given", mg_log() .. " / " .. #W.spawned, "GET DECORATION CATALOG: needs "
            .. "research. / 0")
    end)

    run_test("MG7 keys against the hotbar: a number (row or numpad) while the tab is shown and nothing else wants the "
        .. "keys picks the command and never the hotbar; otherwise the hotbar gets it; never both, never lost; the hold "
        .. "expires by itself", function()
        local W = mg_world()
        local view, sv = mg_open(W)
        mg_frames(W, 1)
        -- One press: either the hotbar ran or the tab acted, never both, never neither.
        local function press(name)
            W.env.advance(W.env.now + mg_tab().ISSUE_SECONDS)
            mg_frames(W, 1)
            local n = mg_log_count()
            local spawned = #W.spawned
            local ran = mg_press(W, name)
            local acted = mg_log_count() > n
            return (ran and "hotbar" or "") .. (acted and "tab" or "") .. (#W.spawned > spawned and "+given" or "")
        end
        eq("MG7 D4: the tab", press("D4"), "tab+given")
        eq("MG7 NumPad4: the tab", press("NumPad4"), "tab+given")
        eq("MG7 another key: the hotbar", press("D6"), "hotbar")
        -- Key 0 (row and numpad) returns to Outpost on Manage and keeps 0 from the hotbar.
        eq("MG7 D0: back to Outpost, not hotbar", tostring(mg_press(W, "D0")) .. "/" .. view.tab, "false/outpost")
        qm_find(view.root, "qm_tab:manager").OnClicked()
        mg_frames(W, 2)
        eq("MG7 NumPad0: back to Outpost, not hotbar", tostring(mg_press(W, "NumPad0")) .. "/" .. view.tab, "false/outpost")
        qm_find(view.root, "qm_tab:manager").OnClicked()
        mg_frames(W, 2)
        GUI.KeyboardDispatcher.Subscriber = view.search
        mg_frames(W, 1)
        eq("MG7 typing in the search box: the hotbar", press("D4"), "hotbar")
        GUI.KeyboardDispatcher.Subscriber = nil
        mg_frames(W, 1)
        -- Something took the keys since the last frame published them: the hotbar, and no command, at once.
        local function taken(name, take, give_back)
            mg_frames(W, 10)
            local n = mg_log_count()
            take()
            local ran = mg_press(W, name)
            give_back()
            return (ran and "hotbar" or "") .. (mg_log_count() > n and "tab" or "")
        end
        for _, name in ipairs({ "D4", "NumPad4", }) do
            eq("MG7 the search box took the keys this very tick: " .. name, taken(name,
                function() GUI.KeyboardDispatcher.Subscriber = view.search end,
                function() GUI.KeyboardDispatcher.Subscriber = nil end), "hotbar")
            eq("MG7 a conversation opened this very tick: " .. name, taken(name,
                function() W.dialog_open = true end, function() W.dialog_open = false end), "hotbar")
        end
        mg_frames(W, 1)
        GUI.InputBlockingMenuOpen = true
        mg_frames(W, 1)
        eq("MG7 a menu: the hotbar", press("D4"), "hotbar")
        GUI.InputBlockingMenuOpen = false
        W.command_menu = true
        mg_frames(W, 1)
        eq("MG7 the command menu: the hotbar", press("D4"), "hotbar")
        W.command_menu = false
        W.dialog_open = true
        mg_frames(W, 1)
        eq("MG7 a conversation: the hotbar", press("D4"), "hotbar")
        W.dialog_open = false
        local box = GUI.MessageBox("x", "y", {})
        box.MessageBoxType = GUI.MessageBox.Type.InGame
        mg_frames(W, 1)
        eq("MG7 an in-game notice: the tab", press("D4"), "tab+given")
        box.MessageBoxType = GUI.MessageBox.Type.Default
        mg_frames(W, 1)
        eq("MG7 a message box: the hotbar", press("D4"), "hotbar")
        box.Close()
        mg_frames(W, 1)
        eq("MG7 back: the tab", press("D4"), "tab+given")
        -- A closed box stays in the list while it fades out (GUIMessageBox.Close): it covers nothing.
        W.env.open_boxes[1] = { Closed = true, MessageBoxType = GUI.MessageBox.Type.Default, }
        mg_frames(W, 1)
        eq("MG7 a closed box still in the list: the tab", press("D4"), "tab+given")
        -- The list's plain frames (the round summary): no Closed, no type; reading either raises.
        W.env.open_boxes[1] = setmetatable({}, { __index = function(_, key)
            error("cannot access field " .. tostring(key) .. " of userdata<Barotrauma.GUIFrame>", 0)
        end, })
        mg_frames(W, 1)
        eq("MG7 the round summary: the hotbar", press("D4"), "hotbar")
        eq("MG7 the round summary: no error", #logs_with(W.env, "of userdata<Barotrauma.GUIFrame>"), 0)
        W.env.open_boxes[1] = nil
        mg_frames(W, 1)
        -- The hold expires: no frame for longer than ARM_SECONDS.
        W.env.advance(W.env.now + mg_tab().ARM_SECONDS + 0.05)
        local ran = false
        W.hit.D4 = true
        W.env.call_patched("Barotrauma.CharacterInventory", "UpdateSlotInput", W.captain.Inventory, {}, function()
            ran = true
        end)
        W.hit.D4 = nil
        eq("MG7 expired: the hotbar", ran, true)
        mg_frames(W, 2)
        -- Put away: the Manifest shown, the press in the very next tick (the keys were published before the click).
        eq("MG7 armed", press("D4"), "tab+given")
        qm_find(view.root, "qm_tab:manifest").OnClicked()
        eq("MG7 left the tab since the keys were published: the hotbar", press("D4"), "hotbar")
        mg_frames(W, 2)
        eq("MG7 another tab: the hotbar", press("D4"), "hotbar")
        qm_find(view.root, "qm_tab:manager").OnClicked()
        mg_frames(W, 2)
        -- A click in the same tick, after the hotbar's turn, that leaves the tab or gives the keys away: no command.
        local n, spawned_before = mg_log_count(), #W.spawned
        mg_press(W, "D4", function() GUI.KeyboardDispatcher.Subscriber = view.search end)
        eq("MG7 the search box clicked with the press: no command", (mg_log_count() - n) .. " " .. (#W.spawned
            - spawned_before), "0 0")
        GUI.KeyboardDispatcher.Subscriber = nil
        mg_frames(W, 2)
        mg_press(W, "D4", qm_find(view.root, "qm_tab:manifest").OnClicked)
        eq("MG7 another tab clicked with the press: no command", (mg_log_count() - n) .. " " .. (#W.spawned
            - spawned_before), "0 0")
        qm_find(view.root, "qm_tab:manager").OnClicked()
        mg_frames(W, 2)
        -- The map opened with the press hides the window, which still holds the tab: no command.
        n = mg_log_count()
        mg_press(W, "D4", function() Game.GameSession.Campaign.ShowCampaignUI = true end)
        eq("MG7 the map opened with the press: no command", view.tab .. " " .. (mg_log_count() - n), "manager 0")
        Game.GameSession.Campaign.ShowCampaignUI = false
        mg_frames(W, 2)
        qm_find(view.root, "qm_tab:manager").OnClicked()
        mg_frames(W, 2)
        -- Y with the click that opens the question does not answer it.
        mg_press(W, "Y", sv.cmd.expedition.button.OnClicked)
        eq("MG7 Y with the click that asks: still asking", tostring(mg_tab().get_state().question ~= nil) .. " "
            .. W.expeditions, "true 0")
        eq("MG7 then N answers", press("N") .. " " .. mg_log(), "tab Expedition not sent.")
        -- The question: numbers kept from the hotbar and doing nothing; Y and N answer.
        mg_click(W, sv, "expedition")
        mg_frames(W, 1)
        eq("MG7 asking: a number does nothing", press("D4"), "")
        eq("MG7 asking: still asking", mg_tab().get_state().question ~= nil, true)
        -- Y and N, which a slot may be bound to, are kept from the hotbar while the question is open, and only then.
        eq("MG7 asking, a menu opened this very tick: Y answers nothing", taken("Y",
            function() GUI.InputBlockingMenuOpen = true end, function() GUI.InputBlockingMenuOpen = false end)
            .. " " .. tostring(mg_tab().get_state().question ~= nil) .. " " .. W.expeditions, "hotbar true 0")
        mg_frames(W, 1)
        eq("MG7 N: No", press("N") .. " " .. mg_log(), "tab Expedition not sent.")
        eq("MG7 N, Y with no question: the hotbar", press("N") .. press("Y"), "hotbarhotbar")
        mg_click(W, sv, "expedition")
        mg_frames(W, 1)
        eq("MG7 Y: Yes", press("Y") .. " " .. mg_log(), "tab Expedition sent: 15 Wealth paid.")
        -- After a reload: the old patch, there until the new tab is first shown, does nothing.
        local old = mg_tab()
        mg_frames(W, 1)
        W.load_addon()
        local spawned = #W.spawned
        eq("MG7 a reload: the old patch leaves the hotbar alone", tostring(mg_press(W, "D4")) .. " " .. #W.spawned,
            "true " .. spawned)
        mg_frames(W, 1)
        check("MG7 reloaded", mg_tab() ~= old)
        eq("MG7 one patch", W.env.patches["Barotrauma.CharacterInventory.UpdateSlotInput.Before"] ~= nil, true)
    end)

    run_test("MG8 the question is No on Escape, leaving the tab, closing the window, undocking, the setting going off; "
        .. "round end forgets it with the log", function()
        local function asked()
            local W = mg_world()
            local view, sv = mg_open(W)
            mg_click(W, sv, "expedition")
            eq("MG8 asking", mg_tab().get_state().question ~= nil, true)
            return W, view, sv
        end
        local function no(W)
            return tostring(mg_tab().get_state().question) .. " " .. tostring(mg_log()) .. " " .. W.expeditions
        end
        local W = asked()
        W.env.press_escape()
        eq("MG8 Escape", no(W), "nil Expedition not sent. 0")
        local view
        W, view = asked()
        eq("MG8 Escape kept the window", view.closed == true, false)
        qm_find(view.root, "qm_tab:manifest").OnClicked()
        mg_frames(W, 1)
        eq("MG8 leaving the tab", no(W), "nil Expedition not sent. 0")
        W, view = asked()
        qm_find(view.root, "qm_close").OnClicked()
        mg_frames(W, 1)
        eq("MG8 closing the window", no(W), "nil Expedition not sent. 0")
        W = asked()
        W.docked = false
        mg_frames(W, 3)
        eq("MG8 undocking", no(W), "nil Expedition not sent. 0")
        -- Yes in the very tick the tab stops being usable, by key and by click: No.
        W = asked()
        mg_frames(W, 1)
        W.docked = false
        mg_press(W, "Y")
        eq("MG8 Y as the sub undocks", no(W), "nil Expedition not sent. 0")
        local parts = { asked(), }
        W = parts[1]
        W.docked = false
        parts[3].yes.button.OnClicked()
        eq("MG8 [Y] clicked as the sub undocks", no(W), "nil Expedition not sent. 0")
        parts = { asked(), }
        W = parts[1]
        W.addon_settings.OutpostManager.Value = false
        parts[3].yes.button.OnClicked()
        eq("MG8 [Y] clicked as the setting goes off", no(W), "nil Expedition not sent. 0")
        -- A command clicked in the tick the sub undocks: not run.
        W = mg_world()
        parts = { mg_open(W), }
        W.docked = false
        parts[2].cmd.collect.button.OnClicked()
        eq("MG8 a command clicked as the sub undocks: not run", W.crew_money .. " " .. mg_log_count(), "0 0")
        W = asked()
        W.addon_settings.OutpostManager.Value = false
        mg_frames(W, 2)
        eq("MG8 the setting off", no(W), "nil Expedition not sent. 0")
        W = asked()
        W.env.hooks.roundEnd["Quartermaster.tablet.roundEnd"]()
        eq("MG8 round end: forgotten, the log too", tostring(mg_tab().get_state().question) .. " " .. mg_log_count(), "nil 0")
    end)

    run_test("MG9 the log: newest at the bottom, one line a command, kept across windows until round end", function()
        local W = mg_world()
        local view, sv = mg_open(W)
        mg_click(W, sv, "device")
        W.captain._items[#W.captain._items + 1] = { Prefab = { Identifier = "devicecatalog", }, }
        W.env.advance(W.env.now + mg_tab().ISSUE_SECONDS)
        mg_click(W, sv, "device")
        mg_click(W, sv, "collect")
        eq("MG9 one line a command", mg_log_count(), 3)
        local n = #sv.logs
        eq("MG9 newest at the bottom", sv.logs[n].text, "> Taxes collected: 1240 mk added to the crew's account.")
        eq("MG9 the one before above it", sv.logs[n - 1].text, "> Captain already carries a device catalog: none issued.")
        qm_find(view.root, "qm_close").OnClicked()
        mg_frames(W, 2)
        eq("MG9 kept when the window closes", mg_log_count(), 3)
    end)

    run_test("MG10 multiplayer: the status shows, all five commands dimmed single player only", function()
        local W = mg_world({ mp = true, })
        W.ui_instance = { _clr_type = "HomeAndHarbor.OutpostManagementUI", }
        local _, sv = mg_open(W)
        eq("MG10 the status", sv.stats[1].text:sub(1, 16), "POPULATION .. 14")
        local out = {}
        for _, key in ipairs({ "collect", "expedition", "manage", "device", "decoration", }) do
            out[#out + 1] = sv.cmd[key].right.text
        end
        eq("MG10 dimmed", table.concat(out, ","), "single player only,single player only,single player only,"
            .. "single player only,single player only")
        local asked = 0
        for _, c in ipairs(W.calls) do
            if c:find("CheckTechnologyAction", 1, true) then asked = asked + 1 end
        end
        eq("MG10 no action of the game's run, the research check included", asked .. " " .. mg_calls(W), "0 ")
        mg_click(W, sv, "collect")
        eq("MG10 picked: why, nothing run", mg_log() .. " / " .. W.crew_money, "COLLECT TAXES: single player only. / 0")
    end)

    run_test("MG11 failure: an event that cannot be built is one line and every command not available; a button after "
        .. "a reload does nothing; a tab broken in render leaves buttons and the hotbar alone", function()
        local W = mg_world()
        W.no_prefab = true
        local _, sv = mg_open(W)
        mg_frames(W, 200)
        eq("MG11 one line", #logs_with(W.env, "the outpost manager's services could not be read"), 1)
        eq("MG11 and one log line", mg_log() .. " " .. mg_log_count(), "The outpost manager's services could not be read (F3). 1")
        eq("MG11 not available", mg_line(sv, "collect"), "[1] COLLECT TAXES | not available | DIM")
        -- A button from before a reload.
        W = mg_world()
        _, sv = mg_open(W)
        local button = sv.cmd.device.button
        W.load_addon()
        button.OnClicked()
        eq("MG11 a stale button: nothing given", #W.spawned, 0)
        -- Broken in render: the old buttons and the hotbar patch do nothing.
        W = mg_world()
        local view
        view, sv = mg_open(W)
        local real_render = mg_tab().render
        mg_tab().render = function() error("simulated render failure", 0) end
        mg_frames(W, 1)
        mg_tab().render = real_render
        eq("MG11 broken", Quartermaster.tablet.is_tab_broken("manager"), true)
        eq("MG11 back on the Manifest", view.tab, "manifest")
        sv.cmd.device.button.OnClicked()
        eq("MG11 a broken tab's button: nothing", #W.spawned, 0)
        eq("MG11 the hotbar runs", mg_press(W, "D4"), true)
        eq("MG11 one console line", #logs_with(W.env, "simulated render failure"), 1)
    end)

    run_test("MG12 the window's plug-in points: show_tab shows a tab as its button does and says whether it is shown; "
        .. "close_view closes the window; top bar shows three tabs under Outpost menu, seven in fallback", function()
        local W = mg_world()
        ox_settle(W)
        local view = h.qm_tablet_view(W)
        local win = Quartermaster.tablet
        eq("MG12 show the Manager", tostring(win.show_tab(view, "manager")) .. " " .. view.tab, "true manager")
        eq("MG12 an id no tab has: the view left alone", tostring(win.show_tab(view, "nosuchtab")) .. " " .. view.tab,
            "false manager")
        -- With Outpost menu active: three tab buttons (Manifest, Item Finder, Outpost), all whole.
        W.env.settings.BuyingEnabled.Value = true
        mg_frames(W, 2)
        local set = view.tab_buttons
        local least, shown = 1, 0
        for _, part in ipairs(set.row) do
            if part.is_tab and part[1].Visible then
                shown = shown + 1
                least = math.min(least, part[1].TextBlock.TextScale)
            end
        end
        eq("MG12 three labels whole under menu", shown .. " " .. string.format("%.2f", least), "3 1.00")
        -- If the menu module breaks (fallback): seven tabs (Heal is menu_only), every label whole.
        local real_outpost_state = Quartermaster.outpost_menu.state
        Quartermaster.outpost_menu.state = function() error("simulated menu failure", 0) end
        mg_frames(W, 2)
        Quartermaster.outpost_menu.state = real_outpost_state
        least, shown = 1, 0
        for _, part in ipairs(set.row) do
            if part.is_tab and part[1].Visible then
                shown = shown + 1
                least = math.min(least, part[1].TextBlock.TextScale)
            end
        end
        eq("MG12 fallback: seven labels whole", shown .. " " .. string.format("%.2f", least), "7 1.00")
        check("MG12 Item Finder wider than Buy", set.finder.RectTransform.RelativeSize.X
            > set.buy.RectTransform.RelativeSize.X * 1.5)
        eq("MG12 the Manifest, and back", tostring(win.show_tab(view, "manifest")) .. " " .. view.tab .. " "
            .. tostring(win.show_tab(view, "manager")) .. " " .. view.tab, "true manifest true manager")
        W.addon_settings.OutpostTrade.Value = false
        mg_frames(W, 2)
        eq("MG12 a hidden tab is not shown", tostring(win.show_tab(view, "trade")) .. " " .. view.tab, "false manager")
        eq("MG12 no view", win.show_tab(nil, "manager"), false)
        win.close_view(view)
        eq("MG12 closed", view.closed, true)
        win.close_view(nil)
    end)

    run_test("MG14 a command's own failures leave the others: wrong shapes, a type or an item the game does not have, "
        .. "values that cannot be read, a sync that raises", function()
        -- The right of each command's line ("ok" for one that can be picked).
        local function notes(sv)
            local out = {}
            for _, key in ipairs({ "collect", "expedition", "manage", "device", "decoration", }) do
                local e = sv.cmd[key]
                out[#out + 1] = tostring(e.left.color) == "GREEN" and "ok" or e.right.text
            end
            return table.concat(out, ",")
        end
        local function world(edit, before)
            local W = mg_world({ edit = edit, load = false, })
            W.ui_instance = { _clr_type = "HomeAndHarbor.OutpostManagementUI", }
            if before ~= nil then before(W) end
            W.env.load_mod()
            W.load_addon()
            local view, sv = mg_open(W)
            return W, view, sv
        end
        local function shown(edit, before)
            local _, _, sv = world(edit, before)
            return notes(sv)
        end
        eq("MG14 all there", shown(), "ok,ok,ok,ok,ok")
        eq("MG14 no collect action", shown(function(x) return (x:gsub("<CollectOutpostMoneyAction[^>]*/>", "")) end),
            "not available,ok,ok,ok,ok")
        eq("MG14 no management action", shown(function(x) return (x:gsub("<OpenOutpostManagementUIAction[^>]*/>", "")) end),
            "ok,ok,not available,ok,ok")
        eq("MG14 the device catalog with two items", shown(function(x)
            return (x:gsub('itemidentifier="devicecatalog"', 'itemidentifier="othercatalog"', 1)) end),
            "ok,ok,ok,not available,ok")
        eq("MG14 a catalog for someone else", shown(function(x)
            return (x:gsub('"decorationcatalog" targetinventory="triggerer_player"',
                '"decorationcatalog" targetinventory="other"')) end), "ok,ok,ok,ok,not available")
        eq("MG14 an item the game does not have", shown(nil, function(W) W.no_item = "decorationcatalog" end),
            "ok,ok,ok,ok,not available")
        eq("MG14 the game cannot be asked for the item: the command stays", shown(nil, function()
            ItemPrefab.GetItemPrefab = function() error("simulated lookup failure", 0) end end), "ok,ok,ok,ok,ok")
        eq("MG14 no type for the walk itself: nothing read", shown(nil, function(W)
            W.missing_types["Barotrauma.BinaryOptionAction"] = true end),
            "not available,not available,not available,not available,not available")
        eq("MG14 no expedition type", shown(nil, function(W)
            W.missing_types["HomeAndHarbor.UnlockMissionToUnvisitedLocationAction"] = true end),
            "ok,not available,ok,ok,ok")
        eq("MG14 no research type", shown(nil, function(W)
            W.missing_types["HomeAndHarbor.CheckTechnologyAction"] = true end), "ok,ok,ok,ok,not available")
        -- Values that cannot be read: each command's own, once each in the console and the log.
        local W, _, sv = world(nil, function(V)
            V.answers.CheckTechnologyAction = "none"
            V.answers.ui = "raise"
        end)
        mg_frames(W, 300)
        eq("MG14 research and management unread", notes(sv), "ok,ok,cannot be read,ok,cannot be read")
        eq("MG14 each said once", #logs_with(W.env, "the outpost's research could not be read") .. "/"
            .. #logs_with(W.env, "the outpost's management could not be read") .. "/" .. mg_log_count(), "1/1/2")
        W = mg_world()
        W.order = { "food", }
        W.amounts.wealth = nil
        sv = select(2, mg_open(W))
        eq("MG14 no Wealth to read", mg_line(sv, "expedition"), "[2] SEND EXPEDITION | cannot be read | DIM")
        W = mg_world()
        W.manager = nil
        sv = select(2, mg_open(W))
        mg_frames(W, 300)
        eq("MG14 no resources at all", sv.stats[1].text:sub(-11) .. " | " .. mg_line(sv, "expedition"),
            "RESOURCES ? | [2] SEND EXPEDITION | cannot be read | DIM")
        eq("MG14 no resources at all: one log line", mg_log_count(), 1)
        -- The items' sync raises: the amounts stay, said once, tried again.
        W = mg_world()
        W.answers.sync = "raise"
        sv = select(2, mg_open(W))
        mg_frames(W, 300)
        eq("MG14 the sync raises: the amounts shown, said once", sv.stats[1].text:sub(-23) .. " | " .. mg_log() .. " | "
            .. mg_log_count() .. "/" .. #logs_with(W.env, "simulated sync failure"),
            "FOOD ............... 48 | The outpost's items could not be counted (F3): the amounts may be old. | 1/1")
        W.answers.sync = nil
        mg_frames(W, 130)
        eq("MG14 the sync tried again", W.syncs, 1)
        -- The balance unreadable after a collection.
        -- On the slowest clock (one step of the status read a frame), so the frames waited for do not depend on the computer.
        W = mg_world()
        Quartermaster.tablet.clock = slow_clock()
        sv = select(2, mg_open(W))
        mg_frames(W, 10)
        W.answers.collect = "unread"
        mg_click(W, sv, "collect")
        mg_frames(W, 10)
        eq("MG14 the balance unread after the collection", mg_log(1), "Collecting the taxes failed (F3). Some may have "
            .. "been moved: check the crew's account.")
        -- The Trade tab's file does not load: the Manager's commands all work.
        local real_dofile = dofile
        rawset(_G, "dofile", function(path)
            if path:find("trade_tab.lua", 1, true) then error("simulated load failure", 0) end
            return real_dofile(path)
        end)
        local ok, seen = pcall(shown)
        rawset(_G, "dofile", real_dofile)
        eq("MG14 Trade did not load: the others work", tostring(ok) .. " " .. tostring(seen),
            "true ok,ok,ok,ok,ok")
    end)

    run_test("MG15 the keys' own failures: no key constants, a hotbar that cannot be patched, a key check that raises: the "
        .. "hotbar works, clicks work, said once", function()
        local function off(W, sv, line)
            mg_frames(W, 100)
            local ran = mg_press(W, "D4")
            local given = #W.spawned
            mg_click(W, sv, "device")
            return tostring(ran) .. " " .. given .. " " .. #W.spawned .. " " .. #logs_with(W.env, line) .. " "
                .. mg_tab().get_state().log[1].text
        end
        local want = "true 0 1 1 The number keys may not work (F3): click the commands instead."
        local W = mg_world()
        Keys.NumPad3 = nil
        local _, sv = mg_open(W)
        eq("MG15 no key constants", off(W, sv, "the terminal number keys are off: the number keys are not readable"),
            want)
        W = mg_world()
        W.env.fail_patch = "UpdateSlotInput"
        _, sv = mg_open(W)
        W.env.fail_patch = nil
        eq("MG15 no patch", off(W, sv, "the hotbar could not be patched"), want)
        W = mg_world()
        W.answers.keys = "raise"
        _, sv = mg_open(W)
        eq("MG15 the key check raises", off(W, sv, "simulated key check failure"), want)
    end)

    run_test("MG13 the package: every qmmanager text the code reads, with its English as the fallback, and no other; the "
        .. "setting OutpostManager (bool, on) under Features; version 0.4.1 in init.lua and the filelist", function()
        local function read(path)
            local f = assert(io.open(addon_dir .. "/" .. path, "rb"))
            local text = f:read("*a")
            f:close()
            return text
        end
        local english = read("Texts/English.xml"):gsub("<!%-%-.-%-%->", "")
        local code = read("Lua/manager_tab.lua")
        local n = 0
        for tag, fallback in code:gmatch('text%(%s*"(qmmanager%.[%w]+)"%s*,%s*"([^"]*)"%s*%)') do
            n = n + 1
            local plain = tag:gsub("%.", "%%.")
            eq("MG13 text " .. tag, english:match("<" .. plain .. ">([^<]*)</" .. plain .. ">"), fallback)
        end
        local in_file = 0
        for _ in english:gmatch("<qmmanager%.[%w]+>") do in_file = in_file + 1 end
        check("MG13 the texts read", n > 45, tostring(n))
        eq("MG13 no text the code does not read", in_file, n)
        local settings = read("Config/Settings.xml")
        check("MG13 the setting", settings:find('<Setting%s+Name="OutpostManager"%s+Type="bool"%s+Value="true"') ~= nil)
        eq("MG13 under Features", english:match("OutpostManager%.DisplayCategory>([^<]*)<"), "Features")
        eq("MG13 init's version", read("Lua/Autorun/init.lua"):match('QO%.VERSION = "([^"]+)"'), "0.4.1")
        eq("MG13 the filelist's", read("filelist.xml"):match('modversion="([^"]+)"'), "0.4.1")
    end)

    run_test("MG16 the status lines worked out again only when the status changed; which resources are listed is read "
        .. "once per showing and per ResourceManager: a routine read reads amounts only, a Hidden change shows at the "
        .. "next showing, a new ResourceManager is listed afresh", function()
        local W = mg_world()
        local view, sv = mg_open(W)
        local function stats()
            local out = {}
            for _, entry in ipairs(sv.stats) do out[#out + 1] = entry.text end
            return table.concat(out, "\n")
        end
        local lines, status = sv.lines, mg_tab().get_state().status
        mg_frames(W, 60)
        eq("MG16 no read: the same status, the same lines", tostring(mg_tab().get_state().status == status) .. "/"
            .. tostring(sv.lines == lines), "true/true")
        local names, hidden = W.name_reads, W.hidden_reads
        check("MG16 the list read when shown", names > 0 and hidden > 0, names .. "/" .. hidden)
        W.amounts.food = 47
        mg_frames(W, 70)
        check("MG16 a routine read: lines worked out again", sv.lines ~= lines)
        eq("MG16 the new amount", sv.stats[1].text:sub(-23), "FOOD ............... 47")
        eq("MG16 a routine read: no name or Hidden read", (W.name_reads - names) .. "/" .. (W.hidden_reads - hidden), "0/0")
        -- Hidden now: listed until the tab is shown again.
        W.hidden.food = true
        mg_frames(W, 130)
        check("MG16 Hidden: listed until shown again", stats():find("FOOD", 1, true) ~= nil)
        qm_find(view.root, "qm_tab:manifest").OnClicked()
        mg_frames(W, 2)
        qm_find(view.root, "qm_tab:manager").OnClicked()
        mg_frames(W, 5)
        eq("MG16 Hidden: gone at the next showing", stats():find("FOOD", 1, true), nil)
        -- Another ResourceManager (a new outpost data): listed afresh at the next routine read.
        names = W.name_reads
        local old = W.manager
        W.manager = setmetatable({ SyncResourcesWithLoadedOutpostItems = old.SyncResourcesWithLoadedOutpostItems,
            TryGetResource = old.TryGetResource, }, getmetatable(old))
        mg_frames(W, 130)
        check("MG16 a new ResourceManager: listed afresh", W.name_reads > names, W.name_reads .. "/" .. names)
    end)

    run_test("MG17 the status read over frames on a slow clock: the last status shown until the new one is complete, "
        .. "new numbers within 10 frames of a command; a read in progress dropped when the tab is left, the window "
        .. "closes or the round ends", function()
        local W = mg_world()
        local view, sv = mg_open(W)
        local tab = mg_tab()
        Quartermaster.tablet.clock = slow_clock()
        local status = tab.get_state().status
        W.amounts.food = 47
        W.env.advance(W.env.now + tab.STATUS_INTERVAL)
        qm_frame(W.env)
        eq("MG17 a read in progress: the last status kept", tostring(tab.get_state().reading) .. "/"
            .. tostring(tab.get_state().status == status) .. "/" .. sv.stats[1].text:sub(-23),
            "true/true/FOOD ............... 48")
        local frames = 1
        while tab.get_state().reading and frames < 50 do
            qm_frame(W.env)
            frames = frames + 1
        end
        check("MG17 over frames", frames >= 3, tostring(frames))
        eq("MG17 complete: the new status", tostring(tab.get_state().status ~= status) .. "/"
            .. sv.stats[1].text:sub(-23), "true/FOOD ............... 47")
        -- A command: its numbers within 10 frames.
        mg_click(W, sv, "collect")
        frames = 1
        while mg_line(sv, "collect") ~= "[1] COLLECT TAXES | nothing due | DIM" and frames < 50 do
            mg_frames(W, 1)
            frames = frames + 1
        end
        check("MG17 collected: the new numbers within 10 frames", frames <= 10, tostring(frames))
        -- A command picked while a read is in progress: that read (its numbers from before) dropped at once.
        W.env.advance(W.env.now + tab.STATUS_INTERVAL)
        qm_frame(W.env)
        eq("MG17 a read in progress again", tab.get_state().reading, true)
        sv.cmd.device.button.OnClicked()
        eq("MG17 a command picked: the read dropped", tab.get_state().reading, false)
        mg_frames(W, 30)
        -- Dropped: the tab left, the window closed, the round's end.
        local function start()
            W.env.advance(W.env.now + tab.STATUS_INTERVAL)
            qm_frame(W.env)
            return tab.get_state().reading
        end
        eq("MG17 a read started", start(), true)
        status = tab.get_state().status
        qm_find(view.root, "qm_tab:manifest").OnClicked()
        qm_frame(W.env)
        eq("MG17 the tab left: dropped, the status kept", tostring(tab.get_state().reading) .. "/"
            .. tostring(tab.get_state().status == status), "false/true")
        qm_find(view.root, "qm_tab:manager").OnClicked()
        qm_frame(W.env)
        eq("MG17 shown again: a read at once", tab.get_state().reading, true)
        W.put_away(W.captain)
        qm_frame(W.env)
        eq("MG17 the window closed: dropped", tab.get_state().reading, false)
        W.captain._held = { W.tablet, }
        mg_frames(W, 3)
        if h.qm_tablet_view(W).tab ~= "manager" then
            qm_find(h.qm_tablet_view(W).root, "qm_tab:manager").OnClicked()
        end
        mg_frames(W, 30)
        eq("MG17 a read started again", start(), true)
        W.env.hooks.roundEnd["Quartermaster.tablet.roundEnd"]()
        eq("MG17 the round's end: dropped", tab.get_state().reading, false)
    end)
end
