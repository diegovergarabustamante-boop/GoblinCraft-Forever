# Goblin Craft Forever

Local-only **World of Warcraft: Forever** addon that exports your characters’ professions, known recipes, and bag inventory as **versioned JSON** for paste into **Goblin Exchange → Craft**.

- **Forever only** (`Interface: 16001`, game type `camelot` / product `wowf`). Not for Retail or Midnight.
- **No network.** The addon never talks to Goblin Exchange or any server. You copy JSON yourself.
- Separate repository from Goblin Exchange (on purpose).

## Install (Forever)

1. Download or clone this repo.
2. Copy the folder so the TOC sits here:

   ```text
   World of Warcraft\_forever_\Interface\AddOns\GoblinCraftForever\
       GoblinCraftForever.toc
       GoblinCraftForever.lua
       README.md
       samples\
   ```

   The folder name must match the TOC basename: **`GoblinCraftForever`**.

3. Restart the Forever client (or `/reload` after enabling the addon).
4. On the character select / addon list, enable **Goblin Craft Forever**. Use “Load out of date addons” only if your build’s interface stamp differs slightly from `16001`.

## How to export

1. Log into each crafting alt at least once.
2. **Open each profession window once** on that character so known recipes can populate. Forever’s `GetAllRecipeIDs` only covers the **open** trade skill; the addon writes those IDs only to that skill-line id (Cooking/Mining stay empty until you open them). If recipes look wrong: `/gcf wiperecipes`, then re-open each profession.
3. Run:

   ```text
   /gcf
   ```

   Aliases: `/goblincraft`, `/gcf export`

4. In the export window: **Select all** → **Ctrl+C**.
5. Paste into Goblin Exchange **Craft** (local paste/import — data stays in that browser/app instance).

Other commands:

| Command | Effect |
| --- | --- |
| `/gcf` | Refresh this character, open copyable JSON (all stored characters). |
| `/gcf collect` | Refresh SavedVariables for this character only (no UI). |
| `/gcf help` | Print help. |

Multi-character: each login refreshes that character’s slice in SavedVariables. Export JSON includes **all** characters stored so far; Goblin Craft merges by character name (last paste wins per name).

## JSON schema (`schemaVersion: 1`)

See [`samples/export.sample.json`](samples/export.sample.json).

Top level:

| Field | Meaning |
| --- | --- |
| `schemaVersion` | Integer; Goblin Craft rejects or migrates unknowns. |
| `exportedAt` | UTC ISO-8601 timestamp (`Z`). |
| `game` | Always `"forever"`. |
| `characters[]` | One object per stored character. |

Per character:

| Field | Meaning |
| --- | --- |
| `name` | Character name. |
| `realm` | Optional; omitted when empty. Forever is ruleset-based; may still appear from the client. |
| `class` | English class file token (`ROGUE`, `MAGE`, …). |
| `classId` | Numeric class id. |
| `faction` | `Alliance` / `Horde` (when available). |
| `updatedAt` | When this character slice was last collected. |
| `professions[]` | `id` (skill line), `name`, `skillLevel`, `maxSkill`, `knownRecipeIds[]`. |
| `bags[]` | Aggregated bag stacks: `{ "itemId", "count" }` (backpack + bags; reagent bag if present). Bank not included in v1. |

SavedVariables file (advanced):  
`WTF\Account\<account>\SavedVariables\GoblinCraftForever.lua` — same data the export is built from.

## Privacy

- Export path is **addon → clipboard/SavedVariables → paste into Goblin Exchange**.
- Nothing is uploaded by this addon.
- Clear Craft data inside Goblin Exchange when you want imports wiped there; delete this addon’s SavedVariables to wipe the in-game store.

## Compatibility

| Client | Supported |
| --- | --- |
| WoW Forever (`wowf`, interface `16001`) | Yes |
| Retail / Midnight | No |
| Classic Era / Anniversary / Cataclysm Classic | No |

## Development

This repo is the Forever craft-export addon only. Goblin Exchange Craft UI and profit math live in the separate **GoblinExchange** project.

Suggested empty-repo create (if this GitHub remote does not exist yet):

```bash
# On GitHub: New repository → name GoblinCraft-Forever → empty (no README)
git clone https://github.com/<you>/GoblinCraft-Forever.git
# then copy these files in, commit, push
```

## License

Apache-2.0 (same family as Goblin Exchange), unless noted otherwise in a future LICENSE file.
