local _, ns = ...
local L = ns.L

-- Display: one movable container; missing/expiring buffs render as icons
-- laid out in the configured grow direction. Each icon's art lives on a
-- child frame that a looping translation animation "bounces" INSIDE the
-- icon's fixed layout slot - neighbors never move, so bouncing works with
-- every grow direction (vertical growth widens the stride, see Stride()).

local container, overlay
local icons = {}
local lastAsk = 0 -- throttle for the party-chat rebuff request

local BOUNCE_FACTOR = 0.35 -- bounce height relative to icon size

local function Stride()
    local c = ns.db.container
    local stride = c.size + c.spacing
    if c.grow == "UP" or c.grow == "DOWN" then
        stride = stride + c.size * BOUNCE_FACTOR
    end
    return stride
end

local function FormatRemaining(sec)
    sec = math.max(0, math.floor(sec + 0.5))
    if sec >= 60 then
        return string.format("%d:%02d", math.floor(sec / 60), sec % 60)
    end
    return tostring(sec)
end
ns.FormatRemaining = FormatRemaining -- shared with GroupBars.lua
ns.BOUNCE_FACTOR = BOUNCE_FACTOR

------------------------------------------------------------------------
-- container
------------------------------------------------------------------------

local function SavePosition()
    local c = ns.db.container
    if c.attach == "player" and PlayerFrame and container.GetLeft then
        -- attached: store the drag result as an offset RELATIVE to the
        -- player frame (screen-space math handles a MoveAny-scaled frame),
        -- then re-anchor - the icons keep following the frame
        local cs = container:GetEffectiveScale() or 1
        local ps = PlayerFrame.GetEffectiveScale and PlayerFrame:GetEffectiveScale() or cs
        local left, bottom = container:GetLeft(), container:GetBottom()
        local pleft, ptop = PlayerFrame:GetLeft(), PlayerFrame:GetTop()
        if left and bottom and pleft and ptop then
            c.attachX = (left * cs - pleft * ps) / cs
            c.attachY = (bottom * cs - ptop * ps) / cs
            ns.ApplyContainerSettings()
            return
        end
    end
    local point, _, _, x, y = container:GetPoint(1)
    c.point, c.x, c.y = point, x, y
end

local function EnsureContainer()
    if container then return end
    container = CreateFrame("Frame", "UnbuffedContainer", UIParent)
    container:SetClampedToScreen(true)
    container:SetMovable(true)

    -- drag overlay, shown while unlocked
    overlay = CreateFrame("Frame", nil, container)
    overlay:SetPoint("CENTER")
    overlay:EnableMouse(true)
    overlay:RegisterForDrag("LeftButton")
    overlay:SetScript("OnDragStart", function() container:StartMoving() end)
    overlay:SetScript("OnDragStop", function()
        container:StopMovingOrSizing()
        SavePosition()
    end)
    overlay.bg = overlay:CreateTexture(nil, "BACKGROUND")
    overlay.bg:SetAllPoints()
    overlay.bg:SetColorTexture(0, 0.6, 0.9, 0.35)
    overlay.label = overlay:CreateFontString(nil, "OVERLAY", "GameFontHighlight")
    overlay.label:SetPoint("CENTER")
    overlay.label:SetNonSpaceWrap(false)
    overlay.label:SetText(L["Unbuffed - drag to move"])
    overlay:Hide()
end

function ns.ApplyContainerSettings()
    EnsureContainer()
    local c = ns.db.container
    container:ClearAllPoints()
    if c.attach == "player" and PlayerFrame then
        -- US-34 (first slice): stick above the player frame, over the name
        -- area right of the portrait; anchoring follows the frame wherever
        -- MoveAny puts it, including scale. Offset is drag-adjustable.
        container:SetPoint("BOTTOMLEFT", PlayerFrame, "TOPLEFT",
            c.attachX or ns.ATTACH_DEFAULT_X, c.attachY or ns.ATTACH_DEFAULT_Y)
    else
        container:SetPoint(c.point, UIParent, c.point, c.x, c.y)
    end
    container:SetSize(c.size, c.size)

    -- the drag bar runs along the grow direction; its START edge sits
    -- exactly where the first icon spawns (left edge for RIGHT grow etc.)
    local len = math.max(c.size * 3 + c.spacing * 2, 140)
    overlay:ClearAllPoints()
    if c.grow == "RIGHT" then
        overlay:SetSize(len, c.size)
        overlay:SetPoint("LEFT", container, "LEFT", 0, 0)
    elseif c.grow == "LEFT" then
        overlay:SetSize(len, c.size)
        overlay:SetPoint("RIGHT", container, "RIGHT", 0, 0)
    elseif c.grow == "UP" then
        overlay:SetSize(c.size, len)
        overlay:SetPoint("BOTTOM", container, "BOTTOM", 0, 0)
    else -- DOWN
        overlay:SetSize(c.size, len)
        overlay:SetPoint("TOP", container, "TOP", 0, 0)
    end
