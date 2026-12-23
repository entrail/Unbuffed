local _, ns = ...
local L = ns.L
local format = string.format

-- US-40: one bar per party member showing MY buffs missing (or about to
-- run out) on them. In attach mode each bar anchors to its
-- PartyMemberFrame; "Move together" (linked) decides whether dragging a
-- bar adjusts ONE shared offset for the whole set or only that bar's
-- own. In free mode linked drags the whole set by the same delta.
-- Each icon has a secure click target casting the buff ON that member; the
-- targets live in the shared secure layer, never inside the bar - see the
-- notes above ns.SecureLayer in Display.lua for why.

local bars = {} -- [i] = bar frame
ns.groupBarFrames = bars -- tests read icon state
local dummyFrames = {} -- [i] = fake party frame for solo positioning

-- Dummy party frames: stand-ins at the default party-frame spot so bars
-- can be positioned solo. They act as REAL anchor targets - an attach
-- offset tuned against them applies unchanged to the live frames later.
local function EnsureDummyFrame(i)
    local f = dummyFrames[i]
    if not f then
        f = CreateFrame("Frame", nil, UIParent)
        f:SetSize(120, 49)
        f:SetPoint("TOPLEFT", UIParent, "TOPLEFT", 10, -160 - (i - 1) * 55)
        f.bg = f:CreateTexture(nil, "BACKGROUND")
        f.bg:SetAllPoints()
        f.bg:SetColorTexture(0.08, 0.08, 0.1, 0.6)
        f.portrait = f:CreateTexture(nil, "ARTWORK")
        f.portrait:SetSize(36, 36)
        f.portrait:SetPoint("LEFT", 4, 0)
        f.portrait:SetTexture("Interface\\CharacterFrame\\TempPortrait")
        f.hp = f:CreateTexture(nil, "ARTWORK")
        f.hp:SetColorTexture(0.15, 0.75, 0.15, 0.9)
        f.hp:SetSize(70, 10)
        f.hp:SetPoint("TOPLEFT", f.portrait, "TOPRIGHT", 4, -10)
        f.name = f:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
        f.name:SetPoint("BOTTOMLEFT", f.hp, "TOPLEFT", 0, 2)
        f.name:SetText(format(L["Member %d"], i))
        f:Hide()
        dummyFrames[i] = f
    end
    return f
end

-- remember the REAL frame's geometry (UIParent space) while grouped, so
-- dummies later match your actual layout in position AND size
local function RecordFrameGeometry(i, pf)
    local ps = pf.GetEffectiveScale and pf:GetEffectiveScale() or 1
    local us = UIParent.GetEffectiveScale and UIParent:GetEffectiveScale() or 1
    local l, t, w, h = pf:GetLeft(), pf:GetTop(), pf:GetWidth(), pf:GetHeight()
    if l and t and w and h then
        ns.db.partyFrameGeom[i] = {
            left = l * ps / us, top = t * ps / us,
            w = w * ps / us, h = h * ps / us,
        }
    end
end

-- best available geometry for dummy i:
-- 1) recorded from a live member, 2) read straight from the retail-style
-- PartyFrame block (its member frames are laid out even while hidden -
-- client finding 2026-07-23, era Edit Mode patch), 3) extrapolated as a
-- uniform stack below the first known frame, 4) built-in default
local function ReadMemberFrame(i)
    if not _G.PartyFrame then return nil end
    local mf = _G.PartyFrame["MemberFrame" .. i]
    if not (mf and mf.GetLeft) then return nil end
    local ps = mf.GetEffectiveScale and mf:GetEffectiveScale() or 1
    local us = UIParent.GetEffectiveScale and UIParent:GetEffectiveScale() or 1
    local l, t, w, h = mf:GetLeft(), mf:GetTop(), mf:GetWidth(), mf:GetHeight()
    if l and t and w and w > 0 then
        return { left = l * ps / us, top = t * ps / us, w = w * ps / us, h = h * ps / us }
    end
    return nil
end

-- the hidden member frames PARK stacked on one spot unless the block is
-- actually laid out (Edit Mode open / party shown) - two distinct member
-- positions prove a live layout (finding 2026-07-23)
local function PartyLayoutLive()
    local a, b = ReadMemberFrame(1), ReadMemberFrame(2)
    return a and b and (math.abs(a.left - b.left) > 1 or math.abs(a.top - b.top) > 1)
