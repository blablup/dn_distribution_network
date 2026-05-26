# Compatibility

---

## Dependencies

| Mod | Required? | Notes |
|---|---|---|
| **sn_mod_support_apis** | **Yes** | Provides the Simple Menu API (global options menu) and Interact Menu API (right-click actions). Steam Workshop ID: `2042901274`. |
| **kuertee_ui_extensions** | Recommended | Enables the *Custom Actions Group* feature so all DN actions appear as a tidy sub-menu instead of scattered individual entries. Also required for the Station Info Network Trade tab. |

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
