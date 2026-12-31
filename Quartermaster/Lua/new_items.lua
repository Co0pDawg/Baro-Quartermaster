-- Quartermaster Manifest "New" view model: tracks items gained aboard the submarine (and crew) since the player last
-- marked them seen, in a single-player campaign only (inert and hidden in multiplayer and outside a campaign).
-- Kept across rounds in one hidden string setting (ManifestUnseen, Config/Settings.xml, up to 5 campaigns, most
-- recently saved first), written only when the game saves (SaveUtil.SaveGame with isSavingOnLoading false), so quitting
-- without saving rolls back with the save. Bought goods delivered at once (CargoManager.PurchaseItems) and new cargo
-- crates spawned by buy.lua's cargo redirect are credited to the baseline so purchases are never counted as new;
-- deferred purchases, mission cargo, hired crew gear and sub switches are covered by the opening count at round start.
-- At the player's own outpost ("home": the predicate an add-on registers with set_home; none, never home) nothing can
-- become new: arriving freezes the new amounts, and until the crew has left a type's new amount is the frozen one, at
-- most what is aboard. Leaving makes everything else aboard the baseline.
-- Loaded by tablet.lua via dofile. Client-side only.
-- luacheck: read globals Quartermaster ConfigService SettingBase Hook Game LuaUserData

local SBQ = Quartermaster
local shared = SBQ.shared
local iter_clr = shared.iter_clr

local M = {}

M.STORE_SETTING = "ManifestUnseen"
M.STORE_FORMAT = "1"
M.MAX_CAMPAIGNS = 5
M.RETRY_INTERVAL = 1.0 -- seconds before retrying an incomplete count
M.HOME_INTERVAL = 1.0 -- seconds between two calls of the home predicate (set_home)
M.SAVE_PATCH_ID = "Quartermaster.new_items.save"
M.PURCHASE_BEFORE_PATCH_ID = "Quartermaster.new_items.purchase_before"
M.PURCHASE_AFTER_PATCH_ID = "Quartermaster.new_items.purchase_after"
M.ROUND_START_HOOK_NAME = "Quartermaster.new_items.roundStart"

-- Module state (reset on install / cl_reloadlua) ------------------------------------------------------------------

local deps = nil -- { manifest, items_per_frame, get_gene_words, is_enabled, try, log_error_once }
local store_setting = nil -- ISettingBase<string> for ManifestUnseen when found and writable for this load
local campaigns = {} -- array of { seed = string, unseen = { [key] = n } }, most recently saved first, max MAX_CAMPAIGNS
local baseline = nil -- { [key] = n } for the current round, nil until opening count completes
local baseline_seed = nil -- campaign seed that baseline belongs to
local frozen = nil -- { [key] = n } new amounts as the crew arrived home; not nil: they replace the baseline's (new_of)
local home_fn = nil -- set_home's predicate
local home, home_at = false, nil -- its last answer in this round, and when it was asked
-- The frame-budgeted manifest.new_pass in flight: the opening count (no baseline yet), the arrival's (home, nothing
-- frozen yet) or the departure's (away, still frozen).
local scan = nil
local scan_seed = nil
local retry_at = nil -- clock time to retry after an incomplete count
local round_started = false -- set on roundStart, cleared on roundEnd or no GameSession
-- After roundEnd until the next round is seen: "ended", then "stopped" once the game's round was seen not running.
local round_over = nil
local frame_seed = nil -- the campaign key as this frame's tick read it (nil: off or no campaign), for row_new and is_counting
local pending_purchase = nil -- { seed, store_id, before } between PurchaseItems Before and After
local version = 0 -- bumped whenever baseline, frozen, new counts or opening-count completion changes
local logged_errors = {}

local function log_error_once(context, err)
    local msg = context .. ": " .. (tostring(err):match("^[^\r\n]*") or "")
    if logged_errors[msg] then return end
    logged_errors[msg] = true
    SBQ.log("new items error (logged once) in " .. msg)