end

local function DummyGeometry(i)
    local geoms = ns.db.partyFrameGeom
    if PartyLayoutLive() then
        local direct = ReadMemberFrame(i)
        if direct then
            geoms[i] = direct -- persist: one Edit Mode visit calibrates forever
            return direct
        end
    end
    if geoms[i] then return geoms[i] end
    -- extrapolate a uniform block below the nearest known frame
    for j = i - 1, 1, -1 do
        if geoms[j] then
            local base = geoms[j]
            return {
                left = base.left, top = base.top - (i - j) * (base.h + 2),
                w = base.w, h = base.h,
            }
        end
    end
    return nil
end

local function ApplyDummyGeometry(i, f)
    local g = DummyGeometry(i)
    if g then
        f:SetSize(g.w, g.h)
        f:ClearAllPoints()
        f:SetPoint("TOPLEFT", UIParent, "BOTTOMLEFT", g.left, g.top)
    end
end

function ns.SetDummyPartyFrames(show)
    ns.dummyParty = show and true or false
    for i = 1, 4 do
        local f = EnsureDummyFrame(i)
        if ns.dummyParty then
            ApplyDummyGeometry(i, f) -- recorded real layout, if ever seen
            f:Show()
        else
            f:Hide()
        end
    end
    ns.ApplyGroupBarPositions()
    if ns.RefreshTracker then ns.RefreshTracker() end
end

local function FreePosition(i)
    local g = ns.db.groupBars
    g.positions[i] = g.positions[i] or {
        point = "CENTER", x = -260, y = 140 - (i - 1) * 48,
    }
    return g.positions[i]
end

-- Resolve the unit frame showing party member i on THIS client: raid-style
-- compact frames when active, the classic PartyMemberFrameN globals, or
-- the retail-style PartyFrame.MemberFrameN container children.
function ns.PartyAnchorFrame(i)
    local unit = "party" .. i
    -- only VISIBLE frames count: hidden legacy globals can exist as
    -- parked stubs stacked on one spot (live finding 2026-07-23 - all
    -- bars piled onto "the first party frame")
    if _G.CompactPartyFrame and _G.CompactPartyFrame:IsShown() then
        for j = 1, 5 do
            local cf = _G["CompactPartyFrameMember" .. j]
            if cf and cf:IsShown() and (cf.unit == unit or cf.displayedUnit == unit) then
                return cf, "CompactPartyFrameMember" .. j
            end
        end
    end
    local pf = _G["PartyMemberFrame" .. i]
    if pf and pf:IsShown() then return pf, "PartyMemberFrame" .. i end
    if _G.PartyFrame then
        local mf = _G.PartyFrame["MemberFrame" .. i]
        if mf and mf:IsShown() then return mf, "PartyFrame.MemberFrame" .. i end
    end
    -- no real visible frame: the dummy stand-in (if enabled) anchors instead
    if ns.dummyParty and dummyFrames[i] and dummyFrames[i]:IsShown() then
        return dummyFrames[i], "dummy frame " .. i
    end
    return nil
end

-- attach offset for bar i: the shared pair while linked, the bar's own
-- (falling back to the shared pair) while unlinked
local function AttachOffset(i)
    local g = ns.db.groupBars
    if not g.linked and g.attachOffsets and g.attachOffsets[i] then
        local o = g.attachOffsets[i]
        return o.x, o.y
    end
    return g.attachX or ns.GROUPBAR_DEFAULT_X, g.attachY or ns.GROUPBAR_DEFAULT_Y
end

local function ApplyBarPosition(i)
    local bar = bars[i]
    if not bar or bar.dragging then return end -- never fight an active drag
    local g = ns.db.groupBars
    bar:ClearAllPoints()
    if g.attach then
        local ox, oy = AttachOffset(i)
        local pf = ns.PartyAnchorFrame(i)
        if pf then
            bar:SetPoint("LEFT", pf, "RIGHT", ox, oy)
        else
            -- no visible party frame (solo preview): synthetic column
            -- roughly where the default party frames live
            bar:SetPoint("TOPLEFT", UIParent, "TOPLEFT",
                110 + ox, -(150 + (i - 1) * 55) + oy)
        end
    else
        local p = FreePosition(i)
        bar:SetPoint(p.point, UIParent, p.point, p.x, p.y)
    end
