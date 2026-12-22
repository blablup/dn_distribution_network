-- ============================================================
-- Distribution Network – dn_sync.lua
-- Synchronizes ware settings from the reference DC to all DCs.
-- Prio DCs get higher buy limits (prio_max_pct).
-- Collectors fill normal DCs up to prio_max_pct from factories/mines and up to
-- prio_min_pct from other DCs (dn_core.xml).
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

-- Price-override FFI separate + defensive: these functions are already
-- declared by the game core. An identical re-declaration is ok, but a
-- possible signature mismatch would blow up the whole cdef block above -- so
-- put it in its own pcall. If it fails, the functions are still reachable via
-- ffi.C (core declaration) anyway.
pcall(function()
    ffi.cdef [[
        int64_t GetContainerWarePrice(UniverseID containerid, const char* wareid, bool buyprice);
        bool    HasContainerWarePriceOverride(UniverseID containerid, const char* wareid, bool buyprice);
        void    SetContainerWarePriceOverride(UniverseID containerid, const char* wareid, bool buyprice, int64_t price);
        void    ClearContainerWarePriceOverride(UniverseID containerid, const char* wareid, bool buyprice);
    ]]
end)

-- Reservations of planned transfers (X4 game mechanic) - separate + defensive,
-- since this function may already be declared by the core. buy=false -> outgoing
-- (sell) reservations, buy=true -> incoming (buy) reservations.
pcall(function()
    ffi.cdef [[
        uint32_t GetWareReservationsForWare(UniverseID containerid, const char* wareid, bool buy);
    ]]
end)

-- Debug level 0 (options menu) silences the log. Re-read at most once per second.
local logState = { t = -1, silent = false }
local function isSilent()
    local now = (GetCurRealTime and GetCurRealTime()) or 0
    if logState.t < 0 or now - logState.t > 1 then
        logState.t = now
        local ok, level = pcall(function()
            local player = C.GetPlayerID()
            if player == nil or player == 0 then return nil end   -- main menu
            return tonumber(GetNPCBlackboard(ConvertStringToLuaID(tostring(player)), "$dn_saved_debug_level"))
        end)
        logState.silent = ok and level == 0
    end
    return logState.silent
end

local function log(msg)
    if type(DebugError) == "function" and not isSilent() then
        DebugError("[DN][lua] " .. tostring(msg))
    end
end

-- Component reference -> uint64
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

-- Stable key of a station for saved tables. Component ids change on EVERY load, the
-- idcode (e.g. QSR-975) does not. Same function in dn_nettrade_tab.lua.
local function stationKey(id64)
    local ok, code = pcall(GetComponentData, ConvertStringToLuaID(tostring(id64)), "idcode")
    if not ok or not code or code == "" then return "dc" .. tostring(id64) end
    return "dc" .. tostring(code):gsub("%W", "")
end

-- Read a saved table keyed by station. Drops entries of older versions, which used the
-- component id and are meaningless after loading.
local function loadStationTable(pid, name)
    local t = GetNPCBlackboard(pid, name)
    if type(t) ~= "table" then return {} end
    for key in pairs(t) do
        if tostring(key):match("^%$?dc%d+$") then t[key] = nil end
    end
    return t
end

-- Set storage-limit override (cargo-bay allocation). Prefers the GLOBAL
-- X4 function (works in the UI-Lua context, as proven in the network-trade tab);
-- falls back to the C.-FFI variant. Returns true if an override is active after
-- setting (read-back for verification in the log).
local function setStockOverride(id64, ware, units)
    units = math.floor(units)
    if units < 0 then units = 0 end
    if type(SetContainerStockLimitOverride) == "function" then
        pcall(function() SetContainerStockLimitOverride(id64, ware, units) end)
    else
        pcall(function() C.SetContainerStockLimitOverride(id64, ware, units) end)
    end
    -- Read-back: the GLOBAL function returns reliable results; the pure
    -- C.-FFI variant wrongly always reports false here (see network-trade tab).
    local has = false
    if type(HasContainerStockLimitOverride) == "function" then
        pcall(function() has = HasContainerStockLimitOverride(id64, ware) end)
    else
        pcall(function() has = C.HasContainerStockLimitOverride(id64, ware) end)
    end
    return has
end

-- Remove the storage-limit override. Exists only as a bare Lua global; the engine
-- does not export it, so there is no C. fallback.
local function clearStockOverride(id64, ware)
    local ok, err = pcall(function() ClearContainerStockLimitOverride(id64, ware) end)
    if not ok then log("clear storage limit failed for " .. tostring(ware) .. ": " .. tostring(err)) end
end

-- Cargo capacities by transport type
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

-- Read all wares + settings of a station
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
        -- GetWareProductionLimit is a global X4 function (not in FFI cdef)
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

-- Reload a single ware after AddTradeWare -- avoids the expensive full-station
-- rescan, which with many wares makes thousands of FFI calls in one event callback
-- (crash risk during the initial sync of an empty DC).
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

-- Ware locked locally? Value convention 1 (X4 blackboard does not store booleans
-- back reliably) -- so check truthy (non-nil, non-0) instead of == true.
-- Defensively also consider the $-prefixed key.
local function isWareLocked(lockedWares, ware)
    if type(lockedWares) ~= "table" then return false end
    local v = lockedWares[ware]
    if v == nil then v = lockedWares["$" .. ware] end
    return v ~= nil and v ~= 0 and v ~= false
end

-- Per-ware trade rules set by DN itself, so a rule left behind on the ref DC is not
-- mistaken for a player rule. Persistent, same shape as $dn_saved_price_overrides:
--   $dn_saved_tr_owned = { [stationKey] = { ["ware|S"/"ware|B"] = ruleId } }
local function loadOwnedRules(pid, id64)
    local all = loadStationTable(pid, "$dn_saved_tr_owned")
    local dcKey = stationKey(id64)
    if type(all[dcKey]) ~= "table" then all[dcKey] = {} end
    return all, all[dcKey], dcKey
end

-- 0 and -1 both mean "no restriction" (vanilla treats them alike).
local function sameRule(a, b)
    a, b = tonumber(a) or 0, tonumber(b) or 0
    return a == b or (a <= 0 and b <= 0)
end

-- Set DN's own per-ware rules back to CLOSED for wares the rule loop no longer manages.
-- A rule the player changed in the meantime is left alone and forgotten.
local function closeUnmanagedRules(id64, owned, side, ruletype, applied, isManaged, closedId)
    for key, rid in pairs(owned) do
        local ware, keySide = key:match("^(.-)|([BS])$")
        if keySide == side and not isManaged(ware) then
            local cur = nil
            pcall(function() cur = tonumber(C.GetContainerTradeRuleID(id64, ruletype, ware)) end)
            if not sameRule(cur, rid) then
                owned[key] = nil
            elseif not sameRule(rid, closedId)
                and pcall(function() C.SetContainerTradeRule(id64, closedId, ruletype, ware, true) end) then
                owned[key] = closedId
                log(string.format("[tr] RELEASE DC %s %s %s -> ZU (ruleID=%s)",
                    tostring(id64), ware, ruletype, tostring(closedId)))
            end
            applied[tostring(id64) .. "|" .. ware] = nil
        end
    end
