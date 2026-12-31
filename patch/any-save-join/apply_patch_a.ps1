<#
.SYNOPSIS
  Apply or roll back ALIA Patch A + Patch C + Patch D + Patch E on AlienLAN V70.2
  (any-save host join, checkpoint-spawn mission detection, teleport to the other
  player, AI.exe CMD_FollowUsingJobs null follow-data guard) and the matching
  overlay trigger patch (ALIA-17, fixed ALIA-20/ALIA-21).

.DESCRIPTION
  Patch A NOPs the two conditional skips around the driver's session state machine
  in bin\alienlan-driver.exe (file offsets 0x0FB2C4 and 0x0FB2D9, six 0x90 bytes each)
  so the host leaves WAITING_FOR_MISSION after loading any save, not only the
  mission-start saves.

  Patch C makes the mission detector accept checkpoint-spawn saves (ALIA-13). It
  changes two instructions in the same driver:
    0x2E799B  74 48              -> EB 48                 (je -> jmp into the scan path)
    0x2E7A32  0F 87 88 15 00 00  -> 0F 87 09 14 00 00     (ja abort -> ja take-newest)

  Patch D adds "teleport local player to the other player" (ALIA-16). It hooks the
  driver's net tick 0x140acb000 (file offset 0xACA400: the four prologue pushes are
  replaced by a jmp into a new executable section) and appends a new PE section
  ".aliad" at file offset 0xF6EA00 (RVA 0xF73000, 0xA00 bytes). On every 4th tick the
  cave looks for <run dir>\v70_tp_key.json (written by the patched overlay on a key
  press). When its monotonic counter "n" changes, the cave reads the remote avatar (B)
  and local player (A) world positions from game memory, computes
  target = B + 0.8 m toward A (fallback B + (0.8, 0, 0), yaw = B yaw), calls the
  driver's own place_local_player (0x140a85550) and logs one line to stdout:
    V70_TP_REMOTE ok=<0|1> why=<0|1|4> tx_cm=<..> ty_cm=<..> tz_cm=<..> err_cm=<..> n=<n>
  (why=1: session not ready / no remote position / no game handle; why=4: post-write
  read-back failed). No-op when the session is not live or no key file exists.

  Patch E (ALIA-26) stops the AI.exe 0xc0000005 crash in the character-command
  follow update (Steam RVA 0x12D8B0 / Epic RVA 0x13DBB0, fault at +0x35: it writes
  the follow transform through [character+0x34EC] without a null check when the
  follow-data sub-object is missing). It appends a second executable section
  ".aliae" at file offset 0xF6F400 (RVA 0xF74000, 0x800 bytes) and patches driver
  code at file offset 0x2E41C5 (VA 0x1402E4DC5, right after the GVA hook install
  FlushInstructionCache) with a jmp into the new cave. On every driver start the
  cave resolves the function address through the driver's own GVA map
  (0x1406D4E90, Steam RVA 0x12D8B0 -> Epic 0x13DBB0), verifies the function's
  first 8 bytes (8B 44 24 0C 8B 40 34 83), allocates a page in the game process,
  writes a 28-byte x86 guard stub there and patches the first 7 function bytes
  with jmp stub + 2 nops. The stub checks arg3->ctx (arg3+0x34) and ctx+0x34EC:
  when the follow-data pointer is null it returns 0xC without writing (the void
  update is skipped); otherwise it runs the original prologue. The cave logs one
  line to stdout when the patch is installed:
    V70_FOLLOW_GUARD ok=1 site=0x<fn> stub=0x<page>
  and silently skips when any check fails (already patched, unknown bytes, map
  not ready). AI.exe and AlienLAN.exe are not modified.

  The overlay patch (bin\alienlan-overlay.exe, ALIA-17) makes the overlay write that
  key file: env ALIENLAN_TP_KEY (default 'T'), foreground game window, chat inactive,
  edge-detected; the key is swallowed and the shared press counter State+0x30 is
  incremented and written atomically as compact JSON {"n":<u64>,"t":<f64>} to
  <run dir>\v70_tp_key.json. The overlay's spectator key keeps writing
  v97_spec_key.json as before. ALIA-20 fixed the two writer call sites: the
  original ALIA-17 build called cave_entry (0x140063528) instead of cave_name1
  (0x1400635b0) for the base name and cave_name1 instead of cave_name2
  (0x1400635d8) for the .tmp name, which would jump into the key dispatcher on the
  first teleport/spectator key press. ALIA-21 fixed the two teleport filename lengths
  in the cave: they included the trailing NUL (0x10 for the 15-char "v70_tp_key.json",
  0x14 for the 19-char "v70_tp_key.json.tmp"), which the overlay's Rust std rejects
  ("strings passed to WinAPI cannot contain NULs"), so the writer failed and the key
  file was never created. They are now 0x0f and 0x13. Apply also repairs an installed
  ALIA-17 build (SHA-256 FE193D0A...) or ALIA-20 build (SHA-256 6D415A19...) in place.

  The script also updates the driver and overlay [size, SHA-256] entries in
  ALIENLAN_PACKAGE.json so the launcher's "Identite du kit" check stays green, and
  removes stale driver/overlay entries from hash_cache.json (the cache key includes
  the file mtime, so a rewritten file would miss anyway; purging keeps the cache tidy
  and covers preserved timestamps).

  Because the manifest changed, the launcher's computed kit/build identifier changes
  too. That identifier is "lanv2-" + the first 12 hex chars of SHA-256 over the compact
  JSON of ALIENLAN_PACKAGE.json with the top-level "kit_id" member removed (keys in
  file order, no whitespace). The script recomputes it and stores it in the manifest's
  "kit_id" field, so the launcher's "Payload du kit" check passes again. The field
  itself is not part of the hash, so the value is stable. AlienLAN.exe is not modified.

  The script accepts the pristine driver, the Patch A-only driver, the Patch A + Patch C
  driver, the Patch A + C + D driver and the final Patch A + C + D + E driver (apply
  is idempotent); for the overlay it
  accepts the original, the fixed patch build, the broken ALIA-20 build (lengths repaired
  in place) and the broken ALIA-17 build (call targets and lengths repaired in place).
  Any other driver or overlay build is refused. Rollback restores the pristine
  driver, overlay and manifest from the backup directory, removing all patches.

  Works for any kit root that contains AlienLAN.exe, ALIENLAN_PACKAGE.json,
  bin\alienlan-driver.exe and bin\alienlan-overlay.exe (IAMANIGGER:
  E:\Games\AlienIsolation; v3yr: the AlienLAN_V70_r102_S120B_19_Missions_Steam_Epic
  folder in Downloads).

.PARAMETER KitRoot
  Kit root directory (default E:\Games\AlienIsolation).

.PARAMETER Action
  apply (default), rollback, or status.

.PARAMETER BackupDir
  Where the original driver, overlay and manifest are kept. Default:
  <KitRoot>\kit_state\<PC>\patch_backup (falls back to <KitRoot>\kit_state\patch_backup).

.PARAMETER StateRoot
  Override the kit_state directory whose hash_cache.json should be purged. By default
  every hash_cache.json under <KitRoot>\kit_state\*\ is processed.

.EXAMPLE
  powershell -NoProfile -ExecutionPolicy Bypass -File apply_patch_a.ps1 -KitRoot "E:\Games\AlienIsolation" -Action apply

.EXAMPLE
  powershell -NoProfile -ExecutionPolicy Bypass -File apply_patch_a.ps1 -KitRoot "E:\Games\AlienIsolation" -Action status

.EXAMPLE
  powershell -NoProfile -ExecutionPolicy Bypass -File apply_patch_a.ps1 -KitRoot "E:\Games\AlienIsolation" -Action rollback
