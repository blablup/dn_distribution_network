# Getting Started

This guide walks you through setting up Distribution Network for the first time.

---

## Prerequisites

- **sn_mod_support_apis** must be active (Steam Workshop ID `2042901274`).
- The mod works on any existing save — no new game required.

---

## Step 1 — Set your Reference DC

Right-click the station you want to use as your main warehouse and choose (once a
Reference DC exists, the action is only offered on stations that are already a DC):

> **Custom Actions → Distribution Network → DN: Set as Reference DC**

![Interact menu showing Distribution Network sub-menu](img/interact-menu.png)

This station becomes your *master template*. All other DCs will inherit their
trade settings from it. It is automatically marked as a DC as well.

---

## Step 2 — Configure the Reference DC's trade settings

On the next sync cycle these settings are **scaled and copied** to every other DC:

- **Storage allocation** per ware (Network Trade tab or vanilla UI).
- Wares with their **own per-ware trade rule** (e.g. *No restrictions*), including
  their buy/sell switches and limits.
- The **Network Trade** thresholds.

All other wares are managed by the mod for internal distribution: always buyable and
sellable, buy limit = storage allocation, sell limit = 0. Buy/sell switches and limits
you set on such a ware are overwritten, on the Reference DC as well. To keep your own
values, give the ware its own trade rule.

> **Tip:** Use [Auto-Configure](auto-configure.md) to let the mod analyse
> your economy and populate the Reference DC automatically.

---

## Step 3 — Mark additional Distribution Centers

Right-click each station you want in your network:

> **Custom Actions → Distribution Network → DN: Mark as DC**

The mod will automatically set the station's global trade rule to
*"Do not trade with others"*, keeping NPC traders away and reserving
trade capacity for your own ships.

---

## Step 4 — Mark Priority DCs (optional)

Wharfs, shipyards, your HQ, or any station that must stay well-stocked
should be flagged as a *Priority DC*:

> **Custom Actions → Distribution Network → DN: Mark as Priority DC**

Priority DCs are supplied to a higher fill threshold before normal DCs.
See [Core Concepts → Priority DC](concepts.md#priority-dc--wharf-prio-dc) for details.

---

## Step 5 — Assign ships

1. Make sure the ships you want to use are **subordinated to a DC station**
   (set the station as their commander in the ship's Property menu).
2. Right-click each ship:

| What you want | Menu entry |
|---|---|
| Internal logistics (DC ↔ DC, factory, mine) | **DN: Collector / Distributor** |
| External NPC trade (surplus sales, restocking) | **DN: Surplus Trader** |
| Remove DN role | **DN: Remove role** |

![Ship interact menu showing DN role options](img/ship-roles.png)

---

## Step 6 — Adjust global settings (optional)

Open *Settings → Extension Options → Distribution Network* to tune
intervals, thresholds, and ship parking behaviour.

![Extension Options settings menu](img/settings-menu.png)

See the full [Configuration Reference](configuration.md) for every option.

---

## That's it

The mod now runs in the background. Ships will start receiving trade orders
on the next Collector loop (default: every 90 seconds), and your DC settings
will be synchronised on the next Ware-Sync cycle (default: every 300 seconds).

You can trigger both manually at any time from the options menu.

---

*Next: [Core Concepts](concepts.md) — understand DC roles, Ref-DC, and Prio-DC in depth.*
