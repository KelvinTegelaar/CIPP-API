function Set-CIPPDBCacheExoOrganizationRelationship {
    <#
    .SYNOPSIS
        Caches Exchange Online Organization Relationships

    .PARAMETER TenantFilter
        The tenant to cache organization relationships for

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
        Write-LogMessage -API 'CIPPDBCache' -tenant $TenantFilter -message 'Caching Exchange Organization Relationships' -sev Debug

        $OrganizationRelationships = New-ExoRequest -tenantid $TenantFilter -cmdlet 'Get-OrganizationRelationship'

        if ($OrganizationRelationships) {
            Add-CIPPDbItem -TenantFilter $TenantFilter -Type 'ExoOrganizationRelationship' -Data $OrganizationRelationships -AddCount
            Write-LogMessage -API 'CIPPDBCache' -tenant $TenantFilter -message "Cached $($OrganizationRelationships.Count) Organization Relationships" -sev Debug
        } else {
            # Most tenants have none: write the empty set so tests can tell "none" from "never collected".
            Add-CIPPDbItem -TenantFilter $TenantFilter -Type 'ExoOrganizationRelationship' -Data @() -AddCount -ClearOnEmpty
            Write-LogMessage -API 'CIPPDBCache' -tenant $TenantFilter -message 'Cached 0 Organization Relationships (none found)' -sev Debug
        }
        $OrganizationRelationships = $null

    } catch {
        Write-LogMessage -API 'CIPPDBCache' -tenant $TenantFilter -message "Failed to cache Organization Relationships: $($_.Exception.Message)" -sev Error
    }
}