end

function ns.ApplyGroupBarPositions()
    for i = 1, 4 do ApplyBarPosition(i) end
end

-- detach keeps every bar exactly where it is (captured as free positions)
function ns.CaptureGroupBarPositions()
    for i, bar in pairs(bars) do
        local left, bottom = bar:GetLeft(), bar:GetBottom()
        if left and bottom then
            ns.db.groupBars.positions[i] = { point = "BOTTOMLEFT", x = left, y = bottom }
        end
    end
end

local function SaveBarPosition(i)
    local bar = bars[i]
    local point, _, _, x, y = bar:GetPoint(1)
    ns.db.groupBars.positions[i] = { point = point, x = x, y = y }
end

------------------------------------------------------------------------
-- bar + icon construction
------------------------------------------------------------------------

local function CreateBarIcon(bar, index)
    local slot = CreateFrame("Frame", nil, bar)
    local art = CreateFrame("Frame", nil, slot)
    art:SetPoint("BOTTOM", slot, "BOTTOM", 0, 0)
    slot.art = art
    art.tex = art:CreateTexture(nil, "ARTWORK")
    art.tex:SetAllPoints()
    art.tex:SetTexCoord(0.08, 0.92, 0.08, 0.92)
    art.time = art:CreateFontString(nil, "OVERLAY")
    art.time:SetPoint("CENTER")

    slot:EnableMouse(true)
    slot:SetScript("OnEnter", function(self)
        if self.spellID then
            ns.SetBuffTooltip(self, self.spellID)
            if self.outOfRange then
                -- Blizzard's own localized "Out of range." error string
                GameTooltip:AddLine(ERR_SPELL_OUT_OF_RANGE or "Out of range.", 1, 0.3, 0.3)
            end
            if ns.ClicksEnabled() then -- display-only icons promise nothing
                GameTooltip:AddLine(format(ns.CombatCastAllowed()
                    and L["Click: cast it on %s"]
                    or L["Click: cast it on %s (out of combat)"],
                    self.memberName or "?"), 0.6, 0.9, 0.6)
            end
            ns.AddFrozenHint()
            GameTooltip:Show()
        end
    end)
    slot:SetScript("OnLeave", function() GameTooltip:Hide() end)

    slot:Hide() -- prewarmed icons stay dark until UpdateGroupBars fills them
    bar.icons[index] = slot
    return slot
end

-- bar icons stay a contiguous 1..n array, like the container's
local function BarIconAt(bar, index)
    for i = (bar.iconCount or 0) + 1, index do CreateBarIcon(bar, i) end
    if index > (bar.iconCount or 0) then bar.iconCount = index end
    return bar.icons[index]
end

-- Secure click target for a bar icon, unit fixed to this bar's member. It
-- lives in the shared secure layer, NOT inside the bar - see the lifecycle
-- notes above ns.SecureLayer in Display.lua: a protected child would freeze
-- the whole bar mid-fight.
local function EnsureBarTarget(bar, index)
    local t = bar.targets[index]
    if t then return t end
    if InCombatLockdown() then return nil end
    t = CreateFrame("Button", nil, ns.SecureLayer(), "SecureActionButtonTemplate")
    ns.RegisterTargetClicks(t) -- both edges on the Retail engine, see Display.lua
    -- hard-targeted macro, NOT spell+unit: the macro conditional has no
    -- fallback branch, so an out-of-range/out-of-sight member gives the
    -- red error instead of auto-self-cast silently buffing ME
    t:SetAttribute("type", "macro")
    t:EnableMouse(false)
    -- names the member this cast goes to, for the Forever mid-fight
    -- bookkeeping (ns.NoteOwnCast in Tracker.lua)
    t:SetScript("PostClick", function(self) ns.NoteClick(self.entryKey, bar.unit) end)
    t:SetScript("OnEnter", function(self)
        local slot = self.slot
        local onEnter = slot and slot:GetScript("OnEnter")
        if onEnter then onEnter(slot) end
    end)
    t:SetScript("OnLeave", function() GameTooltip:Hide() end)
    ns.AttachBlocker(t)
    bar.targets[index] = t
    ns.ApplyOverlayVisibility(t)
    return t
