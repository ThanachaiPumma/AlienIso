<#
.SYNOPSIS
  Apply or roll back ALIA Patch A + Patch C on AlienLAN V70.2 (any-save host join,
  checkpoint-spawn mission detection).

.DESCRIPTION
  Patch A NOPs the two conditional skips around the driver's session state machine
  in bin\alienlan-driver.exe (file offsets 0x0FB2C4 and 0x0FB2D9, six 0x90 bytes each)
  so the host leaves WAITING_FOR_MISSION after loading any save, not only the
  mission-start saves.

  Patch C makes the mission detector accept checkpoint-spawn saves (ALIA-13). It
  changes two instructions in the same driver:
    0x2E799B  74 48              -> EB 48                 (je -> jmp into the scan path)
    0x2E7A32  0F 87 88 15 00 00  -> 0F 87 09 14 00 00     (ja abort -> ja take-newest)

  The first site is the branch at VA 0x1402e859b that skips the 3-second nearest-row
  scan whenever a checkpoint player character (id54 0xB222F72F) exists. With the
  branch forced to always enter the scan path, the first pass still goes straight to
  the direct id58 match (unchanged behavior for mission-start saves), and if that
  match is empty the driver falls back to the scan: it resolves the local player via
  0x14016dbe0, measures distances to the id54 0x30A66052 row candidates, emits
  V98_B_NEAREST and sets the match id58 to the nearest row. In a checkpoint save the
  player id58 (0x9E631DCB) differs from the row NPC id58 (0x2E4BC649), which is why
  the original direct-only filter never matched and the driver looped until abort.
  The second site replaces the "duplicate B creations" abort with the driver's own
  take-newest path (0x1402e9a41) for the case where the created-character ring holds
  the same row NPC from more than one reload epoch.

  It also updates the driver's [size, SHA-256] entry in ALIENLAN_PACKAGE.json so the
  launcher's "Identite du kit" check stays green, and removes stale driver entries
  from hash_cache.json (the cache key includes the file mtime, so a rewritten driver
  would miss anyway; purging keeps the cache tidy and covers preserved timestamps).

  Because the manifest changed, the launcher's computed kit/build identifier changes
  too. That identifier is "lanv2-" + the first 12 hex chars of SHA-256 over the compact
  JSON of ALIENLAN_PACKAGE.json with the top-level "kit_id" member removed (keys in
  file order, no whitespace). The script recomputes it and stores it in the manifest's
  "kit_id" field, so the launcher's "Payload du kit" check passes again. The field
  itself is not part of the hash, so the value is stable. AlienLAN.exe is not modified.

  The script accepts the pristine driver, the Patch A-only driver and the final
  Patch A + Patch C driver (apply is idempotent). Rollback restores the pristine
  driver and manifest from the backup directory, removing both patches.

  Works for any kit root that contains AlienLAN.exe, ALIENLAN_PACKAGE.json and
  bin\alienlan-driver.exe (IAMANIGGER: E:\Games\AlienIsolation; v3yr: the
  AlienLAN_V70_r102_S120B_19_Missions_Steam_Epic folder in Downloads).

.PARAMETER KitRoot
  Kit root directory (default E:\Games\AlienIsolation).

.PARAMETER Action
  apply (default), rollback, or status.

.PARAMETER BackupDir
  Where the original driver + manifest are kept. Default: <KitRoot>\kit_state\<PC>\patch_backup
  (falls back to <KitRoot>\kit_state\patch_backup).

.PARAMETER StateRoot
  Override the kit_state directory whose hash_cache.json should be purged. By default
  every hash_cache.json under <KitRoot>\kit_state\*\ is processed.

.EXAMPLE
  powershell -NoProfile -ExecutionPolicy Bypass -File apply_patch_a.ps1 -KitRoot "E:\Games\AlienIsolation" -Action apply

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
$ManifestName = "ALIENLAN_PACKAGE.json"
$ManifestKey = "bin/alienlan-driver.exe"

