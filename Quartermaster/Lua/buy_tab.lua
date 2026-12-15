-- Quartermaster Buy tab: a tab module of the window (tablet.lua's tab contract) that buys from every store at the docked
-- outpost without the store screen (buy.lua: the planning, the reads and the purchase). The Manifest's frame with its
-- search box and category buttons, the list replaced by the Buy panel: one row per item type the stores sell (what the
-- store screen would list, buy.read_step), with its icon and name, how many are left in all and the lowest price, a
-- quantity picker (less, more, all, none) that takes the cheapest store first, and the row's total; under it one line
-- per store selling it, cheapest first, each with its own picker (a type one store sells has its store on the row and
-- no line). A store whose reputation is not met has its line greyed with why. A footer with the cart's count and total,
-- the player's money (or what is short), Clear and Buy. The list is built and brought up to date as the Sell list is:
-- rows built once and kept, at most the window's ROWS_PER_FRAME built and WALK_PER_FRAME item types walked a frame and
-- BUY_FRAME_BUDGET of work done, only changed texts written. BuyingEnabled (off by default) is the master switch, read
-- live; nothing here needs selling or the store feature. Loaded by Lua/Autorun/init.lua from the module list
-- (modules.lua) once the window has loaded; its install adds the tab to the window. Client-side only.
-- luacheck: read globals Quartermaster GUI Vector2 ConfigService SettingBase SettingList

local SBQ = Quartermaster
local shared = SBQ.shared
local buy = dofile(SBQ.Path .. "/Lua/buy.lua")

local M = {}
M.buy = buy

-- The tab's id (its buttons' UserData "qm_tab:buy", the window's view.tab, its panel at view.buy) and the name its
-- errors are logged under ("Buy.render", ...).
M.id = "buy"
M.name = "Buy"
-- The Buy list's work one frame does at most (seconds of the window's clock), after one row at least.
M.BUY_FRAME_BUDGET = 0.003
-- The footer's cart text width (a share of the footer).
M.BUY_CART_WIDTH = 0.56
-- The switches (Config/Settings.xml), read while the game runs. BuyingEnabled is buying's master switch (off by
-- default; one not found counts as off), BuyNeedsMerchant as SellNeedsMerchant is for selling (off by default).
M.BUYING_SETTING = "BuyingEnabled"
M.BUY_MERCHANT_SETTING = "BuyNeedsMerchant"
M.SWITCHES = { M.BUYING_SETTING, M.BUY_MERCHANT_SETTING, }
M.SWITCH_DEFAULTS = { [M.BUYING_SETTING] = false, [M.BUY_MERCHANT_SETTING] = false, }
-- Where bought goods go (buy.DELIVERY_MODES: Cargo, Departure, Me), a list setting; Cargo when not found.
M.DELIVERY_SETTING = "BuyDelivery"
-- Seconds between checks whether a purchase may be made now (buy.status) and of the player's money, while a window is
-- open and buying is on.
M.BUY_STATUS_INTERVAL = 0.5
-- The pickers' buttons are GUIButtonSmall, which draws its label in capitals (forceuppercase) with 10 pixels of
-- padding each side (Content/UI/style.xml:334-346): each is as wide as its label needs at the game's font
-- (GUIStyle.Font: the style names none), BUY_GAP pixels from its neighbours. The quantity is BUY_QTY_WIDTH of a row; the
-- name column takes what the others leave, BUY_NAME_MIN at least.
M.BUY_BUTTON_PAD = 10
M.BUY_GAP = 6
M.BUY_QTY_WIDTH = 0.05
M.BUY_NAME_MIN = 0.08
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
local buy_state, buy_ctx, buy_checked = "off", nil, nil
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
            buy = {
                ok = text("quartermaster.buytab", "Buy from this outpost's stores; the goods go where the settings say."),
                unavailable = text("quartermaster.buyunavailable",
                    "Buying from the window is not available. See the console (F3)."),
                campaign = text("quartermaster.buycampaign", "Buying works only in a campaign."),
                outpost = text("quartermaster.buyoutpost",
                    "Buying works only while the sub is docked at a friendly outpost with a store."),
                merchant = text("quartermaster.buymerchant", "Stand next to a merchant to buy."),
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
                me = text("quartermaster.buywhereme", "They go to your inventory now."),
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
                me = text("quartermaster.buywentme", "They are in your inventory."),
                mixed = text("quartermaster.buywentmixed",
                    "Some are in the cargo room and the rest in your inventory. See the console (F3)."),
                partial = text("quartermaster.buywentpartial",
                    "The cargo room delivery stopped part way, so some may be missing or in your inventory. See the console (F3)."),
            },
            buy_nothing = text("quartermaster.buynothing", "Nothing was bought."),
            buy_failed = text("quartermaster.buyfailed", "The purchase stopped. See the console (F3)."),
            buy_partial = text("quartermaster.buypartial",
                "Bought [count] items for [money], then the purchase stopped. See the console (F3)."),
            buy_not_sent = text("quartermaster.buynotsent",
                "Bought [count] items for [money] here, but the purchase could not be sent to the server. See the console (F3)."),
            buy_changed = text("quartermaster.buychanged", "The cart changed, so nothing was bought. Click Buy again."),
            buy_offer = text("quartermaster.buyoffer", "The offer changed, so nothing was bought. Click Buy again."),
            yes = text("Yes", "Yes"),
            no = text("No", "No"),
            partial = win.get_texts().partial,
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

