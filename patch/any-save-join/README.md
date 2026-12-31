# AlienLAN V70.2 any-save host join + checkpoint spawn detection — Patch A + Patch C tooling

Patch A makes the AlienLAN V70.2 host leave `WAITING_FOR_MISSION` and become joinable
after loading **any** save (Continue / checkpoint `CHSVxx.ais` / own saves), not only the
19 kit mission starts (`missions/MSSV01..19.ais`).

Patch C makes the driver's mission detector emit `B_FOUND` on checkpoint-spawn saves,
where the player character and the row NPC are separate character ids, so the host's
`B_FOUND` -> `PRECONDITIONS` -> `NET_LEVEL` chain runs instead of looping until abort.

## What it changes

Target: `bin\alienlan-driver.exe` (16,181,760 bytes; image base `0x140000000`, file offset
= RVA - `0xC00`).

### Patch A — session state machine guards

| Site | VA | File offset | Old bytes | New bytes |
|---|---|---|---|---|
| guard 1 (`jne 0x1400fc563`) | `0x1400fbec4` | `0x0FB2C4` | `0F 85 99 06 00 00` | `90 90 90 90 90 90` |
| guard 2 (`jne 0x1400fc563`) | `0x1400fbed9` | `0x0FB2D9` | `0F 85 84 06 00 00` | `90 90 90 90 90 90` |

These two conditional skips gate the driver's session state machine (`0x140bc5a30`,
which emits `NET_LEVEL` -> `NET_LEVEL_PROFILE` -> `NET_ROLE` -> `NET_LAN_WAIT` and
writes `WAITING_FOR_PEER` to `lan_status.json`). With them NOPed, the state machine runs
even when the mission-start spawn-row detector never emits `B_FOUND` (checkpoint loads).

### Patch C — mission detector accepts checkpoint spawn (ALIA-13)

| Site | VA | File offset | Old bytes | New bytes | Disassembly |
|---|---|---|---|---|---|
| scan-path gate | `0x1402e859b` | `0x2E799B` | `74 48` | `EB 48` | `je 0x1402e85e5` -> `jmp 0x1402e85e5` |
| duplicate-B guard | `0x1402e8632` | `0x2E7A32` | `0F 87 88 15 00 00` | `0F 87 09 14 00 00` | `ja 0x1402e9bc0` -> `ja 0x1402e9a41` |

Background (driver function `0x1402e3e20`, the mission/bootstrap thread):

- Each loop iteration rebuilds two lists from the created-character ring:
  `0x1408c50b0` filters `id54 == 0x30A66052` (mission row NPCs), `0x1408c4ee0` filters
  `id54 == 0xB222F72F` (checkpoint player characters).
- At `0x1402e8504..0x1402e8563` the driver takes the `id58` of the last `0xB222F72F`
  character (or a default global when there is none) and stores it at `[rsp+0x46c]`.
- At `0x1402e8592` it tests whether any `0xB222F72F` character exists: `je 0x1402e85e5`
  (scan path) when none, otherwise it falls straight into the direct filter
  `0x1408c5280` at `0x1402e859d`, which requires `id54 == 0x30A66052` **and**
  `id58 == [rsp+0x46c]`.
- The scan path `0x1402e85e5` waits until 3.0 s have elapsed since its first pass, then
  resolves the local player character through `0x14016dbe0`, reads its position
  (`+0x70/+0x74/+0x78` via `0x140278a10`), measures distances to the `0x30A66052`
  candidates (`0x140901a10`), stores the nearest candidate's `id58` into `[rsp+0x46c]`,
  emits `V98_B_NEAREST` once, and jumps back to the direct filter, which now matches.
- In a checkpoint save the player character is `0xB222F72F:0x9E631DCB` while the row NPC
  is `0x30A66052:0x2E4BC649`: the direct filter returns 0 rows, the driver sleeps 500 ms
  and loops (`0x1402e82c0` -> `0x1402e864a`) until the process exits, then logs
  `ABORT ... process exited before B`. `B_FOUND` (`0x1402e9aa7`), `V98_B_NEAREST` and the
  post-`B_FOUND` chain are never reached.

