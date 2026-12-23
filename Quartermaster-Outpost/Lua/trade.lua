-- Quartermaster H&H - Outpost: the Trade tab's rules, with no GUI. Home & Harbor's outpost manager arranges trades with
-- the neighbouring outposts in its conversation (the event outpostmanagerconversation, DLC Content/Events/
-- OutpostManagerConversation.xml): each Buy and Sell option holds a CheckResourceAction (enough Wealth or goods) whose
-- Success holds a TryTriggerResourceMissionAction (a partner outpost found: the shipment arranged). This file builds
-- one instance of that event of its own (EventPrefab.CreateInstance, as the triggerevent console command does; never
-- activated, never the live one), finds the eight trades in its action tree, and runs one shipment by updating the
-- check, then the trade, directly: never IsFinished and never anything after the trade (the conversations). It also
-- reads the outpost's stock (Home & Harbor's ResourceManager), and holds the cart's limits and the job that runs the
-- shipments one a frame. Loaded by Lua/Autorun/init.lua via dofile. Client-side only.
-- luacheck: read globals LuaUserData Game

local M = {}

-- The event and its trade options (outpostmanagermenu.trade.<dir><good>), in the order the tab shows them.
M.EVENT_ID = "outpostmanagerconversation"
M.OPTION_PREFIX = "outpostmanagermenu.trade."
M.DIRS = { "buy", "sell", }
-- The goods, as the option ids name them (the game names the ore "Ores and Minerals").
M.GOODS = { "food", "weapons", "essentials", "ore", }
-- The most shipments one line of the cart may hold.
M.MAX_SHIPMENTS = 20
-- How deep the walk of the event's action tree goes at most (the conversation is about eight levels deep).
M.MAX_DEPTH = 40
-- The types the walk reads (registered when not yet; one that cannot be leaves its members unread, and the walk then
-- finds no trade). The three whose protected succeeded (BinaryOptionAction.cs: bool?) is made readable, each on its own
-- descriptor: once the DLC's type is registered, its objects read only what its own descriptor exposes.
M.EVENT_TYPES = { "Barotrauma.EventSet", "Barotrauma.EventPrefab", "Barotrauma.Event", "Barotrauma.ScriptedEvent",
    "Barotrauma.EventManager", "Barotrauma.EventAction", "Barotrauma.EventAction+SubactionGroup",
    "Barotrauma.ConversationAction", "Barotrauma.ConversationAction+OptionActionGroup", }
M.RESULT_TYPES = { "Barotrauma.BinaryOptionAction", "HomeAndHarbor.CheckResourceAction",
    "HomeAndHarbor.TryTriggerResourceMissionAction", }
M.CONVERSATION_CLASS = "Barotrauma.ConversationAction"
M.BINARY_CLASS = "Barotrauma.BinaryOptionAction"
-- The outpost's stock (PersistentOutpostData.GetPersistentOutpostData(location).ResourceManager, TryGetResource(id)'s
-- Amount: MoonSharp returns the found flag, then the out parameter's value).
M.STOCK_TYPES = { "HomeAndHarbor.PersistentOutpostData", "HomeAndHarbor.ResourceManager", "HomeAndHarbor.Resource", }
M.OUTPOST_DATA_CLASS = "HomeAndHarbor.PersistentOutpostData"

local qm = nil
local iter_clr = nil

-- qm: the Quartermaster table. Touches no game type (the trade tab reaches them only once shown).
function M.install(quartermaster)
    qm = quartermaster
    iter_clr = qm.shared.iter_clr
    return true
end

-- A member of a game object, or nil when it has none (reading a member a userdata lacks raises).
local function member(obj, name)
    if obj == nil then return nil end
    local ok, value = pcall(function() return obj[name] end)
    if ok then return value end
    return nil
end
M.member = member

-- Whether obj is of class (or derives from it); false when that cannot be told.
local function is_a(obj, class)
    local ok, yes = pcall(function() return LuaUserData.IsTargetType(obj, class) end)
    return ok and yes == true
end
M.is_a = is_a

-- An Identifier's text, lower case ("" when none).
function M.id_text(id)
    if id == nil then return "" end
    local value = member(id, "Value")
    if type(value) ~= "string" then value = tostring(id) end
    return string.lower(value)
end