end

-- Sync one target station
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

    -- Sector ware bans: determine the police faction of the target DC via its zone
    -- (native vanilla chain: station.zoneid -> zone.policefaction). Then per ware
    -- IsWareIllegalTo(ware,"player",pf) (licence-aware, exactly like the map menu).
    -- All defensive: if a field/the function is missing, banPoliceFaction stays nil and
    -- the feature silently degrades to "nothing banned".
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

                -- Is this ware illegal in this DC's jurisdiction? (only if the
                -- feature is on AND the police faction is determinable). Otherwise
                -- banPoliceFaction is nil -> banned=false -> unchanged behavior.
                local banned = banPoliceFaction and IsWareIllegalTo(ware, "player", banPoliceFaction)

                -- ── Copy cargo-bay allocation proportionally from the ref DC ──
                -- The assigned storage share (StockLimitOverride) should be
                -- proportionally equal on ALL DCs. Ref share = refLimit_m3 / refCap_m3,
                -- converted to the target capacity and set as an override.
                -- (Works in the UI-Lua context; formerly wrongly skipped as
                -- "sandboxed".) BuyLimit below remains for the
                -- dynamic demand-based distribution.
                -- EXCEPTION: if the player locked this ware's storage limit locally
                -- on THIS DC (NetTrade tab), it is NOT overwritten.
                -- tgt.storageLimit then keeps the current local value (for the
                -- buy/sell-limit calculation further below).
                local locked = isWareLocked(lockedWares, ware)
                if locked then
                    log("  Frachtraum lokal gesperrt -> nicht synchronisiert: " .. tostring(ware))
                elseif banned then
                    -- Banned ware: reserve NO new storage space. Keep already
                    -- existing stock (minimal floor +2%, so other DCs can still
                    -- drain it via the sell offer); with
                    -- stock 0 no override at all -> the DC builds up no reserve.
                    local keep = math.ceil((tgt.stock or 0) * 1.02)
                    if keep >= 1 then
                        if setStockOverride(tgtID64, ware, keep) then nOvr = nOvr + 1 end
                        tgt.storageLimit = keep
                    else
                        clearStockOverride(tgtID64, ware)
                        tgt.storageLimit = 0
                    end
                    log("  verbotene Ware -> kein Lagerplatz reserviert: " .. tostring(ware))
                else
                    local vol      = (src.volume and src.volume > 0) and src.volume or 1
                    local srcCapM3 = srcData.caps[src.transport] or 0
                    local refFrac  = (srcCapM3 > 0) and (src.storageLimit * vol / srcCapM3) or 0
                    local tgtUnits = (tgtCap > 0) and math.floor(refFrac * tgtCap / vol) or 0
                    -- LOWER BOUND: the storage target must never be below this DC's
                    -- currently STORED stock (+2% buffer), otherwise the ware would sit above
                    -- 100% (does not fit). This guarantees the network-wide amount fits.
                    local tgtFloor = math.ceil((tgt.stock or 0) * 1.02)
                    if tgtUnits < tgtFloor then tgtUnits = tgtFloor end
                    if tgtUnits >= 1 and setStockOverride(tgtID64, ware, tgtUnits) then
                        nOvr = nOvr + 1
                        -- Buy limit (below) should match the new storage target.
                        tgt.storageLimit = tgtUnits
                    end
                end

                -- ──────────────────────────────────────────────────────
                -- New logic: the mod automatically creates buy offers for DCs
                -- so freighters can distribute between them.
                --
                -- On the ref DC per ware:
                --   "Use station setting" set (ownRule=false)
                --     -> The mod handles the ware: sets buy active with a limit based
                --        on storage area x capPct. No sell offer (internal distribution).
                --   "No restriction" or another rule set (ownRule=true)
                --     -> Player wants to trade this ware externally: copy rule + limits 1:1
                -- ──────────────────────────────────────────────────────

                -- ─ Buy ─
                if banned then
                    -- Banned ware: no buy offer -> the DC does not request it.
                    -- Remove buy-limit override. The sell offer below stays
                    -- UNTOUCHED, so other (legal) DCs can still drain
                    -- existing stock (intended drainage).
                    C.SetContainerWareIsBuyable(tgtID64, ware, false)
                    C.ClearContainerBuyLimitOverride(tgtID64, ware)
                    log("  verbotene Ware -> nicht kaufbar (kein Kaufangebot): " .. tostring(ware))
                elseif mgBuy[ware] then
                    -- ── NetTrade-managed buy ware ──
                    -- Like with mgSell: the NetTrade config (buy_pct) is the source of
                    -- truth. The ware MUST be buyable so that a buy offer
                    -- exists that the 60s NPC-rule loop can open/close.
                    -- Buy limit = storageLimit (the entire storage can be filled).
                    -- NO fixed TradeRule here -- the loop does that dynamically.
                    C.SetContainerWareIsBuyable(tgtID64, ware, true)
                    if tgt.storageLimit > 0 then
                        C.SetContainerBuyLimitOverride(tgtID64, ware, tgt.storageLimit)
                        nBuy = nBuy + 1
                    else
                        C.ClearContainerBuyLimitOverride(tgtID64, ware)
                    end
                elseif src.buy.ownRule and not src.buy.dnRule then
                    -- User has a manual rule on the ref DC -> copy 1:1
                    C.SetContainerWareIsBuyable(tgtID64, ware, src.buy.allowed)
                    if src.buy.allowed and src.buy.override then
                        local refLimit = (tgt.storageLimit > 0) and tgt.storageLimit or tgtCap
                        local newLimit = math.max(math.floor(src.buy.limitPct * refLimit / 100.0), 0)
                        C.SetContainerBuyLimitOverride(tgtID64, ware, newLimit)
                        nBuy = nBuy + 1
                    else
                        C.ClearContainerBuyLimitOverride(tgtID64, ware)
                    end
                    -- mgBuy wares are already handled above -> here only non-
                    -- managed: take over the player rule 1:1.
                    C.SetContainerTradeRule(tgtID64, src.buy.rule, "buy", ware, true)
                    nRule = nRule + 1
                else
                    -- Mod handles it: buy offer active for internal distribution
                    C.SetContainerWareIsBuyable(tgtID64, ware, true)
                    if tgt.storageLimit > 0 then
                        -- Buy limit = storageLimit (the entire storage can be filled)
                        C.SetContainerBuyLimitOverride(tgtID64, ware, tgt.storageLimit)
                        nBuy = nBuy + 1
                    else
                        C.ClearContainerBuyLimitOverride(tgtID64, ware)
                    end
                    -- No ware-specific override -> the global station rule ("Trade only with own") applies
                    -- We do NOTHING to the TradeRule so that player trades go through.
                    -- (Earlier version SetContainerTradeRule(-1, ..., false) blocked own ships.)
                end

                -- ─ Sell ─
                if mgSell[ware] then
                    -- ── NetTrade-managed sell ware ──
                    -- The NetTrade config (sell_pct) is the source of truth,
                    -- NOT the IsSellable status of the ref DC. The ware MUST be sellable
                    -- so that a sell offer exists at all, which the
                    -- 60s NPC-rule loop can open/close. (Fixes: ice was
                    -- IsSellable=false on the ref DC -> no sell offer despite sell_pct.)
                    -- Sell limit = 0: own freighters deliver from unit 1 (no
                    -- min-fill floor -> fixes factory starvation). NPC access
                    -- is regulated dynamically by the NPC-rule loop; hence NO fixed TradeRule.
                    C.SetContainerWareIsSellable(tgtID64, ware, true)
                    C.SetContainerSellLimitOverride(tgtID64, ware, 0)
                    nSell = nSell + 1
                    log(string.format("  sell-managed %s: sellable=true Limit=0 (Loop regelt NPC-Zugriff)", tostring(ware)))
                elseif src.sell.ownRule and not src.sell.dnRule then
                    -- User rule: copy 1:1 (e.g. "sell to all")
                    C.SetContainerWareIsSellable(tgtID64, ware, src.sell.allowed)
                    if src.sell.allowed then
                        local refLimit = (tgt.storageLimit > 0) and tgt.storageLimit or tgtCap
                        local newLimit
                        if src.sell.override then
                            -- The player set an EXPLICIT sell limit on the ref DC.
                            -- That counts 1:1 -- it is NOT clamped up to the min-
                            -- fill. (Whoever deliberately wants to sell lower may do so
                            -- with "sell to all" too.)
                            newLimit = math.max(math.floor(src.sell.limitPct * refLimit / 100.0), 0)
                        else
                            -- NO explicit limit set -> protective default: global
                            -- min-fill as a reserve that is NOT sold to NPCs.
                            -- Prevents a "sell to all" ware without a limit from being
                            -- sold down to 0.
                            newLimit = math.floor((prioMinPct or 0) * refLimit)
                        end
                        -- Validation log: shows whether the explicit limit or the min-fill
                        -- default applied (runs only for wares with their own sell rule).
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
                    -- mgSell wares are already handled above -> here only non-
                    -- managed: take over the player rule 1:1.
                    C.SetContainerTradeRule(tgtID64, src.sell.rule, "sell", ware, true)
                else
                    -- Mod handles it: NO sell offer (ware stays in the network)
                    -- Freighters fetch the ware via internal trade directly from storage
                    C.SetContainerWareIsSellable(tgtID64, ware, true)
                    if tgt.storageLimit > 0 then
                        -- Sell limit at 0 = "sell when more than 0 present" -> all ware sellable
                        -- With "Trade only with own", NPCs do not touch it, only player freighters
                        C.SetContainerSellLimitOverride(tgtID64, ware, 0)
                        nSell = nSell + 1
                    end
                    -- Sell TradeRule: normally let the global station rule apply.
                    -- FIX (stale open sell rule): This ware is mod-managed and is
                    -- NOT tended by the 60s rule loop (not in mgSell). If it still carries
                    -- its OWN per-ware sell rule, that stems from an earlier config
                    -- (sell_pct was once >0 -> the loop had switched it to OPEN) and
                    -- is never reset afterward -> NPCs buy the ware permanently.
                    -- Reproduced: advancedelectronics stayed at "No restriction" on ONE DC.
                    -- Reset to the CLOSED rule (value=true, exactly like the loop on closing,
                    -- :SetContainerTradeRule closedSellId "sell" -- NOT the value=false clear,
                    -- which per the buy-branch comment formerly blocked own ships).
                    -- Only switch if a genuinely differing own rule is present
                    -- (no FFI spam; after the first reset it is a no-op).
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

    -- Lower bound also for target-own wares without a ref counterpart (mining output etc.):
    -- secure at least the current stock as the storage target.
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
-- Source data cache: collectWareData(refDC) is expensive (all wares of the station).
-- Since MD now sends N Lua events per sync cycle (1 per target DC), without a cache
-- we would re-analyze the same ref DC N times. The cache is invalidated when
-- 5s have passed without a new sync request OR the ref ID changes.
-- ─────────────────────────────────────────────────────────────────────────────
local srcCache = { id64 = 0, data = nil, t = 0 }
local function getSourceData(pid, refID64)
    local now = GetCurRealTime and GetCurRealTime() or 0
    if srcCache.id64 == refID64 and srcCache.data and (now - srcCache.t) < 5 then
        return srcCache.data
    end
    srcCache.data = collectWareData(refID64)
    srcCache.id64 = refID64
    srcCache.t    = now
    -- Tell DN's own per-ware rules apart from player rules (see loadOwnedRules).
    if srcCache.data then
        local _, owned = loadOwnedRules(pid, refID64)
        for ware, w in pairs(srcCache.data.wareMap) do
            local s, b = owned[ware .. "|S"], owned[ware .. "|B"]
            w.sell.dnRule = s ~= nil and sameRule(s, w.sell.rule)
            w.buy.dnRule  = b ~= nil and sameRule(b, w.buy.rule)
        end
    end
    return srcCache.data
