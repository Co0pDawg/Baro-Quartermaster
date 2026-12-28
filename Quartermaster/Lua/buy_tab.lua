-- Quartermaster Buy tab: a tab module of the window (tablet.lua's tab contract) that buys from every store at the docked
-- outpost without the store screen (buy.lua: the planning, the reads and the purchase). The Manifest's frame with its
-- search box and category buttons, the list replaced by the Buy panel: one row per item type the stores sell (what the
-- store screen would list, buy.read_step), with its icon and name, how many are left in all and the lowest price, a
-- quantity picker (less, more, all, none) that takes the cheapest store first, and the row's total; under it one line
-- per store selling it, cheapest first, each with its own picker (a type one store sells has its store on the row and
-- no line). A store whose reputation is not met has its line greyed with why. A footer with the cart's count and total,
-- the player's money (or what is short), Suggest, Clear and Buy. Suggest (BuySuggest, on by default) counts what is
-- aboard afresh (window.request_count), then fills the cart with the item types below the player's desired amount and the
-- common crafting materials below their recommended level (materials.lua's target, shared with the Sell tab's Suggest)
-- within BuySuggestSpend percent of the player's money, and shows only the types below their target, the cart's other
-- types, and the ones to fill that no store here sells. With ManifestPins on ("Pin buttons on the list", shared with
-- the Manifest), item types pinned on the Manifest come first on the Buy list (each part in the read's name-then-pid
-- order, derived in buy_render without changing buy_result.groups or adding a control to Buy rows; pinned types no
-- store here sells get no row). The list is built and brought up to date as the Sell list is:
-- rows built once and kept, at most the window's ROWS_PER_FRAME built and WALK_PER_FRAME item types walked a frame and
-- BUY_FRAME_BUDGET of work done, only changed texts written. BuyingEnabled (off by default) is the master switch, read
-- live; nothing here needs selling or the store feature. The aboard column (BuyOwnedColumn, on by default), after the
-- name, shows how many of the type are aboard as the Manifest counts them (the window's last complete count,
-- window.counted: its total, empty copies included) as a number alone ("12", its tooltip "12 aboard"), and for a type with
-- a desired amount of the player's own (DesiredAmountsEnabled on) what counts toward it, as the Manifest's total column
-- does ("8/10", orange while short: item_prefs.have_text, the one rule they share). The same switch gives the list a
-- header row (build_header) that names the columns, so the prices and the totals show their numbers without " mk". Goods
-- bought for a later round are not aboard until they arrive. The
-- Manifest counts only while it is shown, so the tab asks for a count itself (window.request_count, never over one
-- still counting) once a store read has ended after the panel is shown, and after a purchase that put goods aboard at
-- once. Loaded by Lua/Autorun/init.lua from the module list (modules.lua) once the window has loaded; its install adds
-- the tab to the window. Client-side only.
-- luacheck: read globals Quartermaster GUI Vector2 LuaUserData ConfigService SettingBase SettingRangeBase SettingList

local SBQ = Quartermaster
local shared = SBQ.shared
local buy = dofile(SBQ.Path .. "/Lua/buy.lua")
local materials = dofile(SBQ.Path .. "/Lua/materials.lua")
local outpost = dofile(SBQ.Path .. "/Lua/outpost.lua")

local M = {}
M.buy = buy
M.materials = materials

-- The tab's id (its buttons' UserData "qm_tab:buy", the window's view.tab, its panel at view.buy) and the name its
-- errors are logged under ("Buy.render", ...).
M.id = "buy"
M.name = "Buy"
M.menu_order = 2
-- The Buy list's work one frame does at most (seconds of the window's clock), after one row at least.
M.BUY_FRAME_BUDGET = 0.003
-- The time one frame of Suggest's fill may take (seconds of buy.clock), after one copy at least.
M.BUY_SUGGEST_BUDGET = 0.003
-- The footer's shares: the cart text and Clear and Buy, as before Suggest while it is hidden; shown, Suggest takes
-- BUY_SUGGEST_WIDTH and the others give it room (Clear and Buy as wide as their labels need at 1280x720 and more; the
-- cart text cut, its whole text as its tooltip, when it does not fit).
M.BUY_CART_WIDTH = 0.56
M.BUY_BUTTON_WIDTH = 0.2
M.BUY_SUGGEST_WIDTH = 0.15
M.BUY_SUGGEST_CART_WIDTH = 0.53
M.BUY_SUGGEST_BUTTON_WIDTH = 0.13
-- The switches (Config/Settings.xml), read while the game runs. BuyingEnabled is buying's master switch (off by
-- default; one not found counts as off), BuyNeedsMerchant as SellNeedsMerchant is for selling (off by default).
M.BUYING_SETTING = "BuyingEnabled"
M.BUY_MERCHANT_SETTING = "BuyNeedsMerchant"
-- BuySuggest (on by default; one not found counts as on) shows the Suggest button.
M.SUGGEST_SETTING = "BuySuggest"
-- BuyOwnedColumn (on by default; one not found counts as on) shows the aboard column on each row, and the header row
-- that names the columns above the list.
M.OWNED_SETTING = "BuyOwnedColumn"
-- ManifestPins (the Manifest's own switch, on by default; one not found counts as on): when on, item types pinned on
-- the Manifest also come first on the Buy list (no star button is added to Buy rows).
M.PINS_SETTING = "ManifestPins"
M.SWITCHES = { M.BUYING_SETTING, M.BUY_MERCHANT_SETTING, M.SUGGEST_SETTING, M.OWNED_SETTING, M.PINS_SETTING, }
M.SWITCH_DEFAULTS = { [M.BUYING_SETTING] = false, [M.BUY_MERCHANT_SETTING] = false, }
-- The share of the player's money Suggest may spend (a range setting, percent, 10 to 100), read live; SPEND_DEFAULT when
-- not found, unreadable or not a number (said once in the console).
M.SPEND_SETTING = "BuySuggestSpend"
M.SPEND_DEFAULT, M.SPEND_MIN, M.SPEND_MAX = 50, 10, 100
-- Where bought goods go (buy.DELIVERY_MODES: Cargo, Departure, Me), a list setting; Cargo when not found.
M.DELIVERY_SETTING = "BuyDelivery"
-- Seconds between checks whether a purchase may be made now (buy.status) and of the player's money, while a window is
-- open and buying is on.
M.BUY_STATUS_INTERVAL = 0.5
-- The pickers' buttons are GUIButtonSmall, with 10 pixels of padding each side (Content/UI/style.xml:334-346): each is
-- as wide as its label needs at the game's font (GUIStyle.Font: the style names none, ui.button_px), BUY_GAP pixels from
-- its neighbours. Their labels are set when they are built, so they keep their case (GUIButton.cs:271-302 builds the
-- text with no style; only a Text set later takes the style's forceuppercase); the widths are measured in capitals,
-- which is generous. The quantity is BUY_QTY_WIDTH of a row; the name column takes what the others leave, BUY_NAME_MIN
-- at least.
M.BUY_BUTTON_PAD = 10
M.BUY_GAP = 6
M.BUY_QTY_WIDTH = 0.05
M.BUY_NAME_MIN = 0.08
-- The panel's heights, as shares of it before its layout group stretches them to fill it: the list and the footer (ui.footer's
-- 0.08) as they were before the header row. With BuyOwnedColumn on, the header row takes BUY_HEAD_SHARE and the list gives
-- up that and the 0.01 gap the header adds, so the footer and the stretch factor stay as they were.
M.BUY_LIST_SHARE = 0.9
M.BUY_FOOTER_SHARE = 0.08
M.BUY_HEAD_SHARE = 0.055
M.BUY_LIST_HEAD_SHARE = 0.835
-- The least pixels between a title that must fit its column and the title before it (the ones beside others).
M.BUY_HEAD_GAP = 6
-- How many frames in a row a header change that fails is tried again (the failure is logged once) before it is left until
-- the width, the switch or the texts change: one that is not gone in a few frames will not go by building eighteen
-- blocks every frame.
M.BUY_HEAD_TRIES = 3
-- The purchase messages' colour: Sell's green.
M.BUY_MESSAGE_COLOR = { 117, 211, 86, 255, }

local make_raw_lstring = shared.make_raw_lstring
local make_rich_string = shared.make_rich_string

-- Module state (reset on install) ---------------------------------------------------------------------------------

local win = nil -- the window (tablet.lua's module), set by install
local ui = nil -- the window's UI helpers (ui.lua)
local switches = {} -- setting name -> ISettingBase<bool>, for the switches found (M.SWITCHES)
local delivery_setting = nil -- the BuyDelivery setting, when found
local texts_cache = nil -- the tab's texts, read again each time a window opens (on_open)
-- Whether a purchase may be made now (buy.status: state, ctx), when that was checked, the player's money then and the
-- delivery the setting gives (buy.delivery: immediate decides the multiplayer cap); the read in progress, the last
-- complete one and when the last read ended; the cart ({ [line key] = qty }), shared by every window.
local buy_state, buy_ctx, buy_checked, buy_docked = "off", nil, nil, false
local outpost_ok = false
local balance, balance_version = 0, 0
local plan = nil -- buy.delivery's, for the setting as last checked
local buy_read, buy_result, buy_read_at = nil, nil, nil
local buy_version = 0 -- bumped with buy_result (and with the delivery's cap)
local buy_read_failed = false -- the last read threw (buy_result is then nil): the list says it could not be read
local cart, cart_version = {}, 0
-- The item types whose rows a click changed since the Buy list last started bringing its texts up to date: theirs
-- first ({ list of pids, [pid] = true }).
local buy_touched = {}
local buy_categories = {} -- { [category flag] = item types of buy_result with it }
local buy_where = nil -- the stores the last status check may buy from
local buy_box = nil -- the open yes/no box ({ box, cart, close }), one at a time
local frame_on = false -- the BuyingEnabled switch as this frame's state check read it
local frame_suggest = false -- BuySuggest (with buying on) as this frame's state check read it
local frame_owned = false -- BuyOwnedColumn (with buying on) as this frame's state check read it
local frame_pins = false -- ManifestPins (with buying on) as this frame's state check read it
local spend_setting = nil -- the BuySuggestSpend setting, when found
-- Reads that ended done and that threw, counted: Suggest waits for one after its count.
local reads_done, reads_failed = 0, 0
-- The aboard column: owned_version changes when what its cells show may have (the window's count was replaced, the
-- desired amounts or their switch changed, or a count asked for failed), owned_rows, owned_amounts and owned_stale are
-- what it was last made for, and owned_data the count's rows, how many items it left out and the desired amounts, read
-- once for the version (owned_cells). owned_ask_reads: a count is asked for (window.request_count) once reads_done has
-- reached it and no read is in progress; nil: none is wanted. owned_request: the request made, until it ends, and
-- owned_asked_seq the count_seq it was made at; owned_failed the count_seq a count that failed left standing: the cells
-- are empty (owned_stale) until a newer count.
local owned_version, owned_rows, owned_amounts, owned_data, owned_ask_reads = 0, nil, nil, nil, nil
local owned_request, owned_asked_seq, owned_failed, owned_stale = nil, nil, nil, false
-- Suggest's narrowed view (a panel's bv.narrow: { pids, info, missing, epoch, cart }): bumping narrow_epoch ends every
-- panel's (Clear, a purchase that bought something, round end). frame_no counts the frames a window is open (M.state),
-- so a panel tells a frame it was not shown (its tab or window left), which ends its view and its count request.
local narrow_epoch, frame_no = 0, 0
-- Pinned-first display order cache (derived from buy_result.groups without mutating it; reset in reset_buy).
-- order_counter only ever grows; it advances when buy_result is replaced (a different read) or the pinned prefix
-- (which types, how many) changes.
local EMPTY_GROUPS = {}
local order_cache = nil -- { result, pins_on, version, groups, count, pinned_n, stamp }
local order_counter = 0
local note_cache = nil -- { seq, pver, rows, texts, n, text }: below-desired note cached per Manifest count and prefs version

-- Helpers ---------------------------------------------------------------------------------------------------------

local function log_error_once(context, err)
    win.log_error_once(context, err)
end

local function switch_on(name)
    return win.read_switch(switches, M.SWITCH_DEFAULTS, name)
end

local function buying_on()
    return switch_on(M.BUYING_SETTING)
end

local function format_money(amount)
    return ui.format_money(amount)
end

local function fill(template, count, money)
    return ui.fill(template, count, money)
end

-- template with [name] filled in by value.
local function fill_tag(template, name, value)
    return (template:gsub("%[" .. name .. "%]", (tostring(value):gsub("%%", "%%%%"))))
end

local function text(tag, fallback)
    return shared.text(win.try, tag, fallback)
end

local function get_texts()
    if texts_cache == nil then
        texts_cache = {
            tab_buy = text("quartermaster.tabbuy", "Buy"),
            menu_buy = text("quartermaster.menubuy", "BUY"),
            strip_buy = text("quartermaster.stripbuy", "BUY"),
            buy = {
                ok = text("quartermaster.buytab", "Buy from this outpost's stores; the goods go where the settings say."),
                unavailable = text("quartermaster.buyunavailable",
                    "Buying from the window is not available. See the console (F3)."),
                campaign = text("quartermaster.buycampaign", "Buying works only in a campaign."),
                outpost = text("quartermaster.buyoutpost",
                    "Buying works only while the sub is docked at a friendly outpost with a store."),
                merchant = text("quartermaster.buymerchant", "Stand next to a merchant to buy."),
                character = text("quartermaster.buycharacter", "You control no character."),
            },
            buy_note = {
                short = text("quartermaster.buynoteshort", "[count] below desired"),
                unavailable = text("quartermaster.buynoteunavailable", "not available"),
                campaign = text("quartermaster.buynotecampaign", "campaign only"),
                outpost = text("quartermaster.buynoteoutpost", "not docked"),
                no_store = text("quartermaster.buynotenostore", "no friendly store here"),
                merchant = text("quartermaster.buynotemerchant", "stand by a merchant"),
                character = text("quartermaster.buynotecharacter", "no character"),
            },
            buy_reading = text("quartermaster.buyreading", "Reading what the stores sell..."),
            buy_read_failed = text("quartermaster.buyreadfailed", "Could not read what the stores sell. See the console (F3)."),
            buy_empty = text("quartermaster.buyempty", "The stores here have nothing for sale."),
            buy_stores = text("quartermaster.buystores", "[count] stores"),
            buy_reputation = text("quartermaster.buyreputation", "Needs [count] reputation with [faction]."),
            buy_reputation_unknown = text("quartermaster.buyreputationunknown", "Your reputation is too low here."),
            buy_all = text("quartermaster.buyall", "All"),
            buy_none = text("quartermaster.buynone", "None"),
            buy_clear = text("quartermaster.buyclear", "Clear"),
            buy_confirm = text("quartermaster.buyconfirm", "Buy"),
            buy_cart = text("quartermaster.buycart", "Cart: [count] items, [money]. You have [balance]."),
            buy_cart_short = text("quartermaster.buycartshort", "Cart: [count] items, [money]. [short] short."),
            buy_box_header = text("quartermaster.buyboxheader", "Buy from the outpost"),
            buy_box_text = text("quartermaster.buyboxtext", "Buy [count] items for [money]?"),
            where = {
                cargo = text("quartermaster.buywherecargo", "They go to the sub's cargo room now."),
                departure = text("quartermaster.buywheredeparture",
                    "They are put in the sub's cargo room when the next round starts."),
                me = text("quartermaster.buywhereme", "They are handed to you now; any that do not fit are put at your feet."),
            },
            why = {
                server = text("quartermaster.buywhyserver",
                    "This server does not allow delivery at once, so they come with the next round."),
                multiplayer = text("quartermaster.buywhymultiplayer",
                    "In multiplayer only the server can make items, so they come with the next round."),
                redirect = text("quartermaster.buywhyredirect",
                    "The cargo room delivery could not be set up (see the console, F3), so they come with the next round."),
            },
            buy_done = text("quartermaster.buydone", "Bought [count] items for [money]."),
            buy_sent = text("quartermaster.buysent", "Purchase sent: [count] items for [money]. The server confirms it."),
            went = {
                cargo = text("quartermaster.buywentcargo", "They are in the sub's cargo room."),
                departure = text("quartermaster.buywentdeparture", "They arrive in the cargo room when the next round starts."),
                me = text("quartermaster.buywentme", "They were handed to you; any that did not fit are at your feet."),
                mixed = text("quartermaster.buywentmixed",
                    "Some are in the cargo room and the rest were handed to you (any that did not fit are at your feet). "
                    .. "See the console (F3)."),
                partial = text("quartermaster.buywentpartial",
                    "The cargo room delivery stopped part way, so some may be missing or were handed to you (any that did "
                    .. "not fit are at your feet). See the console (F3)."),
            },
            buy_nothing = text("quartermaster.buynothing", "Nothing was bought."),
            buy_failed = text("quartermaster.buyfailed", "The purchase stopped. See the console (F3)."),
            buy_partial = text("quartermaster.buypartial",
                "Bought [count] items for [money], then the purchase stopped. See the console (F3)."),
            buy_not_sent = text("quartermaster.buynotsent",
                "Bought [count] items for [money] here, but this could not be sent to the server: it may still take them "
                .. "with your next store action, or drop them. Check your money. See the console (F3)."),
            buy_reloaded = text("quartermaster.buyreloaded", "Quartermaster was reloaded; nothing was bought."),
            buy_changed = text("quartermaster.buychanged", "The cart changed, so nothing was bought. Click Buy again."),
            buy_offer = text("quartermaster.buyoffer", "The offer changed, so nothing was bought. Click Buy again."),
            buy_suggest = text("quartermaster.buysuggest", "Suggest"),
            buy_suggest_tooltip = text("quartermaster.buysuggesttooltip",
                "Fill the cart with the crafting materials below their recommended level and the items below your desired "
                .. "amounts, and show only those. Buys nothing."),
            buy_show_all = text("quartermaster.buyshowall", "Show all"),
            buy_show_all_tooltip = text("quartermaster.buyshowalltooltip",
                "Show everything the stores sell again. The cart is kept."),
            buy_suggest_working = text("quartermaster.buysuggestworking", "Working out which materials the recipes use..."),
            buy_suggest_failed = text("quartermaster.buysuggestfailed", "Could not read the recipes. See the console (F3)."),
            buy_suggest_counting = text("quartermaster.buysuggestcounting", "Counting what is aboard..."),
            buy_suggest_count_failed = text("quartermaster.buysuggestcountfailed",
                "Could not count what is aboard, so nothing was suggested."),
            buy_suggest_none = text("quartermaster.buysuggestnone",
                "Nothing is below its recommended level or desired amount."),
            buy_suggest_met = text("quartermaster.buysuggestmet",
                "Nothing is below its recommended level or desired amount. Items that already have their desired amount "
                .. "were taken out of the cart."),
            buy_suggest_skipped = text("quartermaster.buysuggestskipped", "[count] items aboard could not be counted."),
            buy_suggest_short = text("quartermaster.buysuggestshort",
                "Suggested up to [money] ([percent]% of your money); some are still short."),
            buy_suggest_short_cart = text("quartermaster.buysuggestshortcart",
                "Suggested up to [money], what the rest of the cart leaves; some are still short."),
            buy_suggest_info = text("quartermaster.buysuggestinfo", "[count] aboard, [keep] recommended."),
            buy_suggest_desired = text("quartermaster.buysuggestdesired", "[count] aboard, [keep] desired."),
            buy_owned = text("quartermaster.buyowned", "[count] aboard"),
            -- The header row's titles; a list is the title's forms, longest first (the next one when the first does not fit).
            head = {
                owned = text("quartermaster.buyheadowned", "Aboard"),
                avail = { text("quartermaster.buyheadavail", "Stock"), text("quartermaster.buyheadavailshort", "Left"), },
                price = { text("quartermaster.buyheadprice", "Price mk"), text("quartermaster.buyheadpriceshort", "mk"), },
                store = text("quartermaster.buyheadstore", "Store"),
                total = text("quartermaster.buyheadtotal", "Total mk"),
            },
            buy_not_sold = text("quartermaster.buynotsold", "None to buy here now."),
            yes = text("Yes", "Yes"),
            no = text("No", "No"),
            partial = win.get_texts().partial,
            desired_empty = win.get_texts().desired_empty,
        }
    end
    return texts_cache
end

-- The delivery setting's value (Cargo, Departure or Me), Cargo when the setting is missing, unreadable or another
-- (each said once in the console).
local function delivery_mode()
    if delivery_setting == nil then return buy.DEFAULT_DELIVERY end
    local ok, value = pcall(function() return delivery_setting.Value end)
    if not ok then
        log_error_once("reading " .. M.DELIVERY_SETTING, value)
        return buy.DEFAULT_DELIVERY
    end
    if not buy.DELIVERY_MODES[value] then
        log_error_once("reading " .. M.DELIVERY_SETTING, "the value " .. tostring(value)
            .. " is not Cargo, Departure or Me; Cargo is used")
        return buy.DEFAULT_DELIVERY
    end
    return value
end

-- The share of the player's money Suggest may spend, in percent (BuySuggestSpend, read live, kept within SPEND_MIN and
-- SPEND_MAX); SPEND_DEFAULT when the setting is missing, unreadable or not a number (each said once in the console).
local function spend_percent()
    if spend_setting == nil then return M.SPEND_DEFAULT end
    local ok, value = pcall(function() return spend_setting.Value end)
    if not ok then
        log_error_once("reading " .. M.SPEND_SETTING, value)
        return M.SPEND_DEFAULT
    end
    local n = tonumber(value)
    if n == nil then
        log_error_once("reading " .. M.SPEND_SETTING, "the value " .. tostring(value) .. " is not a number; "
            .. M.SPEND_DEFAULT .. "% is used")
        return M.SPEND_DEFAULT
    end
    return math.max(M.SPEND_MIN, math.min(M.SPEND_MAX, math.floor(n + 0.5)))
end

-- An item type's name, icon and categories for the Buy list (buy.new_read's describe), as a Manifest row's.
local function buy_describe(prefab, pid)
    local name = shared.localized_value(prefab.Name)
    if name == "" then name = pid end
    local ok, categories = pcall(win.manifest.category_set, prefab.Category)
    local ok_icon, icon = pcall(function() return prefab.InventoryIcon or prefab.Sprite end)
    return { name = name, icon = ok_icon and icon or nil, categories = ok and categories or {}, }
