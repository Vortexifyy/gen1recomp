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

The upstream foundation is Project Holon's
[eidos](https://github.com/Project-Holon/eidos), built on its
[Aletheia Black/White decompilation](https://github.com/Project-Holon/aletheia).

- Aletheia reports byte-identical rebuilds of both Black and White from a
  player-provided ROM dump.
- Eidos compiles the decompiled game code for the host platform and supplies
  replacements for DS hardware; it is not an emulator.
- Eidos supports English, French, German, Italian, and Spanish Black/White
  ROMs. Japanese and Korean releases are not currently supported.
- Desktop features include high-resolution 3D rendering, anti-aliasing,
  widescreen single-screen and classic dual-screen layouts, configurable
  controls, fast-forward, mods, and separate Black/White save profiles.
- The current pinned distribution is the G1R fork's Eidos **v0.2.10** build, based on the Windows executable tested by the user for Black.
- Eidos is MIT-licensed. Aletheia's repository does not declare a standard
  SPDX license, so its source and generated game code must not be copied into
  G1R unless its licensing terms are reviewed and compatible.

### Distribution and launcher handoff

G1R pins the fork's
[`eidos-g1r-gen5-0.2.10-windows.zip`](https://github.com/Vortexifyy/eidos/releases/tag/g1r-gen5-512-2026.12.19)
and verifies SHA-256 before extracting it under `eidos/` in the Windows
distribution. The user supplies their own supported `.nds` ROM on first run.

On a bundled launch, G1R copies the managed Gen 5 mod to both
`%APPDATA%\eidos\profiles\Black\mods\gen5-shiny-control` and
`%APPDATA%\eidos\profiles\White\mods\gen5-shiny-control`. New profiles
enable the mod automatically. It fixes shiny odds at 1/512, leaves trainer
encounters vanilla, and includes the battle encounter counter and independent
RNG. Existing saves, counter totals, other mods and explicit mod enable/disable
preferences are preserved. Existing manifest/settings schemas are backed up
once before replacement. A saved external Eidos override is not modified;
choose **Use bundled Eidos (1/512)** to switch back.

Since Eidos v0.2.8, the standalone archive also includes a
`recomplauncher.json` manifest. That manifest documents the supported ROM
inputs, Black/White game entries, launch arguments, separate save paths, and
window/layout settings. This is useful reference material for G1R's adapter,
but it does **not** make Eidos automatically appear in G1R's own LÖVE2D
launcher: G1R still needs its own native-process launch and setup UI.

G1R already has a Gen 5 Black/White *asset importer* for battle sprites. That
importer is not a playable game backend and must remain separate from this
native Eidos launch integration.

G1R should distribute Eidos as a separately packaged native component beside
the G1R executable, rather than copying its engine or decompiled game source
into the Lua/LÖVE2D tree. Eidos owns its game window and rendering loop. G1R provides the unified
library/launcher experience and starts Eidos as a native child process. This
preserves Eidos's platform layer and avoids embedding an SDL renderer inside
LÖVE2D.

## Integration constraints

1. Never bundle ROMs, extracted game assets, decompiled game data, or save
   files. The player supplies their own supported ROM.
2. Do not route Black/White through melonDS, DeSmuME, or another emulator.
3. Do not change existing GB/GBC/GBA importers, game engines, shiny logic,
   or save handling as part of the DS work.
4. Keep Black and White saves and extracted data separate from existing G1R
   game data.
5. Pin the Eidos release and matching Aletheia revision. Do not silently
   follow upstream `main`.
6. Verify Windows first-run ROM verification/extraction, game startup,
   controls, save persistence, and clean return to G1R before calling the
   integration complete.
7. Bundle only the pinned G1R-compatible Eidos release. Verify its published SHA-256
   digest before extraction, and include its MIT license and upstream notice.
   Never bundle ROMs or extracted game data.

## Milestones

### 1. Validate the native backend (complete on the target Windows PC)

- Use the official Eidos v0.2.9 standalone Windows ZIP.
- Extract it to a dedicated folder and launch `eidos.exe`.
- On first run, select the player's own supported Black or White `.nds` ROM
  and allow Eidos to verify and extract its data.
- Confirmed by the user: Eidos starts successfully and a save survives closing
  and reopening the application.
- The user has not yet supplied the ROM language/revision; record it when known.

### 2. Add G1R launcher integration (in progress)

- Add separate Pokémon Black and Pokémon White launch actions in G1R's new
  **DS GAMES** launcher tab.
- Include the pinned, checksum-verified Eidos v0.2.10 Windows build in both
  Windows packaging scripts; locate the bundled executable automatically.
- Retain an optional external executable override for development/testing.
- Let Eidos request and verify the player's ROM on first launch.
- Start Eidos as a native process using G1R's existing Windows process API.
  Eidos owns its window; G1R closes after a successful launch to prevent input
  from reaching both applications.
- Keep Eidos profiles and saves in their own dedicated data directory.
- Reuse the upstream `recomplauncher.json` manifest as a reference for
  supported inputs, per-version launch arguments, saves, and display options.

### 3. Polish the shared experience

- Match G1R's install, update, and game-library flow where practical.
- Clearly show whether Black or White is configured.
- Add safe version checks and useful setup/error messages.
- Test that existing G1R games continue to import and launch unchanged.

## Current status

Research, branch setup, initial UI wiring, and Windows bundle-script integration
are complete. The user has validated Eidos v0.2.9 on Windows: the game starts
and saves persist after closing and reopening Eidos. `src/core/NativeDS.lua`
automatically discovers the bundled `eidos/eidos.exe` and retains an explicit
path as a development override. Both Windows
packaging scripts download the pinned Eidos v0.2.10 G1R fork archive and verify its
SHA-256 digest before extraction. The package includes Eidos MIT licensing
and upstream notice. `src/import/NativeDSPanel.lua`
adds an executable picker, Remaster/Classic/Game layout selection, window-mode
selection, and separate Play Black / Play White actions. `LauncherView.lua`
adds a **DS GAMES** tab that opens this panel. Eidos still owns ROM verification,
extraction, profiles, saves, and its own game window. The updated G1R bundled Windows launch and automatic provisioning still require a fresh Windows first-launch smoke test in both games. The Black starter shiny roll and encounter counter have been tested by the user; White and every late-game encounter have not been gameplay-tested.
