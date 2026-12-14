-- WyrmWoodWilds module: WW_EnemyHP
-- Based on "Enemy HP Numbers" 1.3.3 by Maxxfilth, used with permission.
-- Behaviour is unchanged for now: real HP from the attribute library, bar text,
-- weakness icons/text and player stamina/special bars.
-- Enemy HP Numbers - RuneScape: Dragonwilds
--
-- Shows exact health on enemy health bars ("24 / 30").
--
-- Scope: exact health, plus what the enemy is weak to. The game already ships floating damage
-- numbers (DamageFloatiesSubsystem, confirmed live 2026-09-20), so hitsplats would duplicate a real
-- feature and are not included.
--
-- 1.2.0 adds weakness ICONS in a row under the bar (untinted game icons on a coloured plate: green
-- = weak, red = resists, dark = immune to that one type), un-hides the game's own shipped immunity
-- diamonds when an enemy is immune to a WHOLE damage class, and covers boss bars
-- (WBP_AI_Boss_Healthbar_C). All proven in game 2026-09-24 (docs: CLAUDE.md "symbols probe").
--
-- 1.3.1 publishes what it is showing as UE4SS shared variables (EnemyHPNumbers.*, list above the start
-- section), so Examine can leave out the lines this mod already draws on the bar.
--
-- Read-only towards the game: it never changes health, damage, enemies or your save. It reads
-- values and writes text/icons into the health bar's own widgets, and puts every one of them back
-- (text, visibility, removed rows) when an enemy dies, leaves range, or the feature is turned off.
--
-- HOW IT READS HEALTH (proved in game 2026-09-20, docs/probe-enemy-hp-2026-09-20.md):
--   HealthComponent.AuthoritativeHealth and .MaxHealth are DEAD MIRRORS. They never move when an
--   enemy is damaged (measured: 30.0 -> 30.0 after 6 damage; MaxHealth reads 0.0 always). A mod
--   built on them shows full health forever and looks correct in any short test. Do not use them.
--   The two live routes, which agree exactly:
--     * AttributeFunctionLibrary:BP_TryGetFloatAttributeValue(char, HealthAttribute|MaxHealthAttribute, ...)
--       -> exact current and max (30.0 -> 24.0 after 6 damage)
--     * widget.VitalFillValue -> the exact 0-1 fraction (1.0 -> 0.8). Cannot be wrong: it is drawn.
--   VitalBarValue is NOT the fill (reads 0.100 at full health). Do not use it.
--
-- HOW IT DRAWS (proved on screen the same day):
--   WBP_AI_Healthbar_C ships with an unused TextBlock `DebugHealthValues` (placeholder text
--   'DebugHealth', visibility 1/Collapsed). We set its text and make it visible, so the numbers
--   inherit the bar's position, scale, facing and distance rules for free. ValueText is NOT valid
--   on that widget. We restore the original text and visibility when we stop tracking an enemy.
--
-- PERFORMANCE: FindAllOf costs ~47 ms on the game thread, so discovery runs on a long interval,
--   never per tick. Steady state costs ONE float read per tracked enemy per tick: VitalFillValue
--   is the change detector, and the (dearer) attribute calls only run when the fill actually moves.

-- RegSweep 1 (begin): copied verbatim from mods/_shared/regsweep.lua; keep every copy identical.
-- UE4SS (build f6d5f942, LuaUObject.cpp call_ufunction_from_lua) takes a Lua registry reference for every table passed as a
-- non-const OUT param of a UFunction call (a trace's OutHit, a K2_Set* SweepHitResult, an overlap's OutActors, an attribute
-- read's out values) and never releases it, so a call made every frame grows this mod's Lua memory for as long as the game runs.
-- REGSWEEP.mark(t) marks a table this mod passes as an out param and returns it (weak keys: a mark keeps nothing alive).
-- REGSWEEP.sweep(), from the mod's main loop and never inside a UFunction call, clears the registry's integer slots that hold a
-- marked table (at most 4 times a second). UE4SS reads such a slot only during the call that made it, and luaL_ref only fills a
-- nil slot, so nothing live is lost. REGSWEEP is a global of this mod's own Lua state (every UE4SS mod has its own), shared by
-- the mod's files; it adds no local to the file (some of our main chunks are at Lua's 200-local limit).
-- Kill switch: a file named nosweep.txt in the mod's folder (read at load), or the UE4SS shared variable "RegSweep.off" = true.
if type(rawget(_G, "REGSWEEP")) ~= "table" then (function()
    local RS = { marked = setmetatable({}, { __mode = "k" }), swept = 0, on = true, last = -math.huge, offAt = -math.huge }
    pcall(function()
        local src = debug.getinfo(1, "S").source or ""
        local dir = src:gsub("^@", ""):match("^(.*)[/\\][Ss]cripts[/\\][^/\\]+$")
        local f = dir and io.open(dir .. "/nosweep.txt", "r")
        if f then f:close(); RS.on = false end
    end)
    function RS.mark(t) RS.marked[t] = true; return t end
    function RS.sweep()
        local now = os.clock()
        if now - RS.last < 0.25 then return 0 end
        RS.last = now
        if now - RS.offAt >= 5 then
            RS.offAt = now
            local okV, v = pcall(function() return ModRef:GetSharedVariable("RegSweep.off") end)
            RS.shared = okV and v == true
        end
        if not RS.on or RS.shared then return 0 end
        local okR, reg = pcall(debug.getregistry)
        if not (okR and type(reg) == "table") then return 0 end
        local M, n = RS.marked, 0
        for k, v in pairs(reg) do
            if type(k) == "number" and k > 3 and type(v) == "table" and M[v] then reg[k] = nil; n = n + 1 end
        end
        RS.swept = RS.swept + n
        return n
    end
    rawset(_G, "REGSWEEP", RS)
end)() end
-- RegSweep 1 (end)
local TAG = "[EnemyHPNumbers] "
local function log(msg) print(TAG .. tostring(msg) .. "\n") end

local MOD_ID = "EnemyHPNumbers"
local VERSION = "1.3.3"

-- Defaults. config.txt overrides these; the shared Mod Menu can change them live (see MM below).
local cfg = {
    Enabled = true,              -- master switch
    ShowNumbers = true,          -- numbers on normal enemy health bars
    NumberFormat = "current_max",-- current_max | current | percent | current_max_percent
    MaxDistance = 40,            -- metres; enemies further away are ignored
    ScanSeconds = 3.0,           -- how often to look for new enemies. Costs ~47 ms, so keep it >= 2
    MaxTracked = 25,             -- hard cap on tracked enemies
    ShowWeakness = true,         -- master switch for weakness info. false = none at all (1.1 setting, kept)
    WeaknessDisplay = "icons",   -- icons | text | both | off   (how weaknesses are shown, 1.2.0)
    WeaknessFormat = "weak",     -- TEXT mode only: weak | weak_resist (immunities always show)
    MaxIcons = 3,                -- most icons in the row under a bar, 0-8 (0 = no row)
    IconSize = 30,               -- icon size, 20-48
    ShowImmunityIcons = true,    -- show the game's own immunity diamond for a whole-class immunity
    ShowOnBosses = true,         -- HP number and icons on the big boss bar too
    BarRaise = 0,                -- 1.3.0: lift enemy health bars this many pixels (0-150), so icons clear the model
    PlayerBars = true,           -- 1.3.0: numbers on YOUR stamina and special attack bars (health has them in vanilla)
    PlayerStamina = true,
    PlayerSpecial = true,
    PlayerFormat = "current_max",-- current_max | current | percent
    ToggleKey = "none",          -- optional key that toggles everything, e.g. END. none = no key
    Debug = false,               -- extra log lines
}

-- Bumped whenever something that changes the decorations (icon row, immunity diamonds, text) may
-- have changed: a setting, or a species' weaknesses being read for the first time. Every tracked
-- bar compares its own copy and re-applies once. Declared up here because mmPoll bumps it.
local DECO = { gen = 0, budget = 0 }
local bossReset   -- forward declaration; defined with the boss bar code below
local playerReset -- forward declaration; defined with the player bar code (1.3.0)
local publishState -- forward declaration; defined just above the start section (1.3.1, for Examine)

-- ------------------------------------------------------------------------------------------ config
local function modRoot()
    local src = (debug.getinfo(1, "S").source or ""):gsub("^@", "")
    local dir = src:match("^(.*)[/\\][^/\\]*$")
    if not dir then return nil end
    return (dir:match("^(.*)[/\\][^/\\]*$"))
end

local function setValue(k, v)
    if cfg[k] == nil then return false end
    if type(cfg[k]) == "boolean" then
        if type(v) == "boolean" then cfg[k] = v else v = tostring(v):lower(); cfg[k] = (v == "true" or v == "1") end
    elseif type(cfg[k]) == "number" then
        cfg[k] = tonumber(v) or cfg[k]
    else
        cfg[k] = tostring(v)
    end
    return true
end

-- Clamp anything a user or Mod Menu can set to a range the mod can survive.
local function sanitise()
    if type(cfg.ScanSeconds) ~= "number" or cfg.ScanSeconds < 1.0 then cfg.ScanSeconds = 1.0 end
    if cfg.ScanSeconds > 30 then cfg.ScanSeconds = 30 end
    if type(cfg.MaxDistance) ~= "number" or cfg.MaxDistance < 1 then cfg.MaxDistance = 1 end
    if cfg.MaxDistance > 500 then cfg.MaxDistance = 500 end
    if type(cfg.MaxTracked) ~= "number" or cfg.MaxTracked < 1 then cfg.MaxTracked = 1 end
    if cfg.MaxTracked > 200 then cfg.MaxTracked = 200 end
    local f = tostring(cfg.NumberFormat)
    if f ~= "current" and f ~= "percent" and f ~= "current_max_percent" then cfg.NumberFormat = "current_max" end
    local pf = tostring(cfg.PlayerFormat)
    if pf ~= "current" and pf ~= "percent" then cfg.PlayerFormat = "current_max" end
    local wf = tostring(cfg.WeaknessFormat)
    if wf ~= "weak_resist" then cfg.WeaknessFormat = "weak" end
    local wd = tostring(cfg.WeaknessDisplay):lower()
    if wd ~= "text" and wd ~= "both" and wd ~= "off" then wd = "icons" end
    cfg.WeaknessDisplay = wd
    if type(cfg.MaxIcons) ~= "number" then cfg.MaxIcons = 3 end
    cfg.MaxIcons = math.max(0, math.min(8, math.floor(cfg.MaxIcons + 0.5)))
    if type(cfg.IconSize) ~= "number" then cfg.IconSize = 30 end
    cfg.IconSize = math.max(20, math.min(48, math.floor(cfg.IconSize + 0.5)))
    if type(cfg.BarRaise) ~= "number" then cfg.BarRaise = 0 end
    cfg.BarRaise = math.max(0, math.min(150, math.floor(cfg.BarRaise + 0.5)))
