# Quartermaster

A Barotrauma mod with two features in one package:

- **Sell by quality:** choose how many copies of each quality to sell at an outpost store, on both the **Sell** (character inventory) tab and the **Submarine** (sell from sub) tab.
- **Quartermaster Tablet:** a craftable handheld item that, while held, shows a searchable manifest of the ship's items by quality and by who or what holds them.

## Requirements

- Barotrauma **1.15.38.1**.
- **Upgrading from Sell by Quality:** the mod was renamed in 0.2.0. Remove the old `LocalMods/SellByQuality` folder before installing Quartermaster, so the two do not both load.
- **Lua For Barotrauma (LuaCs)**, Workshop id 2559634234, installed and enabled on every player's game. Lua only; "Enable CSharp" can stay off.
- **The server and every player need Quartermaster enabled.** Since 0.2.0 the mod adds an item (the tablet), which makes it multiplayer-synced content: the game only lets players join a server whose synced mods they have. The server itself runs none of the mod's Lua.

## How it behaves

- **Quality selector lines.** Whenever the sellable copies of an item on the **Sell** or **Submarine** tab (including the **Requested Goods** section) span two or more quality levels, or you own any copy of that item above Normal quality, one line per sellable quality appears directly under that item's row, lowest quality first:
  `<quality name>  <sellable copies>   [-]  <chosen>  [+]`
  Quality names come from the game's localized text (`itemname.quality0..3`). So a row shows which quality its sellable copies are even when they are all one quality: 12 welding tools owned (9 Normal, 1 Good, 2 Excellent) with 3 Normal ones sellable on the sub show one line, `Normal quality 3 [-] 0 [+]`. Showing such a single line stores no choice by itself, so the item still sells lowest quality first. Items whose every owned copy is Normal look identical to vanilla. The **Buy** tab is never changed.
- **Vanilla sell crate stays the source of truth.** `[+]` and `[-]` add or remove one copy through the store's own methods (`ModifySellQuantity` / `ModifySellFromSubQuantity`), so permissions, merchant balance limits, totals and the shopping crate list work exactly as in vanilla. When the crate quantity changes any other way (the row's add button, the crate's number input, remove, clear all, or items vanishing), your per-quality choice reconciles automatically: increases take the lowest free quality first, and decreases drop the highest quality first.
- **Choice lifetime.** Choices are kept per tab, store and item type, and are dropped when the crate quantity reaches 0, after a sale, and between rounds.
- **Exact item pick.** Selling removes the exact number chosen of each quality, picking the lowest condition copy first within each quality. Single-quality items also sell lowest condition first. In single player, the mod only reorders vanilla's sellable list and never removes items from it. Sell prices and money paid are unchanged from vanilla.
- **Owned breakdown.** On sell tabs, whenever you own at least one copy above Normal quality, the row's owned text shows the quality split (for example, `Owned: 7 (5 Normal, 2 Masterwork)`), where Normal is the vanilla total minus the higher-quality copies. If the full split is too wide for the row it leaves Normal out (`Owned: 7 (2 Masterwork)`); if that is still too wide the row keeps the game's own text (`Owned: 7`). The split is never cut off, and the row tooltip always has the full breakdown. Shopping crate rows follow the same rule.
- **Genetic material.** On both sell tabs, a gene row gets the same lines split by taint instead of quality, with the tablet's words: `Tainted 1 [-] 0 [+]` and `Clean 1 [-] 0 [+]`, plus one line per combination for a combined gene (`Clean + Genetic Material (Mudraptor)`). Lines show whenever the sellable copies differ, or you own any tainted or combined copy of that gene; genes that are all clean and uncombined look like vanilla. The default pick (the row's add button, the crate's number input) takes tainted before clean, and within each uncombined before combined; within one line the lowest condition sells first. Lowering the crate drops the reverse way. The owned text shows the split the same way (`Owned: 4 (2 Tainted, 2 Clean)`), with Clean as the remainder and the same never-cut rule; a gene combined into another counts as a copy of its own type there, as the game's owned total counts it. Only copies the game itself sells are offered: vanilla never sells a gene combined into another, nor a gene that holds a combined gene. A gene whose state cannot be read shows as `?` instead of breaking the store. Genes have no quality, so prices are unchanged.
- **Fail-safe fallback.** If any patch or game member fails to register on a future game version, the mod rolls back all patches, logs one clear line to the console, and leaves the store pure vanilla.

