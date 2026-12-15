-- Quartermaster Sell: the window's Sell tab sells the sub's items to the docked outpost's stores without the store
-- screen. Pure planning (which store buys what, the cart clamped to what is sellable) plus the game calls: whether a
-- sale may be made now (status), a read of what the game would sell from the sub (new_read, read_step, spread over
-- frames) and the sale itself (sell), which goes through CargoManager.SellItems as the store screen's does
-- (Store.cs:2492-2536), its copies steered by store.lua (store.sell_steered). Client-side only. Loaded by tablet.lua via
-- dofile.
-- luacheck: read globals Quartermaster LuaUserData Character Game TextManager Submarine ItemPrefab

local SBQ = Quartermaster
local core = SBQ.core
local shared = SBQ.shared
local iter_clr = shared.iter_clr

local M = {}

-- Seconds between reads of the sellable items while the Sell tab is shown, at least; and the share of that time the
-- game's list call may take: the next read starts no sooner than LIST_SHARE times the last list call's duration after
-- the last read (50: the call takes about 2% of the time at most).
M.READ_INTERVAL = 2.0
M.LIST_SHARE = 50
-- A list call slower than this (seconds) is said once per load in the console.
M.SLOW_LIST = 0.010
-- Items one frame turns into records at most, and store prices one frame asks the game for at most; and the mod's own
-- time one frame's read may take (seconds, on M.clock): a frame stops once it has passed, after one item or price at
-- least.
M.ITEMS_PER_FRAME = 100
M.PRICES_PER_FRAME = 60
M.READ_BUDGET = 0.002
-- The mod's clock for the read's budget and the list call's time: MoonSharp's os.clock reads DateTime.UtcNow.
M.clock = os.clock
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
-- store, qty, price } } } }, total (money), count (items) }. It runs on every cart change, over every line in the
-- cart, so it is kept lean for MoonSharp (about 1 us an operation there): an item type's stores in price order are
-- worked out once per call, loops are numeric, and lists are filled with counters (t[#t + 1] = x is slow there once t
-- grows).
function M.allocate(lines, stores)
    local floor, max = math.floor, math.max
    local n_stores = #stores
    local cash = {}
    for i = 1, n_stores do cash[i] = max(0, floor(tonumber(stores[i].balance) or 0)) end
    local by_store, by_store_n, out_lines, used = {}, {}, {}, {}
    local out = { by_store = by_store, store_order = {}, lines = out_lines, total = 0, count = 0, }
    local candidates_of = {}
    local total, count = 0, 0
    for li = 1, #lines do
        local line = lines[li]
        local pid, key = line.pid, line.key
        local candidates = candidates_of[pid]
        if candidates == nil then
            -- The stores buying the item, best price first; equal prices: the store listed first.
            candidates = {}
            local n = 0
            for i = 1, n_stores do
                local prices = stores[i].prices
                local price = prices ~= nil and prices[pid] or nil
                if type(price) == "number" and price > 0 then
                    local j = n
                    while j > 0 and candidates[j].price < price do
                        candidates[j + 1] = candidates[j]
                        j = j - 1
                    end
                    candidates[j + 1] = { index = i, price = price, }
                    n = n + 1
                end
            end
            candidates_of[pid] = candidates
        end
        local remaining = max(0, floor(tonumber(line.qty) or 0))
        local parts, n_parts, got = {}, 0, 0
        for ci = 1, #candidates do
            if remaining <= 0 then break end
            local c = candidates[ci]
            local idx, price = c.index, c.price
            local take = floor(cash[idx] / price)
            if take > remaining then take = remaining end
            if take > 0 then
                cash[idx] = cash[idx] - take * price
                remaining = remaining - take
                local sid = stores[idx].id
                local list = by_store[sid]
                local k = 1
                if list == nil then
                    list = {}
                    by_store[sid] = list
                else
                    k = by_store_n[sid] + 1
                end
                by_store_n[sid] = k
                list[k] = { key = key, pid = pid, qty = take, price = price, }
                used[idx] = true
                n_parts = n_parts + 1
                parts[n_parts] = { store = sid, qty = take, price = price, }
                got = got + take
                total = total + take * price
                count = count + take
            end
        end
        out_lines[key] = { qty = got, short = remaining, parts = parts, }
    end
    out.total, out.count = total, count
    local n_order = 0
    for i = 1, n_stores do
        if used[i] then
            n_order = n_order + 1
            out.store_order[n_order] = stores[i].id
        end
    end
    return out
end

-- The cart's lines in the read's order, each clamped to the copies counts says are sellable ({ [pid] = { [variant] =
-- n } }) and to the cart's own quantity: never more than either. order: array of { key, pid, variant }; cart: { [key]
-- = qty }. Lines left at 0 are dropped.
function M.clamp_lines(order, cart, counts)
    local out, n = {}, 0
    for _, line in ipairs(order) do
        local want = cart[line.key]
        if type(want) == "number" and want > 0 then
            local by_variant = counts[line.pid]
            local have = by_variant ~= nil and by_variant[line.variant] or 0
            local qty = math.min(math.floor(want), have)
            if qty > 0 then
                n = n + 1
                out[n] = { key = line.key, pid = line.pid, variant = line.variant, qty = qty, }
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