end

local function pass_try(context, fn)
    if deps ~= nil and deps.try ~= nil then
        return deps.try(context, fn)
    end
    local ok, value = pcall(fn)
    if ok then return value end
    log_error_once(context, value)
    return nil
end

-- Item keys & escaping (pure) -------------------------------------------------------------------------------------

local function norm_pid(pid)
    if pid == nil then return nil end
    local s = string.lower(tostring(pid))
    if s == "" then return nil end
    return s
end

-- Exact variant rule from manifest.lua's group_record (quality number, or gene string).
function M.record_variant(rec)
    local v = rec.variant
    if v == nil then
        v = type(rec.quality) == "number" and rec.quality or 0
    end
    return v
end

-- Canonical item key: lower-case pid + typed variant ("n" for number, "s" for string).
function M.item_key(pid, variant)
    local p = norm_pid(pid)
    if p == nil then return nil end
    if variant == nil then variant = 0 end
    if type(variant) == "number" then
        return p .. "\0n:" .. tostring(variant)
    end
    return p .. "\0s:" .. tostring(variant)
end

function M.record_key(rec)
    if rec == nil or rec.pid == nil then return nil end
    return M.item_key(rec.pid, M.record_variant(rec))
end

local function escape_part(s)
    return (s:gsub("[^%w _%.%-]", function(ch) return string.format("%%%02X", ch:byte()) end))
end

-- Decodes one escaped part preserving exact case, or nil when invalid.
local function unescape_part(raw)
    if type(raw) ~= "string" or raw == "" or raw:find("[^%w _%.%-%%]") ~= nil then return nil end
    local i = 1
    while true do
        local at = raw:find("%", i, true)
        if at == nil then break end
        if not raw:sub(at + 1, at + 2):match("^%x%x$") then return nil end
        i = at + 3
    end
    return (raw:gsub("%%(%x%x)", function(hex) return string.char(tonumber(hex, 16)) end))
end

local function parse_item_entry(entry)
    local raw_pid, vtype, raw_v, raw_n = entry:match("^([^|]+)|([ns])([^=]+)=(%d+)$")
    if raw_pid == nil then return nil end
    local pid = norm_pid(unescape_part(raw_pid))
    local decoded_v = unescape_part(raw_v)
    local n = tonumber(raw_n)
    if pid == nil or decoded_v == nil or n == nil or n < 1 or n ~= math.floor(n) then return nil end
    local v = decoded_v
    if vtype == "n" then
        v = tonumber(decoded_v)
        if v == nil then return nil end
    end
    return M.item_key(pid, v), n
end

-- Parses ManifestUnseen text into (campaigns_list, usable, bad_count, other_version).
-- A text that does not start with STORE_FORMAT (or has garbage before the first ";") returns usable = false so the
-- caller leaves it alone and never overwrites it.
function M.parse_store(text_value)
    if type(text_value) ~= "string" or text_value == "" then return {}, true, 0, false end
    local found_format, rest = text_value:match("^(%d+)(.*)$")
    if found_format ~= M.STORE_FORMAT or (rest ~= "" and rest:sub(1, 1) ~= ";") then
        return {}, false, 0, found_format ~= nil and found_format ~= M.STORE_FORMAT
    end
    local out, out_n, seen_seeds, bad = {}, 0, {}, 0
    for chunk in rest:gmatch(";([^;]*)") do
        local raw_seed, raw_items = chunk:match("^([^:]+):(.*)$")
        local seed = raw_seed ~= nil and unescape_part(raw_seed) or nil
        if seed == nil or seen_seeds[seed] then
            bad = bad + 1
        else
            seen_seeds[seed] = true
            local unseen = {}
            if raw_items ~= "" then
                local pos = 1
                local len = #raw_items
                while pos <= len + 1 do
                    local comma = raw_items:find(",", pos, true)
                    local entry = comma ~= nil and raw_items:sub(pos, comma - 1) or raw_items:sub(pos)
                    local key, count = parse_item_entry(entry)
                    if key == nil then
                        bad = bad + 1
                    elseif unseen[key] == nil then
                        unseen[key] = count
                    end
                    if comma == nil then break end
                    pos = comma + 1
                end
            end
            if out_n < M.MAX_CAMPAIGNS then
                out_n = out_n + 1
                out[out_n] = { seed = seed, unseen = unseen, }
            end
        end
    end
    return out, true, bad, false
