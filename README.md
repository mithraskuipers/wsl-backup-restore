# WSL Backup Restore

Interactive PowerShell scripts to back up and restore WSL distributions on Windows. Both scripts walk you through every choice with prompts and folder pickers, so there is nothing to configure by hand.

## Features

- Backup
  - Interactive folder picker for the backup destination
  - Discovers WSL distributions from the registry, and also scans disk for any unregistered `ext4.vhdx` files
  - Shuts down WSL, copies the VHDX, and writes a restore info file
- Restore
  - Drag and drop or browse for a backup folder or a compressed ZIP backup
  - Lists all backups found in a folder, newest first, with size and date
  - Handles name collisions with an existing distribution (replace or rename)
  - Checks free disk space before importing
  - Restores `.wslconfig` and `wsl.conf` if present in the backup
  - Lets you set the default login user for the restored distribution
  - Offers to start the distribution once the restore finishes

## Requirements

- Windows 10 or 11 with WSL2 installed
- PowerShell (built in to Windows)
- Administrator rights (both scripts self-elevate through `gsudo`)
- [gsudo](https://github.com/gerardog/gsudo) installed and on your PATH

## Usage

### Backup

Run `wsl-backup.bat`. It elevates itself through `gsudo` and launches `wsl-backup.ps1`.

1. Choose a folder to save the backup in, and optionally a subfolder name.
2. Pick which WSL distribution to back up from the list, or enter a VHDX path manually.
3. The script shuts down WSL, copies the VHDX to a timestamped folder, and writes a `RESTORE.txt` with the import command.

### Restore

Run `wsl-restore.bat`. It elevates itself through `gsudo` and launches `wsl-restore.ps1`.

1. Drag and drop your backups folder onto the picker window, or click Browse.
2. Pick a backup from the list, or browse directly for a backup folder or ZIP file.
3. Enter a name for the restored distribution, an install location, and a default username.
4. Confirm the settings, and the script imports the distribution, restores config files if found, and sets the default user.

You can also run the PowerShell scripts directly instead of through the `.bat` launchers, for example:

```powershell
.\wsl-restore.ps1 -BackupPath "D:\WSL_Backups" -DefaultInstallRoot "D:\WSL"
```

`wsl-restore.ps1` accepts two optional parameters:

- `BackupPath`: folder to search for backups. If omitted, the script opens a picker.
- `DefaultInstallRoot`: base folder suggested for new installs. If omitted, it defaults to a `WSL` folder on the same drive as the backup.

## Notes

- Both scripts must run as Administrator. The `.bat` launchers handle this for you through `gsudo`.
- The restore script tries a few different dialog methods for folder and file pickers, since standard WinForms dialogs can fail silently when running elevated through `gsudo`. It falls back to manual path entry if none of them work.
- Backups are plain VHDX files plus an optional metadata file, so you can also restore manually with `wsl --import` if you prefer not to use the script.

## License

MIT, see [LICENSE](LICENSE).
