-- ============================================================
-- Distribution Network – dn_sync.lua
-- Synchronisiert Wareneinstellungen von Referenz-DC auf alle DCs.
-- Prio-DCs bekommen höhere Kauf-Limits (prio_max_pct).
-- Normale DCs werden auf prio_min_pct gekappt.
-- ============================================================

local ffi = require("ffi")
local C = ffi.C

ffi.cdef [[
    typedef uint64_t UniverseID;
    typedef int32_t  TradeRuleID;
    UniverseID GetPlayerID(void);
    uint32_t GetNumCargoTransportTypes(UniverseID containerid, bool merge);
    uint32_t GetCargoTransportTypes(StorageInfo* result, uint32_t resultlen, UniverseID containerid, bool merge, bool aftertradeorders);
    bool    GetContainerWareIsBuyable(UniverseID containerid, const char* wareid);
    bool    GetContainerWareIsSellable(UniverseID containerid, const char* wareid);
    int32_t GetContainerBuyLimit(UniverseID containerid, const char* wareid);
    int32_t GetContainerSellLimit(UniverseID containerid, const char* wareid);
    bool    HasContainerBuyLimitOverride(UniverseID containerid, const char* wareid);
    bool    HasContainerSellLimitOverride(UniverseID containerid, const char* wareid);
    bool    HasContainerOwnTradeRule(UniverseID containerid, const char* ruletype, const char* wareid);
    void    ClearContainerBuyLimitOverride(UniverseID containerid, const char* wareid);
    void    ClearContainerSellLimitOverride(UniverseID containerid, const char* wareid);
    void    SetContainerBuyLimitOverride(UniverseID containerid, const char* wareid, int32_t amount);
    void    SetContainerSellLimitOverride(UniverseID containerid, const char* wareid, int32_t amount);
    void    SetContainerWareIsBuyable(UniverseID containerid, const char* wareid, bool allowed);
    void    SetContainerWareIsSellable(UniverseID containerid, const char* wareid, bool allowed);
    TradeRuleID GetContainerTradeRuleID(UniverseID containerid, const char* ruletype, const char* wareid);
    void    SetContainerTradeRule(UniverseID containerid, TradeRuleID id, const char* ruletype, const char* wareid, bool value);
    void    AddTradeWare(UniverseID containerid, const char* wareid);
    void    RemoveTradeWare(UniverseID containerid, const char* wareid);
    void    SetContainerNPCTrade(UniverseID containerid, bool enable);
    bool    HasContainerStockLimitOverride(UniverseID containerid, const char* wareid);
    int32_t GetContainerStockLimit(UniverseID containerid, const char* wareid);
    void    SetContainerStockLimitOverride(UniverseID containerid, const char* wareid, int32_t amount);
    void    ClearContainerStockLimitOverride(UniverseID containerid, const char* wareid);
    uint32_t GetNumWares(const char* tags, bool research, const char* licenceownerid, const char* exclusiontags);
    uint32_t GetWares(const char** result, uint32_t resultlen, const char* tags, bool research, const char* licenceownerid, const char* exclusiontags);
    double  GetContainerWareConsumption(UniverseID containerid, const char* wareid, bool ignorestate);
    double  GetContainerWareProduction(UniverseID containerid, const char* wareid, bool ignorestate);
]]

-- Preis-Override-FFI separat + defensiv: diese Funktionen sind vom Spielkern
-- bereits deklariert. Eine identische Re-Deklaration ist ok, ein evtl.
-- Signatur-Mismatch wuerde aber den ganzen cdef-Block oben sprengen — daher
-- in einen eigenen pcall. Schlaegt es fehl, sind die Funktionen via ffi.C
-- (Kern-Deklaration) trotzdem erreichbar.
pcall(function()
    ffi.cdef [[
        int64_t GetContainerWarePrice(UniverseID containerid, const char* wareid, bool buyprice);
        bool    HasContainerWarePriceOverride(UniverseID containerid, const char* wareid, bool buyprice);
        void    SetContainerWarePriceOverride(UniverseID containerid, const char* wareid, bool buyprice, int64_t price);
        void    ClearContainerWarePriceOverride(UniverseID containerid, const char* wareid, bool buyprice);
    ]]
end)

-- Reservierungen geplanter Transfers (X4-Game-Mechanik) – separat + defensiv,
-- da diese Funktion evtl. schon vom Kern deklariert ist. buy=false → ausgehende
-- (Verkaufs-)Reservierungen, buy=true → eingehende (Kauf-)Reservierungen.
pcall(function()
    ffi.cdef [[
        uint32_t GetWareReservationsForWare(UniverseID containerid, const char* wareid, bool buy);
    ]]
end)

local function log(msg)
    if type(DebugError) == "function" then
        DebugError("[DN][lua] " .. tostring(msg))
    end
end

-- Component-Referenz → uint64
local function toID64(value)
    if value == nil then return 0 end
    local t = type(value)
    if t == "number" then return value end
    if t == "cdata"  then return tonumber(value) or ConvertStringTo64Bit(tostring(value)) end
    if t == "userdata" or t == "string" then
        local s = tostring(value)
        local num = s:match("ID:%s*(%d+)")
        if num then return tonumber(num) end
        return ConvertStringTo64Bit(s)
    end
    return 0
end

local function getPlayerId()
    local current = C.GetPlayerID()
    if current == nil or current == 0 then return 0 end
    return ConvertStringToLuaID(tostring(current))
end

-- Storage-Limit-Override setzen (Frachtraumzuweisung). Bevorzugt die GLOBALE
-- X4-Funktion (funktioniert im UI-Lua-Kontext, wie im Netzwerk-Handel-Tab
-- bewiesen); faellt auf die C.-FFI-Variante zurueck. Liefert true wenn nach dem
-- Setzen ein Override aktiv ist (Read-Back zur Verifikation im Log).
local function setStockOverride(id64, ware, units)
    units = math.floor(units)
    if units < 0 then units = 0 end
    if type(SetContainerStockLimitOverride) == "function" then
        pcall(function() SetContainerStockLimitOverride(id64, ware, units) end)
    else
        pcall(function() C.SetContainerStockLimitOverride(id64, ware, units) end)
    end
    -- Read-Back: die GLOBALE Funktion liefert verlaessliche Ergebnisse; die reine
    -- C.-FFI-Variante meldet hier faelschlich immer false (siehe Netzwerk-Handel-Tab).
    local has = false
    if type(HasContainerStockLimitOverride) == "function" then
        pcall(function() has = HasContainerStockLimitOverride(id64, ware) end)
    else
        pcall(function() has = C.HasContainerStockLimitOverride(id64, ware) end)
    end
    return has
end

-- Cargo-Kapazitäten nach Transport-Typ
local function getCargoCapacities(id64)
    local caps = {}
    local n = C.GetNumCargoTransportTypes(id64, true)
    if n == 0 then return caps end
    local buf = ffi.new("StorageInfo[?]", n)
    local count = C.GetCargoTransportTypes(buf, n, id64, true, false)
    for i = 0, count - 1 do
        local t = ffi.string(buf[i].transport)
        caps[t] = (caps[t] or 0) + buf[i].capacity
    end
    return caps
end