end

-- How weaknesses are shown right now. ShowWeakness is the 1.1 on/off switch and still wins:
-- ShowWeakness = false means nothing at all, whatever WeaknessDisplay says. With it on (the
-- default, and what every 1.1 config has), WeaknessDisplay picks icons, text, both or off.
local function weakMode()
    if not cfg.ShowWeakness then return "off" end
    return cfg.WeaknessDisplay
end
local function wantText()  local m = weakMode(); return m == "text" or m == "both" end
local function wantIcons() local m = weakMode(); return (m == "icons" or m == "both") and cfg.MaxIcons > 0 end
-- Affinities are read (one ~47 ms search per NEW species) only when something will show them.
local function needAffinities() return weakMode() ~= "off" or cfg.ShowImmunityIcons end
-- 1.3.0: normal bars are worked on when they carry numbers OR weakness info. Show numbers off with
-- weaknesses on is the weaknesses-only mode players asked for (566, 4 Oct); before 1.3.0 turning the
-- numbers off cleared the weaknesses too.
local function barsWanted() return cfg.ShowNumbers or needAffinities() end

local function loadConfig()
    local root = modRoot()
    if not root then return end
    local f = io.open(root .. "\\config.txt", "r")
    if not f then log("no config.txt, using defaults"); return end
    for raw in f:lines() do
        -- not reassigned: generic-for variables are const in Lua 5.5, and UE4SS may move to it
        local line = raw:gsub("^%s+", ""):gsub("%s+$", "")
        if line ~= "" and line:sub(1, 1) ~= "#" and line:sub(1, 1) ~= ";" then
            local k, v = line:match("^([%w_]+)%s*=%s*(.-)$")
            if k and v then
                v = v:gsub("%s*[#;].*$", "")
                if not setValue(k, v) then log("unknown config key ignored: " .. k) end
            end
        end
    end
    f:close()
end

-- Shared Mod Menu (docs/design-mod-menu.md): live values arrive as shared variables ModMenu.<id>.<key>,
-- with ModMenu.<id>.rev bumped on each change. Works without Mod Menu installed (every read is guarded).
local MM = { rev = -1 }
local restoreAll   -- forward declaration; defined with the tracking state below
local function mmGet(key)
    local ok, v = pcall(function() return ModRef:GetSharedVariable("ModMenu." .. MOD_ID .. "." .. key) end)
    if ok then return v end
    return nil
end
local function mmPoll()
    local r = mmGet("rev")
    if type(r) ~= "number" or r == MM.rev then return end
    MM.rev = r
    local wasOn = cfg.Enabled and barsWanted()
    local wasBoss = cfg.Enabled and cfg.ShowOnBosses
    for k in pairs(cfg) do
        local v = mmGet(k)
        if v ~= nil then setValue(k, v) end
    end
    sanitise()
    -- Any change may alter what a bar should carry, so every bar re-checks itself once.
    DECO.gen = DECO.gen + 1
    -- Turning the display off must put every bar back the way we found it, not just stop updating.
    if wasOn and not (cfg.Enabled and barsWanted()) then pcall(restoreAll) end
    if wasBoss and not (cfg.Enabled and cfg.ShowOnBosses) and bossReset then pcall(bossReset) end
    if publishState then pcall(publishState) end
    if cfg.Debug then log("settings updated from Mod Menu (rev " .. r .. ")") end
end

-- ----------------------------------------------------------------------------------------- helpers
-- valid() is the single most important function here. Run 1 of the probe crashed the game by
-- calling a method on a component whose owner had just died, and pcall does NOT catch a native
-- crash. Every handle is re-validated immediately before every use, every tick.
local function valid(o)
    if o == nil then return false end
    local ok, v = pcall(function() return o:IsValid() end)
    return ok and v == true
end
local function full(o)
    local ok, n = pcall(function() return o:GetFullName() end)
    return ok and tostring(n) or nil
end

local cachedPC = nil
local function localPC()
    if cachedPC and valid(cachedPC) then return cachedPC end
    cachedPC = nil
    local ok, all = pcall(FindAllOf, "PlayerController")
    if not ok or not all then return nil end
    for _, pc in ipairs(all) do
        if valid(pc) then
            local n = full(pc) or ""
            local okL, isLocal = pcall(function() return pc:IsLocalController() end)
            if not n:find("MainMenu", 1, true) and okL and isLocal then cachedPC = pc; return pc end
        end
    end
    return nil
end

local function localPawn()
    local pc = localPC()
    if not pc then return nil end
    local pawn = nil
    pcall(function() pawn = pc.Pawn end)
    return valid(pawn) and pawn or nil
end

local once = {}
local function logOnce(key, msg)
    if once[key] then return end
    once[key] = true
    log(msg)
end

-- ------------------------------------------------------------------- the health read (proved routes)
-- Cached class handles. StaticFindObject per enemy per tick would be pure waste, and these never
-- change for the life of the process. Re-resolved lazily if a handle ever goes invalid.
local A = { lib = nil, health = nil, maxHealth = nil, tried = false }

local function attrReady()
    if valid(A.lib) and valid(A.health) and valid(A.maxHealth) then return true end
    A.lib       = StaticFindObject("/Script/Dominion.Default__AttributeFunctionLibrary")
    A.health    = StaticFindObject("/Script/Dominion.HealthAttribute")
    A.maxHealth = StaticFindObject("/Script/Dominion.MaxHealthAttribute")
    local ok = valid(A.lib) and valid(A.health) and valid(A.maxHealth)
    if not ok and not A.tried then
        A.tried = true
        log("attribute library not available; falling back to bar fill only")
    end
    return ok
end

-- Returns a number, or nil. char must already be validated by the caller.
--
-- UE4SS puts EVERY out parameter into the FIRST out table, not one per table: the probe logged
-- `outs={V.OutAttributeValue=30.000, V.OutbFound=true}`, both with the V prefix. Reading
-- OutbFound from the second table therefore always yields nil and silently rejects every value,
-- which downgraded the display to a bare percentage. Accept either layout.
local function readAttr(char, attrCls)
    if not attrReady() then return nil end
    local outA, outB = {}, {}
    local ok = pcall(function() A.lib:BP_TryGetFloatAttributeValue(char, attrCls, -1.0, REGSWEEP.mark(outA), REGSWEEP.mark(outB)) end)
    if not ok then return nil end
    local found = outA.OutbFound
    if found == nil then found = outB.OutbFound end
    if found ~= true then return nil end
    local v = outA.OutAttributeValue
    if v == nil then v = outB.OutAttributeValue end
    if type(v) ~= "number" or v < 0 then return nil end
    return v
end

