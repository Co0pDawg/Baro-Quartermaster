-- Quartermaster's modules, in load order: Lua/Autorun/init.lua loads and installs each from this list, on its own (a
-- file that fails to load, or an install that throws or returns false, leaves the others working). Adding a module
-- takes its file, its entry here, its settings (Config/Settings.xml) and its texts (Texts/English.xml); nothing in
-- init.lua or in the window's code.
--
-- An entry:
--   name       the module's name: its file Lua/<name>.lua, its field Quartermaster.<name> (the loaded module, nil when
--              its file failed to load), and its name in the console ("<name> disabled: ...", the load line).
--   parent     (optional) the module it plugs into, listed before it: skipped, and not named, when that one did not
--              load; install(parent's module) adds it there (a tab module: parent "tablet", whose install calls
--              Quartermaster.tablet.add_tab; the tab contract is at the top of tablet.lua). The load line names it only
--              when it is disabled itself.
--   round_end  (optional) { hook = the roundEnd hook's name, call = the module's function it calls }, registered once
--              the module installed.
-- A module's install() returns true when it works; false means it is off and has said why in the console itself.
--
-- Each feature has a master switch (DisplayCategory "Features" in Texts/English.xml) except the window (tablet), on
-- purpose: it is opt-in by crafting the Quartermaster Tablet, and HotkeyEnabled gates its hotkey.

return {
    -- The store's quality lines (two sell tabs of the outpost store).
    { name = "store", round_end = { hook = "Quartermaster.roundEnd", call = "reset_round", }, },
    -- The Quartermaster window: the Manifest and the Item Finder tabs.
    { name = "tablet", },
    -- The window's Outpost terminal menu (lists Sell, Buy, Heal and any add-on tabs).
    { name = "outpost_menu", parent = "tablet", },
    -- The window's Sell tab.
    { name = "sell_tab", parent = "tablet", },
    -- The window's Buy tab (off until BuyingEnabled is turned on).
    { name = "buy_tab", parent = "tablet", },
    -- The window's Heal action (on the Outpost menu).
    { name = "heal_tab", parent = "tablet", },
    -- Organize buttons on storage cabinets.
    { name = "organize", },
}
