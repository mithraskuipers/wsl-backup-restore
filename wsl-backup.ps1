# WSL Full Backup Script - Interactive Location Selection
# Run as Administrator

# ============================================================================
# PREVENT AUTO-CLOSE
# ============================================================================

function Pause-Script {
    Write-Host "`nPress any key to exit..." -ForegroundColor Cyan
    $null = $Host.UI.RawUI.ReadKey("NoEcho,IncludeKeyDown")
}

trap {
    Write-Host "`nAn error occurred: $_" -ForegroundColor Red
    Write-Host $_.ScriptStackTrace -ForegroundColor Red
    Pause-Script
    exit 1
}

# ============================================================================
# OUTPUT HELPERS
# ============================================================================

function Write-Header {
    param([string]$text)
    Write-Host ""
    Write-Host "=============================================================" -ForegroundColor Cyan
    Write-Host "  $text" -ForegroundColor Cyan
    Write-Host "=============================================================" -ForegroundColor Cyan
}

function Write-Step {
    param([string]$step, [string]$text)
    Write-Host "[$step] " -ForegroundColor Yellow -NoNewline
    Write-Host $text -ForegroundColor White
}

function Write-Success {
    param([string]$text)
    Write-Host "  [OK] " -ForegroundColor Green -NoNewline
    Write-Host $text -ForegroundColor White
}

function Write-Info {
    param([string]$text)
    Write-Host "  [i] " -ForegroundColor Cyan -NoNewline
    Write-Host $text -ForegroundColor Gray
}

function Write-Warning {
    param([string]$text)
    Write-Host "  [!] " -ForegroundColor Yellow -NoNewline
    Write-Host $text -ForegroundColor Yellow
}

function Write-Error-Custom {
    param([string]$text)
    Write-Host "  [X] " -ForegroundColor Red -NoNewline
    Write-Host $text -ForegroundColor Red
}

# ============================================================================
# BACKUP LOCATION SELECTOR
# ============================================================================

