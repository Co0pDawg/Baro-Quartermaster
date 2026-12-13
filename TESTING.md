# In-game test checklist

Offline tests cannot launch Barotrauma, so every check below must be verified in game on Barotrauma **1.15.38.1** with **Lua For Barotrauma (LuaCs)** enabled.

## Setup

1. Copy (or link) `Quartermaster` into `<Barotrauma install>\LocalMods\Quartermaster`.
2. In **Settings → Mods**, enable **Lua For Barotrauma** and **Quartermaster** (in multiplayer: on the server and on every player's game).
3. Open a campaign at an outpost with a merchant. Run `enablecheats`, then prepare mixed-quality stacks on your character and on the submarine with `spawnitem [item] [cursor/inventory/cargo/random/name] [amount] [condition] [quality]`, where quality is `normal`, `good`, `excellent` or `masterwork`. For example:
   - `spawnitem divingknife inventory 2 100 normal` and `spawnitem divingknife inventory 2 92 masterwork` (your inventory)
   - `spawnitem divingknife cargo 2 100 good` and `spawnitem divingknife cargo 2 95 masterwork` (loose in the submarine's cargo area)
   - `spawnitem bandage inventory 3 91` (a non-quality item)

   Copies below 90% condition are not sellable in vanilla.
4. Open the console with **F3** to watch for `[Quartermaster]` messages and confirm zero `[LUA ERROR]` lines.

## Boot & safety

- [ ] **Load:** Start a campaign round at an outpost. Console shows `[Quartermaster] loaded (v0.2.0).` exactly once (the mod's Lua runs once, through `ModConfig.xml`), with zero `[LUA ERROR]` or Harmony patch warnings, and no `hotkey setting not found` line.
- [ ] **Reload (`cl_reloadlua`):** Choose 1 Masterwork, then run `cl_reloadlua` while at an outpost (both with the store closed and with the store open). No errors and no stale or duplicate quality lines. The choice made before the reload is cleared (the crate copy shows under the lowest quality), and choices made after the reload are honoured when selling.
- [ ] **Buy tab untouched:** Open the **Buy** tab (including Daily Specials and Buy Crate). No quality lines appear and owned text matches vanilla.
- [ ] **Single-quality row:** Have multiple copies of an item with only one quality. 3 Normal `bandage` look identical to vanilla. 2 Masterwork `divingknife` with no other quality show one `Masterwork quality` line and the owned split (`Owned: 2 (2 Masterwork)`).
- [ ] **One line never locks a choice:** With only one `spawnitem divingknife cargo 1 100 good` on the sub and no other diving knife there, add it with the row's vanilla add button, then `spawnitem divingknife cargo 1 100 normal`. The **Submarine** tab now shows two lines, and the chosen copy is the Normal one (lowest quality first).
- [ ] **One line from owned quality:** Own 12 welding tools (`spawnitem weldingtool cargo 3 100 normal`, plus `spawnitem weldingtool inventory 1 100 good` and `spawnitem weldingtool inventory 2 100 excellent` and Normal ones until you own 12). The **Submarine** row shows one line `Normal quality 3 [-] 0 [+]`. Add one with the row's vanilla add button: the line shows 1 chosen. Then spawn a Good copy on the sub: the default pick is still lowest quality first.

## Quality lines & UI (Sell and Sell from Sub)

- [ ] **Multi-quality rows:** Have 2+ qualities of `divingknife` (e.g. Normal, Good, Masterwork) in inventory and on the submarine. On both **Sell** and **Submarine** tabs, one line per quality present appears directly under the row, lowest quality first, with localized quality names and colours.
- [ ] **Requested goods group:** Have a multi-quality item that is listed under **Requested Goods**. Quality lines appear under it without clipping or overlapping the divider or items below.
- [ ] **Sort, filter, search, scroll, tooltips:** Change sort order (alphabetical, price asc/desc), switch category filters, type in the search box, scroll up and down, and hover rows for tooltips. Quality lines move, hide, show, clip and scroll cleanly with their rows.
- [ ] **Owned text split:** Own 5 Normal and 2 Masterwork copies of an item (including at least one copy on the sub or in a crewmate's inventory). The sell-tab row shows `Owned: 7 (5 Normal, 2 Masterwork)`. When the row is too narrow it shows `Owned: 7 (2 Masterwork)`, and when even that does not fit, exactly `Owned: 7`; never a cut-off split. The tooltip always includes the full split. Crate rows follow the same rule.

## Genetic material on the sell tabs

Setup: `spawnitem geneticmaterialhammerhead inventory` and `spawnitem geneticmaterialhammerhead cargo` several times, then get at least one tainted hammerhead gene in each place (combining two genes at a research station gives one gene and can taint it). Sell at a city or research outpost, where genes have a price.

- [ ] **Lines:** On both **Sell** and **Submarine** tabs the hammerhead row shows `Tainted <t> [-] 0 [+]` then `Clean <c> [-] 0 [+]`, with the game's word for tainted, counting the copies that tab can sell. Owned text shows `Owned: <n> (<tainted> Tainted, <clean> Clean)`, the two summing to the game's owned total (or the game's text when too narrow), and the tooltip has the full split. A gene type whose every copy is clean and uncombined looks like vanilla, as do unresearched genetic material and stabilozine.
- [ ] **Default pick and decrease:** Add one more copy than there are tainted ones with the row's vanilla add button: every Tainted copy and 1 Clean are chosen. Lower the crate number by 1: the Clean one drops first.
- [ ] **Selling the chosen copies:** Choose 1 Clean only and sell, in single player and as a multiplayer client and host, on both tabs. The weakest clean gene (lowest condition) is removed, the tainted ones stay, and the payout matches vanilla.
- [ ] **Combined gene:** Combine a hammerhead gene into a crawler gene, and keep one plain crawler gene so the crawler has a row. Neither the combined crawler nor the hammerhead inside it is offered on either tab (vanilla does not sell them; the crawler row counts only the plain one), but the crawler row shows a `Clean` line and its owned split names `Clean + Genetic Material (Hammerhead)` (or `Tainted + ...`), and the hammerhead's owned total counts the nested copy under its own state.
- [ ] **Console:** No `[LUA ERROR]` or Quartermaster error while doing the above.

## Crate controls & reconciliation

- [ ] **`[+]` and `[-]` buttons:** Click `[+]` on Masterwork; crate quantity increases by 1, total updates, and `[-]` becomes enabled. Click `[+]` up to the available count of that quality; `[+]` disables. Click `[-]` back to 0; crate clears and `[-]` disables.
- [ ] **Permissions & merchant balance:** Without sell permissions (multiplayer), `[+]` and `[-]` are disabled. When crate total exceeds merchant balance, the total turns red and the Sell button disables, matching vanilla.
- [ ] **External increase (lowest free first):** With 1 Masterwork chosen, click the row's vanilla add button (or increase the crate number input). The added copy takes the lowest quality still free (Normal).
- [ ] **External decrease (highest first):** With 1 Normal and 1 Masterwork chosen, decrease the crate number input by 1. Masterwork drops first, leaving Normal chosen.
- [ ] **Remove / Clear All / vanish:** Click the crate remove button or **Clear All**, or drop a chosen item on the floor before selling. Choices drop at 0 or reconcile cleanly when items vanish.
- [ ] **Per-tab, per-store & round-end lifetime:** Set different choices on **Sell** vs **Submarine** and at two different merchants; switching tabs/merchants preserves each choice. After leaving the outpost (round end), choices are cleared.
- [ ] **Every copy chosen:** Put all copies of a mixed item in the crate. Vanilla hides a normal list row, so its quality lines go with it; lowering the crate number brings the row and lines back. A **Requested Goods** row stays visible with its quality lines.

## Selling & money safety

- [ ] **Singleplayer Sell (inventory):** Choose 1 Normal and 1 Masterwork from a mixed `divingknife` stack with differing sellable conditions in 90–100% (e.g. 100% and 92% each; copies below 90% are unsellable in vanilla). Confirm sale: the 92% Normal and 92% Masterwork are removed; the 100% copies remain; money paid matches vanilla.
- [ ] **Singleplayer Sell (single-quality lowest condition):** Sell 1 of 3 `bandage` with different sellable conditions in 90–100% (e.g. 100%, 91%, 96%). The 91% copy is removed.
- [ ] **Singleplayer Sell from Sub:** Choose 1 Excellent from mixed sub items (conditions in 90–100%, e.g. 100% and 92%) and sell. The 92% Excellent copy is removed from the sub; money paid matches vanilla.
- [ ] **Multiplayer Sell (inventory):** As a multiplayer client (and as host), choose a specific quality from inventory and sell. The exact chosen copy is removed and the wallet payout matches vanilla.
- [ ] **Multiplayer Sell from Sub:** As a multiplayer client, choose 1 Masterwork from mixed sub items (conditions in 90–100%) and sell. The server removes that exact Masterwork copy from the sub and pays the exact vanilla amount.
- [ ] **Multiplayer back-to-back sub sales & rejection window:** On a multiplayer client with 2+ Masterwork copies on the sub (conditions in 90–100%), sell 1 Masterwork and immediately sell another Masterwork before the server reply (or test under latency). Both distinct copies are removed, no item is paid twice, and no Quartermaster error appears in the console. The server rejecting a sale (the copy hidden for 10 seconds, then sellable again) has no reliable in-game trigger, so it is covered by the offline tests only.
- [ ] **Multiplayer sale then crate change (paid once):** On a multiplayer client, note the wallet, sell 1 Masterwork from the **Submarine** tab, then immediately click `[+]` (and `[-]`) on a Submarine quality line before the server replies. The wallet rises by exactly one knife's price and only one copy leaves the sub.
- [ ] **Multiplayer window end with the store open:** On a multiplayer client, sell from the **Sell** tab and keep the store open on that tab for 10 seconds. The sell lists rebuild once with no console errors and no change to your choices. Close the store or switch to another campaign tab within the 10 seconds: nothing rebuilds and no error appears.
- [ ] **Dedicated server:** Run a dedicated server with Quartermaster in the mod list. Server logs no errors from Quartermaster and changes nothing on the server. A client without Quartermaster is asked to download it before joining (the tablet item makes the mod multiplayer-synced content).

## Quartermaster Tablet

Setup: `spawnitem quartermastertablet inventory`, then spread revolvers of mixed quality: `spawnitem revolver inventory 1 100 masterwork`, give a crewmate (bot or player) `1 masterwork` and `1 good`, and put `1 masterwork`, `1 good` and `2 normal` in a cabinet in another room (load one with `revolverround`). Drop a `divingknife` loose in a room, and put a `weldingtool` in a `toolbox` lying on the floor.

- [ ] **Crafting:** At an ordinary fabricator, the tablet is listed with no recipe or talent needed, costs 1 FPGA circuit and 1 plastic, and asks for mechanical 20 and electrical 20. No store sells it. Its icon and held sprite are the item finder's, tinted.
- [ ] **Open and close like the Logbook:** Holding the tablet in either hand shows the Quartermaster window centred in the game's item-window frame; it can be dragged by its frame. Moving the tablet to an inventory slot, or switching hands to another item, closes it. Holding it again opens it. Stunned, unconscious, with the HUD hidden or with the campaign map/store open, the window is hidden as other item windows are.
- [ ] **Close button:** The window's close button hides it; it stays closed while the tablet is held, and opens again after putting the tablet away and holding it again.
- [ ] **Rows and splits:** The window lists `Revolver  7  3 Masterwork · 2 Good · 2 Normal`, quality names in the game's language, rows sorted by name, each with its icon. Items without quality (revolver rounds) show only a total.
- [ ] **Genetic material:** `spawnitem geneticmaterialmudraptor inventory` twice and `spawnitem geneticmaterialcrawler inventory` twice. Get a tainted mudraptor gene (combining genes at a research station can taint the result). Combine a mudraptor gene into one crawler gene. The mudraptor row shows only the uncombined copies, split `<n> Clean · <n> Tainted` with the game's word for tainted; the combined mudraptor is not counted on its own. The crawler row's split names the combination (`1 Clean + Genetic Material (Mudraptor)`) apart from the plain crawler gene, and shows `Tainted + ...` when the combined gene is tainted. A used-up gene (condition 0) still counts. As a multiplayer client, a gene the host tainted during the round shows the same state the host sees; put that tainted gene in a cabinet, have another player join mid-round, and their split matches the host's.
- [ ] **Holders:** Expanding **Revolver** shows your name, the crewmate's name with `1 Masterwork, 1 Good`, and `<cabinet name> (<room>)` with `1 Masterwork, 1 Good, 2 Normal`. The rounds in the cabinet's revolver count under the cabinet; the knife shows `Loose in <room>`; the welding tool shows `Toolbox (<room>)`. A bot crewmate in another room or outside the sub still shows by name. Kill a bot crewmate aboard (`kill <name>`): its items stay listed under `<name> (dead)`; a dead outpost NPC's items are not listed.
- [ ] **Not listed:** Wires connected in the sub, items attached to walls, hidden items, fixtures and items in containers the crew cannot open are not listed; a spare coil of wire in a cabinet is. With an `smg` and its magazine in inventory there is no `SMG Round` row; a detached `circuitbox` with components inside lists the circuit box but not its parts; revolver rounds in a revolver and the tank in a welding tool are still listed.
- [ ] **Docked craft:** With a shuttle or drone docked, its loose and stored items are listed; an outpost you are docked to is not.
- [ ] **Stays current:** With **Revolver** expanded, a search typed and the list scrolled, move a revolver from the cabinet into your inventory. Within about two seconds the counts and holder lines update, and the row stays expanded, the search text stays and the scroll position does not jump.
- [ ] **Search:** Typing `rev` shows only Revolver and Revolver Round; clearing the search shows every row; a search with no match says `Nothing found.`.
- [ ] **Reload:** Run `cl_reloadlua` while holding the tablet with the window open, and again with it closed by the close button. No `[LUA ERROR]`, exactly one window, and the window shows (fresh: rows collapsed, search empty).
- [ ] **Store still works:** Repeat the **Load** and one **Singleplayer Sell** check above with the tablet in the mod: unchanged.
- [ ] **Multiplayer client and host:** As a client and as the host, the tablet lists the other players' and bots' items under their names, and the cabinet contents, with the same counts the host sees. A player who joins mid-round sees the same counts.
- [ ] **Performance:** On a large sub (Berilia, or a modded sub with more items), open the window. The frame rate does not drop noticeably (console `fpscounter` shows it), with **Revolver** expanded and collapsed, while typing a search, and while moving items. The console shows one `[Quartermaster] manifest: ... items read, ... rows, scan ... ms over ... frames, worst frame ... ms` line per window open: note the numbers in the test report. With the window closed the frame rate matches a game without the mod.
- [ ] **Hotkey settings:** In **Settings → Mods**, Quartermaster shows **Open the manifest with a hotkey** (off) and **Manifest hotkey** (`J`), each with its tooltip. With the setting off, `J` does nothing.
- [ ] **Hotkey:** Turn the setting on and start a round without holding the tablet. `J` opens the Quartermaster window in the item-window frame, centred, draggable by its frame, with the same rows, search and expand as the tablet's; `J` again or its close button closes it. Typing `j` in the chat, the console (F3) and the window's own search box types the letter and leaves the window as it was. Hold the tablet while the hotkey's window is open: only the tablet's window shows. Press `J` with the tablet's window open: it closes. Change the key in **Settings → Mods** (for example to `K`): the new key works at once and `J` no longer does. Turn the setting off with the window open: it closes. With the pause menu (Esc) or the settings open, `J` does nothing. With the hotkey's window open, talk to a merchant or open the map: the window is hidden, and it is back when you leave that screen. Leave the hotkey's window open at the end of a round: it is closed in the next round, and opening it there shows `Counting...` and then this round's counts (items sold at the outpost gone). With the HUD hidden (console `togglehud`) the window is hidden too. Run `cl_reloadlua` with the hotkey's window open: it closes, no `[LUA ERROR]`, and `J` opens exactly one window.
- [ ] **Hotkey in multiplayer:** As a client, the hotkey's window lists the same items as the tablet; the setting is your own and is not sent to the server.

