-- Offline tests for the add-on's Trade tab (Quartermaster-Outpost/Lua/trade.lua and trade_tab.lua). Run by
-- tests/run_tests.lua, which passes its harness (h): run_test (it obeys QM_PART), check, eq, the stub world helpers and
-- the paths.
--
-- The world: Quartermaster's stub world (h.qm_world) in a campaign, at the crew's own outpost and docked to it, a
-- Quartermaster Terminal attached at the outpost (a small mirror of tests/outpost_addon.lua's ox_world, whose helpers
-- are local to that file), and Home & Harbor's side as the game has it: the event outpostmanagerconversation (an
-- instance whose action tree holds the eight trades under the manager's conversation, as Content/Events/
-- OutpostManagerConversation.xml nests them), each trade a CheckResourceAction whose Success holds a
-- TryTriggerResourceMissionAction (BinaryOptionAction.cs: Update sets succeeded on its first call only and updates the
-- Success or Failure group after; Reset clears the group below), and the outpost's ResourceManager. The stubs are
-- userdata-like: reading a member an object lacks raises, and succeeded is readable only once made accessible on the
-- object's own type.

return function(h)
    local run_test, check, eq = h.run_test, h.check, h.eq
    local addon_dir = h.addon_dir
    local qm_frame, qm_find, QM_CAT = h.qm_frame, h.qm_find, h.QM_CAT
    local ADDON_LOG = "[Quartermaster H&H - Outpost] "

    local function logs_with(env, needle)
        local out = {}
        for _, line in ipairs(env.logs) do
            if line:find(needle, 1, true) then out[#out + 1] = line end
        end
        return out
    end

    -- The goods as the DLC's conversation prices them (the stub's data only: the mod reads them from the checks).
    local GOODS = {
        { good = "food", res = "food", buy = 4, sell = 15, name = "Food", icon = "drumstick", },
        { good = "weapons", res = "goods_military", buy = 10, sell = 15, name = "Military Supplies", icon = "gun", },
        { good = "essentials", res = "goods_essentials", buy = 10, sell = 15, name = "Essentials", icon = "supply", },
        { good = "ore", res = "goods_mining", buy = 5, sell = 10, name = "Ores and Minerals", icon = "mineral", },
    }
    local ORDER = { "buyfood", "buyweapons", "buyessentials", "buyore", "sellfood", "sellweapons", "sellessentials",
        "sellore", }
    local CHECK_CLASS = "HomeAndHarbor.CheckResourceAction"
    local TRADE_CLASS = "HomeAndHarbor.TryTriggerResourceMissionAction"
    local BINARY = "Barotrauma.BinaryOptionAction"
    local CONVERSATION = "Barotrauma.ConversationAction"
    local TR_TYPES = {}
    for _, name in ipairs({ "Barotrauma.EventSet", "Barotrauma.EventPrefab", "Barotrauma.Event",
        "Barotrauma.ScriptedEvent", "Barotrauma.EventManager", "Barotrauma.EventAction",
        "Barotrauma.EventAction+SubactionGroup", CONVERSATION, "Barotrauma.ConversationAction+OptionActionGroup",
        BINARY, CHECK_CLASS, TRADE_CLASS, "HomeAndHarbor.PersistentOutpostData", "HomeAndHarbor.ResourceManager",
        "HomeAndHarbor.Resource", }) do
        TR_TYPES[name] = true
    end

    local function identifier(value)
        return { _clr_type = "Barotrauma.Identifier", Value = value, }
    end

    -- A userdata-like object: raw fields as given; a missing member raises; succeeded (kept in _s) only once made
    -- accessible on the object's own type (W.exposed).
    local function userdata(W, obj)
        return setmetatable(obj, {
            __index = function(t, key)
                if key == "succeeded" then
                    if not W.exposed[rawget(t, "_clr_type")] then error("Cannot access field succeeded", 0) end
                    return rawget(t, "_s")
                end
                error("Cannot access field " .. tostring(key), 0)
            end,
        })
    end

    local function conversation(W, options)
        return userdata(W, { _clr_type = CONVERSATION, Options = options, })
    end

    local function option(text, actions)
        return { _clr_type = "Barotrauma.ConversationAction+OptionActionGroup", Text = text, Actions = actions or {}, }
    end

    -- One trade: its check and trade, as the XML nests them (o: condition, an extra option of the same text).
    local function make_trade(W, dir, g, o)
        o = o or {}
        local key = dir .. g.good
        local thr = dir == "buy" and g.buy or g.sell
        local res = dir == "buy" and "wealth" or g.res
        local trade = userdata(W, { _clr_type = TRADE_CLASS, _clr_bases = { [BINARY] = true, },
            CreateUnlockNotification = true, Success = { Actions = { conversation(W, {}), }, },
            Failure = { Actions = { conversation(W, {}), }, }, })
        local ck = userdata(W, { _clr_type = CHECK_CLASS, _clr_bases = { [BINARY] = true, },
            Resource = identifier(res), Condition = o.condition or ("gte " .. thr),
            Success = { Actions = { trade, }, }, Failure = { Actions = { conversation(W, {}), }, }, })
        trade.Reset = function(flag)
            W.calls[#W.calls + 1] = "treset:" .. key .. ":" .. tostring(flag)
            rawset(trade, "_s", nil)
        end
        trade.Update = function(_dt)
            W.calls[#W.calls + 1] = "trade:" .. key
            if rawget(trade, "_s") ~= nil then
                -- The group after the trade: a conversation the tab must never reach.
                W.conversations = W.conversations + 1
                return
            end
            if (W.partners[key] or 0) > 0 then
                W.partners[key] = W.partners[key] - 1
                if dir == "buy" then
                    W.amounts.wealth = W.amounts.wealth - thr
                else
                    W.amounts[res] = W.amounts[res] - thr
                end
                rawset(trade, "_s", true)
            else
                rawset(trade, "_s", false)
            end
        end
        ck.Reset = function(flag)
            W.calls[#W.calls + 1] = "reset:" .. key .. ":" .. tostring(flag)
            rawset(ck, "_s", nil)
            trade.Reset(flag)
        end
        ck.Update = function(dt)
            W.calls[#W.calls + 1] = "check:" .. key
            if rawget(ck, "_s") ~= nil then
                local group = rawget(ck, "_s") and ck.Success or ck.Failure
                group.Actions[1].Update(dt)
                return
            end
            if W.check_answer ~= nil then
                rawset(ck, "_s", W.check_answer)
                return
            end
            rawset(ck, "_s", (W.amounts[res] or 0) >= thr)
        end
        -- o.shape: a trade of another shape (nocheck, notrade, noresource, unreadable, nonotify).
        if o.shape == "notrade" then ck.Success = { Actions = {}, } end
        if o.shape == "noresource" then ck.Resource = identifier("") end
        if o.shape == "unreadable" then rawset(ck, "_clr_type", "HomeAndHarbor.CheckOther") end
        if o.shape == "nonotify" then
            rawset(trade, "CreateUnlockNotification", nil)
            getmetatable(trade).__newindex = function(_, field) error("Cannot set field " .. tostring(field), 0) end
        end
        W.checks[key], W.trades[key] = ck, trade
        return option("outpostmanagermenu.trade." .. key, o.shape == "nocheck" and {} or { ck, })
    end

    -- The event instance: the manager's conversation (collect, then Trade: Buy and Sell, each with its four options and
    -- a never-mind, then an expedition check), as the DLC's XML nests them. o.condition = { [key] = condition },
    -- o.drop = { [key] = true } (option missing), o.twice = { [key] = true }, o.shape = { [key] = make_trade's shape }.
    local function make_event(W, o)
        o = o or {}
        local function dir_options(dir)
            local out = {}
            for _, g in ipairs(GOODS) do
                local key = dir .. g.good
                if not (o.drop or {})[key] then
                    out[#out + 1] = make_trade(W, dir, g, { condition = (o.condition or {})[key],
                        shape = (o.shape or {})[key], })
                    if (o.twice or {})[key] then out[#out + 1] = option("outpostmanagermenu.trade." .. key, {}) end
                end
            end
            out[#out + 1] = option("outpostmanagermenu.trade.nevermind", {})
            return out
        end
        local expedition = userdata(W, { _clr_type = CHECK_CLASS, _clr_bases = { [BINARY] = true, },
            Resource = identifier("wealth"), Condition = "gte 15", Success = { Actions = {}, }, Failure = { Actions = {}, }, })
        local trade_menu = conversation(W, {
            option("outpostmanagermenu.trade.buy", { conversation(W, dir_options("buy")), }),
            option("outpostmanagermenu.trade.sell", { conversation(W, dir_options("sell")), }),
            option("outpostmanagermenu.trade.nevermind", {}),
        })
        local main = conversation(W, {
            option("outpostmanagermenu.collectmoney", {}),
            option("outpostmanagermenu.trade", { trade_menu, }),
            option("outpostmanagermenu.expedition", { expedition, }),
        })
        return userdata(W, { _clr_type = "Barotrauma.ScriptedEvent",
            Actions = { userdata(W, { _clr_type = "Barotrauma.WaitAction", }), main, }, })
    end

    -- The world. opts: mp (multiplayer), no_terminal, event (make_event's options), trade_setting (OutpostTrade's
    -- value; "missing": not there).
    local function tr_world(opts)
        opts = opts or {}
        Quartermaster, QuartermasterOutpost = nil, nil
        local env = h.new_env({ multiplayer = opts.mp == true, })
        local W = h.qm_world(env)
        W.env = env
        for i = #W.sub_items, 1, -1 do
            if W.sub_items[i] ~= W.tablet then table.remove(W.sub_items, i) end
        end
        local main = Submarine.MainSub
        main.ID, main.Info = 1, { Type = "Player", }
        W.tablet.Submarine = main
        local outpost = { _clr_type = "Barotrauma.Submarine", ID = 900, TeamID = "Team1", Info = { Type = "Outpost", }, }
        W.outpost, W.outpost_items = outpost, {}
        outpost.GetItems = function()
            local list = {}
            for _, it in ipairs(W.outpost_items) do list[#list + 1] = it end
            return h.make_iter(list)
        end
        W.docked = true
        main.GetConnectedSubs = function()
            if W.docked then return h.make_iter({ main, outpost, }) end
            return h.make_iter({ main, })
        end
        env.level.IsLoadedTeam1Outpost = true
        env.level.Loaded = { _clr_type = "Barotrauma.Level", StartOutpost = outpost, }
        W.location = { _clr_type = "Barotrauma.Location", Name = "Home", }
        Game.GameSession.Campaign = { _clr_type = "Barotrauma.SinglePlayerCampaign", Map = { CurrentLocation = W.location, }, }
        Game.GameSession.EventManager = { RandomSeed = 1234, }
        -- A terminal attached at the outpost.
        if not opts.no_terminal then
            local p = W.P.quartermasterterminal or W.prefab("quartermasterterminal", "Quartermaster Terminal",
                QM_CAT.Equipment)
            W.P.quartermasterterminal = p
            local hold = { _clr_type = "Barotrauma.Items.Components.Holdable",
                _clr_bases = { ["Barotrauma.Items.Components.Pickable"] = true, }, Attachable = true, Attached = true, }
            local it = W.item(p, { hold, }, { quality = 0, })
            table.remove(W.sub_items, #W.sub_items)
            it.Submarine = outpost
            W.outpost_items[#W.outpost_items + 1] = it
        end
        -- The add-on's settings.
        W.addon_pkg = { Name = "Quartermaster H&H - Outpost", }
        W.addon_settings = {
            OutpostTransfer = { _kind = "bool", Value = true, },
            OutpostTrade = { _kind = "bool", Value = opts.trade_setting ~= false, },
            OutpostKeep = { _kind = "listString", Value = "Normal", },
        }
        if opts.trade_setting == "missing" then W.addon_settings.OutpostTrade = nil end
        W.setting_asks = 0
        local real_get = ConfigService.TryGetConfig
        ConfigService.TryGetConfig = function(kind, package, name)
            if package == W.addon_pkg then
                if name == "OutpostTrade" then W.setting_asks = W.setting_asks + 1 end
                local setting = W.addon_settings[name]
                if setting == nil or kind == nil or kind._kind ~= setting._kind then return false, nil end
                return true, setting
            end
            return real_get(kind, package, name)
        end
        -- Home & Harbor: the types (W.missing_types: those not found), the event, the stock.
        W.registered, W.exposed, W.missing_types, W.register_asks = {}, {}, {}, {}
        W.calls, W.conversations, W.instances, W.syncs = {}, 0, 0, 0
        W.checks, W.trades = {}, {}
        W.amounts = { wealth = 50, food = 40, goods_military = 20, goods_essentials = 0, goods_mining = 35, }
        W.names = { wealth = "Wealth", food = "Food", goods_military = "Military Supplies",
            goods_essentials = "Essentials", goods_mining = "Ores and Minerals", }
        W.partners = {}
        for _, key in ipairs(ORDER) do W.partners[key] = 10 end
        W.event = make_event(W, opts.event)
        local real_register, real_expose = LuaUserData.RegisterType, LuaUserData.MakeFieldAccessible
        LuaUserData.RegisterType = function(name)
            if TR_TYPES[name] then
                W.register_asks[name] = (W.register_asks[name] or 0) + 1
                if W.missing_types[name] then error("unknown type " .. name, 0) end
                W.registered[name] = true
                return { _type_name = name, _trade = true, }
            end
            return real_register(name)
        end
        LuaUserData.MakeFieldAccessible = function(desc, field)
            if desc._trade then
                assert(field == "succeeded", "only succeeded is made accessible")
                W.exposed[desc._type_name] = true
                return
            end
            return real_expose(desc, field)
        end
        W.prefab_ev = { _clr_type = "Barotrauma.EventPrefab", }
        W.prefab_ev.CreateInstance = function(seed)
            W.instances = W.instances + 1
            W.seed = seed
            if W.instance_fails then return nil end
            return W.event
        end
        env.statics["Barotrauma.EventSet"] = {
            GetEventPrefab = function(id)
                W.prefab_asks = (W.prefab_asks or 0) + 1
                assert(type(id) == "table" and id._clr_type == "Barotrauma.Identifier", "GetEventPrefab: an Identifier")
                if id.Value ~= "outpostmanagerconversation" or W.no_prefab then return nil end
                return W.prefab_ev
            end,
        }
        W.manager = {
            SyncResourcesWithLoadedOutpostItems = function()
                W.sync_tries = (W.sync_tries or 0) + 1
                if W.sync_raise then error("simulated sync failure", 0) end
                W.syncs = W.syncs + 1
            end,
            -- TryGetResource(Identifier, out Resource): MoonSharp returns the flag, then the out value (true and the
            -- resource; false and nil when missing), as probed on the installed MoonSharp with HomeAndHarborClient.dll.
            TryGetResource = function(id)
                assert(type(id) == "table" and id._clr_type == "Barotrauma.Identifier", "TryGetResource: an Identifier")
                if W.stock_raise then error("simulated TryGetResource failure", 0) end
                local n = W.amounts[id.Value]
                if n == nil then return false, nil end
                return true, { Amount = n, DisplayName = RawLString(W.names[id.Value]), }
            end,
        }
        env.statics["HomeAndHarbor.PersistentOutpostData"] = {
            GetPersistentOutpostData = function(location)
                assert(location == W.location, "the current location")
                return { ResourceManager = W.manager, }
            end,
        }
        -- The trade options' texts as the DLC's English has them.
        for _, g in ipairs(GOODS) do
            for _, dir in ipairs({ "buy", "sell", }) do
                local amount = g.good == "ore" and 10 or 15
                env.localized_table["outpostmanagermenu.trade." .. dir .. g.good] = "‖color:gui.orange‖‖icon:" .. g.icon
                    .. "‖ " .. g.name .. "‖end‖ (" .. amount .. " for " .. g.buy .. " ‖color:gui.orange‖‖icon:coins‖ Wealth‖end‖)"
            end
        end
        W.load_addon = function()
            local chunk = assert(loadfile(addon_dir .. "/Lua/Autorun/init.lua"))
            chunk(addon_dir, { Package = W.addon_pkg, Name = W.addon_pkg.Name, Path = addon_dir, })
        end
        if opts.load ~= false then
            env.load_mod()
            W.load_addon()
        end
        return W
    end

    local function tab() return QuartermasterOutpost.trade_tab end

    local function frames(W, n)
        for _ = 1, n or 1 do qm_frame(W.env) end
    end

    -- The tablet's window showing the Trade tab.
    local function tr_open(W)
        frames(W, 5)
        local view = h.qm_tablet_view(W)
        assert(view ~= nil, "no tablet window")
        local button = qm_find(view.root, "qm_tab:trade")
        assert(button ~= nil, "no Trade tab button")
        button.OnClicked()
        frames(W, 2)
        return view, view.trade
    end

    local function entry_of(sv, key)
        for _, e in ipairs(sv.entries) do
            if e.trade.key == key then return e end
        end
        return nil
    end

    local function click(sv, key, what, times)
        local e = entry_of(sv, key)
        assert(e ~= nil, "no line " .. key)
        for _ = 1, times or 1 do e.picker[what].OnClicked() end
    end

    local function last_message(W)
        local m = W.env.messages[#W.env.messages]
        return m ~= nil and m.text or nil
    end

    local function warned(W)
        local m = W.env.messages[#W.env.messages]
        return m ~= nil and m.color ~= nil and m.color.R == 255 and m.color.G == 102
    end

    -- Arrange clicked, then Yes, then frames until the job has ended (at most n).
    local function arrange(W, sv, n)
        sv.arrange.OnClicked()
        local box = W.env.message_boxes[#W.env.message_boxes]
        assert(box ~= nil, "no yes/no box")
        box.Buttons[1].OnClicked()
        for _ = 1, n or 60 do
            if not tab().get_state().running then break end
            qm_frame(W.env)
        end
        return box
    end

    -- The calls of the job's shipments, one string each ("reset(false),check,trade" or "reset(false),check").
    local function shipments(W)
        local out, cur = {}, nil
        for _, c in ipairs(W.calls) do
            local what, key, flag = c:match("^(%a+):(%a+):?(%a*)$")
            if what == "reset" then
                cur = { key = key, parts = { "reset(" .. flag .. ")", }, }
                out[#out + 1] = cur
            elseif what ~= "treset" and cur ~= nil then
                cur.parts[#cur.parts + 1] = what .. (key ~= cur.key and ("@" .. key) or "")
            end
        end
        local text = {}
        for _, s in ipairs(out) do text[#text + 1] = s.key .. "=" .. table.concat(s.parts, ",") end
        return table.concat(text, " ")
    end

    run_test("TR1 the trades: read from an event instance of the tab's own, built once when the tab is first shown (not "
        .. "at install or while hidden), the eight options found under the manager's conversation in shown order, each "
        .. "threshold and resource from its check, succeeded made readable on all three types, no unlock popups",
        function()
        local W = tr_world()
        eq("TR1 the Trade tab installed", tab() ~= nil, true)
        eq("TR1 one load line, nothing else", #logs_with(W.env, ADDON_LOG), 1)
        eq("TR1 the setting not looked up at install", W.setting_asks, 0)
        frames(W, 5)
        eq("TR1 the setting looked up once at the first state", W.setting_asks, 1)
        eq("TR1 nothing of the DLC touched before the tab is shown", next(W.registered), nil)
        eq("TR1 no event made before", W.instances, 0)
        local _, sv = tr_open(W)
        local st = tab().get_state()
        eq("TR1 one instance made", W.instances, 1)
        eq("TR1 its seed the event manager's", W.seed, 1234)
        local keys, shape = {}, {}
        for _, t in ipairs(st.trades.list) do
            keys[#keys + 1] = t.key
            shape[#shape + 1] = t.key .. ":" .. t.resource_id .. ">=" .. t.threshold
        end
        eq("TR1 the eight trades in shown order", table.concat(keys, ","), table.concat(ORDER, ","))
        eq("TR1 thresholds and resources from the checks", table.concat(shape, " "),
            "buyfood:wealth>=4 buyweapons:wealth>=10 buyessentials:wealth>=10 buyore:wealth>=5 sellfood:food>=15 "
            .. "sellweapons:goods_military>=15 sellessentials:goods_essentials>=15 sellore:goods_mining>=10")
        for _, key in ipairs(ORDER) do
            eq("TR1 " .. key .. ": its check and trade", tostring(st.trades.by_key[key].check == W.checks[key]) .. "/"
                .. tostring(st.trades.by_key[key].trade == W.trades[key]), "true/true")
            eq("TR1 " .. key .. ": no unlock popup", W.trades[key].CreateUnlockNotification, false)
        end
        eq("TR1 succeeded readable on the three types", tostring(W.exposed[BINARY]) .. "/" .. tostring(W.exposed[CHECK_CLASS])
            .. "/" .. tostring(W.exposed[TRADE_CLASS]), "true/true/true")
        eq("TR1 nothing updated by reading", #W.calls, 0)
        -- The lines: headings, then the game's own option texts as rich text.
        eq("TR1 the list", sv.layout:gsub("^[^\n]*\n", ""), "\2buy\nbuyfood\nbuyweapons\nbuyessentials\nbuyore\n\2sell\n"
            .. "sellfood\nsellweapons\nsellessentials\nsellore")
        local food = entry_of(sv, "buyfood")
        eq("TR1 the option's text, rich", food.name.Text.NestedStr.Value,
            "‖color:gui.orange‖‖icon:drumstick‖ Food‖end‖ (15 for 4 ‖color:gui.orange‖‖icon:coins‖ Wealth‖end‖)")
        check("TR1 shown without its tags", food.name.Text.SanitizedValue:find("Food (15 for 4", 1, true) ~= nil,
            food.name.Text.SanitizedValue)
        -- Shown again, more frames, another window opened: still the one instance.
        frames(W, 10)
        W.env.advance(W.env.now + 5)
        frames(W, 5)
        eq("TR1 the instance kept", W.instances, 1)
        -- Round end: built again the next time it is shown.
        Quartermaster.tablet.round_end()
        frames(W, 3)
        local view = h.qm_tablet_view(W)
        qm_find(view.root, "qm_tab:trade").OnClicked()
        frames(W, 2)
        eq("TR1 a new round: a new instance", W.instances, 2)
        eq("TR1 nothing logged", #h.qm_tablet_logs(W.env), 0)
    end)

    run_test("TR2 where it shows: hidden with its setting off or away from the own outpost, greyed without a terminal "
        .. "attached at the outpost (none needed aboard), the setting read live, missing counts as on", function()
        local W = tr_world({ no_terminal = true, })
        local site = QuartermasterOutpost.site
        local function state()
            local s, tip = tab().state(W.env.now)
            site.place.state(W.env.now)
            return s, tip
        end
        local function settle()
            for _ = 1, 5 do
                W.env.advance(W.env.now + 1.1)
                state()
            end
        end
        settle()
        local s, tip = state()
        eq("TR2 no terminal: greyed", s, "greyed")
        eq("TR2 why", tip, "Attach a Quartermaster Terminal at the outpost to use this screen.")
        W = tr_world()
        site = QuartermasterOutpost.site
        settle()
        eq("TR2 a terminal at the outpost, none aboard: ok", (state()), "ok")
        W.addon_settings.OutpostTrade.Value = false
        eq("TR2 setting off: hidden", (state()), "hidden")
        W.addon_settings.OutpostTrade.Value = true
        eq("TR2 on again: ok", (state()), "ok")
        W.docked = false
        settle()
        local su, tipu, noteu = tab().state(W.env.now)
        eq("TR2 undocked: greyed", su .. "/" .. tostring(noteu), "greyed/your own outpost only")
        eq("TR2 undocked why", tipu, "Arranging trades works only at your own outpost.")
        W.docked = true
        W.env.level.IsLoadedTeam1Outpost = false
        settle()
        local sa, tipa, notea = tab().state(W.env.now)
        eq("TR2 another outpost: greyed", sa .. "/" .. tostring(notea), "greyed/your own outpost only")
        eq("TR2 another outpost why", tipa, "Arranging trades works only at your own outpost.")
        W.env.level.IsLoadedTeam1Outpost = true
        settle()
        eq("TR2 back: ok", (state()), "ok")
        W = tr_world({ trade_setting = "missing", })
        site = QuartermasterOutpost.site
        settle()
        eq("TR2 setting missing: on", (state()), "ok")
        eq("TR2 setting missing: said once", #logs_with(W.env, ADDON_LOG .. "setting OutpostTrade not found; its default "
            .. "is used."), 1)
    end)

    run_test("TR3 the lines: Wealth and the cart's cost, Have per good (a Buy line its good's), the picker's most: Buy "
        .. "lines share the Wealth, a Sell line its good over its threshold, both at most 20; the footer", function()
        local W = tr_world()
        local _, sv = tr_open(W)
        eq("TR3 the Wealth line", sv.wealth_text, "Outpost Wealth: 50. The cart costs 0.")
        local have = {}
        for _, key in ipairs(ORDER) do have[#have + 1] = entry_of(sv, key).have_text end
        eq("TR3 Have", table.concat(have, ","), "Have: 40,Have: 20,Have: 0,Have: 35,Have: 40,Have: 20,Have: 0,Have: 35")
        -- Buy food: all = 50 / 4 = 12; then weapons can take the rest, (50 - 48) / 10 = 0.
        click(sv, "buyfood", "all")
        frames(W)
        eq("TR3 food all: 12", tab().get_state().cart.buyfood, 12)
        eq("TR3 the cost", sv.wealth_text, "Outpost Wealth: 50. The cart costs 48.")
        eq("TR3 weapons: none left", entry_of(sv, "buyweapons").picker.more.Enabled, false)
        click(sv, "buyweapons", "more")
        eq("TR3 weapons: + does nothing", tab().get_state().cart.buyweapons, nil)
        click(sv, "buyfood", "less", 3)
        click(sv, "buyweapons", "all")
        frames(W)
        eq("TR3 food 9 (36), weapons (50 - 36) / 10 = 1", tostring(tab().get_state().cart.buyfood) .. "/"
            .. tostring(tab().get_state().cart.buyweapons), "9/1")
        eq("TR3 food can grow to (50 - 10) / 4 = 10", entry_of(sv, "buyfood").picker.more.Enabled, true)
        -- Sell: food 40 / 15 = 2; ore 35 / 10 = 3; essentials none.
        click(sv, "sellfood", "all")
        click(sv, "sellore", "all")
        click(sv, "sellessentials", "all")
        frames(W)
        local cart = tab().get_state().cart
        eq("TR3 sell food 2, ore 3, essentials none", tostring(cart.sellfood) .. "/" .. tostring(cart.sellore) .. "/"
            .. tostring(cart.sellessentials), "2/3/nil")
        eq("TR3 the footer", sv.cart_text, "Buy 10 for 46 Wealth, sell 5")
        eq("TR3 Arrange on", sv.arrange.Enabled, true)
        -- At most 20 a line: a rich outpost.
        sv.clear.OnClicked()
        W.amounts.wealth, W.amounts.food = 1000, 1000
        W.env.advance(W.env.now + 3)
        frames(W, 2)
        click(sv, "buyfood", "all")
        click(sv, "sellfood", "all")
        frames(W)
        eq("TR3 the cap", tostring(tab().get_state().cart.buyfood) .. "/" .. tostring(tab().get_state().cart.sellfood),
            "20/20")
        sv.clear.OnClicked()
        frames(W)
        eq("TR3 Clear empties the cart", next(tab().get_state().cart), nil)
        eq("TR3 Arrange greyed with nothing picked", sv.arrange.Enabled, false)
        eq("TR3 nothing updated by the picker", #W.calls, 0)
        eq("TR3 nothing logged", #h.qm_tablet_logs(W.env), 0)
    end)

    run_test("TR4 Arrange: the box names the shipments and the Wealth; Yes runs one shipment a frame, Buy lines first in "
        .. "shown order, each the check reset and updated once and then the trade updated once; 'no partner' and 'short' "
        .. "end only their line; one message naming what was cut and why; the cart emptied; the stock synced again",
        function()
        local W = tr_world()
        W.amounts.wealth = 30
        local _, sv = tr_open(W)
        click(sv, "buyfood", "more", 2)
        click(sv, "buyore", "more", 2)
        click(sv, "sellfood", "more", 2)
        click(sv, "sellore", "more", 2)
        frames(W)
        -- Since the read: one food partner left, and 12 Wealth: 4 for food (the second finds no partner), 5 for ore, then
        -- 3 left: short for the second ore.
        W.partners.buyfood = 1
        W.amounts.wealth = 12
        local syncs = W.syncs
        sv.arrange.OnClicked()
        local box = W.env.message_boxes[#W.env.message_boxes]
        eq("TR4 the box", box.text.SanitizedValue, "Shipments to buy: 4 for 18 Wealth. Shipments to sell: 4. Arrange them?")
        box.Buttons[1].OnClicked()
        eq("TR4 nothing at Yes itself", #W.calls, 0)
        qm_frame(W.env)
        eq("TR4 one shipment a frame", shipments(W), "buyfood=reset(false),check,trade")
        eq("TR4 Arrange greyed while it runs", sv.arrange.Enabled, false)
        eq("TR4 Clear greyed while it runs", sv.clear.Enabled, false)
        for _ = 1, 20 do
            if not tab().get_state().running then break end
            qm_frame(W.env)
        end
        eq("TR4 the shipments", shipments(W), "buyfood=reset(false),check,trade buyfood=reset(false),check,trade "
            .. "buyore=reset(false),check,trade buyore=reset(false),check sellfood=reset(false),check,trade "
            .. "sellfood=reset(false),check,trade sellore=reset(false),check,trade sellore=reset(false),check,trade")
        eq("TR4 no conversation reached", W.conversations, 0)
        eq("TR4 the message", last_message(W), "Shipments arranged: 6 of 8. Food: no outpost nearby could sell more. "
            .. "Ores and Minerals: not enough Wealth.")
        eq("TR4 in the warning colour", warned(W), true)
        eq("TR4 the Wealth spent", W.amounts.wealth, 3)
        eq("TR4 the goods sent", W.amounts.food .. "/" .. W.amounts.goods_mining, "10/15")
        eq("TR4 the cart emptied", next(tab().get_state().cart), nil)
        frames(W)
        eq("TR4 the stock synced again", W.syncs, syncs + 1)
        eq("TR4 and read", sv.wealth_text, "Outpost Wealth: 3. The cart costs 0.")
        -- A run with nothing cut: the plain colour.
        W.amounts.food = 40
        W.env.advance(W.env.now + 3)
        frames(W)
        click(sv, "sellfood", "more")
        frames(W)
        arrange(W, sv)
        eq("TR4 all arranged", last_message(W), "Shipments arranged: 1 of 1.")
        eq("TR4 not a warning", warned(W), false)
        -- A sell with no buyer, then a sell short of goods, the next line still going.
        W.partners.sellfood = 0
        W.amounts.goods_mining = 35
        W.env.advance(W.env.now + 3)
        frames(W)
        click(sv, "sellfood", "more")
        click(sv, "sellore", "more", 2)
        frames(W)
        W.amounts.goods_mining = 15
        arrange(W, sv)
        eq("TR4 the sell side's reasons", last_message(W), "Shipments arranged: 1 of 3. Food: no outpost nearby could buy "
            .. "more. Ores and Minerals: not enough in stock.")
        eq("TR4 nothing logged", #h.qm_tablet_logs(W.env), 0)
    end)

    run_test("TR5 the stock: synced when the tab is shown, a window opens or a job ended, never on the re-read every 2 "
        .. "seconds; the cart cut when a re-read lowers a limit; a stock that cannot be read shows ? and leaves the "
        .. "per-line cap, said once, and the game's check still refuses", function()
        local W = tr_world()
        local view, sv = tr_open(W)
        eq("TR5 shown: synced once", W.syncs, 1)
        frames(W, 10)
        eq("TR5 frames within 2 s: no re-read", sv.wealth_text, "Outpost Wealth: 50. The cart costs 0.")
        click(sv, "buyfood", "all")
        click(sv, "sellore", "all")
        frames(W)
        W.amounts.wealth, W.amounts.goods_mining = 20, 12
        W.env.advance(W.env.now + 1)
        frames(W, 3)
        eq("TR5 a second on: not read yet", tab().get_state().cart.buyfood, 12)
        W.env.advance(W.env.now + 1.1)
        frames(W, 2)
        eq("TR5 the re-read", sv.wealth_text, "Outpost Wealth: 20. The cart costs 20.")
        eq("TR5 the cart cut to the new limits", tostring(tab().get_state().cart.buyfood) .. "/"
            .. tostring(tab().get_state().cart.sellore), "5/1")
        eq("TR5 the re-read did not sync", W.syncs, 1)
        -- Back on the Manifest and shown again: synced.
        qm_find(view.root, "qm_tab:manifest").OnClicked()
        frames(W, 2)
        qm_find(view.root, "qm_tab:trade").OnClicked()
        frames(W, 2)
        eq("TR5 shown again: synced", W.syncs, 2)
        -- Two Buy lines, then the Wealth falls: the later line is cut to what is left after the first.
        sv.clear.OnClicked()
        W.amounts.wealth = 50
        W.env.advance(W.env.now + 3)
        frames(W, 2)
        click(sv, "buyfood", "more", 5)
        click(sv, "buyore", "more", 4)
        frames(W)
        W.amounts.wealth = 30
        W.env.advance(W.env.now + 3)
        frames(W, 2)
        eq("TR5 Wealth falls: the first Buy line kept, the second cut", tostring(tab().get_state().cart.buyfood) .. "/"
            .. tostring(tab().get_state().cart.buyore), "5/2")
        -- A window opens (on_open): the next read syncs, at once.
        local syncs = W.syncs
        tab().on_open()
        frames(W)
        eq("TR5 a window opened: synced at the next read", W.syncs, syncs + 1)

        -- The outpost data type missing: ?, the cap, said once, the check refusing.
        W = tr_world()
        W.missing_types["HomeAndHarbor.PersistentOutpostData"] = true
        W.amounts.wealth = 7
        sv = select(2, tr_open(W))
        eq("TR5 missing: ?", sv.wealth_text, "Outpost Wealth: ?. The cart costs 0.")
        eq("TR5 missing: Have ?", entry_of(sv, "sellfood").have_text, "Have: ?")
        eq("TR5 missing: said", #logs_with(W.env, ADDON_LOG .. "the outpost's stock could not be read (unknown type "
            .. "HomeAndHarbor.PersistentOutpostData); the amounts show ?."), 1)
        click(sv, "buyfood", "all")
        frames(W)
        eq("TR5 missing: the per-line cap only", tab().get_state().cart.buyfood, 20)
        click(sv, "sellfood", "all")
        frames(W)
        eq("TR5 missing: a Sell line capped at 20 too", tab().get_state().cart.sellfood, 20)
        click(sv, "sellfood", "none")
        frames(W)
        W.env.advance(W.env.now + 5)
        frames(W, 3)
        eq("TR5 missing: said once", #logs_with(W.env, ADDON_LOG .. "the outpost's stock could not be read"), 1)
        eq("TR5 missing: not looked for again", W.register_asks["HomeAndHarbor.PersistentOutpostData"], 1)
        eq("TR5 missing: the tab still ok", (tab().state(W.env.now)), "ok")
        arrange(W, sv)
        eq("TR5 missing: the game's check refuses the rest", last_message(W), "Shipments arranged: 1 of 20. "
            .. "Food (15 for 4 Wealth): not enough Wealth.")
        -- TryGetResource raising: the same.
        W = tr_world()
        W.stock_raise = true
        sv = select(2, tr_open(W))
        eq("TR5 raising: ?", sv.wealth_text, "Outpost Wealth: ?. The cart costs 0.")
        eq("TR5 raising: said", #logs_with(W.env, ADDON_LOG .. "the outpost's stock could not be read (simulated "
            .. "TryGetResource failure)"), 1)
        W.stock_raise = false
        W.env.advance(W.env.now + 3)
        frames(W, 2)
        eq("TR5 raising, then read: back", sv.wealth_text, "Outpost Wealth: 50. The cart costs 0.")
        -- A read failing after a good one: ? again, not the last amounts.
        W.stock_raise = true
        W.env.advance(W.env.now + 3)
        frames(W, 2)
        eq("TR5 a read failing after a good one: ?", sv.wealth_text, "Outpost Wealth: ?. The cart costs 0.")
        eq("TR5 a read failing after a good one: Have ?", entry_of(sv, "sellfood").have_text, "Have: ?")
        eq("TR5 nothing logged", #h.qm_tablet_logs(W.env), 0)

        -- A resource the outpost lacks: TryGetResource (GetResource would write a console error every read), ?.
        W = tr_world()
        W.amounts.goods_essentials = nil
        sv = select(2, tr_open(W))
        eq("TR5 a resource missing: ?", sv.wealth_text, "Outpost Wealth: ?. The cart costs 0.")
        eq("TR5 a resource missing: said", #logs_with(W.env, ADDON_LOG .. "the outpost's stock could not be read (the "
            .. "resource goods_essentials was not found)"), 1)

        -- A sync that fails: ?, and synced again at the next read (2 s on), not every frame; once synced, the reads
        -- every 2 s do not sync.
        W = tr_world()
        W.sync_raise = true
        sv = select(2, tr_open(W))
        eq("TR5 the sync failing: ?", sv.wealth_text, "Outpost Wealth: ?. The cart costs 0.")
        frames(W, 5)
        eq("TR5 the sync failing: not tried every frame", W.sync_tries, 1)
        W.sync_raise = false
        W.env.advance(W.env.now + 1)
        frames(W, 2)
        eq("TR5 the sync failing: ? until the next read", sv.wealth_text, "Outpost Wealth: ?. The cart costs 0.")
        W.env.advance(W.env.now + 1.1)
        frames(W, 2)
        eq("TR5 the next read syncs again", tostring(W.sync_tries) .. "/" .. tostring(W.syncs), "2/1")
        eq("TR5 and reads", sv.wealth_text, "Outpost Wealth: 50. The cart costs 0.")
        W.env.advance(W.env.now + 2.1)
        frames(W, 2)
        eq("TR5 then the reads every 2 s do not sync", W.sync_tries, 2)
    end)

    run_test("TR6 a job stops at round end, undocking and a reload, saying how many were arranged; an error ends it, "
        .. "logged once; the box re-checks the cart", function()
        local function started(W)
            local _, sv = tr_open(W)
            click(sv, "buyfood", "more", 3)
            frames(W)
            sv.arrange.OnClicked()
            W.env.message_boxes[#W.env.message_boxes].Buttons[1].OnClicked()
            qm_frame(W.env)
            eq("TR6 one shipment made", W.amounts.wealth, 46)
            return sv
        end
        local W = tr_world()
        started(W)
        Quartermaster.tablet.round_end()
        eq("TR6 round end: stopped", tab().get_state().running, false)
        eq("TR6 round end: the message", last_message(W), "Trading stopped: the round ended. Shipments arranged: 1 of 3.")
        eq("TR6 round end: warned", warned(W), true)
        frames(W, 5)
        eq("TR6 round end: no more", W.amounts.wealth, 46)

        W = tr_world()
        started(W)
        W.docked = false
        qm_frame(W.env)
        eq("TR6 undocked: the message", last_message(W),
            "Trading stopped: the submarine left the outpost. Shipments arranged: 1 of 3.")
        eq("TR6 undocked: no more", W.amounts.wealth, 46)

        W = tr_world()
        started(W)
        Quartermaster.tablet = setmetatable({}, { __index = Quartermaster.tablet, })
        tab().tick(true)
        eq("TR6 reloaded: the message", last_message(W), "Trading stopped: the mod was reloaded. Shipments arranged: 1 of 3.")
        eq("TR6 reloaded: stopped", tab().get_state().running, false)

        -- A check that gives no answer: an error, logged once, the job ended.
        W = tr_world()
        started(W)
        W.check_answer = nil
        rawset(W.checks.buyfood, "Update", function() W.calls[#W.calls + 1] = "check:buyfood" end)
        qm_frame(W.env)
        eq("TR6 error: the message", last_message(W),
            "Trading stopped: an error, see the console (F3). Shipments arranged: 1 of 3.")
        eq("TR6 error: logged once", #logs_with(W.env, "Trade.shipment"), 1)
        eq("TR6 error: the job ended", tab().get_state().running, false)

        -- A check that raises: the plain error.
        W = tr_world()
        started(W)
        rawset(W.checks.buyfood, "Update", function() error("simulated check failure", 0) end)
        qm_frame(W.env)
        eq("TR6 the check raising: the plain error", last_message(W),
            "Trading stopped: an error, see the console (F3). Shipments arranged: 1 of 3.")
        eq("TR6 the check raising: logged", #logs_with(W.env, "simulated check failure"), 1)

        -- The trade itself gives no answer, or raises: not "no partner" and not a plain error, but unknown (the last
        -- shipment may have been arranged), the count the confirmed one.
        local UNKNOWN = "Trading stopped: an error (F3). Shipments arranged: 1 of 3, maybe one more: check the map before "
            .. "retrying."
        W = tr_world()
        started(W)
        rawset(W.trades.buyfood, "Update", function() W.calls[#W.calls + 1] = "trade:buyfood" end)
        qm_frame(W.env)
        eq("TR6 the trade without an answer: unknown", last_message(W), UNKNOWN)
        W = tr_world()
        started(W)
        rawset(W.trades.buyfood, "Update", function() error("simulated trade failure", 0) end)
        qm_frame(W.env)
        eq("TR6 the trade raising: unknown", last_message(W), UNKNOWN)
        eq("TR6 the trade raising: logged", #logs_with(W.env, "simulated trade failure"), 1)
        eq("TR6 the trade raising: ended", tab().get_state().running, false)

        -- The setting turned off mid-job: stopped, with its own text.
        W = tr_world()
        started(W)
        W.addon_settings.OutpostTrade.Value = false
        qm_frame(W.env)
        eq("TR6 setting off mid-job: the message", last_message(W),
            "Trading stopped: the Trade tab was turned off. Shipments arranged: 1 of 3.")
        eq("TR6 setting off mid-job: no more", W.amounts.wealth, 46)

        -- cl_reloadlua: LuaCs calls the "stop" hook while the old state still runs; its think hook is then gone.
        W = tr_world()
        started(W)
        W.env.hooks.stop["QuartermasterOutpost.trade.stop"]()
        eq("TR6 the stop hook: the message", last_message(W),
            "Trading stopped: the mod was reloaded. Shipments arranged: 1 of 3.")
        eq("TR6 the stop hook: stopped", tab().get_state().running, false)

        -- The tab breaks mid-job (here its tick throws, so the window turns it off): the job ends with the error first.
        W = tr_world()
        started(W)
        tab().tick = function() error("simulated tick failure", 0) end
        qm_frame(W.env)
        eq("TR6 the tab broken mid-job: the message", last_message(W),
            "Trading stopped: an error, see the console (F3). Shipments arranged: 1 of 3.")
        eq("TR6 the tab broken mid-job: ended", tab().get_state().running, false)
        eq("TR6 the tab broken mid-job: no more", W.amounts.wealth, 46)

        -- Multiplayer mid-job: stopped before the next shipment.
        W = tr_world()
        started(W)
        Game.IsMultiplayer = true
        qm_frame(W.env)
        eq("TR6 multiplayer mid-job: the message", last_message(W),
            "Trading stopped: single player only. Shipments arranged: 1 of 3.")
        eq("TR6 multiplayer mid-job: no more", W.amounts.wealth, 46)

        -- Multiplayer by Yes: nothing starts, nothing said.
        W = tr_world()
        local _, sv0 = tr_open(W)
        click(sv0, "buyfood", "more")
        frames(W)
        sv0.arrange.OnClicked()
        local box0 = W.env.message_boxes[#W.env.message_boxes]
        local said = #W.env.messages
        Game.IsMultiplayer = true
        box0.Buttons[1].OnClicked()
        frames(W, 2)
        eq("TR6 multiplayer at Yes: not started", tostring(tab().get_state().running) .. "/" .. #W.calls .. "/"
            .. (#W.env.messages - said), "false/0/0")

        -- The cart changed while the box was open: nothing arranged.
        W = tr_world()
        local _, sv = tr_open(W)
        click(sv, "buyfood", "more", 2)
        frames(W)
        sv.arrange.OnClicked()
        local box = W.env.message_boxes[#W.env.message_boxes]
        click(sv, "buyfood", "more")
        box.Buttons[1].OnClicked()
        frames(W, 3)
        eq("TR6 changed: said", last_message(W), "The cart changed, so nothing was arranged.")
        eq("TR6 changed: nothing run", #W.calls, 0)
    end)

    run_test("TR7 the trades not read: the event missing or a DLC type missing greys the tab with why, said once and "
        .. "tried again only next round; a trade of another shape is left out, said once, and the rest work", function()
        local W = tr_world()
        W.no_prefab = true
        tr_open(W)
        eq("TR7 no event: greyed", table.concat({ tab().state(W.env.now) }, "/"),
            "greyed/The game's trades could not be read. See the console (F3)./not available")
        eq("TR7 no event: said", #logs_with(W.env, ADDON_LOG .. "the game's trades could not be read: the event "
            .. "outpostmanagerconversation was not found"), 1)
        local view = h.qm_tablet_view(W)
        eq("TR7 back on the Manifest", view.tab, "manifest")
        W.no_prefab = false
        frames(W, 10)
        eq("TR7 not tried again this round", W.prefab_asks, 1)
        eq("TR7 said once", #logs_with(W.env, ADDON_LOG .. "the game's trades could not be read"), 1)
        eq("TR7 the Transfer tab unaffected", qm_find(view.root, "qm_tab:outpost_transfer") ~= nil, true)
        Quartermaster.tablet.round_end()
        frames(W, 2)
        eq("TR7 next round: ok again", (tab().state(W.env.now)), "ok")

        W = tr_world()
        W.missing_types[CHECK_CLASS] = true
        tr_open(W)
        eq("TR7 a DLC type missing: greyed", (tab().state(W.env.now)), "greyed")
        eq("TR7 a DLC type missing: said", #logs_with(W.env, ADDON_LOG .. "the game's trades could not be read: unknown "
            .. "type " .. CHECK_CLASS), 1)

        W = tr_world({ event = { condition = { buyweapons = "lt 5", }, drop = { sellore = true, },
            twice = { sellessentials = true, }, }, })
        local _, sv = tr_open(W)
        local keys = {}
        for _, t in ipairs(tab().get_state().trades.list) do keys[#keys + 1] = t.key end
        eq("TR7 the others kept", table.concat(keys, ","), "buyfood,buyessentials,buyore,sellfood,sellweapons")
        eq("TR7 each left out said", #logs_with(W.env, ADDON_LOG .. "the game's trade buyweapons was left out: the "
            .. "condition lt 5 is not gte <n>."), 1)
        eq("TR7 a missing one said", #logs_with(W.env, ADDON_LOG .. "the game's trade sellore was left out: not found."), 1)
        eq("TR7 a doubled one said", #logs_with(W.env, ADDON_LOG .. "the game's trade sellessentials was left out: found 2 "
            .. "times."), 1)
        eq("TR7 the tab ok", (tab().state(W.env.now)), "ok")
        eq("TR7 the lines", sv.layout:gsub("^[^\n]*\n", ""), "\2buy\nbuyfood\nbuyessentials\nbuyore\n\2sell\nsellfood\n"
            .. "sellweapons")
        eq("TR7 Buy ore's Have with Sell ore left out: ?", entry_of(sv, "buyore").have_text, "Have: ?")
        eq("TR7 the others' Have read", entry_of(sv, "buyfood").have_text, "Have: 40")
        Quartermaster.tablet.round_end()
        frames(W, 2)
        qm_find(h.qm_tablet_view(W).root, "qm_tab:trade").OnClicked()
        frames(W, 2)
        eq("TR7 left out: said once a load", #logs_with(W.env, ADDON_LOG .. "the game's trade buyweapons was left out"), 1)
        eq("TR7 nothing logged", #h.qm_tablet_logs(W.env), 0)

        -- The other shapes, each left out with why.
        W = tr_world({ event = { shape = { buyfood = "nocheck", buyweapons = "notrade", buyessentials = "noresource",
            sellfood = "unreadable", sellweapons = "nonotify", }, }, })
        tr_open(W)
        keys = {}
        for _, t in ipairs(tab().get_state().trades.list) do keys[#keys + 1] = t.key end
        eq("TR7 shapes: the others kept", table.concat(keys, ","), "buyore,sellessentials,sellore")
        for key, why in pairs({ buyfood = "no check", buyweapons = "no trade in the check's Success",
            buyessentials = "no resource", sellfood = "its result cannot be read",
            sellweapons = "its notification cannot be turned off", }) do
            eq("TR7 shapes: " .. key, #logs_with(W.env, ADDON_LOG .. "the game's trade " .. key .. " was left out: " .. why
                .. "."), 1)
        end

        -- All left out: the one line names each and why.
        local all = {}
        for _, key in ipairs(ORDER) do all[key] = true end
        W = tr_world({ event = { drop = all, }, })
        tr_open(W)
        eq("TR7 all left out: greyed", (tab().state(W.env.now)), "greyed")
        eq("TR7 all left out: one line with each", #logs_with(W.env, ADDON_LOG .. "the game's trades could not be read: "
            .. "no trade was found in the event outpostmanagerconversation (buyfood: not found; buyweapons: not found; "
            .. "buyessentials: not found; buyore: not found; sellfood: not found; sellweapons: not found; "
            .. "sellessentials: not found; sellore: not found)"), 1)
    end)

    run_test("TR8 install: a Trade tab that fails to install is said once and left out, the rest of the add-on stays; "
        .. "multiplayer greys Arrange with why", function()
        local W = tr_world({ load = false, })
        W.env.load_mod()
        local real_add = Quartermaster.tablet.add_tab
        Quartermaster.tablet.add_tab = function(t)
            if t.id == "trade" then error("simulated add_tab failure", 0) end
            return real_add(t)
        end
        W.load_addon()
        eq("TR8 the add-on installed", QuartermasterOutpost.installed, true)
        eq("TR8 the Trade tab left out", QuartermasterOutpost.trade_tab, nil)
        eq("TR8 said", #logs_with(W.env, ADDON_LOG .. "the Trade tab is off: simulated add_tab failure"), 1)
        eq("TR8 the load line still", #logs_with(W.env, ADDON_LOG .. "loaded (v0.4.0)."), 1)
        frames(W, 5)
        local view = h.qm_tablet_view(W)
        eq("TR8 the Transfer tab there", qm_find(view.root, "qm_tab:outpost_transfer") ~= nil, true)
        eq("TR8 no Trade tab", qm_find(view.root, "qm_tab:trade"), nil)
        eq("TR8 the place works", (QuartermasterOutpost.site.place.state(W.env.now)), "ok")

        W = tr_world({ mp = true, })
        local _, sv = tr_open(W)
        click(sv, "buyfood", "more")
        frames(W)
        eq("TR8 multiplayer: the lines work", tab().get_state().cart.buyfood, 1)
        eq("TR8 multiplayer: Arrange greyed", sv.arrange.Enabled, false)
        eq("TR8 multiplayer: why", sv.arrange_tip, "Trades can be arranged here in single player only.")
        local boxes = #W.env.message_boxes
        sv.arrange.OnClicked()
        eq("TR8 multiplayer: no box", #W.env.message_boxes, boxes)
        eq("TR8 multiplayer: nothing run", #W.calls, 0)
    end)

    run_test("TR9 the package: every qmtrade text the code reads, with its English as the fallback, and no other; the "
        .. "setting OutpostTrade (bool, on) under Features; version 0.4.0 in init.lua and the filelist", function()
        local function read(path)
            local f = assert(io.open(addon_dir .. "/" .. path, "rb"))
            local text = f:read("*a")
            f:close()
            return (text:gsub("<!%-%-.-%-%->", ""))
        end
        local english = read("Texts/English.xml")
        local code = read("Lua/trade_tab.lua") .. read("Lua/trade.lua")
        local n = 0
        for tag, fallback in code:gmatch('text%(%s*"(qmtrade%.[%w]+)"%s*,%s*"([^"]*)"%s*%)') do
            n = n + 1
            local plain = tag:gsub("%.", "%%.")
            eq("TR9 text " .. tag, english:match("<" .. plain .. ">([^<]*)</" .. plain .. ">"), fallback)
        end
        local in_file = 0
        for _ in english:gmatch("<qmtrade%.[%w]+>") do in_file = in_file + 1 end
        check("TR9 the texts read", n > 25, tostring(n))
        eq("TR9 no text the code does not read", in_file, n)
        local P = "Quartermaster_x0020_H_x0026_H_x0020_%-_x0020_Outpost%.OutpostTrade%."
        eq("TR9 the setting's name", english:match("<" .. P .. "DisplayName>([^<]*)<"), "Outpost Trade tab")
        eq("TR9 under Features", english:match("<" .. P .. "DisplayCategory>([^<]*)<"), "Features")
        check("TR9 the setting, bool, on", read("Config/Settings.xml"):find('<Setting Name="OutpostTrade" Type="bool" '
            .. 'Value="true" />', 1, true) ~= nil)
        eq("TR9 init's version", read("Lua/Autorun/init.lua"):match('QO%.VERSION = "([^"]+)"'), "0.4.0")
        eq("TR9 the filelist's", read("filelist.xml"):match('modversion="([^"]+)"'), "0.4.0")
    end)

    run_test("TR10 the yes/no box's life: one box however often Arrange is clicked; Escape, leaving the tab, closing the "
        .. "window, round end, the setting off, the terminal gone and the tab broken each close it as No, and a Yes on "
        .. "a closed box does nothing; Yes refuses with the setting off or the tab no longer usable; Yes after a reload "
        .. "says so", function()
        local W, sv
        local function boxed()
            W = tr_world()
            sv = select(2, tr_open(W))
            click(sv, "buyfood", "more")
            frames(W)
            sv.arrange.OnClicked()
            return W.env.message_boxes[#W.env.message_boxes]
        end
        -- Yes on b: nothing started, nothing run, nothing said.
        local function yes_does_nothing(label, b)
            local said = #W.env.messages
            b.Buttons[1].OnClicked()
            frames(W, 2)
            eq("TR10 " .. label .. ": Yes does nothing", tostring(tab().get_state().running) .. "/" .. #W.calls .. "/"
                .. (#W.env.messages - said), "false/0/0")
        end

        local box = boxed()
        local boxes = #W.env.message_boxes
        sv.arrange.OnClicked()
        sv.arrange.OnClicked()
        eq("TR10 Arrange again: still the one box", #W.env.message_boxes, boxes)
        W.env.press_escape()
        eq("TR10 Escape: closed", box.Closed, true)
        yes_does_nothing("Escape", box)

        box = boxed()
        qm_find(h.qm_tablet_view(W).root, "qm_tab:manifest").OnClicked()
        frames(W, 2)
        eq("TR10 the tab left: closed", box.Closed, true)
        yes_does_nothing("the tab left", box)

        box = boxed()
        qm_find(h.qm_tablet_view(W).root, "qm_close").OnClicked()
        frames(W, 2)
        eq("TR10 the window closed: closed", box.Closed, true)
        yes_does_nothing("the window closed", box)

        box = boxed()
        Quartermaster.tablet.round_end()
        eq("TR10 round end: closed", box.Closed, true)
        yes_does_nothing("round end", box)

        box = boxed()
        W.addon_settings.OutpostTrade.Value = false
        frames(W, 2)
        eq("TR10 the setting off: closed", box.Closed, true)
        yes_does_nothing("the setting off", box)

        -- The setting turned off between the frame's state and the click: Yes refuses.
        box = boxed()
        W.addon_settings.OutpostTrade.Value = false
        yes_does_nothing("the setting off before the next frame", box)

        -- The terminal gone: this frame's state greys the tab; a Yes before the box is closed refuses.
        box = boxed()
        W.outpost_items = {}
        for _ = 1, 5 do
            W.env.advance(W.env.now + 1.1)
            tab().state(W.env.now)
            QuartermasterOutpost.site.place.state(W.env.now)
        end
        eq("TR10 the terminal gone: greyed", (tab().state(W.env.now)), "greyed")
        eq("TR10 the terminal gone: the box still up until the tick", box.Closed, false)
        yes_does_nothing("the terminal gone", box)
        box = boxed()
        W.outpost_items = {}
        for _ = 1, 5 do
            W.env.advance(W.env.now + 1.1)
            frames(W)
        end
        eq("TR10 the terminal gone: closed", box.Closed, true)

        box = boxed()
        tab().tick = function() error("simulated tick failure", 0) end
        frames(W)
        eq("TR10 the tab broken: closed", box.Closed, true)
        yes_does_nothing("the tab broken", box)

        -- The stop hook (cl_reloadlua): the box closed.
        box = boxed()
        W.env.hooks.stop["QuartermasterOutpost.trade.stop"]()
        eq("TR10 the stop hook: closed", box.Closed, true)
        yes_does_nothing("the stop hook", box)

        -- Yes after a reload in the same state: said, nothing arranged.
        box = boxed()
        local real_tablet = Quartermaster.tablet
        Quartermaster.tablet = setmetatable({}, { __index = real_tablet, })
        box.Buttons[1].OnClicked()
        Quartermaster.tablet = real_tablet
        eq("TR10 Yes after a reload: said", last_message(W), "The mod was reloaded, so nothing was arranged.")
        eq("TR10 Yes after a reload: nothing run", tostring(tab().get_state().running) .. "/" .. #W.calls, "false/0")
        eq("TR10 nothing logged", #h.qm_tablet_logs(W.env), 0)
    end)

    run_test("TR11 costs shown as they are (stock rounded down); the same message again within 10 s gets a count; an "
        .. "empty or missing game text falls back to a readable name in the line and the message", function()
        local W = tr_world({ event = { condition = { buyfood = "gte 4.5", }, }, })
        W.amounts.wealth, W.amounts.food = 50.7, 40.9
        local _, sv = tr_open(W)
        eq("TR11 the Wealth rounded down", sv.wealth_text, "Outpost Wealth: 50. The cart costs 0.")
        eq("TR11 Have rounded down", entry_of(sv, "sellfood").have_text, "Have: 40")
        click(sv, "buyfood", "more", 3)
        click(sv, "buyore", "more")
        frames(W)
        eq("TR11 a cost with a half", sv.wealth_text, "Outpost Wealth: 50. The cart costs 18.5.")
        eq("TR11 the footer", sv.cart_text, "Buy 4 for 18.5 Wealth, sell 0")
        sv.arrange.OnClicked()
        local box = W.env.message_boxes[#W.env.message_boxes]
        eq("TR11 the box", box.text.SanitizedValue, "Shipments to buy: 4 for 18.5 Wealth. Shipments to sell: 0. Arrange them?")
        box.Buttons[2].OnClicked()
        click(sv, "buyfood", "none")
        frames(W)
        eq("TR11 a whole cost: no decimals", sv.wealth_text, "Outpost Wealth: 50. The cart costs 5.")

        -- The same end message twice within 10 s: counted; later: plain again.
        sv.clear.OnClicked()
        frames(W)
        click(sv, "sellfood", "more")
        frames(W)
        arrange(W, sv)
        eq("TR11 the first", last_message(W), "Shipments arranged: 1 of 1.")
        W.env.advance(W.env.now + 3)
        frames(W, 2)
        click(sv, "sellore", "more")
        frames(W)
        arrange(W, sv)
        eq("TR11 the same again within 10 s: (2)", last_message(W), "Shipments arranged: 1 of 1. (2)")
        W.env.advance(W.env.now + 3)
        frames(W, 2)
        click(sv, "sellore", "more")
        frames(W)
        arrange(W, sv)
        eq("TR11 and again: (3)", last_message(W), "Shipments arranged: 1 of 1. (3)")
        W.env.advance(W.env.now + 11)
        frames(W, 2)
        click(sv, "sellore", "more")
        frames(W)
        arrange(W, sv)
        eq("TR11 after 10 s: plain", last_message(W), "Shipments arranged: 1 of 1.")

        -- The game's text empty (Buy food) or missing (Sell ore), the good's name empty too: the readable name.
        W = tr_world()
        W.env.localized_table["outpostmanagermenu.trade.buyfood"] = ""
        W.env.localized_table["outpostmanagermenu.trade.sellore"] = nil
        W.names.food, W.names.goods_mining = "", ""
        sv = select(2, tr_open(W))
        eq("TR11 empty: the line", entry_of(sv, "buyfood").name.Text.SanitizedValue, "Buy food")
        eq("TR11 missing: the line", entry_of(sv, "sellore").name.Text.SanitizedValue, "Sell ore")
        check("TR11 a game text kept", entry_of(sv, "buyore").name.Text.SanitizedValue:find("Ores and Minerals (10 for 5",
            1, true) ~= nil, entry_of(sv, "buyore").name.Text.SanitizedValue)
        W.partners.buyfood, W.partners.sellore = 0, 0
        click(sv, "buyfood", "more")
        click(sv, "sellore", "more")
        frames(W)
        arrange(W, sv)
        eq("TR11 the message", last_message(W), "Shipments arranged: 0 of 2. Buy food: no outpost nearby could sell more. "
            .. "Sell ore: no outpost nearby could buy more.")
    end)

    run_test("TR12 the stock's names read once per showing: a re-read reads the amounts only and keeps the names; shown "
        .. "again, the names are read again", function()
        local W = tr_world()
        -- Each resource's DisplayName read counted.
        local reads = 0
        local real = W.manager.TryGetResource
        W.manager.TryGetResource = function(id)
            local found, r = real(id)
            if r == nil then return found, r end
            local name = r.DisplayName
            r.DisplayName = nil
            return found, setmetatable(r, { __index = function(_, key)
                if key ~= "DisplayName" then return nil end
                reads = reads + 1
                return name
            end, })
        end
        local view = tr_open(W)
        check("TR12 shown: the names read", reads > 0, tostring(reads))
        eq("TR12 a name", tab().get_state().stock.names.buyore, "Ores and Minerals")
        local first = reads
        W.amounts.goods_mining = 12
        W.env.advance(W.env.now + tab().STOCK_INTERVAL + 0.1)
        frames(W, 2)
        eq("TR12 a re-read: the new amount", tab().get_state().stock.have.buyore, 12)
        eq("TR12 a re-read: no name read", reads, first)
        eq("TR12 the names kept", tab().get_state().stock.names.buyore, "Ores and Minerals")
        qm_find(view.root, "qm_tab:manifest").OnClicked()
        frames(W, 2)
        qm_find(view.root, "qm_tab:trade").OnClicked()
        frames(W, 2)
        eq("TR12 shown again: the names read again", reads, 2 * first)
    end)
end