-- The threshold of a check's condition ("gte 4": 4); nil for any other shape.
function M.threshold(condition)
    if type(condition) ~= "string" then return nil end
    local op, n = condition:lower():match("^%s*([%a>=]+)%s+([%d%.]+)%s*$")
    n = tonumber(n)
    if (op ~= "gte" and op ~= ">=") or n == nil or n <= 0 then return nil end
    return n
end

-- Building the trades --------------------------------------------------------------------------------------------------

-- Registers the types the walk reads and makes succeeded readable on each of result_types (the trades' when nil).
-- Raises when one of result_types cannot be registered or its field made accessible. The Manager tab passes its own.
local function register_types(result_types)
    for _, name in ipairs(M.EVENT_TYPES) do
        pcall(function() LuaUserData.RegisterType(name) end)
    end
    for _, name in ipairs(result_types or M.RESULT_TYPES) do
        local desc = LuaUserData.RegisterType(name)
        LuaUserData.MakeFieldAccessible(desc, "succeeded")
    end
end
M.register_types = register_types

-- Walks the event's action tree once from actions: visit(option, text, parents) for each conversation option, parents
-- the binary actions it is under, outermost first ({ { action, branch = "success" or "failure" } }, a new table per
-- level). The Manager tab walks with its own visit.
local function walk_tree(actions, depth, visit, parents)
    if depth > M.MAX_DEPTH then return end
    for action in iter_clr(actions) do
        if action ~= nil then
            if is_a(action, M.CONVERSATION_CLASS) then
                for option in iter_clr(member(action, "Options")) do
                    visit(option, member(option, "Text"), parents)
                    walk_tree(member(option, "Actions"), depth + 1, visit, parents)
                end
            elseif is_a(action, M.BINARY_CLASS) then
                local success, failure = member(action, "Success"), member(action, "Failure")
                local function under(branch)
                    local out = {}
                    for i, p in ipairs(parents) do out[i] = p end
                    out[#out + 1] = { action = action, branch = branch, }
                    return out
                end
                if success ~= nil then walk_tree(member(success, "Actions"), depth + 1, visit, under("success")) end
                if failure ~= nil then walk_tree(member(failure, "Actions"), depth + 1, visit, under("failure")) end
            end
        end
    end
end

function M.walk_options(actions, visit)
    walk_tree(actions, 1, visit, {})
end

-- The event's options whose text is a trade's ({ [text] = { option, ... } }), walked once from actions.
local function walk(actions, out)
    M.walk_options(actions, function(option, text)
        if type(text) == "string" and text:lower():sub(1, #M.OPTION_PREFIX) == M.OPTION_PREFIX then
            local key = text:lower():sub(#M.OPTION_PREFIX + 1)
            out[key] = out[key] or {}
            out[key][#out[key] + 1] = option
        end
    end)
end

-- The first action in actions with a Success group.
local function first_binary(actions)
    for action in iter_clr(actions) do
        if action ~= nil and is_a(action, M.BINARY_CLASS) and member(action, "Success") ~= nil then return action end
    end
    return nil
end

-- One trade from its option, or nil and why its shape differs.
local function trade_of(key, dir, good, options)
    if options == nil then return nil, "not found" end
    if #options > 1 then return nil, "found " .. #options .. " times" end
    local option = options[1]
    local check = first_binary(member(option, "Actions"))
    if check == nil then return nil, "no check" end
    local trade = first_binary(member(member(check, "Success"), "Actions"))
    if trade == nil then return nil, "no trade in the check's Success" end
    local threshold = M.threshold(member(check, "Condition"))
    if threshold == nil then return nil, "the condition " .. tostring(member(check, "Condition")) .. " is not gte <n>" end
    local resource = member(check, "Resource")
    local resource_id = M.id_text(resource)
    if resource_id == "" then return nil, "no resource" end
    local ok_read = pcall(function() return check.succeeded, trade.succeeded end)
    if not ok_read then return nil, "its result cannot be read" end
    local ok_set = pcall(function() trade.CreateUnlockNotification = false end)
    if not ok_set then return nil, "its notification cannot be turned off" end
    return { key = key, dir = dir, good = good, text = member(option, "Text"), option = option, check = check,
        trade = trade, threshold = threshold, resource = resource, resource_id = resource_id, }
end

-- A new instance of the manager's event (EventPrefab.CreateInstance, as the triggerevent console command does; never
-- activated). Raises when it cannot be made. The Manager tab makes its own.
function M.new_event()
    local EventSet = LuaUserData.CreateStatic("Barotrauma.EventSet")
    if EventSet == nil then error("the EventSet type was not found", 0) end
    local prefab = EventSet.GetEventPrefab(qm.sell_tab.sell.identifier(M.EVENT_ID))
    if prefab == nil then error("the event " .. M.EVENT_ID .. " was not found", 0) end
    local seed = 0
    pcall(function()
        local s = Game.GameSession.EventManager.RandomSeed
        if type(s) == "number" then seed = s end
    end)
    local event = prefab.CreateInstance(seed)
    if event == nil then error("the event " .. M.EVENT_ID .. " could not be made", 0) end
    return event
end

-- Builds the game's trades from an instance of the event of its own. Returns { list (in shown order), by_key,
-- event, left_out = { { key, why } } }; raises when the event cannot be built or holds no trade.
function M.build()
    register_types()
    local event = M.new_event()
    local options = {}
    walk(member(event, "Actions"), options)
    local out = { list = {}, by_key = {}, event = event, left_out = {}, }
    for _, dir in ipairs(M.DIRS) do
        for _, good in ipairs(M.GOODS) do
            local key = dir .. good
            local t, why = trade_of(key, dir, good, options[key])
            if t ~= nil then
                out.list[#out.list + 1] = t
                out.by_key[key] = t
            else
                out.left_out[#out.left_out + 1] = { key = key, why = why, }
            end
        end
    end
    if #out.list == 0 then
        local whys = {}
        for _, left in ipairs(out.left_out) do whys[#whys + 1] = left.key .. ": " .. tostring(left.why) end
        error("no trade was found in the event " .. M.EVENT_ID .. " (" .. table.concat(whys, "; ") .. ")", 0)
    end
    return out
end

-- The resource whose amount a line's "Have" shows: a Sell line's own; a Buy line's good's, the matching Sell trade's
-- (nil when that trade was left out).
function M.good_resource(trades, t)
    if t.dir == "sell" then return t.resource, t.resource_id end
    local sell = trades.by_key["sell" .. t.good]
    if sell == nil then return nil, nil end
    return sell.resource, sell.resource_id
end

-- One shipment -----------------------------------------------------------------------------------------------------

-- Runs one shipment of trade t: the check reset (its whole group, conversations included, without closing any
-- dialog) and updated once, its answer read; when it passed, the trade updated once, its answer read. Returns "made",
-- "short" (not enough Wealth or goods) or "nopartner"; "error" and why when the check gave no answer; "unknown" and why
-- when the trade raised or gave no answer (the shipment may have been arranged). A raise in the check raises.
function M.ship(t)
    local check, trade = t.check, t.trade
    check.Reset(false)
    check.Update(0)
    local passed = check.succeeded
    if passed == nil then return "error", "the check gave no answer" end
    if passed ~= true then return "short" end
    local ok, made = pcall(function()
        trade.Update(0)
        return trade.succeeded
    end)
    if not ok then return "unknown", tostring(made) end
    if made == nil then return "unknown", "the trade gave no answer" end
    if made == true then return "made" end
    return "nopartner"
end

-- The stock ----------------------------------------------------------------------------------------------------------

-- The outpost data static; raises when a type is missing.
function M.open_stock()
    for _, name in ipairs(M.STOCK_TYPES) do LuaUserData.RegisterType(name) end
    local data = LuaUserData.CreateStatic(M.OUTPOST_DATA_CLASS)
    if data == nil then error("the " .. M.OUTPOST_DATA_CLASS .. " type was not found", 0) end
    return data
end

-- The current location's ResourceManager; raises when there is none.
function M.manager(data)
    local location = Game.GameSession.Campaign.Map.CurrentLocation
    if location == nil then error("no current location", 0) end
    local manager = data.GetPersistentOutpostData(location).ResourceManager
    if manager == nil then error("the outpost has no resources", 0) end
    return manager
end

-- A resource's amount and its name (the game's, translated); raises when it is missing (TryGetResource: no console
-- line for a missing one, as GetResource writes).
function M.amount(manager, resource)
    local found, r = manager.TryGetResource(resource)
    if found ~= true or r == nil then error("the resource " .. M.id_text(resource) .. " was not found", 0) end
    local amount = tonumber(r.Amount)
    if amount == nil then error("the resource " .. M.id_text(resource) .. " has no amount", 0) end
    local name = nil
    pcall(function() name = qm.shared.localized_value(r.DisplayName) end)
    return amount, name
end

-- The cart's limits ----------------------------------------------------------------------------------------------------
-- lines: the trades in shown order; cart: { [key] = shipments }; wealth: the outpost's Wealth (nil: unknown); have:
-- { [key] = the good's amount for a Sell line } (nil: unknown).

-- How many shipments of threshold amount pays for, at most MAX_SHIPMENTS.
local function fits(amount, threshold)
    return math.max(0, math.min(M.MAX_SHIPMENTS, math.floor(amount / threshold + 1e-9)))
end

-- What the Buy lines in the cart cost in Wealth, and how many shipments each side holds.
function M.totals(lines, cart)
    local cost, buy, sell = 0, 0, 0
    for _, t in ipairs(lines) do
        local n = cart[t.key] or 0
        if t.dir == "buy" then
            cost = cost + n * t.threshold
            buy = buy + n
        else
            sell = sell + n
        end
    end
    return cost, buy, sell
end

-- The most shipments line t may hold: a Buy line, what is left of the Wealth after the other Buy lines, divided by its
-- threshold; a Sell line, its good's amount divided by its threshold; both at most MAX_SHIPMENTS, and only that when the
-- amount is unknown.
function M.most(lines, cart, wealth, have, t)
    if t.dir == "buy" then
        if wealth == nil then return M.MAX_SHIPMENTS end
        local others = 0
        for _, o in ipairs(lines) do
            if o.dir == "buy" and o.key ~= t.key then others = others + (cart[o.key] or 0) * o.threshold end
        end
        return fits(wealth - others, t.threshold)
    end
    local amount = have ~= nil and have[t.key] or nil
    if amount == nil then return M.MAX_SHIPMENTS end
    return fits(amount, t.threshold)
end

-- Cuts the cart to the limits, the Buy lines kept in shown order (a later one cut first). Returns whether it changed.
function M.clamp(lines, cart, wealth, have)
    local changed = false
    local left = wealth
    for _, t in ipairs(lines) do
        local n = cart[t.key]
        if n ~= nil then
            local most
            if t.dir == "buy" then
                most = left == nil and M.MAX_SHIPMENTS or fits(left, t.threshold)
            else
                most = M.most(lines, cart, wealth, have, t)
            end
            local new = math.min(n, most)
            if t.dir == "buy" and left ~= nil then left = left - new * t.threshold end
            if new ~= n then
                cart[t.key] = new > 0 and new or nil
                changed = true
            end
        end
    end
    return changed
end

-- The job ------------------------------------------------------------------------------------------------------------

-- A job from the cart: the lines in shown order (Buy first), each with the shipments asked.
function M.new_job(lines, cart)
    local job = { lines = {}, i = 1, made = 0, asked = 0, }
    for _, t in ipairs(lines) do
        local n = cart[t.key] or 0
        if n > 0 then
            job.lines[#job.lines + 1] = { trade = t, asked = n, made = 0, cut = nil, }
            job.asked = job.asked + n
        end
    end
    return job
end

local function next_line(job)
    while job.lines[job.i] ~= nil do
        local line = job.lines[job.i]
        if line.made < line.asked and line.cut == nil then return line end
        job.i = job.i + 1
    end
    return nil
end

-- One shipment of the job. "Short" or "no partner" ends that line (cut: "wealth", "stock", "noseller" or "nobuyer"),
-- the others go on; an answer missing, or a raise, ends the job (job.failed: why; job.unknown when it was the trade's,
-- so its shipment may have been arranged, not counted). Returns whether the job has ended.
function M.step(job)
    local line = next_line(job)
    if line == nil then return true end
    local ok, result, why = pcall(M.ship, line.trade)
    if not ok or result == "error" or result == "unknown" then
        job.failed = ok and why or tostring(result)
        job.unknown = ok and result == "unknown"
        return true
    end
    local buy = line.trade.dir == "buy"
    if result == "made" then
        line.made = line.made + 1
        job.made = job.made + 1
    elseif result == "short" then
        line.cut = buy and "wealth" or "stock"
    else
        line.cut = buy and "noseller" or "nobuyer"
    end
    return next_line(job) == nil
end

return M
