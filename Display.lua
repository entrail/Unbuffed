local _, ns = ...
local L = ns.L

-- Display: one movable container; missing/expiring buffs render as icons
-- laid out in the configured grow direction. Each icon's art lives on a
-- child frame that a looping translation animation "bounces" INSIDE the
-- icon's fixed layout slot - neighbors never move, so bouncing works with
-- every grow direction (vertical growth widens the stride, see Stride()).

local container, overlay
local icons, iconCount = {}, 0
local lastAsk = 0 -- throttle for the party-chat rebuff request

-- Spell links in the party ask (1.10.0) are OFF: with a link in the text
-- the ask no longer reached the chat (user report 2026-12-23; the same
-- symptom is reported for WoW Forever on the Blizzard forums, topic
-- 2418159: the link prints fine locally, SendChatMessage does not deliver
-- it). Do not switch back on without seeing a linked ask arrive in game -
-- the test mock accepts any text.
local ASK_WITH_LINKS = false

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

-- shared by the icon's own mouse handler and the click target's PostClick:
-- foreign icons ask/menu, own icons cast through the target's secure
-- attributes instead
local function HandleIconClick(slot, button)
    if not slot.foreign or not slot.buffName then return end
    if button == "RightButton" then
        -- dismissing is a config change; the option can hold it out of a fight
        if ns.DismissAllowedNow() then ns.ShowForeignIconMenu(slot) end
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
    -- one ask covers everything this class owes me IN THE SAME STATE: a
    -- missing click asks for the gone ones, an expiring click warns about
    -- the ones still ticking down ({time} = the clicked icon's countdown)
    local state = slot.buffState == "expiring" and "expiring" or "missing"
    local names, links = ns.CollectMissingForProvider(entry.provider, nil, state)
    if #names == 0 then
        names = { ns.AskBuffName(entry, slot.spellID) }
        links = { ns.api.GetSpellLink(ns.AskLinkSpellID(entry, slot.spellID)) or slot.buffName }
    end
    if not ASK_WITH_LINKS then links = nil end -- BuildAskText: plain names
    SendChatMessage(ns.BuildAskText(entry, names, links, state, slot.remaining), "PARTY")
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
    if not ns.DismissAllowedNow() then return end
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

-- Buff tooltip anchored at a slot. The entry identity is the RANK-1 spell
-- id, so SetSpellByID would claim "Rank 1" forever; when the spell is in MY
-- book, the book slot (always the highest known rank, see SpellbookNames)
-- shows the rank a click would actually cast. Foreign buffs keep the id
-- fallback - another player's rank is unknowable. Shared with GroupBars.lua.
function ns.SetBuffTooltip(anchor, spellID)
    GameTooltip:SetOwner(anchor, "ANCHOR_RIGHT")
    local name = ns.api.GetSpellName(spellID)
    local slot = name and ns.bookSlots and ns.bookSlots[name]
    -- the book-slot tooltip takes a different second argument per client
    -- (Compat.lua); false = not available, fall back to the plain id
    if not (slot and ns.api.SetSpellBookTooltip(GameTooltip, slot)) then
        GameTooltip:SetSpellByID(spellID)
    end
end

-- Forever hides aura data for the length of a fight (see ns.ScanUnitAuras in
-- Tracker.lua); say so, or a buff that was dispelled mid-fight and still
-- shows no icon looks like a bug
local function AddFrozenHint()
    if ns.aurasFrozen then
        GameTooltip:AddLine(L["In combat the game hides buffs from addons: showing the state from before the fight."],
            0.7, 0.7, 0.7, true)
    end
end
ns.AddFrozenHint = AddFrozenHint -- shared with GroupBars.lua

-- A click on one of OUR targets names the unit the cast goes to - the one
-- thing ns.NoteOwnCast cannot learn from the cast event itself. Plain
-- bookkeeping, so it is legal from an insecure PostClick mid-fight.
function ns.NoteClick(entryKey, unit)
    if entryKey then
        ns.pendingClick = { key = entryKey, unit = unit, t = GetTime() }
    end
end

-- the click hints under a tooltip; "(out of combat)" only shows up when
-- the matching combat option is actually off (US-57)
local function AddClickHints(slot)
    if slot.foreign then
        GameTooltip:AddLine(L["Click: ask for this buff in party chat"], 0.6, 0.9, 0.6)
        GameTooltip:AddLine(ns.CombatDismissAllowed()
            and L["Right-click: dismiss options"]
            or L["Right-click: dismiss options (out of combat)"], 0.6, 0.9, 0.6)
    elseif not ns.ClicksEnabled() or slot.consumable then
        -- display-only icons (the WoW Forever default), food: nothing to promise
    elseif slot.weapon then
        -- US-54: imbues/poisons go onto the weapon, not onto the player
        GameTooltip:AddLine(ns.CombatCastAllowed()
            and L["Click: apply it to your weapon"]
            or L["Click: apply it to your weapon (out of combat)"], 0.6, 0.9, 0.6)
    else
        GameTooltip:AddLine(ns.CombatCastAllowed()
            and L["Click: cast it on yourself"]
            or L["Click: cast it on yourself (out of combat)"], 0.6, 0.9, 0.6)
    end
    AddFrozenHint()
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
            ns.SetBuffTooltip(self, self.spellID)
            AddClickHints(self)
            GameTooltip:Show()
        end
    end)
    slot:SetScript("OnLeave", function() GameTooltip:Hide() end)
    slot:SetScript("OnMouseDown", function(self, button)
        HandleIconClick(self, button)
    end)

    -- reserved slots must not flash: UpdateDisplay shows every slot it fills
    slot:Hide()
    icons[index] = slot
    if index > iconCount then iconCount = index end
    return slot
