# WSL Restore Script - Interactive Edition with File Browser
# Run as Administrator

param(
    [string]$BackupPath = "",
    [string]$DefaultInstallRoot,
    [switch]$PickerOnly,
    [string]$SelectedVhdxPath = ""
)

# ============================================================================
# PREVENT AUTO-CLOSE
# ============================================================================

function Pause-Script {
    if ($script:HasPaused) { return }
    $script:HasPaused = $true
    Write-Host "`nPress any key to exit..." -ForegroundColor Cyan
    $null = $Host.UI.RawUI.ReadKey("NoEcho,IncludeKeyDown")
}

$script:HasPaused = $false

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
# STEP COUNTER (so numbering can't drift out of sync with what's printed)
# ============================================================================

$script:StepTotal = 0
$script:StepCurrent = 0

function Start-StepCounter {
    param([int]$total)
    $script:StepTotal = $total
    $script:StepCurrent = 0
}

function Write-NextStep {
    param([string]$text)
    $script:StepCurrent++
    Write-Step "$($script:StepCurrent)/$($script:StepTotal)" $text
}

# ============================================================================
# INPUT HELPERS
# ============================================================================

function Read-HostWithDefault {
    param(
        [string]$Prompt,
        [string]$Default = "",
        [scriptblock]$Validate = $null,
        [string]$ValidationMessage = "Invalid input, please try again."
    )
    while ($true) {
        $promptText = if ($Default) { "$Prompt (Enter for '$Default')" } else { $Prompt }
        $value = (Read-Host $promptText).Trim()
        if ([string]::IsNullOrWhiteSpace($value)) { $value = $Default }

        if ($Validate -and !(& $Validate $value)) {
            Write-Warning $ValidationMessage
            continue
        }
        return $value
    }
}

function Confirm-Action {
    param(
        [string]$Prompt,
        [bool]$DefaultYes = $false
    )
    $suffix = if ($DefaultYes) { "[Y/n]" } else { "[y/N]" }
    while ($true) {
        $resp = (Read-Host "$Prompt $suffix").Trim()
        if ([string]::IsNullOrWhiteSpace($resp)) { return $DefaultYes }
        if ($resp -match '^(?i)y(es)?$') { return $true }
        if ($resp -match '^(?i)n(o)?$') { return $false }
        Write-Warning "Please enter y or n."
    }
}

function Test-ValidDistroName {
    param([string]$name)
    if ([string]::IsNullOrWhiteSpace($name)) { return $false }
    if ($name -match '[\\/:\*\?"<>\|]') { return $false }
    return $true
}

# ============================================================================
# FOLDER / FILE BROWSER (gsudo-safe dialogs)
# ============================================================================

function Show-FolderBrowser {
    param(
        [string]$Description = "Select WSL Backup Folder",
        [string]$InitialDirectory = $BackupPath
    )

    # Shell.Application COM object - works reliably in gsudo/elevated sessions.
    # WinForms dialogs fail silently in gsudo due to window station isolation.
    $shell = New-Object -ComObject Shell.Application
    $folder = $shell.BrowseForFolder(0, $Description, 0, 17)  # 17 = This PC root, allows browsing all drives

    if ($null -ne $folder) {
        return $folder.Self.Path
    }
    return $null
}

