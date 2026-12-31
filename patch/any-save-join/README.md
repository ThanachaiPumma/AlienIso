# AlienLAN V70.2 any-save host join + checkpoint spawn detection + teleport + crash guard — Patch A + Patch C + Patch D + Patch E tooling

Patch A makes the AlienLAN V70.2 host leave `WAITING_FOR_MISSION` and become joinable
after loading **any** save (Continue / checkpoint `CHSVxx.ais` / own saves), not only the
19 kit mission starts (`missions/MSSV01..19.ais`).

Patch C makes the driver's mission detector emit `B_FOUND` on checkpoint-spawn saves,
where the player character and the row NPC are separate character ids, so the host's
`B_FOUND` -> `PRECONDITIONS` -> `NET_LEVEL` chain runs instead of looping until abort.

Patch D adds **teleport local player to the other player**: the driver watches the run
directory for a key-press file written by the patched overlay (`bin\alienlan-overlay.exe`,
ALIA-17) and moves the local player next to the remote avatar with the driver's own
`place_local_player` helper.

Patch E (ALIA-26) stops the AI.exe `0xc0000005` crash on co-op checkpoint loads: the
character-command follow update (`CMD_FollowUsingJobs`, Steam RVA `0x12D8B0` / Epic RVA
`0x13DBB0`) writes the follow transform through `[character+0x34EC]` without a null check.
The driver hooks the function in the game process at start-up with a small guard stub that
returns without writing when the follow-data pointer is null.

## What it changes

Targets:

- `bin\alienlan-driver.exe` (original 16,181,760 bytes; image base `0x140000000`, file
  offset = RVA - `0xC00`; patched build 16,186,368 bytes with new `.aliad` and `.aliae`
  sections).
- `bin\alienlan-overlay.exe` (518,144 bytes; image base `0x140000000`, `.text` VA
  `0x140001000` <-> file `0x400`, `.rdata` VA `0x140064000` <-> file `0x62a00`).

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

### Patch D — teleport local player to the other player (ALIA-16)

| Site | VA | File offset | Old bytes | New bytes |
|---|---|---|---|---|
| net tick entry hook | `0x140acb000` | `0xACA400` | `41 57 41 56 41 55 41 54` (push r15/r14/r13/r12) | `E9 FB 80 4A 00 90 90 90` (`jmp 0x140f73100` + 3 nop) |
| new section `.aliad` | `0x140f73000` | `0xF6EA00` (appended, `0xA00` bytes) | (end of file) | cave code + data |
| PE header `NumberOfSections` | header `0x7E` | `0x7E` | `07 00` | `08 00` |
| PE header `SizeOfImage` | header `0xC8` | `0xC8` | `00 30 F7 00` (`0xF73000`) | `00 40 F7 00` (`0xF74000`) |
| PE section table entry 8 | header `0x298` | `0x298` | 40 zero bytes | `.aliad`, vsize `0xA00`, RVA `0xF73000`, raw `0xA00` @ `0xF6EA00`, characteristics `0xE0000060` |

The new section is appended at the end of the file and mapped executable/readable/writable
(`0xE0000060`). All code in it is position independent: internal calls are `rel32`,
Win32 calls go through the driver's own IAT with RIP-relative `call qword ptr [rip+disp]`,
and the hook is a `jmp rel32`, so the patch survives image rebasing (DYNAMIC_BASE) and
needs no relocations.

How the cave works (runs at the top of the driver's net tick `0x140acb000`, which is
called from the net worker `0x140107d40` at `0x140108bb6`):

1. Prologue: the four original pushes (`r15 r14 r13 r12`) are replicated, then flags and
   `rax rcx rdx r8 r9 r10 r11 rbx rbp rdi rsi` are saved; the stack frame is 0x448 bytes
   with the first 0x40 bytes reserved for outgoing stack arguments. At the end everything
   is restored and control resumes at `0x140acb008`.