end

local function CreateBar(i)
    local bar = CreateFrame("Frame", nil, UIParent)
    bar.unit = "party" .. i
    bar.icons, bar.iconCount = {}, 0
    bar.targets, bar.slotPlan = {}, nil

    bar:SetMovable(true)

    -- drag overlay while unlocked
    local overlay = CreateFrame("Frame", nil, bar)
    overlay:SetPoint("LEFT")
    overlay:EnableMouse(true)
    overlay:RegisterForDrag("LeftButton")
    overlay:SetScript("OnDragStart", function()
        bar.dragging = true -- blocks the 1 s refresh from resetting the drag
        bar.dragStartLeft, bar.dragStartBottom = bar:GetLeft(), bar:GetBottom()
        if ns.db.groupBars.linked and not ns.db.groupBars.attach then
            -- linked free mode: remember where everyone started
            bar.dragStartOthers = {}
            for j, other in pairs(bars) do
                local l, b2 = other:GetLeft(), other:GetBottom()
                if l and b2 then bar.dragStartOthers[j] = { left = l, bottom = b2 } end
            end
        end
        bar:StartMoving()
    end)
    overlay:SetScript("OnDragStop", function()
        bar:StopMovingOrSizing()
        bar.dragging = nil
        local g = ns.db.groupBars
        local left, bottom = bar:GetLeft(), bar:GetBottom()
        if g.attach then
            -- attached: the drag DELTA adjusts the offset, so bars stay
            -- relative to their frames - works against real frames,
            -- dummies and the solo fallback. Linked: the shared offset
            -- (all bars move); unlinked: only this bar's own offset.
            if left and bar.dragStartLeft then
                local dx, dy = left - bar.dragStartLeft, bottom - bar.dragStartBottom
                if g.linked then
                    g.attachX = (g.attachX or ns.GROUPBAR_DEFAULT_X) + dx
                    g.attachY = (g.attachY or ns.GROUPBAR_DEFAULT_Y) + dy
                else
                    local ox, oy = AttachOffset(i)
                    g.attachOffsets = g.attachOffsets or {}
                    g.attachOffsets[i] = { x = ox + dx, y = oy + dy }
                end
            end
            ns.ApplyGroupBarPositions()
        elseif g.linked and bar.dragStartOthers then
            -- linked free mode: move the whole set by the delta
            local start = bar.dragStartOthers[i]
            if start and left and bottom then
                local dx, dy = left - start.left, bottom - start.bottom
                for j, pos in pairs(bar.dragStartOthers) do
                    g.positions[j] = {
                        point = "BOTTOMLEFT",
                        x = pos.left + dx,
                        y = pos.bottom + dy,
                    }
                end
                ns.ApplyGroupBarPositions()
            end
        else
            SaveBarPosition(i)
        end
        bar.dragStartOthers = nil
    end)
    overlay.bg = overlay:CreateTexture(nil, "BACKGROUND")
    overlay.bg:SetAllPoints()
    overlay.bg:SetColorTexture(0.9, 0.5, 0, 0.35)
    overlay.label = overlay:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
    overlay.label:SetPoint("CENTER")
    overlay:Hide()
    bar.overlay = overlay

    -- preview name tag: four identical icon rows are indistinguishable
    -- without it (user request 2026-08-28); shown for dummy members only
    bar.title = bar:CreateFontString(nil, "OVERLAY", "GameFontNormalSmall")
    bar.title:SetText(format(L["Party member %d"], i))
    bar.title:Hide()

    bar:Hide() -- shown by UpdateGroupBars once the member has something to show
    bars[i] = bar
    ApplyBarPosition(i)
    return bar
end

-- upper bound on slots (icons + reservations) per bar
local MAX_BAR_PREWARM = 20

------------------------------------------------------------------------
-- update
------------------------------------------------------------------------

local function Stride(size)
    local c = ns.db.container
    local stride = size + c.spacing
    if c.grow == "UP" or c.grow == "DOWN" then
        stride = stride + size * ns.BOUNCE_FACTOR
    end
    return stride
end

