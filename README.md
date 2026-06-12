# Distribution Network

**Version 1.1.0** ([Changelog](CHANGELOG.md)) &nbsp;·&nbsp; X4: Foundations 9.x &nbsp;·&nbsp; Author: Rumo von Zamonien

An automation mod for X4: Foundations that turns your stations into a self-managing
logistics network. Mark stations as *Distribution Centers*, synchronise trade settings
from a single reference station, and let assigned freighters handle the rest.

---

## Features at a Glance

- **Synchronise ware settings** across all Distribution Centers from one reference station — configure once, apply everywhere.
- **Move goods automatically** between your DCs, factories, mines and build storage using subordinated *Collector / Distributor* ships.
- **Trade with NPCs** when you have surplus, using *Surplus Trader* ships.
- **Respect station-manager range** — ships only operate within the Management-skill jump range of their DC.
- **Templates** for non-DC stations — copy trade settings between similar stations without adding them to the DC network.
- **Auto-configure** — let the mod analyse your economy and set up your Reference DC automatically.

---

## Requirements

| Dependency | Required | Notes |
|---|---|---|
| [SirNukes Mod Support APIs](https://steamcommunity.com/sharedfiles/filedetails/?id=2042901274) | **Yes** | Simple Menu API & Interact Menu API |
| [kuertee UI Extensions and HUD](https://steamcommunity.com/workshop/filedetails/?id=3477279743) | Recommended | Enables the *Custom Actions Group* so all DN actions appear as a sub-menu; required for the Network Trade station tab |

---

## Installation

1. Subscribe to **sn_mod_support_apis** on the Steam Workshop (ID `2042901274`).
2. Subscribe to this mod on the Steam Workshop **or** place the `dn_distribution_network` folder into your X4 `extensions/` directory.
3. Start or load a save. The mod activates immediately — no new game required.

---

## Quick Start

See **[Getting Started](docs/getting-started.md)** for a step-by-step setup guide.

---

## Documentation

| Document | Contents |
|---|---|
| [Getting Started](docs/getting-started.md) | Step-by-step first-time setup |
| [Core Concepts](docs/concepts.md) | DC, Ref-DC, Prio-DC — what they are and how they relate |
| [Ship Roles](docs/ship-roles.md) | Collector/Distributor, Surplus Trader, parking modes, manager range |
| [Priority System](docs/priority-system.md) | 5-stage priority formula, thresholds, examples |
| [Auto-Configure](docs/auto-configure.md) | Smart defaults for your Reference DC |
| [Templates](docs/templates.md) | Sync trade settings to non-DC stations |
| [Configuration Reference](docs/configuration.md) | Every setting and slider explained |
| [Loops & Intervals](docs/loops-and-intervals.md) | Background loops, timings, manual triggers |
| [Internals](docs/internals.md) | Architecture, MD/Lua bridge, persistence keys |
| [Compatibility](docs/compatibility.md) | Known-compatible mods, known limitations |
| [Changelog](CHANGELOG.md) | Release history |
| [Roadmap](docs/roadmap.md) | Planned features and completed milestones |
| [TODO](TODO.md) | Open verifications and known bugs |

> Developer notes on X4 modding pitfalls are in [docs/MODDING_NOTES.md](docs/MODDING_NOTES.md).

---

## Inspiration

This mod was strongly inspired by the following mods. If you enjoy Distribution Network, check them out:

| Mod | Author | Link |
|---|---|---|
| **Galaxy Trader** | marvin_b8 | [Steam Workshop](https://steamcommunity.com/workshop/filedetails/?id=3715175855) · [Nexus Mods](https://www.nexusmods.com/x4foundations/mods/1857) |
| **Warehouse Fleets** | mbleichner | [Nexus Mods](https://www.nexusmods.com/x4foundations/mods/939) · [GitHub](https://github.com/mbleichner/x4-warehouse-fleets) |
| **Station Storage Allocation** | SirNukes | [Steam Workshop](https://steamcommunity.com/sharedfiles/filedetails/?id=3710920643) · [Nexus Mods](https://www.nexusmods.com/x4foundations/mods/2075) |

---

## Credits & Acknowledgements

- **Rumo von Zamonien** — mod design and implementation
- **SirNukes** — [Mod Support APIs](https://steamcommunity.com/sharedfiles/filedetails/?id=2042901274), which power the options menu and interact-menu framework this mod depends on
- **kuertee** — [UI Extensions and HUD](https://steamcommunity.com/workshop/filedetails/?id=3477279743), which provide the Custom Actions Group, station info tab support, and the UI framework used by this mod
- **EGOSOFT** — for creating X4: Foundations and providing the modding tools and APIs that make mods like this possible

> **Note:** This mod was developed with the assistance of AI tools (Claude by Anthropic) for code generation, documentation, and problem-solving during development.

---

## License

Distributed under the [Apache License 2.0](LICENSE).
