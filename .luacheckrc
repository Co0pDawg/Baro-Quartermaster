-- luacheck config for Quartermaster. Run from the repo root:
--   luacheck Quartermaster/Lua tests/run_tests.lua
-- MoonSharp (the LuaCs interpreter) is close to Lua 5.2. Style: 4-space indents, double quotes.
std = "lua52"
-- 140, matching the sibling mod (Proper Cleanup), so log lines and test assertions stay readable.
max_line_length = 140

-- Engine globals provided by LuaCs on the client, read-only for the mod.
local luacs_globals = {
    "Hook",
    "Game",
    "CLIENT",
    "SERVER",
    "LuaUserData",
    "GUI",
    "TextManager",
    "RawLString",
    "RichString",
    "LocalizedString",
    "ToolBox",
    "Point",
    "Vector2",
    "Color",
    "Character",
    "Submarine",
    "Timer",
    -- The Item static (Item.ItemList: Organize adds its buttons to windows built before a reload).
    "Item",
    -- LuaCs mod settings: ConfigService.TryGetConfig and the setting types' statics (the tablet's hotkey,
    -- Organize's settings).
    "ConfigService",
    "SettingBase",
    "SettingControl",
    "SettingRangeBase",
    "SettingList",
    -- PlayerInput.KeyHit and Keys.Escape (LuaCs's Lua/DefaultLib/LibClient.lua): Escape closes the tablet's window.
    "PlayerInput",
    "Keys",
    -- InputType.Deselect (LuaCs's Lua/DefaultLib/LibShared.lua): tells the server a fixed device was deselected.
    "InputType",
}

-- core.lua is pure logic and must not touch any game globals.
files["Quartermaster/Lua/core.lua"] = {
    globals = {},
    read_globals = {},
}

-- Quartermaster is the mod's one global table (STANDARDS.md: one global named after the mod).
files["Quartermaster/Lua/store.lua"] = {
    globals = { "Quartermaster" },
    read_globals = luacs_globals,
}

-- shared.lua, manifest.lua and organize.lua read the mod's table and the engine globals; tablet.lua also writes
-- Quartermaster.terminal when installing the shared terminal module with the window.
local reader_globals = { "Quartermaster" }
for _, name in ipairs(luacs_globals) do
    reader_globals[#reader_globals + 1] = name
end
for _, path in ipairs({ "shared", "manifest", "organize" }) do
    files["Quartermaster/Lua/" .. path .. ".lua"] = {
        read_globals = reader_globals,
    }
end
files["Quartermaster/Lua/tablet.lua"] = {
    globals = { "Quartermaster" },
    read_globals = luacs_globals,
}

files["Quartermaster/Lua/Autorun/init.lua"] = {
    globals = { "Quartermaster" },
    read_globals = luacs_globals,
}

-- The test runner defines stubs for the same globals, swaps print to capture log lines, and swaps dofile to
-- make a feature's file fail to load (init.lua loads each feature with dofile).
files["tests/run_tests.lua"] = {
    globals = {
        "dofile",
        "Quartermaster",
        "Hook",
        "Game",
        "CLIENT",
        "SERVER",
        "LuaUserData",
        "GUI",
        "TextManager",
        "RawLString",
        "RichString",
        "LocalizedString",
        "ToolBox",
        "Point",
        "Vector2",
        "Color",
        "Character",
        "Submarine",
        "Timer",
        "Item",
        "ItemPrefab",
        "ConfigService",
        "SettingBase",
        "SettingControl",
        "SettingRangeBase",
        "SettingList",
        "PlayerInput",
        "InputType",
        "Keys",
        "print",
    },
}

-- The add-on Quartermaster H&H - Outpost: QuartermasterOutpost is its one global table (written by its init.lua only);
-- its files read Quartermaster's table and the engine globals.
local addon_readers = { "Quartermaster", "QuartermasterOutpost" }
for _, name in ipairs(luacs_globals) do
    addon_readers[#addon_readers + 1] = name
end
files["Quartermaster-Outpost/Lua"] = {
    read_globals = addon_readers,
}
files["Quartermaster-Outpost/Lua/Autorun/init.lua"] = {
    globals = { "QuartermasterOutpost" },
    read_globals = luacs_globals,
}

-- The add-on's tests (run by tests/run_tests.lua) load Quartermaster and the add-on afresh in each world, so they set
-- both tables, and change the stub world's globals as run_tests.lua does.
-- The Manager tab's tests (in the same file) also wrap LuaUserData's RegisterType, MakeFieldAccessible and
-- MakeMethodAccessible, add the keys the tab reads to Keys and PlayerInput.KeyHit, and set the GUI fields it reads (the
-- message box types, the monospaced font, the keyboard's subscriber, an input-blocking menu) and
-- ItemPrefab.GetItemPrefab.
local addon_test_writes = { "Quartermaster", "QuartermasterOutpost", "Game", "ConfigService", "Character", "Submarine",
    "LuaUserData", "Keys", "PlayerInput", "GUI", "ItemPrefab", }
local addon_test_reads = {}
for _, name in ipairs(luacs_globals) do
    local written = false
    for _, w in ipairs(addon_test_writes) do
        if w == name then written = true end
    end
    if not written then addon_test_reads[#addon_test_reads + 1] = name end
end
files["tests/outpost_addon.lua"] = {
    globals = addon_test_writes,
    read_globals = addon_test_reads,
}

-- The Trade tab's tests set the same tables, and change the stub world's Game, ConfigService and LuaUserData per world
-- (wrapping LuaUserData's RegisterType and MakeFieldAccessible) and Submarine.MainSub's fields: those are writable
-- there, the other engine globals read-only.
local trade_test_writes = { "Quartermaster", "QuartermasterOutpost", "Game", "ConfigService", "LuaUserData", "Submarine", }
local trade_test_reads = {}
for _, name in ipairs(luacs_globals) do
    local written = false
    for _, w in ipairs(trade_test_writes) do
        if w == name then written = true end
    end
    if not written then trade_test_reads[#trade_test_reads + 1] = name end
end
files["tests/outpost_trade.lua"] = {
    globals = trade_test_writes,
    read_globals = trade_test_reads,
}

-- The Heal tab's tests change the stub world's Game (multiplayer, the campaign) and Character.
local heal_test_reads = {}
for _, name in ipairs(luacs_globals) do
    if name ~= "Game" and name ~= "Character" then heal_test_reads[#heal_test_reads + 1] = name end
end
files["tests/heal_tab.lua"] = {
    globals = { "Quartermaster", "Game", "Character", },
    read_globals = heal_test_reads,
}

-- The terminal navigation tests exercise both the base mod and the Outpost add-on.
files["tests/terminal_nav.lua"] = {
    globals = addon_test_writes,
    read_globals = addon_test_reads,
}