#>
[CmdletBinding()]
param(
    [string]$KitRoot = "E:\Games\AlienIsolation",
    [ValidateSet("apply", "rollback", "status")]
    [string]$Action = "apply",
    [string]$BackupDir = "",
    [string]$StateRoot = ""
)

$ErrorActionPreference = "Stop"

$DriverRel = "bin\alienlan-driver.exe"
$OverlayRel = "bin\alienlan-overlay.exe"
$ManifestName = "ALIENLAN_PACKAGE.json"
$DriverKey = "bin/alienlan-driver.exe"
$OverlayKey = "bin/alienlan-overlay.exe"

$OrigDriverSha = "2539F7F5D243FFE881F7B7BBBACDF738E59AEBD002E78869D1FF92851FC706E5"
$PatchADriverSha = "D571B018B6ECD6436E9F8E93D9DF37A0F61BDA3B17CC3F257F7A528D6CAFC521"
$PatchACDriverSha = "BD8B91789191EF7DB6AB40576C3FC21EAC02BAAD29C7FE2346F072BB0FA22188"
$PatchACDDriverSha = "B5E4BE28D3705287F12809B0C39770D193AFB7142B1B891A59320F7D24EB56B2"
$FinalDriverSha = "0DD80E0ECE2D798C2DAC2E4FC6ED75DDB1FBEDD5CAFB5EBDE13B1C15961914CE"
$OrigOverlaySha = "20BB72C0CF805FDB022578A162C8A4A5843E6F265F792D4993CAB17866E1BCF9"
$PatchedOverlaySha = "25AB035716E8E004977B006642A9011AB765A467D9355533BA54057AD5CBF76D"
$BrokenOverlaySha = "FE193D0A1E1926E62B53AFADE3B9C19BDEEA448A5D4E4632D0CA857B4E1D4F25"
$BrokenLenOverlaySha = "6D415A191C3D27ADE472C20335B76177C6B4C23500845B30AAD70FF6098DFE8E"
$OrigManifestSha = "AA0FD1218B68A7FBD886F3B5408A2FEBB568945AD059A78CF81376F7616D7155"
$OrigKitId = "lanv2-6940a9d801a3"
$PatchDescription = "ALIA Patch A (NOP 0x0FB2C4, 0x0FB2D9) + Patch C (0x2E799B 74 48 to EB 48, 0x2E7A32 0F 87 88 15 00 00 to 0F 87 09 14 00 00) + Patch D (hook 0xACA400 -> .aliad cave at 0xF6EA00) + Patch E (hook 0x2E41C5 -> .aliae cave at 0xF6F400; AI.exe CMD_FollowUsingJobs null follow-data guard) in bin/alienlan-driver.exe; overlay teleport key trigger patch (ALIA-17, writer call targets fixed in ALIA-20, teleport filename lengths fixed in ALIA-21) in bin/alienlan-overlay.exe"

