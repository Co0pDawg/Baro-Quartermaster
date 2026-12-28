-- Quartermaster H&H - Outpost: the window's Trade tab (the tab contract at the top of Quartermaster/Lua/tablet.lua).
-- At the crew's own outpost, with a Quartermaster Terminal attached there (site.lua; none needed on the submarine), it
-- arranges several of Home & Harbor's outpost trades at once: the outpost's Wealth and what the cart costs, then a Buy
-- heading and its lines and a Sell heading and its lines, each line the game's own option text ("Food (15 for 4
-- Wealth)", the game's icons, colours and translation), "Have: N" of its good, and a picker (-, +, all, none). Footer:
-- the cart, Clear and Arrange (a yes/no box; Yes runs the game's own trade step once per shipment, one a frame, trade.lua).
-- Prices, the partners and their range are the game's own: nothing of them is written here. Single player only: in
-- multiplayer the lines show and Arrange is greyed. The search box and category column are hidden on this tab (plain = true).
--
-- The game's trades are read from an event instance of the tab's own, built the first time the tab is shown in a
-- round (and after a reload); a build that fails greys the tab until round end, said once. The stock (the Wealth and
-- each good) is read while the tab is shown, at most every STOCK_INTERVAL seconds, and synced with the outpost's items
-- first when the tab is shown, a window opens or a job has ended (a sync whose read fails is tried again at the next
-- read); the goods' names are read once a showing, later reads only their amounts. A stock that cannot be read shows "?"
-- and leaves only the per-line cap (the game's own check still refuses what
-- cannot be paid), said once. Nothing of the DLC is touched until the tab is shown. A job in progress stops, said, at
-- round end, on leaving the outpost, with the setting turned off, in multiplayer, when the tab breaks and when the Lua
-- state stops (cl_reloadlua: the "stop" hook). Loaded by Lua/Autorun/init.lua via dofile. Client-side only.
-- luacheck: read globals Quartermaster QuartermasterOutpost GUI Vector2 LuaUserData ConfigService SettingBase Game
-- luacheck: read globals RichString TextManager Hook

local M = {}

M.id = "trade"
M.name = "Trade"
M.menu_order = 5
M.plain = true
M.SETTING = "OutpostTrade"
-- Seconds between two reads of the stock while the tab is shown.
M.STOCK_INTERVAL = 2
-- Seconds within which the same message again gets a count (" (2)"): GUI.AddMessage drops a text already on screen, and a
-- message stays at most 10 s (GUI.cs:2649).
M.REPEAT_SECONDS = 10
-- The "stop" hook's name (LuaCs calls it as the Lua state stops, cl_reloadlua included, before the packages stop).
M.STOP_HOOK_NAME = "QuartermasterOutpost.trade.stop"
-- Message colours, as the Transfer tab's.
M.MESSAGE_COLOR = { 117, 211, 86, 255, }
M.WARN_COLOR = { 255, 102, 102, 255, }
-- A line's columns (shares of the row): the option's text, "Have", then the picker (0.29, ui.picker).
M.COLUMNS = { name = 0.5, have = 0.16, }
-- The footer: its text and buttons (shares of the panel).
M.FOOTER = { text = 0.5, clear = 0.18, arrange = 0.24, }

-- Module state (reset on install) ------------------------------------------------------------------------------------

local qm, QO, win, ui, shared, site, rules = nil, nil, nil, nil, nil, nil, nil
local own_switch, switch_looked = nil, false -- OutpostTrade, looked up at the first state (nil: missing)
local texts_cache = nil
local frame_ok = false
-- The game's trades (trade.build), or why they could not be read (latched until round end).
local trades, trades_failed = nil, nil
-- The stock: the outpost data static (nil until first read; false once its types were found missing), the last read
-- ({ wealth, have = { [key] = n }, names = { [key] = name } }, nil: unknown) and its version, when it was read (nil:
-- read at the next frame) and whether the next read syncs first (cleared once a synced read succeeded).
local stock_api, stock, stock_version, stock_at, sync_due = nil, nil, 0, nil, true
local stock_fresh = false
local stock_said = false
-- The goods' names read this showing, by resource id (false: none), nil until the next read reads them.
local names_cache = nil
local said_left_out = {}
local cart, cart_version = {}, 0
local box = nil -- the open yes/no box ({ box, close })
local job = nil -- the job running ({ job (trade.new_job) }); round end stops it (M.round_end)
local last_said = nil -- the last message said ({ text, at, n })
local note_w_val, note_w_stock, note_w_texts, note_w_str = nil, nil, nil, nil

-- Helpers -----------------------------------------------------------------------------------------------------------

local function text(tag, fallback)
    return shared.text(win.try, tag, fallback)
end

local function fill(template, values)
    return (template:gsub("%[(%w+)%]", function(name)
        local v = values[name]
        if v == nil then return nil end
        return tostring(v)
    end))
end

-- A message; the same text again within REPEAT_SECONDS gets a count at its end (" (2)"), else the game drops it.
local function say(message, color)
    local now = shared.get_time()
    if last_said ~= nil and last_said.text == message and now - last_said.at < M.REPEAT_SECONDS then
        last_said.n = last_said.n + 1
    else
        last_said = { text = message, n = 1, }
    end
    last_said.at = now
    ui.say(last_said.n > 1 and (message .. " (" .. last_said.n .. ")") or message, color or M.MESSAGE_COLOR)
end

-- An amount as the tab shows it: rounded down, "?" when unknown.
local function shown_number(n)
    if n == nil then return "?" end
    return tostring(math.floor(n + 1e-9))
end

-- A cost as the tab shows it: as it is (4.5 as 4.5, a whole number without decimals), to two decimals.
local function shown_cost(n)
    local r = math.floor(n * 100 + 0.5) / 100
    if r == math.floor(r) then return tostring(math.floor(r)) end
    return tostring(r)
end

local function get_texts()
    if texts_cache == nil then
        texts_cache = {
            tab = text("qmtrade.tab", "Trade"),
            menu_label = text("qmtrade.menulabel", "ARRANGE TRADES"),
            strip_label = text("qmtrade.striplabel", "TRADES"),
            tab_tip = text("qmtrade.tabtip", "Arrange the outpost manager's trades with the neighbouring outposts."),
            own_outpost = text("qmtrade.ownoutpost", "Arranging trades works only at your own outpost."),
            note_own_outpost = text("qmtrade.noteownoutpost", "your own outpost only"),
            note_missing_outpost = text("qmtrade.notemissingoutpost", "needs outpost terminal"),
            note_no_trades = text("qmtrade.notenotrades", "not available"),
            note_wealth = text("qmtrade.notewealth", "Wealth [wealth]"),
            missing_outpost = text("qmoutpost.missingoutpost",
                "Attach a Quartermaster Terminal at the outpost to use this screen."),
            no_trades = text("qmtrade.notrades", "The game's trades could not be read. See the console (F3)."),
            unavailable = text("qmtrade.unavailable",
                "The Trade tab is off until the next load after an error. See the console (F3)."),
            wealth = text("qmtrade.wealth", "Outpost Wealth: [wealth]. The cart costs [cost]."),
            buy = text("qmtrade.buy", "Buy"),
            sell = text("qmtrade.sell", "Sell"),
            have = text("qmtrade.have", "Have: [count]"),
            all = text("qmtrade.all", "All"),
            none = text("qmtrade.none", "None"),
            cart = text("qmtrade.cart", "Buy [buy] for [wealth] Wealth, sell [sell]"),
            clear = text("qmtrade.clear", "Clear"),
            arrange = text("qmtrade.arrange", "Arrange"),
            single_player = text("qmtrade.singleplayer", "Trades can be arranged here in single player only."),
            reading = text("qmtrade.reading", "Reading the game's trades..."),
            box_header = text("qmtrade.boxheader", "Arrange trades"),
            box_text = text("qmtrade.boxtext",
                "Shipments to buy: [buy] for [wealth] Wealth. Shipments to sell: [sell]. Arrange them?"),
            yes = text("qmtrade.yes", "Yes"),
            no = text("qmtrade.no", "No"),
            changed = text("qmtrade.changed", "The cart changed, so nothing was arranged."),
            reloaded = text("qmtrade.reloaded", "The mod was reloaded, so nothing was arranged."),
            done = text("qmtrade.done", "Shipments arranged: [made] of [asked]."),
            stopped_round = text("qmtrade.stoppedround",
                "Trading stopped: the round ended. Shipments arranged: [made] of [asked]."),
            stopped_undocked = text("qmtrade.stoppedundocked",
                "Trading stopped: the submarine left the outpost. Shipments arranged: [made] of [asked]."),
            stopped_reloaded = text("qmtrade.stoppedreloaded",
                "Trading stopped: the mod was reloaded. Shipments arranged: [made] of [asked]."),
            stopped_multiplayer = text("qmtrade.stoppedmultiplayer",
                "Trading stopped: single player only. Shipments arranged: [made] of [asked]."),
            stopped_off = text("qmtrade.stoppedoff",
                "Trading stopped: the Trade tab was turned off. Shipments arranged: [made] of [asked]."),
            stopped_failed = text("qmtrade.stoppedfailed",
                "Trading stopped: an error, see the console (F3). Shipments arranged: [made] of [asked]."),
            stopped_unknown = text("qmtrade.stoppedunknown",
                "Trading stopped: an error (F3). Shipments arranged: [made] of [asked], maybe one more: check the map before retrying."),
            line_name = text("qmtrade.linename", "[dir] [good]"),
            cut = text("qmtrade.cut", "[good]: [why]."),
            why = {
                noseller = text("qmtrade.noseller", "no outpost nearby could sell more"),
                nobuyer = text("qmtrade.nobuyer", "no outpost nearby could buy more"),
                wealth = text("qmtrade.nowealth", "not enough Wealth"),
                stock = text("qmtrade.nostock", "not enough in stock"),
            },
        }
    end
    return texts_cache
end

-- Settings ----------------------------------------------------------------------------------------------------------

local function switch_value()
    return own_switch.Value
end

-- OutpostTrade, looked up once at the first state (the add-on's own package), read live: on when missing or
-- unreadable.
local function trade_on()
    if not switch_looked then
        switch_looked = true
        if ConfigService ~= nil and QO.Package ~= nil and SettingBase ~= nil then
            local ok, has, setting = pcall(function()
                return ConfigService.TryGetConfig(SettingBase.Boolean, QO.Package, M.SETTING)
            end)
            if ok and has == true and setting ~= nil then own_switch = setting end
        end
        if own_switch == nil then QO.log("setting " .. M.SETTING .. " not found; its default is used.") end
    end
    if own_switch == nil then return true end
    local ok, value = pcall(switch_value)
    return not ok or value ~= false
end

-- The game's trades ---------------------------------------------------------------------------------------------------

-- The trades, built once a round (guarded): a failure is said once and greys the tab until round end.
local function ensure_trades()
    if trades ~= nil or trades_failed ~= nil then return trades end
    local ok, built = pcall(rules.build)
    if not ok then
        trades_failed = tostring(built)
        QO.log("the game's trades could not be read: " .. trades_failed)
        return nil
    end
    trades = built
    for _, left in ipairs(built.left_out) do
        if not said_left_out[left.key] then
            said_left_out[left.key] = true
            QO.log("the game's trade " .. left.key .. " was left out: " .. tostring(left.why) .. ".")
        end
    end
    return trades
end

local function wealth_now()
    return stock ~= nil and stock.wealth or nil
end

local function have_now()
    return stock ~= nil and stock.have or nil
end

local function clamp_cart()
    if trades == nil then return end
    if rules.clamp(trades.list, cart, wealth_now(), have_now()) then cart_version = cart_version + 1 end
end

-- A resource's amount (Resource.Amount, through TryGetResource), as trade.amount reads it but without its name; raises
-- as trade.amount does when the resource is missing or has no amount.
local function amount_only(manager, resource)
    local found, r = manager.TryGetResource(resource)
    if found ~= true or r == nil then error("the resource " .. rules.id_text(resource) .. " was not found", 0) end
    local amount = tonumber(r.Amount)
    if amount == nil then error("the resource " .. rules.id_text(resource) .. " has no amount", 0) end
    return amount
end

-- Reads the stock (synced first when sync): the Wealth (the Buy checks' resource) and each line's good, its name only
-- the first time this showing (names_cache). A read that fails leaves "?" and is said once; missing types are not looked
-- for again until a reload. Returns whether it read.
local function read_stock(sync)
    if trades == nil then return end
    local ok, err = pcall(function()
        if stock_api == false then error("its types were not found", 0) end
        if stock_api == nil then
            local ok_open, api = pcall(rules.open_stock)
            if not ok_open then
                stock_api = false
                error(api, 0)
            end
            stock_api = api
        end
        local manager = rules.manager(stock_api)
        if sync then manager.SyncResourcesWithLoadedOutpostItems() end
        local read = { wealth = nil, have = {}, names = {}, }
        local amounts = {}
        local names = names_cache or {}
        local function amount_of(resource, id)
            if amounts[id] == nil then
                local n, name
                if names[id] ~= nil then
                    n = amount_only(manager, resource)
                    name = names[id] or nil
                else
                    n, name = rules.amount(manager, resource)
                    names[id] = name or false
                end
                amounts[id] = { n = n, name = name, }
            end
            return amounts[id]
        end
        for _, t in ipairs(trades.list) do
            if t.dir == "buy" and read.wealth == nil then read.wealth = amount_of(t.resource, t.resource_id).n end
            local resource, id = rules.good_resource(trades, t)
            if resource ~= nil then
                local a = amount_of(resource, id)
                read.have[t.key], read.names[t.key] = a.n, a.name
            end
        end
        stock, names_cache, stock_fresh = read, names, true
    end)
    if not ok then
        stock, stock_fresh = nil, false
        if not stock_said then
            stock_said = true
            QO.log("the outpost's stock could not be read (" .. tostring(err) .. "); the amounts show ?.")
        end
    end
    stock_version = stock_version + 1
    clamp_cart()
    return ok
end

-- A line's option text as the game has it, without tags; "" when the game has none.
local function plain_text(t)
    local plain = ""
    pcall(function() plain = shared.localized_value(TextManager.Get(t.text)) end)
    if plain == t.text then return "" end
    return (qm.core.strip_rich_tags(plain):gsub("%s+", " "):match("^%s*(.-)%s*$"))
end

-- A readable name for a line whose game text is empty ("Buy food").
local function fallback_name(t)
    local texts = get_texts()
    return fill(texts.line_name, { dir = texts[t.dir], good = t.good, })
end

-- A line's good, as the end message names it: the game's name of its resource, else its option text without tags, else
-- the readable name.
local function good_name(t)
    local name = stock ~= nil and stock.names[t.key] or nil
    if type(name) == "string" and name ~= "" then return name end
    local plain = plain_text(t)
    if plain ~= "" then return plain end
    return fallback_name(t)
end

-- The cart -----------------------------------------------------------------------------------------------------------

local function most(t)
    return rules.most(trades.list, cart, wealth_now(), have_now(), t)
end

local function set_qty(t, qty)
    qty = math.max(0, math.min(most(t), qty))
    local new = qty > 0 and qty or nil
    if cart[t.key] == new then return end
    cart[t.key] = new
    cart_version = cart_version + 1
end

local function clear_cart()
    if next(cart) == nil then return end
    cart = {}
    cart_version = cart_version + 1
end

-- The job ------------------------------------------------------------------------------------------------------------

-- The job's end, when one runs (why: nil when done, else "round", "undocked", "reloaded", "multiplayer", "off", "failed"
-- or "unknown"): one message (how many were arranged, each cut-short line's good and why), the cart emptied and the
-- stock read again (synced) at the next frame the tab reads.
local function finish(why)
    local j = job
    job = nil
    if j == nil then return end
    local texts = get_texts()
    local values = { made = j.job.made, asked = j.job.asked, }
    local message = fill(why ~= nil and (texts["stopped_" .. why] or texts.stopped_failed) or texts.done, values)
    local cut = false
    for _, line in ipairs(j.job.lines) do
        if line.cut ~= nil then
            cut = true
            message = message .. " " .. fill(texts.cut, { good = good_name(line.trade), why = texts.why[line.cut], })
        end
    end
    say(message, (why ~= nil or cut) and M.WARN_COLOR or M.MESSAGE_COLOR)
    clear_cart()
    stock_fresh = false
    sync_due, stock_at = true, nil
end

-- One frame of the job: the checks (the same Lua state, single player, the setting on, at the own outpost; round end
-- stops the job itself, M.round_end), then one shipment.
local function step_job()
    if Quartermaster ~= qm or QuartermasterOutpost ~= QO or qm.tablet ~= win then return finish("reloaded") end
    if Game ~= nil and Game.IsMultiplayer == true then return finish("multiplayer") end
    if not trade_on() then return finish("off") end
    if not site.where() then return finish("undocked") end
    if rules.step(job.job) then
        if job.job.failed ~= nil then
            win.log_error_once("Trade.shipment", job.job.failed)
            return finish(job.job.unknown and "unknown" or "failed")
        end
        finish(nil)
    end
end

-- Yes: a job from the cart, while the tab is usable (this frame's state: the setting on, at the own outpost with a
-- terminal there, the trades read) in single player.
local function start_job()
    if trades == nil or job ~= nil or not frame_ok or not trade_on() then return end
    if Game ~= nil and Game.IsMultiplayer == true then return end
    local j = rules.new_job(trades.list, cart)
    if j.asked <= 0 then return end
    job = { job = j, }
end

-- The yes/no box ------------------------------------------------------------------------------------------------------

local function close_box_now()
    if box ~= nil then box.close() end
end

local function confirm()
    if box ~= nil and ui.box_open(box.box) then return end
    if box ~= nil then pcall(function() box.box.Close() end) end
    box = nil
    if Game ~= nil and Game.IsMultiplayer == true then return end
    if trades == nil or job ~= nil then return end
    local cost, buy, sell = rules.totals(trades.list, cart)
    if buy + sell <= 0 then return end
    local texts = get_texts()
    local at_version = cart_version
    local b = GUI.MessageBox(shared.make_rich_string(texts.box_header, false),
        shared.make_rich_string(fill(texts.box_text, { buy = buy, wealth = shown_cost(cost), sell = sell, }), false),
        { shared.make_raw_lstring(texts.yes), shared.make_raw_lstring(texts.no), })
    local pending = { box = b, }
    box = pending
    local function close()
        if box == pending then box = nil end
        pcall(function() b.Close() end)
    end
    pending.close = close
    ui.box_button(b, 1).OnClicked = function()
        -- A box already closed (its window closed, the tab left, the tab broken) does nothing.
        local live = box == pending
        close()
        if not live then return true end
        if Quartermaster ~= qm or QuartermasterOutpost ~= QO or qm.tablet ~= win then
            say(texts.reloaded, M.WARN_COLOR)
            return true
        end
        win.try("Trade.Yes", function()
            if cart_version ~= at_version then
                say(texts.changed, M.WARN_COLOR)
            else
                start_job()
            end
        end)
        return true
    end
    ui.box_button(b, 2).OnClicked = function()
        close()
        return true
    end
end

-- The panel -----------------------------------------------------------------------------------------------------------

local function build_panel(view)
    local texts = get_texts()
    local panel = GUI.LayoutGroup(GUI.RectTransform(Vector2(1.0, 1.0), view.body.RectTransform), false)
    panel.UserData = "qm_trade_panel"
    panel.RelativeSpacing = 0.01
    panel.Stretch = true
    panel.Visible = false
    panel.IgnoreLayoutGroups = true
    local top = ui.footer(panel.RectTransform, "qm_trade_top")
    local wealth_block = ui.footer_text(top, 1.0, "qm_trade_wealth")
    local list = ui.list(panel.RectTransform, Vector2(1.0, 0.82), "qm_trade_list")
    local footer = ui.footer(panel.RectTransform, "qm_trade_footer")
    local cart_block = ui.footer_text(footer, M.FOOTER.text, "qm_trade_cart")
    local clear = ui.footer_button(footer, M.FOOTER.clear, texts.clear, "qm_trade_clear", "Trade.Clear", clear_cart,
        win.try)
    local arrange = ui.footer_button(footer, M.FOOTER.arrange, texts.arrange, "qm_trade_arrange", "Trade.Arrange",
        confirm, win.try)
    top.Recalculate()
    footer.Recalculate()
    panel.Recalculate()
    return { panel = panel, list = list, footer = footer, wealth_block = wealth_block, cart_block = cart_block,
        clear = clear, arrange = arrange, entries = {}, placeholders = {}, layout = nil, width = nil, }
end

-- A heading row ("Buy", "Sell").
local function build_heading(sv, label, dir, width)
    local layout = ui.row(sv.list, width, ui.row_height(), "qm_trade_heading:" .. dir)
    local block = ui.block(layout, 1.0, "qm_trade_heading_text", nil, true)
    block.Text = shared.make_rich_string(label, false)
    layout.Recalculate()
    return layout
end

-- A line: the game's option text as rich text (set once; the readable name when the game's is empty), "Have", the
-- picker.
local function build_line(sv, t, width, texts)
    local layout = ui.row(sv.list, width, ui.row_height(), "qm_trade_row:" .. t.key)
    local entry = { layout = layout, trade = t, }
    entry.name = ui.block(layout, M.COLUMNS.name, "qm_trade_name")
    local plain = plain_text(t)
    local ok = plain ~= "" and pcall(function() entry.name.Text = RichString.Rich(TextManager.Get(t.text)) end)
    if plain == "" then plain = fallback_name(t) end
    if not ok then entry.name.Text = shared.make_rich_string(plain, false) end
    entry.have = ui.block(layout, M.COLUMNS.have, "qm_trade_have", GUI.Alignment.Center)
    local function on_qty(fn)
        return function() set_qty(t, fn(cart[t.key] or 0)) end
    end
    entry.picker = ui.picker(layout, "qm_trade_", texts.all, texts.none, {
        less = on_qty(function(n) return n - 1 end),
        more = on_qty(function(n) return n + 1 end),
        all = on_qty(function() return math.huge end),
        none = on_qty(function() return 0 end),
    }, win.try)
    layout.Recalculate()
    ui.fit_scale(entry, "name", entry.name, plain, 10)
    return entry
end

-- The list: the headings and lines, built again only when the list's width changed (or the trades came).
local function build_list(view, sv, texts)
    local width = sv.list.Content.Rect.Width
    if width <= 0 then width = math.floor(view.frame.Rect.Width * 0.8) end
    local key = tostring(width) .. "\1" .. tostring(trades) .. "\1" .. tostring(trades_failed)
    if sv.list_key == key then return end
    sv.list_key = key
    sv.entries = {}
    local placed, keys = {}, {}
    if trades == nil then
        local tag = trades_failed ~= nil and "qm_trade_failed" or "qm_trade_reading"
        placed[1] = ui.placeholder(sv, tag, trades_failed ~= nil and texts.no_trades or texts.reading, width)
        keys[1] = tag
    else
        for _, dir in ipairs(rules.DIRS) do
            local any = false
            for _, t in ipairs(trades.list) do
                if t.dir == dir then
                    if not any then
                        any = true
                        placed[#placed + 1] = build_heading(sv, texts[dir], dir, width)
                        keys[#keys + 1] = "\2" .. dir
                    end
                    local entry = build_line(sv, t, width, texts)
                    sv.entries[#sv.entries + 1] = entry
                    placed[#placed + 1] = entry.layout
                    keys[#keys + 1] = t.key
                end
            end
        end
    end
    ui.apply_layout(sv, placed, key .. "\n" .. table.concat(keys, "\n"))
    sv.texts_key = nil
end

local function render(view, sv)
    local texts = get_texts()
    build_list(view, sv, texts)
    local running = job ~= nil
    local multiplayer = Game ~= nil and Game.IsMultiplayer == true
    local cost, buy, sell = 0, 0, 0
    if trades ~= nil then cost, buy, sell = rules.totals(trades.list, cart) end
    ui.set_number(sv, "wealth_text", sv.wealth_block, fill(texts.wealth, { wealth = shown_number(wealth_now()),
        cost = shown_cost(cost), }), 20, true)
    ui.set_number(sv, "cart_text", sv.cart_block, fill(texts.cart, { buy = buy, wealth = shown_cost(cost), sell = sell, }),
        20, true)
    ui.set_enabled(sv, "clear_on", sv.clear, not running and buy + sell > 0)
    ui.set_enabled(sv, "arrange_on", sv.arrange, not multiplayer and not running and buy + sell > 0)
    local tip = multiplayer and texts.single_player or ""
    if sv.arrange_tip ~= tip then
        sv.arrange_tip = tip
        sv.arrange.ToolTip = shared.make_rich_string(tip, false)
    end
    local texts_key = table.concat({ cart_version, stock_version, tostring(running), }, "\1")
    if trades ~= nil and sv.texts_key ~= texts_key then
        sv.texts_key = texts_key
        local have = have_now()
        for _, entry in ipairs(sv.entries) do
            local t = entry.trade
            local qty = cart[t.key] or 0
            local top = most(t)
            ui.set_number(entry, "have_text", entry.have, fill(texts.have, { count = shown_number(have ~= nil and have[t.key]
                or nil), }))
            ui.set_number(entry, "qty_text", entry.picker.qty, tostring(qty))
            ui.set_enabled(entry, "less_on", entry.picker.less, not running and qty > 0)
            ui.set_enabled(entry, "none_on", entry.picker.none, not running and qty > 0)
            ui.set_enabled(entry, "more_on", entry.picker.more, not running and qty < top)
            ui.set_enabled(entry, "all_on", entry.picker.all, not running and qty < top)
        end
    end
    return false
end

-- The tab (tablet.lua's tab contract) -----------------------------------------------------------------------------------

function M.label()
    return get_texts().tab
end

function M.menu_label()
    return get_texts().menu_label
end

function M.strip_label()
    return get_texts().strip_label
end

function M.unavailable()
    return get_texts().unavailable
end

M.is_on = trade_on

-- Hidden only with OutpostTrade off; greyed away from the own outpost, without a terminal attached at the outpost, or
-- once the game's trades could not be read; else ok (with Wealth from Manager's status or own stock as note).
function M.state(now)
    frame_ok = false
    if not trade_on() then return "hidden", "" end
    local w = site.frame(now, "trade")
    local texts = get_texts()
    if not w.here then return "greyed", texts.own_outpost, texts.note_own_outpost end
    if not w.found.outpost then return "greyed", texts.missing_outpost, texts.note_missing_outpost end
    if trades_failed ~= nil then return "greyed", texts.no_trades, texts.note_no_trades end
    frame_ok = true
    local w_str, mgr_active = nil, false
    if QO.manager_tab ~= nil and type(QO.manager_tab.menu_wealth) == "function" then
        w_str, mgr_active = QO.manager_tab.menu_wealth()
    end
    local note = ""
    if w_str ~= nil then
        if note_w_val ~= w_str or note_w_texts ~= texts then
            note_w_val, note_w_stock, note_w_texts = w_str, nil, texts
            note_w_str = fill(texts.note_wealth, { wealth = w_str, })
        end
        note = note_w_str
    elseif not mgr_active and stock_fresh and stock ~= nil and stock.wealth ~= nil then
        local sw = stock.wealth
        if note_w_val ~= nil or note_w_stock ~= sw or note_w_texts ~= texts then
            note_w_val, note_w_stock, note_w_texts = nil, sw, texts
            note_w_str = fill(texts.note_wealth, { wealth = shown_number(sw), })
        end
        note = note_w_str
    end
    return "ok", texts.tab_tip, note
end

-- Shown: the trades built (once a round), then the stock read when due (at once, synced first, when the tab was just
-- shown, a window opened or a job ended; a synced read that fails syncs again at the next read). Not shown (the tab
-- left or no longer usable): its yes/no box closed, and the next show syncs and reads the names again. The time it took
-- is the timing line's "trade read"; a frame of the panel's, its "trade draw".
function M.read(now, shown)
    if not shown then
        close_box_now()
        stock_fresh = false
        sync_due, stock_at, names_cache = true, nil, nil
        return
    end
    local started = win.clock()
    if ensure_trades() ~= nil and (stock_at == nil or now - stock_at >= M.STOCK_INTERVAL) then
        stock_at = now
        if read_stock(sync_due) then sync_due = false end
    end
    site.timed("trade read", win.clock() - started)
end

function M.build(view)
    ensure_trades()
    return build_panel(view)
end

function M.render(view, sv)
    local started = win.clock()
    local drawing = render(view, sv)
    site.timed("trade draw", win.clock() - started)
    return drawing
end

-- Every frame: a job in progress takes its frame (one shipment); an open yes/no box closes as No once the tab is no
-- longer usable; with no window open the timing line is said, once (site.windows_closed).
function M.tick(any_open)
    if job ~= nil then step_job() end
    if box ~= nil and (not frame_ok or win.is_tab_broken(M.id)) then close_box_now() end
    if any_open == false then site.windows_closed() end
end

function M.on_open()
    texts_cache = nil
    stock_fresh = false
    sync_due, stock_at, names_cache = true, nil, nil
end

-- A window showing the tab put away or closed: its yes/no box closes as No.
function M.on_close()
    close_box_now()
end

-- Round end: a job in progress stops (said); the round's trades, stock and cart are forgotten.
function M.round_end()
    finish("round")
    close_box_now()
    trades, trades_failed = nil, nil
    stock, stock_at, sync_due, names_cache = nil, nil, true, nil
    stock_fresh = false
    note_w_val, note_w_stock, note_w_texts, note_w_str = nil, nil, nil, nil
    stock_version = stock_version + 1
    cart, cart_version = {}, cart_version + 1
end

-- Escape, or the tab broken (window.is_tab_broken): a job in progress then ends first, with the error message.
function M.close_box()
    if job ~= nil and win.is_tab_broken(M.id) then pcall(finish, "failed") end
    if box ~= nil and ui.box_open(box.box) then
        box.close()
        return true
    end
    return false
end

-- The tab's state for tests and the console.
function M.get_state()
    return { trades = trades, trades_failed = trades_failed, stock = stock, cart = cart, running = job ~= nil,
        job = job ~= nil and job.job or nil, }
end

-- qm: the Quartermaster table; addon: QuartermasterOutpost (its site and trade loaded). Resets the tab; touches no game
-- type and looks nothing up (the setting at the first state, the DLC once the tab is shown).
function M.install(quartermaster, addon)
    qm, QO = quartermaster, addon
    win = qm.tablet
    ui, shared = win.ui, qm.shared
    site, rules = QO.site, QO.trade
    own_switch, switch_looked = nil, false
    texts_cache = nil
    frame_ok = false
    trades, trades_failed = nil, nil
    stock_api, stock, stock_version, stock_at, sync_due = nil, nil, 0, nil, true
    stock_fresh = false
    stock_said, said_left_out, names_cache = false, {}, nil
    cart, cart_version = {}, 0
    box, job, last_said = nil, nil, nil
    note_w_val, note_w_stock, note_w_texts, note_w_str = nil, nil, nil, nil
    -- cl_reloadlua: the old Lua state's think hook is gone with it, so the job in progress is stopped, said, from the
    -- "stop" hook while that state still runs (GUI.AddMessage keeps the message in the game's own list).
    local hooked, why = pcall(function()
        Hook.Add("stop", M.STOP_HOOK_NAME, function()
            local ok, err = pcall(function()
                finish("reloaded")
                close_box_now()
            end)
            if not ok then QO.log("the Trade tab could not stop: " .. tostring(err)) end
        end)
    end)
    if not hooked then
        QO.log("the Trade tab's stop hook could not be added (" .. tostring(why) .. "); a reload mid-job stops it unsaid.")
    end
    return true
end

return M