end

-- icons stay a contiguous 1..n array (SyncTargets indexes straight into it)
local function IconAt(index)
    for i = iconCount + 1, index do CreateIcon(i) end
    return icons[index]
end

------------------------------------------------------------------------
-- secure click targets
------------------------------------------------------------------------

-- A SecureActionButton makes its whole parent chain - and everything it is
-- anchored to - protected, and a protected frame may not be shown, hidden or
-- moved during combat. Buttons parented to the icons therefore froze the
-- entire display mid-fight: buffs you were given never cleared their icon,
-- because Hide() was silently blocked (live bug, 2026-08-02).
--
-- So the buttons live in their OWN top-level layer instead - invisible touch
-- targets floating over the icons at absolute screen coordinates, never
-- parented or anchored to anything of ours. The art underneath stays fully
-- insecure and updates freely in combat.
--
-- The price is that a target may only be created, moved and re-armed out of
-- combat, so slot -> spell assignments freeze for the duration of a fight
-- (see AssignSlots and the reservation pass in SyncTargets).
local secureLayer
local function SecureLayer()
    if secureLayer then return secureLayer end
    secureLayer = CreateFrame("Frame", "UnbuffedSecureLayer", UIParent)
    secureLayer:SetAllPoints(UIParent)
    secureLayer:SetFrameStrata("HIGH") -- above the icons it covers
    return secureLayer
end
ns.SecureLayer = SecureLayer

-- Park a target over an icon slot. The target also covers the space the
-- bounce animation reaches, so a bouncing icon never lifts itself out of its
-- own click area. Returns false when the slot has no on-screen rect yet.
function ns.PlaceSecureTarget(t, slot, size)
    if not (secureLayer and slot.GetLeft) then return false end
    local left, bottom = slot:GetLeft(), slot:GetBottom()
    if not (left and bottom) then return false end
    local s = (slot:GetEffectiveScale() or 1) / (secureLayer:GetEffectiveScale() or 1)
    t:ClearAllPoints()
    t:SetPoint("BOTTOMLEFT", secureLayer, "BOTTOMLEFT", left * s, bottom * s)
    t:SetSize(size * s, size * (1 + BOUNCE_FACTOR) * s)
    return true
end