function Show-FolderDropPicker {
    param(
        [string]$Description = "Select WSL Backups Folder",
        [string]$InitialDirectory = $BackupPath
    )

    # A real drag-and-drop surface needs a live WinForms message loop, which is
    # exactly what fails silently when run in-process under gsudo elevation (see
    # note on Show-FolderBrowser above). So this spins up a small standalone
    # PowerShell process to host the window - the same "separate process" trick
    # Show-FileBrowser already relies on for gsudo-safe dialogs - and hands the
    # chosen path back via a temp file. Its own Browse button still uses the
    # proven Shell.Application dialog rather than a WinForms one, for the same
    # reason. If the picker process can't be launched at all, this falls back to
    # Show-FolderBrowser so the user is never left stuck.
    $resultFile = [System.IO.Path]::GetTempFileName()
    $vhdxResultFile = [System.IO.Path]::GetTempFileName()
    $pickerScript = [System.IO.Path]::GetTempFileName() + ".ps1"
    Remove-Item $resultFile -Force -ErrorAction SilentlyContinue
    Remove-Item $vhdxResultFile -Force -ErrorAction SilentlyContinue

    $pickerCode = @'
param([string]$ResultFile, [string]$VhdxResultFile, [string]$InitialDir, [string]$PickerDescription)

Add-Type -AssemblyName System.Windows.Forms
Add-Type -AssemblyName System.Drawing

$form = New-Object System.Windows.Forms.Form
$form.Text = "Choose a WSL backup folder"
$form.ClientSize = New-Object System.Drawing.Size(720, 540)
$form.StartPosition = "CenterScreen"
$form.TopMost = $true
$form.FormBorderStyle = "FixedDialog"
$form.MaximizeBox = $false
$form.MinimizeBox = $false
$form.Tag = $null
$form.AllowDrop = $true
$idleText = "DROP YOUR BACKUP FOLDER HERE`n`nOr choose Browse to find it on your PC."

$dropLabel = New-Object System.Windows.Forms.Label
$dropLabel.Text = $idleText
$dropLabel.TextAlign = "MiddleCenter"
$dropLabel.Location = New-Object System.Drawing.Point(16, 16)
$dropLabel.Size = New-Object System.Drawing.Size(688, 155)
$dropLabel.BackColor = [System.Drawing.Color]::FromArgb(245, 248, 252)
$dropLabel.ForeColor = [System.Drawing.Color]::FromArgb(45, 65, 85)
$dropLabel.BorderStyle = "FixedSingle"
$dropLabel.Font = New-Object System.Drawing.Font("Segoe UI Semibold", 11)
$dropLabel.Padding = New-Object System.Windows.Forms.Padding(16)
$dropLabel.AllowDrop = $true

$listTitle = New-Object System.Windows.Forms.Label
$listTitle.Text = "BACKUPS IN THIS FOLDER"
$listTitle.Location = New-Object System.Drawing.Point(16, 182)
$listTitle.Size = New-Object System.Drawing.Size(688, 34)
$listTitle.Padding = New-Object System.Windows.Forms.Padding(14, 10, 0, 0)
$listTitle.Font = New-Object System.Drawing.Font("Segoe UI Semibold", 10)
$listTitle.ForeColor = [System.Drawing.Color]::FromArgb(45, 65, 85)

$backupList = New-Object System.Windows.Forms.ListBox
$backupList.Location = New-Object System.Drawing.Point(16, 216)
$backupList.Size = New-Object System.Drawing.Size(688, 250)
$backupList.Font = New-Object System.Drawing.Font("Segoe UI", 10)
$backupList.IntegralHeight = $false
$backupList.DisplayMember = "Display"
$backupList.AllowDrop = $true

$buttonPanel = New-Object System.Windows.Forms.Panel
$buttonPanel.Dock = "Bottom"
$buttonPanel.Height = 58

$browseButton = New-Object System.Windows.Forms.Button
$browseButton.Text = "Browse..."
$browseButton.Size = New-Object System.Drawing.Size(120, 34)
$browseButton.Location = New-Object System.Drawing.Point(132, 12)

$continueButton = New-Object System.Windows.Forms.Button
$continueButton.Text = "Continue"
$continueButton.Size = New-Object System.Drawing.Size(120, 34)
$continueButton.Location = New-Object System.Drawing.Point(266, 12)
$continueButton.Enabled = $false

$cancelButton = New-Object System.Windows.Forms.Button
$cancelButton.Text = "Cancel"
$cancelButton.Size = New-Object System.Drawing.Size(120, 34)
$cancelButton.Location = New-Object System.Drawing.Point(400, 12)

$buttonPanel.Controls.Add($browseButton)
$buttonPanel.Controls.Add($continueButton)
$buttonPanel.Controls.Add($cancelButton)
$form.Controls.Add($dropLabel)
$form.Controls.Add($backupList)
$form.Controls.Add($listTitle)
$form.Controls.Add($buttonPanel)
$form.AcceptButton = $continueButton
$form.CancelButton = $cancelButton

$loadBackupFolder = {
    param([string]$FolderPath)
    $backupList.Items.Clear()
    $form.Tag = $FolderPath
    $candidates = @()
    $candidates += Get-ChildItem -LiteralPath $FolderPath -File -Filter "*.vhdx" -ErrorAction SilentlyContinue
    foreach ($childFolder in (Get-ChildItem -LiteralPath $FolderPath -Directory -ErrorAction SilentlyContinue)) {
        $candidates += Get-ChildItem -LiteralPath $childFolder.FullName -File -Filter "*.vhdx" -ErrorAction SilentlyContinue
    }
    foreach ($candidate in $candidates) {
        $backupList.Items.Add([PSCustomObject]@{
            Display = "{0}    |    {1:N2} GB    |    {2}" -f $candidate.BaseName, ($candidate.Length / 1GB), $candidate.DirectoryName
            Path = $candidate.FullName
        }) | Out-Null
    }
    $dropLabel.BackColor = [System.Drawing.Color]::FromArgb(221, 241, 229)
    if ($candidates.Count -eq 0) {
        $dropLabel.Text = "FOLDER SELECTED`n`n$FolderPath`n`nNo .vhdx files found here or one folder below."
        $continueButton.Enabled = $false
    } else {
        $dropLabel.Text = "FOLDER SELECTED`n`n$FolderPath`n`nSelect a backup below, then Continue."
        $backupList.SelectedIndex = 0
        $continueButton.Enabled = $true
    }
}

$backupList.Add_SelectedIndexChanged({
    $continueButton.Enabled = ($null -ne $backupList.SelectedItem)
})

$dragEnterHandler = {
    if ($args[1].Data.GetDataPresent([System.Windows.Forms.DataFormats]::FileDrop)) {
        $args[1].Effect = [System.Windows.Forms.DragDropEffects]::Copy
        $dropLabel.BackColor = [System.Drawing.Color]::FromArgb(221, 241, 229)
        $dropLabel.Text = "RELEASE TO USE THIS FOLDER`n`nBackup folders and folders containing backups are accepted."
    } else {
        $args[1].Effect = [System.Windows.Forms.DragDropEffects]::None
        $dropLabel.BackColor = [System.Drawing.Color]::FromArgb(252, 232, 232)
        $dropLabel.Text = "That item cannot be used here.`n`nDrop a folder from File Explorer, or choose Browse."
    }
}

$dragLeaveHandler = {
    $dropLabel.BackColor = [System.Drawing.Color]::FromArgb(245, 248, 252)
    $dropLabel.Text = $idleText
}

$dragDropHandler = {
    $paths = $args[1].Data.GetData([System.Windows.Forms.DataFormats]::FileDrop)
    if ($paths -and $paths.Count -gt 0) {
        $p = $paths[0]
        if ((Test-Path -LiteralPath $p) -and !(Get-Item -LiteralPath $p).PSIsContainer) { $p = Split-Path -LiteralPath $p -Parent }
        if (Test-Path -LiteralPath $p -PathType Container) {
            $selectedPath = (Get-Item -LiteralPath $p).FullName
            & $loadBackupFolder $selectedPath
        } else {
            $dropLabel.BackColor = [System.Drawing.Color]::FromArgb(252, 232, 232)
            $dropLabel.Text = "This folder is unavailable.`n`nDrop a folder from File Explorer, or choose Browse."
        }
    }
}

# Accept drops across the whole picker, so users do not have to target the
# relatively small instruction label precisely.
foreach ($dropTarget in @($dropLabel, $backupList, $form)) {
    $dropTarget.Add_DragEnter($dragEnterHandler)
    $dropTarget.Add_DragLeave($dragLeaveHandler)
    $dropTarget.Add_DragDrop($dragDropHandler)
}

$browseButton.Add_Click({
    $shell = New-Object -ComObject Shell.Application
    $folder = $shell.BrowseForFolder(0, $PickerDescription, 0, 17)
    if ($folder) {
        $selectedPath = $folder.Self.Path
        & $loadBackupFolder $selectedPath
    }
})

$continueButton.Add_Click({
    $selectedPath = [string]$form.Tag
    if ($form.Tag -and $null -ne $backupList.SelectedItem) {
        Set-Content -Path $ResultFile -Value $selectedPath -Encoding UTF8
        Set-Content -Path $VhdxResultFile -Value $backupList.SelectedItem.Path -Encoding UTF8
        $form.Close()
    }
})

$cancelButton.Add_Click({ $form.Close() })

[void][System.Windows.Forms.Application]::Run($form)
'@

    Set-Content -Path $pickerScript -Value $pickerCode -Encoding UTF8

    try {
        & powershell.exe -NoProfile -STA -ExecutionPolicy Bypass -File $pickerScript `
            -ResultFile $resultFile -VhdxResultFile $vhdxResultFile -InitialDir $InitialDirectory -PickerDescription $Description
    } catch {
        Write-Warning "Drag-and-drop picker could not be launched - falling back to the standard folder browser."
        Remove-Item $pickerScript -Force -ErrorAction SilentlyContinue
        $folderPath = Show-FolderBrowser -Description $Description -InitialDirectory $InitialDirectory
        if ($folderPath) {
            $vhdx = Get-ChildItem -LiteralPath $folderPath -File -Filter "*.vhdx" -ErrorAction SilentlyContinue | Select-Object -First 1
            if (!$vhdx) {
                foreach ($child in (Get-ChildItem -LiteralPath $folderPath -Directory -ErrorAction SilentlyContinue)) {
                    $vhdx = Get-ChildItem -LiteralPath $child.FullName -File -Filter "*.vhdx" -ErrorAction SilentlyContinue | Select-Object -First 1
                    if ($vhdx) { break }
                }
            }
            return [PSCustomObject]@{ FolderPath = $folderPath; VHDXPath = if ($vhdx) { $vhdx.FullName } else { "" } }
        }
        return $null
    }

    Remove-Item $pickerScript -Force -ErrorAction SilentlyContinue

    if ((Test-Path $resultFile) -and (Test-Path $vhdxResultFile)) {
        $folder = (Get-Content $resultFile -Raw -ErrorAction SilentlyContinue).Trim()
        $vhdx = (Get-Content $vhdxResultFile -Raw -ErrorAction SilentlyContinue).Trim()
        Remove-Item $resultFile, $vhdxResultFile -Force -ErrorAction SilentlyContinue
        if (![string]::IsNullOrWhiteSpace($folder) -and ![string]::IsNullOrWhiteSpace($vhdx)) {
            return [PSCustomObject]@{ FolderPath = $folder; VHDXPath = $vhdx }
        }
    }

    Remove-Item $resultFile, $vhdxResultFile -Force -ErrorAction SilentlyContinue
    return $null
}

function Show-FileBrowser {
    param(
        [string]$Title = "Select WSL Backup ZIP File",
        [string]$InitialDirectory = $BackupPath,
        [string]$Filter = "ZIP Files (*.zip)|*.zip|All Files (*.*)|*.*"
    )

    # Use a VBScript-hosted OpenFileDialog via a temp .vbs file.
    # This is the most reliable method for showing open-file dialogs in gsudo sessions,
    # where WinForms dialogs fail silently due to window station isolation.
    $vbsPath = [System.IO.Path]::GetTempFileName() + ".vbs"
    $resultPath = [System.IO.Path]::GetTempFileName()

    $vbsContent = @"
Dim dlg
Set dlg = CreateObject("UserAccounts.CommonDialog")
dlg.Filter = "$Filter"
dlg.FilterIndex = 1
dlg.InitialDir = "$InitialDirectory"
dlg.Flags = 0
If dlg.ShowOpen Then
    Open "$resultPath" For Output As #1
    Print #1, dlg.FileName
    Close #1
End If
"@

    try {
        Set-Content -Path $vbsPath -Value $vbsContent -Encoding ASCII
        Start-Process -FilePath "wscript.exe" -ArgumentList "`"$vbsPath`"" -Wait -WindowStyle Hidden | Out-Null

        if (Test-Path $resultPath) {
            $result = (Get-Content $resultPath -Raw).Trim()
            Remove-Item $resultPath -Force -ErrorAction SilentlyContinue
            Remove-Item $vbsPath -Force -ErrorAction SilentlyContinue
            if (![string]::IsNullOrWhiteSpace($result) -and (Test-Path $result)) {
                return $result
            }
        }
        Remove-Item $vbsPath -Force -ErrorAction SilentlyContinue
        Remove-Item $resultPath -Force -ErrorAction SilentlyContinue
    } catch {
        # VBS fallback failed; drop through to manual entry
    }

    # Last resort: ask the user to type the path
    Write-Warning "Automatic file browser unavailable in this session."
    $manualPath = Read-HostWithDefault -Prompt "Enter the full path to the ZIP file (or leave blank to cancel)"
    if (![string]::IsNullOrWhiteSpace($manualPath) -and (Test-Path $manualPath)) {
        return $manualPath
    }
    return $null
}