2. Fast path: `rdx` is the pointer to the session slot (`S = *rdx`, `ctx = S + 0x10`).
   Every 4th tick the cave reads the run directory from the session state
   (`S+0x48` pointer, `S+0x50` length), converts it to UTF-16 (`MultiByteToWideChar`,
   CP_UTF8) and appends `\v70_tp_key.json`.
3. It opens that file (`CreateFileW` GENERIC_READ / share 7 / OPEN_EXISTING), reads up to
   128 bytes (`NtReadFile`), closes it, and parses the compact JSON `{"n":<u64>,"t":<f64>}`
   for the `"n"` value. If the file is missing, unreadable, `n == 0`, or `n` equals the
   last seen value (kept in the `.aliad` data area), the tick continues untouched.
4. On a new `n` it reads the game positions through the driver's own process wrapper:
   wrapper `W = [S+0xb0]`, process handle `[[W+0x78]+0x48]`, remote avatar base
   `[S+0x102c]` (offsets `+0x70/+0x74/+0x78` = x/y/z, `+0x174` = yaw) and local player
   base `[S+0x1030]` (`+0x70/+0x78`). The reads are direct `ReadProcessMemory` calls
   (validated base ranges `0x10000..0x7FFF0000`) so a stale base can never reach the
   driver's panicking read helper.
5. Target = remote position + 0.8 m horizontally toward the local player
   (`0.8 * (A-B)/|A-B|`, same y as the remote avatar, yaw = remote yaw); if the two
   players are within 5 cm the offset falls back to `B + (0.8, 0, 0)`.
6. It calls the driver's own `place_local_player` (`0x140a85550`, `rcx = ctx`,
   `rdx = &{x,y,z,yaw}`), the same helper the driver's `NET_LAN_PARK` and spawn paths use
   to move the local player, then reads the local player position back and computes the
   residual error in cm.
7. It writes one line to the driver's stdout (which the launcher records in
   `driver_<pid>.log.gz`):

```
V70_TP_REMOTE ok=1 why=0 tx_cm=1080 ty_cm=100 tz_cm=2000 err_cm=0 n=1
```

   `ok=1` means `place_local_player` ran and the read-back succeeded (`err_cm` is the
   distance from the target in cm). `ok=0 why=1` means the session was not ready (no
   wrapper/handle, no remote position, invalid base) and nothing was moved; `ok=0 why=4`
   means the read-back after the write failed. `n` is the overlay press counter.
   `last_n` is updated even on failure, so one key press produces exactly one attempt.

The cave was verified statically (capstone disassembly of every instruction, byte-level
checks of every site) and by emulating the real hook entry with Unicorn against stubbed
Win32/driver functions: 4 m offset toward the local player, diagonal offset, coincident
fallback, repeated `n` (no second teleport), missing file, missing `n`, missing wrapper
(logged `ok=0 why=1`), large `n`, plus register/stack restoration on every tick. It has
not been exercised in a live game session yet (see Caveats).

### Patch E — AI.exe CMD_FollowUsingJobs null follow-data guard (ALIA-26)

Background (see `reports/ALIA-25.md` and the v3yr minidumps): the crashing co-op
checkpoint saves (`CHSV00`/`CHSV01`, written 08:00:11 / 08:05:27) lost the character
`30A66052:2E4BC649` from the roster while job/command records still reference it, and the
hidden co-op B character gained ~20-25 command records. On load the game recreates
`B222F72F:9E631DCB` + 3 roster NPCs and then faults in the character-command follow
update method:

- Steam AI.exe RVA `0x12D8B0` (fault `0x12D8E5`), Epic AI.exe RVA `0x13DBB0` (fault
  `0x13DBE5`); vtable entry at handler vtable offset `+0x3BC`; `ret 0xC` thiscall
  `(arg1, arg2, arg3)`.
- It reads `arg3` = follow-command instance (`[esp+0xC]`), `ctx = [arg3+0x34]` (character
  object), `follow = [ctx+0x34EC]` (follow-data sub-object), builds a matrix from `arg1`
  and writes 16 bytes (x, y, z, w) through `follow` with **no null check**. With
  `follow == 0` the store `movss dword ptr [esi], xmm0` faults at `fn+0x35`.