end

local function format_item_key(key)
    local pid, vtype, vstr = key:match("^([^\0]+)\0([ns]):(.*)$")
    if pid == nil then return nil end
    return escape_part(pid) .. "|" .. vtype .. escape_part(vstr)
end

-- Serializes campaigns_list (most recently saved first, capped at MAX_CAMPAIGNS) into ManifestUnseen text.
function M.serialize_store(list)
    local parts, pn = { M.STORE_FORMAT, }, 1
    local limit = math.min(#list, M.MAX_CAMPAIGNS)
    for i = 1, limit do
        local camp = list[i]
        if camp ~= nil and type(camp.seed) == "string" and camp.seed ~= "" then
            local keys, kn = {}, 0
            for key, count in pairs(camp.unseen or {}) do
                if type(count) == "number" and count > 0 then
                    kn = kn + 1
                    keys[kn] = key
                end
            end
            table.sort(keys)
            local items, itn = {}, 0
            for j = 1, kn do
                local key = keys[j]
                local encoded = format_item_key(key)
                if encoded ~= nil then
                    itn = itn + 1
                    items[itn] = encoded .. "=" .. tostring(camp.unseen[key])
                end
            end
            pn = pn + 1
            parts[pn] = escape_part(camp.seed) .. ":" .. table.concat(items, ",")
        end
    end
    return table.concat(parts, ";")
end

-- Store (ConfigService, matching item_prefs.lua) ------------------------------------------------------------------

local function value_of(setting)
    return setting.Value
end

local function setting_value(setting, context)
    if setting == nil then return nil end
    local ok, value = pcall(value_of, setting)
    if ok then return value end
    log_error_once(context, value)
    return nil, false
end

local function find_store_setting()
    if ConfigService == nil or SettingBase == nil or SettingBase.String == nil or SBQ.Package == nil then
        SBQ.log("new items: setting " .. M.STORE_SETTING .. " not available; unseen counts last until the Lua reloads.")
        return nil
    end
    local ok, found, setting = pcall(function()
        return ConfigService.TryGetConfig(SettingBase.String, SBQ.Package, M.STORE_SETTING)
    end)
    if not ok then
        SBQ.log("new items: reading " .. M.STORE_SETTING .. " failed ("
            .. (tostring(found):match("^[^\r\n]*") or "") .. "); unseen counts last until the Lua reloads.")
        return nil
    end
    if found == true and setting ~= nil then return setting end
    SBQ.log("new items: setting not found: " .. M.STORE_SETTING .. "; unseen counts last until the Lua reloads.")
    return nil
end

local function read_store()
    local text_value, readable = setting_value(store_setting, "reading " .. M.STORE_SETTING)
    if readable == false then
        campaigns = {}
        store_setting = nil
        return
    end
    local parsed, usable, bad, other_version = M.parse_store(text_value)
    if not usable then
        SBQ.log("new items: the saved unseen counts " .. (other_version
            and "are from another version of the mod" or "could not be read")
            .. "; they are left as they are, nothing is marked unseen, and changes last until the Lua reloads.")
        campaigns = {}
        store_setting = nil
        return
    end
    if bad > 0 then
        SBQ.log("new items: " .. bad .. " saved unseen entries could not be read and were dropped; the others are kept.")
    end
    campaigns = parsed
end

local function write_store()
    if store_setting == nil then return end
    local value = M.serialize_store(campaigns)
    local current, readable = setting_value(store_setting, "reading " .. M.STORE_SETTING)
    if readable == false then
        store_setting = nil
        return
    end
    if current == value then return end
    local ok, set = pcall(function() return store_setting.TrySetValue(value) end)
    if not ok or set ~= true then
        log_error_once("writing " .. M.STORE_SETTING .. " (unseen counts last until the Lua reloads)",
            ok and "the setting refused the value" or set)
        store_setting = nil
        return
    end
    local saved, err = pcall(function() ConfigService.SaveConfigValue(store_setting) end)
    if not saved and not tostring(err):find("cannot convert clr type", 1, true) then
        log_error_once("saving " .. M.STORE_SETTING .. " (unseen counts last until the Lua reloads)", err)
    end
end

local function stored_unseen_for(seed)
    for i = 1, #campaigns do
        if campaigns[i].seed == seed then return campaigns[i].unseen end
    end
    return {}
end

local function save_campaign_unseen(seed, unseen)
    local next_list, n = { { seed = seed, unseen = unseen, }, }, 1
    for i = 1, #campaigns do
        local camp = campaigns[i]
        if camp.seed ~= seed and n < M.MAX_CAMPAIGNS then
            n = n + 1
            next_list[n] = camp
        end
    end
    campaigns = next_list
    write_store()
end

-- Game state helpers (zero per-frame closures) --------------------------------------------------------------------

local function is_enabled()
    if deps == nil or deps.is_enabled == nil then return true end
    return deps.is_enabled() == true
end

local function read_campaign_seed()
    local session = Game.GameSession
    local campaign = session ~= nil and session.Campaign or nil
    local map = campaign ~= nil and campaign.Map or nil
    return map ~= nil and map.Seed or nil
end

local function campaign_key()
    if Game == nil or Game.IsSingleplayer ~= true or Game.IsMultiplayer == true then return nil end
    if Game.GameSession == nil then return nil end
    local ok, seed = pcall(read_campaign_seed)
    if not ok or type(seed) ~= "string" or seed == "" then return nil end
    return seed
end

local function read_round_running()
    local session = Game.GameSession
    return session ~= nil and session.IsRunning == true
end

local function is_round_running()
    if round_started then return true end
    if Game == nil or Game.GameSession == nil then return false end
    local ok, running = pcall(read_round_running)
    return ok and running == true
end

-- Drops the count in flight; the next one starts at the next tick that wants one.
local function drop_scan()
    scan = nil
    scan_seed = nil
    retry_at = nil
end

local function drop_baseline()
    local had = baseline ~= nil or scan ~= nil
    baseline = nil
    baseline_seed = nil
    frozen = nil
    home, home_at = false, nil
    drop_scan()
    pending_purchase = nil
    if had then version = version + 1 end
end

-- A round that ended (round_end) and is seen running again without a roundStart is a new one: its baseline goes. Only
-- after it was seen not running, so the save after EndRound still finds the baseline.
local function check_round_over()
    if round_over == nil then return end
    local ok, running = pcall(read_round_running)
    if not ok then return end
    if not running then
        round_over = "stopped"
    elseif round_over == "stopped" then
        round_over = nil
        drop_baseline()
    end
end

-- Whether the crew is home, asked every HOME_INTERVAL; a predicate that raises is logged once and means no.
local function poll_home(now)
    if home_fn == nil then
        home = false
        return
    end
    if home_at ~= nil and now - home_at < M.HOME_INTERVAL then return end
    home_at = now
    local ok, at_home = pcall(home_fn)
    if not ok then log_error_once("home", at_home) end
    home = ok and at_home == true
end

-- The new copies of a key with n aboard.
local function new_of(key, n)
    if frozen ~= nil then return math.min(frozen[key] or 0, n) end
    return math.max(0, n - (baseline[key] or 0))
end

-- { [key] = new copies above 0 } of a count.
local function new_amounts(counts)
    local out = {}
    for key, n in pairs(counts) do
        local new = new_of(key, n)
        if new > 0 then out[key] = new end
    end
    return out
end

-- The baseline that leaves unseen's amounts of a count new.
local function baseline_for(counts, unseen)
    local out = {}
    for key, n in pairs(counts) do
        local base = n - math.min(unseen[key] or 0, n)
        if base > 0 then out[key] = base end
    end
    return out
end

local function count_pass(pass)
    local counts = {}
    local records = pass.records
    local n = pass.record_count or #records
    for i = 1, n do
        local rec = records[i]
        if rec ~= nil and rec.pid ~= nil then
            local key = M.record_key(rec)
            if key ~= nil then
                counts[key] = (counts[key] or 0) + 1
            end
        end
    end
    return counts
end

-- Save patch (Barotrauma.SaveUtil.SaveGame, Before) ---------------------------------------------------------------
-- Runs synchronously on real saves (isSavingOnLoading == false) when this campaign has a baseline, on a count of its
-- own: the frozen amounts while there are some, else what is above the baseline, whether or not an arrival's or a
-- departure's count is still to end. Never sets PreventExecution, never returns a value, and wraps everything in pcall
-- so it can never stop the game saving.

local function handle_save(ptable)
    if not is_enabled() then return end
    if ptable ~= nil and ptable["isSavingOnLoading"] == true then return end
    local seed = campaign_key()
    if seed == nil or baseline == nil or baseline_seed ~= seed then return end
    if deps == nil or deps.manifest == nil then return end
    local pass = deps.manifest.new_pass(pass_try, deps.get_gene_words(), nil)
    deps.manifest.step(pass, math.huge)
    if not pass.complete then return end
    save_campaign_unseen(seed, new_amounts(count_pass(pass)))
end

local function on_save_before(_, ptable)
    local ok, err = pcall(handle_save, ptable)
    if not ok then
        log_error_once("SaveUtil.SaveGame", err)
    end
end

-- Purchase patches (Barotrauma.CargoManager.PurchaseItems, Before + After) ----------------------------------------
-- Reads DeliverImmediately quantities from GetPurchasedItems(storeIdentifier, false) before and after PurchaseItems,
-- crediting the difference to baseline[pid, variant 0]. Covers both the vanilla store and buy.lua in one path.

local function read_immediate_purchases(cm, store_id)
    local out = {}
    if cm == nil or store_id == nil then return out end
    local list = cm.GetPurchasedItems(store_id, false)
    if list == nil then return out end
    for pi in iter_clr(list) do
        if pi ~= nil and pi.DeliverImmediately == true then
            local pid = norm_pid(pi.ItemPrefabIdentifier)
            local qty = tonumber(pi.Quantity) or 0
            if pid ~= nil and qty > 0 then
                out[pid] = (out[pid] or 0) + qty
            end
        end
    end
    return out
end

local function handle_purchase_before(instance, ptable)
    pending_purchase = nil
    if not is_enabled() then return end
    local seed = campaign_key()
    if seed == nil or instance == nil or ptable == nil then return end
    local store_id = ptable["storeIdentifier"]
    if store_id == nil then return end
    pending_purchase = {
        seed = seed,
        store_id = store_id,
        before = read_immediate_purchases(instance, store_id),
    }
end

local function handle_purchase_after(instance)
    local pending = pending_purchase
    pending_purchase = nil
    if pending == nil or not is_enabled() then return end
    local seed = campaign_key()
    if seed == nil or seed ~= pending.seed or instance == nil then return end
    local after = read_immediate_purchases(instance, pending.store_id)
    local deltas = nil
    for pid, qty in pairs(after) do
        local diff = qty - (pending.before[pid] or 0)
        if diff > 0 then
            deltas = deltas or {}
            deltas[pid] = diff
        end
    end
    if deltas == nil then return end
    -- A count in flight starts again, so it has the delivered items; the opening one has no baseline to credit yet.
    if scan ~= nil then drop_scan() end
    if baseline == nil or baseline_seed ~= seed then return end
    for pid, diff in pairs(deltas) do
        local key = M.item_key(pid, 0)
        if key ~= nil then
            baseline[key] = (baseline[key] or 0) + diff
        end
    end
    version = version + 1
end

local function on_purchase_before(instance, ptable)
    local ok, err = pcall(handle_purchase_before, instance, ptable)
    if not ok then
        pending_purchase = nil
        log_error_once("CargoManager.PurchaseItems.Before", err)
    end
end

local function on_purchase_after(instance)
    local ok, err = pcall(handle_purchase_after, instance)
    if not ok then
        log_error_once("CargoManager.PurchaseItems.After", err)
    end
end

-- Crate credit from buy.lua's cargo redirect (CargoManager.DeliverItemsToSub's return value: ImmutableArray<Item>
-- holding both the spawned bought items and any newly created cargo crates). Subtracting the delivered PurchasedItem
-- quantities leaves only the newly spawned crates, avoiding double-counting bought items.
function M.credit_delivery(spawned, items)
    if spawned == nil or not is_enabled() then return end
    local seed = campaign_key()
    if seed == nil then return end
    local bought = {}
    if type(items) == "table" then
        for i = 1, #items do
            local pi = items[i]
            if pi ~= nil and pi.Delivered == true then
                local pid = norm_pid(pi.ItemPrefabIdentifier)
                local qty = tonumber(pi.Quantity) or 0
                if pid ~= nil and qty > 0 then
                    bought[pid] = (bought[pid] or 0) + qty
                end
            end
        end
    end
    local crates = nil
    for item in iter_clr(spawned) do
        if item ~= nil and item.Removed ~= true then
            local prefab = item.Prefab
            local pid = prefab ~= nil and norm_pid(prefab.Identifier) or nil
            if pid ~= nil then
                local left = bought[pid] or 0
                if left > 0 then
                    bought[pid] = left - 1
                else
                    local q = item.Quality
                    local key = M.item_key(pid, type(q) == "number" and q or 0)
                    if key ~= nil then
                        crates = crates or {}
                        crates[key] = (crates[key] or 0) + 1
                    end
                end
            end
        end
    end
    if crates == nil then return end
    if scan ~= nil then drop_scan() end
    if baseline == nil or baseline_seed ~= seed then return end
    for key, qty in pairs(crates) do
        baseline[key] = (baseline[key] or 0) + qty
    end
    version = version + 1
