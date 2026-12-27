-- Offline tests for the Heal tab (Quartermaster/Lua/heal_tab.lua). Run by tests/run_tests.lua, which passes its harness
-- (h): run_test (it obeys QM_PART), check, eq, the stub world helpers and the mod's path.
--
-- The world: the Sell tab's (h.sl_world: a campaign, the crew's sub docked to an outpost), a doctor there, and a mirror of
-- the game's clinic (MedicalClinic.cs) as it reaches Lua (probed on the installed game and MoonSharp DLLs: an
-- ImmutableArray and a List come as a new table each read, HealRequestResult as userdata equal to the enum table's value,
-- OnUpdate as a function, the private methods only once made accessible).

return function(h)
    local run_test, check, eq = h.run_test, h.check, h.eq
    local qm_frame, qm_think, md_look = h.qm_frame, h.qm_think, h.md_look
    local MEDICAL, NONE = 8, 0 -- CampaignMode.InteractionType

    -- opts: multiplayer; money (1000); no_doctor; missing (a clinic method the game no longer has);
    -- no_success (the answer Success gone).
    -- W.hurt(character, { { price, left = price of what one treatment leaves behind }, ... }) wounds a crew member.
    -- W.clinic, W.doctor, W.wallet (the bank), W.paid (each sum taken), W.updates (the clinic list's length at each
    -- OnUpdate), W.pending (the clinic's own list), W.fighting (the outpost fights the crew), W.fail (a clinic call that
    -- raises: "quote", "heal" once paid, "add"), W.before_pay (run by TryPurchase first),
    -- W.answer (what HealAllPending returns once done, instead of Success).
    local function heal_world(opts)
        opts = opts or {}
        local env = h.new_env({ multiplayer = opts.multiplayer == true, })
        if opts.no_success then env.enums["Barotrauma.MedicalClinic+HealRequestResult"].Success = nil end
        if opts.missing ~= nil then env.missing_member = "Barotrauma.MedicalClinic." .. opts.missing end
        env.load_mod()
        local W = h.sl_world(env)
        W.env = env
        env.level.IsLoadedOutpost = true
        W.wallet, W.paid, W.updates, W.pending = opts.money or 1000, {}, {}, {}
        W.doctor = { _clr_type = "Barotrauma.Character", ID = 50, Name = "Doctor", TeamID = "FriendlyNPC", IsDead = false,
            Removed = false, Stun = 0, IsIncapacitated = false, CampaignInteractionType = MEDICAL,
            ShouldShowCustomInteractText = true, AllowCustomInteract = true, }
        for _, c in ipairs(Character.CharacterList) do c.CampaignInteractionType = NONE end
        if not opts.no_doctor then Character.CharacterList[#Character.CharacterList + 1] = W.doctor end
        W.infos = {}
        for i, c in ipairs(W.crew) do
            c.CharacterHealth = { _wounds = {}, }
            c.Info = { _clr_type = "Barotrauma.CharacterInfo", ID = i, Character = c, }
            W.infos[i] = c.Info
        end
        -- A crew member whose body is not in the round: no Character, and the clinic skips it.
        W.infos[#W.infos + 1] = { _clr_type = "Barotrauma.CharacterInfo", ID = 99, }
        function W.hurt(character, wounds) character.CharacterHealth._wounds = wounds end

        local clinic = {}
        W.clinic = clinic
        local function wounds_of(health)
            local out = {}
            for _, w in ipairs(health._wounds) do out[#out + 1] = { Price = w[1], _wound = w, } end
            return out
        end
        function clinic.GetCrewCharacters()
            local out = {}
            for _, info in ipairs(W.infos) do out[#out + 1] = info end
            return out
        end
        function clinic.GetBalance() return W.wallet end
        function clinic.GetTotalCost()
            local total = 0
            for _, m in ipairs(W.pending) do
                for _, a in ipairs(m.Afflictions) do total = total + a.Price end
            end
            return total
        end
        function clinic.OnUpdate() W.updates[#W.updates + 1] = #W.pending end
        local private = {}
        function private.GetAllAfflictions(health)
            if W.fail == "quote" then error("simulated quote failure", 0) end
            return wounds_of(health)
        end
        function private.IsOutpostInCombat() return W.fighting == true end
        function private.ClearPendingHeals() W.pending = {} end
        -- InsertPendingCrewMember: a hurt crew member's entry replaces the one in the list; a healthy one's is left.
        function private.AddEverythingToPending()
            if W.fail == "add" then error("simulated add failure", 0) end
            for _, info in ipairs(W.infos) do
                local found = info.Character ~= nil and wounds_of(info.Character.CharacterHealth) or {}
                if #found > 0 then
                    for i = #W.pending, 1, -1 do
                        if W.pending[i].CharacterInfoID == info.ID then table.remove(W.pending, i) end
                    end
                    W.pending[#W.pending + 1] = { CharacterInfoID = info.ID, Afflictions = found, }
                end
            end
        end
        -- HealAllPending(force = false, client = null): refused, else TryPurchase (which tells the doctor's window while the
        -- list is still full: OnMoneyChanged), else each wound treated and the list emptied.
        local results = env.enums["Barotrauma.MedicalClinic+HealRequestResult"]
        function private.HealAllPending(force, client)
            assert(force == nil and client == nil, "HealAllPending called with arguments")
            if W.fighting or W.answer_refused then return results.Refused end
            if W.before_pay ~= nil then W.before_pay() end
            local cost = clinic.GetTotalCost()
            if cost > W.wallet then return results.InsufficientFunds end
            W.wallet = W.wallet - cost
            W.paid[#W.paid + 1] = cost
            if cost > 0 then clinic.OnUpdate() end
            if W.fail == "heal" then error("simulated heal failure", 0) end
            for _, m in ipairs(W.pending) do
                local health = W.infos[m.CharacterInfoID].Character.CharacterHealth
                local left = {}
                for _, w in ipairs(health._wounds) do
                    if w.left ~= nil then left[#left + 1] = { w.left, } end
                end
                health._wounds = left
            end
            W.pending = {}
            return W.answer or results.Success
        end
        setmetatable(clinic, { __index = function(_, key)
            if key == "PendingHeals" then
                local out = {}
                for i, m in ipairs(W.pending) do out[i] = m end
                return out
            end
            if private[key] ~= nil and env.exposed_members["Barotrauma.MedicalClinic." .. key] then return private[key] end
            error("cannot access field " .. tostring(key) .. " of userdata<Barotrauma.MedicalClinic>", 0)
        end, })
        W.w.campaign.MedicalClinic = clinic
        qm_think(env)
        W.view = h.sl_view(W)
        return W, env
    end

    -- Half a second and a frame: the outpost and the price are read again.
    local function step(W, seconds)
        W.env.now = W.env.now + (seconds or 0.5)
        qm_frame(W.env)
    end

    local function open_tab(W)
        W.view.tab_buttons.heal.OnClicked()
        qm_frame(W.env)
        qm_frame(W.env)
    end

    -- A press and a release of the button, as the game does them (GUIButton.cs:270-304).
    local function click(W)
        W.view.heal.button.OnButtonDown()
        W.view.heal.button.OnClicked()
    end

    local function said(W) return h.qm_block_text(W.view.heal.block, false) end

    -- The button: its label and whether it can be clicked.
    local function button(W)
        local b = W.view.heal.button
        return b.Text.Value .. "/" .. tostring(b.Enabled)
    end

    local function paid(W) return table.concat(W.paid, ",") end

    local function message(W)
        local m = W.env.messages[#W.env.messages]
        return m and m.text
    end

    run_test("HT1 the Heal tab shows only while docked at an outpost; greyed with why with no doctor, a hostile one or in "
        .. "multiplayer; hidden with its switch off", function()
        local W, env = heal_world()
        local b = W.view.tab_buttons.heal
        local function look() return md_look(b) .. "/" .. tostring(b.ToolTip and b.ToolTip.SanitizedValue) end
        eq("HT1 its text", b.Text.Value, "Heal")
        eq("HT1 at an outpost with a doctor", look(), "visible/true/Have this outpost's doctor heal the whole crew from here.")
        W.doctor.IsDead = true
        step(W)
        eq("HT1 the doctor dead", look(), "visible/false/This outpost has no doctor to heal your crew.")
        W.doctor.IsDead, W.doctor.Removed = false, true
        step(W)
        eq("HT1 the doctor removed", md_look(b), "visible/false")
        W.doctor.Removed = false
        W.doctor.ShouldShowCustomInteractText, W.doctor.AllowCustomInteract = false, false
        step(W)
        eq("HT1 a hostile outpost", look(), "visible/false/This outpost is hostile, so its doctor will not heal your crew.")
        W.doctor.ShouldShowCustomInteractText, W.doctor.AllowCustomInteract = true, true
        step(W)
        eq("HT1 back", md_look(b), "visible/true")
        W.undock(Submarine.MainSub, W.outpost)
        step(W)
        eq("HT1 undocked", md_look(b), "hidden")
        W.dock(Submarine.MainSub, W.outpost)
        env.level.IsLoadedOutpost = false
        step(W)
        eq("HT1 not an outpost level", md_look(b), "hidden")
        env.level.IsLoadedOutpost = true
        step(W)
        eq("HT1 docked again", md_look(b), "visible/true")
        env.settings.HealTab.Value = false
        qm_frame(env)
        eq("HT1 the switch off, at once", md_look(b), "hidden")
        env.settings.HealTab.Value = true
        qm_frame(env)
        eq("HT1 on again, at once", md_look(b), "visible/true")
        Game.GameSession.Campaign = nil
        step(W)
        eq("HT1 no campaign", md_look(b), "hidden")

        local N = heal_world({ no_doctor = true, })
        eq("HT1 no doctor", md_look(N.view.tab_buttons.heal), "visible/false")

        local M = heal_world({ multiplayer = true, })
        M.hurt(M.captain, { { 100, }, })
        eq("HT1 multiplayer", md_look(M.view.tab_buttons.heal) .. "/" .. M.view.tab_buttons.heal.ToolTip.SanitizedValue,
            "visible/false/Healing from the window works only in single player. Visit the doctor.")
        M.view.tab_buttons.heal.OnClicked()
        qm_frame(M.env)
        eq("HT1 multiplayer: the tab does not open", M.view.tab, "manifest")
    end)

    run_test("HT2 one click heals everyone the doctor would, for the price on the button, taken once; the doctor's window is "
        .. "told once its list is empty", function()
        local W = heal_world()
        W.hurt(W.captain, { { 100, }, { 30, }, })
        W.hurt(W.security, { { 70, }, })
        open_tab(W)
        eq("HT2 the offer", said(W), "Crew to heal: 2\nPrice: 200 mk\nYou have: 1000 mk")
        eq("HT2 the button", button(W), "Heal crew for 200 mk/true")
        eq("HT2 the clinic's list untouched so far", #W.pending, 0)
        click(W)
        eq("HT2 paid once", paid(W), "200")
        eq("HT2 the wallet", W.wallet, 800)
        eq("HT2 healed", #W.captain.CharacterHealth._wounds + #W.security.CharacterHealth._wounds, 0)
        eq("HT2 said", message(W), "Healed 2 crew for 200 mk.")
        eq("HT2 the doctor's window told last with the list empty", W.updates[#W.updates], 0)
        step(W)
        eq("HT2 the panel", said(W), "Nobody in the crew needs healing.\n\nHealed 2 crew for 200 mk.")
        eq("HT2 the button after", button(W), "Heal crew/false")
        W.view.tab_buttons.manifest.OnClicked()
        qm_frame(W.env)
        eq("HT2 no console line", h.qm_count_logs(W.env, "tablet error"), 0)
    end)

    run_test("HT3 nobody hurt: said, no price, and a click does nothing", function()
        local W = heal_world()
        open_tab(W)
        eq("HT3 said", said(W), "Nobody in the crew needs healing.")
        eq("HT3 the button", button(W), "Heal crew/false")
        click(W)
        eq("HT3 nothing paid", paid(W) .. "/" .. #W.env.messages, "/0")
        -- Healed some other way between the price shown and the click.
        W.hurt(W.captain, { { 100, }, })
        step(W)
        eq("HT3 hurt", button(W), "Heal crew for 100 mk/true")
        W.hurt(W.captain, {})
        click(W)
        eq("HT3 healed meanwhile: nothing paid", paid(W), "")
        eq("HT3 healed meanwhile: said", message(W), "Nobody in the crew needs healing.")
    end)

    run_test("HT4 not enough money: said with the price, no click; money spent between the price and the click", function()
        local W = heal_world({ money = 99, })
        W.hurt(W.captain, { { 100, }, })
        open_tab(W)
        eq("HT4 said", said(W), "Crew to heal: 1\nPrice: 100 mk\nYou have: 99 mk\nNot enough money to heal the crew.")
        eq("HT4 the button", button(W), "Heal crew/false")
        click(W)
        eq("HT4 nothing paid", paid(W), "")
        W.wallet = 100
        step(W)
        eq("HT4 exactly enough", button(W), "Heal crew for 100 mk/true")
        W.wallet = 50
        click(W)
        eq("HT4 spent meanwhile", paid(W) .. "/" .. W.wallet .. "/" .. message(W), "/50/Not enough money to heal the crew.")
        step(W)
        eq("HT4 still short: said once", said(W),
            "Crew to heal: 1\nPrice: 100 mk\nYou have: 50 mk\nNot enough money to heal the crew.")
        W.wallet = 100
        step(W)
        eq("HT4 the money back: the old reason gone", said(W), "Crew to heal: 1\nPrice: 100 mk\nYou have: 100 mk")
        -- The game's own refusal, should its purchase fail where the check passed.
        W.wallet = 100
        step(W, 1.5)
        W.before_pay = function() W.wallet = 10 end
        click(W)
        eq("HT4 the game refuses the purchase", paid(W) .. "/" .. message(W), "/Not enough money to heal the crew.")
        eq("HT4 the clinic's list left empty", #W.pending, 0)
        eq("HT4 still hurt", #W.captain.CharacterHealth._wounds, 1)
    end)

    run_test("HT5 a double click pays once, also when one treatment leaves wounds behind; those can be paid for after the "
        .. "lock", function()
        local W = heal_world()
        W.hurt(W.captain, { { 100, left = 40, }, })
        open_tab(W)
        click(W)
        click(W)
        eq("HT5 in one frame", paid(W), "100")
        step(W, 0.3)
        eq("HT5 what is left, not to be clicked yet", button(W), "Heal crew for 40 mk/false")
        click(W)
        eq("HT5 within the lock", paid(W), "100")
        step(W, 0.8)
        eq("HT5 after it", button(W), "Heal crew for 40 mk/true")
        click(W)
        eq("HT5 the rest", paid(W), "100,40")
        eq("HT5 healed", #W.captain.CharacterHealth._wounds, 0)
    end)

    run_test("HT6 the price changes between showing and paying: a higher one is not paid but shown, a lower one is what is "
        .. "paid", function()
        local W = heal_world()
        W.hurt(W.captain, { { 100, }, })
        open_tab(W)
        W.hurt(W.captain, { { 100, }, { 25, }, })
        click(W)
        eq("HT6 up: not paid", paid(W), "")
        eq("HT6 up: said", message(W), "The price went up, so nobody was healed.")
        step(W, 1.1)
        eq("HT6 the new price", button(W), "Heal crew for 125 mk/true")
        eq("HT6 up: not kept on the panel", said(W), "Crew to heal: 1\nPrice: 125 mk\nYou have: 1000 mk")
        W.hurt(W.captain, { { 60, }, })
        click(W)
        eq("HT6 down: the lower price", paid(W) .. "/" .. message(W), "60/Healed 1 crew for 60 mk.")
        -- Pressed at one price and released at a higher one: the price at the press is what was agreed to.
        W.hurt(W.captain, { { 100, }, })
        step(W, 1.1)
        W.view.heal.button.OnButtonDown()
        W.hurt(W.captain, { { 125, }, })
        step(W)
        eq("HT6 held: the label moved on", button(W), "Heal crew for 125 mk/true")
        W.view.heal.button.OnClicked()
        eq("HT6 held: not paid", paid(W) .. "/" .. message(W), "60/The price went up, so nobody was healed.")
        W.hurt(W.captain, { { 90, }, })
        step(W, 1.1)
        W.view.heal.button.OnClicked()
        eq("HT6 released with no press: nothing", paid(W), "60")
        -- Pressed at 90 and let go elsewhere; the price falls, then the button gets a release with no press of its own.
        W.view.heal.button.OnButtonDown()
        W.hurt(W.captain, { { 80, }, })
        step(W)
        W.hurt(W.captain, { { 85, }, })
        W.view.heal.button.OnClicked()
        eq("HT6 an old press: at most the price now shown", paid(W), "60")
        -- The clinic's own total above the price shown, whatever the reason: not paid either.
        W.hurt(W.captain, { { 100, }, })
        step(W, 1.1)
        local real = W.clinic.GetTotalCost
        W.clinic.GetTotalCost = function() return real() + 1 end
        click(W)
        eq("HT6 the clinic's total higher", paid(W) .. "/" .. #W.pending .. "/" .. message(W),
            "60/0/The price went up, so nobody was healed.")
        W.clinic.GetTotalCost = real
        -- Up and past the money: the money is what is said.
        step(W, 1.1)
        W.hurt(W.captain, { { 5000, }, })
        click(W)
        eq("HT6 up past the money", paid(W) .. "/" .. message(W), "60/Not enough money to heal the crew.")
    end)

    run_test("HT7 the clinic's list: a pick made at the doctor is left alone while the tab is shown, and one for wounds "
        .. "healed since is not paid for", function()
        local W = heal_world()
        W.pending = { { CharacterInfoID = 2, Afflictions = { { Price = 500, }, }, }, }
        W.hurt(W.captain, { { 100, }, })
        open_tab(W)
        step(W)
        eq("HT7 left alone", #W.pending .. "/" .. #W.updates, "1/0")
        eq("HT7 not in the price", button(W), "Heal crew for 100 mk/true")
        -- A click that heals nobody leaves it alone too: the price up, the money short, nobody hurt.
        W.hurt(W.captain, { { 101, }, })
        click(W)
        eq("HT7 the price up: left alone", paid(W) .. "/" .. #W.pending, "/1")
        step(W, 1.1)
        W.wallet = 100
        click(W)
        eq("HT7 the money short: left alone", paid(W) .. "/" .. #W.pending, "/1")
        W.wallet = 1000
        step(W, 1.1)
        W.hurt(W.captain, {})
        click(W)
        eq("HT7 nobody hurt: left alone", paid(W) .. "/" .. #W.pending .. "/" .. #W.updates, "/1/0")
        W.hurt(W.captain, { { 100, }, })
        step(W, 1.1)
        click(W)
        eq("HT7 not paid for", paid(W) .. "/" .. W.wallet, "100/900")
        eq("HT7 the list empty", #W.pending, 0)
    end)

    run_test("HT8 the doctor refuses (the outpost fights the crew) or is busy: nothing paid, and said", function()
        local W = heal_world()
        W.hurt(W.captain, { { 100, }, })
        open_tab(W)
        W.fighting = true
        W.pending = { { CharacterInfoID = 2, Afflictions = { { Price = 500, }, }, }, }
        click(W)
        eq("HT8 refused: nothing paid, the picks at the doctor kept", paid(W) .. "/" .. #W.pending, "/1")
        eq("HT8 refused: the game's words", message(W),
            "Due to an ongoing incident at the outpost the medics are currently too busy to help your crew.")
        step(W, 1.1)
        eq("HT8 refused: the panel and the button", said(W) .. "/" .. button(W), "Due to an ongoing incident at the outpost "
            .. "the medics are currently too busy to help your crew./Heal crew/false")
        W.fighting = false
        step(W)
        eq("HT8 the fight over", said(W), "Crew to heal: 1\nPrice: 100 mk\nYou have: 1000 mk")
        W.answer_refused = true
        click(W)
        eq("HT8 refused by the clinic alone: nothing paid, the list empty", paid(W) .. "/" .. #W.pending, "/0")
        check("HT8 refused by the clinic alone: said", message(W):find("ongoing incident", 1, true) ~= nil)
        W.answer_refused = nil
        -- Busy: the tab stays, with no price.
        W.doctor.ShouldShowCustomInteractText = false
        step(W, 1.1)
        eq("HT8 busy: still on the tab", W.view.tab .. "/" .. md_look(W.view.tab_buttons.heal), "heal/visible/true")
        check("HT8 busy: said", said(W):find("The doctor cannot see anyone right now.", 1, true) == 1)
        eq("HT8 busy: the button", button(W), "Heal crew/false")
        -- Knocked out, which also stops AllowCustomInteract: busy, not hostile.
        W.doctor.AllowCustomInteract, W.doctor.Stun = false, 5
        step(W)
        eq("HT8 stunned: busy", W.view.tab, "heal")
        W.doctor.Stun, W.doctor.IsIncapacitated = 0, true
        step(W)
        eq("HT8 unconscious: busy", W.view.tab, "heal")
        W.doctor.IsIncapacitated, W.doctor.AllowCustomInteract, W.doctor.ShouldShowCustomInteractText = false, true, true
        step(W)
        eq("HT8 free again", button(W), "Heal crew for 100 mk/true")
        -- Busy, then gone, between the price and the click.
        W.doctor.ShouldShowCustomInteractText = false
        click(W)
        eq("HT8 busy at the click", paid(W) .. "/" .. message(W), "/The doctor cannot see anyone right now.")
        W.doctor.ShouldShowCustomInteractText = true
        step(W, 1.1)
        eq("HT8 free once more: the old reason gone", said(W), "Crew to heal: 1\nPrice: 100 mk\nYou have: 1000 mk")
        W.doctor.IsDead = true
        click(W)
        eq("HT8 dead at the click", paid(W) .. "/" .. message(W), "/This outpost has no doctor to heal your crew.")
        step(W)
        eq("HT8 the tab greyed, back on the Manifest", W.view.tab .. "/" .. md_look(W.view.tab_buttons.heal),
            "manifest/visible/false")
        -- A second doctor who is free counts.
        Character.CharacterList[#Character.CharacterList + 1] = { ID = 51, CampaignInteractionType = MEDICAL,
            ShouldShowCustomInteractText = true, }
        step(W)
        eq("HT8 a second doctor", md_look(W.view.tab_buttons.heal), "visible/true")
        -- A busy one and then one who will not talk: busy, in either order.
        local list = Character.CharacterList
        local busy = { ID = 52, CampaignInteractionType = MEDICAL, AllowCustomInteract = true, }
        local hostile = { ID = 53, CampaignInteractionType = MEDICAL, AllowCustomInteract = false, }
        for _, two in ipairs({ { busy, hostile, }, { hostile, busy, }, }) do
            Character.CharacterList = two
            step(W)
            eq("HT8 busy and hostile", Quartermaster.heal_tab.get_heal().status, "busy")
        end
        Character.CharacterList = list
    end)

    run_test("HT9 undocked, multiplayer or switched off between the price and the click: nothing paid", function()
        local W, env = heal_world()
        W.hurt(W.captain, { { 100, }, })
        open_tab(W)
        W.undock(Submarine.MainSub, W.outpost)
        click(W)
        eq("HT9 undocked", paid(W) .. "/" .. #env.messages, "/0")
        W.dock(Submarine.MainSub, W.outpost)
        step(W, 1.1)
        Game.IsMultiplayer = true
        click(W)
        eq("HT9 multiplayer", paid(W) .. "/" .. message(W),
            "/Healing from the window works only in single player. Visit the doctor.")
        Game.IsMultiplayer = false
        step(W, 1.1)
        W.view.tab_buttons.heal.OnClicked()
        step(W)
        eq("HT9 live again", button(W), "Heal crew for 100 mk/true")
        env.settings.HealTab.Value = false
        click(W)
        eq("HT9 switched off", paid(W), "")
        qm_frame(env)
        eq("HT9 switched off: on the Manifest", W.view.tab, "manifest")
    end)

    run_test("HT10 the clinic raises: a price that cannot be read is said, logged once and tried again; a treatment that "
        .. "raises once paid turns the tab off, so it is never charged again", function()
        local W, env = heal_world()
        W.hurt(W.captain, { { 100, }, })
        W.fail = "quote"
        open_tab(W)
        step(W)
        eq("HT10 the price unread", said(W) .. "/" .. button(W),
            "Could not read the price. See the console (F3)./Heal crew/false")
        eq("HT10 logged once", h.qm_count_logs(env, "Heal.quote", "simulated quote failure"), 1)
        W.fail = nil
        step(W)
        eq("HT10 read again", button(W), "Heal crew for 100 mk/true")
        -- The price unreadable at the click: said, nothing paid, the tab still on.
        W.fail = "quote"
        click(W)
        eq("HT10 unread at the click", paid(W) .. "/" .. message(W), "/Could not read the price. See the console (F3).")
        W.fail = nil
        step(W, 1.1)
        eq("HT10 unread at the click: still on", button(W), "Heal crew for 100 mk/true")
        W.fail = "heal"
        click(W)
        eq("HT10 the heal raised", message(W), "The healing went wrong, and your money may have been taken. See the console (F3).")
        eq("HT10 logged once", h.qm_count_logs(env, "Heal.treat", "simulated heal failure"), 1)
        eq("HT10 paid once, the list empty", paid(W) .. "/" .. #W.pending, "100/0")
        W.fail = nil
        step(W, 2)
        click(W)
        eq("HT10 not again", paid(W), "100")
        eq("HT10 off for the load", W.view.tab .. "/" .. md_look(W.view.tab_buttons.heal) .. "/"
            .. W.view.tab_buttons.heal.ToolTip.SanitizedValue,
            "manifest/visible/false/Healing from the window is not available. See the console (F3).")

        -- Raising before anything is paid, and an update of the doctor's window that raises after it.
        local A = heal_world()
        A.hurt(A.captain, { { 100, }, })
        open_tab(A)
        A.fail = "add"
        click(A)
        eq("HT10 the add raised", paid(A) .. "/" .. #A.pending .. "/" .. message(A),
            "/0/The healing went wrong, and your money may have been taken. See the console (F3).")
        local U = heal_world()
        U.hurt(U.captain, { { 100, }, })
        open_tab(U)
        local paid_yet = U.clinic.OnUpdate
        U.clinic.OnUpdate = function()
            if #U.pending == 0 then error("simulated update failure", 0) end
            paid_yet()
        end
        click(U)
        eq("HT10 the update raised: healed all the same", paid(U) .. "/" .. message(U), "100/Healed 1 crew for 100 mk.")
        eq("HT10 the update raised: logged", h.qm_count_logs(U.env, "Heal.refresh", "simulated update failure"), 1)
        -- An answer the game does not have today: what it did is unknown, so the tab goes off too.
        local K = heal_world()
        K.hurt(K.captain, { { 100, }, })
        open_tab(K)
        K.answer = K.env.enums["Barotrauma.MedicalClinic+HealRequestResult"].Unknown
        click(K)
        step(K)
        eq("HT10 an unknown answer: said and off", message(K) .. "/" .. md_look(K.view.tab_buttons.heal),
            "The healing went wrong, and your money may have been taken. See the console (F3)./visible/false")
        -- The window turned the tab off (its state raised): a button left on screen does nothing.
        local B = heal_world()
        B.hurt(B.captain, { { 100, }, })
        open_tab(B)
        local list = Character.CharacterList
        Character.CharacterList = { setmetatable({}, { __index = function() error("simulated state failure", 0) end, }), }
        step(B)
        Character.CharacterList = list
        eq("HT10 the state raised: greyed", md_look(B.view.tab_buttons.heal), "visible/false")
        click(B)
        eq("HT10 the state raised: nothing paid", paid(B), "")
        -- A game that tells nobody (OnUpdate is nil while nothing listens).
        local Q = heal_world()
        Q.hurt(Q.captain, { { 0, }, })
        open_tab(Q)
        eq("HT10 a free treatment", button(Q), "Heal crew for 0 mk/true")
        getmetatable(Q.clinic).__index = (function(real)
            return function(t, key)
                if key == "OnUpdate" then return nil end
                return real(t, key)
            end
        end)(getmetatable(Q.clinic).__index)
        Q.clinic.OnUpdate = nil
        click(Q)
        eq("HT10 nobody listening: healed, no error", message(Q) .. "/" .. h.qm_count_logs(Q.env, "Heal."),
            "Healed 1 crew for 0 mk./0")
    end)

    run_test("HT11 a game whose clinic changed: the tab greyed with why, said once, the other tabs working", function()
        local W, env = heal_world({ missing = "HealAllPending", })
        eq("HT11 greyed", md_look(W.view.tab_buttons.heal) .. "/" .. W.view.tab_buttons.heal.ToolTip.SanitizedValue,
            "visible/false/Healing from the window is not available. See the console (F3).")
        eq("HT11 said once", h.qm_count_logs(env, "Heal setup", "HealAllPending"), 1)
        local E = heal_world({ no_success = true, })
        eq("HT11 an answer renamed: greyed", md_look(E.view.tab_buttons.heal), "visible/false")
        eq("HT11 an answer renamed: said once", h.qm_count_logs(E.env, "Heal setup", "an enum has changed"), 1)
        W.view.tab_buttons.sell.OnClicked()
        qm_frame(env)
        eq("HT11 Sell works", W.view.tab, "sell")
    end)

    run_test("HT12 what the last click did stays on the panel until the tab is left; the round's end forgets it all", function()
        local W, env = heal_world()
        W.hurt(W.captain, { { 100, }, })
        open_tab(W)
        click(W)
        step(W, 5)
        check("HT12 still said", said(W):find("Healed 1 crew for 100 mk.", 1, true) ~= nil)
        W.view.tab_buttons.manifest.OnClicked()
        qm_frame(env)
        eq("HT12 the price is not read off the tab", Quartermaster.heal_tab.get_heal().quote, nil)
        W.view.tab_buttons.heal.OnClicked()
        step(W)
        check("HT12 left and back: gone", said(W):find("Healed", 1, true) == nil)
        Quartermaster.tablet.round_end()
        eq("HT12 the round's end", Quartermaster.heal_tab.get_heal().status, "away")
        -- A click just before the round's end does not lock the next round's.
        W.hurt(W.captain, { { 100, }, })
        step(W, 1.1)
        click(W)
        Quartermaster.tablet.round_end()
        W.hurt(W.captain, { { 100, }, })
        W.env.now = W.env.now + 0.1
        qm_frame(env)
        if W.view.tab ~= "heal" then open_tab(W) end
        qm_frame(env)
        eq("HT12 no lock left", button(W), "Heal crew for 100 mk/true")
        check("HT12 no message left", said(W):find("Healed", 1, true) == nil)
    end)

    run_test("HT13 English.xml has the Heal tab's texts as the code says them when the file has none", function()
        local function read(path)
            local f = assert(io.open(h.mod_dir .. path, "rb"))
            local s = f:read("*a")
            f:close()
            return s
        end
        local english, src, n = read("/Texts/English.xml"), read("/Lua/heal_tab.lua"), 0
        for tag, fallback in src:gmatch('text%("quartermaster%.(%w+)",%s*"([^"]*)"%)') do
            n = n + 1
            eq("HT13 " .. tag, english:match("<quartermaster%." .. tag .. ">([^<]*)</quartermaster%." .. tag .. ">"), fallback)
        end
        eq("HT13 every text read", n, 17)
    end)
end