-- "Buffing in combat" off installs the [combat] hide driver, so the target
-- is simply not there during a fight and the insecure icon underneath takes
-- the clicks instead (which is how asking for an incoming buff keeps working
-- either way). Swapping the driver is itself protected, hence out of combat
-- only; ns.SetTargetActive covers the option being flipped mid-fight.
-- Shared with GroupBars.lua, which has the same lifecycle.
function ns.ApplyOverlayVisibility(b)
    local allow = ns.CombatCastAllowed()
    if b.allowCombat == allow then return end
    if InCombatLockdown() then return end -- driver swap = protected show/hide
    b.allowCombat = allow
    if not RegisterStateDriver then return end
    if allow then
        if UnregisterStateDriver then UnregisterStateDriver(b, "visibility") end
        b:Show()
    else
        RegisterStateDriver(b, "visibility", "[combat] hide; show")
    end
end

-- The insecure understudies of the secure targets: one blocker per target,
-- in a layer stacked ABOVE the secure one. A blocker with its mouse on
-- swallows a click before it reaches the armed button underneath - and being
-- a plain frame, switching it is allowed mid-fight. Hover and clicks are
-- forwarded to the icon it covers (t.fallbackSlot), so a blocked slot still
-- behaves like the bare icon - tooltip, party-chat ask - just no cast.
local blockerLayer
function ns.AttachBlocker(t)
    if not blockerLayer then
        blockerLayer = CreateFrame("Frame", "UnbuffedBlockerLayer", UIParent)
        blockerLayer:SetAllPoints(UIParent)
        blockerLayer:SetFrameStrata("DIALOG") -- above the HIGH secure layer
    end
    local b = CreateFrame("Frame", nil, blockerLayer)
    b:SetAllPoints(t) -- follows the target wherever SyncTargets parks it
    b:EnableMouse(false)
    b.target = t
    b:SetScript("OnMouseDown", function(self, button)
        local s = self.target.fallbackSlot
        local h = s and s:GetScript("OnMouseDown")
        if h then h(s, button) end
    end)
    b:SetScript("OnEnter", function(self)
        local s = self.target.fallbackSlot
        local h = s and s:GetScript("OnEnter")
        if h then h(s) end
    end)
    b:SetScript("OnLeave", function() GameTooltip:Hide() end)
    t.blocker = b
end

-- Whether a target takes clicks at all. EnableMouse used to be the one gate
-- that still worked mid-fight; the client has since protected it on secure
-- frames in combat (same 1.15.x wave that removed LEARNED_SPELL_IN_TAB), and
-- the blocked call also left t.active out of sync, so the old early-return
-- kept the target click-dead even after the fight. The gate is now split:
--   * out of combat, EnableMouse as before - an inactive target passes
--     clicks through to whatever sits underneath;
--   * entering a fight (PLAYER_REGEN_DISABLED fires just BEFORE lockdown,
--     ns.inCombat is already true, so that pass lands here) every ARMED
--     target is left switched ON instead - mouse state freezes with the
--     lockdown, and a reserved buff that drops mid-fight must already be
--     clickable by then. From then on only the blocker above is toggled,
--     which stays legal for the whole fight.
-- While unlocked every target steps aside, so a drag grabs the bar and not
-- a cast. Shared with GroupBars.lua.
function ns.SetTargetActive(t, active)
    active = active and t.placed and not ns.unlocked and true or false
    t.active = active
    local fighting = ns.inCombat or InCombatLockdown()
    if not InCombatLockdown() then
        t:EnableMouse((fighting and t.armed) or active)
    end
    if t.blocker then
        -- a driver-hidden target ([combat] hide) takes no clicks anyway;
        -- its blocker steps aside so the icon underneath gets them directly
        t.blocker:EnableMouse((fighting and not active and t:IsShown()) or false)
    end
end

local targets = {} -- [slot index] = secure click target

-- Classic clients act on release. (WoW Forever never gets here: its icons
-- are display only, see ns.ClicksEnabled.) Shared with GroupBars.lua.
function ns.RegisterTargetClicks(t)
    t:RegisterForClicks("AnyUp")
end

-- back to a blank, click-dead target (out of combat only - protected)
local function DisarmTarget(t)
    t.slot, t.entryKey = nil, nil
    t.armed, t.fallbackSlot = nil, nil
    t:SetAttribute("type", "spell")
    t:SetAttribute("spell", nil)
    t:SetAttribute("macrotext", nil)
    ns.SetTargetActive(t, false)
