-- Quartermaster Heal tab: a tab module of the window (tablet.lua's tab contract) that heals the whole crew at the docked
-- outpost's doctor without walking there: one button with the total price. The game's own clinic does the work
-- (CampaignMode.MedicalClinic, MedicalClinic.cs): it says who it heals (GetCrewCharacters), what of and for how much
-- (GetAllAfflictions: its treatable afflictions, the location's reputation discount), fills its list as its "Treat
-- everyone" button does (AddEverythingToPending), and takes the money and heals (HealAllPending: refused while the
-- outpost fights the crew, else CampaignMode.TryPurchase, then each affliction reduced). Nothing here sets a price, takes
-- money or touches an affliction.
--
-- Shown only at an outpost: hidden while HealTab is off or the crew's sub is not docked at one; greyed with why with no
-- living doctor there, a hostile one, or in multiplayer (and anywhere once it is off for the load). Live otherwise; what
-- stops the healing then (nobody hurt, too little money, a doctor who is busy) is said on the panel.
--
-- Multiplayer is off on purpose. The clinic's requests to the server (TreatAllButtonAction, HealAllButtonAction) need C#
-- callbacks LuaCs cannot make from a Lua function (Action<CallbackOnlyRequest>, Action<HealRequest>), the server heals and
-- charges whatever its one list, shared by every player, holds when the request arrives, so the price shown could not be
-- held to, and it checks neither the distance to the doctor nor the server's remote-interaction rule.
--
-- Loaded by Lua/Autorun/init.lua from the module list (modules.lua). Client-side only.
-- luacheck: read globals Quartermaster GUI Vector2 LuaUserData Character Game

local SBQ = Quartermaster
local shared = SBQ.shared
local iter_clr = shared.iter_clr
local make_raw_lstring = shared.make_raw_lstring
local make_rich_string = shared.make_rich_string

local M = {}

M.id = "heal"
M.name = "Heal"
M.HEAL_SETTING = "HealTab"
-- Seconds between looks at the outpost and its doctor (state, while a window is open) and between reads of what the
-- crew's healing costs (read, while the tab is shown).
M.STATUS_INTERVAL = 0.5
M.QUOTE_INTERVAL = 0.2 -- short: bleeding raises the price, and a click on an old one is refused
-- Seconds the button does nothing after a click. One treatment can leave wounds behind (the game spreads an affliction's
-- largest strength over every limb that has it, CharacterHealth.ReduceMatchingAfflictions), which a double click would
-- pay for again.
M.CLICK_LOCK = 1.0
M.MESSAGE_COLOR = { 117, 211, 86, 255, }

M.CLINIC_CLASS = "Barotrauma.MedicalClinic"
-- The clinic's private methods used here.
M.CLINIC_METHODS = { "GetAllAfflictions", "ClearPendingHeals", "AddEverythingToPending", "HealAllPending",
    "IsOutpostInCombat", }
M.TYPES = { "Barotrauma.CharacterInfo", "Barotrauma.CharacterHealth", "Barotrauma.MedicalClinic+NetAffliction",
    "Barotrauma.MedicalClinic+NetCrewMember", }

local win, ui, outpost = nil, nil, nil
local switches = {}
local Level, InteractionType, HealResult = nil, nil, nil
local available = false -- the types and the clinic's methods were reached, and no treatment has raised
local texts_cache = nil
local status, clinic, checked = "away", nil, nil -- find_status's answer, and when it was asked
local quote, quoted = nil, nil -- the last read of the price ({ total, hurt, balance, fighting }, or { failed = true }), and when
local locked_until = nil
local last_message = nil -- what the last click healed, kept on the panel until the next click or the tab is left

local function text(tag, fallback)
    return shared.text(win.try, tag, fallback)
end

local function get_texts()
    if texts_cache == nil then
        texts_cache = {
            tab_heal = text("quartermaster.tabheal", "Heal"),
            tip = {
                ok = text("quartermaster.healtab", "Have this outpost's doctor heal the whole crew from here."),
                unavailable = text("quartermaster.healunavailable",
                    "Healing from the window is not available. See the console (F3)."),
                multiplayer = text("quartermaster.healmultiplayer",
                    "Healing from the window works only in single player. Visit the doctor."),
                nodoctor = text("quartermaster.healnodoctor", "This outpost has no doctor to heal your crew."),
                hostile = text("quartermaster.healhostile", "This outpost is hostile, so its doctor will not heal your crew."),
            },
            busy = text("quartermaster.healbusy", "The doctor cannot see anyone right now."),
            reading = text("quartermaster.healreading", "Asking the doctor..."),
            read_failed = text("quartermaster.healreadfailed", "Could not read the price. See the console (F3)."),
            healthy = text("quartermaster.healhealthy", "Nobody in the crew needs healing."),
            offer = text("quartermaster.healoffer", "Crew to heal: [count]\nPrice: [money]\nYou have: [balance]"),
            short = text("quartermaster.healshort", "Not enough money to heal the crew."),
            button = text("quartermaster.healbutton", "Heal crew"),
            button_price = text("quartermaster.healbuttonprice", "Heal crew for [money]"),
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

-- Whether the outpost's doctor would open the clinic now: "ok"; "busy" (unconscious, stunned, fighting, fleeing or fixing);
-- "hostile" (the outpost's faction is); "nodoctor". A doctor is whoever has the clinic as its interaction, whatever the
-- NPC. Character.ShouldShowCustomInteractText holds the game's own two tests for it (Character.cs:835-838; NPCInteract,
-- CampaignMode.cs:1352-1355), without the distance.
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

-- Where healing stands: "away" (no campaign, or not docked at an outpost), "multiplayer", else find_doctor's answer and,
-- for "ok", the campaign's clinic.
local function find_status()
    local campaign = outpost.campaign()
    if campaign == nil or Level.IsLoadedOutpost ~= true or not outpost.docked_to_outpost() then return "away" end
    if Game.IsMultiplayer == true then return "multiplayer" end
    local doctor = find_doctor()
    if doctor ~= "ok" then return doctor end
    return "ok", campaign.MedicalClinic
end

-- What the doctor would charge to heal everyone now: { total, hurt (how many crew), balance, fighting (the outpost fights
-- the crew, which the clinic refuses to heal) }. Read only: the clinic's list, which the doctor's own window shows, is
-- left alone.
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

-- Heals everyone for at most offered, the price the player saw. The doctor, the price, the money and the game's reason to
-- refuse are read again first, so a click they stop leaves the clinic's list (the picks made at the doctor) alone; then
-- the list is filled, checked and paid within this one call, so nothing can change in between. It is emptied first: a
-- pick left in it for wounds healed since would be charged too (AddEverythingToPending replaces only crew who are hurt
-- now). Returns what happened ("done", "changed", "short", "healthy", "refused", "read_failed", or a find_status answer)
-- and, for "done", how many were healed and for how much. Raises when the clinic does once its list is touched, which is
-- left empty.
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
    -- Whatever happened, nothing stays in the list to be paid for later, and the doctor's window is told: the game's own
    -- button does so once the list is empty (MedicalClinic.HealAllButtonAction).
    local ok_clear, err_clear = pcall(function()
        c.ClearPendingHeals()
        local on_update = c.OnUpdate
        if on_update ~= nil then on_update() end
    end)
    if not ok_clear then win.log_error_once("Heal.refresh", err_clear) end
    if not ok then error(err, 0) end
    return outcome, count, total
end

-- The tab ----------------------------------------------------------------------------------------------------------

-- Says what a click did. keep: also on the panel; not why nobody was healed, which could outlive its reason (the panel
-- shows the ones that last for as long as they hold).
local function tell(message, keep)
    last_message = keep and message or nil
    ui.say(message, M.MESSAGE_COLOR)
end

local function is_locked(now)
    return locked_until ~= nil and now < locked_until
end

-- The button clicked, with offered the price it showed when it was pressed. A treatment that raises
-- may already have been paid for, so it turns the tab off for this load rather than offer to charge again.
local function heal_click(offered)
    local now = shared.get_time()
    if is_locked(now) or not available or win.is_tab_broken(M.id)
        or not win.read_switch(switches, {}, M.HEAL_SETTING) then
        return
    end
    locked_until = now + M.CLICK_LOCK
    quote, quoted, checked = nil, nil, nil
    local texts = get_texts()
    local ok, outcome, count, total = pcall(treat, offered)
    if not ok then
        win.log_error_once("Heal.treat (the tab is now off until cl_reloadlua)", outcome)
        available = false
        tell(texts.failed)
    elseif outcome == "done" then
        tell(ui.fill(texts.done, count, ui.format_money(total)), true)
    elseif outcome ~= "away" then -- away: undocked meanwhile, and the tab goes with it
        tell(texts[outcome] or texts.tip[outcome])
    end
end

function M.label()
    return get_texts().tab_heal
end

function M.unavailable()
    return get_texts().tip.unavailable
end

function M.on_open()
    texts_cache = nil
    checked, quote, quoted, last_message = nil, nil, nil, nil
end

function M.on_close()
    last_message = nil
end

function M.round_end()
    status, clinic, checked = "away", nil, nil
    quote, quoted, locked_until, last_message = nil, nil, nil, nil
end

function M.state(now)
    if not win.read_switch(switches, {}, M.HEAL_SETTING) then
        status, clinic, checked = "away", nil, nil
        return "hidden", ""
    end
    if not available then return "greyed", get_texts().tip.unavailable end
    if checked == nil or now - checked >= M.STATUS_INTERVAL then
        checked = now
        status, clinic = find_status()
    end
    if status == "away" then return "hidden", "" end
    local tips = get_texts().tip
    if status == "ok" or status == "busy" then return "ok", tips.ok end
    return "greyed", tips[status]
end

-- The price, read again every QUOTE_INTERVAL while the tab is shown. A read that raises is logged once and said on the
-- panel, and tried again.
function M.read(now, shown)
    if not shown then last_message = nil end
    if not shown or clinic == nil then
        quote, quoted = nil, nil
        return
    end
    if quoted ~= nil and now - quoted < M.QUOTE_INTERVAL then return end
    quoted = now
    quote = win.try("Heal.quote", function() return read_quote(clinic) end) or { failed = true, }
end

function M.build(view)
    local panel = GUI.LayoutGroup(GUI.RectTransform(Vector2(1.0 - win.CATEGORY_COLUMN_WIDTH, 1.0), view.body.RectTransform),
        false)
    panel.UserData = "qm_heal_panel"
    panel.Stretch = true
    panel.Visible = false
    panel.IgnoreLayoutGroups = true
    local block = GUI.TextBlock(GUI.RectTransform(Vector2(1.0, 0.92), panel.RectTransform), make_rich_string("", false), nil,
        GUI.Style.Font, GUI.Alignment.Center, true)
    block.CanBeFocused = false
    block.UserData = "qm_heal_text"
    local hv = { panel = panel, block = block, offered = nil, }
    hv.button = ui.footer_button(ui.footer(panel.RectTransform, "qm_heal_footer"), 1.0, get_texts().button, "qm_heal_button",
        "Heal.click", function()
            local offered = hv.pressed
            hv.pressed = nil
            if offered ~= nil then heal_click(math.min(offered, hv.offered or offered)) end
        end, win.try)
    -- The game clicks on release (GUIButton.cs:270-304), and the label's price can change while the button is held: the
    -- price agreed to is the one shown at the press (or a lower one shown since).
    hv.button.OnButtonDown = function()
        hv.pressed = hv.offered
        return true
    end
    -- Its label changes, and one set after the button is built would be drawn in capitals (buy_tab.lua, Suggest's).
    win.try("Heal.button label", function()
        hv.button.ForceUpperCase = LuaUserData.CreateEnumTable("Barotrauma.ForceUpperCase").No
    end)
    panel.Recalculate()
    return hv
end

-- The panel: what the doctor would do and for how much, the last click's result under it, and the button with the price
-- it will pay (hv.offered: only ever the price its label shows).
function M.render(_view, hv)
    local texts = get_texts()
    local message, offered
    if status == "busy" then
        message = texts.busy
    elseif quote == nil then
        message = texts.reading
    elseif quote.failed then
        message = texts.read_failed
    elseif quote.hurt == 0 then
        message = texts.healthy
    elseif quote.fighting then
        message = texts.refused
    else
        message = ui.fill(texts.offer, quote.hurt, ui.format_money(quote.total))
        message = message:gsub("%[balance%]", (ui.format_money(quote.balance):gsub("%%", "%%%%")))
        if quote.balance < quote.total then
            message = message .. "\n" .. texts.short
        else
            offered = quote.total
        end
    end
    if last_message ~= nil then message = message .. "\n\n" .. last_message end
    ui.set_text(hv, "message", hv.block, message)
    hv.offered = offered
    local label = offered ~= nil and ui.fill(texts.button_price, "", ui.format_money(offered)) or texts.button
    if label ~= hv.label then
        hv.button.Text = make_raw_lstring(label)
        hv.label = label
    end
    ui.set_enabled(hv, "enabled", hv.button, offered ~= nil and not is_locked(shared.get_time()))
    return false
end

-- The Heal tab's state for tests and the console.
function M.get_heal()
    return { status = status, quote = quote, available = available, }
end

-- window: the window's module (tablet.lua). What the clinic needs not being there greys the tab, said once.
function M.install(window)
    win, ui = window, window.ui
    texts_cache = nil
    M.round_end()
    switches = win.find_switches({ M.HEAL_SETTING, }, {})
    available = win.try("Heal setup (the Heal tab is off)", function()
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
