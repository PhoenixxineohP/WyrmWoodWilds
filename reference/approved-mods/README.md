# Approved reference mods — study copies

Source: `/media/X-External/Downloads/EXTERNAL MODS WITH PERMISSION`

The user confirmed verbal/written permission from the authors to study and reuse
these mods in WyrmWoodWilds. This folder exists so the permission is explicit and
separate from the unverified downloads folder, which is **not** used.

- `_archives/` — untouched original zip files.
- `extracted/` — unpacked copies used for reading and testing.
- `MANIFEST.md` — archive names, extracted folder, file counts and SHA-256.

These are third-party files. They stay local and are not redistributed by this
repository (`reference/approved-mods/` is git-ignored). When code from one is
adapted, the module header must name the author and the source mod.

## What is here

| Reference | Type | Main lesson |
| --- | --- | --- |
| Chest Finder | UE4SS Lua | Chest discovery, overlay tint, beam, floating labels |
| Loot Sliders | UE4SS Lua + UMG | Live DataTable scaling, slider panel, pause-menu button |
| Enemy HP Numbers | UE4SS Lua + UMG | True HP read, health-bar widgets, weakness icons |
| Yield Sliders | UE4SS Lua + UMG | Gathering/station yield detection |
| XP Slider | UE4SS Lua + UMG | Real XP measurement and re-award |
| Move While Using Magic | PAK | Spell data overrides |
| Stack and Weight | PAK | Item asset overrides |
| No Building Stability | PAK | Difficulty-setting asset override |
| No Teleport Costs | PAK | Difficulty-setting asset override |
| Stamina Modifier | PAK + PakTools recipe | Slider unhide/max extension |
| Additional Storage Slots | Native DLL | Class-name → slot-count config |
| Character Origins | RuneSchema + Lua + PAK + web UI | Hybrid content mod |
| RuneSchema 1.0.3 | Framework | Current loader layout |
| UE4SS 4.0.0 | Framework | Current Lua/C++ host |