end

local function multiplayer()
    return buy_ctx ~= nil and buy_ctx.multiplayer == true
end

-- How many of a line may be in the cart now (buy.line_max, with the delivery as last checked).
local function line_max(line)
    return buy.line_max(line, multiplayer(), plan ~= nil and plan.immediate)
end

-- An item type a click changed: its rows are brought up to date first.
local function touch(pid)
    if pid ~= nil and not buy_touched[pid] then
        buy_touched[pid] = true
        buy_touched[#buy_touched + 1] = pid
    end
end

-- Sets a line's quantity in the cart, kept within 0 and line_max.
local function set_cart(key, qty)
    local line = buy_result ~= nil and buy_result.lines[key] or nil
    if line == nil then return end
    qty = math.max(0, math.min(line_max(line), qty))
    if qty == 0 then qty = nil end
    if cart[key] ~= qty then
        cart[key] = qty
        cart_version = cart_version + 1
        touch(line.pid)
    end
end

-- Sets an item type's quantity as a whole (buy.set_row: the cheapest store first).
local function set_row(pid, qty)
    local group = buy_result ~= nil and buy_result.by_pid[pid] or nil
    if group == nil then return end
    local changed = false
    for key, q in pairs(buy.set_row(group, cart, math.max(0, qty), line_max)) do
        cart[key] = q > 0 and q or nil
        changed = true
    end
    if changed then
        cart_version = cart_version + 1
        touch(pid)
    end
end

-- What an item type's lines may hold in all now.
local function row_max(group)
    local n = 0
    for i = 1, group.n_lines do n = n + line_max(group.lines[i]) end
    return n
end

-- A new read (or a new delivery's cap) may allow fewer: the cart is cut, and lines gone are dropped.
local function clamp_cart()
    local changed = false
    for key, qty in pairs(cart) do
        local line = buy_result ~= nil and buy_result.lines[key] or nil
        local max = line ~= nil and line_max(line) or 0
        if qty > max then
            cart[key] = max > 0 and max or nil
            changed = true
        end
    end
    if changed then cart_version = cart_version + 1 end
end

local function say(message)
    ui.say(message, M.BUY_MESSAGE_COLOR)
end

local suggest_click -- the Suggest button's click (the Suggest section below)

-- A line's reason why it cannot be bought (its store's reputation), nil when it can.
local function rep_text(line, texts)
    local rep = line.rep
    if rep == nil then return nil end
    if rep.need == nil then return texts.buy_reputation_unknown end
    local faction = text("faction." .. rep.faction, rep.faction)
    return fill_tag(fill(texts.buy_reputation, math.floor(rep.need)), "faction", faction)
end

-- The purchase ------------------------------------------------------------------------------------------------------

-- Why nothing can be bought while no read is shown: the status's own text when it is not "ok", else the could-not-read
-- text when the last read failed, else the reading text.
local function say_why_unbought(texts)
    local ok, state = pcall(buy.status, switch_on(M.BUY_MERCHANT_SETTING))
    if not ok then
        log_error_once("Buy.status", state)
        say(texts.buy.unavailable)
    elseif state ~= "ok" then
        say(texts.buy[state] or texts.buy.unavailable)
    elseif buy_read_failed then
        say(texts.buy_read_failed)
    else
        say(texts.buy_reading)
    end
end

-- The message after a purchase that bought something: how many, for how much, and where they went. One whose campaign
-- state could not be sent (multiplayer): what the sends that went through carried and where it goes, then what was not
-- sent, with no word of where: the purchase stays in the client's list, so the next state sent from anywhere may carry
-- it (the server charges then, at its price) or the server's next update drops it (server_MultiPlayerCampaign.cs:
-- 1150-1177; CargoManager.cs:526-537).
local function bought_text(texts, summary, template)
    local where = "departure"
    if summary.delivery ~= nil then where = summary.delivery.where end
    if where == "cargo" then
        if summary.went.partial then
            where = "partial"
        elseif summary.went.me and summary.went.cargo then
            where = "mixed"
        elseif summary.went.me then
            where = "me"
        end
    end
    if summary.send_failed then
        local sent, sent_money = summary.sent_count or 0, summary.sent_money or 0
        local unsent = fill(texts.buy_not_sent, summary.count - sent, format_money(summary.money - sent_money))
        if sent <= 0 then return unsent end
        return fill(texts.buy_sent, sent, format_money(sent_money)) .. " " .. texts.went[where] .. " " .. unsent
    end
    return fill(template, summary.count, format_money(summary.money)) .. " " .. texts.went[where]