end

-- Public lifecycle & UI API ---------------------------------------------------------------------------------------

local function on_round_start()
    drop_baseline()
    round_over = nil
    round_started = true
end

function M.on_round_start()
    local ok, err = pcall(on_round_start)
    if not ok then log_error_once("roundStart", err) end
end

-- Keep baseline (and frozen) across roundEnd because SaveUtil.SaveGame runs after EndRound.
function M.round_end()
    round_started = false
    round_over = "ended"
    drop_scan()
    pending_purchase = nil
end

-- fn(): whether the crew is at the player's own outpost, docked; cheap, called about once a second in a round. nil: none.
function M.set_home(fn)
    home_fn = type(fn) == "function" and fn or nil
    home_at = nil
end

-- A complete count: the opening one sets the baseline from the stored unseen counts, the arrival's freezes the new
-- amounts and the departure's turns the frozen ones into the baseline. A round that starts home is frozen at once.
local function use_counts(counts, seed)
    if baseline == nil then
        baseline = baseline_for(counts, stored_unseen_for(seed))
        baseline_seed = seed
        if home then frozen = new_amounts(counts) end
    elseif frozen == nil then
        frozen = new_amounts(counts)
    else
        baseline = baseline_for(counts, frozen)
        frozen = nil
    end
    version = version + 1
