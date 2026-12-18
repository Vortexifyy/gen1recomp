# Generation 5 shiny-hunting enhancements

## Scope

Add optional Pokémon Black/White shiny-hunting enhancements to the G1R + Eidos integration. Keep the work on `feature/native-ds-black-white`. Do not change the existing GB/GBC/GBA engines, shiny odds, save handling, or the `dev` branch.

The first target is the pinned Eidos v0.2.9 Windows package. The player continues to supply their own supported Black/White ROM.

## Findings verified against Eidos

### Speedup already exists

Eidos v0.2.9 already provides configurable fast-forward. In Eidos, open **Settings > Controls**:

- Fast-forward control can be rebound (Tab by default; right-stick click on a gamepad).
- Fast-forward mode: Hold or Toggle.
- Fast-forward speed: 2x, 4x, or Max.
- Keyboard modifiers: hold F with fast-forward for at least 4x; Left Shift with it for Max.

This does not require a G1R engine change. G1R should surface these instructions in its DS panel/help rather than implement a competing speed system. A future G1R settings bridge can be considered only if Eidos exposes a stable supported configuration interface.

### Shiny odds: promising supported hooks, coverage needs proof

Eidos documents these mod events:

- `mon.shiny`: exposes the Gen 5 shiny value and a writable threshold. The vanilla threshold is 8; the event's rule is shiny when `value < threshold`. A deterministic threshold change is preferable to rerolling per check, because the same Pokémon must remain consistently shiny or non-shiny in battle, party, summary, and save data.
- `mon.create`: exposes a shiny request when the game creates a Pokémon.
- `encounter.wild`: exposes the wild encounter and allows changing the shiny mode/flag for a wild encounter.

The Eidos event documentation warns that some calls to `mon.shiny` do not fire when the shiny-check function is called from within its own compilation unit. Therefore, a threshold-only mod must not be assumed to cover every encounter. We must map and test each creation/check path in the pinned v0.2.9 build before claiming odds are global.

For reference, Gen 5's documented baseline threshold is 8 out of 65,536 possible shiny values (1/8,192). Candidate thresholds for an odds selector are:

| Desired odds | Threshold |
| --- | ---: |
| 1/8192 | 8 |
| 1/4096 | 16 |
| 1/2048 | 32 |
| 1/1024 | 64 |
| 1/512 | 128 |
| 1/256 | 256 |
| 1/128 | 512 |
| 1/64 | 1024 |
| 1/32 | 2048 |
| 1/16 | 4096 |
| 1/8 | 8192 |
| 1/1 | 65536 (requires explicit always-shiny handling because the threshold field may be narrower than 32 bits) |

These are mathematical target values, not yet implemented or verified in-game. The 1/1 case must be handled safely and separately if the event field cannot represent 65,536.

### Shiny locks: separate encounter paths

Eidos exposes `mon.create` and `encounter.wild` hooks, but static scripted encounters have a separate `encounter.static` event whose documented writable fields are species and level, not shiny state. Some locks may be enforced by creation flags, scripts, or encounter-specific logic rather than the common shiny predicate.

Do not claim shiny locks are removed until each relevant path is identified and tested. The target coverage list should include starters, ordinary wild encounters, gifts, eggs, stationary/scripted encounters, and legendaries in both Black and White. Preserve Pokémon legality data where possible: forcing a shiny should not corrupt personality, nature, gender, ability, form, or save checksums.

## Implementation plan

1. **Speedup documentation** — Tell users the existing Eidos Settings > Controls options; do not duplicate functionality.
2. **Shiny odds mod prototype** — Build a small, version-pinned Eidos mod that changes the shiny threshold deterministically. Add a G1R-facing setting only after the mod can read a persisted option reliably.
3. **Coverage audit** — Instrument/test starter, wild, gift, egg, static, and legendary creation paths. Record which hooks fire and whether the same Pokémon stays consistent across battle, party, summary, and reload.
4. **Shiny-lock option** — Add an explicit opt-in setting only after static/scripted/legendary lock mechanisms are understood. Keep this separate from ordinary odds.
5. **G1R integration** — Package the mod and expose simple controls in the DS GAMES panel, without replacing Eidos profiles or saves. Preserve a way to disable the mod and restore vanilla behavior.

## Acceptance tests

- Vanilla odds remain 1/8192 when the mod is disabled.
- Each selected odds value maps to the expected threshold.
- The same Pokémon never changes shiny status between encounter, battle, party, summary, save, and reload.
- 1/1 testing confirms all tested encounter classes are shiny, without retroactively changing already-created Pokémon.
- Shiny-lock removal is tested independently for each supported locked encounter; no blanket claim based only on wild encounters.
- Fast-forward Hold/Toggle and 2x/4x/Max options work using Eidos's own settings.
- Black and White profiles remain separate.
- Existing GB/GBC/GBA shiny hunting and save behavior remain unchanged.