end

-- Buys sale_cart (buy.buy) and says what was bought. Nothing at all with BuyingEnabled off (read now) or once the
-- window turned this tab off. quote: the box's { count, total, where }. A purchase no longer allowed buys nothing, keeps the
-- cart and says why; so does one with no read shown. An offer that changed buys nothing and says so. The list is read
-- again at once. An error is logged once and turns buying off for this load; a purchase that stopped part way says
-- what was bought before the stop, and that leaves the cart.
local function do_buy(sale_cart, quote)
    if not buying_on() or win.is_tab_broken(M.id) then return end
    local texts = get_texts()
    if buy_result == nil then
        say_why_unbought(texts)
        return
    end
    local ok, summary = pcall(buy.buy, sale_cart, buy_result.lines, switch_on(M.BUY_MERCHANT_SETTING), delivery_mode(),
        quote)
    buy_read, buy_read_at, buy_checked = nil, nil, nil
    if not ok then
        log_error_once("Buy", summary)
        buy.disable()
        say(texts.buy_failed)
        return
    end
    if summary.state == "offer" then
        say(texts.buy_offer)
        return
    end
    if summary.state ~= "ok" then
        say(texts.buy[summary.state] or texts.buy.unavailable)
        return
    end
    if summary.count > 0 then
        for key, n in pairs(summary.bought) do
            local left = (cart[key] or 0) - n
            cart[key] = left > 0 and left or nil
        end
        cart_version = cart_version + 1
        -- Bought something: Suggest's narrowed view ends.
        narrow_epoch = narrow_epoch + 1
        -- Goods that came aboard now (the cargo room or the player's inventory; not those for the next round) change the
        -- aboard column: it counts again once the stores were read after the purchase, and in multiplayer once one read
        -- more has passed, for the server makes the items and the client sees them a little later.
        if summary.delivery ~= nil and summary.delivery.immediate then
            owned_ask_reads = math.max(owned_ask_reads or 0, reads_done + (summary.multiplayer and 2 or 1))
        end
    end
    if summary.error ~= nil then
        log_error_once("Buy", summary.error)
        buy.disable()
        if summary.count <= 0 then
            say(texts.buy_failed)
            return
        end
        say(bought_text(texts, summary, texts.buy_partial))
        return
    end
    if summary.count <= 0 then
        say(texts.buy_nothing)
        return
    end
    say(bought_text(texts, summary, summary.multiplayer and texts.buy_sent or texts.buy_done))
end

local function same_cart(a, b)
    for key, qty in pairs(a) do
        if b[key] ~= qty then return false end
    end
    for key in pairs(b) do
        if a[key] == nil then return false end
    end
    return true
end

-- Buy: the game's yes/no box, naming the count, the total and where the goods go (with why, when that is not what the
-- setting asks), one open at a time. Yes buys what the box quoted, only if the stores at Yes still offer it (buy.buy);
-- a cart changed since only closes the box and says so. A box built before cl_reloadlua (init.lua builds the
-- Quartermaster table again, as store.lua checks) only closes and says so: its load's purchase and redirect are gone.
local function confirm_buy()
    if buy_box ~= nil then
        local open, readable = ui.box_open(buy_box.box)
        if open then return end
        local stale = buy_box.box
        local closed = pcall(function() stale.Close() end)
        if not closed and not readable then
            log_error_once("buy.Confirm", "the open yes/no box could not be read or closed; no second box is opened")
            return
        end
    end
    buy_box = nil
    if buy_result == nil then return end
    local quote = buy.cart_total(cart, buy_result.lines)
    if quote.count <= 0 or quote.total > balance then return end
    local texts = get_texts()
    local d = plan or buy.delivery(buy.DEFAULT_DELIVERY, false, true, false)
    quote.where = d.where
    local body = fill(texts.buy_box_text, quote.count, format_money(quote.total)) .. " " .. texts.where[d.where]
    if d.why ~= nil then body = body .. " " .. texts.why[d.why] end
    local sale_cart = {}
    for key, qty in pairs(cart) do sale_cart[key] = qty end
    local box = GUI.MessageBox(make_rich_string(texts.buy_box_header, false), make_rich_string(body, false),
        { make_raw_lstring(texts.yes), make_raw_lstring(texts.no), })
    local pending = { box = box, cart = sale_cart, }
    buy_box = pending
    local function close()
        if buy_box == pending then buy_box = nil end
        pcall(function() box.Close() end)
    end
    pending.close = close
    ui.box_button(box, 1).OnClicked = function()
        close()
        if Quartermaster ~= SBQ or SBQ.buy_tab ~= M then
            say(texts.buy_reloaded)
            return true
        end
        win.try("buy.Yes", function()
            if same_cart(sale_cart, cart) then
                do_buy(sale_cart, quote)
            else
                say(texts.buy_changed)
            end
        end)
        return true
    end
    ui.box_button(box, 2).OnClicked = function()
        close()
        return true
    end
end

-- Suggest -----------------------------------------------------------------------------------------------------------
-- The Suggest button: a click asks the window for a fresh count of what is aboard (window.request_count; the button
-- greyed, "Counting what is aboard...", until it ends), then waits for a read of the stores that starts after it, then
-- works out the fill (suggest_plan, then buy.new_suggest_fill and buy.suggest_fill_step over frames) and puts it in the
-- cart and narrows the panel's list (suggest_apply). Aboard is the count's copies of the type (the sub, docked
-- same-team craft and the crew; inside crates too) and those bought for the next round at any store here
-- (buy.pending_departure). A count or read that fails says so and changes nothing; the window closed, the tab left, the
-- round ended or the switch turned off drops the click, and so does a Clear or a purchase made while it waits: the
-- count took its list of what is aboard before the goods came. A count that could not read some items still fills, and
-- says how many (after its other message, or alone): one broken modded item must not turn Suggest off for good.

-- Suggest's message (nil: none), then how many items aboard the click's count could not read, or that alone.
local function say_suggest(pending, message)
    local skipped = tonumber(pending.request.skipped) or 0
    if skipped > 0 then
        local note = fill(get_texts().buy_suggest_skipped, skipped)
        message = message ~= nil and (message .. " " .. note) or note
    end
    if message ~= nil then say(message) end
end