end

-- Per-frame step called from tablet.lua's think hook (whether or not a window is open). Never steps the count in a frame
-- that also stepped tablet's own pass. Zero allocation when idle.
function M.tick(now, tablet_stepped_pass)
    check_round_over()
    frame_seed = nil
    if not is_enabled() then
        if scan ~= nil or retry_at ~= nil or pending_purchase ~= nil then
            drop_scan()
            pending_purchase = nil
        end
        return
    end
    local seed = campaign_key()
    frame_seed = seed
    if seed == nil then
        if Game == nil or Game.GameSession == nil then
            if baseline ~= nil or scan ~= nil or round_started then
                round_started = false
                drop_baseline()
            end
        elseif scan ~= nil then
            drop_scan()
        end
        return
    end
    if baseline_seed ~= nil and baseline_seed ~= seed then
        drop_baseline()
    end
    if scan ~= nil and scan_seed ~= seed then
        drop_scan()
    end
    -- Between rounds the level is gone: the amounts stay as they are for the save.
    if baseline ~= nil and round_over ~= nil then return end
    if baseline == nil and not is_round_running() then return end
    poll_home(now)
    if baseline ~= nil and home == (frozen ~= nil) then
        if scan ~= nil or retry_at ~= nil then drop_scan() end
        return
    end
    if tablet_stepped_pass then return end
    if scan == nil then
        if retry_at ~= nil and now < retry_at then return end
        retry_at = nil
        scan = deps.manifest.new_pass(pass_try, deps.get_gene_words(), nil)
        scan_seed = seed
    end
    local ok, done = pcall(deps.manifest.step, scan, deps.items_per_frame)
    if not ok then
        log_error_once("counting", done)
        drop_scan()
        retry_at = now + M.RETRY_INTERVAL
        return
    end
    if not done then return end
    local finished = scan
    drop_scan()
    if not finished.complete then
        retry_at = now + M.RETRY_INTERVAL
        return
    end
    use_counts(count_pass(finished), seed)
