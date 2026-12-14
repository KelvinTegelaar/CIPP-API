function New-BreachTenantSearch {
    [CmdletBinding()]
    param (
        [Parameter()]$TenantFilter,
        [Parameter()][switch]$Force
    )

    $Table = Get-CIPPTable -TableName UserBreaches
    $Keys = Get-CIPPTenantPartitionKey -TenantFilter $TenantFilter
    $PartitionKey = $Keys.Primary
    $TenantKeys = [System.Collections.Generic.HashSet[string]]::new([string[]]$Keys.All, [System.StringComparer]::Ordinal)
    $LegacyRows = [System.Collections.Generic.List[object]]::new()
    $LatestBreach = Get-BreachInfo -TenantFilter $TenantFilter | ForEach-Object {
        $_ | Where-Object { $_ -and $_.email }
    } | Group-Object -Property clientDomain

    $usersResults = foreach ($domain in $LatestBreach) {
        $SafeDomain = ([string]$domain.name) -replace "'", "''"
        $ExistingBreaches = @(Get-CIPPAzDataTableEntity @Table -Filter "RowKey eq '$SafeDomain'").Where({ $_ -and $TenantKeys.Contains([string]$_.PartitionKey) })
        if ($null -eq $domain.Group) {
            Write-Information "No breaches found for domain $($domain.name)"
            continue
        }
        $Current = $null
        foreach ($Row in $ExistingBreaches) {
            if (-not $Current -or $Row.PartitionKey -eq $PartitionKey) { $Current = $Row }
        }
        $SumOfBreaches = $domain.Count
        if ($Current.sum -eq $SumOfBreaches) {
            if ($Force.IsPresent -eq $true) {
                Write-Information "Forcing update for tenant $TenantFilter"
            } else {
                Write-Information "No new breaches found for tenant $TenantFilter"
                continue
            }
        }
        foreach ($Row in $ExistingBreaches) {
            if ($Row.PartitionKey -ne $PartitionKey) { $LegacyRows.Add($Row) }
        }

        @{
            RowKey       = $domain.name
            PartitionKey = $PartitionKey
            breaches     = "$($domain.Group | ConvertTo-Json -Depth 10 -Compress)"
            sum          = $SumOfBreaches
        }
    }

    #Add user breaches to table
    if ($usersResults) {
        try {
            $null = Add-CIPPAzDataTableEntity @Table -Entity $usersResults -Force
            if ($LegacyRows.Count -gt 0) {
                $null = Remove-CIPPAzDataTableEntity @Table -Entity @($LegacyRows) -Force
            }
        } catch {
            Write-Error "Failed to add breaches to table: $($_.Exception.Message)"
        }
    }
    # Always the full current list: the breach alert resolves anything it is not handed
    return $LatestBreach.Group
}