-- Takes every line of these item types (buy_result's groups) out of the cart; returns whether any was in it.
local function take_out(groups)
    local any = false
    for _, group in ipairs(groups) do
        local changed = false
        for i = 1, group.n_lines do
            local key = group.lines[i].key
            if cart[key] ~= nil then
                cart[key] = nil
                changed = true
            end
        end
        if changed then
            any = true
            cart_version = cart_version + 1
            touch(group.pid)
        end
    end
    return any
end

-- The fill for the click waiting in bv (pending), from the count and the read now shown: each type with a desired
-- amount (above 0, material or not) and each common material (used by materials.COMMON_RECIPES recipes or more) below
-- its target that a store here sells with the reputation met gets copies up to its target within the budget
-- (min(BuySuggestSpend percent of the money, rounded down, the money less the rest of the cart)), worked out over the
-- next frames (buy.new_suggest_fill; suggest_apply once done). A type with a desired amount already met is taken out of
-- the cart with the fill, as the Sell tab's Suggest does (its number may have been lowered since the last click), so its
-- lines spend none of the budget; until then the cart is as the player left it. Nothing below its target: those types
-- are taken out at once, it says so, and the click ends.
local function suggest_plan(bv, pending)
    local texts = get_texts()
    local counts, prefabs = materials.counts()
    local rows, rows_by_pid = win.counted()
    if counts == nil or rows == nil or buy_result == nil or buy_ctx == nil then
        bv.pending = nil
        return
    end
    local money = buy.balance(buy_ctx.campaign)
    if money ~= balance then
        balance = money
        balance_version = balance_version + 1
    end
    local departure = buy.pending_departure(buy_ctx.cm, buy_ctx.location)
    local scale = materials.scale()
    local by_lower = {}
    for _, group in ipairs(buy_result.groups) do by_lower[string.lower(group.pid)] = group end
    local rows_by_lower = {}
    for _, row in ipairs(rows) do rows_by_lower[string.lower(row.pid)] = row end
    local wants, wants_n = {}, 0
    local info = {}
    local missing, missing_n = {}, 0
    local filled = {}
    local met, met_n = {}, 0 -- the types whose desired amount is met, sold here
    local any = false
    local function set_met(group)
        met_n = met_n + 1
        met[met_n] = group
        filled[group.pid] = true
    end
    local function consider(lpid)
        local n = counts[lpid] or 0
        local keep, custom = materials.target(lpid, scale)
        local group = by_lower[lpid]
        if custom and keep <= 0 and group ~= nil then set_met(group) end
        if keep == nil or keep <= 0 then return end
        local prefab = prefabs[lpid] or (group ~= nil and group.prefab or nil)
        local row = (group ~= nil and rows_by_pid[group.pid]) or rows_by_lower[lpid]
        if prefab == nil and row ~= nil then prefab = row.prefab end
        local pid = group ~= nil and group.pid or (row ~= nil and row.pid)
            or (prefab ~= nil and tostring(prefab.Identifier) or lpid)
        local raw_aboard = row ~= nil and row.total or 0
        local usable_aboard = custom and math.max(0, raw_aboard - win.manifest.empty_count(row)) or raw_aboard
        local aboard = usable_aboard + (departure[lpid] or 0)
        local fill_it = custom or n >= materials.COMMON_RECIPES
        if aboard < keep then
            if group ~= nil and group.best ~= nil then
                any = true
                info[pid] = { aboard = aboard, keep = keep, custom = custom, }
                if fill_it then
                    wants_n = wants_n + 1
                    wants[wants_n] = { pid = pid, keep = keep, aboard = aboard, n = n, group = group, }
                    filled[pid] = true
                end
            elseif fill_it then
                local shown = nil
                if prefab ~= nil then
                    shown = buy_describe(prefab, pid)
                elseif custom and win.item_prefs ~= nil then
                    -- None aboard and no recipe uses it: described from its prefab, when a mod still defines it.
                    shown = win.try("Buy.suggest.describe", function()
                        return win.item_prefs.describe_pid(lpid, win.manifest.category_set)
                    end)
                    if shown ~= nil then pid = shown.pid end
                end
                if shown ~= nil then
                    any = true
                    missing_n = missing_n + 1
                    missing[missing_n] = { pid = pid, name = shown.name, lower_name = shown.name:lower(),
                        icon = shown.icon, categories = shown.categories, aboard = aboard, keep = keep,
                        custom = custom, }
                end
            end
        elseif custom and group ~= nil then
            set_met(group)
        end
    end
    for lpid in pairs(counts) do consider(lpid) end
    for lpid in pairs(materials.desired_amounts()) do
        if counts[lpid] == nil then consider(lpid) end
    end
    if not any then
        bv.pending = nil
        say_suggest(pending, take_out(met) and texts.buy_suggest_met or texts.buy_suggest_none)
        return
    end
    local rest = 0
    for key, qty in pairs(cart) do
        local line = buy_result.lines[key]
        if line ~= nil and not filled[line.pid] then rest = rest + qty * line.price end
    end
    local percent = spend_percent()
    local share = math.floor(balance * percent / 100)
    local budget = math.max(0, math.min(share, balance - rest))
    pending.fill = { job = buy.new_suggest_fill(wants, line_max, budget), wants = wants, info = info, missing = missing,
        met = met, budget = budget, percent = budget == share and percent or nil, cart = cart_version, result = buy_result,
        money = balance, spend = percent, numbers = materials.amounts_key(), scale = scale, }
end

-- Whether a fill worked out over frames is out of date once done: since it was planned the cart was changed (a click, or
-- a new read cutting it), a read brought another offer (step_buy_read keeps the old result when nothing changed), or the
-- money, the BuySuggestSpend percent, a desired amount (or their switch) or the keep scale did. It is then planned again
-- from what is shown now; each new plan needs a new change, so this never loops by itself.
local function suggest_stale(fill_plan)
    return fill_plan.cart ~= cart_version or fill_plan.result ~= buy_result or fill_plan.spend ~= spend_percent()
        or fill_plan.money ~= buy.balance(buy_ctx.campaign) or fill_plan.numbers ~= materials.amounts_key()
        or fill_plan.scale ~= materials.scale()
end

-- The fill worked out (pending.fill): the lines of the types it fills set to it, those of the types whose desired amount
-- is met taken out, every other cart line as it is; then the list shows only the types below their target sold here (the
-- rarer materials at the quantity they have), the cart's other types, and a greyed row for each one to fill that no
-- store here sells, with the search and the category cleared, from the top.
local function suggest_apply(view, bv, pending)
    local texts = get_texts()
    local fill_plan = pending.fill
    local result, wants, info, missing = fill_plan.job.result, fill_plan.wants, fill_plan.info, fill_plan.missing
    local lines = buy_result ~= nil and buy_result.lines or {}
    take_out(fill_plan.met)
    for _, w in ipairs(wants) do
        local group, changed = w.group, false
        for i = 1, group.n_lines do
            local key = group.lines[i].key
            -- Kept to what the stores have by the read shown now: one may have ended while the fill was worked out.
            local line = lines[key]
            local q = math.min(result.alloc[key] or 0, line ~= nil and line_max(line) or 0)
            if q <= 0 then q = nil end
            if cart[key] ~= q then
                cart[key] = q
                changed = true
            end
        end
        if changed then
            cart_version = cart_version + 1
            touch(w.pid)
        end
    end
    local pids = {}
    for pid in pairs(info) do pids[pid] = true end
    for key in pairs(cart) do
        local line = lines[key]
        if line ~= nil then pids[line.pid] = true end
    end
    table.sort(missing, function(a, b)
        if a.lower_name ~= b.lower_name then return a.lower_name < b.lower_name end
        return a.pid < b.pid
    end)
    bv.narrow = { pids = pids, info = info, missing = missing, epoch = narrow_epoch, cart = cart_version, }
    view.search.Text = ""
    view.query, view.category = "", nil
    bv.list.BarScroll = 0
    local message = nil
    if result.short then
        -- percent is nil when the rest of the cart left less than the share.
        local template = fill_plan.percent ~= nil and texts.buy_suggest_short or texts.buy_suggest_short_cart
        message = fill_tag(fill(template, 0, format_money(fill_plan.budget)), "percent", fill_plan.percent)
    end
    say_suggest(pending, message)
end

-- The Suggest button's click on a view's panel (bv): narrowed, Show all brings the whole list back (the cart kept);
-- else, with the recipes read and a read shown, asks for a fresh count (the fill follows, suggest_step).
function suggest_click(view, bv)
    if bv.narrow ~= nil then
        bv.narrow = nil
        bv.list.BarScroll = 0
        return
    end
    if bv.pending ~= nil or materials.state() ~= "done" or buy_result == nil then return end
    bv.pending = { request = win.request_count(M.id, view), epoch = narrow_epoch, }
end

-- One frame of a click waiting in view's panel bv: once its count is done, a read of the stores is started at once and
-- waited for; then the fill, worked out over frames (suggest_plan), and put in the cart (suggest_apply), or planned
-- again when it is out of date by then (suggest_stale). A failed count or read says so; a dropped one ends quietly; one
-- that throws is logged once and ends.
local function suggest_step(view, bv)
    local pending = bv.pending
    local state = pending.request.state
    if state == "counting" then return end
    if state ~= "done" then
        bv.pending = nil
        if state == "failed" then say(get_texts().buy_suggest_count_failed) end
        return
    end
    if pending.reads == nil then
        -- The count is done: the stores are read again from now, so the fill sees what they have left.
        pending.reads, pending.fails = reads_done, reads_failed
        buy_read, buy_read_at = nil, nil
        return
    end
    if reads_failed ~= pending.fails then
        bv.pending = nil
        say(get_texts().buy_read_failed)
        return
    end
    if pending.fill == nil then
        if reads_done == pending.reads or buy_result == nil then return end
        win.try("Buy.suggest", function() suggest_plan(bv, pending) end)
        if bv.pending ~= pending or pending.fill == nil then
            bv.pending = nil
            return
        end
    end
    -- The fill worked out a frame's budget at a time.
    local done = win.try("Buy.suggest", function()
        return buy.suggest_fill_step(pending.fill.job, buy.clock() + M.BUY_SUGGEST_BUDGET)
    end)
    if done == false then return end
    if done == true and win.try("Buy.suggest", function() return suggest_stale(pending.fill) end) == true then
        pending.fill = nil
        return
    end
    bv.pending = nil
    if done == true then win.try("Buy.suggest", function() suggest_apply(view, bv, pending) end) end
end

-- The panel ---------------------------------------------------------------------------------------------------------

local function build_buy_panel(view)
    local texts = get_texts()
    local panel = GUI.LayoutGroup(GUI.RectTransform(Vector2(1.0 - win.CATEGORY_COLUMN_WIDTH, 1.0), view.body.RectTransform),
        false)
    panel.UserData = "qm_buy_panel"
    panel.RelativeSpacing = 0.01
    panel.Stretch = true
    panel.Visible = false
    panel.IgnoreLayoutGroups = true
    -- The header row's holder, the panel's first child: out of the layout and hidden until BuyOwnedColumn is on
    -- (buy_render's set_header), so the panel is laid out as it was before the header. A layout group that does not
    -- stretch (a spacer, then the row), so the row can start where the list's rows do.
    local holder = GUI.LayoutGroup(GUI.RectTransform(Vector2(1.0, M.BUY_HEAD_SHARE), panel.RectTransform), true,
        GUI.Anchor.CenterLeft)
    holder.UserData = "qm_buy_header"
    holder.Visible = false
    holder.IgnoreLayoutGroups = true
    local list = ui.list(panel.RectTransform, Vector2(1.0, M.BUY_LIST_SHARE), "qm_buy_list")
    local footer = ui.footer(panel.RectTransform, "qm_buy_footer")
    local cart_block = ui.footer_text(footer, M.BUY_CART_WIDTH, "qm_buy_cart")
    -- Beside Clear and Buy; shown only with the BuySuggest switch on (buy_render).
    local bv = nil
    local suggest_button = ui.footer_button(footer, M.BUY_SUGGEST_WIDTH, texts.buy_suggest, "qm_buy_suggest",
        "buy.Suggest", function() suggest_click(view, bv) end, win.try)
    suggest_button.Visible = false
    suggest_button.IgnoreLayoutGroups = true
    suggest_button.Enabled = false
    -- Its label changes (Show all): a label set after the button is built would be drawn in capitals by GUIButtonSmall's
    -- style (forceuppercase; GUITextBlock.Text, GUITextBlock.cs:136-150), also without the look's font (ui.lua). No keeps
    -- it as written, as Sell's Suggest does.
    win.try("buy.Suggest label", function()
        suggest_button.ForceUpperCase = LuaUserData.CreateEnumTable("Barotrauma.ForceUpperCase").No
    end)
    local clear = ui.footer_button(footer, M.BUY_BUTTON_WIDTH, texts.buy_clear, "qm_buy_clear", "buy.Clear", function()
        if next(cart) ~= nil then
            cart = {}
            cart_version = cart_version + 1
        end
        narrow_epoch = narrow_epoch + 1
    end, win.try)
    local confirm = ui.footer_button(footer, M.BUY_BUTTON_WIDTH, texts.buy_confirm, "qm_buy_confirm", "buy.Confirm",
        confirm_buy, win.try)
    footer.Recalculate()
    panel.Recalculate()
    bv = { panel = panel, holder = holder, list = list, footer = footer, cart_block = cart_block, suggest = suggest_button,
        clear = clear, confirm = confirm, entries = {}, placeholders = {}, layout = nil, layout_full = false, width = nil,
        walk = nil, refresh = nil, need_walk = false, dirty = false, narrow = nil, pending = nil, }
    return bv
end

-- The columns of a row and of a line, each a share of its width, so a line's sit under its row's: the icon (the
-- row) or an indent (a line), the name or the store, how many are aboard (BuyOwnedColumn on; a line has an empty
-- space there), how many are left, the price, the store or why it is greyed, the picker (buy_columns) and the total.
-- The text columns' shares add up to the same 0.42 with the aboard column as without it, so the name column is as wide
-- either way (OW3): the others give up what they had to spare. The header row (build_header) has these columns too, one
-- block for each of a row's, so its titles sit over them. With the column on, the aboard cell holds its number alone
-- and the price and the total hold theirs without " mk": the header's titles ("Aboard", "Stock", "Price mk", "Store",
-- "Total mk") carry the words. What each column holds at each screen size, in the game's small font (Exo2-SemiBold, which
-- the terminal font is scaled to: ui.lua, "The look") and its text blocks' padding (10 pixels each side; a right-aligned
-- text ends that far from its block's right edge, GUITextBlock.SetTextPos), is the table in docs/development.md, "Buy list
-- columns", which OW14 and OW20 check at six screens (3840x2160 is worked out only). The rules it uses:
-- the left count, the price and the total are never cut (a number too wide for its column runs left into the one before
-- it) and the aboard number is cut to its cell's whole width (its whole text is the tooltip), so each of them needs its
-- text's width, for the padding cancels between
-- right-aligned neighbours; the store is cut to its column less the padding, so it needs its text's width and 20; and the
-- row's total has the None button to its left, BUY_GAP away, so its text has the width less 4. Of the titles only
-- "Stock" and "Price mk" sit beside another title (a right-aligned one on their left), so only they must fit their
-- column, less BUY_HEAD_GAP; "Aboard", "Store" and "Total mk" spill over blank blocks. A title that does not fit is its
-- shorter form ("Left", "mk") or "..." alone (head_title), the whole title its tooltip.
local PLAIN_SHARES = { avail = 0.07, price = 0.1, note = 0.15, total = 0.1, owned = 0, }
local OWNED_SHARES = { avail = 0.062, price = 0.088, note = 0.116, total = 0.09, owned = 0.064, }
M.BUY_OWNED_SHARES = OWNED_SHARES

-- A label's width in pixels on a GUIButtonSmall (ui.button_px), BUY_BUTTON_PAD each side.
local function button_px(label)
    return ui.button_px(label, M.BUY_BUTTON_PAD)
end

-- The columns' shares of a row width pixels wide (the same for a row and a line, so their columns line up): { name,
-- owned (nil without the aboard column), avail, price, note, total, less, qty, more, all, none, gap }. The buttons keep
-- their widths: the name column takes what is left; when that is less than BUY_NAME_MIN, the text columns (aboard,
-- left, price, store, total) give up the rest in proportion, so the row is never stretched below its buttons' widths.
local function buy_columns(width, texts, owned_on)
    local px = math.max(width, 1)
    local shares = owned_on and OWNED_SHARES or PLAIN_SHARES
    local cols = { qty = M.BUY_QTY_WIDTH, gap = M.BUY_GAP / px, less = button_px("-") / px, more = button_px("+") / px,
        all = button_px(texts.buy_all) / px, none = button_px(texts.buy_none) / px, avail = shares.avail,
        price = shares.price, note = shares.note, total = shares.total, owned = owned_on and shares.owned or nil, }
    local fixed = win.ROW_ICON_SIZE[1] + cols.less + cols.qty + cols.more + cols.all + cols.none + 6 * cols.gap
    local texts_share = shares.avail + shares.price + shares.note + shares.total + shares.owned
    local room = 1 - fixed - M.BUY_NAME_MIN
    if room < texts_share then
        local k = math.max(room, 0) / texts_share
        cols.avail, cols.price, cols.note, cols.total = shares.avail * k, shares.price * k, shares.note * k,
            shares.total * k
        if owned_on then cols.owned = shares.owned * k end
        cols.name = M.BUY_NAME_MIN
    else
        cols.name = 1 - fixed - texts_share
    end
    return cols
end

-- A quantity picker (less, the quantity, more, all, none) at cols' widths, a gap before, between and after its parts;
-- each part's UserData prefix .. "less", "qty", "more", "all", "none". Its labels are set once, here.
local function buy_picker(layout, prefix, cols, texts, on)
    local p = {}
    ui.block(layout, cols.gap, nil)
    p.less = ui.button(layout, cols.less, "-", prefix .. "less", on.less, win.try)
    ui.block(layout, cols.gap, nil)
    p.qty = ui.block(layout, cols.qty, prefix .. "qty", GUI.Alignment.Center)
    ui.block(layout, cols.gap, nil)
    p.more = ui.button(layout, cols.more, "+", prefix .. "more", on.more, win.try)
    ui.block(layout, cols.gap, nil)
    p.all = ui.button(layout, cols.all, texts.buy_all, prefix .. "all", on.all, win.try)
    ui.block(layout, cols.gap, nil)
    p.none = ui.button(layout, cols.none, texts.buy_none, prefix .. "none", on.none, win.try)
    ui.block(layout, cols.gap, nil)
    return p
end

local function columns_of(bv, texts)
    if bv.cols == nil then bv.cols = buy_columns(bv.width, texts, bv.owned_on == true) end
    return bv.cols
end

-- The header row ---------------------------------------------------------------------------------------------------

-- A title as it fits room pixels: the first of its forms (longest first) that fits whole (ui.scale_for), else "..." alone,
-- not the start of the last form ("L..." for "Left" says nothing, and which start fits depends on the font to the pixel).
-- Returns the text, the scale it needs and, when it is not the first form whole, that form for the tooltip (nil
-- otherwise).
local function head_title(room, forms)
    if type(forms) ~= "table" then forms = { forms, } end
    for i, form in ipairs(forms) do
        local scale, whole = ui.scale_for(form, room)
        if whole then return form, scale, i > 1 and forms[1] or nil end
    end
    return "...", (ui.scale_for("...", room)), forms[1]
end