$PatchASites = @(
    @{ Offset = 0x0FB2C4; Old = '0F8599060000'; New = '909090909090' },
    @{ Offset = 0x0FB2D9; Old = '0F8584060000'; New = '909090909090' }
)
$PatchCSites = @(
    @{ Offset = 0x2E799B; Old = '7448'; New = 'EB48' },
    @{ Offset = 0x2E7A32; Old = '0F8788150000'; New = '0F8709140000' }
)
$PatchDSite = @{ Offset = 0xACA400; Old = '4157415641554154'; New = 'E9FB804A00909090' }
$PatchESite = @{ Offset = 0x2E41C5; Old = '8B05DD3AC600'; New = 'E936F2C80090' }
$CaveOffset = 0xF6EA00
$CaveSize = 0xA00
$CaveEOffset = 0xF6F400
$CaveESize = 0x800
$CaveHex = '00000000000000000000000000000000000000000000000000000000000000005C007600370030005F00740070005F006B00650079002E006A0073006F006E0000000000000000007B14AE47E17A643F9A9999999999E93F0000000000005940000000000000F0BF5637305F54505F52454D4F5445206F6B3D000000207768793D0000002074785F636D3D002074795F636D3D0020747A5F636D3D00206572725F636D3D206E3D000A00000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000041574156415541549C5051524150415141524153535557564881EC480400004885D20F84BA060000488B324885F60F84AE0600008B05CEFEFFFFFFC08905C6FEFFFFA9030000000F85950600004C8B46484C8B4E504D85C00F84840600004983F9030F827A0600004981F9DC0000000F876D060000B9E9FD000031D24C8D5424404C8954242048C744242800010000FF1553B5EFFF85C00F844506000089C14C8D5424404D8D144A4C8D1D71FEFFFF498B03498902498B430849894208498B431049894210498B43184989421866418B43206641894220488D4C2440BA0000008041B8070000004531C948C74424200300000048C74424288000000048C744243000000000FF150DB3EFFF4883F8FF0F84CD0500004885C00F84C40500004989C448C78424E00200000000000048C78424E8020000000000004C89E131D24531C04531C9488D8424E00200004889442420488D842440020000488944242848C74424308000000048C74424380000000048C744244000000000FF15D1B5EFFF4189C54C89E1FF156DB2EFFF4585ED0F854E0500004C8BB424E80200004983FE040F823C050000488D9C24400200004831C94C39F10F8328050000803C0B227522488D41034C39F00F8315050000807C0B016E750E807C0B02227507807C0B033A740548FFC1EBCA4883C1044C39F10F83EE0400000FB6040B3C20750548FFC1EBEA4D31FF31ED4C39F1731A0FB6040B83E83083F809770E4D6BFF0A4901C748FFC1FFC5EBE185ED0F84B50400004D85FF0F84AC040000488B05C3FCFFFF4C39F80F849C0400004C893DB3FCFFFF48C78424C00200000000000048C78424C80200000000000048C78424D00200000000000048C78424D802000000000000488BBEB00000004885FF0F848F020000488B47784885C00F84820200004C8B60484D85E40F8475020000448BAE2C100000448BB6301000004181FD000001000F825A0200004181FD0000FF7F0F834D0200004181FE000001000F82400200004181FE0000FF7F0F83330200004489EA83C270E81204000084C00F8420020000F20F118424000300004489EA83C274E8F603000084C00F8404020000F20F118424080300004489EA83C278E8DA03000084C00F84E8010000F20F118424100300004489EA81C274010000E8BB03000084C07504660F57C0F20F118424180300004489F283C270E89F03000084C00F84AD010000F20F118424200300004489F283C278E88303000084C00F8491010000F20F11842428030000F20F108C2420030000F20F10942400030000F20F5CCAF20F109C2428030000F20F10A42410030000F20F5CDC660F28E9F20F59E9660F28C3F20F59C3F20F58E8660F2E2D6CFBFFFF7329F20F10056AFBFFFFF20F58C2F20F118424C0020000F20F10842410030000F20F118424D0020000EB32F20F51EDF20F10053DFBFFFFF20F5EC5F20F59C8F20F59D8F20F58CAF20F58DCF20F118C24C0020000F20F119C24D0020000F20F10842408030000F20F118424C8020000F20F10842418030000F20F118424D8020000488D4E10488D9424C0020000E8E21FB1FFC784244003000001000000C784244403000000000000EB004489F283C270E87502000084C0745EF20F108C24C0020000F20F5CC1F20F118424300300004489F283C278E85002000084C07439F20F108C24D0020000F20F5CC1F20F10942430030000F20F59D2F20F59C0F20F58D0F20F51D2F20F591570FAFFFFF20F11942438030000EB52C784244003000000000000C784244403000004000000F20F10154FFAFFFFF20F11942438030000EB29C784244003000000000000C784244403000001000000F20F101526FAFFFFF20F11942438030000EB00488DBC2448030000488D0D14FAFFFFBA11000000E8EB0100008B8C2440030000E8F4010000488D0D0BFAFFFFBA05000000E8CE0100008B8C2444030000E8D7010000488D0DF6F9FFFFBA07000000E8B1010000F20F108424C0020000F20F5905AFF9FFFFF2480F2CC8E8AB010000488D0DD2F9FFFFBA07000000E885010000F20F108424C8020000F20F590583F9FFFFF2480F2CC8E87F010000488D0DAEF9FFFFBA07000000E859010000F20F108424D0020000F20F590557F9FFFFF2480F2CC8E853010000488D0D8AF9FFFFBA08000000E82D010000F20F10842438030000F2480F2CC8E82F010000488D0D6EF9FFFFBA03000000E8090100004C89F9E816010000488D0D59F9FFFFBA01000000E8F0000000488B05B0F8FFFF4885C0751DB9F5FFFFFFFF1508AFEFFF4883F8FF746C4885C074674889058EF8FFFF48C78424E00200000000000048C78424E8020000000000004889C131D24531C04531C94C8D9424E00200004C895424204C8D9424480300004C895424284989FB4D29D34C895C243048C74424380000000048C744244000000000FF1586B0EFFF4881C4480400005E5F5D5B415B415A415941585A59589D415C415D415E415FE90278B5FF4883EC084C89E14C8D84240003000041B904000000488D8424080300004889442420FF15FAAEEFFF85C07410F30F5A842400030000B0014883C408C331C04883C408C34885D2740F8A01880748FFC148FFC748FFCA75F1C34883EC304885C97909C6072D48FFC748F7D94C8D4424284889C849C7C10A0000004831D249F7F180C23049FFC84188104885C075EC4C8D4C2428418A00880748FFC749FFC04D39C872F04883C430C3000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000'
$CaveEHex = '9C50515253555657415041514152415341544155415641574889E54881EC000200004883E4F0C78424C0010000000000004C8BA5C00000004D85E40F843E030000458BAC244C0B00004585ED0F842D030000488B85F00200004885C00F841D0300004C8B70484D85F60F8410030000B9B0D85200E8170E76FF2D000040004401E84189C74181FF000001000F82EE0200004181FF0000FF7F0F83E10200004C89F14489FA4C8D44246041B908000000488D4424504889442420E892E2DCFF85C00F84B902000048837C2450080F85AD020000817C24608B44240C0F859F020000817C24648B4034830F85910200004C89F131D241B80010000041B90030000048C744242040000000E8B3E3DCFF4885C00F8469020000483D0000FF7F0F835D0200004889C3C78424800000008B44240CC78424840000008B40340066C784248700000085C066C78424890000007409C784248B00000083B8EC3466C784248F0000000000C68424910000000066C78424920000007405C6842494000000E94489F829D883E8128984249500000066C7842499000000C20CC684249B000000004C89F14889DA4C8D84248000000041B91C000000488D4424504889442420E8DEE1DCFF85C00F84B501000048837C24501C0F85A90100004C89F14489FA41B80700000041B940000000488D4424584889442420E8D9E2DCFF85C00F8480010000C6442470E989D84429F883E8058944247166C744247590904C89F14489FA4C8D44247041B907000000488D4424504889442420E869E1DCFF85C00F844001000048837C2450070F85340100004C89F14489FA41B807000000448B4C2458488D8424C80100004889442420E862E2DCFF4C89F14489FA41B807000000E8B1E0DCFF4C89F14489FA4C8D44246041B908000000488D4424504889442420E8B1E0DCFF85C00F84D800000048837C2450080F85CC000000807C2460E90F85C10000008B442471394424610F85B3000000488DBC24A0000000488D3525010000B91D000000E8C00000004489F8E8CB000000488D352C010000B908000000E8A700000089D8E8B3000000488D3524010000B901000000E88F000000B9F5FFFFFFFF1557A3EFFF4883F8FF744D4885C074484889C131D24531C04531C94C8D9424A00100004C895424204C8D9424A00000004C895424284989FB4D29D34C895C243048C74424380000000048C744244000000000FF15F4A4EFFFC78424C0010000010000004889EC415F415E415D415C415B415A415941585F5E5D5B5A59589D8B050845FDFFE9260A37FF85C9740E8A06880748FFC648FFC7FFC975F2C389C2B908000000C1C20489D083E00F3C0A72040457EB020430880748FFC7FFC975E5C3000000000000000000000000000000000000000000000000000000000000000000000000005637305F464F4C4C4F575F4755415244206F6B3D3120736974653D307800000020737475623D307800000000000000000A000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000'
$DriverHeaderEdits = @(
    @{ Offset = 0x7E; Old = '0700'; New = '0800' },
    @{ Offset = 0xC8; Old = '0030F700'; New = '0040F700' },
    @{ Offset = 0x298; Old = ('00' * 40); New = '2E616C6961640000000A00000030F700000A000000EAF600000000000000000000000000600000E0' }
)
$DriverEHeaderEdits = @(
    @{ Offset = 0x7E; Old = '0800'; New = '0900' },
    @{ Offset = 0xC8; Old = '0040F700'; New = '0050F700' },
    @{ Offset = 0x2C0; Old = ('00' * 40); New = '2E616C6961650000000800000040F7000008000000F4F600000000000000000000000000600000E0' }
)

$OverlaySites = @(
    @{ Offset = 0x1962; Old = 'BA0D000000'; New = 'E94F0F0600' },
    @{ Offset = 0x4D15; Old = '488D1546EA0500'; New = 'E896DC05009090' },
    @{ Offset = 0x4D21; Old = '41B811000000'; New = '909090909090' },
    @{ Offset = 0x4D8F; Old = '488D15DDE90500'; New = 'E844DC05009090' },
    @{ Offset = 0x4D9B; Old = '41B815000000'; New = '909090909090' },
    @{ Offset = 0x1350B; Old = '0FB68424C8000000448B9424C0000000'; New = 'E918F404009090909090909090909090' },
    @{ Offset = 0x135A9; Old = '443B4A047414'; New = 'E9DAF3040090' },
    @{ Offset = 0x628B6; Old = ('CC' * 327); New = '4881EC00010000488D0DE48E01004889E241B840000000E8DEFCFFFFBA5400000085C074280FB70C2480F961720880F97A770380E92080F930721280F939760A80F941720880F95A77030FB6D18915F7AA01004881C400010000BA0D000000488B742440488D0D650C0000E946F0F9FF90900FB68424C8000000443B0DC9AA010075424584C0743684C07439807944007533803DB6AA0100007512C605ADAA010001C605A5AA01000148FF4130B8010000004883C4705B5F5E415E415FC3C6058AAA010000448B9424C0000000E9930BFBFF443B4A04740C8B420885C074104139C2750BC60563AA01000048FF4130E91D0CFBFF909090909090803D4DAA010000750E488D15A20D000041B811000000C3488D15B28D010041B80F000000C3909090803D25AA010000750E488D158B0D000041B815000000C3488D159A8D010041B813000000C3' },
    @{ Offset = 0x7AD80; Old = ('00' * 69); New = '7637305F74705F6B65792E6A736F6E007637305F74705F6B65792E6A736F6E2E746D70000000000041004C00490045004E004C0041004E005F00540050005F004B00450059' }
)
$OverlayFixSites = @(
    @{ Offset = 0x4D15; Old = 'E80EDC05009090'; New = 'E896DC05009090' },
    @{ Offset = 0x4D8F; Old = 'E81CDC05009090'; New = 'E844DC05009090' }
)
$OverlayLenFixSites = @(
    @{ Offset = 0x629D0; Old = '10'; New = '0F' },
    @{ Offset = 0x629F8; Old = '14'; New = '13' }
)

$Utf8NoBom = New-Object System.Text.UTF8Encoding($false)