-- Whether the crew's sub (Submarine.MainSub, Submarine.cs:151, LuaCs's Submarine static) is docked to the level's
-- outpost, directly or through docked craft: the level's outpost (Level.Loaded, Level.cs:410; StartOutpost,
-- Level.cs:488) is among the subs joined to it by docking ports
-- (Submarine.GetConnectedSubs, Submarine.cs:1436-1458: the sub and every sub docked to it, directly or through others,
-- refreshed each frame by Submarine.Update, :2182-2184). Subs are matched by their entity ID (Entity.ID, Entity.cs:35).
-- Where the player stands does not matter. Only the start outpost counts: status needs an outpost level
-- (IsLoadedFriendlyOutpost, Level.cs:552-557), whose one outpost is its start outpost, and such a level has no end
-- outpost (HasEndOutpost, Level.cs:4487-4495).
local function docked_to_outpost()
    local loaded = Level.Loaded
    local main = Submarine ~= nil and Submarine.MainSub or nil
    if loaded == nil or main == nil then return false end
    local start = loaded.StartOutpost
    if start == nil then return false end
    local id = start.ID
    for sub in iter_clr(main.GetConnectedSubs()) do
        if sub ~= nil and sub.ID == id then return true end
    end
    return false
end

-- Whether a sale may be made now, and where. needs_merchant: the SellNeedsMerchant switch. Returns a state and, when
-- it is "ok", the context { campaign, cm, location, stores = array of StoreInfo it may sell to, merchant_store (that
-- store's id, when the merchant rule applies), multiplayer }. States: "unavailable" (selling off: a failed install,
-- the store feature not installed, or an error during a sale), "campaign" (not in a campaign), "outpost" (not docked
-- at a friendly outpost with a store: docked_to_outpost), "permission" (a multiplayer client who may not sell the sub's
-- items), "merchant" (no merchant in reach while the merchant rule applies).
-- Multiplayer: the server refuses a sale unless a merchant is within 250 units or it allows remote campaign
-- interactions (server_MultiPlayerCampaign.cs:1075, :1798-1816; the client's own copy of that check is
-- MultiPlayerCampaign.HasCampaignInteractionAvailable, MultiPlayerCampaign.cs:1168-1187), and unless the player may
-- sell the sub's items (:1205). So a client applies the merchant rule whatever the switch says unless the server
-- allows remote interactions, and also needs the game's own check to pass.
function M.status(needs_merchant)
    if not available or SBQ.store == nil or SBQ.store.is_active() ~= true then return "unavailable", nil end
    local campaign = campaign_of()
    if campaign == nil then return "campaign", nil end
    if Level.IsLoadedFriendlyOutpost ~= true or not docked_to_outpost() then return "outpost", nil end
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
    return { ctx = ctx, describe = describe, phase = "list", items = nil, next = 1, groups = {}, n_groups = 0,
        by_pid = {}, skipped = 0, pairs = nil, prices = {}, stores = {}, list_time = nil, count = 0, }
end

local function add_record(read, item, pid, variant, label)
    local group = read.by_pid[pid]
    if group == nil then
        local prefab = item.Prefab
        local shown = read.describe(item, pid)
        group = { pid = pid, prefab = prefab, name = shown.name, lower_name = shown.name:lower(), icon = shown.icon,
            categories = shown.categories, total = 0, count_by_variant = {}, labels = {}, }
        read.by_pid[pid] = group
        read.n_groups = read.n_groups + 1
        read.groups[read.n_groups] = group
    end
    group.count_by_variant[variant] = (group.count_by_variant[variant] or 0) + 1
    if label ~= nil then group.labels[variant] = label end
    group.total = group.total + 1
end

-- One item of a read: its type and variant (store.item_variant, the store's lines' split) counted, or the item skipped
-- and counted when it throws.
local function read_item(read, store, item)
    read.count = read.count + 1
    local ok, pid, variant, label = pcall(store.item_variant, item)
    if not ok then
        read.skipped = read.skipped + 1
        try("Sell.record", function() error(pid, 0) end)
    elseif pid ~= nil then
        add_record(read, item, pid, variant, label)
    end
end

-- One frame of a read: the game's list (one call, its duration kept in read.list_time on M.clock), then items turned
-- into records, then prices (StoreInfo.GetAdjustedItemSellPrice, Location.cs:547-579: the game's own sell price; 0
-- when the store has no price for the item, Location.cs:549-556, so that store does not buy it), then the result.
-- A frame reads at most items_budget items (ITEMS_PER_FRAME) or prices_budget prices (PRICES_PER_FRAME), and stops
-- once M.clock reaches deadline (nil: no time limit), after one item or price at least.
-- Returns true once read.result is set ({ groups (by name, each with variants in pick order: { key, variant, label,
-- count }), by_pid, lines = { [key] = line }, order (every line in list order), stores (array of { id, info, name,
-- balance }), prices = { [pid] = { [store id] = price } }, skipped }). An item that throws is skipped and counted;
-- anything else that throws raises.
function M.read_step(read, items_budget, prices_budget, deadline)
    local store = SBQ.store
    local clock = M.clock
    if read.phase == "list" then
        -- The list the call builds for this read (CargoManager.cs:740, ToList) reaches Lua as a table (MoonSharp's
        -- IList conversion, ClrToScriptConversions.ObjectToDynValue): read where it is. An enumerator (a function) is
        -- pulled as the items are read; anything else is copied once.
        local started = clock()
        local list = read.ctx.cm.GetSellableItemsFromSub()
        read.list_time = clock() - started
        if type(list) == "table" then
            read.items = list
        elseif type(list) == "function" then
            read.items, read.pull = {}, list
        else
            local items, n = {}, 0
            for item in iter_clr(list) do
                n = n + 1
                items[n] = item
            end
            read.items = items
        end
        for i, info in ipairs(read.ctx.stores) do read.stores[i] = store_entry(info) end
        read.phase = "records"
        return false
    end
    if read.phase == "records" then
        local items = read.items
        local n = #items
        local last = read.next + (items_budget or M.ITEMS_PER_FRAME) - 1
        local i = read.next
        while i <= last do
            local item
            if i <= n then
                item = items[i]
            elseif read.pull ~= nil then
                item = read.pull()
                if item == nil then
                    read.pull = nil
                    break
                end
                items[i], n = item, i
            else
                break
            end
            if item ~= nil then read_item(read, store, item) end
            i = i + 1
            if deadline ~= nil and clock() >= deadline then break end
        end
        read.next = i
        if read.pull ~= nil or read.next <= n then return false end
        read.items = nil
        local pairs_list, n_pairs = {}, 0
        for _, group in ipairs(read.groups) do
            for _, s in ipairs(read.stores) do
                n_pairs = n_pairs + 1
                pairs_list[n_pairs] = { group = group, store = s, }
            end
        end
        read.pairs, read.n_pairs = pairs_list, n_pairs
        read.next = 1
        read.phase = "prices"
        return false
    end
    if read.phase == "prices" then
        local pairs_list = read.pairs
        local last = math.min(read.n_pairs, read.next + (prices_budget or M.PRICES_PER_FRAME) - 1)
        local i = read.next
        while i <= last do
            local p = pairs_list[i]
            local price = tonumber(p.store.info.GetAdjustedItemSellPrice(p.group.prefab)) or 0
            local by_store = read.prices[p.group.pid]
            if by_store == nil then
                by_store = {}
                read.prices[p.group.pid] = by_store
            end
            if price > 0 then by_store[p.store.id] = price end
            i = i + 1
            if deadline ~= nil and clock() >= deadline then break end
        end
        read.next = i
        if read.next <= read.n_pairs then return false end
        read.pairs = nil
    end
    table.sort(read.groups, function(a, b)
        if a.lower_name ~= b.lower_name then return a.lower_name < b.lower_name end
        return a.pid < b.pid
    end)
    local lines, order, n_order = {}, {}, 0
    for _, group in ipairs(read.groups) do
        group.variants = {}
        for k, v in ipairs(core.sorted_qualities(group.count_by_variant)) do
            local line = { key = M.line_key(group.pid, v), pid = group.pid, variant = v, label = group.labels[v],
                count = group.count_by_variant[v], group = group, }
            group.variants[k] = line
            lines[line.key] = line
            n_order = n_order + 1
            order[n_order] = line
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
-- each type's ItemPrefab, the records read (for the order's dry run before SellItems; each with its index in the
-- list), and the list as read ({ list (the items in order), n, skipped = { [pid] = true } for a type in pids with an
-- item item_record left out }), which the store's patch compares with the list SellItems gets (sell_part).
local function count_now(cm, pids)
    local counts, prefabs, records, n_records = {}, {}, {}, 0
    local seen = { list = {}, n = 0, skipped = {}, }
    local list, n = seen.list, 0
    for item in iter_clr(cm.GetSellableItemsFromSub()) do
        n = n + 1
        list[n] = item
        local prefab = item ~= nil and item.Prefab or nil
        local pid = prefab ~= nil and tostring(prefab.Identifier) or nil
        if pid ~= nil and pids[pid] then
            local rec = SBQ.store.item_record(item, pid)
            if rec ~= nil then
                local by_variant = counts[pid]
                if by_variant == nil then
                    by_variant = {}
                    counts[pid] = by_variant
                end
                by_variant[rec.variant] = (by_variant[rec.variant] or 0) + 1
                prefabs[pid] = prefab
                rec.index = n
                n_records = n_records + 1
                records[n_records] = rec
            else
                seen.skipped[pid] = true
            end
        end
    end
    seen.n = n
    return counts, prefabs, records, seen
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
-- CargoManager.cs:562-585), so the store screen sells what it would have. put.any is set before the first crate call,
-- so a put-back that throws part way still says it changed the crate.
local function restore_crate(cm, info, prefabs, pids, before, put)
    local any = false
    for _, q in pairs(before) do
        if q > 0 then any = true end
    end
    if not any then return end
    local left = count_now(cm, pids)
    for pid, q in pairs(before) do
        if q > 0 then
            local remaining = 0
            for _, n in pairs(left[pid] or {}) do remaining = remaining + n end
            local want = math.min(q, remaining)
            local now = crate_quantity(cm, info, prefabs[pid])
            if want > now then
                put.any = true
                cm.ModifyItemQuantityInSubSellCrate(info.Identifier, prefabs[pid], want - now)
            end
        end
    end
