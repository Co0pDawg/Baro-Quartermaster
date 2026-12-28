-- Offline tests for Heal (Quartermaster/Lua/heal_tab.lua, a menu_only module on the Outpost terminal menu). Run by
-- tests/run_tests.lua, which passes its harness (h): run_test (it obeys QM_PART), check, eq, the stub world helpers and
-- the mod's path.
--
-- The world: the Sell tab's (h.sl_world: a campaign, the crew's sub docked to an outpost), a doctor there, and a mirror of
-- the game's clinic (MedicalClinic.cs) as it reaches Lua (probed on the installed game and MoonSharp DLLs: an
-- ImmutableArray and a List come as a new table each read, HealRequestResult as userdata equal to the enum table's value,
-- OnUpdate as a function, the private methods only once made accessible).

return function(h)
    local run_test, check, eq = h.run_test, h.check, h.eq
    local qm_frame, qm_think = h.qm_frame, h.qm_think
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
        W.w.campaign.GetBalance = function() return W.wallet end -- the menu's BALANCE line
        qm_think(env)
        W.view = h.sl_view(W)
        return W, env
    end

    -- Half a second and two frames: the outpost status and the price are read and drawn on the Outpost menu.
    local function step(W, seconds)
        W.env.now = W.env.now + (seconds or 0.5)
        qm_frame(W.env)
        qm_frame(W.env)
    end

    local function open_menu(W)
        W.view.tab_buttons.outpost.OnClicked()
        qm_frame(W.env)
        qm_frame(W.env)
        qm_frame(W.env)
    end

    -- Clicks the Heal line on the Outpost menu (opens Y/N when ok, or logs the reason when dimmed).
    local function pick_heal(W)
        local cmd = W.view.outpost.cmd.heal
        assert(cmd ~= nil, "no heal line on outpost menu")
        cmd.button.OnClicked()
        qm_frame(W.env)
    end

    -- Clicks Heal and, if the Y/N prompt opened, clicks [Y] YES.
    local function heal_yes(W)
        pick_heal(W)
        if W.view.outpost.yes.button.Visible then
            W.view.outpost.yes.button.OnClicked()
            qm_frame(W.env)
        end
    end

    -- The Heal line on the Outpost menu: "<left> | <right> | <colour>" (or "none" when hidden).
    local function line(W)
        local cmd = W.view.outpost and W.view.outpost.cmd.heal
        if cmd == nil then return "none" end
        return cmd.left.text .. " | " .. cmd.right.text .. " | " .. tostring(cmd.left.color)
    end

    local function seen(W)
        local s = W.view.tab_seen.heal
        return s.state .. "/" .. tostring(s.tip) .. "/" .. tostring(s.note)
    end

    local function paid(W) return table.concat(W.paid, ",") end

    local function last_log()
        local log = Quartermaster.outpost_menu.get_state().log
        local e = log[#log]
        return e ~= nil and e.text or nil
    end

    local function log_count()
        return #Quartermaster.outpost_menu.get_state().log
    end

    run_test("HT1 Heal is menu_only on the Outpost menu: live when docked with a doctor and someone hurt; greyed with "
        .. "reason when undocked, no doctor, hostile or in multiplayer; hidden only with its switch off", function()
        local W, env = heal_world()
        eq("HT1 no top bar button", W.view.tab_buttons.heal, nil)
        eq("HT1 no strip button", h.qm_find(W.view.root, "qm_strip:heal"), nil)
        eq("HT1 show_tab rejects menu_only", Quartermaster.tablet.show_tab(W.view, "heal"), false)
        W.hurt(W.captain, { { 100, }, })
        open_menu(W)
        eq("HT1 docked with a doctor and someone hurt", line(W), "[2] HEAL CREW | 1 hurt, 100 mk | GREEN")
        eq("HT1 its tooltip", W.view.tab_seen.heal.tip, "Have this outpost's doctor heal the whole crew from here.")
        W.doctor.IsDead = true
        step(W)
        eq("HT1 the doctor dead", seen(W), "greyed/This outpost has no doctor to heal your crew./no doctor")
        eq("HT1 the doctor dead line", line(W), "[2] HEAL CREW | no doctor | DIM")
        W.doctor.IsDead, W.doctor.Removed = false, true
        step(W)
        eq("HT1 the doctor removed", W.view.tab_seen.heal.state .. "/" .. W.view.tab_seen.heal.note, "greyed/no doctor")
        W.doctor.Removed = false
        W.doctor.ShouldShowCustomInteractText, W.doctor.AllowCustomInteract = false, false
        step(W)
        eq("HT1 a hostile outpost", seen(W),
            "greyed/This outpost is hostile, so its doctor will not heal your crew./outpost is hostile")
        W.doctor.ShouldShowCustomInteractText, W.doctor.AllowCustomInteract = true, true
        step(W)
        eq("HT1 back", line(W), "[2] HEAL CREW | 1 hurt, 100 mk | GREEN")
        W.undock(Submarine.MainSub, W.outpost)
        qm_frame(env)
        qm_frame(env)
        eq("HT1 undocked: greyed at once (not hidden)", seen(W),
            "greyed/Healing works only while docked at an outpost./not docked")
        eq("HT1 undocked line", line(W), "[2] HEAL CREW | not docked | DIM")
        W.dock(Submarine.MainSub, W.outpost)
        env.level.IsLoadedOutpost = false
        step(W)
        eq("HT1 not an outpost level: greyed", W.view.tab_seen.heal.state .. "/" .. W.view.tab_seen.heal.note,
            "greyed/not docked")
        env.level.IsLoadedOutpost = true
        step(W)
        eq("HT1 docked again", line(W), "[2] HEAL CREW | 1 hurt, 100 mk | GREEN")
        env.settings.HealTab.Value = false
        qm_frame(env)
        qm_frame(env)
        eq("HT1 the switch off: hidden at once", W.view.tab_seen.heal.state .. "/" .. line(W), "hidden/none")
        env.settings.HealTab.Value = true
        step(W)
        eq("HT1 on again, at once", line(W), "[2] HEAL CREW | 1 hurt, 100 mk | GREEN")
        Game.GameSession.Campaign = nil
        step(W)
        eq("HT1 no campaign: greyed", W.view.tab_seen.heal.state .. "/" .. W.view.tab_seen.heal.note, "greyed/not docked")

        local N = heal_world({ no_doctor = true, })
        open_menu(N)
        eq("HT1 no doctor", line(N), "[2] HEAL CREW | no doctor | DIM")

        local M = heal_world({ multiplayer = true, })
        M.hurt(M.captain, { { 100, }, })
        open_menu(M)
        eq("HT1 multiplayer", seen(M),
            "greyed/Healing from the window works only in single player. Visit the doctor./single player only")
        pick_heal(M)
        eq("HT1 multiplayer: logs reason, no question", tostring(M.view.outpost.yes.button.Visible) .. "/" .. last_log(),
            "false/HEAL CREW: single player only.")
    end)

    run_test("HT2 picking Heal asks Y/N and Yes heals everyone the doctor would, for the quoted price, taken once; the "
        .. "doctor's window is told once its list is empty", function()
        local W = heal_world()
        W.hurt(W.captain, { { 100, }, { 30, }, })
        W.hurt(W.security, { { 70, }, })
        open_menu(W)
        eq("HT2 the line", line(W), "[2] HEAL CREW | 2 hurt, 200 mk | GREEN")
        eq("HT2 the clinic's list untouched so far", #W.pending, 0)
        pick_heal(W)
        eq("HT2 asks", W.view.outpost.prompt.text .. " " .. W.view.outpost.yes.text .. " " .. W.view.outpost.no.text
            .. " " .. tostring(W.view.outpost.yes.button.Visible), "HEAL 2 CREW FOR 200 mk? [Y] YES [N] NO true")
        eq("HT2 nothing paid before Yes", paid(W), "")
        W.view.outpost.yes.button.OnClicked()
        qm_frame(W.env)
        eq("HT2 paid once", paid(W), "200")
        eq("HT2 the wallet", W.wallet, 800)
        eq("HT2 healed", #W.captain.CharacterHealth._wounds + #W.security.CharacterHealth._wounds, 0)
        eq("HT2 logged", last_log(), "Healed 2 crew for 200 mk.")
        eq("HT2 the doctor's window told last with the list empty", W.updates[#W.updates], 0)
        step(W)
        eq("HT2 line after", line(W), "[2] HEAL CREW | nobody is hurt | DIM")
        W.view.tab_buttons.manifest.OnClicked()
        qm_frame(W.env)
        eq("HT2 no console line", h.qm_count_logs(W.env, "tablet error"), 0)
    end)

    run_test("HT3 nobody hurt: dimmed with reason, picking logs reason and pays nothing; healed meanwhile pays nothing",
        function()
        local W = heal_world()
        open_menu(W)
        eq("HT3 line", line(W), "[2] HEAL CREW | nobody is hurt | DIM")
        pick_heal(W)
        eq("HT3 nothing paid, logged", paid(W) .. "/" .. last_log(), "/HEAL CREW: nobody is hurt.")
        -- Healed some other way between the question and Yes.
        W.hurt(W.captain, { { 100, }, })
        step(W)
        eq("HT3 hurt", line(W), "[2] HEAL CREW | 1 hurt, 100 mk | GREEN")
        pick_heal(W)
        W.hurt(W.captain, {})
        W.view.outpost.yes.button.OnClicked()
        qm_frame(W.env)
        eq("HT3 healed meanwhile: nothing paid", paid(W), "")
        eq("HT3 healed meanwhile: logged", last_log(), "Nobody in the crew needs healing.")
    end)

    run_test("HT4 not enough money: dimmed with reason; money spent between the question and Yes pays nothing", function()
        local W = heal_world({ money = 99, })
        W.hurt(W.captain, { { 100, }, })
        open_menu(W)
        eq("HT4 dimmed", line(W), "[2] HEAL CREW | 1 hurt, 100 mk: not enough | DIM")
        local q_short, why_short = Quartermaster.heal_tab.ask()
        eq("HT4 ask while short", tostring(q_short) .. "/" .. tostring(why_short), "nil/1 hurt, 100 mk: not enough")
        pick_heal(W)
        eq("HT4 nothing paid, logged", paid(W) .. "/" .. last_log(), "/HEAL CREW: 1 hurt, 100 mk: not enough.")
        W.wallet = 100
        step(W)
        eq("HT4 exactly enough", line(W), "[2] HEAL CREW | 1 hurt, 100 mk | GREEN")
        pick_heal(W)
        W.wallet = 50
        W.view.outpost.yes.button.OnClicked()
        qm_frame(W.env)
        eq("HT4 spent meanwhile", paid(W) .. "/" .. W.wallet .. "/" .. last_log(),
            "/50/Not enough money to heal the crew.")
        step(W)
        eq("HT4 still short", line(W), "[2] HEAL CREW | 1 hurt, 100 mk: not enough | DIM")
        W.wallet = 100
        step(W)
        eq("HT4 the money back", line(W), "[2] HEAL CREW | 1 hurt, 100 mk | GREEN")
        -- The game's own refusal, should its purchase fail where the check passed.
        W.wallet = 100
        step(W, 1.5)
        W.before_pay = function() W.wallet = 10 end
        heal_yes(W)
        eq("HT4 the game refuses the purchase", paid(W) .. "/" .. last_log(), "/Not enough money to heal the crew.")
        eq("HT4 the clinic's list left empty", #W.pending, 0)
        eq("HT4 still hurt", #W.captain.CharacterHealth._wounds, 1)
    end)

    run_test("HT5 double confirm pays once (CLICK_LOCK), also when one treatment leaves wounds behind; those can be paid "
        .. "for after the lock", function()
        local W = heal_world()
        W.hurt(W.captain, { { 100, left = 40, }, })
        open_menu(W)
        pick_heal(W)
        W.view.outpost.yes.button.OnClicked()
        -- A second direct confirm in the same tick is blocked by CLICK_LOCK.
        Quartermaster.heal_tab.confirm({ offered = 100, })
        qm_frame(W.env)
        eq("HT5 in one frame", paid(W), "100")
        step(W, 0.3)
        eq("HT5 dimmed during lock shows reason, not offer", line(W), "[2] HEAL CREW | one moment | DIM")
        local q_lock, why_lock = Quartermaster.heal_tab.ask()
        eq("HT5 ask during lock gives same reason", tostring(q_lock) .. "/" .. tostring(why_lock), "nil/one moment")
        pick_heal(W)
        eq("HT5 within the lock: nothing paid, logs reason", paid(W) .. "/" .. last_log(), "100/HEAL CREW: one moment.")
        step(W, 0.8)
        eq("HT5 after lock", line(W), "[2] HEAL CREW | 1 hurt, 40 mk | GREEN")
        heal_yes(W)
        eq("HT5 the rest", paid(W), "100,40")
        eq("HT5 healed", #W.captain.CharacterHealth._wounds, 0)
    end)

    run_test("HT6 the price changes between question and Yes: a higher one is not paid but shown, a lower one is what is "
        .. "paid", function()
        local W = heal_world()
        W.hurt(W.captain, { { 100, }, })
        open_menu(W)
        pick_heal(W)
        W.hurt(W.captain, { { 100, }, { 25, }, })
        W.view.outpost.yes.button.OnClicked()
        qm_frame(W.env)
        eq("HT6 up: not paid", paid(W), "")
        eq("HT6 up: logged", last_log(), "The price went up, so nobody was healed.")
        step(W, 1.1)
        eq("HT6 the new price", line(W), "[2] HEAL CREW | 1 hurt, 125 mk | GREEN")
        pick_heal(W)
        W.hurt(W.captain, { { 60, }, })
        W.view.outpost.yes.button.OnClicked()
        qm_frame(W.env)
        eq("HT6 down: the lower price", paid(W) .. "/" .. last_log(), "60/Healed 1 crew for 60 mk.")
        -- Quote refreshed while question is still open: prompt updates to 125; mouse down on 100 before the rise
        -- still caps the click at 100, not paying the higher 125.
        W.hurt(W.captain, { { 100, }, })
        step(W, 1.1)
        pick_heal(W)
        W.view.outpost.yes.button.OnButtonDown()
        W.hurt(W.captain, { { 125, }, })
        step(W)
        eq("HT6 quote moved on to 125", line(W), "[2] HEAL CREW | 1 hurt, 125 mk | GREEN")
        eq("HT6 prompt updated to 125", W.view.outpost.prompt.text, "HEAL 1 CREW FOR 125 mk?")
        W.view.outpost.yes.button.OnClicked()
        qm_frame(W.env)
        eq("HT6 mouse down at 100: not paid", paid(W) .. "/" .. last_log(),
            "60/The price went up, so nobody was healed.")
        -- Invalid/nil offer: nothing paid.
        Quartermaster.heal_tab.confirm(nil)
        Quartermaster.heal_tab.confirm({})
        eq("HT6 invalid offer: nothing", paid(W), "60")
        -- The clinic's own total above the price asked, whatever the reason: not paid either.
        W.hurt(W.captain, { { 100, }, })
        step(W, 1.1)
        local real = W.clinic.GetTotalCost
        W.clinic.GetTotalCost = function() return real() + 1 end
        heal_yes(W)
        eq("HT6 the clinic's total higher", paid(W) .. "/" .. #W.pending .. "/" .. last_log(),
            "60/0/The price went up, so nobody was healed.")
        W.clinic.GetTotalCost = real
        -- Up and past the money: the money is what is said.
        step(W, 1.1)
        pick_heal(W)
        W.hurt(W.captain, { { 5000, }, })
        W.view.outpost.yes.button.OnClicked()
        qm_frame(W.env)
        eq("HT6 up past the money", paid(W) .. "/" .. last_log(), "60/Not enough money to heal the crew.")
    end)

    run_test("HT7 the clinic's list: a pick made at the doctor is left alone while the menu is shown, and one for wounds "
        .. "healed since is not paid for", function()
        local W = heal_world()
        W.pending = { { CharacterInfoID = 2, Afflictions = { { Price = 500, }, }, }, }
        W.hurt(W.captain, { { 100, }, })
        open_menu(W)
        step(W)
        eq("HT7 left alone", #W.pending .. "/" .. #W.updates, "1/0")
        eq("HT7 not in the price", line(W), "[2] HEAL CREW | 1 hurt, 100 mk | GREEN")
        -- A confirm that heals nobody leaves it alone too: the price up, the money short, nobody hurt.
        pick_heal(W)
        W.hurt(W.captain, { { 101, }, })
        W.view.outpost.yes.button.OnClicked()
        qm_frame(W.env)
        eq("HT7 the price up: left alone", paid(W) .. "/" .. #W.pending, "/1")
        step(W, 1.1)
        pick_heal(W)
        W.wallet = 100
        W.view.outpost.yes.button.OnClicked()
        qm_frame(W.env)
        eq("HT7 the money short: left alone", paid(W) .. "/" .. #W.pending, "/1")
        W.wallet = 1000
        step(W, 1.1)
        pick_heal(W)
        W.hurt(W.captain, {})
        W.view.outpost.yes.button.OnClicked()
        qm_frame(W.env)
        eq("HT7 nobody hurt: left alone", paid(W) .. "/" .. #W.pending .. "/" .. #W.updates, "/1/0")
        W.hurt(W.captain, { { 100, }, })
        step(W, 1.1)
        heal_yes(W)
        eq("HT7 not paid for", paid(W) .. "/" .. W.wallet, "100/900")
        eq("HT7 the list empty", #W.pending, 0)
    end)

    run_test("HT8 the doctor refuses (the outpost fights the crew) or is busy: nothing paid, and logged", function()
        local W = heal_world()
        W.hurt(W.captain, { { 100, }, })
        open_menu(W)
        pick_heal(W)
        W.fighting = true
        W.pending = { { CharacterInfoID = 2, Afflictions = { { Price = 500, }, }, }, }
        W.view.outpost.yes.button.OnClicked()
        qm_frame(W.env)
        eq("HT8 refused: nothing paid, the picks at the doctor kept", paid(W) .. "/" .. #W.pending, "/1")
        eq("HT8 refused: the game's words", last_log(),
            "Due to an ongoing incident at the outpost the medics are currently too busy to help your crew.")
        step(W, 1.1)
        eq("HT8 refused: dimmed line", line(W), "[2] HEAL CREW | ongoing incident | DIM")
        W.fighting = false
        step(W)
        eq("HT8 the fight over", line(W), "[2] HEAL CREW | 1 hurt, 100 mk | GREEN")
        W.answer_refused = true
        heal_yes(W)
        eq("HT8 refused by the clinic alone: nothing paid, the list empty", paid(W) .. "/" .. #W.pending, "/0")
        check("HT8 refused by the clinic alone: logged", last_log():find("ongoing incident", 1, true) ~= nil)
        W.answer_refused = nil
        -- Busy: dimmed with reason.
        W.doctor.ShouldShowCustomInteractText = false
        step(W, 1.1)
        eq("HT8 busy: dimmed", line(W), "[2] HEAL CREW | doctor is busy | DIM")
        -- Knocked out, which also stops AllowCustomInteract: busy, not hostile.
        W.doctor.AllowCustomInteract, W.doctor.Stun = false, 5
        step(W)
        eq("HT8 stunned: busy", Quartermaster.heal_tab.get_heal().status, "busy")
        W.doctor.Stun, W.doctor.IsIncapacitated = 0, true
        step(W)
        eq("HT8 unconscious: busy", Quartermaster.heal_tab.get_heal().status, "busy")
        W.doctor.IsIncapacitated, W.doctor.AllowCustomInteract, W.doctor.ShouldShowCustomInteractText = false, true, true
        step(W)
        eq("HT8 free again", line(W), "[2] HEAL CREW | 1 hurt, 100 mk | GREEN")
        -- Busy, then gone, between the question and Yes.
        pick_heal(W)
        W.doctor.ShouldShowCustomInteractText = false
        W.view.outpost.yes.button.OnClicked()
        qm_frame(W.env)
        eq("HT8 busy at Yes", paid(W) .. "/" .. last_log(), "/The doctor cannot see anyone right now.")
        W.doctor.ShouldShowCustomInteractText = true
        step(W, 1.1)
        eq("HT8 free once more", line(W), "[2] HEAL CREW | 1 hurt, 100 mk | GREEN")
        pick_heal(W)
        W.doctor.IsDead = true
        W.view.outpost.yes.button.OnClicked()
        qm_frame(W.env)
        eq("HT8 dead at Yes", paid(W) .. "/" .. last_log(), "/This outpost has no doctor to heal your crew.")
        step(W)
        eq("HT8 dead: dimmed", line(W), "[2] HEAL CREW | no doctor | DIM")
        -- A second doctor who is free counts.
        Character.CharacterList[#Character.CharacterList + 1] = { ID = 51, CampaignInteractionType = MEDICAL,
            ShouldShowCustomInteractText = true, }
        step(W)
        eq("HT8 a second doctor", line(W), "[2] HEAL CREW | 1 hurt, 100 mk | GREEN")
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

    run_test("HT9 undocked, multiplayer or switched off between the question and Yes: nothing paid", function()
        local W, env = heal_world()
        W.hurt(W.captain, { { 100, }, })
        open_menu(W)
        pick_heal(W)
        W.undock(Submarine.MainSub, W.outpost)
        W.view.outpost.yes.button.OnClicked()
        qm_frame(env)
        eq("HT9 undocked", paid(W), "")
        W.dock(Submarine.MainSub, W.outpost)
        step(W, 1.1)
        pick_heal(W)
        Game.IsMultiplayer = true
        W.view.outpost.yes.button.OnClicked()
        qm_frame(env)
        eq("HT9 multiplayer", paid(W) .. "/" .. last_log(),
            "/Healing from the window works only in single player. Visit the doctor.")
        Game.IsMultiplayer = false
        step(W, 1.1)
        eq("HT9 live again", line(W), "[2] HEAL CREW | 1 hurt, 100 mk | GREEN")
        pick_heal(W)
        env.settings.HealTab.Value = false
        W.view.outpost.yes.button.OnClicked()
        qm_frame(env)
        eq("HT9 switched off", paid(W), "")
        qm_frame(env)
        eq("HT9 switched off: hidden from menu", line(W), "none")
    end)

    run_test("HT10 the clinic raises: a price that cannot be read is dimmed, logged once and tried again; a treatment that "
        .. "raises once paid turns Heal off for the load, so it is never charged again", function()
        local W, env = heal_world()
        W.hurt(W.captain, { { 100, }, })
        W.fail = "quote"
        open_menu(W)
        step(W)
        eq("HT10 the price unread", line(W), "[2] HEAL CREW | could not read price | DIM")
        eq("HT10 logged once", h.qm_count_logs(env, "Heal.quote", "simulated quote failure"), 1)
        W.fail = nil
        step(W)
        eq("HT10 read again", line(W), "[2] HEAL CREW | 1 hurt, 100 mk | GREEN")
        -- The price unreadable at Yes: logged, nothing paid, still on.
        pick_heal(W)
        W.fail = "quote"
        W.view.outpost.yes.button.OnClicked()
        qm_frame(env)
        eq("HT10 unread at Yes", paid(W) .. "/" .. last_log(), "/Could not read the price. See the console (F3).")
        W.fail = nil
        step(W, 1.1)
        eq("HT10 unread at Yes: still on", line(W), "[2] HEAL CREW | 1 hurt, 100 mk | GREEN")
        W.fail = "heal"
        heal_yes(W)
        eq("HT10 the heal raised", last_log(), "The healing went wrong, and your money may have been taken. See the console (F3).")
        eq("HT10 logged once", h.qm_count_logs(env, "Heal.treat", "simulated heal failure"), 1)
        eq("HT10 paid once, the list empty", paid(W) .. "/" .. #W.pending, "100/0")
        W.fail = nil
        step(W, 2)
        Quartermaster.heal_tab.confirm({ offered = 100, })
        eq("HT10 not again", paid(W), "100")
        eq("HT10 off for the load", seen(W),
            "greyed/Healing from the window is not available. See the console (F3)./not available")

        -- Raising before anything is paid, and an update of the doctor's window that raises after it.
        local A = heal_world()
        A.hurt(A.captain, { { 100, }, })
        open_menu(A)
        A.fail = "add"
        heal_yes(A)
        eq("HT10 the add raised", paid(A) .. "/" .. #A.pending .. "/" .. last_log(),
            "/0/The healing went wrong, and your money may have been taken. See the console (F3).")
        local U = heal_world()
        U.hurt(U.captain, { { 100, }, })
        open_menu(U)
        local paid_yet = U.clinic.OnUpdate
        U.clinic.OnUpdate = function()
            if #U.pending == 0 then error("simulated update failure", 0) end
            paid_yet()
        end
        heal_yes(U)
        eq("HT10 the update raised: healed all the same", paid(U) .. "/" .. last_log(), "100/Healed 1 crew for 100 mk.")
        eq("HT10 the update raised: logged", h.qm_count_logs(U.env, "Heal.refresh", "simulated update failure"), 1)
        -- An answer the game does not have today: what it did is unknown, so Heal goes off too.
        local K = heal_world()
        K.hurt(K.captain, { { 100, }, })
        open_menu(K)
        K.answer = K.env.enums["Barotrauma.MedicalClinic+HealRequestResult"].Unknown
        heal_yes(K)
        step(K)
        eq("HT10 an unknown answer: logged and off", last_log() .. "/" .. K.view.tab_seen.heal.state,
            "The healing went wrong, and your money may have been taken. See the console (F3)./greyed")
        -- The window turned Heal off (its state raised): confirm does nothing.
        local B = heal_world()
        B.hurt(B.captain, { { 100, }, })
        open_menu(B)
        local list = Character.CharacterList
        Character.CharacterList = { setmetatable({}, { __index = function() error("simulated state failure", 0) end, }), }
        step(B)
        Character.CharacterList = list
        eq("HT10 the state raised: broken", Quartermaster.tablet.is_tab_broken("heal"), true)
        Quartermaster.heal_tab.confirm({ offered = 100, })
        eq("HT10 the state raised: nothing paid", paid(B), "")
        -- A game that tells nobody (OnUpdate is nil while nothing listens).
        local Q = heal_world()
        Q.hurt(Q.captain, { { 0, }, })
        open_menu(Q)
        eq("HT10 a free treatment", line(Q), "[2] HEAL CREW | 1 hurt, 0 mk | GREEN")
        getmetatable(Q.clinic).__index = (function(real)
            return function(t, key)
                if key == "OnUpdate" then return nil end
                return real(t, key)
            end
        end)(getmetatable(Q.clinic).__index)
        Q.clinic.OnUpdate = nil
        heal_yes(Q)
        eq("HT10 nobody listening: healed, no error", last_log() .. "/" .. h.qm_count_logs(Q.env, "Heal."),
            "Healed 1 crew for 0 mk./0")
    end)

    run_test("HT11 a game whose clinic changed: Heal greyed with why, said once, the other tabs working", function()
        local W, env = heal_world({ missing = "HealAllPending", })
        open_menu(W)
        eq("HT11 greyed", seen(W),
            "greyed/Healing from the window is not available. See the console (F3)./not available")
        eq("HT11 said once", h.qm_count_logs(env, "Heal setup", "HealAllPending"), 1)
        W.view.outpost.cmd.sell.button.OnClicked()
        qm_frame(env)
        eq("HT11 Sell works", W.view.tab, "sell")
        local E = heal_world({ no_success = true, })
        open_menu(E)
        eq("HT11 an answer renamed: greyed", E.view.tab_seen.heal.state, "greyed")
        eq("HT11 an answer renamed: said once", h.qm_count_logs(E.env, "Heal setup", "an enum has changed"), 1)
    end)

    run_test("HT12 leaving the Outpost menu stops reading the price; the round's end forgets the log and any lock", function()
        local W, env = heal_world()
        W.hurt(W.captain, { { 100, }, })
        open_menu(W)
        heal_yes(W)
        step(W, 5)
        check("HT12 logged", last_log():find("Healed 1 crew for 100 mk.", 1, true) ~= nil)
        W.view.tab_buttons.manifest.OnClicked()
        qm_frame(env)
        eq("HT12 the price is not read off the menu", Quartermaster.heal_tab.get_heal().quote, nil)
        Quartermaster.tablet.round_end()
        eq("HT12 the round's end", Quartermaster.heal_tab.get_heal().status .. "/" .. log_count(), "away/0")
        -- A heal just before the round's end does not lock the next round's.
        W.hurt(W.captain, { { 100, }, })
        open_menu(W)
        heal_yes(W)
        Quartermaster.tablet.round_end()
        W.hurt(W.captain, { { 100, }, })
        W.env.now = W.env.now + 0.1
        open_menu(W)
        eq("HT12 no lock left", line(W), "[2] HEAL CREW | 1 hurt, 100 mk | GREEN")
        eq("HT12 no log left", log_count(), 0)
    end)

    run_test("HT13 English.xml has Heal's texts as the code says them when the file has none", function()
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
        eq("HT13 every text read", n, 31)
    end)
end