local function PositionBarIcon(bar, slot, index, size)
    local grow = ns.db.container.grow
    local off = (index - 1) * Stride(size)
    slot:SetSize(size, size)
    slot.art:SetSize(size, size)
    slot:ClearAllPoints()
    if grow == "RIGHT" then
        slot:SetPoint("LEFT", bar, "LEFT", off, 0)
    elseif grow == "LEFT" then
        slot:SetPoint("RIGHT", bar, "RIGHT", -off, 0)
    elseif grow == "UP" then
        slot:SetPoint("BOTTOM", bar, "BOTTOM", 0, off)
    else
        slot:SetPoint("TOP", bar, "TOP", 0, -off)
    end
end

-- park the preview tag clear of the icons: past the bounce arc above the
-- row for horizontal growth; for UP the icons grow away from the bar's
-- bottom edge, so the tag goes underneath instead
local function PositionBarTitle(bar, size)
    local grow = ns.db.container.grow
    local lift = size * ns.BOUNCE_FACTOR + 3
    bar.title:ClearAllPoints()
    if grow == "LEFT" then
        bar.title:SetPoint("BOTTOMRIGHT", bar, "TOPRIGHT", 0, lift)
    elseif grow == "UP" then
        bar.title:SetPoint("TOP", bar, "BOTTOM", 0, -3)
    elseif grow == "DOWN" then
        bar.title:SetPoint("BOTTOM", bar, "TOP", 0, lift)
    else -- RIGHT
        bar.title:SetPoint("BOTTOMLEFT", bar, "TOPLEFT", 0, lift)
    end
end

-- slot assignment, frozen for the duration of a fight - same reasoning as
-- AssignSlots in Display.lua: a click target cannot follow a moving icon
local function AssignBarSlots(bar, list, inCombat)
    local slotOf, taken = {}, {}
    if inCombat and bar.slotPlan then
        for i, v in ipairs(list) do
            local idx = bar.slotPlan[v.entry.key]
            if idx and not taken[idx] then slotOf[i], taken[idx] = idx, true end
        end
    end
    local free = 1
    for i = 1, #list do
        if not slotOf[i] then
            while taken[free] do free = free + 1 end
            slotOf[i], taken[free] = free, true
        end
    end
    return slotOf
end

-- Out of combat: park an armed target over every slot this member's bar
-- could use - the ones showing now, then a reservation per buff that could
-- drop next. In combat only the insecure blocker is still ours to touch
-- (see ns.SetTargetActive in Display.lua).
local function DisarmBarTarget(t)
    t.slot, t.entryKey = nil, nil
    t.armed, t.fallbackSlot = nil, nil
    t:SetAttribute("macrotext", nil)
    ns.SetTargetActive(t, false)
end

