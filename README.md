# Windows Link Manager

Windows Link Manager is a standalone Windows tool for scanning, viewing, and exporting NTFS Junction, Symlink, and other ReparsePoint entries.

It does not use a cache. Each scan reads the current file-system metadata below the selected drive or folder.

## Current Features

- Scan a drive or folder for NTFS reparse points.
- Detect directory junctions / mount points, directory symlinks, file symlinks, and unknown reparse tags.
- Show entry path, target path, resolved target path, type, tag, and status.
- Show whether the target currently exists.
- Open the link entry in Explorer.
- Open the resolved target in Explorer.
- Create a single directory Junction from the UI.
- Export scan results to JSON.
- Keep a JSON shape that can later be used for rebuilding links.

## Run

Double-click:

```cmd
Start-WindowsLinkManager.cmd
```

Or run directly:

```powershell
powershell.exe -NoProfile -ExecutionPolicy Bypass -File .\src\WindowsLinkManager.ps1
```

## Command-Line Export

```powershell
powershell.exe -NoProfile -ExecutionPolicy Bypass -File .\src\WindowsLinkManager.ps1 -NoGui -ScanRoot D:\ -ExportPath .\exports\links.json
```

## Create Junction

Use `Create Junction` in the toolbar.

The entry path must be a new folder path. The target path must be an existing folder. Windows Link Manager does not overwrite existing files or folders when creating a junction.

## JSON Schema

The exported JSON uses this schema id:

```text
windows-link-manager.links.v1
```

The important fields are:

- `entryPath`: path of the link itself.
- `targetPath`: target path shown by the link metadata.
- `resolvedTargetPath`: absolute target path used for status checks and Explorer opening.
- `type`: link category, such as `Junction/MountPoint` or `Directory Symlink`.
- `tag`: raw NTFS reparse tag in hex.
- `status`: `OK`, `Missing`, `Inaccessible`, `Unknown`, or `Unreadable`.
- `substituteName` and `printName`: raw names parsed from the reparse data where available.

More detail is in [docs/json-format.md](docs/json-format.md).

## Rebuild Support

Rebuilding links from JSON is intentionally not enabled yet. The UI includes a disabled placeholder so the workflow is visible, and the export format already keeps the fields needed by a future rebuild implementation.

The intended rebuild workflow is documented in [docs/rebuild-plan.md](docs/rebuild-plan.md).
