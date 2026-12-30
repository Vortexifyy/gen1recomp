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
The launcher panel imports the Python scanner's JSON output by path using its **Import save scan JSON** control. The scanner preserves each PK4, PK5, PK6, or PK8 record and identifies its title adapter for same-generation save moves.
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
can move same-generation records between Home and supported save files: DS Gen 4
(Diamond/Pearl, Platinum, HeartGold/SoulSilver), DS Gen 5 (Black/White and Black
2/White 2), ORAS Gen 6, and Sword/Shield Gen 8. Writes preserve the serialized
Pokémon record, update the title-specific checksums, verify the changed save by
reading it again, and keep a `.g1r.bak` backup beside the source. Moves into DS
and ORAS saves target PC boxes; Sword/Shield also supports Party as a destination.
The Boxes tab supports Gen 4 → Gen 5, Gen 5 → Gen 6, Gen 4 → ORAS (Gen 6), and a guarded G1R-only Gen 5 → Gen 4 return. Gen 4 → Gen 6 applies the existing Gen 4 → Gen 5 Poké Transfer conversion followed by the Gen 5 → Gen 6 conversion. Gen 4 transfers remove held items and Gen 4 HM moves that Gen 5 cannot accept, reset friendship to 70, set the Poké Transfer met location, and normalize Arceus to its Normal form. Gen 5 → Gen 6 removes held items, caps each EV above 252, currently sets friendship to 70, may normalize the ability slot, and does not carry Gen 5 ribbons or handler details into the new PK6 record. The Gen 5 → Gen 4 return is not supported by the games: G1R rejects species introduced after Gen 4 and Gen 5 Hidden Abilities, removes Gen 5-only moves and held items, and clears the Gen 5 met location. The app requires confirmation before these changes and lists affected data. Friendship is not looked up from species data yet, so 70 may differ from that species' base friendship. Other external cross-generation routes remain unavailable.


The scanner handles raw Gen 4/5 DS saves, decrypted ORAS exports, and raw Sword/Shield `main` saves. It exports serialized PK4/PK5/PK6/PK8 records plus a title-specific adapter ID. Sword/Shield reads validate the save hash and block table; ORAS reads validate the BEEF block table; DS reads validate their save blocks. Folder scans also recognize an extensionless file named `main`. Current writers support same-generation record moves into PC boxes, and Sword/Shield can also receive party moves.

## Launcher Save Files tab

The launcher lists the mainline releases and remembers one selected save path per title. For titles with an installed adapter, **Scan** reads the linked save directly and refreshes its external Pokédex source. Open **Boxes** to move Pokémon between that save and Home; supported writers update the source save and keep unrelated save data intact.

The current direct adapters cover Diamond/Pearl, Platinum, HeartGold/SoulSilver, Black/White, Black 2/White 2, Omega Ruby/Alpha Sapphire, and Sword/Shield. Red through LeafGreen can be imported to a G1R save slot; **Write back** exports the active slot to the linked file after preserving and verifying a timestamped backup. Other listed titles keep their paths, but need a save adapter before G1R can scan or transfer their records.

A linked save is not launched by G1R. Scanning is read-only; source-file changes occur only when the player chooses a Box transfer or presses **Write back**.