-- The header row's blocks, one for each of a data row's, in its order and at its shares (the same rounding), with the
-- titles in the aboard, left, price, store and total columns; the rest are blank, which a title that is wider than its
-- column spills over ("Aboard" to the left over the name, "Store" to the right and "Total mk" to the left over the
-- picker). The row is as wide as the list's rows (bv.width) and starts where they do, the list's padding in: a spacer of
-- that width before it. Made again when the width or the texts change.
local function build_header(bv, texts)
    local cols = columns_of(bv, texts)
    local holder = bv.holder
    holder.ClearChildren()
    ui.backdrop(holder.RectTransform)
    local holder_px = math.max(holder.Rect.Width, 1)
    -- Where the list's rows start, from the panel's left edge: the list's padding. A read that fails fails the build (which
    -- set_header drops and tries again), never a header that sits a padding to the left of its rows.
    local inset = math.max(bv.list.Content.Rect.X - bv.panel.Rect.X, 0)
    if inset > 0 then ui.block(holder, inset / holder_px, "qm_buy_header_inset") end
    local row = GUI.LayoutGroup(GUI.RectTransform(Vector2(math.min(bv.width / holder_px, 1.0), 1.0), holder.RectTransform,
        GUI.Anchor.CenterLeft), true, GUI.Anchor.CenterLeft)
    row.Stretch = true
    row.CanBeFocused = false
    row.UserData = "qm_buy_header_row"
    ui.block(row, win.ROW_ICON_SIZE[1], nil)
    ui.block(row, cols.name, nil)
    local titles = {
        owned = ui.block(row, cols.owned, "qm_buy_header_owned", GUI.Alignment.CenterRight),
        avail = ui.block(row, cols.avail, "qm_buy_header_avail", GUI.Alignment.CenterRight),
        price = ui.block(row, cols.price, "qm_buy_header_price", GUI.Alignment.CenterRight),
        store = ui.block(row, cols.note, "qm_buy_header_store"),
    }
    -- The picker's gap, buttons and quantity as a row has them (buy_picker), blank.
    for _, share in ipairs({ cols.gap, cols.less, cols.gap, cols.qty, cols.gap, cols.more, cols.gap, cols.all, cols.gap,
        cols.none, cols.gap, }) do
        ui.block(row, share, nil)
    end
    titles.total = ui.block(row, cols.total, "qm_buy_header_total", GUI.Alignment.CenterRight)
    row.Recalculate()
    for field, block in pairs(titles) do
        -- Only a title beside another one must fit its column (less the gap); the rest spill over blank blocks.
        local room = (field == "avail" or field == "price") and (block.Rect.Width - M.BUY_HEAD_GAP) or math.huge
        local shown, scale, whole = head_title(room, texts.head[field])
        block.Text = make_rich_string(shown, false)
        ui.set_scale({}, "text", block, scale)
        if whole ~= nil then
            block.ToolTip = make_rich_string(whole, false)
            block.CanBeFocused = true
        end
    end
    bv.header = row
end

-- The panel's children sized for the header (shown) or as before it, the shares written afresh: the layout group writes
-- what it stretched over each one's RelativeSize, so an earlier result must not be built on. Hidden, the header is out of
-- the layout, so the list and the footer fill the panel as they did before it. Each write is a step of its own: guarded,
-- one that fails leaves the others done (drop_header: a write that failed must not leave the list at the header's share
-- with no header); not guarded, the first failure goes up.
local function size_panel(bv, with_header, guarded)
    local holder = bv.holder
    local steps = {
        function() holder.Visible = with_header end,
        function() holder.IgnoreLayoutGroups = not with_header end,
        function() holder.RectTransform.RelativeSize = Vector2(1.0, M.BUY_HEAD_SHARE) end,
        function()
            bv.list.RectTransform.RelativeSize = Vector2(1.0, with_header and M.BUY_LIST_HEAD_SHARE or M.BUY_LIST_SHARE)
        end,
        function() bv.footer.RectTransform.RelativeSize = Vector2(1.0, M.BUY_FOOTER_SHARE) end,
        function() bv.panel.Recalculate() end,
    }
    for _, step in ipairs(steps) do
        if guarded then pcall(step) else step() end
    end
end

-- The panel as it is with no header: the holder emptied, hidden and out of the layout, the list and the footer at their
-- own shares. Each step on its own, so one that fails leaves the others done: a header that failed half way must not stay
-- over the rows, nor keep the list short.
local function drop_header(bv)
    pcall(function() bv.holder.ClearChildren() end)
    bv.header = nil
    size_panel(bv, false, true)
end

-- The header row for what buy_render has now (the switch, bv.width, the texts): built with BuyOwnedColumn on, gone with
-- it off; the panel sized for it. Only when one of the three changed since the last change that was made
-- (bv.header_on, header_width and header_texts, kept once it has been made; the off layout is written again at a new
-- width too, so a change that failed while off is tried again). A change that fails leaves no half-built header and no
-- list at the header's share: it is dropped (drop_header), tried again on the next frames, BUY_HEAD_TRIES in all
-- (bv.header_failed counts them for that switch, width and texts), and then left alone until one of them changes; the
-- error goes on to the caller, which logs it once.
local function set_header(bv, owned_on, texts)
    local width = bv.width
    if bv.header_on == owned_on and bv.header_width == width and bv.header_texts == texts then return end
    local failed = bv.header_failed
    local again = failed ~= nil and failed.on == owned_on and failed.width == width and failed.texts == texts
    if again and failed.count >= M.BUY_HEAD_TRIES then return end
    local ok, err = pcall(function()
        if owned_on then
            build_header(bv, texts)
            size_panel(bv, true)
        else
            bv.holder.ClearChildren()
            bv.header = nil
            size_panel(bv, false)
        end
    end)
    if ok then
        bv.header_on, bv.header_width, bv.header_texts, bv.header_failed = owned_on, width, texts, nil
        return
    end
    drop_header(bv)
    -- Nothing made: the next frame tries again, and so does a return to the width an earlier change was made for.
    bv.header_on, bv.header_width, bv.header_texts = nil, nil, nil
    bv.header_failed = { on = owned_on, width = width, texts = texts, count = (again and failed.count or 0) + 1, }
    error(err, 0)
end

-- The text a price or a total shows: the number alone with BuyOwnedColumn on (the header's titles say "mk"), as the game
-- writes an amount of money with it off.
local function money_writer(bv)
    return bv.owned_on == true and ui.format_amount or format_money
end

-- An item type's row: its icon, name, how many are aboard (BuyOwnedColumn), how many are left in all, the lowest price,
-- its store (one store) or how many stores, its picker for the type as a whole (set_row) and the total of its lines.
local function add_buy_head(bv, pid, icon, texts)
    local cols = columns_of(bv, texts)
    local layout = ui.row(bv.list, bv.width, ui.row_height(), "qm_buy_head:" .. pid)
    local entry = { comp = layout, money = money_writer(bv), }
    local icon_size = win.ROW_ICON_SIZE
    if not ui.icon(layout, icon, icon_size, "qm_buy_icon") then ui.block(layout, icon_size[1], "qm_buy_no_icon") end
    entry.name = ui.block(layout, cols.name, "qm_buy_name", nil, true)
    if cols.owned ~= nil then
        entry.owned = ui.block(layout, cols.owned, "qm_buy_owned", GUI.Alignment.CenterRight)
        entry.owned_colors = win.text_colors(entry.owned)
    end
    entry.avail = ui.block(layout, cols.avail, "qm_buy_avail", GUI.Alignment.CenterRight)
    entry.price = ui.block(layout, cols.price, "qm_buy_price", GUI.Alignment.CenterRight)
    entry.store = ui.block(layout, cols.note, "qm_buy_store")
    local function group_now()
        return buy_result ~= nil and buy_result.by_pid[pid] or nil
    end
    local picker = buy_picker(layout, "qm_buy_row_", cols, texts, {
        less = function()
            local group = group_now()
            if group ~= nil then set_row(pid, buy.row_qty(group, cart) - 1) end
        end,
        more = function()
            local group = group_now()
            if group ~= nil then set_row(pid, buy.row_qty(group, cart) + 1) end
        end,
        all = function()
            local group = group_now()
            if group ~= nil then set_row(pid, row_max(group)) end
        end,
        none = function() set_row(pid, 0) end,
    })
    entry.less, entry.qty, entry.more, entry.all, entry.none = picker.less, picker.qty, picker.more, picker.all, picker.none
    entry.total = ui.block(layout, cols.total, "qm_buy_row_total", GUI.Alignment.CenterRight)
    layout.Recalculate()
    entry.name_fit = ui.fit_of(entry.name)
    entry.store_fit = ui.fit_of(entry.store)
    if entry.owned ~= nil then
        -- The number has the whole cell, not the cell less its padding: right-aligned, it reaches only as far left as the
        -- name's own padding, which the name's text (cut to its fit) never uses.
        local fit = ui.fit_of(entry.owned)
        entry.owned_whole = { width = entry.owned.Rect.Width, font = fit.font, scale = fit.scale, }
    end
    return entry
end

-- A store's line of an item type sold by two stores or more.
local function add_buy_line(bv, line, texts)
    local key = line.key
    local cols = columns_of(bv, texts)
    local layout = ui.row(bv.list, bv.width, ui.line_height(), "qm_buy_line:" .. key)
    local entry = { comp = layout, money = money_writer(bv), }
    ui.block(layout, win.ROW_ICON_SIZE[1], nil)
    entry.label = ui.block(layout, cols.name, "qm_buy_label")
    if cols.owned ~= nil then ui.block(layout, cols.owned, nil) end -- under its row's aboard column
    entry.avail = ui.block(layout, cols.avail, "qm_buy_avail", GUI.Alignment.CenterRight)
    entry.price = ui.block(layout, cols.price, "qm_buy_price", GUI.Alignment.CenterRight)
    entry.note = ui.block(layout, cols.note, "qm_buy_note")
    local picker = buy_picker(layout, "qm_buy_", cols, texts, {
        less = function() set_cart(key, (cart[key] or 0) - 1) end,
        more = function() set_cart(key, (cart[key] or 0) + 1) end,
        all = function()
            local l = buy_result ~= nil and buy_result.lines[key] or nil
            if l ~= nil then set_cart(key, line_max(l)) end
        end,
        none = function() set_cart(key, 0) end,
    })
    entry.less, entry.qty, entry.more, entry.all, entry.none = picker.less, picker.qty, picker.more, picker.all, picker.none
    entry.total = ui.block(layout, cols.total, "qm_buy_total", GUI.Alignment.CenterRight)
    layout.Recalculate()
    entry.label_fit = ui.fit_of(entry.label)
    entry.note_fit = ui.fit_of(entry.note)
    return entry
end

-- The aboard column ---------------------------------------------------------------------------------------------------

-- What the cells read, taken once for each owned_version: the window's last count (nil rows: none yet, or the count asked
-- for failed), its rows by identifier, how many items it could not read, and the desired amounts ({ [lower-case pid] =
-- n }; empty with the numbers off).
local function owned_cells()
    if owned_data == nil then
        local rows, rows_by_pid, _, skipped = win.counted()
        if owned_stale then rows, rows_by_pid, skipped = nil, nil, nil end
        owned_data = { rows = rows, by_pid = rows_by_pid or {}, by_lower = nil, skipped = tonumber(skipped) or 0,
            desired = materials.desired_amounts(), }
    end
    return owned_data
end

-- The Manifest's row of an item type, by its identifier or, failing that, by lower-case (as Suggest finds it); nil when
-- none of it is aboard.
local function owned_row(data, pid)
    local row = data.by_pid[pid]
    if row ~= nil then return row end
    if data.by_lower == nil then
        local by_lower = {}
        for _, r in ipairs(data.rows) do by_lower[string.lower(r.pid)] = r end
        data.by_lower = by_lower
    end
    return data.by_lower[string.lower(pid)]
end

-- An item type's aboard cell: its number ("12"; the header says Aboard), whether the type is short of the player's own
-- number, and its tooltip, the number in words ("12 aboard"; nil: none). With the player's number the text is the
-- Manifest's own ("8/10"), item_prefs.have_text's, and its tooltip says what counts and what does not. A count that could
-- not read some items still shows, its tooltip saying how many, as Suggest's message does: one broken modded item must
-- not blank the column for good. No count (none yet, or the one asked for failed): an empty cell, never a false 0.
local function owned_text(group, texts)
    local data = owned_cells()
    if data.rows == nil then return "", false, nil end
    local row = owned_row(data, group.pid)
    local total = row ~= nil and row.total or 0
    local empty = row ~= nil and win.manifest.empty_count(row) or 0
    local desired = data.desired[string.lower(group.pid)]
    local value, short, usable = win.item_prefs.have_text(total, empty, desired)
    local note = data.skipped > 0 and fill(texts.buy_suggest_skipped, data.skipped) or nil
    if desired == nil then
        local label = fill(texts.buy_owned, value)
        return value, false, note ~= nil and (label .. ". " .. note) or label
    end
    local tip = fill_tag(fill(texts.buy_suggest_desired, usable), "keep", desired)
    if empty > 0 then tip = tip .. " " .. fill(texts.desired_empty, empty) end
    if note ~= nil then tip = tip .. " " .. note end
    return value, short, tip
end

-- Writes a row's aboard cell, only what changed: the number, cut to the whole cell (owned_whole) when it is wider
-- (a little wider only: drawn smaller, ui.scale_for), with
-- its tooltip; orange while short, as the Manifest's total column.
local function show_owned(entry, value, short, tip)
    local key = value .. "\1" .. (tip or "")
    if entry.owned_key ~= key then
        entry.owned_key = key
        local scale, whole = ui.scale_for(value, entry.owned_whole.width)
        ui.set_text(entry, "owned_text", entry.owned, whole and value or (ui.cut_text(entry.owned_whole, value)))
        ui.set_scale(entry, "owned_text", entry.owned, whole and scale or nil)
        if entry.owned_tip ~= tip then
            entry.owned.ToolTip = make_rich_string(tip or "", false)
            entry.owned.CanBeFocused = tip ~= nil
            entry.owned_tip = tip
        end
    end
    if entry.owned_short ~= short then
        win.apply_short_color(entry.owned, entry.owned_colors, short)
        entry.owned_short = short
    end
end

-- A row's aboard cell brought up to date when the count, the numbers or the texts changed since it last showed. A cell
-- that cannot be worked out is empty and logged once; the rest of the row is not held back.
local function update_owned(entry, group, texts)
    if entry.owned == nil then return end
    if entry.shown_owned == owned_version and entry.shown_owned_texts == texts then return end
    local ok, value, short, tip = pcall(owned_text, group, texts)
    if not ok then
        log_error_once("Buy.owned", value)
        value, short, tip = "", false, nil
    end
    show_owned(entry, value, short, tip)
    entry.shown_owned, entry.shown_owned_texts = owned_version, texts
