# Quartermaster

Lets you choose which quality of an item to sell at an outpost store, adds a craftable tablet that lists everything aboard your sub and can sell and buy for it, and adds buttons that tidy storage cabinets.

| Outpost menu | Sell |
|---|---|
| ![The Outpost menu: docked outpost, balance, and numbered lines for each screen](docs/images/outpost-menu.png) | ![The Sell screen: items by quality with prices and a cart](docs/images/sell.png) |

With the Outpost add-on, at your own outpost:

| Transfer | Manage |
|---|---|
| ![The Transfer screen: what Suggest takes from the outpost to the sub](docs/images/transfer.png) | ![The Manage screen: the outpost's figures and the manager's services](docs/images/manage.png) |

<!-- screenshot: docs/images/manifest-new.png (the Manifest with the New view, in-game, added later) -->

## Get it

Subscribe on the [Steam Workshop](https://steamcommunity.com/sharedfiles/filedetails/?id=3857024839), then enable **Lua For Barotrauma** and **Quartermaster** in **Settings → Mods** (in multiplayer: on the server and on every player's game).

To install it from this repo instead, copy the `Quartermaster` folder into your Barotrauma `LocalMods` folder and enable the same two mods.

Requirements:

- Barotrauma **1.15.38.1** or later.
- **Lua For Barotrauma (LuaCs)**, Workshop id 2559634234, installed and enabled on every player's game. Lua only; "Enable CSharp" can stay off.
- **Upgrading from Sell by Quality:** the mod was renamed in 0.2.0. Remove the old `LocalMods/SellByQuality` folder before installing Quartermaster, so the two do not both load.
- **The server and every player need Quartermaster enabled.** Since 0.2.0 the mod adds an item (the tablet), which makes it multiplayer-synced content: the game only lets players join a server whose synced mods they have. The server itself runs none of the mod's Lua.

## What it does

Three features in one package:

- **Sell by quality.** On the store's **Sell** and **Submarine** tabs, an item with copies of different qualities gets one line per quality under its row, with `[-]` and `[+]` to choose how many copies of each quality to sell. Selling removes exactly the copies you chose, and prices are the game's own. The owned text shows the quality split (for example `Owned: 7 (5 Normal, 2 Masterwork)`). Genetic material is split the same way, by taint instead of quality. The store's **Buy** tab is never changed.
- **Quartermaster Tablet.** A handheld item you craft at the fabricator from 1 Handheld Itemfinder and 1 FPGA circuit (no store sells it, and it needs no battery). Its top bar has three tabs (**Manifest**, **Item Finder**, **Outpost**), and **Outpost** opens a terminal menu leading to the outpost screens (with a quick-switch strip along the top of each sub-screen) and crew healing. The window's lists are drawn in green terminal text on near-black, like the Outpost terminal:
  - **Manifest:** a searchable list of the items aboard your sub and in your crew's inventories, split by quality and by condition (empty, low, partly used), with category icons, a line for each holder (crew member, container and room, or loose in a room), a **Locate** button, a **Pin** star on each row (pinned item types stay at the top of the Manifest and the Buy list, and stay listed at 0 on the Manifest when none are left), a **Desired amount** on each expanded row (shown as `usable/desired`, orange when short; types with a number above 0 stay listed at 0 when none are left), and a **New** view (single-player campaign) showing `+n` beside totals for items gained since you last marked them seen, carried across saved rounds, with goods bought from a store never counted as new, nor anything brought aboard at your own outpost (with the add-on below).
  - **Item Finder:** the tablet's own item finder.
  - **Outpost:** a terminal menu (`OUTPOST TERMINAL`) showing your docked location, balance and numbered lines picked by click or number key:
    - **Sell:** sells your sub's items to the stores of a docked outpost without opening the store, with a **Suggest** button that fills the cart with surplus crafting materials, creature drops no recipe uses and anything above its desired amount. It asks before it sells.
    - **Buy** (off by default): buys from every store at a docked outpost without opening them, cheapest store first, delivered to your sub's cargo room at once in single player and with the next round in multiplayer. Item types pinned on the Manifest also show first on the Buy list while **Pin buttons on the list** is on (by name, above the unpinned ones; no star button on Buy rows, and pinned types no store here sells get no row). A header row names the columns, and each row shows how many of that item are **aboard** (the Manifest's count, `12`; with a desired amount, `8/10`, orange while short), so you can see what you are low on. Its **Suggest** button fills the cart with the common crafting materials you are low on and anything below its desired amount, within a share of your money. It asks before it buys.
    - **Heal crew** (single player): on the Outpost menu itself, shows how many crew are hurt and the doctor's price; picking it asks `HEAL <n> CREW FOR <price>? [Y] YES  [N] NO` and heals the whole crew for at most that price, logging the result. Dimmed with why when undocked, nobody is hurt, there is no doctor, the outpost is hostile, or in multiplayer.

  Hold the tablet to open its window, or press the **Manifest hotkey** (`F5` by default) to open it without holding one. By default the hotkey needs a tablet aboard your sub.
