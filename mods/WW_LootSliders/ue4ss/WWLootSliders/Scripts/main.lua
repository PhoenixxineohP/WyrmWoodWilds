-- WyrmWoodWilds module: WW_LootSliders
-- Based on "Loot Sliders for Monster Drops" 1.1.1 by Maxxfilth, used with permission.
-- Behaviour is unchanged for now: live DT_LootDropTable scaling, the game-widget
-- slider panel, the pause-menu entry and the dedicated-server rules.
-- Loot Sliders - RuneScape: Dragonwilds
--
-- More loot from creatures and enemies: one slider for how many items drop, one for the chance of
-- drops that are not guaranteed.
--
-- How it works:
--   Creature loot is plain game data. Every enemy row in DT_LootDropTable (and the Dowdun Reach copy)
--   lists its drops with a minimum amount, a maximum amount and a drop chance. After a world loads,
--   this mod scales those numbers in memory, keeping the original values so any slider change is
--   applied from the originals, never on top of an earlier change. Nothing is written to disk and
--   nothing is added to your inventory by the mod: the game drops the loot itself.
--
-- Verified in game on the 1.0 build (2026-09-17):
--   * DataTable:FindRow returns a live row; writing Resources[i].MinimumDropAmount changes the table.
--   * Entering a world loads a fresh copy of the table, so the mod re-checks it every 2 seconds.
--   * A real Giant Rat kill with every drop set to 5 at 100% gave 5 fur, 5 skin scraps, 5 fangs and
--     a stack of 5 meat.
--
-- Not changed: quest items, keys and boss heads (SkipQuestItems), anything that cannot stack (gear,
-- vestiges, unlocks), recipe drops and loot chests. Amounts never exceed the item's stack size.
-- Exceptions, both off by default: IncludeMounts lets the CHANCE slider apply to mount unlock drops,
-- and IncludeVestiges does the same for vestige weapon unlocks. Their amounts are never changed,
-- because one unlock is one mount or one vestige.
-- Scope: loot is decided by whoever hosts the world, so in co-op only the host's settings count. On a DEDICATED
-- SERVER (1.1.0) the server decides: install the mod there and set the values in the server's config.txt
-- (re-read while it runs). A copy on a player's own PC changes nothing on a server.

local TAG = "[LootSliders] "
local function log(msg) print(TAG .. tostring(msg) .. "\n") end

local cfg = {
    Multiplier       = 2.0,    -- drop amount
    ChanceMultiplier = 1.0,    -- drop chance for drops below 100%
    SkipQuestItems   = true,
    IncludeMounts    = false,  -- let the chance slider apply to mount unlock drops (amounts stay at 1)
    IncludeVestiges  = false,  -- same for vestige weapon unlock drops (amounts stay at 1)
    Verbose          = false,
    MenuKey          = "none", -- optional shortcut for the slider panel
    ShowInPauseMenu  = true,   -- adds LOOT DROPS to the pause menu (Esc)
}

local SLIDER_MIN, SLIDER_MAX = 1.0, 10.0

local TABLES = {
    "/Game/Gameplay/Items/LootDropTables/DT_LootDropTable.DT_LootDropTable",
    "/DowdunReach/Gameplay/Items/LootDropTables/DT_LootDropTable_DowdunReach.DT_LootDropTable_DowdunReach",
}

local function valid(o)
    if not o then return false end
    local ok, v = pcall(function() return o:IsValid() end)
    return ok and v
end

local function fname(o)
    local ok, n = pcall(function() return o:GetFName():ToString() end)
    return ok and tostring(n) or "?"
end

local function modRoot()
    local src = (debug.getinfo(1, "S").source or ""):gsub("^@", "")
    local dir = src:match("^(.*)[/\\][^/\\]*$")
    if not dir then return nil end
    return (dir:match("^(.*)[/\\][^/\\]*$"))
end

local function clampRates()
    if type(cfg.Multiplier) ~= "number" or cfg.Multiplier < SLIDER_MIN then cfg.Multiplier = SLIDER_MIN end
    if cfg.Multiplier > SLIDER_MAX then cfg.Multiplier = SLIDER_MAX end
    if type(cfg.ChanceMultiplier) ~= "number" or cfg.ChanceMultiplier < SLIDER_MIN then cfg.ChanceMultiplier = SLIDER_MIN end
    if cfg.ChanceMultiplier > SLIDER_MAX then cfg.ChanceMultiplier = SLIDER_MAX end
end

local function loadConfig()
    local root = modRoot()
    if not root then log("could not locate mod folder, using defaults"); return end
    local path = root .. "\\config.txt"
    local f = io.open(path, "r")
    if not f then log("no config.txt at " .. path .. ", using defaults"); return end
    for raw_line in f:lines() do
        local line = raw_line:gsub("^%s+", ""):gsub("%s+$", "")
        if line ~= "" and line:sub(1, 1) ~= "#" then
            local k, v = line:match("^([%w_]+)%s*=%s*(.+)$")
            if k and v then v = v:gsub("%s*[#;].*$", "") end
            if k and v and cfg[k] ~= nil then
                if type(cfg[k]) == "boolean" then
                    cfg[k] = (v:lower() == "true" or v == "1")
                elseif type(cfg[k]) == "string" then
                    cfg[k] = v:gsub("^%s+", ""):gsub("%s+$", "")
                else
                    local n = tonumber(v)
                    if n then cfg[k] = n else log("bad value for " .. k .. ": " .. v) end
                end
            elseif k then
                log("unknown config key ignored: " .. k)
            end
        end
    end
    f:close()
    clampRates()
    log("config loaded from " .. path)
end

-- Loot tables ------------------------------------------------------------------------------------
-- Per table path: the original values of every drop we may change, taken the first time the table
-- is seen (before this mod has touched it), and a few "sentinel" drops used to notice when the game
-- has loaded a fresh copy of the table.
local loot = {}   -- path -> { entries = {...}, sentinels = {...}, appliedKey = "..." }
local settingsRev = 0

-- One-off boss trophies that quests take from you (read from the quest data, 2026-09-17). Common
-- materials that quests ask for (eggs, fangs, stone...) stay multiplied: every quest check on them is
-- "has at least N" or "take N", so extra copies can only help.
local QUEST_TROPHIES = {
    ITEM_Resources_Kuldra = true,         -- Scorned Wilderness main quest
    ITEM_Resources_DragonsHeart = true,   -- Umbral Sands dragon hunt
    ITEM_Resources_Abyssal_Spine = true,  -- Masterwork Statues
}

local function isQuestLike(name)
    if QUEST_TROPHIES[name] then return true end
    local n = name:lower()
    return n:find("quest", 1, true) or n:find("key_", 1, true) or n:find("_head", 1, true)
end

local function wantedAmounts(e)
    if not e.stackable then return e.min, e.max end
    if cfg.SkipQuestItems and e.quest then return e.min, e.max end
    local m = cfg.Multiplier
    local lo = math.max(1, math.floor(e.min * m + 1e-6))
    local hi = math.max(lo, math.ceil(e.max * m - 1e-6))
    if e.stack and e.stack > 1 then
        hi = math.min(hi, e.stack)
        lo = math.min(lo, hi)
    end
    return lo, hi
end

