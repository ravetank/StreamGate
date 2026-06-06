<#PSScriptInfo
.VERSION 3.1
.AUTHOR Christopher Jackson
.COMPANYNAME Reason2Funk Records
.DESCRIPTION
    StreamGate — Unified Live Stream System State Controller

    Persists ARM state to disk so ARM and RESTORE can be called as
    separate invocations (e.g. from an external launcher or hotkey).

    Modes:
        -Mode ARM       Snapshot state, kill services, disable Defender
        -Mode RESTORE   Reload snapshot, re-enable services, restore Defender
        -Mode TOGGLE    ARM, wait for keypress, RESTORE (interactive)
        -Mode STATUS    Show current snapshot state without modifying anything

    Use -Force with ARM/TOGGLE to overwrite an existing snapshot.

    Snapshot file: $env:ProgramData\StreamGate\StreamGate_Snapshot.json
    Log file:      $env:ProgramData\StreamGate\StreamGate.log
#>

#Requires -Version 5.1
#Requires -RunAsAdministrator

<#
.SYNOPSIS
    Deterministic live-stream system-state controller (ARM / RESTORE / TOGGLE / STATUS).

.DESCRIPTION
    Snapshots Microsoft Defender real-time settings and a curated list of
    background Windows services, disables/stops them for streaming, and
    restores the exact prior state afterward. State is persisted to disk so
    ARM and RESTORE can run as separate elevated invocations.

.PARAMETER Mode
    ARM      Capture state, shut down WSL, disable Defender, stop services.
    RESTORE  Reload the snapshot, restore Defender, restart stopped services.
    TOGGLE   ARM, wait for a keypress, then RESTORE (default; interactive).
    STATUS   Show the current snapshot state without modifying anything.

.PARAMETER Force
    Overwrite an existing snapshot when ARMing. Without it, ARM refuses to run
    when a snapshot already exists, to avoid corrupting the saved baseline.

.EXAMPLE
    .\StreamGate.ps1 -Mode ARM
    Prepares the system for streaming and writes a snapshot.

.EXAMPLE
    .\StreamGate.ps1 -Mode RESTORE
    Restores the system from the snapshot written by ARM.

.EXAMPLE
    .\StreamGate.ps1
    Interactive TOGGLE: ARM, wait for ENTER, then RESTORE.

.NOTES
    Requires Windows PowerShell 5.1+ and Administrator privileges.
    Snapshot/log directory: $env:ProgramData\StreamGate\
#>
[CmdletBinding()]
param(
    [ValidateSet("ARM", "RESTORE", "TOGGLE", "STATUS")]
    [string]$Mode = "TOGGLE",

    # Overwrite an existing snapshot when ARMing. Without this, ARM refuses to
    # run if a snapshot already exists, because re-ARMing would capture the
    # already-modified state as the new "baseline" and corrupt RESTORE.
    [switch]$Force
)

Set-StrictMode -Version Latest
$ErrorActionPreference = "Stop"

# ============================================================================
# PATHS
# ============================================================================

# Use a fixed, machine-wide location so ARM and RESTORE resolve the same files
# regardless of which account/elevation context launches each invocation
# ($env:TEMP varies per user/elevation and could hide the snapshot from RESTORE).
$StreamGateDir = Join-Path $env:ProgramData "StreamGate"
$SnapshotPath  = Join-Path $StreamGateDir "StreamGate_Snapshot.json"
$LogPath       = Join-Path $StreamGateDir "StreamGate.log"

if (-not (Test-Path $StreamGateDir)) {
    New-Item -ItemType Directory -Path $StreamGateDir -Force | Out-Null
}

# Snapshot schema version. Bump when the on-disk JSON shape changes so that
# RESTORE can detect and reject snapshots it does not understand.
$SnapshotSchemaVersion = 1

# ============================================================================
# STATIC SERVICE LIST
#
# Per-session suffixed services (CDPUserSvc, UdkUserSvc, WpnUserService) are
# NOT listed here — they are resolved dynamically at runtime via
# Resolve-PerSessionServices below, so the script works regardless of the
# session suffix on the current machine.
# ============================================================================