$OrigDriverSha = "2539F7F5D243FFE881F7B7BBBACDF738E59AEBD002E78869D1FF92851FC706E5"
$PatchADriverSha = "D571B018B6ECD6436E9F8E93D9DF37A0F61BDA3B17CC3F257F7A528D6CAFC521"
$PatchedDriverSha = "BD8B91789191EF7DB6AB40576C3FC21EAC02BAAD29C7FE2346F072BB0FA22188"
$PatchDescription = "ALIA Patch A (NOP 0x0FB2C4, 0x0FB2D9) + Patch C (0x2E799B 74 48 to EB 48, 0x2E7A32 0F 87 88 15 00 00 to 0F 87 09 14 00 00) in bin/alienlan-driver.exe"

$PatchASites = @(
    @{ Offset = 0x0FB2C4; Old = [byte[]](0x0F, 0x85, 0x99, 0x06, 0x00, 0x00); New = [byte[]](0x90, 0x90, 0x90, 0x90, 0x90, 0x90) },
    @{ Offset = 0x0FB2D9; Old = [byte[]](0x0F, 0x85, 0x84, 0x06, 0x00, 0x00); New = [byte[]](0x90, 0x90, 0x90, 0x90, 0x90, 0x90) }
)
$PatchCSites = @(
    @{ Offset = 0x2E799B; Old = [byte[]](0x74, 0x48); New = [byte[]](0xEB, 0x48) },
    @{ Offset = 0x2E7A32; Old = [byte[]](0x0F, 0x87, 0x88, 0x15, 0x00, 0x00); New = [byte[]](0x0F, 0x87, 0x09, 0x14, 0x00, 0x00) }
)
$Utf8NoBom = New-Object System.Text.UTF8Encoding($false)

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
        return ,$roots
    }
    $ks = Join-Path $KitRootPath "kit_state"
    if (Test-Path -LiteralPath $ks) {
        if (Test-Path -LiteralPath (Join-Path $ks "hash_cache.json")) {
            $roots += $ks
        }
        $dirs = Get-ChildItem -LiteralPath $ks -Directory -ErrorAction SilentlyContinue
        foreach ($d in $dirs) {
            if (Test-Path -LiteralPath (Join-Path $d.FullName "hash_cache.json")) {
                $roots += $d.FullName
            }
        }
    }
    return ,$roots
}

function Get-ManifestDriverEntry {
    param([string]$ManifestPath)
    $txt = [System.IO.File]::ReadAllText($ManifestPath, [System.Text.Encoding]::UTF8)
    $obj = $txt | ConvertFrom-Json
    $prop = $obj.files.PSObject.Properties[$ManifestKey]
    if ($null -eq $prop) {
        throw "Manifest $ManifestPath has no entry for $ManifestKey"
    }
    return $prop.Value
}

function Set-ManifestDriverEntry {
    param([string]$ManifestPath, [int64]$Size, [string]$Sha)
    $txt = [System.IO.File]::ReadAllText($ManifestPath, [System.Text.Encoding]::UTF8)
    $pattern = '("bin/alienlan-driver\.exe"\s*:\s*\[\s*)\d+(\s*,\s*")[0-9A-Fa-f]{64}("\s*\])'
    $found = [regex]::Matches($txt, $pattern)
    if ($found.Count -ne 1) {
        throw "Expected exactly one manifest entry for $ManifestKey, found $($found.Count)"
    }
    $replacement = '${1}' + $Size + '${2}' + $Sha.ToUpperInvariant() + '${3}'
    $newTxt = [regex]::Replace($txt, $pattern, $replacement)
    $obj = $newTxt | ConvertFrom-Json
    $prop = $obj.files.PSObject.Properties[$ManifestKey]
    if ($null -eq $prop) { throw "Manifest verification failed after update" }
    $entry = $prop.Value
    if ([int64]$entry[0] -ne $Size -or ([string]$entry[1]).ToUpperInvariant() -ne $Sha.ToUpperInvariant()) {
        throw "Manifest verification failed after update (entry does not match new values)"
    }
    [System.IO.File]::WriteAllText($ManifestPath, $newTxt, $Utf8NoBom)
}