end

-- The campaign state sent to the server (Game.Client.SendCampaignState) after a sale the game counted. A send that
-- throws sets summary.send_failed and raises with its cause, so the sale stops as for any error.
local function send_sale(summary, after)
    local sent, why = pcall(function() Game.Client.SendCampaignState() end)
    if sent then return end
    summary.send_failed = true
    error((after ~= nil and (after .. "; then ") or "") .. "the sale could not be sent to the server ("
        .. (tostring(why):match("^[^\r\n]*") or "") .. ")", 0)
end

-- One store's part of a sale (s: its entry; parts, kept: store_part's), sold now through store.sell_steered, its
-- count, money and lines added to summary. Before SellItems the order the store's patch gives the copies
-- (core.order_items_for_sale, as store.lua's handle_get_sellable_after runs it inside SellItems) is worked out on the
-- copies just read of this part's item types (records; no extra game call): one that throws raises before the game
-- sells anything. That order is handed to the patch (the plan: seen, count_now's list as read, and which of its items
-- it orders), which uses it as it is when SellItems gets the same list, instead of ordering the same copies again;
-- with no plan (an item of these types that item_record left out, which the patch would order) it orders them itself.
-- An error after SellItems sold something raises once that is counted; in multiplayer such a sale is sent once first.
-- A send that fails stops the sale too (send_sale).
local function sell_part(cm, s, parts, kept, prefabs, pids, records, seen, balance, summary)
    local items, choices, targets = {}, {}, {}
    for i, pid in ipairs(kept) do
        items[i] = PurchasedItem.__new(prefabs[pid], parts[pid].qty)
        choices[pid] = parts[pid].choice
        targets[pid] = parts[pid].qty
    end
    local part_records, n_part = {}, 0
    local taken = {}
    for _, rec in ipairs(records) do
        if targets[rec.prefab_id] ~= nil then
            n_part = n_part + 1
            part_records[n_part] = rec
            taken[rec.index] = true
        end
    end
    local ok_order, ordered, chosen = pcall(core.order_items_for_sale, part_records, targets, choices)
    if not ok_order then
        error("the copies could not be put in the order picked (" .. (tostring(ordered):match("^[^\r\n]*") or "")
            .. "), so " .. s.id .. " sold nothing", 0)
    end
    local plan = { list = seen.list, n = seen.n, taken = taken, ordered = ordered, chosen = chosen, }
    for pid in pairs(targets) do
        if seen.skipped[pid] then plan = nil break end
    end
    local crate_before = {}
    for _, pid in ipairs(kept) do crate_before[pid] = crate_quantity(cm, s.info, prefabs[pid]) end
    local sold_before = count_of(cm.GetSoldItems(s.info.Identifier, false))
    local ok, err = SBQ.store.sell_steered(cm, s.info.Identifier, items, choices, plan)
    -- What the game recorded as sold since (its new SoldItems, CargoManager.cs:322-336), counted per item type; each
    -- type's copies credited to its lines in pick order (the order SellItems takes them in, core.order_items_for_sale),
    -- so a sale that stopped after some entries credits only the lines that sold.
    local function count_sold()
        local sold, by_pid, i = 0, {}, 0
        for si in iter_clr(cm.GetSoldItems(s.info.Identifier, false)) do
            i = i + 1
            if i > sold_before then
                sold = sold + 1
                local prefab = si ~= nil and si.ItemPrefab or nil
                local pid = prefab ~= nil and tostring(prefab.Identifier) or nil
                if pid ~= nil then by_pid[pid] = (by_pid[pid] or 0) + 1 end
            end
        end
        if sold <= 0 then return 0 end
        summary.count = summary.count + sold
        summary.money = summary.money + (balance - (tonumber(s.info.Balance) or 0))
        for _, pid in ipairs(kept) do
            local left = by_pid[pid] or 0
            local choice = parts[pid].choice
            for _, v in ipairs(core.sorted_qualities(choice)) do
                if left <= 0 then break end
                local n = math.min(choice[v], left)
                left = left - n
                local key = M.line_key(pid, v)
                summary.sold[key] = (summary.sold[key] or 0) + n
            end
        end
        return sold
    end
    if not ok then
        -- A sale the game made anyway (it ran unsteered, or its copies were not all marked for the server) is sent
        -- once in multiplayer, so the server learns of it; then the error stops everything else: nothing more is sent
        -- or sold (no crate put back, no further store).
        local ok_count, sold = pcall(count_sold)
        if ok_count and sold > 0 and summary.multiplayer then
            send_sale(summary, tostring(err):match("^[^\r\n]*") or "")
        end
        error(err, 0)
    end
    -- Counted first, so a send that throws still leaves what sold in the summary; then sent at once, as the store
    -- screen does (Store.cs:2535-2536), a failed send stopping the sale (send_sale).
    count_sold()
    if summary.multiplayer then send_sale(summary) end
    -- Then the store screen's crate put back. The server takes each client's sub crate as sent
    -- (server_MultiPlayerCampaign.cs:1208-1222; its SellItems never touches the crate, server_CargoManager.cs:140-180)
    -- and sends it back to every client (MultiPlayerCampaign.cs:735-743), so a crate put back after the send is sent
    -- again, as the store screen sends each crate change (Store.cs:2359), whenever anything was put back, a put-back
    -- that failed part way included. A failure here is logged once and leaves the sale as made.
    local put = { any = false, }
    local ok_crate, err_crate = pcall(restore_crate, cm, s.info, prefabs, pids, crate_before, put)
    if put.any and summary.multiplayer then try("Sell.crate", function() Game.Client.SendCampaignState() end) end
    if not ok_crate then try("Sell.crate", function() error(err_crate, 0) end) end
end

-- Sells the cart ({ [line key] = qty }) of a read's result (order: its lines, in order) now. Right before each store's
-- part the sellable items are read again and every quantity is clamped to the copies of that variant found and to the
-- store's cash (CargoManager.SellItems charges the quantity asked even when it finds fewer copies,
-- CargoManager.cs:308-342, and skips a whole entry the store cannot pay for, :309-312); one PurchasedItem per item type
-- and store (SellItems takes each entry's copies from the same list, so two entries of one type would sell the same
-- copies twice). Then SellItems on the sub tab through store.sell_steered (sell_part), and in multiplayer the campaign
-- state is sent at once (Store.cs:2535-2536). needs_merchant: the SellNeedsMerchant switch. Returns { count (items the
-- game recorded as sold), money (what the stores paid: their Balance before less after), sold ({ [line key] = qty }
-- asked of the stores that sold), multiplayer, state (status's when it was not "ok"), error (why the sale stopped part
-- way, nil when it did not; what sold before is in the rest), send_failed (true when a sale the game counted could not
-- be sent to the server) }; status raising raises (nothing sold). The caller logs an error once and sells nothing more.
-- quote (optional, the yes/no box's: { count, total }): the cart spread over the stores as they are now (the first
-- read, before any sale or send) must cover quote.count copies for quote.total or more, else nothing is sold and state
-- is "offer".
function M.sell(order, cart, needs_merchant, quote)
    local state, ctx = M.status(needs_merchant)
    local summary = { count = 0, money = 0, sold = {}, multiplayer = Game.IsMultiplayer == true, state = state,
        error = nil, }
    if state ~= "ok" then return summary end
    local ok, err = pcall(function()
        local cm = ctx.cm
        local pids, variants = {}, {}
        for _, line in ipairs(order) do
            local qty = cart[line.key]
            if type(qty) == "number" and qty > 0 then
                pids[line.pid] = true
                variants[line.key] = line.variant
            end
        end
        if next(pids) == nil then return end
        local counts, prefabs, records, seen = count_now(cm, pids)
        local lines = M.clamp_lines(order, cart, counts)
        local stores = {}
        for i, info in ipairs(ctx.stores) do
            local entry = store_entry(info)
            entry.prices = {}
            for pid in pairs(pids) do
                local prefab = prefabs[pid]
                if prefab ~= nil then
                    local price = tonumber(info.GetAdjustedItemSellPrice(prefab)) or 0
                    if price > 0 then entry.prices[pid] = price end
                end
            end
            stores[i] = entry
        end
        local plan = M.allocate(lines, stores)
        if quote ~= nil and (plan.count < quote.count or plan.total < quote.total) then
            summary.state = "offer"
            return
        end
        local by_id = {}
        for _, s in ipairs(stores) do by_id[s.id] = s end
        for n, store_id in ipairs(plan.store_order) do
            local s = by_id[store_id]
            if n > 1 then counts, prefabs, records, seen = count_now(cm, pids) end
            local balance = tonumber(s.info.Balance) or 0
            local parts, kept = M.store_part(plan.by_store[store_id], variants, counts, s.prices, balance)
            if #kept > 0 then sell_part(cm, s, parts, kept, prefabs, pids, records, seen, balance, summary) end
        end
    end)
    if not ok then summary.error = err end
    return summary