end

-- owned_version brought up to date: it changes when the window's count was replaced (a pass that finds the same
-- Manifest keeps its rows), a desired amount or their switch changed, or the count this tab asked for failed: the
-- Manifest keeps the rows of the count before it, which what called for a new one (a purchase, or goods sold) made out of
-- date, so the cells are empty until a newer count comes (count_seq moves), as when there is none.
local function owned_check()
    local rows, _, seq = win.counted()
    local request = owned_request
    if request ~= nil and request.state ~= "counting" then
        owned_request = nil
        -- Only while no newer count has been made since it was asked for: the column off, this is not called, and a
        -- count made meanwhile has replaced the rows the failure left out of date.
        if request.state == "failed" and seq == owned_asked_seq then owned_failed = seq end
    end
    if owned_failed ~= nil and owned_failed ~= seq then owned_failed = nil end
    local amounts = materials.amounts_key()
    local stale = owned_failed ~= nil
    if rows ~= owned_rows or amounts ~= owned_amounts or stale ~= owned_stale then
        owned_rows, owned_amounts, owned_stale = rows, amounts, stale
        owned_version = owned_version + 1
        owned_data = nil
    end
end

-- A row's texts and buttons; nothing is formatted or written when the read, the texts, the cart and the cap are the
-- ones it last showed (the aboard cell has its own check, update_owned). One store: the row carries its line (its store,
-- or why it is greyed, and its text greyed).
local function update_buy_head(entry, group, texts)
    update_owned(entry, group, texts)
    local qty, money = 0, 0
    for i = 1, group.n_lines do
        local line = group.lines[i]
        local q = cart[line.key] or 0
        qty = qty + q
        money = money + q * line.price
    end
    if entry.shown_version == buy_version and entry.shown_texts == texts and entry.shown_qty == qty
        and entry.shown_money == money then
        return
    end
    local max = row_max(group)
    ui.set_fit(entry, "name_text", entry.name, entry.name_fit, group.name)
    ui.set_number(entry, "avail_text", entry.avail, tostring(group.total))
    ui.set_number(entry, "price_text", entry.price, entry.money(group.best or group.lowest))
    local store_text = fill(texts.buy_stores, group.n_lines)
    local greyed = false
    if group.n_lines == 1 then
        local line = group.lines[1]
        local why = rep_text(line, texts)
        store_text = why ~= nil and (line.store_name .. ": " .. why) or line.store_name
        greyed = why ~= nil
    end
    ui.set_fit(entry, "store_text", entry.store, entry.store_fit, store_text, group.n_lines > 1)
    for _, field in ipairs({ "avail", "price", "store", }) do
        ui.set_enabled(entry, field .. "_on", entry[field], not greyed)
    end
    ui.set_number(entry, "qty_text", entry.qty, tostring(qty))
    ui.set_number(entry, "total_text", entry.total, entry.money(money), 4)
    ui.set_enabled(entry, "less_on", entry.less, qty > 0)
    ui.set_enabled(entry, "none_on", entry.none, qty > 0)
    ui.set_enabled(entry, "more_on", entry.more, qty < max)
    ui.set_enabled(entry, "all_on", entry.all, qty < max)
    entry.shown_version, entry.shown_texts, entry.shown_qty, entry.shown_money = buy_version, texts, qty, money
end

-- A store's line: its store, how many it has left, its price, why it is greyed (its reputation), its picker and total.
local function update_buy_line(entry, line, texts)
    local qty = cart[line.key] or 0
    if entry.shown_version == buy_version and entry.shown_texts == texts and entry.shown_qty == qty then return end
    local max = line_max(line)
    local greyed = line.rep ~= nil
    ui.set_fit(entry, "label_text", entry.label, entry.label_fit, line.store_name)
    ui.set_number(entry, "avail_text", entry.avail, tostring(line.available))
    ui.set_number(entry, "price_text", entry.price, entry.money(line.price))
    ui.set_fit(entry, "note_text", entry.note, entry.note_fit, rep_text(line, texts) or "")
    for _, field in ipairs({ "label", "avail", "price", "note", }) do
        ui.set_enabled(entry, field .. "_on", entry[field], not greyed)
    end
    ui.set_number(entry, "qty_text", entry.qty, tostring(qty))
    ui.set_number(entry, "total_text", entry.total, entry.money(qty * line.price), 4)
    ui.set_enabled(entry, "less_on", entry.less, qty > 0)
    ui.set_enabled(entry, "none_on", entry.none, qty > 0)
    ui.set_enabled(entry, "more_on", entry.more, qty < max)
    ui.set_enabled(entry, "all_on", entry.all, qty < max)
    entry.shown_version, entry.shown_texts, entry.shown_qty = buy_version, texts, qty
end

-- Suggest's line under a type's row in a narrowed list: how many are aboard and its recommended level or desired amount.
local function add_buy_info(bv, pid)
    local layout = ui.row(bv.list, bv.width, ui.line_height(), "qm_buy_info:" .. pid)
    local entry = { comp = layout, }
    ui.block(layout, win.ROW_ICON_SIZE[1], nil)
    entry.text = ui.block(layout, 1 - win.ROW_ICON_SIZE[1], "qm_buy_info_text")
    layout.Recalculate()
    return entry
end

-- A type Suggest would fill that no store here sells, greyed in a narrowed list with no picker: its icon, name, Suggest's line and
-- "None to buy here now."
local function add_buy_missing(bv, m, texts)
    local cols = columns_of(bv, texts)
    local layout = ui.row(bv.list, bv.width, ui.row_height(), "qm_buy_missing:" .. m.pid)
    local entry = { comp = layout, }
    local icon_size = win.ROW_ICON_SIZE
    if not ui.icon(layout, m.icon, icon_size, "qm_buy_icon") then ui.block(layout, icon_size[1], "qm_buy_no_icon") end
    entry.name = ui.block(layout, cols.name, "qm_buy_name", nil, true)
    local rest = math.max(1 - icon_size[1] - cols.name, 0)
    entry.info = ui.block(layout, rest * 0.6, "qm_buy_info_text")
    entry.note = ui.block(layout, rest * 0.4, "qm_buy_note")
    layout.Recalculate()
    for _, field in ipairs({ "name", "info", "note", }) do
        entry[field .. "_fit"] = ui.fit_of(entry[field])
        ui.set_enabled(entry, field .. "_on", entry[field], false)
    end
    return entry
end

local function info_text(texts, info)
    local template = info.custom and texts.buy_suggest_desired or texts.buy_suggest_info
    return fill_tag(fill(template, info.aboard), "keep", info.keep)
end

local function may_build(walk, deadline)
    return ui.may_build(walk, deadline, win.clock, win.ROWS_PER_FRAME)
end

-- Walks one item type for buy_render: builds its row and lines (within the frame's build budget, else false and it
-- is walked again next frame) and brings them up to date.
local function walk_buy_group(bv, walk, group, texts, deadline)
    local head_key = "h\1" .. group.pid
    local head = bv.entries[head_key]
    if head == nil then
        if not may_build(walk, deadline) then return false end
        head = add_buy_head(bv, group.pid, group.icon, texts)
        bv.entries[head_key] = head
        walk.built = walk.built + 1
    end
    local with_lines = group.n_lines > 1
    if with_lines then
        for i = 1, group.n_lines do
            local line = group.lines[i]
            if bv.entries[line.key] == nil then
                if not may_build(walk, deadline) then return false end
                bv.entries[line.key] = add_buy_line(bv, line, texts)
                walk.built = walk.built + 1
            end
        end
    end
    local info = walk.info ~= nil and walk.info[group.pid] or nil
    local info_key = "i\1" .. group.pid
    if info ~= nil and bv.entries[info_key] == nil then
        if not may_build(walk, deadline) then return false end
        bv.entries[info_key] = add_buy_info(bv, group.pid)
        walk.built = walk.built + 1
    end
    update_buy_head(head, group, texts)
    local n = walk.n + 1
    walk.placed[n], walk.keys[n] = head.comp, head_key
    if info ~= nil then
        local entry = bv.entries[info_key]
        ui.set_number(entry, "text_value", entry.text, info_text(texts, info), 20)
        n = n + 1
        walk.placed[n], walk.keys[n] = entry.comp, info_key
    end
    if with_lines then
        for i = 1, group.n_lines do
            local line = group.lines[i]
            local entry = bv.entries[line.key]
            update_buy_line(entry, line, texts)
            n = n + 1
            walk.placed[n], walk.keys[n] = entry.comp, line.key
        end
    end
    walk.n = n
    return true
end

local function refresh_buy_group(bv, group, texts)
    local head = bv.entries["h\1" .. group.pid]
    if head ~= nil then update_buy_head(head, group, texts) end
    if group.n_lines > 1 then
        for i = 1, group.n_lines do
            local line = group.lines[i]
            local entry = bv.entries[line.key]
            if entry ~= nil then update_buy_line(entry, line, texts) end
        end
    end
end

-- The Buy list's display order for the shown read (buy_result.groups, never modified): with ManifestPins on, a stable
-- partition putting pinned item types first (each part keeping the read's name-then-pid order); otherwise the read's
-- own groups table with no copy. Cached by (buy_result, pins_on, item_prefs.version); the stamp advances only when
-- buy_result is replaced or the pinned prefix (which types, how many) changes, so a desired-amount change or a pin for
-- an unsold type starts no walk.
local function buy_order(pins_on)
    if buy_result == nil then return EMPTY_GROUPS, 0, 0 end
    pins_on = pins_on == true
    local pver = 0
    if pins_on and win.item_prefs ~= nil then
        local v = win.try("Buy.pins", win.item_prefs.version)
        pver = type(v) == "number" and v or false
    end
    local prev = order_cache
    if prev ~= nil and prev.result == buy_result and prev.pins_on == pins_on and prev.version == pver then
        return prev.groups, prev.count, prev.stamp
    end
    local raw = buy_result.groups
    local groups, count, pinned_n = raw, #raw, 0
    if pins_on and pver ~= false and win.item_prefs ~= nil then
        local ok, built, built_n, built_pinned = pcall(function()
            local pinned = win.item_prefs.pinned_set()
            if pinned == nil or next(pinned) == nil then return raw, count, 0 end
            -- Counted by hand, not by #: MoonSharp counts a list again after each append (tablet.lua:841).
            local pinned_list, pn = {}, 0
            local other_list, on = {}, 0
            for i = 1, count do
                local group = raw[i]
                if pinned[string.lower(tostring(group.pid))] then
                    pn = pn + 1
                    pinned_list[pn] = group
                else
                    on = on + 1
                    other_list[on] = group
                end
            end
            if pn == 0 then return raw, count, 0 end
            for i = 1, on do pinned_list[pn + i] = other_list[i] end
            return pinned_list, pn + on, pn
        end)
        if ok then
            groups, count, pinned_n = built, built_n, built_pinned
        else
            log_error_once("Buy.pins", built)
            groups, count, pinned_n = raw, count, 0
        end
    end
    local same = prev ~= nil and prev.result == buy_result and prev.pinned_n == pinned_n
    if same then
        local prev_groups = prev.groups
        for i = 1, pinned_n do
            if prev_groups[i] ~= groups[i] then
                same = false
                break
            end
        end
    end
    if same then
        order_cache = { result = buy_result, pins_on = pins_on, version = pver,
            groups = prev.groups, count = prev.count, pinned_n = pinned_n, stamp = prev.stamp, }
    else
        order_counter = order_counter + 1
        order_cache = { result = buy_result, pins_on = pins_on, version = pver,
            groups = groups, count = count, pinned_n = pinned_n, stamp = order_counter, }
    end
    return order_cache.groups, order_cache.count, order_cache.stamp
end

-- One frame of bringing the rows' texts up to date after the cart changed, or a new count or desired amount did (the
-- aboard column): the item types a click changed first, then every other in the list's order (pinned first when
-- ManifestPins is on), until the frame's budget has passed. Returns whether it is done.
local function step_buy_refresh(bv, texts, deadline, groups, count)
    local r = bv.refresh
    local by_pid = buy_result ~= nil and buy_result.by_pid or {}
    local did = false
    while r.ti <= #r.touched do
        if did and win.clock() >= deadline then return false end
        local pid = r.touched[r.ti]
        r.ti = r.ti + 1
        local group = by_pid[pid]
        if group ~= nil and not r.done[pid] then
            r.done[pid] = true
            refresh_buy_group(bv, group, texts)
            did = true
        end
    end
    while r.next <= count do
        if did and win.clock() >= deadline then return false end
        local group = groups[r.next]
        r.next = r.next + 1
        if not r.done[group.pid] then
            refresh_buy_group(bv, group, texts)
            did = true
        end
    end
    return true
end