-- The message after a purchase that bought something: how many, for how much, and where they went.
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
    end
    if summary.error ~= nil then
        log_error_once("Buy", summary.error)
        buy.disable()
        if summary.count <= 0 then
            say(texts.buy_failed)
            return
        end
        say(bought_text(texts, summary, summary.send_failed and texts.buy_not_sent or texts.buy_partial))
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
-- a cart changed since only closes the box and says so.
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
    local list = GUI.ListBox(GUI.RectTransform(Vector2(1.0, 0.9), panel.RectTransform))
    list.UserData = "qm_buy_list"
    ui.keep_bar_space(list)
    local footer = ui.footer(panel.RectTransform, "qm_buy_footer")
    local cart_block = ui.footer_text(footer, M.BUY_CART_WIDTH, "qm_buy_cart")
    local clear = ui.footer_button(footer, 0.2, texts.buy_clear, "qm_buy_clear", "buy.Clear", function()
        if next(cart) ~= nil then
            cart = {}
            cart_version = cart_version + 1
        end
    end, win.try)
    local confirm = ui.footer_button(footer, 0.2, texts.buy_confirm, "qm_buy_confirm", "buy.Confirm", confirm_buy, win.try)
    footer.Recalculate()
    panel.Recalculate()
    return { panel = panel, list = list, footer = footer, cart_block = cart_block, clear = clear, confirm = confirm,
        entries = {}, placeholders = {}, layout = nil, layout_full = false, width = nil, walk = nil, refresh = nil,
        need_walk = false, dirty = false, }
end

-- The columns of a row and of a line, each a share of its width, so a line's sit under its row's: the icon (the
-- row) or an indent (a line), the name or the store, how many are left, the price, the store or why it is greyed, the
-- picker (buy_columns) and the total.
local AVAIL_WIDTH, PRICE_WIDTH, NOTE_WIDTH, TOTAL_WIDTH = 0.07, 0.1, 0.15, 0.1

-- A label's width in pixels on a GUIButtonSmall: its text in capitals at GUIStyle.Font, and the padding. A font that
-- cannot measure counts 10 pixels a character.
local function button_px(label)
    local caps = string.upper(label)
    local ok, x = pcall(function() return GUI.Style.Font.MeasureString(make_raw_lstring(caps)).X end)
    if not ok or type(x) ~= "number" then x = 10 * #caps end
    return x + 2 * M.BUY_BUTTON_PAD
