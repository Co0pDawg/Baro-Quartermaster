-- Quartermaster item preferences: what the player saves per item type on the Manifest, kept per game install in
-- Quartermaster's hidden mod settings (Config/Settings.xml, saved by LuaCs's ConfigService to
-- Data/Mods/Quartermaster/SettingsData.xml, outside the mod's folder). Holds pinned item types (ManifestPinned: shown at
-- the top of the Manifest, with a 0 row when none are left, and first on the Buy list, buy_tab.lua's buy_order) and
-- desired amounts per item type (DesiredAmounts: 0 to 9999, kept as a 0 row when above 0 and followed by Suggest on
-- Sell, Buy and the Outpost add-on). Loaded by tablet.lua via dofile. Client-side only.
-- luacheck: read globals Quartermaster ConfigService SettingBase ItemPrefab

local SBQ = Quartermaster
local shared = SBQ.shared

local M = {}

-- Saved pins: one hidden string setting (Type="string" ShowInMenus="false"), read once per load and written only on a
-- click, keyed by lower-case item identifier. Format: "1" (the format), then ";<escaped id>" per pinned type, any
-- character outside letters, digits, space, ".", "_" and "-" written %XX (as organize.lua's store does).
M.STORE_SETTING = "ManifestPinned"
M.STORE_FORMAT = "1"
M.MAX_PINS = 200
-- Saved desired amounts: second hidden string setting, same escaping rules. Format: "1", then ";<escaped id>=<n>".
M.AMOUNTS_SETTING = "DesiredAmounts"
M.AMOUNTS_FORMAT = "1"
M.MAX_AMOUNTS = 300
M.MIN_AMOUNT = 0
M.MAX_AMOUNT = 9999

-- Module state (reset on install / cl_reloadlua) ------------------------------------------------------------------

local store_setting = nil -- ISettingBase<string> for ManifestPinned when found and writable for this load
local amounts_setting = nil -- ISettingBase<string> for DesiredAmounts when found and writable for this load
local pins = {} -- { [lower-case pid] = true }
local pin_count = 0
local amounts = {} -- { [lower-case pid] = integer 0..9999 }
local amount_count = 0
local version = 0 -- bumped whenever any saved preference changes
local logged_errors = {}
local prefab_cache = {} -- lower-case pid -> described prefab table, or false when no enabled mod defines it

local function log_error_once(label, context, err)
    local msg = label .. "|" .. context .. ": " .. (tostring(err):match("^[^\r\n]*") or "")
    if logged_errors[msg] then return end
    logged_errors[msg] = true
    SBQ.log(label .. " error (logged once) in " .. context .. ": " .. (tostring(err):match("^[^\r\n]*") or ""))
end

local function norm_pid(pid)
    if pid == nil then return nil end
    local s = string.lower(tostring(pid))
    if s == "" then return nil end
    return s
end

local function escape_id(s)
    return (s:gsub("[^%w _%.%-]", function(ch) return string.format("%%%02X", ch:byte()) end))
end

-- Decodes one stored entry back to a lower-case identifier, or nil when it is not a valid escaped entry.
local function unescape_id(entry)
    if entry == "" or entry:find("[^%w _%.%-%%]") ~= nil then return nil end
    local i = 1
    while true do
        local at = entry:find("%", i, true)
        if at == nil then break end
        if not entry:sub(at + 1, at + 2):match("^%x%x$") then return nil end
        i = at + 3
    end
    local decoded = entry:gsub("%%(%x%x)", function(hex) return string.char(tonumber(hex, 16)) end)
    return norm_pid(decoded)
end

-- Store (ConfigService) -------------------------------------------------------------------------------------------

local function value_of(setting)
    return setting.Value
end

-- The setting's value, or nil and false when reading it throws (logged once).
local function setting_value(setting, label, context)
    if setting == nil then return nil end
    local ok, value = pcall(value_of, setting)
    if ok then return value end
    log_error_once(label, context, value)
    return nil, false
end

-- Looks up a hidden string setting once at load (ConfigService.TryGetConfig, ConfigService.cs:643-668;
-- SettingBase.String, LuaScriptManagementService.cs:274-316). Without the setting, or when lookup throws, logs once
-- and returns nil so changes work until the Lua reloads.
local function find_store_setting(setting_name, label, what)
    if ConfigService == nil or SettingBase == nil or SettingBase.String == nil or SBQ.Package == nil then
        SBQ.log(label .. ": setting " .. setting_name .. " not available; " .. what .. " last until the Lua reloads.")
        return nil
    end
    local ok, found, setting = pcall(function()
        return ConfigService.TryGetConfig(SettingBase.String, SBQ.Package, setting_name)
    end)
    if not ok then
        SBQ.log(label .. ": reading " .. setting_name .. " failed ("
            .. (tostring(found):match("^[^\r\n]*") or "") .. "); " .. what .. " last until the Lua reloads.")
        return nil
    end
    if found == true and setting ~= nil then return setting end
    SBQ.log(label .. ": setting not found: " .. setting_name .. "; " .. what .. " last until the Lua reloads.")
    return nil
end

-- Reads a store's text into { [pid] = value } and its count. parse(entry) gives one entry's pid and value, or nil when it
-- is not one this file writes: that entry is dropped and the others kept (said once in the console). A text that could
-- not be read, or does not start with format, is left as it is: the third result is then false, the caller lets go of
-- the setting for this load so nothing overwrites it, and what is set now lasts until the Lua reloads (said once).
-- words: { label, saved ("saved pins"), none ("nothing is pinned"), made ("the pins made now") }.
local function read_entries(setting, setting_name, format, words, parse)
    local text_value, readable = setting_value(setting, words.label, "reading " .. setting_name)
    if readable == false then return {}, 0, false end
    if type(text_value) ~= "string" or text_value == "" then return {}, 0, true end
    local found_format, rest = text_value:match("^(%d+)(.*)$")
    if found_format ~= format then
        SBQ.log(words.label .. ": the " .. words.saved .. " " .. (found_format ~= nil
            and "are from another version of the mod" or "could not be read") .. "; they are left as they are, "
            .. words.none .. ", and " .. words.made .. " last until the Lua reloads.")
        return {}, 0, false
    end
    local found, count, bad = {}, 0, 0
    -- Anything before the first entry is not one.
    if rest:match("^[^;]") then bad = bad + 1 end
    for entry in rest:gmatch(";([^;]*)") do
        local pid, value = parse(entry)
        if pid == nil then
            bad = bad + 1
        elseif found[pid] == nil then
            found[pid] = value
            count = count + 1
        end
    end
    if bad > 0 then
        SBQ.log(words.label .. ": " .. bad .. " " .. words.saved .. " could not be read and were dropped; the others "
            .. "are kept.")
    end
    return found, count, true
end

local function parse_pin(entry)
    local pid = unescape_id(entry)
    if pid == nil then return nil end
    return pid, true
end

local function parse_amount(entry)
    local raw_id, raw_n = entry:match("^([^=]+)=(%d+)$")
    local pid = raw_id ~= nil and unescape_id(raw_id) or nil
    local n = raw_n ~= nil and tonumber(raw_n) or nil
    if pid == nil or n == nil or n < M.MIN_AMOUNT or n > M.MAX_AMOUNT then return nil end
    return pid, n
end

local PIN_WORDS = { label = "manifest pins", saved = "saved pins", none = "nothing is pinned",
    made = "the pins made now", }
local AMOUNT_WORDS = { label = "desired amounts", saved = "saved desired amounts", none = "none are set",
    made = "the desired amounts set now", }

local function read_store()
    local usable
    pins, pin_count, usable = read_entries(store_setting, M.STORE_SETTING, M.STORE_FORMAT, PIN_WORDS, parse_pin)
    if not usable then store_setting = nil end
end

local function read_amounts_store()
    local usable
    amounts, amount_count, usable = read_entries(amounts_setting, M.AMOUNTS_SETTING, M.AMOUNTS_FORMAT, AMOUNT_WORDS,
        parse_amount)
    if not usable then amounts_setting = nil end
end

local function store_text()
    local list, n = {}, 0
    for pid in pairs(pins) do
        n = n + 1
        list[n] = escape_id(pid)
    end
    table.sort(list)
    local parts = { M.STORE_FORMAT, }
    for i = 1, n do parts[i + 1] = list[i] end
    return table.concat(parts, ";")
end

local function amounts_text()
    local list, n = {}, 0
    for pid in pairs(amounts) do
        n = n + 1
        list[n] = pid
    end
    table.sort(list)
    local parts = { M.AMOUNTS_FORMAT, }
    for i = 1, n do
        local pid = list[i]
        parts[i + 1] = escape_id(pid) .. "=" .. tostring(amounts[pid])
    end
    return table.concat(parts, ";")
end

-- Writes a string setting and saves it (ISettingBase<T>.TrySetValue, ISettingBase.cs:48;
-- ILuaConfigService.SaveConfigValue, ILuaConfigService.cs:13). Returns false when what is saved now cannot be read (it may
-- be more than what this load knows, so it is never written over unread) or when TrySetValue refuses or throws, so the
-- caller clears its setting reference for this load.
local function write_setting(setting, setting_name, label, what, value)
    if setting == nil then return true end
    -- TrySetValue refuses a value equal to the current one (SettingEntry.TrySetValue): nothing to write then.
    local current, readable = setting_value(setting, label, "reading " .. setting_name)
    if readable == false then return false end
    if current == value then return true end
    local ok, set = pcall(function() return setting.TrySetValue(value) end)
    if not ok or set ~= true then
        log_error_once(label, "writing " .. setting_name .. " (" .. what .. " last until the Lua reloads)",
            ok and "the setting refused the value" or set)
        return false
    end
    -- SaveConfigValue saves, then returns a FluentResults Result (ConfigService.cs:555), a type LuaCs does not
    -- register, so handing it back to Lua may fail after the save with MoonSharp's "cannot convert clr type"
    -- (ClrToScriptConversions.cs:95-144): that one is not a failure.
    local saved, err = pcall(function() ConfigService.SaveConfigValue(setting) end)
    if not saved and not tostring(err):find("cannot convert clr type", 1, true) then
        log_error_once(label, "saving " .. setting_name .. " (" .. what .. " last until the Lua reloads)", err)
    end
    return true
end

local function write_store()
    if not write_setting(store_setting, M.STORE_SETTING, "manifest pins", "the pins", store_text()) then
        store_setting = nil
    end
end

local function write_amounts_store()
    if not write_setting(amounts_setting, M.AMOUNTS_SETTING, "desired amounts", "the desired amounts",
        amounts_text()) then
        amounts_setting = nil
    end
end

-- Prefab lookup (for 0 rows) --------------------------------------------------------------------------------------

-- Looks up an ItemPrefab by identifier (ItemPrefab.Prefabs, ItemPrefab.cs:135; PrefabCollection.TryGet(string, out T),
-- PrefabCollection.cs:320, 341-344: returns found, prefab without logging an error when absent).
local function lookup_prefab(pid)
    if ItemPrefab == nil or ItemPrefab.Prefabs == nil or ItemPrefab.Prefabs.TryGet == nil then return nil end
    local found, prefab = ItemPrefab.Prefabs.TryGet(pid)
    if found == true and prefab ~= nil then return prefab end
    return nil
end

-- Public ----------------------------------------------------------------------------------------------------------

-- Resets state and reads the saved pins and desired amounts once per load.
function M.install()
    store_setting = nil
    amounts_setting = nil
    pins = {}
    pin_count = 0
    amounts = {}
    amount_count = 0
    version = 0
    logged_errors = {}
    prefab_cache = {}
    store_setting = find_store_setting(M.STORE_SETTING, "manifest pins", "pins")
    if store_setting ~= nil then read_store() end
    amounts_setting = find_store_setting(M.AMOUNTS_SETTING, "desired amounts", "desired amounts")
    if amounts_setting ~= nil then read_amounts_store() end
end

function M.is_pinned(pid)
    local key = norm_pid(pid)
    return key ~= nil and pins[key] == true
end

-- Toggles the pin for pid. Returns (now_pinned, capped): at MAX_PINS a pin attempt changes nothing and returns
-- (false, true); unpinning always works.
function M.toggle_pin(pid)
    local key = norm_pid(pid)
    if key == nil then return false, false end
    if pins[key] then
        pins[key] = nil
        pin_count = pin_count - 1
        version = version + 1
        write_store()
        return false, false
    end
    if pin_count >= M.MAX_PINS then
        return false, true
    end
    pins[key] = true
    pin_count = pin_count + 1
    version = version + 1
    write_store()
    return true, false
end

-- Sorted array of pinned lower-case item identifiers (a fresh one: the caller may change it).
function M.pinned()
    local list, n = {}, 0 -- counted by hand: # is slow after an append on MoonSharp
    for pid in pairs(pins) do
        n = n + 1
        list[n] = pid
    end
    table.sort(list)
    return list
end

-- The pinned types as { [lower-case pid] = true }, to look up many at once: read only, and only until the next change.
function M.pinned_set()
    return pins
end

-- The desired amount for pid (0 to 9999), or nil when none is set.
function M.amount(pid)
    local key = norm_pid(pid)
    if key == nil then return nil end
    return amounts[key]
end

-- Sets or clears (value == nil) the desired amount for pid (integer 0 to 9999). Returns (saved_value, capped): at
-- MAX_AMOUNTS a new entry changes nothing and returns (nil, true); updating or clearing an existing entry always works.
function M.set_amount(pid, value)
    local key = norm_pid(pid)
    if key == nil then return nil, false end
    if value == nil then
        if amounts[key] ~= nil then
            amounts[key] = nil
            amount_count = amount_count - 1
            version = version + 1
            write_amounts_store()
        end
        return nil, false
    end
    if type(value) ~= "number" or value < M.MIN_AMOUNT or value > M.MAX_AMOUNT or value ~= math.floor(value) then
        return amounts[key], false
    end
    if amounts[key] == value then
        return value, false
    end
    if amounts[key] == nil and amount_count >= M.MAX_AMOUNTS then
        return nil, true
    end
    if amounts[key] == nil then
        amount_count = amount_count + 1
    end
    amounts[key] = value
    version = version + 1
    write_amounts_store()
    return value, false
end

-- Desired amounts as { [lower-case pid] = integer }, read only and only until the next change.
function M.amounts()
    return amounts
end

function M.amount_count()
    return amount_count
end

-- Item types that keep a 0 row on the Manifest when none are aboard: pinned types (when include_pins ~= false) and
-- types with a desired amount above 0 (when include_amounts ~= false).
function M.kept_rows(include_pins, include_amounts)
    if include_pins == nil then include_pins = true end
    if include_amounts == nil then include_amounts = true end
    local list, seen, n = {}, {}, 0 -- counted by hand: # is slow after an append on MoonSharp
    if include_pins then
        for pid in pairs(pins) do
            n = n + 1
            list[n] = pid
            seen[pid] = true
        end
    end
    if include_amounts then
        for pid, amt in pairs(amounts) do
            if amt > 0 and not seen[pid] then
                n = n + 1
                list[n] = pid
                seen[pid] = true
            end
        end
    end
    table.sort(list)
    return list
end

-- Changes on every pin, unpin or desired amount change.
function M.version()
    return version
end

-- How an item type's copies aboard show next to its desired amount: the one rule the Manifest's total column and the
-- Buy tab's aboard column share, so they never disagree. total: the copies of the type aboard (the Manifest row's total,
-- empty ones included), empty: how many of those are empty (they do not count toward a number), desired: the player's
-- number for the type, or nil when there is none (or the numbers are off). Returns the text ("12", the plain total, or
-- "8/10": the copies that count of the desired amount), whether the type is short (fewer count than desired) and the
-- copies that count (total less the empty ones, never below 0).
function M.have_text(total, empty, desired)
    total, empty = total or 0, empty or 0
    local usable = math.max(0, total - empty)
    if desired == nil then return tostring(total), false, usable end
    return tostring(usable) .. "/" .. tostring(desired), usable < desired, usable