function Convert-HexToBytes {
    param([string]$Hex)
    $h = ($Hex -replace '\s', '')
    if ($h.Length % 2 -ne 0) { throw "Hex string has odd length" }
    $b = New-Object byte[] ($h.Length / 2)
    for ($i = 0; $i -lt $b.Length; $i++) {
        $b[$i] = [System.Convert]::ToByte($h.Substring($i * 2, 2), 16)
    }
    return ,$b
}

function Get-Sha256Hex {
    param([string]$Path)
    $sha = [System.Security.Cryptography.SHA256]::Create()
    $fs = [System.IO.File]::OpenRead($Path)
    try {
        $hash = $sha.ComputeHash($fs)
    } finally {
        $fs.Dispose()
        $sha.Dispose()
    }
    return ([System.BitConverter]::ToString($hash)).Replace("-", "")
}

function Get-BytesSha256Hex {
    param([byte[]]$Bytes)
    $sha = [System.Security.Cryptography.SHA256]::Create()
    try {
        $hash = $sha.ComputeHash($Bytes)
    } finally {
        $sha.Dispose()
    }
    return ([System.BitConverter]::ToString($hash)).Replace("-", "")
}

function Get-ManifestKitId {
    param([string]$ManifestPath)
    $txt = [System.IO.File]::ReadAllText($ManifestPath, [System.Text.Encoding]::UTF8)
    $obj = $txt | ConvertFrom-Json
    $prop = $obj.PSObject.Properties["kit_id"]
    if ($null -eq $prop -or $prop.Value -isnot [string]) {
        throw "Manifest $ManifestPath has no string kit_id"
    }
    return [string]$prop.Value
}