end

-- The columns' shares of a row width pixels wide (the same for a row and a line, so their columns line up): { name,
-- avail, price, note, total, less, qty, more, all, none, gap }. The buttons keep their widths: the name column takes
-- what is left; when that is less than BUY_NAME_MIN, the text columns (left, price, store, total) give up the rest in
-- proportion, so the row is never stretched below its buttons' widths.
local function buy_columns(width, texts)
    local px = math.max(width, 1)
    local cols = { qty = M.BUY_QTY_WIDTH, gap = M.BUY_GAP / px, less = button_px("-") / px, more = button_px("+") / px,
        all = button_px(texts.buy_all) / px, none = button_px(texts.buy_none) / px, avail = AVAIL_WIDTH,
        price = PRICE_WIDTH, note = NOTE_WIDTH, total = TOTAL_WIDTH, }
    local fixed = win.ROW_ICON_SIZE[1] + cols.less + cols.qty + cols.more + cols.all + cols.none + 6 * cols.gap
    local texts_share = AVAIL_WIDTH + PRICE_WIDTH + NOTE_WIDTH + TOTAL_WIDTH
    local room = 1 - fixed - M.BUY_NAME_MIN
    if room < texts_share then
        local k = math.max(room, 0) / texts_share
        cols.avail, cols.price, cols.note, cols.total = AVAIL_WIDTH * k, PRICE_WIDTH * k, NOTE_WIDTH * k, TOTAL_WIDTH * k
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
    if bv.cols == nil then bv.cols = buy_columns(bv.width, texts) end
    return bv.cols
end

-- An item type's row: its icon, name, how many are left in all, the lowest price, its store (one store) or how many
-- stores, its picker for the type as a whole (set_row) and the total of its lines.
local function add_buy_head(bv, pid, icon, texts)
    local cols = columns_of(bv, texts)
    local layout = ui.row(bv.list, bv.width, ui.row_height(), "qm_buy_head:" .. pid)
    local entry = { comp = layout, }
    local icon_size = win.ROW_ICON_SIZE
    if not ui.icon(layout, icon, icon_size, "qm_buy_icon") then ui.block(layout, icon_size[1], "qm_buy_no_icon") end
    entry.name = ui.block(layout, cols.name, "qm_buy_name", GUI.Alignment.CenterLeft, GUI.Style.Font)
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
    return entry
end

-- A store's line of an item type sold by two stores or more.
local function add_buy_line(bv, line, texts)
    local key = line.key
    local cols = columns_of(bv, texts)
    local layout = ui.row(bv.list, bv.width, ui.line_height(), "qm_buy_line:" .. key)
    local entry = { comp = layout, }
    ui.block(layout, win.ROW_ICON_SIZE[1], nil)
    entry.label = ui.block(layout, cols.name, "qm_buy_label")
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