-- Alle Waren + Einstellungen einer Station lesen
local function collectWareData(id64)
    local luaID = ConvertStringToLuaID(tostring(id64))
    local products, tradewares, cargoWares
    local ok = pcall(function()
        products, tradewares, cargoWares = GetComponentData(luaID, "products", "tradewares", "cargo")
    end)
    if not ok then
        log("GetComponentData fehlgeschlagen für " .. tostring(id64))
        return nil
    end
    if type(products)   ~= "table" then products   = {} end
    if type(tradewares) ~= "table" then tradewares = {} end
    if type(cargoWares) ~= "table" then cargoWares = {} end

    local wares, waresSet = {}, {}
    local function addWare(w)
        if w and not waresSet[w] then
            waresSet[w] = true
            wares[#wares + 1] = w
        end
    end
    for _, w in ipairs(products)   do addWare(w) end
    for _, w in ipairs(tradewares) do addWare(w) end
    for w, _ in pairs(cargoWares)  do addWare(w) end

    local caps = getCargoCapacities(id64)
    local wareMap = {}
    for _, ware in ipairs(wares) do
        local transport, volume = "container", 1
        if GetWareData then
            local _, t, v = GetWareData(ware, "name", "transport", "volume")
            if t then transport = t end
            if v and v > 0 then volume = v end
        end
        local capForWare   = caps[transport] or 0
        local storageLimit = 0
        -- GetWareProductionLimit ist eine globale X4-Funktion (nicht in FFI cdef)
        if type(GetWareProductionLimit) == "function" then
            storageLimit = GetWareProductionLimit(id64, ware) or 0
        end
        local storagePct = (capForWare > 0) and (100.0 * storageLimit / capForWare) or 100.0
        local okOvr, hasOvr = pcall(function()
            return C.HasContainerStockLimitOverride(id64, ware)
        end)
        local storageLimitOverride = okOvr and hasOvr or false
        wareMap[ware] = {
            transport            = transport,
            volume               = volume,
            stock                = tonumber(cargoWares[ware]) or 0,
            storageLimit         = storageLimit,
            storagePct           = storagePct,
            storageLimitOverride = storageLimitOverride,
            buy = {
                allowed  = C.GetContainerWareIsBuyable(id64, ware),
                limit    = C.GetContainerBuyLimit(id64, ware),
                limitPct = (storageLimit > 0) and (100.0 * C.GetContainerBuyLimit(id64, ware) / storageLimit) or 100.0,
                override = C.HasContainerBuyLimitOverride(id64, ware),
                rule     = C.GetContainerTradeRuleID(id64, "buy", ware),
                ownRule  = C.HasContainerOwnTradeRule(id64, "buy", ware),
            },
            sell = {
                allowed  = C.GetContainerWareIsSellable(id64, ware),
                limit    = C.GetContainerSellLimit(id64, ware),
                limitPct = (storageLimit > 0) and (100.0 * C.GetContainerSellLimit(id64, ware) / storageLimit) or 100.0,
                override = C.HasContainerSellLimitOverride(id64, ware),
                rule     = C.GetContainerTradeRuleID(id64, "sell", ware),
                ownRule  = C.HasContainerOwnTradeRule(id64, "sell", ware),
            },
        }
    end
    return { id64 = id64, wares = wares, wareMap = wareMap, caps = caps }
end

-- Einzelne Ware nach AddTradeWare nachladen — vermeidet teuren Full-Station-
-- Rescan, der bei vielen Waren tausende FFI-Calls in einem Event-Callback macht
-- (Crash-Risiko bei der Initial-Sync einer leeren DC).
local function loadSingleWare(tgtID64, ware, tgtData)
    if not tgtData then return nil end
    local transport, volume = "container", 1
    if GetWareData then
        local _, t, v = GetWareData(ware, "name", "transport", "volume")
        if t then transport = t end
        if v and v > 0 then volume = v end
    end
    local capForWare   = tgtData.caps[transport] or 0
    local storageLimit = 0
    if type(GetWareProductionLimit) == "function" then
        storageLimit = GetWareProductionLimit(tgtID64, ware) or 0
    end
    local storagePct = (capForWare > 0) and (100.0 * storageLimit / capForWare) or 100.0
    local stock = 0
    pcall(function()
        local c = GetComponentData(ConvertStringToLuaID(tostring(tgtID64)), "cargo")
        if type(c) == "table" then stock = tonumber(c[ware]) or 0 end
    end)
    local entry = {
        transport            = transport,
        volume               = volume,
        stock                = stock,
        storageLimit         = storageLimit,
        storagePct           = storagePct,
        storageLimitOverride = false,
        buy = {
            allowed  = C.GetContainerWareIsBuyable(tgtID64, ware),
            limit    = C.GetContainerBuyLimit(tgtID64, ware),
            limitPct = 100.0,
            override = false,
            rule     = C.GetContainerTradeRuleID(tgtID64, "buy", ware),
            ownRule  = false,
        },
        sell = {
            allowed  = C.GetContainerWareIsSellable(tgtID64, ware),
            limit    = C.GetContainerSellLimit(tgtID64, ware),
            limitPct = 100.0,
            override = false,
            rule     = C.GetContainerTradeRuleID(tgtID64, "sell", ware),
            ownRule  = false,
        },
    }
    tgtData.wareMap[ware] = entry
    tgtData.wares[#tgtData.wares + 1] = ware
    return entry
end

-- Ware lokal gesperrt? Wert-Konvention 1 (X4-Blackboard speichert booleans nicht
-- zuverlaessig zurueck) — daher truthy (nicht-nil, nicht-0) statt == true pruefen.
-- Defensiv auch den $-praefixierten Key beruecksichtigen.
local function isWareLocked(lockedWares, ware)
    if type(lockedWares) ~= "table" then return false end
    local v = lockedWares[ware]
    if v == nil then v = lockedWares["$" .. ware] end
    return v ~= nil and v ~= 0 and v ~= false
end

-- Sync eine Ziel-Station
local function syncDC(srcData, tgtID64, isPrioDC, prioMinPct, prioMaxPct, mgSell, mgBuy, lockedWares, closedSellId, respectBans)
    mgSell = mgSell or {}
    mgBuy  = mgBuy  or {}
    local capPct = isPrioDC and prioMaxPct or prioMinPct
    log("syncDC: " .. tostring(tgtID64) .. (isPrioDC and " [PRIO]" or "") .. " capPct=" .. string.format("%.0f%%", capPct * 100))

    local tgtData = collectWareData(tgtID64)
    if not tgtData then
        log("  Ziel nicht lesbar")
        return { added = 0, buy = 0, sell = 0, rules = 0 }
    end

    -- Sektor-Warenverbote: Polizei-Fraktion der Ziel-DC ueber ihre Zone ermitteln
    -- (native Vanilla-Kette: station.zoneid -> zone.policefaction). Danach pro Ware
    -- IsWareIllegalTo(ware,"player",pf) (lizenz-bewusst, exakt wie das Karten-Menue).
    -- Alles defensiv: fehlt ein Feld/die Funktion, bleibt banPoliceFaction nil und
    -- das Feature degradiert still zu "nichts verboten".
    local banPoliceFaction
    if respectBans then
        if type(IsWareIllegalTo) ~= "function" then
            log("WARN: IsWareIllegalTo nicht verfuegbar -> Sektor-Warenverbote inaktiv")
        else
            local ok, zoneid = pcall(GetComponentData, ConvertStringToLuaID(tostring(tgtID64)), "zoneid")
            if ok and zoneid then
                local ok2, pf = pcall(GetComponentData, zoneid, "policefaction")
                if ok2 and pf and pf ~= "" then banPoliceFaction = pf end
            end
            log("  Sektor-Warenverbote aktiv, Polizei-Fraktion=" .. tostring(banPoliceFaction))
        end
    end

    local nAdded, nBuy, nSell, nRule, nOvr = 0, 0, 0, 0, 0

    for _, ware in ipairs(srcData.wares) do
        local src = srcData.wareMap[ware]
        if src then
            local tgt = tgtData.wareMap[ware]
            if not tgt then
                C.AddTradeWare(tgtID64, ware)
                nAdded = nAdded + 1
                tgt = loadSingleWare(tgtID64, ware, tgtData)
            end

            if tgt then
                local tgtCap = tgtData.caps[src.transport] or 0

                -- Ist diese Ware in der Jurisdiktion dieser DC illegal? (nur wenn
                -- Feature an UND Polizei-Fraktion ermittelbar). banPoliceFaction ist
                -- sonst nil -> banned=false -> unveraendertes Verhalten.
                local banned = banPoliceFaction and IsWareIllegalTo(ware, "player", banPoliceFaction)

                -- ── Frachtraumzuweisung prozentual von der Ref-DC kopieren ──
                -- Der zugewiesene Lager-Anteil (StockLimitOverride) soll auf ALLEN
                -- DCs prozentual gleich sein. Ref-Anteil = refLimit_m³ / refCap_m³,
                -- auf Ziel-Kapazitaet umgerechnet und als Override gesetzt.
                -- (Funktioniert im UI-Lua-Kontext; frueher faelschlich als
                -- "sandboxed" ausgelassen.) BuyLimit unten bleibt fuer die
                -- dynamische bedarfsbasierte Verteilung.
                -- AUSNAHME: hat der Spieler das Lager-Limit dieser Ware auf DIESER
                -- DC lokal gesperrt (NetTrade-Tab), wird es NICHT ueberschrieben.
                -- tgt.storageLimit behaelt dann den aktuellen lokalen Wert (fuer die
                -- Buy/Sell-Limit-Berechnung weiter unten).
                local locked = isWareLocked(lockedWares, ware)
                if locked then
                    log("  Frachtraum lokal gesperrt -> nicht synchronisiert: " .. tostring(ware))
                elseif banned then
                    -- Verbotene Ware: KEINEN neuen Lagerplatz reservieren. Bereits
                    -- vorhandenen Bestand halten (minimaler Floor +2%, damit andere
                    -- DCs ihn noch ueber das Sell-Angebot abziehen koennen); bei
                    -- Bestand 0 gar kein Override -> die DC baut keinen Vorrat auf.
                    local keep = math.ceil((tgt.stock or 0) * 1.02)
                    if keep >= 1 then
                        if setStockOverride(tgtID64, ware, keep) then nOvr = nOvr + 1 end
                        tgt.storageLimit = keep
                    else
                        tgt.storageLimit = 0
                    end
                    log("  verbotene Ware -> kein Lagerplatz reserviert: " .. tostring(ware))
                else
                    local vol      = (src.volume and src.volume > 0) and src.volume or 1
                    local srcCapM3 = srcData.caps[src.transport] or 0
                    local refFrac  = (srcCapM3 > 0) and (src.storageLimit * vol / srcCapM3) or 0
                    local tgtUnits = (tgtCap > 0) and math.floor(refFrac * tgtCap / vol) or 0
                    -- UNTERGRENZE: das Lagerziel darf nie unter dem aktuell GELAGERTEN
                    -- Bestand dieser DC (+2% Puffer) liegen, sonst stuende die Ware ueber
                    -- 100% (passt nicht). So passt die netzwerkweite Menge garantiert.
                    local tgtFloor = math.ceil((tgt.stock or 0) * 1.02)
                    if tgtUnits < tgtFloor then tgtUnits = tgtFloor end
                    if tgtUnits >= 1 and setStockOverride(tgtID64, ware, tgtUnits) then
                        nOvr = nOvr + 1
                        -- Buy-Limit (unten) soll dem neuen Lagerziel entsprechen.
                        tgt.storageLimit = tgtUnits
                    end
                end

                -- ──────────────────────────────────────────────────────
                -- Neue Logik: Mod erstellt automatisch Buy-Offers für DCs
                -- damit Frachter zwischen ihnen verteilen können.
                --
                -- Auf Ref-DC pro Ware:
                --   "Stationseinstellung verwenden" gesetzt (ownRule=false)
                --     → Der Mod handhabt die Ware: setzt buy aktiv mit Limit basierend
                --       auf Lagerfläche × capPct. Keine sell-offer (interne Verteilung).
                --   "Keine Beschränkung" oder andere Regel gesetzt (ownRule=true)
                --     → Spieler will diese Ware extern handeln: Regel + Limits 1:1 kopieren
                -- ──────────────────────────────────────────────────────

                -- ─ Kauf ─
                if banned then
                    -- Verbotene Ware: kein Kaufangebot -> die DC fragt sie nicht an.
                    -- Kauf-Limit-Override entfernen. Das Sell-Angebot bleibt unten
                    -- UNANGETASTET, damit andere (legale) DCs vorhandenen Bestand
                    -- noch abziehen koennen (gewollte Drainage).
                    C.SetContainerWareIsBuyable(tgtID64, ware, false)
                    C.ClearContainerBuyLimitOverride(tgtID64, ware)
                    log("  verbotene Ware -> nicht kaufbar (kein Kaufangebot): " .. tostring(ware))
                elseif mgBuy[ware] then
                    -- ── NetTrade-verwaltete Buy-Ware ──
                    -- Wie bei mgSell: die NetTrade-Config (buy_pct) ist die Quelle der
                    -- Wahrheit. Die Ware MUSS kaufbar sein, damit ein Kaufangebot
                    -- existiert, das der 60s-NPC-Regel-Loop oeffnen/schliessen kann.
                    -- Buy-Limit = storageLimit (gesamtes Lager kann gefuellt werden).
                    -- KEINE feste TradeRule hier — das macht der Loop dynamisch.
                    C.SetContainerWareIsBuyable(tgtID64, ware, true)
                    if tgt.storageLimit > 0 then
                        C.SetContainerBuyLimitOverride(tgtID64, ware, tgt.storageLimit)
                        nBuy = nBuy + 1
                    else
                        C.ClearContainerBuyLimitOverride(tgtID64, ware)
                    end
                elseif src.buy.ownRule then
                    -- User hat manuelle Regel auf Ref-DC → 1:1 kopieren
                    C.SetContainerWareIsBuyable(tgtID64, ware, src.buy.allowed)
                    if src.buy.allowed and src.buy.override then
                        local refLimit = (tgt.storageLimit > 0) and tgt.storageLimit or tgtCap
                        local newLimit = math.max(math.floor(src.buy.limitPct * refLimit / 100.0), 0)
                        C.SetContainerBuyLimitOverride(tgtID64, ware, newLimit)
                        nBuy = nBuy + 1
                    else
                        C.ClearContainerBuyLimitOverride(tgtID64, ware)
                    end
                    -- mgBuy-Waren sind bereits oben behandelt → hier nur Nicht-
                    -- verwaltete: Player-Regel 1:1 uebernehmen.
                    C.SetContainerTradeRule(tgtID64, src.buy.rule, "buy", ware, true)
                    nRule = nRule + 1
                else
                    -- Mod handhabt: Buy-Offer aktiv für interne Verteilung
                    C.SetContainerWareIsBuyable(tgtID64, ware, true)
                    if tgt.storageLimit > 0 then
                        -- Buy-Limit = storageLimit (gesamtes Lager kann gefüllt werden)
                        C.SetContainerBuyLimitOverride(tgtID64, ware, tgt.storageLimit)
                        nBuy = nBuy + 1
                    else
                        C.ClearContainerBuyLimitOverride(tgtID64, ware)
                    end
                    -- Keine ware-spezifische Override → globale Stationsregel ("Tausch nicht mit anderen") greift
                    -- Wir machen NICHTS an der TradeRule, damit Player-Trades durchgehen.
                    -- (Frühere Version SetContainerTradeRule(-1, ..., false) hat eigene Schiffe blockiert.)
                end

                -- ─ Verkauf ─
                if mgSell[ware] then
                    -- ── NetTrade-verwaltete Sell-Ware ──
                    -- Die NetTrade-Config (sell_pct) ist die Quelle der Wahrheit,
                    -- NICHT der IsSellable-Status der Ref-DC. Die Ware MUSS verkaufbar
                    -- sein, damit ueberhaupt ein Verkaufsangebot existiert, das der
                    -- 60s-NPC-Regel-Loop oeffnen/schliessen kann. (Behebt: Eis war auf
                    -- der Ref-DC IsSellable=false → kein Sell-Offer trotz sell_pct.)
                    -- Sell-Limit = 0: eigene Frachter liefern ab Einheit 1 (kein
                    -- Min-Fuellung-Floor → behebt Fabrik-Aushungern). NPC-Zugriff
                    -- regelt der NPC-Regel-Loop dynamisch; daher KEINE feste TradeRule.
                    C.SetContainerWareIsSellable(tgtID64, ware, true)
                    C.SetContainerSellLimitOverride(tgtID64, ware, 0)
                    nSell = nSell + 1
                    log(string.format("  sell-managed %s: sellable=true Limit=0 (Loop regelt NPC-Zugriff)", tostring(ware)))
                elseif src.sell.ownRule then
                    -- User-Regel: 1:1 kopieren (z.B. "Verkauf an alle")
                    C.SetContainerWareIsSellable(tgtID64, ware, src.sell.allowed)
                    if src.sell.allowed then
                        local refLimit = (tgt.storageLimit > 0) and tgt.storageLimit or tgtCap
                        local newLimit
                        if src.sell.override then
                            -- Spieler hat auf der Ref-DC ein EXPLIZITES Sell-Limit gesetzt.
                            -- Das zaehlt 1:1 — es wird NICHT auf die Min-Fuellung hochge-
                            -- klammert. (Wer bewusst tiefer verkaufen will, darf das auch
                            -- beim "Verkauf an alle".)
                            newLimit = math.max(math.floor(src.sell.limitPct * refLimit / 100.0), 0)
                        else
                            -- KEIN explizites Limit gesetzt → Schutz-Default: globale
                            -- Min-Fuellung als Reserve, die NICHT an NPCs verkauft wird.
                            -- Verhindert, dass eine "Verkauf an alle"-Ware ohne Limit bis
                            -- auf 0 abverkauft wird.
                            newLimit = math.floor((prioMinPct or 0) * refLimit)
                        end
                        -- Validierungs-Log: zeigt ob explizites Limit oder Min-Fuellung-
                        -- Default griff (laeuft nur fuer Waren mit eigener Verkaufsregel).
                        log(string.format("  sell-to-all %s: Limit=%d (%s, refLimit=%d, prioMin=%.0f%%)",
                            tostring(ware), newLimit,
                            src.sell.override and "explizit" or "Min-Fuellung-Default",
                            refLimit, (prioMinPct or 0) * 100))
                        if newLimit > 0 then
                            C.SetContainerSellLimitOverride(tgtID64, ware, newLimit)
                            nSell = nSell + 1
                        else
                            C.ClearContainerSellLimitOverride(tgtID64, ware)
                        end
                    else
                        C.ClearContainerSellLimitOverride(tgtID64, ware)
                    end
                    -- mgSell-Waren sind bereits oben behandelt → hier nur Nicht-
                    -- verwaltete: Player-Regel 1:1 uebernehmen.
                    C.SetContainerTradeRule(tgtID64, src.sell.rule, "sell", ware, true)
                else
                    -- Mod handhabt: KEIN Sell-Offer (Ware bleibt im Netzwerk)
                    -- Frachter holen die Ware via internal trade direkt aus dem Lager
                    C.SetContainerWareIsSellable(tgtID64, ware, true)
                    if tgt.storageLimit > 0 then
                        -- Sell-Limit auf 0 = "verkaufen wenn mehr als 0 da" → alle Ware verkaufbar
                        -- Bei "Tausch nicht mit anderen" gehen NPC nicht ran, nur Player-Frachter
                        C.SetContainerSellLimitOverride(tgtID64, ware, 0)
                        nSell = nSell + 1
                    end
                    -- Sell TradeRule: normalerweise die globale Stationsregel wirken lassen.
                    -- FIX (stale offene Sell-Regel): Diese Ware ist mod-verwaltet und wird
                    -- NICHT vom 60s-Regel-Loop betreut (nicht in mgSell). Trägt sie dennoch
                    -- eine EIGENE per-Ware-Sell-Regel, stammt die aus einer früheren Konfig
                    -- (sell_pct war einmal >0 → der Loop hatte sie auf OFFEN geschaltet) und
                    -- wird danach nirgends zurückgesetzt → NPCs kaufen die Ware dauerhaft.
                    -- Reproduziert: advancedelectronics blieb auf EINER DC "Keine Beschränkung".
                    -- Reset auf die ZU-Regel (value=true, exakt wie der Loop beim Schließen,
                    -- :SetContainerTradeRule closedSellId "sell" — NICHT das value=false-Clear,
                    -- das laut Buy-Zweig-Kommentar früher eigene Schiffe blockiert hat).
                    -- Nur schalten wenn wirklich eine abweichende eigene Regel anliegt
                    -- (kein FFI-Spam, nach dem ersten Reset ist es ein No-Op).
                    if closedSellId and closedSellId ~= 0 then
                        local hasOwn, curRid = false, 0
                        pcall(function() hasOwn = C.HasContainerOwnTradeRule(tgtID64, "sell", ware) end)
                        pcall(function() curRid = tonumber(C.GetContainerTradeRuleID(tgtID64, "sell", ware)) or 0 end)
                        if hasOwn and curRid ~= closedSellId then
                            if pcall(function() C.SetContainerTradeRule(tgtID64, closedSellId, "sell", ware, true) end) then
                                nRule = nRule + 1
                                log(string.format("  sell-reset %s: stale per-Ware-Regel %s -> ZU (ruleID=%s)",
                                    tostring(ware), tostring(curRid), tostring(closedSellId)))
                            end
                        end
                    end
                end
            end
        end
    end

    -- Untergrenze auch fuer Ziel-eigene Waren ohne Ref-Pendant (Mining-Output etc.):
    -- mindestens den aktuellen Bestand als Lagerziel sichern.
    for _, ware in ipairs(tgtData.wares) do
        local t = tgtData.wareMap[ware]
        local locked = isWareLocked(lockedWares, ware)
        if t and (t.stock or 0) > 0 and not srcData.wareMap[ware] and not locked then
            if setStockOverride(tgtID64, ware, math.ceil(t.stock * 1.02)) then nOvr = nOvr + 1 end
        end
    end

    log(string.format("  Fertig: +Waren=%d Kauf=%d Verk=%d Regeln=%d Frachtraum=%d", nAdded, nBuy, nSell, nRule, nOvr))
    return { added = nAdded, buy = nBuy, sell = nSell, rules = nRule, overrides = nOvr }
end

-- ─────────────────────────────────────────────────────────────────────────────
-- Source-Daten-Cache: collectWareData(refDC) ist teuer (alle Waren der Station).
-- Da MD jetzt N Lua-Events pro Sync-Zyklus schickt (1 pro Target-DC), würden wir
-- ohne Cache N-mal dieselbe Ref-DC neu analysieren. Cache wird invalidiert wenn
-- 5s ohne neuen Sync-Request vergangen sind ODER ref-ID wechselt.
-- ─────────────────────────────────────────────────────────────────────────────
local srcCache = { id64 = 0, data = nil, t = 0 }
local function getSourceData(refID64)
    local now = GetCurRealTime and GetCurRealTime() or 0
    if srcCache.id64 == refID64 and srcCache.data and (now - srcCache.t) < 5 then
        return srcCache.data
    end
    srcCache.data = collectWareData(refID64)
    srcCache.id64 = refID64
    srcCache.t    = now
    return srcCache.data
end

-- ─────────────────────────────────────────────────────────────────────────────
-- Festpreise auf eine DC anwenden (Mod-managed buy/sell prices).
-- MD hat pro NetTrade-Ware den Zielpreis vorberechnet und unter
-- player.entity.$DN_ManagedPrices abgelegt (string-keyed → bridge-sicher).
-- Hier wird pro DC der Buy-/Sell-Preis-Override gesetzt.
--   set_buy/set_sell = welche Seite gesetzt werden soll
--   buy/sell         = Zielpreis (per Einheit)
-- Wenn das Feature aus ist → nichts tun (vorhandene Overrides bleiben).
-- ─────────────────────────────────────────────────────────────────────────────
-- localPrices: optionale, nur fuer DIESE DC gueltige Preis-Tabelle (gleiches
-- Format wie $DN_ManagedPrices). Ist sie gesetzt (DC mit $dn_local_prices
-- markiert → "Nur eigene Reichweite"), wird AUSSCHLIESSLICH sie verwendet; es
-- gibt KEINEN Fallback auf den netzweiten Preis. Waren ohne lokalen NPC fehlen
-- in der Tabelle und bekommen daher keinen Override.
-- WICHTIG (FFI): Preis-Overrides ueber die exe-injizierten BARE Globals setzen/
-- loeschen (SetContainerWarePriceOverride / ClearContainerWarePriceOverride), wie
-- das Vanilla-Stationsmenue -- NICHT ueber ffi.C.*: die rohe C-Variante ist
-- "restricted" (Protected UI mode ab X4 7.5) und wirft "Access to FFI function ...
-- is restricted!". Beide setzen nur den Preis DIESER Station (DC), nie den Markt.
local function applyManagedPrices(pid, tgtID64, localPrices)
    local dcKey = "dc" .. tostring(tgtID64)

    -- Von uns zuletzt gesetzte Overrides dieser DC -- persistente Blackboard-Map
    -- (ueberlebt Speichern/Laden, analog $dn_saved_limit_locks). Damit beim
    -- Deaktivieren des Festpreis-Schalters ODER wenn eine Ware aus dem Netz faellt
    -- GENAU unsere Overrides wieder entfernt werden, ohne fremde, vom Spieler
    -- manuell gesetzte Preise anzutasten. Nicht-numerische Keys ("dc"..id, "ware|B")
    -- -> sicher vor der Blackboard-Integer-Key-Wandlung.
    --   $dn_saved_price_overrides = { ["dc"..id] = { ["ware|B"]=true, ["ware|S"]=true } }
    local allPrev = GetNPCBlackboard(pid, "$dn_saved_price_overrides")
    if type(allPrev) ~= "table" then allPrev = {} end
    local prev = allPrev[dcKey]
    if type(prev) ~= "table" then prev = {} end

    -- Ziel-Zustand bestimmen: bei deaktivierten Festpreisen (oder unbrauchbarer
    -- Tabelle) ist desired leer -> der Reconcile entfernt alle unsere Overrides.
    -- flag == nil bedeutet: MD hat den Zustand fuer diesen Zyklus noch NICHT
    -- gespiegelt. Dann NICHTS tun (weder setzen noch clearen) — sonst wuerde ein
    -- nil-Flag wie "deaktiviert" behandelt und alle Overrides faelschlich entfernt.
    local flag = GetNPCBlackboard(pid, "$dn_manage_prices")
    if flag == nil then return end
    local enabled = (flag == 1 or flag == true)
    local isLocal = (type(localPrices) == "table")
    local desired = {}   -- ["ware|B"/"ware|S"] = Preis
    if enabled then
        local mp = isLocal and localPrices or GetNPCBlackboard(pid, "$DN_ManagedPrices")
        if type(mp) == "table" then
            for ware, e in pairs(mp) do
                if type(e) == "table" then
                    -- Aeusserer Key = Ware-ID-String (evtl. $-Prefix durch die Bridge).
                    -- set_buy/set_sell kommen als 0/1 (Zahl) -- in Lua ist 0 TRUTHY,
                    -- daher explizit auf 1/true pruefen.
                    local wareid = tostring(ware):gsub("^%$", "")
                    local setBuy  = e["$set_buy"]  or e.set_buy
                    local setSell = e["$set_sell"] or e.set_sell
                    if setBuy == 1 or setBuy == true then
                        local p = e["$buy"] or e.buy
                        if type(p) == "number" and p > 0 then desired[wareid .. "|B"] = math.floor(p) end
                    end
                    if setSell == 1 or setSell == true then
                        local p = e["$sell"] or e.sell
                        if type(p) == "number" and p > 0 then desired[wareid .. "|S"] = math.floor(p) end
                    end
                end
            end
        end
    end

    local nSet, nClr = 0, 0
    -- 1) Entfernen, was wir frueher setzten und nun nicht mehr gewuenscht ist.
    --    NUR clearen, wenn wir den Soll-Zustand sicher kennen: entweder explizit
    --    DEAKTIVIERT (echtes Aus -> alles entfernen), oder AKTIV mit nicht-leerem
    --    desired (echte Daten -> ueberholte Waren entfernen). Ein leeres desired bei
    --    AKTIV heisst i.d.R. "Tabelle diesen Zyklus (noch) leer" -> NICHT clearen
    --    (verhindert Flackern, waehrend MD die Preise gerade neu aufbaut).
    local doClears = (not enabled) or (next(desired) ~= nil)
    if doClears then
        for key in pairs(prev) do
            if not desired[key] then
                local ware, side = key:match("^(.-)|([BS])$")
                if ware and pcall(function() ClearContainerWarePriceOverride(tgtID64, ware, side == "B") end) then
                    nClr = nClr + 1
                end
            end
        end
    end
    -- 2) Gewuenschte Overrides setzen/aktualisieren.
    local now = {}
    for key, price in pairs(desired) do
        local ware, side = key:match("^(.-)|([BS])$")
        if ware and pcall(function() SetContainerWarePriceOverride(tgtID64, ware, side == "B", price) end) then
            now[key] = true
            nSet = nSet + 1
        end
    end

    -- Tracking NUR bei autoritativem Zustand (doClears) persistieren; bei
    -- transient leerem desired (nicht doClears) bleibt prev unangetastet, sonst
    -- ginge die Tracking-Info verloren und ein spaeteres Clear waere unmoeglich.
    -- (leere DC-Eintraege entfernen -> Map schlank halten.)
    if doClears then
        allPrev[dcKey] = next(now) and now or nil
        pcall(function() SetNPCBlackboard(pid, "$dn_saved_price_overrides", allPrev) end)
    end

    if nSet > 0 or nClr > 0 then
        log(string.format("  Festpreise: %d gesetzt, %d entfernt (DC %s%s)",
            nSet, nClr, tostring(tgtID64), (enabled and isLocal) and ", LOKAL" or ""))
    end
