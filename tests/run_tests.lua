-- Offline unit and integration tests for Quartermaster.
-- Run from the repo root:
--   lua tests/run_tests.lua
--   pwsh -NoProfile -File tools/run_moonsharp.ps1
-- CLR collections are stubbed as function iterators (not Lua tables), matching MoonSharp's
-- EnumerableWrapper for IEnumerable properties/returns.

local script_dir = (arg and arg[0] or ""):match("^(.*)[/\\][^/\\]*$") or "."
local mod_dir = script_dir .. "/../Quartermaster"
local init_path = mod_dir .. "/Lua/Autorun/init.lua"
local core_path = mod_dir .. "/Lua/core.lua"

local real_print = print
local passed, failed = 0, 0
local current = "?"

local function check(name, condition, detail)
    if condition then
        passed = passed + 1
    else
        failed = failed + 1
        real_print("FAIL [" .. current .. "] " .. name .. (detail and (": " .. detail) or ""))
    end
end

local function eq(name, got, want)
    check(name, got == want, "got " .. tostring(got) .. ", want " .. tostring(want))
end

local function run_test(name, fn)
    current = name
    local ok, err = pcall(fn)
    if not ok then
        failed = failed + 1
        real_print("ERROR [" .. current .. "] " .. tostring(err))
    end
end

-- Function-iterator helper mimicking MoonSharp's EnumerableWrapper (one-shot iterator).
local function make_iter(list)
    local snapshot = {}
    for i = 1, #list do snapshot[i] = list[i] end
    local i = 0
    return function()
        i = i + 1
        return snapshot[i]
    end
end

local function make_dict_iter(tbl)
    local entries = {}
    for k, v in pairs(tbl) do
        entries[#entries + 1] = { Key = k, Value = v, }
    end
    local i = 0
    return function()
        i = i + 1
        return entries[i]
    end
end

local function iter_any(coll)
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

-- =================================================================================================
-- Part 1: Pure core.lua unit tests
-- =================================================================================================

local core = dofile(core_path)

run_test("core: quality label parsing (B2)", function()
    -- Literal, not byte escapes: on MoonSharp this is one character, as in the game's own strings.
    local d = "‖"
    local p0 = core.parse_quality_label("[itemname] (Normal quality)", 0)
    eq("q0 plain", p0.plain, "Normal quality")
    eq("q0 rich", p0.rich, "Normal quality")

    local raw_q1 = "[itemname] (" .. d .. "color:100,200,100" .. d .. "Good quality" .. d .. "color:end" .. d .. ")"
    local p1 = core.parse_quality_label(raw_q1, 1)
    eq("q1 plain", p1.plain, "Good quality")
    eq("q1 rich keeps color", p1.rich, d .. "color:100,200,100" .. d .. "Good quality" .. d .. "color:end" .. d)

    local p2 = core.parse_quality_label("[itemname] " .. d .. "color:50,150,255" .. d .. "(Excellent quality)" .. d .. "color:end" .. d, 2)
    eq("q2 plain", p2.plain, "Excellent quality")
    eq("q2 rich unwraps inside color", p2.rich, d .. "color:50,150,255" .. d .. "Excellent quality" .. d .. "color:end" .. d)

    local p3 = core.parse_quality_label("[itemname] " .. d .. "color:255,180,50" .. d .. "(Masterwork)" .. d .. "end" .. d, 3)
    eq("q3 plain", p3.plain, "Masterwork")
    eq("q3 rich", p3.rich, d .. "color:255,180,50" .. d .. "Masterwork" .. d .. "end" .. d)

    -- The shipped format: a named colour tag around the parentheses, closed by "end"
    local shipped = "[itemname] " .. d .. "color:gui.itemqualitycolornormal" .. d .. "(Normal quality)" .. d .. "end" .. d
    local ps = core.parse_quality_label(shipped, 0)
    eq("shipped format plain", ps.plain, "Normal quality")
    eq("shipped format rich", ps.rich, d .. "color:gui.itemqualitycolornormal" .. d .. "Normal quality" .. d .. "end" .. d)

    -- Non-English full-width parentheses
    local p_jp = core.parse_quality_label("（良品）[itemname]", 1)
    eq("non-english plain", p_jp.plain, "良品")

    -- Empty fallback
    local p_empty = core.parse_quality_label("", 2)
    eq("empty fallback", p_empty.plain, "Q2")

    -- Shortening shared trailing word without hard-coding English
    local short = core.shorten_quality_labels({
        [0] = "Normal quality",
        [1] = "Good quality",
        [2] = "Excellent quality",
        [3] = "Masterwork",
    })
    eq("short 0", short[0], "Normal")
    eq("short 1", short[1], "Good")
    eq("short 2", short[2], "Excellent")
    eq("short 3", short[3], "Masterwork")
end)

run_test("core: B4 reconciliation rules", function()
    local avail = { [0] = 2, [1] = 1, [3] = 2, }

    -- Crate 0 drops choice
    eq("crate 0 returns nil", core.reconcile_choice(avail, { [3] = 1, }, 0), nil)

    -- Increase from nil takes lowest free first
    local c1 = core.reconcile_choice(avail, nil, 3)
    eq("inc q0", c1[0], 2)
    eq("inc q1", c1[1], 1)
    eq("inc q3", c1[3], nil)

    -- Increase from manual Masterwork choice takes lowest free first
    local c2 = core.reconcile_choice(avail, { [3] = 1, }, 3)
    eq("inc with prev q0", c2[0], 2)
    eq("inc with prev q1", c2[1], nil)
    eq("inc with prev q3", c2[3], 1)

    -- Decrease drops highest quality first
    local c3 = core.reconcile_choice(avail, { [0] = 1, [1] = 1, [3] = 2, }, 2)
    eq("dec q0 kept", c3[0], 1)
    eq("dec q1 kept", c3[1], 1)
    eq("dec q3 dropped", c3[3], nil)

    -- Items vanishing clamps chosen and fills from lowest free
    local vanished_avail = { [0] = 2, [3] = 1, }
    local c4 = core.reconcile_choice(vanished_avail, { [3] = 2, }, 2)
    eq("vanished q3 clamped", c4[3], 1)
    eq("vanished q0 filled", c4[0], 1)

    -- Crate > total available never exceeds available
    local c5 = core.reconcile_choice({ [0] = 1, [3] = 1, }, nil, 5)
    eq("clamped q0", c5[0], 1)
    eq("clamped q3", c5[3], 1)
end)

run_test("core: B4 state isolation per tab, store, item and pruning", function()
    local st = core.new_state()
    core.set_choice(st, "sell", "merchant_a", "divingknife", { [3] = 1, })
    core.set_choice(st, "sell_sub", "merchant_a", "divingknife", { [0] = 2, })
    core.set_choice(st, "sell", "merchant_b", "divingknife", { [1] = 1, })

    eq("tab sell store a", core.get_choice(st, "sell", "merchant_a", "divingknife")[3], 1)
    eq("tab sell_sub store a", core.get_choice(st, "sell_sub", "merchant_a", "divingknife")[0], 2)
    eq("tab sell store b", core.get_choice(st, "sell", "merchant_b", "divingknife")[1], 1)

    core.drop_choices_not_in_crate(st, "sell", "merchant_a", {})
    eq("pruned sell store a", core.get_choice(st, "sell", "merchant_a", "divingknife"), nil)
    eq("sell_sub store a intact", core.get_choice(st, "sell_sub", "merchant_a", "divingknife")[0], 2)
    eq("sell store b intact", core.get_choice(st, "sell", "merchant_b", "divingknife")[1], 1)

    core.reset_choices(st)
    eq("reset clears all", core.get_choice(st, "sell_sub", "merchant_a", "divingknife"), nil)
end)

run_test("core: B5 ordering lowest condition first, F2 no exclusion & F4 duplicate guard", function()
    local items = {
        { item = "k_n_100", id = 10, prefab_id = "divingknife", quality = 0, condition_pct = 100, condition = 100, },
        { item = "k_n_92", id = 11, prefab_id = "divingknife", quality = 0, condition_pct = 92, condition = 92, },
        { item = "k_m_99", id = 20, prefab_id = "divingknife", quality = 3, condition_pct = 99, condition = 99, },
        { item = "k_m_93", id = 21, prefab_id = "divingknife", quality = 3, condition_pct = 93, condition = 93, },
        { item = "k_m_93_dup", id = 21, prefab_id = "divingknife", quality = 3, condition_pct = 91, condition = 91, }, -- duplicate ID (F4)
        -- Non-quality item (single quality = 0): still sells lowest condition first
        { item = "b_100", id = 30, prefab_id = "bandage", quality = 0, condition_pct = 100, condition = 100, },
        { item = "b_91", id = 31, prefab_id = "bandage", quality = 0, condition_pct = 91, condition = 91, },
        { item = "b_96", id = 32, prefab_id = "bandage", quality = 0, condition_pct = 96, condition = 96, },
        -- Unsold prefab item (must remain in reordered list, F2)
        { item = "other_item", id = 0, prefab_id = "wrench", quality = 0, condition_pct = 100, condition = 100, },
    }
    local targets = { divingknife = 2, bandage = 2, }
    local choices = { divingknife = { [0] = 1, [3] = 1, }, }

    local ordered, chosen = core.order_items_for_sale(items, targets, choices)
    eq("chosen knives count", #chosen.divingknife, 2)
    eq("chosen knife 1 lowest cond normal", chosen.divingknife[1].id, 11)
    eq("chosen knife 2 lowest cond masterwork", chosen.divingknife[2].id, 21)

    eq("chosen bandages count", #chosen.bandage, 2)
    eq("chosen bandage 1 lowest cond", chosen.bandage[1].id, 31)
    eq("chosen bandage 2 second lowest cond", chosen.bandage[2].id, 32)

    -- Duplicate ID 21 must NOT appear twice in reordered (F4), while id=0 other_item stays (F2)
    eq("reordered count excludes only duplicate ID", #ordered, 8)
    local saw_dup, saw_other = false, false
    for _, v in ipairs(ordered) do
        if v == "k_m_93_dup" then saw_dup = true end
        if v == "other_item" then saw_other = true end
    end
    eq("duplicate ID omitted from reordered (F4)", saw_dup, false)
    eq("id=0 other item kept in reordered (F2)", saw_other, true)
end)

run_test("core: F3 recently_sold recording, 10s expiry, filtering & reset", function()
    local st = core.new_state()
    eq("default TTL is 10s", core.RECENT_SOLD_TTL, 10)
    core.record_recently_sold(st, { 0, 501, 502, }, 100)
    local active_at_105 = core.get_active_recently_sold(st, 105)
    eq("id 0 never recorded", active_at_105[0], nil)
    eq("501 active at +5s", active_at_105[501], 100)
    eq("502 active at +5s", active_at_105[502], 100)

    local recs = {
        { item = "a", id = 501, },
        { item = "b", id = 503, },
        { item = "c", id = 502, },
    }
    local filtered = core.filter_recently_sold(recs, active_at_105)
    eq("only 503 remains within 10s", #filtered, 1)
    eq("remaining item is 503", filtered[1].id, 503)

    -- Boundary: at +9.99s still active; at +10s expired
    local active_at_109 = core.get_active_recently_sold(st, 109.99)
    eq("501 still active at +9.99s", active_at_109[501], 100)
    local active_at_110 = core.get_active_recently_sold(st, 110)
    eq("501 expired at +10s", active_at_110[501], nil)
    eq("502 expired at +10s", active_at_110[502], nil)

    core.record_recently_sold(st, { 600, }, 200)
    core.reset_recently_sold(st)
    eq("reset clears recently_sold", next(st.recently_sold), nil)
end)

run_test("core: F4/S2 MP SellSub assignment safety, duplicate guard and fallback", function()
    local si1 = { tag = "si1", }
    local si2 = { tag = "si2", }
    local si3 = { tag = "si3", }
    local si_preset = { tag = "si_preset", }
    local se1 = { tag = "se1", }
    local se2 = { tag = "se2", }
    local se3 = { tag = "se3", }

    local new_si = {
        { ref = si_preset, prefab_id = "divingknife", id = 54, origin_is_sub = true, removed = false, },
        { ref = si1, prefab_id = "divingknife", id = 0, origin_is_sub = true, removed = false, },
        { ref = si2, prefab_id = "divingknife", id = 0, origin_is_sub = true, removed = false, },
        { ref = si3, prefab_id = "divingknife", id = 0, origin_is_sub = true, removed = false, },
    }
    local new_se = {
        { ref = se1, prefab_id = "divingknife", has_item = false, },
        { ref = se2, prefab_id = "divingknife", has_item = false, },
        { ref = se3, prefab_id = "divingknife", has_item = false, },
    }
    local cands = {
        divingknife = {
            { item = "obj_50", id = 50, removed = false, }, -- in already_used_ids
            { item = "obj_54", id = 54, removed = false, }, -- already on si_preset in same sale (F4)
            { item = "obj_51", id = 51, removed = false, },
            { item = "obj_51_dup", id = 51, removed = false, }, -- duplicate ID (F4)
            { item = "obj_52_rem", id = 52, removed = true, }, -- removed
            { item = "obj_53", id = 53, removed = false, },
        },
    }
    local already_used = { [50] = true, }

    local assigned = core.assign_mp_sub_sold_entries(new_si, new_se, cands, already_used)
    eq("only 2 valid items assigned, 3rd left 0", #assigned, 2)
    eq("assign 1 id", assigned[1].id, 51)
    eq("assign 1 si", assigned[1].sold_item, si1)
    eq("assign 1 se", assigned[1].sold_entity, se1)
    eq("assign 2 id", assigned[2].id, 53)
    eq("assign 2 si", assigned[2].sold_item, si2)
    eq("assign 2 se", assigned[2].sold_entity, se2)
end)

run_test("core: B6 owned text formatting and shortening", function()
    local short = { [0] = "Normal", [1] = "Good", [2] = "Excellent", [3] = "Masterwork", }

    -- All Normal -> nil (leave vanilla untouched)
    eq("all normal returns nil", core.format_owned_split("Owned: 5", 5, {}, short, nil), nil)

    -- 7 total (5 Normal, 2 Masterwork)
    local r1 = core.format_owned_split("Owned: 7", 7, { [3] = 2, }, short, nil)
    eq("split display", r1.display, "Owned: 7 (5 Normal, 2 Masterwork)")
    eq("split fits", r1.fits, true)

    -- A narrow row leaves Normal out (the total implies it) and never uses quality codes
    local r2 = core.format_owned_split("Owned: 7", 7, { [3] = 2, }, short, function(s) return #s <= 27 end)
    eq("compact display", r2.display, "Owned: 7 (2 Masterwork)")
    eq("compact breakdown kept", r2.breakdown, "5 Normal, 2 Masterwork")
    eq("compact fits", r2.fits, true)

    -- Extremely narrow width signals fits = false
    local r3 = core.format_owned_split("Owned: 7", 7, { [3] = 2, }, short, function(s) return #s <= 12 end)
    eq("very narrow fits false", r3.fits, false)
    eq("very narrow shows vanilla text, never a cut split", r3.display, "Owned: 7")
    eq("very narrow breakdown kept", r3.breakdown, "5 Normal, 2 Masterwork")

    -- Normal derived from vanilla_total - sum_high even when vanilla_total includes undelivered items
    local r4 = core.format_owned_split("Owned: 6/7", 7, { [1] = 1, [3] = 2, }, short, nil)
    eq("non-empty base preserved", r4.display, "Owned: 6/7 (4 Normal, 1 Good, 2 Masterwork)")

    -- All copies above Normal (0 Normal omitted)
    local r5 = core.format_owned_split("Owned: 2", 2, { [3] = 2, }, short, nil)
    eq("zero normal omitted", r5.display, "Owned: 2 (2 Masterwork)")
end)

-- =================================================================================================
-- Part 2: Integration tests loading the real Quartermaster/Lua/Autorun/init.lua against stubs
-- =================================================================================================

local function new_env(opts)
    opts = opts or {}
    local env = {
        logs = {},
        patches = {}, -- key = class.."."..method.."."..hookType -> { [id] = cb }
        patch_params = {}, -- key.."."..id -> the parameter types the patch named (a table), when it named them
        hooks = {}, -- eventName -> { [name] = fn }
        registered_types = {},
        exposed_members = {},
        sent_campaign_states = {},
        removed_queue = {},
        fail_patch = opts.fail_patch, -- method name to fail Hook.Patch on
        missing_member = opts.missing_member, -- "Class.Member" to report missing
        is_mp = opts.multiplayer == true,
        is_server = opts.server == true,
        next_id = 100,
        now = opts.start_time or 100,
        y_scale = opts.y_scale or 1.0,
        vanilla_row_height = opts.vanilla_row_height,
        timers = {}, -- pending Timer.Wait callbacks { at, fn }
        all_sends = {}, -- every GameClient.SendCampaignState wire, all stores: { [store_id] = { entry, ... } }
        server_model = opts.server_model == true,
        server = { wallet = 0, sold = {}, removed_items = {}, },
        next_patch_guid = 0,
    }

    local StoreTab = { Buy = 0, Sell = 1, SellSub = 2, }
    local SellOrigin = { Character = 0, Submarine = 1, }
    local SellStatus = { Confirmed = 0, Unconfirmed = 1, Local = 2, }
    -- CampaignMode.InteractionType (CampaignMode.cs:25-37)
    local InteractionType = {
        None = 0, Talk = 1, Examine = 2, Map = 3, Crew = 4, Store = 5,
        Upgrade = 6, PurchaseSub = 7, MedicalClinic = 8, Cargo = 9,
    }
    env.StoreTab = StoreTab
    env.SellOrigin = SellOrigin
    env.SellStatus = SellStatus
    env.InteractionType = InteractionType
    -- Barotrauma.Networking.ClientPermissions (a [Flags] enum; only the one the Sell tab asks for, as a number).
    env.ClientPermissions = { None = 0, SellSubItems = 0x2000, }

    -- The Sell tab's statics (LuaUserData.CreateStatic): Level.IsLoadedFriendlyOutpost (Level.cs; false until a test
    -- docks), PurchasedItem's constructor (PurchasedItem(ItemPrefab, int), called as __new), CampaignMode.
    -- AllowedToManageCampaign(ClientPermissions) (CampaignMode.cs:346-357: env.allowed_to_manage, default true; the
    -- permissions asked are kept in env.permission_asks) and MultiPlayerCampaign.HasCampaignInteractionAvailable(Character,
    -- InteractionType, float) (MultiPlayerCampaign.cs:1168-1187: env.interaction_available, default true).
    env.level = { IsLoadedFriendlyOutpost = false, }
    env.allowed_to_manage = true
    env.permission_asks = {}
    env.interaction_available = true
    env.purchased_made = {}
    env.statics = {
        ["Barotrauma.Level"] = env.level,
        ["Barotrauma.PurchasedItem"] = {
            __new = function(prefab, qty)
                local pi = env.new_purchased_item(prefab, qty)
                env.purchased_made[#env.purchased_made + 1] = pi
                return pi
            end,
        },
        ["Barotrauma.CampaignMode"] = {
            AllowedToManageCampaign = function(perm)
                env.permission_asks[#env.permission_asks + 1] = perm
                return env.allowed_to_manage
            end,
        },
        ["Barotrauma.MultiPlayerCampaign"] = {
            HasCampaignInteractionAvailable = function(_ctl, kind)
                return kind == InteractionType.Store and env.interaction_available
            end,
        },
    }

    -- Type metadata for HasMember / IsTargetType
    local type_members = {
        ["Barotrauma.Store"] = {
            storeSellList = true,
            storeSellFromSubList = true,
            storeRequestedGoodGroup = true,
            storeRequestedSubGoodGroup = true,
            shoppingCrateSellList = true,
            shoppingCrateSellFromSubList = true,
            campaignUI = true,
            ActiveStore = true,
            CargoManager = true,
            OwnedItems = true,
            HasSellInventoryPermissions = true,
            HasSellSubPermissions = true,
            ModifySellQuantity = true,
            ModifySellFromSubQuantity = true,
            needsRefresh = true,
            needsItemsToSellRefresh = true,
        },
        ["Barotrauma.Store+StoreTab"] = {},
        ["Barotrauma.Store+ItemQuantity"] = { Total = true, NonEmpty = true, },
        ["Barotrauma.CargoManager"] = {
            GetSellableItems = true,
            GetSellableItemsFromSub = true,
            GetSellCrateItems = true,
            GetSellCrateItem = true,
            GetSubCrateItems = true,
            GetSubCrateItem = true,
            GetSoldItems = true,
            SoldItems = true,
            SoldEntities = true,
        },
        ["Barotrauma.CargoManager+SoldEntity"] = {
            Item = true,
            ItemPrefab = true,
            Status = true,
            SetItem = true,
        },
        ["Barotrauma.CargoManager+SoldEntity+SellStatus"] = {},
        ["Barotrauma.SoldItem"] = {
            ID = true,
            ItemPrefab = true,
            Origin = true,
            Removed = true,
            SetItemId = true,
        },
        ["Barotrauma.SoldItem+SellOrigin"] = {},
        ["Barotrauma.PurchasedItem"] = {
            ItemPrefab = true,
            ItemPrefabIdentifier = true,
            Quantity = true,
        },
        ["Barotrauma.Location+StoreInfo"] = { Identifier = true, Balance = true, },
        ["Barotrauma.CampaignUI"] = { Campaign = true, SelectedTab = true, Store = true, },
        ["Barotrauma.CampaignMode"] = { CrewManager = true, CampaignUI = true, ShowCampaignUI = true, },
        ["Barotrauma.CrewManager"] = { GetCharacters = true, },
        -- The Sell tab's types (sell.TYPES): public members only, nothing made accessible.
        ["Barotrauma.Level"] = {},
        ["Barotrauma.Map"] = {},
        ["Barotrauma.Location"] = {},
        ["Barotrauma.ItemPrefab"] = {},
        -- The Suggest button's recipe scan (sell.new_recipe_scan).
        ["Barotrauma.FabricationRecipe"] = {},
        ["Barotrauma.FabricationRecipe+RequiredItemByIdentifier"] = {},
        ["Barotrauma.FabricationRecipe+RequiredItemByTag"] = {},
        ["Barotrauma.MultiPlayerCampaign"] = {},
        ["Barotrauma.Networking.GameClient"] = {},
        ["Barotrauma.Networking.ServerSettings"] = {},
        -- MiniMap's private members the Locate buttons reach (MiniMap.cs:58-106, 168, 514, 971).
        ["Barotrauma.Items.Components.MiniMap"] = {
            currentMode = true,
            modeSwitchButtons = true,
            searchedPrefab = true,
            searchBar = true,
            MiniMapBlips = true,
            miniMapFrame = true,
            searchAutoComplete = true,
            SearchItems = true,
            RefreshHUD = true,
            IsPortableItemAllowed = true,
        },
    }

    -- Set globals
    CLIENT = not env.is_server
    SERVER = env.is_server
    Game = {
        IsSingleplayer = not env.is_mp,
        IsMultiplayer = env.is_mp,
        GameSession = nil,
    }
    -- LuaCsTimer: GetTime and Wait share one clock (Timing.TotalTime); Wait runs the action once that
    -- clock passes now + delay (TimedAction ExecutionTime, checked in OnUpdate).
    Timer = {
        GetTime = function()
            return env.now
        end,
        Wait = function(fn, millis)
            env.timers[#env.timers + 1] = { at = env.now + millis / 1000, fn = fn, }
        end,
    }

    -- Moves the clock to t and runs every due Timer.Wait action, as LuaCsTimer.OnUpdate does.
    function env.advance(t)
        env.now = t
        local due, rest = {}, {}
        for _, timer in ipairs(env.timers) do
            if timer.at <= t then due[#due + 1] = timer else rest[#rest + 1] = timer end
        end
        env.timers = rest
        for _, timer in ipairs(due) do timer.fn() end
    end

    print = function(msg)
        env.logs[#env.logs + 1] = tostring(msg)
    end

    Hook = {
        HookMethodType = { Before = "Before", After = "After", },
        Add = function(event_name, hook_name, fn)
            if opts.fail_hook ~= nil and event_name == opts.fail_hook then
                error("simulated Hook.Add failure on " .. event_name)
            end
            env.hooks[event_name] = env.hooks[event_name] or {}
            env.hooks[event_name][hook_name] = fn
        end,
        -- The four LuaPatcherService.Patch overloads (LuaPatcherService.cs:857-879). A patch without an
        -- identifier gets a new GUID, and the same identifier on the same method replaces the old one.
        Patch = function(a1, a2, a3, a4, a5, a6)
            local id, class_name, method, cb, hook_type
            if type(a3) == "function" then
                class_name, method, cb, hook_type = a1, a2, a3, a4
            elseif type(a3) == "table" then
                class_name, method, cb, hook_type = a1, a2, a4, a5
            elseif type(a4) == "function" then
                id, class_name, method, cb, hook_type = a1, a2, a3, a4, a5
            else
                id, class_name, method, cb, hook_type = a1, a2, a3, a5, a6
            end
            if id == nil then
                env.next_patch_guid = env.next_patch_guid + 1
                id = "guid-" .. tostring(env.next_patch_guid)
            end
            if env.fail_patch ~= nil and method == env.fail_patch then
                error("simulated patch failure on " .. class_name .. "." .. method)
            end
            local key = class_name .. "." .. method .. "." .. tostring(hook_type)
            env.patches[key] = env.patches[key] or {}
            env.patches[key][id] = cb
            -- The parameter types a patch named (nil when none: LuaPatcherService.ResolveMethod then picks an overload
            -- by its parameter count, LuaPatcherService.cs:560-596).
            env.patch_params[key .. "." .. id] = type(a3) == "table" and a3 or (type(a4) == "table" and a4 or nil)
            return id
        end,
        RemovePatch = function(a1, a2, a3, a4, a5)
            local id, class_name, method, hook_type
            if a5 ~= nil then
                id, class_name, method, hook_type = a1, a2, a3, a5
            else
                id, class_name, method, hook_type = a1, a2, a3, a4
            end
            local key = class_name .. "." .. method .. "." .. tostring(hook_type)
            if env.patches[key] ~= nil then
                env.patches[key][id] = nil
                if next(env.patches[key]) == nil then
                    env.patches[key] = nil
                end
            end
            return true
        end,
    }

    -- The store's and the tablet's patches: Organize's one patch (ItemContainer.CreateGUI) is counted on its own by
    -- env.count_organize_patches, and the tablet's Escape patch (GUI.TogglePauseMenu) by env.count_escape_patches, so
    -- the store and tablet counts stay what they were.
    env.ORGANIZE_PATCH_KEY = "Barotrauma.Items.Components.ItemContainer.CreateGUI.After"
    env.ESCAPE_PATCH_KEY = "Barotrauma.GUI.TogglePauseMenu.Before"
    function env.count_patches()
        local n = 0
        for key, bucket in pairs(env.patches) do
            if key ~= env.ORGANIZE_PATCH_KEY and key ~= env.ESCAPE_PATCH_KEY then
                for _ in pairs(bucket) do n = n + 1 end
            end
        end
        return n
    end
    function env.count_escape_patches()
        local n = 0
        for _ in pairs(env.patches[env.ESCAPE_PATCH_KEY] or {}) do n = n + 1 end
        return n
    end
    function env.count_organize_patches()
        local n = 0
        for _ in pairs(env.patches[env.ORGANIZE_PATCH_KEY] or {}) do n = n + 1 end
        return n
    end

    LuaUserData = {
        RegisterType = function(type_name)
            if type_members[type_name] == nil then
                error("unknown type " .. tostring(type_name))
            end
            env.registered_types[type_name] = true
            return { _type_name = type_name, }
        end,
        CreateEnumTable = function(type_name)
            if type_name == "Barotrauma.Store+StoreTab" then return StoreTab end
            if type_name == "Barotrauma.SoldItem+SellOrigin" then return SellOrigin end
            if type_name == "Barotrauma.CampaignMode+InteractionType" then return InteractionType end
            if type_name == "Barotrauma.Networking.ClientPermissions" then return env.ClientPermissions end
            error("unknown enum " .. tostring(type_name))
        end,
        -- LuaUserDataService.CreateStatic (UserData.CreateStatic of the type): the Sell tab's statics, from env.statics;
        -- one named in env.missing_static is not found (nil).
        CreateStatic = function(type_name)
            if env.missing_static == type_name then return nil end
            local s = env.statics[type_name]
            if s == nil then error("unknown type " .. tostring(type_name)) end
            return s
        end,
        MakeFieldAccessible = function(desc, field)
            local key = desc._type_name .. "." .. field
            if env.missing_member == key or not type_members[desc._type_name][field] then
                error("field not found: " .. key)
            end
            env.exposed_members[key] = true
        end,
        MakePropertyAccessible = function(desc, prop)
            local key = desc._type_name .. "." .. prop
            if env.missing_member == key or not type_members[desc._type_name][prop] then
                error("property not found: " .. key)
            end
            env.exposed_members[key] = true
        end,
        MakeMethodAccessible = function(desc, method, _params)
            local key = desc._type_name .. "." .. method
            if env.missing_member == key or not type_members[desc._type_name][method] then
                error("method not found: " .. key)
            end
            env.exposed_members[key] = true
        end,
        HasMember = function(desc, member)
            local key = desc._type_name .. "." .. member
            if env.missing_member == key then return false end
            return type_members[desc._type_name][member] == true
        end,
        -- LuaUserDataService.IsTargetType is IsAssignableFrom: a stub lists its CLR base types in _clr_bases
        -- (a Holdable or MeleeWeapon is also a Pickable).
        IsTargetType = function(obj, type_name)
            env.type_checks = (env.type_checks or 0) + 1
            if type(obj) ~= "table" then return false end
            return obj._clr_type == type_name or (obj._clr_bases ~= nil and obj._clr_bases[type_name] == true)
        end,
        -- LuaUserDataService.TypeOf: the object's own type's full name (obj.GetType().FullName, LuaUserDataService.cs:91-98).
        TypeOf = function(obj)
            if obj == nil then error("userdata is nil") end
            return type(obj) == "table" and obj._clr_type or type(obj)
        end,
    }

    -- The LuaCs ItemPrefab static (DefaultLib/LibShared.lua:82): ItemPrefab.Prefabs, a PrefabCollection<ItemPrefab> that
    -- LuaCs registers (DefaultLuaRegistrar.cs:196), whose GetEnumerator (PrefabCollection.cs:547) reaches Lua as a
    -- callable iterator (MoonSharp's EnumerableWrapper, __call). env.item_prefabs: the item types it lists;
    -- env.prefab_walks: the enumerators made. Any game content has a Material type some recipe uses (a recipe scan that
    -- counts none has failed): until a test lists its own (sg_prefab), one here (env.default_item_prefabs), of the Material
    -- category (0x400, QM_CAT below), used by one recipe that names it.
    env.default_item_prefabs = true
    env.item_prefabs = {
        setmetatable({ Identifier = "qm_env_material", Category = 0x400, FabricationRecipes = {
            [7000] = { _clr_type = "Barotrauma.FabricationRecipe", RequiredItems = {
                { _clr_type = "Barotrauma.FabricationRecipe+RequiredItemByIdentifier",
                    ItemPrefabIdentifier = "qm_env_material", }, }, },
        }, }, { __index = function(_, k)
            if k == "Tags" then return make_iter({}) end
            return nil
        end, }),
    }
    env.prefab_walks = 0
    ItemPrefab = {
        Prefabs = {
            GetEnumerator = function()
                env.prefab_walks = env.prefab_walks + 1
                return make_iter(env.item_prefabs)
            end,
        },
    }

    -- TextManager / RichString / RawLString / ToolBox stubs
    RawLString = function(s)
        return { Value = tostring(s or ""), }
    end
    LocalizedString = { EmptyString = RawLString(""), }
    RichString = {
        Rich = function(loc)
            local raw = type(loc) == "table" and loc.Value or tostring(loc or "")
            return {
                NestedStr = { Value = raw, },
                SanitizedValue = core.strip_rich_tags(raw),
            }
        end,
        Plain = function(loc)
            local raw = type(loc) == "table" and loc.Value or tostring(loc or "")
            return {
                NestedStr = { Value = raw, },
                SanitizedValue = raw,
            }
        end,
    }

    -- The four labels exactly as the game's English text ships them.
    local function shipped_label(key, words)
        return "[itemname] ‖color:gui.itemqualitycolor" .. key .. "‖(" .. words .. ")‖end‖"
    end
    local localized_table = {
        ["itemname.quality0"] = shipped_label("normal", "Normal quality"),
        ["itemname.quality1"] = shipped_label("good", "Good quality"),
        ["itemname.quality2"] = shipped_label("excellent", "Excellent quality"),
        ["itemname.quality3"] = shipped_label("masterwork", "Masterwork quality"),
    }
    env.localized_table = localized_table
    TextManager = {
        Get = function(tag)
            return RawLString(localized_table[tag] or tag)
        end,
        GetWithVariable = function(tag, var, val)
            local base = localized_table[tag] or tag
            local rep = type(val) == "table" and val.Value or tostring(val or "")
            return RawLString((base:gsub(var:gsub("([%%%[%]%(%)%.%+%-%*%?%^%$])", "%%%1"), rep)))
        end,
        -- TextManager.FormatCurrency(int, bool) (TextManager.cs:537): the amount with the currency, as English shows it.
        FormatCurrency = function(amount)
            return RawLString(tostring(amount) .. " mk")
        end,
    }
    ToolBox = {
        LimitString = function(loc, _font, max_w)
            local s = type(loc) == "table" and loc.Value or tostring(loc or "")
            local max_chars = math.max(1, math.floor(max_w / 8))
            if #s <= max_chars then return RawLString(s) end
            return RawLString(s:sub(1, math.max(1, max_chars - 3)) .. "...")
        end,
    }

    -- Basic math & GUI stubs
    Point = function(x, y) return { X = x, Y = y, } end
    Vector2 = function(x, y) return { X = x, Y = y, } end
    -- Color(r, g, b, a) builds a colour; Color.Transparent is XNA's (0, 0, 0, 0).
    Color = setmetatable({ White = { R = 255, G = 255, B = 255, A = 255, }, Transparent = { R = 0, G = 0, B = 0, A = 0, }, }, {
        __call = function(_, r, g, b, a) return { R = r, G = g, B = b, A = a, } end,
    })

    -- 8 px a character, as the game's fonts measure characters: under reference Lua a string is UTF-8 bytes (a
    -- character is a byte not in \128-\191), under MoonSharp UTF-16 characters, so "·" is one character in both.
    local utf8_strings = #"·" == 2
    local stub_font = {
        MeasureString = function(loc)
            local s = type(loc) == "table" and loc.Value or tostring(loc or "")
            local chars = utf8_strings and select(2, s:gsub("[^\128-\191]", "")) or #s
            return { X = chars * 8, Y = 16, }
        end,
    }

    env.gui_created = 0 -- GUI components built, so a test can show a redraw built nothing
    local function new_gui_component(clr_type, rect_t)
        env.gui_created = env.gui_created + 1
        local comp = {
            _clr_type = clr_type,
            _children = {},
            RectTransform = rect_t,
            Rect = { Width = rect_t.NonScaledSize.X, Height = rect_t.NonScaledSize.Y, },
            Padding = { X = 0, Y = 0, Z = 0, W = 0, },
            CanBeFocused = true,
            Visible = true,
            Enabled = true,
            UserData = nil,
            Parent = rect_t.Parent and rect_t.Parent.GUIComponent or nil,
        }
        rect_t.GUIComponent = comp
        if comp.Parent ~= nil then
            local p = comp.Parent
            p._children[#p._children + 1] = comp
        end
        function comp.FindChild(ud, recursive)
            for _, c in ipairs(comp._children) do
                if c.UserData == ud then return c end
                if recursive then
                    local found = c.FindChild(ud, true)
                    if found ~= nil then return found end
                end
            end
            return nil
        end
        function comp.RemoveChild(child)
            for i = #comp._children, 1, -1 do
                if comp._children[i] == child then
                    table.remove(comp._children, i)
                    child.Parent = nil
                    rawset(child.RectTransform, "_parent", nil)
                    return
                end
            end
        end
        function comp.Recalculate() end
        -- GUIComponent.AddToGUIUpdateList: records what the game would update and draw this frame.
        function comp.AddToGUIUpdateList(_ignore_children, _order)
            env.gui_update_list[#env.gui_update_list + 1] = comp
        end
        -- GUIComponent.ClearChildren (RectTransform.ClearChildren): every child leaves the component.
        function comp.ClearChildren()
            for _, child in ipairs(comp._children) do
                child.Parent = nil
                rawset(child.RectTransform, "_parent", nil)
            end
            comp._children = {}
            comp.clear_calls = (comp.clear_calls or 0) + 1
        end
        return setmetatable(comp, {
            __index = function(t, key)
                if key == "Children" then
                    return make_iter(t._children)
                end
                return rawget(t, key)
            end,
        })
    end

    local function new_rect_transform(size, parent_rt, anchor)
        local w, h = 100, 24
        local relative = nil
        if size ~= nil and size.X ~= nil then
            if parent_rt ~= nil and size.X <= 1.0 and size.Y <= 1.0 then
                w = math.floor(parent_rt.NonScaledSize.X * size.X)
                h = math.floor(parent_rt.NonScaledSize.Y * size.Y)
                relative = { X = size.X, Y = size.Y, }
            else
                w = size.X
                h = size.Y
            end
        end
        local rt = {
            NonScaledSize = { X = w, Y = h, },
            -- RectTransform.RelativeSize: the size asked for as a share of the parent's (nil for one in pixels).
            RelativeSize = relative,
            _parent = parent_rt,
            Anchor = anchor or "TopLeft",
            AbsoluteOffset = { X = 0, Y = 0, },
            IsFixedSize = false,
            GUIComponent = nil,
            resize_calls = 0,
        }
        function rt.Resize(pt, _resize_children)
            rt.resize_calls = rt.resize_calls + 1
            rt.NonScaledSize = { X = pt.X, Y = pt.Y, }
            if rt.GUIComponent ~= nil then
                rt.GUIComponent.Rect = { Width = pt.X, Height = pt.Y, }
            end
        end
        function rt.SetPosition(a)
            rt.Anchor = a
        end
        -- RectTransform.GetChildIndex (RectTransform.cs:761): a child's 0-based place among this one's children, -1
        -- when it is not one.
        function rt.GetChildIndex(child_rt)
            local comp = rawget(rt, "GUIComponent")
            if comp == nil then return -1 end
            for i, c in ipairs(comp._children) do
                if c.RectTransform == child_rt then return i - 1 end
            end
            return -1
        end
        -- RectTransform.RepositionChildInHierarchy (RectTransform.cs:850-876): out of its parent's children and back in
        -- at the 0-based index; an index out of range leaves it out (the game logs the error) and returns false.
        function rt.RepositionChildInHierarchy(index)
            local parent = rawget(rt, "_parent")
            local comp = rawget(rt, "GUIComponent")
            if parent == nil or comp == nil or parent.GUIComponent == nil then return false end
            local siblings = parent.GUIComponent._children
            for i = #siblings, 1, -1 do
                if siblings[i] == comp then table.remove(siblings, i) end
            end
            if index < 0 or index > #siblings then
                comp.Parent = nil
                rawset(rt, "_parent", nil)
                return false
            end
            table.insert(siblings, index + 1, comp)
            return true
        end
        -- RectTransform.Parent: setting it leaves the old parent and joins the new one as its last child.
        return setmetatable(rt, {
            __index = function(t, key)
                if key == "Parent" then return rawget(t, "_parent") end
                return nil
            end,
            __newindex = function(t, key, value)
                if key ~= "Parent" then
                    rawset(t, key, value)
                    return
                end
                local comp = rawget(t, "GUIComponent")
                local old = rawget(t, "_parent")
                if comp ~= nil and old ~= nil and old.GUIComponent ~= nil then
                    local siblings = old.GUIComponent._children
                    for i = #siblings, 1, -1 do
                        if siblings[i] == comp then table.remove(siblings, i) end
                    end
                end
                rawset(t, "_parent", value)
                if comp ~= nil then
                    comp.Parent = value ~= nil and value.GUIComponent or nil
                    if comp.Parent ~= nil then
                        comp.Parent._children[#comp.Parent._children + 1] = comp
                    end
                end
            end,
        })
    end

    GUI = {
        yScale = env.y_scale,
        Style = { SmallFont = stub_font, Font = stub_font, },
        Anchor = { TopCenter = "TopCenter", Center = "Center", TopLeft = "TopLeft", CenterLeft = "CenterLeft",
            TopRight = "TopRight", },
        Alignment = { Center = "Center", CenterLeft = "CenterLeft", CenterRight = "CenterRight", Left = "Left", },
        SoundType = { Cart = "Cart", },
        RectTransform = function(size, parent_rt, anchor)
            return new_rect_transform(size, parent_rt, anchor)
        end,
        LayoutGroup = function(rt, is_horiz, child_anchor)
            local lg = new_gui_component("Barotrauma.GUILayoutGroup", rt)
            lg.IsHorizontal = is_horiz == true
            lg.ChildAnchor = child_anchor
            return lg
        end,
        TextBlock = function(rt, text, _tc, font, align)
            local tb = new_gui_component("Barotrauma.GUITextBlock", rt)
            tb.Text = text
            tb.Font = font or stub_font
            tb.TextScale = 0.85
            tb.TextAlignment = align
            return tb
        end,
        Button = function(rt, text, align, style)
            local btn = new_gui_component("Barotrauma.GUIButton", rt)
            btn.Text = text
            btn.TextAlignment = align
            btn.Style = style
            btn.OnClicked = nil
            -- GUIButton.TextBlock: its label (GUITextBlock.AutoScaleHorizontal scales the text down to fit).
            btn.TextBlock = { AutoScaleHorizontal = false, }
            return btn
        end,
    }

    -- Tablet window stubs. GUIListBox: Content, BarScroll, RecalculateChildren, UpdateScrollBarSize; the stub's
    -- UpdateScrollBarSize resets BarScroll to 0, the worst case, so a test shows the window restores the scroll
    -- itself. GUITextBox: Text and Deselect. GUIImage: the sprite. env.new_frame makes an item's GuiFrame.
    GUI.ListBox = function(rt)
        local lb = new_gui_component("Barotrauma.GUIListBox", rt)
        lb.Content = new_gui_component("Barotrauma.GUIFrame", new_rect_transform({ X = 1, Y = 1, }, rt))
        lb.BarScroll = 0
        lb.recalc_calls = 0
        function lb.RecalculateChildren() lb.recalc_calls = lb.recalc_calls + 1 end
        function lb.UpdateScrollBarSize() lb.BarScroll = 0 end
        return lb
    end
    GUI.TextBox = function(rt, text)
        local tb = new_gui_component("Barotrauma.GUITextBox", rt)
        tb.Text = text or ""
        tb.deselects = 0
        function tb.Deselect() tb.deselects = tb.deselects + 1 end
        return tb
    end
    GUI.Image = function(rt, sprite, _scale_to_fit)
        local img = new_gui_component("Barotrauma.GUIImage", rt)
        img.Sprite = sprite
        return img
    end
    -- ItemComponent.ReloadGuiFrame: the frame plus the drag handle the game adds to it (ItemComponent.cs:984).
    function env.new_frame()
        local frame = new_gui_component("Barotrauma.GUIFrame", new_rect_transform({ X = 600, Y = 500, }, nil))
        local handle = new_gui_component("Barotrauma.GUIDragHandle", new_rect_transform({ X = 1, Y = 1, }, frame.RectTransform))
        frame.drag_handle = handle
        return frame
    end

    -- The hotkey's window: GUI.Frame and GUI.DragHandle on the canvas (LuaCs's GUI.Canvas is the GUICanvas
    -- class; its Instance is the canvas), GUI.KeyboardDispatcher.Subscriber (the focused text box, nil when no
    -- one types) and GUI.DisableHUD. env.gui_update_list: what AddToGUIUpdateList added this frame.
    env.gui_update_list = {}
    env.canvas = new_rect_transform({ X = 1920, Y = 1080, }, nil)
    GUI.Canvas = { Instance = env.canvas, }
    GUI.Frame = function(rt, style)
        local frame = new_gui_component("Barotrauma.GUIFrame", rt)
        frame.Style = style
        return frame
    end
    GUI.DragHandle = function(rt, element_to_move, style)
        local handle = new_gui_component("Barotrauma.GUIDragHandle", rt)
        handle.ElementToMove = element_to_move
        handle.Style = style
        return handle
    end
    GUI.KeyboardDispatcher = { Subscriber = nil, }
    -- GUI.AddMessage(string, Color) (GUI.cs:2647): the short message at the top of the screen; env.messages records
    -- { text, color }.
    env.messages = {}
    GUI.AddMessage = function(text, color)
        env.messages[#env.messages + 1] = { text = text, color = color, }
    end
    -- GUI.MessageBox (LuaCs's static of GUIMessageBox: its constructor, GUIMessageBox.cs:146, with a header, a text and
    -- the buttons' texts): env.message_boxes records { header, text, buttons (their texts), Buttons, Closed }. Buttons
    -- reaches Lua as a 1-based table (an unregistered List<GUIButton>, MoonSharp's IList conversion); Close closes it
    -- (Closed: GUIMessageBox.cs:89). The static's MessageBoxes (GUIMessageBox.cs:23, the boxes the game shows; a new box
    -- joins it, :499, Close leaves it, :710-724) reaches Lua as a table; env.close_all_boxes is GUIMessageBox.CloseAll
    -- (:734-736), which empties it and leaves each box's Closed as it was.
    env.message_boxes = {}
    local open_boxes = {}
    GUI.MessageBox = setmetatable({ MessageBoxes = open_boxes, }, { __call = function(_, header, text, buttons)
        local box = { header = header, text = text, buttons = {}, Buttons = {}, Closed = false, }
        for i, label in ipairs(buttons or {}) do
            box.buttons[i] = type(label) == "table" and label.Value or tostring(label)
            box.Buttons[i] = { Text = label, OnClicked = nil, }
        end
        function box.Close()
            for i = #open_boxes, 1, -1 do
                if open_boxes[i] == box then table.remove(open_boxes, i) end
            end
            box.Closed = true
        end
        env.message_boxes[#env.message_boxes + 1] = box
        open_boxes[#open_boxes + 1] = box
        return box
    end, })
    function env.close_all_boxes()
        for i = #open_boxes, 1, -1 do open_boxes[i] = nil end
    end
    env.open_boxes = open_boxes
    GUI.DisableHUD = false
    -- GUI.InputBlockingMenuOpen: the pause menu, the settings menu, the console, the tab menu or the campaign
    -- interface is open.
    GUI.InputBlockingMenuOpen = false
    -- GUI.MouseOn: the topmost focusable component under the mouse (GUI.UpdateMouseOn, GUI.cs:935-969, which skips
    -- no disabled component); GUI.IsMouseOn(target): target is it or one of its parents (GUI.cs:912-921).
    -- Escape. GUI.PauseMenuOpen (GUI.cs:295); PlayerInput.KeyHit(Keys) and Keys (LuaCs's statics, LibClient.lua:36,
    -- 38): KeyHit(Keys.Escape) is true while env.press_escape runs, or while env.escape_down is set. GUI.TogglePauseMenu()
    -- (GUI.cs:2441-2449) runs its Before patches, then toggles the pause menu; env.pause_toggles counts the toggles that
    -- ran. env.press_escape mirrors GameMain.Update's Escape (GameMain.cs:723-786) with the states the window meets:
    -- a text box with the keyboard is deselected and let go; the tab menu (env.tab_menu_open) is closed; an open pause
    -- menu is closed; the campaign UI shown and not forced (Game.GameSession.Campaign.ShowCampaignUI / ForceMapUI) is
    -- closed; else the pause menu opens unless the selected item's HUD (env.item_hud_open), the health window
    -- (env.health_window_open) or the command interface (env.command_interface_open) is open. Not mirrored: the social
    -- overlay, the verification, round summary and bug reporter boxes, the tutorial content, the plugins' Escape hook,
    -- the sub editor and the window being active (the mirror's Escape is always the active window's).
    GUI.PauseMenuOpen = false
    env.escape_down = false
    env.pause_toggles = 0
    env.tab_menu_open = false
    env.item_hud_open = false
    env.health_window_open = false
    env.command_interface_open = false
    Keys = { Escape = { _clr_type = "Microsoft.Xna.Framework.Input.Keys", name = "Escape", }, }
    PlayerInput = {
        KeyHit = function(key)
            if key == nil then error("KeyHit(nil)") end
            return key == Keys.Escape and env.escape_down == true
        end,
    }
    -- GUI.TogglePauseMenu()'s body (GUI.cs:2441-2449): nothing on the main menu (env.main_menu) or while
    -- GUI.PreventPauseMenuToggle is set; else the settings menu is closed (GUI.SettingsMenuOpen, GUI.cs:264) and the
    -- pause menu toggled. env.click_settings is the pause menu's Settings button (GUI.cs:2487-2490, 2573): the pause
    -- menu closed, the settings menu open.
    GUI.SettingsMenuOpen = false
    GUI.PreventPauseMenuToggle = false
    env.main_menu = false
    GUI.TogglePauseMenu = function()
        env.call_patched("Barotrauma.GUI", "TogglePauseMenu", nil, {}, function()
            if env.main_menu or GUI.PreventPauseMenuToggle then return end
            GUI.SettingsMenuOpen = false
            env.pause_toggles = env.pause_toggles + 1
            GUI.PauseMenuOpen = not GUI.PauseMenuOpen
        end)
    end
    function env.click_settings()
        GUI.PauseMenuOpen = false
        GUI.SettingsMenuOpen = true
    end
    function env.press_escape()
        env.escape_down = true
        local ok, err = pcall(function()
            local subscriber = GUI.KeyboardDispatcher.Subscriber
            local campaign = Game.GameSession ~= nil and Game.GameSession.Campaign or nil
            if subscriber ~= nil then
                if type(subscriber.Deselect) == "function" then subscriber.Deselect() end
                GUI.KeyboardDispatcher.Subscriber = nil
            elseif env.tab_menu_open then
                env.tab_menu_open = false
            elseif GUI.PauseMenuOpen then
                GUI.TogglePauseMenu()
            elseif campaign ~= nil and campaign.ShowCampaignUI == true and campaign.ForceMapUI ~= true then
                campaign.ShowCampaignUI = false
            elseif not env.item_hud_open and not env.health_window_open and not env.command_interface_open then
                GUI.TogglePauseMenu()
            end
        end)
        env.escape_down = false
        if not ok then error(err, 0) end
    end

    GUI.MouseOn = nil
    GUI.IsMouseOn = function(target)
        local on = GUI.MouseOn
        while on ~= nil do
            if on == target then return true end
            on = on.Parent
        end
        return false
    end

    -- A finder device's MiniMap component (MiniMap.cs) and its search bar (a GUITextBox). Its private members
    -- (type_members' MiniMap entry) throw until LuaUserData made them accessible, as on userdata. opts_m: framed (its
    -- map is built: miniMapFrame, set only by RefreshHUD), finder (EnableItemFinder, default true), power (HasPower,
    -- default true), portable (IsPortableItemAllowed, default true), items (a function returning the items
    -- SearchItems walks: Item.ItemList), hidden (prefab identifiers the game's VisibleOnItemFinder rejects),
    -- refresh_error (RefreshHUD throws), refresh_nothing (RefreshHUD leaves the map unbuilt). SearchItems mirrors
    -- MiniMap.cs:971-1015: the searched prefab's copies not in a character's inventory, a throw when the map is not
    -- built (miniMapFrame.Rect), then MiniMapBlips; it reaches Lua as an iterator (EnumerableWrapper). Setting the
    -- bar's Text fires its text-changed handler, UpdateSearchTooltip (MiniMap.cs:895-935), which returns early, the
    -- blips kept, while the bar was never selected (itemsFoundOnSub null); bar.selected_once marks it selected.
    -- Its tab (currentMode, a MiniMapMode: None 0, HullStatus 1, ElectricalView 2, ItemFinder 3) starts as
    -- SetDefaultMode sets it (MiniMap.cs:216-221): Hull Status when opts_m.hull_status (a status monitor), else Item
    -- Finder. The enum reaches Lua as a number while its type is not registered (ClrToScriptConversions.cs:113-116);
    -- opts_m.enum_userdata: as a new userdata on each read instead, compared by its name (tostring). The tab buttons
    -- (modeSwitchButtons, an ImmutableArray, an IList) reach Lua as a table (ClrToScriptConversions.cs:127-130), each
    -- with its mode as UserData and Selected on the current tab's (MiniMap.cs:248-291); mm.mode_writes counts writes.
    -- Not mirrored: DisplayAsSameItem (prefabs match by identity only), sub membership (every listed item counts),
    -- the blips' positions (one per matched copy), the popup's list, the tab's zoom and offset.
    -- opts_m.hud (a tablet's or a handheld finder's MiniMap, drawhudwhenequipped): DrawHudWhenEquipped and its own
    -- GuiFrame (env.new_frame); UpdateHUD(character, dt, cam) (ItemComponent.UpdateHUD, public; recorded in
    -- mm.hud_updates), which runs CreateGUI when mm.recreate_gui is set, as MiniMap.UpdateHUDComponentSpecific does
    -- when its frame's size changed (MiniMap.cs:731-733): CreateGUI clears the frame's children (MiniMap.cs:225); and
    -- AddToGUIUpdateList(order) (MiniMap.cs:497-505), which adds its frame when the frame is Visible
    -- (GUIComponent.cs:589-601), recorded in mm.gui_adds. Not mirrored: the map's build, zoom, drag and drawing, the
    -- room tooltip and the popup it also adds.
    local MINIMAP_CLASS = "Barotrauma.Items.Components.MiniMap"
    local MODE_NAMES = { [0] = "None", "HullStatus", "ElectricalView", "ItemFinder", }
    function env.new_minimap(opts_m)
        opts_m = opts_m or {}
        local function mode_value(n)
            if not opts_m.enum_userdata then return n end
            return setmetatable({ _mode = n, }, { __tostring = function() return MODE_NAMES[n] end, })
        end
        local mode = opts_m.hull_status and 1 or 3
        local tab_buttons = {}
        for n = 1, 3 do
            tab_buttons[n] = { _clr_type = "Barotrauma.GUIButton", UserData = mode_value(n), Selected = n == mode, }
        end
        local priv = {
            searchedPrefab = nil,
            miniMapFrame = opts_m.framed and { _clr_type = "Barotrauma.GUIFrame", } or nil,
            searchAutoComplete = { Visible = false, },
            blips = nil,
        }
        local mm = {
            _clr_type = MINIMAP_CLASS,
            _clr_bases = { ["Barotrauma.Items.Components.Powered"] = true, },
            EnableItemFinder = opts_m.finder ~= false,
            HasPower = opts_m.power ~= false,
            portable = opts_m.portable ~= false,
            searches = {}, -- the text of each SearchItems call
            refreshes = 0,
            mode_writes = 0,
            tab_buttons = tab_buttons,
        }
        -- The tab as the player's click on a tab button sets it (MiniMap.cs:268-286).
        function mm.click_tab(n)
            mode = n
            for i, b in ipairs(tab_buttons) do b.Selected = i == n end
        end
        function mm.mode() return MODE_NAMES[mode] end
        if opts_m.hud then
            mm.DrawHudWhenEquipped = true
            mm.GuiFrame = env.new_frame()
            mm.hud_updates = {}
            mm.gui_adds = 0
            mm.recreate_gui = false
            function mm.UpdateHUD(character, dt, cam)
                mm.hud_updates[#mm.hud_updates + 1] = { character = character, dt = dt, cam = cam, }
                if mm.recreate_gui then
                    mm.recreate_gui = false
                    mm.GuiFrame.ClearChildren()
                end
            end
            function mm.AddToGUIUpdateList(_order)
                mm.gui_adds = mm.gui_adds + 1
                if mm.GuiFrame.Visible then env.gui_update_list[#env.gui_update_list + 1] = mm.GuiFrame end
            end
        end
        local bar_block = { Text = RichString.Plain(RawLString("")), }
        local bar = setmetatable({ TextBlock = bar_block, deselects = 0, text_changes = 0, selected_once = false, }, {
            __index = function(_, key)
                if key == "Text" then return bar_block.Text.SanitizedValue end
                return nil
            end,
            __newindex = function(t, key, value)
                if key ~= "Text" then
                    rawset(t, key, value)
                    return
                end
                bar_block.Text = RichString.Plain(RawLString(value))
                rawset(t, "text_changes", t.text_changes + 1)
                if t.selected_once then
                    priv.blips = nil
                    priv.searchedPrefab = nil
                    priv.searchAutoComplete.Visible = true
                end
                env.wimi_text_changed(mm)
            end,
        })
        function bar.Deselect() rawset(bar, "deselects", bar.deselects + 1) end
        priv.searchBar = bar
        function priv.RefreshHUD()
            mm.refreshes = mm.refreshes + 1
            if opts_m.refresh_error then error("simulated RefreshHUD failure") end
            if opts_m.refresh_nothing or mm.Item.Submarine == nil or not mm.portable then return end
            priv.miniMapFrame = { _clr_type = "Barotrauma.GUIFrame", }
        end
        function priv.SearchItems(text)
            mm.searches[#mm.searches + 1] = text
            local before = priv.blips
            local matches = {}
            if priv.searchedPrefab ~= nil and mm.Item.Submarine ~= nil then
                for _, it in ipairs(opts_m.items and opts_m.items() or {}) do
                    local owner = it._owner
                    local carried = owner ~= nil and owner._clr_type == "Barotrauma.Character"
                    local hidden = opts_m.hidden ~= nil and opts_m.hidden[tostring(it.Prefab.Identifier)]
                    if it.Prefab == priv.searchedPrefab and not it.Removed and not it.IsHidden and not carried
                        and not hidden then
                        matches[#matches + 1] = it
                    end
                end
            end
            if priv.miniMapFrame == nil then
                env.wimi_failed()
                error("NullReferenceException: miniMapFrame")
            end
            local blips = {}
            for i = 1, #matches do blips[i] = { X = i, Y = i, } end
            priv.blips = blips
            env.wimi_searched(mm, text, priv.searchedPrefab, matches, before)
        end
        mm.priv = priv
        local function check_access(key)
            if not env.exposed_members[MINIMAP_CLASS .. "." .. key] then
                error("cannot access field " .. key .. " of userdata<" .. MINIMAP_CLASS .. ">")
            end
        end
        local private = { searchedPrefab = true, searchBar = true, MiniMapBlips = true, miniMapFrame = true,
            searchAutoComplete = true, SearchItems = true, RefreshHUD = true, IsPortableItemAllowed = true,
            currentMode = true, modeSwitchButtons = true, }
        return setmetatable(mm, {
            __index = function(_, key)
                if not private[key] then return nil end
                check_access(key)
                if key == "IsPortableItemAllowed" then return mm.portable end
                if key == "MiniMapBlips" then return priv.blips ~= nil and make_iter(priv.blips) or nil end
                if key == "currentMode" then return mode_value(mode) end
                if key == "modeSwitchButtons" then
                    local copy = {}
                    for i, b in ipairs(tab_buttons) do copy[i] = b end
                    return copy
                end
                return priv[key]
            end,
            __newindex = function(t, key, value)
                if not private[key] then
                    rawset(t, key, value)
                    return
                end
                check_access(key)
                if key == "currentMode" then
                    -- A number converts to the enum (ScriptToClrConversions.cs:213-219); the enum's userdata is the
                    -- enum itself.
                    local n = type(value) == "table" and value._mode or value
                    if MODE_NAMES[n] == nil then error("cannot convert " .. tostring(value) .. " to MiniMapMode") end
                    mode = n
                    rawset(t, "mode_writes", t.mode_writes + 1)
                elseif key == "modeSwitchButtons" then
                    error("modeSwitchButtons is not written by the mod")
                elseif key == "MiniMapBlips" then
                    priv.blips = value
                else
                    priv[key] = value
                end
            end,
        })
    end

    -- The "Where is my items" plugin's behaviour (Workshop 3823602077; read from its decompiled code, none copied):
    -- after MiniMap.SearchItems it drops its marks, then tracks the matched copies when the controlled character is
    -- alive, the text is not blank, a prefab is searched, the device can locate (on a sub, EnableItemFinder,
    -- HasPower, IsPortableItemAllowed) and the search made new, non-empty blips; a search that throws drops them;
    -- the device's text-changed handler drops them when it is the tracked device. env.wimi.installed = false: no
    -- plugin.
    env.wimi = { installed = true, source = nil, matches = {}, }
    function env.wimi_reset()
        env.wimi.source = nil
        env.wimi.matches = {}
    end
    function env.wimi_failed()
        if env.wimi.installed then env.wimi_reset() end
    end
    function env.wimi_searched(mm, text, prefab, matches, before)
        if not env.wimi.installed then return end
        env.wimi_reset()
        local ctl = Character ~= nil and Character.Controlled or nil
        local can = mm.Item ~= nil and not mm.Item.Removed and mm.Item.Submarine ~= nil and mm.EnableItemFinder
            and mm.HasPower and mm.portable
        if ctl ~= nil and not ctl.IsDead and text:match("%S") and prefab ~= nil and can and #matches > 0
            and before ~= matches then
            env.wimi.source = mm
            env.wimi.matches = matches
        end
    end
    function env.wimi_text_changed(mm)
        if env.wimi.installed and env.wimi.source == mm then env.wimi_reset() end
    end

    -- LuaCs mod settings: ConfigService.TryGetConfig(type, package, name) returns (found, setting) for the
    -- settings Config/Settings.xml declares, when the type matches (SettingBase.Boolean: ISettingBase<bool>,
    -- SettingControl: ISettingControl), with the file's defaults. The control's IsHit is true while
    -- env.settings.Hotkey.hit is. The feature switches: SellingEnabled, StoreQualityLines, HotkeyEnabled,
    -- HotkeyNeedsTablet, FinderTab and LocateButton (bool, on).
    -- Organize's: OrganizeEnabled (bool), OrganizeKeepStacks (rangeInt: SettingRangeBase.Int32) and OrganizeSort
    -- (listString: SettingList.String); TrySetValue(v) sets a list's value when v is one of its options
    -- (ISettingBase<T>.TrySetValue, ISettingBase.cs:48), and ConfigService.SaveConfigValue records the save.
    env.package = { Name = "Quartermaster", }
    env.settings = {
        SellingEnabled = { _kind = "bool", Value = true, },
        StoreQualityLines = { _kind = "bool", Value = true, },
        HotkeyEnabled = { _kind = "bool", Value = true, },
        Hotkey = { _kind = "control", hit = false, },
        HotkeyNeedsTablet = { _kind = "bool", Value = true, },
        FinderTab = { _kind = "bool", Value = true, },
        LocateButton = { _kind = "bool", Value = true, },
        SellFromWindow = { _kind = "bool", Value = true, },
        QuickSell = { _kind = "bool", Value = false, },
        SellNeedsMerchant = { _kind = "bool", Value = false, },
        SellSuggest = { _kind = "bool", Value = true, },
        SellSuggestKeep = { _kind = "listString", Value = "Normal", _options = { Less = true, Normal = true, More = true, }, },
        OrganizeEnabled = { _kind = "bool", Value = true, },
        OrganizeKeepStacks = { _kind = "rangeInt", Value = 1, },
        OrganizePackSmall = { _kind = "bool", Value = true, },
        OrganizeOnClose = { _kind = "bool", Value = false, },
        OrganizeFreeSlots = { _kind = "rangeInt", Value = 0, },
        OrganizeSort = { _kind = "listString", Value = "Name",
            _options = { Name = true, Category = true, Quantity = true, Quality = true, Condition = true, }, },
        OrganizeSortByCabinet = { _kind = "string", Value = "", },
    }
    -- A string setting's TrySetValue: false for a value equal to the current one (SettingEntry.TrySetValue).
    function env.settings.OrganizeSortByCabinet.TrySetValue(v)
        if v == env.settings.OrganizeSortByCabinet.Value then return false end
        env.settings.OrganizeSortByCabinet.Value = v
        return true
    end
    function env.settings.Hotkey.IsHit() return env.settings.Hotkey.hit end
    function env.settings.OrganizeSort.TrySetValue(v)
        if not env.settings.OrganizeSort._options[v] then return false end
        env.settings.OrganizeSort.Value = v
        return true
    end
    env.saved_settings = {}
    SettingBase = { Boolean = { _kind = "bool", }, String = { _kind = "string", }, }
    SettingControl = { _kind = "control", }
    SettingRangeBase = { Int32 = { _kind = "rangeInt", }, }
    SettingList = { String = { _kind = "listString", }, }
    ConfigService = {
        TryGetConfig = function(kind, package, name)
            local setting = env.settings[name]
            if package ~= env.package or setting == nil or kind == nil or kind._kind ~= setting._kind then
                return false, nil
            end
            return true, setting
        end,
        SaveConfigValue = function(setting)
            env.saved_settings[#env.saved_settings + 1] = setting
        end,
    }

    -- Patch runner helper mirroring LuaPatcherService (with DynValue.IsVoid check!)
    function env.call_patched(class_name, method, instance, param_dict, orig_fn)
        local before_key = class_name .. "." .. method .. ".Before"
        local after_key = class_name .. "." .. method .. ".After"
        local ptable = setmetatable({
            PreventExecution = false,
            OriginalReturnValue = nil,
        }, {
            __index = function(_, k) return param_dict[k] end,
            __newindex = function(t, k, v)
                if k == "PreventExecution" or k == "OriginalReturnValue" then
                    rawset(t, k, v)
                else
                    param_dict[k] = v
                end
            end,
        })
        if env.patches[before_key] ~= nil then
            for _, cb in pairs(env.patches[before_key]) do
                cb(instance, ptable)
                if ptable.PreventExecution then return nil end
            end
        end
        local result = orig_fn()
        ptable.OriginalReturnValue = result
        if env.patches[after_key] ~= nil then
            for _, cb in pairs(env.patches[after_key]) do
                local packed = table.pack(cb(instance, ptable))
                if packed.n > 0 then
                    result = packed[1]
                end
            end
        end
        return result
    end

    -- Domain constructors: Prefab, Item, SoldItem, SoldEntity, PurchasedItem, CargoManager, Store
    function env.new_prefab(id, sell_price, allow_broken)
        local p = {
            _clr_type = "Barotrauma.ItemPrefab",
            Identifier = id,
            Name = id,
            CanBeSold = true,
            AllowSellingWhenBroken = allow_broken == true,
            -- ItemPrefab.Category, a [Flags] MapEntityCategory that reaches Lua as its number (MoonSharp's
            -- ClrToScriptConversions.ObjectToDynValue; LuaCs registers no top-level game enum (DefaultLuaRegistrar
            -- skips enums), and MapEntityCategory is not nested in a registered type): Misc (0x8000), the game's
            -- default for an item that names none (ItemPrefab.cs:1028-1029).
            Category = 0x8000,
            _price = sell_price or 100,
        }
        function p.GetPriceInfo(_store_info)
            return { Price = p._price, }
        end
        return p
    end

    function env.item_inventory(draw, accessible)
        return {
            _clr_type = "Barotrauma.ItemInventory",
            Container = { _clr_type = "Barotrauma.Items.Components.ItemContainer", DrawInventory = draw,
                IsAccessible = function() return accessible end, },
        }
    end

    function env.new_item(prefab, opts_item)
        opts_item = opts_item or {}
        env.next_id = env.next_id + 1
        local cond = opts_item.condition or 100
        local it = {
            _clr_type = "Barotrauma.Item",
            ID = opts_item.id or env.next_id,
            Prefab = prefab,
            Quality = opts_item.quality or 0,
            ConditionPercentage = cond,
            Condition = cond,
            Removed = opts_item.removed == true,
            DisallowSelling = opts_item.disallow == true,
            IsPlayerTeamInteractable = opts_item.interactable ~= false,
            Container = opts_item.container,
            _owner = opts_item.owner,
            _components = opts_item.components or {},
        }
        function it.GetRootInventoryOwner() return it._owner end
        return setmetatable(it, {
            __index = function(t, key)
                if key == "Components" then return make_iter(t._components) end
                -- Item.ContainedItems (Item.cs:1641): the items in the item's own inventories.
                if key == "ContainedItems" then return make_iter(rawget(t, "_contained") or {}) end
                -- Item.ParentInventory of an item inside another: the ItemInventory of the ItemContainer that
                -- holds it (ItemInventory.Container). A container double sets _inventory; by default its
                -- inventory is shown (DrawInventory) and open (ItemContainer.IsAccessible).
                if key == "ParentInventory" then
                    local holder = rawget(t, "Container")
                    if holder == nil then return nil end
                    return rawget(holder, "_inventory") or env.item_inventory(true, true)
                end
                return rawget(t, key)
            end,
        })
    end

    function env.new_purchased_item(prefab, qty)
        return {
            _clr_type = "Barotrauma.PurchasedItem",
            ItemPrefab = prefab,
            ItemPrefabIdentifier = prefab.Identifier,
            Quantity = qty,
        }
    end

    function env.new_sold_item(prefab, id, removed, origin)
        local si = {
            _clr_type = "Barotrauma.SoldItem",
            ItemPrefab = prefab,
            ID = id,
            Removed = removed == true,
            Origin = origin,
            _set_id_errors = 0,
        }
        function si.SetItemId(new_id)
            if env.fail_set_item_id then
                error("simulated SetItemId failure")
            end
            if si.ID ~= 0 then
                si._set_id_errors = si._set_id_errors + 1
                error("SoldItem.ID already set")
            end
            si.ID = new_id
        end
        return si
    end

    function env.new_sold_entity(prefab, item, status)
        local se = {
            _clr_type = "Barotrauma.CargoManager+SoldEntity",
            Item = item,
            ItemPrefab = item and item.Prefab or prefab,
            Status = status,
            _set_item_errors = 0,
        }
        function se.SetItem(new_item)
            if se.Item ~= nil then
                se._set_item_errors = se._set_item_errors + 1
                error("SoldEntity.Item already set")
            end
            se.Item = new_item
        end
        return se
    end

    function env.new_store_info(id, balance, requested_prefabs)
        local info = {
            _clr_type = "Barotrauma.Location+StoreInfo",
            Identifier = id,
            Balance = balance or 10000,
            RequestedGoods = requested_prefabs or {},
            DisplayName = RawLString("Store " .. tostring(id)),
            -- A store's own price for an item type ({ [identifier] = price }, the store's PriceInfo of the item
            -- prefab's per-store prices); 0: the store has no price (GetAdjustedItemSellPrice returns 0 when
            -- GetPriceInfo gives none, Location.cs:549-556). Else the prefab's price.
            _prices = {},
            price_asks = 0,
        }
        function info.GetAdjustedItemSellPrice(prefab)
            info.price_asks = info.price_asks + 1
            local own = info._prices[prefab.Identifier]
            if own ~= nil then return own end
            return prefab._price
        end
        return info
    end

    function env.new_world(store_info, inv_items, sub_items, extra_owned)
        local controlled = {
            _clr_type = "Barotrauma.Character",
            Inventory = {
                FindAllItems = function(_pred, _rec)
                    if env.fail_crew_scan then error("simulated crew scan failure") end
                    return make_iter(inv_items)
                end,
            },
        }
        Character = { Controlled = controlled, }
        local sub_scan_counter = { count = 0, }
        Submarine = {
            MainSub = {
                GetItems = function(_connected)
                    sub_scan_counter.count = sub_scan_counter.count + 1
                    if env.fail_sub_scan then error("simulated sub scan failure") end
                    return make_iter(sub_items)
                end,
            },
        }
        local crew_manager = {
            _clr_type = "Barotrauma.CrewManager",
            GetCharacters = function()
                return make_iter({ controlled, })
            end,
        }
        local campaign = {
            _clr_type = "Barotrauma.CampaignMode",
            CrewManager = crew_manager,
            BankBalance = 0,
            ShowCampaignUI = true,
        }
        local campaign_ui = {
            _clr_type = "Barotrauma.CampaignUI",
            Campaign = campaign,
            SelectedTab = InteractionType.Store,
        }
        campaign.CampaignUI = campaign_ui
        Game.GameSession = { CrewManager = crew_manager, Campaign = campaign, }

        local cm_raw = {
            _clr_type = "Barotrauma.CargoManager",
            _sell_crate = {}, -- store_id -> array of PurchasedItem
            _sub_crate = {}, -- store_id -> array of PurchasedItem
            _sold_items = {}, -- store_id -> array of SoldItem
            _sold_entities = {}, -- array of SoldEntity
            _buy_crate = {}, -- store_id -> array of PurchasedItem
            _reject_crate_add = false,
            _stores = { [store_info.Identifier] = store_info, },
        }
        -- The campaign's map and its current location (CampaignMode.Map, Map.CurrentLocation), whose Stores
        -- (Dictionary<Identifier, StoreInfo>, Location.cs) reach Lua as a table (an unregistered dictionary,
        -- MoonSharp's IDictionary conversion); the same stores the SellItems mirror pays from. env.add_store adds one.
        local location = { _clr_type = "Barotrauma.Location", Stores = { [store_info.Identifier] = store_info, }, }
        campaign.Map = { _clr_type = "Barotrauma.Map", CurrentLocation = location, }
        campaign.CargoManager = nil -- set below, once cm exists

        local function get_list_in(dict, key)
            local sid = type(key) == "table" and key.Identifier or tostring(key)
            dict[sid] = dict[sid] or {}
            return dict[sid]
        end

        local function is_item_sellable(item, confirmed_entities, undetermined)
            if item.Removed or not item.Prefab.CanBeSold or item.DisallowSelling then return false end
            if not item.Prefab.AllowSellingWhenBroken and item.ConditionPercentage < 90 then return false end
            for _, se in ipairs(confirmed_entities) do
                if se.Item == item then return false end
            end
            local u = undetermined and undetermined[item.Prefab.Identifier] or 0
            if u > 0 then
                undetermined[item.Prefab.Identifier] = u - 1
                return false
            end
            -- CargoManager.IsItemSellable, CargoManager.cs:860-891. Each container up the chain: its own
            -- ItemContainer (a double's _inventory, else a shown and open one) must be drawn and accessible, so a
            -- gene combined into another (allowaccess="false") is not sellable.
            local holder = rawget(item, "Container")
            while holder ~= nil do
                local inv = rawget(holder, "_inventory")
                if inv ~= nil and (not inv.Container.DrawInventory or not inv.Container.IsAccessible()) then
                    return false
                end
                holder = rawget(holder, "Container")
            end
            -- An item with its own inventory (_inventory or _contained) sells empty; or when its container has
            -- RemoveContainedItemsOnDeconstruct and nothing in it can be sold; else only once every item in it is
            -- a confirmed sold entity. So vanilla does not sell the host of a combined gene.
            local contained = rawget(item, "_contained")
            if rawget(item, "_inventory") ~= nil or contained ~= nil then
                contained = contained or {}
                if #contained == 0 then return true end
                local own = rawget(item, "_inventory")
                local all_unsellable = true
                for _, it in ipairs(contained) do
                    if it.Prefab.CanBeSold and not it.DisallowSelling then all_unsellable = false end
                end
                if own ~= nil and own.Container.RemoveContainedItemsOnDeconstruct == true and all_unsellable then
                    return true
                end
                for _, it in ipairs(contained) do
                    local sold = false
                    for _, se in ipairs(confirmed_entities) do
                        if se.Item == it then sold = true end
                    end
                    if not sold then return false end
                end
            end
            return true
        end

        local function get_confirmed_entities()
            local out = {}
            for _, se in ipairs(cm_raw._sold_entities) do
                if se.Status ~= SellStatus.Unconfirmed then
                    out[#out + 1] = se
                end
            end
            return out
        end

        local cm = setmetatable({}, {
            __index = function(_, key)
                if key == "SoldItems" then
                    local by_store = {}
                    for sid, list in pairs(cm_raw._sold_items) do
                        by_store[sid] = make_iter(list)
                    end
                    return make_dict_iter(by_store)
                elseif key == "SoldEntities" then
                    return make_iter(cm_raw._sold_entities)
                end
                return cm_raw[key]
            end,
        })
        campaign.CargoManager = cm
        function env.add_store(info)
            cm_raw._stores[info.Identifier] = info
            location.Stores[info.Identifier] = info
        end
        env.location = location
        -- LuaCs's Game.Client (the GameClient): SendCampaignState as env.send_campaign_state below; Game.ServerSettings
        -- (LuaGame.ServerSettings): env.server_settings, nil until a test sets it.
        Game.Client = { _clr_type = "Barotrauma.Networking.GameClient",
            SendCampaignState = function() return env.send_campaign_state() end, }
        Game.ServerSettings = env.server_settings

        function cm_raw.GetSellableItems(ch)
            return env.call_patched("Barotrauma.CargoManager", "GetSellableItems", cm, { character = ch, }, function()
                local confirmed = get_confirmed_entities()
                local out = {}
                for _, it in ipairs(inv_items) do
                    if is_item_sellable(it, confirmed, nil) then
                        out[#out + 1] = it
                    end
                end
                return make_iter(out)
            end)
        end

        function cm_raw.GetSellableItemsFromSub()
            return env.call_patched("Barotrauma.CargoManager", "GetSellableItemsFromSub", cm, {}, function()
                local confirmed = get_confirmed_entities()
                local undetermined = {}
                for _, se in ipairs(cm_raw._sold_entities) do
                    if se.Item == nil then
                        local pid = se.ItemPrefab.Identifier
                        undetermined[pid] = (undetermined[pid] or 0) + 1
                    end
                end
                local out = {}
                for _, it in ipairs(sub_items) do
                    if is_item_sellable(it, confirmed, undetermined) then
                        out[#out + 1] = it
                    end
                end
                return make_iter(out)
            end)
        end

        function cm_raw.GetSellCrateItems(store_or_id)
            return make_iter(get_list_in(cm_raw._sell_crate, store_or_id))
        end

        function cm_raw.GetSellCrateItem(store_or_id, prefab)
            for _, pi in ipairs(get_list_in(cm_raw._sell_crate, store_or_id)) do
                if pi.ItemPrefab == prefab then return pi end
            end
            return nil
        end

        function cm_raw.GetSubCrateItems(store_or_id)
            return make_iter(get_list_in(cm_raw._sub_crate, store_or_id))
        end

        function cm_raw.GetSubCrateItem(store_or_id, prefab)
            for _, pi in ipairs(get_list_in(cm_raw._sub_crate, store_or_id)) do
                if pi.ItemPrefab == prefab then return pi end
            end
            return nil
        end

        function cm_raw.GetSoldItems(store_or_id, _create)
            return make_iter(get_list_in(cm_raw._sold_items, store_or_id))
        end

        local function modify_crate(crate_dict, sid, prefab, delta)
            if delta > 0 and cm_raw._reject_crate_add then return end
            local list = get_list_in(crate_dict, sid)
            for i, pi in ipairs(list) do
                if pi.ItemPrefab == prefab then
                    pi.Quantity = pi.Quantity + delta
                    if pi.Quantity < 1 then table.remove(list, i) end
                    return
                end
            end
            if delta > 0 then
                list[#list + 1] = env.new_purchased_item(prefab, delta)
            end
        end

        -- CargoManager.ModifyItemQuantityInSubSellCrate (CargoManager.cs:562-585), without its entry limits.
        function cm_raw.ModifyItemQuantityInSubSellCrate(sid, prefab, delta)
            modify_crate(cm_raw._sub_crate, sid, prefab, delta)
        end

        -- Vanilla CargoManager.SellItems mirror (CargoManager.cs:274-361)
        function cm_raw.SellItems(sid, items_to_sell_list, selling_mode)
            local params = {
                storeIdentifier = sid,
                itemsToSell = make_iter(items_to_sell_list),
                sellingMode = selling_mode,
            }
            return env.call_patched("Barotrauma.CargoManager", "SellItems", cm, params, function()
                local raw_source = (selling_mode == StoreTab.Sell)
                    and cm_raw.GetSellableItems(Character.Controlled)
                    or cm_raw.GetSellableItemsFromSub()
                local source = {}
                if type(raw_source) == "table" then
                    for i = 1, #raw_source do source[i] = raw_source[i] end
                else
                    for it in raw_source do source[#source + 1] = it end
                end

                local is_sp = not env.is_mp
                local store_obj = cm_raw._stores[sid]
                local sold_list = get_list_in(cm_raw._sold_items, sid)

                for _, pi in ipairs(items_to_sell_list) do
                    local total_price = pi.Quantity * store_obj.GetAdjustedItemSellPrice(pi.ItemPrefab)
                    if store_obj.Balance >= total_price then
                        local matching = {}
                        for _, it in ipairs(source) do
                            if it.Prefab.Identifier == pi.ItemPrefabIdentifier then
                                matching[#matching + 1] = it
                            end
                        end
                        local num2 = math.min(pi.Quantity, #matching)
                        local origin = (selling_mode ~= StoreTab.Sell) and SellOrigin.Submarine or SellOrigin.Character
                        if origin == SellOrigin.Character or is_sp then
                            for j = 1, num2 do
                                local it = matching[j]
                                sold_list[#sold_list + 1] = env.new_sold_item(it.Prefab, it.ID, is_sp, origin)
                                local status = is_sp and SellStatus.Confirmed or SellStatus.Local
                                cm_raw._sold_entities[#cm_raw._sold_entities + 1] = env.new_sold_entity(it.Prefab, it, status)
                                if is_sp then
                                    it.Removed = true
                                    env.removed_queue[#env.removed_queue + 1] = it
                                end
                            end
                        else
                            for _ = 1, num2 do
                                sold_list[#sold_list + 1] = env.new_sold_item(pi.ItemPrefab, 0, false, origin)
                                local se = env.new_sold_entity(pi.ItemPrefab, nil, SellStatus.Local)
                                cm_raw._sold_entities[#cm_raw._sold_entities + 1] = se
                            end
                        end
                        store_obj.Balance = store_obj.Balance - total_price
                        if is_sp then
                            campaign.BankBalance = campaign.BankBalance + total_price
                        end
                        local crate_dict = (selling_mode == StoreTab.Sell) and cm_raw._sell_crate or cm_raw._sub_crate
                        modify_crate(crate_dict, sid, pi.ItemPrefab, -pi.Quantity)
                    end
                end
            end)
        end

        -- Vanilla CargoManager.SetSoldItems mirror (CargoManager.cs:193-250)
        function cm_raw.SetSoldItems(server_sold_by_store)
            cm_raw._sold_items = {}
            for sid, list in pairs(server_sold_by_store) do
                local copy = {}
                for i = 1, #list do copy[i] = list[i] end
                cm_raw._sold_items[sid] = copy
            end
            local function match(si, se, match_id)
                if si.ItemPrefab ~= se.ItemPrefab then return false end
                if match_id and (se.Item == nil or si.ID ~= se.Item.ID) then return false end
                return true
            end
            for _, se in ipairs(cm_raw._sold_entities) do
                if se.Status ~= SellStatus.Confirmed then
                    local found = false
                    for _, list in pairs(cm_raw._sold_items) do
                        for _, si in ipairs(list) do
                            if match(si, se, true) then found = true break end
                        end
                        if found then break end
                    end
                    se.Status = found and SellStatus.Confirmed or SellStatus.Unconfirmed
                end
            end
            for _, list in pairs(cm_raw._sold_items) do
                for _, si in ipairs(list) do
                    if si.Origin == SellOrigin.Submarine then
                        for _, se in ipairs(cm_raw._sold_entities) do
                            if se.Item == nil and match(si, se, false) then
                                for _, it in ipairs(sub_items) do
                                    if it.ID == si.ID then
                                        se.SetItem(it)
                                        se.Status = SellStatus.Confirmed
                                        break
                                    end
                                end
                                break
                            end
                        end
                    end
                end
            end
        end

        -- Build Store stub with GUIListBoxes and DealsGroups
        local function make_list_box()
            local lb_rt = GUI.RectTransform(Point(460, 500), nil)
            local lb = new_gui_component("Barotrauma.GUIListBox", lb_rt)
            local content_rt = GUI.RectTransform(Point(460, 500), lb_rt)
            lb.Content = new_gui_component("Barotrauma.GUIFrame", content_rt)
            lb.BarScroll = 0.25
            lb.recalc_calls = 0
            lb.scroll_updates = 0
            function lb.RecalculateChildren() lb.recalc_calls = lb.recalc_calls + 1 end
            function lb.UpdateScrollBarSize() lb.scroll_updates = lb.scroll_updates + 1 end
            return lb
        end

        local row_h = env.vanilla_row_height or math.floor(env.y_scale * 80)

        local function make_deals_group(parent_list)
            local deals_init_h = row_h + 3
            local parent_frame = new_gui_component(
                "Barotrauma.GUIFrame",
                GUI.RectTransform(Point(460, deals_init_h), parent_list.Content.RectTransform)
            )
            parent_frame.UserData = "deals"
            local lg = GUI.LayoutGroup(GUI.RectTransform(Point(460, deals_init_h), parent_frame.RectTransform), false)
            local hdr = GUI.LayoutGroup(GUI.RectTransform(Point(437, row_h), lg.RectTransform), true)
            hdr.UserData = "header"
            local div = new_gui_component("Barotrauma.GUIFrame", GUI.RectTransform(Point(460, 3), lg.RectTransform))
            div.UserData = "divider"
            return lg
        end

        local buy_list = make_list_box()
        local sell_list = make_list_box()
        local sell_sub_list = make_list_box()
        local crate_buy_list = make_list_box()
        local crate_sell_list = make_list_box()
        local crate_sub_list = make_list_box()
        local req_group = make_deals_group(sell_list)
        local req_sub_group = make_deals_group(sell_sub_list)

        local store_raw = {
            _clr_type = "Barotrauma.Store",
            storeBuyList = buy_list,
            storeSellList = sell_list,
            storeSellFromSubList = sell_sub_list,
            storeRequestedGoodGroup = req_group,
            storeRequestedSubGoodGroup = req_sub_group,
            shoppingCrateBuyList = crate_buy_list,
            shoppingCrateSellList = crate_sell_list,
            shoppingCrateSellFromSubList = crate_sub_list,
            campaignUI = campaign_ui,
            needsRefresh = false,
            needsItemsToSellRefresh = false,
            ActiveStore = store_info,
            CargoManager = cm,
            HasSellInventoryPermissions = true,
            HasSellSubPermissions = true,
            _owned_items = {},
            _owned_label_width = 260,
        }

        local store = setmetatable({}, {
            __index = function(_, key)
                if key == "OwnedItems" then
                    return make_dict_iter(store_raw._owned_items)
                end
                return store_raw[key]
            end,
            __newindex = function(_, key, val)
                store_raw[key] = val
            end,
        })
        campaign_ui.Store = store

        local function create_row(parent_comp, pi)
            local frame = new_gui_component("Barotrauma.GUIFrame", GUI.RectTransform(Point(460, row_h), parent_comp.RectTransform))
            frame.UserData = pi
            local top_lg = GUI.LayoutGroup(GUI.RectTransform(Point(437, row_h), frame.RectTransform, GUI.Anchor.Center), true)
            local owned_tb = GUI.TextBlock(
                GUI.RectTransform(Point(store_raw._owned_label_width, 24), top_lg.RectTransform),
                RichString.Plain(RawLString("")),
                nil,
                stub_font,
                GUI.Alignment.Left
            )
            owned_tb.UserData = "owned"
            return frame, owned_tb
        end

        function store_raw.SetOwnedText(frame, owned_label)
            local params = { itemComponent = frame, ownedLabel = owned_label, }
            env.call_patched("Barotrauma.Store", "SetOwnedText", store, params, function()
                local label = owned_label or frame.FindChild("owned", true)
                local pi = frame.UserData
                local q = store_raw._owned_items[pi.ItemPrefab]
                -- campaignstore.owned "Owned: [amount]" and campaignstore.ownedspecific
                -- "Owned: [nonempty] ([total])" (Content/Texts/English/EnglishVanilla.xml:8032, 8040)
                local all_non_empty = q ~= nil and q.NonEmpty >= q.Total
                local text = ""
                if q ~= nil and q.Total > 0 then
                    text = all_non_empty and ("Owned: " .. tostring(q.Total))
                        or ("Owned: " .. tostring(q.NonEmpty) .. " (" .. tostring(q.Total) .. ")")
                end
                local tip = pi.ItemPrefab.Name
                if q ~= nil then
                    tip = tip .. (all_non_empty and ("\n\n" .. text)
                        or ("\n\nNon-empty owned: " .. tostring(q.NonEmpty) .. "\nTotal owned: " .. tostring(q.Total)))
                end
                frame.ToolTip = RichString.Rich(RawLString(tip))
                if label ~= nil then
                    label.Text = RichString.Plain(RawLString(text))
                end
            end)
        end

        function store_raw.UpdateOwnedItems()
            env.call_patched("Barotrauma.Store", "UpdateOwnedItems", store, {}, function()
                store_raw._owned_items = {}
                local function add_one(prefab, empty)
                    local cur = store_raw._owned_items[prefab]
                    if cur == nil then
                        cur = { Total = 0, NonEmpty = 0, }
                        store_raw._owned_items[prefab] = cur
                    end
                    cur.Total = cur.Total + 1
                    if not empty then
                        cur.NonEmpty = cur.NonEmpty + 1
                    end
                end
                -- Sub filter of Store.UpdateOwnedItems (Store.cs:2026-2040).
                local function is_vanilla_sub_owned(it)
                    if it.Removed then return false end
                    for _, comp in ipairs(it._components) do
                        if comp._clr_type == "Barotrauma.Items.Components.Holdable" and comp.Attachable and comp.Attached then
                            return false
                        end
                        if comp._clr_type == "Barotrauma.Items.Components.Wire" then
                            for _, conn in pairs(comp._slots or {}) do
                                if conn ~= nil then return false end
                            end
                        end
                    end
                    local cur = it
                    while cur ~= nil do
                        if not cur.IsPlayerTeamInteractable then return false end
                        cur = cur.Container
                    end
                    local owner = it._owner
                    return not (owner ~= nil and owner._clr_type == "Barotrauma.Character")
                end
                for _, it in ipairs(sub_items) do
                    if is_vanilla_sub_owned(it) then
                        add_one(it.Prefab)
                    end
                end
                for _, it in ipairs(inv_items) do
                    if not it.Removed then add_one(it.Prefab) end
                end
                for _, pair in ipairs(extra_owned or {}) do
                    for _ = 1, pair.qty do add_one(pair.prefab, pair.empty) end
                end
            end)
        end

        local function count_available(tab)
            local list = (tab == StoreTab.Sell) and cm_raw.GetSellableItems(Character.Controlled) or cm_raw.GetSellableItemsFromSub()
            local counts = {}
            local order = {}
            local by_id = {}
            for it in iter_any(list) do
                local pid = it.Prefab.Identifier
                if counts[pid] == nil then
                    counts[pid] = 0
                    order[#order + 1] = it.Prefab
                    by_id[pid] = it.Prefab
                end
                counts[pid] = counts[pid] + 1
            end
            return counts, order, by_id
        end

        local function is_requested(prefab)
            for _, p in ipairs(store_raw.ActiveStore.RequestedGoods) do
                if p == prefab then return true end
            end
            return false
        end

        function store_raw.ModifySellQuantity(pi, delta)
            if not store_raw.HasSellInventoryPermissions or store_raw._reject_modify then return false end
            if delta > 0 then
                local counts = count_available(StoreTab.Sell)
                local cur = cm_raw.GetSellCrateItem(store_raw.ActiveStore, pi.ItemPrefab)
                local next_q = (cur and cur.Quantity or 0) + delta
                if next_q > (counts[pi.ItemPrefab.Identifier] or 0) then return false end
            end
            modify_crate(cm_raw._sell_crate, store_raw.ActiveStore.Identifier, pi.ItemPrefab, delta)
            return true
        end

        function store_raw.ModifySellFromSubQuantity(pi, delta)
            if not store_raw.HasSellSubPermissions or store_raw._reject_modify then return false end
            if delta > 0 then
                local counts = count_available(StoreTab.SellSub)
                local cur = cm_raw.GetSubCrateItem(store_raw.ActiveStore, pi.ItemPrefab)
                local next_q = (cur and cur.Quantity or 0) + delta
                if next_q > (counts[pi.ItemPrefab.Identifier] or 0) then return false end
            end
            modify_crate(cm_raw._sub_crate, store_raw.ActiveStore.Identifier, pi.ItemPrefab, delta)
            if env.is_mp then
                env.send_campaign_state() -- Store.cs:2359
            end
            return true
        end

        local function refresh_list(tab, list_box, deals_group, method_name)
            env.call_patched("Barotrauma.Store", method_name, store, {}, function()
                local counts, prefabs = count_available(tab)
                local seen = {}
                local function ensure_row(prefab, avail)
                    seen[prefab] = true
                    local parent = is_requested(prefab) and deals_group or list_box.Content
                    local crate_pi = (tab == StoreTab.Sell)
                        and cm_raw.GetSellCrateItem(store_raw.ActiveStore, prefab)
                        or cm_raw.GetSubCrateItem(store_raw.ActiveStore, prefab)
                    local rem = math.max(avail - (crate_pi and crate_pi.Quantity or 0), 0)
                    local existing = nil
                    for _, c in ipairs(parent._children) do
                        if c.UserData ~= nil and c.UserData._clr_type == "Barotrauma.PurchasedItem"
                            and c.UserData.ItemPrefab == prefab then
                            existing = c
                            break
                        end
                    end
                    if existing == nil then
                        local frame, owned_tb = create_row(parent, env.new_purchased_item(prefab, rem))
                        store_raw.SetOwnedText(frame, owned_tb)
                    else
                        existing.UserData.Quantity = rem
                        store_raw.SetOwnedText(existing, nil)
                    end
                end
                for _, p in ipairs(prefabs) do ensure_row(p, counts[p.Identifier]) end
                for _, p in ipairs(store_raw.ActiveStore.RequestedGoods) do
                    if not seen[p] then ensure_row(p, 0) end
                end
            end)
        end

        function store_raw.RefreshStoreBuyRow(prefab, qty)
            local frame, owned_tb = create_row(buy_list.Content, env.new_purchased_item(prefab, qty))
            store_raw.SetOwnedText(frame, owned_tb)
            return frame
        end

        function store_raw.RefreshStoreSellList()
            refresh_list(StoreTab.Sell, sell_list, req_group, "RefreshStoreSellList")
        end

        function store_raw.RefreshStoreSellFromSubList()
            refresh_list(StoreTab.SellSub, sell_sub_list, req_sub_group, "RefreshStoreSellFromSubList")
        end

        function store_raw.RefreshShoppingCrateList(tab)
            local list_box = (tab == StoreTab.Buy and crate_buy_list)
                or (tab == StoreTab.Sell and crate_sell_list)
                or crate_sub_list
            local crate_dict = (tab == StoreTab.Sell and cm_raw._sell_crate)
                or (tab == StoreTab.SellSub and cm_raw._sub_crate)
                or cm_raw._buy_crate
            local ok_crate_items = get_list_in(crate_dict, store_raw.ActiveStore.Identifier)
            local params = { listBox = list_box, tab = tab, }
            env.call_patched("Barotrauma.Store", "RefreshShoppingCrateList", store, params, function()
                list_box.Content._children = {}
                for _, pi in ipairs(ok_crate_items) do
                    local frame, owned_tb = create_row(list_box.Content, pi)
                    store_raw.SetOwnedText(frame, owned_tb)
                end
            end)
        end

        local function find_live_item(id)
            for _, list in ipairs({ sub_items, inv_items, }) do
                for _, it in ipairs(list) do
                    if it.ID == id and not it.Removed then return it end
                end
            end
            return nil
        end

        -- Server model (opt-in), for one client, from the decompiled dedicated server: on every campaign
        -- state it first buys back its own non-Removed entries (BuyBackSoldItems, server_CargoManager.cs:
        -- 118-136; server_MultiPlayerCampaign.cs:1227-1235), then sells the client's entries (SellItems,
        -- server_CargoManager.cs:138-180): skip Removed; ID 0 from the sub picks a live copy that no entry
        -- names; remove the item when it exists; pay for every processed entry. Merchant balance is not
        -- modelled.
        local function server_receive(wire_by_store)
            local server = env.server
            for _, list in pairs(server.sold) do
                for i = #list, 1, -1 do
                    if not list[i].removed then
                        server.wallet = server.wallet - list[i].price
                        table.remove(list, i)
                    end
                end
            end
            for sid, entries in pairs(wire_by_store) do
                server.sold[sid] = server.sold[sid] or {}
                for _, e in ipairs(entries) do
                    local skip = e.removed
                    if not skip and e.origin == SellOrigin.Submarine and e.id == 0 then
                        local picked = nil
                        for _, it in ipairs(sub_items) do
                            if not it.Removed and it.Prefab == e.prefab_ref then
                                local named = false
                                for _, other in ipairs(entries) do
                                    if other.prefab_ref == it.Prefab and other.id == it.ID then named = true end
                                end
                                if not named then picked = it break end
                            end
                        end
                        if picked == nil then skip = true else e.id = picked.ID end
                    end
                    if not skip then
                        local it = find_live_item(e.id)
                        if it ~= nil then
                            e.removed = true
                            it.Removed = true
                            server.removed_items[#server.removed_items + 1] = it
                        end
                        local list = server.sold[sid]
                        list[#list + 1] = e
                        server.wallet = server.wallet + e.price
                    end
                end
            end
        end

        local game_client = { _clr_type = "Barotrauma.Networking.GameClient", }

        -- GameClient.SendCampaignState: MultiPlayerCampaign.ClientWrite serialises every store's SoldItems
        -- (ID, Removed, Origin; MultiPlayerCampaign.cs:1438-1452), then ClientPeer.Send sends it
        -- (.ref/GameClient.SendCampaignState.il.txt). Lua After patches run once the message is sent.
        function env.send_campaign_state()
            local wire = {}
            env.call_patched("Barotrauma.Networking.GameClient", "SendCampaignState", game_client, {}, function()
                for sid, list in pairs(cm_raw._sold_items) do
                    local entries = {}
                    for _, si in ipairs(list) do
                        entries[#entries + 1] = {
                            prefab = si.ItemPrefab.Identifier,
                            prefab_ref = si.ItemPrefab,
                            id = si.ID,
                            removed = si.Removed == true,
                            origin = si.Origin,
                            price = si.ItemPrefab._price,
                        }
                    end
                    wire[sid] = entries
                end
            end)
            env.all_sends[#env.all_sends + 1] = wire
            if env.server_model then
                -- The server reads its own copy of the message.
                local copy = {}
                for sid, entries in pairs(wire) do
                    copy[sid] = {}
                    for i, e in ipairs(entries) do
                        local c = {}
                        for k, v in pairs(e) do c[k] = v end
                        copy[sid][i] = c
                    end
                end
                server_receive(copy)
            end
            return wire
        end

        -- Simulates Store.SellItems: calls CargoManager.SellItems then SendCampaignState (Store.cs:2535-2536).
        -- sent_campaign_states keeps the active store's SoldItems from each sale send only.
        function store_raw.SellItems(tab)
            local crate_dict = (tab == StoreTab.Sell) and cm_raw._sell_crate or cm_raw._sub_crate
            local copy = {}
            for _, pi in ipairs(get_list_in(crate_dict, store_raw.ActiveStore.Identifier)) do
                copy[#copy + 1] = env.new_purchased_item(pi.ItemPrefab, pi.Quantity)
            end
            cm_raw.SellItems(store_raw.ActiveStore.Identifier, copy, tab)
            if env.is_mp then
                local wire = env.send_campaign_state()
                env.sent_campaign_states[#env.sent_campaign_states + 1] = wire[store_raw.ActiveStore.Identifier] or {}
            end
        end

        -- Store.Update while the store tab is shown (Store.cs:2673-2690): consumes the refresh flags.
        function store_raw.Update()
            if store_raw.ActiveStore == nil then return end
            store_raw.needsItemsToSellRefresh = false -- the stub's sellable lists are always current
            if store_raw.needsRefresh then
                store_raw.needsRefresh = false
                store_raw.UpdateOwnedItems()
                store_raw.RefreshShoppingCrateList(StoreTab.Sell)
                store_raw.RefreshStoreSellList()
                store_raw.RefreshShoppingCrateList(StoreTab.SellSub)
                store_raw.RefreshStoreSellFromSubList()
            end
        end

        return {
            store = store,
            store_raw = store_raw,
            cm = cm,
            cm_raw = cm_raw,
            campaign = campaign,
            modify_crate = modify_crate,
            sub_scan_counter = sub_scan_counter,
        }
    end

    -- LuaCs runs init.lua with the mod's folder and a table describing the mod (LuaScriptManagementService
    -- .ExecuteLoadedScripts: OwnerPackage.Dir, the mod table with Package).
    function env.load_mod()
        local chunk, err = loadfile(init_path)
        assert(chunk, err)
        chunk(mod_dir, { Package = env.package, Name = env.package.Name, Path = mod_dir, })
    end

    return env
end

local function find_row(container, prefab)
    for _, c in ipairs(container._children) do
        if c.UserData ~= nil and c.UserData._clr_type == "Barotrauma.PurchasedItem"
            and c.UserData.ItemPrefab == prefab then
            return c
        end
    end
    return nil
end

-- Test S5: Server side does nothing ---------------------------------------------------------------

run_test("S5: SERVER side does nothing", function()
    local env = new_env({ server = true, })
    env.load_mod()
    eq("no patches on server", env.count_patches(), 0)
    eq("no hooks on server", next(env.hooks), nil)
    eq("no logs on server", #env.logs, 0)
end)

-- Test S4: Missing member / patch failure -> full rollback, pure vanilla, one log line ------------

run_test("S4: missing SoldItem.SetItemId rolls back cleanly to pure vanilla", function()
    local env = new_env({ missing_member = "Barotrauma.SoldItem.SetItemId", })
    env.load_mod()
    eq("inactive on missing member", Quartermaster.store.is_active(), false)
    eq("zero patches remain", env.count_patches(), 0)
    -- The store registers no roundEnd hook; the only ones are the tablet's and Organize's (each loads on its own).
    local round_end_hooks = {}
    for name in pairs(env.hooks.roundEnd or {}) do round_end_hooks[#round_end_hooks + 1] = name end
    table.sort(round_end_hooks)
    eq("no store roundEnd hook registered: only the tablet's and Organize's", table.concat(round_end_hooks, ","),
        "Quartermaster.organize.roundEnd,Quartermaster.tablet.roundEnd")
    eq("one clear log line, then the tablet-only load line", #env.logs, 2)
    check("log mentions disabled", env.logs[1]:find("disabled", 1, true) ~= nil)
    eq("the load line names the feature that loaded", env.logs[2], "[Quartermaster] loaded (v0.2.0): tablet, organize; disabled: store.")
end)

run_test("S4: missing StoreInfo.Identifier rolls back cleanly to pure vanilla", function()
    local env = new_env({ missing_member = "Barotrauma.Location+StoreInfo.Identifier", })
    env.load_mod()
    eq("inactive on missing store identifier", Quartermaster.store.is_active(), false)
    eq("zero patches remain without store identifier", env.count_patches(), 0)
end)

run_test("S4: mid-install Hook.Patch failure rolls back all earlier patches", function()
    local env = new_env({ fail_patch = "RefreshStoreSellFromSubList", })
    env.load_mod()
    eq("inactive on patch failure", Quartermaster.store.is_active(), false)
    eq("all earlier patches rolled back", env.count_patches(), 0)
    eq("one clear log line, then the tablet-only load line", #env.logs, 2)

    -- Verify store refresh shows no quality lines and selling behaves pure vanilla
    local knife = env.new_prefab("divingknife", 29)
    local store_info = env.new_store_info("outpost_merchant", 5000)
    local k_high = env.new_item(knife, { id = 201, quality = 3, condition = 100, })
    local k_low = env.new_item(knife, { id = 202, quality = 0, condition = 95, })
    local w = env.new_world(store_info, { k_high, k_low, }, {})
    w.store_raw.UpdateOwnedItems()
    w.store_raw.RefreshStoreSellList()
    local row = find_row(w.store_raw.storeSellList.Content, knife)
    check("knife row found", row ~= nil)
    eq("no quality group shown when inactive", row.FindChild("sbq_quality_group", false), nil)
    eq("vanilla row height", row.Rect.Height, 80)

    -- Vanilla sells first item in inventory order (k_high, ID 201)
    w.store_raw.ModifySellQuantity(env.new_purchased_item(knife, 1), 1)
    w.store_raw.SellItems(env.StoreTab.Sell)
    eq("vanilla sold first match", env.removed_queue[1].ID, 201)
end)

-- Test B1-B7 & S3: Singleplayer Sell + Requested Goods + Non-Quality Item + Buy Tab ---------------

run_test("SP Sell: B1-B7 UI, buttons, reconciliation, requested goods, B5 pick, B6 owned split", function()
    local env = new_env({ multiplayer = false, })
    env.load_mod()
    eq("active on client", Quartermaster.store.is_active(), true)
    eq("10 patches registered", env.count_patches(), 10)

    -- Data precondition: divingknife carries Quality and is only sellable at >= 90% condition.
    local knife = env.new_prefab("divingknife", 29, false)
    local bandage = env.new_prefab("bandage", 15, false) -- non-quality item (Quality = 0 only)
    local req_wrench = env.new_prefab("wrench", 20, false) -- requested good with 2 qualities
    local store_info = env.new_store_info("merchant_1", 5000, { req_wrench, })

    local inv = {
        env.new_item(knife, { id = 301, quality = 0, condition = 100, }),
        env.new_item(knife, { id = 302, quality = 0, condition = 92, }),
        env.new_item(knife, { id = 303, quality = 3, condition = 100, }),
        env.new_item(knife, { id = 304, quality = 3, condition = 91, }),
        env.new_item(knife, { id = 305, quality = 0, condition = 100, disallow = true, }), -- unsellable!
        env.new_item(knife, { id = 306, quality = 3, condition = 85, }), -- below 90%, unsellable!
        env.new_item(bandage, { id = 310, quality = 0, condition = 100, }),
        env.new_item(bandage, { id = 311, quality = 0, condition = 91, }),
        env.new_item(req_wrench, { id = 320, quality = 0, condition = 100, }),
        env.new_item(req_wrench, { id = 321, quality = 2, condition = 90, }),
    }
    -- 2 extra undelivered purchased Normal knives (tests B6: Normal = vanilla_total - high!)
    local w = env.new_world(store_info, inv, {}, { { prefab = knife, qty = 2, }, })
    w.store_raw.UpdateOwnedItems()

    -- B1: Buy tab row must NEVER show owned split or quality lines
    local buy_row = w.store_raw.RefreshStoreBuyRow(knife, 5)
    eq("B1 buy row no quality group", buy_row.FindChild("sbq_quality_group", false), nil)
    eq("B1 buy row vanilla owned text", buy_row.FindChild("owned", true).Text.SanitizedValue, "Owned: 8")

    -- Refresh Sell tab
    w.store_raw.RefreshStoreSellList()
    -- Idempotency check (B7): refreshing twice must not duplicate quality groups
    w.store_raw.RefreshStoreSellList()

    local knife_row, bandage_row = nil, nil
    for _, c in ipairs(w.store_raw.storeSellList.Content._children) do
        if c.UserData and c.UserData._clr_type == "Barotrauma.PurchasedItem" then
            if c.UserData.ItemPrefab == knife then knife_row = c end
            if c.UserData.ItemPrefab == bandage then bandage_row = c end
        end
    end
    check("knife row created", knife_row ~= nil)
    check("bandage row created", bandage_row ~= nil)

    -- B2: knife has 2 sellable qualities (Normal=2, Masterwork=2; disallow 305 & 85% 306 excluded)
    local qgroup = knife_row.FindChild("sbq_quality_group", false)
    check("knife has quality group", qgroup ~= nil)
    eq("knife has 2 quality lines", #qgroup._children, 2)
    eq("line 1 is Normal (lowest first)", qgroup._children[1]._children[1].Text.SanitizedValue, "Normal quality")
    eq("line 1 avail count is 2", qgroup._children[1]._children[2].Text.SanitizedValue, "2")
    eq("line 2 is Masterwork", qgroup._children[2]._children[1].Text.SanitizedValue, "Masterwork quality")
    eq("line 2 avail count is 2", qgroup._children[2]._children[2].Text.SanitizedValue, "2")
    check("knife row taller than vanilla", knife_row.Rect.Height > 80)

    -- B2: non-quality bandage has only 1 quality -> looks exactly like vanilla
    eq("bandage has no quality group", bandage_row.FindChild("sbq_quality_group", false), nil)
    eq("bandage vanilla height", bandage_row.Rect.Height, 80)

    -- B1/B7: requested goods group also gets quality lines and deals frame grows
    local req_row = nil
    for _, c in ipairs(w.store_raw.storeRequestedGoodGroup._children) do
        if c.UserData and c.UserData._clr_type == "Barotrauma.PurchasedItem" and c.UserData.ItemPrefab == req_wrench then
            req_row = c
        end
    end
    check("requested good has quality group", req_row ~= nil and req_row.FindChild("sbq_quality_group", false) ~= nil)
    check("deals parent resized to hold quality lines", w.store_raw.storeRequestedGoodGroup.Parent.Rect.Height > 163)

    -- B6: owned text split for knife: 6 inv + 2 undelivered = 8 total, 3 Masterwork -> 5 Normal, 3 Masterwork
    eq("B6 knife owned text", knife_row.FindChild("owned", true).Text.SanitizedValue, "Owned: 8 (5 Normal, 3 Masterwork)")
    -- Non-quality bandage has no copy above Normal -> vanilla owned text
    eq("B6 bandage vanilla owned text", bandage_row.FindChild("owned", true).Text.SanitizedValue, "Owned: 2")

    -- B3: click [+] on Masterwork line once
    local m_plus = qgroup._children[2].FindChild("sbq_q_plus", false)
    local m_minus = qgroup._children[2].FindChild("sbq_q_minus", false)
    eq("minus disabled at 0", m_minus.Enabled, false)
    eq("plus enabled at 0", m_plus.Enabled, true)
    eq("plus click succeeds", m_plus.OnClicked(), true)
    eq("crate quantity is now 1", w.cm_raw.GetSellCrateItem(store_info, knife).Quantity, 1)

    -- Refresh and verify chosen counts updated
    w.store_raw.RefreshStoreSellList()
    qgroup = knife_row.FindChild("sbq_quality_group", false)
    eq("normal chosen 0", qgroup._children[1].FindChild("sbq_q_count", false).Text.SanitizedValue, "0")
    eq("masterwork chosen 1", qgroup._children[2].FindChild("sbq_q_count", false).Text.SanitizedValue, "1")
    eq("masterwork minus enabled", qgroup._children[2].FindChild("sbq_q_minus", false).Enabled, true)

    -- B3: if crate rejects add (e.g. MaxSoldItemsPerList), choice must NOT desync
    w.cm_raw._reject_crate_add = true
    eq("rejected plus returns false", qgroup._children[2].FindChild("sbq_q_plus", false).OnClicked(), false)
    w.cm_raw._reject_crate_add = false
    eq("choice stayed 1 after rejection", Quartermaster.store.get_state().choices.sell.merchant_1.divingknife[3], 1)

    -- B4: external add via row's vanilla add button takes lowest free quality (Normal)
    w.store_raw.ModifySellQuantity(env.new_purchased_item(knife, 1), 1)
    w.store_raw.RefreshStoreSellList()
    qgroup = knife_row.FindChild("sbq_quality_group", false)
    eq("external add took normal", qgroup._children[1].FindChild("sbq_q_count", false).Text.SanitizedValue, "1")
    eq("masterwork still 1", qgroup._children[2].FindChild("sbq_q_count", false).Text.SanitizedValue, "1")

    -- Also add 1 bandage via vanilla path (tests single-quality lowest-condition-first)
    w.store_raw.ModifySellQuantity(env.new_purchased_item(bandage, 1), 1)

    -- B5: sell! Expect: knife ID 302 (Normal 92%), knife ID 304 (Masterwork 91%), bandage ID 311 (91%)
    local balance_before = store_info.Balance
    w.store_raw.SellItems(env.StoreTab.Sell)
    eq("removed 3 items", #env.removed_queue, 3)
    eq("removed knife 1 = Normal lowest cond (302)", env.removed_queue[1].ID, 302)
    eq("removed knife 2 = Masterwork lowest cond (304)", env.removed_queue[2].ID, 304)
    eq("removed bandage = lowest cond (311)", env.removed_queue[3].ID, 311)
    eq("money paid exact vanilla (2*29 + 15 = 73)", w.campaign.BankBalance, 73)
    eq("merchant balance exact vanilla", balance_before - store_info.Balance, 73)

    -- B4: choice dropped after sale
    eq("choice dropped after sale", Quartermaster.store.get_state().choices.sell, nil)
end)

-- Test F1 & F2 (per tab): Single player reorders only, never removes reused freed IDs -------------

run_test("F1/F2 SP Sell: reorders only, never excludes reused freed ID in SoldItems/SoldEntities", function()
    local env = new_env({ multiplayer = false, start_time = 100, })
    env.load_mod()

    local knife = env.new_prefab("divingknife", 29, false)
    local store_info = env.new_store_info("merchant_sp_f2", 5000)
    local inv = {
        env.new_item(knife, { id = 351, quality = 0, condition = 100, }),
        env.new_item(knife, { id = 352, quality = 3, condition = 95, }),
    }
    local w = env.new_world(store_info, inv, {})
    w.store_raw.RefreshStoreSellList()
    local row = find_row(w.store_raw.storeSellList.Content, knife)
    row.FindChild("sbq_quality_group", false)._children[2].FindChild("sbq_q_plus", false).OnClicked()

    -- Sale 1 removes knife 352; ID 352 stays in CargoManager.SoldItems and SoldEntities
    w.store_raw.SellItems(env.StoreTab.Sell)
    eq("SP Sell sale 1 removed 352", env.removed_queue[1].ID, 352)
    eq("SP Sell paid 29", w.campaign.BankBalance, 29)

    -- New knife spawns 1s later reusing freed ID 352 (Entity.cs:173 FindFreeId)
    env.now = 101
    local reused = env.new_item(knife, { id = 352, quality = 3, condition = 98, })
    inv[#inv + 1] = reused
    w.store_raw.RefreshStoreSellList()

    -- Must still be sellable, selectable, and removed on sale (not dropped while paying vanilla price!)
    local qgroup = row.FindChild("sbq_quality_group", false)
    check("reused ID 352 still forms 2-quality group", qgroup ~= nil and #qgroup._children == 2)
    eq("click Masterwork on reused ID 352", qgroup._children[2].FindChild("sbq_q_plus", false).OnClicked(), true)
    w.store_raw.SellItems(env.StoreTab.Sell)
    eq("SP Sell sale 2 removed reused knife object", #env.removed_queue, 2)
    eq("SP Sell sale 2 removed exact reused reference", env.removed_queue[2], reused)
    eq("SP Sell total bank balance exact vanilla (58)", w.campaign.BankBalance, 58)
end)

run_test("F1/F2 SP SellSub: reorders only, never excludes reused freed ID in SoldItems/SoldEntities", function()
    local env = new_env({ multiplayer = false, start_time = 100, })
    env.load_mod()

    local knife = env.new_prefab("divingknife", 29, false)
    local store_info = env.new_store_info("merchant_sp_sub_f2", 5000)
    local sub = {
        env.new_item(knife, { id = 361, quality = 0, condition = 100, }),
        env.new_item(knife, { id = 362, quality = 3, condition = 94, }),
    }
    local w = env.new_world(store_info, {}, sub)
    w.store_raw.RefreshStoreSellFromSubList()
    local row = find_row(w.store_raw.storeSellFromSubList.Content, knife)
    row.FindChild("sbq_quality_group", false)._children[2].FindChild("sbq_q_plus", false).OnClicked()

    w.store_raw.SellItems(env.StoreTab.SellSub)
    eq("SP SellSub sale 1 removed 362", env.removed_queue[1].ID, 362)

    -- New sub knife spawns 1s later reusing freed ID 362
    env.now = 101
    local reused = env.new_item(knife, { id = 362, quality = 3, condition = 97, })
    sub[#sub + 1] = reused
    w.store_raw.RefreshStoreSellFromSubList()

    local qgroup = row.FindChild("sbq_quality_group", false)
    check("reused sub ID 362 still forms 2-quality group", qgroup ~= nil and #qgroup._children == 2)
    eq("click Masterwork on reused sub ID 362", qgroup._children[2].FindChild("sbq_q_plus", false).OnClicked(), true)
    w.store_raw.SellItems(env.StoreTab.SellSub)
    eq("SP SellSub sale 2 removed reused knife object", #env.removed_queue, 2)
    eq("SP SellSub sale 2 removed exact reused reference", env.removed_queue[2], reused)
    eq("SP SellSub total bank balance exact vanilla (58)", w.campaign.BankBalance, 58)
end)

-- Test F3 & S2: Multiplayer SellSub back-to-back sales, SetSoldItems confirmation, 10s window -----

run_test("F3/S2 MP SellSub: sets SoldItem.ID + SoldEntity.Item before SendCampaignState, safe on 2nd sale & SetSoldItems", function()
    local env = new_env({ multiplayer = true, start_time = 100, })
    env.load_mod()
    eq("active on MP client", Quartermaster.store.is_active(), true)

    local knife = env.new_prefab("divingknife", 29, false)
    local store_info = env.new_store_info("merchant_mp", 5000)
    local sub = {
        env.new_item(knife, { id = 401, quality = 0, condition = 100, }),
        env.new_item(knife, { id = 402, quality = 0, condition = 95, }),
        env.new_item(knife, { id = 403, quality = 3, condition = 100, }),
        env.new_item(knife, { id = 404, quality = 3, condition = 92, }),
    }
    local w = env.new_world(store_info, {}, sub)
    w.store_raw.UpdateOwnedItems()
    w.store_raw.RefreshStoreSellFromSubList()

    -- Choose 1 Masterwork on SellSub tab
    local row = find_row(w.store_raw.storeSellFromSubList.Content, knife)
    local qgroup = row.FindChild("sbq_quality_group", false)
    eq("MP SellSub plus Masterwork", qgroup._children[2].FindChild("sbq_q_plus", false).OnClicked(), true)

    -- Sale #1 (server has NOT answered yet!)
    w.store_raw.SellItems(env.StoreTab.SellSub)
    eq("campaign state sent once", #env.sent_campaign_states, 1)
    eq("wire SoldItem count", #env.sent_campaign_states[1], 1)
    eq("wire SoldItem ID is lowest-cond Masterwork (404)", env.sent_campaign_states[1][1].id, 404)
    eq("first send carries 404 as not Removed, so the server sells it", env.sent_campaign_states[1][1].removed, false)
    eq("SoldEntity[1].Item is item 404", w.cm_raw._sold_entities[1].Item.ID, 404)
    eq("SoldEntity[1].Status is Local", w.cm_raw._sold_entities[1].Status, env.SellStatus.Local)

    -- Second sale BEFORE server has answered Sale #1!
    env.now = 101
    w.store_raw.RefreshStoreSellFromSubList()
    qgroup = row.FindChild("sbq_quality_group", false)
    eq("only 1 Masterwork left sellable", qgroup._children[2]._children[2].Text.SanitizedValue, "1")
    eq("click plus on remaining Masterwork", qgroup._children[2].FindChild("sbq_q_plus", false).OnClicked(), true)

    w.store_raw.SellItems(env.StoreTab.SellSub)
    eq("campaign state sent twice", #env.sent_campaign_states, 2)
    eq("wire has 2 SoldItems", #env.sent_campaign_states[2], 2)
    eq("sale 1 ID still 404", env.sent_campaign_states[2][1].id, 404)
    eq("M1: the resent 404 is Removed, so the server does not pay it again", env.sent_campaign_states[2][1].removed, true)
    eq("sale 2 ID is 403 (no duplicate!)", env.sent_campaign_states[2][2].id, 403)
    eq("sale 2 entry 403 is sent once as not Removed", env.sent_campaign_states[2][2].removed, false)
    eq("SoldEntity[2].Item is 403", w.cm_raw._sold_entities[2].Item.ID, 403)

    -- S2: Verify SetSoldItems confirms both without calling SetItem a second time!
    local server_reply = {
        merchant_mp = {
            env.new_sold_item(knife, 404, true, env.SellOrigin.Submarine),
            env.new_sold_item(knife, 403, true, env.SellOrigin.Submarine),
        },
    }
    w.cm_raw.SetSoldItems(server_reply)
    eq("SoldEntity[1] Confirmed", w.cm_raw._sold_entities[1].Status, env.SellStatus.Confirmed)
    eq("SoldEntity[2] Confirmed", w.cm_raw._sold_entities[2].Status, env.SellStatus.Confirmed)
    eq("no double SetItem on se1", w.cm_raw._sold_entities[1]._set_item_errors, 0)
    eq("no double SetItem on se2", w.cm_raw._sold_entities[2]._set_item_errors, 0)
end)

-- Test F5 (reviewer's exact scenario + qualities swapped) & F3 SellSub 10s window + clear rules ---

local function run_f5_scenario(label, q501, q502, pick_q)
    local env = new_env({ multiplayer = true, start_time = 100, })
    env.load_mod()

    local knife = env.new_prefab("divingknife", 29, false)
    local store_info = env.new_store_info("merchant_f5", 5000)
    local sub = {
        env.new_item(knife, { id = 501, quality = q501, condition = 100, }),
        env.new_item(knife, { id = 502, quality = q502, condition = 100, }),
    }
    local expected_id = (q502 == pick_q) and 502 or 501
    local other_id = (expected_id == 502) and 501 or 502
    local line_idx = (pick_q == math.max(q501, q502)) and 2 or 1
    local other_idx = (line_idx == 2) and 1 or 2

    local w = env.new_world(store_info, {}, sub)
    w.store_raw.RefreshStoreSellFromSubList()
    local row = find_row(w.store_raw.storeSellFromSubList.Content, knife)
    local qgroup = row.FindChild("sbq_quality_group", false)
    check(label .. ": 2 quality lines shown", qgroup ~= nil and #qgroup._children == 2)

    -- Choose target quality and verify UI lines reflect exact choice
    eq(label .. ": click [+] on target quality", qgroup._children[line_idx].FindChild("sbq_q_plus", false).OnClicked(), true)
    w.store_raw.RefreshStoreSellFromSubList()
    qgroup = row.FindChild("sbq_quality_group", false)
    eq(label .. ": chosen line shows 1", qgroup._children[line_idx].FindChild("sbq_q_count", false).Text.SanitizedValue, "1")
    eq(label .. ": other line shows 0", qgroup._children[other_idx].FindChild("sbq_q_count", false).Text.SanitizedValue, "0")

    -- Sale #1 at t=100
    local stale_plus = qgroup._children[line_idx].FindChild("sbq_q_plus", false)
    w.store_raw.SellItems(env.StoreTab.SellSub)
    eq(label .. ": sale 1 wire ID matches chosen quality", env.sent_campaign_states[1][1].id, expected_id)
    eq(label .. ": sale 1 SoldEntity.Item set", w.cm_raw._sold_entities[1].Item.ID, expected_id)

    -- Server rejects (update without the entry) at t=102 -> vanilla marks SoldEntity Unconfirmed
    env.now = 102
    w.cm_raw.SetSoldItems({})
    eq(label .. ": SoldEntity marked Unconfirmed", w.cm_raw._sold_entities[1].Status, env.SellStatus.Unconfirmed)

    -- Within 10 seconds (t=105): rejected ID MUST be excluded from GetSellableItemsFromSub ALWAYS!
    env.now = 105
    local avail_within = {}
    local avail_within_count = 0
    for it in iter_any(w.cm_raw.GetSellableItemsFromSub()) do
        avail_within[it.ID] = true
        avail_within_count = avail_within_count + 1
    end
    eq(label .. ": within 10s only 1 knife sellable", avail_within_count, 1)
    eq(label .. ": within 10s recently-sold ID excluded", avail_within[expected_id], nil)
    eq(label .. ": within 10s other knife still sellable", avail_within[other_id], true)

    -- Stale [+] click for target quality within 10s must fail (cannot pick excluded quality)
    eq(label .. ": stale [+] within 10s rejected", stale_plus.OnClicked(), false)
    eq(label .. ": crate stays empty after rejected click", w.cm_raw.GetSubCrateItem(store_info, knife), nil)

    -- Refresh within 10s: vanilla row count is 1, quality lines disappear (only other knife left)
    w.store_raw.RefreshStoreSellFromSubList()
    eq(label .. ": within 10s row quantity agrees (1)", row.UserData.Quantity, 1)
    -- G1: only the other knife's quality is left; a copy above Normal keeps its single line, a Normal one
    -- (with nothing above Normal owned; this test runs no owned scan) shows none.
    local other_q = (other_id == 501) and q501 or q502
    local within_group = row.FindChild("sbq_quality_group", false)
    eq(label .. ": within 10s lines show only the other knife", within_group and #within_group._children or 0,
        other_q > 0 and 1 or 0)

    -- After 10 seconds (t=111): vanilla rules apply again, both knives sellable!
    env.now = 111
    local avail_after = {}
    local avail_after_count = 0
    for it in iter_any(w.cm_raw.GetSellableItemsFromSub()) do
        avail_after[it.ID] = true
        avail_after_count = avail_after_count + 1
    end
    eq(label .. ": after 10s both knives sellable", avail_after_count, 2)
    eq(label .. ": after 10s rejected ID sellable again", avail_after[expected_id], true)

    -- Refresh after 10s: both lines back, choose target quality again, sell -> MUST take target quality!
    w.store_raw.RefreshStoreSellFromSubList()
    qgroup = row.FindChild("sbq_quality_group", false)
    check(label .. ": after 10s 2 quality lines restored", qgroup ~= nil and #qgroup._children == 2)
    eq(label .. ": after 10s click [+] on target quality", qgroup._children[line_idx].FindChild("sbq_q_plus", false).OnClicked(), true)
    w.store_raw.RefreshStoreSellFromSubList()
    qgroup = row.FindChild("sbq_quality_group", false)
    eq(label .. ": after 10s chosen line shows 1", qgroup._children[line_idx].FindChild("sbq_q_count", false).Text.SanitizedValue, "1")
    eq(label .. ": after 10s other line shows 0", qgroup._children[other_idx].FindChild("sbq_q_count", false).Text.SanitizedValue, "0")

    w.store_raw.SellItems(env.StoreTab.SellSub)
    eq(label .. ": sale 2 wire ID matches chosen quality (never wrong quality!)", env.sent_campaign_states[2][1].id, expected_id)
    eq(label .. ": no SetItem errors on retry", w.cm_raw._sold_entities[1]._set_item_errors, 0)
    eq(label .. ": sale 2 SoldEntity.Item set cleanly", w.cm_raw._sold_entities[2].Item.ID, expected_id)
end

run_test("F5 MP SellSub reviewer scenario: 501 Normal & 502 Masterwork, reject, retry within & after 10s (and swapped)", function()
    run_f5_scenario("501=N,502=MW pick MW", 0, 3, 3)
    run_f5_scenario("swapped 501=MW,502=N pick MW", 3, 0, 3)
    run_f5_scenario("swapped 501=MW,502=N pick N", 3, 0, 0)
end)

-- Test F3 per tab: MP Sell (inventory) 10s exclusion, expiry, roundEnd & reload clears ------------

run_test("F3 MP Sell (inventory): 10s exclusion always active (UI + sale), expires after 10s, cleared on roundEnd & reload", function()
    local env = new_env({ multiplayer = true, start_time = 100, })
    env.load_mod()

    local knife = env.new_prefab("divingknife", 29, false)
    local store_info = env.new_store_info("merchant_mp_inv", 5000)
    local inv = {
        env.new_item(knife, { id = 601, quality = 0, condition = 100, }),
        env.new_item(knife, { id = 602, quality = 3, condition = 95, }),
    }
    local w = env.new_world(store_info, inv, {})
    w.store_raw.RefreshStoreSellList()
    local row = find_row(w.store_raw.storeSellList.Content, knife)
    row.FindChild("sbq_quality_group", false)._children[2].FindChild("sbq_q_plus", false).OnClicked()

    w.store_raw.SellItems(env.StoreTab.Sell)
    eq("MP inv SoldItem has chosen ID 602", env.sent_campaign_states[1][1].id, 602)
    eq("MP inv SoldEntity has item 602", w.cm_raw._sold_entities[1].Item.ID, 602)

    -- Stale server update arrives at t=102 -> vanilla marks SoldEntity Unconfirmed and offers 602 again
    env.now = 102
    w.cm_raw.SetSoldItems({})
    eq("MP inv SoldEntity marked Unconfirmed", w.cm_raw._sold_entities[1].Status, env.SellStatus.Unconfirmed)

    -- Within 10s (t=105): 602 MUST be removed from GetSellableItems ALWAYS (UI + sale)!
    env.now = 105
    local avail = {}
    for it in iter_any(w.cm_raw.GetSellableItems(Character.Controlled)) do avail[it.ID] = true end
    eq("MP inv within 10s excludes 602", avail[602], nil)
    eq("MP inv within 10s keeps 601", avail[601], true)

    w.store_raw.RefreshStoreSellList()
    eq("MP inv within 10s row qty is 1", row.UserData.Quantity, 1)
    eq("MP inv within 10s quality lines hidden", row.FindChild("sbq_quality_group", false), nil)

    -- After 10s (t=110): 602 becomes sellable again
    env.now = 110
    avail = {}
    for it in iter_any(w.cm_raw.GetSellableItems(Character.Controlled)) do avail[it.ID] = true end
    eq("MP inv after 10s restores 602", avail[602], true)

    -- Sell 602 again at t=110, reject at t=111, then roundEnd clears recently_sold immediately!
    w.store_raw.RefreshStoreSellList()
    row.FindChild("sbq_quality_group", false)._children[2].FindChild("sbq_q_plus", false).OnClicked()
    w.store_raw.SellItems(env.StoreTab.Sell)
    env.now = 111
    w.cm_raw.SetSoldItems({})
    avail = {}
    for it in iter_any(w.cm_raw.GetSellableItems(Character.Controlled)) do avail[it.ID] = true end
    eq("MP inv 602 excluded before roundEnd", avail[602], nil)
    env.hooks.roundEnd["Quartermaster.roundEnd"]()
    avail = {}
    for it in iter_any(w.cm_raw.GetSellableItems(Character.Controlled)) do avail[it.ID] = true end
    eq("MP inv roundEnd clears recently_sold", avail[602], true)

    -- Sell 602 again at t=112, reject at t=113, then reload clears recently_sold immediately!
    env.now = 112
    w.store_raw.RefreshStoreSellList()
    row.FindChild("sbq_quality_group", false)._children[2].FindChild("sbq_q_plus", false).OnClicked()
    w.store_raw.SellItems(env.StoreTab.Sell)
    env.now = 113
    w.cm_raw.SetSoldItems({})
    env.load_mod()
    avail = {}
    for it in iter_any(w.cm_raw.GetSellableItems(Character.Controlled)) do avail[it.ID] = true end
    eq("MP inv reload clears recently_sold", avail[602], true)
end)

run_test("F3 MP SellSub: roundEnd and reload clear recently_sold immediately", function()
    local env = new_env({ multiplayer = true, start_time = 200, })
    env.load_mod()

    local knife = env.new_prefab("divingknife", 29, false)
    local store_info = env.new_store_info("merchant_sub_clr", 5000)
    local sub = {
        env.new_item(knife, { id = 611, quality = 0, condition = 100, }),
        env.new_item(knife, { id = 612, quality = 3, condition = 100, }),
    }
    local w = env.new_world(store_info, {}, sub)
    w.store_raw.RefreshStoreSellFromSubList()
    local row = find_row(w.store_raw.storeSellFromSubList.Content, knife)
    row.FindChild("sbq_quality_group", false)._children[2].FindChild("sbq_q_plus", false).OnClicked()
    w.store_raw.SellItems(env.StoreTab.SellSub)

    env.now = 201
    w.cm_raw.SetSoldItems({})
    local avail = {}
    for it in iter_any(w.cm_raw.GetSellableItemsFromSub()) do avail[it.ID] = true end
    eq("MP sub 612 excluded before roundEnd", avail[612], nil)

    env.hooks.roundEnd["Quartermaster.roundEnd"]()
    avail = {}
    for it in iter_any(w.cm_raw.GetSellableItemsFromSub()) do avail[it.ID] = true end
    eq("MP sub roundEnd clears recently_sold", avail[612], true)

    env.now = 202
    w.store_raw.RefreshStoreSellFromSubList()
    row.FindChild("sbq_quality_group", false)._children[2].FindChild("sbq_q_plus", false).OnClicked()
    w.store_raw.SellItems(env.StoreTab.SellSub)
    env.now = 203
    w.cm_raw.SetSoldItems({})
    env.load_mod()
    avail = {}
    for it in iter_any(w.cm_raw.GetSellableItemsFromSub()) do avail[it.ID] = true end
    eq("MP sub reload clears recently_sold", avail[612], true)
end)

-- Test F4 (per tab): Never put the same ID into two SoldItems of one sale -------------------------

run_test("F4 Sell tab: never puts the same ID into two SoldItems of one sale (SP & MP)", function()
    for _, is_mp in ipairs({ false, true, }) do
        local mode = is_mp and "MP" or "SP"
        local env = new_env({ multiplayer = is_mp, start_time = 100, })
        env.load_mod()

        local knife = env.new_prefab("divingknife", 29, false)
        local store_info = env.new_store_info("merchant_f4_sell", 5000)
        -- Duplicate ID 701 appears twice at lowest quality alongside distinct ID 702 at Masterwork;
        -- selling 2 would pick both 701 copies if the F4 duplicate guard were broken.
        local inv = {
            env.new_item(knife, { id = 701, quality = 0, condition = 95, }),
            env.new_item(knife, { id = 701, quality = 0, condition = 92, }),
            env.new_item(knife, { id = 702, quality = 3, condition = 100, }),
        }
        local w = env.new_world(store_info, inv, {})
        w.store_raw.ModifySellQuantity(env.new_purchased_item(knife, 2), 2)
        w.store_raw.SellItems(env.StoreTab.Sell)

        local seen = {}
        local count_701 = 0
        for _, si in ipairs(w.cm_raw._sold_items["merchant_f4_sell"] or {}) do
            if si.ID == 701 then count_701 = count_701 + 1 end
            if si.ID ~= 0 then
                eq(mode .. " Sell no duplicate SoldItem ID " .. tostring(si.ID), seen[si.ID], nil)
                seen[si.ID] = true
            end
        end
        eq(mode .. " Sell ID 701 put into at most 1 SoldItem", count_701, 1)
    end
end)

run_test("F4 SellSub tab: never puts the same ID into two SoldItems of one sale (SP & MP)", function()
    for _, is_mp in ipairs({ false, true, }) do
        local mode = is_mp and "MP" or "SP"
        local env = new_env({ multiplayer = is_mp, start_time = 100, })
        env.load_mod()

        local knife = env.new_prefab("divingknife", 29, false)
        local store_info = env.new_store_info("merchant_f4_sub", 5000)
        -- Duplicate ID 711 appears twice at lowest quality alongside distinct ID 712 at Masterwork;
        -- selling 2 would pick both 711 copies if the F4 duplicate guard were broken.
        local sub = {
            env.new_item(knife, { id = 711, quality = 0, condition = 95, }),
            env.new_item(knife, { id = 711, quality = 0, condition = 92, }),
            env.new_item(knife, { id = 712, quality = 3, condition = 100, }),
        }
        local w = env.new_world(store_info, {}, sub)
        w.store_raw.ModifySellFromSubQuantity(env.new_purchased_item(knife, 2), 2)
        w.store_raw.SellItems(env.StoreTab.SellSub)

        local seen = {}
        local count_711 = 0
        for _, si in ipairs(w.cm_raw._sold_items["merchant_f4_sub"] or {}) do
            if si.ID == 711 then count_711 = count_711 + 1 end
            if si.ID ~= 0 then
                eq(mode .. " SellSub no duplicate SoldItem ID " .. tostring(si.ID), seen[si.ID], nil)
                seen[si.ID] = true
            end
        end
        eq(mode .. " SellSub ID 711 put into at most 1 SoldItem", count_711, 1)
    end
end)

-- Test SP SellSub (90-100% conditions) ------------------------------------------------------------

run_test("SP SellSub: steers pick lowest condition first within chosen quality", function()
    local env = new_env({ multiplayer = false, })
    env.load_mod()

    local knife = env.new_prefab("divingknife", 29, false)
    local store_info = env.new_store_info("merchant_sp_sub", 5000)
    local sub = {
        env.new_item(knife, { id = 651, quality = 0, condition = 100, }),
        env.new_item(knife, { id = 652, quality = 2, condition = 98, }),
        env.new_item(knife, { id = 653, quality = 2, condition = 91, }),
    }
    local w = env.new_world(store_info, {}, sub)
    w.store_raw.RefreshStoreSellFromSubList()
    local row = find_row(w.store_raw.storeSellFromSubList.Content, knife)
    row.FindChild("sbq_quality_group", false)._children[2].FindChild("sbq_q_plus", false).OnClicked()

    w.store_raw.SellItems(env.StoreTab.SellSub)
    eq("SP sub removed 1 item", #env.removed_queue, 1)
    eq("SP sub removed lowest-cond Excellent (653)", env.removed_queue[1].ID, 653)
end)

-- Test F8: Do not resize untouched single-quality rows or deals frame without line changes --------

run_test("F8 UI: untouched single-quality rows at fractional yScale & deals frame only resizes when lines change", function()
    -- Simulate float32 vs float64 rounding: vanilla row height is 91 while floor(1.13 * 80) == 90
    local env = new_env({ multiplayer = false, y_scale = 1.13, vanilla_row_height = 91, })
    env.load_mod()

    local bandage = env.new_prefab("bandage", 15, false)
    local req_knife = env.new_prefab("divingknife", 29, false)
    local store_info = env.new_store_info("merchant_f8", 5000, { req_knife, })
    local inv = {
        env.new_item(bandage, { id = 851, quality = 0, condition = 100, }),
        env.new_item(req_knife, { id = 852, quality = 0, condition = 100, }),
    }
    local w = env.new_world(store_info, inv, {})
    w.store_raw.RefreshStoreSellList()

    local bandage_row = find_row(w.store_raw.storeSellList.Content, bandage)
    local req_row = find_row(w.store_raw.storeRequestedGoodGroup, req_knife)
    local deals_group = w.store_raw.storeRequestedGoodGroup
    local deals_parent = deals_group.Parent

    -- Neither row has quality lines and neither ever had them: ZERO Resize calls!
    eq("single-quality row height untouched (91)", bandage_row.Rect.Height, 91)
    eq("single-quality row resize_calls == 0", bandage_row.RectTransform.resize_calls, 0)
    eq("single-quality top_group resize_calls == 0", bandage_row._children[1].RectTransform.resize_calls, 0)
    eq("requested single-quality row height untouched (91)", req_row.Rect.Height, 91)
    eq("requested single-quality row resize_calls == 0", req_row.RectTransform.resize_calls, 0)
    eq("deals parent NOT resized when no lines added/removed", deals_parent.RectTransform.resize_calls, 0)
    eq("deals group NOT resized when no lines added/removed", deals_group.RectTransform.resize_calls, 0)

    -- Add a Masterwork knife so requested good gains quality lines -> deals frame MUST resize!
    local mw_knife = env.new_item(req_knife, { id = 853, quality = 3, condition = 100, })
    inv[#inv + 1] = mw_knife
    w.store_raw.RefreshStoreSellList()
    eq("deals parent resized once when lines added", deals_parent.RectTransform.resize_calls, 1)
    check("requested row expanded from exact 91", req_row.Rect.Height > 91)
    eq("untouched bandage row STILL has 0 resize calls", bandage_row.RectTransform.resize_calls, 0)

    -- Refresh again with identical quality lines -> deals frame NOT needlessly resized again
    w.store_raw.RefreshStoreSellList()
    eq("deals parent not re-resized when height unchanged", deals_parent.RectTransform.resize_calls, 1)

    -- Remove Masterwork knife -> lines removed -> row restores to exact 91 and deals frame resizes back!
    mw_knife.Removed = true
    w.store_raw.RefreshStoreSellList()
    eq("requested row restored to exact vanilla 91", req_row.Rect.Height, 91)
    eq("deals parent resized back when lines removed", deals_parent.RectTransform.resize_calls, 2)
    eq("untouched bandage row STILL has 0 resize calls", bandage_row.RectTransform.resize_calls, 0)
end)

-- Test F9: Owned-quality scan skips sub walk on unchanged 1.5s UpdateOwnedItems calls -------------

run_test("F9 owned scan: skips sub walk on unchanged UpdateOwnedItems, rescans on total change or sell list rebuild", function()
    local env = new_env({ multiplayer = false, })
    env.load_mod()

    local knife = env.new_prefab("divingknife", 29, false)
    local store_info = env.new_store_info("merchant_f9", 5000)
    local k1 = env.new_item(knife, { id = 901, quality = 0, condition = 100, })
    local k2 = env.new_item(knife, { id = 902, quality = 0, condition = 100, })
    local sub = { k1, k2, }
    local w = env.new_world(store_info, {}, sub)

    -- First UpdateOwnedItems scans once
    w.store_raw.UpdateOwnedItems()
    eq("first UpdateOwnedItems walks sub once", w.sub_scan_counter.count, 1)

    -- Repeated 1.5s UpdateOwnedItems with unchanged totals MUST NOT walk Submarine.MainSub.GetItems!
    w.store_raw.UpdateOwnedItems()
    w.store_raw.UpdateOwnedItems()
    w.store_raw.UpdateOwnedItems()
    eq("unchanged 1.5s UpdateOwnedItems skips sub walk", w.sub_scan_counter.count, 1)

    -- Adding an item changes vanilla owned totals -> UpdateOwnedItems rescans!
    sub[#sub + 1] = env.new_item(knife, { id = 903, quality = 3, condition = 100, })
    w.store_raw.UpdateOwnedItems()
    eq("changed totals triggers rescan", w.sub_scan_counter.count, 2)

    -- Same-total quality swap (remove Normal k2, add Masterwork k4): total stays 3
    k2.Removed = true
    sub[#sub + 1] = env.new_item(knife, { id = 904, quality = 3, condition = 100, })
    w.store_raw.UpdateOwnedItems()
    eq("same total skips sub walk on 1.5s tick", w.sub_scan_counter.count, 2)

    -- Rebuilding a sell list MUST rescan and update the owned quality split!
    w.store_raw.RefreshStoreSellFromSubList()
    eq("RefreshStoreSellFromSubList rescans", w.sub_scan_counter.count, 3)
    local row = find_row(w.store_raw.storeSellFromSubList.Content, knife)
    eq("owned split reflects newly scanned 2 Masterwork", row.FindChild("owned", true).Text.SanitizedValue,
        "Owned: 3 (1 Normal, 2 Masterwork)")

    -- Subsequent unchanged UpdateOwnedItems skips again
    w.store_raw.UpdateOwnedItems()
    eq("subsequent unchanged UpdateOwnedItems skips again", w.sub_scan_counter.count, 3)

    -- Rebuilding Sell list also rescans
    w.store_raw.RefreshStoreSellList()
    eq("RefreshStoreSellList rescans", w.sub_scan_counter.count, 4)
end)

run_test("B3 permissions disabled & B4 Clear All / vanish drops choice", function()
    local env = new_env({ multiplayer = false, })
    env.load_mod()

    local knife = env.new_prefab("divingknife", 29, false)
    local store_info = env.new_store_info("merchant_perm", 5000)
    local inv = {
        env.new_item(knife, { id = 681, quality = 0, condition = 100, }),
        env.new_item(knife, { id = 682, quality = 3, condition = 100, }),
    }
    local w = env.new_world(store_info, inv, {})
    w.store_raw.HasSellInventoryPermissions = false
    w.store_raw.RefreshStoreSellList()
    local row = find_row(w.store_raw.storeSellList.Content, knife)
    local plus = row.FindChild("sbq_quality_group", false)._children[2].FindChild("sbq_q_plus", false)
    eq("plus disabled without permissions", plus.Enabled, false)
    eq("plus click blocked without permissions", plus.OnClicked(), false)

    -- Restore permissions, choose Masterwork, then Clear All drops choice
    w.store_raw.HasSellInventoryPermissions = true
    w.store_raw.RefreshStoreSellList()
    row.FindChild("sbq_quality_group", false)._children[2].FindChild("sbq_q_plus", false).OnClicked()
    eq("choice recorded", Quartermaster.store.get_state().choices.sell.merchant_perm.divingknife[3], 1)
    w.store_raw.ModifySellQuantity(env.new_purchased_item(knife, 1), -1)
    w.store_raw.RefreshStoreSellList()
    eq("choice dropped when crate reaches 0", Quartermaster.store.get_state().choices.sell, nil)
end)

run_test("B4 roundEnd & cl_reloadlua idempotency + void return check", function()
    local env = new_env({ multiplayer = false, })
    env.load_mod()

    local knife = env.new_prefab("divingknife", 29, false)
    local store_info = env.new_store_info("merchant_r", 5000)
    local inv = {
        env.new_item(knife, { id = 701, quality = 0, condition = 100, }),
        env.new_item(knife, { id = 702, quality = 3, condition = 100, }),
    }
    local w = env.new_world(store_info, inv, {})
    w.store_raw.RefreshStoreSellList()
    local row = find_row(w.store_raw.storeSellList.Content, knife)
    row.FindChild("sbq_quality_group", false)._children[2].FindChild("sbq_q_plus", false).OnClicked()
    check("choice stored before roundEnd", Quartermaster.store.get_state().choices.sell ~= nil)

    -- Verify GetSellableItems After patch returns 0 values (void) outside SellItems!
    local get_sell_after = env.patches["Barotrauma.CargoManager.GetSellableItems.After"]["Quartermaster.GetSellableItems"]
    local packed = table.pack(get_sell_after(w.cm, { OriginalReturnValue = make_iter(inv), }))
    eq("GetSellableItems After returns void (n=0) when not selling", packed.n, 0)

    -- roundEnd drops choices
    env.hooks.roundEnd["Quartermaster.roundEnd"]()
    eq("roundEnd drops choices", next(Quartermaster.store.get_state().choices), nil)

    -- cl_reloadlua re-runs init.lua without duplicating patches. The stub keys patches by identifier and
    -- gives an identifier-less patch a new GUID, as LuaPatcherService does, so a patch registered under a
    -- new identifier on each load would stack here and raise the count.
    local ids_before = {}
    for key, bucket in pairs(env.patches) do
        for id in pairs(bucket) do ids_before[key .. "|" .. id] = true end
    end
    env.load_mod()
    eq("still 10 patches after reload", env.count_patches(), 10)
    for key, bucket in pairs(env.patches) do
        for id in pairs(bucket) do
            check("patch " .. key .. "|" .. id .. " existed before reload", ids_before[key .. "|" .. id] == true)
        end
    end
    eq("still active after reload", Quartermaster.store.is_active(), true)
end)

run_test("B6 narrow owned label shortens & keeps full split in tooltip", function()
    local env = new_env({ multiplayer = false, })
    env.load_mod()

    local knife = env.new_prefab("divingknife", 29, false)
    local store_info = env.new_store_info("merchant_narrow", 5000)
    local inv = {
        env.new_item(knife, { id = 801, quality = 0, condition = 100, }),
        env.new_item(knife, { id = 802, quality = 1, condition = 100, }),
        env.new_item(knife, { id = 803, quality = 3, condition = 100, }),
    }
    local w = env.new_world(store_info, inv, {})
    w.store_raw._owned_label_width = 160 -- too narrow for full "(1 Normal, 1 Good, 1 Masterwork)"
    w.store_raw.UpdateOwnedItems()
    w.store_raw.RefreshStoreSellList()

    local row = find_row(w.store_raw.storeSellList.Content, knife)
    local owned_text = row.FindChild("owned", true).Text.SanitizedValue
    check("shortened owned text fits narrow width", #owned_text <= 28, "got: " .. owned_text)
    check("tooltip preserves full breakdown", row.ToolTip.SanitizedValue:find("1 Normal, 1 Good, 1 Masterwork", 1, true) ~= nil)
end)

-- F3: a sale made inside the 10-second window must not take the withheld copy ----------------------

local function sale_within_window(tab_name)
    local env = new_env({ multiplayer = true, start_time = 100, })
    env.load_mod()
    local knife = env.new_prefab("divingknife", 29, false)
    local store_info = env.new_store_info("merchant_window_" .. tab_name, 5000)
    local items = {
        env.new_item(knife, { id = 701, quality = 3, condition = 100, }),
        env.new_item(knife, { id = 702, quality = 0, condition = 100, }),
    }
    local is_inv = tab_name == "inv"
    local w = is_inv and env.new_world(store_info, items, {}) or env.new_world(store_info, {}, items)
    local refresh = is_inv and w.store_raw.RefreshStoreSellList or w.store_raw.RefreshStoreSellFromSubList
    local list = is_inv and w.store_raw.storeSellList or w.store_raw.storeSellFromSubList
    local tab = is_inv and env.StoreTab.Sell or env.StoreTab.SellSub
    refresh()
    local row = find_row(list.Content, knife)
    row.FindChild("sbq_quality_group", false)._children[1].FindChild("sbq_q_plus", false).OnClicked() -- Normal
    w.store_raw.SellItems(tab)
    eq("window " .. tab_name .. ": sale 1 sends Normal 702", env.sent_campaign_states[1][1].id, 702)
    env.now = 102
    w.cm_raw.SetSoldItems({}) -- stale server update: vanilla marks the sale Unconfirmed
    env.now = 105
    refresh()
    eq("window " .. tab_name .. ": row shows only the other copy", row.UserData.Quantity, 1)
    local ok = is_inv and w.store_raw.ModifySellQuantity(row.UserData, 1)
        or w.store_raw.ModifySellFromSubQuantity(row.UserData, 1)
    eq("window " .. tab_name .. ": vanilla add works", ok, true)
    refresh()
    w.store_raw.SellItems(tab)
    local wire = env.sent_campaign_states[2]
    eq("window " .. tab_name .. ": sale 2 sends 701, never 702 again", wire[#wire].id, 701)
end

run_test("F3: sale inside the 10s window, inventory tab", function() sale_within_window("inv") end)
run_test("F3: sale inside the 10s window, sub tab", function() sale_within_window("sub") end)

-- M1 / T1: a multiplayer sub sale is paid once, however often the campaign state is resent ----------

local function plus_on(row, line_idx)
    return row.FindChild("sbq_quality_group", false)._children[line_idx].FindChild("sbq_q_plus", false)
end

local function minus_on(row, line_idx)
    return row.FindChild("sbq_quality_group", false)._children[line_idx].FindChild("sbq_q_minus", false)
end

local function line_text(row, line_idx, child_idx)
    return row.FindChild("sbq_quality_group", false)._children[line_idx]._children[child_idx].Text.SanitizedValue
end

local function chosen_text(row, line_idx)
    return row.FindChild("sbq_quality_group", false)._children[line_idx]
        .FindChild("sbq_q_count", false).Text.SanitizedValue
end

-- Data precondition: divingknife has Quality and sells only at >= 90% condition (weapons.xml:871).
local function mp_sub_world(env, store_id)
    local knife = env.new_prefab("divingknife", 29, false)
    local store_info = env.new_store_info(store_id, 5000)
    local sub = {
        env.new_item(knife, { id = 401, quality = 0, condition = 100, }),
        env.new_item(knife, { id = 402, quality = 0, condition = 95, }),
        env.new_item(knife, { id = 403, quality = 3, condition = 100, }),
        env.new_item(knife, { id = 404, quality = 3, condition = 92, }),
    }
    local w = env.new_world(store_info, {}, sub)
    w.store_raw.RefreshStoreSellFromSubList()
    return w, find_row(w.store_raw.storeSellFromSubList.Content, knife), knife
end

run_test("M1 MP SellSub: a second sale before the server's reply pays each copy once", function()
    local env = new_env({ multiplayer = true, start_time = 100, server_model = true, })
    env.load_mod()
    local w, row = mp_sub_world(env, "merchant_m1a")

    eq("M1a plus Masterwork", plus_on(row, 2).OnClicked(), true)
    w.store_raw.SellItems(env.StoreTab.SellSub)
    local first = env.all_sends[#env.all_sends].merchant_m1a
    eq("M1a first send names 404", first[1].id, 404)
    eq("M1a first send carries Removed = false", first[1].removed, false)
    eq("M1a server removed 404", env.server.removed_items[1] and env.server.removed_items[1].ID, 404)
    eq("M1a server paid once", env.server.wallet, 29)

    env.now = 101
    w.store_raw.RefreshStoreSellFromSubList()
    eq("M1a plus the other Masterwork", plus_on(row, 2).OnClicked(), true)
    w.store_raw.SellItems(env.StoreTab.SellSub)
    local second = env.all_sends[#env.all_sends].merchant_m1a
    eq("M1a resent 404 is Removed", second[1].removed, true)
    eq("M1a new 403 is not Removed", second[2].removed, false)
    eq("M1a two copies removed", #env.server.removed_items, 2)
    eq("M1a one payout per copy removed", env.server.wallet, 29 * #env.server.removed_items)

    -- Any later send still pays nothing more.
    env.send_campaign_state()
    eq("M1a later send pays nothing more", env.server.wallet, 58)
end)

run_test("M1 MP SellSub: crate [+] and [-] before the server's reply never pay the sale again", function()
    local env = new_env({ multiplayer = true, start_time = 100, server_model = true, })
    env.load_mod()
    local w, row = mp_sub_world(env, "merchant_m1b")

    plus_on(row, 2).OnClicked()
    w.store_raw.SellItems(env.StoreTab.SellSub)
    eq("M1b sale paid once", env.server.wallet, 29)

    env.now = 101
    w.store_raw.RefreshStoreSellFromSubList()
    local sends_before = #env.all_sends
    eq("M1b [+] before the reply", plus_on(row, 2).OnClicked(), true)
    eq("M1b [-] before the reply", minus_on(row, 2).OnClicked(), true)
    eq("M1b each crate change sent the campaign state", #env.all_sends, sends_before + 2)
    eq("M1b resent sale entry is Removed", env.all_sends[#env.all_sends].merchant_m1b[1].removed, true)
    eq("M1b one copy removed", #env.server.removed_items, 1)
    eq("M1b one payout per copy removed", env.server.wallet, 29 * #env.server.removed_items)
end)

run_test("M1: never marks inventory entries or entries left at ID 0; pending entries cleared on round end and reload", function()
    local env = new_env({ multiplayer = true, start_time = 100, })
    env.load_mod()
    local knife = env.new_prefab("divingknife", 29, false)
    local store_info = env.new_store_info("merchant_m1c", 5000)
    local inv = {
        env.new_item(knife, { id = 451, quality = 0, condition = 100, }),
        env.new_item(knife, { id = 452, quality = 3, condition = 100, }),
    }
    local sub = {
        env.new_item(knife, { id = 461, quality = 0, condition = 100, }),
        env.new_item(knife, { id = 462, quality = 3, condition = 100, }),
    }
    local w = env.new_world(store_info, inv, sub)

    -- Inventory sale: vanilla already gives the entry the item's ID; the mod must leave it alone.
    w.store_raw.RefreshStoreSellList()
    plus_on(find_row(w.store_raw.storeSellList.Content, knife), 2).OnClicked()
    w.store_raw.SellItems(env.StoreTab.Sell)
    env.send_campaign_state()
    local inv_entry = env.all_sends[#env.all_sends].merchant_m1c[1]
    eq("M1c inventory entry keeps its ID", inv_entry.id, 452)
    eq("M1c inventory entry never marked Removed", inv_entry.removed, false)

    -- Sub sale where SetItemId fails: the entry stays at ID 0 and is never marked.
    env.fail_set_item_id = true
    w.store_raw.RefreshStoreSellFromSubList()
    plus_on(find_row(w.store_raw.storeSellFromSubList.Content, knife), 2).OnClicked()
    w.store_raw.SellItems(env.StoreTab.SellSub)
    env.send_campaign_state()
    local zero_entry = env.all_sends[#env.all_sends].merchant_m1c[2]
    eq("M1c sub entry left at ID 0", zero_entry.id, 0)
    eq("M1c ID-0 entry never marked Removed", zero_entry.removed, false)
    env.fail_set_item_id = false

    -- Round end: an assigned entry not yet sent is forgotten, so a later send cannot mark it.
    env.now = 120
    w.cm_raw.SetSoldItems({})
    w.cm_raw._sold_entities = {}
    w.cm_raw._sub_crate = {}
    w.store_raw.RefreshStoreSellFromSubList()
    plus_on(find_row(w.store_raw.storeSellFromSubList.Content, knife), 2).OnClicked()
    w.cm_raw.SellItems("merchant_m1c", { env.new_purchased_item(knife, 1), }, env.StoreTab.SellSub)
    eq("M1c unsent sub entry has the chosen ID", w.cm_raw._sold_items.merchant_m1c[1].ID, 462)
    env.hooks.roundEnd["Quartermaster.roundEnd"]()
    env.send_campaign_state()
    eq("M1c roundEnd clears the pending entry", w.cm_raw._sold_items.merchant_m1c[1].Removed, false)

    -- Reload: same.
    env.now = 140
    w.cm_raw.SetSoldItems({})
    w.cm_raw._sold_entities = {}
    w.cm_raw._sub_crate = {}
    w.store_raw.RefreshStoreSellFromSubList()
    plus_on(find_row(w.store_raw.storeSellFromSubList.Content, knife), 2).OnClicked()
    w.cm_raw.SellItems("merchant_m1c", { env.new_purchased_item(knife, 1), }, env.StoreTab.SellSub)
    eq("M1c second unsent sub entry has the chosen ID", w.cm_raw._sold_items.merchant_m1c[1].ID, 462)
    env.load_mod()
    env.send_campaign_state()
    eq("M1c reload clears the pending entry", w.cm_raw._sold_items.merchant_m1c[1].Removed, false)
end)

run_test("S4: SendCampaignState patch failure rolls back every patch", function()
    local env = new_env({ fail_patch = "SendCampaignState", })
    env.load_mod()
    eq("inactive when SendCampaignState cannot be patched", Quartermaster.store.is_active(), false)
    eq("no patches remain", env.count_patches(), 0)
    eq("one clear log line, then the tablet-only load line", #env.logs, 2)
end)

-- T2: [-] on both tabs ------------------------------------------------------------------------------

run_test("T2 [-] on Sell and Submarine tabs: crate decreases, choice follows, 0 drops it, rejected [-] changes nothing", function()
    for _, tab_name in ipairs({ "inv", "sub", }) do
        local env = new_env({ multiplayer = false, })
        env.load_mod()
        local knife = env.new_prefab("divingknife", 29, false)
        local store_info = env.new_store_info("merchant_t2", 5000)
        local items = {
            env.new_item(knife, { id = 1001, quality = 0, condition = 100, }),
            env.new_item(knife, { id = 1002, quality = 3, condition = 100, }),
            env.new_item(knife, { id = 1003, quality = 3, condition = 95, }),
        }
        local is_inv = tab_name == "inv"
        local w = is_inv and env.new_world(store_info, items, {}) or env.new_world(store_info, {}, items)
        local key = is_inv and "sell" or "sell_sub"
        local refresh = is_inv and w.store_raw.RefreshStoreSellList or w.store_raw.RefreshStoreSellFromSubList
        local list = is_inv and w.store_raw.storeSellList or w.store_raw.storeSellFromSubList
        local function crate_of()
            local pi = is_inv and w.cm_raw.GetSellCrateItem(store_info, knife) or w.cm_raw.GetSubCrateItem(store_info, knife)
            return pi and pi.Quantity or 0
        end
        local function choice_of()
            local by_tab = Quartermaster.store.get_state().choices[key]
            return by_tab and by_tab.merchant_t2 and by_tab.merchant_t2.divingknife or {}
        end
        refresh()
        local row = find_row(list.Content, knife)
        plus_on(row, 1).OnClicked()
        plus_on(row, 2).OnClicked()
        plus_on(row, 2).OnClicked()
        eq(tab_name .. " crate 3 after 1 Normal + 2 Masterwork", crate_of(), 3)

        eq(tab_name .. " [-] Masterwork", minus_on(row, 2).OnClicked(), true)
        eq(tab_name .. " crate 2", crate_of(), 2)
        eq(tab_name .. " Masterwork choice follows (1)", choice_of()[3], 1)
        eq(tab_name .. " Normal choice kept (1)", choice_of()[0], 1)

        w.store_raw._reject_modify = true
        eq(tab_name .. " rejected [-] returns false", minus_on(row, 1).OnClicked(), false)
        eq(tab_name .. " rejected [-] keeps the crate", crate_of(), 2)
        eq(tab_name .. " rejected [-] keeps the Normal choice", choice_of()[0], 1)
        eq(tab_name .. " rejected [-] keeps the Masterwork choice", choice_of()[3], 1)
        w.store_raw._reject_modify = false

        eq(tab_name .. " [-] Normal", minus_on(row, 1).OnClicked(), true)
        eq(tab_name .. " crate 1", crate_of(), 1)
        eq(tab_name .. " Normal choice gone", choice_of()[0], nil)
        eq(tab_name .. " [-] last Masterwork", minus_on(row, 2).OnClicked(), true)
        eq(tab_name .. " crate empty", crate_of(), 0)
        refresh()
        eq(tab_name .. " choice dropped at 0", Quartermaster.store.get_state().choices[key], nil)
        eq(tab_name .. " [-] at 0 refused", minus_on(row, 2).OnClicked(), false)
        eq(tab_name .. " crate still empty", crate_of(), 0)
    end
end)

-- T3: narrow owned label ----------------------------------------------------------------------------

run_test("T3 narrow owned label: full split, else compact split, else vanilla text; list and crate rows", function()
    local function owned_at(width)
        local env = new_env({ multiplayer = false, })
        env.load_mod()
        local knife = env.new_prefab("divingknife", 29, false)
        local store_info = env.new_store_info("merchant_t3", 5000)
        local inv = {
            env.new_item(knife, { id = 1101, quality = 0, condition = 100, }),
            env.new_item(knife, { id = 1102, quality = 1, condition = 100, }),
            env.new_item(knife, { id = 1103, quality = 3, condition = 100, }),
        }
        local w = env.new_world(store_info, inv, {})
        w.store_raw._owned_label_width = width
        w.store_raw.UpdateOwnedItems()
        w.store_raw.ModifySellQuantity(env.new_purchased_item(knife, 1), 1)
        w.store_raw.RefreshShoppingCrateList(env.StoreTab.Sell)
        w.store_raw.RefreshStoreSellList()
        local row = find_row(w.store_raw.storeSellList.Content, knife)
        local crate_row = find_row(w.store_raw.shoppingCrateSellList.Content, knife)
        return {
            text = row.FindChild("owned", true).Text.SanitizedValue,
            tip = row.ToolTip.SanitizedValue,
            crate_text = crate_row.FindChild("owned", true).Text.SanitizedValue,
            crate_tip = crate_row.ToolTip.SanitizedValue,
        }
    end
    local full_tip = "divingknife\n\nOwned: 3\n1 Normal, 1 Good, 1 Masterwork"
    -- Stub font: 8 px per character at TextScale 0.85, so the full text (41 characters) needs 279 px
    -- and the compact one (31 characters) 211 px.
    local wide = owned_at(300)
    eq("full text when it fits", wide.text, "Owned: 3 (1 Normal, 1 Good, 1 Masterwork)")
    eq("crate row: full text when it fits", wide.crate_text, "Owned: 3 (1 Normal, 1 Good, 1 Masterwork)")
    local compact = owned_at(220)
    eq("compact text leaves Normal out", compact.text, "Owned: 3 (1 Good, 1 Masterwork)")
    eq("compact tooltip keeps the full breakdown", compact.tip, full_tip)
    eq("crate row: compact text", compact.crate_text, "Owned: 3 (1 Good, 1 Masterwork)")
    -- 150 px: neither split fits, so the row shows exactly vanilla's text, never a cut split.
    local narrow = owned_at(150)
    eq("too narrow for any split: vanilla text", narrow.text, "Owned: 3")
    eq("too narrow: tooltip keeps the full breakdown", narrow.tip, full_tip)
    eq("crate row too narrow: vanilla text", narrow.crate_text, "Owned: 3")
    eq("crate row too narrow: tooltip keeps the full breakdown", narrow.crate_tip, full_tip)
    -- A label with no usable width cannot be measured, so nothing longer than vanilla's text is shown.
    local none = owned_at(0)
    eq("zero width: vanilla text", none.text, "Owned: 3")
    eq("zero width: tooltip keeps the full breakdown", none.tip, full_tip)
    eq("crate row zero width: vanilla text", none.crate_text, "Owned: 3")
end)

-- T4: sub owned-scan exclusions ---------------------------------------------------------------------

run_test("T4 owned scan: attached, wired, non-interactable and character-carried sub copies are not counted", function()
    local env = new_env({ multiplayer = false, })
    env.load_mod()
    local knife = env.new_prefab("divingknife", 29, false)
    local store_info = env.new_store_info("merchant_t4", 5000)
    local conn = { _clr_type = "Barotrauma.Items.Components.Connection", }
    local function holdable_attached()
        return { _clr_type = "Barotrauma.Items.Components.Holdable", Attachable = true, Attached = true, }
    end
    -- Wire.Connections is a Connection[2]. Through an enumerator nulls are skipped; converted to a table
    -- (IList) a null first slot is a hole. _slots is what the vanilla stub filter reads.
    local function wire_first_slot()
        -- Each read of the property gives a fresh enumerator, as MoonSharp does.
        return setmetatable({ _clr_type = "Barotrauma.Items.Components.Wire", _slots = { conn, }, }, {
            __index = function(t, key)
                if key == "Connections" then return make_iter(t._slots) end
                return nil
            end,
        })
    end
    local function wire_second_slot_only()
        return { _clr_type = "Barotrauma.Items.Components.Wire", Connections = { [2] = conn, }, _slots = { [2] = conn, }, }
    end
    local hidden_container = { IsPlayerTeamInteractable = false, }
    local outsider = { _clr_type = "Barotrauma.Character", }
    local sub = {
        env.new_item(knife, { id = 1201, quality = 0, condition = 100, }),
        env.new_item(knife, { id = 1202, quality = 0, condition = 100, }),
        env.new_item(knife, { id = 1203, quality = 3, condition = 100, }), -- the one counted Masterwork
        env.new_item(knife, { id = 1204, quality = 3, components = { holdable_attached(), }, }),
        env.new_item(knife, { id = 1205, quality = 3, components = { wire_first_slot(), }, }),
        env.new_item(knife, { id = 1206, quality = 3, components = { wire_second_slot_only(), }, }),
        env.new_item(knife, { id = 1207, quality = 3, interactable = false, }),
        env.new_item(knife, { id = 1208, quality = 3, container = hidden_container, }),
        env.new_item(knife, { id = 1209, quality = 3, owner = outsider, }),
    }
    local w = env.new_world(store_info, {}, sub)
    w.store_raw.UpdateOwnedItems()
    w.store_raw.RefreshStoreSellFromSubList()
    local row = find_row(w.store_raw.storeSellFromSubList.Content, knife)
    eq("only the free Masterwork copy is in the split", row.FindChild("owned", true).Text.SanitizedValue,
        "Owned: 3 (2 Normal, 1 Masterwork)")
end)

-- T5: crate rows ------------------------------------------------------------------------------------

run_test("T5 RefreshShoppingCrateList: owned split on Sell and Submarine crate rows, vanilla on Buy", function()
    local env = new_env({ multiplayer = false, })
    env.load_mod()
    local knife = env.new_prefab("divingknife", 29, false)
    local store_info = env.new_store_info("merchant_t5", 5000)
    local inv = {
        env.new_item(knife, { id = 1301, quality = 0, condition = 100, }),
        env.new_item(knife, { id = 1302, quality = 3, condition = 100, }),
    }
    local sub = {
        env.new_item(knife, { id = 1311, quality = 0, condition = 100, }),
        env.new_item(knife, { id = 1312, quality = 3, condition = 100, }),
    }
    local w = env.new_world(store_info, inv, sub)
    w.store_raw.UpdateOwnedItems()
    w.store_raw.ModifySellQuantity(env.new_purchased_item(knife, 1), 1)
    w.store_raw.ModifySellFromSubQuantity(env.new_purchased_item(knife, 1), 1)
    w.cm_raw._buy_crate.merchant_t5 = { env.new_purchased_item(knife, 1), }

    local split = "Owned: 4 (2 Normal, 2 Masterwork)"
    w.store_raw.RefreshShoppingCrateList(env.StoreTab.Sell)
    local sell_row = find_row(w.store_raw.shoppingCrateSellList.Content, knife)
    eq("Sell crate row shows the split", sell_row.FindChild("owned", true).Text.SanitizedValue, split)
    eq("Sell crate tooltip has the breakdown", sell_row.ToolTip.SanitizedValue, "divingknife\n\nOwned: 4\n2 Normal, 2 Masterwork")
    w.store_raw.RefreshShoppingCrateList(env.StoreTab.SellSub)
    local sub_row = find_row(w.store_raw.shoppingCrateSellFromSubList.Content, knife)
    eq("Submarine crate row shows the split", sub_row.FindChild("owned", true).Text.SanitizedValue, split)
    w.store_raw.RefreshShoppingCrateList(env.StoreTab.Buy)
    local buy_row = find_row(w.store_raw.shoppingCrateBuyList.Content, knife)
    eq("Buy crate row keeps vanilla text", buy_row.FindChild("owned", true).Text.SanitizedValue, "Owned: 4")
    eq("Buy crate tooltip untouched", buy_row.ToolTip.SanitizedValue, "divingknife\n\nOwned: 4")
end)

-- T6: merchant balance ------------------------------------------------------------------------------

run_test("T6 sale skipped for merchant balance keeps the crate and the choice", function()
    local env = new_env({ multiplayer = false, })
    env.load_mod()
    local knife = env.new_prefab("divingknife", 29, false)
    local bandage = env.new_prefab("bandage", 15, false)
    local store_info = env.new_store_info("merchant_t6", 20)
    local inv = {
        env.new_item(bandage, { id = 1401, quality = 0, condition = 100, }),
        env.new_item(knife, { id = 1402, quality = 0, condition = 100, }),
        env.new_item(knife, { id = 1403, quality = 3, condition = 100, }),
    }
    local w = env.new_world(store_info, inv, {})
    w.store_raw.ModifySellQuantity(env.new_purchased_item(bandage, 1), 1)
    w.store_raw.RefreshStoreSellList()
    local row = find_row(w.store_raw.storeSellList.Content, knife)
    plus_on(row, 2).OnClicked()
    -- CargoManager.SellItems skips a crate line the merchant cannot pay for.
    w.store_raw.SellItems(env.StoreTab.Sell)
    eq("only the bandage sold", #env.removed_queue, 1)
    eq("bandage removed", env.removed_queue[1] and env.removed_queue[1].ID, 1401)
    eq("knife stays in the crate", w.cm_raw.GetSellCrateItem(store_info, knife).Quantity, 1)
    local by_store = Quartermaster.store.get_state().choices.sell
    eq("Masterwork choice kept", by_store and by_store.merchant_t6.divingknife[3], 1)
    w.store_raw.RefreshStoreSellList()
    eq("Masterwork line still shows 1 chosen", chosen_text(row, 2), "1")
    eq("Normal line shows 0 chosen", chosen_text(row, 1), "0")
end)

-- T7: guards ----------------------------------------------------------------------------------------

run_test("T7 guards: store changed, no sub-sell permission, missing quality label", function()
    local env = new_env({ multiplayer = false, })
    env.load_mod()
    local knife = env.new_prefab("divingknife", 29, false)
    local store_a = env.new_store_info("merchant_t7a", 5000)
    local store_b = env.new_store_info("merchant_t7b", 5000)
    local items = {
        env.new_item(knife, { id = 1501, quality = 0, condition = 100, }),
        env.new_item(knife, { id = 1502, quality = 2, condition = 100, }),
    }
    local w = env.new_world(store_a, items, {})
    w.store_raw.RefreshStoreSellList()
    local stale_plus = plus_on(find_row(w.store_raw.storeSellList.Content, knife), 2)
    w.store_raw.ActiveStore = store_b
    eq("click after the active store changed does nothing", stale_plus.OnClicked(), false)
    eq("no crate line at the new store", w.cm_raw.GetSellCrateItem(store_b, knife), nil)
    eq("no crate line at the old store", w.cm_raw.GetSellCrateItem(store_a, knife), nil)
    eq("no choice recorded", Quartermaster.store.get_state().choices.sell, nil)

    local env2 = new_env({ multiplayer = false, })
    env2.localized_table["itemname.quality2"] = nil -- the game has no text for this quality
    env2.load_mod()
    local knife2 = env2.new_prefab("divingknife", 29, false)
    local store_c = env2.new_store_info("merchant_t7c", 5000)
    local sub = {
        env2.new_item(knife2, { id = 1511, quality = 0, condition = 100, }),
        env2.new_item(knife2, { id = 1512, quality = 2, condition = 100, }),
    }
    local w2 = env2.new_world(store_c, {}, sub)
    w2.store_raw.HasSellSubPermissions = false
    w2.store_raw.RefreshStoreSellFromSubList()
    local row = find_row(w2.store_raw.storeSellFromSubList.Content, knife2)
    local plus = plus_on(row, 2)
    eq("sub [+] disabled without permission", plus.Enabled, false)
    eq("sub [+] click refused without permission", plus.OnClicked(), false)
    eq("sub crate untouched", w2.cm_raw.GetSubCrateItem(store_c, knife2), nil)
    eq("missing quality label falls back to Q2", line_text(row, 2, 1), "Q2")
    eq("other labels still come from the game", line_text(row, 1, 1), "Normal quality")
end)

-- T8: the game's two-number owned text --------------------------------------------------------------

run_test("T8 owned split keeps the game's two-number owned text", function()
    local env = new_env({ multiplayer = false, })
    env.load_mod()
    local knife = env.new_prefab("divingknife", 29, false)
    local store_info = env.new_store_info("merchant_t8", 5000)
    local inv = {}
    for i = 1, 4 do inv[#inv + 1] = env.new_item(knife, { id = 1600 + i, quality = 0, condition = 100, }) end
    inv[#inv + 1] = env.new_item(knife, { id = 1605, quality = 3, condition = 100, })
    inv[#inv + 1] = env.new_item(knife, { id = 1606, quality = 3, condition = 100, })
    -- One more knife bought but empty: NonEmpty 6, Total 7.
    local w = env.new_world(store_info, inv, {}, { { prefab = knife, qty = 1, empty = true, }, })
    w.store_raw._owned_label_width = 400
    w.store_raw.UpdateOwnedItems()
    w.store_raw.RefreshStoreSellList()
    local row = find_row(w.store_raw.storeSellList.Content, knife)
    eq("two-number base text kept", row.FindChild("owned", true).Text.SanitizedValue, "Owned: 6 (7) (5 Normal, 2 Masterwork)")
end)

-- B1 / T9: the inventory Sell tab shows a rejected copy again once the window ends -----------------

local function b1_setup(start)
    local env = new_env({ multiplayer = true, start_time = start, })
    env.load_mod()
    local knife = env.new_prefab("divingknife", 29, false)
    local store_info = env.new_store_info("merchant_b1", 5000)
    local inv = {
        env.new_item(knife, { id = 1701, quality = 0, condition = 100, }),
        env.new_item(knife, { id = 1702, quality = 3, condition = 100, }),
    }
    local w = env.new_world(store_info, inv, {})
    w.store_raw.RefreshStoreSellList()
    local row = find_row(w.store_raw.storeSellList.Content, knife)
    plus_on(row, 2).OnClicked()
    w.store_raw.SellItems(env.StoreTab.Sell)
    env.advance(start + 2)
    w.cm_raw.SetSoldItems({}) -- the server rejected the sale
    w.store_raw.RefreshStoreSellList() -- a rebuild inside the window hides the withheld copy
    return env, w, row
end

run_test("B1 MP Sell tab: an open store shows a rejected copy again when the 10 s window ends", function()
    local env, w, row = b1_setup(100)
    eq("B1 hidden inside the window", row.UserData.Quantity, 1)
    eq("B1 no lines inside the window", row.FindChild("sbq_quality_group", false), nil)
    env.advance(110)
    eq("B1 no refresh requested before the window has passed", w.store_raw.needsRefresh, false)
    env.advance(110.3)
    eq("B1 refresh requested once the window ends", w.store_raw.needsRefresh, true)
    eq("B1 sellable list refresh requested", w.store_raw.needsItemsToSellRefresh, true)
    w.store_raw.Update()
    eq("B1 copy shown again without user action", row.UserData.Quantity, 2)
    check("B1 quality lines back", row.FindChild("sbq_quality_group", false) ~= nil)
end)

run_test("B1 does nothing when the store is closed, on another tab, after round end or after a reload", function()
    local env, w = b1_setup(200)
    w.campaign.ShowCampaignUI = false
    env.advance(211)
    eq("B1 closed campaign UI: no refresh", w.store_raw.needsRefresh, false)

    env, w = b1_setup(300)
    w.store_raw.campaignUI.SelectedTab = env.InteractionType.Map
    env.advance(311)
    eq("B1 other campaign tab: no refresh", w.store_raw.needsRefresh, false)

    env, w = b1_setup(400)
    env.hooks.roundEnd["Quartermaster.roundEnd"]()
    env.advance(411)
    eq("B1 round ended: no refresh", w.store_raw.needsRefresh, false)

    env, w = b1_setup(500)
    w.campaign.ShowCampaignUI = false -- closed while reloading, so the reload itself asks nothing
    env.load_mod()
    w.campaign.ShowCampaignUI = true
    env.advance(511)
    eq("B1 Lua reloaded: the old load's timer does nothing", w.store_raw.needsRefresh, false)
end)

-- B2 / T9: cl_reloadlua with the store open ---------------------------------------------------------

local function b2_setup()
    local env = new_env({ multiplayer = false, })
    env.load_mod()
    local knife = env.new_prefab("divingknife", 29, false)
    local req_wrench = env.new_prefab("wrench", 20, false)
    local store_info = env.new_store_info("merchant_b2", 5000, { req_wrench, })
    local inv = {
        env.new_item(knife, { id = 1801, quality = 0, condition = 100, }),
        env.new_item(knife, { id = 1802, quality = 3, condition = 100, }),
        env.new_item(req_wrench, { id = 1803, quality = 0, condition = 100, }),
        env.new_item(req_wrench, { id = 1804, quality = 2, condition = 100, }),
    }
    local w = env.new_world(store_info, inv, {})
    w.store_raw.RefreshStoreSellList()
    local row = find_row(w.store_raw.storeSellList.Content, knife)
    plus_on(row, 2).OnClicked() -- choose the Masterwork copy
    w.store_raw.RefreshStoreSellList()
    return env, w, row, find_row(w.store_raw.storeRequestedGoodGroup, req_wrench), knife
end

run_test("B2 reload with the store open: the sell tabs are rebuilt from the new, empty state", function()
    local env, w, row, _, knife = b2_setup()
    local old_group = row.FindChild("sbq_quality_group", false)
    eq("B2 before reload Masterwork chosen", chosen_text(row, 2), "1")
    env.load_mod()
    eq("B2 rebuild requested after a successful install", w.store_raw.needsRefresh, true)
    w.store_raw.Update()
    local new_group = row.FindChild("sbq_quality_group", false)
    check("B2 old line group replaced", new_group ~= nil and new_group ~= old_group)
    eq("B2 only one line group on the row", #row._children, 2)
    -- The crate still holds 1 knife; with no stored choice it reconciles to the lowest quality.
    eq("B2 old Masterwork choice gone", chosen_text(row, 2), "0")
    eq("B2 crate reconciled to Normal", chosen_text(row, 1), "1")
    eq("B2 new choice honoured", plus_on(row, 2).OnClicked(), true)
    eq("B2 crate grows", w.cm_raw.GetSellCrateItem(w.store_raw.ActiveStore, knife).Quantity, 2)
    eq("B2 new choice recorded", Quartermaster.store.get_state().choices.sell.merchant_b2.divingknife[3], 1)

    -- A closed store is rebuilt by vanilla when it opens, so a reload then asks nothing.
    w.campaign.ShowCampaignUI = false
    env.load_mod()
    eq("B2 closed store: no rebuild requested", w.store_raw.needsRefresh, false)
end)

run_test("B2 failed install after a reload removes the earlier load's lines and restores the rows", function()
    local env, w, row, req_row = b2_setup()
    check("B2f lines before", row.FindChild("sbq_quality_group", false) ~= nil and req_row.FindChild("sbq_quality_group", false) ~= nil)
    local deals_parent = w.store_raw.storeRequestedGoodGroup.Parent
    -- Vanilla deals frame with one requested row: header 80 + divider 3 + row 80.
    check("B2f deals frame grown", deals_parent.Rect.Height > 163)
    env.logs = {}
    env.fail_patch = "SendCampaignState"
    env.load_mod()
    eq("B2f inactive", Quartermaster.store.is_active(), false)
    eq("B2f one log line, then the tablet-only load line", #env.logs, 2)
    eq("B2f list row lines removed", row.FindChild("sbq_quality_group", false), nil)
    eq("B2f list row height restored", row.Rect.Height, 80)
    eq("B2f list row top group not fixed", row._children[1].RectTransform.IsFixedSize, false)
    eq("B2f requested row lines removed", req_row.FindChild("sbq_quality_group", false), nil)
    eq("B2f requested row height restored", req_row.Rect.Height, 80)
    eq("B2f deals frame back to vanilla", deals_parent.Rect.Height, 163)
end)

-- E1 / T9: owned split only from a complete scan ----------------------------------------------------

run_test("E1 owned split shows only after both the sub scan and the crew scan succeed", function()
    for _, which in ipairs({ "fail_sub_scan", "fail_crew_scan", }) do
        local env = new_env({ multiplayer = false, })
        env.load_mod()
        local knife = env.new_prefab("divingknife", 29, false)
        local store_info = env.new_store_info("merchant_e1", 5000)
        local inv = {
            env.new_item(knife, { id = 1901, quality = 0, condition = 100, }),
            env.new_item(knife, { id = 1902, quality = 3, condition = 100, }),
        }
        local sub = {
            env.new_item(knife, { id = 1911, quality = 0, condition = 100, }),
            env.new_item(knife, { id = 1912, quality = 3, condition = 100, }),
        }
        local w = env.new_world(store_info, inv, sub)
        env[which] = true
        w.store_raw.UpdateOwnedItems()
        w.store_raw.RefreshStoreSellList()
        local row = find_row(w.store_raw.storeSellList.Content, knife)
        eq(which .. ": vanilla text while the scan fails", row.FindChild("owned", true).Text.SanitizedValue, "Owned: 4")
        eq(which .. ": vanilla tooltip while the scan fails", row.ToolTip.SanitizedValue, "divingknife\n\nOwned: 4")
        local scans = w.sub_scan_counter.count
        w.store_raw.UpdateOwnedItems()
        eq(which .. ": unchanged totals still rescan after a failed scan", w.sub_scan_counter.count, scans + 1)
        env[which] = false
        w.store_raw.UpdateOwnedItems()
        w.store_raw.RefreshStoreSellList()
        eq(which .. ": split once both scans succeed", row.FindChild("owned", true).Text.SanitizedValue,
            "Owned: 4 (2 Normal, 2 Masterwork)")
    end
end)

-- E2 / T9: a failed line build leaves the row vanilla -----------------------------------------------

run_test("E2 failed line build removes the partial group and restores height and IsFixedSize", function()
    local env = new_env({ multiplayer = false, })
    env.load_mod()
    local knife = env.new_prefab("divingknife", 29, false)
    local store_info = env.new_store_info("merchant_e2", 5000)
    local inv = {
        env.new_item(knife, { id = 2001, quality = 0, condition = 100, }),
        env.new_item(knife, { id = 2002, quality = 3, condition = 100, }),
    }
    local w = env.new_world(store_info, inv, {})
    local real_button = GUI.Button
    local buttons = 0
    GUI.Button = function(...)
        buttons = buttons + 1
        if buttons == 3 then error("simulated GUI failure") end -- first button of the second line
        return real_button(...)
    end
    w.store_raw.RefreshStoreSellList()
    GUI.Button = real_button
    local row = find_row(w.store_raw.storeSellList.Content, knife)
    eq("E2 no partial group left", row.FindChild("sbq_quality_group", false), nil)
    eq("E2 row keeps only its vanilla child", #row._children, 1)
    eq("E2 row height vanilla", row.Rect.Height, 80)
    eq("E2 top group not fixed", row._children[1].RectTransform.IsFixedSize, false)
    local logged = false
    for _, line in ipairs(env.logs) do
        if line:find("build_quality_group", 1, true) then logged = true end
    end
    check("E2 error logged", logged)

    -- The next build works; removing the lines later also restores IsFixedSize.
    w.store_raw.RefreshStoreSellList()
    check("E2 lines built on retry", row.FindChild("sbq_quality_group", false) ~= nil)
    eq("E2 top group fixed while lines show", row._children[1].RectTransform.IsFixedSize, true)
    inv[2].Removed = true
    w.store_raw.RefreshStoreSellList()
    eq("E2 lines removed", row.FindChild("sbq_quality_group", false), nil)
    eq("E2 removal restores height", row.Rect.Height, 80)
    eq("E2 removal restores IsFixedSize", row._children[1].RectTransform.IsFixedSize, false)
end)

-- E3 / T9: a fallback label is not cached -----------------------------------------------------------

run_test("E3 a Q<n> fallback label is retried on the next build", function()
    local env = new_env({ multiplayer = false, })
    env.load_mod()
    local knife = env.new_prefab("divingknife", 29, false)
    local store_info = env.new_store_info("merchant_e3", 5000)
    local inv = {
        env.new_item(knife, { id = 2101, quality = 0, condition = 100, }),
        env.new_item(knife, { id = 2102, quality = 3, condition = 100, }),
    }
    local w = env.new_world(store_info, inv, {})
    local real_get = TextManager.Get
    TextManager.Get = function(tag)
        if tag == "itemname.quality3" then error("text not loaded yet") end
        return real_get(tag)
    end
    w.store_raw.RefreshStoreSellList()
    local row = find_row(w.store_raw.storeSellList.Content, knife)
    eq("E3 fallback while the text fails", line_text(row, 2, 1), "Q3")
    TextManager.Get = real_get
    w.store_raw.RefreshStoreSellList()
    eq("E3 game label on the next build", line_text(row, 2, 1), "Masterwork quality")
end)

-- E4 / T9: re-apply the split after the forced rescan, tooltip and crate rows included --------------

run_test("E4 forced rescan re-applies the split to list and crate rows, tooltips included", function()
    local env = new_env({ multiplayer = false, })
    env.load_mod()
    local knife = env.new_prefab("divingknife", 29, false)
    local store_info = env.new_store_info("merchant_e4", 5000)
    local k2 = env.new_item(knife, { id = 2202, quality = 0, condition = 100, })
    local sub = {
        env.new_item(knife, { id = 2201, quality = 0, condition = 100, }),
        k2,
        env.new_item(knife, { id = 2203, quality = 3, condition = 100, }),
    }
    local w = env.new_world(store_info, {}, sub)
    w.store_raw.UpdateOwnedItems()
    w.store_raw.ModifySellFromSubQuantity(env.new_purchased_item(knife, 1), 1)
    w.store_raw.RefreshShoppingCrateList(env.StoreTab.SellSub)
    w.store_raw.RefreshStoreSellFromSubList()
    local row = find_row(w.store_raw.storeSellFromSubList.Content, knife)
    eq("E4 first split", row.FindChild("owned", true).Text.SanitizedValue, "Owned: 3 (2 Normal, 1 Masterwork)")

    -- Same total, different qualities: the 1.5 s UpdateOwnedItems skips the sub walk (F9).
    k2.Removed = true
    sub[#sub + 1] = env.new_item(knife, { id = 2204, quality = 3, condition = 100, })
    w.store_raw.UpdateOwnedItems()
    -- Vanilla order (RefreshSelling): crate list first, then the store list with the forced rescan.
    w.store_raw.RefreshShoppingCrateList(env.StoreTab.SellSub)
    w.store_raw.RefreshStoreSellFromSubList()

    local new_split = "Owned: 3 (1 Normal, 2 Masterwork)"
    eq("E4 list row label re-applied", row.FindChild("owned", true).Text.SanitizedValue, new_split)
    eq("E4 list row tooltip re-applied, old line replaced", row.ToolTip.SanitizedValue,
        "divingknife\n\nOwned: 3\n1 Normal, 2 Masterwork")
    local crate_row = find_row(w.store_raw.shoppingCrateSellFromSubList.Content, knife)
    eq("E4 crate row label re-applied", crate_row.FindChild("owned", true).Text.SanitizedValue, new_split)
    eq("E4 crate row tooltip re-applied", crate_row.ToolTip.SanitizedValue, "divingknife\n\nOwned: 3\n1 Normal, 2 Masterwork")
end)

-- MF1: an existing choice survives while the crate holds the item, selector shown or not ------------

run_test("MF1 choice kept while the other quality briefly leaves; no implicit choice for a single-quality item", function()
    local env = new_env({ multiplayer = false, })
    env.load_mod()
    local knife = env.new_prefab("divingknife", 29, false)
    local store_info = env.new_store_info("merchant_mf1", 5000)
    local normal = env.new_item(knife, { id = 3001, quality = 0, condition = 100, })
    local masterwork = env.new_item(knife, { id = 3002, quality = 3, condition = 100, })
    local sub = { normal, masterwork, }
    local w = env.new_world(store_info, {}, sub)
    w.store_raw.RefreshStoreSellFromSubList()
    local row = find_row(w.store_raw.storeSellFromSubList.Content, knife)
    eq("MF1 choose Masterwork", plus_on(row, 2).OnClicked(), true)

    table.remove(sub, 1) -- the Normal copy leaves the sub (picked up, moved)
    w.store_raw.RefreshStoreSellFromSubList()
    local single = row.FindChild("sbq_quality_group", false)
    eq("MF1 single quality now: one Masterwork line (G1)", single and #single._children, 1)
    eq("MF1 the single line shows the kept choice", chosen_text(row, 1), "1")
    local by_tab = Quartermaster.store.get_state().choices.sell_sub
    eq("MF1 Masterwork choice kept while the crate holds it", by_tab and by_tab.merchant_mf1.divingknife[3], 1)

    table.insert(sub, 1, normal) -- and comes back
    w.store_raw.RefreshStoreSellFromSubList()
    eq("MF1 Masterwork still chosen", chosen_text(row, 2), "1")
    eq("MF1 Normal not chosen", chosen_text(row, 1), "0")
    w.store_raw.SellItems(env.StoreTab.SellSub)
    eq("MF1 sale takes the chosen Masterwork", env.removed_queue[1] and env.removed_queue[1].ID, 3002)

    -- A single-quality item with no choice gets none, so it still defaults to lowest first.
    local env2 = new_env({ multiplayer = false, })
    env2.load_mod()
    local knife2 = env2.new_prefab("divingknife", 29, false)
    local store2 = env2.new_store_info("merchant_mf1b", 5000)
    local normal2 = env2.new_item(knife2, { id = 3011, quality = 0, condition = 100, })
    local sub2 = { env2.new_item(knife2, { id = 3012, quality = 3, condition = 100, }), }
    local w2 = env2.new_world(store2, {}, sub2)
    w2.store_raw.ModifySellFromSubQuantity(env2.new_purchased_item(knife2, 1), 1)
    w2.store_raw.RefreshStoreSellFromSubList()
    eq("MF1 no implicit choice for a single-quality item", Quartermaster.store.get_state().choices.sell_sub, nil)
    sub2[#sub2 + 1] = normal2
    w2.store_raw.RefreshStoreSellFromSubList()
    local row2 = find_row(w2.store_raw.storeSellFromSubList.Content, knife2)
    eq("MF1 lower copy appears: lowest first", chosen_text(row2, 1), "1")
    eq("MF1 Masterwork not chosen", chosen_text(row2, 2), "0")
end)

-- MF2: choices of other stores are dropped when their crate no longer holds the item ---------------

run_test("MF2 a refresh at another store drops the first store's choice once its crate is empty", function()
    local env = new_env({ multiplayer = false, })
    env.load_mod()
    local knife = env.new_prefab("divingknife", 29, false)
    local store_a = env.new_store_info("merchant_mf2a", 5000)
    local store_b = env.new_store_info("merchant_mf2b", 5000)
    local sub = {
        env.new_item(knife, { id = 3101, quality = 0, condition = 100, }),
        env.new_item(knife, { id = 3102, quality = 3, condition = 100, }),
    }
    local w = env.new_world(store_a, {}, sub)
    w.store_raw.RefreshStoreSellFromSubList()
    local row = find_row(w.store_raw.storeSellFromSubList.Content, knife)
    eq("MF2 choose Masterwork at A", plus_on(row, 2).OnClicked(), true)

    w.store_raw.ActiveStore = store_b
    w.store_raw.RefreshStoreSellFromSubList()
    eq("MF2 A's choice kept while A's crate holds it", Quartermaster.store.get_state().choices.sell_sub.merchant_mf2a.divingknife[3], 1)
    w.modify_crate(w.cm_raw._sub_crate, "merchant_mf2a", knife, -1) -- A's sub crate cleared
    w.store_raw.RefreshStoreSellFromSubList()
    eq("MF2 A's choice dropped at B's refresh", Quartermaster.store.get_state().choices.sell_sub, nil)

    w.modify_crate(w.cm_raw._sub_crate, "merchant_mf2a", knife, 1) -- refilled to 1
    w.store_raw.ActiveStore = store_a
    w.store_raw.RefreshStoreSellFromSubList()
    eq("MF2 back at A: default lowest first", chosen_text(row, 1), "1")
    eq("MF2 back at A: old Masterwork choice not used", chosen_text(row, 2), "0")
end)

-- MF3: a failed install after a good load gives the rows back their vanilla owned text -------------

run_test("MF3 failed install after a reload has vanilla rewrite owned text and tooltips", function()
    local env, w, row = b2_setup()
    local knife = row.UserData.ItemPrefab
    w.store_raw.UpdateOwnedItems()
    w.store_raw.RefreshShoppingCrateList(env.StoreTab.Sell)
    w.store_raw.RefreshStoreSellList()
    local split = "Owned: 2 (1 Normal, 1 Masterwork)"
    eq("MF3 list row split before", row.FindChild("owned", true).Text.SanitizedValue, split)
    local crate_row = find_row(w.store_raw.shoppingCrateSellList.Content, knife)
    eq("MF3 crate row split before", crate_row.FindChild("owned", true).Text.SanitizedValue, split)

    env.fail_patch = "SendCampaignState"
    env.load_mod()
    eq("MF3 inactive", Quartermaster.store.is_active(), false)
    eq("MF3 vanilla rebuild requested", w.store_raw.needsRefresh, true)
    w.store_raw.Update()
    eq("MF3 list row vanilla text", row.FindChild("owned", true).Text.SanitizedValue, "Owned: 2")
    eq("MF3 list row vanilla tooltip", row.ToolTip.SanitizedValue, "divingknife\n\nOwned: 2")
    crate_row = find_row(w.store_raw.shoppingCrateSellList.Content, knife)
    eq("MF3 crate row vanilla text", crate_row.FindChild("owned", true).Text.SanitizedValue, "Owned: 2")
    eq("MF3 crate row vanilla tooltip", crate_row.ToolTip.SanitizedValue, "divingknife\n\nOwned: 2")
end)

-- MF4: the timer members are part of the all-or-nothing install -------------------------------------

run_test("MF4 missing Timer.Wait or Timer.GetTime rolls back the install", function()
    for _, member in ipairs({ "Wait", "GetTime", }) do
        local env = new_env({ multiplayer = true, })
        Timer[member] = nil
        env.load_mod()
        eq("MF4 inactive without Timer." .. member, Quartermaster.store.is_active(), false)
        eq("MF4 no patches without Timer." .. member, env.count_patches(), 0)
        eq("MF4 one log line without Timer." .. member .. ", then the tablet-only load line", #env.logs, 2)
        check("MF4 log names Timer." .. member, env.logs[1] ~= nil and env.logs[1]:find("Timer", 1, true) ~= nil)
    end
end)

-- G1: one quality line when the player owns a copy above Normal ------------------------------------

run_test("G1 rows show their quality when anything above Normal is owned; all-Normal items stay vanilla", function()
    local env = new_env({ multiplayer = false, })
    env.load_mod()
    local welder = env.new_prefab("weldingtool", 20, false)
    local drill = env.new_prefab("handheldelectricdrill", 40, false)
    local bandage = env.new_prefab("bandage", 15, false) -- no Quality component: always quality 0
    local wrench = env.new_prefab("wrench", 20, false) -- a requested good
    local store_info = env.new_store_info("merchant_g1", 5000, { wrench, })
    local inv = {
        env.new_item(welder, { id = 4001, quality = 1, condition = 100, }),
        env.new_item(welder, { id = 4002, quality = 2, condition = 100, }),
        env.new_item(welder, { id = 4003, quality = 2, condition = 100, }),
        env.new_item(drill, { id = 4011, quality = 1, condition = 100, }),
        env.new_item(bandage, { id = 4021, quality = 0, condition = 100, }),
        env.new_item(bandage, { id = 4022, quality = 0, condition = 100, }),
        env.new_item(wrench, { id = 4031, quality = 1, condition = 100, }),
    }
    local sub = {
        env.new_item(welder, { id = 4101, quality = 0, condition = 100, }),
        env.new_item(welder, { id = 4102, quality = 0, condition = 100, }),
        env.new_item(welder, { id = 4103, quality = 0, condition = 100, }),
        env.new_item(wrench, { id = 4131, quality = 0, condition = 100, }),
        env.new_item(bandage, { id = 4121, quality = 0, condition = 100, }),
    }
    -- The owner's example: 12 welding tools owned (9 Normal, 1 Good, 2 Excellent), 3 sellable on the sub.
    local w = env.new_world(store_info, inv, sub, { { prefab = welder, qty = 6, }, })
    w.store_raw.UpdateOwnedItems()
    w.store_raw.RefreshStoreSellFromSubList()
    w.store_raw.RefreshStoreSellList()

    local welder_row = find_row(w.store_raw.storeSellFromSubList.Content, welder)
    local group = welder_row.FindChild("sbq_quality_group", false)
    check("G1 sub welder row has a line group", group ~= nil)
    eq("G1 sub welder: one line", group and #group._children, 1)
    eq("G1 sub welder line is Normal", line_text(welder_row, 1, 1), "Normal quality")
    eq("G1 sub welder line shows 3 sellable", line_text(welder_row, 1, 2), "3")
    eq("G1 sub welder line shows 0 chosen", chosen_text(welder_row, 1), "0")
    eq("G1 showing a line creates no choice", Quartermaster.store.get_state().choices.sell_sub, nil)

    local drill_row = find_row(w.store_raw.storeSellList.Content, drill)
    eq("G1 drill: one Good line", drill_row.FindChild("sbq_quality_group", false) and line_text(drill_row, 1, 1),
        "Good quality")
    eq("G1 drill line shows 1 sellable", line_text(drill_row, 1, 2), "1")

    local req_row = find_row(w.store_raw.storeRequestedSubGoodGroup, wrench)
    eq("G1 requested good: one Normal line", req_row.FindChild("sbq_quality_group", false) and line_text(req_row, 1, 1),
        "Normal quality")

    for _, list in ipairs({ w.store_raw.storeSellList, w.store_raw.storeSellFromSubList, }) do
        local bandage_row = find_row(list.Content, bandage)
        eq("G1 all-Normal bandage: no lines", bandage_row.FindChild("sbq_quality_group", false), nil)
        eq("G1 all-Normal bandage: vanilla height", bandage_row.Rect.Height, 80)
        eq("G1 all-Normal bandage: vanilla owned text", bandage_row.FindChild("owned", true).Text.SanitizedValue, "Owned: 3")
    end

    -- The line follows the vanilla crate without storing a choice; a click stores one.
    w.store_raw.ModifySellFromSubQuantity(env.new_purchased_item(welder, 1), 1)
    w.store_raw.RefreshStoreSellFromSubList()
    eq("G1 line shows the vanilla crate count", chosen_text(welder_row, 1), "1")
    eq("G1 still no stored choice", Quartermaster.store.get_state().choices.sell_sub, nil)
    eq("G1 [+] on the single line", plus_on(welder_row, 1).OnClicked(), true)
    eq("G1 crate 2", w.cm_raw.GetSubCrateItem(store_info, welder).Quantity, 2)
    eq("G1 click stores the choice", Quartermaster.store.get_state().choices.sell_sub.merchant_g1.weldingtool[0], 2)
end)

run_test("G1 a sellable copy above Normal shows its line even when the owned scan failed", function()
    local env = new_env({ multiplayer = false, })
    env.load_mod()
    local drill = env.new_prefab("handheldelectricdrill", 40, false)
    local store_info = env.new_store_info("merchant_g1b", 5000)
    local w = env.new_world(store_info, { env.new_item(drill, { id = 4201, quality = 1, condition = 100, }), }, {})
    env.fail_crew_scan = true
    w.store_raw.UpdateOwnedItems()
    w.store_raw.RefreshStoreSellList()
    local row = find_row(w.store_raw.storeSellList.Content, drill)
    eq("G1b Good line without a completed scan", row.FindChild("sbq_quality_group", false) and line_text(row, 1, 1),
        "Good quality")
    eq("G1b owned text stays vanilla while the scan fails", row.FindChild("owned", true).Text.SanitizedValue, "Owned: 1")
end)

-- Genetic material on the sell tabs (GN) ---------------------------------------------------------------
-- Data precondition (Content/Items/Genetic/genetic.xml): geneticmaterialcrawler and its variantof genes have
-- a Price (baseprice 750, merchantcity and merchantresearch; the husk gene adds its own merchanthusk Price,
-- whose merge with the crawler's was not checked), maxstacksize 1,
-- allowsellingwhenbroken="true", a GeneticMaterial component and an ItemContainer nest with allowaccess="false"
-- (a combined gene sits in it). geneticmaterial_unresearched (Price 300) and stabilozine (medical.xml, Price 40)
-- have no GeneticMaterial component, so they are split by quality like any other item.

local GN_COMP = "Barotrauma.Items.Components."

local function gn_prefab(env, id, name, price)
    local p = env.new_prefab(id, price or 750, true)
    p.Name = name -- the store double's SetOwnedText writes the name into the tooltip as a string
    return p
end

-- A gene as genetic.xml builds it: Holdable, ItemContainer (the closed nest), GeneticMaterial.
local function gn_gene(env, prefab, opts_g)
    opts_g = opts_g or {}
    local it = env.new_item(prefab, {
        id = opts_g.id,
        condition = opts_g.condition,
        components = {
            { _clr_type = GN_COMP .. "Holdable", },
            { _clr_type = GN_COMP .. "ItemContainer", },
            { _clr_type = GN_COMP .. "GeneticMaterial", Tainted = opts_g.tainted == true, },
        },
    })
    it._contained = {}
    it._inventory = env.item_inventory(true, false)
    return it
end

local function gn_combine(host, nested)
    nested.Container = host
    host._contained[#host._contained + 1] = nested
    return host
end

local function gn_line_texts(row)
    local group = row.FindChild("sbq_quality_group", false)
    if group == nil then return "" end
    local parts = {}
    for _, line in ipairs(group._children) do
        parts[#parts + 1] = line._children[1].Text.SanitizedValue .. " " .. line._children[2].Text.SanitizedValue
            .. "/" .. line.FindChild("sbq_q_count", false).Text.SanitizedValue
    end
    return table.concat(parts, "; ")
end

local function gn_owned(row)
    return row.FindChild("owned", true).Text.SanitizedValue
end

run_test("core: GN variant order, reconciliation and owned split for genes", function()
    local sorted = core.sorted_qualities({ ["clean|b"] = 1, ["?"] = 1, clean = 2, ["tainted|a"] = 1, tainted = 3,
        ["clean|a"] = 1, })
    eq("GN pick order", table.concat(sorted, ","), "tainted,tainted|a,clean,clean|a,clean|b,?")
    eq("GN qualities still lowest first", table.concat(core.sorted_qualities({ [3] = 1, [0] = 1, [1] = 2, }), ","),
        "0,1,3")

    local avail = { tainted = 1, ["tainted|a"] = 1, clean = 2, ["clean|a"] = 1, }
    local up = core.reconcile_choice(avail, nil, 3)
    eq("GN default takes tainted", up.tainted, 1)
    eq("GN then tainted combined", up["tainted|a"], 1)
    eq("GN then clean", up.clean, 1)
    eq("GN not clean combined", up["clean|a"], nil)
    local down = core.reconcile_choice(avail, { tainted = 1, clean = 2, ["clean|a"] = 1, }, 2)
    eq("GN decrease drops clean combined first", down["clean|a"], nil)
    eq("GN then clean", down.clean, 1)
    eq("GN tainted kept", down.tainted, 1)

    local items = {
        { item = "c90", id = 1, prefab_id = "g", variant = "clean", condition_pct = 90, },
        { item = "c10", id = 2, prefab_id = "g", variant = "clean", condition_pct = 10, },
        { item = "t50", id = 3, prefab_id = "g", variant = "tainted", condition_pct = 50, },
        { item = "t20", id = 4, prefab_id = "g", variant = "tainted", condition_pct = 20, },
    }
    local _, chosen = core.order_items_for_sale(items, { g = 3, }, nil)
    eq("GN sale picks tainted weakest first, then clean weakest", chosen.g[1].id .. "," .. chosen.g[2].id .. ","
        .. chosen.g[3].id, "4,3,2")
    local grouped = core.group_items_by_prefab(items)
    eq("GN grouping by variant", grouped.g.count_by_q.tainted .. "/" .. grouped.g.count_by_q.clean, "2/2")

    local labels = { clean = "Clean", tainted = "Tainted", ["tainted|a"] = "Tainted + A", }
    eq("GN all clean owned: vanilla text", core.format_owned_split("Owned: 3", 3, {}, labels, nil), nil)
    local r = core.format_owned_split("Owned: 5", 5, { tainted = 2, ["tainted|a"] = 1, }, labels, nil)
    eq("GN owned split in pick order, Clean derived", r.display, "Owned: 5 (2 Tainted, 1 Tainted + A, 2 Clean)")
    local compact = core.format_owned_split("Owned: 5", 5, { tainted = 2, }, labels, function(s) return #s <= 22 end)
    eq("GN compact split leaves Clean out", compact.display, "Owned: 5 (2 Tainted)")
    eq("GN compact keeps the breakdown", compact.breakdown, "2 Tainted, 3 Clean")
    local never_cut = core.format_owned_split("Owned: 5", 5, { tainted = 2, }, labels, function(s) return #s <= 10 end)
    eq("GN too narrow: the game's text, never a cut split", never_cut.display, "Owned: 5")
end)

run_test("GN1 SP Sell: Tainted and Clean lines, tainted first, external decrease, sale of the chosen copies", function()
    local env = new_env({ multiplayer = false, })
    env.load_mod()
    local hammer = gn_prefab(env, "geneticmaterialhammerhead", "Genetic Material (Hammerhead)")
    local mud = gn_prefab(env, "geneticmaterialmudraptor", "Genetic Material (Mudraptor)")
    local unresearched = env.new_prefab("geneticmaterial_unresearched", 300, false)
    local stabilozine = env.new_prefab("stabilozine", 40, false)
    local store_info = env.new_store_info("merchant_gn1", 50000)
    local inv = {
        gn_gene(env, hammer, { id = 6001, condition = 40, }),
        gn_gene(env, hammer, { id = 6002, condition = 10, }),
        gn_gene(env, hammer, { id = 6003, tainted = true, condition = 70, }),
        gn_gene(env, hammer, { id = 6004, tainted = true, condition = 20, }),
        gn_gene(env, mud, { id = 6011, condition = 30, }),
        gn_gene(env, mud, { id = 6012, condition = 60, }),
        env.new_item(unresearched, { id = 6021, }),
        env.new_item(unresearched, { id = 6022, }),
        env.new_item(stabilozine, { id = 6031, }),
    }
    local w = env.new_world(store_info, inv, {})
    w.store_raw.UpdateOwnedItems()
    w.store_raw.RefreshStoreSellList()

    local row = find_row(w.store_raw.storeSellList.Content, hammer)
    eq("GN1 one line per variant, tainted first", gn_line_texts(row), "Tainted 2/0; Clean 2/0")
    eq("GN1 owned split", gn_owned(row), "Owned: 4 (2 Tainted, 2 Clean)")
    for _, p in ipairs({ mud, unresearched, stabilozine, }) do
        local other = find_row(w.store_raw.storeSellList.Content, p)
        eq("GN1 " .. p.Identifier .. " looks like vanilla: no lines", other.FindChild("sbq_quality_group", false), nil)
        eq("GN1 " .. p.Identifier .. " vanilla height", other.Rect.Height, 80)
        check("GN1 " .. p.Identifier .. " vanilla owned text", not gn_owned(other):find("(", 1, true))
    end

    -- The vanilla add button takes tainted before clean; lowering the crate drops clean first.
    for _ = 1, 3 do w.store_raw.ModifySellQuantity(env.new_purchased_item(hammer, 1), 1) end
    w.store_raw.RefreshStoreSellList()
    eq("GN1 default pick: tainted, then clean", gn_line_texts(row), "Tainted 2/2; Clean 2/1")
    w.store_raw.ModifySellQuantity(env.new_purchased_item(hammer, 1), -1)
    w.store_raw.RefreshStoreSellList()
    eq("GN1 external decrease drops clean first", gn_line_texts(row), "Tainted 2/2; Clean 2/0")
    w.store_raw.ModifySellQuantity(env.new_purchased_item(hammer, 1), -1)
    w.store_raw.RefreshStoreSellList()
    eq("GN1 then tainted", gn_line_texts(row), "Tainted 2/1; Clean 2/0")

    -- Choose one clean as well: the sale takes the weakest of each line.
    eq("GN1 [+] Clean", plus_on(row, 2).OnClicked(), true)
    eq("GN1 choice keyed by variant", Quartermaster.store.get_state().choices.sell.merchant_gn1
        .geneticmaterialhammerhead.clean, 1)
    w.store_raw.SellItems(env.StoreTab.Sell)
    eq("GN1 sold 2", #env.removed_queue, 2)
    eq("GN1 weakest tainted sold", env.removed_queue[1].ID, 6004)
    eq("GN1 weakest clean sold", env.removed_queue[2].ID, 6002)
    eq("GN1 vanilla price", w.campaign.BankBalance, 1500)
    eq("GN1 choice dropped after the sale", Quartermaster.store.get_state().choices.sell, nil)
    eq("GN1 no error logged", #env.logs, 1)
end)

run_test("GN2 SP Submarine: combined genes are not offered, count in the owned split, never cut", function()
    local env = new_env({ multiplayer = false, })
    env.load_mod()
    local hammer = gn_prefab(env, "geneticmaterialhammerhead", "Genetic Material (Hammerhead)")
    local crawler = gn_prefab(env, "geneticmaterialcrawler", "Genetic Material (Crawler)")
    local store_info = env.new_store_info("merchant_gn2", 50000)
    local nested = gn_gene(env, hammer, { id = 6102, tainted = true, condition = 90, })
    local host = gn_combine(gn_gene(env, crawler, { id = 6111, condition = 50, }), nested)
    local sub = {
        gn_gene(env, hammer, { id = 6101, condition = 50, }),
        gn_gene(env, hammer, { id = 6103, tainted = true, condition = 30, }),
        nested,
        host,
        gn_gene(env, crawler, { id = 6112, condition = 80, }),
    }
    local w = env.new_world(store_info, {}, sub)
    w.store_raw.UpdateOwnedItems()
    w.store_raw.RefreshStoreSellFromSubList()

    local hammer_row = find_row(w.store_raw.storeSellFromSubList.Content, hammer)
    eq("GN2 the nested gene is not sellable", gn_line_texts(hammer_row), "Tainted 1/0; Clean 1/0")
    eq("GN2 vanilla row count agrees", hammer_row.UserData.Quantity, 2)
    eq("GN2 owned split counts the nested gene as its own copy", gn_owned(hammer_row), "Owned: 3 (2 Tainted, 1 Clean)")

    local crawler_row = find_row(w.store_raw.storeSellFromSubList.Content, crawler)
    eq("GN2 the host of a combined gene is not offered; owning it shows the line", gn_line_texts(crawler_row),
        "Clean 1/0")
    eq("GN2 crawler row count agrees", crawler_row.UserData.Quantity, 1)
    eq("GN2 owned split too wide: the game's text", gn_owned(crawler_row), "Owned: 2")
    local tip = crawler_row.ToolTip.NestedStr.Value
    check("GN2 tooltip has the full breakdown", tip:find("1 Tainted + Genetic Material (Hammerhead), 1 Clean", 1, true)
        ~= nil, tip)

    eq("GN2 [+] Clean hammerhead", plus_on(hammer_row, 2).OnClicked(), true)
    w.store_raw.SellItems(env.StoreTab.SellSub)
    eq("GN2 sold the clean one only", #env.removed_queue, 1)
    eq("GN2 clean hammerhead removed", env.removed_queue[1].ID, 6101)
    eq("GN2 combined gene untouched", nested.Removed or host.Removed, false)
end)

run_test("GN3 a combined gene the game sells gets its own line, after the uncombined ones", function()
    local env = new_env({ multiplayer = false, })
    env.load_mod()
    local crawler = gn_prefab(env, "geneticmaterialcrawler", "Genetic Material (Crawler)")
    -- A modded gene with no price, in a nest with RemoveContainedItemsOnDeconstruct: vanilla sells the host
    -- (CargoManager.cs:881-884), so the combined copy reaches the sell list.
    local modgene = gn_prefab(env, "geneticmaterialmod", "Genetic Material (Mod)")
    modgene.CanBeSold = false
    local host = gn_combine(gn_gene(env, crawler, { id = 6211, condition = 5, }),
        gn_gene(env, modgene, { id = 6212, }))
    host._inventory.Container.RemoveContainedItemsOnDeconstruct = true
    local inv = {
        host,
        gn_gene(env, crawler, { id = 6201, condition = 50, }),
        gn_gene(env, crawler, { id = 6202, tainted = true, condition = 50, }),
    }
    local w = env.new_world(env.new_store_info("merchant_gn3", 50000), inv, {})
    w.store_raw.UpdateOwnedItems()
    w.store_raw.RefreshStoreSellList()
    local row = find_row(w.store_raw.storeSellList.Content, crawler)
    eq("GN3 lines", gn_line_texts(row), "Tainted 1/0; Clean 1/0; Clean + Genetic Material (Mod) 1/0")
    for _ = 1, 2 do w.store_raw.ModifySellQuantity(env.new_purchased_item(crawler, 1), 1) end
    w.store_raw.RefreshStoreSellList()
    eq("GN3 uncombined before combined, even at lower condition", gn_line_texts(row),
        "Tainted 1/1; Clean 1/1; Clean + Genetic Material (Mod) 1/0")
    eq("GN3 [+] the combined line", plus_on(row, 3).OnClicked(), true)
    eq("GN3 [-] Tainted", minus_on(row, 1).OnClicked(), true)
    w.store_raw.SellItems(env.StoreTab.Sell)
    eq("GN3 sold 2", #env.removed_queue, 2)
    eq("GN3 clean sold", env.removed_queue[1].ID, 6201)
    eq("GN3 combined host sold", env.removed_queue[2].ID, 6211)
end)

run_test("GN4 MP: a gene sale on both tabs sends exactly the chosen copies, each paid once", function()
    -- Inventory tab: the clean line's weakest copy, tainted kept.
    local env = new_env({ multiplayer = true, start_time = 100, })
    env.load_mod()
    local hammer = gn_prefab(env, "geneticmaterialhammerhead", "Genetic Material (Hammerhead)")
    local inv = {
        gn_gene(env, hammer, { id = 6301, condition = 30, }),
        gn_gene(env, hammer, { id = 6302, tainted = true, condition = 60, }),
        gn_gene(env, hammer, { id = 6303, condition = 80, }),
    }
    local w = env.new_world(env.new_store_info("merchant_gn4", 50000), inv, {})
    w.store_raw.UpdateOwnedItems()
    w.store_raw.RefreshStoreSellList()
    local inv_row = find_row(w.store_raw.storeSellList.Content, hammer)
    eq("GN4 inventory lines", gn_line_texts(inv_row), "Tainted 1/0; Clean 2/0")
    eq("GN4 [+] Clean on the inventory tab", plus_on(inv_row, 2).OnClicked(), true)
    w.store_raw.SellItems(env.StoreTab.Sell)
    local wire = env.sent_campaign_states[1]
    eq("GN4 inventory sale sends one entry", #wire, 1)
    eq("GN4 inventory sale names the weakest clean", wire[1].id, 6301)

    -- Submarine tab: both clean copies; the server removes and pays each once, however often it is resent.
    env = new_env({ multiplayer = true, start_time = 100, server_model = true, })
    env.load_mod()
    hammer = gn_prefab(env, "geneticmaterialhammerhead", "Genetic Material (Hammerhead)")
    local sub = {
        gn_gene(env, hammer, { id = 6311, tainted = true, condition = 50, }),
        gn_gene(env, hammer, { id = 6312, condition = 20, }),
        gn_gene(env, hammer, { id = 6313, condition = 90, }),
    }
    w = env.new_world(env.new_store_info("merchant_gn4b", 50000), {}, sub)
    w.store_raw.UpdateOwnedItems()
    w.store_raw.RefreshStoreSellFromSubList()
    local sub_row = find_row(w.store_raw.storeSellFromSubList.Content, hammer)
    eq("GN4 sub lines", gn_line_texts(sub_row), "Tainted 1/0; Clean 2/0")
    eq("GN4 [+] Clean", plus_on(sub_row, 2).OnClicked(), true)
    eq("GN4 [+] Clean again", plus_on(sub_row, 2).OnClicked(), true)
    w.store_raw.SellItems(env.StoreTab.SellSub)
    local sub_wire = env.sent_campaign_states[1]
    eq("GN4 sub sale sends two entries", #sub_wire, 2)
    eq("GN4 sub entry 1 is the weakest clean", sub_wire[1].id, 6312)
    eq("GN4 sub entry 2 is the other clean", sub_wire[2].id, 6313)
    eq("GN4 both sent as not Removed", tostring(sub_wire[1].removed) .. tostring(sub_wire[2].removed), "falsefalse")
    eq("GN4 tainted sub gene kept", sub[1].Removed, false)
    env.send_campaign_state()
    eq("GN4 resend carries both as Removed", tostring(env.all_sends[#env.all_sends].merchant_gn4b[1].removed)
        .. tostring(env.all_sends[#env.all_sends].merchant_gn4b[2].removed), "truetrue")
    eq("GN4 two copies removed on the server", #env.server.removed_items, 2)
    eq("GN4 one payout per copy, a resend pays nothing more", env.server.wallet, 750 * 2)
end)

run_test("GN5 a gene that cannot be read never breaks the store", function()
    local env = new_env({ multiplayer = false, })
    env.load_mod()
    local hammer = gn_prefab(env, "geneticmaterialhammerhead", "Genetic Material (Hammerhead)")
    local knife = env.new_prefab("divingknife", 29, false)
    local bad = gn_gene(env, hammer, { id = 6402, condition = 10, })
    for comp in bad.Components do
        if comp._clr_type == GN_COMP .. "GeneticMaterial" then
            comp.Tainted = nil
            setmetatable(comp, { __index = function(_, k)
                if k == "Tainted" then error("no access to Tainted") end
            end, })
        end
    end
    local inv = {
        gn_gene(env, hammer, { id = 6401, tainted = true, condition = 50, }),
        bad,
        env.new_item(knife, { id = 6411, quality = 0, }),
        env.new_item(knife, { id = 6412, quality = 3, }),
    }
    local w = env.new_world(env.new_store_info("merchant_gn5", 50000), inv, {})
    w.store_raw.UpdateOwnedItems()
    w.store_raw.RefreshStoreSellList()
    local row = find_row(w.store_raw.storeSellList.Content, hammer)
    eq("GN5 the unread gene gets a ? line, last", gn_line_texts(row), "Tainted 1/0; ? 1/0")
    eq("GN5 owned split names it", gn_owned(row), "Owned: 2 (1 Tainted, 1 ?)")
    local knife_row = find_row(w.store_raw.storeSellList.Content, knife)
    eq("GN5 other rows unchanged", gn_line_texts(knife_row), "Normal quality 1/0; Masterwork quality 1/0")
    eq("GN5 [+] on the ? line", plus_on(row, 2).OnClicked(), true)
    w.store_raw.SellItems(env.StoreTab.Sell)
    eq("GN5 the chosen copy sold", env.removed_queue[1] and env.removed_queue[1].ID, 6402)
    local errors = 0
    for _, line in ipairs(env.logs) do
        if line:find("Store.variant", 1, true) then errors = errors + 1 end
    end
    eq("GN5 logged once", errors, 1)
end)

run_test("GN6 a gene type check that throws lists the item by quality: quality lines still work, one log line", function()
    local env = new_env({ multiplayer = false, })
    env.load_mod()
    local hammer = gn_prefab(env, "geneticmaterialhammerhead", "Genetic Material (Hammerhead)")
    local knife = env.new_prefab("divingknife", 29, false)
    local real = LuaUserData.IsTargetType
    LuaUserData.IsTargetType = function(obj, type_name)
        if type_name == GN_COMP .. "GeneticMaterial" then error("type check failed") end
        return real(obj, type_name)
    end
    local inv = {
        gn_gene(env, hammer, { id = 6501, tainted = true, condition = 50, }),
        gn_gene(env, hammer, { id = 6502, condition = 40, }),
        env.new_item(knife, { id = 6511, quality = 0, }),
        env.new_item(knife, { id = 6512, quality = 3, }),
    }
    local w = env.new_world(env.new_store_info("merchant_gn6", 50000), inv, {})
    w.store_raw.UpdateOwnedItems()
    w.store_raw.RefreshStoreSellList()
    LuaUserData.IsTargetType = real
    local knife_row = find_row(w.store_raw.storeSellList.Content, knife)
    eq("GN6 quality lines still work", gn_line_texts(knife_row), "Normal quality 1/0; Masterwork quality 1/0")
    local row = find_row(w.store_raw.storeSellList.Content, hammer)
    eq("GN6 the gene is listed by quality (all Normal: no lines), not as ?", gn_line_texts(row), "")
    check("GN6 no ? in the owned text", not gn_owned(row):find("?", 1, true), gn_owned(row))
    local errors = 0
    for _, line in ipairs(env.logs) do
        if line:find("Store.gene_slot", 1, true) then errors = errors + 1 end
    end
    eq("GN6 one log line for the failed check", errors, 1)
    eq("GN6 nothing else logged but the load line", #env.logs, 2)
end)

-- =================================================================================================
-- Part 3: Quartermaster Tablet (manifest grouping, item scan, window)
-- =================================================================================================

local MANIFEST_PATH = mod_dir .. "/Lua/manifest.lua"
local QM_COMP = "Barotrauma.Items.Components."

-- Pure grouping: manifest.lua reads Quartermaster.shared only in its scan half, so a bare table is enough.
local function load_manifest_pure()
    Quartermaster = { shared = dofile(mod_dir .. "/Lua/shared.lua"), }
    return dofile(MANIFEST_PATH)
end

run_test("QM1 manifest grouping: rows by name, holders crew then containers then loose, sums, search", function()
    local manifest = load_manifest_pure()
    local captain = { key = "c:1", kind = "crew", name = "Captain", }
    local security = { key = "c:2", kind = "crew", name = "Security officer", }
    local armory = { key = "i:50", kind = "container", name = "Armory cabinet", room = "Armory", }
    local loose = { key = "h:7", kind = "loose", name = "", room = "Cargo bay", }
    local function rec(pid, name, q, holder, has_q)
        return { pid = pid, name = name, quality = q, has_quality = has_q ~= false, holder = holder, }
    end
    local records = {
        rec("revolver", "Revolver", 0, armory), rec("revolver", "Revolver", 3, armory),
        rec("revolver", "Revolver", 1, security), rec("revolver", "Revolver", 3, captain),
        rec("revolver", "Revolver", 1, armory), rec("revolver", "Revolver", 3, security),
        rec("revolver", "Revolver", 0, armory),
        rec("revolverround", "Revolver Round", 0, armory, false), rec("revolverround", "Revolver Round", 0, loose, false),
        rec("divingknife", "Diving Knife", 2, loose),
        rec(nil, "no prefab", 0, loose),
    }
    local rows = manifest.build(records)
    eq("QM1 three item types (a record without prefab is skipped)", #rows, 3)
    eq("QM1 sorted by name 1", rows[1].name, "Diving Knife")
    eq("QM1 sorted by name 2", rows[2].name, "Revolver")
    eq("QM1 sorted by name 3", rows[3].name, "Revolver Round")
    local rev = rows[2]
    eq("QM1 revolver total", rev.total, 7)
    local names = { [0] = "Normal", [1] = "Good", [2] = "Excellent", [3] = "Masterwork", }
    eq("QM1 header split, highest first", manifest.format_split(rev.by_variant, names, manifest.HEADER_SEPARATOR),
        "3 Masterwork · 2 Good · 2 Normal")
    eq("QM1 holder order 1", rev.holders[1].name, "Captain")
    eq("QM1 holder order 2", rev.holders[2].name, "Security officer")
    eq("QM1 holder order 3", rev.holders[3].name, "Armory cabinet")
    eq("QM1 captain line", manifest.format_split(rev.holders[1].by_variant, names, manifest.HOLDER_SEPARATOR),
        "1 Masterwork")
    eq("QM1 security line", manifest.format_split(rev.holders[2].by_variant, names, manifest.HOLDER_SEPARATOR),
        "1 Masterwork, 1 Good")
    eq("QM1 armory line", manifest.format_split(rev.holders[3].by_variant, names, manifest.HOLDER_SEPARATOR),
        "1 Masterwork, 1 Good, 2 Normal")
    for _, row in ipairs(rows) do
        local line_sum, q_sum = 0, 0
        for _, line in ipairs(row.holders) do line_sum = line_sum + line.total end
        for _, n in pairs(row.by_variant) do q_sum = q_sum + n end
        eq("QM1 " .. row.pid .. " total = sum of holder lines", line_sum, row.total)
        eq("QM1 " .. row.pid .. " quality split sums to total", q_sum, row.total)
    end
    eq("QM1 no-quality row shows no split", rows[3].has_split, false)
    eq("QM1 quality row shows its split", rows[2].has_split, true)
    eq("QM1 quality above 3 uses quality 3's name", manifest.format_split({ [4] = 1, }, names), "1 Masterwork")
    eq("QM1 missing name falls back to Q<n>", manifest.format_split({ [2] = 1, }, {}), "1 Q2")

    local texts = { loose = "Loose in [room]", outside = "Outside", unnamed_room = "Unnamed room", }
    eq("QM1 crew label", manifest.holder_label(captain, texts), "Captain")
    eq("QM1 container label", manifest.holder_label(armory, texts), "Armory cabinet (Armory)")
    eq("QM1 loose label", manifest.holder_label(loose, texts), "Loose in Cargo bay")
    eq("QM1 loose outside", manifest.holder_label({ kind = "loose", room = nil, }, texts), "Loose in Outside")
    eq("QM1 container in an unnamed room", manifest.holder_label({ kind = "container", name = "Crate", room = "", }, texts),
        "Crate (Unnamed room)")
    eq("QM1 room with % is literal", manifest.holder_label({ kind = "loose", room = "50% wet", }, texts), "Loose in 50% wet")

    eq("QM1 search is case-insensitive", #manifest.filter(rows, "  REVOLVER "), 2)
    eq("QM1 search is a plain substring", #manifest.filter(rows, "r.v"), 0)
    eq("QM1 empty search keeps all", #manifest.filter(rows, ""), 3)
    -- The finishing job compares its rows with the shown ones (job.changed), so an unchanged count redraws nothing.
    local function changed(old, recs)
        local job = manifest.new_finish(recs, nil, old)
        while not job.done do manifest.finish_step(job, math.huge) end
        return job.changed
    end
    eq("QM1 a count change shows as changed", changed(rows, { records[1], }), true)
    eq("QM1 the same records show no change", changed(rows, records), false)
    local moved = {}
    for i, r in ipairs(records) do moved[i] = r end
    moved[1] = rec("revolver", "Revolver", 0, loose)
    eq("QM1 a move between holders shows as changed", changed(rows, moved), true)
end)

local function localized_value_of(loc)
    return type(loc) == "table" and loc.Value or tostring(loc)
end

local function with_quality(q, opts_q)
    local o = {}
    for k, v in pairs(opts_q or {}) do o[k] = v end
    o.quality = q
    return o
end

-- A ship with the owner's mockup data: 7 revolvers (3 Masterwork, 2 Good, 2 Normal) held by the captain, the
-- security officer and the armory cabinet, plus nested ammo, a toolbox, wires and the exclusions of AC5.
local QM_CAT = { Machine = 0x4, Medical = 0x8, Weapon = 0x10, Diving = 0x20, Equipment = 0x40, Fuel = 0x80,
    Electrical = 0x100, Material = 0x400, Alien = 0x800, Wrecked = 0x1000, Misc = 0x8000, }

local function qm_world(env)
    local function prefab(id, name, category)
        local p = env.new_prefab(id, 100)
        p.Name = RawLString(name)
        p.InventoryIcon = { _clr_type = "Barotrauma.Sprite", id = id, }
        if category ~= nil then p.Category = category end
        return p
    end
    -- Categories as the vanilla XML gives them (weapons.xml, tools.xml, signalitems.xml, alienitems.xml).
    local P = {
        revolver = prefab("revolver", "Revolver", QM_CAT.Weapon),
        round = prefab("revolverround", "Revolver Round", QM_CAT.Weapon),
        knife = prefab("divingknife", "Diving Knife", QM_CAT.Weapon),
        wire = prefab("wire", "Wire", QM_CAT.Electrical),
        welder = prefab("weldingtool", "Welding Tool", QM_CAT.Equipment),
        toolbox = prefab("toolbox", "Toolbox", QM_CAT.Equipment),
        cabinet = prefab("securecabinet", "Armory cabinet"),
        tablet = prefab("quartermastertablet", "Quartermaster Tablet", QM_CAT.Equipment),
        andcomp = prefab("andcomponent", "AND Component", QM_CAT.Electrical),
        magazine = prefab("smgmagazine", "SMG Magazine", QM_CAT.Weapon),
        smground = prefab("smground", "SMG Round", QM_CAT.Weapon),
        circuitbox = prefab("circuitbox", "Circuit Box", QM_CAT.Electrical),
        vat = prefab("alienstoragevat", "Storage Vat", QM_CAT.Alien),
    }
    -- Components as the vanilla XML gives them (weapons.xml, tools.xml, signalitems.xml).
    local function pickable() return { _clr_type = QM_COMP .. "Pickable", } end
    local function holdable(attached)
        return { _clr_type = QM_COMP .. "Holdable", _clr_bases = { [QM_COMP .. "Pickable"] = true, },
            Attachable = attached ~= nil, Attached = attached == true, }
    end
    local function melee()
        return { _clr_type = QM_COMP .. "MeleeWeapon",
            _clr_bases = { [QM_COMP .. "Holdable"] = true, [QM_COMP .. "Pickable"] = true, }, }
    end
    local function quality() return { _clr_type = QM_COMP .. "Quality", } end
    local function container() return { _clr_type = QM_COMP .. "ItemContainer", } end
    local function wire(connected)
        return { _clr_type = QM_COMP .. "Wire", Connections = connected and { { _clr_type = "Connection", }, } or {}, }
    end
    local hulls = {
        armory = { _clr_type = "Barotrauma.Hull", ID = 7001, DisplayName = RawLString("Armory"), },
        cargo = { _clr_type = "Barotrauma.Hull", ID = 7002, DisplayName = RawLString("Cargo bay"), },
        engine = { _clr_type = "Barotrauma.Hull", ID = 7003, DisplayName = RawLString("Engine room"), },
    }
    local W = { P = P, hulls = hulls, sub_items = {}, crew = {}, sub_scans = 0, prefab = prefab, }
    local function item(p, comps, opts_i)
        opts_i = opts_i or {}
        local it = env.new_item(p, { quality = opts_i.quality or 0, components = comps, container = opts_i.container,
            interactable = opts_i.interactable, removed = opts_i.removed, })
        it.CurrentHull = opts_i.hull
        it.IsHidden = opts_i.hidden == true
        it.Name = localized_value_of(p.Name)
        -- Item.GetRootInventoryOwner: the item itself when not in an inventory, else the character or the
        -- outermost container (Item.cs:5223).
        it._owner = opts_i.owner or it
        W.sub_items[#W.sub_items + 1] = it
        return it
    end
    W.item = item
    local function revolver(q, opts_r)
        return item(P.revolver, { holdable(), container(), quality(), }, with_quality(q, opts_r))
    end
    W.revolver = revolver

    local function character(id, name, team)
        local ch = { _clr_type = "Barotrauma.Character", ID = id, DisplayName = name, Name = name, _items = {}, _held = {},
            IsDead = false, TeamID = team, }
        ch.Inventory = { FindAllItems = function(_pred, _recursive) return make_iter(ch._items) end, }
        return setmetatable(ch, {
            __index = function(t, key)
                if key == "HeldItems" then return make_iter(t._held) end
                return nil
            end,
        })
    end
    local captain = character(1, "Captain", "Team1")
    local security = character(2, "Security officer", "Team1")
    local outsider = character(3, "Bandit", "FriendlyNPC")
    W.captain, W.security, W.outsider = captain, security, outsider
    W.crew = { captain, security, }
    local function give(ch, it) ch._items[#ch._items + 1] = it; it._owner = ch end
    W.give = give

    -- The armory cabinet: a fixture (no Pickable), so it is a holder but never a row.
    local cabinet = item(P.cabinet, { container(), }, { hull = hulls.armory, })
    W.cabinet = cabinet
    local function in_cabinet(it) it.Container = cabinet; it._owner = cabinet; it.CurrentHull = hulls.armory; return it end
    W.in_cabinet = in_cabinet

    -- Crew revolvers: captain 1 Masterwork (loaded), security 1 Masterwork + 1 Good.
    local cap_rev = revolver(3)
    give(captain, cap_rev)
    local cap_round = item(P.round, { pickable(), }, { container = cap_rev, })
    give(captain, cap_round)
    give(security, revolver(3))
    give(security, revolver(1))
    -- Armory cabinet: 1 Masterwork, 1 Good, 2 Normal; the Masterwork one is loaded (ammo in a gun in a locker).
    local arm_rev = in_cabinet(revolver(3))
    in_cabinet(revolver(1))
    in_cabinet(revolver(0))
    in_cabinet(revolver(0))
    local nested_round = item(P.round, { pickable(), }, { container = arm_rev, })
    nested_round._owner = cabinet
    nested_round.CurrentHull = hulls.armory
    -- A loose toolbox in the engine room holding a Good welding tool.
    local toolbox = item(P.toolbox, { holdable(), container(), }, { hull = hulls.engine, })
    local welder = item(P.welder, { holdable(), container(), quality(), }, { quality = 1, container = toolbox, })
    welder._owner = toolbox
    -- A loose Excellent diving knife in the cargo bay, and a coil of wire with no connection in the cabinet.
    item(P.knife, { melee(), quality(), }, { quality = 2, hull = hulls.cargo, })
    in_cabinet(item(P.wire, { holdable(), wire(false), }))
    -- A spare AND component in the cabinet (signal components are attachable Holdables, signalitems.xml).
    in_cabinet(item(P.andcomp, { holdable(false), }))
    -- Containers whose inventory the crew never sees (drawinventory="false"): an SMG magazine on the security
    -- officer holds its round (weapons.xml:391); a loose circuit box holds its parts (signalitems.xml:64,68).
    local function inside(holder, it)
        it.Container, it._owner, it.CurrentHull = holder, holder._owner, holder.CurrentHull
        -- Inventory.FindAllItems(recursive: true) also returns what a carried item holds.
        local carrier = rawget(holder._owner, "_items")
        if carrier ~= nil then carrier[#carrier + 1] = it end
        return it
    end
    W.inside = inside
    local magazine = item(P.magazine, { holdable(), container(), })
    magazine._inventory = env.item_inventory(false, true)
    give(security, magazine)
    inside(magazine, item(P.smground, { pickable(), }))
    local circuit = item(P.circuitbox, { holdable(false), container(), container(), }, { hull = hulls.engine, })
    circuit._inventory = env.item_inventory(false, true)
    inside(circuit, item(P.andcomp, { holdable(false), }))
    inside(circuit, item(P.wire, { holdable(), wire(false), }))
    -- The tablet in the captain's hand.
    local frame = env.new_frame()
    local tablet = item(P.tablet, { holdable(),
        { _clr_type = QM_COMP .. "ItemComponent", DrawHudWhenEquipped = true, GuiFrame = frame, }, })
    give(captain, tablet)
    W.tablet, W.frame = tablet, frame

    -- Exclusions (AC5): attached, wired, non-interactable, in a container the crew cannot use, hidden, removed,
    -- carried by a non-crew character, and a fixture without Pickable.
    item(P.andcomp, { holdable(true), }, { hull = hulls.engine, })
    item(P.wire, { holdable(), wire(true), }, { hull = hulls.engine, })
    item(P.knife, { melee(), quality(), }, { quality = 3, interactable = false, hull = hulls.cargo, })
    local locked = item(P.toolbox, { holdable(), container(), }, { interactable = false, hull = hulls.cargo, })
    local in_locked = item(P.knife, { melee(), quality(), }, { quality = 3, container = locked, })
    in_locked._owner = locked
    item(P.knife, { melee(), quality(), }, { quality = 3, hidden = true, hull = hulls.cargo, })
    item(P.knife, { melee(), quality(), }, { quality = 3, removed = true, hull = hulls.cargo, })
    local stolen = item(P.knife, { melee(), quality(), }, { quality = 3, })
    stolen._owner = outsider
    item(P.cabinet, { container(), }, { hull = hulls.cargo, })
    -- A hidden toolbox whose own inventory is open: the knife in it is hidden with it (MapEntity.IsHidden).
    local hidden_box = item(P.toolbox, { holdable(), container(), }, { hidden = true, hull = hulls.cargo, })
    hidden_box._owner = hidden_box
    inside(hidden_box, item(P.knife, { melee(), quality(), }, { quality = 3, }))
    -- An alien storage vat opens only once broken (accessonlywhenbroken, alienitems.xml): its rounds are out.
    local vat = item(P.vat, { container(), }, { hull = hulls.cargo, })
    vat._inventory = env.item_inventory(true, false)
    inside(vat, item(P.round, { pickable(), }))

    -- Character.CharacterList: every character in the round, crew or not.
    Character = { Controlled = captain, CharacterList = { captain, security, outsider, }, }
    Game.GameSession = {
        CrewManager = { _clr_type = "Barotrauma.CrewManager", GetCharacters = function()
            if env.fail_crew_list then error("simulated crew list failure") end
            return make_iter(W.crew)
        end, },
    }
    -- Submarine.GetItems(alsoFromConnectedSubs): the main sub's items, plus those of the same-team subs docked to
    -- it (W.docked_items) only when asked. env.fail_sub_iter_after: the list throws after that many items.
    W.docked_items = {}
    Submarine = {
        MainSub = {
            TeamID = "Team1",
            GetItems = function(connected)
                W.sub_scans = W.sub_scans + 1
                if env.fail_sub_scan then error("simulated sub scan failure") end
                local list = {}
                for _, it in ipairs(W.sub_items) do list[#list + 1] = it end
                if connected == true then
                    for _, it in ipairs(W.docked_items) do list[#list + 1] = it end
                end
                local iter = make_iter(list)
                local limit = env.fail_sub_iter_after
                if limit == nil then return iter end
                local n = 0
                return function()
                    n = n + 1
                    if n > limit then error("simulated failure in the middle of the list") end
                    return iter()
                end
            end,
        },
    }
    function W.hold(ch, it) ch._held = { it, } end
    function W.put_away(ch) ch._held = {} end
    W.hold(captain, tablet)
    return W
end

-- One game frame: GameScreen.AddToGUIUpdateList builds the frame's GUI update list (the hotkey window's patch
-- runs after it), then the think hook runs (GameMain.Update: the GUI update list, GUI.Update, then
-- CoroutineManager.Update, which LuaCs's think follows).
local function qm_frame(env)
    env.gui_update_list = {}
    env.call_patched("Barotrauma.GameScreen", "AddToGUIUpdateList", { _clr_type = "Barotrauma.GameScreen", }, {},
        function() return nil end)
    env.hooks.think["Quartermaster.tablet"]()
end

-- Frames until the pass in progress (its scan, then its finishing work) has ended: a pass reads at most
-- ITEMS_PER_FRAME items per frame.
-- Returns the number of frames.
local function qm_think(env)
    qm_frame(env)
    local frames = 1
    while Quartermaster.tablet.is_scanning() do
        frames = frames + 1
        assert(frames < 1000, "the scan pass never ended")
        qm_frame(env)
    end
    return frames
end

-- The console lines a window open prints once its first list is on screen (items read, rows, time taken, frames,
-- worst frame).
local QM_MANIFEST_LINE = "^%[Quartermaster%] manifest: (%d+) items read, (%d+) rows, scan ([%d%.]+) ms over (%d+) frames, "
    .. "worst frame ([%d%.]+) ms$"
local function qm_manifest_lines(env)
    local out = {}
    for _, line in ipairs(env.logs) do
        if line:find(QM_MANIFEST_LINE) then out[#out + 1] = line end
    end
    return out
end

-- Finds a GUI child by UserData anywhere under comp.
local function qm_find(comp, user_data)
    return comp.FindChild(user_data, true)
end

local function qm_find_type(comp, clr_type)
    for _, c in ipairs(comp._children) do
        if c._clr_type == clr_type then return c end
        local found = qm_find_type(c, clr_type)
        if found ~= nil then return found end
    end
    return nil
end

local function qm_roots(frame)
    local n = 0
    for _, c in ipairs(frame._children) do
        if c.UserData == "qm_root" then n = n + 1 end
    end
    return n
end

-- A text block's text as shown; with whole, the whole text even when it is cut to its column (then in the
-- block's tooltip).
local function qm_block_text(block, whole)
    if whole and block.CanBeFocused and block.ToolTip ~= nil and block.ToolTip.SanitizedValue ~= "" then
        return block.ToolTip.SanitizedValue
    end
    return block.Text.SanitizedValue
end

local function qm_row_text(view, pid, field, whole)
    local row = qm_find(view.list.Content, "qm_row:" .. pid)
    if row == nil then return nil end
    local block = row.FindChild(field, true)
    return block and block.Text and qm_block_text(block, whole) or nil
end

local function qm_holder_texts(view, pid, whole)
    local out = {}
    for _, c in ipairs(view.list.Content._children) do
        if type(c.UserData) == "string" and c.UserData:find("qm_holder:" .. pid .. ":", 1, true) == 1 then
            out[#out + 1] = qm_block_text(c.FindChild("qm_holder_name", false), whole) .. " = "
                .. qm_block_text(c.FindChild("qm_holder_detail", false), whole)
        end
    end
    return out
end

local function qm_row_pids(view)
    local out = {}
    for _, c in ipairs(view.list.Content._children) do
        if type(c.UserData) == "string" and c.UserData:find("qm_row:", 1, true) == 1 then
            out[#out + 1] = c.UserData:sub(8)
        end
    end
    return table.concat(out, ",")
end

run_test("QM2 scan: holders, nesting and exclusions on the mockup ship; window shows the totals and splits", function()
    local env = new_env({ multiplayer = false, })
    env.load_mod()
    eq("QM2 tablet active", Quartermaster.tablet.is_active(), true)
    eq("QM2 tablet adds no patch", env.count_patches(), 10)
    eq("QM2 nothing logged but the load line (hotkey settings found)", #env.logs, 1)
    local W = qm_world(env)
    qm_think(env)
    local view = Quartermaster.tablet.get_views()[W.tablet.ID]
    check("QM2 view built for the held tablet", view ~= nil)
    eq("QM2 one root in the frame", qm_roots(W.frame), 1)
    check("QM2 drag handle kept", W.frame.drag_handle.Parent == W.frame)
    eq("QM2 rows sorted by name", qm_row_pids(view),
        "andcomponent,circuitbox,divingknife,quartermastertablet,revolver,revolverround,smgmagazine,toolbox,"
        .. "weldingtool,wire")
    eq("QM2 SMG magazine listed, its round not (hidden inventory)", qm_row_text(view, "smgmagazine", "qm_total"), "1")
    eq("QM2 circuit box listed", qm_row_text(view, "circuitbox", "qm_total"), "1")
    eq("QM2 knife in a hidden toolbox not listed", qm_row_text(view, "divingknife", "qm_split"), "1 Excellent")
    eq("QM2 AND component: only the spare, not the one attached to a wall",
        qm_row_text(view, "andcomponent", "qm_total"), "1")
    eq("QM2 revolver total", qm_row_text(view, "revolver", "qm_total"), "7")
    eq("QM2 revolver split", qm_row_text(view, "revolver", "qm_split", true), "3 Masterwork · 2 Good · 2 Normal")
    eq("QM2 knife: only the loose Excellent copy", qm_row_text(view, "divingknife", "qm_total"), "1")
    eq("QM2 knife split", qm_row_text(view, "divingknife", "qm_split"), "1 Excellent")
    eq("QM2 rounds: no quality split", qm_row_text(view, "revolverround", "qm_split"), "")
    eq("QM2 rounds: nested copies counted", qm_row_text(view, "revolverround", "qm_total"), "2")
    eq("QM2 wire: only the free coil", qm_row_text(view, "wire", "qm_total"), "1")
    eq("QM2 toolbox: only the usable one", qm_row_text(view, "toolbox", "qm_total"), "1")
    local icon = qm_find_type(qm_find(view.list.Content, "qm_row:revolver"), "Barotrauma.GUIImage")
    check("QM2 icon from the prefab", icon ~= nil and icon.Sprite == W.P.revolver.InventoryIcon)

    -- Expanding shows one line per holder, crew first.
    qm_find(view.list.Content, "qm_row:revolver").OnClicked()
    local lines = qm_holder_texts(view, "revolver")
    eq("QM2 three revolver holders", #lines, 3)
    eq("QM2 captain line", lines[1], "Captain = 1 Masterwork")
    eq("QM2 security line", lines[2], "Security officer = 1 Masterwork, 1 Good")
    eq("QM2 armory line", lines[3], "Armory cabinet (Armory) = 1 Masterwork, 1 Good, 2 Normal")
    qm_find(view.list.Content, "qm_row:revolverround").OnClicked()
    lines = qm_holder_texts(view, "revolverround")
    eq("QM2 ammo in the captain's gun is the captain's", lines[1], "Captain = 1")
    eq("QM2 ammo in a gun in the cabinet is the cabinet's", lines[2], "Armory cabinet (Armory) = 1")
    qm_find(view.list.Content, "qm_row:weldingtool").OnClicked()
    eq("QM2 welder in a loose toolbox", qm_holder_texts(view, "weldingtool")[1], "Toolbox (Engine room) = 1 Good")
    qm_find(view.list.Content, "qm_row:divingknife").OnClicked()
    eq("QM2 loose knife", qm_holder_texts(view, "divingknife")[1], "Loose in Cargo bay = 1 Excellent")
    qm_find(view.list.Content, "qm_row:revolver").OnClicked()
    eq("QM2 collapse hides the lines", #qm_holder_texts(view, "revolver"), 0)
    eq("QM2 no error logged: the load line and the window's manifest line only", #env.logs, 2)
    eq("QM2 one manifest line for the one window open", #qm_manifest_lines(env), 1)
end)

run_test("QM3 window: open while held, close button, closed until put away, back on the next hold", function()
    local env = new_env({ multiplayer = true, })
    env.load_mod()
    local W = qm_world(env)
    W.put_away(W.captain)
    qm_think(env)
    eq("QM3 nothing built while not held", next(Quartermaster.tablet.get_views()), nil)
    eq("QM3 no scan while not held", W.sub_scans, 0)
    W.hold(W.captain, W.tablet)
    qm_think(env)
    local view = Quartermaster.tablet.get_views()[W.tablet.ID]
    check("QM3 built on hold", view ~= nil)
    eq("QM3 frame visible", W.frame.Visible, true)
    eq("QM3 one scan", W.sub_scans, 1)
    local close = qm_find(view.root, "qm_close")
    eq("QM3 close button style", close.Style, "GUICancelButton")
    check("QM3 search box present", qm_find(view.root, "qm_search") ~= nil)
    eq("QM3 close returns true", close.OnClicked(), true)
    eq("QM3 frame hidden by close", W.frame.Visible, false)
    eq("QM3 close deselects the search box", view.search.deselects, 1)
    env.advance(env.now + 5)
    qm_think(env)
    eq("QM3 stays closed while held", W.frame.Visible, false)
    eq("QM3 no scan while closed", W.sub_scans, 1)
    W.put_away(W.captain)
    qm_think(env)
    eq("QM3 visible again once put away", W.frame.Visible, true)
    W.hold(W.captain, W.tablet)
    qm_think(env)
    eq("QM3 same view reused", Quartermaster.tablet.get_views()[W.tablet.ID], view)
    eq("QM3 still one root", qm_roots(W.frame), 1)
    eq("QM3 rescanned after the interval", W.sub_scans, 2)
    -- A tablet in another character's hand does not open this client's window.
    Character.Controlled = W.security
    env.advance(env.now + 5)
    qm_think(env)
    eq("QM3 no rescan for someone else's tablet", W.sub_scans, 2)
end)

run_test("QM4 refresh: counts follow the ship, expanded rows, search and scroll kept; no rescan or redraw in between", function()
    local env = new_env({ multiplayer = false, })
    env.load_mod()
    local W = qm_world(env)
    qm_think(env)
    local view = Quartermaster.tablet.get_views()[W.tablet.ID]
    qm_find(view.list.Content, "qm_row:revolver").OnClicked()
    view.search.Text = "REV"
    qm_think(env)
    eq("QM4 search filters by name", qm_row_pids(view), "revolver,revolverround")
    view.list.BarScroll = 0.6
    local clears = view.list.Content.clear_calls
    qm_think(env)
    qm_think(env)
    eq("QM4 no rescan inside the interval", W.sub_scans, 1)
    eq("QM4 no redraw when nothing changed", view.list.Content.clear_calls, clears)
    env.advance(env.now + Quartermaster.tablet.REFRESH_INTERVAL)
    qm_think(env)
    eq("QM4 rescan after the interval", W.sub_scans, 2)
    eq("QM4 unchanged scan redraws nothing", view.list.Content.clear_calls, clears)

    -- The captain picks up a Normal revolver from the cabinet; a new Good one is crafted in the cargo bay.
    local moved = nil
    for _, it in ipairs(W.sub_items) do
        if it.Prefab == W.P.revolver and it.Quality == 0 and it.Container == W.cabinet then moved = it break end
    end
    moved.Container = nil
    W.give(W.captain, moved)
    W.revolver(1, { hull = W.hulls.cargo, })
    env.advance(env.now + Quartermaster.tablet.REFRESH_INTERVAL)
    qm_think(env)
    eq("QM4 total follows the ship", qm_row_text(view, "revolver", "qm_total"), "8")
    eq("QM4 split follows the ship", qm_row_text(view, "revolver", "qm_split", true), "3 Masterwork · 3 Good · 2 Normal")
    local lines = qm_holder_texts(view, "revolver")
    eq("QM4 still expanded", #lines, 4)
    eq("QM4 captain line updated", lines[1], "Captain = 1 Masterwork, 1 Normal")
    eq("QM4 cabinet line updated", lines[3], "Armory cabinet (Armory) = 1 Masterwork, 1 Good, 1 Normal")
    eq("QM4 new loose copy", lines[4], "Loose in Cargo bay = 1 Good")
    eq("QM4 search text kept", view.search.Text, "REV")
    eq("QM4 still filtered", qm_row_pids(view), "revolver,revolverround")
    eq("QM4 scroll position kept", view.list.BarScroll, 0.6)

    -- A failed scan keeps the last complete manifest and logs once.
    env.fail_sub_scan = true
    env.advance(env.now + Quartermaster.tablet.REFRESH_INTERVAL)
    qm_think(env)
    env.advance(env.now + Quartermaster.tablet.REFRESH_INTERVAL)
    qm_think(env)
    eq("QM4 failed scan keeps the rows", qm_row_text(view, "revolver", "qm_total"), "8")
    local errors = 0
    for _, line in ipairs(env.logs) do
        if line:find("tablet error", 1, true) then errors = errors + 1 end
    end
    eq("QM4 scan failure logged once", errors, 1)
    view.search.Text = "no such item"
    qm_think(env)
    check("QM4 empty result says so", qm_find(view.list.Content, "qm_empty") ~= nil)
end)

run_test("QM5 cl_reloadlua: one hook, one window, the old load's content replaced, no patch added", function()
    local env = new_env({ multiplayer = false, })
    env.load_mod()
    local W = qm_world(env)
    qm_think(env)
    local old_view = Quartermaster.tablet.get_views()[W.tablet.ID]
    qm_find(old_view.root, "qm_close").OnClicked()
    eq("QM5 closed before reload", W.frame.Visible, false)
    env.load_mod()
    -- The tablet's think hooks (Organize has its own, "Quartermaster.organize", one per load as well).
    local hooks = 0
    for name in pairs(env.hooks.think) do
        if name ~= "Quartermaster.organize" then hooks = hooks + 1 end
    end
    eq("QM5 one think hook after reload", hooks, 1)
    eq("QM5 one think hook after reload (Organize's)", env.hooks.think["Quartermaster.organize"] ~= nil, true)
    eq("QM5 still 10 patches", env.count_patches(), 10)
    qm_think(env)
    local view = Quartermaster.tablet.get_views()[W.tablet.ID]
    check("QM5 new view", view ~= nil and view ~= old_view)
    eq("QM5 one root in the frame", qm_roots(W.frame), 1)
    check("QM5 the old root is gone", old_view.root.Parent == nil)
    check("QM5 drag handle kept", W.frame.drag_handle.Parent == W.frame)
    eq("QM5 the window shows again", W.frame.Visible, true)
    eq("QM5 rows rebuilt", qm_row_text(view, "revolver", "qm_total"), "7")
end)

run_test("QM6 each feature loads without the other", function()
    local env = new_env({ missing_member = "Barotrauma.SoldItem.SetItemId", })
    env.load_mod()
    eq("QM6 store off", Quartermaster.store.is_active(), false)
    eq("QM6 tablet on without the store", Quartermaster.tablet.is_active(), true)
    check("QM6 think hook registered", env.hooks.think ~= nil and env.hooks.think["Quartermaster.tablet"] ~= nil)
    local W = qm_world(env)
    qm_think(env)
    eq("QM6 tablet works without the store",
        qm_row_text(Quartermaster.tablet.get_views()[W.tablet.ID], "revolver", "qm_total"), "7")

    local env2 = new_env({ fail_hook = "think", })
    env2.load_mod()
    eq("QM6 store on without the tablet", Quartermaster.store.is_active(), true)
    eq("QM6 store patches all there", env2.count_patches(), 10)
    check("QM6 roundEnd hook registered", env2.hooks.roundEnd ~= nil)
    check("QM6 tablet failure logged", env2.logs[1] ~= nil and env2.logs[1]:find("tablet disabled", 1, true) ~= nil)
    eq("QM6 tablet inactive", Quartermaster.tablet.is_active(), false)
end)

run_test("QM7 a first scan that fails is retried once per interval, not every frame", function()
    local env = new_env({ multiplayer = false, })
    env.load_mod()
    local W = qm_world(env)
    env.fail_sub_scan = true
    qm_think(env)
    qm_think(env)
    qm_think(env)
    eq("QM7 one scan in the same interval", W.sub_scans, 1)
    local view = Quartermaster.tablet.get_views()[W.tablet.ID]
    local failed_block = qm_find(view.list.Content, "qm_failed")
    check("QM7 window says the count failed", failed_block ~= nil)
    eq("QM7 the failed text", failed_block and failed_block.Text.SanitizedValue,
        "Could not count the items. See the console (F3).")
    check("QM7 never Nothing found", qm_find(view.list.Content, "qm_empty") == nil)
    check("QM7 not Counting... either", qm_find(view.list.Content, "qm_scanning") == nil)
    env.fail_sub_scan = false
    env.advance(env.now + Quartermaster.tablet.REFRESH_INTERVAL)
    qm_frame(env)
    check("QM7 the retry is running", Quartermaster.tablet.is_scanning())
    check("QM7 the failed text stays while it runs", qm_find(view.list.Content, "qm_failed") ~= nil)
    qm_think(env)
    eq("QM7 retried after the interval", W.sub_scans, 2)
    eq("QM7 rows once the scan works", qm_row_text(view, "revolver", "qm_total"), "7")
end)

-- Genetic material (genetic.xml): Holdable (slots Any) + ItemContainer (capacity 1, the combined gene) +
-- GeneticMaterial, whose Tainted is the bool the split uses. No Quality component.
local function qm_genes(env, W)
    local function prefab(id, name)
        local p = env.new_prefab(id, 100)
        p.Name = RawLString(name)
        return p
    end
    local G = {
        mud = prefab("geneticmaterialmudraptor", "Genetic Material (Mudraptor)"),
        crawler = prefab("geneticmaterialcrawler", "Genetic Material (Crawler)"),
        husk = prefab("geneticmaterialhusk", "Genetic Material (Husk)"),
    }
    local function gene(p, tainted, opts_g)
        opts_g = opts_g or {}
        local it = W.item(p, {
            { _clr_type = QM_COMP .. "Holdable", _clr_bases = { [QM_COMP .. "Pickable"] = true, }, },
            { _clr_type = QM_COMP .. "ItemContainer", },
            { _clr_type = QM_COMP .. "GeneticMaterial", Tainted = tainted == true, },
        }, opts_g)
        it._contained = {}
        -- The nest is allowaccess="false" (genetic.xml:166), so ItemContainer.IsAccessible is false.
        it._inventory = env.item_inventory(true, false)
        if opts_g.condition ~= nil then it.Condition, it.ConditionPercentage = opts_g.condition, opts_g.condition end
        return it
    end
    -- host + nested: the nested gene sits in the host's own inventory, so its Container is the host.
    local function combine(host, nested)
        nested.Container = host
        nested._owner = host._owner
        nested.CurrentHull = host.CurrentHull
        host._contained[#host._contained + 1] = nested
        return host
    end
    W.G, W.gene, W.combine = G, gene, combine
    -- The security officer: a clean and a tainted mudraptor gene (the tainted one used up: condition 0).
    W.give(W.security, gene(G.mud, false))
    W.give(W.security, gene(G.mud, true, { condition = 0, }))
    -- The armory cabinet: a clean mudraptor gene, and three crawler genes combined with others: clean with a
    -- clean mudraptor, clean with a tainted mudraptor (so tainted), clean with a clean husk.
    W.in_cabinet(gene(G.mud, false))
    combine(W.in_cabinet(gene(G.crawler, false)), gene(G.mud, false))
    combine(W.in_cabinet(gene(G.crawler, false)), gene(G.mud, true))
    combine(W.in_cabinet(gene(G.crawler, false)), gene(G.husk, false))
end

run_test("QM8 genetic material: split clean and tainted, a combined gene listed with its host only", function()
    local env = new_env({ multiplayer = false, })
    env.localized_table["entityname.taintedgeneticmaterial"] = "Tainted [geneticmaterialname]"
    env.load_mod()
    local W = qm_world(env)
    qm_genes(env, W)
    qm_think(env)
    local view = Quartermaster.tablet.get_views()[W.tablet.ID]
    eq("QM8 rows: gene hosts listed, a gene only ever combined is not", qm_row_pids(view),
        "andcomponent,circuitbox,divingknife,geneticmaterialcrawler,geneticmaterialmudraptor,quartermastertablet,"
        .. "revolver,revolverround,smgmagazine,toolbox,weldingtool,wire")
    eq("QM8 mudraptor total: combined copies are part of their host", qm_row_text(view, "geneticmaterialmudraptor",
        "qm_total"), "3")
    eq("QM8 mudraptor split, any condition", qm_row_text(view, "geneticmaterialmudraptor", "qm_split"),
        "2 Clean · 1 Tainted")
    eq("QM8 crawler total", qm_row_text(view, "geneticmaterialcrawler", "qm_total"), "3")
    eq("QM8 crawler split tells combinations apart; a tainted combined gene taints its host (whole, as its tooltip)",
        qm_row_text(view, "geneticmaterialcrawler", "qm_split", true),
        "1 Clean + Genetic Material (Husk) · 1 Clean + Genetic Material (Mudraptor) · "
        .. "1 Tainted + Genetic Material (Mudraptor)")
    qm_find(view.list.Content, "qm_row:geneticmaterialmudraptor").OnClicked()
    local lines = qm_holder_texts(view, "geneticmaterialmudraptor")
    eq("QM8 mudraptor holders", #lines, 2)
    eq("QM8 security line", lines[1], "Security officer = 1 Clean, 1 Tainted")
    eq("QM8 cabinet line", lines[2], "Armory cabinet (Armory) = 1 Clean")
    qm_find(view.list.Content, "qm_row:geneticmaterialcrawler").OnClicked()
    lines = qm_holder_texts(view, "geneticmaterialcrawler", true)
    eq("QM8 crawler line (whole)", lines[1], "Armory cabinet (Armory) = 1 Clean + Genetic Material (Husk), "
        .. "1 Clean + Genetic Material (Mudraptor), 1 Tainted + Genetic Material (Mudraptor)")
    eq("QM8 other rows unchanged", qm_row_text(view, "revolver", "qm_split", true), "3 Masterwork · 2 Good · 2 Normal")

    -- Tainting a gene moves it between the variants on the next scan; the window follows.
    for _, it in ipairs(W.sub_items) do
        if it.Prefab == W.G.mud and it.Container == W.cabinet then
            for comp in it.Components do
                if comp._clr_type == QM_COMP .. "GeneticMaterial" then comp.Tainted = true end
            end
        end
    end
    env.advance(env.now + Quartermaster.tablet.REFRESH_INTERVAL)
    qm_think(env)
    eq("QM8 taint follows the ship", qm_row_text(view, "geneticmaterialmudraptor", "qm_split"), "1 Clean · 2 Tainted")

    -- A modded gene whose nest is open: the combined gene is still part of its host, not a copy of its own.
    for _, it in ipairs(W.sub_items) do
        if it.Prefab == W.G.crawler then it._inventory = nil end
    end
    env.advance(env.now + Quartermaster.tablet.REFRESH_INTERVAL)
    qm_think(env)
    eq("QM8 combined gene left out even with an open nest", qm_row_text(view, "geneticmaterialmudraptor", "qm_total"),
        "3")
    check("QM8 no husk row with an open nest", qm_find(view.list.Content, "qm_row:geneticmaterialhusk") == nil)
    eq("QM8 no error logged: the load line and the window's manifest line only", #env.logs, 2)
    eq("QM8 one manifest line", #qm_manifest_lines(env), 1)
end)

run_test("QM11 a gene that cannot be read does not blank the list", function()
    local env = new_env({ multiplayer = false, })
    env.load_mod()
    local W = qm_world(env)
    qm_genes(env, W)
    for _, it in ipairs(W.sub_items) do
        if it.Prefab == W.G.mud and it.Container == W.cabinet then
            for comp in it.Components do
                if comp._clr_type == QM_COMP .. "GeneticMaterial" then
                    comp.Tainted = nil
                    setmetatable(comp, { __index = function(_, k)
                        if k == "Tainted" then error("no access to Tainted") end
                    end, })
                end
            end
        end
    end
    qm_think(env)
    local view = Quartermaster.tablet.get_views()[W.tablet.ID]
    eq("QM11 other rows still listed", qm_row_text(view, "revolver", "qm_split", true), "3 Masterwork · 2 Good · 2 Normal")
    eq("QM11 the gene is still counted", qm_row_text(view, "geneticmaterialmudraptor", "qm_total"), "3")
    eq("QM11 unread gene shows as unknown", qm_row_text(view, "geneticmaterialmudraptor", "qm_split"),
        "1 ? · 1 Clean · 1 Tainted")
    eq("QM11 error logged once: the load line, the error and the window's manifest line", #env.logs, 3)
    eq("QM11 one manifest line", #qm_manifest_lines(env), 1)
end)

run_test("QM9 gene words from the game's text, and fallbacks", function()
    local shared = dofile(mod_dir .. "/Lua/shared.lua")
    local function try(_ctx, fn) local ok, v = pcall(fn) if ok then return v end return nil end
    local function text(_tag, fallback) return fallback end
    local env = new_env({ multiplayer = false, })
    env.localized_table["entityname.taintedgeneticmaterial"] = "Tainted [geneticmaterialname]"
    local words = shared.load_gene_words(try, text)
    eq("QM9 tainted from entityname.taintedgeneticmaterial", words.tainted, "Tainted")
    eq("QM9 clean", words.clean, "Clean")
    env.localized_table["entityname.taintedgeneticmaterial"] = "[geneticmaterialname] (contaminado)"
    eq("QM9 a name after the word, in brackets", shared.load_gene_words(try, text).tainted, "contaminado")
    env.localized_table["entityname.taintedgeneticmaterial"] = nil
    eq("QM9 missing text falls back", shared.load_gene_words(try, text).tainted, "Tainted")
    eq("QM9 quality item has no gene label", shared.gene_variant_label(nil, words), nil)
    eq("QM9 combined label, % literal", shared.gene_variant_label({ tainted = false,
        nested = { Prefab = { Identifier = "x", Name = RawLString("50% Husk"), }, }, }, words), "Clean + 50% Husk")
end)

run_test("QM10 later scans make no type checks per item (component types cached per prefab)", function()
    local env = new_env({ multiplayer = false, })
    env.load_mod()
    local W = qm_world(env)
    qm_genes(env, W)
    qm_think(env)
    local real = LuaUserData.IsTargetType
    local calls = 0
    LuaUserData.IsTargetType = function(...) calls = calls + 1 return real(...) end
    env.advance(env.now + Quartermaster.tablet.REFRESH_INTERVAL)
    qm_think(env)
    LuaUserData.IsTargetType = real
    eq("QM10 rescanned", W.sub_scans, 2)
    -- Only a combined gene's nested gene is checked (GeneticMaterial.NestedMaterial), 3 components each.
    eq("QM10 type checks on the second scan: the 3 combined genes only", calls, 9)
end)

run_test("QM12 a dead crewmate's items aboard stay listed under their name, marked dead; NPCs stay out", function()
    local env = new_env({ multiplayer = false, })
    env.load_mod()
    local W = qm_world(env)
    -- The security officer dies aboard and leaves CrewManager's list; the bandit (an NPC) dies too.
    W.security.IsDead = true
    W.crew = { W.captain, }
    W.outsider.IsDead = true
    qm_think(env)
    local view = Quartermaster.tablet.get_views()[W.tablet.ID]
    eq("QM12 revolver total unchanged", qm_row_text(view, "revolver", "qm_total"), "7")
    eq("QM12 magazine on the body still listed", qm_row_text(view, "smgmagazine", "qm_total"), "1")
    qm_find(view.list.Content, "qm_row:revolver").OnClicked()
    local lines = qm_holder_texts(view, "revolver")
    eq("QM12 captain line", lines[1], "Captain = 1 Masterwork")
    eq("QM12 body line, marked dead", lines[2], "Security officer (dead) = 1 Masterwork, 1 Good")
    eq("QM12 the dead NPC's knife stays out", qm_row_text(view, "divingknife", "qm_total"), "1")

    -- Still on CrewManager's list while dead: the same line, marked dead.
    W.crew = { W.captain, W.security, }
    env.advance(env.now + Quartermaster.tablet.REFRESH_INTERVAL)
    qm_think(env)
    eq("QM12 dead and still in the crew list", qm_holder_texts(view, "revolver")[2],
        "Security officer (dead) = 1 Masterwork, 1 Good")
    -- A dead character of another team is not crew.
    W.crew = { W.captain, }
    W.security.TeamID = "Team2"
    env.advance(env.now + Quartermaster.tablet.REFRESH_INTERVAL)
    qm_think(env)
    eq("QM12 another team's body is not listed", qm_row_text(view, "revolver", "qm_total"), "5")
    eq("QM12 no error logged: the load line and the window's manifest line only", #env.logs, 2)
    eq("QM12 one manifest line", #qm_manifest_lines(env), 1)
end)

run_test("QM13 an item that throws is skipped and logged once; the rest are listed", function()
    local env = new_env({ multiplayer = false, })
    env.load_mod()
    local W = qm_world(env)
    for _ = 1, 2 do
        local bad = W.item(W.P.toolbox, { { _clr_type = QM_COMP .. "Holdable",
            _clr_bases = { [QM_COMP .. "Pickable"] = true, }, }, { _clr_type = QM_COMP .. "ItemContainer", }, },
            { hull = W.hulls.cargo, })
        bad.GetRootInventoryOwner = function() error("simulated item failure") end
    end
    qm_think(env)
    local view = Quartermaster.tablet.get_views()[W.tablet.ID]
    eq("QM13 other rows listed", qm_row_text(view, "revolver", "qm_total"), "7")
    eq("QM13 the throwing items are skipped", qm_row_text(view, "toolbox", "qm_total"), "1")
    -- The scan still completes: a change elsewhere shows on the next refresh.
    W.revolver(1, { hull = W.hulls.cargo, })
    env.advance(env.now + Quartermaster.tablet.REFRESH_INTERVAL)
    qm_think(env)
    eq("QM13 scan still completes", qm_row_text(view, "revolver", "qm_total"), "8")
    local errors = 0
    for _, line in ipairs(env.logs) do
        if line:find("Manifest.item", 1, true) then errors = errors + 1 end
    end
    eq("QM13 logged once", errors, 1)
end)

-- Frame budget, redraws and the hotkey -------------------------------------------------------------

-- Counts the items the scan pulls from the crew's inventories and the ship's item list.
local function qm_count_pulls(W)
    local counter = { n = 0, }
    local function counting(iter)
        return function()
            local it = iter()
            if it ~= nil then counter.n = counter.n + 1 end
            return it
        end
    end
    for _, ch in ipairs({ W.captain, W.security, }) do
        local find = ch.Inventory.FindAllItems
        ch.Inventory.FindAllItems = function(...) return counting(find(...)) end
    end
    local get_items = Submarine.MainSub.GetItems
    Submarine.MainSub.GetItems = function(...) return counting(get_items(...)) end
    return counter
end

-- Presses the hotkey for one frame (SettingControl.IsHit is true for the frame the key goes down).
local function qm_press(env)
    env.settings.Hotkey.hit = true
    qm_frame(env)
    env.settings.Hotkey.hit = false
end

-- Whether the game would update and draw frame this frame.
local function qm_shown(env, frame)
    for _, c in ipairs(env.gui_update_list) do
        if c == frame then return true end
    end
    return false
end

local function qm_hotkey_open()
    local _, is_open = Quartermaster.tablet.get_hotkey_view()
    return is_open
end

run_test("QM14 one frame reads at most ITEMS_PER_FRAME items; the pass spans frames; one console line per open", function()
    local env = new_env({ multiplayer = false, })
    env.load_mod()
    local W = qm_world(env)
    local budget = Quartermaster.tablet.ITEMS_PER_FRAME
    check("QM14 a budget", type(budget) == "number" and budget >= 1)
    -- A ship four budgets larger: loose Good revolvers in the cargo bay.
    for _ = 1, budget * 4 do W.revolver(1, { hull = W.hulls.cargo, }) end
    local pulls = qm_count_pulls(W)
    local clock = 0
    Quartermaster.tablet.clock = function() clock = clock + 0.001 return clock end
    local expected = #W.captain._items + #W.security._items + #W.sub_items
    local most, frames = 0, 0
    repeat
        local before = pulls.n
        qm_frame(env)
        frames = frames + 1
        if pulls.n - before > most then most = pulls.n - before end
    until not Quartermaster.tablet.is_scanning() or frames > 1000
    eq("QM14 no frame reads more than the budget", most, budget)
    check("QM14 the pass spans several frames", frames >= math.ceil(expected / budget), tostring(frames))
    eq("QM14 every item read once", pulls.n, expected)
    eq("QM14 the ship's list fetched once", W.sub_scans, 1)
    local view = Quartermaster.tablet.get_views()[W.tablet.ID]
    eq("QM14 every copy counted", qm_row_text(view, "revolver", "qm_total"), tostring(7 + budget * 4))
    local lines = qm_manifest_lines(env)
    eq("QM14 one console line", #lines, 1)
    local items, row_count, scan_ms, line_frames, worst = lines[1]:match(QM_MANIFEST_LINE)
    eq("QM14 line: items read", tonumber(items), expected)
    eq("QM14 line: rows", tonumber(row_count), 10)
    eq("QM14 line: frames", tonumber(line_frames), frames)
    eq("QM14 line: scan time, every frame of the pass", scan_ms, string.format("%.1f", frames * 1.0))
    eq("QM14 line: worst frame", worst, "1.0")
    -- Later passes while the window stays open print nothing; the next open prints again.
    env.advance(env.now + Quartermaster.tablet.REFRESH_INTERVAL)
    qm_think(env)
    eq("QM14 rescanned", W.sub_scans, 2)
    eq("QM14 still one line", #qm_manifest_lines(env), 1)
    qm_find(view.root, "qm_close").OnClicked()
    qm_think(env)
    W.put_away(W.captain)
    qm_think(env)
    W.hold(W.captain, W.tablet)
    env.advance(env.now + Quartermaster.tablet.REFRESH_INTERVAL)
    qm_think(env)
    eq("QM14 one more line for the next open", #qm_manifest_lines(env), 2)
end)

run_test("RX1 an item a crewmate picks up during the pass, after their inventory was read, is still counted", function()
    local env = new_env({ multiplayer = false, })
    env.load_mod()
    local W = qm_world(env)
    local budget = Quartermaster.tablet.ITEMS_PER_FRAME
    local last = nil
    for _ = 1, budget * 4 do last = W.revolver(1, { hull = W.hulls.cargo, }) end
    qm_frame(env)
    check("RX1 the crew's inventories are read, the ship's list is not finished", Quartermaster.tablet.is_scanning())
    -- The captain picks up the last loose revolver, which the ship's list has not reached yet.
    W.give(W.captain, last)
    qm_think(env)
    local view = Quartermaster.tablet.get_views()[W.tablet.ID]
    eq("RX1 every copy counted", qm_row_text(view, "revolver", "qm_total"), tostring(7 + budget * 4))
    qm_find(view.list.Content, "qm_row:revolver").OnClicked()
    eq("RX1 under the captain", qm_holder_texts(view, "revolver")[1], "Captain = 1 Masterwork, 1 Good")
end)

run_test("RX2 an item counted, then removed, whose ID a new item reuses during the pass: the new one counts", function()
    local env = new_env({ multiplayer = false, })
    env.load_mod()
    local W = qm_world(env)
    local budget = Quartermaster.tablet.ITEMS_PER_FRAME
    -- The captain carries a budget of Good revolvers, so the crew's inventories take more than one frame.
    for _ = 1, budget do W.give(W.captain, W.revolver(1)) end
    local cap_rev = W.captain._items[1]
    eq("RX2 the captain's Masterwork revolver is read first", cap_rev.Quality, 3)
    qm_frame(env)
    check("RX2 still reading the crew", Quartermaster.tablet.is_scanning() and W.sub_scans == 0)
    -- It is sold (removed), and a revolver spawned loose in the cargo bay gets its freed ID.
    cap_rev.Removed = true
    for i, it in ipairs(W.sub_items) do
        if it == cap_rev then table.remove(W.sub_items, i) break end
    end
    local spawned = W.revolver(1, { hull = W.hulls.cargo, })
    spawned.ID = cap_rev.ID
    qm_think(env)
    local view = Quartermaster.tablet.get_views()[W.tablet.ID]
    eq("RX2 total", qm_row_text(view, "revolver", "qm_total"), tostring(7 - 1 + budget + 1))
    qm_find(view.list.Content, "qm_row:revolver").OnClicked()
    local lines = qm_holder_texts(view, "revolver")
    eq("RX2 the removed one is gone from the captain", lines[1], "Captain = " .. budget .. " Good")
    eq("RX2 the new one counts", lines[#lines], "Loose in Cargo bay = 1 Good")
end)

run_test("RX3 a window that opens again counts afresh at once and shows Counting... instead of the old rows", function()
    local env = new_env({ multiplayer = false, })
    env.load_mod()
    local W = qm_world(env)
    qm_think(env)
    local view = Quartermaster.tablet.get_views()[W.tablet.ID]
    eq("RX3 first open", qm_row_text(view, "revolver", "qm_total"), "7")
    qm_find(view.root, "qm_close").OnClicked()
    qm_think(env)
    W.revolver(1, { hull = W.hulls.cargo, })
    W.put_away(W.captain)
    qm_think(env)
    -- Held again at once, well inside REFRESH_INTERVAL.
    W.hold(W.captain, W.tablet)
    qm_frame(env)
    check("RX3 a new pass at once", Quartermaster.tablet.is_scanning() and W.sub_scans == 2)
    check("RX3 Counting... while it runs", qm_find(view.list.Content, "qm_scanning") ~= nil)
    eq("RX3 no old rows", qm_row_text(view, "revolver", "qm_total"), nil)
    qm_think(env)
    eq("RX3 fresh counts", qm_row_text(view, "revolver", "qm_total"), "8")
end)

run_test("RX4 round end closes the hotkey's window and forgets the manifest; next round counts afresh", function()
    local env = new_env({ multiplayer = false, })
    env.load_mod()
    local W = qm_world(env)
    local budget = Quartermaster.tablet.ITEMS_PER_FRAME
    for _ = 1, budget do W.revolver(1, { hull = W.hulls.cargo, }) end
    W.put_away(W.captain)
    env.settings.HotkeyEnabled.Value = true
    qm_press(env)
    qm_think(env)
    local view = Quartermaster.tablet.get_hotkey_view()
    eq("RX4 open in the round", qm_row_text(view, "revolver", "qm_total"), tostring(7 + budget))
    local round_end = env.hooks.roundEnd ~= nil and env.hooks.roundEnd["Quartermaster.tablet.roundEnd"] or nil
    check("RX4 the tablet's roundEnd hook", round_end ~= nil)
    if round_end ~= nil then round_end() end
    qm_frame(env)
    eq("RX4 closed at round end", qm_hotkey_open(), false)
    check("RX4 not drawn", not qm_shown(env, view.frame))
    check("RX4 not scanning", not Quartermaster.tablet.is_scanning())
    -- Next round (the campaign keeps its GameSession): two revolvers were sold at the outpost.
    local sold = 0
    for i = #W.sub_items, 1, -1 do
        local it = W.sub_items[i]
        if sold < 2 and it.Prefab == W.P.revolver and it.Container == W.cabinet then
            it.Removed = true
            table.remove(W.sub_items, i)
            sold = sold + 1
        end
    end
    for _ = 1, 3 do qm_frame(env) end
    eq("RX4 stays closed next round", qm_hotkey_open(), false)
    qm_press(env)
    qm_frame(env)
    check("RX4 Counting... on the next open", qm_find(view.list.Content, "qm_scanning") ~= nil)
    eq("RX4 no last round's rows", qm_row_text(view, "revolver", "qm_total"), nil)
    qm_think(env)
    eq("RX4 this round's counts", qm_row_text(view, "revolver", "qm_total"), tostring(5 + budget))
end)

run_test("RX5 a new round's tablet with a reused ID gets its own window", function()
    local env = new_env({ multiplayer = false, })
    env.load_mod()
    local W = qm_world(env)
    qm_think(env)
    local old_view = Quartermaster.tablet.get_views()[W.tablet.ID]
    -- The old tablet is gone; the new round's tablet gets its ID and has its own frame.
    W.tablet.Removed = true
    local frame = env.new_frame()
    local tablet = W.item(W.P.tablet, {
        { _clr_type = QM_COMP .. "Holdable", _clr_bases = { [QM_COMP .. "Pickable"] = true, }, },
        { _clr_type = QM_COMP .. "ItemComponent", DrawHudWhenEquipped = true, GuiFrame = frame, }, })
    tablet.ID = W.tablet.ID
    W.give(W.captain, tablet)
    W.hold(W.captain, tablet)
    env.advance(env.now + Quartermaster.tablet.REFRESH_INTERVAL)
    qm_think(env)
    local view = Quartermaster.tablet.get_views()[tablet.ID]
    check("RX5 a new view", view ~= nil and view ~= old_view)
    check("RX5 in the new tablet's frame", view ~= nil and view.frame == frame)
    eq("RX5 one root in the new frame", qm_roots(frame), 1)
    eq("RX5 rows", view and qm_row_text(view, "revolver", "qm_total"), "7")
end)

run_test("RX6 the hotkey does nothing while the pause or settings menu (or another input-blocking menu) is open", function()
    local env = new_env({ multiplayer = false, })
    env.load_mod()
    local W = qm_world(env)
    W.put_away(W.captain)
    env.settings.HotkeyEnabled.Value = true
    GUI.InputBlockingMenuOpen = true
    qm_press(env)
    eq("RX6 no window over the menu", qm_hotkey_open(), false)
    eq("RX6 no patch", env.count_patches(), 10)
    GUI.InputBlockingMenuOpen = false
    qm_press(env)
    eq("RX6 opens once the menu is closed", qm_hotkey_open(), true)
    GUI.InputBlockingMenuOpen = true
    qm_press(env)
    eq("RX6 a press over the menu does not close it either", qm_hotkey_open(), true)
end)

run_test("QM15 a closed window scans nothing; closing drops the pass in progress", function()
    local env = new_env({ multiplayer = false, })
    env.load_mod()
    local W = qm_world(env)
    local budget = Quartermaster.tablet.ITEMS_PER_FRAME
    for _ = 1, budget * 4 do W.revolver(1, { hull = W.hulls.cargo, }) end
    local pulls = qm_count_pulls(W)
    qm_frame(env)
    eq("QM15 the first frame reads one budget", pulls.n, budget)
    check("QM15 the pass goes on", Quartermaster.tablet.is_scanning())
    local view = Quartermaster.tablet.get_views()[W.tablet.ID]
    check("QM15 counting until the first pass ends", qm_find(view.list.Content, "qm_scanning") ~= nil)
    qm_find(view.root, "qm_close").OnClicked()
    for _ = 1, 5 do
        env.advance(env.now + Quartermaster.tablet.REFRESH_INTERVAL)
        qm_frame(env)
    end
    eq("QM15 nothing read while closed", pulls.n, budget)
    check("QM15 the pass was dropped", not Quartermaster.tablet.is_scanning())
    eq("QM15 the ship's list not fetched again", W.sub_scans, 1)
    -- Not held at all: nothing either.
    W.put_away(W.captain)
    for _ = 1, 3 do
        env.advance(env.now + Quartermaster.tablet.REFRESH_INTERVAL)
        qm_frame(env)
    end
    eq("QM15 nothing read while put away", pulls.n, budget)
end)

-- Every text block's Text under the list, in order.
local function qm_list_texts(view)
    local out = {}
    local function walk(comp)
        for _, c in ipairs(comp._children) do
            if c._clr_type == "Barotrauma.GUITextBlock" then out[#out + 1] = c.Text end
            walk(c)
        end
    end
    walk(view.list.Content)
    return out
end

run_test("QM16 changes inside collapsed rows redraw nothing; a count change rewrites only its own texts", function()
    local env = new_env({ multiplayer = false, })
    env.load_mod()
    local W = qm_world(env)
    qm_think(env)
    local view = Quartermaster.tablet.get_views()[W.tablet.ID]
    local clears, created, before = view.list.Content.clear_calls, env.gui_created, qm_list_texts(view)
    -- The captain takes a Normal revolver from the cabinet: the revolver row's holders change, its counts do not.
    local moved = nil
    for _, it in ipairs(W.sub_items) do
        if it.Prefab == W.P.revolver and it.Quality == 0 and it.Container == W.cabinet then moved = it break end
    end
    moved.Container = nil
    W.give(W.captain, moved)
    env.advance(env.now + Quartermaster.tablet.REFRESH_INTERVAL)
    qm_think(env)
    eq("QM16 rescanned", W.sub_scans, 2)
    eq("QM16 the list is not rebuilt", view.list.Content.clear_calls, clears)
    eq("QM16 nothing built", env.gui_created, created)
    local after = qm_list_texts(view)
    eq("QM16 same texts", #after, #before)
    local same = 0
    for i, t in ipairs(after) do
        if t == before[i] then same = same + 1 end
    end
    eq("QM16 no text written", same, #before)
    -- The move is there once the row is expanded.
    qm_find(view.list.Content, "qm_row:revolver").OnClicked()
    eq("QM16 expanded row shows the move", qm_holder_texts(view, "revolver")[1], "Captain = 1 Masterwork, 1 Normal")
    qm_find(view.list.Content, "qm_row:revolver").OnClicked()

    -- A new Good revolver: the collapsed row's total and split change, and nothing else is written or built.
    clears, created, before = view.list.Content.clear_calls, env.gui_created, qm_list_texts(view)
    W.revolver(1, { hull = W.hulls.cargo, })
    env.advance(env.now + Quartermaster.tablet.REFRESH_INTERVAL)
    qm_think(env)
    eq("QM16 total updated", qm_row_text(view, "revolver", "qm_total"), "8")
    eq("QM16 split updated", qm_row_text(view, "revolver", "qm_split", true), "3 Masterwork · 3 Good · 2 Normal")
    eq("QM16 count change: the list is not rebuilt", view.list.Content.clear_calls, clears)
    eq("QM16 count change: nothing built", env.gui_created, created)
    after = qm_list_texts(view)
    local changed = 0
    for i, t in ipairs(after) do
        if t ~= before[i] then changed = changed + 1 end
    end
    eq("QM16 count change: two texts written (total and split)", changed, 2)
    -- Expanding or collapsing a row rebuilds no other row.
    created = env.gui_created
    qm_find(view.list.Content, "qm_row:divingknife").OnClicked()
    eq("QM16 expanding builds only the holder line (a layout group and three text blocks)", env.gui_created, created + 4)
    created = env.gui_created
    qm_find(view.list.Content, "qm_row:divingknife").OnClicked()
    qm_find(view.list.Content, "qm_row:divingknife").OnClicked()
    eq("QM16 expanding again reuses the line", env.gui_created, created)
    eq("QM16 the line is shown", qm_holder_texts(view, "divingknife")[1], "Loose in Cargo bay = 1 Excellent")
end)

run_test("QM17 hotkey: when on it opens and closes the window without holding the tablet, not while typing", function()
    local env = new_env({ multiplayer = false, })
    env.load_mod()
    local W = qm_world(env)
    W.put_away(W.captain)
    local interval = Quartermaster.tablet.REFRESH_INTERVAL
    -- Off: a press opens nothing and patches nothing (the setting is on by default, QM20).
    env.settings.HotkeyEnabled.Value = false
    qm_press(env)
    qm_think(env)
    eq("QM17 off: no window", (Quartermaster.tablet.get_hotkey_view()), nil)
    eq("QM17 off: no patch", env.count_patches(), 10)
    eq("QM17 off: no scan", W.sub_scans, 0)

    env.settings.HotkeyEnabled.Value = true
    qm_think(env)
    eq("QM17 on, not pressed: no window", (Quartermaster.tablet.get_hotkey_view()), nil)
    eq("QM17 on, not pressed: no scan", W.sub_scans, 0)
    -- Typing in the chat, the console or a text box: the press belongs to the typing, not the hotkey.
    GUI.KeyboardDispatcher.Subscriber = { _clr_type = "Barotrauma.GUITextBox", }
    qm_press(env)
    eq("QM17 typing: no window", (Quartermaster.tablet.get_hotkey_view()), nil)
    eq("QM17 typing: no patch", env.count_patches(), 10)
    GUI.KeyboardDispatcher.Subscriber = nil

    qm_press(env)
    local view = Quartermaster.tablet.get_hotkey_view()
    check("QM17 a press opens the window", view ~= nil and qm_hotkey_open() == true)
    eq("QM17 one patch added", env.count_patches(), 11)
    local bucket = env.patches["Barotrauma.GameScreen.AddToGUIUpdateList.After"]
    check("QM17 the game screen's GUI update list, after", bucket ~= nil and bucket["Quartermaster.tablet.window"] ~= nil)
    eq("QM17 the item window's style", view.frame.Style, "ItemUI")
    check("QM17 on the canvas", view.frame.RectTransform.Parent == env.canvas)
    eq("QM17 the tablet window's size", view.frame.RectTransform.NonScaledSize.X, math.floor(1920 * 0.4))
    local handle = qm_find_type(view.frame, "Barotrauma.GUIDragHandle")
    check("QM17 dragged like an item window", handle ~= nil and handle.ElementToMove == view.frame.RectTransform)
    qm_think(env)
    check("QM17 drawn while open", qm_shown(env, view.frame))
    eq("QM17 rows", qm_row_text(view, "revolver", "qm_total"), "7")
    eq("QM17 one scan", W.sub_scans, 1)
    -- A press while its own search box takes typing leaves the window open.
    GUI.KeyboardDispatcher.Subscriber = view.search
    qm_press(env)
    eq("QM17 typing in the search box keeps it open", qm_hotkey_open(), true)
    GUI.KeyboardDispatcher.Subscriber = nil

    qm_press(env)
    eq("QM17 a second press closes it", qm_hotkey_open(), false)
    qm_frame(env)
    check("QM17 closed: not drawn", not qm_shown(env, view.frame))
    for _ = 1, 3 do
        env.advance(env.now + interval)
        qm_think(env)
    end
    eq("QM17 closed: no scan", W.sub_scans, 1)

    qm_press(env)
    qm_frame(env)
    eq("QM17 reopened: the same window", (Quartermaster.tablet.get_hotkey_view()), view)
    check("QM17 reopened: drawn", qm_shown(env, view.frame))
    eq("QM17 the close button", qm_find(view.root, "qm_close").OnClicked(), true)
    eq("QM17 the close button closes it", qm_hotkey_open(), false)
    qm_frame(env)
    check("QM17 closed by the button: not drawn", not qm_shown(env, view.frame))

    -- With the HUD hidden it is neither drawn nor scanning.
    qm_press(env)
    GUI.DisableHUD = true
    local scans = W.sub_scans
    env.advance(env.now + interval)
    qm_think(env)
    check("QM17 HUD hidden: not drawn", not qm_shown(env, view.frame))
    eq("QM17 HUD hidden: no scan", W.sub_scans, scans)
    GUI.DisableHUD = false
    qm_think(env)
    qm_think(env)
    check("QM17 HUD back: drawn", qm_shown(env, view.frame))
    eq("QM17 HUD back: scanning again", W.sub_scans, scans + 1)

    -- One window at a time: holding the tablet closes the hotkey's window ...
    W.hold(W.captain, W.tablet)
    qm_think(env)
    eq("QM17 the tablet closes the hotkey's window", qm_hotkey_open(), false)
    qm_frame(env)
    check("QM17 only the tablet's window", not qm_shown(env, view.frame) and W.frame.Visible == true)
    -- ... and the hotkey closes the tablet's window.
    qm_press(env)
    eq("QM17 the hotkey closes the tablet's window", W.frame.Visible, false)
    eq("QM17 and opens none", qm_hotkey_open(), false)

    -- Turning the setting off closes the window and removes the patch.
    W.put_away(W.captain)
    qm_think(env)
    qm_press(env)
    eq("QM17 open again", qm_hotkey_open(), true)
    env.settings.HotkeyEnabled.Value = false
    qm_frame(env)
    eq("QM17 setting off: closed", qm_hotkey_open(), false)
    eq("QM17 setting off: patch removed", env.count_patches(), 10)
    qm_press(env)
    eq("QM17 setting off: a press opens nothing", qm_hotkey_open(), false)
    eq("QM17 setting off: no patch", env.count_patches(), 10)

    -- Outside a round nothing opens, and an open window closes.
    env.settings.HotkeyEnabled.Value = true
    qm_press(env)
    eq("QM17 open in the round", qm_hotkey_open(), true)
    Game.GameSession = nil
    qm_frame(env)
    eq("QM17 leaving the round closes it", qm_hotkey_open(), false)
    qm_press(env)
    eq("QM17 no round: nothing opens", qm_hotkey_open(), false)
    eq("QM17 nothing logged but the load line and the manifest lines", #env.logs, 1 + #qm_manifest_lines(env))
end)

run_test("QM18 cl_reloadlua with the hotkey's window open: one patch, one hook, the old window no longer drawn", function()
    local env = new_env({ multiplayer = false, })
    env.load_mod()
    local W = qm_world(env)
    W.put_away(W.captain)
    env.settings.HotkeyEnabled.Value = true
    qm_press(env)
    qm_think(env)
    local old = Quartermaster.tablet.get_hotkey_view()
    check("QM18 open before reload", old ~= nil and qm_shown(env, old.frame))
    eq("QM18 11 patches before reload", env.count_patches(), 11)
    env.load_mod()
    eq("QM18 the old load's window patch removed", env.count_patches(), 10)
    -- The tablet's think hooks (Organize has its own, "Quartermaster.organize", one per load as well).
    local hooks = 0
    for name in pairs(env.hooks.think) do
        if name ~= "Quartermaster.organize" then hooks = hooks + 1 end
    end
    eq("QM18 one think hook", hooks, 1)
    eq("QM18 one think hook (Organize's)", env.hooks.think["Quartermaster.organize"] ~= nil, true)
    qm_frame(env)
    eq("QM18 nothing drawn after reload", #env.gui_update_list, 0)
    eq("QM18 the new load has no window yet", (Quartermaster.tablet.get_hotkey_view()), nil)
    qm_press(env)
    qm_think(env)
    local view = Quartermaster.tablet.get_hotkey_view()
    check("QM18 a new window", view ~= nil and view ~= old)
    eq("QM18 one window patch", env.count_patches(), 11)
    eq("QM18 one window drawn", #env.gui_update_list, 1)
    check("QM18 the new one", qm_shown(env, view.frame))
    eq("QM18 rows", qm_row_text(view, "revolver", "qm_total"), "7")
end)

run_test("QM19 without LuaCs's mod settings the hotkey is off, said once, and the tablet works", function()
    local env = new_env({ multiplayer = false, })
    ConfigService = nil
    env.load_mod()
    local said, not_found = 0, 0
    for _, line in ipairs(env.logs) do
        if line:find("no ConfigService", 1, true) then said = said + 1 end
        if line:find("hotkey setting not found", 1, true) then not_found = not_found + 1 end
    end
    eq("QM19 no ConfigService: said once", said, 1)
    eq("QM19 no ConfigService: not called a missing setting", not_found, 0)
    local W = qm_world(env)
    qm_think(env)
    eq("QM19 the tablet works", qm_row_text(Quartermaster.tablet.get_views()[W.tablet.ID], "revolver", "qm_total"), "7")
    W.put_away(W.captain)
    env.settings.HotkeyEnabled.Value = true
    qm_press(env)
    eq("QM19 no hotkey window", (Quartermaster.tablet.get_hotkey_view()), nil)
    eq("QM19 no patch", env.count_patches(), 10)

    -- Settings LuaCs did not load (no Config/Settings.xml): the same.
    local env2 = new_env({ multiplayer = false, })
    env2.settings.Hotkey = nil
    env2.load_mod()
    said = 0
    for _, line in ipairs(env2.logs) do
        if line:find("hotkey setting not found", 1, true) then said = said + 1 end
    end
    eq("QM19 missing control setting: said once", said, 1)
end)

run_test("QM20 ModConfig.xml: init.lua runs once at load, the hotkey settings load, both settings have texts", function()
    local function read(path)
        local f = assert(io.open(path, "rb"))
        local s = f:read("*a")
        f:close()
        return s
    end
    local function strip_comments(s) return (s:gsub("<!%-%-.-%-%->", "")) end
    local mod_config = strip_comments(read(mod_dir .. "/ModConfig.xml"))
    local luas = {}
    for attrs in mod_config:gmatch("<Lua%s+([^>]-)/>") do luas[#luas + 1] = attrs end
    eq("QM20 one Lua file listed (LuaCs runs only the files listed)", #luas, 1)
    eq("QM20 it is init.lua", luas[1]:match('File="([^"]+)"'), "%ModDir%/Lua/Autorun/init.lua")
    eq("QM20 run at load", luas[1]:match('IsAutorun="([^"]+)"'), "true")
    local init = io.open(mod_dir .. "/Lua/Autorun/init.lua", "rb")
    check("QM20 init.lua is there", init ~= nil)
    if init ~= nil then init:close() end
    local configs = {}
    for file in mod_config:gmatch('<Config%s+File="%%ModDir%%/([^"]+)"') do configs[#configs + 1] = file end
    eq("QM20 one settings file", #configs, 1)
    eq("QM20 the settings file", configs[1], "Config/Settings.xml")
    local settings = strip_comments(read(mod_dir .. "/" .. configs[1]))
    local declared = {}
    for name, kind, value in settings:gmatch('<Setting Name="([^"]+)" Type="([^"]+)" Value="([^"]*)"') do
        declared[#declared + 1] = name .. ":" .. kind .. "=" .. value
    end
    -- LuaCs reads the Value attribute with XMLExtensions.GetAttributeKeyOrMouse, which takes a Keys name
    -- (Enum.TryParse<Keys>, ignoring case): "F5" is Keys.F5.
    eq("QM20 the switches: selling on; store lines on; the hotkey on, key F5, needs a tablet; the Item Finder tab and Locate "
        .. "on; the Sell tab on, quick selling and the merchant rule off; then Organize's: on, 1 stack, by name",
        table.concat(declared, ","),
        "SellingEnabled:bool=true,StoreQualityLines:bool=true,HotkeyEnabled:bool=true,Hotkey:control=F5,"
        .. "HotkeyNeedsTablet:bool=true,FinderTab:bool=true,LocateButton:bool=true,SellFromWindow:bool=true,QuickSell:bool=false,"
        .. "SellNeedsMerchant:bool=false,SellSuggest:bool=true,SellSuggestKeep:listString=Normal,"
        .. "OrganizeEnabled:bool=true,OrganizeKeepStacks:rangeInt=1,"
        .. "OrganizeSort:listString=Name,OrganizePackSmall:bool=true,OrganizeOnClose:bool=false,"
        .. "OrganizeFreeSlots:rangeInt=0,OrganizeSortByCabinet:string=")
    -- The cabinets' own sort orders are a hidden setting: kept between runs, never shown in the menu.
    check("QM20 the cabinets' sort orders are hidden", settings:find('<Setting Name="OrganizeSortByCabinet" Type="string" '
        .. 'Value="" ShowInMenus="false" />', 1, true) ~= nil)
    -- The test settings (env.settings) mirror the file's.
    local stub_settings = new_env({}).settings
    for name, kind, value in settings:gmatch('<Setting Name="([^"]+)" Type="([^"]+)" Value="([^"]*)"') do
        local stub = stub_settings[name]
        if kind == "bool" then eq("QM20 the stub's default for " .. name, stub and stub.Value, value == "true") end
    end
    -- OG20: the keep slider runs 1 to 5, one step each; the sort list offers the five orders, in organize.ORDERS'
    -- order.
    check("OG20 keep slider 1 to 5", settings:find('Name="OrganizeKeepStacks" Type="rangeInt" Value="1" Min="1" '
        .. 'Max="5" Steps="5"', 1, true) ~= nil)
    local sort_block = settings:match('<Setting Name="OrganizeSort".-</Setting>') or ""
    local options = {}
    for v in sort_block:gmatch('<Value Value="([^"]+)"') do options[#options + 1] = v end
    eq("OG20 sort orders", table.concat(options, ","), "Name,Category,Quantity,Quality,Condition")
    -- OG70: the free-slot slider runs 0 to 10, one step each.
    check("OG70 free slots slider 0 to 10", settings:find('Name="OrganizeFreeSlots" Type="rangeInt" Value="0" Min="0" '
        .. 'Max="10" Steps="11"', 1, true) ~= nil)
    -- SG: the Suggest keep list offers the three scales, in sell.SUGGEST_SCALES' names.
    local keep_block = settings:match('<Setting Name="SellSuggestKeep".-</Setting>') or ""
    local scales = {}
    for v in keep_block:gmatch('<Value Value="([^"]+)"') do scales[#scales + 1] = v end
    eq("SG the Suggest keep scales", table.concat(scales, ","), "Less,Normal,More")
    local english = read(mod_dir .. "/Texts/English.xml")
    for _, name in ipairs({ "SellingEnabled", "StoreQualityLines", "HotkeyEnabled", "Hotkey", "HotkeyNeedsTablet",
        "FinderTab", "LocateButton", "SellFromWindow", "QuickSell", "SellNeedsMerchant", "SellSuggest", "SellSuggestKeep",
        "OrganizeEnabled",
        "OrganizeKeepStacks", "OrganizeSort",
        "OrganizePackSmall", "OrganizeOnClose", "OrganizeFreeSlots", "OrganizeSortByCabinet", }) do
        for _, field in ipairs({ "DisplayName", "Description", "Tooltip", "DisplayCategory", }) do
            local tag = ("Quartermaster." .. name .. "." .. field):gsub("%.", "%%.")
            check("QM20 text " .. name .. "." .. field, english:find("<" .. tag .. ">[^<]+</" .. tag .. ">") ~= nil)
        end
    end
end)

run_test("QM21 a long list is built over several frames, at most ROWS_PER_FRAME new rows each, in order", function()
    local env = new_env({ multiplayer = false, })
    env.load_mod()
    Quartermaster.tablet.ROWS_PER_FRAME = 3
    local W = qm_world(env)
    qm_think(env)
    local view = Quartermaster.tablet.get_views()[W.tablet.ID]
    local seen = { qm_row_pids(view), }
    for _ = 1, 4 do
        qm_frame(env)
        seen[#seen + 1] = qm_row_pids(view)
    end
    eq("QM21 three rows a frame, in name order", table.concat(seen, " | "),
        "andcomponent,circuitbox,divingknife"
        .. " | andcomponent,circuitbox,divingknife,quartermastertablet,revolver,revolverround"
        .. " | andcomponent,circuitbox,divingknife,quartermastertablet,revolver,revolverround,smgmagazine,toolbox,"
        .. "weldingtool"
        .. " | andcomponent,circuitbox,divingknife,quartermastertablet,revolver,revolverround,smgmagazine,toolbox,"
        .. "weldingtool,wire"
        .. " | andcomponent,circuitbox,divingknife,quartermastertablet,revolver,revolverround,smgmagazine,toolbox,"
        .. "weldingtool,wire")
end)

run_test("QM22 a store or map screen hides the hotkey's window, as the game hides a held tablet's, with no scan", function()
    local env = new_env({ multiplayer = false, })
    env.load_mod()
    local W = qm_world(env)
    W.put_away(W.captain)
    env.settings.HotkeyEnabled.Value = true
    local interval = Quartermaster.tablet.REFRESH_INTERVAL
    local campaign = { ShowCampaignUI = false, ForceMapUI = false, }
    Game.GameSession.Campaign = campaign
    qm_press(env)
    local view = Quartermaster.tablet.get_hotkey_view()
    qm_think(env)
    check("QM22 open: drawn", qm_shown(env, view.frame))
    for _, member in ipairs({ "ShowCampaignUI", "ForceMapUI", }) do
        campaign[member] = true
        local scans = W.sub_scans
        env.advance(env.now + interval)
        qm_think(env)
        qm_think(env)
        check("QM22 " .. member .. ": not drawn", not qm_shown(env, view.frame))
        eq("QM22 " .. member .. ": no scan", W.sub_scans, scans)
        eq("QM22 " .. member .. ": still open underneath", qm_hotkey_open(), true)
        campaign[member] = false
        qm_think(env)
        qm_think(env)
        check("QM22 " .. member .. " closed: drawn again", qm_shown(env, view.frame))
    end
    -- The held tablet's window is hidden by the game itself; nothing is scanned for it either.
    W.hold(W.captain, W.tablet)
    qm_think(env)
    campaign.ShowCampaignUI = true
    local scans = W.sub_scans
    env.advance(env.now + interval)
    qm_think(env)
    eq("QM22 held tablet, store open: no scan", W.sub_scans, scans)
    campaign.ShowCampaignUI = false
    qm_think(env)
    eq("QM22 held tablet, store closed: counting again", W.sub_scans, scans + 1)
end)

-- End of a count, failures and the window's fallbacks ----------------------------------------------

local QM_ALL_ROWS = "andcomponent,circuitbox,divingknife,quartermastertablet,revolver,revolverround,smgmagazine,toolbox,"
    .. "weldingtool,wire"

-- Log lines containing every one of the given plain strings.
local function qm_count_logs(env, ...)
    local needles = { ... }
    local n = 0
    for _, line in ipairs(env.logs) do
        local all = true
        for _, needle in ipairs(needles) do
            if not line:find(needle, 1, true) then all = false end
        end
        if all then n = n + 1 end
    end
    return n
end

run_test("QM23 the end-of-count work is spread over frames under its budget; the last list shows until the new one", function()
    local env = new_env({ multiplayer = false, })
    env.load_mod()
    local tablet = Quartermaster.tablet
    local W = qm_world(env)
    qm_think(env)
    local view = tablet.get_views()[W.tablet.ID]
    qm_find(view.list.Content, "qm_row:revolver").OnClicked()
    view.search.Text = "rev"
    qm_think(env)
    view.list.BarScroll = 0.4
    -- Not a multiple of any unit cost, so a step that does not check what is left of the budget overruns it.
    local budget = 22
    check("QM23 a finishing budget", type(tablet.FINISH_PER_FRAME) == "number" and tablet.FINISH_PER_FRAME >= 1)
    tablet.FINISH_PER_FRAME = budget
    -- Counts the units of finishing work (manifest.finish_step, called through the tablet's module) each frame.
    local real_step = tablet.manifest.finish_step
    local units, calls = 0, 0
    tablet.manifest.finish_step = function(job, b)
        local used, done = real_step(job, b)
        units, calls = units + used, calls + 1
        return used, done
    end
    W.revolver(1, { hull = W.hulls.cargo, })
    env.advance(env.now + tablet.REFRESH_INTERVAL)
    local most, finishing, old_kept, frames = 0, 0, true, 0
    repeat
        units, calls = 0, 0
        qm_frame(env)
        frames = frames + 1
        if calls > 0 then
            finishing = finishing + 1
            if units > most then most = units end
            if tablet.is_scanning() and qm_row_text(view, "revolver", "qm_total") ~= "7" then old_kept = false end
        end
    until not tablet.is_scanning() or frames > 5000
    tablet.manifest.finish_step = real_step
    check("QM23 finishing spans many frames", finishing > 5, tostring(finishing))
    check("QM23 no frame does more finishing work than the budget", most >= 1 and most <= budget, tostring(most))
    check("QM23 the last complete list shows until the new one is ready", old_kept)
    eq("QM23 then the new totals", qm_row_text(view, "revolver", "qm_total"), "8")
    eq("QM23 the expanded row stays expanded", #qm_holder_texts(view, "revolver"), 4)
    eq("QM23 the search stays", qm_row_pids(view), "revolver,revolverround")
    eq("QM23 the scroll position stays", view.list.BarScroll, 0.4)
end)

run_test("QM34 closing, round end and cl_reloadlua drop the end-of-count work in progress", function()
    local function finishing(env)
        local tablet = Quartermaster.tablet
        tablet.FINISH_PER_FRAME = 5
        local real_step = tablet.manifest.finish_step
        local calls = 0
        tablet.manifest.finish_step = function(...)
            calls = calls + 1
            return real_step(...)
        end
        local frames = 0
        while calls == 0 and frames < 1000 do
            qm_frame(env)
            frames = frames + 1
        end
        check("QM34 finishing under way", calls > 0 and tablet.is_scanning())
        return function() return calls end
    end
    local env = new_env({ multiplayer = false, })
    env.load_mod()
    local W = qm_world(env)
    local calls = finishing(env)
    local view = Quartermaster.tablet.get_views()[W.tablet.ID]
    qm_find(view.root, "qm_close").OnClicked()
    qm_frame(env)
    local after = calls()
    for _ = 1, 5 do qm_frame(env) end
    check("QM34 closed: dropped", not Quartermaster.tablet.is_scanning())
    eq("QM34 closed: no more finishing work", calls(), after)

    env = new_env({ multiplayer = false, })
    env.load_mod()
    W = qm_world(env)
    calls = finishing(env)
    env.hooks.roundEnd["Quartermaster.tablet.roundEnd"]()
    check("QM34 round end: dropped", not Quartermaster.tablet.is_scanning())
    W.put_away(W.captain)
    after = calls()
    for _ = 1, 5 do qm_frame(env) end
    eq("QM34 round end: no more finishing work", calls(), after)

    env = new_env({ multiplayer = false, })
    env.load_mod()
    W = qm_world(env)
    finishing(env)
    env.load_mod()
    check("QM34 reload: the new load has no work in progress", not Quartermaster.tablet.is_scanning())
    qm_think(env)
    eq("QM34 reload: counts afresh", qm_row_text(Quartermaster.tablet.get_views()[W.tablet.ID], "revolver", "qm_total"),
        "7")
end)

run_test("QM24 a redraw walks at most WALK_PER_FRAME rows a frame; the console line covers every frame until rows show", function()
    local env = new_env({ multiplayer = false, })
    env.load_mod()
    local tablet = Quartermaster.tablet
    check("QM24 a walk budget", type(tablet.WALK_PER_FRAME) == "number" and tablet.WALK_PER_FRAME >= 1)
    tablet.WALK_PER_FRAME = 3
    local W = qm_world(env)
    local clock = 0
    tablet.clock = function() clock = clock + 0.001 return clock end
    -- Each row walked is matched against the search once (manifest.matches_key, through the tablet's module).
    local real_match = tablet.manifest.matches_key
    local walked = 0
    tablet.manifest.matches_key = function(...)
        walked = walked + 1
        return real_match(...)
    end
    local most, frames, scan_end, line_at = 0, 0, nil, nil
    repeat
        walked = 0
        qm_frame(env)
        frames = frames + 1
        if walked > most then most = walked end
        if scan_end == nil and not tablet.is_scanning() then scan_end = frames end
        if line_at == nil and #qm_manifest_lines(env) > 0 then line_at = frames end
    until line_at ~= nil or frames > 5000
    tablet.manifest.matches_key = real_match
    local view = tablet.get_views()[W.tablet.ID]
    eq("QM24 no frame walks more rows than the budget", most, 3)
    eq("QM24 every row on screen once the line prints", qm_row_pids(view), QM_ALL_ROWS)
    check("QM24 the rows took frames after the pass ended", scan_end ~= nil and line_at > scan_end,
        tostring(scan_end) .. " / " .. tostring(line_at))
    local line = qm_manifest_lines(env)[1] or ""
    local _, _, scan_ms, line_frames, worst = line:match(QM_MANIFEST_LINE)
    eq("QM24 the line counts every frame until the rows show", tonumber(line_frames), line_at)
    eq("QM24 and times each of them", scan_ms, string.format("%.1f", line_at * 1.0))
    eq("QM24 worst frame", worst, "1.0")
end)

run_test("QM25 a count that skipped items that threw says so once, above the rows; a clean count drops the note", function()
    local env = new_env({ multiplayer = false, })
    env.load_mod()
    local W = qm_world(env)
    local bad, owners = {}, {}
    for i = 1, 2 do
        bad[i] = W.item(W.P.toolbox, { { _clr_type = QM_COMP .. "Holdable",
            _clr_bases = { [QM_COMP .. "Pickable"] = true, }, }, { _clr_type = QM_COMP .. "ItemContainer", }, },
            { hull = W.hulls.cargo, })
        owners[i] = bad[i].GetRootInventoryOwner
        bad[i].GetRootInventoryOwner = function() error("simulated item failure") end
    end
    qm_think(env)
    local view = Quartermaster.tablet.get_views()[W.tablet.ID]
    local note = qm_find(view.list.Content, "qm_partial")
    check("QM25 a note", note ~= nil)
    eq("QM25 the note's text", note and note.Text.SanitizedValue,
        "2 items could not be read, so totals may be short.")
    eq("QM25 above the rows", view.list.Content._children[1], note)
    local notes = 0
    for _, c in ipairs(view.list.Content._children) do
        if c.UserData == "qm_partial" then notes = notes + 1 end
    end
    eq("QM25 one note", notes, 1)
    eq("QM25 the rows still listed", qm_row_text(view, "revolver", "qm_total"), "7")
    -- The items can be read again: the next count drops the note and counts them.
    for i = 1, 2 do bad[i].GetRootInventoryOwner = owners[i] end
    env.advance(env.now + Quartermaster.tablet.REFRESH_INTERVAL)
    qm_think(env)
    eq("QM25 no note after a clean count", qm_find(view.list.Content, "qm_partial"), nil)
    eq("QM25 the toolboxes counted", qm_row_text(view, "toolbox", "qm_total"), "3")
end)

run_test("QM26 a held tablet's window is not counted for while the game hides it: HUD off, incapacitated, stunned", function()
    local env = new_env({ multiplayer = false, })
    env.load_mod()
    local W = qm_world(env)
    qm_think(env)
    eq("QM26 counted while shown", W.sub_scans, 1)
    local cases = {
        { "HUD off", function() GUI.DisableHUD = true end, function() GUI.DisableHUD = false end, },
        { "incapacitated", function() W.captain.IsIncapacitated = true end,
            function() W.captain.IsIncapacitated = false end, },
        { "stunned", function() W.captain.Stun = 2.5 end, function() W.captain.Stun = 0 end, },
    }
    for _, case in ipairs(cases) do
        local name, hide, show = case[1], case[2], case[3]
        hide()
        local scans = W.sub_scans
        for _ = 1, 3 do
            env.advance(env.now + Quartermaster.tablet.REFRESH_INTERVAL)
            qm_frame(env)
        end
        eq("QM26 " .. name .. ": no count", W.sub_scans, scans)
        check("QM26 " .. name .. ": no pass", not Quartermaster.tablet.is_scanning())
        show()
        qm_think(env)
        eq("QM26 " .. name .. " over: counting again", W.sub_scans, scans + 1)
    end
    eq("QM26 nothing logged but the load line and the manifest lines", #env.logs, 1 + #qm_manifest_lines(env))
end)

run_test("QM27 hotkey settings: a lookup that throws logs its error, apart from a missing setting; a failed hotkey frame "
    .. "says the hotkey is off until reload", function()
    local env = new_env({ multiplayer = false, })
    ConfigService.TryGetConfig = function() error("config store broken") end
    env.load_mod()
    eq("QM27 the lookup's error logged", qm_count_logs(env, "HotkeyEnabled", "config store broken", "the hotkey is off"), 1)
    eq("QM27 not called a missing setting", qm_count_logs(env, "hotkey setting not found"), 0)
    eq("QM27 not called a missing ConfigService", qm_count_logs(env, "no ConfigService"), 0)
    eq("QM27 the tablet still on", Quartermaster.tablet.is_active(), true)

    local env2 = new_env({ multiplayer = false, })
    env2.load_mod()
    local W = qm_world(env2)
    W.put_away(W.captain)
    local enabled = env2.settings.HotkeyEnabled
    enabled.Value = nil
    setmetatable(enabled, { __index = function(_, k)
        if k == "Value" then error("setting gone") end
    end, })
    qm_frame(env2)
    qm_frame(env2)
    eq("QM27 a failed hotkey frame says the hotkey is off until reload",
        qm_count_logs(env2, "hotkey", "off until cl_reloadlua", "setting gone"), 1)
    setmetatable(enabled, nil)
    enabled.Value = true
    qm_press(env2)
    eq("QM27 the hotkey stays off", qm_hotkey_open(), false)
end)

run_test("QM28 items aboard craft docked to the sub are counted (Submarine.GetItems asked for them)", function()
    local env = new_env({ multiplayer = false, })
    env.load_mod()
    local W = qm_world(env)
    local shuttle = { _clr_type = "Barotrauma.Hull", ID = 7100, DisplayName = RawLString("Shuttle"), }
    local knife = W.item(W.P.knife, { { _clr_type = QM_COMP .. "MeleeWeapon",
        _clr_bases = { [QM_COMP .. "Holdable"] = true, [QM_COMP .. "Pickable"] = true, }, },
        { _clr_type = QM_COMP .. "Quality", }, }, { quality = 1, hull = shuttle, })
    table.remove(W.sub_items)
    W.docked_items[#W.docked_items + 1] = knife
    qm_think(env)
    local view = Quartermaster.tablet.get_views()[W.tablet.ID]
    eq("QM28 the docked craft's knife counted", qm_row_text(view, "divingknife", "qm_total"), "2")
    eq("QM28 in the split", qm_row_text(view, "divingknife", "qm_split"), "1 Excellent · 1 Good")
    qm_find(view.list.Content, "qm_row:divingknife").OnClicked()
    eq("QM28 loose in the shuttle", qm_holder_texts(view, "divingknife")[2], "Loose in Shuttle = 1 Good")
end)

run_test("QM29 a crew list, inventory or item list that fails part way: failed text at first, else the last list", function()
    local env = new_env({ multiplayer = false, })
    env.load_mod()
    local W = qm_world(env)
    local interval = Quartermaster.tablet.REFRESH_INTERVAL
    env.fail_crew_list = true
    qm_think(env)
    local view = Quartermaster.tablet.get_views()[W.tablet.ID]
    check("QM29 crew list fails first: says the count failed", qm_find(view.list.Content, "qm_failed") ~= nil)
    eq("QM29 crew list failure logged", qm_count_logs(env, "Manifest.crew", "simulated crew list failure"), 1)
    env.fail_crew_list = false
    env.advance(env.now + interval)
    qm_think(env)
    eq("QM29 counted once it works", qm_row_text(view, "revolver", "qm_total"), "7")

    W.revolver(1, { hull = W.hulls.cargo, })
    local find = W.security.Inventory.FindAllItems
    W.security.Inventory.FindAllItems = function() error("simulated inventory failure") end
    env.advance(env.now + interval)
    qm_think(env)
    eq("QM29 an inventory that cannot be listed keeps the last list", qm_row_text(view, "revolver", "qm_total"), "7")
    eq("QM29 inventory failure logged", qm_count_logs(env, "Manifest.crew", "simulated inventory failure"), 1)
    W.security.Inventory.FindAllItems = find

    env.fail_sub_iter_after = 5
    env.advance(env.now + interval)
    qm_think(env)
    eq("QM29 a ship's list that throws part way keeps the last list", qm_row_text(view, "revolver", "qm_total"), "7")
    eq("QM29 the failure logged", qm_count_logs(env, "Manifest.sub", "middle of the list"), 1)
    check("QM29 no note for a failed count", qm_find(view.list.Content, "qm_partial") == nil)
    env.fail_sub_iter_after = nil
    env.advance(env.now + interval)
    qm_think(env)
    eq("QM29 the new list once it works", qm_row_text(view, "revolver", "qm_total"), "8")

    -- A ship's list that throws part way on a first count: the failed text.
    local env2 = new_env({ multiplayer = false, })
    env2.load_mod()
    local W2 = qm_world(env2)
    env2.fail_sub_iter_after = 3
    qm_think(env2)
    check("QM29 first count fails part way: says so",
        qm_find(Quartermaster.tablet.get_views()[W2.tablet.ID].list.Content, "qm_failed") ~= nil)
end)

run_test("QM30 a feature whose file fails to load, or whose install throws, leaves the other working; the load line "
    .. "names the one that loaded", function()
    local real_dofile = dofile
    local function load_with(env, fake)
        dofile = fake
        local ok, err = pcall(env.load_mod)
        dofile = real_dofile
        if not ok then error(err, 0) end
    end
    local function is_feature(path, name) return path:find("/Lua/" .. name .. ".lua", 1, true) ~= nil end

    local env = new_env({ multiplayer = false, })
    load_with(env, function(path)
        if is_feature(path, "store") then error("simulated error loading store.lua") end
        return real_dofile(path)
    end)
    eq("QM30 store.lua fails: logged", qm_count_logs(env, "store disabled", "simulated error loading store.lua"), 1)
    eq("QM30 store.lua fails: no store", Quartermaster.store, nil)
    eq("QM30 store.lua fails: no store patch", env.count_patches(), 0)
    eq("QM30 store.lua fails: the load line", env.logs[#env.logs], "[Quartermaster] loaded (v0.2.0): tablet, organize; disabled: store.")
    local W = qm_world(env)
    qm_think(env)
    eq("QM30 store.lua fails: the tablet works",
        qm_row_text(Quartermaster.tablet.get_views()[W.tablet.ID], "revolver", "qm_total"), "7")

    env = new_env({ multiplayer = false, })
    load_with(env, function(path)
        if is_feature(path, "tablet") then error("simulated error loading tablet.lua") end
        return real_dofile(path)
    end)
    eq("QM30 tablet.lua fails: logged", qm_count_logs(env, "tablet disabled", "simulated error loading tablet.lua"), 1)
    eq("QM30 tablet.lua fails: the store works", Quartermaster.store.is_active(), true)
    eq("QM30 tablet.lua fails: no tablet think hook", env.hooks.think["Quartermaster.tablet"], nil)
    eq("QM30 tablet.lua fails: the load line", env.logs[#env.logs], "[Quartermaster] loaded (v0.2.0): store, organize; disabled: tablet.")

    env = new_env({ multiplayer = false, })
    load_with(env, function(path)
        local feature = real_dofile(path)
        if is_feature(path, "store") then
            feature.install = function() error("simulated store install failure") end
        end
        return feature
    end)
    eq("QM30 store install throws: logged", qm_count_logs(env, "store disabled", "simulated store install failure"), 1)
    eq("QM30 store install throws: no store roundEnd hook", env.hooks.roundEnd["Quartermaster.roundEnd"], nil)
    eq("QM30 store install throws: the tablet on", Quartermaster.tablet.is_active(), true)
    eq("QM30 store install throws: the load line", env.logs[#env.logs],
        "[Quartermaster] loaded (v0.2.0): tablet, organize; disabled: store.")

    env = new_env({ multiplayer = false, })
    env.load_mod()
    eq("QM30 every feature loads: the plain load line", env.logs[#env.logs], "[Quartermaster] loaded (v0.2.0).")

    -- Organize's file fails to load, or its install throws (finding 28): logged, the others work, the line names it.
    env = new_env({ multiplayer = false, })
    load_with(env, function(path)
        if is_feature(path, "organize") then error("simulated error loading organize.lua") end
        return real_dofile(path)
    end)
    eq("QM30 organize.lua fails: logged", qm_count_logs(env, "organize disabled", "simulated error loading organize.lua"),
        1)
    eq("QM30 organize.lua fails: no organize think hook", env.hooks.think["Quartermaster.organize"], nil)
    eq("QM30 organize.lua fails: the store and the tablet on", tostring(Quartermaster.store.is_active()) .. "/"
        .. tostring(Quartermaster.tablet.is_active()), "true/true")
    eq("QM30 organize.lua fails: the load line", env.logs[#env.logs],
        "[Quartermaster] loaded (v0.2.0): store, tablet; disabled: organize.")
    env = new_env({ multiplayer = false, })
    load_with(env, function(path)
        local feature = real_dofile(path)
        if is_feature(path, "organize") then
            feature.install = function() error("simulated organize install failure") end
        end
        return feature
    end)
    eq("QM30 organize install throws: logged", qm_count_logs(env, "organize disabled",
        "simulated organize install failure"), 1)
    eq("QM30 organize install throws: the load line", env.logs[#env.logs],
        "[Quartermaster] loaded (v0.2.0): store, tablet; disabled: organize.")
    -- Only organize loads: still a load line.
    env = new_env({ multiplayer = false, })
    load_with(env, function(path)
        if is_feature(path, "store") or is_feature(path, "tablet") then error("simulated error", 0) end
        return real_dofile(path)
    end)
    eq("QM30 organize only: the load line", env.logs[#env.logs],
        "[Quartermaster] loaded (v0.2.0): organize; disabled: store, tablet.")
end)

run_test("QM31 a new list width builds the rows again at that width; a zero width uses the window's", function()
    local env = new_env({ multiplayer = false, })
    env.load_mod()
    local W = qm_world(env)
    qm_think(env)
    local view = Quartermaster.tablet.get_views()[W.tablet.ID]
    qm_find(view.list.Content, "qm_row:revolver").OnClicked()
    local old_button = qm_find(view.list.Content, "qm_row:revolver")
    local created = env.gui_created
    view.list.Content.Rect = { Width = 300, Height = 400, }
    view.search.Text = " " -- a redraw, with every row matching
    qm_think(env)
    local button = qm_find(view.list.Content, "qm_row:revolver")
    check("QM31 rows built again", button ~= nil and button ~= old_button and env.gui_created > created)
    eq("QM31 at the new width", button and button.RectTransform.NonScaledSize.X, 300)
    eq("QM31 every row", qm_row_pids(view), QM_ALL_ROWS)
    eq("QM31 still expanded", #qm_holder_texts(view, "revolver"), 3)
    eq("QM31 the old rows are gone", old_button.Parent, nil)
    view.list.Content.Rect = { Width = 0, Height = 400, }
    view.search.Text = ""
    qm_think(env)
    button = qm_find(view.list.Content, "qm_row:revolver")
    eq("QM31 zero width: the window's", button and button.RectTransform.NonScaledSize.X,
        math.floor(W.frame.Rect.Width * 0.8))
    eq("QM31 zero width: every row", qm_row_pids(view), QM_ALL_ROWS)
end)

run_test("QM32 a keyboard, window patch or campaign check that throws is logged once and fails safe", function()
    local env = new_env({ multiplayer = false, })
    env.load_mod()
    local W = qm_world(env)
    W.put_away(W.captain)
    env.settings.HotkeyEnabled.Value = true
    -- The keyboard check throws: a press is taken as typing.
    GUI.KeyboardDispatcher = setmetatable({}, { __index = function() error("no keyboard dispatcher") end, })
    qm_press(env)
    qm_press(env)
    eq("QM32 keyboard check throws: nothing opens", qm_hotkey_open(), false)
    eq("QM32 keyboard check throws: logged once", qm_count_logs(env, "KeyboardDispatcher", "no keyboard dispatcher"), 1)
    GUI.KeyboardDispatcher = { Subscriber = nil, }
    -- The window patch fails: nothing opens.
    env.fail_patch = "AddToGUIUpdateList"
    qm_press(env)
    qm_press(env)
    eq("QM32 window patch fails: nothing opens", qm_hotkey_open(), false)
    eq("QM32 window patch fails: logged once", qm_count_logs(env, "Hook.Patch(GameScreen.AddToGUIUpdateList)"), 1)
    env.fail_patch = nil
    qm_press(env)
    eq("QM32 opens once the patch works", qm_hotkey_open(), true)
    -- The campaign check throws: the window is taken as not covered, so it shows and counts.
    setmetatable(Game.GameSession, { __index = function(_, k)
        if k == "Campaign" then error("campaign unreadable") end
    end, })
    local scans = W.sub_scans
    qm_think(env)
    qm_think(env)
    local view = Quartermaster.tablet.get_hotkey_view()
    check("QM32 campaign check throws: drawn", qm_shown(env, view.frame))
    check("QM32 campaign check throws: counting", W.sub_scans > scans)
    eq("QM32 campaign check throws: logged once", qm_count_logs(env, "Campaign", "campaign unreadable"), 1)
    setmetatable(Game.GameSession, nil)
end)

run_test("QM33 the tablet's XML: identifier, the window the game shows while held, the fabricator recipe, no price", function()
    local f = assert(io.open(mod_dir .. "/Items/quartermastertablet.xml", "rb"))
    local xml = f:read("*a"):gsub("<!%-%-.-%-%->", "")
    f:close()
    local env = new_env({ multiplayer = false, })
    env.load_mod()
    local tablet = Quartermaster.tablet
    eq("QM33 the identifier the window looks for", xml:match('<Item%s[^>]-identifier="([^"]+)"'), tablet.TABLET_ID)
    local comp_attrs, comp_body = xml:match("<ItemComponent%s+([^>]-)>(.-)</ItemComponent>")
    eq("QM33 drawn while held", comp_attrs and comp_attrs:match('drawhudwhenequipped="([^"]+)"'), "true")
    local frame_attrs = comp_body and comp_body:match("<GuiFrame%s+([^>]-)/>") or ""
    eq("QM33 the window's size", frame_attrs:match('relativesize="([^"]+)"'),
        tablet.WINDOW_SIZE[1] .. "," .. tablet.WINDOW_SIZE[2])
    eq("QM33 the item-window style", frame_attrs:match('style="([^"]+)"'), "ItemUI")
    eq("QM33 centred", frame_attrs:match('anchor="([^"]+)"'), "Center")
    check("QM33 held in a hand", (xml:match('<Holdable%s[^>]-slots="([^"]+)"') or ""):find("RightHand", 1, true) ~= nil)
    local fab_attrs, fab_body = xml:match("<Fabricate%s+([^>]-)>(.-)</Fabricate>")
    eq("QM33 made at the fabricator", fab_attrs and fab_attrs:match('suitablefabricators="([^"]+)"'), "fabricator")
    eq("QM33 no recipe needed", fab_attrs and fab_attrs:lower():find("requiresrecipe", 1, true), nil)
    local items, skills = {}, {}
    for id in (fab_body or ""):gmatch('<RequiredItem%s+identifier="([^"]+)"') do items[#items + 1] = id end
    for id, level in (fab_body or ""):gmatch('<RequiredSkill%s+identifier="([^"]+)"%s+level="([^"]+)"') do
        skills[#skills + 1] = id .. "=" .. level
    end
    -- A: built from a Handheld Itemfinder (assistant_talent_items.xml:61) and an FPGA circuit, the skills as before.
    eq("QM33 the recipe", table.concat(items, ","), "handhelditemfinder,fpgacircuit")
    eq("QM33 the skills", table.concat(skills, ","), "mechanical=20,electrical=20")
    eq("QM33 no Price, so no store sells it", xml:find("<Price", 1, true), nil)
    local tf = assert(io.open(mod_dir .. "/Texts/English.xml", "rb"))
    local english = tf:read("*a"):gsub("<!%-%-.-%-%->", "")
    tf:close()
    eq("QM33 the failed-count text", english:match("<quartermaster%.failed>([^<]+)</quartermaster%.failed>"),
        "Could not count the items. See the console (F3).")
    eq("QM33 the partial-count text", english:match("<quartermaster%.partial>([^<]+)</quartermaster%.partial>"),
        "[count] items could not be read, so totals may be short.")
end)

run_test("QM35 end-of-count work that throws ends the pass: failed text at first, else the last list; retried per interval",
    function()
    local env = new_env({ multiplayer = false, })
    env.load_mod()
    local tablet = Quartermaster.tablet
    local W = qm_world(env)
    local real_step = tablet.manifest.finish_step
    local calls = 0
    tablet.manifest.finish_step = function()
        calls = calls + 1
        error("simulated finish failure")
    end
    qm_think(env)
    local view = tablet.get_views()[W.tablet.ID]
    check("QM35 first count: says the count failed", qm_find(view.list.Content, "qm_failed") ~= nil)
    eq("QM35 the error logged once", qm_count_logs(env, "simulated finish failure"), 1)
    local first = calls
    for _ = 1, 5 do qm_frame(env) end
    eq("QM35 not retried every frame", calls, first)
    env.advance(env.now + tablet.REFRESH_INTERVAL)
    qm_think(env)
    eq("QM35 retried after the interval", calls, first + 1)
    tablet.manifest.finish_step = real_step
    env.advance(env.now + tablet.REFRESH_INTERVAL)
    qm_think(env)
    eq("QM35 rows once it works", qm_row_text(view, "revolver", "qm_total"), "7")

    -- With a list on screen: the list stays, the search still filters, and a new count starts an interval later.
    tablet.manifest.finish_step = function()
        calls = calls + 1
        error("simulated finish failure")
    end
    W.revolver(1, { hull = W.hulls.cargo, })
    env.advance(env.now + tablet.REFRESH_INTERVAL)
    qm_think(env)
    eq("QM35 the last list stays", qm_row_text(view, "revolver", "qm_total"), "7")
    view.search.Text = "rev"
    qm_frame(env)
    eq("QM35 the search still filters", qm_row_pids(view), "revolver,revolverround")
    env.advance(env.now + tablet.REFRESH_INTERVAL)
    qm_frame(env)
    check("QM35 a new count starts", tablet.is_scanning())
    tablet.manifest.finish_step = real_step
    qm_think(env)
    eq("QM35 then the new totals", qm_row_text(view, "revolver", "qm_total"), "8")
end)

run_test("QM36 a redraw that throws part way is finished in later frames", function()
    local env = new_env({ multiplayer = false, })
    env.load_mod()
    local W = qm_world(env)
    local real_button = GUI.Button
    local thrown = false
    -- Throws once, building the first row's button (a row is a ListBoxElement button).
    GUI.Button = function(rt, label, align, style)
        if not thrown and style == "ListBoxElement" then
            thrown = true
            error("simulated GUI failure")
        end
        return real_button(rt, label, align, style)
    end
    qm_think(env)
    for _ = 1, 3 do qm_frame(env) end
    GUI.Button = real_button
    check("QM36 the button threw", thrown)
    local view = Quartermaster.tablet.get_views()[W.tablet.ID]
    eq("QM36 the rows appear", qm_row_pids(view), QM_ALL_ROWS)
end)

-- Makes reading it.Removed (the first thing the scan reads of an item) throw.
local function qm_unreadable(it)
    local mt = getmetatable(it)
    local base = mt.__index
    it.Removed = nil
    mt.__index = function(t, key)
        if key == "Removed" then error("simulated unreadable item") end
        return base(t, key)
    end
end

run_test("QM37 the partial note follows the skipped count even when the rows stay the same", function()
    local env = new_env({ multiplayer = false, })
    env.load_mod()
    local W = qm_world(env)
    qm_think(env)
    local view = Quartermaster.tablet.get_views()[W.tablet.ID]
    eq("QM37 no note at first", qm_find(view.list.Content, "qm_partial"), nil)
    -- A hidden knife: left out of the rows whether it can be read or not.
    qm_unreadable(W.item(W.P.knife, { { _clr_type = QM_COMP .. "MeleeWeapon",
        _clr_bases = { [QM_COMP .. "Holdable"] = true, [QM_COMP .. "Pickable"] = true, }, }, },
        { hidden = true, hull = W.hulls.cargo, }))
    env.advance(env.now + Quartermaster.tablet.REFRESH_INTERVAL)
    qm_think(env)
    local note = qm_find(view.list.Content, "qm_partial")
    eq("QM37 the note appears", note and note.Text.SanitizedValue, "1 items could not be read, so totals may be short.")
    eq("QM37 the rows the same", qm_row_pids(view), QM_ALL_ROWS)
end)

run_test("QM38 an unreadable item in a crewmate's inventory (also on the sub's list) is reported once", function()
    local env = new_env({ multiplayer = false, })
    env.load_mod()
    local W = qm_world(env)
    local held = W.revolver(2)
    W.give(W.security, held)
    qm_unreadable(held)
    qm_think(env)
    local view = Quartermaster.tablet.get_views()[W.tablet.ID]
    local note = qm_find(view.list.Content, "qm_partial")
    eq("QM38 counted once", note and note.Text.SanitizedValue, "1 items could not be read, so totals may be short.")
end)

run_test("QM39 a row or holder line that always fails to build leaves nothing behind in the list", function()
    local env = new_env({ multiplayer = false, })
    env.load_mod()
    local W = qm_world(env)
    local real_group, real_block = GUI.LayoutGroup, GUI.TextBlock
    -- Every row fails after its button is made.
    local real_button = GUI.Button
    local built = 0
    GUI.Button = function(rt, label, align, style)
        if style == "ListBoxElement" then
            built = built + 1
            GUI.LayoutGroup = function() error("simulated GUI failure") end
        else
            GUI.LayoutGroup = real_group
        end
        return real_button(rt, label, align, style)
    end
    qm_think(env)
    for _ = 1, 10 do qm_frame(env) end
    local view = Quartermaster.tablet.get_views()[W.tablet.ID]
    check("QM39 the row was retried", built > 5)
    check("QM39 no half-built rows pile up", #view.list.Content._children <= 1)
    -- The same for a holder line.
    GUI.Button = real_button
    GUI.LayoutGroup = real_group
    qm_frame(env)
    eq("QM39 the rows appear once building works", qm_row_pids(view), QM_ALL_ROWS)
    local children = #view.list.Content._children
    GUI.TextBlock = function() error("simulated GUI failure") end
    qm_find(view.list.Content, "qm_row:revolver").OnClicked()
    for _ = 1, 10 do qm_frame(env) end
    eq("QM39 no half-built holder lines pile up", #view.list.Content._children, children)
    GUI.TextBlock = real_block
end)

run_test("QM40 doors, hatches and duct blocks are part of the sub, not stock (Door derives from Pickable)", function()
    local env = new_env({ multiplayer = false, })
    env.load_mod()
    local W = qm_world(env)
    for _, id in ipairs({ "door", "hatchwbuttons", "ductblock", }) do
        local p = env.new_prefab(id, 100)
        p.Name = RawLString(id)
        W.item(p, { { _clr_type = QM_COMP .. "Door",
            _clr_bases = { [QM_COMP .. "Pickable"] = true, }, }, }, { hull = W.hulls.cargo, })
    end
    qm_think(env)
    local view = Quartermaster.tablet.get_views()[W.tablet.ID]
    eq("QM40 only the stock is listed", qm_row_pids(view), QM_ALL_ROWS)
end)

-- Category buttons ---------------------------------------------------------------------------------

local QM_CAT_ORDER = { "All", "Machine", "Medical", "Weapon", "Diving", "Equipment", "Fuel", "Electrical", "Material",
    "Alien", "Misc", }

local function qm_cat(view, name)
    return qm_find(view.category_column, "qm_cat:" .. name)
end

-- The names of the category buttons that are enabled, and of the selected one(s), in the column's order.
local function qm_cat_states(view)
    local enabled, selected = {}, {}
    for _, name in ipairs(QM_CAT_ORDER) do
        local button = qm_cat(view, name)
        if button.Enabled then enabled[#enabled + 1] = name end
        if button.Selected then selected[#selected + 1] = name end
    end
    return table.concat(enabled, ","), table.concat(selected, ",")
end

-- Clicks a category button and runs one frame (the redraw follows in the think hook).
local function qm_click_cat(env, view, name)
    eq("QM category click returns true (" .. name .. ")", qm_cat(view, name).OnClicked(), true)
    qm_frame(env)
end

local QM_WEAPON_ROWS = "divingknife,revolver,revolverround,smgmagazine"
local QM_EQUIPMENT_ROWS = "quartermastertablet,toolbox,weldingtool"

run_test("QM41 categories: a prefab's flags read as numbers, two flags both count, none or Wrecked only under All", function()
    local manifest = load_manifest_pure()
    local function names(set)
        local out = {}
        for _, c in ipairs(manifest.CATEGORIES) do
            if set[c.flag] then out[#out + 1] = c.name end
        end
        return table.concat(out, ",")
    end
    local order = {}
    for _, c in ipairs(manifest.CATEGORIES) do order[#order + 1] = c.name end
    eq("QM41 the store's order after All", "All," .. table.concat(order, ","), table.concat(QM_CAT_ORDER, ","))
    for _, c in ipairs(manifest.CATEGORIES) do
        eq("QM41 flag of " .. c.name .. " (MapEntityCategory.cs)", c.flag, QM_CAT[c.name])
    end
    -- Real combinations from the vanilla XML: a diving mask is Diving,Equipment; Equipment,Medical,Weapon.
    eq("QM41 Diving|Equipment", names(manifest.category_set(QM_CAT.Diving + QM_CAT.Equipment)), "Diving,Equipment")
    eq("QM41 Equipment|Weapon", names(manifest.category_set(80)), "Weapon,Equipment")
    eq("QM41 Equipment|Medical|Weapon", names(manifest.category_set(0x8 + 0x10 + 0x40)), "Medical,Weapon,Equipment")
    eq("QM41 Misc, the highest flag", names(manifest.category_set(QM_CAT.Misc)), "Misc")
    eq("QM41 None", names(manifest.category_set(0)), "")
    eq("QM41 Wrecked only: no button", names(manifest.category_set(QM_CAT.Wrecked)), "")
    eq("QM41 Wrecked|Alien", names(manifest.category_set(QM_CAT.Wrecked + QM_CAT.Alien)), "Alien")
    local ok = pcall(manifest.category_set, "Weapon")
    eq("QM41 a category that is not a number raises", ok, false)

    local loose = { key = "h:1", kind = "loose", name = "", room = "Cargo bay", }
    local function rec(pid, cats)
        return { pid = pid, name = pid, quality = 0, categories = manifest.category_set(cats), holder = loose, }
    end
    local job = manifest.new_finish({ rec("divingmask", QM_CAT.Diving + QM_CAT.Equipment), rec("divingmask", 96),
        rec("revolver", QM_CAT.Weapon), rec("thing", 0), { pid = "old", name = "old", holder = loose, }, })
    while not job.done do manifest.finish_step(job, math.huge) end
    eq("QM41 rows (one per type)", #job.rows, 4)
    eq("QM41 rows per category: a type with two counts under both, once each", job.category_rows[QM_CAT.Diving], 1)
    eq("QM41 rows per category: Equipment", job.category_rows[QM_CAT.Equipment], 1)
    eq("QM41 rows per category: Weapon", job.category_rows[QM_CAT.Weapon], 1)
    eq("QM41 rows per category: nothing else", job.category_rows[QM_CAT.Misc], nil)
    local by_pid = {}
    for _, row in ipairs(job.rows) do by_pid[row.pid] = row end
    eq("QM41 a type with two categories under the first", manifest.matches_category(by_pid.divingmask, QM_CAT.Diving), true)
    eq("QM41 and under the second", manifest.matches_category(by_pid.divingmask, QM_CAT.Equipment), true)
    eq("QM41 not under another", manifest.matches_category(by_pid.divingmask, QM_CAT.Weapon), false)
    eq("QM41 a type with none: not under a category", manifest.matches_category(by_pid.thing, QM_CAT.Misc), false)
    eq("QM41 a record without categories: not under a category", manifest.matches_category(by_pid.old, QM_CAT.Misc), false)
    eq("QM41 every row under All", manifest.matches_category(by_pid.thing, nil), true)
end)

run_test("QM42 category buttons: the store's styles, order and tooltips; a category lists its types; again or All shows all",
    function()
    local env = new_env({ multiplayer = false, })
    env.localized_table["MapEntityCategory.Weapon"] = "Weapons (from the game)"
    env.load_mod()
    local W = qm_world(env)
    -- A diving mask is Diving and Equipment; a thing with no category and a wrecked one show only under All.
    W.item(W.prefab("divingmask", "Diving Mask", QM_CAT.Diving + QM_CAT.Equipment), { { _clr_type = QM_COMP .. "Wearable",
        _clr_bases = { [QM_COMP .. "Pickable"] = true, }, }, }, { hull = W.hulls.cargo, })
    W.item(W.prefab("oddity", "Oddity", 0), { { _clr_type = QM_COMP .. "Pickable", }, }, { hull = W.hulls.cargo, })
    W.item(W.prefab("wreckeditem", "Wrecked Thing", QM_CAT.Wrecked), { { _clr_type = QM_COMP .. "Pickable", }, },
        { hull = W.hulls.cargo, })
    qm_think(env)
    local view = Quartermaster.tablet.get_views()[W.tablet.ID]
    local column = view.category_column
    local got, styles = {}, {}
    for _, c in ipairs(column._children) do
        got[#got + 1] = c.UserData
        styles[#styles + 1] = c.Style
    end
    local want, want_styles = {}, {}
    for _, name in ipairs(QM_CAT_ORDER) do
        want[#want + 1] = "qm_cat:" .. name
        want_styles[#want_styles + 1] = "CategoryButton." .. name
    end
    eq("QM42 eleven buttons in the store's order", table.concat(got, ","), table.concat(want, ","))
    eq("QM42 the store's button styles", table.concat(styles, ","), table.concat(want_styles, ","))
    eq("QM42 a tooltip from the game's text", qm_cat(view, "Weapon").ToolTip.SanitizedValue, "Weapons (from the game)")
    eq("QM42 a tooltip whose text is missing falls back to the name", qm_cat(view, "Machine").ToolTip.SanitizedValue,
        "Machine")
    local list = view.list
    check("QM42 the column is left of the list, in one row with it",
        column.Parent ~= nil and column.Parent == list.Parent and column.Parent._children[1] == column
        and column.Parent.IsHorizontal == true)
    local all_rows = "andcomponent,circuitbox,divingknife,divingmask,oddity,quartermastertablet,revolver,revolverround,"
        .. "smgmagazine,toolbox,weldingtool,wire,wreckeditem"
    eq("QM42 All at first", qm_row_pids(view), all_rows)
    local _, selected = qm_cat_states(view)
    eq("QM42 All highlighted at first", selected, "All")

    qm_click_cat(env, view, "Weapon")
    eq("QM42 Weapon lists the weapons", qm_row_pids(view), QM_WEAPON_ROWS)
    _, selected = qm_cat_states(view)
    eq("QM42 Weapon highlighted", selected, "Weapon")
    qm_click_cat(env, view, "Equipment")
    eq("QM42 Equipment: the diving mask is listed under both of its categories", qm_row_pids(view),
        "divingmask,quartermastertablet,toolbox,weldingtool")
    qm_click_cat(env, view, "Diving")
    eq("QM42 Diving: the diving mask", qm_row_pids(view), "divingmask")
    qm_click_cat(env, view, "Diving")
    eq("QM42 the selected button again shows everything", qm_row_pids(view), all_rows)
    _, selected = qm_cat_states(view)
    eq("QM42 and highlights All", selected, "All")
    qm_click_cat(env, view, "Electrical")
    eq("QM42 Electrical", qm_row_pids(view), "andcomponent,circuitbox,wire")
    qm_click_cat(env, view, "All")
    eq("QM42 All shows everything", qm_row_pids(view), all_rows)
    _, selected = qm_cat_states(view)
    eq("QM42 All highlighted again", selected, "All")
    eq("QM42 no error logged", #env.logs, 2)
end)

run_test("QM43 picking a category clears the search; typing clears the category; clearing the box from code keeps the pick",
    function()
    local env = new_env({ multiplayer = false, })
    env.load_mod()
    local W = qm_world(env)
    qm_think(env)
    local view = Quartermaster.tablet.get_views()[W.tablet.ID]
    view.search.Text = "rev"
    qm_frame(env)
    eq("QM43 the search", qm_row_pids(view), "revolver,revolverround")
    qm_click_cat(env, view, "Equipment")
    eq("QM43 picking a category clears the search box", view.search.Text, "")
    qm_frame(env)
    qm_frame(env)
    local _, selected = qm_cat_states(view)
    eq("QM43 the cleared box does not undo the pick", selected, "Equipment")
    eq("QM43 the category's rows", qm_row_pids(view), QM_EQUIPMENT_ROWS)
    -- Typing searches everything: the knife is a weapon, not equipment.
    view.search.Text = "kn"
    qm_frame(env)
    _, selected = qm_cat_states(view)
    eq("QM43 typing clears the category", selected, "All")
    eq("QM43 the search covers everything", qm_row_pids(view), "divingknife")
    -- All does not clear the search (the store clears it only for a category).
    qm_click_cat(env, view, "All")
    eq("QM43 All keeps the search text", view.search.Text, "kn")
    eq("QM43 All keeps the search", qm_row_pids(view), "divingknife")
    -- Deleting the search text is typing too.
    qm_click_cat(env, view, "Weapon")
    view.search.Text = "x"
    qm_frame(env)
    view.search.Text = ""
    qm_frame(env)
    _, selected = qm_cat_states(view)
    eq("QM43 typing then clearing leaves All", selected, "All")
    eq("QM43 every row", qm_row_pids(view), QM_ALL_ROWS)
end)

run_test("QM44 an empty category's button is disabled, kept current; the selected one stays clickable and says nothing found",
    function()
    local env = new_env({ multiplayer = false, })
    env.load_mod()
    local W = qm_world(env)
    local tablet = Quartermaster.tablet
    qm_frame(env)
    local view = tablet.get_views()[W.tablet.ID]
    local enabled = qm_cat_states(view)
    eq("QM44 while counting, nothing is listed: every category disabled", enabled, "All")
    while tablet.is_scanning() do qm_frame(env) end
    qm_frame(env)
    enabled = qm_cat_states(view)
    eq("QM44 the categories with rows", enabled, "All,Weapon,Equipment,Electrical")
    -- A fuel rod is added to the sub: Fuel comes on with the next count.
    local fuel = W.item(W.prefab("fuelrod", "Fuel Rod", QM_CAT.Fuel), { { _clr_type = QM_COMP .. "Pickable", }, },
        { hull = W.hulls.engine, })
    env.advance(env.now + tablet.REFRESH_INTERVAL)
    qm_think(env)
    enabled = qm_cat_states(view)
    eq("QM44 Fuel enabled once a fuel rod is listed", enabled, "All,Weapon,Equipment,Fuel,Electrical")
    qm_click_cat(env, view, "Fuel")
    eq("QM44 Fuel lists the rod", qm_row_pids(view), "fuelrod")
    -- The rod is used up while Fuel is selected.
    fuel.Removed = true
    env.advance(env.now + tablet.REFRESH_INTERVAL)
    qm_think(env)
    local selected
    enabled, selected = qm_cat_states(view)
    eq("QM44 the selected category stays clickable when it empties", enabled, "All,Weapon,Equipment,Fuel,Electrical")
    eq("QM44 and stays selected", selected, "Fuel")
    check("QM44 the list says nothing found", qm_find(view.list.Content, "qm_empty") ~= nil)
    eq("QM44 no row", qm_row_pids(view), "")
    qm_click_cat(env, view, "All")
    enabled = qm_cat_states(view)
    eq("QM44 once another is picked the empty one is disabled", enabled, "All,Weapon,Equipment,Electrical")
    eq("QM44 every row again", qm_row_pids(view), QM_ALL_ROWS)
end)

run_test("QM45 a change of category (a category, or All by clicking the selected one again) scrolls to the top and keeps "
    .. "expanded rows; All clicked while All shows does not scroll", function()
    local env = new_env({ multiplayer = false, })
    env.load_mod()
    local W = qm_world(env)
    qm_think(env)
    local view = Quartermaster.tablet.get_views()[W.tablet.ID]
    qm_find(view.list.Content, "qm_row:revolver").OnClicked()
    view.list.BarScroll = 0.6
    qm_click_cat(env, view, "Weapon")
    eq("QM45 scrolled to the top", view.list.BarScroll, 0)
    eq("QM45 the expanded row stays expanded", #qm_holder_texts(view, "revolver"), 3)
    view.list.BarScroll = 0.4
    qm_click_cat(env, view, "Weapon")
    eq("QM45 back to All: a change, so to the top", view.list.BarScroll, 0)
    eq("QM45 still expanded", #qm_holder_texts(view, "revolver"), 3)
    view.list.BarScroll = 0.5
    qm_click_cat(env, view, "All")
    eq("QM45 All while All shows: no change, the scroll stays", view.list.BarScroll, 0.5)
end)

run_test("QM46 the category filter goes through the budgeted walk; a type's category is read once; one that throws is "
    .. "logged once and listed under All", function()
    local env = new_env({ multiplayer = false, })
    env.load_mod()
    local tablet = Quartermaster.tablet
    local W = qm_world(env)
    -- Reads of the revolver's Category, and a prefab whose Category getter throws.
    local reads = 0
    local revolver = W.P.revolver
    local cat = rawget(revolver, "Category")
    revolver.Category = nil
    setmetatable(revolver, { __index = function(_, key)
        if key == "Category" then reads = reads + 1 return cat end
        return nil
    end, })
    local broken = W.prefab("brokenthing", "Broken Thing")
    broken.Category = nil
    setmetatable(broken, { __index = function(_, key)
        if key == "Category" then error("simulated category failure") end
        return nil
    end, })
    W.item(broken, { { _clr_type = QM_COMP .. "Pickable", }, }, { hull = W.hulls.cargo, })
    W.item(broken, { { _clr_type = QM_COMP .. "Pickable", }, }, { hull = W.hulls.cargo, })
    qm_think(env)
    qm_frame(env)
    env.advance(env.now + tablet.REFRESH_INTERVAL)
    qm_think(env)
    qm_frame(env)
    eq("QM46 two passes read the revolver's category once", reads, 1)
    local view = tablet.get_views()[W.tablet.ID]
    eq("QM46 the item whose category throws is still listed", qm_row_text(view, "brokenthing", "qm_total"), "2")
    local errors = {}
    for _, line in ipairs(env.logs) do
        if line:find("tablet error", 1, true) then errors[#errors + 1] = line end
    end
    eq("QM46 logged once", #errors, 1)
    check("QM46 with its context", (errors[1] or ""):find("Manifest.category", 1, true) ~= nil, errors[1])
    qm_click_cat(env, view, "Misc")
    eq("QM46 and not under a category", qm_row_pids(view), "")
    qm_click_cat(env, view, "All")
    check("QM46 but under All", qm_row_pids(view):find("brokenthing", 1, true) ~= nil)

    -- A category change redraws through the walk: at most WALK_PER_FRAME rows tested a frame, none in the click.
    tablet.WALK_PER_FRAME = 3
    local real_cat = tablet.manifest.matches_category
    local tested = 0
    tablet.manifest.matches_category = function(...)
        tested = tested + 1
        return real_cat(...)
    end
    qm_cat(view, "Weapon").OnClicked()
    eq("QM46 the click itself tests no row", tested, 0)
    local frames, most = 0, 0
    repeat
        tested = 0
        qm_frame(env)
        frames = frames + 1
        if tested > most then most = tested end
    until not view.dirty or frames > 100
    tablet.manifest.matches_category = real_cat
    eq("QM46 no frame tests more rows than the walk budget", most, 3)
    check("QM46 so the redraw spans frames", frames > 1, tostring(frames))
    eq("QM46 the weapons", qm_row_pids(view), QM_WEAPON_ROWS)
end)

run_test("QM47 all eleven category buttons fit the window at 1280x720, 1920x1080 and 2560x1440, square", function()
    for _, res in ipairs({ { 1280, 720, }, { 1920, 1080, }, { 2560, 1440, }, }) do
        local label = "QM47 " .. res[1] .. "x" .. res[2]
        local env = new_env({ multiplayer = false, })
        env.canvas.NonScaledSize = { X = res[1], Y = res[2], }
        env.load_mod()
        local W = qm_world(env)
        W.put_away(W.captain)
        env.settings.HotkeyEnabled.Value = true
        qm_press(env)
        qm_think(env)
        local view = Quartermaster.tablet.get_hotkey_view()
        local frame, column = view.frame, view.category_column
        eq(label .. " the window's height", frame.Rect.Height, math.floor(res[2] * 0.55))
        local total, side = 0, nil
        for i, c in ipairs(column._children) do
            local size = c.RectTransform.NonScaledSize
            eq(label .. " button " .. i .. " is square", size.X, size.Y)
            side = side or size.X
            eq(label .. " button " .. i .. " the same size", size.X, side)
            total = total + size.Y
        end
        eq(label .. " eleven buttons", #column._children, 11)
        total = total + Quartermaster.tablet.CATEGORY_SPACING * 10
        check(label .. " they fit the column's height", total <= column.Rect.Height,
            total .. " > " .. column.Rect.Height)
        check(label .. " and its width", side <= column.Rect.Width, side .. " > " .. column.Rect.Width)
        check(label .. " the column fits the window", column.Rect.Height <= frame.Rect.Height
            and column.Rect.Width < frame.Rect.Width)
        check(label .. " big enough to see the icon", side >= 20, tostring(side))
    end
    -- A new size (the list's width changes with the window) sizes the buttons again.
    local env = new_env({ multiplayer = false, })
    env.load_mod()
    local W = qm_world(env)
    qm_think(env)
    local view = Quartermaster.tablet.get_views()[W.tablet.ID]
    view.category_column.Rect = { Width = 40, Height = 200, }
    view.list.Content.Rect = { Width = 300, Height = 200, }
    view.search.Text = " " -- a redraw, which finds the new width
    qm_frame(env)
    local size = qm_cat(view, "Misc").RectTransform.NonScaledSize
    eq("QM47 a new size: buttons sized again to fit the column", size.X .. "x" .. size.Y, "16x16")
    -- Only the column's height changes (the list keeps its width), with nothing to redraw: sized again too.
    view.category_column.Rect = { Width = 40, Height = 400, }
    qm_frame(env)
    size = qm_cat(view, "Misc").RectTransform.NonScaledSize
    eq("QM47 a new column height alone: buttons sized again", size.X .. "x" .. size.Y, "34x34")
end)

-- Condition states and cut text --------------------------------------------------------------------

-- The items of a prefab on the mockup ship, in the order they were made.
local function qm_items_of(W, prefab)
    local out = {}
    for _, it in ipairs(W.sub_items) do
        if it.Prefab == prefab then out[#out + 1] = it end
    end
    return out
end

local function qm_set_condition(it, pct)
    it.ConditionPercentage, it.Condition = pct, pct
end

local function qm_refresh(env)
    env.advance(env.now + Quartermaster.tablet.REFRESH_INTERVAL)
    qm_think(env)
end

local QM_QNAMES = { [0] = "Normal", [1] = "Good", [2] = "Excellent", [3] = "Masterwork", }

run_test("QM48 condition states: empty at 0, low up to 25, partial below full (99.5 and up is full); genes get none; "
    .. "a condition that cannot be read is logged once and the copy counts as full", function()
    local manifest = load_manifest_pure()
    local cases = { { 0, "empty", }, { -1, "empty", }, { 0.01, "low", }, { 25, "low", }, { 25.01, "partial", },
        { 50, "partial", }, { 99.49, "partial", }, { 99.5, nil, }, { 100, nil, }, }
    for _, c in ipairs(cases) do
        eq("QM48 " .. tostring(c[1]) .. "%", manifest.condition_state(c[1]), c[2])
    end
    eq("QM48 not a number: full", manifest.condition_state("50"), nil)
    eq("QM48 nil: full", manifest.condition_state(nil), nil)
    eq("QM48 NaN: full", manifest.condition_state(0 / 0), nil)

    local env = new_env({ multiplayer = false, })
    env.load_mod()
    local W = qm_world(env)
    qm_genes(env, W) -- the security officer's tainted mudraptor gene is used up (condition 0)
    local gene = qm_items_of(W, W.G.mud)[1]
    qm_set_condition(gene, 10)
    local rounds = qm_items_of(W, W.P.round)
    qm_set_condition(rounds[1], 0) -- the captain's
    -- The loose knife's condition cannot be read.
    local knife = qm_items_of(W, W.P.knife)[1]
    rawset(knife, "ConditionPercentage", nil)
    local mt = getmetatable(knife)
    local index = mt.__index
    mt.__index = function(t, key)
        if key == "ConditionPercentage" then error("simulated condition failure") end
        return index(t, key)
    end
    qm_think(env)
    qm_refresh(env)
    local view = Quartermaster.tablet.get_views()[W.tablet.ID]
    eq("QM48 genetic material: no condition state", qm_row_text(view, "geneticmaterialmudraptor", "qm_split"),
        "2 Clean · 1 Tainted")
    eq("QM48 an empty round is marked", qm_row_text(view, "revolverround", "qm_split"), "1 empty")
    eq("QM48 the knife whose condition throws is listed as full", qm_row_text(view, "divingknife", "qm_split"),
        "1 Excellent")
    local errors = {}
    for _, line in ipairs(env.logs) do
        if line:find("tablet error", 1, true) then errors[#errors + 1] = line end
    end
    eq("QM48 logged once over two counts", #errors, 1)
    check("QM48 with its context", (errors[1] or ""):find("Manifest.condition", 1, true) ~= nil, errors[1])
end)

run_test("QM49 the header splits each quality by condition state (full, empty, low, partial); without quality only "
    .. "the states show; the total counts every copy", function()
    local env = new_env({ multiplayer = false, })
    env.localized_table["quartermaster.condlow"] = "low (from the game)"
    env.load_mod()
    local W = qm_world(env)
    -- Revolvers in the order made: captain M, security M and G, cabinet M, G, N, N.
    local revs = qm_items_of(W, W.P.revolver)
    qm_set_condition(revs[4], 0)
    qm_set_condition(revs[1], 60)
    qm_set_condition(revs[6], 20)
    qm_set_condition(revs[2], 99.6)
    local rounds = qm_items_of(W, W.P.round) -- the captain's, the cabinet's, the vat's (not listed)
    qm_set_condition(rounds[1], 0)
    qm_set_condition(rounds[2], 10)
    qm_think(env)
    local view = Quartermaster.tablet.get_views()[W.tablet.ID]
    eq("QM49 quality and state", qm_row_text(view, "revolver", "qm_split", true),
        "1 Masterwork · 1 Masterwork (empty) · 1 Masterwork (partial) · 2 Good · 1 Normal · 1 Normal (low (from the game))")
    eq("QM49 the total counts every copy", qm_row_text(view, "revolver", "qm_total"), "7")
    eq("QM49 without quality: only the states", qm_row_text(view, "revolverround", "qm_split", true),
        "1 empty · 1 low (from the game)")
    eq("QM49 without quality: the total", qm_row_text(view, "revolverround", "qm_total"), "2")
    eq("QM49 a full quality item: as before", qm_row_text(view, "divingknife", "qm_split"), "1 Excellent")
    eq("QM49 a full item without quality: blank", qm_row_text(view, "toolbox", "qm_split"), "")
    -- Refilled: the marks go.
    qm_set_condition(revs[4], 100)
    qm_set_condition(rounds[1], 100)
    qm_set_condition(rounds[2], 100)
    qm_refresh(env)
    eq("QM49 refilled: quality", qm_row_text(view, "revolver", "qm_split", true),
        "2 Masterwork · 1 Masterwork (partial) · 2 Good · 1 Normal · 1 Normal (low (from the game))")
    eq("QM49 refilled: no states, blank", qm_row_text(view, "revolverround", "qm_split"), "")
    -- The words ship in the mod's English text, the same as the fallbacks.
    local tf = assert(io.open(mod_dir .. "/Texts/English.xml", "rb"))
    local english = tf:read("*a")
    tf:close()
    for _, state in ipairs({ "empty", "low", "partial", }) do
        eq("QM49 the text for " .. state, english:match("<quartermaster%.cond" .. state .. ">([^<]+)</"), state)
    end
end)

run_test("QM50 holder lines split by condition state; a change of state redraws, a shot fired within a state does not",
    function()
    local env = new_env({ multiplayer = false, })
    env.load_mod()
    local W = qm_world(env)
    local revs = qm_items_of(W, W.P.revolver)
    qm_set_condition(revs[4], 0)
    qm_set_condition(revs[1], 60)
    qm_set_condition(revs[6], 20)
    local rounds = qm_items_of(W, W.P.round)
    qm_set_condition(rounds[2], 10)
    -- Three more rounds in the cabinet, one of them empty: four there, as in "4 (1 empty, 1 low)".
    local extra = {}
    for i = 1, 3 do
        local r = W.in_cabinet(W.item(W.P.round, { { _clr_type = QM_COMP .. "Pickable", }, }))
        if i == 1 then qm_set_condition(r, 0) end
        extra[i] = r
    end
    qm_think(env)
    local view = Quartermaster.tablet.get_views()[W.tablet.ID]
    qm_find(view.list.Content, "qm_row:revolver").OnClicked()
    eq("QM50 revolver holders", table.concat(qm_holder_texts(view, "revolver", true), " | "),
        "Captain = 1 Masterwork (partial) | Security officer = 1 Masterwork, 1 Good"
        .. " | Armory cabinet (Armory) = 1 Masterwork (empty), 1 Good, 1 Normal, 1 Normal (low)")
    qm_find(view.list.Content, "qm_row:revolverround").OnClicked()
    eq("QM50 round holders: the count, then the states", table.concat(qm_holder_texts(view, "revolverround"), " | "),
        "Captain = 1 | Armory cabinet (Armory) = 4 (1 empty, 1 low)")
    eq("QM50 the round header", qm_row_text(view, "revolverround", "qm_split"), "1 empty · 1 low")

    -- Shots fired within a state: nothing written, nothing built.
    local clears, created, before = view.list.Content.clear_calls, env.gui_created, qm_list_texts(view)
    qm_set_condition(revs[1], 55)
    qm_set_condition(rounds[2], 5)
    qm_set_condition(rounds[1], 99.7)
    qm_refresh(env)
    eq("QM50 within a state: the list is not rebuilt", view.list.Content.clear_calls, clears)
    eq("QM50 within a state: nothing built", env.gui_created, created)
    local after = qm_list_texts(view)
    local same = 0
    for i, t in ipairs(after) do
        if t == before[i] then same = same + 1 end
    end
    eq("QM50 within a state: no text written", same, #before)
    -- The captain's round runs out: its line and the header change.
    qm_set_condition(rounds[1], 0)
    qm_refresh(env)
    eq("QM50 a state change shows", table.concat(qm_holder_texts(view, "revolverround"), " | "),
        "Captain = 1 (1 empty) | Armory cabinet (Armory) = 4 (1 empty, 1 low)")
    eq("QM50 and the header", qm_row_text(view, "revolverround", "qm_split"), "2 empty · 1 low")
    -- Two holders swap states: the header stays, the expanded lines change.
    qm_set_condition(rounds[1], 10)
    qm_set_condition(rounds[2], 0)
    qm_refresh(env)
    eq("QM50 swapped states: the header is the same", qm_row_text(view, "revolverround", "qm_split"), "2 empty · 1 low")
    eq("QM50 swapped states: the lines follow", table.concat(qm_holder_texts(view, "revolverround"), " | "),
        "Captain = 1 (1 low) | Armory cabinet (Armory) = 4 (2 empty)")
    -- Partly used copies in an expanded line: each one more shows on the line.
    qm_set_condition(extra[2], 50)
    qm_refresh(env)
    eq("QM50 a partly used copy shows on its line", table.concat(qm_holder_texts(view, "revolverround"), " | "),
        "Captain = 1 (1 low) | Armory cabinet (Armory) = 4 (2 empty, 1 partial)")
    qm_set_condition(extra[3], 50)
    qm_refresh(env)
    eq("QM50 a second partly used copy shows on its line", table.concat(qm_holder_texts(view, "revolverround"), " | "),
        "Captain = 1 (1 low) | Armory cabinet (Armory) = 4 (2 empty, 2 partial)")
    eq("QM50 and on the header", qm_row_text(view, "revolverround", "qm_split", true), "2 empty · 1 low · 2 partial")

    -- The signatures (pure): the same states, the same signature; another state, another one.
    local manifest = load_manifest_pure()
    local loose = { key = "h:1", kind = "loose", name = "", room = "Cargo bay", }
    local function recs(a, b)
        return { { pid = "ammo", name = "Ammo", quality = 0, condition = a, holder = loose, },
            { pid = "ammo", name = "Ammo", quality = 0, condition = b, holder = loose, }, }
    end
    local function finish(records, old)
        local job = manifest.new_finish(records, QM_QNAMES, old)
        while not job.done do manifest.finish_step(job, math.huge) end
        return job
    end
    local shown = finish(recs("empty", nil)).rows
    eq("QM50 the same states: unchanged", finish(recs("empty", nil), shown).changed, false)
    eq("QM50 another state: changed", finish(recs("low", nil), shown).changed, true)
    eq("QM50 one more marked copy: changed", finish(recs("empty", "empty"), shown).changed, true)
    check("QM50 a holder line's signature covers the states",
        finish(recs("empty", nil)).rows[1].holders_sig ~= finish(recs("low", nil)).rows[1].holders_sig)
    check("QM50 a holder line's signature covers the partial count",
        finish(recs("partial", nil)).rows[1].holders_sig ~= finish(recs("partial", "partial")).rows[1].holders_sig)
end)

-- The available width of a text block, and the width of a text in it, as the window measures them.
local function qm_block_width(block)
    local pad = block.Padding
    return block.Rect.Width - pad.X - pad.Z
end

local function qm_text_width(block, s)
    return block.Font.MeasureString(RawLString(s)).X * block.TextScale
end

-- A cut text: ends in "...", starts like the full text, fits, and the next character that could be kept would
-- not (trailing spaces and bytes above 127 are dropped before the "...", so a cut never splits a character).
local function qm_check_cut(label, block, full)
    local text = block.Text.SanitizedValue
    local avail = qm_block_width(block)
    check(label .. ": ends in ...", text:sub(-3) == "...", text)
    local kept = text:sub(1, -4)
    check(label .. ": the start of the full text", full:sub(1, #kept) == kept, text)
    check(label .. ": fits its column", qm_text_width(block, text) <= avail, text .. " in " .. avail)
    local next_kept = full:find("[^%s\128-\255]", #kept + 1)
    check(label .. ": nothing more fits", next_kept ~= nil
        and qm_text_width(block, full:sub(1, next_kept) .. "...") > avail, text)
    eq(label .. ": the full text in its tooltip", block.ToolTip ~= nil and block.ToolTip.SanitizedValue or nil, full)
    eq(label .. ": hovering shows the tooltip", block.CanBeFocused, true)
    check(label .. ": no shrinking", block.AutoScaleHorizontal ~= true)
end

local function qm_check_whole(label, block, full)
    eq(label .. ": unchanged", block.Text.SanitizedValue, full)
    local tip = block.ToolTip ~= nil and block.ToolTip.SanitizedValue or ""
    eq(label .. ": no tooltip", tip, "")
    eq(label .. ": not focusable", block.CanBeFocused, false)
    check(label .. ": no shrinking", block.AutoScaleHorizontal ~= true)
end

local QM_BOX_NAME = "High-Explosive Swarm Torpedo Ammunition Box"

-- Quality Ammo Boxes H&H's swarm torpedo box (Workshop 3852992252): a Holdable with a Quality component.
local function qm_box(W, cabinet, quality, condition)
    W.P.box = W.P.box or W.prefab("swarmtorpedoammobox_explosive", QM_BOX_NAME, QM_CAT.Weapon)
    local it = W.item(W.P.box, { { _clr_type = QM_COMP .. "Holdable", _clr_bases = { [QM_COMP .. "Pickable"] = true, }, },
        { _clr_type = QM_COMP .. "Quality", }, }, { quality = quality, hull = W.hulls.armory, })
    it.Container, it._owner = cabinet, cabinet
    if condition ~= nil then qm_set_condition(it, condition) end
    return it
end

run_test("QM51 a text too long for its column is cut to the column's width with ..., the full text in a tooltip; "
    .. "a text that fits is unchanged; search and sort use the full name", function()
    local env = new_env({ multiplayer = false, })
    env.load_mod()
    local W = qm_world(env)
    local locker = W.item(W.prefab("longlocker", "Secure Steel Ammunition Locker Of Some Length"),
        { { _clr_type = QM_COMP .. "ItemContainer", }, }, { hull = W.hulls.armory, })
    local boxes = { qm_box(W, locker, 3), qm_box(W, locker, 3), qm_box(W, locker, 3, 0), qm_box(W, locker, 2),
        qm_box(W, locker, 1, 20), qm_box(W, locker, 0, 50), }
    local measures = 0
    local font = GUI.Style.Font
    local measure = font.MeasureString
    font.MeasureString = function(...)
        measures = measures + 1
        return measure(...)
    end
    qm_think(env)
    local view = Quartermaster.tablet.get_views()[W.tablet.ID]
    local row = qm_find(view.list.Content, "qm_row:swarmtorpedoammobox_explosive")
    local name_block = row.FindChild("qm_name", true)
    eq("QM51 the name, cut at 191 px (28 characters of 6.8 px)", name_block.Text.SanitizedValue,
        "High-Explosive Swarm Torp...")
    qm_check_cut("QM51 name", name_block, QM_BOX_NAME)
    local split = "2 Masterwork · 1 Masterwork (empty) · 1 Excellent · 1 Good (low) · 1 Normal (partial)"
    qm_check_cut("QM51 split", row.FindChild("qm_split", true), split)
    eq("QM51 the total is whole", qm_row_text(view, "swarmtorpedoammobox_explosive", "qm_total"), "6")
    local short = qm_find(view.list.Content, "qm_row:revolver")
    qm_check_whole("QM51 a short name", short.FindChild("qm_name", true), "Revolver")
    qm_check_whole("QM51 a short split", qm_find(view.list.Content, "qm_row:divingknife").FindChild("qm_split", true),
        "1 Excellent")
    -- The split column gave 0.1 of the row to the Locate button: the revolver's split no longer fits it.
    qm_check_cut("QM51 a split cut since the Locate column", short.FindChild("qm_split", true),
        "3 Masterwork · 2 Good · 2 Normal")
    eq("QM51 sorted by the full name", qm_row_pids(view),
        "andcomponent,circuitbox,divingknife,swarmtorpedoammobox_explosive,quartermastertablet,revolver,revolverround,"
        .. "smgmagazine,toolbox,weldingtool,wire")
    view.search.Text = "ammunition box"
    qm_frame(env)
    eq("QM51 searched by the full name", qm_row_pids(view), "swarmtorpedoammobox_explosive")
    view.search.Text = ""
    qm_frame(env)

    -- Holder lines: the label and the detail are cut the same way.
    row.OnClicked()
    local line = qm_find(view.list.Content, "qm_holder:swarmtorpedoammobox_explosive:i:" .. tostring(locker.ID))
    qm_check_cut("QM51 holder label", line.FindChild("qm_holder_name", false),
        "Secure Steel Ammunition Locker Of Some Length (Armory)")
    qm_check_cut("QM51 holder detail", line.FindChild("qm_holder_detail", false),
        "2 Masterwork, 1 Masterwork (empty), 1 Excellent, 1 Good (low), 1 Normal (partial)")
    local captain_line = qm_find(view.list.Content, "qm_holder:revolver:c:1")
    eq("QM51 (a collapsed row's lines are not built)", captain_line, nil)
    short.OnClicked()
    captain_line = qm_find(view.list.Content, "qm_holder:revolver:c:1")
    qm_check_whole("QM51 a short holder label", captain_line.FindChild("qm_holder_name", false), "Captain")
    qm_check_whole("QM51 a short holder detail", captain_line.FindChild("qm_holder_detail", false), "1 Masterwork")

    -- Measured only when a row or line is built or its text changes: a count with no change, a search typed and
    -- cleared, measure nothing.
    measures = 0
    qm_refresh(env)
    view.search.Text = "a"
    qm_frame(env)
    view.search.Text = ""
    qm_frame(env)
    eq("QM51 nothing changed: nothing measured", measures, 0)

    -- The split now fits: shown whole, its tooltip gone.
    for i, box in ipairs(boxes) do box.Removed = i >= 3 end
    qm_refresh(env)
    qm_check_whole("QM51 a split that fits again", row.FindChild("qm_split", true), "2 Masterwork")
    check("QM51 measured once the text changed", measures > 0)
    -- And too long again: cut, with the tooltip back.
    qm_box(W, locker, 3, 0)
    qm_box(W, locker, 1, 20)
    qm_box(W, locker, 0, 50)
    qm_refresh(env)
    qm_check_cut("QM51 too long again", row.FindChild("qm_split", true),
        "2 Masterwork · 1 Masterwork (empty) · 1 Good (low) · 1 Normal (partial)")
end)

run_test("QM51b a cut keeps a letter above 127 (é) at the cut; only spaces and the separator are dropped before the "
    .. "...", function()
    local env = new_env({ multiplayer = false, })
    env.load_mod()
    local W = qm_world(env)
    local name = "Ammo " .. string.rep("\195\169", 40)
    W.item(W.prefab("eacutebox", name, QM_CAT.Weapon), { { _clr_type = QM_COMP .. "Pickable", }, },
        { hull = W.hulls.armory, })
    qm_think(env)
    local view = Quartermaster.tablet.get_views()[W.tablet.ID]
    local row = qm_find(view.list.Content, "qm_row:eacutebox")
    local text = row.FindChild("qm_name", true).Text.SanitizedValue
    check("QM51b the é before the ... kept", text:match("^Ammo (.+)%.%.%.$") ~= nil
        and text:match("^Ammo (.+)%.%.%.$"):gsub("\195\169", "") == "", text)
end)

run_test("QM52 the cut uses the column's real width: padding is left out and the text's scale counts", function()
    local env = new_env({ multiplayer = false, })
    env.load_mod()
    local text_block = GUI.TextBlock
    GUI.TextBlock = function(...)
        local tb = text_block(...)
        tb.Padding = { X = 10, Y = 2, Z = 10, W = 2, }
        tb.TextScale = 1.0
        return tb
    end
    local W = qm_world(env)
    local locker = W.item(W.prefab("plainlocker", "Locker"), { { _clr_type = QM_COMP .. "ItemContainer", }, },
        { hull = W.hulls.armory, })
    qm_box(W, locker, 3)
    qm_think(env)
    local view = Quartermaster.tablet.get_views()[W.tablet.ID]
    local name_block = qm_find(view.list.Content, "qm_row:swarmtorpedoammobox_explosive").FindChild("qm_name", true)
    eq("QM52 191 px less 20 of padding, 8 px a character: 21 characters", name_block.Text.SanitizedValue,
        "High-Explosive Swa...")
    qm_check_cut("QM52 name", name_block, QM_BOX_NAME)
end)

run_test("QM53 the cut is the longest start that fits whatever the characters' widths (the first guess too short "
    .. "or too long)", function()
    local env = new_env({ multiplayer = false, })
    env.load_mod()
    -- Capitals 20 px, anything else 4 px: the average width misleads the first guess.
    GUI.Style.Font.MeasureString = function(loc)
        local s = type(loc) == "table" and loc.Value or tostring(loc)
        local w = 0
        for i = 1, #s do
            w = w + (s:sub(i, i):match("%u") and 20 or 4)
        end
        return { X = w, Y = 16, }
    end
    local W = qm_world(env)
    local names = {
        narrowfirst = string.rep("i", 30) .. string.rep("W", 16),
        widefirst = string.rep("W", 10) .. string.rep("i", 40),
        allwide = string.rep("W", 60),
    }
    for id, name in pairs(names) do
        W.item(W.prefab(id, name), { { _clr_type = QM_COMP .. "Pickable", }, }, { hull = W.hulls.cargo, })
    end
    qm_think(env)
    local view = Quartermaster.tablet.get_views()[W.tablet.ID]
    for _, id in ipairs({ "narrowfirst", "widefirst", "allwide", }) do
        local block = qm_find(view.list.Content, "qm_row:" .. id).FindChild("qm_name", true)
        qm_check_cut("QM53 " .. id, block, names[id])
    end
    eq("QM53 191 px holds 10 capitals and the ...", qm_row_text(view, "allwide", "qm_name"), string.rep("W", 10) .. "...")
end)

-- Locate (locate.lua) ------------------------------------------------------------------------------

-- The mockup ship with what the Locate buttons need: the sub (and a docked one of the same team, and another
-- team's) answering IsEntityFoundOnThisSub, every item and character on it at a position, and makers of finder
-- devices: W.monitor(x, opts_m), a status monitor (a fixture with a MiniMap, command.xml:268), and
-- W.finder(carrier, x, opts_m), a handheld item finder (a Holdable with a MiniMap, assistant_talent_items.xml:61),
-- carried by carrier when given. opts_m: env.new_minimap's, plus sub (the device's sub, default the main sub).
local function qm_locate_world(env)
    local W = qm_world(env)
    local sub = Submarine.MainSub
    W.sub = sub
    W.docked_sub = { _clr_type = "Barotrauma.Submarine", TeamID = "Team1", }
    W.other_sub = { _clr_type = "Barotrauma.Submarine", TeamID = "Team2", }
    -- Submarine.IsEntityFoundOnThisSub (Submarine.cs:2540-2565): on this sub, or with connected subs on a docked one
    -- of the same team and type.
    function sub.IsEntityFoundOnThisSub(entity, connected)
        local on = entity.Submarine
        return on == sub or (connected == true and on ~= nil and on == W.docked_sub)
    end
    for _, it in ipairs(W.sub_items) do
        it.Submarine = sub
        it.WorldPosition = { X = 0, Y = 0, }
    end
    for _, ch in ipairs({ W.captain, W.security, W.outsider, }) do
        ch.Submarine = sub
        ch.WorldPosition = { X = 0, Y = 0, }
    end
    W.P.monitor = W.prefab("statusmonitor", "Status Monitor", QM_CAT.Machine)
    W.P.finder = W.prefab("handhelditemfinder", "Item Finder", QM_CAT.Equipment)
    local function items() return W.sub_items end
    local function place(it, comp, x, on_sub)
        comp.Item = it
        it.Submarine = on_sub or sub
        it.WorldPosition = { X = x or 0, Y = 0, }
        return it, comp
    end
    function W.monitor(x, opts_m)
        opts_m = opts_m or {}
        opts_m.items = items
        -- command.xml's statusmonitor enables every mode, so it starts on Hull Status.
        if opts_m.hull_status == nil then opts_m.hull_status = true end
        local comp = env.new_minimap(opts_m)
        return place(W.item(W.P.monitor, { comp, }, { hull = W.hulls.engine, }), comp, x, opts_m.sub)
    end
    function W.finder(carrier, x, opts_m)
        opts_m = opts_m or {}
        opts_m.items = items
        local comp = env.new_minimap(opts_m)
        local holdable = { _clr_type = QM_COMP .. "Holdable", _clr_bases = { [QM_COMP .. "Pickable"] = true, }, }
        local it = W.item(W.P.finder, { holdable, comp, }, { hull = W.hulls.cargo, })
        if carrier ~= nil then W.give(carrier, it) end
        return place(it, comp, x, opts_m.sub)
    end
    return W
end

local QM_LOCATE_TIPS = {
    ready = "Show where these are on the Item Finder.",
    located = "Shown on the Item Finder. Click again to clear.",
    none = "Needs a powered status monitor on this sub, an item finder you carry, or a Quartermaster "
        .. "Tablet aboard with its Item Finder tab on.",
    no_map = "Open a status monitor or hold an item finder once.",
    carried = "The Item Finder cannot show items the crew carries.",
    off = "Locating is not available. See the console (F3).",
}
local QM_LOCATE_KEYS = { ready = "locate", located = "located", none = "locatenodevice", no_map = "locatenomap",
    carried = "locatecarried", off = "locateoff", }

local function qm_locate_button(view, pid)
    local row = qm_find(view.list.Content, "qm_row:" .. pid)
    return row ~= nil and row.FindChild("qm_locate", true) or nil
end

local function qm_tip(button)
    return button.ToolTip ~= nil and button.ToolTip.SanitizedValue or nil
end

-- A row's Locate button and how it shows: "located" (enabled, selected, outlined), "ready" (enabled), or the
-- tooltip's state when greyed; "?" when it matches none.
local function qm_locate_look(view, pid)
    local button = qm_locate_button(view, pid)
    if button == nil then return "no button" end
    local tip = qm_tip(button)
    local outlined = button.OutlineColor ~= nil and button.OutlineColor.A ~= 0
    if button.Enabled and button.Selected == true and outlined and tip == QM_LOCATE_TIPS.located then return "located" end
    if button.Enabled and button.Selected ~= true and not outlined and tip == QM_LOCATE_TIPS.ready then return "ready" end
    if not button.Enabled and button.Selected ~= true and not outlined then
        for state, text in pairs(QM_LOCATE_TIPS) do
            if tip == text then return state end
        end
    end
    return "?"
end

-- A click on a row's Locate button as the game delivers it: the mouse on the button, and GUIButton.Update clicks
-- the row holding it (GUI.IsMouseOn counts children, GUI.cs:912-921) and the button itself when it is enabled
-- (GUIButton.cs:339); then a frame.
local function qm_click_locate(env, view, pid)
    local button = qm_locate_button(view, pid)
    GUI.MouseOn = button
    qm_find(view.list.Content, "qm_row:" .. pid).OnClicked()
    local result = nil
    if button.Enabled then result = button.OnClicked() end
    GUI.MouseOn = nil
    qm_frame(env)
    return result
end

local function qm_tablet_view(W)
    return Quartermaster.tablet.get_views()[W.tablet.ID]
end

local function qm_tablet_logs(env)
    local out = {}
    for _, line in ipairs(env.logs) do
        if line:find("tablet error", 1, true) then out[#out + 1] = line end
    end
    return out
end

run_test("QM54 Locate: a button at the far right of every row, in both windows, the status monitor's Item Finder button "
    .. "style, its width taken from the split; a click on it never expands the row, a click elsewhere still does", function()
    local env = new_env({ multiplayer = false, })
    env.load_mod()
    local W = qm_locate_world(env)
    W.monitor(500, { framed = true, })
    qm_think(env)
    local view = qm_tablet_view(W)
    for pid in qm_row_pids(view):gmatch("[^,]+") do
        local row = qm_find(view.list.Content, "qm_row:" .. pid)
        local layout = row._children[1]
        local last = layout._children[#layout._children]
        eq("QM54 " .. pid .. ": the Locate button is the row's last column", last.UserData, "qm_locate")
        eq("QM54 " .. pid .. ": the Item Finder mode button's style", last.Style, "StatusMonitorButton.ItemFinder")
    end
    local row = qm_find(view.list.Content, "qm_row:revolver")
    local layout = row._children[1]
    local width = layout.RectTransform.NonScaledSize.X
    eq("QM54 the split's column: 0.34 of the row", row.FindChild("qm_split", true).RectTransform.NonScaledSize.X,
        math.floor(width * 0.34))
    eq("QM54 the button's: 0.10, taken from the split", qm_locate_button(view, "revolver").RectTransform.NonScaledSize.X,
        math.floor(width * 0.10))
    local sum = 0
    for _, c in ipairs(layout._children) do sum = sum + c.RectTransform.NonScaledSize.X end
    check("QM54 the columns still fill the row", sum <= width and sum >= width - #layout._children, sum .. " of " .. width)
    eq("QM54 ready, with its tooltip", qm_locate_look(view, "revolver"), "ready")

    -- The mouse on the button: the row leaves the click to it; the mouse on the name: the row expands.
    qm_click_locate(env, view, "revolver")
    eq("QM54 the Locate click does not expand the row", #qm_holder_texts(view, "revolver"), 0)
    eq("QM54 its marker unchanged", layout._children[1].Text.SanitizedValue, "+")
    eq("QM54 located", qm_locate_look(view, "revolver"), "located")
    GUI.MouseOn = row.FindChild("qm_name", true)
    row.OnClicked()
    GUI.MouseOn = nil
    qm_frame(env)
    eq("QM54 a click on the rest of the row still expands it", #qm_holder_texts(view, "revolver"), 3)
    -- A greyed button (the SMG magazine is carried only) takes the mouse too (GUI.UpdateMouseOn skips no disabled
    -- component): the row does not expand.
    eq("QM54 a carried-only row's button is greyed", qm_locate_look(view, "smgmagazine"), "carried")
    qm_click_locate(env, view, "smgmagazine")
    eq("QM54 a greyed button's click does not expand its row", #qm_holder_texts(view, "smgmagazine"), 0)

    -- The hotkey's window has the same buttons and they work there too.
    W.put_away(W.captain)
    env.settings.HotkeyEnabled.Value = true
    qm_press(env)
    qm_think(env)
    local hotkey_view = Quartermaster.tablet.get_hotkey_view()
    check("QM54 the hotkey's window is open", hotkey_view ~= nil and qm_hotkey_open() == true)
    eq("QM54 the hotkey's window: the button's style", qm_locate_button(hotkey_view, "divingknife").Style,
        "StatusMonitorButton.ItemFinder")
    eq("QM54 the hotkey's window: the located row shows located", qm_locate_look(hotkey_view, "revolver"), "located")
    qm_click_locate(env, hotkey_view, "divingknife")
    eq("QM54 the hotkey's window: a click locates its row", qm_locate_look(hotkey_view, "divingknife"), "located")
    eq("QM54 the hotkey's window: and moves the selection", qm_locate_look(hotkey_view, "revolver"), "ready")

    -- The tooltips are new text keys in the mod's English text, the same as the fallbacks.
    local tf = assert(io.open(mod_dir .. "/Texts/English.xml", "rb"))
    local english = tf:read("*a")
    tf:close()
    for state, key in pairs(QM_LOCATE_KEYS) do
        eq("QM54 the text for " .. state, english:match("<quartermaster%." .. key .. ">([^<]+)</"), QM_LOCATE_TIPS[state])
    end
    eq("QM54 nothing logged", #qm_tablet_logs(env), 0)

    -- The tooltip comes from the game's text when it has the key.
    env = new_env({ multiplayer = false, })
    env.localized_table["quartermaster.locate"] = "Find it"
    env.load_mod()
    W = qm_locate_world(env)
    W.monitor(10, { framed = true, })
    qm_think(env)
    eq("QM54 a tooltip read from the game's text", qm_tip(qm_locate_button(qm_tablet_view(W), "toolbox")), "Find it")
end)

run_test("QM55 Locate runs the game's search as the finder's autocomplete pick does: the prefab, its name in the bar "
    .. "without the text-changed handler, the bar deselected, SearchItems; the members reached once at load", function()
    local env = new_env({ multiplayer = false, })
    env.load_mod()
    for _, member in ipairs({ "searchedPrefab", "searchBar", "MiniMapBlips", "miniMapFrame", "SearchItems", "RefreshHUD",
        "IsPortableItemAllowed", "searchAutoComplete", }) do
        check("QM55 reached at load: " .. member, env.exposed_members["Barotrauma.Items.Components.MiniMap." .. member])
    end
    local W = qm_locate_world(env)
    local _, comp = W.monitor(500, { framed = true, })
    qm_think(env)
    local view = qm_tablet_view(W)
    local scans = W.sub_scans
    eq("QM55 the click is handled", qm_click_locate(env, view, "revolver"), true)
    eq("QM55 the row's prefab searched", comp.priv.searchedPrefab, W.P.revolver)
    eq("QM55 its name in the bar", comp.priv.searchBar.TextBlock.Text.SanitizedValue, "Revolver")
    eq("QM55 the bar's text-changed handler not fired", comp.priv.searchBar.text_changes, 0)
    eq("QM55 the bar deselected", comp.priv.searchBar.deselects, 1)
    eq("QM55 SearchItems run once with the name", table.concat(comp.searches, ","), "Revolver")
    eq("QM55 the plugin tracks the device", env.wimi.source, comp)
    eq("QM55 the plugin tracks the copies not carried (the armory's 4)", #env.wimi.matches, 4)
    eq("QM55 the row shows located", qm_locate_look(view, "revolver"), "located")
    local outline = qm_locate_button(view, "revolver").OutlineColor
    eq("QM55 outlined in the locate colour", outline.R .. "," .. outline.G .. "," .. outline.B, "90,200,110")
    eq("QM55 the click walks no item list", W.sub_scans, scans)
    eq("QM55 the other rows stay ready", qm_locate_look(view, "divingknife"), "ready")
    eq("QM55 nothing logged", #qm_tablet_logs(env), 0)
end)

run_test("QM56 Locate's device: usable ones only (on the sub or a docked same-team one, finder on, powered, portable), "
    .. "one the player carries first, a built map first among equals, then the nearest; a map built once when none is",
    function()
    local env = new_env({ multiplayer = false, })
    env.load_mod()
    local W = qm_locate_world(env)
    qm_think(env)
    local view = qm_tablet_view(W)
    eq("QM56 no device: greyed with why", qm_locate_look(view, "revolver"), "none")
    eq("QM56 no device: a carried-only row still says it is carried", qm_locate_look(view, "smgmagazine"), "carried")
    -- Devices that cannot search: finder mode off, no power, not portable, removed, on another team's sub.
    local off = {}
    off[#off + 1] = select(2, W.monitor(10, { framed = true, finder = false, }))
    off[#off + 1] = select(2, W.monitor(20, { framed = true, power = false, }))
    off[#off + 1] = select(2, W.finder(nil, 30, { framed = true, portable = false, }))
    local gone_item, gone = W.monitor(40, { framed = true, })
    gone_item.Removed = true
    off[#off + 1] = gone
    off[#off + 1] = select(2, W.monitor(50, { framed = true, sub = W.other_sub, }))
    qm_refresh(env)
    eq("QM56 no usable device: greyed", qm_locate_look(view, "revolver"), "none")
    qm_click_locate(env, view, "revolver")
    for i, comp in ipairs(off) do eq("QM56 unusable device " .. i .. " not searched", #comp.searches, 0) end

    -- A docked sub of the same team counts; the nearest built map wins.
    local _, docked = W.monitor(900, { framed = true, sub = W.docked_sub, })
    local _, near = W.monitor(100, { framed = true, })
    qm_refresh(env)
    eq("QM56 usable devices: ready", qm_locate_look(view, "revolver"), "ready")
    qm_click_locate(env, view, "revolver")
    eq("QM56 the nearest searched", #near.searches, 1)
    eq("QM56 not the farther one", #docked.searches, 0)
    near.HasPower = false
    qm_refresh(env)
    qm_click_locate(env, view, "divingknife")
    eq("QM56 the docked same-team sub's monitor searched once the near one is off", #docked.searches, 1)
    near.HasPower = true

    -- One the player carries beats a nearer one, even one whose map is built (QM62 has the whole order).
    local _, carried = W.finder(W.captain, 5000, { framed = true, })
    qm_refresh(env)
    qm_click_locate(env, view, "toolbox")
    eq("QM56 the carried finder searched", #carried.searches, 1)
    eq("QM56 the nearer monitor not", #near.searches, 1)
    -- Among the player's own: a built map first.
    local _, unbuilt = W.finder(W.captain, 0, {})
    qm_refresh(env)
    qm_click_locate(env, view, "weldingtool")
    eq("QM56 a built map first: the built carried finder searched", #carried.searches, 2)
    eq("QM56 the nearer carried finder's map not built", unbuilt.refreshes, 0)

    -- Only a device whose map nobody showed: RefreshHUD once, then the search.
    carried.priv.miniMapFrame = nil
    carried.HasPower = false
    qm_refresh(env)
    qm_click_locate(env, view, "revolver")
    eq("QM56 the map built once", unbuilt.refreshes, 1)
    eq("QM56 then searched", #unbuilt.searches, 1)
    eq("QM56 located", qm_locate_look(view, "revolver"), "located")
    qm_click_locate(env, view, "revolver")
    qm_click_locate(env, view, "revolver")
    eq("QM56 not built again", unbuilt.refreshes, 1)
    eq("QM56 searched again", #unbuilt.searches, 2)
    -- The player outside the sub: no device (the located row drops 0.5 s later, QM61).
    W.captain.Submarine = nil
    qm_refresh(env)
    qm_refresh(env)
    eq("QM56 outside the sub: located no more", qm_locate_look(view, "revolver"), "none")
    eq("QM56 nothing logged", #qm_tablet_logs(env), 0)
end)

run_test("QM57 Locate's states: again clears the search and the plugin's marks; another row moves the selection; "
    .. "nothing found shows no row located; carried-only rows and no device are greyed with why", function()
    local env = new_env({ multiplayer = false, })
    env.load_mod()
    local W = qm_locate_world(env)
    local _, a = W.monitor(100, { framed = true, hidden = { divingknife = true, }, })
    local _, b = W.monitor(800, { framed = true, })
    qm_think(env)
    local view = qm_tablet_view(W)
    eq("QM57 the SMG magazine (security's only): greyed, carried", qm_locate_look(view, "smgmagazine"), "carried")
    eq("QM57 the tablet (the captain's): greyed, carried", qm_locate_look(view, "quartermastertablet"), "carried")
    eq("QM57 the revolver (crew and the armory): ready", qm_locate_look(view, "revolver"), "ready")

    qm_click_locate(env, view, "revolver")
    eq("QM57 located", qm_locate_look(view, "revolver"), "located")
    qm_click_locate(env, view, "toolbox")
    eq("QM57 another row: located", qm_locate_look(view, "toolbox"), "located")
    eq("QM57 the first: no more", qm_locate_look(view, "revolver"), "ready")
    eq("QM57 the same device searched twice", table.concat(a.searches, ","), "Revolver,Toolbox")
    qm_click_locate(env, view, "toolbox")
    eq("QM57 again: cleared", qm_locate_look(view, "toolbox"), "ready")
    eq("QM57 the bar's own clear (text-changed handler fired)", a.priv.searchBar.text_changes, 1)
    eq("QM57 the bar empty", a.priv.searchBar.Text, "")
    eq("QM57 the search dropped", a.priv.searchedPrefab, nil)
    eq("QM57 the blips dropped", a.MiniMapBlips, nil)
    eq("QM57 the popup hidden", a.priv.searchAutoComplete.Visible, false)
    eq("QM57 the plugin's marks dropped", env.wimi.source, nil)
    eq("QM57 no new search", #a.searches, 2)

    -- Nothing found (the game's search rejects every copy): no row located, the device's own state as the game
    -- leaves it.
    qm_click_locate(env, view, "revolver")
    qm_click_locate(env, view, "divingknife")
    eq("QM57 nothing found: not located", qm_locate_look(view, "divingknife"), "ready")
    eq("QM57 nothing found: the earlier row no more", qm_locate_look(view, "revolver"), "ready")
    eq("QM57 nothing found: no marks", env.wimi.source, nil)

    -- Locating on another device clears the first's search (b's map is built, a's no more: b goes first).
    qm_click_locate(env, view, "revolver")
    a.priv.miniMapFrame = nil
    a.priv.searchBar.text_changes = 0
    qm_click_locate(env, view, "toolbox")
    eq("QM57 b searched", table.concat(b.searches, ","), "Toolbox")
    eq("QM57 located on b", qm_locate_look(view, "toolbox"), "located")
    eq("QM57 the row located on a no more", qm_locate_look(view, "revolver"), "ready")
    eq("QM57 a's search cleared", a.priv.searchedPrefab, nil)
    eq("QM57 a's bar cleared", a.priv.searchBar.text_changes, 1)
    -- A located device that loses its power: the row drops (0.5 s later, QM61), and its search is cleared.
    b.HasPower = false
    qm_refresh(env)
    qm_refresh(env)
    eq("QM57 b's power gone: the located row drops", qm_locate_look(view, "toolbox"), "ready")
    eq("QM57 b's search cleared", b.priv.searchedPrefab, nil)

    -- A device whose map cannot be built: logged once, the buttons say to open one; not retried.
    a.HasPower = false
    local _, c = W.monitor(50, { refresh_nothing = true, })
    qm_refresh(env)
    qm_click_locate(env, view, "revolver")
    eq("QM57 no map: not located", qm_locate_look(view, "revolver"), "no_map")
    eq("QM57 no map: every row says so", qm_locate_look(view, "toolbox"), "no_map")
    eq("QM57 no map: carried-only rows still say carried", qm_locate_look(view, "smgmagazine"), "carried")
    qm_click_locate(env, view, "revolver")
    eq("QM57 the build tried once", c.refreshes, 1)
    eq("QM57 not searched", #c.searches, 0)
    local logs = qm_tablet_logs(env)
    eq("QM57 logged once", #logs, 1)
    check("QM57 with its context", logs[1] ~= nil and logs[1]:find("Locate.RefreshHUD", 1, true) ~= nil, logs[1])
    -- Every device gone: no device.
    for _, it in ipairs(W.sub_items) do
        if it.Prefab == W.P.monitor then it.Removed = true end
    end
    qm_refresh(env)
    eq("QM57 no device", qm_locate_look(view, "revolver"), "none")
end)

run_test("QM58 Locate fails safe: missing members grey the buttons, logged once; a build or search that throws is "
    .. "logged once and the next device is tried; the window keeps working; with or without the plugin", function()
    local env = new_env({ multiplayer = false, missing_member = "Barotrauma.Items.Components.MiniMap.SearchItems", })
    env.load_mod()
    local W = qm_locate_world(env)
    local _, comp = W.monitor(100, { framed = true, })
    qm_think(env)
    local view = qm_tablet_view(W)
    local logs = qm_tablet_logs(env)
    eq("QM58 missing member: logged once", #logs, 1)
    check("QM58 with its context", logs[1] ~= nil and logs[1]:find("Locate setup", 1, true) ~= nil, logs[1])
    eq("QM58 missing member: greyed, not available", qm_locate_look(view, "revolver"), "off")
    eq("QM58 even a carried-only row says not available", qm_locate_look(view, "smgmagazine"), "off")
    qm_click_locate(env, view, "revolver")
    eq("QM58 nothing searched", #comp.searches, 0)
    eq("QM58 the rows still count", qm_row_text(view, "revolver", "qm_total"), "7")
    qm_find(view.list.Content, "qm_row:revolver").OnClicked()
    qm_frame(env)
    eq("QM58 the rows still expand", #qm_holder_texts(view, "revolver"), 3)

    -- A build that throws: logged once, the next device tried.
    env = new_env({ multiplayer = false, })
    env.load_mod()
    W = qm_locate_world(env)
    local _, bad = W.monitor(10, { refresh_error = true, })
    local _, good = W.monitor(20, {})
    qm_think(env)
    view = qm_tablet_view(W)
    qm_click_locate(env, view, "revolver")
    eq("QM58 the throwing build tried", bad.refreshes, 1)
    eq("QM58 the next device built", good.refreshes, 1)
    eq("QM58 and searched", #good.searches, 1)
    eq("QM58 located", qm_locate_look(view, "revolver"), "located")
    logs = qm_tablet_logs(env)
    eq("QM58 the build's throw logged once", #logs, 1)
    check("QM58 with its context", logs[1] ~= nil and logs[1]:find("Locate.RefreshHUD", 1, true) ~= nil, logs[1])

    -- A search that throws: logged once over two clicks, nothing located, the window works.
    good.priv.SearchItems = function() error("simulated SearchItems failure") end
    qm_click_locate(env, view, "toolbox")
    qm_click_locate(env, view, "toolbox")
    eq("QM58 a search that throws: not located", qm_locate_look(view, "toolbox"), "ready")
    eq("QM58 nor the earlier row", qm_locate_look(view, "revolver"), "ready")
    logs = qm_tablet_logs(env)
    eq("QM58 the search's throw logged once", #logs, 2)
    check("QM58 with its context", logs[2] ~= nil and logs[2]:find("Locate.search", 1, true) ~= nil, logs[2])
    qm_find(view.list.Content, "qm_row:toolbox").OnClicked()
    qm_frame(env)
    eq("QM58 the window still works", #qm_holder_texts(view, "toolbox"), 1)

    -- Without the plugin the game's search still runs and the row shows located.
    env = new_env({ multiplayer = false, })
    env.load_mod()
    env.wimi.installed = false
    W = qm_locate_world(env)
    comp = select(2, W.monitor(10, { framed = true, }))
    qm_think(env)
    view = qm_tablet_view(W)
    qm_click_locate(env, view, "revolver")
    eq("QM58 no plugin: searched", #comp.searches, 1)
    eq("QM58 no plugin: located", qm_locate_look(view, "revolver"), "located")
    eq("QM58 no plugin: no marks", env.wimi.source, nil)
    qm_click_locate(env, view, "revolver")
    eq("QM58 no plugin: cleared", qm_locate_look(view, "revolver"), "ready")
    eq("QM58 no plugin: nothing logged", #qm_tablet_logs(env), 0)
end)

run_test("QM59 Locate across a window closed and reopened, a device gone, its search changed, a new character, the "
    .. "round's end and cl_reloadlua: no button stays selected for a search that is gone", function()
    local env = new_env({ multiplayer = false, })
    env.load_mod()
    local W = qm_locate_world(env)
    local monitor, comp = W.monitor(100, { framed = true, })
    qm_think(env)
    local view = qm_tablet_view(W)
    qm_click_locate(env, view, "revolver")
    -- Closed and reopened: the search (and the plugin's marks) stayed, so the row still shows located.
    qm_find(view.root, "qm_close").OnClicked()
    W.put_away(W.captain)
    qm_think(env)
    W.hold(W.captain, W.tablet)
    qm_think(env)
    eq("QM59 reopened: still located", qm_locate_look(view, "revolver"), "located")
    -- The player typed in the device's bar meanwhile: the search is gone, so is the selection.
    W.put_away(W.captain)
    qm_think(env)
    comp.priv.searchBar.selected_once = true
    comp.priv.searchBar.Text = "wel"
    W.hold(W.captain, W.tablet)
    qm_think(env)
    eq("QM59 the device's search changed: not located", qm_locate_look(view, "revolver"), "ready")

    -- The device removed while the window is open: dropped the next frame.
    qm_click_locate(env, view, "revolver")
    monitor.Removed = true
    qm_frame(env)
    qm_frame(env)
    eq("QM59 the device removed: not located", qm_locate_look(view, "revolver") ~= "located", true)
    qm_refresh(env)
    eq("QM59 and no device after the next count", qm_locate_look(view, "revolver"), "none")

    -- Another character controlled: dropped (the plugin drops its marks too).
    comp = select(2, W.monitor(200, { framed = true, }))
    qm_refresh(env)
    qm_click_locate(env, view, "revolver")
    eq("QM59 located again", qm_locate_look(view, "revolver"), "located")
    Character.Controlled = W.security
    W.hold(W.security, W.tablet)
    qm_frame(env)
    qm_frame(env)
    eq("QM59 another character: not located", qm_locate_look(view, "revolver") ~= "located", true)
    Character.Controlled = W.captain
    W.hold(W.captain, W.tablet)
    qm_refresh(env)

    -- Round end: the selection and the devices are forgotten.
    qm_click_locate(env, view, "revolver")
    env.hooks.roundEnd["Quartermaster.tablet.roundEnd"]()
    eq("QM59 round end: nothing located", Quartermaster.tablet.locate.located_pid(), nil)
    qm_frame(env)
    eq("QM59 round end: the row not located", qm_locate_look(view, "revolver") ~= "located", true)
    qm_think(env)
    eq("QM59 the next count finds the device again", qm_locate_look(view, "revolver"), "ready")

    -- cl_reloadlua: the new load locates nothing; the device keeps the old load's search (and the plugin its
    -- marks) until it is searched or cleared again.
    qm_click_locate(env, view, "revolver")
    env.load_mod()
    qm_think(env)
    view = qm_tablet_view(W)
    eq("QM59 reloaded: no row located", qm_locate_look(view, "revolver"), "ready")
    eq("QM59 reloaded: the device's search left as it was", comp.priv.searchedPrefab, W.P.revolver)
    qm_click_locate(env, view, "revolver")
    eq("QM59 reloaded: locating again works", qm_locate_look(view, "revolver"), "located")
    eq("QM59 nothing logged", #qm_tablet_logs(env), 0)
end)

run_test("QM60 Locate opens a status monitor's Item Finder tab (it starts on Hull Status, where neither the search "
    .. "nor its marks show); not on a clear, not when nothing is found, not when already there; a failed switch is "
    .. "logged once and keeps the search", function()
    local env = new_env({ multiplayer = false, })
    env.load_mod()
    local W = qm_locate_world(env)
    local _, comp = W.monitor(100, { framed = true, hidden = { divingknife = true, }, })
    qm_think(env)
    local view = qm_tablet_view(W)
    eq("QM60 a status monitor starts on Hull Status", comp.mode(), "HullStatus")
    check("QM60 reached at load: currentMode, modeSwitchButtons",
        env.exposed_members["Barotrauma.Items.Components.MiniMap.currentMode"]
        and env.exposed_members["Barotrauma.Items.Components.MiniMap.modeSwitchButtons"])
    qm_click_locate(env, view, "divingknife")
    eq("QM60 nothing found: the tab left as it was", comp.mode(), "HullStatus")
    eq("QM60 nothing found: no write", comp.mode_writes, 0)
    qm_click_locate(env, view, "revolver")
    eq("QM60 located", qm_locate_look(view, "revolver"), "located")
    eq("QM60 the Item Finder tab", comp.mode(), "ItemFinder")
    eq("QM60 its button the only one selected", tostring(comp.tab_buttons[1].Selected) .. ","
        .. tostring(comp.tab_buttons[2].Selected) .. "," .. tostring(comp.tab_buttons[3].Selected), "false,false,true")
    qm_click_locate(env, view, "revolver")
    eq("QM60 a clear leaves the tab", comp.mode(), "ItemFinder")
    eq("QM60 written once", comp.mode_writes, 1)
    qm_click_locate(env, view, "toolbox")
    eq("QM60 already on the tab: not written again", comp.mode_writes, 1)
    -- The player goes back to Hull Status; the next Locate switches again.
    comp.click_tab(1)
    qm_click_locate(env, view, "revolver")
    eq("QM60 switched again", comp.mode(), "ItemFinder")
    eq("QM60 written twice", comp.mode_writes, 2)
    -- The enum as userdata (its type registered): compared by name, so the tab already shown is not written.
    local _, ud = W.monitor(50, { framed = true, enum_userdata = true, })
    comp.HasPower = false
    qm_refresh(env)
    qm_click_locate(env, view, "toolbox")
    eq("QM60 userdata enum: located", qm_locate_look(view, "toolbox"), "located")
    eq("QM60 userdata enum: switched", ud.mode(), "ItemFinder")
    qm_click_locate(env, view, "revolver")
    eq("QM60 userdata enum: already there, not written", ud.mode_writes, 1)
    -- A handheld item finder starts on its Item Finder tab: nothing written.
    local _, finder = W.finder(W.captain, 0, { framed = true, })
    ud.HasPower = false
    qm_refresh(env)
    qm_click_locate(env, view, "toolbox")
    eq("QM60 a carried finder: located", qm_locate_look(view, "toolbox"), "located")
    eq("QM60 a carried finder: no write", finder.mode_writes, 0)
    eq("QM60 nothing logged", #qm_tablet_logs(env), 0)

    -- The tab's members missing: the search still runs and the row is located; the switch is logged once.
    env = new_env({ multiplayer = false, missing_member = "Barotrauma.Items.Components.MiniMap.currentMode", })
    env.load_mod()
    W = qm_locate_world(env)
    comp = select(2, W.monitor(100, { framed = true, }))
    qm_think(env)
    view = qm_tablet_view(W)
    eq("QM60 no tab members: nothing logged at load", #qm_tablet_logs(env), 0)
    eq("QM60 no tab members: ready", qm_locate_look(view, "revolver"), "ready")
    qm_click_locate(env, view, "revolver")
    eq("QM60 no tab members: still located", qm_locate_look(view, "revolver"), "located")
    eq("QM60 no tab members: searched", table.concat(comp.searches, ","), "Revolver")
    eq("QM60 no tab members: the tab unchanged", comp.mode(), "HullStatus")
    qm_click_locate(env, view, "revolver")
    qm_click_locate(env, view, "toolbox")
    local logs = qm_tablet_logs(env)
    eq("QM60 no tab members: logged once", #logs, 1)
    check("QM60 with its context", logs[1] ~= nil and logs[1]:find("Locate.tab", 1, true) ~= nil, logs[1])
    eq("QM60 no tab members: the other row located", qm_locate_look(view, "toolbox"), "located")
end)

run_test("QM61 Locate: a located row stays clearable when the crew picks up every copy; a device that loses power "
    .. "or leaves the player's sub for 0.5 s, or a new character at once, drops the row and clears the device's search",
    function()
    local env = new_env({ multiplayer = false, })
    env.load_mod()
    local W = qm_locate_world(env)
    local _, comp = W.monitor(100, { framed = true, })
    qm_think(env)
    local view = qm_tablet_view(W)

    -- Every copy picked up by the crew after the row was located: still located, and a click clears it.
    qm_click_locate(env, view, "divingknife")
    eq("QM61 located", qm_locate_look(view, "divingknife"), "located")
    for _, it in ipairs(W.sub_items) do
        if it.Prefab == W.P.knife and it._owner == it and not it.Removed and not it.IsHidden
            and it.CurrentHull ~= nil then
            it.Container = nil
            W.give(W.captain, it)
        end
    end
    qm_refresh(env)
    eq("QM61 crew-only now: still located", qm_locate_look(view, "divingknife"), "located")
    qm_click_locate(env, view, "divingknife")
    eq("QM61 cleared", qm_locate_look(view, "divingknife"), "carried")
    eq("QM61 the device's search cleared", comp.priv.searchedPrefab, nil)

    -- Power lost: kept for 0.5 s (a dip), then dropped on the first frame after, before any count ends, and the
    -- search cleared.
    qm_click_locate(env, view, "revolver")
    eq("QM61 located again", qm_locate_look(view, "revolver"), "located")
    local scans = W.sub_scans
    comp.HasPower = false
    qm_frame(env)
    eq("QM61 power lost: still located the next frame", Quartermaster.tablet.locate.located_pid(), "revolver")
    env.advance(env.now + 0.49)
    qm_frame(env)
    eq("QM61 power lost for 0.49 s: still located", Quartermaster.tablet.locate.located_pid(), "revolver")
    eq("QM61 power lost for 0.49 s: the search kept", comp.priv.searchedPrefab, W.P.revolver)
    env.advance(env.now + 0.01)
    qm_frame(env)
    eq("QM61 no count ran in those frames", W.sub_scans, scans)
    eq("QM61 power lost for 0.5 s: not located", Quartermaster.tablet.locate.located_pid(), nil)
    eq("QM61 power lost for 0.5 s: the search cleared", comp.priv.searchedPrefab, nil)
    qm_frame(env)
    check("QM61 power lost: the row's outline gone", qm_locate_look(view, "revolver") ~= "located",
        qm_locate_look(view, "revolver"))
    comp.HasPower = true
    qm_refresh(env)

    -- The player leaves the sub: dropped once 0.5 s have passed, the search cleared.
    qm_click_locate(env, view, "revolver")
    eq("QM61 located before leaving", Quartermaster.tablet.locate.located_pid(), "revolver")
    scans = W.sub_scans
    W.captain.Submarine = nil
    qm_frame(env)
    eq("QM61 off the sub: still located the next frame", Quartermaster.tablet.locate.located_pid(), "revolver")
    env.advance(env.now + 0.5)
    qm_frame(env)
    eq("QM61 off the sub: no count ran in those frames", W.sub_scans, scans)
    eq("QM61 off the sub for 0.5 s: not located", Quartermaster.tablet.locate.located_pid(), nil)
    eq("QM61 off the sub for 0.5 s: the search cleared", comp.priv.searchedPrefab, nil)
    W.captain.Submarine = W.sub
    qm_refresh(env)

    -- Another character controlled: dropped, and the device's search cleared too.
    qm_click_locate(env, view, "revolver")
    eq("QM61 located for the captain", qm_locate_look(view, "revolver"), "located")
    Character.Controlled = W.security
    W.hold(W.security, W.tablet)
    qm_frame(env)
    eq("QM61 another character: not located", Quartermaster.tablet.locate.located_pid(), nil)
    eq("QM61 another character: the search cleared", comp.priv.searchedPrefab, nil)
    eq("QM61 nothing logged", #qm_tablet_logs(env), 0)
end)

run_test("QM62 Locate's device order: one the player carries, then devices nobody carries, then ones another character "
    .. "carries; within each a built map first, then the nearest", function()
    local env = new_env({ multiplayer = false, })
    env.load_mod()
    local W = qm_locate_world(env)
    -- Another character's finder: built and nearest. A monitor far away with its map built, one near with none, and
    -- the player's own finder, farthest, with none.
    local _, others = W.finder(W.security, 0, { framed = true, })
    local _, far = W.monitor(500, { framed = true, })
    local _, near = W.monitor(10, {})
    local _, mine = W.finder(W.captain, 900, {})
    qm_think(env)
    local view = qm_tablet_view(W)
    qm_click_locate(env, view, "revolver")
    eq("QM62 the player's own finder first, its map built", mine.refreshes .. "," .. #mine.searches, "1,1")
    eq("QM62 nothing else searched", #others.searches + #far.searches + #near.searches, 0)
    mine.HasPower = false
    qm_refresh(env)
    qm_click_locate(env, view, "toolbox")
    eq("QM62 then nobody's devices: the built map before the nearer unbuilt one", #far.searches, 1)
    eq("QM62 the nearer one's map not built", near.refreshes, 0)
    eq("QM62 another character's finder not used", #others.searches, 0)
    far.HasPower = false
    qm_refresh(env)
    qm_click_locate(env, view, "weldingtool")
    eq("QM62 then the nearest of nobody's, its map built", near.refreshes .. "," .. #near.searches, "1,1")
    near.HasPower = false
    qm_refresh(env)
    qm_click_locate(env, view, "revolver")
    eq("QM62 last, another character's finder", #others.searches, 1)
    -- Two of nobody's devices, both built: the nearer.
    local _, close = W.monitor(5, { framed = true, })
    far.HasPower = true
    qm_refresh(env)
    qm_click_locate(env, view, "toolbox")
    eq("QM62 both built: the nearer", #close.searches .. "," .. #far.searches, "1,1")
    eq("QM62 nothing logged", #qm_tablet_logs(env), 0)
end)

run_test("QM63 Locate: a power dip shorter than 0.5 s keeps the located row and its search; the device removed, or "
    .. "another character, drops it at once even during a dip", function()
    local env = new_env({ multiplayer = false, })
    env.load_mod()
    local W = qm_locate_world(env)
    local monitor, comp = W.monitor(100, { framed = true, })
    qm_think(env)
    local view = qm_tablet_view(W)
    qm_click_locate(env, view, "revolver")
    -- A dip of 0.4 s, twice: each time the clock starts again.
    for i = 1, 2 do
        comp.HasPower = false
        qm_frame(env)
        env.advance(env.now + 0.4)
        qm_frame(env)
        comp.HasPower = true
        qm_frame(env)
        eq("QM63 dip " .. i .. ": still located", Quartermaster.tablet.locate.located_pid(), "revolver")
        eq("QM63 dip " .. i .. ": the search kept", comp.priv.searchedPrefab, W.P.revolver)
        env.advance(env.now + 0.2)
    end
    qm_frame(env)
    eq("QM63 the row still outlined", qm_locate_look(view, "revolver"), "located")
    eq("QM63 the search ran once", #comp.searches, 1)

    -- Another character during a dip: dropped at once, the search cleared.
    comp.HasPower = false
    qm_frame(env)
    Character.Controlled = W.security
    W.hold(W.security, W.tablet)
    qm_frame(env)
    eq("QM63 another character during a dip: dropped at once", Quartermaster.tablet.locate.located_pid(), nil)
    eq("QM63 and the search cleared", comp.priv.searchedPrefab, nil)
    Character.Controlled = W.captain
    W.hold(W.captain, W.tablet)
    comp.HasPower = true
    qm_refresh(env)

    -- The device removed during a dip: dropped at once.
    qm_click_locate(env, view, "revolver")
    comp.HasPower = false
    qm_frame(env)
    monitor.Removed = true
    qm_frame(env)
    eq("QM63 removed during a dip: dropped at once", Quartermaster.tablet.locate.located_pid(), nil)
    eq("QM63 nothing logged", #qm_tablet_logs(env), 0)
end)

run_test("QM64 Locate: a row dropped because the player typed in, or searched on, the device leaves that text and that "
    .. "search as they are", function()
    local env = new_env({ multiplayer = false, })
    env.load_mod()
    local W = qm_locate_world(env)
    local _, comp = W.monitor(100, { framed = true, })
    qm_think(env)
    local view = qm_tablet_view(W)
    local bar = comp.priv.searchBar

    -- The player types in the device's bar: the row drops, the typed text stays.
    qm_click_locate(env, view, "revolver")
    bar.selected_once = true
    bar.Text = "wel"
    local changes = bar.text_changes
    qm_frame(env)
    eq("QM64 typed: not located", Quartermaster.tablet.locate.located_pid(), nil)
    eq("QM64 typed: the text left as typed", bar.Text, "wel")
    eq("QM64 typed: the bar not written again", bar.text_changes, changes)
    eq("QM64 typed: no search run", #comp.searches, 1)

    -- The player picks another item in the device's search: the row drops, that search and its text stay.
    bar.selected_once = false
    qm_click_locate(env, view, "revolver")
    comp.searchedPrefab = W.P.toolbox
    bar.TextBlock.Text = RichString.Plain(RawLString("Toolbox"))
    comp.SearchItems("Toolbox")
    changes = bar.text_changes
    local searches = #comp.searches
    qm_frame(env)
    eq("QM64 searched: not located", Quartermaster.tablet.locate.located_pid(), nil)
    eq("QM64 searched: the player's search kept", comp.priv.searchedPrefab, W.P.toolbox)
    eq("QM64 searched: its text kept", bar.Text, "Toolbox")
    eq("QM64 searched: its marks kept", comp.priv.blips ~= nil, true)
    eq("QM64 searched: the bar not written", bar.text_changes, changes)
    eq("QM64 searched: no search run by the mod", #comp.searches, searches)
    eq("QM64 nothing logged", #qm_tablet_logs(env), 0)
end)

-- =================================================================================================
-- The tablet as an item finder: its Item Finder tab, Locate on it, the switches and the hotkey's tablet
-- =================================================================================================

-- Gives a tablet the item finder Items/quartermastertablet.xml now defines: a MiniMap after its ItemComponent,
-- drawhudwhenequipped, with its own GuiFrame (env.new_minimap's hud), its map built. Done before the first scan,
-- since a prefab's components are read once (manifest.lua's prefab_cache). Returns the MiniMap.
local function qm_finder_tablet(env, W, it)
    local mm = env.new_minimap({ hud = true, framed = true, items = function() return W.sub_items end, })
    mm.Item = it
    it._components[#it._components + 1] = mm
    return mm
end

-- The locate world with the captain's tablet made a finder tablet.
local function qm_tf_world(env)
    local W = qm_locate_world(env)
    return W, qm_finder_tablet(env, W, W.tablet)
end

-- Another finder tablet, loose on the main sub at x. Returns the item and its MiniMap.
local function qm_new_tablet(env, W, x)
    local holdable = { _clr_type = QM_COMP .. "Holdable", _clr_bases = { [QM_COMP .. "Pickable"] = true, }, }
    local it = W.item(W.P.tablet, { holdable,
        { _clr_type = QM_COMP .. "ItemComponent", DrawHudWhenEquipped = true, GuiFrame = env.new_frame(), }, },
        { hull = W.hulls.cargo, })
    it.Submarine = W.sub
    it.WorldPosition = { X = x or 0, Y = 0, }
    return it, qm_finder_tablet(env, W, it)
end

local function qm_drop_from(ch, it)
    for i = #ch._items, 1, -1 do
        if ch._items[i] == it then table.remove(ch._items, i) end
    end
end

-- The captain's tablet put away into the armory cabinet (no longer held or carried).
local function qm_stow(W)
    W.put_away(W.captain)
    qm_drop_from(W.captain, W.tablet)
    W.in_cabinet(W.tablet)
end

-- A tablet gone from the ship: in no list the scan or the hotkey reads.
local function qm_unlist(W, it)
    W.put_away(W.captain)
    qm_drop_from(W.captain, it)
    for i = #W.sub_items, 1, -1 do
        if W.sub_items[i] == it then table.remove(W.sub_items, i) end
    end
end

local function qm_finder_group(mm)
    return mm.GuiFrame.FindChild("qm_finder_tabs", false)
end

local QM_FINDER_TIPS = {
    ok = "Show this tablet's Item Finder.",
    away = "The Item Finder works only while the tablet is aboard your crew's sub.",
    off = "The Item Finder tab is turned off in the mod settings.",
    none = "No Quartermaster Tablet aboard to use as an Item Finder.",
}

-- Which frame shows (the manifest's or the finder's, by Visible) and the tab buttons' look on both frames: "manifest"
-- or "finder" when everything agrees with that tab, else what disagrees.
local function qm_tab_look(view, mm)
    local tab = view.tab
    local want_manifest = tab == "manifest"
    if view.frame.Visible ~= want_manifest then return "manifest frame Visible " .. tostring(view.frame.Visible) end
    if mm ~= nil and mm.GuiFrame.Visible == want_manifest then return "finder frame Visible " .. tostring(mm.GuiFrame.Visible) end
    local sets = { header = view.tab_buttons, }
    local group = mm ~= nil and qm_finder_group(mm) or nil
    if group ~= nil then
        sets.finder = { manifest = group.FindChild("qm_tab:manifest", false), finder = group.FindChild("qm_tab:finder", false), }
    end
    for name, set in pairs(sets) do
        if set.manifest.Selected ~= want_manifest or set.finder.Selected == want_manifest then
            return name .. " buttons not selected for " .. tab
        end
    end
    return tab
end

run_test("TF1 the tablet's XML: built from a Handheld Itemfinder and an FPGA circuit and back to the itemfinder; an "
    .. "item finder set up like the Handheld Itemfinder's, in the manifest window's frame, both overlapping", function()
    local f = assert(io.open(mod_dir .. "/Items/quartermastertablet.xml", "rb"))
    local xml = f:read("*a"):gsub("<!%-%-.-%-%->", "")
    f:close()
    local decon = xml:match("<Deconstruct[^>]*>(.-)</Deconstruct>") or ""
    local out = {}
    for id in decon:gmatch('<Item%s+identifier="([^"]+)"') do out[#out + 1] = id end
    eq("TF1 deconstructs to the itemfinder", table.concat(out, ","), "handhelditemfinder")
    eq("TF1 one of it", decon:find("amount", 1, true), nil)
    local comp_attrs, comp_body = xml:match("<ItemComponent%s+([^>]-)>(.-)</ItemComponent>")
    local mm_attrs, mm_body = xml:match("<MiniMap%s+([^>]-)>(.-)</MiniMap>")
    check("TF1 a MiniMap", mm_attrs ~= nil)
    mm_attrs, mm_body = mm_attrs or "", mm_body or ""
    -- The Handheld Itemfinder's MiniMap (assistant_talent_items.xml:83): the item finder only, drawn while held;
    -- plus isusableoutsideplayersub, so it searches while nobody holds it (MiniMap.cs:168-187).
    for _, kv in ipairs({ { "enableitemfinder", "true", }, { "enablehullcondition", "false", },
        { "EnableElectricalView", "false", }, { "EnableHullStatus", "false", }, { "drawhudwhenequipped", "true", },
        { "displaybordersize", "-0.1", }, { "characterusable", "false", }, { "allowuioverlap", "true", },
        { "isusableoutsideplayersub", "true", }, }) do
        eq("TF1 MiniMap " .. kv[1], mm_attrs:match("%f[%w]" .. kv[1] .. '="([^"]+)"'), kv[2])
    end
    eq("TF1 no power drawn (Powered.Voltage is 1 with no consumption)", mm_attrs:lower():find("powerconsumption", 1, true), nil)
    eq("TF1 the manifest window may overlap it", comp_attrs and comp_attrs:match('allowuioverlap="([^"]+)"'), "true")
    local frame = comp_body and comp_body:match("<GuiFrame%s+([^>]-)/>")
    check("TF1 the manifest's frame", frame ~= nil)
    eq("TF1 the finder's frame: the same size and place", mm_body:match("<GuiFrame%s+([^>]-)/>"), frame)
    check("TF1 the ItemComponent stays before the MiniMap", (xml:find("<ItemComponent", 1, true) or 1e9)
        < (xml:find("<MiniMap", 1, true) or 0))
end)

run_test("TF2 the tablet's finder counts only on a sub of the player's team: the rule, the tab and Locate's device "
    .. "check (a tablet at an outpost is neither)", function()
    local env = new_env({ multiplayer = false, })
    env.load_mod()
    local allowed = Quartermaster.tablet.locate.is_tablet_finder_allowed
    local ctl = { TeamID = "Team1", }
    eq("TF2 on the player's team's sub", allowed({ Submarine = { TeamID = "Team1", }, }, ctl), true)
    eq("TF2 on no sub", allowed({ Submarine = nil, }, ctl), false)
    eq("TF2 on another team's sub", allowed({ Submarine = { TeamID = "FriendlyNPC", }, }, ctl), false)
    eq("TF2 teams as numbers (an enum not registered)", allowed({ Submarine = { TeamID = 1, }, }, { TeamID = 1, }), true)
    eq("TF2 no tablet", allowed(nil, ctl), false)
    eq("TF2 no character", allowed({ Submarine = { TeamID = "Team1", }, }, nil), false)

    -- The captain at an outpost, holding the tablet: its finder could search there (isusableoutsideplayersub) and
    -- the outpost finds it, but the rule refuses it, for the tab and for Locate.
    local W, mm = qm_tf_world(env)
    local outpost = { _clr_type = "Barotrauma.Submarine", TeamID = "FriendlyNPC", }
    function outpost.IsEntityFoundOnThisSub(entity) return entity.Submarine == outpost end
    W.captain.Submarine = outpost
    W.tablet.Submarine = outpost
    qm_think(env)
    local view = qm_tablet_view(W)
    eq("TF2 outpost: the tab greyed", view.tab_buttons.finder.Enabled, false)
    eq("TF2 outpost: why", qm_tip(view.tab_buttons.finder), QM_FINDER_TIPS.away)
    eq("TF2 outpost: no device for Locate", qm_locate_look(view, "revolver"), "none")
    qm_click_locate(env, view, "revolver")
    eq("TF2 outpost: the tablet's finder not searched", #mm.searches, 0)
    eq("TF2 outpost: the window stays on the Manifest", qm_tab_look(view, mm), "manifest")

    -- Back aboard: both.
    W.captain.Submarine = W.sub
    W.tablet.Submarine = W.sub
    qm_refresh(env)
    eq("TF2 aboard: the tab live", view.tab_buttons.finder.Enabled, true)
    eq("TF2 aboard: its tooltip", qm_tip(view.tab_buttons.finder), QM_FINDER_TIPS.ok)
    eq("TF2 aboard: Locate ready", qm_locate_look(view, "revolver"), "ready")
    qm_click_locate(env, view, "revolver")
    eq("TF2 aboard: the tablet's finder searched", #mm.searches, 1)
    eq("TF2 nothing logged", #qm_tablet_logs(env), 0)
end)

run_test("TF3 a held tablet's window: Manifest and Item Finder tabs; one frame shown at a time, at the same place; the "
    .. "finder's tab buttons back after its GUI is rebuilt; greyed with why; opens on the Manifest", function()
    local env = new_env({ multiplayer = false, })
    env.load_mod()
    local W, mm = qm_tf_world(env)
    qm_think(env)
    local view = qm_tablet_view(W)
    eq("TF3 the manifest in the ItemComponent's frame", view.frame, W.frame)
    eq("TF3 not in the finder's", qm_roots(mm.GuiFrame), 0)
    local tabs = view.tab_buttons
    eq("TF3 header tab: Manifest", tabs.manifest.UserData, "qm_tab:manifest")
    eq("TF3 header tab: Item Finder", tabs.finder.UserData, "qm_tab:finder")
    eq("TF3 the tab style", tabs.finder.Style, "GUITabButton")
    eq("TF3 the tab texts", tabs.manifest.Text.Value .. "|" .. tabs.finder.Text.Value, "Manifest|Item Finder")
    eq("TF3 opens on the Manifest, the finder hidden", qm_tab_look(view, mm), "manifest")
    eq("TF3 the Item Finder tab live", tabs.finder.Enabled, true)
    eq("TF3 its tooltip", qm_tip(tabs.finder), QM_FINDER_TIPS.ok)
    local group = qm_finder_group(mm)
    check("TF3 the finder's frame carries the tab buttons", group ~= nil)
    eq("TF3 top right", group.RectTransform.Anchor, "TopRight")

    -- To the Item Finder: the manifest hidden, the finder shown where the manifest was.
    W.frame.RectTransform.ScreenSpaceOffset = { X = 40, Y = -20, }
    eq("TF3 a tab click is handled", tabs.finder.OnClicked(), true)
    qm_frame(env)
    eq("TF3 the Item Finder shown", qm_tab_look(view, mm), "finder")
    eq("TF3 at the manifest's place", mm.GuiFrame.RectTransform.ScreenSpaceOffset.X, 40)
    -- The finder's GUI built again (MiniMap.cs:223-225, :731-733): its children cleared; the next frame puts the
    -- same buttons back.
    mm.GuiFrame.ClearChildren()
    qm_frame(env)
    eq("TF3 the tab buttons back on the rebuilt finder", qm_finder_group(mm), group)
    eq("TF3 once", #mm.GuiFrame._children, 1)
    eq("TF3 still on the Item Finder", qm_tab_look(view, mm), "finder")
    -- Back with the finder's own Manifest button, the manifest where the finder was dragged to.
    mm.GuiFrame.RectTransform.ScreenSpaceOffset = { X = 5, Y = 6, }
    local deselects = mm.priv.searchBar.deselects
    group.FindChild("qm_tab:manifest", false).OnClicked()
    qm_frame(env)
    eq("TF3 the Manifest from the finder's button", qm_tab_look(view, mm), "manifest")
    eq("TF3 at the finder's place", W.frame.RectTransform.ScreenSpaceOffset.Y, 6)
    check("TF3 the finder's search bar let go", mm.priv.searchBar.deselects > deselects)

    -- The tablet off the crew's sub: greyed with why, and an open Item Finder tab goes back to the Manifest.
    tabs.finder.OnClicked()
    W.tablet.Submarine = W.other_sub
    qm_frame(env)
    eq("TF3 away: back on the Manifest", qm_tab_look(view, mm), "manifest")
    eq("TF3 away: greyed", tabs.finder.Enabled, false)
    eq("TF3 away: the finder's own button greyed too", group.FindChild("qm_tab:finder", false).Enabled, false)
    eq("TF3 away: why", qm_tip(tabs.finder), QM_FINDER_TIPS.away)
    tabs.finder.OnClicked()
    eq("TF3 away: a click changes nothing", qm_tab_look(view, mm), "manifest")
    W.tablet.Submarine = W.sub
    qm_frame(env)
    eq("TF3 aboard again: live", tabs.finder.Enabled, true)

    -- The switch off: greyed with why, back on the Manifest.
    tabs.finder.OnClicked()
    env.settings.FinderTab.Value = false
    qm_frame(env)
    eq("TF3 off: back on the Manifest", qm_tab_look(view, mm), "manifest")
    eq("TF3 off: greyed", tabs.finder.Enabled, false)
    eq("TF3 off: why", qm_tip(tabs.finder), QM_FINDER_TIPS.off)
    env.settings.FinderTab.Value = true
    qm_frame(env)
    eq("TF3 on again: live", tabs.finder.Enabled, true)

    -- The close button hides both; put away and held again it opens on the Manifest.
    tabs.finder.OnClicked()
    qm_find(view.root, "qm_close").OnClicked()
    eq("TF3 closed: the manifest hidden", W.frame.Visible, false)
    eq("TF3 closed: the finder hidden", mm.GuiFrame.Visible, false)
    W.put_away(W.captain)
    qm_frame(env)
    W.hold(W.captain, W.tablet)
    qm_frame(env)
    eq("TF3 held again: on the Manifest", qm_tab_look(view, mm), "manifest")
    tabs.finder.OnClicked()
    W.put_away(W.captain)
    qm_frame(env)
    W.hold(W.captain, W.tablet)
    qm_frame(env)
    eq("TF3 put away on the Item Finder, held again: on the Manifest", qm_tab_look(view, mm), "manifest")

    -- A tablet with no finder (made by an older version of the mod, or redefined): greyed, nothing logged.
    local env2 = new_env({ multiplayer = false, })
    env2.load_mod()
    local W2 = qm_locate_world(env2)
    qm_think(env2)
    local view2 = qm_tablet_view(W2)
    eq("TF3 no finder: greyed", view2.tab_buttons.finder.Enabled, false)
    eq("TF3 no finder: why", qm_tip(view2.tab_buttons.finder), QM_FINDER_TIPS.none)
    view2.tab_buttons.finder.OnClicked()
    eq("TF3 no finder: stays on the Manifest", qm_tab_look(view2, nil), "manifest")
    eq("TF3 nothing logged", #qm_tablet_logs(env) + #qm_tablet_logs(env2), 0)
end)

run_test("TF4 the hotkey's window on the Item Finder tab: its tablet's finder added and updated each frame by the mod "
    .. "(UpdateHUD with the player, the frame's time and the game's camera), its tab buttons put back, opens on the Manifest",
    function()
    local env = new_env({ multiplayer = false, })
    env.load_mod()
    local W, mm = qm_tf_world(env)
    qm_stow(W)
    local cam = { _clr_type = "Barotrauma.Camera", }
    Game.GameScreen = { Cam = cam, }
    qm_press(env)
    qm_think(env)
    local view = Quartermaster.tablet.get_hotkey_view()
    check("TF4 open", view ~= nil and qm_hotkey_open() == true)
    eq("TF4 the window's tablet: the one in the cabinet", Quartermaster.tablet.get_hotkey_tablet(), W.tablet)
    eq("TF4 on the Manifest", qm_tab_look(view, mm), "manifest")
    check("TF4 the manifest drawn", qm_shown(env, view.frame))
    eq("TF4 the finder not added", mm.gui_adds, 0)
    eq("TF4 nor updated", #mm.hud_updates, 0)

    view.tab_buttons.finder.OnClicked()
    qm_frame(env)
    eq("TF4 the Item Finder tab", qm_tab_look(view, mm), "finder")
    check("TF4 the finder drawn", qm_shown(env, mm.GuiFrame))
    check("TF4 the manifest not drawn", not qm_shown(env, view.frame))
    eq("TF4 updated once this frame", #mm.hud_updates, 1)
    local u = mm.hud_updates[1]
    eq("TF4 for the player", u.character, W.captain)
    eq("TF4 with the game screen's camera", u.cam, cam)
    eq("TF4 a frame's time when the think hook gives none", u.dt, Quartermaster.tablet.DEFAULT_DT)
    env.gui_update_list = {}
    env.call_patched("Barotrauma.GameScreen", "AddToGUIUpdateList", { _clr_type = "Barotrauma.GameScreen", }, {},
        function() return nil end)
    env.hooks.think["Quartermaster.tablet"](0.05)
    eq("TF4 the think hook's frame time", mm.hud_updates[2].dt, 0.05)
    for _ = 1, 5 do qm_frame(env) end
    eq("TF4 once a frame", #mm.hud_updates, 7)
    eq("TF4 added once a frame", mm.gui_adds, 7)

    -- The finder builds its GUI again (its frame's size changed, MiniMap.cs:731-733) inside UpdateHUD: the tab
    -- buttons are back on the same frame.
    local group = qm_finder_group(mm)
    mm.recreate_gui = true
    qm_frame(env)
    eq("TF4 rebuilt: the tab buttons back the same frame", qm_finder_group(mm), group)
    group.FindChild("qm_tab:manifest", false).OnClicked()
    qm_frame(env)
    eq("TF4 back on the Manifest", qm_tab_look(view, mm), "manifest")
    check("TF4 the manifest drawn again", qm_shown(env, view.frame) and not qm_shown(env, mm.GuiFrame))
    local updates = #mm.hud_updates
    for _ = 1, 3 do qm_frame(env) end
    eq("TF4 not updated on the Manifest", #mm.hud_updates, updates)

    -- Closed on the Item Finder, it opens again on the Manifest.
    view.tab_buttons.finder.OnClicked()
    qm_frame(env)
    qm_press(env)
    eq("TF4 closed", qm_hotkey_open(), false)
    eq("TF4 closed: the finder hidden", mm.GuiFrame.Visible, false)
    qm_press(env)
    eq("TF4 reopened on the Manifest", qm_tab_look(view, mm), "manifest")
    eq("TF4 nothing logged", #qm_tablet_logs(env), 0)
end)

run_test("TF5 Locate uses the window's own tablet finder first and shows its Item Finder tab; else as before", function()
    -- A held tablet, with an item finder the captain also carries and a status monitor.
    local env = new_env({ multiplayer = false, })
    env.load_mod()
    local W, mm = qm_tf_world(env)
    local _, carried = W.finder(W.captain, 0, { framed = true, })
    local _, monitor = W.monitor(0, { framed = true, })
    qm_think(env)
    local view = qm_tablet_view(W)
    eq("TF5 held: the click handled", qm_click_locate(env, view, "revolver"), true)
    eq("TF5 held: the tablet's finder searched", table.concat(mm.searches, ","), "Revolver")
    eq("TF5 held: not the carried finder", #carried.searches, 0)
    eq("TF5 held: nor the monitor", #monitor.searches, 0)
    eq("TF5 held: the Item Finder tab shown", qm_tab_look(view, mm), "finder")
    eq("TF5 held: located", Quartermaster.tablet.locate.located_pid(), "revolver")

    -- The hotkey's window: its tablet in the cabinet comes before the monitor.
    env = new_env({ multiplayer = false, })
    env.load_mod()
    W, mm = qm_tf_world(env)
    qm_stow(W)
    _, monitor = W.monitor(0, { framed = true, })
    qm_press(env)
    qm_think(env)
    local hv = Quartermaster.tablet.get_hotkey_view()
    qm_click_locate(env, hv, "divingknife")
    eq("TF5 hotkey: its tablet's finder searched", table.concat(mm.searches, ","), "Diving Knife")
    eq("TF5 hotkey: not the monitor", #monitor.searches, 0)
    eq("TF5 hotkey: the Item Finder tab", qm_tab_look(hv, mm), "finder")
    qm_frame(env)
    check("TF5 hotkey: the finder drawn", qm_shown(env, mm.GuiFrame))

    -- No tablet finder (an older tablet): the monitor, the tab unchanged.
    env = new_env({ multiplayer = false, })
    env.load_mod()
    W = qm_locate_world(env)
    _, monitor = W.monitor(0, { framed = true, })
    qm_think(env)
    view = qm_tablet_view(W)
    qm_click_locate(env, view, "revolver")
    eq("TF5 no tablet finder: the monitor searched", #monitor.searches, 1)
    eq("TF5 no tablet finder: on the Manifest", view.tab, "manifest")

    -- The Item Finder tab off: the tablet's finder is never searched (it would not be seen).
    env = new_env({ multiplayer = false, })
    env.load_mod()
    env.settings.FinderTab.Value = false
    W, mm = qm_tf_world(env)
    _, monitor = W.monitor(0, { framed = true, })
    qm_think(env)
    view = qm_tablet_view(W)
    qm_click_locate(env, view, "revolver")
    eq("TF5 tab off: the monitor searched", #monitor.searches, 1)
    eq("TF5 tab off: not the tablet's finder", #mm.searches, 0)
    eq("TF5 tab off: on the Manifest", qm_tab_look(view, mm), "manifest")
    eq("TF5 nothing logged", #qm_tablet_logs(env), 0)
end)

run_test("TF6 the switches, read live: LocateButton hides the column (its width back to the split); FinderTab off "
    .. "reads no tablet; StoreQualityLines off leaves the store as vanilla", function()
    local env = new_env({ multiplayer = false, })
    env.load_mod()
    local W, mm = qm_tf_world(env)
    W.monitor(500, { framed = true, })
    qm_think(env)
    local view = qm_tablet_view(W)
    -- Locate on the monitor (the Item Finder tab off for the click), then the Locate switch off.
    env.settings.FinderTab.Value = false
    qm_frame(env)
    qm_click_locate(env, view, "divingknife")
    env.settings.FinderTab.Value = true
    eq("TF6 located", Quartermaster.tablet.locate.located_pid(), "divingknife")
    local locate = Quartermaster.tablet.locate
    local real_check, checks = locate.check, 0
    locate.check = function(...) checks = checks + 1 return real_check(...) end
    env.settings.LocateButton.Value = false
    qm_frame(env)
    eq("TF6 Locate off: no button", qm_locate_button(view, "revolver"), nil)
    local row = qm_find(view.list.Content, "qm_row:revolver")
    local width = row._children[1].RectTransform.NonScaledSize.X
    eq("TF6 Locate off: the split takes its width", row.FindChild("qm_split", true).RectTransform.NonScaledSize.X,
        math.floor(width * 0.44))
    eq("TF6 Locate off: the located row dropped", locate.located_pid(), nil)
    checks = 0
    for _ = 1, 5 do qm_frame(env) end
    eq("TF6 Locate off: not checked per frame", checks, 0)
    env.settings.LocateButton.Value = true
    qm_frame(env)
    eq("TF6 Locate on again: the buttons back", qm_locate_look(view, "revolver"), "ready")
    locate.check = real_check

    -- FinderTab off: no tablet read per frame.
    local real_allowed, reads = locate.is_tablet_finder_allowed, 0
    locate.is_tablet_finder_allowed = function(...) reads = reads + 1 return real_allowed(...) end
    for _ = 1, 5 do qm_frame(env) end
    check("TF6 FinderTab on: read each frame", reads >= 5, reads)
    env.settings.FinderTab.Value = false
    qm_frame(env)
    reads = 0
    for _ = 1, 5 do qm_frame(env) end
    eq("TF6 FinderTab off: no tablet read", reads, 0)
    eq("TF6 FinderTab off: greyed", view.tab_buttons.finder.Enabled, false)
    locate.is_tablet_finder_allowed = real_allowed
    eq("TF6 the finder hidden", mm.GuiFrame.Visible, false)

    -- StoreQualityLines: off, the sell list has no quality lines and the sale is not steered; on, both come back.
    local function store_case(lines_on)
        local e = new_env({ multiplayer = false, start_time = 100, })
        e.load_mod()
        local knife = e.new_prefab("divingknife", 29, false)
        local store_info = e.new_store_info("merchant_tf6", 5000)
        local w = e.new_world(store_info, {
            e.new_item(knife, { id = 351, quality = 0, condition = 100, }),
            e.new_item(knife, { id = 352, quality = 3, condition = 95, }),
        }, {})
        w.store_raw.RefreshStoreSellList()
        local r = find_row(w.store_raw.storeSellList.Content, knife)
        -- The Masterwork chosen while the lines are on.
        r.FindChild("sbq_quality_group", false)._children[2].FindChild("sbq_q_plus", false).OnClicked()
        e.settings.StoreQualityLines.Value = lines_on
        w.store_raw.UpdateOwnedItems()
        w.store_raw.RefreshStoreSellList()
        r = find_row(w.store_raw.storeSellList.Content, knife)
        local group = r.FindChild("sbq_quality_group", false)
        local owned = r.FindChild("owned", true).Text.SanitizedValue
        w.store_raw.SellItems(e.StoreTab.Sell)
        return group, owned, e.removed_queue[1] and e.removed_queue[1].ID
    end
    local group, owned, sold = store_case(false)
    eq("TF6 lines off: no quality lines", group, nil)
    eq("TF6 lines off: the vanilla owned text", owned, "Owned: 2")
    eq("TF6 lines off: the sale as vanilla (first copy)", sold, 351)
    group, owned, sold = store_case(true)
    check("TF6 lines on: the quality lines", group ~= nil)
    eq("TF6 lines on: the split owned text", owned, "Owned: 2 (1 Normal, 1 Masterwork)")
    eq("TF6 lines on: the chosen Masterwork sold", sold, 352)
    eq("TF6 nothing logged", #qm_tablet_logs(env), 0)
end)

run_test("TX1 English.xml has this round's texts as the code says them when the file has none", function()
    local tf = assert(io.open(mod_dir .. "/Texts/English.xml", "rb"))
    local english = tf:read("*a")
    tf:close()
    local want = {
        selloutpost = "Selling works only while the sub is docked at a friendly outpost with a store.",
        sellreadfailed = "Could not read what can be sold. See the console (F3).",
        sellpartial = "Sold [count] items for [money], then the sale stopped. See the console (F3).",
        sellpartialsent = "Sale sent: [count] items for [money], then the sale stopped. See the console (F3).",
        sellnotsent = "Sold [count] items for [money] here, but the sale could not be sent to the server. See the console "
            .. "(F3).",
        selloffer = "The offer changed, so nothing was sold. Click Sell again.",
        sellsuggesttooltip = "Fill the cart with the crafting materials beyond what is worth keeping, and show only the "
            .. "items in the cart. Other rows are left as they are; Show all brings back the whole list and Clear empties the "
            .. "cart. Nothing is sold until you click Sell.",
        sellshowall = "Show all",
        sellshowalltooltip = "Show every item that can be sold again. The cart is kept.",
        sellsuggestnone = "Nothing to suggest.",
        tabletlookupfailed = "Could not look for a Quartermaster Tablet. See the console (F3).",
        organizefloor = "Organize: [count] items could not be put back and are on the floor. See the console (F3).",
        locatenodevice = "Needs a powered status monitor on this sub, an item finder you carry, or a Quartermaster "
            .. "Tablet aboard with its Item Finder tab on.",
        organize = "Organize: keep the best stack of each item here, put the extras in the containers in the bottom "
            .. "slots, and sort by [order].",
        organizesort = "Sort order: [order]. Click for the next order; sorts this cabinet again at once.",
    }
    for tag, text in pairs(want) do
        eq("TX1 " .. tag, english:match("<quartermaster%." .. tag .. ">([^<]*)</quartermaster%." .. tag .. ">"), text)
    end
end)

run_test("TF7b a tablet lookup that throws is logged once and said as such, not as no tablet aboard", function()
    local env = new_env({ multiplayer = false, })
    env.load_mod()
    local W = qm_tf_world(env)
    qm_unlist(W, W.tablet)
    local main = Submarine.MainSub
    main.GetItems = function() error("simulated lookup failure", 0) end
    qm_press(env)
    check("TF7b no window", qm_hotkey_open() ~= true)
    eq("TF7b said", env.messages[#env.messages] and env.messages[#env.messages].text,
        "Could not look for a Quartermaster Tablet. See the console (F3).")
    eq("TF7b logged once", qm_count_logs(env, "hotkey tablet", "simulated lookup failure"), 1)
end)

run_test("TF7 the hotkey needs a tablet aboard: in a cabinet, on a docked same-team sub, or carried anywhere; the "
    .. "player's own first, else the nearest; a message once per press without one; closes when it goes; no walk per frame",
    function()
    local env = new_env({ multiplayer = false, })
    env.load_mod()
    local W, mm = qm_tf_world(env)
    local patches = env.count_patches()
    -- No tablet aboard.
    qm_unlist(W, W.tablet)
    qm_press(env)
    check("TF7 none: no window", qm_hotkey_open() ~= true)
    eq("TF7 none: no patch", env.count_patches(), patches)
    eq("TF7 none: one message", #env.messages, 1)
    eq("TF7 none: its text", env.messages[1] and env.messages[1].text, "A Quartermaster Tablet is needed aboard.")
    local c = env.messages[1] and env.messages[1].color or {}
    eq("TF7 none: the game's red (GUIStyle.Red)", table.concat({ c.R, c.G, c.B, c.A, }, ","), "245,105,105,255")
    for _ = 1, 3 do qm_frame(env) end
    eq("TF7 none: once per press", #env.messages, 1)
    qm_press(env)
    eq("TF7 none: a second press, a second message", #env.messages, 2)

    -- On another team's sub: not aboard.
    W.sub_items[#W.sub_items + 1] = W.tablet
    W.in_cabinet(W.tablet)
    W.tablet.Submarine = W.other_sub
    qm_press(env)
    check("TF7 another team's sub: no window", qm_hotkey_open() ~= true)
    eq("TF7 another team's sub: the message", #env.messages, 3)
    -- On a docked sub of the same team: aboard (as Locate counts it).
    W.tablet.Submarine = W.docked_sub
    W.docked_items[#W.docked_items + 1] = W.tablet
    for i = #W.sub_items, 1, -1 do
        if W.sub_items[i] == W.tablet then table.remove(W.sub_items, i) end
    end
    qm_press(env)
    eq("TF7 docked same-team sub: open", qm_hotkey_open(), true)
    eq("TF7 docked: its tablet", Quartermaster.tablet.get_hotkey_tablet(), W.tablet)
    eq("TF7 opened: no message", #env.messages, 3)
    qm_press(env)

    -- The nearest of two in cabinets; the one the captain carries before both.
    W.docked_items = {}
    W.sub_items[#W.sub_items + 1] = W.tablet
    W.tablet.Submarine = W.sub
    W.tablet.WorldPosition = { X = 900, Y = 0, }
    local near = qm_new_tablet(env, W, 100)
    W.in_cabinet(near)
    near.WorldPosition = { X = 100, Y = 0, }
    qm_press(env)
    eq("TF7 the nearest", Quartermaster.tablet.get_hotkey_tablet(), near)
    qm_press(env)
    W.give(W.captain, W.tablet)
    qm_press(env)
    eq("TF7 the player's own first", Quartermaster.tablet.get_hotkey_tablet(), W.tablet)
    qm_press(env)
    -- Carried, it counts off the sub too.
    W.captain.Submarine = nil
    qm_press(env)
    eq("TF7 carried while outside: open", qm_hotkey_open(), true)
    qm_press(env)
    W.captain.Submarine = W.sub
    qm_drop_from(W.captain, W.tablet)
    W.in_cabinet(W.tablet)

    -- Open: no item walk per frame; the tablet checked at most once a second.
    qm_unlist(W, near)
    qm_press(env)
    qm_think(env)
    eq("TF7 open on the cabinet's tablet", Quartermaster.tablet.get_hotkey_tablet(), W.tablet)
    local scans, owner_reads = W.sub_scans, 0
    local finds = 0
    local real_find = W.captain.Inventory.FindAllItems
    W.captain.Inventory.FindAllItems = function(...) finds = finds + 1 return real_find(...) end
    local real_owner = W.tablet.GetRootInventoryOwner
    W.tablet.GetRootInventoryOwner = function() owner_reads = owner_reads + 1 return real_owner() end
    for _ = 1, 30 do qm_frame(env) end
    eq("TF7 open: no sub walk per frame", W.sub_scans, scans)
    eq("TF7 open: no inventory walk per frame", finds, 0)
    eq("TF7 open: the tablet not checked within the second", owner_reads, 0)
    env.advance(env.now + Quartermaster.tablet.TABLET_CHECK_INTERVAL)
    qm_frame(env)
    check("TF7 open: checked after a second", owner_reads >= 1, owner_reads)
    W.tablet.GetRootInventoryOwner = real_owner
    W.captain.Inventory.FindAllItems = real_find

    -- Leaving the sub closes it within a second; removed closes it at once.
    W.tablet.Submarine = W.other_sub
    qm_frame(env)
    eq("TF7 left the sub: open until checked", qm_hotkey_open(), true)
    env.advance(env.now + Quartermaster.tablet.TABLET_CHECK_INTERVAL)
    qm_frame(env)
    eq("TF7 left the sub: closed within a second", qm_hotkey_open(), false)
    W.tablet.Submarine = W.sub
    qm_press(env)
    eq("TF7 back: open", qm_hotkey_open(), true)
    W.tablet.Removed = true
    qm_frame(env)
    eq("TF7 removed: closed at once", qm_hotkey_open(), false)
    W.tablet.Removed = false

    -- HotkeyNeedsTablet off: opens with no tablet, the Item Finder greyed; a tablet the count finds later makes it live.
    env.settings.HotkeyNeedsTablet.Value = false
    qm_unlist(W, W.tablet)
    local messages = #env.messages
    qm_press(env)
    qm_think(env)
    eq("TF7 needs off: open without a tablet", qm_hotkey_open(), true)
    eq("TF7 needs off: no message", #env.messages, messages)
    local hv = Quartermaster.tablet.get_hotkey_view()
    eq("TF7 needs off: the Item Finder greyed", hv.tab_buttons.finder.Enabled, false)
    eq("TF7 needs off: why", qm_tip(hv.tab_buttons.finder), QM_FINDER_TIPS.none)
    W.sub_items[#W.sub_items + 1] = W.tablet
    qm_refresh(env)
    qm_frame(env)
    eq("TF7 needs off: the tablet the count found", Quartermaster.tablet.get_hotkey_tablet(), W.tablet)
    eq("TF7 needs off: the Item Finder live", hv.tab_buttons.finder.Enabled, true)
    hv.tab_buttons.finder.OnClicked()
    qm_frame(env)
    check("TF7 needs off: the finder drawn", qm_shown(env, mm.GuiFrame))
    eq("TF7 nothing logged", #qm_tablet_logs(env), 0)
end)

run_test("TF8 the Item Finder tab turned off drops at once a row located on a tablet's finder, its search cleared; a row "
    .. "located on a status monitor stays", function()
    local env = new_env({ multiplayer = false, })
    env.load_mod()
    local W, mm = qm_tf_world(env)
    local _, monitor = W.monitor(0, { framed = true, })
    qm_think(env)
    local view = qm_tablet_view(W)
    qm_click_locate(env, view, "revolver")
    eq("TF8 located on the tablet's finder", #mm.searches, 1)
    eq("TF8 located", Quartermaster.tablet.locate.located_pid(), "revolver")
    env.settings.FinderTab.Value = false
    qm_frame(env)
    eq("TF8 off: the row dropped at once", Quartermaster.tablet.locate.located_pid(), nil)
    eq("TF8 off: the tablet's search cleared", mm.priv.searchedPrefab, nil)
    check("TF8 off: the row no longer shows located", qm_locate_look(view, "revolver") ~= "located")
    -- A row located on the monitor is not the tablet's: it stays.
    qm_refresh(env)
    qm_click_locate(env, view, "divingknife")
    eq("TF8 off: located on the monitor", #monitor.searches, 1)
    for _ = 1, 3 do qm_frame(env) end
    eq("TF8 off: the monitor's row stays", Quartermaster.tablet.locate.located_pid(), "divingknife")
    eq("TF8 nothing logged", #qm_tablet_logs(env), 0)
end)

run_test("TF9 the hotkey's window on a tablet the player holds: the game already updates that finder (an equipped "
    .. "item's HUD, GameScreen.cs:762-778), so the mod does not update it again; put away, the mod does", function()
    local env = new_env({ multiplayer = false, })
    env.load_mod()
    local W, mm = qm_tf_world(env)
    qm_think(env)
    -- The held tablet's window closed with its close button, then the hotkey: its tablet is the held one.
    qm_find(qm_tablet_view(W).root, "qm_close").OnClicked()
    qm_press(env)
    qm_think(env)
    local hv = Quartermaster.tablet.get_hotkey_view()
    eq("TF9 open on the held tablet", qm_hotkey_open() and Quartermaster.tablet.get_hotkey_tablet(), W.tablet)
    hv.tab_buttons.finder.OnClicked()
    for _ = 1, 4 do qm_frame(env) end
    eq("TF9 held: the Item Finder tab", qm_tab_look(hv, mm), "finder")
    check("TF9 held: added (the game's list keeps one copy, GUI.cs:809-822)", qm_shown(env, mm.GuiFrame))
    eq("TF9 held: not updated by the mod", #mm.hud_updates, 0)
    W.put_away(W.captain)
    for _ = 1, 3 do qm_frame(env) end
    eq("TF9 put away: updated by the mod once a frame", #mm.hud_updates, 3)
    eq("TF9 nothing logged", #qm_tablet_logs(env), 0)
end)

run_test("TF10 the hotkey's tablet counts from the crew's sub, wherever the player is; not one an enemy carries, nor for "
    .. "a character of another team", function()
    local env = new_env({ multiplayer = false, })
    env.load_mod()
    local W = qm_tf_world(env)
    qm_stow(W)
    -- The player on a docked outpost, the tablet in the crew's cabinet: opens, and stays open.
    local outpost = { _clr_type = "Barotrauma.Submarine", TeamID = "FriendlyNPC", }
    function outpost.IsEntityFoundOnThisSub(entity) return entity.Submarine == outpost end
    W.captain.Submarine = outpost
    qm_press(env)
    eq("TF10 on the outpost: open", qm_hotkey_open(), true)
    eq("TF10 on the outpost: the cabinet's tablet", Quartermaster.tablet.get_hotkey_tablet(), W.tablet)
    for _ = 1, 3 do
        env.advance(env.now + Quartermaster.tablet.TABLET_CHECK_INTERVAL)
        qm_frame(env)
    end
    eq("TF10 on the outpost: stays open", qm_hotkey_open(), true)
    W.captain.Submarine = nil
    env.advance(env.now + Quartermaster.tablet.TABLET_CHECK_INTERVAL)
    qm_frame(env)
    eq("TF10 outside in the water: stays open", qm_hotkey_open(), true)
    qm_press(env)
    W.captain.Submarine = W.sub

    -- An enemy boarder carries the tablet aboard: not the crew's.
    W.outsider.TeamID = "Team2"
    W.tablet.Container = nil
    W.give(W.outsider, W.tablet)
    local messages = #env.messages
    qm_press(env)
    check("TF10 an enemy carries it: no window", qm_hotkey_open() ~= true)
    eq("TF10 an enemy carries it: the message", #env.messages, messages + 1)
    qm_drop_from(W.outsider, W.tablet)
    W.in_cabinet(W.tablet)
    qm_press(env)
    eq("TF10 back in the cabinet: open", qm_hotkey_open(), true)
    qm_press(env)

    -- Controlling a character of another team aboard the crew's sub: the crew's tablet does not count for them.
    Character.Controlled = W.outsider
    qm_press(env)
    check("TF10 another team's character: no window", qm_hotkey_open() ~= true)
    Character.Controlled = W.captain
    eq("TF10 nothing logged", #qm_tablet_logs(env), 0)
end)

run_test("TF14 from a docked outpost the hotkey window's Locate runs on its tablet's finder and stays located", function()
    local env = new_env({ multiplayer = false, })
    env.load_mod()
    local W, mm = qm_tf_world(env)
    qm_stow(W)
    local outpost = { _clr_type = "Barotrauma.Submarine", TeamID = "FriendlyNPC", }
    function outpost.IsEntityFoundOnThisSub(entity) return entity.Submarine == outpost end
    W.captain.Submarine = outpost
    qm_press(env)
    qm_think(env)
    local hv = Quartermaster.tablet.get_hotkey_view()
    qm_click_locate(env, hv, "divingknife")
    eq("TF14 its tablet's finder searched", table.concat(mm.searches, ","), "Diving Knife")
    eq("TF14 located", Quartermaster.tablet.locate.located_pid(), "divingknife")
    env.advance(env.now + 0.6)
    qm_frame(env)
    eq("TF14 still located after the grace time", Quartermaster.tablet.locate.located_pid(), "divingknife")
    eq("TF14 nothing logged", #qm_tablet_logs(env), 0)
end)

run_test("TF11 the no-tablet message failing is logged once and leaves the hotkey on", function()
    local env = new_env({ multiplayer = false, })
    env.load_mod()
    local W = qm_tf_world(env)
    qm_unlist(W, W.tablet)
    local real = GUI.AddMessage
    GUI.AddMessage = function() error("simulated AddMessage failure") end
    qm_press(env)
    qm_press(env)
    GUI.AddMessage = real
    eq("TF11 logged once", qm_count_logs(env, "simulated AddMessage failure"), 1)
    W.sub_items[#W.sub_items + 1] = W.tablet
    W.in_cabinet(W.tablet)
    qm_press(env)
    eq("TF11 the hotkey still works", qm_hotkey_open(), true)
end)

run_test("TF12 the hotkey window's tablet found later by the count: one the player carries before a nearer one", function()
    local env = new_env({ multiplayer = false, })
    env.load_mod()
    env.settings.HotkeyNeedsTablet.Value = false
    local W = qm_tf_world(env)
    qm_unlist(W, W.tablet)
    qm_press(env)
    qm_think(env)
    eq("TF12 open with no tablet", Quartermaster.tablet.get_hotkey_tablet(), nil)
    local near = qm_new_tablet(env, W, 0)
    W.in_cabinet(near)
    W.sub_items[#W.sub_items + 1] = W.tablet
    W.give(W.captain, W.tablet)
    W.tablet.WorldPosition = { X = 900, Y = 0, }
    W.captain.WorldPosition = { X = 0, Y = 0, }
    qm_refresh(env)
    qm_frame(env)
    eq("TF12 the carried one", Quartermaster.tablet.get_hotkey_tablet(), W.tablet)
end)

run_test("TF13 StoreQualityLines: turned off with choices on screen, a sale that is the first to notice is still the one "
    .. "shown (then the lines go); turned on again, an open store rebuilds its lists", function()
    local env = new_env({ multiplayer = false, start_time = 100, })
    env.load_mod()
    local knife = env.new_prefab("divingknife", 29, false)
    local store_info = env.new_store_info("merchant_tf13", 5000)
    local w = env.new_world(store_info, {
        env.new_item(knife, { id = 361, quality = 0, condition = 100, }),
        env.new_item(knife, { id = 362, quality = 3, condition = 95, }),
        env.new_item(knife, { id = 363, quality = 0, condition = 100, }),
        env.new_item(knife, { id = 364, quality = 3, condition = 95, }),
    }, {})
    w.store_raw.RefreshStoreSellList()
    local row = find_row(w.store_raw.storeSellList.Content, knife)
    row.FindChild("sbq_quality_group", false)._children[2].FindChild("sbq_q_plus", false).OnClicked()
    env.settings.StoreQualityLines.Value = false
    w.store_raw.SellItems(env.StoreTab.Sell)
    eq("TF13 the sale on screen: the chosen Masterwork", env.removed_queue[1] and env.removed_queue[1].ID, 362)
    eq("TF13 the lines gone after it", row.FindChild("sbq_quality_group", false), nil)
    -- The next sale is vanilla.
    w.store_raw.ModifySellQuantity(env.new_purchased_item(knife, 1), 1)
    w.store_raw.SellItems(env.StoreTab.Sell)
    eq("TF13 the next sale: vanilla (first copy)", env.removed_queue[2] and env.removed_queue[2].ID, 361)
    -- On again: the first callback to notice asks an open store to rebuild its lists.
    w.store_raw.needsRefresh, w.store_raw.needsItemsToSellRefresh = false, false
    w.store_raw.UpdateOwnedItems()
    eq("TF13 still off: no rebuild asked", w.store_raw.needsRefresh, false)
    env.settings.StoreQualityLines.Value = true
    w.store_raw.UpdateOwnedItems()
    eq("TF13 on: a rebuild asked", w.store_raw.needsRefresh, true)
    eq("TF13 on: the sell lists too", w.store_raw.needsItemsToSellRefresh, true)
end)

run_test("TF14b multiplayer StoreQualityLines turned off with a choice on screen: that sale sells the chosen copy, "
    .. "is paid once on every later send, and later vanilla sales never take a copy just sold", function()
    local env = new_env({ multiplayer = true, start_time = 100, server_model = true, })
    env.load_mod()
    local w, row, knife = mp_sub_world(env, "merchant_tf14b")
    plus_on(row, 2).OnClicked()
    env.settings.StoreQualityLines.Value = false
    w.store_raw.SellItems(env.StoreTab.SellSub)
    eq("TF14b the first sale sends the chosen Masterwork", env.all_sends[#env.all_sends].merchant_tf14b[1].id, 404)
    eq("TF14b the server took it", env.server.removed_items[1] and env.server.removed_items[1].ID, 404)
    eq("TF14b paid once", env.server.wallet, 29)
    env.send_campaign_state()
    eq("TF14b a later send pays nothing more", env.server.wallet, 29)
    -- Off now: a vanilla sale of two copies before the server's reply never takes 404 again.
    env.now = 101
    w.cm_raw.SellItems("merchant_tf14b", { env.new_purchased_item(knife, 2), }, env.StoreTab.SellSub)
    env.send_campaign_state()
    local ids = {}
    for _, it in ipairs(env.server.removed_items) do ids[#ids + 1] = it.ID end
    eq("TF14b each copy taken once", table.concat(ids, ","), "404,401,402")
    eq("TF14b one payout per copy", env.server.wallet, 29 * #env.server.removed_items)
end)

-- =================================================================================================
-- Organize: the cabinet buttons (Quartermaster/Lua/organize.lua)
-- =================================================================================================

local OG_CLASS = "Barotrauma.Items.Components.ItemContainer"
local OG_INT_MAX = 2147483647

-- Park-Miller: the same numbers under reference Lua and MoonSharp (doubles hold every product exactly).
local function og_random(seed)
    local x = seed
    return function(n)
        x = (x * 16807) % 2147483647
        return x % n + 1
    end
end

-- Organize's stub world: item prefabs with the game's stack sizes (ItemPrefab.GetMaxStackSize, ItemPrefab.cs:918-
-- 980: the holdable/character size inside a holdable container such as the toolbox, else the prefab's own, at most
-- 63), items, ItemContainers whose inventories keep the game's put rules (ItemInventory.CanBePutInSlot,
-- ItemInventory.cs:115-134; ItemSlot.CanBePut, Inventory.cs:249-288; TryPutItem's two overloads, Inventory.cs:2693-
-- 2754, FindAllowedSlot, ItemInventory.cs:100-115; HowManyCanBePut, ItemInventory.cs:153-168), the window's top bar
-- as ItemContainer.CreateGUI builds it (ItemContainer.cs:411-540) and the controlled character.
local function og_world(env)
    local W = {
        prefabs = {},
        calls = { put_slot = 0, put_any = 0, howmany = 0, drop = 0, },
        events = {},
        floor = {},
        refuse = nil, -- function(item, inv, i): the game refuses this put (beyond its slot rules)
        bars = {},
    }
    GUI.Style.ItemFrameTopBarHeight = 40
    -- GUIComponent.Style: a GUIComponentStyle (GUIComponent.cs:169), its Name the style's element name
    -- (GUIComponentStyle.cs:58, 95).
    local make_button = GUI.Button
    GUI.Button = function(rt, text, align, style)
        local button = make_button(rt, text, align, style)
        button.Style = style ~= nil and { Name = style, } or nil
        return button
    end

    function W.prefab(id, o)
        o = o or {}
        local tags = {}
        for _, t in ipairs(o.tags or { "smallitem", }) do tags[t] = true end
        local p = {
            _clr_type = "Barotrauma.ItemPrefab",
            Identifier = id,
            Name = o.name or id,
            Category = o.cat or 0x8000,
            _max = o.max or 1,
            _char = o.char or 0,
            _tags = tags,
        }
        function p.GetMaxStackSize(inv)
            if inv == nil then return 0 end
            local n = p._max
            if inv.Owner ~= nil and inv.Owner._holdable and p._char > 0 then n = p._char end
            return math.min(n, 63)
        end
        W.prefabs[id] = p
        return p
    end

    function W.item(prefab, o)
        o = o or {}
        env.next_id = env.next_id + 1
        local cond = o.condition or 100
        local it = {
            _clr_type = "Barotrauma.Item",
            ID = env.next_id,
            Prefab = prefab,
            Name = prefab.Name,
            Quality = o.quality or 0,
            Condition = cond,
            ConditionPercentage = cond,
            IsFullCondition = cond >= 100,
            Removed = false,
            ParentInventory = nil,
        }
        -- Item.Drop(dropper, createNetworkEvent, setTransform, ignoreStuckInHand) (Item.cs:6948): out of its slot,
        -- onto the floor.
        function it.Drop(...)
            local n = select("#", ...)
            assert(n == 4, "Item.Drop: every argument given, got " .. n)
            W.calls.drop = W.calls.drop + 1
            if it.ParentInventory ~= nil then it.ParentInventory._remove(it) end
            it.ParentInventory = nil
            W.floor[it] = true
        end
        return it
    end

    -- spec: main (slots), main_ms (default 64), main_tags (default smallitem, mediumitem), main_exclude (default
    -- mobilecontainer), sub (slots), sub_tags (default mobilecontainer), sub_exclude, sub_ms (default 1), holdable (a
    -- holdable container: the toolbox), indicator (ContainedStateIndicatorSlot, default -1), main_effects /
    -- sub_effects (the main / sub Containable carries status effects: RelatedItem.StatusEffects).
    function W.container(prefab, spec)
        local item = W.item(prefab)
        item._holdable = spec.holdable == true
        local cap = spec.main + (spec.sub or 0)
        local comp = {
            _clr_type = OG_CLASS,
            Item = item,
            Capacity = cap,
            MainContainerCapacity = spec.main,
            -- List<RelatedItem> (ItemContainer.cs:400, 402): ILists, Lua tables on MoonSharp; each RelatedItem's
            -- StatusEffects (a List<StatusEffect>, RelatedItem.cs:48) too.
            ContainableItems = { { StatusEffects = spec.main_effects and { { effect = true, }, } or {}, }, },
            AllSubContainableItems = nil,
            ContainedStateIndicatorSlot = spec.indicator or -1,
            GuiFrame = nil,
            -- The top bar's buttons (ItemContainer.cs:256-262, both on by default; ShowContainerType off), and
            -- canChangeTagsInGUI (private, ItemContainer.cs:75): the container-tags button with ShowContainerType.
            ShowSortButton = spec.show_sort ~= false,
            ShowMergeButton = spec.show_merge ~= false,
            ShowContainerType = spec.tags_button == true,
            _tags_button = spec.tags_button == true,
        }
        if (spec.sub or 0) > 0 then
            comp.AllSubContainableItems = {
                { JoinedIdentifiers = table.concat(spec.sub_tags or { "mobilecontainer", }, ","),
                    StatusEffects = spec.sub_effects and { { effect = true, }, } or {}, },
            }
        end
        local function has(p, words)
            for _, w in ipairs(words) do
                if p._tags[w] or p.Identifier == w then return true end
            end
            return false
        end
        function comp.CanBeContained(p, i)
            if i < spec.main then
                if has(p, spec.main_exclude or { "mobilecontainer", }) then return false end
                return has(p, spec.main_tags or { "smallitem", "mediumitem", })
            end
            if has(p, spec.sub_exclude or {}) then return false end
            return has(p, spec.sub_tags or { "mobilecontainer", })
        end
        function comp.GetMaxStackSize(i)
            if i < 0 or i >= cap then return 0 end
            if i < spec.main then return spec.main_ms or 64 end
            return spec.sub_ms or 1
        end
        local inv = {
            _clr_type = "Barotrauma.ItemInventory",
            Owner = item,
            Capacity = cap,
            Container = comp,
            Locked = false,
            _slots = {},
        }
        for s = 1, cap do inv._slots[s] = {} end
        comp.Inventory = inv
        item.OwnInventory = inv

        -- Inventory.GetItemsAt: the slot's own list (Inventory.cs:2500-2507), here iterated live, so a reader
        -- that moves items while it walks one sees the change.
        function inv.GetItemsAt(i)
            local list = inv._slots[i + 1] or {}
            local k = 0
            return function()
                k = k + 1
                return list[k]
            end
        end
        function inv.GetItemAt(i)
            local list = inv._slots[i + 1]
            return list ~= nil and list[1] or nil
        end
        function inv._remove(it)
            for s = 1, cap do
                local list = inv._slots[s]
                for k = #list, 1, -1 do
                    if list[k] == it then table.remove(list, k) end
                end
            end
        end
        local function owns_self(it)
            local cur = item
            while cur ~= nil do
                if cur == it then return true end
                local parent = cur.ParentInventory
                cur = parent ~= nil and parent.Owner or nil
            end
            return false
        end
        local function slot_takes(it, list)
            if #list == 0 then return true end
            if it.IsFullCondition then
                for _, o in ipairs(list) do
                    if not o.IsFullCondition then return false end
                end
            else
                if math.abs(it.Condition) > 0.0001 then return false end
                for _, o in ipairs(list) do
                    if math.abs(o.Condition) > 0.0001 then return false end
                end
            end
            if list[1].Quality ~= it.Quality then return false end
            return list[1].Prefab.Identifier == it.Prefab.Identifier and #list + 1 <= it.Prefab.GetMaxStackSize(inv)
        end
        local function can_put(it, i)
            if owns_self(it) or i < 0 or i >= cap then return false end
            if not comp.CanBeContained(it.Prefab, i) then return false end
            if W.refuse ~= nil and W.refuse(it, inv, i) then return false end
            local list = inv._slots[i + 1]
            return slot_takes(it, list) and #list < comp.GetMaxStackSize(i)
        end
        local function put(it, i)
            if it.ParentInventory ~= nil then it.ParentInventory._remove(it) end
            W.floor[it] = nil
            local list = inv._slots[i + 1]
            list[#list + 1] = it
            it.ParentInventory = inv
        end
        inv._can_put = can_put
        -- Setting up the world: s is 1-based, and the put must be one the game allows.
        function inv._place(it, s)
            assert(can_put(it, s - 1), "world setup: " .. it.Prefab.Identifier .. " does not go in slot " .. s)
            put(it, s - 1)
        end
        function inv.TryPutItem(...)
            local n = select("#", ...)
            local it, i = ...
            if n == 10 then
                assert(type(i) == "number", "TryPutItem slot overload: a slot index")
                W.calls.put_slot = W.calls.put_slot + 1
                if can_put(it, i) then
                    put(it, i)
                    return true
                end
                return false
            end
            assert(n == 8, "TryPutItem: every argument given (10 or 8), got " .. n)
            W.calls.put_any = W.calls.put_any + 1
            for j = 0, cap - 1 do
                if #inv._slots[j + 1] > 0 and can_put(it, j) then
                    put(it, j)
                    return true
                end
            end
            for j = 0, cap - 1 do
                if can_put(it, j) then
                    put(it, j)
                    return true
                end
            end
            return false
        end
        function inv.HowManyCanBePut(...)
            local n = select("#", ...)
            assert(n == 4, "HowManyCanBePut: every argument given, got " .. n)
            local p, i = ...
            W.calls.howmany = W.calls.howmany + 1
            if i < 0 or i >= cap or not comp.CanBeContained(p, i) then return 0 end
            return math.min(p.GetMaxStackSize(inv), comp.GetMaxStackSize(i))
        end
        function inv.CreateNetworkEvent()
            W.events[#W.events + 1] = inv
        end
        return comp
    end

    -- ItemContainer.CreateGUI (ItemContainer.cs:411-540) through the patch runner: the drag handle, the content frame,
    -- the label, the button row (Sort when ShowSortButton, Merge when ShowMergeButton, the container-tags button when
    -- ShowContainerType and the tags can be changed; none when the inventory has one slot), and the label sized for
    -- those buttons. A GUIButton's Style is its GUIComponentStyle (GUIComponent.cs:169), whose Name is the style's.
    -- label_rel: the label's relative height (RectTransform.RelativeSize.Y, default 0.05). The frame is 600x500 with
    -- the content 560x460 (GUIStyle.ItemFrameMargin 40,40); the inventory's area (a GUICustomComponent) takes
    -- max(1 - the label's share, 0.5) of the content (ItemContainer.cs:541-542).
    GUI.Style.ItemFrameMargin = Point(40, 40)
    function W.create_gui(comp, text, label_rel)
        text = text or comp.Item.Prefab.Name
        env.call_patched(OG_CLASS, "CreateGUI", comp, {}, function()
            local frame = env.new_frame()
            frame.RectTransform.MinSize = Point(0, 0)
            frame.RectTransform.MaxSize = Point(OG_INT_MAX, OG_INT_MAX)
            local content = GUI.Frame(GUI.RectTransform(Point(560, 460), frame.RectTransform), nil)
            local label = GUI.TextBlock(GUI.RectTransform(Point(560, 20), content.RectTransform),
                RichString.Plain(RawLString(text)), nil, nil, nil)
            label.RectTransform.RelativeSize = Vector2(1, label_rel or 0.05)
            label.WrappedText = RawLString(text)
            label.TextSize = { X = #text * 8, Y = 16, }
            label.height_calcs = 0
            function label.CalculateHeightFromText() label.height_calcs = label.height_calcs + 1 end
            local layout = GUI.LayoutGroup(GUI.RectTransform(Point(560, 30), content.RectTransform), true, "TopRight")
            local styles = {}
            if comp.Inventory.Capacity > 1 then
                if comp.ShowSortButton then styles[#styles + 1] = "SortItemsButton" end
                if comp.ShowMergeButton then styles[#styles + 1] = "MergeStacksButton" end
                if comp.ShowContainerType and comp._tags_button then styles[#styles + 1] = "EditContainerTagsButton" end
            end
            for _, style in ipairs(styles) do
                GUI.Button(GUI.RectTransform(Vector2(1, 1), layout.RectTransform), nil, nil, style)
            end
            if #styles > 0 then
                local width = content.Rect.Width - #styles * 40
                if label.TextSize.X < width then
                    label.RectTransform.MaxSize = Point(width, OG_INT_MAX)
                else
                    label.RectTransform.AbsoluteOffset = Point(0, 40)
                end
            end
            local custom = GUI.Frame(GUI.RectTransform(Vector2(1, 0.9), content.RectTransform), nil)
            custom._clr_type = "Barotrauma.GUICustomComponent"
            local share = label.RectTransform.RelativeSize.Y + label.RectTransform.AbsoluteOffset.Y / content.Rect.Height
            custom.RectTransform.RelativeSize = Vector2(1, math.max(1 - share, 0.5))
            comp.GuiFrame = frame
            W.bars[comp] = { frame = frame, content = content, label = label, layout = layout, custom = custom, }
        end)
    end

    function W.buttons(comp)
        local bar = W.bars[comp]
        local list = {}
        for _, child in ipairs(bar.layout._children) do list[#list + 1] = child end
        return list
    end

    function W.mine(comp)
        local found = {}
        for _, child in ipairs(W.buttons(comp)) do
            if child.UserData == "qm_organize" then found.organize = child end
            if child.UserData == "qm_organize_sort" then found.sort = child end
            if child.UserData == "qm_organize" or child.UserData == "qm_organize_sort" then
                found.n = (found.n or 0) + 1
            end
        end
        found.n = found.n or 0
        return found
    end

    W.ctl = {
        ID = 1,
        Removed = false,
        IsDead = false,
        SelectedItem = nil,
        CanAccessInventory = function(inv) return inv._denied ~= true end,
    }
    Character = { Controlled = W.ctl, CharacterList = { W.ctl, }, }

    function W.tick()
        env.hooks.think["Quartermaster.organize"]()
    end

    -- Every item in the world's containers, by where it is: "c<container>:<slot>".
    function W.where(it, conts)
        local parent = it.ParentInventory
        if parent == nil then return "floor" end
        for c, comp in ipairs(conts) do
            if comp.Inventory == parent then
                for s, list in ipairs(parent._slots) do
                    for _, o in ipairs(list) do
                        if o == it then return "c" .. c .. ":" .. s end
                    end
                end
            end
        end
        return "elsewhere"
    end

    -- A slot's contents as text: "<pid>[q<quality>][ <condition>]x<count>", "" when empty.
    function W.slot_text(comp, s)
        local list = comp.Inventory._slots[s]
        if #list == 0 then return "" end
        local first = list[1]
        local t = first.Prefab.Identifier
        if first.Quality ~= 0 then t = t .. "q" .. first.Quality end
        if not first.IsFullCondition then t = t .. " " .. first.Condition end
        return t .. "x" .. #list
    end

    function W.layout_text(comp, from, to)
        local parts = {}
        for s = from or 1, to or comp.Inventory.Capacity do parts[#parts + 1] = W.slot_text(comp, s) end
        return table.concat(parts, ",")
    end

    -- The standard cabinet: a steel cabinet (35 main slots, 5 bottom slots for mobile containers;
    -- containers.xml:53-62) and toolboxes ("Storage Container": 12 slots, 32 a slot, small items only, a holdable;
    -- tools.xml:72).
    W.P = {
        steelcabinet = W.prefab("steelcabinet", { tags = {}, }),
        toolbox = W.prefab("toolbox", { tags = { "mediumitem", "mobilecontainer", "tool", }, name = "Storage Container", }),
        wire = W.prefab("wire", { max = 32, char = 8, cat = 0x100, }),
        bandage = W.prefab("bandage", { max = 32, char = 8, cat = 0x8, name = "Bandage", }),
        oxygentank = W.prefab("oxygentank", { max = 8, char = 1, cat = 0x20, }),
        revolver = W.prefab("revolver", { max = 1, cat = 0x10, }),
        harpoongun = W.prefab("harpoongun", { max = 1, cat = 0x10, tags = { "mediumitem", }, }),
        fpga = W.prefab("fpga", { max = 32, char = 8, cat = 0x100, }),
    }
    -- Each cabinet stands in W.sub (Entity.Submarine; SubmarineInfo.Name) at its own sub-local place, (100 k + 0.4,
    -- -250.6) for the k-th cabinet (or W.place when set). Item.Position carries the sub's HiddenSubPosition (every
    -- entity is moved by it on load, Submarine.cs:2653-2662, :2758), which depends on the level (W.sub.HiddenSubPosition,
    -- here an offset as a level of height 30000 gives).
    W.sub = { Info = { Name = "Test Sub", }, HiddenSubPosition = { X = -50000, Y = 40000, }, }
    W.cabinets = 0
    function W.cabinet(main, sub)
        local comp = W.container(W.P.steelcabinet, { main = main or 35, sub = sub or 5, })
        W.cabinets = W.cabinets + 1
        comp.Item.Submarine = W.sub
        local hidden = W.sub.HiddenSubPosition
        local place = W.place or { X = 100 * W.cabinets + 0.4, Y = -250.6, }
        comp.Item.Position = { X = hidden.X + place.X, Y = hidden.Y + place.Y, }
        return comp
    end
    function W.toolbox()
        return W.container(W.P.toolbox, { main = 12, main_ms = 32, main_tags = { "smallitem", }, main_exclude = {},
            holdable = true, })
    end
    -- Puts n new items of prefab into slot s of comp (1-based), all alike.
    function W.fill(comp, s, prefab, n, o)
        local made = {}
        for _ = 1, n do
            local it = W.item(prefab, o)
            comp.Inventory._place(it, s)
            made[#made + 1] = it
        end
        return made
    end
    -- A cabinet with inner toolboxes in its first bottom slots.
    function W.with_boxes(cab, n)
        local boxes = {}
        for k = 1, n do
            local box = W.toolbox()
            cab.Inventory._place(box.Item, cab.MainContainerCapacity + k)
            boxes[k] = box
        end
        return boxes
    end
    -- All the items in the main slots of cab and in boxes.
    function W.all_items(cab, boxes)
        local all = {}
        for s = 1, cab.MainContainerCapacity do
            for _, it in ipairs(cab.Inventory._slots[s]) do all[#all + 1] = it end
        end
        for _, box in ipairs(boxes) do
            for s = 1, box.Inventory.Capacity do
                for _, it in ipairs(box.Inventory._slots[s]) do all[#all + 1] = it end
            end
        end
        return all
    end
    function W.open(comp)
        W.ctl.SelectedItem = comp.Item
    end
    return W
end

local function og_load(opts)
    local env = new_env(opts)
    local W = og_world(env)
    env.load_mod()
    return env, W, Quartermaster.organize
end

-- A cabinet's sort-order tooltip, lower case (it names the cabinet's order).
local function og_sort_tip(W, comp)
    return string.lower(W.mine(comp).sort.ToolTip.SanitizedValue)
end

local function og_logs(env, needle)
    local n = 0
    for _, line in ipairs(env.logs) do
        if line:find(needle, 1, true) then n = n + 1 end
    end
    return n
end

-- Planner checks ------------------------------------------------------------------------------------------------

-- A planner state from a compact description. conts: { { slots = n, lim = { [pid] = n or { per slot } } } };
-- units: { { pid, quality, cls ("full", "partial", "empty"), pct, c, s, n (count, default 1), cat } }.
local function og_state(conts, units)
    local st = { containers = {}, units = {}, }
    for c, spec in ipairs(conts) do
        local limit = {}
        for pid, l in pairs(spec.lim) do
            local per = {}
            for s = 1, spec.slots do per[s] = type(l) == "table" and (l[s] or 0) or l end
            limit[pid] = per
        end
        st.containers[c] = { slots = spec.slots, limit = limit, }
    end
    for _, u in ipairs(units) do
        for _ = 1, u.n or 1 do
            local cls = u.cls or "full"
            st.units[#st.units + 1] = {
                id = #st.units + 1,
                pid = u.pid,
                lname = u.name or u.pid,
                cat = u.cat or 11,
                quality = u.q or 0,
                cls = cls,
                pct = u.pct or (cls == "full" and 100 or (cls == "empty" and 0 or 50)),
                c = u.c,
                s = u.s,
            }
        end
    end
    return st
end

-- The plan's checks: every unit in exactly one stack, every stack in a slot that takes that many of its type, one
-- kind of unit per stack (what the game stacks: same type and quality, all full or all empty; a partly used one
-- alone). Returns a description of the first problem, or nil.
local function og_plan_problem(M, st, plan)
    local seen = {}
    for c, slots in pairs(plan.layout) do
        local cont = st.containers[c]
        if cont == nil then return "no container " .. tostring(c) end
        for s, units in pairs(slots) do
            if type(s) ~= "number" or s < 1 or s > cont.slots then return "slot " .. tostring(s) .. " out of range" end
            if #units > 0 then
                local key = M.unit_key(units[1])
                local per = cont.limit[units[1].pid]
                local lim = per ~= nil and per[s] or 0
                if #units > lim then
                    return string.format("c%d:%d holds %d %s, the slot takes %d", c, s, #units, units[1].pid, lim)
                end
                for _, u in ipairs(units) do
                    if M.unit_key(u) ~= key then return string.format("c%d:%d mixes %s and %s", c, s, key, M.unit_key(u)) end
                    if seen[u] then return "unit " .. u.id .. " placed twice" end
                    seen[u] = true
                end
            end
        end
    end
    for _, u in ipairs(st.units) do
        if not seen[u] then return "unit " .. u.id .. " (" .. u.pid .. ") not placed" end
    end
    return nil
end

-- A container's planned slots as text: "<pid>[q<quality>][ <cls> <pct>]x<count>" for each slot 1..slots, "" when empty.
local function og_plan_text(st, plan, c)
    local parts = {}
    local slots = plan.layout[c] or {}
    for s = 1, st.containers[c].slots do
        local units = slots[s]
        if units == nil or #units == 0 then
            parts[#parts + 1] = ""
        else
            local u = units[1]
            local t = u.pid
            if u.quality ~= 0 then t = t .. "q" .. u.quality end
            if u.cls ~= "full" then t = t .. " " .. u.cls .. " " .. u.pct end
            parts[#parts + 1] = t .. "x" .. #units
        end
    end
    return table.concat(parts, ",")
end

-- The planner state after a plan is carried out: each unit in its planned slot, numbered again in the order a click reads
-- the cabinet (container, slot, then the stack), as read_state numbers them; a type's category is its first unit's (the
-- game reads it per item type).
local function og_after(st, plan)
    local units, cat_of = {}, {}
    for c = 1, #st.containers do
        for s = 1, st.containers[c].slots do
            for _, u in ipairs((plan.layout[c] or {})[s] or {}) do
                cat_of[u.pid] = cat_of[u.pid] or u.cat
                units[#units + 1] = { id = #units + 1, pid = u.pid, lname = u.lname, cat = cat_of[u.pid],
                    quality = u.quality, cls = u.cls, pct = u.pct, c = c, s = s, }
            end
        end
    end
    return { containers = st.containers, units = units, }
end

-- How many units a plan moves, and the first one that moves out of a slot the plan leaves as many of its kind in as are
-- there now (copies of one kind trading places), or nil.
local function og_moves(M, st, plan)
    local now, planned = {}, {}
    local function count(t, c, s, key) t[c .. ":" .. s .. ":" .. key] = (t[c .. ":" .. s .. ":" .. key] or 0) + 1 end
    for _, u in ipairs(st.units) do count(now, u.c, u.s, M.unit_key(u)) end
    for c, slots in pairs(plan.layout) do
        for s, list in pairs(slots) do
            for _, u in ipairs(list) do count(planned, c, s, M.unit_key(u)) end
        end
    end
    local n, swapped = 0, nil
    for c, slots in pairs(plan.layout) do
        for s, list in pairs(slots) do
            for _, u in ipairs(list) do
                if u.c ~= c or u.s ~= s then
                    n = n + 1
                    local at = u.c .. ":" .. u.s .. ":" .. M.unit_key(u)
                    if swapped == nil and (planned[at] or 0) >= now[at] then
                        swapped = M.unit_key(u) .. " out of c" .. u.c .. ":" .. u.s .. ", which keeps its " .. now[at]
                    end
                end
            end
        end
    end
    return n, swapped
end

run_test("OG1 planner, many random layouts: every unit placed once, no stack over its slot's limit, none mixed", function()
    local _, _, M = og_load()
    local orders = M.ORDERS
    local modes = {}
    local problems = 0
    for seed = 1, 400 do
        local r = og_random(seed)
        local conts = {}
        local n_inner = r(4) - 1
        local pids = {}
        local n_types = r(6) + 1
        for k = 1, n_types do pids[k] = "t" .. k end
        -- Each type's limit in the main slots and in each inner container (0: refused there); an inner container may
        -- take a type in some slots only, as a container with sub slots does.
        local limits = { 0, 1, 1, 4, 8, 32, }
        local main_lim = {}
        for _, pid in ipairs(pids) do main_lim[pid] = r(10) == 1 and 0 or limits[r(5) + 1] end
        conts[1] = { slots = r(10) + 1, lim = main_lim, }
        for c = 2, n_inner + 1 do
            local slots = r(6)
            local lim = {}
            for _, pid in ipairs(pids) do
                local l = limits[r(6)]
                if r(4) == 1 then
                    local per = {}
                    for s = 1, slots do per[s] = r(2) == 1 and l or 0 end
                    lim[pid] = per
                else
                    lim[pid] = l
                end
            end
            conts[c] = { slots = slots, lim = lim, }
        end
        -- A starting layout the game allows: each slot empty or one stack of one kind within its limit.
        local units = {}
        for c, spec in ipairs(conts) do
            for s = 1, spec.slots do
                if r(3) ~= 1 then
                    local pid = pids[r(n_types)]
                    local l = spec.lim[pid]
                    l = type(l) == "table" and l[s] or l
                    if l > 0 then
                        local cls = ({ "full", "full", "full", "partial", "empty", })[r(5)]
                        local n = cls == "partial" and 1 or r(l)
                        units[#units + 1] = { pid = pid, q = r(4) - 1, cls = cls, pct = cls == "partial" and r(99) or nil,
                            c = c, s = s, n = n, cat = r(11), }
                    end
                end
            end
        end
        local st = og_state(conts, units)
        local keep = r(3)
        local order = orders[r(#orders)]
        for _, main_only in ipairs({ false, true, }) do
            local plan = M.plan(st, { keep = keep, order = order, main_only = main_only, })
            modes[plan.mode] = (modes[plan.mode] or 0) + 1
            local problem = og_plan_problem(M, st, plan)
            if problem ~= nil and problems < 5 then
                check("OG1 seed " .. seed .. (main_only and " (sort)" or ""), false, problem)
            end
            if problem ~= nil then problems = problems + 1 end
            if main_only then
                -- The sort moves nothing between containers.
                for c = 2, #st.containers do
                    for s, list in pairs(plan.layout[c] or {}) do
                        for _, u in ipairs(list) do
                            if u.c ~= c or u.s ~= s then
                                check("OG1 seed " .. seed .. " sort left inner containers as they were", false)
                            end
                        end
                    end
                end
            end
        end
    end
    eq("OG1 no layout broke a rule", problems, 0)
    check("OG1 most layouts got the full plan", (modes.full or 0) > 300, "full " .. tostring(modes.full))
end)

run_test("OG2 planner: the best of each type stays up, the rest goes down, each kind on its own", function()
    local _, _, M = og_load()
    local function plan(conts, units, opts)
        local st = og_state(conts, units)
        local p = M.plan(st, { keep = opts and opts.keep or 1, order = opts and opts.order or "Name", })
        local problem = og_plan_problem(M, st, p)
        check("OG2 rules hold", problem == nil, problem)
        return st, p
    end

    -- Mixed qualities: the highest quality's stack is kept; the others go down, best first.
    local st, p = plan({ { slots = 4, lim = { wire = 32, }, }, { slots = 3, lim = { wire = 8, }, }, }, {
        { pid = "wire", q = 0, c = 1, s = 1, n = 5, },
        { pid = "wire", q = 2, c = 1, s = 2, n = 3, },
        { pid = "wire", q = 1, c = 1, s = 3, n = 2, },
    })
    eq("OG2 qualities: mode", p.mode, "full")
    eq("OG2 qualities: main", og_plan_text(st, p, 1), "wireq2x3,,,")
    eq("OG2 qualities: inner", og_plan_text(st, p, 2), "wireq1x2,wirex5,")

    -- Full before partly used before empty; a partly used one stands alone.
    st, p = plan({ { slots = 4, lim = { tank = 8, }, }, { slots = 6, lim = { tank = 1, }, }, }, {
        { pid = "tank", cls = "empty", c = 1, s = 1, n = 3, },
        { pid = "tank", cls = "partial", pct = 40, c = 1, s = 2, },
        { pid = "tank", cls = "partial", pct = 70, c = 1, s = 3, },
        { pid = "tank", c = 1, s = 4, n = 2, },
    })
    eq("OG2 condition: main keeps the full ones", og_plan_text(st, p, 1), "tankx2,,,")
    eq("OG2 condition: inner, fullest first, one a slot (inner takes 1)", og_plan_text(st, p, 2),
        "tank partial 70x1,tank partial 40x1,tank empty 0x1,tank empty 0x1,tank empty 0x1,")
    -- Only partly used copies: the fullest one is kept.
    st, p = plan({ { slots = 2, lim = { tank = 8, }, }, { slots = 2, lim = { tank = 8, }, }, }, {
        { pid = "tank", cls = "partial", pct = 40, c = 1, s = 1, },
        { pid = "tank", cls = "partial", pct = 70, c = 2, s = 2, },
    })
    eq("OG2 partly used: the fullest kept", og_plan_text(st, p, 1), "tank partial 70x1,")
    eq("OG2 partly used: the other down", og_plan_text(st, p, 2), "tank partial 40x1,")

    -- The kept stack is topped up from the inner containers; the rest goes back to the one that held the type.
    st, p = plan({ { slots = 3, lim = { wire = 32, }, }, { slots = 4, lim = { wire = 8, }, }, { slots = 4, lim = { wire = 8, }, }, }, {
        { pid = "wire", c = 1, s = 1, n = 10, },
        { pid = "wire", c = 2, s = 1, n = 8, },
        { pid = "wire", c = 3, s = 1, n = 8, },
        { pid = "wire", c = 3, s = 2, n = 8, },
        { pid = "wire", c = 3, s = 3, n = 8, },
    })
    eq("OG2 top-up: main stack full", og_plan_text(st, p, 1), "wirex32,,")
    eq("OG2 top-up: what is left goes to the container that held most (c3)", og_plan_text(st, p, 3), "wirex8,wirex2,,")
    eq("OG2 top-up: the other container gives first", og_plan_text(st, p, 2), ",,,")

    -- Several containers held it: the one with most gets the overflow; a type no container held goes to the first
    -- one with room that takes it.
    st, p = plan({ { slots = 3, lim = { wire = 32, fpga = 32, }, },
        { slots = 2, lim = { wire = 8, fpga = 0, }, }, { slots = 3, lim = { wire = 8, fpga = 8, }, }, }, {
        { pid = "wire", c = 1, s = 1, n = 32, },
        { pid = "wire", c = 1, s = 2, n = 12, },
        { pid = "wire", c = 2, s = 1, n = 8, },
        { pid = "wire", c = 2, s = 2, n = 1, },
        { pid = "wire", c = 3, s = 1, n = 2, },
        { pid = "fpga", c = 1, s = 3, n = 20, },
    })
    eq("OG2 theme: main", og_plan_text(st, p, 1), "fpgax20,wirex32,")
    eq("OG2 theme: c2 held most wire: it takes what fits", og_plan_text(st, p, 2), "wirex8,wirex8")
    eq("OG2 theme: the rest of the wire spills over to the next", og_plan_text(st, p, 3), "wirex7,,")

    st, p = plan({ { slots = 2, lim = { fpga = 32, }, }, { slots = 2, lim = { fpga = 0, }, }, { slots = 2, lim = { fpga = 8, }, }, }, {
        { pid = "fpga", c = 1, s = 1, n = 32, },
        { pid = "fpga", c = 1, s = 2, n = 8, },
    })
    eq("OG2 no holder: to the first container that takes it", og_plan_text(st, p, 3), "fpgax8,")
    eq("OG2 no holder: none left in main", og_plan_text(st, p, 1), "fpgax32,")

    -- A full cabinet: the types already in the main slots keep their place; the others stay where they were.
    st, p = plan({ { slots = 3, lim = { a = 8, b = 8, c = 8, d = 8, e = 8, }, },
        { slots = 4, lim = { a = 8, b = 8, c = 8, d = 8, e = 8, }, }, }, {
        { pid = "e", c = 1, s = 1, },
        { pid = "c", c = 1, s = 2, },
        { pid = "d", c = 1, s = 3, },
        { pid = "a", c = 2, s = 2, n = 2, },
        { pid = "b", c = 2, s = 4, },
    })
    eq("OG2 full cabinet: main keeps its types, sorted", og_plan_text(st, p, 1), "cx1,dx1,ex1")
    eq("OG2 full cabinet: the others stay below, sorted", og_plan_text(st, p, 2), "ax2,bx1,,")
    -- Room for some: the ones in main first, then the rest in sort order.
    st, p = plan({ { slots = 3, lim = { a = 8, b = 8, c = 8, d = 8, }, },
        { slots = 4, lim = { a = 8, b = 8, c = 8, d = 8, }, }, }, {
        { pid = "d", c = 1, s = 1, },
        { pid = "c", c = 2, s = 1, },
        { pid = "a", c = 2, s = 2, },
        { pid = "b", c = 2, s = 3, },
    })
    eq("OG2 part room: main first, then by name", og_plan_text(st, p, 1), "ax1,bx1,dx1")
    eq("OG2 part room: the last by name stays below", og_plan_text(st, p, 2), "cx1,,,")

    -- Full inner containers: the overflow stays in the main slots, after the kept stacks.
    st, p = plan({ { slots = 5, lim = { wire = 32, bandage = 32, }, }, { slots = 2, lim = { wire = 8, bandage = 8, }, }, }, {
        { pid = "wire", c = 1, s = 1, n = 32, },
        { pid = "wire", c = 1, s = 2, n = 8, },
        { pid = "bandage", c = 1, s = 3, n = 32, },
        { pid = "bandage", c = 2, s = 1, n = 8, },
        { pid = "bandage", c = 2, s = 2, n = 8, },
    })
    eq("OG2 inner full: kept first, then what found no room below", og_plan_text(st, p, 1),
        "bandagex32,wirex32,wirex8,,")
    eq("OG2 inner full: its own overflow stays below", og_plan_text(st, p, 2), "bandagex8,bandagex8")

    -- Refused below: a type the inner containers do not take stays in the main slots after the kept ones.
    st, p = plan({ { slots = 5, lim = { harpoon = 1, wire = 32, }, }, { slots = 4, lim = { harpoon = 0, wire = 8, }, }, }, {
        { pid = "harpoon", q = 1, c = 1, s = 1, },
        { pid = "harpoon", q = 0, c = 1, s = 2, },
        { pid = "harpoon", q = 3, c = 1, s = 3, },
        { pid = "wire", c = 1, s = 4, n = 2, },
    })
    eq("OG2 refused: best kept, the others after the kept stacks", og_plan_text(st, p, 1),
        "harpoonq3x1,wirex2,harpoonq1x1,harpoonx1,")

    -- A different stack limit below: 32 a slot in the cabinet, 8 in the toolbox.
    st, p = plan({ { slots = 4, lim = { wire = 32, }, }, { slots = 12, lim = { wire = 8, }, }, }, {
        { pid = "wire", c = 1, s = 1, n = 20, },
        { pid = "wire", c = 1, s = 2, n = 20, },
        { pid = "wire", c = 1, s = 3, n = 20, },
    })
    eq("OG2 limits: one full stack of 32 up", og_plan_text(st, p, 1), "wirex32,,,")
    eq("OG2 limits: stacks of 8 down", og_plan_text(st, p, 2), "wirex8,wirex8,wirex8,wirex4,,,,,,,,")

    -- No inner container: stacks combined and sorted, no gaps.
    st, p = plan({ { slots = 6, lim = { wire = 32, bandage = 32, }, }, }, {
        { pid = "wire", c = 1, s = 2, n = 5, },
        { pid = "bandage", c = 1, s = 4, n = 1, },
        { pid = "wire", c = 1, s = 6, n = 3, },
        { pid = "wire", c = 1, s = 5, n = 30, },
    })
    eq("OG2 no inner: combined and sorted", og_plan_text(st, p, 1), "bandagex1,wirex32,wirex6,,,")

    -- Keep 3 against keep 1: three stacks (three single items of a type that does not stack) stay up.
    local conts = { { slots = 8, lim = { wire = 32, revolver = 1, }, }, { slots = 12, lim = { wire = 8, revolver = 1, }, }, }
    local units = {
        { pid = "wire", c = 1, s = 1, n = 32, },
        { pid = "wire", c = 1, s = 2, n = 32, },
        { pid = "wire", c = 1, s = 3, n = 32, },
        { pid = "wire", c = 1, s = 4, n = 4, },
        { pid = "revolver", q = 0, c = 1, s = 5, },
        { pid = "revolver", q = 2, c = 1, s = 6, },
        { pid = "revolver", q = 1, c = 1, s = 7, },
        { pid = "revolver", q = 3, c = 1, s = 8, },
    }
    st, p = plan(conts, units, { keep = 3, })
    -- Only the best quality stays up: one Masterwork revolver, though three stacks are kept.
    eq("OG2 keep 3: main", og_plan_text(st, p, 1), "revolverq3x1,wirex32,wirex32,wirex32,,,,")
    eq("OG2 keep 3: below", og_plan_text(st, p, 2), "revolverq2x1,revolverq1x1,revolverx1,wirex4,,,,,,,,")
    -- Kept stacks all of the top quality: full before partly used before empty within it; lower qualities go down.
    st, p = plan({ { slots = 6, lim = { tank = 8, }, }, { slots = 6, lim = { tank = 1, }, }, }, {
        { pid = "tank", q = 2, cls = "empty", c = 1, s = 1, n = 2, },
        { pid = "tank", q = 2, cls = "partial", pct = 60, c = 1, s = 2, },
        { pid = "tank", q = 2, c = 1, s = 3, n = 1, },
        { pid = "tank", q = 3, cls = "partial", pct = 10, c = 1, s = 4, },
        { pid = "tank", q = 3, c = 1, s = 5, n = 1, },
        { pid = "tank", q = 3, cls = "empty", c = 1, s = 6, n = 1, },
    }, { keep = 3, })
    eq("OG2 keep 3, top quality only: main", og_plan_text(st, p, 1),
        "tankq3x1,tankq3 partial 10x1,tankq3 empty 0x1,,,")
    eq("OG2 keep 3, top quality only: below", og_plan_text(st, p, 2),
        "tankq2x1,tankq2 partial 60x1,tankq2 empty 0x1,tankq2 empty 0x1,,")
    st, p = plan(conts, units, { keep = 1, })
    eq("OG2 keep 1: main", og_plan_text(st, p, 1), "revolverq3x1,wirex32,,,,,,")
    eq("OG2 keep 1: below", og_plan_text(st, p, 2),
        "revolverq2x1,revolverq1x1,revolverx1,wirex8,wirex8,wirex8,wirex8,wirex8,wirex8,wirex8,wirex8,wirex4")
end)

run_test("OG3 sort orders: name, category, quantity, quality, condition (emptiest first), then name", function()
    local _, _, M = og_load()
    local conts = { { slots = 7, lim = { a = 1, b = 1, c = 1, d = 1, }, }, }
    local units = {
        { pid = "a", cat = 5, q = 0, c = 1, s = 1, },
        { pid = "a", cat = 5, q = 0, c = 1, s = 2, },
        { pid = "a", cat = 5, q = 0, c = 1, s = 3, },
        { pid = "b", cat = 1, q = 3, c = 1, s = 4, },
        { pid = "c", cat = 2, q = 1, cls = "partial", pct = 30, c = 1, s = 5, },
        { pid = "d", cat = 1, q = 0, c = 1, s = 6, n = 1, },
        { pid = "d", cat = 1, q = 0, c = 1, s = 7, n = 1, },
    }
    local want = {
        Name = "ax1,ax1,ax1,bq3x1,cq1 partial 30x1,dx1,dx1",
        Category = "bq3x1,dx1,dx1,cq1 partial 30x1,ax1,ax1,ax1",
        Quantity = "ax1,ax1,ax1,dx1,dx1,bq3x1,cq1 partial 30x1",
        Quality = "bq3x1,cq1 partial 30x1,ax1,ax1,ax1,dx1,dx1",
        Condition = "cq1 partial 30x1,ax1,ax1,ax1,bq3x1,dx1,dx1",
    }
    for _, order in ipairs(M.ORDERS) do
        local st = og_state(conts, units)
        local p = M.plan(st, { keep = 5, order = order, main_only = true, })
        eq("OG3 " .. order, og_plan_text(st, p, 1), want[order])
    end
end)

-- The steel cabinet the owner described: one full stack of each item up, five toolboxes below.
local function og_cabinet_world(W)
    local cab = W.cabinet()
    local boxes = W.with_boxes(cab, 2)
    W.fill(cab, 1, W.P.wire, 20)
    W.fill(cab, 2, W.P.revolver, 1, { quality = 1, })
    W.fill(cab, 3, W.P.revolver, 1, { quality = 3, })
    W.fill(cab, 5, W.P.wire, 20)
    W.fill(cab, 6, W.P.oxygentank, 1, { condition = 40, })
    W.fill(cab, 7, W.P.oxygentank, 2)
    W.fill(cab, 9, W.P.harpoongun, 1)
    W.fill(cab, 10, W.P.harpoongun, 1, { quality = 2, })
    W.fill(boxes[1], 1, W.P.bandage, 8)
    W.fill(boxes[1], 3, W.P.bandage, 8)
    W.fill(boxes[2], 2, W.P.fpga, 5)
    W.fill(boxes[2], 3, W.P.wire, 8)
    return cab, boxes
end

run_test("OG4 Organize in single player: the planned layout, nothing outside the cabinet, every put fully argued", function()
    local env, W = og_load()
    -- Today's plan, small stacks kept up (packing: OG40-OG42).
    env.settings.OrganizePackSmall.Value = false
    local cab, boxes = og_cabinet_world(W)
    W.create_gui(cab)
    local items = W.all_items(cab, boxes)
    W.mine(cab).organize.OnClicked()
    eq("OG4 main", W.layout_text(cab, 1, 8),
        "bandagex16,fpgax5,harpoongunq2x1,oxygentankx2,revolverq3x1,wirex32,harpoongunx1,")
    -- The bandage box emptied (its bandages make the kept stack), so it is the first with room for the types no
    -- box held; the harpoon gun (a medium item) stays up, after the kept stacks.
    eq("OG4 bandage box: types no box held", W.layout_text(boxes[1]), "oxygentank 40x1,revolverq1x1,,,,,,,,,,")
    eq("OG4 second box: the wire it held, and the rest of it", W.layout_text(boxes[2]), "wirex8,wirex8,,,,,,,,,,")
    local conts = { cab, boxes[1], boxes[2], }
    local out = 0
    for _, it in ipairs(items) do
        local at = W.where(it, conts)
        if at == "floor" or at == "elsewhere" then out = out + 1 end
    end
    eq("OG4 nothing outside the cabinet and its containers", out, 0)
    eq("OG4 the bottom slots keep their boxes", W.where(boxes[1].Item, { cab, }), "c1:36")
    eq("OG4 no fallback put needed", W.calls.put_any, 0)
    eq("OG4 one console line", og_logs(env, "organize"), 1)
    check("OG4 the line counts the items", og_logs(env, "organize: " .. #items .. " items") == 1, env.logs[#env.logs])
    -- Single player: CreateNetworkEvent is the game's own no-op there (Inventory.cs:3088); called once a touched
    -- inventory, the cabinet last.
    eq("OG4 one event a touched inventory", #W.events, 3)
    eq("OG4 the cabinet's last", W.events[3], cab.Inventory)
    -- Clicked again, twice: nothing moves (drops, slot puts and the console's count).
    local function again()
        local drops, puts = W.calls.drop, W.calls.put_slot
        W.mine(cab).organize.OnClicked()
        return (W.calls.drop - drops) .. "/" .. (W.calls.put_slot - puts) .. "/"
            .. tostring(env.logs[#env.logs]:match("(%d+) moved"))
    end
    eq("OG4 a second click moves nothing", again(), "0/0/0")
    eq("OG4 a third click moves nothing", again(), "0/0/0")
    -- Packing on (the default): the small FPGA stack goes down and the wire's extra comes up; again, nothing moves.
    env, W = og_load()
    cab, boxes = og_cabinet_world(W)
    W.create_gui(cab)
    W.mine(cab).organize.OnClicked()
    eq("OG4 packing on: main", W.layout_text(cab, 1, 8),
        "bandagex16,harpoongunq2x1,oxygentankx2,revolverq3x1,wirex32,harpoongunx1,wirex16,")
    eq("OG4 packing on: below", W.layout_text(boxes[1]) .. "|" .. W.layout_text(boxes[2]),
        "oxygentank 40x1,revolverq1x1,,,,,,,,,,|fpgax5,,,,,,,,,,,")
    eq("OG4 packing on: said", og_logs(env, "1 small stacks into the containers"), 1)
    eq("OG4 packing on: a second click moves nothing", again(), "0/0/0")
    eq("OG4 packing on: a third click moves nothing", again(), "0/0/0")
    eq("OG4 packing on: its line says 0 moved", og_logs(env, "organize: 76 items, 0 moved"), 2)
end)

run_test("OG5 a put the game refuses: any free slot, else the item's own slot; nothing is lost", function()
    local _, W = og_load()
    local cab = W.cabinet(6, 1)
    local boxes = W.with_boxes(cab, 1)
    W.fill(cab, 1, W.P.wire, 32)
    local spare = W.fill(cab, 2, W.P.wire, 8)
    local odd = W.fill(cab, 4, W.P.revolver, 1, { quality = 1, })[1]
    W.fill(cab, 5, W.P.revolver, 1, { quality = 3, })
    W.create_gui(cab)
    -- The box refuses the spare wire and the spare revolver though it says it takes them.
    W.refuse = function(it, inv, _i)
        return inv == boxes[1].Inventory and (it.Prefab == W.P.wire or it == odd)
    end
    W.mine(cab).organize.OnClicked()
    for _, it in ipairs(spare) do
        check("OG5 refused wire stays in the cabinet", it.ParentInventory == cab.Inventory)
    end
    eq("OG5 refused revolver in the cabinet", odd.ParentInventory, cab.Inventory)
    check("OG5 the fallback tried other slots", W.calls.put_slot > 4)
    eq("OG5 never the any-slot put (it could fill a device slot)", W.calls.put_any, 0)
    eq("OG5 nothing on the floor", next(W.floor), nil)

    -- Refused everywhere but its own slot: back where it was.
    _, W = og_load()
    cab = W.cabinet(6, 1)
    boxes = W.with_boxes(cab, 1)
    W.fill(cab, 1, W.P.wire, 32)
    odd = W.fill(cab, 3, W.P.revolver, 1, { quality = 1, })[1]
    W.fill(cab, 5, W.P.revolver, 1, { quality = 3, })
    W.create_gui(cab)
    W.refuse = function(it, inv, i)
        return it == odd and not (inv == cab.Inventory and i == 2)
    end
    W.mine(cab).organize.OnClicked()
    eq("OG5 back in its own slot", W.where(odd, { cab, }), "c1:3")
    eq("OG5 nothing on the floor either", next(W.floor), nil)
end)

run_test("OG6 multiplayer: an event for every touched inventory; 1.5 s later an item left on the floor is put back", function()
    local env, W = og_load({ multiplayer = true, })
    local cab, boxes = og_cabinet_world(W)
    W.create_gui(cab)
    W.mine(cab).organize.OnClicked()
    local touched = {}
    for _, inv in ipairs(W.events) do touched[inv] = (touched[inv] or 0) + 1 end
    eq("OG6 the cabinet's event", touched[cab.Inventory], 1)
    eq("OG6 the first box's", touched[boxes[1].Inventory], 1)
    eq("OG6 the second box's", touched[boxes[2].Inventory], 1)
    eq("OG6 the cabinet's sent last", W.events[#W.events], cab.Inventory)
    -- The server dropped one of the moved items (an inventory event read before the other).
    local tank = cab.Inventory._slots[4][1]
    tank.Drop(nil, false, false, false)
    local drops = W.calls.drop
    -- A click while the check is pending does nothing.
    W.mine(cab).organize.OnClicked()
    W.mine(cab).sort.OnClicked()
    eq("OG6 no click while the check is pending", W.calls.drop, drops)
    check("OG6 the order unchanged while pending", og_sort_tip(W, cab):find("sort order: name", 1, true) ~= nil)
    eq("OG6 nothing saved while pending", #env.saved_settings, 0)
    env.now = env.now + 1.4
    W.tick()
    eq("OG6 not yet at 1.4 s", tank.ParentInventory, nil)
    env.now = env.now + 0.1
    local events = #W.events
    W.tick()
    eq("OG6 put back at 1.5 s, in its planned slot", W.where(tank, { cab, }), "c1:4")
    eq("OG6 logged", og_logs(env, "1 items the server left on the floor were put back"), 1)
    eq("OG6 its inventory's event", #W.events, events + 1)
    -- Then clicks work again.
    W.mine(cab).organize.OnClicked()
    eq("OG6 a later click runs", og_logs(env, " moved ("), 2)
end)

run_test("OG7 buttons: two in the top bar of a cabinet with container slots, vanilla styles, the label narrowed", function()
    local env, W, M = og_load()
    local cab = W.cabinet()
    W.create_gui(cab, "Steel Cabinet")
    local buttons = W.buttons(cab)
    -- The sort order in the game's Sort's place, with its style (OG53: the swap); the game's Sort hidden after it.
    eq("OG7 four buttons", #buttons, 4)
    eq("OG7 sort order first", buttons[1].UserData, "qm_organize_sort")
    eq("OG7 sort order's style: the game's sort style", buttons[1].Style.Name, "SortItemsButton")
    eq("OG7 the game's Sort, hidden", buttons[2].Style.Name .. "/" .. tostring(buttons[2].Visible), "SortItemsButton/false")
    eq("OG7 Merge", buttons[3].Style.Name, "MergeStacksButton")
    eq("OG7 Organize", buttons[4].UserData, "qm_organize")
    eq("OG7 Organize's style", buttons[4].Style.Name, M.ORGANIZE_STYLE)
    eq("OG7 scaled as the game's (ScaleBasis.Smallest)", buttons[4].RectTransform.ScaleBasis, 3)
    eq("OG7 a square in the row", buttons[4].RectTransform.NonScaledSize.Y, 30)
    check("OG7 Organize's tooltip names the order", buttons[4].ToolTip.SanitizedValue:find("sort by name", 1, true) ~= nil,
        buttons[4].ToolTip.SanitizedValue)
    check("OG7 the order's tooltip names it", buttons[1].ToolTip.SanitizedValue:find("Sort order: name", 1, true) ~= nil,
        buttons[1].ToolTip.SanitizedValue)
    eq("OG7 label narrowed for the three buttons that show (ItemContainer.cs:528)",
        W.bars[cab].label.RectTransform.MaxSize.X, 560 - 3 * 40)

    -- A label that fits beside two buttons but not four goes below the bar.
    local cab2 = W.cabinet()
    W.create_gui(cab2, string.rep("x", 55))
    eq("OG7 long label: fitted beside the game's two", W.bars[cab2].label.RectTransform.AbsoluteOffset.Y, 40)

    -- No buttons on a container without container slots, or whose bottom slots take something else.
    local shelf = W.container(W.prefab("suppliescabinet", { tags = {}, }), { main = 6, })
    W.create_gui(shelf)
    eq("OG7 no sub slots: none", W.mine(shelf).n, 0)
    local suit = W.container(W.prefab("clownexosuit", { tags = {}, }), { main = 4, sub = 1, sub_tags = { "clownmask", }, })
    W.create_gui(suit)
    eq("OG7 sub slots for something else: none", W.mine(suit).n, 0)
    local medium = W.container(W.prefab("mediumsteelcabinet", { tags = {}, }), { main = 20, sub = 3, })
    W.create_gui(medium)
    eq("OG7 medium cabinet: two", W.mine(medium).n, 2)

    -- Rebuilt (RefreshGUIIfOutdated, a resolution change): one set on the new bar.
    W.create_gui(cab, "Steel Cabinet")
    eq("OG7 rebuilt: one set", W.mine(cab).n, 2)
    eq("OG7 rebuilt: four in all", #W.buttons(cab), 4)
    eq("OG7 nothing logged but the load line", #env.logs, 1)
end)

run_test("OG8 buttons on bars built before the load, and none left bound to an old load", function()
    local env = new_env()
    local W = og_world(env)
    local cab = W.cabinet()
    W.create_gui(cab, "Steel Cabinet")
    local linked = W.cabinet()
    W.create_gui(linked, "Steel Cabinet")
    local shelf = W.container(W.prefab("suppliescabinet", { tags = {}, }), { main = 6, })
    W.create_gui(shelf)
    eq("OG8 before the load: none", W.mine(cab).n, 0)
    -- Item.ItemList (a List<Item>: a Lua table on MoonSharp), with an item that has no inventory.
    Item = { ItemList = { W.item(W.P.wire), cab.Item, linked.Item, shelf.Item, }, }
    env.load_mod()
    Item = nil
    eq("OG8 every existing cabinet window gets them at load", W.mine(cab).n + W.mine(linked).n, 4)
    eq("OG8 not a container without container slots", W.mine(shelf).n, 0)
    -- cl_reloadlua leaves LuaCs's Running state, which runs "stop" (LuaScriptManagementService.cs:97-103,
    -- LuaCsSetup.cs:676-683, 788): every button of the old load goes.
    env.hooks.stop["Quartermaster.organize.stop"]()
    eq("OG8 stopped: none", W.mine(cab).n + W.mine(linked).n, 0)
    -- Without the Item static: the open cabinet's window gets them when it is opened.
    env.load_mod()
    eq("OG8 no Item static: none yet", W.mine(cab).n, 0)
    W.open(cab)
    W.tick()
    eq("OG8 the open cabinet gets them", W.mine(cab).n, 2)
    eq("OG8 one patch", env.count_organize_patches(), 1)
    -- cl_reloadlua without "stop": the new load replaces the old set.
    local old = W.mine(cab).organize
    env.load_mod()
    W.tick()
    eq("OG8 reload: one set", W.mine(cab).n, 2)
    check("OG8 reload: a new button", W.mine(cab).organize ~= old)
    eq("OG8 reload: still one patch", env.count_organize_patches(), 1)
    eq("OG8 reload: the label sized once for the three that show", W.bars[cab].label.RectTransform.MaxSize.X, 440)
    -- Unloading ("stop", LuaCsSetup.cs:788): every button gone, the label as the game left it, the patch removed.
    env.hooks.stop["Quartermaster.organize.stop"]()
    eq("OG8 stop: none left", W.mine(cab).n, 0)
    eq("OG8 stop: the game's two remain", #W.buttons(cab), 2)
    eq("OG8 stop: label back to two buttons' width", W.bars[cab].label.RectTransform.MaxSize.X, 480)
    eq("OG8 stop: patch removed", env.count_organize_patches(), 0)
    -- A pushed label comes back up.
    env.load_mod()
    local cab2 = W.cabinet()
    W.create_gui(cab2, string.rep("x", 55))
    eq("OG8 pushed", W.bars[cab2].label.RectTransform.AbsoluteOffset.Y, 40)
    env.hooks.stop["Quartermaster.organize.stop"]()
    eq("OG8 stop: back up", W.bars[cab2].label.RectTransform.AbsoluteOffset.Y, 0)
    eq("OG8 stop: fitted for two", W.bars[cab2].label.RectTransform.MaxSize.X, 480)
end)

run_test("OG9 settings: off removes the buttons without a reload; keep 3; the start order; the order saved", function()
    local env, W, M = og_load()
    local cab = W.cabinet()
    W.create_gui(cab)
    W.open(cab)
    W.tick()
    eq("OG9 on: buttons", W.mine(cab).n, 2)
    env.settings.OrganizeEnabled.Value = false
    W.tick()
    eq("OG9 off: removed at once", W.mine(cab).n, 0)
    W.create_gui(cab)
    eq("OG9 off: none on a rebuilt bar", W.mine(cab).n, 0)
    env.settings.OrganizeEnabled.Value = true
    W.tick()
    eq("OG9 on again: back on the open cabinet", W.mine(cab).n, 2)

    -- Keep 3, and an order set in the Mods tab.
    env.settings.OrganizeKeepStacks.Value = 3
    env.settings.OrganizeSort.Value = "Quality"
    W.tick()
    check("OG9 tooltip follows the setting", W.mine(cab).sort.ToolTip.SanitizedValue:find("quality", 1, true) ~= nil)
    W.fill(cab, 1, W.P.revolver, 1, { quality = 3, })
    W.fill(cab, 2, W.P.revolver, 1, { quality = 1, })
    W.fill(cab, 3, W.P.revolver, 1, { quality = 3, })
    W.fill(cab, 4, W.P.revolver, 1, { quality = 3, })
    W.fill(cab, 5, W.P.bandage, 1, { quality = 2, })
    W.fill(cab, 6, W.P.revolver, 1, { quality = 3, })
    local boxes = W.with_boxes(cab, 1)
    W.mine(cab).organize.OnClicked()
    eq("OG9 keep 3, by quality", W.layout_text(cab, 1, 5), "revolverq3x1,revolverq3x1,revolverq3x1,bandageq2x1,")
    eq("OG9 the fourth and the lower quality below", W.layout_text(boxes[1], 1, 3), "revolverq3x1,revolverq1x1,")

    -- The order button: the next order, saved, and the main slots sorted again at once, nothing else moved.
    W.fill(boxes[1], 5, W.P.wire, 3)
    local below = W.layout_text(boxes[1])
    W.mine(cab).sort.OnClicked()
    check("OG9 next order, this cabinet's", og_sort_tip(W, cab):find("sort order: condition", 1, true) ~= nil)
    eq("OG9 the default not rewritten", env.settings.OrganizeSort.Value, "Quality")
    eq("OG9 saved", #env.saved_settings, 1)
    eq("OG9 saved the cabinets' store", env.saved_settings[1], env.settings.OrganizeSortByCabinet)
    eq("OG9 sorted by condition (all full: by name)", W.layout_text(cab, 1, 5),
        "bandageq2x1,revolverq3x1,revolverq3x1,revolverq3x1,")
    eq("OG9 nothing moved below", W.layout_text(boxes[1]), below)
    for _ = 1, 3 do W.mine(cab).sort.OnClicked() end
    check("OG9 round the five", og_sort_tip(W, cab):find("sort order: quantity", 1, true) ~= nil)
    eq("OG9 order list", table.concat(M.ORDERS, ","), "Name,Category,Quantity,Quality,Condition")
    -- SaveConfigValue's FluentResults return cannot be handed to Lua (not registered): saved, nothing logged; any
    -- other failure is logged once.
    ConfigService.SaveConfigValue = function(setting)
        env.saved_settings[#env.saved_settings + 1] = setting
        error("cannot convert clr type FluentResults.Result")
    end
    W.mine(cab).sort.OnClicked()
    eq("OG9 unconvertible result: saved", #env.saved_settings, 5)
    eq("OG9 unconvertible result: not logged", og_logs(env, "saving OrganizeSort"), 0)
    ConfigService.SaveConfigValue = function() error("simulated save failure") end
    W.mine(cab).sort.OnClicked()
    W.mine(cab).sort.OnClicked()
    eq("OG9 a failed save: logged once", og_logs(env, "simulated save failure"), 1)

    -- Without the sort setting: the order still moves on, until the Lua reloads.
    env, W = og_load()
    env.settings.OrganizeSort = nil
    env.load_mod()
    eq("OG9 missing setting said once", og_logs(env, "organize setting not found: OrganizeSort"), 1)
    cab = W.cabinet()
    W.create_gui(cab)
    check("OG9 starts by name", W.mine(cab).sort.ToolTip.SanitizedValue:find("name", 1, true) ~= nil)
    W.mine(cab).sort.OnClicked()
    check("OG9 then category", W.mine(cab).sort.ToolTip.SanitizedValue:find("category", 1, true) ~= nil)
end)

run_test("OG10 fail-safe: no character, no access, or an error: nothing moves, one log line, the game's buttons stay", function()
    local env, W = og_load()
    local cab, boxes = og_cabinet_world(W)
    W.create_gui(cab)
    local before = W.layout_text(cab) .. "|" .. W.layout_text(boxes[1]) .. "|" .. W.layout_text(boxes[2])
    local function now_text()
        return W.layout_text(cab) .. "|" .. W.layout_text(boxes[1]) .. "|" .. W.layout_text(boxes[2])
    end
    Character.Controlled = nil
    W.mine(cab).organize.OnClicked()
    W.mine(cab).sort.OnClicked()
    eq("OG10 no character: nothing", now_text(), before)
    check("OG10 no character: the order unchanged", og_sort_tip(W, cab):find("sort order: name", 1, true) ~= nil)
    Character.Controlled = W.ctl
    cab.Inventory._denied = true
    W.mine(cab).organize.OnClicked()
    W.mine(cab).sort.OnClicked()
    eq("OG10 no access: nothing", now_text(), before)
    check("OG10 no access: the order unchanged", og_sort_tip(W, cab):find("sort order: name", 1, true) ~= nil)
    eq("OG10 no access: nothing saved", #env.saved_settings, 0)
    cab.Inventory._denied = nil
    -- An inner container the character cannot use is left out.
    boxes[2].Inventory._denied = true
    W.mine(cab).organize.OnClicked()
    eq("OG10 a box it cannot use is untouched", W.layout_text(boxes[2]), ",fpgax5,wirex8,,,,,,,,,")
    boxes[2].Inventory._denied = nil

    -- An error while planning: logged once, nothing moved.
    env, W = og_load()
    cab, boxes = og_cabinet_world(W)
    W.create_gui(cab)
    before = now_text()
    cab.Inventory.HowManyCanBePut = function() error("simulated limit failure") end
    W.mine(cab).organize.OnClicked()
    W.mine(cab).organize.OnClicked()
    eq("OG10 error: nothing moved", now_text(), before)
    eq("OG10 error: logged once", og_logs(env, "simulated limit failure"), 1)
    eq("OG10 error: the game's buttons still there", W.buttons(cab)[2].Style.Name .. "," .. W.buttons(cab)[3].Style.Name,
        "SortItemsButton,MergeStacksButton")

    -- An error part way through the moves: every lifted item put back, none on the floor.
    env, W = og_load()
    cab, boxes = og_cabinet_world(W)
    W.create_gui(cab)
    local items = W.all_items(cab, boxes)
    local real_put = boxes[2].Inventory.TryPutItem
    local puts = 0
    boxes[2].Inventory.TryPutItem = function(...)
        puts = puts + 1
        if puts == 2 then error("simulated put failure") end
        return real_put(...)
    end
    W.mine(cab).organize.OnClicked()
    local out = 0
    for _, it in ipairs(items) do
        if it.ParentInventory == nil then out = out + 1 end
    end
    eq("OG10 put error: nothing on the floor", out, 0)
    eq("OG10 put error: logged once", og_logs(env, "simulated put failure"), 1)
end)

run_test("OG11 timing: one click on a full steel cabinet with five full toolboxes", function()
    local env, W, M = og_load()
    local cab = W.cabinet()
    local boxes = W.with_boxes(cab, 5)
    local types = {}
    for k = 1, 20 do types[k] = W.prefab(string.format("item%02d", k), { max = 32, char = 8, }) end
    for s = 1, 35 do
        W.fill(cab, s, types[(s - 1) % 20 + 1], 16, { quality = s % 3, })
    end
    for b, box in ipairs(boxes) do
        for s = 1, 12 do
            W.fill(box, s, types[(b * 12 + s) % 20 + 1], 8, { quality = (b + s) % 2, })
        end
    end
    W.create_gui(cab)
    local items = W.all_items(cab, boxes)
    -- The planner on its own (reading the cabinet first), then the whole click.
    local st = M.read_state(cab, false)
    local plan_started = os.clock()
    M.plan(st, { keep = 1, order = "Name", })
    local plan_ms = (os.clock() - plan_started) * 1000
    local started = os.clock()
    W.mine(cab).organize.OnClicked()
    local ms = (os.clock() - started) * 1000
    local out = 0
    for _, it in ipairs(items) do
        local parent = it.ParentInventory
        if parent ~= cab.Inventory then
            local inside = false
            for _, box in ipairs(boxes) do
                if parent == box.Inventory then inside = true end
            end
            if not inside then out = out + 1 end
        end
    end
    eq("OG11 nothing outside", out, 0)
    real_print(string.format("OG11 timing: %d items, click %.1f ms of which plan %.1f ms (%s), %d drops, %d slot puts, "
        .. "%d fallback puts, %d limit reads", #items, ms, plan_ms, env.logs[#env.logs], W.calls.drop, W.calls.put_slot,
        W.calls.put_any, W.calls.howmany))
end)

-- Rework 1: the safety nets each seen at work, device slots, kept quality, pinned items, the late check, the label
-- below the bar, Quantity on the sort button, tooltips and pruning.

run_test("OG12 a put refused everywhere and its own slot taken: every moved item goes back (full restore)", function()
    local env, W = og_load()
    local cab = W.cabinet(6, 1)
    W.with_boxes(cab, 1)
    local wire = W.fill(cab, 1, W.P.wire, 32)
    local odd = W.fill(cab, 2, W.P.revolver, 1, { quality = 1, })[1]
    local best = W.fill(cab, 3, W.P.revolver, 1, { quality = 3, })[1]
    W.create_gui(cab)
    -- The q1 revolver goes only in cabinet slot 2 (index 1), which the plan gives the wire.
    W.refuse = function(it, inv, i)
        return it == odd and not (inv == cab.Inventory and i == 1)
    end
    W.mine(cab).organize.OnClicked()
    eq("OG12 odd back in its own slot", W.where(odd, { cab, }), "c1:2")
    eq("OG12 nothing on the floor", next(W.floor), nil)
    eq("OG12 wire back", W.where(wire[1], { cab, }), "c1:1")
    eq("OG12 best back", W.where(best, { cab, }), "c1:3")
    eq("OG12 said so", og_logs(env, "putting everything moved back where it was"), 1)
end)

run_test("OG13 a refused put that fits its own slot stays there; the rest stays organized", function()
    local env, W = og_load()
    local cab = W.cabinet(6, 1)
    W.with_boxes(cab, 1)
    W.fill(cab, 1, W.P.wire, 32)
    local odd = W.fill(cab, 3, W.P.revolver, 1, { quality = 1, })[1]
    W.fill(cab, 5, W.P.revolver, 1, { quality = 3, })
    W.create_gui(cab)
    W.refuse = function(it, inv, i)
        return it == odd and not (inv == cab.Inventory and i == 2)
    end
    W.mine(cab).organize.OnClicked()
    eq("OG13 organized, the refused one in its own slot", W.layout_text(cab, 1, 6), "revolverq3x1,wirex32,revolverq1x1,,,")
    eq("OG13 no full restore", og_logs(env, "everything moved goes back"), 0)
end)

run_test("OG14 multiplayer check: the item's planned slot taken, it goes to any free slot", function()
    local env, W = og_load({ multiplayer = true, })
    local cab = W.cabinet(6, 1)
    W.with_boxes(cab, 1)
    W.fill(cab, 1, W.P.wire, 32)
    W.fill(cab, 3, W.P.revolver, 1, { quality = 3, })
    W.create_gui(cab)
    W.mine(cab).organize.OnClicked()
    local rev = cab.Inventory._slots[1][1]
    check("OG14 revolver first", rev ~= nil and rev.Prefab == W.P.revolver)
    rev.Drop(nil, false, false, false)
    cab.Inventory._place(W.item(W.P.harpoongun), 1)
    env.now = env.now + 1.6
    W.tick()
    eq("OG14 revolver back in the cabinet", rev.ParentInventory, cab.Inventory)
end)

run_test("OG15 multiplayer: a second check at 4 s catches a late drop; a later click does not cancel it", function()
    local env, W = og_load({ multiplayer = true, })
    local cab, _ = og_cabinet_world(W)
    W.create_gui(cab)
    local start = env.now
    W.mine(cab).organize.OnClicked()
    env.now = start + 1.5
    W.tick()
    eq("OG15 first check: nothing to do", og_logs(env, "left on the floor"), 0)
    -- The server's answer arrives late and drops an item.
    env.now = start + 2
    local tank = cab.Inventory._slots[4][1]
    tank.Drop(nil, false, false, false)
    W.tick()
    -- Clicks wait for the first check only.
    W.mine(cab).organize.OnClicked()
    eq("OG15 a click after the first check runs", og_logs(env, " moved ("), 2)
    env.now = start + 3.9
    W.tick()
    eq("OG15 not yet", tank.ParentInventory, nil)
    env.now = start + 4
    W.tick()
    check("OG15 put back by the first click's late check", tank.ParentInventory == cab.Inventory)
    eq("OG15 logged", og_logs(env, "1 items the server left on the floor were put back"), 1)
end)

run_test("OG16 an inner container that was only a source sends its event too", function()
    local _, W = og_load({ multiplayer = true, })
    local cab = W.cabinet(4, 1)
    local boxes = W.with_boxes(cab, 1)
    W.fill(boxes[1], 1, W.P.wire, 8)
    W.create_gui(cab)
    W.mine(cab).organize.OnClicked()
    eq("OG16 the wire went up", W.layout_text(cab, 1, 4), "wirex8,,,")
    local box_events = 0
    for _, inv in ipairs(W.events) do
        if inv == boxes[1].Inventory then box_events = box_events + 1 end
    end
    eq("OG16 the box's event", box_events, 1)
end)

run_test("OG17 planner: the safe plan when the full one has no room; its layout", function()
    local _, _, M = og_load()
    local st = og_state({ { slots = 2, lim = { a = 32, b = 32, }, }, { slots = 2, lim = { a = 8, b = 8, }, }, }, {
        { pid = "a", c = 1, s = 1, n = 32, },
        { pid = "a", c = 1, s = 2, n = 32, },
        { pid = "b", c = 2, s = 1, n = 8, },
    })
    local p = M.plan(st, { keep = 1, order = "Name", })
    eq("OG17 mode", p.mode, "safe")
    eq("OG17 rules hold", og_plan_problem(M, st, p), nil)
    eq("OG17 main", og_plan_text(st, p, 1), "ax32,ax24")
    eq("OG17 box", og_plan_text(st, p, 2), "ax8,bx8")
end)

run_test("OG18 planner: one type's overflow does not push another type's own overflow out of its box", function()
    local _, _, M = og_load()
    local st = og_state({ { slots = 3, lim = { t = 32, u = 32, }, }, { slots = 2, lim = { t = 8, u = 8, }, },
        { slots = 2, lim = { t = 8, u = 8, }, }, }, {
        { pid = "t", c = 1, s = 1, n = 32, },
        { pid = "u", c = 1, s = 2, n = 32, },
        { pid = "t", c = 1, s = 3, n = 8, },
        { pid = "t", c = 2, s = 1, n = 8, },
        { pid = "u", c = 2, s = 2, n = 8, },
    })
    local p = M.plan(st, { keep = 1, order = "Name", })
    eq("OG18 rules hold", og_plan_problem(M, st, p), nil)
    eq("OG18 the box keeps t and u", og_plan_text(st, p, 2), "tx8,ux8")
    eq("OG18 t's spill goes on", og_plan_text(st, p, 3), "tx8,")
end)

run_test("OG19 planner: an item its own slot no longer takes stays put; the rest is planned around it", function()
    local _, _, M = og_load()
    local conts = { { slots = 4, lim = { x = 0, a = 8, b = 8, }, }, { slots = 2, lim = { x = 0, a = 8, b = 8, }, }, }
    local units = {
        { pid = "x", c = 1, s = 1, },
        { pid = "b", c = 1, s = 3, },
        { pid = "a", c = 1, s = 4, },
        { pid = "a", c = 2, s = 2, n = 2, },
    }
    local st = og_state(conts, units)
    local p = M.plan(st, { keep = 1, order = "Name", })
    eq("OG19 planned", p.mode, "full")
    eq("OG19 rules hold but the pinned slot", og_plan_text(st, p, 1), "xx1,ax3,bx1,")
    st = og_state(conts, units)
    p = M.plan(st, { keep = 1, order = "Name", main_only = true, })
    eq("OG19 sort: planned", p.mode, "main")
    eq("OG19 sort: around it", og_plan_text(st, p, 1), "xx1,ax1,bx1,")
end)

-- A cabinet with a cargo scooter in a bottom slot (engineer_talent_items.xml:494-545: main slot 0 takes a battery,
-- containedstateindicatorslot 0; 11 sub slots of 32 take small and medium items) and a battery in it.
local function og_scooter(W, cab, slot)
    local scooter = W.container(W.prefab("cargoscooter", { tags = { "mediumitem", "mobilecontainer", }, }), {
        main = 1, main_ms = 1, main_tags = { "mobilebattery", }, main_exclude = {}, sub = 11, sub_ms = 32,
        sub_tags = { "smallitem", "mediumitem", },
        sub_exclude = { "toolbelt", "toolbox", "bandolier", "cargoscooter", "largemobilecontainer", },
        holdable = true, indicator = 0, })
    cab.Inventory._place(scooter.Item, slot)
    return scooter
end

run_test("OG20 device slots: the scooter's battery stays, no spare goes in its battery slot, its cargo slots fill", function()
    local _, W = og_load()
    local battery = W.prefab("batterycell", { max = 8, tags = { "smallitem", "mobilebattery", }, })
    local cab = W.cabinet(6, 2)
    local scooter = og_scooter(W, cab, 7)
    local own = W.fill(scooter, 1, battery, 1, { condition = 30, })[1]
    W.fill(cab, 1, battery, 3)
    W.fill(cab, 2, battery, 1, { condition = 0, })
    W.fill(cab, 3, W.P.wire, 32)
    W.fill(cab, 4, W.P.wire, 8)
    W.create_gui(cab)
    W.mine(cab).organize.OnClicked()
    eq("OG20 the scooter's battery stays", W.where(own, { scooter, }), "c1:1")
    eq("OG20 alone in its slot", #scooter.Inventory._slots[1], 1)
    eq("OG20 main", W.layout_text(cab, 1, 6), "batterycellx3,wirex32,,,,")
    eq("OG20 the cargo slots take the rest", W.layout_text(scooter, 2, 4), "batterycell 0x1,wirex8,")

    -- The transport case (containers.xml:437-476): its battery sub slot is the indicator slot (1) and its Containable
    -- carries status effects.
    local _, W2 = og_load()
    local battery2 = W2.prefab("batterycell", { max = 8, tags = { "smallitem", "mobilebattery", }, })
    local artifact = W2.prefab("alienartifact", { tags = { "alienartifact", }, })
    cab = W2.cabinet(4, 1)
    local case = W2.container(W2.prefab("artifacttransportcase", { tags = { "mediumitem", "mobilecontainer", }, }), {
        main = 1, main_ms = 1, main_tags = { "alienartifact", }, main_exclude = {}, sub = 1, sub_ms = 1,
        sub_tags = { "mobilebattery", }, sub_effects = true, indicator = 1, })
    cab.Inventory._place(case.Item, 5)
    local cell = W2.fill(case, 2, battery2, 1, { condition = 50, })[1]
    W2.fill(case, 1, artifact, 1)
    W2.fill(cab, 1, battery2, 2)
    W2.create_gui(cab)
    W2.mine(cab).organize.OnClicked()
    eq("OG20 the case's battery stays", W2.where(cell, { case, }), "c1:2")
    eq("OG20 the cabinet: its batteries (an artifact does not go in a cabinet)", W2.layout_text(cab, 1, 4),
        "batterycellx2,,,")
    eq("OG20 the case's artifact slot is storage: the artifact stays", W2.layout_text(case, 1, 1), "alienartifactx1")
    eq("OG20 no spare battery in the case", #case.Inventory._slots[2], 1)
end)

run_test("OG21 the label below the bar: the inventory's area shrinks, the window grows if needed, undone on stop", function()
    local env, W = og_load()
    local cab = W.cabinet()
    W.create_gui(cab, string.rep("x", 55))
    local bar = W.bars[cab]
    -- 0.05 + 40/460 of the content: the inventory's area takes the rest.
    local want = 1 - (0.05 + 40 / 460)
    check("OG21 pushed: area shrunk", math.abs(bar.custom.RectTransform.RelativeSize.Y - want) < 1e-9,
        tostring(bar.custom.RectTransform.RelativeSize.Y))
    eq("OG21 small label: the window keeps its height", bar.frame.Rect.Height, 500)
    -- A label taking most of the window: it grows (ItemContainer.cs:549-564).
    local tall = W.cabinet()
    W.create_gui(tall, string.rep("x", 55), 0.45)
    local tb = W.bars[tall]
    eq("OG21 tall: the window grows", tb.frame.Rect.Height, math.floor(500 + 2 * (0.45 + 40 / 460 - 0.5) * 460))
    eq("OG21 tall: its minimum too", tb.frame.RectTransform.MinSize.Y, tb.frame.Rect.Height)
    eq("OG21 tall: the content follows", tb.content.Rect.Height, tb.frame.Rect.Height - 40)
    eq("OG21 tall: the area at least half", tb.custom.RectTransform.RelativeSize.Y, 0.5)
    check("OG21 tall: label re-measured", tb.label.height_calcs > 0)
    env.hooks.stop["Quartermaster.organize.stop"]()
    eq("OG21 stop: label back up", bar.label.RectTransform.AbsoluteOffset.Y, 0)
    eq("OG21 stop: area back", bar.custom.RectTransform.RelativeSize.Y, 0.95)
    eq("OG21 stop: tall window back", tb.frame.Rect.Height, 500)
    eq("OG21 stop: its minimum back", tb.frame.RectTransform.MinSize.Y, 0)
    eq("OG21 stop: content back", tb.content.Rect.Height, 460)
    check("OG21 stop: tall area back", math.abs(tb.custom.RectTransform.RelativeSize.Y - 0.55) < 1e-9)
end)

run_test("OG22 the sort button's Quantity counts the copies below too, as Organize does", function()
    local env, W = og_load()
    local aaa = W.prefab("aaa", { max = 1, })
    local bbb = W.prefab("bbb", { max = 1, })
    local cab = W.cabinet(4, 1)
    local boxes = W.with_boxes(cab, 1)
    W.fill(cab, 1, bbb, 1)
    W.fill(cab, 2, bbb, 1)
    W.fill(cab, 3, aaa, 1)
    for s = 1, 3 do W.fill(boxes[1], s, aaa, 1) end
    W.create_gui(cab)
    env.settings.OrganizeSort.Value = "Category"
    W.mine(cab).sort.OnClicked()
    check("OG22 now Quantity", og_sort_tip(W, cab):find("sort order: quantity", 1, true) ~= nil)
    eq("OG22 aaa (4 copies) first", W.layout_text(cab, 1, 4), "aaax1,bbbx1,bbbx1,")
    eq("OG22 below untouched", W.layout_text(boxes[1], 1, 4), "aaax1,aaax1,aaax1,")
end)

run_test("OG23 tooltips: a new bar sets only its own; an order change sets all; removed items' entries dropped", function()
    local env, W, M = og_load()
    local cab = W.cabinet()
    W.create_gui(cab)
    W.mine(cab).organize.ToolTip = "sentinel"
    local other = W.cabinet()
    W.create_gui(other)
    eq("OG23 the first bar untouched", W.mine(cab).organize.ToolTip, "sentinel")
    env.settings.OrganizeSort.Value = "Quality"
    W.tick()
    check("OG23 an order change sets every bar", W.mine(cab).organize.ToolTip ~= "sentinel")
    eq("OG23 two entries", M.get_entries()[cab.Item.ID] ~= nil and M.get_entries()[other.Item.ID] ~= nil, true)
    cab.Item.Removed = true
    env.hooks.roundEnd["Quartermaster.organize.roundEnd"]()
    eq("OG23 removed item dropped at round end", M.get_entries()[cab.Item.ID], nil)
    check("OG23 the other kept", M.get_entries()[other.Item.ID] ~= nil)
    other.Item.Removed = true
    W.open(W.cabinet())
    W.tick()
    eq("OG23 dropped on the next open too", M.get_entries()[other.Item.ID], nil)
end)

run_test("OG24 an item in a device slot is not read: Quantity does not count the scooters' batteries", function()
    local env, W = og_load()
    local battery = W.prefab("batterycell", { max = 1, tags = { "smallitem", "mobilebattery", }, })
    local bbb = W.prefab("bbb", { max = 1, })
    local cab = W.cabinet(4, 2)
    for slot = 5, 6 do W.fill(og_scooter(W, cab, slot), 1, battery, 1) end
    W.fill(cab, 1, battery, 1)
    W.fill(cab, 2, bbb, 1)
    W.fill(cab, 3, bbb, 1)
    env.settings.OrganizeSort.Value = "Quantity"
    W.create_gui(cab)
    W.mine(cab).organize.OnClicked()
    -- One stack of each kept; the second bbb goes to a scooter's cargo slots.
    eq("OG24 bbb (2 copies) before the one counted battery", W.layout_text(cab, 1, 4), "bbbx1,batterycellx1,,")
end)

-- Rework 2: a container with a powered slot is a device as a whole; the fallbacks and the checks each seen at work.

run_test("OG25 the fallback never puts an item in a device slot", function()
    local _, W = og_load()
    local battery = W.prefab("batterycell", { max = 1, tags = { "smallitem", "mobilebattery", }, })
    local cab = W.cabinet(2, 1)
    local scooter = og_scooter(W, cab, 3)
    local a = W.fill(cab, 1, battery, 1)[1]
    local b = W.fill(cab, 2, battery, 1)[1]
    local rev = W.fill(scooter, 6, W.P.revolver, 1)[1]
    W.create_gui(cab)
    -- The scooter's cargo slots refuse the spare battery: only its battery slot would take it.
    W.refuse = function(it, inv, i) return it == b and inv == scooter.Inventory and i >= 1 end
    W.mine(cab).organize.OnClicked()
    eq("OG25 the battery slot stays empty", #scooter.Inventory._slots[1], 0)
    eq("OG25 a back", W.where(a, { cab, scooter, }), "c1:1")
    eq("OG25 b back", W.where(b, { cab, scooter, }), "c1:2")
    eq("OG25 the revolver back", W.where(rev, { cab, scooter, }), "c2:6")
    eq("OG25 nothing on the floor", next(W.floor), nil)
end)

run_test("OG26 status effects on a main or a sub Containable make the whole container a device; none, all storage", function()
    local _, W = og_load()
    local function box(id, spec)
        spec.main_tags, spec.main_exclude, spec.sub_tags, spec.sub_ms = { "smallitem", }, {}, { "smallitem", }, 1
        spec.holdable = true
        return W.container(W.prefab(id, { tags = { "mediumitem", "mobilecontainer", }, }), spec)
    end
    local cab = W.cabinet(2, 3)
    local main_fx = box("mainfxbox", { main = 1, sub = 2, main_effects = true, })
    local sub_fx = box("subfxbox", { main = 2, sub = 1, sub_effects = true, })
    local plain = box("plainbox", { main = 2, sub = 1, })
    cab.Inventory._place(main_fx.Item, 3)
    cab.Inventory._place(sub_fx.Item, 4)
    cab.Inventory._place(plain.Item, 5)
    local in_main_fx = W.fill(main_fx, 2, W.P.fpga, 1)[1]
    local in_sub_fx = W.fill(sub_fx, 1, W.P.fpga, 1)[1]
    W.fill(cab, 1, W.P.revolver, 1, { quality = 3, })
    local spare = W.fill(cab, 2, W.P.revolver, 1, { quality = 1, })[1]
    W.create_gui(cab)
    W.mine(cab).organize.OnClicked()
    eq("OG26 the spare revolver skips both devices", W.where(spare, { cab, main_fx, sub_fx, plain, }), "c4:1")
    eq("OG26 main-effects box untouched", W.layout_text(main_fx, 1, 3), ",fpgax1,")
    eq("OG26 sub-effects box untouched", W.layout_text(sub_fx, 1, 3), "fpgax1,,")
    eq("OG26 their items not read", W.where(in_main_fx, { main_fx, }) .. " " .. W.where(in_sub_fx, { sub_fx, }),
        "c1:2 c1:1")
    eq("OG26 the cabinet keeps one revolver and no fpga", W.layout_text(cab, 1, 2), "revolverq3x1,")
end)

run_test("OG27 multiplayer check: a dropped item goes back to its planned slot, not its old one", function()
    local env, W = og_load({ multiplayer = true, })
    local cab = W.cabinet(4, 1)
    W.with_boxes(cab, 1)
    local wire = W.fill(cab, 3, W.P.wire, 32)
    W.create_gui(cab)
    W.mine(cab).organize.OnClicked()
    eq("OG27 moved up", W.where(wire[1], { cab, }), "c1:1")
    wire[1].Drop(nil, false, false, false)
    env.now = env.now + 1.5
    W.tick()
    eq("OG27 back in its planned slot", W.where(wire[1], { cab, }), "c1:1")
end)

run_test("OG28 full restore: an item its own slot refuses on the way back goes to any free slot", function()
    local env, W = og_load()
    local cab = W.cabinet(6, 1)
    W.with_boxes(cab, 1)
    local wire = W.fill(cab, 1, W.P.wire, 32)
    local odd = W.fill(cab, 2, W.P.revolver, 1, { quality = 1, })[1]
    local best = W.fill(cab, 3, W.P.revolver, 1, { quality = 3, })[1]
    W.create_gui(cab)
    -- As OG12, and once the restore has begun the best revolver is refused in the first three slots, its own too.
    W.refuse = function(it, inv, i)
        if it == odd then return not (inv == cab.Inventory and i == 1) end
        return it == best and og_logs(env, "found no slot") > 0 and i <= 2
    end
    W.mine(cab).organize.OnClicked()
    eq("OG28 restore ran", og_logs(env, "putting everything moved back where it was"), 1)
    eq("OG28 best in the first free slot", W.where(best, { cab, }), "c1:4")
    eq("OG28 wire back", W.where(wire[1], { cab, }), "c1:1")
    eq("OG28 odd back", W.where(odd, { cab, }), "c1:2")
    eq("OG28 nothing on the floor", next(W.floor), nil)
end)

run_test("OG29 a refused put falls back to a free slot in a container below", function()
    local env, W = og_load()
    local cab = W.cabinet(2, 1)
    local boxes = W.with_boxes(cab, 1)
    W.fill(cab, 1, W.P.revolver, 1, { quality = 3, })
    local odd = W.fill(cab, 2, W.P.revolver, 1, { quality = 1, })[1]
    W.fill(boxes[1], 1, W.P.wire, 8)
    W.create_gui(cab)
    W.refuse = function(it, inv, i) return it == odd and inv == boxes[1].Inventory and i == 0 end
    W.mine(cab).organize.OnClicked()
    eq("OG29 the wire went up", W.layout_text(cab, 1, 2), "revolverq3x1,wirex8")
    eq("OG29 odd in the box's next slot", W.where(odd, { cab, boxes[1], }), "c2:2")
    eq("OG29 no full restore", og_logs(env, "everything moved goes back"), 0)
end)

run_test("OG30 full restore lifts first: two items that swapped slots both get their own back", function()
    local env, W = og_load()
    local cab = W.cabinet(6, 1)
    W.with_boxes(cab, 1)
    local best = W.fill(cab, 1, W.P.revolver, 1, { quality = 3, })[1]
    local band = W.fill(cab, 2, W.P.bandage, 1)[1]
    local odd = W.fill(cab, 3, W.P.revolver, 1, { quality = 1, })[1]
    local wire = W.fill(cab, 4, W.P.wire, 32)
    W.create_gui(cab)
    -- The plan swaps the bandage and the best revolver and gives the wire odd's slot, the only one odd goes in.
    W.refuse = function(it, inv, i) return it == odd and not (inv == cab.Inventory and i == 2) end
    W.mine(cab).organize.OnClicked()
    eq("OG30 restore ran", og_logs(env, "putting everything moved back where it was"), 1)
    eq("OG30 best back", W.where(best, { cab, }), "c1:1")
    eq("OG30 bandage back", W.where(band, { cab, }), "c1:2")
    eq("OG30 odd back", W.where(odd, { cab, }), "c1:3")
    eq("OG30 wire back", W.where(wire[1], { cab, }), "c1:4")
end)

run_test("OG31 multiplayer checks put back only items the click moved; one the player dropped stays down", function()
    local env, W = og_load({ multiplayer = true, })
    local cab = W.cabinet(4, 1)
    W.with_boxes(cab, 1)
    local rev = W.fill(cab, 1, W.P.revolver, 1, { quality = 3, })[1]
    local wire = W.fill(cab, 3, W.P.wire, 32)
    W.create_gui(cab)
    local start = env.now
    W.mine(cab).organize.OnClicked()
    eq("OG31 the revolver stayed, the wire moved", W.layout_text(cab, 1, 4), "revolverq3x1,wirex32,,")
    env.now = start + 1.6
    W.tick()
    rev.Drop(nil, false, false, false)
    wire[1].Drop(nil, false, false, false)
    env.now = start + 4
    W.tick()
    eq("OG31 the player's drop stays on the floor", W.where(rev, { cab, }), "floor")
    eq("OG31 the moved wire is put back", W.where(wire[1], { cab, }), "c1:2")
end)

-- The on-screen messages that say items were left on the floor.
local function og_floor_said(env)
    local n = 0
    for _, m in ipairs(env.messages) do
        if m.text:find("could not be put back and are on the floor", 1, true) then n = n + 1 end
    end
    return n
end

local function og_on_floor(W)
    local n = 0
    for _ in pairs(W.floor) do n = n + 1 end
    return n
end

run_test("OG32 an error part way: an item whose Drop threw after taking it out is put back too; one that cannot be "
    .. "put back is counted, logged and said on screen; multiplayer checks the floor after the rescue", function()
    local env, W, organize = og_load({ multiplayer = true, })
    local cab, boxes = og_cabinet_world(W)
    W.create_gui(cab)
    local items = W.all_items(cab, boxes)
    -- The second item lifted: out of its slot, then the call throws.
    local drops, victim = 0, nil
    for _, it in ipairs(items) do
        local real = it.Drop
        it.Drop = function(...)
            drops = drops + 1
            real(...)
            if drops == 2 then
                victim = it
                error("simulated drop failure", 0)
            end
        end
    end
    W.mine(cab).organize.OnClicked()
    check("OG32 the drop failed", victim ~= nil)
    eq("OG32 logged once", og_logs(env, "simulated drop failure"), 1)
    eq("OG32 the item whose Drop threw is back", victim ~= nil and W.where(victim, { cab, boxes[1], boxes[2], }) ~= "floor",
        true)
    eq("OG32 nothing on the floor", og_on_floor(W), 0)
    eq("OG32 multiplayer: the floor check pending", organize.is_pending(), true)
    -- A rescue that cannot put an item back: counted, logged, said.
    env, W = og_load()
    cab, boxes = og_cabinet_world(W)
    W.create_gui(cab)
    local real_put = boxes[2].Inventory.TryPutItem
    local puts, put_failed = 0, false
    boxes[2].Inventory.TryPutItem = function(...)
        puts = puts + 1
        if puts == 2 then
            put_failed = true
            error("simulated put failure", 0)
        end
        return real_put(...)
    end
    W.refuse = function() return put_failed end
    W.mine(cab).organize.OnClicked()
    local out = og_on_floor(W)
    check("OG32 some items stay out", out > 0)
    eq("OG32 the count logged", og_logs(env, "after the error " .. out .. " items could not be put back"), 1)
    eq("OG32 said on screen", og_floor_said(env), 1)
    eq("OG32 the message", env.messages[#env.messages].text,
        "Organize: " .. out .. " items could not be put back and are on the floor. See the console (F3).")
end)

run_test("OG33 multiplayer check: one item whose put-back throws is counted as lost; the others are put back and "
    .. "their events sent; said on screen", function()
    local env, W = og_load({ multiplayer = true, })
    local cab = W.cabinet(6, 1)
    W.with_boxes(cab, 1)
    local a = W.fill(cab, 3, W.P.revolver, 1, { quality = 3, })[1]
    local b = W.fill(cab, 4, W.P.wire, 8)[1]
    W.create_gui(cab)
    local start = env.now
    W.mine(cab).organize.OnClicked()
    eq("OG33 both moved", W.where(a, { cab, }) .. "/" .. W.where(b, { cab, }), "c1:1/c1:2")
    a.Drop(nil, false, false, false)
    b.Drop(nil, false, false, false)
    local real_put = cab.Inventory.TryPutItem
    cab.Inventory.TryPutItem = function(it, ...)
        if it == a then error("simulated check failure", 0) end
        return real_put(it, ...)
    end
    local events = #W.events
    env.now = start + 1.5
    W.tick()
    eq("OG33 the other put back", W.where(b, { cab, }), "c1:2")
    eq("OG33 its event sent", #W.events - events, 1)
    eq("OG33 logged", og_logs(env, "1 items the server left on the floor were put back; 1 could not be and are on "
        .. "the floor"), 1)
    eq("OG33 the error logged", og_logs(env, "simulated check failure"), 1)
    eq("OG33 said on screen", og_floor_said(env), 1)
end)

run_test("OG34 a full restore that cannot put an item back: logged after the restore ran, and said on screen",
    function()
    local env, W = og_load()
    local cab = W.cabinet(6, 1)
    W.with_boxes(cab, 1)
    W.fill(cab, 1, W.P.wire, 32)
    local odd = W.fill(cab, 2, W.P.revolver, 1, { quality = 1, })[1]
    W.fill(cab, 3, W.P.revolver, 1, { quality = 3, })
    W.create_gui(cab)
    -- The q1 revolver goes nowhere once lifted, its own slot included.
    local lifted = false
    local real_drop = odd.Drop
    odd.Drop = function(...)
        lifted = true
        return real_drop(...)
    end
    W.refuse = function(it) return it == odd and lifted end
    W.mine(cab).organize.OnClicked()
    eq("OG34 on the floor", W.where(odd, { cab, }), "floor")
    local first, second = nil, nil
    for i, line in ipairs(env.logs) do
        if line:find("putting everything moved back where it was", 1, true) then first = i end
        if line:find("1 items could not be put back and are on the floor", 1, true) then second = i end
    end
    check("OG34 the restore said, then what it could not do", first ~= nil and second ~= nil and first < second)
    eq("OG34 said on screen", og_floor_said(env), 1)
    eq("OG34 the click's line: 1 left out", og_logs(env, ", 1 left out"), 1)
end)

run_test("OG35 multiplayer: the Lua stopping (a reload or unload) runs the pending checks first", function()
    local env, W, organize = og_load({ multiplayer = true, })
    local cab = W.cabinet(4, 1)
    W.with_boxes(cab, 1)
    W.fill(cab, 1, W.P.revolver, 1, { quality = 3, })
    local wire = W.fill(cab, 3, W.P.wire, 32)
    W.create_gui(cab)
    W.mine(cab).organize.OnClicked()
    wire[1].Drop(nil, false, false, false)
    eq("OG35 pending", organize.is_pending(), true)
    env.hooks.stop["Quartermaster.organize.stop"]()
    eq("OG35 put back at stop", W.where(wire[1], { cab, }), "c1:2")
    eq("OG35 logged", og_logs(env, "1 items the server left on the floor were put back"), 1)
    eq("OG35 none pending", organize.is_pending(), false)
end)

run_test("OG38 multiplayer: an item left on the floor is said on screen once, not again by the checks that still find it",
    function()
    -- A full restore that cannot put an item back (as OG34), then both checks.
    local env, W = og_load({ multiplayer = true, })
    local cab = W.cabinet(6, 1)
    W.with_boxes(cab, 1)
    W.fill(cab, 1, W.P.wire, 32)
    local odd = W.fill(cab, 2, W.P.revolver, 1, { quality = 1, })[1]
    W.fill(cab, 3, W.P.revolver, 1, { quality = 3, })
    W.create_gui(cab)
    local lifted = false
    local real_drop = odd.Drop
    odd.Drop = function(...)
        lifted = true
        return real_drop(...)
    end
    W.refuse = function(it) return it == odd and lifted end
    local start = env.now
    W.mine(cab).organize.OnClicked()
    eq("OG38 on the floor", W.where(odd, { cab, }), "floor")
    env.now = start + 1.5
    W.tick()
    env.now = start + 4
    W.tick()
    eq("OG38 the checks still find it (logged)", og_logs(env, "1 could not be and are on the floor"), 2)
    eq("OG38 said on screen once", og_floor_said(env), 1)
    -- A check that cannot put an item back (as OG33): said at the first check only.
    env, W = og_load({ multiplayer = true, })
    cab = W.cabinet(6, 1)
    W.with_boxes(cab, 1)
    local a = W.fill(cab, 3, W.P.revolver, 1, { quality = 3, })[1]
    W.fill(cab, 4, W.P.wire, 8)
    W.create_gui(cab)
    start = env.now
    W.mine(cab).organize.OnClicked()
    a.Drop(nil, false, false, false)
    local real_put = cab.Inventory.TryPutItem
    cab.Inventory.TryPutItem = function(it, ...)
        if it == a then error("simulated check failure", 0) end
        return real_put(it, ...)
    end
    env.now = start + 1.5
    W.tick()
    env.now = start + 4
    W.tick()
    eq("OG38 a check's loss: said once", og_floor_said(env), 1)
end)

run_test("OG39 multiplayer: a check (the stop-time one included) leaves a moved item that is now removed alone",
    function()
    local env, W, organize = og_load({ multiplayer = true, })
    local cab = W.cabinet(4, 1)
    W.with_boxes(cab, 1)
    W.fill(cab, 1, W.P.revolver, 1, { quality = 3, })
    local wire = W.fill(cab, 3, W.P.wire, 32)
    W.create_gui(cab)
    W.mine(cab).organize.OnClicked()
    wire[1].Drop(nil, false, false, false)
    wire[1].Removed = true
    eq("OG39 pending", organize.is_pending(), true)
    env.hooks.stop["Quartermaster.organize.stop"]()
    eq("OG39 the removed item not put back", W.where(wire[1], { cab, }), "floor")
    eq("OG39 nothing logged as put back", og_logs(env, "items the server left on the floor were put back"), 0)
    eq("OG39 nothing said", og_floor_said(env), 0)
end)

run_test("OG36b the buttons' tooltips without English.xml texts: as English.xml says them", function()
    local _, W = og_load()
    local cab = W.cabinet()
    W.create_gui(cab)
    local tip = function(b) return b.ToolTip ~= nil and (b.ToolTip.SanitizedValue or b.ToolTip.Value or b.ToolTip) end
    eq("OG36b Organize", tip(W.mine(cab).organize), "Organize: keep the best stack of each item here, put the extras in "
        .. "the containers in the bottom slots, and sort by name.")
    eq("OG36b sort order", tip(W.mine(cab).sort), "Sort order: name. Click for the next order; sorts this cabinet "
        .. "again at once.")
end)

run_test("OG36 a fallback to another free slot is in the click's line", function()
    local env, W = og_load()
    local cab = W.cabinet(6, 1)
    local boxes = W.with_boxes(cab, 1)
    W.fill(cab, 1, W.P.wire, 32)
    W.fill(cab, 2, W.P.wire, 8)
    W.create_gui(cab)
    W.refuse = function(it, inv) return inv == boxes[1].Inventory and it.Prefab == W.P.wire end
    W.mine(cab).organize.OnClicked()
    eq("OG36 said", og_logs(env, " in another free slot"), 1)
end)

run_test("OG37 settings and install failures: a lookup that throws is said with its error; no ConfigService, a sort "
    .. "save that throws, a check that throws, and no CreateGUI patch each logged once, Organize still working",
    function()
    local env = new_env()
    local W = og_world(env)
    local real_try = ConfigService.TryGetConfig
    ConfigService.TryGetConfig = function(kind, package, name)
        if name == "OrganizeKeepStacks" then error("config store broken", 0) end
        return real_try(kind, package, name)
    end
    env.load_mod()
    eq("OG37 the lookup's error said", og_logs(env, "reading the organize setting OrganizeKeepStacks failed (config "
        .. "store broken); using the default."), 1)
    eq("OG37 not called missing", og_logs(env, "organize setting not found"), 0)
    local cab = W.cabinet()
    W.create_gui(cab)
    eq("OG37 the buttons still come", W.mine(cab).n, 2)
    -- No ConfigService: the defaults, said once.
    env = new_env()
    W = og_world(env)
    ConfigService = nil
    env.load_mod()
    eq("OG37 no ConfigService: said", og_logs(env, "organize settings not found (needs Lua For Barotrauma"), 1)
    cab = W.cabinet()
    W.create_gui(cab)
    eq("OG37 no ConfigService: buttons", W.mine(cab).n, 2)
    -- A store whose write throws: logged once, the cabinet's order still changes for this load.
    env, W = og_load()
    env.settings.OrganizeSortByCabinet.TrySetValue = function() error("simulated write failure", 0) end
    cab = W.cabinet()
    W.create_gui(cab)
    W.mine(cab).sort.OnClicked()
    W.mine(cab).sort.OnClicked()
    eq("OG37 the write's error logged once", og_logs(env, "simulated write failure"), 1)
    check("OG37 the order went on locally", og_sort_tip(W, cab):find("sort order: quantity", 1, true) ~= nil)
    -- A multiplayer check that throws outright: logged once, the next tick runs.
    local organize
    env, W, organize = og_load({ multiplayer = true, })
    cab = og_cabinet_world(W)
    W.create_gui(cab)
    W.mine(cab).organize.OnClicked()
    local real_events = cab.Inventory.CreateNetworkEvent
    cab.Inventory._slots[4][1].Drop(nil, false, false, false)
    cab.Inventory.CreateNetworkEvent = function() error("simulated event failure", 0) end
    env.now = env.now + 1.5
    W.tick()
    cab.Inventory.CreateNetworkEvent = real_events
    eq("OG37 the check's error logged", og_logs(env, "simulated event failure"), 1)
    eq("OG37 clicks run again", organize.is_pending(), false)
    -- The CreateGUI patch refused: logged once; the open window still gets the buttons.
    env = new_env()
    W = og_world(env)
    env.fail_patch = "CreateGUI"
    env.load_mod()
    eq("OG37 the patch's failure logged", og_logs(env, "Hook.Patch(ItemContainer.CreateGUI)"), 1)
    eq("OG37 not patched", Quartermaster.organize.is_patched(), false)
    cab = W.cabinet()
    W.create_gui(cab)
    eq("OG37 no buttons at build", W.mine(cab).n, 0)
    W.open(cab)
    W.tick()
    eq("OG37 the open window gets them", W.mine(cab).n, 2)
end)

-- Small stacks into the containers (OrganizePackSmall) -------------------------------------------------------

-- The owner's Large Cabinet: 35 main slots, each one material (12 small stacks of 8 or fewer, 23 full stacks of 32),
-- and five full Storage Containers below holding the extras of 21 of the full ones, split by the container's limit
-- (8 a slot: maxstacksizecharacterinventory, materials.xml; 12 slots, tools.xml:72). Materials stack to 32 in the
-- cabinet (maxstacksize, materials.xml).
local OG_SMALL = {
    { "incendium", 2, }, { "fulgurium", 3, }, { "magnesium", 3, }, { "dementonite", 4, }, { "potassium", 4, },
    { "physicorium", 5, }, { "thorium", 5, }, { "lithium", 6, }, { "uranium", 6, }, { "sodium", 7, }, { "calcium", 8, },
    { "chlorine", 8, },
}
-- Full stacks up, and how many extras each has below.
local OG_FULL = {
    { "steel", 40, }, { "plastic", 40, }, { "scrap", 40, }, { "aluminium", 32, }, { "rubber", 32, }, { "wire", 32, },
    { "iron", 24, }, { "titaniumaluminiumalloy", 24, }, { "copper", 24, }, { "organicfiber", 24, },
    { "ballisticfiber", 24, }, { "fpga", 24, }, { "tin", 16, }, { "phosphorus", 16, }, { "silicon", 16, },
    { "lead", 16, }, { "flashpowder", 16, }, { "battery", 16, }, { "carbon", 8, }, { "zinc", 8, }, { "titanium", 8, },
    { "flare", 0, }, { "antidama1", 0, },
}

local function og_owner_cabinet(W)
    local cab = W.cabinet()
    local boxes = W.with_boxes(cab, 5)
    local s = 0
    local prefabs = {}
    local function material(name)
        if prefabs[name] == nil then prefabs[name] = W.prefab(name, { max = 32, char = 8, cat = 0x100, }) end
        return prefabs[name]
    end
    for _, m in ipairs(OG_SMALL) do
        s = s + 1
        W.fill(cab, s, material(m[1]), m[2])
    end
    local b, bs = 1, 0
    for _, m in ipairs(OG_FULL) do
        s = s + 1
        W.fill(cab, s, material(m[1]), 32)
        local left = m[2]
        while left > 0 do
            bs = bs + 1
            if bs > 12 then b, bs = b + 1, 1 end
            local n = math.min(8, left)
            W.fill(boxes[b], bs, material(m[1]), n)
            left = left - n
        end
    end
    assert(s == 35 and b == 5 and bs == 12, "the owner's cabinet: 35 main slots, five full boxes")
    return cab, boxes
end

-- Slots holding something, per container of a plan: { [c] = n }, and the sum over the inner containers.
local function og_used(plan, n_conts)
    local used, inner = {}, 0
    for c = 1, n_conts do
        local n = 0
        for _, units in pairs(plan.layout[c] or {}) do
            if #units > 0 then n = n + 1 end
        end
        used[c] = n
        if c > 1 then inner = inner + n end
    end
    return used, inner
end

run_test("OG40 packing: the owner's cabinet; 12 small stacks go down, 12 extras come up, 30 container slots freed",
    function()
    local env, W, M = og_load()
    local cab, boxes = og_owner_cabinet(W)
    local st = M.read_state(cab)
    local off = M.plan(st, { keep = 1, order = "Name", pack_small = false, })
    local on = M.plan(st, { keep = 1, order = "Name", pack_small = true, })
    eq("OG40 off: full plan", off.mode, "full")
    eq("OG40 on: full plan", on.mode, "full")
    check("OG40 on: rules hold", og_plan_problem(M, st, on) == nil, og_plan_problem(M, st, on))
    local used_off, inner_off = og_used(off, 6)
    local used_on, inner_on = og_used(on, 6)
    eq("OG40 off: 35 main slots used", used_off[1], 35)
    eq("OG40 off: the 60 container slots used", inner_off, 60)
    eq("OG40 on: still 35 main slots used", used_on[1], 35)
    eq("OG40 on: 30 container slots freed", inner_off - inner_on, 30)
    eq("OG40 on: twelve swaps", on.packed, 12)
    -- Every small material is below now, whole (one stack each); twelve extras of 32 take their main slots.
    local up = {}
    for _, units in pairs(on.layout[1]) do
        local pid = units[1].pid
        up[pid] = (up[pid] or 0) + 1
    end
    for _, m in ipairs(OG_SMALL) do eq("OG40 " .. m[1] .. " went down", up[m[1]], nil) end
    local stacks_below = {}
    for c = 2, 6 do
        for _, units in pairs(on.layout[c]) do
            stacks_below[units[1].pid] = (stacks_below[units[1].pid] or 0) + 1
        end
    end
    for _, m in ipairs(OG_SMALL) do eq("OG40 " .. m[1] .. " in one container slot", stacks_below[m[1]], 1) end
    local twice = {}
    for pid, n in pairs(up) do
        if n == 2 then twice[#twice + 1] = pid end
    end
    table.sort(twice)
    -- The most slots freed first (four: 32 of 40 or all 32), then three (all 24); equal ones by name.
    eq("OG40 the extras that came up", table.concat(twice, ","), "aluminium,ballisticfiber,copper,fpga,iron,"
        .. "organicfiber,plastic,rubber,scrap,steel,titaniumaluminiumalloy,wire")
    -- The click: the plan carried out, nothing outside, and one console line naming the swaps.
    local items = W.all_items(cab, boxes)
    local started = os.clock()
    W.create_gui(cab)
    W.mine(cab).organize.OnClicked()
    local ms = (os.clock() - started) * 1000
    local out, used_boxes = 0, 0
    for _, it in ipairs(items) do
        local inside = it.ParentInventory == cab.Inventory
        for _, box in ipairs(boxes) do
            if it.ParentInventory == box.Inventory then inside = true end
        end
        if not inside then out = out + 1 end
    end
    for _, box in ipairs(boxes) do
        for s = 1, 12 do
            if #box.Inventory._slots[s] > 0 then used_boxes = used_boxes + 1 end
        end
    end
    eq("OG40 click: nothing outside", out, 0)
    eq("OG40 click: 30 container slots used", used_boxes, 30)
    eq("OG40 click: the line says the swaps", og_logs(env, "12 small stacks into the containers"), 1)
    local first = env.logs[#env.logs]
    -- Clicked again, twice: nothing moves (the console's count, drops and slot puts), and the swaps are still the plan.
    local function again_clicks(e, w, c)
        local moved, timing = {}, {}
        for k = 2, 3 do
            local drops, puts = w.calls.drop, w.calls.put_slot
            local t0 = os.clock()
            w.mine(c).organize.OnClicked()
            timing[k] = (os.clock() - t0) * 1000
            moved[k] = e.logs[#e.logs]:match("(%d+) moved") .. "/" .. (w.calls.drop - drops) .. "/"
                .. (w.calls.put_slot - puts)
        end
        return moved, timing
    end
    local moved, timing = again_clicks(env, W, cab)
    eq("OG40 the second click moves nothing", moved[2], "0/0/0")
    eq("OG40 the third click moves nothing", moved[3], "0/0/0")
    eq("OG40 the later clicks: still the twelve swaps planned", og_logs(env, "12 small stacks into the containers"), 3)
    eq("OG40 settled: no line says otherwise", og_logs(env, "not settled"), 0)
    local plans_on = M.plan(M.read_state(cab), { keep = 1, order = "Name", pack_small = true, }).plans
    -- Packing off: the same.
    local env_off, W_off, M_off = og_load()
    env_off.settings.OrganizePackSmall.Value = false
    local cab_off = og_owner_cabinet(W_off)
    W_off.create_gui(cab_off)
    W_off.mine(cab_off).organize.OnClicked()
    local first_off = env_off.logs[#env_off.logs]
    local moved_off = again_clicks(env_off, W_off, cab_off)
    eq("OG40 off: the second click moves nothing", moved_off[2], "0/0/0")
    eq("OG40 off: the third click moves nothing", moved_off[3], "0/0/0")
    real_print(string.format("OG40 timing: the owner's cabinet, %d items, three clicks with packing %.1f, %.1f, %.1f ms "
        .. "(%s; then %s and %s moved/drops/puts); off: %s; plans per click: on %d then %d, off %d then %d", #items, ms,
        timing[2], timing[3], first, moved[2], moved[3], first_off, on.plans,
        plans_on, off.plans, M_off.plan(M_off.read_state(cab_off), { keep = 1, order = "Name", pack_small = false, }).plans))
end)

-- OG41's random cabinet for a seed: the planner state, the stacks kept and the sort order.
local function og_random_cabinet(M, seed)
    local r = og_random(seed * 7919)
    local n_types = r(10) + 1
    local pids = {}
    for k = 1, n_types do pids[k] = "t" .. k end
    local conts = {}
    local main_lim = {}
    for _, pid in ipairs(pids) do main_lim[pid] = ({ 0, 1, 8, 32, 32, 32, })[r(6)] end
    conts[1] = { slots = r(14) + 2, lim = main_lim, }
    for c = 2, r(4) + 1 do
        local slots = r(8) + 1
        local lim = {}
        for _, pid in ipairs(pids) do
            local l = ({ 0, 1, 4, 8, 8, 8, })[r(6)]
            if r(6) == 1 then
                local per = {}
                for s = 1, slots do per[s] = r(2) == 1 and l or (r(2) == 1 and 0 or 2) end
                lim[pid] = per
            else
                lim[pid] = l
            end
        end
        conts[c] = { slots = slots, lim = lim, }
    end
    local units = {}
    for c, spec in ipairs(conts) do
        for s = 1, spec.slots do
            if r(5) ~= 1 then
                local pid = pids[r(n_types)]
                local l = spec.lim[pid]
                l = type(l) == "table" and l[s] or l
                if l > 0 or r(20) == 1 then
                    local cls = ({ "full", "full", "full", "full", "partial", "empty", })[r(6)]
                    local n = (cls == "partial" or l <= 0) and 1 or (r(3) == 1 and r(math.min(l, 8)) or l)
                    units[#units + 1] = { pid = pid, q = r(3) - 1, cls = cls,
                        pct = cls == "partial" and r(99) or nil, c = c, s = s, n = n, cat = r(11), }
                end
            end
        end
    end
    -- The game reads a category per item type: each type's is its first unit's.
    local cat_of = {}
    for _, u in ipairs(units) do
        cat_of[u.pid] = cat_of[u.pid] or u.cat
        u.cat = cat_of[u.pid]
    end
    local st = og_state(conts, units)
    local keep = r(3)
    local order = M.ORDERS[r(#M.ORDERS)]
    return st, keep, order
end

run_test("OG41 packing, 6,000 random layouts: one plan with packing against one without breaks no rule (nothing lost, "
    .. "never more slots, no new split, top quality kept up); on every third, the layout a click chooses, on and off, breaks no rule, and "
    .. "planned again chooses itself and moves nothing; off chooses from the layouts repeated off-plans reach, and a layout "
    .. "already settled is unchanged", function()
    local _, _, M = og_load()
    local swapped, problems, layouts = 0, 0, 6000
    local walked_both, on_more_slots, on_more_stacks = 0, 0, 0
    -- Per packing: how many layouts reached no repeat, and how many plans each click made.
    local walk = { [false] = { unsettled = 0, plans = {}, moved = 0, }, [true] = { unsettled = 0, plans = {}, moved = 0, }, }
    local function fail(seed, what)
        problems = problems + 1
        if problems <= 5 then check("OG41 seed " .. seed, false, what) end
    end
    local function plan_text(st, plan)
        local parts = {}
        for c = 1, #st.containers do parts[#parts + 1] = og_plan_text(st, plan, c) end
        return table.concat(parts, "|")
    end
    local function slots_used(st, plan)
        local used, inner = og_used(plan, #st.containers)
        return used[1] + inner
    end
    -- The plan's rules: a unit its own slot no longer takes (limit 0) is pinned: the plan leaves it there, which is the
    -- only stack allowed over its slot's limit; every other stack as og_plan_problem checks.
    local function rule_problem(st, plan)
        local problem = nil
        local checked = { layout = {}, }
        for c, slots in pairs(plan.layout) do
            checked.layout[c] = {}
            for s, list in pairs(slots) do
                local per = st.containers[c].limit[list[1] ~= nil and list[1].pid or ""]
                if list[1] ~= nil and (per ~= nil and per[s] or 0) <= 0 then
                    for _, u in ipairs(list) do
                        if u.c ~= c or u.s ~= s then problem = "c" .. c .. ":" .. s .. " takes " .. u.pid .. " not pinned there" end
                    end
                else
                    checked.layout[c][s] = list
                end
            end
        end
        return problem or og_plan_problem(M, { containers = st.containers, units = (function()
            local list = {}
            for _, u in ipairs(st.units) do
                local per = st.containers[u.c].limit[u.pid]
                if (per ~= nil and per[u.s] or 0) > 0 then list[#list + 1] = u end
            end
            return list
        end)(), }, checked)
    end
    for seed = 1, layouts do
        local st, keep, order = og_random_cabinet(M, seed)
        local opts = { [false] = { keep = keep, order = order, pack_small = false, },
            [true] = { keep = keep, order = order, pack_small = true, }, }
        -- One plan with packing against one without, of the same cabinet.
        local base = M.plan_once(st, opts[false])
        local on = M.plan_once(st, opts[true])
        local problem = rule_problem(st, on)
        if problem ~= nil then fail(seed, problem) end
        if on.mode ~= base.mode then fail(seed, "mode " .. on.mode .. " for " .. base.mode) end
        if slots_used(st, on) > slots_used(st, base) then fail(seed, "more slots used") end
        if (on.packed or 0) > 0 then
            swapped = swapped + 1
            if slots_used(st, on) >= slots_used(st, base) then fail(seed, "a swap freed nothing") end
            if on.mode ~= "full" then fail(seed, "packed outside the full plan") end
        elseif plan_text(st, on) ~= plan_text(st, base) then
            fail(seed, "no swap but another plan")
        end
        -- No item split further: each kind (unit_key) in no more stacks than without packing.
        local function stacks_of(plan)
            local n = {}
            for _, slots in pairs(plan.layout) do
                for _, list in pairs(slots) do
                    if #list > 0 then
                        local key = M.unit_key(list[1])
                        n[key] = (n[key] or 0) + 1
                    end
                end
            end
            return n
        end
        local n_base, n_on = stacks_of(base), stacks_of(on)
        for key, n in pairs(n_on) do
            if n > (n_base[key] or 0) then fail(seed, key .. " in " .. n .. " stacks, " .. tostring(n_base[key]) .. " before") end
        end
        -- The top-quality rule: a type in the main slots shows there the best quality it shows without packing.
        local function best_up(plan)
            local best = {}
            for _, list in pairs(plan.layout[1] or {}) do
                for _, u in ipairs(list) do
                    if best[u.pid] == nil or u.quality > best[u.pid] then best[u.pid] = u.quality end
                end
            end
            return best
        end
        local b_base, b_on = best_up(base), best_up(on)
        for pid, q in pairs(b_on) do
            if b_base[pid] ~= nil and q ~= b_base[pid] then fail(seed, pid .. " shows quality " .. q .. " up, not " .. b_base[pid]) end
        end
        -- The click's own plan, on and off, on every third layout (the walk is most of this test's time): its rules,
        -- and a second click.
        local chosen = {}
        for _, pack in ipairs(seed % 3 == 0 and { false, true, } or {}) do
            local plan = M.plan(st, opts[pack])
            chosen[pack] = plan
            local w = walk[pack]
            w.plans[plan.plans] = (w.plans[plan.plans] or 0) + 1
            problem = rule_problem(st, plan)
            if problem ~= nil then fail(seed, (pack and "on" or "off") .. ": " .. problem) end
            if plan.settled then
                local after = og_after(st, plan)
                local again = M.plan(after, opts[pack])
                local n = og_moves(M, after, again)
                if n > 0 then w.moved = w.moved + 1 end
                if n > 0 or plan_text(after, again) ~= plan_text(st, plan) then
                    fail(seed, (pack and "on" or "off") .. ": the second click moves " .. n)
                end
            else
                w.unsettled = w.unsettled + 1
            end
            if not pack then
                -- Off, by hand: plan, carry out, plan again, until a layout repeats; the click's layout is one of the
                -- cycle's, using as few slots as any; a first plan that is its own plan's result (settled) is kept.
                local seen, list, cur, p, k = {}, {}, st, base, nil
                for i = 1, 20 do
                    local t = plan_text(st, p)
                    if seen[t] ~= nil then
                        k = seen[t]
                        break
                    end
                    seen[t] = i
                    list[i] = { text = t, used = slots_used(st, p), }
                    cur = og_after(cur, p)
                    p = M.plan_once(cur, opts[false])
                end
                if k ~= nil and plan.settled then
                    local mine, fewest = plan_text(st, plan), nil
                    local member = false
                    for i = k, #list do
                        if list[i].text == mine then member = true end
                        if fewest == nil or list[i].used < fewest then fewest = list[i].used end
                    end
                    if not member then fail(seed, "off: the layout is not one the off-plans reach")
                    elseif slots_used(st, plan) ~= fewest then fail(seed, "off: not the fewest slots of the cycle") end
                    if k == 1 and #list == 1 and mine ~= list[1].text then fail(seed, "off: a settled layout changed") end
                end
            end
        end
        -- Counted, not asserted (see the docs): both settled, packing on ends on more slots, or a kind in more stacks,
        -- than off.
        if chosen[true] ~= nil and chosen[true].settled and chosen[false].settled then
            walked_both = walked_both + 1
            if slots_used(st, chosen[true]) > slots_used(st, chosen[false]) then on_more_slots = on_more_slots + 1 end
            local n_off = stacks_of(chosen[false])
            for key, n in pairs(stacks_of(chosen[true])) do
                if n > (n_off[key] or 0) then
                    on_more_stacks = on_more_stacks + 1
                    break
                end
            end
        end
    end
    eq("OG41 no layout broke a rule", problems, 0)
    check("OG41 many layouts swapped", swapped > 500, "swapped " .. swapped)
    -- Measured with a cap of 20 over all 6,000: the most plans any needed was 7 (1 layout, packing on), so none reaches
    -- M.MAX_PLANS = 8 with no repeat; allowed: 0.5%.
    local walked = math.floor(layouts / 3)
    check("OG41 off: at most 0.5% of the layouts walked reached no repeat", walk[false].unsettled <= walked * 0.005,
        walk[false].unsettled)
    check("OG41 on: at most 0.5% of the layouts walked reached no repeat", walk[true].unsettled <= walked * 0.005,
        walk[true].unsettled)
    local function spread(w)
        local parts = {}
        for n = 1, M.MAX_PLANS do parts[#parts + 1] = n .. ":" .. (w.plans[n] or 0) end
        return table.concat(parts, " ")
    end
    real_print("OG41: " .. swapped .. " of " .. layouts .. " random layouts packed small stacks; plans a click made (plans:"
        .. "layouts), off " .. spread(walk[false]) .. "; on " .. spread(walk[true]) .. "; no repeat within "
        .. M.MAX_PLANS .. ": " .. walk[false].unsettled .. " off, " .. walk[true].unsettled .. " on, of " .. walked
        .. " walked; settled both ways: " .. walked_both .. ", packing on with more slots than off " .. on_more_slots
        .. ", with a kind in more stacks " .. on_more_stacks)
end)

run_test("OG50 a cycle of two layouts (OG41's seed 2996, packing on): started from either, a click chooses the same "
    .. "one, the one with fewer slots used (else the smaller signature), and planned again it moves nothing", function()
    local _, _, M = og_load()
    local st, keep, order = og_random_cabinet(M, 2996)
    local opts = { keep = keep, order = order, pack_small = true, }
    local function text(s, plan)
        local parts = {}
        for c = 1, #s.containers do parts[#parts + 1] = og_plan_text(s, plan, c) end
        return table.concat(parts, "|")
    end
    local function used(s, plan)
        local u, inner = og_used(plan, #s.containers)
        return u[1] + inner
    end
    -- By hand: the planner's plan of the cabinet, of that plan's result, and of that one's: back to the first.
    local p1 = M.plan_once(st, opts)
    local a = og_after(st, p1)
    local p2 = M.plan_once(a, opts)
    local b = og_after(a, p2)
    local p3 = M.plan_once(b, opts)
    check("OG50 two different layouts", text(st, p1) ~= text(st, p2), text(st, p1))
    eq("OG50 the third plan is the first again", text(st, p3), text(st, p1))
    local from_a, from_b, from_st = M.plan(a, opts), M.plan(b, opts), M.plan(st, opts)
    eq("OG50 from either: a cycle of two", from_a.cycle .. "/" .. from_b.cycle .. "/" .. from_st.cycle, "2/2/2")
    eq("OG50 from either: the same layout", text(st, from_a), text(st, from_b))
    eq("OG50 from the cabinet: the same layout", text(st, from_st), text(st, from_a))
    local u1, u2 = used(st, p1), used(st, p2)
    if u1 ~= u2 then
        eq("OG50 the fewer slots", text(st, from_st), u1 < u2 and text(st, p1) or text(st, p2))
    end
    local after = og_after(st, from_st)
    local again = M.plan(after, opts)
    eq("OG50 planned again: nothing moves", (og_moves(M, after, again)), 0)
    eq("OG50 planned again: the same layout", text(after, again), text(st, from_st))
    real_print("OG50: seed 2996's cycle uses " .. u1 .. " and " .. u2 .. " slots; chosen: " .. used(st, from_st))
end)

run_test("OG51 no repeat within M.MAX_PLANS (forced: 1): the click carries out its plan and the console line says not "
    .. "settled", function()
    local env, W, M = og_load()
    env.settings.OrganizePackSmall.Value = false
    local max_plans = M.MAX_PLANS
    M.MAX_PLANS = 1
    local cab = og_cabinet_world(W)
    W.create_gui(cab)
    W.mine(cab).organize.OnClicked()
    eq("OG51 the plan carried out", W.layout_text(cab, 1, 8),
        "bandagex16,fpgax5,harpoongunq2x1,oxygentankx2,revolverq3x1,wirex32,harpoongunx1,")
    eq("OG51 said not settled", og_logs(env, "not settled (a later click may move more)"), 1)
    check("OG51 at the line's end", env.logs[#env.logs]:find(" ms, not settled %(a later click may move more%)$") ~= nil,
        env.logs[#env.logs])
    M.MAX_PLANS = max_plans
    W.mine(cab).organize.OnClicked()
    eq("OG51 with a repeat found: not said again", og_logs(env, "not settled"), 1)
end)

run_test("OG52 OG41's seeds 1872 and 20 (the second review's: they need more than 5 plans to repeat): settled, and a "
    .. "second click moves nothing, packing on and off", function()
    local _, _, M = og_load()
    local plans = {}
    for _, seed in ipairs({ 1872, 20, }) do
        local st, keep, order = og_random_cabinet(M, seed)
        for _, pack in ipairs({ false, true, }) do
            local opts = { keep = keep, order = order, pack_small = pack, }
            local plan = M.plan(st, opts)
            local label = "OG52 seed " .. seed .. (pack and " on" or " off")
            eq(label .. ": settled", plan.settled, true)
            local after = og_after(st, plan)
            eq(label .. ": a second click moves nothing", (og_moves(M, after, M.plan(after, opts))), 0)
            plans[#plans + 1] = seed .. (pack and " on " or " off ") .. plan.plans
        end
    end
    real_print("OG52 plans: " .. table.concat(plans, ", "))
end)

run_test("OG42 packing in the game: the switch on sends the small stack down and brings an extra up; off: today's "
    .. "plan; never in the safe plan, never a full stack, never the type's best below with a lower one up", function()
    local function world(pack)
        local env, W, M = og_load()
        env.settings.OrganizePackSmall.Value = pack
        local cab = W.cabinet(4, 1)
        local box = W.with_boxes(cab, 1)[1]
        local P = {
            fulgurium = W.prefab("fulgurium", { max = 32, char = 8, }),
            steel = W.prefab("steel", { max = 32, char = 8, }),
            plastic = W.prefab("plastic", { max = 32, char = 8, }),
            copper = W.prefab("copper", { max = 32, char = 8, }),
        }
        W.fill(cab, 1, P.fulgurium, 3)
        W.fill(cab, 2, P.steel, 32)
        W.fill(cab, 3, P.plastic, 32)
        W.fill(cab, 4, P.copper, 32)
        for s = 1, 6 do W.fill(box, s, P.steel, 8) end
        for s = 7, 12 do W.fill(box, s, P.plastic, 8) end
        W.create_gui(cab)
        return env, W, M, cab, box, P
    end
    local env, W, _, cab, box = world(true)
    W.mine(cab).organize.OnClicked()
    -- The extra that came up sorts after the kept stacks, as an overflow does.
    eq("OG42 on: main", W.layout_text(cab, 1, 4), "copperx32,plasticx32,steelx32,plasticx32")
    eq("OG42 on: below", W.layout_text(box), "fulguriumx3,plasticx8,plasticx8,steelx8,steelx8,steelx8,steelx8,steelx8,"
        .. "steelx8,,,")
    eq("OG42 on: said", og_logs(env, "1 small stacks into the containers"), 1)
    env, W, _, cab, box = world(false)
    W.mine(cab).organize.OnClicked()
    eq("OG42 off: today's plan, the main slots by name", W.layout_text(cab, 1, 4),
        "copperx32,fulguriumx3,plasticx32,steelx32")
    eq("OG42 off: today's plan, the box by name", W.layout_text(box),
        "plasticx8,plasticx8,plasticx8,plasticx8,plasticx8,plasticx8,steelx8,steelx8,steelx8,steelx8,steelx8,steelx8")
    eq("OG42 off: not said", og_logs(env, "small stacks into the containers"), 0)
    -- A stack at its main slot's limit (a revolver: 1 a slot) is a full stack, never sent down; the small one is.
    local _, _, M = og_load()
    local st = og_state({ { slots = 3, lim = { revolver = 1, gem = 32, wire = 32, }, },
        { slots = 4, lim = { revolver = 1, gem = 8, wire = 8, }, }, }, {
        { pid = "revolver", q = 3, c = 1, s = 1, },
        { pid = "gem", c = 1, s = 2, n = 5, },
        { pid = "wire", c = 1, s = 3, n = 32, },
        { pid = "wire", c = 2, s = 1, n = 8, },
        { pid = "wire", c = 2, s = 2, n = 8, },
        { pid = "wire", c = 2, s = 3, n = 8, },
        { pid = "wire", c = 2, s = 4, n = 8, },
    })
    local p = M.plan(st, { keep = 1, order = "Name", pack_small = true, })
    eq("OG42 full stack stays: main", og_plan_text(st, p, 1), "revolverq3x1,wirex32,wirex32")
    eq("OG42 full stack stays: below", og_plan_text(st, p, 2), "gemx5,,,")
    -- The type's best below and a lower one up: never. The q3 gem's only kept stack is small, and the q0 gems below
    -- would be the only extra to come up: no swap.
    st = og_state({ { slots = 2, lim = { gem = 32, wire = 32, }, }, { slots = 3, lim = { gem = 8, wire = 8, }, }, }, {
        { pid = "gem", q = 3, c = 1, s = 1, n = 2, },
        { pid = "wire", c = 1, s = 2, n = 32, },
        { pid = "gem", q = 0, c = 2, s = 1, n = 8, },
        { pid = "gem", q = 0, c = 2, s = 2, n = 8, },
        { pid = "gem", q = 0, c = 2, s = 3, n = 8, },
    })
    p = M.plan(st, { keep = 1, order = "Name", pack_small = true, })
    eq("OG42 the best stays up", og_plan_text(st, p, 1), "gemq3x2,wirex32")
    eq("OG42 no swap", p.packed or 0, 0)
    -- The safe plan (the full one has no room) never packs: the inner containers keep what they hold.
    -- Here the safe plan puts 16 of a below in two slots and the small c could go down for them.
    st = og_state({ { slots = 3, lim = { a = 32, b = 32, c = 32, }, }, { slots = 3, lim = { a = 8, b = 8, c = 8, }, }, }, {
        { pid = "a", c = 1, s = 1, n = 32, },
        { pid = "a", c = 1, s = 2, n = 32, },
        { pid = "c", c = 1, s = 3, n = 2, },
        { pid = "b", c = 2, s = 1, n = 8, },
    })
    p = M.plan(st, { keep = 1, order = "Name", pack_small = true, })
    eq("OG42 safe plan", p.mode, "safe")
    eq("OG42 safe plan: no swap", p.packed or 0, 0)
    eq("OG42 safe plan: main as without packing", og_plan_text(st, p, 1),
        og_plan_text(st, M.plan(st, { keep = 1, order = "Name", }), 1))
    eq("OG42 safe plan: main", og_plan_text(st, p, 1), "ax32,cx2,ax16")
end)

-- Sort order per cabinet (OrganizeSortByCabinet) -------------------------------------------------------------------

run_test("OG46 packing takes the smallest small stack first: of two small stacks and one extra, the smaller goes down",
    function()
    local _, _, M = og_load()
    -- Main: a x3, b x6, c x32; one container, 8 a slot, holding c x24 in three slots. One slot below frees three:
    -- room for one swap, and it is a's (3 before 6).
    local st = og_state({ { slots = 3, lim = { a = 32, b = 32, c = 32, }, },
        { slots = 4, lim = { a = 8, b = 8, c = 8, }, }, }, {
        { pid = "a", c = 1, s = 1, n = 3, },
        { pid = "b", c = 1, s = 2, n = 6, },
        { pid = "c", c = 1, s = 3, n = 32, },
        { pid = "c", c = 2, s = 1, n = 8, },
        { pid = "c", c = 2, s = 2, n = 8, },
        { pid = "c", c = 2, s = 3, n = 8, },
    })
    local p = M.plan(st, { keep = 1, order = "Name", pack_small = true, })
    eq("OG46 one swap", p.packed, 1)
    eq("OG46 main: b stays, the extras of c up", og_plan_text(st, p, 1), "bx6,cx32,cx24")
    eq("OG46 below: a, the smaller", og_plan_text(st, p, 2), "ax3,,,")
end)

run_test("OG47 multiplayer check: an event send that throws is logged once, and what is on the floor is still said on "
    .. "screen, once", function()
    local env, W = og_load({ multiplayer = true, })
    local cab = W.cabinet(6, 1)
    W.with_boxes(cab, 1)
    local a = W.fill(cab, 3, W.P.revolver, 1, { quality = 3, })[1]
    local b = W.fill(cab, 4, W.P.wire, 8)[1]
    W.create_gui(cab)
    local start = env.now
    W.mine(cab).organize.OnClicked()
    a.Drop(nil, false, false, false)
    b.Drop(nil, false, false, false)
    -- a cannot be put back anywhere; b can, and its event's send throws.
    W.refuse = function(it) return it == a end
    cab.Inventory.CreateNetworkEvent = function() error("simulated event failure", 0) end
    env.now = start + 1.5
    W.tick()
    env.now = start + 4
    W.tick()
    eq("OG47 the other put back", W.where(b, { cab, }), "c1:2")
    eq("OG47 the send's failure logged once", og_logs(env, "simulated event failure"), 1)
    eq("OG47 the check's line logged", og_logs(env, "1 items the server left on the floor were put back; 1 could not be "
        .. "and are on the floor"), 1)
    eq("OG47 said on screen once", og_floor_said(env), 1)
end)

run_test("OG48 multiplayer: checks the Lua stopping runs before their time are counted in one console line; none when "
    .. "they were due", function()
    local env, W = og_load({ multiplayer = true, })
    local cab = W.cabinet(4, 1)
    W.with_boxes(cab, 1)
    W.fill(cab, 1, W.P.revolver, 1, { quality = 3, })
    W.fill(cab, 3, W.P.wire, 32)
    W.create_gui(cab)
    local start = env.now
    W.mine(cab).organize.OnClicked()
    env.now = start + 0.5
    env.hooks.stop["Quartermaster.organize.stop"]()
    eq("OG48 both ran early: said", og_logs(env, "organize: the Lua stopped, so 2 floor checks ran before their time; an "
        .. "item the server drops after this is not put back."), 1)
    -- The first check run when due, then the stop: only the late one ran early.
    env, W = og_load({ multiplayer = true, })
    cab = W.cabinet(4, 1)
    W.with_boxes(cab, 1)
    W.fill(cab, 1, W.P.revolver, 1, { quality = 3, })
    W.fill(cab, 3, W.P.wire, 32)
    W.create_gui(cab)
    start = env.now
    W.mine(cab).organize.OnClicked()
    env.now = start + 1.5
    W.tick()
    env.hooks.stop["Quartermaster.organize.stop"]()
    eq("OG48 one ran early", og_logs(env, "so 1 floor checks ran before their time"), 1)
    -- Both run when due: nothing to say at stop.
    env, W = og_load({ multiplayer = true, })
    cab = W.cabinet(4, 1)
    W.with_boxes(cab, 1)
    W.fill(cab, 1, W.P.revolver, 1, { quality = 3, })
    W.fill(cab, 3, W.P.wire, 32)
    W.create_gui(cab)
    start = env.now
    W.mine(cab).organize.OnClicked()
    env.now = start + 4
    W.tick()
    env.hooks.stop["Quartermaster.organize.stop"]()
    eq("OG48 none early: nothing said", og_logs(env, "ran before their time"), 0)
end)

run_test("OG49 a cabinet whose key cannot be read keeps a session-only order: the button still moves it on, nothing is "
    .. "stored, the failure logged once", function()
    local env, W = og_load()
    local cab = W.cabinet()
    cab.Item.Submarine = setmetatable({}, { __index = function() error("simulated sub failure", 0) end, })
    W.create_gui(cab)
    W.mine(cab).sort.OnClicked()
    W.mine(cab).sort.OnClicked()
    check("OG49 the order moved on", og_sort_tip(W, cab):find("sort order: quantity", 1, true) ~= nil, og_sort_tip(W, cab))
    eq("OG49 nothing stored", env.settings.OrganizeSortByCabinet.Value .. "/" .. #env.saved_settings, "/0")
    eq("OG49 logged once", og_logs(env, "simulated sub failure"), 1)
    check("OG49 public read: the session's order", Quartermaster.organize.order_of(cab) == "Quantity")
    -- The round over: back to the default.
    env.hooks.roundEnd["Quartermaster.organize.roundEnd"]()
    check("OG49 after the round: the default", Quartermaster.organize.order_of(cab) == "Name")
end)

run_test("OG43 sort order per cabinet: the button changes its own cabinet only, kept across closing, the round and a "
    .. "restart; the settings' order rewritten never, followed by cabinets never touched", function()
    local env, W = og_load()
    local cab, other = W.cabinet(), W.cabinet()
    W.create_gui(cab)
    W.create_gui(other)
    W.mine(cab).sort.OnClicked()
    W.mine(cab).sort.OnClicked()
    check("OG43 this cabinet: quantity", og_sort_tip(W, cab):find("sort order: quantity", 1, true) ~= nil,
        og_sort_tip(W, cab))
    check("OG43 Organize names it", string.lower(W.mine(cab).organize.ToolTip.SanitizedValue):find("sort by quantity", 1,
        true) ~= nil)
    check("OG43 the other cabinet: still the default", og_sort_tip(W, other):find("sort order: name", 1, true) ~= nil)
    eq("OG43 the settings' order not rewritten", env.settings.OrganizeSort.Value, "Name")
    eq("OG43 written twice (each change)", #env.saved_settings, 2)
    eq("OG43 the store saved", env.saved_settings[2], env.settings.OrganizeSortByCabinet)
    -- The store: a version, then one entry, the sub's name, the cabinet's prefab and its rounded position.
    eq("OG43 the store's text", env.settings.OrganizeSortByCabinet.Value, "1;2,Quantity,Test Sub/steelcabinet/100,-251")
    -- Organize sorts this cabinet by its own order (Quantity: most copies first).
    local aaa, bbb = W.prefab("aaa", { max = 1, }), W.prefab("bbb", { max = 1, })
    W.fill(cab, 1, aaa, 1)
    W.fill(cab, 2, bbb, 1)
    W.fill(cab, 3, bbb, 1)
    W.mine(cab).organize.OnClicked()
    -- (By name it would be aaa, bbb; the second bbb, an extra with no container below, after the kept stacks.)
    eq("OG43 Organize by the cabinet's order", W.layout_text(cab, 1, 3), "bbbx1,aaax1,bbbx1")
    -- The window closed and built again, the round over: the same.
    W.create_gui(cab)
    env.hooks.roundEnd["Quartermaster.organize.roundEnd"]()
    check("OG43 window rebuilt, round end: kept", og_sort_tip(W, cab):find("sort order: quantity", 1, true) ~= nil)
    -- A restart: the Lua loads again (the store read once, from the saved setting); the cabinets' items are new
    -- objects with new IDs, at the same place in the same sub.
    local saved = env.settings.OrganizeSortByCabinet.Value
    env, W = og_load()
    env.settings.OrganizeSortByCabinet.Value = saved
    env.load_mod()
    cab, other = W.cabinet(), W.cabinet()
    W.create_gui(cab)
    W.create_gui(other)
    check("OG43 after a restart: kept", og_sort_tip(W, cab):find("sort order: quantity", 1, true) ~= nil,
        og_sort_tip(W, cab))
    check("OG43 after a restart: the other the default", og_sort_tip(W, other):find("sort order: name", 1, true) ~= nil)
    -- The settings' order changed: cabinets never touched follow it; the chosen one keeps its own.
    env.settings.OrganizeSort.Value = "Quality"
    W.tick()
    check("OG43 untouched cabinet follows the setting", og_sort_tip(W, other):find("sort order: quality", 1, true) ~= nil)
    check("OG43 chosen cabinet keeps its own", og_sort_tip(W, cab):find("sort order: quantity", 1, true) ~= nil)
    -- From the default, the button goes to the next after the default.
    W.mine(other).sort.OnClicked()
    check("OG43 next after the default", og_sort_tip(W, other):find("sort order: condition", 1, true) ~= nil)
    eq("OG43 the settings' order still not rewritten", env.settings.OrganizeSort.Value, "Quality")
    eq("OG43 the store read once per load, nothing said", og_logs(env, "sort orders"), 0)
    check("OG43 public read of a cabinet's order", Quartermaster.organize.order_of(cab) == "Quantity")
end)

run_test("OG45 a cabinet's choice is kept by its place in the sub, not by Item.Position, which moves with the level's "
    .. "hidden-sub offset from round to round", function()
    local env, W = og_load()
    W.place = { X = 100.4, Y = -250.6, }
    local cab = W.cabinet()
    W.create_gui(cab)
    W.mine(cab).sort.OnClicked()
    eq("OG45 the key: the place in the sub", env.settings.OrganizeSortByCabinet.Value,
        "1;1,Category,Test Sub/steelcabinet/100,-251")
    -- The next round, on a level of another height (and the sub loaded second: X mirrored): every entity's Position
    -- moves by the new offset; the cabinet is a new item object at the same place in the sub.
    env.hooks.roundEnd["Quartermaster.organize.roundEnd"]()
    W.sub.HiddenSubPosition = { X = 50000, Y = 125000, }
    local again = W.cabinet()
    W.create_gui(again)
    check("OG45 the next round: kept", og_sort_tip(W, again):find("sort order: category", 1, true) ~= nil,
        og_sort_tip(W, again))
    W.place = { X = 300.4, Y = -250.6, }
    local elsewhere = W.cabinet()
    W.create_gui(elsewhere)
    check("OG45 another place in the sub: the default", og_sort_tip(W, elsewhere):find("sort order: name", 1, true) ~= nil,
        og_sort_tip(W, elsewhere))
    -- A restart onto yet another level: the same.
    local saved = env.settings.OrganizeSortByCabinet.Value
    env, W = og_load()
    env.settings.OrganizeSortByCabinet.Value = saved
    env.load_mod()
    W.sub.HiddenSubPosition = { X = -50000, Y = 70000, }
    W.place = { X = 100.4, Y = -250.6, }
    local restarted = W.cabinet()
    W.create_gui(restarted)
    check("OG45 after a restart on another level: kept", og_sort_tip(W, restarted):find("sort order: category", 1, true)
        ~= nil, og_sort_tip(W, restarted))
end)

run_test("OG44 the cabinets' store: unreadable entries dropped, or a text of another format left as it is, falling back "
    .. "to the default, said once; capped, the least recently changed dropped; a cabinet in no sub keeps its order until "
    .. "the round ends", function()
    -- case: the saved text, the console line's words, the text after a sort-order click (nil: left as it was).
    local fresh = "1;1,Category,Test Sub/steelcabinet/100,-251"
    for _, case in ipairs({ { "garbage", "could not be read", nil, }, { "1;x,Name,a/b/1,2", "could not be read", fresh, },
        { "1;3,Sideways,Test Sub/steelcabinet/100,-251", "could not be read", fresh, },
        { "7;1,Quantity,Test Sub/steelcabinet/100,-251", "another version", nil, }, }) do
        local env, W = og_load()
        env.settings.OrganizeSortByCabinet.Value = case[1]
        env.load_mod()
        local cab = W.cabinet()
        W.create_gui(cab)
        eq("OG44 " .. case[1] .. ": said once", og_logs(env, case[2]), 1)
        check("OG44 " .. case[1] .. ": the default", og_sort_tip(W, cab):find("sort order: name", 1, true) ~= nil)
        W.mine(cab).sort.OnClicked()
        check("OG44 " .. case[1] .. ": the order still moves on", og_sort_tip(W, cab):find("sort order: category", 1,
            true) ~= nil)
        if case[3] ~= nil then
            eq("OG44 " .. case[1] .. ": a change writes the store with the bad entry dropped",
                env.settings.OrganizeSortByCabinet.Value, case[3])
        else
            eq("OG44 " .. case[1] .. ": the text of another format left as it is", env.settings.OrganizeSortByCabinet.Value,
                case[1])
            eq("OG44 " .. case[1] .. ": nothing saved", #env.saved_settings, 0)
            eq("OG44 " .. case[1] .. ": the console says the choices last until the Lua reloads",
                og_logs(env, "last until the Lua reloads"), 1)
        end
        eq("OG44 " .. case[1] .. ": said once only", og_logs(env, case[2]), 1)
    end
    -- One bad entry among good ones: only it is dropped (said once: how many); the others keep their cabinets' orders.
    do
        local env, W = og_load()
        env.settings.OrganizeSortByCabinet.Value = "1;4,Quantity,Test Sub/steelcabinet/100,-251;junk;5,Sideways,a/b/1,2;"
            .. "6,Quality,Test Sub/steelcabinet/200,-251"
        env.load_mod()
        local cab, other = W.cabinet(), W.cabinet()
        W.create_gui(cab)
        W.create_gui(other)
        eq("OG44 good and bad: the bad ones said once, counted", og_logs(env, "organize: 2 saved sort orders could not be "
            .. "read and were dropped; the others are kept."), 1)
        check("OG44 good and bad: the first cabinet keeps its order", og_sort_tip(W, cab):find("sort order: quantity", 1,
            true) ~= nil, og_sort_tip(W, cab))
        check("OG44 good and bad: the second too", og_sort_tip(W, other):find("sort order: quality", 1, true) ~= nil,
            og_sort_tip(W, other))
        W.mine(cab).sort.OnClicked()
        eq("OG44 good and bad: a change writes the good ones and the change", env.settings.OrganizeSortByCabinet.Value,
            "1;6,Quality,Test Sub/steelcabinet/200,-251;7,Quality,Test Sub/steelcabinet/100,-251")
    end
    -- An empty store (a fresh install): nothing said.
    local env = og_load()
    eq("OG44 empty: nothing said", og_logs(env, "sort orders"), 0)
    -- The store setting missing: said once (as any setting), the choices last for the load.
    local W, M
    env, W = og_load()
    env.settings.OrganizeSortByCabinet = nil
    env.load_mod()
    eq("OG44 missing: said", og_logs(env, "organize setting not found: OrganizeSortByCabinet"), 1)
    local cab = W.cabinet()
    W.create_gui(cab)
    W.mine(cab).sort.OnClicked()
    check("OG44 missing: the order still moves on", og_sort_tip(W, cab):find("sort order: category", 1, true) ~= nil)
    -- The cap: the least recently changed cabinet is dropped first.
    env, W, M = og_load()
    eq("OG44 the cap", M.MAX_CABINET_ORDERS, 100)
    M.MAX_CABINET_ORDERS = 3
    local cabs = {}
    for k = 1, 4 do
        cabs[k] = W.cabinet()
        W.create_gui(cabs[k])
    end
    W.mine(cabs[1]).sort.OnClicked()
    W.mine(cabs[2]).sort.OnClicked()
    W.mine(cabs[3]).sort.OnClicked()
    W.mine(cabs[1]).sort.OnClicked()
    W.mine(cabs[4]).sort.OnClicked()
    local store = env.settings.OrganizeSortByCabinet.Value
    eq("OG44 three entries kept", select(2, store:gsub(";", "")), 3)
    eq("OG44 the least recently changed (the second) dropped", store:find("/200,", 1, true), nil)
    check("OG44 the first, changed again, kept", store:find("4,Quantity,Test Sub/steelcabinet/100,-251", 1, true) ~= nil,
        store)
    check("OG44 the dropped cabinet back to the default", og_sort_tip(W, cabs[2]):find("sort order: name", 1, true) ~= nil)
    -- A sub's name with the store's separators is written escaped, and read back.
    W.sub.Info.Name = "My;Sub,1/2 %"
    local odd = W.cabinet()
    W.create_gui(odd)
    W.mine(odd).sort.OnClicked()
    check("OG44 escaped", env.settings.OrganizeSortByCabinet.Value:find("My%3BSub%2C1%2F2 %25/steelcabinet", 1, true)
        ~= nil, env.settings.OrganizeSortByCabinet.Value)
    local saved = env.settings.OrganizeSortByCabinet.Value
    env, W = og_load()
    env.settings.OrganizeSortByCabinet.Value = saved
    env.load_mod()
    W.sub.Info.Name = "My;Sub,1/2 %"
    W.cabinets = 4
    odd = W.cabinet()
    W.create_gui(odd)
    check("OG44 read back", og_sort_tip(W, odd):find("sort order: category", 1, true) ~= nil, og_sort_tip(W, odd))
    eq("OG44 nothing unreadable", og_logs(env, "could not be read"), 0)
    -- A cabinet in no sub: its order lasts until the round ends, and nothing is stored.
    env, W = og_load()
    local loose = W.cabinet()
    loose.Item.Submarine = nil
    W.create_gui(loose)
    W.mine(loose).sort.OnClicked()
    check("OG44 no sub: this load", og_sort_tip(W, loose):find("sort order: category", 1, true) ~= nil)
    eq("OG44 no sub: nothing stored", env.settings.OrganizeSortByCabinet.Value, "")
    -- Item IDs are used again from round to round: a cabinet in no sub forgets its order at round end.
    env.hooks.roundEnd["Quartermaster.organize.roundEnd"]()
    W.create_gui(loose)
    check("OG44 no sub: forgotten at round end", og_sort_tip(W, loose):find("sort order: name", 1, true) ~= nil,
        og_sort_tip(W, loose))
end)

-- The sort-order button in the game's Sort place, Organize on close, free slots ----------------------------------

-- A bar's buttons in the row's order: the game's by style name, the mod's as Order[style] and Organize[style];
-- "(hidden,ignored)" after one not shown and left out of the row's layout.
local function og_row(W, comp)
    local parts = {}
    for _, b in ipairs(W.buttons(comp)) do
        local style = b.Style ~= nil and b.Style.Name or "nostyle"
        local t = style
        if b.UserData == "qm_organize" then t = "Organize[" .. style .. "]" end
        if b.UserData == "qm_organize_sort" then t = "Order[" .. style .. "]" end
        if b.Visible == false then t = t .. "(hidden" .. (b.IgnoreLayoutGroups == true and ",ignored" or "") .. ")" end
        parts[#parts + 1] = t
    end
    return table.concat(parts, ",")
end

local OG_SWAPPED = "Order[SortItemsButton],SortItemsButton(hidden,ignored),MergeStacksButton,Organize[GUIButtonRefresh]"
local OG_GAME_ROW = "SortItemsButton,MergeStacksButton"

run_test("OG53 the sort-order button takes the game's Sort place and style, Sort hidden, on every bar CreateGUI builds; "
    .. "Merge and the tags button untouched; nothing hidden on a bar the mod cannot be sure of", function()
    local _, W, M = og_load()
    local function bar(spec)
        local comp = W.container(W.P.steelcabinet, { main = 35, sub = 5, show_sort = spec.sort, show_merge = spec.merge,
            tags_button = spec.tags, })
        if spec.type_shown then comp.ShowContainerType = true end
        W.create_gui(comp, "Steel Cabinet")
        return comp
    end
    local function label_w(comp) return W.bars[comp].label.RectTransform.MaxSize.X end
    local both = bar({})
    eq("OG53 Sort and Merge: the order in Sort's place", og_row(W, both), OG_SWAPPED)
    eq("OG53 Sort and Merge: the label sized for the three that show", label_w(both), 560 - 3 * 40)
    eq("OG53 the swap writes no flag: ShowSortButton and ShowMergeButton still on",
        tostring(both.ShowSortButton) .. "/" .. tostring(both.ShowMergeButton), "true/true")
    local sort_only = bar({ merge = false, })
    eq("OG53 Sort only", og_row(W, sort_only), "Order[SortItemsButton],SortItemsButton(hidden,ignored),"
        .. "Organize[GUIButtonRefresh]")
    eq("OG53 Sort only: label for two", label_w(sort_only), 560 - 2 * 40)
    local merge_only = bar({ sort = false, })
    eq("OG53 Merge only: nothing hidden, the mod's two as before", og_row(W, merge_only),
        "MergeStacksButton,Organize[GUIButtonRefresh],Order[" .. M.SORT_STYLE .. "]")
    eq("OG53 Merge only: label for three", label_w(merge_only), 560 - 3 * 40)
    local tags = bar({ tags = true, })
    eq("OG53 with the container-tags button", og_row(W, tags), "Order[SortItemsButton],SortItemsButton(hidden,ignored),"
        .. "MergeStacksButton,EditContainerTagsButton,Organize[GUIButtonRefresh]")
    eq("OG53 with the tags button: label for four", label_w(tags), 560 - 4 * 40)
    local type_shown = bar({ type_shown = true, })
    eq("OG53 the container type shown, its tags not changeable here (no tags button)", og_row(W, type_shown), OG_SWAPPED)
    local neither = bar({ sort = false, merge = false, })
    eq("OG53 neither", og_row(W, neither), "Organize[GUIButtonRefresh],Order[" .. M.SORT_STYLE .. "]")
    eq("OG53 neither: label for two", label_w(neither), 560 - 2 * 40)
    -- The order's click and tooltip stay the mod's.
    check("OG53 the order's tooltip", og_sort_tip(W, both):find("sort order: name", 1, true) ~= nil, og_sort_tip(W, both))
    W.fill(both, 3, W.P.wire, 8)
    W.fill(both, 1, W.P.revolver, 1)
    W.mine(both).sort.OnClicked()
    check("OG53 its click: the next order", og_sort_tip(W, both):find("sort order: category", 1, true) ~= nil)
    eq("OG53 its click: sorted at once", W.layout_text(both, 1, 3), "revolverx1,wirex8,")
    -- Bars another mod changed (built before the load, then changed): nothing hidden, the two buttons added as today.
    local env = new_env()
    W = og_world(env)
    local function made(f)
        local comp = W.cabinet()
        W.create_gui(comp, "Steel Cabinet")
        f(W.bars[comp].layout)
        return comp
    end
    local function other_button(layout, style)
        return GUI.Button(GUI.RectTransform(Vector2(1, 1), layout.RectTransform), nil, nil, style)
    end
    local extra = made(function(layout) other_button(layout, "OtherModButton") end)
    local replaced = made(function(layout)
        layout.RemoveChild(layout._children[1])
        other_button(layout, "OtherModButton").RectTransform.RepositionChildInHierarchy(0)
    end)
    local tagged = made(function(layout) layout._children[1].UserData = "othermod" end)
    local unreadable = made(function(layout) layout._children[1].Style = nil end)
    Item = { ItemList = { extra.Item, replaced.Item, tagged.Item, unreadable.Item, }, }
    env.load_mod()
    Item = nil
    eq("OG53 a button another mod added: nothing hidden", og_row(W, extra),
        "SortItemsButton,MergeStacksButton,OtherModButton,Organize[GUIButtonRefresh],Order[GUIButtonVerticalArrow]")
    eq("OG53 Sort replaced by another mod's button: nothing hidden", og_row(W, replaced),
        "OtherModButton,MergeStacksButton,Organize[GUIButtonRefresh],Order[GUIButtonVerticalArrow]")
    eq("OG53 the first button carries another mod's UserData: nothing hidden", og_row(W, tagged),
        "SortItemsButton,MergeStacksButton,Organize[GUIButtonRefresh],Order[GUIButtonVerticalArrow]")
    -- The game's Sort always has its style, so one that cannot be read is not for certain Sort: nothing hidden, said
    -- once.
    eq("OG53 a style it cannot read: nothing hidden, the mod's two as before", og_row(W, unreadable),
        "nostyle,MergeStacksButton,Organize[GUIButtonRefresh],Order[GUIButtonVerticalArrow]")
    eq("OG53 the unreadable style said once", og_logs(env, "Sort button's style could not be read"), 1)
    eq("OG53 nothing else logged but the load line", #env.logs, 2)
end)

run_test("OG54 the swap undone whenever the buttons go (Organize off, the stop hook, a reload), done again on a rebuilt "
    .. "window; a container the mod leaves alone keeps Sort", function()
    local env, W = og_load()
    local cab = W.cabinet()
    W.create_gui(cab, "Steel Cabinet")
    W.open(cab)
    W.tick()
    local function label_w() return W.bars[cab].label.RectTransform.MaxSize.X end
    -- The flags are only read: ShowSortButton and ShowMergeButton stay on through every step.
    local function flags() return tostring(cab.ShowSortButton) .. "/" .. tostring(cab.ShowMergeButton) end
    local game_sort = W.buttons(cab)[2]
    eq("OG54 swapped", og_row(W, cab), OG_SWAPPED)
    eq("OG54 swapped: the flags still on", flags(), "true/true")
    env.settings.OrganizeEnabled.Value = false
    W.tick()
    eq("OG54 Organize off: Sort back in its place", og_row(W, cab), OG_GAME_ROW)
    eq("OG54 Organize off: the flags still on", flags(), "true/true")
    eq("OG54 Organize off: Sort in the row's layout again", game_sort.IgnoreLayoutGroups, false)
    eq("OG54 Organize off: the label as the game left it", label_w(), 560 - 2 * 40)
    env.settings.OrganizeEnabled.Value = true
    W.tick()
    eq("OG54 on again: swapped again", og_row(W, cab), OG_SWAPPED)
    eq("OG54 on again: the same Sort hidden", W.buttons(cab)[2], game_sort)
    eq("OG54 on again: label for three", label_w(), 560 - 3 * 40)
    env.hooks.stop["Quartermaster.organize.stop"]()
    eq("OG54 stop: Sort back", og_row(W, cab), OG_GAME_ROW)
    eq("OG54 stop: the label as the game left it", label_w(), 560 - 2 * 40)
    eq("OG54 stop: the flags still on", flags(), "true/true")
    -- A reload without the stop hook: the new load finds the Sort the old one hid; one swap, the label sized once.
    env.load_mod()
    W.tick()
    eq("OG54 a load", og_row(W, cab), OG_SWAPPED)
    env.load_mod()
    W.tick()
    eq("OG54 reloaded without stop: one swap", og_row(W, cab), OG_SWAPPED)
    eq("OG54 reloaded without stop: label still for three", label_w(), 560 - 3 * 40)
    eq("OG54 reloaded: the flags still on", flags(), "true/true")
    env.hooks.stop["Quartermaster.organize.stop"]()
    eq("OG54 then stop: Sort back", og_row(W, cab), OG_GAME_ROW)
    eq("OG54 then stop: label as the game left it", label_w(), 560 - 2 * 40)
    -- A rebuilt window (CreateGUI again) is swapped again; with Organize off it keeps its Sort.
    env.load_mod()
    W.create_gui(cab, "Steel Cabinet")
    eq("OG54 rebuilt: swapped", og_row(W, cab), OG_SWAPPED)
    eq("OG54 rebuilt: label for three", label_w(), 560 - 3 * 40)
    env.settings.OrganizeEnabled.Value = false
    W.tick()
    W.create_gui(cab, "Steel Cabinet")
    eq("OG54 rebuilt while off: the game's row", og_row(W, cab), OG_GAME_ROW)
    -- Containers that get no buttons keep the game's Sort.
    env.settings.OrganizeEnabled.Value = true
    W.tick()
    local shelf = W.container(W.prefab("suppliescabinet", { tags = {}, }), { main = 6, })
    W.create_gui(shelf)
    W.open(shelf)
    W.tick()
    eq("OG54 no sub slots: the game's row", og_row(W, shelf), OG_GAME_ROW)
    local suit = W.container(W.prefab("clownexosuit", { tags = {}, }), { main = 4, sub = 1, sub_tags = { "clownmask", }, })
    W.create_gui(suit)
    eq("OG54 sub slots for something else: the game's row", og_row(W, suit), OG_GAME_ROW)
end)

-- Organize on close: OrganizeOnClose on (off: opts.off), OG4's cabinet with its window built, and the plans made
-- (M.plan counted).
local function og_close_world(opts)
    opts = opts or {}
    local env, W, M = og_load(opts.env)
    env.settings.OrganizeOnClose.Value = not opts.off
    local cab, boxes = og_cabinet_world(W)
    W.create_gui(cab)
    local plans = { n = 0, }
    local real_plan = M.plan
    M.plan = function(...)
        plans.n = plans.n + 1
        return real_plan(...)
    end
    return env, W, M, cab, boxes, plans
end

local function og_close(W)
    W.ctl.SelectedItem = nil
    W.tick()
end

local function og_all_text(W, cab, boxes)
    local parts = { W.layout_text(cab), }
    for _, box in ipairs(boxes) do parts[#parts + 1] = W.layout_text(box) end
    return table.concat(parts, "|")
end

run_test("OG60 Organize on close: a cabinet changed while open is organized when it closes, as its Organize button "
    .. "would; unchanged, no plan is made; the console line says on close", function()
    -- The change and a click on Organize, in a twin world first (a load replaces the globals the other uses).
    local _, W2 = og_load()
    local cab2, boxes2 = og_cabinet_world(W2)
    W2.create_gui(cab2)
    W2.fill(cab2, 4, W2.P.bandage, 3)
    local before = og_all_text(W2, cab2, boxes2)
    W2.mine(cab2).organize.OnClicked()
    local clicked = og_all_text(W2, cab2, boxes2)
    check("OG60 the click moves things", clicked ~= before)
    local env, W, _, cab, boxes, plans = og_close_world()
    W.open(cab)
    W.tick()
    W.fill(cab, 4, W.P.bandage, 3)
    og_close(W)
    eq("OG60 one Organize, on close", og_logs(env, "organize on close: 79 items, "), 1)
    eq("OG60 one plan", plans.n, 1)
    eq("OG60 the layout a click gives", og_all_text(W, cab, boxes), clicked)
    -- Opened and closed again with nothing changed: no plan at all.
    W.open(cab)
    W.tick()
    og_close(W)
    eq("OG60 unchanged: no plan", plans.n, 1)
    -- An item taken out, then another item selected (closing the window): organized again.
    W.open(cab)
    W.tick()
    cab.Inventory._slots[1][1].Drop(nil, false, false, false)
    W.ctl.SelectedItem = W.item(W.P.wire)
    W.tick()
    eq("OG60 an item taken out, another item selected: on close again", og_logs(env, "organize on close: 78 items, "), 1)
    -- Moved within the cabinet and back to its own slot: no change.
    W.open(cab)
    W.tick()
    local it = cab.Inventory._slots[1][#cab.Inventory._slots[1]]
    it.Drop(nil, false, false, false)
    cab.Inventory._place(it, 1)
    local n = plans.n
    og_close(W)
    eq("OG60 put back where it was: no plan", plans.n, n)
    eq("OG60 nothing else logged", og_logs(env, "organize"), 2)
end)

run_test("OG61 Organize on close: off by default, nothing then; switched off while open, nothing; switched on while open, "
    .. "nothing until the next opening; out of reach at close, nothing and nothing later", function()
    local env, W, _, cab, _, plans = og_close_world({ off = true, })
    W.open(cab)
    W.tick()
    W.fill(cab, 4, W.P.bandage, 3)
    og_close(W)
    eq("OG61 off: no plan", plans.n, 0)
    -- On at the opening, off at the close.
    env.settings.OrganizeOnClose.Value = true
    W.open(cab)
    W.tick()
    W.fill(cab, 8, W.P.bandage, 3)
    env.settings.OrganizeOnClose.Value = false
    og_close(W)
    eq("OG61 switched off while open: no plan", plans.n, 0)
    -- Off at the opening, on at the close: not seen open.
    W.open(cab)
    W.tick()
    W.fill(cab, 11, W.P.bandage, 3)
    env.settings.OrganizeOnClose.Value = true
    og_close(W)
    eq("OG61 switched on while open: no plan", plans.n, 0)
    -- Out of reach at the close: nothing, and nothing when it is in reach again.
    W.open(cab)
    W.tick()
    W.fill(cab, 12, W.P.bandage, 3)
    cab.Inventory._denied = true
    og_close(W)
    cab.Inventory._denied = nil
    W.tick()
    eq("OG61 out of reach: no plan", plans.n, 0)
    W.open(cab)
    W.tick()
    og_close(W)
    eq("OG61 reopened unchanged: nothing queued", plans.n, 0)
    eq("OG61 nothing logged but the load line", og_logs(env, "organize"), 0)
end)

run_test("OG62 Organize on close: cabinet A closed by opening cabinet B organizes A and notes B; a click on Organize or the "
    .. "sort order, then closing, plans nothing more", function()
    local env, W, _, cab, boxes, plans = og_close_world()
    local cab_b = W.cabinet()
    W.with_boxes(cab_b, 1)
    W.fill(cab_b, 2, W.P.wire, 8)
    W.create_gui(cab_b)
    W.open(cab)
    W.tick()
    W.fill(cab, 4, W.P.bandage, 3)
    W.open(cab_b)
    W.tick()
    eq("OG62 A organized on close", og_logs(env, "organize on close: 79 items"), 1)
    eq("OG62 one plan, A's", plans.n, 1)
    og_close(W)
    eq("OG62 B unchanged: noted at its opening, no plan", plans.n, 1)
    W.open(cab_b)
    W.tick()
    W.fill(cab_b, 5, W.P.bandage, 2)
    og_close(W)
    eq("OG62 B changed: organized on close", og_logs(env, "organize on close: 10 items"), 1)
    -- A click on Organize, then closing: nothing more.
    W.open(cab)
    W.tick()
    W.fill(cab, 30, W.P.revolver, 1)
    W.mine(cab).organize.OnClicked()
    local n = plans.n
    og_close(W)
    eq("OG62 Organize clicked: closing plans nothing", plans.n, n)
    -- The sort order clicked after a change, then closing: nothing more.
    W.open(cab)
    W.tick()
    W.fill(cab, 31, W.P.revolver, 1)
    W.mine(cab).sort.OnClicked()
    n = plans.n
    og_close(W)
    eq("OG62 sort order clicked: closing plans nothing", plans.n, n)
    -- A change after the click is seen.
    W.open(cab)
    W.tick()
    W.mine(cab).organize.OnClicked()
    W.fill(cab, 32, W.P.revolver, 1)
    n = plans.n
    og_close(W)
    eq("OG62 a change after the click: organized on close", plans.n, n + 1)
    local _ = boxes
end)

run_test("OG63 Organize on close skips, and keeps nothing for later: a pending multiplayer check, a change of controlled "
    .. "character, the round's end, Organize switched off, the cabinet removed, the Lua stopping", function()
    -- A pending multiplayer check.
    local env, W, _, cab, _, plans = og_close_world({ env = { multiplayer = true, }, })
    W.open(cab)
    W.tick()
    W.mine(cab).organize.OnClicked()
    eq("OG63 the click's check is pending", Quartermaster.organize.is_pending(), true)
    W.fill(cab, 30, W.P.revolver, 1)
    local n = plans.n
    og_close(W)
    eq("OG63 check pending: no plan", plans.n, n)
    env.now = env.now + 5
    W.tick()
    W.tick()
    eq("OG63 the checks ran", Quartermaster.organize.is_pending(), false)
    eq("OG63 nothing ran later", plans.n, n)
    eq("OG63 no line on close", og_logs(env, "on close"), 0)
    -- Each of the others: opened, changed, then the event, then the selection changes.
    local function case(label, event)
        local e, w, _, c, _, p = og_close_world()
        w.open(c)
        w.tick()
        w.fill(c, 4, w.P.bandage, 3)
        event(e, w, c)
        og_close(w)
        -- And another item selected after: nothing was kept for later.
        w.ctl.SelectedItem = w.item(w.P.wire)
        w.tick()
        eq("OG63 " .. label .. ": no plan", p.n, 0)
        eq("OG63 " .. label .. ": no line on close", og_logs(e, "on close"), 0)
    end
    case("another character controlled", function(_, w)
        Character.Controlled = { ID = 2, Removed = false, IsDead = false, SelectedItem = nil,
            CanAccessInventory = function() return true end, }
        w.tick()
        Character.Controlled = w.ctl
    end)
    case("the round ended", function(e) e.hooks.roundEnd["Quartermaster.organize.roundEnd"]() end)
    case("Organize switched off", function(e, w)
        e.settings.OrganizeEnabled.Value = false
        w.tick()
        e.settings.OrganizeEnabled.Value = true
    end)
    case("the cabinet removed", function(_, _, c) c.Item.Removed = true end)
    case("the Lua stopping", function(e) e.hooks.stop["Quartermaster.organize.stop"]() end)
end)

run_test("OG64 Organize on close: an error in the close path is logged once, and the next frames still work", function()
    local env, W, _, cab, _, plans = og_close_world()
    local cab_b = W.cabinet()
    W.create_gui(cab_b)
    local real_items_at = cab.Inventory.GetItemsAt
    for _ = 1, 2 do
        W.open(cab)
        W.tick()
        W.fill(cab, 4, W.P.bandage, 1)
        cab.Inventory.GetItemsAt = function() error("simulated read failure") end
        og_close(W)
        cab.Inventory.GetItemsAt = real_items_at
    end
    eq("OG64 logged once", og_logs(env, "in organize on close: "), 1)
    check("OG64 with its error", og_logs(env, "simulated read failure") == 1, env.logs[#env.logs])
    eq("OG64 no plan", plans.n, 0)
    -- The next frames: another cabinet gets its buttons and is organized on close.
    W.open(cab_b)
    W.tick()
    eq("OG64 the next cabinet's buttons", W.mine(cab_b).n, 2)
    W.fill(cab_b, 3, W.P.wire, 4)
    og_close(W)
    eq("OG64 the next cabinet organized on close", og_logs(env, "organize on close: 4 items"), 1)
end)

run_test("OG65 the contents signature sees an item added, taken out or moved, in the cabinet and in its containers; its "
    .. "cost on the owner's cabinet", function()
    local _, W, M = og_load()
    local cab, boxes = og_cabinet_world(W)
    local base = M.contents_signature(cab)
    eq("OG65 the same when nothing changed", M.contents_signature(cab), base)
    local added = W.fill(cab, 4, W.P.wire, 1)[1]
    check("OG65 an item added", M.contents_signature(cab) ~= base)
    added.Drop(nil, false, false, false)
    eq("OG65 taken out again: as before", M.contents_signature(cab), base)
    local wire = cab.Inventory._slots[1][1]
    wire.Drop(nil, false, false, false)
    check("OG65 an item taken out", M.contents_signature(cab) ~= base)
    cab.Inventory._place(wire, 4)
    check("OG65 moved to another slot", M.contents_signature(cab) ~= base)
    wire.Drop(nil, false, false, false)
    cab.Inventory._place(wire, 1)
    local here = M.contents_signature(cab)
    local bandage = boxes[1].Inventory._slots[1][1]
    bandage.Drop(nil, false, false, false)
    boxes[1].Inventory._place(bandage, 2)
    check("OG65 moved within a container below", M.contents_signature(cab) ~= here)
    here = M.contents_signature(cab)
    local fpga = boxes[2].Inventory._slots[2][1]
    fpga.Drop(nil, false, false, false)
    boxes[1].Inventory._place(fpga, 5)
    check("OG65 moved from one container to another", M.contents_signature(cab) ~= here)
    -- The cost on the owner's cabinet (1,277 items, 35 main slots and five Storage Containers of 12).
    local _, W2, M2 = og_load()
    local owner, owner_boxes = og_owner_cabinet(W2)
    local runs = 20
    local sig
    local t0 = os.clock()
    for _ = 1, runs do sig = M2.contents_signature(owner) end
    local ms = (os.clock() - t0) * 1000 / runs
    local ids = select(2, sig:gsub(",", ""))
    eq("OG65 every item of the owner's cabinet in it", ids, #W2.all_items(owner, owner_boxes) + 5)
    real_print(string.format("OG65 timing: the contents signature of the owner's cabinet, %d items: %.2f ms each "
        .. "(%d runs)", ids - 5, ms, runs))
end)

-- Free slots: a cabinet of main slots with one Storage Container below; fill: { { slot, prefab, count }, ... }.
local function og_free_world(opts)
    local env, W, M = og_load(opts.env)
    env.settings.OrganizeFreeSlots.Value = opts.free or 0
    if opts.keep then env.settings.OrganizeKeepStacks.Value = opts.keep end
    local cab = opts.cabinet and opts.cabinet(W) or W.cabinet(opts.main or 6, 1)
    local boxes = W.with_boxes(cab, 1)
    for _, f in ipairs(opts.fill) do W.fill(cab, f[1], W.P[f[2]], f[3]) end
    W.create_gui(cab)
    return env, W, M, cab, boxes
end

local OG_CROWDED = { { 1, "wire", 8, }, { 2, "revolver", 1, }, { 3, "oxygentank", 2, }, { 4, "fpga", 5, },
    { 5, "bandage", 8, }, }

run_test("OG71 free slots 0 is today's Organize: the same plans on the owner's cabinet, and no word of free slots", function()
    local env, W, M = og_load()
    local cab, boxes = og_owner_cabinet(W)
    local st = M.read_state(cab)
    local function text(plan)
        local parts = {}
        for c = 1, #st.containers do parts[#parts + 1] = og_plan_text(st, plan, c) end
        return table.concat(parts, "|")
    end
    for _, pack in ipairs({ false, true, }) do
        local today = M.plan(st, { keep = 1, order = "Name", pack_small = pack, })
        local zero = M.plan(st, { keep = 1, order = "Name", pack_small = pack, free = 0, })
        local label = "OG71 packing " .. (pack and "on" or "off")
        eq(label .. ": the same layout", text(zero), text(today))
        eq(label .. ": the same plan", zero.mode .. "/" .. zero.packed .. "/" .. zero.free, today.mode .. "/"
            .. today.packed .. "/0")
    end
    eq("OG71 the setting's default", env.settings.OrganizeFreeSlots.Value, 0)
    W.create_gui(cab)
    W.mine(cab).organize.OnClicked()
    eq("OG71 the click's line: no free slots said", og_logs(env, "left free"), 0)
    eq("OG71 the click as OG40's", og_logs(env, "12 small stacks into the containers"), 1)
    local _ = boxes
end)

run_test("OG72 free slots 3: the last 3 main slots empty, no gap above, what no longer fits above in the container "
    .. "below; a second click moves nothing", function()
    -- Keep 3: five kept stacks without free slots; with 3 free, three stay up and the rest of the wire goes down.
    local env, W, _, cab, boxes = og_free_world({ free = 3, keep = 3, fill = { { 1, "wire", 32, }, { 2, "wire", 32, },
        { 3, "wire", 32, }, { 4, "bandage", 32, }, { 5, "bandage", 32, }, }, })
    W.mine(cab).organize.OnClicked()
    eq("OG72 keep 3: main", W.layout_text(cab, 1, 6), "bandagex32,bandagex32,wirex32,,,")
    eq("OG72 keep 3: the wire below", W.layout_text(boxes[1]), "wirex8,wirex8,wirex8,wirex8,wirex8,wirex8,wirex8,wirex8,,,,")
    check("OG72 keep 3: the full plan, no word of free slots", og_logs(env, "(full plan)") == 1
        and og_logs(env, "left free") == 0, env.logs[#env.logs])
    W.mine(cab).organize.OnClicked()
    eq("OG72 keep 3: a second click moves nothing", og_logs(env, ", 0 moved"), 1)
    -- Five types in three slots: the two with the fewest copies go down whole (the revolver's 1, the oxygen tanks' 2;
    -- the box takes one tank a slot), the other three stay up.
    env, W, _, cab, boxes = og_free_world({ free = 3, fill = OG_CROWDED, })
    W.mine(cab).organize.OnClicked()
    eq("OG72 crowded: main", W.layout_text(cab, 1, 6), "bandagex8,fpgax5,wirex8,,,")
    eq("OG72 crowded: below", W.layout_text(boxes[1], 1, 4), "oxygentankx1,oxygentankx1,revolverx1,")
    check("OG72 crowded: said", og_logs(env, "24 items, ") == 1 and og_logs(env, "left free") == 0, env.logs[#env.logs])
    W.mine(cab).organize.OnClicked()
    eq("OG72 crowded: a second click moves nothing", og_logs(env, "24 items, 0 moved"), 1)
    -- Without free slots: all five up, the last slot empty.
    _, W, _, cab = og_free_world({ fill = OG_CROWDED, })
    W.mine(cab).organize.OnClicked()
    eq("OG72 crowded, none free: main", W.layout_text(cab, 1, 6), "bandagex8,fpgax5,oxygentankx2,revolverx1,wirex8,")
end)

run_test("OG73 free slots never cost an item: a container with room for one stack leaves 1 of 3 free, a full one none; "
    .. "more free slots than the cabinet has frees all but one", function()
    -- The container's first 11 slots hold filler the cabinet's own slots do not take; its last slot is free.
    local function cabinet(W)
        W.P.filler = W.prefab("filler", { name = "Filler", })
        local cab = W.container(W.P.steelcabinet, { main = 6, sub = 1, main_exclude = { "mobilecontainer", "filler", }, })
        cab.Item.Submarine = W.sub
        cab.Item.Position = { X = 0, Y = 0, }
        return cab
    end
    local fill = { { 1, "wire", 8, }, { 2, "revolver", 1, }, { 3, "oxygentank", 2, }, { 4, "fpga", 5, },
        { 5, "bandage", 8, }, { 6, "harpoongun", 1, }, }
    for _, room in ipairs({ 1, 0, }) do
        local env, W, _, cab, boxes = og_free_world({ free = 3, cabinet = cabinet, fill = fill, })
        for s = 1, 12 - room do W.fill(boxes[1], s, W.P.filler, 1) end
        local items = W.all_items(cab, boxes)
        W.mine(cab).organize.OnClicked()
        local out = 0
        for _, it in ipairs(items) do
            if it.ParentInventory ~= cab.Inventory and it.ParentInventory ~= boxes[1].Inventory then out = out + 1 end
        end
        local label = "OG73 room for " .. room .. ": "
        eq(label .. "nothing outside", out, 0)
        if room == 1 then
            -- Six types; the box does not take the harpoon gun, which is never sent down. 3 free would send the
            -- revolver, the tanks and the FPGAs down, 2 free the revolver and the tanks (one a slot), but the box has
            -- room for one stack: 1 free sends the revolver to the free slot.
            eq(label .. "main", W.layout_text(cab, 1, 6), "bandagex8,fpgax5,harpoongunx1,oxygentankx2,wirex8,")
            eq(label .. "the revolver in the last slot below", W.slot_text(boxes[1], 12), "revolverx1")
            eq(label .. "said", og_logs(env, ", 1 of 3 slots left free"), 1)
        else
            eq(label .. "main", W.layout_text(cab, 1, 6), "bandagex8,fpgax5,harpoongunx1,oxygentankx2,revolverx1,wirex8")
            eq(label .. "said", og_logs(env, ", 0 of 3 slots left free"), 1)
        end
        W.mine(cab).organize.OnClicked()
        eq(label .. "a second click moves nothing", og_logs(env, " 0 moved"), 1)
    end
    -- 10 free on a cabinet of 4 main slots: all but one, 3, and the rest below; as 3 asked.
    local function four(free)
        local env, W, _, cab, boxes = og_free_world({ free = free, main = 4, fill = { { 1, "wire", 8, }, { 2, "fpga", 5, },
            { 4, "bandage", 8, }, }, })
        W.mine(cab).organize.OnClicked()
        return env, W.layout_text(cab, 1, 4), W.layout_text(boxes[1], 1, 4)
    end
    local env, main, below = four(10)
    eq("OG73 10 of 4: one slot in use, three free", main, "bandagex8,,,")
    eq("OG73 10 of 4: below", below, "fpgax5,wirex8,,")
    eq("OG73 10 of 4: said", og_logs(env, ", 3 of 10 slots left free"), 1)
    local _, main3, below3 = four(3)
    eq("OG73 10 of 4: as 3 asked", main .. "|" .. below, main3 .. "|" .. below3)
end)

run_test("OG88 free slots keep one of the cabinet's own slots in use: a 1-slot cabinet frees none; fewer asked than the "
    .. "cabinet's slots plan as before (OG40's cabinet, its figures recorded at a0f6a72)", function()
    for _, free in ipairs({ 1, 3, }) do
        local env, W, _, cab, boxes = og_free_world({ free = free, main = 1, fill = { { 1, "wire", 8, }, }, })
        W.mine(cab).organize.OnClicked()
        local label = "OG88 1 slot, " .. free .. " asked: "
        eq(label .. "the wire stays up", W.layout_text(cab, 1, 1), "wirex8")
        eq(label .. "nothing below", W.layout_text(boxes[1], 1, 4), ",,,")
        eq(label .. "nothing moved, and said", og_logs(env, "8 items, 0 moved") .. "/"
            .. og_logs(env, ", 0 of " .. free .. " slots left free"), "1/1")
    end
    -- OG40's cabinet (35 main slots, five boxes): mode/reserved/free/packed and the slots used per container, as
    -- a0f6a72 planned them.
    local _, W, M = og_load()
    local st = M.read_state(og_owner_cabinet(W))
    local want = {
        [1] = "full/1/1/11 used 34,12,5,3,2,11",
        [5] = "full/5/5/7 used 30,12,5,9,8,11",
        [20] = "full/9/9/3 used 26,12,12,12,12,12",
    }
    for _, free in ipairs({ 1, 5, 20, }) do
        local plan = M.plan(st, { keep = 1, order = "Name", pack_small = true, free = free, })
        local used = og_used(plan, #st.containers)
        eq("OG88 OG40's cabinet, " .. free .. " asked", string.format("%s/%s/%s/%s used %d,%d,%d,%d,%d,%d", plan.mode,
            tostring(plan.reserved), tostring(plan.free), tostring(plan.packed), used[1], used[2], used[3], used[4], used[5],
            used[6]), want[free])
    end
end)

run_test("OG89 Sort not found on the first add, which pushed the name below the bar, and found on a re-add: after the "
    .. "flip the name is placed as a first add on that bar would place it", function()
    -- 52 characters: the name fits beside three buttons (Merge, Organize, the order in Sort's place), not four.
    local name = string.rep("x", 52)
    local env = new_env()
    local W = og_world(env)
    local cab = W.cabinet()
    W.create_gui(cab, name)
    local game_sort = W.buttons(cab)[1]
    game_sort.Style = setmetatable({}, { __index = function() error("simulated style failure") end, })
    -- The bar built before the load: the load's first add, with Sort not found.
    Item = { ItemList = { cab.Item, }, }
    env.load_mod()
    Item = nil
    local function place(bar)
        local rt = bar.label.RectTransform
        return string.format("offset %d, width %d, area %.4f, window %d, content %d", rt.AbsoluteOffset.Y, rt.MaxSize.X,
            bar.custom.RectTransform.RelativeSize.Y, bar.frame.Rect.Height, bar.content.Rect.Height)
    end
    eq("OG89 the first add: the name below the bar", W.bars[cab].label.RectTransform.AbsoluteOffset.Y, 40)
    -- The style readable again: the re-add finds Sort.
    game_sort.Style = { Name = "SortItemsButton", }
    W.open(cab)
    W.tick()
    eq("OG89 the re-add: swapped", og_row(W, cab), OG_SWAPPED)
    -- The twin: the same name, its first add with Sort found.
    local twin = W.cabinet()
    W.create_gui(twin, name)
    eq("OG89 the twin: beside three", place(W.bars[twin]):match("^offset %d+, width %d+"), "offset 0, width "
        .. (560 - 3 * 40))
    eq("OG89 placed as the twin's", place(W.bars[cab]), place(W.bars[twin]))
end)

run_test("OG90 Organize on close: the selected item's container another component than the one its buttons were added "
    .. "for (on the same window) is not noted, so closing it organizes nothing", function()
    local env, W, _, cab, _, plans = og_close_world()
    eq("OG90 the cabinet's buttons", W.mine(cab).n, 2)
    -- Another component on the cabinet's window: a storage container's (no Organize buttons of its own), as the
    -- selected item's inventory.
    local other = W.toolbox()
    other.GuiFrame = cab.GuiFrame
    cab.Item.OwnInventory = other.Inventory
    W.open(cab)
    W.tick()
    W.fill(other, 1, W.P.wire, 4)
    og_close(W)
    eq("OG90 no plan", plans.n, 0)
    eq("OG90 no line", og_logs(env, "on close"), 0)
end)

run_test("OG74 free slots: the sort-order button does not use them; a setting it cannot read, or out of range, is 0 and "
    .. "said once", function()
    local function sorted(free)
        local _, W, _, cab, boxes = og_free_world({ free = free, fill = { { 2, "wire", 8, }, { 4, "revolver", 1, },
            { 6, "bandage", 8, }, }, })
        W.mine(cab).sort.OnClicked()
        return W.layout_text(cab, 1, 6) .. "|" .. W.layout_text(boxes[1])
    end
    eq("OG74 the sort with 3 free: as with none", sorted(3), sorted(0))
    eq("OG74 the sort: the last slots kept", sorted(3), "bandagex8,revolverx1,wirex8,,,|,,,,,,,,,,,")
    local _, W0, _, cab0 = og_free_world({ fill = OG_CROWDED, })
    W0.mine(cab0).organize.OnClicked()
    local none = W0.layout_text(cab0, 1, 6)
    for _, value in ipairs({ 15, -1, 2.5, "x", }) do
        local env, W, _, cab = og_free_world({ free = value, fill = OG_CROWDED, })
        W.mine(cab).organize.OnClicked()
        W.mine(cab).organize.OnClicked()
        local label = "OG74 the value " .. tostring(value)
        eq(label .. ": as 0", W.layout_text(cab, 1, 6), none)
        eq(label .. ": said once", og_logs(env, "OrganizeFreeSlots"), 1)
    end
    local env, W = og_load()
    env.settings.OrganizeFreeSlots = setmetatable({ _kind = "rangeInt", }, { __index = function(_, k)
        if k == "Value" then error("simulated read failure") end
        return nil
    end, })
    env.load_mod()
    local cab = W.cabinet(6, 1)
    W.with_boxes(cab, 1)
    for _, f in ipairs(OG_CROWDED) do W.fill(cab, f[1], W.P[f[2]], f[3]) end
    W.create_gui(cab)
    W.mine(cab).organize.OnClicked()
    W.mine(cab).organize.OnClicked()
    eq("OG74 unreadable: as 0", W.layout_text(cab, 1, 6), none)
    eq("OG74 unreadable: said once", og_logs(env, "simulated read failure"), 1)
end)

run_test("OG75 free slots 1, 3, 5 and 10 on the owner's cabinet, packing on and off: the plan's rules hold, nothing "
    .. "lost, settled, a second click moves nothing; packing on, 3 and 5 free: the full plan, exactly that many free, no "
    .. "other main slot empty", function()
    local _, W, M = og_load()
    local cab = og_owner_cabinet(W)
    local st = M.read_state(cab)
    local function text(s, plan)
        local parts = {}
        for c = 1, #s.containers do parts[#parts + 1] = og_plan_text(s, plan, c) end
        return table.concat(parts, "|")
    end
    local said = {}
    for _, pack in ipairs({ false, true, }) do
        for _, n in ipairs({ 0, 1, 3, 5, 10, }) do
            local opts = { keep = 1, order = "Name", pack_small = pack, free = n, }
            local label = "OG75 packing " .. (pack and "on" or "off") .. ", " .. n .. " free"
            local plan = M.plan(st, opts)
            check(label .. ": rules hold", og_plan_problem(M, st, plan) == nil, og_plan_problem(M, st, plan))
            eq(label .. ": settled", plan.settled, true)
            -- The safe plan is the last resort only: this cabinet has a full plan at every count asked.
            eq(label .. ": the full plan", plan.mode, "full")
            local empty = true
            for s = 36 - plan.reserved, 35 do
                if plan.layout[1][s] ~= nil and #plan.layout[1][s] > 0 then empty = false end
            end
            eq(label .. ": the last " .. plan.reserved .. " main slots empty", empty, true)
            eq(label .. ": nothing pinned here, so all of them free", plan.free, plan.reserved)
            local after = og_after(st, plan)
            local again = M.plan(after, opts)
            eq(label .. ": a second click moves nothing", (og_moves(M, after, again)), 0)
            eq(label .. ": the same layout", text(after, again), text(st, plan))
            local used, inner = og_used(plan, #st.containers)
            if pack and (n == 3 or n == 5) then
                eq(label .. ": the full plan, that many free, no other main slot empty", plan.mode .. " " .. plan.free
                    .. " free, " .. used[1] .. " main slots used", "full " .. n .. " free, " .. (35 - n)
                    .. " main slots used")
            end
            -- The types with nothing left above.
            local up, down = {}, {}
            for _, list in pairs(plan.layout[1]) do
                if list[1] ~= nil then up[list[1].pid] = true end
            end
            for _, u in ipairs(st.units) do
                if not up[u.pid] and not down[u.pid] then
                    down[u.pid] = true
                    down[#down + 1] = u.pid
                end
            end
            said[#said + 1] = (pack and "on " or "off ") .. n .. ": " .. plan.mode .. ", " .. plan.free .. " free, main "
                .. used[1] .. "/35, containers " .. inner .. "/60, " .. #down .. " types none up"
        end
    end
    -- The click itself, 3 free with packing on: nothing outside, then nothing moves.
    local env, W2 = og_load()
    env.settings.OrganizeFreeSlots.Value = 3
    local cab2, boxes2 = og_owner_cabinet(W2)
    local items = W2.all_items(cab2, boxes2)
    W2.create_gui(cab2)
    local t0 = os.clock()
    W2.mine(cab2).organize.OnClicked()
    local ms = (os.clock() - t0) * 1000
    local out = 0
    for _, it in ipairs(items) do
        local inside = it.ParentInventory == cab2.Inventory
        for _, box in ipairs(boxes2) do
            if it.ParentInventory == box.Inventory then inside = true end
        end
        if not inside then out = out + 1 end
    end
    eq("OG75 click: nothing outside", out, 0)
    eq("OG75 click: the last 3 main slots empty", W2.layout_text(cab2, 33, 35), ",,")
    local first = env.logs[#env.logs]
    W2.mine(cab2).organize.OnClicked()
    eq("OG75 click: the second moves nothing", og_logs(env, "1277 items, 0 moved"), 1)
    real_print("OG75: the owner's cabinet with free slots: " .. table.concat(said, "; ") .. "; click with 3 free, packing "
        .. string.format("on: %.1f ms (%s)", ms, first))
end)

-- Every ninth seed, not OG41's every third: with free slots a plan may be tried at several counts, and every third seed
-- took 9 s on lua.exe (about a minute on MoonSharp); the brief allows the suite about 30 s more.
run_test("OG76 free slots on OG41's random cabinets (every ninth seed, 666; 1, 3, 5 or 10 free in turn, each with packing on "
    .. "and off): nothing lost, the plan's rules hold, the free slots empty, settled, a second click moves nothing", function()
    local _, _, M = og_load()
    local problems, walked, unsettled, short, pinned_in = 0, 0, 0, 0, 0
    local function fail(seed, what)
        problems = problems + 1
        if problems <= 5 then check("OG76 seed " .. seed, false, what) end
    end
    local function text(st, plan)
        local parts = {}
        for c = 1, #st.containers do parts[#parts + 1] = og_plan_text(st, plan, c) end
        return table.concat(parts, "|")
    end
    -- OG41's rules: a unit its own slot no longer takes is pinned where it is; every other stack as og_plan_problem
    -- checks.
    local function rule_problem(st, plan)
        local checked = { layout = {}, }
        for c, slots in pairs(plan.layout) do
            checked.layout[c] = {}
            for s, list in pairs(slots) do
                local per = st.containers[c].limit[list[1] ~= nil and list[1].pid or ""]
                if list[1] ~= nil and (per ~= nil and per[s] or 0) <= 0 then
                    for _, u in ipairs(list) do
                        if u.c ~= c or u.s ~= s then return "c" .. c .. ":" .. s .. " takes " .. u.pid .. " not pinned" end
                    end
                else
                    checked.layout[c][s] = list
                end
            end
        end
        local units = {}
        for _, u in ipairs(st.units) do
            local per = st.containers[u.c].limit[u.pid]
            if (per ~= nil and per[u.s] or 0) > 0 then units[#units + 1] = u end
        end
        return og_plan_problem(M, { containers = st.containers, units = units, }, checked)
    end
    local combos = {}
    for seed = 9, 6000, 9 do
        local st, keep, order = og_random_cabinet(M, seed)
        local k = seed / 9
        local n = ({ 1, 3, 5, 10, })[k % 4 + 1]
        local pack = math.floor(k / 4) % 2 == 0
        combos[n .. (pack and " on" or " off")] = (combos[n .. (pack and " on" or " off")] or 0) + 1
        local opts = { keep = keep, order = order, pack_small = pack, free = n, }
        local plan = M.plan(st, opts)
        walked = walked + 1
        local problem = rule_problem(st, plan)
        if problem ~= nil then fail(seed, problem) end
        local main_n = st.containers[1].slots
        if plan.free < math.min(n, main_n) then short = short + 1 end
        -- The last reserved main slots hold nothing but units pinned in their own slot, and the free slots the plan
        -- counts are exactly the empty ones among them.
        local empty = 0
        for s = main_n - plan.reserved + 1, main_n do
            local list = plan.layout[1][s] or {}
            if #list == 0 then empty = empty + 1 end
            for _, u in ipairs(list) do
                if u.c ~= 1 or u.s ~= s then fail(seed, "free slot " .. s .. " takes " .. u.pid) end
            end
        end
        if empty ~= plan.free then
            fail(seed, plan.free .. " counted free, " .. empty .. " of the last " .. plan.reserved .. " empty")
        end
        if plan.free < plan.reserved then pinned_in = pinned_in + 1 end
        if plan.settled then
            local after = og_after(st, plan)
            local again = M.plan(after, opts)
            local moved = og_moves(M, after, again)
            if moved > 0 or text(after, again) ~= text(st, plan) then fail(seed, "the second click moves " .. moved) end
        else
            unsettled = unsettled + 1
        end
    end
    eq("OG76 no layout broke a rule", problems, 0)
    check("OG76 at most 0.5% reached no repeat", unsettled <= walked * 0.005, unsettled)
    local each = {}
    local fewest = walked
    for _, key in ipairs({ "1 off", "1 on", "3 off", "3 on", "5 off", "5 on", "10 off", "10 on", }) do
        each[#each + 1] = key .. ":" .. (combos[key] or 0)
        fewest = math.min(fewest, combos[key] or 0)
    end
    check("OG76 each count walked with packing on and off", fewest >= 80, table.concat(each, " "))
    real_print("OG76: " .. walked .. " random cabinets walked with free slots (free and packing: " .. table.concat(each, " ")
        .. "); " .. short .. " left fewer free than asked (no room below, or a pinned item in one), " .. pinned_in
        .. " with a pinned item in a slot left out; no repeat within " .. M.MAX_PLANS .. ": " .. unsettled)
end)

run_test("OG77 Organize on close uses the free slots", function()
    local env, W, _, cab, boxes = og_free_world({ free = 3, fill = OG_CROWDED, })
    env.settings.OrganizeOnClose.Value = true
    W.open(cab)
    W.tick()
    W.fill(cab, 6, W.P.harpoongun, 1)
    og_close(W)
    eq("OG77 organized on close", og_logs(env, "organize on close: 25 items"), 1)
    -- The box does not take the harpoon gun, so it is never sent down: the three types with the fewest copies the box
    -- takes go (the revolver's 1, the tanks' 2, the FPGAs' 5) and all 3 are free.
    eq("OG77 the last three main slots free", W.layout_text(cab, 1, 6), "bandagex8,harpoongunx1,wirex8,,,")
    eq("OG77 below", W.layout_text(boxes[1], 1, 5), "fpgax5,oxygentankx1,oxygentankx1,revolverx1,")
    eq("OG77 all free: no word of fewer", og_logs(env, "left free"), 0)
end)

run_test("OG78 free slots: the sort-order button's sort (main_only) plans as with none, on a crowded cabinet and on "
    .. "the owner's", function()
    local _, _, M, cab = og_free_world({ fill = OG_CROWDED, })
    local _, W2, M2 = og_load()
    local owner = og_owner_cabinet(W2)
    for _, case in ipairs({ { "crowded", M, M.read_state(cab), }, { "owner's", M2, M2.read_state(owner), }, }) do
        local label, Mx, st = "OG78 " .. case[1], case[2], case[3]
        local none = Mx.plan(st, { keep = 1, order = "Name", main_only = true, free = 0, })
        local three = Mx.plan(st, { keep = 1, order = "Name", main_only = true, free = 3, })
        eq(label .. ": the sort with none free", none.mode, "main")
        eq(label .. ": the sort with 3 free", three.mode, "main")
        eq(label .. ": the same main slots", og_plan_text(st, three, 1), og_plan_text(st, none, 1))
    end
end)

-- The third review panel's fixes ----------------------------------------------------------------------------------

run_test("OG79 a copy taken off the first place of a stack and put back (the game puts it back by condition, so last of "
    .. "the full ones) is no change: the same signature, and closing plans nothing; an item moved to another slot still "
    .. "changes it", function()
    local env, W, M, cab, _, plans = og_close_world()
    W.open(cab)
    W.tick()
    local base = M.contents_signature(cab)
    local first = cab.Inventory._slots[1][1]
    first.Drop(nil, false, false, false)
    cab.Inventory._place(first, 1)
    eq("OG79 the stack's order changed", cab.Inventory._slots[1][#cab.Inventory._slots[1]], first)
    eq("OG79 the same signature", M.contents_signature(cab), base)
    og_close(W)
    eq("OG79 closing: no plan", plans.n, 0)
    eq("OG79 closing: no line", og_logs(env, "on close"), 0)
    -- The same copy moved to another slot: a change.
    first.Drop(nil, false, false, false)
    cab.Inventory._place(first, 4)
    check("OG79 moved to another slot: another signature", M.contents_signature(cab) ~= base)
    -- Two copies of another stack in each other's places (as the server may list them): no change either.
    local moved_sig = M.contents_signature(cab)
    local list = cab.Inventory._slots[5]
    list[1], list[2] = list[2], list[1]
    eq("OG79 two copies of a stack in another order: the same signature", M.contents_signature(cab), moved_sig)
    -- The last copy of one slot moved to the next slot, where every ID is higher: the IDs read in the same order from
    -- slot to slot, so only the slot each is in tells the two apart.
    local slots, at = cab.Inventory._slots, nil
    for s = 1, cab.Inventory.Capacity - 1 do
        if at == nil and #(slots[s] or {}) == 0 and #(slots[s + 1] or {}) == 0 then at = s end
    end
    check("OG79 the fixture: two empty slots side by side", at ~= nil)
    W.fill(cab, at, W.P.wire, 3)
    W.fill(cab, at + 1, W.P.wire, 3)
    local last, lowest = slots[at][1], slots[at + 1][1].ID
    for _, it in ipairs(slots[at]) do
        if it.ID > last.ID then last = it end
    end
    for _, it in ipairs(slots[at + 1]) do lowest = math.min(lowest, it.ID) end
    check("OG79 the fixture: the next slot's IDs all above", last.ID < lowest)
    local before_step = M.contents_signature(cab)
    last.Drop(nil, false, false, false)
    cab.Inventory._place(last, at + 1)
    check("OG79 the last copy moved to the next slot: another signature", M.contents_signature(cab) ~= before_step)
end)

run_test("OG80 free slots never pick a type no container below takes: a lone medium item stays up and a small type "
    .. "goes down in its place, so the slot is freed; with every type taken below, the pick is as before", function()
    local env, W, M, cab, boxes = og_free_world({ free = 1, fill = { { 1, "wire", 8, }, { 2, "harpoongun", 1, },
        { 3, "oxygentank", 2, }, { 4, "fpga", 5, }, { 5, "bandage", 8, }, }, })
    W.fill(cab, 6, W.prefab("steel", { max = 32, char = 8, cat = 0x100, }), 10)
    -- Six types in five slots: the harpoon gun (1 copy, mediumitem; the box takes smallitem only) is not picked, the
    -- tanks (2) are.
    local plan = M.plan(M.read_state(cab), { keep = 1, order = "Name", pack_small = true, free = 1, })
    eq("OG80 the planner: 1 free", plan.free .. "/" .. plan.reserved, "1/1")
    W.mine(cab).organize.OnClicked()
    eq("OG80 the harpoon gun still up, the last slot free", W.layout_text(cab, 1, 6),
        "bandagex8,fpgax5,harpoongunx1,steelx10,wirex8,")
    eq("OG80 the tanks below", W.layout_text(boxes[1], 1, 3), "oxygentankx1,oxygentankx1,")
    eq("OG80 no word of fewer free", og_logs(env, "left free"), 0)
    W.mine(cab).organize.OnClicked()
    eq("OG80 a second click moves nothing", og_logs(env, "34 items, 0 moved"), 1)
    -- Only medium types, which the box does not take: none can be sent down, so none is freed, as before.
    local env2, W2, _, cab2 = og_free_world({ free = 1, fill = { { 1, "harpoongun", 1, }, }, })
    W2.P.medium2 = W2.prefab("medium2", { tags = { "mediumitem", }, })
    for s = 2, 6 do W2.fill(cab2, s, W2.P.medium2, 1) end
    W2.mine(cab2).organize.OnClicked()
    eq("OG80 only medium types: none free, said", og_logs(env2, ", 0 of 1 slots left free"), 1)
end)

run_test("OG81 a slot counted as free is empty: a pinned item in one of the last slots is not counted, and the console "
    .. "line says so", function()
    local _, _, M = og_load()
    -- Six main slots; odd is taken by no slot (a rule changed), so it is pinned in slot 6.
    local st = og_state({ { slots = 6, lim = { wire = 32, odd = 0, }, }, { slots = 12, lim = { wire = 8, odd = 0, }, }, },
        { { pid = "wire", c = 1, s = 1, n = 8, }, { pid = "wire", c = 1, s = 2, n = 8, }, { pid = "odd", c = 1, s = 6, }, })
    local plan = M.plan(st, { keep = 1, order = "Name", pack_small = true, free = 3, })
    eq("OG81 the pinned item stays", og_plan_text(st, plan, 1), "wirex16,,,,,oddx1")
    eq("OG81 3 left out, 2 of them free", plan.reserved .. "/" .. plan.free, "3/2")
    -- In the game: an item the cabinet's slots do not take, in its last slot.
    local env, W, _, cab = og_free_world({ free = 3, fill = { { 1, "wire", 8, }, { 2, "wire", 8, }, }, })
    local odd = W.item(W.prefab("odd", { tags = { "odd", }, }))
    local list = cab.Inventory._slots[6]
    list[#list + 1] = odd
    odd.ParentInventory = cab.Inventory
    W.mine(cab).organize.OnClicked()
    eq("OG81 click: the layout", W.layout_text(cab, 1, 6), "wirex16,,,,,oddx1")
    eq("OG81 click: said", og_logs(env, ", 2 of 3 slots left free"), 1)
end)

run_test("OG82 the game's Sort is hidden only when its style says Sort: a style that throws (or a flag that throws) "
    .. "on a bar already swapped shows Sort again, one console line, the two buttons added and the label sized as a "
    .. "first add would", function()
    local function case(label, breaks)
        local env, W = og_load()
        local cab = W.cabinet()
        W.create_gui(cab, "Steel Cabinet")
        W.open(cab)
        W.tick()
        eq(label .. ": swapped first", og_row(W, cab), OG_SWAPPED)
        local game_sort = W.buttons(cab)[2]
        local logs = #env.logs
        og_close(W)
        breaks(cab, game_sort)
        W.open(cab)
        W.tick()
        eq(label .. ": one console line", #env.logs - logs, 1)
        eq(label .. ": Sort shown and in the row's layout", tostring(game_sort.Visible) .. "/"
            .. tostring(game_sort.IgnoreLayoutGroups), "true/false")
        eq(label .. ": the two buttons", W.mine(cab).n, 2)
        eq(label .. ": the label for the two game buttons and the two", W.bars[cab].label.RectTransform.MaxSize.X,
            560 - 4 * 40)
        game_sort.Style = { Name = "SortItemsButton", }
        eq(label .. ": the row", og_row(W, cab), "SortItemsButton,MergeStacksButton,Organize[GUIButtonRefresh],"
            .. "Order[GUIButtonVerticalArrow]")
        return env
    end
    local env = case("OG82 the style throws", function(_, game_sort)
        game_sort.Style = setmetatable({}, { __index = function() error("simulated style failure") end, })
    end)
    eq("OG82 the style throws: said as unreadable", og_logs(env, "Sort button's style could not be read"), 1)
    env = case("OG82 ShowSortButton throws", function(cab)
        cab.ShowSortButton = nil
        setmetatable(cab, { __index = function(_, k)
            if k == "ShowSortButton" then error("simulated flag failure") end
            return nil
        end, })
    end)
    eq("OG82 ShowSortButton throws: logged with its error", og_logs(env, "simulated flag failure"), 1)
end)

run_test("OG83 a bar swapped, then another mod's button added, then the cabinet selected again: Sort shown, the order "
    .. "an arrow, the name sized for the game's buttons plus two, as a first add on that bar", function()
    local function other_button(layout)
        return GUI.Button(GUI.RectTransform(Vector2(1, 1), layout.RectTransform), nil, nil, "OtherModButton")
    end
    -- The twin: the other button there before the first add.
    local env0 = new_env()
    local W0 = og_world(env0)
    local twin = W0.cabinet()
    W0.create_gui(twin, "Steel Cabinet")
    other_button(W0.bars[twin].layout)
    Item = { ItemList = { twin.Item, }, }
    env0.load_mod()
    Item = nil
    local twin_w = W0.bars[twin].label.RectTransform.MaxSize.X
    eq("OG83 the twin: a first add sizes the label for five", twin_w, 560 - 5 * 40)
    local _, W = og_load()
    local cab = W.cabinet()
    W.create_gui(cab, "Steel Cabinet")
    W.open(cab)
    W.tick()
    eq("OG83 swapped", og_row(W, cab), OG_SWAPPED)
    og_close(W)
    other_button(W.bars[cab].layout)
    W.open(cab)
    W.tick()
    eq("OG83 Sort shown, the order an arrow", og_row(W, cab),
        "SortItemsButton,MergeStacksButton,OtherModButton,Organize[GUIButtonRefresh],Order[GUIButtonVerticalArrow]")
    eq("OG83 the label as the twin's", W.bars[cab].label.RectTransform.MaxSize.X, twin_w)
end)

run_test("OG84 Organize on close: an eligible cabinet whose bar was not found (no buttons) is never organized on close",
    function()
    local env, W, _, _, _, plans = og_close_world()
    local cab = W.cabinet()
    W.with_boxes(cab, 1)
    W.fill(cab, 1, W.P.wire, 8)
    -- A window with no button row (another mod rebuilt it): the bar is not found.
    cab.GuiFrame = env.new_frame()
    W.open(cab)
    W.tick()
    eq("OG84 no buttons", Quartermaster.organize.get_entries()[cab.Item.ID], nil)
    W.fill(cab, 4, W.P.bandage, 3)
    og_close(W)
    eq("OG84 no plan", plans.n, 0)
    eq("OG84 no line", og_logs(env, "on close"), 0)
    -- A cabinet that had its buttons, whose window is then rebuilt with no button row: its old entry is for another
    -- frame, so it is not noted either.
    local cab2 = W.cabinet()
    W.with_boxes(cab2, 1)
    W.fill(cab2, 1, W.P.wire, 8)
    W.create_gui(cab2)
    W.open(cab2)
    W.tick()
    eq("OG84 the second cabinet's buttons", W.mine(cab2).n, 2)
    og_close(W)
    cab2.GuiFrame = env.new_frame()
    W.open(cab2)
    W.tick()
    W.fill(cab2, 4, W.P.bandage, 3)
    og_close(W)
    eq("OG84 rebuilt without a bar: no plan", plans.n, 0)
    eq("OG84 rebuilt without a bar: no line", og_logs(env, "on close"), 0)
end)

run_test("OG85 Organize on close: a click that fails keeps the note made before, so closing still organizes what "
    .. "changed", function()
    local env, W, M, cab, _, plans = og_close_world()
    W.open(cab)
    W.tick()
    W.fill(cab, 4, W.P.bandage, 3)
    local counted = M.plan
    local fail_once = true
    M.plan = function(...)
        if fail_once then
            fail_once = false
            error("simulated plan failure")
        end
        return counted(...)
    end
    W.mine(cab).organize.OnClicked()
    eq("OG85 the click failed, logged", og_logs(env, "simulated plan failure"), 1)
    eq("OG85 no plan made by it", plans.n, 0)
    og_close(W)
    eq("OG85 organized on close", og_logs(env, "organize on close: 79 items, "), 1)
    eq("OG85 one plan", plans.n, 1)
end)

run_test("OG86 Organize on close: a change of controlled character with the same cabinet selected ends the old one's "
    .. "session without organizing and notes the cabinet for the new one, which organizes it on close", function()
    local env, W, _, cab, _, plans = og_close_world()
    local other = { ID = 2, Removed = false, IsDead = false, SelectedItem = nil,
        CanAccessInventory = function(inv) return inv._denied ~= true end, }
    W.open(cab)
    W.tick()
    -- The old character changes it, then the new one takes over with the cabinet selected.
    W.fill(cab, 4, W.P.bandage, 3)
    other.SelectedItem = cab.Item
    Character.Controlled = other
    W.tick()
    eq("OG86 the switch: nothing for the old one", plans.n, 0)
    W.fill(cab, 8, W.P.bandage, 2)
    other.SelectedItem = nil
    W.tick()
    eq("OG86 the new one closes it: organized on close", og_logs(env, "organize on close: 81 items, "), 1)
    eq("OG86 one plan", plans.n, 1)
    -- Back to the old character, which still has it selected: noted again for it, nothing kept from before.
    Character.Controlled = W.ctl
    W.tick()
    og_close(W)
    eq("OG86 back to the old one, unchanged: no plan", plans.n, 1)
    eq("OG86 one line on close in all", og_logs(env, "on close"), 1)
end)

run_test("OG87 Organize on close reads the contents when the cabinet opens and never per frame: 50 frames with it open "
    .. "read nothing", function()
    local _, W, _, cab, boxes = og_close_world()
    local reads = 0
    for _, comp in ipairs({ cab, boxes[1], boxes[2], }) do
        local real = comp.Inventory.GetItemsAt
        comp.Inventory.GetItemsAt = function(...)
            reads = reads + 1
            return real(...)
        end
    end
    W.open(cab)
    W.tick()
    check("OG87 the opening read", reads > 0, reads)
    reads = 0
    for _ = 1, 50 do W.tick() end
    eq("OG87 50 frames: no read", reads, 0)
end)

-- Sell tab ----------------------------------------------------------------------------------------
-- The window's Sell tab (Lua/sell.lua, tablet.lua): sells sub items to the docked outpost's stores through
-- CargoManager.SellItems on the sub tab, steered by store.lua (store.sell_steered).

-- Checks allocate's result against what it was given: every line listed, each part positive and at that store's
-- price, a line's parts its quantity and never above what was asked, asked = allocated + left out, no store paid
-- beyond its cash, the totals the sum of the parts; a line left short when no store that buys it could still pay for
-- a copy, and never skipping a store paying more that could.
local function sl_check_alloc(label, lines, stores, out)
    local by_id, paid = {}, {}
    for _, s in ipairs(stores) do
        by_id[s.id] = s
        paid[s.id] = 0
    end
    local total, count = 0, 0
    for _, line in ipairs(lines) do
        local r = out.lines[line.key]
        check(label .. ": line " .. line.key .. " listed", r ~= nil)
        if r ~= nil then
            local sum, lowest = 0, nil
            for _, part in ipairs(r.parts) do
                local s = by_id[part.store]
                check(label .. ": a part at its store's price", s ~= nil and s.prices[line.pid] == part.price and part.price > 0)
                check(label .. ": a part sells something", part.qty > 0)
                sum = sum + part.qty
                paid[part.store] = paid[part.store] + part.qty * part.price
                total = total + part.qty * part.price
                lowest = lowest == nil and part.price or math.min(lowest, part.price)
            end
            eq(label .. ": line " .. line.key .. " parts add up", sum, r.qty)
            local asked = math.max(0, math.floor(tonumber(line.qty) or 0))
            check(label .. ": line " .. line.key .. " within its quantity", r.qty <= asked)
            eq(label .. ": line " .. line.key .. " allocated + left out", r.qty + r.short, asked)
            count = count + r.qty
            line.result = r
            line.lowest = lowest
        end
    end
    for _, s in ipairs(stores) do
        check(label .. ": store " .. s.id .. " within its cash", paid[s.id] <= s.balance,
            tostring(paid[s.id]) .. " > " .. tostring(s.balance))
    end
    eq(label .. ": total", out.total, total)
    eq(label .. ": count", out.count, count)
    local listed = 0
    for _, list in pairs(out.by_store) do
        for _, e in ipairs(list) do listed = listed + e.qty * e.price end
    end
    eq(label .. ": by_store = total", listed, total)
    -- Cash only goes down, so a store that could not pay then cannot now.
    for _, line in ipairs(lines) do
        local r = line.result
        if r ~= nil then
            for _, s in ipairs(stores) do
                local price = s.prices[line.pid]
                if type(price) == "number" and price > 0 then
                    local left = s.balance - paid[s.id]
                    if r.short > 0 then
                        check(label .. ": " .. line.key .. " left out only when " .. s.id .. " cannot pay", left < price)
                    end
                    local used = false
                    for _, part in ipairs(r.parts) do
                        if part.store == s.id then used = true end
                    end
                    if not used and line.lowest ~= nil and price > line.lowest then
                        check(label .. ": " .. line.key .. " skipped the better " .. s.id .. " only when it could not pay",
                            left < price)
                    end
                end
            end
        end
    end
end

run_test("SL1 allocate: each line to the store paying most that can still pay, split best price first, what no store "
    .. "can pay left out; never beyond a store's cash or a line's quantity; the total the sum", function()
    local env = new_env({ multiplayer = false, })
    env.load_mod()
    local sell = Quartermaster.sell_tab.sell
    local function S(id, balance, prices) return { id = id, balance = balance, prices = prices, } end
    local function L(key, pid, qty) return { key = key, pid = pid, qty = qty, } end
    local function parts(out, key)
        local s = {}
        for _, p in ipairs(out.lines[key].parts) do s[#s + 1] = p.store .. ":" .. p.qty .. "@" .. p.price end
        return table.concat(s, ",")
    end
    -- One store with the cash.
    local lines, stores = { L("k", "knife", 3), }, { S("a", 1000, { knife = 50, }), }
    local out = sell.allocate(lines, stores)
    sl_check_alloc("SL1 one store", lines, stores, out)
    eq("SL1 one store: all to it", parts(out, "k"), "a:3@50")
    eq("SL1 one store: total", out.total, 150)
    -- Several stores: the best price.
    lines, stores = { L("k", "knife", 3), }, { S("a", 1000, { knife = 50, }), S("b", 1000, { knife = 60, }), }
    out = sell.allocate(lines, stores)
    sl_check_alloc("SL1 best price", lines, stores, out)
    eq("SL1 best price: to b", parts(out, "k"), "b:3@60")
    eq("SL1 best price: only b paid", table.concat(out.store_order, ","), "b")
    -- The best store's cash runs out part way: the rest to the next best.
    lines, stores = { L("k", "knife", 3), }, { S("a", 1000, { knife = 50, }), S("b", 130, { knife = 60, }), }
    out = sell.allocate(lines, stores)
    sl_check_alloc("SL1 split", lines, stores, out)
    eq("SL1 split: best price first", parts(out, "k"), "b:2@60,a:1@50")
    eq("SL1 split: both stores, in their order", table.concat(out.store_order, ","), "a,b")
    eq("SL1 split: total", out.total, 170)
    -- Equal prices: the store listed first.
    lines, stores = { L("k", "knife", 2), }, { S("a", 1000, { knife = 50, }), S("b", 1000, { knife = 50, }), }
    out = sell.allocate(lines, stores)
    sl_check_alloc("SL1 equal", lines, stores, out)
    eq("SL1 equal prices: the first store", parts(out, "k"), "a:2@50")
    -- A store with no price for the item (none, or 0) never gets it, however rich.
    lines, stores = { L("k", "knife", 2), }, { S("a", 100, { knife = 50, }), S("b", 99999, {}), S("c", 99999, { knife = 0, }), }
    out = sell.allocate(lines, stores)
    sl_check_alloc("SL1 no price", lines, stores, out)
    eq("SL1 no price: only the store with one", parts(out, "k"), "a:2@50")
    -- No store can pay: left out, marked, nothing paid.
    lines, stores = { L("k", "knife", 3), }, { S("a", 49, { knife = 50, }), S("b", 99999, {}), }
    out = sell.allocate(lines, stores)
    sl_check_alloc("SL1 nobody", lines, stores, out)
    eq("SL1 nobody can pay: left out", out.lines.k.short, 3)
    eq("SL1 nobody can pay: nothing", out.total .. "/" .. out.count .. "/" .. #out.store_order, "0/0/0")
    -- Lines take the cash in order: the second line finds b's cash gone and goes to a.
    lines = { L("k", "knife", 2), L("r", "revolver", 1), }
    stores = { S("a", 1000, { knife = 50, revolver = 20, }), S("b", 130, { knife = 60, revolver = 25, }), }
    out = sell.allocate(lines, stores)
    sl_check_alloc("SL1 lines compete", lines, stores, out)
    eq("SL1 lines compete: the first line", parts(out, "k"), "b:2@60")
    eq("SL1 lines compete: the second, b's 10 left", parts(out, "r"), "a:1@20")
    -- Nothing asked, or less than nothing.
    lines, stores = { L("z", "knife", 0), L("n", "knife", -2), }, { S("a", 1000, { knife = 50, }), }
    out = sell.allocate(lines, stores)
    sl_check_alloc("SL1 zero", lines, stores, out)
    eq("SL1 nothing asked: nothing sold", out.count, 0)
    -- More in the cart than the sub has: clamp_lines cuts it to the sellable count, and drops a line with none.
    local order = { { key = "k0", pid = "knife", variant = 0, }, { key = "k3", pid = "knife", variant = 3, },
        { key = "r0", pid = "revolver", variant = 0, }, { key = "w0", pid = "wire", variant = 0, }, }
    local clamped = sell.clamp_lines(order, { k0 = 9, k3 = 1, r0 = 2, w0 = 4, }, { knife = { [0] = 2, [3] = 1, }, revolver = {}, })
    local got = {}
    for _, l in ipairs(clamped) do got[#got + 1] = l.key .. "=" .. l.qty end
    eq("SL1 clamp_lines: to the sellable count, lines with none dropped", table.concat(got, ","), "k0=2,k3=1")
    -- Many cases: random stores, cash, prices (some missing) and lines.
    -- Park-Miller: exact in doubles (MoonSharp) and integers alike.
    local seed = 12345
    local function rnd(n)
        seed = (seed * 16807) % 2147483647
        return seed % n
    end
    for case = 1, 150 do
        local n_stores, n_lines = 1 + rnd(4), 1 + rnd(5)
        stores = {}
        for i = 1, n_stores do
            local prices = {}
            for _, pid in ipairs({ "p1", "p2", "p3", }) do
                local roll = rnd(6)
                if roll == 0 then prices[pid] = nil elseif roll == 1 then prices[pid] = 0 else prices[pid] = 1 + rnd(40) end
            end
            stores[i] = S("s" .. i, rnd(400), prices)
        end
        lines = {}
        for i = 1, n_lines do lines[i] = L("l" .. i, "p" .. (1 + rnd(3)), rnd(12) - 1) end
        sl_check_alloc("SL1 case " .. case, lines, stores, sell.allocate(lines, stores))
    end
end)

run_test("SL2 a store's part: each variant clamped to the copies found just before, the total to the store's cash at "
    .. "its price, the last variants in pick order dropped first; one entry per item type", function()
    local env = new_env({ multiplayer = false, })
    env.load_mod()
    local sell = Quartermaster.sell_tab.sell
    local entries = { { key = "k0", pid = "knife", qty = 2, }, { key = "k3", pid = "knife", qty = 2, },
        { key = "r1", pid = "revolver", qty = 1, }, }
    local variants = { k0 = 0, k3 = 3, r1 = 1, }
    local parts, kept = sell.store_part(entries, variants, { knife = { [0] = 5, [3] = 1, }, revolver = { [1] = 1, }, },
        { knife = 50, revolver = 100, }, 10000)
    eq("SL2 one entry per type, in order", table.concat(kept, ","), "knife,revolver")
    eq("SL2 knife: 2 Normal + the 1 Masterwork found", parts.knife.qty .. ":" .. tostring(parts.knife.choice[0]) .. ":"
        .. tostring(parts.knife.choice[3]), "3:2:1")
    eq("SL2 revolver", parts.revolver.qty, 1)
    -- Cash for 2 knives and no revolver: the Masterwork knife (last in pick order) dropped; the revolver left out.
    parts, kept = sell.store_part(entries, variants, { knife = { [0] = 5, [3] = 5, }, revolver = { [1] = 1, }, },
        { knife = 50, revolver = 100, }, 149)
    eq("SL2 cash: the knives first", table.concat(kept, ","), "knife")
    eq("SL2 cash: two knives, the Normal ones", parts.knife.qty .. ":" .. tostring(parts.knife.choice[0]) .. ":"
        .. tostring(parts.knife.choice[3]), "2:2:nil")
    eq("SL2 cash: no revolver", parts.revolver, nil)
    -- No price, or no copies: nothing.
    parts, kept = sell.store_part(entries, variants, {}, { knife = 50, }, 10000)
    eq("SL2 no copies found: nothing", #kept .. ":" .. tostring(next(parts)), "0:nil")
    parts, kept = sell.store_part(entries, variants, { knife = { [0] = 5, }, }, {}, 10000)
    eq("SL2 no price: nothing", #kept .. ":" .. tostring(next(parts)), "0:nil")
end)

-- A Sell world: the mockup ship's held tablet window (qm_world) in a campaign at a friendly outpost with one store,
-- merchantcity ("City store", balance), whose sellable sub items are W.sub: only those a test adds with W.sellable
-- (CargoManager.GetSellableItemsFromSub's list, the SellItems mirror's source). Revolvers sell for 120, knives 50, wire 10.
local function sl_world(env, opts)
    opts = opts or {}
    local sub = {}
    local info = env.new_store_info("merchantcity", opts.balance or 10000)
    info.DisplayName = RawLString("City store")
    local w = env.new_world(info, {}, sub)
    local W = qm_world(env)
    Game.GameSession.Campaign = w.campaign
    w.campaign.ShowCampaignUI = false
    env.level.IsLoadedFriendlyOutpost = opts.outpost ~= false
    W.P.revolver._price, W.P.knife._price, W.P.wire._price = 120, 50, 10
    W.w, W.info, W.sub = w, info, sub
    -- Docking: the level's outposts (Level.Loaded.StartOutpost and EndOutpost, Level.cs:488-490) and the subs each sub
    -- is docked to (_docked, Submarine.DockedTo, Submarine.cs:180); GetConnectedSubs gives the sub and every sub docked
    -- to it, directly or through others (Submarine.cs:1436-1458). Docked to the start outpost unless opts.docked is
    -- false. W.dock(a, b) and W.undock(a, b) change it.
    local function connected_subs(s)
        return function()
            local set, list = {}, {}
            local function walk(x)
                if set[x] then return end
                set[x] = true
                list[#list + 1] = x
                for _, d in ipairs(x._docked) do walk(d) end
            end
            walk(s)
            return make_iter(list)
        end
    end
    local main = Submarine.MainSub
    main.ID = 1
    main._docked = {}
    main.GetConnectedSubs = connected_subs(main)
    local function new_sub(id)
        local s = { _clr_type = "Barotrauma.Submarine", ID = id, _docked = {}, }
        s.GetConnectedSubs = connected_subs(s)
        return s
    end
    W.new_sub = new_sub
    W.outpost = new_sub(900)
    env.level.Loaded = { _clr_type = "Barotrauma.Level", StartOutpost = W.outpost, EndOutpost = nil, }
    function W.dock(a, b)
        a._docked[#a._docked + 1] = b
        b._docked[#b._docked + 1] = a
    end
    function W.undock(a, b)
        for _, pair in ipairs({ { a, b, }, { b, a, }, }) do
            local list = pair[1]._docked
            for i = #list, 1, -1 do
                if list[i] == pair[2] then table.remove(list, i) end
            end
        end
    end
    if opts.docked ~= false then W.dock(main, W.outpost) end
    function W.sellable(p, q, extra)
        local it = W.item(p, { { _clr_type = QM_COMP .. "Holdable", _clr_bases = { [QM_COMP .. "Pickable"] = true, }, }, },
            { quality = q or 0, hull = W.hulls.cargo, })
        for k, v in pairs(extra or {}) do it[k] = v end
        sub[#sub + 1] = it
        return it
    end
    -- GetSellableItemsFromSub calls, the game's own included, and the seconds spent in the mirror (C# in the game).
    W.reads, W.read_clock = 0, 0
    local real = w.cm_raw.GetSellableItemsFromSub
    w.cm_raw.GetSellableItemsFromSub = function()
        W.reads = W.reads + 1
        local t0 = os.clock()
        local list = real()
        W.read_clock = W.read_clock + (os.clock() - t0)
        return list
    end
    -- SellItems calls: { store, tab, items = "pid:qty,..." }.
    W.sales = {}
    local real_sell = w.cm_raw.SellItems
    w.cm_raw.SellItems = function(sid, list, mode)
        local s = {}
        for _, pi in ipairs(list) do s[#s + 1] = tostring(pi.ItemPrefabIdentifier) .. ":" .. tostring(pi.Quantity) end
        W.sales[#W.sales + 1] = { store = tostring(sid), tab = mode, items = table.concat(s, ","), }
        if W.fail_sell then error("simulated SellItems failure") end
        return real_sell(sid, list, mode)
    end
    return W
end

local function sl_view(W)
    return Quartermaster.tablet.get_views()[W.tablet.ID]
end

-- Frames until the Sell read in progress has ended and the Sell list is drawn (or the tab is not shown).
local function sl_settle(env, view)
    local n = 0
    repeat
        qm_frame(env)
        n = n + 1
        assert(n < 500, "the Sell read never ended")
        local s = Quartermaster.sell_tab.get_sell()
    until not s.reading and (view == nil or view.tab ~= "sell" or (s.result ~= nil and not view.sell.dirty))
    return n
end

-- Opens the Sell tab of view (its header button) and waits for its list.
local function sl_open(env, view)
    view.tab_buttons.sell.OnClicked()
    return sl_settle(env, view)
end

local function sl_key(pid, v) return pid .. "\1" .. tostring(v) end

local function sl_line(view, pid, v)
    return qm_find(view.sell.list.Content, "qm_sell_line:" .. sl_key(pid, v))
end

-- A line's texts: label, sellable, price, store, quantity, total ("|"-joined); the whole text of a cut one.
local function sl_line_text(view, pid, v)
    local line = sl_line(view, pid, v)
    if line == nil then return nil end
    local out = {}
    for _, f in ipairs({ "qm_sell_label", "qm_sell_avail", "qm_sell_price", "qm_sell_store", "qm_sell_qty", "qm_sell_total", }) do
        out[#out + 1] = qm_block_text(line.FindChild(f, false), true)
    end
    return table.concat(out, "|")
end

local function sl_click(view, pid, v, button)
    sl_line(view, pid, v).FindChild(button, false).OnClicked()
end

-- What the Sell list shows, in order: "h:pid" for an item type's row, "pid/variant" for its lines.
local function sl_list(view)
    local out = {}
    for _, c in ipairs(view.sell.list.Content._children) do
        local ud = tostring(c.UserData)
        local head = ud:match("^qm_sell_head:(.*)$")
        local key = ud:match("^qm_sell_line:(.*)$")
        if head ~= nil then
            out[#out + 1] = "h:" .. head
        elseif key ~= nil then
            out[#out + 1] = key:gsub("\1", "/")
        else
            out[#out + 1] = ud
        end
    end
    return table.concat(out, ",")
end

local function sl_footer(view)
    return qm_block_text(view.sell.cart_block, false)
end

run_test("SL3 the Sell tab (A): a third tab on both frames and in the hotkey's window; live only in a campaign at a "
    .. "friendly outpost with a store, else greyed with why; SellFromWindow off: no tab and nothing read", function()
    local env = new_env({ multiplayer = false, })
    env.load_mod()
    local tablet = Quartermaster.tablet
    local W = sl_world(env, { outpost = false, })
    W.sellable(W.P.knife, 0)
    local mm = qm_finder_tablet(env, W, W.tablet)
    qm_think(env)
    local view = sl_view(W)
    local button = view.tab_buttons.sell
    check("SL3 a Sell button in the header", button ~= nil and button.UserData == "qm_tab:sell")
    eq("SL3 its text", button.Text.Value, "Sell")
    local group = qm_finder_group(mm)
    local finder_sell = group ~= nil and group.FindChild("qm_tab:sell", false) or nil
    check("SL3 and on the finder's frame", finder_sell ~= nil)
    eq("SL3 not at an outpost: shown, greyed", tostring(button.Visible) .. "/" .. tostring(button.Enabled), "true/false")
    eq("SL3 why", button.ToolTip.SanitizedValue,
        "Selling works only while the sub is docked at a friendly outpost with a store.")
    eq("SL3 the finder's button too", tostring(finder_sell.Visible) .. "/" .. tostring(finder_sell.Enabled), "true/false")
    eq("SL3 greyed: nothing read", W.reads, 0)
    -- A click on the greyed button shows nothing.
    button.OnClicked()
    eq("SL3 greyed: stays on the Manifest", view.tab, "manifest")
    -- At the outpost: live (the state is checked at most every SELL_STATUS_INTERVAL).
    env.level.IsLoadedFriendlyOutpost = true
    env.now = env.now + Quartermaster.sell_tab.SELL_STATUS_INTERVAL
    qm_frame(env)
    eq("SL3 at the outpost: live", tostring(button.Enabled) .. "/" .. tostring(finder_sell.Enabled), "true/true")
    eq("SL3 its tooltip", button.ToolTip.SanitizedValue, "Sell items from the sub to this outpost's stores.")
    eq("SL3 live, not shown: still nothing read", W.reads, 0)
    sl_open(env, view)
    eq("SL3 shown", view.tab, "sell")
    eq("SL3 the list in place of the Manifest's", tostring(view.list.Visible) .. "/" .. tostring(view.sell.panel.Visible),
        "false/true")
    eq("SL3 its button selected", tostring(button.Selected) .. "/" .. tostring(view.tab_buttons.manifest.Selected),
        "true/false")
    -- No store: greyed and back to the Manifest.
    local stores = env.location.Stores
    env.location.Stores = {}
    env.now = env.now + Quartermaster.sell_tab.SELL_STATUS_INTERVAL
    qm_frame(env)
    eq("SL3 no store: back to the Manifest", view.tab, "manifest")
    eq("SL3 no store: greyed", button.Enabled, false)
    env.location.Stores = stores
    -- Not a campaign.
    Game.GameSession.Campaign = nil
    env.now = env.now + Quartermaster.sell_tab.SELL_STATUS_INTERVAL
    qm_frame(env)
    eq("SL3 no campaign: why", button.ToolTip.SanitizedValue, "Selling works only in a campaign.")
    Game.GameSession.Campaign = W.w.campaign
    -- SellFromWindow off: the tab is gone from both frames and nothing is read or asked.
    env.settings.SellFromWindow.Value = false
    local reads, asks = W.reads, W.info.price_asks
    for _ = 1, 5 do
        env.now = env.now + 1
        qm_frame(env)
    end
    eq("SL3 off: hidden and out of the row", tostring(button.Visible) .. "/" .. tostring(button.IgnoreLayoutGroups), "false/true")
    eq("SL3 off: on the finder's frame too", finder_sell.Visible, false)
    eq("SL3 off: nothing read or priced", (W.reads - reads) .. "/" .. (W.info.price_asks - asks), "0/0")
    eq("SL3 off: state", Quartermaster.sell_tab.get_sell().state, "off")
    env.settings.SellFromWindow.Value = true
    env.now = env.now + 1
    qm_frame(env)
    eq("SL3 on again: back", tostring(button.Visible) .. "/" .. tostring(button.Enabled), "true/true")
    -- The hotkey's window has it too.
    W.put_away(W.captain)
    qm_frame(env)
    qm_press(env)
    qm_frame(env)
    local hv = tablet.get_hotkey_view()
    check("SL3 the hotkey's window has a Sell tab", hv ~= nil and hv.tab_buttons.sell ~= nil)
    eq("SL3 live there too", hv.tab_buttons.sell.Enabled, true)
    sl_open(env, hv)
    eq("SL3 the hotkey's window shows it", hv.tab, "sell")
    eq("SL3 its list", sl_list(hv), "h:divingknife,divingknife/0")
end)

run_test("SL4 the Sell list (B): one row per item type the game would sell, one line per quality (and gene state), each "
    .. "with how many, the price each, the store, the picker and the total; the search box and the categories", function()
    local env = new_env({ multiplayer = false, })
    env.localized_table["entityname.taintedgeneticmaterial"] = "Tainted [geneticmaterialname]"
    env.load_mod()
    local W = sl_world(env)
    qm_genes(env, W)
    W.sellable(W.P.knife, 0)
    W.sellable(W.P.knife, 0)
    W.sellable(W.P.knife, 3)
    W.sellable(W.P.revolver, 1)
    W.sellable(W.P.wire, 0)
    -- Not offered: what the game would not sell (selling disallowed, broken).
    W.sellable(W.P.revolver, 2, { DisallowSelling = true, })
    W.sellable(W.P.revolver, 3, { ConditionPercentage = 10, })
    -- Genes: a clean one and a tainted one, sold alone.
    W.sub[#W.sub + 1] = W.gene(W.G.husk, false, { hull = W.hulls.cargo, })
    W.sub[#W.sub + 1] = W.gene(W.G.husk, true, { hull = W.hulls.cargo, })
    qm_think(env)
    local view = sl_view(W)
    sl_open(env, view)
    eq("SL4 rows and lines: by name, lines in pick order (the store's: tainted genes first), genes by state",
        sl_list(view), "h:divingknife,divingknife/0,divingknife/3,h:geneticmaterialhusk,geneticmaterialhusk/tainted,"
        .. "geneticmaterialhusk/clean,h:revolver,revolver/1,h:wire,wire/0")
    -- The same split as the store's own lines: store.item_record's variants.
    local record = Quartermaster.store.item_record(W.sub[1])
    eq("SL4 the store's variant", record.variant, 0)
    local head = qm_find(view.sell.list.Content, "qm_sell_head:divingknife")
    eq("SL4 a row: name and sellable", qm_block_text(head.FindChild("qm_sell_name", false), true) .. "|"
        .. qm_block_text(head.FindChild("qm_sell_count", false), true), "Diving Knife|3 sellable")
    eq("SL4 a line: label, sellable, price, store, in the cart, total", sl_line_text(view, "divingknife", 0),
        "Normal|2|50 mk|City store|0|0 mk")
    eq("SL4 the Masterwork line", sl_line_text(view, "divingknife", 3), "Masterwork|1|50 mk|City store|0|0 mk")
    eq("SL4 a gene line's label", sl_line_text(view, "geneticmaterialhusk", "tainted"):match("^[^|]*"), "Tainted")
    -- The picker: more, all, less, none; never beyond the sellable count.
    sl_click(view, "divingknife", 0, "qm_sell_more")
    sl_settle(env, view)
    eq("SL4 more", sl_line_text(view, "divingknife", 0), "Normal|2|50 mk|City store|1|50 mk")
    sl_click(view, "divingknife", 0, "qm_sell_all")
    sl_click(view, "divingknife", 0, "qm_sell_more")
    sl_settle(env, view)
    eq("SL4 all, and more stops there", sl_line_text(view, "divingknife", 0), "Normal|2|50 mk|City store|2|100 mk")
    eq("SL4 more greyed at the count", sl_line(view, "divingknife", 0).FindChild("qm_sell_more", false).Enabled, false)
    sl_click(view, "divingknife", 0, "qm_sell_less")
    sl_click(view, "revolver", 1, "qm_sell_all")
    sl_settle(env, view)
    eq("SL4 less", sl_line_text(view, "divingknife", 0), "Normal|2|50 mk|City store|1|50 mk")
    eq("SL4 the footer: the cart's count and total", sl_footer(view), "Cart: 2 items, 170 mk")
    eq("SL4 Confirm live", view.sell.confirm.Enabled, true)
    sl_click(view, "revolver", 1, "qm_sell_none")
    sl_settle(env, view)
    eq("SL4 none", sl_footer(view), "Cart: 1 items, 50 mk")
    view.sell.clear.OnClicked()
    sl_settle(env, view)
    eq("SL4 Clear empties the cart", sl_footer(view), "Cart: 0 items, 0 mk")
    eq("SL4 Confirm greyed on an empty cart", view.sell.confirm.Enabled, false)
    -- The search box and the category buttons serve the Sell list.
    view.search.Text = "kni"
    sl_settle(env, view)
    eq("SL4 search", sl_list(view), "h:divingknife,divingknife/0,divingknife/3")
    view.search.Text = ""
    qm_click_cat(env, view, "Electrical")
    sl_settle(env, view)
    eq("SL4 category", sl_list(view), "h:wire,wire/0")
    eq("SL4 a category with nothing to sell is greyed", qm_cat(view, "Medical").Enabled, false)
    qm_click_cat(env, view, "Electrical")
    sl_settle(env, view)
    -- Nothing aboard to sell.
    for i = #W.sub, 1, -1 do W.sub[i] = nil end
    env.now = env.now + Quartermaster.sell_tab.sell.READ_INTERVAL
    sl_settle(env, view)
    eq("SL4 nothing to sell", sl_list(view), "qm_sell_empty")
end)

run_test("SL5 stores (C): each line priced by the game per store, sold to the store paying most that can pay, split "
    .. "when its cash runs out, what no store can pay marked left out; a store without a price never buys", function()
    local env = new_env({ multiplayer = false, })
    env.load_mod()
    local W = sl_world(env, { balance = 130, })
    local armory = env.new_store_info("merchantarmory", 1000)
    armory.DisplayName = RawLString("Armory")
    armory._prices = { divingknife = 40, revolver = 0, }
    env.add_store(armory)
    W.info._prices = { divingknife = 60, }
    for _ = 1, 4 do W.sellable(W.P.knife, 0) end
    W.sellable(W.P.revolver, 0)
    W.sellable(W.P.revolver, 0)
    qm_think(env)
    local view = sl_view(W)
    sl_open(env, view)
    eq("SL5 the best price shown, its store", sl_line_text(view, "divingknife", 0), "Normal|4|60 mk|City store|0|0 mk")
    sl_click(view, "divingknife", 0, "qm_sell_all")
    sl_settle(env, view)
    eq("SL5 split: the city's 130 pays 2, the armory the rest", sl_line_text(view, "divingknife", 0),
        "Normal|4|60 mk|City store + Armory|4|200 mk")
    sl_click(view, "revolver", 0, "qm_sell_all")
    sl_settle(env, view)
    eq("SL5 left out: the armory has no price for revolvers, the city's cash is gone",
        sl_line_text(view, "revolver", 0), "Normal|2|120 mk|2 left out: no store can pay|2|0 mk")
    eq("SL5 the cart counts only what sells", sl_footer(view), "Cart: 4 items, 200 mk")
    -- Confirm: one SellItems call per store, on the sub tab; no store paid beyond its cash.
    view.sell.confirm.OnClicked()
    local box = env.message_boxes[#env.message_boxes]
    eq("SL5 one question naming the count and the total", box.text.SanitizedValue, "Sell 4 items for 200 mk?")
    eq("SL5 the game's Yes and No", table.concat(box.buttons, "/"), "Yes/No")
    box.Buttons[1].OnClicked()
    local calls = {}
    for _, s in ipairs(W.sales) do calls[#calls + 1] = s.store .. "=" .. s.items .. "@" .. tostring(s.tab) end
    table.sort(calls)
    eq("SL5 per store, the sub tab", table.concat(calls, ";"), "merchantarmory=divingknife:2@2;merchantcity=divingknife:2@2")
    eq("SL5 the city paid within its cash", W.info.Balance, 10)
    eq("SL5 the armory", armory.Balance, 920)
    eq("SL5 the money", W.w.campaign.BankBalance, 200)
    eq("SL5 the box closed", box.Closed, true)
end)

-- SL5's stores and cart (4 knives: 2 to the city at 60, 2 to the armory at 40; 2 revolvers left out), the yes/no box
-- open on it; extra knives to add first. Returns env, W, armory, view, box, knives, revolvers.
local function sl_quoted(extra_knives, armory_balance, opts)
    local env = new_env({ multiplayer = opts ~= nil and opts.multiplayer or false, })
    env.load_mod()
    local W = sl_world(env, { balance = 130, })
    if env.is_mp then Game.ServerSettings = { AllowRemoteCampaignInteractions = true, } end
    local armory = env.new_store_info("merchantarmory", armory_balance or 1000)
    armory.DisplayName = RawLString("Armory")
    armory._prices = { divingknife = 40, revolver = 0, }
    env.add_store(armory)
    W.info._prices = { divingknife = 60, }
    local knives, revolvers = {}, {}
    for i = 1, 4 + (extra_knives or 0) do knives[i] = W.sellable(W.P.knife, 0) end
    revolvers[1] = W.sellable(W.P.revolver, 0)
    revolvers[2] = W.sellable(W.P.revolver, 0)
    qm_think(env)
    local view = sl_view(W)
    sl_open(env, view)
    sl_click(view, "divingknife", 0, "qm_sell_all")
    sl_click(view, "revolver", 0, "qm_sell_all")
    sl_settle(env, view)
    view.sell.confirm.OnClicked()
    return env, W, armory, view, env.message_boxes[#env.message_boxes], knives, revolvers
end

-- How many of a list of items were sold (removed).
local function sl_removed(items)
    local n = 0
    for _, it in ipairs(items) do
        if it.Removed then n = n + 1 end
    end
    return n
end

run_test("SL56 Yes sells what the box quoted: a line it left out is not sold and stays in the cart; a better offer at Yes "
    .. "sells the same copies; a worse one (less cash, a lower price) sells nothing, keeps the cart and says so", function()
    -- The reviewer's case: the city's cash raised between the box and Yes, no read between. The 4 knives quoted sell,
    -- the 2 revolvers the quote left out do not, and stay in the cart.
    local env, W, _, _, box, knives, revolvers = sl_quoted()
    eq("SL56 the quote", box.text.SanitizedValue, "Sell 4 items for 200 mk?")
    W.info.Balance = 1000
    box.Buttons[1].OnClicked()
    eq("SL56 cash raised: the 4 knives sold, no revolver", sl_removed(knives) .. "/" .. sl_removed(revolvers), "4/0")
    -- The sale itself spreads the copies over the stores' cash at Yes (sell.sell), so the city now pays for all 4.
    eq("SL56 cash raised: said", env.messages[#env.messages].text, "Sold 4 items for 240 mk.")
    eq("SL56 cash raised: the revolvers stay in the cart, the knives left it", tostring(Quartermaster.sell_tab.get_sell().cart[
        sl_key("revolver", 0)]) .. "/" .. tostring(Quartermaster.sell_tab.get_sell().cart[sl_key("divingknife", 0)]), "2/nil")
    -- Raised and read again before Yes: the same copies, for more.
    env, W, _, _, box, knives, revolvers = sl_quoted()
    W.info.Balance = 1000
    env.now = env.now + Quartermaster.sell_tab.sell.READ_INTERVAL + 0.1
    sl_settle(env, sl_view(W))
    box.Buttons[1].OnClicked()
    eq("SL56 a better offer read: the same copies sold", sl_removed(knives) .. "/" .. sl_removed(revolvers), "4/0")
    eq("SL56 a better offer read: for more", env.messages[#env.messages].text, "Sold 4 items for 240 mk.")
    -- Worse, read before Yes: nothing sold, the cart kept, the new text.
    local function worse(change)
        local e, w, armory, _, b, kn, rv = sl_quoted()
        change(w, armory)
        e.now = e.now + Quartermaster.sell_tab.sell.READ_INTERVAL + 0.1
        sl_settle(e, sl_view(w))
        b.Buttons[1].OnClicked()
        local cart = Quartermaster.sell_tab.get_sell().cart
        return #w.sales .. "/" .. sl_removed(kn) .. "/" .. sl_removed(rv) .. "|" .. tostring(cart[sl_key("divingknife", 0)])
            .. "/" .. tostring(cart[sl_key("revolver", 0)]) .. "|" .. tostring(b.Closed) .. "|" .. e.messages[#e.messages].text
    end
    local offer = "The offer changed, so nothing was sold. Click Sell again."
    eq("SL56 the city's cash lowered", worse(function(w) w.info.Balance = 0 end), "0/0/0|4/2|true|" .. offer)
    eq("SL56 the armory's price dropped", worse(function(_, armory) armory._prices.divingknife = 20 end),
        "0/0/0|4/2|true|" .. offer)
    -- A line partly left out: 5 knives, the armory's cash pays 2, so 4 are quoted; Yes sells those 4 and 1 stays.
    _, _, _, _, box, knives = sl_quoted(1, 80)
    eq("SL56 partly left out: the quote", box.text.SanitizedValue, "Sell 4 items for 200 mk?")
    box.Buttons[1].OnClicked()
    eq("SL56 partly left out: 4 sold", sl_removed(knives), 4)
    eq("SL56 partly left out: 1 stays in the cart", Quartermaster.sell_tab.get_sell().cart[sl_key("divingknife", 0)], 1)
end)

run_test("SL57 the Sell switch off, or selling turned off by an error, stops a pending sale: the box closes the next "
    .. "frame, with the window shown or not, and Yes sells nothing even with no frame between", function()
    local function case(off, frame, window_closed)
        local env, W, _, view, box, knives, revolvers = sl_quoted()
        if window_closed then
            qm_find(view.root, "qm_close").OnClicked()
            qm_frame(env)
            eq("SL57 the window closed, the box still open", tostring(view.closed) .. "/" .. tostring(box.Closed), "true/false")
        end
        off(env)
        if frame then qm_frame(env) end
        local closed = box.Closed
        box.Buttons[1].OnClicked()
        return #W.sales .. "/" .. sl_removed(knives) .. "/" .. sl_removed(revolvers) .. "/" .. W.w.campaign.BankBalance
            .. "|" .. tostring(closed)
    end
    local switch_off = function(env) env.settings.SellFromWindow.Value = false end
    eq("SL57 switch off, a frame: the box closed, nothing sold", case(switch_off, true), "0/0/0/0|true")
    eq("SL57 switch off, no frame: nothing sold", case(switch_off, false), "0/0/0/0|false")
    eq("SL57 selling turned off by an error, a frame: the box closed, nothing sold",
        case(function() Quartermaster.sell_tab.sell.disable() end, true), "0/0/0/0|true")
    eq("SL57 selling turned off by an error, no frame: nothing sold",
        case(function() Quartermaster.sell_tab.sell.disable() end, false), "0/0/0/0|false")
    eq("SL57 no window shown, switch off, a frame: the box closed, nothing sold", case(switch_off, true, true),
        "0/0/0/0|true")
    eq("SL57 no window shown, selling turned off, a frame: the box closed",
        case(function() Quartermaster.sell_tab.sell.disable() end, true, true), "0/0/0/0|true")
end)

run_test("SL58 the offer is checked at Yes against the stores as they are then (no read between): less cash, or a lower "
    .. "price too, or a copy gone sells nothing and keeps the cart; more pays more; in multiplayer a refused offer sends "
    .. "nothing", function()
    local offer = "The offer changed, so nothing was sold. Click Sell again."
    local function yes(change, opts)
        local env, W, armory, _, box, knives, revolvers = sl_quoted(nil, nil, opts)
        local sends = 0
        local real_send = env.send_campaign_state
        env.send_campaign_state = function(...)
            sends = sends + 1
            return real_send(...)
        end
        change(W, armory, knives)
        box.Buttons[1].OnClicked()
        env.send_campaign_state = real_send
        local cart = Quartermaster.sell_tab.get_sell().cart
        return #W.sales .. "/" .. sl_removed(knives) .. "/" .. sl_removed(revolvers) .. "|" .. tostring(cart[sl_key(
            "divingknife", 0)]) .. "/" .. tostring(cart[sl_key("revolver", 0)]) .. "|" .. env.messages[#env.messages].text
            .. "|" .. tostring(Quartermaster.sell_tab.sell.is_available()), sends
    end
    -- The second review's repros: the city's cash to 0 (the armory pays 40 each: 160 for the 200 quoted); and the
    -- armory's price to 10 as well (40).
    eq("SL58 the city's cash to 0", (yes(function(W) W.info.Balance = 0 end)), "0/0/0|4/2|" .. offer .. "|true")
    eq("SL58 and the armory's price to 10", (yes(function(W, armory)
        W.info.Balance = 0
        armory._prices.divingknife = 10
    end)), "0/0/0|4/2|" .. offer .. "|true")
    -- Better: the city pays for all 4 at 60.
    eq("SL58 the city's cash raised: sold for more", (yes(function(W) W.info.Balance = 1000 end)),
        "1/4/0|nil/2|Sold 4 items for 240 mk.|true")
    -- A copy gone (the 1 removed below) and the armory's price up to 100: the armory would pay 300 for the 3 left, more
    -- than the 200 quoted, but for 3 copies of the 4 quoted: nothing sold.
    eq("SL58 a copy gone, more money: nothing sold", (yes(function(_, armory, knives)
        knives[4].Removed = true
        armory._prices.divingknife = 100
    end)), "0/1/0|4/2|" .. offer .. "|true")
    -- Multiplayer: refused, nothing sent and no SellItems.
    local got, sends = yes(function(W) W.info.Balance = 0 end, { multiplayer = true, })
    eq("SL58 multiplayer refused: nothing sold, nothing sent", got .. "|" .. sends, "0/0/0|4/2|" .. offer .. "|true|0")
end)

run_test("SL6 the sale (D): the chosen copies sold; the store screen's choices as they were; read again, what sold left "
    .. "the cart, a message; a quick sell clamped to the copies sellable just before and to the store's cash", function()
    local env = new_env({ multiplayer = false, })
    env.load_mod()
    local W = sl_world(env)
    local n1 = W.sellable(W.P.knife, 0)
    local n2 = W.sellable(W.P.knife, 0)
    local m1 = W.sellable(W.P.knife, 3)
    local g1 = W.sellable(W.P.knife, 1)
    local r1 = W.sellable(W.P.revolver, 0)
    local r2 = W.sellable(W.P.revolver, 0)
    -- The store screen's own choice for knives on the sub tab.
    local st = Quartermaster.store.get_state()
    Quartermaster.core.set_choice(st, "sell_sub", "merchantcity", "divingknife", { [1] = 1, })
    qm_think(env)
    local view = sl_view(W)
    sl_open(env, view)
    sl_click(view, "divingknife", 3, "qm_sell_all")
    sl_click(view, "divingknife", 0, "qm_sell_more")
    sl_click(view, "revolver", 0, "qm_sell_all")
    sl_settle(env, view)
    view.sell.confirm.OnClicked()
    env.message_boxes[#env.message_boxes].Buttons[1].OnClicked()
    eq("SL6 one call: the 2 knives and the 2 revolvers", #W.sales, 1)
    eq("SL6 the Masterwork and a Normal knife sold, not the Good one", tostring(m1.Removed) .. "/"
        .. tostring(n1.Removed or n2.Removed) .. "/" .. tostring(g1.Removed), "true/true/false")
    eq("SL6 the revolvers sold", tostring(r1.Removed) .. "/" .. tostring(r2.Removed), "true/true")
    eq("SL6 the store paid", W.info.Balance, 10000 - 100 - 240)
    eq("SL6 the store screen's choices as they were",
        tostring(Quartermaster.core.get_choices_for_tab_store(st, "sell_sub", "merchantcity").divingknife[1]), "1")
    eq("SL6 what sold left the cart", next(Quartermaster.sell_tab.get_sell().cart), nil)
    eq("SL6 a message: what was sold and for how much", env.messages[#env.messages].text, "Sold 4 items for 340 mk.")
    local reads = W.reads
    qm_frame(env)
    eq("SL6 read again at once", W.reads, reads + 1)
    sl_settle(env, view)
    eq("SL6 the list after", sl_list(view), "h:divingknife,divingknife/0,divingknife/1")
    -- A store-screen sale afterwards still follows the store screen's choice (the Good knife).
    W.w.modify_crate(W.w.cm_raw._sub_crate, "merchantcity", W.P.knife, 1)
    W.w.store_raw.SellItems(env.StoreTab.SellSub)
    eq("SL6 the store screen's sale: its own choice", g1.Removed, true)
    -- Quick sell (no quote): between the read and the click one of 3 revolvers goes and the store's cash drops to pay
    -- for 1; Sell all asks 3, the sale is clamped to the 2 found and then to the cash: 1 sold.
    env = new_env({ multiplayer = false, })
    env.load_mod()
    W = sl_world(env)
    W.sellable(W.P.revolver, 0)
    W.sellable(W.P.revolver, 0)
    local r3 = W.sellable(W.P.revolver, 0)
    env.settings.QuickSell.Value = true
    qm_think(env)
    view = sl_view(W)
    sl_open(env, view)
    sl_settle(env, view)
    r3.Removed = true
    W.info.Balance = 170
    sl_line(view, "revolver", 0).FindChild("qm_sell_every", false).OnClicked()
    eq("SL6 quick sell: one call, clamped to the copies and the cash", #W.sales .. ":" .. W.sales[1].items, "1:revolver:1")
    eq("SL6 quick sell: the store paid what it could", W.info.Balance, 50)
    eq("SL6 quick sell: said", env.messages[#env.messages].text, "Sold 1 items for 120 mk.")
end)


run_test("SL7 multiplayer (D, F): the campaign state sent at once after each store's sale; the message says the server "
    .. "confirms it; a sale the server rejects shows its copies again once the server says so", function()
    local env = new_env({ multiplayer = true, })
    env.load_mod()
    local W = sl_world(env)
    Game.ServerSettings = { AllowRemoteCampaignInteractions = true, }
    local k1 = W.sellable(W.P.knife, 0)
    local k2 = W.sellable(W.P.knife, 0)
    qm_think(env)
    local view = sl_view(W)
    sl_open(env, view)
    eq("SL7 live: permission asked", env.permission_asks[#env.permission_asks], env.ClientPermissions.SellSubItems)
    sl_click(view, "divingknife", 0, "qm_sell_more")
    sl_settle(env, view)
    local sends = #env.all_sends
    view.sell.confirm.OnClicked()
    env.message_boxes[#env.message_boxes].Buttons[1].OnClicked()
    eq("SL7 sent at once", #env.all_sends, sends + 1)
    local wire = env.all_sends[#env.all_sends].merchantcity or {}
    eq("SL7 one copy on the wire with its ID", #wire .. ":" .. tostring(wire[1] and (wire[1].id == k1.ID or wire[1].id == k2.ID)),
        "1:true")
    eq("SL7 the message", env.messages[#env.messages].text, "Sale sent: 1 items for 50 mk. The server confirms it.")
    sl_settle(env, view)
    eq("SL7 the copy sold is no longer offered", sl_line_text(view, "divingknife", 0):match("^[^|]*|([^|]*)"), "1")
    -- The server rejects it: its reply lists nothing sold. Once the mod stops withholding the copy, it is offered again.
    W.w.cm_raw.SetSoldItems({})
    env.now = env.now + Quartermaster.core.RECENT_SOLD_TTL + 1
    sl_settle(env, view)
    eq("SL7 rejected: both copies offered again", sl_line_text(view, "divingknife", 0):match("^[^|]*|([^|]*)"), "2")
    eq("SL7 the cart consistent (empty)", next(Quartermaster.sell_tab.get_sell().cart), nil)
    -- No permission: greyed.
    env.allowed_to_manage = false
    env.now = env.now + 1
    qm_frame(env)
    eq("SL7 no permission: back to the Manifest, greyed, why", view.tab .. "/" .. tostring(view.tab_buttons.sell.Enabled)
        .. "/" .. view.tab_buttons.sell.ToolTip.SanitizedValue,
        "manifest/false/You do not have permission to sell the sub's items.")
end)

run_test("SL8 the merchant rule (F): on, live only next to a merchant and selling only to its store; a multiplayer "
    .. "client applies it unless the server allows remote interactions", function()
    local env = new_env({ multiplayer = false, })
    env.load_mod()
    local W = sl_world(env)
    local armory = env.new_store_info("merchantarmory", 1000)
    armory.DisplayName = RawLString("Armory")
    armory._prices = { divingknife = 70, }
    env.add_store(armory)
    W.sellable(W.P.knife, 0)
    W.sellable(W.P.knife, 0)
    local merchant = { _clr_type = "Barotrauma.Character", ID = 50, CampaignInteractionType = env.InteractionType.Store,
        MerchantIdentifier = "merchantcity", WorldPosition = { X = 10, Y = 0, }, }
    local reach = false
    W.captain.WorldPosition = { X = 0, Y = 0, }
    W.captain.CanInteractWith = function(c) return c == merchant and reach end
    Character.CharacterList = { W.captain, W.security, merchant, }
    env.settings.SellNeedsMerchant.Value = true
    qm_think(env)
    local view = sl_view(W)
    eq("SL8 no merchant in reach: greyed, why", tostring(view.tab_buttons.sell.Enabled) .. "/"
        .. view.tab_buttons.sell.ToolTip.SanitizedValue, "false/Stand next to a merchant to sell.")
    reach = true
    env.now = env.now + Quartermaster.sell_tab.SELL_STATUS_INTERVAL
    qm_frame(env)
    eq("SL8 in reach: live", view.tab_buttons.sell.Enabled, true)
    sl_open(env, view)
    eq("SL8 only that merchant's store, though the armory pays more", sl_line_text(view, "divingknife", 0),
        "Normal|2|50 mk|City store|0|0 mk")
    sl_click(view, "divingknife", 0, "qm_sell_all")
    sl_settle(env, view)
    view.sell.confirm.OnClicked()
    env.message_boxes[#env.message_boxes].Buttons[1].OnClicked()
    eq("SL8 sold to it only", #W.sales .. ":" .. W.sales[1].store, "1:merchantcity")
    -- Walked away: back to the Manifest.
    reach = false
    env.now = env.now + Quartermaster.sell_tab.SELL_STATUS_INTERVAL
    qm_frame(env)
    eq("SL8 out of reach: back to the Manifest", view.tab, "manifest")
    -- Off: any store.
    env.settings.SellNeedsMerchant.Value = false
    env.now = env.now + Quartermaster.sell_tab.SELL_STATUS_INTERVAL
    qm_frame(env)
    eq("SL8 off: live anywhere", view.tab_buttons.sell.Enabled, true)

    -- A multiplayer client with the switch off: the rule applies unless the server allows remote interactions.
    env = new_env({ multiplayer = true, })
    env.load_mod()
    W = sl_world(env)
    W.sellable(W.P.knife, 0)
    Character.CharacterList = { W.captain, }
    W.captain.CanInteractWith = function() return false end
    qm_think(env)
    view = sl_view(W)
    eq("SL8 multiplayer, remote interactions not known to be allowed: the rule applies",
        view.tab_buttons.sell.ToolTip.SanitizedValue, "Stand next to a merchant to sell.")
    Game.ServerSettings = { AllowRemoteCampaignInteractions = true, }
    env.now = env.now + Quartermaster.sell_tab.SELL_STATUS_INTERVAL
    qm_frame(env)
    eq("SL8 allowed by the server: live", view.tab_buttons.sell.Enabled, true)
    -- The game's own check (the server's gate) failing greys it whatever else.
    env.interaction_available = false
    env.now = env.now + Quartermaster.sell_tab.SELL_STATUS_INTERVAL
    qm_frame(env)
    eq("SL8 the game's check fails: greyed", view.tab_buttons.sell.Enabled, false)
end)

run_test("SL9 quick buttons (E): off by default; on, each line has Sell 1 and Sell all, which sell at once with no "
    .. "question, the same way; the cart is kept", function()
    local env = new_env({ multiplayer = false, })
    env.load_mod()
    local W = sl_world(env)
    for _ = 1, 3 do W.sellable(W.P.knife, 0) end
    W.sellable(W.P.wire, 0)
    qm_think(env)
    local view = sl_view(W)
    sl_open(env, view)
    eq("SL9 off by default: no quick buttons", sl_line(view, "divingknife", 0).FindChild("qm_sell_one", false), nil)
    env.settings.QuickSell.Value = true
    sl_settle(env, view)
    local line = sl_line(view, "divingknife", 0)
    check("SL9 on: Sell 1 and Sell all", line.FindChild("qm_sell_one", false) ~= nil and line.FindChild("qm_sell_every", false) ~= nil)
    sl_click(view, "wire", 0, "qm_sell_all")
    sl_settle(env, view)
    local boxes = #env.message_boxes
    sl_click(view, "divingknife", 0, "qm_sell_one")
    eq("SL9 Sell 1: no question", #env.message_boxes, boxes)
    eq("SL9 Sell 1: one sold", W.sales[1].items, "divingknife:1")
    eq("SL9 Sell 1: said", env.messages[#env.messages].text, "Sold 1 items for 50 mk.")
    sl_settle(env, view)
    sl_click(view, "divingknife", 0, "qm_sell_every")
    eq("SL9 Sell all: the rest", W.sales[2].items, "divingknife:2")
    sl_settle(env, view)
    eq("SL9 the cart kept", tostring(Quartermaster.sell_tab.get_sell().cart[sl_key("wire", 0)]), "1")
    eq("SL9 the knives gone from the list", sl_list(view), "h:wire,wire/0")
end)

run_test("SL10 cost (G): read when the tab is shown, after a sale, and at most every READ_INTERVAL; never on the Manifest "
    .. "tab; the manifest is not counted while the Sell tab shows; the read spread over frames", function()
    local env = new_env({ multiplayer = false, })
    env.load_mod()
    local sell = Quartermaster.sell_tab.sell
    local W = sl_world(env)
    for _ = 1, 3 do W.sellable(W.P.knife, 0) end
    qm_think(env)
    local view = sl_view(W)
    for _ = 1, 10 do
        env.now = env.now + 1
        qm_think(env)
    end
    eq("SL10 the Manifest tab reads nothing to sell", W.reads, 0)
    sl_open(env, view)
    eq("SL10 shown: one read", W.reads, 1)
    local scans = W.sub_scans
    for _ = 1, 20 do
        env.now = env.now + sell.READ_INTERVAL / 10
        qm_frame(env)
    end
    check("SL10 at most one read per interval", W.reads <= 3, tostring(W.reads))
    eq("SL10 no manifest count on the Sell tab", W.sub_scans, scans)
    local reads = W.reads
    sl_click(view, "divingknife", 0, "qm_sell_more")
    sl_settle(env, view)
    view.sell.confirm.OnClicked()
    env.message_boxes[#env.message_boxes].Buttons[1].OnClicked()
    qm_frame(env)
    -- The sale reads the list itself (once before, once inside SellItems), then the tab reads it again at once.
    eq("SL10 after a sale: read again at once", W.reads, reads + 3)
    sl_settle(env, view)
    -- A big sub: the read spans frames, at most ITEMS_PER_FRAME records a frame.
    for _ = 1, sell.ITEMS_PER_FRAME * 3 do W.sellable(W.P.wire, 0) end
    env.now = env.now + sell.READ_INTERVAL
    local frames = sl_settle(env, view)
    check("SL10 the read spans frames", frames >= 4, tostring(frames))
    -- Back on the Manifest: the read in progress dropped, no more reads.
    view.tab_buttons.manifest.OnClicked()
    reads = W.reads
    for _ = 1, 10 do
        env.now = env.now + 1
        qm_think(env)
    end
    eq("SL10 the Manifest again: no reads", W.reads, reads)
end)

run_test("SL11 fail-safe (H): an error is logged once, sells nothing more and greys the tab; the store screen keeps "
    .. "working; never an item not in the list, never more than the cart", function()
    local env = new_env({ multiplayer = false, })
    env.load_mod()
    local W = sl_world(env)
    local k = {}
    for i = 1, 5 do k[i] = W.sellable(W.P.knife, 0) end
    local banned = W.sellable(W.P.revolver, 0, { DisallowSelling = true, })
    qm_think(env)
    local view = sl_view(W)
    sl_open(env, view)
    -- Never more than the cart: 2 of 5.
    sl_click(view, "divingknife", 0, "qm_sell_more")
    sl_click(view, "divingknife", 0, "qm_sell_more")
    -- A cart line for an item type the list does not offer is never sold.
    Quartermaster.sell_tab.get_sell().cart[sl_key("revolver", 0)] = 3
    sl_settle(env, view)
    view.sell.confirm.OnClicked()
    env.message_boxes[#env.message_boxes].Buttons[1].OnClicked()
    local sold = 0
    for i = 1, 5 do if k[i].Removed then sold = sold + 1 end end
    eq("SL11 exactly the cart's 2", sold, 2)
    eq("SL11 nothing not listed", tostring(banned.Removed) .. "/" .. W.sales[1].items, "false/divingknife:2")
    sl_settle(env, view)
    -- SellItems throws: logged once, nothing more sold, the tab greyed.
    W.fail_sell = true
    sl_click(view, "divingknife", 0, "qm_sell_all")
    sl_settle(env, view)
    local logs = #env.logs
    view.sell.confirm.OnClicked()
    env.message_boxes[#env.message_boxes].Buttons[1].OnClicked()
    eq("SL11 logged once", qm_count_logs(env, "Sell", "simulated SellItems failure"), 1)
    eq("SL11 said", env.messages[#env.messages].text, "The sale stopped. See the console (F3).")
    W.fail_sell = false
    local sales = #W.sales
    qm_frame(env)
    eq("SL11 greyed: unavailable", tostring(view.tab_buttons.sell.Enabled) .. "/" .. view.tab, "false/manifest")
    view.tab_buttons.sell.OnClicked()
    for _ = 1, 5 do
        env.now = env.now + 1
        qm_frame(env)
    end
    eq("SL11 nothing more sold", #W.sales, sales)
    eq("SL11 no more log lines", #env.logs, logs + 1)
    -- The store screen still sells, by its own choices, with its lines.
    W.w.modify_crate(W.w.cm_raw._sub_crate, "merchantcity", W.P.knife, 1)
    W.w.store_raw.SellItems(env.StoreTab.SellSub)
    eq("SL11 the store screen sells", W.sales[#W.sales].items, "divingknife:1")
    eq("SL11 the store still active", Quartermaster.store.is_active(), true)

    -- A static the sale needs missing at load: logged once, the tab greyed, the rest loads.
    env = new_env({ multiplayer = false, })
    env.missing_static = "Barotrauma.PurchasedItem"
    env.load_mod()
    W = sl_world(env)
    W.sellable(W.P.knife, 0)
    qm_think(env)
    view = sl_view(W)
    eq("SL11 missing static: logged once", qm_count_logs(env, "Sell.install"), 1)
    eq("SL11 missing static: greyed, why", tostring(view.tab_buttons.sell.Enabled) .. "/"
        .. view.tab_buttons.sell.ToolTip.SanitizedValue, "false/Selling from the window is not available. See the console (F3).")
    eq("SL11 missing static: the manifest works (the ship's knife and the one added)",
        qm_row_text(view, "divingknife", "qm_total"), "2")
    -- The Sell list's redraw throws: logged once, back to the Manifest, greyed; the Manifest keeps working.
    env = new_env({ multiplayer = false, })
    env.load_mod()
    W = sl_world(env)
    W.sellable(W.P.knife, 0)
    qm_think(env)
    view = sl_view(W)
    sl_open(env, view)
    local real_alloc = Quartermaster.sell_tab.sell.alloc_stores
    Quartermaster.sell_tab.sell.alloc_stores = function() error("simulated render failure") end
    sl_click(view, "divingknife", 0, "qm_sell_more")
    for _ = 1, 3 do
        env.now = env.now + 1
        qm_think(env)
    end
    Quartermaster.sell_tab.sell.alloc_stores = real_alloc
    eq("SL11 render failure: logged once", qm_count_logs(env, "Sell.render", "simulated render failure"), 1)
    eq("SL11 render failure: back to the Manifest, greyed", view.tab .. "/" .. tostring(view.tab_buttons.sell.Enabled),
        "manifest/false")
    eq("SL11 render failure: the Manifest works", qm_row_text(view, "divingknife", "qm_total"), "2")
    eq("SL11 render failure: nothing sold", #W.sales, 0)
    -- The store feature not installed: greyed too.
    env = new_env({ multiplayer = false, missing_member = "Barotrauma.SoldItem.SetItemId", })
    env.load_mod()
    W = sl_world(env)
    qm_think(env)
    eq("SL11 no store feature: greyed", sl_view(W).tab_buttons.sell.Enabled, false)
end)

run_test("SL13 a tablet sale leaves the store screen's sub sell crate as it was (SellItems takes what it sells off that "
    .. "crate, CargoManager.cs:347-357), cut only to the copies still sellable", function()
    local env = new_env({ multiplayer = false, })
    env.load_mod()
    local W = sl_world(env)
    for _ = 1, 5 do W.sellable(W.P.knife, 0) end
    W.sellable(W.P.wire, 0)
    local function crate(prefab)
        local pi = W.w.cm_raw.GetSubCrateItem("merchantcity", prefab)
        return pi ~= nil and pi.Quantity or 0
    end
    -- The player put 2 knives in the store screen's crate and has not sold them.
    W.w.modify_crate(W.w.cm_raw._sub_crate, "merchantcity", W.P.knife, 2)
    qm_think(env)
    local view = sl_view(W)
    sl_open(env, view)
    sl_click(view, "divingknife", 0, "qm_sell_more")
    sl_click(view, "divingknife", 0, "qm_sell_more")
    sl_click(view, "wire", 0, "qm_sell_all")
    sl_settle(env, view)
    view.sell.confirm.OnClicked()
    env.message_boxes[#env.message_boxes].Buttons[1].OnClicked()
    eq("SL13 sold 2 knives and the wire", W.sales[1].items, "divingknife:2,wire:1")
    eq("SL13 the crate's 2 knives still there (3 still sellable)", crate(W.P.knife), 2)
    eq("SL13 nothing added for what was not in it", crate(W.P.wire), 0)
    sl_settle(env, view)
    -- 3 knives left; the tablet sells 2 more: 1 left, so the crate's 2 become 1.
    sl_click(view, "divingknife", 0, "qm_sell_more")
    sl_click(view, "divingknife", 0, "qm_sell_more")
    sl_settle(env, view)
    view.sell.confirm.OnClicked()
    env.message_boxes[#env.message_boxes].Buttons[1].OnClicked()
    eq("SL13 cut to the copies still sellable", crate(W.P.knife), 1)
end)

-- Rework 1: the row picker, a sale no longer allowed at Yes, one yes/no box at a time, a sale that cannot be steered,
-- the crate put back, the copies read again before each store's part.

local function sl_head(view, pid)
    return qm_find(view.sell.list.Content, "qm_sell_head:" .. pid)
end

-- A row's picker texts: in the cart (the sum of its lines) and its total.
local function sl_row_text(view, pid)
    local head = sl_head(view, pid)
    return qm_block_text(head.FindChild("qm_sell_row_qty", false), true) .. "|"
        .. qm_block_text(head.FindChild("qm_sell_row_total", false), true)
end

local function sl_row_click(view, pid, button)
    sl_head(view, pid).FindChild(button, false).OnClicked()
end

-- The cart's lines of an item type, in pick order: "variant=qty" for each line in the cart.
local function sl_cart_of(pid, variants)
    local cart = Quartermaster.sell_tab.get_sell().cart
    local out = {}
    for _, v in ipairs(variants) do
        local q = cart[sl_key(pid, v)]
        if q ~= nil then out[#out + 1] = tostring(v) .. "=" .. tostring(q) end
    end
    return table.concat(out, ",")
end

run_test("SL14 the row picker (B): each item type's row has its own less, more, all and none, filling its lines lowest "
    .. "variant first and taking back the reverse way; it shows the sum of its lines; one variant: either picker the same",
    function()
    local env = new_env({ multiplayer = false, })
    env.load_mod()
    local W = sl_world(env)
    W.sellable(W.P.knife, 0)
    W.sellable(W.P.knife, 0)
    W.sellable(W.P.knife, 1)
    W.sellable(W.P.knife, 3)
    W.sellable(W.P.knife, 3)
    for _ = 1, 3 do W.sellable(W.P.revolver, 0) end
    qm_think(env)
    local view = sl_view(W)
    sl_open(env, view)
    local kv = { 0, 1, 3, }
    local head = sl_head(view, "divingknife")
    for _, b in ipairs({ "qm_sell_row_less", "qm_sell_row_more", "qm_sell_row_all", "qm_sell_row_none", }) do
        check("SL14 the row has " .. b, head.FindChild(b, false) ~= nil)
    end
    eq("SL14 an empty row", sl_row_text(view, "divingknife"), "0|0 mk")
    eq("SL14 an empty row: less and none greyed, more and all live", tostring(head.FindChild("qm_sell_row_less", false).Enabled)
        .. "/" .. tostring(head.FindChild("qm_sell_row_none", false).Enabled) .. "/"
        .. tostring(head.FindChild("qm_sell_row_more", false).Enabled) .. "/"
        .. tostring(head.FindChild("qm_sell_row_all", false).Enabled), "false/false/true/true")
    -- "5 knives, any quality": more fills the lowest variant first, as the store's default sale order.
    for _ = 1, 3 do sl_row_click(view, "divingknife", "qm_sell_row_more") end
    sl_settle(env, view)
    eq("SL14 more x3: the Normal ones, then the Good one", sl_cart_of("divingknife", kv), "0=2,1=1")
    eq("SL14 the row shows the sum of its lines and their total", sl_row_text(view, "divingknife"), "3|150 mk")
    eq("SL14 the lines show it too", sl_line_text(view, "divingknife", 1), "Good|1|50 mk|City store|1|50 mk")
    sl_row_click(view, "divingknife", "qm_sell_row_more")
    sl_settle(env, view)
    eq("SL14 more again: a Masterwork one", sl_cart_of("divingknife", kv), "0=2,1=1,3=1")
    -- less takes from the lines in the reverse order: the highest variant first.
    sl_row_click(view, "divingknife", "qm_sell_row_less")
    sl_row_click(view, "divingknife", "qm_sell_row_less")
    sl_settle(env, view)
    eq("SL14 less x2: the Masterwork, then the Good one", sl_cart_of("divingknife", kv), "0=2")
    -- A line's picker changes the row's sum; the row's picker keeps what the lines hold where it fits.
    sl_click(view, "divingknife", 3, "qm_sell_more")
    sl_settle(env, view)
    eq("SL14 a line's picker: the row's sum", sl_row_text(view, "divingknife"), "3|150 mk")
    view.sell.clear.OnClicked()
    sl_click(view, "divingknife", 3, "qm_sell_more")
    sl_row_click(view, "divingknife", "qm_sell_row_more")
    sl_settle(env, view)
    eq("SL14 a Masterwork picked by its line stays; the row adds a Normal one", sl_cart_of("divingknife", kv), "0=1,3=1")
    sl_row_click(view, "divingknife", "qm_sell_row_less")
    sl_settle(env, view)
    eq("SL14 less: the Masterwork goes first", sl_cart_of("divingknife", kv), "0=1")
    sl_row_click(view, "divingknife", "qm_sell_row_all")
    sl_settle(env, view)
    eq("SL14 all: every line full", sl_cart_of("divingknife", kv), "0=2,1=1,3=2")
    eq("SL14 all: the row", sl_row_text(view, "divingknife"), "5|250 mk")
    eq("SL14 all: more and all greyed", tostring(head.FindChild("qm_sell_row_more", false).Enabled) .. "/"
        .. tostring(head.FindChild("qm_sell_row_all", false).Enabled), "false/false")
    sl_row_click(view, "divingknife", "qm_sell_row_more")
    sl_settle(env, view)
    eq("SL14 more stops at the count", sl_row_text(view, "divingknife"), "5|250 mk")
    eq("SL14 the footer", sl_footer(view), "Cart: 5 items, 250 mk")
    sl_row_click(view, "divingknife", "qm_sell_row_none")
    sl_settle(env, view)
    eq("SL14 none: every line emptied", sl_cart_of("divingknife", kv) .. "|" .. sl_footer(view), "|Cart: 0 items, 0 mk")
    -- One variant: the row's picker and the line's give the same cart.
    local function both(row_button, line_button, times)
        view.sell.clear.OnClicked()
        for _ = 1, times do sl_row_click(view, "revolver", row_button) end
        sl_settle(env, view)
        local by_row = sl_cart_of("revolver", { 0, }) .. "|" .. sl_row_text(view, "revolver")
        view.sell.clear.OnClicked()
        for _ = 1, times do sl_click(view, "revolver", 0, line_button) end
        sl_settle(env, view)
        return by_row, sl_cart_of("revolver", { 0, }) .. "|" .. sl_row_text(view, "revolver")
    end
    local by_row, by_line = both("qm_sell_row_more", "qm_sell_more", 2)
    eq("SL14 one variant: more x2 the same", by_row .. " / " .. by_line, "0=2|2|240 mk / 0=2|2|240 mk")
    by_row, by_line = both("qm_sell_row_all", "qm_sell_all", 1)
    eq("SL14 one variant: all the same", by_row .. " / " .. by_line, "0=3|3|360 mk / 0=3|3|360 mk")
    sl_row_click(view, "revolver", "qm_sell_row_less")
    sl_settle(env, view)
    eq("SL14 one variant: the row's less on a line-picked cart", sl_cart_of("revolver", { 0, }), "0=2")
end)

run_test("SL15 a sale no longer allowed at Yes (the merchant walked away from) sells nothing, keeps the cart and says "
    .. "why; the tab shows it at once", function()
    local env = new_env({ multiplayer = false, })
    env.load_mod()
    local W = sl_world(env)
    local k1 = W.sellable(W.P.knife, 0)
    local k2 = W.sellable(W.P.knife, 0)
    local merchant = { _clr_type = "Barotrauma.Character", ID = 50, CampaignInteractionType = env.InteractionType.Store,
        MerchantIdentifier = "merchantcity", WorldPosition = { X = 10, Y = 0, }, }
    local reach = true
    W.captain.WorldPosition = { X = 0, Y = 0, }
    W.captain.CanInteractWith = function(c) return c == merchant and reach end
    Character.CharacterList = { W.captain, W.security, merchant, }
    env.settings.SellNeedsMerchant.Value = true
    qm_think(env)
    local view = sl_view(W)
    sl_open(env, view)
    sl_click(view, "divingknife", 0, "qm_sell_all")
    sl_settle(env, view)
    view.sell.confirm.OnClicked()
    -- Walked away with the box open, then Yes.
    reach = false
    env.message_boxes[#env.message_boxes].Buttons[1].OnClicked()
    eq("SL15 nothing sold", #W.sales .. "/" .. tostring(k1.Removed) .. "/" .. tostring(k2.Removed) .. "/"
        .. W.info.Balance, "0/false/false/10000")
    eq("SL15 the cart kept", tostring(Quartermaster.sell_tab.get_sell().cart[sl_key("divingknife", 0)]), "2")
    eq("SL15 said why", env.messages[#env.messages].text, "Stand next to a merchant to sell.")
    qm_frame(env)
    eq("SL15 the tab shows it at once: back to the Manifest, greyed, why", view.tab .. "/"
        .. tostring(view.tab_buttons.sell.Enabled) .. "/" .. view.tab_buttons.sell.ToolTip.SanitizedValue,
        "manifest/false/Stand next to a merchant to sell.")
    eq("SL15 nothing logged", qm_count_logs(env, "Sell"), 0)
end)

run_test("SL15b Yes once the list was dropped (a frame after walking away, the sub undocked, a read that failed while the "
    .. "box was open, or still being read) sells nothing, keeps the cart, closes the box and says why; so does a quick sell", function()
    -- Opens the yes/no box on 2 knives; edit then changes the world; frames pass; Yes.
    local function yes_after(edit, opts)
        local env = new_env({ multiplayer = false, })
        env.load_mod()
        local W = sl_world(env)
        local knives = { W.sellable(W.P.knife, 0), W.sellable(W.P.knife, 0), }
        local real = W.w.cm_raw.GetSellableItemsFromSub
        W.w.cm_raw.GetSellableItemsFromSub = function(...)
            if W.fail_list then error("simulated list failure", 0) end
            return real(...)
        end
        if opts ~= nil and opts.quick then env.settings.QuickSell.Value = true end
        local ctx = edit.setup ~= nil and edit.setup(env, W) or nil
        qm_think(env)
        local view = sl_view(W)
        sl_open(env, view)
        local one = opts ~= nil and opts.quick and sl_line(view, "divingknife", 0).FindChild("qm_sell_one", false) or nil
        sl_click(view, "divingknife", 0, "qm_sell_all")
        sl_settle(env, view)
        view.sell.confirm.OnClicked()
        local box = env.message_boxes[#env.message_boxes]
        edit.change(env, W, ctx)
        env.now = env.now + math.max(Quartermaster.sell_tab.SELL_STATUS_INTERVAL, Quartermaster.sell_tab.sell.READ_INTERVAL) + 0.1
        qm_frame(env)
        qm_frame(env)
        local dropped = Quartermaster.sell_tab.get_sell().result == nil
        if edit.after ~= nil then edit.after(env, W, ctx) end
        if one ~= nil then
            box.Buttons[2].OnClicked()
            one.OnClicked()
        else
            box.Buttons[1].OnClicked()
        end
        return {
            dropped = dropped,
            sold = #W.sales .. "/" .. tostring(knives[1].Removed) .. "/" .. tostring(knives[2].Removed),
            cart = tostring(Quartermaster.sell_tab.get_sell().cart[sl_key("divingknife", 0)]),
            closed = box.Closed,
            said = env.messages[#env.messages] ~= nil and env.messages[#env.messages].text or "",
        }
    end
    local walked = {
        setup = function(env, W)
            local merchant = { _clr_type = "Barotrauma.Character", ID = 50,
                CampaignInteractionType = env.InteractionType.Store, MerchantIdentifier = "merchantcity",
                WorldPosition = { X = 10, Y = 0, }, }
            local ctx = { reach = true, }
            W.captain.WorldPosition = { X = 0, Y = 0, }
            W.captain.CanInteractWith = function(c) return c == merchant and ctx.reach end
            Character.CharacterList = { W.captain, W.security, merchant, }
            env.settings.SellNeedsMerchant.Value = true
            return ctx
        end,
        change = function(_, _, ctx) ctx.reach = false end,
    }
    local r = yes_after(walked)
    eq("SL15b walked away, a frame, Yes: the list was dropped", r.dropped, true)
    eq("SL15b walked away: nothing sold, the cart kept, the box closed", r.sold .. "|" .. r.cart .. "|" .. tostring(r.closed),
        "0/false/false|2|true")
    eq("SL15b walked away: said why", r.said, "Stand next to a merchant to sell.")
    -- Back at the merchant before Yes: selling is allowed again and nothing failed; the list is still being read.
    r = yes_after({ setup = walked.setup, change = walked.change, after = function(_, _, ctx) ctx.reach = true end, })
    eq("SL15b back before Yes, the list not read yet: nothing sold, the cart kept, the box closed", tostring(r.dropped)
        .. "|" .. r.sold .. "|" .. r.cart .. "|" .. tostring(r.closed), "true|0/false/false|2|true")
    eq("SL15b back before Yes: said the list is being read", r.said, "Reading what can be sold...")
    r = yes_after({ change = function(_, W) W.undock(Submarine.MainSub, W.outpost) end, })
    eq("SL15b undocked: nothing sold, the cart kept, the box closed", tostring(r.dropped) .. "|" .. r.sold .. "|" .. r.cart
        .. "|" .. tostring(r.closed), "true|0/false/false|2|true")
    eq("SL15b undocked: said why", r.said,
        "Selling works only while the sub is docked at a friendly outpost with a store.")
    r = yes_after({ change = function(_, W) W.fail_list = true end, })
    eq("SL15b a failed read: nothing sold, the cart kept, the box closed", tostring(r.dropped) .. "|" .. r.sold .. "|"
        .. r.cart .. "|" .. tostring(r.closed), "true|0/false/false|2|true")
    eq("SL15b a failed read: said", r.said, "Could not read what can be sold. See the console (F3).")
    r = yes_after({ change = function(_, W) W.fail_list = true end, }, { quick = true, })
    eq("SL15b a quick sell after a failed read: nothing sold, said", r.sold .. "|" .. r.said,
        "0/false/false|Could not read what can be sold. See the console (F3).")
end)

run_test("SL16 one yes/no box at a time; Yes on a cart changed since the box opened only closes it and says so", function()
    local env = new_env({ multiplayer = false, })
    env.load_mod()
    local W = sl_world(env)
    local k = {}
    for i = 1, 3 do k[i] = W.sellable(W.P.knife, 0) end
    qm_think(env)
    local view = sl_view(W)
    sl_open(env, view)
    sl_click(view, "divingknife", 0, "qm_sell_more")
    sl_settle(env, view)
    local boxes = #env.message_boxes
    view.sell.confirm.OnClicked()
    view.sell.confirm.OnClicked()
    eq("SL16 a second Confirm with the box open opens none", #env.message_boxes, boxes + 1)
    local box = env.message_boxes[#env.message_boxes]
    box.Buttons[2].OnClicked()
    eq("SL16 No closes it", box.Closed, true)
    view.sell.confirm.OnClicked()
    eq("SL16 closed: Confirm opens one again", #env.message_boxes, boxes + 2)
    -- Closed another way (the game's own Close): Confirm opens one again.
    env.message_boxes[#env.message_boxes].Close()
    view.sell.confirm.OnClicked()
    eq("SL16 closed by the game: Confirm opens one again", #env.message_boxes, boxes + 3)
    box = env.message_boxes[#env.message_boxes]
    -- The cart changes with the box open: Yes sells nothing.
    sl_click(view, "divingknife", 0, "qm_sell_more")
    sl_settle(env, view)
    box.Buttons[1].OnClicked()
    eq("SL16 changed cart: nothing sold", #W.sales .. "/" .. tostring(k[1].Removed or k[2].Removed or k[3].Removed), "0/false")
    eq("SL16 changed cart: the box closed", box.Closed, true)
    eq("SL16 changed cart: said", env.messages[#env.messages].text,
        "The cart changed, so nothing was sold. Click Sell again.")
    eq("SL16 changed cart: the cart as changed", tostring(Quartermaster.sell_tab.get_sell().cart[sl_key("divingknife", 0)]), "2")
    -- A cart changed and changed back is the cart the box was opened for.
    view.sell.confirm.OnClicked()
    box = env.message_boxes[#env.message_boxes]
    sl_click(view, "divingknife", 0, "qm_sell_less")
    sl_click(view, "divingknife", 0, "qm_sell_more")
    sl_settle(env, view)
    box.Buttons[1].OnClicked()
    eq("SL16 the same cart: sold", #W.sales .. ":" .. W.sales[1].items, "1:divingknife:2")
    eq("SL16 the cart emptied", next(Quartermaster.sell_tab.get_sell().cart), nil)
end)

-- A Sell world with 3 knives, 2 in the cart, the Sell tab open; tamper(env, W) runs before Confirm and Yes.
local function sl_fail_closed(tamper)
    local env = new_env({ multiplayer = false, })
    env.load_mod()
    local W = sl_world(env)
    local k = {}
    for i = 1, 3 do k[i] = W.sellable(W.P.knife, 0) end
    qm_think(env)
    local view = sl_view(W)
    sl_open(env, view)
    sl_click(view, "divingknife", 0, "qm_sell_more")
    sl_click(view, "divingknife", 0, "qm_sell_more")
    sl_settle(env, view)
    tamper(env, W)
    view.sell.confirm.OnClicked()
    env.message_boxes[#env.message_boxes].Buttons[1].OnClicked()
    local sold = 0
    for i = 1, 3 do if k[i].Removed then sold = sold + 1 end end
    local sales = #W.sales
    qm_frame(env)
    for _ = 1, 3 do
        env.now = env.now + 1
        qm_frame(env)
    end
    return {
        env = env, W = W, view = view, sold = sold,
        said = env.messages[#env.messages].text,
        greyed = tostring(view.tab_buttons.sell.Enabled) .. "/" .. view.tab,
        more_sales = #W.sales - sales,
    }
end

-- Wraps W's SellItems mirror (the call before the patches): edit(sid, list, mode) gives the arguments the game gets.
local function sl_wrap_sell(W, edit)
    local inner = W.w.cm_raw.SellItems
    W.w.cm_raw.SellItems = function(sid, list, mode)
        return inner(edit(sid, list, mode))
    end
end

run_test("SL17 fail closed: a tablet sale that cannot be steered never runs unsteered (the Before patch stops it); one "
    .. "that ran without the patches is said, logged once, and stops selling", function()
    -- The Before patch's setup throws: the game sells nothing.
    local r = sl_fail_closed(function(_, W)
        sl_wrap_sell(W, function(sid, list, mode)
            local orig, thrown = list[1], false
            list[1] = setmetatable({}, { __index = function(_, key)
                if key == "ItemPrefab" and not thrown then
                    thrown = true
                    error("simulated setup failure", 0)
                end
                return orig[key]
            end, })
            return sid, list, mode
        end)
    end)
    eq("SL17 setup throws: nothing sold", r.sold .. "/" .. r.W.info.Balance, "0/10000")
    eq("SL17 setup throws: logged once, why", qm_count_logs(r.env, "Sell", "the sale was stopped", "simulated setup failure"), 1)
    eq("SL17 setup throws: said", r.said, "The sale stopped. See the console (F3).")
    eq("SL17 setup throws: selling off", r.greyed .. "/" .. r.more_sales, "false/manifest/0")
    -- Another tab than the sub's: stopped.
    r = sl_fail_closed(function(env, W)
        sl_wrap_sell(W, function(sid, list) return sid, list, env.StoreTab.Sell end)
    end)
    eq("SL17 another tab: nothing sold", r.sold .. "/" .. r.W.info.Balance, "0/10000")
    eq("SL17 another tab: logged once, why", qm_count_logs(r.env, "Sell", "the sale was stopped: not the Submarine tab"), 1)
    eq("SL17 another tab: selling off", r.greyed, "false/manifest")
    -- Another store than the one asked for: stopped, and that store neither pays nor buys.
    local armory
    r = sl_fail_closed(function(env, W)
        armory = env.new_store_info("merchantarmory", 1000)
        armory.DisplayName = RawLString("Armory")
        armory._prices = { divingknife = 1, }
        env.add_store(armory)
        sl_wrap_sell(W, function(_, list, mode) return armory.Identifier, list, mode end)
    end)
    eq("SL17 another store: nothing sold", r.sold .. "/" .. r.W.info.Balance .. "/" .. armory.Balance, "0/10000/1000")
    eq("SL17 another store: logged once, why", qm_count_logs(r.env, "Sell", "the sale was stopped: not the store asked for"), 1)
    -- The Before patch never ran for the call: the sale went through unsteered; said on the console, and selling stops.
    r = sl_fail_closed(function(env)
        env.patches["Barotrauma.CargoManager.SellItems.Before"] = nil
    end)
    eq("SL17 no Before patch: the console says it went unsteered, and why", qm_count_logs(r.env,
        "a sale from the tablet went through unsteered (the store's SellItems patch did not run)"), 1)
    eq("SL17 no Before patch: logged once", qm_count_logs(r.env, "Sell", "unsteered: the store's SellItems patch did not run"), 1)
    -- It sold (unsteered): said with what sold, then the stop (finding 1).
    eq("SL17 no Before patch: said, selling off", r.said .. "/" .. r.greyed .. "/" .. r.more_sales,
        "Sold 2 items for 100 mk, then the sale stopped. See the console (F3)./false/manifest/0")
    -- The copies were not put in the order picked (no GetSellableItemsFromSub patch): said the same way.
    r = sl_fail_closed(function(env)
        env.patches["Barotrauma.CargoManager.GetSellableItemsFromSub.After"] = nil
    end)
    eq("SL17 not ordered: the console says it went unsteered, and why", qm_count_logs(r.env,
        "a sale from the tablet went through unsteered (its copies were not put in the order picked)"), 1)
    eq("SL17 not ordered: selling off", r.greyed .. "/" .. r.more_sales, "false/manifest/0")
    -- Called with the store feature not installed: refused, nothing called.
    local env = new_env({ multiplayer = false, missing_member = "Barotrauma.SoldItem.SetItemId", })
    env.load_mod()
    local called = false
    local ok, why = Quartermaster.store.sell_steered({ SellItems = function() called = true end, }, "merchantcity", {}, {})
    eq("SL17 store not installed: refused", tostring(ok) .. "/" .. tostring(why) .. "/" .. tostring(called),
        "false/store not installed/false")
end)

run_test("SL18 the crate put back: after the campaign state is sent, and sent again; its failure logged once, the sale "
    .. "kept", function()
    -- Single player: ModifyItemQuantityInSubSellCrate throws.
    local env = new_env({ multiplayer = false, })
    env.load_mod()
    local W = sl_world(env)
    for _ = 1, 4 do W.sellable(W.P.knife, 0) end
    W.w.modify_crate(W.w.cm_raw._sub_crate, "merchantcity", W.P.knife, 2)
    W.w.cm_raw.ModifyItemQuantityInSubSellCrate = function() error("simulated crate failure", 0) end
    qm_think(env)
    local view = sl_view(W)
    sl_open(env, view)
    sl_click(view, "divingknife", 0, "qm_sell_more")
    sl_click(view, "divingknife", 0, "qm_sell_more")
    sl_settle(env, view)
    view.sell.confirm.OnClicked()
    env.message_boxes[#env.message_boxes].Buttons[1].OnClicked()
    eq("SL18 crate failure: logged once", qm_count_logs(env, "Sell.crate", "simulated crate failure"), 1)
    eq("SL18 crate failure: the sale's message", env.messages[#env.messages].text, "Sold 2 items for 100 mk.")
    eq("SL18 crate failure: the cart emptied", next(Quartermaster.sell_tab.get_sell().cart), nil)
    sl_settle(env, view)
    eq("SL18 crate failure: selling goes on", tostring(view.tab_buttons.sell.Enabled) .. "/" .. view.tab, "true/sell")
    sl_click(view, "divingknife", 0, "qm_sell_more")
    sl_settle(env, view)
    view.sell.confirm.OnClicked()
    env.message_boxes[#env.message_boxes].Buttons[1].OnClicked()
    eq("SL18 crate failure again: still logged once", qm_count_logs(env, "Sell.crate", "simulated crate failure"), 1)
    eq("SL18 the next sale", #W.sales, 2)

    -- Multiplayer: sent right after SellItems (the crate as SellItems left it), then put back and sent again; the
    -- second message sells nothing again (its entries marked removed).
    env = new_env({ multiplayer = true, })
    env.load_mod()
    W = sl_world(env)
    Game.ServerSettings = { AllowRemoteCampaignInteractions = true, }
    for _ = 1, 4 do W.sellable(W.P.knife, 0) end
    W.w.modify_crate(W.w.cm_raw._sub_crate, "merchantcity", W.P.knife, 2)
    local function crate()
        local pi = W.w.cm_raw.GetSubCrateItem("merchantcity", W.P.knife)
        return pi ~= nil and pi.Quantity or 0
    end
    qm_think(env)
    view = sl_view(W)
    sl_open(env, view)
    sl_click(view, "divingknife", 0, "qm_sell_more")
    sl_settle(env, view)
    local crate_at_send = {}
    local real_send = Game.Client.SendCampaignState
    Game.Client.SendCampaignState = function(...)
        crate_at_send[#crate_at_send + 1] = crate()
        return real_send(...)
    end
    local sends = #env.all_sends
    view.sell.confirm.OnClicked()
    env.message_boxes[#env.message_boxes].Buttons[1].OnClicked()
    Game.Client.SendCampaignState = real_send
    eq("SL18 multiplayer: sent twice, the crate as SellItems left it, then put back", #env.all_sends - sends .. ":"
        .. table.concat(crate_at_send, ","), "2:1,2")
    local second = env.all_sends[#env.all_sends].merchantcity or {}
    local live = 0
    for _, e in ipairs(second) do if not e.removed then live = live + 1 end end
    eq("SL18 multiplayer: the second message sells nothing again", #second .. ":" .. live, "1:0")
end)

run_test("SL19 two stores: the copies read again before the second store's part; a copy gone in between is not charged "
    .. "for", function()
    local env = new_env({ multiplayer = false, })
    env.load_mod()
    local W = sl_world(env, { balance = 130, })
    local armory = env.new_store_info("merchantarmory", 1000)
    armory.DisplayName = RawLString("Armory")
    armory._prices = { divingknife = 40, }
    env.add_store(armory)
    W.info._prices = { divingknife = 60, }
    local k = {}
    for i = 1, 4 do k[i] = W.sellable(W.P.knife, 0) end
    qm_think(env)
    local view = sl_view(W)
    sl_open(env, view)
    sl_click(view, "divingknife", 0, "qm_sell_all")
    sl_settle(env, view)
    eq("SL19 split over both stores", sl_line_text(view, "divingknife", 0), "Normal|4|60 mk|City store + Armory|4|200 mk")
    -- After the first store's SellItems, one copy left is lost (dropped out of the sub).
    local calls = 0
    local inner = W.w.cm_raw.SellItems
    W.w.cm_raw.SellItems = function(...)
        local out = inner(...)
        calls = calls + 1
        if calls == 1 then
            for i = 1, 4 do
                if not k[i].Removed then
                    k[i].Removed = true
                    break
                end
            end
        end
        return out
    end
    view.sell.confirm.OnClicked()
    env.message_boxes[#env.message_boxes].Buttons[1].OnClicked()
    -- Either store may sell first: the first sells its 2, the second only the 1 copy left and is charged for 1.
    local price = { merchantcity = 60, merchantarmory = 40, }
    local info = { merchantcity = W.info, merchantarmory = armory, }
    local start = { merchantcity = 130, merchantarmory = 1000, }
    eq("SL19 two calls: 2, then the 1 copy left", #W.sales .. ":" .. W.sales[1].items .. ";" .. W.sales[2].items,
        "2:divingknife:2;divingknife:1")
    local first, second = W.sales[1].store, W.sales[2].store
    eq("SL19 the second store charged for 1", start[second] - info[second].Balance, price[second])
    eq("SL19 the first store charged for its 2", start[first] - info[first].Balance, 2 * price[first])
    eq("SL19 said", env.messages[#env.messages].text,
        "Sold 3 items for " .. (2 * price[first] + price[second]) .. " mk.")
end)

run_test("SL12 timing: a Sell-tab frame against a Manifest frame, and one read of the sellable items of a 3,000-item "
    .. "sub", function()
    local env = new_env({ multiplayer = false, })
    env.load_mod()
    local W = sl_world(env)
    local kinds = { W.P.knife, W.P.revolver, W.P.wire, }
    for i = 1, 3000 do W.sellable(kinds[i % 3 + 1], i % 4) end
    local clock = os.clock
    -- Average and worst frame (ms), and the worst without the time spent in the GetSellableItemsFromSub mirror (C# in
    -- the game, not the mod's Lua).
    local function time_frames(n)
        local worst, total, worst_lua = 0, 0, 0
        for _ = 1, n do
            env.now = env.now + 1 / 60
            local stub0 = W.read_clock
            local t0 = clock()
            qm_frame(env)
            local ms = (clock() - t0) * 1000
            local lua_ms = ms - (W.read_clock - stub0) * 1000
            total = total + ms
            if ms > worst then worst = ms end
            if lua_ms > worst_lua then worst_lua = lua_ms end
        end
        return total / n, worst, worst_lua
    end
    qm_think(env)
    local man_avg, man_worst = time_frames(120)
    local view = sl_view(W)
    view.tab_buttons.sell.OnClicked()
    local t0 = clock()
    local frames = sl_settle(env, view)
    local read_ms = (clock() - t0) * 1000
    -- One read alone, all at once: sell.read_step with no budget limit.
    local _, ctx = Quartermaster.sell_tab.sell.status(false)
    local read = Quartermaster.sell_tab.sell.new_read(ctx, function(_, pid) return { name = pid, categories = {}, } end)
    local stub0 = W.read_clock
    local t1 = clock()
    while not Quartermaster.sell_tab.sell.read_step(read, 1e9, 1e9) do end
    local one_read_ms = (clock() - t1) * 1000
    local one_read_stub_ms = (W.read_clock - stub0) * 1000
    -- The worst frame of each phase of the read, without the mirror.
    local phase_worst = {}
    local real_step = Quartermaster.sell_tab.sell.read_step
    Quartermaster.sell_tab.sell.read_step = function(r, ...)
        local phase = r.phase
        local stub_before = W.read_clock
        local ts = clock()
        local done = real_step(r, ...)
        local ms = (clock() - ts - (W.read_clock - stub_before)) * 1000
        if ms > (phase_worst[phase] or 0) then phase_worst[phase] = ms end
        return done
    end
    local sell_avg, sell_worst, sell_worst_lua = time_frames(240)
    Quartermaster.sell_tab.sell.read_step = real_step
    real_print(string.format("SL12 timing: 3000 sellable items: read spread over %d frames %.1f ms; one read alone %.1f ms "
        .. "(%.1f ms of it the GetSellableItemsFromSub mirror); Manifest frame avg %.2f ms worst %.2f ms; Sell-tab frame "
        .. "avg %.2f ms worst %.2f ms (%.2f ms without the mirror); worst read step without the mirror: list %.2f ms, "
        .. "records %.2f ms, prices %.2f ms",
        frames, read_ms, one_read_ms, one_read_stub_ms, man_avg, man_worst, sell_avg, sell_worst, sell_worst_lua,
        phase_worst.list or 0, phase_worst.records or 0, phase_worst.prices or 0))
    eq("SL12 every copy read", #read.result.order, 12)
    check("SL12 read spread over frames", frames > 3000 / Quartermaster.sell_tab.sell.ITEMS_PER_FRAME, tostring(frames))
end)

-- A big Sell world: 3,000 sellable items of 75 item types in 4 qualities (300 lines), and two stores that both buy
-- every type, the city store at 100 each with cash for 1,500, the armory at 80; a cart of everything splits over both.
local function sl_big_world(env)
    local W = sl_world(env, { balance = 150000, })
    local armory = env.new_store_info("merchantarmory", 1000000)
    armory.DisplayName = RawLString("Armory")
    env.add_store(armory)
    W.armory = armory
    W.big = {}
    for t = 1, 75 do
        local id = string.format("bigitem%02d", t)
        local p = W.prefab(id, string.format("Big Item %02d", t), QM_CAT.Equipment)
        p._price = 100
        armory._prices[id] = 80
        W.big[t] = p
    end
    for i = 0, 2999 do W.sellable(W.big[i % 75 + 1], math.floor(i / 75) % 4) end
    return W
end

run_test("SL20 timing at 300 lines and two stores: Sell-tab frames (read and redraw apart), a picker click, a row's All, "
    .. "and one Confirm of everything (the re-count, SellItems, the read after)", function()
    local env = new_env({ multiplayer = false, })
    env.load_mod()
    local sell = Quartermaster.sell_tab.sell
    local W = sl_big_world(env)
    local clock = os.clock
    -- Per frame: the whole frame, the GetSellableItemsFromSub mirror (C# in the game), and read_step's own work.
    local read_work = 0
    local real_step = sell.read_step
    sell.read_step = function(r, ...)
        local stub0, t0 = W.read_clock, clock()
        local done = real_step(r, ...)
        read_work = read_work + (clock() - t0) - (W.read_clock - stub0)
        return done
    end
    local function frames(n, until_settled, view)
        local f = { n = 0, total = 0, worst = 0, worst_read = 0, worst_other = 0, mirror = 0, }
        local i = 0
        while true do
            i = i + 1
            env.now = env.now + 1 / 60
            local stub0, rw0, t0 = W.read_clock, read_work, clock()
            qm_frame(env)
            local ms = (clock() - t0) * 1000
            local mirror = (W.read_clock - stub0) * 1000
            local read = (read_work - rw0) * 1000
            local lua_ms = ms - mirror
            f.n, f.total, f.mirror = f.n + 1, f.total + ms, f.mirror + mirror
            if lua_ms > f.worst then f.worst = lua_ms end
            if read > f.worst_read then f.worst_read = read end
            if lua_ms - read > f.worst_other then f.worst_other = lua_ms - read end
            if until_settled then
                local s = Quartermaster.sell_tab.get_sell()
                if not s.reading and s.result ~= nil and not view.sell.dirty then break end
                assert(i < 3000, "never settled")
            elseif i >= n then
                break
            end
        end
        return f
    end
    local function fmt(f)
        return string.format("%d frames %.1f ms (mirror %.1f ms), worst without the mirror %.2f ms (read %.2f, other %.2f)",
            f.n, f.total, f.mirror, f.worst, f.worst_read, f.worst_other)
    end
    qm_think(env)
    local view = sl_view(W)
    view.tab_buttons.sell.OnClicked()
    local open = frames(nil, true, view)
    eq("SL20 300 lines", #Quartermaster.sell_tab.get_sell().result.order, 300)
    local steady = frames(600)
    -- A line's more, then the frames until the list is drawn again; the time spent there in the cart's allocation
    -- over the stores (sell.clamp_lines, alloc_stores, allocate) and in formatting money (TextManager.FormatCurrency).
    local alloc_ms, money_ms = 0, 0
    -- The results passed through as they are (no table.pack: on MoonSharp, unpacking none gives a nil, which a patch
    -- runner reads as a new return value).
    local function timed(fn, add)
        return function(...)
            local s0 = clock()
            local function done(...)
                add((clock() - s0) * 1000)
                return ...
            end
            return done(fn(...))
        end
    end
    local real_alloc = { clamp_lines = sell.clamp_lines, alloc_stores = sell.alloc_stores, allocate = sell.allocate, }
    for name, fn in pairs(real_alloc) do sell[name] = timed(fn, function(ms) alloc_ms = alloc_ms + ms end) end
    local real_fc = TextManager.FormatCurrency
    TextManager.FormatCurrency = timed(real_fc, function(ms) money_ms = money_ms + ms end)
    local t0 = clock()
    sl_click(view, "bigitem01", 0, "qm_sell_more")
    local click_ms = (clock() - t0) * 1000
    local after_click = frames(nil, true, view)
    local click_alloc, click_money = alloc_ms, money_ms
    alloc_ms, money_ms = 0, 0
    t0 = clock()
    sl_row_click(view, "bigitem02", "qm_sell_row_all")
    local all_ms = (clock() - t0) * 1000
    local after_all = frames(nil, true, view)
    local all_alloc, all_money = alloc_ms, money_ms
    for name, fn in pairs(real_alloc) do sell[name] = fn end
    TextManager.FormatCurrency = real_fc
    -- Everything in the cart, then Confirm and Yes.
    for t = 1, 75 do sl_row_click(view, W.big[t].Identifier, "qm_sell_row_all") end
    frames(nil, true, view)
    eq("SL20 the cart: every copy", sl_footer(view):match("Cart: (%d+) items"), "3000")
    local sell_ms, mirror_in_sell = 0, 0
    local inner = W.w.cm_raw.SellItems
    W.w.cm_raw.SellItems = function(...)
        local m0, s0 = W.read_clock, clock()
        local out = inner(...)
        sell_ms = sell_ms + (clock() - s0) * 1000
        mirror_in_sell = mirror_in_sell + (W.read_clock - m0) * 1000
        return out
    end
    -- The mod's patches on the game's CargoManager calls (the store's ordering of the copies, inside SellItems).
    local patch_ms = 0
    local saved_patches = {}
    for key, cbs in pairs(env.patches) do
        if key:find("Barotrauma.CargoManager.", 1, true) == 1 then
            saved_patches[key] = cbs
            local wrapped = {}
            for id, cb in pairs(cbs) do wrapped[id] = timed(cb, function(ms) patch_ms = patch_ms + ms end) end
            env.patches[key] = wrapped
        end
    end
    view.sell.confirm.OnClicked()
    local m0 = W.read_clock
    t0 = clock()
    env.message_boxes[#env.message_boxes].Buttons[1].OnClicked()
    local yes_ms = (clock() - t0) * 1000
    local sell_mirror = (W.read_clock - m0) * 1000 - mirror_in_sell
    W.w.cm_raw.SellItems = inner
    for key, cbs in pairs(saved_patches) do env.patches[key] = cbs end
    local after_sale = frames(nil, true, view)
    sell.read_step = real_step
    real_print(string.format("SL20 timing: 3000 sellable items, 300 lines, two stores: open: %s; steady 600 frames: avg "
        .. "%.2f ms, %s; line more: click %.2f ms, then %s (allocation %.1f ms, money texts %.1f ms); row All: click "
        .. "%.2f ms, then %s (allocation %.1f ms, money texts %.1f ms); Confirm Yes %.1f ms: re-count and planning (Lua, "
        .. "outside SellItems) %.1f ms + its list mirror %.1f ms, SellItems stand-in %.1f ms (%.1f ms of it the list "
        .. "mirror; the mod's patches on CargoManager %.1f ms in all) in %d calls; the read after: %s",
        fmt(open), steady.total / steady.n, fmt(steady), click_ms, fmt(after_click), click_alloc, click_money, all_ms,
        fmt(after_all), all_alloc, all_money, yes_ms, yes_ms - sell_ms - sell_mirror, sell_mirror, sell_ms,
        mirror_in_sell, patch_ms, #W.sales, fmt(after_sale)))
    eq("SL20 sold over both stores", #W.sales, 2)
    eq("SL20 everything sold", env.messages[#env.messages].text:match("^Sold (%d+) items"), "3000")
end)

-- Fix round: the Sell tab's frame cost, the docked rule, the read's failures ------------------------------------

-- Counts writes to the GUI components under root (every field set, the same value included) and the components built
-- since: returns a function giving the count so far.
local function sl_count_writes(env, root)
    local writes = 0
    local seen = {}
    local function watch(c)
        if seen[c] then return end
        seen[c] = true
        local shadow = {}
        for k, v in pairs(c) do
            if type(k) == "string" and type(v) ~= "function" and k:sub(1, 1) ~= "_" and k ~= "RectTransform" then
                shadow[k] = v
            end
        end
        for k in pairs(shadow) do rawset(c, k, nil) end
        local old = getmetatable(c)
        local old_index = old ~= nil and old.__index or nil
        setmetatable(c, {
            __index = function(t, k)
                local v = shadow[k]
                if v ~= nil then return v end
                if type(old_index) == "function" then return old_index(t, k) end
                return nil
            end,
            __newindex = function(_, k, v)
                writes = writes + 1
                shadow[k] = v
            end,
        })
        for _, child in ipairs(c._children or {}) do watch(child) end
    end
    watch(root)
    local built = env.gui_created
    return function() return writes + (env.gui_created - built) end
end

-- An item whose quality cannot be read (its reads throw), so its record fails.
local function sl_unreadable(it)
    rawset(it, "Quality", nil)
    local mt = getmetatable(it)
    local index = mt.__index
    mt.__index = function(t, k)
        if k == "Quality" then error("simulated unreadable item", 0) end
        return index(t, k)
    end
    return it
end

run_test("SL21 a read's work a frame is bounded by the mod's clock: it stops once READ_BUDGET has passed, reading one "
    .. "item at least", function()
    local env = new_env({ multiplayer = false, })
    env.load_mod()
    local sell = Quartermaster.sell_tab.sell
    local W = sl_world(env)
    for _ = 1, 300 do W.sellable(W.P.knife, 0) end
    qm_think(env)
    local view = sl_view(W)
    local fast = sl_open(env, view)
    check("SL21 the real clock: a few frames (ITEMS_PER_FRAME a frame at most)", fast <= 300 / sell.ITEMS_PER_FRAME + 4,
        tostring(fast))
    -- A slow mod: each reading of its clock 0.5 ms after the last, so about four items fit in 2 ms.
    local t = 0
    sell.clock = function()
        t = t + 0.0005
        return t
    end
    env.now = env.now + 100
    local slow = sl_settle(env, view)
    check("SL21 about READ_BUDGET a frame: many more frames", slow >= 300 / 5, tostring(slow))
    -- Slower still (5 ms between readings): one item a frame, and the read still ends.
    sell.clock = function()
        t = t + 0.005
        return t
    end
    env.now = env.now + 100
    local slowest = sl_settle(env, view)
    check("SL21 one item a frame at least", slowest >= 300 and slowest < 340, tostring(slowest))
    eq("SL21 every copy read", Quartermaster.sell_tab.get_sell().result.order[1].count, 300)
end)

run_test("SL22 the game's list call: once per read and timed; the next periodic read no sooner than READ_INTERVAL and "
    .. "50 times its duration after the last; at once after a sale; a slow one said once per load", function()
    local env = new_env({ multiplayer = false, })
    env.load_mod()
    local tablet = Quartermaster.tablet
    local sell = Quartermaster.sell_tab.sell
    local W = sl_world(env)
    for _ = 1, 5 do W.sellable(W.P.knife, 0) end
    -- The mod's clock, moved on 100 ms by each list call (the game's list taking that long).
    local t = 0
    sell.clock = function() return t end
    local real = W.w.cm_raw.GetSellableItemsFromSub
    W.w.cm_raw.GetSellableItemsFromSub = function(...)
        t = t + 0.1
        return real(...)
    end
    qm_think(env)
    local view = sl_view(W)
    sl_open(env, view)
    eq("SL22 shown: read at once, one list call", W.reads, 1)
    for _ = 1, 4 do
        env.now = env.now + 1
        qm_frame(env)
    end
    eq("SL22 4 s later (READ_INTERVAL passed): no read yet, 50 x 100 ms is 5 s", W.reads, 1)
    env.now = env.now + 1.01
    sl_settle(env, view)
    eq("SL22 5 s later: read", W.reads, 2)
    eq("SL22 a slow list said, with its numbers", qm_count_logs(env, "the game's list of sellable items took 100.0 ms",
        "5 items", "frames"), 1)
    env.now = env.now + 5.01
    sl_settle(env, view)
    eq("SL22 the next: read", W.reads, 3)
    eq("SL22 said once per load", qm_count_logs(env, "the game's list of sellable items took"), 1)
    -- A sale: the list read again at once.
    sl_click(view, "divingknife", 0, "qm_sell_more")
    sl_settle(env, view)
    view.sell.confirm.OnClicked()
    env.message_boxes[#env.message_boxes].Buttons[1].OnClicked()
    local reads = W.reads
    qm_frame(env)
    eq("SL22 after a sale: read at once", W.reads, reads + 1)
    -- The window closed and opened: at once too.
    sl_settle(env, view)
    W.put_away(W.captain)
    qm_frame(env)
    W.hold(W.captain, W.tablet)
    reads = W.reads
    qm_frame(env)
    view.tab_buttons.sell.OnClicked()
    -- Suggest on (its default): the open's first count, in flight, ends first; the read starts the frame after.
    local held = 0
    while tablet.is_scanning() do
        qm_frame(env)
        held = held + 1
        assert(held < 1000, "the count never ended")
    end
    eq("SL22 opened again: no read while the first count ends", W.reads, reads)
    qm_frame(env)
    eq("SL22 opened again: read at once after it", W.reads, reads + 1)
end)

run_test("SL23 a periodic read that finds what is shown changes nothing on screen: no row built, no field written, no "
    .. "redraw; a change is shown", function()
    local env = new_env({ multiplayer = false, })
    env.load_mod()
    local sell = Quartermaster.sell_tab.sell
    local W = sl_world(env)
    for _ = 1, 3 do W.sellable(W.P.knife, 0) end
    W.sellable(W.P.knife, 3)
    W.sellable(W.P.revolver, 1)
    W.sellable(W.P.wire, 0)
    qm_think(env)
    local view = sl_view(W)
    sl_open(env, view)
    sl_click(view, "divingknife", 0, "qm_sell_more")
    sl_settle(env, view)
    local writes = sl_count_writes(env, view.sell.panel)
    local formats = 0
    local real_fc = TextManager.FormatCurrency
    TextManager.FormatCurrency = function(...)
        formats = formats + 1
        return real_fc(...)
    end
    local reads = W.reads
    for _ = 1, 5 do
        env.now = env.now + sell.READ_INTERVAL + 0.1
        sl_settle(env, view)
    end
    eq("SL23 five periodic reads", W.reads - reads, 5)
    eq("SL23 nothing written or built", writes(), 0)
    eq("SL23 no redraw (no price formatted)", formats, 0)
    -- A copy more: shown.
    W.sellable(W.P.knife, 0)
    env.now = env.now + sell.READ_INTERVAL + 0.1
    sl_settle(env, view)
    TextManager.FormatCurrency = real_fc
    check("SL23 a change: written", writes() > 0)
    eq("SL23 the change shown", sl_line_text(view, "divingknife", 0), "Normal|4|50 mk|City store|1|50 mk")
end)

run_test("SL24 docked rule: the Sell tab is live only while the crew's sub is docked to the level's outpost (its start "
    .. "outpost), directly or through docked craft; undocked it is greyed with why and nothing sells, a confirmed sale "
    .. "included", function()
    local env = new_env({ multiplayer = false, })
    env.load_mod()
    local W = sl_world(env, { docked = false, })
    local k = W.sellable(W.P.knife, 0)
    local main = Submarine.MainSub
    qm_think(env)
    local view = sl_view(W)
    local button = view.tab_buttons.sell
    local why = "Selling works only while the sub is docked at a friendly outpost with a store."
    local function step()
        env.now = env.now + Quartermaster.sell_tab.SELL_STATUS_INTERVAL
        qm_frame(env)
    end
    eq("SL24 undocked on the outpost level: greyed, why", tostring(button.Enabled) .. "/" .. button.ToolTip.SanitizedValue,
        "false/" .. why)
    eq("SL24 undocked: nothing read", W.reads, 0)
    W.dock(main, W.outpost)
    step()
    eq("SL24 docked: live", button.Enabled, true)
    W.undock(main, W.outpost)
    local shuttle = W.new_sub(500)
    W.dock(main, shuttle)
    step()
    eq("SL24 docked to a shuttle that is not docked: greyed", button.Enabled, false)
    W.dock(shuttle, W.outpost)
    step()
    eq("SL24 docked through the shuttle: live", button.Enabled, true)
    W.undock(shuttle, W.outpost)
    W.undock(main, shuttle)
    -- An end outpost (which an outpost level never has, Level.cs:4487-4495) does not count.
    local end_outpost = W.new_sub(901)
    env.level.Loaded.EndOutpost = end_outpost
    W.dock(main, end_outpost)
    step()
    eq("SL24 docked to an end outpost only: greyed", button.Enabled, false)
    W.undock(main, end_outpost)
    W.dock(main, W.outpost)
    step()
    -- Confirmed, then undocked before Yes: nothing sold, the cart kept, why said; the tab greys.
    sl_open(env, view)
    sl_click(view, "divingknife", 0, "qm_sell_more")
    sl_settle(env, view)
    view.sell.confirm.OnClicked()
    W.undock(main, W.outpost)
    env.message_boxes[#env.message_boxes].Buttons[1].OnClicked()
    eq("SL24 undocked at Yes: nothing sold", #W.sales .. "/" .. tostring(k.Removed), "0/false")
    eq("SL24 undocked at Yes: said why", env.messages[#env.messages].text, why)
    eq("SL24 undocked at Yes: the cart kept", tostring(Quartermaster.sell_tab.get_sell().cart[sl_key("divingknife", 0)]), "1")
    qm_frame(env)
    eq("SL24 undocked: back to the Manifest, greyed", view.tab .. "/" .. tostring(button.Enabled), "manifest/false")
end)

run_test("SL25 sellable items that cannot be read: left out of the Sell list with the partial note; never \"nothing "
    .. "can be sold\" when some were left out", function()
    local env = new_env({ multiplayer = false, })
    env.load_mod()
    local W = sl_world(env)
    W.sellable(W.P.knife, 0)
    W.sellable(W.P.knife, 0)
    sl_unreadable(W.sellable(W.P.revolver, 0))
    qm_think(env)
    local view = sl_view(W)
    sl_open(env, view)
    eq("SL25 the note above the rows", sl_list(view), "qm_partial,h:divingknife,divingknife/0")
    eq("SL25 its text", qm_block_text(view.sell.list.Content.FindChild("qm_partial", false), false),
        "1 items could not be read, so totals may be short.")
    -- Every item unreadable: the note, not "Nothing aboard can be sold here."
    env = new_env({ multiplayer = false, })
    env.load_mod()
    W = sl_world(env)
    sl_unreadable(W.sellable(W.P.knife, 0))
    sl_unreadable(W.sellable(W.P.knife, 0))
    qm_think(env)
    view = sl_view(W)
    sl_open(env, view)
    eq("SL25 all unreadable: the note only", sl_list(view), "qm_partial")
    eq("SL25 all unreadable: its text", qm_block_text(view.sell.list.Content.FindChild("qm_partial", false), false),
        "2 items could not be read, so totals may be short.")
end)

run_test("SL26 a read that fails: logged once, the list replaced by a could-not-read line (Confirm greyed), tried "
    .. "again after the interval; a read that works again brings the list back", function()
    local env = new_env({ multiplayer = false, })
    env.load_mod()
    local sell = Quartermaster.sell_tab.sell
    local W = sl_world(env)
    W.sellable(W.P.knife, 0)
    local real = W.w.cm_raw.GetSellableItemsFromSub
    local calls = 0
    W.w.cm_raw.GetSellableItemsFromSub = function(...)
        calls = calls + 1
        if W.fail_list then error("simulated list failure", 0) end
        return real(...)
    end
    qm_think(env)
    local view = sl_view(W)
    sl_open(env, view)
    sl_click(view, "divingknife", 0, "qm_sell_more")
    sl_settle(env, view)
    W.fail_list = true
    env.now = env.now + sell.READ_INTERVAL + 0.1
    qm_frame(env)
    qm_frame(env)
    eq("SL26 logged once", qm_count_logs(env, "Sell.read", "simulated list failure"), 1)
    eq("SL26 the list: the could-not-read line", sl_list(view), "qm_sell_read_failed")
    eq("SL26 its text", qm_block_text(view.sell.list.Content.FindChild("qm_sell_read_failed", false), false),
        "Could not read what can be sold. See the console (F3).")
    eq("SL26 Confirm greyed", view.sell.confirm.Enabled, false)
    local reads = calls
    for _ = 1, 10 do qm_frame(env) end
    eq("SL26 not tried every frame", calls, reads)
    env.now = env.now + sell.READ_INTERVAL + 0.1
    qm_frame(env)
    eq("SL26 tried again after the interval, still logged once", (calls - reads) .. "/"
        .. qm_count_logs(env, "Sell.read", "simulated list failure"), "1/1")
    W.fail_list = false
    env.now = env.now + sell.READ_INTERVAL + 0.1
    sl_settle(env, view)
    eq("SL26 works again: the list back, the cart kept", sl_list(view) .. "|" .. sl_footer(view),
        "h:divingknife,divingknife/0|Cart: 1 items, 50 mk")
end)

run_test("SL27 the Sell tab's state: round end forgets the read, the cart and the yes/no box; another merchant's store "
    .. "drops the read shown; a status check that throws is logged once and greys the tab", function()
    local env = new_env({ multiplayer = false, })
    env.load_mod()
    local W = sl_world(env)
    W.sellable(W.P.knife, 0)
    W.sellable(W.P.knife, 0)
    qm_think(env)
    local view = sl_view(W)
    sl_open(env, view)
    sl_click(view, "divingknife", 0, "qm_sell_more")
    sl_settle(env, view)
    view.sell.confirm.OnClicked()
    local box = env.message_boxes[#env.message_boxes]
    env.hooks.roundEnd["Quartermaster.tablet.roundEnd"]()
    local s = Quartermaster.sell_tab.get_sell()
    eq("SL27 round end: no read, no cart", tostring(s.result) .. "/" .. tostring(next(s.cart)) .. "/"
        .. tostring(s.reading), "nil/nil/false")
    -- The box from before: Yes sells nothing, Confirm opens a new one.
    box.Buttons[1].OnClicked()
    eq("SL27 round end: the old box's Yes sells nothing", #W.sales, 0)
    -- Another merchant's store: the read shown is dropped.
    env = new_env({ multiplayer = false, })
    env.load_mod()
    W = sl_world(env)
    local armory = env.new_store_info("merchantarmory", 1000)
    armory.DisplayName = RawLString("Armory")
    env.add_store(armory)
    W.sellable(W.P.knife, 0)
    local merchant = { _clr_type = "Barotrauma.Character", ID = 50, CampaignInteractionType = env.InteractionType.Store,
        MerchantIdentifier = "merchantcity", WorldPosition = { X = 10, Y = 0, }, }
    W.captain.WorldPosition = { X = 0, Y = 0, }
    W.captain.CanInteractWith = function(c) return c == merchant end
    Character.CharacterList = { W.captain, W.security, merchant, }
    env.settings.SellNeedsMerchant.Value = true
    qm_think(env)
    view = sl_view(W)
    sl_open(env, view)
    eq("SL27 the city merchant: its store", sl_line_text(view, "divingknife", 0), "Normal|1|50 mk|City store|0|0 mk")
    merchant.MerchantIdentifier = "merchantarmory"
    env.now = env.now + Quartermaster.sell_tab.SELL_STATUS_INTERVAL
    qm_frame(env)
    eq("SL27 another merchant's store: the read dropped", tostring(Quartermaster.sell_tab.get_sell().result), "nil")
    sl_settle(env, view)
    eq("SL27 read again for that store", sl_line_text(view, "divingknife", 0), "Normal|1|50 mk|Armory|0|0 mk")
    -- status throws: logged once, greyed.
    Quartermaster.sell_tab.sell.status = function() error("simulated status failure", 0) end
    for _ = 1, 3 do
        env.now = env.now + Quartermaster.sell_tab.SELL_STATUS_INTERVAL
        qm_frame(env)
    end
    eq("SL27 status throws: logged once", qm_count_logs(env, "Sell.status", "simulated status failure"), 1)
    eq("SL27 status throws: greyed, back to the Manifest", tostring(view.tab_buttons.sell.Enabled) .. "/" .. view.tab,
        "false/manifest")
end)

run_test("SL28 the merchant rule picks the nearest live merchant in reach; a dead or removed one is skipped; a merchant "
    .. "whose store is not here greys the tab", function()
    local env = new_env({ multiplayer = false, })
    env.load_mod()
    local W = sl_world(env)
    local armory = env.new_store_info("merchantarmory", 1000)
    armory.DisplayName = RawLString("Armory")
    env.add_store(armory)
    W.sellable(W.P.knife, 0)
    local function merchant(id, store, x)
        return { _clr_type = "Barotrauma.Character", ID = id, CampaignInteractionType = env.InteractionType.Store,
            MerchantIdentifier = store, WorldPosition = { X = x, Y = 0, }, }
    end
    local near = merchant(50, "merchantarmory", 10)
    local far = merchant(51, "merchantcity", 100)
    W.captain.WorldPosition = { X = 0, Y = 0, }
    W.captain.CanInteractWith = function(c) return c == near or c == far end
    Character.CharacterList = { W.captain, far, near, }
    env.settings.SellNeedsMerchant.Value = true
    qm_think(env)
    local view = sl_view(W)
    sl_open(env, view)
    eq("SL28 two in reach: the nearer one's store", sl_line_text(view, "divingknife", 0), "Normal|1|50 mk|Armory|0|0 mk")
    local function store_shown()
        env.now = env.now + Quartermaster.sell_tab.SELL_STATUS_INTERVAL
        qm_frame(env)
        sl_settle(env, view)
        local line = sl_line_text(view, "divingknife", 0)
        return line ~= nil and line:match("^[^|]*|[^|]*|[^|]*|([^|]*)") or view.tab
    end
    near.IsDead = true
    eq("SL28 the nearer one dead: the other's store", store_shown(), "City store")
    near.IsDead, near.Removed = false, true
    eq("SL28 the nearer one removed: the other's store", store_shown(), "City store")
    near.Removed = false
    eq("SL28 back: the nearer one's", store_shown(), "Armory")
    near.MerchantIdentifier, far.MerchantIdentifier = "merchantnowhere", "merchantnowhere"
    env.now = env.now + Quartermaster.sell_tab.SELL_STATUS_INTERVAL
    qm_frame(env)
    eq("SL28 the merchant's store not here: greyed, why", view.tab .. "/" .. tostring(view.tab_buttons.sell.Enabled) .. "/"
        .. view.tab_buttons.sell.ToolTip.SanitizedValue, "manifest/false/Stand next to a merchant to sell.")
end)

run_test("SL29 the yes/no box's Buttons as a 0-based list (its type registered): Yes is the first", function()
    local env = new_env({ multiplayer = false, })
    env.load_mod()
    local W = sl_world(env)
    W.sellable(W.P.knife, 0)
    qm_think(env)
    local view = sl_view(W)
    sl_open(env, view)
    sl_click(view, "divingknife", 0, "qm_sell_more")
    sl_settle(env, view)
    -- The box's Buttons made a 0-based list that is not a Lua table, as a registered List<GUIButton> is (userdata).
    local zero_based, list = nil, nil
    local real_box = getmetatable(GUI.MessageBox).__call
    getmetatable(GUI.MessageBox).__call = function(...)
        local box = real_box(...)
        zero_based = { [0] = box.Buttons[1], [1] = box.Buttons[2], }
        list = setmetatable({}, { __index = function(_, i) return zero_based[i] end, })
        box.Buttons = list
        return box
    end
    local real_type = type
    type = function(v) -- luacheck: ignore 121
        if v == list then return "userdata" end
        return real_type(v)
    end
    local ok, err = pcall(function() view.sell.confirm.OnClicked() end)
    type = real_type -- luacheck: ignore 121
    getmetatable(GUI.MessageBox).__call = real_box
    check("SL29 Confirm ran", ok, tostring(err))
    zero_based[0].OnClicked()
    eq("SL29 Yes (Buttons[0]) sold", #W.sales, 1)
end)

run_test("SL30 the yes/no box: one closed by GUIMessageBox.CloseAll (still not Closed) does not block Confirm; one whose "
    .. "Closed cannot be read is closed before a new one opens, never two", function()
    local env = new_env({ multiplayer = false, })
    env.load_mod()
    local W = sl_world(env)
    W.sellable(W.P.knife, 0)
    qm_think(env)
    local view = sl_view(W)
    sl_open(env, view)
    sl_click(view, "divingknife", 0, "qm_sell_more")
    sl_settle(env, view)
    view.sell.confirm.OnClicked()
    local first = env.message_boxes[#env.message_boxes]
    env.close_all_boxes()
    eq("SL30 CloseAll: the box is gone but not Closed", tostring(first.Closed) .. "/" .. #env.open_boxes, "false/0")
    view.sell.confirm.OnClicked()
    eq("SL30 Confirm opens a new box", #env.message_boxes .. "/" .. #env.open_boxes, "2/1")
    env.message_boxes[#env.message_boxes].Buttons[1].OnClicked()
    eq("SL30 its Yes sells", #W.sales, 1)
    sl_settle(env, view)
    -- Closed cannot be read.
    W.sellable(W.P.knife, 0)
    env.now = env.now + 10
    sl_settle(env, view)
    sl_click(view, "divingknife", 0, "qm_sell_more")
    sl_settle(env, view)
    view.sell.confirm.OnClicked()
    local bad = env.message_boxes[#env.message_boxes]
    rawset(bad, "Closed", nil)
    setmetatable(bad, { __index = function(_, k)
        if k == "Closed" then error("simulated Closed failure", 0) end
        return nil
    end, })
    view.sell.confirm.OnClicked()
    eq("SL30 Closed unreadable: one box open, the new one", #env.open_boxes .. "/" .. tostring(env.open_boxes[1] ~= bad),
        "1/true")
    -- Closed unreadable and Close throwing too: no second box, said once.
    local stuck = env.open_boxes[1]
    rawset(stuck, "Closed", nil)
    rawset(stuck, "Close", nil)
    setmetatable(stuck, { __index = function(_, k)
        if k == "Closed" then error("simulated Closed failure", 0) end
        if k == "Close" then return function() error("simulated Close failure", 0) end end
        return nil
    end, })
    local boxes = #env.message_boxes
    view.sell.confirm.OnClicked()
    view.sell.confirm.OnClicked()
    eq("SL30 unreadable and will not close: no second box", #env.message_boxes - boxes .. "/" .. #env.open_boxes, "0/1")
    eq("SL30 said once", qm_count_logs(env, "could not be read or closed"), 1)
end)

-- Two stores, each buying one item type only: the armory knives at 40 (sold first: stores go by identifier), the
-- city store revolvers at 120. 3 knives and 2 revolvers, all in the cart, the Sell tab open.
local function sl_two_stores(opts)
    local env = new_env({ multiplayer = opts ~= nil and opts.multiplayer == true, })
    env.load_mod()
    local W = sl_world(env)
    if env.is_mp then Game.ServerSettings = { AllowRemoteCampaignInteractions = true, } end
    local armory = env.new_store_info("merchantarmory", 1000)
    armory.DisplayName = RawLString("Armory")
    armory._prices = { divingknife = 40, revolver = 0, }
    env.add_store(armory)
    W.info._prices = { divingknife = 0, }
    W.armory = armory
    W.knives, W.revolvers = {}, {}
    for i = 1, 3 do W.knives[i] = W.sellable(W.P.knife, 0) end
    for i = 1, 2 do W.revolvers[i] = W.sellable(W.P.revolver, 0) end
    qm_think(env)
    local view = sl_view(W)
    sl_open(env, view)
    sl_click(view, "divingknife", 0, "qm_sell_all")
    sl_click(view, "revolver", 0, "qm_sell_all")
    sl_settle(env, view)
    return env, W, view
end

-- Makes W's SellItems mirror throw on its nth call (before the game sells anything).
local function sl_fail_call(W, n)
    local inner = W.w.cm_raw.SellItems
    local calls = 0
    W.w.cm_raw.SellItems = function(...)
        calls = calls + 1
        if calls == n then error("simulated failure on call " .. n, 0) end
        return inner(...)
    end
end

run_test("SL31 a sale that stops part way says what sold before the stop: the count and the money, then that it "
    .. "stopped; the sold lines leave the cart; selling stays off", function()
    local env, W, view = sl_two_stores()
    sl_fail_call(W, 2)
    view.sell.confirm.OnClicked()
    env.message_boxes[#env.message_boxes].Buttons[1].OnClicked()
    eq("SL31 the first store's part sold", W.sales[1].store .. ":" .. W.sales[1].items .. "/" .. W.armory.Balance,
        "merchantarmory:divingknife:3/880")
    eq("SL31 said: what sold, then the stop", env.messages[#env.messages].text,
        "Sold 3 items for 120 mk, then the sale stopped. See the console (F3).")
    eq("SL31 logged once", qm_count_logs(env, "Sell", "simulated failure on call 2"), 1)
    local cart = Quartermaster.sell_tab.get_sell().cart
    eq("SL31 the sold line left the cart; the other kept", tostring(cart[sl_key("divingknife", 0)]) .. "/"
        .. tostring(cart[sl_key("revolver", 0)]), "nil/2")
    qm_frame(env)
    eq("SL31 selling off", tostring(view.tab_buttons.sell.Enabled) .. "/" .. view.tab, "false/manifest")
    -- A failure before anything sold: the plain message, the cart kept.
    env, W, view = sl_two_stores()
    sl_fail_call(W, 1)
    view.sell.confirm.OnClicked()
    env.message_boxes[#env.message_boxes].Buttons[1].OnClicked()
    eq("SL31 nothing sold: the plain message", env.messages[#env.messages].text, "The sale stopped. See the console (F3).")
    eq("SL31 nothing sold: the cart kept", tostring(Quartermaster.sell_tab.get_sell().cart[sl_key("divingknife", 0)]), "3")
end)

run_test("SL32 multiplayer: a sale whose copies did not all get their ID is unsteered: one campaign-state send for it, "
    .. "then nothing more that frame (no crate put back, no further store); said and logged", function()
    -- A fourth knife, not in the cart, and 2 knives in the store screen's crate for the armory: after the sale 1 is
    -- still sellable, so 1 would be put back.
    local function with_crate(env, W, view)
        W.sellable(W.P.knife, 0)
        W.w.modify_crate(W.w.cm_raw._sub_crate, "merchantarmory", W.P.knife, 2)
        env.now = env.now + 10
        sl_settle(env, view)
    end
    local env, W, view = sl_two_stores({ multiplayer = true, })
    local function crate()
        local pi = W.w.cm_raw.GetSubCrateItem("merchantarmory", W.P.knife)
        return pi ~= nil and pi.Quantity or 0
    end
    with_crate(env, W, view)
    env.fail_set_item_id = true
    local sends = #env.all_sends
    view.sell.confirm.OnClicked()
    env.message_boxes[#env.message_boxes].Buttons[1].OnClicked()
    eq("SL32 one store's SellItems only", #W.sales .. ":" .. W.sales[1].store, "1:merchantarmory")
    eq("SL32 exactly one send", #env.all_sends - sends, 1)
    eq("SL32 the crate not put back", crate(), 0)
    eq("SL32 the console: unsteered, why", qm_count_logs(env, "went through unsteered", "not all marked"), 1)
    eq("SL32 said: sent, then the stop", env.messages[#env.messages].text,
        "Sale sent: 3 items for 120 mk, then the sale stopped. See the console (F3).")
    qm_frame(env)
    eq("SL32 selling off", view.tab_buttons.sell.Enabled, false)
    -- Every copy marked (the normal path): steered, the crate put back and sent again, the second store sells.
    env, W, view = sl_two_stores({ multiplayer = true, })
    with_crate(env, W, view)
    sends = #env.all_sends
    view.sell.confirm.OnClicked()
    env.message_boxes[#env.message_boxes].Buttons[1].OnClicked()
    eq("SL32 marked: both stores, sends after each and the crate", #W.sales .. "/" .. (#env.all_sends - sends), "2/3")
end)

run_test("SL33 before SellItems the copies' order is tried on the records just read (no extra game call): one that "
    .. "throws sells nothing for that store and says so", function()
    local env, W, view = sl_two_stores()
    local qm_core = Quartermaster.core
    local real = qm_core.order_items_for_sale
    local tried = nil
    qm_core.order_items_for_sale = function(records, targets, choices)
        if targets.revolver ~= nil then
            local pids = {}
            for _, rec in ipairs(records) do pids[#pids + 1] = rec.prefab_id end
            tried = table.concat(pids, ",")
            error("simulated ordering failure", 0)
        end
        return real(records, targets, choices)
    end
    -- One knife left out of the cart, so the city part's read still holds a knife.
    sl_click(view, "divingknife", 0, "qm_sell_less")
    sl_settle(env, view)
    local reads = W.reads
    view.sell.confirm.OnClicked()
    env.message_boxes[#env.message_boxes].Buttons[1].OnClicked()
    qm_core.order_items_for_sale = real
    eq("SL33 the armory sold, the city store nothing (no SellItems)", #W.sales .. ":" .. W.sales[1].store, "1:merchantarmory")
    eq("SL33 no revolver sold", tostring(W.revolvers[1].Removed) .. "/" .. tostring(W.revolvers[2].Removed) .. "/"
        .. W.info.Balance, "false/false/10000")
    eq("SL33 logged once, why", qm_count_logs(env, "Sell", "could not be put in the order picked",
        "simulated ordering failure"), 1)
    eq("SL33 said", env.messages[#env.messages].text,
        "Sold 2 items for 80 mk, then the sale stopped. See the console (F3).")
    -- Reads: one before each store's part, one inside the armory's SellItems; none for the dry run.
    eq("SL33 no extra list call", W.reads - reads, 3)
    eq("SL33 the dry run had the city part's copies only", tried, "revolver,revolver")
end)

run_test("SL34 multiplayer: a crate put-back that fails part way still sends the campaign state for what it put back",
    function()
    local env = new_env({ multiplayer = true, })
    env.load_mod()
    local W = sl_world(env)
    Game.ServerSettings = { AllowRemoteCampaignInteractions = true, }
    for _ = 1, 3 do W.sellable(W.P.knife, 0) end
    for _ = 1, 3 do W.sellable(W.P.wire, 0) end
    W.w.modify_crate(W.w.cm_raw._sub_crate, "merchantcity", W.P.knife, 2)
    W.w.modify_crate(W.w.cm_raw._sub_crate, "merchantcity", W.P.wire, 2)
    local real = W.w.cm_raw.ModifyItemQuantityInSubSellCrate
    local calls = 0
    W.w.cm_raw.ModifyItemQuantityInSubSellCrate = function(...)
        calls = calls + 1
        if calls == 2 then error("simulated crate failure", 0) end
        return real(...)
    end
    qm_think(env)
    local view = sl_view(W)
    sl_open(env, view)
    sl_click(view, "divingknife", 0, "qm_sell_more")
    sl_click(view, "wire", 0, "qm_sell_more")
    sl_settle(env, view)
    local sends = #env.all_sends
    view.sell.confirm.OnClicked()
    env.message_boxes[#env.message_boxes].Buttons[1].OnClicked()
    eq("SL34 the put-back failed part way", calls .. "/" .. qm_count_logs(env, "Sell.crate", "simulated crate failure"),
        "2/1")
    eq("SL34 sent after the sale and after the part put back", #env.all_sends - sends, 2)
    eq("SL34 the sale kept", env.messages[#env.messages].text, "Sale sent: 2 items for 60 mk. The server confirms it.")
    -- The very first crate call throws (the game may have changed the crate before throwing): sent again all the same.
    env = new_env({ multiplayer = true, })
    env.load_mod()
    W = sl_world(env)
    Game.ServerSettings = { AllowRemoteCampaignInteractions = true, }
    for _ = 1, 3 do W.sellable(W.P.knife, 0) end
    W.w.modify_crate(W.w.cm_raw._sub_crate, "merchantcity", W.P.knife, 2)
    calls = 0
    W.w.cm_raw.ModifyItemQuantityInSubSellCrate = function()
        calls = calls + 1
        error("simulated first crate failure", 0)
    end
    qm_think(env)
    view = sl_view(W)
    sl_open(env, view)
    sl_click(view, "divingknife", 0, "qm_sell_more")
    sl_settle(env, view)
    sends = #env.all_sends
    view.sell.confirm.OnClicked()
    env.message_boxes[#env.message_boxes].Buttons[1].OnClicked()
    eq("SL34 the first crate call threw", calls, 1)
    eq("SL34 sent after the sale and after the failed put-back", #env.all_sends - sends, 2)
end)


run_test("SL35 multiplayer: a sale that went through unsteered is still sent, once", function()
    local env = new_env({ multiplayer = true, })
    env.load_mod()
    local W = sl_world(env)
    Game.ServerSettings = { AllowRemoteCampaignInteractions = true, }
    for _ = 1, 3 do W.sellable(W.P.knife, 0) end
    qm_think(env)
    local view = sl_view(W)
    sl_open(env, view)
    sl_click(view, "divingknife", 0, "qm_sell_more")
    sl_settle(env, view)
    env.patches["Barotrauma.CargoManager.SellItems.Before"] = nil
    local sends = #env.all_sends
    view.sell.confirm.OnClicked()
    env.message_boxes[#env.message_boxes].Buttons[1].OnClicked()
    eq("SL35 sold unsteered, sent once", #W.sales .. "/" .. (#env.all_sends - sends), "1/1")
    eq("SL35 said", env.messages[#env.messages].text,
        "Sale sent: 1 items for 50 mk, then the sale stopped. See the console (F3).")
end)

run_test("SL36 two stores at equal prices: everything to the store listed first (by identifier) while it can pay",
    function()
    local env = new_env({ multiplayer = false, })
    env.load_mod()
    local W = sl_world(env)
    local armory = env.new_store_info("merchantarmory", 1000)
    armory.DisplayName = RawLString("Armory")
    env.add_store(armory)
    for _ = 1, 3 do W.sellable(W.P.knife, 0) end
    qm_think(env)
    local view = sl_view(W)
    sl_open(env, view)
    sl_click(view, "divingknife", 0, "qm_sell_all")
    sl_settle(env, view)
    eq("SL36 shown: the first store", sl_line_text(view, "divingknife", 0), "Normal|3|50 mk|Armory|3|150 mk")
    view.sell.confirm.OnClicked()
    env.message_boxes[#env.message_boxes].Buttons[1].OnClicked()
    eq("SL36 sold there", #W.sales .. ":" .. W.sales[1].store .. ":" .. W.sales[1].items, "1:merchantarmory:divingknife:3")
end)

run_test("SL37 a new read with fewer copies cuts the cart to them; a line gone leaves it", function()
    local env = new_env({ multiplayer = false, })
    env.load_mod()
    local W = sl_world(env)
    local k1 = W.sellable(W.P.knife, 0)
    for _ = 2, 3 do W.sellable(W.P.knife, 0) end
    local r = W.sellable(W.P.revolver, 0)
    qm_think(env)
    local view = sl_view(W)
    sl_open(env, view)
    sl_click(view, "divingknife", 0, "qm_sell_all")
    sl_click(view, "revolver", 0, "qm_sell_all")
    sl_settle(env, view)
    k1.Removed, r.Removed = true, true
    env.now = env.now + 10
    sl_settle(env, view)
    local cart = Quartermaster.sell_tab.get_sell().cart
    eq("SL37 cut to 2; the revolver's line gone", tostring(cart[sl_key("divingknife", 0)]) .. "/"
        .. tostring(cart[sl_key("revolver", 0)]), "2/nil")
    eq("SL37 the footer", sl_footer(view), "Cart: 2 items, 100 mk")
end)

run_test("SL38 a Confirm whose copies are gone at Yes sells nothing, keeps the cart and says the offer changed", function()
    local env = new_env({ multiplayer = false, })
    env.load_mod()
    local W = sl_world(env)
    local k1, k2 = W.sellable(W.P.knife, 0), W.sellable(W.P.knife, 0)
    qm_think(env)
    local view = sl_view(W)
    sl_open(env, view)
    sl_click(view, "divingknife", 0, "qm_sell_all")
    sl_settle(env, view)
    view.sell.confirm.OnClicked()
    k1.Removed, k2.Removed = true, true
    env.message_boxes[#env.message_boxes].Buttons[1].OnClicked()
    eq("SL38 nothing sold, said", #W.sales .. "/" .. env.messages[#env.messages].text,
        "0/The offer changed, so nothing was sold. Click Sell again.")
    eq("SL38 the cart kept", tostring(Quartermaster.sell_tab.get_sell().cart[sl_key("divingknife", 0)]), "2")
end)

run_test("SL40 a list that reaches Lua as a table (MoonSharp's IList conversion) is read where it is, over frames",
    function()
    local env = new_env({ multiplayer = false, })
    env.load_mod()
    local W = sl_world(env)
    for i = 1, 250 do W.sellable(i % 2 == 0 and W.P.knife or W.P.wire, 0) end
    local real = W.w.cm_raw.GetSellableItemsFromSub
    local tables = 0
    W.w.cm_raw.GetSellableItemsFromSub = function()
        local list = {}
        for item in Quartermaster.shared.iter_clr(real()) do list[#list + 1] = item end
        tables = tables + 1
        return list
    end
    qm_think(env)
    local view = sl_view(W)
    local frames = sl_open(env, view)
    check("SL40 a table list", tables >= 1)
    check("SL40 over frames", frames > 250 / Quartermaster.sell_tab.sell.ITEMS_PER_FRAME, tostring(frames))
    local s = Quartermaster.sell_tab.get_sell()
    eq("SL40 every copy read", s.result.lines[sl_key("divingknife", 0)].count .. "/"
        .. s.result.lines[sl_key("wire", 0)].count, "125/125")
end)

run_test("SL39 a switch missing or whose lookup throws has its default (QuickSell and SellNeedsMerchant off), said "
    .. "once with the lookup's error; StoreQualityLines the same (on)", function()
    local env = new_env({ multiplayer = false, })
    env.settings.QuickSell = nil
    local real_try = ConfigService.TryGetConfig
    ConfigService.TryGetConfig = function(kind, package, name)
        if name == "SellNeedsMerchant" or name == "StoreQualityLines" then error("config store broken", 0) end
        return real_try(kind, package, name)
    end
    env.load_mod()
    eq("SL39 missing: said, off", qm_count_logs(env, "setting not found: QuickSell; treated as off."), 1)
    eq("SL39 lookup throws: said with its error, off", qm_count_logs(env,
        "reading the setting SellNeedsMerchant failed (config store broken); treated as off."), 1)
    eq("SL39 the store's switch: said with its error, on", qm_count_logs(env,
        "reading the setting StoreQualityLines failed (config store broken); treated as on."), 1)
    eq("SL39 not called missing", qm_count_logs(env, "setting not found: SellNeedsMerchant"), 0)
    local W = sl_world(env)
    W.sellable(W.P.knife, 0)
    qm_think(env)
    local view = sl_view(W)
    sl_open(env, view)
    eq("SL39 no merchant needed: the tab live", view.tab, "sell")
    eq("SL39 no quick buttons", sl_line(view, "divingknife", 0).FindChild("qm_sell_one", false), nil)
    -- StoreQualityLines missing: on, said.
    env = new_env({ multiplayer = false, })
    env.settings.StoreQualityLines = nil
    env.load_mod()
    eq("SL39 the store's switch missing: on, said", qm_count_logs(env, "setting not found: StoreQualityLines; treated as "
        .. "on."), 1)
    eq("SL39 the store on", Quartermaster.store.is_active(), true)
end)

-- Timing rework: one order for a sale, a click's texts over frames, rows built by time ---------------------------

-- Counts core.order_items_for_sale calls inside and outside the game's SellItems (W's mirror).
local function sl_count_orders(W)
    local qm_core = Quartermaster.core
    local real_order, real_sell = qm_core.order_items_for_sale, W.w.cm_raw.SellItems
    local counts = { inside = 0, outside = 0, }
    local inside = false
    qm_core.order_items_for_sale = function(...)
        if inside then counts.inside = counts.inside + 1 else counts.outside = counts.outside + 1 end
        return real_order(...)
    end
    W.w.cm_raw.SellItems = function(...)
        inside = true
        local ok, out = pcall(real_sell, ...)
        inside = false
        if not ok then error(out, 0) end
        return out
    end
    function counts.restore()
        qm_core.order_items_for_sale, W.w.cm_raw.SellItems = real_order, real_sell
    end
    return counts
end

-- A world with two knives of each of qualities 0 and 3, the cart the quality-3 line only; Confirm, Yes.
local function sl_pick_q3(env_opts, edit)
    local env = new_env(env_opts)
    env.load_mod()
    local W = sl_world(env)
    if env.is_mp then Game.ServerSettings = { AllowRemoteCampaignInteractions = true, } end
    local low, high = {}, {}
    for i = 1, 2 do low[i] = W.sellable(W.P.knife, 0) end
    for i = 1, 2 do high[i] = W.sellable(W.P.knife, 3) end
    W.sellable(W.P.wire, 0)
    qm_think(env)
    local view = sl_view(W)
    sl_open(env, view)
    sl_click(view, "divingknife", 3, "qm_sell_all")
    sl_settle(env, view)
    local counts = sl_count_orders(W)
    if edit ~= nil then edit(env, W) end
    view.sell.confirm.OnClicked()
    env.message_boxes[#env.message_boxes].Buttons[1].OnClicked()
    counts.restore()
    return env, W, counts, low, high
end

run_test("SL41 a tablet sale's copies are ordered once, before SellItems: the store's patch hands the game that order "
    .. "when it gets the same list (single player and multiplayer)", function()
    for _, mp in ipairs({ false, true, }) do
        local label = "SL41 " .. (mp and "multiplayer" or "single player")
        local env, W, counts, low, high = sl_pick_q3({ multiplayer = mp, })
        eq(label .. ": ordered before SellItems, not inside it", counts.outside .. "/" .. counts.inside, "1/0")
        eq(label .. ": one SellItems of 2 knives", #W.sales .. ":" .. W.sales[1].items, "1:divingknife:2")
        if not mp then
            eq(label .. ": the quality-3 copies sold", tostring(high[1].Removed) .. "/" .. tostring(high[2].Removed) .. "/"
                .. tostring(low[1].Removed) .. "/" .. tostring(low[2].Removed), "true/true/false/false")
        else
            local ids = {}
            for _, si in ipairs(W.w.cm_raw._sold_items.merchantcity or {}) do ids[#ids + 1] = tostring(si.ID) end
            table.sort(ids)
            local want = { tostring(high[1].ID), tostring(high[2].ID), }
            table.sort(want)
            eq(label .. ": the quality-3 copies' IDs on the sold entries", table.concat(ids, ","), table.concat(want, ","))
        end
        eq(label .. ": said", env.messages[#env.messages].text:match("(%d+) items"), "2")
        eq(label .. ": nothing logged", qm_count_logs(env, "unsteered"), 0)
    end
end)

run_test("SL42 a tablet sale whose list differs inside SellItems (another order, an item fewer), or that holds a recently "
    .. "sent ID back, is ordered by the patch as for any sale; still the copies picked", function()
    -- The game's list inside SellItems in reverse order, then with an item fewer (not one sold).
    for _, change in ipairs({ "reversed", "an item fewer", }) do
        local label = "SL42 " .. change
        local env, W, counts, low, high = sl_pick_q3({ multiplayer = false, }, function(_, W2)
            -- Changed after the mod's re-count, just before the game's SellItems builds its list.
            local real_sell = W2.w.cm_raw.SellItems
            W2.w.cm_raw.SellItems = function(...)
                if change == "reversed" then
                    local sub, n = W2.sub, #W2.sub
                    for i = 1, math.floor(n / 2) do sub[i], sub[n + 1 - i] = sub[n + 1 - i], sub[i] end
                else
                    for i, it in ipairs(W2.sub) do
                        if it.Prefab == W2.P.wire then
                            table.remove(W2.sub, i)
                            break
                        end
                    end
                end
                return real_sell(...)
            end
        end)
        eq(label .. ": ordered before SellItems and again inside it", counts.outside .. "/" .. counts.inside, "1/1")
        eq(label .. ": the quality-3 copies sold", tostring(high[1].Removed) .. "/" .. tostring(high[2].Removed) .. "/"
            .. tostring(low[1].Removed) .. "/" .. tostring(low[2].Removed), "true/true/false/false")
        eq(label .. ": nothing logged", qm_count_logs(env, "unsteered"), 0)
        check(label .. ": sold", #W.sales == 1)
    end
    -- Multiplayer, two stores: the first store's sale is sent, so its IDs are held back for a while
    -- (core.get_active_recently_sold); the second store's part is then ordered by the patch.
    local env, W = sl_two_stores({ multiplayer = true, })
    local counts = sl_count_orders(W)
    local view = sl_view(W)
    view.sell.confirm.OnClicked()
    env.message_boxes[#env.message_boxes].Buttons[1].OnClicked()
    counts.restore()
    eq("SL42 multiplayer, IDs held back: the second part ordered inside SellItems", counts.outside .. "/" .. counts.inside
        .. "/" .. #W.sales, "2/1/2")
    eq("SL42 multiplayer: nothing logged", qm_count_logs(env, "unsteered"), 0)
end)

-- A Sell world of 24 item types in 3 qualities (72 lines, 4 copies each) and two stores short of cash, so a full cart
-- leaves copies out.
local function sl_mid_world(env)
    local W = sl_world(env, { balance = 700, })
    local armory = env.new_store_info("merchantarmory", 500)
    armory.DisplayName = RawLString("Armory")
    env.add_store(armory)
    W.armory = armory
    W.mid = {}
    for t = 1, 24 do
        local id = string.format("miditem%02d", t)
        local p = W.prefab(id, string.format("Mid Item %02d", t), QM_CAT.Equipment)
        p._price = 50 + t
        if t % 3 ~= 0 then armory._prices[id] = 40 + 2 * t end
        W.mid[t] = p
    end
    for i = 0, 287 do W.sellable(W.mid[i % 24 + 1], math.floor(i / 24) % 3) end
    return W
end

-- Every row's and line's texts and the footer, as shown.
local function sl_snapshot(view)
    local out = { sl_footer(view), }
    for _, c in ipairs(view.sell.list.Content._children) do
        local ud = tostring(c.UserData)
        local texts = { ud, }
        for _, child in ipairs(c._children or {}) do
            if child.Text ~= nil then texts[#texts + 1] = qm_block_text(child, true) end
            if child.Enabled ~= nil then texts[#texts + 1] = tostring(child.Enabled) end
        end
        out[#out + 1] = table.concat(texts, "|")
    end
    return table.concat(out, "\n")
end

run_test("SL43 after any clicks, the rows, lines and footer once settled are what a full recompute shows (random carts, "
    .. "seeded)", function()
    local env = new_env({ multiplayer = false, })
    env.load_mod()
    local W = sl_mid_world(env)
    qm_think(env)
    local view = sl_view(W)
    sl_open(env, view)
    math.randomseed(4242)
    local line_buttons = { "qm_sell_more", "qm_sell_less", "qm_sell_all", "qm_sell_none", }
    local row_buttons = { "qm_sell_row_more", "qm_sell_row_less", "qm_sell_row_all", "qm_sell_row_none", }
    local left_out = 0
    for round = 1, 25 do
        for _ = 1, math.random(1, 6) do
            local t = math.random(1, 24)
            local pid = W.mid[t].Identifier
            local r = math.random(1, 20)
            if r <= 10 then
                sl_click(view, pid, math.random(0, 2), line_buttons[math.random(1, 4)])
            elseif r <= 19 then
                sl_row_click(view, pid, row_buttons[math.random(1, 4)])
            else
                view.sell.clear.OnClicked()
            end
            if math.random(1, 3) == 1 then qm_frame(env) end
        end
        sl_settle(env, view)
        local shown = sl_snapshot(view)
        -- A full recompute: every row and line built again from scratch (a new width rebuilds them).
        view.sell.width = -1
        sl_settle(env, view)
        local full = sl_snapshot(view)
        eq("SL43 round " .. round .. ": settled = full recompute", shown, full)
        local s = Quartermaster.sell_tab.get_sell()
        local counts = {}
        for pid, group in pairs(s.result.by_pid) do counts[pid] = group.count_by_variant end
        local alloc = Quartermaster.sell_tab.sell.allocate(Quartermaster.sell_tab.sell.clamp_lines(s.result.order, s.cart, counts),
            Quartermaster.sell_tab.sell.alloc_stores(s.result))
        eq("SL43 round " .. round .. ": the footer's count", sl_footer(view):match("Cart: (%d+) items"),
            tostring(alloc.count))
        for _, share in pairs(alloc.lines) do
            if share.short > 0 then left_out = left_out + 1 end
        end
    end
    check("SL43 some carts left copies out", left_out > 0, tostring(left_out))
end)

run_test("SL44 a click's work a frame is bounded by the Sell budget (on the mod's clock): the clicked row and the footer "
    .. "right in the next frame, every other row within a few", function()
    local env = new_env({ multiplayer = false, })
    env.load_mod()
    local tablet = Quartermaster.tablet
    local W = sl_mid_world(env)
    qm_think(env)
    local view = sl_view(W)
    sl_open(env, view)
    for t = 1, 24 do sl_row_click(view, W.mid[t].Identifier, "qm_sell_row_all") end
    sl_settle(env, view)
    local full_cart = sl_snapshot(view)
    -- The mod's clock: 1 ms for every field written or component built in the Sell panel.
    local writes = sl_count_writes(env, view.sell.panel)
    local real_clock = tablet.clock
    tablet.clock = function() return writes() * 0.001 end
    -- Clear: every row and line changes.
    view.sell.clear.OnClicked()
    local per_frame, before = {}, writes()
    qm_frame(env)
    local frames = 1
    per_frame[1] = writes() - before
    eq("SL44 the footer right in the next frame", sl_footer(view):match("Cart: (%d+) items"), "0")
    repeat
        before = writes()
        qm_frame(env)
        frames = frames + 1
        per_frame[frames] = writes() - before
        assert(frames < 500, "never settled")
    until not view.sell.dirty
    local worst = 0
    for _, n in ipairs(per_frame) do worst = math.max(worst, n) end
    -- The budget (3 ms) plus one item type's row and lines (one item type at least a frame).
    check("SL44 bounded a frame", worst <= 3 + 40, tostring(worst))
    check("SL44 over several frames", frames >= 5, tostring(frames))
    -- A line's more on a full cart: the clicked line right in the next frame.
    for t = 1, 24 do sl_row_click(view, W.mid[t].Identifier, "qm_sell_row_all") end
    sl_settle(env, view)
    eq("SL44 the full cart shown as before", sl_snapshot(view), full_cart)
    local pid = W.mid[24].Identifier
    sl_click(view, pid, 2, "qm_sell_less")
    qm_frame(env)
    local next_frame = sl_line_text(view, pid, 2)
    sl_settle(env, view)
    eq("SL44 the clicked line right in the next frame", next_frame, sl_line_text(view, pid, 2))
    tablet.clock = real_clock
end)

run_test("SL45 the Sell list's rows are built by time (SELL_FRAME_BUDGET on the mod's clock), one at least a frame, as "
    .. "well as at most ROWS_PER_FRAME", function()
    local env = new_env({ multiplayer = false, })
    env.load_mod()
    local tablet = Quartermaster.tablet
    local W = sl_mid_world(env)
    qm_think(env)
    local view = sl_view(W)
    local function open_counting(step)
        local t = 0
        tablet.clock = function()
            t = t + step
            return t
        end
        view.sell.width = -1
        local most, frames = 0, 0
        repeat
            local before = 0
            for _ in pairs(view.sell.entries) do before = before + 1 end
            qm_frame(env)
            frames = frames + 1
            local after = 0
            for _ in pairs(view.sell.entries) do after = after + 1 end
            most = math.max(most, after - before)
            assert(frames < 2000, "never settled")
        until Quartermaster.sell_tab.get_sell().result ~= nil and not view.sell.dirty
        local built = 0
        for _ in pairs(view.sell.entries) do built = built + 1 end
        return most, built, frames
    end
    sl_open(env, view)
    local most, built = open_counting(0.001)
    check("SL45 1 ms a clock reading: a few rows a frame, under ROWS_PER_FRAME", most >= 1 and most <= 4, tostring(most))
    eq("SL45 every row and line built", built, 24 + 72)
    most, built = open_counting(0.01)
    eq("SL45 10 ms a clock reading: one a frame", most, 1)
    eq("SL45 still every row and line", built, 24 + 72)
    tablet.clock = os.clock
end)

run_test("SL49 a read's prices are bounded by the mod's clock too: about READ_BUDGET of prices a frame, one at least",
    function()
    local env = new_env({ multiplayer = false, })
    env.load_mod()
    local sell = Quartermaster.sell_tab.sell
    local W = sl_mid_world(env)
    qm_think(env)
    local view = sl_view(W)
    sl_open(env, view)
    local frames_in = {}
    local real_step = sell.read_step
    sell.read_step = function(r, ...)
        local phase = r.phase
        frames_in[phase] = (frames_in[phase] or 0) + 1
        return real_step(r, ...)
    end
    -- Each reading of the clock 0.5 ms after the last: about four prices in 2 ms.
    local t = 0
    sell.clock = function()
        t = t + 0.0005
        return t
    end
    env.now = env.now + 100
    sl_settle(env, view)
    sell.read_step = real_step
    -- 24 item types and two stores: 48 prices, under PRICES_PER_FRAME (60), so only the clock spreads them.
    check("SL49 the prices over many frames", (frames_in.prices or 0) >= 48 / 5, tostring(frames_in.prices))
    eq("SL49 every price read", Quartermaster.sell_tab.get_sell().result.prices[W.mid[3].Identifier].merchantcity, 53)
end)

run_test("SL46 multiplayer: a store's sale whose campaign-state send throws is still counted: the message says it sold "
    .. "here but could not be sent; selling stops; its lines leave the cart", function()
    local env, W, view = sl_two_stores({ multiplayer = true, })
    local real_send = env.send_campaign_state
    local calls = 0
    env.send_campaign_state = function(...)
        calls = calls + 1
        if calls == 1 then error("simulated send failure", 0) end
        return real_send(...)
    end
    view.sell.confirm.OnClicked()
    env.message_boxes[#env.message_boxes].Buttons[1].OnClicked()
    env.send_campaign_state = real_send
    eq("SL46 the first store's part sold", #W.sales .. ":" .. W.sales[1].store .. "/" .. W.armory.Balance,
        "1:merchantarmory/880")
    eq("SL46 said: sold here, not sent", env.messages[#env.messages].text,
        "Sold 3 items for 120 mk here, but the sale could not be sent to the server. See the console (F3).")
    eq("SL46 logged once, with its cause", qm_count_logs(env, "Sell", "the sale could not be sent to the server",
        "simulated send failure"), 1)
    eq("SL46 sent once only (the failed one): nothing more sold or sent", calls .. "/" .. #W.sales, "1/1")
    local cart = Quartermaster.sell_tab.get_sell().cart
    eq("SL46 the sold line left the cart; the other kept", tostring(cart[sl_key("divingknife", 0)]) .. "/"
        .. tostring(cart[sl_key("revolver", 0)]), "nil/2")
    eq("SL46 selling off for the load", Quartermaster.sell_tab.sell.is_available(), false)
end)

run_test("SL46b multiplayer: a sale the game made before an error, whose send throws too: said as sold here but not "
    .. "sent, both causes logged once; its lines leave the cart", function()
    local env, W, view = sl_two_stores({ multiplayer = true, })
    local real_send = env.send_campaign_state
    local calls = 0
    env.send_campaign_state = function()
        calls = calls + 1
        error("simulated send failure", 0)
    end
    -- The game sells the first store's entry, then throws.
    local inner = W.w.cm_raw.SellItems
    W.w.cm_raw.SellItems = function(sid, list, mode)
        inner(sid, list, mode)
        error("simulated failure after the sale", 0)
    end
    view.sell.confirm.OnClicked()
    env.message_boxes[#env.message_boxes].Buttons[1].OnClicked()
    W.w.cm_raw.SellItems = inner
    env.send_campaign_state = real_send
    eq("SL46b one store's part sold, one send tried", #W.sales .. "/" .. calls, "1/1")
    eq("SL46b said: sold here, not sent", env.messages[#env.messages].text,
        "Sold 3 items for 120 mk here, but the sale could not be sent to the server. See the console (F3).")
    eq("SL46b logged once, with both causes", qm_count_logs(env, "Sell", "simulated failure after the sale",
        "the sale could not be sent to the server", "simulated send failure"), 1)
    local cart = Quartermaster.sell_tab.get_sell().cart
    eq("SL46b the sold line left the cart; the other kept", tostring(cart[sl_key("divingknife", 0)]) .. "/"
        .. tostring(cart[sl_key("revolver", 0)]), "nil/2")
end)

run_test("SL47 a store's part that stops after the game sold some of its entries: only the lines that sold leave the "
    .. "cart", function()
    local env = new_env({ multiplayer = false, })
    env.load_mod()
    local W = sl_world(env)
    for _ = 1, 3 do W.sellable(W.P.knife, 0) end
    W.sellable(W.P.knife, 3)
    for _ = 1, 2 do W.sellable(W.P.revolver, 0) end
    qm_think(env)
    local view = sl_view(W)
    sl_open(env, view)
    sl_click(view, "divingknife", 0, "qm_sell_all")
    sl_click(view, "divingknife", 3, "qm_sell_all")
    sl_click(view, "revolver", 0, "qm_sell_all")
    sl_settle(env, view)
    -- The game sells the first entry (the knives) and then throws.
    local inner = W.w.cm_raw.SellItems
    W.w.cm_raw.SellItems = function(sid, list, mode)
        inner(sid, { list[1], }, mode)
        error("simulated failure after the first entry", 0)
    end
    view.sell.confirm.OnClicked()
    env.message_boxes[#env.message_boxes].Buttons[1].OnClicked()
    W.w.cm_raw.SellItems = inner
    eq("SL47 said: the knives sold, then the stop", env.messages[#env.messages].text:match("^Sold (%d+) items"), "4")
    local cart = Quartermaster.sell_tab.get_sell().cart
    eq("SL47 the knives' lines left the cart; the revolvers' kept", tostring(cart[sl_key("divingknife", 0)]) .. "/"
        .. tostring(cart[sl_key("divingknife", 3)]) .. "/" .. tostring(cart[sl_key("revolver", 0)]), "nil/nil/2")
    -- Part of an entry: the game sells 2 of the 4 knives asked, then throws. The copies go in pick order (the Normal
    -- line first), so the Normal line keeps 1 and the Masterwork line its knife.
    env = new_env({ multiplayer = false, })
    env.load_mod()
    W = sl_world(env)
    for _ = 1, 3 do W.sellable(W.P.knife, 0) end
    W.sellable(W.P.knife, 3)
    qm_think(env)
    view = sl_view(W)
    sl_open(env, view)
    sl_click(view, "divingknife", 0, "qm_sell_all")
    sl_click(view, "divingknife", 3, "qm_sell_all")
    sl_settle(env, view)
    inner = W.w.cm_raw.SellItems
    W.w.cm_raw.SellItems = function(sid, list, mode)
        inner(sid, { env.new_purchased_item(list[1].ItemPrefab, 2), }, mode)
        error("simulated failure part way through an entry", 0)
    end
    view.sell.confirm.OnClicked()
    env.message_boxes[#env.message_boxes].Buttons[1].OnClicked()
    W.w.cm_raw.SellItems = inner
    cart = Quartermaster.sell_tab.get_sell().cart
    eq("SL47 part of an entry: 2 of the Normal line sold, the rest kept", tostring(cart[sl_key("divingknife", 0)])
        .. "/" .. tostring(cart[sl_key("divingknife", 3)]), "1/1")
end)

run_test("SL48 a periodic read that differs from what is shown only in one store's cash, one price, a label, the count "
    .. "left out, or a price that appears or goes is shown", function()
    local env, W, view = sl_two_stores()
    local sell = Quartermaster.sell_tab.sell
    local store = Quartermaster.store
    local function read_again()
        local before = Quartermaster.sell_tab.get_sell().result
        env.now = env.now + sell.READ_INTERVAL + 0.1
        sl_settle(env, view)
        return Quartermaster.sell_tab.get_sell().result ~= before
    end
    eq("SL48 nothing changed: kept", read_again(), false)
    W.armory.Balance = W.armory.Balance - 1
    eq("SL48 one store's cash: shown", read_again(), true)
    W.armory._prices.divingknife = 41
    eq("SL48 one price: shown", read_again(), true)
    eq("SL48 the new price on the line", sl_line_text(view, "divingknife", 0):match("^[^|]*|[^|]*|([^|]*)"), "41 mk")
    local real_variant = store.item_variant
    store.item_variant = function(item)
        local pid, variant, label = real_variant(item)
        if pid == "revolver" then label = "Odd" end
        return pid, variant, label
    end
    eq("SL48 a label: shown", read_again(), true)
    eq("SL48 the new label on the line", sl_line_text(view, "revolver", 0):match("^([^|]*)"), "Odd")
    store.item_variant = real_variant
    read_again()
    sl_unreadable(W.sellable(W.P.wire, 0))
    eq("SL48 the count left out: shown", read_again(), true)
    W.armory._prices.revolver = 30
    eq("SL48 a price that appears: shown", read_again(), true)
    W.armory._prices.revolver = 0
    eq("SL48 a price that goes: shown", read_again(), true)
    eq("SL48 nothing changed again: kept", read_again(), false)
end)

-- The reviewer's tests (refuter of e3655bc): the plan's identity check at every position, a click landing mid-refresh,
-- one item type at least a refresh frame, and a part with a copy item_record left out.

run_test("SL50 a chosen copy replaced in the game's list by another copy (same length) inside SellItems: the patch "
    .. "orders again and sells the copy that is listed", function()
    local fresh, stale
    local _, _, counts = sl_pick_q3({ multiplayer = false, }, function(_, W2)
        local real_sell = W2.w.cm_raw.SellItems
        W2.w.cm_raw.SellItems = function(...)
            fresh = W2.sellable(W2.P.knife, 3)
            table.remove(W2.sub, #W2.sub)
            for i, it in ipairs(W2.sub) do
                if it.Prefab == W2.P.knife and it.Quality == 3 then
                    stale = it
                    W2.sub[i] = fresh
                    break
                end
            end
            return real_sell(...)
        end
    end)
    eq("SL50 ordered before SellItems and again inside it", counts.outside .. "/" .. counts.inside, "1/1")
    eq("SL50 the copy no longer listed is not sold; the listed one is", tostring(stale.Removed) .. "/"
        .. tostring(fresh.Removed), "false/true")
end)

run_test("SL51 a click while the texts are still being brought up to date restarts the refresh, the clicked row first; "
    .. "settled, every row is what a full recompute shows", function()
    local env = new_env({ multiplayer = false, })
    env.load_mod()
    local tablet = Quartermaster.tablet
    local W = sl_mid_world(env)
    qm_think(env)
    local view = sl_view(W)
    sl_open(env, view)
    for t = 1, 24 do sl_row_click(view, W.mid[t].Identifier, "qm_sell_row_all") end
    sl_settle(env, view)
    -- The mod's clock: 1 ms for every field written or component built in the Sell panel.
    local writes = sl_count_writes(env, view.sell.panel)
    local real_clock = tablet.clock
    tablet.clock = function() return writes() * 0.001 end
    -- Clear, one frame (the refresh is part way), then the first row's All, then settle.
    view.sell.clear.OnClicked()
    qm_frame(env)
    check("SL51 the refresh still running after one frame", view.sell.dirty == true)
    sl_row_click(view, W.mid[1].Identifier, "qm_sell_row_all")
    sl_settle(env, view)
    local shown = sl_snapshot(view)
    view.sell.width = -1
    sl_settle(env, view)
    eq("SL51 a second click mid-refresh: settled as a full recompute", shown, sl_snapshot(view))
    -- A full cart, Clear and the last row's All before a frame: after one frame the last row's line is right.
    for t = 1, 24 do sl_row_click(view, W.mid[t].Identifier, "qm_sell_row_all") end
    sl_settle(env, view)
    writes = sl_count_writes(env, view.sell.panel)
    view.sell.clear.OnClicked()
    local pid = W.mid[24].Identifier
    sl_row_click(view, pid, "qm_sell_row_all")
    qm_frame(env)
    check("SL51 still running", view.sell.dirty == true)
    local next_frame = sl_line_text(view, pid, 0)
    sl_settle(env, view)
    eq("SL51 the clicked row's line right in the next frame", next_frame, sl_line_text(view, pid, 0))
    tablet.clock = real_clock
end)

run_test("SL52 a refresh frame that starts past its budget still brings one item type up to date", function()
    local env = new_env({ multiplayer = false, })
    env.load_mod()
    local tablet = Quartermaster.tablet
    local W = sl_mid_world(env)
    qm_think(env)
    local view = sl_view(W)
    sl_open(env, view)
    for t = 1, 24 do sl_row_click(view, W.mid[t].Identifier, "qm_sell_row_all") end
    sl_settle(env, view)
    -- Every reading of the mod's clock a second later: each frame's budget has passed before its first item type.
    local t = 0
    local real_clock = tablet.clock
    tablet.clock = function()
        t = t + 1
        return t
    end
    -- A row's None: that item type is touched (brought up to date first), then the others.
    sl_row_click(view, W.mid[12].Identifier, "qm_sell_row_none")
    local frames = 0
    repeat
        qm_frame(env)
        frames = frames + 1
    until not view.sell.dirty or frames >= 100
    tablet.clock = real_clock
    eq("SL52 settled", view.sell.dirty, false)
    check("SL52 within one frame an item type", frames <= 24 + 2, tostring(frames))
    eq("SL52 the row emptied", sl_row_text(view, W.mid[12].Identifier):match("^(%d+)"), "0")
end)

run_test("SL59 a list's width does not follow its scroll bar: a Sell list long enough to show the bar is built once, not "
    .. "again each time the bar comes or goes", function()
    local env = new_env({ multiplayer = false, })
    env.load_mod()
    local W = sl_big_world(env)
    qm_think(env)
    local view = sl_view(W)
    -- A list box sized as the game sizes it (GUIListBox.cs:527-533, :1105-1109): the bar shows once the rows overflow
    -- (here: more than 40, more than one frame builds), and the content gives up the bar's width while the bar shows,
    -- or always with KeepSpaceForScrollBar.
    local function game_sized(list, full)
        local function size()
            local narrow = list.KeepSpaceForScrollBar == true or #list.Content._children > 40
            list.Content.Rect = { Width = narrow and full - 20 or full, Height = 400, }
        end
        function list.UpdateScrollBarSize()
            list.BarScroll = 0
            size()
        end
        size()
    end
    -- The Sell panel is built by the first click on its tab.
    view.tab_buttons.sell.OnClicked()
    game_sized(view.sell.list, 600)
    eq("SL59 both lists keep the bar's space", tostring(view.list.KeepSpaceForScrollBar) .. "/"
        .. tostring(view.sell.list.KeepSpaceForScrollBar), "true/true")
    local frames, widths, resets = 0, {}, 0
    repeat
        qm_frame(env)
        frames = frames + 1
        local w = view.sell.width
        if w ~= nil and widths[#widths] ~= w then
            widths[#widths + 1] = w
            resets = resets + 1
        end
        local s = Quartermaster.sell_tab.get_sell()
    until frames >= 1500 or (not s.reading and s.result ~= nil and not view.sell.dirty)
    eq("SL59 the list is done", view.sell.dirty, false)
    eq("SL59 built for one width", table.concat(widths, ","), "580")
    eq("SL59 every row and line shown", #view.sell.list.Content._children, 75 + 300)
    -- And it stays as built.
    local first = view.sell.list.Content._children[1]
    for _ = 1, 5 do qm_frame(env) end
    check("SL59 the same rows after more frames", view.sell.list.Content._children[1] == first and resets == 1)
end)

run_test("SL53 a store's part with a copy item_record leaves out gets no plan: the patch orders it inside SellItems as "
    .. "before", function()
    local store = Quartermaster.store
    local real_record = nil
    local _, W, counts, low, high = sl_pick_q3({ multiplayer = false, }, function(_, W2)
        -- The sale's re-count reads one quality-0 knife as no record (store.item_record's nil).
        local gone = nil
        for _, it in ipairs(W2.sub) do
            if it.Prefab == W2.P.knife and it.Quality == 0 then gone = it break end
        end
        store = Quartermaster.store
        real_record = store.item_record
        store.item_record = function(item, pid)
            if item == gone then return nil end
            return real_record(item, pid)
        end
    end)
    store.item_record = real_record
    eq("SL53 ordered before SellItems and again inside it", counts.outside .. "/" .. counts.inside, "1/1")
    eq("SL53 the quality-3 copies sold", tostring(high[1].Removed) .. "/" .. tostring(high[2].Removed) .. "/"
        .. tostring(low[2].Removed), "true/true/false")
    check("SL53 sold", #W.sales == 1)
end)

-- Suggest (B): the Sell tab's Suggest button fills the cart with surplus crafting materials -------------------------

-- A recipe as sell.new_recipe_scan reads it: FabricationRecipe.RequiredItems, a table from 1 (an IList), each a
-- RequiredItemByIdentifier ("id:x") or a RequiredItemByTag ("tag:x").
local function sg_recipe(items)
    local req = {}
    for i, spec in ipairs(items) do
        local kind, v = spec:match("^(%a+):(.+)$")
        if kind == "id" then
            req[i] = { _clr_type = "Barotrauma.FabricationRecipe+RequiredItemByIdentifier", ItemPrefabIdentifier = v, }
        else
            req[i] = { _clr_type = "Barotrauma.FabricationRecipe+RequiredItemByTag", Tag = v, }
        end
    end
    return { _clr_type = "Barotrauma.FabricationRecipe", RequiredItems = req, }
end

-- Gives prefab its recipes (ItemPrefab.FabricationRecipes, a table keyed by recipe hash: an IDictionary) and its tags
-- (ItemPrefab.Tags, a fresh callable iterator on each read, as MoonSharp's EnumerableWrapper), and lists it in
-- ItemPrefab.Prefabs.
local function sg_prefab(env, prefab, tags, recipes)
    if env.default_item_prefabs then env.item_prefabs, env.default_item_prefabs = {}, false end
    local by_hash = {}
    for i, r in ipairs(recipes or {}) do by_hash[7000 + i] = sg_recipe(r) end
    prefab.FabricationRecipes = by_hash
    local list = tags or {}
    setmetatable(prefab, { __index = function(_, k)
        if k == "Tags" then return make_iter(list) end
        return nil
    end, })
    env.item_prefabs[#env.item_prefabs + 1] = prefab
    return prefab
end

-- The Sell world with materials (QM_CAT.Material) the recipes use:
--   steel (tags munition_core, steelish): 3 recipes (by its identifier in two, one of them also by a tag, and by both
--     its tags in a third): keeps 8; copper: 9 recipes, keeps 16; fulgurium (Material and Alien): 40, keeps 64;
--   ore: a Material no recipe uses; wire: used by 30 recipes but Electrical; the knife: no category the rule takes.
-- Sellable: steel 2 x q0, 3 x q1, 7 x q3; copper 20 x q0; fulgurium 70 x q0; ore 30; wire 20; knife 3.
local SG_LONG_NAME = "Titanium-Aluminium Alloy Of A Name Far Too Long For Its Column"

local function sg_world(env)
    local W = sl_world(env)
    local P = W.P
    P.alloy = W.prefab("alloy", SG_LONG_NAME, QM_CAT.Material)
    P.steel = W.prefab("steel", "Steel Bar", QM_CAT.Material)
    P.copper = W.prefab("copper", "Copper", QM_CAT.Material)
    P.fulgurium = W.prefab("fulgurium", "Fulgurium", QM_CAT.Material + QM_CAT.Alien)
    P.ore = W.prefab("chalcopyrite", "Chalcopyrite", QM_CAT.Material)
    local recipes = {
        { "id:steel", "id:copper", },
        { "id:steel", "tag:munition_core", "id:steel", },
        { "tag:munition_core", "tag:steelish", },
        { "id:alloy", },
    }
    for _ = 1, 8 do recipes[#recipes + 1] = { "id:copper", } end
    for _ = 1, 40 do recipes[#recipes + 1] = { "id:fulgurium", "id:wire", } end
    local product = sg_prefab(env, W.prefab("product", "Product", QM_CAT.Weapon), {}, recipes)
    W.product = product
    sg_prefab(env, P.steel, { "smallitem", "munition_core", "steelish", })
    sg_prefab(env, P.copper, { "smallitem", })
    sg_prefab(env, P.fulgurium, { "smallitem", })
    sg_prefab(env, P.ore, { "smallitem", "ore", })
    sg_prefab(env, P.alloy, {})
    sg_prefab(env, P.wire, { "smallitem", })
    sg_prefab(env, P.knife, { "smallitem", "weapon", })
    -- Not every sellable type is in a recipe's product list: the revolver is only listed.
    sg_prefab(env, P.revolver, { "weapon", }, { { "id:revolverround", }, })
    local function add(p, q, n)
        for _ = 1, n do W.sellable(p, q) end
    end
    add(P.steel, 0, 2)
    add(P.steel, 1, 3)
    add(P.steel, 3, 7)
    add(P.copper, 0, 20)
    add(P.fulgurium, 0, 70)
    add(P.ore, 0, 30)
    add(P.wire, 0, 20)
    add(P.knife, 0, 3)
    add(P.alloy, 0, 1)
    return W
end

-- Frames until the recipe scan has ended.
local function sg_scan(env, view)
    local n = 0
    repeat
        qm_frame(env)
        n = n + 1
        assert(n < 2000, "the recipe scan never ended")
    until Quartermaster.sell_tab.get_sell().suggest == "done" or Quartermaster.sell_tab.get_sell().suggest == "failed"
    sl_settle(env, view)
    return n
end

-- The cart as "pid/variant=qty" lines, sorted.
local function sg_cart()
    local out = {}
    for key, qty in pairs(Quartermaster.sell_tab.get_sell().cart) do
        out[#out + 1] = key:gsub("\1", "/") .. "=" .. tostring(qty)
    end
    table.sort(out)
    return table.concat(out, ",")
end

-- The suggestion worked out here from the counts of copies and the keep levels, independently of the mod: per item
-- type, its copies over the keep level, taken from the lowest quality up.
local function sg_expected(copies, keeps)
    local out = {}
    for pid, by_q in pairs(copies) do
        local keep = keeps[pid]
        if keep ~= nil then
            local total, qs = 0, {}
            for q, n in pairs(by_q) do
                total = total + n
                qs[#qs + 1] = q
            end
            table.sort(qs)
            local left = math.max(0, total - keep)
            for _, q in ipairs(qs) do
                local take = math.min(left, by_q[q])
                if take > 0 then out[#out + 1] = pid .. "/" .. tostring(q) .. "=" .. tostring(take) end
                left = left - take
            end
        end
    end
    table.sort(out)
    return table.concat(out, ",")
end

local SG_COPIES = {
    steel = { [0] = 2, [1] = 3, [3] = 7, },
    copper = { [0] = 20, },
    fulgurium = { [0] = 70, },
    chalcopyrite = { [0] = 30, },
    wire = { [0] = 20, },
    divingknife = { [0] = 3, },
    alloy = { [0] = 1, },
}

-- Suggest's narrowed view (SV1): the button reads Show all; a click brings the whole list back (the cart kept).
local function sg_show_all(view)
    if view.sell.suggest.Text.Value == "Show all" then view.sell.suggest.OnClicked() end
end

local function sg_name_tip(view, pid)
    local name = sl_head(view, pid).FindChild("qm_sell_name", false)
    if not name.CanBeFocused or name.ToolTip == nil then return "" end
    return name.ToolTip.SanitizedValue
end

run_test("SG1 the keep levels: N >= 40 keeps 64, 20 to 39 keeps 32, 9 to 19 keeps 16, 1 to 8 keeps 8, none below 1; "
    .. "Less halves, More doubles, rounded up", function()
    local env = new_env({ multiplayer = false, })
    env.load_mod()
    local sell = Quartermaster.sell_tab.sell
    local out = {}
    for _, n in ipairs({ 0, 1, 8, 9, 19, 20, 39, 40, 53, 400, }) do out[#out + 1] = tostring(sell.keep_level(n, "Normal")) end
    eq("SG1 the tiers", table.concat(out, ","), "nil,8,8,16,16,32,32,64,64,64")
    out = {}
    for _, n in ipairs({ 1, 9, 20, 40, }) do out[#out + 1] = tostring(sell.keep_level(n, "Less")) end
    eq("SG1 Less: half", table.concat(out, ","), "4,8,16,32")
    out = {}
    for _, n in ipairs({ 1, 9, 20, 40, }) do out[#out + 1] = tostring(sell.keep_level(n, "More")) end
    eq("SG1 More: double", table.concat(out, ","), "16,32,64,128")
    eq("SG1 another scale: Normal", sell.keep_level(20, "Lots"), 32)
    eq("SG1 no count: none", sell.keep_level(nil, "Normal"), nil)
    -- Rounded up: a tier's half that is not whole.
    local tiers = sell.SUGGEST_TIERS
    sell.SUGGEST_TIERS = { { min = 1, keep = 9, }, }
    eq("SG1 half of 9 rounded up", sell.keep_level(1, "Less"), 5)
    sell.SUGGEST_TIERS = tiers
    -- The suggestion for one type: its copies over the level, lowest variant first; none without a level.
    local choice = sell.suggest_choice({ [0] = 2, [1] = 3, [3] = 7, }, 12, 8)
    eq("SG1 4 over 8, lowest first", tostring(choice[0]) .. "/" .. tostring(choice[1]) .. "/" .. tostring(choice[3] or 0),
        "2/2/0")
    eq("SG1 fewer than the level: none", next(sell.suggest_choice({ [0] = 5, }, 5, 8)), nil)
    eq("SG1 no level: none", next(sell.suggest_choice({ [0] = 5, }, 5, nil)), nil)
end)

run_test("SG2 the recipe scan: N counts each recipe once per type, by identifier or by a tag it has; only Material "
    .. "types are counted; the recipe classes registered", function()
    local env = new_env({ multiplayer = false, })
    env.load_mod()
    local W = sg_world(env)
    local sell = Quartermaster.sell_tab.sell
    local scan = sell.new_recipe_scan(function(p) return math.floor(p.Category / QM_CAT.Material) % 2 == 1 end)
    local frames = 0
    local checks = env.type_checks or 0
    repeat frames = frames + 1 until sell.recipe_scan_step(scan, nil)
    eq("SG2 one frame without a deadline", frames, 1)
    -- Required items told apart by LuaUserData.TypeOf, never IsTargetType (a type lookup by name each call).
    eq("SG2 no IsTargetType calls", (env.type_checks or 0) - checks, 0)
    local out = {}
    for pid, n in pairs(scan.counts) do out[#out + 1] = pid .. "=" .. n end
    table.sort(out)
    -- steel: recipes 1 and 2 by its identifier (2 twice, and by its tag: once), 3 by its tag: 3.
    eq("SG2 the counts, Material types only", table.concat(out, ","),
        "alloy=1,chalcopyrite=0,copper=9,fulgurium=40,steel=3")
    eq("SG2 every recipe read", scan.recipes, 53)
    for _, name in ipairs({ "Barotrauma.FabricationRecipe", "Barotrauma.FabricationRecipe+RequiredItemByIdentifier",
        "Barotrauma.FabricationRecipe+RequiredItemByTag", }) do
        check("SG2 registered " .. name, env.registered_types[name] == true)
    end
    -- A recipe that names a type in mixed case matches it (identifiers ignore case).
    env.item_prefabs = {}
    local mixed = W.prefab("Lead", "Lead", QM_CAT.Material)
    sg_prefab(env, mixed, {}, { { "id:LEAD", }, { "id:lead", }, })
    scan = sell.new_recipe_scan(function(p) return math.floor(p.Category / QM_CAT.Material) % 2 == 1 end)
    sell.recipe_scan_step(scan, nil)
    eq("SG2 case ignored", scan.counts.lead, 2)
end)

run_test("SG3 the recipe scan is spread over frames: at most SCAN_PER_FRAME types a frame, one a frame once the budget "
    .. "has passed, and never in a frame that reads what can be sold", function()
    local env = new_env({ multiplayer = false, })
    env.load_mod()
    local W = sg_world(env)
    local sell = Quartermaster.sell_tab.sell
    for i = 1, 120 do sg_prefab(env, W.prefab("filler" .. i, "Filler", QM_CAT.Misc)) end
    local types = #env.item_prefabs
    local is_mat = function(p) return math.floor(p.Category / QM_CAT.Material) % 2 == 1 end
    -- The clock never moves: the per-frame cap alone.
    local real_clock = sell.clock
    sell.clock = function() return 0 end
    local scan = sell.new_recipe_scan(is_mat)
    local frames, worst, before = 0, 0, 0
    repeat
        frames = frames + 1
        local done = sell.recipe_scan_step(scan, sell.clock() + sell.SCAN_BUDGET)
        worst = math.max(worst, scan.prefabs - before)
        before = scan.prefabs
    until done
    eq("SG3 at most SCAN_PER_FRAME a frame", worst, sell.SCAN_PER_FRAME)
    eq("SG3 frames", frames, math.ceil(types / sell.SCAN_PER_FRAME))
    -- Every reading a second later: past the budget at once, one type a frame.
    local t = 0
    sell.clock = function()
        t = t + 1
        return t
    end
    scan = sell.new_recipe_scan(is_mat)
    frames, worst, before = 0, 0, 0
    repeat
        frames = frames + 1
        local done = sell.recipe_scan_step(scan, sell.clock() + sell.SCAN_BUDGET)
        worst = math.max(worst, scan.prefabs - before)
        before = scan.prefabs
    until done
    eq("SG3 one type a frame past the budget", worst, 1)
    check("SG3 every type and Material counted, one unit a frame", frames >= types, tostring(frames))
    sell.clock = real_clock
    -- In the window: the scan and the read never share a frame.
    local frame_no, read_frames, scan_frames = 0, {}, {}
    local real_read, real_step = sell.read_step, sell.recipe_scan_step
    sell.read_step = function(...)
        read_frames[frame_no] = true
        return real_read(...)
    end
    sell.recipe_scan_step = function(...)
        scan_frames[frame_no] = true
        return real_step(...)
    end
    qm_think(env)
    local view = sl_view(W)
    view.tab_buttons.sell.OnClicked()
    repeat
        frame_no = frame_no + 1
        qm_frame(env)
        assert(frame_no < 2000, "never done")
    until Quartermaster.sell_tab.get_sell().suggest == "done"
    sell.read_step, sell.recipe_scan_step = real_read, real_step
    local both, scanned = 0, 0
    for f in pairs(scan_frames) do
        scanned = scanned + 1
        if read_frames[f] then both = both + 1 end
    end
    eq("SG3 no frame both reads and scans", both, 0)
    check("SG3 the scan ran", scanned > 0)
end)

run_test("SG4 SellSuggest off: no Suggest button and no recipe scan; on: the scan starts when the Sell tab is shown, the "
    .. "button greyed with a working-out tooltip until it is done, once per load", function()
    local env = new_env({ multiplayer = false, })
    env.settings.SellSuggest.Value = false
    env.load_mod()
    local tablet = Quartermaster.tablet
    local W = sg_world(env)
    qm_think(env)
    local view = sl_view(W)
    for _ = 1, 5 do qm_frame(env) end
    eq("SG4 nothing read before the Sell tab", env.prefab_walks, 0)
    sl_open(env, view)
    for _ = 1, 30 do qm_frame(env) end
    eq("SG4 off: no scan", env.prefab_walks, 0)
    eq("SG4 off: idle", Quartermaster.sell_tab.get_sell().suggest, "idle")
    eq("SG4 off: no button", view.sell.suggest.Visible, false)
    check("SG4 off: no tooltip on a name", sg_name_tip(view, "steel") == "")
    -- On: the scan starts on the next frame the tab is shown; the button shows, greyed, until it is done.
    env.settings.SellSuggest.Value = true
    Quartermaster.sell_tab.sell.SCAN_PER_FRAME = 1
    qm_frame(env)
    eq("SG4 on: one walk", env.prefab_walks, 1)
    eq("SG4 on: working", Quartermaster.sell_tab.get_sell().suggest, "working")
    eq("SG4 shown, greyed", tostring(view.sell.suggest.Visible) .. "/" .. tostring(view.sell.suggest.Enabled), "true/false")
    eq("SG4 working tooltip", view.sell.suggest.ToolTip.SanitizedValue, "Working out which materials the recipes use...")
    eq("SG4 its text", view.sell.suggest.Text.Value, "Suggest")
    sg_scan(env, view)
    eq("SG4 done: live", view.sell.suggest.Enabled, true)
    eq("SG4 done: its tooltip", view.sell.suggest.ToolTip.SanitizedValue,
        "Fill the cart with the crafting materials beyond what is worth keeping, and show only the items in the cart. Other "
        .. "rows are left as they are; Show all brings back the whole list and Clear empties the cart. Nothing is sold "
        .. "until you click Sell.")
    -- Once per load: other tabs, a round end and the tab again read nothing more.
    view.tab_buttons.manifest.OnClicked()
    qm_think(env)
    tablet.round_end()
    qm_think(env)
    view = sl_view(W)
    sl_open(env, view)
    for _ = 1, 10 do qm_frame(env) end
    eq("SG4 once per load", env.prefab_walks, 1)
    -- Off again: the button goes, nothing read.
    env.settings.SellSuggest.Value = false
    qm_frame(env)
    eq("SG4 off again: hidden", view.sell.suggest.Visible, false)
    -- A reload reads them again.
    env.settings.SellSuggest.Value = true
    env.load_mod()
    qm_think(env)
    view = sl_view(W)
    sl_open(env, view)
    sg_scan(env, view)
    eq("SG4 a reload reads again", env.prefab_walks, 2)
    eq("SG4 nothing logged", qm_count_logs(env, "Sell"), 0)
end)

-- Two carts as sg_cart gives them, joined and sorted.
local function sg_plus(a, b)
    local out = {}
    for _, text in ipairs({ a, b, }) do
        for part in text:gmatch("[^,]+") do out[#out + 1] = part end
    end
    table.sort(out)
    return table.concat(out, ",")
end

run_test("SG5 Suggest: the rows with a keep level (Material types with N >= 1) become the suggestion (worked out here), "
    .. "lowest quality first, 0 without a surplus; every other row as the player set it, shown or filtered out; nothing "
    .. "sold; the names' tooltips; the keep setting's scale", function()
    local env = new_env({ multiplayer = false, })
    env.load_mod()
    local tablet = Quartermaster.tablet
    local W = sg_world(env)
    qm_think(env)
    local view = sl_view(W)
    sl_open(env, view)
    sg_scan(env, view)
    -- Something in the cart already: more steel than suggested, and rows Suggest has no keep level for, picked by hand:
    -- the knife (not a Material), the ore (a Material no recipe uses) and the wire (Electrical); the search shows only the
    -- knife when Suggest is clicked.
    sl_row_click(view, "divingknife", "qm_sell_row_all")
    sl_row_click(view, "steel", "qm_sell_row_all")
    sl_row_click(view, "wire", "qm_sell_row_all")
    sl_row_click(view, "chalcopyrite", "qm_sell_row_all")
    sl_settle(env, view)
    view.search.Text = "kni"
    sl_settle(env, view)
    eq("SG5 the knife shown; the wire, the ore and the materials filtered out", sl_list(view),
        "h:divingknife,divingknife/0")
    view.sell.suggest.OnClicked()
    sl_settle(env, view)
    view.search.Text = ""
    sl_settle(env, view)
    local hand = "chalcopyrite/0=30,divingknife/0=3,wire/0=20"
    local normal = { steel = 8, copper = 16, fulgurium = 64, }
    eq("SG5 the cart: the suggestion and the rows picked by hand", sg_cart(), sg_plus(sg_expected(SG_COPIES, normal), hand))
    eq("SG5 as numbers", sg_cart(), "chalcopyrite/0=30,copper/0=4,divingknife/0=3,fulgurium/0=6,steel/0=2,steel/1=2,wire/0=20")
    eq("SG5 nothing sold", #W.sales, 0)
    eq("SG5 the rows show it", sl_row_text(view, "steel"):match("^(%d+)") .. "/" .. sl_row_text(view, "divingknife"):match(
        "^(%d+)") .. "/" .. sl_row_text(view, "wire"):match("^(%d+)") .. "/" .. sl_row_text(view, "chalcopyrite"):match(
        "^(%d+)"), "4/3/20/30")
    eq("SG5 a name's tooltip", sg_name_tip(view, "steel"), "Used in 3 recipes; suggested keep 8. 12 aboard.")
    eq("SG5 fulgurium's", sg_name_tip(view, "fulgurium"), "Used in 40 recipes; suggested keep 64. 70 aboard.")
    eq("SG5 none on a Material no recipe uses", sg_name_tip(view, "chalcopyrite"), "")
    eq("SG5 none on a type that is not a Material", sg_name_tip(view, "wire"), "")
    eq("SG5 none on the knife", sg_name_tip(view, "divingknife"), "")
    -- The keep setting: Less halves the levels, the tooltips follow at once, and the next click uses them.
    env.settings.SellSuggestKeep.Value = "Less"
    sl_settle(env, view)
    qm_frame(env)
    sl_settle(env, view)
    eq("SG5 Less: the tooltip", sg_name_tip(view, "copper"), "Used in 9 recipes; suggested keep 8. 20 aboard.")
    sg_show_all(view)
    sl_settle(env, view)
    -- One item type's row brought up to date a frame (a 10 ms clock reading): the rows Suggest changed come first, so
    -- after three frames the footer counts the new cart and the three changed rows show it.
    local t = 0
    tablet.clock = function()
        t = t + 0.01
        return t
    end
    view.sell.suggest.OnClicked()
    for _ = 1, 3 do qm_frame(env) end
    local in_cart, per = 0, {}
    for item, n in sg_cart():gmatch("([^,=]+)=(%d+)") do
        in_cart = in_cart + tonumber(n)
        local pid = item:match("^([^/]+)/")
        per[pid] = (per[pid] or 0) + tonumber(n)
    end
    eq("SG5 Less: the footer shows the new cart", sl_footer(view):match("^Cart: (%d+) items"), tostring(in_cart))
    eq("SG5 Less: the changed rows show it", sl_row_text(view, "copper"):match("^(%d+)") .. "/"
        .. sl_row_text(view, "fulgurium"):match("^(%d+)") .. "/" .. sl_row_text(view, "steel"):match("^(%d+)"),
        per.copper .. "/" .. per.fulgurium .. "/" .. per.steel)
    tablet.clock = os.clock
    sl_settle(env, view)
    eq("SG5 Less: the cart", sg_cart(), sg_plus(sg_expected(SG_COPIES, { steel = 4, copper = 8, fulgurium = 32, }), hand))
    env.settings.SellSuggestKeep.Value = "More"
    qm_frame(env)
    sg_show_all(view)
    view.sell.suggest.OnClicked()
    sl_settle(env, view)
    eq("SG5 More: the cart", sg_cart(), sg_plus(sg_expected(SG_COPIES, { steel = 16, copper = 32, fulgurium = 128, }), hand))
    eq("SG5 More: nothing over the levels, so those rows 0; the rest as picked", sg_cart(), hand)
    -- Narrowed to the cart's types (SV1), fulgurium's row is not shown: the whole list first.
    sg_show_all(view)
    sl_settle(env, view)
    eq("SG5 More: the tooltip", sg_name_tip(view, "fulgurium"), "Used in 40 recipes; suggested keep 128. 70 aboard.")
    -- A cut name keeps its whole text in the tooltip, the suggestion's under it; with the switch off, the name alone.
    env.settings.SellSuggestKeep.Value = "Normal"
    sg_show_all(view)
    qm_frame(env)
    sl_settle(env, view)
    local long = sl_head(view, "alloy").FindChild("qm_sell_name", false)
    eq("SG5 a long name cut", long.Text.SanitizedValue:sub(-3), "...")
    eq("SG5 its tooltip: the name, then the suggestion's", long.ToolTip.SanitizedValue, SG_LONG_NAME
        .. "\nUsed in 1 recipe; suggested keep 8. 1 aboard.")
    env.settings.SellSuggest.Value = false
    qm_frame(env)
    sl_settle(env, view)
    eq("SG5 off: the long name's tooltip is its name", long.ToolTip.SanitizedValue .. "/" .. tostring(long.CanBeFocused),
        SG_LONG_NAME .. "/true")
    eq("SG5 off: no tooltip on steel", sg_name_tip(view, "steel"), "")
    env.settings.SellSuggest.Value = true
    qm_frame(env)
    sl_settle(env, view)
    eq("SG5 on again: steel's back", sg_name_tip(view, "steel"), "Used in 3 recipes; suggested keep 8. 12 aboard.")
    eq("SG5 nothing sold at all", #W.sales, 0)
    eq("SG5 nothing logged", qm_count_logs(env, "Sell"), 0)
    check("SG5 still Normal", Quartermaster.sell_tab.get_sell().suggest == "done")
end)

run_test("SG6 a recipe scan that throws is logged once and greys the button for the load; the rest of the tab works",
    function()
    local env = new_env({ multiplayer = false, })
    env.load_mod()
    local W = sg_world(env)
    W.P.steel.FabricationRecipes = setmetatable({}, { __pairs = function() error("simulated recipe read failure") end, })
    -- Lua 5.2's pairs honours __pairs; the failure is on reading steel's recipes either way.
    getmetatable(W.P.steel).__index = function(_, k)
        if k == "Tags" then error("simulated tag read failure") end
        return nil
    end
    qm_think(env)
    local view = sl_view(W)
    sl_open(env, view)
    for _ = 1, 20 do qm_frame(env) end
    eq("SG6 failed", Quartermaster.sell_tab.get_sell().suggest, "failed")
    eq("SG6 greyed", tostring(view.sell.suggest.Visible) .. "/" .. tostring(view.sell.suggest.Enabled), "true/false")
    eq("SG6 why", view.sell.suggest.ToolTip.SanitizedValue, "Could not read the recipes. See the console (F3).")
    eq("SG6 logged once", qm_count_logs(env, "Sell.suggest"), 1)
    for _ = 1, 20 do qm_frame(env) end
    eq("SG6 still once, not read again", qm_count_logs(env, "Sell.suggest") .. "/" .. env.prefab_walks, "1/1")
    sl_row_click(view, "copper", "qm_sell_row_all")
    sl_settle(env, view)
    eq("SG6 the pickers still work", sg_cart(), "copper/0=20")
end)

run_test("SG9 the keep setting missing, its lookup throwing, its value unreadable or not in the list: Suggest keeps the "
    .. "Normal levels, and one console line says why", function()
    -- setup runs before the mod loads; the case's console line names the setting.
    local function suggest_with(setup)
        local env = new_env({ multiplayer = false, })
        setup(env)
        env.load_mod()
        local W = sg_world(env)
        qm_think(env)
        local view = sl_view(W)
        sl_open(env, view)
        sg_scan(env, view)
        view.sell.suggest.OnClicked()
        sl_settle(env, view)
        for _ = 1, 5 do qm_frame(env) end
        return env
    end
    local normal = sg_expected(SG_COPIES, { steel = 8, copper = 16, fulgurium = 64, })
    local cases = {
        { "missing", function(env) env.settings.SellSuggestKeep = nil end,
            "setting SellSuggestKeep not found; Suggest keeps the Normal levels.", },
        { "lookup throws", function()
            local real_try = ConfigService.TryGetConfig
            ConfigService.TryGetConfig = function(kind, package, name)
                if name == "SellSuggestKeep" then error("simulated lookup failure", 0) end
                return real_try(kind, package, name)
            end
        end, "setting SellSuggestKeep could not be read (simulated lookup failure); Suggest keeps the Normal levels.", },
        { "value unreadable", function(env)
            local setting = env.settings.SellSuggestKeep
            setting.Value = nil
            setmetatable(setting, { __index = function(_, k)
                if k == "Value" then error("simulated value failure", 0) end
                return nil
            end, })
        end, "in reading SellSuggestKeep: simulated value failure", },
        { "not in the list", function(env) env.settings.SellSuggestKeep.Value = "Huge" end,
            "in reading SellSuggestKeep: the value Huge is not Less, Normal or More; Suggest keeps the Normal levels", },
    }
    for _, case in ipairs(cases) do
        local env = suggest_with(case[2])
        eq("SG9 " .. case[1] .. ": the Normal levels", sg_cart(), normal)
        eq("SG9 " .. case[1] .. ": said", qm_count_logs(env, case[3]), 1)
        eq("SG9 " .. case[1] .. ": one console line about the setting", qm_count_logs(env, "SellSuggestKeep"), 1)
    end
end)

run_test("SG10 a recipe scan that ends with no Material type used by any recipe has failed: logged once, the button "
    .. "greyed with why", function()
    local env = new_env({ multiplayer = false, })
    env.load_mod()
    local W = sl_world(env)
    sg_prefab(env, W.prefab("steel", "Steel Bar", QM_CAT.Material), { "smallitem", })
    sg_prefab(env, W.prefab("product", "Product", QM_CAT.Weapon), {}, { { "id:wire", }, { "tag:weapon", }, })
    sg_prefab(env, W.P.wire, { "smallitem", })
    W.sellable(W.P.wire, 0)
    qm_think(env)
    local view = sl_view(W)
    sl_open(env, view)
    sg_scan(env, view)
    eq("SG10 failed, not done", Quartermaster.sell_tab.get_sell().suggest, "failed")
    eq("SG10 greyed", tostring(view.sell.suggest.Visible) .. "/" .. tostring(view.sell.suggest.Enabled), "true/false")
    eq("SG10 why", view.sell.suggest.ToolTip.SanitizedValue, "Could not read the recipes. See the console (F3).")
    for _ = 1, 20 do qm_frame(env) end
    eq("SG10 logged once", qm_count_logs(env, "Sell.suggest", "the recipes gave no counts"), 1)
end)

-- sg_world with titanium, a Material 20 recipes use (keeps 32). where: sellable = { [quality] = n } on the store's list
-- (W.sellable; unlisted: those left out of the sub's item list, so the Manifest does not list them); and aboard but
-- not sold: crew = n carried by the captain, nested = n in a storage container loose in the cargo bay, docked = n
-- aboard a docked craft of the sub's team.
local function sg_aboard_world(env, where)
    local W = sg_world(env)
    local P = W.P
    P.titanium = W.prefab("titanium", "Titanium", QM_CAT.Material)
    local recipes = {}
    for _ = 1, 20 do recipes[#recipes + 1] = { "id:titanium", } end
    sg_prefab(env, W.prefab("titaniumproduct", "Titanium Product", QM_CAT.Weapon), {}, recipes)
    sg_prefab(env, P.titanium, { "smallitem", })
    local function holdable() return { _clr_type = QM_COMP .. "Holdable", _clr_bases = { [QM_COMP .. "Pickable"] = true, }, } end
    for q, n in pairs(where.sellable or {}) do
        for _ = 1, n do
            W.sellable(P.titanium, q)
            if where.unlisted then table.remove(W.sub_items) end
        end
    end
    for _ = 1, where.crew or 0 do W.give(W.captain, W.item(P.titanium, { holdable(), })) end
    if (where.nested or 0) > 0 then
        local box = W.item(W.P.toolbox, { holdable(), { _clr_type = QM_COMP .. "ItemContainer", }, }, { hull = W.hulls.cargo, })
        for _ = 1, where.nested do W.inside(box, W.item(P.titanium, { holdable(), })) end
    end
    for _ = 1, where.docked or 0 do
        local it = W.item(P.titanium, { holdable(), }, { hull = W.hulls.cargo, })
        table.remove(W.sub_items)
        W.docked_items[#W.docked_items + 1] = it
    end
    return W
end

-- The cart's titanium lines, as sg_cart gives them.
local function sg_titanium()
    local out = {}
    for line in sg_cart():gmatch("titanium/[^,]+") do out[#out + 1] = line end
    return table.concat(out, ",")
end

-- The next periodic Sell read (READ_INTERVAL later), and the frames until it has ended and the list is drawn.
local function sg_next_read(env, view)
    env.now = env.now + Quartermaster.sell_tab.sell.READ_INTERVAL + 0.01
    return sl_settle(env, view)
end

-- One click on Suggest (after Show all when an earlier one narrowed the list), then the cart's titanium lines.
local function sg_click(env, view)
    sg_show_all(view)
    view.sell.suggest.OnClicked()
    sl_settle(env, view)
    return sg_titanium()
end

run_test("SG11 Suggest counts every copy aboard (the Sell list's copies now, plus the others aboard as the Manifest last "
    .. "counted them: docked craft, the crew, nested items) against the keep level, capped at the sellable copies, lowest "
    .. "quality first; the names' tooltips say how many are aboard", function()
    -- The window counts (the Manifest tab), then the Sell tab, the recipes, one click on Suggest.
    local function suggest(where)
        local env = new_env({ multiplayer = false, })
        env.load_mod()
        local W = sg_aboard_world(env, where)
        qm_think(env)
        local view = sl_view(W)
        for _ = 1, 5 do qm_frame(env) end
        local counted = qm_row_text(view, "titanium", "qm_total")
        sl_open(env, view)
        sg_scan(env, view)
        return sg_click(env, view), counted, env, W, view
    end
    -- 20 sellable (12 Normal, 8 Excellent), 30 more aboard: 50 less 32, 18, the Normal ones first.
    local spread = { sellable = { [0] = 12, [2] = 8, }, crew = 10, nested = 10, docked = 10, }
    local cart, counted, env, W, view = suggest(spread)
    eq("SG11 the Manifest tab shows 50", counted, "50")
    eq("SG11 20 sellable of 50 aboard: 18, lowest quality first", cart, "titanium/0=12,titanium/2=6")
    local others = {}
    for line in sg_cart():gmatch("[^,]+") do
        if not line:find("^titanium/") then others[#others + 1] = line end
    end
    eq("SG11 the other materials as SG5's (sellable equals aboard)", table.concat(others, ","),
        sg_expected(SG_COPIES, { steel = 8, copper = 16, fulgurium = 64, }))
    eq("SG11 the tooltip says how many are aboard", sg_name_tip(view, "titanium"),
        "Used in 20 recipes; suggested keep 32. 50 aboard.")
    eq("SG11 nothing sold", #W.sales, 0)
    -- A new count (5 more on the crew, counted on the Manifest tab): greyed, the tooltip without the number, until the
    -- next Sell read has finished; then live, the tooltip follows, and Suggest takes all 20.
    for _ = 1, 5 do W.give(W.captain, W.item(W.P.titanium, { { _clr_type = QM_COMP .. "Holdable",
        _clr_bases = { [QM_COMP .. "Pickable"] = true, }, }, })) end
    view.tab_buttons.manifest.OnClicked()
    qm_refresh(env)
    view.tab_buttons.sell.OnClicked()
    sl_settle(env, view)
    eq("SG11 a new count: greyed until the next read", tostring(view.sell.suggest.Enabled) .. "/"
        .. sg_name_tip(view, "titanium"), "false/Used in 20 recipes; suggested keep 32.")
    sg_next_read(env, view)
    eq("SG11 the next read: live, the tooltip follows", tostring(view.sell.suggest.Enabled) .. "/"
        .. sg_name_tip(view, "titanium"), "true/Used in 20 recipes; suggested keep 32. 55 aboard.")
    eq("SG11 55 aboard: 23, capped at the 20 sellable", sg_click(env, view), "titanium/0=12,titanium/2=8")
    eq("SG11 all 50 sellable: 18", (suggest({ sellable = { [0] = 30, [2] = 20, }, })), "titanium/0=18")
    eq("SG11 5 sellable of 50 aboard: the 5", (suggest({ sellable = { [0] = 5, }, crew = 15, nested = 15, docked = 15, })),
        "titanium/0=5")
    eq("SG11 20 aboard, below the level: none", (suggest({ sellable = { [0] = 10, }, crew = 10, })), "")
    eq("SG11 a type the Manifest does not list: its 40 sellable, 8", (suggest({ sellable = { [0] = 40, }, unlisted = true, })),
        "titanium/0=8")
    -- The rule alone (sell.suggest_choice): aboard above the level, at most the sellable copies; fewer aboard than
    -- sellable, or none given, counts the sellable ones.
    local sell = Quartermaster.sell_tab.sell
    local function choice(aboard)
        local c = sell.suggest_choice({ [0] = 2, [1] = 3, [3] = 7, }, 12, 8, aboard)
        return tostring(c[0] or 0) .. "/" .. tostring(c[1] or 0) .. "/" .. tostring(c[3] or 0)
    end
    eq("SG11 the rule: 14 aboard, 6 over", choice(14), "2/3/1")
    eq("SG11 the rule: 30 aboard, capped at the 12 sellable", choice(30), "2/3/7")
    eq("SG11 the rule: 5 aboard counts the 12 sellable", choice(5), "2/2/0")
    eq("SG11 the rule: none given", choice(nil), "2/2/0")
end)

run_test("SG12 aboard follows the live Sell list: after a sale, or copies taken out by hand, the next read lowers it with "
    .. "no new Manifest count; a new count greys Suggest until the next read, then gives the new figure", function()
    -- Manifest counts started (passes) in the open's load.
    local passes = 0
    local function open(where)
        local env = new_env({ multiplayer = false, })
        env.load_mod()
        local real_new_pass = Quartermaster.tablet.manifest.new_pass
        Quartermaster.tablet.manifest.new_pass = function(...)
            passes = passes + 1
            return real_new_pass(...)
        end
        local W = sg_aboard_world(env, where)
        qm_think(env)
        local view = sl_view(W)
        sl_open(env, view)
        sg_scan(env, view)
        return env, W, view
    end
    -- 50 sellable, keep 32: 18. Sold; the read after the sale: none more (not 18 again).
    local env, W, view = open({ sellable = { [0] = 50, }, })
    eq("SG12 50 sellable: 18", sg_click(env, view), "titanium/0=18")
    local counted = passes
    view.sell.confirm.OnClicked()
    env.message_boxes[#env.message_boxes].Buttons[1].OnClicked()
    sl_settle(env, view)
    local sold = false
    for _, sale in ipairs(W.sales) do
        if sale.items:find("titanium:18", 1, true) then sold = true end
    end
    check("SG12 the 18 sold", sold, #W.sales > 0 and W.sales[#W.sales].items or "no sale")
    eq("SG12 after the sale's read: none more", sg_click(env, view), "")
    eq("SG12 the tooltip: 32 aboard", sg_name_tip(view, "titanium"), "Used in 20 recipes; suggested keep 32. 32 aboard.")
    eq("SG12 no Manifest count since", passes, counted)
    -- 20 sellable and 30 on a crew member, keep 32: 18. 10 taken from the cabinet by hand (into the captain's pockets;
    -- the crew member's 30 unchanged): after the next read, 8, with no new count.
    env, W, view = open({ sellable = { [0] = 20, }, crew = 30, })
    eq("SG12 20 sellable, 30 carried: 18", sg_click(env, view), "titanium/0=18")
    counted = passes
    local taken = 0
    for i = #W.sub, 1, -1 do
        local it = W.sub[i]
        if taken < 10 and it.Prefab == W.P.titanium then
            table.remove(W.sub, i)
            W.give(W.captain, it)
            taken = taken + 1
        end
    end
    sg_next_read(env, view)
    eq("SG12 10 taken by hand: after the next read, 8", sg_click(env, view), "titanium/0=8")
    eq("SG12 no Manifest count since", passes, counted)
    -- A new count (the 10 now counted on the crew: 50 aboard, 10 sellable): greyed until the next read has finished,
    -- then live with the new figure, 18 capped at the 10 sellable.
    view.tab_buttons.manifest.OnClicked()
    qm_refresh(env)
    view.tab_buttons.sell.OnClicked()
    sl_settle(env, view)
    eq("SG12 a new count: greyed", view.sell.suggest.Enabled, false)
    eq("SG12 greyed: a click changes nothing", sg_click(env, view), "titanium/0=8")
    sg_next_read(env, view)
    eq("SG12 the next read: live", view.sell.suggest.Enabled, true)
    eq("SG12 the new figure", sg_click(env, view), "titanium/0=10")
    eq("SG12 its tooltip", sg_name_tip(view, "titanium"), "Used in 20 recipes; suggested keep 32. 50 aboard.")
    check("SG12 the counts were seen", passes >= 3, tostring(passes))
end)

run_test("SG13 the Sell tab shown before the window's first count ended, Suggest on: the count ends first, then the list "
    .. "reads, then Suggest is live, never both in one frame; Suggest off: the count is dropped as before", function()
    local env = new_env({ multiplayer = false, })
    env.load_mod()
    local tablet = Quartermaster.tablet
    local W = sg_aboard_world(env, { sellable = { [0] = 12, [2] = 8, }, crew = 10, nested = 10, docked = 10, })
    local frame_no, count_frames, read_frames = 0, {}, {}
    local real_step, real_finish, real_read = tablet.manifest.step, tablet.manifest.finish_step, Quartermaster.sell_tab.sell.read_step
    tablet.manifest.step = function(...)
        count_frames[frame_no] = true
        return real_step(...)
    end
    tablet.manifest.finish_step = function(...)
        count_frames[frame_no] = true
        return real_finish(...)
    end
    Quartermaster.sell_tab.sell.read_step = function(...)
        read_frames[frame_no] = true
        return real_read(...)
    end
    frame_no = 1
    qm_frame(env)
    local view = sl_view(W)
    check("SG13 the first count going", tablet.is_scanning())
    view.tab_buttons.sell.OnClicked()
    repeat
        frame_no = frame_no + 1
        qm_frame(env)
        assert(frame_no < 3000, "Suggest never live")
    until view.sell.suggest.Enabled == true
    tablet.manifest.step, tablet.manifest.finish_step, Quartermaster.sell_tab.sell.read_step = real_step, real_finish, real_read
    local last_count, first_read, both = 0, nil, 0
    for f in pairs(count_frames) do
        if f > last_count then last_count = f end
        if read_frames[f] then both = both + 1 end
    end
    for f in pairs(read_frames) do
        if first_read == nil or f < first_read then first_read = f end
    end
    eq("SG13 no frame both counts and reads", both, 0)
    check("SG13 the count ran past the click", last_count > 2, tostring(last_count))
    check("SG13 the list read after the count ended", first_read ~= nil and first_read > last_count,
        tostring(first_read) .. " after " .. tostring(last_count))
    sl_settle(env, view)
    eq("SG13 live: the suggestion", sg_click(env, view), "titanium/0=12,titanium/2=6")
    -- Suggest off: the pass in flight is dropped when the Sell tab is shown, and the list reads at once.
    env = new_env({ multiplayer = false, })
    env.settings.SellSuggest.Value = false
    env.load_mod()
    tablet = Quartermaster.tablet
    W = sg_aboard_world(env, { sellable = { [0] = 12, }, })
    qm_frame(env)
    view = sl_view(W)
    check("SG13 off: the first count going", tablet.is_scanning())
    view.tab_buttons.sell.OnClicked()
    qm_frame(env)
    eq("SG13 off: dropped, read at once", tostring(tablet.is_scanning()) .. "/" .. W.reads, "false/1")
end)

run_test("SG8 the Sell footer: with Suggest hidden, as before Suggest (cart 0.56, Clear 0.2, Sell 0.2); shown, the cart "
    .. "gives it its room (cart 0.4, Suggest 0.16)", function()
    local env = new_env({ multiplayer = false, })
    env.settings.SellSuggest.Value = false
    env.load_mod()
    local W = sg_world(env)
    qm_think(env)
    local view = sl_view(W)
    sl_open(env, view)
    local sv = view.sell
    local function footer()
        local out = {}
        for _, c in ipairs(sv.footer._children) do
            if c.Visible ~= false and not c.IgnoreLayoutGroups then
                out[#out + 1] = tostring(c.UserData) .. "=" .. tostring(c.RectTransform.RelativeSize.X)
            end
        end
        return table.concat(out, ",")
    end
    eq("SG8 hidden: as before", footer(), "qm_sell_cart=0.56,qm_sell_clear=0.2,qm_sell_confirm=0.2")
    env.settings.SellSuggest.Value = true
    qm_frame(env)
    eq("SG8 shown", footer(), "qm_sell_cart=0.4,qm_sell_suggest=0.16,qm_sell_clear=0.2,qm_sell_confirm=0.2")
    env.settings.SellSuggest.Value = false
    qm_frame(env)
    eq("SG8 hidden again", footer(), "qm_sell_cart=0.56,qm_sell_clear=0.2,qm_sell_confirm=0.2")
end)

run_test("SG7 timing at a vanilla-sized content: 1,224 item types and 350 recipes scanned over frames; Suggest on 60 "
    .. "materials of 1,200 copies", function()
    local env = new_env({ multiplayer = false, })
    env.load_mod()
    local W = sl_world(env)
    -- 60 materials, each with two tags; 350 product types with three ingredients each, every fourth one by tag; the
    -- rest of the 1,224 types use nothing.
    local mats = {}
    for i = 1, 60 do
        local p = W.prefab("mat" .. i, "Material " .. i, QM_CAT.Material)
        sg_prefab(env, p, { "smallitem", "group" .. (i % 7), })
        mats[i] = p
    end
    for i = 1, 350 do
        local a, b, c = mats[(i % 60) + 1], mats[((i * 7) % 60) + 1], mats[((i * 13) % 60) + 1]
        local third = i % 4 == 0 and ("tag:group" .. (i % 7)) or ("id:" .. c.Identifier)
        sg_prefab(env, W.prefab("prod" .. i, "Product " .. i, QM_CAT.Equipment), { "smallitem", },
            { { "id:" .. a.Identifier, "id:" .. b.Identifier, third, }, })
    end
    for i = 1, 1224 - 410 do sg_prefab(env, W.prefab("other" .. i, "Other " .. i, QM_CAT.Misc), { "smallitem", }) end
    for i = 1, 60 do
        for q = 0, 2 do
            for _ = 1, 6 + (i % 3) * 2 do W.sellable(mats[i], q) end
        end
    end
    -- The tab open and its read done with the switch off, then on: every frame of the scan is timed, and the scan's
    -- own step apart from the rest of the frame.
    env.settings.SellSuggest.Value = false
    qm_think(env)
    local view = sl_view(W)
    sl_open(env, view)
    env.settings.SellSuggest.Value = true
    local clock = os.clock
    local sell = Quartermaster.sell_tab.sell
    local step_ms, step_worst = 0, 0
    local real_step = sell.recipe_scan_step
    sell.recipe_scan_step = function(...)
        local t0 = clock()
        local done = real_step(...)
        local ms = (clock() - t0) * 1000
        step_ms, step_worst = step_ms + ms, math.max(step_worst, ms)
        return done
    end
    local frames, total, worst = 0, 0, 0
    repeat
        local t0 = clock()
        qm_frame(env)
        local ms = (clock() - t0) * 1000
        frames, total, worst = frames + 1, total + ms, math.max(worst, ms)
        assert(frames < 5000, "never done")
    until Quartermaster.sell_tab.get_sell().suggest == "done"
    sell.recipe_scan_step = real_step
    sl_settle(env, view)
    local items = 0
    for _ in pairs(W.sub) do items = items + 1 end
    local t0 = clock()
    view.sell.suggest.OnClicked()
    local click_ms = (clock() - t0) * 1000
    local after, after_total, after_worst = 0, 0, 0
    repeat
        local t1 = clock()
        qm_frame(env)
        local ms = (clock() - t1) * 1000
        after, after_total, after_worst = after + 1, after_total + ms, math.max(after_worst, ms)
        assert(after < 500, "never settled")
    until not view.sell.dirty
    local in_cart = 0
    for _, q in pairs(Quartermaster.sell_tab.get_sell().cart) do in_cart = in_cart + q end
    check("SG7 something suggested", in_cart > 0)
    real_print(string.format("SG7 timing: %d item types, 350 recipes: scan %d frames %.1f ms (its steps %.1f ms, worst "
        .. "step %.2f ms), worst frame %.2f ms; Suggest on %d copies: click %.2f ms, then %d frames %.1f ms, worst %.2f ms; "
        .. "%d copies in the cart", #env.item_prefabs, frames, total, step_ms, step_worst, worst, items, click_ms, after,
        after_total, after_worst, in_cart))
end)

-- The window: the tablet's art, the Sell rows' icons, closing from the Item Finder tab and with Escape -----------

run_test("WN1 the tablet's art is the Handheld Itemfinder's sprite, tinted, in the hand and in inventory slots: no "
    .. "InventoryIcon of its own", function()
    local f = assert(io.open(mod_dir .. "/Items/quartermastertablet.xml", "rb"))
    local xml = f:read("*a"):gsub("<!%-%-.-%-%->", "")
    f:close()
    -- No InventoryIcon: an inventory slot draws the item's sprite (Inventory.cs:2091-2103).
    eq("WN1 no InventoryIcon", xml:find("<InventoryIcon", 1, true), nil)
    -- The Handheld Itemfinder's sprite (Content/Items/Jobgear/Assistant/assistant_talent_items.xml:80).
    local sprite = xml:match("<Sprite%s+([^>]-)/>") or ""
    eq("WN1 the item finder's texture", sprite:match('texture="([^"]+)"'), "Content/Items/JobGear/TalentGear.png")
    eq("WN1 the item finder's sourcerect", sprite:match('sourcerect="([^"]+)"'), "445,228,34,28")
    local item_attrs = xml:match("<Item%s+([^>]-)>") or ""
    eq("WN1 tinted in the hand", item_attrs:match('spritecolor="([^"]+)"'), "214,178,96,255")
    eq("WN1 tinted in inventory slots", item_attrs:match('inventoryiconcolor="([^"]+)"'), "214,178,96,255")
end)

-- The relative widths of a layout's children, added up.
local function wn_width_sum(layout)
    local sum = 0
    for _, c in ipairs(layout._children) do sum = sum + c.RectTransform.RelativeSize.X end
    return sum
end

run_test("WN2 the Sell rows show each item's icon left of its name, as a Manifest row's (same sprite, same size), its width "
    .. "taken from the name so the columns line up; a long name is still cut; no icon or one that throws: none, no error",
    function()
    local env = new_env({ multiplayer = false, })
    env.load_mod()
    local W = sl_world(env)
    W.sellable(W.P.knife, 0)
    W.sellable(W.P.knife, 3)
    W.sellable(W.P.revolver, 1)
    -- An item type with only a sprite, one with neither, and one whose icon cannot be read.
    local sprite_only = W.prefab("spriteonly", "Sprite Only", QM_CAT.Equipment)
    sprite_only.InventoryIcon = nil
    sprite_only.Sprite = { _clr_type = "Barotrauma.Sprite", id = "spriteonly-sprite", }
    local no_icon = W.prefab("noicon", "No Icon", QM_CAT.Equipment)
    no_icon.InventoryIcon = nil
    local bad_icon = W.prefab("badicon", "Bad Icon", QM_CAT.Equipment)
    W.sellable(sprite_only, 0)
    W.sellable(no_icon, 0)
    W.sellable(bad_icon, 0)
    W.P.knife.Name = RawLString("Diving Knife of the Very Long Name That Never Fits Any Column Of The Sell List At All")
    qm_think(env)
    local view = sl_view(W)
    local manifest_icon = qm_find_type(qm_find(view.list.Content, "qm_row:revolver"), "Barotrauma.GUIImage")
    -- Read only now: the Manifest's count above read it once; the Sell read reads it again.
    bad_icon.InventoryIcon = nil
    setmetatable(bad_icon, { __index = function(_, k)
        if k == "InventoryIcon" then error("simulated icon read failure") end
        return nil
    end, })
    sl_open(env, view)
    local head = sl_head(view, "divingknife")
    local first = head._children[1]
    eq("WN2 the first column an image", first._clr_type, "Barotrauma.GUIImage")
    check("WN2 the item's inventory icon, as the Manifest's", first.Sprite == W.P.knife.InventoryIcon
        and manifest_icon.Sprite == W.P.revolver.InventoryIcon)
    eq("WN2 the name right after it", head._children[2].UserData, "qm_sell_name")
    eq("WN2 the same size as a Manifest row's icon", first.RectTransform.RelativeSize.X .. "x" .. first.RectTransform.RelativeSize.Y,
        manifest_icon.RectTransform.RelativeSize.X .. "x" .. manifest_icon.RectTransform.RelativeSize.Y)
    eq("WN2 not focusable (clicks and tooltips are the row's)", first.CanBeFocused, false)
    local rev = sl_head(view, "revolver")._children[1]
    check("WN2 each row its own item's icon", rev.Sprite == W.P.revolver.InventoryIcon)
    local so = sl_head(view, "spriteonly")._children[1]
    check("WN2 no inventory icon: the sprite, as the Manifest", so._clr_type == "Barotrauma.GUIImage"
        and so.Sprite == sprite_only.Sprite)
    for _, pid in ipairs({ "noicon", "badicon", }) do
        local h = sl_head(view, pid)
        check("WN2 " .. pid .. ": listed", h ~= nil)
        eq("WN2 " .. pid .. ": no image", qm_find_type(h, "Barotrauma.GUIImage"), nil)
        eq("WN2 " .. pid .. ": its width kept empty", h._children[1].UserData .. "/" .. h._children[1].RectTransform.RelativeSize.X,
            "qm_sell_no_icon/" .. first.RectTransform.RelativeSize.X)
    end
    eq("WN2 nothing logged", #qm_tablet_logs(env), 0)
    -- The row's widths add up to its lines', so its picker columns stay over the lines' (GUILayoutGroup stretches each
    -- by the sum).
    local line = sl_line(view, "divingknife", 0)
    check("WN2 a row's widths add up to its lines'", math.abs(wn_width_sum(head) - wn_width_sum(line)) < 1e-9,
        wn_width_sum(head) .. " vs " .. wn_width_sum(line))
    check("WN2 an empty icon's row too", math.abs(wn_width_sum(sl_head(view, "noicon")) - wn_width_sum(line)) < 1e-9)
    -- The name before and after the icon: name + count as wide as the line's indent, label, count, price and store.
    local name_w = head.FindChild("qm_sell_name", false).RectTransform.RelativeSize.X
    local count_w = head.FindChild("qm_sell_count", false).RectTransform.RelativeSize.X
    local lw = 0
    for i = 1, 5 do lw = lw + line._children[i].RectTransform.RelativeSize.X end
    check("WN2 icon + name + count over the line's first five columns", math.abs(first.RectTransform.RelativeSize.X + name_w
        + count_w - lw) < 1e-9)
    -- A name too long for its narrower column is cut with ..., whole in the tooltip.
    local name = head.FindChild("qm_sell_name", false)
    check("WN2 a long name cut", name.Text.SanitizedValue:sub(-3) == "...", name.Text.SanitizedValue)
    eq("WN2 whole in the tooltip", qm_block_text(name, true),
        "Diving Knife of the Very Long Name That Never Fits Any Column Of The Sell List At All")
    -- The quick buttons on: the rows are built again, still adding up to the lines.
    env.settings.QuickSell.Value = true
    sl_settle(env, view)
    head = sl_head(view, "divingknife")
    line = sl_line(view, "divingknife", 0)
    eq("WN2 quick: the icon still first", head._children[1]._clr_type, "Barotrauma.GUIImage")
    check("WN2 quick: a row's widths add up to its lines'", math.abs(wn_width_sum(head) - wn_width_sum(line)) < 1e-9,
        wn_width_sum(head) .. " vs " .. wn_width_sum(line))
    -- The quality lines under a row are as they were.
    eq("WN2 the lines unchanged", sl_line_text(view, "divingknife", 3), "Masterwork|1|50 mk|City store|0|0 mk")
end)

run_test("WN3 a held tablet's Item Finder tab has the Manifest's close button, in its place: it closes the window, both "
    .. "frames hidden; it is back after the finder rebuilds its GUI; the window is back on the next hold", function()
    local env = new_env({ multiplayer = false, })
    env.load_mod()
    local W, mm = qm_tf_world(env)
    qm_think(env)
    local view = qm_tablet_view(W)
    view.tab_buttons.finder.OnClicked()
    qm_frame(env)
    eq("WN3 on the Item Finder", qm_tab_look(view, mm), "finder")
    local group = qm_finder_group(mm)
    local close = group.FindChild("qm_close", false)
    check("WN3 a close button on the finder's frame", close ~= nil)
    eq("WN3 the Manifest's style", close.Style, view.close_button.Style)
    eq("WN3 last in the row", group._children[#group._children], close)
    -- In the Manifest's close button's place, from the Manifest's own layout: the root's margins, the header's height
    -- (stretched by the root's gaps) and the close button's width (its share of the header).
    local root = view.root
    local header = view.close_button.Parent
    local root_rs = root.RectTransform.RelativeSize
    local root_sum = 0
    for _, c in ipairs(root._children) do root_sum = root_sum + c.RectTransform.RelativeSize.Y end
    local header_h = header.RectTransform.RelativeSize.Y / (root_sum + 2 * root.RelativeSpacing) * root_rs.Y
    local close_w = view.close_button.RectTransform.RelativeSize.X / wn_width_sum(header) * root_rs.X
    local g_rs, g_off = group.RectTransform.RelativeSize, group.RectTransform.RelativeOffset
    local g_sum = wn_width_sum(group) + (#group._children - 1) * group.RelativeSpacing
    local finder_close_w = close.RectTransform.RelativeSize.X / g_sum * g_rs.X
    eq("WN3 top right", group.RectTransform.Anchor, "TopRight")
    check("WN3 inset from the right as the Manifest's", math.abs(g_off.X - (1 - root_rs.X) / 2) < 0.002, tostring(g_off.X))
    check("WN3 inset from the top as the Manifest's", math.abs(g_off.Y - (1 - root_rs.Y) / 2) < 0.002, tostring(g_off.Y))
    check("WN3 as high as the Manifest's", math.abs(g_rs.Y - header_h) < 0.002, g_rs.Y .. " vs " .. header_h)
    check("WN3 as wide as the Manifest's", math.abs(finder_close_w - close_w) < 0.002, finder_close_w .. " vs " .. close_w)
    -- The finder builds its GUI again: the button is back with the tabs.
    mm.GuiFrame.ClearChildren()
    qm_frame(env)
    eq("WN3 back after the rebuild", qm_finder_group(mm).FindChild("qm_close", false), close)
    -- Closing from the Item Finder tab: nothing of the window left on screen.
    eq("WN3 the click handled", close.OnClicked(), true)
    eq("WN3 closed: the finder hidden", mm.GuiFrame.Visible, false)
    eq("WN3 closed: the manifest hidden", W.frame.Visible, false)
    eq("WN3 closed: the search bar let go", mm.priv.searchBar.deselects > 0, true)
    for _ = 1, 3 do qm_frame(env) end
    eq("WN3 stays closed while held", tostring(W.frame.Visible) .. "/" .. tostring(mm.GuiFrame.Visible), "false/false")
    W.put_away(W.captain)
    qm_frame(env)
    W.hold(W.captain, W.tablet)
    qm_frame(env)
    eq("WN3 back on the next hold, on the Manifest", qm_tab_look(view, mm), "manifest")
    eq("WN3 nothing logged", #qm_tablet_logs(env), 0)
end)

run_test("WN4 the hotkey's window closed from its Item Finder tab: neither frame drawn, the finder no longer updated; the "
    .. "hotkey opens it again on the Manifest", function()
    local env = new_env({ multiplayer = false, })
    env.load_mod()
    local W, mm = qm_tf_world(env)
    qm_stow(W)
    qm_press(env)
    qm_think(env)
    local view = Quartermaster.tablet.get_hotkey_view()
    view.tab_buttons.finder.OnClicked()
    qm_frame(env)
    eq("WN4 on the Item Finder", qm_tab_look(view, mm), "finder")
    check("WN4 the finder drawn", qm_shown(env, mm.GuiFrame))
    local close = qm_finder_group(mm).FindChild("qm_close", false)
    close.OnClicked()
    local updates, adds = #mm.hud_updates, mm.gui_adds
    for _ = 1, 3 do qm_frame(env) end
    eq("WN4 closed", qm_hotkey_open(), false)
    check("WN4 neither frame drawn", not qm_shown(env, mm.GuiFrame) and not qm_shown(env, view.frame))
    eq("WN4 the finder hidden", mm.GuiFrame.Visible, false)
    eq("WN4 no longer updated or added", (#mm.hud_updates - updates) .. "/" .. (mm.gui_adds - adds), "0/0")
    qm_press(env)
    eq("WN4 the hotkey opens it again, on the Manifest", tostring(qm_hotkey_open()) .. "/" .. qm_tab_look(view, mm),
        "true/manifest")
    eq("WN4 nothing logged", #qm_tablet_logs(env), 0)
end)

-- A Sell world with an item finder tablet held, two knives sellable, the window open on the Manifest.
local function wn_world()
    local env = new_env({ multiplayer = false, })
    env.load_mod()
    local W = sl_world(env)
    W.sellable(W.P.knife, 0)
    W.sellable(W.P.knife, 0)
    local mm = qm_finder_tablet(env, W, W.tablet)
    -- On the crew's sub, so its Item Finder tab is live (locate.is_tablet_finder_allowed).
    W.tablet.Submarine = Submarine.MainSub
    W.tablet.WorldPosition, W.captain.WorldPosition = { X = 0, Y = 0, }, { X = 0, Y = 0, }
    qm_think(env)
    return env, W, mm, sl_view(W)
end

-- Puts the tablet away and holds it again: a closed window is back.
local function wn_rehold(env, W)
    W.put_away(W.captain)
    qm_frame(env)
    W.hold(W.captain, W.tablet)
    qm_frame(env)
end

-- What Escape left: "closed" or "open" (the held window), then the pause menu ("pause" when it opened or closed).
local function wn_after(env, view, toggles)
    local state = view.closed and "closed" or "open"
    if env.pause_toggles ~= toggles then state = state .. "+pause" end
    return state
end

run_test("WN5 Escape closes a held tablet's window on each tab, not the pause menu; the search box's first Escape only "
    .. "lets it go; with the sale's yes/no box open Escape closes that box as No", function()
    local env, W, mm, view = wn_world()
    local t = env.pause_toggles
    env.press_escape()
    eq("WN5 Manifest: closed, no pause menu", wn_after(env, view, t), "closed")
    eq("WN5 Manifest: the frame hidden", W.frame.Visible, false)
    eq("WN5 the pause menu not open", GUI.PauseMenuOpen, false)
    qm_frame(env)
    eq("WN5 stays closed", W.frame.Visible, false)
    wn_rehold(env, W)
    eq("WN5 back on the next hold", W.frame.Visible, true)

    view.tab_buttons.finder.OnClicked()
    qm_frame(env)
    eq("WN5 on the Item Finder", qm_tab_look(view, mm), "finder")
    env.press_escape()
    eq("WN5 Item Finder: closed, no pause menu", wn_after(env, view, t), "closed")
    eq("WN5 Item Finder: neither frame shown", tostring(W.frame.Visible) .. "/" .. tostring(mm.GuiFrame.Visible), "false/false")
    wn_rehold(env, W)

    sl_open(env, view)
    eq("WN5 on Sell", view.tab, "sell")
    env.press_escape()
    eq("WN5 Sell: closed, no pause menu", wn_after(env, view, t), "closed")
    wn_rehold(env, W)

    -- The search box has the keyboard: the first Escape lets it go (the game's), the next closes the window.
    GUI.KeyboardDispatcher.Subscriber = view.search
    local deselects = view.search.deselects
    env.press_escape()
    eq("WN5 typing: the box let go, the window open", wn_after(env, view, t) .. "/" .. tostring(GUI.KeyboardDispatcher.Subscriber == nil)
        .. "/" .. (view.search.deselects - deselects), "open/true/1")
    qm_frame(env)
    env.press_escape()
    eq("WN5 typing: the next Escape closes it", wn_after(env, view, t), "closed")
    wn_rehold(env, W)

    -- The sale's yes/no box open: Escape closes it as No (nothing sold, Confirm opens one again), the window stays.
    sl_open(env, view)
    sl_click(view, "divingknife", 0, "qm_sell_more")
    sl_settle(env, view)
    view.sell.confirm.OnClicked()
    local box = env.message_boxes[#env.message_boxes]
    local boxes = #env.message_boxes
    env.press_escape()
    eq("WN5 box: closed", box.Closed, true)
    eq("WN5 box: the window open, on Sell, no pause menu", wn_after(env, view, t) .. "/" .. view.tab, "open/sell")
    eq("WN5 box: nothing sold", #W.sales, 0)
    qm_frame(env)
    view.sell.confirm.OnClicked()
    eq("WN5 box: Confirm opens one again", #env.message_boxes, boxes + 1)
    env.press_escape()
    eq("WN5 box again: closed, the window open", tostring(env.message_boxes[#env.message_boxes].Closed) .. "/"
        .. wn_after(env, view, t), "true/open")
    qm_frame(env)
    env.press_escape()
    eq("WN5 then the window closes", wn_after(env, view, t), "closed")
    -- A box closed by the game: the next Escape closes the window.
    wn_rehold(env, W)
    sl_open(env, view)
    view.sell.confirm.OnClicked()
    env.message_boxes[#env.message_boxes].Close()
    env.press_escape()
    eq("WN5 a box the game closed: the window closes", wn_after(env, view, t), "closed")
    eq("WN5 nothing logged", #qm_tablet_logs(env), 0)
end)

run_test("WN6 Escape closes the hotkey's window on each tab, not the pause menu", function()
    local env, W, mm = wn_world()
    W.put_away(W.captain)
    qm_frame(env)
    local t = env.pause_toggles
    for _, tab in ipairs({ "manifest", "finder", "sell", }) do
        qm_press(env)
        qm_frame(env)
        local view = Quartermaster.tablet.get_hotkey_view()
        if tab ~= "manifest" then
            view.tab_buttons[tab].OnClicked()
            sl_settle(env, view)
        end
        qm_frame(env)
        eq("WN6 " .. tab .. ": shown", tostring(qm_hotkey_open()) .. "/" .. view.tab, "true/" .. tab)
        env.press_escape()
        qm_frame(env)
        eq("WN6 " .. tab .. ": closed by Escape", qm_hotkey_open(), false)
        check("WN6 " .. tab .. ": nothing drawn", not qm_shown(env, view.frame) and not qm_shown(env, mm.GuiFrame))
        eq("WN6 " .. tab .. ": no pause menu", env.pause_toggles .. "/" .. tostring(GUI.PauseMenuOpen), t .. "/false")
    end
    eq("WN6 nothing logged", #qm_tablet_logs(env), 0)
end)

run_test("WN7 Escape with the pause menu, the tab menu, the health window, the command interface or the campaign UI is "
    .. "the game's; with no window open, or a pause menu toggle that is not Escape's, the pause menu as in the game", function()
    local env, W, _, view = wn_world()
    -- The pause menu open over the window: Escape closes the pause menu, the window stays.
    GUI.PauseMenuOpen = true
    local t = env.pause_toggles
    env.press_escape()
    eq("WN7 pause menu: closed, the window open", wn_after(env, view, t) .. "/" .. tostring(GUI.PauseMenuOpen), "open+pause/false")
    for _, case in ipairs({ { "tab menu", "tab_menu_open", }, { "health window", "health_window_open", },
        { "command interface", "command_interface_open", }, { "selected item's HUD", "item_hud_open", }, }) do
        env[case[2]] = true
        t = env.pause_toggles
        env.press_escape()
        eq("WN7 " .. case[1] .. ": the window open, no pause menu", wn_after(env, view, t), "open")
        env[case[2]] = false
        qm_frame(env)
    end
    eq("WN7 the tab menu closed by its Escape", env.tab_menu_open, false)
    -- The campaign UI shown: Escape closes it (the window is hidden meanwhile, as the game hides item windows).
    local campaign = Game.GameSession.Campaign
    campaign.ShowCampaignUI = true
    qm_frame(env)
    t = env.pause_toggles
    env.press_escape()
    eq("WN7 campaign UI: closed by Escape, the window open, no pause menu", tostring(campaign.ShowCampaignUI) .. "/"
        .. wn_after(env, view, t), "false/open")
    -- The map forced open: the game opens the pause menu; the hidden window does not take the Escape.
    campaign.ShowCampaignUI, campaign.ForceMapUI = true, true
    qm_frame(env)
    t = env.pause_toggles
    env.press_escape()
    eq("WN7 forced map: the pause menu, the window untouched", wn_after(env, view, t), "open+pause")
    env.press_escape()
    campaign.ShowCampaignUI, campaign.ForceMapUI = false, false
    qm_frame(env)
    -- A pause menu toggle with no Escape hit (focus lost, GameMain.cs:796): through, the window stays.
    t = env.pause_toggles
    GUI.TogglePauseMenu()
    eq("WN7 focus lost: the pause menu, the window open", wn_after(env, view, t) .. "/" .. tostring(GUI.PauseMenuOpen),
        "open+pause/true")
    GUI.TogglePauseMenu()
    -- No window open: the pause menu, as in the game.
    W.put_away(W.captain)
    qm_frame(env)
    t = env.pause_toggles
    env.press_escape()
    eq("WN7 no window: the pause menu", env.pause_toggles - t .. "/" .. tostring(GUI.PauseMenuOpen), "1/true")
    env.press_escape()
    eq("WN7 no window: Escape closes it again", tostring(GUI.PauseMenuOpen), "false")
    -- A window closed with its button: Escape opens the pause menu.
    W.hold(W.captain, W.tablet)
    qm_frame(env)
    view.close_button.OnClicked()
    qm_frame(env)
    t = env.pause_toggles
    env.press_escape()
    eq("WN7 a closed window: the pause menu", env.pause_toggles - t, 1)
    eq("WN7 nothing logged", #qm_tablet_logs(env), 0)
end)

run_test("WN8 the Escape patch: one, on the public TogglePauseMenu() (parameter types named), kept one through "
    .. "cl_reloadlua; one that throws or cannot be added is logged once and leaves Escape as the game's", function()
    local env, W = wn_world()
    eq("WN8 one patch", env.count_escape_patches(), 1)
    local params = env.patch_params[env.ESCAPE_PATCH_KEY .. "." .. Quartermaster.tablet.ESCAPE_PATCH_ID]
    check("WN8 the parameterless overload named", type(params) == "table" and #params == 0)
    env.load_mod()
    eq("WN8 one after cl_reloadlua", env.count_escape_patches(), 1)
    qm_think(env)
    local view = sl_view(W)
    -- The patch throws: logged once, the pause menu opens as in the game.
    local key_hit = PlayerInput.KeyHit
    PlayerInput.KeyHit = function() error("simulated KeyHit failure") end
    local t = env.pause_toggles
    env.press_escape()
    eq("WN8 throws: the pause menu, the window open", wn_after(env, view, t), "open+pause")
    env.press_escape()
    eq("WN8 throws: logged once", qm_count_logs(env, "Escape", "simulated KeyHit failure"), 1)
    PlayerInput.KeyHit = key_hit
    -- The patch cannot be added: logged once, the tablet works, Escape is the game's.
    local env2 = new_env({ multiplayer = false, fail_patch = "TogglePauseMenu", })
    env2.load_mod()
    eq("WN8 no patch: the tablet active", Quartermaster.tablet.is_active(), true)
    eq("WN8 no patch: logged once", qm_count_logs(env2, "TogglePauseMenu", "simulated patch failure"), 1)
    local W2 = qm_world(env2)
    qm_think(env2)
    local view2 = qm_tablet_view(W2)
    t = env2.pause_toggles
    env2.press_escape()
    eq("WN8 no patch: the pause menu, the window open", wn_after(env2, view2, t), "open+pause")
end)

run_test("WN9 Escape in the settings menu opened from the pause menu is the game's: back to the pause menu, the window "
    .. "behind it open; on the main menu or with the toggle prevented and no window, nothing", function()
    local env, _, _, view = wn_world()
    -- Focus lost: the pause menu over the window (GameMain.cs:796); its Settings button (GUI.cs:2487-2490, 2573).
    GUI.TogglePauseMenu()
    env.click_settings()
    local t = env.pause_toggles
    env.press_escape()
    eq("WN9 settings: closed, the pause menu back, the window open", wn_after(env, view, t) .. "/"
        .. tostring(GUI.SettingsMenuOpen) .. "/" .. tostring(GUI.PauseMenuOpen), "open+pause/false/true")
    env.press_escape()
    eq("WN9 then Escape closes the pause menu, the window open", wn_after(env, view, t) .. "/"
        .. tostring(GUI.PauseMenuOpen), "open+pause/false")
    t = env.pause_toggles
    env.press_escape()
    eq("WN9 then the window closes", wn_after(env, view, t), "closed")
    -- The game's early return (GUI.cs:2443), mirrored: no window, no toggle.
    qm_frame(env)
    for _, case in ipairs({ "main menu", "toggle prevented", }) do
        if case == "main menu" then env.main_menu = true else GUI.PreventPauseMenuToggle = true end
        t = env.pause_toggles
        env.press_escape()
        eq("WN9 " .. case .. ": nothing", env.pause_toggles - t .. "/" .. tostring(GUI.PauseMenuOpen), "0/false")
        env.main_menu, GUI.PreventPauseMenuToggle = false, false
    end
    eq("WN9 nothing logged", #qm_tablet_logs(env), 0)
end)

run_test("WN10 a window closed with its button, then Escape before the next frame: the pause menu, as with no window "
    .. "(held tablet and hotkey)", function()
    local env, W, _, view = wn_world()
    view.close_button.OnClicked()
    local t = env.pause_toggles
    env.press_escape()
    eq("WN10 held, closed: the pause menu", env.pause_toggles - t .. "/" .. tostring(GUI.PauseMenuOpen), "1/true")
    env.press_escape()
    W.put_away(W.captain)
    qm_frame(env)
    qm_press(env)
    qm_frame(env)
    local hview = Quartermaster.tablet.get_hotkey_view()
    eq("WN10 the hotkey's window shown", qm_hotkey_open(), true)
    hview.close_button.OnClicked()
    eq("WN10 the hotkey's window closed", qm_hotkey_open(), false)
    t = env.pause_toggles
    env.press_escape()
    eq("WN10 hotkey, closed: the pause menu", env.pause_toggles - t .. "/" .. tostring(GUI.PauseMenuOpen), "1/true")
    eq("WN10 nothing logged", #qm_tablet_logs(env), 0)
end)

run_test("WN11 a frame whose tick fails before it knows the open windows leaves none for Escape: the pause menu, "
    .. "the error logged", function()
    local env, W, _, view = wn_world()
    local captain = W.captain
    Character.Controlled = setmetatable({}, { __index = function() error("simulated character failure") end, })
    qm_frame(env)
    eq("WN11 the failure logged", qm_count_logs(env, "tick", "simulated character failure"), 1)
    local t = env.pause_toggles
    env.press_escape()
    eq("WN11 the pause menu, the window not closed by Escape", wn_after(env, view, t), "open+pause")
    env.press_escape()
    Character.Controlled = captain
    qm_frame(env)
    t = env.pause_toggles
    env.press_escape()
    eq("WN11 the next good frame: Escape closes the window again", wn_after(env, view, t), "closed")
end)

-- =================================================================================================
-- Modules (Lua/modules.lua, loaded by Lua/Autorun/init.lua) and the tab contract (the top of tablet.lua)
-- =================================================================================================

-- Loads the mod with the shipped module list (Lua/modules.lua, read from the file) plus extra entries, and fake files:
-- files[name] is the module Lua/<name>.lua gives (a table, or a function called at the load that returns one), or a
-- string, the error the file fails to load with. Every other file is the real one.
local function md_load(env, extra, files)
    local real_dofile = dofile
    dofile = function(path)
        if path:find("/Lua/modules.lua", 1, true) then
            local list = real_dofile(path)
            for _, entry in ipairs(extra or {}) do list[#list + 1] = entry end
            return list
        end
        local fake = files ~= nil and files[path:match("/Lua/([%w_]+)%.lua$")] or nil
        if type(fake) == "string" then error(fake, 0) end
        if type(fake) == "function" then return fake(real_dofile) end
        if fake ~= nil then return fake end
        return real_dofile(path)
    end
    local ok, err = pcall(env.load_mod)
    dofile = real_dofile
    if not ok then error(err, 0) end
end

-- A stub tab module, as a Buy tab would be: the contract's fields, built from the window's ui helpers (a list of rows
-- with a quantity picker, a footer with a text and a button), its own switch (the bool setting StubTab, on, read live
-- through the window's find_switches and read_switch) and, with opts.outpost, the shared outpost checks
-- (Lua/outpost.lua, loaded and installed by the stub itself). tab.calls counts each call (read with shown false as
-- "drop"); tab.throw[call] = true makes that call throw. opts.tip: the tooltip with state (default "Stub tip"; false:
-- none, a bare "hidden"). opts.switch: its switch's name (default StubTab); opts.count: give it count(flag), 1 each.
local function md_stub_tab(env, opts)
    opts = opts or {}
    local switch = opts.switch or "StubTab"
    env.settings[switch] = env.settings[switch] or { _kind = "bool", Value = true, }
    local tab = { id = opts.id or "stub", name = "Stub", calls = {}, throw = {}, }
    local win, switches = nil, nil
    local function note(what)
        tab.calls[what] = (tab.calls[what] or 0) + 1
        if tab.throw[what] then error("simulated stub " .. what .. " failure", 0) end
    end
    function tab.install(window)
        win = window
        switches = win.find_switches({ switch, }, {})
        if opts.outpost then
            tab.outpost = dofile(Quartermaster.Path .. "/Lua/outpost.lua")
            tab.outpost.install()
        end
        return win.add_tab(tab)
    end
    function tab.label() return opts.label or "Buy" end
    function tab.unavailable() return "Stub off for this load." end
    function tab.state(_now)
        note("state")
        if not win.read_switch(switches, {}, switch) then
            if opts.tip == false then return "hidden" end
            return "hidden", "Stub off"
        end
        if tab.outpost ~= nil then
            tab.place = tab.outpost.place()
            if tab.place ~= "ok" then return "greyed", "Stub: " .. tab.place end
        end
        return "ok", opts.tip == false and "" or (opts.tip or "Stub tip")
    end
    function tab.read(_now, shown) note(shown and "read" or "drop") end
    if opts.count then
        function tab.count(_flag)
            note("count")
            return 1
        end
    end
    function tab.build(view)
        note("build")
        local ui = win.ui
        local panel = GUI.LayoutGroup(GUI.RectTransform(Vector2(1 - win.CATEGORY_COLUMN_WIDTH, 1), view.body.RectTransform),
            false)
        panel.UserData = "qm_stub_panel"
        panel.Visible = false
        panel.IgnoreLayoutGroups = true
        local list = GUI.ListBox(GUI.RectTransform(Vector2(1, 0.9), panel.RectTransform))
        local footer = ui.footer(panel.RectTransform, "qm_stub_footer")
        local p = { panel = panel, list = list, footer = footer, rows = 0, clicks = 0, }
        p.text = ui.footer_text(footer, 0.7, "qm_stub_text")
        p.button = ui.footer_button(footer, 0.28, "Buy", "qm_stub_buy", "Stub.buy",
            function() p.clicks = p.clicks + 1 end, win.try)
        return p
    end
    function tab.render(_view, p)
        note("render")
        if p.rows == 0 then
            local ui = win.ui
            local row = ui.row(p.list, 400, ui.row_height(), "qm_stub_row")
            ui.block(row, 0.5, "qm_stub_name")
            p.picker = ui.picker(row, "qm_stub_", "All", "None", {
                less = function() end, more = function() end, all = function() end, none = function() end, }, win.try)
            row.RectTransform.Parent = p.list.Content.RectTransform
            p.rows = 1
        end
        p.text.Text = "Stub rendered " .. tab.calls.render
        return false
    end
    return tab
end

-- A tab button's look on a frame's row: "visible/enabled", or "hidden" (not shown and out of the row's layout).
local function md_look(button)
    if button == nil then return "none" end
    if button.Visible == false then
        return button.IgnoreLayoutGroups == true and "hidden" or "hidden but in the row"
    end
    return "visible/" .. tostring(button.Enabled ~= false)
end

-- The finder frame's button for a tab.
local function md_finder_button(mm, id)
    local group = qm_finder_group(mm)
    return group ~= nil and group.FindChild("qm_tab:" .. id, false) or nil
end

run_test("MD1 a module that fails to load, or whose install throws or returns false, leaves the rest working; the load "
    .. "line names the modules that loaded and the one disabled; a tab module's failure leaves the window working", function()
    local function load(extra, files)
        local env = new_env({ multiplayer = false, })
        md_load(env, extra, files)
        return env
    end
    local function works(label, env, with_sell)
        eq(label .. ": the store works", Quartermaster.store ~= nil and Quartermaster.store.is_active(), true)
        eq(label .. ": Organize works", Quartermaster.organize ~= nil and Quartermaster.organize.is_active(), true)
        local W = sl_world(env)
        W.sellable(W.P.knife, 0)
        qm_think(env)
        local view = sl_view(W)
        eq(label .. ": the window counts", qm_row_text(view, "revolver", "qm_total"), "7")
        eq(label .. ": the Sell tab", view.tab_buttons.sell ~= nil, with_sell)
    end
    local function lines(env, needle)
        local out = {}
        for _, line in ipairs(env.logs) do
            if line:find(needle, 1, true) then out[#out + 1] = line end
        end
        return table.concat(out, " | ")
    end

    -- A module of its own (no parent) whose file fails to load.
    local env = load({ { name = "qm_stub", }, }, { qm_stub = "simulated error loading qm_stub.lua", })
    eq("MD1 file fails: logged once with its name", qm_count_logs(env, "qm_stub disabled", "simulated error loading"), 1)
    eq("MD1 file fails: the load line", env.logs[#env.logs],
        "[Quartermaster] loaded (v0.2.0): store, tablet, organize; disabled: qm_stub.")
    works("MD1 file fails", env, true)

    -- Its install throws.
    env = load({ { name = "qm_stub", }, }, { qm_stub = { install = function() error("simulated stub install failure", 0) end, }, })
    eq("MD1 install throws: logged once with its name", qm_count_logs(env, "qm_stub disabled", "simulated stub install"), 1)
    eq("MD1 install throws: the load line", env.logs[#env.logs],
        "[Quartermaster] loaded (v0.2.0): store, tablet, organize; disabled: qm_stub.")
    works("MD1 install throws", env, true)

    -- Its install returns false, saying nothing itself: the load line names it, once.
    env = load({ { name = "qm_stub", round_end = { hook = "Quartermaster.stub.roundEnd", call = "reset", }, }, },
        { qm_stub = { install = function() return false end, reset = function() end, }, })
    eq("MD1 install returns false: named once, in the load line", lines(env, "qm_stub"),
        "[Quartermaster] loaded (v0.2.0): store, tablet, organize; disabled: qm_stub.")
    eq("MD1 install returns false: its roundEnd hook not added", env.hooks.roundEnd["Quartermaster.stub.roundEnd"], nil)
    works("MD1 install returns false", env, true)

    -- One that installs: its roundEnd hook added and called.
    local resets = 0
    env = load({ { name = "qm_stub", round_end = { hook = "Quartermaster.stub.roundEnd", call = "reset", }, }, },
        { qm_stub = { install = function() return true end, reset = function() resets = resets + 1 end, }, })
    eq("MD1 installed: the plain load line", env.logs[#env.logs], "[Quartermaster] loaded (v0.2.0).")
    eq("MD1 installed: the module at Quartermaster.qm_stub", type(Quartermaster.qm_stub), "table")
    env.hooks.roundEnd["Quartermaster.stub.roundEnd"]()
    eq("MD1 installed: its roundEnd call", resets, 1)

    -- The Sell tab module's file fails to load, or its install throws: the window works without it.
    env = load(nil, { sell_tab = "simulated error loading sell_tab.lua", })
    eq("MD1 sell_tab.lua fails: logged", qm_count_logs(env, "sell_tab disabled", "simulated error loading sell_tab.lua"), 1)
    eq("MD1 sell_tab.lua fails: the load line", env.logs[#env.logs],
        "[Quartermaster] loaded (v0.2.0): store, tablet, organize; disabled: sell_tab.")
    works("MD1 sell_tab.lua fails", env, false)
    env = load(nil, { sell_tab = function(real_dofile)
        local m = real_dofile(mod_dir .. "/Lua/sell_tab.lua")
        m.install = function() error("simulated sell_tab install failure", 0) end
        return m
    end, })
    eq("MD1 sell_tab install throws: logged", qm_count_logs(env, "sell_tab disabled", "simulated sell_tab install"), 1)
    eq("MD1 sell_tab install throws: the load line", env.logs[#env.logs],
        "[Quartermaster] loaded (v0.2.0): store, tablet, organize; disabled: sell_tab.")
    works("MD1 sell_tab install throws", env, false)

    -- The window fails: its tab modules are skipped and not named (the window is).
    env = load({ { name = "qm_stub_tab", parent = "tablet", }, }, { tablet = "simulated error loading tablet.lua", })
    eq("MD1 tablet.lua fails: the load line", env.logs[#env.logs],
        "[Quartermaster] loaded (v0.2.0): store, organize; disabled: tablet.")
    eq("MD1 tablet.lua fails: its tabs not named", lines(env, "sell_tab") .. lines(env, "qm_stub_tab"), "")
    eq("MD1 tablet.lua fails: the store works", Quartermaster.store.is_active(), true)
end)

run_test("MD2 a tab module added only through the module list: its button on both frames after Sell, stepped only by "
    .. "its state while not shown, built, read and rendered while shown (one reader a frame, no Manifest count), hidden "
    .. "by its switch, and dropped alone when it throws", function()
    local env = new_env({ multiplayer = false, })
    local stub = md_stub_tab(env)
    md_load(env, { { name = "qm_stub_tab", parent = "tablet", }, }, { qm_stub_tab = stub, })
    eq("MD2 the plain load line", env.logs[#env.logs], "[Quartermaster] loaded (v0.2.0).")
    local W = sl_world(env)
    W.sellable(W.P.knife, 0)
    local mm = qm_finder_tablet(env, W, W.tablet)
    qm_think(env)
    local view = sl_view(W)
    local button = view.tab_buttons.stub
    eq("MD2 its button", button ~= nil and button.UserData, "qm_tab:stub")
    eq("MD2 its label", button.Text.Value, "Buy")
    local header = button.Parent
    eq("MD2 after Sell in the header", header._children[#header._children - 1], button)
    eq("MD2 the header's Sell before it", header._children[#header._children - 2], view.tab_buttons.sell)
    eq("MD2 live", md_look(button), "visible/true")
    eq("MD2 its tooltip", button.ToolTip.SanitizedValue, "Stub tip")
    eq("MD2 on the finder's frame too", md_look(md_finder_button(mm, "stub")), "visible/true")

    -- Not shown: its state each frame and nothing else.
    stub.calls = {}
    for _ = 1, 5 do qm_frame(env) end
    eq("MD2 on the Manifest: state each frame, nothing else",
        tostring(stub.calls.state) .. "/" .. tostring(stub.calls.read) .. "/" .. tostring(stub.calls.drop) .. "/"
        .. tostring(stub.calls.build) .. "/" .. tostring(stub.calls.render), "5/nil/nil/nil/nil")

    -- Shown: built once, its panel in place of the list, read and rendered each frame; the Manifest not counted and
    -- the Sell tab not read.
    button.OnClicked()
    eq("MD2 shown", view.tab, "stub")
    eq("MD2 built once", stub.calls.build, 1)
    eq("MD2 its panel shown, the list hidden", tostring(view.stub.panel.Visible) .. "/" .. tostring(view.list.Visible),
        "true/false")
    eq("MD2 selected", button.Selected, true)
    local reads = W.reads
    stub.calls = {}
    env.now = env.now + 5
    for _ = 1, 3 do qm_frame(env) end
    eq("MD2 shown: read and rendered each frame", tostring(stub.calls.read) .. "/" .. tostring(stub.calls.render), "3/3")
    eq("MD2 its rows and footer from the window's ui helpers", view.stub.text.Text, "Stub rendered 3")
    check("MD2 its row and picker", qm_find(view.stub.list.Content, "qm_stub_row") ~= nil
        and view.stub.picker.all.UserData == "qm_stub_all")
    eq("MD2 no Manifest count while it shows", Quartermaster.tablet.is_scanning(), false)
    eq("MD2 the Sell tab not read", W.reads, reads)

    -- The Sell tab shown: the stub told once to drop its read, then nothing but its state.
    view.tab_buttons.sell.OnClicked()
    sl_settle(env, view)
    eq("MD2 on Sell", view.tab, "sell")
    check("MD2 Sell reads", W.reads > reads)
    eq("MD2 told once to drop its read", stub.calls.drop, 1)
    local read_calls = stub.calls.read
    for _ = 1, 3 do qm_frame(env) end
    eq("MD2 then not read", stub.calls.read .. "/" .. stub.calls.drop, read_calls .. "/1")

    -- Its switch off, live: hidden on both frames, out of the row; a window on it back on the Manifest.
    button.OnClicked()
    qm_frame(env)
    eq("MD2 back on it", view.tab, "stub")
    env.settings.StubTab.Value = false
    qm_frame(env)
    eq("MD2 switch off: on the Manifest", view.tab, "manifest")
    eq("MD2 switch off: hidden", md_look(button), "hidden")
    eq("MD2 switch off: hidden on the finder's frame", md_look(md_finder_button(mm, "stub")), "hidden")
    eq("MD2 switch off: Sell still shown", md_look(view.tab_buttons.sell), "visible/true")
    env.settings.StubTab.Value = true
    qm_frame(env)
    eq("MD2 switch on: back", md_look(button) .. "," .. md_look(md_finder_button(mm, "stub")), "visible/true,visible/true")

    -- A render that throws: logged once, the tab off for this load (greyed with why), the window back on the
    -- Manifest; the stub is not called again, and the other tabs keep working.
    button.OnClicked()
    stub.throw.render = true
    qm_frame(env)
    qm_frame(env)
    eq("MD2 a throw: logged once", qm_count_logs(env, "tablet error", "Stub.render", "simulated stub render failure"), 1)
    eq("MD2 a throw: on the Manifest", view.tab, "manifest")
    eq("MD2 a throw: greyed", md_look(button) .. "," .. md_look(md_finder_button(mm, "stub")), "visible/false,visible/false")
    eq("MD2 a throw: why", button.ToolTip.SanitizedValue, "Stub off for this load.")
    eq("MD2 a throw: off for the load", Quartermaster.tablet.is_tab_broken("stub"), true)
    stub.calls = {}
    button.OnClicked()
    for _ = 1, 3 do qm_frame(env) end
    eq("MD2 a throw: not called again", next(stub.calls), nil)
    eq("MD2 a throw: a click shows nothing", view.tab, "manifest")
    sl_open(env, view)
    eq("MD2 a throw: Sell works", view.tab .. "/" .. tostring(Quartermaster.sell_tab.get_sell().result ~= nil), "sell/true")
    view.tab_buttons.manifest.OnClicked()
    qm_think(env)
    eq("MD2 a throw: the Manifest works", qm_row_text(view, "revolver", "qm_total"), "7")
    eq("MD2 a throw: nothing else logged", #qm_tablet_logs(env), 1)
end)

run_test("MD3 a tab module needs nothing of selling: with the store not loaded and SellingEnabled and SellFromWindow "
    .. "off, it is shown, read and rendered, and uses the shared outpost checks", function()
    local env = new_env({ multiplayer = false, })
    env.settings.SellingEnabled.Value = false
    env.settings.SellFromWindow.Value = false
    local stub = md_stub_tab(env, { outpost = true, })
    md_load(env, { { name = "qm_stub_tab", parent = "tablet", }, },
        { qm_stub_tab = stub, store = "simulated error loading store.lua", })
    eq("MD3 the load line", env.logs[#env.logs], "[Quartermaster] loaded (v0.2.0): tablet, organize; disabled: store.")
    local W = sl_world(env)
    W.sellable(W.P.knife, 0)
    local mm = qm_finder_tablet(env, W, W.tablet)
    qm_think(env)
    local view = sl_view(W)
    eq("MD3 Sell hidden", md_look(view.tab_buttons.sell) .. "," .. md_look(md_finder_button(mm, "sell")), "hidden,hidden")
    eq("MD3 the outpost checks: docked at a friendly outpost with a store", stub.place, "ok")
    eq("MD3 the stub live", md_look(view.tab_buttons.stub), "visible/true")
    view.tab_buttons.stub.OnClicked()
    stub.calls = {}
    qm_frame(env)
    eq("MD3 shown, read and rendered", view.tab .. "/" .. tostring(stub.calls.read) .. "/" .. tostring(stub.calls.render),
        "stub/1/1")
    view.stub.button.OnClicked()
    eq("MD3 its footer button", view.stub.clicks, 1)
    -- Undocked: the shared check greys it, with why.
    W.undock(Submarine.MainSub, W.outpost)
    qm_frame(env)
    eq("MD3 undocked: greyed, back on the Manifest", md_look(view.tab_buttons.stub) .. "/" .. view.tab,
        "visible/false/manifest")
    eq("MD3 undocked: why", view.tab_buttons.stub.ToolTip.SanitizedValue, "Stub: outpost")
    eq("MD3 nothing logged", #qm_tablet_logs(env), 0)
    eq("MD3 Sell not read", W.reads, 0)
end)

run_test("MD4a SellingEnabled, live with the store open: off, the quality lines go at once and the store is vanilla "
    .. "(the sale not steered); on again, an open store rebuilds its lists, the lines and the steering back", function()
    local env = new_env({ multiplayer = false, start_time = 100, })
    env.load_mod()
    local knife = env.new_prefab("divingknife", 29, false)
    local w = env.new_world(env.new_store_info("merchant_md4", 5000), {
        env.new_item(knife, { id = 381, quality = 0, condition = 100, }),
        env.new_item(knife, { id = 382, quality = 3, condition = 95, }),
        env.new_item(knife, { id = 383, quality = 0, condition = 100, }),
        env.new_item(knife, { id = 384, quality = 3, condition = 95, }),
    }, {})
    local function row() return find_row(w.store_raw.storeSellList.Content, knife) end
    local function choose_masterwork()
        row().FindChild("sbq_quality_group", false)._children[2].FindChild("sbq_q_plus", false).OnClicked()
    end
    w.store_raw.RefreshStoreSellList()
    check("MD4a on: the quality lines", row().FindChild("sbq_quality_group", false) ~= nil)
    -- Off while the store is open: the first callback to notice removes the lines.
    local r = row()
    env.settings.SellingEnabled.Value = false
    w.store_raw.UpdateOwnedItems()
    eq("MD4a off: the lines gone at once", r.FindChild("sbq_quality_group", false), nil)
    w.store_raw.RefreshStoreSellList()
    eq("MD4a off: none after a rebuild", row().FindChild("sbq_quality_group", false), nil)
    eq("MD4a off: the vanilla owned text", row().FindChild("owned", true).Text.SanitizedValue, "Owned: 4")
    w.store_raw.ModifySellQuantity(env.new_purchased_item(knife, 1), 1)
    w.store_raw.SellItems(env.StoreTab.Sell)
    eq("MD4a off: the sale as vanilla (first copy)", env.removed_queue[1] and env.removed_queue[1].ID, 381)
    -- On again: the first callback to notice asks the open store to rebuild its lists; the lines and steering back.
    w.store_raw.needsRefresh, w.store_raw.needsItemsToSellRefresh = false, false
    env.settings.SellingEnabled.Value = true
    w.store_raw.UpdateOwnedItems()
    eq("MD4a on again: a rebuild asked", tostring(w.store_raw.needsRefresh) .. "/"
        .. tostring(w.store_raw.needsItemsToSellRefresh), "true/true")
    w.store_raw.UpdateOwnedItems()
    w.store_raw.RefreshStoreSellList()
    check("MD4a on again: the lines", row().FindChild("sbq_quality_group", false) ~= nil)
    choose_masterwork()
    w.store_raw.SellItems(env.StoreTab.Sell)
    eq("MD4a on again: the chosen Masterwork sold", env.removed_queue[2] and env.removed_queue[2].ID, 382)
    -- StoreQualityLines on throughout: SellingEnabled alone turned the store vanilla.
    eq("MD4a StoreQualityLines left on", env.settings.StoreQualityLines.Value, true)
end)

run_test("MD4b SellingEnabled, live with a window on the Sell tab: off, the tab hidden on both frames and the window "
    .. "back on the Manifest, nothing read, a quick sell does nothing; on again, the tab back the next frame", function()
    local env = new_env({ multiplayer = false, })
    env.load_mod()
    env.settings.QuickSell.Value = true
    local W = sl_world(env)
    W.sellable(W.P.knife, 0)
    W.sellable(W.P.knife, 0)
    local mm = qm_finder_tablet(env, W, W.tablet)
    qm_think(env)
    local view = sl_view(W)
    sl_open(env, view)
    eq("MD4b on Sell", view.tab, "sell")
    check("MD4b Suggest shown", qm_find(view.sell.panel, "qm_sell_suggest") ~= nil)
    local one = sl_line(view, "divingknife", 0).FindChild("qm_sell_one", false)
    env.settings.SellingEnabled.Value = false
    -- No frame between: the quick button sells nothing.
    one.OnClicked()
    eq("MD4b off, no frame: the quick sell sells nothing", #W.sales, 0)
    qm_frame(env)
    eq("MD4b off: on the Manifest", view.tab, "manifest")
    eq("MD4b off: hidden on both frames", md_look(view.tab_buttons.sell) .. "," .. md_look(md_finder_button(mm, "sell")),
        "hidden,hidden")
    local reads = W.reads
    env.now = env.now + 30
    for _ = 1, 5 do qm_frame(env) end
    eq("MD4b off: nothing read", W.reads, reads)
    view.tab_buttons.sell.OnClicked()
    eq("MD4b off: a click shows nothing", view.tab, "manifest")
    -- On again, no time passing: back the next frame.
    env.settings.SellingEnabled.Value = true
    qm_frame(env)
    eq("MD4b on again: live on both frames the next frame",
        md_look(view.tab_buttons.sell) .. "," .. md_look(md_finder_button(mm, "sell")), "visible/true,visible/true")
    sl_open(env, view)
    eq("MD4b on again: the tab", view.tab, "sell")
    sl_line(view, "divingknife", 0).FindChild("qm_sell_one", false).OnClicked()
    eq("MD4b on again: a quick sell sells", #W.sales, 1)
    -- Off and on again within one status check's interval (SELL_STATUS_INTERVAL): back the next frame all the same.
    env.now = env.now + Quartermaster.sell_tab.SELL_STATUS_INTERVAL
    qm_frame(env)
    env.settings.SellingEnabled.Value = false
    qm_frame(env)
    eq("MD4b off again: hidden", md_look(view.tab_buttons.sell), "hidden")
    env.settings.SellingEnabled.Value = true
    qm_frame(env)
    eq("MD4b on at once: live the next frame", md_look(view.tab_buttons.sell), "visible/true")
    eq("MD4b nothing logged", #qm_tablet_logs(env), 0)
end)

run_test("MD4c SellingEnabled off with a sale's yes/no box open: the box closes the next frame, with the window shown "
    .. "or not, and Yes sells nothing even with no frame between; on again, a sale goes through", function()
    local function case(frame, window_closed)
        local env, W, _, view, box, knives, revolvers = sl_quoted()
        if window_closed then
            qm_find(view.root, "qm_close").OnClicked()
            qm_frame(env)
        end
        env.settings.SellingEnabled.Value = false
        if frame then qm_frame(env) end
        local closed = box.Closed
        box.Buttons[1].OnClicked()
        return #W.sales .. "/" .. sl_removed(knives) .. "/" .. sl_removed(revolvers) .. "|" .. tostring(closed), env, W, view
    end
    eq("MD4c off, a frame: the box closed, nothing sold", (case(true)), "0/0/0|true")
    eq("MD4c off, no frame: nothing sold", (case(false)), "0/0/0|false")
    eq("MD4c off, no window shown, a frame: the box closed, nothing sold", (case(true, true)), "0/0/0|true")
    local _, env, W, view = case(true)
    env.settings.SellingEnabled.Value = true
    sl_open(env, view)
    view.sell.confirm.OnClicked()
    env.message_boxes[#env.message_boxes].Buttons[1].OnClicked()
    eq("MD4c on again: the sale goes through", #W.sales > 0, true)
end)

run_test("MD6a FinderTab off hides the Item Finder tab on the Manifest's frame (out of the row); on again it is back",
    function()
    local env = new_env({ multiplayer = false, })
    env.load_mod()
    local W = qm_tf_world(env)
    qm_think(env)
    local view = qm_tablet_view(W)
    eq("MD6a on: shown", md_look(view.tab_buttons.finder), "visible/true")
    env.settings.FinderTab.Value = false
    qm_frame(env)
    eq("MD6a off: hidden", md_look(view.tab_buttons.finder), "hidden")
    eq("MD6a off: the Manifest's own still shown", md_look(view.tab_buttons.manifest), "visible/true")
    env.settings.FinderTab.Value = true
    qm_frame(env)
    eq("MD6a on again: shown", md_look(view.tab_buttons.finder), "visible/true")
end)

-- The tab buttons a row lays out (GUILayoutGroup.Recalculate, GUILayoutGroup.cs:124-196: children with
-- IgnoreLayoutGroups left out, the others stretched to the row with RelativeSpacing between): { [UserData] = width in
-- pixels } on a frame frame_px wide whose row is row_share of it.
local function md_row_widths(row, row_share, frame_px)
    local sum, n = 0, 0
    for _, c in ipairs(row._children) do
        if c.IgnoreLayoutGroups ~= true then
            sum = sum + c.RectTransform.RelativeSize.X
            n = n + 1
        end
    end
    sum = sum + (n - 1) * (row.RelativeSpacing or 0)
    local out = {}
    for _, c in ipairs(row._children) do
        if c.IgnoreLayoutGroups ~= true and type(c.UserData) == "string" then
            out[c.UserData] = c.RectTransform.RelativeSize.X / sum * row_share * frame_px
        end
    end
    return out
end

run_test("MD6b a window opened with Sell off and a tab module on: Sell hidden on both frames from the first frame, the "
    .. "tab live; four tabs (Manifest, Item Finder, Sell, Buy) fit both rows with whole labels at 1920x1080; a tab "
    .. "whose switch is off at open, with no tooltip, hidden on both frames", function()
    local env = new_env({ multiplayer = false, })
    env.settings.SellingEnabled.Value = false
    local stub = md_stub_tab(env)
    md_load(env, { { name = "qm_stub_tab", parent = "tablet", }, }, { qm_stub_tab = stub, })
    local W = sl_world(env)
    W.sellable(W.P.knife, 0)
    local mm = qm_finder_tablet(env, W, W.tablet)
    qm_frame(env)
    local view = sl_view(W)
    eq("MD6b Sell hidden on both frames from the first frame",
        md_look(view.tab_buttons.sell) .. "," .. md_look(md_finder_button(mm, "sell")), "hidden,hidden")
    eq("MD6b the stub live on both", md_look(view.tab_buttons.stub) .. "," .. md_look(md_finder_button(mm, "stub")),
        "visible/true,visible/true")
    qm_think(env)
    view.tab_buttons.stub.OnClicked()
    qm_frame(env)
    eq("MD6b the stub shows", view.tab .. "/" .. tostring(view.stub.panel.Visible), "stub/true")
    eq("MD6b nothing read for Sell", W.reads, 0)

    -- Selling on: four tabs on each row, each label whole at the stub font (8 pixels a character) on a 1920x1080
    -- screen (the window 0.4 of it wide, Items/quartermastertablet.xml and the hotkey's frame); each scales down to fit
    -- (AutoScaleHorizontal) where the game's font is wider.
    env.settings.SellingEnabled.Value = true
    view.tab_buttons.manifest.OnClicked()
    qm_frame(env)
    local tablet = Quartermaster.tablet
    local frame_px = tablet.WINDOW_SIZE[1] * 1920
    local header = view.tab_buttons.manifest.Parent
    local rows = {
        header = md_row_widths(header, view.root.RectTransform.RelativeSize.X, frame_px),
        finder = md_row_widths(qm_finder_group(mm), tablet.FINDER_TABS_SIZE[1], frame_px),
    }
    for name, widths in pairs(rows) do
        local shown = 0
        for _, id in ipairs({ "manifest", "finder", "sell", "stub", }) do
            local button = name == "header" and view.tab_buttons[id] or md_finder_button(mm, id)
            local w = widths["qm_tab:" .. id]
            check("MD6b " .. name .. " " .. id .. " laid out", w ~= nil)
            if w ~= nil then
                shown = shown + 1
                local text_px = GUI.Style.Font.MeasureString(button.Text).X
                check("MD6b " .. name .. " " .. id .. ": its label whole (" .. text_px .. " of " .. string.format("%.0f", w)
                    .. " pixels)", text_px <= w)
                eq("MD6b " .. name .. " " .. id .. ": scaled to fit", button.TextBlock.AutoScaleHorizontal, true)
            end
        end
        eq("MD6b " .. name .. ": four tabs", shown, 4)
    end
    -- The finder's row starts right of its mode buttons: three of 0.25 in a group 0.5 of the finder's inner frame
    -- (MiniMap.cs:241-264), the frame less GUIStyle.ItemFrameMargin (50 pixels wide at 1920x1080, scaled with the
    -- screen, GUIStyle.cs:207-211, 310), centred; at the frame's 768 pixels they end at 294.
    local margin = 50
    local mode_right = (margin / 2 + 0.375 * (frame_px - margin)) / frame_px
    local row_left = 1 - tablet.FINDER_TABS_OFFSET[1] - tablet.FINDER_TABS_SIZE[1]
    check("MD6b the finder's row clears its mode buttons (" .. string.format("%.0f of %.0f", row_left * frame_px,
        mode_right * frame_px) .. " pixels)", row_left > mode_right)

    -- A tab whose switch is off when its window opens, its state with no tooltip: hidden on both frames.
    env = new_env({ multiplayer = false, })
    stub = md_stub_tab(env, { tip = false, })
    env.settings.StubTab.Value = false
    md_load(env, { { name = "qm_stub_tab", parent = "tablet", }, }, { qm_stub_tab = stub, })
    W = sl_world(env)
    mm = qm_finder_tablet(env, W, W.tablet)
    qm_frame(env)
    view = sl_view(W)
    eq("MD6b switch off at open: hidden on both frames",
        md_look(view.tab_buttons.stub) .. "," .. md_look(md_finder_button(mm, "stub")), "hidden,hidden")
    eq("MD6b nothing logged", #qm_tablet_logs(env), 0)
end)

run_test("MD7 a tab whose count throws when its tab opens is turned off, and the category buttons are the Manifest's own, "
    .. "then and frames later", function()
    local env = new_env({ multiplayer = false, })
    local stub = md_stub_tab(env, { count = true, })
    md_load(env, { { name = "qm_stub_tab", parent = "tablet", }, }, { qm_stub_tab = stub, })
    local W = qm_world(env)
    qm_think(env)
    local view = qm_tablet_view(W)
    local before = qm_cat_states(view)
    check("MD7 the Manifest lists categories", before:find(",", 1, true) ~= nil, before)
    stub.throw.count = true
    view.tab_buttons.stub.OnClicked()
    eq("MD7 logged once", qm_count_logs(env, "tablet error", "Stub.count", "simulated stub count failure"), 1)
    eq("MD7 on the Manifest", view.tab, "manifest")
    eq("MD7 the Manifest's category buttons", (qm_cat_states(view)), before)
    env.now = env.now + 10
    for _ = 1, 5 do qm_frame(env) end
    eq("MD7 the same frames later", (qm_cat_states(view)), before)
end)

run_test("MD8 the Item Finder row's close button is as wide as the Manifest's and in its place with two, three, four or "
    .. "five tabs shown; WN3's own measure with a fourth tab module", function()
    local env = new_env({ multiplayer = false, })
    local stub = md_stub_tab(env)
    local stub2 = md_stub_tab(env, { id = "stub2", switch = "Stub2Tab", label = "Crew", })
    md_load(env, { { name = "qm_stub_tab", parent = "tablet", }, { name = "qm_stub2_tab", parent = "tablet", }, },
        { qm_stub_tab = stub, qm_stub2_tab = stub2, })
    local W = sl_world(env)
    W.sellable(W.P.knife, 0)
    local mm = qm_finder_tablet(env, W, W.tablet)
    qm_think(env)
    local view = sl_view(W)
    local tablet = Quartermaster.tablet
    local header = view.close_button.Parent
    local cases = {
        { 5, function() end, },
        { 4, function() env.settings.Stub2Tab.Value = false end, },
        { 3, function() env.settings.StubTab.Value = false end, },
        { 2, function() env.settings.SellingEnabled.Value = false end, },
        { 4, function()
            env.settings.SellingEnabled.Value = true
            env.settings.StubTab.Value = true
        end, },
    }
    for _, c in ipairs(cases) do
        c[2]()
        qm_frame(env)
        local label = "MD8 " .. c[1] .. " tabs"
        local group = qm_finder_group(mm)
        local h = md_row_widths(header, tablet.ROOT_SIZE[1], 1)
        local f = md_row_widths(group, tablet.FINDER_TABS_SIZE[1], 1)
        local shown = 0
        for ud in pairs(h) do
            if ud:find("^qm_tab:") then shown = shown + 1 end
        end
        eq(label .. " shown", shown, c[1])
        check(label .. ": the close buttons as wide", math.abs(h.qm_close - f.qm_close) < 0.002,
            string.format("%.4f vs %.4f", f.qm_close, h.qm_close))
        eq(label .. ": last in the finder's row", group._children[#group._children].UserData, "qm_close")
        eq(label .. ": last in the header", header._children[#header._children], view.close_button)
    end
    -- Both rows end at the same place: the Manifest's root, centred, and the finder's row inset from the right.
    local group = qm_finder_group(mm)
    check("MD8 the rows end at the same place", math.abs((1 + tablet.ROOT_SIZE[1]) / 2
        - (1 - group.RectTransform.RelativeOffset.X)) < 0.002)

    -- WN3's own measure (every child of each row) with a fourth tab module added through the list as the contract says.
    env = new_env({ multiplayer = false, })
    stub = md_stub_tab(env)
    md_load(env, { { name = "qm_stub_tab", parent = "tablet", }, }, { qm_stub_tab = stub, })
    W = sl_world(env)
    W.sellable(W.P.knife, 0)
    mm = qm_finder_tablet(env, W, W.tablet)
    qm_think(env)
    view = sl_view(W)
    view.tab_buttons.finder.OnClicked()
    qm_frame(env)
    group = qm_finder_group(mm)
    local close = group.FindChild("qm_close", false)
    local root = view.root
    local close_w = view.close_button.RectTransform.RelativeSize.X / wn_width_sum(view.close_button.Parent)
        * root.RectTransform.RelativeSize.X
    local g_sum = wn_width_sum(group) + (#group._children - 1) * group.RelativeSpacing
    local finder_close_w = close.RectTransform.RelativeSize.X / g_sum * group.RectTransform.RelativeSize.X
    check("MD8 WN3 with four tabs: as wide as the Manifest's", math.abs(finder_close_w - close_w) < 0.002,
        finder_close_w .. " vs " .. close_w)
end)

run_test("MD9 a Sell tab the window turned off never sells: Yes on a box whose state cannot be read sells nothing, a "
    .. "quick sell button left on screen sells nothing, and the window's turning it off closes an open box", function()
    -- The box's state cannot be read (ui.box_open: false, false), so the tab cannot see it open; its render throws.
    local env, W, _, _, box, knives = sl_quoted()
    local ui = Quartermaster.tablet.ui
    ui.box_open = function() return false, false end
    Quartermaster.sell_tab.render = function() error("simulated Sell render failure", 0) end
    for _ = 1, 3 do qm_frame(env) end
    eq("MD9 the tab off", Quartermaster.tablet.is_tab_broken("sell"), true)
    box.Buttons[1].OnClicked()
    eq("MD9 Yes sells nothing", #W.sales .. "/" .. sl_removed(knives), "0/0")

    -- A quick sell button still on screen.
    env = new_env({ multiplayer = false, })
    env.load_mod()
    env.settings.QuickSell.Value = true
    W = sl_world(env)
    W.sellable(W.P.knife, 0)
    qm_think(env)
    local view = sl_view(W)
    sl_open(env, view)
    local one = sl_line(view, "divingknife", 0).FindChild("qm_sell_one", false)
    Quartermaster.sell_tab.render = function() error("simulated Sell render failure", 0) end
    qm_frame(env)
    eq("MD9 quick: the tab off", Quartermaster.tablet.is_tab_broken("sell"), true)
    one.OnClicked()
    eq("MD9 quick: sells nothing", #W.sales, 0)

    -- The box readable: turning the tab off closes it at once (Sell's own tick no longer runs).
    local view2
    env, W, _, view2, box, knives = sl_quoted()
    Quartermaster.sell_tab.render = function() error("simulated Sell render failure", 0) end
    qm_frame(env)
    eq("MD9 the box closed by the window", box.Closed, true)
    eq("MD9 back on the Manifest", view2.tab, "manifest")
    box.Buttons[1].OnClicked()
    eq("MD9 nothing sold", #W.sales .. "/" .. sl_removed(knives), "0/0")
end)

run_test("MD10 a module file that gives no module table (true, a number) is logged with its name and the rest load",
    function()
    for _, value in ipairs({ true, 7, }) do
        local env = new_env({ multiplayer = false, })
        md_load(env, { { name = "qm_stub", }, }, { qm_stub = function() return value end, })
        local label = "MD10 " .. type(value)
        eq(label .. ": logged with its name", qm_count_logs(env, "qm_stub disabled", "its file gave " .. type(value)), 1)
        eq(label .. ": the load line", env.logs[#env.logs],
            "[Quartermaster] loaded (v0.2.0): store, tablet, organize; disabled: qm_stub.")
        eq(label .. ": nothing at Quartermaster.qm_stub", Quartermaster.qm_stub, nil)
        eq(label .. ": the store works", Quartermaster.store.is_active(), true)
        eq(label .. ": the window works", Quartermaster.tablet.is_active(), true)
    end
end)

run_test("MD11 two held tablets, their windows on two different tab modules (Sell and a stub): one tab reads a frame, the "
    .. "other's state only", function()
    local env = new_env({ multiplayer = false, })
    local stub = md_stub_tab(env)
    md_load(env, { { name = "qm_stub_tab", parent = "tablet", }, }, { qm_stub_tab = stub, })
    local W = sl_world(env)
    W.sellable(W.P.knife, 0)
    W.sellable(W.P.knife, 0)
    local second = qm_new_tablet(env, W, 50)
    W.captain._held = { W.tablet, second, }
    qm_think(env)
    local views = Quartermaster.tablet.get_views()
    local a, b = views[W.tablet.ID], views[second.ID]
    check("MD11 two windows", a ~= nil and b ~= nil and a ~= b)
    a.tab_buttons.sell.OnClicked()
    b.tab_buttons.stub.OnClicked()
    eq("MD11 on two tabs", a.tab .. "/" .. b.tab, "sell/stub")
    local sell_tab = Quartermaster.sell_tab
    local real_read, sell_reads = sell_tab.read, 0
    sell_tab.read = function(now, shown)
        if shown then sell_reads = sell_reads + 1 end
        return real_read(now, shown)
    end
    local both, none = 0, 0
    for _ = 1, 20 do
        local s0, t0 = sell_reads, stub.calls.read or 0
        qm_frame(env)
        local n = (sell_reads - s0) + ((stub.calls.read or 0) - t0)
        if n > 1 then both = both + 1 end
        if n == 0 then none = none + 1 end
    end
    sell_tab.read = real_read
    eq("MD11 never two readers in a frame", both, 0)
    eq("MD11 one reader every frame", none, 0)
    eq("MD11 the stub's state each frame", stub.calls.state >= 20, true)
    eq("MD11 nothing logged", #qm_tablet_logs(env), 0)
end)

-- =================================================================================================
-- SV1: Suggest narrows the Sell list to the item types in the cart (sell_tab.lua's suggest.click)
-- =================================================================================================

-- The item types the Sell list shows (its rows), in order.
local function sv_heads(view)
    local out = {}
    for _, c in ipairs(view.sell.list.Content._children) do
        local pid = tostring(c.UserData):match("^qm_sell_head:(.*)$")
        if pid ~= nil then out[#out + 1] = pid end
    end
    return table.concat(out, ",")
end

-- Whether the list is narrowed: the Suggest button reads Show all.
local function sv_narrowed(view)
    return view.sell.suggest.Text.Value == "Show all"
end

-- The Suggest world, the Sell tab shown, the recipes read; the knife put in the cart by hand.
local function sv_world()
    local env = new_env({ multiplayer = false, })
    env.load_mod()
    local W = sg_world(env)
    qm_think(env)
    local view = sl_view(W)
    sl_open(env, view)
    sg_scan(env, view)
    sl_row_click(view, "divingknife", "qm_sell_row_all")
    sl_settle(env, view)
    return env, W, view
end

-- Suggest clicked (after Show all when the list is narrowed already), then the frames until the list is drawn.
local function sv_suggest(env, view)
    sg_show_all(view)
    view.sell.suggest.OnClicked()
    sl_settle(env, view)
end

local SV_ALL = "chalcopyrite,copper,divingknife,fulgurium,steel,alloy,wire" -- by name; the alloy's is the long one
local SV_VIEW = "copper,divingknife,fulgurium,steel"

run_test("SV1a Suggest shows only the item types in the cart (the suggested ones and one put in by hand), each with every "
    .. "line and its picker; a row lowered to 0 stays; the footer covers the cart; Show all brings the whole list back "
    .. "with the cart kept", function()
    local env, W, view = sv_world()
    eq("SV1a the whole list first", sv_heads(view), SV_ALL)
    eq("SV1a the button", view.sell.suggest.Text.Value, "Suggest")
    local function sellable(v) return (sl_line_text(view, "steel", v) or ""):match("^[^|]*|([^|]*)") end
    local before = sellable(0) .. "," .. sellable(1) .. "," .. sellable(3)
    eq("SV1a steel's sellable counts first", before, "2,3,7")
    view.sell.suggest.OnClicked()
    sl_settle(env, view)
    eq("SV1a narrowed to the cart's types", sv_heads(view), SV_VIEW)
    eq("SV1a steel with all its lines", sl_list(view):match("h:steel,[^h]*"), "h:steel,steel/0,steel/1,steel/3")
    eq("SV1a steel's lines: the full sellable counts", sellable(0) .. "," .. sellable(1) .. "," .. sellable(3), before)
    check("SV1a steel's row picker", sl_head(view, "steel").FindChild("qm_sell_row_more", false) ~= nil
        and sl_head(view, "steel").FindChild("qm_sell_row_less", false) ~= nil)
    eq("SV1a the button reads Show all, live", view.sell.suggest.Text.Value .. "/" .. tostring(view.sell.suggest.Enabled),
        "Show all/true")
    eq("SV1a its tooltip", view.sell.suggest.ToolTip.SanitizedValue,
        "Show every item that can be sold again. The cart is kept.")
    local in_cart = 0
    for _, q in pairs(Quartermaster.sell_tab.get_sell().cart) do in_cart = in_cart + q end
    eq("SV1a the footer counts the whole cart", sl_footer(view):match("^Cart: (%d+) items"), tostring(in_cart))
    -- More than suggested, and a row lowered to 0: it stays.
    sl_click(view, "steel", 3, "qm_sell_more")
    sl_row_click(view, "copper", "qm_sell_row_none")
    sl_settle(env, view)
    eq("SV1a copper at 0 stays", sv_heads(view), SV_VIEW)
    view.search.Text = "steel"
    sl_settle(env, view)
    view.search.Text = ""
    sl_settle(env, view)
    eq("SV1a copper at 0 stays when the list is walked again", sv_heads(view), SV_VIEW)
    check("SV1a steel's Excellent line in the cart", (Quartermaster.sell_tab.get_sell().cart[sl_key("steel", 3)] or 0) > 0)
    local cart = sg_cart()
    view.sell.suggest.OnClicked()
    sl_settle(env, view)
    eq("SV1a Show all: the whole list", sv_heads(view), SV_ALL)
    eq("SV1a Show all: the cart kept", sg_cart(), cart)
    eq("SV1a Show all: the button reads Suggest again", view.sell.suggest.Text.Value, "Suggest")
    eq("SV1a nothing sold", #W.sales, 0)
end)

run_test("SV1b narrowed: a search looks through the whole list; a type added from it stays once the search is cleared; a "
    .. "category narrows within the view", function()
    local env, _, view = sv_world()
    sv_suggest(env, view)
    view.search.Text = "wire"
    sl_settle(env, view)
    eq("SV1b the search finds a type outside the view", sv_heads(view), "wire")
    eq("SV1b still narrowed", sv_narrowed(view), true)
    sl_row_click(view, "wire", "qm_sell_row_more")
    view.search.Text = ""
    sl_settle(env, view)
    eq("SV1b cleared: the view with the wire", sv_heads(view), "copper,divingknife,fulgurium,steel,wire")
    qm_click_cat(env, view, "Material")
    sl_settle(env, view)
    eq("SV1b Material within the view (not the ore or the alloy)", sv_heads(view), "copper,fulgurium,steel")
    qm_click_cat(env, view, "Material")
    sl_settle(env, view)
    eq("SV1b the category off: the view", sv_heads(view), "copper,divingknife,fulgurium,steel,wire")
end)

run_test("SV1f Suggest with a search or a category on shows everything it picked, from the top; the category buttons count "
    .. "only the narrowed list, and the whole one again after Show all", function()
    local env, _, view = sv_world()
    local function live()
        local out = {}
        for _, cb in ipairs(view.category_buttons) do
            if cb.flag ~= nil and cb.button.Enabled then out[#out + 1] = cb.flag end
        end
        return table.concat(out, ",")
    end
    local all = live()
    view.search.Text = "wire"
    sl_settle(env, view)
    view.sell.list.BarScroll = 0.6
    sv_suggest(env, view)
    eq("SV1f the search cleared", view.search.Text, "")
    eq("SV1f all it picked", sv_heads(view), SV_VIEW)
    eq("SV1f from the top", view.sell.list.BarScroll, 0)
    check("SV1f fewer categories to pick", #live() < #all, live() .. " of " .. all)
    view.sell.list.BarScroll = 0.6
    view.sell.suggest.OnClicked()
    sl_settle(env, view)
    eq("SV1f Show all: from the top", view.sell.list.BarScroll, 0)
    eq("SV1f Show all: every category again", live(), all)
    qm_click_cat(env, view, "Weapon")
    sl_settle(env, view)
    check("SV1f a category first", sv_heads(view) ~= SV_ALL, sv_heads(view))
    sv_suggest(env, view)
    eq("SV1f the category cleared", tostring(view.category), "nil")
    eq("SV1f all it picked again", sv_heads(view), SV_VIEW)
end)

run_test("SV1c the narrowed view ends with Clear, a sale that sold something, the SellSuggest switch off, leaving the tab, "
    .. "leaving the window and round end; a sale that sold nothing keeps it", function()
    local function ends(label, action, keeps)
        local env, W, view = sv_world()
        sv_suggest(env, view)
        eq(label .. ": narrowed first", sv_narrowed(view) and sv_heads(view), SV_VIEW)
        view = action(env, W, view) or view
        sl_settle(env, view)
        if keeps then
            eq(label .. ": still narrowed", tostring(sv_narrowed(view)) .. "|" .. sv_heads(view), "true|" .. SV_VIEW)
        else
            eq(label .. ": the button reads Suggest", view.sell.suggest.Text.Value, "Suggest")
            check(label .. ": the whole list", sv_heads(view):find("chalcopyrite", 1, true) ~= nil, sv_heads(view))
        end
    end
    ends("SV1c Clear", function(_, _, view) view.sell.clear.OnClicked() end)
    ends("SV1c a sale", function(env, W, view)
        view.sell.confirm.OnClicked()
        env.message_boxes[#env.message_boxes].Buttons[1].OnClicked()
        check("SV1c a sale: something sold", #W.sales > 0)
    end)
    ends("SV1c a sale that sold nothing", function(env, W, view)
        view.sell.confirm.OnClicked()
        W.info.Balance = 0
        env.message_boxes[#env.message_boxes].Buttons[1].OnClicked()
        eq("SV1c nothing sold", #W.sales, 0)
    end, true)
    ends("SV1c a sale the game made nothing of", function(env, _, view)
        local tab = Quartermaster.sell_tab
        local real = tab.sell.sell
        tab.sell.sell = function() return { count = 0, money = 0, sold = {}, state = "ok", } end
        view.sell.confirm.OnClicked()
        env.message_boxes[#env.message_boxes].Buttons[1].OnClicked()
        tab.sell.sell = real
        eq("SV1c said", env.messages[#env.messages].text, "Nothing was sold.")
    end, true)
    ends("SV1c every shown type gone", function(env, W, view)
        local kept = {}
        for _, it in ipairs(W.sub) do
            if SV_VIEW:find(tostring(it.Prefab.Identifier), 1, true) then
                it.Removed = true
            else
                kept[#kept + 1] = it
            end
        end
        for i = #W.sub, 1, -1 do W.sub[i] = nil end
        for i, it in ipairs(kept) do W.sub[i] = it end
        for _ = 1, 3 do
            env.now = env.now + 3
            sl_settle(env, view)
        end
    end)
    ends("SV1c SellSuggest off", function(env)
        env.settings.SellSuggest.Value = false
        qm_frame(env)
        env.settings.SellSuggest.Value = true
    end)
    ends("SV1c the tab left", function(env, _, view)
        view.tab_buttons.manifest.OnClicked()
        qm_frame(env)
        view.tab_buttons.sell.OnClicked()
    end)
    ends("SV1c the window left", function(env, W, view)
        W.put_away(W.captain)
        qm_frame(env)
        W.hold(W.captain, W.tablet)
        qm_frame(env)
        view.tab_buttons.sell.OnClicked()
    end)
    ends("SV1c round end", function(env, W)
        Quartermaster.tablet.round_end()
        qm_think(env)
        local view = sl_view(W)
        view.tab_buttons.sell.OnClicked()
        return view
    end)
end)

run_test("SV1d Suggest with nothing to suggest and nothing put in by hand: the whole list stays and the tab says so",
    function()
    local env = new_env({ multiplayer = false, })
    env.load_mod()
    env.settings.SellSuggestKeep.Value = "More"
    local W = sg_world(env)
    qm_think(env)
    local view = sl_view(W)
    sl_open(env, view)
    sg_scan(env, view)
    view.sell.suggest.OnClicked()
    sl_settle(env, view)
    eq("SV1d the cart empty", sg_cart(), "")
    eq("SV1d the whole list", sv_heads(view), SV_ALL)
    eq("SV1d the button reads Suggest", view.sell.suggest.Text.Value, "Suggest")
    eq("SV1d said", env.messages[#env.messages] and env.messages[#env.messages].text, "Nothing to suggest.")
    eq("SV1d nothing sold", #W.sales, 0)
end)

run_test("SV1e two held tablets, both windows on Sell: Suggest on one narrows that window's list only, and it stays "
    .. "narrowed while both are shown", function()
    local env = new_env({ multiplayer = false, })
    env.load_mod()
    local W = sg_world(env)
    local second = qm_new_tablet(env, W, 50)
    W.captain._held = { W.tablet, second, }
    qm_think(env)
    local views = Quartermaster.tablet.get_views()
    local a, b = views[W.tablet.ID], views[second.ID]
    check("SV1e two windows", a ~= nil and b ~= nil and a ~= b)
    a.tab_buttons.sell.OnClicked()
    b.tab_buttons.sell.OnClicked()
    sg_scan(env, a)
    sl_settle(env, b)
    a.sell.suggest.OnClicked()
    sl_settle(env, a)
    for _ = 1, 10 do qm_frame(env) end
    eq("SV1e the clicked window narrowed", tostring(sv_narrowed(a)) .. "|" .. sv_heads(a),
        "true|copper,fulgurium,steel")
    eq("SV1e the other window's whole list", tostring(sv_narrowed(b)) .. "|" .. sv_heads(b), "false|" .. SV_ALL)
    -- The cart is shared: what the other window puts in it shows here at once, as this window's Sell sells it too.
    sl_row_click(b, "wire", "qm_sell_row_more")
    sl_settle(env, a)
    eq("SV1e a type added from the other window shows", tostring(sv_narrowed(a)) .. "|" .. sv_heads(a),
        "true|copper,fulgurium,steel,wire")
end)

run_test("SV1g a quick sale in the narrowed view keeps it", function()
    local env, W, view = sv_world()
    env.settings.QuickSell.Value = true
    qm_frame(env)
    sv_suggest(env, view)
    sl_click(view, "steel", 3, "qm_sell_one")
    for _ = 1, 3 do
        env.now = env.now + 3
        sl_settle(env, view)
    end
    check("SV1g sold", #W.sales > 0)
    eq("SV1g still narrowed", tostring(sv_narrowed(view)) .. "|" .. sv_heads(view), "true|" .. SV_VIEW)
end)

-- Summary -----------------------------------------------------------------------------------------

print = real_print
real_print(string.format("Quartermaster tests: %d passed, %d failed", passed, failed))
if failed > 0 then
    os.exit(1)
end
