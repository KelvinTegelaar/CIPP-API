function Assert-CippTenantAccess {
    <#
    .SYNOPSIS
        Refuses the request unless the caller's roles cover every tenant or tenant group it will act on.
    .DESCRIPTION
        For AnyTenant endpoints whose targets come from somewhere the dispatcher does not check, such as a
        tenant selector list. Runs the dispatcher's per-role decision on those targets against the full
        tenant and group lists, and throws an UnauthorizedAccessException carrying the standard message,
        which Get-CippErrorStatusCode turns into a 403.
    .PARAMETER TenantFilter
        Tenant domains, customerIds, 'AllTenants', or tenant selector objects ({ value; label; type }).
    .PARAMETER RequiredPermission
        Permission the covering role must hold, when the action needs more than the endpoint's own.
    .FUNCTIONALITY
        Internal
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)]$Request,
        [AllowNull()][AllowEmptyCollection()]$TenantFilter,
        [string]$RequiredPermission
    )
    # The request scope hides tenants and groups outside the caller's access; the decision needs them to see blocks.
    # Plain assignments: an if-expression unwraps an empty (restricted) scope to $null, which reads as unrestricted.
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
        $null = Test-CIPPAccess -Request $Request -TenantFilter $TenantFilter -RequiredPermission $RequiredPermission
    } catch {
        throw [System.UnauthorizedAccessException]::new($_.Exception.Message)
    } finally {
        if ($script:CippAllowedTenantsStorage) { $script:CippAllowedTenantsStorage.Value = $SavedTenants }
        if ($script:CippAllowedGroupsStorage) { $script:CippAllowedGroupsStorage.Value = $SavedGroups }
        if ($script:CippGroupsVisibleByTenantStorage) { $script:CippGroupsVisibleByTenantStorage.Value = $SavedGroupsByTenant }
    }
}
