local ADDON_NAME, ns = ...
local L = ns.L
local format = string.format

-- The buff window: one row per tracked entry of the player's class with
-- Track / Bounce / Combat / Warn-at options; header carries the container
-- settings (grow direction, icon size, spacing), Unlock and Preview.

local window, content
local rows = {}

local ROW_HEIGHT = 26
local COL_GROUP, COL_BOUNCE, COL_COMBAT, COL_WARN = 300, 340, 400, 525
local COMBAT_LABEL = {
    always = L["Always"],
    combat = L["In combat"],
    nocombat = L["Out of combat"],
}
local COMBAT_OPTIONS = {
    { value = "always",   text = L["Always"] },
    { value = "combat",   text = L["In combat"] },
    { value = "nocombat", text = L["Out of combat"] },
}
-- second rule layer: WHERE the buff is checked (cfg.where, "range" default)
-- ordered least -> most restrictive
local WHERE_OPTIONS = {
    { value = "any",      text = L["Everywhere"] },
    { value = "range",    text = L["In range only in the open world (always in instances)"] },
    { value = "instance", text = L["In instances only"] },
}
local WHERE_SUFFIX = {
    any = "",
    instance = " |cff9ecbff(inst)|r",
    range = " |cff9ecbff(rng)|r",
}
local function NormalizeWhere(v) return v or "range" end
-- third layer, ANDed with the other two (cfg.noCity): skip the check while
-- standing in a capital city
local CITY_OPTIONS = {
    { value = false, text = L["Also in major cities"] },
    { value = true,  text = L["Not in major cities"] },
}
local function NormalizeCity(v) return v == true end
-- fourth layer, castable-on-others buffs only (cfg.tankOnly, see
-- ns.TankOnly): with a tank in the group, only the tank gets it
local TANK_OPTIONS = {
    { value = false,      text = L["Everyone"] },
    { value = "instance", text = L["Only the tank in instances (everyone outside)"] },
    { value = "always",   text = L["Only the tank, everywhere"] },
}
local TANK_TAG = { instance = "tk", always = "tk!" }
-- the city rule joins the where tag ("(rng nc)") - the button has no room
-- for a second bracket
local CITY_TAG = "nc"
local function AddTag(suffix, tag)
    if suffix == "" then return " |cff9ecbff(" .. tag .. ")|r" end
    return (suffix:gsub("%)|r$", " " .. tag .. ")|r"))
end
local function CombatButtonText(combat, where, noCity, tank)
    local label = COMBAT_LABEL[combat] or COMBAT_LABEL.always
    local suffix = WHERE_SUFFIX[NormalizeWhere(where)]
    if noCity then suffix = AddTag(suffix, CITY_TAG) end
    if tank and TANK_TAG[tank] then suffix = AddTag(suffix, TANK_TAG[tank]) end
    return label .. suffix
end
local GROW_ORDER = { "RIGHT", "LEFT", "UP", "DOWN" }
local GROW_LABEL = { RIGHT = L["Right"], LEFT = L["Left"], UP = L["Up"], DOWN = L["Down"] }

-- bounce modes: stored in cfg.bounce (true/false kept from v1.0 saves)
local BOUNCE_OPTIONS = {
    { value = true,    label = L["On"],  text = L["Bounce constantly"] },
    { value = "pulse", label = L["15s"], text = L["A few bounces every 15 seconds"] },
    { value = false,   label = L["Off"], text = L["Don't bounce"] },
}
local BOUNCE_LABEL = {}
for _, o in ipairs(BOUNCE_OPTIONS) do BOUNCE_LABEL[o.value] = o.label end

-- old saves may lack the field entirely; the default is "on"
local function NormalizeBounce(v)
    if v == nil then return true end
    return v
end

local RefreshWindow -- forward

-- small pick-one popup anchored at the clicked cell. sections = list of
-- { title?, options = {{value, text}...}, get, set }; get() returns the
-- current value (nil = mixed, nothing ticked), set(v) writes the choice
local pickerMenu
local function ShowPickerMenu(anchor, sections)
    pickerMenu = pickerMenu or CreateFrame("Frame", "UnbuffedPickerMenu", UIParent, "UIDropDownMenuTemplate")
    UIDropDownMenu_Initialize(pickerMenu, function()
        for _, sec in ipairs(sections) do
            if sec.title then
                local info = UIDropDownMenu_CreateInfo()
                info.isTitle = true
                info.notCheckable = true
                info.text = sec.title
                UIDropDownMenu_AddButton(info)
            end
            local current = sec.get()
            for _, opt in ipairs(sec.options) do
                local info = UIDropDownMenu_CreateInfo()
                info.text = opt.text
                info.checked = (current == opt.value)
                info.func = function()
                    sec.set(opt.value)
                    ns.RefreshTracker()
                    RefreshWindow()
                end
                UIDropDownMenu_AddButton(info)
            end
        end
    end, "MENU")
    ToggleDropDownMenu(1, nil, pickerMenu, anchor, 0, 0)
end

local function ShowBounceMenu(anchor, get, set)
    ShowPickerMenu(anchor, { { options = BOUNCE_OPTIONS, get = get, set = set } })
end

