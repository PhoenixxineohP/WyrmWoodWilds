# Game systems — exact paths and fields

Verified against the live 5.6.1 build and the approved reference mods. Paths are
UE object paths unless marked as PAK asset paths.

## Chests

- Class: `WorldChest` (subclass `DiggableChest`).
- Opened state: `WorldChest.ChestState` (`EChestState`: `Unopened=0`,
  `Opened=1`, `Emptied=2`). Mark only when `ChestState == 0`.
- Tier: read from the class name, `_Tier(%d+)`; classes without a tier are
  always marked.
- Base mesh: `StaticMeshComponent` (RootMesh); lid: component
  `SM_Loot_Chest_Lid_01`. Do not iterate every mesh on the actor (vault prefabs
  are whole rooms).
- Tint: overlay material, not a material swap.
  - Base: `/Game/Art/Item/Resources/Ball_Of_Wool_Spectral/MI_Spectral_Wool`
  - `KismetMaterialLibrary:CreateDynamicMaterialInstance(component, base, FName("None"), 0)`
  - `component:SetOverlayMaterial(mid)`, then set vector params `Color A`/`Color B`.
  - Undo: restore the previous overlay (or `nil`).
- Beam: `StaticMeshComponent` + `/Engine/BasicShapes/Cylinder.Cylinder`,
  material `/Game/Materials/Environment/M_Waypoint.M_Waypoint`, param `Color`,
  Z scale 20000. Hide within 12 m; width grows with distance.
- Distance text: `DominionWidgetComponent` added to the chest, widget class
  `/Game/UI/Floaties/WBP_FloatingText.WBP_FloatingText`, set `SetWidgetSpace(1)`
  (screen), `SetDrawAtDesiredSize(true)`, `WidgetTree` has `FloatieText` and
  `FloatieShadowText` TextBlocks. Otherwise create the widget via
  `WidgetBlueprintLibrary:Create(pc, class, pc)` and `SetWidget`.
- Range: 60 m default, hysteresis 3 m, 20 s scan, max 10 marks.
- Client-side only; nothing is saved.

## Loot tables

- Tables: `/Game/Gameplay/Items/LootDropTables/DT_LootDropTable.DT_LootDropTable`
  and `/DowdunReach/Gameplay/Items/LootDropTables/DT_LootDropTable_DowdunReach...`.
- `DataTable:FindRow(rowName)` returns a **live** row. Writing
  `Resources[i].MinimumDropAmount`, `MaximumDropAmount`, `DropChance` changes
  the table immediately.
- `GetRowNames()` lists rows; row `Resources` is an array of drops with
  `SpawnedItemData`, min/max amount and chance.
- Stack limit comes from the item asset `MaxStackSize`; amounts are clamped to it.
- Quest-like: name contains `quest`, `key_`, `_head`, or is one of
  `ITEM_Resources_Kuldra`, `ITEM_Resources_DragonsHeart`,
  `ITEM_Resources_Abyssal_Spine`.
- Mount unlock class: `ConsumableMountUnlocker`; vestige names contain `vestige`.
- A fresh table is loaded on world entry; the mod re-checks every 2 s and uses
  4 sentinel drops to detect a fresh copy.
- Dedicated server: install on the server; the server rolls loot.

## Enemy health and weaknesses

- Health-bar component: `AiHealthBarComponent` (includes
  `BP_AiHealthBarComponent_C`). `comp.AICharacter` is the enemy.
- Bar widget: `comp:GetUserWidgetObject()` → `WBP_AI_Healthbar_C`.
- The bar ships an unused `DebugHealthValues` TextBlock (collapsed). Set its
  text and visibility to show numbers; capture its original text/visibility and
  restore on removal.
- `HealthComponent.AuthoritativeHealth`/`MaxHealth` are **dead mirrors** and do
  not change on damage. Read real attributes with:
  - `/Script/Dominion.Default__AttributeFunctionLibrary`
  - `BP_TryGetFloatAttributeValue(char, HealthAttribute, -1, outA, outB)`
  - `HealthAttribute` = `/Script/Dominion.HealthAttribute`,
    `MaxHealthAttribute` = `/Script/Dominion.MaxHealthAttribute`.
  - Read `OutbFound`/`OutAttributeValue` from either out table.
- Weakness data: `AIAttributesComponent.DamageTypeAffinities`
  (`Map<GameplayTag, EDamageTypeAffinity>`; 0 weak, 1 resist, 2 immune).
  Cache per blueprint class; one `FindAllOf("AIAttributesComponent")` resolves
  a whole species. Ignore `DamageType.DragonWorldEvent`.
- Icon row: construct UMG widgets inside the bar's `WidgetTree`:
  `HorizontalBox`, `Image`, `Overlay`, `SizeBox`; textures per damage type;
  green/red/dark plates. Add with `AddChildToOverlay`/`AddChildToHorizontalBox`.
- Immunity diamonds: `WBP_AI_Immunity_C` children `ImmunityImage_Left`
  (Ranged), `_Right` (Magical), `_Bottom` (Physical), collapsed and unused by
  vanilla. Show only for whole-class immunity.
- Boss bar: separate HUD widget `WBP_AI_Boss_Healthbar_C`.

## Building stability

- Native toggle: `/Game/Gameplay/DifficultySettings/Player/DA_DifficultySetting_NoBuildingStability`
  (`DifficultySettingData`). The approved PAK sets exactly:
  - `PlayerAdjustable = EWorldSettingUserAdjustability::AllModes`
  - `bCanBeChangedAfterWorldCreation = true`
  - `bDigitalValue = true` (already true)