end

function ns.SetUnlocked(unlocked)
    EnsureContainer()
    ns.unlocked = unlocked and true or false
    if ns.unlocked then overlay:Show() else overlay:Hide() end
    if ns.RefreshTracker then ns.RefreshTracker() end -- group bars follow
end

------------------------------------------------------------------------
-- icons
------------------------------------------------------------------------

-- shared by the insecure slot handler (combat) and the secure overlay's
-- PostClick (out of combat): foreign icons ask/menu, own icons cast via
-- the overlay's secure attributes instead
local function HandleIconClick(slot, button)
    if not slot.foreign or not slot.buffName then return end
    if button == "RightButton" then
        ns.ShowForeignIconMenu(slot)
        return
    end
    -- left click: ask the party for a rebuff
    if not (IsInGroup and IsInGroup()) then return end
    local now = GetTime()
    if now - lastAsk < 3 then return end -- click-spam guard
    lastAsk = now
    local entry
    for _, e in ipairs(ns.foreignEntries) do
        if e.key == slot.entryKey then entry = e break end
    end
    if not entry then return end
    -- one ask covers EVERYTHING this class owes me right now
    local names = ns.CollectMissingForProvider(entry.provider)
    if #names == 0 then names = { slot.buffName } end
    SendChatMessage(ns.BuildAskMessage(entry, table.concat(names, ", ")), "PARTY")
end

-- OnUpdate-driven bounce: |sin| gives the classic ball-bounce arc and,
-- unlike an AnimationGroup with BOUNCE looping, never flickers at the
-- reversal point (live-client glitch found 2026-07-23)
local BOUNCE_PERIOD = 0.7
local PULSE_INTERVAL = 15 -- "pulse" mode: a short bounce burst, then this long at rest
local PULSE_BOUNCES = 3   -- arcs per burst

-- pulse mode shares ONE timer across every pulsing icon (container icons
-- and group bars alike): the epoch starts when the first pulsing icon
-- appears - that one still bursts immediately - and every icon that shows
-- up later joins the same rhythm instead of starting its own clock. The
-- epoch dies with the last pulsing icon.
local pulsing, pulseEpoch = {}, nil

local function BounceUpdater(slot)
    local t
    if slot.bounceMode == "pulse" then
        -- a burst of arcs at the start of every interval; flat the rest
        t = (GetTime() - (pulseEpoch or 0)) % PULSE_INTERVAL
        if t >= BOUNCE_PERIOD * PULSE_BOUNCES then
            slot.art:SetPoint("BOTTOM", slot, "BOTTOM", 0, 0)
            return
        end
    else
        t = (GetTime() - (slot.bounceStart or 0)) % BOUNCE_PERIOD
    end
    local y = (slot.bounceHeight or 0) * math.abs(math.sin(t * math.pi / BOUNCE_PERIOD))
    slot.art:SetPoint("BOTTOM", slot, "BOTTOM", 0, y)
end

-- mode: true = bounce constantly, "pulse" = PULSE_BOUNCES arcs every
-- PULSE_INTERVAL seconds on the shared timer, false/nil = still.
-- Takes cfg.bounce verbatim.
local function SetBouncing(slot, height, mode)
    if mode == "pulse" then
        if not next(pulsing) then pulseEpoch = GetTime() end
        pulsing[slot] = true
    else
        pulsing[slot] = nil
        if not next(pulsing) then pulseEpoch = nil end
    end
    if mode then
        slot.bounceStart = slot.bounceStart or GetTime()
        slot.bounceHeight = height
        slot.bounceMode = mode
        slot:SetScript("OnUpdate", BounceUpdater)
    else
        slot:SetScript("OnUpdate", nil)
        slot.bounceStart = nil
        slot.bounceMode = nil
        slot.art:SetPoint("BOTTOM", slot, "BOTTOM", 0, 0)
    end
end
ns.SetBouncing = SetBouncing -- shared with GroupBars.lua

-- detaching from the player frame keeps the current on-screen spot: the
-- attached position is captured into the free coordinates first
function ns.CaptureContainerPosition()
    if not container then return end
    local left, bottom = container:GetLeft(), container:GetBottom()
    if left and bottom then
        local c = ns.db.container
        c.point, c.x, c.y = "BOTTOMLEFT", left, bottom
    end
end