end

-- True when the feature is active for the current session (single-player campaign and ManifestNew on).
function M.is_available()
    return is_enabled() and campaign_key() ~= nil
end

-- True while waiting for the opening count to establish a baseline for this campaign. The list asks once per category
-- button, so the frame's campaign key serves when there is one.
function M.is_counting()
    local seed = frame_seed or is_enabled() and campaign_key() or nil
    if seed == nil then return false end
    return baseline == nil or baseline_seed ~= seed
end

function M.version()
    return version
end

-- Total new copies across every variant of row (0 when inactive, counting, or 0 row), kept on the row until the version
-- changes: each count makes new rows, and the list asks for every row's several times a redraw. Reads no game object
-- (frame_seed).
function M.row_new(row)
    if baseline == nil or frame_seed ~= baseline_seed then return 0 end
    if row == nil or row.total == 0 or row.by_variant == nil then return 0 end
    if row.new_version == version then return row.new_count end
    local pid_lower = norm_pid(row.pid)
    if pid_lower == nil then return 0 end
    local total = 0
    for v, n in pairs(row.by_variant) do
        if type(n) == "number" and n > 0 then
            total = total + new_of(M.item_key(pid_lower, v), n)
        end
    end
    row.new_count, row.new_version = total, version
    return total
end

-- Marks the copies row shows seen: per variant the baseline rises to them (never falls, so a purchase credited since the
-- row was counted stays).
local function mark_row(row)
    local pid_lower = row ~= nil and row.by_variant ~= nil and norm_pid(row.pid) or nil
    if pid_lower == nil then return end
    for v, n in pairs(row.by_variant) do
        if type(n) == "number" and n > 0 then
            local key = M.item_key(pid_lower, v)
            baseline[key] = math.max(baseline[key] or 0, n)
        end
    end
