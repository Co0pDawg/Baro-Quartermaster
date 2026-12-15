## Development

- `Quartermaster/` is the mod package: `filelist.xml`, `ModConfig.xml` (read by Lua For Barotrauma: it runs `Lua/Autorun/init.lua` once at load and loads `Config/Settings.xml`, every feature's settings), `Items/quartermastertablet.xml` (the tablet), `Texts/English.xml` (its texts and the settings' texts), `Lua/Autorun/init.lua` (client gate, startup of each feature, round-end hook), `Lua/core.lua` (pure store logic, no game globals), `Lua/shared.lua` (helpers every feature uses: item rules, quality names, texts, the clock and the controlled character), `Lua/store.lua` (LuaCs registrations, patches and store UI), `Lua/manifest.lua` (the tablet's grouping and item scan), `Lua/locate.lua` (the rows' Locate buttons, through the game's Item Finder), `Lua/sell.lua` (the Sell tab's rules: when selling is allowed, the read of what can be sold, the split across stores and the sale), `Lua/tablet.lua` (the tablet window) and `Lua/organize.lua` (the cabinets' Organize and sort-order buttons: a pure planner and the moves that carry it out).
- Offline tests (Lua 5.2+): `lua tests/run_tests.lua`
- Offline tests on MoonSharp (the interpreter LuaCs uses): `pwsh -NoProfile -File tools/run_moonsharp.ps1`
- Lint: `luacheck Quartermaster/Lua tests/run_tests.lua` (config in `.luacheckrc`)
- Coding standards: [STANDARDS.md](../STANDARDS.md)
- In-game boot-test checklist: [TESTING.md](../TESTING.md)
