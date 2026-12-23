-- Quartermaster item preferences: what the player saves per item type on the Manifest, kept per game install in
-- Quartermaster's hidden mod settings (Config/Settings.xml, saved by LuaCs's ConfigService to
-- Data/Mods/Quartermaster/SettingsData.xml, outside the mod's folder). Part 1 holds the pinned item types (shown at
-- the top of the Manifest, with a 0 row when none are left); part 2 will keep desired amounts per item type in this
-- same file and add them to kept_rows(). Loaded by tablet.lua via dofile. Client-side only.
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

-- Module state (reset on install / cl_reloadlua) ------------------------------------------------------------------

local store_setting = nil -- ISettingBase<string> when found and writable for this load
local pins = {} -- { [lower-case pid] = true }
local pin_count = 0
local version = 0 -- bumped whenever the saved preferences change
local logged_errors = {}
local prefab_cache = {} -- lower-case pid -> described prefab table, or false when no enabled mod defines it

local function log_error_once(context, err)
    local msg = context .. ": " .. (tostring(err):match("^[^\r\n]*") or "")
    if logged_errors[msg] then return end
    logged_errors[msg] = true
    SBQ.log("manifest pins error (logged once) in " .. msg)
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
local function setting_value(setting, context)
    if setting == nil then return nil end
    local ok, value = pcall(value_of, setting)
    if ok then return value end
    log_error_once(context, value)
    return nil, false
end

-- Looks up ManifestPinned once at load (ConfigService.TryGetConfig, ConfigService.cs:643-668; SettingBase.String,
-- LuaScriptManagementService.cs:274-316). Without the setting, or when lookup throws, logs once and returns nil so
-- pins work until the Lua reloads.
local function find_store_setting()
    if ConfigService == nil or SettingBase == nil or SettingBase.String == nil or SBQ.Package == nil then
        SBQ.log("manifest pins: setting " .. M.STORE_SETTING .. " not available; pins last until the Lua reloads.")
        return nil
    end
    local ok, found, setting = pcall(function()
        return ConfigService.TryGetConfig(SettingBase.String, SBQ.Package, M.STORE_SETTING)
    end)
    if not ok then
        SBQ.log("manifest pins: reading " .. M.STORE_SETTING .. " failed ("
            .. (tostring(found):match("^[^\r\n]*") or "") .. "); pins last until the Lua reloads.")
        return nil
    end
    if found == true and setting ~= nil then return setting end
    SBQ.log("manifest pins: setting not found: " .. M.STORE_SETTING .. "; pins last until the Lua reloads.")
    return nil
end

-- Reads the store's text into pins. An entry that is not one this file writes is dropped and the others kept (said
-- once in the console). A text that could not be read, or does not start with this file's format, is left as it is:
-- store_setting is cleared for this load so nothing overwrites it and pins made now last until the Lua reloads (said
-- once).
local function read_store()
    pins, pin_count = {}, 0
    local text_value, readable = setting_value(store_setting, "reading " .. M.STORE_SETTING)
    if readable == false then store_setting = nil end
    if type(text_value) ~= "string" or text_value == "" then return end
    local format, rest = text_value:match("^(%d+)(.*)$")
    if format ~= M.STORE_FORMAT then
        SBQ.log("manifest pins: the saved pins " .. (format ~= nil and "are from another version of the mod"
            or "could not be read") .. "; they are left as they are, nothing is pinned, and the pins made now last "
            .. "until the Lua reloads.")
        store_setting = nil
        return
    end
    local found, count, bad = {}, 0, 0
    -- Anything before the first entry is not one.
    if rest:match("^[^;]") then bad = bad + 1 end
    for entry in rest:gmatch(";([^;]*)") do
        local pid = unescape_id(entry)
        if pid == nil then
            bad = bad + 1
        elseif not found[pid] then
            found[pid] = true
            count = count + 1
        end
    end
    if bad > 0 then
        SBQ.log("manifest pins: " .. bad .. " saved pins could not be read and were dropped; the others are kept.")
    end
    pins, pin_count = found, count
end

local function store_text()
    local list = {}
    for pid in pairs(pins) do list[#list + 1] = escape_id(pid) end
    table.sort(list)
    local parts = { M.STORE_FORMAT, }
    for _, escaped in ipairs(list) do parts[#parts + 1] = escaped end
    return table.concat(parts, ";")
end

-- Writes the store and saves it (ISettingBase<T>.TrySetValue, ISettingBase.cs:48; ILuaConfigService.SaveConfigValue,
-- ILuaConfigService.cs:13); without the setting, or when it cannot be written, the pins last until the Lua reloads.
local function write_store()
    local setting = store_setting
    if setting == nil then return end
    local value = store_text()
    -- TrySetValue refuses a value equal to the current one (SettingEntry.TrySetValue): nothing to write then.
    if setting_value(setting, "reading " .. M.STORE_SETTING) == value then return end
    local ok, set = pcall(function() return setting.TrySetValue(value) end)
    if not ok or set ~= true then
        log_error_once("writing " .. M.STORE_SETTING .. " (the pins last until the Lua reloads)",
            ok and "the setting refused the value" or set)
        store_setting = nil
        return
    end
    -- SaveConfigValue saves, then returns a FluentResults Result (ConfigService.cs:555), a type LuaCs does not
    -- register, so handing it back to Lua may fail after the save with MoonSharp's "cannot convert clr type"
    -- (ClrToScriptConversions.cs:95-144): that one is not a failure.
    local saved, err = pcall(function() ConfigService.SaveConfigValue(setting) end)
    if not saved and not tostring(err):find("cannot convert clr type", 1, true) then
        log_error_once("saving " .. M.STORE_SETTING .. " (the pins last until the Lua reloads)", err)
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

-- Resets state and reads the saved pins once per load.
function M.install()
    store_setting = nil
    pins = {}
    pin_count = 0
    version = 0
    logged_errors = {}
    prefab_cache = {}
    store_setting = find_store_setting()
    if store_setting ~= nil then read_store() end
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

-- Item types that keep a 0 row on the Manifest when none are aboard (now the pinned types; part 2 will include types
-- with a desired amount here without changing tablet.lua).
function M.kept_rows()
    return M.pinned()
end

-- Changes on every pin or unpin.
function M.version()
    return version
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
        log_error_once("looking up pinned item prefab", prefab)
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
        log_error_once("describing pinned item prefab", info)
        return nil
    end
    prefab_cache[key] = info
    return info
end

return M