function Remove-DriverCacheEntries {
    param([string]$CachePath)
    if (-not (Test-Path -LiteralPath $CachePath)) { return 0 }
    $raw = [System.IO.File]::ReadAllText($CachePath, [System.Text.Encoding]::UTF8)
    if ([string]::IsNullOrWhiteSpace($raw)) { return 0 }
    $obj = $raw | ConvertFrom-Json
    $props = $obj.PSObject.Properties
    $kept = [ordered]@{}
    $removed = 0
    foreach ($p in $props) {
        if ($p.Name -match '(?i)alienlan-driver\.exe\|') {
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

function Get-DriverCacheCount {
    param([string]$CachePath)
    if (-not (Test-Path -LiteralPath $CachePath)) { return 0 }
    $raw = [System.IO.File]::ReadAllText($CachePath, [System.Text.Encoding]::UTF8)
    if ([string]::IsNullOrWhiteSpace($raw)) { return 0 }
    $obj = $raw | ConvertFrom-Json
    $n = 0
    foreach ($p in $obj.PSObject.Properties) {
        if ($p.Name -match '(?i)alienlan-driver\.exe\|') { $n++ }
    }
    return $n
}

function Get-SiteGroupState {
    param([byte[]]$Bytes, [array]$Sites)
    $allOld = $true
    $allNew = $true
    foreach ($site in $Sites) {
        $o = [int]$site.Offset
        $len = $site.Old.Length
        if ($o + $len -gt $Bytes.Length) { throw "Driver is too short for patch site 0x$($o.ToString('X'))" }
        $isOld = $true
        $isNew = $true
        for ($i = 0; $i -lt $len; $i++) {
            if ($Bytes[$o + $i] -ne $site.Old[$i]) { $isOld = $false }
            if ($Bytes[$o + $i] -ne $site.New[$i]) { $isNew = $false }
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
        for ($i = 0; $i -lt $site.New.Length; $i++) {
            $Bytes[$o + $i] = $site.New[$i]
        }
    }
}

function Write-PatchMeta {
    param([string]$MetaPath, [string]$KitRootPath, [string]$OrigManifestSha, [string]$Created)
    $meta = [ordered]@{
        kit_root                = $KitRootPath
        orig_driver_sha256      = $OrigDriverSha
        patched_driver_sha256   = $PatchedDriverSha
        orig_manifest_sha256    = $OrigManifestSha
        created                 = $Created
        patch                   = $PatchDescription
    }
    [System.IO.File]::WriteAllText($MetaPath, ($meta | ConvertTo-Json), $Utf8NoBom)
}

if (-not (Test-Path -LiteralPath $KitRoot)) {
    throw "KitRoot not found: $KitRoot"
}
$kit = (Resolve-Path -LiteralPath $KitRoot).Path
$driverPath = Join-Path $kit $DriverRel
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
$bakManifest = Join-Path $BackupDir "ALIENLAN_PACKAGE.json.orig"
$metaPath = Join-Path $BackupDir "patch_meta.json"

Write-Host "Kit root   : $kit"
Write-Host "Driver     : $driverPath"
Write-Host "Manifest   : $manifestPath"
Write-Host "Backup dir : $BackupDir"
Write-Host "Action     : $Action"
Write-Host ""

if ($Action -eq "status") {
    if (-not (Test-Path -LiteralPath $driverPath)) { throw "Driver not found: $driverPath" }
    if (-not (Test-Path -LiteralPath $manifestPath)) { throw "Manifest not found: $manifestPath" }
    $sha = Get-Sha256Hex $driverPath
    $bytes = [System.IO.File]::ReadAllBytes($driverPath)
    $aState = Get-SiteGroupState $bytes $PatchASites
    $cState = Get-SiteGroupState $bytes $PatchCSites
    $entry = Get-ManifestDriverEntry $manifestPath
    Write-Host "Driver SHA-256 : $sha"
    Write-Host "Patch sites    : A=$aState C=$cState"
    if ($sha -eq $OrigDriverSha) { Write-Host "Driver state   : original (unpatched)" }
    elseif ($sha -eq $PatchADriverSha) { Write-Host "Driver state   : Patch A only" }
    elseif ($sha -eq $PatchedDriverSha) { Write-Host "Driver state   : Patch A + Patch C applied" }
    else { Write-Host "Driver state   : UNKNOWN build" }
    Write-Host "Manifest entry : [$($entry[0]), $($entry[1])]"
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
        Write-Host "Hash cache     : $c (driver entries: $(Get-DriverCacheCount $c))"
    }
    Write-Host "Backups        : driver=$(Test-Path -LiteralPath $bakDriver) manifest=$(Test-Path -LiteralPath $bakManifest)"
    exit 0
}

if ($Action -eq "rollback") {
    if (-not (Test-Path -LiteralPath $bakDriver)) { throw "Backup driver not found: $bakDriver" }
    if (-not (Test-Path -LiteralPath $bakManifest)) { throw "Backup manifest not found: $bakManifest" }
    if (-not (Test-Path -LiteralPath $driverPath)) { throw "Installed driver not found: $driverPath" }
    if (-not (Test-Path -LiteralPath $manifestPath)) { throw "Installed manifest not found: $manifestPath" }

    $bakSha = Get-Sha256Hex $bakDriver
    if ($bakSha -ne $OrigDriverSha) {
        throw "Backup driver SHA-256 $bakSha does not match original $OrigDriverSha; refusing to restore"
    }
    $bakEntry = Get-ManifestDriverEntry $bakManifest
    if (([string]$bakEntry[1]).ToUpperInvariant() -ne $OrigDriverSha) {
        throw "Backup manifest driver entry is not the original hash; refusing to restore"
    }

    Copy-Item -LiteralPath $bakDriver -Destination $driverPath -Force
    Copy-Item -LiteralPath $bakManifest -Destination $manifestPath -Force

    $restoredSha = Get-Sha256Hex $driverPath
    if ($restoredSha -ne $OrigDriverSha) { throw "Restored driver SHA-256 $restoredSha != original $OrigDriverSha" }
    $restoredEntry = Get-ManifestDriverEntry $manifestPath
    if (([string]$restoredEntry[1]).ToUpperInvariant() -ne $OrigDriverSha) {
        throw "Restored manifest driver entry does not match original hash"
    }

    $restoredKitId = Get-ManifestKitId $manifestPath
    $restoredComputed = Get-ComputedKitId ([System.IO.File]::ReadAllText($manifestPath, [System.Text.Encoding]::UTF8))
    if ($restoredKitId -ne $restoredComputed) {
        throw "Restored manifest kit_id $restoredKitId != computed $restoredComputed"
    }

    $roots = @(Get-StateRoots $kit $StateRoot)
    $removedTotal = 0
    foreach ($r in $roots) {
        $removedTotal += Remove-DriverCacheEntries (Join-Path $r "hash_cache.json")
    }

    Write-Host "Rollback OK."
    Write-Host "Driver SHA-256 : $restoredSha (original)"
    Write-Host "Manifest entry : [$($restoredEntry[0]), $($restoredEntry[1])]"
    Write-Host "Kit id         : $restoredKitId (computed match)"
    Write-Host "Cache entries removed: $removedTotal"
    exit 0
}

# Action = apply
if (-not (Test-Path -LiteralPath $driverPath)) { throw "Driver not found: $driverPath" }
if (-not (Test-Path -LiteralPath $manifestPath)) { throw "Manifest not found: $manifestPath" }

$bytes = [System.IO.File]::ReadAllBytes($driverPath)
$curSha = Get-Sha256Hex $driverPath
$aState = Get-SiteGroupState $bytes $PatchASites
$cState = Get-SiteGroupState $bytes $PatchCSites
$needA = $false
$needC = $false
$knownSource = $false

if ($curSha -eq $OrigDriverSha) {
    if ($aState -ne "original" -or $cState -ne "original") {
        throw "Driver matches the original SHA-256 but patch-site bytes are A=$aState C=$cState; refusing to patch"
    }
    $needA = $true
    $needC = $true
    $knownSource = $true
} elseif ($curSha -eq $PatchADriverSha) {
    if ($aState -ne "patched" -or $cState -ne "original") {
        throw "Driver matches the Patch A SHA-256 but patch-site bytes are A=$aState C=$cState; refusing to continue"
    }
    $needC = $true
    $knownSource = $true
    Write-Host "Driver has Patch A only; applying Patch C."
} elseif ($curSha -eq $PatchedDriverSha) {
    if ($aState -ne "patched" -or $cState -ne "patched") {
        throw "Driver matches the patched SHA-256 but patch-site bytes are A=$aState C=$cState; refusing to continue"
    }
    Write-Host "Driver already patched (Patch A + Patch C)."
} elseif ($aState -eq "original" -and $cState -eq "original") {
    $needA = $true
    $needC = $true
    Write-Host "WARNING: driver SHA-256 is not the known original ($curSha) but both patch site groups match; patching anyway."
} elseif ($aState -eq "patched" -and $cState -eq "original") {
    $needC = $true
    Write-Host "WARNING: driver SHA-256 is not the known Patch A build ($curSha) but both patch site groups match; applying Patch C anyway."
} elseif ($aState -eq "patched" -and $cState -eq "patched") {
    throw "Driver already has both patch groups applied but its SHA-256 ($curSha) is not the expected patched hash; refusing to continue"
} else {
    throw "Driver is neither the original nor a known patched build (SHA-256 $curSha, sites A=$aState C=$cState); refusing to patch"
}

New-Item -ItemType Directory -Force -Path $BackupDir | Out-Null
if (-not (Test-Path -LiteralPath $bakDriver)) {
    if ($curSha -ne $OrigDriverSha) {
        throw "No pristine backup at $bakDriver and the installed driver is not the original ($curSha); refusing to patch without a rollback point. Pass -BackupDir with a directory holding the original alienlan-driver.exe.orig + ALIENLAN_PACKAGE.json.orig, or restore the original driver first."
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
if (-not (Test-Path -LiteralPath $bakManifest)) {
    $entryBefore = Get-ManifestDriverEntry $manifestPath
    if (([string]$entryBefore[1]).ToUpperInvariant() -ne $OrigDriverSha) {
        throw "Current manifest driver entry is not the original hash ($($entryBefore[1])); refusing to back it up as original"
    }
    Copy-Item -LiteralPath $manifestPath -Destination $bakManifest -Force
}
if (-not (Test-Path -LiteralPath $metaPath)) {
    Write-PatchMeta $metaPath $kit (Get-Sha256Hex $bakManifest) ((Get-Date).ToString("o"))
}

$needPatch = $needA -or $needC
if ($needPatch) {
    if ($needA) { Invoke-PatchGroup $bytes $PatchASites }
    if ($needC) { Invoke-PatchGroup $bytes $PatchCSites }
    [System.IO.File]::WriteAllBytes($driverPath, $bytes)
    if (Test-Path -LiteralPath $metaPath) {
        try {
            $meta = [System.IO.File]::ReadAllText($metaPath, [System.Text.Encoding]::UTF8) | ConvertFrom-Json
            $origManifestSha = [string]$meta.orig_manifest_sha256
            if ($origManifestSha -eq "") { $origManifestSha = Get-Sha256Hex $bakManifest }
            $created = [string]$meta.created
            if ($created -eq "") { $created = (Get-Date).ToString("o") }
            Write-PatchMeta $metaPath $kit $origManifestSha $created
        } catch {
            Write-Host "WARNING: could not update $metaPath : $($_.Exception.Message)"
        }
    }
}

$newSha = Get-Sha256Hex $driverPath
$newBytes = [System.IO.File]::ReadAllBytes($driverPath)
$newA = Get-SiteGroupState $newBytes $PatchASites
$newC = Get-SiteGroupState $newBytes $PatchCSites
if ($newA -ne "patched" -or $newC -ne "patched") {
    throw "Post-patch verification failed: patch sites are A=$newA C=$newC"
}
if ($knownSource -and $newSha -ne $PatchedDriverSha) {
    throw "Patched driver SHA-256 $newSha != expected $PatchedDriverSha"
}
$newSize = (Get-Item -LiteralPath $driverPath).Length

Set-ManifestDriverEntry $manifestPath $newSize $newSha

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
    $removedTotal += Remove-DriverCacheEntries (Join-Path $r "hash_cache.json")
}

Write-Host "Apply OK."
Write-Host "Driver SHA-256 : $newSha"
Write-Host "Driver size    : $newSize"
Write-Host "Patch sites    : A=$newA C=$newC"
Write-Host "Manifest entry : [$newSize, $newSha]"
Write-Host "Kit id         : $finalKitId (computed match)"
Write-Host "Cache entries removed: $removedTotal"
exit 0