- This makes the vanilla "No Building Stability" toggle available in every
  world, including existing ones, so the game itself removes the requirement.
- Fallback/data view: `/Game/Gameplay/BaseBuilding_New/DT_StabilityProfile`
  rows `Prop`, `Stackable_Prop`, `Tier1/2/3_Foundation|Beam|Base`, `FarmPlot`
  with `MaxStability`, `MinStability`, `VerticalLoss`, `HorizontalLoss`.
  Zeroing the losses is a brute-force equivalent.
- Placement: `/Game/Gameplay/BaseBuilding_New/DT_PlacementProfile`, row
  `FarmingPlotProfile`, `bCanOnlyBePlacedOnGround` (and the surface flags).

## Movement while using magic

- PAK overrides 15 combat spell data assets:
  `RSDragonwilds/Content/Gameplay/Character/Player/Spells/Combat/{Air,Fire,Water}/DA_Spell_Primary_*`,
  `DA_Spell_Secondary_*`, and one animation
  `Art/Animation/PlayerM/Staff/A_PlayerM_Attack_Magic_Fire_04`.
- Spell data modules include `SpellModule_StopStrafing` and
  `SpellModule_Movement`. The mod neutralises the stop-strafing/root-motion
  behaviour; the exact serialized field could not be read with the August
  mappings (asset deserializes as opaque `UObject`).
- A clean runtime equivalent: remove/disable `AbilityModule_StopStrafing` on
  `ModularAbilityData` instances, or patch the module's fields via RuneSchema.

## Stack and weight

- Item assets are `ItemData` subclasses; weight is `ItemData.Weight` (float).
  Stack size is commonly `MaxStackSize`; the approved `Stack and Weight` PAK
  contains 130 only-armour overrides and appears built for an older build
  (missing current `Icon`/`PowerLevel`/hotbar fields), so it is a reference for
  intent, not a safe 1:1 copy.
- A robust module should patch `Weight`/`MaxStackSize` per item from a config
  list, or a global multiplier at runtime, with stack clamping handled by the
  game.
- Difficulty setting `InventoryCarryCapacityScale` (0–3×) can be unlocked to
  `AllModes` and its `FrontEndSliderData.MaxValue` raised, as Stamina does.

## Teleport costs

- PAK overrides only
  `/Game/Gameplay/DifficultySettings/Player/DA_DifficultySetting_TeleportationCostScale`.
- Likely `PlayerAdjustable=AllModes` + lower/zero preset. Read the asset before
  reproducing; the difficulty slider route is cleaner than a raw value patch.

## Spell cooldowns and areas

- `UtilitySpellData.CooldownDuration` (seconds) is a top-level data asset field;
  RuneSchema `assets` patches it. `UtilitySpellsNoCooldown` instead clears
  `PlayerUtilityMagicComponent.LastCastTimeBySpellData` for selected spell names
  every 500 ms (a map of spell → last cast time; `ForEach` + `value:set(-1e9)`).
- Utility spell shapes live as subobjects on the USD:
  `DominionShape_Box.Extents`, `DominionShape_Sphere.Radius`,
  `DominionShape_Capsule.Radius`; costs are
  `SpellModule_RemoveCombinedContentAmount.AmountToRemove`.
- `Greater Humidify/Rocksplosion/...` reference mods are RuneSchema data mods;
  inspect their JSONC for the pattern (new spell variants/perks, not the base
  cooldown).

## Gathering yield and XP

- Yield Sliders hooks gathering/pick/station events and adjusts the produced
  item amounts; it uses the game's own `OnInteraction`/resource classes and
  per-skill item allow-lists. Stations are multiplied at the recipe output.
- XP is awarded mostly by native code; `SkillComponent:AddXpFromEvent` does
  **not** fire for walking XP. The reference reads total XP 4×/s and grants the
  difference via `AddXpFromEvent` using a data-table row with a known XP value
  (`DT_XPEvents_Damage`, `DT_XPEvents_SpellDamage`, `/Agility/...`, `/Fishing/...`,
  `/Prayer/...`). World `XPGainScale` is divided out to avoid compounding.
- This is the pattern to copy for level-scaled runecrafting: measure, then award
  the extra through a known event row, rather than hooking native XP.

## Storage

- `BP_Components_WorldItemInventory.MaxSlotCount` per container class.
- `Additional Storage Slots` is a native DLL reading `Config/Config.txt`:
  class name → slot count (barrel, crate, chest, small chest, lumber, weapon
  rack, mannequin, cape hook/rack, personal inventory). It can set the player
  inventory to 100.
- The container UI is `WBP_WorldActorInventory_*`; the grid is a
  `UniformGridPanel` populated with a hard-coded 8 columns, and the vertical
  navigation `SizeBox_0` clamps width to 630 px. See the WyrmWoodWilds
  `WW_StorageUI` module for a runtime re-column/width fix.

## Character Origins (hybrid reference)

- Layout: `RuneSchema/mods/CharacterOrigins/{assets,recipes,quests}` plus a
  `CharacterOrigins` folder with `Scripts/main.lua`, a `.pak` trio, web UI
  (`index.html`, JS/CSS), art and backstories.
- Demonstrates a large content mod packaged as RuneSchema data + a native/UI
  companion + cooked assets, all installed as one mod folder.
