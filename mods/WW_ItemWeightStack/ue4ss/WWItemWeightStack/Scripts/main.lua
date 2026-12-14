-- WyrmWoodWilds module: WW_ItemWeightStack (experimental, disabled by default)
-- Scales item weight and stack size at runtime. The approved Stack and Weight
-- PAK is an older armour-only override, so this is a fresh, config-driven
-- implementation that can be tested safely after a launch.
--
-- Safety: does nothing unless Enabled=true; applies once per item asset and
-- remembers the original values so a settings change never compounds.
local TAG = "[WWItemWeightStack] "

local function say(fmt, ...)
    local ok, msg = pcall(string.format, fmt, ...)
    pcall(function() print(TAG .. (ok and msg or tostring(fmt)) .. "\n") end)
end

local function valid(o)
    return o ~= nil and (select(2, pcall(function() return o:IsValid() end)) == true)
end

local cfg = {
    Enabled = false,
    WeightMultiplier = 0.25,
    StackMultiplier = 10.0,
    MaxStackCap = 9999,
    SkipUnstackable = true,
    Verbose = false,
}

local function modRoot()
    local src = (debug.getinfo(1, "S").source or ""):gsub("^@", "")
    local dir = src:match("^(.*)[/\\][^/\\]*$")
    if not dir then return nil end
    return (dir:match("^(.*)[/\\][^/\\]*$"))
end

local function loadConfig()
    local root = modRoot()
    if not root then return end
    local f = io.open(root .. "\\config.txt", "r")
    if not f then return end
    for raw in f:lines() do
        local line = raw:gsub("^%s+", ""):gsub("%s+$", "")
        if line ~= "" and line:sub(1, 1) ~= "#" then
            local k, v = line:match("^([%w_]+)%s*=%s*(.*)$")
            if k and cfg[k] ~= nil then
                if type(cfg[k]) == "boolean" then cfg[k] = (v:lower() == "true" or v == "1")
                else local n = tonumber(v); if n then cfg[k] = n end end
            end
        end
    end
    f:close()
end

local applied = {}
local function apply()
    if not cfg.Enabled then return end
    local ok, items = pcall(FindAllOf, "ItemData")
    if not ok or items == nil then return end
    local changed = 0
    for _, item in ipairs(items) do
        if valid(item) then
            local key = nil
            pcall(function() key = item:GetFullName() end)
            if type(key) == "string" and key ~= "" and not key:find("Default__", 1, true) then
                local state = applied[key]
                local w, s = nil, nil
                pcall(function() w = item.Weight end)
                pcall(function() s = item.MaxStackSize end)
                if type(w) == "number" and type(s) == "number" then
                    if state == nil then
                        state = { weight = w, stack = s }
                        applied[key] = state
                    end
                    if math.abs(w - state.weight) < 0.0001 and s == state.stack then
                        local newW = state.weight * cfg.WeightMultiplier
                        local newS = state.stack
                        if s > 1 then
                            newS = math.min(cfg.MaxStackCap, math.max(s, math.floor(s * cfg.StackMultiplier + 0.5)))
                        elseif cfg.SkipUnstackable then
                            newS = s
                        end
                        pcall(function() item.Weight = newW; item.MaxStackSize = newS end)
                        changed = changed + 1
                        if cfg.Verbose then say("%s: %.2f -> %.2f, stack %d -> %d", key, state.weight, newW, state.stack, newS) end
                    end
                end
            end
        end
    end
    if changed > 0 then say("applied to %d item asset(s)", changed) end
end

loadConfig()

if type(LoopInGameThreadWithDelay) == "function" then
    LoopInGameThreadWithDelay(30000, function() pcall(apply) end)
else
    local busy = false
    LoopAsync(30000, function()
        if not busy then busy = true; ExecuteInGameThread(function() pcall(apply); busy = false end) end
        return false
    end)
end
say("loaded (Enabled=" .. tostring(cfg.Enabled) .. ")")