$StaticTargetServices = @(
    "AppMgmt"
    "BITS"
    "BthAvctpSvc"
    "CDPSvc"
    "CoworkVMService"
    "DisplayEnhancementService"
    "DoSvc"
    "HvHost"
    "IKEEXT"
    "LanmanServer"
    "lfsvc"
    "LicenseManager"
    "lmhosts"
    "NcbService"
    "SharedAccess"
    "SSDPSRV"
    "Tailscale"
    "UsoSvc"
    "VeeamEndpointBackupSvc"
    "vmcompute"
    "WSLService"
)

# Base names for per-session suffixed services. The suffix (_xxxxxxx) is
# appended by Windows per login session and varies between machines/reboots.
$PerSessionServiceBases = @(
    "CDPUserSvc"
    "UdkUserSvc"
    "WpnUserService"
)

# ============================================================================
# LOGGING
# ============================================================================

function Write-Log {
    param(
        [string]$Message,

        # Constrain to valid [ConsoleColor] names so a typo can't throw inside
        # Write-Host (which would abort the script under ErrorActionPreference=Stop).
        [ValidateSet(
            "Black", "DarkBlue", "DarkGreen", "DarkCyan", "DarkRed", "DarkMagenta",
            "DarkYellow", "Gray", "DarkGray", "Blue", "Green", "Cyan", "Red",
            "Magenta", "Yellow", "White"
        )]
        [string]$Color = "Cyan"
    )

    $timestamp = Get-Date -Format "yyyy-MM-dd HH:mm:ss"
    $line      = "[$timestamp] $Message"

    Write-Host "[StreamGate] $Message" -ForegroundColor $Color

    try {
        Add-Content -Path $LogPath -Value $line -Encoding UTF8
    }
    catch {
        # Log write failure is non-fatal
        Write-Host "[StreamGate] WARNING: Could not write to log file: $_" -ForegroundColor Yellow
    }
}

# ============================================================================
# STARTUP
#
# Elevation is enforced by '#Requires -RunAsAdministrator' above, so no manual
# check is needed — PowerShell refuses to run the script without it.
# ============================================================================

Write-Log "StreamGate $Mode initiated." "Green"

# ============================================================================
# DYNAMIC PER-SESSION SERVICE RESOLUTION
#
# Windows appends a unique hex suffix to certain per-user services each
# session (e.g. CDPUserSvc_a7d68). Query the SCM directly for all services
# whose names begin with the known base strings, and include only those
# that are currently installed (regardless of state).
# ============================================================================

function Resolve-PerSessionServices {

    $resolved = [System.Collections.Generic.List[string]]::new()

    foreach ($base in $PerSessionServiceBases) {
        $matchedServices = Get-Service -Name "$base*" -ErrorAction SilentlyContinue
        foreach ($svc in $matchedServices) {
            $resolved.Add($svc.Name)
            Write-Log "Resolved per-session service: $($svc.Name)" "DarkCyan"
        }
    }

    return $resolved.ToArray()
}

# ============================================================================
# SNAPSHOT PERSISTENCE
# ============================================================================

function Save-Snapshot {
    param(
        [hashtable]$DefenderState,
        [string[]]$StoppedServices
    )

    $snapshot = @{
        Version          = $SnapshotSchemaVersion
        Timestamp        = (Get-Date -Format "o")
        DefenderState    = $DefenderState
        StoppedServices  = $StoppedServices
    }

    try {
        $snapshot | ConvertTo-Json -Depth 5 | Set-Content -Path $SnapshotPath -Encoding UTF8
        Write-Log "Snapshot saved to: $SnapshotPath" "Green"
    }
    catch {
        Write-Log "CRITICAL: Failed to save snapshot — $_" "Red"
        throw
    }
}

