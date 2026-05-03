# JSON Format

Windows Link Manager exports one JSON document per scan.

Schema id:

```text
windows-link-manager.links.v1
```

Top-level fields:

- `schema`: export schema id.
- `exportedAt`: UTC timestamp for the export.
- `sourceRoot`: drive or folder that was scanned.
- `tool`: tool name and version.
- `links`: reparse point records found during the scan.

Link fields:

- `entryPath`: the link path found on disk.
- `targetPath`: user-facing target path parsed from the reparse point.
- `resolvedTargetPath`: absolute target path used for status checks.
- `type`: one of `Junction/MountPoint`, `Directory Symlink`, `File Symlink`, or `ReparsePoint`.
- `tag`: raw NTFS reparse tag, such as `0xA0000003`.
- `tagName`: parsed tag name when known.
- `status`: `OK`, `Missing`, `Inaccessible`, `Unknown`, or `Unreadable`.
- `isDirectory`: whether the entry is a directory.
- `isRelative`: whether the symlink target is relative.
- `substituteName`: raw substitute name from the reparse point buffer.
- `printName`: raw print name from the reparse point buffer.
- `attributes`: Windows file attributes for the entry.
- `note`: parser or scan notes.

The rebuild workflow should preserve `entryPath`, `targetPath`, `type`, `tag`, and `isRelative`. The raw `substituteName` and `printName` are exported for diagnostics and migration review.

