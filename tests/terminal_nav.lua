-- Offline tests for the 3-tab window bar, the Outpost terminal menu, the sub-screen strip, shared terminal.lua keys,
-- plain tabs, Heal Y/N confirmation, and menu fallback / old add-on compatibility (A1-A9, A11).
-- Run by tests/run_tests.lua with its harness (h).

return function(h)
    local run_test, check, eq = h.run_test, h.check, h.eq
    local qm_frame, qm_think, qm_find, md_look = h.qm_frame, h.qm_think, h.qm_find, h.md_look
    local md_load, md_stub_tab, md_finder_button = h.md_load, h.md_stub_tab, h.md_finder_button
    local MEDICAL, NONE = 8, 0

    -- Adds a mock doctor and clinic to an sl_world so Heal can be ok (or hurt) on the Outpost menu.
    local function add_clinic(env, W, opts)
        opts = opts or {}
        W.env = env
        env.level.IsLoadedOutpost = true
        W.wallet = opts.money or 1000
        W.paid = {}
        W.pending = {}
        W.doctor = { _clr_type = "Barotrauma.Character", ID = 50, Name = "Doctor", TeamID = "FriendlyNPC",
            IsDead = false, Removed = false, Stun = 0, IsIncapacitated = false, CampaignInteractionType = MEDICAL,
            ShouldShowCustomInteractText = true, AllowCustomInteract = true, }
        for _, c in ipairs(Character.CharacterList) do c.CampaignInteractionType = NONE end
        Character.CharacterList[#Character.CharacterList + 1] = W.doctor
        W.infos = {}
        for i, c in ipairs(W.crew) do
            c.CharacterHealth = { _wounds = {}, }
            c.Info = { _clr_type = "Barotrauma.CharacterInfo", ID = i, Character = c, }
            W.infos[i] = c.Info
        end
        function W.hurt(character, wounds) character.CharacterHealth._wounds = wounds end
        local function wounds_of(health)
            local out = {}
            for _, w in ipairs(health._wounds) do out[#out + 1] = { Price = w[1], } end
            return out
        end
        local results = W.env.enums["Barotrauma.MedicalClinic+HealRequestResult"]
        local clinic = {
            GetCrewCharacters = function()
                local out = {}
                for _, info in ipairs(W.infos) do out[#out + 1] = info end
                return out
            end,
            GetBalance = function() return W.wallet end,
            GetTotalCost = function()
                local total = 0
                for _, m in ipairs(W.pending) do
                    for _, a in ipairs(m.Afflictions) do total = total + a.Price end
                end
                return total
            end,
            OnUpdate = function() end,
        }
        local private = {
            GetAllAfflictions = function(health) return wounds_of(health) end,
            IsOutpostInCombat = function() return false end,
            ClearPendingHeals = function() W.pending = {} end,
            AddEverythingToPending = function()
                for _, info in ipairs(W.infos) do
                    local found = wounds_of(info.Character.CharacterHealth)
                    if #found > 0 then
                        W.pending[#W.pending + 1] = { CharacterInfoID = info.ID, Afflictions = found, }
                    end
                end
            end,
            HealAllPending = function()
                local cost = clinic.GetTotalCost()
                if cost > W.wallet then return results.InsufficientFunds end
                W.wallet = W.wallet - cost
                W.paid[#W.paid + 1] = cost
                for _, m in ipairs(W.pending) do W.infos[m.CharacterInfoID].Character.CharacterHealth._wounds = {} end
                W.pending = {}
                return results.Success
            end,
        }
        setmetatable(clinic, { __index = function(_, key)
            if key == "PendingHeals" then return W.pending end
            if private[key] ~= nil and W.env.exposed_members["Barotrauma.MedicalClinic." .. key] then return private[key] end
            error("cannot access field " .. tostring(key), 0)
        end, })
        W.w.campaign.MedicalClinic = clinic
        W.w.campaign.GetBalance = function() return W.wallet end
        W.w.campaign.Map = { CurrentLocation = W.env.location, }
        W.env.location.DisplayName = RawLString(opts.location or "Europa Outpost")
        return clinic
    end

    -- Visible tab button ids on a bar row (Manifest's header or Finder's row), in order.
    local function visible_bar_tabs(set)
        local out = {}
        for _, part in ipairs(set.row) do
            if part.is_tab and part[1].Visible then
                out[#out + 1] = part[1].UserData:match("^qm_tab:(.+)$")
            end
        end
        return table.concat(out, ",")
    end

    -- One tick with key hit: UpdateSlotInput Before patches, optional clicks between, then think hook.
    local function press_key(env, W, name, clicks)
        env.key_hit[name] = true
        env.advance(env.now + 1 / 60)
        local ran = false
        env.call_patched("Barotrauma.CharacterInventory", "UpdateSlotInput", W.captain.Inventory, {}, function()
            ran = true
        end)
        if clicks ~= nil then clicks() end
        qm_frame(env)
        env.key_hit[name] = nil
        return ran
    end

    local function outpost_log()
        local log = Quartermaster.outpost_menu.get_state().log
        local e = log[#log]
        return e ~= nil and e.text or nil
    end

    -- Helper: builds a full world with base mod + Outpost add-on (Transfer, Trade, Manager) at own outpost.
    local function full_addon_world(opts)
        opts = opts or {}
        Quartermaster, QuartermasterOutpost = nil, nil
        local env = h.new_env({ multiplayer = opts.mp == true, })
        env.settings.BuyingEnabled.Value = opts.buy ~= false
        env.load_mod()
        local W = h.sl_world(env)
        W.env = env
        add_clinic(env, W, { money = opts.money or 44019, location = opts.location or "Your Outpost", })
        W.outpost.TeamID = "Team1"
        W.outpost.Info = { Type = "Outpost", }
        W.outpost_items = {}
        W.outpost.GetItems = function()
            local list = {}
            for _, it in ipairs(W.outpost_items) do list[#list + 1] = it end
            return h.make_iter(list)
        end
        W.outpost.IsEntityFoundOnThisSub = function(it) return it ~= nil and it.Submarine == W.outpost end
        Submarine.MainSub.IsEntityFoundOnThisSub = function(it) return it ~= nil and it.Submarine == Submarine.MainSub end
        env.level.IsLoadedTeam1Outpost = true
        env.level.Loaded = { _clr_type = "Barotrauma.Level", StartOutpost = W.outpost, }
        -- Attach a Quartermaster Terminal on outpost and sub so Transfer, Trade and Manager can all be ok.
        local tp = W.prefab("quartermasterterminal", "Quartermaster Terminal", h.QM_CAT.Equipment)
        local function attach_term(sub)
            local hold = { _clr_type = "Barotrauma.Items.Components.Holdable",
                _clr_bases = { ["Barotrauma.Items.Components.Pickable"] = true, }, Attachable = true, Attached = true, }
            local it = W.item(tp, { hold, }, { quality = 0, })
            it.Submarine = sub
            if sub == W.outpost then
                table.remove(W.sub_items, #W.sub_items)
                W.outpost_items[#W.outpost_items + 1] = it
            end
            return it
        end
        attach_term(W.outpost)
        attach_term(Submarine.MainSub)

        -- Add-on settings and Home & Harbor stubs for Manager/Trade status.
        W.addon_pkg = { Name = "Quartermaster H&H - Outpost", }
        W.addon_settings = {
            OutpostTransfer = { _kind = "bool", Value = true, },
            OutpostTrade = { _kind = "bool", Value = true, },
            OutpostManager = { _kind = "bool", Value = true, },
            OutpostKeep = { _kind = "listString", Value = "Normal", },
        }
        local real_get = ConfigService.TryGetConfig
        ConfigService.TryGetConfig = function(kind, package, name)
            if package == W.addon_pkg then
                local s = W.addon_settings[name]
                if s == nil or kind == nil or kind._kind ~= s._kind then return false, nil end
                return true, s
            end
            return real_get(kind, package, name)
        end
        W.amounts = { wealth = 38, food = 52, }
        W.balance = 1240
        local real_reg = LuaUserData.RegisterType
        local real_field = LuaUserData.MakeFieldAccessible
        local real_method = LuaUserData.MakeMethodAccessible
        LuaUserData.RegisterType = function(name)
            if type(name) == "string" and (name:find("^HomeAndHarbor%.") or name:find("Action$")
                or name:find("Event") or name:find("OptionActionGroup")) then
                return { _type_name = name, _tn = true, }
            end
            return real_reg(name)
        end
        LuaUserData.MakeFieldAccessible = function(desc, field)
            if desc._tn then return end
            return real_field(desc, field)
        end
        LuaUserData.MakeMethodAccessible = function(desc, method, params)
            if desc._tn then return end
            return real_method(desc, method, params)
        end
        local function make_res(id, name)
            return {
                Hidden = false,
                DisplayedAmountInt = W.amounts[id],
                Prefab = { Identifier = { _clr_type = "Barotrauma.Identifier", Value = id, }, Name = RawLString(name), },
                GetAmountText = function() return RawLString("Average") end,
            }
        end
        local res_mgr = {
            SyncResourcesWithLoadedOutpostItems = function() end,
            TryGetResource = function(id)
                local n = W.amounts[id.Value]
                if n == nil then return false, nil end
                return true, { Amount = n, DisplayName = RawLString(id.Value), }
            end,
            Resources = h.make_iter({ make_res("wealth", "Wealth"), make_res("food", "Food"), }),
        }
        W.outpost_data = setmetatable({}, { __index = function(_, key)
            if key == "DwellerManager" then return { CurrentPopulation = 14, } end
            if key == "OutpostWalletBalance" then return W.balance end
            if key == "IsPlayerOwned" then return true end
            if key == "ResourceManager" then return res_mgr end
            return nil
        end, })
        env.statics["HomeAndHarbor.PersistentOutpostData"] = {
            GetPersistentOutpostData = function() return W.outpost_data end,
        }
        env.statics["HomeAndHarbor.OutpostManagementUI"] = { Instance = {}, }
        env.statics["HomeAndHarbor.TechnologyPrefab"] = { Prefabs = { TryGet = function() return false, nil end, }, }
        local trade_ev = {
            _clr_type = "Barotrauma.ScriptedEvent",
            Actions = {
                {
                    _clr_type = "Barotrauma.ConversationAction",
                    Options = {
                        {
                            _clr_type = "Barotrauma.ConversationAction+OptionActionGroup",
                            Text = "outpostmanagermenu.trade",
                            Actions = {
                                {
                                    _clr_type = "Barotrauma.ConversationAction",
                                    Options = {
                                        {
                                            _clr_type = "Barotrauma.ConversationAction+OptionActionGroup",
                                            Text = "outpostmanagermenu.trade.buy",
                                            Actions = {
                                                {
                                                    _clr_type = "Barotrauma.ConversationAction",
                                                    Options = {
                                                        {
                                                            _clr_type = "Barotrauma.ConversationAction+OptionActionGroup",
                                                            Text = "outpostmanagermenu.trade.buyfood",
                                                            Actions = {
                                                                {
                                                                    _clr_type = "HomeAndHarbor.CheckResourceAction",
                                                                    _clr_bases = { ["Barotrauma.BinaryOptionAction"] = true, },
                                                                    Resource = { _clr_type = "Barotrauma.Identifier", Value = "wealth", },
                                                                    Condition = "gte 4",
                                                                    Success = { Actions = {
                                                                        {
                                                                            _clr_type = "HomeAndHarbor.TryTriggerResourceMissionAction",
                                                                            _clr_bases = { ["Barotrauma.BinaryOptionAction"] = true, },
                                                                            CreateUnlockNotification = true,
                                                                            Success = { Actions = {}, },
                                                                            Failure = { Actions = {}, },
                                                                        },
                                                                    }, },
                                                                    Failure = { Actions = {}, },
                                                                },
                                                            },
                                                        },
                                                    },
                                                },
                                            },
                                        },
                                    },
                                },
                            },
                        },
                    },
                },
            },
        }
        env.statics["Barotrauma.EventSet"] = {
            GetEventPrefab = function()
                return { _clr_type = "Barotrauma.EventPrefab", CreateInstance = function() return trade_ev end, }
            end,
        }
        Game.GameSession.EventManager = { RandomSeed = 1, }

        local chunk = assert(loadfile(h.addon_dir .. "/Lua/Autorun/init.lua"))
        chunk(h.addon_dir, { Package = W.addon_pkg, Name = W.addon_pkg.Name, Path = h.addon_dir, })
        W.mm = h.qm_finder_tablet(env, W, W.tablet)
        qm_think(env)
        for _ = 1, 6 do
            env.advance(env.now + 0.5)
            qm_frame(env)
        end
        W.view = h.sl_view(W)
        return W, env
    end

    run_test("TN1 (A1, A2) top bar has exactly 3 tabs (Manifest, Item Finder, Outpost); window opens on Manifest; "
        .. "FinderTab hides Item Finder; Outpost hidden only when all modules are switched off", function()
        local W, env = full_addon_world()
        local view = W.view
        eq("TN1 opens on Manifest (A2)", view.tab, "manifest")
        eq("TN1 header has 3 tabs (A1)", visible_bar_tabs(view.tab_buttons), "manifest,finder,outpost")
        eq("TN1 finder row has 3 tabs (A1)", visible_bar_tabs(view.finder.buttons), "manifest,finder,outpost")
        -- FinderTab off: 2 tabs (Manifest, Outpost).
        env.settings.FinderTab.Value = false
        qm_frame(env)
        eq("TN1 FinderTab off: 2 tabs", visible_bar_tabs(view.tab_buttons), "manifest,outpost")
        env.settings.FinderTab.Value = true
        qm_frame(env)
        eq("TN1 FinderTab back on: 3 tabs", visible_bar_tabs(view.tab_buttons), "manifest,finder,outpost")
        -- Turn off every module except Heal: Outpost stays.
        env.settings.SellFromWindow.Value = false
        env.settings.BuyingEnabled.Value = false
        W.addon_settings.OutpostTransfer.Value = false
        W.addon_settings.OutpostTrade.Value = false
        W.addon_settings.OutpostManager.Value = false
        qm_frame(env)
        eq("TN1 only Heal on: Outpost stays", visible_bar_tabs(view.tab_buttons), "manifest,finder,outpost")
        -- Turn Heal off too: now no module has a line -> Outpost hidden.
        env.settings.HealTab.Value = false
        qm_frame(env)
        eq("TN1 all modules off: Outpost hidden", visible_bar_tabs(view.tab_buttons), "manifest,finder")
        eq("TN1 finder row matches", visible_bar_tabs(view.finder.buttons), "manifest,finder")
        -- Turn Sell back on: Outpost returns at once.
        env.settings.SellFromWindow.Value = true
        qm_frame(env)
        eq("TN1 Sell back on: Outpost returns", visible_bar_tabs(view.tab_buttons), "manifest,finder,outpost")
        eq("TN1 nothing logged", table.concat(h.qm_tablet_logs(env), "; "), "")
    end)

    run_test("TN2 (A3, A4, D7) Outpost terminal layout, status lines, ordered 1..6 lines, notes (including Buy cached "
        .. "below-desired without starting a count), dimmed reasons and stable numbering across dock/undock, cut tooltip "
        .. "fallback", function()
        local W, env = full_addon_world()
        local view = W.view
        -- Give 2 items desired amounts above aboard count so Buy note shows "2 below desired".
        local prefs = Quartermaster.tablet.item_prefs
        prefs.set_amount("revolver", 99)
        prefs.set_amount("weldingtool", 50)
        W.hurt(W.captain, { { 100, }, })
        local count_before = select(3, Quartermaster.tablet.counted())
        view.tab_buttons.outpost.OnClicked()
        for _ = 1, 5 do
            env.advance(env.now + 0.5)
            qm_frame(env)
        end
        local sv = view.outpost
        -- Terminal look: dark panel, green monospaced text, title, dashed rule.
        local bg = sv.panel.Color
        eq("TN2 dark panel", bg.R .. "," .. bg.G .. "," .. bg.B, "6,14,8")
        eq("TN2 title", sv.title.text, "OUTPOST TERMINAL")
        eq("TN2 monospaced title", sv.title.block.Font.monospaced, true)
        eq("TN2 rule", sv.rule.text, Quartermaster.terminal.RULE)
        -- Status lines: DOCKED AT, BALANCE, plus Manager's POPULATION, TAXES DUE, WEALTH.
        local stat_lines = {}
        for _, entry in ipairs(sv.stats) do stat_lines[#stat_lines + 1] = entry.text end
        local stat_str = table.concat(stat_lines, "\n")
        check("TN2 DOCKED AT YOUR OUTPOST", stat_str:find("DOCKED AT", 1, true) ~= nil
            and stat_str:find("YOUR OUTPOST", 1, true) ~= nil, stat_str)
        check("TN2 BALANCE", stat_str:find("BALANCE", 1, true) ~= nil and stat_str:find("44019 mk", 1, true) ~= nil,
            stat_str)
        check("TN2 Manager POPULATION/TAXES DUE/WEALTH", stat_str:find("POPULATION", 1, true) ~= nil
            and stat_str:find("TAXES DUE", 1, true) ~= nil and stat_str:find("WEALTH", 1, true) ~= nil, stat_str)
        -- Exact order 1..6 and right-side notes.
        local expected = {
            { "sell", "[1] SELL", "sell to this outpost's stores", "GREEN", },
            { "buy", "[2] BUY", "2 below desired", "GREEN", },
            { "heal", "[3] HEAL CREW", "1 hurt, 100 mk", "GREEN", },
            { "outpost_transfer", "[4] TRANSFER ITEMS", "outpost <-> sub", "GREEN", },
            { "trade", "[5] ARRANGE TRADES", "Wealth 38", "GREEN", },
            { "manager", "[6] MANAGE OUTPOST", "1240 mk taxes due", "GREEN", },
        }
        eq("TN2 six lines", #sv.cmd_list, 6)
        for i, want in ipairs(expected) do
            local entry = sv.cmd_list[i]
            eq("TN2 line " .. i .. " key", sv.cmd[want[1]] == entry, true)
            eq("TN2 line " .. i .. " text", entry.left.text .. " | " .. entry.right.text .. " | " .. tostring(entry.left.color),
                want[2] .. " | " .. want[3] .. " | " .. want[4])
        end
        -- Buy's below-desired note never started a new Manifest count while on Outpost menu.
        eq("TN2 Buy note did not start a count", select(3, Quartermaster.tablet.counted()), count_before)
        eq("TN2 Buy note not scanning", Quartermaster.tablet.is_scanning(), false)
        -- Undock: ALL 6 numbers stay in place, dimmed with reasons, NOT DOCKED shown.
        W.undock(Submarine.MainSub, W.outpost)
        for _ = 1, 5 do
            env.advance(env.now + 0.6)
            qm_frame(env)
        end
        eq("TN2 NOT DOCKED", sv.stats[1].text:find("NOT DOCKED", 1, true) ~= nil, true)
        eq("TN2 still 6 lines when undocked", #sv.cmd_list, 6)
        local undocked_want = {
            "[1] SELL | not docked | DIM",
            "[2] BUY | not docked | DIM",
            "[3] HEAL CREW | not docked | DIM",
            "[4] TRANSFER ITEMS | your own outpost only | DIM",
            "[5] ARRANGE TRADES | your own outpost only | DIM",
            "[6] MANAGE OUTPOST | your own outpost only | DIM",
        }
        for i, want in ipairs(undocked_want) do
            local e = sv.cmd_list[i]
            eq("TN2 undocked line " .. i, e.left.text .. " | " .. e.right.text .. " | " .. tostring(e.left.color), want)
        end
        -- Picking a dimmed line logs its reason.
        sv.cmd_list[1].button.OnClicked()
        qm_frame(env)
        eq("TN2 picking dimmed logs reason", outpost_log(), "SELL: not docked.")
        -- Dock at ordinary outpost (not own outpost): 1..3 live, 4..6 dimmed "your own outpost only", numbers unchanged!
        W.dock(Submarine.MainSub, W.outpost)
        env.level.IsLoadedTeam1Outpost = false
        for _ = 1, 5 do
            env.advance(env.now + 0.6)
            qm_frame(env)
        end
        eq("TN2 ordinary outpost: Sell [1] live", sv.cmd_list[1].left.text .. "/" .. sv.cmd_list[1].left.color,
            "[1] SELL/GREEN")
        eq("TN2 ordinary outpost: Transfer [4] dimmed", sv.cmd_list[4].left.text .. "/" .. sv.cmd_list[4].right.text
            .. "/" .. sv.cmd_list[4].left.color, "[4] TRANSFER ITEMS/your own outpost only/DIM")
        -- Greyed module with NO note shows tooltip cut via ui.cut_text with whole text as tooltip.
        local long_tip = string.rep("Very long tooltip reason for greyed module ", 6)
        local no_note_tab = {
            id = "nonote", name = "NoNote", menu_order = 7,
            label = function() return "NoNote" end,
            unavailable = function() return "Off." end,
            state = function() return "greyed", long_tip end,
            build = function(v) return { panel = GUI.Frame(GUI.RectTransform(Vector2(1, 1), v.body.RectTransform), nil), } end,
            render = function() return false end,
        }
        Quartermaster.tablet.add_tab(no_note_tab)
        view.tab_seen.nonote = { state = "hidden", tip = "", note = nil, }
        qm_frame(env)
        qm_frame(env)
        local nn = sv.cmd.nonote
        check("TN2 greyed no-note cut to column", nn ~= nil and #nn.right.text < #long_tip and nn.right.text:sub(-3) == "...",
            nn and nn.right.text or "nil")
        eq("TN2 greyed no-note full tooltip", nn.button.ToolTip.SanitizedValue, long_tip)
    end)

    run_test("TN3 (A5) number keys work on Outpost and Manage (not hotbar), reach hotbar on Sell and when something "
        .. "else wants keys; key 0 goes back to Outpost on Manage only", function()
        local W, env = full_addon_world()
        local view = W.view
        view.tab_buttons.outpost.OnClicked()
        for _ = 1, 4 do
            env.advance(env.now + 0.5)
            qm_frame(env)
        end
        -- On Outpost: key 1 picks SELL and keeps 1 from hotbar.
        eq("TN3 D1 on Outpost opens Sell, not hotbar", tostring(press_key(env, W, "D1")) .. "/" .. view.tab, "false/sell")
        -- On Sell (a list screen): number keys and 0 reach hotbar!
        qm_frame(env)
        eq("TN3 D1 on Sell reaches hotbar", tostring(press_key(env, W, "D1")) .. "/" .. view.tab, "true/sell")
        eq("TN3 D0 on Sell reaches hotbar", tostring(press_key(env, W, "D0")) .. "/" .. view.tab, "true/sell")
        -- Back on Outpost: key 0 is NOT taken on Outpost (reaches hotbar).
        qm_find(view.root, "qm_strip:back").OnClicked()
        qm_frame(env)
        qm_frame(env)
        eq("TN3 back on Outpost", view.tab, "outpost")
        eq("TN3 D0 on Outpost reaches hotbar", tostring(press_key(env, W, "D0")) .. "/" .. view.tab, "true/outpost")
        -- NumPad6 on Outpost opens Manage, not hotbar.
        eq("TN3 NumPad6 on Outpost opens Manage", tostring(press_key(env, W, "NumPad6")) .. "/" .. view.tab, "false/manager")
        qm_frame(env)
        qm_frame(env)
        -- On Manage: D0 returns to Outpost, not hotbar!
        eq("TN3 D0 on Manage returns to Outpost", tostring(press_key(env, W, "D0")) .. "/" .. view.tab, "false/outpost")
        qm_frame(env)
        -- When InputBlockingMenuOpen is true on Outpost: D1 reaches hotbar and does not switch tabs.
        GUI.InputBlockingMenuOpen = true
        qm_frame(env)
        eq("TN3 menu open on Outpost: D1 reaches hotbar", tostring(press_key(env, W, "D1")) .. "/" .. view.tab,
            "true/outpost")
        GUI.InputBlockingMenuOpen = false
    end)

    run_test("TN4 (A6, D5) sub-screen strip on Sell/Buy/Transfer/Trades/Manage: back label, sibling buttons, dimmed "
        .. "greyed sibling, one-click Sell->Buy, hidden/zero-space on Manifest/Outpost and absent on Finder frame", function()
        local W, env = full_addon_world()
        local view = W.view
        -- On Manifest: strip hidden, IgnoreLayoutGroups true, RelativeSize.Y == 0.
        eq("TN4 Manifest: strip hidden", tostring(view.strip.Visible) .. "/" .. tostring(view.strip.IgnoreLayoutGroups)
            .. "/" .. tostring(view.strip.RectTransform.RelativeSize.Y), "false/true/0")
        -- Not added to Item Finder's frame.
        eq("TN4 Finder frame has no strip", qm_find(W.mm.GuiFrame, "qm_strip"), nil)
        -- On Outpost menu: strip hidden, zero space.
        view.tab_buttons.outpost.OnClicked()
        qm_frame(env)
        eq("TN4 Outpost: strip hidden", tostring(view.strip.Visible) .. "/" .. tostring(view.strip.RectTransform.RelativeSize.Y),
            "false/0")
        -- On Sell: strip shown with "< OUTPOST", siblings in order, Sell highlighted, one-click to Buy.
        Quartermaster.tablet.show_tab(view, "sell")
        qm_frame(env)
        eq("TN4 Sell: strip visible", view.strip.Visible, true)
        eq("TN4 Sell: back label", view.strip_back.Text.Value, "< OUTPOST")
        local ids = {}
        for _, e in ipairs(view.strip_buttons) do
            if e.button.Visible then ids[#ids + 1] = e.id .. "=" .. e.button.Text.Value end
        end
        eq("TN4 strip siblings in menu_order", table.concat(ids, ","),
            "sell=SELL,buy=BUY,outpost_transfer=TRANSFER,trade=TRADES,manager=MANAGE")
        eq("TN4 Heal not in strip", qm_find(view.root, "qm_strip:heal"), nil)
        eq("TN4 Sell selected on strip", qm_find(view.root, "qm_strip:sell").Selected, true)
        eq("TN4 Outpost selected on top bar while on Sell", view.tab_buttons.outpost.Selected, true)
        -- One click from Sell to Buy.
        qm_find(view.root, "qm_strip:buy").OnClicked()
        qm_frame(env)
        eq("TN4 Sell -> Buy one click", view.tab, "buy")
        eq("TN4 Buy selected on strip", qm_find(view.root, "qm_strip:buy").Selected, true)
        -- On Manage: back label is "< [0] OUTPOST".
        qm_find(view.root, "qm_strip:manager").OnClicked()
        qm_frame(env)
        eq("TN4 Manage: back label has [0]", view.strip_back.Text.Value, "< [0] OUTPOST")
        -- Ordinary outpost: Transfer/Trades/Manage dimmed and disabled on strip with tooltip.
        Quartermaster.tablet.show_tab(view, "sell")
        env.level.IsLoadedTeam1Outpost = false
        for _ = 1, 4 do
            env.advance(env.now + 0.6)
            qm_frame(env)
        end
        local tr_btn = qm_find(view.root, "qm_strip:trade")
        eq("TN4 greyed sibling dimmed/disabled", md_look(tr_btn), "visible/false")
        check("TN4 greyed sibling tooltip", tr_btn.ToolTip.SanitizedValue ~= "")
        tr_btn.OnClicked()
        eq("TN4 clicking greyed sibling does nothing", view.tab, "sell")
        -- Back button returns to Outpost.
        view.strip_back.OnClicked()
        qm_frame(env)
        eq("TN4 back button returns to Outpost", view.tab, "outpost")
    end)

    run_test("TN5 (A7, D6) Heal Y/N prompt: Y in same tick as click does nothing; quote rise pays nothing; question "
        .. "cancelled as No on menu left, window close, Escape, undock, round end, or Heal breaking", function()
        local function asked_world()
            local W, env = full_addon_world()
            W.hurt(W.captain, { { 100, }, })
            W.view.tab_buttons.outpost.OnClicked()
            for _ = 1, 4 do
                env.advance(env.now + 0.5)
                qm_frame(env)
            end
            return W, env
        end
        -- Y landing in the same tick as the click that asked does nothing.
        local W, env = asked_world()
        press_key(env, W, "Y", function() W.view.outpost.cmd.heal.button.OnClicked() end)
        eq("TN5 Y same tick as click: still asking, nothing paid",
            tostring(Quartermaster.outpost_menu.get_state().question ~= nil) .. "/" .. #W.paid, "true/0")
        -- Next tick: Y answers Yes and heals!
        qm_frame(env)
        press_key(env, W, "Y")
        eq("TN5 Y next tick: paid 100", table.concat(W.paid, ",") .. "/" .. outpost_log(),
            "100/Healed 1 crew for 100 mk.")

        -- Quote rising between question and Yes pays nothing.
        W, env = asked_world()
        W.view.outpost.cmd.heal.button.OnClicked()
        qm_frame(env)
        W.hurt(W.captain, { { 150, }, })
        press_key(env, W, "Y")
        eq("TN5 quote rise: nothing paid", #W.paid .. "/" .. outpost_log(),
            "0/The price went up, so nobody was healed.")

        -- Escape answers No and keeps the window open.
        W, env = asked_world()
        W.view.outpost.cmd.heal.button.OnClicked()
        qm_frame(env)
        env.press_escape()
        eq("TN5 Escape: No, window stays", tostring(Quartermaster.outpost_menu.get_state().question) .. "/"
            .. tostring(W.view.closed) .. "/" .. outpost_log(), "nil/false/Nobody was healed.")

        -- Leaving menu (switching to Manifest) answers No.
        W, env = asked_world()
        W.view.outpost.cmd.heal.button.OnClicked()
        qm_frame(env)
        W.view.tab_buttons.manifest.OnClicked()
        qm_frame(env)
        eq("TN5 leaving menu: No", tostring(Quartermaster.outpost_menu.get_state().question) .. "/" .. outpost_log(),
            "nil/Nobody was healed.")

        -- Closing window answers No.
        W, env = asked_world()
        W.view.outpost.cmd.heal.button.OnClicked()
        qm_frame(env)
        qm_find(W.view.root, "qm_close").OnClicked()
        qm_frame(env)
        eq("TN5 window close: No", tostring(Quartermaster.outpost_menu.get_state().question) .. "/" .. outpost_log(),
            "nil/Nobody was healed.")

        -- Undocking answers No.
        W, env = asked_world()
        W.view.outpost.cmd.heal.button.OnClicked()
        qm_frame(env)
        W.undock(Submarine.MainSub, W.outpost)
        qm_frame(env)
        qm_frame(env)
        eq("TN5 undocking: No", tostring(Quartermaster.outpost_menu.get_state().question) .. "/" .. outpost_log(),
            "nil/Nobody was healed.")

        -- Round end clears question and log.
        W, env = asked_world()
        W.view.outpost.cmd.heal.button.OnClicked()
        qm_frame(env)
        Quartermaster.tablet.round_end()
        eq("TN5 round end: cleared", tostring(Quartermaster.outpost_menu.get_state().question) .. "/"
            .. #Quartermaster.outpost_menu.get_state().log, "nil/0")

        -- Heal module breaking cancels question as No.
        W, env = asked_world()
        W.view.outpost.cmd.heal.button.OnClicked()
        qm_frame(env)
        local real_state = Quartermaster.heal_tab.state
        Quartermaster.heal_tab.state = function() error("simulated heal crash", 0) end
        qm_frame(env)
        Quartermaster.heal_tab.state = real_state
        eq("TN5 Heal breaks: No", tostring(Quartermaster.outpost_menu.get_state().question) .. "/" .. outpost_log(),
            "nil/Nobody was healed.")
    end)

    run_test("TN6 (A8, A9) Manage, Trades and Outpost hide search box and category column (zero space); list screens "
        .. "keep them", function()
        local W, env = full_addon_world()
        local view = W.view
        local function chrome(id)
            if id == "manifest" then
                view.tab_buttons.manifest.OnClicked()
            else
                Quartermaster.tablet.show_tab(view, id)
            end
            qm_frame(env)
            local sc = view.place_row or view.search
            return view.tab .. ":" .. tostring(view.search.Visible) .. "/" .. tostring(sc.IgnoreLayoutGroups == true)
                .. "/" .. tostring(sc.RectTransform.RelativeSize.Y) .. "/" .. tostring(view.category_column.Visible)
                .. "/" .. tostring(view.category_column.IgnoreLayoutGroups == true)
        end
        eq("TN6 Manifest has search + categories", chrome("manifest"), "manifest:true/false/0.07/true/false")
        eq("TN6 Outpost hides search + categories", chrome("outpost"), "outpost:false/true/0/false/true")
        eq("TN6 Manager hides search + categories", chrome("manager"), "manager:false/true/0/false/true")
        eq("TN6 Trade hides search + categories", chrome("trade"), "trade:false/true/0/false/true")
        eq("TN6 Sell keeps search + categories", chrome("sell"), "sell:true/false/0.07/true/false")
        eq("TN6 Buy keeps search + categories", chrome("buy"), "buy:true/false/0.07/true/false")
        eq("TN6 Transfer keeps search + categories", chrome("outpost_transfer"), "outpost_transfer:true/false/0.07/true/false")
    end)

    run_test("TN7 (A11, D2) base mod works without add-on; add-on tab without any new fields gets menu line and strip "
        .. "entry; missing or broken menu module falls back to full top bar", function()
        -- (a) Base mod alone (Sell, Buy, Heal).
        local env = h.new_env({ multiplayer = false, })
        env.settings.BuyingEnabled.Value = true
        env.load_mod()
        local W = h.sl_world(env)
        add_clinic(env, W)
        W.hurt(W.captain, { { 50, }, })
        qm_think(env)
        local view = h.sl_view(W)
        view.tab_buttons.outpost.OnClicked()
        for _ = 1, 4 do
            env.advance(env.now + 0.5)
            qm_frame(env)
        end
        local keys = {}
        for i, e in ipairs(view.outpost.cmd_list) do keys[i] = e.left.text end
        eq("TN7a base mod alone: Sell, Buy, Heal", table.concat(keys, ","), "[1] SELL,[2] BUY,[3] HEAL CREW")

        -- (b) Old-style add-on tab (0.3.1-like: no menu_order, menu_label, strip_label, plain, or 3rd state value;
        -- returns "hidden" when away): gets a menu line after ordered tabs and a strip entry, opens cleanly.
        env = h.new_env({ multiplayer = false, })
        env.settings.BuyingEnabled.Value = true
        local legacy = md_stub_tab(env, { id = "legacy_tab", switch = "LegacyTab", label = "Legacy", })
        md_load(env, { { name = "legacy_mod", parent = "tablet", }, }, { legacy_mod = legacy, })
        W = h.sl_world(env)
        add_clinic(env, W)
        qm_think(env)
        view = h.sl_view(W)
        view.tab_buttons.outpost.OnClicked()
        for _ = 1, 4 do
            env.advance(env.now + 0.5)
            qm_frame(env)
        end
        local e4 = view.outpost.cmd_list[4]
        eq("TN7b legacy tab gets line 4 in capitals", e4 ~= nil and e4.left.text or nil, "[4] LEGACY")
        local strip_leg = qm_find(view.root, "qm_strip:legacy_tab")
        check("TN7b legacy tab gets strip entry", strip_leg ~= nil and strip_leg.Text.Value == "LEGACY")
        e4.button.OnClicked()
        qm_frame(env)
        eq("TN7b legacy tab opens from menu", view.tab, "legacy_tab")
        eq("TN7b strip shows on legacy tab", view.strip.Visible, true)
        env.settings.LegacyTab.Value = false
        qm_frame(env)
        eq("TN7b legacy hidden -> back to Manifest", view.tab, "manifest")

        -- (c) Menu module missing at load: falls back to full bar, strip hidden.
        env = h.new_env({ multiplayer = false, })
        env.settings.BuyingEnabled.Value = true
        md_load(env, nil, { outpost_menu = "simulated menu load failure", })
        W = h.sl_world(env)
        h.qm_finder_tablet(env, W, W.tablet)
        qm_think(env)
        view = h.sl_view(W)
        eq("TN7c missing menu: fallback bar", visible_bar_tabs(view.tab_buttons), "manifest,finder,sell,buy")
        eq("TN7c missing menu: finder fallback bar", visible_bar_tabs(view.finder.buttons), "manifest,finder,sell,buy")
        eq("TN7c missing menu: has_menu false", Quartermaster.tablet.has_menu(), false)
        view.tab_buttons.sell.OnClicked()
        qm_frame(env)
        eq("TN7c missing menu: Sell reachable, strip stays hidden", view.tab .. "/" .. tostring(view.strip.Visible),
            "sell/false")

        -- (d) Menu module breaks at runtime: falls back to full bar and hides strip.
        env = h.new_env({ multiplayer = false, })
        env.settings.BuyingEnabled.Value = true
        env.load_mod()
        W = h.sl_world(env)
        add_clinic(env, W)
        local mm = h.qm_finder_tablet(env, W, W.tablet)
        qm_think(env)
        view = h.sl_view(W)
        view.tab_buttons.outpost.OnClicked()
        qm_frame(env)
        eq("TN7d before break: 3 tabs", visible_bar_tabs(view.tab_buttons), "manifest,finder,outpost")
        local real_render = Quartermaster.outpost_menu.render
        Quartermaster.outpost_menu.render = function() error("simulated menu crash", 0) end
        qm_frame(env)
        Quartermaster.outpost_menu.render = real_render
        eq("TN7d broken menu: back on Manifest, full bar", view.tab .. "|" .. visible_bar_tabs(view.tab_buttons),
            "manifest|manifest,finder,sell,buy")
        eq("TN7d broken menu: finder row falls back too", md_look(md_finder_button(mm, "sell")), "visible/true")
        view.tab_buttons.sell.OnClicked()
        qm_frame(env)
        eq("TN7d broken menu: Sell reachable, no strip", view.tab .. "/" .. tostring(view.strip.Visible), "sell/false")
        view.tab_buttons.buy.OnClicked()
        qm_frame(env)
        eq("TN7d broken menu: Buy reachable, no strip", view.tab .. "/" .. tostring(view.strip.Visible), "buy/false")
    end)

    run_test("TN8 English.xml matches every text in outpost_menu.lua and strip/menu texts in tablet.lua and sell_tab.lua",
        function()
        local function read(path)
            local f = assert(io.open(h.mod_dir .. path, "rb"))
            local s = f:read("*a")
            f:close()
            return s
        end
        local english = read("/Texts/English.xml")
        local src = (read("/Lua/outpost_menu.lua") .. "\n" .. read("/Lua/sell_tab.lua") .. "\n"
            .. read("/Lua/tablet.lua")):gsub('"%s*%.%.%s*"', "")
        local n = 0
        for tag, fallback in src:gmatch('text%("quartermaster%.(%w+)",%s*"([^"]*)"%)') do
            if tag:find("^outpost") or tag:find("^strip") or tag:find("^menu") or tag:find("^sellnote")
                or tag == "taboutpost" then
                n = n + 1
                local xml_text = english:match("<quartermaster%." .. tag .. ">([^<]*)</quartermaster%." .. tag .. ">")
                if xml_text ~= nil then
                    xml_text = xml_text:gsub("&lt;", "<"):gsub("&gt;", ">"):gsub("&amp;", "&")
                end
                eq("TN8 " .. tag, xml_text, fallback)
            end
        end
        check("TN8 all new base-mod texts checked", n >= 25, tostring(n))
    end)

    run_test("TN9 (F1, F2, F7) docked outpost with no friendly store shows 'no friendly store here' (tooltips stay); "
        .. "Heal click lock shows 'one moment' and ask() matches; Heal short of money shows '<n> hurt, <price>: not enough'",
        function()
        local W, env = full_addon_world({ money = 200, })
        local view = W.view
        view.tab_buttons.outpost.OnClicked()
        for _ = 1, 5 do
            env.advance(env.now + 0.5)
            qm_frame(env)
        end
        local sv = view.outpost

        -- F1a: docked at a non-friendly outpost (IsLoadedOutpost true, IsLoadedFriendlyOutpost false).
        env.level.IsLoadedOutpost = true
        env.level.IsLoadedFriendlyOutpost = false
        for _ = 1, 3 do
            env.advance(env.now + 0.6)
            qm_frame(env)
        end
        eq("TN9 F1a Sell note", sv.cmd.sell.right.text, "no friendly store here")
        eq("TN9 F1a Buy note", sv.cmd.buy.right.text, "no friendly store here")
        eq("TN9 F1a Sell tooltip stays", view.tab_seen.sell.tip,
            "Selling works only while the sub is docked at a friendly outpost with a store.")
        eq("TN9 F1a Buy tooltip stays", view.tab_seen.buy.tip,
            "Buying works only while the sub is docked at a friendly outpost with a store.")
        sv.cmd.sell.button.OnClicked()
        qm_frame(env)
        eq("TN9 F1a picking Sell logs reason", outpost_log(), "SELL: no friendly store here.")
        sv.cmd.buy.button.OnClicked()
        qm_frame(env)
        eq("TN9 F1a picking Buy logs reason", outpost_log(), "BUY: no friendly store here.")

        -- F1b: docked at a friendly outpost with no stores.
        env.level.IsLoadedFriendlyOutpost = true
        local saved_stores = env.location.Stores
        env.location.Stores = {}
        for _ = 1, 3 do
            env.advance(env.now + 0.6)
            qm_frame(env)
        end
        eq("TN9 F1b friendly no stores Sell note", sv.cmd.sell.right.text, "no friendly store here")
        eq("TN9 F1b friendly no stores Buy note", sv.cmd.buy.right.text, "no friendly store here")
        eq("TN9 F1b Sell tooltip stays", view.tab_seen.sell.tip,
            "Selling works only while the sub is docked at a friendly outpost with a store.")

        -- F1c: undocked shows "not docked".
        env.location.Stores = saved_stores
        W.undock(Submarine.MainSub, W.outpost)
        for _ = 1, 3 do
            env.advance(env.now + 0.6)
            qm_frame(env)
        end
        eq("TN9 F1c undocked Sell note", sv.cmd.sell.right.text, "not docked")
        eq("TN9 F1c undocked Buy note", sv.cmd.buy.right.text, "not docked")

        -- Redock with 3 hurt crew for 420 mk and balance 200 mk -> F7.
        W.dock(Submarine.MainSub, W.outpost)
        local c3 = { _clr_type = "Barotrauma.Character", ID = 3, Name = "Mechanic", TeamID = "Team1",
            IsDead = false, Removed = false, CharacterHealth = { _wounds = { { 120, }, }, }, }
        c3.Info = { _clr_type = "Barotrauma.CharacterInfo", ID = 3, Character = c3, }
        W.infos[#W.infos + 1] = c3.Info
        W.hurt(W.captain, { { 200, }, })
        W.hurt(W.security, { { 100, }, })
        for _ = 1, 4 do
            env.advance(env.now + 0.6)
            qm_frame(env)
        end
        eq("TN9 F7 short note shows count, price, reason", sv.cmd.heal.right.text .. "/" .. sv.cmd.heal.left.color,
            "3 hurt, 420 mk: not enough/DIM")
        local q_s, why_s = Quartermaster.heal_tab.ask()
        eq("TN9 F7 ask() gives formatted reason", tostring(q_s) .. "/" .. tostring(why_s),
            "nil/3 hurt, 420 mk: not enough")
        sv.cmd.heal.button.OnClicked()
        qm_frame(env)
        eq("TN9 F7 picking logs count, price, reason", outpost_log(), "HEAL CREW: 3 hurt, 420 mk: not enough.")

        -- F2: Heal click lock shows "one moment" (never offer), ask() returns same reason.
        W.wallet = 1000
        for _ = 1, 4 do
            env.advance(env.now + 0.6)
            qm_frame(env)
        end
        eq("TN9 F2 ready before heal", sv.cmd.heal.right.text .. "/" .. sv.cmd.heal.left.color, "3 hurt, 420 mk/GREEN")
        sv.cmd.heal.button.OnClicked()
        qm_frame(env)
        sv.yes.button.OnClicked()
        -- Leave a wound behind right after healing while CLICK_LOCK (1.0s) is still running.
        W.hurt(W.captain, { { 40, }, })
        env.advance(env.now + 0.3)
        qm_frame(env)
        qm_frame(env)
        eq("TN9 F2 locked note is 'one moment'", sv.cmd.heal.right.text .. "/" .. sv.cmd.heal.left.color,
            "one moment/DIM")
        local q_l, why_l = Quartermaster.heal_tab.ask()
        eq("TN9 F2 ask() during lock", tostring(q_l) .. "/" .. tostring(why_l), "nil/one moment")
        sv.cmd.heal.button.OnClicked()
        qm_frame(env)
        eq("TN9 F2 picking during lock logs 'one moment'", outpost_log(), "HEAL CREW: one moment.")
    end)

    run_test("TN10 (F6, F8) menu breaking while on Sell hides strip; search box selected before Outpost opens is "
        .. "deselected; strip.build builds at STRIP_HEIGHT before hiding", function()
        -- F6: intercept GUI.Button during build_view to confirm strip bar has STRIP_HEIGHT when labels are created.
        local env = h.new_env({ multiplayer = false, })
        env.settings.BuyingEnabled.Value = true
        env.load_mod()
        local W = h.sl_world(env)
        add_clinic(env, W)
        h.qm_finder_tablet(env, W, W.tablet)
        local real_btn = GUI.Button
        local strip_heights = {}
        GUI.Button = function(rt, label, align, style)
            local b = real_btn(rt, label, align, style)
            -- Walk parent chain to find qm_strip_row -> qm_strip.
            local g = rt and rt.Parent and rt.Parent.GUIComponent or nil
            local bar = g and g.RectTransform and g.RectTransform.Parent and g.RectTransform.Parent.GUIComponent or nil
            if bar ~= nil and bar.UserData == "qm_strip" then
                strip_heights[#strip_heights + 1] = bar.RectTransform.RelativeSize.Y
            end
            return b
        end
        qm_think(env)
        GUI.Button = real_btn
        local view = h.sl_view(W)
        check("TN10 F6 captured strip buttons during build", #strip_heights >= 3, tostring(#strip_heights))
        for i, hh in ipairs(strip_heights) do
            eq("TN10 F6 strip button " .. i .. " built at STRIP_HEIGHT", hh, Quartermaster.tablet.STRIP_HEIGHT)
        end
        eq("TN10 F6 strip hidden after build on Manifest", view.strip.Visible, false)

        -- F8b: search box selected before Outpost opens is deselected, so number keys work on Outpost.
        view.search.Select()
        eq("TN10 F8b search selected on Manifest", tostring(view.search.Selected) .. "/"
            .. tostring(GUI.KeyboardDispatcher.Subscriber == view.search), "true/true")
        local des_before = view.search.deselects
        view.tab_buttons.outpost.OnClicked()
        qm_frame(env)
        qm_frame(env)
        eq("TN10 F8b Outpost opened", view.tab, "outpost")
        eq("TN10 F8b search deselected", tostring(view.search.Selected) .. "/"
            .. tostring(GUI.KeyboardDispatcher.Subscriber) .. "/" .. tostring(view.search.deselects > des_before),
            "false/nil/true")
        eq("TN10 F8b D1 works on Outpost right after", tostring(press_key(env, W, "D1")) .. "/" .. view.tab,
            "false/sell")

        -- F8a: menu breaking while window is on Sell hides the strip and restores full top bar.
        qm_frame(env)
        eq("TN10 F8a on Sell with strip visible", view.tab .. "/" .. tostring(view.strip.Visible) .. "/"
            .. tostring(view.strip.RectTransform.RelativeSize.Y),
            "sell/true/" .. tostring(Quartermaster.tablet.STRIP_HEIGHT))
        local real_state = Quartermaster.outpost_menu.state
        Quartermaster.outpost_menu.state = function() error("simulated menu state crash", 0) end
        qm_frame(env)
        Quartermaster.outpost_menu.state = real_state
        eq("TN10 F8a stays on Sell, strip hidden and zero height", view.tab .. "/" .. tostring(view.strip.Visible)
            .. "/" .. tostring(view.strip.IgnoreLayoutGroups) .. "/"
            .. tostring(view.strip.RectTransform.RelativeSize.Y), "sell/false/true/0")
        eq("TN10 F8a top bar falls back to full bar", visible_bar_tabs(view.tab_buttons), "manifest,finder,sell,buy")
        eq("TN10 F8a Sell selected in fallback bar", view.tab_buttons.sell.Selected, true)
    end)

    run_test("TN12 a window kept across a round end shows the new round's menu, not the last one's (docked after undocked, "
        .. "and the other way round)", function()
        for _, first_docked in ipairs({ false, true, }) do
            local env = h.new_env({ multiplayer = false, })
            env.settings.BuyingEnabled.Value = true
            env.settings.HealTab.Value = false
            env.load_mod()
            local W = h.sl_world(env)
            add_clinic(env, W)
            h.qm_finder_tablet(env, W, W.tablet)
            local main, away = Submarine.MainSub, env.level.IsLoadedOutpost
            local connected = main.GetConnectedSubs
            local function set_docked(on)
                env.level.IsLoadedOutpost = on and away
                env.level.IsLoadedFriendlyOutpost = on
                main.GetConnectedSubs = on and connected or function() return {} end
            end
            set_docked(first_docked)
            qm_think(env)
            local view = h.sl_view(W)
            view.tab_buttons.outpost.OnClicked()
            qm_frame(env)
            local sv = view.outpost
            local want = { [true] = "DOCKED AT", [false] = "NOT DOCKED", }
            local name = "TN12 first docked=" .. tostring(first_docked)
            check(name .. " drawn", sv.stats[1].text:sub(1, #want[first_docked]) == want[first_docked], sv.stats[1].text)
            Quartermaster.outpost_menu.round_end()
            set_docked(not first_docked)
            for _ = 1, 6 do
                env.advance(env.now + 0.6)
                qm_frame(env)
            end
            check(name .. " header after the round", sv.stats[1].text:sub(1, #want[not first_docked])
                == want[not first_docked], sv.stats[1].text)
            eq(name .. " Sell line after the round", sv.cmd.sell.left.color, first_docked and "DIM" or "GREEN")
        end
    end)

    run_test("TN11 (F3) idle menu and Manage stay under 1 KB/frame over 1000 frames; cached tab order invalidates on "
        .. "add_tab; pick acts on live state not cached line", function()
        local W, env = full_addon_world()
        local view = W.view
        local prefs = Quartermaster.tablet.item_prefs
        prefs.set_amount("revolver", 99)
        prefs.set_amount("weldingtool", 50)
        W.hurt(W.captain, { { 100, }, })

        -- Cached tab order returns same table until add_tab invalidates it.
        local order1 = Quartermaster.tablet.menu_tabs()
        local order2 = Quartermaster.tablet.menu_tabs()
        eq("TN11 menu_tabs cached", order1 == order2, true)

        view.tab_buttons.outpost.OnClicked()
        for _ = 1, 6 do
            env.advance(env.now + 0.5)
            qm_frame(env)
        end

        local tick_fn = env.hooks.think["Quartermaster.tablet"]
        -- MoonSharp's collectgarbage gives no count: there the frames still run, and the sizes read 0.
        local has_count = type(collectgarbage("count")) == "number"
        local function measure_kb(fn)
            for _ = 1, 10 do fn() end
            if not has_count then return 0 end
            collectgarbage("collect")
            collectgarbage("collect")
            local ok, res = pcall(function()
                collectgarbage("stop")
                local before = collectgarbage("count")
                for _ = 1, 1000 do fn() end
                local after = collectgarbage("count")
                return (after - before) / 1000
            end)
            collectgarbage("restart")
            assert(ok, res)
            return res
        end

        -- Measure menu render + non-stubbed tab calls (state/menu_status/menu_read/menu_tabs) on idle menu.
        local now = env.now
        local menu_render_kb = measure_kb(function()
            Quartermaster.outpost_menu.render(view, view.outpost)
            Quartermaster.outpost_menu.state(now)
            Quartermaster.outpost_menu.read(now, true)
            Quartermaster.tablet.menu_tabs()
            Quartermaster.sell_tab.state(now)
            Quartermaster.buy_tab.state(now)
            Quartermaster.heal_tab.menu_read(now, true)
            QuartermasterOutpost.manager_tab.menu_status()
            QuartermasterOutpost.manager_tab.menu_read(now, true)
        end)
        check("TN11 menu render+state+status+read < 1 KB/frame", menu_render_kb < 1.0,
            string.format("%.3f KB/frame", menu_render_kb))

        local menu_tick_kb = measure_kb(function() tick_fn(1 / 60) end)

        -- Switch to Manage and measure.
        Quartermaster.tablet.show_tab(view, "manager")
        for _ = 1, 6 do
            env.advance(env.now + 0.5)
            qm_frame(env)
        end
        local manage_render_kb = measure_kb(function()
            QuartermasterOutpost.manager_tab.render(view, view.manager)
        end)
        check("TN11 Manage render < 1 KB/frame", manage_render_kb < 1.0,
            string.format("%.3f KB/frame", manage_render_kb))
        local manage_tick_kb = measure_kb(function() tick_fn(1 / 60) end)

        -- Manifest baseline tick to verify net tick+render added by this branch is under 1 KB/frame.
        view.tab_buttons.manifest.OnClicked()
        for _ = 1, 6 do
            env.advance(env.now + 0.5)
            qm_frame(env)
        end
        local manifest_tick_kb = measure_kb(function() tick_fn(1 / 60) end)
        check("TN11 menu tick delta vs Manifest < 1 KB/frame", (menu_tick_kb - manifest_tick_kb) < 1.0,
            string.format("menu=%.3f manifest=%.3f delta=%.3f KB/frame",
                menu_tick_kb, manifest_tick_kb, menu_tick_kb - manifest_tick_kb))
        check("TN11 Manage tick delta vs Manifest < 1 KB/frame", (manage_tick_kb - manifest_tick_kb) < 1.0,
            string.format("manage=%.3f manifest=%.3f delta=%.3f KB/frame",
                manage_tick_kb, manifest_tick_kb, manage_tick_kb - manifest_tick_kb))

        -- Pick acts on LIVE state, not on the cached line.
        view.tab_buttons.outpost.OnClicked()
        qm_frame(env)
        qm_frame(env)
        eq("TN11 cached line 1 is ok", Quartermaster.outpost_menu.get_state().lines[1].state, "ok")
        -- Undock and let poll_state update tab_status while suppressing outpost_menu.render so cached line stays "ok".
        W.undock(Submarine.MainSub, W.outpost)
        local real_render = Quartermaster.outpost_menu.render
        Quartermaster.outpost_menu.render = function() return false end
        env.advance(env.now + 0.6)
        qm_frame(env)
        Quartermaster.outpost_menu.render = real_render
        eq("TN11 cached line still says ok", Quartermaster.outpost_menu.get_state().lines[1].state, "ok")
        view.outpost.cmd.sell.button.OnClicked()
        eq("TN11 pick acted on live greyed state (stayed on Outpost)", view.tab .. "/" .. outpost_log(),
            "outpost/SELL: not docked.")

        -- Adding a tab invalidates the cached tab order.
        local extra_tab = {
            id = "extra_cached_test", name = "Extra", menu_order = 9,
            label = function() return "Extra" end,
            unavailable = function() return "Off." end,
            state = function() return "greyed", "no" end,
            build = function(v) return { panel = GUI.Frame(GUI.RectTransform(Vector2(1, 1), v.body.RectTransform), nil), } end,
            render = function() return false end,
        }
        Quartermaster.tablet.add_tab(extra_tab)
        local order3 = Quartermaster.tablet.menu_tabs()
        check("TN11 add_tab invalidates cached menu_tabs", order3 ~= order1 and #order3 == #order1 + 1,
            tostring(#order1) .. " -> " .. tostring(#order3))
    end)
end