-- right-click menu on incoming-buff icons: mute options for lazy groups
local menuFrame
function ns.ShowForeignIconMenu(slot)
    menuFrame = menuFrame or CreateFrame("Frame", "UnbuffedIconMenu", UIParent, "UIDropDownMenuTemplate")
    local entryKey, buffName, provider = slot.entryKey, slot.buffName, slot.provider
    UIDropDownMenu_Initialize(menuFrame, function()
        local info = UIDropDownMenu_CreateInfo()
        info.isTitle = true
        info.notCheckable = true
        info.text = buffName
        UIDropDownMenu_AddButton(info)

        info = UIDropDownMenu_CreateInfo()
        info.notCheckable = true
        info.text = L["Dismiss for this group"]
        info.func = function()
            ns.dismissed[entryKey] = true
            ns.RefreshTracker()
            if ns.RefreshWindowIfShown then ns.RefreshWindowIfShown() end
            print(format("Unbuffed: %s |cffaaaaaa%s|r", buffName,
                L["dismissed - comes back when you leave the group, or via Restore in /unbuffed."]))
        end
        UIDropDownMenu_AddButton(info)

        if provider then
            local cc = RAID_CLASS_COLORS and RAID_CLASS_COLORS[provider]
            local cname = (LOCALIZED_CLASS_NAMES_MALE and LOCALIZED_CLASS_NAMES_MALE[provider]) or provider
            info = UIDropDownMenu_CreateInfo()
            info.notCheckable = true
            info.text = format(L["Dismiss all %s buffs for this group"],
                format("|c%s%s|r", cc and cc.colorStr or "ffffffff", cname))
            info.func = function()
                local n = 0
                for _, e in ipairs(ns.foreignEntries) do
                    if e.provider == provider and not ns.dismissed[e.key] then
                        ns.dismissed[e.key] = true
                        n = n + 1
                    end
                end
                ns.RefreshTracker()
                if ns.RefreshWindowIfShown then ns.RefreshWindowIfShown() end
                print(format("Unbuffed: %d %s |cffaaaaaa%s|r", n, cname,
                    L["buff(s) dismissed - back when you leave the group, or via Restore in /unbuffed."]))
            end
            UIDropDownMenu_AddButton(info)
        end

        info = UIDropDownMenu_CreateInfo()
        info.notCheckable = true
        info.text = L["Disable ALL incoming buffs"]
        info.func = function()
            ns.ClassDB().foreignEnabled = false
            ns.RefreshTracker()
            print("Unbuffed: " .. L["incoming buffs disabled - re-enable them in /unbuffed."])
        end
        UIDropDownMenu_AddButton(info)
    end, "MENU")
    ToggleDropDownMenu(1, nil, menuFrame, "cursor", 0, 0)
end

local function CreateIcon(index)
    local slot = CreateFrame("Frame", nil, container)

    -- art child = what bounces (texture + countdown text together)
    local art = CreateFrame("Frame", nil, slot)
    art:SetPoint("BOTTOM", slot, "BOTTOM", 0, 0)
    slot.art = art

    art.tex = art:CreateTexture(nil, "ARTWORK")
    art.tex:SetAllPoints()
    art.tex:SetTexCoord(0.08, 0.92, 0.08, 0.92) -- trim default icon border

    art.time = art:CreateFontString(nil, "OVERLAY")
    art.time:SetPoint("CENTER")

    -- top-left corner badge marking INCOMING buffs (small red tab with a
    -- group-of-people pictogram; atlas when the client has it, else the
    -- classic main-assist person icon)
    local badge = CreateFrame("Frame", nil, art)
    badge:SetPoint("TOPLEFT", art, "TOPLEFT", -2, 2)
    badge.bg = badge:CreateTexture(nil, "OVERLAY", nil, 1)
    badge.bg:SetAllPoints()
    badge.bg:SetColorTexture(0.75, 0.1, 0.1, 0.92)
    badge.pic = badge:CreateTexture(nil, "OVERLAY", nil, 2)
    badge.pic:SetPoint("TOPLEFT", 1, -1)
    badge.pic:SetPoint("BOTTOMRIGHT", -1, 1)
    if C_Texture and C_Texture.GetAtlasInfo and C_Texture.GetAtlasInfo("socialqueuing-icon-group") then
        badge.pic:SetAtlas("socialqueuing-icon-group")
    else
        badge.pic:SetTexture("Interface\\GroupFrame\\UI-Group-MainAssistIcon")
    end
    badge:Hide()
    slot.badge = badge

    slot:EnableMouse(true)
    slot:SetScript("OnEnter", function(self)
        if self.spellID then
            GameTooltip:SetOwner(self, "ANCHOR_RIGHT")
            GameTooltip:SetSpellByID(self.spellID)
            if self.foreign then
                GameTooltip:AddLine(L["Click: ask for this buff in party chat"], 0.6, 0.9, 0.6)
                GameTooltip:AddLine(L["Right-click: dismiss options"], 0.6, 0.9, 0.6)
            end
            GameTooltip:Show()
        end
    end)
    slot:SetScript("OnLeave", function() GameTooltip:Hide() end)
    slot:SetScript("OnMouseDown", function(self, button)
        HandleIconClick(self, button)
    end)

    icons[index] = slot
    return slot
