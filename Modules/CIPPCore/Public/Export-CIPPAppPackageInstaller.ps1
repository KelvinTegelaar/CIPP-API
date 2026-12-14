function Export-CIPPAppPackageInstaller {
    <#
    .SYNOPSIS
        Decrypts an uploaded app package to its download copy in CIPP storage.
    .DESCRIPTION
        Reads app-packages/<id>/metadata.json for the AES-256-CBC key and IV, streams
        app-packages/<id>/IntunePackage.intunewin (skipping the 48-byte HMAC+IV header) through CryptoStream
        into blocks of app-packages/downloads/<id>/<fileName>, commits the blocklist and writes
        app-packages/downloads/<id>/status.json: state 'ready' with the file name, blob path, size and
        preparedAt, or state 'failed' with the error. Win32 packages decrypt to a .zip; macOS packages decrypt
        to their original .pkg or .dmg. Invoke-ExecDownloadAppPackage reuses the copy while it is fresh.
    .FUNCTIONALITY
        Internal
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory = $true)][string]$PackageId
    )

    $SourceFolder = "app-packages/$PackageId"
    $DownloadFolder = "app-packages/downloads/$PackageId"
    $BlockSize = 8MB
    $PackageStorage = (Get-CIPPAppPackageStorage -PackageId "$PackageId").ConnectionString
    $Status = $null

    try {
        $MetaResp = New-CIPPAzStorageRequest -Service blob -ConnectionString $PackageStorage -Resource "$SourceFolder/metadata.json" -ErrorAction Stop
        if (-not $MetaResp.Bytes) { throw 'Package metadata is missing' }
        $Metadata = [Text.Encoding]::UTF8.GetString($MetaResp.Bytes) | ConvertFrom-Json
        $EncInfo = $Metadata.EncryptionInfo
        if (-not $EncInfo.EncryptionKey -or -not $EncInfo.InitializationVector) {
            throw 'Package metadata is missing encryption information'
        }

        $RawName = if ($Metadata.SetupFile) {
            $Base = ([string]($Metadata.Name ?? $Metadata.SetupFile)) -replace '\.(exe|msi|intunewin|zip)$', ''
            if ([string]::IsNullOrWhiteSpace($Base)) { 'package.zip' } else { "$Base.zip" }
        } else {
            $Name = [string]($Metadata.FileName ?? $Metadata.Name)
            if ([string]::IsNullOrWhiteSpace($Name)) { 'installer.pkg' } else { $Name }
        }
        $SafeFileName = $RawName -replace '[^a-zA-Z0-9_.\-]', '_'
        $TargetBlob = "$DownloadFolder/$SafeFileName"

        $Aes = [System.Security.Cryptography.Aes]::Create()
        $Aes.KeySize = 256
        $Aes.Key = [Convert]::FromBase64String([string]$EncInfo.EncryptionKey)
        $Aes.IV = [Convert]::FromBase64String([string]$EncInfo.InitializationVector)
        $Aes.Mode = [System.Security.Cryptography.CipherMode]::CBC
        $Aes.Padding = [System.Security.Cryptography.PaddingMode]::PKCS7

        $Sink = [System.IO.MemoryStream]::new($BlockSize + 4MB)
        $CryptoStream = [System.Security.Cryptography.CryptoStream]::new($Sink, $Aes.CreateDecryptor(), 'Write', $true)

        $Block = [byte[]]::new($BlockSize)
        $BlockIndex = 0
        $Written = [int64]0
        # Skip the 32-byte HMAC and 16-byte IV prefix on IntunePackage.intunewin
        $Offset = [int64]48
        $Size = [int64]-1
        $Finished = $false

        while (-not $Finished) {
            if ($Size -lt 0 -or $Offset -lt $Size) {
                $Read = New-CIPPAzStorageRequest -Service blob -ConnectionString $PackageStorage -Resource "$SourceFolder/IntunePackage.intunewin" -Headers @{ Range = "bytes=$Offset-$($Offset + 4MB - 1)" } -ErrorAction Stop
                if ($Size -lt 0) {
                    $Size = [int64](([string]$Read.Headers['Content-Range']) -split '/')[-1]
                    if ($Size -le 48) { throw 'Encrypted package is empty or corrupt' }
                }
                if ($Read.Length -eq 0) { throw "The encrypted package ended at $Offset of $Size bytes" }
                $CryptoStream.Write($Read.Bytes, 0, $Read.Length)
                $Offset += $Read.Length
            }
            if ($Offset -ge $Size) {
                $CryptoStream.FlushFinalBlock()
                $Finished = $true
            }
            while ($Sink.Length -ge $BlockSize -or ($Finished -and $Sink.Length -gt 0)) {
                $Count = [int][Math]::Min($BlockSize, $Sink.Length)
                $Buffer = $Sink.GetBuffer()
                if ($BlockIndex -ge 512) { throw 'The decrypted installer would be larger than 4 GB' }
                $Body = $Block
                if ($Count -lt $BlockSize) { $Body = [byte[]]::new($Count) }
                [Buffer]::BlockCopy($Buffer, 0, $Body, 0, $Count)
                $BlockId = [Convert]::ToBase64String([Text.Encoding]::ASCII.GetBytes($BlockIndex.ToString('000')))
                $null = New-CIPPAzStorageRequest -Service blob -ConnectionString $PackageStorage -Resource $TargetBlob -Method PUT -QueryParams @{ comp = 'block'; blockid = $BlockId } -Body $Body -ContentType 'application/octet-stream' -ErrorAction Stop
                $BlockIndex++
                $Written += $Count
                $Rest = [int]$Sink.Length - $Count
                [Buffer]::BlockCopy($Buffer, $Count, $Buffer, 0, $Rest)
                $Sink.SetLength($Rest)
                $Sink.Position = $Rest
            }
        }

        $BlockIds = foreach ($i in 0..($BlockIndex - 1)) {
            '<Latest>{0}</Latest>' -f [Convert]::ToBase64String([Text.Encoding]::ASCII.GetBytes($i.ToString('000')))
        }
        $null = New-CIPPAzStorageRequest -Service blob -ConnectionString $PackageStorage -Resource $TargetBlob -Method PUT -QueryParams @{ comp = 'blocklist' } -ContentType 'application/xml' -Body ('<?xml version="1.0" encoding="utf-8"?><BlockList>' + ($BlockIds -join '') + '</BlockList>') -ErrorAction Stop

        $Status = [ordered]@{
            state      = 'ready'
            fileName   = $SafeFileName
            blobPath   = $TargetBlob
            size       = $Written
            preparedAt = [DateTime]::UtcNow.ToString('o')
        }
        Write-LogMessage -API 'AppPackage' -message "Prepared installer download $SafeFileName ($([Math]::Round($Written / 1MB, 1)) MB)" -Sev Info
    } catch {
        $Status = [ordered]@{ state = 'failed'; error = "Could not prepare installer download: $($_.Exception.Message)" }
        Write-LogMessage -API 'AppPackage' -message $Status.error -Sev Error -LogData (Get-CippException -Exception $_)
    } finally {
        # Disposing an unfinished decryptor flushes the final block and throws on the padding, which would skip status.json
        if ($CryptoStream) { try { $CryptoStream.Dispose() } catch { Write-Information "Discarded partial decryption: $($_.Exception.Message)" } }
        if ($Sink) { $Sink.Dispose() }
        if ($Aes) { $Aes.Dispose() }
    }

    $null = New-CIPPAzStorageRequest -Service blob -ConnectionString $PackageStorage -Resource "$DownloadFolder/status.json" -Method PUT -ContentType 'application/json' -Body ([string](ConvertTo-Json -Depth 5 -Compress -InputObject $Status)) -ErrorAction Stop
}
