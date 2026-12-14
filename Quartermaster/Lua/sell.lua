-- Quartermaster Sell: the window's Sell tab sells the sub's items to the docked outpost's stores without the store
-- screen. Pure planning (which store buys what, the cart clamped to what is sellable) plus the game calls: whether a
-- sale may be made now (status), a read of what the game would sell from the sub (new_read, read_step, spread over
-- frames) and the sale itself (sell), which goes through CargoManager.SellItems as the store screen's does
-- (Store.cs:2492-2536), its copies steered by store.lua (store.sell_steered). Client-side only. Loaded by tablet.lua via
-- dofile.
-- luacheck: read globals Quartermaster LuaUserData Character Game TextManager

local SBQ = Quartermaster
local core = SBQ.core
local shared = SBQ.shared
local iter_clr = shared.iter_clr

local M = {}

-- Seconds between reads of the sellable items while the Sell tab is shown.
M.READ_INTERVAL = 2.0
-- Items one frame turns into records at most, and store prices one frame asks the game for at most.
M.ITEMS_PER_FRAME = 100
M.PRICES_PER_FRAME = 60
-- The types a sale reaches beyond store.lua's (CampaignMode, CargoManager, StoreInfo, PurchasedItem): the loaded level
-- (Level.IsLoadedFriendlyOutpost), the map and its location (CampaignMode.Map, Map.CurrentLocation, Location.Stores),
-- the item type (ItemPrefab, for PurchasedItem's constructor), the multiplayer campaign's interaction check and the
-- client that sends the campaign state.
M.TYPES = {
    "Barotrauma.Level",
    "Barotrauma.Map",
    "Barotrauma.Location",
    "Barotrauma.ItemPrefab",
    "Barotrauma.PurchasedItem",
    "Barotrauma.CampaignMode",
    "Barotrauma.MultiPlayerCampaign",
    "Barotrauma.Networking.GameClient",
    "Barotrauma.Networking.ServerSettings",
}

-- Module state (reset on install) ------------------------------------------------------------------------------

local try = function(_, fn) return fn() end
local available = false
local Level = nil -- static Barotrauma.Level
local PurchasedItem = nil -- static Barotrauma.PurchasedItem (its constructors)
local CampaignMode = nil -- static Barotrauma.CampaignMode (AllowedToManageCampaign)
local MultiPlayerCampaign = nil -- static Barotrauma.MultiPlayerCampaign (HasCampaignInteractionAvailable)
local InteractionType = nil -- CampaignMode.InteractionType
local ClientPermissions = nil -- Barotrauma.Networking.ClientPermissions

-- Pure planning ------------------------------------------------------------------------------------------------

-- A cart line's key: the item type and the variant (a quality number, or a gene key such as "tainted|...").
function M.line_key(pid, variant)
    return pid .. "\1" .. tostring(variant)
end

-- Which store buys what. lines: array of { key, pid, qty } (qty >= 0), in the order they get the stores' cash;
-- stores: array of { id, balance, prices = { [pid] = price each } } (a price missing or not above 0: that store does
-- not buy the item). Each line goes to the store paying most for its item that can still afford a copy; a line
-- bigger than that store's cash is split, best price first (equal prices: the store listed first); what no store can
-- afford is left out. Returns { by_store = { [store id] = { { key, pid, qty, price }, ... } }, store_order (the ids
-- that got something, in the stores' order), lines = { [key] = { qty (allocated), short (left out), parts = { {
-- store, qty, price } } } }, total (money), count (items) }.
function M.allocate(lines, stores)
    local cash = {}
    for i, s in ipairs(stores) do cash[i] = math.max(0, math.floor(tonumber(s.balance) or 0)) end
    local out = { by_store = {}, store_order = {}, lines = {}, total = 0, count = 0, }
    local used = {}
    for _, line in ipairs(lines) do
        local want = math.max(0, math.floor(tonumber(line.qty) or 0))
        local result = { qty = 0, short = 0, parts = {}, }
        out.lines[line.key] = result
        local candidates = {}
        for i, s in ipairs(stores) do
            local price = s.prices ~= nil and s.prices[line.pid] or nil
            if type(price) == "number" and price > 0 then
                candidates[#candidates + 1] = { index = i, price = price, }
            end
        end
        table.sort(candidates, function(a, b)
            if a.price ~= b.price then return a.price > b.price end
            return a.index < b.index
        end)
        local remaining = want
        for _, c in ipairs(candidates) do
            if remaining <= 0 then break end
            local take = math.min(remaining, math.floor(cash[c.index] / c.price))
            if take > 0 then
                local s = stores[c.index]
                cash[c.index] = cash[c.index] - take * c.price
                remaining = remaining - take
                local list = out.by_store[s.id]
                if list == nil then
                    list = {}
                    out.by_store[s.id] = list
                end
                list[#list + 1] = { key = line.key, pid = line.pid, qty = take, price = c.price, }
                used[c.index] = true
                result.parts[#result.parts + 1] = { store = s.id, qty = take, price = c.price, }
                result.qty = result.qty + take
                out.total = out.total + take * c.price
                out.count = out.count + take
            end
        end
        result.short = remaining
    end
    for i, s in ipairs(stores) do
        if used[i] then out.store_order[#out.store_order + 1] = s.id end
    end
    return out
end

-- The cart's lines in the read's order, each clamped to the copies counts says are sellable ({ [pid] = { [variant] =
-- n } }) and to the cart's own quantity: never more than either. order: array of { key, pid, variant }; cart: { [key]
-- = qty }. Lines left at 0 are dropped.
function M.clamp_lines(order, cart, counts)
    local out = {}
    for _, line in ipairs(order) do
        local want = cart[line.key]
        if type(want) == "number" and want > 0 then
            local by_variant = counts[line.pid]
            local have = by_variant ~= nil and by_variant[line.variant] or 0
            local qty = math.min(math.floor(want), have)
            if qty > 0 then
                out[#out + 1] = { key = line.key, pid = line.pid, variant = line.variant, qty = qty, }
            end
        end
    end
    return out
end

-- One store's part of a sale: per item type its quantity and which variants ({ [pid] = { qty, choice = { [variant] =
-- n } } }, and the item types in order), each variant clamped again to counts, and the total kept within cash at the
-- price each (prices: { [pid] = price }), dropping the last variants in pick order first. entries: that store's
-- allocation ({ key, pid, qty }); variants: { [key] = variant }.
function M.store_part(entries, variants, counts, prices, cash)
    local by_pid, order = {}, {}
    for _, e in ipairs(entries) do
        local part = by_pid[e.pid]
        if part == nil then
            part = { qty = 0, choice = {}, }
            by_pid[e.pid] = part
            order[#order + 1] = e.pid
        end
        local v = variants[e.key]
        part.choice[v] = (part.choice[v] or 0) + e.qty
    end
    local left = math.max(0, math.floor(tonumber(cash) or 0))
    local kept = {}
    for _, pid in ipairs(order) do
        local part = by_pid[pid]
        local have = counts[pid] or {}
        local total = 0
        for v, n in pairs(part.choice) do
            local clamped = math.min(n, have[v] or 0)
            part.choice[v] = clamped
            total = total + clamped
        end
        local price = prices[pid]
        if type(price) ~= "number" or price <= 0 then
            total = 0
        else
            total = math.min(total, math.floor(left / price))
        end
        local excess = 0
        for _, n in pairs(part.choice) do excess = excess + n end
        excess = excess - total
        local sorted = core.sorted_qualities(part.choice)
        for i = #sorted, 1, -1 do
            if excess <= 0 then break end
            local v = sorted[i]
            local drop = math.min(part.choice[v], excess)
            part.choice[v] = part.choice[v] - drop
            excess = excess - drop
        end
        for v, n in pairs(part.choice) do
            if n <= 0 then part.choice[v] = nil end
        end
        part.qty = total
        if total > 0 then
            left = left - total * price
            kept[#kept + 1] = pid
        end
    end
    local parts = {}
    for _, pid in ipairs(kept) do parts[pid] = by_pid[pid] end
    return parts, kept
end

-- Game calls ---------------------------------------------------------------------------------------------------

local function stores_of(location)
    local out = {}
    local dict = location.Stores
    if dict == nil then return out end
    local function add(info)
        if info ~= nil then out[#out + 1] = info end
    end
    if type(dict) == "table" then
        for _, info in pairs(dict) do add(info) end
    elseif type(dict) == "function" then
        for entry in dict do add(entry.Value) end
    else
        for info in iter_clr(dict.Values) do add(info) end
    end
    -- By identifier, so equal prices always pick the same store.
    local keyed = {}
    for i, info in ipairs(out) do keyed[i] = { id = tostring(info.Identifier), info = info, } end
    table.sort(keyed, function(a, b) return a.id < b.id end)
    for i, k in ipairs(keyed) do out[i] = k.info end
    return out
end

local function count_of(coll)
    local n = 0
    for item in iter_clr(coll) do
        if item ~= nil then n = n + 1 end
    end
    return n
end

-- Registers the types a sale uses and reaches their statics and enums. try_fn(context, fn): the caller's error
-- handling (logged once). Returns whether selling is available; a failure is logged once and leaves it off.
function M.install(try_fn)
    try = try_fn or try
    available = false
    Level, PurchasedItem, CampaignMode, MultiPlayerCampaign, InteractionType, ClientPermissions =
        nil, nil, nil, nil, nil, nil
    local ok = try("Sell.install", function()
        for _, name in ipairs(M.TYPES) do LuaUserData.RegisterType(name) end
        Level = LuaUserData.CreateStatic("Barotrauma.Level")
        PurchasedItem = LuaUserData.CreateStatic("Barotrauma.PurchasedItem")
        CampaignMode = LuaUserData.CreateStatic("Barotrauma.CampaignMode")
        MultiPlayerCampaign = LuaUserData.CreateStatic("Barotrauma.MultiPlayerCampaign")
        InteractionType = LuaUserData.CreateEnumTable("Barotrauma.CampaignMode+InteractionType")
        ClientPermissions = LuaUserData.CreateEnumTable("Barotrauma.Networking.ClientPermissions")
        if Level == nil or PurchasedItem == nil or CampaignMode == nil or MultiPlayerCampaign == nil
            or InteractionType == nil or InteractionType.Store == nil or ClientPermissions == nil
            or ClientPermissions.SellSubItems == nil then
            error("a type or enum the sale needs was not found", 0)
        end
        return true
    end)
    available = ok == true
    return available
end

function M.is_available()
    return available
end

-- Turns selling off for the rest of this load (an error during a sale: nothing more is sold).
function M.disable()
    available = false
end

local function campaign_of()
    local session = Game ~= nil and Game.GameSession or nil
    return session ~= nil and session.Campaign or nil
end

-- The merchant the controlled character can talk to now (a character whose CampaignInteractionType is Store, within
-- the game's interaction distance, Character.CanInteractWith(Character), Character.cs:6166), the nearest when there
-- are several; nil when none.
local function merchant_in_reach(ctl)
    local best, best_dist = nil, nil
    local pos = ctl.WorldPosition
    for c in iter_clr(Character.CharacterList) do
        if c ~= nil and c ~= ctl and c.Removed ~= true and c.IsDead ~= true
            and c.CampaignInteractionType == InteractionType.Store and ctl.CanInteractWith(c) == true then
            local p = c.WorldPosition
            local dist = 0
            if pos ~= nil and p ~= nil then
                local dx, dy = p.X - pos.X, p.Y - pos.Y
                dist = dx * dx + dy * dy
            end
            if best_dist == nil or dist < best_dist then best, best_dist = c, dist end
        end
    end
    return best
end

-- Whether the server lets players use campaign interactions from anywhere (ServerSettings.
-- AllowRemoteCampaignInteractions, read through LuaCs's Game.ServerSettings); false when it cannot be read.
local function remote_allowed()
    local ok, value = pcall(function()
        local settings = Game.ServerSettings
        return settings ~= nil and settings.AllowRemoteCampaignInteractions == true
    end)
    return ok and value == true
end

-- Whether a sale may be made now, and where. needs_merchant: the SellNeedsMerchant switch. Returns a state and, when
-- it is "ok", the context { campaign, cm, location, stores = array of StoreInfo it may sell to, merchant_store (that
-- store's id, when the merchant rule applies), multiplayer }. States: "unavailable" (selling off: a failed install,
-- the store feature not installed, or an error during a sale), "campaign" (not in a campaign), "outpost" (not at a
-- friendly outpost with a store), "permission" (a multiplayer client who may not sell the sub's items), "merchant" (no
-- merchant in reach while the merchant rule applies).
-- Multiplayer: the server refuses a sale unless a merchant is within 250 units or it allows remote campaign
-- interactions (server_MultiPlayerCampaign.cs:1075, :1798-1816; the client's own copy of that check is
-- MultiPlayerCampaign.HasCampaignInteractionAvailable, MultiPlayerCampaign.cs:1168-1187), and unless the player may
-- sell the sub's items (:1205). So a client applies the merchant rule whatever the switch says unless the server
-- allows remote interactions, and also needs the game's own check to pass.
function M.status(needs_merchant)
    if not available or SBQ.store == nil or SBQ.store.is_active() ~= true then return "unavailable", nil end
    local campaign = campaign_of()
    if campaign == nil then return "campaign", nil end
    if Level.IsLoadedFriendlyOutpost ~= true then return "outpost", nil end
    local location = campaign.Map ~= nil and campaign.Map.CurrentLocation or nil
    if location == nil then return "outpost", nil end
    local stores = stores_of(location)
    if #stores == 0 then return "outpost", nil end
    local cm = campaign.CargoManager
    if cm == nil then return "unavailable", nil end
    local multiplayer = Game.IsMultiplayer == true
    local ctl = Character ~= nil and Character.Controlled or nil
    if multiplayer then
        if CampaignMode.AllowedToManageCampaign(ClientPermissions.SellSubItems) ~= true then return "permission", nil end
        if ctl == nil or MultiPlayerCampaign.HasCampaignInteractionAvailable(ctl, InteractionType.Store) ~= true then
            return "merchant", nil
        end
        if not remote_allowed() then needs_merchant = true end
    end
    local merchant_store = nil
    if needs_merchant then
        if ctl == nil then return "merchant", nil end
        local merchant = merchant_in_reach(ctl)
        if merchant == nil then return "merchant", nil end
        merchant_store = tostring(merchant.MerchantIdentifier)
        local only = {}
        for _, info in ipairs(stores) do
            if tostring(info.Identifier) == merchant_store then only[1] = info end
        end
        if #only == 0 then return "merchant", nil end
        stores = only
    end
    return "ok", { campaign = campaign, cm = campaign.CargoManager, location = location, stores = stores,
        merchant_store = merchant_store, multiplayer = multiplayer, }
end

-- Reading the sellable items ---------------------------------------------------------------------------------------

local function store_entry(info)
    local name = shared.localized_value(info.DisplayName)
    local id = tostring(info.Identifier)
    if name == "" then name = id end
    return { id = id, info = info, name = name, balance = tonumber(info.Balance) or 0, }
end

-- A read of what the game would sell from the sub (CargoManager.GetSellableItemsFromSub, CargoManager.cs:716-742;
-- nothing else is ever offered), spread over frames by read_step. ctx: status's; describe(item, pid): the item type's
-- { name, icon, categories } for the list, read once per type.
function M.new_read(ctx, describe)
    return { ctx = ctx, describe = describe, phase = "list", items = nil, next = 1, groups = {}, by_pid = {},
        skipped = 0, pairs = nil, prices = {}, stores = {}, }
end

local function add_record(read, rec)
    local pid = rec.prefab_id
    local group = read.by_pid[pid]
    if group == nil then
        local prefab = rec.item.Prefab
        local shown = read.describe(rec.item, pid)
        group = { pid = pid, prefab = prefab, name = shown.name, lower_name = shown.name:lower(), icon = shown.icon,
            categories = shown.categories, total = 0, count_by_variant = {}, labels = {}, }
        read.by_pid[pid] = group
        read.groups[#read.groups + 1] = group
    end
    local v = rec.variant
    group.count_by_variant[v] = (group.count_by_variant[v] or 0) + 1
    if rec.variant_label ~= nil then group.labels[v] = rec.variant_label end
    group.total = group.total + 1
end

-- One frame of a read: the game's list (one call), then at most ITEMS_PER_FRAME items turned into records, then at
-- most PRICES_PER_FRAME prices (StoreInfo.GetAdjustedItemSellPrice, Location.cs:547-579: the game's own sell price; 0
-- when the store has no price for the item, Location.cs:549-556, so that store does not buy it), then the result.
-- Returns true once read.result is set ({ groups (by name, each with variants in pick order: { key, variant, label,
-- count }), by_pid, lines = { [key] = line }, order (every line in list order), stores (array of { id, info, name,
-- balance }), prices = { [pid] = { [store id] = price } }, skipped }). An item that throws is skipped and counted;
-- anything else that throws raises.
function M.read_step(read, items_budget, prices_budget)
    local store = SBQ.store
    if read.phase == "list" then
        -- The list the call builds for this read (CargoManager.cs:740, ToList) reaches Lua as a table (MoonSharp's
        -- IList conversion, ClrToScriptConversions.ObjectToDynValue): read where it is. An enumerator (a function) is
        -- pulled a budget a frame; anything else is copied once.
        local list = read.ctx.cm.GetSellableItemsFromSub()
        if type(list) == "table" then
            read.items = list
        elseif type(list) == "function" then
            read.items, read.pull = {}, list
        else
            local items = {}
            for item in iter_clr(list) do items[#items + 1] = item end
            read.items = items
        end
        for _, info in ipairs(read.ctx.stores) do read.stores[#read.stores + 1] = store_entry(info) end
        read.phase = "records"
        return false
    end
    if read.phase == "records" then
        local items = read.items
        local budget = items_budget or M.ITEMS_PER_FRAME
        while read.pull ~= nil and #items < read.next + budget - 1 do
            local item = read.pull()
            if item == nil then
                read.pull = nil
            else
                items[#items + 1] = item
            end
        end
        local last = math.min(#items, read.next + budget - 1)
        for i = read.next, last do
            local item = items[i]
            if item ~= nil then
                local ok, rec = pcall(store.item_record, item)
                if not ok then
                    read.skipped = read.skipped + 1
                    try("Sell.record", function() error(rec, 0) end)
                elseif rec ~= nil then
                    add_record(read, rec)
                end
            end
        end
        read.next = last + 1
        if read.pull ~= nil or read.next <= #items then return false end
        read.items = nil
        read.pairs = {}
        for _, group in ipairs(read.groups) do
            for _, s in ipairs(read.stores) do read.pairs[#read.pairs + 1] = { group = group, store = s, } end
        end
        read.next = 1
        read.phase = "prices"
        return false
    end
    if read.phase == "prices" then
        local pairs_list = read.pairs
        local last = math.min(#pairs_list, read.next + (prices_budget or M.PRICES_PER_FRAME) - 1)
        for i = read.next, last do
            local p = pairs_list[i]
            local price = tonumber(p.store.info.GetAdjustedItemSellPrice(p.group.prefab)) or 0
            local by_store = read.prices[p.group.pid]
            if by_store == nil then
                by_store = {}
                read.prices[p.group.pid] = by_store
            end
            if price > 0 then by_store[p.store.id] = price end
        end
        read.next = last + 1
        if read.next <= #pairs_list then return false end
        read.pairs = nil
    end
    table.sort(read.groups, function(a, b)
        if a.lower_name ~= b.lower_name then return a.lower_name < b.lower_name end
        return a.pid < b.pid
    end)
    local lines, order = {}, {}
    for _, group in ipairs(read.groups) do
        group.variants = {}
        for _, v in ipairs(core.sorted_qualities(group.count_by_variant)) do
            local line = { key = M.line_key(group.pid, v), pid = group.pid, variant = v, label = group.labels[v],
                count = group.count_by_variant[v], group = group, }
            group.variants[#group.variants + 1] = line
            lines[line.key] = line
            order[#order + 1] = line
        end
    end
    read.result = { groups = read.groups, by_pid = read.by_pid, lines = lines, order = order, stores = read.stores,
        prices = read.prices, skipped = read.skipped, }
    read.phase = "done"
    return true
end

-- The stores of a read's result as allocate takes them, with the cash each has now (StoreInfo.Balance).
function M.alloc_stores(result)
    local out = {}
    for _, s in ipairs(result.stores) do
        local prices = {}
        for pid, by_store in pairs(result.prices) do prices[pid] = by_store[s.id] end
        out[#out + 1] = { id = s.id, balance = s.balance, prices = prices, }
    end
    return out
end

-- The sale -----------------------------------------------------------------------------------------------------

-- What the game would sell now of the item types in pids ({ [pid] = true }): { [pid] = { [variant] = n } } from one
-- call of CargoManager.GetSellableItemsFromSub, with the same variant split as the store's lines (store.item_record),
-- and each type's ItemPrefab.
local function count_now(cm, pids)
    local counts, prefabs = {}, {}
    for item in iter_clr(cm.GetSellableItemsFromSub()) do
        local prefab = item ~= nil and item.Prefab or nil
        local pid = prefab ~= nil and tostring(prefab.Identifier) or nil
        if pid ~= nil and pids[pid] then
            local rec = SBQ.store.item_record(item)
            if rec ~= nil then
                local by_variant = counts[pid]
                if by_variant == nil then
                    by_variant = {}
                    counts[pid] = by_variant
                end
                by_variant[rec.variant] = (by_variant[rec.variant] or 0) + 1
                prefabs[pid] = prefab
            end
        end
    end
    return counts, prefabs
end

-- How many of an item type the store screen's sub sell crate holds for a store (CargoManager.GetSubCrateItem,
-- CargoManager.cs:473).
local function crate_quantity(cm, info, prefab)
    local pi = cm.GetSubCrateItem(info, prefab)
    return pi ~= nil and (tonumber(pi.Quantity) or 0) or 0
end

-- SellItems also takes each quantity it sells off the store screen's sub sell crate (CargoManager.cs:347-357), though
-- a sale from the tablet never came from it: what the player had put in that crate (before: { [pid] = qty }) is put
-- back, up to the copies still sellable, with the game's own crate call (ModifyItemQuantityInSubSellCrate,
-- CargoManager.cs:562-585), so the store screen sells what it would have. Returns whether it put anything back.
local function restore_crate(cm, info, prefabs, pids, before)
    local any = false
    for _, q in pairs(before) do
        if q > 0 then any = true end
    end
    if not any then return false end
    local restored = false
    local left = count_now(cm, pids)
    for pid, q in pairs(before) do
        if q > 0 then
            local remaining = 0
            for _, n in pairs(left[pid] or {}) do remaining = remaining + n end
            local want = math.min(q, remaining)
            local now = crate_quantity(cm, info, prefabs[pid])
            if want > now then
                cm.ModifyItemQuantityInSubSellCrate(info.Identifier, prefabs[pid], want - now)
                restored = true
            end
        end
    end
    return restored
end

-- Sells the cart ({ [line key] = qty }) of a read's result (order: its lines, in order) now. Right before each store's
-- part the sellable items are read again and every quantity is clamped to the copies of that variant found and to the
-- store's cash (CargoManager.SellItems charges the quantity asked even when it finds fewer copies,
-- CargoManager.cs:308-342, and skips a whole entry the store cannot pay for, :309-312); one PurchasedItem per item type
-- and store (SellItems takes each entry's copies from the same list, so two entries of one type would sell the same
-- copies twice). Then SellItems on the sub tab through store.sell_steered, and in multiplayer the campaign state is sent
-- at once (Store.cs:2535-2536). needs_merchant: the SellNeedsMerchant switch. Returns { count (items the game recorded
-- as sold), money (what the stores paid: their Balance before less after), multiplayer, state (status's when it was not
-- "ok") }; an error raises after logging nothing (the caller logs it once and sells nothing more).
function M.sell(order, cart, needs_merchant)
    local state, ctx = M.status(needs_merchant)
    local summary = { count = 0, money = 0, multiplayer = Game.IsMultiplayer == true, state = state, }
    if state ~= "ok" then return summary end
    local cm = ctx.cm
    local pids, variants = {}, {}
    for _, line in ipairs(order) do
        local qty = cart[line.key]
        if type(qty) == "number" and qty > 0 then
            pids[line.pid] = true
            variants[line.key] = line.variant
        end
    end
    if next(pids) == nil then return summary end
    local counts, prefabs = count_now(cm, pids)
    local lines = M.clamp_lines(order, cart, counts)
    local stores = {}
    for _, info in ipairs(ctx.stores) do
        local entry = store_entry(info)
        entry.prices = {}
        for pid in pairs(pids) do
            local prefab = prefabs[pid]
            if prefab ~= nil then
                local price = tonumber(info.GetAdjustedItemSellPrice(prefab)) or 0
                if price > 0 then entry.prices[pid] = price end
            end
        end
        stores[#stores + 1] = entry
    end
    local plan = M.allocate(lines, stores)
    local by_id = {}
    for _, s in ipairs(stores) do by_id[s.id] = s end
    for n, store_id in ipairs(plan.store_order) do
        local s = by_id[store_id]
        if n > 1 then counts, prefabs = count_now(cm, pids) end
        local balance = tonumber(s.info.Balance) or 0
        local parts, kept = M.store_part(plan.by_store[store_id], variants, counts, s.prices, balance)
        if #kept > 0 then
            local items, choices = {}, {}
            for _, pid in ipairs(kept) do
                items[#items + 1] = PurchasedItem.__new(prefabs[pid], parts[pid].qty)
                choices[pid] = parts[pid].choice
            end
            local crate_before = {}
            for _, pid in ipairs(kept) do crate_before[pid] = crate_quantity(cm, s.info, prefabs[pid]) end
            local sold_before = count_of(cm.GetSoldItems(s.info.Identifier, false))
            local ok, err = SBQ.store.sell_steered(cm, s.info.Identifier, items, choices)
            if not ok then
                -- A sale the game made anyway (it ran unsteered) is still sent in multiplayer, so the server and the
                -- client agree on it; then the error stops everything else.
                if summary.multiplayer then
                    pcall(function()
                        if count_of(cm.GetSoldItems(s.info.Identifier, false)) > sold_before then
                            Game.Client.SendCampaignState()
                        end
                    end)
                end
                error(err, 0)
            end
            -- Sent at once, as the store screen does (Store.cs:2535-2536).
            if summary.multiplayer then Game.Client.SendCampaignState() end
            summary.count = summary.count + (count_of(cm.GetSoldItems(s.info.Identifier, false)) - sold_before)
            summary.money = summary.money + (balance - (tonumber(s.info.Balance) or 0))
            -- Then the store screen's crate put back. The server takes each client's sub crate as sent
            -- (server_MultiPlayerCampaign.cs:1208-1222; its SellItems never touches the crate, server_CargoManager.cs:
            -- 140-180) and sends it back to every client (MultiPlayerCampaign.cs:735-743), so a crate put back after
            -- the send is sent again, as the store screen sends each crate change (Store.cs:2359). A failure here is
            -- logged once and leaves the sale as made.
            local ok_crate, err_crate = pcall(function()
                if restore_crate(cm, s.info, prefabs, pids, crate_before) and summary.multiplayer then
                    Game.Client.SendCampaignState()
                end
            end)
            if not ok_crate then try("Sell.crate", function() error(err_crate, 0) end) end
        end
    end
    return summary
end

return M
