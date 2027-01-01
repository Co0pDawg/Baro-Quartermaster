-- Quartermaster Buy: the window's Buy tab buys from every store at the docked outpost without the store screen. Pure
-- planning (each store's line for an item type, cheapest first; the cart's caps; where the goods go) plus the game
-- calls: whether a purchase may be made now (status), a read of what the stores sell, spread over frames (new_read,
-- read_step: the store screen's own list, Store.cs RefreshStoreBuyList, 1115-1202), and the purchase itself (buy),
-- which goes through CargoManager.PurchaseItems as the store screen's does (Store.cs:2409-2484), one call per store.
-- Bought for the cargo room in single player, the game's delivery to the character is turned to the sub's cargo room
-- (the redirect, a patch on CargoManager.DeliverItemsToCharacter that does nothing outside this mod's own purchase).
-- Where the crew is and which stores it may reach are outpost.lua's checks. Nothing here depends on selling or on the
-- store feature. Client-side only. Loaded by buy_tab.lua via dofile.
-- luacheck: read globals Quartermaster LuaUserData Character Game Submarine Hook

local SBQ = Quartermaster
local shared = SBQ.shared
local iter_clr = shared.iter_clr
local outpost = dofile(SBQ.Path .. "/Lua/outpost.lua")

local M = {}

-- Seconds between reads of the stores while the Buy tab is shown, at least.
M.READ_INTERVAL = 2.0
-- Stock entries one frame reads at most, and the mod's own time one frame's read may take (seconds, on M.clock): a
-- frame stops once it has passed, after one unit of work at least (a store begun, a stock entry walked, an entry read, an
-- item type's lines sorted). An entry is about six game calls (CanBeBoughtFrom, CanCharacterBuy, GetPurchasedItemCount,
-- GetBuyCrateItem, GetAdjustedItemBuyPrice, the faction lookups), and the price walks every crew member's stats
-- (Location.cs:510-522).
M.ENTRIES_PER_FRAME = 40
M.READ_BUDGET = 0.002
-- The mod's clock for the read's budget: MoonSharp's os.clock reads DateTime.UtcNow.
M.clock = os.clock
-- In multiplayer one item type bought at one store with one delivery is one merged entry (CargoManager.PurchaseItems,
-- CargoManager.cs:610-622), sent as a ranged integer 0 to 100 (MultiPlayerCampaign.WriteItems, MultiPlayerCampaign.cs:
-- 1409; CargoManager.MaxQuantity, CargoManager.cs:81): never more than this in all for the round.
M.MP_MAX_QUANTITY = 100
-- The redirect's patch (its identifier, so a reload replaces it) and the method it patches. DeliverItemsToCharacter
-- has one overload (CargoManager.cs:1031), so the patch names no parameter types: LuaCs resolves each named type with
-- PluginManagementService.GetType, which leaves interfaces out by default (PluginManagementService.cs:308-318), so
-- IEnumerable<PurchasedItem> could not be named (LuaPatcherService.ResolveMethod, :528-536).
M.PATCH_ID = "Quartermaster.buy.deliver"
M.CARGO_MANAGER_CLASS = "Barotrauma.CargoManager"
M.PATCH_METHOD = "DeliverItemsToCharacter"
-- The delivery settings' values (BuyDelivery), and the default.
M.DELIVERY_MODES = { Cargo = true, Departure = true, Me = true, }
M.DEFAULT_DELIVERY = "Cargo"
-- The types a purchase reaches: the outpost checks' (outpost.TYPES), the store and its stock (Location+StoreInfo,
-- PurchasedItem), the item type and its price (ItemPrefab, PriceInfo), the campaign and its cargo (CampaignMode,
-- CargoManager).
M.TYPES = {
    "Barotrauma.Location+StoreInfo",
    "Barotrauma.ItemPrefab",
    "Barotrauma.PriceInfo",
    "Barotrauma.PurchasedItem",
    "Barotrauma.CampaignMode",
    "Barotrauma.CargoManager",
}

-- Module state (reset on install) ------------------------------------------------------------------------------

local try = function(_, fn) return fn() end
local available = false
local PurchasedItem = nil -- static Barotrauma.PurchasedItem (its constructors)
local CargoManager = nil -- static Barotrauma.CargoManager (HasUnlockedStoreItem, DeliverItemsToSub, DeliverItemsToCharacter)
local CampaignMode = nil -- static Barotrauma.CampaignMode (AllowImmediateItemDelivery)
local patch_ok = false -- the redirect's patch is installed
-- The purchase in progress that the redirect turns to the cargo room ({ handling, went = { cargo, me, partial }, error }), set
-- only around this mod's own PurchaseItems call for the cargo room in single player; nil otherwise, so the patch does
-- nothing at all.
local redirect = nil

-- Pure planning ------------------------------------------------------------------------------------------------

-- A cart line's key: the item type and the store.
function M.line_key(pid, store_id)
    return pid .. "\1" .. store_id
end

-- x rounded to the nearest whole number, halves to the even one, as MathF.Round does (MidpointRounding.ToEven), which
-- the store's reputation check uses (Store.cs:1110).
function M.round_half_even(x)
    local f = math.floor(x)
    local d = x - f
    if d > 0.5 then return f + 1 end
    if d < 0.5 then return f end
    if f % 2 == 0 then return f end
    return f + 1
end

-- An identifier as this file compares them: lower case (Identifier compares case-insensitively).
local function lower_id(id)
    return string.lower(tostring(id))
end

-- The reputation an item type needs at a store, as the store screen decides it (Store.GetReputationRequirementFaction
-- and ReputationRequirementsMet, Store.cs:1070-1113; private, so written again here). reqs: the price's MinReputation
-- as a list of { key (the game's own key), id (lower case), value }, in the dictionary's order; own: the store's
-- merchant or location faction (StoreInfo.GetMerchantOrLocationFactionIdentifier, Location.cs:586-591); faction and
-- secondary: the location's factions (nil when none), all lower case. reputation_of(key): the campaign's reputation
-- with that faction (CampaignMode.GetReputation(Identifier), CampaignMode.cs:1995). Returns nil when the requirement
-- is met (or there is none), else { faction (the key the game would check, or own), need (the reputation needed, nil
-- when the price names none for that faction) }.
function M.reputation_shortfall(reqs, own, faction, secondary, reputation_of)
    if #reqs == 0 then return nil end
    -- The merchant's or the location's faction when the price names it, else the first of the price's factions that is
    -- the location's own or its secondary one, else the merchant's or the location's (Store.cs:1072-1093).
    local chosen = nil
    for _, r in ipairs(reqs) do
        if r.id == own then
            chosen = r
            break
        end
    end
    if chosen == nil then
        for _, r in ipairs(reqs) do
            if r.id == faction or r.id == secondary then
                chosen = r
                break
            end
        end
    end
    -- No value for the faction checked: not met (Store.cs:1108-1112).
    if chosen == nil then return { faction = own, need = nil, } end
    if M.round_half_even(tonumber(reputation_of(chosen.key)) or 0) >= chosen.value then return nil end
    return { faction = chosen.id, need = chosen.value, }
end

-- How many of a line may be in the cart: none while its store's reputation is not met, else what the store has left,
-- and in multiplayer no more than MP_MAX_QUANTITY with what was bought this round with the same delivery (immediate:
-- the delivery's DeliverImmediately).
function M.line_max(line, multiplayer, immediate)
    if line.rep ~= nil then return 0 end
    local max = line.available
    if multiplayer then
        local bought = line.bought ~= nil and line.bought[immediate == true] or 0
        max = math.min(max, math.max(0, M.MP_MAX_QUANTITY - bought))
    end
    return max
end

-- Where a purchase goes: mode (the BuyDelivery setting: Cargo, Departure or Me; another counts as Cargo), multiplayer,
-- immediate_allowed (CampaignMode.AllowImmediateItemDelivery, CampaignMode.cs:364-375) and redirect_ok (the redirect's
-- patch is installed). Returns { immediate (each PurchasedItem's DeliverImmediately), redirect (the redirect turns the
-- delivery to the cargo room), where ("cargo": the cargo room now; "departure": the cargo room when the next round
-- starts, CargoManager.CreatePurchasedItems, CargoManager.cs:703-714; "me": the player's inventory now), why (when it is
-- not what the setting asks: "server", immediate delivery not allowed; "multiplayer", only the server creates items;
-- "redirect", the patch is not installed) }. With no controlled character nothing is bought (status: "character").
function M.delivery(mode, multiplayer, immediate_allowed, redirect_ok)
    if mode == "Departure" then return { immediate = false, redirect = false, where = "departure", } end
    if mode == "Me" then
        if immediate_allowed then return { immediate = true, redirect = false, where = "me", } end
        return { immediate = false, redirect = false, where = "departure", why = "server", }
    end
    if multiplayer then return { immediate = false, redirect = false, where = "departure", why = "multiplayer", } end
    if not redirect_ok then return { immediate = false, redirect = false, where = "departure", why = "redirect", } end
    return { immediate = true, redirect = true, where = "cargo", }
end

-- An item type's quantity in the cart: the sum of its lines.
function M.row_qty(group, cart)
    local n = 0
    local lines = group.lines
    for i = 1, group.n_lines do n = n + (cart[lines[i].key] or 0) end
    return n
end

-- An item type's quantity as a whole set to qty (its row's picker), each line within max_of(line): more taken from
-- the cheapest store first, then the next (group.lines is cheapest first); fewer taken off the dearest first. Returns {
-- [key] = qty } for each line that changes (0: out of the cart).
function M.set_row(group, cart, qty, max_of)
    local lines, n = group.lines, group.n_lines
    local changes = {}
    local have = M.row_qty(group, cart)
    if qty > have then
        local add = qty - have
        for i = 1, n do
            if add <= 0 then break end
            local line = lines[i]
            local now = cart[line.key] or 0
            local room = math.max(0, max_of(line) - now)
            local take = math.min(room, add)
            if take > 0 then
                changes[line.key] = now + take
                add = add - take
            end
        end
    elseif qty < have then
        local drop = have - qty
        for i = n, 1, -1 do
            if drop <= 0 then break end
            local line = lines[i]
            local now = cart[line.key] or 0
            local take = math.min(now, drop)
            if take > 0 then
                changes[line.key] = now - take
                drop = drop - take
            end
        end
    end
    return changes
end

-- The cart's count and total for a read's lines: { count, total }; a line the read has not is left out.
function M.cart_total(cart, lines)
    local count, total = 0, 0
    for key, qty in pairs(cart) do
        local line = lines[key]
        if line ~= nil and qty > 0 then
            count = count + qty
            total = total + qty * line.price
        end
    end
    return { count = count, total = total, }
end

-- Suggest's fill: the copies of each item type it fills to buy, within budget. wants: an array of { pid, keep (its
-- desired amount or recommended level), aboard (below keep), n (the recipes that use it), group (buy.read_step's: lines cheapest first) };
-- max_of(line): how many of a line may be in the cart. One copy at a time goes to the type with the lowest
-- (aboard + filled) / keep (ties: more recipes, then identifier), from its cheapest line with room; a type reaches
-- its target, runs out of lines with room, or has its next copy cost more than the budget left, and is passed over for
-- good (the others go on). Spread over frames: new_suggest_fill, then suggest_fill_step until it returns true; job.result
-- is then { alloc = { [line key] = qty }, spent, short (a copy did not fit the budget) }.
function M.new_suggest_fill(wants, max_of, budget)
    local job = { states = {}, heap = {}, size = 0, left = budget, max_of = max_of,
        result = { alloc = {}, spent = 0, short = false, }, done = false, }
    local n_states = 0
    for i = 1, #wants do
        local w = wants[i]
        if w.keep ~= nil and w.keep > 0 and w.aboard < w.keep then
            n_states = n_states + 1
            job.states[n_states] = { w = w, filled = 0, li = 0, room = 0, }
        end
    end
    -- Everything up to the levels within the budget: no copy is ever passed over, so the order does not matter and
    -- the job is done at once.
    local cost, takes, n_takes = 0, {}, 0
    for i = 1, n_states do
        local w = job.states[i].w
        local lines, need = w.group.lines, w.keep - w.aboard
        for li = 1, w.group.n_lines do
            if need <= 0 then break end
            local k = math.min(math.max(max_of(lines[li]), 0), need)
            if k > 0 then
                cost = cost + k * lines[li].price
                need = need - k
                n_takes = n_takes + 1
                takes[n_takes] = { key = lines[li].key, k = k, }
            end
        end
    end
    if cost <= budget then
        local alloc = job.result.alloc
        for i = 1, n_takes do
            local t = takes[i]
            alloc[t.key] = (alloc[t.key] or 0) + t.k
        end
        job.result.spent = cost
        job.done = true
        return job
    end
    for i = 1, n_states do
        job.size = job.size + 1
        job.heap[job.size] = job.states[i]
    end
    job.sorted = false
    return job
end

-- Whether material a comes before b: the lower share of its level filled, then more recipes, then identifier.
local function fill_before(a, b)
    local x = (a.w.aboard + a.filled) * b.w.keep
    local y = (b.w.aboard + b.filled) * a.w.keep
    if x ~= y then return x < y end
    if a.w.n ~= b.w.n then return a.w.n > b.w.n end
    return a.w.pid < b.w.pid
end

local function fill_sift_down(heap, size, i)
    while true do
        local l, r, m = 2 * i, 2 * i + 1, i
        if l <= size and fill_before(heap[l], heap[m]) then m = l end
        if r <= size and fill_before(heap[r], heap[m]) then m = r end
        if m == i then return end
        heap[i], heap[m] = heap[m], heap[i]
        i = m
    end
end

-- One frame of the fill: copies given out until it is done or M.clock reaches deadline (nil: no time limit), after one
-- copy at least. Returns whether it is done.
function M.suggest_fill_step(job, deadline)
    if job.done then return true end
    local heap, max_of, result = job.heap, job.max_of, job.result
    local alloc = result.alloc
    if not job.sorted then
        for i = math.floor(job.size / 2), 1, -1 do fill_sift_down(heap, job.size, i) end
        job.sorted = true
    end
    local clock = M.clock
    local n = 0
    while job.size > 0 do
        if n > 0 and deadline ~= nil and clock() >= deadline then return false end
        n = n + 1
        local st = heap[1]
        -- Its cheapest line with room (lines cheapest first; a line once full stays full).
        local lines, n_lines = st.w.group.lines, st.w.group.n_lines
        while st.room <= 0 and st.li < n_lines do
            st.li = st.li + 1
            st.room = max_of(lines[st.li])
        end
        local line = st.room > 0 and lines[st.li] or nil
        local drop = line == nil
        if line ~= nil and line.price > job.left then
            result.short, drop = true, true
        end
        if not drop then
            alloc[line.key] = (alloc[line.key] or 0) + 1
            st.room, st.filled = st.room - 1, st.filled + 1
            result.spent = result.spent + line.price
            job.left = job.left - line.price
            drop = st.w.aboard + st.filled >= st.w.keep
        end
        if drop then
            heap[1] = heap[job.size]
            heap[job.size] = nil
            job.size = job.size - 1
        end
        if job.size > 0 then fill_sift_down(heap, job.size, 1) end
    end
    job.done = true
    return true
end

-- The fill in one go (new_suggest_fill and suggest_fill_step with no time limit): its result.
function M.suggest_fill(wants, max_of, budget)
    local job = M.new_suggest_fill(wants, max_of, budget)
    while not M.suggest_fill_step(job, nil) do end
    return job.result
end

-- Game calls ---------------------------------------------------------------------------------------------------

local function first_line(err)
    return tostring(err):match("^[^\r\n]*") or ""
end

-- The redirect (Before on CargoManager.DeliverItemsToCharacter): inert unless this mod's purchase for the cargo room is
-- in progress (redirect set). Then the items the game would hand to the character are handed to the game's own
-- delivery to the sub (CargoManager.DeliverItemsToSub(items, Submarine.MainSub, cargoManager), CargoManager.cs:972-1029)
-- and the original is skipped (ptable.PreventExecution): payment, stock, saving and ID cards stay the game's, and the
-- next round does not spawn them again (CreatePurchasedItems skips DeliverImmediately entries, CargoManager.cs:703-714).
-- The items (a LINQ iterator that Lua can walk once and cannot hand back) are collected into a table first. Nothing
-- spawned by the sub's delivery (it raised before its first item, or returned at once: no cargo or human waypoint, no
-- hull; every item's Delivered still false) lets the original run, so the player still gets what was paid for. One
-- that raised part way: the items whose Delivered is still false go to the character (the game's own call, which this
-- patch lets through while it handles one), and the error is logged. A Delivered item is never delivered again, which
-- leaves one case where a paid item can be lost: the sub's delivery marks an entry delivered before it spawns that
-- entry's copies (CargoManager.cs:1006-1008), so the last entry it marked before raising may be missing copies. That
-- is logged by name and said on screen (went.partial), not delivered again (it could then be had twice).
-- st: what the delivery got to ({ items, n, sub (the sub's delivery was called), took (it took something: the original
-- is skipped), to_me (what it left was handed to the character) }), for on_deliver_to_character when this raises.
local function redirect_delivery(r, ptable, st)
    local items = st.items
    for item in iter_clr(ptable["itemsToSpawn"]) do
        if item ~= nil then
            st.n = st.n + 1
            items[st.n] = item
        end
    end
    local n = st.n
    if n == 0 then return end
    st.cm = ptable["cargoManager"]
    r.handling = true
    st.sub = true
    local ok, res = pcall(function() return CargoManager.DeliverItemsToSub(items, Submarine.MainSub, st.cm) end)
    r.handling = false
    if ok and res ~= nil then
        local ni = SBQ.tablet ~= nil and SBQ.tablet.new_items or nil
        if ni ~= nil and ni.credit_delivery ~= nil then
            local ok_credit, err_credit = pcall(ni.credit_delivery, res, items)
            if not ok_credit then SBQ.tablet.log_error_once("new_items.credit_delivery", err_credit) end
        end
    end
    local err = ok and nil or res
    local left, n_left = {}, 0
    for i = 1, n do
        if items[i].Delivered ~= true then
            n_left = n_left + 1
            left[n_left] = items[i]
        end
    end
    if n_left == n then
        -- Nothing spawned: the original delivers all of it to the character.
        r.went.me = true
        if not ok then
            r.error = "the cargo room delivery failed before its first item (" .. first_line(err)
                .. "); the goods went to you instead"
        end
        return
    end
    -- The sub's delivery (and the character's, for what it left) hands out every item: the original would hand them
    -- out again. Set before anything else can raise.
    ptable.PreventExecution = true
    st.took = true
    r.went.cargo = true
    if not ok then
        local last = nil
        for i = 1, n do
            if items[i].Delivered == true then last = items[i] end
        end
        r.went.partial = true
        r.error = "the cargo room delivery stopped part way (" .. first_line(err) .. "); some copies of "
            .. tostring(last.ItemPrefabIdentifier) .. " may be missing"
    end
    if n_left > 0 then
        r.went.me = true
        st.to_me = true
        r.handling = true
        local ok_me, err_me = pcall(function()
            CargoManager.DeliverItemsToCharacter(left, ptable["character"], st.cm)
        end)
        r.handling = false
        r.error = (r.error or "the cargo room delivery left some items") .. "; " .. n_left .. " entries went to you instead"
        if not ok_me then r.error = r.error .. ", and that failed too (" .. first_line(err_me) .. ")" end
    end
end

-- The patch itself, all of it under one pcall, as every patch callback of the mod: a callback that raises is logged by
-- LuaCs and the original then runs, whatever it set (LuaPatcherService.cs:632-634, 766-783), which would hand out again
-- what the sub's delivery spawned. One that raised before the sub's delivery took anything: the original runs (to the
-- character, went.me). After: the original is skipped (nothing is delivered twice), what is not Delivered goes to the
-- character (an item whose Delivered cannot be read counts as delivered), and the error is recorded (r.error).
local function on_deliver_to_character(_, ptable)
    local r = redirect
    if r == nil or r.handling then return end
    local st = { items = {}, n = 0, sub = false, took = false, to_me = false, cm = nil, }
    local ok, err = pcall(redirect_delivery, r, ptable, st)
    r.handling = false
    if ok then return end
    local took = st.took
    for i = 1, st.n do
        if took or not st.sub then break end
        local ok_d, delivered = pcall(function() return st.items[i].Delivered end)
        took = not ok_d or delivered == true
    end
    local why = "the cargo room delivery raised (" .. first_line(err) .. ")"
    if not took then
        r.went.me = true
        r.error = why .. "; the goods went to you instead"
        return
    end
    ptable.PreventExecution = true
    r.went.cargo = true
    r.error = (r.error ~= nil and (r.error .. "; then ") or "") .. why
    if st.to_me then return end
    local left, n_left = {}, 0
    for i = 1, st.n do
        local ok_d, delivered = pcall(function() return st.items[i].Delivered end)
        if ok_d and delivered ~= true then
            n_left = n_left + 1
            left[n_left] = st.items[i]
        end
    end
    if n_left == 0 then return end
    r.went.me = true
    r.handling = true
    local ok_me, err_me = pcall(function()
        CargoManager.DeliverItemsToCharacter(left, ptable["character"], st.cm)
    end)
    r.handling = false
    r.error = r.error .. "; " .. n_left .. " entries went to you instead"
    if not ok_me then r.error = r.error .. ", and that failed too (" .. first_line(err_me) .. ")" end
end

-- Installs the redirect's patch; returns whether it is installed. One that cannot be: Cargo purchases arrive when the
-- next round starts (delivery), said once here.
local function install_patch()
    local ok, err = pcall(function()
        Hook.Patch(M.PATCH_ID, M.CARGO_MANAGER_CLASS, M.PATCH_METHOD, on_deliver_to_character, Hook.HookMethodType.Before)
    end)
    if not ok then
        SBQ.log("buy: the cargo room delivery could not be set up (" .. first_line(err) .. "); purchases for the cargo "
            .. "room arrive when the next round starts.")
    end
    return ok
end

-- Registers the types a purchase uses and reaches their statics and enums. try_fn(context, fn): the caller's error
-- handling (logged once). Returns whether buying is available; a failure is logged once and leaves it off. The
-- redirect's patch is installed on its own (install_patch): without it buying still works.
function M.install(try_fn)
    try = try_fn or try
    available, redirect = false, nil
    PurchasedItem, CargoManager, CampaignMode = nil, nil, nil
    local ok = try("Buy.install", function()
        for _, name in ipairs(M.TYPES) do LuaUserData.RegisterType(name) end
        PurchasedItem = LuaUserData.CreateStatic("Barotrauma.PurchasedItem")
        CargoManager = LuaUserData.CreateStatic(M.CARGO_MANAGER_CLASS)
        CampaignMode = LuaUserData.CreateStatic("Barotrauma.CampaignMode")
        if PurchasedItem == nil or CargoManager == nil or CampaignMode == nil then
            error("a type the purchase needs was not found", 0)
        end
        outpost.install()
        return true
    end)
    available = ok == true
    patch_ok = available and install_patch()
    return available
end

function M.is_available()
    return available
end

-- Turns buying off for the rest of this load (an error during a purchase: nothing more is bought).
function M.disable()
    available = false
end

-- Whether the server lets this player have goods delivered at once (CampaignMode.AllowImmediateItemDelivery,
-- CampaignMode.cs:364-375: always in single player).
function M.immediate_allowed()
    return CampaignMode.AllowImmediateItemDelivery() == true
end

-- Whether a purchase may be made now, and where. needs_merchant: the BuyNeedsMerchant switch. Returns a state and,
-- when it is "ok", the context { campaign, cm, location, stores = array of StoreInfo it may buy from, merchant_store,
-- multiplayer }. States: "unavailable" (a failed install, or an error during a purchase), "campaign", "outpost" and
-- "merchant" (outpost.place and outpost.reach), and "character": the player controls no character (single player and
-- multiplayer). The game's purchase then delivers what it delivers at once to the sub itself, never through the redirect,
-- and with no cargo spawn point it spawns nothing for what it charged (PurchaseItems, CargoManager.cs:626-641, 978-993);
-- the store screen itself needs a character to talk to the merchant. Buying needs no permission
-- (Store.HasPermissionToUseTab, Store.cs:251).
function M.status(needs_merchant)
    if not available then return "unavailable", nil end
    local where, place = outpost.place()
    if where ~= "ok" then return where, nil end
    if Character.Controlled == nil then return "character", nil end
    local cm = place.campaign.CargoManager
    if cm == nil then return "unavailable", nil end
    local reach, stores, merchant_store, multiplayer = outpost.reach(place.stores, needs_merchant)
    if reach ~= "ok" then return reach, nil end
    return "ok", { campaign = place.campaign, cm = cm, location = place.location, stores = stores,
        merchant_store = merchant_store, multiplayer = multiplayer, }
end

-- The player's money (CampaignMode.GetBalance, CampaignMode.cs:883-886: the bank in single player; in multiplayer the
-- player's own wallet, with the bank for a player allowed to manage it, MultiPlayerCampaign.cs:100-107, as the purchase
-- is charged).
function M.balance(campaign)
    return tonumber(campaign.GetBalance()) or 0
end

-- Where a purchase made now goes (M.delivery) with the BuyDelivery setting's value mode.
function M.delivery_now(mode, multiplayer)
    return M.delivery(mode, multiplayer, M.immediate_allowed(), patch_ok)
end

-- Reading the stores ---------------------------------------------------------------------------------------------

local function store_entry(info)
    local name = shared.localized_value(info.DisplayName)
    local id = tostring(info.Identifier)
    if name == "" then name = id end
    return { id = id, info = info, name = name, }
end

-- A store's factions for the reputation check: its merchant's or location's, and its location's two (lower case; ""
-- when none).
local function store_factions(info)
    local own = lower_id(info.GetMerchantOrLocationFactionIdentifier())
    local location = info.Location
    local function faction_id(f)
        if f == nil then return "" end
        local prefab = f.Prefab
        return prefab ~= nil and lower_id(prefab.Identifier) or ""
    end
    return own, faction_id(location ~= nil and location.Faction or nil), faction_id(location ~= nil and location.SecondaryFaction or nil)
end

-- A price's MinReputation (an IReadOnlyDictionary<Identifier, float>, which reaches Lua as a table keyed by the
-- game's identifiers: never indexed by another identifier, which would be another key) as reputation_shortfall takes
-- it.
local function reputation_list(price_info)
    local list, n = {}, 0
    local dict = price_info ~= nil and price_info.MinReputation or nil
    if dict == nil then return list end
    if type(dict) == "table" then
        for key, value in pairs(dict) do
            n = n + 1
            list[n] = { key = key, id = lower_id(key), value = tonumber(value) or 0, }
        end
    else
        for entry in iter_clr(dict) do
            n = n + 1
            list[n] = { key = entry.Key, id = lower_id(entry.Key), value = tonumber(entry.Value) or 0, }
        end
    end
    return list
end

-- What the store asks of the player for an item type it sells (price_info: CanBeBoughtFrom's), nil when nothing
-- (reputation_shortfall).
local function shortfall(campaign, s, price_info)
    local reqs = reputation_list(price_info)
    if #reqs == 0 then return nil end
    return M.reputation_shortfall(reqs, s.own, s.faction, s.secondary, function(key)
        return campaign.GetReputation(key)
    end)
end

-- How many of each item type a store's purchases this round hold, by delivery ({ [pid] = { [true] = n, [false] = n } },
-- DeliverImmediately), from CargoManager.GetPurchasedItems (CargoManager.cs:483-486).
local function bought_by_delivery(cm, info)
    local out = {}
    for pi in iter_clr(cm.GetPurchasedItems(info, false)) do
        if pi ~= nil then
            local pid = tostring(pi.ItemPrefabIdentifier)
            local by = out[pid]
            if by == nil then
                by = { [true] = 0, [false] = 0, }
                out[pid] = by
            end
            local immediate = pi.DeliverImmediately == true
            by[immediate] = by[immediate] + (tonumber(pi.Quantity) or 0)
        end
    end
    return out
end

-- How many of each item type the location's stores (every one, reachable or not: outpost.stores_of) hold for the next
-- round ({ [lower-case pid] = n }): the purchases not delivered at once (DeliverImmediately false; the Departure delivery,
-- and Cargo in multiplayer), from CargoManager.GetPurchasedItems (CargoManager.cs:483-486). They stay in that list until
-- the next round starts (CargoManager.CreatePurchasedItems delivers them to the sub and clears it, CargoManager.cs:703-714,
-- called at SinglePlayerCampaign.cs:223; the server's version is server_CargoManager.cs:535-544), so Suggest counts them as
-- aboard and a second click before departure does not buy the same shortage again.
function M.pending_departure(cm, location)
    local out = {}
    for _, info in ipairs(outpost.stores_of(location)) do
        for pi in iter_clr(cm.GetPurchasedItems(info, false)) do
            if pi ~= nil and pi.DeliverImmediately ~= true then
                local pid = lower_id(pi.ItemPrefabIdentifier)
                out[pid] = (out[pid] or 0) + (tonumber(pi.Quantity) or 0)
            end
        end
    end
    return out
end

-- How many of an item type a store has left for the player: its stock less what was bought there this round and what
-- its buy crate holds, not below 0 (Store.cs:1180-1185).
local function left_at(cm, info, prefab, stock)
    local n = stock - (tonumber(cm.GetPurchasedItemCount(info, prefab)) or 0)
    local crate = cm.GetBuyCrateItem(info, prefab)
    if crate ~= nil then n = n - (tonumber(crate.Quantity) or 0) end
    return math.max(n, 0)
end

-- A read of what the stores sell, spread over frames by read_step. ctx: status's; describe(prefab, pid): the item
-- type's { name, icon, categories } for the list, read once per type.
function M.new_read(ctx, describe)
    return { ctx = ctx, describe = describe, phase = "stores", si = 1, store = nil, stock = nil, n_stock = 0, sj = 1,
        stores = {}, n_stores = 0, entries = {}, n_entries = 0, next = 1, groups = {}, n_groups = 0, by_pid = {},
        lines = {}, skipped = 0, gi = 1, names = {}, n_names = 0, by_name = {}, }
end

-- One stock entry of a read: listed when the store screen would list it (CanBeBoughtFrom and CanCharacterBuy,
-- Store.cs:1176) and the store has some left (left_at), with its price (StoreInfo.GetAdjustedItemBuyPrice,
-- Location.cs:482-543, what PurchaseItems charges, CargoManager.cs:596, 665-682) and its reputation shortfall. The line
-- is made before its item type's group is added, so an entry that raises leaves no group with no lines.
local function read_entry(read, e)
    local s = e.store
    local info = s.info
    local prefab = e.prefab
    local can, price_info = prefab.CanBeBoughtFrom(info)
    if can ~= true or prefab.CanCharacterBuy() ~= true then return end
    local left = left_at(read.ctx.cm, info, prefab, e.stock)
    if left <= 0 then return end
    local pid = e.pid
    local line = { key = M.line_key(pid, s.id), pid = pid, prefab = prefab, store = s.id, store_name = s.name,
        available = left, price = tonumber(info.GetAdjustedItemBuyPrice(prefab)) or 0,
        rep = shortfall(read.ctx.campaign, s, price_info), }
    if s.bought ~= nil then line.bought = s.bought[pid] end
    local group = read.by_pid[pid]
    if group == nil then
        local shown = read.describe(prefab, pid)
        group = { pid = pid, prefab = prefab, name = shown.name, lower_name = shown.name:lower(), icon = shown.icon,
            categories = shown.categories, lines = {}, n_lines = 0, total = 0, }
        read.by_pid[pid] = group
        read.n_groups = read.n_groups + 1
        read.groups[read.n_groups] = group
    end
    line.group = group
    group.n_lines = group.n_lines + 1
    group.lines[group.n_lines] = line
    read.lines[line.key] = line
end

-- A line before another in its item type's list: cheaper first, equal prices by store id.
local function line_before(a, b)
    if a.price ~= b.price then return a.price < b.price end
    return a.store < b.store
end

-- One frame of a read, in phases, each spread over frames by deadline (M.clock; nil: no time limit), a frame stopping
-- once it has passed, after one unit of work at least: "stores", each store begun (its factions; in multiplayer its
-- purchases by delivery; StoreInfo.Stock, a List<PurchasedItem> read once, which reaches Lua as a copy made in one go,
-- about 0.2 ms for 415 entries on MoonSharp) and then its stock walked an entry at a time; "entries", the stock entries
-- read (read_entry), at most entries_budget a frame (ENTRIES_PER_FRAME); "lines", each item type's lines sorted, its
-- totals and its name filed for the sort; then the item types sorted, in a frame of their own (table.sort cannot be
-- split): their distinct names with no Lua comparator (the < a comparator would use), then the item types of one name by
-- identifier. An entry that throws is skipped and counted. Returns true once read.result is set ({ groups (by name,
-- then identifier; each with lines cheapest first, n_lines, total (what its stores whose reputation is met have left),
-- best (the lowest such price, nil when none), lowest (the lowest price of any line)), by_pid, lines = { [key] = line },
-- stores (array of { id, info, name }), skipped }); a line is { key, pid, prefab, store, store_name, available, price,
-- rep (reputation_shortfall's), bought (multiplayer) }.
function M.read_step(read, entries_budget, deadline)
    local clock = M.clock
    local ctx = read.ctx
    local units = 0
    while read.phase == "stores" do
        if units > 0 and deadline ~= nil and clock() >= deadline then return false end
        units = units + 1
        local s = read.store
        if s == nil then
            local info = ctx.stores[read.si]
            if info == nil then
                read.phase = "entries"
            else
                s = store_entry(info)
                s.own, s.faction, s.secondary = store_factions(info)
                if ctx.multiplayer then s.bought = bought_by_delivery(ctx.cm, info) end
                read.n_stores = read.n_stores + 1
                read.stores[read.n_stores] = s
                local stock, n = {}, 0
                for spi in iter_clr(info.Stock) do
                    n = n + 1
                    stock[n] = spi
                end
                read.store, read.stock, read.n_stock, read.sj = s, stock, n, 1
            end
        elseif read.sj > read.n_stock then
            read.store, read.stock = nil, nil
            read.si = read.si + 1
        else
            local spi = read.stock[read.sj]
            read.sj = read.sj + 1
            local ok, prefab = pcall(function() return spi.ItemPrefab end)
            local stock = tonumber(spi.Quantity) or 0
            if not ok or prefab == nil then
                read.skipped = read.skipped + 1
                if not ok then try("Buy.stock", function() error(prefab, 0) end) end
            elseif stock > 0 then
                local n = read.n_entries + 1
                read.entries[n] = { store = s, prefab = prefab, pid = tostring(prefab.Identifier), stock = stock, }
                read.n_entries = n
            end
        end
    end
    if read.phase == "entries" then
        if units > 0 and deadline ~= nil and clock() >= deadline then return false end
        local last = math.min(read.n_entries, read.next + (entries_budget or M.ENTRIES_PER_FRAME) - 1)
        local i = read.next
        while i <= last do
            local ok, err = pcall(read_entry, read, read.entries[i])
            if not ok then
                read.skipped = read.skipped + 1
                try("Buy.entry", function() error(err, 0) end)
            end
            i = i + 1
            units = units + 1
            if deadline ~= nil and clock() >= deadline then break end
        end
        read.next = i
        if read.next <= read.n_entries then return false end
        read.entries = nil
        read.phase = "lines"
    end
    while read.phase == "lines" do
        if units > 0 and deadline ~= nil and clock() >= deadline then return false end
        local group = read.groups[read.gi]
        if group == nil then
            read.phase = "sort"
        else
            units = units + 1
            read.gi = read.gi + 1
            table.sort(group.lines, line_before)
            local total, best, lowest = 0, nil, nil
            for i = 1, group.n_lines do
                local line = group.lines[i]
                if lowest == nil or line.price < lowest then lowest = line.price end
                if line.rep == nil then
                    total = total + line.available
                    if best == nil or line.price < best then best = line.price end
                end
            end
            group.total, group.best, group.lowest = total, best, lowest
            local same = read.by_name[group.lower_name]
            if same == nil then
                read.by_name[group.lower_name] = { group, }
                read.n_names = read.n_names + 1
                read.names[read.n_names] = group.lower_name
            else
                same[#same + 1] = group
            end
        end
    end
    -- The sort, in a frame of its own.
    if units > 0 then return false end
    table.sort(read.names)
    local groups = {}
    for _, name in ipairs(read.names) do
        local same = read.by_name[name]
        if #same > 1 then table.sort(same, function(a, b) return a.pid < b.pid end) end
        for _, group in ipairs(same) do groups[#groups + 1] = group end
    end
    read.groups, read.names, read.by_name = groups, nil, nil
    read.result = { groups = groups, by_pid = read.by_pid, lines = read.lines, stores = read.stores,
        skipped = read.skipped, }
    read.phase = "done"
    return true
end

-- The purchase ----------------------------------------------------------------------------------------------------

-- A store's stock now ({ [pid] = quantity }, StoreInfo.Stock read once; its entries by identifier, so no item type is
-- looked up).
local function stock_now(info)
    local out = {}
    for spi in iter_clr(info.Stock) do
        if spi ~= nil then
            local pid = tostring(spi.ItemPrefabIdentifier)
            out[pid] = (out[pid] or 0) + (tonumber(spi.Quantity) or 0)
        end
    end
    return out
end

-- The cart checked against the stores as they are now: each line's store still reachable, its item type still sold
-- there to this player (CanBeBoughtFrom, CanCharacterBuy, and unlocked when its price needs it: CargoManager.
-- HasUnlockedStoreItem, as the store screen's Buy, Store.cs:2422-2429), the store's reputation met, the line's whole
-- quantity left (left_at; in multiplayer within MP_MAX_QUANTITY for its delivery), and the prices now. Returns the
-- stores to buy from in id order ({ { s, lines = { { line, qty, price } } } }, the count and the total), or nil when
-- any of that fails.
local function check_cart(ctx, cart, lines, immediate)
    local reachable = {}
    for _, info in ipairs(ctx.stores) do reachable[tostring(info.Identifier)] = info end
    local by_store, ids = {}, {}
    for key, qty in pairs(cart) do
        if type(qty) == "number" and qty > 0 then
            local line = lines[key]
            if line == nil then return nil end
            local part = by_store[line.store]
            if part == nil then
                local info = reachable[line.store]
                if info == nil then return nil end
                local s = store_entry(info)
                s.own, s.faction, s.secondary = store_factions(info)
                part = { s = s, lines = {}, stock = stock_now(info), }
                if ctx.multiplayer then part.bought = bought_by_delivery(ctx.cm, info) end
                by_store[line.store] = part
                ids[#ids + 1] = line.store
            end
            part.lines[#part.lines + 1] = { line = line, qty = math.floor(qty), }
        end
    end
    table.sort(ids)
    local plan, count, total = {}, 0, 0
    for i, id in ipairs(ids) do
        local part = by_store[id]
        local info = part.s.info
        table.sort(part.lines, function(a, b) return a.line.pid < b.line.pid end)
        for _, pl in ipairs(part.lines) do
            local line, prefab = pl.line, pl.line.prefab
            local can, price_info = prefab.CanBeBoughtFrom(info)
            if can ~= true or prefab.CanCharacterBuy() ~= true then return nil end
            local default_price = prefab.DefaultPrice
            if default_price ~= nil and default_price.RequiresUnlock == true
                and CargoManager.HasUnlockedStoreItem(prefab) ~= true then
                return nil
            end
            if shortfall(ctx.campaign, part.s, price_info) ~= nil then return nil end
            local left = left_at(ctx.cm, info, prefab, part.stock[line.pid] or 0)
            if ctx.multiplayer then
                local by = part.bought[line.pid]
                left = math.min(left, M.MP_MAX_QUANTITY - (by ~= nil and by[immediate] or 0))
            end
            if pl.qty > left then return nil end
            pl.price = tonumber(info.GetAdjustedItemBuyPrice(prefab)) or 0
            count = count + pl.qty
            total = total + pl.qty * pl.price
        end
        plan[i] = part
    end
    return plan, count, total
end

-- The campaign state sent to the server (Game.Client.SendCampaignState) after a store's purchase, as the store screen
-- does (Store.cs:2476). One that went through carries everything bought so far (summary.sent_count, sent_money); one
-- that throws sets summary.send_failed and raises with its cause.
local function send_purchase(summary, after)
    local sent, why = pcall(function() Game.Client.SendCampaignState() end)
    if sent then
        summary.sent_count, summary.sent_money = summary.count, summary.money
        return
    end
    summary.send_failed = true
    error((after ~= nil and (after .. "; then ") or "") .. "the purchase could not be sent to the server ("
        .. first_line(why) .. ")", 0)
end

-- One store's part of a purchase (part: check_cart's), bought now with one CargoManager.PurchaseItems(store id, items,
-- false) call (Store.cs:2475; false: the store screen's buy crate is left as it is), each PurchasedItem with
-- DeliverImmediately as plan says, the redirect set around the call when plan.redirect. What was bought is the game's
-- own count (CargoManager.GetPurchasedItemCount before and after: PurchaseItems skips an entry it cannot charge for,
-- CargoManager.cs:604-609), added to summary at the price each read at Yes (what PurchaseItems charges). With the
-- redirect set, something bought that it never saw (its patch did not run) went to the player: counted as went.me,
-- logged once. In multiplayer the campaign state is sent at once, also after an error that left something bought and
-- after a count that raised; then the error raises.
local function buy_part(ctx, part, plan, summary)
    local info = part.s.info
    local items, before = {}, {}
    for i, pl in ipairs(part.lines) do
        before[i] = tonumber(ctx.cm.GetPurchasedItemCount(info, pl.line.prefab)) or 0
        local item = PurchasedItem.__new(pl.line.prefab, pl.qty)
        item.DeliverImmediately = plan.immediate
        items[i] = item
    end
    local r = nil
    if plan.redirect then
        r = { handling = false, went = {}, error = nil, }
        redirect = r
    end
    local ok, err = pcall(function() ctx.cm.PurchaseItems(info.Identifier, items, false) end)
    redirect = nil
    local bought = 0
    local ok_count, err_count = pcall(function()
        for i, pl in ipairs(part.lines) do
            local n = (tonumber(ctx.cm.GetPurchasedItemCount(info, pl.line.prefab)) or 0) - before[i]
            if n > 0 then
                bought = bought + n
                summary.count = summary.count + n
                summary.money = summary.money + n * pl.price
                summary.bought[pl.line.key] = (summary.bought[pl.line.key] or 0) + n
            end
        end
    end)
    if r ~= nil then
        if bought > 0 and not r.went.cargo and not r.went.me then
            r.went.me = true
            r.error = r.error or "the cargo room delivery did not run; the goods went to you instead"
        end
        if r.went.cargo then summary.went.cargo = true end
        if r.went.me then summary.went.me = true end
        if r.went.partial then summary.went.partial = true end
        if r.error ~= nil then try("Buy.deliver", function() error(r.error, 0) end) end
    end
    if not ok or not ok_count then
        local failure = ok and err_count or err
        if ctx.multiplayer and (bought > 0 or not ok_count) then send_purchase(summary, first_line(failure)) end
        error(failure, 0)
    end
    if ctx.multiplayer then send_purchase(summary) end
end

-- Buys cart ({ [line key] = qty }) of a read's lines (lines: { [key] = line }) now. needs_merchant: the
-- BuyNeedsMerchant switch; mode: the BuyDelivery setting's value; quote (the yes/no box's: { count, total, where }).
-- The purchase may be made (status), then everything is read again (check_cart) and the player's money; goods that
-- would go elsewhere than the quote's where (the server no longer allows delivery at once), a line no longer wholly
-- available, a count other than the quote's, a total above it, or a total the money does not cover buys nothing
-- (state "offer"). Then one PurchaseItems call per store, in id order (buy_part). Returns { count (items the game
-- counted as bought), money (their price), bought ({ [line key] = qty }), multiplayer, state (status's when it was
-- not "ok", or "offer"), delivery (M.delivery's), went ({ cargo, me, partial }: where the redirect put the goods;
-- partial: its delivery stopped part way), error (why the purchase stopped part way, nil when it did not; what was
-- bought before is in the rest), send_failed, sent_count and sent_money (multiplayer: what the sends that went through
-- carried) }. status raising raises (nothing bought). The caller logs an error once
-- and buys nothing more.
function M.buy(cart, lines, needs_merchant, mode, quote)
    local state, ctx = M.status(needs_merchant)
    local summary = { count = 0, money = 0, bought = {}, multiplayer = Game.IsMultiplayer == true, state = state,
        delivery = nil, went = {}, error = nil, sent_count = 0, sent_money = 0, }
    if state ~= "ok" then return summary end
    local ok, err = pcall(function()
        local plan = M.delivery_now(mode, ctx.multiplayer)
        summary.delivery = plan
        if plan.where ~= quote.where then
            summary.state = "offer"
            return
        end
        local parts, count, total = check_cart(ctx, cart, lines, plan.immediate)
        if parts == nil or count ~= quote.count or total > quote.total or M.balance(ctx.campaign) < total then
            summary.state = "offer"
            return
        end
        for _, part in ipairs(parts) do buy_part(ctx, part, plan, summary) end
    end)
    redirect = nil
    if not ok then summary.error = err end
    return summary
end

return M