- The sibling method at Steam `0x12D860` / Epic `0x13DB60` (vtable `+0x3B8`) checks both
  pointers and logs `Missing character for CMD_FollowUsingJobs` / `Missing follow data for
  CMD_FollowUsingJobs`, so the engine already treats missing follow data as an expected
  state; only the transform-sync method lacks the guard.
- Skipping the write is safe: the method returns void, the caller (`Steam RVA 0x12CC20` /
  `Epic RVA 0x13CC20`, call site `call [esi+0x3BC]`) ignores `eax`, and the write is the
  method's only side effect.

Why a driver hook instead of patching AI.exe: AI.exe is one of the launcher's 6 hardcoded
A10 files (SHA-256 prefix `CB8A688E`, `game_delta/AI.exe`) and is listed in
`ALIENLAN_PACKAGE.json`; patching it would break the launcher check on every kit and need
an A10/manifest change. The driver hook touches only `bin\alienlan-driver.exe`.

| Site | VA | File offset | Old bytes | New bytes |
|---|---|---|---|---|
| hook site (after GVA hook install `FlushInstructionCache`) | `0x1402e4dc5` | `0x2E41C5` | `8B 05 DD 3A C6 00` (`mov eax, [0x140f488a8]`) | `E9 36 F2 C8 00 90` (`jmp 0x140f74000` + nop) |
| new section `.aliae` | `0x140f74000` | `0xF6F400` (appended, `0x800` bytes) | (end of file) | cave code (987 bytes) + data at `0x140f74400` |
| PE header `NumberOfSections` | header `0x7E` | `0x7E` | `08 00` | `09 00` |
| PE header `SizeOfImage` | header `0xC8` | `0xC8` | `00 40 F7 00` (`0xF74000`) | `00 50 F7 00` (`0xF75000`) |
| PE section table entry 9 | header `0x2C0` | `0x2C0` | 40 zero bytes | `.aliae`, vsize `0x800`, RVA `0xF74000`, raw `0x800` @ `0xF6F400`, characteristics `0xE0000060` |

The hook site runs at driver start-up on every run (t = 0.0, right after the driver's own
GVA hook install; `HOOK_INSTALLED` is logged from the same function). The cave saves all
registers and flags, reads `S = [rsp_entry+0x40]` (session state, set at `0x1402e3ee7`),
`base = [S+0xB4C]` (game module base), `W = [rsp_entry+0x270]` and
`handle = [W+0x48]` (game process handle), then:

1. Calls the driver's own GVA map helper `0x1406D4E90` with the canonical Steam static VA
   `0x52D8B0` (`0x400000 + 0x12D8B0`). It returns `0x400000 + edition RVA` (Epic
   `0x53DBB0`, Steam `0x52D8B0`), so `fn = (ret - 0x400000) + base` resolves the function
   in both editions (Epic base `0x320000` -> `0x45DBB0`, Steam base `0x8F0000` ->
   `0xA1D8B0`).
2. Validates `0x10000 <= fn < 0x7FFF0000`, reads 8 bytes at `fn` with
   `ReadProcessMemory` and requires `8B 44 24 0C 8B 40 34 83` (identical in both
   editions). Any mismatch (unknown build, already patched, map not ready) exits silently
   without touching the game.
3. Allocates a page in the game process (`VirtualAllocEx` `0x1000`, `PAGE_EXECUTE_READWRITE`),
   writes the 28-byte x86 guard stub there and patches the first 7 bytes of the function
   with `E9 <stub - (fn+5)> 90 90`, restores the original page protection, flushes the
   instruction cache and reads the 7 bytes back to verify.
4. Logs one line to the driver's stdout (recorded in `driver_<pid>.log.gz`):

```
V70_FOLLOW_GUARD ok=1 site=0x0045dbb0 stub=0x03c50000
```