-- getTank/setTank only for a single castable-on-others row
local function ShowCombatMenu(anchor, getWhen, setWhen, getWhere, setWhere, getCity, setCity, getTank, setTank)
    local sections = {
        { title = L["Check when"], options = COMBAT_OPTIONS, get = getWhen, set = setWhen },
        { title = L["Check where"], options = WHERE_OPTIONS, get = getWhere, set = setWhere },
        { title = L["Major cities"], options = CITY_OPTIONS, get = getCity, set = setCity },
    }
    if getTank then
        sections[#sections + 1] = { title = L["Group roles"], options = TANK_OPTIONS, get = getTank, set = setTank }
    end
    ShowPickerMenu(anchor, sections)
end

local function DurationHint(entry)
    local dur = ns.ClassDB().durCache[entry.key] or entry.dur
    if not dur or dur <= 0 then return "" end
    if dur >= 60 then
        return format(" |cffaaaaaa(%d min)|r", math.floor(dur / 60 + 0.5))
    end
    return format(" |cffaaaaaa(%d s)|r", dur)
end

local function UpdateWarnBox(box, entry, cfg)
    if cfg.warn then -- includes an explicit 0 (missing-only)
        box:SetText(tostring(cfg.warn))
        box:SetTextColor(1, 1, 1)
    else
        box:SetText(tostring(ns.WarnThreshold(entry, cfg)))
        box:SetTextColor(0.55, 0.55, 0.55) -- grey = default, not overridden
    end
end

-- for master-checkbox mirrors: a mutex pair counts as tracked when EITHER
-- partner is (otherwise "track all" could never show checked)
local function EffectivelyTracked(entry)
    if ns.IsTracked(entry, ns.GetEntryConfig(entry.key)) then return true end
    if entry.mutex then
        for _, list in ipairs({ ns.entries, ns.foreignEntries }) do
            for _, e in ipairs(list) do
                if e.mutex == entry.mutex and e.key ~= entry.key
                    and ns.IsTracked(e, ns.GetEntryConfig(e.key)) then
                    return true
                end
            end
        end
    end
    return false
end

-- short hover explanation for a control
local function AddTip(widget, title, text)
    widget:SetScript("OnEnter", function(self)
        GameTooltip:SetOwner(self, "ANCHOR_RIGHT")
        GameTooltip:SetText(title)
        if text then GameTooltip:AddLine(text, 1, 1, 1, true) end
        GameTooltip:Show()
    end)
    widget:SetScript("OnLeave", function() GameTooltip:Hide() end)
end

------------------------------------------------------------------------
-- rows
------------------------------------------------------------------------

local function CreateRow(index)
    local row = CreateFrame("Frame", nil, content)
    row:SetSize(565, ROW_HEIGHT)
    -- positioned by RefreshWindow (indices shift with section headers)

    row.track = CreateFrame("CheckButton", nil, row, "UICheckButtonTemplate")
    row.track:SetSize(24, 24)
    row.track:SetPoint("LEFT", 0, 0)
    row.track:SetScript("OnClick", function(self)
        local cfg = ns.GetEntryConfig(row.entry.key)
        cfg.track = self:GetChecked() and true or false
        ns.RefreshTracker()
        RefreshWindow() -- mutex partners must (un)grey immediately
    end)
    AddTip(row.track, L["Track this buff"],
        L["Show an icon when it is missing or about to run out."])

    row.icon = row:CreateTexture(nil, "ARTWORK")
    row.icon:SetSize(18, 18)
    row.icon:SetPoint("LEFT", 28, 0)

    -- rank tag for pool entries (blessings): shows priority, click = prefer
    row.prio = CreateFrame("Button", nil, row, "UIPanelButtonTemplate")
    row.prio:SetSize(24, 18)
    row.prio:SetPoint("LEFT", 50, 0)
    row.prio:SetScript("OnClick", function()
        if row.entry and row.entry.pool then
            ns.PromotePoolEntry(row.entry.pool, row.entry.key)
            ns.RefreshTracker()
            RefreshWindow()
        end
    end)
    row.prio:SetScript("OnEnter", function(self)
        GameTooltip:SetOwner(self, "ANCHOR_RIGHT")
        GameTooltip:SetText(L["Blessing priority"])
        GameTooltip:AddLine(L["Only as many blessings show as missing as there are paladins in your party - highest priority first. Click to make this one priority 1."], 1, 1, 1, true)
        GameTooltip:Show()
    end)
    row.prio:SetScript("OnLeave", function() GameTooltip:Hide() end)

    row.text = row:CreateFontString(nil, "ARTWORK", "GameFontHighlight")
    row.text:SetPoint("LEFT", 52, 0)
    row.text:SetPoint("RIGHT", row, "LEFT", COL_GROUP - 6, 0)
    row.text:SetJustifyH("LEFT")
    row.text:SetWordWrap(false)

    -- US-40: also watch this buff on party members (own castable buffs);
    -- right-click opens the target-class matrix for this buff
    row.group = CreateFrame("CheckButton", nil, row, "UICheckButtonTemplate")
    row.group:SetSize(24, 24)
    row.group:SetPoint("LEFT", COL_GROUP, 0)
    row.group:RegisterForClicks("LeftButtonUp", "RightButtonUp")
    row.group:SetScript("OnClick", function(self, button)
        local cfg = ns.GetEntryConfig(row.entry.key)
        if button == "RightButton" then
            self:SetChecked(cfg.group ~= false) -- undo the visual toggle
            ns.ShowTargetClassMenu(row.entry)
            return
        end
        cfg.group = self:GetChecked() and true or false
        ns.RefreshTracker()
    end)
    row.group:SetScript("OnEnter", function(self)
        GameTooltip:SetOwner(self, "ANCHOR_RIGHT")
        GameTooltip:SetText(L["Watch on party members"])
        GameTooltip:AddLine(L["Right-click: choose which classes receive this buff."], 0.6, 0.9, 0.6, true)
        GameTooltip:Show()
    end)
    row.group:SetScript("OnLeave", function() GameTooltip:Hide() end)

    row.bounce = CreateFrame("Button", nil, row, "UIPanelButtonTemplate")
    row.bounce:SetSize(54, 20)
    row.bounce:SetPoint("LEFT", COL_BOUNCE, 0)
    row.bounce:SetScript("OnClick", function(self)
        ShowBounceMenu(self,
            function() return NormalizeBounce(ns.GetEntryConfig(row.entry.key).bounce) end,
            function(v) ns.GetEntryConfig(row.entry.key).bounce = v end)
    end)
    AddTip(row.bounce, L["Bounce"],
        L["How this buff's icon jumps for attention: constantly, a few bounces every 15 seconds, or not at all."])

    row.combat = CreateFrame("Button", nil, row, "UIPanelButtonTemplate")
    row.combat:SetSize(118, 20)
    row.combat:SetPoint("LEFT", COL_COMBAT, 0)
    row.combat:SetScript("OnClick", function(self)
        ShowCombatMenu(self,
            function() return ns.GetEntryConfig(row.entry.key).combat or "always" end,
            function(v) ns.GetEntryConfig(row.entry.key).combat = v end,
            function() return NormalizeWhere(ns.GetEntryConfig(row.entry.key).where) end,
            function(v) ns.GetEntryConfig(row.entry.key).where = v end,
            function() return NormalizeCity(ns.GetEntryConfig(row.entry.key).noCity) end,
            function(v) ns.GetEntryConfig(row.entry.key).noCity = v or nil end,
            row.entry.others and function() return ns.TankOnly(row.entry, ns.GetEntryConfig(row.entry.key)) end,
            row.entry.others and function(v) ns.GetEntryConfig(row.entry.key).tankOnly = v end)
    end)
    AddTip(row.combat, L["Check when & where"],
        L["When: always, only in combat, or only out of combat. Where: everywhere, only inside instances, or in-range-only in the open world (incoming buffs: the caster must be near - or, inside an instance, at least in it with you; group bars: the member; your own buffs on yourself always count). Major cities: 'not in major cities' (nc) also keeps it quiet while you stand in a capital, on top of the other rules."])
    row.combat:HookScript("OnEnter", function()
        if row.entry and row.entry.others then
            GameTooltip:AddLine(L["Group roles: once someone in your group has the Tank role (group finder or party right-click menu), only the tank gets this buff (tk = in instances, tk! = everywhere). No tank in the group: everyone."], 1, 1, 1, true)
            GameTooltip:Show()
        end
    end)

    row.warn = CreateFrame("EditBox", nil, row, "InputBoxTemplate")
    row.warn:SetSize(34, 20)
    row.warn:SetPoint("LEFT", COL_WARN, 0)
    row.warn:SetAutoFocus(false)
    row.warn:SetNumeric(true)
    row.warn:SetMaxLetters(4)
    local function commitWarn(self)
        local cfg = ns.GetEntryConfig(row.entry.key)
        local n = tonumber(self:GetText())
        -- empty or the unchanged default -> back to the automatic default;
        -- 0 is a real choice: no countdown, remind only once the buff is gone
        if n and n ~= ns.DefaultWarn(ns.ClassDB().durCache[row.entry.key] or row.entry.dur) then
            cfg.warn = n
        else
            cfg.warn = nil
        end
        row.warnOK:Hide()
        UpdateWarnBox(self, row.entry, cfg)
        self:ClearFocus()
        ns.RefreshTracker()
    end
    row.warn:SetScript("OnEnterPressed", commitWarn)
    row.warn:SetScript("OnEditFocusLost", commitWarn)
    row.warn:SetScript("OnEditFocusGained", function(self) self:SetTextColor(1, 1, 1) end)
    -- "is my number saved?" (2026-08-19): an OK button appears next to the
    -- box only while the typed text differs from the stored value; it goes
    -- away on commit (Enter, the button, or the box losing focus)
    row.warn:SetScript("OnTextChanged", function(self, userInput)
        if not userInput or not row.entry then return end
        local cfg = ns.GetEntryConfig(row.entry.key)
        local shown = cfg.warn or ns.WarnThreshold(row.entry, cfg)
        local dirty = tonumber(self:GetText()) ~= shown
        row.warnOK:SetShown(dirty)
        if dirty then self:SetTextColor(1, 0.82, 0) end -- yellow = unsaved
    end)
    row.warnOK = CreateFrame("Button", nil, row, "UIPanelButtonTemplate")
    row.warnOK:SetSize(26, 20)
    row.warnOK:SetPoint("LEFT", row.warn, "RIGHT", 2, 0)
    row.warnOK:SetText(L["OK"])
    row.warnOK:SetScript("OnClick", function() commitWarn(row.warn) end)
    row.warnOK:Hide()
    AddTip(row.warnOK, L["OK"], L["Save the typed warn time (Enter or clicking elsewhere saves it too)."])
    AddTip(row.warn, L["Warn at (seconds)"],
        L["Remaining time at which the countdown icon appears. Grey = automatic default from the buff's duration; type a number to override, 0 = no countdown (remind only once the buff is gone), clear to reset."])

    row:EnableMouse(true)
    row:SetScript("OnEnter", function(self)
        local e = self.entry
        if e then
            GameTooltip:SetOwner(self, "ANCHOR_RIGHT")
            -- weapon entries (US-54) carry a string key ("mh:8017"), the
            -- rank-1 spell id lives in primaryID instead
            -- the tracking entry's key may be a line this character does
            -- not know (Find Herbs for a non-herbalist hunter)
            GameTooltip:SetSpellByID((e.weapon or e.tracking) and e.primaryID or e.key)
            if e.tracking then
                GameTooltip:AddLine(L["Any active tracking counts; the icon suggests the one you used last."], 0.7, 0.7, 0.7, true)
            end
            if e.minLvl and e.minLvl > 1 then
                GameTooltip:AddLine(format(L["Learnable from level %d."], e.minLvl), 0.7, 0.7, 0.7)
            end
            if e.talent then
                GameTooltip:AddLine(L["* Talent-granted: a member of this class may not have skilled it."], 1, 0.61, 0.33, true)
            end
            if e.foreign and IsInGroup and IsInGroup() then
                local cname = (LOCALIZED_CLASS_NAMES_MALE and LOCALIZED_CLASS_NAMES_MALE[e.provider])
                    or e.provider
                local count = ns.partyClasses[e.provider]
                if not count then
                    GameTooltip:AddLine(format(L["No %s in your party - nobody can cast this on you."], cname), 0.7, 0.7, 0.7, true)
                elseif e.minLvl and ((ns.partyClassLevel or {})[e.provider] or 0) < e.minLvl then
                    GameTooltip:AddLine(format(L["All %s in your party are too low for this buff - nobody can cast it on you yet."], cname), 1, 0.3, 0.3, true)
                end
            end
            GameTooltip:Show()
        end
    end)
    row:SetScript("OnLeave", function() GameTooltip:Hide() end)

    rows[index] = row
    return row
end

------------------------------------------------------------------------
-- refresh
------------------------------------------------------------------------

local headers = {}
local function GetHeader(index)
    local h = headers[index]
    if not h then
        h = CreateFrame("Frame", nil, content)
        h:SetSize(565, ROW_HEIGHT)
        -- US-24: thin separator above every section except the first;
        -- sits slightly above the header frame, inside the extra section
        -- gap, so the line gets ~5px of air beneath it
        h.divider = h:CreateTexture(nil, "ARTWORK")
        h.divider:SetPoint("TOPLEFT", 0, 4)
        h.divider:SetPoint("TOPRIGHT", 0, 4)
        h.divider:SetHeight(1)
        h.divider:SetColorTexture(1, 1, 1, 0.18)
        h.text = h:CreateFontString(nil, "ARTWORK", "GameFontNormal")
        h.text:SetPoint("LEFT", 2, 0)
        h.check = CreateFrame("CheckButton", nil, h, "UICheckButtonTemplate")
        h.check:SetSize(20, 20)
        h.check:SetPoint("LEFT", h.text, "RIGHT", 10, 0)
        h.check:SetScript("OnClick", function(self)
            if h.onCheck then h.onCheck(self:GetChecked() and true or false) end
        end)
        AddTip(h.check, L["Track all"], L["Tick or untick every buff in this section."])
        h.checkLabel = h:CreateFontString(nil, "ARTWORK", "GameFontNormalSmall")
        h.checkLabel:SetPoint("LEFT", h.check, "RIGHT", 0, 0)
        -- section-wide bounce master, exactly on the Bounce column
        h.bounceAll = CreateFrame("Button", nil, h, "UIPanelButtonTemplate")
        h.bounceAll:SetSize(54, 20)
        h.bounceAll:SetPoint("LEFT", COL_BOUNCE, 0)
        h.bounceAll:SetScript("OnClick", function(self)
            if h.onBounceAll then h.onBounceAll(self) end
        end)
        AddTip(h.bounceAll, L["Bounce (whole section)"],
            L["Shows the section's common bounce mode, or Mixed. Pick a mode to apply it to every buff in this section."])
        -- section-wide when/where master, aligned with the column
        h.combat = CreateFrame("Button", nil, h, "UIPanelButtonTemplate")
        h.combat:SetSize(118, 20)
        h.combat:SetPoint("LEFT", COL_COMBAT, 0)
        h.combat:SetScript("OnClick", function(self)
            if h.onCombat then h.onCombat(self) end
        end)
        AddTip(h.combat, L["Check when & where (whole section)"],
            L["Shows the section's common rule, or Mixed. Pick an option to apply it to every buff in this section."])
        headers[index] = h
    end
    return h
end

-- slim rows for the "Dismissed for this group" section: icon, name, Restore
local dismissRows = {}
local function GetDismissRow(index)
    local row = dismissRows[index]
    if not row then
        row = CreateFrame("Frame", nil, content)
        row:SetSize(565, ROW_HEIGHT)
        row.icon = row:CreateTexture(nil, "ARTWORK")
        row.icon:SetSize(18, 18)
        row.icon:SetPoint("LEFT", 28, 0)
        row.text = row:CreateFontString(nil, "ARTWORK", "GameFontHighlight")
        row.text:SetPoint("LEFT", 52, 0)
        row.text:SetPoint("RIGHT", row, "LEFT", COL_COMBAT - 8, 0)
        row.text:SetJustifyH("LEFT")
        row.text:SetWordWrap(false)
        row.restore = CreateFrame("Button", nil, row, "UIPanelButtonTemplate")
        row.restore:SetSize(98, 20)
        row.restore:SetPoint("LEFT", COL_COMBAT, 0)
        row.restore:SetText(L["Restore"])
        row.restore:SetScript("OnClick", function()
            if row.entryKey then
                ns.dismissed[row.entryKey] = nil
                RefreshWindow()
                ns.RefreshTracker()
            end
        end)
        dismissRows[index] = row
    end
    return row
end

-- the incoming section's master controls live on their OWN row - the
-- header has no space next to the combat-mode button (overlap seen live)
local fcRow
local function GetForeignControls()
    if fcRow then return fcRow end
    fcRow = CreateFrame("Frame", nil, content)
    fcRow:SetSize(565, ROW_HEIGHT)
    local function mkCheck(x, label, tipTitle, tipText, onClick)
        local cb = CreateFrame("CheckButton", nil, fcRow, "UICheckButtonTemplate")
        cb:SetSize(22, 22)
        cb:SetPoint("LEFT", x, 0)
        cb:SetScript("OnClick", function(self) onClick(self:GetChecked() and true or false) end)
        AddTip(cb, tipTitle, tipText)
        local fs = fcRow:CreateFontString(nil, "ARTWORK", "GameFontNormalSmall")
        fs:SetPoint("LEFT", cb, "RIGHT", 0, 0)
        fs:SetText(label)
        return cb, fs
    end
    fcRow.enabled, fcRow.enabledLabel = mkCheck(8, L["enabled"],
        L["Incoming buffs"], L["Master switch for this whole section."],
        function(checked)
            ns.ClassDB().foreignEnabled = checked
            ns.RefreshTracker()
            RefreshWindow()
        end)
    fcRow.trackAll, fcRow.trackAllLabel = mkCheck(130, L["track all"],
        L["Track all"], L["Tick or untick every incoming buff at once."],
        function(checked)
            ns.SetTrackAll(ns.foreignEntries, checked)
            ns.RefreshTracker()
            RefreshWindow()
        end)
    fcRow.talents, fcRow.talentsLabel = mkCheck(230, L["talent buffs"],
        L["Talent buffs"], L["Include buffs marked with an orange * - a member of that class may simply not have skilled them."],
        function(checked)
            ns.ClassDB().talentBuffs = checked
            ns.RefreshTracker()
            RefreshWindow()
        end)
    return fcRow
end

local function FillRow(row, entry, isForeign)
    local cfg = ns.GetEntryConfig(entry.key)
    row.entry = entry
    row.icon:SetTexture(entry.icon)

    -- pool rank tag (blessings): text shifts right to make room
    if entry.pool then
        local rank
        for i, k in ipairs(ns.PoolOrder(entry.pool)) do
            if k == entry.key then rank = i end
        end
        row.prio:SetText(tostring(rank or "?"))
        row.prio:Show()
    else
        row.prio:Hide()
    end
    row.text:ClearAllPoints()
    row.text:SetPoint("LEFT", entry.pool and 78 or 52, 0)
    row.text:SetPoint("RIGHT", row, "LEFT", COL_GROUP - 6, 0)

    -- Group column: only own buffs that are castable on others
    local canGroup = (not entry.foreign) and entry.others
    if canGroup then
        row.group:SetChecked(cfg.group ~= false) -- nil = default ON
        row.group:Show()
    else
        row.group:Hide()
    end

    -- mutex partner tracked (Dampen vs Amplify) -> this row is locked out
    local mutexBlocked = false
    if entry.mutex and not ns.IsTracked(entry, cfg) then
        local function scan(list)
            for _, e in ipairs(list) do
                if e.mutex == entry.mutex and e.key ~= entry.key
                    and ns.IsTracked(e, ns.GetEntryConfig(e.key)) then
                    mutexBlocked = true
                end
            end
        end
        scan(ns.entries)
        scan(ns.foreignEntries)
    end
    -- muted talent buff (talents master off): visibly dimmed, config kept
    local talentMuted = isForeign and entry.talent and not ns.TalentBuffsEnabled()
    row.track:SetEnabled(not mutexBlocked)
    row.track:SetAlpha((mutexBlocked or talentMuted) and 0.35 or 1)
    row.text:SetAlpha(mutexBlocked and 0.5 or talentMuted and 0.45 or 1)
    row.icon:SetAlpha(talentMuted and 0.4 or 1)

    -- compact orange * = talent-granted (explained in the row tooltip);
    -- a text tag proved too wide and collided with the Grp column
    local marker = entry.talent and "|cffff9b55*|r" or ""
    -- US-54: weapon entries tag their slot (client-localized equip-loc
    -- names) - a dual-wielder gets two otherwise identical poison rows
    local slotTag = ""
    if entry.weapon == "mh" then
        slotTag = format(" |cff9ecbff(%s)|r", INVTYPE_WEAPONMAINHAND or "MH")
    elseif entry.weapon == "oh" then
        slotTag = format(" |cff9ecbff(%s)|r", INVTYPE_WEAPONOFFHAND or "OH")
    end
    local text = (entry.displayName or entry.primaryName) .. marker .. slotTag .. DurationHint(entry)
    if isForeign then
        local cc = RAID_CLASS_COLORS and RAID_CLASS_COLORS[entry.provider]
        local cname = (LOCALIZED_CLASS_NAMES_MALE and LOCALIZED_CLASS_NAMES_MALE[entry.provider])
            or entry.provider
        text = format("|c%s%s|r %s", cc and cc.colorStr or "ffaaaaaa", cname, text)
    end
    row.text:SetText(text)
    row.track:SetChecked(ns.IsTracked(entry, cfg))
    row.bounce:SetText(BOUNCE_LABEL[NormalizeBounce(cfg.bounce)])
    row.combat:SetText(CombatButtonText(cfg.combat, cfg.where, cfg.noCity, ns.TankOnly(entry, cfg)))
    UpdateWarnBox(row.warn, entry, cfg)
    if row.warnOK then row.warnOK:Hide() end -- recycled row: nothing pending
    -- toggles without a duration can never "expire" - grey the field out
    local hasDur = (ns.ClassDB().durCache[entry.key] or entry.dur) > 0
    row.warn:SetEnabled(hasDur)
    row.warn:SetAlpha(hasDur and 1 or 0.3)
    row:Show()
end

RefreshWindow = function()
    ns.BuildEntries()
    ns.BuildForeignEntries()

    -- flat item list: section headers + entry rows
    local items = {}
    local foreignOn = ns.ForeignEnabled()
    if foreignOn then
        local dismissed = {}
        for _, e in ipairs(ns.foreignEntries) do
            if ns.dismissed[e.key] then dismissed[#dismissed + 1] = e end
        end
        if #dismissed > 0 then
            items[#items + 1] = { header = L["Dismissed for this group"] }
            for _, e in ipairs(dismissed) do items[#items + 1] = { dismissedEntry = e } end
        end
    end
    if #ns.entries > 0 then
        items[#items + 1] = { header = L["My buffs"], trackAll = true, sectionEntries = ns.entries }
        for _, e in ipairs(ns.entries) do items[#items + 1] = { entry = e } end
    end
    if #ns.foreignEntries > 0 then
        -- disabled -> the section collapses to header + controls row (the
        -- "enabled" checkbox there is the re-enable point)
        items[#items + 1] = {
            header = L["Buffs from others (on me)"],
            sectionEntries = foreignOn and ns.foreignEntries or nil,
        }
        items[#items + 1] = { foreignControls = true }
        if foreignOn then
            for _, e in ipairs(ns.foreignEntries) do items[#items + 1] = { entry = e, foreign = true } end
        end
    end

    local rowIdx, headIdx, dIdx, listed = 0, 0, 0, {}
    local placedFC = false
    local yOff = 0
    for i, item in ipairs(items) do
        if item.header and i > 1 then yOff = yOff + 5 end -- section gap
        local y = -yOff
        yOff = yOff + ROW_HEIGHT
        if item.dismissedEntry then
            dIdx = dIdx + 1
            local row = GetDismissRow(dIdx)
            local entry = item.dismissedEntry
            row:ClearAllPoints()
            row:SetPoint("TOPLEFT", 0, y)
            row.entryKey = entry.key
            row.icon:SetTexture(entry.icon)
            local cc = RAID_CLASS_COLORS and RAID_CLASS_COLORS[entry.provider]
            local cname = (LOCALIZED_CLASS_NAMES_MALE and LOCALIZED_CLASS_NAMES_MALE[entry.provider])
                or entry.provider
            row.text:SetText(format("|c%s%s|r %s", cc and cc.colorStr or "ffaaaaaa", cname, entry.primaryName))
            row:Show()
        elseif item.foreignControls then
            local fc = GetForeignControls()
            fc:ClearAllPoints()
            fc:SetPoint("TOPLEFT", 0, y)
            local on = ns.ForeignEnabled()
            fc.enabled:SetChecked(on)
            if on then
                local all = #ns.foreignEntries > 0
                for _, e in ipairs(ns.foreignEntries) do
                    if not EffectivelyTracked(e) then all = false end
                end
                fc.trackAll:SetChecked(all)
                fc.talents:SetChecked(ns.TalentBuffsEnabled())
                fc.trackAll:Show()
                fc.trackAllLabel:Show()
                fc.talents:Show()
                fc.talentsLabel:Show()
            else
                fc.trackAll:Hide()
                fc.trackAllLabel:Hide()
                fc.talents:Hide()
                fc.talentsLabel:Hide()
            end
            fc:Show()
            placedFC = true
        elseif item.header then
            headIdx = headIdx + 1
            local h = GetHeader(headIdx)
            h:ClearAllPoints()
            h:SetPoint("TOPLEFT", 0, y)
            if i > 1 then h.divider:Show() else h.divider:Hide() end
            h.text:SetText(item.header)
            if item.trackAll then
                -- track-all over OWN buffs only
                local all = #ns.entries > 0
                for _, e in ipairs(ns.entries) do
                    if not EffectivelyTracked(e) then all = false end
                end
                h.check:SetChecked(all)
                h.checkLabel:SetText(L["track all"])
                h.onCheck = function(checked)
                    ns.SetTrackAll(ns.entries, checked)
                    ns.RefreshTracker()
                    RefreshWindow()
                end
                h.check:Show()
                h.checkLabel:Show()
            else
                h.onCheck = nil
                h.check:Hide()
                h.checkLabel:Hide()
            end
            if item.sectionEntries then
                -- bounce master mirrors the section's bounce column:
                -- common mode (or "Mixed"), click opens the mode picker
                local uniformB, mixedB
                for _, e in ipairs(item.sectionEntries) do
                    local v = NormalizeBounce(ns.GetEntryConfig(e.key).bounce)
                    if uniformB == nil and not mixedB then
                        uniformB = v
                    elseif uniformB ~= v then
                        mixedB = true
                    end
                end
                h.bounceAll:SetText(mixedB and L["Mixed"] or BOUNCE_LABEL[uniformB] or BOUNCE_LABEL[true])
                h.onBounceAll = function(anchor)
                    ShowBounceMenu(anchor,
                        function()
                            if mixedB then return nil end
                            return uniformB
                        end,
                        function(v)
                            for _, e in ipairs(item.sectionEntries) do
                                ns.GetEntryConfig(e.key).bounce = v
                            end
                        end)
                end
                h.bounceAll:Show()
                -- when/where master: shows the section's common rule (or
                -- "Mixed"); the picker applies the choice to every row
                local uniW, mixW, uniWh, mixWh, uniC, mixC
                for _, e in ipairs(item.sectionEntries) do
                    local cfg = ns.GetEntryConfig(e.key)
                    local c = NormalizeCity(cfg.noCity)
                    if uniC == nil and not mixC then
                        uniC = c
                    elseif uniC ~= c then
                        mixC = true
                    end
                    local w = cfg.combat or "always"
                    if uniW == nil and not mixW then
                        uniW = w
                    elseif uniW ~= w then
                        mixW = true
                    end
                    local wh = NormalizeWhere(cfg.where)
                    if uniWh == nil and not mixWh then
                        uniWh = wh
                    elseif uniWh ~= wh then
                        mixWh = true
                    end
                end
                h.combat:SetText((mixW or mixWh or mixC) and L["Mixed"] or CombatButtonText(uniW, uniWh, uniC))
                h.onCombat = function(anchor)
                    ShowCombatMenu(anchor,
                        function()
                            if mixW then return nil end
                            return uniW
                        end,
                        function(v)
                            for _, e in ipairs(item.sectionEntries) do
                                ns.GetEntryConfig(e.key).combat = v
                            end
                        end,
                        function()
                            if mixWh then return nil end
                            return uniWh
                        end,
                        function(v)
                            for _, e in ipairs(item.sectionEntries) do
                                ns.GetEntryConfig(e.key).where = v
                            end
                        end,
                        function()
                            if mixC then return nil end
                            return uniC
                        end,
                        function(v)
                            for _, e in ipairs(item.sectionEntries) do
                                ns.GetEntryConfig(e.key).noCity = v or nil
                            end
                        end)
                end
                h.combat:Show()
            else
                h.onCombat = nil
                h.combat:Hide()
                h.onBounceAll = nil
                h.bounceAll:Hide()
            end
            h:Show()
        else
            rowIdx = rowIdx + 1
            local row = rows[rowIdx] or CreateRow(rowIdx)
            row:ClearAllPoints()
            row:SetPoint("TOPLEFT", 0, y)
            FillRow(row, item.entry, item.foreign)
            listed[#listed + 1] = item.entry
        end
    end
    for i = rowIdx + 1, #rows do
        rows[i].entry = nil
        rows[i]:Hide()
    end
    for i = headIdx + 1, #headers do headers[i]:Hide() end
    for i = dIdx + 1, #dismissRows do
        dismissRows[i].entryKey = nil
        dismissRows[i]:Hide()
    end
    if fcRow and not placedFC then fcRow:Hide() end
    content:SetHeight(math.max(1, yOff))

    if window.empty then
        if #items == 0 then window.empty:Show() else window.empty:Hide() end
    end

    -- master checkboxes mirror their column across everything listed
    window.listedEntries = listed
end

------------------------------------------------------------------------
-- window construction
------------------------------------------------------------------------

local function NumericBox(parent, labelText, width)
    local label = parent:CreateFontString(nil, "ARTWORK", "GameFontNormal")
    label:SetText(labelText)
    local box = CreateFrame("EditBox", nil, parent, "InputBoxTemplate")
    box:SetSize(width or 38, 20)
    box:SetAutoFocus(false)
    box:SetNumeric(true)
    box:SetMaxLetters(3)
    box.label = label
    return box
end

local function BuildWindow()
    window = CreateFrame("Frame", "UnbuffedFrame", UIParent, "BasicFrameTemplateWithInset")
    window:SetSize(625, 738)
    window:SetPoint("CENTER")
    window:SetMovable(true)
    window:EnableMouse(true)
    window:RegisterForDrag("LeftButton")
    window:SetScript("OnDragStart", window.StartMoving)
    window:SetScript("OnDragStop", window.StopMovingOrSizing)
    window:SetFrameStrata("HIGH")
    window:SetToplevel(true)
    tinsert(UISpecialFrames, "UnbuffedFrame") -- close with Esc

    local SyncControls -- defined at the bottom, used by the profile row

    local title = window:CreateFontString(nil, "OVERLAY", "GameFontHighlight")
    title:SetPoint("TOP", 0, -5)
    title:SetText("Unbuffed")

    -- profile row: which config everything below edits - the account-wide
    -- one (default: alts should match) or this character's own copy
    local profLabel = window:CreateFontString(nil, "ARTWORK", "GameFontNormal")
    profLabel:SetPoint("TOPLEFT", 14, -36)
    profLabel:SetText(L["Settings profile:"])

    local profChar = CreateFrame("CheckButton", nil, window, "UICheckButtonTemplate")
    profChar:SetSize(24, 24)
    profChar:SetPoint("LEFT", profLabel, "RIGHT", 10, 0)
    profChar:SetScript("OnClick", function(self)
        ns.SetCharProfile(self:GetChecked() and true or false)
        SyncControls()
    end)
    local profCharLabel = window:CreateFontString(nil, "ARTWORK", "GameFontNormal")
    profCharLabel:SetPoint("LEFT", profChar, "RIGHT", 2, 0)
    profCharLabel:SetText(L["This character only"])
    window.profChar = profChar
    AddTip(profChar, L["Character-specific settings"],
        L["Off: this character uses the account-wide settings shared by all your characters (the default). On: it keeps its own separate copy, starting from the settings active right now. Turning it off keeps the copy for later."])

    local copyBtn = CreateFrame("Button", nil, window, "UIPanelButtonTemplate")
    copyBtn:SetSize(110, 20)
    copyBtn:SetPoint("LEFT", profCharLabel, "RIGHT", 16, 0)
    copyBtn:SetText(L["Copy from..."])
    copyBtn:SetScript("OnClick", function(self) window.ShowCopyProfileMenu(self) end)
    window.copyBtn = copyBtn
    AddTip(copyBtn, L["Copy settings from"],
        L["Replace this character's settings with a copy of another character's (or of the account-wide ones). Only available while 'This character only' is on."])

    StaticPopupDialogs["UNBUFFED_COPY_PROFILE"] = {
        text = L["Overwrite this character's Unbuffed settings with a copy of: %s?"],
        button1 = YES or "Yes",
        button2 = NO or "No",
        OnAccept = function(_, data)
            ns.CopyProfileFrom(data and data.key)
            SyncControls()
        end,
        timeout = 0, whileDead = true, hideOnEscape = true,
        preferredIndex = 3, -- avoid taint from occupying the first slots
    }

    local copyMenu
    function window.ShowCopyProfileMenu(anchor)
        copyMenu = copyMenu or CreateFrame("Frame", "UnbuffedCopyMenu", UIParent, "UIDropDownMenuTemplate")
        UIDropDownMenu_Initialize(copyMenu, function()
            local info = UIDropDownMenu_CreateInfo()
            info.isTitle = true
            info.notCheckable = true
            info.text = L["Copy settings from"]
            UIDropDownMenu_AddButton(info)
            local function addSource(text, key)
                info = UIDropDownMenu_CreateInfo()
                info.notCheckable = true
                info.text = text
                info.func = function()
                    StaticPopup_Show("UNBUFFED_COPY_PROFILE", text, nil, { key = key })
                end
                UIDropDownMenu_AddButton(info)
            end
            addSource(L["Account-wide settings"], nil)
            for _, key in ipairs(ns.CharProfileList()) do addSource(key, key) end
        end, "MENU")
        ToggleDropDownMenu(1, nil, copyMenu, anchor, 0, 0)
    end

    local sepProf = window:CreateTexture(nil, "ARTWORK")
    sepProf:SetPoint("TOPLEFT", 12, -56)
    sepProf:SetPoint("TOPRIGHT", -12, -56)
    sepProf:SetHeight(1)
    sepProf:SetColorTexture(1, 1, 1, 0.18)

    -- container settings ------------------------------------------------
    local growLabel = window:CreateFontString(nil, "ARTWORK", "GameFontNormal")
    growLabel:SetPoint("TOPLEFT", 14, -62)
    growLabel:SetText(L["Grow:"])

    local drop = CreateFrame("Frame", "UnbuffedGrowDrop", window, "UIDropDownMenuTemplate")
    drop:SetPoint("LEFT", growLabel, "RIGHT", -8, -2)
    UIDropDownMenu_SetWidth(drop, 70)
    UIDropDownMenu_Initialize(drop, function()
        local info = UIDropDownMenu_CreateInfo()
        for _, dir in ipairs(GROW_ORDER) do
            info.text = GROW_LABEL[dir]
            info.value = dir
            info.checked = (ns.db.container.grow == dir)
            info.func = function(button)
                ns.db.container.grow = button.value
                UIDropDownMenu_SetSelectedValue(drop, button.value)
                UIDropDownMenu_SetText(drop, GROW_LABEL[button.value])
                ns.ApplyContainerSettings()
                ns.RefreshTracker()
            end
            UIDropDownMenu_AddButton(info)
        end
    end)
    UIDropDownMenu_SetSelectedValue(drop, ns.db.container.grow)
    UIDropDownMenu_SetText(drop, GROW_LABEL[ns.db.container.grow])

    local sizeBox = NumericBox(window, L["Icon size:"])
    sizeBox.label:SetPoint("LEFT", growLabel, "RIGHT", 172, 0)
    sizeBox:SetPoint("LEFT", sizeBox.label, "RIGHT", 8, 0)
    local spaceBox = NumericBox(window, L["Spacing:"])
    spaceBox.label:SetPoint("LEFT", sizeBox, "RIGHT", 14, 0)
    spaceBox:SetPoint("LEFT", spaceBox.label, "RIGHT", 8, 0)

    -- apply while typing (no save button exists, live is the only truth);
    -- the text is NOT rewritten here or typing "4" on the way to "40"
    -- would be clamped mid-keystroke
    local function applyContainerLive()
        local size = tonumber(sizeBox:GetText())
        local spacing = tonumber(spaceBox:GetText())
        if size then ns.db.container.size = math.max(16, math.min(80, size)) end
        if spacing then ns.db.container.spacing = math.max(0, math.min(30, spacing)) end
        ns.ApplyContainerSettings()
        ns.RefreshTracker()
    end
    local function commitContainer()
        applyContainerLive()
        sizeBox:SetText(tostring(ns.db.container.size))
        spaceBox:SetText(tostring(ns.db.container.spacing))
        sizeBox:ClearFocus(); spaceBox:ClearFocus()
    end
    for _, box in ipairs({ sizeBox, spaceBox }) do
        box:SetScript("OnTextChanged", function(_, userInput)
            if userInput then applyContainerLive() end
        end)
        box:SetScript("OnEnterPressed", commitContainer)
        box:SetScript("OnEditFocusLost", commitContainer)
    end
    window.sizeBox, window.spaceBox = sizeBox, spaceBox

    -- dividers framing the container-settings row and positioning block
    local sepGrow = window:CreateTexture(nil, "ARTWORK")
    sepGrow:SetPoint("TOPLEFT", 12, -30)
    sepGrow:SetPoint("TOPRIGHT", -12, -30)
    sepGrow:SetHeight(1)
    sepGrow:SetColorTexture(1, 1, 1, 0.18)

    local sepPos = window:CreateTexture(nil, "ARTWORK")
    sepPos:SetPoint("TOPLEFT", 12, -82)
    sepPos:SetPoint("TOPRIGHT", -12, -82)
    sepPos:SetHeight(1)
    sepPos:SetColorTexture(1, 1, 1, 0.18)

    -- positioning block: shared Unlock in the headline row, then per bar
    -- set a subheadline row followed by its checkbox row (raid later)
    local posLabel = window:CreateFontString(nil, "ARTWORK", "GameFontNormal")
    posLabel:SetPoint("TOPLEFT", 14, -92)
    posLabel:SetText(L["Positioning:"])

    local unlock = CreateFrame("CheckButton", nil, window, "UICheckButtonTemplate")
    unlock:SetSize(24, 24)
    unlock:SetPoint("LEFT", posLabel, "RIGHT", 10, 0)
    unlock:SetScript("OnClick", function(self)
        ns.SetUnlocked(self:GetChecked())
    end)
    local unlockLabel = window:CreateFontString(nil, "ARTWORK", "GameFontNormal")
    unlockLabel:SetPoint("LEFT", unlock, "RIGHT", 2, 0)
    unlockLabel:SetText(L["Unlock (drag)"])
    window.unlock = unlock
    AddTip(unlock, L["Unlock"], L["Show drag handles to move the buff bars on screen."])

    -- "Player bar:" control group (own + incoming buffs container)
    local pbLabel = window:CreateFontString(nil, "ARTWORK", "GameFontNormal")
    pbLabel:SetPoint("TOPLEFT", 30, -114)
    pbLabel:SetText(L["Player bar:"])

    local preview = CreateFrame("CheckButton", nil, window, "UICheckButtonTemplate")
    preview:SetSize(24, 24)
    preview:SetPoint("TOPLEFT", 34, -126)
    preview:SetScript("OnClick", function(self)
        ns.testMode = self:GetChecked() and true or false
        ns.RefreshTracker()
    end)
    local previewLabel = window:CreateFontString(nil, "ARTWORK", "GameFontNormal")
    previewLabel:SetPoint("LEFT", preview, "RIGHT", 2, 0)
    previewLabel:SetText(L["Preview"])
    window.preview = preview
    AddTip(preview, L["Preview (player bar)"], L["Show placeholder icons for all tracked buffs, for positioning and styling."])

    -- US-34 slice: anchor the icon container above the player frame
    local attach = CreateFrame("CheckButton", nil, window, "UICheckButtonTemplate")
    attach:SetSize(24, 24)
    attach:SetPoint("TOPLEFT", 190, -126)
    attach:SetScript("OnClick", function(self)
        if self:GetChecked() then
            -- (re)ticking starts from the default relation to the frame;
            -- drag while unlocked to adjust from there
            ns.db.container.attach = "player"
            ns.db.container.attachX = ns.ATTACH_DEFAULT_X
            ns.db.container.attachY = ns.ATTACH_DEFAULT_Y
        else
            -- unticking keeps the icons exactly where they are; false (not
            -- nil!) so CopyDefaults can't re-enable the default on reload
            ns.CaptureContainerPosition()
            ns.db.container.attach = false
        end
        ns.ApplyContainerSettings()
        ns.RefreshTracker()
    end)
    local attachLabel = window:CreateFontString(nil, "ARTWORK", "GameFontNormal")
    attachLabel:SetPoint("LEFT", attach, "RIGHT", 2, 0)
    attachLabel:SetText(L["Attach to frame"])
    window.attach = attach
    AddTip(attach, L["Attach to player frame"], L["Stick the bar above your player frame; it follows the frame. Drag while unlocked to adjust the offset. Re-ticking resets to the default spot."])

    -- "Party bars:" control group (US-40), same order as the player bar:
    -- Preview, Attach, then the party-only extras
    local gbLabel = window:CreateFontString(nil, "ARTWORK", "GameFontNormal")
    gbLabel:SetPoint("TOPLEFT", 30, -154)
    gbLabel:SetText(L["Party bars:"])

    local gbPreview = CreateFrame("CheckButton", nil, window, "UICheckButtonTemplate")
    gbPreview:SetSize(24, 24)
    gbPreview:SetPoint("TOPLEFT", 34, -166)
    gbPreview:SetScript("OnClick", function(self)
        ns.testModeGroup = self:GetChecked() and true or false
        ns.RefreshTracker()
    end)
    local gbPreviewLabel = window:CreateFontString(nil, "ARTWORK", "GameFontNormal")
    gbPreviewLabel:SetPoint("LEFT", gbPreview, "RIGHT", 2, 0)
    gbPreviewLabel:SetText(L["Preview"])
    window.gbPreview = gbPreview
    AddTip(gbPreview, L["Preview (party bars)"], L["Show four dummy member bars for positioning without a group."])

    local gbAttach = CreateFrame("CheckButton", nil, window, "UICheckButtonTemplate")
    gbAttach:SetSize(24, 24)
    gbAttach:SetPoint("TOPLEFT", 190, -166)
    gbAttach:SetScript("OnClick", function(self)
        local g = ns.db.groupBars
        if self:GetChecked() then
            g.attach = true
            g.attachX = ns.GROUPBAR_DEFAULT_X -- ticking resets to default relation
            g.attachY = ns.GROUPBAR_DEFAULT_Y
            g.attachOffsets = {} -- per-bar offsets reset with it
        else
            ns.CaptureGroupBarPositions() -- unticking keeps them in place
            g.attach = false
        end
        ns.ApplyGroupBarPositions()
        ns.RefreshTracker()
    end)
    local gbAttachLabel = window:CreateFontString(nil, "ARTWORK", "GameFontNormal")
    gbAttachLabel:SetPoint("LEFT", gbAttach, "RIGHT", 2, 0)
    gbAttachLabel:SetText(L["Attach to frames"])
    window.gbAttach = gbAttach
    AddTip(gbAttach, L["Attach to party frames"], L["Stick each bar to its party member frame. With Move together on, dragging any bar adjusts one shared offset for all; off, each bar keeps its own offset."])

    -- link: dragging one bar moves the whole set together (both modes)
    local gbLinked = CreateFrame("CheckButton", nil, window, "UICheckButtonTemplate")
    gbLinked:SetSize(24, 24)
    gbLinked:SetPoint("LEFT", gbAttachLabel, "RIGHT", 4, 0)
    gbLinked:SetScript("OnClick", function(self)
        ns.db.groupBars.linked = self:GetChecked() and true or false
        -- attached bars snap between shared and per-bar offsets
        ns.ApplyGroupBarPositions()
    end)
    local gbLinkedLabel = window:CreateFontString(nil, "ARTWORK", "GameFontNormal")
    gbLinkedLabel:SetPoint("LEFT", gbLinked, "RIGHT", 2, 0)
    gbLinkedLabel:SetText(L["Move together"])
    window.gbLinked = gbLinked
    AddTip(gbLinked, L["Move together"], L["Dragging one bar moves the whole set by the same distance. Untick to position each bar individually - also while attached."])

    -- fake party frames as positioning targets while solo
    local gbDummy = CreateFrame("CheckButton", nil, window, "UICheckButtonTemplate")
    gbDummy:SetSize(24, 24)
    gbDummy:SetPoint("LEFT", gbLinkedLabel, "RIGHT", 4, 0)
    gbDummy:SetScript("OnClick", function(self)
        ns.SetDummyPartyFrames(self:GetChecked())
    end)
    local gbDummyLabel = window:CreateFontString(nil, "ARTWORK", "GameFontNormal")
    gbDummyLabel:SetPoint("LEFT", gbDummy, "RIGHT", 2, 0)
    gbDummyLabel:SetText(L["Dummies"])
    window.gbDummy = gbDummy
    AddTip(gbDummy, L["Dummy frames"], L["Show fake party frames as positioning targets. They copy your real party-frame layout once it has been seen (grouped or Edit Mode open)."])

    -- US-57: what the bars may do while you are FIGHTING. Both on by
    -- default - topping yourself up mid-pull is half the point of a
    -- clickable bar - and here for people who would rather not risk a
    -- misclick while tanking.
    local sepClick = window:CreateTexture(nil, "ARTWORK")
    sepClick:SetPoint("TOPLEFT", 12, -184)
    sepClick:SetPoint("TOPRIGHT", -12, -184)
    sepClick:SetHeight(1)
    sepClick:SetColorTexture(1, 1, 1, 0.18)

    local clickLabel = window:CreateFontString(nil, "ARTWORK", "GameFontNormal")
    clickLabel:SetPoint("TOPLEFT", 14, -194)
    clickLabel:SetText(L["Allow in combat:"])

    local ccCast = CreateFrame("CheckButton", nil, window, "UICheckButtonTemplate")
    ccCast:SetSize(24, 24)
    ccCast:SetPoint("LEFT", clickLabel, "RIGHT", 10, 0)
    ccCast:SetScript("OnClick", function(self)
        ns.db.combatCast = self:GetChecked() and true or false
        ns.RefreshTracker() -- re-arms the overlays right away when out of combat
    end)
    local ccCastLabel = window:CreateFontString(nil, "ARTWORK", "GameFontNormal")
    ccCastLabel:SetPoint("LEFT", ccCast, "RIGHT", 2, 0)
    ccCastLabel:SetText(L["Buffing"])
    window.ccCast = ccCast
    AddTip(ccCast, L["Buffing in combat"], L["Let the icons cast on you and on your party members while you are in combat. Untick to make the bars click-through during a fight. Changed mid-fight, it applies from the next one."])

    local ccDismiss = CreateFrame("CheckButton", nil, window, "UICheckButtonTemplate")
    ccDismiss:SetSize(24, 24)
    ccDismiss:SetPoint("LEFT", ccCastLabel, "RIGHT", 16, 0)
    ccDismiss:SetScript("OnClick", function(self)
        ns.db.combatDismiss = self:GetChecked() and true or false
    end)
    local ccDismissLabel = window:CreateFontString(nil, "ARTWORK", "GameFontNormal")
    ccDismissLabel:SetPoint("LEFT", ccDismiss, "RIGHT", 2, 0)
    ccDismissLabel:SetText(L["Dismissing"])
    window.ccDismiss = ccDismiss
    AddTip(ccDismiss, L["Dismissing in combat"], L["Let the right-click dismiss menu open on incoming-buff icons while you are in combat. Asking for a rebuff in party chat is never blocked."])
    -- WoW Forever: icons never cast (ns.ClicksEnabled), so "Buffing" has
    -- nothing to allow - drop it and let Dismissing take its place
    if ns.isForever then
        ccCast:Hide()
        ccCastLabel:Hide()
        ccDismiss:ClearAllPoints()
        ccDismiss:SetPoint("LEFT", clickLabel, "RIGHT", 10, 0)
    end

    -- rebuff request templates (US-23), framed by separators: one for a
    -- buff already gone, one for a buff still up but running out - the
    -- old single message called an expiring buff "missing", which was
    -- plain wrong (feedback 2026-08-28)
    local sepTop = window:CreateTexture(nil, "ARTWORK")
    sepTop:SetPoint("TOPLEFT", 12, -220)
    sepTop:SetPoint("TOPRIGHT", -12, -220)
    sepTop:SetHeight(1)
    sepTop:SetColorTexture(1, 1, 1, 0.18)

    local askLabel = window:CreateFontString(nil, "ARTWORK", "GameFontNormal")
    askLabel:SetPoint("TOPLEFT", 14, -228)
    askLabel:SetText(L["Ask messages:"])

    local function askTip(self)
        GameTooltip:SetOwner(self, "ANCHOR_RIGHT")
        GameTooltip:SetText(L["Rebuff request"])
        GameTooltip:AddLine(L["Sent to party chat when you click an incoming-buff icon."], 1, 1, 1, true)
        GameTooltip:AddLine(L["The first message asks for a buff that is already gone, the second warns about one that is still up but about to run out."], 1, 1, 1, true)
        GameTooltip:AddLine("{buff} - " .. L["the missing buff's name"], 0.8, 0.8, 0.8)
        GameTooltip:AddLine("{player} - " .. L["a provider who has not buffed you yet"], 0.8, 0.8, 0.8)
        GameTooltip:AddLine("{class} - " .. L["the providing class"], 0.8, 0.8, 0.8)
        GameTooltip:AddLine("{time} - " .. L["time left on the clicked buff"], 0.8, 0.8, 0.8)
        GameTooltip:Show()
    end

    -- a labeled template box; commit on Enter/focus-loss, empty = default
    local function AskBox(y, labelText, field, default)
        local lbl = window:CreateFontString(nil, "ARTWORK", "GameFontNormalSmall")
        lbl:SetPoint("TOPLEFT", 18, y - 5)
        lbl:SetText(labelText)
        local box = CreateFrame("EditBox", nil, window, "InputBoxTemplate")
        box:SetHeight(20)
        box:SetPoint("TOPLEFT", 96, y)
        box:SetPoint("TOPRIGHT", -14, y)
        box:SetAutoFocus(false)
        box:SetMaxLetters(200)
        box.field, box.default = field, default
        local function commit()
            local text = (box:GetText() or ""):match("^%s*(.-)%s*$")
            if text == "" then text = default end
            ns.db[field] = text
            box:SetText(text)
            box:ClearFocus()
        end
        box:SetScript("OnEnterPressed", commit)
        box:SetScript("OnEditFocusLost", commit)
        -- tag buttons insert into whichever box was edited last
        box:SetScript("OnEditFocusGained", function() window.lastAskBox = box end)
        box:SetScript("OnEnter", askTip)
        box:SetScript("OnLeave", function() GameTooltip:Hide() end)
        return box
    end
    local askBox = AskBox(-250, L["Missing:"], "askMessage", ns.DEFAULT_ASK)
    local askBox2 = AskBox(-276, L["Expiring:"], "askMessageExpiring", ns.DEFAULT_ASK_EXPIRING)
    window.askBox, window.askBox2 = askBox, askBox2

    local sepBottom = window:CreateTexture(nil, "ARTWORK")
    sepBottom:SetPoint("TOPLEFT", 12, -302)
    sepBottom:SetPoint("TOPRIGHT", -12, -302)
    sepBottom:SetHeight(1)
    sepBottom:SetColorTexture(1, 1, 1, 0.18)

    -- one insert-button per tag, in the label row: inserts at the cursor,
    -- auto-prepending a space unless the char before the cursor is one
    local function InsertTag(tag)
        local box = window.lastAskBox or askBox
        local pos = box:GetCursorPosition() or 0
        local text = box:GetText() or ""
        local prev = pos > 0 and text:sub(pos, pos) or ""
        if prev ~= "" and prev ~= " " then tag = " " .. tag end
        box:Insert(tag)
        ns.db[box.field] = box:GetText()
        box:SetFocus()
    end
    local anchor = askLabel
    for _, tag in ipairs({ "{buff}", "{player}", "{class}", "{time}" }) do
        local btn = CreateFrame("Button", nil, window, "UIPanelButtonTemplate")
        btn:SetSize(tag == "{player}" and 62 or 54, 20)
        btn:SetPoint("LEFT", anchor, "RIGHT", tag == "{buff}" and 12 or 4, 0)
        btn:SetText(tag)
        btn:SetScript("OnClick", function() InsertTag(tag) end)
        anchor = btn
    end

    -- restore the stock messages after accidental edits
    local resetAsk = CreateFrame("Button", nil, window, "UIPanelButtonTemplate")
    resetAsk:SetSize(64, 20)
    resetAsk:SetPoint("LEFT", anchor, "RIGHT", 10, 0)
    resetAsk:SetText(L["Default"])
    resetAsk:SetScript("OnClick", function()
        ns.db.askMessage = ns.DEFAULT_ASK
        ns.db.askMessageExpiring = ns.DEFAULT_ASK_EXPIRING
        askBox:SetText(ns.DEFAULT_ASK)
        askBox:ClearFocus()
        askBox2:SetText(ns.DEFAULT_ASK_EXPIRING)
        askBox2:ClearFocus()
    end)

    -- column headers: PURE labels - the track/bounce masters live on the
    -- section headers instead (a global master floating between sections
    -- read as ambiguous, and its checkbox misaligned with the column)
    local hdrTrack = window:CreateFontString(nil, "ARTWORK", "GameFontNormalSmall")
    hdrTrack:SetPoint("TOPLEFT", 16, -314)
    hdrTrack:SetText(L["Track"])

    local hdrBuff = window:CreateFontString(nil, "ARTWORK", "GameFontNormalSmall")
    hdrBuff:SetPoint("TOPLEFT", 66, -314)
    hdrBuff:SetText(L["Buff"])

    local hdrBounce = window:CreateFontString(nil, "ARTWORK", "GameFontNormalSmall")
    hdrBounce:SetPoint("TOPLEFT", COL_BOUNCE + 8, -314)
    hdrBounce:SetText(L["Bounce"])

    local hdrGroup = window:CreateFontString(nil, "ARTWORK", "GameFontNormalSmall")
    hdrGroup:SetPoint("TOPLEFT", COL_GROUP + 12, -314)
    hdrGroup:SetText(L["Grp"])

    local hdrCombat = window:CreateFontString(nil, "ARTWORK", "GameFontNormalSmall")
    hdrCombat:SetPoint("TOPLEFT", COL_COMBAT + 12, -314)
    hdrCombat:SetText(L["Check when & where"])

    local hdrWarn = window:CreateFontString(nil, "ARTWORK", "GameFontNormalSmall")
    hdrWarn:SetPoint("TOPLEFT", COL_WARN + 8, -314)
    hdrWarn:SetText(L["Warn at (s)"])

    -- list ----------------------------------------------------------------
    local scroll = CreateFrame("ScrollFrame", "UnbuffedScroll", window, "UIPanelScrollFrameTemplate")
    scroll:SetPoint("TOPLEFT", 10, -330)
    scroll:SetPoint("BOTTOMRIGHT", -30, 12)

    content = CreateFrame("Frame", nil, scroll)
    content:SetSize(565, 1)
    scroll:SetScrollChild(content)

    window.empty = window:CreateFontString(nil, "ARTWORK", "GameFontDisable")
    window.empty:SetPoint("TOP", 0, -352)
    window.empty:SetText(L["No trackable buffs for your class."])
    window.empty:Hide()

    -- everything reflecting ns.db, re-read on show AND after a profile
    -- switch/copy repoints ns.db under the open window
    SyncControls = function()
        sizeBox:SetText(tostring(ns.db.container.size))
        spaceBox:SetText(tostring(ns.db.container.spacing))
        askBox:SetText(ns.db.askMessage or ns.DEFAULT_ASK)
        askBox2:SetText(ns.db.askMessageExpiring or ns.DEFAULT_ASK_EXPIRING)
        attach:SetChecked(ns.db.container.attach == "player")
        gbAttach:SetChecked(ns.db.groupBars.attach and true or false)
        gbLinked:SetChecked(ns.db.groupBars.linked and true or false)
        gbDummy:SetChecked(ns.dummyParty and true or false)
        gbPreview:SetChecked(ns.testModeGroup and true or false)
        ccCast:SetChecked(ns.CombatCastAllowed())
        ccDismiss:SetChecked(ns.CombatDismissAllowed())
        profChar:SetChecked(ns.CharProfileActive())
        copyBtn:SetEnabled(ns.CharProfileActive())
        RefreshWindow()
    end

    window:SetScript("OnShow", function()
        -- Safecall: OnShow errors don't propagate to the caller, they just
        -- silently abort - surface them in chat instead
        ns.Safecall(SyncControls)
    end)
    window:SetScript("OnHide", function()
        -- leaving config mode always re-locks and ends previews + dummies
        ns.testMode = false
        ns.testModeGroup = false
        ns.SetUnlocked(false)
        if ns.SetDummyPartyFrames then ns.SetDummyPartyFrames(false) end
        unlock:SetChecked(false)
        preview:SetChecked(false)
        gbDummy:SetChecked(false)
        gbPreview:SetChecked(false)
        ns.RefreshTracker()
    end)
    window:Hide() -- frames start shown; OnShow handles the real opening
end

-- per-buff target-class matrix (right-click on a Grp checkbox); the same
-- cfg.classes overrides will drive paladin blessing assignments later
local classMenu
function ns.ShowTargetClassMenu(entry)
    classMenu = classMenu or CreateFrame("Frame", "UnbuffedClassMenu", UIParent, "UIDropDownMenuTemplate")
    UIDropDownMenu_Initialize(classMenu, function()
        local cfg = ns.GetEntryConfig(entry.key)
        local info = UIDropDownMenu_CreateInfo()
        info.isTitle = true
        info.notCheckable = true
        info.text = format(L["Buff %s on:"], entry.primaryName)
        UIDropDownMenu_AddButton(info)


        for _, token in ipairs(ns.CLASS_ORDER) do
            info = UIDropDownMenu_CreateInfo()
            local cc = RAID_CLASS_COLORS and RAID_CLASS_COLORS[token]
            local cname = (LOCALIZED_CLASS_NAMES_MALE and LOCALIZED_CLASS_NAMES_MALE[token]) or token
            info.text = format("|c%s%s|r", cc and cc.colorStr or "ffffffff", cname)
            info.isNotRadio = true
            info.keepShownOnClick = true
            info.checked = function() return ns.TargetAllowed(entry, cfg, token) end
            info.func = function()
                cfg.classes = cfg.classes or {}
                cfg.classes[token] = not ns.TargetAllowed(entry, cfg, token)
                ns.RefreshTracker()
            end
            UIDropDownMenu_AddButton(info)
        end

        info = UIDropDownMenu_CreateInfo()
        info.notCheckable = true
        info.text = L["Reset to defaults"]
        info.func = function()
            cfg.classes = nil
            ns.RefreshTracker()
        end
        UIDropDownMenu_AddButton(info)
    end, "MENU")
    ToggleDropDownMenu(1, nil, classMenu, "cursor", 0, 0)
end

function ns.RefreshWindowIfShown()
    if window and window:IsShown() then RefreshWindow() end
end

local function ToggleWindow()
    ns.Safecall(function()
        if not window then BuildWindow() end
        if window:IsShown() then
            window:Hide()
        else
            window:Show()
        end
    end)
end

-- /unbuffed debug: tracker internals, for bug reports
local function PrintDebug()
    local tracked = 0
    for _, entry in ipairs(ns.entries) do
        if ns.GetEntryConfig(entry.key).track then tracked = tracked + 1 end
    end
    print(format("Unbuffed: class=%s entries=%d tracked=%d ticker=%s inCombat=%s testMode=%s",
        tostring(ns.playerClass), #ns.entries, tracked,
        tostring(ns.ticker ~= nil), tostring(ns.inCombat), tostring(ns.testMode)))
    -- which API family is live, and whether the client is hiding aura data
    -- right now (WoW Forever does for the length of every fight)
    print(format("Unbuffed: icons=%s", ns.ClicksEnabled() and "clickable" or "display only"))
    print(format("Unbuffed: client=%s (toc %s) aurasSecret=%s frozenSnapshot=%s",
        ns.isForever and "Forever" or (ns.isTBC and "TBC" or "Era"),
        tostring(GetBuildInfo and select(4, GetBuildInfo()) or "?"),
        tostring(ns.api.AurasSecret()), tostring(ns.aurasFrozen or false)))
    if ns.failedEvents then
        print("Unbuffed: FAILED event registrations: " .. table.concat(ns.failedEvents, ", "))
    end
    local log = UnbuffedDB and UnbuffedDB.errorLog
    if log and #log > 0 then
        print(format("Unbuffed: %d distinct error(s) logged - /unbuffed errors", #log))
    end
    for _, slot in ipairs({ "mh", "oh" }) do
        print(format("  weapon enchants %s: %s", slot, ns.api.DescribeWeaponEnchants(slot)))
    end
    if ns.PartyAnchorFrame then
        for i = 1, 4 do
            local _, frameName = ns.PartyAnchorFrame(i)
            print(format("  party%d anchor frame: %s", i, frameName or "NONE FOUND"))
        end
    end
    for _, v in ipairs(ns.ComputeVisible(GetTime())) do
        print(format("  visible: %s - %s%s", v.entry.primaryName, v.state,
            v.remaining and format(" (%ds left)", v.remaining) or ""))
    end
end

-- /unbuffed errors [clear]: the error log kept by ns.Safecall (Core.lua)
local function PrintErrors(clear)
    local log = UnbuffedDB and UnbuffedDB.errorLog
    if clear then
        if UnbuffedDB then UnbuffedDB.errorLog = nil end
        print("Unbuffed: error log cleared.")
        return
    end
    if not log or #log == 0 then
        print("Unbuffed: no errors logged.")
        return
    end
    for i, e in ipairs(log) do
        print(format("Unbuffed error %d (x%d, %s): %s", i, e.count or 1, tostring(e.first), e.msg))
    end
    print("Unbuffed: full stacks are in SavedVariables (UnbuffedDB.errorLog); '/unbuffed errors clear' empties it.")
end

-- /unbuffed adebug: what the client lets us read of my buffs right now,
-- and what the tracker makes of it (Forever aura secrecy diagnostics).
-- The report goes to the diagnostics log (ns.DebugLog), the chat only
-- gets one line - a full report per call flooded it.
local function out(line) ns.DebugLog(line) end

local function PrintAuraDebug(unit)
    unit = (unit and unit ~= "") and unit or "player"
    if unit ~= "player" and not unit:find("^party[1-4]$") then
        print("Unbuffed: adebug takes player or party1 .. party4")
        return
    end
    if not UnitExists(unit) then
        print("Unbuffed: " .. unit .. " does not exist")
        return
    end
    print("Unbuffed: aura report for " .. unit .. " written to the log - /reload saves it to disk.")
    local lines, total, complete = ns.api.DescribeBuffs(unit)
    out(format("Unbuffed aura scan %s (%s): aurasSecret=%s readable=%d instances=%s complete=%s",
        unit, tostring(ns.api.UnitNameSafe(unit)), tostring(ns.api.AurasSecret()), #lines,
        tostring(total or "n/a"), tostring(complete)))
    for _, l in ipairs(lines) do out("  read: " .. l) end
    if unit ~= "player" then
        -- the gates ComputeGroupVisible / the "in range" rule apply
        local okR, inRange, checked = pcall(UnitInRange, unit)
        local okD, distSq, dChecked = pcall(UnitDistanceSquared or error, unit)
        out(format("  gates: connected=%s dead=%s visible=%s samePhase=%s nearby=%s inMyInstance=%s",
            tostring(UnitIsConnected(unit)), tostring(UnitIsDeadOrGhost(unit)),
            tostring(UnitIsVisible and UnitIsVisible(unit)), tostring(ns.api.UnitSamePhase(unit)),
            tostring(ns.api.UnitNearby(unit)), tostring(ns.api.UnitInMyInstance(unit))))
        local getMap = C_Map and C_Map.GetBestMapForUnit
        local okM1, myMap = pcall(getMap or error, "player")
        local okM2, theirMap = pcall(getMap or error, unit)
        local function show(ok, v)
            if not ok then return "n/a" end
            return ns.api.IsSecret(v) and "SECRET" or tostring(v)
        end
        out(format("  map: mine %s, theirs %s, instance %s", show(okM1, myMap), show(okM2, theirMap),
            tostring(IsInInstance and IsInInstance() or false)))
        out(format("  range: UnitInRange %s, UnitDistanceSquared %s",
            okR and ((ns.api.IsSecret(inRange) or ns.api.IsSecret(checked)) and "SECRET"
                or (tostring(inRange) .. "/" .. tostring(checked))) or "n/a",
            okD and ((ns.api.IsSecret(distSq) or ns.api.IsSecret(dChecked)) and "SECRET"
                or format("%s yd/%s", type(distSq) == "number" and format("%.0f", math.sqrt(distSq)) or "?",
                    tostring(dChecked))) or "n/a"))
        local near, source, yards = ns.api.UnitRange(unit)
        out(format("  range verdict: %s via %s%s", near and "near" or "far", source,
            yards and (yards == math.huge and " (other continent/instance)" or format(" (%.0f yd)", yards)) or ""))
        local i = tonumber(unit:match("%d"))
        local member = ns.ComputeGroupVisible(GetTime())[i]
        if not member then
            out("  bar: NONE (no data for this member right now)")
        else
            local names = {}
            for _, v in ipairs(member.list) do names[#names + 1] = v.entry.primaryName .. "=" .. v.state end
            out("  bar: " .. (#names > 0 and table.concat(names, ", ") or "nothing missing"))
        end
    end
    local auras, frozen = ns.ScanUnitAuras(unit, GetTime())
    if not auras then
        out("  tracker: UNKNOWN (never readable since login)")
        return
    end
    for name, a in pairs(auras) do
        out(format("  tracker: %s - %s%s", name,
            a.remaining and format("%.0fs left", a.remaining) or "no timer",
            a.instanceID and "" or " (not pinned to an instance)"))
    end
    out("  tracker frozen=" .. tostring(frozen))
    if unit == "player" then
        for _, l in ipairs(ns.ExplainOwnEntries(GetTime())) do out("  " .. l) end
        if ns.DescribeIcons then
            for _, l in ipairs(ns.DescribeIcons()) do out("  " .. l) end
        end
    end
end

-- /unbuffed linktest: which spell links survive a chat message? A test icon
-- (works solo) that sends on click - /p in a group, else /s - and reports
-- what comes back. Every left-click sends the NEXT way of writing the link,
-- ctrl-left puts that one into the chat box instead (sent by hand with
-- Enter), right-click sends plain text. While the icon is up, every chat
-- line of mine that holds a link is shown raw too, so a link inserted from
-- the spellbook can be compared with ours.
local function LinkTestSpell() return ns.playerClass == "PRIEST" and 1126 or 1243 end
local linkTest

local function Raw(text) -- escape codes readable in chat, not rendered
    if ns.api.IsSecret(text) then return "<secret>" end
    return (tostring(text):gsub("|", "||"))
end

local function LinkTestReport(line)
    print("|cff66ccffUnbuffed linktest:|r " .. line)
    ns.DebugLog("linktest: " .. line)
end

-- the client's own spellbook link of one of my spells (what shift-click uses)
local function OwnBookLink()
    local names = ns.api.SpellbookNames()
    local first
    for name in pairs(names) do
        if not first or name < first then first = name end
    end
    if not first then return nil end
    if C_SpellBook and C_SpellBook.GetSpellBookItemLink then
        return C_SpellBook.GetSpellBookItemLink(names[first],
            Enum and Enum.SpellBookSpellBank and Enum.SpellBookSpellBank.Player or 0)
    end
    return GetSpellLink and (GetSpellLink(names[first], BOOKTYPE_SPELL or "spell"))
end

local function Handmade(data)
    local id = LinkTestSpell()
    return format("|cff71d5ff|Hspell:%s|h[%s]|h|r", format(data, id), ns.api.GetSpellName(id) or "?")
end

local LINK_VARIANTS = {
    { "1/5 own spell, spellbook link", OwnBookLink },
    { "2/5 other class, client link", function() return ns.api.GetSpellLink(LinkTestSpell()) end },
    { "3/5 other class, no rank in the name", function() return Handmade("%d:0") end },
    { "4/5 other class, no rank, short link", function() return Handmade("%d") end },
    { "5/5 other class, client link, no text around it",
        function() return ns.api.GetSpellLink(LinkTestSpell()) end, bare = true },
}

local function LinkTestSend(button)
    local kind, text, prefix = "plain text", nil, "Unbuffed test: "
    if button == "RightButton" then
        text = ns.api.GetSpellName(LinkTestSpell())
    else
        linkTest.step = (linkTest.step or 0) % #LINK_VARIANTS + 1
        local v = LINK_VARIANTS[linkTest.step]
        kind, text = v[1], v[2]()
        if v.bare then prefix = "" end
    end
    if not text or ns.api.IsSecret(text) then
        LinkTestReport(kind .. ": the client returned no text")
        return
    end

    local channel = IsInGroup() and "PARTY" or "SAY"
    local try = { kind = kind }
    linkTest.pending = try
    if button ~= "RightButton" and IsControlKeyDown and IsControlKeyDown() then
        -- no timeout: the echo is reported whenever the player presses Enter
        try.kind = kind .. ", by hand"
        local open = (ChatFrameUtil and ChatFrameUtil.OpenChat) or ChatFrame_OpenChat
        if not open then LinkTestReport("cannot open the chat box"); return end
        LinkTestReport(try.kind .. " - press Enter to send: " .. Raw(text))
        open((channel == "PARTY" and "/p " or "/s ") .. prefix .. text)
        return
    end
    LinkTestReport(format("%s via %s: %s", kind, channel, Raw(text)))
    local ok, err = pcall(SendChatMessage, prefix .. text, channel)
    if not ok then
        linkTest.pending = nil
        LinkTestReport("SendChatMessage ERROR: " .. Raw(err))
        return
    end
    C_Timer.After(3, function()
        if linkTest.pending ~= try then return end -- answered, or clicked again
        linkTest.pending = nil
        LinkTestReport("|cffff5555NOT DELIVERED|r - no echo within 3 s (" .. kind .. ")")
    end)
end

local function LinkTestEvent(_, event, ...)
    if not linkTest:IsShown() then return end
    local try = linkTest.pending
    if event == "ADDON_ACTION_BLOCKED" or event == "ADDON_ACTION_FORBIDDEN" then
        local addon, func = ...
        if try and addon == ADDON_NAME then LinkTestReport(event .. ": " .. Raw(func)) end
        return
    elseif event == "UI_ERROR_MESSAGE" then
        if try then LinkTestReport("client error: " .. Raw((select(2, ...)))) end
        return
    elseif event == "CHAT_MSG_SYSTEM" then
        if try then LinkTestReport("system message: " .. Raw((...))) end
        return
    end
    local text, guid = (...), (select(12, ...))
    if not ns.api.IsSecret(guid) and guid ~= UnitGUID("player") then return end
    local hidden = ns.api.IsSecret(text)
    if not try then -- typed by the player: show what a working link looks like
        if not hidden and text:find("|H", 1, true) then LinkTestReport("your own link, raw: " .. Raw(text)) end
        return
    end
    linkTest.pending = nil
    if hidden then
        LinkTestReport("delivered, but the client hides the text")
    elseif try.kind == "plain text" then
        LinkTestReport("|cff55ff55delivered|r: " .. Raw(text))
    elseif text:find("|Hspell:", 1, true) then
        LinkTestReport(try.kind .. ": |cff55ff55LINK OK|r: " .. Raw(text))
    else
        LinkTestReport(try.kind .. ": |cffffcc00link STRIPPED|r: " .. Raw(text))
    end
end

local function ToggleLinkTest()
    if linkTest then
        linkTest:SetShown(not linkTest:IsShown())
    else
        linkTest = CreateFrame("Frame", nil, UIParent)
        linkTest:SetSize(56, 56)
        linkTest:SetPoint("CENTER", UIParent, "CENTER", 0, 120)
        linkTest:SetFrameStrata("DIALOG")
        local tex = linkTest:CreateTexture(nil, "ARTWORK")
        tex:SetAllPoints()
        tex:SetTexture(ns.api.GetSpellTexture(LinkTestSpell()))
        linkTest:EnableMouse(true)
        -- OnMouseDown like the real icons: /s needs a real click outdoors
        linkTest:SetScript("OnMouseDown", function(_, button) ns.Safecall(LinkTestSend, button) end)
        linkTest:SetScript("OnEvent", function(...) ns.Safecall(LinkTestEvent, ...) end)
        for _, e in ipairs({ "CHAT_MSG_SAY", "CHAT_MSG_PARTY", "CHAT_MSG_PARTY_LEADER",
            "CHAT_MSG_SYSTEM", "UI_ERROR_MESSAGE", "ADDON_ACTION_BLOCKED", "ADDON_ACTION_FORBIDDEN" }) do
            pcall(linkTest.RegisterEvent, linkTest, e)
        end
    end
    linkTest.pending, linkTest.step = nil, 0
    if linkTest:IsShown() then
        LinkTestReport("left-click 5 times, one link variant each (wait for the result). Ctrl-left = next variant into the chat box, right-click = plain text. /unbuffed linktest hides the icon.")
    end
end

ns.OnLogin(function()
    SLASH_UNBUFFED1 = "/unbuffed"
    SLASH_UNBUFFED2 = "/ubf"
    SlashCmdList["UNBUFFED"] = function(msg)
        msg = (msg or ""):lower():match("^%s*(.-)%s*$")
        if msg == "debug" then
            ns.Safecall(PrintDebug)
        elseif msg == "wdebug" then
            -- US-54 diagnostics: raw GetWeaponEnchantInfo readings to chat
            ns.db.weaponDebug = not ns.db.weaponDebug or nil
            print("Unbuffed: weapon enchant debug " .. (ns.db.weaponDebug and "ON" or "OFF"))
        elseif msg == "clicks" or msg == "clicks on" or msg == "clicks off" then
            -- clickable icons vs. display only (ns.ClicksEnabled in Core.lua);
            -- arming or disarming the secure targets is protected, so the
            -- switch only flips between fights. Not offered on Forever.
            if ns.isForever then
                print("Unbuffed: icons are display only on WoW Forever - click-to-cast is not available there.")
            elseif InCombatLockdown() then
                print("Unbuffed: clickable icons can only be switched out of combat.")
            else
                if msg == "clicks" then
                    ns.db.clickable = not ns.ClicksEnabled()
                else
                    ns.db.clickable = (msg == "clicks on")
                end
                print("Unbuffed: icons are now " .. (ns.ClicksEnabled()
                    and "CLICKABLE (fixed positions during a fight)"
                    or "DISPLAY ONLY (always packed from the first position)"))
                ns.RefreshTracker()
            end
        elseif msg == "errors" or msg == "errors clear" then
            ns.Safecall(PrintErrors, msg == "errors clear")
        elseif msg:find("^adebug") then
            ns.Safecall(PrintAuraDebug, msg:match("^adebug%s*(%S*)$"))
        elseif msg == "cdebug" then
            -- Forever diagnostics: which of my cast events ns.NoteOwnCast
            -- counts or ignores while the client hides auras in combat
            ns.db.castDebug = not ns.db.castDebug or nil
            print("Unbuffed: cast debug " .. (ns.db.castDebug and "ON" or "OFF")
                .. (ns.db.castDebug and " - written to the log, /reload saves it to disk" or ""))
        elseif msg == "linktest" then
            ns.Safecall(ToggleLinkTest)
        elseif msg == "log clear" then
            UnbuffedDB.debugLog = nil
            print("Unbuffed: debug log cleared.")
        else
            ToggleWindow()
        end
    end
end)