-- ------------------------------------------------------------- weaknesses (proved in game 2026-09-20)
-- What the game knows and never tells you: every enemy blueprint can carry a map of damage-type
-- affinities. Measured live, and it is recognisably RuneScape - a Skeletal Hoplite is WEAK to
-- Crush and RESISTS Slash, Stab and Fire, while a Kebbit carries nothing at all.
--
-- Read through AIAttributesComponent.DamageTypeAffinities, a Map<GameplayTag, EDamageTypeAffinity>.
-- UE4SS ForEach works on it. There is deliberately no use of the per-type float attributes
-- (DamageTypeSlashMultiplierAttribute and friends): they DO read, but every one returns 0.25
-- whether the type is a weakness or a resistance, so they cannot tell the two apart. The map can.
--
-- AFFINITIES ARE PER BLUEPRINT, SO THEY ARE CACHED PER CLASS, NOT PER ENEMY. Every Kebbit alive
-- shares one entry, and a species is resolved once for the whole session. That matters because the
-- only way to reach the component is FindAllOf, which costs ~47 ms on the game thread.
local AFFINITY = { [0] = "weak", [1] = "resist", [2] = "immune" }
local WEAK = {}   -- class key -> { raw = {weak={},resist={},immune={}} }  (raw may be nil: none)
-- 1.3.1: species met outside the scan (the boss bar's owner, at any distance) wait here for the scan's one
-- affinity search: class key -> character. Never resolved per tick.
local AFF_QUEUE = {}

local function classKeyOf(char)
    local k = nil
    pcall(function() k = char:GetClass():GetFullName() end)
    if type(k) == "string" and #k > 0 then return k end
    local f = full(char)
    return f and (f:match("^(%S+)") or f) or nil
end

-- "DamageType.Physical.Crush" -> "Crush"
local function shortTag(tag)
    if type(tag) ~= "string" then return nil end
    return (tag:match("([^.]+)$"))
end

local function affinitiesOf(comp)
    local map = nil
    if not pcall(function() map = comp.DamageTypeAffinities end) or map == nil then return nil end
    local out, any = {}, false
    local list, classImmune = {}, {}
    local ok = pcall(function()
        map:ForEach(function(k, v)
            local tag, val = nil, nil
            pcall(function() tag = k:get().TagName:ToString() end)
            pcall(function() val = v:get() end)
            local s, kind = shortTag(tag), AFFINITY[val]
            -- 1.3.1: "DamageType.DragonWorldEvent" is an internal tag (Imaru, bossbar1007), not a damage type a
            -- player can deal, so it is never shown, as an icon or as text.
            if s and kind and s ~= "DragonWorldEvent" then
                out[kind] = out[kind] or {}
                out[kind][#out[kind] + 1] = s
                -- depth 2 = a whole damage CLASS ("DamageType.Magical"); 3 = one type ("...Magical.Fire")
                local depth = select(2, tag:gsub("%.", ".")) + 1
                list[#list + 1] = { short = s, kind = kind, full = tag, depth = depth }
                if kind == "immune" and depth == 2 then classImmune[s] = true end
                any = true
            end
        end)
    end)
    if not ok or not any then return nil end
    for key, t in pairs(out) do table.sort(t) end
    table.sort(list, function(a, b) return a.full < b.full end)
    -- Stored beside the text lists; the text code only ever reads raw.weak/resist/immune.
    out.list, out.classImmune = list, classImmune
    return out
end

-- Formatted at display time rather than cached as a string, so changing WeaknessFormat in Mod Menu
-- takes effect on the next bar update instead of needing the species to be met again.
-- Keep the second line SHORT. The health text block is centred as a whole, so a very long weakness
-- line widens the block and drags the health line left until the level badge sits on top of it -
-- seen with a Heartworm rendering "immune: Magical, Physical, Ranged", where the badge landed
-- between the 62 and the 70. Abbreviating the type names keeps the block narrow enough that the
-- health number, which is the whole point of the mod, stays clear.
local SHORT = {
    Magical = "Mag", Physical = "Phys", Ranged = "Rng", Corruption = "Corr",
    AxtralProjection = "Astral", Rocksplosion = "Rock",
}
-- 1.3.1: tag code names read as words, the same names Examine 1.1.0 uses ("Axtral" is the tag's own typo).
local TYPE_NAMES = { AxtralProjection = "Astral Projection", DragonFire = "Dragonfire" }
local function typeName(s)
    local n = TYPE_NAMES[s]
    if n then return n end
    return (tostring(s):gsub("(%l)(%u)", "%1 %2"))
end

local function joinTypes(t)
    -- Full names while they fit, abbreviated once the list gets long.
    local out = {}
    for i, v in ipairs(t) do out[i] = typeName(v) end
    local plain = table.concat(out, ", ")
    if #plain <= 18 then return plain end
    for i, v in ipairs(t) do out[i] = SHORT[v] or typeName(v) end
    return table.concat(out, ", ")
end

local function weaknessTextFor(ck)
    if not ck then return nil end
    local e = WEAK[ck]
    if not e or not e.raw then return nil end
    local parts = {}
    local function add(kind, label)
        local t = e.raw[kind]
        if t and #t > 0 then parts[#parts + 1] = label .. ": " .. joinTypes(t) end
    end
    add("weak", "weak")
    if cfg.WeaknessFormat == "weak_resist" then add("resist", "resist") end
    -- Immunity always shows. Swinging a type that does NOTHING is worse than swinging a resisted
    -- one, so hiding it behind a format option would be the wrong default.
    add("immune", "immune")
    if #parts == 0 then return nil end
    return table.concat(parts, "  ")
end

-- Resolve any species we have not met before. Called from the scan, never per tick.
local function resolveWeaknesses(pending)
    if #pending == 0 then return end
    local ok, list = pcall(FindAllOf, "AIAttributesComponent")
    if not ok or type(list) ~= "table" then return end

    -- The component exposes no getter, so it is matched to its actor by owner.
    local byOwner = {}
    for _, c in ipairs(list) do
        if valid(c) then
            local o = nil
            pcall(function() o = c:GetOwner() end)
            if valid(o) then
                local n = full(o)
                if n then byOwner[n] = c end
            end
        end
    end

    for _, p in ipairs(pending) do
        if valid(p.char) then
            local comp = byOwner[full(p.char)]
            -- Record the class either way. A species with no affinities must be remembered as
            -- resolved-and-empty, or every one of them re-triggers a 47 ms FindAllOf forever.
            local raw = valid(comp) and affinitiesOf(comp) or nil
            WEAK[p.ck] = { raw = raw }
            DECO.gen = DECO.gen + 1   -- bars of this species can now get their icons
            if cfg.Debug then
                log("weakness " .. (p.ck:match("[^.:/ ]+$") or p.ck) .. " -> "
                    .. (weaknessTextFor(p.ck) or "none"))
            end
        end
    end
end

-- ------------------------------------------------------------------------------------ enemy tracking
local S = {
    enemies = {},        -- key -> rec
    order = {},          -- keys, for a stable cap
    lastScan = -1e9,
    visible = true,      -- ToggleKey state
    count = 0,
}

-- Every widget we have written into, keyed by the widget's own name. This is deliberately NOT
-- stored on the enemy record: the WIDGET OUTLIVES THE ENEMY (bars are pooled and reused), and an
-- enemy can vanish between two ticks in ways that are awkward to catch -- killed outright,
-- despawned, streamed out, or left as a corpse whose VitalFillValue freezes mid-bar. Trying to
-- spot each of those was unreliable in testing. A sweep over what we touched cannot miss.
-- 1.2.0: the same registry also owns the icon ROW we add and any immunity diamond we un-hide, so
-- one sweep puts back everything we did to a bar, however its enemy vanished.
local TOUCHED = {}   -- widgetName -> { w, text, vis, wroteText, key, row, rowSig, imm = {slot -> {w, vis}} }

-- Register a bar before we change anything on it, capturing its untouched debug text state once.
local function touch(w, key)
    local name = full(w)
    if not name then return nil end
    local e = TOUCHED[name]
    if not e then
        local t, v = nil, nil
        local dbg = nil
        pcall(function() dbg = w.DebugHealthValues end)
        if valid(dbg) then
            pcall(function() t = dbg:GetText():ToString() end)
            pcall(function() v = dbg:GetVisibility() end)
        end
        e = {
            w = w,
            text = (type(t) == "string") and t or "",
            vis = (type(v) == "number") and v or 1,
            key = key,
            imm = {},
        }
        TOUCHED[name] = e
    else
        e.key = key   -- a reused widget now belongs to a different enemy
        e.w = w
    end
    return e
end

-- Put the game's immunity diamonds we un-hid back to the visibility we found them in.
local function restoreImmune(entry)
    for slot, s in pairs(entry.imm or {}) do
        if valid(s.w) then pcall(function() s.w:SetVisibility(s.vis or 1) end) end
        entry.imm[slot] = nil
    end
end

local function removeRow(entry)
    local row = entry.row
    entry.row, entry.rowSig = nil, nil
    if row ~= nil and valid(row) then pcall(function() row:RemoveFromParent() end) end
end

local function restoreEntry(entry)
    if not entry then return end
    local w = entry.w
    -- A GC'd bar takes our row and its diamonds with it; only touch children of a live widget.
    if not valid(w) then entry.row, entry.imm = nil, {}; return end
    removeRow(entry)
    restoreImmune(entry)
    if not entry.wroteText then return end
    local dbg = nil
    pcall(function() dbg = w.DebugHealthValues end)
    if not valid(dbg) then return end
    pcall(function() dbg:SetText(FText(entry.text or "")) end)
    pcall(function() dbg:SetVisibility(entry.vis or 1) end)
end

local unraise   -- forward declaration; defined with the bar height code (1.3.0)
local function drop(key)
    -- An enemy that only LEFT RANGE keeps its component: hand its bar height back.
    if unraise then pcall(unraise, S.enemies[key]) end
    S.enemies[key] = nil   -- the sweep restores the widget on the next tick
end

-- Put back any bar whose enemy is no longer tracked and alive.
local function sweepTouched()
    for name, entry in pairs(TOUCHED) do
        local rec = entry.key and S.enemies[entry.key] or nil
        local live = rec ~= nil and valid(rec.char) and valid(rec.comp)
        if not live then
            pcall(restoreEntry, entry)
            TOUCHED[name] = nil
        end
    end
end

restoreAll = function()
    for name, entry in pairs(TOUCHED) do
        pcall(restoreEntry, entry)
        TOUCHED[name] = nil
    end
    if bossReset then pcall(bossReset) end
    if playerReset then pcall(playerReset) end
    -- Every record must re-apply from scratch if the display comes back.
    DECO.gen = DECO.gen + 1
    for _, rec in pairs(S.enemies) do rec.shown = nil; if unraise then pcall(unraise, rec) end end
end

-- ------------------------------------------------------------------------------- icons (1.2.0)
-- Untinted game art on a flat coloured plate (a textureless Image draws a flat colour). Proven in
-- game 2026-09-24: compass runes read well from 28 px, the steel weapon icons need the plate.
-- Every texture is the player's own install; the mod ships no art.
local RUNE   = "/Game/Art/UI/HUD/Compass_Icons/T_Rune_%s_Regular.T_Rune_%s_Regular"
local STEEL  = "/Game/Art/UI/Icons/Icons_steel_weapons_Misc_armour/T_icon_Steel_1H_%s.T_icon_Steel_1H_%s"
local RETICLE = "/Game/Art/UI/HUD/Reticle/T_HUD_Reticle_%s.T_HUD_Reticle_%s"
local ICON_PATHS = {
    Fire  = RUNE:format("Fire", "Fire"),   Air   = RUNE:format("Air", "Air"),
    Earth = RUNE:format("Earth", "Earth"), Water = RUNE:format("Water", "Water"),
    Slash = STEEL:format("Scimitar", "Scimitar"),
    Stab  = STEEL:format("Dagger", "Dagger"),
    Crush = STEEL:format("Mace", "Mace"),
    -- Ranged has no shipped icon of its own; the game's aiming reticles are simple, high-contrast
    -- glyphs built to read small.
    Ranged = RETICLE:format("ArrowIcon", "ArrowIcon"),
    Arrow  = RETICLE:format("ArrowIcon", "ArrowIcon"),  Arrows = RETICLE:format("ArrowIcon", "ArrowIcon"),
    Bolt   = RETICLE:format("CrossbowBolts", "CrossbowBolts"), Bolts = RETICLE:format("CrossbowBolts", "CrossbowBolts"),
    -- Whole-class weaknesses and resistances (a whole-class IMMUNITY uses the game's own diamond).
    Magical  = RETICLE:format("Magic", "Magic"),
    Physical = STEEL:format("Scimitar", "Scimitar"),
    -- 1.3.1: Imaru is immune to the whole DragonFire class, which has no diamond (bossbar1007). The game's
    -- own antifire buff icon (data/all-paths.txt; not yet loaded in game, a miss is skipped with one log line).
    DragonFire = "/Game/Art/UI/HUD/Survival_Core/Buffs/Buffs_Icons/T_Icon_Buff_FocusedAntiFire.T_Icon_Buff_FocusedAntiFire",
}
-- Whole classes the game has an immunity diamond for (IMM_DEFAULT below). Any other whole-class immunity
-- (DragonFire) goes in the icon row like a single type.
local DIAMOND_CLASS = { Physical = true, Magical = true, Ranged = true }
-- Anything else (Corruption, Force, ...) has no icon and is SKIPPED in the row, with one
-- log line per type. Text mode still names it, so "both" shows everything.

local PLATE = {
    weak   = { R = 0.10, G = 0.50, B = 0.12, A = 0.85 },
    resist = { R = 0.60, G = 0.08, B = 0.08, A = 0.85 },
    immune = { R = 0.12, G = 0.12, B = 0.12, A = 0.90 },
}

local UMG = {}
local function umgClass(name)
    local c = UMG[name]
    if c ~= nil and valid(c) then return c end
    c = StaticFindObject("/Script/UMG." .. name)
    if not valid(c) then return nil end
    UMG[name] = c
    return c
end

local function construct(tree, name)
    local c = umgClass(name)
    if not c then return nil end
    local ok, o = pcall(StaticConstructObject, c, tree)
    if ok and valid(o) then return o end
    return nil
end

-- Textures are loaded fresh per build (cheap once resident) and never kept between ticks: a mod
-- holding a handle to an asset it loaded itself is the Collection Log 2.0 crash pattern.
local MISSING = {}
local function loadTex(path, cache)
    local t = cache[path]
    if t ~= nil then return t or nil end
    if MISSING[path] then return nil end
    local ok, a = pcall(LoadAsset, path)
    if ok and valid(a) then cache[path] = a; return a end
    MISSING[path] = true
    cache[path] = false
    log("icon texture not found, skipping that icon: " .. path)
    return nil
end

-- The icon list for one species: weaknesses first, then immunities to a single type, then
-- resistances, capped at MaxIcons. A whole-class immunity is shown by the game's own diamond
-- instead, unless ShowImmunityIcons is off, in which case it joins the row. 1.3.1: only Physical,
-- Magical and Ranged have a diamond; any other whole class (DragonFire) always goes in the row.
local function iconSpecs(raw)
    local specs, seen = {}, {}
    local function add(kind)
        for _, t in ipairs(raw.list or {}) do
            if #specs >= cfg.MaxIcons then return end
            if t.kind == kind and not (kind == "immune" and t.depth == 2 and cfg.ShowImmunityIcons
                    and DIAMOND_CLASS[t.short]) then
                local p = ICON_PATHS[t.short]
                if not p then
                    logOnce("noicon" .. t.short, "no icon for damage type " .. tostring(t.full)
                        .. "; it is skipped in the icon row (Weakness display 'both' also names it)")
                elseif not seen[kind .. p] then
                    seen[kind .. p] = true
                    specs[#specs + 1] = { path = p, plate = PLATE[kind], kind = kind }
                end
            end
        end
    end
    add("weak"); add("immune"); add("resist")
    return specs
end

local function specsSig(specs, size, padT)
    local parts = { tostring(size), tostring(padT) }
    for _, s in ipairs(specs) do parts[#parts + 1] = s.kind .. "|" .. s.path end
    return table.concat(parts, ";")
end

-- Build a centred row of plated icons inside overlay `ov` of widget `w`, pushed down by padT.
local function buildRow(w, ov, specs, size, padT)
    local tree = nil
    pcall(function() tree = w.WidgetTree end)
    if not valid(tree) or not valid(ov) then return nil end
    local row = construct(tree, "HorizontalBox")
    if not row then return nil end
    local cache, n = {}, 0
    for _, sp in ipairs(specs) do
        local tex = loadTex(sp.path, cache)
        local img = tex and construct(tree, "Image") or nil
        local bg = img and construct(tree, "Image") or nil
        local cell = bg and construct(tree, "Overlay") or nil
        local box = cell and construct(tree, "SizeBox") or nil
        if box then
            pcall(function() img:SetBrushFromTexture(tex, false) end)
            pcall(function() img:SetDesiredSizeOverride({ X = size, Y = size }) end)
            pcall(function() bg:SetColorAndOpacity(sp.plate) end)
            local ok0, s0 = pcall(function() return cell:AddChildToOverlay(bg) end)
            if ok0 and s0 then pcall(function() s0:SetHorizontalAlignment(0); s0:SetVerticalAlignment(0) end) end
            local ok1, s1 = pcall(function() return cell:AddChildToOverlay(img) end)
            if ok1 and s1 then
                pcall(function() s1:SetHorizontalAlignment(0); s1:SetVerticalAlignment(0) end)
                pcall(function() s1:SetPadding({ Left = 2, Top = 2, Right = 2, Bottom = 2 }) end)
            end
            pcall(function() box:SetWidthOverride(size); box:SetHeightOverride(size) end)
            pcall(function() box:AddChild(cell) end)
            local okS, sl = pcall(function() return row:AddChildToHorizontalBox(box) end)
            if okS and sl then
                pcall(function() sl:SetPadding({ Left = 0, Top = 0, Right = 3, Bottom = 0 }) end)
                pcall(function() sl:SetVerticalAlignment(2) end)
            end
            n = n + 1
        end
    end
    if n == 0 then return nil end
    local okR, slot = pcall(function() return ov:AddChildToOverlay(row) end)
    if not okR or not slot then return nil end
    pcall(function() slot:SetHorizontalAlignment(2); slot:SetVerticalAlignment(2) end)
    pcall(function() slot:SetPadding({ Left = 0, Top = padT, Right = 0, Bottom = 0 }) end)
    pcall(function() row:SetVisibility(4) end)   -- SelfHitTestInvisible: never eats a click
    return row
end

-- Replace the entry's row if what it should show has changed. Returns true when it built one.
local function setRow(entry, w, ov, specs, size, padT)
    local sig = (#specs > 0) and specsSig(specs, size, padT) or ""
    if sig == (entry.rowSig or "") and (sig == "" or (entry.row ~= nil and valid(entry.row))) then return false end
    removeRow(entry)
    if sig == "" then return false end
    entry.row = buildRow(w, ov, specs, size, padT)
    entry.rowSig = entry.row and sig or nil
    return entry.row ~= nil
end

-- ------------------------------------------------------------- the game's immunity diamonds (1.2.0)
-- Every enemy bar already carries three WBP_AI_Immunity_C widgets (Left, Right, Bottom), collapsed,
-- each with a FIXED class texture (measured 2026-09-24: Left = Ranged, Right = Magic, Bottom =
-- Melee), and the game never shows them (bShouldRegisterToImmunityDelegates is false). We show one
-- ONLY when the enemy is immune to that WHOLE class. An immunity to one type (Tok-Xil: Fire) must
-- not light the Magic diamond, which would claim it shrugs off all magic.
local IMM_SLOTS = { "ImmunityImage_Left", "ImmunityImage_Right", "ImmunityImage_Bottom" }
local IMM_DEFAULT = { ImmunityImage_Left = "Ranged", ImmunityImage_Right = "Magical", ImmunityImage_Bottom = "Physical" }

-- Which class a diamond shows, read from its own texture (a hard pointer, safe to read), falling
-- back to the measured layout if the texture cannot be read.
local function slotClass(iw, slot)
    local res = nil
    pcall(function()
        local r = iw.WidgetTree.RootWidget
        if not valid(r) then return end
        local img = r:GetChildAt(0)
        if not valid(img) then return end
        local o = img.Brush.ResourceObject
        if valid(o) then res = full(o) end
    end)
    if type(res) == "string" then
        if res:find("Ranged", 1, true) then return "Ranged" end
        if res:find("Magic", 1, true) then return "Magical" end
        if res:find("Melee", 1, true) then return "Physical" end
    end
    return IMM_DEFAULT[slot]
end

local function applyImmune(entry, w, classImmune)
    for _, slot in ipairs(IMM_SLOTS) do
        local iw = nil
        pcall(function() iw = w[slot] end)
        if valid(iw) then
            entry.cls = entry.cls or {}
            local cls = entry.cls[slot]
            if not cls then cls = slotClass(iw, slot); entry.cls[slot] = cls end
            local want = cfg.ShowImmunityIcons and classImmune[cls] == true
            local have = entry.imm[slot]
            if want and not have then
                local v = 1
                pcall(function() v = iw:GetVisibility() end)
                entry.imm[slot] = { w = iw, vis = (type(v) == "number") and v or 1 }
                pcall(function() iw:SetVisibility(4) end)
            elseif have and not want then
                pcall(function() iw:SetVisibility(have.vis or 1) end)
                entry.imm[slot] = nil
            end
        end
    end
end

-- Re-fetch the widget from the component every time. Bars are pooled and reused between enemies,
-- so a widget cached against one enemy can silently belong to another later.
local function barWidget(rec)
    if not valid(rec.comp) then return nil end
    local w = nil
    pcall(function() w = rec.comp:GetUserWidgetObject() end)
    if not valid(w) then return nil end
    -- Widget swapped under us (pooling): force a re-write against the new widget.
    if rec.widget ~= nil and rec.widget ~= w then rec.shown = nil end
    rec.widget = w
    return w
end

local function distanceTo(pawnLoc, char)
    if not pawnLoc then return nil end
    local ok, l = pcall(function() return char:K2_GetActorLocation() end)
    if not ok or type(l) ~= "userdata" and type(l) ~= "table" then return nil end
    local okv, d = pcall(function()
        local dx, dy, dz = l.X - pawnLoc.X, l.Y - pawnLoc.Y, l.Z - pawnLoc.Z
        return math.sqrt(dx * dx + dy * dy + dz * dz) / 100   -- cm -> m
    end)
    if not okv or type(d) ~= "number" then return nil end
    return d
end

-- Discovery. Expensive (~47 ms), so this runs on cfg.ScanSeconds, never per tick.
-- One query only: FindAllOf matches the whole super chain, so AiHealthBarComponent already
-- includes BP_AiHealthBarComponent_C. Never sum subclass queries.
local function scanEnemies()
    local pawn = localPawn()
    if not pawn then return end
    local pawnLoc = nil
    pcall(function() pawnLoc = pawn:K2_GetActorLocation() end)
    if not pawnLoc then return end

    local ok, list = pcall(FindAllOf, "AiHealthBarComponent")
    if not ok or type(list) ~= "table" then return end

    local seen = {}
    local pending = {}   -- species met for the first time, resolved in ONE pass at the end
    local n = 0
    for _, comp in ipairs(list) do
        if n >= cfg.MaxTracked then break end
        if valid(comp) then
            local char, hc = nil, nil
            pcall(function() char = comp.AICharacter end)
            pcall(function() hc = comp.HealthComponent end)
            if valid(char) then
                local key = full(char)
                if key and not key:find("Default__", 1, true) then
                    local d = distanceTo(pawnLoc, char)
                    if d and d <= cfg.MaxDistance then
                        seen[key] = true
                        n = n + 1
                        local rec = S.enemies[key]
                        if not rec then
                            local ck = classKeyOf(char)
                            -- Boss bars are a HUD widget, not this component's world widget, so a
                            -- boss component is tracked only to know a boss is near (see bossTick).
                            local cn = ""
                            pcall(function() cn = comp:GetClass():GetFName():ToString() end)
                            local isBoss = type(cn) == "string" and cn:find("Boss", 1, true) ~= nil
                            rec = { char = char, hc = hc, comp = comp, fill = nil, ck = ck, isBoss = isBoss }
                            S.enemies[key] = rec
                        else
                            -- refresh handles: the component can be rebuilt while the actor lives
                            rec.char, rec.comp = char, comp
                            if valid(hc) then rec.hc = hc end
                        end
                        -- Queue the species, not the individual: one entry per blueprint. Checked
                        -- for known enemies too, so turning weaknesses on later still reads them.
                        local ck = rec.ck
                        if needAffinities() and ck and WEAK[ck] == nil then
                            local dup = false
                            for _, p in ipairs(pending) do
                                if p.ck == ck then dup = true; break end
                            end
                            if not dup then pending[#pending + 1] = { ck = ck, char = char } end
                        end
                    end
                end
            end
        end
    end

    for key in pairs(S.enemies) do
        if not seen[key] then drop(key) end
    end
    S.count = n

    -- 1.3.1: the boss bar's species, queued by bossTick, joins the same single search.
    for ck, char in pairs(AFF_QUEUE) do
        AFF_QUEUE[ck] = nil
        if needAffinities() and WEAK[ck] == nil and valid(char) then
            local dup = false
            for _, p in ipairs(pending) do
                if p.ck == ck then dup = true; break end
            end
            if not dup then pending[#pending + 1] = { ck = ck, char = char } end
        end
    end

    -- One FindAllOf for every new species this pass, after the loop, never inside it.
    if needAffinities() then pcall(resolveWeaknesses, pending) end
end

-- ------------------------------------------------------------------------------------------ display
local function round(x) return math.floor(x + 0.5) end

local function formatHP(cur, max, fmt)
    local pct = (max and max > 0) and (cur / max * 100) or 0
    local pctS = (pct > 0 and pct < 1) and "<1%" or string.format("%d%%", round(pct))
    local c = math.max(0, round(cur))
    if fmt == "current" then return tostring(c) end
    if fmt == "percent" then return pctS end
    if not max or max <= 0 then return tostring(c) end   -- no trustworthy max: never print "/ 0"
    local m = round(max)
    if fmt == "current_max_percent" then return string.format("%d / %d (%s)", c, m, pctS) end
    return string.format("%d / %d", c, m)
end

-- Append the weakness, if there is one, ON ITS OWN LINE.
--
-- The newline is not cosmetic, it is the whole fix. The bar's text block is CENTRE-aligned, so
-- putting the weakness on the same line makes the combined string grow in BOTH directions and the
-- left end slides under the orange level badge: at "12 / 20  weak: Fire  resist: Air" the current
-- HP was occluded and the bar no longer told you how hurt the enemy was (seen on screen
-- 2026-09-21, data/weakness/proof-weak-resist.png).
--
-- On its own line the health line keeps exactly the length and position vanilla gives it, so the
-- number this mod exists to show can never be pushed out by the weakness text, however long that
-- gets. The health readout always wins.
local function withWeakness(text, rec)
    if not wantText() then return text end   -- 1.2.0: icon mode keeps the bar to the HP number
    local wt = weaknessTextFor(rec.ck)
    if not wt then return text end
    -- The block is centred VERTICALLY as well, so a plain "hp\nweak" pair centres on the bar as a
    -- whole and pushes the HP line up into the enemy name (seen 2026-09-24 in both mode). A blank
    -- first line balances it: the HP number is the middle of three lines and sits exactly where the
    -- one-line text sits, ON the bar, with the weakness line hanging below it.
    return "\n" .. text .. "\n" .. wt
end

-- What the bar's text carries in weaknesses-only mode (1.3.0): the weakness line alone, kept on the
-- line BELOW the bar exactly where it sits in "both" mode, so the bar itself stays as vanilla draws
-- it. nil = no text at all (icon mode, or a species with nothing to report).
local function weakOnlyText(rec)
    if not wantText() then return nil end
    local wt = weaknessTextFor(rec.ck)
    if not wt then return nil end
    return "\n\n" .. wt
end

-- text nil = this bar should carry no text of ours: hand back what the game had, if we wrote over it.
local function showOnBar(rec, key, text)
    local w = barWidget(rec)
    if not w then return end
    if text == nil then
        local entry = TOUCHED[full(w) or ""]
        if entry and entry.wroteText then
            local dbg = nil
            pcall(function() dbg = w.DebugHealthValues end)
            if valid(dbg) then
                pcall(function() dbg:SetText(FText(entry.text or "")) end)
                pcall(function() dbg:SetVisibility(entry.vis or 1) end)
            end
            entry.wroteText = false
        end
        return
    end
    local dbg = nil
    pcall(function() dbg = w.DebugHealthValues end)
    if not valid(dbg) then logOnce("nodbg", "this build's health bar has no DebugHealthValues widget"); return end
    -- Capture the untouched state once per WIDGET, before we overwrite it.
    local entry = touch(w, key)
    if entry then entry.wroteText = true end
    pcall(function() dbg:SetText(FText(text)) end)
    pcall(function() dbg:SetVisibility(4) end)   -- ESlateVisibility SelfHitTestInvisible
end

-- Put the icon row and the immunity diamonds on one normal bar.
local function applyDeco(rec, key, w)
    local entry = touch(w, key)
    if not entry then return end
    local raw = rec.ck and WEAK[rec.ck] and WEAK[rec.ck].raw or nil
    applyImmune(entry, w, (raw and raw.classImmune) or {})
    local specs = (raw and wantIcons()) and iconSpecs(raw) or {}
    -- Measured 2026-09-24: with the HP number alone on the bar, a 30 px row sits just under the
    -- bar at 32; a second (weakness text) line needs about 50. Bigger icons need more room.
    local twoLines = wantText() and weaknessTextFor(rec.ck) ~= nil
    local padT = (twoLines and 50 or 32) + (cfg.IconSize - 30)
    local root = nil
    pcall(function() root = w.WidgetTree.RootWidget end)
    if #specs > 0 and not valid(root) then return end
    setRow(entry, w, root, specs, cfg.IconSize, padT)
end

-- ------------------------------------------------------------------------- bar height (1.3.0)
-- Players asked to lift the bar (566, 4 Oct: the weakness icons cover half of some enemies). The bar
-- is a SCREEN-space WidgetComponent with Pivot (0.5, 0.5). MEASURED p1006: SetPivot Y 0.62 lifted it
-- 60 px at 1080p and the game never reset it, so 0.002 per px. The name, level badge, number and our
-- icon row all move with it. SetRenderTranslation also worked; the pivot was picked because it stays
-- on the component, which belongs to this one enemy, while the WIDGET is pooled between enemies.
-- The original pivot is read once per component and put back when the enemy is dropped or the setting
-- goes back to 0.
local PX_PER_PIVOT = 0.002
local function applyRaise(rec)
    local want = cfg.BarRaise or 0
    if rec.raise == want then return end
    if not valid(rec.comp) then return end
    if rec.pivot0 == nil then
        local x, y = nil, nil
        pcall(function() local p = rec.comp.Pivot; x, y = p.X, p.Y end)
        if type(x) ~= "number" or type(y) ~= "number" then rec.raise = want; return end
        rec.pivot0 = { X = x, Y = y }
    end
    local p0 = rec.pivot0
    pcall(function() rec.comp:SetPivot({ X = p0.X, Y = p0.Y + want * PX_PER_PIVOT }) end)
    rec.raise = want
end

unraise = function(rec)
    if rec and rec.pivot0 and (rec.raise or 0) ~= 0 and valid(rec.comp) then
        local p0 = rec.pivot0
        pcall(function() rec.comp:SetPivot({ X = p0.X, Y = p0.Y }) end)
    end
    if rec then rec.raise = nil end
end

-- ------------------------------------------------------------------------------------------- tick
local function updateOne(key, rec)
    -- Re-validate EVERY handle before EVERY use. This is the rule that the probe crash bought.
    if not valid(rec.comp) or not valid(rec.char) then drop(key); return end
    if rec.isBoss or not barsWanted() then return end

    local w = barWidget(rec)
    if not w then return end
    applyRaise(rec)

    -- Icons and immunity diamonds: re-applied only when a setting or this species' data changed,
    -- or the bar widget is a different one, and at most DECO.budget bars per tick.
    local wname = full(w)
    if rec.decoGen ~= DECO.gen or rec.decoW ~= wname then
        if DECO.budget > 0 then
            DECO.budget = DECO.budget - 1
            local ok, err = pcall(applyDeco, rec, key, w)
            if not ok and cfg.Debug then log("decoration failed: " .. tostring(err)) end
            rec.decoGen, rec.decoW = DECO.gen, wname
            rec.shown = nil   -- the text depends on the same settings
        end
    end

    -- Cheap change detector: one float read. Only pay for the attribute calls when it moves.
    local fill = nil
    pcall(function() fill = w.VitalFillValue end)
    if type(fill) ~= "number" then return end

    -- Dead, but the corpse actor can linger. Hand the bar back exactly as we found it and stop
    -- tracking: these widgets are POOLED, so a stale number would otherwise ride along to
    -- whichever enemy borrows the widget next.
    if fill <= 0.0001 then drop(key); return end

    -- VitalFillValue FREEZES at its last value when an enemy dies (measured: a killed Kebbit's
    -- bar still read 0.6), so "fill stopped changing" cannot detect death on its own. Re-verify
    -- liveness against the attribute roughly once a second, even when nothing looks different.
    rec.verify = (rec.verify or 0) + 1
    local mustVerify = rec.verify >= 4
    if mustVerify then rec.verify = 0 end

    local changed = (rec.fill == nil) or (math.abs(fill - rec.fill) > 0.0005)
    if not changed and rec.shown and not mustVerify then return end

    rec.fill = fill

    -- Max rarely changes, so read it once and refresh only occasionally.
    if rec.max == nil or (rec.maxAge or 0) > 20 then
        rec.max = readAttr(rec.char, A.maxHealth)
        rec.maxAge = 0
    else
        rec.maxAge = (rec.maxAge or 0) + 1
    end

    local cur = readAttr(rec.char, A.health)

    -- The liveness test: on a verify pass, an attribute that reports nothing (or zero) means the
    -- actor is gone or dead even though its frozen fill still looks healthy. Give the pooled
    -- widget back now, while we still hold valid handles to restore it with.
    if mustVerify and attrReady() and (cur == nil or cur <= 0) then drop(key); return end

    -- Weaknesses only (1.3.0): the HP reads above still run, because they are what notices a dead
    -- enemy and hands its pooled bar back; only the text changes. rec.shown holds "" for "no text"
    -- so the change detector above keeps working.
    if not cfg.ShowNumbers then
        local text = weakOnlyText(rec)
        if (text or "") ~= rec.shown then
            rec.shown = text or ""
            showOnBar(rec, key, text)
        end
        return
    end

    -- Fall back to the fill fraction, which cannot be wrong because it is what is drawn.
    if cur == nil and rec.max then cur = fill * rec.max end
    if cur == nil then
        if cfg.NumberFormat == "percent" or not rec.max then
            local text = withWeakness(string.format("%d%%", round(fill * 100)), rec)
            if text ~= rec.shown then rec.shown = text; showOnBar(rec, key, text) end
        end
        return
    end

    local text = withWeakness(formatHP(cur, rec.max, cfg.NumberFormat), rec)
    if text ~= rec.shown then
        rec.shown = text
        showOnBar(rec, key, text)
        if cfg.Debug then log((key:match("[^.:]+$") or key) .. " -> " .. text) end
    end
end


-- ------------------------------------------------------------------------------ boss bars (1.2.0)
-- A boss does not use a world health bar: BP_BossAiHealthBarComponent_C's GetUserWidgetObject() is
-- invalid, and the bar is one HUD widget, WBP_AI_Boss_Healthbar_C, created on engagement. It has no
-- DebugHealthValues, so we add our own TextBlock to its bar overlay (proven centred 2026-09-24).
--
-- 1.3.1: the boss bar is read straight from the HUD, at ANY distance and whatever MaxTracked is. Up to 1.3.0
-- it only ran while the normal scan tracked a boss within MaxDistance, so Kuldra at 24 m with MaxDistance 15,
-- and Ulgo behind 5 goblins with MaxTracked 2, had the game's bar up and no number (bossbar1007 D1, D2).
-- Found cheaply: while you are in a world, the HUD subsystem is looked up once (FindFirstOf, cached; while
-- missing re-tried every ScanSeconds, then every 30 s after 5 misses), and the widget and its owner are two
-- property reads on HUDBarsAPI. Only if HUDBarsAPI itself cannot be reached is there one FindAllOf on the
-- widget class, at most every ScanSeconds, and every 30 s after a search that found nothing.
local BOSS = { sub = nil, subTry = -1e9, subMiss = 0, entry = nil, found = nil, findTry = -1e9, findWait = 0 }
local BOSS_BACKOFF = 30

local function className(o)
    local n = ""
    pcall(function() n = o:GetClass():GetFName():ToString() end)
    return type(n) == "string" and n or ""
end

local function hudBarsAPI()
    if BOSS.sub == nil or not valid(BOSS.sub) then
        BOSS.sub = nil
        local now = os.clock()
        local wait = (BOSS.subMiss >= 5) and BOSS_BACKOFF or cfg.ScanSeconds
        if now - BOSS.subTry < wait then return nil end
        BOSS.subTry = now
        local ok, sub = pcall(FindFirstOf, "HUDUISubsystem")
        if not (ok and valid(sub)) then BOSS.subMiss = BOSS.subMiss + 1; return nil end
        BOSS.sub, BOSS.subMiss = sub, 0
    end
    local api = nil
    pcall(function() api = BOSS.sub.HUDBarsAPI end)
    if valid(api) then return api end
    return nil
end

local function onScreen(w)
    local inVp = false
    pcall(function() inVp = w:IsInViewport() end)
    if inVp ~= true then return false end
    local vis = 0
    pcall(function() vis = w:GetVisibility() end)
    return vis ~= 1 and vis ~= 2          -- Collapsed / Hidden
end

local function bossWidget()
    local api = hudBarsAPI()
    if api then
        -- HUDBarsAPI works: its answer is final. No bar on it means no boss bar, never a search.
        BOSS.found, BOSS.findWait = nil, 0
        local w, owner = nil, nil
        pcall(function() w = api.BossHealthBarWidget end)
        pcall(function() owner = api.BossHealthBarWidgetOwner end)
        if valid(w) and onScreen(w) then return w, owner end
        return nil
    end
    if BOSS.found ~= nil and valid(BOSS.found) and onScreen(BOSS.found) then return BOSS.found, nil end
    BOSS.found = nil
    local now = os.clock()
    if now - BOSS.findTry < math.max(cfg.ScanSeconds, BOSS.findWait) then return nil end
    BOSS.findTry = now
    local ok, list = pcall(FindAllOf, "WBP_AI_Boss_Healthbar_C")
    if ok and type(list) == "table" then
        for _, cand in ipairs(list) do
            if valid(cand) then
                local n = full(cand) or ""
                if not n:find("Default__", 1, true) and onScreen(cand) then
                    BOSS.found, BOSS.findWait = cand, 0
                    if cfg.Debug then log("boss bar found by search (HUDBarsAPI unavailable)") end
                    return cand, nil
                end
            end
        end
    end
    BOSS.findWait = BOSS_BACKOFF   -- nothing up: the next search waits 30 s
    return nil
end

-- The boss the bar belongs to: the HUDBarsAPI owner when it resolves to a live AI with health,
-- otherwise the nearest boss the scan is tracking.
local function bossChar(owner)
    if owner ~= nil and valid(owner) then
        local cn = className(owner)
        local c = nil
        if cn:find("HealthBarComponent", 1, true) then
            pcall(function() c = owner.AICharacter end)
        elseif not cn:find("Player", 1, true) and not cn:find("Controller", 1, true) then
            c = owner
        end
        if c ~= nil and valid(c) and readAttr(c, A.maxHealth) then return c end
    end
    local pawn = localPawn()
    local pl = nil
    if pawn then pcall(function() pl = pawn:K2_GetActorLocation() end) end
    local best, bestD = nil, nil
    for _, rec in pairs(S.enemies) do
        if rec.isBoss and valid(rec.char) then
            local d = distanceTo(pl, rec.char) or 1e9
            if bestD == nil or d < bestD then best, bestD = rec.char, d end
        end
    end
    return best
end

bossReset = function()
    local e = BOSS.entry
    BOSS.entry = nil
    if not e or not valid(e.w) then return end
    removeRow(e)
    restoreImmune(e)
    if e.tb ~= nil and valid(e.tb) then pcall(function() e.tb:RemoveFromParent() end) end
    if e.wtb ~= nil and valid(e.wtb) then pcall(function() e.wtb:RemoveFromParent() end) end
end

-- A centered TextBlock of ours in the boss bar's overlay. Returns the block and its overlay slot.
local function bossTextBlock(w, ov)
    local tree = nil
    pcall(function() tree = w.WidgetTree end)
    local tb = valid(tree) and construct(tree, "TextBlock") or nil
    if not tb then return nil, nil end
    local ok, slot = pcall(function() return ov:AddChildToOverlay(tb) end)
    if not (ok and slot) then return nil, nil end
    pcall(function() slot:SetHorizontalAlignment(2); slot:SetVerticalAlignment(2) end)
    pcall(function() tb:SetJustification(1) end)
    pcall(function() tb:SetVisibility(4) end)
    return tb, slot
end

local function bossTick()
    if not (cfg.ShowOnBosses and S.visible) then
        if BOSS.entry then bossReset() end
        return
    end
    -- In a world only (the scan or the player bars have found the local controller): no HUD lookups in menus.
    if not (cachedPC and valid(cachedPC)) then
        if BOSS.entry then bossReset() end
        return
    end
    local w, owner = bossWidget()
    local char = w and bossChar(owner) or nil
    if not w or not valid(char) then
        if BOSS.entry then bossReset() end
        return
    end
    local ck = classKeyOf(char)
    -- A boss met beyond MaxDistance (or past MaxTracked) has not been through the scan: its species waits
    -- for the scan's one affinity search. No search here.
    if ck and WEAK[ck] == nil and needAffinities() then AFF_QUEUE[ck] = char end

    local name = full(w)
    local e = BOSS.entry
    if e and e.name ~= name then bossReset(); e = nil end
    if not e then
        e = { name = name, w = w, imm = {} }
        BOSS.entry = e
    end
    e.w = w
    local ov = nil
    pcall(function() ov = w.WidgetTree.RootWidget:GetChildAt(0) end)
    if not valid(ov) or not className(ov):find("Overlay", 1, true) then
        logOnce("bossov", "boss bar layout not recognised; boss numbers skipped")
        return
    end

    -- HP number alone, centered on the bar. "" in weaknesses-only mode (ShowNumbers off).
    local cur, mx = readAttr(char, A.health), readAttr(char, A.maxHealth)
    if cur ~= nil then
        local text = cfg.ShowNumbers and formatHP(cur, mx, cfg.NumberFormat) or ""
        if text ~= e.shown then
            if e.tb == nil or not valid(e.tb) then e.tb = bossTextBlock(w, ov) end
            if e.tb then
                pcall(function() e.tb:SetText(FText(text)) end)
                e.shown = text
            end
        end
    end

    -- Icon row under the level badge, and the immunity diamonds.
    if e.decoGen ~= DECO.gen or e.ck ~= ck then
        e.decoGen, e.ck = DECO.gen, ck
        local raw = ck and WEAK[ck] and WEAK[ck].raw or nil
        applyImmune(e, w, (raw and raw.classImmune) or {})
        local specs = (raw and wantIcons()) and iconSpecs(raw) or {}
        setRow(e, w, ov, specs, cfg.IconSize, 110 + (cfg.IconSize - 30))
    end

    -- 1.3.1: the weakness line (text/both) is its OWN TextBlock, below the icon row, or where the row sits
    -- when there is none. In 1.3.0 it shared the HP block and covered the level badge (bossbar1007 D4).
    -- Both blocks are centered with a top pad, so a pad moves the center down by half of it: the row's center
    -- sits at (110 + size - 30) / 2, its bottom at 40 + size, and the text center ~13 px below that.
    local wt = (wantText() and weaknessTextFor(ck)) or ""
    local hasRow = e.row ~= nil and valid(e.row)
    local padW = hasRow and (106 + 2 * cfg.IconSize) or 110
    if wt == "" then
        if e.wtb ~= nil then
            if valid(e.wtb) then pcall(function() e.wtb:RemoveFromParent() end) end
            e.wtb, e.wslot, e.wshown, e.wpad = nil, nil, nil, nil
        end
    elseif e.wtb == nil or not valid(e.wtb) or wt ~= e.wshown or padW ~= e.wpad then
        if e.wtb == nil or not valid(e.wtb) then e.wtb, e.wslot = bossTextBlock(w, ov) end
        if e.wtb then
            pcall(function() e.wtb:SetText(FText(wt)) end)
            if e.wslot then pcall(function() e.wslot:SetPadding({ Left = 0, Top = padW, Right = 0, Bottom = 0 }) end) end
            e.wshown, e.wpad = wt, padW
        end
    end
end

-- ---------------------------------------------------------------------- your own bars (1.3.0)
-- Numbers on the player's stamina and special attack bars (asked in a DM, Sep 28: "the
-- stamina number used to show"). The HUD's PlayerVitalsWidget holds HealthBar, StaminaBar and
-- SpecialChargeBar; each derives from PlayerVitalsBarBase, which ships a ValueText TextBlock and a
-- bShouldShowMaxValueText flag (usmap). Values come from the same attribute route as enemy health,
-- on the player's pawn: Health/MaxHealth, Stamina/MaxStamina, SpecialCharge/MaxSpecialCharge.
--
-- MEASURED p1006 (2026-10-06): the HEALTH bar already shows "100/100" in vanilla (the game writes its
-- ValueText on every change), so health is left alone. The stamina and special bars have NO ValueText;
-- their root is a HorizontalBox whose child 1 is the fill Overlay, and a TextBlock we add there, centred,
-- renders and is never touched by the game. The font is copied from the health ValueText so all three
-- bars read alike, and the format follows the game's own "cur/max".
local PB = { widget = nil, findTry = -1e9, bars = {} }   -- bars[field] = { w, tb, shown, fill, age, fmt }
local PLAYER_BARS = {
    { field = "StaminaBar",       cfgKey = "PlayerStamina", cur = "StaminaAttribute",       max = "MaxStaminaAttribute" },
    { field = "SpecialChargeBar", cfgKey = "PlayerSpecial", cur = "SpecialChargeAttribute", max = "MaxSpecialChargeAttribute" },
}
local ATTR = {}
local function attrClass(name)
    local c = ATTR[name]
    if c ~= nil and valid(c) then return c end
    c = StaticFindObject("/Script/Dominion." .. name)
    if not valid(c) then return nil end
    ATTR[name] = c
    return c
end

-- The HUD widget is created once per world. One search, then cached; re-tried at most every 5 s
-- while missing (FindAllOf costs ~47 ms, never per tick).
local function vitalsWidget()
    if PB.widget ~= nil and valid(PB.widget) then return PB.widget end
    PB.widget = nil
    local now = os.clock()
    if now - PB.findTry < 5 then return nil end
    PB.findTry = now
    local ok, list = pcall(FindAllOf, "PlayerVitalsWidget")
    if not ok or type(list) ~= "table" then return nil end
    for _, w in ipairs(list) do
        if valid(w) then
            local n = full(w) or ""
            if not n:find("Default__", 1, true) then PB.widget = w; return w end
        end
    end
    return nil
end

local function resetBar(field)
    local b = PB.bars[field]
    PB.bars[field] = nil
    if b and b.tb ~= nil and valid(b.tb) then pcall(function() b.tb:RemoveFromParent() end) end
end

playerReset = function()
    for _, d in ipairs(PLAYER_BARS) do resetBar(d.field) end
end

-- Our TextBlock on one bar, added once to the bar's fill Overlay (root child 1).
local function barText(bar, field, w)
    local b = PB.bars[field]
    if b and b.w == bar and b.tb ~= nil and valid(b.tb) then return b end
    if b then resetBar(field) end
    local tree, ov = nil, nil
    pcall(function() tree = bar.WidgetTree end)
    pcall(function() ov = bar.WidgetTree.RootWidget:GetChildAt(1) end)
    if not valid(tree) or not valid(ov) or not className(ov):find("Overlay", 1, true) then
        logOnce("pbov" .. field, field .. " layout not recognised; numbers skipped on it")
        return nil
    end
    local tb = construct(tree, "TextBlock")
    if not tb then return nil end
    local ok, slot = pcall(function() return ov:AddChildToOverlay(tb) end)
    if not ok or not slot then return nil end
    pcall(function() slot:SetHorizontalAlignment(2); slot:SetVerticalAlignment(2) end)
    pcall(function() tb:SetJustification(1) end)
    pcall(function() tb:SetVisibility(4) end)
    -- Same look as the game's own health number.
    pcall(function()
        local vt = w.HealthBar.ValueText
        if valid(vt) then tb:SetFont(vt.Font); tb:SetColorAndOpacity(vt.ColorAndOpacity) end
    end)
    b = { w = bar, tb = tb }
    PB.bars[field] = b
    return b
end

local function playerText(cur, max)
    if cfg.PlayerFormat == "percent" then
        if not max or max <= 0 then return nil end
        return string.format("%d%%", round(cur / max * 100))
    end
    if cfg.PlayerFormat == "current" or not max or max <= 0 then return tostring(math.max(0, round(cur))) end
    return string.format("%d/%d", math.max(0, round(cur)), round(max))
end

local function playerTick()
    if not (cfg.PlayerBars and S.visible) then
        if next(PB.bars) then playerReset() end
        return
    end
    local pawn = localPawn()
    if not pawn then return end
    local w = vitalsWidget()
    if not w then return end
    for _, d in ipairs(PLAYER_BARS) do
        if not cfg[d.cfgKey] then
            if PB.bars[d.field] then resetBar(d.field) end
        else
            local bar = nil
            pcall(function() bar = w[d.field] end)
            if valid(bar) then
                local b = barText(bar, d.field, w)
                if b then
                    -- Same change detector as enemy bars: one float read, attribute calls only when the
                    -- drawn fill moves, plus a refresh every ~2 s (max values change with levels and gear).
                    local fill = nil
                    pcall(function() fill = bar.VitalFillValue end)
                    b.age = (b.age or 0) + 1
                    if fill ~= b.fill or b.age >= 8 or b.fmt ~= cfg.PlayerFormat then
                        b.fill, b.age, b.fmt = fill, 0, cfg.PlayerFormat
                        local cc, mc = attrClass(d.cur), attrClass(d.max)
                        local cur = cc and readAttr(pawn, cc) or nil
                        local mx = mc and readAttr(pawn, mc) or nil
                        local text = cur and playerText(cur, mx) or nil
                        if text and text ~= b.shown then
                            b.shown = text
                            pcall(function() b.tb:SetText(FText(text)) end)
                        end
                    end
                end
            end
        end
    end
end

local function tick()
    mmPoll()
    if not cfg.Enabled or not S.visible then
        if next(PB.bars) then pcall(playerReset) end
        return
    end
    local okP, errP = pcall(playerTick)
    if not okP then logOnce("pb:" .. tostring(errP), "player bar error: " .. tostring(errP)) end
    if not (barsWanted() or cfg.ShowOnBosses) then return end
    DECO.budget = 6   -- at most this many bars get their icons (re)built per tick

    local now = os.clock()
    if now - S.lastScan > cfg.ScanSeconds then
        S.lastScan = now
        scanEnemies()
    end

    for key, rec in pairs(S.enemies) do
        local ok, err = pcall(updateOne, key, rec)
        if not ok then
            -- One bad enemy must never take the whole mod down.
            drop(key)
            if cfg.Debug then log("dropped " .. tostring(key) .. ": " .. tostring(err)) end
        end
    end

    sweepTouched()

    local okB, errB = pcall(bossTick)
    if not okB then logOnce("boss:" .. tostring(errB), "boss bar error: " .. tostring(errB)) end
end

-- ------------------------------------------------------------------- what we show, for other mods (1.3.1)
-- Examine 1.1.0 hides the creature lines this mod already draws (asked by the user, 7 Oct). It reads these
-- UE4SS shared variables; they are written at start, after every Mod Menu change and on the ToggleKey, never
-- per tick. Every value is what is ON SCREEN now: Enabled off or the ToggleKey hiding everything turns all the
-- booleans false. Bars only exist on engaged enemies within MaxDistance; the reader checks that itself.
--   EnemyHPNumbers.rev          number  bumped on every publish; read the rest when it changes
--   EnemyHPNumbers.version      string  "1.3.1"
--   EnemyHPNumbers.active       bool    Enabled and not hidden by the ToggleKey
--   EnemyHPNumbers.numbers      bool    HP numbers on normal enemy bars
--   EnemyHPNumbers.bossNumbers  bool    HP numbers on the boss bar
--   EnemyHPNumbers.bossBars     bool    the boss bar gets our decorations at all (ShowOnBosses)
--   EnemyHPNumbers.weak         bool    weaknesses show, text or icons (icon row capped, see iconCap)
--   EnemyHPNumbers.resist       bool    resistances show: text with WeaknessFormat weak_resist, or icons
--   EnemyHPNumbers.immune       bool    single-type and class immunities show (text, or icons)
--   EnemyHPNumbers.immuneClass  bool    the game's own diamond for a WHOLE-class immunity (ShowImmunityIcons)
--   EnemyHPNumbers.text         bool    the text line shows: all weaknesses + immunities, resists if textResist
--   EnemyHPNumbers.textResist   bool    the text line names resistances (weak_resist)
--   EnemyHPNumbers.iconCap      number  icons in the row (MaxIcons) when icons are on, else 0. Row order: weak,
--                                       immune (single type and DragonFire class; Physical/Magical/Ranged class
--                                       too when immuneClass is off), resist. DragonWorldEvent is never shown
--   EnemyHPNumbers.iconTypes    string  comma list of the damage types that HAVE an icon; others are skipped
--   EnemyHPNumbers.maxDistance  number  meters; enemies further away carry nothing of ours
local PUB = { rev = 0 }
publishState = function()
    local on = cfg.Enabled and S.visible
    local text = on and wantText()
    local icons = on and wantIcons()
    local textResist = text and cfg.WeaknessFormat == "weak_resist"
    local types = {}
    for k in pairs(ICON_PATHS) do types[#types + 1] = k end
    table.sort(types)
    local vals = {
        version = VERSION,
        active = on == true,
        numbers = (on and cfg.ShowNumbers) == true,
        bossNumbers = (on and cfg.ShowOnBosses and cfg.ShowNumbers) == true,
        bossBars = (on and cfg.ShowOnBosses) == true,
        weak = (text or icons) == true,
        resist = (textResist or icons) == true,
        immune = (text or icons) == true,
        immuneClass = (on and cfg.ShowImmunityIcons) == true,
        text = text == true,
        textResist = textResist == true,
        iconCap = icons and cfg.MaxIcons or 0,
        iconTypes = table.concat(types, ","),
        maxDistance = cfg.MaxDistance,
    }
    for k, v in pairs(vals) do
        pcall(function() ModRef:SetSharedVariable("EnemyHPNumbers." .. k, v) end)
    end
    PUB.rev = PUB.rev + 1
    pcall(function() ModRef:SetSharedVariable("EnemyHPNumbers.rev", PUB.rev) end)   -- last: readers key on it
end

-- ------------------------------------------------------------------------------------------ start
loadConfig()
sanitise()
pcall(publishState)

-- Keys (keythread-6, 2026-11-04): no RegisterKeyBind at all. A key bind callback runs Lua on UE4SS's key thread
-- while this mod's game-thread loop runs the same Lua state; even a callback that only added 1 to a counter crashed
-- the game under key spam (4/4), and with every key-bind mod off it survived (0/2). pollKeys reads the key from the
-- player controller on the game thread, in its own 33 ms loop (the main tick is too slow to see a quick tap). It only
-- counts up-to-down edges; drainKeys in the main tick does the work, as before.
local KEYS, SEEN = { toggle = 0 }, { toggle = 0 }
local function drainKeys()
    local t = KEYS.toggle
    local n = t - SEEN.toggle
    SEEN.toggle = t
    if n % 2 == 1 then                           -- an even number of presses in one tick cancels out
        S.visible = not S.visible
        if not S.visible then pcall(restoreAll) end
        pcall(publishState)
        log(S.visible and "shown" or "hidden")
    end
end

-- config key name (UE4SS Key names, as in config.txt) -> engine key name for IsInputKeyDown
local function engineKeyName(name)
    local n = tostring(name or ""):upper()
    if n:match("^F%d%d?$") or n:match("^%u$") then return n end
    local digits = { "ZERO", "ONE", "TWO", "THREE", "FOUR", "FIVE", "SIX", "SEVEN", "EIGHT", "NINE" }
    for i, d in ipairs(digits) do
        if n == d then return d:sub(1, 1) .. d:sub(2):lower() end
        if n == "NUM_" .. d then return "NumPad" .. d:sub(1, 1) .. d:sub(2):lower() end
        if n == tostring(i - 1) then return d:sub(1, 1) .. d:sub(2):lower() end
    end
    local other = { HOME = "Home", END = "End", PAGE_UP = "PageUp", PAGE_DOWN = "PageDown", INS = "Insert",
        INSERT = "Insert", DEL = "Delete", DELETE = "Delete", TAB = "Tab", SPACE = "SpaceBar", BACKSPACE = "BackSpace" }
    return other[n]
end

local noKey = (cfg.ToggleKey or ""):lower() == "none" or cfg.ToggleKey == ""
local toggleKeyName = (not noKey) and engineKeyName(cfg.ToggleKey) or nil
if not toggleKeyName and not noKey then
    log("ToggleKey '" .. tostring(cfg.ToggleKey) .. "' is not a recognised key")
end

-- Game thread only. Cheap: one valid() on the cached controller and one key read; no FindAllOf here (mainTick
-- refreshes the controller at most every 3 s while a key is set, also while the numbers are hidden).
local POLL = { key = toggleKeyName and { KeyName = FName(toggleKeyName) } or nil, down = false, pcAt = 0 }
-- kt6 G4 C15 (D17): IsInputKeyDown only (one key read ~47 us); no "just pressed" backup, no Esc read.
local function pollKeys()
    if not POLL.key then return end
    local pc = cachedPC
    if not (pc and valid(pc)) then POLL.down = false; return end
    -- A tap that goes down and up inside one long frame never reads down, but it still reads "just pressed"
    local d, j = false, false
    pcall(function() d = pc:IsInputKeyDown(POLL.key) end)
    if (d == true and not POLL.down) or j == true then KEYS.toggle = KEYS.toggle + 1 end
    POLL.down = (d == true)
end

log("loaded v" .. VERSION .. ". Health numbers on enemy bars, weakness display '" .. weakMode()
    .. "', boss bars " .. (cfg.ShowOnBosses and "on" or "off") .. ".")

-- Game-thread pump with the queue guard used by Open All / Quest Log / Storage Search / Loot
-- Sliders 1.0.4. Hand-rolling this without the pcall and the release-on-failure line HUNG the
-- game once already, so it is copied, not rewritten.
local queued, queuedAt = false, 0
local consecutiveErrors = 0
local halted = false

-- Main loop ON THE GAME THREAD. UE4SS runs LoopAsync callbacks on a separate thread without the lock
-- its game-thread side holds, so a LoopAsync mod's Lua can run on two OS threads at once (measured
-- 2026-09-23: ~1,480 overlaps in 150 jobs on stable and latest UE4SS alike; on the newer build it
-- corrupted a mod's Lua state under load). LoopInGameThreadWithDelay keeps all of it on one thread.
local function mainTick()
    pcall(drainKeys)
    if POLL.key and not (cachedPC and valid(cachedPC)) and os.clock() - POLL.pcAt > 3 then
        POLL.pcAt = os.clock(); pcall(localPC)               -- keeps the key alive while the numbers are hidden
    end
    if halted then return end
    local ok, err = pcall(tick)
    if ok then
        consecutiveErrors = 0
    else
        consecutiveErrors = consecutiveErrors + 1
        if consecutiveErrors <= 3 then log("tick error: " .. tostring(err)) end
        -- Circuit breaker: never sit in a hot failure loop spamming the log.
        if consecutiveErrors >= 25 then
            halted = true
            log("too many consecutive errors; stopping. Report this with UE4SS.log.")
            pcall(restoreAll)
        end
    end
end
local okKeys = POLL.key and pcall(LoopInGameThreadWithDelay, 33, function() pcall(pollKeys) end)
if POLL.key and not okKeys then log("this UE4SS has no LoopInGameThreadWithDelay: ToggleKey is off") end
local okLoop = pcall(LoopInGameThreadWithDelay, 250, function()
    pcall(REGSWEEP.sweep)   -- RegSweep: let go of UE4SS's out-param refs (block at the top of this file)
    local ok, err = pcall(mainTick)
    if not ok then print("main loop error: " .. tostring(err) .. "\n") end
end)
if okLoop then print("[EnemyHPNumbers] main loop on the game thread\n") end
if not okLoop then
    -- Older UE4SS without LoopInGameThreadWithDelay: the previous guarded LoopAsync route.
    local queued, queuedAt = false, 0
    LoopAsync(250, function()
        if queued and os.clock() - queuedAt > 5 then queued = false end
        if queued then return false end
        queued, queuedAt = true, os.clock()
        local sent = pcall(ExecuteInGameThread, function() queued = false; pcall(mainTick) end)
        if not sent then queued = false end
        return false
    end)
end