5. Restores every register and flag, executes the displaced `mov eax, [0x140f488a8]` and
   jumps back to `0x1402e4dcb`.

The guard stub (28 bytes, position independent):

```
8B 44 24 0C              mov  eax, [esp+0xC]        ; arg3 = follow-command instance
8B 40 34                 mov  eax, [eax+0x34]       ; ctx = character object
85 C0                    test eax, eax
74 09                    jz   +9                    ; ctx == 0 -> original code
83 B8 EC 34 00 00 00     cmp  dword [eax+0x34EC], 0 ; follow-data pointer
74 05                    jz   +5                    ; null -> skip write
E9 <rel32 to fn+7>       jmp  fn+7                   ; original prologue
C2 0C 00                 ret  0xC                    ; return void
```

So a missing follow data sub-object turns the crashing store into a plain `ret 0xC`
(`ctx == 0` keeps the original behavior, which already handles it). The command itself is
not removed; only the transform-sync write is skipped.

The cave is position independent (all calls are `rel32`, data/IAT/global references are
RIP-relative), so it is safe under ASLR. The appended section is inside `SizeOfImage`
(`0xF75000`) and has no relocations.

Verified statically (capstone disassembly of the cave and all targets, PE header checks)
and by emulating the x86 guard stub (Unicorn: `ctx == 0` original path, `follow == 0` skip
with balanced `ret 0xC`, normal 16-byte write) and the full x64 cave entry (Unicorn with
stubbed driver/Win32 calls: Epic base and Steam base resolve the right `fn`, patch and stub
bytes and log line match, all registers/flags/stack restored and `eax` reloaded from
`0x140f488a8`; GVA-map failure, `S == 0` and an already-patched function bail out with no
write and no log). It has not been exercised in a live game session yet (see Caveats).

### Overlay patch — teleport key trigger (ALIA-17)

The patched overlay writes `<run dir>\v70_tp_key.json` when the teleport key is pressed
inside a live session. `<run dir>` is the same directory the overlay already uses for
`v97_spec_key.json` / `v70_overlay.json` (the kit run directory).

| # | Site | VA | File offset | Old bytes | New bytes |
|---|---|---|---|---|---|
| 1 | env parse hook | `0x140002562` | `0x1962` | `BA 0D 00 00 00` | `E9 4F 0F 06 00` |
| 2 | name1 call | `0x140005915` | `0x4D15` | `48 8D 15 46 EA 05 00` | `E8 96 DC 05 00 90 90` (`call cave_name1` `0x1400635B0`) |
| 3 | name1 length | `0x140005921` | `0x4D21` | `41 B8 11 00 00 00` | `90 90 90 90 90 90` |
| 4 | name2 call | `0x14000598F` | `0x4D8F` | `48 8D 15 DD E9 05 00` | `E8 44 DC 05 00 90 90` (`call cave_name2` `0x1400635D8`) |
| 5 | name2 length | `0x14000599B` | `0x4D9B` | `41 B8 15 00 00 00` | `90 90 90 90 90 90` |
| 6 | key dispatcher check | `0x14001410B` | `0x1350B` | `0F B6 84 24 C8 00 00 00 44 8B 94 24 C0 00 00 00` | `E9 18 F4 04 00` + 11 nop |
| 7 | spectator key branch | `0x1400141A9` | `0x135A9` | `44 3B 4A 04 74 14` | `E9 DA F3 04 00 90` |
| 8 | code cave | `0x1400634B6` | `0x628B6` | 327 bytes of `CC` | cave code (327 bytes) |
| 9 | new strings/globals | `0x14007C380` | `0x7AD80` | 69 zero bytes | `v70_tp_key.json`, `v70_tp_key.json.tmp`, `ALIENLAN_TP_KEY` (UTF-16) |

Behavior:

- `ALIENLAN_TP_KEY` is read once at overlay init; first UTF-16 code unit, uppercased if
  `a`-`z`, accepted only if `0`-`9`/`A`-`Z`; default `'T'` (0x54).