end

-- ─────────────────────────────────────────────────────────────────────────────
-- Apply fixed prices to a DC (mod-managed buy/sell prices).
-- MD has pre-computed the target price per NetTrade ware and stored it under
-- player.entity.$DN_ManagedPrices (string-keyed -> bridge-safe).
-- Here the buy/sell price override is set per DC.
--   set_buy/set_sell = which side should be set
--   buy/sell         = target price (per unit)
-- If the feature is off -> do nothing (existing overrides remain).
-- ─────────────────────────────────────────────────────────────────────────────
-- localPrices: optional price table valid only for THIS DC (same
-- format as $DN_ManagedPrices). If it is set (DC marked with $dn_local_prices
-- -> "Own reach only"), it is used EXCLUSIVELY; there
-- is NO fallback to the network-wide price. Wares without a local NPC are missing
-- in the table and therefore get no override.
-- IMPORTANT (FFI): set/clear price overrides via the exe-injected BARE globals
-- (SetContainerWarePriceOverride / ClearContainerWarePriceOverride), like
-- the vanilla station menu -- NOT via ffi.C.*: the raw C variant is
-- "restricted" (protected UI mode since X4 7.5) and throws "Access to FFI function ...
-- is restricted!". Both set only the price of THIS station (DC), never the market.
-- release: DC is being removed -> clear all our overrides, set nothing.
local function applyManagedPrices(pid, tgtID64, localPrices, release)
    local dcKey = stationKey(tgtID64)

    -- Overrides of this DC that we last set -- persistent blackboard map
    -- (survives save/load, analogous to $dn_saved_limit_locks). So that when
    -- deactivating the fixed-price switch OR when a ware drops out of the network
    -- EXACTLY our overrides get removed again, without touching foreign prices
    -- set manually by the player. Non-numeric keys (stationKey, "ware|B")
    -- -> safe from the blackboard integer-key conversion.
    --   $dn_saved_price_overrides = { [stationKey] = { ["ware|B"]=true, ["ware|S"]=true } }
    local allPrev = loadStationTable(pid, "$dn_saved_price_overrides")
    local prev = allPrev[dcKey]
    if type(prev) ~= "table" then prev = {} end

    -- Determine target state: with fixed prices deactivated (or an unusable
    -- table), desired is empty -> the reconcile removes all our overrides.
    -- flag == nil means: MD has NOT yet mirrored the state for this cycle.
    -- Then do NOTHING (neither set nor clear) -- otherwise a
    -- nil flag would be treated like "deactivated" and all overrides wrongly removed.
    local flag = GetNPCBlackboard(pid, "$dn_manage_prices")
    if flag == nil and not release then return end
    local enabled = not release and (flag == 1 or flag == true)
    local isLocal = (type(localPrices) == "table")
    local desired = {}   -- ["ware|B"/"ware|S"] = price
    if enabled then
        local mp = isLocal and localPrices or GetNPCBlackboard(pid, "$DN_ManagedPrices")
        if type(mp) == "table" then
            for ware, e in pairs(mp) do
                if type(e) == "table" then
                    -- Outer key = ware-ID string (possibly $-prefix from the bridge).
                    -- set_buy/set_sell arrive as 0/1 (number) -- in Lua 0 is TRUTHY,
                    -- hence check explicitly for 1/true.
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
    -- 1) Remove what we set earlier and is now no longer desired.
    --    Only clear if we know the target state for sure: either explicitly
    --    DEACTIVATED (real off -> remove everything), or ACTIVE with a non-empty
    --    desired (real data -> remove outdated wares). An empty desired while
    --    ACTIVE usually means "table (still) empty this cycle" -> do NOT clear
    --    (prevents flicker while MD is just rebuilding the prices).
    --    A local table is complete when it arrives, so empty means "no NPC in range".
    local doClears = (not enabled) or isLocal or (next(desired) ~= nil)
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
    -- 2) Set/update the desired overrides.
    local now = {}
    for key, price in pairs(desired) do
        local ware, side = key:match("^(.-)|([BS])$")
        if ware and pcall(function() SetContainerWarePriceOverride(tgtID64, ware, side == "B", price) end) then
            now[key] = true
            nSet = nSet + 1
        end
    end

    -- Persist tracking ONLY in an authoritative state (doClears); with a
    -- transiently empty desired (not doClears) prev stays untouched, otherwise
    -- the tracking info would be lost and a later clear would be impossible.
    -- (remove empty DC entries -> keep the map lean.)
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
-- NetTrade NPC-rule loop (stage 2b) - switch state per DC/ware.
-- The OPEN/CLOSED rule IDs are NO longer captured from the ref DC (there usually
-- nothing is "open", so formerly id=1 = CLOSED wrongly came out everywhere). Instead
-- (vanilla semantics verified from menu_map.lua):
--   OPEN   = "No restriction" = dropdown ID -1, value=true (NPCs allowed).
--   CLOSED = station-default rule of the target DC (usually "Trade only with own"),
--           determined live via GetContainerTradeRuleID(dc, type, ""), value=true.
--           Own ships keep trading under it, NPCs are blocked.
--   trSellApplied / trBuyApplied  "dcID|ware" -> last SET rule ID.
--     (No longer just bool! If the player changes the configured OPEN/CLOSED rule,
--      the cache value deviates from the new target ID -> the rule is switched
--      again, even though the OPEN/CLOSED state itself stayed unchanged.)
--   trStationApplied              "dcID|type" -> last set station-default
--     rule ID (ware=""). Set per DC in the sync to the configured CLOSED rule,
--     so ALL DCs (and all wares not explicitly switched, as a
--     default inheritance) carry the desired CLOSED rule.
-- ─────────────────────────────────────────────────────────────────────────────
local trSellApplied    = {}
local trBuyApplied     = {}
local trStationApplied = {}

