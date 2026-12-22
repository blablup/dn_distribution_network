-- ============================================================
-- Distribution Network – dn_nettrade_tab.lua
--
-- Fuegt der Stations-Info-Seite einen eigenen Tab "Netzwerk-Handel"
-- hinzu, der NUR bei DC-Stationen sichtbar ist. Inhalt: Pro Ware des
-- DC-Netzwerks eine Zeile mit:
--   - Ware-Name + aggregierter Netzwerk-Bestand X/Y (%)
--   - Slider "Verkauf ab Netzwerk-Fuellung %" (sell_pct)
--   - Slider "Einkauf bis Netzwerk-Fuellung %" (buy_pct)
--   - Slider "Einmal verkaufen (Einheiten)"  (sell_once_units)
--   - Slider "Einmal kaufen (Einheiten)"     (buy_once_units)
--
-- Datenfluss:
--   MD owns: global.$dn_network_trade, mirrored to player.entity.$dn_saved_network_trade
--   Lua reads via GetNPCBlackboard(playerId, "$dn_saved_network_trade")
--   Slider-Aenderung → Lua schreibt $DN_NT_UpdateRequest auf Blackboard
--                    → Lua signalisiert UI-Event "DN" / "NetTradeUpdate"
--                    → MD-Cue DN_NT_Apply_Update liest Blackboard, updated global
--                    → MD speichert auf player.entity.$dn_saved_network_trade
--
-- Pattern: kuertee UI Extensions, info_sub_menu_* Callbacks
-- (Vorbild: station_storage_allocation.lua).
--
-- ABHAENGIGKEIT: ego_detailmonitor, kuerteeUIExtensionsAndHUD, sn_mod_support_apis
-- Hinweis: dn_sync.lua wird VOR dieser Datei geladen (ui.xml-Reihenfolge)
--          und deklariert ffi-Symbole. Kein eigenes ffi.cdef noetig.
-- ============================================================

local ffi = require("ffi")
local C   = ffi.C

local DN_NT_CATEGORY = "dn_network_trade"
local DN_NT_PAGE     = 55701           -- selbe Text-Page wie restliche DN-Strings
local DN_NT_MOD_ID   = "dn_nettrade_tab"

-- Kategorie-ID des station_storage_allocation-Tabs (SSA). Wird AUSSCHLIESSLICH
-- dazu benutzt, unseren EIGENEN Tab in config.infoCategories direkt HINTER dem
-- SSA-Tab einzusortieren (siehe init()). Es wird KEIN Button in den SSA-Tab
-- injiziert (das war ein frueherer Ansatz; jetzt ist es ein eigener Tab).
-- Hinweis: X4 hat ein hartes 13-Spalten-Limit im Tab-Strip → init() fuegt den
-- Tab nur ein, wenn noch Platz ist (sonst kein Crash, Tab bleibt unsichtbar).
local SSA_CATEGORY   = "chem_station_storage_alloc"

local menu   = nil
local config = nil

local dnnt = {
    playerId       = nil,
    cache          = nil,     -- aggregierte Ware-Daten pro Render
    lastStation    = nil,     -- detect Station-Wechsel → cache invalidate
    drafts         = {},      -- {ware = {sell_pct=N, buy_pct=N, sell_once=N, buy_once=N}}
    draftTimes     = {},      -- {ware = real time of the last edit}
    onlyConfigured = false,   -- Filter Toggle State
    aggregateAll   = false,   -- Belegung über ALLE DCs aggregiert anzeigen (nur DC)
    expanded       = {},      -- Set: { [wareId] = true } aufgeklappte Waren (mehrere moeglich)
    autoConfigDraft = nil,    -- optimistischer Anzeige-Wert der Auto-Konfig-Checkbox
                              -- (MD verarbeitet das Toggle-Event erst im naechsten
                              --  Frame; ohne Draft springt die Checkbox zurueck)
}

-- ── Logging ───────────────────────────────────────────────────────────────────
local function log(msg)
    if type(DebugError) == "function" then
        DebugError("[DN][nt] " .. tostring(msg))
    end
end

-- ── ID-Konversion (analog dn_sync.lua) ──────────────────────────────────────
local function toID64(value)
    if value == nil then return 0 end
    local t = type(value)
    if t == "number"  then return value end
    if t == "cdata"   then return tonumber(value) or ConvertStringTo64Bit(tostring(value)) end
    if t == "userdata" or t == "string" then
        local s   = tostring(value)
        local num = s:match("ID:%s*(%d+)")
        if num then return tonumber(num) end
        return ConvertStringTo64Bit(s)
    end
    return 0
end

-- ── DC-Station-Erkennung (zwei Pfade) ────────────────────────────────────────
-- Primary: tradenpc.$dn_is_dc Blackboard-Flag (wird in DN_Add_DC/DN_Init gesetzt)
-- Fallback: object-ID gegen player.entity.$dn_saved_dcs Liste pruefen
--           (greift falls die Flag-Persistierung in einem Edge-Case versagt)
local function isDCStation(object)
    if not object or object == 0 then return false end

    -- Pfad 1: Manager-Flag
    local ok1, manager = pcall(function()
        return GetComponentData(object, "tradenpc")
    end)
    if ok1 and manager then
        local mgr64 = ConvertIDTo64Bit(manager)
        if mgr64 and mgr64 ~= 0 then
            local flag = GetNPCBlackboard(mgr64, "$dn_is_dc")
            if flag == true or flag == 1 then
                log("isDCStation: TRUE via manager-flag for " .. tostring(object))
                return true
            end
        end
    end

    -- Pfad 2: DC-Liste pruefen
    if dnnt.playerId then
        local saved = GetNPCBlackboard(dnnt.playerId, "$dn_saved_dcs")
        if type(saved) == "table" then
            local objID = toID64(object)
            for i = 1, #saved do
                if toID64(saved[i]) == objID then
                    log("isDCStation: TRUE via saved_dcs list for " .. tostring(object))
                    return true
                end
            end
        end
    end

    log("isDCStation: FALSE for " .. tostring(object))
    return false
end

-- ── Ref-DC-Erkennung ─────────────────────────────────────────────────────────
-- MD setzt auf dem Manager der Referenz-DC das Flag $dn_is_ref (analog $dn_is_dc).
-- Nur auf der Ref-DC darf das Belegungs-Limit editiert werden (alle anderen DCs
-- bekommen ihre Limits per Sync von der Ref-DC; lokale Aenderungen wuerden
-- ueberschrieben).
local function isRefDC(object)
    if not object or object == 0 then return false end
    -- Pfad 1: Manager-Flag $dn_is_ref
    local ok, manager = pcall(function() return GetComponentData(object, "tradenpc") end)
    if ok and manager then
        local mgr64 = ConvertIDTo64Bit(manager)
        if mgr64 and mgr64 ~= 0 then
            local flag = GetNPCBlackboard(mgr64, "$dn_is_ref")
            if flag == true or flag == 1 then return true end
        end
    end
    -- Pfad 2: Vergleich mit gespeicherter Ref-DC (player.entity.$dn_saved_ref_dc)
    if dnnt.playerId then
        local ref = GetNPCBlackboard(dnnt.playerId, "$dn_saved_ref_dc")
        if ref ~= nil then
            local refID = toID64(ref)
            if refID ~= 0 and refID == toID64(object) then return true end
        end
    end
    return false
end

-- ── Prio-DC detection ─────────────────────────────────────────────────────────
-- Prio status lives only in the player.entity list $dn_saved_prio_dcs.
local function isPrioDC(object)
    if not object or object == 0 or not dnnt.playerId then return false end
    local saved = GetNPCBlackboard(dnnt.playerId, "$dn_saved_prio_dcs")
    if type(saved) ~= "table" then return false end
    local objID = toID64(object)
    for i = 1, #saved do
        if toID64(saved[i]) == objID then return true end
    end
    return false
end

-- ── Auto-Konfiguration: laeuft sie im Sync-Loop? ─────────────────────────────
-- MD persistiert den Schalter auf player.entity.$dn_saved_autoconfig_in_loop
-- (0/1). Fehlt der Wert (nie umgeschaltet) → false (Default).
local function isAutoConfigEnabled()
    if not dnnt.playerId then return false end
    local v = GetNPCBlackboard(dnnt.playerId, "$dn_saved_autoconfig_in_loop")
    return (tonumber(v) or 0) > 0
end

