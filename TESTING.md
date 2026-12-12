# In-game test checklist

Offline tests cannot launch Barotrauma, so every check below must be verified in game on Barotrauma **1.15.38.1** with **Lua For Barotrauma (LuaCs)** enabled.

## Setup

1. Copy (or link) `SellByQuality` into `<Barotrauma install>\LocalMods\SellByQuality`.
2. In **Settings → Mods**, enable **Lua For Barotrauma** and **Sell by Quality**.
3. Open a campaign at an outpost with a merchant. Run `enablecheats`, then prepare mixed-quality stacks on your character and on the submarine with `spawnitem [item] [cursor/inventory/cargo/random/name] [amount] [condition] [quality]`, where quality is `normal`, `good`, `excellent` or `masterwork`. For example:
   - `spawnitem divingknife inventory 2 100 normal` and `spawnitem divingknife inventory 2 92 masterwork` (your inventory)
   - `spawnitem divingknife cargo 2 100 good` and `spawnitem divingknife cargo 2 95 masterwork` (loose in the submarine's cargo area)
   - `spawnitem bandage inventory 3 91` (a non-quality item)

   Copies below 90% condition are not sellable in vanilla.
4. Open the console with **F3** to watch for `[SellByQuality]` messages and confirm zero `[LUA ERROR]` lines.

## Boot & safety

- [ ] **Load:** Start a campaign round at an outpost. Console shows `[SellByQuality] loaded (v0.1.0).` with zero `[LUA ERROR]` or Harmony patch warnings.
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
- [ ] **Multiplayer back-to-back sub sales & rejection window:** On a multiplayer client with 2+ Masterwork copies on the sub (conditions in 90–100%), sell 1 Masterwork and immediately sell another Masterwork before the server reply (or test under latency). Both distinct copies are removed, no item is paid twice, and no Sell by Quality error appears in the console. The server rejecting a sale (the copy hidden for 10 seconds, then sellable again) has no reliable in-game trigger, so it is covered by the offline tests only.
- [ ] **Multiplayer sale then crate change (paid once):** On a multiplayer client, note the wallet, sell 1 Masterwork from the **Submarine** tab, then immediately click `[+]` (and `[-]`) on a Submarine quality line before the server replies. The wallet rises by exactly one knife's price and only one copy leaves the sub.
- [ ] **Multiplayer window end with the store open:** On a multiplayer client, sell from the **Sell** tab and keep the store open on that tab for 10 seconds. The sell lists rebuild once with no console errors and no change to your choices. Close the store or switch to another campaign tab within the 10 seconds: nothing rebuilds and no error appears.
- [ ] **Dedicated server:** Run a dedicated server with Sell by Quality in the mod list. Server logs no errors from Sell by Quality and changes nothing on the server.
