function Invoke-ListBreachesTenant {
    <#
    .FUNCTIONALITY
        Entrypoint,TenantGroup
    .ROLE
        CIPP.BreachLookup.Read
    .DESCRIPTION
        Lists cached data breach results for user accounts in a tenant from the CIPP breach monitoring cache.
    #>
    [CmdletBinding()]
    param($Request, $TriggerMetadata)
    $TenantFilter = $Request.Query.tenantFilter

    $Table = Get-CIPPTable -TableName UserBreaches
    try {
        $Lookup = Get-CIPPTenantLookup
        if ($TenantFilter -ne 'AllTenants') {
            $SeenRows = [System.Collections.Generic.HashSet[string]]::new([System.StringComparer]::Ordinal)
            $Rows = @(foreach ($Key in (Get-CIPPTenantPartitionKey -TenantFilter $TenantFilter -Lookup $Lookup).All) {
                    foreach ($Item in @(Get-CIPPAzDataTableEntity @Table -Filter "PartitionKey eq '$($Key -replace "'", "''")'")) {
                        if ($Item -and $SeenRows.Add([string]$Item.RowKey)) { $Item }
                    }
                })
        } else {
            $SeenRows = [System.Collections.Generic.HashSet[string]]::new([System.StringComparer]::Ordinal)
            $Rows = @(foreach ($Item in @(Get-CIPPAzDataTableEntity @Table)) {
                    if (-not $Item) { continue }
                    $RowTenant = $Lookup["$($Item.PartitionKey)"]
                    if ($RowTenant -and $SeenRows.Add("$($RowTenant.customerId)|$($Item.RowKey)")) { $Item }
                })
        }
        $usersResults = $Rows.breaches | ConvertFrom-Json -ErrorAction SilentlyContinue
    } catch {
        $usersResults = $null
    }
    if ($null -eq $usersResults) {
        $usersResults = @()
    }
    return [HttpResponseContext]@{
        StatusCode = [HttpStatusCode]::OK
        Body       = @($usersResults)
    }

}
