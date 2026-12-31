# AlienLAN V70.2 any-save host join — Patch A tooling

Patch A makes the AlienLAN V70.2 host leave `WAITING_FOR_MISSION` and become joinable
after loading **any** save (Continue / checkpoint `CHSVxx.ais` / own saves), not only the
19 kit mission starts (`missions/MSSV01..19.ais`).

## What it changes

Target: `bin\alienlan-driver.exe` (16,181,760 bytes).

| Site | VA | File offset | Old bytes | New bytes |
|---|---|---|---|---|
| guard 1 (`jne 0x1400fc563`) | `0x1400fbec4` | `0x0FB2C4` | `0F 85 99 06 00 00` | `90 90 90 90 90 90` |
| guard 2 (`jne 0x1400fc563`) | `0x1400fbed9` | `0x0FB2D9` | `0F 85 84 06 00 00` | `90 90 90 90 90 90` |

These two conditional skips gate the driver's session state machine (`0x140bc5a30`,
which emits `NET_LEVEL` -> `NET_LEVEL_PROFILE` -> `NET_ROLE` -> `NET_LAN_WAIT` and
writes `WAITING_FOR_PEER` to `lan_status.json`). With them NOPed, the state machine runs
even when the mission-start spawn-row detector never emits `B_FOUND` (checkpoint loads).

- Original driver SHA-256: `2539F7F5D243FFE881F7B7BBBACDF738E59AEBD002E78869D1FF92851FC706E5`
- Patched driver SHA-256: `D571B018B6ECD6436E9F8E93D9DF37A0F61BDA3B17CC3F257F7A528D6CAFC521`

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
changes too (original `lanv2-6940a9d801a3` -> patched `lanv2-69d0b150bebb`), so the script
rewrites `kit_id` in `ALIENLAN_PACKAGE.json` to the new value. `kit_id` itself is not part
of the hash, so the value is stable. `AlienLAN.exe` is **not** modified.

The advertised HOST/JOIN compatibility id (`Compatibilité HOST / JOIN` and `Identifiant
du kit` in `launcher.log`) becomes `lanv2-69d0b150bebb` with Patch A applied. Both PCs must
run the same patched kit (same driver + same manifest entry) for their ids to match.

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

Apply is idempotent and refuses to patch an unknown driver build. It backs up the
original driver and manifest to `kit_state\<PC>\patch_backup\`
(`alienlan-driver.exe.orig`, `ALIENLAN_PACKAGE.json.orig`, `patch_meta.json`) before
changing anything. Re-running apply on a kit that already has the driver patch and the
manifest driver entry (e.g. one patched by the earlier script that left the old
`kit_id`) only updates `kit_id` and purges driver hash-cache entries.

## Rollback

`-Action rollback` restores both backups (which also restores the original `kit_id`
`lanv2-6940a9d801a3`), verifies the original driver SHA-256, the restored manifest entry
and that the restored `kit_id` matches its computed id, and purges driver entries from
`hash_cache.json`. Manual fallback: copy
`kit_state\<PC>\patch_backup\alienlan-driver.exe.orig` over `bin\alienlan-driver.exe`
and `ALIENLAN_PACKAGE.json.orig` over `ALIENLAN_PACKAGE.json`, then delete the driver
key(s) from `kit_state\<PC>\hash_cache.json` (or delete the cache file; it is rebuilt).

## Caveats

- `AlienLAN.exe` is not modified. The only files touched are `bin\alienlan-driver.exe`,
  `ALIENLAN_PACKAGE.json` (the driver's size/SHA-256 entry and `kit_id`), and the
  driver's stale entries in `kit_state\*\hash_cache.json`.
- Patch A only unblocks the host session state machine. On checkpoint saves the driver
  still does not emit `B_FOUND`, so the remote player B / `Mission chargée, joueur distant
  créé` path may still need Patch B or the resolver fix.
- The pristine kit copy in this repository (`AlienLAN_V70_r102_S120B_19_Missions_Steam_Epic\`)
  is **not** modified; only the installed kit root is patched.
- Launcher "Repair" / "Restore" actions may reinstall the original driver and manifest;
  re-run `-Action apply` afterwards.
- Do not commit binaries or game files; this folder contains text tooling only.
