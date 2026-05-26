# Templates

Templates are a lightweight version of DC sync for groups of similar
**non-DC stations** — for example, several mining outposts that should all
carry the same wares and limits without being part of the full DC network.

---

## How Templates Work

One station becomes the **template source** — it holds the master trade
settings. Other stations are assigned to it as **members**. On every Ware-Sync
cycle the source's trade settings are copied to each member, with limits
rescaled to the member's storage capacity (the same rescaling the DC sync uses).

Templates are completely independent of the DC system:

- Member stations do **not** become DCs.
- The *"Do not trade with others"* rule is **not** applied to members.
- No ship-role logic is attached to template members.
- Marking a station as a DC automatically removes any template membership or
  template-source role it had.

---

## Setting Up a Template

All template actions are available by right-clicking any **non-DC** player station
under *Custom Actions → Distribution Network*:

| Menu entry | Effect |
|---|---|
| **DN: Save as template source** | Marks the station as a template source. The station's own name is used as the template name. |
| **DN: Remove template source** | Removes the template-source role. All member assignments to this source are dropped. |
| **DN: Assign to template "X"** | Assigns the right-clicked station to template *X*. One entry appears per existing template source. |
| **DN: Remove template assignment (X)** | Removes the assignment of the right-clicked station from its current template. |

---

## Example Workflow

1. Set up your best-configured mining outpost with the exact wares and limits
   you want.
2. Right-click it → **DN: Save as template source**.
3. Right-click each other mining outpost → **DN: Assign to template "My Outpost"**.
4. Done. On the next Ware-Sync cycle all assigned stations will receive scaled
   copies of the source's settings.

---

## Rescaling

Limits are rescaled to each member's storage capacity using the same logic
as DC sync:

```
member_units = floor(source_fraction * member_capacity_m3 / ware_volume_m3)
```

This means a smaller outpost gets smaller absolute limits, while a larger
outpost gets larger ones — but both end up with the same *percentage* allocation.

---

*Next: [Configuration Reference](configuration.md) — every setting explained.*
