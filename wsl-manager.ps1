# Unified entry point for the WSL backup and restore workflows.
# This menu runs unelevated; the individual launchers elevate only when needed.

$ErrorActionPreference = "Stop"

function Show-MainMenu {
    Clear-Host
    Write-Host "=============================================================" -ForegroundColor Cyan
    Write-Host "  WSL BACKUP & RESTORE" -ForegroundColor Cyan
    Write-Host "=============================================================" -ForegroundColor Cyan
    Write-Host ""
    Write-Host "  [B] Back up a WSL distribution" -ForegroundColor White
    Write-Host "  [R] Restore a WSL backup" -ForegroundColor White
    Write-Host "  [Q] Quit" -ForegroundColor Gray
    Write-Host ""
}

while ($true) {
    Show-MainMenu
    $choice = (Read-Host "Choose an action").Trim()

    if ($choice -match '^(?i)q$') {
        break
    }

    switch -Regex ($choice) {
        '^(?i)b$' { $launcherName = "workflows\wsl-backup.bat"; break }
        '^(?i)r$' { $launcherName = "workflows\wsl-restore.bat"; break }
        default {
            Write-Host "`nChoose B, R, or Q." -ForegroundColor Yellow
            Start-Sleep -Seconds 1
            continue
        }
    }

    $launcherPath = Join-Path $PSScriptRoot $launcherName
    if (-not (Test-Path -LiteralPath $launcherPath -PathType Leaf)) {
        Write-Host "`nCould not find launcher: $launcherPath" -ForegroundColor Red
        Read-Host "Press Enter to return to the menu" | Out-Null
        continue
    }

    Clear-Host
    Write-Host "Starting $($launcherName -replace '\.bat$', '')..." -ForegroundColor Cyan
    & $launcherPath

    if ($LASTEXITCODE -and $LASTEXITCODE -ne 0) {
        Write-Host "`nThe selected workflow exited with code $LASTEXITCODE." -ForegroundColor Yellow
        Read-Host "Press Enter to return to the menu" | Out-Null
    }
}

Clear-Host
Write-Host "WSL Backup & Restore closed." -ForegroundColor Cyan