# ============================================================================
# BACKUP DISCOVERY
# ============================================================================

function Get-ExistingDistros {
    $distros = @()
    try {
        $wslList = wsl --list --quiet 2>$null
        if ($wslList) {
            $wslList | ForEach-Object {
                $name = $_ -replace "`0", '' -replace '\s+', ''
                if (![string]::IsNullOrWhiteSpace($name)) {
                    $distros += $name
                }
            }
        }
    } catch {
        # Ignore
    }
    return $distros
}

function Find-Backups {
    param([string]$path)

    Write-Info "Searching for WSL backups in: $path"

    $backups = @()

    if (!(Test-Path $path)) {
        Write-Warning "Backup directory not found: $path"
        return $backups
    }

    # Backups may be a VHDX directly inside the selected folder, or inside a
    # child folder. Do not require the conventional ext4.vhdx filename: WSL's
    # --import --vhd accepts a VHDX with any filename.
    $vhdxFiles = @()
    $vhdxFiles += Get-ChildItem -LiteralPath $path -File -Filter "*.vhdx" -ErrorAction SilentlyContinue
    $folders = Get-ChildItem -LiteralPath $path -Directory -ErrorAction SilentlyContinue
    foreach ($folder in $folders) {
        $vhdxFiles += Get-ChildItem -LiteralPath $folder.FullName -File -Filter "*.vhdx" -ErrorAction SilentlyContinue
    }

    foreach ($vhdxFile in $vhdxFiles) {
        $backupFolder = $vhdxFile.Directory
        $vhdxPath = $vhdxFile.FullName
        $metadataPath = Join-Path $backupFolder.FullName "backup_metadata.json"

        if (Test-Path -LiteralPath $vhdxPath) {
            $distroName = "Unknown"
            $backupDate = $vhdxFile.LastWriteTime.ToString("yyyy-MM-dd HH:mm:ss")

            if (Test-Path $metadataPath) {
                try {
                    $metadata = Get-Content $metadataPath -Raw -Encoding UTF8 | ConvertFrom-Json
                    if ($metadata.DistroName) { $distroName = $metadata.DistroName }
                    if ($metadata.BackupDate) { $backupDate = $metadata.BackupDate }
                } catch {
                    # Silently fall back to defaults below
                }
            }

            if ($distroName -eq "Unknown" -and $backupFolder.Name -match '^(.+?)_\d{4}-\d{2}-\d{2}') {
                $distroName = $matches[1]
            }
            if ($distroName -eq "Unknown") {
                $distroName = if ($backupFolder.FullName -eq (Get-Item -LiteralPath $path).FullName) { $vhdxFile.BaseName } else { $backupFolder.Name }
            }

            $vhdxSize = 0
            try { $vhdxSize = $vhdxFile.Length / 1GB } catch { $vhdxSize = 0 }

            $backups += [PSCustomObject]@{
                FolderName  = $backupFolder.Name
                FolderPath  = $backupFolder.FullName
                VHDXPath    = $vhdxPath
                SizeGB      = [math]::Round($vhdxSize, 2)
                BackupDate  = $backupDate
                OriginalName = $distroName
                HasConfig   = (Test-Path (Join-Path $backupFolder.FullName ".wslconfig"))
                HasWSLConf  = (Test-Path (Join-Path $backupFolder.FullName "wsl.conf"))
                IsCompressed = $false
            }
        }
    }

    # Also look for ZIP files
    $zipFiles = Get-ChildItem -Path $path -Filter "*.zip" -ErrorAction SilentlyContinue
    foreach ($zip in $zipFiles) {
        $distroName = if ($zip.BaseName -match '^(.+?)_\d{4}-\d{2}-\d{2}') { $matches[1] } else { $zip.BaseName }

        $backups += [PSCustomObject]@{
            FolderName  = $zip.BaseName
            FolderPath  = $zip.FullName
            VHDXPath    = "(Compressed)"
            SizeGB      = [math]::Round($zip.Length / 1GB, 2)
            BackupDate  = $zip.CreationTime.ToString("yyyy-MM-dd HH:mm:ss")
            OriginalName = $distroName
            IsCompressed = $true
            HasConfig   = $false
            HasWSLConf  = $false
        }
    }

    # Newest first, so the default (Enter) selection is the most recent backup
    $backups = $backups | Sort-Object -Property @{
        Expression = { try { [datetime]$_.BackupDate } catch { [datetime]::MinValue } }
        Descending = $true
    }

    Write-Success "Found $($backups.Count) backup(s)"
    return $backups
}

