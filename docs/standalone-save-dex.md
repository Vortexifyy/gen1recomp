# Standalone multi-generation save Pokédex

This feature is a save-file tool, independent of ROM recognition and of the game's runtime.

## Scope

Use the existing Gen 1–3 save conversion and Box model as the first adapters. Add save adapters for:
- Nintendo DS: Diamond/Pearl/Platinum, HeartGold/SoulSilver, Black/White, Black 2/White 2.
- Nintendo 3DS: X/Y, Omega Ruby/Alpha Sapphire, Sun/Moon, Ultra Sun/Ultra Moon.
- Nintendo Switch: Let's Go Pikachu/Eevee, Sword/Shield, Brilliant Diamond/Shining Pearl, Legends: Arceus, Scarlet/Violet.

Each adapter must identify the title, validate the save structure, read party and storage Pokémon, and write back only when the format and checksums are understood. Do not mutate a source save during discovery.

## Shared model

An imported Pokémon record needs a stable app ID plus:
- source title, save identity, and save path;
- party or storage location (box and slot where applicable);
- generation, species, form, nickname, level, held item, moves, and shiny state;
- the original serialized record and origin metadata needed for lossless return.

The universal Pokédex aggregates records from all registered saves. It should display every location when duplicates exist. The Box remains the staging area for transfers.

## Adapter boundary

Every title adapter should implement:
1. `identify(bytes)`: return a title and confidence, or a readable unsupported/invalid reason.
2. `read(bytes)`: return trainer/save identity and party/storage records with source locations.
3. `write(bytes, changes)`: return a new save image, preserving unrelated data and updating integrity fields.
4. `canTransfer(record, destination)` and `convert(record, destination)`: report restrictions and produce an explicit conversion result.

The discovery path is read-only. A write is done to a separate output image first; the app can then verify it by re-reading that image before offering replacement/export.

`ExternalSave.read(bytes, adapterId, source)` attaches provenance to the returned save and every Pokémon record. The optional `source` table accepts `id` and `path`; each record's `origin` includes the detected adapter/title, generation, save identity/path, and the party or box location.

The launcher-wide National Pokédex merges indexed external records into caught/shiny status and shows source game plus box/party location in the species details (`src/import/PokedexCollection.lua`, `src/import/PokedexPanel.lua`).
The launcher panel imports the Python scanner's JSON output by path using its **Import save scan JSON** control. The current scanner export contains species/shiny/location metadata, not a writable Pokémon record; these imported entries support tracking and provenance only.
After a successful import, the launcher remembers the inventory JSON path for the next visit. The button reloads that latest inventory; it does not launch Python or rescan raw save files.

`src/save_convert/ExternalDex.lua` provides a separate persistent index for those records. `ExternalDex.sync(state, save)` replaces one scanned source at a time, preserving other games' entries; `list`, `count`, `pokedex`, `locations`, `load`, `save`, and `removeSource` support the index lifecycle. `pokedex` groups caught species while retaining every source-save location, including shiny status. These entries remain separate from native Box storage until title-specific conversion and write support is ready.

## Format notes

DS, 3DS, and Switch are families of different save layouts, not one format each. Implement per title family and share lower-level Pokémon record codecs where layouts truly match. Begin with DS Gen 4 and Gen 5 as separate adapters, then 3DS Gen 6 and Gen 7, then Switch titles. Require decrypted save exports as input; console-specific encryption/key handling is outside the first adapter layer.

## Reference

- Existing Gen 1–3 import/export contract: [save-conversion.md](save-conversion.md)
- Existing app storage and migration: [src/box/Store.lua](../src/box/Store.lua), [src/box/Migration.lua](../src/box/Migration.lua)
- PKHeX's public save implementations are useful format references, especially [SAV4](https://github.com/kwsch/PKHeX/blob/master/PKHeX.Core/Saves/SAV4.cs) and its per-title subclasses. PKHeX expects save files that are not encrypted with console-specific keys ([README](https://github.com/kwsch/PKHeX#supported-file-types)).


## Lossless transfer groundwork

The scanner inventory now includes each serialized Pokémon record (record_format and
hex-encoded record_data) in addition to species, shiny state, and location. The
launcher external index retains those fields and the original save provenance.
Older inventory JSON files remain readable, but entries without serialized data
must be rescanned before they can be transferred.

src/save_convert/TransferRecord.lua validates an indexed record and exposes a
destination-adapter contract. It preserves source records unchanged; destination
adapters must explicitly approve and convert a record before a save writer can
commit it. This is the shared handoff for ORAS and future Switch formats.

The visible Box store accepts generation-neutral external records. The Boxes tab
lists imported external save files, browses party and box locations, and moves
selected Sword/Shield records into a Home Box by writing a verified updated raw
`main` save and removing the source slots. Moving a compatible PK8 record back to
Sword/Shield writes and verifies the save before removing its Home copy. The
writer keeps a `.g1r.bak` backup beside the save and validates the updated save
hash and block structure before completing. Other scanned saves remain read-only
or copy-only until their title-specific writers are implemented. Cross-generation
conversion is not part of this Sword/Shield path.


Sword/Shield read-only scanning is included in `scan_external.py` for the raw Switch `main` save format. It validates the save hash and block table, reads PK8 box and party records, and exports serialized records as `pk8` entries for the same Boxes import workflow. Folder scans also recognize an extensionless file named `main`. Sword/Shield writes are available only for valid same-generation PK8 records; transfers preserve the original serialized Pokémon record.