end

-- Suggest -----------------------------------------------------------------------------------------------------
-- The Sell tab's Suggest button fills the cart with surplus crafting materials: of each item type with the Material
-- category that the game's fabrication recipes use, every copy aboard above a keep level, capped at the copies the
-- store would sell. Aboard is the copies on the Sell list now plus the others aboard as the window's latest Manifest
-- count found them (docked same-team craft, the crew, places the store does not sell from; tablet.lua's
-- suggest.aboard): those count toward what is kept, and a sale lowers it at the next read. N, the recipes that use a
-- type (by its identifier or by a tag it has, each recipe counted once per type), sets the level: N >= 40 keeps 64,
-- 20 to 39 keeps 32, 9 to 19 keeps 16, 1 to 8 keeps 8; a type no recipe uses is never suggested. The keep setting
-- scales it (Less: half, More: double, rounded up). The recipes are read once per load (new_recipe_scan, recipe_scan_step).

M.SUGGEST_TIERS = { { min = 40, keep = 64, }, { min = 20, keep = 32, }, { min = 9, keep = 16, }, { min = 1, keep = 8, }, }
M.SUGGEST_SCALES = { Less = 0.5, Normal = 1, More = 2, }
-- Item types one frame of the recipe scan reads at most, and the mod's time one frame of it may take (seconds, on
-- M.clock): a frame stops once it has passed, after one item type at least.
M.SCAN_PER_FRAME = 50
M.SCAN_BUDGET = 0.002
-- FabricationRecipe (FabricationRecipe.cs:11) is not registered by LuaCs; its two required-item classes are
-- (DefaultLuaRegistrar.cs:157-158), registered again here at no cost.
M.RECIPE_CLASS = "Barotrauma.FabricationRecipe"
M.BY_IDENTIFIER_CLASS = "Barotrauma.FabricationRecipe+RequiredItemByIdentifier"
M.BY_TAG_CLASS = "Barotrauma.FabricationRecipe+RequiredItemByTag"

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