-- From the blackboard maps (filled by the rule loop) derive the set of wares
-- managed by the loop (sell_pct/buy_pct > 0). The loop manages these wares
-- regarding NPC access; sync must therefore NO longer fixedly override their rule.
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
-- Configured trade-rule IDs (NetTrade tab dropdowns).
-- Lua-own, persistent blackboard keys on the player entity:
--   $dn_saved_tr_open_rule   = TradeRuleID for the OPEN state (default -1
--                              = "No restriction", NPCs may trade)
--   $dn_saved_tr_closed_rule = TradeRuleID for the CLOSED state (default nil ->
--                              station-default/fallback 1 = "Trade only with own")
-- Set by the NetTrade tab and read here (sync, rule loop, DC assignment).
-- Defined BEFORE onSyncRequest so that it sees them as an upvalue.
-- ============================================================
local function getOpenRuleId(pid)
    local v = tonumber(GetNPCBlackboard(pid, "$dn_saved_tr_open_rule"))
    if v == nil then return -1 end
    return v
end
-- nil if the player has not chosen a CLOSED rule (-> caller falls back to the
-- station-default rule, as before).
local function getClosedRuleId(pid)
    return tonumber(GetNPCBlackboard(pid, "$dn_saved_tr_closed_rule"))
end

-- ============================================================
-- Ensure the default CLOSED trade rule "Trade only with own"
-- ------------------------------------------------------------
-- On a fresh save maybe only "No restriction" exists
-- (ID -1). The rule needed for the CLOSED state (block NPC trade, allow own
-- ships) would otherwise have to be created by the player by hand. The same FFI as the
-- vanilla menu (menu_playerinfo: C.CreateTradeRule) creates it automatically.
-- Semantics exactly like the stored vanilla "Trade only with own":
-- whitelist = {"player"} -> only the own faction may trade (NPCs blocked,
-- own freighters still allowed). cdef defensively via pcall (struct/functions
-- are already declared globally by the vanilla menu).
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

-- All existing player TradeRule IDs.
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

-- Read the name of a TradeRule (nil on error). Per the vanilla pattern
-- (menu_playerinfo l.1312) the faction buffer must be pre-sized appropriately.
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

