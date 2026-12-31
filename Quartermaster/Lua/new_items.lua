-- Quartermaster Manifest "New" view model: tracks items gained aboard the submarine (and crew) since the player last
-- marked them seen, in a single-player campaign only (inert and hidden in multiplayer and outside a campaign).
-- Kept across rounds in the campaign's own save: one entry of its CampaignMetadata (M.STORE_KEY), written only as the
-- game saves (GameSession.Save with isSavingOnLoading false), so each save has the amounts of its time and quitting
-- without saving rolls back with the save. Bought goods delivered at once (CargoManager.PurchaseItems) and new cargo
-- crates spawned by buy.lua's cargo redirect are credited to the baseline so a store's goods are never counted as new (a
-- vending machine's are: it is a fabricator that takes money); deferred purchases, mission cargo, hired crew gear and
-- sub switches are covered by the opening count at round start.
-- At the player's own outpost ("home": the predicate an add-on registers with set_home; none, never home) nothing can
-- become new: arriving freezes the new amounts, and until the crew has left a type's new amount is the frozen one, at
-- most what is aboard. Leaving makes everything else aboard the baseline. The switch (is_enabled) turned off in a round
-- freezes them the same way until it is on again, so nothing gained while off is new.
-- Loaded by tablet.lua via dofile. Client-side only.
-- luacheck: read globals Quartermaster Hook Game LuaUserData

local SBQ = Quartermaster
local shared = SBQ.shared
local iter_clr = shared.iter_clr

local M = {}

M.STORE_KEY = "quartermaster.unseen"
M.STORE_FORMAT = "1"
M.RETRY_INTERVAL = 1.0 -- seconds before retrying an incomplete count
M.HOME_INTERVAL = 1.0 -- seconds between two calls of the home predicate (set_home)
M.GROUP_PER_TICK = 100 -- records of a finished count grouped in one tick
M.SAVE_PATCH_ID = "Quartermaster.new_items.save"
M.PURCHASE_BEFORE_PATCH_ID = "Quartermaster.new_items.purchase_before"
M.PURCHASE_AFTER_PATCH_ID = "Quartermaster.new_items.purchase_after"
M.ROUND_START_HOOK_NAME = "Quartermaster.new_items.roundStart"

-- Module state (reset on install / cl_reloadlua) ------------------------------------------------------------------

local deps = nil -- { manifest, items_per_frame, get_gene_words, is_enabled, try }
local store_key = nil -- M.STORE_KEY as an Identifier, built at its first use
-- { [seed] = unseen } as last saved in this load, read only while the campaign's metadata cannot be reached
local kept = {}
local patched = false -- every patch is in place: without one the amounts would be wrong, so New is off (is_enabled)
local baseline = nil -- { [key] = n } for the current round, nil until opening count completes
local baseline_seed = nil -- campaign seed that baseline belongs to
-- The deliveries put in the baseline, numbered: rows counted before one lack its goods (M.rows_counted). credits:
-- { [key] = { { seq, qty }, ... } } of the current round; credit_seq: the last one's number, never reset in a load.
local credits, credit_seq = {}, 0
-- { [key] = n } new amounts as the crew arrived home or the switch went off; not nil: they replace the baseline's (new_of)
local frozen = nil
local home_fn = nil -- set_home's predicate
local home, home_at = false, nil -- its last answer in this round, and when it was asked
-- The count in flight: { pass (manifest.new_pass's, a frame's budget a tick), counts (nil until the pass is complete, then
-- its records are grouped into it, GROUP_PER_TICK a tick), next (the record to go on with) }. It is the opening count (no
-- baseline yet), the arrival's (home or off, nothing frozen yet) or the departure's (away and on, still frozen).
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

-- ASCII spelled out: %w takes any Unicode letter in MoonSharp. There a character above U+00FF is escaped as "?": a type
-- with one in its identifier loses its new amount at the next round.
local function escape_part(s)
    return (s:gsub("[^A-Za-z0-9 _%.%-]", function(ch) return string.format("%%%02X", ch:byte()) end))
end

-- Decodes one escaped part preserving exact case, or nil when invalid.
local function unescape_part(raw)
    if type(raw) ~= "string" or raw == "" or raw:find("[^A-Za-z0-9 _%.%-%%]") ~= nil then return nil end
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

-- Parses a campaign's stored text into (unseen, usable, bad_count, other_version): "<format>;<entry>,<entry>...", an
-- entry "<pid>|<n or s><variant>=<count>". A text that does not start with STORE_FORMAT and ";" is not usable: the
-- caller leaves it alone and never overwrites it.
function M.parse_store(text_value)
    local found_format, rest = text_value:match("^(%d+);(.*)$")
    if found_format ~= M.STORE_FORMAT then
        return {}, false, 0, found_format ~= nil
    end
    local unseen, bad = {}, 0
    for entry in rest:gmatch("[^,]+") do
        local key, count = parse_item_entry(entry)
        if key == nil then
            bad = bad + 1
        elseif unseen[key] == nil then
            unseen[key] = count
        end
    end
    return unseen, true, bad, false
end

local function format_item_key(key)
    local pid, vtype, vstr = key:match("^([^\0]+)\0([ns]):(.*)$")
    if pid == nil then return nil end
    return escape_part(pid) .. "|" .. vtype .. escape_part(vstr)
end

-- The text of { [key] = new copies }: the format alone with none.
function M.serialize_store(unseen)
    local keys, kn = {}, 0
    for key, count in pairs(unseen) do
        if type(count) == "number" and count > 0 then
            kn = kn + 1
            keys[kn] = key
        end
    end
    table.sort(keys)
    local items, itn = {}, 0
    for i = 1, kn do
        local encoded = format_item_key(keys[i])
        if encoded ~= nil then
            itn = itn + 1
            items[itn] = encoded .. "=" .. tostring(unseen[keys[i]])
        end
    end
    return M.STORE_FORMAT .. ";" .. table.concat(items, ",")
end

-- Whether a text may go into the save. CampaignMetadata.Save raises on a null value or a character XML does not allow,
-- and the game then gives up the whole save; a blank value is an error at every load.
function M.is_storable(text_value)
    return type(text_value) == "string" and text_value:find("^%d+;") ~= nil
        and text_value:find("[^A-Za-z0-9 _%.%-%%|=,;]") == nil
end

-- Store (CampaignMode.CampaignMetadata, a dictionary the game writes into the campaign's save) ---------------------

-- An Identifier, by its constructor (as sell.identifier). Raises when the type cannot be reached.
local function make_identifier(text)
    LuaUserData.RegisterType("Barotrauma.Identifier")
    local static = LuaUserData.CreateStatic("Barotrauma.Identifier")
    local id = static ~= nil and static.__new(text) or nil
    if id == nil then error("no Identifier was built", 0) end
    return id
end

local function read_metadata()
    if store_key == nil then store_key = make_identifier(M.STORE_KEY) end
    local metadata = Game.GameSession.Campaign.CampaignMetadata
    if metadata == nil then error("the campaign has no metadata", 0) end
    -- Not GetString: the game logs an error of its own when the value is no string.
    if metadata.HasKey(store_key) ~= true then return metadata, nil end
    return metadata, metadata.GetValue(store_key)
end

-- This campaign's metadata and what is stored in it (nil: nothing); nothing (logged once) when it cannot be reached.
local function stored_value()
    local ok, metadata, value = pcall(read_metadata)
    if ok then return metadata, value end
    log_error_once("the campaign's metadata (unseen counts last until the Lua reloads)", metadata)
    return nil, nil
end

-- parse_store of a stored value, not usable when it is no string; one that is not usable is logged once.
local function parse_value(value)
    local unseen, usable, bad, other_version = {}, false, 0, false
    if type(value) == "string" then unseen, usable, bad, other_version = M.parse_store(value) end
    if not usable then
        log_error_once("the campaign's saved unseen counts", (other_version and "they are from another version of the mod"
            or "they could not be read") .. "; they are left as they are and new amounts last until the round ends")
    end
    return unseen, usable, bad
end

local function load_unseen(seed)
    local metadata, value = stored_value()
    if metadata == nil then return kept[seed] or {} end
    if value == nil then return {} end
    local unseen, _, bad = parse_value(value)
    if bad > 0 then
        SBQ.log("new items: " .. bad .. " saved unseen entries could not be read and were dropped; the others are kept.")
    end
    return unseen
end

-- The text is built and checked before the metadata is touched; what is stored and not usable is never written over.
local function save_unseen(seed, unseen)
    local text_value = M.serialize_store(unseen)
    if not M.is_storable(text_value) then
        log_error_once("saving the unseen counts", "their text cannot go into a save; the last saved ones stay")
        return
    end
    local metadata, value = stored_value()
    if metadata == nil then
        kept[seed] = unseen
        return
    end
    if value ~= nil then
        local _, usable = parse_value(value)
        if not usable then return end
    end
    metadata.SetValue(store_key, text_value)
end

-- Game state helpers (zero per-frame closures) --------------------------------------------------------------------

local function is_enabled()
    if not patched then return false end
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
    if not ok then
        log_error_once("reading the campaign", seed)
        return nil
    end
    if type(seed) ~= "string" or seed == "" then return nil end
    return seed
end

local function read_round_running()
    local session = Game.GameSession
    return session ~= nil and session.IsRunning == true
end

-- Whether the game's round runs; nil (logged once) when it cannot be read.
local function round_running()
    local ok, running = pcall(read_round_running)
    if ok then return running end
    log_error_once("reading the round's state", running)
    return nil
end

local function is_round_running()
    if round_started then return true end
    if Game == nil or Game.GameSession == nil then return false end
    return round_running() == true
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
    credits = {}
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
    local running = round_running()
    if running == nil then return end
    if not running then
        round_over = "stopped"
    elseif round_over == "stopped" then
        round_over = nil
        drop_baseline()
    end
end

-- Whether the crew is home, asked every HOME_INTERVAL; one that raises is logged once and changes nothing.
local function poll_home(now)
    if home_fn == nil then
        home = false
        return
    end
    if home_at ~= nil and now - home_at < M.HOME_INTERVAL then return end
    home_at = now
    local ok, at_home = pcall(home_fn)
    if not ok then
        log_error_once("home", at_home)
        return
    end
    home = at_home == true
end

-- A delivery of qty copies of a key: seen.
local function credit(key, qty)
    credit_seq = credit_seq + 1
    local list = credits[key]
    if list == nil then
        list = {}
        credits[key] = list
    end
    list[#list + 1] = { credit_seq, qty, }
    if baseline ~= nil then baseline[key] = (baseline[key] or 0) + qty end
end

-- The copies of a key delivered after the credit numbered mark.
local function credited_since(key, mark)
    local list = credits[key]
    if list == nil or mark >= credit_seq then return 0 end
    local n = 0
    for i = #list, 1, -1 do
        if list[i][1] <= mark then break end
        n = n + list[i][2]
    end
    return n
end

-- The new copies of a key with n aboard when the credit numbered mark was the last.
local function new_of(key, n, mark)
    if frozen ~= nil then return math.min(frozen[key] or 0, n) end
    return math.max(0, n + credited_since(key, mark) - (baseline[key] or 0))
end

-- { [key] = new copies above 0 } of a count.
local function new_amounts(counts)
    local out = {}
    for key, n in pairs(counts) do
        local new = new_of(key, n, credit_seq)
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

-- Adds a complete pass's records first..last to counts.
local function group_records(pass, counts, first, last)
    local records = pass.records
    for i = first, last do
        local rec = records[i]
        if rec ~= nil and rec.pid ~= nil then
            local key = M.record_key(rec)
            if key ~= nil then
                counts[key] = (counts[key] or 0) + 1
            end
        end
    end
end

local function record_count(pass)
    return pass.record_count or #pass.records
end

-- One tick of a count: a budget of items read, then of records grouped. True once it ended (without counts: incomplete).
local function step_scan(count)
    local pass = count.pass
    if count.counts == nil then
        if not deps.manifest.step(pass, deps.items_per_frame) then return false end
        if not pass.complete then return true end
        count.counts, count.next = {}, 1
        return false
    end
    local n = record_count(pass)
    local last = math.min(count.next + M.GROUP_PER_TICK - 1, n)
    group_records(pass, count.counts, count.next, last)
    count.next = last + 1
    return last >= n
end

-- Save patch (Barotrauma.GameSession.Save, Before) ----------------------------------------------------------------
-- Not SaveUtil.SaveGame, its caller: LuaCs refuses every patch on SaveUtil. Not CampaignMetadata.Save, further in: the
-- crew's items are deleted by then. An exception there makes the game give up the save.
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
    local counts = {}
    group_records(pass, counts, 1, record_count(pass))
    save_unseen(seed, new_amounts(counts))
end

local function on_save_before(_, ptable)
    local ok, err = pcall(handle_save, ptable)
    if not ok then
        log_error_once("GameSession.Save", err)
    end
end

-- Purchase patches (Barotrauma.CargoManager.PurchaseItems, Before + After) ----------------------------------------
-- Reads DeliverImmediately quantities from GetPurchasedItems(storeIdentifier, false) before and after PurchaseItems,
-- crediting the difference to the baseline, as the variant of a fresh copy. Covers both the vanilla store and buy.lua in
-- one path. With the switch off too: the count that freezes the new amounts may be running, and the rows shown once on
-- may be older.

local function is_gene(purchased)
    local prefab = purchased.ItemPrefab
    return prefab ~= nil and prefab.ConfigElement.GetChildElement("geneticmaterial") ~= nil
end

-- The variant the Manifest records for a fresh copy of a PurchasedItem's type (shared.item_variant): "clean" for one whose
-- XML has a GeneticMaterial component, else quality 0.
local function fresh_variant(purchased)
    local ok, gene = pcall(is_gene, purchased)
    if ok then return gene and "clean" or 0 end
    log_error_once("reading a bought item's components", gene)
    return 0
end

-- { [pid] = copies } delivered at once by the store so far, and { [pid] = a PurchasedItem of it }.
local function read_immediate_purchases(cm, store_id)
    local out, entries = {}, {}
    if cm == nil or store_id == nil then return out, entries end
    local list = cm.GetPurchasedItems(store_id, false)
    if list == nil then return out, entries end
    for pi in iter_clr(list) do
        if pi ~= nil and pi.DeliverImmediately == true then
            local pid = norm_pid(pi.ItemPrefabIdentifier)
            local qty = tonumber(pi.Quantity) or 0
            if pid ~= nil and qty > 0 then
                out[pid] = (out[pid] or 0) + qty
                entries[pid] = pi
            end
        end
    end
    return out, entries
end

local function handle_purchase_before(instance, ptable)
    pending_purchase = nil
    local seed = campaign_key()
    if seed == nil or instance == nil or ptable == nil then return end
    local store_id = ptable["storeIdentifier"]
    if store_id == nil then return end
    pending_purchase = {
        seed = seed,
        store_id = store_id,
        before = (read_immediate_purchases(instance, store_id)),
    }
end

local function handle_purchase_after(instance)
    local pending = pending_purchase
    pending_purchase = nil
    if pending == nil then return end
    local seed = campaign_key()
    if seed == nil or seed ~= pending.seed or instance == nil then return end
    local after, entries = read_immediate_purchases(instance, pending.store_id)
    local deltas = nil
    for pid, qty in pairs(after) do
        local diff = qty - (pending.before[pid] or 0)
        if diff > 0 then
            deltas = deltas or {}
            deltas[pid] = diff
        end
    end
    if deltas == nil then return end
    -- A count in flight starts again, so it has the delivered items (new crates too: credit_delivery runs inside this
    -- purchase).
    if scan ~= nil then drop_scan() end
    if baseline ~= nil and baseline_seed ~= seed then return end
    -- Credited as paid for: a delivery that fails part way (no known trigger) credits the missing copies too.
    for pid, diff in pairs(deltas) do
        local key = M.item_key(pid, fresh_variant(entries[pid]))
        if key ~= nil then credit(key, diff) end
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
    if spawned == nil then return end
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
    if crates == nil or baseline ~= nil and baseline_seed ~= seed then return end
    for key, qty in pairs(crates) do credit(key, qty) end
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

-- Keep baseline (and frozen) across roundEnd because the game saves after EndRound.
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

-- A complete count: the opening one sets the baseline from the stored unseen counts, the arrival's (or the switch-off's)
-- freezes the new amounts and the departure's (or the switch-on's) turns the frozen ones into the baseline. A round that
-- starts home is frozen at once.
local function use_counts(counts, seed)
    if baseline == nil then
        baseline = baseline_for(counts, load_unseen(seed))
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
    local on = is_enabled()
    if not on and (baseline == nil or frozen ~= nil) then
        if scan ~= nil or retry_at ~= nil then drop_scan() end
        return
    end
    local seed = campaign_key()
    if on then frame_seed = seed end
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
    if baseline ~= nil and (home or not on) == (frozen ~= nil) then
        if scan ~= nil or retry_at ~= nil then drop_scan() end
        return
    end
    if tablet_stepped_pass then return end
    if scan == nil then
        if retry_at ~= nil and now < retry_at then return end
        retry_at = nil
        scan = { pass = deps.manifest.new_pass(pass_try, deps.get_gene_words(), nil), }
        scan_seed = seed
    end
    local ok, done = pcall(step_scan, scan)
    if not ok then
        log_error_once("counting", done)
        drop_scan()
        retry_at = now + M.RETRY_INTERVAL
        return
    end
    if not done then return end
    local finished = scan
    drop_scan()
    if finished.counts == nil then
        retry_at = now + M.RETRY_INTERVAL
        return
    end
    use_counts(finished.counts, seed)
end

-- True when the feature is active for the current session (single-player campaign, ManifestNew on and
-- every patch in place).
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

-- The number of the last delivery: a window's count notes it as it starts, and starts again when it has changed.
function M.credit_mark()
    return credit_seq
end

-- rows (a complete window count's, or the same rows shown on after a count that found no change) were counted by a pass
-- that started at credit_mark() == mark. Kept on the rows and each row, one table for all of them.
function M.rows_counted(rows, mark)
    local counted = rows.counted
    if counted == nil then
        counted = { mark = mark, }
        rows.counted = counted
        for i = 1, #rows do rows[i].counted = counted end
    elseif counted.mark ~= mark then
        counted.mark = mark
        version = version + 1
    end
end

-- The mark of rows or a row; none noted: just counted.
local function mark_of(shown)
    return shown.counted ~= nil and shown.counted.mark or credit_seq
end

-- Total new copies across every variant of row (0 when inactive, counting, or 0 row), kept on the row until the version
-- changes: each count makes new rows, and the list asks for every row's several times a redraw. Reads no game object
-- (frame_seed). A delivery the row was counted before changes nothing (credited_since).
function M.row_new(row)
    if baseline == nil or frame_seed ~= baseline_seed then return 0 end
    if row == nil or row.total == 0 or row.by_variant == nil then return 0 end
    if row.new_version == version then return row.new_count end
    local pid_lower = norm_pid(row.pid)
    if pid_lower == nil then return 0 end
    local total, mark = 0, mark_of(row)
    for v, n in pairs(row.by_variant) do
        if type(n) == "number" and n > 0 then
            total = total + new_of(M.item_key(pid_lower, v), n, mark)
        end
    end
    row.new_count, row.new_version = total, version
    return total
end

-- Marks seen what shown_rows show: every key's baseline (pid, lower case: only that item type's) becomes the copies they
-- count and those delivered since they were counted, so a type or variant they do not list keeps its deliveries alone.
-- Frozen, none of those stays frozen, a type now all at the outpost included: brought back, it is not new.
local function mark_seen(shown_rows, mark, pid)
    local prefix = pid ~= nil and pid .. "\0" or ""
    local function ours(key) return key:sub(1, #prefix) == prefix end
    for key in pairs(baseline) do
        if ours(key) then baseline[key] = nil end
    end
    for key in pairs(credits) do
        local n = ours(key) and credited_since(key, mark) or 0
        if n > 0 then baseline[key] = n end
    end
    for i = 1, #shown_rows do
        local row = shown_rows[i]
        local row_pid = row ~= nil and row.by_variant ~= nil and norm_pid(row.pid) or nil
        if row_pid ~= nil then
            for v, n in pairs(row.by_variant) do
                if type(n) == "number" and n > 0 then
                    local key = M.item_key(row_pid, v)
                    baseline[key] = (baseline[key] or 0) + n
                end
            end
        end
    end
    if frozen ~= nil then
        for key in pairs(frozen) do
            if ours(key) then frozen[key] = nil end
        end
    end
    version = version + 1
end

-- Marks everything seen as shown_rows count it (the rows on screen, not a newer scan), whatever the search or category.
-- Never writes the store.
function M.mark_all_seen(shown_rows)
    if not is_enabled() or baseline == nil or shown_rows == nil then return false end
    if campaign_key() ~= baseline_seed then return false end
    mark_seen(shown_rows, mark_of(shown_rows), nil)
    return true
end

-- Marks one row's item type (every variant) seen as the row on screen counts it. Never writes the store.
function M.mark_pid_seen(row)
    if not is_enabled() or baseline == nil or row == nil or norm_pid(row.pid) == nil then return false end
    if campaign_key() ~= baseline_seed then return false end
    mark_seen({ row, }, mark_of(row), norm_pid(row.pid))
    return true
end

-- Read-only state accessors (for tests).
function M.get_baseline()
    return baseline, baseline_seed
end

-- The new amounts frozen at home or while the switch is off, else nil.
function M.get_frozen()
    return frozen
end

function M.is_opening_in_flight()
    return scan ~= nil and baseline == nil
end

-- Adds the three patches (a reload's old ones go first) and returns whether all are in place; one line says why not.
local function install_patches()
    local before, after = Hook.HookMethodType.Before, Hook.HookMethodType.After
    local patches = {
        { M.SAVE_PATCH_ID, "Barotrauma.GameSession", "Save", on_save_before, before, },
        { M.PURCHASE_BEFORE_PATCH_ID, "Barotrauma.CargoManager", "PurchaseItems", on_purchase_before, before, },
        { M.PURCHASE_AFTER_PATCH_ID, "Barotrauma.CargoManager", "PurchaseItems", on_purchase_after, after, },
    }
    for _, p in ipairs(patches) do
        pcall(function() Hook.RemovePatch(p[1], p[2], p[3], p[5]) end)
    end
    for _, p in ipairs(patches) do
        local ok, err = pcall(function() Hook.Patch(p[1], p[2], p[3], p[4], p[5]) end)
        if not ok then
            log_error_once("Hook.Patch(" .. p[2] .. "." .. p[3] .. "), so the New view is off", err)
            return false
        end
    end
    return true
end

function M.install(opts)
    deps = opts
    store_key = nil
    kept = {}
    baseline = nil
    baseline_seed = nil
    credits, credit_seq = {}, 0
    frozen = nil
    home_fn, home, home_at = nil, false, nil
    drop_scan()
    round_started = false
    round_over = nil
    frame_seed = nil
    pending_purchase = nil
    version = 0
    logged_errors = {}
    for _, type_name in ipairs({ "Barotrauma.Map", "Barotrauma.CargoManager", "Barotrauma.PurchasedItem",
        "Barotrauma.CampaignMetadata", "Barotrauma.ItemPrefab", "Barotrauma.ContentXElement", }) do
        pcall(function() LuaUserData.RegisterType(type_name) end)
    end
    patched = install_patches()
    local ok_hook, err_hook = pcall(function()
        Hook.Add("roundStart", M.ROUND_START_HOOK_NAME, M.on_round_start)
    end)
    if not ok_hook then log_error_once("Hook.Add(roundStart)", err_hook) end
end

return M
