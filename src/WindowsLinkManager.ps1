#requires -version 5.1
param(
    [string]$ScanRoot,
    [string]$ExportPath,
    [switch]$NoGui
)

Set-StrictMode -Version 2.0
$ErrorActionPreference = 'Stop'

$script:AppName = 'Windows Link Manager'
$script:AppVersion = '0.1.0'
$script:ExportSchema = 'windows-link-manager.links.v1'

Add-Type -AssemblyName System.Windows.Forms
Add-Type -AssemblyName System.Drawing

$nativeReaderType = [System.Management.Automation.PSTypeName]'WindowsLinkManager.Native.ReparsePointReader'
if (-not $nativeReaderType.Type) {
    Add-Type -Language CSharp -TypeDefinition @"
using System;
using System.ComponentModel;
using System.IO;
using System.Runtime.InteropServices;
using System.Text;
using Microsoft.Win32.SafeHandles;

namespace WindowsLinkManager.Native
{
    public sealed class ReparsePointInfo
    {
        public uint Tag { get; set; }
        public string TagHex { get; set; }
        public string TagName { get; set; }
        public ushort ReparseDataLength { get; set; }
        public string SubstituteName { get; set; }
        public string PrintName { get; set; }
        public bool IsRelative { get; set; }
        public uint Flags { get; set; }
    }

    public static class ReparsePointReader
    {
        private const uint FILE_SHARE_READ = 0x00000001u;
        private const uint FILE_SHARE_WRITE = 0x00000002u;
        private const uint FILE_SHARE_DELETE = 0x00000004u;
        private const uint OPEN_EXISTING = 3u;
        private const uint FILE_FLAG_OPEN_REPARSE_POINT = 0x00200000u;
        private const uint FILE_FLAG_BACKUP_SEMANTICS = 0x02000000u;
        private const uint FSCTL_GET_REPARSE_POINT = 0x000900A8u;
        private const int MAXIMUM_REPARSE_DATA_BUFFER_SIZE = 16 * 1024;

        private const uint IO_REPARSE_TAG_MOUNT_POINT = 0xA0000003u;
        private const uint IO_REPARSE_TAG_SYMLINK = 0xA000000Cu;
        private const uint IO_REPARSE_TAG_APPEXECLINK = 0x8000001Bu;

        [DllImport("kernel32.dll", CharSet = CharSet.Unicode, SetLastError = true)]
        private static extern SafeFileHandle CreateFile(
            string lpFileName,
            uint dwDesiredAccess,
            uint dwShareMode,
            IntPtr lpSecurityAttributes,
            uint dwCreationDisposition,
            uint dwFlagsAndAttributes,
            IntPtr hTemplateFile);

        [DllImport("kernel32.dll", SetLastError = true)]
        private static extern bool DeviceIoControl(
            SafeFileHandle hDevice,
            uint dwIoControlCode,
            IntPtr lpInBuffer,
            int nInBufferSize,
            byte[] lpOutBuffer,
            int nOutBufferSize,
            out int lpBytesReturned,
            IntPtr lpOverlapped);

        public static ReparsePointInfo Read(string path)
        {
            using (SafeFileHandle handle = CreateFile(
                path,
                0,
                FILE_SHARE_READ | FILE_SHARE_WRITE | FILE_SHARE_DELETE,
                IntPtr.Zero,
                OPEN_EXISTING,
                FILE_FLAG_OPEN_REPARSE_POINT | FILE_FLAG_BACKUP_SEMANTICS,
                IntPtr.Zero))
            {
                if (handle.IsInvalid)
                {
                    ThrowLastWin32("CreateFile failed for " + path);
                }

                byte[] buffer = new byte[MAXIMUM_REPARSE_DATA_BUFFER_SIZE];
                int bytesReturned;
                bool ok = DeviceIoControl(
                    handle,
                    FSCTL_GET_REPARSE_POINT,
                    IntPtr.Zero,
                    0,
                    buffer,
                    buffer.Length,
                    out bytesReturned,
                    IntPtr.Zero);

                if (!ok)
                {
                    ThrowLastWin32("FSCTL_GET_REPARSE_POINT failed for " + path);
                }

                uint tag = BitConverter.ToUInt32(buffer, 0);
                ushort dataLength = BitConverter.ToUInt16(buffer, 4);

                ReparsePointInfo info = new ReparsePointInfo();
                info.Tag = tag;
                info.TagHex = "0x" + tag.ToString("X8");
                info.TagName = GetTagName(tag);
                info.ReparseDataLength = dataLength;
                info.SubstituteName = "";
                info.PrintName = "";
                info.IsRelative = false;
                info.Flags = 0;

                if (tag == IO_REPARSE_TAG_SYMLINK)
                {
                    ushort substituteOffset = BitConverter.ToUInt16(buffer, 8);
                    ushort substituteLength = BitConverter.ToUInt16(buffer, 10);
                    ushort printOffset = BitConverter.ToUInt16(buffer, 12);
                    ushort printLength = BitConverter.ToUInt16(buffer, 14);
                    uint flags = BitConverter.ToUInt32(buffer, 16);
                    int pathBufferOffset = 20;

                    info.SubstituteName = ReadUnicode(buffer, pathBufferOffset + substituteOffset, substituteLength);
                    info.PrintName = ReadUnicode(buffer, pathBufferOffset + printOffset, printLength);
                    info.Flags = flags;
                    info.IsRelative = (flags & 1u) == 1u;
                }
                else if (tag == IO_REPARSE_TAG_MOUNT_POINT)
                {
                    ushort substituteOffset = BitConverter.ToUInt16(buffer, 8);
                    ushort substituteLength = BitConverter.ToUInt16(buffer, 10);
                    ushort printOffset = BitConverter.ToUInt16(buffer, 12);
                    ushort printLength = BitConverter.ToUInt16(buffer, 14);
                    int pathBufferOffset = 16;

                    info.SubstituteName = ReadUnicode(buffer, pathBufferOffset + substituteOffset, substituteLength);
                    info.PrintName = ReadUnicode(buffer, pathBufferOffset + printOffset, printLength);
                }

                return info;
            }
        }

        private static string ReadUnicode(byte[] buffer, int offset, int byteLength)
        {
            if (byteLength <= 0)
            {
                return "";
            }

            if (offset < 0 || offset + byteLength > buffer.Length)
            {
                return "";
            }

            return Encoding.Unicode.GetString(buffer, offset, byteLength);
        }

        private static string GetTagName(uint tag)
        {
            if (tag == IO_REPARSE_TAG_MOUNT_POINT)
            {
                return "MountPoint";
            }

            if (tag == IO_REPARSE_TAG_SYMLINK)
            {
                return "SymbolicLink";
            }

            if (tag == IO_REPARSE_TAG_APPEXECLINK)
            {
                return "AppExecLink";
            }

            return "Unknown";
        }

        private static void ThrowLastWin32(string message)
        {
            int error = Marshal.GetLastWin32Error();
            throw new IOException(message + " (" + error + ": " + new Win32Exception(error).Message + ")");
        }
    }
}
"@
}