-- Finds an already existing rule of the same name or creates it.
-- Return: TradeRuleID (>0) or 0 if not possible.
local function ensureClosedTradeRule()
    for _, id in ipairs(listAllTradeRuleIds()) do
        if id and id > 0 and tradeRuleName(id) == DN_CLOSED_RULE_NAME then
            return id
        end
    end
    local newid = 0
    pcall(function()
        local info = ffi.new("TradeRuleInfo")
        -- C-string buffers stay in scope until the synchronous CreateTradeRule call.
        local nm  = ffi.new("char[?]", #DN_CLOSED_RULE_NAME + 1); ffi.copy(nm, DN_CLOSED_RULE_NAME)
        local pf  = ffi.new("char[?]", 7); ffi.copy(pf, "player")
        local fac = ffi.new("const char*[1]"); fac[0] = pf
        info.name        = nm
        info.iswhitelist = true     -- Whitelist: ONLY listed factions allowed
        info.numfactions = 1
        info.factions    = fac      -- {"player"} -> own ships allowed, NPCs blocked
        newid = tonumber(C.CreateTradeRule(info)) or 0
    end)
    if newid and newid > 0 then
        log("[tr] Default-Handelsregel '" .. DN_CLOSED_RULE_NAME .. "' angelegt, ID=" .. tostring(newid))
    end
    return newid or 0
end

-- Session cache + lazy persistence. Returns the CLOSED-default rule ID. Only if the
-- player has chosen NO CLOSED rule ($dn_saved_tr_closed_rule unset) is the
-- rule created/found and persisted ONCE as the default (the NetTrade tab
-- then shows it; the player can still change it freely).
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

-- Resolve the CLOSED rule ID for a concrete station/rule side: prefers the
-- configured rule, else the current station-default rule, else the
-- default rule to be ensured ("Trade only with own", fallback 1).
local function resolveClosedRuleId(pid, id64, ruletype)
    local cfg = getClosedRuleId(pid)
    if cfg ~= nil then return cfg end
    local rid = 0
    pcall(function() rid = tonumber(C.GetContainerTradeRuleID(id64, ruletype, "")) or 0 end)
    if rid == nil or rid == 0 then
        -- No configured value and no station-default rule set
        -- (fresh save) -> ensure/create the default rule.
        local ensured = getEnsuredClosedRuleId(pid)
        rid = (ensured and ensured > 0) and ensured or 1
    end
    return rid
end

-- Sets the station-default trade rule (ware="") of a DC to the configured
-- CLOSED rule -- for buy AND sell. So EVERY ware not explicitly switched inherits
-- this rule as the default and ALL DCs uniformly carry the desired CLOSED rule.
-- Only switch on change (trStationApplied cache) to avoid FFI spam.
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

-- Event handler
-- MD pattern (analogous to the collector loop): one own event per target DC.
-- Job content: { $ref=refDC, $tgt=targetDC, $prio=0|1 }. No more list passing
-- -- all values are atomic component refs/numbers that go reliably through
-- the MD->Lua bridge.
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

    -- seq can be number/string with or without $-prefix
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
    -- Optional per-DC fixed-price table (DC with "Own reach only").
    local localPrices = job["$LocalPrices"] or job.LocalPrices

    -- Clean up this job (leave other jobs untouched)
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

    -- Prio thresholds
    local prioMinPct = 0.20
    local prioMaxPct = 0.80
    local pmin = GetNPCBlackboard(pid, "$dn_prio_min_pct")
    local pmax = GetNPCBlackboard(pid, "$dn_prio_max_pct")
    if type(pmin) == "number" then prioMinPct = pmin end
    if type(pmax) == "number" then prioMaxPct = pmax end

    -- Sector ware bans (globally toggleable): MD mirrors the flag into the
    -- blackboard. From it, syncDC determines the police faction per DC and
    -- suppresses buy/storage for wares illegal there.
    local respectBans = (tonumber(GetNPCBlackboard(pid, "$dn_respect_sector_bans")) == 1)

    local srcData = getSourceData(pid, refID64)
    if not srcData then
        log("Job #" .. tostring(seq) .. ": Ref-DC " .. tostring(refID64) .. " nicht lesbar")
        return
    end

    -- Determine the wares managed by the NPC-rule loop -- so that sync does NOT
    -- fixedly set their per-ware TradeRule (the loop is the sole owner).
    local mgSell, mgBuy = trManagedWareSets(pid)

    -- CLOSED rule (station default) of this target DC for the sell type. Passed to syncDC
    -- so that orphaned per-ware sell rules of non-managed wares
    -- (former sell_pct>0, never reset) are set back to CLOSED.
    local closedSellId = resolveClosedRuleId(pid, tgtID64, "sell")

    -- Local storage-limit locks of THIS target DC (NetTrade tab, item: per-ware
    -- override). Lua-own persistent blackboard table, keyed by station ID
    -- with "dc" prefix (numeric string keys would be converted by X4 during the
    -- blackboard round-trip into integer keys -> reading with tostring(id) returns nil):
    --   $dn_saved_limit_locks = { [stationKey] = { [wareId] = true } }
    -- For locked wares syncDC skips the cargo-bay allocation.
    local tgtLocks = loadStationTable(pid, "$dn_saved_limit_locks")[stationKey(tgtID64)]

    local isPrioDC = (prioFlag == 1) or (prioFlag == true)
    log(string.format("Job #%s: %s -> %s%s (%d Quell-Waren)",
        tostring(seq), tostring(refID64), tostring(tgtID64),
        isPrioDC and " [PRIO]" or "", #srcData.wares))

    local r = syncDC(srcData, tgtID64, isPrioDC, prioMinPct, prioMaxPct, mgSell, mgBuy, tgtLocks, closedSellId, respectBans)
    log(string.format("Job #%s fertig: +%d Waren, %d Kauf-Limits, %d Frachtraum-Overrides",
        tostring(seq), r.added, r.buy, r.overrides or 0))

    -- Apply fixed prices (mod-managed prices) to this DC. If the job carries a
    -- local price table (DC with "Own reach only"), exclusively
    -- that is used -- otherwise the network-wide $DN_ManagedPrices.
    applyManagedPrices(pid, tgtID64, localPrices)

    -- NOTE: NO more forced setting of the station-default trade rule.
    -- Forcing it (commit 016c541, SetContainerTradeRule on the BUY default)
    -- breaks the DC's buy offer for own ships: find_buy_offer at the target
    -- then returns null (dominant in the log 'buyoffer=OK selloffer=NULL'), no DC
    -- is supplied anymore. The working baseline 8fb3576 does NOT set the default
    -- -- the rule set by the player ("Trade only with own") remains,
    -- and the TradeRule loop only switches configured wares above the
    -- threshold to OPEN per ware. This also matches the desired logic:
    -- the mod changes trade rules ONLY for configured wares.
    -- applyStationDefaultRule(pid, tgtID64)  -- intentionally deactivated
end

-- ============================================================
-- DN.SetTradePolicy - sets "Trade only with own" (or the configured
-- CLOSED rule) on a DC station.
-- IMPORTANT: SetContainerNPCTrade is an FFI-RESTRICTED function (mods may not
-- call it: "Access to FFI function 'SetContainerNPCTrade' is
-- restricted!"). Instead use the NON-restricted SetContainerTradeRule
-- (this is also how the vanilla map menu does it, menu.dropdownTradeRule): set the
-- station level (empty ware string "") for buy AND sell to the CLOSED rule.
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
-- DN.AutoConfigure - smart defaults for a (ref) DC.
--
-- Expects in the blackboard player.entity.$DN_AutoConfigRequest =
--   table[
--     $station = <stationref>,
--     $maxPct  = <float, default 0.15>,
--     $wares   = table[ <wareid> = table[$prod=N, $cons=N], ... ]
--   ]
--
-- Steps per transport group (solid/liquid/container):
--   1. Collect the list of wares in this group (transport match)
--   2. Compute weight per ware: 1 + prod*2 + max(0,prod-cons)*3
--   3. Normalize weights into volume shares
--   4. Cap shares at maxPct
--   5. Compute amount allocation per ware (volume / ware volume)
--   6. Enable buy/sell, set stock limit, buy limit to stock limit,
--      sell limit to 0 (mod-managed external distribution).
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
    -- Minimum storage target per ware in m3 (~1 S-freighter load). Applies only if
    -- the transport group still has room (capped at the per-ware cap).
    local minVol    = req.minVol    or req["$minVol"] or 5000
    -- Demand reserve factor: wares with their own consumer get demandFactor times
    -- as much reserved storage vs. equally-produced wares without a consumer.
    local demandFactor = req.demandFactor or req["$demandFactor"] or 2.0
    local wares     = req.wares     or req["$wares"]
    -- Mode: 0=economy only, 1=+drone tag, 2=all wares
    local mode      = req.mode      or req["$mode"]
    if type(mode) ~= "number" then
        -- Backward compat: old $allWares flag (boolean)
        local legacy = req.allWares or req["$allWares"]
        if legacy == true then mode = 2 else mode = 1 end
    end
    if not station or type(wares) ~= "table" then
        log("AutoConfig: ungueltige Request-Struktur")
        return
    end

    local stID64 = toID64(station)
    if stID64 == 0 then log("AutoConfig: station ID = 0") return end

    -- Cargo capacities of the target station (per transport type, in m3)
    local caps = getCargoCapacities(stID64)
    -- Current stock per ware (for the lower bound: storage target >= stock).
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
    -- Extend the ware set via C.GetWares (tag-based).
    --
    -- Exclusion tags filter out station modules, shipbuilding wares and inventory items
    -- that are tagged but not to be stocked in the DC:
    --   buildmodule  -> station-module wares (module_arg_prod_*, etc.)
    --   ship         -> ship-hull wares
    --   inventory    -> inventory items (player inventory)
    --   missiononly  -> wares that occur only in missions
    --   noplayerblueprint -> wares without the player's blueprint
    --
    -- Default mode: only 'drone' tag (drones for stations).
    --   Components + research material come via MD build tasks (see DN_Auto_Configure)
    --   automatically into the statistics when the player has active builds/research.
    --
    -- All-wares mode: complete catalog without modules/ships/inventory.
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
        local nb = addWaresFromTag("stationbuilding")
        log("AutoConfig: +" .. nd .. " Drohnen + " .. nb .. " Bau-Komponenten")
    elseif mode == 1 then
        local nd = addWaresFromTag("drone")
        log("AutoConfig: +" .. nd .. " Drohnen-Waren (Bauteile/Forschung via MD-Buildtasks)")
    else
        log("AutoConfig: Nur Wirtschaft (keine Tag-Erweiterung)")
    end

    -- ──────────────────────────────────────────────────────
    -- Stale cleanup: fetch existing tradewares of the station and
    -- remove all that are not in the new target set via RemoveTradeWare.
    -- Fixes the case that a previous "all wares" run left wares
    -- that are now no longer desired.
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
    -- 1. Group wares by transport type + ware-volume lookup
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
            -- Weight scales with production; wares WITH their own consumer
            -- get demandFactor times as much reserved storage as an equally-
            -- produced ware WITHOUT a consumer (default 2). Replaces the former
            -- surplus bonus, which did the opposite.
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
    -- 2. Compute allocation per group
    -- ──────────────────────────────────────────────────────
    local nApplied, nOvr = 0, 0
    local grouped = {}   -- wares that already got a storage target per group
    for transport, list in pairs(groups) do
        local groupCap = caps[transport] or 0
        if groupCap > 0 and #list > 0 then
            -- Per-ware capacity share by transport type:
            --   Solid (often 3-4 wares): FIXED 50% per ware
            --   Liquid (often 2-3 wares): FIXED 60% per ware
            --   Container (many wares): weighted distribution, capped at maxPct
            -- Rationale: with few wares a small maxPct (e.g. 20%)
            -- would never allow 100% occupancy. Fixed, overlapping shares per ware
            -- allow each ware to get enough room (X4 divides it physically).
            if transport == "solid" or transport == "liquid" then
                local frac = (transport == "solid") and 0.5 or 0.6
                for _, e in ipairs(list) do
                    e.allocVol = groupCap * frac
                    e.capVol   = groupCap * frac   -- per-ware cap (= min-floor upper bound)
                end
            else
                local sumW = 0
                for _, e in ipairs(list) do sumW = sumW + e.weight end
                if sumW <= 0 then sumW = 1 end
                local capVol = groupCap * maxPct  -- max volume per ware in m3

                -- 1st pass: raw volume shares with cap
                local usedVol = 0
                for _, e in ipairs(list) do
                    local share = (e.weight / sumW) * groupCap
                    if share > capVol then share = capVol end
                    e.allocVol = share
                    e.capVol   = capVol   -- per-ware cap (= min-floor upper bound)
                    usedVol = usedVol + share
                end

                -- 2nd pass: distribute remaining capacity to not-yet-capped wares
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

            -- 3. Apply: wrap each FFI call INDIVIDUALLY in pcall. The storage
            --    allocation (cargo-bay allocation) is now SET via StockLimitOverride
            --    (works in the UI-Lua context). BuyLimit additionally remains
            --    for the dynamic demand-based distribution.
            for _, e in ipairs(list) do
                -- Allocation per ware = maximum of four lower bounds:
                --   1. Weight allocation (allocVol) -- for every ware that the
                --      player economy touches as a PRODUCER *or* CONSUMER.
                --      Surplus products (prod>0, cons==0) are the main freight
                --      of the network; formerly they fell back to stockFloor and
                --      stayed at the factory (chicken-and-egg: limit~stock -> no
                --      collection -> stock does not grow -> factory stops).
                --   2. Min-floor (~1 S-freighter load in m3), capped at the
                --      group's per-ware cap -> applies only "when there is room".
                --   3. Current stock + 2% (otherwise the ware sits > 100%).
                --   4. Hard min 1.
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
                -- Explicitly set the cargo-bay allocation (= storage target per ware)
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

    -- Final pass: every ware with current stock that was NOT grouped in the
    -- auto config (e.g. mining output like ice/nividium) gets at least
    -- a storage target = stock, so nothing sits above 100% / gets "lost".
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
-- DN.CalcDemand - computes "time-to-empty"-based demand of a factory.
--
-- Per job (MD sends 1 event per player factory with a unique seq):
--   Input (blackboard player.entity.$DN_DemandJobs[seq]):
--     $factory     player station with input demand
--     $wares       table[ware = cargo_count]  (input wares + current stock)
--     $buffer_sec  seconds of reach that counts as "storage full" (default 1800)
--
--   Computation per ware:
--     cons_per_h  = GetContainerWareConsumption(factory, ware)
--     tte_sec     = cargo_count / cons_per_h * 3600
--     fill_equiv  = clamp(tte_sec / buffer_sec, 0, 1)
--
--   Output (blackboard, 4 PARALLEL SCALAR lists, 1 row = 1 demand):
--     $DN_DR_seq[i]   seq as string (MD re-associates factory via $DN_DemandFac['f'+seq])
--     $DN_DR_facid[i] factory ID64 as string (diagnostics/logging only)
--     $DN_DR_ware[i]  ware ID as string
--     $DN_DR_fe[i]    fill_equiv (number, < 1.0)
--   NOTE: return NO component ref and NO nested table
--   -- component refs do not survive Lua->MD, and string keys of a table nested in a
--   list are not readable on the MD side. Only scalars.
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

    -- Clean up job slot (others untouched)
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
            -- IMPORTANT: ignorestate=TRUE returns the DESIGNED consumption rate,
            -- even if the factory is currently not producing (e.g. because an
            -- input is missing). Otherwise the chicken-and-egg effect arises:
            -- factory has 0 energy cells -> production stopped -> cons=0 ->
            -- we register no demand -> no energy cells are
            -- prio-supplied -> factory stays empty.
            --
            -- Fallback to ignorestate=false only if ignorestate=true returns an
            -- obviously wrong value (very rare, defensive).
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
                -- cons is per hour -> time_to_empty in seconds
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
    -- OUTPUT as 4 PARALLEL SCALAR LISTS (1..n), NOT as a list
    -- of tables.
    --
    -- REASON (hard-won): A Lua table nested in a LIST
    -- does NOT expose its string keys to MD.
    -- I.e. MD could never read `$DN_DemandResults.{i}.$seq`
    -- (`$dres.$seq?` was false for all entries -> all 17
    -- results were discarded). Scalars (strings/numbers) in a
    -- list, by contrast, survive the Lua->MD round-trip reliably
    -- (the .count conversion was already correct).
    --
    -- Each ROW i is exactly ONE (factory, ware) demand:
    --   $DN_DR_seq[i]   seq as string  (MD: factory via $DN_DemandFac['f'+seq])
    --   $DN_DR_facid[i] factory ID64 as string (diagnostics only)
    --   $DN_DR_ware[i]  ware ID as string
    --   $DN_DR_fe[i]    fill_equiv (number, < 1.0)
    -- MD groups the rows seq-wise into $dn_factory_demand[factory][ware]=fe.
    -- ============================================================
    local L_seq  = GetNPCBlackboard(pid, "$DN_DR_seq")
    local L_fac  = GetNPCBlackboard(pid, "$DN_DR_facid")
    local L_ware = GetNPCBlackboard(pid, "$DN_DR_ware")
    local L_fe   = GetNPCBlackboard(pid, "$DN_DR_fe")
    if type(L_seq)  ~= "table" then L_seq  = {} end
    if type(L_fac)  ~= "table" then L_fac  = {} end
    if type(L_ware) ~= "table" then L_ware = {} end
    if type(L_fe)   ~= "table" then L_fe   = {} end

    -- seq as STRING in the format 'f'+integer: must EXACTLY match the MD-side
    -- ('f' + $dseq) in $dn_demand_seq_list (propagate matches by
    -- string comparison). math.floor removes any float ambiguity
    -- (2476 vs 2476.0), so that "f2476" == "f2476".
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
-- NetTrade NPC-rule loop (option 1) - handler
-- ─────────────────────────────────────────────────────────────────────────────
-- MD (DN_Do_TradeRules) sends a DN.TradeRules event per DC (job with an atomic
-- DC ref). Shared config lies in the blackboard:
--   $DN_TR_SellPct.{ware} / $DN_TR_BuyPct.{ware} / $DN_TR_NetFill.{ware}
--                                  = PARALLEL SCALAR maps (ware -> number). Nested
--                                    tables do NOT survive the bridge, scalars do.
--   $DN_TR_BufferM3                = buffer in m3 (S/M/L -> 2000/10000/30000)
--   $DN_TR_MinFill                 = global min-fill (0..1)
--
-- Per (DC, ware) the TARGET decision is computed:
--   SELL open: net_fill >= sell_pct  AND  (stock - outgoing reservations)
--               >= sell_pct*storage_target + buffer_units
--   BUY  open: net_fill < buy_pct    AND  (stock + incoming reservations)
--               < buy_pct*storage_target        (NO buffer)
-- One-off orders are NOT part of this loop (only own surplus traders, phase 0).
--
-- STAGE 2b: computes the TARGET decision AND switches the per-ware TradeRule
-- (SetContainerTradeRule) -- OPEN via "No restriction" (ID -1, value=true),
-- CLOSED via station-default rule of the DC (value=true). Only on state change.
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

    -- Clean up only this job slot (leave other jobs untouched)
    jobs[seq] = nil
    if type(seq) == "number" then jobs["$" .. seq] = nil; jobs[tostring(seq)] = nil end
    SetNPCBlackboard(pid, "$DN_TR_Jobs", jobs)

    local tgtDC = job["$tgt"] or job.tgt
    local tgtID64 = toID64(tgtDC)
    if tgtID64 == 0 then log("[tr] Job seq=" .. tostring(seq) .. " ungueltige DC-ID"); return end

    local sellMap = GetNPCBlackboard(pid, "$DN_TR_SellPct")
    if type(sellMap) ~= "table" then sellMap = {} end   -- no ware managed (any more)
    local buyMap  = GetNPCBlackboard(pid, "$DN_TR_BuyPct")
    local fillMap = GetNPCBlackboard(pid, "$DN_TR_NetFill")
    if type(buyMap)  ~= "table" then buyMap  = {} end
    if type(fillMap) ~= "table" then fillMap = {} end
    local bufferM3 = tonumber(GetNPCBlackboard(pid, "$DN_TR_BufferM3")) or 10000

    -- Parallel-map lookup: key arrives sometimes with, sometimes without '$'-prefix (§29).
    local function mapGet(m, ware, wareid)
        return m[ware] or m["$" .. wareid] or m[wareid]
    end

    -- Read the DC's cargo stock once (like loadSingleWare)
    local cargo = nil
    pcall(function()
        cargo = GetComponentData(ConvertStringToLuaID(tostring(tgtID64)), "cargo")
    end)
    if type(cargo) ~= "table" then cargo = {} end

    -- ── Rule IDs for OPEN/CLOSED (vanilla semantics, verified from menu_map.lua) ──
    -- OPEN   = "No restriction" (Aucune restriction) = dropdown ID -1, value=true.
    --          NPCs (all factions) may trade.
    -- CLOSED = station-default rule of the target DC (usually "Trade only with own"),
    --          set EXPLICITLY via value=true -- own ships keep trading, NPCs closed.
    -- GetContainerTradeRuleID(dc, type, "") returns the STATION level (independent
    -- of per-ware overrides). 0 == "no restriction" (would be open) -> fall back to 1
    -- ("Trade only with own") so that CLOSED really closes.
    -- OPEN/CLOSED rules honor the dropdowns configured in the NetTrade tab:
    --   OPEN   = $dn_saved_tr_open_rule   (default -1 = "No restriction")
    --   CLOSED = $dn_saved_tr_closed_rule (else station-default fallback, see below)
    local OPEN_RULE    = getOpenRuleId(pid)
    local closedSellId = resolveClosedRuleId(pid, tgtID64, "sell")
    local closedBuyId  = resolveClosedRuleId(pid, tgtID64, "buy")

    local allOwned, owned = loadOwnedRules(pid, tgtID64)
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
            -- Storage target (storage allocation) of the DC. GetContainerStockLimit returns
            -- 0 for DCs -- the proven GetWareProductionLimit (as in syncDC too)
            -- gives the real ware storage target. Without a correct target both the
            -- sell floor (sell_pct*target) and the WHOLE buy gate (buy_pct*target) would be dead.
            local target = 0
            if type(GetWareProductionLimit) == "function" then
                pcall(function() target = GetWareProductionLimit(tgtID64, wareid) or 0 end)
            end
            if target == 0 then
                pcall(function() target = C.GetContainerStockLimit(tgtID64, wareid) or 0 end)
            end

            -- Reservations of planned transfers. NOTE: GetWareReservationsForWare
            -- ignores the buy bool and ALWAYS returns the total reservation (in-game
            -- verified: out==in in all rows). We therefore read ONE value and
            -- use it conservatively: subtract from the sell stock, add to the buy stock.
            local res = 0
            pcall(function() res = tonumber(C.GetWareReservationsForWare(tgtID64, wareid, false)) or 0 end)

            -- SELL: network must want to sell AND local stock (minus
            -- reservations) must reach threshold + buffer.
            local sellOpen = false
            if sellPct > 0 and netFill >= sellPct then
                local sellThreshUnits = sellPct * target
                if (stock - res) >= (sellThreshUnits + bufferUnits) then sellOpen = true end
            end
            -- BUY: network below threshold AND local stock (plus
            -- reservations) still below target. NO buffer.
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

            -- ── Switch rule (stage 2b) ──
            -- OPEN   = OPEN_RULE (-1, "No restriction"), value=true -> NPCs allowed.
            -- CLOSED = closedSellId/closedBuyId (station default of the DC), value=true --
            --          own ships keep trading, NPCs blocked. Only switch on state
            --          change (module cache) to avoid FFI spam.
            local key = tostring(tgtID64) .. "|" .. wareid
            if sellPct > 0 then
                -- Cache the target rule ID instead of just OPEN/CLOSED: if the
                -- configured CLOSED rule (dropdown) changes, the cache deviates -> set anew.
                local rid = sellOpen and OPEN_RULE or closedSellId
                if trSellApplied[key] ~= rid then
                    if pcall(function() C.SetContainerTradeRule(tgtID64, rid, "sell", wareid, true) end) then
                        trSellApplied[key] = rid
                        owned[wareid .. "|S"] = rid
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
                        owned[wareid .. "|B"] = rid
                        nFlip = nFlip + 1
                        log(string.format("[tr] FLIP DC %s %s buy -> %s (ruleID=%s)",
                            tostring(tgtID64), tostring(wareid),
                            buyOpen and "OFFEN" or "ZU", tostring(rid)))
                    end
                end
            end
        end
    end
    closeUnmanagedRules(tgtID64, owned, "S", "sell", trSellApplied,
        function(w) return (tonumber(mapGet(sellMap, w, w)) or 0) > 0 end, closedSellId)
    closeUnmanagedRules(tgtID64, owned, "B", "buy", trBuyApplied,
        function(w) return (tonumber(mapGet(buyMap, w, w)) or 0) > 0 end, closedBuyId)
    SetNPCBlackboard(pid, "$dn_saved_tr_owned", allOwned)
    log(string.format("[tr] DC %s: %d Ware(n) ausgewertet, %d Regel-Schaltung(en).",
        tostring(tgtID64), nWould, nFlip))
end

RegisterEvent("DN.Sync", onSyncRequest)
-- DN.ReleaseDC - station is no longer a DC: remove the fixed prices DN set and close
-- the per-ware rules DN opened. Limits and the station rule stay as they are.
local function onReleaseDC()
    local pid = getPlayerId()
    if pid == 0 then return end
    local station = GetNPCBlackboard(pid, "$dn_release_station")
    SetNPCBlackboard(pid, "$dn_release_station", nil)
    local id64 = station and toID64(station) or 0
    if id64 == 0 then log("ReleaseDC: invalid station"); return end

    applyManagedPrices(pid, id64, nil, true)
    local allOwned, owned, dcKey = loadOwnedRules(pid, id64)
    local function noneManaged() return false end
    closeUnmanagedRules(id64, owned, "S", "sell", trSellApplied, noneManaged, resolveClosedRuleId(pid, id64, "sell"))
    closeUnmanagedRules(id64, owned, "B", "buy",  trBuyApplied,  noneManaged, resolveClosedRuleId(pid, id64, "buy"))
    allOwned[dcKey] = nil
    SetNPCBlackboard(pid, "$dn_saved_tr_owned", allOwned)
    log("ReleaseDC: prices and rules released for " .. tostring(id64))
end
RegisterEvent("DN.ReleaseDC",      onReleaseDC)
RegisterEvent("DN.SetTradePolicy", onSetTradePolicy)
RegisterEvent("DN.AutoConfigure",  onAutoConfigure)
RegisterEvent("DN.CalcDemand",     onCalcDemand)
RegisterEvent("DN.TradeRules",     onTradeRules)
log("dn_sync.lua geladen.")