-- A row's texts and buttons; nothing is formatted or written when the read, the texts, the cart and the cap are the
-- ones it last showed. One store: the row carries its line (its store, or why it is greyed, and its text greyed).
local function update_buy_head(entry, group, texts)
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
    ui.set_text(entry, "avail_text", entry.avail, tostring(group.total))
    ui.set_text(entry, "price_text", entry.price, format_money(group.best or group.lowest))
    local store_text = fill(texts.buy_stores, group.n_lines)
    local greyed = false
    if group.n_lines == 1 then
        local line = group.lines[1]
        local why = rep_text(line, texts)
        store_text = why ~= nil and (line.store_name .. ": " .. why) or line.store_name
        greyed = why ~= nil
    end
    ui.set_fit(entry, "store_text", entry.store, entry.store_fit, store_text)
    for _, field in ipairs({ "avail", "price", "store", }) do
        ui.set_enabled(entry, field .. "_on", entry[field], not greyed)
    end
    ui.set_text(entry, "qty_text", entry.qty, tostring(qty))
    ui.set_text(entry, "total_text", entry.total, format_money(money))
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
    ui.set_text(entry, "avail_text", entry.avail, tostring(line.available))
    ui.set_text(entry, "price_text", entry.price, format_money(line.price))
    ui.set_fit(entry, "note_text", entry.note, entry.note_fit, rep_text(line, texts) or "")
    for _, field in ipairs({ "label", "avail", "price", "note", }) do
        ui.set_enabled(entry, field .. "_on", entry[field], not greyed)
    end
    ui.set_text(entry, "qty_text", entry.qty, tostring(qty))
    ui.set_text(entry, "total_text", entry.total, format_money(qty * line.price))
    ui.set_enabled(entry, "less_on", entry.less, qty > 0)
    ui.set_enabled(entry, "none_on", entry.none, qty > 0)
    ui.set_enabled(entry, "more_on", entry.more, qty < max)
    ui.set_enabled(entry, "all_on", entry.all, qty < max)
    entry.shown_version, entry.shown_texts, entry.shown_qty = buy_version, texts, qty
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
    update_buy_head(head, group, texts)
    local n = walk.n + 1
    walk.placed[n], walk.keys[n] = head.comp, head_key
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

-- One frame of bringing the rows' texts up to date after the cart changed: the item types a click changed first, then
-- every other in the list's order, until the frame's budget has passed. Returns whether it is done.
local function step_buy_refresh(bv, texts, deadline)
    local r = bv.refresh
    local groups = buy_result ~= nil and buy_result.groups or {}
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
    while r.next <= #groups do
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

-- Brings the Buy list up to date with the last read, the cart, the search text and the category, as the Sell list
-- is; and the footer with the cart's count and total and the player's money. A new read, search or category starts a
-- walk over the list; a cart change alone only brings the texts up to date, the item types clicked first. Both are
-- spread over frames by BUY_FRAME_BUDGET.
local function buy_render(view, bv)
    local texts = get_texts()
    local deadline = win.clock() + M.BUY_FRAME_BUDGET
    local width = bv.list.Content.Rect.Width
    if width <= 0 then width = math.floor(view.frame.Rect.Width * 0.8) end
    if bv.width ~= width then
        bv.width = width
        bv.entries, bv.placeholders, bv.note, bv.cols = {}, {}, nil, nil
        bv.layout, bv.layout_full, bv.walk, bv.refresh, bv.shown_version = nil, false, nil, nil, nil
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
        ui.set_text(bv, "cart_text", bv.cart_block, line)
        ui.set_enabled(bv, "confirm_on", bv.confirm, quote.count > 0 and quote.total <= balance)
        ui.set_enabled(bv, "clear_on", bv.clear, next(cart) ~= nil)
        bv.footer_version, bv.footer_cart, bv.footer_balance = buy_version, cart_version, balance_version
    end
    if bv.shown_version ~= buy_version or bv.shown_query ~= view.query or bv.shown_category ~= view.category then
        bv.shown_version, bv.shown_query, bv.shown_category, bv.shown_cart = buy_version, view.query, view.category,
            cart_version
        bv.walk, bv.refresh, bv.need_walk = nil, nil, true
        buy_touched = {}
    elseif bv.shown_cart ~= cart_version then
        bv.shown_cart = cart_version
        bv.refresh = { touched = buy_touched, ti = 1, next = 1, done = {}, }
        buy_touched = {}
        bv.dirty = true
    elseif not bv.dirty then
        return
    end
    if bv.refresh ~= nil and step_buy_refresh(bv, texts, deadline) then bv.refresh = nil end
    local walk = bv.walk
    if walk == nil and bv.need_walk then
        walk = { next = 1, shown = 0, placed = {}, keys = {}, n = 0, q = win.manifest.query_key(view.query),
            cat = view.category, }
        bv.walk = walk
        bv.dirty = true
        win.update_category_buttons(view)
    end
    if walk ~= nil then
        walk.built = 0
        local groups = buy_result ~= nil and buy_result.groups or {}
        local walked = 0
        while walk.next <= #groups do
            if walked >= win.WALK_PER_FRAME then break end
            if walked > 0 and win.clock() >= deadline then break end
            walked = walked + 1
            local group = groups[walk.next]
            if win.manifest.matches_key(group, walk.q) and win.manifest.matches_category(group, walk.cat) then
                if not walk_buy_group(bv, walk, group, texts, deadline) then break end
                walk.shown = walk.shown + 1
            end
            walk.next = walk.next + 1
        end
        if walk.next <= #groups then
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
    buy_state, buy_ctx, buy_checked = "off", nil, nil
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
    if (plan ~= nil and plan.immediate) ~= was_immediate and multiplayer() then
        buy_version = buy_version + 1
        clamp_cart()
    end