function Normalize-ScanRoot {
    param([Parameter(Mandatory = $true)][string]$Root)

    $trimmed = $Root.Trim()
    if ([string]::IsNullOrWhiteSpace($trimmed)) {
        throw 'Scan root is empty.'
    }

    if ($trimmed -match '^[a-zA-Z]:$') {
        $trimmed = $trimmed + '\'
    }

    return [System.IO.Path]::GetFullPath($trimmed)
}

function ConvertFrom-NativeTargetPath {
    param([string]$Path)

    if ([string]::IsNullOrWhiteSpace($Path)) {
        return ''
    }

    $value = $Path
    if ($value.StartsWith('\??\UNC\', [System.StringComparison]::OrdinalIgnoreCase)) {
        return '\\' + $value.Substring(8)
    }

    if ($value.StartsWith('\??\', [System.StringComparison]::OrdinalIgnoreCase)) {
        return $value.Substring(4)
    }

    if ($value.StartsWith('\\?\UNC\', [System.StringComparison]::OrdinalIgnoreCase)) {
        return '\\' + $value.Substring(8)
    }

    if ($value.StartsWith('\\?\', [System.StringComparison]::OrdinalIgnoreCase)) {
        return $value.Substring(4)
    }

    return $value
}

function Resolve-LinkTargetPath {
    param(
        [Parameter(Mandatory = $true)][string]$EntryPath,
        [string]$DisplayTarget,
        [string]$SubstituteName,
        [bool]$IsRelative
    )

    $target = ConvertFrom-NativeTargetPath -Path $DisplayTarget
    if ([string]::IsNullOrWhiteSpace($target)) {
        $target = ConvertFrom-NativeTargetPath -Path $SubstituteName
    }

    if ([string]::IsNullOrWhiteSpace($target)) {
        return ''
    }

    if ($IsRelative) {
        $basePath = Split-Path -LiteralPath $EntryPath -Parent
        try {
            return [System.IO.Path]::GetFullPath([System.IO.Path]::Combine($basePath, $target))
        }
        catch {
            return $target
        }
    }

    return $target
}

function Get-TargetStatus {
    param([string]$Path)

    if ([string]::IsNullOrWhiteSpace($Path)) {
        return 'Unknown'
    }

    try {
        if (Test-Path -LiteralPath $Path -ErrorAction Stop) {
            return 'OK'
        }

        return 'Missing'
    }
    catch [System.UnauthorizedAccessException] {
        return 'Inaccessible'
    }
    catch {
        return 'Unknown'
    }
}

function Normalize-NewLinkPath {
    param([Parameter(Mandatory = $true)][string]$Path)

    $trimmed = $Path.Trim()
    if ([string]::IsNullOrWhiteSpace($trimmed)) {
        throw 'Entry path is empty.'
    }

    $fullPath = [System.IO.Path]::GetFullPath($trimmed)
    $root = [System.IO.Path]::GetPathRoot($fullPath)
    while ($fullPath.Length -gt $root.Length -and ($fullPath.EndsWith('\') -or $fullPath.EndsWith('/'))) {
        $fullPath = $fullPath.Substring(0, $fullPath.Length - 1)
    }

    if ($fullPath -eq $root -or ($fullPath + '\') -eq $root) {
        throw 'Entry path must be a new folder path, not a drive root.'
    }

    return $fullPath
}

function New-JunctionLink {
    param(
        [Parameter(Mandatory = $true)][string]$EntryPath,
        [Parameter(Mandatory = $true)][string]$TargetPath
    )

    $entry = Normalize-NewLinkPath -Path $EntryPath
    $target = Normalize-ScanRoot -Root $TargetPath

    if (Test-Path -LiteralPath $entry) {
        throw "Entry path already exists: $entry"
    }

    if (-not (Test-Path -LiteralPath $target -PathType Container)) {
        throw "Target folder does not exist: $target"
    }

    $parent = Split-Path -Path $entry -Parent
    if ([string]::IsNullOrWhiteSpace($parent) -or -not (Test-Path -LiteralPath $parent -PathType Container)) {
        throw "Entry parent folder does not exist: $parent"
    }

    New-Item -ItemType Junction -Path $entry -Value $target -ErrorAction Stop | Out-Null
    return New-LinkRecord -Path $entry
}

function Get-LinkType {
    param(
        [string]$TagName,
        [bool]$IsDirectory
    )

    if ($TagName -eq 'MountPoint') {
        return 'Junction/MountPoint'
    }

    if ($TagName -eq 'SymbolicLink') {
        if ($IsDirectory) {
            return 'Directory Symlink'
        }

        return 'File Symlink'
    }

    return 'ReparsePoint'
}

function New-UnreadableRecord {
    param(
        [Parameter(Mandatory = $true)][string]$Path,
        [string]$Message
    )

    $attrs = ''
    $isDirectory = $false
    try {
        $fileAttrs = [System.IO.File]::GetAttributes($Path)
        $attrs = $fileAttrs.ToString()
        $isDirectory = (($fileAttrs -band [System.IO.FileAttributes]::Directory) -ne 0)
    }
    catch {
    }

    return [pscustomobject]@{
        EntryPath          = $Path
        TargetPath         = ''
        ResolvedTargetPath = ''
        Type               = 'ReparsePoint'
        Tag                = ''
        TagName            = 'Unreadable'
        Status             = 'Unreadable'
        IsDirectory        = $isDirectory
        IsRelative         = $false
        SubstituteName     = ''
        PrintName          = ''
        Attributes         = $attrs
        Note               = $Message
    }
}

function New-LinkRecord {
    param([Parameter(Mandatory = $true)][string]$Path)

    try {
        $attrs = [System.IO.File]::GetAttributes($Path)
        $isDirectory = (($attrs -band [System.IO.FileAttributes]::Directory) -ne 0)
        $info = [WindowsLinkManager.Native.ReparsePointReader]::Read($Path)

        $targetPath = ConvertFrom-NativeTargetPath -Path $info.PrintName
        if ([string]::IsNullOrWhiteSpace($targetPath)) {
            $targetPath = ConvertFrom-NativeTargetPath -Path $info.SubstituteName
        }

        $resolvedTarget = Resolve-LinkTargetPath `
            -EntryPath $Path `
            -DisplayTarget $targetPath `
            -SubstituteName $info.SubstituteName `
            -IsRelative $info.IsRelative

        return [pscustomobject]@{
            EntryPath          = $Path
            TargetPath         = $targetPath
            ResolvedTargetPath = $resolvedTarget
            Type               = Get-LinkType -TagName $info.TagName -IsDirectory $isDirectory
            Tag                = $info.TagHex
            TagName            = $info.TagName
            Status             = Get-TargetStatus -Path $resolvedTarget
            IsDirectory        = $isDirectory
            IsRelative         = $info.IsRelative
            SubstituteName     = $info.SubstituteName
            PrintName          = $info.PrintName
            Attributes         = $attrs.ToString()
            Note               = ''
        }
    }
    catch {
        return New-UnreadableRecord -Path $Path -Message $_.Exception.Message
    }
}

function Find-ReparsePoints {
    param(
        [Parameter(Mandatory = $true)][string]$Root,
        [scriptblock]$OnProgress,
        [scriptblock]$ShouldCancel
    )

    $rootPath = Normalize-ScanRoot -Root $Root
    if (-not (Test-Path -LiteralPath $rootPath -ErrorAction Stop)) {
        throw "Scan root does not exist: $rootPath"
    }

    $links = New-Object 'System.Collections.Generic.List[object]'
    $errors = New-Object 'System.Collections.Generic.List[string]'
    $visitedDirectories = 0
    $cancelled = $false

    $rootAttrs = [System.IO.File]::GetAttributes($rootPath)
    if (($rootAttrs -band [System.IO.FileAttributes]::ReparsePoint) -ne 0) {
        $links.Add((New-LinkRecord -Path $rootPath))
        return [pscustomobject]@{
            Root               = $rootPath
            Links              = $links
            Errors             = $errors
            VisitedDirectories = $visitedDirectories
            Cancelled          = $false
        }
    }

    if (($rootAttrs -band [System.IO.FileAttributes]::Directory) -eq 0) {
        return [pscustomobject]@{
            Root               = $rootPath
            Links              = $links
            Errors             = $errors
            VisitedDirectories = $visitedDirectories
            Cancelled          = $false
        }
    }

    $queue = New-Object 'System.Collections.Generic.Queue[string]'
    $queue.Enqueue($rootPath)

    while ($queue.Count -gt 0 -and -not $cancelled) {
        $directory = $queue.Dequeue()
        $visitedDirectories++

        if ($OnProgress -and (($visitedDirectories % 25) -eq 0)) {
            & $OnProgress $visitedDirectories $links.Count $directory
        }

        try {
            foreach ($child in [System.IO.Directory]::EnumerateFileSystemEntries($directory)) {
                if ($ShouldCancel -and (& $ShouldCancel)) {
                    $cancelled = $true
                    break
                }

                try {
                    $attrs = [System.IO.File]::GetAttributes($child)

                    if (($attrs -band [System.IO.FileAttributes]::ReparsePoint) -ne 0) {
                        $links.Add((New-LinkRecord -Path $child))
                        continue
                    }

                    if (($attrs -band [System.IO.FileAttributes]::Directory) -ne 0) {
                        $queue.Enqueue($child)
                    }
                }
                catch {
                    $errors.Add($child + ' :: ' + $_.Exception.Message)
                }
            }
        }
        catch {
            $errors.Add($directory + ' :: ' + $_.Exception.Message)
        }
    }

    if ($OnProgress) {
        & $OnProgress $visitedDirectories $links.Count ''
    }

    return [pscustomobject]@{
        Root               = $rootPath
        Links              = $links
        Errors             = $errors
        VisitedDirectories = $visitedDirectories
        Cancelled          = $cancelled
    }
}

function New-ExportPayload {
    param(
        [Parameter(Mandatory = $true)][string]$SourceRoot,
        [Parameter(Mandatory = $true)]$Links
    )

    $exportLinks = @(
        foreach ($link in $Links) {
            [ordered]@{
                entryPath          = $link.EntryPath
                targetPath         = $link.TargetPath
                resolvedTargetPath = $link.ResolvedTargetPath
                type               = $link.Type
                tag                = $link.Tag
                tagName            = $link.TagName
                status             = $link.Status
                isDirectory        = $link.IsDirectory
                isRelative         = $link.IsRelative
                substituteName     = $link.SubstituteName
                printName          = $link.PrintName
                attributes         = $link.Attributes
                note               = $link.Note
            }
        }
    )

    return [ordered]@{
        schema     = $script:ExportSchema
        exportedAt = [System.DateTimeOffset]::UtcNow.ToString('o')
        sourceRoot = $SourceRoot
        tool       = [ordered]@{
            name    = $script:AppName
            version = $script:AppVersion
        }
        links      = $exportLinks
    }
}

function Save-LinkExport {
    param(
        [Parameter(Mandatory = $true)][string]$SourceRoot,
        [Parameter(Mandatory = $true)]$Links,
        [Parameter(Mandatory = $true)][string]$Path
    )

    $payload = New-ExportPayload -SourceRoot $SourceRoot -Links $Links
    $json = $payload | ConvertTo-Json -Depth 8
    $directory = Split-Path -Path $Path -Parent
    if (-not [string]::IsNullOrWhiteSpace($directory) -and -not (Test-Path -LiteralPath $directory)) {
        New-Item -ItemType Directory -Force -Path $directory | Out-Null
    }

    $encoding = New-Object System.Text.UTF8Encoding -ArgumentList $false
    [System.IO.File]::WriteAllText($Path, $json, $encoding)
}

function Invoke-CommandLineScan {
    if ([string]::IsNullOrWhiteSpace($ScanRoot)) {
        throw 'Use -ScanRoot with -NoGui or -ExportPath.'
    }

    $result = Find-ReparsePoints -Root $ScanRoot -OnProgress {
        param($visited, $found, $current)
        if ($current) {
            Write-Progress -Activity 'Scanning reparse points' -Status $current -CurrentOperation "$visited directories, $found links"
        }
    }

    Write-Progress -Activity 'Scanning reparse points' -Completed

    if ($ExportPath) {
        Save-LinkExport -SourceRoot $result.Root -Links $result.Links -Path $ExportPath
        Write-Host ("Exported {0} links to {1}" -f $result.Links.Count, $ExportPath)
    }
    else {
        $result.Links | Format-Table Type, Status, EntryPath, TargetPath -AutoSize
    }

    if ($result.Errors.Count -gt 0) {
        Write-Warning ("Skipped {0} entries because they could not be read." -f $result.Errors.Count)
    }
}

function Get-SelectedLink {
    if (-not $script:grid -or $script:grid.SelectedRows.Count -eq 0) {
        return $null
    }

    return $script:grid.SelectedRows[0].Tag
}

function Show-AppMessage {
    param(
        [Parameter(Mandatory = $true)][string]$Text,
        [System.Windows.Forms.MessageBoxIcon]$Icon = [System.Windows.Forms.MessageBoxIcon]::Information
    )

    [System.Windows.Forms.MessageBox]::Show(
        $Text,
        $script:AppName,
        [System.Windows.Forms.MessageBoxButtons]::OK,
        $Icon) | Out-Null
}

function Show-AppConfirmation {
    param(
        [Parameter(Mandatory = $true)][string]$Text,
        [System.Windows.Forms.MessageBoxIcon]$Icon = [System.Windows.Forms.MessageBoxIcon]::Warning
    )

    return [System.Windows.Forms.MessageBox]::Show(
        $Text,
        $script:AppName,
        [System.Windows.Forms.MessageBoxButtons]::YesNo,
        $Icon) -eq [System.Windows.Forms.DialogResult]::Yes
}

function Select-FolderPath {
    param(
        [string]$Description,
        [string]$InitialPath
    )

    $dialog = New-Object System.Windows.Forms.FolderBrowserDialog
    $dialog.Description = $Description
    $dialog.ShowNewFolderButton = $false
    if (-not [string]::IsNullOrWhiteSpace($InitialPath) -and (Test-Path -LiteralPath $InitialPath -PathType Container)) {
        $dialog.SelectedPath = $InitialPath
    }

    if ($dialog.ShowDialog($script:form) -eq [System.Windows.Forms.DialogResult]::OK) {
        return $dialog.SelectedPath
    }

    return $null
}

function Set-ControlsBusy {
    param([bool]$Busy)

    $script:pathTextBox.Enabled = -not $Busy
    $script:browseButton.Enabled = -not $Busy
    if (Get-Variable -Name createJunctionButton -Scope Script -ErrorAction SilentlyContinue) {
        $script:createJunctionButton.Enabled = -not $Busy
    }
    $script:scanButton.Enabled = $true
    if ($Busy) {
        $script:scanButton.Text = 'Cancel'
    }
    else {
        $script:scanButton.Text = 'Scan'
    }
    $script:exportButton.Enabled = (-not $Busy) -and ($script:scanResults.Count -gt 0)
    $script:form.UseWaitCursor = $Busy
}

function Update-SelectionButtons {
    $item = Get-SelectedLink
    $hasSelection = $null -ne $item
    $script:openEntryButton.Enabled = $hasSelection
    $script:openTargetButton.Enabled = $hasSelection -and ($item.Status -eq 'OK') -and (-not [string]::IsNullOrWhiteSpace($item.ResolvedTargetPath))
}

function Add-GridRow {
    param([Parameter(Mandatory = $true)]$Item)

    $index = $script:grid.Rows.Add(
        $Item.Type,
        $Item.Status,
        $Item.EntryPath,
        $Item.TargetPath,
        $Item.ResolvedTargetPath,
        $Item.Tag,
        $Item.Note)

    $row = $script:grid.Rows[$index]
    $row.Tag = $Item

    if ($Item.Status -eq 'OK') {
        $row.DefaultCellStyle.BackColor = [System.Drawing.Color]::FromArgb(248, 252, 248)
    }
    elseif ($Item.Status -eq 'Missing') {
        $row.DefaultCellStyle.BackColor = [System.Drawing.Color]::FromArgb(255, 244, 244)
    }
    elseif ($Item.Status -eq 'Unreadable' -or $Item.Status -eq 'Inaccessible') {
        $row.DefaultCellStyle.BackColor = [System.Drawing.Color]::FromArgb(255, 249, 230)
    }
}

function Start-ScanFromUi {
    if ($script:isScanning) {
        $script:cancelScan = $true
        $script:statusLabel.Text = 'Cancelling scan...'
        return
    }

    $root = $script:pathTextBox.Text.Trim()
    if ([string]::IsNullOrWhiteSpace($root)) {
        Show-AppMessage -Text 'Choose a drive or folder to scan.'
        return
    }

    Set-ControlsBusy -Busy $true
    $script:isScanning = $true
    $script:cancelScan = $false
    $script:grid.Rows.Clear()
    $script:scanResults = @()
    Update-SelectionButtons
    $script:statusLabel.Text = 'Scanning...'

    try {
        $result = Find-ReparsePoints -Root $root -OnProgress {
            param($visited, $found, $current)
            if ($current) {
                $script:statusLabel.Text = "Scanning: $visited directories, $found links. $current"
            }
            else {
                $script:statusLabel.Text = "Scanning: $visited directories, $found links."
            }

            [System.Windows.Forms.Application]::DoEvents()
        } -ShouldCancel {
            return $script:cancelScan
        }

        $script:lastScanRoot = $result.Root
        $items = @()
        foreach ($link in $result.Links) {
            $items += $link
        }
        $script:scanResults = $items

        foreach ($item in $script:scanResults) {
            Add-GridRow -Item $item
        }

        if ($result.Cancelled) {
            $script:statusLabel.Text = "Scan cancelled: $($script:scanResults.Count) links, $($result.VisitedDirectories) directories, $($result.Errors.Count) skipped."
        }
        else {
            $script:statusLabel.Text = "Scan complete: $($script:scanResults.Count) links, $($result.VisitedDirectories) directories, $($result.Errors.Count) skipped."
        }
        $script:exportButton.Enabled = $script:scanResults.Count -gt 0

        if ($result.Errors.Count -gt 0) {
            $script:lastScanErrors = @($result.Errors)
        }
        else {
            $script:lastScanErrors = @()
        }
    }
    catch {
        Show-AppMessage -Text $_.Exception.Message -Icon ([System.Windows.Forms.MessageBoxIcon]::Error)
        $script:statusLabel.Text = 'Scan failed.'
    }
    finally {
        $script:isScanning = $false
        $script:cancelScan = $false
        Set-ControlsBusy -Busy $false
        Update-SelectionButtons
    }
}

function Export-ResultsFromUi {
    if ($script:scanResults.Count -eq 0) {
        Show-AppMessage -Text 'There are no scan results to export.'
        return
    }

    $dialog = New-Object System.Windows.Forms.SaveFileDialog
    $dialog.Title = 'Export links to JSON'
    $dialog.Filter = 'JSON files (*.json)|*.json|All files (*.*)|*.*'
    $dialog.FileName = ('windows-links-{0:yyyyMMdd-HHmmss}.json' -f (Get-Date))
    $dialog.AddExtension = $true
    $dialog.DefaultExt = 'json'

    if ($dialog.ShowDialog($script:form) -ne [System.Windows.Forms.DialogResult]::OK) {
        return
    }

    try {
        Save-LinkExport -SourceRoot $script:lastScanRoot -Links $script:scanResults -Path $dialog.FileName
        $script:statusLabel.Text = "Exported $($script:scanResults.Count) links to $($dialog.FileName)"
    }
    catch {
        Show-AppMessage -Text $_.Exception.Message -Icon ([System.Windows.Forms.MessageBoxIcon]::Error)
    }
}

function Show-EntryInExplorer {
    param([string]$Path)

    if ([string]::IsNullOrWhiteSpace($Path) -or -not (Test-Path -LiteralPath $Path)) {
        Show-AppMessage -Text 'The entry path no longer exists.'
        return
    }

    Start-Process -FilePath explorer.exe -ArgumentList ("/select,`"$Path`"")
}

function Open-TargetInExplorer {
    param([string]$Path)

    if ([string]::IsNullOrWhiteSpace($Path) -or -not (Test-Path -LiteralPath $Path)) {
        Show-AppMessage -Text 'The target path does not exist.'
        return
    }

    if (Test-Path -LiteralPath $Path -PathType Container) {
        Start-Process -FilePath explorer.exe -ArgumentList ("`"$Path`"")
    }
    else {
        Start-Process -FilePath explorer.exe -ArgumentList ("/select,`"$Path`"")
    }
}

function Show-CreateJunctionDialog {
    if ($script:isScanning) {
        Show-AppMessage -Text 'Wait for the current scan to finish before creating a junction.'
        return
    }

    $dialog = New-Object System.Windows.Forms.Form
    $dialog.Text = 'Create Junction'
    $dialog.StartPosition = [System.Windows.Forms.FormStartPosition]::CenterParent
    $dialog.FormBorderStyle = [System.Windows.Forms.FormBorderStyle]::FixedDialog
    $dialog.MaximizeBox = $false
    $dialog.MinimizeBox = $false
    $dialog.ShowInTaskbar = $false
    $dialog.ClientSize = New-Object System.Drawing.Size -ArgumentList 680, 205
    $dialog.Font = $script:form.Font

    $layout = New-Object System.Windows.Forms.TableLayoutPanel
    $layout.Dock = [System.Windows.Forms.DockStyle]::Fill
    $layout.Padding = New-Object System.Windows.Forms.Padding -ArgumentList 12, 12, 12, 12
    $layout.RowCount = 4
    $layout.ColumnCount = 3
    $layout.ColumnStyles.Add((New-TableColumnStyle -SizeType ([System.Windows.Forms.SizeType]::Absolute) -Width 84)) | Out-Null
    $layout.ColumnStyles.Add((New-TableColumnStyle -SizeType ([System.Windows.Forms.SizeType]::Percent) -Width 100)) | Out-Null
    $layout.ColumnStyles.Add((New-TableColumnStyle -SizeType ([System.Windows.Forms.SizeType]::Absolute) -Width 92)) | Out-Null
    $layout.RowStyles.Add((New-TableRowStyle -SizeType ([System.Windows.Forms.SizeType]::Absolute) -Height 34)) | Out-Null
    $layout.RowStyles.Add((New-TableRowStyle -SizeType ([System.Windows.Forms.SizeType]::Absolute) -Height 34)) | Out-Null
    $layout.RowStyles.Add((New-TableRowStyle -SizeType ([System.Windows.Forms.SizeType]::Absolute) -Height 42)) | Out-Null
    $layout.RowStyles.Add((New-TableRowStyle -SizeType ([System.Windows.Forms.SizeType]::Percent) -Height 100)) | Out-Null
    $dialog.Controls.Add($layout)

    $entryLabel = New-Object System.Windows.Forms.Label
    $entryLabel.Text = 'Entry path'
    $entryLabel.Dock = [System.Windows.Forms.DockStyle]::Fill
    $entryLabel.TextAlign = [System.Drawing.ContentAlignment]::MiddleLeft
    $layout.Controls.Add($entryLabel, 0, 0)

    $entryTextBox = New-Object System.Windows.Forms.TextBox
    $entryTextBox.Dock = [System.Windows.Forms.DockStyle]::Fill
    if (-not [string]::IsNullOrWhiteSpace($script:pathTextBox.Text) -and (Test-Path -LiteralPath $script:pathTextBox.Text -PathType Container)) {
        $entryTextBox.Text = Join-Path $script:pathTextBox.Text 'new-junction'
    }
    $layout.Controls.Add($entryTextBox, 1, 0)

    $entryBrowseButton = New-Object System.Windows.Forms.Button
    $entryBrowseButton.Text = 'Parent'
    $entryBrowseButton.Dock = [System.Windows.Forms.DockStyle]::Fill
    $layout.Controls.Add($entryBrowseButton, 2, 0)

    $targetLabel = New-Object System.Windows.Forms.Label
    $targetLabel.Text = 'Target path'
    $targetLabel.Dock = [System.Windows.Forms.DockStyle]::Fill
    $targetLabel.TextAlign = [System.Drawing.ContentAlignment]::MiddleLeft
    $layout.Controls.Add($targetLabel, 0, 1)

    $targetTextBox = New-Object System.Windows.Forms.TextBox
    $targetTextBox.Dock = [System.Windows.Forms.DockStyle]::Fill
    $layout.Controls.Add($targetTextBox, 1, 1)

    $targetBrowseButton = New-Object System.Windows.Forms.Button
    $targetBrowseButton.Text = 'Browse'
    $targetBrowseButton.Dock = [System.Windows.Forms.DockStyle]::Fill
    $layout.Controls.Add($targetBrowseButton, 2, 1)

    $scanAfterCheckBox = New-Object System.Windows.Forms.CheckBox
    $scanAfterCheckBox.Text = 'Scan parent after create'
    $scanAfterCheckBox.Checked = $true
    $scanAfterCheckBox.AutoSize = $true
    $scanAfterCheckBox.Margin = New-Object System.Windows.Forms.Padding -ArgumentList 0, 10, 0, 0
    $layout.Controls.Add($scanAfterCheckBox, 1, 2)

    $buttons = New-Object System.Windows.Forms.FlowLayoutPanel
    $buttons.Dock = [System.Windows.Forms.DockStyle]::Fill
    $buttons.FlowDirection = [System.Windows.Forms.FlowDirection]::RightToLeft
    $buttons.WrapContents = $false
    $layout.Controls.Add($buttons, 0, 3)
    $layout.SetColumnSpan($buttons, 3)

    $createButton = New-Object System.Windows.Forms.Button
    $createButton.Text = 'Create'
    $createButton.Width = 90
    $buttons.Controls.Add($createButton)

    $cancelButton = New-Object System.Windows.Forms.Button
    $cancelButton.Text = 'Cancel'
    $cancelButton.Width = 90
    $cancelButton.DialogResult = [System.Windows.Forms.DialogResult]::Cancel
    $buttons.Controls.Add($cancelButton)

    $dialog.CancelButton = $cancelButton
    $dialog.AcceptButton = $createButton

    $entryBrowseButton.Add_Click({
        param($sender, $eventArgs)

        $currentEntry = $entryTextBox.Text.Trim()
        $leaf = 'new-junction'
        $initialParent = $script:pathTextBox.Text
        if (-not [string]::IsNullOrWhiteSpace($currentEntry)) {
            try {
                $currentFullPath = [System.IO.Path]::GetFullPath($currentEntry)
                $currentLeaf = Split-Path -Path $currentFullPath -Leaf
                if (-not [string]::IsNullOrWhiteSpace($currentLeaf)) {
                    $leaf = $currentLeaf
                }

                $currentParent = Split-Path -Path $currentFullPath -Parent
                if (Test-Path -LiteralPath $currentParent -PathType Container) {
                    $initialParent = $currentParent
                }
            }
            catch {
            }
        }

        $selected = Select-FolderPath -Description 'Choose parent folder for the junction entry' -InitialPath $initialParent
        if ($selected) {
            $entryTextBox.Text = Join-Path $selected $leaf
        }
    })

    $targetBrowseButton.Add_Click({
        param($sender, $eventArgs)

        $selected = Select-FolderPath -Description 'Choose target folder' -InitialPath $targetTextBox.Text
        if ($selected) {
            $targetTextBox.Text = $selected
        }
    })

    $createButton.Add_Click({
        param($sender, $eventArgs)

        try {
            $entry = Normalize-NewLinkPath -Path $entryTextBox.Text
            $target = Normalize-ScanRoot -Root $targetTextBox.Text

            $confirmed = Show-AppConfirmation -Text "Create this junction?`r`n`r`nEntry:`r`n$entry`r`n`r`nTarget:`r`n$target"
            if (-not $confirmed) {
                return
            }

            $record = New-JunctionLink -EntryPath $entry -TargetPath $target
            $dialog.Tag = [pscustomobject]@{
                EntryPath       = $entry
                TargetPath      = $target
                ParentPath      = Split-Path -Path $entry -Parent
                ScanAfterCreate = $scanAfterCheckBox.Checked
                Record          = $record
            }
            $dialog.DialogResult = [System.Windows.Forms.DialogResult]::OK
            $dialog.Close()
        }
        catch {
            Show-AppMessage -Text $_.Exception.Message -Icon ([System.Windows.Forms.MessageBoxIcon]::Error)
        }
    })

    if ($dialog.ShowDialog($script:form) -ne [System.Windows.Forms.DialogResult]::OK) {
        return
    }

    $created = $dialog.Tag
    $script:statusLabel.Text = "Created junction: $($created.EntryPath) -> $($created.TargetPath)"

    if ($created.ScanAfterCreate) {
        $script:pathTextBox.Text = $created.ParentPath
        Start-ScanFromUi
    }
}

function New-GridColumn {
    param(
        [string]$Header,
        [int]$FillWeight
    )

    $column = New-Object System.Windows.Forms.DataGridViewTextBoxColumn
    $column.HeaderText = $Header
    $column.AutoSizeMode = [System.Windows.Forms.DataGridViewAutoSizeColumnMode]::Fill
    $column.FillWeight = $FillWeight
    $column.SortMode = [System.Windows.Forms.DataGridViewColumnSortMode]::Automatic
    return $column
}

function New-TableRowStyle {
    param(
        [System.Windows.Forms.SizeType]$SizeType,
        [float]$Height
    )

    return New-Object System.Windows.Forms.RowStyle -ArgumentList $SizeType, $Height
}

function New-TableColumnStyle {
    param(
        [System.Windows.Forms.SizeType]$SizeType,
        [float]$Width
    )

    return New-Object System.Windows.Forms.ColumnStyle -ArgumentList $SizeType, $Width
}

function Show-MainWindow {
    [System.Windows.Forms.Application]::EnableVisualStyles()

    $script:scanResults = @()
    $script:lastScanRoot = ''
    $script:lastScanErrors = @()
    $script:isScanning = $false
    $script:cancelScan = $false

    $script:form = New-Object System.Windows.Forms.Form
    $script:form.Text = $script:AppName
    $script:form.StartPosition = [System.Windows.Forms.FormStartPosition]::CenterScreen
    $script:form.Size = New-Object System.Drawing.Size -ArgumentList 1200, 720
    $script:form.MinimumSize = New-Object System.Drawing.Size -ArgumentList 920, 560
    $script:form.Font = New-Object System.Drawing.Font -ArgumentList 'Segoe UI', 9

    $main = New-Object System.Windows.Forms.TableLayoutPanel
    $main.Dock = [System.Windows.Forms.DockStyle]::Fill
    $main.RowCount = 3
    $main.ColumnCount = 1
    $main.RowStyles.Add((New-TableRowStyle -SizeType ([System.Windows.Forms.SizeType]::Absolute) -Height 86)) | Out-Null
    $main.RowStyles.Add((New-TableRowStyle -SizeType ([System.Windows.Forms.SizeType]::Percent) -Height 100)) | Out-Null
    $main.RowStyles.Add((New-TableRowStyle -SizeType ([System.Windows.Forms.SizeType]::Absolute) -Height 28)) | Out-Null
    $script:form.Controls.Add($main)

    $top = New-Object System.Windows.Forms.TableLayoutPanel
    $top.Dock = [System.Windows.Forms.DockStyle]::Fill
    $top.Padding = New-Object System.Windows.Forms.Padding -ArgumentList 10, 10, 10, 6
    $top.RowCount = 2
    $top.ColumnCount = 4
    $top.ColumnStyles.Add((New-TableColumnStyle -SizeType ([System.Windows.Forms.SizeType]::Absolute) -Width 72)) | Out-Null
    $top.ColumnStyles.Add((New-TableColumnStyle -SizeType ([System.Windows.Forms.SizeType]::Percent) -Width 100)) | Out-Null
    $top.ColumnStyles.Add((New-TableColumnStyle -SizeType ([System.Windows.Forms.SizeType]::Absolute) -Width 96)) | Out-Null
    $top.ColumnStyles.Add((New-TableColumnStyle -SizeType ([System.Windows.Forms.SizeType]::Absolute) -Width 96)) | Out-Null
    $top.RowStyles.Add((New-TableRowStyle -SizeType ([System.Windows.Forms.SizeType]::Absolute) -Height 31)) | Out-Null
    $top.RowStyles.Add((New-TableRowStyle -SizeType ([System.Windows.Forms.SizeType]::Absolute) -Height 35)) | Out-Null
    $main.Controls.Add($top, 0, 0)

    $pathLabel = New-Object System.Windows.Forms.Label
    $pathLabel.Text = 'Scan root'
    $pathLabel.Dock = [System.Windows.Forms.DockStyle]::Fill
    $pathLabel.TextAlign = [System.Drawing.ContentAlignment]::MiddleLeft
    $top.Controls.Add($pathLabel, 0, 0)

    $script:pathTextBox = New-Object System.Windows.Forms.TextBox
    $script:pathTextBox.Dock = [System.Windows.Forms.DockStyle]::Fill
    if ($ScanRoot) {
        $script:pathTextBox.Text = $ScanRoot
    }
    else {
        $script:pathTextBox.Text = [Environment]::GetFolderPath('UserProfile')
    }
    $top.Controls.Add($script:pathTextBox, 1, 0)

    $script:browseButton = New-Object System.Windows.Forms.Button
    $script:browseButton.Text = 'Browse'
    $script:browseButton.Dock = [System.Windows.Forms.DockStyle]::Fill
    $top.Controls.Add($script:browseButton, 2, 0)

    $script:scanButton = New-Object System.Windows.Forms.Button
    $script:scanButton.Text = 'Scan'
    $script:scanButton.Dock = [System.Windows.Forms.DockStyle]::Fill
    $top.Controls.Add($script:scanButton, 3, 0)

    $actions = New-Object System.Windows.Forms.FlowLayoutPanel
    $actions.Dock = [System.Windows.Forms.DockStyle]::Fill
    $actions.FlowDirection = [System.Windows.Forms.FlowDirection]::LeftToRight
    $actions.WrapContents = $false
    $actions.Margin = New-Object System.Windows.Forms.Padding -ArgumentList 0, 4, 0, 0
    $top.Controls.Add($actions, 0, 1)
    $top.SetColumnSpan($actions, 4)

    $script:createJunctionButton = New-Object System.Windows.Forms.Button
    $script:createJunctionButton.Text = 'Create Junction'
    $script:createJunctionButton.Width = 125
    $actions.Controls.Add($script:createJunctionButton)

    $script:exportButton = New-Object System.Windows.Forms.Button
    $script:exportButton.Text = 'Export JSON'
    $script:exportButton.Width = 105
    $script:exportButton.Enabled = $false
    $actions.Controls.Add($script:exportButton)

    $script:openEntryButton = New-Object System.Windows.Forms.Button
    $script:openEntryButton.Text = 'Open Entry'
    $script:openEntryButton.Width = 105
    $script:openEntryButton.Enabled = $false
    $actions.Controls.Add($script:openEntryButton)

    $script:openTargetButton = New-Object System.Windows.Forms.Button
    $script:openTargetButton.Text = 'Open Target'
    $script:openTargetButton.Width = 112
    $script:openTargetButton.Enabled = $false
    $actions.Controls.Add($script:openTargetButton)

    $rebuildButton = New-Object System.Windows.Forms.Button
    $rebuildButton.Text = 'Rebuild from JSON'
    $rebuildButton.Width = 140
    $rebuildButton.Enabled = $false
    $actions.Controls.Add($rebuildButton)

    $script:grid = New-Object System.Windows.Forms.DataGridView
    $script:grid.Dock = [System.Windows.Forms.DockStyle]::Fill
    $script:grid.ReadOnly = $true
    $script:grid.AllowUserToAddRows = $false
    $script:grid.AllowUserToDeleteRows = $false
    $script:grid.MultiSelect = $false
    $script:grid.SelectionMode = [System.Windows.Forms.DataGridViewSelectionMode]::FullRowSelect
    $script:grid.AutoSizeRowsMode = [System.Windows.Forms.DataGridViewAutoSizeRowsMode]::DisplayedCells
    $script:grid.RowHeadersVisible = $false
    $script:grid.BackgroundColor = [System.Drawing.SystemColors]::Window
    $script:grid.BorderStyle = [System.Windows.Forms.BorderStyle]::None
    $script:grid.Columns.Add((New-GridColumn -Header 'Type' -FillWeight 90)) | Out-Null
    $script:grid.Columns.Add((New-GridColumn -Header 'Status' -FillWeight 55)) | Out-Null
    $script:grid.Columns.Add((New-GridColumn -Header 'Entry Path' -FillWeight 210)) | Out-Null
    $script:grid.Columns.Add((New-GridColumn -Header 'Target Path' -FillWeight 210)) | Out-Null
    $script:grid.Columns.Add((New-GridColumn -Header 'Resolved Target' -FillWeight 210)) | Out-Null
    $script:grid.Columns.Add((New-GridColumn -Header 'Tag' -FillWeight 75)) | Out-Null
    $script:grid.Columns.Add((New-GridColumn -Header 'Note' -FillWeight 120)) | Out-Null
    $main.Controls.Add($script:grid, 0, 1)

    $script:statusLabel = New-Object System.Windows.Forms.Label
    $script:statusLabel.Text = 'Ready.'
    $script:statusLabel.Dock = [System.Windows.Forms.DockStyle]::Fill
    $script:statusLabel.TextAlign = [System.Drawing.ContentAlignment]::MiddleLeft
    $script:statusLabel.Padding = New-Object System.Windows.Forms.Padding -ArgumentList 10, 0, 10, 0
    $main.Controls.Add($script:statusLabel, 0, 2)

    $script:browseButton.Add_Click({
        param($sender, $eventArgs)

        $dialog = New-Object System.Windows.Forms.FolderBrowserDialog
        $dialog.Description = 'Choose a drive or folder to scan'
        $dialog.ShowNewFolderButton = $false
        if (Test-Path -LiteralPath $script:pathTextBox.Text) {
            $dialog.SelectedPath = $script:pathTextBox.Text
        }

        if ($dialog.ShowDialog($script:form) -eq [System.Windows.Forms.DialogResult]::OK) {
            $script:pathTextBox.Text = $dialog.SelectedPath
        }
    })

    $script:scanButton.Add_Click({
        param($sender, $eventArgs)
        Start-ScanFromUi
    })
    $script:pathTextBox.Add_KeyDown({
        param($sender, $eventArgs)

        if ($eventArgs.KeyCode -eq [System.Windows.Forms.Keys]::Enter) {
            $eventArgs.SuppressKeyPress = $true
            Start-ScanFromUi
        }
    })

    $script:exportButton.Add_Click({
        param($sender, $eventArgs)
        Export-ResultsFromUi
    })

    $script:createJunctionButton.Add_Click({
        param($sender, $eventArgs)
        Show-CreateJunctionDialog
    })

    $script:openEntryButton.Add_Click({
        param($sender, $eventArgs)

        $item = Get-SelectedLink
        if ($item) {
            Show-EntryInExplorer -Path $item.EntryPath
        }
    })

    $script:openTargetButton.Add_Click({
        param($sender, $eventArgs)

        $item = Get-SelectedLink
        if ($item) {
            Open-TargetInExplorer -Path $item.ResolvedTargetPath
        }
    })

    $script:grid.Add_SelectionChanged({
        param($sender, $eventArgs)
        Update-SelectionButtons
    })

    [System.Windows.Forms.Application]::Run($script:form)
}

if ($NoGui -or $ExportPath) {
    Invoke-CommandLineScan
}
else {
    Show-MainWindow
}
