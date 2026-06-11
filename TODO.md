# TODO / Noch zu prüfen

- [ ] **Auto-Anlage der Default-Handelsregel „Tausch nicht mit anderen" in-game verifizieren.**
  - Implementiert in `ui/dn_sync.lua` (`ensureClosedTradeRule` / `getEnsuredClosedRuleId`), Anlage erfolgt **lazy** bei der ersten DC-Zuweisung.
  - Test: Neues Spiel starten, eine Station als DC festlegen, dann im Log prüfen auf:
    `[DN][lua][tr] Default-Handelsregel 'Tausch nicht mit anderen' angelegt, ID=N`
  - Erwartung: Regel taucht danach in der Spieler-Handelsregel-Liste auf (wie Vanilla `id=1 owner="player" factions="player" allow="1"`).
  - Code ist komplett `pcall`-gekapselt und fällt im Fehlerfall auf Regel `1` zurück → kann nichts blockieren.

- [ ] Englische Übersetzung unvollständig/unsauber — die englischen Texte im DN-UI passen noch nicht ganz (Strings prüfen/vervollständigen).
- [ ] "Spieler-Marge" hat komische Beschriftung — Label der Spieler-Marge im UI überarbeiten (klarere/korrekte Bezeichnung).
- [ ] "DC-DC Mindest-Delta" in 1%-Schritten statt 5%-Schritten — der Einstellregler für dn_dc_delta_min soll in 1‑Prozent‑Schritten justierbar sein, nicht nur in 5‑Prozent‑Schritten.
