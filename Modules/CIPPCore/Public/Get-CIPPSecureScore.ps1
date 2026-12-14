function Get-CIPPSecureScore {
    <#
    .FUNCTIONALITY
        Internal
    .SYNOPSIS
        A tenant's secure score snapshots, newest first, trimmed on the server.
    .DESCRIPTION
        Graph's security/secureScores ignores $select, so every snapshot carries its full controlScores (about
        55 KB each). This applies -Top and -Select itself: -Select keeps only the named fields on each snapshot,
        and -LatestFull keeps the newest snapshot whole, for a view that shows the current controls next to a
        score history. -UseReportDB reads the nightly SecureScore cache instead of Graph.
    .PARAMETER Top
        How many snapshots to return, newest first.
    .PARAMETER Select
        Fields to keep on each snapshot. Omit for every field.
    .PARAMETER LatestFull
        Keep every field on the newest snapshot, even when -Select trims the rest.
    .PARAMETER UseReportDB
        Read the cached snapshots (the last 14 days) instead of calling Graph.
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory = $true)]
        [string]$TenantFilter,
        [ValidateRange(1, 90)]
        [int]$Top = 1,
        [string[]]$Select,
        [switch]$LatestFull,
        [switch]$UseReportDB
    )

    $Snapshots = if ($UseReportDB) {
        New-CIPPDbRequest -TenantFilter $TenantFilter -Type 'SecureScore'
    } else {
        New-GraphGetRequest -uri "https://graph.microsoft.com/beta/security/secureScores?`$top=$Top" -tenantid $TenantFilter -noPagination $true
    }
    # At most 90 rows, so sorting them is cheap; Graph's order is not documented and the cache stores oldest first
    $Newest = @(@($Snapshots).Where({ $_.createdDateTime }) | Sort-Object -Property { [datetime]$_.createdDateTime } -Descending | Select-Object -First $Top)

    for ($i = 0; $i -lt $Newest.Count; $i++) {
        if (-not $Select -or ($LatestFull -and $i -eq 0)) {
            $Newest[$i]
            continue
        }
        $Kept = [ordered]@{}
        foreach ($Field in $Select) {
            $Property = $Newest[$i].PSObject.Properties[$Field]
            if ($Property) { $Kept[$Property.Name] = $Property.Value }
        }
        [PSCustomObject]$Kept
    }
}