Site 1 forces the scan path to be entered on every iteration. Its first pass
(`r15 == 0`, elapsed 0 <= 3 s) jumps `jbe 0x1402e859d` straight to the direct filter, so
mission-start saves (player `id58` equals the row NPC `id58`) still match immediately;
when the direct filter is empty, the 3 s nearest-row scan runs and makes it match.
If `0x14016dbe0` returns 0 (player not resolvable yet) the loop sleeps 500 ms and retries.

Site 2 replaces the `"duplicate B creations"` abort (`0x1402e9bc0`) with the driver's own
take-newest path (`0x1402e9a41`, stores `[rdi + rbx*8 - 8]`), for the case where the
created-character ring holds the same `0x30A66052:0x2E4BC649` row NPC from more than one
reload epoch (observed: two entries after a checkpoint reload, `[rsp+0x258] == 0`,
`rbx == 2`). `B_FOUND` then reports the newest (current-epoch) row character.

### Driver hashes

| State | SHA-256 |
|---|---|
| original | `2539F7F5D243FFE881F7B7BBBACDF738E59AEBD002E78869D1FF92851FC706E5` |
| Patch A only (previous build) | `D571B018B6ECD6436E9F8E93D9DF37A0F61BDA3B17CC3F257F7A528D6CAFC521` |
| Patch A + Patch C (current) | `BD8B91789191EF7DB6AB40576C3FC21EAC02BAAD29C7FE2346F072BB0FA22188` |

### Launcher kit identity

The script also keeps the launcher's kit identity check green:

- Updates the `bin/alienlan-driver.exe` entry (size + SHA-256) in `ALIENLAN_PACKAGE.json`.
- Removes stale `bin\alienlan-driver.exe` entries from `kit_state\*\hash_cache.json`
  (the cache key is `sha256|<path>|<size>|<mtime_ns>`; rewriting the driver changes the
  mtime, and purging also covers any preserved-timestamp copy).
- Recomputes the launcher's kit/build identifier and stores it in the manifest's
  `kit_id` field (see below).

The launcher's check (`AlienLAN.exe` `0x1400c4f00`, called from `0x1400da920`) verifies all
311 manifest entries by size + SHA-256, then checks 6 A10 files against hardcoded SHA-256
prefixes (`game_delta/AI.exe`, `tools/world_manifest_TECH_COMMS.json`,
`candidate/TECH_COMMS/WORLD/COMMANDS.PAK`, `tools/scene_catalog_TECH_COMMS.json`,
`tools/eyes_catalog_TECH_COMMS.json`, `tools/c3_android_catalog_TECH_COMMS.json`). The
driver is not one of those 6, and `ALIENLAN_PACKAGE.json` itself is not checked against a
hardcoded digest.

### Kit identifier (`kit_id`)

The launcher also checks the payload's build identifier (`AlienLAN.exe` `0x140207210`,
`Payload du kit - build identifier mismatch`): it compares the manifest's `kit_id` string
with an identifier computed in `0x14022bd10`. That computed id is:

```
"lanv2-" + first 12 lowercase hex chars of SHA-256(compact JSON of ALIENLAN_PACKAGE.json
           with the top-level "kit_id" member removed, keys in file order, no whitespace)
```

Because updating the driver's manifest entry changes those hashed bytes, the computed id
changes too:

| State | `kit_id` |
|---|---|
| original | `lanv2-6940a9d801a3` |
| Patch A only | `lanv2-69d0b150bebb` |
| Patch A + Patch C | `lanv2-d6b893db194b` |

The script rewrites `kit_id` in `ALIENLAN_PACKAGE.json` to the new value. `kit_id` itself
is not part of the hash, so the value is stable. `AlienLAN.exe` is **not** modified.

The advertised HOST/JOIN compatibility id (`Compatibilité HOST / JOIN` and `Identifiant
du kit` in `launcher.log`) becomes `lanv2-d6b893db194b` with Patch A + Patch C applied.
Both PCs must run the same patched kit (same driver + same manifest entry) for their ids
to match.

The script's `status` action prints the stored and computed ids and whether they match.

## Usage

No administrator rights needed. Run from PowerShell (or `powershell -File ...`):

```powershell
# IAMANIGGER (kit root = game dir)
powershell -NoProfile -ExecutionPolicy Bypass -File patch\any-save-join\apply_patch_a.ps1 `
  -KitRoot "E:\Games\AlienIsolation" -Action apply