-- Brings the Buy list up to date with the last read, the cart, the search text, the category and the pinned-first
-- order (buy_order, when ManifestPins is on), as the Sell list is; and the footer with the cart's count and total and
-- the player's money. A new read, search, category, narrowed view or changed pinned order (a sold type pinned or
-- unpinned, or ManifestPins toggled with something sold pinned) starts a walk over the list; a cart change alone, or a
-- new count or desired amount (or a pin for an unsold type), starts no walk and only brings the texts up to date when
-- needed, the item types clicked first. Both are spread over frames by BUY_FRAME_BUDGET. The Suggest button is shown
-- with suggest_on, live; a click waiting goes on here (suggest_step).
local function buy_render(view, bv, suggest_on, owned_on, pins_on)
    local texts = get_texts()
    local deadline = win.clock() + M.BUY_FRAME_BUDGET
    local width = bv.list.Content.Rect.Width
    if width <= 0 then width = math.floor(view.frame.Rect.Width * 0.8) end
    if bv.width ~= width or bv.owned_on ~= owned_on then
        -- The aboard column switched on while shown: a count is wanted (one that shows the panel again asks below).
        if owned_on and bv.owned_on == false then owned_ask_reads = math.max(owned_ask_reads or 0, reads_done + 1) end
        bv.width, bv.owned_on = width, owned_on
        bv.entries, bv.placeholders, bv.note, bv.cols = {}, {}, nil, nil
        bv.layout, bv.layout_full, bv.walk, bv.refresh, bv.shown_version = nil, false, nil, nil, nil
        bv.cart_fit, bv.footer_version = nil, nil
    end
    local order_groups, order_count, order_stamp = buy_order(pins_on)
    -- The header row (BuyOwnedColumn on) over the columns just worked out, and the panel sized for it; a failure is logged
    -- once and leaves the list as it is.
    win.try("Buy.header", function() set_header(bv, owned_on, texts) end)
    if owned_on then owned_check() end
    -- Suggest's narrowed view ends with narrow_epoch, the BuySuggest switch off, or a frame this panel was not shown
    -- (its tab or its window left), and so does a click waiting; while it lasts, a cart change adds the cart's item
    -- types to it (one added from another window is shown at once).
    local left = bv.shown_frame ~= frame_no - 1
    bv.shown_frame = frame_no
    if bv.narrow ~= nil and (bv.narrow.epoch ~= narrow_epoch or not suggest_on or left) then bv.narrow = nil end
    if bv.pending ~= nil and (bv.pending.epoch ~= narrow_epoch or not suggest_on or left) then bv.pending = nil end
    if bv.pending ~= nil then suggest_step(view, bv) end
    -- The aboard column's count: asked for once a store read has ended after the panel was shown (the Manifest counts
    -- only while it is shown, and a sale may have changed what is aboard) or after a purchase that put goods aboard.
    -- Once, whatever becomes of it (a failed one empties the cells, owned_check). Never over a request still counting (a
    -- click's, in any window) nor with a click of this panel waiting for its count or its fill (bv.pending): the request
    -- replaces the one before, which would end that click quietly, or change the count its fill works from. Nor while
    -- another window lists another place (an add-on's): asking would list the submarine again under that window. The
    -- read comes first, so the list is as quick as without the column.
    if owned_on then
        if left then owned_ask_reads = math.max(owned_ask_reads or 0, reads_done + 1) end
        if owned_ask_reads ~= nil and reads_done >= owned_ask_reads and buy_read == nil and buy_read_at ~= nil
            and bv.pending == nil and not win.count_busy() and win.place() == win.PLACE_SUB then
            owned_ask_reads = nil
            owned_request = win.request_count(M.id, view)
            owned_asked_seq = select(3, win.counted())
        end
    end
    local narrow = bv.narrow
    if narrow ~= nil and buy_result ~= nil and narrow.cart ~= cart_version then
        for key in pairs(cart) do
            local line = buy_result.lines[key]
            if line ~= nil and not narrow.pids[line.pid] then
                narrow.pids[line.pid] = true
                bv.shown_narrow = nil -- walked again, so the new type's row shows
            end
        end
        narrow.cart = cart_version
    end
    -- The button: greyed while the recipes are read ("working"), could not be ("failed"), no read is shown ("waiting")
    -- or a click waits for its count ("counting"); narrowed, it reads Show all and is never greyed.
    local suggest_shown = "off"
    if narrow ~= nil then
        suggest_shown = "narrow"
    elseif suggest_on then
        local state = materials.state()
        suggest_shown = state == "failed" and "failed" or state ~= "done" and "working"
            or bv.pending ~= nil and "counting" or buy_result ~= nil and "on" or "waiting"
    end
    if bv.suggest_shown ~= suggest_shown then
        local visible = suggest_shown ~= "off"
        if bv.suggest.Visible ~= visible or bv.cart_share == nil then
            bv.suggest.Visible = visible
            bv.suggest.IgnoreLayoutGroups = not visible
            bv.cart_share = visible and M.BUY_SUGGEST_CART_WIDTH or M.BUY_CART_WIDTH
            local button = visible and M.BUY_SUGGEST_BUTTON_WIDTH or M.BUY_BUTTON_WIDTH
            bv.cart_block.RectTransform.RelativeSize = Vector2(bv.cart_share, 1.0)
            bv.clear.RectTransform.RelativeSize = Vector2(button, 1.0)
            bv.confirm.RectTransform.RelativeSize = Vector2(button, 1.0)
            bv.footer.Recalculate()
            bv.cart_fit, bv.footer_version = nil, nil
        end
        if (bv.suggest_shown == "narrow") ~= (suggest_shown == "narrow") then
            bv.suggest.Text = make_raw_lstring(suggest_shown == "narrow" and texts.buy_show_all or texts.buy_suggest)
        end
        bv.suggest.Enabled = suggest_shown == "on" or suggest_shown == "narrow"
        local tips = { on = texts.buy_suggest_tooltip, narrow = texts.buy_show_all_tooltip, failed = texts.buy_suggest_failed,
            working = texts.buy_suggest_working, counting = texts.buy_suggest_counting, waiting = texts.buy_reading, }
        bv.suggest.ToolTip = make_rich_string(tips[suggest_shown] or texts.buy_suggest_tooltip, false)
        bv.suggest_shown = suggest_shown
    end
    if bv.footer_version ~= buy_version or bv.footer_cart ~= cart_version or bv.footer_balance ~= balance_version then
        local quote = buy_result ~= nil and buy.cart_total(cart, buy_result.lines) or { count = 0, total = 0, }
        local line
        if quote.total > balance then
            line = fill_tag(fill(texts.buy_cart_short, quote.count, format_money(quote.total)), "short",
                format_money(quote.total - balance))
        else
            line = fill_tag(fill(texts.buy_cart, quote.count, format_money(quote.total)), "balance", format_money(balance))
        end
        -- Cut to the cart's share of the footer when it does not fit, its whole text as its tooltip.
        if bv.cart_fit == nil then
            ui.set_scale(bv, "cart_text", bv.cart_block, nil)
            local fit = ui.fit_of(bv.cart_block)
            local pad = bv.cart_block.Padding
            fit.width = bv.footer.Rect.Width * bv.cart_share - ((pad ~= nil and ((pad.X or 0) + (pad.Z or 0))) or 0)
            bv.cart_fit, bv.cart_text = fit, nil
        end
        ui.set_fit(bv, "cart_text", bv.cart_block, bv.cart_fit, line, true, true)
        ui.set_enabled(bv, "confirm_on", bv.confirm, quote.count > 0 and quote.total <= balance)
        ui.set_enabled(bv, "clear_on", bv.clear, next(cart) ~= nil)
        bv.footer_version, bv.footer_cart, bv.footer_balance = buy_version, cart_version, balance_version
    end
    if bv.shown_version ~= buy_version or bv.shown_query ~= view.query or bv.shown_category ~= view.category
        or bv.shown_narrow ~= (narrow or false) or bv.shown_pins ~= order_stamp then
        -- Narrowed or widened only (Suggest's click, or Show all): the rows the click changed are still brought up to
        -- date first, then the list is walked again.
        local touched_first = bv.shown_version == buy_version and bv.shown_query == view.query
            and bv.shown_category == view.category and bv.shown_cart ~= cart_version
        bv.shown_version, bv.shown_query, bv.shown_category, bv.shown_cart = buy_version, view.query, view.category,
            cart_version
        bv.shown_narrow = narrow or false
        bv.shown_owned, bv.shown_pins = owned_version, order_stamp
        bv.walk, bv.refresh, bv.need_walk = nil, nil, true
        if touched_first then bv.refresh = { touched = buy_touched, ti = 1, next = 1, done = {}, } end
        buy_touched = {}
    elseif bv.shown_cart ~= cart_version or bv.shown_owned ~= owned_version then
        -- A cart change brings the rows' texts up to date (the item types clicked first); so does a new count or new
        -- desired amounts, for the aboard column (an owned_version that changed is the only thing then).
        bv.shown_cart, bv.shown_owned = cart_version, owned_version
        bv.refresh = { touched = buy_touched, ti = 1, next = 1, done = {}, }
        buy_touched = {}
        bv.dirty = true
    elseif not bv.dirty then
        return
    end
    if bv.refresh ~= nil and step_buy_refresh(bv, texts, deadline, order_groups, order_count) then bv.refresh = nil end
    local walk = bv.walk
    if walk == nil and bv.need_walk then
        walk = { next = 1, shown = 0, placed = {}, keys = {}, n = 0, q = win.manifest.query_key(view.query),
            cat = view.category, mi = 1, groups = order_groups, count = order_count, }
        -- Narrowed, an empty search shows only the view's item types, with Suggest's lines and the ones to fill
        -- no store here sells; a search covers the whole list.
        if narrow ~= nil and walk.q == "" then walk.narrow, walk.info, walk.missing = narrow.pids, narrow.info, narrow.missing end
        bv.walk = walk
        bv.dirty = true
        win.update_category_buttons(view)
    end
    if walk ~= nil then
        walk.built = 0
        local groups, count = walk.groups, walk.count
        local walked = 0
        while walk.next <= count do
            if walked >= win.WALK_PER_FRAME then break end
            if walked > 0 and win.clock() >= deadline then break end
            walked = walked + 1
            local group = groups[walk.next]
            if (walk.narrow == nil or walk.narrow[group.pid]) and win.manifest.matches_key(group, walk.q)
                and win.manifest.matches_category(group, walk.cat) then
                if not walk_buy_group(bv, walk, group, texts, deadline) then break end
                walk.shown = walk.shown + 1
            end
            walk.next = walk.next + 1
        end
        local missing = walk.next > count and walk.missing or nil
        while missing ~= nil and walk.mi <= #missing do
            local m = missing[walk.mi]
            if win.manifest.matches_category(m, walk.cat) then
                local key = "n\1" .. m.pid
                local entry = bv.entries[key]
                if entry == nil then
                    if not may_build(walk, deadline) then break end
                    entry = add_buy_missing(bv, m, texts)
                    bv.entries[key] = entry
                    walk.built = walk.built + 1
                end
                ui.set_fit(entry, "name_text", entry.name, entry.name_fit, m.name)
                ui.set_fit(entry, "info_value", entry.info, entry.info_fit, info_text(texts, m))
                ui.set_fit(entry, "note_value", entry.note, entry.note_fit, texts.buy_not_sold)
                local n = walk.n + 1
                walk.placed[n], walk.keys[n], walk.n = entry.comp, key, n
                walk.shown = walk.shown + 1
            end
            walk.mi = walk.mi + 1
        end
        if walk.next <= count or (missing ~= nil and walk.mi <= #missing) then
            if not bv.layout_full and walk.n > (walk.applied or 0) then ui.append_layout(bv, walk) end
            bv.dirty = true
            return
        end
        local placed, keys = walk.placed, walk.keys
        local skipped = buy_result ~= nil and buy_result.skipped or 0
        if skipped > 0 then
            table.insert(placed, 1, ui.note(bv, fill(texts.partial, skipped), width))
            table.insert(keys, 1, "\3qm_partial")
        elseif walk.applied ~= nil and walk.shown > 0 then
            ui.append_layout(bv, walk)
            bv.layout = table.concat(keys, "\n")
        end
        if walk.shown == 0 and skipped == 0 then
            local tag, message = "qm_buy_empty", texts.buy_empty
            if buy_result == nil then
                tag, message = "qm_buy_reading", texts.buy_reading
                if buy_read_failed then tag, message = "qm_buy_read_failed", texts.buy_read_failed end
            end
            placed[#placed + 1] = ui.placeholder(bv, tag, message, width)
            keys[#keys + 1] = "\2" .. tag
        end
        ui.apply_layout(bv, placed, table.concat(keys, "\n"))
        bv.layout_full = walk.shown > 0
        bv.walk, bv.need_walk = nil, false
    end
    bv.dirty = bv.walk ~= nil or bv.refresh ~= nil
end

-- Reads --------------------------------------------------------------------------------------------------------------

-- Whether two reads' results show the same: the same lines (keys, left, prices, reputation, the multiplayer counts) in
-- the same order, and the same count left out. An item type's name, icon and categories come from its prefab, which
-- never changes within a round.
local function same_result(a, b)
    if a.skipped ~= b.skipped or #a.groups ~= #b.groups then return false end
    for g, ga in ipairs(a.groups) do
        local gb = b.groups[g]
        if ga.pid ~= gb.pid or ga.n_lines ~= gb.n_lines then return false end
        for i = 1, ga.n_lines do
            local x, y = ga.lines[i], gb.lines[i]
            if x.key ~= y.key or x.available ~= y.available or x.price ~= y.price or (x.rep == nil) ~= (y.rep == nil) then
                return false
            end
            if x.rep ~= nil and (x.rep.faction ~= y.rep.faction or x.rep.need ~= y.rep.need) then return false end
            local bx, by = x.bought, y.bought
            if (bx == nil) ~= (by == nil) or (bx ~= nil and (bx[true] ~= by[true] or bx[false] ~= by[false])) then
                return false
            end
        end
    end
    return true
end

-- A new complete read: shown, the categories counted, and the cart cut to it. A read that shows the same as the shown
-- one changes nothing.
local function take_buy_result(result)
    buy_read_failed = false
    if buy_result ~= nil and same_result(buy_result, result) then return end
    buy_result = result
    buy_version = buy_version + 1
    buy_categories = {}
    for _, group in ipairs(result.groups) do
        for flag in pairs(group.categories) do buy_categories[flag] = (buy_categories[flag] or 0) + 1 end
    end
    clamp_cart()
end

local function reset_buy()
    buy_state, buy_ctx, buy_checked, buy_docked = "off", nil, nil, false
    balance, balance_version = 0, balance_version + 1
    plan = nil
    buy_read, buy_result, buy_read_at = nil, nil, nil
    buy_read_failed = false
    buy_version = buy_version + 1
    cart, cart_version = {}, cart_version + 1
    buy_touched = {}
    buy_categories = {}
    buy_where = nil
    buy_box = nil
    narrow_epoch = narrow_epoch + 1
    owned_ask_reads, owned_data, owned_request, owned_failed = nil, nil, nil, nil
    owned_version = owned_version + 1
    order_cache = nil
    note_cache = nil
end

-- Whether a purchase may be made now (buy.status), the player's money and the delivery the setting gives, checked at
-- most every BUY_STATUS_INTERVAL while a window is open and buying is on. The stores changing drops the read shown; a
-- delivery whose multiplayer cap differs cuts the cart. A check that throws is logged once and turns buying off for
-- this load.
local function step_buy_status(now)
    if buy_checked ~= nil and now - buy_checked < M.BUY_STATUS_INTERVAL then return end
    buy_checked = now
    local ok, state, ctx = pcall(buy.status, switch_on(M.BUY_MERCHANT_SETTING))
    local money, new_plan = 0, nil
    if ok and state == "ok" then
        ok, state = pcall(function()
            money = buy.balance(ctx.campaign)
            new_plan = buy.delivery_now(delivery_mode(), ctx.multiplayer)
            return state
        end)
    end
    if not ok then
        log_error_once("Buy.status", state)
        buy.disable()
        state, ctx = "unavailable", nil
    end
    local where = nil
    if ctx ~= nil then
        local ids = {}
        for _, info in ipairs(ctx.stores) do ids[#ids + 1] = tostring(info.Identifier) end
        where = table.concat(ids, "\1")
    end
    if where ~= buy_where then
        buy_where = where
        buy_read, buy_result, buy_read_at = nil, nil, nil
        buy_version = buy_version + 1
    end
    if money ~= balance then
        balance = money
        balance_version = balance_version + 1
    end
    local was_immediate = plan ~= nil and plan.immediate
    plan = new_plan
    buy_state, buy_ctx = state, ctx
    if state == "outpost" then
        if not outpost_ok then
            buy_docked = nil
        else
            local ok_d, docked = pcall(outpost.is_docked_at_outpost)
            if ok_d then
                buy_docked = docked == true
            else
                log_error_once("Buy.docked", docked)
                buy_docked = nil
            end
        end
    else
        buy_docked = false
    end
    if (plan ~= nil and plan.immediate) ~= was_immediate and multiplayer() then
        buy_version = buy_version + 1
        clamp_cart()
    end
end

-- One frame of reading what the stores sell, while a window shows the Buy tab: a read starts at once when there is none
-- yet (the window opened, or a purchase made), else once READ_INTERVAL has passed since the last one ended. It goes on
-- at most buy.ENTRIES_PER_FRAME entries a frame and stops once buy.READ_BUDGET has passed (buy.read_step). A read that
-- throws is logged once, the list says it could not be read, and it is tried again after the same wait. Returns whether
-- this frame read (Suggest's recipe scan runs only in frames that do not).
local function step_buy_read(now)
    if buy_ctx == nil then return false end
    if buy_read == nil then
        if buy_read_at ~= nil and now - buy_read_at < buy.READ_INTERVAL then return false end
        buy_read = buy.new_read(buy_ctx, buy_describe)
    end
    local read = buy_read
    local ok, done = pcall(buy.read_step, read, nil, buy.clock() + buy.READ_BUDGET)
    if not ok then
        log_error_once("Buy.read", done)
        buy_read, buy_read_at = nil, now
        reads_failed = reads_failed + 1
        if buy_result ~= nil or not buy_read_failed then
            buy_result, buy_read_failed = nil, true
            buy_version = buy_version + 1
        end
        return true
    end
    if done then
        take_buy_result(read.result)
        buy_read = nil
        buy_read_at = now
        reads_done = reads_done + 1
    end
    return true
end

-- The delivery setting (a list setting, else a string one), or nil: one not found gives Cargo, said once.
local function find_delivery()
    if ConfigService == nil or SBQ.Package == nil then return nil end
    local why = "not found"
    for _, kind in ipairs({ SettingList ~= nil and SettingList.String or false, SettingBase ~= nil and SettingBase.String or false, }) do
        if kind then
            local ok, has, setting = pcall(function()
                return ConfigService.TryGetConfig(kind, SBQ.Package, M.DELIVERY_SETTING)
            end)
            if ok and has == true and setting ~= nil then return setting end
            if not ok then why = "could not be read (" .. (tostring(has):match("^[^\r\n]*") or "") .. ")" end
        end
    end
    SBQ.log("setting " .. M.DELIVERY_SETTING .. " " .. why .. "; purchases go to the cargo room.")
    return nil
end

-- The spend setting (a range setting, else an int one), or nil: one not found gives SPEND_DEFAULT, said once.
local function find_spend()
    if ConfigService == nil or SBQ.Package == nil then return nil end
    local why = "not found"
    local base = SettingBase or {}
    for _, kind in ipairs({ SettingRangeBase ~= nil and SettingRangeBase.Int32 or false, base.Int32 or false, }) do
        if kind then
            local ok, has, setting = pcall(function()
                return ConfigService.TryGetConfig(kind, SBQ.Package, M.SPEND_SETTING)
            end)
            if ok and has == true and setting ~= nil then return setting end
            if not ok then why = "could not be read (" .. (tostring(has):match("^[^\r\n]*") or "") .. ")" end
        end
    end
    SBQ.log("setting " .. M.SPEND_SETTING .. " " .. why .. "; Suggest spends up to " .. M.SPEND_DEFAULT
        .. "% of your money.")
    return nil
end

-- How many item types with a desired amount above 0 are short in the last complete Manifest count; cached per count
-- and prefs version, never starting a count.
local function below_desired_note(texts)
    if not win.is_amounts_enabled() or win.item_prefs == nil then return "" end
    local rows, rows_by_pid, count_seq, skipped = win.counted()
    if rows == nil or (skipped or 0) > 0 then return "" end
    local ok, pver = pcall(win.item_prefs.version)
    if not ok then return "" end
    if note_cache ~= nil and note_cache.seq == count_seq and note_cache.pver == pver and note_cache.rows == rows
        and note_cache.texts == texts then
        return note_cache.text
    end
    local ok_a, amounts = pcall(win.item_prefs.amounts)
    if not ok_a or type(amounts) ~= "table" then return "" end
    local n = 0
    if next(amounts) ~= nil then
        local rows_by_lower = nil
        for lpid, desired in pairs(amounts) do
            if desired > 0 then
                local row = rows_by_pid ~= nil and rows_by_pid[lpid] or nil
                if row == nil then
                    if rows_by_lower == nil then
                        rows_by_lower = {}
                        for _, r in ipairs(rows) do rows_by_lower[string.lower(r.pid)] = r end
                    end
                    row = rows_by_lower[lpid]
                end
                local total = row ~= nil and row.total or 0
                local empty = row ~= nil and win.manifest.empty_count(row) or 0
                local _, short = win.item_prefs.have_text(total, empty, desired)
                if short then n = n + 1 end
            end
        end
    end
    local formatted = n > 0 and fill(texts.buy_note.short, n) or ""
    note_cache = { seq = count_seq, pver = pver, rows = rows, texts = texts, n = n, text = formatted, }
    return formatted
end

-- The tab (tablet.lua's tab contract) -------------------------------------------------------------------------------

function M.label()
    return get_texts().tab_buy
end

function M.menu_label()
    return get_texts().menu_buy
end

function M.strip_label()
    return get_texts().strip_buy
end

function M.unavailable()
    return get_texts().buy.unavailable
end

-- Every frame: an open yes/no box closes as No once buying is switched off or turned off; with no window open a read in
-- progress is dropped.
function M.tick(any_open)
    if buy_box ~= nil and (not buying_on() or not buy.is_available()) then buy_box.close() end
    if not any_open then buy_read = nil end
end

-- A window opens (none was): the texts and the stores are read again (the cart is kept, cut to the new read).
function M.on_open()
    texts_cache = nil
    buy_result, buy_read_at, buy_checked = nil, nil, nil
    buy_version = buy_version + 1
    -- The window counts afresh (its rows are dropped), so a count is asked for once the stores have been read again.
    -- Set here, not left to buy_render's "left": a window the game hid for a moment (its store or map, the HUD off, a
    -- stun) and shows again is still on this tab, and frame_no stood still meanwhile, so the panel never sees itself leave.
    -- Not before a later one waiting: a multiplayer purchase has the server's round trip to wait for (do_buy).
    owned_ask_reads = math.max(owned_ask_reads or 0, reads_done + 1)
    owned_request, owned_failed = nil, nil
end

M.is_on = buying_on

-- Once a frame while a window is open: hidden while BuyingEnabled is off; greyed with why when no purchase may be made
-- now (step_buy_status).
function M.state(now)
    frame_no = frame_no + 1
    frame_on = buying_on()
    frame_suggest = frame_on and switch_on(M.SUGGEST_SETTING)
    frame_owned = frame_on and switch_on(M.OWNED_SETTING)
    frame_pins = frame_on and switch_on(M.PINS_SETTING)
    if frame_on then
        step_buy_status(now)
    elseif buy_state ~= "off" then
        buy_state, buy_ctx, buy_read, buy_checked, buy_docked = "off", nil, nil, nil, false
    end
    local texts = get_texts()
    local tip = texts.buy[buy_state] or texts.buy.unavailable
    if buy_state == "off" then return "hidden", tip end
    if buy_state == "ok" then return "ok", tip, below_desired_note(texts) end
    local note
    if buy_state == "outpost" then
        if buy_docked == nil then
            note = texts.buy_note.unavailable
        else
            note = buy_docked and texts.buy_note.no_store or texts.buy_note.outpost
        end
    else
        note = texts.buy_note[buy_state] or texts.buy_note.unavailable
    end
    return "greyed", tip, note
end

-- The recipes Suggest needs are read once per load (materials.step), from the first frame the tab is shown with
-- BuySuggest on, in frames that read nothing from the stores (never both in one frame).
function M.read(now, shown)
    local read_frame = false
    if shown then read_frame = step_buy_read(now) else buy_read = nil end
    if shown and frame_suggest and not read_frame then materials.step("Buy.suggest") end
end

function M.build(view)
    return build_buy_panel(view)
end

function M.render(view, bv)
    buy_render(view, bv, frame_suggest, frame_owned, frame_pins)
    return bv.dirty
end

-- The category buttons on this tab: the item types of the shown read with the category; in a view Suggest narrowed,
-- only those it shows (with the common materials no store here sells).
function M.count(flag, view)
    if buy_result == nil then return 0 end
    local bv = view ~= nil and view[M.id] or nil
    local narrow = bv ~= nil and bv.narrow or nil
    if narrow == nil then return buy_categories[flag] or 0 end
    local n = 0
    for pid in pairs(narrow.pids) do
        local group = buy_result.by_pid[pid]
        if group ~= nil and group.categories[flag] then n = n + 1 end
    end
    for _, m in ipairs(narrow.missing) do
        if m.categories[flag] then n = n + 1 end
    end
    return n
end

function M.round_end()
    reset_buy()
end

function M.close_box()
    if buy_box ~= nil and ui.box_open(buy_box.box) then
        buy_box.close()
        return true
    end
    return false
end

-- The Buy tab's state for tests and the console: { state, result, cart, reading, balance, delivery (buy.delivery's),
-- suggest (the recipes' state), spend (Suggest's share of the money), owned_ask (the reads_done the aboard column's
-- count waits for; nil: none wanted), reads (reads_done) }.
function M.get_buy()
    return { state = buy_state, result = buy_result, cart = cart, reading = buy_read ~= nil, balance = balance,
        delivery = plan, suggest = materials.state(), spend = spend_percent(), owned_ask = owned_ask_reads,
        reads = reads_done, }
end

M.pinned_order = buy_order

-- window: the window's module (tablet.lua), loaded and installed. Resets the tab, reaches the purchase's types and
-- statics (a failure is logged once and greys the tab), finds the settings and adds the tab to the window.
function M.install(window)
    win, ui = window, window.ui
    texts_cache = nil
    frame_on, frame_suggest, frame_owned, frame_pins = false, false, false, false
    owned_rows, owned_amounts, owned_stale = nil, nil, false
    reset_buy()
    reads_done, reads_failed = 0, 0
    materials.install(win)
    buy.install(win.try)
    outpost_ok = win.try("Buy.outpost", outpost.install) == true
    switches = win.find_switches(M.SWITCHES, M.SWITCH_DEFAULTS)
    delivery_setting = find_delivery()
    spend_setting = find_spend()
    return win.add_tab(M)
end

return M