function Import-Snapshot {

    if (-not (Test-Path $SnapshotPath)) {
        Write-Log "No snapshot found at $SnapshotPath — cannot restore." "Red"
        return $null
    }

    try {
        $raw      = Get-Content -Path $SnapshotPath -Raw -Encoding UTF8
        $snapshot = $raw | ConvertFrom-Json

        # Reject snapshots from an incompatible schema version. Older snapshots
        # (pre-versioning) have no Version property; treat those as version 0.
        $version = 0
        if ($snapshot.PSObject.Properties.Name -contains "Version") {
            $version = [int]$snapshot.Version
        }
        if ($version -ne $SnapshotSchemaVersion) {
            Write-Log "CRITICAL: Snapshot schema version $version is not supported (expected $SnapshotSchemaVersion). Refusing to restore from it." "Red"
            return $null
        }

        # ConvertTo-Json collapses a single-element array to a scalar (and an
        # empty array to $null), so normalize StoppedServices back to a
        # [string[]] here. Every consumer (RESTORE, STATUS) can then rely on
        # array semantics (.Count, foreach) without special-casing.
        $stopped = @()
        if ($null -ne $snapshot.StoppedServices) {
            $stopped = @($snapshot.StoppedServices)
        }
        $snapshot.StoppedServices = [string[]]$stopped

        Write-Log "Snapshot loaded. ARM timestamp: $($snapshot.Timestamp)" "Green"
        return $snapshot
    }
    catch {
        Write-Log "CRITICAL: Failed to parse snapshot — $_" "Red"
        return $null
    }
}

function Remove-Snapshot {
    if (Test-Path $SnapshotPath) {
        Remove-Item $SnapshotPath -Force -ErrorAction SilentlyContinue
        Write-Log "Snapshot cleared." "DarkCyan"
    }
}

# ============================================================================
# DEFENDER CONTROL
# ============================================================================

function Get-DefenderState {

    try {
        $prefs = Get-MpPreference

        $state = @{
            DisableRealtimeMonitoring        = [bool]$prefs.DisableRealtimeMonitoring
            DisableBehaviorMonitoring        = [bool]$prefs.DisableBehaviorMonitoring
            DisableBlockAtFirstSee           = [bool]$prefs.DisableBlockAtFirstSee
            DisableIOAVProtection            = [bool]$prefs.DisableIOAVProtection
            DisableIntrusionPreventionSystem = [bool]$prefs.DisableIntrusionPreventionSystem
            DisableScriptScanning            = [bool]$prefs.DisableScriptScanning
        }

        Write-Log "Defender state captured." "Green"
        return $state
    }
    catch {
        Write-Log "WARNING: Could not capture Defender state — $_" "Yellow"
        return $null
    }
}

