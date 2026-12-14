# WW_ItemWeightStack (experimental)

The approved **Stack and Weight** PAK is a 130-item armour-only override built
against an older asset layout, so it is not used directly. This module scales
`ItemData.Weight` and `MaxStackSize` at runtime with a config instead.

Disabled by default (`Enabled = false`) because stack changes need an in-game
test. Enable after backing up a world; it never compounds because it remembers
the original values per item asset.
