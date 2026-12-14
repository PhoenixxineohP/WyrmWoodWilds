# Dragonwilds modding field guide

Built from the approved reference mods in `reference/approved-mods/` plus the
live 5.6.1 game data. This is the "what calls what" sheet: mod types, lifecycle,
APIs, UI, config, PAK recipes, and the failure modes the authors hit.

## 1. The four mod shapes

| Shape | Install path | Runtime | Use for |
| --- | --- | --- | --- |
| UE4SS Lua | `ue4ss/Mods/<Name>/Scripts/main.lua` | UE4SS Lua VM | Behaviour, UI, runtime data edits |
| RuneSchema | `RuneSchema/mods/<Name>/...` + `runeschema.txt` | RuneSchema DLL + JSONC | Items, recipes, rows, blueprints, data assets |
| PAK | `Content/Paks/~mods/<Name>_P.{pak,utoc,ucas}` | Cooked asset override | Replacing existing assets when no runtime hook exists |
| Native UE4SS C++ | `ue4ss/Mods/<Name>/dlls/main.dll` | C++ UE4SS mod | Hooks/ABI work Lua cannot reach |

RuneSchema itself is a UE4SS C++ mod; its JSON loaders are safer than hand-editing
PAKs because they patch reflected fields and report rejections.

## 2. Lua lifecycle and threading

- Mod `main.lua` runs once at startup. `LoopInGameThreadWithDelay(ms, fn)` is the
  modern loop; `LoopAsync(ms, fn)` + `ExecuteInGameThread(fn)` is the fallback.
  Never touch UObjects from `LoopAsync` without `ExecuteInGameThread`.
- `RegisterKeyBind` callbacks run on UE4SS's key thread. The reference authors
  removed it entirely: key spam crashed the game even with a trivial callback.
  Poll keys on the game thread instead (`Loot Sliders`, `XP Slider`).
- `ExecuteWithDelay(ms, fn)` schedules a callback; call `ExecuteInGameThread`
  inside if the callback touches objects.
- Wait before the first heavy work:
  - 15 s after mod start, 40 s after world entry (`Chest Finder`).
  - `FindAllOf` during world load has aborted UE4SS (`0x40000015`, no log).
- `FindAllOf` walks every object (~47–50 ms on the game thread). Cache results,
  run on 3–20 s timers, never per tick. One query covers subclasses
  (`FindAllOf("AiHealthBarComponent")` finds `BP_AiHealthBarComponent_C`).
- `os.clock()` is the timer source. `collectgarbage("count")` is used in debug.
- Lua 5.4 loop variables are **const**: `for line in f:lines() do line = ... end`
  fails at compile time. Copy to a new local (`local line = raw_line:gsub(...)`).

## 3. Object handles, validity, OUT parameters

- `IsValid` is not enough: once an object is freed, a new object can occupy the
  address and an old handle passes `IsValid`. Keep the object's full name (and
  sometimes address) and compare on reuse (`same()` in Chest Finder).
- Two Lua handles of one object are not `==`; compare `GetAddress()`.
- `UE4SS` leaks a registry reference for every OUT table passed to a UFunction.
  Reuse one table for all calls (`local HIT = {}` in Chest Finder).
- OUT parameters may all land in the **first** out table. Read both
  (`Enemy HP Numbers: readAttr`).
- Never keep a handle to a `LoadAsset`-ed asset across ticks; that is the
  Collection Log 2.0 crash pattern.

## 4. Core Lua APIs seen in use

```lua
-- object lookup / load / construct
local o = StaticFindObject("/Script/Dominion.DominionPlayerController")
local a = LoadAsset("/Game/UI/Floaties/WBP_FloatingText.WBP_FloatingText")
local list = FindAllOf("PlayerController")
local first = FindFirstOf("GameStateBase")
local w = StaticConstructObject(StaticFindObject("/Script/UMG.HorizontalBox"), widgetTree)

-- reflected properties
local v = obj.SomeArray
local extent = box:GetPropertyValue("BoxExtent")
box:SetPropertyValue("BoxExtent", { X = 1, Y = 2, Z = 3 })

-- hooks (post callback only for /Script/ paths)
RegisterHook("/Script/CommonUI.CommonButtonBase:HandleButtonClicked",
  function() end,
  function(Context) local self = Context:get() end)

-- creation hook
NotifyOnNewObject("/Script/Engine.BoxComponent", function(comp)
  ExecuteInGameThread(function() ... end)
end)

-- console command
RegisterConsoleCommandHandler("mymod", function(_, params, output)
  output:Log("status")
  return true
end)
```

`UFunction` hooks require the function to already exist in memory. Delegate
functions are not supported.

## 5. Config and Mod Menu

