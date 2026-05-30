# Compatibility

---

## Dependencies

| Mod | Required? | Notes |
|---|---|---|
| **sn_mod_support_apis** | **Yes** | Provides the Simple Menu API (global options menu) and Interact Menu API (right-click actions). Steam Workshop ID: `2042901274`. |
| **kuertee_ui_extensions** | Recommended | Enables the *Custom Actions Group* feature so all DN actions appear as a tidy sub-menu instead of scattered individual entries. Also required for the Station Info Network Trade tab. |

---

## Removing the mod / Save compatibility

As of **v109 (1.0.9)** Distribution Network can be removed from an existing
savegame. The mod's `content.xml` is set to `save="false"`, so X4 does **not**
treat it as a mandatory extension for any savegame created with it active.

**How it works**

- All persistent state (DC list, reference DC, priority DCs, ship roles, all
  settings, Network-Trade config) lives in blackboard values on `player.entity`
  and in component markers (`$ship.pilot.$dn_role` etc.). These are part of the
  universe save and are reconstructed by `DN_Init` on every game load.
- The `save` attribute only controls whether the extension is **required** to
  load a save — it does not control whether data is written. Switching it to
  `false` therefore changes nothing about how the mod behaves while installed;
  it only lifts the hard load-lock.
- When the mod is removed, the leftover `$dn_*` blackboard values become inert
  orphan data (harmless, like any other removed blackboard mod).

**Migrating a save that was created with v108 or earlier**

Savegames created while the mod still had `save="true"` remain locked to the mod
(their header was written under the old flag and X4 will refuse to list them
without the extension). To recover such a save:

1. Install/enable this version (v109+, `save="false"`).
2. Load the old save **with the mod active** — it loads normally.
3. **Save to a new slot.**
4. The new save no longer marks DN as save-critical and can be loaded **without**
   the mod afterwards.

The original (v108) save file itself cannot be unlocked retroactively by any mod
change — only the re-save under the new flag is removable.

---

## Known-Compatible Mods

Distribution Network uses a dedicated `dn_collect` order ID and does not interfere
with the order queues of other trading mods. The following have been tested
alongside DN without issues:

- **Galaxy Trader**
- **Warehouse Fleets**
- **Custom Tabs**
- **Station Production Overview**

---

## Known Limitations

### `SetContainerNPCTrade` is sandbox-restricted

The automatic *"Do not trade with others"* policy applied when a station is marked
as a DC may silently fail on some setups because `SetContainerNPCTrade` is
restricted in the MD-event Lua context.

**Workaround:** Set the *"Do not trade with others"* policy manually in the vanilla
station UI after marking a station as a DC.

### DC ↔ DC delta not fully verified with asymmetric sizes

The DC ↔ DC minimum delta threshold still needs end-to-end verification with
very asymmetric DC configurations (e.g. a very small DC vs. a very large Prio-DC).

### Manager skill progression is slow

X4 NPC station-manager skill (Management) progresses slowly in vanilla.
Trade orders created by this mod count towards station experience the same way
vanilla auto-trade does, but expect hours to days of in-game time before a skill
star is gained. Set debug level ≥ 2 to log the current Management skill every
cycle so you can monitor progression.

### Un-marking a DC does not reset trade rules

When you remove a station's DC status, the mod does **not** reset the
*"Do not trade with others"* global trade rule that was applied on marking.
Re-enable NPC trading manually in the station UI if needed.

---

*Next: [Roadmap](roadmap.md) — open bugs and planned features.*