- The key fires only when the game window is foreground, chat input is not active, and it
  is a fresh keydown (edge-detected); the keystroke is swallowed by the overlay.
- On trigger the shared press counter `State+0x30` is incremented and the overlay's 150 ms
  writer switches from `v97_spec_key.json` to `v70_tp_key.json`: compact JSON
  `{"n":<u64>,"t":<unix seconds f64>}` written atomically (`.tmp` + rename). The
  spectator key keeps writing `v97_spec_key.json` and clears the teleport flag.
- No file is written until the first teleport key press; `n` starts at 1.
- The overlay patch is position independent as well (all RIP-relative / `rel32`, no new
  relocations, same file size 518,144 bytes).
- ALIA-20 fix: the first ALIA-17 build (`FE193D0A...`) encoded the two writer call sites
  one cave block early — site 2 called `cave_entry` (`0x140063528`) instead of
  `cave_name1` (`0x1400635B0`) and site 4 called `cave_name1` instead of `cave_name2`
  (`0x1400635D8`). The overlay still ran normally while no trigger key was pressed, but
  the first teleport/spectator key press would have jumped into the key dispatcher body
  from the writer instead of returning the file name and length. The fixed build calls
  `cave_name1` / `cave_name2`; `-Action apply` repairs an installed broken build in
  place (the other sites and the cave are identical).
- ALIA-21 fix: the teleport filename lengths in the cave included the trailing NUL
  byte. `cave_name1` passed `0x10` for the 15-char `v70_tp_key.json` and `cave_name2`
  passed `0x14` for the 19-char `v70_tp_key.json.tmp`. The overlay's Rust std rejects
  NULs in WinAPI path strings (`strings passed to WinAPI cannot contain NULs`), so the
  writer failed with `InvalidInput` and `v70_tp_key.json` was never created — the
  teleport key appeared dead even though the key was swallowed. The two `mov r8d`
  immediates in the cave are now `0x0F` and `0x13` (file offsets `0x629D0` and
  `0x629F8`; the instruction sites are `0x629CE` and `0x629F6`). `-Action apply`
  repairs an installed ALIA-20 build (`6D415A19...`, call targets fixed, lengths still
  wrong) and an installed ALIA-17 build (`FE193D0A...`, call targets and lengths wrong)
  in place by fixing the call targets if needed and then the two filename lengths, with
  byte asserts on `0x629D0`/`0x629F8` before and after.

### Driver and overlay hashes

| File | State | SHA-256 |
|---|---|---|
| driver | original | `2539F7F5D243FFE881F7B7BBBACDF738E59AEBD002E78869D1FF92851FC706E5` |
| driver | Patch A only | `D571B018B6ECD6436E9F8E93D9DF37A0F61BDA3B17CC3F257F7A528D6CAFC521` |
| driver | Patch A + Patch C | `BD8B91789191EF7DB6AB40576C3FC21EAC02BAAD29C7FE2346F072BB0FA22188` |
| driver | Patch A + Patch C + Patch D | `B5E4BE28D3705287F12809B0C39770D193AFB7142B1B891A59320F7D24EB56B2` (16,184,320 bytes) |
| driver | Patch A + Patch C + Patch D + Patch E (current) | `0DD80E0ECE2D798C2DAC2E4FC6ED75DDB1FBEDD5CAFB5EBDE13B1C15961914CE` (16,186,368 bytes) |
| overlay | original | `20BB72C0CF805FDB022578A162C8A4A5843E6F265F792D4993CAB17866E1BCF9` |
| overlay | teleport key trigger patch, broken ALIA-17 build (writer call targets and filename lengths wrong) | `FE193D0A1E1926E62B53AFADE3B9C19BDEEA448A5D4E4632D0CA857B4E1D4F25` (518,144 bytes) |
| overlay | teleport key trigger patch, broken ALIA-20 build (writer calls fixed, filename lengths include NUL) | `6D415A191C3D27ADE472C20335B76177C6B4C23500845B30AAD70FF6098DFE8E` (518,144 bytes) |
| overlay | teleport key trigger patch, fixed (current, ALIA-20 calls + ALIA-21 lengths) | `25AB035716E8E004977B006642A9011AB765A467D9355533BA54057AD5CBF76D` (518,144 bytes) |

