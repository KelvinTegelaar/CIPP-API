function Invoke-ExecDownloadAppPackage {
    <#
    .FUNCTIONALITY
        Entrypoint,AnyTenant
    .ROLE
        Endpoint.Application.ReadWrite
    .SYNOPSIS
        Returns a download link for the installer of an application template package.
    .DESCRIPTION
        Win32 packages download as a .zip with the installer and any companion files; macOS packages as their
        original .pkg or .dmg. Each package keeps one decrypted copy for 4 hours, and every link to it expires
        with the copy. A request returns the link right away while the copy has at least an hour left; otherwise
        it starts preparing a new copy (202) and 'status' polls until the link is ready.
    #>
    [CmdletBinding()]
    param($Request, $TriggerMetadata)

    $CopyLifetime = [TimeSpan]::FromHours(4)
    $MinimumLinkLifetime = [TimeSpan]::FromHours(1)
    # A preparation that has not finished in this time is assumed to have died and is started again
    $PreparingTimeout = [TimeSpan]::FromMinutes(60)

    # Package GUID from the application template
    $PackageId = [guid]::Empty
    if (-not [guid]::TryParse([string]$Request.Body.packageId, [ref]$PackageId)) {
        return ([HttpResponseContext]@{ StatusCode = [HttpStatusCode]::BadRequest; Body = @{ Results = 'packageId must be a GUID' } })
    }

    try {
        $Storage = Get-CIPPAppPackageStorage -PackageId "$PackageId"
        $StatusPath = "app-packages/downloads/$PackageId/status.json"
        $StatusResp = New-CIPPAzStorageRequest -Service blob -ConnectionString $Storage.ConnectionString -Resource $StatusPath -ErrorAction SilentlyContinue
        $Status = if ($StatusResp.Bytes) { [Text.Encoding]::UTF8.GetString($StatusResp.Bytes) | ConvertFrom-Json }
        $Now = [DateTime]::UtcNow
        $ExpiresAt = if ($Status.state -eq 'ready') { ([DateTime]$Status.preparedAt).ToUniversalTime().Add($CopyLifetime) }

        # Poll the status of a preparation started earlier; without it, a request starts or reuses a copy
        if (-not [bool]$Request.Body.status) {
            $Table = Get-CIPPTable -TableName 'templates'
            $TemplateJson = (Get-CIPPAzDataTableEntity @Table -Filter "PartitionKey eq 'AppTemplate'").JSON -join "`n"
            if (-not $TemplateJson.Contains("$PackageId")) {
                throw [System.Management.Automation.ItemNotFoundException]::new("No application template references package $PackageId.")
            }

            $Fresh = $ExpiresAt -and ($ExpiresAt - $Now) -ge $MinimumLinkLifetime
            $Preparing = $Status.state -eq 'preparing' -and ($Now - ([DateTime]$Status.startedAt).ToUniversalTime()) -lt $PreparingTimeout
            if ($Preparing) {
                return ([HttpResponseContext]@{ StatusCode = [HttpStatusCode]::Accepted; Body = @{ Results = @{ preparing = $true } } })
            }
            if (-not $Fresh) {
                $Marker = ConvertTo-Json -Compress -InputObject ([ordered]@{ state = 'preparing'; startedAt = $Now.ToString('o') })
                $null = New-CIPPAzStorageRequest -Service blob -ConnectionString $Storage.ConnectionString -Resource $StatusPath -Method PUT -ContentType 'application/json' -Body $Marker -ErrorAction Stop
                if (-not (Add-CippQueueMessage -Cmdlet 'Export-CIPPAppPackageInstaller' -Parameters @{ PackageId = "$PackageId" })) {
                    $null = New-CIPPAzStorageRequest -Service blob -ConnectionString $Storage.ConnectionString -Resource $StatusPath -Method DELETE -ErrorAction SilentlyContinue
                    throw 'Could not queue the installer download job'
                }
                return ([HttpResponseContext]@{ StatusCode = [HttpStatusCode]::Accepted; Body = @{ Results = @{ preparing = $true } } })
            }
        }

        if ($Status.state -eq 'failed') {
            return ([HttpResponseContext]@{ StatusCode = [HttpStatusCode]::InternalServerError; Body = @{ Results = [string]$Status.error } })
        }
        if (-not $ExpiresAt -or $ExpiresAt -le $Now) {
            return ([HttpResponseContext]@{ StatusCode = [HttpStatusCode]::OK; Body = @{ Results = @{ preparing = $true } } })
        }

        $Conn = @{}
        foreach ($Part in ($Storage.ConnectionString -split ';')) {
            if ($Part.Trim() -match '^(.+?)=(.+)$') { $Conn[$matches[1]] = $matches[2] }
        }
        $Sas = New-CIPPAzServiceSAS -AccountName $Conn['AccountName'] -AccountKey $Conn['AccountKey'] -Service 'blob' -SignedResource 'b' -ResourcePath ([string]$Status.blobPath) `
            -Permissions 'r' -ExpiryTime $ExpiresAt -ContentDisposition "attachment; filename=`"$($Status.fileName)`"" -ConnectionString $Storage.ConnectionString

        return ([HttpResponseContext]@{
                StatusCode = [HttpStatusCode]::OK
                Body       = @{
                    Results = @{
                        url       = $Sas.ResourceUri + $Sas.Token
                        fileName  = [string]$Status.fileName
                        size      = [int64]$Status.size
                        expiresAt = $ExpiresAt.ToString('o')
                    }
                }
            })
    } catch {
        $Result = "Failed to prepare installer download: $($_.Exception.Message)"
        Write-LogMessage -headers $Request.Headers -API $Request.Params.CIPPEndpoint -message $Result -Sev Error
        return ([HttpResponseContext]@{ StatusCode = Get-CippErrorStatusCode -ErrorRecord $_; Body = @{ Results = $Result } })
    }
}