function Get-BackupLocation {
    while ($true) {
        Write-Header "SELECT BACKUP LOCATION"
        
        # Use folder browser dialog
        Add-Type -AssemblyName System.Windows.Forms
        $folderBrowser = New-Object System.Windows.Forms.FolderBrowserDialog
        $folderBrowser.Description = "Select where to save the WSL backup"
        $folderBrowser.RootFolder = [System.Environment+SpecialFolder]::MyComputer
        $folderBrowser.ShowNewFolderButton = $true
        
        Write-Host "`nOpening folder browser..." -ForegroundColor Cyan
        Write-Host "Please select a folder to save your backup..." -ForegroundColor Gray
        
        $result = $folderBrowser.ShowDialog()
        
        if ($result -eq [System.Windows.Forms.DialogResult]::OK) {
            $basePath = $folderBrowser.SelectedPath
            Write-Success "Selected: $basePath"
            
            # Ask about subdirectory
            Write-Host "`nWould you like to create a subdirectory for the backup?" -ForegroundColor Cyan
            Write-Host "[Y] Yes, create a subdirectory" -ForegroundColor White
            Write-Host "[N] No, use the selected folder directly" -ForegroundColor White
            
            $subDirChoice = Read-Host "`nCreate subdirectory? (Y/N)"
            
            $finalPath = $basePath
            
            if ($subDirChoice -match '^[Yy]') {
                $subdirName = Read-Host "`nEnter subdirectory name (e.g., 'WSL_Backups', 'MyBackups')"
                
                if ([string]::IsNullOrWhiteSpace($subdirName)) {
                    Write-Warning "Empty subdirectory name, using 'WSL_Backups'"
                    $subdirName = "WSL_Backups"
                }
                
                # Clean the subdirectory name
                $subdirName = $subdirName.Trim()
                $invalidChars = [System.IO.Path]::GetInvalidFileNameChars()
                foreach ($char in $invalidChars) {
                    $subdirName = $subdirName.Replace($char, '_')
                }
                
                $finalPath = Join-Path $basePath $subdirName
            }
            
            # Show what the full path will look like with example
            Write-Host ""
            Write-Host "=============================================================" -ForegroundColor Magenta
            Write-Host "  BACKUP LOCATION PREVIEW" -ForegroundColor Magenta
            Write-Host "=============================================================" -ForegroundColor Magenta
            Write-Host ""
            Write-Host "Base directory:    " -ForegroundColor Gray -NoNewline
            Write-Host $finalPath -ForegroundColor White
            Write-Host ""
            Write-Host "Example backup:    " -ForegroundColor Gray -NoNewline
            Write-Host "$finalPath\Ubuntu_$(Get-Date -Format yyyy-MM-dd_HH-mm-ss)\ext4.vhdx" -ForegroundColor Yellow
            Write-Host ""
            
            # Ask for confirmation
            Write-Host "Is this correct?" -ForegroundColor Cyan
            Write-Host "[Y] Yes, use this location" -ForegroundColor Green
            Write-Host "[N] No, start over" -ForegroundColor Yellow
            Write-Host "[Q] Quit" -ForegroundColor Red
            
            $confirm = Read-Host "`nConfirm (Y/N/Q)"
            
            if ($confirm -match '^[Yy]') {
                # Create directory if it doesn't exist
                if (!(Test-Path $finalPath)) {
                    try {
                        New-Item -ItemType Directory -Path $finalPath -Force | Out-Null
                        Write-Success "Created directory: $finalPath"
                    } catch {
                        Write-Error-Custom "Failed to create directory: $_"
                        continue
                    }
                }
                return $finalPath
            } elseif ($confirm -match '^[Qq]') {
                Write-Host "`nBackup cancelled." -ForegroundColor Yellow
                Pause-Script
                exit
            } else {
                Write-Host "`nStarting over..." -ForegroundColor Yellow
                Start-Sleep 1
                continue
            }
        } else {
            Write-Host "`nNo folder selected. Exiting..." -ForegroundColor Yellow
            Pause-Script
            exit
        }
    }
}

# ============================================================================
# AUTHORITATIVE WSL DISCOVERY
# ============================================================================

function Get-WSLRegistryDistros {
    Write-Step "1/2" "Reading WSL registry (authoritative source)..."

    $lxssRoot = "HKCU:\Software\Microsoft\Windows\CurrentVersion\Lxss"
    $distros = @()

    if (!(Test-Path $lxssRoot)) {
        Write-Warning "WSL registry not found"
        return $distros
    }

    Get-ChildItem $lxssRoot | ForEach-Object {
        $props = Get-ItemProperty $_.PSPath
        if ($props.DistributionName -and $props.BasePath -and ![string]::IsNullOrWhiteSpace($props.BasePath)) {
            try {
                $vhdxPath = Join-Path $props.BasePath "ext4.vhdx"
                $distros += @{
                    Name     = $props.DistributionName
                    VHDXPath = $vhdxPath
                }
            } catch {
                Write-Info "Skipping $($props.DistributionName) - invalid path"
            }
        }
    }

    Write-Success "Found $($distros.Count) registered WSL distribution(s)"
    return $distros
}

function Find-AllVHDXFiles {
    Write-Step "2/2" "Scanning disk for ext4.vhdx files..."

    $searchRoots = @(
        "$env:LOCALAPPDATA\Packages",
        "$env:LOCALAPPDATA\Docker",
        "C:\ProgramData\Docker",
        "C:\WSL"
    )

    $results = @()

    foreach ($root in $searchRoots) {
        if (Test-Path $root) {
            Write-Info "Searching $root"
            Get-ChildItem -Path $root -Filter "ext4.vhdx" -Recurse -ErrorAction SilentlyContinue |
                ForEach-Object {
                    $results += @{
                        Path         = $_.FullName
                        SizeGB       = [math]::Round($_.Length / 1GB, 2)
                        LastModified = $_.LastWriteTime
                    }
                }
        }
    }

    Write-Success "Found $($results.Count) VHDX file(s)"
    return $results
}