### Launcher kit identity

The script also keeps the launcher's kit identity check green:

- Updates the `bin/alienlan-driver.exe` and `bin/alienlan-overlay.exe` entries
  (size + SHA-256) in `ALIENLAN_PACKAGE.json`.
- Removes stale `bin\alienlan-driver.exe` and `bin\alienlan-overlay.exe` entries from
  `kit_state\*\hash_cache.json` (the cache key is `sha256|<path>|<size>|<mtime_ns>`;
  rewriting a file changes the mtime, and purging also covers any preserved-timestamp
  copy).
- Recomputes the launcher's kit/build identifier and stores it in the manifest's
  `kit_id` field (see below).

The launcher's check (`AlienLAN.exe` `0x1400c4f00`, called from `0x1400da920`) verifies all
311 manifest entries by size + SHA-256, then checks 6 A10 files against hardcoded SHA-256
prefixes (`game_delta/AI.exe`, `tools/world_manifest_TECH_COMMS.json`,
`candidate/TECH_COMMS/WORLD/COMMANDS.PAK`, `tools/scene_catalog_TECH_COMMS.json`,
`tools/eyes_catalog_TECH_COMMS.json`, `tools/c3_android_catalog_TECH_COMMS.json`). The
driver and overlay are not one of those 6, and `ALIENLAN_PACKAGE.json` itself is not
checked against a hardcoded digest.

### Kit identifier (`kit_id`)

The launcher also checks the payload's build identifier (`AlienLAN.exe` `0x140207210`,
`Payload du kit - build identifier mismatch`): it compares the manifest's `kit_id` string
with an identifier computed in `0x14022bd10`. That computed id is:

```
"lanv2-" + first 12 lowercase hex chars of SHA-256(compact JSON of ALIENLAN_PACKAGE.json
           with the top-level "kit_id" member removed, keys in file order, no whitespace)
```

Because updating the manifest entries changes those hashed bytes, the computed id
changes too:

| State | `kit_id` | manifest SHA-256 |
|---|---|---|
| original | `lanv2-6940a9d801a3` | `AA0FD1218B68A7FBD886F3B5408A2FEBB568945AD059A78CF81376F7616D7155` |
| Patch A only | `lanv2-69d0b150bebb` | |
| Patch A + Patch C | `lanv2-d6b893db194b` | `5F2B0AA576C73E0D51AE4B11053B7C11689A45622E5D1765419FEF4BC36A1921` |
| Patch A + C + D + broken ALIA-17 overlay | `lanv2-7a2ced3e50fb` | `A5D473B3850E464B4935A4B5B7B27183994E2BEC4D4190437F01EBEB16421B15` |
| Patch A + C + D + fixed overlay patch | `lanv2-0496bd85fc12` | `75AC0955F8EF77D0C2D8D433DFBB22938C148FC9619BD667E54FCF7060E27DFF` |
| Patch A + C + D + E + ALIA-20 overlay patch (filename lengths include NUL) | `lanv2-1cdd1d1d03d1` | `BCE64B8C4E68893518859761A8C356CCA943D0112F5951414D8589446FBC19C1` |
| Patch A + C + D + E + ALIA-21 overlay patch (current) | `lanv2-0e7db60fbf08` | `4140EB098129004F20816542DC6C2BD7C50496390F11B155D89E5CA4E36F2080` |

The script rewrites `kit_id` in `ALIENLAN_PACKAGE.json` to the new value. `kit_id` itself
is not part of the hash, so the value is stable. `AlienLAN.exe` is **not** modified.

The advertised HOST/JOIN compatibility id (`Compatibilité HOST / JOIN` and `Identifiant
du kit` in `launcher.log`) becomes `lanv2-0e7db60fbf08` with all patches applied. Both PCs
must run the same patched kit (same driver + overlay + manifest entries) for their ids to
match.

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

