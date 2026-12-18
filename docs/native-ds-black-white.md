# Native Nintendo DS integration: Pokémon Black and White

## Goal

Add Pokémon Black and White to G1R Deluxe as native PC recompilations. This
must not use a Nintendo DS emulator. The game logic should execute as native
host code, with the enhanced rendering and display options provided by the
recompilation project.

This work is isolated on `feature/native-ds-black-white`. Existing Game Boy,
Game Boy Color, and Game Boy Advance game implementations must remain
untouched.

## Upstream foundation

The current upstream foundation is
[Project Holon's eidos](https://github.com/Project-Holon/eidos), built on its
[Aletheia Black/White decompilation](https://github.com/Project-Holon/aletheia).

- Aletheia reports byte-identical rebuilds of both Black and White from a
  player-provided ROM dump.
- Eidos compiles the decompiled game code for the host platform and supplies
  replacements for DS hardware; it is not an emulator.
- Eidos currently supports English, French, German, Italian, and Spanish
  Black/White ROMs on Windows, macOS, Linux, Android, and iOS.
- Its desktop builds include high-resolution 3D rendering, anti-aliasing,
  widescreen single-screen and classic dual-screen layouts, configurable
  controls, and fast-forward.
- Eidos is MIT-licensed. Aletheia's repository does not declare a standard
  SPDX license, so its source and generated game code must not be copied into
  G1R unless its licensing terms are reviewed and compatible.

G1R should consume Eidos as a separately built native game component rather
than copying its engine or decompiled game source into the Lua/LÖVE2D tree.
The Eidos executable will own the game window and rendering loop. G1R can
provide the unified library/launcher experience and start that executable as
a native child process. This preserves Eidos's platform layer and avoids
trying to embed an SDL renderer inside LÖVE2D.

## Integration constraints

1. Never bundle ROMs, extracted game assets, decompiled game data, or save
   files. The player supplies their own supported ROM.
2. Do not route Black/White through melonDS, DeSmuME, or another emulator.
3. Do not change existing GB/GBC/GBA importers, game engines, shiny logic,
   or save handling as part of the DS work.
4. Keep Black and White saves and extracted data separate from existing G1R
   game data.
5. Pin the Eidos release/revision and its matching Aletheia revision. Do not
   silently follow upstream `main`.
6. Verify the Windows launch, first-run ROM setup, save persistence, and
   clean return to G1R before calling the integration complete.

## Milestones

### 1. Validate the native backend

- Confirm the current Eidos Windows release and its supported Black/White ROM
  revisions.
- Build or install the official standalone Eidos game package on Windows.
- Test first-run ROM verification/extraction, game startup, controls, saves,
  and relaunch.
- Record the exact Eidos and Aletheia versions used.

### 2. Add G1R launcher integration

- Add a separate Nintendo DS / Black & White entry in G1R's launcher.
- Detect or install a supported Eidos standalone build without requiring the
  user to manage a second launcher.
- Start Eidos as a native process and return cleanly to G1R when it exits.
- Keep Eidos profiles and saves in their own dedicated data directory.

### 3. Polish the shared experience

- Match G1R's install, update, and game-library flow where practical.
- Clearly show whether Black or White is configured.
- Add safe version checks and useful setup/error messages.
- Test that existing G1R games continue to import and launch unchanged.

## Current status

Research and branch setup are complete. No Eidos binary has yet been built or
run on the target Windows machine, and no game has yet been launched through
G1R. The first implementation task is validating the upstream native backend
and its Windows distribution/ROM handoff before changing launcher behavior.
