-- Quartermaster Sell tab: a tab module of the window (tablet.lua's tab contract) that sells the sub's items to the
-- docked outpost's stores without the store screen (sell.lua: the planning, the reads and the sale). The Manifest's
-- frame with its search box and category buttons, the list replaced by the Sell panel: one row per item type the game
-- would sell from the sub (sell.read_step's groups), under it one line per variant (the store's own sell lines' split),
-- each with how many are sellable, the price each, the store that would buy, a quantity picker (less, more, all, none)
-- and the line's total; a footer with the cart's total, Suggest, Clear and Confirm. With QuickSell on each line also
-- gets Sell 1 and Sell all. The list is built and brought up to date as the Manifest's is: rows built once and kept, at
-- most the window's ROWS_PER_FRAME built and WALK_PER_FRAME item types walked a frame and SELL_FRAME_BUDGET of work done,
-- only changed texts written; a cart change only brings texts up to date, the item types clicked first.
-- SellingEnabled off turns all of selling off (this tab, quick selling, Suggest; store.lua drops its quality lines);
-- SellFromWindow off only this tab. Loaded by Lua/Autorun/init.lua from the module list (modules.lua) once the window
-- has loaded; its install adds the tab to the window. Client-side only.
-- luacheck: read globals Quartermaster GUI Vector2 LuaUserData

local SBQ = Quartermaster
local core = SBQ.core
local shared = SBQ.shared
local sell = dofile(SBQ.Path .. "/Lua/sell.lua")
local materials = dofile(SBQ.Path .. "/Lua/materials.lua")
local outpost = dofile(SBQ.Path .. "/Lua/outpost.lua")

local M = {}
M.sell = sell
M.materials = materials

-- The tab's id (its buttons' UserData "qm_tab:sell", the window's view.tab, its panel at view.sell) and the name its
-- errors are logged under ("Sell.render", ...).
M.id = "sell"
M.name = "Sell"
M.menu_order = 1
-- The Sell list's work one frame does at most (seconds of the window's clock): building rows and lines and bringing
-- their texts up to date stop once it has passed, after one row at least.
M.SELL_FRAME_BUDGET = 0.003
-- The footer's cart text width (a share of the footer): the full width while the Suggest button is hidden, less the
-- button's width while it is shown.
M.SELL_CART_WIDTH = 0.56
M.SELL_SUGGEST_WIDTH = 0.16
-- The columns of a line and of an item type's row, as shares of the row (with the picker's 0.29 and the total's 0.1
-- each set adds up to 0.93, or to 1.0 with the quick buttons: the row stretches to the list). The quick buttons (Sell 1,
-- Sell all) are as wide as their labels need at the list's width (ui.button_px, as the Buy tab's pickers); one and every
-- here are the room they are planned at (about 67 and 84 pixels of the list's 836 at 1920x1080). Wider ones take the
-- difference from a line's label and store columns and from a row's name and count columns, in proportion (quick_columns),
-- so a row still lines up with its lines.
M.COLUMNS = { indent = 0.03, label = 0.16, avail = 0.06, price = 0.1, store = 0.19, name = 0.38, count = 0.16, }
M.QUICK_COLUMNS = { indent = 0.02, label = 0.15, avail = 0.05, price = 0.09, store = 0.12, name = 0.29, count = 0.14,
    one = 0.08, every = 0.1, }
-- The pixels kept between a row's name and its count at least, and the characters of a name a three-digit count must leave
-- room for: where it does not ("120 sellable" at 1366x768 with the quick buttons), the counts are numbers alone.
M.NAME_GAP = 10
M.NAME_LEAST = 6
-- The switches (Config/Settings.xml), each read while the game runs; one not found counts as on, except those in
-- SWITCH_DEFAULTS (quick selling sells with no question asked, so it is never on unless the player turned it on).
-- SellingEnabled is selling's master switch: off, nothing here runs and the store has no quality lines (store.lua).
M.SELLING_SETTING = "SellingEnabled"
M.SELL_SETTING = "SellFromWindow"
M.QUICK_SELL_SETTING = "QuickSell"
M.SELL_MERCHANT_SETTING = "SellNeedsMerchant"
M.SUGGEST_SETTING = "SellSuggest"
M.SUGGEST_FOOD_SETTING = "SellSuggestFood"
M.SWITCHES = { M.SELLING_SETTING, M.SELL_SETTING, M.QUICK_SELL_SETTING, M.SELL_MERCHANT_SETTING, M.SUGGEST_SETTING,
    M.SUGGEST_FOOD_SETTING, }
M.SWITCH_DEFAULTS = { [M.QUICK_SELL_SETTING] = false, [M.SELL_MERCHANT_SETTING] = false,
    [M.SUGGEST_FOOD_SETTING] = false, }
-- Seconds between checks whether a sale may be made now (sell.status), while a window is open and selling is on.
M.SELL_STATUS_INTERVAL = 0.5
-- The sale messages' colour: a green of the mod's own (the game's GUIStyle.Green is 154,213,163, style.xml:7).
M.SELL_MESSAGE_COLOR = { 117, 211, 86, 255, }
-- Marked for sale: an add-on tags items (Item.AddTag) for Suggest to sell, and turns the marks on (M.use_marks). While
-- on, each Sell read counts per item type and variant the copies with the tag, and Suggest puts those copies in the cart
-- for item types with no keep level or desired amount (types with one follow it, marks ignored); a sale takes a quality's
-- marked copies before its others (sell.sell).
M.MARK_TAG = "qm_for_sale"

local make_raw_lstring = shared.make_raw_lstring
local make_rich_string = shared.make_rich_string

-- Module state (reset on install) ---------------------------------------------------------------------------------

local win = nil -- the window (tablet.lua's module), set by install
local ui = nil -- the window's UI helpers (ui.lua)
local switches = {} -- setting name -> ISettingBase<bool>, for the switches found (M.SWITCHES)
local texts_cache = nil -- the tab's texts, read again each time a window opens (on_open)
-- The switches as this frame's state check read them: selling on (SellingEnabled and SellFromWindow), quick selling
-- and Suggest.
local frame_on, frame_quick, frame_suggest = false, false, false
-- Whether a sale may be made now (sell.status: state, ctx) and when that was checked; the read in progress, the last
-- complete one (sell.read_step's result) and when the last read ended (sell_read_at); the cart ({ [line key] = qty }),
-- shared by every window; and the allocation of the cart over the stores for that result and cart.
local sell_state, sell_ctx, sell_checked, sell_docked = "off", nil, nil, false
local outpost_ok = false
local sell_read, sell_result, sell_read_at = nil, nil, nil
local sell_version = 0 -- bumped with sell_result
local sell_read_failed = false -- the last read threw (sell_result is then nil): the list says it could not be read
local sell_list_time = 0 -- the last list call's duration (seconds, sell.clock), for the wait before the next read
local sell_left = false -- the tab was left since the last read started
local slow_list_said = false -- a slow list call was said in the console (once per load)
local cart, cart_version = {}, 0
-- The item types whose lines a click changed since the Sell list last started bringing its texts up to date: theirs
-- first ({ list of pids, [pid] = true }).
local sell_touched = {}
local sell_alloc, sell_alloc_key = nil, nil
local sell_categories = {} -- { [category flag] = item types of sell_result with it }
local sell_where = nil -- the stores the last status check may sell to (step_sell_status)
local sell_box = nil -- the open yes/no box ({ box, cart: the cart it was opened for, close: No's }), one at a time
-- The Suggest button (suggest): the recipe scan, its state and the keep levels are materials.lua's (read once per load,
-- shared with the Buy tab; the scan starts the first time either tab is shown with its Suggest switch on). key: the
-- keep scale while suggestions are shown (the switch on and the scan done), else false, and version, bumped when it
-- changes (the rows' tooltips are written again). snap: the copies aboard outside the Sell list ({ seq = the window's
-- count sequence of the Manifest count it was taken for, extra = { [pid] = n } }, suggest.take_snapshot); shown_snap:
-- the one the tooltips were last written for (a new one bumps version too: the tooltips say how many are aboard).
-- food: SellSuggestFood as the tooltips were last written for; food_cart: the cooking ingredients' lines Suggest filled
-- and no click changed since ({ [line key] = true }). The Suggest functions are its fields too.
local suggest = { key = false, version = 0, snap = nil, shown_snap = false, counted = false, prefs_key = false,
    food = false, food_cart = {}, }
-- Suggest's narrowed view (a panel's sv.narrow: { pids, epoch, cart }): bumping narrow_epoch ends every panel's (a
-- Clear, a cart sale that sold something, round end). frame_no counts the frames a window is open (M.state), so a panel
-- tells a frame it was not shown (its tab or window left: a window opens on the Manifest), which ends its view too.
local narrow_epoch, frame_no = 0, 0
-- Marks (M.use_marks): on or off, and the tag's Identifier (built once, the first read with marks on; false when it
-- could not be built: logged once, nothing counted).
local marks_on, mark_id = false, nil

-- Helpers ---------------------------------------------------------------------------------------------------------

local function log_error_once(context, err)
    win.log_error_once(context, err)
end

-- Whether a switch (M.SWITCHES) is on, read live; one not found or unreadable has its default (tablet.read_switch).
local function switch_on(name)
    return win.read_switch(switches, M.SWITCH_DEFAULTS, name)
end

-- Selling from the window is on: SellingEnabled and SellFromWindow.
local function selling_on()
    return switch_on(M.SELLING_SETTING) and switch_on(M.SELL_SETTING)
end

local function format_money(amount)
    return ui.format_money(amount)
end

local function fill(template, count, money)
    return ui.fill(template, count, money)
end

local function text(tag, fallback)
    return shared.text(win.try, tag, fallback)
end

-- The tab's texts, read again each time a window opens; partial: the window's partial-count note.
local function get_texts()
    if texts_cache == nil then
        texts_cache = {
            -- The tab's button and its tooltips by sell.status's state.
            tab_sell = text("quartermaster.tabsell", "Sell"),
            menu_sell = text("quartermaster.menusell", "SELL"),
            strip_sell = text("quartermaster.stripsell", "SELL"),
            sell = {
                ok = text("quartermaster.selltab", "Sell items from the sub to this outpost's stores."),
                unavailable = text("quartermaster.sellunavailable",
                    "Selling from the window is not available. See the console (F3)."),
                campaign = text("quartermaster.sellcampaign", "Selling works only in a campaign."),
                outpost = text("quartermaster.selloutpost",
                    "Selling works only while the sub is docked at a friendly outpost with a store."),
                permission = text("quartermaster.sellpermission", "You do not have permission to sell the sub's items."),
                merchant = text("quartermaster.sellmerchant", "Stand next to a merchant to sell."),
            },
            sell_note = {
                ok = text("quartermaster.sellnoteok", "sell to this outpost's stores"),
                unavailable = text("quartermaster.sellnoteunavailable", "not available"),
                campaign = text("quartermaster.sellnotecampaign", "campaign only"),
                outpost = text("quartermaster.sellnoteoutpost", "not docked"),
                no_store = text("quartermaster.sellnotenostore", "no friendly store here"),
                permission = text("quartermaster.sellnotepermission", "no permission"),
                merchant = text("quartermaster.sellnotemerchant", "stand by a merchant"),
            },
            sell_reading = text("quartermaster.sellreading", "Reading what can be sold..."),
            sell_read_failed = text("quartermaster.sellreadfailed", "Could not read what can be sold. See the console (F3)."),
            sell_empty = text("quartermaster.sellempty", "Nothing aboard can be sold here."),
            sell_sellable = text("quartermaster.sellsellable", "[count] sellable"),
            sell_no_price = text("quartermaster.sellnoprice", "No store here buys this."),
            sell_no_cash = text("quartermaster.sellnocash", "No store here can pay for this."),
            sell_left_out = text("quartermaster.sellleftout", "[count] left out: no store can pay"),
            sell_all = text("quartermaster.sellall", "All"),
            sell_none = text("quartermaster.sellnone", "None"),
            sell_clear = text("quartermaster.sellclear", "Clear"),
            sell_confirm = text("quartermaster.sellconfirm", "Sell"),
            sell_one = text("quartermaster.sellone", "Sell 1"),
            sell_everything = text("quartermaster.selleverything", "Sell all"),
            sell_cart = text("quartermaster.sellcart", "Cart: [count] items, [money]"),
            sell_box_header = text("quartermaster.sellboxheader", "Sell from the sub"),
            sell_box_text = text("quartermaster.sellboxtext", "Sell [count] items for [money]?"),
            sell_done = text("quartermaster.selldone", "Sold [count] items for [money]."),
            sell_sent = text("quartermaster.sellsent", "Sale sent: [count] items for [money]. The server confirms it."),
            sell_nothing = text("quartermaster.sellnothing", "Nothing was sold."),
            sell_failed = text("quartermaster.sellfailed", "The sale stopped. See the console (F3)."),
            sell_partial = text("quartermaster.sellpartial",
                "Sold [count] items for [money], then the sale stopped. See the console (F3)."),
            sell_partial_sent = text("quartermaster.sellpartialsent",
                "Sale sent: [count] items for [money], then the sale stopped. See the console (F3)."),
            sell_not_sent = text("quartermaster.sellnotsent",
                "Sold [count] items for [money] here, but the sale could not be sent to the server. See the console (F3)."),
            sell_changed = text("quartermaster.sellchanged", "The cart changed, so nothing was sold. Click Sell again."),
            sell_reloaded = text("quartermaster.sellreloaded", "Quartermaster was reloaded; nothing was sold."),
            sell_offer = text("quartermaster.selloffer", "The offer changed, so nothing was sold. Click Sell again."),
            sell_suggest = text("quartermaster.sellsuggest", "Suggest"),
            sell_suggest_tooltip = text("quartermaster.sellsuggesttooltip",
                "Fill the cart with the crafting materials beyond what is worth keeping, creature drops no recipe uses "
                .. "and what is above your desired amounts, and show only the items in the cart. Other rows are left as "
                .. "they are; Show all "
                .. "brings back the whole list and Clear empties the cart. "
                .. "Nothing is sold until you click Sell."),
            sell_show_all = text("quartermaster.sellshowall", "Show all"),
            sell_show_all_tooltip = text("quartermaster.sellshowalltooltip",
                "Show every item that can be sold again. The cart is kept."),
            sell_suggest_none = text("quartermaster.sellsuggestnone", "Nothing to suggest."),
            sell_suggest_working = text("quartermaster.sellsuggestworking",
                "Working out which materials the recipes use..."),
            sell_suggest_failed = text("quartermaster.sellsuggestfailed",
                "Could not read the recipes. See the console (F3)."),
            sell_suggest_tip = text("quartermaster.sellsuggesttip", "Used in [count] recipes; suggested keep [keep]."),
            sell_suggest_tip_one = text("quartermaster.sellsuggesttipone", "Used in 1 recipe; suggested keep [keep]."),
            sell_suggest_tip_aboard = text("quartermaster.sellsuggesttipaboard", "[count] aboard."),
            sell_suggest_tip_desired = text("quartermaster.sellsuggesttipdesired",
                "Desired amount [keep], [count] aboard."),
            sell_suggest_tip_desired_only = text("quartermaster.sellsuggesttipdesiredonly", "Desired amount [keep]."),
            sell_suggest_tip_unused = text("quartermaster.sellsuggesttipunused",
                "Used in no recipe, so Suggest offers them all."),
            sell_suggest_tip_food = text("quartermaster.sellsuggesttipfood",
                "A cooking ingredient; Suggest offers them all."),
            sell_suggest_tip_food_kept = text("quartermaster.sellsuggesttipfoodkept",
                "A cooking ingredient, so Suggest leaves it."),
            sell_marked_tip = text("quartermaster.sellmarkedtip", "[count] marked for sale."),
            yes = text("Yes", "Yes"),
            no = text("No", "No"),
            partial = win.get_texts().partial,
        }
    end
    return texts_cache
end

-- Selling ---------------------------------------------------------------------------------------------------------

-- An item type's name, icon and categories for the Sell list (sell.new_read's describe). The icon is a Manifest row's
-- (manifest.lua's prefab_display): the inventory icon, else the sprite; nil when it cannot be read, and the row then
-- shows none.
local function sell_describe(item, pid)
    local prefab = item.Prefab
    local name = shared.localized_value(prefab.Name)
    if name == "" then name = pid end
    local ok, categories = pcall(win.manifest.category_set, prefab.Category)
    local ok_icon, icon = pcall(function() return prefab.InventoryIcon or prefab.Sprite end)
    return { name = name, icon = ok_icon and icon or nil, categories = ok and categories or {}, }
end

-- A line's label: its gene variant's, else the quality's short name.
local function variant_label(line)
    if line.label ~= nil then return line.label end
    local v = line.variant
    if type(v) ~= "number" then return tostring(v) end
    local names = win.quality_names()
    return names[v] or (v > 3 and names[3]) or ("Q" .. tostring(v))
end

-- The cart spread over the stores (sell.allocate) for the shown read and the cart, computed again only when either
-- changed.
local function current_alloc()
    if sell_result == nil then return nil end
    if sell_alloc_key == nil or sell_alloc_key[1] ~= sell_version or sell_alloc_key[2] ~= cart_version then
        local counts = {}
        for pid, group in pairs(sell_result.by_pid) do counts[pid] = group.count_by_variant end
        sell_alloc = sell.allocate(sell.clamp_lines(sell_result.order, cart, counts), sell.alloc_stores(sell_result))
        sell_alloc_key = { sell_version, cart_version, }
    end
    return sell_alloc
end

-- An item type a click changed: its row and lines are brought up to date first.
local function touch(pid)
    if pid ~= nil and not sell_touched[pid] then
        sell_touched[pid] = true
        sell_touched[#sell_touched + 1] = pid
    end
end

-- The best price for an item type among the stores that can pay for a copy, and that store's name; priced: some store
-- here buys it at all.
local function best_store(pid)
    local best_price, best_name, priced = nil, nil, false
    local prices = sell_result.prices[pid] or {}
    for _, s in ipairs(sell_result.stores) do
        local price = prices[s.id]
        if price ~= nil then
            priced = true
            if s.balance >= price and (best_price == nil or price > best_price) then best_price, best_name = price, s.name end
        end
    end
    return best_price, best_name, priced
end

local function store_name(id)
    for _, s in ipairs(sell_result.stores) do
        if s.id == id then return s.name end
    end
    return id
end

-- Sets a line's quantity in the cart, kept within 0 and the copies the last read found.
local function set_cart(key, qty)
    local line = sell_result ~= nil and sell_result.lines[key] or nil
    if line == nil then return end
    qty = math.max(0, math.min(line.count, qty))
    if qty == 0 then qty = nil end
    if cart[key] ~= qty then
        cart[key] = qty
        suggest.food_cart[key] = nil
        cart_version = cart_version + 1
        touch(line.pid)
    end
end

-- An item type's quantity in the cart: the sum of its lines.
local function row_qty(group)
    local n = 0
    for _, line in ipairs(group.variants) do n = n + (cart[line.key] or 0) end
    return n
end

-- Sets an item type's quantity as a whole (its row's picker), kept within 0 and the copies the last read found: its
-- lines filled in the store's default sale order, lowest variants first, and emptied the reverse way, keeping what
-- the lines already hold where it fits (core.reconcile_choice, the store screen's own rule for a crate quantity).
local function set_row(pid, qty)
    local group = sell_result ~= nil and sell_result.by_pid[pid] or nil
    if group == nil then return end
    local prev = {}
    for _, line in ipairs(group.variants) do prev[line.variant] = cart[line.key] end
    local choice = core.reconcile_choice(group.count_by_variant, prev, math.max(0, math.min(group.total, qty))) or {}
    local changed = false
    for _, line in ipairs(group.variants) do
        local q = choice[line.variant]
        if q ~= nil and q <= 0 then q = nil end
        if cart[line.key] ~= q then
            cart[line.key] = q
            suggest.food_cart[line.key] = nil
            changed = true
        end
    end
    if changed then
        cart_version = cart_version + 1
        touch(pid)
    end
end

-- A new read's lines may hold fewer copies: the cart is cut to them, and lines gone are dropped.
local function clamp_cart()
    local changed = false
    for key, qty in pairs(cart) do
        local line = sell_result.lines[key]
        local max = line ~= nil and line.count or 0
        if qty > max then
            cart[key] = max > 0 and max or nil
            changed = true
        end
    end
    if changed then cart_version = cart_version + 1 end
end

-- The snapshot for the window's latest complete Manifest count, once a Sell read has finished after it; else nil
-- (no count yet in this open of the window, or no read finished since the count).
function suggest.ready()
    local snap = suggest.snap
    local rows, _, count_seq = win.counted()
    if rows == nil or snap == nil or snap.seq ~= count_seq then return nil end
    return snap
end

-- Takes the snapshot from a Sell read that finished (result, sell.read_step's) when the latest complete Manifest count
-- has none yet: per item type of the read, the copies the store would not sell, max(0, Manifest total - Sell list
-- total). One loop over the read's groups, once per complete count.
function suggest.take_snapshot(result)
    local rows, rows_by_pid, count_seq = win.counted()
    if rows == nil or (suggest.snap ~= nil and suggest.snap.seq == count_seq) then return end
    local extra = {}
    for _, group in ipairs(result.groups) do
        local row = rows_by_pid[group.pid]
        extra[group.pid] = math.max(0, (row ~= nil and row.total or 0) - group.total)
    end
    suggest.snap = { seq = count_seq, extra = extra, }
end

-- The copies of an item type aboard, for Suggest: its copies on the Sell list shown now (sellable) plus those the
-- store would not sell, as the latest complete Manifest count found them (the sub, docked same-team craft and the
-- crew; the snapshot's; a type the snapshot's read did not list had none sellable then, so all its counted copies).
-- So a sale, or copies taken out of a cabinet, lower it with the next read; only the copies outside the Sell list wait
-- for the next count. nil while there is no snapshot (suggest.ready). One lookup: nothing is counted here.
function suggest.aboard(pid, sellable)
    local snap = suggest.ready()
    if snap == nil then return nil end
    local extra = snap.extra[pid]
    if extra == nil then
        local _, rows_by_pid = win.counted()
        local row = rows_by_pid[pid]
        extra = row ~= nil and row.total or 0
    end
    return extra + sellable
end

-- Usable copies aboard for a type with a desired amount: suggest.aboard less the type's empty copies in the same
-- complete Manifest count, never below 0. nil while there is no snapshot.
function suggest.usable(pid, sellable)
    local aboard = suggest.aboard(pid, sellable)
    if aboard == nil then return nil end
    local _, rows_by_pid = win.counted()
    local row = rows_by_pid ~= nil and rows_by_pid[pid] or nil
    return math.max(0, aboard - win.manifest.empty_count(row))
end

-- Suggest: each item type Suggest has a target for (materials.sell_target: a desired amount, a Material type some recipe
-- uses, or a creature drop) gets its suggestion for the shown read (sell.suggest_choice: usable copies beyond a desired
-- amount, or all copies aboard beyond a keep level, capped at sellable; an amount of 0 offers every sellable copy); every other
-- line of the cart stays as the player set it. Only item types whose lines changed are touched. Does nothing while
-- there is no snapshot (suggest.ready; the button is greyed then), and returns false then, else true. Sells nothing.
-- An item type with no target and copies marked for sale (marks on: the read counted them) gets those copies, each
-- line its own (none on a line with no marked copy). A cooking ingredient left alone (SellSuggestFood off) is never
-- offered, marked or not, and what an earlier Suggest put in the cart of it goes, unless changed by hand since.
function suggest.fill_cart()
    local counts = materials.counts()
    if sell_result == nil or counts == nil or suggest.ready() == nil then return false end
    local scale, sell_food = materials.scale(), switch_on(M.SUGGEST_FOOD_SETTING)
    local changed = false
    local food_cart = {}
    for _, group in ipairs(sell_result.groups) do
        local keep, custom, _, why = materials.sell_target(group.pid, scale, sell_food)
        local choice = nil
        if keep ~= nil then
            local aboard = custom and suggest.usable(group.pid, group.total) or suggest.aboard(group.pid, group.total)
            choice = sell.suggest_choice(group.count_by_variant, group.total, keep, aboard, custom)
        elseif why == "food_kept" then
            choice = {}
            for _, line in ipairs(group.variants) do
                if not suggest.food_cart[line.key] then choice[line.variant] = cart[line.key] end
            end
        elseif group.marked ~= nil then
            choice = group.marked
        end
        -- Under a desired amount too: once that is cleared the lines go like any other cooking ingredient's.
        local filled_food = keep ~= nil and materials.DROPS[string.lower(tostring(group.pid))] == "food"
        if choice ~= nil then
            for _, line in ipairs(group.variants) do
                local qty = choice[line.variant]
                if qty ~= nil and qty <= 0 then qty = nil end
                if filled_food and qty ~= nil then food_cart[line.key] = true end
                if cart[line.key] ~= qty then
                    cart[line.key] = qty
                    changed = true
                    touch(group.pid)
                end
            end
        end
    end
    suggest.food_cart = food_cart
    if changed then cart_version = cart_version + 1 end
    return true
end

-- The Suggest button's click on a view's panel (sv): fills the cart (suggest.fill_cart), then narrows the panel's list
-- to the item types in the cart (suggested or put in by hand), with the search and the category cleared so all of them
-- show, from the top; a cart left empty keeps the list as it is and says there is nothing to suggest. While narrowed
-- the button reads Show all: a click brings the whole list back, from the top, the cart kept.
function suggest.click(view, sv)
    if sv.narrow ~= nil then
        sv.narrow = nil
        sv.list.BarScroll = 0
        return
    end
    if not suggest.fill_cart() then return end
    local pids, any = {}, false
    for key in pairs(cart) do
        local line = sell_result.lines[key]
        if line ~= nil then
            pids[line.pid] = true
            any = true
        end
    end
    if not any then
        ui.say(get_texts().sell_suggest_none, M.SELL_MESSAGE_COLOR)
        return
    end
    sv.narrow = { pids = pids, epoch = narrow_epoch, cart = cart_version, }
    view.search.Text = ""
    view.query, view.category = "", nil
    sv.list.BarScroll = 0
end

-- A row name's tooltip while suggestions are shown: for a desired amount, the desired amount and usable copies aboard;
-- else for a material, how many recipes use the type, the copies Suggest keeps, and how many are aboard when there is
-- a snapshot; for a creature drop with no such level, why all are offered or none; nil for a type it never suggests.
-- An item type with no target and copies marked for sale (marked: the read's count, nil when none) says how many,
-- whether or not suggestions are shown; none while the recipes are not read.
function suggest.tip(pid, texts, sellable, marked)
    if materials.counts() == nil then return nil end
    local keep, custom, n, why = materials.sell_target(pid, suggest.key or materials.scale(), suggest.food)
    if custom then
        if not suggest.key then return nil end
        local aboard = suggest.usable(pid, sellable)
        if aboard ~= nil then
            return (fill(texts.sell_suggest_tip_desired, aboard):gsub("%[keep%]", tostring(keep)))
        end
        return (texts.sell_suggest_tip_desired_only:gsub("%[keep%]", tostring(keep)))
    end
    if why == "food_kept" and suggest.key then return texts.sell_suggest_tip_food_kept end
    if keep == nil then
        if marked ~= nil and marked > 0 then return fill(texts.sell_marked_tip, marked) end
        return nil
    end
    if not suggest.key then return nil end
    local tip
    if why == "unused" then
        tip = texts.sell_suggest_tip_unused
    elseif why == "food" then
        tip = texts.sell_suggest_tip_food
    else
        local template = n == 1 and texts.sell_suggest_tip_one or texts.sell_suggest_tip
        tip = fill(template, n):gsub("%[keep%]", tostring(keep))
    end
    local aboard = suggest.aboard(pid, sellable)
    if aboard ~= nil then tip = tip .. " " .. fill(texts.sell_suggest_tip_aboard, aboard) end
    return tip
end

-- The row name's tooltip: the whole name when set_fit cut it, and the suggestion's tip (tip, or nil) under it. Written
-- only when either changed.
function suggest.set_name_tip(entry, name, tip)
    local cut = entry.name_text_cut == true
    local key = tip ~= nil and (tostring(cut) .. "\1" .. name .. "\1" .. tip) or nil
    if entry.name_tip == key then return end
    if tip ~= nil then
        entry.name.ToolTip = make_rich_string(cut and (name .. "\n" .. tip) or tip, false)
        entry.name.CanBeFocused = true
    else
        -- Back to set_fit's own: the whole name when cut, else none.
        entry.name.ToolTip = make_rich_string(cut and name or "", false)
        entry.name.CanBeFocused = cut
    end
    entry.name_tip = key
end

local function say(message)
    ui.say(message, M.SELL_MESSAGE_COLOR)
end

-- Why nothing can be sold while no read is shown (sell_result nil: the sub undocked, the merchant left, the stores
-- changed, a read failed or one is under way): the status's own text when it is not "ok", else the could-not-read
-- text when the last read failed, else the reading text the list shows. A status check that throws is logged once and
-- says selling is not available.
local function say_why_unsold(texts)
    local ok, state = pcall(sell.status, switch_on(M.SELL_MERCHANT_SETTING))
    if not ok then
        log_error_once("Sell.status", state)
        say(texts.sell.unavailable)
    elseif state ~= "ok" then
        say(texts.sell[state] or texts.sell.unavailable)
    elseif sell_read_failed then
        say(texts.sell_read_failed)
    else
        -- Nothing failed: the list is being read again (as the list itself says).
        say(texts.sell_reading)
    end
end

-- The sell mark's Identifier while marks are on (built once, the first time it is needed; one that cannot be built is
-- logged once and nothing is marked), else nil.
local function current_mark()
    if not marks_on then return nil end
    if mark_id == nil then mark_id = win.try("Sell.marks", function() return sell.identifier(M.MARK_TAG) end) or false end
    return mark_id or nil
end

-- Sells sale_cart (sell.sell) and says what was sold; empties: what sold leaves the cart (a sale from Confirm).
-- Nothing at all with the SellingEnabled or SellFromWindow switch off (read now). quote (Confirm's: { count, total } the box named):
-- handed to sell.sell, which sells nothing when the stores as they are at Yes no longer cover every copy quoted or
-- pay less; the tablet then says the offer changed. A sale no longer allowed
-- (sell.status not "ok": the merchant walked away from, the sub no longer docked at the outpost) sells nothing,
-- keeps the cart and says why; the tab shows it at once. So does a sale with no read shown (say_why_unsold). A sale
-- that sells nothing keeps the cart. The list is read again at once. An error is logged once and turns selling off for
-- this load (nothing more is sold); a sale that stopped part way says what sold before the stop (and when the server
-- was not told of it), and those lines leave the cart.
local function do_sell(sale_cart, empties, quote)
    -- Never once the window turned this tab off (it threw): a box or button left on screen sells nothing.
    if not selling_on() or win.is_tab_broken(M.id) then return end
    local texts = get_texts()
    if sell_result == nil then
        say_why_unsold(texts)
        return
    end
    local ok, summary = pcall(sell.sell, sell_result.order, sale_cart, switch_on(M.SELL_MERCHANT_SETTING), quote,
        current_mark())
    sell_read, sell_read_at, sell_checked = nil, nil, nil
    if not ok then
        log_error_once("Sell", summary)
        sell.disable()
        say(texts.sell_failed)
        return
    end
    if summary.state == "offer" then
        say(texts.sell_offer)
        return
    end
    if summary.state ~= "ok" then
        say(texts.sell[summary.state] or texts.sell.unavailable)
        return
    end
    -- What sold leaves the cart (a line the box's quote left out, or copies not sold, stay).
    local function take_sold()
        if not empties then return end
        for key, n in pairs(summary.sold) do
            local left = (cart[key] or 0) - n
            cart[key] = left > 0 and left or nil
        end
        cart_version = cart_version + 1
    end
    if summary.error ~= nil then
        log_error_once("Sell", summary.error)
        sell.disable()
        if summary.count <= 0 then
            say(texts.sell_failed)
            return
        end
        take_sold()
        local template = summary.send_failed and texts.sell_not_sent
            or summary.multiplayer and texts.sell_partial_sent or texts.sell_partial
        say(fill(template, summary.count, format_money(summary.money)))
        return
    end
    if summary.count <= 0 then
        say(texts.sell_nothing)
        return
    end
    take_sold()
    if not empties then cart_version = cart_version + 1 end
    -- The cart sold: Suggest's narrowed view ends. A quick sale keeps it: more of its rows may be sold one by one.
    if empties then narrow_epoch = narrow_epoch + 1 end
    -- In multiplayer the server pays once it accepts the sale.
    local template = summary.multiplayer and texts.sell_sent or texts.sell_done
    say(fill(template, summary.count, format_money(summary.money)))
end

-- Whether two carts hold the same lines and quantities.
local function same_cart(a, b)
    for key, qty in pairs(a) do
        if b[key] ~= qty then return false end
    end
    for key in pairs(b) do
        if a[key] == nil then return false end
    end
    return true
end

-- Confirm: the game's yes/no box (as the store's Sell, Store.cs:2580-2592), naming the count and the total, one open
-- at a time. Yes sells what the box quoted: of each line, the copies the stores could pay for when it opened (a line
-- or part left out is not sold and stays in the cart), only if the stores at Yes offer no less (sell.sell); a cart
-- changed since only closes the box and says so. A box built before cl_reloadlua (init.lua builds the Quartermaster table
-- again, as store.lua checks) only closes and says so: its load's sale is gone.
local function confirm_sale()
    if sell_box ~= nil then
        local open, readable = ui.box_open(sell_box.box)
        if open then return end
        -- Not provably open: closed (Close removes it from the list, GUIMessageBox.cs:710-724) before a new one opens,
        -- so there are never two. One that could not be read and will not close may still be on screen: no second
        -- box then (said once in the console).
        local stale = sell_box.box
        local closed = pcall(function() stale.Close() end)
        if not closed and not readable then
            log_error_once("sell.Confirm", "the open yes/no box could not be read or closed; no second box is opened")
            return
        end
    end
    sell_box = nil
    local alloc = current_alloc()
    if alloc == nil or alloc.count <= 0 then return end
    local texts = get_texts()
    local sale_cart, confirmed = {}, {}
    for key, qty in pairs(cart) do sale_cart[key] = qty end
    for key, line in pairs(alloc.lines) do
        if line.qty > 0 then confirmed[key] = line.qty end
    end
    local quote = { count = alloc.count, total = alloc.total, }
    local box = GUI.MessageBox(make_rich_string(texts.sell_box_header, false),
        make_rich_string(fill(texts.sell_box_text, alloc.count, format_money(alloc.total)), false),
        { make_raw_lstring(texts.yes), make_raw_lstring(texts.no), })
    local pending = { box = box, cart = sale_cart, }
    sell_box = pending
    local function close()
        if sell_box == pending then sell_box = nil end
        pcall(function() box.Close() end)
    end
    -- No's, for Escape too (on_escape).
    pending.close = close
    ui.box_button(box, 1).OnClicked = function()
        close()
        if Quartermaster ~= SBQ or SBQ.sell_tab ~= M then
            say(texts.sell_reloaded)
            return true
        end
        win.try("sell.Yes", function()
            if same_cart(sale_cart, cart) then
                do_sell(confirmed, true, quote)
            else
                say(texts.sell_changed)
            end
        end)
        return true
    end
    ui.box_button(box, 2).OnClicked = function()
        close()
        return true
    end
end

local function quick_sell(key, qty)
    if sell_result == nil then
        do_sell({}, false)
        return
    end
    local line = sell_result.lines[key]
    if line == nil then return end
    do_sell({ [key] = qty or line.count, }, false)
end

-- The quick columns (QUICK_COLUMNS) for a list sv.width pixels wide, worked out once per width: Sell 1 and Sell all as
-- wide as their labels need (ui.button_px); what they take beyond QUICK_COLUMNS' one and every comes from a line's label
-- and store and from a row's name (past its icon) and count, in proportion (and what they need less goes back there),
-- none below 0.
local function quick_columns(sv, texts)
    if sv.quick_cols ~= nil then return sv.quick_cols end
    local q = M.QUICK_COLUMNS
    local px = math.max(sv.width or 1, 1)
    local cols = {}
    for k, v in pairs(q) do cols[k] = v end
    cols.one, cols.every = ui.button_px(texts.sell_one) / px, ui.button_px(texts.sell_everything) / px
    local extra = cols.one + cols.every - q.one - q.every
    local k = math.max(0, q.label + q.store - extra) / (q.label + q.store)
    cols.label, cols.store = q.label * k, q.store * k
    local icon = win.ROW_ICON_SIZE[1]
    local room = q.name - icon + q.count
    k = math.max(0, room - extra) / room
    cols.name, cols.count = icon + (q.name - icon) * k, q.count * k
    sv.quick_cols = cols
    return cols
end

-- The Sell panel (the contract's build), built the first time a view shows the Sell tab: in the body row beside the
-- category buttons, hidden and left out of the row until the window shows it.
local function build_sell_panel(view)
    local texts = get_texts()
    local panel = GUI.LayoutGroup(GUI.RectTransform(Vector2(1.0 - win.CATEGORY_COLUMN_WIDTH, 1.0), view.body.RectTransform),
        false)
    panel.UserData = "qm_sell_panel"
    panel.RelativeSpacing = 0.01
    panel.Stretch = true
    panel.Visible = false
    panel.IgnoreLayoutGroups = true
    local list = ui.list(panel.RectTransform, Vector2(1.0, 0.9), "qm_sell_list")
    local footer = ui.footer(panel.RectTransform, "qm_sell_footer")
    local cart_block = ui.footer_text(footer, M.SELL_CART_WIDTH, "qm_sell_cart")
    -- Beside Clear; shown only with the SellSuggest switch on (sell_render).
    local sv = nil
    local suggest_button = ui.footer_button(footer, M.SELL_SUGGEST_WIDTH, texts.sell_suggest, "qm_sell_suggest",
        "sell.Suggest", function() suggest.click(view, sv) end, win.try)
    suggest_button.Visible = false
    suggest_button.IgnoreLayoutGroups = true
    suggest_button.Enabled = false
    -- Its label changes (Show all): GUIButtonSmall's style puts a label changed after the button is built in capitals
    -- (style.xml's forceuppercase; GUITextBlock.Text, GUITextBlock.cs:136-150), also without the look's font (ui.lua).
    win.try("sell.Suggest label", function()
        suggest_button.ForceUpperCase = LuaUserData.CreateEnumTable("Barotrauma.ForceUpperCase").No
    end)
    local clear = ui.footer_button(footer, 0.2, texts.sell_clear, "qm_sell_clear", "sell.Clear", function()
        if next(cart) ~= nil then
            cart = {}
            cart_version = cart_version + 1
        end
        narrow_epoch = narrow_epoch + 1
    end, win.try)
    local confirm = ui.footer_button(footer, 0.2, texts.sell_confirm, "qm_sell_confirm", "sell.Confirm", confirm_sale,
        win.try)
    footer.Recalculate()
    panel.Recalculate()
    sv = { panel = panel, list = list, footer = footer, cart_block = cart_block, suggest = suggest_button, clear = clear,
        confirm = confirm, entries = {},
        placeholders = {}, layout = nil, layout_full = false, width = nil, quick = nil, walk = nil, refresh = nil,
        need_walk = false, dirty = false, narrow = nil, }
    return sv
end

-- An item type's row: its icon, its name, how many are sellable, and its own picker (less, more, all, none) for the
-- item type as a whole (set_row), its quantity the sum of its lines, and the total of its lines. Not a button: its
-- buttons sit in it, as on a line, lined up with the lines' columns. The icon's width comes out of the name's, so the
-- row's widths still add up to its lines' (0.93, or 1.0 with the quick buttons) and the columns still line up; a row
-- with no icon keeps that width empty.
local function add_sell_head(sv, pid, icon, texts)
    local layout = ui.row(sv.list, sv.width, ui.row_height(), "qm_sell_head:" .. pid)
    local entry = { comp = layout, }
    local cols = sv.quick and quick_columns(sv, texts) or M.COLUMNS
    local icon_size = win.ROW_ICON_SIZE
    if not ui.icon(layout, icon, icon_size, "qm_sell_icon") then ui.block(layout, icon_size[1], "qm_sell_no_icon") end
    entry.name = ui.block(layout, cols.name - icon_size[1], "qm_sell_name", nil, true)
    entry.count = ui.block(layout, cols.count, "qm_sell_count", GUI.Alignment.CenterRight)
    local function row_now()
        local group = sell_result ~= nil and sell_result.by_pid[pid] or nil
        return group ~= nil and row_qty(group) or 0, group
    end
    local picker = ui.picker(layout, "qm_sell_row_", texts.sell_all, texts.sell_none, {
        less = function() set_row(pid, row_now() - 1) end,
        more = function() set_row(pid, row_now() + 1) end,
        all = function()
            local _, group = row_now()
            if group ~= nil then set_row(pid, group.total) end
        end,
        none = function() set_row(pid, 0) end,
    }, win.try)
    entry.less, entry.qty, entry.more, entry.all, entry.none = picker.less, picker.qty, picker.more, picker.all, picker.none
    entry.total = ui.block(layout, 0.1, "qm_sell_row_total", GUI.Alignment.CenterRight)
    -- Under the lines' quick buttons: empty, so the columns line up.
    if sv.quick then ui.block(layout, cols.one + cols.every, nil) end
    layout.Recalculate()
    local char = entry.name.Font.MeasureString(make_raw_lstring("0")).X * entry.name.TextScale
    entry.count_alone = ui.fit_before(entry.name, entry.count, fill(texts.sell_sellable, 120), M.NAME_GAP).width
        < M.NAME_LEAST * char
    return entry
end

-- A variant's line. The buttons act on the line's key, read against the shown read when clicked.
local function add_sell_line(sv, line, texts)
    local key = line.key
    local layout = ui.row(sv.list, sv.width, ui.line_height(), "qm_sell_line:" .. key)
    local entry = { comp = layout, }
    local cols = sv.quick and quick_columns(sv, texts) or M.COLUMNS
    ui.block(layout, cols.indent, nil)
    entry.label = ui.block(layout, cols.label, "qm_sell_label")
    entry.avail = ui.block(layout, cols.avail, "qm_sell_avail", GUI.Alignment.CenterRight)
    entry.price = ui.block(layout, cols.price, "qm_sell_price", GUI.Alignment.CenterRight)
    entry.store = ui.block(layout, cols.store, "qm_sell_store")
    local picker = ui.picker(layout, "qm_sell_", texts.sell_all, texts.sell_none, {
        less = function() set_cart(key, (cart[key] or 0) - 1) end,
        more = function() set_cart(key, (cart[key] or 0) + 1) end,
        all = function()
            local l = sell_result ~= nil and sell_result.lines[key] or nil
            if l ~= nil then set_cart(key, l.count) end
        end,
        none = function() set_cart(key, 0) end,
    }, win.try)
    entry.less, entry.qty, entry.more, entry.all, entry.none = picker.less, picker.qty, picker.more, picker.all, picker.none
    entry.total = ui.block(layout, 0.1, "qm_sell_total", GUI.Alignment.CenterRight)
    if sv.quick then
        entry.one = ui.button(layout, cols.one, texts.sell_one, "qm_sell_one", function() quick_sell(key, 1) end, win.try)
        entry.every = ui.button(layout, cols.every, texts.sell_everything, "qm_sell_every",
            function() quick_sell(key, nil) end, win.try)
    end
    layout.Recalculate()
    entry.label_fit = ui.fit_of(entry.label)
    entry.store_fit = ui.fit_of(entry.store)
    return entry
end

-- A row's texts and buttons: its quantity the sum of its lines, its total theirs (alloc). Nothing is formatted or
-- written when the read, the texts, the quantity and the total are the ones it last showed.
local function update_sell_head(entry, group, texts, alloc)
    local qty, money = row_qty(group), 0
    for _, line in ipairs(group.variants) do
        local share = alloc ~= nil and alloc.lines[line.key] or nil
        if share ~= nil then
            local parts = share.parts
            for i = 1, #parts do money = money + parts[i].qty * parts[i].price end
        end
    end
    if entry.shown_version == sell_version and entry.shown_texts == texts and entry.shown_qty == qty
        and entry.shown_money == money and entry.shown_suggest == suggest.version then
        return
    end
    local words = fill(texts.sell_sellable, group.total)
    local count = entry.count_alone and tostring(group.total) or words
    if entry.count_text ~= count then
        if entry.count_alone then
            entry.count.ToolTip = make_rich_string(words, false)
            entry.count.CanBeFocused = true
        end
        ui.set_number(entry, "count_text", entry.count, count)
        -- The name's room follows the count's width: a name shown is cut again to it, and its tooltip written again.
        entry.name_fit, entry.name_text = ui.fit_before(entry.name, entry.count, count, M.NAME_GAP), nil
        entry.name_tip = false
    end
    ui.set_fit(entry, "name_text", entry.name, entry.name_fit, group.name)
    suggest.set_name_tip(entry, group.name, suggest.tip(group.pid, texts, group.total, group.marked_total))
    local _, _, priced = best_store(group.pid)
    ui.set_number(entry, "qty_text", entry.qty, tostring(qty))
    ui.set_number(entry, "total_text", entry.total, format_money(money), 10)
    ui.set_enabled(entry, "less_on", entry.less, qty > 0)
    ui.set_enabled(entry, "none_on", entry.none, qty > 0)
    ui.set_enabled(entry, "more_on", entry.more, priced and qty < group.total)
    ui.set_enabled(entry, "all_on", entry.all, priced and qty < group.total)
    entry.shown_version, entry.shown_texts, entry.shown_qty, entry.shown_money = sell_version, texts, qty, money
    entry.shown_suggest = suggest.version
end

-- Whether two shares of a line (alloc.lines[key], or nil) give it the same texts: the same quantity, left out and
-- parts (store, quantity, price). allocate's shares are never changed once made.
local function same_share(a, b)
    if a == b then return true end
    if a == nil or b == nil or a.qty ~= b.qty or a.short ~= b.short then return false end
    local pa, pb = a.parts, b.parts
    local n = #pa
    if n ~= #pb then return false end
    for i = 1, n do
        local x, y = pa[i], pb[i]
        if x.store ~= y.store or x.qty ~= y.qty or x.price ~= y.price then return false end
    end
    return true
end

-- A line's texts and buttons for the cart and its allocation over the stores (alloc). Nothing is formatted or written
-- when the read, the texts, the line's quantity in the cart and its share are the ones it last showed.
local function update_sell_line(entry, line, texts, alloc)
    local qty = cart[line.key] or 0
    local share = alloc ~= nil and alloc.lines[line.key] or nil
    if entry.shown_version == sell_version and entry.shown_texts == texts and entry.shown_qty == qty
        and same_share(entry.shown_share, share) then
        return
    end
    ui.set_fit(entry, "label_text", entry.label, entry.label_fit, variant_label(line))
    ui.set_number(entry, "avail_text", entry.avail, tostring(line.count))
    local price, store_text
    local total = 0
    local priced = true
    if share ~= nil and share.qty > 0 then
        local names = {}
        for i, part in ipairs(share.parts) do
            names[i] = store_name(part.store)
            total = total + part.qty * part.price
        end
        price = share.parts[1].price
        store_text = table.concat(names, " + ")
    else
        price, store_text, priced = best_store(line.pid)
        if not priced then
            store_text = texts.sell_no_price
        elseif price == nil then
            store_text = texts.sell_no_cash
        end
        -- In the cart but nothing of it allocated: the left-out mark says why.
        if share ~= nil and share.short > 0 and priced then store_text = nil end
    end
    if share ~= nil and share.short > 0 then
        local mark = fill(texts.sell_left_out, share.short)
        store_text = store_text ~= nil and (store_text .. "; " .. mark) or mark
    end
    ui.set_number(entry, "price_text", entry.price, price ~= nil and format_money(price) or "-")
    ui.set_fit(entry, "store_text", entry.store, entry.store_fit, store_text)
    ui.set_number(entry, "qty_text", entry.qty, tostring(qty))
    ui.set_number(entry, "total_text", entry.total, format_money(total), 10)
    ui.set_enabled(entry, "less_on", entry.less, qty > 0)
    ui.set_enabled(entry, "none_on", entry.none, qty > 0)
    ui.set_enabled(entry, "more_on", entry.more, priced and qty < line.count)
    ui.set_enabled(entry, "all_on", entry.all, priced and qty < line.count)
    if entry.one ~= nil then
        ui.set_enabled(entry, "one_on", entry.one, price ~= nil)
        ui.set_enabled(entry, "every_on", entry.every, price ~= nil)
    end
    entry.shown_version, entry.shown_texts, entry.shown_qty, entry.shown_share = sell_version, texts, qty, share
end

-- Whether the frame may build one more row or line: the first of the frame always, then while fewer than
-- ROWS_PER_FRAME are built and the frame's budget (deadline, on win.clock) has not passed.
local function may_build(walk, deadline)
    return ui.may_build(walk, deadline, win.clock, win.ROWS_PER_FRAME)
end

-- Walks one item type for sell_render: builds its row and lines (within the frame's build budget, may_build, else
-- false and it is walked again next frame) and brings them up to date.
local function walk_sell_group(sv, walk, group, texts, alloc, deadline)
    local head_key = "h\1" .. group.pid
    local head = sv.entries[head_key]
    if head == nil then
        if not may_build(walk, deadline) then return false end
        head = add_sell_head(sv, group.pid, group.icon, texts)
        sv.entries[head_key] = head
        walk.built = walk.built + 1
    end
    for _, line in ipairs(group.variants) do
        if sv.entries[line.key] == nil then
            if not may_build(walk, deadline) then return false end
            sv.entries[line.key] = add_sell_line(sv, line, texts)
            walk.built = walk.built + 1
        end
    end
    update_sell_head(head, group, texts, alloc)
    local n = walk.n + 1
    walk.placed[n], walk.keys[n] = head.comp, head_key
    for _, line in ipairs(group.variants) do
        local entry = sv.entries[line.key]
        update_sell_line(entry, line, texts, alloc)
        n = n + 1
        walk.placed[n], walk.keys[n] = entry.comp, line.key
    end
    walk.n = n
    return true
end

-- Brings an item type's row and lines already built up to date with the cart (none is built or placed).
local function refresh_sell_group(sv, group, texts, alloc)
    local head = sv.entries["h\1" .. group.pid]
    if head ~= nil then update_sell_head(head, group, texts, alloc) end
    for _, line in ipairs(group.variants) do
        local entry = sv.entries[line.key]
        if entry ~= nil then update_sell_line(entry, line, texts, alloc) end
    end
end

-- One frame of bringing the rows' texts up to date after the cart changed (sv.refresh: { touched (pids, clicked
-- first), ti, next, done = { [pid] = true } }): the item types a click changed first, then every other in the list's
-- order, until the frame's budget (deadline) has passed, after one item type at least. Returns whether it is done.
local function step_sell_refresh(sv, texts, alloc, deadline)
    local r = sv.refresh
    local groups = sell_result ~= nil and sell_result.groups or {}
    local by_pid = sell_result ~= nil and sell_result.by_pid or {}
    local did = false
    while r.ti <= #r.touched do
        if did and win.clock() >= deadline then return false end
        local pid = r.touched[r.ti]
        r.ti = r.ti + 1
        local group = by_pid[pid]
        if group ~= nil and not r.done[pid] then
            r.done[pid] = true
            refresh_sell_group(sv, group, texts, alloc)
            did = true
        end
    end
    while r.next <= #groups do
        if did and win.clock() >= deadline then return false end
        local group = groups[r.next]
        r.next = r.next + 1
        if not r.done[group.pid] then
            refresh_sell_group(sv, group, texts, alloc)
            did = true
        end
    end
    return true
end

-- Brings the Sell list up to date with the last read, the cart, the search text and the category, as render does for
-- the Manifest; and the footer with the cart's count and total. The footer is brought up to date in the first frame
-- after a change. A new read, search or category starts a walk over the list that builds and places the rows; a cart
-- change alone keeps the list as placed and only brings the texts up to date (step_sell_refresh), the item types
-- clicked first. Both are spread over frames by the frame's budget (M.SELL_FRAME_BUDGET of win.clock, one row or item
-- type at least), and the panel's dirty stays true until both are done. The Suggest button is shown with suggest_on, live
-- once the recipe scan is done and a Sell read has finished after the window's latest complete Manifest count
-- (suggest.ready); suggestions shown or hidden, a new keep scale, a changed desired amount or a new snapshot bring every
-- row's texts up to date.
local function sell_render(view, sv, quick, suggest_on)
    local texts = get_texts()
    local deadline = win.clock() + M.SELL_FRAME_BUDGET
    local width = sv.list.Content.Rect.Width
    if width <= 0 then width = math.floor(view.frame.Rect.Width * 0.8) end
    if sv.width ~= width or sv.quick ~= quick then
        -- Sized in pixels, and the quick buttons are columns of the lines: built again.
        sv.width, sv.quick, sv.quick_cols = width, quick, nil
        sv.entries, sv.placeholders, sv.note = {}, {}, nil
        sv.layout, sv.layout_full, sv.walk, sv.refresh, sv.shown_version = nil, false, nil, nil, nil
    end
    -- Suggest's narrowed view ends with narrow_epoch, the SellSuggest switch off, or a frame this panel was not shown
    -- (its tab or its window left); while it lasts, a cart change adds the cart's item types to it (one added while
    -- searching stays once the search is cleared; one added from another window is shown at once). A loop over the
    -- cart, only when the cart changed. A view none of whose item types is left to sell after a new read ends too.
    local narrow = sv.narrow
    if narrow ~= nil and (narrow.epoch ~= narrow_epoch or not suggest_on or sv.shown_frame ~= frame_no - 1) then
        sv.narrow, narrow = nil, nil
    end
    sv.shown_frame = frame_no
    if narrow ~= nil and sell_result ~= nil and (narrow.cart ~= cart_version or narrow.result ~= sell_version) then
        for key in pairs(cart) do
            local line = sell_result.lines[key]
            if line ~= nil and not narrow.pids[line.pid] then
                narrow.pids[line.pid] = true
                sv.shown_narrow = nil -- walked again, so the new type's row shows
            end
        end
        narrow.cart, narrow.result = cart_version, sell_version
        local left = false
        for pid in pairs(narrow.pids) do
            if sell_result.by_pid[pid] ~= nil then
                left = true
                break
            end
        end
        if not left then sv.narrow, narrow = nil, nil end
    end
    local alloc = current_alloc()
    if sv.footer_version ~= sell_version or sv.footer_cart ~= cart_version then
        local count, money = alloc ~= nil and alloc.count or 0, alloc ~= nil and alloc.total or 0
        ui.set_number(sv, "cart_text", sv.cart_block, fill(texts.sell_cart, count, format_money(money)),
            20, true)
        ui.set_enabled(sv, "confirm_on", sv.confirm, count > 0)
        ui.set_enabled(sv, "clear_on", sv.clear, next(cart) ~= nil)
        sv.footer_version, sv.footer_cart = sell_version, cart_version
    end
    -- Greyed ("waiting") also while there is no snapshot for the latest Manifest count (suggest.ready): Suggest counts
    -- every copy aboard.
    local suggest_shown = "off"
    if narrow ~= nil then
        suggest_shown = "narrow"
    elseif suggest_on then
        local state = materials.state()
        suggest_shown = state == "failed" and "failed" or state ~= "done" and "working"
            or sell_result ~= nil and suggest.ready() ~= nil and "on" or "waiting"
    end
    if sv.suggest_shown ~= suggest_shown then
        local visible = suggest_shown ~= "off"
        if sv.suggest.Visible ~= visible then
            sv.suggest.Visible = visible
            sv.suggest.IgnoreLayoutGroups = not visible
            local cart_width = visible and M.SELL_CART_WIDTH - M.SELL_SUGGEST_WIDTH or M.SELL_CART_WIDTH
            sv.cart_block.RectTransform.RelativeSize = Vector2(cart_width, 1.0)
            sv.footer.Recalculate()
            ui.fit_scale(sv, "cart_text", sv.cart_block, sv.cart_text or "", 20, true)
        end
        -- Narrowed, it reads Show all and is never greyed.
        if (sv.suggest_shown == "narrow") ~= (suggest_shown == "narrow") then
            sv.suggest.Text = make_raw_lstring(suggest_shown == "narrow" and texts.sell_show_all or texts.sell_suggest)
        end
        sv.suggest.Enabled = suggest_shown == "on" or suggest_shown == "narrow"
        local tip = texts.sell_suggest_tooltip
        if suggest_shown == "narrow" then
            tip = texts.sell_show_all_tooltip
        elseif suggest_shown == "failed" then
            tip = texts.sell_suggest_failed
        elseif suggest_shown == "working" then
            tip = texts.sell_suggest_working
        end
        sv.suggest.ToolTip = make_rich_string(tip, false)
        sv.suggest_shown = suggest_shown
    end
    if sv.shown_suggest ~= suggest.version then
        sv.shown_suggest = suggest.version
        if sv.refresh == nil then sv.refresh = { touched = {}, ti = 1, next = 1, done = {}, } end
        sv.dirty = true
    end
    if sv.shown_version ~= sell_version or sv.shown_query ~= view.query or sv.shown_category ~= view.category
        or sv.shown_narrow ~= (narrow or false) then
        -- Narrowed or widened only (Suggest's click, or Show all): the rows the click changed are still brought up to
        -- date first, then the list is walked again.
        local touched_first = sv.shown_version == sell_version and sv.shown_query == view.query
            and sv.shown_category == view.category and sv.shown_cart ~= cart_version
        sv.shown_version, sv.shown_query, sv.shown_category, sv.shown_cart = sell_version, view.query, view.category,
            cart_version
        sv.shown_narrow = narrow or false
        sv.walk, sv.refresh, sv.need_walk = nil, nil, true
        if touched_first then sv.refresh = { touched = sell_touched, ti = 1, next = 1, done = {}, } end
        sell_touched = {}
    elseif sv.shown_cart ~= cart_version then
        sv.shown_cart = cart_version
        sv.refresh = { touched = sell_touched, ti = 1, next = 1, done = {}, }
        sell_touched = {}
        sv.dirty = true
    elseif not sv.dirty then
        return
    end
    if sv.refresh ~= nil and step_sell_refresh(sv, texts, alloc, deadline) then sv.refresh = nil end
    local walk = sv.walk
    if walk == nil and sv.need_walk then
        walk = { next = 1, shown = 0, placed = {}, keys = {}, n = 0, q = win.manifest.query_key(view.query),
            cat = view.category, }
        -- Narrowed, an empty search shows only the view's item types; a search covers the whole list.
        if narrow ~= nil and walk.q == "" then walk.narrow = narrow.pids end
        sv.walk = walk
        sv.dirty = true
        win.update_category_buttons(view)
    end
    if walk ~= nil then
        walk.built = 0
        local groups = sell_result ~= nil and sell_result.groups or {}
        local walked = 0
        while walk.next <= #groups do
            if walked >= win.WALK_PER_FRAME then break end
            if walked > 0 and win.clock() >= deadline then break end
            walked = walked + 1
            local group = groups[walk.next]
            if (walk.narrow == nil or walk.narrow[group.pid]) and win.manifest.matches_key(group, walk.q)
                and win.manifest.matches_category(group, walk.cat) then
                if not walk_sell_group(sv, walk, group, texts, alloc, deadline) then break end
                walk.shown = walk.shown + 1
            end
            walk.next = walk.next + 1
        end
        if walk.next <= #groups then
            if not sv.layout_full and walk.n > (walk.applied or 0) then ui.append_layout(sv, walk) end
            sv.dirty = true
            return
        end
        local placed, keys = walk.placed, walk.keys
        -- Items that could not be read: the note above the rows, and never "nothing can be sold".
        local skipped = sell_result ~= nil and sell_result.skipped or 0
        if skipped > 0 then
            table.insert(placed, 1, ui.note(sv, fill(texts.partial, skipped), width))
            table.insert(keys, 1, "\3qm_partial")
        elseif walk.applied ~= nil and walk.shown > 0 then
            -- The rows shown as they came (append_layout) are the list: only the last frame's added, no new layout.
            ui.append_layout(sv, walk)
            sv.layout = table.concat(keys, "\n")
        end
        if walk.shown == 0 and skipped == 0 then
            local tag, message = "qm_sell_empty", texts.sell_empty
            if sell_result == nil then
                tag, message = "qm_sell_reading", texts.sell_reading
                if sell_read_failed then tag, message = "qm_sell_read_failed", texts.sell_read_failed end
            end
            placed[#placed + 1] = ui.placeholder(sv, tag, message, width)
            keys[#keys + 1] = "\2" .. tag
        end
        ui.apply_layout(sv, placed, table.concat(keys, "\n"))
        sv.layout_full = walk.shown > 0
        sv.walk, sv.need_walk = nil, false
    end
    sv.dirty = sv.walk ~= nil or sv.refresh ~= nil
end

-- Whether two reads' results show the same: the same lines (keys, labels, counts) in the same order, the same stores
-- (ids, names, cash), the same prices and the same count of items left out. A line's key is its item type and
-- variant, and an item type's name, icon and categories (the rows' other fields) come from its prefab, which never
-- changes within a round; the shown result is dropped at round end and on a reload (reset_sell).
local function same_result(a, b)
    if a.skipped ~= b.skipped or #a.order ~= #b.order or #a.groups ~= #b.groups or #a.stores ~= #b.stores then
        return false
    end
    for i, line in ipairs(a.order) do
        local other = b.order[i]
        if line.key ~= other.key or line.count ~= other.count or line.label ~= other.label or line.marked ~= other.marked then
            return false
        end
    end
    for i, s in ipairs(a.stores) do
        local other = b.stores[i]
        if s.id ~= other.id or s.name ~= other.name or s.balance ~= other.balance then return false end
    end
    for pid, by_store in pairs(a.prices) do
        local other = b.prices[pid]
        if other == nil then return false end
        for id, price in pairs(by_store) do
            if other[id] ~= price then return false end
        end
        for id in pairs(other) do
            if by_store[id] == nil then return false end
        end
    end
    for pid in pairs(b.prices) do
        if a.prices[pid] == nil then return false end
    end
    return true
end

-- A new complete read: shown, the categories with a sellable item type counted, and the cart cut to it. A read that
-- shows the same as the shown one (same_result) changes nothing: no row is rebuilt and no text written.
local function take_sell_result(result)
    sell_read_failed = false
    if sell_result ~= nil and same_result(sell_result, result) then return end
    sell_result = result
    sell_version = sell_version + 1
    sell_categories = {}
    for _, group in ipairs(result.groups) do
        for flag in pairs(group.categories) do sell_categories[flag] = (sell_categories[flag] or 0) + 1 end
    end
    clamp_cart()
end

local function reset_sell()
    sell_state, sell_ctx, sell_checked, sell_docked = "off", nil, nil, false
    sell_read, sell_result, sell_read_at = nil, nil, nil
    sell_read_failed, sell_list_time, sell_left = false, 0, false
    sell_version = sell_version + 1
    cart, cart_version = {}, cart_version + 1
    sell_alloc, sell_alloc_key = nil, nil
    sell_categories = {}
    sell_where = nil
    sell_box = nil
    narrow_epoch = narrow_epoch + 1
end

-- Whether a sale may be made now (sell.status), checked at most every SELL_STATUS_INTERVAL while a window is open and
-- the SellFromWindow switch is on. Where the sale would go changing (another location, or another merchant's store)
-- drops the read shown, so a price or a store is never shown for stores the sale would not reach. A check that throws
-- is logged once and turns selling off for this load.
local function step_sell_status(now)
    if sell_checked ~= nil and now - sell_checked < M.SELL_STATUS_INTERVAL then return end
    sell_checked = now
    local ok, state, ctx = pcall(sell.status, switch_on(M.SELL_MERCHANT_SETTING))
    if not ok then
        log_error_once("Sell.status", state)
        sell.disable()
        state, ctx = "unavailable", nil
    end
    local where = nil
    if ctx ~= nil then
        local ids = {}
        for _, info in ipairs(ctx.stores) do ids[#ids + 1] = tostring(info.Identifier) end
        -- The stores it may sell to (another location comes with a new round, which resets all this: M.round_end).
        where = table.concat(ids, "\1")
    end
    if where ~= sell_where then
        sell_where = where
        sell_read, sell_result, sell_read_at = nil, nil, nil
        sell_version = sell_version + 1
    end
    sell_state, sell_ctx = state, ctx
    if state == "outpost" then
        if not outpost_ok then
            sell_docked = nil
        else
            local ok_d, docked = pcall(outpost.is_docked_at_outpost)
            if ok_d then
                sell_docked = docked == true
            else
                log_error_once("Sell.docked", docked)
                sell_docked = nil
            end
        end
    else
        sell_docked = false
    end
end

-- A list call slower than sell.SLOW_LIST, said once per load with the read's numbers.
local function say_slow_list(read)
    if slow_list_said or read.list_time == nil or read.list_time <= sell.SLOW_LIST then return end
    slow_list_said = true
    SBQ.log(string.format("sell: the game's list of sellable items took %.1f ms (%d items); the read took %.1f ms over %d "
        .. "frames; reads now wait %.1f s at least.", read.list_time * 1000, read.count, read.work * 1000, read.frames,
        sell.wait(read.list_time, false)))
end

-- One frame of reading what can be sold, while a window shows the Sell tab: a read starts at once when there is none
-- yet (the window opened, or a sale made), else sell.wait's seconds after the last one ended (longer after a slow list
-- call, shorter when the tab was left and is shown again). It goes on at most
-- sell.ITEMS_PER_FRAME items or sell.PRICES_PER_FRAME prices a frame, and stops once sell.READ_BUDGET of the mod's
-- time (sell.clock) has passed, after one item or price at least (sell.read_step). A read that throws is logged once,
-- the list says it could not be read, and it is tried again after the same wait. Returns whether it read this frame.
local function step_sell_read(now)
    if sell_read == nil then
        if sell_read_at ~= nil and now - sell_read_at < sell.wait(sell_list_time, sell_left) then return end
        sell_left = false
        sell_read = sell.new_read(sell_ctx, sell_describe, current_mark())
        sell_read.frames, sell_read.work = 0, 0
    end
    local read = sell_read
    local started = sell.clock()
    local ok, done = pcall(sell.read_step, read, nil, nil, started + sell.READ_BUDGET)
    read.frames = read.frames + 1
    read.work = read.work + (sell.clock() - started)
    if read.list_time ~= nil then sell_list_time = read.list_time end
    if not ok then
        log_error_once("Sell.read", done)
        sell_read, sell_read_at = nil, now
        if sell_result ~= nil or not sell_read_failed then
            sell_result, sell_read_failed = nil, true
            sell_version = sell_version + 1
        end
        return true
    end
    if done then
        say_slow_list(read)
        take_sell_result(read.result)
        suggest.take_snapshot(read.result)
        sell_read = nil
        sell_read_at = now
    end
    return true
end

-- The tab (tablet.lua's tab contract) -------------------------------------------------------------------------------

function M.label()
    return get_texts().tab_sell
end

function M.menu_label()
    return get_texts().menu_sell
end

function M.strip_label()
    return get_texts().strip_sell
end

-- The tooltip once the window has turned the tab off (it threw).
function M.unavailable()
    return get_texts().sell.unavailable
end

-- Every frame, with a window open or not: an open yes/no box closes as No once selling is switched off
-- (SellingEnabled or SellFromWindow) or turned off (an error); with no window open a read in progress is dropped.
function M.tick(any_open)
    if sell_box ~= nil and (not selling_on() or not sell.is_available()) then sell_box.close() end
    if not any_open then sell_read = nil end
end

-- A window opens (none was): the texts and what can be sold are read again (the cart is kept, cut to the new read).
function M.on_open()
    texts_cache = nil
    sell_result, sell_read_at, sell_checked = nil, nil, nil
    sell_version = sell_version + 1
end

M.is_on = selling_on

-- Once a frame while a window is open: the switches read, and whether a sale may be made now (step_sell_status, at
-- most every SELL_STATUS_INTERVAL). Hidden while selling is off; greyed with why when no sale may be made now.
function M.state(now)
    frame_no = frame_no + 1
    frame_on = selling_on()
    if frame_on then
        step_sell_status(now)
    elseif sell_state ~= "off" then
        -- Off: checked again as soon as it is back on, so the tab comes back at once.
        sell_state, sell_ctx, sell_read, sell_checked, sell_docked = "off", nil, nil, nil, false
    end
    frame_suggest = frame_on and switch_on(M.SUGGEST_SETTING)
    frame_quick = frame_on and switch_on(M.QUICK_SELL_SETTING)
    local texts = get_texts()
    local tip = texts.sell[sell_state] or texts.sell.unavailable
    if sell_state == "off" then return "hidden", tip end
    local note
    if sell_state == "outpost" then
        if sell_docked == nil then
            note = texts.sell_note.unavailable
        else
            note = sell_docked and texts.sell_note.no_store or texts.sell_note.outpost
        end
    else
        note = texts.sell_note[sell_state] or texts.sell_note.unavailable
    end
    return sell_state == "ok" and "ok" or "greyed", tip, note
end

-- Suggest needs a complete Manifest count: with its switch on, the window finishes a count in flight while it has
-- none yet before the Sell tab reads.
function M.wants_count()
    return frame_suggest
end

-- Called as the tab contract says (tablet.lua): with shown true on each frame this tab is the one that reads (a window
-- shows it to read and it is its turn), then once with shown false, the first frame no window shows it to read. Reads
-- what can be sold (step_sell_read); the recipes are read once per load, from the first frame the tab is shown with the
-- SellSuggest switch on, in frames that read nothing to sell (never both in one frame). Not shown: a read in progress is
-- dropped. On every call (only then) a new keep scale, SellSuggestFood switched, a changed desired amount, a new snapshot
-- while suggestions are shown, or the recipes read (the marked tooltips need them) bumps suggest.version (the tooltips
-- are written again).
function M.read(now, shown)
    local read_frame = false
    if shown then read_frame = step_sell_read(now) == true else sell_read, sell_left = nil, true end
    if shown and frame_suggest and not read_frame then materials.step("Sell.suggest") end
    local scale = frame_suggest and materials.state() == "done" and materials.scale() or false
    local snap = suggest.ready() or false
    local counted = materials.state() == "done"
    local prefs_key = materials.amounts_key()
    local food = switch_on(M.SUGGEST_FOOD_SETTING)
    if scale ~= suggest.key or food ~= suggest.food or (scale and suggest.shown_snap ~= snap) or counted ~= suggest.counted
        or prefs_key ~= suggest.prefs_key then
        suggest.key = scale
        suggest.food = food
        suggest.shown_snap = snap
        suggest.counted = counted
        suggest.prefs_key = prefs_key
        suggest.version = suggest.version + 1
    end
end

function M.build(view)
    return build_sell_panel(view)
end

-- One frame of the Sell list (sell_render); returns whether its redraw is left to finish.
function M.render(view, sv)
    sell_render(view, sv, frame_quick, frame_suggest)
    return sv.dirty
end

-- The category buttons on this tab: the item types of the shown read with the category; in a view whose list Suggest
-- narrowed, only those it shows.
function M.count(flag, view)
    if sell_result == nil then return 0 end
    local sv = view ~= nil and view[M.id] or nil
    local narrow = sv ~= nil and sv.narrow or nil
    if narrow == nil then return sell_categories[flag] or 0 end
    local n = 0
    for pid in pairs(narrow.pids) do
        local group = sell_result.by_pid[pid]
        if group ~= nil and group.categories[flag] then n = n + 1 end
    end
    return n
end

-- Round end: the tab forgets this round's read and cart.
function M.round_end()
    reset_sell()
end

-- Escape, or the window turning the tab off: an open yes/no box closes as No. Returns whether one was open.
function M.close_box()
    if sell_box ~= nil and ui.box_open(sell_box.box) then
        sell_box.close()
        return true
    end
    return false
end

-- The Sell tab's state for tests and the console: { state (sell.status's, "off" with selling off), result (the last
-- complete read), cart ({ [line key] = qty }), reading (a read is in progress), suggest (the recipe scan's state),
-- suggest_counts ({ [lower-case pid] = N } once it is done) }.
function M.get_sell()
    return { state = sell_state, result = sell_result, cart = cart, reading = sell_read ~= nil, suggest = materials.state(),
        suggest_counts = (materials.counts()), }
end

-- Marks for sale (M.MARK_TAG) counted by the Sell read and followed by Suggest, on or off (off by default, and off again
-- on install). A change drops the read in progress and reads again at once; the list shown stays until the new read.
function M.use_marks(on)
    on = on == true
    if on == marks_on then return end
    marks_on = on
    sell_read, sell_read_at = nil, nil
end

-- window: the window's module (tablet.lua), loaded and installed. Resets the tab, reaches the sale's types, statics
-- and enums (a failure is logged once and greys the tab), finds the switches and adds the tab to the window.
function M.install(window)
    win, ui = window, window.ui
    texts_cache = nil
    frame_on, frame_quick, frame_suggest = false, false, false
    marks_on, mark_id = false, nil
    reset_sell()
    slow_list_said = false
    suggest.key, suggest.version, suggest.counted, suggest.prefs_key = false, 0, false, false
    suggest.food, suggest.food_cart = false, {}
    materials.install(win)
    sell.install(win.try)
    outpost_ok = win.try("Sell.outpost", outpost.install) == true
    switches = win.find_switches(M.SWITCHES, M.SWITCH_DEFAULTS)
    return win.add_tab(M)
end

return M
