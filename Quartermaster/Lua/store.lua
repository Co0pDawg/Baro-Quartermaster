-- Quartermaster store glue: LuaCs type/member registration, Harmony patches, store UI quality
-- lines, owned-text split display, and sale steering (SP, MP inventory, MP submarine).
-- Loaded by Lua/Autorun/init.lua via dofile; attaches to the Quartermaster table.

local SBQ = Quartermaster
local core = SBQ.core
local shared = SBQ.shared

local M = {}

-- The switch for this whole feature (Config/Settings.xml): off, the store is vanilla. SellingEnabled, selling's master
-- switch (the window's Sell tab's too), turns it off the same way.
M.LINES_SETTING = "StoreQualityLines"
M.SELLING_SETTING = "SellingEnabled"

-- Constants ---------------------------------------------------------------------------------------

local QUALITY_GROUP_TAG = "sbq_quality_group"
local TAB_SELL = "sell"
local TAB_SELL_SUB = "sell_sub"

local STORE_CLASS = "Barotrauma.Store"
local STORE_TAB_CLASS = "Barotrauma.Store+StoreTab"
local ITEM_QUANTITY_CLASS = "Barotrauma.Store+ItemQuantity"
local CARGO_MANAGER_CLASS = "Barotrauma.CargoManager"
local SOLD_ENTITY_CLASS = "Barotrauma.CargoManager+SoldEntity"
local SELL_STATUS_CLASS = "Barotrauma.CargoManager+SoldEntity+SellStatus"
local SOLD_ITEM_CLASS = "Barotrauma.SoldItem"
local SELL_ORIGIN_CLASS = "Barotrauma.SoldItem+SellOrigin"
local PURCHASED_ITEM_CLASS = "Barotrauma.PurchasedItem"
local STORE_INFO_CLASS = "Barotrauma.Location+StoreInfo"
local CAMPAIGN_UI_CLASS = "Barotrauma.CampaignUI"
local CAMPAIGN_MODE_CLASS = "Barotrauma.CampaignMode"
local CREW_MANAGER_CLASS = "Barotrauma.CrewManager"
local CHARACTER_CLASS = "Barotrauma.Character"
local LAYOUT_GROUP_CLASS = "Barotrauma.GUILayoutGroup"
local GAME_CLIENT_CLASS = "Barotrauma.Networking.GameClient"
local INTERACTION_TYPE_CLASS = "Barotrauma.CampaignMode+InteractionType"

-- Extra delay after the recently-sold window before asking an open store to rebuild (B1), so the
-- window has expired by the time vanilla rebuilds the sellable lists.
local WINDOW_REFRESH_MARGIN_MS = 250

-- Module state (reset on install / cl_reloadlua / roundEnd) ---------------------------------------

local state = core.new_state()
local active = false
local registered_patches = {} -- array of { id, class_name, method, param_types, hook_type }
local logged_errors = {}
local active_sale = nil -- set only for the duration of CargoManager.SellItems
-- A sale from outside the store screen (M.sell_steered): { store_id, choices = { [prefab_id] = { [variant] = count } },
-- plan, ran, reason, sale }, set only for the duration of that one CargoManager.SellItems call.
local steer = nil
local owned_totals = {} -- prefab_id -> vanilla OwnedItems[prefab].Total
local owned_high = {} -- prefab_id -> { [variant] = count } for every variant but the base (Normal, Clean)
local owned_labels = {} -- prefab_id -> { [variant] = label } for genetic material's variants
local owned_scan_valid = false -- true once owned_high matches owned_totals (F9)
local gene_slots = {} -- prefab_id -> shared.gene_slot (false for an item that is not genetic material)
local gene_words_cache = nil -- shared.load_gene_words
local base_owned_text = {} -- prefab_id -> vanilla owned label string (idempotent re-fit)
local appended_breakdowns = {} -- prefab_id -> { [breakdown] = true } lines this mod added to tooltips
local quality_labels_cache = nil -- { rich = { [q] = str }, plain = { [q] = str }, short = { [q] = str } }
local pending_removed = {} -- SoldItems this mod gave an ID to, not yet sent to the server (M1)
local seen_stores = {} -- store_id -> StoreInfo seen this round, to check other stores' crates (B4)
local round_epoch = 0 -- bumped by reset_round, so timers from an earlier round do nothing
local StoreTab = nil
local SellOrigin = nil
local InteractionType = nil
local lines_setting = nil -- the StoreQualityLines setting (ISettingBase<bool>), nil when not found (then on)
local selling_setting = nil -- the SellingEnabled setting (ISettingBase<bool>), nil when not found (then on)
local lines_were_on = true -- the switch as the store's callbacks last read it

-- Helpers -----------------------------------------------------------------------------------------

local get_time = shared.get_time

local function log_error_once(context, err)
    local msg = context .. ": " .. (tostring(err):match("^[^\r\n]*") or "")
    if logged_errors[msg] then return end
    logged_errors[msg] = true
    SBQ.log("error (logged once) in " .. msg)
end

local function try(context, fn)
    local ok, value = pcall(fn)
    if ok then return value end
    log_error_once(context, value)
    return nil
end

local iter_clr = shared.iter_clr

-- Iterates a CLR Dictionary (Lua table in MoonSharp, or iterator of { Key, Value } in stubs).
local function iter_dict(dict)
    if dict == nil then
        return function() return nil end
    end
    if type(dict) == "table" then
        local k, v = nil, nil
        return function()
            k, v = next(dict, k)
            if k == nil then return nil end
            return k, v
        end
    end
    return function()
        local entry = dict()
        if entry == nil then return nil end
        return entry.Key, entry.Value
    end
end

-- Filled with a counter: on MoonSharp t[#t + 1] = x is slow once t grows.
local function to_list(coll)
    local out, n = {}, 0
    for item in iter_clr(coll) do
        n = n + 1
        out[n] = item
    end
    return out
end

local function prefab_id_of(prefab)
    if prefab == nil then return nil end
    local id = prefab.Identifier
    if id == nil then return nil end
    return tostring(id)
end

local function tab_to_key(tab)
    if StoreTab == nil or tab == nil then return nil end
    if tab == StoreTab.Sell then return TAB_SELL end
    if tab == StoreTab.SellSub then return TAB_SELL_SUB end
    return nil
end

local make_raw_lstring = shared.make_raw_lstring
local make_rich_string = shared.make_rich_string

local function rich_sanitized_value(rs)
    if rs == nil then return "" end
    if type(rs) == "string" then return rs end
    local ok, val = pcall(function() return rs.SanitizedValue end)
    if ok and type(val) == "string" then return val end
    return tostring(rs)
end

-- Quality labels from the game's localized text (itemname.quality0..3, B2) ------------------------

local function get_quality_labels()
    if quality_labels_cache ~= nil then
        return quality_labels_cache
    end
    -- Returns the labels and whether every quality resolved from the game's text (no "Q<n>" fallback).
    local labels, complete = shared.load_quality_labels(core, try)
    -- E3: a "Q<n>" fallback is never cached, so the next build tries the game's text again.
    if complete then
        quality_labels_cache = labels
    end
    return labels
end

local function get_quality_label(q)
    local labels = get_quality_labels()
    if labels.rich[q] ~= nil then
        return labels.rich[q]
    end
    -- Fallback for qualities > 3, matching vanilla Inventory.cs:159 (falls back to quality3).
    if q > 3 and labels.rich[3] ~= nil then
        return labels.rich[3]
    end
    return "Q" .. tostring(q)
end

-- Genetic material's variants (the tablet manifest's: shared.item_variant, shared.gene_variant_label) ----

local function text(tag, fallback)
    return shared.text(try, tag, fallback)
end

local function get_gene_words()
    if gene_words_cache == nil then
        gene_words_cache = shared.load_gene_words(try, text)
    end
    return gene_words_cache
end

-- shared.gene_slot, looked up once per prefab: LuaUserData.IsTargetType resolves the type on every call, and
-- every item of a prefab has the same components in the same order. False when the type check fails (logged
-- once, not cached, so the next item tries again): the item is then split by quality like any other item, so a
-- broken check never turns every item of the store into "?".
local function gene_slot_of(item, pid)
    local slot = gene_slots[pid]
    if slot ~= nil then return slot end
    slot = try("Store.gene_slot", function() return shared.gene_slot(item) end)
    if slot == nil then return false end
    gene_slots[pid] = slot
    return slot
end

-- The item's variant and, for genetic material, its label. A gene whose variant cannot be read is "?"
-- (core.UNKNOWN_VARIANT), as on the tablet, rather than dropped or failing the store. An item whose gene type
-- check failed (gene_slot_of) is not known to be a gene, so it is split by quality.
local function read_variant(item, pid)
    local slot = pid ~= nil and gene_slot_of(item, pid) or false
    if not slot then
        local q = item.Quality
        return type(q) == "number" and q or 0, nil
    end
    local read = try("Store.variant", function()
        local key, gene = shared.item_variant(item, slot)
        return { key, shared.gene_variant_label(gene, get_gene_words()), }
    end)
    if read == nil then
        return core.UNKNOWN_VARIANT, core.UNKNOWN_VARIANT
    end
    return read[1], read[2]
