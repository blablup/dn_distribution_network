# TODO

Open verifications and known issues. Planned features live in the
[Roadmap](docs/roadmap.md).

---

## Open Verifications (need in-game testing)

- [ ] **Default trade rule auto-creation** — *"Do not trade with others"* is created
  lazily on the first DC assignment (`ui/dn_sync.lua`,
  `ensureClosedTradeRule` / `getEnsuredClosedRuleId`).
  - Test: start a new game, mark a station as DC, then check the log for
    `[DN][lua][tr] Default-Handelsregel 'Tausch nicht mit anderen' angelegt, ID=N`.
  - Expectation: the rule appears in the player trade-rule list (like vanilla
    `id=1 owner="player" factions="player" allow="1"`).
  - The code is fully `pcall`-wrapped and falls back to rule `1` on error, so it
    cannot block anything.

- [ ] **Per-DC local-price override** — verify end-to-end: the interact toggle sets and
  clears the flag, the flag survives save/load, a flagged DC's prices differ from the
  network price when its own range is smaller, and a ware with no local NPC correctly
  gets **no** override (no fallback). Check the `[prices] LOKALE Festpreise …` log and
  the Lua `Festpreise: … LOKAL` line.

- [ ] **DC ↔ DC minimum delta** — needs end-to-end verification with asymmetric DC
  sizes (small DC vs. very large Prio-DC).

- [ ] **NPC sell-limit overrides** — confirm that `find_buy_offer` / `find_sell_offer`
  with `tradepartner=$ship` honours per-ware sell-limit overrides on NPC stations
  (i.e. an NPC will not sell below its configured reserve).

- [ ] **Multi-ware-trip stress test** with > 3 wares — is the cargo-room estimate
  `cargo.capacity.{transport}` accurate when secondary wares share the same physical
  bay but have different volumes?

---

## Known Bugs / Small Fixes

- [ ] **`SetContainerNPCTrade` sandbox restriction** — the automatic *"Do not trade
  with others"* policy applied on DC marking may silently fail on some setups; the
  interact-menu action inherits the same restriction. Needs either a UI-event-driven
  dispatch or an alternative API call.
  **Workaround:** set the policy manually in the station UI.

- [ ] **`$dn_park` marker set fails for some ships** — `set_value $ship.$dn_park` logs
  `Failed to set component.{…}.$dn_park to value 1` for certain ships in
  `DN_Do_Collect` and `DN_Do_Sell`. Non-fatal (move/dock and trade orders still get
  created) and ship-specific. Likely fix: store the marker on the pilot
  (`$ship.pilot.$dn_park`) instead of the ship and update all read sites consistently.
  Needs in-game testing since the park system is load-bearing.

- [ ] **English localisation incomplete** — some English UI strings are missing or
  awkward; review and complete the l044 texts.

- [ ] **"Player margin" label unclear** — rework the label of the player-margin
  setting in the options UI.
