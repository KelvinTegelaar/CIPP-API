function Set-CIPPDBCacheGDAPAccessAssignments {
    <#
    .SYNOPSIS
        Caches the roles each group of a partner tenant holds in customer tenants through GDAP

    .DESCRIPTION
        Keeps one row per security group that an active GDAP relationship assigns roles to: the roles it grants and
        in how many customer tenants. Only a configured partner tenant has relationships to read; any other tenant
        is skipped, with rows left from when it was a partner removed, and relationships in which the tenant is the
        customer are ignored. A failed read writes nothing
        and rethrows, except in Single Tenant mode when Graph refuses the relationship list: that tenant need not be
        a partner, so nothing is written or logged.

    .PARAMETER TenantFilter
        The partner tenant to cache GDAP access assignments for

    .PARAMETER QueueId
        The queue ID to update with total tasks (optional)
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory = $true)]
        [string]$TenantFilter,
        [string]$QueueId
    )

    try {
        $TenantId = [string]@(Get-Tenants -TenantFilter $TenantFilter -IncludeErrors)[0].customerId
        $IsPartner = $false
        foreach ($Partner in Get-CIPPPartnerTenantList) {
            if ($TenantId -and $Partner.partnerTenantId -eq $TenantId) { $IsPartner = $true; break }
        }
        if (-not $IsPartner) {
            # The report lists whatever is cached, so a tenant that stopped being a partner must not keep its rows.
            if (Get-CIPPDbItem -TenantFilter $TenantFilter -Type 'GDAPAccessAssignments' -CountsOnly) {
                Add-CIPPDbItem -TenantFilter $TenantFilter -Type 'GDAPAccessAssignments' -Data @() -ClearOnEmpty
            }
            return
        }

        Write-LogMessage -API 'CIPPDBCache' -tenant $TenantFilter -message 'Caching GDAP access assignments' -sev Debug
        try {
            $Listed = @(New-GraphGetRequest -uri "https://graph.microsoft.com/v1.0/tenantRelationships/delegatedAdminRelationships?`$filter=status eq 'active'&`$select=id,customer" -tenantid $TenantFilter)
        } catch {
            # The one tenant of a Single Tenant mode install need not be a partner, so Graph refusing it is not a failure.
            $ModeTable = Get-CIPPTable -TableName 'tenantMode'
            $TenantMode = Get-CIPPAzDataTableEntity @ModeTable -Filter "PartitionKey eq 'Setting' and RowKey eq 'PartnerModeSetting'"
            if ($TenantMode.state -eq 'owntenant') { return }
            throw
        }
        $Relationships = @(foreach ($Relationship in $Listed) {
                if ([string]$Relationship.customer.tenantId -ne $TenantId) { $Relationship }
            })

        $CustomersByGroupRole = @{}
        if ($Relationships.Count -gt 0) {
            $CustomerByRelationship = @{}
            $Requests = foreach ($Relationship in $Relationships) {
                $CustomerByRelationship[[string]$Relationship.id] = [string]$Relationship.customer.tenantId
                @{
                    id     = [string]$Relationship.id
                    method = 'GET'
                    url    = "/tenantRelationships/delegatedAdminRelationships/$($Relationship.id)/accessAssignments"
                }
            }
            foreach ($Response in @(New-GraphBulkRequest -Requests @($Requests) -tenantid $TenantFilter -Version 'v1.0')) {
                if (($Response.status -as [int]) -ge 400 -or $Response.PagingIncomplete) {
                    throw "Request for $($Response.id) failed: $($Response.body.error.message ?? $Response.PagingError ?? $Response.status)"
                }
                foreach ($Assignment in $Response.body.value) {
                    $GroupId = [string]$Assignment.accessContainer.accessContainerId
                    if (-not $GroupId -or $Assignment.status -ne 'active') { continue }
                    if (-not $CustomersByGroupRole[$GroupId]) { $CustomersByGroupRole[$GroupId] = @{} }
                    foreach ($Role in $Assignment.accessDetails.unifiedRoles) {
                        $RoleId = [string]$Role.roleDefinitionId
                        if (-not $RoleId) { continue }
                        if (-not $CustomersByGroupRole[$GroupId][$RoleId]) {
                            $CustomersByGroupRole[$GroupId][$RoleId] = [System.Collections.Generic.HashSet[string]]::new([System.StringComparer]::OrdinalIgnoreCase)
                        }
                        $null = $CustomersByGroupRole[$GroupId][$RoleId].Add($CustomerByRelationship[[string]$Response.id])
                    }
                }
            }
        }

        $Groups = foreach ($GroupId in $CustomersByGroupRole.PSBase.Keys) {
            [PSCustomObject]@{
                id    = $GroupId
                roles = @(foreach ($RoleId in $CustomersByGroupRole[$GroupId].PSBase.Keys) {
                        [PSCustomObject]@{ roleDefinitionId = $RoleId; customerCount = $CustomersByGroupRole[$GroupId][$RoleId].Count }
                    })
            }
        }
        Add-CIPPDbItem -TenantFilter $TenantFilter -Type 'GDAPAccessAssignments' -Data @($Groups) -AddCount -ClearOnEmpty
        Write-LogMessage -API 'CIPPDBCache' -tenant $TenantFilter -message "Cached GDAP access assignments for $(@($Groups).Count) groups" -sev Debug
    } catch {
        Write-LogMessage -API 'CIPPDBCache' -tenant $TenantFilter -message "Failed to cache GDAP access assignments: $($_.Exception.Message)" -sev Error
        # Rethrow so Invoke-CIPPDBCacheCollection counts the type as failed rather than leaving an old count row looking current.
        throw
    }
}