local function SyncBarTargets(bar, data, shown, size, inCombat)
    -- display-only (ns.ClicksEnabled, the WoW Forever default): no targets
    -- and no slot plan, so AssignBarSlots packs from the first position
    if not ns.ClicksEnabled() then
        bar.slotPlan = nil
        if not inCombat then
            for _, t in pairs(bar.targets) do DisarmBarTarget(t) end
        end
        return
    end
    local castNow = ns.CastAllowedNow()
    if inCombat then
        -- live only for the buff it was armed with - see SyncTargets
        for j, t in pairs(bar.targets) do
            local v = shown[j]
            local mine = v ~= nil and t.entryKey == v.entry.key
            t.slot = mine and bar.icons[j] or nil
            t.fallbackSlot = v and bar.icons[j] or nil
            ns.SetTargetActive(t, mine and castNow)
        end
        return
    end

    local plan, planned = {}, {}
    if data then
        for j, v in ipairs(data.list) do plan[j], planned[v.entry.key] = v.entry, true end
        for _, entry in ipairs(ns.GroupReserveEntries(data.class)) do
            if not planned[entry.key] and #plan < MAX_BAR_PREWARM then
                plan[#plan + 1], planned[entry.key] = entry, true
            end
        end
    end

    local map = {}
    for j, entry in ipairs(plan) do
        map[entry.key] = j
        local slot = BarIconAt(bar, j)
        if not shown[j] then PositionBarIcon(bar, slot, j, size) end
        local t = EnsureBarTarget(bar, j)
        if t then
            ns.ApplyOverlayVisibility(t)
            t.placed = ns.PlaceSecureTarget(t, slot, size)
            t.entryKey = entry.key
            t.armed = true -- must enter a fight with its mouse already on
            t.fallbackSlot = nil
            t.slot = shown[j] and slot or nil
            -- always the single-target line (primaryName), never the group
            -- version - no wasted reagents
            t:SetAttribute("macrotext",
                format("/cast [@%s,help,nodead] %s", bar.unit, entry.primaryName))
            ns.SetTargetActive(t, t.slot ~= nil)
        end
    end
    bar.slotPlan = map
    for j = #plan + 1, (bar.iconCount or 0) do
        local t = bar.targets[j]
        if t then DisarmBarTarget(t) end
    end
end

-- members from ns.ComputeGroupVisible()
function ns.UpdateGroupBars(members)
    if not ns.db then return end
    local size = math.floor(ns.db.container.size * 0.85 + 0.5) -- slightly smaller than own icons
    local inCombat = InCombatLockdown() and true or false
    for i = 1, 4 do
        local data = members and members[i]
        -- dragging strictly requires Unlock (preview alone only SHOWS bars);
        -- attach mode drags too - the delta adjusts the shared offset
        local showHandles = ns.unlocked
        local bar = bars[i]
        if data and not data.dummy then
            -- live member: remember the real frame's geometry for the
            -- dummy frames (position AND size), buffed or not
            local pf = ns.PartyAnchorFrame(i)
            if pf then RecordFrameGeometry(i, pf) end
        end
        -- a live member needs a bar even with nothing to show: its targets
        -- have to be reserved and armed BEFORE a buff drops mid-fight
        if data and not bar then bar = CreateBar(i) end
        local shown = {}
        if bar then
            -- a bar with a member behind it is kept positioned and sized even
            -- while hidden: its reserved slots are laid out against its edges,
            -- and that has to be right before the fight starts
            if data then
                ApplyBarPosition(i)
                bar:SetSize(size, size)
            end
            if data and (#data.list > 0 or showHandles) then
                bar.memberName = data.name
                local slotOf = AssignBarSlots(bar, data.list, inCombat)
                for j, v in ipairs(data.list) do
                    local index = slotOf[j]
                    if index <= MAX_BAR_PREWARM then
                        local slot = BarIconAt(bar, index)
                        PositionBarIcon(bar, slot, index, size)
                        slot.spellID = v.spellID or v.entry.key
                        slot.memberName = data.name
                        slot.art.tex:SetTexture(v.icon or v.entry.icon)
                        -- red like an action button whose target is out of
                        -- reach (refreshed by the 1 s tracker tick)
                        slot.outOfRange = (not data.dummy and data.unit
                            and ns.api.OutOfCastRange(slot.spellID, data.unit)) or false
                        if slot.outOfRange then
                            slot.art.tex:SetVertexColor(0.8, 0.1, 0.1)
                        else
                            slot.art.tex:SetVertexColor(1, 1, 1)
                        end
                        slot.art.time:SetFont(STANDARD_TEXT_FONT, math.max(9, size * 0.4), "OUTLINE")
                        if v.state == "expiring" and v.remaining then
                            slot.art.time:SetText(ns.FormatRemaining(v.remaining))
                            slot.art.time:SetTextColor(1, 0.9, 0.2)
                        else
                            slot.art.time:SetText("")
                        end
                        ns.SetBouncing(slot, size * ns.BOUNCE_FACTOR, v.cfg.bounce)
                        slot:Show()
                        shown[index] = v
                    end
                end
                if showHandles then
                    bar.overlay:SetSize(math.max(size * 3 + ns.db.container.spacing * 2, 120), size)
                    bar.overlay.label:SetText(data.name or "?")
                    bar.overlay:Show()
                else
                    bar.overlay:Hide()
                end
                if data.dummy then
                    PositionBarTitle(bar, size)
                    bar.title:Show()
                else
                    bar.title:Hide()
                end
                bar:Show()
            else
                bar.overlay:Hide()
                bar:Hide() -- insecure now, so this works in combat too
            end
            for j = 1, (bar.iconCount or 0) do
                if not shown[j] then
                    ns.SetBouncing(bar.icons[j], 0, false)
                    bar.icons[j]:Hide()
                end
            end
            SyncBarTargets(bar, data, shown, size, inCombat)
        end
    end
end
