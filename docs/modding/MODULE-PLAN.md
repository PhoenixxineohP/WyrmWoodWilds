# Module plan and current-pack review

## What the pack is now

- Data-only RuneSchema modules: carry, storage counts, spell cooldowns, respawn
  rows, building stability/durability/height, placement.
- Lua companions: `WW_StorageUI`, `WW_SpellAreas`, `WW_RaidPace`.
- Installer/toggles: `tools/install.sh`, `sync-mods.sh`, `features.conf`,
  `runeschema.txt`.

It works, but each Lua companion repeats helpers, own loops and own config; two
of them (`SpellAreas`, `RaidPace`) were added without a verified in-game run, and
`RaidPace` uses `RegisterKeyBind` — the reference authors proved that path can
crash under key spam.

## Reference lessons that change the design

1. **One game-thread runtime with modules**, not one loop per mod.
2. Shared helpers for validity/name/address, config, Mod Menu sync, logging,
   pcall isolation and failure counters.
3. Per-module enable flags in one config + one `modmenu.json`, while RuneSchema
   data modules stay independently toggleable in `runeschema.txt`.
4. Key input is polled on the game thread, never `RegisterKeyBind`.
5. Heavy discovery (`FindAllOf`) is cached and timered; world entry waits.
6. Native difficulty settings should be used where they exist instead of
   brute-force data patches.

## Target layout

```text
mods/
  WW_Core/
    ue4ss/WWCore/Scripts/main.lua      -- runtime, module registry, loop
    ue4ss/WWCore/Scripts/core/*.lua    -- helpers, config, modmenu, ui
    ue4ss/WWCore/Scripts/modules/*.lua -- one file per runtime feature
    config.txt
    modmenu.json
  WW_<Feature>/                        -- data-only RuneSchema modules
    assets/ blueprints/ raw/ players/ ...
  WW_ChestFinder/                      -- runtime module package (own folder
    ue4ss/WWChestFinder/Scripts/main.lua   for toggling; uses core helpers)
```

A module contract:

```lua
return {
  id = "chest_finder",
  name = "Chest Finder",
  default = true,
  config = { ... },          -- keys, types, defaults, clamps
  init = function(ctx) end,
  world_enter = function(ctx) end,
  tick = function(ctx, now) end,
  world_leave = function(ctx) end,
  apply = function(ctx) end, -- re-read settings
  undo = function(ctx) end,
}
```

`ctx` gives `log`, `valid`, `same`, `full`, `addr`, `config`, `ui`,
`local_pc`, `is_dedicated`, and the shared time source. Every entry point is
wrapped in `pcall`; a module that fails 3 times disables for the session.

## Approved mod → WyrmWoodWilds module

| Reference | New module | Mechanism | Priority |
| --- | --- | --- | --- |
| Chest Finder | `WW_ChestFinder` | Overlay tint + optional beam/label; per-tier colors; brighter | done (untested) |
| Loot Sliders | `WW_LootSliders` | Live `DT_LootDropTable` scaling + custom UMG slider panel | done (untested) |
| Enemy HP Numbers | `WW_EnemyHP` | Health attributes + bar text + weakness icons | done (untested) |
| No Building Stability | `WW_NoBuildingStability` | DA: `PlayerAdjustable=AllModes`, changeable after creation | 1 |
| No Teleport Costs | `WW_DifficultyUnlock` | DA sliders to `AllModes`, max value | done (untested) |
| Stamina Modifier | `WW_DifficultyUnlock` | Same DA pattern (max 100×) | done (untested) |
| Move While Using Magic | `WW_MoveCasting` | Approved PAK (local-only binaries) | done (untested) |
| Stack and Weight | `WW_ItemWeightStack` | Per-item weight/stack config; do not reuse stale pak | scaffolded (off) |
| Yield Sliders | `WW_YieldSliders` | Gathering/station multipliers + UI | 5 |
| XP Slider | `WW_XPSliders` | Read real XP, award delta via XP event rows | 5 |
| Additional Storage | existing `WW_Storage` | Counts + UI re-column | done |
| Character Origins | reference only | Hybrid content mod layout | — |

## Review of existing WyrmWoodWilds modules

### Keep, minor cleanup
- `WW_CarryWeight`: native players rule, works (4000 confirmed).
- `WW_SpellCooldowns`: 26 data-asset patches; verified 26/26 at startup.
- `WW_Respawn*`: raw rows; needs in-game timing confirmation.
- `WW_Storage` counts + `WW_StorageUI`: verified crate/Ash chest; keep the
  1170 px width, 12–16 column layout, slot-size fix.

### Redo
- `WW_BuildingStability`: replace zero-loss brute force with the native
  `DA_DifficultySetting_NoBuildingStability` unlock (`AllModes`, changeable),
  matching the approved mod. Keep the zero-loss raw file as an optional
  fallback.
- `WW_RaidPace`: replace `RegisterKeyBind(F7)` with a game-thread key poll and
  a shared settings key; verify trigger access (manager is a saved actor).
- `WW_SpellAreas`: verify USD subobject access; fall back to a targeted
  `$DominionSpheres` patch for compost and a Lua box/capsule edit for Humidify.
- `WW_BuildingDurability`: 393 short-name class patches are heavy and fragile
  after updates. Replace with per-tier damage multipliers on the tier base
  pieces, or a small runtime that multiplies `HealthComponent.MaxHealth` on
  load; keep a generated table as a data fallback.

### Missing
- `WW_DifficultyUnlock`: expose carry, spell cooldown, stamina, teleport, XP,
  event frequency and no-stability sliders in all worlds and raise caps.
  This is the cleanest way to deliver several requests at once.
- `WW_LootSliders`, `WW_EnemyHP`, `WW_ChestFinder`, `WW_MoveCasting`,
  `WW_ItemWeightStack`.

## Implementation order

1. `WW_Core` skeleton + shared helpers (no behaviour change).
2. `WW_NoBuildingStability` + `WW_DifficultyUnlock` data patches (low risk).
3. `WW_ChestFinder` (new; per-tier colors, brighter, config + Mod Menu).
4. Port `WW_LootSliders` (UI first, then table scaling) with attribution.
5. Port `WW_EnemyHP` (bar text first, weakness icons second).
6. `WW_ItemWeightStack` config module; `WW_MoveCasting` runtime test.
7. Migrate `WW_StorageUI`, `WW_SpellAreas`, `WW_RaidPace` into `WW_Core`
   modules once the core is proven; delete duplicated loops.

## Permissions and attribution

Adapted code must keep a header naming the original author/mod and state that it
is used with permission. Third-party reference archives stay in
`reference/approved-mods/` (git-ignored) and are not redistributed.