-- ── Generisches UI-Event an MD senden (ohne Payload) ─────────────────────────
-- Nutzt dieselbe Bruecke wie sendUpdate(): AddUITriggeredEvent("DN", control)
-- → MD-Cue mit passendem event_ui_triggered reagiert.
local function signalUIEvent(control)
    if type(AddUITriggeredEvent) == "function" then
        AddUITriggeredEvent("DN", control)
    end
    log("signalUIEvent control=" .. tostring(control))
end

-- ── DC-Liste aus Blackboard ──────────────────────────────────────────────────
local function getDCList()
    if not dnnt.playerId then return {} end
    local saved = GetNPCBlackboard(dnnt.playerId, "$dn_saved_dcs")
    if type(saved) ~= "table" then return {} end
    local result = {}
    for i = 1, #saved do
        local id = toID64(saved[i])
        if id and id ~= 0 then result[#result + 1] = id end
    end
    return result
end

-- ── Netzwerk-Trade-Konfiguration lesen ───────────────────────────────────────
-- Schluesselformat: ware-ID-String (Lua-Side). MD speichert nested per Ware.
local function getNetworkTradeConfig()
    if not dnnt.playerId then return {} end
    local cfg = GetNPCBlackboard(dnnt.playerId, "$dn_saved_network_trade")
    if type(cfg) ~= "table" then return {} end
    return cfg
end

-- Pro Ware: { sell_pct, buy_pct, sell_once, buy_once }
local function getWareConfig(cfg, wareId)
    local entry = cfg[wareId]
    if type(entry) ~= "table" then return { sell_pct=0, buy_pct=0, sell_once=0, buy_once=0 } end
    local sp = entry["$sell_pct"]         or entry.sell_pct         or 0
    local bp = entry["$buy_pct"]          or entry.buy_pct          or 0
    local so = entry["$sell_once_units"]  or entry.sell_once_units  or 0
    local bo = entry["$buy_once_units"]   or entry.buy_once_units   or 0
    return {
        sell_pct  = tonumber(sp) or 0,
        buy_pct   = tonumber(bp) or 0,
        sell_once = tonumber(so) or 0,
        buy_once  = tonumber(bo) or 0,
    }
end

local function hasConfig(wareConf)
    return (wareConf.sell_pct  or 0) > 0
        or (wareConf.buy_pct   or 0) > 0
        or (wareConf.sell_once or 0) > 0
        or (wareConf.buy_once  or 0) > 0
end

-- ── Per-Station Ware-Daten (SSA-Stil, ein DC) ────────────────────────────────
-- Belegung + Storage-Limit pro Ware der aktuell geoeffneten DC. Modell wie
-- station_storage_allocation collectWareData, aber ohne Cache-Tiers/Gruppen.
-- Liefert sortierte Liste mit:
--   id, name, icon, transport, volume, stock, limit, isAuto,
--   stockM3, limitM3, typeCap, stockPct (stock/limit), allocPct (limit/typeCap)
local function collectStationWares(station64)
    -- Transport-Typen: Kapazitaet + belegter Platz (m³) + lokalisierter Name.
    local typeCap  = {}
    local typeInfo = {}   -- [transport] = { name, capacity, spaceUsed }
    local n = tonumber(C.GetNumCargoTransportTypes(station64, true)) or 0
    if n > 0 then
        local buf = ffi.new("StorageInfo[?]", n)
        n = tonumber(C.GetCargoTransportTypes(buf, n, station64, true, false)) or 0
        for i = 0, n - 1 do
            local tr  = ffi.string(buf[i].transport)
            local cap = tonumber(buf[i].capacity) or 0
            typeCap[tr]  = cap
            typeInfo[tr] = {
                name      = ffi.string(buf[i].name),
                capacity  = cap,
                spaceUsed = tonumber(buf[i].spaceused) or 0,
            }
        end
    end

    local luaID = ConvertStringToLuaID(tostring(station64))
    local products, tradewares, cargo
    local ok = pcall(function()
        products, tradewares, cargo = GetComponentData(luaID, "products", "tradewares", "cargo")
    end)
    if not ok then return {} end
    if type(products)   ~= "table" then products   = {} end
    if type(tradewares) ~= "table" then tradewares = {} end
    if type(cargo)      ~= "table" then cargo      = {} end

    local wareSet = {}
    for _, w in ipairs(products)   do wareSet[w] = true end
    for _, w in ipairs(tradewares) do wareSet[w] = true end
    for w in pairs(cargo)          do wareSet[w] = true end

    local arr = {}
    for ware in pairs(wareSet) do
        if type(ware) == "string" then
            local name, transport, volume, icon =
                GetWareData(ware, "name", "transport", "volume", "icon")
            volume    = volume or 1
            if volume <= 0 then volume = 1 end
            transport = transport or "container"
            local stock = tonumber(cargo[ware]) or 0
            -- WICHTIG: das effektive (auch automatisch zugewiesene) Lager-Limit
            -- liefert GetWareProductionLimit (global, wie SSA) – NICHT
            -- GetContainerStockLimit (das liefert oft 0 ⇒ Bar/Slider zeigte 0).
            local limit = 0
            if type(GetWareProductionLimit) == "function" then
                pcall(function() limit = tonumber(GetWareProductionLimit(station64, ware)) or 0 end)
            else
                pcall(function() limit = tonumber(C.GetContainerStockLimit(station64, ware)) or 0 end)
            end
            -- isAuto: kein manuelles Override gesetzt. SSA nutzt die GLOBALE
            -- Funktion HasContainerStockLimitOverride (die C.-FFI-Variante lieferte
            -- bei uns immer false ⇒ Auto-Haken war faelschlich immer gesetzt).
            local isAuto = true
            if type(HasContainerStockLimitOverride) == "function" then
                pcall(function() isAuto = not HasContainerStockLimitOverride(station64, ware) end)
            else
                pcall(function() isAuto = not C.HasContainerStockLimitOverride(station64, ware) end)
            end
            local cap     = typeCap[transport] or 0
            local stockM3 = stock * volume
            local limitM3 = limit * volume
            arr[#arr + 1] = {
                id        = ware,
                name      = name or ware,
                icon      = (icon and icon ~= "") and icon or "solid",
                transport = transport,
                volume    = volume,
                stock     = stock,
                limit     = limit,
                isAuto    = isAuto,
                stockM3   = stockM3,
                limitM3   = limitM3,
                typeCap   = cap,
                -- %Belegung der eingestellten Kapazitaet (Stk/Limit, NICHT gedeckelt,
                -- darf >100% sein wenn ueberfuellt – z.B. Eis 6125/5000 = 122,5%)
                stockPct  = (limit > 0) and (stock / limit * 100) or 0,
                -- %Kapazitaet: zugewiesenes Limit (m³) / Typ-Kapazitaet (m³)
                allocPct  = (cap > 0 and limitM3 > 0) and (limitM3 / cap * 100) or 0,
            }
        end
    end
    table.sort(arr, function(a, b) return (a.name or "") < (b.name or "") end)
    return arr, typeInfo
end

-- ── Aggregierte Ware-Daten über ALLE registrierten DCs ───────────────────────
-- Summiert Bestand/Limit/m³ je Ware und Kapazitaet/belegt je Transport-Typ über
-- alle DCs. Liefert dieselbe Struktur wie collectStationWares, damit dieselbe
-- Render-Logik genutzt werden kann (read-only Übersicht).
local function collectAggregateWares()
    local wareMap = {}   -- [id]        = aggregierter Ware-Record
    local typeAgg = {}   -- [transport] = { name, capacity, spaceUsed }
    for _, dc in ipairs(getDCList()) do
        local arr, ti = collectStationWares(dc)
        if type(ti) == "table" then
            for tr, info in pairs(ti) do
                if not typeAgg[tr] then typeAgg[tr] = { name = info.name, capacity = 0, spaceUsed = 0 } end
                typeAgg[tr].capacity  = typeAgg[tr].capacity  + (info.capacity  or 0)
                typeAgg[tr].spaceUsed = typeAgg[tr].spaceUsed + (info.spaceUsed or 0)
            end
        end
        for _, w in ipairs(arr or {}) do
            local agg = wareMap[w.id]
            if not agg then
                agg = { id = w.id, name = w.name, icon = w.icon, transport = w.transport,
                        volume = w.volume, stock = 0, limit = 0, isAuto = true,
                        stockM3 = 0, limitM3 = 0, typeCap = 0 }
                wareMap[w.id] = agg
            end
            agg.stock   = agg.stock   + w.stock
            agg.limit   = agg.limit   + w.limit
            agg.stockM3 = agg.stockM3 + w.stockM3
            agg.limitM3 = agg.limitM3 + w.limitM3
            if not w.isAuto then agg.isAuto = false end   -- mind. 1 manuell → nicht "auto"
        end
    end
    local arr = {}
    for _, agg in pairs(wareMap) do
        local cap = (typeAgg[agg.transport] and typeAgg[agg.transport].capacity) or 0
        agg.typeCap  = cap
        agg.stockPct = (agg.limit > 0) and (agg.stock / agg.limit * 100) or 0
        agg.allocPct = (cap > 0 and agg.limitM3 > 0) and (agg.limitM3 / cap * 100) or 0
        arr[#arr + 1] = agg
    end
    table.sort(arr, function(a, b) return (a.name or "") < (b.name or "") end)
    return arr, typeAgg
end

-- ── Slider-Wert nach MD senden via UI-triggered Event ────────────────────────
-- Drafts only bridge the time until MD has stored the value (seconds, real time).
local DRAFT_LIFETIME = 2
local function realTime() return (GetCurRealTime and GetCurRealTime()) or 0 end

local function sendUpdate(wareId, kind, value)
    -- Draft wird vom Aufrufer gesetzt (Unit/Key-konsistent mit getWareConfig).
    if not dnnt.drafts[wareId] then dnnt.drafts[wareId] = {} end
    dnnt.draftTimes[wareId] = realTime()

    -- Update fuer MD vorbereiten.
    -- WICHTIG: Die Lua→MD-Blackboard-Bruecke setzt verschachtelte Tabellen-Keys
    -- OHNE $-Prefix (MD ergaenzt das $ beim Lesen via $req.$ware). Frueher wurde
    -- ["$ware"] gesetzt → MD suchte $$ware → null ("Unbekannte Update-Kind: null").
    -- Defensiv beide Formen schreiben, damit es unabhaengig von der Bruecke passt.
    if dnnt.playerId then
        SetNPCBlackboard(dnnt.playerId, "$DN_NT_UpdateRequest", {
            ware  = wareId, kind  = kind, value = value,
            ["$ware"] = wareId, ["$kind"] = kind, ["$value"] = value,
        })
    end
    -- UI-Event triggern → MD-Cue DN_NT_Apply_Update reagiert
    if type(AddUITriggeredEvent) == "function" then
        AddUITriggeredEvent("DN", "NetTradeUpdate")
    end
    log(string.format("sendUpdate ware=%s kind=%s value=%s", tostring(wareId), tostring(kind), tostring(value)))
end

-- ── Storage-Limit-Override setzen/loeschen ───────────────────────────────────
-- SSA nutzt die GLOBALEN Funktionen (die reinen C.-FFI-Varianten lieferten bei
-- uns inkonsistente Ergebnisse, z.B. HasContainerStockLimitOverride==false).
local function setStockOverride(station64, ware, amount)
    if type(SetContainerStockLimitOverride) == "function" then
        pcall(function() SetContainerStockLimitOverride(station64, ware, math.floor(amount)) end)
    else
        pcall(function() C.SetContainerStockLimitOverride(station64, ware, math.floor(amount)) end)
    end
end
local function clearStockOverride(station64, ware)
    if type(ClearContainerStockLimitOverride) == "function" then
        pcall(function() ClearContainerStockLimitOverride(station64, ware) end)
    else
        pcall(function() C.ClearContainerStockLimitOverride(station64, ware) end)
    end
end

-- ── Lokale Lager-Limit-Sperre (per Ware + DC) ────────────────────────────────
-- Persistente, Lua-eigene Blackboard-Tabelle auf der Player-Entity:
--   $dn_saved_limit_locks = { [stationKey] = { [wareId] = true } }
-- Gesetzt im NetTrade-Tab (nur Nicht-Ref-DCs), gelesen im Sync (dn_sync.lua):
-- gesperrte Waren behalten ihr lokales Lager-Limit (Sync ueberschreibt nicht).
-- WICHTIG: Der Stations-Key MUSS nicht-numerisch sein ("dc"-Prefix). X4 wandelt
-- numerisch aussehende String-Keys ("71637") beim Blackboard-Round-Trip in echte
-- Integer-Keys um → das Zurueck-Lesen mit tostring(id) liefert dann nil und die
-- Sperre "klappte" nie zurueck. Mit Prefix bleibt es ein String-Key.
-- Component ids change on every load, so the key uses the idcode. Must match
-- stationKey() in dn_sync.lua.
local function lockStationKey(station64)
    local ok, code = pcall(GetComponentData, ConvertStringToLuaID(tostring(station64)), "idcode")
    if not ok or not code or code == "" then return "dc" .. tostring(station64) end
    return "dc" .. tostring(code):gsub("%W", "")
end
-- Wert-Konvention: 1 = gesperrt (NICHT boolean true — X4-Blackboard speichert
-- booleans nicht zuverlaessig zurueck; der Rest des Mods nutzt ueberall 0/1).
local function lockTruthy(v) return v ~= nil and v ~= 0 and v ~= false end
local function isLimitLocked(station64, ware)
    if not dnnt.playerId then return false end
    local locks = GetNPCBlackboard(dnnt.playerId, "$dn_saved_limit_locks")
    if type(locks) ~= "table" then return false end
    local s = locks[lockStationKey(station64)]
    if type(s) ~= "table" then return false end
    return lockTruthy(s[ware]) or lockTruthy(s["$" .. ware])
end
local function setLimitLocked(station64, ware, locked)
    if not dnnt.playerId then return end
    local locks = GetNPCBlackboard(dnnt.playerId, "$dn_saved_limit_locks")
    if type(locks) ~= "table" then locks = {} end
    local key = lockStationKey(station64)
    if locked then
        if type(locks[key]) ~= "table" then locks[key] = {} end
        locks[key][ware] = 1
    elseif type(locks[key]) == "table" then
        locks[key][ware] = nil
        if next(locks[key]) == nil then locks[key] = nil end   -- leeren Eintrag aufraeumen
    end
    SetNPCBlackboard(dnnt.playerId, "$dn_saved_limit_locks", locks)
    -- Diagnose: sofort zurueck-lesen, um Round-Trip-Verhalten zu verifizieren.
    local rb = GetNPCBlackboard(dnnt.playerId, "$dn_saved_limit_locks")
    local rbType = type(rb)
    local rbStation = (rbType == "table") and type(rb[key]) or "n/a"
    local rbVal = (rbType == "table" and type(rb[key]) == "table") and tostring(rb[key][ware]) or "n/a"
    log(string.format("setLimitLocked station=%s ware=%s locked=%s | readback: locks=%s station[%s]=%s ware=%s",
        tostring(station64), tostring(ware), tostring(locked),
        rbType, key, tostring(rbStation), rbVal))
end

-- ── UI-Konstanten ─────────────────────────────────────────────────────────────
-- config wird in init() via menu.uix_getConfig() gesetzt und enthaelt
-- (wie bei SSA) mapFontSize + mapRowHeight.
local function getFontSize()
    if config and config.mapFontSize then return config.mapFontSize end
    return Helper.standardFontSize or 9
end
local function getRowHeight()
    if config and config.mapRowHeight then return config.mapRowHeight end
    return (Helper.scaleY and Helper.scaleY(22)) or 22
end

-- Zahlen kompakt formatieren (k/M), analog SSA fmt()
local function fmt(n)
    n = tonumber(n) or 0
    if n >= 1000000 then return string.format("%.1fM", n / 1000000) end
    if n >= 10000   then return string.format("%.0fk", n / 1000) end
    return string.format("%d", math.floor(n + 0.5))
end

-- Header-Strip fuer Tab-Navigation anhaengen + Frame anzeigen (SSA-Pattern).
-- OHNE diesen Header verschwindet die Tab-Leiste und man kommt nicht mehr zu
-- anderen Tabs zurueck. createOrdersMenuHeader hat versch. Signaturen je nach
-- kuertee/X4-Version → beide defensiv per pcall testen.
local function attachHeaderAndDisplay(infoFrame, ftable, instance, infoBorder)
    -- V9-Signatur: createOrdersMenuHeader(frame, infoBorder, instance).
    -- Aeltere: (frame, instance). Erst V9 (mit infoBorder) versuchen, dann alt.
    local tableHeader = nil
    pcall(function()
        tableHeader = menu.createOrdersMenuHeader(infoFrame, infoBorder, instance)
    end)
    if not tableHeader then
        pcall(function()
            tableHeader = menu.createOrdersMenuHeader(infoFrame, instance)
        end)
    end
    local frameHeight = (infoFrame.properties and infoFrame.properties.height)
        and math.floor(infoFrame.properties.height) or nil

    -- (A) Tabelle unter den Header-Strip positionieren (falls vorhanden).
    if ftable and ftable.properties then
        if tableHeader and tableHeader.properties then
            local hh = 0
            pcall(function() hh = tableHeader:getFullHeight() end)
            ftable.properties.y = (tableHeader.properties.y or 0) + hh + (Helper.borderSize or 0)
        end
        -- (B) Hoehe IMMER auf den Frame deckeln (SSA-Pattern, station_storage_
        -- allocation Z. 942). Wird die Tabelle hoeher als der Frame und ist KEIN
        -- maxVisibleHeight gesetzt, ueberlaeuft sie → der komplette Frame schlaegt
        -- bei der Validierung fehl und verschwindet (der gemeldete Bug). Deshalb
        -- bedingungslos setzen (nicht nur wenn fullH > avail) und auch dann, wenn
        -- der Header fehlt. Die fixed-Zeilen bleiben oben gepinnt, der Rest scrollt.
        if frameHeight then
            local avail = frameHeight - (ftable.properties.y or 0)
                          - (Helper.frameBorder or Helper.borderSize or 0)
            if avail and avail > 0 then
                ftable.properties.maxVisibleHeight = avail
            end
        end
    end

    -- (C) Tab-Navigations-Verbindungen (nur sinnvoll mit Header-Strip).
    if tableHeader and tableHeader.properties then
        local isLeft = (instance == "left")
        pcall(function()
            if isLeft and menu.playerinfotable then
                menu.playerinfotable:addConnection(1, 2, true)
            end
            tableHeader:addConnection(isLeft and 2 or 1, isLeft and 2 or 3, true)
            ftable:addConnection(isLeft and 3 or 2, isLeft and 2 or 3)
        end)
    else
        log("attachHeader: createOrdersMenuHeader lieferte nil - Tab-Nav evtl. eingeschraenkt")
    end
    infoFrame:display()
end

-- ── Tab-Inhalt rendern ───────────────────────────────────────────────────────
-- Eine editierbare Slider-Zeile rendern (Label col2, Slider col3 spannt 3-8,
-- 9-Spalten-Tabelle wie SSA). onConfirm(val) wird mit dem gerundeten Slider-Wert
-- (in Slider-Einheiten) aufgerufen. id = stabile Zeilen-ID (wichtig damit der
-- Slider ueber menu.refreshInfoFrame() seine Identitaet/Selektion behaelt).
local function addSliderRow(ftable, id, label, sliderOpts, onConfirm)
    local row = ftable:addRow(false, { bgColor = Color and Color["row_background_unselectable"] })
    row[2]:setColSpan(2):createText(label, { halign = "left", fontsize = getFontSize() })
    sliderOpts.height = getRowHeight()
    if sliderOpts.readOnly == nil then sliderOpts.readOnly = false end
    sliderOpts.forceArrows = not sliderOpts.readOnly
    if sliderOpts.maxSelect == nil then sliderOpts.maxSelect = sliderOpts.max end
    row[4]:setColSpan(6):createSliderCell(sliderOpts)
    -- readOnly-Slider: nur Anzeige, keine Handler.
    if sliderOpts.readOnly then return end
    -- WICHTIG: onSliderCellConfirm feuert beim Ziehen+Loslassen NICHT zuverlaessig.
    -- Daher (wie SSA) den Wert kontinuierlich via onSliderCellChanged merken und
    -- erst beim Loslassen (onSliderCellDeactivated) committen + refreshen.
    local latest = sliderOpts.start
    row[4].handlers.onSliderCellActivated   = function() menu.noupdate = true end
    row[4].handlers.onSliderCellChanged     = function(_, val) latest = val end
    row[4].handlers.onSliderCellConfirm     = function(_, val) latest = val end
    row[4].handlers.onSliderCellDeactivated = function()
        menu.noupdate = false
        local value = math.floor((latest or 0) + 0.5)
        -- An unmoved slider must not send its value again (would repeat one-shot orders).
        if value ~= math.floor((sliderOpts.start or 0) + 0.5) then
            onConfirm(value)
            menu.refreshInfoFrame()
        end
    end
end

-- Frame-Border (V9-Pattern, noetig fuer createOrdersMenuHeader/Tab-Nav).
local function makeInfoBorder(infoFrame, instance)
    local infoBorder = nil
    pcall(function()
        local off = (Helper and Helper.standardContainerOffset) or 0
        infoBorder = infoFrame:addFrameBorder("dn_nettrade", {
            offsetBottom = off,
            active       = menu.panelState and menu.panelState[instance .. "menu"],
            color        = Helper.getFrameBorderColor and Helper.getFrameBorderColor(menu,
                              menu.panelState and menu.panelState[instance .. "menu"],
                              menu.panelPins  and menu.panelPins[instance .. "menu"]) or nil,
            linewidth    = Helper.getFrameBorderLineWidth and Helper.getFrameBorderLineWidth(menu,
                              menu.panelState and menu.panelState[instance .. "menu"]) or nil,
        })
        if infoBorder and Helper.setFrameBorderIcon and menu.sideBarWidth then
            Helper.setFrameBorderIcon(menu, infoBorder, instance, menu.sideBarWidth / 2)
        end
    end)
    return infoBorder
end

-- ── Handelsregel-Dropdowns (netzwerk-global, NetTrade-Config) ────────────────
-- Persistente Player-Blackboard-Keys, die dn_sync.lua liest (onTradeRules-Loop
-- + onSetTradePolicy bei DC-Zuordnung):
--   $dn_saved_tr_open_rule   = TradeRuleID fuer den OFFEN-Zustand
--                              (Default -1 = "Keine Beschraenkung", NPCs erlaubt)
--   $dn_saved_tr_closed_rule = TradeRuleID fuer den ZU-Zustand
--                              (Default nil → Stations-Default/Fallback 1)
local TR_OPEN_KEY   = "$dn_saved_tr_open_rule"
local TR_CLOSED_KEY = "$dn_saved_tr_closed_rule"

-- Vanilla-Dropdown-Optionen fuer Handelsregeln (lazy aufgebaut, Liste von
-- {id=<string>, text=..., icon=...}; id "-1" = "Keine Beschraenkung").
local function getTradeRuleOptions()
    if type(Helper) ~= "table" then return nil end
    if type(Helper.traderuleOptions) ~= "table" or #Helper.traderuleOptions == 0 then
        pcall(function() Helper.updateTradeRules() end)
    end
    if type(Helper.traderuleOptions) == "table" and #Helper.traderuleOptions > 0 then
        return Helper.traderuleOptions
    end
    return nil
end

local function getSavedRuleId(key)
    return tonumber(GetNPCBlackboard(dnnt.playerId, key))
end
local function setSavedRuleId(key, id)
    SetNPCBlackboard(dnnt.playerId, key, id)
end

-- Aktuelle ZU-Regel-ID einer Station auflesen (Anzeige-Default, wenn der Spieler
-- noch keine ZU-Regel gewaehlt hat): identische Semantik wie resolveClosedRuleId
-- in dn_sync.lua (Stations-Default, sonst 1 = "Tausch nicht mit anderen").
local function stationDefaultClosedRule(station64)
    local rid = 0
    pcall(function() rid = tonumber(C.GetContainerTradeRuleID(station64, "sell", "")) or 0 end)
    if rid == nil or rid == 0 then rid = 1 end
    return rid
end

local function renderTab(infoFrame, instance)
    if instance == "right" and menu.infoFrame2 then
        infoFrame = menu.infoFrame2
    end

    local station = menu.infoSubmenuObject
    if not station or station == 0 then return end

    -- Kontext bestimmen: DC? Ref-DC? (Schiffe/Fremd-Stationen werden bereits von
    -- cb_isValidFor abgefangen → dieser Tab erscheint dort gar nicht.)
    --   - DC-Station         → Belegung + Netzwerk-Handel-Slider
    --   - Spieler-Nicht-DC   → nur Belegung (keine Netzwerk-Slider)
    --   - Belegung editierbar → nur auf Ref-DC ODER Nicht-DC, und nur wenn manuell
    local isDC   = isDCStation(station)
    local isRef  = isDC and isRefDC(station)
    local isPrio = isDC and (not isRef) and isPrioDC(station)
    local aggregateMode = isDC and dnnt.aggregateAll
    -- Belegung editierbar: nur Ref-DC oder Nicht-DC, und NICHT im Aggregat-Modus
    -- (dort ist die summierte Belegung nur eine read-only Übersicht).
    local belegBaseEditable = ((not isDC) or isRef) and (not aggregateMode)

    local station64 = toID64(station)

    -- Cache invalidieren bei Station-Wechsel
    local stKey = tostring(station)
    if dnnt.lastStation ~= stKey then
        dnnt.cache        = nil
        dnnt.typeInfo     = nil
        dnnt.drafts       = {}
        dnnt.lastStation  = stKey
        dnnt.expanded     = {}
        dnnt.autoConfigDraft = nil   -- bei Stationswechsel echten MD-Wert neu lesen
    end

    if not dnnt.cache then
        if aggregateMode then
            dnnt.cache, dnnt.typeInfo = collectAggregateWares()
        else
            dnnt.cache, dnnt.typeInfo = collectStationWares(station64)
        end
    end
    local typeInfo = dnnt.typeInfo or {}
    local cfg = getNetworkTradeConfig()

    -- Filter "nur konfigurierte" (nur auf DC; sonst alle Waren zeigen)
    local applyFilter = isDC and dnnt.onlyConfigured
    local wares = {}
    for _, w in ipairs(dnnt.cache) do
        local wc = getWareConfig(cfg, w.id)
        if dnnt.drafts[w.id] and realTime() - (dnnt.draftTimes[w.id] or 0) > DRAFT_LIFETIME then
            dnnt.drafts[w.id] = nil
        end
        if dnnt.drafts[w.id] then
            for k, v in pairs(dnnt.drafts[w.id]) do wc[k] = v end
        end
        w._conf = wc
        if not applyFilter or hasConfig(wc) then
            wares[#wares + 1] = w
        end
    end

    local numWares = #wares

    -- ── Frame-Border (V9-Pattern, noetig fuer createOrdersMenuHeader/Tab-Nav) ──
    local infoBorder = makeInfoBorder(infoFrame, instance)

    -- ── 9-Spalten-Tabelle (exakt SSA-Layout für nativen Look) ──
    --   1: +/- Button | 2-3: Icon+Name (flex) | 4: Bestand | 5: % belegt
    --   6: Limit | 7: leer | 8: % Kapazitaet | 9: leer
    -- backgroundPadding=0 + explizite width verhindern "column width exceeds
    -- max table width".
    local rh   = getRowHeight()
    local fs   = getFontSize()
    local off  = (Helper and Helper.standardContainerOffset) or 0
    local scl  = (Helper and Helper.scaleX) and function(v) return Helper.scaleX(v) end or function(v) return v end
    -- %-Spaltenbreite exakt auf "100.0%" gerechnet (wie SSA), sonst Fallback.
    local pctW = scl(48)
    pcall(function()
        if C.GetTextWidth and Helper.scaleFont and Helper.standardFont then
            pctW = math.ceil(C.GetTextWidth("100.0%", Helper.standardFont,
                       Helper.scaleFont(Helper.standardFont, fs)))
                   + 2 * scl(Helper.standardTextOffsetx or 5)
        end
    end)
    local margin = scl(20)
    local tw   = (infoFrame.properties and infoFrame.properties.width)
                 and (infoFrame.properties.width - 2 * off - margin) or nil
    local ftable = infoFrame:addTable(9, {
        tabOrder          = 1,
        x                 = off,
        width             = tw,
        backgroundID      = "solid",
        backgroundColor   = Color and Color["container_subsection_background"] or nil,
        backgroundPadding = 0,
        frameborder       = infoBorder and infoBorder.id or nil,
    })
    ftable:setColWidth(1, rh, false)              -- +/- Button
    ftable:setColWidthPercent(2, 15)              -- Name (schmaler Teil)
    ftable:setColWidthMinPercent(3, 11)           -- Name/Label (flexibel)
    ftable:setColWidthPercent(4, 14)              -- Bestand
    ftable:setColWidth(5, pctW, false)            -- % belegt
    ftable:setColWidthPercent(6, 14)              -- Limit
    ftable:setColWidth(7, pctW, false)            -- (reserve / Auto)
    ftable:setColWidth(8, pctW, false)            -- % Kapazitaet
    ftable:setColWidth(9, pctW, false)            -- Lokale Limit-Sperre (Checkbox)
    ftable:setDefaultBackgroundColSpan(1, 9)
    ftable:setDefaultCellProperties("text",   { minRowHeight = rh, fontsize = fs })
    ftable:setDefaultCellProperties("button", { height = rh })
    ftable:setDefaultCellProperties("slidercell", { height = rh })

    -- Stations-Name-Header (SSA "info_focus"-Stil): Name links, Code rechts,
    -- Karten-Fokus-Button ganz rechts → bringt den Stationsnamen in den Header.
    local stationName, stationCode = "", ""
    pcall(function() stationName = ffi.string(C.GetComponentName(station64)) end)
    pcall(function() stationCode = ffi.string(C.GetObjectIDCode(station64)) end)
    local titleColor = nil
    pcall(function() titleColor = menu.getObjectColor and menu.getObjectColor(station64) or nil end)
    local hdrFs = Helper.headerRow1FontSize or fs
    -- Kein bgColor (wie SSA in V9) → kein grau-blauer Header-Hintergrund.
    local nameRow = ftable:addRow("dnnt_focus", { fixed = true })
    nameRow[1]:setBackgroundColSpan(8):setColSpan(6):createText(stationName,
        { fontsize = hdrFs, font = "Helper.standardFontBold" })
    if titleColor then nameRow[1].properties.color = titleColor end
    nameRow[7]:setColSpan(2):createText(stationCode, { halign = "right", fontsize = hdrFs })
    if titleColor then nameRow[7].properties.color = titleColor end
    nameRow[9]:createButton({ width = rh, height = rh, cellBGColor = Color and Color["row_background"] })
        :setIcon("menu_center_selection", { width = rh, height = rh })
    nameRow[9].handlers.onClick = function()
        pcall(function() C.SetFocusMapComponent(menu.holomap, menu.infoSubmenuObject, true) end)
    end

    -- Titel (DC: Netzwerk-Handel; sonst nur Lager-Belegung)
    local hRow = ftable:addRow(false, { fixed = true, bgColor = Color and Color["row_title_background"] })
    hRow[1]:setColSpan(9):createText(
        string.format("%s  (%d Waren)",
            aggregateMode and "Netzwerk-Handel — alle DCs aggregiert"
                or (isDC and "Netzwerk-Handel" or "Lager-Belegung"),
            numWares),
        { halign = "center", fontsize = fs, font = "Helper.standardFontBold" })

    -- ── DC-Typ-Hinweis + Auto-Konfig-Schalter + Ware-Sync-Button ──
    -- Alles als fixed-Zeilen → bleiben beim Scrollen oben sichtbar.
    if isDC then
        -- (a) DC-Typ-Hinweis (Referenz-DC / Prio-DC / normale DC).
        local dcKind = isRef and "Referenz-DC"
            or (isPrio and "Prioritaets-DC" or "Normale DC")
        local dcColor = isRef and (Color and Color["text_positive"])
            or (isPrio and (Color and Color["text_warning"]) or nil)
        local iRow = ftable:addRow(false, { fixed = true })
        iRow[1]:setColSpan(9):createText("Diese Station: " .. dcKind,
            { halign = "left", fontsize = fs, font = "Helper.standardFontBold" })
        if dcColor then iRow[1].properties.color = dcColor end

        -- (b) Auto-Konfiguration: Status + Umschalt-Checkbox (netzwerk-global).
        -- Optimistische Anzeige: liegt ein Draft vor (gerade geklickt), diesen
        -- zeigen, sonst den echten MD-Wert. Grund: das Toggle-UI-Event wird von
        -- MD erst im naechsten Frame verarbeitet; das refreshInfoFrame() direkt
        -- nach dem Klick laese sonst noch den ALTEN Wert → Checkbox springt zurueck.
        local autoOn = isAutoConfigEnabled()
        if realTime() - (dnnt.autoConfigDraftTime or 0) > DRAFT_LIFETIME then dnnt.autoConfigDraft = nil end
        if dnnt.autoConfigDraft ~= nil then autoOn = dnnt.autoConfigDraft end
        local acRow = ftable:addRow("dnnt_autoconfig", { fixed = true })
        acRow[1]:createCheckBox(autoOn, { active = true, height = rh, width = rh })
        acRow[1].handlers.onClick = function(_, checked)
            -- Sofort optimistisch merken (= der angeklickte Zielzustand), dann
            -- MD toggeln lassen. DN_Toggle_AutoConfig flippt seinen Wert; da der
            -- Draft den gewuenschten Zielzustand haelt, bleiben beide konsistent.
            dnnt.autoConfigDraft = checked and true or false
            dnnt.autoConfigDraftTime = realTime()
            signalUIEvent("NetTradeToggleAuto")
            menu.refreshInfoFrame()
        end
        acRow[2]:setColSpan(8):createText(
            autoOn and "Auto-Konfiguration AKTIV (laeuft im Sync-Loop)"
                or "Auto-Konfiguration inaktiv",
            { halign = "left", fontsize = fs })

        -- (c) Ware-Sync-Button (loest DN_Sync_Force aus → inkl. Auto-Konfig-Neuberechnung).
        local sRow = ftable:addRow("dnnt_sync", { fixed = true })
        sRow[1]:setColSpan(4):createButton({ height = rh, cellBGColor = Color and Color["row_background"] })
            :setText("Ware-Sync ausfuehren", { halign = "center", fontsize = fs })
        sRow[1].handlers.onClick = function()
            signalUIEvent("NetTradeForceSync")
            dnnt.cache = nil
            menu.refreshInfoFrame()
            -- Der Sync laeuft asynchron ueber mehrere MD-Frames (1 DC/Frame). Der
            -- sofortige Refresh oben zeigt noch alte Limits; daher zusaetzlich einen
            -- verzoegerten Refresh einplanen (siehe onUpdate-Hook in init()).
            if menu then
                local now = (GetCurRealTime and GetCurRealTime()) or 0
                menu.dn_nt_pendingRefreshAt = now + 3.0
            end
        end
        sRow[5]:setColSpan(5):createText(
            "Synchronisiert Ware-Limits aller DCs von der Ref-DC.",
            { halign = "left", fontsize = fs, color = Color and Color["text_inactive"] })
    end

    -- Filter-/Aggregat-Checkboxen nur auf DC sinnvoll (Netzwerk-Konfig ist DC-global).
    -- Beide nebeneinander in EINER Zeile: [cb] Nur konfigurierte Waren  [cb] Belegung aller DCs
    if isDC then
        local fRow = ftable:addRow("dnnt_filters", { fixed = true })
        -- (1) Filter "nur konfigurierte Waren" – col1 Checkbox, col2-3 Text.
        fRow[1]:createCheckBox(dnnt.onlyConfigured, { active = true, height = rh, width = rh,
            mouseOverText = "Nur Waren mit gesetzter Netzwerk-Handel-Konfiguration anzeigen" })
        fRow[1].handlers.onClick = function(_, checked)
            dnnt.onlyConfigured = checked and true or false
            menu.refreshInfoFrame()
        end
        fRow[2]:setColSpan(3):createText("Nur konfigurierte Waren",
            { halign = "left", fontsize = fs })
        -- (2) Aggregat – col5 Checkbox (klar rechts neben dem ersten Label),
        --     col6-9 Text. Verhindert die Ueberlappung mit dem ersten Label.
        fRow[5]:createCheckBox(dnnt.aggregateAll, { active = true, height = rh, width = rh,
            mouseOverText = "Belegung über ALLE registrierten DCs summiert anzeigen (read-only)" })
        fRow[5].handlers.onClick = function(_, checked)
            dnnt.aggregateAll = checked and true or false
            dnnt.cache    = nil   -- Datenquelle wechselt → neu sammeln
            dnnt.typeInfo = nil
            menu.refreshInfoFrame()
        end
        fRow[6]:setColSpan(4):createText("Belegung aller DCs",
            { halign = "left", fontsize = fs })

        -- ── Handelsregeln OFFEN/ZU (netzwerk-global) ──────────────────────────
        -- Zwei Dropdowns nebeneinander: welche Vanilla-Handelsregel im OFFEN- bzw.
        -- ZU-Zustand auf die Per-Ware-TradeRule der DCs geschaltet wird (ersetzt
        -- die frueher hardcodierten -1 / "Tausch nicht mit anderen"). Werte werden
        -- von dn_sync.lua (onTradeRules + onSetTradePolicy) gelesen.
        local trOpts = getTradeRuleOptions()
        if trOpts then
            local openCur   = getSavedRuleId(TR_OPEN_KEY) or -1
            local closedCur = getSavedRuleId(TR_CLOSED_KEY) or stationDefaultClosedRule(station64)

            local lRow = ftable:addRow("dnnt_trrule_lbl", { fixed = true })
            lRow[2]:setColSpan(4):createText("Handelsregel OFFEN (NPC-Zugriff)",
                { halign = "left", fontsize = fs, font = "Helper.standardFontBold" })
            lRow[6]:setColSpan(4):createText("Handelsregel ZU (NPC gesperrt)",
                { halign = "left", fontsize = fs, font = "Helper.standardFontBold" })

            local dRow = ftable:addRow("dnnt_trrule_dd", { fixed = true })
            dRow[2]:setColSpan(4):createDropDown(trOpts, {
                active        = true,
                startOption   = tostring(openCur),
                height        = rh,
                mouseOverText = "Handelsregel die gilt, wenn eine Ware verkauft/eingekauft werden darf (OFFEN). Standard: Keine Beschraenkung.",
            })
            dRow[2].handlers.onDropDownConfirmed = function(_, optionid)
                local id = tonumber(optionid)
                if id ~= nil then
                    setSavedRuleId(TR_OPEN_KEY, id)
                    log("TradeRule OFFEN gesetzt: " .. tostring(id))
                    -- Per-Ware-Regeln sofort neu anwenden (sonst erst beim naechsten
                    -- Loop-Tick, Default 60s).
                    signalUIEvent("NetTradeForceTradeRules")
                    menu.refreshInfoFrame()
                end
            end
            dRow[6]:setColSpan(4):createDropDown(trOpts, {
                active        = true,
                startOption   = tostring(closedCur),
                height        = rh,
                mouseOverText = "Handelsregel die gilt, wenn eine Ware NICHT gehandelt werden soll (ZU). Standard: Stations-Regel (Tausch nicht mit anderen).",
            })
            dRow[6].handlers.onDropDownConfirmed = function(_, optionid)
                local id = tonumber(optionid)
                if id ~= nil then
                    setSavedRuleId(TR_CLOSED_KEY, id)
                    log("TradeRule ZU gesetzt: " .. tostring(id))
                    -- Per-Ware-Regeln sofort neu anwenden (sonst erst beim naechsten
                    -- Loop-Tick, Default 60s).
                    signalUIEvent("NetTradeForceTradeRules")
                    menu.refreshInfoFrame()
                end
            end
        end
    end

    -- Spalten-Header (blau, wie SSA-Tabellenkopf)
    local cRow = ftable:addRow(false, { fixed = true, bgColor = Color and Color["row_title_background"] })
    cRow[2]:setColSpan(2):createText("Ware", { fontsize = fs })
    cRow[4]:createText("Bestand", { halign = "right",  fontsize = fs })
    cRow[5]:createText("%",       { halign = "right",  fontsize = fs })
    cRow[6]:createText("Limit",   { halign = "right",  fontsize = fs })
    cRow[7]:createText("Auto",    { halign = "center", fontsize = fs })
    cRow[8]:createText("%Kap",    { halign = "right",  fontsize = fs })
    -- Spalte 9 = lokale Lager-Limit-Sperre (nur auf Nicht-Ref-DCs editierbar).
    if isDC and not isRef then
        cRow[9]:createText("Sperre", { halign = "center", fontsize = fs })
    end

    if numWares == 0 then
        local eRow = ftable:addRow(false, { interactive = false })
        eRow[2]:setColSpan(7):createText(
            applyFilter
                and "Keine Waren konfiguriert. Filter ausschalten um alle Waren zu sehen."
                or  "Keine Waren an dieser Station.",
            { fontsize = fs, wordwrap = true })
        attachHeaderAndDisplay(infoFrame, ftable, instance, infoBorder)
        return
    end

    -- Pro Ware: Spalten-Zeile (Bestand | %Belegung | Limit | Auto | %Kapazitaet),
    -- exakt SSA-View-Layout. Aufgeklappt folgen die editierbaren Slider.
    -- STRING-ID-Zeile ("dnnt_ware_<id>") → behaelt Identitaet ueber refreshInfoFrame.
    local function renderWareRow(w)
        local wc       = w._conf
        local capW     = w.id
        local expanded = dnnt.expanded[w.id] and true or false
        -- Lokale Lager-Limit-Sperre nur auf Nicht-Ref-DCs relevant. Ist eine Ware
        -- gesperrt, darf ihr Limit auf DIESER DC lokal editiert werden (Auto +
        -- Belegungs-Slider werden aktiv) und der Sync ueberschreibt es nicht.
        local lockApplies = isDC and not isRef and not aggregateMode
        local locked      = lockApplies and isLimitLocked(station64, w.id)
        -- Editierbarkeit der Belegung: Ref-DC/Nicht-DC (belegBaseEditable) ODER
        -- lokal gesperrte Ware auf einer Nicht-Ref-DC.
        local wareEditable = belegBaseEditable or locked

        local wRow = ftable:addRow("dnnt_ware_" .. tostring(w.id),
            { bgColor = Color and Color["row_background_unselectable"] })
        wRow[1]:createButton({ width = rh, height = rh, cellBGColor = Color and Color["row_background"] })
              :setText(expanded and "-" or "+", { halign = "center" })
        -- Toggle ohne das fehlerhafte `a and nil or b`-Idiom (a and nil => nil).
        wRow[1].handlers.onClick = function()
            dnnt.expanded[w.id] = (not expanded) or nil
            menu.refreshInfoFrame()
        end
        wRow[2]:setColSpan(2):createText("\027[" .. w.icon .. "] " .. (w.name or w.id),
            { halign = "left", fontsize = fs })
        wRow[4]:createText(fmt(w.stock),                        { halign = "right", fontsize = fs })
        wRow[5]:createText(string.format("%.1f%%", w.stockPct), { halign = "right", fontsize = fs })
        wRow[6]:createText(fmt(w.limit),                        { halign = "right", fontsize = fs })
        -- Auto-Checkbox (col7): Haken = automatisch zugewiesen. Klickbar auf
        -- Ref-DC/Nicht-DC ODER bei lokal gesperrter Ware (sonst per Sync von der
        -- Ref-DC ueberschrieben).
        wRow[7]:createCheckBox(w.isAuto, { active = wareEditable, height = rh, width = rh })
        wRow[7].handlers.onClick = function(_, checked)
            if checked then
                clearStockOverride(station64, capW)            -- Auto wiederherstellen
            else
                setStockOverride(station64, capW, math.max(1, w.limit))  -- manuell fixieren
            end
            dnnt.cache = nil
            menu.refreshInfoFrame()
        end
        wRow[8]:createText(string.format("%.1f%%", w.allocPct), { halign = "right", fontsize = fs })
        -- Sperre-Checkbox (col9): nur auf Nicht-Ref-DCs. Gesetzt = Sync laesst das
        -- Lager-Limit dieser Ware auf dieser DC unangetastet (lokale Hoheit).
        if lockApplies then
            wRow[9]:createCheckBox(locked, { active = true, height = rh, width = rh,
                mouseOverText = "Lager-Limit dieser Ware lokal sperren (Sync ueberschreibt es nicht)" })
            wRow[9].handlers.onClick = function(_, checked)
                setLimitLocked(station64, w.id, checked)
                dnnt.cache = nil
                menu.refreshInfoFrame()
            end
        end

        if expanded then
            -- (1) Belegung Stk. → Storage-Limit DIESER Station.
            -- Editierbar nur auf Ref-DC/Nicht-DC UND wenn nicht automatisch.
            local maxUnits = (w.volume > 0 and w.typeCap > 0)
                and math.floor(w.typeCap / w.volume) or 0
            if maxUnits < w.limit then maxUnits = w.limit end
            if maxUnits < 1 then maxUnits = 1 end
            local belegEditable = wareEditable and (not w.isAuto)
            addSliderRow(ftable, "dnnt_belegung_" .. capW, "Belegung Stk.:",
                { min = 0, max = maxUnits, start = math.min(w.limit, maxUnits),
                  step = math.max(1, math.floor(maxUnits / 100)),
                  readOnly = not belegEditable },
                function(val)
                    setStockOverride(station64, capW, val)
                    dnnt.cache = nil   -- Belegungs-Daten neu lesen
                end)

            -- Netzwerk-Handel-Slider NUR auf DC-Stationen (netzwerk-global).
            if isDC then
                -- (2) Verkauf ab Netzwerk-Fuellung %. wc.sell_pct ist ein BRUCH (0..1).
                addSliderRow(ftable, "dnnt_sell_" .. capW, "Verkauf ab Netzwerk-Fuellung:",
                    { min = 0, max = 100, start = math.floor((wc.sell_pct or 0) * 100 + 0.5),
                      step = 5, suffix = "%" },
                    function(val)
                        sendUpdate(capW, "sell_pct", val)          -- an MD: Prozent
                        dnnt.drafts[capW].sell_pct = val / 100     -- Anzeige: Bruch
                    end)

                -- (3) Einkauf bis Netzwerk-Fuellung %
                addSliderRow(ftable, "dnnt_buy_" .. capW, "Einkauf bis Netzwerk-Fuellung:",
                    { min = 0, max = 100, start = math.floor((wc.buy_pct or 0) * 100 + 0.5),
                      step = 5, suffix = "%" },
                    function(val)
                        sendUpdate(capW, "buy_pct", val)
                        dnnt.drafts[capW].buy_pct = val / 100
                    end)

                -- (4) Einmal verkaufen (Einheiten)
                local soMax = math.max(50000, w.stock, math.floor(wc.sell_once or 0))
                addSliderRow(ftable, "dnnt_sellonce_" .. capW, "Einmal verkaufen (Einheiten):",
                    { min = 0, max = soMax, start = math.floor(wc.sell_once or 0), step = 100 },
                    function(val)
                        sendUpdate(capW, "sell_once_units", val)
                        dnnt.drafts[capW].sell_once = val
                    end)

                -- (5) Einmal einkaufen (Einheiten)
                local boMax = math.max(50000, math.floor(wc.buy_once or 0))
                addSliderRow(ftable, "dnnt_buyonce_" .. capW, "Einmal einkaufen (Einheiten):",
                    { min = 0, max = boMax, start = math.floor(wc.buy_once or 0), step = 100 },
                    function(val)
                        sendUpdate(capW, "buy_once_units", val)
                        dnnt.drafts[capW].buy_once = val
                    end)
            end
        end
    end

    -- ── Waren nach Transport-Typ gruppieren (Container/Feststoff/Flüssigkeit) ──
    -- Jede Gruppe bekommt eine blaue Kopfzeile mit Belegungs-Bar (wie SSA-Typen),
    -- aber NICHT aufklappbar. Darunter die zugehoerigen Ware-Zeilen.
    local groups, order = {}, {}
    for _, w in ipairs(wares) do
        local tr = w.transport or "container"
        if not groups[tr] then groups[tr] = {}; order[#order + 1] = tr end
        table.insert(groups[tr], w)
    end
    -- Reihenfolge: container, solid, liquid, dann uebrige alphabetisch.
    local rank = { container = 1, solid = 2, liquid = 3 }
    table.sort(order, function(a, b)
        local ra, rb = rank[a] or 99, rank[b] or 99
        if ra ~= rb then return ra < rb end
        local na = (typeInfo[a] and typeInfo[a].name) or a
        local nb = (typeInfo[b] and typeInfo[b].name) or b
        return na < nb
    end)

    -- m³-Suffix fuer die Typ-Belegungs-Bar (vanilla Text-Ref 1001,110 = " m³")
    local m3suffix = " m³"
    pcall(function() m3suffix = ReadText(1001, 110) end)

    for _, tr in ipairs(order) do
        local ti   = typeInfo[tr] or { name = tr, capacity = 0, spaceUsed = 0 }
        local list = groups[tr]
        -- Blaue Typ-Kopfzeile mit Belegungs-Bar (readOnly, NICHT aufklappbar).
        -- NICHT fixed: muss mit dem Inhalt scrollen (sonst pinnen mehrere Typ-
        -- Kopfzeilen oben und fressen den scrollbaren Bereich auf).
        local tRow = ftable:addRow(false, { bgColor = Color and Color["row_title_background"] })
        tRow[1]:setColSpan(9):createSliderCell({
            height   = rh,
            start    = ti.spaceUsed,
            max      = math.max(1, ti.capacity),
            readOnly = true,
            suffix   = m3suffix,
        }):setText(string.format("%s  (%d Waren)", ti.name or tr, #list),
            { fontsize = fs, font = "Helper.standardFontBold" })
        for _, w in ipairs(list) do
            renderWareRow(w)
        end
    end

    attachHeaderAndDisplay(infoFrame, ftable, instance, infoBorder)
end

-- ── kuertee UIX-Callbacks ─────────────────────────────────────────────────────
-- NetTrade-Tab ist ein EIGENER Tab in config.infoCategories. Inhalt: scrollbare
-- Tabelle aller Netzwerk-Waren mit Belegungs-Bar + Sell%/Buy%/Once-Slidern.
-- Genau wie SSA und PST eigene Tabs registrieren.
-- WICHTIG: gueltig fuer ALLE spielereigenen Stationen (nicht nur DCs).
-- Grund: war der Tab nur fuer DCs gueltig, wurde beim Wechsel auf eine
-- Nicht-DC-Station der gerade aktive Tab ungueltig → das Info-Fenster
-- verschwand ohne Fallback. Wie SSA bleibt der Tab daher sichtbar und
-- renderTab zeigt bei Nicht-DCs einen Hinweistext (Fallback).
local function cb_isValidFor(object, mode)
    if mode ~= DN_NT_CATEGORY then return nil end
    if not object or object == 0 then return false end
    local ok, classId, isPlayerOwned = pcall(function()
        return GetComponentData(object, "realclassid", "isplayerowned")
    end)
    if not ok then return false end
    local isStation = classId ~= nil and Helper.isComponentClass
        and Helper.isComponentClass(classId, "station")
    return (isStation and isPlayerOwned) and true or false
end

local function cb_toShow(object, mode)
    if mode ~= DN_NT_CATEGORY then return nil end
    return cb_isValidFor(object, mode)
end

local function cb_onCreate(infoFrame, instance)
    local mode = (instance == "right") and menu.infoMode.right or menu.infoMode.left
    -- WICHTIG: nur reagieren wenn UNSER Mode aktiv ist. Sonst fummeln wir
    -- am Frame anderer Tabs herum (war die SSA-Crash-Ursache).
    if mode ~= DN_NT_CATEGORY then return end
    log("cb_onCreate: rendering NetTrade for station=" .. tostring(menu.infoSubmenuObject))
    renderTab(infoFrame, instance)
end

-- ── Init ──────────────────────────────────────────────────────────────────────
local function init()
    log("init() gestartet")
    menu = Helper.getMenu("MapMenu")
    if not menu then
        log("Helper.getMenu('MapMenu') = nil")
        return
    end
    if type(menu.registerCallback) ~= "function" then
        log("menu.registerCallback ist keine Funktion")
        return
    end

    -- WICHTIG: X4 hat ein hartes Limit von 13 Spalten in der Tab-Strip-Tabelle
    -- der Stations-Info-Seite. Bei diesem User-Setup sind die 13 Slots bereits
    -- durch andere Mods belegt (SSA, PST, ware_overview_tab, mycu_custom_tabs
    -- mit eigenen Tabs, kuertee_signal_leak_hunter etc.). Ein zusaetzlicher
    -- Tab fuehrt zu einem "14 columns while max is 13" Validation-Error und
    -- crasht die komplette Info-Seite.
    --
    -- ZAEHLEN BEVOR EINFUEGEN: nur einfuegen wenn noch Platz ist, sonst skipen
    -- (Tab nicht sichtbar, aber kein Crash). Nutzer kann durch Deaktivieren
    -- eines anderen Tab-Mods Platz schaffen. createOrdersMenuHeader uses 3
    -- columns in addition to one per category.
    local HEADER_EXTRA_COLS = 3
    local maxCols = (Helper and Helper.maxTableCols) or 13
    config = type(menu.uix_getConfig) == "function" and menu.uix_getConfig() or nil
    if config and config.infoCategories then
        local objectInfoIdx, ssaIdx, alreadyAdded = nil, nil, false
        local existingCount = 0
        for i, entry in ipairs(config.infoCategories) do
            existingCount = existingCount + 1
            if entry.category == "objectinfo"   then objectInfoIdx = i end
            if entry.category == SSA_CATEGORY   then ssaIdx        = i end
            if entry.category == DN_NT_CATEGORY then alreadyAdded  = true end
        end
        log("infoCategories aktuell: " .. existingCount .. " Eintraege")
        if alreadyAdded then
            log("NetTrade-Tab bereits in Liste")
        elseif existingCount + 1 + HEADER_EXTRA_COLS > maxCols then
            -- Hard limit reached. Do not insert the tab -> no crash.
            log("KEIN Tab eingefuegt: " .. existingCount
                .. " Eintraege, Spaltenlimit " .. maxCols .. " erreicht. Bitte einen anderen Tab-Mod "
                .. "deaktivieren wenn das NetTrade-Tab im Stations-Info-Panel "
                .. "erscheinen soll. NetTrade-UI ist weiterhin im ESC-Menue "
                .. "(Optionen -> Distribution Network -> Netzwerk-Handel) erreichbar.")
        else
            local anchor = ssaIdx or objectInfoIdx or existingCount
            table.insert(config.infoCategories, anchor + 1, {
                category      = DN_NT_CATEGORY,
                name          = "Netzwerk-Handel",
                icon          = "dn_network",   -- eigenes Mod-Icon (libraries/icons.xml)
                helpOverlayID = "dn_network_trade",
            })
            log("infoCategories: eigener NetTrade-Tab eingefuegt nach Index " .. anchor)
        end
    else
        log("config.infoCategories nicht verfuegbar - Tab kann nicht registriert werden")
    end

    menu.registerCallback("info_sub_menu_to_show",      cb_toShow,     DN_NT_MOD_ID)
    menu.registerCallback("info_sub_menu_is_valid_for", cb_isValidFor, DN_NT_MOD_ID)
    menu.registerCallback("info_sub_menu_create",       cb_onCreate,   DN_NT_MOD_ID)

    -- Verzoegerter Refresh nach manuellem Ware-Sync: MapMenu ruft menu.onUpdate
    -- jeden Frame. Wir haengen uns EINMAL pro Menue-Tabelle ein (Flag auf der
    -- Tabelle verhindert Mehrfach-Wrapping ueber UI-Reloads). Die eigentliche
    -- Refresh-Logik liegt als menu.dn_nt_doRefresh auf der Tabelle und wird bei
    -- jedem init() neu gesetzt → ein evtl. alter Wrapper ruft trotzdem die
    -- aktuelle Closure (mit aktuellem dnnt) auf, keine Stale-Upvalue-Probleme.
    menu.dn_nt_doRefresh = function()
        dnnt.cache = nil
        if type(menu.refreshInfoFrame) == "function" then menu.refreshInfoFrame() end
    end
    if not menu.dn_nt_onUpdateHooked then
        menu.dn_nt_onUpdateHooked = true
        local orig = menu.onUpdate
        menu.onUpdate = function(...)
            if orig then orig(...) end
            local due = menu.dn_nt_pendingRefreshAt
            if due then
                local now = (GetCurRealTime and GetCurRealTime()) or 0
                if now >= due then
                    menu.dn_nt_pendingRefreshAt = nil
                    if type(menu.dn_nt_doRefresh) == "function" then
                        menu.dn_nt_doRefresh()
                    end
                end
            end
        end
        log("onUpdate-Hook fuer verzoegerten Sync-Refresh installiert")
    end

    dnnt.playerId = ConvertStringTo64Bit(tostring(C.GetPlayerID()))
    log("init() fertig, playerId=" .. tostring(dnnt.playerId))
end

Register_OnLoad_Init(init, "extensions.dn_distribution_network.ui.dn_nettrade_tab")