end

-- US-52 (own buffs): a SecureActionButton overlay casts the shown buff on
-- yourself. Secure frames cannot be touched in combat, so: created and
-- configured OUT of combat only, and a visibility state driver hides the
-- overlay during combat entirely (stale attributes can never miscast; in
-- combat the insecure slot handler below it takes over the clicks).
local function EnsureOverlay(slot)
    if slot.secure then return slot.secure end
    if InCombatLockdown() then return nil end
    local b = CreateFrame("Button", nil, slot.art, "SecureActionButtonTemplate")
    b:SetAllPoints(slot.art)
    b:RegisterForClicks("AnyUp")
    b:SetAttribute("type", "spell")
    b:SetAttribute("unit", "player") -- always buff MYSELF, not my target
    if RegisterStateDriver then
        RegisterStateDriver(b, "visibility", "[combat] hide; show")
    end
    b:SetScript("PostClick", function(_, button)
        HandleIconClick(slot, button) -- foreign ask/menu path
    end)
    b:SetScript("OnEnter", function(self)
        if slot.spellID then
            GameTooltip:SetOwner(self, "ANCHOR_RIGHT")
            GameTooltip:SetSpellByID(slot.spellID)
            if slot.foreign then
                GameTooltip:AddLine(L["Click: ask for this buff in party chat"], 0.6, 0.9, 0.6)
                GameTooltip:AddLine(L["Right-click: dismiss options"], 0.6, 0.9, 0.6)
            else
                GameTooltip:AddLine(L["Click: cast it on yourself (out of combat)"], 0.6, 0.9, 0.6)
            end
            GameTooltip:Show()
        end
    end)
    b:SetScript("OnLeave", function() GameTooltip:Hide() end)
    slot.secure = b
    return b
end

local function PositionIcon(slot, index)
    local c = ns.db.container
    local off = (index - 1) * Stride()
    slot:SetSize(c.size, c.size)
    slot:ClearAllPoints()
    if c.grow == "RIGHT" then
        slot:SetPoint("LEFT", container, "LEFT", off, 0)
    elseif c.grow == "LEFT" then
        slot:SetPoint("RIGHT", container, "RIGHT", -off, 0)
    elseif c.grow == "UP" then
        slot:SetPoint("BOTTOM", container, "BOTTOM", 0, off)
    else -- DOWN
        slot:SetPoint("TOP", container, "TOP", 0, -off)
    end
end

-- visible: ordered list from Tracker.ComputeVisible()
function ns.UpdateDisplay(visible)
    EnsureContainer()
    local c = ns.db.container
    for i, v in ipairs(visible) do
        local slot = icons[i] or CreateIcon(i)
        PositionIcon(slot, i)
        slot.art:SetSize(c.size, c.size)
        slot.spellID = v.spellID or v.entry.key
        slot.entryKey = v.entry.key
        slot.provider = v.entry.provider
        slot.foreign = v.foreign or nil
        slot.buffName = GetSpellInfo(slot.spellID) or v.entry.primaryName
        -- secure cast overlay: attributes may only change out of combat
        -- (in combat it is state-driver-hidden anyway)
        if not InCombatLockdown() then
            local overlay = EnsureOverlay(slot)
            if overlay then
                overlay:SetAttribute("spell", (not v.foreign) and slot.buffName or nil)
            end
        end
        slot.art.tex:SetTexture(v.icon or v.entry.icon)
        slot.art.time:SetFont(STANDARD_TEXT_FONT, math.max(10, c.size * 0.4), "OUTLINE")
        local b = math.max(10, math.floor(c.size * 0.38))
        slot.badge:SetSize(b, b)
        if v.foreign then slot.badge:Show() else slot.badge:Hide() end
        if v.state == "expiring" and v.remaining then
            slot.art.time:SetText(FormatRemaining(v.remaining))
            slot.art.time:SetTextColor(1, 0.9, 0.2)
        else
            slot.art.time:SetText("")
        end
        SetBouncing(slot, c.size * BOUNCE_FACTOR, v.cfg.bounce)
        slot:Show()
    end
    for i = #visible + 1, #icons do
        SetBouncing(icons[i], 0, false)
        icons[i]:Hide()
    end
end

ns.OnInit(function()
    ns.ApplyContainerSettings()
end)
