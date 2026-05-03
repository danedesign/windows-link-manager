# Rebuild Plan

Rebuild support is planned but intentionally disabled in the first version.

## Goals

- Load a `windows-link-manager.links.v1` JSON file.
- Preview every link that would be created.
- Show conflicts before changing disk state.
- Recreate supported links only after explicit confirmation.

## Safety Rules

- Never overwrite an existing file or directory.
- Never delete existing data as part of rebuild.
- Do not follow a source reparse point while creating a replacement.
- Require an elevated process or Developer Mode when Windows requires it for symlink creation.
- Create parent directories only when the user explicitly enables that option.
- Write a rebuild report with created, skipped, failed, and unsupported entries.

## Supported Mapping

- `Junction/MountPoint`: create a directory junction when the target is a local path.
- `Directory Symlink`: create a directory symbolic link.
- `File Symlink`: create a file symbolic link.
- `ReparsePoint` with unknown tag: preview only, skip by default.

## Future UI

The disabled `Rebuild from JSON` button should become:

1. Choose JSON.
2. Validate schema.
3. Preview plan.
4. Confirm.
5. Execute.
6. Export rebuild report.

