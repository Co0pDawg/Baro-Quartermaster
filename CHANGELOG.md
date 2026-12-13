# Changelog

## 0.2.0: Unreleased

- Added the **Quartermaster Tablet**, crafted at the fabricator (FPGA circuit + plastic, mechanical 20, electrical 20; no recipe, not sold, no battery). While it is held, a window like the Logbook's lists every item that can be picked up aboard the sub (and docked same-team craft) or on the crew: one row per item type with icon, total and the split by quality, sorted by name, with a search box. Expanding a row shows each holder (crew member, container and its room, or loose in a room) with its count and split; nested items count under the outermost holder.
- The tablet splits genetic material into clean and tainted (the game's word for tainted), and names each combined gene's combination in its host's split; a combined gene is not listed on its own.
- The store's **Sell** and **Submarine** tabs now split genetic material too: one line per sellable variant (`Tainted`, `Clean`, each combination) with `[-]` and `[+]`, whenever the sellable copies differ or any owned copy of that gene is tainted or combined. The default pick takes tainted before clean and uncombined before combined, lowest condition first within a line, and lowering the crate drops the reverse way. The owned text and its tooltip show the split (`Owned: 4 (2 Tainted, 2 Clean)`). A gene whose state cannot be read shows as `?`. Quality items, prices and counts are unchanged.
- The tablet leaves out attached items, connected wires, hidden or non-interactable items, items in containers the crew cannot use, items inside containers whose inventory the game never shows or opens (magazine rounds, circuit box parts), and items carried by characters outside the crew. A crewmate who died aboard keeps their line, marked dead. An item that cannot be read is skipped and logged once; the rest of the list still shows.
- The window rescans once a second while open and redraws only on a change, keeping expanded rows, the search text and the scroll position. It has a close button and closes when the tablet is put away.
- **The mod is now needed by the server and every player:** the tablet item makes it multiplayer-synced content. The server still runs none of the mod's Lua.
- The store feature and the tablet load independently; the store's item rules and quality names now live in a shared helper both use. Store behaviour for other items is unchanged.
- The tablet has not yet been seen in game. See [TESTING.md](TESTING.md) for the boot-test checklist.

## 0.1.0: Unreleased

First version of Quartermaster, for Barotrauma 1.15.38.1. Requires Lua For Barotrauma (LuaCs).

- Added per-quality selector lines (`<quality> <available> [-] <chosen> [+]`) under multi-quality item rows on the store's **Sell** and **Submarine** tabs, including **Requested Goods** groups, using the game's localized quality names (`itemname.quality0..3`).
- Wired `[+]` and `[-]` through the store's vanilla crate methods (`ModifySellQuantity` / `ModifySellFromSubQuantity`) and reconciled per-quality choices whenever the crate changes externally (increases take lowest free quality first; decreases drop highest quality first).
- Steered sales in single player, multiplayer inventory sell, and multiplayer sell-from-sub so the exact chosen qualities (lowest condition first within each quality, and lowest condition first for single-quality items) are sold without altering vanilla counts or pricing. In single player, vanilla's sellable list is only reordered with no ID exclusion.
- Withheld recently sent item IDs from multiplayer sellable lists on both tabs for 10 seconds (cleared on round end and reload) so row counts, quality lines and sales always agree, duplicate IDs never enter two `SoldItem` entries of one sale, and server-rejected sales recover after 10 seconds; kept `SoldEntity.SetItem` on the multiplayer sub tab with vanilla `ID = 0` fallback.
- Added owned-count quality splits on sell tabs whenever owned copies above Normal exist, rescanning only when vanilla's owned totals change or a sell list rebuilds, shortening automatically to stay readable and keeping the full breakdown in tooltips.
- Added all-or-nothing startup rollback so any missing member or failed patch leaves the store pure vanilla with one clear console log line; server side does nothing.
- Fixed a multiplayer double payout: a sale from the sub is marked as handled once its campaign state has been sent, so a second sale or a Submarine crate change before the server's reply never pays for it again (two players selling the same sub item at once is a documented limit).
- An open store now rebuilds its sell lists when the 10-second window ends, so a rejected copy reappears without any click.
- `cl_reloadlua` with the store open rebuilds both sell tabs from the new load; a failed install removes the earlier load's quality lines and restores the rows.
- The owned split now shows only after both the sub scan and the crew scan succeed; a failed line build leaves the row vanilla; a `Q<n>` fallback label is retried instead of cached; the split and its tooltip line are re-applied after a forced rescan, crate rows included.
- A quality choice is now kept while the crate still holds the item, even if the other quality briefly leaves; a choice at another merchant is dropped once that merchant's crate is emptied.
- A row now shows a line for its sellable quality whenever you own any copy of that item above Normal, even if every sellable copy is one quality; such a line stores no choice until you click it.
- When the owned split does not fit the row, the row shows the game's own owned text instead of a cut-off split; the tooltip keeps the full breakdown.
- Loading, the owned text split, quality lines and selling the right copies have been seen in game; multiplayer is not yet confirmed. See [TESTING.md](TESTING.md) for the boot-test checklist.
