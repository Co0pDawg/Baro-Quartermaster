-- Offline tests for the 3-tab window bar, the Outpost terminal menu, the sub-screen strip, shared terminal.lua keys,
-- plain tabs, Heal Y/N confirmation, the terminal look on list screens and the Manifest, and menu fallback / old
-- add-on compatibility (A1-A11).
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

    local function count_logs(env, a, b)
        local n = 0
        for _, line in ipairs(h.qm_tablet_logs(env)) do
            if line:find(a, 1, true) ~= nil and (b == nil or line:find(b, 1, true) ~= nil) then n = n + 1 end
        end
        return n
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
        W.outpost_term = attach_term(W.outpost)
        W.sub_term = attach_term(Submarine.MainSub)
        W.attach_term = attach_term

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
        W.population = 14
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
            -- The amount is read live, as the game's resource gives it.
            return setmetatable({
                Hidden = false,
                Prefab = { Identifier = { _clr_type = "Barotrauma.Identifier", Value = id, }, Name = RawLString(name), },
                GetAmountText = function() return RawLString("Average") end,
            }, { __index = function(_, key)
                if key == "DisplayedAmountInt" then return W.amounts[id] end
                return nil
            end, })
        end
        W.syncs = 0
        W.sync_raise = false
        W.data_raise = false
        local res_mgr = {
            SyncResourcesWithLoadedOutpostItems = function()
                if W.sync_raise then error("simulated sync failure", 0) end
                W.syncs = W.syncs + 1
            end,
            TryGetResource = function(id)
                local n = W.amounts[id.Value]
                if n == nil then return false, nil end
                return true, { Amount = n, DisplayName = RawLString(id.Value), }
            end,
        }
        W.res_mgr = res_mgr
        setmetatable(res_mgr, { __index = function(_, key)
            if key ~= "Resources" then return nil end
            return h.make_iter({ make_res("wealth", "Wealth"), make_res("food", "Food"), })
        end, })
        W.outpost_data = setmetatable({}, { __index = function(_, key)
            if key == "DwellerManager" then return { CurrentPopulation = W.population, } end
            if key == "OutpostWalletBalance" then return W.balance end
            if key == "IsPlayerOwned" then return true end
            if key == "ResourceManager" then return res_mgr end
            return nil
        end, })
        env.statics["HomeAndHarbor.PersistentOutpostData"] = {
            GetPersistentOutpostData = function()
                if W.data_raise then error("simulated outpost data failure", 0) end
                return W.outpost_data
            end,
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
        if opts.manager_commands then
            local opts_list = trade_ev.Actions[1].Options
            opts_list[#opts_list + 1] = {
                _clr_type = "Barotrauma.ConversationAction+OptionActionGroup",
                Text = "outpostmanagermenu.collectmoney",
                Actions = {
                    {
                        _clr_type = "HomeAndHarbor.CollectOutpostMoneyAction",
                        BuildMessageAndApply = function()
                            local moved = W.balance
                            W.balance = 0
                            W.wallet = W.wallet + moved
                            return RawLString("collected")
                        end,
                    },
                },
            }
            opts_list[#opts_list + 1] = {
                _clr_type = "Barotrauma.ConversationAction+OptionActionGroup",
                Text = "outpostmanagermenu.outpostmanagementinterface",
                Actions = { { _clr_type = "HomeAndHarbor.OpenOutpostManagementUIAction", }, },
            }
        end
        env.statics["Barotrauma.EventSet"] = {
            GetEventPrefab = function()
                return { _clr_type = "Barotrauma.EventPrefab", CreateInstance = function() return trade_ev end, }
            end,
        }
        Game.GameSession.EventManager = { RandomSeed = 1, }

        local chunk = assert(loadfile(h.addon_dir .. "/Lua/Autorun/init.lua"))
        chunk(h.addon_dir, { Package = W.addon_pkg, Name = W.addon_pkg.Name, Path = h.addon_dir, })
        W.mm = h.qm_finder_tablet(env, W, W.tablet)
        if not opts.no_settle then
            qm_think(env)
            for _ = 1, 6 do
                env.advance(env.now + 0.5)
                qm_frame(env)
            end
            W.view = h.sl_view(W)
        end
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

    -- What a terminal screen's blocks show now (not the screen's own caches), "left | right" for a command.
    local function drawn(sv)
        local out = {}
        for _, e in ipairs(sv.stats) do out[#out + 1] = e.block.Text.SanitizedValue end
        for _, e in ipairs(sv.cmd_list) do
            out[#out + 1] = e.left.block.Text.SanitizedValue .. " | " .. e.right.block.Text.SanitizedValue
        end
        return table.concat(out, "\n")
    end

    run_test("TN13 the menu, Manage and the lines' notes are drawn again after each thing they show changed: the balance "
        .. "alone, the location's name, the panel's size, the texts, the Manager's status, Wealth, the taxes, the hurt "
        .. "crew at the same price, a line gone", function()
        local W, env = full_addon_world()
        local view = W.view
        local function settle(seconds)
            for _ = 1, (seconds or 3) * 10 do
                env.advance(env.now + 0.1)
                qm_frame(env)
            end
        end
        W.hurt(W.captain, { { 100, }, })
        view.tab_buttons.outpost.OnClicked()
        settle()
        local sv = view.outpost
        local function has(what, want, not_want)
            local now = drawn(sv)
            check("TN13 " .. what .. ": " .. want, now:find(want, 1, true) ~= nil, now)
            if not_want ~= nil then
                check("TN13 " .. what .. ": no longer " .. not_want, now:find(not_want, 1, true) == nil, now)
            end
        end
        has("at first", "44019 mk")
        has("at first", "DOCKED AT")
        has("at first", "YOUR OUTPOST")
        has("at first", "1 hurt, 100 mk")
        has("at first", "1240 mk taxes due")

        W.wallet = 43000
        settle()
        has("a balance-only change", "43000 mk", "44019")
        env.location.DisplayName = RawLString("Renamed Rock")
        settle()
        has("a renamed location", "RENAMED ROCK", "YOUR OUTPOST")
        -- The same 100 mk, two hurt: the count alone changed.
        W.hurt(W.captain, { { 60, }, })
        W.hurt(W.security, { { 40, }, })
        settle()
        has("two hurt at the same price", "2 hurt, 100 mk", "1 hurt")
        W.balance = 77
        settle()
        has("a changed tax sum: the status", "TAXES DUE", "1240")
        has("a changed tax sum: Manage's note", "77 mk taxes due", "1240")
        W.amounts.wealth = 91
        settle()
        has("a changed Wealth", "Wealth 91")
        has("a changed Wealth: the status", " 91", " 38")

        -- The panel resized: laid out again at the new width, with everything drawn on the new blocks.
        local before, content = drawn(sv), sv.content
        sv.panel.Rect = { X = 0, Y = 0, Width = sv.panel.Rect.Width + 100, Height = sv.panel.Rect.Height, }
        qm_frame(env)
        check("TN13 a wider panel: new blocks", sv.content ~= content)
        eq("TN13 a wider panel: the width", sv.width, math.floor(sv.panel.Rect.Width * Quartermaster.terminal.INSET))
        eq("TN13 a wider panel: the same lines", drawn(sv), before)
        content = sv.content
        sv.panel.Rect = { X = 0, Y = 0, Width = sv.panel.Rect.Width, Height = sv.panel.Rect.Height + 60, }
        qm_frame(env)
        check("TN13 a higher panel: new blocks", sv.content ~= content)
        eq("TN13 a higher panel: the same lines", drawn(sv), before)

        -- Buy's note: a new number, then a new count with the same numbers.
        local prefs = Quartermaster.tablet.item_prefs
        prefs.set_amount("weldingtool", 50)
        prefs.set_amount("revolver", 7)
        settle()
        has("a number set", "1 below desired")
        view.tab_buttons.manifest.OnClicked()
        for _, list in ipairs({ W.sub_items, W.captain._items, }) do -- the crew's items are in both
            for i = #list, 1, -1 do
                if list[i].Prefab == W.P.revolver then table.remove(list, i) end
            end
        end
        settle()
        view.tab_buttons.outpost.OnClicked()
        settle()
        has("a new count", "2 below desired", "1 below desired")

        -- A line gone (Heal's switch off) and one in its place: the numbers and the lines follow.
        local heal_line = drawn(sv):match("%[%d+%] HEAL CREW")
        env.settings.HealTab.Value = false
        settle(1)
        has("Heal switched off", "ARRANGE TRADES", "HEAL CREW")
        env.settings.HealTab.Value = true
        settle(1)
        has("Heal back", heal_line)

        -- Manage: its own status, then the same with other values.
        Quartermaster.tablet.show_tab(view, "manager")
        settle()
        sv = view.manager
        has("Manage at first", "77 mk")
        has("Manage at first", "14")
        W.population, W.balance = 21, 505
        settle()
        has("a new Manager status: the population", "21", "14")
        has("a new Manager status: the taxes", "505 mk", "77 mk")
        content, before = sv.content, drawn(sv)
        sv.panel.Rect = { X = 0, Y = 0, Width = sv.panel.Rect.Width + 100, Height = sv.panel.Rect.Height, }
        qm_frame(env)
        check("TN13 Manage's panel wider: new blocks", sv.content ~= content)
        eq("TN13 Manage's panel wider: the same lines", drawn(sv), before)

        -- Another language: the window opened again shows it everywhere (each module reads its texts on open).
        local german = {
            ["quartermaster.outpostbalance"] = "KONTOSTAND",
            ["quartermaster.outpostdocked"] = "ANGEDOCKT AN",
            ["quartermaster.menusell"] = "VERKAUFEN",
            ["quartermaster.menubuy"] = "KAUFEN",
            ["quartermaster.menuheal"] = "HEILEN",
            ["quartermaster.healnoteoffer"] = "[count] verletzt, [money]",
            ["quartermaster.buynoteshort"] = "[count] fehlen",
            ["qmmanager.menulabel"] = "VERWALTEN",
            ["qmmanager.population"] = "BEWOHNER",
            ["qmmanager.notetaxes"] = "[money] Steuern",
            ["qmtrade.notewealth"] = "Reichtum [wealth]",
        }
        local real_get = TextManager.Get
        TextManager.Get = function(tag) -- luacheck: ignore 122
            if german[tag] ~= nil then return RawLString(german[tag]) end
            return real_get(tag)
        end
        local function open_again()
            qm_find(view.root, "qm_close").OnClicked()
            qm_frame(env)
            W.captain._held = {}
            env.advance(env.now + 1)
            qm_frame(env)
            W.captain._held = { W.tablet, }
            env.advance(env.now + 1)
            qm_frame(env)
            view.tab_buttons.manifest.OnClicked()
            settle()
            view.tab_buttons.outpost.OnClicked()
            settle()
            sv = view.outpost
        end
        open_again()
        has("another language: the balance", "KONTOSTAND", "BALANCE")
        has("another language: docked", "ANGEDOCKT AN", "DOCKED AT")
        has("another language: a module's status", "BEWOHNER", "POPULATION")
        has("another language: Sell", "VERKAUFEN", "SELL")
        has("another language: Buy", "KAUFEN", "BUY")
        has("another language: Buy's note", "2 fehlen", "below desired")
        has("another language: Manage", "VERWALTEN", "MANAGE OUTPOST")
        has("another language: Heal", "HEILEN", "HEAL CREW")
        has("another language: Heal's note", "2 verletzt, 100 mk", "hurt")
        has("another language: the taxes", "505 mk Steuern", "taxes due")
        has("another language: Wealth", "Reichtum 91", "Wealth 91")
        Quartermaster.tablet.show_tab(view, "manager")
        settle()
        sv = view.manager
        has("another language: Manage's status", "BEWOHNER", "POPULATION")
        -- One word at a time, so no other change hides a missed one: the menu's own, then the Manager's.
        german["quartermaster.outpostbalance"] = "GUTHABEN"
        german["quartermaster.outpostnumbered"] = "([n]) [command]"
        open_again()
        has("the menu's words alone: the balance", "GUTHABEN", "KONTOSTAND")
        has("the menu's words alone: the numbers", "(1) VERKAUFEN", "[1]")
        german["qmmanager.population"] = "EINWOHNER"
        open_again()
        has("the Manager's word alone", "EINWOHNER", "BEWOHNER")
        TextManager.Get = real_get -- luacheck: ignore 122
    end)

    -- The look (ui.lua) ---------------------------------------------------------------------------------------------------

    local function rgb(c) return c ~= nil and table.concat({ c.R, c.G, c.B, }, ",") or "none" end
    local function rgb_of(name) return rgb(Quartermaster.terminal.colors()[name]) end

    local function settle_view(env, view, id)
        if id == "manifest" then
            view.tab_buttons.manifest.OnClicked()
        elseif id ~= nil then
            Quartermaster.tablet.show_tab(view, id)
        end
        for _ = 1, 30 do
            env.advance(env.now + 0.2)
            qm_frame(env)
        end
    end

    run_test("TN14 the Manifest, Sell and Trades screens in the look: every block, button, list and box styled; the switch by "
        .. "the search box as the strip's buttons; a 0 row dim until something is aboard; the short orange over it", function()
        local W, env = full_addon_world()
        W.sellable(W.P.knife, 0)
        local view = W.view
        local prefs = Quartermaster.tablet.item_prefs
        prefs.set_amount("weldingtool", 50)
        prefs.toggle_pin("revolver")
        settle_view(env, view, "manifest")
        qm_find(view.list.Content, "qm_row:revolver").OnClicked()
        settle_view(env, view)
        local function walked(name, comp, want)
            local seen = h.look_check("TN14 " .. name, comp)
            for _, what in ipairs(want) do check("TN14 " .. name .. " walked " .. what, seen[what] ~= nil) end
        end
        walked("Manifest", view.body, { "qm_list", "qm_row", "qm_marker", "qm_name", "qm_total", "qm_split", "qm_locate",
            "qm_pin", "qm_cat", "qm_amount_label", "qm_amount_box", "qm_amount_less", "qm_amount_clear", "qm_holder_name",
            "qm_holder_detail", })
        walked("search", view.place_row, { "qm_search", "qm_place", })
        eq("TN14 the listed place is the chosen one", rgb(qm_find(view.root, "qm_place:sub").Color) .. "|"
            .. rgb(qm_find(view.root, "qm_place:sub").TextBlock.TextColor), rgb_of("GREEN") .. "|" .. rgb_of("ON_TEXT"))
        qm_find(view.root, "qm_place:outpost").OnClicked()
        qm_frame(env)
        eq("TN14 the other place chosen", rgb(qm_find(view.root, "qm_place:outpost").TextBlock.TextColor) .. "|"
            .. rgb(qm_find(view.root, "qm_place:sub").TextBlock.TextColor), rgb_of("ON_TEXT") .. "|" .. rgb_of("GREEN"))
        qm_find(view.root, "qm_place:sub").OnClicked()
        settle_view(env, view)
        settle_view(env, view, "sell")
        walked("Sell", view.sell.panel, { "qm_sell_list", "qm_sell_name", "qm_sell_count", "qm_sell_row_qty", "qm_sell_row_total",
            "qm_sell_row_less", "qm_sell_label", "qm_sell_avail", "qm_sell_price", "qm_sell_store", "qm_sell_total", "qm_sell_none",
            "qm_sell_cart", "qm_sell_suggest", "qm_sell_clear", "qm_sell_confirm", "qm_backdrop", })
        -- The cart's text gives Suggest its room, and gets it back: scaled to the room it has, though it reads the same.
        local sv, ui = view.sell, Quartermaster.tablet.ui
        local was_wide = sv.cart_block.Rect
        local function cart_scale(width, suggest_on)
            sv.cart_block.Rect = { X = 0, Y = 0, Width = width, Height = was_wide.Height, }
            env.settings.SellSuggest.Value = suggest_on
            settle_view(env, view)
            return sv.cart_block.TextScale
        end
        local normal = GUI.Style.Font -- one that was narrower than the terminal font, as the game's is
        GUI.Style.Font = { MeasureString = function(loc) return { X = normal.MeasureString(loc).X * 0.5, Y = 16, } end, }
        eq("TN14 the cart's text narrowed", cart_scale(140, false), (ui.scale_for(sv.cart_text, 120, true)))
        check("TN14 the cart's text narrowed: smaller", sv.cart_block.TextScale < 0.85, tostring(sv.cart_block.TextScale))
        eq("TN14 the cart's text with its room back", cart_scale(was_wide.Width, true), 0.85)
        GUI.Style.Font = normal
        settle_view(env, view, "trade")
        walked("Trades", view.trade.panel, { "qm_trade_wealth", "qm_trade_list", "qm_trade_heading_text", "qm_trade_name",
            "qm_trade_have", "qm_trade_qty", "qm_trade_all", "qm_trade_cart", "qm_trade_clear", "qm_trade_arrange",
            "qm_backdrop", })
        settle_view(env, view, "outpost_transfer")
        walked("Transfer", view.outpost_transfer.panel, { "qm_xfer_side", "qm_xfer_list", "qm_xfer_empty", "qm_xfer_cart",
            "qm_xfer_suggest", "qm_backdrop", })

        -- A pinned type none of which is aboard: a dim row; the player's number makes its total orange, no number dim again;
        -- one aboard, the same row green.
        settle_view(env, view, "manifest")
        local row = qm_find(view.list.Content, "qm_row:revolver")
        local function look()
            return table.concat({ rgb(row.FindChild("qm_marker", true).TextColor), rgb(row.FindChild("qm_name", true).TextColor),
                rgb(row.FindChild("qm_total", true).TextColor), rgb(row.FindChild("qm_split", true).TextColor), }, " ")
        end
        local green, dim, orange = rgb_of("GREEN"), rgb_of("DIM"), "243,162,50"
        eq("TN14 aboard: green", look(), table.concat({ green, green, green, green, }, " "))
        local gone = {}
        for _, list in ipairs({ W.sub_items, W.captain._items, W.security._items, }) do
            for i = #list, 1, -1 do
                if list[i].Prefab == W.P.revolver then gone[#gone + 1] = table.remove(list, i) end
            end
        end
        check("TN14 there were revolvers", #gone > 0)
        settle_view(env, view)
        eq("TN14 the same row, now 0", tostring(qm_find(view.list.Content, "qm_row:revolver") == row) .. "/"
            .. row.FindChild("qm_total", true).Text.SanitizedValue, "true/0")
        eq("TN14 none aboard: dim", look(), table.concat({ dim, dim, dim, dim, }, " "))
        prefs.set_amount("revolver", 2)
        settle_view(env, view)
        eq("TN14 none aboard and short: the total orange", look(), table.concat({ dim, dim, orange, dim, }, " "))
        prefs.set_amount("revolver", nil)
        settle_view(env, view)
        eq("TN14 no number: dim again", look(), table.concat({ dim, dim, dim, dim, }, " "))
        for _, it in ipairs(gone) do W.sub_items[#W.sub_items + 1] = it end
        settle_view(env, view)
        eq("TN14 aboard again: green", look(), table.concat({ green, green, green, green, }, " "))

        -- Nothing found: dim; a note or a failed read: a warning.
        view.search.Text = "no such thing"
        settle_view(env, view)
        eq("TN14 nothing found: dim", rgb(qm_find(view.list.Content, "qm_empty").TextColor), dim)
        local owner = { list = view.list, placeholders = {}, }
        eq("TN14 failed: a warning", rgb(ui.placeholder(owner, "qm_x_failed", "Failed.", 300).TextColor), rgb_of("WARN"))
        eq("TN14 the note: a warning", rgb(ui.note(owner, "1 left out.", 300).TextColor), rgb_of("WARN"))
    end)

    run_test("TN15 texts and scales: a block that scales itself never keeps the scale 1 the game starts each text at, nor one above "
        .. "the look's; a number too wide for its room is drawn smaller, and at the look's scale again when it fits; the "
        .. "mod's own words are not cut where they were whole, a name is", function()
        local env = h.new_env({ multiplayer = false, })
        env.load_mod()
        h.sl_world(env)
        qm_think(env)
        local ui = Quartermaster.tablet.ui
        local parent = GUI.LayoutGroup(GUI.RectTransform(Point(100, 20), nil), true)
        local own = ui.block(parent, 1.0, "own")
        own.AutoScaleHorizontal = true
        local entry, scales = {}, {}
        -- 100 pixels: 14 characters of 6.8 fit.
        for i, value in ipairs({ "12", "12345", "a text of 23 characters", "1", }) do
            ui.set_scaled(entry, "text", own, value)
            scales[i] = own.TextScale
        end
        eq("TN15 fits: the look's scale", scales[1] .. "/" .. scales[2] .. "/" .. scales[4], "0.85/0.85/0.85")
        check("TN15 too wide: smaller", scales[3] <= 100 / (23 * 8) and scales[3] > 0.5, tostring(scales[3]))

        local cell = ui.block(parent, 0.5, "cell") -- 50 pixels: 7 characters
        local function number(value, trim)
            ui.set_number(entry, "cell", cell, value, trim)
            return cell.Text.SanitizedValue .. "/" .. string.format("%.4f", cell.TextScale)
        end
        eq("TN15 a number that fits", number("1234567"), "1234567/0.8500")
        -- As wide as it was (8 characters of 6.8 in the small font), so no smaller.
        eq("TN15 no wider than it was: not smaller", number("12345678"), "12345678/0.8500")
        -- The small font's comma is narrow: 41 pixels there, so it is fitted to its room of 50.
        local real = GUI.Style.SmallFont.MeasureString
        GUI.Style.SmallFont.MeasureString = function(loc)
            local size = real(loc)
            if type(loc) == "table" and loc.Value == "1,234,56" then size = { X = 41, Y = 16, } end
            return size
        end
        eq("TN15 commas: fitted to its room", number("1,234,56"), string.format("1,234,56/%.4f", 50 / 64))
        eq("TN15 the next fits: the look's scale again", number("9"), "9/0.8500")
        local fit = ui.fit_of(cell)
        local function words(value, is_whole)
            ui.set_fit(entry, "words", cell, fit, value, is_whole)
            return cell.Text.SanitizedValue .. "/" .. string.format("%.4f", cell.TextScale)
        end
        eq("TN15 the mod's own words, whole before: whole, smaller", words("1,234,56", true),
            string.format("1,234,56/%.4f", 50 / 64))
        eq("TN15 a name: cut, at the look's scale", words("1,234,567 long", false), "1,23.../0.8500")
        GUI.Style.SmallFont.MeasureString = real

        -- A button's label keeps its own capitals; the search box's hint is dim, in the box's font.
        local button = ui.button(parent, 0.5, "Show all", "own_button", function() end, function() end)
        eq("TN15 a label in its own capitals", button.Text.Value, "Show all")
        local box = GUI.TextBox(GUI.RectTransform(Point(100, 20), nil), "")
        local hint = GUI.TextBlock(GUI.RectTransform(Point(100, 20), box.TextBlock.RectTransform), "Filter")
        hint.TextScale = 1
        ui.style_box(box)
        eq("TN15 the hint", rgb(hint.TextColor) .. "/" .. hint.TextScale .. "/" .. tostring(hint.Font == GUI.Style.MonospacedFont),
            rgb_of("DIM") .. "/0.85/true")

        -- A terminal font narrower than the small one is not blown up.
        GUI.Style.SmallFont.MeasureString = function(loc) return { X = GUI.Style.Font.MeasureString(loc).X * 1.5, Y = 16, } end
        ui.measure_look()
        eq("TN15 never above 1", ui.block(parent, 1.0, "wide").TextScale, 1)
        GUI.Style.SmallFont.MeasureString = real
    end)

    run_test("TN16 the terminal font missing, or one that cannot be measured: each text in the font it had, at its own scale, "
        .. "still green; the fonts resized: the open window, the hotkey's and one put away are built again", function()
        for _, case in ipairs({ "missing", "raises", "zero", }) do
            local env = h.new_env({ multiplayer = false, })
            local measures = 0
            if case == "missing" then
                GUI.Style.MonospacedFont = nil
            elseif case == "raises" then
                GUI.Style.MonospacedFont = { MeasureString = function()
                    measures = measures + 1
                    error("simulated font failure", 0)
                end, }
            else
                GUI.Style.MonospacedFont = { MeasureString = function()
                    measures = measures + 1
                    return { X = 0, Y = 0, }
                end, }
            end
            env.load_mod()
            local W = h.sl_world(env)
            add_clinic(env, W)
            W.hurt(W.captain, { { 100, }, })
            W.sellable(W.P.knife, 0)
            qm_think(env)
            local view = h.sl_view(W)
            settle_view(env, view)
            local row = qm_find(view.list.Content, "qm_row:revolver")
            local name, split = row.FindChild("qm_name", true), row.FindChild("qm_split", true)
            eq("TN16 " .. case .. ": the names' font", name.Font, GUI.Style.Font)
            eq("TN16 " .. case .. ": the cells' font", split.Font, GUI.Style.SmallFont)
            eq("TN16 " .. case .. ": the colour", rgb(name.TextColor), rgb_of("GREEN"))
            -- Menu, Heal question and strip fall back to the normal font too, and mono_font() stays cached.
            settle_view(env, view, "outpost")
            local sv = view.outpost
            eq("TN16 " .. case .. ": menu title font", sv.title.block.Font, GUI.Style.Font)
            eq("TN16 " .. case .. ": menu Heal line font", sv.cmd.heal.left.block.Font, GUI.Style.Font)
            sv.cmd.heal.button.OnClicked()
            qm_frame(env)
            eq("TN16 " .. case .. ": Heal prompt font", sv.prompt.block.Font, GUI.Style.Font)
            eq("TN16 " .. case .. ": Heal yes font", sv.yes.block.Font, GUI.Style.Font)
            eq("TN16 " .. case .. ": Heal no font", sv.no.block.Font, GUI.Style.Font)
            sv.no.button.OnClicked()
            qm_frame(env)
            settle_view(env, view, "sell")
            eq("TN16 " .. case .. ": strip back font", view.strip_back.TextBlock.Font, GUI.Style.Font)
            eq("TN16 " .. case .. ": strip sibling font", qm_find(view.root, "qm_strip:sell").TextBlock.Font, GUI.Style.Font)
            local less = qm_find(view.sell.list.Content, "qm_sell_less")
            eq("TN16 " .. case .. ": a label's font left, its colour green", tostring(less.TextBlock.Font) .. "/"
                .. rgb(less.TextBlock.TextColor), "nil/" .. rgb_of("GREEN"))
            local before_m = measures
            for _ = 1, 5 do Quartermaster.terminal.mono_font() end
            eq("TN16 " .. case .. ": mono_font cached (no re-measure)", measures, before_m)
        end

        local env = h.new_env({ multiplayer = false, })
        env.load_mod()
        local W = h.sl_world(env)
        qm_think(env)
        local tablet = Quartermaster.tablet
        local view = h.sl_view(W)
        settle_view(env, view)
        eq("TN16 fonts as they were: the same window", h.sl_view(W), view)
        local factor = 0.85
        GUI.Style.SmallFont.MeasureString = function(loc)
            return { X = GUI.Style.Font.MeasureString(loc).X * factor, Y = 16, }
        end
        local function resize(size, f, font)
            (font or GUI.Style.SmallFont).Size, factor = size, f
        end
        local function frames(n)
            for _ = 1, n do
                env.advance(env.now + 1 / 60)
                qm_frame(env)
            end
        end
        resize(17, 0.7)
        frames(tablet.ui.LOOK_FRAMES + 1)
        local new = h.sl_view(W)
        check("TN16 resized: the window built again", new ~= view and new.frame == view.frame)
        settle_view(env, new)
        eq("TN16 resized: the new scale", qm_find(new.list.Content, "qm_row:revolver").FindChild("qm_name", true).TextScale, 0.7)
        local roots = 0
        for _, c in ipairs(new.frame._children) do
            if c.UserData == new.root.UserData then roots = roots + 1 end
        end
        eq("TN16 resized: one window in the frame", roots, 1)

        -- The hotkey's window: open while the fonts change, then closed while they do.
        W.captain._held = {}
        frames(2)
        h.qm_press(env)
        frames(3)
        local hot, is_open = tablet.get_hotkey_view()
        check("TN16 the hotkey's window open", hot ~= nil and is_open)
        resize(18, 0.75, GUI.Style.MonospacedFont)
        frames(tablet.ui.LOOK_FRAMES + 1)
        local hot2, open2 = tablet.get_hotkey_view()
        check("TN16 the hotkey's window built again, still open", hot2 ~= hot and open2)
        eq("TN16 the one before left the canvas", tostring(hot.frame.RectTransform.Parent), "nil")
        h.qm_press(env)
        frames(2)
        resize(19, 0.8)
        h.qm_press(env)
        frames(3)
        local hot3, open3 = tablet.get_hotkey_view()
        check("TN16 opened after a change: built again", hot3 ~= hot2 and open3)
        settle_view(env, hot3)
        eq("TN16 opened after a change: the new scale",
            qm_find(hot3.list.Content, "qm_row:revolver").FindChild("qm_name", true).TextScale, 0.8)
    end)

    run_test("TN18 the greens can be told apart: on the panel and on a hovered row, by WCAG contrast", function()
        local term = Quartermaster.terminal
        local back = term.BACKGROUND
        local function light(c)
            local sum = 0
            for i, share in ipairs({ 0.2126, 0.7152, 0.0722, }) do
                local v = c[i] / 255
                sum = sum + share * (v <= 0.04045 and v / 12.92 or ((v + 0.055) / 1.055) ^ 2.4)
            end
            return sum
        end
        local function contrast(a, b)
            local x, y = light(a), light(b)
            return (math.max(x, y) + 0.05) / (math.min(x, y) + 0.05)
        end
        local hover = {} -- as drawn, over the panel
        for i = 1, 3 do hover[i] = back[i] + (term.HOVER[i] - back[i]) * term.HOVER[4] / 255 end
        local function at_least(what, a, b, want)
            local got = contrast(a, b)
            check("TN18 " .. what, got >= want, string.format("%.2f, wanted %.2f", got, want))
        end
        at_least("dim text on the panel", term.DIM, back, 4.5)
        at_least("dim text on a hovered row", term.DIM, hover, 3)
        at_least("a picture at rest on the panel", term.IDLE, back, 4.5)
        at_least("a picture at rest on a hovered row", term.IDLE, hover, 3)
        at_least("a chosen picture against one at rest", term.GREEN, term.IDLE, 1.8)
        at_least("Locate against a greyed one", term.GREEN, term.DIM, 2.5)
        at_least("a hovered row against the panel", hover, back, 1.3)
    end)

    run_test("TN19 the game's scale changed, the fonts not: the tablet's and the hotkey's windows built again; a number being "
        .. "typed is saved, an open question is answered No", function()
        local prefs, menu, tablet
        local function frames(env, n)
            for _ = 1, n do
                env.advance(env.now + 1 / 60)
                qm_frame(env)
            end
        end
        local function type_amount(env, view, number)
            settle_view(env, view, "manifest")
            if view.expanded.revolver == nil then qm_find(view.list.Content, "qm_row:revolver").OnClicked() end
            settle_view(env, view)
            local box = qm_find(view.list.Content, "qm_amount_line:revolver").FindChild("qm_amount_box", true)
            box.Select()
            frames(env, 1)
            box.Text = tostring(number)
            frames(env, 1)
        end
        local function ask(env, view)
            view.tab_buttons.outpost.OnClicked()
            for _ = 1, 4 do
                env.advance(env.now + 0.5)
                qm_frame(env)
            end
            view.outpost.cmd.heal.button.OnClicked()
            frames(env, 1)
        end
        for _, kind in ipairs({ "tablet", "hotkey", }) do
            local W, env = full_addon_world()
            W.hurt(W.captain, { { 100, }, })
            tablet, menu = Quartermaster.tablet, Quartermaster.outpost_menu
            prefs = tablet.item_prefs
            local function current()
                if kind == "hotkey" then return (tablet.get_hotkey_view()) end
                return h.sl_view(W)
            end
            if kind == "hotkey" then
                W.captain._held = {}
                frames(env, 2)
                h.qm_press(env)
                frames(env, 3)
            end
            local view = current()
            check("TN19 " .. kind .. ": a window", view ~= nil and (view.is_hotkey == true) == (kind == "hotkey"))

            type_amount(env, view, 37)
            eq("TN19 " .. kind .. ": still typing", prefs.amount("revolver"), nil)
            GUI.xScale = 0.7
            frames(env, tablet.ui.LOOK_FRAMES + 1)
            local second = current()
            check("TN19 " .. kind .. ", xScale: built again", second ~= view)
            eq("TN19 " .. kind .. ": the number typed is saved", prefs.amount("revolver"), 37)

            ask(env, second)
            check("TN19 " .. kind .. ": asking", menu.get_state().question ~= nil)
            local on_close, told = menu.on_close, 0
            menu.on_close = function(v)
                if v == second then told = told + 1 end
                return on_close(v)
            end
            GUI.yScale = GUI.yScale * 0.7
            frames(env, tablet.ui.LOOK_FRAMES + 1)
            local third = current()
            check("TN19 " .. kind .. ", yScale: built again", third ~= second)
            menu.on_close = on_close
            eq("TN19 " .. kind .. ": the tab shown was told its window goes", told, 1)
            eq("TN19 " .. kind .. ": the question is No, nothing paid", tostring(menu.get_state().question) .. "/"
                .. outpost_log() .. "/" .. #W.paid, "nil/Nobody was healed./0")
            frames(env, tablet.ui.LOOK_FRAMES * 2 + 2)
            eq("TN19 " .. kind .. ": no change, the same window", current(), third)
        end
    end)

    run_test("TN17 every number and cart text of Sell and Trades still fits at the seven screens, with the game's fonts' real "
        .. "widths", function()
        local W, env = full_addon_world()
        W.sellable(W.P.knife, 0)
        local function shown(id, screen)
            qm_frame(env)
            local view = h.sl_view(W)
            settle_view(env, view, id)
            local sv = id == "trade" and view.trade or view.sell
            sv.list.Content.Rect = { X = 5, Y = 0, Width = screen.row, Height = 400, }
            settle_view(env, view)
        end
        h.look_fits("TN17 Sell", { qm_sell_count = "120 sellable", qm_sell_avail = "120", qm_sell_price = "8,888 mk",
            qm_sell_qty = "120", qm_sell_total = "88,888 mk", qm_sell_row_qty = "120", qm_sell_row_total = "88,888 mk",
            qm_sell_cart = "Cart: 120 items, 88,888 mk", }, function(screen) shown("sell", screen) end)
        h.look_fits("TN17 Trades", { qm_trade_have = "Have: 120", qm_trade_qty = "10",
            qm_trade_wealth = "Outpost Wealth: 12,345. The cart costs 1,200.",
            qm_trade_cart = "Buy 12 for 1,200 Wealth, sell 12", }, function(screen) shown("trade", screen) end)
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
        -- The Manifest's and Sell's idle frames: what they took before the look (2.04 and 1.98 KB) with a little room, and
        -- nothing for Sell's redraw.
        check("TN11 idle Manifest tick < 2.3 KB/frame", manifest_tick_kb < 2.3, string.format("%.3f", manifest_tick_kb))
        settle_view(env, view, "sell")
        local sell_render_kb = measure_kb(function() Quartermaster.sell_tab.render(view, view.sell) end)
        local sell_tick_kb = measure_kb(function() tick_fn(1 / 60) end)
        check("TN11 idle Sell render < 0.1 KB/frame", sell_render_kb < 0.1, string.format("%.3f", sell_render_kb))
        check("TN11 idle Sell tick < 2.3 KB/frame", sell_tick_kb < 2.3, string.format("%.3f", sell_tick_kb))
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

    run_test("TN20 (G2, G7) Trade Wealth note never shows stale stock: cleared on leave/open/shipment end with Manager "
        .. "off; after Manager read or sync failure, menu WEALTH shows ? and Trade shows no Wealth", function()
        -- With OutpostManager off: visit Trades (reads Wealth 38), go back to menu -> Trade note is blank (no old stock).
        local W, env = full_addon_world()
        local view = W.view
        W.addon_settings.OutpostManager.Value = false
        settle_view(env, view, "trade")
        eq("TN20 Manager off, on Trades: live stock note", select(3, QuartermasterOutpost.trade_tab.state(env.now)),
            "Wealth 38")
        -- Leaving Trades to the Outpost menu clears stock for the note's purpose.
        W.amounts.wealth = 99
        settle_view(env, view, "outpost")
        eq("TN20 Manager off, back on menu: no stale Wealth", view.outpost.cmd.trade.right.text, "")
        -- Opening Trades again reads fresh 99; a window on_open clears it too until the next read.
        settle_view(env, view, "trade")
        eq("TN20 on Trades again: fresh Wealth 99", select(3, QuartermasterOutpost.trade_tab.state(env.now)),
            "Wealth 99")
        QuartermasterOutpost.trade_tab.on_open()
        eq("TN20 after on_open: no stale Wealth", select(3, QuartermasterOutpost.trade_tab.state(env.now)), "")
        -- A shipment ending clears stock for the note's purpose before the next read.
        settle_view(env, view, "trade")
        eq("TN20 before shipment: fresh Wealth 99", select(3, QuartermasterOutpost.trade_tab.state(env.now)),
            "Wealth 99")
        view.trade.entries[1].picker.more.OnClicked()
        qm_frame(env)
        view.trade.arrange.OnClicked()
        env.message_boxes[#env.message_boxes].Buttons[1].OnClicked()
        QuartermasterOutpost.trade_tab.tick(true)
        eq("TN20 shipment ended: no stale Wealth before next read",
            select(3, QuartermasterOutpost.trade_tab.state(env.now)), "")

        -- With OutpostManager on: Manager read failing clears menu WEALTH to ? and Trade note to blank (even after Trades).
        W, env = full_addon_world()
        view = W.view
        settle_view(env, view, "trade")
        settle_view(env, view, "outpost")
        eq("TN20 Manager on: Trade shows Wealth 38", view.outpost.cmd.trade.right.text, "Wealth 38")
        W.data_raise = true
        env.advance(env.now + 3)
        for _ = 1, 5 do
            env.advance(env.now + 0.5)
            qm_frame(env)
        end
        eq("TN20 Manager read failed: Trade note blank", view.outpost.cmd.trade.right.text, "")
        local stat_fail = drawn(view.outpost)
        check("TN20 Manager read failed: WEALTH shows ?", stat_fail:find("WEALTH", 1, true) ~= nil
            and stat_fail:find("38", 1, true) == nil, stat_fail)

        -- The Manager tab breaking: nothing reads its status any more, so its last Wealth is not shown on.
        W, env = full_addon_world()
        view = W.view
        settle_view(env, view, "outpost")
        eq("TN20 before the break: Trade shows Wealth 38", view.outpost.cmd.trade.right.text, "Wealth 38")
        QuartermasterOutpost.manager_tab.menu_read = function() error("simulated manager crash", 0) end
        W.amounts.wealth = 5
        settle_view(env, view)
        eq("TN20 Manager broken: Trade note blank", view.outpost.cmd.trade.right.text, "")
        settle_view(env, view, "trade")
        eq("TN20 Manager broken, on Trades: its own fresh stock", select(3, QuartermasterOutpost.trade_tab.state(env.now)),
            "Wealth 5")

        -- G7: Manager resource sync failing (status.unread.synced) -> menu WEALTH shows ? and Trade shows no Wealth.
        W, env = full_addon_world()
        view = W.view
        W.sync_raise = true
        settle_view(env, view, "outpost")
        local stat_sync = drawn(view.outpost)
        check("TN20 sync failed: menu WEALTH shows ? (not 38)", stat_sync:find("WEALTH", 1, true) ~= nil
            and stat_sync:find("?", 1, true) ~= nil and stat_sync:find("38", 1, true) == nil, stat_sync)
        eq("TN20 sync failed: Trade note blank", view.outpost.cmd.trade.right.text, "")
        W.sync_raise = false
        env.advance(env.now + 3)
        settle_view(env, view)
        eq("TN20 sync recovered: Trade shows Wealth 38", view.outpost.cmd.trade.right.text, "Wealth 38")
        check("TN20 sync recovered: menu WEALTH shows 38", drawn(view.outpost):find("38", 1, true) ~= nil)
    end)

    run_test("TN21 (G4, G5, G16) read_header guards docking and balance separately (DOCKED ?, logged once; balance kept; "
        .. "same for failed Outpost.setup); Sell/Buy docking check failure gives 'not available' logged once", function()
        local W, env = full_addon_world()
        local view = W.view
        settle_view(env, view, "outpost")
        local real_conn = Submarine.MainSub.GetConnectedSubs
        Submarine.MainSub.GetConnectedSubs = function() error("simulated docking failure", 0) end
        for _ = 1, 4 do
            env.advance(env.now + 0.6)
            qm_frame(env)
        end
        local s1 = drawn(view.outpost)
        check("TN21 G4 docking failed: shows DOCKED ?", s1:find("DOCKED ?", 1, true) ~= nil
            and s1:find("NOT DOCKED", 1, true) == nil, s1)
        check("TN21 G4 docking failed: balance still shown", s1:find("44019 mk", 1, true) ~= nil, s1)
        eq("TN21 G4 docking error logged once", count_logs(env, "Outpost.docking", "simulated docking failure"), 1)
        -- Balance fails while docking works: DOCKED AT still shown, BALANCE ?, logged once.
        Submarine.MainSub.GetConnectedSubs = real_conn
        local real_bal = W.w.campaign.GetBalance
        W.w.campaign.GetBalance = function() error("simulated balance failure", 0) end
        for _ = 1, 4 do
            env.advance(env.now + 0.6)
            qm_frame(env)
        end
        local s2 = drawn(view.outpost)
        check("TN21 G4 balance failed: DOCKED AT still shown", s2:find("DOCKED AT", 1, true) ~= nil, s2)
        check("TN21 G4 balance failed: BALANCE shows ?", s2:find("BALANCE", 1, true) ~= nil
            and s2:find("44019", 1, true) == nil, s2)
        eq("TN21 G4 balance error logged once", count_logs(env, "Outpost.balance", "simulated balance failure"), 1)
        W.w.campaign.GetBalance = real_bal

        -- G5: Sell and Buy docking check raising gives 'not available' (not 'not docked'), logged once.
        local Wg5, envg5 = full_addon_world()
        settle_view(envg5, Wg5.view, "outpost")
        envg5.level.IsLoadedFriendlyOutpost = false
        local real_conn_g5 = Submarine.MainSub.GetConnectedSubs
        Submarine.MainSub.GetConnectedSubs = function() error("simulated sell/buy dock failure", 0) end
        for _ = 1, 4 do
            envg5.advance(envg5.now + 0.6)
            qm_frame(envg5)
        end
        eq("TN21 G5 Sell note unavailable", Wg5.view.outpost.cmd.sell.right.text, "not available")
        eq("TN21 G5 Buy note unavailable", Wg5.view.outpost.cmd.buy.right.text, "not available")
        eq("TN21 G5 Sell.docked logged once", count_logs(envg5, "Sell.docked", "simulated sell/buy dock failure"), 1)
        eq("TN21 G5 Buy.docked logged once", count_logs(envg5, "Buy.docked", "simulated sell/buy dock failure"), 1)
        Submarine.MainSub.GetConnectedSubs = real_conn_g5

        -- G4 + G16: Outpost.setup failing logs once, shows DOCKED ?, still shows balance.
        local env2 = h.new_env({ multiplayer = false, })
        env2.settings.BuyingEnabled.Value = true
        local real_static = LuaUserData.CreateStatic
        local fail_level = true
        LuaUserData.CreateStatic = function(name)
            if fail_level and name == "Barotrauma.Level" then error("simulated level static failure", 0) end
            return real_static(name)
        end
        env2.load_mod()
        fail_level = false
        LuaUserData.CreateStatic = real_static
        local W2 = h.sl_world(env2)
        add_clinic(env2, W2, { money = 12345, })
        qm_think(env2)
        local view2 = h.sl_view(W2)
        settle_view(env2, view2, "outpost")
        local s3 = drawn(view2.outpost)
        check("TN21 G4 setup failed: DOCKED ?", s3:find("DOCKED ?", 1, true) ~= nil
            and s3:find("NOT DOCKED", 1, true) == nil, s3)
        check("TN21 G4 setup failed: balance still shown", s3:find("12345 mk", 1, true) ~= nil, s3)
        eq("TN21 G16 Outpost.setup logged once",
            count_logs(env2, "Outpost.setup", "simulated level static failure"), 1)
        eq("TN21 G5 Sell.outpost logged once",
            count_logs(env2, "Sell.outpost", "simulated level static failure"), 1)
        eq("TN21 G5 Buy.outpost logged once",
            count_logs(env2, "Buy.outpost", "simulated level static failure"), 1)
    end)

    run_test("TN22 (G6) broken tab keeps its last good label on the menu, strip and bar, also in a window built after "
        .. "the break", function()
        local W, env = full_addon_world()
        local view = W.view
        settle_view(env, view, "outpost")
        eq("TN22 before break: menu label", view.outpost.cmd.outpost_transfer.left.text, "[4] TRANSFER ITEMS")
        -- Break outpost_transfer.
        local real_state = QuartermasterOutpost.transfer_tab.state
        QuartermasterOutpost.transfer_tab.state = function() error("simulated transfer crash", 0) end
        qm_frame(env)
        qm_frame(env)
        QuartermasterOutpost.transfer_tab.state = real_state
        eq("TN22 after break: menu keeps TRANSFER ITEMS", view.outpost.cmd.outpost_transfer.left.text,
            "[4] TRANSFER ITEMS")
        eq("TN22 after break: strip keeps TRANSFER", qm_find(view.root, "qm_strip:outpost_transfer").Text.Value,
            "TRANSFER")
        eq("TN22 after break: bar keeps Transfer", view.tab_buttons.outpost_transfer.Text.Value, "Transfer")
        -- Build a brand new window (the hotkey window) AFTER the break: all three still keep the last good label!
        W.captain._held = {}
        qm_frame(env)
        h.qm_press(env)
        for _ = 1, 3 do
            env.advance(env.now + 0.1)
            qm_frame(env)
        end
        local hot = Quartermaster.tablet.get_hotkey_view()
        check("TN22 hotkey window built after break", hot ~= nil)
        settle_view(env, hot, "outpost")
        eq("TN22 new window menu keeps TRANSFER ITEMS", hot.outpost.cmd.outpost_transfer.left.text,
            "[4] TRANSFER ITEMS")
        eq("TN22 new window strip keeps TRANSFER", qm_find(hot.root, "qm_strip:outpost_transfer").Text.Value,
            "TRANSFER")
        eq("TN22 new window bar keeps Transfer", hot.tab_buttons.outpost_transfer.Text.Value, "Transfer")
    end)

    run_test("TN28 a broken tab whose switch is off has no menu line and no strip button; on again: back, greyed", function()
        for _, id in ipairs({ "sell", "buy", "heal", "outpost_transfer", "trade", "manager", }) do
            local W, env = full_addon_world()
            local T, view = Quartermaster.tablet, W.view
            local mods = { sell = Quartermaster.sell_tab, buy = Quartermaster.buy_tab, heal = Quartermaster.heal_tab,
                outpost_transfer = QuartermasterOutpost.transfer_tab, trade = QuartermasterOutpost.trade_tab,
                manager = QuartermasterOutpost.manager_tab, }
            local settings = { sell = env.settings.SellFromWindow, buy = env.settings.BuyingEnabled,
                heal = env.settings.HealTab, outpost_transfer = W.addon_settings.OutpostTransfer,
                trade = W.addon_settings.OutpostTrade, manager = W.addon_settings.OutpostManager, }
            local setting, mod = settings[id], mods[id]
            settle_view(env, view, "outpost")
            mod.state = function() error("simulated crash", 0) end
            qm_frame(env)
            qm_frame(env)
            -- The menu line, the state, and the strip's button as a sibling screen shows it, still open while it changes.
            local sibling = id == "sell" and "buy" or "sell"
            local function shown()
                qm_frame(env)
                qm_frame(env)
                local button = qm_find(view.root, "qm_strip:" .. id)
                local strip_now = button == nil and "none" or tostring(button.Visible ~= false)
                T.show_tab(view, "outpost")
                qm_frame(env)
                local line = view.outpost.cmd[id]
                local line_now = tostring(line ~= nil and line.button.Visible ~= false)
                T.show_tab(view, sibling)
                for _ = 1, 4 do qm_frame(env) end -- the menu left: Heal's line settles, which refreshes the buttons too
                return line_now .. "/" .. (T.tab_status(id)) .. "/" .. strip_now
            end
            T.show_tab(view, sibling)
            eq("TN28 the sibling shown", view.tab, sibling)
            local strip_on, strip_off = "true", "false"
            if id == "heal" then strip_on, strip_off = "none", "none" end
            eq("TN28 " .. id .. " broken: its line", shown(), "true/greyed/" .. strip_on)
            setting.Value = false
            eq("TN28 " .. id .. " broken, then off: no line", shown(), "false/hidden/" .. strip_off)
            setting.Value = true
            eq("TN28 " .. id .. " on again: its line", shown(), "true/greyed/" .. strip_on)
        end
    end)

    run_test("TN29 items moved by a transfer: the next showing of the menu syncs, though the last sync is recent", function()
        local W, env = full_addon_world({ manager_commands = true, })
        local view = W.view
        settle_view(env, view, "outpost")
        env.advance(env.now + 0.1)
        qm_frame(env)
        local before = W.syncs
        check("TN29 synced once", before == 1, tostring(before))
        Quartermaster.tablet.show_tab(view, "sell")
        qm_frame(env)
        QuartermasterOutpost.manager_tab.items_moved()
        Quartermaster.tablet.show_tab(view, "outpost")
        for _ = 1, 4 do
            env.advance(env.now + 0.1)
            qm_frame(env)
        end
        eq("TN29 synced again", W.syncs, before + 1)
    end)

    -- The menu shown with its status read spread over frames (a clock that passes any budget at once), one step done.
    local function menu_mid_read()
        local W, env = full_addon_world({ manager_commands = true, })
        local t = 0
        Quartermaster.tablet.clock = function()
            t = t + 1
            return t
        end
        Quartermaster.tablet.show_tab(W.view, "outpost")
        local tab = QuartermasterOutpost.manager_tab
        for _ = 1, 20 do
            if tab.get_state().reading and W.syncs == 1 then break end
            env.advance(env.now + 0.02)
            qm_frame(env)
        end
        eq("the read synced and still in progress", tostring(tab.get_state().reading) .. "/" .. W.syncs, "true/1")
        return W, env, tab
    end
    local function short_frames(env, n)
        for _ = 1, n do
            env.advance(env.now + 0.02)
            qm_frame(env)
        end
    end
    run_test("TN34 Yes held from one Heal question into another: its release pays nothing; a new press pays", function()
        local W, env = full_addon_world()
        W.hurt(W.captain, { { 100, }, })
        settle_view(env, W.view, "outpost")
        local sv = W.view.outpost
        sv.cmd.heal.button.OnClicked()
        qm_frame(env)
        sv.yes.button.OnButtonDown()
        press_key(env, W, "N")
        W.hurt(W.captain, { { 80, }, })
        settle_view(env, W.view)
        sv.cmd.heal.button.OnClicked()
        qm_frame(env)
        qm_frame(env)
        eq("TN34 asked again", sv.prompt.text, "HEAL 1 CREW FOR 80 mk?")
        sv.yes.button.OnClicked()
        eq("TN34 the old press pays nothing", #W.paid, 0)
        sv.yes.button.OnButtonDown()
        sv.yes.button.OnClicked()
        eq("TN34 a press on this question pays", table.concat(W.paid, ","), "80")
    end)
    -- Two held tablets, their windows settled.
    local function two_tablets(opts)
        local W, env = full_addon_world(opts)
        W.hurt(W.captain, { { 100, }, })
        local other = W.item(W.P.tablet, {
            { _clr_type = "Barotrauma.Items.Components.Holdable", },
            { _clr_type = "Barotrauma.Items.Components.ItemComponent", DrawHudWhenEquipped = true, GuiFrame = env.new_frame(), },
        })
        W.captain._held = { W.tablet, other, }
        qm_frame(env)
        return W, env, W.view, Quartermaster.tablet.get_views()[other.ID], other
    end
    run_test("TN35 a tablet removed while its window asks to heal: answered No, its keys given back, though another "
        .. "tablet's window stays open", function()
        for _, reused in ipairs({ false, true, }) do
            local W, env, first, second, other = two_tablets()
            settle_view(env, second, "outpost")
            second.outpost.cmd.heal.button.OnClicked()
            qm_frame(env)
            check("TN35 asking", Quartermaster.outpost_menu.get_state().question ~= nil)
            other.Removed = true
            W.captain._held = { W.tablet, }
            if reused then -- a new tablet with the removed one's ID
                local new = W.item(W.P.tablet, {
                    { _clr_type = "Barotrauma.Items.Components.Holdable", },
                    { _clr_type = "Barotrauma.Items.Components.ItemComponent", DrawHudWhenEquipped = true,
                        GuiFrame = env.new_frame(), },
                })
                new.ID = other.ID
                W.captain._held = { W.tablet, new, }
            end
            press_key(env, W, "Y")
            qm_frame(env)
            local label = "TN35 " .. (reused and "its ID reused" or "removed")
            eq(label .. ": nothing paid, answered No", #W.paid .. "/"
                .. tostring(Quartermaster.outpost_menu.get_state().question) .. "/" .. outpost_log(),
                "0/nil/Nobody was healed.")
            eq(label .. ": the other window stays", first.tab .. "/" .. tostring(first.closed == true), "manifest/false")
            eq(label .. ": key 1 is the hotbar's", press_key(env, W, "D1"), true)
        end
    end)
    run_test("TN36 Outpost and Manage open in two windows: the one with an open question has the keys, whichever is drawn "
        .. "last", function()
        for _, swap in ipairs({ false, true, }) do
            local W, env, first, second = two_tablets({ manager_commands = true, })
            local menu_view, manage_view = first, second
            if swap then menu_view, manage_view = second, first end
            settle_view(env, menu_view, "outpost")
            settle_view(env, manage_view, "manager")
            menu_view.outpost.cmd.heal.button.OnClicked()
            qm_frame(env)
            qm_frame(env)
            local label = "TN36 " .. (swap and "swapped" or "in order")
            press_key(env, W, "D1")
            eq(label .. ": key 1 collects no taxes", W.balance, 1240)
            press_key(env, W, "Y")
            eq(label .. ": Y answers the question", table.concat(W.paid, ","), "100")
            -- Both asking: the last one drawn has the keys.
            local term, asking = Quartermaster.terminal, { count = 1, is_asking = function() return true end, }
            local got = {}
            local function handler(name)
                return setmetatable({ is_question_shown = function() return true end,
                    on_yes = function() got[#got + 1] = name end, }, { __index = asking, })
            end
            term.disarm()
            term.arm(menu_view, "outpost", handler("menu"), env.now)
            term.arm(manage_view, "manager", handler("manage"), env.now)
            env.key_hit.Y = true
            term.step_keys("outpost", true)
            term.step_keys("manager", true)
            env.key_hit.Y = nil
            eq(label .. ": both asking, the last one drawn answers", table.concat(got, ","), "manage")
        end
    end)
    run_test("TN31 items moved by a transfer while a synced read is in progress: that read is dropped and synced again",
        function()
            local W, env, tab = menu_mid_read()
            tab.items_moved()
            short_frames(env, 60)
            eq("TN31 synced again", W.syncs, 2)
        end)
    run_test("TN32 the hotkey window's first build failing: logged once, the hotkey still on, the next press opens it", function()
        local W, env = full_addon_world()
        W.captain._held = {}
        qm_frame(env)
        local real_box, real_filter = GUI.TextBox, GUI.CreateFilterBox
        local function fail() error("simulated first build failure", 0) end
        GUI.TextBox, GUI.CreateFilterBox = fail, fail
        h.qm_press(env)
        short_frames(env, 3)
        GUI.TextBox, GUI.CreateFilterBox = real_box, real_filter
        eq("TN32 no window", tostring((Quartermaster.tablet.get_hotkey_view())), "nil")
        eq("TN32 logged once", count_logs(env, "hotkey.build", "simulated first build failure"), 1)
        h.qm_press(env)
        short_frames(env, 3)
        local view, is_open = Quartermaster.tablet.get_hotkey_view()
        eq("TN32 the next press opens it", tostring(view ~= nil) .. "/" .. tostring(is_open), "true/true")
    end)
    run_test("TN23 (G8) Heal question refreshes on price rise/fall and hurt-count change: Y ignored until redrawn, pays "
        .. "new price after redraw; mouse down on old price then rise then release pays nothing; unready cancels No; "
        .. "zero per-frame garbage while unchanged", function()
        local function open_heal_q(price)
            local W, env = full_addon_world()
            W.hurt(W.captain, { { price or 100, }, })
            settle_view(env, W.view, "outpost")
            W.view.outpost.cmd.heal.button.OnClicked()
            qm_frame(env)
            return W, env, W.view, W.view.outpost
        end

        -- 1. Price rises, not redrawn -> Y pays nothing; redrawn -> Y pays new price.
        local W, env, _, sv = open_heal_q(100)
        eq("TN23 initial prompt", sv.prompt.text, "HEAL 1 CREW FOR 100 mk?")
        W.hurt(W.captain, { { 150, }, })
        local real_render = Quartermaster.outpost_menu.render
        Quartermaster.outpost_menu.render = function() return false end
        env.advance(env.now + 0.3)
        qm_frame(env)
        -- Now heal_tab.menu_read updated quote to 150, but outpost_menu.render did NOT draw it yet.
        press_key(env, W, "Y")
        eq("TN23 rise, not redrawn: Y pays nothing", #W.paid, 0)
        local q = Quartermaster.outpost_menu.get_state().question
        check("TN23 rise, not redrawn: question updated and shown=false",
            q ~= nil and q.text == "HEAL 1 CREW FOR 150 mk?" and q.shown == false,
            q and (q.text .. "/" .. tostring(q.shown)) or "nil")
        -- Now redraw: prompt shows 150 and Y pays 150!
        Quartermaster.outpost_menu.render = real_render
        qm_frame(env)
        eq("TN23 redrawn prompt", sv.prompt.text, "HEAL 1 CREW FOR 150 mk?")
        press_key(env, W, "Y")
        eq("TN23 after redraw: Y pays new price 150", table.concat(W.paid, ",") .. "/" .. outpost_log(),
            "150/Healed 1 crew for 150 mk.")

        -- 2. Price falls -> prompt updates and Y pays lower price.
        W, env, _, sv = open_heal_q(150)
        W.hurt(W.captain, { { 80, }, })
        env.advance(env.now + 0.3)
        qm_frame(env)
        eq("TN23 price fell: prompt updated", sv.prompt.text, "HEAL 1 CREW FOR 80 mk?")
        press_key(env, W, "Y")
        eq("TN23 price fell: Y pays 80", table.concat(W.paid, ",") .. "/" .. outpost_log(),
            "80/Healed 1 crew for 80 mk.")

        -- 3. Hurt count changes at the same price -> prompt updates and Y waits for redraw.
        W, env, _, sv = open_heal_q(100)
        W.hurt(W.captain, { { 60, }, })
        W.hurt(W.security, { { 40, }, })
        real_render = Quartermaster.outpost_menu.render
        Quartermaster.outpost_menu.render = function() return false end
        env.advance(env.now + 0.3)
        qm_frame(env)
        press_key(env, W, "Y")
        eq("TN23 count change, not redrawn: Y pays nothing", #W.paid, 0)
        Quartermaster.outpost_menu.render = real_render
        qm_frame(env)
        eq("TN23 count change redrawn", sv.prompt.text, "HEAL 2 CREW FOR 100 mk?")
        press_key(env, W, "Y")
        eq("TN23 count change: Y pays 100", table.concat(W.paid, ","), "100")

        -- 4. Mouse down on old price (100), then price rises (150) and redraws, then mouse released -> nothing paid!
        W, env, _, sv = open_heal_q(100)
        sv.yes.button.OnButtonDown()
        W.hurt(W.captain, { { 150, }, })
        env.advance(env.now + 0.3)
        qm_frame(env)
        eq("TN23 rose and redrawn while mouse held", sv.prompt.text, "HEAL 1 CREW FOR 150 mk?")
        sv.yes.button.OnClicked()
        eq("TN23 release after rise: nothing above old price paid", #W.paid .. "/" .. outpost_log(),
            "0/The price went up, so nobody was healed.")

        -- 4b. The price falls while the button is held: the click pays at most the price drawn, never the one pressed on.
        -- actual: the price at the click, not drawn yet.
        for _, case in ipairs({ { pressed = 100, drawn = 80, actual = 80, paid = "80", },
            { pressed = 100, drawn = 80, actual = 95, paid = "", }, { pressed = 200, drawn = 80, actual = 150, paid = "", }, }) do
            W, env, _, sv = open_heal_q(case.pressed)
            sv.yes.button.OnButtonDown()
            W.hurt(W.captain, { { case.drawn, }, })
            env.advance(env.now + 0.3)
            qm_frame(env)
            local label = "TN23 pressed at " .. case.pressed .. ", drawn " .. case.drawn .. ", now " .. case.actual
            eq(label .. ": the question", sv.prompt.text, "HEAL 1 CREW FOR " .. case.drawn .. " mk?")
            W.hurt(W.captain, { { case.actual, }, })
            sv.yes.button.OnClicked()
            eq(label .. ": paid", table.concat(W.paid, ","), case.paid)
        end
        -- The same with the new price read but not drawn: still at most the price on screen.
        W, env, _, sv = open_heal_q(200)
        sv.yes.button.OnButtonDown()
        W.hurt(W.captain, { { 80, }, })
        env.advance(env.now + 0.3)
        qm_frame(env)
        real_render = Quartermaster.outpost_menu.render
        Quartermaster.outpost_menu.render = function() return false end
        W.hurt(W.captain, { { 150, }, })
        for _ = 1, 3 do
            env.advance(env.now + 0.3)
            qm_frame(env)
        end
        Quartermaster.outpost_menu.render = real_render
        eq("TN23 pressed at 200, drawn 80, 150 read: the question", sv.prompt.text .. "/"
            .. Quartermaster.outpost_menu.get_state().question.text, "HEAL 1 CREW FOR 80 mk?/HEAL 1 CREW FOR 150 mk?")
        sv.yes.button.OnClicked()
        eq("TN23 pressed at 200, drawn 80, 150 read: paid", #W.paid, 0)

        -- 5. Heal stops being ready (wallet drops below price) -> question answered No.
        W, env = open_heal_q(100)
        W.wallet = 50
        env.advance(env.now + 0.3)
        qm_frame(env)
        eq("TN23 unready: answered No", tostring(Quartermaster.outpost_menu.get_state().question) .. "/"
            .. outpost_log(), "nil/Nobody was healed.")

        -- 6. Zero per-frame table/string allocations while quote is unchanged with Heal question open.
        W, _, _, sv = open_heal_q(100)
        local view = W.view
        local q_idle = Quartermaster.outpost_menu.get_state().question
        local has_count = type(collectgarbage("count")) == "number"
        if has_count then
            local function kb_of(fn)
                for _ = 1, 5 do fn() end
                collectgarbage("collect")
                collectgarbage("collect")
                collectgarbage("stop")
                local before = collectgarbage("count")
                for _ = 1, 500 do fn() end
                local after = collectgarbage("count")
                collectgarbage("restart")
                return (after - before) / 500
            end
            local refresh_kb = kb_of(function() Quartermaster.heal_tab.refresh_ask(q_idle.offer) end)
            check("TN23 unchanged refresh_ask: 0 KB/frame", refresh_kb == 0, string.format("%.4f KB/frame", refresh_kb))
            local with_q_kb = kb_of(function()
                Quartermaster.outpost_menu.tick(true)
                Quartermaster.outpost_menu.render(view, sv)
            end)
            sv.no.button.OnClicked()
            local without_q_kb = kb_of(function()
                Quartermaster.outpost_menu.tick(true)
                Quartermaster.outpost_menu.render(view, sv)
            end)
            check("TN23 unchanged question adds 0 KB/frame to menu tick+render",
                (with_q_kb - without_q_kb) < 0.01,
                string.format("with=%.4f without=%.4f", with_q_kb, without_q_kb))
        end
    end)

    run_test("TN24 (G9) returning to menu within 10 s does not re-sync (command that changed something forces one); "
        .. "menu -> Manage does not sync twice; two windows (menu + Manage) reads with_commands at once", function()
        local W, env = full_addon_world({ manager_commands = true, })
        local view = W.view
        view.tab_buttons.outpost.OnClicked()
        for _ = 1, 5 do
            env.advance(env.now + 0.1)
            qm_frame(env)
        end
        eq("TN24 initial menu sync", W.syncs, 1)

        -- Menu -> Sell -> Menu within 10 s: still 1 sync.
        Quartermaster.tablet.show_tab(view, "sell")
        env.advance(env.now + 0.5)
        qm_frame(env)
        Quartermaster.tablet.show_tab(view, "outpost")
        for _ = 1, 4 do
            env.advance(env.now + 0.1)
            qm_frame(env)
        end
        eq("TN24 return to menu within 10 s: no re-sync", W.syncs, 1)

        -- Menu -> Manage: does not sync twice.
        Quartermaster.tablet.show_tab(view, "manager")
        for _ = 1, 4 do
            env.advance(env.now + 0.1)
            qm_frame(env)
        end
        eq("TN24 menu -> Manage: still 1 sync", W.syncs, 1)

        -- Return to menu without running a command (still within 10 s): still 1 sync.
        Quartermaster.tablet.show_tab(view, "outpost")
        for _ = 1, 4 do
            env.advance(env.now + 0.1)
            qm_frame(env)
        end
        eq("TN24 Manage -> menu without command (<10 s): still 1 sync", W.syncs, 1)

        -- Run a command that changed something (collect taxes) -> forces a sync!
        Quartermaster.tablet.show_tab(view, "manager")
        qm_frame(env)
        qm_frame(env)
        view.manager.cmd.collect.button.OnClicked()
        for _ = 1, 4 do
            env.advance(env.now + 0.1)
            qm_frame(env)
        end
        eq("TN24 command that changed something forced sync", W.syncs, 2)

        -- Wait >= 10 s after that good sync, leave menu and return -> syncs again.
        Quartermaster.tablet.show_tab(view, "outpost")
        qm_frame(env)
        Quartermaster.tablet.show_tab(view, "sell")
        env.advance(env.now + 10.5)
        qm_frame(env)
        Quartermaster.tablet.show_tab(view, "outpost")
        for _ = 1, 4 do
            env.advance(env.now + 0.1)
            qm_frame(env)
        end
        eq("TN24 return to menu after 10 s: synced again", W.syncs, 3)

        -- Two windows: Window 1 on menu (status read without commands), Window 2 opens Manage < 2 s later while
        -- Window 1 stays on menu -> lines 764-766 clear status_at so Manage reads with_commands immediately.
        W, env = full_addon_world({ manager_commands = true, })
        local frame2 = env.new_frame()
        local tab2 = W.item(W.P.tablet, {
            { _clr_type = "Barotrauma.Items.Components.Holdable", },
            { _clr_type = "Barotrauma.Items.Components.ItemComponent", DrawHudWhenEquipped = true, GuiFrame = frame2, },
        })
        W.captain._held = { W.tablet, tab2, }
        qm_frame(env)
        local view1 = W.view
        local view2 = Quartermaster.tablet.get_views()[tab2.ID]
        check("TN24 two windows open", view1 ~= nil and view2 ~= nil and view1 ~= view2)
        view1.tab_buttons.outpost.OnClicked()
        for _ = 1, 5 do
            env.advance(env.now + 0.1)
            qm_frame(env)
        end
        local st_before = QuartermasterOutpost.manager_tab.get_state().status
        check("TN24 menu read status without commands", st_before ~= nil and st_before.with_commands == false)
        -- Only 0.2 s later (< STATUS_INTERVAL = 2 s): Window 2 opens Manage while Window 1 stays on Outpost menu.
        env.advance(env.now + 0.2)
        Quartermaster.tablet.show_tab(view2, "manager")
        for _ = 1, 4 do
            env.advance(env.now + 0.05)
            qm_frame(env)
        end
        eq("TN24 Window 1 still on Outpost", view1.tab, "outpost")
        eq("TN24 Window 2 on Manage", view2.tab, "manager")
        eq("TN24 Manage read with_commands immediately (not waiting 2 s)",
            QuartermasterOutpost.manager_tab.get_state().status.with_commands, true)
        eq("TN24 Manage layout command ready (not 'cannot be read')",
            view2.manager.cmd.manage.right.text, "opens the game's own screen")
    end)

    run_test("TN25 (G10) RESERVED_IDS rejects look/place_modes; opening Outpost mid-count finishes count when Buy+desired "
        .. "are on while refreshing header (no recount after); failed window rebuild cleans up, closes, logs once and "
        .. "does not retry every frame", function()
        -- G10(a): RESERVED_IDS rejects "look" and "place_modes".
        full_addon_world()
        for _, bad_id in ipairs({ "look", "place_modes", }) do
            local ok = pcall(Quartermaster.tablet.add_tab, {
                id = bad_id, name = "Bad",
                label = function() return "Bad" end,
                state = function() return "hidden", "" end,
                unavailable = function() return "Off." end,
                build = function() return {} end,
                render = function() return false end,
            })
            eq("TN25 G10a rejects reserved id " .. bad_id, ok, false)
        end

        -- G10(b): opening Outpost before the first Manifest count finishes lets it finish when BUY + desired are on,
        -- refreshes header meanwhile, and never starts a recount once a complete count exists.
        local W, env = full_addon_world({ no_settle = true, })
        for _ = 1, 120 do W.sellable(W.P.knife, 0) end
        Quartermaster.tablet.item_prefs.set_amount("revolver", 99)
        qm_frame(env) -- frame 1: starts Manifest pass (only 40 items read so far; rows still nil)
        local view = h.sl_view(W)
        eq("TN25 G10b scanning after frame 1", Quartermaster.tablet.is_scanning(), true)
        eq("TN25 G10b not yet counted", (Quartermaster.tablet.counted()), nil)
        view.tab_buttons.outpost.OnClicked()
        env.advance(env.now + 0.1)
        qm_frame(env)
        eq("TN25 G10b still scanning on Outpost", Quartermaster.tablet.is_scanning(), true)
        check("TN25 G10b header refreshed while counting",
            drawn(view.outpost):find("DOCKED AT", 1, true) ~= nil
            and drawn(view.outpost):find("44019 mk", 1, true) ~= nil, drawn(view.outpost))
        for _ = 1, 20 do
            env.advance(env.now + 0.1)
            qm_frame(env)
        end
        check("TN25 G10b count finished on Outpost", (Quartermaster.tablet.counted()) ~= nil)
        eq("TN25 G10b Buy note shows shortage", view.outpost.cmd.buy.right.text, "1 below desired")
        local seq_done = select(3, Quartermaster.tablet.counted())
        env.advance(env.now + Quartermaster.tablet.REFRESH_INTERVAL + 1)
        for _ = 1, 5 do
            env.advance(env.now + 0.1)
            qm_frame(env)
        end
        eq("TN25 G10b no recount while complete one exists",
            tostring(Quartermaster.tablet.is_scanning()) .. "/" .. select(3, Quartermaster.tablet.counted()),
            "false/" .. seq_done)
        -- With BuyingEnabled off, opening Outpost mid-count drops the pass.
        W, env = full_addon_world({ no_settle = true, buy = false, })
        for _ = 1, 120 do W.sellable(W.P.knife, 0) end
        qm_frame(env)
        view = h.sl_view(W)
        eq("TN25 G10b buy off: scanning at frame 1", Quartermaster.tablet.is_scanning(), true)
        view.tab_buttons.outpost.OnClicked()
        qm_frame(env)
        eq("TN25 G10b buy off: pass dropped on Outpost", Quartermaster.tablet.is_scanning(), false)

        -- With the desired amounts off (Buy on) nothing on the menu waits for the count: dropped too.
        W, env = full_addon_world({ no_settle = true, })
        env.settings.DesiredAmountsEnabled.Value = false
        for _ = 1, 120 do W.sellable(W.P.knife, 0) end
        qm_frame(env)
        view = h.sl_view(W)
        eq("TN25 G10b amounts off: scanning at frame 1", Quartermaster.tablet.is_scanning(), true)
        view.tab_buttons.outpost.OnClicked()
        qm_frame(env)
        eq("TN25 G10b amounts off: pass dropped on Outpost", Quartermaster.tablet.is_scanning(), false)

        -- G10(c): hotkey window rebuild failure removes half-built frame from canvas, closes window, logs once, no retry.
        W, env = full_addon_world()
        local tablet = Quartermaster.tablet
        W.captain._held = {}
        qm_frame(env)
        h.qm_press(env)
        for _ = 1, 3 do
            env.advance(env.now + 0.1)
            qm_frame(env)
        end
        local hot, hot_open = tablet.get_hotkey_view()
        check("TN25 G10c hotkey open", hot ~= nil and hot_open)
        local real_frame = GUI.Frame
        local half_frame = nil
        GUI.Frame = function(rt, style)
            local f = real_frame(rt, style)
            if rt.Parent == GUI.Canvas.Instance then half_frame = f end
            return f
        end
        local real_box = GUI.TextBox
        local real_filter = GUI.CreateFilterBox
        local attempts = 0
        GUI.CreateFilterBox = function() error("simulated rebuild failure", 0) end
        GUI.TextBox = function()
            attempts = attempts + 1
            error("simulated rebuild failure", 0)
        end
        GUI.xScale = 0.7
        for _ = 1, tablet.ui.LOOK_FRAMES + 5 do
            env.advance(env.now + 1 / 60)
            qm_frame(env)
        end
        GUI.Frame, GUI.CreateFilterBox, GUI.TextBox = real_frame, real_filter, real_box
        local hot_after, open_after = tablet.get_hotkey_view()
        eq("TN25 G10c hotkey closed on rebuild error", open_after, false)
        eq("TN25 G10c old hotkey view kept intact", hot_after, hot)
        check("TN25 G10c half-built frame left canvas",
            half_frame ~= nil and half_frame.RectTransform.Parent == nil and half_frame.Visible == false)
        eq("TN25 G10c hotkey rebuild logged once",
            count_logs(env, "hotkey.rebuild", "simulated rebuild failure"), 1)
        eq("TN25 G10c hotkey rebuild not retried every frame", attempts, 1)
        h.qm_press(env)
        for _ = 1, 3 do
            env.advance(env.now + 0.1)
            qm_frame(env)
        end
        hot_after, open_after = tablet.get_hotkey_view()
        eq("TN25 G10c the next press: a new window, open", tostring(hot_after ~= hot) .. "/" .. tostring(open_after),
            "true/true")

        -- G10(c): tablet window rebuild failure cleans half-built root, closes window, logs once, no retry; held again it
        -- is built again, also at the scale it had at first.
        for _, scale_after in ipairs({ 0.7, 1, }) do
            W, env = full_addon_world()
            tablet = Quartermaster.tablet
            view = W.view
            attempts = 0
            real_box, real_filter = GUI.TextBox, GUI.CreateFilterBox
            GUI.CreateFilterBox = function() error("simulated tablet rebuild failure", 0) end
            GUI.TextBox = function()
                attempts = attempts + 1
                error("simulated tablet rebuild failure", 0)
            end
            GUI.xScale = 0.7
            for _ = 1, tablet.ui.LOOK_FRAMES + 5 do
                env.advance(env.now + 1 / 60)
                qm_frame(env)
            end
            GUI.CreateFilterBox, GUI.TextBox = real_filter, real_box
            eq("TN25 G10c tablet closed on rebuild error", tostring(view.closed) .. "/" .. tostring(view.frame.Visible),
                "true/false")
            eq("TN25 G10c half-built root removed from frame", qm_find(view.frame, "qm_root"), nil)
            eq("TN25 G10c tablet rebuild logged once",
                count_logs(env, "tablet.rebuild", "simulated tablet rebuild failure"), 1)
            eq("TN25 G10c tablet rebuild not retried every frame", attempts, 1)
            GUI.xScale = scale_after
            W.captain._held = {}
            for _ = 1, tablet.ui.LOOK_FRAMES + 5 do
                env.advance(env.now + 1 / 60)
                qm_frame(env)
            end
            W.captain._held = { W.tablet, }
            for _ = 1, 3 do
                env.advance(env.now + 0.1)
                qm_frame(env)
            end
            local again = h.sl_view(W)
            eq("TN25 G10c held again at scale " .. scale_after .. ": built again, shown",
                tostring(again ~= view) .. "/" .. tostring(again.closed == true) .. "/" .. tostring(again.frame.Visible) .. "/"
                .. tostring(qm_find(again.frame, "qm_root") ~= nil), "true/false/true/true")
        end
    end)

    run_test("TN26 (G11) Buy cart block scale is reset before ui.fit_of after Suggest toggles so a cut text fits its share",
        function()
        local W, env = full_addon_world({ money = 500, })
        local view = W.view
        settle_view(env, view, "buy")
        local bv = view.buy
        local real_font = GUI.Style.Font
        -- Make GUI.Style.Font narrower than MonospacedFont so cart text shrinks (whole=true, scale < 0.85).
        GUI.Style.Font = { MeasureString = function(loc) return { X = real_font.MeasureString(loc).X * 0.5, Y = 16, } end, }
        bv.footer.Rect = { X = 0, Y = 0, Width = 380, Height = 30, }
        env.settings.BuySuggest.Value = true
        bv.cart_fit = nil
        bv.footer_version = nil
        qm_frame(env)
        check("TN26 cart shrunk before toggle", bv.cart_block.TextScale < 0.85, tostring(bv.cart_block.TextScale))
        -- Toggle BuySuggest off and make the cart text too wide even for GUI.Style.Font so it MUST be cut.
        GUI.Style.Font = real_font
        bv.footer.Rect = { X = 0, Y = 0, Width = 220, Height = 30, }
        W.wallet = 999999999
        env.settings.BuySuggest.Value = false
        env.advance(env.now + 1)
        qm_frame(env)
        qm_frame(env)
        eq("TN26 cart_fit.scale reset to look scale", bv.cart_fit.scale, 0.85)
        local shown = bv.cart_block.Text.SanitizedValue
        check("TN26 cart text was cut", shown:sub(-3) == "...", shown)
        local drawn_px = bv.cart_block.Font.MeasureString(RawLString(shown)).X * bv.cart_block.TextScale
        check("TN26 cut text fits its share at actual TextScale", drawn_px <= bv.cart_fit.width + 0.01,
            string.format("drawn=%.1f width=%.1f", drawn_px, bv.cart_fit.width))
    end)

    run_test("TN27 (G16) untested branches: not_shown logged, throwing menu_label/label, menu keys-off log, Manage 0 "
        .. "with broken menu reaches hotbar, missing-terminal notes, Sell campaign/permission/merchant notes, Buy "
        .. "campaign/merchant notes", function()
        -- 1. not_shown logged (outpost_menu.lua:385) when picking an ok tab whose build fails.
        local W, env = full_addon_world()
        local view = W.view
        local bad_build = {
            id = "badbuild", name = "BadBuild", menu_order = 7,
            label = function() return "Bad Build" end,
            unavailable = function() return "Off." end,
            state = function() return "ok", "ok" end,
            build = function() error("simulated build fail", 0) end,
            render = function() return false end,
        }
        Quartermaster.tablet.add_tab(bad_build)
        view.tab_seen.badbuild = { state = "hidden", tip = "", note = nil, }
        settle_view(env, view, "outpost")
        view.outpost.cmd.badbuild.button.OnClicked()
        qm_frame(env)
        eq("TN27 not_shown logged", outpost_log(), "BAD BUILD could not be opened.")
        -- Return to Outpost (badbuild's failed build sent the view to Manifest).
        view.tab_buttons.outpost.OnClicked()
        qm_frame(env)

        -- 2. Throwing menu_label on cache-hit path (268-273) and throwing label on rebuild path (289-291).
        local throw_menu = false
        local tm_tab = {
            id = "throwmenu", name = "ThrowMenu", menu_order = 8,
            label = function() return "Throw Menu" end,
            menu_label = function()
                if throw_menu then error("simulated menu_label fail", 0) end
                return "THROW MENU"
            end,
            unavailable = function() return "Menu label broke." end,
            state = function() return "ok", "ok" end,
            build = function(v) return { panel = GUI.Frame(GUI.RectTransform(Vector2(1, 1), v.body.RectTransform), nil), } end,
            render = function() return false end,
        }
        Quartermaster.tablet.add_tab(tm_tab)
        view.tab_seen.throwmenu = { state = "hidden", tip = "", note = nil, }
        qm_frame(env)
        qm_frame(env)
        eq("TN27 menu_label ok first", view.outpost.cmd.throwmenu.left.color, "GREEN")
        throw_menu = true
        qm_frame(env)
        eq("TN27 throwing menu_label dims line (cache-hit path)",
            view.outpost.cmd.throwmenu.left.color .. "|" .. view.outpost.cmd.throwmenu.left.text,
            "DIM|[8] THROW MENU")

        local tl_tab = {
            id = "throwlbl", name = "ThrowLbl", menu_order = 9,
            label = function() error("simulated label fail", 0) end,
            unavailable = function() return "Label broke." end,
            state = function() return "ok", "ok" end,
            build = function(v) return { panel = GUI.Frame(GUI.RectTransform(Vector2(1, 1), v.body.RectTransform), nil), } end,
            render = function() return false end,
        }
        Quartermaster.tablet.add_tab(tl_tab)
        view.tab_seen.throwlbl = { state = "hidden", tip = "", note = nil, }
        qm_frame(env)
        eq("TN27 throwing label dims line immediately (rebuild path)",
            view.outpost.cmd.throwlbl.left.color .. "|" .. view.outpost.cmd.throwlbl.button.ToolTip.SanitizedValue,
            "DIM|Label broke.")

        -- 3. Menu keys-off log (outpost_menu.lua:102-104).
        W, env = full_addon_world()
        local saved_d1 = Keys.D1
        Keys.D1 = nil
        settle_view(env, W.view, "outpost")
        Keys.D1 = saved_d1
        eq("TN27 menu keys-off logged", outpost_log(),
            "The number keys may not work (F3): click the commands instead.")

        -- 4. Manage's 0 key with a broken menu reaches the hotbar (manager_tab.lua:646).
        W, env = full_addon_world()
        view = W.view
        settle_view(env, view, "manager")
        local real_mstate = Quartermaster.outpost_menu.state
        Quartermaster.outpost_menu.state = function() error("simulated menu break", 0) end
        qm_frame(env)
        qm_frame(env)
        Quartermaster.outpost_menu.state = real_mstate
        eq("TN27 Manage 0 with broken menu reaches hotbar",
            tostring(press_key(env, W, "D0")) .. "/" .. view.tab, "true/manager")

        -- 5. Missing terminal notes in Transfer, Trade, Manager.
        W, env = full_addon_world()
        view = W.view
        settle_view(env, view, "outpost")
        local function rescan_terms()
            for _ = 1, 6 do
                env.advance(env.now + 1.1)
                qm_frame(env)
            end
        end
        -- Remove both terminals.
        W.outpost_term.Removed = true
        W.sub_term.Removed = true
        rescan_terms()
        eq("TN27 missing both: Transfer", view.outpost.cmd.outpost_transfer.right.text,
            "needs outpost and sub terminals")
        eq("TN27 missing both: Trade", view.outpost.cmd.trade.right.text, "needs outpost terminal")
        eq("TN27 missing both: Manager", view.outpost.cmd.manager.right.text, "needs outpost terminal")
        -- Attach outpost terminal only.
        local ot2 = W.attach_term(W.outpost)
        rescan_terms()
        eq("TN27 outpost only: Transfer", view.outpost.cmd.outpost_transfer.right.text, "needs sub terminal")
        eq("TN27 outpost only: Trade ok", view.outpost.cmd.trade.left.color, "GREEN")
        eq("TN27 outpost only: Manager ok", view.outpost.cmd.manager.left.color, "GREEN")
        -- Swap to sub terminal only.
        ot2.Removed = true
        W.attach_term(Submarine.MainSub)
        rescan_terms()
        eq("TN27 sub only: Transfer", view.outpost.cmd.outpost_transfer.right.text, "needs outpost terminal")
        eq("TN27 sub only: Trade", view.outpost.cmd.trade.right.text, "needs outpost terminal")
        eq("TN27 sub only: Manager", view.outpost.cmd.manager.right.text, "needs outpost terminal")

        -- 6. Sell's campaign, permission and merchant notes; Buy's campaign and merchant notes.
        W, env = full_addon_world()
        view = W.view
        settle_view(env, view, "outpost")
        -- Merchant required, none in reach.
        env.settings.SellNeedsMerchant.Value = true
        env.settings.BuyNeedsMerchant.Value = true
        for _ = 1, 3 do
            env.advance(env.now + 0.6)
            qm_frame(env)
        end
        eq("TN27 Sell merchant note", view.outpost.cmd.sell.right.text, "stand by a merchant")
        eq("TN27 Buy merchant note", view.outpost.cmd.buy.right.text, "stand by a merchant")
        env.settings.SellNeedsMerchant.Value = false
        env.settings.BuyNeedsMerchant.Value = false
        -- Not in a campaign.
        local saved_camp = Game.GameSession.Campaign
        Game.GameSession.Campaign = nil
        for _ = 1, 3 do
            env.advance(env.now + 0.6)
            qm_frame(env)
        end
        eq("TN27 Sell campaign note", view.outpost.cmd.sell.right.text, "campaign only")
        eq("TN27 Buy campaign note", view.outpost.cmd.buy.right.text, "campaign only")
        Game.GameSession.Campaign = saved_camp
        -- Multiplayer without sell permission.
        W, env = full_addon_world({ mp = true, })
        view = W.view
        env.statics["Barotrauma.CampaignMode"].AllowedToManageCampaign = function() return false end
        settle_view(env, view, "outpost")
        eq("TN27 Sell permission note", view.outpost.cmd.sell.right.text, "no permission")
    end)

    run_test("TN38 Sell: a long name never touches its count at the seven screens, the quick buttons off and on; a count that "
        .. "grows cuts the name again, whole in its tooltip", function()
        local W, env = full_addon_world()
        h.with_padding(function()
            for _ = 1, 15 do W.sellable(W.P.knife, 0) end
            local whole = "Alien Ornament of the Long Name That Fits Nowhere"
            W.P.knife.Name = whole
            local tab = Quartermaster.sell_tab
            local alone = {}
            for _, quick in ipairs({ false, true, }) do
                env.settings.QuickSell.Value = quick
                h.look_fits("TN38", {}, function(screen)
                    qm_frame(env)
                    local view = h.sl_view(W)
                    settle_view(env, view, "sell")
                    view.sell.list.Content.Rect = { X = 5, Y = 0, Width = screen.row, Height = 400, }
                    settle_view(env, view)
                    local head = qm_find(view.sell.list.Content, "qm_sell_head:divingknife")
                    local name, count = head.FindChild("qm_sell_name", false), head.FindChild("qm_sell_count", false)
                    local where = screen.name .. (quick and ", quick" or "")
                    local text = count.Text.SanitizedValue
                    if text == "15" then
                        alone[#alone + 1] = where
                        eq("TN38 its words on hover at " .. where, count.ToolTip.SanitizedValue .. "|"
                            .. tostring(count.CanBeFocused), "15 sellable|true")
                    else
                        eq("TN38 the count at " .. where, text, "15 sellable")
                    end
                    eq("TN38 the name cut at " .. where, name.Text.SanitizedValue:sub(-3), "...")
                    local gap = h.gap_between(name, count)
                    check("TN38 a gap at " .. where, gap >= tab.NAME_GAP - 1e-6, string.format("%.1f px", gap))
                    check("TN38 letters of the name at " .. where, #name.Text.SanitizedValue > 3, name.Text.SanitizedValue)
                end)
            end
            eq("TN38 the counts that are numbers alone", table.concat(alone, "; "),
                "1280x720, quick; 1366x768, quick; 1600x900, quick")
            env.settings.QuickSell.Value = false
            qm_frame(env) -- the look measured again: the window built again
            local view = h.sl_view(W)
            settle_view(env, view, "sell")
            view.sell.list.Content.Rect = { X = 5, Y = 0, Width = 406, Height = 400, }
            settle_view(env, view)
            local head = qm_find(view.sell.list.Content, "qm_sell_head:divingknife")
            local name, count = head.FindChild("qm_sell_name", false), head.FindChild("qm_sell_count", false)
            local before = name.Text.SanitizedValue
            for _ = 1, 105 do W.sellable(W.P.knife, 0) end
            for _ = 1, 40 do -- until the next read has ended
                env.advance(env.now + 0.5)
                qm_frame(env)
            end
            eq("TN38 the same row, its count grown", count.Text.SanitizedValue, "120 sellable")
            check("TN38 the name cut shorter", #name.Text.SanitizedValue < #before, before .. " / " .. name.Text.SanitizedValue)
            check("TN38 a gap still", h.gap_between(name, count) >= tab.NAME_GAP - 1e-6, name.Text.SanitizedValue)
            eq("TN38 whole in its tooltip", name.ToolTip.SanitizedValue, whole)
        end)
    end)
end
