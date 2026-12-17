-- Quartermaster H&H - Outpost: the Manager tab's rules, with no GUI. Home & Harbor's outpost manager offers its services
-- in its conversation (the event outpostmanagerconversation, DLC Content/Events/OutpostManagerConversation.xml). This
-- file builds one instance of that event of its own (trade.lua's new_event: never activated, never the live one, never
-- a conversation), finds five of the manager's options in its action tree by their text's tag and checks each one's
-- shape: collect the taxes (CollectOutpostMoneyAction), send an expedition (a CheckResourceAction, the
-- UnlockMissionToUnvisitedLocationAction in its Success, the ModifyResourceAction charge in that one's Success), open the
-- game's outpost management screen (OpenOutpostManagementUIAction) and give the device or the decoration catalog (a
-- SpawnAction into the triggerer_player's inventory; the decoration one under a CheckTechnologyAction's Success). It
-- runs each as the manager's own step, never anything after it, and reads the outpost's status as the manager's status
-- report does (OutpostStatusConversationAction.cs). Loaded by Lua/Autorun/init.lua via dofile. Client-side only.
-- luacheck: read globals LuaUserData Game ItemPrefab

local M = {}

-- The options, by the tag of their text, and the order the tab shows them in (the Trade tab's line comes third).
M.TAGS = {
    collect = "outpostmanagermenu.collectmoney",
    expedition = "outpostmanagermenu.expedition",
    manage = "outpostmanagermenu.outpostmanagementinterface",
    device = "outpostmanagermenu.devicecatalog",
    decoration = "outpostmanagermenu.decorationcatalog",
}
M.KEYS = { "collect", "expedition", "manage", "device", "decoration", }
M.COLLECT_CLASS = "HomeAndHarbor.CollectOutpostMoneyAction"
M.CHECK_CLASS = "HomeAndHarbor.CheckResourceAction"
M.UNLOCK_CLASS = "HomeAndHarbor.UnlockMissionToUnvisitedLocationAction"
M.MODIFY_CLASS = "HomeAndHarbor.ModifyResourceAction"
M.OPEN_CLASS = "HomeAndHarbor.OpenOutpostManagementUIAction"
M.TECH_CLASS = "HomeAndHarbor.CheckTechnologyAction"
M.SPAWN_CLASS = "Barotrauma.SpawnAction"
M.UI_CLASS = "HomeAndHarbor.OutpostManagementUI"
M.TECH_PREFAB_CLASS = "HomeAndHarbor.TechnologyPrefab"
-- The binary actions whose protected succeeded is read (each on its own descriptor, as the Trade tab does). The walk
-- needs the first; another that cannot be registered only leaves its own commands out.
M.RESULT_TYPES = { "Barotrauma.BinaryOptionAction", M.CHECK_CLASS, M.UNLOCK_CLASS, M.TECH_CLASS, }
-- The other types read (registered when not yet; one that cannot be leaves its command's shape unread: not available).
M.ACTION_TYPES = { M.COLLECT_CLASS, M.MODIFY_CLASS, M.OPEN_CLASS, M.SPAWN_CLASS, }
M.STATUS_TYPES = { "HomeAndHarbor.OutpostDwellerManager", "HomeAndHarbor.ResourcePrefab", M.UI_CLASS,
    M.TECH_PREFAB_CLASS, }
-- CollectOutpostMoneyAction's protected BuildMessageAndApply(PersistentOutpostData, Location): the transfer itself,
-- without the dialog its Update would open (OutpostConversationActionBase.cs). Made callable with
-- LuaUserData.MakeMethodAccessible (probed on the installed MoonSharp: unreachable before, a function after, a second
-- call harmless).
M.COLLECT_METHOD = "BuildMessageAndApply"
-- The SpawnAction's target tag, and the charge's operation (ModifyResourceAction+OperationType, a nested enum: it reaches
-- Lua as userdata whose tostring is its name, probed).
M.TARGET_TAG = "triggerer_player"
M.SUBTRACT = "Subtract"

local qm, trade, iter_clr, localized = nil, nil, nil, nil
local member, is_a, id_text = nil, nil, nil

-- qm: the Quartermaster table; trade_rules: trade.lua (installed). Touches no game type.
function M.install(quartermaster, trade_rules)
    qm, trade = quartermaster, trade_rules
    iter_clr = qm.shared.iter_clr
    localized = qm.shared.localized_value
    member, is_a, id_text = trade.member, trade.is_a, trade.id_text
    return true
end

-- A class's short name ("HomeAndHarbor.ModifyResourceAction": "ModifyResourceAction").
local function short(class)
    return class:match("[%.%+]([%w_]+)$") or class
end

-- The one action of class in actions, or nil and why.
local function only(actions, class)
    local hit, n = nil, 0
    for action in iter_clr(actions) do
        if action ~= nil and is_a(action, class) then
            n = n + 1
            hit = hit or action
        end
    end
    if n == 0 then return nil, "no " .. short(class) end
    if n > 1 then return nil, n .. " of " .. short(class) end
    return hit
end

-- The one place an option is found, or nil and why.
local function single(entries)
    if entries == nil then return nil, "not found" end
    if #entries > 1 then return nil, "found " .. #entries .. " times" end
    return entries[1]
end

-- The commands' shapes ---------------------------------------------------------------------------------------------
-- Each takes the places its option was found ({ { option, parents } }) and gives the command, or nil and why.

local SHAPES = {}

function SHAPES.collect(entries)
    local entry, why = single(entries)
    if entry == nil then return nil, why end
    local action, why_action = only(member(entry.option, "Actions"), M.COLLECT_CLASS)
    if action == nil then return nil, why_action end
    local ok, err = pcall(function()
        LuaUserData.MakeMethodAccessible(LuaUserData.RegisterType(M.COLLECT_CLASS), M.COLLECT_METHOD)
    end)
    if not ok then return nil, "its " .. M.COLLECT_METHOD .. " cannot be made callable (" .. tostring(err) .. ")" end
    if member(action, M.COLLECT_METHOD) == nil then return nil, "its " .. M.COLLECT_METHOD .. " cannot be read" end
    return { action = action, }
end

function SHAPES.expedition(entries)
    local entry, why = single(entries)
    if entry == nil then return nil, why end
    local check, why_check = only(member(entry.option, "Actions"), M.CHECK_CLASS)
    if check == nil then return nil, why_check end
    local threshold = trade.threshold(member(check, "Condition"))
    if threshold == nil then return nil, "the condition " .. tostring(member(check, "Condition")) .. " is not gte <n>" end
    local resource = member(check, "Resource")
    local resource_id = id_text(resource)
    if resource_id == "" then return nil, "no resource" end
    local unlock, why_unlock = only(member(member(check, "Success"), "Actions"), M.UNLOCK_CLASS)
    if unlock == nil then return nil, why_unlock .. " in the check's Success" end
    local modify, why_modify = only(member(member(unlock, "Success"), "Actions"), M.MODIFY_CLASS)
    if modify == nil then return nil, why_modify .. " in the expedition's Success" end
    local charged = id_text(member(modify, "Resource"))
    if charged ~= resource_id then return nil, "the charge is of " .. charged .. ", the check of " .. resource_id end
    local op = member(modify, "Operation")
    if tostring(op) ~= M.SUBTRACT then return nil, "the charge's operation is " .. tostring(op) .. ", not Subtract" end
    local price = tonumber(member(modify, "Value"))
    if price == nil or price <= 0 or price > threshold then
        return nil, "the charge " .. tostring(price) .. " is not above 0 and at most " .. threshold
    end
    if not pcall(function() return check.succeeded, unlock.succeeded end) then return nil, "its result cannot be read" end
    if not pcall(function() unlock.CreateUnlockNotification = false end) then
        return nil, "its notification cannot be turned off"
    end
    return { check = check, unlock = unlock, modify = modify, threshold = threshold, price = price, resource = resource,
        resource_id = resource_id, }
end

function SHAPES.manage(entries)
    local entry, why = single(entries)
    if entry == nil then return nil, why end
    local action, why_action = only(member(entry.option, "Actions"), M.OPEN_CLASS)
    if action == nil then return nil, why_action end
    return { action = action, }
end

-- A catalog: the option's one SpawnAction into the triggerer_player's inventory. The device catalog's option is there
-- twice (the research check's Success and Failure), so copies of the same item are one command (the first copy's).
local function catalog(entries)
    if entries == nil then return nil, "not found" end
    local first, item_id = nil, nil
    for _, entry in ipairs(entries) do
        local spawn, why = only(member(entry.option, "Actions"), M.SPAWN_CLASS)
        if spawn == nil then return nil, why end
        local id = id_text(member(spawn, "ItemIdentifier"))
        if id == "" then return nil, "its SpawnAction names no item" end
        local target = member(spawn, "TargetInventory")
        if id_text(target) ~= M.TARGET_TAG then return nil, "its SpawnAction does not give to " .. M.TARGET_TAG end
        if item_id ~= nil and id ~= item_id then return nil, "found " .. #entries .. " times with other items" end
        item_id = item_id or id
        first = first or { entry = entry, spawn = spawn, target = target, }
    end
    -- An item the game does not know (DLC content changed): the action would only write a console error. When the game
    -- cannot be asked, the command stays.
    local ok, prefab = pcall(function() return ItemPrefab.GetItemPrefab(item_id) end)
    if ok and prefab == nil then return nil, "the game has no item " .. item_id end
    return { spawn = first.spawn, target = first.target, item_id = item_id, entry = first.entry, }
end

SHAPES.device = catalog

-- The decoration catalog only while the CheckTechnologyAction it is under passes (its Success).
function SHAPES.decoration(entries)
    if entries ~= nil and #entries > 1 then return nil, "found " .. #entries .. " times" end
    local cmd, why = catalog(entries)
    if cmd == nil then return nil, why end
    local parents = cmd.entry.parents
    local parent = parents[#parents]
    if parent == nil or parent.branch ~= "success" or not is_a(parent.action, M.TECH_CLASS) then
        return nil, "not under a CheckTechnologyAction's Success"
    end
    local tech = parent.action
    if not pcall(function() return tech.succeeded end) then return nil, "its research check cannot be read" end
    cmd.tech = tech
    cmd.tech_id = member(tech, "TechnologyIdentifier")
    return cmd
end

-- Building the commands ------------------------------------------------------------------------------------------------

-- Builds the commands from an instance of the event of its own. Returns { event, commands = { [key] = command },
-- left_out = { { key, why } } } (a command whose option is missing or of another shape is left out); raises when the
-- event cannot be built or the types the walk needs cannot be registered.
function M.build()
    trade.register_types({ M.RESULT_TYPES[1], })
    for i = 2, #M.RESULT_TYPES do
        pcall(trade.register_types, { M.RESULT_TYPES[i], })
    end
    for _, name in ipairs(M.ACTION_TYPES) do
        pcall(function() LuaUserData.RegisterType(name) end)
    end
    local event = trade.new_event()
    local by_tag = {}
    for key, tag in pairs(M.TAGS) do by_tag[tag] = key end
    local found = {}
    trade.walk_options(member(event, "Actions"), function(option, text, parents)
        if type(text) ~= "string" then return end
        local key = by_tag[text:lower()]
        if key == nil then return end
        found[key] = found[key] or {}
        found[key][#found[key] + 1] = { option = option, parents = parents, }
    end)
    local out = { event = event, commands = {}, left_out = {}, }
    for _, key in ipairs(M.KEYS) do
        local cmd, why = SHAPES[key](found[key])
        if cmd ~= nil then
            cmd.key = key
            out.commands[key] = cmd
        else
            out.left_out[#out.left_out + 1] = { key = key, why = why, }
        end
    end
    return out
end

-- The status -------------------------------------------------------------------------------------------------------

-- The outpost data static (trade.open_stock), the status types registered; raises when a type is missing.
function M.open_status()
    local data = trade.open_stock()
    for _, name in ipairs(M.STATUS_TYPES) do
        pcall(function() LuaUserData.RegisterType(name) end)
    end
    return data
end

-- The current location and its outpost data; raises when there is none.
function M.place(api)
    local location = Game.GameSession.Campaign.Map.CurrentLocation
    if location == nil then error("no current location", 0) end
    local data = api.GetPersistentOutpostData(location)
    if data == nil then error("no outpost data for the current location", 0) end
    return data, location
end

M.POPULATION_ID = "currentpopulation"

-- A resource's amount as the management screen's number (Resource.DisplayedAmountInt, rounded down); its words where the
-- game knows none (below 0: "Unknown", Resource.cs:168-175). GetAmountText(false) alone is a word ("Average"), never the
-- number.
local function amount_text(r)
    local n = tonumber(r.DisplayedAmountInt)
    if n ~= nil and n >= 0 then return tostring(math.floor(n)) end
    return localized(r.GetAmountText(false))
end

-- Resources one step of the status read reads the amounts of at most.
M.RESOURCES_PER_STEP = 4

-- A resource's amount (Resource.Amount, through TryGetResource), as trade.amount reads it but without its name; raises
-- as trade.amount does when the resource is missing or has no amount.
local function amount_only(manager, resource)
    local found, r = manager.TryGetResource(resource)
    if found ~= true or r == nil then error("the resource " .. id_text(resource) .. " was not found", 0) end
    local amount = tonumber(r.Amount)
    if amount == nil then error("the resource " .. id_text(resource) .. " has no amount", 0) end
    return amount
end

-- The status the manager's status report gives, read in steps (M.read_step, one each call until it returns true): the
-- population (its dweller manager's), the uncollected taxes and the sync in one; then every resource that is not Hidden,
-- by its prefab's identifier and name, with its amount (amount_text), in the manager's own order, without the
-- population again (the resource M.POPULATION_ID, Economy/Resources.xml:156), RESOURCES_PER_STEP a step; then, for the
-- expedition, the amount of the check's resource and its name (expedition: the command, or nil). The resources are
-- synced with the outpost's items first when sync. Which resources are listed, their ids and names, and the check's
-- resource name are worked out once and kept in r.cache (cache: the caller's from an earlier read, or nil): again only
-- for another ResourceManager object or a read that syncs; otherwise a step reads amounts only. A value that cannot be
-- read is nil, why in unread[field] (with no ResourceManager only unread.manager, for all it holds). r.st is the status
-- once the read is complete. A step raises only when there is no current location or outpost data.
function M.new_read(api, sync, expedition, cache)
    return { api = api, sync = sync, expedition = expedition, cache = cache, stage = "base", next = 1, st = nil,
        manager = nil, list = nil, }
end

local STEPS = {}

function STEPS.base(r)
    local data, location = M.place(r.api)
    local st = { data = data, location = location, population = nil, taxes = nil, resources = nil, check_amount = nil,
        synced = false, unread = {}, }
    r.st = st
    local function read(field, fn)
        local ok, value = pcall(fn)
        if ok and value ~= nil then
            st[field] = value
        else
            st.unread[field] = ok and "nothing to read" or tostring(value)
        end
    end
    read("population", function() return tonumber(data.DwellerManager.CurrentPopulation) end)
    read("taxes", function() return tonumber(data.OutpostWalletBalance) end)
    read("manager", function() return data.ResourceManager end)
    local manager = st.manager
    st.manager = nil
    if manager == nil then return "done" end
    r.manager = manager
    if r.sync then
        read("synced", function()
            manager.SyncResourcesWithLoadedOutpostItems()
            return true
        end)
    end
    if r.cache == nil or r.sync or r.cache.manager ~= manager then r.cache = { manager = manager, list = nil, } end
    r.list = {}
    return "resources"
end

-- The resources: the list worked out in one step when it is not known, else RESOURCES_PER_STEP amounts a step.
function STEPS.resources(r)
    local cache = r.cache
    local ok, err = pcall(function()
        if cache.list == nil then
            local list = {}
            local n = 0
            for res in iter_clr(r.manager.Resources) do
                if res ~= nil and res.Hidden ~= true and id_text(res.Prefab.Identifier) ~= M.POPULATION_ID then
                    n = n + 1
                    list[n] = { res = res, id = id_text(res.Prefab.Identifier), name = localized(res.Prefab.Name), }
                end
            end
            cache.list = list
            r.next = 1
        end
        local list = cache.list
        local last = math.min(#list, r.next + M.RESOURCES_PER_STEP - 1)
        for i = r.next, last do
            local e = list[i]
            r.list[i] = { id = e.id, name = e.name, text = amount_text(e.res), }
        end
        r.next = last + 1
    end)
    if not ok then
        cache.list = nil
        r.st.unread.resources = tostring(err)
        return "expedition"
    end
    if r.next <= #cache.list then return "resources" end
    r.st.resources = r.list
    return "expedition"
end

function STEPS.expedition(r)
    local st, cache, expedition = r.st, r.cache, r.expedition
    if expedition == nil then return "done" end
    local ok, amount, name
    if cache.check_name == nil then
        ok, amount, name = pcall(trade.amount, r.manager, expedition.resource)
        if ok then cache.check_name = type(name) == "string" and name or "" end
    else
        ok, amount = pcall(amount_only, r.manager, expedition.resource)
    end
    if ok then
        st.check_amount = amount
        if cache.check_name ~= "" then st.check_name = cache.check_name end
    else
        st.unread.check_amount = tostring(amount)
    end
    return "done"
end

-- One step of a status read (M.new_read); returns whether it is complete.
function M.read_step(r)
    r.stage = STEPS[r.stage](r)
    return r.stage == "done"
end

-- Whether the decoration catalog's research check passes now (its whole group reset, the check updated once: its
-- answer, never its Success or Failure): true, false, or nil when it gave none.
function M.researched(cmd)
    cmd.tech.Reset(false)
    cmd.tech.Update(0)
    return cmd.tech.succeeded
end

-- The technology's own name, or nil when it cannot be read (TechnologyPrefab.Prefabs.TryGet(Identifier): the found
-- flag, then the prefab, probed).
function M.tech_name(cmd)
    local static = LuaUserData.CreateStatic(M.TECH_PREFAB_CLASS)
    local found, prefab = static.Prefabs.TryGet(cmd.tech_id)
    if found ~= true or prefab == nil then return nil end
    local name = localized(prefab.Name)
    if name == "" then return nil end
    return name
end

-- Whether the game's outpost management screen exists now (OutpostManagementUI.Instance).
function M.can_manage()
    local static = LuaUserData.CreateStatic(M.UI_CLASS)
    return static ~= nil and static.Instance ~= nil
end

-- Running the commands ---------------------------------------------------------------------------------------------

-- Collects the taxes through the action's own BuildMessageAndApply (data, location: M.place's). Returns how much the
-- outpost's balance went down (what the game moved to the crew's account), or nil and why ("notowned", "nothing").
-- Raises when the call raises.
function M.collect(cmd, data, location)
    if data.IsPlayerOwned ~= true then return nil, "notowned" end
    local before = tonumber(data.OutpostWalletBalance)
    if before == nil or before <= 0 then return nil, "nothing" end
    cmd.action[M.COLLECT_METHOD](data, location)
    local after = tonumber(data.OutpostWalletBalance)
    if after == nil then error("the balance could not be read after the collection", 0) end
    return before - after
end

-- Sends one expedition: the check reset (its whole group, the charge included, without closing any dialog) and updated
-- once, its answer read; when it passed, the expedition updated once, its answer read; when that succeeded, the charge
-- updated once, and the amount (amount(): the check's resource now, raising when unreadable) read before and after.
-- Returns "sent" and what was charged; "short" (not enough); "nodest" (no destination: nothing charged); "error" and why
-- when the check gave no answer; "maybe" and why when the expedition raised or gave no answer (it may have left,
-- nothing charged); "unpaid" and why when the charge raised or did not lower the amount. A raise in the check raises.
-- Never retried, never sent twice.
function M.expedition(cmd, amount)
    local check, unlock, modify = cmd.check, cmd.unlock, cmd.modify
    check.Reset(false)
    check.Update(0)
    local passed = check.succeeded
    if passed == nil then return "error", "the check gave no answer" end
    if passed ~= true then return "short" end
    local ok, sent = pcall(function()
        unlock.Update(0)
        return unlock.succeeded
    end)
    if not ok then return "maybe", tostring(sent) end
    if sent == nil then return "maybe", "the expedition gave no answer" end
    if sent ~= true then return "nodest" end
    local ok_before, before = pcall(amount)
    local ok_charge, err = pcall(function() modify.Update(0) end)
    if not ok_charge then return "unpaid", tostring(err) end
    local ok_after, after = pcall(amount)
    if not ok_before or not ok_after then return "unpaid", "the amount could not be read" end
    if after >= before then return "unpaid", "the amount did not go down" end
    return "sent", before - after
end

-- Opens the game's outpost management screen: the action reset and updated once.
function M.manage(cmd)
    cmd.action.Reset(false)
    cmd.action.Update(0)
end

-- Gives a catalog to character: none when it already carries one of that item (anywhere in its inventory: "carrying");
-- else the character is the event's triggerer_player target while the SpawnAction, reset, is updated once ("given";
-- the game puts the catalog in the inventory, or at the character's feet when it is full). The target is removed again
-- whatever happens; a raise in either raises.
function M.give(cmd, event, character)
    for item in iter_clr(character.Inventory.FindAllItems(nil, true)) do
        if item ~= nil and id_text(item.Prefab.Identifier) == cmd.item_id then return "carrying" end
    end
    event.AddTarget(cmd.target, character)
    local ok, err = pcall(function()
        cmd.spawn.Reset(false)
        cmd.spawn.Update(0)
    end)
    local removed, why = pcall(function() event.RemoveTarget(cmd.target, character) end)
    if not ok then error(err, 0) end
    if not removed then error(why, 0) end
    return "given"
end

return M