- **Organize.** Two buttons on storage cabinets that have bottom slots for containers. **Organize** keeps one stack of each item in the cabinet, puts the extras in the containers in its bottom slots, and sorts it. The **sort order** button cycles the cabinet's sort order (name, category, quantity, quality, condition) and each cabinet remembers its own. Organize is built never to drop items: a move the game refuses is retried in another slot, and if anything would be left out, every moved item goes back.

Each feature has its own switch in **Settings → Mods**, under Quartermaster; the ones that turn a whole feature off, such as **Selling**, **Pin buttons on the list** (Manifest stars and pinned-first order on the Manifest and Buy list) and **Desired amounts on the list**, are listed first, under **Features**. The full description of every feature is in [docs/features.md](docs/features.md).

## Add-on: Quartermaster H&H - Outpost

A separate package in this repo (`Quartermaster-Outpost`, version 0.4.1) for the **Home & Harbor** DLC's own outpost. It needs Quartermaster 0.6.0 or later, Lua For Barotrauma and the DLC. Subscribe on the [Steam Workshop](https://steamcommunity.com/sharedfiles/filedetails/?id=3861966086), or copy the folder into `LocalMods` beside `Quartermaster` and enable both. Away from your own outpost, its three lines stay dimmed on the Outpost menu (`your own outpost only`); without the add-on, they are absent.

- **Quartermaster Terminal.** A wall-mounted window made at the fabricator from 1 Terminal, 1 FPGA circuit and 2 electrical wire of any color (electrical 30; no store sells it, it needs no power, a wrench detaches it, it deconstructs into a Terminal). Select it to open the Quartermaster window. The Transfer screen needs one attached at your outpost and one on your submarine; the Trade and Manager tabs and the outpost list need only the one at the outpost.
- **Submarine | Outpost.** With a terminal attached at your own outpost and your sub docked there, any Quartermaster window (tablet, hotkey or terminal) gets a switch by the Manifest's search box that lists the outpost's items. With **Outpost** selected, the hotkey's window shows the outpost terminal's map on its Item Finder tab, even from aboard the sub, and Locate on an outpost row marks the item there.
- **Transfer** (setting **Outpost Transfer tab**, on), opened from the Outpost menu (`TRANSFER ITEMS`) or the strip (`TRANSFER`). Two sides, **Take to sub** (the outpost's items) and **Send to outpost** (the sub's), one line per item type and quality with how many are on each side, a picker, and **Locate**. Only items in plain storage (cabinets, lockers, crates, cargo shelves) or loose in a room move; nothing in a device, a turret, a weapon, a suit, a planter, someone's hands, or a locked or hidden container, and nothing in or into a container you could not open yourself (one for the outpost's people only, or a secure cabinet that needs an ID card you do not carry). Each item goes into the other side's preferred cabinet for it, then crates, then any storage; what finds no room stays. **Transfer** asks first and says at the end how many were taken, sent and had no room, and how many had changed or gone since the list was read. Single player only; in multiplayer the list and Suggest work and Transfer is greyed.
- **Suggest** fills both sides, picking only full copies that hold nothing: it leaves loaded guns, a welding tool with its tank and anything else with something inside (picked by hand, they move with what they hold). A magazine's own rounds don't count as something inside. The outpost keeps the amounts below (P is its population, at least 1; the setting **Outpost keeps**: Less halves, More doubles, minimums unscaled). Below them your sub sends what it can spare; above them the outpost gives its full-condition surplus from storage, first **for you** up to your desired amount or crafting-material keep level, the rest **to sell** (normal quality only), and items taken to sell are marked so the Sell screen's Suggest offers them at the next outpost, where a sale takes marked copies first.

