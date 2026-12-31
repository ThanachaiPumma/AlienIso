# alieniso — AlienLAN V70.2 co-op LAN mod for Alien: Isolation (plus our any-save / teleport patches)

This repository holds the **AlienLAN V70.2** kit (`r102_S120B_19_Missions_Steam_Epic`, Rust build) — a LAN co-op mod for **Alien: Isolation** on **Steam** (build 4940658) and **Epic Games Store** (1.0RC5.284847.51533) that brings the **19 main-campaign missions** into two-player co-op — together with the patches we maintain on top of it.

What the mod gives you:

- Host or join a co-op session over LAN / VPN (Radmin VPN, Hamachi, ZeroTier, local network) and play any of the 19 campaign missions together, Steam + Steam, Epic + Epic or Steam + Epic.
- A separate co-op save space so your solo campaign is never read for writing, changed or uploaded.
- Our patches: the host can load **any** save (Continue / checkpoint or a mission start) and still become joinable, and either player can **teleport next to the other player** with a single key press in game.

## Credits and provenance

- **AlienLAN** (launcher, co-op driver, in-game overlay, chat, Steam Cloud module) is the work of the **AlienLAN project** — a private test distribution. The original mod files are redistributed here unchanged under `AlienLAN_V70_r102_S120B_19_Missions_Steam_Epic/`. See `LICENCES.txt` for the bundled Rust library licences and `LISEZMOI.txt` for the mod's own French documentation.
- The 19 mission start saves (`missions/MSSV01.ais` … `MSSV19.ais`) come from **"100 percent save file Alien Isolation" v1.1.0**, Nexus Mods mod **139** (<https://www.nexusmods.com/alienisolation/mods/139>), redistributed with the author's permission. All credit for these saves goes to the mod's author; see `missions/CREDITS.txt`. Only the 19 mission starts are included (no checkpoints, no global progression, no settings).
- Everything under `patch/any-save-join/` (the `apply_patch_a.ps1` script and its README) is our own text-only tooling. No binaries are committed by the patches.

## Repository layout

| Path | What it is |
|---|---|
| `AlienLAN_V70_r102_S120B_19_Missions_Steam_Epic/` | The **original, unpatched V70.2 kit**. Top level: `AlienLAN.exe`, `ALIENLAN_PACKAGE.json` (manifest of 311 files, original `kit_id` `lanv2-6940a9d801a3`), `LISEZMOI.txt`, `LICENCES.txt`, `WebView2Loader.dll`, `bin/` (driver, overlay, chat, Steam Cloud helper, Epic diagnostic, `xinput1_3.dll`), `candidate/` (per-level game data), `game_delta/` (`AI.exe` payload), `missions/` (the 19 mission starts + `CREDITS.txt`), `tools/` (co-op level table and world catalogs), `artifacts/`. |
| `patch/any-save-join/apply_patch_a.ps1` | The patch script: applies / checks / rolls back our patches on a local kit installation. |
| `patch/any-save-join/README.md` | Detailed technical documentation of the patches: exact sites, bytes, hashes, cave behaviour, rollback. |
| `a` | Leftover scratch file from an earlier commit (contains just the letter `a`); not part of the mod. |

### Two large PAK files are NOT in this repository

GitHub rejects files over 100 MB, so these two archives from the original V70.2 kit are **not committed here**:

- `AlienLAN_V70_r102_S120B_19_Missions_Steam_Epic/candidate/TECH_COMMS/RENDERABLE/LEVEL_MODELS.PAK` (287,840,784 bytes)
- `AlienLAN_V70_r102_S120B_19_Missions_Steam_Epic/candidate/TECH_COMMS/RENDERABLE/LEVEL_TEXTURES.ALL.PAK` (456,113,854 bytes)

They are listed in `ALIENLAN_PACKAGE.json` and the launcher's kit integrity check verifies them, so a complete kit needs both files. Get them from the **original V70.2 download** and copy them into `candidate/TECH_COMMS/RENDERABLE/` inside your kit folder. Everything else in the kit is in this repo.

## What our patches do

All patches are applied to your local kit by `patch/any-save-join/apply_patch_a.ps1`. `AlienLAN.exe` itself is never modified; the script changes `bin\alienlan-driver.exe`, `bin\alienlan-overlay.exe`, the two matching entries and `kit_id` in `ALIENLAN_PACKAGE.json`, and purges stale driver/overlay entries from `kit_state\*\hash_cache.json`.

### Patch A + Patch C — "any-save host join"

**Plain language:** with the stock V70.2 kit the host can only host after loading one of the 19 kit mission-start saves; loading a normal save or a checkpoint (Continue) leaves the launcher stuck on "waiting for the mission" forever. With Patch A + Patch C, loading **any** save — a Continue / checkpoint or any mission start — lets the host become joinable.

**Technical summary:**

- **Patch A** NOPs two conditional skips in `bin\alienlan-driver.exe` (file offsets `0x0FB2C4` and `0x0FB2D9`, six `0x90` bytes each) that gate the driver's session state machine (`0x140bc5a30`). With them NOPed, the state machine runs (`NET_LEVEL` → `NET_LEVEL_PROFILE` → `NET_ROLE` → `NET_LAN_WAIT`, phase `WAITING_FOR_PEER`) even when the mission-start spawn-row detector never emits `B_FOUND`.
- **Patch C** makes the driver's mission detector (`0x1402e3e20`) accept checkpoint spawns: `0x2E799B` `74 48` → `EB 48` (always enter the 3-second nearest-row scan) and `0x2E7A32` `0F 87 88 15 00 00` → `0F 87 09 14 00 00` (when the character ring holds duplicate row NPCs after a checkpoint reload, take the newest instead of aborting with "duplicate B creations"). Mission-start saves are unaffected.

### Patch D + overlay patch — "teleport to the other player"

**Plain language:** in a live co-op session, press **T** in game and the player who pressed it is teleported right next to the other player (client → host or host → client; symmetric). Set the environment variable `ALIENLAN_TP_KEY` (e.g. `ALIENLAN_TP_KEY=G`) before launching the launcher to pick a different key; the default is `T`. The keystroke is swallowed by the overlay while it runs.

**Technical summary:**

- **Patch D** hooks the driver's net tick (`0x140acb000`, file offset `0xACA400`) into a new executable PE section `.aliad` (RVA `0xF73000`, file offset `0xF6EA00`, `0xA00` bytes; `NumberOfSections` 7→8, `SizeOfImage` `0xF73000`→`0xF74000`). Every 4th tick the cave reads `<run dir>\v70_tp_key.json` and, when its counter `n` changes, reads the remote avatar's position (`[S+0x102c]`, `+0x70/+0x74/+0x78`, yaw `+0x174`) and the local player's position (`[S+0x1030]`), computes a target 0.8 m from the remote avatar toward the local player (same y and yaw as the remote; fallback `B + (0.8, 0, 0)` if they coincide), calls the driver's own `place_local_player` (`0x140a85550`), reads the player position back and logs one line to the driver stdout: `V70_TP_REMOTE ok=1 why=0 tx_cm=… ty_cm=… tz_cm=… err_cm=… n=<n>`.
- **Overlay patch** (`bin\alienlan-overlay.exe`): reads `ALIENLAN_TP_KEY` once at init (single char `0-9`/`A-Z`, default `T`), and on a fresh keydown while the game window is foreground and chat input is inactive, increments the press counter and atomically writes `<run dir>\v70_tp_key.json` (`{"n":<u64>,"t":<unix seconds f64>}`, `.tmp` + rename). The overlay's spectator key keeps writing `v97_spec_key.json`. No file is written until the first teleport press.

### `kit_id` is recomputed

The launcher verifies the 311 manifest entries by size + SHA-256 and checks the manifest's `kit_id` against an id computed from the manifest itself:

```
"lanv2-" + first 12 lowercase hex chars of SHA-256(compact JSON of ALIENLAN_PACKAGE.json
           with the top-level "kit_id" member removed, keys in file order, no whitespace)
```

Because our patches change the driver and overlay hashes, the script recomputes `kit_id` and writes it back into `ALIENLAN_PACKAGE.json`. The fully patched kit id is **`lanv2-7a2ced3e50fb`** (original: `lanv2-6940a9d801a3`). The launcher advertises this id for **HOST / JOIN compatibility**, so **both PCs must run the same patched kit** (same driver, overlay and manifest entries). `-Action status` prints the stored and computed ids and whether they match.

## Installation

Requirements on each PC: Windows 10/11 64-bit, the Microsoft Edge WebView2 Runtime (present by default on Windows 11 and updated Windows 10), Alien: Isolation on Steam (build 4940658) or Epic Games Store (1.0RC5.284847.51533), and UDP ports **27100, 27103, 27104** reachable between the two PCs. No administrator rights are needed for the patch.

### 1. Get the complete original V70.2 kit on both PCs

Use the original **AlienLAN_V70_r102_S120B_19_Missions_Steam_Epic** V70.2 download (or this repo's kit folder plus the two large PAK files from that download). Make sure `candidate/TECH_COMMS/RENDERABLE/LEVEL_MODELS.PAK` and `LEVEL_TEXTURES.ALL.PAK` are present in your kit folder.

The **kit root** is the folder that directly contains `AlienLAN.exe`, `ALIENLAN_PACKAGE.json`, `bin\`, `candidate\`, `missions\`, `tools\` and `kit_state\`. There are two common layouts:

- **Kit extracted separately** (typical on Steam): the kit root is the extracted folder, e.g. `C:\Users\<you>\Downloads\AlienLAN_V70_r102_S120B_19_Missions_Steam_Epic`.
- **Kit installed into the game folder** (can be used on Epic): the kit root is the game folder itself, e.g. `E:\Games\AlienIsolation`.

### 2. Get the patch script

Clone this repository (or copy `patch/any-save-join/apply_patch_a.ps1`) onto each PC. The script is plain PowerShell text; it patches the binaries in your local kit in place and never uploads or commits anything.

### 3. Apply the patches to each kit

Open PowerShell and run, from the folder where you cloned this repo:

```powershell
powershell -NoProfile -ExecutionPolicy Bypass -File "patch\any-save-join\apply_patch_a.ps1" -KitRoot "<kit root>" -Action apply
```

`-KitRoot` is required in practice (the script's default is `E:\Games\AlienIsolation`). Examples:

```powershell
# Kit root = the game folder itself
powershell -NoProfile -ExecutionPolicy Bypass -File "patch\any-save-join\apply_patch_a.ps1" -KitRoot "E:\Games\AlienIsolation" -Action apply

# Kit root = the extracted kit folder
powershell -NoProfile -ExecutionPolicy Bypass -File "patch\any-save-join\apply_patch_a.ps1" -KitRoot "C:\Users\me\Downloads\AlienLAN_V70_r102_S120B_19_Missions_Steam_Epic" -Action apply
```

The script:

- accepts the pristine kit or any earlier patched state (Patch A only, Patch A + C) and brings it to the final state; re-running `apply` on an already patched kit is a no-op that only refreshes the manifest/`kit_id` if needed;
- refuses unknown driver or overlay builds, and refuses to patch without a pristine rollback point;
- keeps pristine backups of the original driver, overlay and manifest in `<kit root>\kit_state\<PC>\patch_backup\` (`alienlan-driver.exe.orig`, `alienlan-overlay.exe.orig`, `ALIENLAN_PACKAGE.json.orig`, `patch_meta.json`).

### 4. Verify

```powershell
powershell -NoProfile -ExecutionPolicy Bypass -File "patch\any-save-join\apply_patch_a.ps1" -KitRoot "<kit root>" -Action status
```

A fully patched kit reports:

- driver `bin\alienlan-driver.exe` state `Patch A + Patch C + Patch D`, SHA-256 `B5E4BE28D3705287F12809B0C39770D193AFB7142B1B891A59320F7D24EB56B2` (16,184,320 bytes);
- overlay `bin\alienlan-overlay.exe` state `teleport key trigger patch (ALIA-17)`, SHA-256 `FE193D0A1E1926E62B53AFADE3B9C19BDEEA448A5D4E4632D0CA857B4E1D4F25` (518,144 bytes);
- `Kit id state : MATCH` with `lanv2-7a2ced3e50fb`.

### 5. Roll back (optional)

```powershell
powershell -NoProfile -ExecutionPolicy Bypass -File "patch\any-save-join\apply_patch_a.ps1" -KitRoot "<kit root>" -Action rollback
```

Rollback restores the pristine driver, overlay and manifest from `patch_backup\`, removes Patch A, Patch C, Patch D and the overlay patch, and brings the kit back to the original `kit_id` `lanv2-6940a9d801a3`. The launcher's "Repair" / "Restore" actions may also reinstall the original files; re-run `-Action apply` afterwards.

## How to play

1. **Both PCs** run the same patched kit (`lanv2-7a2ced3e50fb`). Connect the PCs on a network both can reach (Radmin VPN, ZeroTier, local LAN, etc.).
2. Run `AlienLAN.exe` from the kit root and choose **HOST** on one PC and **JOIN** on the other.
3. Pick the network interface when the launcher asks.
4. **Host:** the launcher launches the game. In game, load **any** save — a mission start (`Play Game > Alien: Isolation > Load Game > Load Mission Save > Mission N`), or Continue / your own checkpoint or normal save. With the patches applied, the launcher leaves the "waiting for the mission" state and moves to "waiting for the other player" once the level has loaded and the player has spawned.
5. **Client:** enter the host's IP address in the launcher. When the host has loaded, the launcher tells you what to load — load the same mission (or choose Continue Game / Load Game as instructed). Once the session reports **EN LIGNE** ("l'autre joueur est visible"), both players are in the level together.
6. **Teleport:** in game, press **T** (or your `ALIENLAN_TP_KEY` key) to move your character next to the other player. Press again to teleport to their new position. The key is swallowed by the overlay while the launcher/session is running.

Things worth knowing while playing:

- **Saves stay separate.** During a co-op session the game uses an AlienLAN co-op save space under `%LOCALAPPDATA%\AlienLAN\coop_space\` — `steam_<account>` on Steam, or `epic_<Epic account>\The Creative Assembly\Alien Isolation` on Epic — armed by the launcher and activated by the `xinput1_3.dll` the kit installs in the game folder. Your solo saves, Steam Cloud and Epic save folder are never modified; when no session is armed the game uses your usual saves. The kit copies the 19 mission starts into the co-op space when missing (never replacing existing files), so both players can load any mission right after install even if they never reached it solo.
- **Supported co-op levels** are the 11 levels in `tools/coop_levels.json`: `SCI_HOSPITALUPPER`, `SCI_HOSPITALLOWER`, `SCI_HUB`, `TECH_COMMS`, `TECH_HUB`, `BSP_TORRENS`, `HAB_AIRPORT`, `SCI_ANDROIDLAB`, `BSP_LV426_PT01`, `BSP_LV426_PT02`, `HAB_SHOPPINGCENTRE`. The driver rejects saves on levels outside this list.
- **The launcher's "… n'est pas un niveau coopératif" warning is cosmetic.** The launcher mis-parses `tools/coop_levels.json` (it expects a JSON array, the file is an object map) and falls back to a two-level list, so it prints a warning like `HAB_AIRPORT n'est pas un niveau coopératif de ce kit` in `launcher.log`. It logs and continues; the driver reads the same file correctly and accepts all 11 levels. It does not block joining.
- **The client still checks the host's announced game on join:** the game kind (`start` / `checkpoint` / `new_game`), the mission number, the level, and whether the matching mission start exists locally (plus the store edition for checkpoints). It does not compare save bytes. A checkpoint (Continue) is only transferred between two PCs of the same store; between Steam and Epic the host reloads the mission start and both load the same mission start.
- Stop ends the session; close the game afterwards. The next solo launch uses your usual saves again.

## Known limitations and troubleshooting

- **Teleport does nothing / log says `V70_TP_REMOTE ok=0 why=1`.** `why=1` means the session was not ready when the key was pressed (no remote avatar / no game handle / invalid base yet) — nothing was moved; press the key again once both players are in the level and online. `why=4` means the position read-back after the write failed. The teleport was verified statically and by emulating the driver hook, but its in-game feel (e.g. whether the game applies any physics/navmesh correction at the 0.8 m target) depends on the live session. The default key `T` is swallowed while the overlay runs; if you need `T` in game, set `ALIENLAN_TP_KEY` to another `0-9`/`A-Z` key.
- **Where the logs are:** `<kit root>\kit_state\<PC>\launcher.log` for the launcher, and `<kit root>\kit_state\<PC>\runs\<timestamp>_<host|join>\` for each session — `driver_<pid>.log.gz` (driver events, including `B_FOUND`, `NET_LEVEL`, `NET_ROLE`, `NET_LAN_WAIT` and `V70_TP_REMOTE` lines), `lan_status.json`, and `v70_tp_key.json` once the teleport key has been pressed.
- **Launcher says the kit is non-conforming (`kit non conforme`) or `Payload du kit - build identifier mismatch`:** the installed files do not match the manifest or the manifest `kit_id` is stale. Run `-Action status` to see the driver/overlay state and the stored vs computed `kit_id`, then `-Action apply` to bring it to the patched state or `-Action rollback` to return to the pristine kit. Both PCs must end up with the same `kit_id` (`lanv2-7a2ced3e50fb` patched, or both pristine).
- **Host stays on "waiting for the mission":** make sure the patch is applied (`-Action status`), that the level is one of the 11 co-op levels, and check the newest run's driver log for `NET_LEVEL` / `NET_LAN_WAIT`.
- **Cross-store checkpoints:** a Steam host's checkpoint cannot be transferred to an Epic client (and vice versa); load a mission start on both sides instead.
- **Another mod also using `xinput1_3.dll`:** AlienLAN backs it up and replaces it while installed; "Restore the original game" in Settings > Game & saves removes it.
- **Do not commit binaries or game files to this repository.** Keep it text-only (the patcher carries the patch bytes and the Patch D cave as hex constants).

## Credits and licence pointers

- `AlienLAN_V70_r102_S120B_19_Missions_Steam_Epic/LISEZMOI.txt` — the mod's own documentation (French): what the kit does, how the co-op space works, requirements, network ports, logs, restore/rollback.
- `AlienLAN_V70_r102_S120B_19_Missions_Steam_Epic/LICENCES.txt` — licence notices (French): AlienLAN project code (private test distribution), modified Alien: Isolation data that only works with a purchased copy of the game, WebView2 loader, and the full list of bundled Rust libraries with their licences.
- `AlienLAN_V70_r102_S120B_19_Missions_Steam_Epic/missions/CREDITS.txt` — credit and permission for the 19 mission start saves from Nexus Mods mod 139.
- `patch/any-save-join/README.md` — the full technical write-up of our patches (byte sites, hashes, cave behaviour, rollback, test steps).