end

-- ─────────────────────────────────────────────────────────────────────────────
-- NetTrade NPC-Regel-Loop (Stufe 2b) – Schalt-Zustand pro DC/Ware.
-- Die OFFEN/ZU-Regel-IDs werden NICHT mehr von der Ref-DC erfasst (dort ist i.d.R.
-- nichts "offen", daher kam frueher faelschlich ueberall id=1 = ZU heraus). Statt-
-- dessen (Vanilla-Semantik aus menu_map.lua verifiziert):
--   OFFEN = "Keine Beschraenkung" = Dropdown-ID -1, value=true (NPCs erlaubt).
--   ZU    = Stations-Default-Regel des Ziel-DC (i.d.R. "Tausch nicht mit anderen"),
--           live via GetContainerTradeRuleID(dc, type, "") ermittelt, value=true.
--           Eigene Schiffe handeln darunter weiter, NPCs sind geblockt.
--   trSellApplied / trBuyApplied  "dcID|ware" -> zuletzt GESETZTE Regel-ID.
--     (Nicht mehr nur bool! Aendert der Spieler die konfigurierte OFFEN/ZU-Regel,
--      weicht der Cache-Wert von der neuen Soll-ID ab → die Regel wird erneut
--      geschaltet, obwohl der OFFEN/ZU-Zustand selbst unveraendert blieb.)
--   trStationApplied              "dcID|type" -> zuletzt gesetzte Stations-Default-
--     Regel-ID (ware=""). Wird im Sync je DC auf die konfigurierte ZU-Regel
--     gesetzt, damit ALLE DCs (und alle nicht explizit geschalteten Waren als
--     Default-Erbe) die gewuenschte ZU-Regel tragen.
-- ─────────────────────────────────────────────────────────────────────────────
local trSellApplied    = {}
local trBuyApplied     = {}
local trStationApplied = {}