| Kind | Kept at the outpost | Surplus taken |
|---|---|---|
| Food (raw 1 unit, cooked 2, luxury 5) | P x 13/3 units, at most max(79, 2P) | never |
| Reactor fuel (uranium rod 1 unit, thorium 2, volatile fulgurium 5) | 4 units per reactor | never |
| Raw plants (with the doctor's or mechanic's workstation) | 10 each | never |
| Uranium, thorium, fulgurium | 5 each with the electrician's workstation, else 0 | yes |
| Aluminium, steel, iron, phosphorus | 10 each with the security ammo bench, else as a material | yes |
| Ores (with the miner's workstation) | 10 each | never |
| Turret ammo | 6 in all x max(1, P/20), at least 3 | what the outpost makes |
| Hand ammo | 60 in all x max(1, P/20), at least 30 | what the outpost makes |
| Guns (not knives, batons or other melee weapons) | 9 in all x max(1, P/20), at least 6 | the outpost's own guns, normal quality |
| Medicine and essentials | P/2 each, at least 4 | yes |
| Oxygen and welding fuel tanks | max(8, P/2) each | yes |
| Welding tools, diving masks, battery cells, wire | 4 each | yes |
| Creature products | 2 each | yes |
| Other crafting materials | 0 | yes |

The sub keeps when sending: food 2 per crew member, 4 spare fuel rods (rods in a reactor don't count), 12 turret ammo (4 of each type), 120 hand ammo (24 of each), one gun per crew member plus 2 (only normal-quality guns are sent), each material's keep level, 4 of each other raw plant, no ores; medicine, tanks, small goods and creature products are never sent. An item type's **Desired amount** replaces what the sub keeps of that type (the totals for food, fuel, ammo and guns still apply, and count stored copies only), counting the copies your crew carries (and a non-excluded type with no row of its own is taken **for you** up to its desired amount, never to sell); outpost targets and items never taken are unchanged.

A container picked by hand (a crate, a toolbox) moves with what is in it and counts as one item; what is in it loses any sell mark.

- **Trades** (setting **Outpost Trade tab**, on), opened from the Outpost menu (`ARRANGE TRADES`) or the strip (`TRADES`). At your own outpost, with a terminal attached there (none is needed aboard), it arranges several of the outpost manager's trades with the neighbouring outposts in one go, instead of one conversation per shipment. The top line shows the outpost's Wealth and what the cart costs; then **Buy** and **Sell**, four goods each (food, military supplies, essentials, ore and minerals), each line the game's own option text with its price, **Have:** how much of that good the outpost holds, and a picker. Buy lines share the outpost's Wealth; a Sell line can take what the outpost holds over the shipment size; each line at most 20. **Arrange** asks first, then runs the game's own trade step once per shipment, one a frame, Buy lines first: a line ends early when no outpost nearby could sell or buy more, or when the Wealth or the stock ran out, and the others go on. One message says at the end how many of the shipments were arranged and which lines were cut short and why. The prices, the shipment sizes, the 3-step range for partners and the partners' own rules are the game's own, read from its conversation, so a game update or another mod that changes them changes the tab too. The shipments still travel by submarine as the game's do, and can be lost on the way. Single player only: in multiplayer the lines show and **Arrange** is greyed.
- **Manage** (setting **Outpost Manager tab**, on), opened from the Outpost menu (`MANAGE OUTPOST`) or the sub-screen strip (`MANAGE`). At your own outpost, with a terminal attached there, a terminal-style screen (green monospaced text on a near-black panel, sharing Quartermaster's `terminal.lua`) runs the outpost manager's services without the conversation. It shows the outpost's population, its Wealth, the taxes due and every resource the manager's status report lists, in three columns with the numbers lined up, then five numbered commands: **[1] Collect taxes** (the game's own collection; the log says how much came in), **[2] Send expedition** (asks first, then runs the game's own check, expedition and charge once; no destination in reach costs nothing), **[3] Outpost layout** (closes the window and opens the game's own management screen), **[4] Get device catalog** and **[5] Get decoration catalog** (the decoration one once the research for it is done; nothing is issued to someone already carrying one). Click a command or press its number on the number row or the numpad (`0` returns to the Outpost menu); while the tab has the keys the hotbar does not also use that number. A command that cannot run now is dimmed with its reason, and picking it prints that reason. The log above the prompt keeps the results until round end. The services, prices and rules are the game's own, read from its conversation. Single player only.

## Testing status

- The Lua logic has offline tests run under MoonSharp, the Lua engine LuaCs uses.
- In game: played in a single-player campaign for several days, with the Outpost add-on's terminal, outpost list and Transfer, Trade and Manager tabs (taxes collected, an expedition sent, the catalogs issued). The checklist is in [TESTING.md](TESTING.md).
- The 0.6.0 window (three tabs, the Outpost menu, a crew heal from it, the green lists): played by the author in a single-player campaign.
- Multiplayer is not yet confirmed.

## Compatibility and known limits

- The **Where is my items** mod ([Workshop](https://steamcommunity.com/sharedfiles/filedetails/?id=3823602077)) also shows the marks when you press **Locate**; it is not needed.
- Sell prices ignore quality (vanilla pricing).
- Heal crew works in single player only; in multiplayer it is dimmed on the Outpost menu (`single player only`).
- In multiplayer, two players selling the same submarine item at the same moment can both be paid for it, and if a crewmate picks up the chosen submarine item before the server processes your sale, the server still removes that item and pays you.
- If any patch or game member fails to register on a future game version, the mod rolls back all its patches, logs one line to the console and leaves the store vanilla.
- More limits and multiplayer details are in [docs/features.md](docs/features.md).

## For developers

The code layout, the test and lint commands and the standards are in [docs/development.md](docs/development.md); the full behaviour reference is [docs/features.md](docs/features.md). Run the offline tests with `lua tests/run_tests.lua` (or `pwsh -NoProfile -File tools/run_moonsharp.ps1` for MoonSharp) and lint with `luacheck Quartermaster/Lua tests/run_tests.lua`.

## License

MIT, see [LICENSE](LICENSE).

<sub>🤖 Generated with [Claude Code](https://claude.com/claude-code), built with [Orc-istration](https://github.com/Co0pDawg/Orc-istration) 🧌 in [Orca ADE](https://github.com/stablyai/orca) 🐋</sub>