end

-- Marks shown_rows (what is currently shown on screen, not a newer scan) seen, whatever the search or category. Home,
-- nothing stays frozen, a type now all at the outpost included: brought back, it is not new. Never writes the store.
function M.mark_all_seen(shown_rows)
    if not is_enabled() or baseline == nil or shown_rows == nil then return false end
    if campaign_key() ~= baseline_seed then return false end
    for i = 1, #shown_rows do mark_row(shown_rows[i]) end
    if frozen ~= nil then frozen = {} end
    version = version + 1
    return true
end

-- Marks one row (as currently shown on screen) seen; home, nothing of its item type stays frozen. Never writes the store.
function M.mark_pid_seen(row)
    if not is_enabled() or baseline == nil or row == nil or row.pid == nil then return false end
    if campaign_key() ~= baseline_seed then return false end
    mark_row(row)
    if frozen ~= nil then
        -- The item type's other variants too, now all at the outpost.
        local prefix = norm_pid(row.pid) .. "\0"
        for key in pairs(frozen) do
            if key:sub(1, #prefix) == prefix then frozen[key] = nil end
        end
    end
    version = version + 1
    return true
end

-- Read-only state accessors (for tests).
function M.get_baseline()
    return baseline, baseline_seed
end

function M.get_campaigns()
    return campaigns
end

-- The new amounts frozen at home, nil while away.
function M.get_frozen()
    return frozen
end

function M.is_opening_in_flight()
    return scan ~= nil and baseline == nil
end

local function install_patches()
    pcall(function()
        Hook.RemovePatch(M.SAVE_PATCH_ID, "Barotrauma.SaveUtil", "SaveGame", Hook.HookMethodType.Before)
    end)
    pcall(function()
        Hook.RemovePatch(M.PURCHASE_BEFORE_PATCH_ID, "Barotrauma.CargoManager", "PurchaseItems", Hook.HookMethodType.Before)
    end)
    pcall(function()
        Hook.RemovePatch(M.PURCHASE_AFTER_PATCH_ID, "Barotrauma.CargoManager", "PurchaseItems", Hook.HookMethodType.After)
    end)
    local ok_save, err_save = pcall(function()
        Hook.Patch(M.SAVE_PATCH_ID, "Barotrauma.SaveUtil", "SaveGame", on_save_before, Hook.HookMethodType.Before)
    end)
    if not ok_save then log_error_once("Hook.Patch(SaveUtil.SaveGame)", err_save) end
    local ok_pb, err_pb = pcall(function()
        Hook.Patch(M.PURCHASE_BEFORE_PATCH_ID, "Barotrauma.CargoManager", "PurchaseItems", on_purchase_before,
            Hook.HookMethodType.Before)
    end)
    if not ok_pb then log_error_once("Hook.Patch(CargoManager.PurchaseItems.Before)", err_pb) end
    local ok_pa, err_pa = pcall(function()
        Hook.Patch(M.PURCHASE_AFTER_PATCH_ID, "Barotrauma.CargoManager", "PurchaseItems", on_purchase_after,
            Hook.HookMethodType.After)
    end)
    if not ok_pa then log_error_once("Hook.Patch(CargoManager.PurchaseItems.After)", err_pa) end
end

function M.install(opts)
    deps = opts
    store_setting = nil
    campaigns = {}
    baseline = nil
    baseline_seed = nil
    frozen = nil
    home_fn, home, home_at = nil, false, nil
    drop_scan()
    round_started = false
    round_over = nil
    frame_seed = nil
    pending_purchase = nil
    version = 0
    logged_errors = {}
    for _, type_name in ipairs({ "Barotrauma.Map", "Barotrauma.CargoManager", "Barotrauma.PurchasedItem", }) do
        pcall(function() LuaUserData.RegisterType(type_name) end)
    end
    store_setting = find_store_setting()
    if store_setting ~= nil then read_store() end
    install_patches()
    local ok_hook, err_hook = pcall(function()
        Hook.Add("roundStart", M.ROUND_START_HOOK_NAME, M.on_round_start)
    end)
    if not ok_hook then log_error_once("Hook.Add(roundStart)", err_hook) end
end

return M
