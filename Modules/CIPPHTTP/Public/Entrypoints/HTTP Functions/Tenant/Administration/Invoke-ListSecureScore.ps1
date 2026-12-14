function Invoke-ListSecureScore {
    <#
    .FUNCTIONALITY
        Entrypoint
    .ROLE
        Tenant.Administration.Read
    .SYNOPSIS
        Lists a tenant's Microsoft Secure Score snapshots, newest first.
    .DESCRIPTION
        Returns the tenant's daily Microsoft Secure Score snapshots, newest first, with select and top applied on
        the server (Graph ignores select on secure scores, so each snapshot otherwise carries about 55 KB of control
        scores). latestFull keeps the newest snapshot whole while select trims the rest, for the current controls
        next to a score history. Supports UseReportDB=true to read the nightly cache (the last 14 days).
    #>
    [CmdletBinding()]
    param($Request, $TriggerMetadata)

    $TenantFilter = $Request.Query.tenantFilter
    if (-not $TenantFilter -or $TenantFilter -eq 'AllTenants') {
        return ([HttpResponseContext]@{
                StatusCode = [HttpStatusCode]::BadRequest
                Body       = @{ Results = 'Select a single tenant: secure score snapshots are read one tenant at a time' }
            })
    }
    # Snapshots to return, newest first: 1 to 90, default 7
    $Top = $Request.Query.top -as [int]
    if (-not $Top) { $Top = 7 }
    if ($Top -lt 1 -or $Top -gt 90) {
        return ([HttpResponseContext]@{
                StatusCode = [HttpStatusCode]::BadRequest
                Body       = @{ Results = 'top must be between 1 and 90' }
            })
    }
    # Fields to keep on each snapshot, comma-separated (for example createdDateTime,currentScore,maxScore); omit for every field
    $Select = @("$($Request.Query.select)" -split ',').ForEach({ $_.Trim() }).Where({ $_ })
    # Keep every field on the newest snapshot even when select trims the others
    $LatestFull = $Request.Query.latestFull -eq $true
    # Read the nightly cache instead of calling Graph
    $UseReportDB = $Request.Query.UseReportDB -eq $true

    try {
        $Results = @(Get-CIPPSecureScore -TenantFilter $TenantFilter -Top $Top -Select $Select -LatestFull:$LatestFull -UseReportDB:$UseReportDB)
        $StatusCode = [HttpStatusCode]::OK
    } catch {
        $Results = Get-NormalizedError -Message $_.Exception.Message
        $StatusCode = Get-CippErrorStatusCode -ErrorRecord $_
    }

    return ([HttpResponseContext]@{
            StatusCode = $StatusCode
            Body       = @{ Results = @($Results) }
        })
}