end

-- One frame of reading what the stores sell, while a window shows the Buy tab: a read starts at once when there is none
-- yet (the window opened, or a purchase made), else once READ_INTERVAL has passed since the last one ended. It goes on
-- at most buy.ENTRIES_PER_FRAME entries a frame and stops once buy.READ_BUDGET has passed (buy.read_step). A read that
-- throws is logged once, the list says it could not be read, and it is tried again after the same wait.
local function step_buy_read(now)
    if buy_ctx == nil then return end
    if buy_read == nil then
        if buy_read_at ~= nil and now - buy_read_at < buy.READ_INTERVAL then return end
        buy_read = buy.new_read(buy_ctx, buy_describe)
    end
    local read = buy_read
    local ok, done = pcall(buy.read_step, read, nil, buy.clock() + buy.READ_BUDGET)
    if not ok then
        log_error_once("Buy.read", done)
        buy_read, buy_read_at = nil, now
        if buy_result ~= nil or not buy_read_failed then
            buy_result, buy_read_failed = nil, true
            buy_version = buy_version + 1
        end
        return
    end
    if done then
        take_buy_result(read.result)
        buy_read = nil
        buy_read_at = now
    end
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

-- The tab (tablet.lua's tab contract) -------------------------------------------------------------------------------

function M.label()
    return get_texts().tab_buy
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
end

-- Once a frame while a window is open: hidden while BuyingEnabled is off; greyed with why when no purchase may be made
-- now (step_buy_status).
function M.state(now)
    frame_on = buying_on()
    if frame_on then
        step_buy_status(now)
    elseif buy_state ~= "off" then
        buy_state, buy_ctx, buy_read, buy_checked = "off", nil, nil, nil
    end
    local texts = get_texts()
    local tip = texts.buy[buy_state] or texts.buy.unavailable
    if buy_state == "off" then return "hidden", tip end
    return buy_state == "ok" and "ok" or "greyed", tip
end

function M.read(now, shown)
    if shown then step_buy_read(now) else buy_read = nil end
end

function M.build(view)
    return build_buy_panel(view)
end

function M.render(view, bv)
    buy_render(view, bv)
    return bv.dirty
end

function M.count(flag)
    if buy_result == nil then return 0 end
    return buy_categories[flag] or 0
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

-- The Buy tab's state for tests and the console: { state, result, cart, reading, balance, delivery (buy.delivery's) }.
function M.get_buy()
    return { state = buy_state, result = buy_result, cart = cart, reading = buy_read ~= nil, balance = balance,
        delivery = plan, }
end

-- window: the window's module (tablet.lua), loaded and installed. Resets the tab, reaches the purchase's types and
-- statics (a failure is logged once and greys the tab), finds the settings and adds the tab to the window.
function M.install(window)
    win, ui = window, window.ui
    texts_cache = nil
    frame_on = false
    reset_buy()
    buy.install(win.try)
    switches = win.find_switches(M.SWITCHES, M.SWITCH_DEFAULTS)
    delivery_setting = find_delivery()
    return win.add_tab(M)
end

return M