# ============================================================================
# MENU
# ============================================================================

function Show-DistroSelection {
    param($distros, $allVhdx)

    Write-Header "SELECT WSL DISTRIBUTION TO BACKUP"

    $options = @()

    foreach ($d in $distros) {
        $info = if (Test-Path $d.VHDXPath) { Get-Item $d.VHDXPath } else { $null }
        $options += @{
            Type = "Registered"
            Name = $d.Name
            VHDX = $d.VHDXPath
            Info = $info
        }
    }

    foreach ($v in $allVhdx) {
        if ($distros.VHDXPath -notcontains $v.Path) {
            $options += @{
                Type = "Orphan"
                Name = "Unregistered VHDX"
                VHDX = $v.Path
                Info = $v
            }
        }
    }

    for ($i = 0; $i -lt $options.Count; $i++) {
        $o = $options[$i]
        Write-Host "`n[$i] " -ForegroundColor Yellow -NoNewline
        Write-Host "$($o.Name)" -ForegroundColor White
        Write-Host "    Path: $($o.VHDX)"
    }

    Write-Host "`n[M] Manual VHDX"
    Write-Host "[Q] Quit"
    return $options
}

function Get-UserSelection {
    param($options)

    while ($true) {
        $sel = Read-Host "`nSelect option"
        if ($sel -match '^[Qq]$') { return $null }
        if ($sel -match '^[Mm]$') { return 'MANUAL' }
        if ($sel -match '^\d+$' -and [int]$sel -lt $options.Count) {
            return $options[[int]$sel]
        }
        Write-Warning "Invalid selection"
    }
}

# ============================================================================
# BACKUP ENGINE
# ============================================================================

function Backup-WSLInstance {
    param($distroName, $vhdxPath, $backupPath)

    $folder = Join-Path $backupPath "$distroName`_$(Get-Date -Format yyyy-MM-dd_HH-mm-ss)"
    New-Item -ItemType Directory -Path $folder -Force | Out-Null

    Write-Step "1/3" "Shutting down WSL"
    wsl --shutdown
    Start-Sleep 3

    Write-Step "2/3" "Copying VHDX"
    Copy-Item $vhdxPath (Join-Path $folder "ext4.vhdx") -Force

    Write-Step "3/3" "Writing restore info"
    "wsl --import $distroName C:\WSL\$distroName $folder\ext4.vhdx" |
        Out-File (Join-Path $folder "RESTORE.txt")

    Write-Success "Backup complete"
    Write-Success "Location: $folder"
    return $folder
}

# ============================================================================
# MAIN
# ============================================================================

$identity = [Security.Principal.WindowsIdentity]::GetCurrent()
$principal = New-Object Security.Principal.WindowsPrincipal($identity)
$isAdmin = $principal.IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)

if (-not $isAdmin) {
    Write-Error-Custom "Run as Administrator"
    Pause-Script
    exit 1
}

Write-Header "WSL FULL BACKUP - INTERACTIVE VERSION"

# First, get backup location from user
$BackupPath = Get-BackupLocation

Write-Host "`nBackup location set to: $BackupPath" -ForegroundColor Green
Start-Sleep 2

# Now proceed with distro selection
$distros = Get-WSLRegistryDistros
$vhdxFiles = Find-AllVHDXFiles

$options = @(Show-DistroSelection $distros $vhdxFiles)
$selected = Get-UserSelection $options

if ($null -eq $selected) { Pause-Script; exit }

if ($selected -eq 'MANUAL') {
    Backup-WSLInstance (Read-Host "Name") (Read-Host "VHDX path") $BackupPath
} else {
    Backup-WSLInstance $selected.Name $selected.VHDX $BackupPath
}

Pause-Script