function Disable-Defender {

    Write-Log "Disabling Defender real-time protections..." "Yellow"

    try {
        Set-MpPreference `
            -DisableRealtimeMonitoring        $true `
            -DisableBehaviorMonitoring        $true `
            -DisableBlockAtFirstSee           $true `
            -DisableIOAVProtection            $true `
            -DisableIntrusionPreventionSystem $true `
            -DisableScriptScanning            $true `
            -ErrorAction Stop

        Write-Log "Defender protections disabled." "Green"
    }
    catch {
        Write-Log "WARNING: Defender disable failed — $_" "Yellow"
    }
}

function Restore-Defender {
    param([object]$SavedState)

    Write-Log "Restoring Defender state..." "Yellow"

    try {
        if ($SavedState) {
            Set-MpPreference `
                -DisableRealtimeMonitoring        $SavedState.DisableRealtimeMonitoring `
                -DisableBehaviorMonitoring        $SavedState.DisableBehaviorMonitoring `
                -DisableBlockAtFirstSee           $SavedState.DisableBlockAtFirstSee `
                -DisableIOAVProtection            $SavedState.DisableIOAVProtection `
                -DisableIntrusionPreventionSystem $SavedState.DisableIntrusionPreventionSystem `
                -DisableScriptScanning            $SavedState.DisableScriptScanning `
                -ErrorAction Stop

            Write-Log "Defender restored to snapshotted state." "Green"
        }
        else {
            Write-Log "No snapshot — restoring Defender to safe defaults." "Yellow"

            Set-MpPreference `
                -DisableRealtimeMonitoring        $false `
                -DisableBehaviorMonitoring        $false `
                -DisableBlockAtFirstSee           $false `
                -DisableIOAVProtection            $false `
                -DisableIntrusionPreventionSystem $false `
                -DisableScriptScanning            $false `
                -ErrorAction Stop

            Write-Log "Defender safe defaults applied." "Green"
        }
    }
    catch {
        Write-Log "WARNING: Defender restore failed — $_" "Yellow"
    }
}

# ============================================================================
# WSL
# ============================================================================

function Stop-WSL {
    if (Get-Command wsl.exe -ErrorAction SilentlyContinue) {
        Write-Log "Shutting down WSL subsystem..." "Yellow"
        wsl.exe --shutdown
        # Native commands don't honor ErrorActionPreference, so check the exit
        # code explicitly rather than assuming the shutdown succeeded.
        if ($LASTEXITCODE -ne 0) {
            Write-Log "WARNING: wsl.exe --shutdown returned exit code $LASTEXITCODE." "Yellow"
        }
        else {
            Write-Log "WSL shutdown issued." "Green"
        }
        Start-Sleep -Seconds 2
    }
    else {
        Write-Log "wsl.exe not found — skipping WSL shutdown." "DarkCyan"
    }
}

# ============================================================================
# SERVICE CONTROL
# ============================================================================

function Stop-TargetServices {
    param([string[]]$ServiceList)

    $stopped = [System.Collections.Generic.List[string]]::new()

    foreach ($svcName in $ServiceList) {

        try {
            $svc = Get-Service -Name $svcName -ErrorAction Stop

            if ($svc.Status -eq "Running") {
                Write-Log "Stopping: $svcName" "Yellow"
                Stop-Service -Name $svcName -Force -ErrorAction Stop
                $stopped.Add($svcName)
                Write-Log "Stopped:  $svcName" "Green"
            }
            else {
                Write-Log "Skipping: $svcName (Status: $($svc.Status))" "DarkCyan"
            }
        }
        catch {
            Write-Log "WARNING: Could not stop $svcName — $_" "Yellow"
        }
    }

    return $stopped.ToArray()
}

function Start-TargetServices {
    param([string[]]$ServiceList)

    $failedServices = [System.Collections.Generic.List[string]]::new()

    foreach ($svcName in $ServiceList) {

        Write-Log "Starting: $svcName" "Yellow"

        try {
            Start-Service -Name $svcName -ErrorAction Stop

            # Verify the service actually reached Running state
            $svc = Get-Service -Name $svcName -ErrorAction SilentlyContinue

            if ($svc -and $svc.Status -eq "Running") {
                Write-Log "Confirmed running: $svcName" "Green"
            }
            else {
                $actualStatus = if ($svc) { $svc.Status } else { "not found" }
                Write-Log "WARNING: $svcName start issued but status is: $actualStatus" "Yellow"
                $failedServices.Add($svcName)
            }
        }
        catch {
            Write-Log "WARNING: Failed to start $svcName — $_" "Yellow"
            $failedServices.Add($svcName)
        }
    }

    if ($failedServices.Count -gt 0) {
        Write-Log "--- Services that did not confirm Running: $($failedServices -join ', ') ---" "Yellow"
    }
}

# ============================================================================
# MODES
# ============================================================================

function Invoke-Arm {
    param([switch]$Force)

    Write-Log "=== ARMING STREAM STATE ===" "Magenta"

    # Refuse to re-ARM over an existing snapshot. Re-ARMing would capture the
    # already-disabled Defender state and already-stopped services as the new
    # "baseline", so a later RESTORE would revert to the armed (not original)
    # state and never restart the originally-stopped services.
    if (Test-Path $SnapshotPath) {
        if (-not $Force) {
            Write-Log "Existing snapshot found — system may already be ARMED. Refusing to re-ARM (this would corrupt the saved baseline). Run RESTORE first, or pass -Force to overwrite." "Red"
            exit 1
        }
        Write-Log "WARNING: Existing snapshot found — overwriting because -Force was specified." "Yellow"
    }

    # Capture Defender state BEFORE making any changes
    $defenderState = Get-DefenderState

    # Build full service list: static + dynamically resolved per-session services
    $perSessionServices = Resolve-PerSessionServices
    $fullServiceList    = $StaticTargetServices + $perSessionServices

    # Shut down WSL before stopping services (WSLService may not stop cleanly otherwise)
    Stop-WSL

    # Only disable Defender if we successfully captured its prior state. If
    # capture failed, RESTORE could not faithfully revert it, so leave it alone.
    if ($null -ne $defenderState) {
        Disable-Defender
    }
    else {
        Write-Log "WARNING: Defender state could not be captured — skipping Defender changes to avoid an unrestorable state." "Yellow"
    }

    # Stop services and record which ones were actually running
    $stoppedServices = Stop-TargetServices -ServiceList $fullServiceList

    # Persist snapshot to disk for use by a separate RESTORE invocation
    Save-Snapshot -DefenderState $defenderState -StoppedServices $stoppedServices

    Write-Log "=== SYSTEM ARMED. Ready for streaming. ===" "Green"
}

function Invoke-Restore {

    Write-Log "=== RESTORING SYSTEM STATE ===" "Magenta"

    $snapshot = Import-Snapshot

    if (-not $snapshot) {
        Write-Log "CRITICAL: Cannot restore — no valid snapshot available." "Red"
        exit 1
    }

    # Restore Defender to its exact pre-ARM state
    Restore-Defender -SavedState $snapshot.DefenderState

    # Restart only the services that were actually stopped during ARM
    $servicesToRestore = @($snapshot.StoppedServices)

    if ($servicesToRestore.Count -gt 0) {
        Write-Log "Restoring $($servicesToRestore.Count) service(s)..." "Cyan"
        Start-TargetServices -ServiceList $servicesToRestore
    }
    else {
        Write-Log "No services were recorded as stopped — nothing to restore." "DarkCyan"
    }

    # Clean up snapshot file after successful restore
    Remove-Snapshot

    Write-Log "=== SYSTEM RESTORED TO BASELINE STATE ===" "Green"
}

function Invoke-Status {

    Write-Log "=== STREAMGATE STATUS ===" "Magenta"

    if (Test-Path $SnapshotPath) {
        $snapshot = Import-Snapshot
        if ($snapshot) {
            Write-Log "State: ARMED (snapshot from $($snapshot.Timestamp))" "Yellow"
            Write-Log "Stopped services recorded: $($snapshot.StoppedServices.Count)" "Cyan"
            foreach ($svc in $snapshot.StoppedServices) {
                Write-Log "  - $svc" "DarkCyan"
            }
        }
    }
    else {
        Write-Log "State: NOT ARMED (no snapshot on disk)" "Green"
    }
}

# ============================================================================
# EXECUTION
# ============================================================================

switch ($Mode) {

    "ARM" {
        Invoke-Arm -Force:$Force
    }

    "RESTORE" {
        Invoke-Restore
    }

    "TOGGLE" {
        # ARM is outside the try so a failed/refused ARM does NOT trigger a
        # restore. Once ARM succeeds, the finally guarantees RESTORE runs even
        # if the wait is interrupted (Ctrl+C), so the system is never left armed.
        Invoke-Arm -Force:$Force
        try {
            Write-Host ""
            Write-Host "[StreamGate] Stream environment ready. Launch OBS / your stack now." -ForegroundColor Magenta
            Write-Host ""
            Read-Host "Press ENTER after stream ends to restore system state"
        }
        finally {
            Invoke-Restore
        }
    }

    "STATUS" {
        Invoke-Status
    }
}