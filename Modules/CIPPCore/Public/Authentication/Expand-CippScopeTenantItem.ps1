function Expand-CippScopeTenantItem {
    <#
    .SYNOPSIS
        Expand a role's tenant entries to tenant ids, resolving tenant groups to their member tenant ids.

    .DESCRIPTION
        Entries stored against a role are the 'AllTenants' sentinel, a tenant group reference, or a
        tenant named by customerId, by domain, or as a tenant selector object (value = domain,
        addedFields.customerId). Every tenant entry is resolved to its customerId here, so a role
        stored in any of those shapes means the same thing to every access check.

        An entry that names no known tenant grants nothing when allowed. When blocked it keeps its
        raw identifiers, so the block still matches a tenant by customerId or domain. An entry whose
        identifiers point at different tenants is allowed nowhere and blocks all of them.

        A group that cannot be expanded warns and contributes nothing, which is deliberate: the
        alternative - treating an unresolvable group as 'everything' - would widen access on the
        back of a lookup failure.

        Used by Get-CippAccessScopeRule and Test-CippRoleTenantScope for both lists, and by the
        role endpoints to resolve single entries.

    .PARAMETER Items
        The stored AllowedTenants or BlockedTenants entries.

    .PARAMETER Kind
        'allowed' or 'blocked'.

    .PARAMETER Tenants
        Tenants to resolve against. Fetched with Get-Tenants -IncludeErrors, outside any request
        scope, when not given.

    .EXAMPLE
        Expand-CippScopeTenantItem -Items $Permission.BlockedTenants -Kind 'blocked'

    .FUNCTIONALITY
        Internal
    #>
    [CmdletBinding()]
    param(
        $Items,
        [ValidateSet('allowed', 'blocked')]
        [string]$Kind,
        $Tenants
    )

    # A role's scope is cached and shared by every caller, so its entries resolve without this request's scope.
    $SavedTenants = $null
    if ($script:CippAllowedTenantsStorage) { $SavedTenants = $script:CippAllowedTenantsStorage.Value }
    $SavedGroups = $null
    if ($script:CippAllowedGroupsStorage) { $SavedGroups = $script:CippAllowedGroupsStorage.Value }
    $SavedGroupsByTenant = $null
    if ($script:CippGroupsVisibleByTenantStorage) { $SavedGroupsByTenant = $script:CippGroupsVisibleByTenantStorage.Value }
    try {
        if ($script:CippAllowedTenantsStorage) { $script:CippAllowedTenantsStorage.Value = $null }
        if ($script:CippAllowedGroupsStorage) { $script:CippAllowedGroupsStorage.Value = $null }
        if ($script:CippGroupsVisibleByTenantStorage) { $script:CippGroupsVisibleByTenantStorage.Value = $null }
        $Lookup = $null
        foreach ($Item in $Items) {
            if ($null -eq $Item) { continue }
            if ($Item -isnot [string] -and $Item.type -eq 'Group') {
                try {
                    $GroupMembers = Expand-CIPPTenantGroups -TenantFilter @($Item)
                    $GroupMembers | ForEach-Object { $_.addedFields.customerId }
                } catch {
                    Write-Warning "Failed to expand $Kind tenant group '$($Item.label)': $($_.Exception.Message)"
                }
                continue
            }
            if ($Item -is [string] -and $Item -eq 'AllTenants') {
                $Item
                continue
            }

            if ($null -eq $Lookup) {
                if ($PSBoundParameters.ContainsKey('Tenants')) {
                    $Lookup = Get-CIPPTenantLookup -Tenants @($Tenants)
                } else {
                    $Lookup = Get-CIPPTenantLookup -Tenants @(Get-Tenants -IncludeErrors)
                }
            }

            $Identifiers = @(if ($Item -is [string]) { $Item } else { $Item.addedFields.customerId; $Item.value; $Item.addedFields.defaultDomainName }).Where({ -not [string]::IsNullOrWhiteSpace("$_") }).ForEach({ "$_" })
            $CustomerIds = @($Identifiers.ForEach({ if ($Lookup.ContainsKey($_)) { $Lookup[$_].customerId } }) | Select-Object -Unique)

            if ($Kind -eq 'blocked') {
                $CustomerIds
                $Identifiers
            } elseif ($CustomerIds.Count -eq 1) {
                $CustomerIds[0]
            } else {
                Write-Information "Allowed tenant entry '$($Identifiers -join ', ')' does not name exactly one known tenant and grants nothing"
            }
        }
    } finally {
        if ($script:CippAllowedTenantsStorage) { $script:CippAllowedTenantsStorage.Value = $SavedTenants }
        if ($script:CippAllowedGroupsStorage) { $script:CippAllowedGroupsStorage.Value = $SavedGroups }
        if ($script:CippGroupsVisibleByTenantStorage) { $script:CippGroupsVisibleByTenantStorage.Value = $SavedGroupsByTenant }
    }
}