function Get-ComputedKitId {
    param([string]$ManifestText)
    $obj = $ManifestText | ConvertFrom-Json
    $names = @($obj.PSObject.Properties.Name)
    if ($names.Count -lt 1 -or $names[0] -ne "kit_id") {
        throw "Manifest layout unexpected: first top-level key is not kit_id"
    }
    $rx = New-Object System.Text.RegularExpressions.Regex('\A(\s*\{\s*)"kit_id"\s*:\s*"(?:[^"\\]|\\.)*"\s*,\s*')
    $without = $rx.Replace($ManifestText, '${1}', 1)
    if ($without -eq $ManifestText) {
        throw "Could not remove top-level kit_id from manifest text"
    }
    $sb = New-Object System.Text.StringBuilder
    $inString = $false
    $escape = $false
    foreach ($ch in $without.ToCharArray()) {
        if ($inString) {
            [void]$sb.Append($ch)
            if ($escape) { $escape = $false }
            elseif ($ch -eq '\') { $escape = $true }
            elseif ($ch -eq '"') { $inString = $false }
        } else {
            if ($ch -eq '"') {
                $inString = $true
                [void]$sb.Append($ch)
            } elseif ($ch -eq ' ' -or $ch -eq "`t" -or $ch -eq "`r" -or $ch -eq "`n") {
            } else {
                [void]$sb.Append($ch)
            }
        }
    }
    $compact = $sb.ToString()
    $check = $compact | ConvertFrom-Json
    if ($null -ne $check.PSObject.Properties["kit_id"]) {
        throw "Computed-id input still contains kit_id"
    }
    $bytes = [System.Text.Encoding]::UTF8.GetBytes($compact)
    $sha = [System.Security.Cryptography.SHA256]::Create()
    try {
        $hash = $sha.ComputeHash($bytes)
    } finally {
        $sha.Dispose()
    }
    $hex = ([System.BitConverter]::ToString($hash)).Replace("-", "").ToLowerInvariant()
    return "lanv2-" + $hex.Substring(0, 12)
}

function Set-ManifestKitId {
    param([string]$ManifestPath, [string]$KitId)
    $txt = [System.IO.File]::ReadAllText($ManifestPath, [System.Text.Encoding]::UTF8)
    $rx = New-Object System.Text.RegularExpressions.Regex('("kit_id"\s*:\s*")[^"]*(")')
    $found = $rx.Matches($txt)
    if ($found.Count -ne 1) {
        throw "Expected exactly one kit_id field in manifest, found $($found.Count)"
    }
    $newTxt = $rx.Replace($txt, ('${1}' + $KitId + '${2}'))
    $obj = $newTxt | ConvertFrom-Json
    if ([string]$obj.kit_id -ne $KitId) {
        throw "Manifest verification failed after kit_id update"
    }
    $recomputed = Get-ComputedKitId $newTxt
    if ($recomputed -ne $KitId) {
        throw "Computed kit id changed after update ($recomputed != $KitId); refusing to write"
    }
    [System.IO.File]::WriteAllText($ManifestPath, $newTxt, $Utf8NoBom)
}

function Get-StateRoots {
    param([string]$KitRootPath, [string]$StateRootOverride)
    $roots = @()
    if ($StateRootOverride -ne "") {
        if (-not (Test-Path -LiteralPath $StateRootOverride)) {
            throw "StateRoot not found: $StateRootOverride"
        }
        $roots += (Resolve-Path -LiteralPath $StateRootOverride).Path
        return $roots
    }
    $ks = Join-Path $KitRootPath "kit_state"
    if (Test-Path -LiteralPath $ks) {
        if (Test-Path -LiteralPath (Join-Path $ks "hash_cache.json")) {
            $roots += $ks
        }
        $dirs = Get-ChildItem -LiteralPath $ks -Directory -ErrorAction SilentlyContinue
        foreach ($d in $dirs) {
            if ((Test-Path -LiteralPath (Join-Path $d.FullName "hash_cache.json")) -or (Test-Path -LiteralPath (Join-Path $d.FullName "patch_backup"))) {
                $roots += $d.FullName
            }
        }
    }
    return $roots
}

function Get-ManifestEntry {
    param([string]$ManifestPath, [string]$Key)
    $txt = [System.IO.File]::ReadAllText($ManifestPath, [System.Text.Encoding]::UTF8)
    $obj = $txt | ConvertFrom-Json
    $prop = $obj.files.PSObject.Properties[$Key]
    if ($null -eq $prop) {
        throw "Manifest $ManifestPath has no entry for $Key"
    }
    return $prop.Value
}

function Set-ManifestEntry {
    param([string]$ManifestPath, [string]$Key, [int64]$Size, [string]$Sha)
    $txt = [System.IO.File]::ReadAllText($ManifestPath, [System.Text.Encoding]::UTF8)
    $pattern = '("' + [regex]::Escape($Key) + '"\s*:\s*\[\s*)\d+(\s*,\s*")[0-9A-Fa-f]{64}("\s*\])'
    $found = [regex]::Matches($txt, $pattern)
    if ($found.Count -ne 1) {
        throw "Expected exactly one manifest entry for $Key, found $($found.Count)"
    }
    $replacement = '${1}' + $Size + '${2}' + $Sha.ToUpperInvariant() + '${3}'
    $newTxt = [regex]::Replace($txt, $pattern, $replacement)
    $obj = $newTxt | ConvertFrom-Json
    $prop = $obj.files.PSObject.Properties[$Key]
    if ($null -eq $prop) { throw "Manifest verification failed after update" }
    $entry = $prop.Value
    if ([int64]$entry[0] -ne $Size -or ([string]$entry[1]).ToUpperInvariant() -ne $Sha.ToUpperInvariant()) {
        throw "Manifest verification failed after update (entry does not match new values)"
    }
    [System.IO.File]::WriteAllText($ManifestPath, $newTxt, $Utf8NoBom)
}

function Remove-CacheEntries {
    param([string]$CachePath)
    if (-not (Test-Path -LiteralPath $CachePath)) { return 0 }
    $raw = [System.IO.File]::ReadAllText($CachePath, [System.Text.Encoding]::UTF8)
    if ([string]::IsNullOrWhiteSpace($raw)) { return 0 }
    $obj = $raw | ConvertFrom-Json
    $props = $obj.PSObject.Properties
    $kept = [ordered]@{}
    $removed = 0
    foreach ($p in $props) {
        if ($p.Name -match '(?i)alienlan-(driver|overlay)\.exe\|') {
            $removed++
        } else {
            $kept[$p.Name] = $p.Value
        }
    }
    if ($removed -gt 0) {
        $json = $kept | ConvertTo-Json -Compress -Depth 3
        [System.IO.File]::WriteAllText($CachePath, $json, $Utf8NoBom)
    }
    return $removed
}

function Get-CacheCount {
    param([string]$CachePath)
    if (-not (Test-Path -LiteralPath $CachePath)) { return 0 }
    $raw = [System.IO.File]::ReadAllText($CachePath, [System.Text.Encoding]::UTF8)
    if ([string]::IsNullOrWhiteSpace($raw)) { return 0 }
    $obj = $raw | ConvertFrom-Json
    $n = 0
    foreach ($p in $obj.PSObject.Properties) {
        if ($p.Name -match '(?i)alienlan-(driver|overlay)\.exe\|') { $n++ }
    }
    return $n
}

function Get-SiteGroupState {
    param([byte[]]$Bytes, [array]$Sites)
    $allOld = $true
    $allNew = $true
    foreach ($site in $Sites) {
        $o = [int]$site.Offset
        $old = Convert-HexToBytes $site.Old
        $new = Convert-HexToBytes $site.New
        if ($old.Length -ne $new.Length) { throw "Patch site 0x$($o.ToString('X')) has mismatched lengths" }
        $len = $old.Length
        if ($o + $len -gt $Bytes.Length) { throw "File is too short for patch site 0x$($o.ToString('X'))" }
        $isOld = $true
        $isNew = $true
        for ($i = 0; $i -lt $len; $i++) {
            if ($Bytes[$o + $i] -ne $old[$i]) { $isOld = $false }
            if ($Bytes[$o + $i] -ne $new[$i]) { $isNew = $false }
        }
        if (-not $isOld) { $allOld = $false }
        if (-not $isNew) { $allNew = $false }
    }
    if ($allOld) { return "original" }
    if ($allNew) { return "patched" }
    return "mixed"
}

function Invoke-PatchGroup {
    param([byte[]]$Bytes, [array]$Sites)
    foreach ($site in $Sites) {
        $o = [int]$site.Offset
        $new = Convert-HexToBytes $site.New
        for ($i = 0; $i -lt $new.Length; $i++) {
            $Bytes[$o + $i] = $new[$i]
        }
    }
}

function Write-PatchMeta {
    param([string]$MetaPath, [string]$KitRootPath, [string]$OrigManifestSha, [string]$Created)
    $meta = [ordered]@{
        kit_root                = $KitRootPath
        orig_driver_sha256      = $OrigDriverSha
        patched_driver_sha256   = $FinalDriverSha
        orig_overlay_sha256     = $OrigOverlaySha
        patched_overlay_sha256  = $PatchedOverlaySha
        orig_manifest_sha256    = $OrigManifestSha
        created                 = $Created
        patch                   = $PatchDescription
    }
    [System.IO.File]::WriteAllText($MetaPath, ($meta | ConvertTo-Json), $Utf8NoBom)
}

function Get-DriverStateName {
    param([string]$Sha)
    if ($Sha -eq $OrigDriverSha) { return "original (unpatched)" }
    if ($Sha -eq $PatchADriverSha) { return "Patch A only" }
    if ($Sha -eq $PatchACDriverSha) { return "Patch A + Patch C" }
    if ($Sha -eq $PatchACDDriverSha) { return "Patch A + Patch C + Patch D" }
    if ($Sha -eq $FinalDriverSha) { return "Patch A + Patch C + Patch D + Patch E (ALIA-26 follow guard)" }
    return "UNKNOWN build"
}

function Get-OverlayStateName {
    param([string]$Sha)
    if ($Sha -eq $OrigOverlaySha) { return "original (unpatched)" }
    if ($Sha -eq $PatchedOverlaySha) { return "teleport key trigger patch (ALIA-17, writer calls fixed ALIA-20, filename lengths fixed ALIA-21)" }
    if ($Sha -eq $BrokenLenOverlaySha) { return "BROKEN ALIA-20 build (teleport filename lengths include the trailing NUL; run -Action apply to fix)" }
    if ($Sha -eq $BrokenOverlaySha) { return "BROKEN ALIA-17 build (writer call targets wrong and filename lengths include the trailing NUL; run -Action apply to fix)" }
    return "UNKNOWN build"
}

if (-not (Test-Path -LiteralPath $KitRoot)) {
    throw "KitRoot not found: $KitRoot"
}
$kit = (Resolve-Path -LiteralPath $KitRoot).Path
$driverPath = Join-Path $kit $DriverRel
$overlayPath = Join-Path $kit $OverlayRel
$manifestPath = Join-Path $kit $ManifestName

if ($BackupDir -eq "") {
    $probeRoots = @(Get-StateRoots $kit $StateRoot)
    if ($probeRoots.Count -ge 1) {
        $BackupDir = Join-Path $probeRoots[0] "patch_backup"
    } else {
        $BackupDir = Join-Path (Join-Path $kit "kit_state") "patch_backup"
    }
}

$bakDriver = Join-Path $BackupDir "alienlan-driver.exe.orig"
$bakOverlay = Join-Path $BackupDir "alienlan-overlay.exe.orig"
$bakManifest = Join-Path $BackupDir "ALIENLAN_PACKAGE.json.orig"
$metaPath = Join-Path $BackupDir "patch_meta.json"

Write-Host "Kit root   : $kit"
Write-Host "Driver     : $driverPath"
Write-Host "Overlay    : $overlayPath"
Write-Host "Manifest   : $manifestPath"
Write-Host "Backup dir : $BackupDir"
Write-Host "Action     : $Action"
Write-Host ""

if ($Action -eq "status") {
    if (-not (Test-Path -LiteralPath $driverPath)) { throw "Driver not found: $driverPath" }
    if (-not (Test-Path -LiteralPath $overlayPath)) { throw "Overlay not found: $overlayPath" }
    if (-not (Test-Path -LiteralPath $manifestPath)) { throw "Manifest not found: $manifestPath" }
    $dsha = Get-Sha256Hex $driverPath
    $dbytes = [System.IO.File]::ReadAllBytes($driverPath)
    $aState = Get-SiteGroupState $dbytes $PatchASites
    $cState = Get-SiteGroupState $dbytes $PatchCSites
    $dState = Get-SiteGroupState $dbytes @($PatchDSite)
    $eState = Get-SiteGroupState $dbytes @($PatchESite)
    $dEntry = Get-ManifestEntry $manifestPath $DriverKey
    Write-Host "Driver SHA-256 : $dsha"
    Write-Host "Driver state   : $(Get-DriverStateName $dsha)"
    Write-Host "Driver sites   : A=$aState C=$cState D=$dState E=$eState"
    Write-Host "Driver entry   : [$($dEntry[0]), $($dEntry[1])]"
    $osha = Get-Sha256Hex $overlayPath
    $obytes = [System.IO.File]::ReadAllBytes($overlayPath)
    if ($osha -eq $BrokenOverlaySha) {
        $oState = "broken-calls=" + (Get-SiteGroupState $obytes $OverlayFixSites) + " broken-len=" + (Get-SiteGroupState $obytes $OverlayLenFixSites)
    } elseif ($osha -eq $BrokenLenOverlaySha) {
        $oState = "calls=fixed len=" + (Get-SiteGroupState $obytes $OverlayLenFixSites)
    } else {
        $oState = Get-SiteGroupState $obytes $OverlaySites
    }
    $oEntry = Get-ManifestEntry $manifestPath $OverlayKey
    Write-Host "Overlay SHA-256: $osha"
    Write-Host "Overlay state  : $(Get-OverlayStateName $osha)"
    Write-Host "Overlay sites  : $oState"
    Write-Host "Overlay entry  : [$($oEntry[0]), $($oEntry[1])]"
    $storedKitId = Get-ManifestKitId $manifestPath
    $computedKitId = Get-ComputedKitId ([System.IO.File]::ReadAllText($manifestPath, [System.Text.Encoding]::UTF8))
    Write-Host "Kit id stored  : $storedKitId"
    Write-Host "Kit id computed: $computedKitId"
    if ($storedKitId -eq $computedKitId) {
        Write-Host "Kit id state   : MATCH"
    } else {
        Write-Host "Kit id state   : MISMATCH (launcher would report 'Payload du kit - build identifier mismatch')"
    }
    $roots = @(Get-StateRoots $kit $StateRoot)
    foreach ($r in $roots) {
        $c = Join-Path $r "hash_cache.json"
        Write-Host "Hash cache     : $c (driver/overlay entries: $(Get-CacheCount $c))"
    }
    Write-Host "Backups        : driver=$(Test-Path -LiteralPath $bakDriver) overlay=$(Test-Path -LiteralPath $bakOverlay) manifest=$(Test-Path -LiteralPath $bakManifest)"
    exit 0
}

if ($Action -eq "rollback") {
    if (-not (Test-Path -LiteralPath $bakDriver)) { throw "Backup driver not found: $bakDriver" }
    if (-not (Test-Path -LiteralPath $bakOverlay)) { throw "Backup overlay not found: $bakOverlay" }
    if (-not (Test-Path -LiteralPath $bakManifest)) { throw "Backup manifest not found: $bakManifest" }
    if (-not (Test-Path -LiteralPath $driverPath)) { throw "Installed driver not found: $driverPath" }
    if (-not (Test-Path -LiteralPath $overlayPath)) { throw "Installed overlay not found: $overlayPath" }
    if (-not (Test-Path -LiteralPath $manifestPath)) { throw "Installed manifest not found: $manifestPath" }

    $bakSha = Get-Sha256Hex $bakDriver
    if ($bakSha -ne $OrigDriverSha) {
        throw "Backup driver SHA-256 $bakSha does not match original $OrigDriverSha; refusing to restore"
    }
    $bakOverlaySha = Get-Sha256Hex $bakOverlay
    if ($bakOverlaySha -ne $OrigOverlaySha) {
        throw "Backup overlay SHA-256 $bakOverlaySha does not match original $OrigOverlaySha; refusing to restore"
    }
    $bakEntry = Get-ManifestEntry $bakManifest $DriverKey
    if (([string]$bakEntry[1]).ToUpperInvariant() -ne $OrigDriverSha) {
        throw "Backup manifest driver entry is not the original hash; refusing to restore"
    }
    $bakOverlayEntry = Get-ManifestEntry $bakManifest $OverlayKey
    if (([string]$bakOverlayEntry[1]).ToUpperInvariant() -ne $OrigOverlaySha) {
        throw "Backup manifest overlay entry is not the original hash; refusing to restore"
    }
    $bakManifestSha = Get-Sha256Hex $bakManifest
    if ($bakManifestSha -ne $OrigManifestSha) {
        throw "Backup manifest SHA-256 $bakManifestSha does not match original $OrigManifestSha; refusing to restore"
    }

    Copy-Item -LiteralPath $bakDriver -Destination $driverPath -Force
    Copy-Item -LiteralPath $bakOverlay -Destination $overlayPath -Force
    Copy-Item -LiteralPath $bakManifest -Destination $manifestPath -Force

    $restoredSha = Get-Sha256Hex $driverPath
    if ($restoredSha -ne $OrigDriverSha) { throw "Restored driver SHA-256 $restoredSha != original $OrigDriverSha" }
    $restoredOverlaySha = Get-Sha256Hex $overlayPath
    if ($restoredOverlaySha -ne $OrigOverlaySha) { throw "Restored overlay SHA-256 $restoredOverlaySha != original $OrigOverlaySha" }
    $restoredEntry = Get-ManifestEntry $manifestPath $DriverKey
    if (([string]$restoredEntry[1]).ToUpperInvariant() -ne $OrigDriverSha) {
        throw "Restored manifest driver entry does not match original hash"
    }
    $restoredOverlayEntry = Get-ManifestEntry $manifestPath $OverlayKey
    if (([string]$restoredOverlayEntry[1]).ToUpperInvariant() -ne $OrigOverlaySha) {
        throw "Restored manifest overlay entry does not match original hash"
    }

    $restoredKitId = Get-ManifestKitId $manifestPath
    $restoredComputed = Get-ComputedKitId ([System.IO.File]::ReadAllText($manifestPath, [System.Text.Encoding]::UTF8))
    if ($restoredKitId -ne $restoredComputed) {
        throw "Restored manifest kit_id $restoredKitId != computed $restoredComputed"
    }
    if ($restoredKitId -ne $OrigKitId) {
        throw "Restored manifest kit_id $restoredKitId != expected original $OrigKitId"
    }

    $roots = @(Get-StateRoots $kit $StateRoot)
    $removedTotal = 0
    foreach ($r in $roots) {
        $removedTotal += Remove-CacheEntries (Join-Path $r "hash_cache.json")
    }

    Write-Host "Rollback OK."
    Write-Host "Driver SHA-256 : $restoredSha (original)"
    Write-Host "Overlay SHA-256: $restoredOverlaySha (original)"
    Write-Host "Driver entry   : [$($restoredEntry[0]), $($restoredEntry[1])]"
    Write-Host "Overlay entry  : [$($restoredOverlayEntry[0]), $($restoredOverlayEntry[1])]"
    Write-Host "Kit id         : $restoredKitId (computed match)"
    Write-Host "Cache entries removed: $removedTotal"
    exit 0
}

# Action = apply
if (-not (Test-Path -LiteralPath $driverPath)) { throw "Driver not found: $driverPath" }
if (-not (Test-Path -LiteralPath $overlayPath)) { throw "Overlay not found: $overlayPath" }
if (-not (Test-Path -LiteralPath $manifestPath)) { throw "Manifest not found: $manifestPath" }

# ---- driver ----
$bytes = [System.IO.File]::ReadAllBytes($driverPath)
$curSha = Get-Sha256Hex $driverPath
$aState = Get-SiteGroupState $bytes $PatchASites
$cState = Get-SiteGroupState $bytes $PatchCSites
$dState = Get-SiteGroupState $bytes @($PatchDSite)
$eState = Get-SiteGroupState $bytes @($PatchESite)
$needDriver = $false
$knownDriverSource = $false

if ($curSha -eq $OrigDriverSha) {
    if ($aState -ne "original" -or $cState -ne "original" -or $dState -ne "original" -or $eState -ne "original") {
        throw "Driver matches the original SHA-256 but patch-site bytes are A=$aState C=$cState D=$dState E=$eState; refusing to patch"
    }
    $needDriver = $true
    $knownDriverSource = $true
} elseif ($curSha -eq $PatchADriverSha) {
    if ($aState -ne "patched" -or $cState -ne "original" -or $dState -ne "original" -or $eState -ne "original") {
        throw "Driver matches the Patch A SHA-256 but patch-site bytes are A=$aState C=$cState D=$dState E=$eState; refusing to continue"
    }
    $needDriver = $true
    $knownDriverSource = $true
    Write-Host "Driver has Patch A only; applying Patch C + Patch D + Patch E."
} elseif ($curSha -eq $PatchACDriverSha) {
    if ($aState -ne "patched" -or $cState -ne "patched" -or $dState -ne "original" -or $eState -ne "original") {
        throw "Driver matches the Patch A + C SHA-256 but patch-site bytes are A=$aState C=$cState D=$dState E=$eState; refusing to continue"
    }
    $needDriver = $true
    $knownDriverSource = $true
    Write-Host "Driver has Patch A + Patch C; applying Patch D + Patch E."
} elseif ($curSha -eq $PatchACDDriverSha) {
    if ($aState -ne "patched" -or $cState -ne "patched" -or $dState -ne "patched" -or $eState -ne "original") {
        throw "Driver matches the Patch A + C + D SHA-256 but patch-site bytes are A=$aState C=$cState D=$dState E=$eState; refusing to continue"
    }
    $needDriver = $true
    $knownDriverSource = $true
    Write-Host "Driver has Patch A + Patch C + Patch D; applying Patch E."
} elseif ($curSha -eq $FinalDriverSha) {
    if ($aState -ne "patched" -or $cState -ne "patched" -or $dState -ne "patched" -or $eState -ne "patched") {
        throw "Driver matches the final SHA-256 but patch-site bytes are A=$aState C=$cState D=$dState E=$eState; refusing to continue"
    }
    Write-Host "Driver already patched (Patch A + Patch C + Patch D + Patch E)."
} else {
    throw "Driver is not a known build (SHA-256 $curSha, sites A=$aState C=$cState D=$dState E=$eState); refusing to patch"
}

# ---- overlay ----
$obytes = [System.IO.File]::ReadAllBytes($overlayPath)
$curOverlaySha = Get-Sha256Hex $overlayPath
$needOverlay = $false
$needOverlayRepair = $false
$knownOverlaySource = $false

if ($curOverlaySha -eq $OrigOverlaySha) {
    $oState = Get-SiteGroupState $obytes $OverlaySites
    if ($oState -ne "original") {
        throw "Overlay matches the original SHA-256 but patch-site bytes are $oState; refusing to patch"
    }
    $needOverlay = $true
    $knownOverlaySource = $true
} elseif ($curOverlaySha -eq $PatchedOverlaySha) {
    $oState = Get-SiteGroupState $obytes $OverlaySites
    if ($oState -ne "patched") {
        throw "Overlay matches the patched SHA-256 but patch-site bytes are $oState; refusing to continue"
    }
    Write-Host "Overlay already patched (teleport key trigger, fixed writer calls and filename lengths)."
} elseif ($curOverlaySha -eq $BrokenLenOverlaySha) {
    $fixState = Get-SiteGroupState $obytes $OverlayFixSites
    $lenState = Get-SiteGroupState $obytes $OverlayLenFixSites
    if ($fixState -ne "patched" -or $lenState -ne "original") {
        throw "Overlay matches the broken ALIA-20 SHA-256 but its writer call-site bytes are $fixState and filename-length bytes are $lenState; refusing to continue"
    }
    $needOverlayRepair = $true
    $knownOverlaySource = $true
    Write-Host "Overlay is the broken ALIA-20 build (teleport filename lengths include the trailing NUL); fixing the two filename lengths."
} elseif ($curOverlaySha -eq $BrokenOverlaySha) {
    $fixState = Get-SiteGroupState $obytes $OverlayFixSites
    $lenState = Get-SiteGroupState $obytes $OverlayLenFixSites
    if ($fixState -ne "original" -or $lenState -ne "original") {
        throw "Overlay matches the broken ALIA-17 SHA-256 but its writer call-site bytes are $fixState and filename-length bytes are $lenState; refusing to continue"
    }
    $needOverlayRepair = $true
    $knownOverlaySource = $true
    Write-Host "Overlay is the broken ALIA-17 build (writer call targets wrong and filename lengths include the trailing NUL); fixing the call sites and the filename lengths."
} else {
    $oState = Get-SiteGroupState $obytes $OverlaySites
    throw "Overlay is not a known build (SHA-256 $curOverlaySha, sites $oState); refusing to patch"
}

# ---- backups ----
New-Item -ItemType Directory -Force -Path $BackupDir | Out-Null
if (-not (Test-Path -LiteralPath $bakDriver)) {
    if ($curSha -ne $OrigDriverSha) {
        throw "No pristine backup at $bakDriver and the installed driver is not the original ($curSha); refusing to patch without a rollback point. Pass -BackupDir with a directory holding the original alienlan-driver.exe.orig, alienlan-overlay.exe.orig and ALIENLAN_PACKAGE.json.orig, or restore the originals first."
    }
    Copy-Item -LiteralPath $driverPath -Destination $bakDriver -Force
    $bakSha = Get-Sha256Hex $bakDriver
    if ($bakSha -ne $OrigDriverSha) {
        Remove-Item -LiteralPath $bakDriver -Force
        throw "Backup driver SHA-256 $bakSha != original $OrigDriverSha; aborting without changes"
    }
} else {
    $bakSha = Get-Sha256Hex $bakDriver
    if ($bakSha -ne $OrigDriverSha) {
        throw "Existing backup driver $bakDriver does not match original SHA-256; refusing to overwrite"
    }
}
if (-not (Test-Path -LiteralPath $bakOverlay)) {
    if ($curOverlaySha -ne $OrigOverlaySha) {
        throw "No pristine backup at $bakOverlay and the installed overlay is not the original ($curOverlaySha); refusing to patch without a rollback point."
    }
    Copy-Item -LiteralPath $overlayPath -Destination $bakOverlay -Force
    $bakOverlaySha = Get-Sha256Hex $bakOverlay
    if ($bakOverlaySha -ne $OrigOverlaySha) {
        Remove-Item -LiteralPath $bakOverlay -Force
        throw "Backup overlay SHA-256 $bakOverlaySha != original $OrigOverlaySha; aborting without changes"
    }
} else {
    $bakOverlaySha = Get-Sha256Hex $bakOverlay
    if ($bakOverlaySha -ne $OrigOverlaySha) {
        throw "Existing backup overlay $bakOverlay does not match original SHA-256; refusing to overwrite"
    }
}
if (-not (Test-Path -LiteralPath $bakManifest)) {
    $dEntryBefore = Get-ManifestEntry $manifestPath $DriverKey
    $oEntryBefore = Get-ManifestEntry $manifestPath $OverlayKey
    if (([string]$dEntryBefore[1]).ToUpperInvariant() -ne $OrigDriverSha -or ([string]$oEntryBefore[1]).ToUpperInvariant() -ne $OrigOverlaySha) {
        throw "Current manifest entries are not the original hashes; refusing to back it up as original"
    }
    Copy-Item -LiteralPath $manifestPath -Destination $bakManifest -Force
} else {
    $bakManifestSha = Get-Sha256Hex $bakManifest
    if ($bakManifestSha -ne $OrigManifestSha) {
        throw "Existing backup manifest $bakManifest does not match original SHA-256; refusing to overwrite"
    }
}
Write-PatchMeta $metaPath $kit $OrigManifestSha ((Get-Date).ToString("o"))

# ---- patch driver ----
if ($needDriver) {
    if ($aState -eq "original") { Invoke-PatchGroup $bytes $PatchASites }
    if ($cState -eq "original") { Invoke-PatchGroup $bytes $PatchCSites }
    if ($dState -eq "original") {
        $hookOld = Convert-HexToBytes $PatchDSite.Old
        $hookNew = Convert-HexToBytes $PatchDSite.New
        $hookOff = [int]$PatchDSite.Offset
        if ($bytes.Length -ne $CaveOffset) {
            throw "Driver size $($bytes.Length) != expected pre-Patch-D size $CaveOffset; refusing to append the Patch D section"
        }
        foreach ($edit in $DriverHeaderEdits) {
            $o = [int]$edit.Offset
            $old = Convert-HexToBytes $edit.Old
            $new = Convert-HexToBytes $edit.New
            if ($old.Length -ne $new.Length) { throw "Header edit at 0x$($o.ToString('X')) has mismatched lengths" }
            $ok = $true
            for ($i = 0; $i -lt $old.Length; $i++) {
                if ($bytes[$o + $i] -ne $old[$i]) { $ok = $false }
            }
            if (-not $ok) {
                throw "Driver header edit at 0x$($o.ToString('X')) does not match the expected original bytes; refusing to patch"
            }
        }
        $cave = Convert-HexToBytes $CaveHex
        if ($cave.Length -ne $CaveSize) { throw "Cave size $($cave.Length) != expected $CaveSize" }
        $out = New-Object byte[] ($bytes.Length + $cave.Length)
        [System.Array]::Copy($bytes, 0, $out, 0, $bytes.Length)
        [System.Array]::Copy($cave, 0, $out, $bytes.Length, $cave.Length)
        for ($i = 0; $i -lt $hookNew.Length; $i++) { $out[$hookOff + $i] = $hookNew[$i] }
        foreach ($edit in $DriverHeaderEdits) {
            $o = [int]$edit.Offset
            $new = Convert-HexToBytes $edit.New
            for ($i = 0; $i -lt $new.Length; $i++) { $out[$o + $i] = $new[$i] }
        }
        $bytes = $out
    }
    if ($eState -eq "original") {
        $hookOld = Convert-HexToBytes $PatchESite.Old
        $hookNew = Convert-HexToBytes $PatchESite.New
        $hookOff = [int]$PatchESite.Offset
        if ($bytes.Length -ne $CaveEOffset) {
            throw "Driver size $($bytes.Length) != expected pre-Patch-E size $CaveEOffset; refusing to append the Patch E section"
        }
        foreach ($edit in $DriverEHeaderEdits) {
            $o = [int]$edit.Offset
            $old = Convert-HexToBytes $edit.Old
            $new = Convert-HexToBytes $edit.New
            if ($old.Length -ne $new.Length) { throw "Header edit at 0x$($o.ToString('X')) has mismatched lengths" }
            $ok = $true
            for ($i = 0; $i -lt $old.Length; $i++) {
                if ($bytes[$o + $i] -ne $old[$i]) { $ok = $false }
            }
            if (-not $ok) {
                throw "Driver header edit at 0x$($o.ToString('X')) does not match the expected Patch A + C + D bytes; refusing to patch"
            }
        }
        $caveE = Convert-HexToBytes $CaveEHex
        if ($caveE.Length -ne $CaveESize) { throw "Cave E size $($caveE.Length) != expected $CaveESize" }
        $out = New-Object byte[] ($bytes.Length + $caveE.Length)
        [System.Array]::Copy($bytes, 0, $out, 0, $bytes.Length)
        [System.Array]::Copy($caveE, 0, $out, $bytes.Length, $caveE.Length)
        for ($i = 0; $i -lt $hookNew.Length; $i++) { $out[$hookOff + $i] = $hookNew[$i] }
        foreach ($edit in $DriverEHeaderEdits) {
            $o = [int]$edit.Offset
            $new = Convert-HexToBytes $edit.New
            for ($i = 0; $i -lt $new.Length; $i++) { $out[$o + $i] = $new[$i] }
        }
        $bytes = $out
    }
    [System.IO.File]::WriteAllBytes($driverPath, $bytes)
}

$newSha = Get-Sha256Hex $driverPath
$newBytes = [System.IO.File]::ReadAllBytes($driverPath)
$newA = Get-SiteGroupState $newBytes $PatchASites
$newC = Get-SiteGroupState $newBytes $PatchCSites
$newD = Get-SiteGroupState $newBytes @($PatchDSite)
$newE = Get-SiteGroupState $newBytes @($PatchESite)
if ($newA -ne "patched" -or $newC -ne "patched" -or $newD -ne "patched" -or $newE -ne "patched") {
    throw "Post-patch verification failed: patch sites are A=$newA C=$newC D=$newD E=$newE"
}
if ($newSha -ne $FinalDriverSha) {
    throw "Patched driver SHA-256 $newSha != expected $FinalDriverSha"
}
$newSize = (Get-Item -LiteralPath $driverPath).Length

# ---- patch overlay ----
if ($needOverlay) {
    Invoke-PatchGroup $obytes $OverlaySites
    [System.IO.File]::WriteAllBytes($overlayPath, $obytes)
} elseif ($needOverlayRepair) {
    if ($curOverlaySha -eq $BrokenOverlaySha) {
        Invoke-PatchGroup $obytes $OverlayFixSites
    }
    if ($obytes[0x629D0] -ne 0x10 -or $obytes[0x629F8] -ne 0x14) {
        throw ("Overlay filename-length byte assert failed before repair: 0x629D0=0x{0:X2} 0x629F8=0x{1:X2} (expected 0x10 / 0x14)" -f $obytes[0x629D0], $obytes[0x629F8])
    }
    Invoke-PatchGroup $obytes $OverlayLenFixSites
    if ($obytes[0x629D0] -ne 0x0F -or $obytes[0x629F8] -ne 0x13) {
        throw ("Overlay filename-length byte assert failed after repair: 0x629D0=0x{0:X2} 0x629F8=0x{1:X2} (expected 0x0F / 0x13)" -f $obytes[0x629D0], $obytes[0x629F8])
    }
    [System.IO.File]::WriteAllBytes($overlayPath, $obytes)
}
$newOverlaySha = Get-Sha256Hex $overlayPath
$newOverlayBytes = [System.IO.File]::ReadAllBytes($overlayPath)
$newO = Get-SiteGroupState $newOverlayBytes $OverlaySites
if ($newO -ne "patched") {
    throw "Post-patch verification failed: overlay sites are $newO"
}
if ($newOverlaySha -ne $PatchedOverlaySha) {
    throw "Patched overlay SHA-256 $newOverlaySha != expected $PatchedOverlaySha"
}
$newOverlaySize = (Get-Item -LiteralPath $overlayPath).Length

# ---- manifest ----
Set-ManifestEntry $manifestPath $DriverKey $newSize $newSha
Set-ManifestEntry $manifestPath $OverlayKey $newOverlaySize $newOverlaySha

$manifestTxt = [System.IO.File]::ReadAllText($manifestPath, [System.Text.Encoding]::UTF8)
$computedKitId = Get-ComputedKitId $manifestTxt
$storedKitId = Get-ManifestKitId $manifestPath
if ($storedKitId -ne $computedKitId) {
    Set-ManifestKitId $manifestPath $computedKitId
    Write-Host "Kit id updated  : $storedKitId -> $computedKitId"
} else {
    Write-Host "Kit id already matches: $computedKitId"
}
$finalKitId = Get-ManifestKitId $manifestPath
$finalComputed = Get-ComputedKitId ([System.IO.File]::ReadAllText($manifestPath, [System.Text.Encoding]::UTF8))
if ($finalKitId -ne $finalComputed) {
    throw "Post-apply verification failed: kit_id $finalKitId != computed $finalComputed"
}

$roots = @(Get-StateRoots $kit $StateRoot)
$removedTotal = 0
foreach ($r in $roots) {
    $removedTotal += Remove-CacheEntries (Join-Path $r "hash_cache.json")
}

Write-Host "Apply OK."
Write-Host "Driver SHA-256 : $newSha"
Write-Host "Driver size    : $newSize"
Write-Host "Driver sites   : A=$newA C=$newC D=$newD E=$newE"
Write-Host "Overlay SHA-256: $newOverlaySha"
Write-Host "Overlay size   : $newOverlaySize"
Write-Host "Overlay sites  : $newO"
Write-Host "Manifest entries: driver=[$newSize, $newSha] overlay=[$newOverlaySize, $newOverlaySha]"
Write-Host "Manifest SHA-256: $(Get-Sha256Hex $manifestPath)"
Write-Host "Kit id         : $finalKitId (computed match)"
Write-Host "Cache entries removed: $removedTotal"
exit 0