-- A type's suggestion ({ [variant] = qty }) from its sellable copies (count_by_variant, total of them): its copies
-- aboard above keep (none when keep is nil), at most the sellable copies, taken lowest variant first as the row picker
-- does (core.reconcile_choice, from an empty cart, which takes no more than count_by_variant has). aboard: every copy
-- aboard (tablet.lua's suggest.aboard); the sellable copies when nil or fewer.
function M.suggest_choice(count_by_variant, total, keep, aboard)
    if keep == nil then return {} end
    return core.reconcile_choice(count_by_variant, {}, math.max(0, math.max(aboard or total, total) - keep)) or {}
end

local function lower_id(id)
    return string.lower(tostring(id))
end

-- A new scan of the game's recipes. is_material(prefab): whether the type has the Material category. Reaches every
-- item type through ItemPrefab.Prefabs (the LuaCs ItemPrefab static, DefaultLib/LibShared.lua:82; a PrefabCollection
-- LuaCs registers, DefaultLuaRegistrar.cs:196): its GetEnumerator (PrefabCollection.cs:547) returns an enumerator of
-- no registered type, which MoonSharp hands over as a callable iterator (ClrToScriptConversions.EnumerationToDynValue,
-- EnumerableWrapper's __call), so the scan takes one type per call, a frame at a time.
function M.new_recipe_scan(is_material)
    for _, name in ipairs({ M.RECIPE_CLASS, M.BY_IDENTIFIER_CLASS, M.BY_TAG_CLASS, }) do LuaUserData.RegisterType(name) end
    return {
        next_prefab = ItemPrefab.Prefabs.GetEnumerator(),
        is_material = is_material,
        reading = true,
        recipes = 0,
        by_id = {}, -- lower-case identifier -> { recipe numbers }
        by_tag = {}, -- lower-case tag -> { recipe numbers }
        materials = {}, -- { { pid (lower case), tags = { lower-case tags } } }
        mi = 1,
        counts = {}, -- lower-case identifier -> N, for every Material type
        prefabs = 0,
        done = false,
    }
end

local function index_recipe(scan, recipe)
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
    scan.recipes = scan.recipes + 1
    local r = scan.recipes
    for id in pairs(ids) do
        local list = scan.by_id[id] or {}
        list[#list + 1] = r
        scan.by_id[id] = list
    end
    for tag in pairs(tags) do
        local list = scan.by_tag[tag] or {}
        list[#list + 1] = r
        scan.by_tag[tag] = list
    end
end

local function read_prefab(scan, prefab)
    scan.prefabs = scan.prefabs + 1
    -- ItemPrefab.FabricationRecipes (ItemPrefab.cs:240), an ImmutableDictionary of no registered type: an IDictionary,
    -- which MoonSharp turns into a table keyed by recipe hash (ClrToScriptConversions.cs:135-137).
    for _, recipe in pairs(prefab.FabricationRecipes) do index_recipe(scan, recipe) end
    if scan.is_material(prefab) then
        -- ItemPrefab.Tags (ItemPrefab.cs:280; the tags attribute, ItemPrefab.cs:1055-1064), an ImmutableHashSet: a
        -- callable iterator, as above. A recipe's tag matches a type that has it (RequiredItemByTag.ItemPrefabs,
        -- FabricationRecipe.cs:146).
        local tags = {}
        for tag in iter_clr(prefab.Tags) do tags[#tags + 1] = lower_id(tag) end
        scan.materials[#scan.materials + 1] = { pid = lower_id(prefab.Identifier), tags = tags, }
    end
end

local function count_material(scan, m)
    local seen, n = {}, 0
    local function add(list)
        for _, r in ipairs(list or {}) do
            if not seen[r] then
                seen[r] = true
                n = n + 1
            end
        end
    end
    add(scan.by_id[m.pid])
    for _, tag in ipairs(m.tags) do add(scan.by_tag[tag]) end
    scan.counts[m.pid] = n
end

-- One frame of the scan: at most SCAN_PER_FRAME item types read, then the Material types counted, stopping once
-- M.clock reaches deadline (nil: no time limit), after one item type at least. Returns whether it is done; scan.counts
-- then holds N for every Material type (lower-case identifier).
function M.recipe_scan_step(scan, deadline)
    local clock = M.clock
    local n = 0
    while scan.reading do
        if n > 0 and (n >= M.SCAN_PER_FRAME or (deadline ~= nil and clock() >= deadline)) then return false end
        local prefab = scan.next_prefab()
        if prefab == nil then
            scan.reading = false
        else
            read_prefab(scan, prefab)
            n = n + 1
        end
    end
    while scan.mi <= #scan.materials do
        if n > 0 and deadline ~= nil and clock() >= deadline then return false end
        count_material(scan, scan.materials[scan.mi])
        scan.mi = scan.mi + 1
        n = n + 1
    end
    scan.done = true
    return true
end

return M
