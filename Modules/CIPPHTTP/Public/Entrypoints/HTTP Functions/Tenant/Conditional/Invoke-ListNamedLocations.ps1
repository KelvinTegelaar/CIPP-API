Function Invoke-ListNamedLocations {
    <#
    .FUNCTIONALITY
        Entrypoint,TenantGroup
    .ROLE
        Tenant.ConditionalAccess.Read
    .DESCRIPTION
        Lists Conditional Access named locations (IP ranges and country-based locations) configured in a tenant. AllTenants reads the cached named locations from the reporting database, one row per location with its Tenant. Each location carries isUsed and usedByPolicies: whether any Conditional Access policy includes or excludes it, and the names of those policies. The special values All and AllTrusted in a policy are not counted as using a specific location.
    #>
    [CmdletBinding()]
    param($Request, $TriggerMetadata)
    $TenantFilter = $Request.Query.TenantFilter

    if ($TenantFilter -eq 'AllTenants') {
        try {
            $Rows = Get-CIPPDbItem -TenantFilter 'allTenants' -Type 'NamedLocations' -ByTenant
            $PolicyRows = Get-CIPPDbItem -TenantFilter 'allTenants' -Type 'ConditionalAccessPolicies' -ByTenant
            $GraphRequest = foreach ($Tenant in $Rows.Keys) {
                $Policies = foreach ($PolicyRow in $PolicyRows[$Tenant]) { [CIPP.CippJson]::ConvertFromJson($PolicyRow.Data, $null) }
                $Usage = @{}
                foreach ($Policy in $Policies) {
                    # A set drops an id listed in both include and exclude
                    foreach ($Id in [System.Collections.Generic.HashSet[string]]::new([string[]]@($Policy.conditions.locations.includeLocations; $Policy.conditions.locations.excludeLocations))) {
                        if (-not $Id) { continue }
                        if (-not $Usage.ContainsKey($Id)) { $Usage[$Id] = [System.Collections.Generic.List[string]]::new() }
                        $Usage[$Id].Add([string]$Policy.displayName)
                    }
                }
                foreach ($Row in $Rows[$Tenant]) {
                    foreach ($Location in @([CIPP.CippJson]::ConvertFromJson($Row.Data, $null))) {
                        $Properties = $Location.PSObject.Properties
                        $Properties.Add([psnoteproperty]::new('Tenant', $Tenant))
                        $Properties.Add([psnoteproperty]::new('CacheTimestamp', $Row.Timestamp))
                        $Properties.Add([psnoteproperty]::new('isUsed', $Usage.ContainsKey([string]$Location.id)))
                        $Properties.Add([psnoteproperty]::new('usedByPolicies', $(if ($Usage.ContainsKey([string]$Location.id)) { $Usage[[string]$Location.id] -join ', ' } else { '' })))
                        $Properties.Add([psnoteproperty]::new('rangeOrLocation', $(if ($Location.ipRanges) { $Location.ipRanges.cidrAddress -join ', ' } else { $Location.countriesAndRegions -join ', ' })))
                        $Location
                    }
                }
            }
            $StatusCode = [HttpStatusCode]::OK
        } catch {
            $GraphRequest = $_.Exception.Message
            $StatusCode = [HttpStatusCode]::InternalServerError
        }
        return [HttpResponseContext]@{
            StatusCode = $StatusCode
            Body       = @($GraphRequest)
        }
    }

    try {
        $Requests = @(
            @{ id = 'namedLocations'; url = 'identity/conditionalAccess/namedLocations'; method = 'GET' }
            @{ id = 'policies'; url = 'identity/conditionalAccess/policies?$select=displayName,conditions'; method = 'GET' }
        )
        $ById = @{}
        foreach ($Result in (New-GraphBulkRequest -Requests $Requests -tenantid $TenantFilter -asapp $true -ErrorAction Stop)) { $ById[[string]$Result.id] = $Result }
        foreach ($Id in $ById.Keys) {
            if ($ById[$Id].PagingIncomplete) { throw "Graph paging for $Id was incomplete: $($ById[$Id].PagingError)" }
            if ($ById[$Id].status -ge 400) { throw ($ById[$Id].body.error.message ?? "Graph returned status $($ById[$Id].status) listing $Id") }
        }
        $Usage = @{}
        foreach ($Policy in $ById['policies'].body.value) {
            # A set drops an id listed in both include and exclude
            foreach ($Id in [System.Collections.Generic.HashSet[string]]::new([string[]]@($Policy.conditions.locations.includeLocations; $Policy.conditions.locations.excludeLocations))) {
                if (-not $Id) { continue }
                if (-not $Usage.ContainsKey($Id)) { $Usage[$Id] = [System.Collections.Generic.List[string]]::new() }
                $Usage[$Id].Add([string]$Policy.displayName)
            }
        }
        $GraphRequest = foreach ($Location in $ById['namedLocations'].body.value) {
            $Used = $Usage.ContainsKey([string]$Location.id)
            $Properties = $Location.PSObject.Properties
            $Properties.Add([psnoteproperty]::new('isUsed', $Used))
            $Properties.Add([psnoteproperty]::new('usedByPolicies', $(if ($Used) { $Usage[[string]$Location.id] -join ', ' } else { '' })))
            $Properties.Add([psnoteproperty]::new('rangeOrLocation', $(if ($Location.ipRanges) { $Location.ipRanges.cidrAddress -join ', ' } else { $Location.countriesAndRegions -join ', ' })))
            $Location
        }
        $StatusCode = [HttpStatusCode]::OK
    } catch {
        $ErrorMessage = Get-NormalizedError -Message $_.Exception.Message
        $StatusCode = [HttpStatusCode]::InternalServerError
        $GraphRequest = $ErrorMessage

    }
    return [HttpResponseContext]@{
            StatusCode = $StatusCode
            Body       = @($GraphRequest)
        }

}