end

-- Forgets the described prefabs, so names follow a language change (tablet.lua, for each window it builds).
function M.forget_prefabs()
    prefab_cache = {}
end

-- Describes an item type from its ItemPrefab (name, icon, categories) for a 0 row, cached until forget_prefabs.
-- Returns nil when no enabled mod defines pid (kept saved, no row shown) or when the lookup fails (logged once).
function M.describe_pid(pid, category_set)
    local key = norm_pid(pid)
    if key == nil then return nil end
    local cached = prefab_cache[key]
    if cached ~= nil then
        return cached ~= false and cached or nil
    end
    local ok, prefab = pcall(lookup_prefab, key)
    if not ok then
        log_error_once("manifest pins", "looking up pinned item prefab", prefab)
        return nil
    end
    if prefab == nil then
        prefab_cache[key] = false
        return nil
    end
    local ok_desc, info = pcall(function()
        local real_pid = prefab.Identifier ~= nil and tostring(prefab.Identifier) or key
        local name = shared.localized_value(prefab.Name)
        if name == "" then name = real_pid end
        local ok_cat, categories = pcall(category_set, prefab.Category)
        local ok_icon, icon = pcall(function() return prefab.InventoryIcon or prefab.Sprite end)
        return {
            pid = real_pid,
            name = name,
            icon = ok_icon and icon or nil,
            prefab = prefab,
            categories = ok_cat and categories or {},
        }
    end)
    if not ok_desc then
        log_error_once("manifest pins", "describing pinned item prefab", info)
        return nil
    end
    prefab_cache[key] = info
    return info
end

return M