end

local function EnsureTarget(index)
    local t = targets[index]
    if t then return t end
    if InCombatLockdown() then return nil end -- creation is protected
    t = CreateFrame("Button", nil, SecureLayer(), "SecureActionButtonTemplate")
    ns.RegisterTargetClicks(t)
    t:SetAttribute("type", "spell")
    t:SetAttribute("unit", "player") -- always buff MYSELF, not my target
    t:EnableMouse(false)             -- armed and switched on by SyncTargets
    t:SetScript("PostClick", function(self, button)
        ns.NoteClick(self.entryKey, "player") -- these targets always cast on ME
        if self.slot then HandleIconClick(self.slot, button) end -- foreign ask/menu
    end)
    t:SetScript("OnEnter", function(self)
        local slot = self.slot
        if slot and slot.spellID then
            ns.SetBuffTooltip(self, slot.spellID)
            AddClickHints(slot)
            GameTooltip:Show()
        end
    end)
    t:SetScript("OnLeave", function() GameTooltip:Hide() end)
    ns.AttachBlocker(t)
    targets[index] = t
    ns.ApplyOverlayVisibility(t)
    return t
end

-- upper bound on slots (icons + reservations) we are willing to build
local MAX_PREWARM = 40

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

-- Which slot each visible icon takes. Out of combat they simply compact into
-- 1..n. In combat the assignment made by the last out-of-combat pass is
-- frozen instead: the click targets cannot follow a moving icon, so an icon
-- must not move - a buff coming back just leaves its slot empty for the rest
-- of the fight, and everything else stays exactly where you last saw it.
-- ns.slotPlan is that assignment (entry key -> slot index).
local function AssignSlots(visible, inCombat)
    local slotOf, taken = {}, {}
    if inCombat and ns.slotPlan then
        for i, v in ipairs(visible) do
            local idx = ns.slotPlan[v.entry.key]
            if idx and not taken[idx] then slotOf[i], taken[idx] = idx, true end
        end
    end
    local free = 1
    for i = 1, #visible do
        if not slotOf[i] then
            while taken[free] do free = free + 1 end
            slotOf[i], taken[free] = free, true
        end
    end
    return slotOf
end

