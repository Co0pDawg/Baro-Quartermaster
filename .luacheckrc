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

files["Quartermaster/Lua/Autorun/init.lua"] = {
    globals = { "Quartermaster" },
    read_globals = luacs_globals,
}

-- The test runner defines stubs for the same globals and swaps print to capture log lines.
files["tests/run_tests.lua"] = {
    globals = {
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
        "print",
    },
}