end

-- Item extraction helpers -------------------------------------------------------------------------

-- One item's record, or nil when keep_all is false and the item is removed or has no prefab. pid (optional): the
-- item's prefab id, already read by the caller.
local function read_item_record(item, keep_all, pid)
    local removed = item.Removed == true
    if not keep_all and removed then return nil end
    if pid == nil then pid = prefab_id_of(item.Prefab) end
    if not keep_all and pid == nil then return nil end
    local q = item.Quality
    if type(q) ~= "number" then q = 0 end
    local cond_pct = item.ConditionPercentage
    if type(cond_pct) ~= "number" then cond_pct = 100 end
    local cond = item.Condition
    if type(cond) ~= "number" then cond = cond_pct end
    local variant, variant_label = read_variant(item, pid)
    return {
        item = item,
        id = item.ID or 0,
        prefab_id = pid,
        quality = q,
        variant = variant,
        variant_label = variant_label,
        condition_pct = cond_pct,
        condition = cond,
        removed = removed,
    }
end

local function extract_item_records(coll, keep_all)
    local records, n = {}, 0
    for item in iter_clr(coll) do
        if item ~= nil then
            local rec = try("extract_item", function() return read_item_record(item, keep_all) end)
            if rec ~= nil then
                n = n + 1
                records[n] = rec
            elseif keep_all then
                n = n + 1
                records[n] = {
                    item = item,
                    id = 0,
                    prefab_id = nil,
                    quality = 0,
                    condition_pct = 100,
                    condition = 100,
                    removed = false,
                }
            end
        end
    end
    return records
end

local function get_crate_quantities(cm, tab_key, active_store)
    local map = {}
    if cm == nil or active_store == nil then return map end
    local items = nil
    if tab_key == TAB_SELL then
        items = cm.GetSellCrateItems(active_store)
    elseif tab_key == TAB_SELL_SUB then
        items = cm.GetSubCrateItems(active_store)
    end
    for pi in iter_clr(items) do
        if pi ~= nil then
            local pid = prefab_id_of(pi.ItemPrefab)
            if pid ~= nil and (pi.Quantity or 0) > 0 then
                map[pid] = pi.Quantity
            end
        end
    end
    return map
end

local function get_crate_quantity(cm, tab_key, active_store, prefab)
    if cm == nil or active_store == nil or prefab == nil then return 0 end
    local pi = nil
    if tab_key == TAB_SELL then
        pi = cm.GetSellCrateItem(active_store, prefab)
    elseif tab_key == TAB_SELL_SUB then
        pi = cm.GetSubCrateItem(active_store, prefab)
    end
    if pi == nil then return 0 end
    return pi.Quantity or 0
end

local function get_tab_permissions(store, tab_key)
    if tab_key == TAB_SELL then
        return store.HasSellInventoryPermissions == true
    elseif tab_key == TAB_SELL_SUB then
        return store.HasSellSubPermissions == true
    end
    return false
end

local function get_sellable_items_for_tab(cm, tab_key)
    if cm == nil then return {} end
    if tab_key == TAB_SELL then
        local controlled = Character ~= nil and Character.Controlled or nil
        if controlled == nil then return {} end
        return extract_item_records(cm.GetSellableItems(controlled))
    elseif tab_key == TAB_SELL_SUB then
        return extract_item_records(cm.GetSellableItemsFromSub())
    end
    return {}
end

-- Owned items quality scan & owned-text split (B6) ------------------------------------------------

-- Same filter as Store.UpdateOwnedItems (Store.cs:2026-2040): attached and wired items, items in
-- containers the crew cannot use and character-carried items are not counted (T4).
local function is_sub_owned_candidate(item)
    if item == nil or item.Removed == true then return false end
    if shared.is_fitting(item) then
        return false
    end
    if not shared.is_item_and_containers_interactable(item) then
        return false
    end
    local root_owner = item.GetRootInventoryOwner()
    if root_owner ~= nil and LuaUserData.IsTargetType(root_owner, CHARACTER_CLASS) then
        return false
    end
    return true
end

local function read_owned_totals(store)
    local totals = {}
    try("OwnedItems", function()
        for prefab, qty in iter_dict(store.OwnedItems) do
            local pid = prefab_id_of(prefab)
            if pid ~= nil and qty ~= nil and (qty.Total or 0) > 0 then
                totals[pid] = qty.Total
            end
        end
    end)
    return totals
end

local function totals_equal(a, b)
    for k, v in pairs(a) do
        if b[k] ~= v then return false end
    end
    for k in pairs(b) do
        if a[k] == nil then return false end
    end
    return true
end

local function refresh_owned_quality_counts(store, force)
    local active_store = store.ActiveStore
    if active_store == nil then
        owned_totals = {}
        owned_high = {}
        owned_labels = {}
        owned_scan_valid = false
        return
    end

    local new_totals = read_owned_totals(store)
    if not force and owned_scan_valid and totals_equal(owned_totals, new_totals) then
        return
    end

    owned_totals = new_totals
    owned_high = {}
    owned_labels = {}
    owned_scan_valid = false

    if next(owned_totals) == nil then
        owned_scan_valid = true
        return
    end

    local new_high = {}
    local new_labels = {}
    -- The item's variant when it is not the base one (above Normal; a tainted or combined gene), else nil.
    -- A gene combined into another is counted as a copy of its own type, as vanilla's total counts it.
    local function non_base_variant(item)
        if item == nil or item.Removed == true then return nil end
        local q = item.Quality or 0
        if q > 0 then return q, nil end
        local pid = prefab_id_of(item.Prefab)
        if pid == nil or owned_totals[pid] == nil or not gene_slot_of(item, pid) then return nil end
        local v, label = read_variant(item, pid)
        if not core.is_above_base(v) then return nil end
        return v, label
    end
    local seen_ids = {}
    local function count_high_item(item, q, label)
        local id = item.ID
        if id ~= nil and id ~= 0 then
            if seen_ids[id] then return end
            seen_ids[id] = true
        end
        local prefab = item.Prefab
        if prefab == nil then return end
        local pid = prefab_id_of(prefab)
        if pid == nil or owned_totals[pid] == nil then return end
        local by_q = new_high[pid]
        if by_q == nil then
            by_q = {}
            new_high[pid] = by_q
        end
        by_q[q] = (by_q[q] or 0) + 1
        if label ~= nil then
            local labels = new_labels[pid] or {}
            labels[q] = label
            new_labels[pid] = labels
        end
    end

    -- Submarine items (same filter as Store.UpdateOwnedItems, Store.cs:2026-2040).
    local sub_ok = try("Submarine.MainSub.GetItems", function()
        local main_sub = Submarine ~= nil and Submarine.MainSub or nil
        if main_sub == nil then return true end
        for item in iter_clr(main_sub.GetItems(true)) do
            local q, label = non_base_variant(item)
            if q ~= nil and is_sub_owned_candidate(item) then
                count_high_item(item, q, label)
            end
        end
        return true
    end) == true

    -- Crew character inventories (same set as Store.UpdateOwnedItems, Store.cs:2041-2051).
    local crew_ok = try("CrewManager.GetCharacters", function()
        local campaign_ui = store.campaignUI
        local crew_manager = nil
        if campaign_ui ~= nil and campaign_ui.Campaign ~= nil then
            crew_manager = campaign_ui.Campaign.CrewManager
        end
        if crew_manager == nil and Game ~= nil and Game.GameSession ~= nil then
            crew_manager = Game.GameSession.CrewManager
        end
        if crew_manager == nil then return true end
        for character in iter_clr(crew_manager.GetCharacters()) do
            if character ~= nil and character.Inventory ~= nil then
                for item in iter_clr(character.Inventory.FindAllItems(nil, true)) do
                    local q, label = non_base_variant(item)
                    if q ~= nil then
                        count_high_item(item, q, label)
                    end
                end
            end
        end
        return true
    end) == true

    -- E1: the split is valid only when both scans finished; until then rows show vanilla's text.
    if sub_ok and crew_ok then
        owned_high = new_high
        owned_labels = new_labels
        owned_scan_valid = true
    end
end

local function is_sell_tab_component(store, item_component)
    if store == nil or item_component == nil then return false end
    local parent = item_component.Parent
    if parent == nil then return false end
    if store.storeSellList ~= nil and parent == store.storeSellList.Content then return true end
    if store.storeRequestedGoodGroup ~= nil and parent == store.storeRequestedGoodGroup then return true end
    if store.storeSellFromSubList ~= nil and parent == store.storeSellFromSubList.Content then return true end
    if store.storeRequestedSubGoodGroup ~= nil and parent == store.storeRequestedSubGoodGroup then return true end
    if store.shoppingCrateSellList ~= nil and parent == store.shoppingCrateSellList.Content then return true end
    if store.shoppingCrateSellFromSubList ~= nil and parent == store.shoppingCrateSellFromSubList.Content then return true end
    return false
end

