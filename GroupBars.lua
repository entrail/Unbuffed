local _, ns = ...
local L = ns.L
local format = string.format

-- US-40: one bar per party member showing MY buffs missing (or about to
-- run out) on them. In attach mode each bar anchors to its
-- PartyMemberFrame; "Move together" (linked) decides whether dragging a
-- bar adjusts ONE shared offset for the whole set or only that bar's
-- own. In free mode linked drags the whole set by the same delta.
-- Icons carry a secure overlay casting the buff ON that member (out of
-- combat only, same state-driver pattern as Display.lua).

local bars = {} -- [i] = bar frame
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
            GameTooltip:SetOwner(self, "ANCHOR_RIGHT")
            GameTooltip:SetSpellByID(self.spellID)
            GameTooltip:AddLine(format(L["Click: cast it on %s (out of combat)"],
                self.memberName or "?"), 0.6, 0.9, 0.6)
            GameTooltip:Show()
        end
    end)
    slot:SetScript("OnLeave", function() GameTooltip:Hide() end)

    bar.icons[index] = slot
    return slot
end

-- secure cast overlay: unit fixed to this bar's party member; created and
-- configured out of combat only, state-driver-hidden in combat
local function EnsureBarOverlay(bar, slot)
    if slot.secure then return slot.secure end
    if InCombatLockdown() then return nil end
    local b = CreateFrame("Button", nil, slot.art, "SecureActionButtonTemplate")
    b:SetAllPoints(slot.art)
    b:RegisterForClicks("AnyUp")
    -- hard-targeted macro, NOT spell+unit: the macro conditional has no
    -- fallback branch, so an out-of-range/out-of-sight member gives the
    -- red error instead of auto-self-cast silently buffing ME
    b:SetAttribute("type", "macro")
    if RegisterStateDriver then
        RegisterStateDriver(b, "visibility", "[combat] hide; show")
    end
    b:SetScript("OnEnter", function()
        local onEnter = slot:GetScript("OnEnter")
        if onEnter then onEnter(slot) end
    end)
    b:SetScript("OnLeave", function() GameTooltip:Hide() end)
    slot.secure = b
    return b
end

local function CreateBar(i)
    local bar = CreateFrame("Frame", nil, UIParent)
    bar.unit = "party" .. i
    bar.icons = {}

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

    bars[i] = bar
    ApplyBarPosition(i)
    return bar
end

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

-- members from ns.ComputeGroupVisible()
function ns.UpdateGroupBars(members)
    if not ns.db then return end
    local size = math.floor(ns.db.container.size * 0.85 + 0.5) -- slightly smaller than own icons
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
        if data and (#data.list > 0 or showHandles) then
            bar = bar or CreateBar(i)
            ApplyBarPosition(i)
            bar:SetSize(size, size)
            bar.memberName = data.name
            for j, v in ipairs(data.list) do
                local slot = bar.icons[j] or CreateBarIcon(bar, j)
                PositionBarIcon(bar, slot, j, size)
                slot.spellID = v.spellID or v.entry.key
                slot.memberName = data.name
                slot.art.tex:SetTexture(v.icon or v.entry.icon)
                slot.art.time:SetFont(STANDARD_TEXT_FONT, math.max(9, size * 0.4), "OUTLINE")
                if v.state == "expiring" and v.remaining then
                    slot.art.time:SetText(ns.FormatRemaining(v.remaining))
                    slot.art.time:SetTextColor(1, 0.9, 0.2)
                else
                    slot.art.time:SetText("")
                end
                if not InCombatLockdown() then
                    local sec = EnsureBarOverlay(bar, slot)
                    if sec then
                        -- always the single-target line (primaryName), never
                        -- the group version - no wasted reagents
                        sec:SetAttribute("macrotext", format("/cast [@%s,help,nodead] %s",
                            bar.unit, v.entry.primaryName))
                    end
                end
                ns.SetBouncing(slot, size * ns.BOUNCE_FACTOR, v.cfg.bounce)
                slot:Show()
            end
            for j = #data.list + 1, #bar.icons do
                ns.SetBouncing(bar.icons[j], 0, false)
                bar.icons[j]:Hide()
            end
            if showHandles then
                bar.overlay:SetSize(math.max(size * 3 + ns.db.container.spacing * 2, 120), size)
                bar.overlay.label:SetText(data.name or "?")
                bar.overlay:Show()
            else
                bar.overlay:Hide()
            end
            bar:Show()
        elseif bar then
            for j = 1, #bar.icons do
                ns.SetBouncing(bar.icons[j], 0, false)
                bar.icons[j]:Hide()
            end
            bar.overlay:Hide()
            bar:Hide()
        end
    end
end
