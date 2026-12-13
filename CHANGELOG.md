# Changelog

## 0.1.0: Unreleased

First version of Sell by Quality, for Barotrauma 1.15.38.1. Requires Lua For Barotrauma (LuaCs).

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