# ============================================================================
# BACKUP SELECTION (single combined list + browse + validation loop)
# ============================================================================

function Select-Backup {
    param($backups)

    Write-Header "SELECT BACKUP TO RESTORE"

    if ($backups.Count -eq 0) {
        Write-Warning "No backups found in the default location."
    } else {
        for ($i = 0; $i -lt $backups.Count; $i++) {
            $backup = $backups[$i]

            Write-Host ""
            Write-Host "[$i] " -ForegroundColor Yellow -NoNewline
            Write-Host $backup.OriginalName -ForegroundColor White -NoNewline
            if ($i -eq 0) { Write-Host " (most recent)" -ForegroundColor DarkGray -NoNewline }
            if ($backup.IsCompressed) { Write-Host " [COMPRESSED]" -ForegroundColor Magenta } else { Write-Host "" }

            Write-Host "    Backup Date: $($backup.BackupDate)" -ForegroundColor Gray
            Write-Host "    Size: $($backup.SizeGB) GB" -ForegroundColor Gray
            Write-Host "    Location: $($backup.FolderPath)" -ForegroundColor DarkGray

            if ($backup.HasConfig -or $backup.HasWSLConf) {
                $extras = @()
                if ($backup.HasConfig) { $extras += ".wslconfig" }
                if ($backup.HasWSLConf) { $extras += "wsl.conf" }
                Write-Host "    Includes: $($extras -join ', ')" -ForegroundColor Cyan
            }
        }
        Write-Host ""
    }

    Write-Host "[B] Browse for backup folder" -ForegroundColor Yellow
    Write-Host "[Z] Browse for backup ZIP file" -ForegroundColor Yellow
    Write-Host "[Q] Quit" -ForegroundColor Yellow

    while ($true) {
        Write-Host ""
        $promptText = if ($backups.Count -gt 0) { "Select backup to restore (Enter = 0)" } else { "Select an option" }
        $selection = (Read-Host $promptText).Trim()

        if ([string]::IsNullOrWhiteSpace($selection) -and $backups.Count -gt 0) { $selection = "0" }

        if ($selection -match '^(?i)q$') { return $null }

        if ($selection -match '^(?i)b$') {
            Write-Info "Opening folder picker (drag & drop a folder, or click Browse)..."
            $folderSelection = Show-FolderDropPicker -Description "Select WSL Backup Folder" -InitialDirectory $BackupPath

            if ($null -eq $folderSelection -or [string]::IsNullOrWhiteSpace($folderSelection.FolderPath)) {
                Write-Warning "No folder selected."
                continue
            }
            $folderPath = $folderSelection.FolderPath

            $vhdxPath = $folderSelection.VHDXPath
            if (!$vhdxPath) {
                $vhdxFile = Get-ChildItem -LiteralPath $folderPath -File -Filter "*.vhdx" -ErrorAction SilentlyContinue | Select-Object -First 1
                if (!$vhdxFile) {
                    $vhdxFile = Get-ChildItem -LiteralPath $folderPath -Directory -ErrorAction SilentlyContinue | ForEach-Object {
                        Get-ChildItem -LiteralPath $_.FullName -File -Filter "*.vhdx" -ErrorAction SilentlyContinue
                    } | Select-Object -First 1
                }
                if ($vhdxFile) { $vhdxPath = $vhdxFile.FullName }
            }
            if (!$vhdxPath) {
                Write-Error-Custom "No .vhdx file found in the selected folder: $folderPath"
                continue
            }

            $folderName = Split-Path $folderPath -Leaf
            $distroName = if ($folderName -match '^(.+?)_\d{4}-\d{2}-\d{2}') { $matches[1] } else { $folderName }
            $vhdxSize = (Get-Item $vhdxPath).Length / 1GB

            return [PSCustomObject]@{
                FolderPath  = $folderPath
                VHDXPath    = $vhdxPath
                OriginalName = $distroName
                SizeGB      = [math]::Round($vhdxSize, 2)
                IsCompressed = $false
                HasConfig   = (Test-Path (Join-Path $folderPath ".wslconfig"))
                HasWSLConf  = (Test-Path (Join-Path $folderPath "wsl.conf"))
            }
        }

        if ($selection -match '^(?i)z$') {
            Write-Info "Opening file browser..."
            $zipPath = Show-FileBrowser -Title "Select WSL Backup ZIP File" -InitialDirectory $BackupPath

            if ($null -eq $zipPath -or $zipPath -isnot [string] -or [string]::IsNullOrWhiteSpace($zipPath)) {
                Write-Warning "No file selected."
                continue
            }

            if (!(Test-Path $zipPath)) {
                Write-Error-Custom "The selected file does not exist or could not be accessed: $zipPath"
                continue
            }

            $zipBaseName = [System.IO.Path]::GetFileNameWithoutExtension($zipPath)
            $distroName = if ($zipBaseName -match '^(.+?)_\d{4}-\d{2}-\d{2}') { $matches[1] } else { $zipBaseName }
            $zipFile = Get-Item $zipPath

            return [PSCustomObject]@{
                FolderPath  = $zipPath
                OriginalName = $distroName
                SizeGB      = [math]::Round($zipFile.Length / 1GB, 2)
                IsCompressed = $true
                HasConfig   = $false
                HasWSLConf  = $false
            }
        }

        $index = 0
        if ([int]::TryParse($selection, [ref]$index)) {
            if ($index -ge 0 -and $index -lt $backups.Count) { return $backups[$index] }
            Write-Warning "Please enter a number between 0 and $($backups.Count - 1)"
        } else {
            Write-Warning "Invalid selection. Enter a number, B for folder, Z for ZIP, or Q to quit."
        }
    }
}