# v3yr (kit root = the extracted kit folder; game payload stays in Steam)
powershell -NoProfile -ExecutionPolicy Bypass -File patch\any-save-join\apply_patch_a.ps1 `
  -KitRoot "C:\Users\v3y\Downloads\AlienLAN_V70_r102_S120B_19_Missions_Steam_Epic" -Action apply

# Check state
powershell -NoProfile -ExecutionPolicy Bypass -File patch\any-save-join\apply_patch_a.ps1 `
  -KitRoot "<kit root>" -Action status

# Roll back
powershell -NoProfile -ExecutionPolicy Bypass -File patch\any-save-join\apply_patch_a.ps1 `
  -KitRoot "<kit root>" -Action rollback
```

`-KitRoot` is the folder containing `AlienLAN.exe`, `ALIENLAN_PACKAGE.json` and
`bin\alienlan-driver.exe`. On IAMANIGGER that is `E:\Games\AlienIsolation`; on v3yr it is
`C:\Users\v3y\Downloads\AlienLAN_V70_r102_S120B_19_Missions_Steam_Epic`. The script
auto-detects `kit_state\*\hash_cache.json` under the kit root. Optional `-BackupDir` and
`-StateRoot` override the defaults.

Apply is idempotent and accepts three known driver states: original (applies Patch A + C),
Patch A only (applies Patch C), and Patch A + C (no-op). It refuses to patch an unknown
driver build or a driver whose patch-site bytes are mixed. It requires a pristine backup
of the original driver and manifest in `kit_state\<PC>\patch_backup\`
(`alienlan-driver.exe.orig`, `ALIENLAN_PACKAGE.json.orig`, `patch_meta.json`) before
changing anything: if the backup is missing and the installed driver is not the original,
apply refuses and tells you to pass `-BackupDir` pointing at a folder that holds the
pristine backups (or to restore the original driver first). Re-running apply on a kit that
already has the driver patch and the manifest driver entry (e.g. one patched by the
earlier script that left the old `kit_id`) only updates `kit_id` and purges driver
hash-cache entries.

## Rollback

`-Action rollback` restores both backups (which also restores the original `kit_id`
`lanv2-6940a9d801a3` and removes Patch A and Patch C), verifies the original driver
SHA-256, the restored manifest entry and that the restored `kit_id` matches its computed
id, and purges driver entries from `hash_cache.json`. Manual fallback: copy
`kit_state\<PC>\patch_backup\alienlan-driver.exe.orig` over `bin\alienlan-driver.exe`
and `ALIENLAN_PACKAGE.json.orig` over `ALIENLAN_PACKAGE.json`, then delete the driver
key(s) from `kit_state\<PC>\hash_cache.json` (or delete the cache file; it is rebuilt).

## Caveats

- `AlienLAN.exe` is not modified. The only files touched are `bin\alienlan-driver.exe`,
  `ALIENLAN_PACKAGE.json` (the driver's size/SHA-256 entry and `kit_id`), and the
  driver's stale entries in `kit_state\*\hash_cache.json`.
- Patch C is verified statically (byte sites, disassembly, script round-trip on copies)
  and installed on IAMANIGGER; the in-game checkpoint run is still to be confirmed by
  Thana. Expected driver log on a checkpoint HOST: `V98_B_NEAREST` (nearest row, distance)
  -> `B_FOUND` -> `LEVEL_CTX` -> `NET_HIDE` -> `PRECONDITIONS` -> `NET_LEVEL` ->
  `NET_LEVEL_PROFILE` -> `NET_ROLE` -> `NET_LAN_WAIT`, and the launcher leaves
  `En attente du chargement de la mission`.
- Site 2 changes one behavior: when the created-character ring holds more than one match
  for the row NPC, the driver now takes the newest match and emits `B_FOUND` instead of
  logging `ABORT ... duplicate B creations` and stopping. Mission-start saves (single
  match) are unaffected.
- Both PCs must run the same patched kit (`lanv2-d6b893db194b`) for the HOST/JOIN
  compatibility ids to match.
- The pristine kit copy in this repository (`AlienLAN_V70_r102_S120B_19_Missions_Steam_Epic\`)
  is **not** modified; only the installed kit root is patched.
- Launcher "Repair" / "Restore" actions may reinstall the original driver and manifest;
  re-run `-Action apply` afterwards.
- Do not commit binaries or game files; this folder contains text tooling only.
