# StreamGate - FULL SYSTEM CONTROLLER

#Requires -Version 5.1
#Requires -RunAsAdministrator

param(
    [ValidateSet("ARM","RESTORE","TOGGLE","STATUS")]
    [string]$Mode = "TOGGLE"
)

$SnapshotPath = Join-Path $env:TEMP "StreamGate_Snapshot.json"

$Services = @(
    "AppMgmt","BITS","BthAvctpSvc","CDPSvc","DoSvc",
    "HvHost","IKEEXT","LanmanServer","SharedAccess",
    "SSDPSRV","Tailscale","UsoSvc","vmcompute","WSLService"
)

function Log($m){ Write-Host "[StreamGate] $m" -ForegroundColor Cyan }

function Stop-WSL {
    if (Get-Command wsl.exe -ErrorAction SilentlyContinue) {
        Log "Stopping WSL..."
        wsl.exe --shutdown
    }
}

function Stop-Services {
    $stopped = @()

    foreach ($s in $Services) {
        $svc = Get-Service $s -ErrorAction SilentlyContinue
        if ($svc -and $svc.Status -eq "Running") {
            Stop-Service $s -Force -ErrorAction SilentlyContinue
            $stopped += $s
        }
    }

    return $stopped
}

function Start-Services($list) {
    foreach ($s in $list) {
        Start-Service $s -ErrorAction SilentlyContinue
    }
}

function Disable-Defender {
    Set-MpPreference -DisableRealtimeMonitoring $true `
        -DisableBehaviorMonitoring $true `
        -DisableIOAVProtection $true `
        -DisableScriptScanning $true `
        -ErrorAction SilentlyContinue
}

function Enable-Defender {
    Set-MpPreference -DisableRealtimeMonitoring $false `
        -DisableBehaviorMonitoring $false `
        -DisableIOAVProtection $false `
        -DisableScriptScanning $false `
        -ErrorAction SilentlyContinue
}

function ARM {
    Log "ARMING SYSTEM"
    Stop-WSL
    Disable-Defender

    $stopped = Stop-Services

    @{
        stopped = $stopped
    } | ConvertTo-Json | Set-Content $SnapshotPath
}

function RESTORE {
    Log "RESTORING SYSTEM"

    if (Test-Path $SnapshotPath) {
        $data = Get-Content $SnapshotPath | ConvertFrom-Json
        Enable-Defender
        Start-Services $data.stopped
        Remove-Item $SnapshotPath -Force
    }
}

switch ($Mode) {
    "ARM" { ARM }
    "RESTORE" { RESTORE }
    "TOGGLE" {
        ARM
        Read-Host "Press ENTER after stream"
        RESTORE
    }
    "STATUS" {
        if (Test-Path $SnapshotPath) {
            "ARMED"
        } else {
            "NOT ARMED"
        }
    }
}