# ============================================================================
# DEFAULT USER HANDLING
# ============================================================================

function Get-DefaultUsername {
    param($backup)

    $metadataPath = if ($backup.IsCompressed) { $null } else { Join-Path $backup.FolderPath "backup_metadata.json" }

    if ($metadataPath -and (Test-Path $metadataPath)) {
        try {
            $metadata = Get-Content $metadataPath -Raw -Encoding UTF8 | ConvertFrom-Json
            if ($metadata.DefaultUser) { return $metadata.DefaultUser }
        } catch {
            # Silently fall through to default below
        }
    }
    return $env:USERNAME
}

function Set-WSLDefaultUser {
    param([string]$distroName, [string]$username)

    Write-Host ""
    Write-Host "Setting default user to '$username'..." -ForegroundColor Cyan

    try {
        $uid = wsl -d $distroName -e bash -c "id -u $username" 2>$null

        if ([string]::IsNullOrWhiteSpace($uid) -or $LASTEXITCODE -ne 0) {
            Write-Warning "User '$username' not found in distribution. Will default to root."
            Write-Info "You can create the user later and set it as default manually."
            return $false
        }
    } catch {
        Write-Warning "Could not verify user '$username' exists: $_"
        return $false
    }

    # Preferred: the officially supported 'wsl --manage' command (current WSL
    # versions). Falls back to editing /etc/wsl.conf directly (also officially
    # documented) if that flag isn't available. Neither approach touches Windows
    # registry internals.
    $null = wsl --manage $distroName --set-default-user $username 2>&1
    if ($LASTEXITCODE -eq 0) {
        Write-Success "Default user set to '$username'"
        return $true
    }

    Write-Info "'wsl --manage --set-default-user' isn't available on this WSL version - falling back to /etc/wsl.conf"

    $escapedUser = $username -replace "'", "'\\''"
    $mergeScript = @"
set -e
touch /etc/wsl.conf
if grep -q '^\[user\]' /etc/wsl.conf; then
    awk -v user='$escapedUser' '
        BEGIN{insection=0; done=0}
        /^\[user\]/{print; insection=1; next}
        /^\[/{ if(insection && !done){print "default=" user; done=1}; insection=0; print; next }
        insection && /^default=/{print "default=" user; done=1; next}
        {print}
        END{ if(insection && !done) print "default=" user }
    ' /etc/wsl.conf > /etc/wsl.conf.tmp
    mv /etc/wsl.conf.tmp /etc/wsl.conf
else
    printf '\n[user]\ndefault=%s\n' '$escapedUser' >> /etc/wsl.conf
fi
"@

    $result = wsl -d $distroName -u root -e bash -c $mergeScript 2>&1
    if ($LASTEXITCODE -eq 0) {
        Write-Success "Default user set to '$username' via /etc/wsl.conf"
        Write-Info "Run 'wsl --terminate $distroName' and relaunch it for the change to take effect"
        return $true
    }

    Write-Warning "Failed to set default user: $result"
    return $false
}

# ============================================================================
# RESTORE
# ============================================================================

function Restore-WSLBackup {
    param($backup, $newDistroName, $installLocation, $defaultUsername)

    Write-Header "RESTORING WSL BACKUP"
    Start-StepCounter -total 8

    $tempExtractPath = $null

    try {
        # Step 1: verify / extract
        if ($backup.IsCompressed) {
            Write-NextStep "Extracting compressed backup..."
            $extractPath = Join-Path $env:TEMP "WSL_Restore_$(Get-Date -Format 'yyyyMMddHHmmss')"
            Expand-Archive -Path $backup.FolderPath -DestinationPath $extractPath -Force

            $vhdxFile = Get-ChildItem -Path $extractPath -Filter "ext4.vhdx" -Recurse | Select-Object -First 1
            if (!$vhdxFile) {
                Write-Error-Custom "No VHDX file found in compressed backup!"
                return $false
            }
            $vhdxPath = $vhdxFile.FullName
            $tempExtractPath = $extractPath
            Write-Success "Backup extracted"
        } else {
            Write-NextStep "Verifying backup..."
            $vhdxPath = $backup.VHDXPath
            if (!(Test-Path $vhdxPath)) {
                Write-Error-Custom "VHDX file not found: $vhdxPath"
                return $false
            }
            Write-Success "Backup verified"
        }

        # Step 2: resolve any distro name collision (loops until resolved)
        Write-NextStep "Checking for existing distribution..."
        while ($true) {
            $existingDistros = Get-ExistingDistros
            if ($existingDistros -notcontains $newDistroName) {
                Write-Success "Distribution name '$newDistroName' is available"
                break
            }

            Write-Warning "Distribution '$newDistroName' already exists!"
            Write-Host ""
            Write-Host "  [1] Unregister existing and replace" -ForegroundColor White
            Write-Host "  [2] Choose a different name" -ForegroundColor White
            Write-Host "  [3] Cancel restore" -ForegroundColor White
            Write-Host ""
            $choice = Read-Host "Select option"

            if ($choice -eq '1') {
                Write-Warning "Unregistering existing distribution '$newDistroName'..."
                wsl --unregister $newDistroName | Out-Null
                Write-Success "Existing distribution removed"
            } elseif ($choice -eq '2') {
                $newDistroName = Read-HostWithDefault -Prompt "Enter a new distribution name" `
                    -Validate { param($n) Test-ValidDistroName $n } `
                    -ValidationMessage 'Name cannot be empty or contain \ / : * ? " < > |'
            } else {
                Write-Host "Restore cancelled." -ForegroundColor Yellow
                return $false
            }
        }

        # Step 3: disk space check
        Write-NextStep "Checking available disk space..."
        try {
            $qualifier = Split-Path -Path $installLocation -Qualifier
            $drive = [System.IO.DriveInfo]::new($qualifier)
            $freeGB = [math]::Round($drive.AvailableFreeSpace / 1GB, 2)
            $neededGB = if ($backup.IsCompressed) { [math]::Round($backup.SizeGB * 3, 2) } else { $backup.SizeGB }

            if ($freeGB -lt $neededGB) {
                Write-Warning "Low disk space on $qualifier - $freeGB GB free, approximately $neededGB GB needed"
                if (!(Confirm-Action -Prompt "Continue anyway?" -DefaultYes $false)) {
                    Write-Host "Restore cancelled." -ForegroundColor Yellow
                    return $false
                }
            } else {
                Write-Success "Sufficient disk space ($freeGB GB free on $qualifier)"
            }
        } catch {
            Write-Info "Could not determine free disk space - continuing"
        }

        # Step 4: install location
        Write-NextStep "Preparing install location..."
        if (!(Test-Path $installLocation)) {
            New-Item -ItemType Directory -Path $installLocation -Force | Out-Null
            Write-Success "Install location created: $installLocation"
        } else {
            $existingItems = Get-ChildItem -Path $installLocation -Force -ErrorAction SilentlyContinue
            if ($existingItems) {
                Write-Warning "Install location already contains files: $installLocation"
                if (!(Confirm-Action -Prompt "Continue using this location anyway?" -DefaultYes $false)) {
                    Write-Host "Restore cancelled." -ForegroundColor Yellow
                    return $false
                }
            } else {
                # wsl --import has a known quirk where importing into an already-existing
                # (even empty) folder can spuriously report failure with the misleading
                # message "The operation completed successfully." Removing and recreating
                # the empty folder avoids triggering it.
                Remove-Item -Path $installLocation -Force -ErrorAction SilentlyContinue
                New-Item -ItemType Directory -Path $installLocation -Force | Out-Null
                Write-Success "Using fresh empty location: $installLocation"
            }
        }

        # Step 5: shutdown WSL
        Write-NextStep "Shutting down WSL..."
        wsl --shutdown
        Start-Sleep -Seconds 2
        Write-Success "WSL shutdown complete"

        # Step 6: import
        Write-NextStep "Importing distribution (this can take several minutes for large backups)..."
        Write-Info "Running: wsl --import $newDistroName $installLocation $vhdxPath --vhd"
        Write-Host ""

        # Deliberately NOT using Start-Process with redirected stdio here. wsl.exe
        # is known to report an unreliable/garbage exit code (sometimes paired with
        # the misleading text "The operation completed successfully.") when its
        # console is redirected instead of interactive. Calling it directly lets it
        # inherit the real console, so it prints its own native progress and
        # $LASTEXITCODE reflects what actually happened. As a bonus, passing the
        # path variables directly (rather than via -ArgumentList) means PowerShell
        # handles arguments containing spaces correctly with no manual quoting.
        & wsl.exe --import $newDistroName $installLocation $vhdxPath --vhd
        $importExitCode = $LASTEXITCODE

        if ($importExitCode -ne 0) {
            # Even without redirection, wsl.exe has occasionally been reported to
            # return a non-zero code for an import that actually succeeded.
            # Double-check before giving up.
            Start-Sleep -Seconds 1
            $postImportDistros = Get-ExistingDistros
            if ($postImportDistros -contains $newDistroName) {
                Write-Warning "wsl.exe returned a non-zero exit code, but '$newDistroName' now appears in 'wsl --list' - treating as a successful import."
            } else {
                Write-Error-Custom "Failed to import distribution!"
                Write-Host "`nExit code: $importExitCode" -ForegroundColor Red
                Write-Host "`nPossible causes:" -ForegroundColor Yellow
                Write-Host "  - VHDX file is corrupted" -ForegroundColor Gray
                Write-Host "  - Install location path is invalid or too long" -ForegroundColor Gray
                Write-Host "  - Insufficient disk space" -ForegroundColor Gray
                Write-Host "  - VHDX is still locked by another process" -ForegroundColor Gray
                Write-Host "  - WSL is not properly shut down" -ForegroundColor Gray
                return $false
            }
        }
        Write-Success "Distribution imported successfully"

        # Step 7: config files
        Write-NextStep "Restoring configuration files..."
        $configRestored = $false
        $configFolder = if ($backup.IsCompressed) { $tempExtractPath } else { $backup.FolderPath }

        $wslConfigBackup = Join-Path $configFolder ".wslconfig"
        if (Test-Path $wslConfigBackup) {
            if (Confirm-Action -Prompt "Restore .wslconfig?" -DefaultYes $true) {
                Copy-Item $wslConfigBackup -Destination "$env:USERPROFILE\.wslconfig" -Force
                Write-Info ".wslconfig restored"
                $configRestored = $true
            }
        }

        $wslConfBackup = Join-Path $configFolder "wsl.conf"
        if (Test-Path $wslConfBackup) {
            if (Confirm-Action -Prompt "Restore wsl.conf to /etc/wsl.conf?" -DefaultYes $true) {
                wsl -d $newDistroName -e bash -c "exit" 2>$null | Out-Null

                $mountPath = "\\wsl`$\$newDistroName\etc"
                $waited = 0
                while (!(Test-Path $mountPath) -and $waited -lt 10) {
                    Start-Sleep -Seconds 1
                    $waited++
                }

                try {
                    Copy-Item $wslConfBackup -Destination (Join-Path $mountPath "wsl.conf") -Force -ErrorAction Stop
                    Write-Info "wsl.conf restored"
                    $configRestored = $true
                } catch {
                    Write-Warning "Could not restore wsl.conf automatically. Manual restoration required."
                }
            }
        }

        if (!$configRestored) { Write-Info "No configuration files restored" }

        # Step 8: default user
        # Runs after config restore so it isn't clobbered by a wsl.conf restored
        # from the backup above.
        Write-NextStep "Configuring default user..."
        if (![string]::IsNullOrWhiteSpace($defaultUsername)) {
            $userSet = Set-WSLDefaultUser -distroName $newDistroName -username $defaultUsername
            if (!$userSet) { Write-Info "Distribution will start as root user" }
        } else {
            Write-Info "No default user specified - will start as root"
        }

        return $true

    } catch {
        Write-Error-Custom "Restore failed: $_"
        Write-Host $_.ScriptStackTrace -ForegroundColor Red
        return $false
    } finally {
        if ($tempExtractPath -and (Test-Path $tempExtractPath)) {
            try {
                Remove-Item -Path $tempExtractPath -Recurse -Force -ErrorAction SilentlyContinue
            } catch {
                # Silently ignore cleanup errors
            }
        }
    }
}

# ============================================================================
# MAIN SCRIPT EXECUTION
# ============================================================================

try {
    if ($PickerOnly) {
        $chosenBackup = Show-FolderDropPicker -Description "Choose the folder containing your WSL backups" -InitialDirectory $env:USERPROFILE
        # If the custom window could not return a selection (for example, a
        # blocked WinForms host), fall back to the Windows folder dialog so
        # startup never drops straight into an empty console flow.
        if (!$chosenBackup) {
            $fallbackFolder = Show-FolderBrowser -Description "Choose the folder containing your WSL backups"
            if ($fallbackFolder) {
                $fallbackFiles = @()
                $fallbackFiles += Get-ChildItem -LiteralPath $fallbackFolder -File -Filter "*.vhdx" -ErrorAction SilentlyContinue
                foreach ($child in (Get-ChildItem -LiteralPath $fallbackFolder -Directory -ErrorAction SilentlyContinue)) {
                    $fallbackFiles += Get-ChildItem -LiteralPath $child.FullName -File -Filter "*.vhdx" -ErrorAction SilentlyContinue
                }
                if ($fallbackFiles.Count -eq 1) {
                    $chosenBackup = [PSCustomObject]@{ FolderPath = $fallbackFolder; VHDXPath = $fallbackFiles[0].FullName }
                } elseif ($fallbackFiles.Count -gt 1) {
                    Write-Host "The selected folder contains multiple VHDX files. Reopen the restore launcher to choose one in the backup picker." -ForegroundColor Yellow
                    Pause-Script
                } else {
                    Write-Host "No .vhdx files were found in that folder or its immediate subfolders." -ForegroundColor Yellow
                    Pause-Script
                }
            }
        }
        if ($chosenBackup) {
            # Pass paths through a request file. gsudo parses command-line
            # switches itself, so forwarding -BackupPath and a spaced path
            # directly can leave the elevated script without its value.
            $runnerPath = [System.IO.Path]::GetTempFileName() + ".ps1"
            $request = @{
                ScriptPath = $PSCommandPath
                BackupPath = $chosenBackup.FolderPath
                VhdxPath = $chosenBackup.VHDXPath
            } | ConvertTo-Json -Compress
            $requestBase64 = [Convert]::ToBase64String([Text.Encoding]::Unicode.GetBytes($request))
            $runnerCode = @"
`$requestJson = [Text.Encoding]::Unicode.GetString([Convert]::FromBase64String('$requestBase64'))
`$request = `$requestJson | ConvertFrom-Json
& `$request.ScriptPath -BackupPath `$request.BackupPath -SelectedVhdxPath `$request.VhdxPath
"@
            Set-Content -LiteralPath $runnerPath -Value $runnerCode -Encoding UTF8
            try {
                & gsudo powershell.exe -NoProfile -ExecutionPolicy Bypass -File $runnerPath
                $restoreExitCode = $LASTEXITCODE
            } finally {
                Remove-Item -LiteralPath $runnerPath -Force -ErrorAction SilentlyContinue
            }
            exit $restoreExitCode
        }
        exit 0
    }

    $isAdmin = ([Security.Principal.WindowsPrincipal][Security.Principal.WindowsIdentity]::GetCurrent()).IsInRole([Security.Principal.WindowsBuiltInRole] "Administrator")

    if (-NOT $isAdmin) {
        Write-Host ""
        Write-Host "=============================================================" -ForegroundColor Red
        Write-Host "  ERROR: This script must be run as Administrator!" -ForegroundColor Red
        Write-Host "=============================================================" -ForegroundColor Red
        Write-Host "`nRight-click PowerShell and select 'Run as Administrator'" -ForegroundColor Yellow
        Pause-Script
        exit 1
    }

    Write-Header "WSL RESTORE - INTERACTIVE MODE"

    if ([string]::IsNullOrWhiteSpace($BackupPath)) {
        Write-Host "`nNo backup location specified." -ForegroundColor Cyan
        Write-Host "Drag & drop your WSL backups folder onto the window that opens, or click Browse." -ForegroundColor Gray
        $folderSelection = Show-FolderDropPicker -Description "Select WSL Backups Folder" -InitialDirectory $env:USERPROFILE

        if ($null -eq $folderSelection -or [string]::IsNullOrWhiteSpace($folderSelection.FolderPath)) {
            $fallbackFolder = Show-FolderBrowser -Description "Select the folder containing your WSL backups"
            if ($fallbackFolder) {
                $fallbackFiles = @()
                $fallbackFiles += Get-ChildItem -LiteralPath $fallbackFolder -File -Filter "*.vhdx" -ErrorAction SilentlyContinue
                foreach ($child in (Get-ChildItem -LiteralPath $fallbackFolder -Directory -ErrorAction SilentlyContinue)) {
                    $fallbackFiles += Get-ChildItem -LiteralPath $child.FullName -File -Filter "*.vhdx" -ErrorAction SilentlyContinue
                }
                if ($fallbackFiles.Count -gt 0) {
                    $folderSelection = [PSCustomObject]@{ FolderPath = $fallbackFolder; VHDXPath = if ($fallbackFiles.Count -eq 1) { $fallbackFiles[0].FullName } else { "" } }
                }
            }
            if ($null -eq $folderSelection -or [string]::IsNullOrWhiteSpace($folderSelection.FolderPath)) {
                Write-Warning "No folder selected. Restore cancelled."
                exit 0
            }
        }

        $BackupPath = $folderSelection.FolderPath
        $SelectedVhdxPath = $folderSelection.VHDXPath
        Write-Success "Backup location set to: $BackupPath"
    }

    if (-not $DefaultInstallRoot) {
        $driveQualifier = Split-Path -Path $BackupPath -Qualifier -ErrorAction SilentlyContinue
        if (-not $driveQualifier) { $driveQualifier = "C:" }
        $DefaultInstallRoot = Join-Path $driveQualifier "WSL"
    }

    $backups = Find-Backups -path $BackupPath
    $selectedBackup = if ($SelectedVhdxPath) {
        $backups | Where-Object { $_.VHDXPath -eq $SelectedVhdxPath } | Select-Object -First 1
    } else {
        Select-Backup -backups $backups
    }

    if ($null -eq $selectedBackup) {
        Write-Host "`nRestore cancelled." -ForegroundColor Yellow
        Pause-Script
        exit 0
    }

    Write-Host ""
    Write-Host "Selected backup:" -ForegroundColor Cyan
    Write-Host "  Name: $($selectedBackup.OriginalName)" -ForegroundColor White
    Write-Host "  Size: $($selectedBackup.SizeGB) GB" -ForegroundColor White
    Write-Host "  Location: $($selectedBackup.FolderPath)" -ForegroundColor White

    Write-Host ""
    $newDistroName = Read-HostWithDefault -Prompt "Enter name for restored distribution" `
        -Default $selectedBackup.OriginalName `
        -Validate { param($n) Test-ValidDistroName $n } `
        -ValidationMessage 'Name cannot be empty or contain \ / : * ? " < > |'

    Write-Host ""
    $defaultLocation = Join-Path $DefaultInstallRoot $newDistroName
    $installLocation = Read-HostWithDefault -Prompt "Enter install location" -Default $defaultLocation

    Write-Host ""
    $suggestedUsername = Get-DefaultUsername -backup $selectedBackup
    Write-Host "(This is the user you'll be logged in as when starting the distro)" -ForegroundColor Gray
    $defaultUsername = Read-HostWithDefault -Prompt "Enter default username" -Default $suggestedUsername

    Write-Header "CONFIRM RESTORE SETTINGS"
    $compressedTag = if ($selectedBackup.IsCompressed) { " [COMPRESSED]" } else { "" }
    Write-Host "  Backup:            $($selectedBackup.OriginalName)$compressedTag" -ForegroundColor White
    Write-Host "  Backup Location:   $($selectedBackup.FolderPath)" -ForegroundColor White
    Write-Host "  New Distro Name:   $newDistroName" -ForegroundColor White
    Write-Host "  Install Location:  $installLocation" -ForegroundColor White
    Write-Host "  Default User:      $defaultUsername" -ForegroundColor White
    Write-Host ""

    if (!(Confirm-Action -Prompt "Proceed with restore?" -DefaultYes $true)) {
        Write-Host "`nRestore cancelled." -ForegroundColor Yellow
        Pause-Script
        exit 0
    }

    $success = Restore-WSLBackup -backup $selectedBackup -newDistroName $newDistroName -installLocation $installLocation -defaultUsername $defaultUsername

    if ($success) {
        Write-Host ""
        Write-Host "=============================================================" -ForegroundColor Green
        Write-Host "  RESTORE COMPLETE!" -ForegroundColor Green
        Write-Host "=============================================================" -ForegroundColor Green

        Write-Host "`nDistribution Name: $newDistroName" -ForegroundColor White
        Write-Host "Install Location: $installLocation" -ForegroundColor White

        Write-Host "`nTo start your restored distribution:" -ForegroundColor Cyan
        Write-Host "  wsl -d $newDistroName" -ForegroundColor White

        Write-Host "`nTo set as default:" -ForegroundColor Cyan
        Write-Host "  wsl --set-default $newDistroName" -ForegroundColor White

        Write-Host ""
        if (Confirm-Action -Prompt "Start the distribution now?" -DefaultYes $true) {
            Write-Host "`nStarting $newDistroName..." -ForegroundColor Yellow
            wsl -d $newDistroName
        }
    } else {
        Write-Host ""
        Write-Host "=============================================================" -ForegroundColor Red
        Write-Host "  RESTORE FAILED!" -ForegroundColor Red
        Write-Host "=============================================================" -ForegroundColor Red
        Write-Host "`nThe restore operation did not complete successfully." -ForegroundColor Yellow
        Write-Host "Please check the error messages above for details." -ForegroundColor Yellow
    }

} catch {
    Write-Host ""
    Write-Host "=============================================================" -ForegroundColor Red
    Write-Host "  UNEXPECTED ERROR OCCURRED!" -ForegroundColor Red
    Write-Host "=============================================================" -ForegroundColor Red
    Write-Host "`nError details: $_" -ForegroundColor Red
    Write-Host $_.ScriptStackTrace -ForegroundColor Red
} finally {
    # The non-elevated picker launcher should close after the elevated restore
    # process finishes. Only the interactive restore console needs a final pause.
    if (-not $PickerOnly) { Pause-Script }
}