## Quartermaster Tablet

- **Crafting.** Made at the ordinary fabricator from 1 FPGA circuit and 1 plastic (mechanical 20, electrical 20), with no recipe or talent needed. No store sells it. It needs no battery. Deconstructing it gives back 1 plastic. Its art is the handheld item finder's sprite, tinted brass.
- **Opening it.** Hold the tablet in a hand and the Quartermaster window appears in the middle of the screen, in the game's item-window frame, like the Logbook's: drag it by its frame, and put the tablet away to close it. The window also has a close button; after closing it, it stays closed until the tablet is put away and held again.
- **Hotkey (optional, off by default).** In the game's **Settings → Mods** tab, under Quartermaster, turn on **Open the manifest with a hotkey**. The **Manifest hotkey** (`J` by default, changed in the same tab) then opens and closes the same window at any time during a round, without the tablet, in the same frame. The key does nothing while you type in the chat, the console or a text box, or while the pause menu, the settings or another menu that takes the game's input (the tab menu, the campaign interface) is open. A store, map or other campaign screen hides the window, as the game hides a held tablet's, and it is back when you leave the screen. The window closes at the end of a round. Only one window shows at a time: holding a tablet closes the hotkey's window, and the hotkey closes an open tablet window. The tablet works the same with the setting on or off.
- **The list.** One row per item type that can be picked up and is aboard your submarine (and the same-team subs and shuttles docked to it) or in a crew member's inventory: icon, name, total and, for items that can have quality, the split by quality with the game's quality names, highest first (`Revolver  7  3 Masterwork · 2 Good · 2 Normal`). Rows are sorted by name, and the search box filters by name.
- **Who holds it.** Click a row to expand it: one line per holder, with its count and quality split. A holder is a crew member by name (player or bot, wherever they are), a container with the room it is in (`Armory cabinet (Armory)`), or `Loose in <room>`. Nested items (ammo in a gun in a locker) count under the outermost holder. A crewmate who died aboard keeps their line, marked `(dead)`, for what is still on the body.
- **Genetic material** is split the same way, by taint instead of quality, using the game's word for tainted (`Genetic Material (Mudraptor)  3  2 Clean · 1 Tainted`). A gene combined into another is part of that gene, not a copy of its own: its host's split names the combination (`1 Tainted + Genetic Material (Mudraptor)`), so different combinations of one gene are told apart, and a host counts as tainted when either gene is, as the game's own item name shows. Genes are counted at any condition. The store's sell tabs split genes the same way (see How it behaves).
- **Not listed:** doors, hatches and duct blocks, attached items, connected wires, hidden or non-interactable items, items in containers the crew cannot use, items inside a container whose inventory the game never shows or opens (an SMG magazine's round, a circuit box's parts, an alien vat until it is broken; the same rule the store uses for selling), fixtures that cannot be picked up, and items carried by characters outside the crew, alive or dead. Loose items inside equipment (fuel rods in a reactor, tanks in a suit locker) are listed under that container.
- **Staying current.** While a window is open the mod reads the crew's inventories and the ship's items at most 40 items per frame, so no single frame scans the whole ship: the largest vanilla sub (about 1,000 items) takes under half a second at 60 frames per second. Grouping, sorting and comparing what was read with the list on screen then take a fixed amount of work per frame too (about 20 frames for 1,000 items), and the window keeps showing the last complete list until the new one is ready. A new pass starts a second after the last one ended. A redraw walks at most 100 rows per frame; only the texts that changed are rewritten, and the list is rearranged only when the rows shown change; a move inside a collapsed row changes nothing on screen. Expanded rows, the search text and the scroll position are kept. Each time a window opens it counts afresh and says `Counting...` until the first list is ready, so it never shows counts from an earlier open or round. Nothing is scanned while no window is open, nor while the game hides a held tablet's window (HUD hidden, stunned or unconscious).
- **When a count fails.** If the first count fails, the window says `Could not count the items. See the console (F3).`; a later failure keeps the last list. Items that cannot be read are left out, logged once, and a note above the rows says how many (`2 items could not be read, so totals may be short.`).
- **Console line.** Each time a window opens, the console shows one line once its first list is on screen: `[Quartermaster] manifest: <items> items read, <rows> rows, scan <ms> ms over <frames> frames, worst frame <ms> ms` (the time adds up the mod's work in every frame from the start of the count until the rows are on screen; the worst frame is the slowest of those).
- **Without LuaCs** the tablet can still be crafted and held, but its window stays empty.

## Multiplayer

- The server and every player need the mod (see Requirements). The mod's Lua runs only on players' games; on a dedicated server it does nothing.
- Works in single player and as a multiplayer client or host.
- On both sell tabs in multiplayer, item IDs this client has just sent as sold are withheld from the sellable lists for 10 seconds (cleared on round end and `cl_reloadlua`), so vanilla's row counts, quality lines and sales always agree while waiting for the server, and a rejected sale becomes sellable again after 10 seconds; an open store rebuilds its sell lists when the 10 seconds end. The same ID is never placed into two `SoldItem` entries of one sale.
- On the **Submarine** sell tab in multiplayer, the client assigns the chosen item IDs to the newly created `SoldItem` and `SoldEntity` entries before sending the campaign state to the server, falling back to vanilla (`ID = 0`) if no valid item can be chosen. Once such an entry has been sent, the client marks it as already handled, so a later campaign state (another sale, or a `[+]`/`[-]` on the Submarine crate before the server replies) never makes the server pay for it again.
- **Limit:** two players selling the same submarine item at the same moment can still both be paid for it. A client-side mod cannot prevent this.
- **Limit:** if a crewmate picks up the chosen submarine item before the server processes your sale, the server still removes that item and pays you.
- **Limit:** if the server refuses a whole Submarine sale (for example, you are no longer at the merchant) and another change is sent before its correction arrives, that sale is not retried. Sell the item again.

## Limits

- Sell prices ignore quality (vanilla pricing; higher prices for higher quality are out of scope).
- No server-side Lua. The one setting is the tablet's hotkey (see Quartermaster Tablet), shown in the game's Settings → Mods tab by Lua For Barotrauma; the other XML content is the tablet item and its English text.
- Each feature loads on its own: if one fails to load, the other still works.

## Development

- `Quartermaster/` is the mod package: `filelist.xml`, `ModConfig.xml` (read by Lua For Barotrauma: it runs `Lua/Autorun/init.lua` once at load and loads `Config/Settings.xml`, the hotkey settings), `Items/quartermastertablet.xml` (the tablet), `Texts/English.xml` (its texts and the settings' texts), `Lua/Autorun/init.lua` (client gate, startup of each feature, round-end hook), `Lua/core.lua` (pure store logic, no game globals), `Lua/shared.lua` (helpers both features use: item rules and quality names), `Lua/store.lua` (LuaCs registrations, patches and store UI), `Lua/manifest.lua` (the tablet's grouping and item scan) and `Lua/tablet.lua` (the tablet window).
- Offline tests (Lua 5.2+): `lua tests/run_tests.lua`
- Offline tests on MoonSharp (the interpreter LuaCs uses): `pwsh -NoProfile -File tools/run_moonsharp.ps1`
- Lint: `luacheck Quartermaster/Lua tests/run_tests.lua` (config in `.luacheckrc`)
- Coding standards: [STANDARDS.md](STANDARDS.md)
- In-game boot-test checklist: [TESTING.md](TESTING.md)

## License

MIT, see [LICENSE](LICENSE).
