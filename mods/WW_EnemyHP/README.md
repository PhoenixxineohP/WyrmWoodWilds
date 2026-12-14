# WW_EnemyHP

1:1 port of **Enemy HP Numbers 1.3.3** by Maxxfilth, used with permission. The
original `Scripts/main.lua`, `config.txt` and `modmenu.json` are kept as the
reference implementation; only a module header was added.

- Config: `ue4ss/WWEnemyHP/config.txt`
- Reads true HP through `AttributeFunctionLibrary`, writes the bar's
  `DebugHealthValues`, reads weaknesses from `AIAttributesComponent`.
- In-game settings through Mod Menu when installed.