-- Targets follow the icons, but only out of combat - creating, moving and
-- re-arming a protected button are all blocked mid-fight. So an out-of-combat
-- pass also RESERVES a slot for every buff that is fine right now, armed and
-- waiting, so it is still clickable if it drops during the next fight.
local function SyncTargets(visible, shown, inCombat)
    -- display-only (ns.ClicksEnabled, the WoW Forever default): no targets,
    -- no reservations, and no slot plan - so AssignSlots packs the icons
    -- from the first position on every pass, mid-fight included
    if not ns.ClicksEnabled() then
        ns.slotPlan = nil
        if not inCombat then
            for _, t in pairs(targets) do DisarmTarget(t) end
        end
        return
    end
    local castNow = ns.CastAllowedNow()
    if inCombat then
        -- all that is left to do is stop a target over an empty slot from
        -- eating clicks (and honour the option if it was just unticked).
        -- A target only stays live for the buff it was armed with: an entry
        -- that became eligible mid-fight (someone joined, a dismissal was
        -- undone) can land on a slot reserved for something else, and that
        -- click must fall through to the icon rather than cast the wrong buff.
        for i, t in pairs(targets) do
            local v = shown[i]
            local mine = v ~= nil and t.entryKey == v.entry.key
            t.slot = mine and icons[i] or nil
            t.fallbackSlot = v and icons[i] or nil -- blocked clicks reach the icon
            ns.SetTargetActive(t, mine and castNow)
        end
        return
    end

    -- visible icons first, then one reserved slot per buff that could go
    -- missing next, in the same order ComputeVisible would list them
    local plan, planned = {}, {}
    for i, v in ipairs(visible) do
        plan[i], planned[v.entry.key] = v.entry, true
    end
    for _, entry in ipairs(ns.ReserveEntries()) do
        if not planned[entry.key] and #plan < MAX_PREWARM then
            plan[#plan + 1], planned[entry.key] = entry, true
        end
    end

    local map, size = {}, ns.db.container.size
    for i, entry in ipairs(plan) do
        map[entry.key] = i
        local slot = IconAt(i)
        if not shown[i] then PositionIcon(slot, i) end -- reserved: rect only
        local t = EnsureTarget(i)
        if t then
            ns.ApplyOverlayVisibility(t)
            t.placed = ns.PlaceSecureTarget(t, slot, size)
            t.entryKey = entry.key
            t.armed = true -- must enter a fight with its mouse already on
            t.fallbackSlot = nil
            t.slot = shown[i] and slot or nil
            -- incoming buffs cast nothing (they ask in party chat); the icon
            -- identity matches AddVisible so a reserved slot casts the same
            -- line the icon will show. Rogue poisons (US-54) are ITEMS: a
            -- click uses the best carried rank on the entry's weapon slot
            -- via a macro (the party bars' pattern) - with none in the bags
            -- there is nothing to arm and the click just falls through.
            if entry.item then
                local macro = ns.WeaponUseMacro(entry)
                t:SetAttribute("spell", nil)
                t:SetAttribute("type", macro and "macro" or "spell")
                t:SetAttribute("macrotext", macro)
            else
                local spellID = ns.SuggestSpellID(entry)
                t:SetAttribute("type", "spell")
                t:SetAttribute("macrotext", nil)
                -- food (consumable) has nothing to cast either
                t:SetAttribute("spell", (not entry.foreign and not entry.consumable)
                    and (ns.api.GetSpellName(spellID) or entry.primaryName) or nil)
            end
            ns.SetTargetActive(t, t.slot ~= nil)
        end
    end
    ns.slotPlan = map
    for i = #plan + 1, iconCount do
        local t = targets[i]
        if t then DisarmTarget(t) end
    end
end

-- /unbuffed adebug: what is actually on screen
function ns.DescribeIcons()
    local out = {}
    if not container then return { "display: no container yet" } end
    out[1] = string.format("display: container shown=%s visible=%s points=%s alpha=%s inCombatLockdown=%s",
        tostring((container:IsShown())), tostring((container:IsVisible())), tostring((container:GetNumPoints())),
        tostring((container:GetAlpha())), tostring(InCombatLockdown() and true or false))
    for i = 1, iconCount do
        local s = icons[i]
        if s:IsShown() then
            out[#out + 1] = string.format("  icon %d: %s shown=%s visible=%s points=%s", i,
                tostring(s.buffName or s.entryKey), tostring((s:IsShown())), tostring((s:IsVisible())),
                tostring((s:GetNumPoints())))
        end
    end
    return out
end

-- visible: ordered list from Tracker.ComputeVisible()
function ns.UpdateDisplay(visible)
    EnsureContainer()
    local c = ns.db.container
    local inCombat = InCombatLockdown() and true or false
    local slotOf = AssignSlots(visible, inCombat)
    local shown = {}
    for i, v in ipairs(visible) do
        local index = slotOf[i]
        if index <= MAX_PREWARM then
            local slot = IconAt(index)
            PositionIcon(slot, index)
            slot.art:SetSize(c.size, c.size)
            slot.spellID = v.spellID or v.entry.key
            slot.entryKey = v.entry.key
            slot.provider = v.entry.provider
            slot.foreign = v.foreign or nil
            slot.weapon = v.entry.weapon or nil -- US-54: weapon-slot entry
            slot.consumable = v.entry.consumable or nil -- food: no click
            slot.buffName = ns.api.GetSpellName(slot.spellID) or v.entry.primaryName
            slot.buffState = v.state       -- the ask message tells missing
            slot.remaining = v.remaining   -- and still-up-but-expiring apart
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
            shown[index] = v
        end
    end
    for i = 1, iconCount do
        if not shown[i] then
            SetBouncing(icons[i], 0, false)
            icons[i]:Hide() -- insecure now, so this works in combat too
        end
    end
    SyncTargets(visible, shown, inCombat)
end

ns.OnInit(function()
    ns.ApplyContainerSettings()
end)
