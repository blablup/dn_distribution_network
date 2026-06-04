# TODO / Noch zu prüfen

- [ ] **Auto-Anlage der Default-Handelsregel „Tausch nicht mit anderen" in-game verifizieren.**
  - Implementiert in `ui/dn_sync.lua` (`ensureClosedTradeRule` / `getEnsuredClosedRuleId`), Anlage erfolgt **lazy** bei der ersten DC-Zuweisung.
  - Test: Neues Spiel starten, eine Station als DC festlegen, dann im Log prüfen auf:
    `[DN][lua][tr] Default-Handelsregel 'Tausch nicht mit anderen' angelegt, ID=N`
  - Erwartung: Regel taucht danach in der Spieler-Handelsregel-Liste auf (wie Vanilla `id=1 owner="player" factions="player" allow="1"`).
  - Code ist komplett `pcall`-gekapselt und fällt im Fehlerfall auf Regel `1` zurück → kann nichts blockieren.