Every reference mod uses the same pattern:

- `config.txt` next to the mod folder; `#` comments; `Key = value`.
- `modmenu.json`, schema 1, with `id`, `name`, `settings`:
  - `header`, `toggle`, `slider` (`min`, `max`, `step`, `decimals`, `suffix`),
    `choice` (`options`), `text`, `key`, `action-button`.
  - `default`, `restart`, `tooltip`.
- Live updates: `ModRef:GetSharedVariable("ModMenu.<id>.<rev>")`, then each key.
  A slider drag increases `rev`; debounce rebuilds ~1–8 s.
- The pause menu entry is a separate feature: clone a game button, insert it, and
  hook `CommonButtonBase:HandleButtonClicked`.

## 6. Building custom UI (the Loot Sliders pattern)

The game's own widgets are reused rather than making new UMG assets:

- Frame: `/Game/UI/Panels/WBP_Panel`
- Title: `/Game/UI/MainMenu/WBP_MainMenu_ScreenTitle`
- Slider: `/Game/UI/Settings/WBP_Settings_Slider`
- Button: `/Game/UI/.../WBP_DomAllCapsButton` (via the pause menu's `SettingsButton`)

```lua
local wbl = StaticFindObject("/Script/UMG.Default__WidgetBlueprintLibrary")
local frame = wbl:Create(pc, panelClass, pc)
frame:AddToViewport(9000)
frame:SetPositionInViewport({ X = px, Y = py }, false)
frame:SetDesiredSizeInViewport({ X = PANEL_W, Y = PANEL_H })
```

- Read the real viewport: `WidgetLayoutLibrary:GetViewportSize(pc)` and
  `GetViewportScale(pc)`; UI units are size / scale.
- Layout: centered `px = (vw - PANEL_W) / 2`, `py = max(10, (vh - PANEL_H) / 2)`.
  Rows are fixed height + gap; the close button is at `py + PANEL_H - 80`.
- Input: `SetInputMode_GameAndUIEx` (or `UIOnlyEx` fallback); `pc.bShowMouseCursor`.
  An EnhancedInput guard context blocks click-through while the panel is open.
- The game's `WBP_Panel` has a Niagara ember effect; walk the tree and collapse
  `NiagaraSystemWidget` children or it draws a phantom sweep.
- Close behaviour: remove widgets, restore `GameOnly`, release the guard after
  Esc is up (0.35 s linger) to avoid the pause menu opening twice.

## 7. PAK and PakTools

PAK mods are cooked asset overrides. The approved `Stamina Modifier` ships a
`PakTools.Patch.v3` recipe that documents the exact operation:

```json
{
  "Type": "setOrAddScalar",
  "Asset": "RSDragonwilds/Content/Gameplay/DifficultySettings/Player/DA_DifficultySetting_PlayerStaminaScale",
  "Export": "0",
  "PropertyPath": "PlayerAdjustable",
  "ValueType": "FName",
  "EnumType": "EWorldSettingUserAdjustability",
  "Value": "AllModes"
}
```

Key recipe facts:

- Asset paths are `RSDragonwilds/Content/...` (no leading slash).
- `Export` is the export index in the package.
- `setScalar` / `setOrAddScalar`; `Expected` guards the old value.
- PakTools builds with retoc; the recipe manifest lists touched assets.
- Difficulty settings can be made visible in every world with
  `PlayerAdjustable=AllModes`; setting `FrontEndSliderData.MaxValue` extends the
  slider. This is how Stamina raises its cap to 100×.

## 8. Performance and crash rules (from the authors)

- World load is fragile: no `FindAllOf`/`LoadAsset` bursts for ~40 s.
- `FindAllOf` ~47 ms; 20 s chest scan, 3 s enemy scan, cached controllers.
- Per-tick work is capped: 4 new marks/tick, 5 labels, 10 chests.
- Every lever/feature runs in its own `pcall`; after 3 consecutive failures the
  lever disables itself instead of spamming.
- Reuse OUT tables; don't hold asset handles; verify handles by name/address.
- Settings that rebuild widgets are debounced (slider drags).

## 9. Multiplayer authority

- Loot is rolled by the host/dedicated server; client-side loot mods do nothing
  on a server.
- XP is awarded by the server; the client can only scale XP it actually earned.
- Health bars, chest marks and UI are local presentation.
- `KismetSystemLibrary:IsDedicatedServer(GameStateBase)` detects a server.

## 10. Read next

- [`GAME-SYSTEMS.md`](GAME-SYSTEMS.md) — exact classes, assets and fields.
- [`MODULE-PLAN.md`](MODULE-PLAN.md) — how the approved mods map to WyrmWoodWilds
  modules and what is being refactored.
