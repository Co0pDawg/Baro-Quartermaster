-- Quartermaster Heal action: a menu_only tab module of the window (tablet.lua's tab contract) that heals the whole
-- crew at the docked outpost's doctor from the Outpost menu (outpost_menu.lua) through a Y/N prompt. The game's own
-- clinic does the work (CampaignMode.MedicalClinic, MedicalClinic.cs): it says who it heals (GetCrewCharacters), what
-- of and for how much (GetAllAfflictions: its treatable afflictions, the location's reputation discount), fills its
-- list as its "Treat everyone" button does (AddEverythingToPending), and takes the money and heals (HealAllPending:
-- refused while the outpost fights the crew, else CampaignMode.TryPurchase, then each affliction reduced). Nothing here
-- sets a price, takes money or touches an affliction.
--
-- Hidden only while HealTab is off; greyed with a short note while undocked, with no living doctor, a hostile or busy
-- doctor, in multiplayer, when nobody is hurt, short of money, during an ongoing incident, or after an error for the
-- load. Live otherwise: menu_read reads the quote every QUOTE_INTERVAL while the Outpost menu shows, ask() puts the
-- quoted price in the offer, and confirm(offer) pays no more than that price (treat()'s checks).
--
-- Multiplayer is off on purpose. The clinic's requests to the server (TreatAllButtonAction, HealAllButtonAction) need
-- C# callbacks LuaCs cannot make from a Lua function (Action<CallbackOnlyRequest>, Action<HealRequest>), the server
-- heals and charges whatever its one list, shared by every player, holds when the request arrives, so the price shown
-- could not be held to, and it checks neither the distance to the doctor nor the server's remote-interaction rule.
--
-- Loaded by Lua/Autorun/init.lua from the module list (modules.lua). Client-side only.
-- luacheck: read globals Quartermaster LuaUserData Character Game

local SBQ = Quartermaster
local shared = SBQ.shared
local iter_clr = shared.iter_clr

local M = {}

M.id = "heal"
M.name = "Heal"
M.menu_order = 3
M.menu_only = true
M.HEAL_SETTING = "HealTab"
-- Seconds between looks at the outpost and its doctor (state, while a window is open) and between reads of what the
-- crew's healing costs (menu_read, while the Outpost menu is shown).
M.STATUS_INTERVAL = 0.5
M.QUOTE_INTERVAL = 0.2 -- short: bleeding raises the price, and Yes on a higher one is refused
-- Seconds after a treatment in which another cannot run. One treatment can leave wounds behind (the game spreads an
-- affliction's largest strength over every limb that has it, CharacterHealth.ReduceMatchingAfflictions), which a
-- double trigger would pay for again.
M.CLICK_LOCK = 1.0

M.CLINIC_CLASS = "Barotrauma.MedicalClinic"
-- The clinic's private methods used here.
M.CLINIC_METHODS = { "GetAllAfflictions", "ClearPendingHeals", "AddEverythingToPending", "HealAllPending",
    "IsOutpostInCombat", }
M.TYPES = { "Barotrauma.CharacterInfo", "Barotrauma.CharacterHealth", "Barotrauma.MedicalClinic+NetAffliction",
    "Barotrauma.MedicalClinic+NetCrewMember", }

local NO_DEFAULTS = {}
local win, ui, outpost = nil, nil, nil
local switches = {}
local frame_on = false
local Level, InteractionType, HealResult = nil, nil, nil
local available = false -- the types and the clinic's methods were reached, and no treatment has raised
local texts_cache = nil
local status, clinic, checked = "away", nil, nil -- find_status's answer, and when it was asked
local quote, quoted = nil, nil -- the last read of the price ({ total, hurt, balance, fighting }, or { failed = true }), and when
local locked_until = nil
local note_texts, note_hurt, note_total, note_short, note_str = nil, nil, nil, nil, nil

local function text(tag, fallback)
    return shared.text(win.try, tag, fallback)
end

local function get_texts()
    if texts_cache == nil then
        texts_cache = {
            tab_heal = text("quartermaster.tabheal", "Heal"),
            menu_heal = text("quartermaster.menuheal", "HEAL CREW"),
            tip = {
                ok = text("quartermaster.healtab", "Have this outpost's doctor heal the whole crew from here."),
                away = text("quartermaster.healaway", "Healing works only while docked at an outpost."),
                unavailable = text("quartermaster.healunavailable",
                    "Healing from the window is not available. See the console (F3)."),
                multiplayer = text("quartermaster.healmultiplayer",
                    "Healing from the window works only in single player. Visit the doctor."),
                nodoctor = text("quartermaster.healnodoctor", "This outpost has no doctor to heal your crew."),
                hostile = text("quartermaster.healhostile",
                    "This outpost is hostile, so its doctor will not heal your crew."),
            },
            note = {
                away = text("quartermaster.healnoteaway", "not docked"),
                unavailable = text("quartermaster.healnoteunavailable", "not available"),
                multiplayer = text("quartermaster.healnotemultiplayer", "single player only"),
                nodoctor = text("quartermaster.healnotenodoctor", "no doctor"),
                hostile = text("quartermaster.healnotehostile", "outpost is hostile"),
                busy = text("quartermaster.healnotebusy", "doctor is busy"),
                reading = text("quartermaster.healnotereading", "asking the doctor..."),
                read_failed = text("quartermaster.healnotereadfailed", "could not read price"),
                healthy = text("quartermaster.healnotehealthy", "nobody is hurt"),
                fighting = text("quartermaster.healnotefighting", "ongoing incident"),
                locked = text("quartermaster.healnotelocked", "one moment"),
                short = text("quartermaster.healnoteshort", "[count] hurt, [money]: not enough"),
                offer = text("quartermaster.healnoteoffer", "[count] hurt, [money]"),
            },
            busy = text("quartermaster.healbusy", "The doctor cannot see anyone right now."),
            reading = text("quartermaster.healreading", "Asking the doctor..."),
            read_failed = text("quartermaster.healreadfailed", "Could not read the price. See the console (F3)."),
            healthy = text("quartermaster.healhealthy", "Nobody in the crew needs healing."),
            short = text("quartermaster.healshort", "Not enough money to heal the crew."),
            question = text("quartermaster.healquestion", "HEAL [count] CREW FOR [money]?"),
            cancelled = text("quartermaster.healcancelled", "Nobody was healed."),
            done = text("quartermaster.healdone", "Healed [count] crew for [money]."),
            changed = text("quartermaster.healchanged", "The price went up, so nobody was healed."),
            failed = text("quartermaster.healfailed",
                "The healing went wrong, and your money may have been taken. See the console (F3)."),
            -- The game's own words for its refusal (MedicalClinicUI.cs).
            refused = text("medicalclinic.healrefused",
                "Due to an ongoing incident at the outpost the medics are currently too busy to help your crew."),
        }
    end
    return texts_cache
end

-- The game's clinic ------------------------------------------------------------------------------------------------

-- Whether the outpost's doctor would open the clinic now: "ok"; "busy" (unconscious, stunned, fighting, fleeing or
-- fixing); "hostile" (the outpost's faction is); "nodoctor". A doctor is whoever has the clinic as its interaction,
-- whatever the NPC. Character.ShouldShowCustomInteractText holds the game's own two tests for it (Character.cs:835-838;
-- NPCInteract, CampaignMode.cs:1352-1355), without the distance.
local function find_doctor()
    local found = "nodoctor"
    for c in iter_clr(Character.CharacterList) do
        if c ~= nil and c.CampaignInteractionType == InteractionType.MedicalClinic and c.Removed ~= true
            and c.IsDead ~= true then
            if c.ShouldShowCustomInteractText == true then return "ok" end
            if c.AllowCustomInteract == true or c.IsIncapacitated == true or (c.Stun or 0) > 0 then
                found = "busy"
            elseif found == "nodoctor" then
                found = "hostile"
            end
        end
    end
    return found
end

-- Where healing stands: "away" (no campaign, or not docked at an outpost), "multiplayer", else find_doctor's answer
-- and, for "ok", the campaign's clinic.
local function find_status()
    local campaign = outpost.campaign()
    if campaign == nil or Level.IsLoadedOutpost ~= true or not outpost.docked_to_outpost() then return "away" end
    if Game.IsMultiplayer == true then return "multiplayer" end
    local doctor = find_doctor()
    if doctor ~= "ok" then return doctor end
    return "ok", campaign.MedicalClinic
end

-- What the doctor would charge to heal everyone now: { total, hurt (how many crew), balance, fighting (the outpost
-- fights the crew, which the clinic refuses to heal) }. Read only: the clinic's list, which the doctor's own window
-- shows, is left alone.
local function read_quote(c)
    local total, hurt = 0, 0
    for info in iter_clr(c.GetCrewCharacters()) do
        local character = info ~= nil and info.Character or nil
        local health = character ~= nil and character.CharacterHealth or nil
        if health ~= nil then
            local n = 0
            for affliction in iter_clr(c.GetAllAfflictions(health)) do
                total = total + affliction.Price
                n = n + 1
            end
            if n > 0 then hurt = hurt + 1 end
        end
    end
    return { total = total, hurt = hurt, balance = c.GetBalance(), fighting = c.IsOutpostInCombat(), }
end

-- Heals everyone for at most offered, the price the player saw. The doctor, the price, the money and the game's reason
-- to refuse are read again first, so a click they stop leaves the clinic's list (the picks made at the doctor) alone;
-- then the list is filled, checked and paid within this one call, so nothing can change in between. It is emptied
-- first: a pick left in it for wounds healed since would be charged too (AddEverythingToPending replaces only crew who
-- are hurt now). Returns what happened ("done", "changed", "short", "healthy", "refused", "read_failed", or a
-- find_status answer) and, for "done", how many were healed and for how much. Raises when the clinic does once its
-- list is touched, which is left empty.
local function treat(offered)
    local state, c = find_status()
    if state ~= "ok" then return state end
    local now = win.try("Heal.quote", function() return read_quote(c) end)
    if now == nil then return "read_failed" end
    if now.hurt == 0 then return "healthy" end
    if now.fighting then return "refused" end
    if now.balance < now.total then return "short" end
    if now.total > offered then return "changed" end
    local outcome
    local count, total = 0, 0
    local ok, err = pcall(function()
        c.ClearPendingHeals()
        c.AddEverythingToPending()
        for _ in iter_clr(c.PendingHeals) do count = count + 1 end
        total = c.GetTotalCost()
        if total > offered then
            outcome = "changed"
            return
        end
        local result = c.HealAllPending()
        if result == HealResult.Success then
            outcome = "done"
        elseif result == HealResult.InsufficientFunds then
            outcome = "short"
        elseif result == HealResult.Refused then
            outcome = "refused"
        else
            error("HealAllPending answered " .. tostring(result), 0)
        end
    end)
    -- Whatever happened, nothing stays in the list to be paid for later, and the doctor's window is told: the game's
    -- own button does so once the list is empty (MedicalClinic.HealAllButtonAction).
    local ok_clear, err_clear = pcall(function()
        c.ClearPendingHeals()
        local on_update = c.OnUpdate
        if on_update ~= nil then on_update() end
    end)
    if not ok_clear then win.log_error_once("Heal.refresh", err_clear) end
    if not ok then error(err, 0) end
    return outcome, count, total
end

-- The action ----------------------------------------------------------------------------------------------------------

local function is_locked(now)
    return locked_until ~= nil and now < locked_until
end

local function format_quote_note(texts, q, is_short)
    if note_texts == texts and note_hurt == q.hurt and note_total == q.total and note_short == is_short then
        return note_str
    end
    local tmpl = is_short and texts.note.short or texts.note.offer
    note_str = ui.fill(tmpl, q.hurt, ui.format_money(q.total))
    note_texts, note_hurt, note_total, note_short = texts, q.hurt, q.total, is_short
    return note_str
end

local function read_current_quote()
    return read_quote(clinic)
end

-- Confirmed with offered, the price in the question. A treatment that raises may already have been paid for, so it
-- turns Heal off for this load rather than offer to charge again. Returns log_line, warn.
local function heal_click(offered)
    local now = shared.get_time()
    if is_locked(now) or not available or win.is_tab_broken(M.id)
        or not win.read_switch(switches, NO_DEFAULTS, M.HEAL_SETTING) then
        return nil, false
    end
    locked_until = now + M.CLICK_LOCK
    quote, quoted, checked = nil, nil, nil
    local texts = get_texts()
    local ok, outcome, count, total = pcall(treat, offered)
    if not ok then
        win.log_error_once("Heal.treat (Heal is now off until cl_reloadlua)", outcome)
        available = false
        return texts.failed, true
    elseif outcome == "done" then
        return ui.fill(texts.done, count, ui.format_money(total)), false
    elseif outcome == "away" then
        return texts.tip.away, true
    else
        return texts[outcome] or texts.tip[outcome], true
    end
end

function M.label()
    return get_texts().tab_heal
end

function M.menu_label()
    return get_texts().menu_heal
end

function M.unavailable()
    return get_texts().tip.unavailable
end

function M.on_open()
    texts_cache = nil
    checked, quote, quoted = nil, nil, nil
end

function M.tick(any_open)
    if not any_open then quote, quoted = nil, nil end
end

function M.round_end()
    status, clinic, checked = "away", nil, nil
    quote, quoted, locked_until = nil, nil, nil
end

function M.is_on()
    return win.read_switch(switches, NO_DEFAULTS, M.HEAL_SETTING) == true
end

function M.state(now)
    frame_on = M.is_on()
    if not frame_on then
        status, clinic, checked = "away", nil, nil
        quote, quoted = nil, nil
        return "hidden", ""
    end
    local texts = get_texts()
    if not available then return "greyed", texts.tip.unavailable, texts.note.unavailable end
    -- Undocking drops "ok" on the very next frame rather than waiting for STATUS_INTERVAL.
    if status == "ok" and (Level.IsLoadedOutpost ~= true or not outpost.docked_to_outpost()) then
        checked = nil
    end
    if checked == nil or now - checked >= M.STATUS_INTERVAL then
        checked = now
        status, clinic = find_status()
    end
    if status ~= "ok" then
        quote, quoted = nil, nil
        if status == "busy" then return "greyed", texts.busy, texts.note.busy end
        return "greyed", texts.tip[status] or texts.tip.unavailable, texts.note[status] or texts.note.unavailable
    end
    if quote == nil then return "greyed", texts.reading, texts.note.reading end
    if quote.failed then return "greyed", texts.read_failed, texts.note.read_failed end
    if quote.hurt == 0 then return "greyed", texts.healthy, texts.note.healthy end
    if quote.fighting then return "greyed", texts.refused, texts.note.fighting end
    if quote.balance < quote.total then return "greyed", texts.short, format_quote_note(texts, quote, true) end
    if is_locked(now) then return "greyed", texts.tip.ok, texts.note.locked end
    return "ok", texts.tip.ok, format_quote_note(texts, quote, false)
end

-- The price, read again every QUOTE_INTERVAL while the Outpost menu is shown. A read that raises is logged once and
-- tried again.
function M.menu_read(now, shown)
    if not shown or clinic == nil then
        quote, quoted = nil, nil
        return
    end
    if quoted ~= nil and now - quoted < M.QUOTE_INTERVAL then return end
    quoted = now
    quote = win.try("Heal.quote", read_current_quote) or { failed = true, }
end

-- Returns the question text, an opaque offer holding the quoted price, and the No log line; or nil and a reason.
function M.ask()
    local texts = get_texts()
    if not available or win.is_tab_broken(M.id) or not win.read_switch(switches, NO_DEFAULTS, M.HEAL_SETTING) then
        return nil, texts.note.unavailable
    end
    if is_locked(shared.get_time()) then return nil, texts.note.locked end
    if status ~= "ok" then
        return nil, texts.note[status] or texts.note.unavailable
    end
    if quote == nil then return nil, texts.note.reading end
    if quote.failed then return nil, texts.note.read_failed end
    if quote.hurt == 0 then return nil, texts.note.healthy end
    if quote.fighting then return nil, texts.note.fighting end
    if quote.balance < quote.total then return nil, format_quote_note(texts, quote, true) end
    local offered = quote.total
    return ui.fill(texts.question, quote.hurt, ui.format_money(offered)), { offered = offered, hurt = quote.hurt, },
        texts.cancelled
end

-- Called while Heal's question is open with its current offer (zero allocations while unchanged).
-- Returns nil (unchanged), false (no longer ready: answer No), or (question_text, new_offer, cancel_text).
function M.refresh_ask(offer)
    if not available or not frame_on or win.is_tab_broken(M.id)
        or (locked_until ~= nil and is_locked(shared.get_time())) or status ~= "ok"
        or quote == nil or quote.failed or quote.hurt == 0 or quote.fighting or quote.balance < quote.total then
        return false
    end
    if type(offer) == "table" and offer.offered == quote.total and offer.hurt == quote.hurt then
        return nil
    end
    local texts = get_texts()
    local offered = quote.total
    return ui.fill(texts.question, quote.hurt, ui.format_money(offered)), { offered = offered, hurt = quote.hurt, },
        texts.cancelled
end

-- Runs the heal for at most the lower of the price in the question (offer) and the one the click was pressed on
-- (pressed, nil for a key); returns log_line, warn.
function M.confirm(offer, pressed)
    if type(offer) ~= "table" or type(offer.offered) ~= "number" then return nil, false end
    local most = offer.offered
    if type(pressed) == "table" and type(pressed.offered) == "number" then most = math.min(most, pressed.offered) end
    return heal_click(most)
end

-- The Heal module's state for tests and the console.
function M.get_heal()
    return { status = status, quote = quote, available = available, }
end

-- window: the window's module (tablet.lua). What the clinic needs not being there greys the line, said once.
function M.install(window)
    win, ui = window, window.ui
    texts_cache = nil
    frame_on = false
    note_texts, note_hurt, note_total, note_short, note_str = nil, nil, nil, nil, nil
    M.round_end()
    switches = win.find_switches({ M.HEAL_SETTING, }, NO_DEFAULTS)
    available = win.try("Heal setup (Heal is off)", function()
        outpost = dofile(SBQ.Path .. "/Lua/outpost.lua")
        outpost.install()
        for _, name in ipairs(M.TYPES) do LuaUserData.RegisterType(name) end
        local desc = LuaUserData.RegisterType(M.CLINIC_CLASS)
        for _, method in ipairs(M.CLINIC_METHODS) do LuaUserData.MakeMethodAccessible(desc, method) end
        Level = LuaUserData.CreateStatic("Barotrauma.Level")
        InteractionType = LuaUserData.CreateEnumTable("Barotrauma.CampaignMode+InteractionType")
        HealResult = LuaUserData.CreateEnumTable("Barotrauma.MedicalClinic+HealRequestResult")
        if InteractionType.MedicalClinic == nil or HealResult.Success == nil then error("an enum has changed", 0) end
        return true
    end) == true
    return win.add_tab(M)
end

return M
