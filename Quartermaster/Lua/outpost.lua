-- Quartermaster outpost checks, shared by every tab that trades with the docked outpost's stores (sell.lua's status,
-- and the next): whether the crew is in a campaign, docked at a friendly outpost with stores, and which of those stores
-- the player may reach now (a merchant in reach, the server's remote-interaction rule). Nothing here depends on selling
-- or on the store feature, and nothing is logged here: the caller says why when install fails. Loaded with dofile by
-- the file that uses it. Client-side only.
-- luacheck: read globals Quartermaster LuaUserData Character Game Submarine

local M = {}

-- The types these checks reach: the loaded level (Level.IsLoadedFriendlyOutpost), the map and its location
-- (CampaignMode.Map, Map.CurrentLocation, Location.Stores), the multiplayer campaign's interaction check and the
-- client's server settings.
M.TYPES = {
    "Barotrauma.Level",
    "Barotrauma.Map",
    "Barotrauma.Location",
    "Barotrauma.CampaignMode",
    "Barotrauma.MultiPlayerCampaign",
    "Barotrauma.Networking.GameClient",
    "Barotrauma.Networking.ServerSettings",
}

local Level = nil -- static Barotrauma.Level
local MultiPlayerCampaign = nil -- static Barotrauma.MultiPlayerCampaign (HasCampaignInteractionAvailable)
local InteractionType = nil -- CampaignMode.InteractionType

local iter_clr = Quartermaster.shared.iter_clr

-- Registers the types and reaches the statics and the enum; raises when one is not found (the caller logs it once).
function M.install()
    Level, MultiPlayerCampaign, InteractionType = nil, nil, nil
    for _, name in ipairs(M.TYPES) do LuaUserData.RegisterType(name) end
    local level = LuaUserData.CreateStatic("Barotrauma.Level")
    local mp = LuaUserData.CreateStatic("Barotrauma.MultiPlayerCampaign")
    local kinds = LuaUserData.CreateEnumTable("Barotrauma.CampaignMode+InteractionType")
    if level == nil or mp == nil or kinds == nil or kinds.Store == nil then
        error("a type or enum the outpost checks need was not found", 0)
    end
    Level, MultiPlayerCampaign, InteractionType = level, mp, kinds
    return true
end

function M.campaign()
    local session = Game ~= nil and Game.GameSession or nil
    return session ~= nil and session.Campaign or nil
end

-- The location's stores (Location.Stores, a dictionary), sorted by identifier, so equal prices always pick the same
-- store.
function M.stores_of(location)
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
    local keyed = {}
    for i, info in ipairs(out) do keyed[i] = { id = tostring(info.Identifier), info = info, } end
    table.sort(keyed, function(a, b) return a.id < b.id end)
    for i, k in ipairs(keyed) do out[i] = k.info end
    return out
end

-- The merchant the controlled character can talk to now (a character whose CampaignInteractionType is Store, within
-- the game's interaction distance, Character.CanInteractWith(Character), Character.cs:6166), the nearest when there
-- are several; nil when none.
function M.merchant_in_reach(ctl)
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
function M.remote_allowed()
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
-- Where the player stands does not matter. Only the start outpost counts: place needs an outpost level
-- (IsLoadedFriendlyOutpost, Level.cs:552-557), whose one outpost is its start outpost, and such a level has no end
-- outpost (HasEndOutpost, Level.cs:4487-4495).
function M.docked_to_outpost()
    local loaded = Level.Loaded
    local main = Submarine ~= nil and Submarine.MainSub or nil
    if loaded == nil or main == nil then return false end
    local start = loaded.StartOutpost
    if start == nil then return false end
    local id = start.ID
    local subs = main.GetConnectedSubs()
    if type(subs) == "table" then
        for i = 1, #subs do
            local sub = subs[i]
            if sub ~= nil and sub.ID == id then return true end
        end
        return false
    end
    for sub in iter_clr(subs) do
        if sub ~= nil and sub.ID == id then return true end
    end
    return false
end

-- Whether the crew's sub is docked to a loaded outpost (friendly or not, with or without stores).
function M.is_docked_at_outpost()
    if Level == nil then return false end
    return (Level.IsLoadedOutpost == true or Level.IsLoadedFriendlyOutpost == true) and M.docked_to_outpost()
end

-- Where the crew is: "campaign" (not in a campaign), "outpost" (not docked at a friendly outpost with a store:
-- docked_to_outpost), else "ok" and { campaign, location, stores = array of StoreInfo (stores_of) }.
function M.place()
    local campaign = M.campaign()
    if campaign == nil then return "campaign", nil end
    if Level.IsLoadedFriendlyOutpost ~= true or not M.docked_to_outpost() then return "outpost", nil end
    local location = campaign.Map ~= nil and campaign.Map.CurrentLocation or nil
    if location == nil then return "outpost", nil end
    local stores = M.stores_of(location)
    if #stores == 0 then return "outpost", nil end
    return "ok", { campaign = campaign, location = location, stores = stores, }
end

-- Which of stores the player may reach now. needs_merchant: the tab's own "needs a merchant" switch. Returns "merchant"
-- (no merchant in reach while the merchant rule applies), else "ok", the stores reachable (only the merchant's store
-- when the rule applies), that store's id (nil otherwise) and whether this is multiplayer. Multiplayer: the server
-- refuses a store interaction unless a merchant is within 250 units or it allows remote campaign interactions
-- (server_MultiPlayerCampaign.cs:1075, :1798-1816; the client's own copy of that check is
-- MultiPlayerCampaign.HasCampaignInteractionAvailable, MultiPlayerCampaign.cs:1168-1187). So a client applies the
-- merchant rule whatever the switch says unless the server allows remote interactions, and also needs the game's own
-- check to pass.
function M.reach(stores, needs_merchant)
    local multiplayer = Game.IsMultiplayer == true
    local ctl = Character ~= nil and Character.Controlled or nil
    if multiplayer then
        if ctl == nil or MultiPlayerCampaign.HasCampaignInteractionAvailable(ctl, InteractionType.Store) ~= true then
            return "merchant"
        end
        if not M.remote_allowed() then needs_merchant = true end
    end
    local merchant_store = nil
    if needs_merchant then
        if ctl == nil then return "merchant" end
        local merchant = M.merchant_in_reach(ctl)
        if merchant == nil then return "merchant" end
        merchant_store = tostring(merchant.MerchantIdentifier)
        local only = {}
        for _, info in ipairs(stores) do
            if tostring(info.Identifier) == merchant_store then only[1] = info end
        end
        if #only == 0 then return "merchant" end
        stores = only
    end
    return "ok", stores, merchant_store, multiplayer
end

return M
