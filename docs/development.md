## Development

- `Quartermaster/` is the mod package: `filelist.xml`, `ModConfig.xml` (read by Lua For Barotrauma: it runs `Lua/Autorun/init.lua` once at load and loads `Config/Settings.xml`, every feature's settings), `Items/quartermastertablet.xml` (the tablet), `Texts/English.xml` (its texts and the settings' texts), `Lua/Autorun/init.lua` (client gate, startup of each feature, round-end hook), `Lua/core.lua` (pure store logic, no game globals), `Lua/shared.lua` (helpers every feature uses: item rules, quality names, texts, the clock and the controlled character), `Lua/store.lua` (LuaCs registrations, patches and store UI), `Lua/manifest.lua` (the tablet's grouping and item scan), `Lua/locate.lua` (the rows' Locate buttons, through the game's Item Finder), `Lua/modules.lua` (the module list), `Lua/ui.lua` (the window's UI helpers every tab uses: text blocks and cut text, rows, quantity pickers, the footer, money with its unit and without), `Lua/terminal.lua` (shared terminal screen layout, colours, monospaced font, number/Y/N/0 key handling and the ONE hotbar patch on `CharacterInventory.UpdateSlotInput`, installed with the window as `Quartermaster.terminal`), `Lua/outpost_menu.lua` (the Outpost terminal menu, `is_menu = true`, `plain = true`), `Lua/outpost.lua` (the campaign, outpost, store, merchant and remote-interaction checks, needing nothing of selling), `Lua/sell.lua` (the Sell tab's rules: when selling is allowed, the read of what can be sold, the split across stores and the sale), `Lua/sell_tab.lua` (the Sell tab, a tab module), `Lua/buy.lua` (the Buy tab's rules: what each store sells, the quantities, the purchase and where the goods go), `Lua/buy_tab.lua` (the Buy tab, a tab module: its list, the header row over the aboard column, its footer), `Lua/heal_tab.lua` (Heal, a `menu_only` tab module on the Outpost menu: the docked outpost's doctor, the price, Y/N offer and treatment through the game's `MedicalClinic`), `Lua/materials.lua` (how many of an item type to keep: the desired amount, else the crafting materials' recommended level, shared by both tabs' Suggest), `Lua/item_prefs.lua` (the saved pins and desired amounts, and the rule that shows a count against a desired amount, `have_text`, shared by the Manifest's total column and the Buy tab's aboard column), `Lua/tablet.lua` (the tablet window, the 3-tab bar, sub-screen strip, fallback bar and the tab contract) and `Lua/organize.lua` (the cabinets' Organize and sort-order buttons: a pure planner and the moves that carry it out).
- `Quartermaster-Outpost/` is the add-on Quartermaster H&H - Outpost (0.4.0, `NEEDS` Quartermaster 0.5.0), a package of its own: `filelist.xml` (it depends on the Home & Harbor DLC), `ModConfig.xml`, `Config/Settings.xml`, `Items/quartermasterterminal.xml` (the terminal), `Texts/English.xml`, `Lua/Autorun/init.lua` (the client gate and the install into a loaded Quartermaster through its plug-in points, including `Quartermaster.terminal`), `Lua/needs.lua` (Suggest's pure rules), `Lua/site.lua` (where it shows, the terminal walk, the outpost place), `Lua/move.lua` (which items may move, and moving them), `Lua/transfer_tab.lua` (the Transfer tab, a tab module), `Lua/trade.lua` (the Trade tab's rules: the game's trades read from an event instance of its own, one shipment through the game's own check and trade, the outpost's stock, the cart's limits and the job; its walk of the event's options, the event instance and the type registration are shared with the Manager tab), `Lua/trade_tab.lua` (the Trade tab, a `plain = true` tab module, installed on its own after the rest), `Lua/manager.lua` (the Manager tab's rules: the outpost manager's services read from an event instance of its own, the status, running each command) and `Lua/manager_tab.lua` (the Manager tab, a `plain = true`, `back_key = true` tab module, installed on its own after Trade, using `Quartermaster.terminal`). Its offline tests are `tests/outpost_addon.lua` (the Manager tab's too) and `tests/outpost_trade.lua` (the Trade tab), alongside `tests/heal_tab.lua` and `tests/terminal_nav.lua`, all run by `tests/run_tests.lua` with its harness.
- **Adding a module:** add its file `Lua/<name>.lua` (a table with `install(parent)` returning true when it works), one entry in `Lua/modules.lua` (its name, and `parent = "tablet"` for a window tab), its settings in `Config/Settings.xml` and their texts in `Texts/English.xml`; nothing in `init.lua` or the window's code changes. A window tab follows the tab contract, the comment block at the top of `Lua/tablet.lua` (its fields, when each is called, its time budget, and what happens when it throws); `Lua/sell_tab.lua` is the worked example.
- Offline tests (Lua 5.2+): `lua tests/run_tests.lua` (it runs Heal's, `tests/heal_tab.lua`, navigation's, `tests/terminal_nav.lua`, and the add-on's with its harness)
- Offline tests on MoonSharp (the interpreter LuaCs uses): `pwsh -NoProfile -File tools/run_moonsharp.ps1`. It runs the suite in `-Parts` processes one after another (4 by default; each test loads the mod again and MoonSharp frees little, so one process for the whole suite grows past 7 GB; it is also about 13 times slower than `lua`), each running every n-th test (`QM_PART=i/n`, read by `tests/run_tests.lua`; unset, every test runs), then prints the total and exits with one code; `-Parts 1` runs it in one process.
- Lint: `luacheck Quartermaster Quartermaster-Outpost tests` (config in `.luacheckrc`)
- Coding standards: [STANDARDS.md](../STANDARDS.md)
- In-game boot-test checklist: [TESTING.md](../TESTING.md)

## The terminal look

The Manifest, Sell, Buy, Transfer and Trades screens are drawn in the colours and the font of the Outpost and Manage terminals.
`Lua/ui.lua` ("The look") alone decides how: the tabs build their texts, buttons, lists and boxes with its helpers and write no
colour and no font themselves, and an add-on's tab reaches the same helpers through the window's `ui`
(`Quartermaster.tablet.ui`). The colours are `Lua/terminal.lua`'s. Parts are styled when they are built or change state, never
per frame.

- **The font** is the game's terminal font (`GUI.Style.MonospacedFont`, SourceCodePro-Semibold), scaled so that a digit is exactly as
  wide as in SmallFont, the font the number columns were measured for: `TextScale` = the width of `0000000000` in SmallFont over its
  width in MonospacedFont, never above 1. Names have the same scale. It is measured each time a window is built. The fonts'
  sizes and the game's scale (`GUI.xScale`, `GUI.yScale`) are looked at about once a second: when the resolution, the HUD scale or a
  mod changed one, the window is built again, on the Manifest (the carts are kept). The scale counts because 1366x768, 1600x900 and
  1920x1080 share their fonts' sizes, but not the widths the footers were fitted to. With the font missing, or not measurable, each text keeps the font it had, in green.
- **A text that would not fit.** Every character of the terminal font is as wide as a digit, the comma, the slash and the space too,
  which are narrow in Exo2. So a number with a comma can be wider than it was (`8,888` at 1280x720: 30 pixels, 26 before). A text
  that is never cut (the numbers, a cart's text) and a text of the mod's own that was whole before (`12 stores`, a title) is drawn
  a little smaller while it does not fit its room, never narrower than it was before (`ui.scale_for`). So every number column holds
  what it held. A name is cut, never shrunk.
- **Texts that scale themselves** (`AutoScaleHorizontal`: the Manifest's total, the Transfer counts): the game starts each new text at
  scale 1 and only shrinks it, so `ui.set_scaled` puts the look's scale back as the upper limit.
- **The buttons' widths** (`ui.button_px`) are still measured in the game's normal font: some labels are wider in the terminal font (`-`
  at 1920x1080, `ALL` at 2560x1440) and would take pixels from the name column. Each label fits its button at every size below.

| Screen | Font / SmallFont / MonospacedFont | A digit in SmallFont | A character in MonospacedFont | Scale |
|---|---|---|---|---|
| 1280x720 | 12 / 10 / 14 | 6 px | 8 px | 0.75 |
| 1366x768, 1600x900, 1920x1080 | 14 / 12 / 16 | 7 px | 10 px | 0.70 |
| 2560x1440 | 16 / 14 / 18 | 9 px | 11 px | 0.82 |
| 3440x1440 | 21 / 17 / 20 | 10 px | 12 px | 0.83 |
| 3840x2160 | 32 / 25 / 30 | 15 px | 18 px | 0.83 |

How many characters of an item's name fit, before the look and now, and in brackets the share of the game's 1632 English item names
(16 characters on average) that are whole. Worked out offline from the game's font files, not seen in the game; the name columns
themselves are as wide as before (Buy: with the aboard column on).

| Screen | Manifest | Sell | Buy | Transfer |
|---|---|---|---|---|
| 1280x720 | 18, now 18 (71%, now 72%) | 19, now 19 (73%, now 75%) | 1, now 2 (0%, now 0%) | 17, now 14 (67%, now 44%) |
| 1366x768 | 17, now 17 (65%, now 65%) | 18, now 17 (70%, now 65%) | 2, now 2 (0%, now 0%) | 15, now 13 (50%, now 38%) |
| 1600x900 | 21, now 20 (81%, now 80%) | 21, now 21 (85%, now 83%) | 3, now 3 (0%, now 0%) | 18, now 16 (72%, now 57%) |
| 1920x1080 | 25, now 25 (92%, now 91%) | 27, now 26 (94%, now 93%) | 10, now 10 (19%, now 16%) | 23, now 20 (88%, now 80%) |
| 2560x1440 | 31, now 27 (97%, now 94%) | 33, now 28 (98%, now 95%) | 20, now 18 (81%, now 72%) | 28, now 21 (96%, now 83%) |
| 3440x1440 | 23, now 24 (89%, now 90%) | 24, now 25 (91%, now 91%) | 13, now 13 (36%, now 38%) | 23, now 19 (88%, now 75%) |
| 3840x2160 | 24, now 25 (90%, now 91%) | 25, now 26 (92%, now 93%) | 17, now 18 (65%, now 72%) | 24, now 20 (91%, now 80%) |

Transfer loses the most because its names were in SmallFont, the others' in the larger Font.

`OW28` checks the scale, the number columns and the labels of Buy at six of the screens, `TN17` and `OA3` the numbers and the cart
texts of Sell, Trades and Transfer at all seven; `OW29`, `OA3` and `TN14` walk each screen's
built parts and check that every one is styled; `TN15` the texts that scale, `TN16` the missing font and the resized fonts.

## Buy list columns

The Buy list's text columns (aboard, left, price, store and total) share 0.42 of the row, `OWNED_SHARES` in `Lua/buy_tab.lua`
(`0.064, 0.062, 0.088, 0.116, 0.09`; without the aboard column `0.07, 0.10, 0.15, 0.10` for left, price, store and total), so the name
column, what is left of the row after the icon, the buttons and their gaps, is as wide with the column as without it. The header row
has a block for each of a row's, at the same shares. This is what each column holds, worked out offline: nothing here has been
seen in the game except the 3440x1440 screenshot the model was calibrated on (its columns fall within about 5 pixels of the
model's, the picker's buttons within a pixel), and the list's width at each size follows from the same rules.

- **Row width** `W` = the list's content: 0.3408 of the UI width, less its padding (5 + 5) and its scrollbar,
  `int((25 + 25 x Scale) / 2)` with `Scale = (UI width / 1920 + height / 1080) / 2` (`GUIListBox`). The UI width is the screen's, or
  16/9 of its height on a screen wider than 2.3:1, so 3440x1440 has the list of 2560x1440.
- **Fonts** come from the tiers of `Content/UI/style.xml` by screen size: Font (names, buttons) 11, 12, 14, 16, 16, then 1.5% of the
  height; SmallFont (the cells) 9, 10, 12, 14, 14, then 1.2%, a percentage of the height being cut to a whole number, not rounded
  (`GUIPrefab.cs`: `(int)(result / 100f * height)`). So 3440x1440, past the last tier, has Font 21 (21.6 cut) and SmallFont 17 on
  a list as wide as 2560x1440's (Font 16, SmallFont 14), and 3840x2160 has Font 32 and SmallFont 25.
- **Text widths** are the advances of Exo2-SemiBold (`Content/Fonts/Exo2-SemiBold.otf`) with the widest digit at that size
  (`0` at 10 and 14 pixels, `4` at 12, 17 and 25). The cells are drawn in the terminal font, scaled to the same digit; one with a
  comma, a slash or a space is drawn smaller where it would not fit, so it still fits where these widths do ("The terminal look").
- **What a column needs.** The left count, the price and the total are never cut (a number too wide for its column runs left
  into the column before it), and the aboard number is cut to its cell's whole width (its whole text is the tooltip), so each
  needs its text's width: the padding cancels between right-aligned neighbours. A text that is cut to its column less the
  padding (a store's name, `12 stores`) needs its width and the text block's 10 pixels of padding each side. The row's total has
  the None button 6 pixels (`BUY_GAP`) to its left, so its text needs the column less 4. A title that must fit its column
  (**Stock**, **Price mk**: each sits beside another title) needs its width and `BUY_HEAD_GAP` (6); the other titles are written
  over the blank blocks beside them. A title none of whose forms fits shows `...` alone, not the start of its last form (`L...`
  for `Left` would say nothing, and which start fits depends on the font to the pixel). The prices and the totals are numbers
  with no unit (`1,500`).
- **The squeeze.** The buttons keep their widths and the name column keeps 8% of the row at least (`BUY_NAME_MIN`); below that the
  text columns give up the rest in proportion. This happens at 1280x720 and 1366x768 only.

What each column holds with the aboard column on (digits are the widest digit; money is `d,ddd`, `ddd,ddd`...; the store column is
its width less the padding):

| Screen | Row | Font / SmallFont | Name | Aboard | Stock | Price and total | Store | Stock and price titles |
|---|---|---|---|---|---|---|---|---|
| 1280x720 | 406 | 12 / 10 | 32 px (the least) | 3 digits (`8/10` within a pixel) | 3 digits | 4 digits (`8,888`) | 20 px | `...` and `mk` |
| 1366x768 | 434 | 14 / 12 | 35 px (the least) | 2 digits (`8/10` a pixel too wide) | 2 digits | 3 digits | 23 px | `...` and `mk` |
| 1600x900 | 513 | 14 / 12 | 46 px | 4 digits, `10/10` (`99/99` 1 pixel too wide) | 3 digits | 5 digits (total 4) | 40 px | `Left` and `mk` |
| 1920x1080 | 619 | 14 / 12 | 95 px | 4 digits, `99/99` | 4 digits | 6 digits (`888,888`) | 52 px | `Stock` and `Price mk` |
| 2560x1440 | 833 | 16 / 14 | 183 px | 5 digits, `99/99` | 5 digits | 7 digits | 77 px | `Stock` and `Price mk` |
| 3440x1440 | 833 | 21 / 17 | 156 px | 4 digits, `99/99` | 4 digits | 6 digits | 77 px | `Stock`, `Price mk` (on the edge: 67 pixels in 67) |
| 3840x2160 | 1261 | 32 / 25 | 293 px | 5 digits, `99/99` | 4 digits | 6 digits | 126 px | `Stock` and `Price mk` |

With **Aboard column on the Buy tab** off (the Buy list as it was before the column: 0.3.0), the same name column and:

| Screen | Left | Price (with `mk`) | Total (with `mk`) | Store |
|---|---|---|---|---|
| 1280x720 | 3 digits | 3 digits | 2 digits | 31 px |
| 1366x768 | 3 digits | 2 digits | 1 digit | 36 px |
| 1600x900 | 4 digits | 3 digits | 3 digits | 57 px |
| 1920x1080 | 5 digits | 4 digits | 4 digits | 73 px |
| 2560x1440 | 6 digits | 6 digits | 6 digits | 105 px |
| 3440x1440 | 5 digits | 4 digits | 4 digits | 105 px |
| 3840x2160 | 5 digits | 4 digits | 4 digits | 169 px |

So the left count is one digit shorter than without the column from 1366x768 up, the store column about a quarter narrower
(`Store` fits at 1600x900 and up, `Armory`, `9 stores` and `12 stores` at 1920x1080 and up; a name as long as `Outpost store` is
cut sooner than before, at 2560x1440 for one; `Medical Supplies` and `Engineering Supplies` are cut at every size, with the column
off too, though `Medical Supplies` at 2560x1440 is 110 pixels in 105 there, inside the model's error of about 5), and the price
and the total hold more digits, for the unit is gone. 1366x768 and 1600x900 are the tight sizes.

A desired amount in the aboard cell (`8/10`, orange while short) is wider than a number by its slash and second number. It is
whole for `99/99` from 1920x1080 up (34 pixels in a cell of 40 there, 69 in 81 at 3840x2160), for `10/10` at 1600x900 (30 in
33), and at 1280x720 `8/10` is within a pixel of its cell (21 in 22), at 1366x768 a pixel over (25 in 24). A text the cell is too
narrow for ends in `...` and its tooltip says it whole (`8 aboard, 10 desired.`).

What is cut and what is not: the aboard number, a store's name or count, and a title that does not fit end in `...` (a title in
`...` alone) with the whole text on hover; the left count, the price and the total are never cut, so one that is too wide for its
column (more digits than the tables above) runs left into the column before it.

`OW14` checks each column's width at six of the screens (1280x720 to 3440x1440; 3840x2160 is worked out here only) against what
its text needs, from the numbers in `OW_SCREENS` in `tests/run_tests.lua` (the real widths of the picker's labels at each size,
and the text widths above); `OW20` checks which titles show at each (`Price mk` at 3440x1440 is left out: it is on the edge).
A new share set must keep the sum at 0.42, so the name column does not move.

### Pinned-first order

With **Pin buttons on the list** (`ManifestPins`) on, `buy_order(pins_on)` in `Lua/buy_tab.lua` derives the Buy list's display
order from `buy_result.groups` as a single-pass stable partition (pinned item types first, then the rest, each part preserving the
read's name-then-pid order; the two parts are filled with counters kept by hand, with no `table.insert` and no `table.sort`, and
`#` is read once per rebuild, never per group; it returns `buy_result.groups` with no copy when the switch is off or nothing
sold is pinned). `buy_result.groups` itself is never modified so a pin change is not
treated as a store change and `same_result` can keep comparing reads position by position. The derived order is cached by the
key `(buy_result, pins_on, item_prefs.version())` and carries a monotonic `stamp` that only advances when `buy_result` or the
pinned prefix (`1..pinned_n`) changes; a desired-amount change (which also bumps `item_prefs.version()`) or a pin for a type no
store sells reuses the previous array and stamp and starts no walk. Both `buy_render`'s walk and `step_buy_refresh` walk this
derived order.