local function wantedChance(e)
    if not e.stackable then
        -- Mount and vestige unlocks are one-offs, so the amount slider never touches them, but the chance
        -- slider can when their own toggle is on. Every other unstackable drop (gear, other unlocks) stays
        -- exactly as it is.
        local opted = (cfg.IncludeMounts and e.mount) or (cfg.IncludeVestiges and e.vestige)
        if opted and e.chance < 100 then
            return math.min(100.0, e.chance * cfg.ChanceMultiplier)
        end
        return e.chance
    end
    if cfg.SkipQuestItems and e.quest then return e.chance end
    if e.chance >= 100 then return e.chance end
    return math.min(100.0, e.chance * cfg.ChanceMultiplier)
end

local function rowNames(dt)
    local ok, names = pcall(function() return dt:GetRowNames() end)
    if not ok or type(names) ~= "table" then return nil end
    local out = {}
    for _, n in ipairs(names) do
        local s = n
        if type(n) ~= "string" then
            local okS, str = pcall(function() return n:ToString() end)
            s = okS and tostring(str) or nil
        end
        if s then out[#out + 1] = s end
    end
    return out
end

local function snapshot(dt, path)
    local names = rowNames(dt)
    if not names then return nil end
    local entries = {}
    for _, rn in ipairs(names) do
        local okR, row = pcall(function() return dt:FindRow(rn) end)
        if okR and row then
            local okA, res = pcall(function() return row.Resources end)
            local okN, count = pcall(function() return res:GetArrayNum() end)
            if okA and okN and type(count) == "number" then
                for i = 1, count do
                    local okE, e = pcall(function()
                        local r = res[i]
                        local item = r.SpawnedItemData
                        local stack = nil
                        if valid(item) then
                            local okS, s = pcall(function() return item.MaxStackSize end)
                            if okS and type(s) == "number" then stack = s end
                        end
                        local itemName = valid(item) and fname(item) or "?"
                        local cls = ""
                        if valid(item) then
                            local okC, c = pcall(function() return item:GetClass():GetFName():ToString() end)
                            if okC then cls = tostring(c) end
                        end
                        return {
                            row = rn, index = i, item = itemName,
                            min = r.MinimumDropAmount, max = r.MaximumDropAmount, chance = r.DropChance,
                            stack = stack,
                            stackable = (stack ~= nil and stack > 1 and not itemName:find("^DA_")),
                            quest = isQuestLike(itemName) and true or false,
                            -- a one-off mount unlock (class ConsumableMountUnlocker, e.g. DA_Consumabe_Mount_TerrorBird_01_03)
                            mount = (cls == "ConsumableMountUnlocker")
                                    or (itemName:find("^DA_") ~= nil and itemName:lower():find("mount", 1, true) ~= nil),
                            -- a one-off vestige weapon unlock (DA_Consumable_Vestige_*, seen at 2% and 3% in the tables)
                            vestige = (cls:lower():find("vestige", 1, true) ~= nil)
                                    or (itemName:find("^DA_") ~= nil and itemName:lower():find("vestige", 1, true) ~= nil),
                        }
                    end)
                    if okE and e and type(e.min) == "number" and type(e.max) == "number" and type(e.chance) == "number" then
                        entries[#entries + 1] = e
                    end
                end
            end
        end
    end
    return entries
end

local function settingsKey()
    return string.format("%.2f|%.2f|%s|%s|%s", cfg.Multiplier, cfg.ChanceMultiplier,
        tostring(cfg.SkipQuestItems), tostring(cfg.IncludeMounts), tostring(cfg.IncludeVestiges))
end

-- Up to 4 drops whose wanted value differs from the original. If any of them no longer holds the
-- value we wrote, the table is not in our patched state (fresh copy, or settings changed).
local function pickSentinels(state)
    local s = {}
    for _, e in ipairs(state.entries) do
        local lo, hi = wantedAmounts(e)
        local ch = wantedChance(e)
        if lo ~= e.min or hi ~= e.max or math.abs(ch - e.chance) > 0.001 then
            s[#s + 1] = { e = e, lo = lo, hi = hi, ch = ch }
            if #s >= 4 then break end
        end
    end
    return s
end

local function sentinelsHold(dt, state)
    for _, s in ipairs(state.sentinels) do
        local ok, same = pcall(function()
            local r = dt:FindRow(s.e.row).Resources[s.e.index]
            return r.MinimumDropAmount == s.lo and r.MaximumDropAmount == s.hi and math.abs(r.DropChance - s.ch) < 0.001
        end)
        if not ok or not same then return false end
    end
    return true
end

local function apply(dt, path, state)
    local t0 = os.clock()
    local changed, rows = 0, {}
    for _, e in ipairs(state.entries) do
        local lo, hi = wantedAmounts(e)
        local ch = wantedChance(e)
        local r = rows[e.row]
        if not r then
            local okR, row = pcall(function() return dt:FindRow(e.row) end)
            r = okR and row or false
            rows[e.row] = r
        end
        if r then
            local ok = pcall(function()
                local x = r.Resources[e.index]
                if x.MinimumDropAmount ~= lo then x.MinimumDropAmount = lo end
                if x.MaximumDropAmount ~= hi then x.MaximumDropAmount = hi end
                if math.abs(x.DropChance - ch) > 0.001 then x.DropChance = ch end
            end)
            if ok and (lo ~= e.min or hi ~= e.max or math.abs(ch - e.chance) > 0.001) then
                changed = changed + 1
                if cfg.Verbose then
                    log(string.format("%s %s: %d-%d @%.0f%% -> %d-%d @%.0f%%", e.row, e.item, e.min, e.max, e.chance, lo, hi, ch))
                end
            end
        end
    end
    state.sentinels = pickSentinels(state)
    state.appliedKey = settingsKey()
    local short = path:match("%.([^%.]+)$") or path
    log(string.format("%s: %d of %d drops changed (amount x%.1f, chance x%.1f) in %.0f ms",
        short, changed, #state.entries, cfg.Multiplier, cfg.ChanceMultiplier, (os.clock() - t0) * 1000))
end

local lastSettingsChange = 0
local SETTLE_SECONDS = 8
local seenSince = {}   -- path -> os.clock() when the table was first seen in a loaded world
local function lootTick(inWorld)
    local now = os.clock()
    if now - lastSettingsChange < 1.0 then return end        -- let a slider drag settle first
    for _, path in ipairs(TABLES) do
        local dt = nil
        if inWorld then pcall(function() dt = StaticFindObject(path) end) end
        if not valid(dt) then
            seenSince[path] = nil
        elseif not seenSince[path] then
            -- A table can show up while the world is still loading it. Leave it alone until the
            -- player is in the world and the table has been there a few seconds.
            seenSince[path] = now
        elseif now - seenSince[path] >= SETTLE_SECONDS then
            local state = loot[path]
            if not state then
                local entries = snapshot(dt, path)
                if entries and #entries > 0 then
                    state = { entries = entries, sentinels = {}, appliedKey = nil }
                    loot[path] = state
                    local skipped, mounts, vestiges = 0, 0, 0
                    for _, e in ipairs(entries) do
                        if not e.stackable or e.quest then skipped = skipped + 1 end
                        if e.mount then mounts = mounts + 1 end
                        if e.vestige then vestiges = vestiges + 1 end
                    end
                    log(string.format("found %s: %d drops (%d are gear, unlocks or quest items, %d of those are mounts, %d vestiges)",
                        path:match("%.([^%.]+)$") or path, #entries, skipped, mounts, vestiges))
                end
            end
            if state then
                if state.appliedKey ~= settingsKey() or not sentinelsHold(dt, state) then
                    apply(dt, path, state)
                end
            end
        end
    end
end

loadConfig()

-- The local, in-world player controller (never the front-end one, never a remote player's).
-- FindAllOf walks every object in the game (about 50 ms on the game thread, measured 2026-09-17),
-- so the controller is cached and a missing one is looked for at most every 3 seconds.
local cachedPC, nextPCScan = nil, 0
local function localPC()
    if cachedPC and valid(cachedPC) then
        local okL, isLocal = pcall(function() return cachedPC:IsLocalController() end)
        if okL and isLocal then return cachedPC end
    end
    cachedPC = nil
    local now = os.clock()
    if now < nextPCScan then return nil end
    nextPCScan = now + 3
    local ok, all = pcall(FindAllOf, "PlayerController")
    if not ok or not all then return nil end
    for _, pc in ipairs(all) do
        if valid(pc) then
            local okN, n = pcall(function() return pc:GetFullName() end)
            local okL, isLocal = pcall(function() return pc:IsLocalController() end)
            if okN and not tostring(n):find("MainMenu", 1, true) and okL and isLocal then cachedPC = pc; return pc end
        end
    end
    return nil
end

-- BEGIN pause-entry (tools/test_pausemenu_pad_offline.lua loads this block on its own)
-- Pause menu entry -------------------------------------------------------------------------------
-- Adds this mod to the game's own pause menu (Esc), styled exactly like SETTINGS, so no function key
-- is needed. Verified 2026-09-16: WBP_PauseMenuScreen_C.VerticalBox_PauseMenu holds
-- WBP_DomAllCapsButton_C buttons, and CommonButtonBase:HandleButtonClicked fires for a Lua-created
-- button. Clicks are only recorded inside the hook; the work happens on the next tick.
-- Same block in every mod; each mod sets MENU.label, MENU.onOpen and optionally MENU.onClose and
-- MENU.labelFn (returns the current label, for buttons whose text changes).
-- Controller (pad batch A, 2026-10-06): see padPollEntry / padCloseStep above menuTick; a mod with a
-- panel also sets MENU.isOpen.
local MENU = { label = "MOD", onOpen = nil, onClose = nil, labelFn = nil, shownLabel = nil, btn = nil, btnName = nil, pm = nil, closeName = nil, pending = nil, hooked = false, wait = 0, broken = false }
local ALLCAPS = "/Game/UI/Common/WBP_DomAllCapsButton"

local function makeGameButton(pc, label, like)
    local cls = nil
    pcall(function() LoadAsset(ALLCAPS) end)
    pcall(function() cls = StaticFindObject(ALLCAPS .. ".WBP_DomAllCapsButton_C") end)
    if not valid(cls) then return nil end
    local wbl = StaticFindObject("/Script/UMG.Default__WidgetBlueprintLibrary")
    local b = nil
    pcall(function() b = wbl:Create(pc, cls, pc) end)
    if not valid(b) then return nil end
    if valid(like) then
        pcall(function() b:SetStyle(like.Style) end)
        pcall(function() b:SetTextTransformPolicy(like.TextTransformPolicy) end)
        pcall(function() b.bCenterAlignText = like.bCenterAlignText end)
        pcall(function() b.LeftAlignTextPadding = like.LeftAlignTextPadding end)
        pcall(function() b.bScrollText = like.bScrollText end)
    end
    pcall(function() b:SetLabelText(FText(label)) end)
    return b
end

-- The game creates its pause menu the first time Esc is pressed. Searching for it with FindFirstOf
-- walks every object (35-50 ms on the game thread), so instead the game tells us when one is created
-- (the callback only stores it), plus one fallback search shortly after Esc.
local pauseSeen, pauseKnown, pauseLookAt = {}, nil, 0
pcall(NotifyOnNewObject, "/Script/Dominion.PauseMenuScreen", function(obj) pauseSeen[#pauseSeen + 1] = obj end)
-- (the Esc that arms the fallback search is read by the game-thread key poll, pollKeys, near the end of this file)
local function usablePause(pm)
    if not valid(pm) then return false end
    local okN, n = pcall(function() return pm:GetFName():ToString() end)
    return okN and not tostring(n):find("^Default__")
end
local function findPauseMenu()
    if valid(MENU.pm) then return MENU.pm end
    while #pauseSeen > 0 do                            -- newest first
        local pm = table.remove(pauseSeen)
        if usablePause(pm) then pauseSeen = {}; pauseKnown = pm end
    end
    if usablePause(pauseKnown) then return pauseKnown end
    if pauseLookAt > 0 and os.clock() >= pauseLookAt then
        pauseLookAt = 0
        local ok, pm = pcall(FindFirstOf, "WBP_PauseMenuScreen_C")
        if ok and usablePause(pm) then pauseKnown = pm; return pm end
    end
    return nil
end

local function hookClicks()
    if MENU.hooked then return end
    MENU.hooked = true
    local ok = pcall(RegisterHook, "/Script/CommonUI.CommonButtonBase:HandleButtonClicked", function(self)
        local okN, n = pcall(function() return self:get():GetFullName() end)
        if not okN then return end
        if n == MENU.btnName then MENU.pending = "open"
        elseif MENU.closeName and n == MENU.closeName then MENU.pending = "close" end
    end)
    if not ok then log("could not watch menu clicks; use the key instead") end
end

local function menuHas(box, w)
    local ok, idx = pcall(function() return box:GetChildIndex(w) end)
    return ok and type(idx) == "number" and idx >= 0
end

-- BEGIN pause-list-fit (the same block in every mod with a pause entry; tools/test_pausemenu_pad_offline.lua checks every copy)
-- The game's VerticalBox_PauseMenu sits in a CanvasPanelSlot 680x205 with AutoSize off. Entries drawn below that
-- box still take a mouse click, but a controller's D-pad stops at the last entry near it (run c1006c, 2026-10-06:
-- 15 entries, Down stopped at the 9th). AutoSize on reached every entry but moved the list up ~145 px, under the
-- logo. So this grows the slot's height to the list's desired height and moves its offset so the TOP edge stays
-- where the game put it (non-stretched slot: top = Offsets.Top - Alignment.Y * height). It never shrinks the slot,
-- and every mod runs the same math, so several mods calling it agree: a call with nothing new is a no-op. Called
-- after our entry is added (force) and on every later tick, where it only reads the entry count and the height,
-- and measures again when either changed (another mod added an entry, or the game reset the slot).
local fitPauseList = nil
do
    local FIT = { n = -1, h = -1, again = 0, warned = false }
    local function rd(f)
        local ok, v = pcall(f)
        if ok and type(v) == "number" and v == v then return v end
        return nil
    end
    function fitPauseList(box, force)
        if force then FIT.again = 3 end                       -- the new button's size settles over a layout pass or two
        if not valid(box) then return nil end
        local slot = nil
        pcall(function() slot = box.Slot end)
        if not valid(slot) then return nil end
        local n = rd(function() return box:GetChildrenCount() end)
        local h = rd(function() return slot:GetOffsets().Bottom end)
        if not (n and h) then return nil end
        if n == FIT.n and FIT.again <= 0 and h >= FIT.h - 0.5 then return h end
        FIT.n = n
        FIT.h = h
        if FIT.again > 0 then FIT.again = FIT.again - 1 end
        local auto = false
        pcall(function() auto = slot:GetAutoSize() end)
        if auto == true then return h end                     -- already sized by its content
        local top = rd(function() return slot:GetOffsets().Top end)
        local left = rd(function() return slot:GetOffsets().Left end)
        local right = rd(function() return slot:GetOffsets().Right end)
        local minY = rd(function() return slot:GetAnchors().Minimum.Y end)
        local maxY = rd(function() return slot:GetAnchors().Maximum.Y end)
        local alY = rd(function() return slot:GetAlignment().Y end)
        if not (top and left and right and minY and maxY and alY) then return nil end
        if math.abs(maxY - minY) > 0.0001 then                -- stretched: its height comes from the parent
            if not FIT.warned then FIT.warned = true; log("pause list: stretched slot, height left to the game") end
            return h
        end
        pcall(function() box:ForceLayoutPrepass() end)
        local need = rd(function() return box:GetDesiredSize().Y end)
        if not need or need <= 0 then
            if not FIT.warned then FIT.warned = true; log("pause list: could not read its desired height") end
            return nil
        end
        need = math.ceil(need)
        if need <= h + 0.5 then return h end                  -- tall enough already: never shrink
        local edge = top - alY * h                            -- the top edge the game laid out
        local ok = pcall(function() slot:SetOffsets({ Left = left, Top = edge + alY * need, Right = right, Bottom = need }) end)
        if not ok then return nil end
        FIT.h = need
        log(string.format("pause list: %d entries, height %d -> %d, top edge kept at %d", n, math.floor(h + 0.5), need, math.floor(edge + 0.5)))
        return need
    end
end
-- END pause-list-fit

local function ensureMenuButton()
    if valid(MENU.pm) and valid(MENU.btn) then
        local box = MENU.pm.VerticalBox_PauseMenu
        if valid(box) and menuHas(box, MENU.btn) then
            fitPauseList(box)
            if MENU.labelFn then
                local l = MENU.labelFn()
                if l ~= MENU.shownLabel then pcall(function() MENU.btn:SetLabelText(FText(l)) end); MENU.shownLabel = l end
            end
            return
        end
    end
    if MENU.broken then return end
    if MENU.wait > 0 then MENU.wait = MENU.wait - 1; return end
    MENU.wait = 4
    MENU.pm = nil
    local pc = localPC()                               -- no world, no pause menu: skip the object search
    if not pc then return end
    local pm = findPauseMenu()
    if not pm then return end
    local box = pm.VerticalBox_PauseMenu
    if not valid(box) then return end
    local label = MENU.labelFn and MENU.labelFn() or MENU.label
    local b = makeGameButton(pc, label, pm.SettingsButton)
    if not b then return end
    -- Mod entries (ours and any other mod's) go between SETTINGS and the exits, sorted by label so
    -- the order is the same every launch whatever order the mods load in.
    local own = {}
    for _, name in ipairs({ "ResumeButton", "AgilityCourseSection", "PlayerListButton", "WorldDetails",
                            "SettingsButton", "ExitToMainMenuButton", "ExitToDesktopMenu" }) do
        local w = pm[name]
        if valid(w) then own[w:GetFullName()] = true end
    end
    local function sortKey(w)
        local okL, l = pcall(function() return w.ButtonLabel:ToString() end)
        l = okL and tostring(l) or ""
        return (l:gsub("^SHOW ", ""):gsub("^HIDE ", ""))
    end
    local extras = { b }
    for i = box:GetChildrenCount() - 1, 0, -1 do
        local c = box:GetChildAt(i)
        if valid(c) and not own[c:GetFullName()] then extras[#extras + 1] = c end
    end
    local exits = {}
    for _, name in ipairs({ "ExitToMainMenuButton", "ExitToDesktopMenu" }) do
        local e = pm[name]
        if valid(e) and menuHas(box, e) then exits[#exits + 1] = e end
    end
    for _, w in ipairs(extras) do if w ~= b then pcall(function() box:RemoveChild(w) end) end end
    for _, e in ipairs(exits) do pcall(function() box:RemoveChild(e) end) end
    table.sort(extras, function(x, y) return sortKey(x) < sortKey(y) end)
    for _, w in ipairs(extras) do pcall(function() box:AddChildToVerticalBox(w) end) end
    for _, e in ipairs(exits) do pcall(function() box:AddChildToVerticalBox(e) end) end
    MENU.pm, MENU.btn, MENU.btnName = pm, b, b:GetFullName()
    if not menuHas(box, b) then                        -- never stack duplicates if the check itself fails
        MENU.broken = true
        log("pause menu button could not be confirmed; use the key instead")
        return
    end
    fitPauseList(box, true)                          -- c1006c: grow the list so a D-pad reaches every entry, top kept
    hookClicks()
    pcall(function() b:SetIsSelectable(true) end)      -- after it is built: a pad's A then selects it (padPollEntry)
    MENU.shownLabel = label
    log("added " .. MENU.label .. " to the pause menu")
end

-- Controller (pad batch A, 2026-10-06). A pad's A clicks CommonUI buttons from C++, so the click hook
-- above never fires for it (Mod Menu 1.0.12 probes, 2026-09-29). A SELECTABLE button does get selected
-- by it: selected for a full tick with no hook claim = a pad press. SetIsSelected(false) is ignored on
-- these buttons; toggling SetIsSelectable clears the selection. Same route as Mod Menu 1.0.14, Storage
-- Search 2.1 and Dev Menu 1.0.1 (pad open 20/20 there); like Dev Menu, the entry is only read while the
-- pause menu is open. The panel the entry opens is drawn over the game and gets no pad input, so B closes
-- it (Dev Menu 1.0.1: pc:IsInputKeyDown(Gamepad_FaceButton_Right) reads true from the game thread while B
-- is held), and so does Start for a panel the pad opened (Start opens the pause menu UNDER the panel,
-- where nothing can be chosen; Dev Menu closes both, Start 5/5). A mod with a panel sets MENU.isOpen
-- (returns true while it is up); without it the pad only presses the entry.
local PAD_B = nil
-- kt6 G1: B presses counted by the 33 ms key poll (pollKeys). The 200 ms tick alone read B down on about half of
-- the 80 ms pad taps (2 of 4 missed, G1 test); padCloseStep takes either.
local PADB = { n = 0, seen = 0, down = false }
local function padUnselect(b)
    if not valid(b) then return end
    pcall(function() b:SetIsSelectable(false) end)
    pcall(function() b:SetIsSelectable(true) end)
end

local function pauseActive()
    if not valid(MENU.pm) then return false end
    local ok, act = pcall(function() return MENU.pm:IsActivated() end)
    return ok and act == true
end

-- A pad-opened panel runs in game-and-UI input, like Dev Menu 1.0.1 where B (IsInputKeyDown) and Start were
-- measured. The panels' own UI-only mode keeps every key from the game (measured for Esc, 2026-09-17), so B
-- would likely never reach IsInputKeyDown and Start would not open the pause menu. Mouse-opened panels keep
-- UI-only (no click-through, CabolaDK report). Closing hands input back through the mod's own closePanel.
local function padInputMode()
    if not (MENU.isOpen and MENU.isOpen()) then return end
    local pc = localPC()
    if not pc then return end
    local wbl = StaticFindObject("/Script/UMG.Default__WidgetBlueprintLibrary")
    local ok = pcall(function() wbl:SetInputMode_GameAndUIEx(pc, nil, 0, false, false) end)
    if not ok then log("controller: could not switch the input mode; Esc closes the panel") end
end

local function padPollEntry()
    if MENU.pending or not valid(MENU.btn) or not pauseActive() then MENU.seen = false; return end
    local ok, sel = pcall(function() return MENU.btn:GetSelected() end)
    if not (ok and sel == true) then MENU.seen = false; return end
    if not MENU.seen then MENU.seen = true; return end      -- give the mouse hook a full tick to claim it
    MENU.seen = false
    MENU.pending = "padopen"                                -- same route as a click (menuTick clears it)
end

local function padCloseStep()
    if (MENU.padWait or 0) > 0 then MENU.padWait = MENU.padWait - 1; return end
    local start = MENU.byPad and pauseActive()              -- mouse-opened panels: unchanged
    local b = false
    if not start then
        local pc = localPC()
        if pc then
            if not PAD_B then PAD_B = { KeyName = FName("Gamepad_FaceButton_Right") } end
            pcall(function() b = pc:IsInputKeyDown(PAD_B) end)
        end
        if PADB.n ~= PADB.seen then b = true end
    end
    PADB.seen = PADB.n
    if not (start or b == true) then return end
    if start then pcall(function() MENU.pm:Resume() end) end
    MENU.byPad = nil
    if MENU.onClose then
        local ok, err = pcall(MENU.onClose)
        if not ok then log("menu error: " .. tostring(err)) end
    end
    log("closed with the controller (" .. (start and "Start" or "B") .. ")")
end

local function menuTick()
    if MENU.pending == "open" or MENU.pending == "padopen" then
        MENU.byPad = MENU.pending == "padopen"
        MENU.pending = "open2"
        padUnselect(MENU.btn)                          -- a mouse click selects it too; not a pad press
        pcall(function() MENU.pm:Resume() end)          -- close the pause menu first
    elseif MENU.pending == "open2" then
        MENU.pending = nil
        MENU.padWait = 1                               -- one tick for the pause menu to finish closing
        local ok, err = pcall(MENU.onOpen)
        if not ok then log("menu error: " .. tostring(err)) end
        if MENU.byPad then padInputMode() end          -- so B and Start reach the game (Dev Menu route)
    elseif MENU.pending == "close" then
        MENU.pending = nil
        if MENU.onClose then pcall(MENU.onClose) end
    elseif MENU.isOpen and MENU.isOpen() then
        padCloseStep()                                 -- B (or Start, pad-opened) closes the panel
    elseif cfg.ShowInPauseMenu then
        MENU.byPad = nil
        ensureMenuButton()
        padPollEntry()                                 -- entry selected with no click hook = pad A
    end
end
-- END pause-entry

-- Mod Menu (optional) ------------------------------------------------------------------------------
-- With Mod Menu installed, settings changed in Esc > MODS arrive as UE4SS shared variables and apply
-- straight away. Without it this does nothing and config.txt works as before.
local MODMENU_ID = "LootSliders"
local mmRev = nil
local function modMenuSync(apply)
    local ok, rev = pcall(function() return ModRef:GetSharedVariable("ModMenu." .. MODMENU_ID .. ".rev") end)
    if not ok or type(rev) ~= "number" or rev == mmRev then return end
    if mmRev ~= nil then log("settings updated from Mod Menu") end
    mmRev = rev
    apply(function(key)
        local okV, v = pcall(function() return ModRef:GetSharedVariable("ModMenu." .. MODMENU_ID .. "." .. key) end)
        if okV then return v end
        return nil
    end)
end

local function modMenuApply(get)
    for _, k in ipairs({ "Multiplier", "ChanceMultiplier", "SkipQuestItems", "IncludeMounts", "IncludeVestiges", "Verbose" }) do
        local v = get(k)
        if v ~= nil and type(v) == type(cfg[k]) then cfg[k] = v end
    end
    clampRates()
    lastSettingsChange = os.clock()
end

-- In-game panel: two sliders built from the game's own widgets ------------------------------------
local SLIDERS = {
    { key = "Multiplier",       label = "Drop amount" },
    { key = "ChanceMultiplier", label = "Drop chance" },
}
local panel = { open = false, widgets = {}, sliders = {}, dirty = false }

local function loadWidgetClass(pkg)
    local asset = pkg:match("([^/]+)$")
    pcall(function() LoadAsset(pkg) end)
    local c = nil
    pcall(function() c = StaticFindObject(pkg .. "." .. asset .. "_C") end)
    return valid(c) and c or nil
end

local function saveConfig()
    local root = modRoot()
    if not root then log("cannot save: mod folder not found"); return end
    local path = root .. "\\config.txt"
    local lines = {}
    local f = io.open(path, "r")
    if f then for line in f:lines() do lines[#lines + 1] = line end f:close() end
    local written = {}
    for i, line in ipairs(lines) do
        local k = line:match("^%s*([%w_]+)%s*=")
        for _, s in ipairs(SLIDERS) do
            if k == s.key then lines[i] = string.format("%s = %.1f", s.key, cfg[s.key]); written[s.key] = true end
        end
    end
    for _, s in ipairs(SLIDERS) do
        if not written[s.key] then lines[#lines + 1] = string.format("%s = %.1f", s.key, cfg[s.key]) end
    end
    local out = io.open(path, "w")
    if not out then log("cannot save: " .. path .. " is not writable"); return end
    out:write(table.concat(lines, "\n") .. "\n")
    out:close()
    log("saved rates to config.txt")
end

-- Click guard (keythread-6, 2026-11-04). Keys are now polled on the game thread (pollKeys), and UI-only input mode
-- keeps every key from the player controller, so the panel runs in game-and-UI mode. With game-and-UI alone, a
-- click that misses a button falls through to the game and swings your weapon (CabolaDK, 2026-09-17). While the
-- panel is up, one extra input context at a high priority maps the mouse buttons, mouse movement, the wheel, the
-- game keyboard keys and Esc to an action that consumes them and does nothing (Mod Menu pad edit swallow route).
local GUARD_KEYS = { "LeftMouseButton", "RightMouseButton", "MiddleMouseButton", "ThumbMouseButton",
    "ThumbMouseButton2", "MouseX", "MouseY", "Mouse2D", "MouseWheelAxis", "MouseScrollUp", "MouseScrollDown", "Escape",
    -- keythread-6 D8 (user: "Block them too"): the game's keyboard keys (movement, jump, sprint, crouch, interact,
    -- inventory, hotbar), so W does not walk you while the panel is up. The key poll still reads them (Q0).
    "SpaceBar", "LeftShift", "RightShift", "LeftControl", "RightControl", "LeftAlt", "RightAlt", "Tab", "Enter",
    "Zero", "One", "Two", "Three", "Four", "Five", "Six", "Seven", "Eight", "Nine" }
for c = 65, 90 do GUARD_KEYS[#GUARD_KEYS + 1] = string.char(c) end   -- A to Z
local GUARD = { imc = nil, ia = nil, sub = nil, on = false, broken = nil, prio = 10000 }
local function guardBuild()
    if valid(GUARD.imc) and valid(GUARD.ia) then return true end
    if GUARD.broken then return false end
    local fn, names = nil, {}
    pcall(function() fn = StaticFindObject("/Script/EnhancedInput.InputMappingContext:MapKey") end)
    if valid(fn) then pcall(function() fn:ForEachProperty(function(p) names[#names + 1] = p:GetFName():ToString() end) end) end
    if not (names[1] == "Action" and names[2] == "ToKey") then GUARD.broken = "MapKey shape"; return false end
    local imcC, iaC = StaticFindObject("/Script/EnhancedInput.InputMappingContext"), StaticFindObject("/Script/EnhancedInput.InputAction")
    local gi = nil
    pcall(function() gi = FindFirstOf("GameInstance") end)
    if not (valid(imcC) and valid(iaC) and valid(gi)) then return false end
    local imc, ia = nil, nil
    pcall(function() imc = StaticConstructObject(imcC, gi) end)
    pcall(function() ia = StaticConstructObject(iaC, gi) end)
    if not (valid(imc) and valid(ia)) then GUARD.broken = "context not built"; return false end
    pcall(function() ia.bConsumeInput = true end)
    for _, k in ipairs(GUARD_KEYS) do pcall(function() imc:MapKey(ia, { KeyName = FName(k) }) end) end
    GUARD.imc, GUARD.ia = imc, ia
    return true
end
local function guardOff()
    if not GUARD.on then return end
    GUARD.on = false
    if valid(GUARD.sub) and valid(GUARD.imc) then pcall(function() GUARD.sub:RemoveMappingContext(GUARD.imc, {}) end) end
end
local function guardOn()
    if GUARD.on then return true end
    if not valid(GUARD.sub) then
        GUARD.sub = nil
        local ok, all = pcall(FindAllOf, "EnhancedInputLocalPlayerSubsystem")      -- once per world, at panel open
        if ok and all then
            for _, s in ipairs(all) do
                local okN, n = pcall(function() return s:GetFullName() end)
                if valid(s) and okN and not tostring(n):find("Default__", 1, true) then GUARD.sub = s; break end
            end
        end
    end
    if not (valid(GUARD.sub) and guardBuild()) then
        log("click guard not available (" .. tostring(GUARD.broken or "no input subsystem") .. "); using UI-only input")
        return false
    end
    local ok = pcall(function() GUARD.sub:AddMappingContext(GUARD.imc, GUARD.prio, {}) end)
    GUARD.on = ok
    return ok
end

local function setInputUI(pc, focusWidget, on)
    local wbl = StaticFindObject("/Script/UMG.Default__WidgetBlueprintLibrary")
    pcall(function() pc.bShowMouseCursor = on end)
    if on then
        -- Game-and-UI plus the click guard, so the game-thread key poll still sees the menu key and Esc. If the
        -- guard cannot be added, fall back to UI only (no click-through; the keys then cannot close the panel,
        -- the CLOSE button and the pause menu still do).
        local okUI = false
        if guardOn() then okUI = pcall(function() wbl:SetInputMode_GameAndUIEx(pc, focusWidget, 0, false, false) end) end
        if not okUI then
            guardOff()
            okUI = pcall(function() wbl:SetInputMode_UIOnlyEx(pc, focusWidget, 0, false) end)
            if not okUI then pcall(function() wbl:SetInputMode_GameAndUIEx(pc, focusWidget, 0, false, false) end) end
        end
    else
        guardOff()
        pcall(function() wbl:SetInputMode_GameOnly(pc, false) end)
    end
end

-- keepInput: Esc was pressed and the game is opening its pause menu, which owns the cursor now.
local function closePanel(keepInput, linger)
    if not panel.open then return end
    for _, w in ipairs(panel.widgets) do pcall(function() w:RemoveFromParent() end) end
    if linger then
        -- Esc close (kt6 G4, Storage Search 58a16e06): the guard and UI input stay ~0.35 s and until Esc is up,
        -- then mainTick hands input back. The tap's key-up can land after the close; with the guard already
        -- gone the game opened its pause menu on it (Storage Search: 1 of 4 Esc closes).
        panel.gameAt = os.clock() + 0.35
    else
        if not keepInput then setInputUI(panel.pc, nil, false) end
        guardOff()                                    -- also when the pause menu keeps the input mode
    end
    panel.open, panel.widgets, panel.sliders = false, {}, {}
    MENU.closeName = nil
    if panel.dirty then saveConfig(); panel.dirty = false end
    log("panel closed")
end

-- The game's panel frames (WBP_Panel, WBP_Panel_Processing) carry a UI ember effect (a NiagaraSystemWidget)
-- sized by the game's own layout events; on our panels it traces a phantom box across the screen (Nexus report,
-- proven in game 2026-09-30: collapsing it by a tree walk removes the sweep, the frame art is unchanged).
local function hideEmbers(frame)
    local function walk(w, depth)
        if depth > 10 or not (w and w:IsValid()) then return end
        local cls = ""
        pcall(function() cls = w:GetClass():GetFName():ToString() end)
        if cls == "NiagaraSystemWidget" then pcall(function() w:SetVisibility(1) end); return end
        local n = 0
        pcall(function() n = w:GetChildrenCount() end)
        for i = 0, (n or 0) - 1 do
            local c = nil
            pcall(function() c = w:GetChildAt(i) end)
            walk(c, depth + 1)
        end
    end
    pcall(function() walk(frame.WidgetTree.RootWidget, 0) end)
end

local function openPanel()
    if panel.open then return end
    local pc = localPC()
    if not pc then log("panel: no local player controller"); return end

    local wbl = StaticFindObject("/Script/UMG.Default__WidgetBlueprintLibrary")
    local panelC = loadWidgetClass("/Game/UI/Panels/WBP_Panel")
    local titleC = loadWidgetClass("/Game/UI/MainMenu/WBP_MainMenu_ScreenTitle")
    local sliderC = loadWidgetClass("/Game/UI/Settings/WBP_Settings_Slider")
    if not sliderC then log("panel: the game's slider widget was not found; use config.txt instead"); return end

    local vw, vh = 1920, 1080
    pcall(function()
        local wll = StaticFindObject("/Script/UMG.Default__WidgetLayoutLibrary")
        local size = wll:GetViewportSize(pc)
        local scale = wll:GetViewportScale(pc)
        if size and scale and scale > 0 then vw, vh = size.X / scale, size.Y / scale end
    end)
    local ROW_W, ROW_H, GAP = 1000, 56, 8
    local PANEL_W = ROW_W + 100
    local PANEL_H = 110 + #SLIDERS * (ROW_H + GAP) + 90
    local px, py = (vw - PANEL_W) / 2, math.max(10, (vh - PANEL_H) / 2)
    local rx = px + 50

    panel.pc, panel.widgets, panel.sliders = pc, {}, {}
    local function add(w, z, x, y, width, height)
        w:AddToViewport(z)
        w:SetPositionInViewport({ X = x, Y = y }, false)
        w:SetDesiredSizeInViewport({ X = width, Y = height })
        panel.widgets[#panel.widgets + 1] = w
        return w
    end

    if panelC then
        local frame = add(wbl:Create(pc, panelC, pc), 9000, px, py, PANEL_W, PANEL_H)
        hideEmbers(frame)
        -- Background at 80 %, text at 100 % (user, 2026-10-01; proven in Ghost Flock): fade only the panel background image.
        pcall(function() local bg = frame.BackgroundPanel; if bg and bg:IsValid() then bg:SetRenderOpacity(0.8) end end)
    end
    if titleC then
        local t = add(wbl:Create(pc, titleC, pc), 9100, rx, py + 25, ROW_W, 70)
        pcall(function() t.HeaderTextBlock:SetText(FText("LOOT DROPS")) end)
    end
    for i, sd in ipairs(SLIDERS) do
        local s = wbl:Create(pc, sliderC, pc)
        pcall(function() s.InitialMinSliderValue = SLIDER_MIN end)
        pcall(function() s.InitialMaxSliderValue = SLIDER_MAX end)
        pcall(function() s.AmountDecimalPlacesToShow = 1 end)
        pcall(function() s.bShowPostfix = true end)
        pcall(function() s.Postfix = FString("x") end)
        pcall(function() s.LabelText = FText(sd.label) end)
        add(s, 9200, rx, py + 110 + (i - 1) * (ROW_H + GAP), ROW_W, ROW_H)
        pcall(function() s.InputSlider:SetMinValue(SLIDER_MIN) end)
        pcall(function() s.InputSlider:SetMaxValue(SLIDER_MAX) end)
        pcall(function() s.InputSlider:SetStepSize(0.1) end)
        pcall(function() s:SetValue(cfg[sd.key]) end)
        pcall(function() s:UpdateValueText() end)
        pcall(function() s.InputLabelButton.LabelText:SetText(FText(sd.label)) end)
        panel.sliders[#panel.sliders + 1] = { widget = s, key = sd.key, last = cfg[sd.key] }
    end
    local closeBtn = makeGameButton(pc, "CLOSE", (findPauseMenu() or {}).SettingsButton)
    if closeBtn then
        add(closeBtn, 9300, rx, py + PANEL_H - 80, 300, 50)
        MENU.closeName = closeBtn:GetFullName()
        hookClicks()
    end

    setInputUI(pc, panel.widgets[1], true)
    panel.open = true
    log("panel opened")
end

local function pollPanel()
    if not panel.open then return end
    for _, row in ipairs(panel.sliders) do
        local ok, v = pcall(function() return row.widget:GetValue() end)
        if ok and type(v) == "number" then
            v = math.floor(v * 10 + 0.5) / 10
            if math.abs(v - row.last) > 0.001 then
                row.last = v
                cfg[row.key] = v
                clampRates()
                panel.dirty = true
                lastSettingsChange = os.clock()
                if cfg.Verbose then log(row.key .. " set to x" .. string.format("%.1f", v) .. " from the panel") end
            end
        end
    end
end

-- Keys (keythread-6, 2026-11-04): no RegisterKeyBind at all. A key bind callback runs Lua on UE4SS's key thread
-- while this mod's game-thread loop runs the same Lua state; even a callback that only added 1 to a counter crashed
-- the game under key spam (4/4), and with every key-bind mod off it survived (0/2). pollKeys reads the keys from the
-- player controller on the game thread, in its own 33 ms loop (the 200 ms main tick missed 42 of 50 real taps; 33 ms
-- missed 0 of 50). It only counts up-to-down edges; drainKeys in the main tick does the work, as before.
local KEYS, SEEN = { menu = 0, esc = 0 }, { menu = 0, esc = 0 }
local function drainKeys()
    local m, e = KEYS.menu, KEYS.esc
    local menuN, escN = m - SEEN.menu, e - SEEN.esc
    SEEN.menu, SEEN.esc = m, e
    if menuN % 2 == 1 then                       -- an even number of presses in one tick cancels out
        local ok, err = pcall(function() if panel.open then closePanel() else openPanel() end end)
        if not ok then log("panel error: " .. tostring(err)) end
    elseif escN > 0 and panel.open then
        -- Esc: close and hand input straight back to the game. The click guard maps Esc too, so the game
        -- does not open its own pause menu on this press.
        local ok, err = pcall(closePanel, true, true)
        if not ok then log("panel error: " .. tostring(err)) end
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

local noKey = (cfg.MenuKey or ""):lower() == "none" or cfg.MenuKey == ""
local menuKeyName = (not noKey) and engineKeyName(cfg.MenuKey or "") or nil
local menuKey = menuKeyName ~= nil
if not menuKey and not noKey then
    log("MenuKey '" .. tostring(cfg.MenuKey) .. "' is not a recognized key; open the panel from the pause menu instead")
end

-- Game thread only. Cheap: one valid() on the cached controller and two key reads; no FindAllOf (the main tick's
-- localPC() keeps cachedPC fresh). Esc also arms the pause-menu fallback search (findPauseMenu).
local POLL = { menu = menuKey and { KeyName = FName(menuKeyName) } or nil, esc = { KeyName = FName("Escape") },
    menuDown = false, escDown = false }
-- kt6 G4: the key poll runs every frame (16 ms loop). At 33 ms Storage Search's poll missed 3 of 40 Esc taps a
-- 16 ms probe saw: a tap inside a long frame reads "just pressed" for ONE frame only.
local function pollKeys()
    local pc = cachedPC
    if not (pc and valid(pc)) then POLL.menuDown, POLL.escDown = false, false; return end
    -- kt6 G4 C15 (D17): one UE4SS key read costs ~47 us. With the panel closed only the open key is read, with
    -- IsInputKeyDown, every 33 ms, and nothing at all when the key is none. Every-frame reads of the key + Esc (with
    -- the "just pressed" backup) only while the panel is up or its Esc close is handing input back.
    if not (panel.open or panel.gameAt) then
        POLL.escDown = false
        if not POLL.menu then return end
        local now = os.clock()
        if now < (POLL.nextAt or 0) then return end
        POLL.nextAt = now + 0.033
        local d = false
        pcall(function() d = pc:IsInputKeyDown(POLL.menu) end)
        if d == true and not POLL.menuDown then KEYS.menu = KEYS.menu + 1 end
        POLL.menuDown = (d == true)
        return
    end
    if POLL.menu then
        -- A tap that goes down and up inside one long frame (the panel opening is one) never reads down, but it
        -- still reads "just pressed" on the next frame (P2: 1 of 20 missed without this).
        local d, j = false, false
        pcall(function() d = pc:IsInputKeyDown(POLL.menu) end)
        if d ~= true then pcall(function() j = pc:WasInputKeyJustPressed(POLL.menu) end) end
        if (d == true and not POLL.menuDown) or j == true then KEYS.menu = KEYS.menu + 1 end
        POLL.menuDown = (d == true)
    end
    local e, j = false, false
    pcall(function() e = pc:IsInputKeyDown(POLL.esc) end)
    if e ~= true then pcall(function() j = pc:WasInputKeyJustPressed(POLL.esc) end) end   -- the pause menu eats the down state
    if (e == true and not POLL.escDown) or j == true then
        KEYS.esc = KEYS.esc + 1
        pauseLookAt = os.clock() + 0.5
    end
    POLL.escDown = (e == true)
    if panel.open and MENU.byPad then                     -- pad-opened panel: B closes it (padCloseStep)
        if not PAD_B then PAD_B = { KeyName = FName("Gamepad_FaceButton_Right") } end
        local b, jb = false, false
        pcall(function() b = pc:IsInputKeyDown(PAD_B) end)
        if b ~= true then pcall(function() jb = pc:WasInputKeyJustPressed(PAD_B) end) end
        if (b == true and not PADB.down) or jb == true then PADB.n = PADB.n + 1 end
        PADB.down = (b == true)
    else
        PADB.down = false
    end
end

MENU.label = "LOOT DROPS"
MENU.onOpen = function() if not panel.open then openPanel() end end
MENU.onClose = closePanel
MENU.isOpen = function() return panel.open end   -- pad batch A: B (or Start) closes the panel


log(string.format("loot active: amount x%.1f, chance x%.1f%s. Sliders: pause menu > LOOT DROPS%s.",
    cfg.Multiplier, cfg.ChanceMultiplier, cfg.SkipQuestItems and ", quest items skipped" or "",
    menuKey and (", or press " .. tostring(cfg.MenuKey)) or ""))

-- Dedicated server (1.1.0, block from mods/_shared/netmode.lua). Loot is rolled by the server, and a server has
-- no local controller, so inWorld() below could never be true there and the tables were never touched.
-- Measured 2026-10-12 on the local server: IsDedicatedServer is true in the server process and false on a
-- joined client. A process never changes role: asked once.
local KSL, dedicated, nextRoleScan = nil, nil, 0
local function isDedicated()
    if dedicated ~= nil then return dedicated end
    if os.clock() < nextRoleScan then return false end
    nextRoleScan = os.clock() + 3
    local ctx = nil
    pcall(function() ctx = FindFirstOf("GameStateBase") end)
    if not valid(ctx) then return false end
    if not valid(KSL) then pcall(function() KSL = StaticFindObject("/Script/Engine.Default__KismetSystemLibrary") end) end
    if not valid(KSL) then return false end
    local ok, v = pcall(function() return KSL:IsDedicatedServer(ctx) end)
    if ok then dedicated = (v == true) end
    return dedicated == true
end

-- The server's stand-in for the slider panel: config.txt is re-read every 10 s and a changed file is applied
-- without a restart. The first read is only a baseline.
local cfgText, nextCfgRead = nil, 0
local function serverConfigChanged()
    if os.clock() < nextCfgRead then return false end
    nextCfgRead = os.clock() + 10
    local root = modRoot()
    if not root then return false end
    local f = io.open(root .. "\\config.txt", "r")
    if not f then return false end
    local text = f:read("*a"); f:close()
    local changed = cfgText ~= nil and text ~= cfgText
    cfgText = text
    return changed
end

-- The server's world is up once its GameState is no longer the boot map's.
local srvGS, nextGSScan = nil, 0
local function serverWorldUp()
    if not valid(srvGS) then
        srvGS = nil
        if os.clock() < nextGSScan then return false end
        nextGSScan = os.clock() + 3
        pcall(function() srvGS = FindFirstOf("GameStateBase") end)
        if not valid(srvGS) then srvGS = nil; return false end
    end
    local n = "?"
    pcall(function() n = srvGS:GetFullName() end)
    return n:find("L_ServerStartup", 1, true) == nil
end

-- The player's character is in a loaded world (not the main menu, not a loading screen).
local function inWorld()
    if isDedicated() then return serverWorldUp() end
    local pc = localPC()
    if not pc then return false end
    local ok, pawn = pcall(function() return pc:K2_GetPawn() end)
    return ok and valid(pawn)
end

-- Menus and panel every 200 ms; loot tables every 2 s (StaticFindObject is a quick lookup, the full
-- table pass only runs when a fresh table or a settings change is detected).
-- Never queue game-thread work while a job is still pending. During a world load or a streaming
-- stall the async timer keeps firing and the jobs pile up: measured 8 deep with 110 jobs waiting
-- over 200 ms, against 1 deep and 9 with this guard (2026-09-19 A/B in ModTest). That pile-up is
-- what players feel as stutter in busy areas. Same pattern as Open All, Quest Log and Storage
-- Search; copied from Storage Search rather than rewritten, including the two details that
-- matter: ExecuteInGameThread is called THROUGH pcall, and a failed send releases the flag at
-- once. A job that never runs (teardown, shutdown) is released after 5 s so the mod cannot latch
-- itself off for the session.
local queued, queuedAt = false, 0
-- The loot pass is driven by ELAPSED TIME, not a tick counter: with the guard a tick can be
-- skipped, and a counter would silently drop that pass entirely.
local nextLoot = 0
-- Main loop ON THE GAME THREAD. UE4SS runs LoopAsync callbacks on a separate thread without the lock
-- its game-thread side holds, so a LoopAsync mod's Lua can run on two OS threads at once (measured
-- 2026-09-23: ~1,480 overlaps in 150 jobs on stable and latest UE4SS alike; on the newer build it
-- corrupted a mod's Lua state under load). LoopInGameThreadWithDelay keeps all of it on one thread.
local function mainTick()
    pcall(drainKeys)
    if panel.gameAt and os.clock() >= panel.gameAt and not POLL.escDown then   -- the Esc close's hand-back
        panel.gameAt = nil
        if not panel.open then setInputUI(panel.pc, nil, false) end
    end
    if GUARD.on and not panel.open and not panel.gameAt then pcall(guardOff) end   -- never leave the guard behind
    pcall(modMenuSync, modMenuApply)
    if dedicated and serverConfigChanged() then
        loadConfig()
        clampRates()
        log(string.format("config.txt changed: amount x%.1f, chance x%.1f", cfg.Multiplier, cfg.ChanceMultiplier))
    end
    local now = os.clock()
    local doLoot = (now >= nextLoot)
    if doLoot then nextLoot = now + 2 end
    pcall(pollPanel)
    pcall(menuTick)
    if doLoot then
        local ok, err = pcall(function() lootTick(inWorld()) end)
        if not ok then log("loot error: " .. tostring(err)) end
    end
end
local okKeys = pcall(LoopInGameThreadWithDelay, 16, function() pcall(pollKeys) end)
if not okKeys then log("this UE4SS has no LoopInGameThreadWithDelay: keys are off, use the pause menu entry") end
local okLoop = pcall(LoopInGameThreadWithDelay, 200, function()
    local ok, err = pcall(mainTick)
    if not ok then print("main loop error: " .. tostring(err) .. "\n") end
end)
if okLoop then print("[LootSliders] main loop on the game thread\n") end
if not okLoop then
    -- Older UE4SS without LoopInGameThreadWithDelay: the previous guarded LoopAsync route.
    local queued, queuedAt = false, 0
    LoopAsync(200, function()
        if queued and os.clock() - queuedAt > 5 then queued = false end
        if queued then return false end
        queued, queuedAt = true, os.clock()
        local sent = pcall(ExecuteInGameThread, function() queued = false; pcall(mainTick) end)
        if not sent then queued = false end
        return false
    end)
end
