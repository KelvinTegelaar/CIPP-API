# Pester tests for Export-CIPPAppPackageInstaller: decrypts Win32 packages back to a .zip
# containing the original installer and macOS packages back to their raw .pkg/.dmg.

BeforeAll {
    $RepoRoot = Split-Path -Parent (Split-Path -Parent (Split-Path -Parent $PSCommandPath))
    function Get-CIPPAppPackageStorage { param($PackageId) [pscustomobject]@{ ConnectionString = 'UseDevelopmentStorage=true'; Custom = $false; LimitBytes = 0 } }
    function New-CIPPAzStorageRequest { param($Service, $ConnectionString, $Resource, $Method, $QueryParams, $Headers, $ContentType, $Body) }
    function Write-LogMessage { param($API, $message, $Sev, $LogData) }
    function Get-CippException { param($Exception) }
    . (Join-Path $RepoRoot 'Modules/CIPPCore/Public/New-CIPPIntuneWinPackage.ps1')
    . (Join-Path $RepoRoot 'Modules/CIPPCore/Public/Export-CIPPAppPackageInstaller.ps1')
    Add-Type -AssemblyName System.IO.Compression
    $script:PackageId = '6f1c2a3b-1111-2222-3333-444455556666'
}

Describe 'Export-CIPPAppPackageInstaller' {
    It 'decrypts a packaged Win32 installer back to a valid zip with the original bytes' -ForEach @(
        @{ Case = 'small installer'; Size = 2048 }
        @{ Case = 'multi-block installer'; Size = 10MB }
    ) {
        $script:Installer = [byte[]]::new($Size)
        [System.Random]::new(42).NextBytes($script:Installer)

        # First package with New-CIPPIntuneWinPackage to get a real encrypted blob + metadata
        $script:EncBlocks = @{}
        $script:Packaged = $null
        Mock New-CIPPAzStorageRequest {
            if ($Method -eq 'DELETE') { return }
            if ($QueryParams.comp -eq 'block') { $script:EncBlocks[[int][Text.Encoding]::ASCII.GetString([Convert]::FromBase64String($QueryParams.blockid))] = [byte[]]$Body.Clone(); return }
            if ($Resource -like '*/packaged.json') { $script:Packaged = $Body | ConvertFrom-Json; return }
            $Start, $End = [int64[]](($Headers.Range -replace 'bytes=') -split '-')
            $End = [Math]::Min($End, $script:Installer.Length - 1)
            $Slice = [byte[]]::new($End - $Start + 1)
            [Array]::Copy($script:Installer, $Start, $Slice, 0, $Slice.Length)
            [pscustomobject]@{ Bytes = $Slice; Length = $Slice.Length; Headers = @{ 'Content-Range' = "bytes $Start-$End/$($script:Installer.Length)" } }
        }
        New-CIPPIntuneWinPackage -PackageId $script:PackageId -SetupFile 'ZoomInstaller.msi'

        $EncStream = [System.IO.MemoryStream]::new()
        foreach ($i in 0..($script:EncBlocks.Count - 1)) { $EncStream.Write($script:EncBlocks[$i], 0, $script:EncBlocks[$i].Length) }
        $script:EncryptedBlob = $EncStream.ToArray()
        $script:MetaBytes = [Text.Encoding]::UTF8.GetBytes(($script:Packaged.metadata | ConvertTo-Json -Depth 10 -Compress))

        # Now decrypt via Export-CIPPAppPackageInstaller
        $script:OutBlocks = @{}
        $script:Committed = $false
        $script:Status = $null
        Mock New-CIPPAzStorageRequest {
            if ($Resource -like '*/metadata.json') { return [pscustomobject]@{ Bytes = $script:MetaBytes } }
            if ($Resource -like '*/status.json') { $script:Status = $Body | ConvertFrom-Json; return }
            if ($QueryParams.comp -eq 'block') { $script:OutBlocks[[int][Text.Encoding]::ASCII.GetString([Convert]::FromBase64String($QueryParams.blockid))] = [byte[]]$Body.Clone(); return }
            if ($QueryParams.comp -eq 'blocklist') { $script:Committed = $true; return }
            $Start, $End = [int64[]](($Headers.Range -replace 'bytes=') -split '-')
            $End = [Math]::Min($End, $script:EncryptedBlob.Length - 1)
            $Slice = [byte[]]::new($End - $Start + 1)
            [Array]::Copy($script:EncryptedBlob, $Start, $Slice, 0, $Slice.Length)
            [pscustomobject]@{ Bytes = $Slice; Length = $Slice.Length; Headers = @{ 'Content-Range' = "bytes $Start-$End/$($script:EncryptedBlob.Length)" } }
        }

        Export-CIPPAppPackageInstaller -PackageId $script:PackageId

        $script:Committed | Should -BeTrue
        $script:Status.state | Should -Be 'ready'
        ([DateTime]$script:Status.preparedAt).ToUniversalTime() | Should -BeGreaterThan ([DateTime]::UtcNow.AddMinutes(-1))
        $script:Status.fileName | Should -Be 'ZoomInstaller.zip'
        $script:Status.blobPath | Should -Be "app-packages/downloads/$($script:PackageId)/ZoomInstaller.zip"

        $OutStream = [System.IO.MemoryStream]::new()
        foreach ($i in 0..($script:OutBlocks.Count - 1)) { $OutStream.Write($script:OutBlocks[$i], 0, $script:OutBlocks[$i].Length) }
        $ZipBytes = $OutStream.ToArray()
        $script:Status.size | Should -Be $ZipBytes.Length

        $Zip = [IO.Compression.ZipArchive]::new([IO.MemoryStream]::new($ZipBytes))
        $Zip.Entries.FullName | Should -Be @('ZoomInstaller.msi')
        $Unzipped = [IO.MemoryStream]::new()
        $Zip.Entries[0].Open().CopyTo($Unzipped)
        [Convert]::ToHexString($Unzipped.ToArray()) | Should -Be ([Convert]::ToHexString($script:Installer))
    }

    It 'decrypts a macOS package directly to its original .pkg bytes' {
        $PlainPkg = [byte[]]::new(4096)
        [System.Random]::new(99).NextBytes($PlainPkg)

        $Aes = [Security.Cryptography.Aes]::Create(); $Aes.KeySize = 256; $Aes.GenerateKey(); $Aes.GenerateIV()
        $Cipher = $Aes.EncryptCbc($PlainPkg, $Aes.IV)
        $Hmac = [byte[]]::new(32)
        $BlobStream = [IO.MemoryStream]::new()
        $BlobStream.Write($Hmac, 0, 32)
        $BlobStream.Write($Aes.IV, 0, 16)
        $BlobStream.Write($Cipher, 0, $Cipher.Length)
        $script:EncryptedBlob = $BlobStream.ToArray()
        $script:MetaBytes = [Text.Encoding]::UTF8.GetBytes((@{
            Name           = 'MyApp.pkg'
            FileName       = 'MyApp.pkg'
            EncryptionInfo = @{
                EncryptionKey        = [Convert]::ToBase64String($Aes.Key)
                InitializationVector = [Convert]::ToBase64String($Aes.IV)
            }
        } | ConvertTo-Json -Depth 5 -Compress))

        $script:OutBlocks = @{}
        $script:Status = $null
        Mock New-CIPPAzStorageRequest {
            if ($Resource -like '*/metadata.json') { return [pscustomobject]@{ Bytes = $script:MetaBytes } }
            if ($Resource -like '*/status.json') { $script:Status = $Body | ConvertFrom-Json; return }
            if ($QueryParams.comp -eq 'block') { $script:OutBlocks[[int][Text.Encoding]::ASCII.GetString([Convert]::FromBase64String($QueryParams.blockid))] = [byte[]]$Body.Clone(); return }
            if ($QueryParams.comp -eq 'blocklist') { return }
            $Start, $End = [int64[]](($Headers.Range -replace 'bytes=') -split '-')
            $End = [Math]::Min($End, $script:EncryptedBlob.Length - 1)
            $Slice = [byte[]]::new($End - $Start + 1)
            [Array]::Copy($script:EncryptedBlob, $Start, $Slice, 0, $Slice.Length)
            [pscustomobject]@{ Bytes = $Slice; Length = $Slice.Length; Headers = @{ 'Content-Range' = "bytes $Start-$End/$($script:EncryptedBlob.Length)" } }
        }

        Export-CIPPAppPackageInstaller -PackageId $script:PackageId

        $script:Status.fileName | Should -Be 'MyApp.pkg'
        $script:Status.size | Should -Be $PlainPkg.Length
        [Convert]::ToHexString($script:OutBlocks[0]) | Should -Be ([Convert]::ToHexString($PlainPkg))
    }

    It 'records the error in status.json when the package read fails partway' {
        $Aes = [Security.Cryptography.Aes]::Create(); $Aes.KeySize = 256; $Aes.GenerateKey(); $Aes.GenerateIV()
        $script:MetaBytes = [Text.Encoding]::UTF8.GetBytes((@{
            FileName       = 'MyApp.pkg'
            EncryptionInfo = @{ EncryptionKey = [Convert]::ToBase64String($Aes.Key); InitializationVector = [Convert]::ToBase64String($Aes.IV) }
        } | ConvertTo-Json -Depth 5 -Compress))
        $script:Status = $null
        $script:Reads = 0
        Mock New-CIPPAzStorageRequest {
            if ($Resource -like '*/metadata.json') { return [pscustomobject]@{ Bytes = $script:MetaBytes } }
            if ($Resource -like '*/status.json') { $script:Status = $Body | ConvertFrom-Json; return }
            if ($QueryParams.comp) { return }
            if (++$script:Reads -gt 1) { throw 'Status 503' }
            # 4 MB of ciphertext from a 12 MB blob: the decryptor is mid-stream when the next read fails
            [pscustomobject]@{ Bytes = [byte[]]::new(4MB); Length = 4MB; Headers = @{ 'Content-Range' = "bytes 48-$(48 + 4MB - 1)/$(12MB)" } }
        }

        Export-CIPPAppPackageInstaller -PackageId $script:PackageId

        $script:Status.state | Should -Be 'failed'
        $script:Status.error | Should -Match '503'
    }

    It 'records the error in status.json when metadata is missing' {
        $script:Status = $null
        Mock New-CIPPAzStorageRequest {
            if ($Resource -like '*/status.json') { $script:Status = $Body | ConvertFrom-Json; return }
            throw '404 Not Found'
        }

        Export-CIPPAppPackageInstaller -PackageId $script:PackageId

        $script:Status.error | Should -Match '404 Not Found'
    }
}