-- Aus den (vom Regel-Loop befuellten) Blackboard-Maps die Menge der vom Loop
-- verwalteten Waren ableiten (sell_pct/buy_pct > 0). Diese Waren managt der Loop
-- bzgl. NPC-Zugriff; Sync darf ihre Regel daher NICHT mehr fest ueberschreiben.
local function trManagedWareSets(pid)
    local mgSell, mgBuy = {}, {}
    local sm = GetNPCBlackboard(pid, "$DN_TR_SellPct")
    local bm = GetNPCBlackboard(pid, "$DN_TR_BuyPct")
    if type(sm) == "table" then
        for w, v in pairs(sm) do
            if (tonumber(v) or 0) > 0 then mgSell[tostring(w):gsub("^%$", "")] = true end
        end
    end
    if type(bm) == "table" then
        for w, v in pairs(bm) do
            if (tonumber(v) or 0) > 0 then mgBuy[tostring(w):gsub("^%$", "")] = true end
        end
    end
    return mgSell, mgBuy
end

-- ============================================================
-- Konfigurierte Handelsregel-IDs (NetTrade-Tab Dropdowns).
-- Lua-eigene, persistente Blackboard-Keys auf der Player-Entity:
--   $dn_saved_tr_open_rule   = TradeRuleID fuer den OFFEN-Zustand (Default -1
--                              = "Keine Beschraenkung", NPCs duerfen handeln)
--   $dn_saved_tr_closed_rule = TradeRuleID fuer den ZU-Zustand (Default nil →
--                              Stations-Default/Fallback 1 = "Tausch nicht mit anderen")
-- Werden vom NetTrade-Tab gesetzt und hier (Sync, Regel-Loop, DC-Zuordnung) gelesen.
-- Definition VOR onSyncRequest, damit dieser sie als Upvalue sieht.
-- ============================================================
local function getOpenRuleId(pid)
    local v = tonumber(GetNPCBlackboard(pid, "$dn_saved_tr_open_rule"))
    if v == nil then return -1 end
    return v
end
-- nil wenn der Spieler keine ZU-Regel gewaehlt hat (→ Aufrufer faellt auf die
-- Stations-Default-Regel zurueck, wie bisher).
local function getClosedRuleId(pid)
    return tonumber(GetNPCBlackboard(pid, "$dn_saved_tr_closed_rule"))
end

-- ============================================================
-- Default-ZU-Handelsregel "Tausch nicht mit anderen" sicherstellen
-- ------------------------------------------------------------
-- Auf einem frischen Spielstand existiert evtl. nur "Keine Beschraenkung"
-- (ID -1). Die fuer den ZU-Zustand noetige Regel (NPC-Handel sperren, eigene
-- Schiffe erlauben) muss der Spieler sonst von Hand anlegen. Dieselbe FFI wie das
-- Vanilla-Menue (menu_playerinfo: C.CreateTradeRule) legt sie automatisch an.
-- Semantik exakt wie das gespeicherte Vanilla-"Tausch nicht mit anderen":
-- Whitelist = {"player"} → nur die eigene Fraktion darf handeln (NPCs gesperrt,
-- eigene Frachter weiterhin erlaubt). cdef defensiv per pcall (Struct/Funktionen
-- sind global vom Vanilla-Menue bereits deklariert).
-- ============================================================
pcall(function()
    ffi.cdef [[
        typedef struct { uint32_t numfactions; } TradeRuleCounts;
        typedef struct {
            uint32_t id;
            const char* name;
            uint32_t numfactions;
            const char** factions;
            bool iswhitelist;
        } TradeRuleInfo;
        TradeRuleID CreateTradeRule(TradeRuleInfo info);
        uint32_t GetNumAllTradeRules(void);
        uint32_t GetAllTradeRules(TradeRuleID* result, uint32_t resultlen);
        bool GetTradeRuleInfo(TradeRuleInfo* info, TradeRuleID id);
        TradeRuleCounts GetTradeRuleInfoCounts(TradeRuleID id);
    ]]
end)

local DN_CLOSED_RULE_NAME = "Tausch nicht mit anderen"