`-KitRoot` is the folder containing `AlienLAN.exe`, `ALIENLAN_PACKAGE.json`,
`bin\alienlan-driver.exe` and `bin\alienlan-overlay.exe`. On IAMANIGGER that is
`E:\Games\AlienIsolation`; on v3yr it is
`C:\Users\v3y\Downloads\AlienLAN_V70_r102_S120B_19_Missions_Steam_Epic`. The script
auto-detects `kit_state\*\hash_cache.json` / `kit_state\*\patch_backup` under the kit
root. Optional `-BackupDir` and `-StateRoot` override the defaults.

Apply is idempotent and accepts five known driver states (original -> Patch A + C + D + E,
Patch A only -> Patch C + D + E, Patch A + C -> Patch D + E, Patch A + C + D -> Patch E,
final -> no-op) and four overlay states (original -> patched, fixed -> no-op, broken ALIA-20 build -> filename lengths
repaired in place, broken ALIA-17 build -> writer call targets and filename lengths repaired in place).
It refuses to patch any other driver or overlay build, or a file whose patch-site bytes
are mixed. It requires pristine backups
of the original driver, overlay and manifest in `kit_state\<PC>\patch_backup\`
(`alienlan-driver.exe.orig`, `alienlan-overlay.exe.orig`,
`ALIENLAN_PACKAGE.json.orig`, `patch_meta.json`) before changing anything: if a backup is
missing and the installed file is not the original, apply refuses and tells you to pass
`-BackupDir` pointing at a folder that holds the pristine backups (or to restore the
originals first). Re-running apply on an already patched kit only refreshes the manifest
entries / `kit_id` if needed and purges stale hash-cache entries.

## Rollback

`-Action rollback` restores the three backups (driver, overlay, manifest), which also
restores the original `kit_id` `lanv2-6940a9d801a3` and removes Patch A, Patch C, Patch D,
Patch E and the overlay patch; it verifies the original driver and overlay SHA-256, the restored
manifest entries and that the restored `kit_id` matches its computed id (and the original
`lanv2-6940a9d801a3`), and purges driver/overlay entries from `hash_cache.json`. Manual
fallback: copy `kit_state\<PC>\patch_backup\alienlan-driver.exe.orig` over
`bin\alienlan-driver.exe`, `alienlan-overlay.exe.orig` over `bin\alienlan-overlay.exe`
and `ALIENLAN_PACKAGE.json.orig` over `ALIENLAN_PACKAGE.json`, then delete the
driver/overlay keys from `kit_state\<PC>\hash_cache.json` (or delete the cache file; it is
rebuilt).

## Testing the teleport in game

1. Apply the script on both PCs (kit id must read `lanv2-0e7db60fbf08` on both), start a
   LAN host/join session until both players are in the level (driver log shows
   `NET_BOOT_APPLIED` / the launcher shows the session running).
2. Optional: set `ALIENLAN_TP_KEY` (e.g. `ALIENLAN_TP_KEY=G`) in the environment that
   launches the overlay; default is `T`.
3. In game, press the key once. The overlay writes
   `kit_state\<PC>\runs\<stamp>_<role>\v70_tp_key.json` with `{"n":1,...}`.
4. Within one net tick the driver reads it, teleports the local player next to the other
   player and appends one line to the driver log:

```
V70_TP_REMOTE ok=1 why=0 tx_cm=... ty_cm=... tz_cm=... err_cm=... n=1
```

   The local character should now stand 0.8 m from the other player, facing the same
   direction. Pressing again increments `n` and teleports again to the other player's
   current position. If the session is not live (no remote avatar / no game handle yet),
   the log shows `ok=0 why=1` and nothing moves.

## Testing the crash fix (Patch E)

1. Apply the script on both PCs (kit id `lanv2-0e7db60fbf08` on both). The driver log of
   every run should contain one line near the top:
   `V70_FOLLOW_GUARD ok=1 site=0x0045dbb0 stub=0x...` (Epic: `site=0x0045dbb0`, Steam:
   `site=0x00a1d8b0`). If that line is missing, the hook did not install (unknown
   AI.exe build, map not ready) and the game behaves exactly as before.
2. Load a co-op checkpoint save that used to crash (`CHSV00`/`CHSV01`). The load should
   proceed past the previous fault point (no `0xc0000005` in AI.exe at `0x45dbe5` /
   `0xa1d8e5`).
3. If a follow command has no follow-data sub-object, its transform-sync update is skipped
   for that tick (the command stays in the queue; the sibling `CMD_FollowUsingJobs` method
   already handles the same missing data and logs `Missing follow data for
   CMD_FollowUsingJobs`).

## Caveats

- `AlienLAN.exe` is not modified. The only files touched are `bin\alienlan-driver.exe`,
  `bin\alienlan-overlay.exe`, `ALIENLAN_PACKAGE.json` (the two size/SHA-256 entries and
  `kit_id`), and the driver/overlay entries in `kit_state\*\hash_cache.json`.
- Patches C, D and E are verified statically (byte sites, disassembly, script round-trip on
  copies; Patch D and Patch E also emulated end to end with Unicorn) and installed on
  IAMANIGGER. The in-game behaviour of the teleport (whether the game accepts a target
  0.8 m from the remote avatar without a physics/navmesh correction, and whether a single
  `place_local_player` call is enough outside the spawn/park paths) is still to be
  confirmed live by Thana with the key press described above.
- Patch E is a guard, not a save repair: it stops the crash by skipping the transform write
  when the follow-data pointer is null, so the corrupted co-op checkpoint should load, but
  the follow command for the missing character will not sync its transform until the game
  recreates the character/follow data (or never, if the save stays inconsistent). Whether
  the game behaves acceptably afterwards (no later crash from the same dangling command
  records) is to be confirmed live. The hook is installed in the game process at driver
  start-up, not in the save; if the driver fails to resolve/patch the function the game
  behaves as before (crashes on those saves).
- Patch E does not patch AI.exe, so the A10 hardcoded hashes (`game_delta/AI.exe`
  `CB8A688E...`) and the manifest's AI.exe entry stay valid.
- The teleport target is the remote avatar's *current* game position (read from the same
  base the driver uses for its `B_after_apply` diagnostics), so it follows the other
  player as they move; it is not the last received network snapshot.
- Patch C: site 2 changes one behavior: when the created-character ring holds more than
  one match for the row NPC, the driver now takes the newest match and emits `B_FOUND`
  instead of logging `ABORT ... duplicate B creations` and stopping. Mission-start saves
  (single match) are unaffected.
- Both PCs must run the same patched kit (`lanv2-0e7db60fbf08`) for the HOST/JOIN
  compatibility ids to match.
- A+C-only state (no Patch D, original overlay, for isolating load crashes): restore
  the pristine driver, overlay and manifest from `kit_state\<PC>\patch_backup\`
  (`alienlan-driver.exe.orig`, `alienlan-overlay.exe.orig`,
  `ALIENLAN_PACKAGE.json.orig`), then apply the Patch A + C script from commit
  `dc9c1a5` (`git show dc9c1a5:patch/any-save-join/apply_patch_a.ps1 > apply_ac.ps1`
  and run it with `-Action apply`). Result: driver `BD8B9178...`, original overlay
  `20BB72C0...`, `kit_id` `lanv2-d6b893db194b` — the kit used for the last known-good
  runs on 2026-12-31 07:34-07:56.
- The pristine kit copy in this repository (`AlienLAN_V70_r102_S120B_19_Missions_Steam_Epic\`)
  is **not** modified; only the installed kit root is patched.
- Launcher "Repair" / "Restore" actions may reinstall the original driver, overlay and
  manifest; re-run `-Action apply` afterwards.
- Do not commit binaries or game files; this folder contains text tooling only (the
  patcher carries the Patch D cave, the Patch E cave and the overlay patch bytes as hex
  constants).