-- Removes a breakdown line this mod appended to a tooltip earlier, so a re-apply never stacks lines.
local function strip_appended_breakdown(pid, tip)
    local known = appended_breakdowns[pid]
    if known == nil then return tip end
    for breakdown in pairs(known) do
        local suffix = "\n" .. breakdown
        if #tip > #suffix and tip:sub(-#suffix) == suffix then
            return tip:sub(1, #tip - #suffix)
        end
    end
    return tip
end

-- Puts the breakdown (or none, when breakdown is nil) at the end of the row tooltip. A fresh tooltip was
-- just written by vanilla SetOwnedText; any other tooltip may still carry the line added last time (E4).
local function update_row_tooltip(item_component, pid, breakdown, fresh)
    if item_component.ToolTip == nil then return end
    local tip = shared.localized_value(item_component.ToolTip.NestedStr or item_component.ToolTip)
    if tip == "" then return end
    local base_tip = fresh and tip or strip_appended_breakdown(pid, tip)
    local new_tip = base_tip
    -- The vanilla tooltip already gives the total, so only the breakdown is added.
    if breakdown ~= nil and not base_tip:find(breakdown, 1, true) then
        new_tip = base_tip .. "\n" .. breakdown
        local known = appended_breakdowns[pid] or {}
        known[breakdown] = true
        appended_breakdowns[pid] = known
    end
    if new_tip ~= tip then
        item_component.ToolTip = make_rich_string(new_tip, true)
    end
end

-- fresh = true when vanilla SetOwnedText has just written this row's owned label and tooltip.
local function apply_owned_split_to_row(store, item_component, owned_label, fresh)
    if not is_sell_tab_component(store, item_component) then return end
    local pi = item_component.UserData
    if pi == nil or pi.ItemPrefab == nil then return end
    local pid = prefab_id_of(pi.ItemPrefab)
    if pid == nil then return end

    if owned_label == nil then
        owned_label = item_component.FindChild("owned", true)
    end
    if owned_label == nil then return end

    local label_text = rich_sanitized_value(owned_label.Text)
    if fresh then
        base_owned_text[pid] = (label_text ~= "") and label_text or nil
    end

    local base_text = base_owned_text[pid]
    if base_text == nil then
        if label_text == "" then return end
        base_text = label_text
        base_owned_text[pid] = base_text
    end

    local total = owned_totals[pid]
    local high = owned_high[pid]
    if not owned_scan_valid or total == nil or total <= 0 or high == nil then
        -- No split to show (or the owned scan has not completed, E1): vanilla text and tooltip.
        if not fresh then
            if total ~= nil and total > 0 and label_text ~= base_text then
                owned_label.Text = make_rich_string(base_text, false)
            end
            update_row_tooltip(item_component, pid, nil, false)
        end
        return
    end

    local rect_w = owned_label.Rect ~= nil and owned_label.Rect.Width or 0
    local pad = owned_label.Padding
    local pad_x = (pad ~= nil and ((pad.X or 0) + (pad.Z or 0))) or 0
    local avail_w = rect_w - pad_x
    local scale = owned_label.TextScale or 0.85
    if scale <= 0 then scale = 0.85 end
    local font = owned_label.Font

    local fits_fn = nil
    if avail_w <= 0 then
        -- No usable width to measure against: nothing longer than the game's own text is known to fit.
        fits_fn = function() return false end
    elseif font ~= nil then
        fits_fn = function(candidate)
            local size = font.MeasureString(make_raw_lstring(candidate))
            return (size.X * scale) <= avail_w
        end
    end

    local short_labels = get_quality_labels().short
    local gene_labels = owned_labels[pid]
    if gene_labels ~= nil then
        short_labels = { clean = get_gene_words().clean, }
        for v, label in pairs(gene_labels) do
            short_labels[v] = label
        end
    end
    local formatted = core.format_owned_split(base_text, total, high, short_labels, fits_fn)
    if formatted == nil then return end

    -- G2: full split, else compact split, else the game's own text (formatted.display), never cut.
    owned_label.Text = make_rich_string(formatted.display, false)
    update_row_tooltip(item_component, pid, formatted.breakdown, fresh)
end

-- Quality selector rows UI (B1, B2, B3, B4, B7) ---------------------------------------------------

local function base_row_height()
    local y_scale = (GUI ~= nil and GUI.yScale) or 1.0
    return math.floor(y_scale * 80)
end

local function quality_line_height()
    local y_scale = (GUI ~= nil and GUI.yScale) or 1.0
    return math.max(22, math.floor(y_scale * 24))
end

local function find_top_layout_group(item_frame)
    for child in iter_clr(item_frame.Children) do
        if child ~= nil and child.UserData ~= QUALITY_GROUP_TAG then
            if LuaUserData.IsTargetType(child, LAYOUT_GROUP_CLASS) then
                return child
            end
        end
    end
    return nil
end

local function remove_quality_group(item_frame)
    local existing = item_frame.FindChild(QUALITY_GROUP_TAG, false)
    if existing ~= nil then
        local saved_base_h = existing.RectTransform ~= nil
            and existing.RectTransform.AbsoluteOffset ~= nil
            and existing.RectTransform.AbsoluteOffset.Y or nil
        item_frame.RemoveChild(existing)
        return true, saved_base_h
    end
    return false, nil
end

local function restore_vanilla_row_height(item_frame, base_h)
    local width = item_frame.Rect.Width
    local top_group = find_top_layout_group(item_frame)
    if item_frame.RectTransform.NonScaledSize.Y ~= base_h then
        item_frame.RectTransform.Resize(Point(width, base_h), false)
    end
    if top_group ~= nil then
        local top_w = (top_group.Rect ~= nil and top_group.Rect.Width > 0)
            and top_group.Rect.Width or math.floor(width * 0.95)
        top_group.RectTransform.SetPosition(GUI.Anchor.Center)
        top_group.RectTransform.Resize(Point(top_w, base_h), false)
        -- Vanilla never fixes the row's top layout group (Store.cs:1806), only its children (2012-2015).
        top_group.RectTransform.IsFixedSize = false
    end
end

local function handle_quality_step(store, tab_key, store_id, prefab, pid, pi, quality, delta)
    if not active then return false end
    local active_store = store.ActiveStore
    local cm = store.CargoManager
    if active_store == nil or cm == nil then return false end
    if tostring(active_store.Identifier) ~= store_id then return false end
    if not get_tab_permissions(store, tab_key) then return false end

    local records = get_sellable_items_for_tab(cm, tab_key)
    local grouped = core.group_items_by_prefab(records)
    local group = grouped[pid]
    if group == nil then return false end

    local crate_before = get_crate_quantity(cm, tab_key, active_store, prefab)
    local prev_choice = core.get_choice(state, tab_key, store_id, pid)
    local allowed, next_choice = core.step_choice(group.count_by_q, prev_choice, crate_before, quality, delta)
    if not allowed then return false end

    local modified = false
    if tab_key == TAB_SELL then
        modified = store.ModifySellQuantity(pi, delta) == true
    elseif tab_key == TAB_SELL_SUB then
        modified = store.ModifySellFromSubQuantity(pi, delta) == true
    end
    if not modified then return false end

    local crate_after = get_crate_quantity(cm, tab_key, active_store, prefab)
    if crate_after - crate_before ~= delta then
        -- Vanilla crate rejected the change (e.g. MaxSoldItemsPerList): reconcile against actual crate.
        local reconciled = core.reconcile_choice(group.count_by_q, prev_choice, crate_after)
        core.set_choice(state, tab_key, store_id, pid, reconciled)
        return false
    end

    core.set_choice(state, tab_key, store_id, pid, next_choice)
    return true
end

-- Builds one line per variant inside the already tagged line group. variant_labels: genetic material's
-- labels by variant; a quality line uses the game's quality name.
local function build_quality_lines(store, tab_key, store_id, group_layout, top_w, line_h, pi, pid, qualities,
    count_by_q, chosen, has_perms, variant_labels)
    local font = GUI.Style.SmallFont or GUI.Style.Font
    local prefab = pi.ItemPrefab

    for _, q in ipairs(qualities) do
        local avail_q = count_by_q[q] or 0
        local chosen_q = (chosen and chosen[q]) or 0
        local rich_label = variant_labels and variant_labels[q]
        if rich_label == nil then
            rich_label = type(q) == "number" and get_quality_label(q) or tostring(q)
        end

        local row_rt = GUI.RectTransform(Point(top_w, line_h), group_layout.RectTransform, GUI.Anchor.TopLeft)
        row_rt.IsFixedSize = true
        local row_layout = GUI.LayoutGroup(row_rt, true, GUI.Anchor.CenterLeft)
        row_layout.Stretch = true
        row_layout.RelativeSpacing = 0.01
        row_layout.CanBeFocused = false
        row_layout.UserData = "sbq_q_row"

        local name_block = GUI.TextBlock(
            GUI.RectTransform(Vector2(0.48, 1.0), row_layout.RectTransform),
            make_rich_string(rich_label, true),
            nil,
            font,
            GUI.Alignment.CenterLeft
        )
        name_block.CanBeFocused = false
        name_block.AutoScaleHorizontal = true

        local avail_block = GUI.TextBlock(
            GUI.RectTransform(Vector2(0.14, 1.0), row_layout.RectTransform),
            make_rich_string(tostring(avail_q), false),
            nil,
            font,
            GUI.Alignment.CenterRight
        )
        avail_block.CanBeFocused = false

        local minus_btn = GUI.Button(
            GUI.RectTransform(Vector2(0.11, 0.85), row_layout.RectTransform),
            make_raw_lstring("-"),
            GUI.Alignment.Center,
            "GUIButtonSmall"
        )
        minus_btn.ClickSound = GUI.SoundType.Cart
        minus_btn.Enabled = has_perms and chosen_q > 0
        minus_btn.UserData = "sbq_q_minus"
        minus_btn.OnClicked = function()
            return try("minus.OnClicked", function()
                return handle_quality_step(store, tab_key, store_id, prefab, pid, pi, q, -1)
            end) == true
        end

        local chosen_block = GUI.TextBlock(
            GUI.RectTransform(Vector2(0.12, 1.0), row_layout.RectTransform),
            make_rich_string(tostring(chosen_q), false),
            nil,
            font,
            GUI.Alignment.Center
        )
        chosen_block.CanBeFocused = false
        chosen_block.UserData = "sbq_q_count"

        local plus_btn = GUI.Button(
            GUI.RectTransform(Vector2(0.11, 0.85), row_layout.RectTransform),
            make_raw_lstring("+"),
            GUI.Alignment.Center,
            "GUIButtonSmall"
        )
        plus_btn.ClickSound = GUI.SoundType.Cart
        plus_btn.Enabled = has_perms and chosen_q < avail_q
        plus_btn.UserData = "sbq_q_plus"
        plus_btn.OnClicked = function()
            return try("plus.OnClicked", function()
                return handle_quality_step(store, tab_key, store_id, prefab, pid, pi, q, 1)
            end) == true
        end

        row_layout.Recalculate()
    end
end

local function build_quality_group(store, tab_key, store_id, item_frame, pi, pid, count_by_q, chosen, has_perms, base_h,
    variant_labels)
    local qualities = core.sorted_qualities(count_by_q)
    local row_base_h = (base_h ~= nil and base_h > 0) and base_h or base_row_height()
    local line_h = quality_line_height()
    local spacing = 2
    local pad_bottom = 4
    local extra_h = (#qualities * line_h) + (math.max(0, #qualities - 1) * spacing) + pad_bottom

    local width = item_frame.Rect.Width
    local top_group = find_top_layout_group(item_frame)
    local top_w = (top_group ~= nil and top_group.Rect ~= nil and top_group.Rect.Width > 0)
        and top_group.Rect.Width or math.floor(width * 0.95)

    local group_rt, group_layout = nil, nil
    local ok, err = pcall(function()
        group_rt = GUI.RectTransform(Point(top_w, extra_h - pad_bottom), item_frame.RectTransform, GUI.Anchor.TopCenter)
        group_rt.AbsoluteOffset = Point(0, row_base_h)
        group_rt.IsFixedSize = true
        group_layout = GUI.LayoutGroup(group_rt, false, GUI.Anchor.TopLeft)
        group_layout.UserData = QUALITY_GROUP_TAG
        group_layout.AbsoluteSpacing = spacing
        group_layout.CanBeFocused = false
        build_quality_lines(store, tab_key, store_id, group_layout, top_w, line_h, pi, pid, qualities, count_by_q,
            chosen, has_perms, variant_labels)
        group_layout.Recalculate()

        -- E2: the row grows only once its line group is complete and tagged.
        if top_group ~= nil then
            top_group.RectTransform.SetPosition(GUI.Anchor.TopCenter)
            top_group.RectTransform.IsFixedSize = true
            top_group.RectTransform.Resize(Point(top_w, row_base_h), false)
        end
        item_frame.RectTransform.Resize(Point(width, row_base_h + extra_h), false)
    end)
    if ok then return true end

    -- A partial group must not stay behind: remove it and give the row back its vanilla size.
    log_error_once("build_quality_group", err)
    pcall(function()
        if group_layout ~= nil then
            item_frame.RemoveChild(group_layout)
        elseif group_rt ~= nil then
            group_rt.Parent = nil
        end
    end)
    local ok_restore, err_restore = pcall(function() restore_vanilla_row_height(item_frame, row_base_h) end)
    if not ok_restore then
        log_error_once("restore_vanilla_row_height", err_restore)
    end
    return false
end

-- G1: true when a sellable copy is above Normal (or a tainted or combined gene), or the completed owned scan
-- found one (E1).
local function owns_above_normal(pid, count_by_q)
    for q, count in pairs(count_by_q) do
        if core.is_above_base(q) and count > 0 then return true end
    end
    local high = owned_scan_valid and owned_high[pid] or nil
    if high ~= nil then
        for q, count in pairs(high) do
            if core.is_above_base(q) and count > 0 then return true end
        end
    end
    return false
end

local function update_row_container(store, tab_key, store_id, container, grouped, crate_map, has_perms)
    if container == nil then return false end
    local changed = false
    for child in iter_clr(container.Children) do
        if child ~= nil and child.UserData ~= nil and LuaUserData.IsTargetType(child.UserData, PURCHASED_ITEM_CLASS) then
            local pi = child.UserData
            local pid = prefab_id_of(pi.ItemPrefab)
            if pid ~= nil then
                local had_lines, saved_base_h = remove_quality_group(child)
                local group = grouped[pid]
                local crate_qty = crate_map[pid] or 0
                local multi = group ~= nil and core.has_multiple_qualities(group.count_by_q)
                if multi or (group ~= nil and owns_above_normal(pid, group.count_by_q)) then
                    local row_base_h = (had_lines and saved_base_h ~= nil and saved_base_h > 0)
                        and saved_base_h
                        or (child.Rect ~= nil and child.Rect.Height > 0 and child.Rect.Height or base_row_height())
                    local prev_choice = core.get_choice(state, tab_key, store_id, pid)
                    local reconciled = core.reconcile_choice(group.count_by_q, prev_choice, crate_qty)
                    -- G1/B4: a single-quality line only shows the crate count; it stores a choice only when
                    -- one already exists (or the player clicks), so lowest first stays the default.
                    if multi or prev_choice ~= nil then
                        core.set_choice(state, tab_key, store_id, pid, reconciled)
                    end
                    -- Built, or restored to vanilla size after a failed build: the row changed either way.
                    build_quality_group(
                        store, tab_key, store_id, child, pi, pid,
                        group.count_by_q, reconciled, has_perms, row_base_h, group.variant_labels
                    )
                    changed = true
                else
                    -- B4: an existing choice lives while the crate holds the item, even when only one
                    -- quality is sellable for now; no choice is created for a row without lines.
                    local prev_choice = core.get_choice(state, tab_key, store_id, pid)
                    if prev_choice ~= nil and crate_qty > 0 then
                        if group ~= nil then
                            core.set_choice(state, tab_key, store_id, pid,
                                core.reconcile_choice(group.count_by_q, prev_choice, crate_qty))
                        end
                    else
                        core.drop_choice(state, tab_key, store_id, pid)
                    end
                    if had_lines then
                        local row_base_h = (saved_base_h ~= nil and saved_base_h > 0)
                            and saved_base_h or base_row_height()
                        restore_vanilla_row_height(child, row_base_h)
                        changed = true
                    end
                end
                apply_owned_split_to_row(store, child, nil, false)
            end
        end
    end
    return changed
end

local function resize_deals_group(deals_group)
    if deals_group == nil or deals_group.Parent == nil then return end
    local total_h = 0
    for child in iter_clr(deals_group.Children) do
        if child ~= nil then
            total_h = total_h + child.Rect.Height
        end
    end
    if total_h <= 0 then return end
    local parent_frame = deals_group.Parent
    if parent_frame.Rect.Height == total_h and deals_group.Rect.Height == total_h then
        return
    end
    local w = parent_frame.Rect.Width
    parent_frame.RectTransform.Resize(Point(w, total_h), false)
    deals_group.RectTransform.Resize(Point(w, total_h), false)
    deals_group.Recalculate()
end

local function refresh_sell_tab_ui(store, tab_key)
    if not active then return end
    -- Any UI refresh happens outside CargoManager.SellItems; clear stale active_sale defensively.
    active_sale = nil

    local active_store = store.ActiveStore
    local cm = store.CargoManager
    if active_store == nil or cm == nil then return end

    -- F9: rescan owned quality counts when a sell list is rebuilt.
    refresh_owned_quality_counts(store, true)

    local store_id = tostring(active_store.Identifier)
    local list_box = tab_key == TAB_SELL and store.storeSellList or store.storeSellFromSubList
    local deals_group = tab_key == TAB_SELL and store.storeRequestedGoodGroup or store.storeRequestedSubGoodGroup
    if list_box == nil then return end

    local records = get_sellable_items_for_tab(cm, tab_key)
    local grouped = core.group_items_by_prefab(records)
    local crate_map = get_crate_quantities(cm, tab_key, active_store)
    seen_stores[store_id] = active_store
    -- B4: a crate emptied while another store was open drops that store's choices too.
    local other_ids = {}
    for sid in pairs(state.choices[tab_key] or {}) do
        if sid ~= store_id and seen_stores[sid] ~= nil then other_ids[#other_ids + 1] = sid end
    end
    for _, sid in ipairs(other_ids) do
        core.drop_choices_not_in_crate(state, tab_key, sid, get_crate_quantities(cm, tab_key, seen_stores[sid]))
    end
    core.drop_choices_not_in_crate(state, tab_key, store_id, crate_map)

    local has_perms = get_tab_permissions(store, tab_key)
    local saved_scroll = list_box.BarScroll

    local list_changed = update_row_container(store, tab_key, store_id, list_box.Content, grouped, crate_map, has_perms)
    local deals_changed = false
    if deals_group ~= nil then
        deals_changed = update_row_container(store, tab_key, store_id, deals_group, grouped, crate_map, has_perms)
        if deals_changed then
            resize_deals_group(deals_group)
        end
    end

    if list_changed or deals_changed then
        list_box.RecalculateChildren()
        list_box.UpdateScrollBarSize()
        list_box.BarScroll = saved_scroll
    end

    -- E4: vanilla refreshes the crate list before this list, so its rows still carry the pre-rescan split.
    local crate_list = tab_key == TAB_SELL and store.shoppingCrateSellList or store.shoppingCrateSellFromSubList
    if crate_list ~= nil and crate_list.Content ~= nil then
        for child in iter_clr(crate_list.Content.Children) do
            if child ~= nil then
                apply_owned_split_to_row(store, child, nil, false)
            end
        end
    end
end

-- Store refresh requests (B1, B2) -----------------------------------------------------------------

-- The store UI of the running campaign (CampaignMode.CampaignUI field, CampaignUI.Store property).
local function find_campaign_store()
    local session = Game ~= nil and Game.GameSession or nil
    local campaign = session ~= nil and session.Campaign or nil
    local campaign_ui = campaign ~= nil and campaign.CampaignUI or nil
    if campaign_ui == nil then return nil end
    return campaign_ui.Store
end

-- Open = the campaign UI is shown on its Store tab (CampaignUI.Update only updates the store then).
local function is_store_open(store)
    if store == nil or store.ActiveStore == nil or InteractionType == nil then return false end
    local campaign_ui = store.campaignUI
    if campaign_ui == nil then return false end
    local campaign = campaign_ui.Campaign
    if campaign == nil or campaign.ShowCampaignUI ~= true then return false end
    return campaign_ui.SelectedTab == InteractionType.Store
end

-- Sets the flags vanilla sets on OnSoldItemsChanged (Store.cs:320-325), so the next Store.Update
-- rebuilds the sellable lists and both sell tabs. Does nothing unless the store is open.
local function request_store_refresh(store)
    if not is_store_open(store) then return false end
    store.needsItemsToSellRefresh = true
    store.needsRefresh = true
    return true
end

-- B1: vanilla rebuilds the inventory Sell list only on some events, so a copy withheld after a rejected
-- sale would stay hidden past the window. Once the window ends, an open store rebuilds its lists.
local function schedule_window_refresh()
    local epoch = round_epoch
    Timer.Wait(function()
        -- Nothing after a round end or a Lua reload (init.lua replaces the Quartermaster table).
        if not active or epoch ~= round_epoch or Quartermaster ~= SBQ or SBQ.store ~= M then return end
        try("WindowRefresh", function()
            request_store_refresh(find_campaign_store())
        end)
    end, core.RECENT_SOLD_TTL * 1000 + WINDOW_REFRESH_MARGIN_MS)
end

-- The StoreQualityLines switch ------------------------------------------------------------------------
-- Read live by every callback that shows quality lines or steers a sale, with SellingEnabled: either off, those do
-- nothing, so the store is vanilla. The callbacks that finish what an earlier sale started (SellItems After,
-- SendCampaignState After) and the multiplayer filter of copies this mod just sold run either way, so a sale begun
-- while on is never paid twice. A change applies when the store next calls one of them (it builds its sell lists, such
-- as when it opens): turned off, the lines are removed and the store rebuilds its lists; turned on, an open store
-- rebuilds them.

local strip_quality_lines -- remove_stale_quality_lines, below

-- A switch's value, read live: on when not found, or when it cannot be read (logged once).
local function switch_value(setting, name)
    if setting == nil then return true end
    local ok, value = pcall(function() return setting.Value end)
    if ok then return value ~= false end
    log_error_once("reading " .. name, value)
    return true
end

local function lines_enabled()
    local on = switch_value(selling_setting, M.SELLING_SETTING) and switch_value(lines_setting, M.LINES_SETTING)
    if on ~= lines_were_on then
        lines_were_on = on
        if on then
            try("StoreQualityLines", function() request_store_refresh(find_campaign_store()) end)
        else
            strip_quality_lines()
        end
    end
    return on
end

-- A switch's setting, found once at install; one not found counts as on, said once (without LuaCs's mod settings the
-- tablet says so).
local function find_switch(name)
    if ConfigService == nil or SettingBase == nil or SBQ.Package == nil then return nil end
    local ok, found, setting = pcall(function()
        return ConfigService.TryGetConfig(SettingBase.Boolean, SBQ.Package, name)
    end)
    if ok and found == true and setting ~= nil then return setting end
    if not ok then
        SBQ.log("reading the setting " .. name .. " failed (" .. (tostring(found):match("^[^\r\n]*") or "")
            .. "); treated as on.")
        return nil
    end
    SBQ.log("setting not found: " .. name .. "; treated as on.")
    return nil
end

-- The StoreQualityLines and SellingEnabled settings.
local function find_lines_setting()
    return find_switch(M.LINES_SETTING), find_switch(M.SELLING_SETTING)
end

-- Patch callbacks ---------------------------------------------------------------------------------

-- The sale SellItems is about to make: what it was asked to sell, and the counts the multiplayer bookkeeping starts
-- from. nil when the tab is not one of the two sell tabs.
local function new_sale(instance, ptable)
    local tab_key = tab_to_key(ptable["sellingMode"])
    if tab_key == nil then return nil end
    local store_id_obj = ptable["storeIdentifier"]
    local store_id = store_id_obj ~= nil and tostring(store_id_obj) or ""
    local target_quantities = {}
    for pi in iter_clr(ptable["itemsToSell"]) do
        if pi ~= nil then
            local pid = prefab_id_of(pi.ItemPrefab)
            if pid ~= nil and (pi.Quantity or 0) > 0 then
                target_quantities[pid] = (target_quantities[pid] or 0) + pi.Quantity
            end
        end
    end

    local is_mp = Game.IsMultiplayer == true
    local is_mp_sub = is_mp and (tab_key == TAB_SELL_SUB)
    local prev_sold_items_count = 0
    local prev_sold_entities_count = 0
    if is_mp then
        prev_sold_items_count = #to_list(instance.GetSoldItems(store_id_obj, false))
    end
    if is_mp_sub then
        prev_sold_entities_count = #to_list(instance.SoldEntities)
    end

    return {
        cm = instance,
        tab_key = tab_key,
        store_id = store_id,
        store_id_obj = store_id_obj,
        target_quantities = target_quantities,
        prev_sold_items_count = prev_sold_items_count,
        prev_sold_entities_count = prev_sold_entities_count,
        mp_sub_candidates = nil,
        handled_get_sellable = false,
        ordered = false, -- its copies were put in the chosen order (handle_get_sellable_after)
        is_mp = is_mp,
        is_mp_sub = is_mp_sub,
        assigned_all = false, -- a multiplayer sub sale's every new entry got its ID (apply_mp_sub_assignments)
        choices = nil, -- a tablet sale's own choices; else the store screen's are read
        plan = nil, -- a tablet sale's order worked out before SellItems (M.sell_steered)
        steered = false,
    }
end

local function on_sell_items_before(instance, ptable)
    local steered = steer
    if steered ~= nil then
        -- The tablet's sale (M.sell_steered): steer is set only for its one SellItems call, so this call is it. It
        -- runs only steered by its own choices (the store screen's are neither read nor changed, whatever the
        -- StoreQualityLines switch says): a setup that fails, or a call on another tab or store, is stopped before the
        -- game sells anything (LuaCs ParameterTable.PreventExecution, LuaPatcherService.cs:115, :728-734: the prefix
        -- then returns false and the game skips SellItems), and sell_steered says why.
        steered.ran = true
        active_sale = nil
        local ok, err = pcall(function()
            if not active then error("the store feature is not active", 0) end
            if tab_to_key(ptable["sellingMode"]) ~= TAB_SELL_SUB then error("not the Submarine tab", 0) end
            if tostring(ptable["storeIdentifier"]) ~= steered.store_id then error("not the store asked for", 0) end
            local sale = new_sale(instance, ptable)
            sale.choices = steered.choices
            sale.plan = steered.plan
            sale.steered = true
            steered.sale = sale
            active_sale = sale
        end)
        if not ok then
            active_sale = nil
            steered.reason = tostring(err)
            ptable.PreventExecution = true
        end
        return
    end
    if not active then return end
    -- Turned off with the store open, a sale that is the first callback to see it still sells what the lines on
    -- screen chose (the lines are removed as it starts); the next sale is vanilla.
    local was_on = lines_were_on
    if not lines_enabled() and not was_on then
        active_sale = nil
        return
    end
    try("SellItems.Before", function()
        active_sale = new_sale(instance, ptable)
    end)
end

-- A tablet sale's plan (M.sell_steered) as the list SellItems got (coll) is ordered: the planned order of the sold item
-- types' copies, then every other item in the list's order; nil when coll is not the list the plan was worked out on
-- (not the same items in the same order), or the plan cannot be read. Only the items are compared (the same objects:
-- MoonSharp compares two userdata of one CLR object as equal), no item is read. Items of other types are kept where
-- today's ordering would drop or move them: SellItems takes only copies of the types it sells
-- (CargoManager.cs:313-317), so they never change what is sold.
local function planned_order(plan, coll)
    local ok, out = pcall(function()
        local list, n, i = plan.list, plan.n, 0
        for item in iter_clr(coll) do
            i = i + 1
            if i > n or item ~= list[i] then return nil end
        end
        if i ~= n then return nil end
        local ordered, taken = {}, plan.taken
        local k = 0
        for _, item in ipairs(plan.ordered) do
            k = k + 1
            ordered[k] = item
        end
        for j = 1, n do
            if not taken[j] then
                k = k + 1
                ordered[k] = list[j]
            end
        end
        return ordered
    end)
    if ok then return out end
    return nil
end

local function handle_get_sellable_after(instance, ptable, expected_tab)
    if not active then return end
    local is_mp = Game.IsMultiplayer == true
    local sale = active_sale
    local is_this_sale = sale ~= nil
        and not sale.handled_get_sellable
        and sale.cm == instance
        and sale.tab_key == expected_tab

    local active_recent = nil
    if is_mp then
        active_recent = core.get_active_recently_sold(state, get_time())
    end

    if not is_this_sale then
        if not is_mp or active_recent == nil or next(active_recent) == nil then
            return
        end
        local ok, filtered = pcall(function()
            local records = extract_item_records(ptable.OriginalReturnValue, true)
            local out = {}
            for _, rec in ipairs(core.filter_recently_sold(records, active_recent)) do
                out[#out + 1] = rec.item
            end
            return out
        end)
        if not ok then
            log_error_once("GetSellable.Filter." .. expected_tab, filtered)
            return
        end
        return filtered
    end

    sale.handled_get_sellable = true

    -- A tablet sale's own order, worked out before SellItems on the list it read (sell.lua's sell_part), used as it is
    -- when the game's list is that same list and no recently sold ID is held back (filter_recently_sold, which the
    -- plan did not apply); else the copies are ordered here as for any sale. Entity IDs are unique among live
    -- entities (Entity.dictionary.Add, Entity.cs:155), so the duplicate-ID check below drops nothing the plan kept.
    -- The list is copied into a table first when it is an enumerator (read once only), so the ordering below still
    -- gets every item when the plan does not fit.
    local coll = ptable.OriginalReturnValue
    if sale.plan ~= nil and (active_recent == nil or next(active_recent) == nil) then
        local ok_list, list = pcall(to_list, coll)
        if ok_list then
            coll = list
            local planned = planned_order(sale.plan, coll)
            if planned ~= nil then
                if sale.is_mp_sub then sale.mp_sub_candidates = sale.plan.chosen end
                sale.ordered = true
                return planned
            end
        end
    end

    local ok, reordered = pcall(function()
        local raw_records = extract_item_records(coll, not is_mp)
        local records = is_mp and core.filter_recently_sold(raw_records, active_recent) or raw_records
        local choices = sale.choices or core.get_choices_for_tab_store(state, sale.tab_key, sale.store_id)
        local ordered_items, chosen_by_prefab = core.order_items_for_sale(
            records,
            sale.target_quantities,
            choices
        )
        if sale.is_mp_sub then
            sale.mp_sub_candidates = chosen_by_prefab
        end
        return ordered_items
    end)

    if not ok then
        log_error_once("GetSellable." .. expected_tab, reordered)
        return
    end
    if reordered ~= nil then
        sale.ordered = true
        return reordered
    end
end

local function on_get_sellable_items_after(instance, ptable)
    return handle_get_sellable_after(instance, ptable, TAB_SELL)
end

local function on_get_sellable_items_from_sub_after(instance, ptable)
    return handle_get_sellable_after(instance, ptable, TAB_SELL_SUB)
end

local function apply_mp_sub_assignments(cm, sale, active_recent)
    if not sale.is_mp_sub or sale.mp_sub_candidates == nil then return end

    local all_sold_items = to_list(cm.GetSoldItems(sale.store_id_obj, false))
    local all_sold_entities = to_list(cm.SoldEntities)

    local new_sold_items = {}
    for i = sale.prev_sold_items_count + 1, #all_sold_items do
        local si = all_sold_items[i]
        if si ~= nil then
            new_sold_items[#new_sold_items + 1] = {
                ref = si,
                prefab_id = prefab_id_of(si.ItemPrefab),
                id = si.ID or 0,
                origin_is_sub = (SellOrigin ~= nil and si.Origin == SellOrigin.Submarine),
                removed = si.Removed == true,
            }
        end
    end

    local new_sold_entities = {}
    for i = sale.prev_sold_entities_count + 1, #all_sold_entities do
        local se = all_sold_entities[i]
        if se ~= nil then
            new_sold_entities[#new_sold_entities + 1] = {
                ref = se,
                prefab_id = prefab_id_of(se.ItemPrefab),
                has_item = se.Item ~= nil,
            }
        end
    end

    local assignments = core.assign_mp_sub_sold_entries(
        new_sold_items,
        new_sold_entities,
        sale.mp_sub_candidates,
        active_recent
    )

    local assigned = {}
    for _, entry in ipairs(assignments) do
        local si = entry.sold_item
        local se = entry.sold_entity
        if (si.ID or 0) == 0 and se.Item == nil then
            local ok_id, err_id = pcall(function() si.SetItemId(entry.id) end)
            if ok_id then
                assigned[si] = true
                -- M1: the server pays every non-Removed entry with an ID on every campaign send, so this
                -- entry is marked Removed once it has been sent (on_send_campaign_state_after).
                pending_removed[#pending_removed + 1] = si
                local ok_item, err_item = pcall(function() se.SetItem(entry.item) end)
                if not ok_item then
                    log_error_once("SoldEntity.SetItem", err_item)
                end
            else
                log_error_once("SoldItem.SetItemId", err_id)
            end
        end
    end
    -- Whether every new entry got its ID: one left at 0 is paid again on every later campaign send
    -- (server_CargoManager.cs:133, :160-175), so a tablet sale that leaves one stops after its one send.
    local all = true
    for _, nsi in ipairs(new_sold_items) do
        if nsi.id == 0 and not assigned[nsi.ref] then all = false end
    end
    sale.assigned_all = all
end

local function record_mp_sent_ids(cm, sale, now)
    local all_sold_items = to_list(cm.GetSoldItems(sale.store_id_obj, false))
    local sent_ids = {}
    for i = sale.prev_sold_items_count + 1, #all_sold_items do
        local si = all_sold_items[i]
        if si ~= nil and si.ID ~= nil and si.ID ~= 0 then
            sent_ids[#sent_ids + 1] = si.ID
        end
    end
    if #sent_ids > 0 then
        core.record_recently_sold(state, sent_ids, now)
    end
    return #sent_ids
end

local function on_sell_items_after(instance, _ptable)
    local sale = active_sale
    active_sale = nil
    if not active or sale == nil or sale.cm ~= instance then return end

    try("SellItems.After", function()
        if sale.is_mp then
            local now = get_time()
            local active_recent = core.get_active_recently_sold(state, now)
            if sale.is_mp_sub then
                apply_mp_sub_assignments(instance, sale, active_recent)
            end
            if record_mp_sent_ids(instance, sale, now) > 0 then
                try("Timer.Wait", schedule_window_refresh)
            end
        end
        -- A tablet sale leaves the store screen's choices as they are.
        if sale.steered then return end
        -- Drop choices for prefabs sold in this transaction (B4); keep any skipped due to balance.
        local remaining_crate = get_crate_quantities(instance, sale.tab_key, sale.store_id_obj)
        for pid in pairs(sale.target_quantities) do
            if (remaining_crate[pid] or 0) <= 0 then
                core.drop_choice(state, sale.tab_key, sale.store_id, pid)
            end
        end
    end)
end

-- M1: GameClient.SendCampaignState writes SoldItems into the message (MultiPlayerCampaign.ClientWrite)
-- and sends it before this runs, so the first send carries Removed = false and the server sells the
-- copy. Every later send, until the server's reply replaces the list, carries Removed = true, which
-- the server skips instead of paying again. Only entries this mod gave an ID to are marked.
local function on_send_campaign_state_after(_instance, _ptable)
    if not active or #pending_removed == 0 then return end
    local sent = pending_removed
    pending_removed = {}
    for _, si in ipairs(sent) do
        local ok, err = pcall(function() si.Removed = true end)
        if not ok then
            log_error_once("SoldItem.Removed", err)
        end
    end
end

local function on_refresh_sell_list_after(instance, _ptable)
    if not active or not lines_enabled() then return end
    try("RefreshStoreSellList", function()
        refresh_sell_tab_ui(instance, TAB_SELL)
    end)
end

local function on_refresh_sell_sub_list_after(instance, _ptable)
    if not active or not lines_enabled() then return end
    try("RefreshStoreSellFromSubList", function()
        refresh_sell_tab_ui(instance, TAB_SELL_SUB)
    end)
end

local function on_update_owned_items_after(instance, _ptable)
    if not active or not lines_enabled() then return end
    try("UpdateOwnedItems", function()
        refresh_owned_quality_counts(instance, false)
    end)
end

local function on_set_owned_text_after(instance, ptable)
    if not active or not lines_enabled() then return end
    try("SetOwnedText", function()
        local item_component = ptable["itemComponent"]
        local owned_label = ptable["ownedLabel"]
        apply_owned_split_to_row(instance, item_component, owned_label, true)
    end)
end

local function on_refresh_crate_list_after(instance, ptable)
    if not active or not lines_enabled() then return end
    try("RefreshShoppingCrateList", function()
        local tab_key = tab_to_key(ptable["tab"])
        if tab_key == nil then return end
        local list_box = ptable["listBox"]
        if list_box == nil or list_box.Content == nil then return end
        for child in iter_clr(list_box.Content.Children) do
            if child ~= nil then
                apply_owned_split_to_row(instance, child, nil, false)
            end
        end
    end)
end

-- Installation and S4 fail-safe rollback ----------------------------------------------------------

local function rollback_patches()
    for i = #registered_patches, 1, -1 do
        local p = registered_patches[i]
        pcall(function()
            if p.param_types ~= nil then
                Hook.RemovePatch(p.id, p.class_name, p.method, p.param_types, p.hook_type)
            else
                Hook.RemovePatch(p.id, p.class_name, p.method, p.hook_type)
            end
        end)
    end
    registered_patches = {}
    active = false
    active_sale = nil
    steer = nil
end

local function register_type_checked(type_name)
    local ok, desc = pcall(function() return LuaUserData.RegisterType(type_name) end)
    if not ok or desc == nil then
        return nil, "RegisterType(" .. type_name .. ") failed: " .. tostring(desc)
    end
    return desc, nil
end

local function require_members(desc, type_name, members)
    for _, member in ipairs(members) do
        local ok, has = pcall(function() return LuaUserData.HasMember(desc, member) end)
        if not ok or has ~= true then
            return false, "missing member " .. type_name .. "." .. member
        end
    end
    return true, nil
end

local function expose_fields(desc, type_name, fields)
    for _, field in ipairs(fields) do
        local ok, err = pcall(function() LuaUserData.MakeFieldAccessible(desc, field) end)
        if not ok then
            return false, "MakeFieldAccessible(" .. type_name .. "." .. field .. ") failed: " .. tostring(err)
        end
    end
    return true, nil
end

-- B2: after a failed install the store stays vanilla, so quality lines an earlier load left in the
-- sell lists (whose buttons still call that load) are removed and their rows get back their vanilla
-- height. Best effort and silent: the install has already logged its one reason.
local function remove_stale_quality_lines()
    pcall(function()
        local desc = register_type_checked(STORE_CLASS)
        if desc ~= nil then
            expose_fields(desc, STORE_CLASS, {
                "storeSellList",
                "storeSellFromSubList",
                "storeRequestedGoodGroup",
                "storeRequestedSubGoodGroup",
                "needsRefresh",
            })
        end
        local store = find_campaign_store()
        if store == nil then return end
        -- The rows still carry the owned split; vanilla's next Store.Refresh (Store.cs:441-453, run from
        -- Update at 2683-2686) rewrites owned text and tooltips on both sell lists and crate rows, now unpatched.
        pcall(function() store.needsRefresh = true end)
        local function strip(container)
            local removed_any = false
            if container == nil then return false end
            for child in iter_clr(container.Children) do
                if child ~= nil then
                    local had_lines, saved_base_h = remove_quality_group(child)
                    if had_lines then
                        local base_h = (saved_base_h ~= nil and saved_base_h > 0) and saved_base_h or base_row_height()
                        restore_vanilla_row_height(child, base_h)
                        removed_any = true
                    end
                end
            end
            return removed_any
        end
        local tabs = {
            { list_box = store.storeSellList, deals = store.storeRequestedGoodGroup, },
            { list_box = store.storeSellFromSubList, deals = store.storeRequestedSubGoodGroup, },
        }
        for _, tab in ipairs(tabs) do
            local changed = tab.list_box ~= nil and strip(tab.list_box.Content)
            if strip(tab.deals) then
                resize_deals_group(tab.deals)
                changed = true
            end
            if changed and tab.list_box ~= nil then
                tab.list_box.RecalculateChildren()
                tab.list_box.UpdateScrollBarSize()
            end
        end
    end)
end

strip_quality_lines = remove_stale_quality_lines

local function expose_properties(desc, type_name, props)
    for _, prop in ipairs(props) do
        local ok, err = pcall(function() LuaUserData.MakePropertyAccessible(desc, prop) end)
        if not ok then
            return false, "MakePropertyAccessible(" .. type_name .. "." .. prop .. ") failed: " .. tostring(err)
        end
    end
    return true, nil
end

local function expose_methods(desc, type_name, methods)
    for _, entry in ipairs(methods) do
        local ok, err = pcall(function()
            if entry.param_types ~= nil then
                LuaUserData.MakeMethodAccessible(desc, entry.name, entry.param_types)
            else
                LuaUserData.MakeMethodAccessible(desc, entry.name)
            end
        end)
        if not ok then
            return false, "MakeMethodAccessible(" .. type_name .. "." .. entry.name .. ") failed: " .. tostring(err)
        end
    end
    return true, nil
end

local function add_patch(name, class_name, method, param_types, callback, hook_type)
    local id = "Quartermaster." .. name
    local ok, err = pcall(function()
        if param_types ~= nil then
            Hook.Patch(id, class_name, method, param_types, callback, hook_type)
        else
            Hook.Patch(id, class_name, method, callback, hook_type)
        end
    end)
    if not ok then
        return false, "Hook.Patch(" .. class_name .. "." .. method .. ") failed: " .. tostring(err)
    end
    registered_patches[#registered_patches + 1] = {
        id = id,
        class_name = class_name,
        method = method,
        param_types = param_types,
        hook_type = hook_type,
    }
    return true, nil
end

function M.reset_round()
    core.reset_choices(state)
    core.reset_recently_sold(state)
    active_sale = nil
    owned_totals = {}
    owned_high = {}
    owned_labels = {}
    owned_scan_valid = false
    base_owned_text = {}
    appended_breakdowns = {}
    quality_labels_cache = nil
    gene_words_cache = nil
    gene_slots = {}
    pending_removed = {}
    seen_stores = {}
    round_epoch = round_epoch + 1
end

function M.is_active()
    return active
end

function M.get_state()
    return state
end

-- A sale from outside the store screen (the tablet's Sell tab) --------------------------------------------------

-- An item's record as the sell lines read it (prefab_id, variant, variant_label, ...): the same variant split as the
-- store's own lines. nil for a removed item or one with no prefab; an item that throws raises. pid (optional): the
-- item's prefab id (tostring of its Prefab.Identifier), when the caller has read it already.
function M.item_record(item, pid)
    return read_item_record(item, false, pid)
end

-- An item's type and variant as item_record splits them (its prefab_id, variant and variant_label), read without
-- building a record or reading its condition: nil for a removed item or one with no prefab; an item that throws raises.
function M.item_variant(item)
    if item.Removed == true then return nil end
    local pid = prefab_id_of(item.Prefab)
    if pid == nil then return nil end
    local variant, label = read_variant(item, pid)
    return pid, variant, label
end

-- Calls cm.SellItems(store_id_obj, items, StoreTab.SellSub) with its copies steered by choices ({ [prefab_id] = {
-- [variant] = count } }) instead of the store screen's choices, which it neither reads nor changes, whatever the
-- StoreQualityLines switch says. The steering is cleared again before this returns, an error included. Returns true,
-- or false and why: the store not installed (nothing called), the call throws, the SellItems patch could not set the
-- sale up (it stopped the call: nothing sold), or the sale went through unsteered (the patch did not run for it, or
-- its copies were not put in the chosen order, or in multiplayer not all of them got their ID for the server: said in
-- the console, as the copies sold may not be the ones picked). plan (optional): the order already worked out for this
-- sale ({ list, n (the list it was worked out on), taken = { [index in list] = true } (the items it orders), ordered
-- (those items in order), chosen (core.order_items_for_sale's chosen_by_prefab) }), used by the patch when SellItems
-- gets that same list (planned_order).
function M.sell_steered(cm, store_id_obj, items, choices, plan)
    if not active or StoreTab == nil then return false, "store not installed" end
    local s = { store_id = tostring(store_id_obj), choices = choices, plan = plan, ran = false, reason = nil,
        sale = nil, }
    steer = s
    local ok, err = pcall(function() cm.SellItems(store_id_obj, items, StoreTab.SellSub) end)
    steer = nil
    if not ok then
        active_sale = nil
        return false, err
    end
    if s.reason ~= nil then return false, "the sale was stopped: " .. s.reason end
    local why = nil
    if not s.ran then
        why = "the store's SellItems patch did not run"
    elseif s.sale == nil or s.sale.ordered ~= true then
        why = "its copies were not put in the order picked"
    elseif s.sale.is_mp_sub and s.sale.assigned_all ~= true then
        why = "its copies were not all marked for the server"
    end
    if why ~= nil then
        SBQ.log("a sale from the tablet went through unsteered (" .. why .. "): the copies sold may not be the qualities "
            .. "picked.")
        return false, "unsteered: " .. why
    end
    return true
end

-- Registers all needed types, members and patches. On ANY failure, rolls back every patch and
-- stays completely inactive (pure vanilla) with a single clear error reason (S4).
function M.install()
    rollback_patches()
    M.reset_round()
    logged_errors = {}

    local function fail(reason)
        rollback_patches()
        remove_stale_quality_lines()
        SBQ.log("disabled (pure vanilla): " .. tostring(reason))
        return false, reason
    end

    -- 1. Register CLR types.
    local descs = {}
    for _, type_name in ipairs({
        STORE_CLASS,
        STORE_TAB_CLASS,
        ITEM_QUANTITY_CLASS,
        CARGO_MANAGER_CLASS,
        SOLD_ENTITY_CLASS,
        SELL_STATUS_CLASS,
        SOLD_ITEM_CLASS,
        SELL_ORIGIN_CLASS,
        PURCHASED_ITEM_CLASS,
        STORE_INFO_CLASS,
        CAMPAIGN_UI_CLASS,
        CAMPAIGN_MODE_CLASS,
        CREW_MANAGER_CLASS,
    }) do
        local desc, err = register_type_checked(type_name)
        if not desc then return fail(err) end
        descs[type_name] = desc
    end
    local store_desc = descs[STORE_CLASS]
    local cm_desc = descs[CARGO_MANAGER_CLASS]
    local se_desc = descs[SOLD_ENTITY_CLASS]
    local si_desc = descs[SOLD_ITEM_CLASS]
    local pi_desc = descs[PURCHASED_ITEM_CLASS]
    local store_info_desc = descs[STORE_INFO_CLASS]

    -- 2. Enum tables.
    local ok_tab, tab_enum = pcall(function() return LuaUserData.CreateEnumTable(STORE_TAB_CLASS) end)
    if not ok_tab or tab_enum == nil or tab_enum.Sell == nil or tab_enum.SellSub == nil then
        return fail("CreateEnumTable(" .. STORE_TAB_CLASS .. ") missing Sell/SellSub")
    end
    StoreTab = tab_enum

    local ok_orig, orig_enum = pcall(function() return LuaUserData.CreateEnumTable(SELL_ORIGIN_CLASS) end)
    if not ok_orig or orig_enum == nil or orig_enum.Submarine == nil or orig_enum.Character == nil then
        return fail("CreateEnumTable(" .. SELL_ORIGIN_CLASS .. ") missing Submarine/Character")
    end
    SellOrigin = orig_enum

    local ok_int, int_enum = pcall(function() return LuaUserData.CreateEnumTable(INTERACTION_TYPE_CLASS) end)
    if not ok_int or int_enum == nil or int_enum.Store == nil then
        return fail("CreateEnumTable(" .. INTERACTION_TYPE_CLASS .. ") missing Store")
    end
    InteractionType = int_enum

    -- 3. Expose required private members.
    local ok, merr = expose_fields(store_desc, STORE_CLASS, {
        "storeSellList",
        "storeSellFromSubList",
        "storeRequestedGoodGroup",
        "storeRequestedSubGoodGroup",
        "shoppingCrateSellList",
        "shoppingCrateSellFromSubList",
        "campaignUI",
        "needsRefresh",
        "needsItemsToSellRefresh",
    })
    if not ok then return fail(merr) end

    ok, merr = expose_properties(store_desc, STORE_CLASS, {
        "ActiveStore",
        "CargoManager",
        "OwnedItems",
        "HasSellInventoryPermissions",
        "HasSellSubPermissions",
    })
    if not ok then return fail(merr) end

    ok, merr = expose_methods(store_desc, STORE_CLASS, {
        { name = "ModifySellQuantity", param_types = { PURCHASED_ITEM_CLASS, "System.Int32", }, },
        { name = "ModifySellFromSubQuantity", param_types = { PURCHASED_ITEM_CLASS, "System.Int32", }, },
    })
    if not ok then return fail(merr) end

    ok, merr = expose_properties(cm_desc, CARGO_MANAGER_CLASS, { "SoldEntities", })
    if not ok then return fail(merr) end

    -- 4. Verify required public and exposed members exist.
    ok, merr = require_members(cm_desc, CARGO_MANAGER_CLASS, {
        "GetSellableItems",
        "GetSellableItemsFromSub",
        "GetSellCrateItems",
        "GetSellCrateItem",
        "GetSubCrateItems",
        "GetSubCrateItem",
        "GetSoldItems",
        "SoldEntities",
    })
    if not ok then return fail(merr) end

    ok, merr = require_members(si_desc, SOLD_ITEM_CLASS, {
        "ID",
        "ItemPrefab",
        "Origin",
        "Removed",
        "SetItemId",
    })
    if not ok then return fail(merr) end

    ok, merr = require_members(se_desc, SOLD_ENTITY_CLASS, {
        "Item",
        "ItemPrefab",
        "Status",
        "SetItem",
    })
    if not ok then return fail(merr) end

    ok, merr = require_members(pi_desc, PURCHASED_ITEM_CLASS, {
        "ItemPrefab",
        "ItemPrefabIdentifier",
        "Quantity",
    })
    if not ok then return fail(merr) end

    ok, merr = require_members(store_info_desc, STORE_INFO_CLASS, { "Identifier", })
    if not ok then return fail(merr) end

    ok, merr = require_members(descs[CAMPAIGN_UI_CLASS], CAMPAIGN_UI_CLASS, { "Campaign", "SelectedTab", "Store", })
    if not ok then return fail(merr) end

    ok, merr = require_members(descs[CAMPAIGN_MODE_CLASS], CAMPAIGN_MODE_CLASS, { "CampaignUI", "ShowCampaignUI", })
    if not ok then return fail(merr) end

    -- LuaCsTimer members used by the 10 s window (GetTime) and the window-end refresh (Wait, B1). A
    -- missing member on CLR userdata raises, so each read is guarded.
    for _, member in ipairs({ "GetTime", "Wait", }) do
        local ok_timer, found = pcall(function() return Timer ~= nil and Timer[member] ~= nil end)
        if not ok_timer or not found then return fail("Timer." .. member .. " missing") end
    end

    -- 5. Register all patches (if any fails, fail() rolls back all previously registered patches).
    local h_before = Hook.HookMethodType.Before
    local h_after = Hook.HookMethodType.After
    local patch_specs = {
        { "SellItemsBefore", CARGO_MANAGER_CLASS, "SellItems", nil, on_sell_items_before, h_before, },
        { "SellItemsAfter", CARGO_MANAGER_CLASS, "SellItems", nil, on_sell_items_after, h_after, },
        {
            "GetSellableItems",
            CARGO_MANAGER_CLASS,
            "GetSellableItems",
            { CHARACTER_CLASS, },
            on_get_sellable_items_after,
            h_after,
        },
        {
            "GetSellableItemsFromSub",
            CARGO_MANAGER_CLASS,
            "GetSellableItemsFromSub",
            {},
            on_get_sellable_items_from_sub_after,
            h_after,
        },
        { "RefreshStoreSellList", STORE_CLASS, "RefreshStoreSellList", {}, on_refresh_sell_list_after, h_after, },
        {
            "RefreshStoreSellFromSubList",
            STORE_CLASS,
            "RefreshStoreSellFromSubList",
            {},
            on_refresh_sell_sub_list_after,
            h_after,
        },
        { "UpdateOwnedItems", STORE_CLASS, "UpdateOwnedItems", {}, on_update_owned_items_after, h_after, },
        {
            "SetOwnedText",
            STORE_CLASS,
            "SetOwnedText",
            { "Barotrauma.GUIComponent", "Barotrauma.GUITextBlock", },
            on_set_owned_text_after,
            h_after,
        },
        { "RefreshShoppingCrateList", STORE_CLASS, "RefreshShoppingCrateList", nil, on_refresh_crate_list_after, h_after, },
        {
            "SendCampaignState",
            GAME_CLIENT_CLASS,
            "SendCampaignState",
            {},
            on_send_campaign_state_after,
            h_after,
        },
    }
    for _, spec in ipairs(patch_specs) do
        ok, merr = add_patch(spec[1], spec[2], spec[3], spec[4], spec[5], spec[6])
        if not ok then return fail(merr) end
    end

    lines_setting, selling_setting = find_lines_setting()
    lines_were_on = true
    active = true

    -- B2: after cl_reloadlua with the store open, the previous load's lines are still on screen with
    -- that load's choices; have vanilla rebuild both sell tabs, which runs this load's patches.
    try("Install.RefreshOpenStore", function()
        request_store_refresh(find_campaign_store())
    end)
    return true, nil
end

return M
