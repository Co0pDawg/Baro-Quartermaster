-- Offline unit and integration tests for the Manifest "New" view (Quartermaster/Lua/new_items.lua, tablet.lua, buy.lua).
-- Runnable standalone:
--   lua tests/new_items.lua
--   pwsh -NoProfile -File tools/run_moonsharp.ps1 -Script tests/new_items.lua -Parts 1
-- And also run from tests/run_tests.lua, which passes its harness table h.
-- luacheck: globals Quartermaster Game Character Submarine Hook GUI ConfigService print
-- luacheck: read globals arg RawLString

local function run_suite(h)
    local run_test, check, eq = h.run_test, h.check, h.eq
    local new_env, qm_world, qm_frame, qm_think = h.new_env, h.qm_world, h.qm_frame, h.qm_think
    local qm_find, qm_block_text, qm_row_text = h.qm_find, h.qm_block_text, h.qm_row_text
    local qm_row_pids, qm_cat_states = h.qm_row_pids, h.qm_cat_states
    local qm_click_cat, qm_tablet_view, qm_tablet_logs = h.qm_click_cat, h.qm_tablet_view, h.qm_tablet_logs
    local qm_press, asked_size = h.qm_press, h.asked_size
    local make_iter, QM_COMP, QM_CAT, mod_dir = h.make_iter, h.QM_COMP, h.QM_CAT, h.mod_dir

    local function ni_logs(env, pattern)
        local n = 0
        for _, line in ipairs(env.logs) do
            if line:find("new items", 1, true) and (pattern == nil or line:find(pattern, 1, true)) then
                n = n + 1
            end
        end
        return n
    end

    -- Builds a single-player campaign world (or multiplayer / no-campaign when opts says so) with a submarine,
    -- crew, stores, SaveGame trigger, PurchaseItems trigger, and helpers to add loot or advance rounds.
    local function ni_world(opts)
        opts = opts or {}
        local env = new_env({ multiplayer = opts.multiplayer == true, })
        if opts.stored_unseen ~= nil then
            env.settings.ManifestUnseen.Value = opts.stored_unseen
        end
        if opts.manifest_new == false then
            env.settings.ManifestNew.Value = false
        end
        env.load_mod()
        local W = qm_world(env)
        W.env = env
        W.seed = opts.seed ~= nil and opts.seed or "CAMP_ALPHA"
        W.purchased = {} -- store_id -> array of PurchasedItem
        W.store_id = "store_city"

        local cm = {
            _clr_type = "Barotrauma.CargoManager",
            GetPurchasedItems = function(store_id, _create)
                local sid = type(store_id) == "table" and store_id.Value or tostring(store_id)
                local list = W.purchased[sid]
                if list == nil then return nil end
                return make_iter(list)
            end,
        }
        W.cm = cm

        if not opts.no_campaign then
            Game.GameSession.Campaign = {
                _clr_type = "Barotrauma.CampaignMode",
                Map = { _clr_type = "Barotrauma.Map", Seed = W.seed, },
                CargoManager = cm,
                ShowCampaignUI = false,
                ForceMapUI = false,
            }
        end
        Game.GameSession.IsRunning = opts.is_running ~= false

        local function pickable() return { _clr_type = QM_COMP .. "Pickable", } end
        local function quality() return { _clr_type = QM_COMP .. "Quality", } end
        local function genetic(tainted)
            return { _clr_type = QM_COMP .. "GeneticMaterial", Tainted = tainted == true, }
        end

        function W.add_sub_item(prefab, q, extra_comps)
            local comps = extra_comps or { pickable(), quality(), }
            return W.item(prefab, comps, { quality = q or 0, hull = W.hulls.cargo, })
        end

        function W.add_gene(prefab, tainted, nested_item)
            local it = W.item(prefab, { pickable(), genetic(tainted), }, { hull = W.hulls.cargo, })
            if nested_item ~= nil then
                it._contained = { nested_item, }
                nested_item.Container = it
                nested_item.ParentInventory = env.item_inventory(true, true)
            end
            return it
        end

        function W.fire_round_start()
            Game.GameSession.IsRunning = true
            Hook.Call("roundStart")
        end

        function W.fire_round_end()
            Game.GameSession.IsRunning = false
            Hook.Call("roundEnd")
        end

        -- Triggers Barotrauma.SaveUtil.SaveGame Before patch and returns whether PreventExecution was set.
        function W.save_game(is_saving_on_loading)
            local ptable = { filePath = "save.save", isSavingOnLoading = is_saving_on_loading == true, }
            local ran_orig = false
            env.call_patched("Barotrauma.SaveUtil", "SaveGame", nil, ptable, function()
                ran_orig = true
            end)
            return ran_orig, ptable.PreventExecution == true
        end

        -- Triggers Barotrauma.CargoManager.PurchaseItems (Before -> body -> After).
        -- entries: array of { pid, qty, immediate, spawn_sub (bool), crates = { { prefab, qty }, ... } }
        function W.purchase(entries, store_id, on_during)
            store_id = store_id or W.store_id
            local ptable = { storeIdentifier = store_id, itemsToPurchase = entries, removeFromCrate = false, }
            env.call_patched("Barotrauma.CargoManager", "PurchaseItems", cm, ptable, function()
                W.purchased[store_id] = W.purchased[store_id] or {}
                local list = W.purchased[store_id]
                for _, e in ipairs(entries) do
                    local imm = e.immediate == true
                    local found = nil
                    for _, pi in ipairs(list) do
                        if pi.ItemPrefabIdentifier == e.pid and pi.DeliverImmediately == imm then
                            found = pi
                            break
                        end
                    end
                    if found ~= nil then
                        found.Quantity = found.Quantity + e.qty
                    else
                        list[#list + 1] = {
                            ItemPrefabIdentifier = e.pid,
                            Quantity = e.qty,
                            DeliverImmediately = imm,
                            Delivered = imm,
                        }
                    end
                    if imm and e.prefab ~= nil then
                        for _ = 1, e.qty do
                            W.add_sub_item(e.prefab, 0)
                        end
                    end
                end
                if on_during ~= nil then on_during() end
            end)
        end

        -- Steps frames until opening count completes (or max_frames).
        function W.settle_opening(max_frames)
            for _ = 1, (max_frames or 30) do
                qm_frame(env)
                if not Quartermaster.tablet.new_items.is_counting() then break end
            end
        end

        -- Forces a fresh Manifest scan by advancing past REFRESH_INTERVAL and settling.
        function W.rescan()
            env.now = env.now + Quartermaster.tablet.REFRESH_INTERVAL + 0.1
            qm_think(env)
        end

        return W, env
    end

    -- =============================================================================================
    -- 1. Pure item keys, store serialization, escaping, gene variant round-trip, 5-campaign cap
    -- =============================================================================================

    run_test("NI1 pure store: gene variant round trip, escaping, 6th campaign eviction, corrupt store", function()
        local env = new_env({ multiplayer = false, })
        env.load_mod()
        local ni = Quartermaster.tablet.new_items

        -- Gene variant key round trip (with | and special characters in seed).
        local k_num = ni.item_key("Revolver", 3)
        local k_zero = ni.item_key("revolver", 0)
        local k_gene = ni.item_key("GeneticMaterialCrawler", "tainted|geneticmaterialmudraptor")
        local k_clean = ni.item_key("geneticmaterialmudraptor", "clean")
        eq("NI1 number key", k_num, "revolver\0n:3")
        eq("NI1 gene key", k_gene, "geneticmaterialcrawler\0s:tainted|geneticmaterialmudraptor")

        local list = {
            {
                seed = "Seed:A;1,2|3=4%5",
                unseen = { [k_num] = 2, [k_zero] = 5, [k_gene] = 1, [k_clean] = 3, },
            },
            {
                seed = "EmptyCamp",
                unseen = {},
            },
        }
        local text = ni.serialize_store(list)
        check("NI1 starts with format 1", text:sub(1, 2) == "1;", text)
        check("NI1 gene pipe escaped", text:find("tainted%7Cgeneticmaterialmudraptor=1", 1, true) ~= nil, text)

        local parsed, usable, bad = ni.parse_store(text)
        eq("NI1 parsed usable", usable, true)
        eq("NI1 parsed zero bad", bad, 0)
        eq("NI1 two campaigns", #parsed, 2)
        eq("NI1 seed round-tripped with exact case and punctuation", parsed[1].seed, "Seed:A;1,2|3=4%5")
        eq("NI1 Q3 revolver count", parsed[1].unseen[k_num], 2)
        eq("NI1 Q0 revolver count", parsed[1].unseen[k_zero], 5)
        eq("NI1 combined tainted gene count", parsed[1].unseen[k_gene], 1)
        eq("NI1 clean gene count", parsed[1].unseen[k_clean], 3)
        eq("NI1 empty campaign preserved", parsed[2].seed, "EmptyCamp")
        eq("NI1 empty campaign unseen empty", next(parsed[2].unseen), nil)

        -- Bad entries dropped while valid entries kept.
        local partial_bad = "1;CampA:revolver|n0=2,badentry,wire|n0=0,wire|x0=1,bandage|n0=3;noseparator"
        local p2, u2, bad2 = ni.parse_store(partial_bad)
        eq("NI1 partial bad still usable", u2, true)
        check("NI1 bad entries counted", bad2 >= 4, tostring(bad2))
        eq("NI1 valid campaign kept", #p2, 1)
        eq("NI1 valid entries kept", p2[1].unseen[ni.item_key("revolver", 0)], 2)
        eq("NI1 second valid entry kept", p2[1].unseen[ni.item_key("bandage", 0)], 3)

        -- Unreadable / future format: usable = false, left alone.
        local _, u_corrupt, _, ov_corrupt = ni.parse_store("not a valid store!!!")
        eq("NI1 corrupt not usable", u_corrupt, false)
        eq("NI1 corrupt not other version", ov_corrupt, false)
        local _, u_future, _, ov_future = ni.parse_store("2;CampA:revolver|n0=1")
        eq("NI1 future version not usable", u_future, false)
        eq("NI1 future version flagged", ov_future, true)
        local _, u_garbage = ni.parse_store("1garbage")
        eq("NI1 trailing garbage after format not usable", u_garbage, false)
    end)

    -- =============================================================================================
    -- 2. Opening count: frame-budgeted without window open, never colliding with tablet's pass,
    --    first use, incomplete pass retry, cl_reloadlua / missed roundStart
    -- =============================================================================================

    run_test("NI2 opening count: runs closed, never collides with tablet pass, first use shows nothing new", function()
        local W, env = ni_world({ seed = "FIRST_USE", })
        local ni = Quartermaster.tablet.new_items
        -- Put tablet away so NO window is open.
        W.put_away(W.captain)
        -- Add > 40 items so opening pass spans multiple frames (ITEMS_PER_FRAME = 40).
        for _ = 1, 55 do
            W.add_sub_item(W.P.wire, 0)
        end
        W.fire_round_start()
        eq("NI2 counting before frames", ni.is_counting(), true)
        qm_frame(env)
        eq("NI2 opening pass in flight after 1 frame with window closed", ni.is_opening_in_flight(), true)
        eq("NI2 still counting after 1 frame", ni.is_counting(), true)

        W.settle_opening(20)
        eq("NI2 opening pass completed with window closed", ni.is_counting(), false)
        eq("NI2 opening pass no longer in flight", ni.is_opening_in_flight(), false)

        -- Open window: nothing should be new on first use.
        W.hold(W.captain, W.tablet)
        qm_think(env)
        local view = qm_tablet_view(W)
        eq("NI2 revolver has no +n badge", qm_row_text(view, "revolver", "qm_new_badge"), "")
        eq("NI2 wire has no +n badge", qm_row_text(view, "wire", "qm_new_badge"), "")

        -- Verify opening count NEVER steps in a frame that also steps tablet's own pass.
        local tablet_mod = Quartermaster.tablet
        local real_step = tablet_mod.manifest.step
        local steps_in_frame = 0
        local max_steps_per_frame = 0
        tablet_mod.manifest.step = function(pass, budget)
            steps_in_frame = steps_in_frame + 1
            return real_step(pass, budget)
        end
        W.fire_round_start()
        env.now = env.now + tablet_mod.REFRESH_INTERVAL + 0.1
        for _ = 1, 30 do
            steps_in_frame = 0
            qm_frame(env)
            if steps_in_frame > max_steps_per_frame then max_steps_per_frame = steps_in_frame end
            if not ni.is_counting() and not tablet_mod.is_scanning() then break end
        end
        tablet_mod.manifest.step = real_step
        eq("NI2 at most one manifest.step per frame (never both passes in one frame)", max_steps_per_frame, 1)
        eq("NI2 opening count finished once tablet pass paused", ni.is_counting(), false)
        eq("NI2 nothing logged", #qm_tablet_logs(env) + ni_logs(env), 0)
    end)

    run_test("NI3 opening count: missed roundStart (cl_reloadlua), incomplete pass retried after pause", function()
        local W, env = ni_world({ seed = "RELOAD_TEST", })
        local ni = Quartermaster.tablet.new_items
        W.put_away(W.captain)
        -- Do NOT fire roundStart: IsRunning is true (simulating cl_reloadlua mid-round).
        eq("NI3 counting without roundStart", ni.is_counting(), true)

        -- First pass fails mid-sub scan (incomplete): baseline stays nil, retried after RETRY_INTERVAL.
        env.fail_sub_scan = true
        for _ = 1, 5 do qm_frame(env) end
        eq("NI3 incomplete pass did not set baseline", ni.is_counting(), true)
        eq("NI3 baseline still nil", (ni.get_baseline()), nil)

        -- Fix scan failure; before RETRY_INTERVAL elapses it does NOT retry.
        env.fail_sub_scan = false
        local scans_before = W.sub_scans
        env.now = env.now + ni.RETRY_INTERVAL * 0.5
        qm_frame(env)
        eq("NI3 no retry before pause expires", W.sub_scans, scans_before)
        eq("NI3 still counting before pause", ni.is_counting(), true)

        -- After pause expires, retry succeeds and establishes baseline.
        env.now = env.now + ni.RETRY_INTERVAL
        W.settle_opening(20)
        eq("NI3 retry completed and set baseline", ni.is_counting(), false)
        check("NI3 baseline populated", ni.get_baseline() ~= nil)
    end)

    -- =============================================================================================
    -- 3. Save, isSavingOnLoading, no baseline, incomplete save, quit without saving, 6th campaign,
    --    corrupt store left alone, carry-over across rounds, used old stock, hired crew
    -- =============================================================================================

    run_test("NI4 save rules: isSavingOnLoading, no baseline, incomplete save, unsaved rollback, roundEnd", function()
        local W, env = ni_world({ seed = "SAVE_CAMP", })
        local ni = Quartermaster.tablet.new_items
        W.put_away(W.captain)

        -- Save with NO baseline yet: stores nothing, leaves old value, never prevents save.
        env.settings.ManifestUnseen.Value = "1;OLD_CAMP:wire|n0=3"
        local ran1, prev1 = W.save_game(false)
        eq("NI4 save with no baseline ran original", ran1, true)
        eq("NI4 save with no baseline never set PreventExecution", prev1, false)
        eq("NI4 save with no baseline left old store untouched", env.settings.ManifestUnseen.Value, "1;OLD_CAMP:wire|n0=3")

        -- Establish baseline, then loot 2 Masterwork revolvers.
        W.fire_round_start()
        W.settle_opening(20)
        W.add_sub_item(W.P.revolver, 3)
        W.add_sub_item(W.P.revolver, 3)

        -- Save with isSavingOnLoading == true: stores nothing, leaves old value.
        local ran2, prev2 = W.save_game(true)
        eq("NI4 isSavingOnLoading ran original", ran2, true)
        eq("NI4 isSavingOnLoading never prevented save", prev2, false)
        eq("NI4 isSavingOnLoading left store untouched", env.settings.ManifestUnseen.Value, "1;OLD_CAMP:wire|n0=3")

        -- Save with incomplete count: stores nothing, leaves old value.
        env.fail_sub_scan = true
        local ran3, prev3 = W.save_game(false)
        env.fail_sub_scan = false
        eq("NI4 incomplete save ran original", ran3, true)
        eq("NI4 incomplete save never prevented save", prev3, false)
        eq("NI4 incomplete save left store untouched", env.settings.ManifestUnseen.Value, "1;OLD_CAMP:wire|n0=3")

        -- Keep baseline across roundEnd (the real save runs after EndRound!).
        W.fire_round_end()
        check("NI4 baseline kept after roundEnd", ni.get_baseline() ~= nil)
        local ran4, prev4 = W.save_game(false)
        eq("NI4 real save after roundEnd ran original", ran4, true)
        eq("NI4 real save never prevented save", prev4, false)
        check("NI4 real save stored 2 Masterwork revolvers",
            env.settings.ManifestUnseen.Value:find("SAVE_CAMP:revolver|n3=2", 1, true) ~= nil,
            env.settings.ManifestUnseen.Value)
        local saved_text = env.settings.ManifestUnseen.Value

        -- Next round starts: loot carries over! Also simulate hired crew gear + deferred purchase arriving between rounds.
        local saved_store = env.settings.ManifestUnseen.Value
        W.add_sub_item(W.P.knife, 0) -- arrived between rounds (e.g. deferred purchase or hired crew)
        W.fire_round_start()
        W.settle_opening(20)
        W.hold(W.captain, W.tablet)
        qm_think(env)
        local view = qm_tablet_view(W)
        eq("NI4 round 2: 2 Masterwork revolvers still new", qm_row_text(view, "revolver", "qm_new_badge"), "+2")
        eq("NI4 round 2: between-rounds knife is seen", qm_row_text(view, "divingknife", "qm_new_badge"), "")

        -- Loot a wire in round 2, mark revolver seen, then QUIT WITHOUT SAVING -> store never changed!
        W.add_sub_item(W.P.wire, 0)
        W.rescan()
        eq("NI4 wire shows +1 before quit", qm_row_text(view, "wire", "qm_new_badge"), "+1")
        ni.mark_all_seen(view.rendered_rows)
        qm_frame(env)
        eq("NI4 mark_all_seen did NOT write store", env.settings.ManifestUnseen.Value, saved_text)

        -- Reload after unsaved round (fresh mod load with saved_store, world back to saved state without the unsaved wire).
        local W2, env2 = ni_world({ seed = "SAVE_CAMP", stored_unseen = saved_store, })
        W2.add_sub_item(W2.P.revolver, 3)
        W2.add_sub_item(W2.P.revolver, 3)
        W2.fire_round_start()
        W2.settle_opening(20)
        qm_think(env2)
        local view2 = qm_tablet_view(W2)
        eq("NI4 reload after unsaved round: 2 revolvers still unseen", qm_row_text(view2, "revolver", "qm_new_badge"), "+2")
        eq("NI4 reload after unsaved round: wire not unseen", qm_row_text(view2, "wire", "qm_new_badge"), "")
    end)

    run_test("NI5 used old stock last round does not hide next round's loot; different campaign drops baseline", function()
        local W, env = ni_world({ seed = "STOCK_CAMP", })
        local ni = Quartermaster.tablet.new_items
        W.put_away(W.captain)
        -- Start with 2 extra wires (total 3 wires aboard: 1 from qm_world + 2 added).
        local w1 = W.add_sub_item(W.P.wire, 0)
        local w2 = W.add_sub_item(W.P.wire, 0)
        W.fire_round_start()
        W.settle_opening(20)

        -- Use up 2 wires during round 1, save (unseen = 0).
        w1.Removed = true
        w2.Removed = true
        W.fire_round_end()
        W.save_game(false)

        -- Round 2 starts with 1 wire aboard -> baseline becomes 1.
        W.fire_round_start()
        W.settle_opening(20)
        -- Loot 2 wires in round 2 -> should show +2 (not hidden by round 1's used stock!).
        W.add_sub_item(W.P.wire, 0)
        W.add_sub_item(W.P.wire, 0)
        W.hold(W.captain, W.tablet)
        qm_think(env)
        local view = qm_tablet_view(W)
        eq("NI5 round 2 looted wires show +2", qm_row_text(view, "wire", "qm_new_badge"), "+2")

        -- Switching to a different campaign seed drops the old baseline.
        Game.GameSession.Campaign.Map.Seed = "OTHER_CAMP"
        qm_frame(env)
        local _, bseed = ni.get_baseline()
        check("NI5 different campaign seed dropped old baseline", bseed ~= "STOCK_CAMP")
    end)

    run_test("NI6 6th campaign evicts oldest; corrupt store left alone and never overwritten", function()
        local W, env = ni_world({ seed = "C1", })
        local ni = Quartermaster.tablet.new_items
        W.put_away(W.captain)

        -- Save 6 distinct campaigns in order C1..C6.
        for i = 1, 6 do
            local seed = "C" .. tostring(i)
            Game.GameSession.Campaign.Map.Seed = seed
            W.fire_round_start()
            W.settle_opening(20)
            W.add_sub_item(W.P.wire, 0)
            W.save_game(false)
        end
        local camps = ni.get_campaigns()
        eq("NI6 capped at 5 campaigns", #camps, 5)
        eq("NI6 most recently saved first", camps[1].seed, "C6")
        eq("NI6 oldest surviving is C2", camps[5].seed, "C2")
        check("NI6 C1 evicted from store text", env.settings.ManifestUnseen.Value:find("C1:", 1, true) == nil,
            env.settings.ManifestUnseen.Value)

        -- Saving C3 moves C3 to the front without dropping any of the 5.
        Game.GameSession.Campaign.Map.Seed = "C3"
        W.fire_round_start()
        W.settle_opening(20)
        W.save_game(false)
        eq("NI6 re-saved C3 moved to front", ni.get_campaigns()[1].seed, "C3")
        eq("NI6 still 5 campaigns", #ni.get_campaigns(), 5)

        -- Corrupt store on load: left alone and never overwritten on save.
        local corrupt_val = "99;corrupt_future_format"
        local Wc, envc = ni_world({ seed = "CORRUPT_CAMP", stored_unseen = corrupt_val, })
        Wc.put_away(Wc.captain)
        Wc.fire_round_start()
        Wc.settle_opening(20)
        Wc.add_sub_item(Wc.P.wire, 0)
        Wc.save_game(false)
        eq("NI6 corrupt store untouched after save", envc.settings.ManifestUnseen.Value, corrupt_val)
        check("NI6 corrupt store logged once", ni_logs(envc, "another version") == 1)
    end)

    -- =============================================================================================
    -- 4. Purchases: vanilla immediate, deferred, purchase during opening count, buy.lua crate credit
    -- =============================================================================================

    run_test("NI7 purchases: immediate credited once, deferred ignored, purchase restarts opening pass, buy.lua crates", function()
        local W, env = ni_world({ seed = "BUY_CAMP", })
        local ni = Quartermaster.tablet.new_items
        W.fire_round_start()
        W.settle_opening(20)
        qm_think(env)
        local view = qm_tablet_view(W)

        -- Immediate purchase of 3 wires (vanilla store or buy.lua): baseline rises by 3 -> 0 new!
        W.purchase({ { pid = "wire", prefab = W.P.wire, qty = 3, immediate = true, }, })
        W.rescan()
        eq("NI7 immediate bought wires not new", qm_row_text(view, "wire", "qm_new_badge"), "")

        -- Loot 1 more wire afterwards -> shows +1 (not +4!).
        W.add_sub_item(W.P.wire, 0)
        W.rescan()
        eq("NI7 looted wire after purchase shows +1", qm_row_text(view, "wire", "qm_new_badge"), "+1")

        -- Deferred purchase (DeliverImmediately = false): does not change baseline now.
        local base_before = (ni.get_baseline())[ni.item_key("divingknife", 0)] or 0
        W.purchase({ { pid = "divingknife", prefab = W.P.knife, qty = 2, immediate = false, }, })
        eq("NI7 deferred purchase did not alter baseline",
            (ni.get_baseline())[ni.item_key("divingknife", 0)] or 0, base_before)

        -- buy.lua cargo redirect crate credit: exercise buy.lua's real DeliverItemsToCharacter patch calling
        -- CargoManager.DeliverItemsToSub returning 1 new toolbox crate + 2 bought knives (as a CLR iterator).
        -- PurchaseItems credits the 2 knives; buy.lua credits ONLY the 1 new crate (never double-credits knives!).
        local buy_mod = Quartermaster.buy_tab.buy
        local crate_item = W.add_sub_item(W.P.toolbox, 0)
        local real_deliver_sub = env.statics["Barotrauma.CargoManager"].DeliverItemsToSub
        env.statics["Barotrauma.CargoManager"].DeliverItemsToSub = function(items_to_spawn)
            local spawned = { crate_item, }
            for _, pi in ipairs(items_to_spawn) do
                pi.Delivered = true
                for _ = 1, pi.Quantity do
                    spawned[#spawned + 1] = W.add_sub_item(W.P.knife, 0)
                end
            end
            return make_iter(spawned)
        end
        -- Trigger buy.lua's real cargo redirect via buy.buy() or PurchaseItems + DeliverItemsToCharacter.
        -- Configure a Buy context so buy.buy() executes buy_part with plan.redirect = true!
        env.level.IsLoadedFriendlyOutpost = true
        env.level.Loaded = { StartOutpost = { ID = 9001, }, }
        Submarine.MainSub.GetConnectedSubs = function() return { { ID = 9001, }, } end
        local store_info = {
            _clr_type = "Barotrauma.Location+StoreInfo",
            Identifier = W.store_id,
            DisplayName = RawLString("City store"),
            Stock = make_iter({ { ItemPrefab = W.P.knife, ItemPrefabIdentifier = "divingknife", Quantity = 5, }, }),
            Location = { Faction = nil, SecondaryFaction = nil, },
            GetMerchantOrLocationFactionIdentifier = function() return "" end,
            GetAdjustedItemBuyPrice = function() return 10 end,
        }
        W.P.knife.CanBeBoughtFrom = function() return true, { MinReputation = {}, } end
        W.P.knife.CanCharacterBuy = function() return true end
        Game.GameSession.Campaign.Map.CurrentLocation = {
            _clr_type = "Barotrauma.Location",
            Stores = { [W.store_id] = store_info, },
        }
        Game.GameSession.Campaign.GetBalance = function() return 1000 end
        W.cm.GetPurchasedItemCount = function(info, prefab)
            local sid = type(info) == "table" and info.Identifier or tostring(info)
            local total = 0
            for _, pi in ipairs(W.purchased[sid] or {}) do
                if pi.ItemPrefabIdentifier == prefab.Identifier then total = total + pi.Quantity end
            end
            return total
        end
        W.cm.GetBuyCrateItem = function() return nil end
        W.cm.PurchaseItems = function(sid, items_list, remove_from_crate)
            local ptable = { storeIdentifier = sid, itemsToPurchase = items_list, removeFromCrate = remove_from_crate, }
            env.call_patched("Barotrauma.CargoManager", "PurchaseItems", W.cm, ptable, function()
                W.purchased[sid] = W.purchased[sid] or {}
                local list = W.purchased[sid]
                local imm_items = {}
                for _, pi in ipairs(items_list) do
                    local pid = tostring(pi.ItemPrefabIdentifier)
                    local imm = pi.DeliverImmediately == true
                    local found = nil
                    for _, existing in ipairs(list) do
                        if existing.ItemPrefabIdentifier == pid and existing.DeliverImmediately == imm then
                            found = existing
                            break
                        end
                    end
                    if found ~= nil then
                        found.Quantity = found.Quantity + pi.Quantity
                    else
                        list[#list + 1] = { ItemPrefabIdentifier = pid, Quantity = pi.Quantity,
                            DeliverImmediately = imm, Delivered = imm, }
                    end
                    if imm then imm_items[#imm_items + 1] = pi end
                end
                if #imm_items > 0 then
                    env.call_patched("Barotrauma.CargoManager", "DeliverItemsToCharacter", nil,
                        { itemsToSpawn = make_iter(imm_items), character = Character.Controlled, cargoManager = W.cm, },
                        function() end)
                end
            end)
        end
        local line_key = buy_mod.line_key("divingknife", W.store_id)
        local buy_lines = {
            [line_key] = { key = line_key, pid = "divingknife", prefab = W.P.knife, store = W.store_id,
                store_name = "City store", available = 5, price = 10, rep = nil, },
        }
        local summary = buy_mod.buy({ [line_key] = 2, }, buy_lines, false, "Cargo",
            { count = 2, total = 20, where = "cargo", })
        env.statics["Barotrauma.CargoManager"].DeliverItemsToSub = real_deliver_sub
        eq("NI7 buy.lua cargo purchase succeeded", summary.count, 2)
        eq("NI7 buy.lua went to cargo", summary.went.cargo, true)
        W.rescan()
        eq("NI7 cargo redirect bought knives not new", qm_row_text(view, "divingknife", "qm_new_badge"), "")
        eq("NI7 cargo redirect spawned crate not new", qm_row_text(view, "toolbox", "qm_new_badge"), "")
        -- Loot 1 more knife to prove knives were NOT double-credited!
        W.add_sub_item(W.P.knife, 0)
        W.rescan()
        eq("NI7 1 looted knife after cargo buy shows +1 (not double-credited)",
            qm_row_text(view, "divingknife", "qm_new_badge"), "+1")

        -- Purchase during an in-flight opening count restarts the opening count instead of crediting nil.
        W.put_away(W.captain)
        for _ = 1, 55 do W.add_sub_item(W.P.round, 0) end
        W.fire_round_start()
        qm_frame(env)
        eq("NI7 opening count in flight", ni.is_opening_in_flight(), true)
        W.purchase({ { pid = "weldingtool", prefab = W.P.welder, qty = 2, immediate = true, }, })
        eq("NI7 purchase during opening count restarted opening pass", ni.is_opening_in_flight(), false)
        eq("NI7 still counting until restarted pass finishes", ni.is_counting(), true)
        W.settle_opening(25)
        eq("NI7 restarted opening pass completed", ni.is_counting(), false)
        W.hold(W.captain, W.tablet)
        qm_think(env)
        view = qm_tablet_view(W)
        eq("NI7 items bought during opening count are seen", qm_row_text(view, "weldingtool", "qm_new_badge"), "")
    end)

    -- =============================================================================================
    -- 5. UI: New switch, filter in walk (per window), 0 rows excluded, search/categories/pins/expand,
    --    Mark all seen (3s Sure?), per-item Mark seen (no row.sig change), +n layout, places,
    --    setting off, multiplayer, outside campaign, empty & counting states, English.xml texts
    -- =============================================================================================

    run_test("NI8 UI: New view, +n badges, 0 rows excluded, categories agree, per-item & Mark all seen (3s Sure?)", function()
        local W, env = ni_world({ seed = "UI_CAMP", })
        local prefs = Quartermaster.tablet.item_prefs
        W.fire_round_start()
        W.settle_opening(20)

        -- Pin a missing item (0 row) and give another a desired amount (0 row) to prove 0 rows never show in New.
        local missing_p = W.prefab("fuelrod", "Fuel Rod", QM_CAT.Fuel)
        env.prefabs_by_id["fuelrod"] = missing_p
        prefs.toggle_pin("fuelrod")
        local desired_p = W.prefab("bandage", "Bandage", QM_CAT.Medical)
        env.prefabs_by_id["bandage"] = desired_p
        prefs.set_amount("bandage", 5)

        -- Pin revolver too so we verify pinned order stays inside New view.
        prefs.toggle_pin("revolver")

        -- Loot 2 revolvers (Weapon) and 1 wire (Electrical), plus 1 tainted combined gene (Alien).
        local gene_mud = W.prefab("geneticmaterialmudraptor", "Genetic Material (Mudraptor)", QM_CAT.Alien)
        local gene_craw = W.prefab("geneticmaterialcrawler", "Genetic Material (Crawler)", QM_CAT.Alien)
        W.add_sub_item(W.P.revolver, 3)
        W.add_sub_item(W.P.revolver, 0)
        W.add_sub_item(W.P.wire, 0)
        W.add_gene(gene_craw, true, W.item(gene_mud, { { _clr_type = QM_COMP .. "Pickable", },
            { _clr_type = QM_COMP .. "GeneticMaterial", Tainted = false, }, }))

        W.rescan()
        local view = qm_tablet_view(W)

        -- Normal view shows +n badges beside total on looted rows, empty on unchanged rows.
        eq("NI8 revolver shows +2 in normal view", qm_row_text(view, "revolver", "qm_new_badge"), "+2")
        eq("NI8 wire shows +1 in normal view", qm_row_text(view, "wire", "qm_new_badge"), "+1")
        eq("NI8 crawler gene shows +1 in normal view", qm_row_text(view, "geneticmaterialcrawler", "qm_new_badge"), "+1")
        eq("NI8 knife shows empty badge", qm_row_text(view, "divingknife", "qm_new_badge"), "")
        eq("NI8 0 row fuelrod present in normal view", qm_find(view.list.Content, "qm_row:fuelrod") ~= nil, true)

        -- Verify row column layout: +n takes width from split without shrinking total, readable at 1280x720 & 1920x1080.
        local r_row = qm_find(view.list.Content, "qm_row:revolver")
        local r_layout = r_row._children[1]
        local r_width = r_layout.RectTransform.NonScaledSize.X
        eq("NI8 total keeps 0.11", r_row.FindChild("qm_total", true).RectTransform.NonScaledSize.X,
            math.floor(r_width * 0.11))
        eq("NI8 badge takes 0.08", r_row.FindChild("qm_new_badge", true).RectTransform.NonScaledSize.X,
            math.floor(r_width * 0.08))
        eq("NI8 split reduced to 0.21", r_row.FindChild("qm_split", true).RectTransform.NonScaledSize.X,
            math.floor(r_width * 0.21))
        -- At 1280x720 (406 px row, 6 px/char) and 1920x1080 (619 px row, 7 px/char), +99 fits 0.08 without cutting total.
        check("NI8 badge fits +99 at 1280x720", math.floor(406 * Quartermaster.tablet.NEW_BADGE_WIDTH) >= 18)
        check("NI8 badge fits +999 at 1920x1080", math.floor(619 * Quartermaster.tablet.NEW_BADGE_WIDTH) >= 28)

        -- New button exists right of search box; Mark all seen hidden while New is off.
        local new_btn = qm_find(view.root, "qm_new")
        local mark_all_btn = qm_find(view.root, "qm_mark_all")
        check("NI8 New button present", new_btn ~= nil and new_btn.Visible == true)
        check("NI8 Mark all seen hidden while New off", mark_all_btn ~= nil and mark_all_btn.Visible == false)

        -- Click New: only rows with new > 0 listed; 0 rows excluded; pinned revolver comes first!
        new_btn.OnClicked()
        qm_frame(env)
        eq("NI8 New view lists only new rows, pinned first", qm_row_pids(view),
            "revolver,geneticmaterialcrawler,wire")
        check("NI8 Locate button present on rows in New view",
            qm_find(view.list.Content, "qm_row:revolver").FindChild("qm_locate", true) ~= nil)
        eq("NI8 0 row fuelrod absent in New view", qm_find(view.list.Content, "qm_row:fuelrod"), nil)
        eq("NI8 0 row bandage absent in New view", qm_find(view.list.Content, "qm_row:bandage"), nil)
        check("NI8 Mark all seen visible while New on", mark_all_btn.Visible == true)
        eq("NI8 Mark all seen label", mark_all_btn.Text.Value, "Mark all seen")

        -- Category buttons agree with the filtered New list: All, Weapon, Electrical, Alien enabled; others disabled.
        local enabled_cats = qm_cat_states(view)
        eq("NI8 enabled categories in New match filtered rows", enabled_cats, "All,Weapon,Electrical,Alien")

        -- Category filter inside New view works.
        qm_click_cat(env, view, "Weapon")
        qm_frame(env)
        eq("NI8 Weapon category in New shows only revolver", qm_row_pids(view), "revolver")
        qm_click_cat(env, view, "Weapon")
        qm_frame(env)

        -- Search inside New view works.
        view.search.Text = "wir"
        qm_frame(env)
        eq("NI8 search inside New shows only wire", qm_row_pids(view), "wire")
        view.search.Text = ""
        qm_frame(env)

        -- Expanding a row with new > 0 has first line `n new` with `Mark seen` button above Desired amount and holders.
        qm_find(view.list.Content, "qm_row:revolver").OnClicked()
        qm_frame(env)
        local content_children = view.list.Content._children
        local rev_idx = nil
        for i, c in ipairs(content_children) do
            if c.UserData == "qm_row:revolver" then rev_idx = i break end
        end
        check("NI8 revolver found in list", rev_idx ~= nil)
        eq("NI8 first line under expanded row is qm_new_line", content_children[rev_idx + 1].UserData, "qm_new_line:revolver")
        eq("NI8 second line is qm_amount_line", content_children[rev_idx + 2].UserData, "qm_amount_line:revolver")
        eq("NI8 new line text says 2 new", qm_block_text(content_children[rev_idx + 1].FindChild("qm_new_label", true)), "2 new")
        local mark_seen_btn = content_children[rev_idx + 1].FindChild("qm_mark_seen", true)
        check("NI8 Mark seen button present", mark_seen_btn ~= nil)

        -- Click Mark seen on revolver: clears revolver only (no row.sig change), leaves wire & gene new!
        mark_seen_btn.OnClicked()
        qm_frame(env)
        eq("NI8 after per-item Mark seen, revolver leaves New view", qm_row_pids(view), "geneticmaterialcrawler,wire")
        -- Turn New off briefly: revolver still there with NO +n badge and NO qm_new_line (updated outside row.sig!).
        new_btn.OnClicked()
        qm_frame(env)
        eq("NI8 revolver badge cleared outside row.sig", qm_row_text(view, "revolver", "qm_new_badge"), "")
        eq("NI8 revolver qm_new_line gone", qm_find(view.list.Content, "qm_new_line:revolver"), nil)
        -- Turn New back on.
        new_btn.OnClicked()
        qm_frame(env)

        -- Mark all seen: first click -> "Sure?" for 3 seconds; after 3 seconds reverts without clearing!
        mark_all_btn.OnClicked()
        eq("NI8 first click changes label to Sure?", mark_all_btn.Text.Value, "Sure?")
        eq("NI8 first click did not clear yet", qm_row_pids(view), "geneticmaterialcrawler,wire")
        env.now = env.now + 3.1
        qm_frame(env)
        eq("NI8 after 3s label reverts to Mark all seen", mark_all_btn.Text.Value, "Mark all seen")
        eq("NI8 rows still new after revert", qm_row_pids(view), "geneticmaterialcrawler,wire")

        -- Mark all seen while a search filter is active AND a newer item exists in sub (not scanned yet):
        -- clears ALL shown rows (whatever the search/category), NOT the unscanned item!
        view.search.Text = "wir"
        qm_frame(env)
        W.add_sub_item(W.P.knife, 0) -- looted after last scan, NOT in view.rendered_rows yet!
        mark_all_btn.OnClicked()
        eq("NI8 armed Sure? again", mark_all_btn.Text.Value, "Sure?")
        env.now = env.now + 1.0 -- within 3 seconds
        mark_all_btn.OnClicked()
        qm_frame(env)
        eq("NI8 confirmed: label back to Mark all seen", mark_all_btn.Text.Value, "Mark all seen")
        view.search.Text = ""
        qm_frame(env)
        -- Both wire and crawler gene were marked seen despite the "wir" search!
        local empty_block = qm_find(view.list.Content, "qm_new_empty")
        check("NI8 empty New view placeholder shown", empty_block ~= nil)
        eq("NI8 empty New view message", qm_block_text(empty_block),
            "Nothing new since you last marked everything seen.")
        -- Now rescan: the knife that was NOT shown yet when Mark all seen was clicked appears as +1!
        W.rescan()
        eq("NI8 unscanned knife was not swallowed by Mark all seen", qm_row_pids(view), "divingknife")
        eq("NI8 unscanned knife shows +1", qm_row_text(view, "divingknife", "qm_new_badge"), "+1")

        -- Empty New view while opening count is running shows the existing counting text.
        W.fire_round_start()
        qm_frame(env)
        local scan_block = qm_find(view.list.Content, "qm_scanning")
        check("NI8 opening count running shows Counting...", scan_block ~= nil)
        eq("NI8 counting text", qm_block_text(scan_block), "Counting...")
        W.settle_opening(25)
        qm_frame(env)
        eq("NI8 after opening count finishes, empty New text returns",
            qm_find(view.list.Content, "qm_new_empty") ~= nil, true)
        eq("NI8 nothing logged", #qm_tablet_logs(env) + ni_logs(env), 0)
    end)

    run_test("NI9 UI: per-window New filter, places (Outpost hides New/+n), search row widths, setting off, MP & non-campaign",
        function()
        local W, env = ni_world({ seed = "PLACE_CAMP", })
        W.fire_round_start()
        W.settle_opening(20)
        W.add_sub_item(W.P.wire, 0)

        -- Add an Outpost place to test unified search-row layout and place switching.
        local outpost_ok = false
        local outpost_knife = env.new_item(W.P.knife, { quality = 0,
            components = { { _clr_type = QM_COMP .. "Pickable", }, }, })
        outpost_knife.CurrentHull = W.hulls.cargo
        outpost_knife.Name = "Diving Knife"
        outpost_knife._owner = outpost_knife
        local outpost_sub = {
            TeamID = "FriendlyNPC",
            GetItems = function() return make_iter({ outpost_knife, }) end,
        }
        Quartermaster.tablet.add_place({
            id = "outpost",
            label = function() return "Outpost" end,
            state = function() return outpost_ok and "ok" or "hidden" end,
            sub = function() return outpost_sub end,
        })

        W.rescan()
        local view = qm_tablet_view(W)
        local new_btn = qm_find(view.root, "qm_new")
        local mark_btn = qm_find(view.root, "qm_mark_all")
        local function near(name, got, want)
            check(name, math.abs((got or 0) - want) < 1e-9, "got " .. tostring(got) .. ", want " .. tostring(want))
        end

        -- Case 1: no places, New off -> search = 1 - 0.11 = 0.89
        near("NI9 no places, New off: search width", asked_size(view.search).X,
            1.0 - Quartermaster.tablet.NEW_BUTTON_WIDTH)

        -- Case 2: no places, New on -> search = 1 - 0.11 - 0.21 = 0.68
        new_btn.OnClicked()
        qm_frame(env)
        near("NI9 no places, New on: search width", asked_size(view.search).X,
            1.0 - (Quartermaster.tablet.NEW_BUTTON_WIDTH + Quartermaster.tablet.MARK_ALL_WIDTH))
        eq("NI9 New view shows only wire", qm_row_pids(view), "wire")

        -- Case 3: places shown (Submarine | Outpost), New on -> all 4 buttons visible, search resized cleanly.
        outpost_ok = true
        qm_frame(env)
        local sub_b = qm_find(view.root, "qm_place:sub")
        local out_b = qm_find(view.root, "qm_place:outpost")
        check("NI9 places + New on: all buttons visible",
            new_btn.Visible and mark_btn.Visible and sub_b.Visible and out_b.Visible)
        near("NI9 places + New on: search width", asked_size(view.search).X,
            math.max(0.20, 1.0 - (Quartermaster.tablet.NEW_BUTTON_WIDTH + Quartermaster.tablet.MARK_ALL_WIDTH
                + 2 * Quartermaster.tablet.PLACE_BUTTON_WIDTH)))

        -- Switch to Outpost place: New, Mark all seen, and +n hidden; full list shows; search width = PLACE_SEARCH_WIDTH!
        mark_btn.OnClicked()
        eq("NI9 Mark all seen armed", mark_btn.Text.Value, "Sure?")
        out_b.OnClicked()
        qm_think(env)
        eq("NI9 on Outpost: New hidden", new_btn.Visible, false)
        eq("NI9 on Outpost: Mark all seen hidden", mark_btn.Visible, false)
        eq("NI9 on Outpost: search width is PLACE_SEARCH_WIDTH", asked_size(view.search).X,
            Quartermaster.tablet.PLACE_SEARCH_WIDTH)
        eq("NI9 on Outpost: full outpost list shows", qm_row_pids(view), "divingknife")
        eq("NI9 on Outpost: no qm_new_badge column", qm_find(view.list.Content, "qm_new_badge"), nil)

        -- Back to Submarine: New button & filter return!
        sub_b.OnClicked()
        qm_think(env)
        eq("NI9 back on Submarine: New visible", new_btn.Visible, true)
        eq("NI9 back on Submarine: Mark all seen no longer armed", mark_btn.Text.Value, "Mark all seen")
        eq("NI9 back on Submarine: New view still filters to wire", qm_row_pids(view), "wire")

        -- Per-window independence: open a second window (hotkey) while held tablet has New on; hotkey starts with New off!
        W.put_away(W.captain)
        qm_frame(env)
        env.settings.HotkeyEnabled.Value = true
        qm_press(env)
        qm_think(env)
        local hv = Quartermaster.tablet.get_hotkey_view()
        check("NI9 hotkey window opened with New off (full list)", qm_row_pids(hv):find("revolver", 1, true) ~= nil)
        eq("NI9 hotkey window shows +1 on wire in full list", qm_row_text(hv, "wire", "qm_new_badge"), "+1")

        -- Setting ManifestNew off live: no buttons, no +n, no counts, no store writes!
        env.settings.ManifestNew.Value = false
        qm_frame(env)
        eq("NI9 setting off: New button hidden", qm_find(hv.root, "qm_new").Visible, false)
        eq("NI9 setting off: no qm_new_badge", qm_find(hv.list.Content, "qm_new_badge"), nil)
        local store_before = env.settings.ManifestUnseen.Value
        W.save_game(false)
        eq("NI9 setting off: save writes nothing", env.settings.ManifestUnseen.Value, store_before)

        -- Multiplayer: inert and hidden (no New button, no +n, no opening count, no store writes).
        local Wmp, envmp = ni_world({ multiplayer = true, seed = "MP_CAMP", })
        Wmp.fire_round_start()
        for _ = 1, 10 do qm_frame(envmp) end
        eq("NI9 MP: no baseline established", (Quartermaster.tablet.new_items.get_baseline()), nil)
        eq("NI9 MP: is_available false", Quartermaster.tablet.new_items.is_available(), false)
        qm_think(envmp)
        local mp_view = qm_tablet_view(Wmp)
        eq("NI9 MP: no New button", qm_find(mp_view.root, "qm_new"), nil)
        eq("NI9 MP: no qm_new_badge", qm_find(mp_view.list.Content, "qm_new_badge"), nil)

        -- Outside a campaign (no Campaign): inert and hidden.
        local Wnc, envnc = ni_world({ no_campaign = true, })
        Wnc.fire_round_start()
        for _ = 1, 10 do qm_frame(envnc) end
        eq("NI9 no campaign: is_available false", Quartermaster.tablet.new_items.is_available(), false)
        qm_think(envnc)
        local nc_view = qm_tablet_view(Wnc)
        eq("NI9 no campaign: no New button", qm_find(nc_view.root, "qm_new"), nil)
    end)

    -- =============================================================================================
    -- 6. Home (set_home): nothing brought aboard at the own outpost is new; marking and round changes
    -- =============================================================================================

    -- A world in a round with the opening count done and no window open; W.at_home answers the predicate.
    local function home_world(seed, at_home, stored)
        local W, env = ni_world({ seed = seed, stored_unseen = stored, })
        local ni = Quartermaster.tablet.new_items
        W.put_away(W.captain)
        W.at_home, W.asked = at_home == true, 0
        ni.set_home(function()
            W.asked = W.asked + 1
            if W.raise then error("simulated home failure", 0) end
            return W.at_home
        end)
        function W.new(pid, q)
            -- The rows as the Manifest would show them now, counted apart from the module's own passes.
            local manifest = Quartermaster.tablet.manifest
            local pass = manifest.new_pass(function(_, fn) return fn() end, {}, nil)
            manifest.step(pass, math.huge)
            local n = 0
            for i = 1, pass.record_count or #pass.records do
                local rec = pass.records[i]
                if rec ~= nil and string.lower(tostring(rec.pid)) == pid and ni.record_variant(rec) == (q or 0) then
                    n = n + 1
                end
            end
            return ni.row_new({ pid = pid, total = n, by_variant = { [q or 0] = n, }, })
        end
        -- Seconds of frames, a tenth each.
        function W.pass_time(seconds)
            for _ = 1, math.floor(seconds * 10 + 0.5) do
                env.now = env.now + 0.1
                qm_frame(env)
            end
        end
        function W.set_at_home(on)
            W.at_home = on
            W.pass_time(2)
        end
        function W.stored(entry)
            return env.settings.ManifestUnseen.Value:find(entry, 1, true) ~= nil
        end
        W.fire_round_start()
        W.settle_opening(20)
        qm_frame(env)
        return W, env, ni
    end

    run_test("NI11 home: arriving freezes the new amounts, goods brought in are never new, leaving makes them seen, and "
        .. "loot after that is new", function()
        local W, env, ni = home_world("HOME_A")
        local ribs = W.prefab("hammerheadribs", "Hammerhead Ribs", QM_CAT.Misc)
        local loot = { W.add_sub_item(ribs, 0), W.add_sub_item(ribs, 0), }
        local function send_away(n, gone)
            for i, it in ipairs(loot) do
                if i <= n then it.Removed = gone end
            end
        end
        eq("NI11 looted before arriving", W.new("hammerheadribs"), 2)
        eq("NI11 away: not frozen", ni.get_frozen(), nil)
        W.set_at_home(true)
        check("NI11 home: frozen", ni.get_frozen() ~= nil)
        eq("NI11 home: the loot is still new", W.new("hammerheadribs"), 2)
        for _ = 1, 3 do W.add_sub_item(W.P.wire, 0) end
        W.add_sub_item(ribs, 0)
        W.pass_time(3)
        eq("NI11 brought in: wires not new", W.new("wire"), 0)
        eq("NI11 brought in: ribs stay at 2", W.new("hammerheadribs"), 2)
        -- New loot sent to the outpost and back: it falls, and comes back to what it was, never above.
        send_away(2, true)
        eq("NI11 loot sent away: 1 aboard, 1 new", W.new("hammerheadribs"), 1)
        send_away(2, false)
        eq("NI11 loot brought back: 2, never above", W.new("hammerheadribs"), 2)
        -- A purchase at home.
        W.purchase({ { pid = "wire", prefab = W.P.wire, qty = 2, immediate = true, }, })
        eq("NI11 bought at home: not new", W.new("wire"), 0)
        W.set_at_home(false)
        eq("NI11 left: no longer frozen", ni.get_frozen(), nil)
        eq("NI11 left: the loot is still new", W.new("hammerheadribs"), 2)
        eq("NI11 left: what was brought in is seen", W.new("wire"), 0)
        W.add_sub_item(W.P.wire, 0)
        eq("NI11 loot after leaving is new", W.new("wire"), 1)
        eq("NI11 nothing logged", ni_logs(env), 0)
        -- Left with the loot at the outpost, fetched on the next visit: not new.
        W.set_at_home(true)
        send_away(2, true)
        W.set_at_home(false)
        W.set_at_home(true)
        send_away(2, false)
        eq("NI11 fetched on a later visit: only the one that stayed aboard is new", W.new("hammerheadribs"), 1)
    end)

    run_test("NI12 home: the predicate is asked about once a second in a round; frames between it and a settled home "
        .. "start no count; raising is logged once and means away; without one nothing changes", function()
        local W, env, ni = home_world("HOME_B")
        local scans = W.sub_scans
        W.asked = 0
        W.pass_time(5)
        check("NI12 asked once a second", W.asked >= 4 and W.asked <= 6, tostring(W.asked))
        eq("NI12 away: no count", W.sub_scans, scans)
        W.set_at_home(true)
        eq("NI12 arriving: one count", W.sub_scans, scans + 1)
        W.pass_time(5)
        eq("NI12 at home: no more", W.sub_scans, scans + 1)
        W.raise = true
        W.pass_time(3)
        eq("NI12 raising: away", ni.get_frozen(), nil)
        eq("NI12 raising: logged once", ni_logs(env, "simulated home failure"), 1)
        W.raise = false
        -- The switch off: never asked.
        env.settings.ManifestNew.Value = false
        W.asked = 0
        W.pass_time(3)
        eq("NI12 switch off: not asked", W.asked, 0)
        env.settings.ManifestNew.Value = true
        -- No add-on.
        ni.set_home(nil)
        W.pass_time(3)
        eq("NI12 no predicate: never frozen", ni.get_frozen(), nil)
        W.add_sub_item(W.P.wire, 0)
        eq("NI12 no predicate: a gain is new", W.new("wire"), 1)
    end)

    run_test("NI13 home: a save stores what is frozen, at most what is aboard, before and after each count", function()
        local W, _, ni = home_world("HOME_C")
        local ribs = W.prefab("hammerheadribs", "Hammerhead Ribs", QM_CAT.Misc)
        local loot = { W.add_sub_item(ribs, 0), W.add_sub_item(ribs, 0), }
        local function send_away(n, gone)
            for i, it in ipairs(loot) do
                if i <= n then it.Removed = gone end
            end
        end
        -- Home, the arrival not noticed yet: the voyage's amounts.
        W.at_home = true
        W.save_game(false)
        check("NI13 before the arrival's count: 2 ribs", W.stored("HOME_C:hammerheadribs|n0=2"))
        W.set_at_home(true)
        for _ = 1, 3 do W.add_sub_item(W.P.wire, 0) end
        W.save_game(false)
        check("NI13 home: the loot, no wires", W.stored("HOME_C:hammerheadribs|n0=2") and not W.stored("wire"))
        send_away(1, true)
        W.save_game(false)
        check("NI13 home: one sent away", W.stored("HOME_C:hammerheadribs|n0=1"))
        -- Left, the departure not noticed yet; then its round ended and saved, with the level gone.
        W.at_home = false
        W.save_game(false)
        check("NI13 before the departure's count: the same", W.stored("HOME_C:hammerheadribs|n0=1") and not W.stored("wire"))
        W.fire_round_end()
        W.pass_time(3)
        check("NI13 between rounds: still frozen", ni.get_frozen() ~= nil)
        W.save_game(false)
        check("NI13 the save after the round's end: the same", W.stored("HOME_C:hammerheadribs|n0=1") and not W.stored("wire"))
        W.fire_round_start()
        W.settle_opening(20)
        eq("NI13 next round: 1 rib new", W.new("hammerheadribs"), 1)
        eq("NI13 next round: no wires", W.new("wire"), 0)
    end)

    run_test("NI14 home: a round that starts there is frozen by its opening count; leaving before a count has ended, or "
        .. "within a second of a transfer, neither loses nor invents", function()
        local W, env, ni = home_world("HOME_D", true, "1;HOME_D:revolver|n0=1")
        check("NI14 frozen at once", ni.get_frozen() ~= nil)
        eq("NI14 the stored revolver is new", W.new("revolver"), 1)
        W.add_sub_item(W.P.wire, 0)
        eq("NI14 brought in: not new", W.new("wire"), 0)
        -- Undocked within a second of the transfer.
        W.at_home = false
        W.pass_time(2)
        eq("NI14 undocked at once: not new", W.new("wire"), 0)
        eq("NI14 undocked at once: the revolver still is", W.new("revolver"), 1)
        -- Home so briefly that the arrival's count never ended: as if never there.
        env.fail_sub_scan = true
        W.set_at_home(true)
        eq("NI14 the arrival's count failed: not frozen", ni.get_frozen(), nil)
        env.fail_sub_scan = false
        W.set_at_home(false)
        eq("NI14 left before it: the revolver still new", W.new("revolver"), 1)
        eq("NI14 left before it: nothing else", W.new("wire"), 0)
        -- The departure's count failing: frozen until one works, then back to normal.
        W.set_at_home(true)
        env.fail_sub_scan = true
        W.set_at_home(false)
        check("NI14 the departure's count failed: still frozen", ni.get_frozen() ~= nil)
        env.fail_sub_scan = false
        W.pass_time(2)
        eq("NI14 the retry worked", ni.get_frozen(), nil)
        eq("NI14 the revolver still new", W.new("revolver"), 1)
        -- A purchase while the arrival's count runs: counted again, and the purchase is not new.
        for _ = 1, 100 do W.add_sub_item(W.P.round, 0) end
        W.set_at_home(true)
        W.set_at_home(false)
        local knives = W.new("divingknife")
        W.at_home = true
        env.now = env.now + ni.HOME_INTERVAL
        qm_frame(env)
        eq("NI14 the count is running", ni.get_frozen(), nil)
        W.purchase({ { pid = "divingknife", prefab = W.P.knife, qty = 2, immediate = true, }, })
        W.pass_time(2)
        check("NI14 frozen in the end", ni.get_frozen() ~= nil)
        eq("NI14 the bought knives are not new", W.new("divingknife"), knives)
        -- And while the departure's runs, with the goods not among the items it reads.
        W.at_home = false
        env.now = env.now + ni.HOME_INTERVAL
        qm_frame(env)
        check("NI14 the departure's count is running", ni.get_frozen() ~= nil)
        W.purchase({ { pid = "divingknife", prefab = W.P.knife, qty = 2, immediate = true, }, })
        W.pass_time(2)
        eq("NI14 the departure's count ended", ni.get_frozen(), nil)
        eq("NI14 the knives bought meanwhile are not new", W.new("divingknife"), knives)
        -- Left before the opening count ended.
        W.fire_round_start()
        W.at_home = false
        W.settle_opening(20)
        eq("NI14 left before the opening count ended: not frozen", ni.get_frozen(), nil)
    end)

    run_test("NI15 home: marking seen clears the frozen amounts, of a type now all at the outpost too", function()
        local W, _, ni = home_world("HOME_E")
        local gone = W.add_sub_item(W.P.revolver, 3)
        W.add_sub_item(W.P.revolver, 0)
        W.add_sub_item(W.P.wire, 0)
        W.set_at_home(true)
        gone.Removed = true
        ni.mark_pid_seen({ pid = "revolver", total = 2, by_variant = { [0] = 2, }, })
        eq("NI15 marked: not new", W.new("revolver"), 0)
        gone.Removed = false
        eq("NI15 the other quality brought back: not new", W.new("revolver", 3), 0)
        eq("NI15 the wire still is", W.new("wire"), 1)
        ni.mark_all_seen({})
        eq("NI15 all marked", W.new("wire"), 0)
        W.set_at_home(false)
        eq("NI15 after leaving: none", W.new("wire") + W.new("revolver") + W.new("revolver", 3), 0)
    end)

    run_test("NI16 marking keeps a purchase credited since the rows were counted, and what the rows do not list", function()
        local W, _, ni = home_world("MARK")
        W.hold(W.captain, W.tablet)
        W.rescan()
        local view = qm_tablet_view(W)
        W.add_sub_item(W.P.revolver, 0)
        W.rescan()
        eq("NI16 a revolver new", qm_row_text(view, "revolver", "qm_new_badge"), "+1")
        local shown = view.rendered_rows
        W.purchase({ { pid = "wire", prefab = W.P.wire, qty = 3, immediate = true, }, })
        W.purchase({ { pid = "weldingtool", prefab = W.P.welder, qty = 1, immediate = true, }, })
        for _, row in ipairs(shown) do
            if row.pid == "wire" then ni.mark_pid_seen(row) end
        end
        ni.mark_all_seen(shown)
        W.rescan()
        eq("NI16 the bought wires", qm_row_text(view, "wire", "qm_new_badge"), "")
        eq("NI16 the bought tool", qm_row_text(view, "weldingtool", "qm_new_badge"), "")
        eq("NI16 the revolver is seen", qm_row_text(view, "revolver", "qm_new_badge"), "")
    end)

    -- A home_world with the tablet's window open on n copies of the seen "hammerheadribs". W.ribs(n) puts n more
    -- aboard, W.use(n) removes n, W.badge(pid) is a row's +n, W.mark(all) marks all or the ribs as the window's buttons
    -- do (the rows it shows), W.buy(prefab, qty) is delivered at once.
    local function mark_world(seed, n)
        local W, env, ni = home_world(seed)
        local prefab, aboard, count = W.prefab("hammerheadribs", "Hammerhead Ribs", QM_CAT.Misc), {}, 0
        function W.ribs(more, q)
            for _ = 1, more do
                count = count + 1
                aboard[count] = W.add_sub_item(prefab, q or 0)
            end
        end
        function W.use(less)
            for _ = 1, less do
                local used = aboard[count]
                used.Removed = true
                count = count - 1
            end
        end
        W.rib_prefab = prefab
        W.ribs(n)
        W.fire_round_start()
        W.settle_opening(30)
        W.hold(W.captain, W.tablet)
        W.rescan()
        local view = qm_tablet_view(W)
        W.view = view
        function W.badge(pid) return qm_row_text(view, pid or "hammerheadribs", "qm_new_badge") end
        function W.mark(all)
            if all then return ni.mark_all_seen(view.rendered_rows) end
            for _, row in ipairs(view.rendered_rows) do
                if row.pid == "hammerheadribs" then return ni.mark_pid_seen(row) end
            end
            return false
        end
        function W.buy(bought, qty, crates)
            W.purchase({ { pid = string.lower(tostring(bought.Identifier)), prefab = bought, qty = qty, immediate = true, }, },
                nil, crates and function()
                    local new = {}
                    for i = 1, crates do new[i] = W.add_sub_item(W.P.toolbox, 0) end
                    ni.credit_delivery(make_iter(new), {})
                end or nil)
        end
        return W, env, ni
    end

    run_test("NI19 marking: what was used up before the mark no longer hides loot after it, now and next round", function()
        for _, all in ipairs({ true, false, }) do
            local name = all and "NI19 mark all: " or "NI19 mark one: "
            local W = mark_world(all and "NET_A" or "NET_B", 11)
            eq(name .. "11 seen", W.badge(), "")
            W.use(8)
            W.rescan()
            W.mark(all)
            W.ribs(5)
            W.rescan()
            eq(name .. "8 used, 5 looted", W.badge(), "+5")
            W.save_game(false)
            W.fire_round_end()
            W.fire_round_start()
            W.settle_opening(30)
            W.rescan()
            eq(name .. "after a save and the next round", W.badge(), "+5")
        end
        -- All of a type used: the rows no longer list it.
        local W = mark_world("NET_C", 4)
        W.use(4)
        W.rescan()
        W.mark(true)
        W.ribs(3)
        W.rescan()
        eq("NI19 mark all: all 4 used, 3 looted", W.badge(), "+3")
        -- A variant all used, its type still shown.
        W = mark_world("NET_D", 2)
        W.ribs(3, 2)
        W.fire_round_start()
        W.settle_opening(30)
        W.use(3)
        W.rescan()
        W.mark(false)
        W.ribs(2, 2)
        W.rescan()
        eq("NI19 mark one: a quality all used, 2 looted", W.badge(), "+2")
    end)

    run_test("NI20 marking: goods and crates delivered since the rows were counted stay seen, however the counts fall",
        function()
        for _, all in ipairs({ true, false, }) do
            local name = all and "NI20 mark all: " or "NI20 mark one: "
            local W, env = mark_world(all and "CREDIT_A" or "CREDIT_B", 2)
            W.buy(W.rib_prefab, 3, all and 1 or nil)
            W.mark(all)
            W.rescan()
            eq(name .. "bought, marked before the next count", W.badge() .. W.badge("toolbox"), "")
            W.ribs(1)
            W.rescan()
            eq(name .. "a loot after that", W.badge(), "+1")
            W.mark(all)
            -- Bought while a count of the window's runs: it starts again.
            for _ = 1, 200 do W.add_sub_item(W.P.round, 0) end
            W.rescan()
            env.now = env.now + Quartermaster.tablet.REFRESH_INTERVAL + 0.1
            qm_frame(env)
            check(name .. "a count runs", Quartermaster.tablet.is_scanning())
            W.buy(W.rib_prefab, 3)
            qm_think(env)
            W.mark(all)
            W.rescan()
            eq(name .. "bought while a count ran, marked after it", W.badge(), "")
            env.now = env.now + Quartermaster.tablet.REFRESH_INTERVAL + 0.1
            qm_frame(env)
            W.buy(W.rib_prefab, 3)
            W.mark(all)
            qm_think(env)
            W.rescan()
            eq(name .. "bought while a count ran, marked at once", W.badge(), "")
            -- Bought while the count reads the crew, so the same count would find the goods aboard.
            local security, real_find = W.security.Inventory, W.security.Inventory.FindAllItems
            security.FindAllItems = function()
                local list = {}
                for i = 1, 100 do list[i] = W.item(W.P.round, { { _clr_type = QM_COMP .. "Pickable", }, }, {}) end
                return make_iter(list)
            end
            env.now = env.now + Quartermaster.tablet.REFRESH_INTERVAL + 0.1
            qm_frame(env)
            check(name .. "the crew's items are read", Quartermaster.tablet.is_scanning())
            W.buy(W.rib_prefab, 3)
            security.FindAllItems = real_find
            qm_think(env)
            eq(name .. "bought while the crew was read", W.badge(), "")
            W.mark(all)
            W.rescan()
            -- As many used as bought: the next count shows the same rows, now newer than the purchase.
            W.buy(W.rib_prefab, 2)
            W.use(2)
            W.rescan()
            W.mark(all)
            W.ribs(2)
            W.rescan()
            eq(name .. "an unchanged count, marked, 2 looted", W.badge(), "+2")
        end
    end)

    run_test("NI21 a purchase leaves the +n shown as it is, until the next count too", function()
        local W, env = mark_world("DIP", 2)
        W.ribs(4)
        W.rescan()
        eq("NI21 looted", W.badge(), "+4")
        W.buy(W.rib_prefab, 3)
        for _ = 1, 3 do qm_frame(env) end
        eq("NI21 right after the purchase", W.badge(), "+4")
        W.rescan()
        eq("NI21 after the next count", W.badge(), "+4")
        -- As many used as bought in one interval: the rows are the same, the net gain is not.
        W.buy(W.rib_prefab, 3)
        W.use(3)
        W.rescan()
        eq("NI21 3 bought and 3 used", W.badge(), "+1")
    end)

    run_test("NI22 the switch off and on: nothing gained while off is new, what was new stays; off, one count and no more",
        function()
        local W, env, ni = mark_world("OFF_A", 2)
        local switch = env.settings.ManifestNew
        local function turn(on)
            switch.Value = on
            W.pass_time(2)
        end
        W.ribs(2)
        W.rescan()
        eq("NI22 +2 before", W.badge(), "+2")
        W.put_away(W.captain)
        qm_frame(env)
        local scans, store = W.sub_scans, env.settings.ManifestUnseen.Value
        turn(false)
        check("NI22 off: frozen", ni.get_frozen() ~= nil)
        eq("NI22 off: one count", W.sub_scans, scans + 1)
        local real_map, reads = Game.GameSession.Campaign.Map, 0
        Game.GameSession.Campaign.Map = setmetatable({}, { __index = function(_, k)
            if k == "Seed" then reads = reads + 1 end
            return real_map[k]
        end, })
        W.pass_time(2)
        Game.GameSession.Campaign.Map = real_map
        eq("NI22 off: the campaign not read either", reads, 0)
        W.buy(W.P.wire, 6, 1)
        W.add_sub_item(W.P.revolver, 0)
        W.set_at_home(true)
        for _ = 1, 7 do W.add_sub_item(W.P.knife, 0) end
        W.set_at_home(false)
        W.save_game(false)
        eq("NI22 off: no more counts, a save's neither", W.sub_scans, scans + 1)
        eq("NI22 off: nothing written", env.settings.ManifestUnseen.Value, store)
        local function gained()
            return W.new("wire") + W.new("toolbox") + W.new("revolver") + W.new("divingknife")
        end
        switch.Value = true
        qm_frame(env)
        eq("NI22 on, at once: the +2", W.new("hammerheadribs"), 2)
        eq("NI22 on, at once: nothing else", gained(), 0)
        W.pass_time(3)
        eq("NI22 on: no longer frozen", ni.get_frozen(), nil)
        eq("NI22 on: the +2", W.new("hammerheadribs"), 2)
        eq("NI22 on: nothing else", gained(), 0)
        W.ribs(1)
        W.add_sub_item(W.P.wire, 0)
        eq("NI22 on: counting again", W.new("hammerheadribs") + W.new("wire"), 4)
    end)

    run_test("NI23 the switch and home together: frozen until both are over", function()
        local W, env, ni = mark_world("OFF_B", 2)
        local switch = env.settings.ManifestNew
        W.ribs(2)
        W.set_at_home(true)
        -- Off at home, left, on.
        switch.Value = false
        W.pass_time(2)
        W.add_sub_item(W.P.wire, 0)
        W.set_at_home(false)
        W.add_sub_item(W.P.wire, 0)
        check("NI23 left while off: still frozen", ni.get_frozen() ~= nil)
        switch.Value = true
        W.pass_time(2)
        eq("NI23 on: over", ni.get_frozen(), nil)
        eq("NI23 on: the loot is new, the rest not", W.new("hammerheadribs") * 10 + W.new("wire"), 20)
        -- Off away, on at home, left.
        switch.Value = false
        W.pass_time(2)
        W.add_sub_item(W.P.wire, 0)
        W.at_home = true
        switch.Value = true
        W.pass_time(2)
        check("NI23 on at home: still frozen", ni.get_frozen() ~= nil)
        W.add_sub_item(W.P.wire, 0)
        W.set_at_home(false)
        eq("NI23 left: over", ni.get_frozen(), nil)
        eq("NI23 left: the loot is new, the rest not", W.new("hammerheadribs") * 10 + W.new("wire"), 20)
    end)

    run_test("NI24 the switch turned before a count ends, and a round that starts off", function()
        local W, env, ni = mark_world("OFF_C", 2)
        local switch = env.settings.ManifestNew
        for _ = 1, 200 do W.add_sub_item(W.P.round, 0) end
        W.rescan()
        W.mark(true)
        W.put_away(W.captain)
        W.pass_time(2)
        W.ribs(1)
        -- Off and on again before the count of it ends: as if never off, a purchase meanwhile seen all the same.
        switch.Value = false
        qm_frame(env)
        eq("NI24 off: its count runs", ni.get_frozen(), nil)
        W.buy(W.P.wire, 6)
        W.ribs(1)
        switch.Value = true
        W.pass_time(2)
        eq("NI24 off and on at once: never frozen", ni.get_frozen(), nil)
        eq("NI24 off and on at once: 2 looted, the purchase seen", W.new("hammerheadribs") * 10 + W.new("wire"), 20)
        -- A purchase while the count runs, then off for good.
        switch.Value = false
        qm_frame(env)
        W.buy(W.P.wire, 6, 1)
        W.pass_time(2)
        check("NI24 off: frozen", ni.get_frozen() ~= nil)
        -- On and off again before that count ends: still frozen.
        W.add_sub_item(W.P.knife, 0)
        switch.Value = true
        qm_frame(env)
        switch.Value = false
        W.pass_time(2)
        check("NI24 on and off at once: still frozen", ni.get_frozen() ~= nil)
        switch.Value = true
        W.pass_time(2)
        eq("NI24 on: the 2 looted, no purchase, no knife",
            W.new("hammerheadribs") * 100 + W.new("wire") * 10 + W.new("divingknife"), 200)
        eq("NI24 on: the purchase's new crate is seen", W.new("toolbox"), 0)
        W.save_game(false)
        -- A round that starts off: nothing counted until on, then the opening count with the stored amounts.
        switch.Value = false
        W.fire_round_end()
        W.fire_round_start()
        W.add_sub_item(W.P.knife, 0)
        W.pass_time(2)
        eq("NI24 started off: no baseline", (ni.get_baseline()), nil)
        switch.Value = true
        W.settle_opening(30)
        qm_frame(env)
        eq("NI24 on: the stored 2, and what was aboard is seen", W.new("hammerheadribs") * 10 + W.new("divingknife"), 20)
    end)

    run_test("NI17 a next round without roundStart starts from the save, and the save after the round's end still has the "
        .. "round's amounts", function()
        local W, _, ni = home_world("ROUNDS")
        W.add_sub_item(W.P.revolver, 0)
        -- roundEnd raised while the game still says the round runs (as inside EndRound): nothing dropped.
        Hook.Call("roundEnd")
        W.pass_time(1)
        check("NI17 still running: the baseline stays", ni.get_baseline() ~= nil)
        Game.GameSession.IsRunning = false
        W.pass_time(1)
        check("NI17 stopped: the baseline stays for the save", ni.get_baseline() ~= nil)
        W.save_game(false)
        check("NI17 the save has the revolver", W.stored("ROUNDS:revolver|n0=1"))
        W.add_sub_item(W.P.wire, 0) -- delivered between the rounds
        Game.GameSession.IsRunning = true
        qm_frame(W.env)
        W.settle_opening(20)
        eq("NI17 next round: the revolver is new", W.new("revolver"), 1)
        eq("NI17 next round: what came between is not", W.new("wire"), 0)
        W.add_sub_item(W.P.wire, 0)
        W.pass_time(2)
        eq("NI17 that round's own baseline stays", W.new("wire"), 1)
    end)

    run_test("NI18 a redraw reads the campaign once a frame, not once a row, and each row's new copies once a version",
        function()
        local W, env, ni = home_world("PERF")
        for i = 1, 60 do W.add_sub_item(W.prefab("perf" .. i, "Perf " .. i, QM_CAT.Misc), 0) end
        W.hold(W.captain, W.tablet)
        W.rescan()
        local view = qm_tablet_view(W)
        qm_find(view.root, "qm_new").OnClicked()
        for _ = 1, 20 do qm_frame(env) end
        local real_key, keys = ni.item_key, 0
        ni.item_key = function(...)
            keys = keys + 1
            return real_key(...)
        end
        local real_map, reads = Game.GameSession.Campaign.Map, 0
        Game.GameSession.Campaign.Map = setmetatable({}, { __index = function(_, k)
            if k == "Seed" then reads = reads + 1 end
            return real_map[k]
        end, })
        view.search.Text = "perf"
        qm_frame(env)
        check("NI18 the campaign read a few times a frame, whatever the rows", reads <= 5, tostring(reads))
        eq("NI18 the rows' amounts are kept", keys, 0)
        W.add_sub_item(W.P.wire, 0)
        ni.mark_pid_seen({ pid = "perf1", total = 1, by_variant = { [0] = 1, }, })
        for _ = 1, 20 do qm_frame(env) end
        check("NI18 worked out again once a row after a mark", keys >= 60 and keys <= 80, tostring(keys))
        check("NI18 the marked row left the list", qm_find(view.list.Content, "qm_row:perf1") == nil)
        ni.item_key = real_key
        Game.GameSession.Campaign.Map = real_map
    end)

    run_test("NI10 English.xml texts, Settings.xml, version 0.7.0, 3 patches registered cleanly across reload", function()
        local f = assert(io.open(mod_dir .. "/Texts/English.xml", "rb"))
        local english = f:read("*a")
        f:close()
        eq("NI10 newbutton", english:match("<quartermaster%.newbutton>([^<]+)</"), "New")
        eq("NI10 markall", english:match("<quartermaster%.markall>([^<]+)</"), "Mark all seen")
        eq("NI10 markallsure", english:match("<quartermaster%.markallsure>([^<]+)</"), "Sure?")
        eq("NI10 markalltooltip", english:match("<quartermaster%.markalltooltip>([^<]+)</"),
            "Mark everything aboard as seen, also what the search or category hides.")
        eq("NI10 markseen", english:match("<quartermaster%.markseen>([^<]+)</"), "Mark seen")
        eq("NI10 newcount", english:match("<quartermaster%.newcount>([^<]+)</"), "[count] new")
        eq("NI10 newempty", english:match("<quartermaster%.newempty>([^<]+)</"),
            "Nothing new since you last marked everything seen.")
        eq("NI10 ManifestNew DisplayCategory", english:match("<Quartermaster%.ManifestNew%.DisplayCategory>([^<]+)</"),
            "Features")

        local fl = assert(io.open(mod_dir .. "/filelist.xml", "rb"))
        local filelist = fl:read("*a")
        fl:close()
        eq("NI10 filelist version 0.7.0", filelist:match('modversion="([^"]+)"'), "0.7.0")

        local env = new_env({ multiplayer = false, })
        env.load_mod()
        eq("NI10 Quartermaster.VERSION 0.7.0", Quartermaster.VERSION, "0.7.0")
        eq("NI10 3 new_items patches registered", env.count_new_items_patches(), 3)
        -- Reloading does not duplicate patches.
        env.load_mod()
        eq("NI10 still 3 new_items patches after reload", env.count_new_items_patches(), 3)
    end)
end

-- When run standalone (lua tests/new_items.lua or tools/run_moonsharp.ps1 -Script tests/new_items.lua -Parts 1),
-- load the harness from tests/run_tests.lua without executing its tests, then run this suite and print the summary.
local script_path = type(arg) == "table" and type(arg[0]) == "string" and arg[0] or ""
if script_path:match("new_items%.lua$") then
    local script_dir = script_path:match("^(.*)[/\\][^/\\]*$") or "."
    local h = assert(loadfile(script_dir .. "/run_tests.lua"))("harness")
    local passed, failed, current = 0, 0, "?"
    local real_print = print
    h.check = function(name, condition, detail)
        if condition then
            passed = passed + 1
        else
            failed = failed + 1
            real_print("FAIL [" .. current .. "] " .. name .. (detail and (": " .. detail) or ""))
        end
    end
    h.eq = function(name, got, want)
        h.check(name, got == want, "got " .. tostring(got) .. ", want " .. tostring(want))
    end
    h.run_test = function(name, fn)
        current = name
        local ok, err = pcall(fn)
        if not ok then
            failed = failed + 1
            real_print("ERROR [" .. current .. "] " .. tostring(err))
        end
    end
    run_suite(h)
    print = real_print
    real_print(string.format("Quartermaster tests: %d passed, %d failed", passed, failed))
    if failed > 0 then os.exit(1) end
    return
end

return run_suite