-- Alle existierenden Player-TradeRule-IDs.
local function listAllTradeRuleIds()
    local ids = {}
    pcall(function()
        local n = tonumber(C.GetNumAllTradeRules()) or 0
        if n > 0 then
            local buf = ffi.new("TradeRuleID[?]", n)
            n = tonumber(C.GetAllTradeRules(buf, n)) or 0
            for i = 0, n - 1 do ids[#ids + 1] = tonumber(buf[i]) end
        end
    end)
    return ids
end

-- Name einer TradeRule lesen (nil bei Fehler). Faction-Puffer muss laut
-- Vanilla-Pattern (menu_playerinfo Z.1312) vorab passend dimensioniert werden.
local function tradeRuleName(id)
    local name = nil
    pcall(function()
        local counts = C.GetTradeRuleInfoCounts(id)
        local nf  = tonumber(counts.numfactions) or 0
        local buf = ffi.new("TradeRuleInfo")
        buf.numfactions = nf
        buf.factions    = ffi.new("const char*[?]", (nf > 0) and nf or 1)
        if C.GetTradeRuleInfo(buf, id) and buf.name ~= nil then
            name = ffi.string(buf.name)
        end
    end)
    return name
end

-- Findet eine bereits vorhandene gleichnamige Regel oder legt sie an.
-- Rueckgabe: TradeRuleID (>0) oder 0 wenn nicht moeglich.
local function ensureClosedTradeRule()
    for _, id in ipairs(listAllTradeRuleIds()) do
        if id and id > 0 and tradeRuleName(id) == DN_CLOSED_RULE_NAME then
            return id
        end
    end
    local newid = 0
    pcall(function()
        local info = ffi.new("TradeRuleInfo")
        -- C-String-Puffer bleiben bis zum synchronen CreateTradeRule-Call im Scope.
        local nm  = ffi.new("char[?]", #DN_CLOSED_RULE_NAME + 1); ffi.copy(nm, DN_CLOSED_RULE_NAME)
        local pf  = ffi.new("char[?]", 7); ffi.copy(pf, "player")
        local fac = ffi.new("const char*[1]"); fac[0] = pf
        info.name        = nm
        info.iswhitelist = true     -- Whitelist: NUR gelistete Fraktionen erlaubt
        info.numfactions = 1
        info.factions    = fac      -- {"player"} → eigene Schiffe erlaubt, NPCs gesperrt
        newid = tonumber(C.CreateTradeRule(info)) or 0
    end)
    if newid and newid > 0 then
        log("[tr] Default-Handelsregel '" .. DN_CLOSED_RULE_NAME .. "' angelegt, ID=" .. tostring(newid))
    end
    return newid or 0
end

-- Session-Cache + lazy Persistenz. Liefert die ZU-Default-Regel-ID. Nur wenn der
-- Spieler KEINE ZU-Regel gewaehlt hat ($dn_saved_tr_closed_rule unset), wird die
-- Regel angelegt/gefunden und EINMALIG als Default persistiert (das NetTrade-Tab
-- zeigt sie dann an; der Spieler kann sie weiterhin frei aendern).
local ensuredClosedRuleId = nil
local function getEnsuredClosedRuleId(pid)
    local saved = getClosedRuleId(pid)
    if saved ~= nil then return saved end
    if ensuredClosedRuleId == nil then
        ensuredClosedRuleId = ensureClosedTradeRule()
    end
    if ensuredClosedRuleId and ensuredClosedRuleId > 0 then
        pcall(function() SetNPCBlackboard(pid, "$dn_saved_tr_closed_rule", ensuredClosedRuleId) end)
        return ensuredClosedRuleId
    end
    return nil
end

-- ZU-Regel-ID fuer eine konkrete Station/Regelseite aufloesen: bevorzugt die
-- konfigurierte Regel, sonst die aktuelle Stations-Default-Regel, sonst die
-- sicherzustellende Default-Regel ("Tausch nicht mit anderen", Fallback 1).
local function resolveClosedRuleId(pid, id64, ruletype)
    local cfg = getClosedRuleId(pid)
    if cfg ~= nil then return cfg end
    local rid = 0
    pcall(function() rid = tonumber(C.GetContainerTradeRuleID(id64, ruletype, "")) or 0 end)
    if rid == nil or rid == 0 then
        -- Kein konfigurierter Wert und keine Stations-Default-Regel gesetzt
        -- (frischer Spielstand) → Default-Regel sicherstellen/anlegen.
        local ensured = getEnsuredClosedRuleId(pid)
        rid = (ensured and ensured > 0) and ensured or 1
    end
    return rid
end

-- Setzt die Stations-Default-Handelsregel (ware="") eines DC auf die konfigurierte
-- ZU-Regel — fuer buy UND sell. Damit erbt JEDE nicht explizit geschaltete Ware
-- diese Regel als Default und ALLE DCs tragen einheitlich die gewuenschte ZU-Regel.
-- Nur bei Aenderung schalten (trStationApplied-Cache), um FFI-Spam zu vermeiden.
local function applyStationDefaultRule(pid, id64)
    if id64 == 0 then return end
    local sellRid = resolveClosedRuleId(pid, id64, "sell")
    local buyRid  = resolveClosedRuleId(pid, id64, "buy")
    local kSell = tostring(id64) .. "|sell"
    local kBuy  = tostring(id64) .. "|buy"
    if trStationApplied[kSell] ~= sellRid then
        if pcall(function() C.SetContainerTradeRule(id64, sellRid, "sell", "", true) end) then
            trStationApplied[kSell] = sellRid
            log(string.format("[tr] Stations-Default DC %s sell -> ruleID=%s",
                tostring(id64), tostring(sellRid)))
        end
    end
    if trStationApplied[kBuy] ~= buyRid then
        if pcall(function() C.SetContainerTradeRule(id64, buyRid, "buy", "", true) end) then
            trStationApplied[kBuy] = buyRid
            log(string.format("[tr] Stations-Default DC %s buy -> ruleID=%s",
                tostring(id64), tostring(buyRid)))
        end
    end
end

-- Event-Handler
-- MD-Pattern (analog zum Collector-Loop): Pro Target-DC ein eigenes Event.
-- Job-Inhalt: { $ref=refDC, $tgt=targetDC, $prio=0|1 }. Keine Listen-Übergabe
-- mehr — alle Werte sind atomare Component-Refs/Zahlen, die zuverlässig durch
-- die MD->Lua-Bridge gehen.
local function onSyncRequest(_, seq)
    local pid = getPlayerId()
    if pid == 0 then
        log("Player-ID = 0")
        return
    end

    local jobs = GetNPCBlackboard(pid, "$DN_SyncJobs")
    if type(jobs) ~= "table" then
        log("$DN_SyncJobs nicht vorhanden im Blackboard")
        return
    end

    -- seq kann number/string mit oder ohne $-Prefix sein
    local job = nil
    if seq ~= nil then
        job = jobs[seq] or jobs[tostring(seq)]
        if not job and type(seq) == "number" then
            job = jobs["$" .. seq]
        end
        if not job and type(seq) == "string" then
            local n = tonumber(seq)
            if n then job = jobs[n] end
        end
    end

    if type(job) ~= "table" then
        log("Job seq=" .. tostring(seq) .. " nicht gefunden")
        return
    end

    local refDC  = job["$ref"]  or job.ref
    local tgtDC  = job["$tgt"]  or job.tgt
    local prioFlag = job["$prio"] or job.prio or 0
    -- Optionale per-DC Festpreis-Tabelle (DC mit "Nur eigene Reichweite").
    local localPrices = job["$LocalPrices"] or job.LocalPrices

    -- Diesen Job aufräumen (andere Jobs unberührt lassen)
    jobs[seq] = nil
    if type(seq) == "number" then
        jobs["$" .. seq] = nil
        jobs[tostring(seq)] = nil
    end
    SetNPCBlackboard(pid, "$DN_SyncJobs", jobs)

    if not refDC or not tgtDC then
        log("Job #" .. tostring(seq) .. " unvollstaendig (ref=" .. tostring(refDC)
            .. " tgt=" .. tostring(tgtDC) .. ")")
        return
    end

    local refID64 = toID64(refDC)
    local tgtID64 = toID64(tgtDC)
    if refID64 == 0 or tgtID64 == 0 then
        log("Job #" .. tostring(seq) .. " ungueltige IDs (ref=" .. tostring(refID64)
            .. " tgt=" .. tostring(tgtID64) .. ")")
        return
    end

    -- Prio-Schwellwerte
    local prioMinPct = 0.20
    local prioMaxPct = 0.80
    local pmin = GetNPCBlackboard(pid, "$dn_prio_min_pct")
    local pmax = GetNPCBlackboard(pid, "$dn_prio_max_pct")
    if type(pmin) == "number" then prioMinPct = pmin end
    if type(pmax) == "number" then prioMaxPct = pmax end

    -- Sektor-Warenverbote (global umschaltbar): MD spiegelt das Flag ins
    -- Blackboard. syncDC ermittelt daraus pro DC die Polizei-Fraktion und
    -- unterdrueckt Kauf/Lager fuer dort illegale Waren.
    local respectBans = (tonumber(GetNPCBlackboard(pid, "$dn_respect_sector_bans")) == 1)

    local srcData = getSourceData(refID64)
    if not srcData then
        log("Job #" .. tostring(seq) .. ": Ref-DC " .. tostring(refID64) .. " nicht lesbar")
        return
    end

    -- Die vom NPC-Regel-Loop verwalteten Waren bestimmen — damit Sync deren
    -- Per-Ware-TradeRule NICHT fest setzt (der Loop ist alleiniger Besitzer).
    local mgSell, mgBuy = trManagedWareSets(pid)

    -- ZU-Regel (Stations-Default) dieser Ziel-DC für den Sell-Typ. Wird an syncDC
    -- durchgereicht, damit verwaiste per-Ware-Sell-Regeln nicht-verwalteter Waren
    -- (frühere sell_pct>0, nie zurückgesetzt) wieder auf ZU gesetzt werden.
    local closedSellId = resolveClosedRuleId(pid, tgtID64, "sell")

    -- Lokale Lager-Limit-Sperren DIESER Ziel-DC (NetTrade-Tab, Item: per-Ware-
    -- Override). Lua-eigene persistente Blackboard-Tabelle, keyed by Stations-ID
    -- mit "dc"-Prefix (numerische String-Keys wuerden von X4 beim Blackboard-
    -- Round-Trip in Integer-Keys gewandelt → Lesen mit tostring(id) liefert nil):
    --   $dn_saved_limit_locks = { ["dc"..stationId] = { [wareId] = true } }
    -- Fuer gesperrte Waren ueberspringt syncDC die Frachtraumzuweisung.
    local tgtLocks = nil
    do
        local allLocks = GetNPCBlackboard(pid, "$dn_saved_limit_locks")
        if type(allLocks) == "table" then
            tgtLocks = allLocks["dc" .. tostring(tgtID64)]
        end
    end

    local isPrioDC = (prioFlag == 1) or (prioFlag == true)
    log(string.format("Job #%s: %s -> %s%s (%d Quell-Waren)",
        tostring(seq), tostring(refID64), tostring(tgtID64),
        isPrioDC and " [PRIO]" or "", #srcData.wares))

    local r = syncDC(srcData, tgtID64, isPrioDC, prioMinPct, prioMaxPct, mgSell, mgBuy, tgtLocks, closedSellId, respectBans)
    log(string.format("Job #%s fertig: +%d Waren, %d Kauf-Limits, %d Frachtraum-Overrides",
        tostring(seq), r.added, r.buy, r.overrides or 0))

    -- Festpreise (Mod-managed prices) auf diese DC anwenden. Traegt der Job eine
    -- lokale Preis-Tabelle (DC mit "Nur eigene Reichweite"), wird ausschliesslich
    -- diese genutzt — sonst die netzweite $DN_ManagedPrices.
    applyManagedPrices(pid, tgtID64, localPrices)

    -- HINWEIS: KEIN erzwungenes Setzen der Stations-Default-Handelsregel mehr.
    -- Das Forcieren (Commit 016c541, SetContainerTradeRule auf den BUY-Default)
    -- bricht das Kaufangebot der DC fuer eigene Schiffe: find_buy_offer am Ziel
    -- liefert dann null (im Log dominant 'buyoffer=OK selloffer=NULL'), kein DC
    -- wird mehr beliefert. Die funktionierende Basis 8fb3576 setzt den Default
    -- NICHT — die vom Spieler gesetzte Regel ("Tausch nicht mit anderen") bleibt,
    -- und der TradeRule-Loop schaltet nur konfigurierte Waren oberhalb des
    -- Schwellwerts per Ware auf OFFEN. Das entspricht auch der gewuenschten Logik:
    -- der Mod aendert Handelsregeln NUR fuer konfigurierte Waren.
    -- applyStationDefaultRule(pid, tgtID64)  -- bewusst deaktiviert
end

-- ============================================================
-- DN.SetTradePolicy – setzt "Tausch nicht mit anderen" (bzw. die konfigurierte
-- ZU-Regel) auf eine DC-Station.
-- WICHTIG: SetContainerNPCTrade ist eine FFI-RESTRICTED-Funktion (Mods duerfen
-- sie nicht aufrufen: "Access to FFI function 'SetContainerNPCTrade' is
-- restricted!"). Statt dessen die NICHT-restricted SetContainerTradeRule nutzen
-- (so macht es auch das Vanilla-Map-Menue, menu.dropdownTradeRule): Stations-
-- Ebene (leerer ware-String "") fuer buy UND sell auf die ZU-Regel setzen.
-- ============================================================
local function onSetTradePolicy()
    local pid = getPlayerId()
    if pid == 0 then return end

    local station = GetNPCBlackboard(pid, "$dn_policy_station")
    SetNPCBlackboard(pid, "$dn_policy_station", nil)
    if not station then
        log("SetTradePolicy: kein station im Blackboard")
        return
    end

    local id64 = toID64(station)
    if id64 == 0 then
        log("SetTradePolicy: station ID = 0")
        return
    end

    local sellRule = resolveClosedRuleId(pid, id64, "sell")
    local buyRule  = resolveClosedRuleId(pid, id64, "buy")
    local ok, err = pcall(function()
        C.SetContainerTradeRule(id64, buyRule,  "buy",  "", true)
        C.SetContainerTradeRule(id64, sellRule, "sell", "", true)
    end)
    if ok then
        log(string.format("SetTradePolicy: ZU-Regel gesetzt fuer %s (buy=%d sell=%d)",
            tostring(id64), buyRule, sellRule))
    else
        log("SetTradePolicy: SetContainerTradeRule fehlgeschlagen – " .. tostring(err))
    end
end

-- ============================================================
-- DN.AutoConfigure – Smart-Defaults für eine (Ref-)DC.
--
-- Erwartet im Blackboard player.entity.$DN_AutoConfigRequest =
--   table[
--     $station = <stationref>,
--     $maxPct  = <float, default 0.15>,
--     $wares   = table[ <wareid> = table[$prod=N, $cons=N], ... ]
--   ]
--
-- Schritte pro Transport-Gruppe (solid/liquid/container):
--   1. Liste der Waren in dieser Gruppe sammeln (transport-Match)
--   2. Pro Ware Gewicht berechnen: 1 + prod*2 + max(0,prod-cons)*3
--   3. Gewichte zu Volumen-Anteilen normalisieren
--   4. Anteile bei maxPct cappen
--   5. Pro Ware Mengen-Allokation berechnen (Volumen / Ware-Volumen)
--   6. Buy/Sell aktivieren, Stock-Limit setzen, Buy-Limit auf Stock-Limit,
--      Sell-Limit auf 0 (Mod-managed externe Verteilung).
-- ============================================================
local function onAutoConfigure()
    log("onAutoConfigure: Start")
    local pid = getPlayerId()
    if pid == 0 then log("AutoConfig: pid=0") return end

    local req = GetNPCBlackboard(pid, "$DN_AutoConfigRequest")
    if type(req) ~= "table" then
        log("AutoConfig: kein Request im Blackboard")
        return
    end
    SetNPCBlackboard(pid, "$DN_AutoConfigRequest", nil)

    local station   = req.station   or req["$station"]
    local maxPct    = req.maxPct    or req["$maxPct"] or 0.15
    -- Mindest-Lagerziel pro Ware in m³ (~1 S-Frachter-Ladung). Greift nur, wenn
    -- die Transportgruppe noch Platz hat (gedeckelt auf den Per-Ware-Cap).
    local minVol    = req.minVol    or req["$minVol"] or 5000
    -- Bedarf-Reservefaktor: Waren mit eigenem Verbraucher bekommen das demandFactor-
    -- fache an reserviertem Lager ggue. gleich-produzierten Waren ohne Verbraucher.
    local demandFactor = req.demandFactor or req["$demandFactor"] or 2.0
    local wares     = req.wares     or req["$wares"]
    -- Mode: 0=nur Wirtschaft, 1=+Drohnen-Tag, 2=Alle Waren
    local mode      = req.mode      or req["$mode"]
    if type(mode) ~= "number" then
        -- Rückwärts-Kompat: alter $allWares-Flag (boolean)
        local legacy = req.allWares or req["$allWares"]
        if legacy == true then mode = 2 else mode = 1 end
    end
    if not station or type(wares) ~= "table" then
        log("AutoConfig: ungueltige Request-Struktur")
        return
    end

    local stID64 = toID64(station)
    if stID64 == 0 then log("AutoConfig: station ID = 0") return end

    -- Cargo-Kapazitäten der Ziel-Station (pro Transport-Typ, in m³)
    local caps = getCargoCapacities(stID64)
    -- Aktueller Bestand pro Ware (für die Untergrenze: Lagerziel >= Bestand).
    local stockMap = {}
    pcall(function()
        local c = GetComponentData(ConvertStringToLuaID(tostring(stID64)), "cargo")
        if type(c) == "table" then
            for w, n in pairs(c) do stockMap[w] = tonumber(n) or 0 end
        end
    end)
    local modeNames = {[0]="nur Wirtschaft", [1]="+Drohnen", [2]="alle Waren", [3]="+Drohnen+Bauteile"}
    log(string.format("AutoConfig: Station=%s maxPct=%.0f%% mode=%d (%s)",
                      tostring(stID64), maxPct * 100, mode, modeNames[mode] or "?"))

    -- ──────────────────────────────────────────────────────
    -- Ware-Set erweitern via C.GetWares (Tag-basiert).
    --
    -- Exklusions-Tags filtern Station-Module, Schiffsbau-Wares und Inventur-Items
    -- raus, die zwar tagged sind aber nicht im DC zu stocken sind:
    --   buildmodule  → Stationsmodul-Wares (module_arg_prod_*, etc.)
    --   ship         → Schiffshüllen-Wares
    --   inventory    → Inventur-Items (Spieler-Inventar)
    --   missiononly  → Wares die nur in Missionen vorkommen
    --   noplayerblueprint → Wares ohne Blueprint des Spielers
    --
    -- Default-Modus: nur 'drone'-Tag (Drohnen für Stationen).
    --   Bauteile + Forschungsmaterial kommen via MD-Buildtasks (siehe DN_Auto_Configure)
    --   automatisch in die Statistik wenn der Spieler aktive Bauten/Forschung hat.
    --
    -- Alle-Waren-Modus: kompletter Katalog ohne Module/Schiffe/Inventur.
    -- ──────────────────────────────────────────────────────
    local exclusion = "missiononly noplayerblueprint buildmodule ship inventory"

    local function addWaresFromTag(tag)
        local okNum, n = pcall(function()
            return C.GetNumWares(tag, false, "", exclusion)
        end)
        if not okNum or not n or n == 0 then return 0 end
        local buf = ffi.new("const char*[?]", n)
        local okGet, count = pcall(function()
            return C.GetWares(buf, n, tag, false, "", exclusion)
        end)
        if not okGet or not count then return 0 end
        local added = 0
        for i = 0, count - 1 do
            local w = ffi.string(buf[i])
            if w ~= "" and not wares[w] then
                wares[w] = { prod = 0, cons = 0 }
                added = added + 1
            end
        end
        return added
    end

    if mode == 2 then
        local n = addWaresFromTag("")  -- all wares, no tag restriction
        log("AutoConfig: +" .. n .. " Waren via 'alle Waren'-Modus")
    elseif mode == 3 then
        -- Economy + drones + build-supply components (superset of mode 1)
        local nd = addWaresFromTag("drone")
        local nb = addWaresFromTag("buildsupply")
        log("AutoConfig: +" .. nd .. " Drohnen + " .. nb .. " Bau-Komponenten")
    elseif mode == 1 then
        local nd = addWaresFromTag("drone")
        log("AutoConfig: +" .. nd .. " Drohnen-Waren (Bauteile/Forschung via MD-Buildtasks)")
    else
        log("AutoConfig: Nur Wirtschaft (keine Tag-Erweiterung)")
    end

    -- ──────────────────────────────────────────────────────
    -- Stale-Cleanup: existierende tradewares der Station holen und
    -- alle, die nicht im neuen Soll-Set sind, via RemoveTradeWare entfernen.
    -- Behebt den Fall, dass ein voriger "alle Waren"-Lauf Waren hinterließ,
    -- die jetzt nicht mehr gewünscht sind.
    -- ──────────────────────────────────────────────────────
    local nRemoved = 0
    do
        local luaID = ConvertStringToLuaID(tostring(stID64))
        local okCur, currentWares = pcall(function()
            return GetComponentData(luaID, "tradewares")
        end)
        if okCur and type(currentWares) == "table" then
            for _, w in ipairs(currentWares) do
                if type(w) == "string" and not wares[w] then
                    local okRm = pcall(function() C.RemoveTradeWare(stID64, w) end)
                    if okRm then nRemoved = nRemoved + 1 end
                end
            end
        end
    end
    if nRemoved > 0 then
        log("AutoConfig: " .. nRemoved .. " Stale-Waren entfernt (vorheriger Modus).")
    end

    -- ──────────────────────────────────────────────────────
    -- 1. Wares nach Transport-Typ gruppieren + Ware-Volumen lookup
    -- ──────────────────────────────────────────────────────
    local groups = {}  -- groups[transport] = { wareEntries... }
    local wareList = {}
    for wname, stats in pairs(wares) do
        if type(wname) == "string" then
            local transport, volume = "container", 1
            if type(GetWareData) == "function" then
                local ok, _, t, v = pcall(GetWareData, wname, "name", "transport", "volume")
                if ok then
                    transport = t or "container"
                    volume    = v or 1
                end
            end
            local prod = (stats and (stats.prod or stats["$prod"])) or 0
            local cons = (stats and (stats.cons or stats["$cons"])) or 0
            -- Gewicht skaliert mit der Produktion; Waren MIT eigenem Verbraucher
            -- bekommen demandFactor× soviel reserviertes Lager wie eine gleich-
            -- produzierte Ware OHNE Verbraucher (Default 2). Ersetzt den frueheren
            -- Surplus-Bonus, der das Gegenteil bewirkte.
            local entry = {
                ware      = wname,
                transport = transport,
                volume    = math.max(1, volume),
                prod      = prod,
                cons      = cons,
                weight    = (1 + prod * 2) * ((cons > 0) and demandFactor or 1),
            }
            groups[transport] = groups[transport] or {}
            table.insert(groups[transport], entry)
            wareList[#wareList + 1] = entry
        end
    end

    -- ──────────────────────────────────────────────────────
    -- 2. Pro Gruppe Allokation berechnen
    -- ──────────────────────────────────────────────────────
    local nApplied, nOvr = 0, 0
    local grouped = {}   -- Waren, die bereits per Gruppe ein Lagerziel bekamen
    for transport, list in pairs(groups) do
        local groupCap = caps[transport] or 0
        if groupCap > 0 and #list > 0 then
            -- Pro-Ware-Kapazitaetsanteil je Transport-Typ:
            --   Feststoff (oft 3-4 Waren): FEST 50% pro Ware
            --   Fluessigkeit (oft 2-3 Waren): FEST 60% pro Ware
            --   Container (viele Waren): gewichtete Verteilung, gedeckelt bei maxPct
            -- Begruendung: bei wenigen Waren wuerde ein kleiner maxPct (z.B. 20%)
            -- nie 100% Belegung zulassen. Feste, sich ueberlappende Anteile pro Ware
            -- erlauben, dass jede Ware genug Platz bekommt (X4 teilt physisch auf).
            if transport == "solid" or transport == "liquid" then
                local frac = (transport == "solid") and 0.5 or 0.6
                for _, e in ipairs(list) do
                    e.allocVol = groupCap * frac
                    e.capVol   = groupCap * frac   -- Per-Ware-Cap (= Min-Floor-Obergrenze)
                end
            else
                local sumW = 0
                for _, e in ipairs(list) do sumW = sumW + e.weight end
                if sumW <= 0 then sumW = 1 end
                local capVol = groupCap * maxPct  -- max Volumen pro Ware in m³

                -- 1. Pass: rohe Volumen-Anteile mit Cap
                local usedVol = 0
                for _, e in ipairs(list) do
                    local share = (e.weight / sumW) * groupCap
                    if share > capVol then share = capVol end
                    e.allocVol = share
                    e.capVol   = capVol   -- Per-Ware-Cap (= Min-Floor-Obergrenze)
                    usedVol = usedVol + share
                end

                -- 2. Pass: verbleibende Kapazität an noch-nicht-gecappte Waren verteilen
                local rest = groupCap - usedVol
                if rest > 0 then
                    local underCapped, underSumW = {}, 0
                    for _, e in ipairs(list) do
                        if e.allocVol < capVol then
                            underCapped[#underCapped + 1] = e
                            underSumW = underSumW + e.weight
                        end
                    end
                    if underSumW > 0 then
                        for _, e in ipairs(underCapped) do
                            local extra = (e.weight / underSumW) * rest
                            e.allocVol = math.min(capVol, e.allocVol + extra)
                        end
                    end
                end
            end

            -- 3. Anwenden: jeden FFI-Call EINZELN in pcall einkapseln. Die Lager-
            --    Allokation (Frachtraumzuweisung) wird jetzt per StockLimitOverride
            --    GESETZT (funktioniert im UI-Lua-Kontext). BuyLimit bleibt zusaetzlich
            --    fuer die dynamische bedarfsbasierte Verteilung.
            for _, e in ipairs(list) do
                -- Allokation pro Ware = Maximum aus vier Untergrenzen:
                --   1. Gewichts-Allokation (allocVol) — fuer jede Ware, die die
                --      Spieler-Wirtschaft als PRODUZENT *oder* VERBRAUCHER beruehrt.
                --      Ueberschuss-Produkte (prod>0, cons==0) sind das Haupt-Frachtgut
                --      des Netzwerks; frueher fielen sie auf stockFloor zurueck und
                --      blieben an der Fabrik liegen (Henne-Ei: Limit~Bestand -> kein
                --      Einsammeln -> Bestand waechst nicht -> Fabrik stoppt).
                --   2. Min-Floor (~1 S-Frachter-Ladung in m³), gedeckelt auf den
                --      Per-Ware-Cap der Gruppe -> greift nur "wenn Platz da ist".
                --   3. Aktueller Bestand + 2% (Ware steht sonst > 100%).
                --   4. Hard-Min 1.
                local stk        = stockMap[e.ware] or 0
                local stockFloor = math.ceil(stk * 1.02)
                local baseUnits  = 0
                if (e.cons or 0) > 0 or (e.prod or 0) > 0 then
                    baseUnits = math.floor(e.allocVol / e.volume)
                end
                local effMinVol  = math.min(minVol, e.capVol or 0)
                local minUnits   = math.floor(effMinVol / e.volume)
                local units = math.max(baseUnits, minUnits, stockFloor, 1)
                pcall(function() C.AddTradeWare(stID64, e.ware) end)
                local ok1 = pcall(function() C.SetContainerWareIsBuyable(stID64,  e.ware, true) end)
                local ok2 = pcall(function() C.SetContainerWareIsSellable(stID64, e.ware, true) end)
                local ok3 = pcall(function() C.SetContainerBuyLimitOverride(stID64,  e.ware, units) end)
                local ok4 = pcall(function() C.SetContainerSellLimitOverride(stID64, e.ware, 0) end)
                -- Frachtraumzuweisung explizit setzen (= Lagerziel pro Ware)
                if setStockOverride(stID64, e.ware, units) then nOvr = nOvr + 1 end
                grouped[e.ware] = true
                if ok1 and ok2 and ok3 and ok4 then
                    nApplied = nApplied + 1
                end
            end
            log(string.format("  Gruppe '%s': %d Waren, Kapazität %d m³ konfiguriert",
                              transport, #list, groupCap))
        end
    end

    -- Abschluss-Pass: jede Ware mit aktuellem Bestand, die NICHT in der Auto-Konfig
    -- gruppiert wurde (z.B. Mining-Output wie Eis/Nividium), bekommt mindestens
    -- ein Lagerziel = Bestand, damit nichts ueber 100% steht / "verloren" geht.
    local nFloor = 0
    for ware, stk in pairs(stockMap) do
        if stk > 0 and not grouped[ware] then
            if setStockOverride(stID64, ware, math.ceil(stk * 1.02)) then nFloor = nFloor + 1 end
        end
    end

    log(string.format("AutoConfig fertig: %d Waren angewendet, %d Frachtraum-Overrides, %d Bestands-Floors.",
                      nApplied, nOvr, nFloor))
end

-- ============================================================
-- DN.CalcDemand – berechnet "Time-to-empty"-basierten Bedarf einer Fabrik.
--
-- Pro Job (MD sendet 1 Event pro Spieler-Fabrik mit eindeutiger seq):
--   Eingabe (Blackboard player.entity.$DN_DemandJobs[seq]):
--     $factory     Spieler-Station mit Input-Bedarf
--     $wares       table[ware = cargo_count]  (Input-Waren + aktueller Bestand)
--     $buffer_sec  Sekunden Reichweite die als "Lager voll" gilt (Default 1800)
--
--   Berechnung pro Ware:
--     cons_per_h  = GetContainerWareConsumption(factory, ware)
--     tte_sec     = cargo_count / cons_per_h * 3600
--     fill_equiv  = clamp(tte_sec / buffer_sec, 0, 1)
--
--   Ausgabe (Blackboard, 4 PARALLELE SKALAR-Listen, 1 Zeile = 1 Bedarf):
--     $DN_DR_seq[i]   seq als String (MD re-assoziiert Fabrik via $DN_DemandFac['f'+seq])
--     $DN_DR_facid[i] Fabrik-ID64 als String (nur Diagnose/Logging)
--     $DN_DR_ware[i]  Ware-ID als String
--     $DN_DR_fe[i]    fill_equiv (Zahl, < 1.0)
--   HINWEIS: KEINE Component-Ref und KEINE verschachtelte Tabelle zurueckgeben
--   — Component-Refs ueberleben Lua->MD nicht, und String-Keys einer in einer
--   Liste verschachtelten Tabelle sind MD-seitig nicht lesbar. Nur Skalare.
-- ============================================================
local function onCalcDemand(_, seq)
    local pid = getPlayerId()
    if pid == 0 then return end

    local jobs = GetNPCBlackboard(pid, "$DN_DemandJobs")
    if type(jobs) ~= "table" then return end

    local job = nil
    if seq ~= nil then
        job = jobs[seq] or jobs[tostring(seq)]
        if not job and type(seq) == "number" then
            job = jobs["$" .. seq]
        end
        if not job and type(seq) == "string" then
            local n = tonumber(seq)
            if n then job = jobs[n] end
        end
    end
    if type(job) ~= "table" then
        log("[demand] Job seq=" .. tostring(seq) .. " nicht gefunden")
        return
    end

    local factory   = job["$factory"]   or job.factory
    local waresIn   = job["$wares"]     or job.wares
    local bufferSec = job["$buffer_sec"] or job.buffer_sec or 1800
    if type(bufferSec) ~= "number" or bufferSec <= 0 then bufferSec = 1800 end

    -- Job-Slot aufräumen (andere unberührt)
    jobs[seq] = nil
    if type(seq) == "number" then
        jobs["$" .. seq] = nil
        jobs[tostring(seq)] = nil
    end
    SetNPCBlackboard(pid, "$DN_DemandJobs", jobs)

    if not factory or type(waresIn) ~= "table" then
        log("[demand] Job #" .. tostring(seq) .. " unvollstaendig")
        return
    end

    local stID64 = toID64(factory)
    if stID64 == 0 then return end

    local outWares = {}
    local nMatched = 0
    local nFFIfail = 0
    local nNoCons  = 0
    local nFull    = 0
    for ware, cargoCount in pairs(waresIn) do
        if type(ware) == "string" then
            local cnt = tonumber(cargoCount) or 0
            local cons = 0
            local consSource = "none"
            local ffiOK = true
            -- WICHTIG: ignorestate=TRUE liefert die DESIGNED-Konsumrate,
            -- auch wenn die Fabrik gerade nicht produziert (z.B. weil ein
            -- Input fehlt). Sonst entsteht der Chicken-and-Egg-Effekt:
            -- Fabrik hat 0 Energiezellen → Produktion gestoppt → cons=0 →
            -- wir registrieren keinen Bedarf → keine Energiezellen werden
            -- prio-versorgt → Fabrik bleibt leer.
            --
            -- Fallback auf ignorestate=false nur falls ignorestate=true einen
            -- offensichtlich falschen Wert liefert (sehr selten, defensive).
            local okIS, vIS = pcall(function()
                return C.GetContainerWareConsumption(stID64, ware, true)
            end)
            if okIS and type(vIS) == "number" and vIS > 0 then
                cons = vIS
                consSource = "designed"
            else
                local okC, vC = pcall(function()
                    return C.GetContainerWareConsumption(stID64, ware, false)
                end)
                if okC and type(vC) == "number" then
                    if vC > 0 then
                        cons = vC
                        consSource = "current"
                    end
                else
                    ffiOK = false
                    nFFIfail = nFFIfail + 1
                end
            end
            if cons > 0 then
                -- cons ist pro Stunde → time_to_empty in Sekunden
                local tte_sec = (cnt / cons) * 3600.0
                local fill_equiv = tte_sec / bufferSec
                if fill_equiv < 0 then fill_equiv = 0 end
                if fill_equiv >= 1.0 then
                    nFull = nFull + 1
                    log(string.format(
                        "[demand]   %s cargo=%d cons=%.0f/h(%s) tte=%.0fs fe=%.2f -> voll-genug",
                        tostring(ware), cnt, cons, consSource, tte_sec, fill_equiv))
                else
                    outWares[ware] = fill_equiv
                    nMatched = nMatched + 1
                    log(string.format(
                        "[demand]   %s cargo=%d cons=%.0f/h(%s) tte=%.0fs fe=%.3f urg=%.3f",
                        tostring(ware), cnt, cons, consSource, tte_sec, fill_equiv, 1.0 - fill_equiv))
                end
            elseif ffiOK then
                nNoCons = nNoCons + 1
            end
        end
    end

    -- ============================================================
    -- AUSGABE als 4 PARALLELE SKALAR-LISTEN (1..n), NICHT als Liste
    -- von Tabellen.
    --
    -- GRUND (hart erkauft): Eine Lua-Tabelle, die in einer LISTE
    -- verschachtelt ist, exponiert ihre String-Keys NICHT an MD.
    -- D.h. MD konnte `$DN_DemandResults.{i}.$seq` nie lesen
    -- (`$dres.$seq?` war fuer alle Eintraege false -> alle 17
    -- Ergebnisse wurden verworfen). Skalare (Strings/Zahlen) in einer
    -- Liste ueberstehen den Lua->MD-Round-Trip dagegen verlaesslich
    -- (die .count-Konvertierung war ja bereits korrekt).
    --
    -- Jede ZEILE i ist genau EIN (Fabrik, Ware)-Bedarf:
    --   $DN_DR_seq[i]   seq als String  (MD: Fabrik via $DN_DemandFac['f'+seq])
    --   $DN_DR_facid[i] Fabrik-ID64 als String (nur Diagnose)
    --   $DN_DR_ware[i]  Ware-ID als String
    --   $DN_DR_fe[i]    fill_equiv (Zahl, < 1.0)
    -- MD gruppiert die Zeilen seq-weise zu $dn_factory_demand[factory][ware]=fe.
    -- ============================================================
    local L_seq  = GetNPCBlackboard(pid, "$DN_DR_seq")
    local L_fac  = GetNPCBlackboard(pid, "$DN_DR_facid")
    local L_ware = GetNPCBlackboard(pid, "$DN_DR_ware")
    local L_fe   = GetNPCBlackboard(pid, "$DN_DR_fe")
    if type(L_seq)  ~= "table" then L_seq  = {} end
    if type(L_fac)  ~= "table" then L_fac  = {} end
    if type(L_ware) ~= "table" then L_ware = {} end
    if type(L_fe)   ~= "table" then L_fe   = {} end

    -- seq als STRING im Format 'f'+ganzzahl: muss EXAKT dem MD-seitigen
    -- ('f' + $dseq) in $dn_demand_seq_list entsprechen (Propagate matcht per
    -- String-Vergleich). math.floor entfernt jede Float-Mehrdeutigkeit
    -- (2476 vs 2476.0), sodass "f2476" == "f2476".
    local seqNum = tonumber(seq)
    local seqStr
    if seqNum then
        seqStr = "f" .. tostring(math.floor(seqNum))
    else
        seqStr = "f" .. tostring(seq)
    end
    local facStr = tostring(stID64)
    local base = #L_seq
    local k = 0
    for ware, fe in pairs(outWares) do
        k = k + 1
        L_seq[base + k]  = seqStr
        L_fac[base + k]  = facStr
        L_ware[base + k] = ware
        L_fe[base + k]   = fe
    end
    SetNPCBlackboard(pid, "$DN_DR_seq",   L_seq)
    SetNPCBlackboard(pid, "$DN_DR_facid", L_fac)
    SetNPCBlackboard(pid, "$DN_DR_ware",  L_ware)
    SetNPCBlackboard(pid, "$DN_DR_fe",    L_fe)

    log(string.format(
        "[demand] Job #%s Fabrik=%s buffer=%ds -> %d Bedarf, %d voll, %d ohne Verbrauch, %d FFI-Fehler (%d Zeilen, gesamt %d)",
        tostring(seq), tostring(stID64), bufferSec, nMatched, nFull, nNoCons, nFFIfail, k, base + k))
end

-- ─────────────────────────────────────────────────────────────────────────────
-- NetTrade NPC-Regel-Loop (Option 1) – Handler
-- ─────────────────────────────────────────────────────────────────────────────
-- MD (DN_Do_TradeRules) schickt pro DC ein DN.TradeRules-Event (Job mit atomarem
-- DC-Ref). Geteilte Config liegt im Blackboard:
--   $DN_TR_SellPct.{ware} / $DN_TR_BuyPct.{ware} / $DN_TR_NetFill.{ware}
--                                  = PARALLELE SKALAR-Maps (ware → Zahl). Verschachtelte
--                                    Tabellen ueberleben die Bridge NICHT, Skalare schon.
--   $DN_TR_BufferM3                = Buffer in m³ (S/M/L → 2000/10000/30000)
--   $DN_TR_MinFill                 = globale Min-Füllung (0..1)
--
-- Pro (DC, Ware) wird die SOLL-Entscheidung berechnet:
--   SELL offen: net_fill ≥ sell_pct  UND  (stock − ausgehende Reservierungen)
--               ≥ sell_pct·Lagerziel + Buffer_units
--   BUY  offen: net_fill < buy_pct   UND  (stock + eingehende Reservierungen)
--               < buy_pct·Lagerziel            (KEIN Buffer)
-- Einmal-Orders sind NICHT Teil dieses Loops (nur eigene Surplus-Trader, Phase 0).
--
-- STUFE 2b: berechnet die SOLL-Entscheidung UND schaltet die Per-Ware-TradeRule
-- (SetContainerTradeRule) — OFFEN via "Keine Beschraenkung" (ID -1, value=true),
-- ZU via Stations-Default-Regel des DC (value=true). Nur bei Zustandswechsel.
-- ─────────────────────────────────────────────────────────────────────────────
local function onTradeRules(_, seq)
    local pid = getPlayerId()
    if pid == 0 then log("[tr] Player-ID = 0"); return end

    local jobs = GetNPCBlackboard(pid, "$DN_TR_Jobs")
    if type(jobs) ~= "table" then log("[tr] $DN_TR_Jobs fehlt"); return end

    local job = nil
    if seq ~= nil then
        job = jobs[seq] or jobs[tostring(seq)]
        if not job and type(seq) == "number" then job = jobs["$" .. seq] end
        if not job and type(seq) == "string" then local n = tonumber(seq); if n then job = jobs[n] end end
    end
    if type(job) ~= "table" then log("[tr] Job seq=" .. tostring(seq) .. " nicht gefunden"); return end

    -- Nur diesen Job-Slot aufräumen (andere Jobs unberührt lassen)
    jobs[seq] = nil
    if type(seq) == "number" then jobs["$" .. seq] = nil; jobs[tostring(seq)] = nil end
    SetNPCBlackboard(pid, "$DN_TR_Jobs", jobs)

    local tgtDC = job["$tgt"] or job.tgt
    local tgtID64 = toID64(tgtDC)
    if tgtID64 == 0 then log("[tr] Job seq=" .. tostring(seq) .. " ungueltige DC-ID"); return end

    local sellMap = GetNPCBlackboard(pid, "$DN_TR_SellPct")
    if type(sellMap) ~= "table" then log("[tr] $DN_TR_SellPct fehlt"); return end
    local buyMap  = GetNPCBlackboard(pid, "$DN_TR_BuyPct")
    local fillMap = GetNPCBlackboard(pid, "$DN_TR_NetFill")
    if type(buyMap)  ~= "table" then buyMap  = {} end
    if type(fillMap) ~= "table" then fillMap = {} end
    local bufferM3 = tonumber(GetNPCBlackboard(pid, "$DN_TR_BufferM3")) or 10000

    -- Parallel-Map-Lookup: Key kommt mal mit, mal ohne '$'-Prefix an (§29).
    local function mapGet(m, ware, wareid)
        return m[ware] or m["$" .. wareid] or m[wareid]
    end

    -- Cargo-Bestand der DC einmal lesen (wie loadSingleWare)
    local cargo = nil
    pcall(function()
        cargo = GetComponentData(ConvertStringToLuaID(tostring(tgtID64)), "cargo")
    end)
    if type(cargo) ~= "table" then cargo = {} end

    -- ── Regel-IDs fuer OFFEN/ZU (Vanilla-Semantik, aus menu_map.lua verifiziert) ──
    -- OFFEN  = "Keine Beschraenkung" (Aucune restriction) = Dropdown-ID -1, value=true.
    --          NPCs (alle Fraktionen) duerfen handeln.
    -- ZU     = Stations-Default-Regel des Ziel-DC (i.d.R. "Tausch nicht mit anderen"),
    --          EXPLIZIT per value=true gesetzt — eigene Schiffe handeln weiter, NPCs zu.
    -- GetContainerTradeRuleID(dc, type, "") liefert die STATIONS-Ebene (unabhaengig
    -- von Per-Ware-Overrides). 0 == "keine Beschraenkung" (waere offen) → auf 1
    -- ("Tausch nicht mit anderen") ausweichen, damit ZU wirklich schliesst.
    -- OFFEN/ZU-Regeln honorieren die im NetTrade-Tab konfigurierten Dropdowns:
    --   OFFEN = $dn_saved_tr_open_rule   (Default -1 = "Keine Beschraenkung")
    --   ZU    = $dn_saved_tr_closed_rule (sonst Stations-Default-Fallback, s.u.)
    local OPEN_RULE    = getOpenRuleId(pid)
    local closedSellId = resolveClosedRuleId(pid, tgtID64, "sell")
    local closedBuyId  = resolveClosedRuleId(pid, tgtID64, "buy")

    local nWould = 0
    local nFlip  = 0
    for ware, sp in pairs(sellMap) do
        local wareid  = tostring(ware):gsub("^%$", "")
        local sellPct = tonumber(sp) or 0
        local buyPct  = tonumber(mapGet(buyMap,  ware, wareid)) or 0
        local netFill = tonumber(mapGet(fillMap, ware, wareid)) or 0
        if sellPct > 0 or buyPct > 0 then
            local volume = 1
            if GetWareData then
                local _, _, v = GetWareData(wareid, "name", "transport", "volume")
                if v and v > 0 then volume = v end
            end
            local bufferUnits = math.floor(bufferM3 / volume)

            local stock = tonumber(cargo[wareid]) or 0
            -- Lagerziel (storage allocation) der DC. GetContainerStockLimit liefert
            -- fuer DCs 0 — das bewaehrte GetWareProductionLimit (so auch in syncDC)
            -- gibt das echte Ware-Lagerziel. Ohne korrektes Ziel waere sowohl der
            -- Sell-Floor (sell_pct*ziel) als auch die GANZE Buy-Gate (buy_pct*ziel) tot.
            local target = 0
            if type(GetWareProductionLimit) == "function" then
                pcall(function() target = GetWareProductionLimit(tgtID64, wareid) or 0 end)
            end
            if target == 0 then
                pcall(function() target = C.GetContainerStockLimit(tgtID64, wareid) or 0 end)
            end

            -- Reservierungen geplanter Transfers. HINWEIS: GetWareReservationsForWare
            -- ignoriert den buy-Bool und liefert IMMER die Gesamt-Reservierung (in-game
            -- verifiziert: out==in in allen Zeilen). Wir lesen daher EINEN Wert und
            -- nutzen ihn konservativ: vom Sell-Bestand abziehen, zum Buy-Bestand addieren.
            local res = 0
            pcall(function() res = tonumber(C.GetWareReservationsForWare(tgtID64, wareid, false)) or 0 end)

            -- SELL: Netzwerk muss verkaufen wollen UND lokaler Bestand (abzgl.
            -- Reservierungen) muss Schwelle + Buffer erreichen.
            local sellOpen = false
            if sellPct > 0 and netFill >= sellPct then
                local sellThreshUnits = sellPct * target
                if (stock - res) >= (sellThreshUnits + bufferUnits) then sellOpen = true end
            end
            -- BUY: Netzwerk unter Schwelle UND lokaler Bestand (zzgl.
            -- Reservierungen) noch unter Ziel. KEIN Buffer.
            local buyOpen = false
            if buyPct > 0 and netFill < buyPct then
                if (stock + res) < (buyPct * target) then buyOpen = true end
            end

            nWould = nWould + 1
            log(string.format(
                "[tr] DC %s %s: stock=%d tgt=%d res=%d netfill=%.2f sell_pct=%.2f buy_pct=%.2f buf=%dE -> SELL_NPC=%s BUY_NPC=%s",
                tostring(tgtID64), tostring(wareid), stock, target, res,
                netFill, sellPct, buyPct, bufferUnits,
                sellOpen and "OFFEN" or "zu", buyOpen and "OFFEN" or "zu"))

            -- ── Regel schalten (Stufe 2b) ──
            -- OFFEN  = OPEN_RULE (-1, "Keine Beschraenkung"), value=true → NPCs erlaubt.
            -- ZU     = closedSellId/closedBuyId (Stations-Default des DC), value=true —
            --          eigene Schiffe handeln weiter, NPCs geblockt. Nur bei Zustands-
            --          wechsel schalten (Modul-Cache), um FFI-Spam zu vermeiden.
            local key = tostring(tgtID64) .. "|" .. wareid
            if sellPct > 0 then
                -- Soll-Regel-ID statt nur OFFEN/ZU cachen: aendert sich die
                -- konfigurierte ZU-Regel (Dropdown), weicht der Cache ab → neu setzen.
                local rid = sellOpen and OPEN_RULE or closedSellId
                if trSellApplied[key] ~= rid then
                    if pcall(function() C.SetContainerTradeRule(tgtID64, rid, "sell", wareid, true) end) then
                        trSellApplied[key] = rid
                        nFlip = nFlip + 1
                        log(string.format("[tr] FLIP DC %s %s sell -> %s (ruleID=%s)",
                            tostring(tgtID64), tostring(wareid),
                            sellOpen and "OFFEN" or "ZU", tostring(rid)))
                    end
                end
            end
            if buyPct > 0 then
                local rid = buyOpen and OPEN_RULE or closedBuyId
                if trBuyApplied[key] ~= rid then
                    if pcall(function() C.SetContainerTradeRule(tgtID64, rid, "buy", wareid, true) end) then
                        trBuyApplied[key] = rid
                        nFlip = nFlip + 1
                        log(string.format("[tr] FLIP DC %s %s buy -> %s (ruleID=%s)",
                            tostring(tgtID64), tostring(wareid),
                            buyOpen and "OFFEN" or "ZU", tostring(rid)))
                    end
                end
            end
        end
    end
    log(string.format("[tr] DC %s: %d Ware(n) ausgewertet, %d Regel-Schaltung(en).",
        tostring(tgtID64), nWould, nFlip))
end

RegisterEvent("DN.Sync", onSyncRequest)
RegisterEvent("DN.SetTradePolicy", onSetTradePolicy)
RegisterEvent("DN.AutoConfigure",  onAutoConfigure)
RegisterEvent("DN.CalcDemand",     onCalcDemand)
RegisterEvent("DN.TradeRules",     onTradeRules)
log("dn_sync.lua geladen.")
