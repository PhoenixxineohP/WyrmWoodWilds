-- WyrmWoodWilds module: WW_ChestFinder
-- Based on "Chest Finder 1.0.0" by Maxxfilth, used with permission.
-- Changes for WyrmWoodWilds:
--   * optional per-tier colors (T1..T8) instead of one color
--   * brighter glow and beam (configurable)
--   * config path adjusted for the RuneSchema ue4ss companion layout
-- Chest Finder for RuneScape: Dragonwilds (folder, Mod Menu id and log tag: ChestFinder)
--
-- Marks the world chests near you that you have not opened yet with a soft tint: a tinted overlay material on the
-- chest's base and lid, so the chest's own texture stays visible under it (user pick 2026-11-29, CS-D3).
-- Two optional extras, both off by default: a tall light beam once you are farther than 12 m, and a floating text
-- with the distance ("Chest 23 m"). A minimum tier (read from the chest's class name) can hide the low ones.
-- The marks go as soon as the chest is opened (WorldChest.ChestState leaves Unopened).
-- The game loads chests only around you (the farthest loaded chest read 255-280 m in the 2026-11-20 probe,
-- pg02-findings.md), so this is a nearby helper within the range you pick, not a map of every chest.
-- Everything is drawn on your own screen only. Nothing is saved, nothing is sent, no item is added.
--
-- Built from the chest marks of Penguin Spotter 1.1.0 (idea PG-02, branch q2/PG-02 0cd79f05, in-game PASS
-- 2026-11-27): the same highlight engine HL (overlay, text, beam levers), the same chest finder and the same
-- timings. The overlay lever is the 1.1.0 one, proven on a chest by the 2026-11-20 probe (pg02-findings.md table 2);
-- the 1.1.0 in-game test ran the glow lever, which this mod does not carry (it replaced the chest's look).
-- Penguins, herbs, map pins and the tracker strip are not part of this mod.
-- Cost rules: one loop every 250 ms; FindAllOf only on a 20 s timer; no StaticFindObject per tick;
-- every game object is checked with IsValid before use; no per-tick call with an OUT parameter.
-- Each highlight lever runs in its own pcall.

local TAG = "[ChestFinder] "
local VERSION = "1.0.0"
local MODMENU_ID = "ChestFinder"

local START_DELAY = 15           -- seconds after mod start before anything is searched or loaded
-- Seconds after a world is entered: nothing runs while the world loads (a FindAllOf / LoadAsset burst inside the
-- load stall aborts UE4SS 0x40000015 with no log, Collection Log 2.0.0 bug 1137879; CarrySliders and FirstPerson wait 40).
local WORLD_DELAY = 40
local SIG_SETTLE = 1             -- a settings change rebuilds the marks once it has held this many seconds (slider drags)
local TICK_MS = 250
local SCAN_SECONDS = 20          -- seconds between two chest searches
local MARKS_PER_TICK = 4         -- new marks made in one tick (keeps a big batch from hitching)
local HYST_CM = 300              -- a marked chest stays marked this far past the range
local PULSE_RANGE_CM = 6000      -- only marks this close to you pulse (a far tint is steady, to keep calls low)
local FAIL_LIMIT = 3
local MISS_SECONDS = 300
local MARKER_HEIGHT = 150        -- cm above the chest the text floats
-- Labels: a far label shows only if no closer shown label points the same way (within LABEL_SPREAD degrees, seen
-- from you) and fewer than MAX_LABELS show; the hidden ones in its direction are added to it as "+2".
local MAX_LABELS = 5
local LABEL_SPREAD = 12           -- a distance text is about 12 degrees wide on a 16:9 screen (seen 2026-11-20)
local LABEL_ALWAYS_CM = 6000     -- labels within 60 m always show
local VIEW_HALF = 75             -- far labels more than 75 degrees off where you look are hidden and take no place
-- Beam: the game's own waypoint pillar (an engine cylinder with M_Waypoint, whose "Color" sets the tint), on the
-- chest. Proven on penguins in game 2026-11-20 and on chests 2026-11-26 / 27 (PG-02).
local BEAM_MESH = "/Engine/BasicShapes/Cylinder.Cylinder"
local BEAM_MAT = "/Game/Materials/Environment/M_Waypoint.M_Waypoint"
local BEAM_LEN = 20000           -- Z scale, the waypoint's own (the cylinder is 1 m, centered on the chest)
local BEAM_BOOST = 3             -- how bright the beam color is pushed (the waypoint's own cyan is about 1.5)
local BEAM_NEAR_CM = 1200        -- the beam hides within 12 m, so the tint on the chest can be seen
local BEAM_M_PER_W = 500         -- one more meter of width per 500 m of distance
local BEAM_MAX_W = 12
local BEAM_TICK = 2              -- seconds between two width / near checks of one beam
local GLOW_BOOST = 4             -- how bright the tint is pushed
local GLOW_MAT = "/Game/Art/Item/Resources/Ball_Of_Wool_Spectral/MI_Spectral_Wool.MI_Spectral_Wool"   -- the overlay's base
local MESH_FIELDS = { "StaticMeshComponent" }

local function log(msg) print(TAG .. tostring(msg) .. "\n") end

-- Settings -----------------------------------------------------------------------------------------
-- Keep in step with config.txt and modmenu.json (tools/test_chestfinder_offline.py checks it).
-- Color: Cyan, not the 1.1.0 Orange. In the PG-02 shots the orange chest mark read as the same yellow as Penguin
-- Spotter's (correction C1, 2026-11-29); cyan keeps red near zero, so even boosted 4x it has no yellow in it, and it
-- stands out against the brown and gold of the chest texture that stays visible under the overlay.
local cfg = {
    Enabled        = true,
    Color          = "Cyan",
    RangeMeters    = 60,
    MaxChests      = 10,
    MinTier        = 1,
    Beam           = false,
    Marker         = false,
    Verbose        = false,
    ColorByTier    = true,
    GlowBoost      = 6.0,
    BeamBoost      = 5.0,
}

local CHOICES = {
    Color = { "Yellow", "Cyan", "Green", "Pink", "Orange", "White" },
}

-- Linear color values (not sRGB).
local COLORS = {
    Yellow = { R = 1.00, G = 0.80, B = 0.05 },
    Cyan   = { R = 0.05, G = 0.85, B = 1.00 },
    Green  = { R = 0.10, G = 1.00, B = 0.15 },
    Pink   = { R = 1.00, G = 0.15, B = 0.60 },
    Orange = { R = 1.00, G = 0.35, B = 0.02 },
    White  = { R = 1.00, G = 1.00, B = 1.00 },
    Blue   = { R = 0.10, G = 0.35, B = 1.00 },
    Purple = { R = 0.65, G = 0.10, B = 1.00 },
    Red    = { R = 1.00, G = 0.05, B = 0.05 },
    Gold   = { R = 1.00, G = 0.65, B = 0.05 },
}

-- Chest tier -> color. A chest with no tier in its class name uses cfg.Color.
local TIER_COLORS = {
    [1] = COLORS.White,
    [2] = COLORS.Green,
    [3] = COLORS.Cyan,
    [4] = COLORS.Blue,
    [5] = COLORS.Purple,
    [6] = COLORS.Orange,
    [7] = COLORS.Red,
    [8] = COLORS.Gold,
}

-- One row per slider (clampCfg reads this). Keep in step with modmenu.json.
local SLIDERS = {
    { key = "RangeMeters", min = 10, max = 250 },
    { key = "MaxChests", min = 1, max = 30 },
    { key = "MinTier", min = 1, max = 8 },
    { key = "GlowBoost", min = 1, max = 12 },
    { key = "BeamBoost", min = 1, max = 12 },
}

local DEFAULTS = {}
for k, v in pairs(cfg) do DEFAULTS[k] = v end

local S = { errors = 0, startAt = os.clock(), world = nil, pc = nil, readyAt = 0, active = false, nextStateLog = 0 }

-- Small helpers ------------------------------------------------------------------------------------
local function valid(o)
    if not o then return false end
    local ok, v = pcall(function() return o:IsValid() end)
    return ok and v == true
end

local function full(o)
    local ok, n = pcall(function() return o:GetFullName() end)
    return ok and tostring(n) or ""
end

-- Is a kept handle still the object it was kept as? IsValid alone cannot tell: once an object is freed, the engine can
-- put a new object at the same address, and the old handle then passes IsValid as that new object (soak S1 2026-11-30:
-- a HUD TextBlock sat where the unloaded MI_Spectral_Wool had been, and it was handed to CreateDynamicMaterialInstance).
-- So every handle kept past the tick that found it keeps its full name too, and is reused only while that name still
-- reads the same; otherwise it is dropped and found or loaded again. One name read per reuse, no search.
local function same(o, name)
    return type(name) == "string" and name ~= "" and valid(o) and full(o) == name
end

local function className(o)
    local ok, n = pcall(function() return o:GetClass():GetFName():ToString() end)
    return ok and type(n) == "string" and n or ""
end

local function locOf(actor)
    local ok, l = pcall(function() return actor:K2_GetActorLocation() end)
    if ok and l and type(l.X) == "number" then return { X = l.X, Y = l.Y, Z = l.Z } end
    return nil
end

local function pawnOf(pc)
    local ok, p = pcall(function() return pc.Pawn end)
    if ok and valid(p) then return p end
    return nil
end

-- A joined client can hold an actor whose location reads as the world origin (seen 2026-11-20 on a dedicated
-- server). It is never marked until it reads as placed.
local function placed(l)
    return l ~= nil and (math.abs(l.X) + math.abs(l.Y) + math.abs(l.Z)) >= 100
end

local function dist2(a, b)
    local dx, dy, dz = a.X - b.X, a.Y - b.Y, a.Z - b.Z
    return dx * dx + dy * dy + dz * dz
end

local function ident()
    return { Rotation = { X = 0, Y = 0, Z = 0, W = 1 }, Translation = { X = 0, Y = 0, Z = 0 }, Scale3D = { X = 1, Y = 1, Z = 1 } }
end

-- The one OUT parameter table (K2_SetWorldLocation's SweepHitResult). UE4SS keeps a registry ref for every OUT table
-- it is handed and never frees it, so one table is reused for every call (a fresh one leaks, a reused one +0 B).
local HIT = {}

local function modRoot()
    local src = (debug.getinfo(1, "S").source or ""):gsub("^@", "")
    local dir = src:match("^(.*)[/\\][^/\\]*$")
    if not dir then return nil end
    return (dir:match("^(.*)[/\\][^/\\]*$")) -- package folder (config.txt lives here)
end

-- Config -------------------------------------------------------------------------------------------
local function choiceOf(key, v)
    local opts = CHOICES[key]
    if not opts then return nil end
    local w = tostring(v):lower()
    for _, o in ipairs(opts) do
        if o:lower() == w then return o end
    end
    return nil
end

local function setValue(k, v)
    if cfg[k] == nil then return false end
    if CHOICES[k] then
        local o = choiceOf(k, v)
        if not o then return false end
        cfg[k] = o
        return true
    end
    if type(cfg[k]) == "boolean" then
        if type(v) == "boolean" then cfg[k] = v
        else
            local w = tostring(v):lower()
            if w == "true" or w == "1" or w == "yes" or w == "on" then cfg[k] = true
            elseif w == "false" or w == "0" or w == "no" or w == "off" then cfg[k] = false
            else return false end
        end
    else
        local n = tonumber(v)
        if not n then return false end
        cfg[k] = n
    end
    return true
end

local function clampCfg()
    for _, s in ipairs(SLIDERS) do
        local r = tonumber(cfg[s.key]) or DEFAULTS[s.key]
        if r ~= r then r = DEFAULTS[s.key] end                 -- NaN
        r = math.max(s.min, math.min(s.max, r))
        cfg[s.key] = math.floor(r + 0.5)
    end
    for k in pairs(CHOICES) do
        cfg[k] = choiceOf(k, cfg[k]) or DEFAULTS[k]
    end
end

local function summary()
    return string.format("%s, %s, chests within %d m, at most %d marked, tier %d and up, beam %s, text %s",
        cfg.Enabled and "on" or "off", cfg.Color, cfg.RangeMeters, cfg.MaxChests, cfg.MinTier,
        cfg.Beam and "on" or "off", cfg.Marker and "on" or "off")
end

local function loadConfig()
    local root = modRoot()
    if not root then log("could not locate mod folder, using defaults"); return end
    local f = io.open(root .. "\\config.txt", "r")
    if not f then log("no config.txt, using defaults"); return end
    for raw in f:lines() do
        local line = raw:gsub("^%s+", ""):gsub("%s+$", "")
        if line ~= "" and line:sub(1, 1) ~= "#" then
            local k, v = line:match("^([%w_]+)%s*=%s*(.*)$")
            if k then
                v = (v or ""):gsub("%s*[#;].*$", "")
                v = v:gsub("^\"(.*)\"$", "%1")
                if v == "" or not setValue(k, v) then log("ignored config line: " .. line) end
            else
                log("ignored config line: " .. line)
            end
        end
    end
    f:close()
end

-- Mod Menu live sync -------------------------------------------------------------------------------
local MM_LIVE = { "Enabled", "Color", "RangeMeters", "MaxChests", "MinTier", "Beam", "Marker", "Verbose", "ColorByTier", "GlowBoost", "BeamBoost" }
local mmRev = nil

local function shared(key)
    local ok, v = pcall(function() return ModRef:GetSharedVariable("ModMenu." .. MODMENU_ID .. "." .. key) end)
    if ok then return v end
    return nil
end

local function modMenuSync()
    local rev = shared("rev")
    if type(rev) ~= "number" or rev == mmRev then return end
    local first = (mmRev == nil)
    mmRev = rev
    for _, k in ipairs(MM_LIVE) do
        local v = shared(k)
        if v ~= nil then
            if CHOICES[k] then
                local o = choiceOf(k, v)
                if o then cfg[k] = o end
            elseif type(v) == type(cfg[k]) then
                cfg[k] = v
            end
        end
    end
    clampCfg()
    if not first then log("settings updated from Mod Menu: " .. summary()) end
end

-- Role and player ----------------------------------------------------------------------------------
local KSL, kslName, dedicated, nextRoleScan = nil, nil, nil, 0
local function isDedicated()
    if dedicated ~= nil then return dedicated end
    if os.clock() < nextRoleScan then return false end
    nextRoleScan = os.clock() + 3
    local ctx = nil
    pcall(function() ctx = FindFirstOf("GameStateBase") end)
    if not valid(ctx) then return false end
    if not same(KSL, kslName) then
        KSL = nil
        pcall(function() KSL = StaticFindObject("/Script/Engine.Default__KismetSystemLibrary") end)
        kslName = valid(KSL) and full(KSL) or nil
    end
    if not valid(KSL) then return false end
    local ok, v = pcall(function() return KSL:IsDedicatedServer(ctx) end)
    if ok then dedicated = (v == true) end
    return dedicated == true
end

local cachedPC, cachedPCName, nextPCScan = nil, nil, 0
local function localPC()
    if same(cachedPC, cachedPCName) then
        local okL, isLocal = pcall(function() return cachedPC:IsLocalController() end)
        if okL and isLocal then return cachedPC end
    end
    cachedPC = nil
    local now = os.clock()
    if now < nextPCScan then return nil end
    nextPCScan = now + 3
    local ok, all = pcall(FindAllOf, "PlayerController")
    if not ok or not all then return nil end
    nextPCScan = now + 10          -- no world yet (main menu, loading): look again less often
    for _, pc in ipairs(all) do
        if valid(pc) then
            local n = full(pc)
            local okL, isLocal = pcall(function() return pc:IsLocalController() end)
            if not n:find("MainMenu", 1, true) and not n:find("Default__", 1, true) and okL and isLocal then
                cachedPC, cachedPCName = pc, n
                nextPCScan = now + 3
                return pc
            end
        end
    end
    return nil
end

-- Game assets (loaded on first use, never at mod start; a miss is not retried for a while) ---------
-- NAMES: the full name of each kept asset / engine object, by its path (same() checks it on every reuse).
local MISS, ASSET, NAMES = {}, {}, {}
local function gameAsset(path)
    if same(ASSET[path], NAMES[path]) then return ASSET[path] end
    ASSET[path] = nil
    local now = os.clock()
    if (MISS[path] or 0) > now then return nil end
    local a = nil
    pcall(function() a = LoadAsset(path) end)
    if not valid(a) then pcall(function() a = StaticFindObject(path) end) end
    if valid(a) then ASSET[path], NAMES[path] = a, full(a); return a end
    MISS[path] = now + MISS_SECONDS
    return nil
end

local function engineObject(cache, key, path)
    if same(cache[key], NAMES[path]) then return cache[key] end
    local now = os.clock()
    if (MISS[path] or 0) > now then return nil end
    local o = nil
    pcall(function() o = StaticFindObject(path) end)
    if valid(o) then cache[key], NAMES[path] = o, full(o); return o end
    cache[key] = nil
    MISS[path] = now + MISS_SECONDS
    return nil
end

-- Highlight engine ---------------------------------------------------------------------------------
-- HL.set(category, list) hands over a list of { actor, key, color = {R,G,B}, text, loc, dist, pulse }.
-- HL.sync marks what is new and puts back what left the list.
local HL = { cats = {}, marks = {}, fails = {}, off = {}, sig = nil, ours = {} }
-- Overlay is the mark itself (always on while the mod is on); Marker and Beam follow their settings.
local LEVERS = { "Overlay", "Marker", "Beam" }
local APPLY, UNDO = {}, {}
local OBJ = {}                   -- cached engine classes and libraries

local function meshesOf(m)
    if m.meshes then return m.meshes end
    local out, seen = {}, {}
    local function add(c)
        if #out >= 6 or not valid(c) then return end
        local n = full(c)
        if seen[n] or HL.ours[n] then return end           -- never our own beam
        seen[n] = true
        out[#out + 1] = c
    end
    for _, field in ipairs(m.meshFields or MESH_FIELDS) do
        local c = nil
        pcall(function() c = m.actor[field] end)
        add(c)
    end
    if #out == 0 then
        local cls = engineObject(OBJ, "smc", "/Script/Engine.StaticMeshComponent")
        if cls then
            local list = nil
            pcall(function() list = m.actor:K2_GetComponentsByClass(cls) end)
            if type(list) == "table" then
                for _, e in ipairs(list) do
                    local comp = e
                    pcall(function() comp = e:get() end)
                    add(comp)
                end
            end
        end
    end
    m.meshes = out
    return out
end

local function setColor(mid, col)
    pcall(function() mid:SetVectorParameterValue(FName("Color A"), col) end)
    pcall(function() mid:SetVectorParameterValue(FName("Color B"), col) end)
end

local function tint(m, k)
    local c = m.color
    local boost = tonumber(cfg.GlowBoost) or GLOW_BOOST
    local col = { R = c.R * k * boost, G = c.G * k * boost, B = c.B * k * boost, A = 1 }
    if m.overlay then
        for _, s in ipairs(m.overlay) do
            if same(s.mid, s.midName) then setColor(s.mid, col) else s.mid = nil end
        end
    end
end

-- Overlay: a tinted layer on top of the mesh's own materials, which stay as they are (seen in game 2026-11-20 on a
-- Tier2 loot chest, pg02-findings.md). The chest's own materials are never swapped; the undo puts back whatever the
-- overlay slot held before (nothing, or an overlay of the game's own).
APPLY.Overlay = function(m)
    local base = gameAsset(GLOW_MAT)
    if not base then return false end
    local kml = engineObject(OBJ, "kml", "/Script/Engine.Default__KismetMaterialLibrary")
    if not kml then return false end
    local list = {}
    m.overlay = list
    for _, c in ipairs(meshesOf(m)) do
        local prev, mid = nil, nil
        pcall(function() prev = c.OverlayMaterial end)
        pcall(function() mid = kml:CreateDynamicMaterialInstance(c, base, FName("None"), 0) end)
        if valid(mid) then
            local ok = pcall(function() c:SetOverlayMaterial(mid) end)
            if ok then
                list[#list + 1] = { comp = c, prev = prev, mid = mid, compName = full(c), midName = full(mid),
                                    prevName = valid(prev) and full(prev) or nil }
            end
        end
    end
    if #list == 0 then return false end
    tint(m, 1)
    return true
end

UNDO.Overlay = function(m)
    local list = m.overlay
    m.overlay = nil
    if not list then return end
    for _, s in ipairs(list) do
        if same(s.comp, s.compName) then
            if same(s.prev, s.prevName) then pcall(function() s.comp:SetOverlayMaterial(s.prev) end)
            else pcall(function() s.comp:SetOverlayMaterial(nil) end) end
        end
    end
end

-- Marker: floating text (the Node Timers label: a screen space widget, so it draws through walls).
local function setLabelText(lb, text, color)
    local w = lb.widget
    if not same(w, lb.widgetName) then
        if not same(lb.comp, lb.name) then return end
        local okW, got = pcall(function() return lb.comp:GetUserWidgetObject() end)
        if not (okW and valid(got)) then return end
        lb.widget, lb.widgetName = got, full(got)
        w = got
        pcall(function() w:SetRenderOpacity(1.0) end)
        pcall(function() w:SetVisibility(3) end)                             -- HitTestInvisible
        pcall(function()
            local tb = w.FloatieText
            tb:SetColorAndOpacity({ SpecifiedColor = { R = color.R, G = color.G, B = color.B, A = 1.0 }, ColorUseRule = 0 })
            local f = tb.Font
            f.Size = 22
            f.OutlineSettings.OutlineSize = 2
            f.OutlineSettings.OutlineColor = { R = 0, G = 0, B = 0, A = 1 }
            tb:SetFont(f)
        end)
    end
    lb.text = text
    local ft = FText(text)
    pcall(function() w.FloatieText:SetText(ft) end)
    pcall(function() w.FloatieShadowText:SetText(ft) end)
end

local function labelClasses()
    local dwc = engineObject(OBJ, "dwc", "/Script/Dominion.DominionWidgetComponent")
    if not dwc then return nil, nil end
    local path = "/Game/UI/Floaties/WBP_FloatingText.WBP_FloatingText"
    if not same(OBJ.text, NAMES[path]) then
        OBJ.text = nil
        local now = os.clock()
        if (MISS[path] or 0) > now then return nil, nil end
        pcall(function() LoadAsset(path) end)
        local c = nil
        pcall(function() c = StaticFindObject(path .. "_C") end)
        if not valid(c) then MISS[path] = now + MISS_SECONDS; return nil, nil end
        OBJ.text, NAMES[path] = c, full(c)
    end
    return dwc, OBJ.text
end

APPLY.Marker = function(m, it, pc)
    local dwc, textC = labelClasses()
    if not dwc then return false end
    local comp = nil
    pcall(function() comp = m.actor:AddComponentByClass(dwc, false, ident(), false) end)
    if not valid(comp) then return false end
    m.label = { comp = comp, name = full(comp), widget = nil, widgetName = nil, text = nil, textAt = 0, shown = true }
    pcall(function() comp:SetCollisionEnabled(0) end)
    pcall(function() comp:SetCollisionProfileName(FName("NoCollision"), true) end)
    pcall(function() comp:SetGenerateOverlapEvents(false) end)
    pcall(function() comp:SetCanEverAffectNavigation(false) end)
    pcall(function() comp:SetWidgetSpace(1) end)                             -- Screen
    pcall(function() comp:SetDrawAtDesiredSize(true) end)
    pcall(function() comp:SetPivot({ X = 0.5, Y = 1.0 }) end)
    local show = it.showCm or (cfg.RangeMeters * 100 + HYST_CM + 700)
    pcall(function() comp.bOnlyShowWhenPlayerNearby = true end)
    pcall(function() comp.DistanceFromPlayerToShow = show end)
    pcall(function() comp:SetWidgetClass(textC) end)
    local okU, have = pcall(function() return comp:GetUserWidgetObject() end)
    if not (okU and valid(have)) then
        local wbl = engineObject(OBJ, "wbl", "/Script/UMG.Default__WidgetBlueprintLibrary")
        if wbl then
            local okW, w = pcall(function() return wbl:Create(pc, textC, pc) end)
            if okW and valid(w) then pcall(function() comp:SetWidget(w) end) end
        end
    end
    local l = it.loc or locOf(m.actor)
    if l then
        -- The one call with an OUT parameter in this mod: once per label, never per tick, always the same HIT table.
        local at = { X = l.X, Y = l.Y, Z = l.Z + MARKER_HEIGHT }
        pcall(function() comp:K2_SetWorldLocation(at, false, HIT, false) end)
    end
    setLabelText(m.label, it.text or "", m.color)
    return true
end

UNDO.Marker = function(m)
    local lb = m.label
    m.label = nil
    if lb and same(lb.comp, lb.name) then pcall(function() lb.comp:K2_DestroyComponent(lb.comp) end) end
end

-- Beam: centered on the chest (no offset, so no OUT parameter call), upright and full size whatever the
-- chest's own rotation and scale (a rotated rock threw a relative beam sideways in the PG-02 probe).
local function beamFit(m, d)
    local b = m.beam
    if not b or not same(b.comp, b.name) then return end
    local show = (d == nil) or d >= BEAM_NEAR_CM
    if show ~= b.shown then
        b.shown = show
        pcall(function() b.comp:SetVisibility(show, false) end)
    end
    local w = 1
    if d then w = math.max(1, math.min(BEAM_MAX_W, math.floor(d / 100 / BEAM_M_PER_W * 2 + 0.5) / 2)) end
    if w ~= b.w then
        b.w = w
        pcall(function() b.comp:SetWorldScale3D({ X = w, Y = w, Z = BEAM_LEN }) end)
    end
end

APPLY.Beam = function(m, it)
    local smc = engineObject(OBJ, "smc", "/Script/Engine.StaticMeshComponent")
    local mesh = gameAsset(BEAM_MESH)
    local base = gameAsset(BEAM_MAT)
    if not (smc and mesh and base) then return false end
    local c = nil
    pcall(function() c = m.actor:AddComponentByClass(smc, false, ident(), false) end)
    if not valid(c) then return false end
    m.beam = { comp = c, w = nil, shown = true, at = 0, name = full(c) }
    HL.ours[m.beam.name] = true
    pcall(function() c:SetCollisionEnabled(0) end)
    pcall(function() c:SetCollisionProfileName(FName("NoCollision"), true) end)
    pcall(function() c:SetGenerateOverlapEvents(false) end)
    pcall(function() c:SetCanEverAffectNavigation(false) end)
    pcall(function() c:SetCastShadow(false) end)
    pcall(function() c:SetAbsolute(false, true, true) end)
    if not pcall(function() c:SetStaticMesh(mesh) end) then return false end
    local mid = nil
    pcall(function() mid = c:CreateDynamicMaterialInstance(0, base, FName("None")) end)
    if not valid(mid) then return false end
    local col = m.color
    local beamBoost = tonumber(cfg.BeamBoost) or BEAM_BOOST
    pcall(function()
        mid:SetVectorParameterValue(FName("Color"), { R = col.R * beamBoost, G = col.G * beamBoost, B = col.B * beamBoost, A = 0 })
    end)
    m.beam.mid = mid
    m.beam.at = os.clock() + BEAM_TICK
    beamFit(m, it.dist)
    return true
end

UNDO.Beam = function(m)
    local b = m.beam
    m.beam = nil
    if not b then return end
    if b.name then HL.ours[b.name] = nil end              -- also when the component already went with the world
    if same(b.comp, b.name) then
        pcall(function() b.comp:K2_DestroyComponent(b.comp) end)
    end
end

local function leverOn(name)
    return name == "Overlay" or cfg[name] == true
end

local function tryLever(m, name, it, pc)
    if not leverOn(name) or HL.off[name] or m.tried[name] then return end
    m.tried[name] = true
    local ok, res = pcall(APPLY[name], m, it, pc)
    if ok and res == true then
        HL.fails[name] = 0
        return
    end
    pcall(UNDO[name], m)
    HL.fails[name] = (HL.fails[name] or 0) + 1
    if cfg.Verbose then log(name .. " failed on " .. tostring(m.key) .. (ok and "" or (": " .. tostring(res)))) end
    if HL.fails[name] >= FAIL_LIMIT then
        HL.off[name] = true
        log(name .. " did not work " .. FAIL_LIMIT .. " times in a row; it stays off until a setting changes or a new world loads")
    end
end

local function unmark(m)
    for i = #LEVERS, 1, -1 do pcall(UNDO[LEVERS[i]], m) end
end

HL.set = function(category, list)
    HL.cats[category] = list
end

HL.clear = function(forget)
    for key, m in pairs(HL.marks) do
        unmark(m)
        HL.marks[key] = nil
    end
    if forget then HL.cats, HL.fails, HL.off, HL.sig, HL.ours, HL.nextSig = {}, {}, {}, nil, {}, nil end
end

HL.count = function()
    local n = 0
    for _ in pairs(HL.marks) do n = n + 1 end
    return n
end

-- A settings change remakes every mark, but only once the new settings have held for SIG_SETTLE seconds: a Mod Menu
-- slider drag sends a new value every step, and remaking every widget, beam and material per step is the churn
-- pattern that crashes on big rebuilds. The first settings of a world are taken at once.
HL.sync = function(pc, now, sig)
    if sig == HL.sig then
        HL.nextSig = nil
    elseif HL.sig == nil then
        HL.sig, HL.nextSig = sig, nil
    elseif sig ~= HL.nextSig then
        HL.nextSig, HL.sigAt = sig, now
    elseif now - HL.sigAt >= SIG_SETTLE then
        HL.clear(false)
        HL.sig, HL.nextSig, HL.fails, HL.off = sig, nil, {}, {}
    end
    local want = {}
    for _, list in pairs(HL.cats) do
        for _, it in ipairs(list) do
            if it.key and valid(it.actor) then want[it.key] = it end
        end
    end
    for key, m in pairs(HL.marks) do
        if not want[key] or not same(m.actor, m.name) then
            unmark(m)
            HL.marks[key] = nil
        end
    end
    local budget = MARKS_PER_TICK
    for key, it in pairs(want) do
        local m = HL.marks[key]
        if not m and budget > 0 then
            budget = budget - 1
            m = { key = key, actor = it.actor, name = full(it.actor), color = it.color or COLORS.White, tried = {},
                  meshFields = it.meshFields }
            HL.marks[key] = m
            for _, name in ipairs(LEVERS) do tryLever(m, name, it, pc) end
        end
        if m then m.pulse = (it.pulse ~= false) end
        if m and m.beam and now >= m.beam.at then
            m.beam.at = now + BEAM_TICK
            beamFit(m, it.dist)
        end
        if m and m.label and it.text and it.text ~= m.label.text and now >= m.label.textAt then
            m.label.textAt = now + 1
            setLabelText(m.label, it.text, m.color)
        end
        if m and m.label and (it.labelShow ~= false) ~= m.label.shown then
            local lb = m.label
            lb.shown = (it.labelShow ~= false)
            if same(lb.comp, lb.name) then pcall(function() lb.comp:SetVisibility(lb.shown, false) end) end
        end
    end
end

HL.pulse = function(k)
    for _, m in pairs(HL.marks) do
        if m.overlay then
            if m.pulse then
                tint(m, k)
                m.dimmed = true
            elseif m.dimmed then
                m.dimmed = false
                tint(m, 1)
            end
        end
    end
end

-- Labels: nearest first; one label per direction, at most MAX_LABELS; "+N" for the chests hidden behind it.
local function distText(cm)
    local m = cm / 100
    if m >= 1000 then return string.format("%.1f km", m / 1000) end
    return string.format("%d m", math.floor(m + 0.5))
end

local NONE = {}
local function declutter(list, ploc, camYaw, maxLabels)
    maxLabels = maxLabels or MAX_LABELS
    local order = {}
    for i, it in ipairs(list) do
        if it.dist then
            it.yaw = math.deg(math.atan(it.loc.Y - ploc.Y, it.loc.X - ploc.X))
            order[#order + 1] = it
        else
            it.labelShow = true
        end
    end
    table.sort(order, function(a, b) return a.dist < b.dist end)
    local shown, far = 0, {}
    for _, it in ipairs(order) do
        if it.dist <= LABEL_ALWAYS_CM then
            it.labelShow = true                              -- close by: always, and never merged
            shown = shown + 1
        else
            local host = nil
            local away = camYaw and math.abs(((it.yaw - camYaw) + 180) % 360 - 180) > VIEW_HALF
            for _, f in ipairs(away and NONE or far) do
                local d = math.abs(((it.yaw - f.yaw) + 180) % 360 - 180)
                if d < LABEL_SPREAD then host = f; break end
            end
            if away then
                it.labelShow = false                         -- behind you: off screen anyway, takes no place
            elseif host then
                it.labelShow = false
                host.extra = (host.extra or 0) + 1
            elseif shown < maxLabels then
                it.labelShow = true
                shown = shown + 1
                far[#far + 1] = it
            else
                it.labelShow = false
            end
        end
    end
    for _, it in ipairs(order) do
        it.text = (it.name or "Chest") .. " " .. distText(it.dist) .. ((it.extra or 0) > 0 and (" +" .. it.extra) or "")
    end
end

-- Chest finder -------------------------------------------------------------------------------------
-- World actors the game only loads near you. One FindAllOf on the 20 s timer (1-4 ms, measured 2026-11-20 / 26).
-- Class facts (usmap dump): WorldChest : Actor has Enum EChestState ChestState (Unopened 0, Opened 1, Emptied 2) and
-- a StaticMeshComponent field; DiggableChest : WorldChest has Bool bEmptySpot.
local CHEST_CLASS = "WorldChest"
local FIND_CAP = 200              -- most chests kept between two searches
-- Loot chests: the base (WorldChest.StaticMeshComponent, named RootMesh) and the lid, a component of its own named
-- SM_Loot_Chest_Lid_01 (seen on a Tier2 chest in game 2026-11-26; the only lid mesh in the asset list). Never every
-- mesh of the actor: a vault prefab is a whole room.
local CHEST_MESH_FIELDS = { "StaticMeshComponent", "SM_Loot_Chest_Lid_01" }

local F = {}
local function resetFinds()
    F.list, F.said = {}, false
    F.nextScan, F.scans = 0, 0
    F.stateWarned = false
end
resetFinds()

local function chestName(cls)
    if cls:find("BuriedChest", 1, true) or cls:find("Diggable", 1, true) then return "Buried chest" end
    return "Chest"
end

-- Two UE4SS handles of one object never compare equal (journal, Party Hats leak); their addresses do.
local function addrOf(o)
    local ok, a = pcall(function() return o:GetAddress() end)
    if ok and a ~= nil then return a end
    return nil
end

-- The tier is in the class name: BP_LootChest_Prefab_Tier2_World_C ... _Tier8_RaidChest_, BP_BuriedChest_Tier1_World_
-- (asset list, data/all-paths.txt). A chest with no tier in its name (BP_LootChest_Base, spectral and quest chests)
-- reads nil and is always marked: the filter cannot judge it.
local function tierOf(cls)
    return tonumber(cls:match("_Tier(%d+)"))
end

local function pickChest(a)
    local empty = nil
    pcall(function() empty = a.bEmptySpot end)
    if empty == true then return nil end                  -- a dig spot with nothing in it
    return chestName(className(a))
end

local function scanChests(now)
    F.nextScan = now + SCAN_SECONDS
    F.scans = F.scans + 1
    local old = {}
    for _, e in ipairs(F.list) do old[e.key] = e end
    local list = {}
    local ok, all = pcall(FindAllOf, CHEST_CLASS)
    if ok and type(all) == "table" then
        for _, a in ipairs(all) do
            if #list >= FIND_CAP then break end
            if valid(a) then
                local key = full(a)
                if key ~= "" and not key:find("Default__", 1, true) then
                    local e = old[key]
                    local id = e and addrOf(a)
                    if e and id ~= nil and e.addr == id then
                        -- The same object: keep its entry (and near state), but read its place again.
                        local l = locOf(a)
                        if placed(l) then
                            e.actor, e.loc = a, l
                            list[#list + 1] = e
                        end
                    else
                        local name = pickChest(a)
                        if name then
                            local l = locOf(a)
                            if placed(l) then
                                list[#list + 1] = { actor = a, key = key, loc = l, name = name, near = false, addr = addrOf(a),
                                                    tier = tierOf(className(a)) }
                            end
                        end
                    end
                end
            end
        end
    end
    F.list = list
    if not F.said then
        F.said = true
        log("chests loaded near you: " .. #list .. " (the game loads them only around you; searched every " .. SCAN_SECONDS .. " s)")
    end
end

-- true = not opened yet (marked), false = opened (not marked).
local function chestUnopened(e)
    local v = nil
    pcall(function() v = e.actor.ChestState end)
    if type(v) ~= "number" then
        if not F.stateWarned then
            F.stateWarned = true
            log("the opened state of a chest could not be read; every chest in range is marked")
        end
        return true
    end
    return v == 0                                          -- Unopened
end

local function chestList(ploc)
    local baseColor = COLORS[cfg.Color] or COLORS.Orange
    local range = cfg.RangeMeters * 100
    local in2, out2 = range * range, (range + HYST_CM) * (range + HYST_CM)
    local cand = {}
    for _, e in ipairs(F.list) do
        if valid(e.actor) then
            local d = dist2(e.loc, ploc)
            if e.near then e.near = d <= out2 else e.near = d <= in2 end
            -- Kept up to 20 s: read from only while it is still the same chest (key = its full name); else the next
            -- search finds it again.
            if e.near and not same(e.actor, e.key) then e.actor, e.near = nil, false end
            if e.near and (e.tier == nil or e.tier >= cfg.MinTier) and chestUnopened(e) then
                local color = (cfg.ColorByTier and e.tier and TIER_COLORS[e.tier]) or baseColor
                cand[#cand + 1] = {
                    actor = e.actor, key = e.key, color = color, loc = e.loc, dist = math.sqrt(d), name = e.name,
                    pulse = (d <= PULSE_RANGE_CM * PULSE_RANGE_CM), showCm = range + HYST_CM + 700,
                    meshFields = CHEST_MESH_FIELDS,
                }
            end
        end
    end
    table.sort(cand, function(a, b) return a.dist < b.dist end)
    for i = #cand, cfg.MaxChests + 1, -1 do cand[i] = nil end
    return cand
end

-- Main loop ----------------------------------------------------------------------------------------
local function leaveWorld()
    HL.clear(true)
    resetFinds()
    S.world, S.pc, S.active = nil, nil, false
end

local function signature()
    return table.concat({ cfg.Color, tostring(cfg.RangeMeters), tostring(cfg.Beam), tostring(cfg.Marker), tostring(cfg.ColorByTier), tostring(cfg.GlowBoost), tostring(cfg.BeamBoost) }, "|")
end

local function pulseValue(now)
    local phase = (now % 1.6) / 1.6
    return 0.4 + 0.6 * (1 - math.abs(2 * phase - 1))
end

local function tick()
    local now = os.clock()
    modMenuSync()
    if now - S.startAt < START_DELAY then return end
    if isDedicated() then return end
    local pc = localPC()
    if not pc then
        if S.world then leaveWorld() end
        return
    end
    if pc ~= S.pc then
        local name = full(pc)
        if S.world then leaveWorld() end
        S.world, S.pc, S.readyAt = name, pc, now + WORLD_DELAY
        if cfg.Verbose then log("world entered; searching in " .. WORLD_DELAY .. " s") end
    end
    if now < S.readyAt then return end
    if not cfg.Enabled then
        if S.active then
            S.active = false
            HL.clear(true)
            resetFinds()                                   -- switched on again: searched at once
        end
        return
    end
    S.active = true
    local pawn = pawnOf(pc)
    if not pawn then return end
    local ploc = locOf(pawn)
    if not ploc then return end

    if now >= F.nextScan then scanChests(now) end
    local list = chestList(ploc)
    local camYaw = nil
    pcall(function() camYaw = pc:GetControlRotation().Yaw end)
    camYaw = type(camYaw) == "number" and camYaw or nil
    declutter(list, ploc, camYaw)
    HL.set("chests", list)
    HL.sync(pc, now, signature())
    HL.pulse(pulseValue(now))

    if cfg.Verbose and now >= S.nextStateLog then
        S.nextStateLog = now + 30
        log(string.format("state: %d chests known, %d marked, %d searches, lua %.0f KB", #F.list,
            HL.count(), F.scans, collectgarbage("count")))
    end
end

loadConfig()
clampCfg()

local function mainTick()
    local ok, err = pcall(tick)
    if not ok then
        S.errors = S.errors + 1
        if S.errors <= 3 then log("tick error: " .. tostring(err)) end
    end
end

local okLoop = pcall(LoopInGameThreadWithDelay, TICK_MS, function()
    local ok, err = pcall(mainTick)
    if not ok then print(TAG .. "main loop error: " .. tostring(err) .. "\n") end
end)
if okLoop then log("main loop on the game thread") end
if not okLoop then
    -- Older UE4SS: a timer thread that hands each tick to the game thread, never two at once.
    local queued, queuedAt = false, 0
    LoopAsync(TICK_MS, function()
        if queued and os.clock() - queuedAt > 5 then queued = false end
        if queued then return false end
        queued, queuedAt = true, os.clock()
        local sent = pcall(ExecuteInGameThread, function() queued = false; pcall(mainTick) end)
        if not sent then queued = false end
        return false
    end)
    log("main loop on a timer thread (older UE4SS)")
end

log("loaded v" .. VERSION .. ": " .. summary())
