
function Get-AuthorisedRequest {
    <#
    .FUNCTIONALITY
    Internal
    #>
    [CmdletBinding()]
    param(
        [string]$TenantID,
        [string]$Uri
    )
    $TaskTenant = if ($script:CippScheduledTaskTenantStorage) { $script:CippScheduledTaskTenantStorage.Value }
    # A task for one customer tenant never acts as the partner tenant, except for Lighthouse reads and Partner Center
    # calls for its own tenant.
    $TaskPartnerCall = $TaskTenant -and (-not $TenantID -or $TenantID -eq $env:TenantID)
    if ($TaskPartnerCall -and -not $Uri) { return $false }
    $Exempt = $false
    if ($Uri) {
        # Partner-level exemptions match the parsed host and path, so anything that could disguise either is refused.
        $Parsed = $null
        if ($Uri.Contains('#') -or $Uri.Split('?')[0] -match '\\|%2e|/\.\.?(/|$)' -or -not [uri]::TryCreate($Uri, [UriKind]::Absolute, [ref]$Parsed)) { return $false }
        $Path = $Parsed.AbsolutePath
        $Exempt = $Parsed.Scheme -eq 'https' -and $(switch ($Parsed.Authority) {
                'graph.microsoft.com' { $Path -match '^/beta/contracts(/|$)|^/v1\.0/me/sendMail$|^/(v1\.0|beta)/(tenantRelationships|security/partner)/|^/(v1\.0|beta)/organization$' }
                # Device batch status URLs are built from a Location header that can add a second slash.
                'api.partnercenter.microsoft.com' { $Path -match '^/v1/+customers/([^/]*)' }
                default { $false }
            })
        if ($TaskPartnerCall) { return [bool]($Exempt -and ($Path -match '^/(v1\.0|beta)/tenantRelationships/managedTenants/' -or ($Parsed.Authority -eq 'api.partnercenter.microsoft.com' -and $Matches[1] -eq $TaskTenant))) }
    }
    $Restricted = $script:CippAllowedTenantsStorage -and $null -ne $script:CippAllowedTenantsStorage.Value
    # Callers that default the tenant pass the partner tenant's id: for a restricted caller without it, that is no tenant.
    if ($Restricted -and $TenantID -eq $env:TenantID -and $script:CippAllowedTenantsStorage.Value -notcontains $TenantID) { $TenantID = $null }
    if (!$TenantID) {
        # A tenant-restricted caller never acts as the partner tenant, except for Lighthouse reads (the caller filters
        # them to its tenants) and Partner Center calls for a customer in its scope.
        if ($Restricted) {
            return [bool]($Exempt -and ($Path -match '^/(v1\.0|beta)/tenantRelationships/managedTenants/' -or ($Parsed.Authority -eq 'api.partnercenter.microsoft.com' -and $script:CippAllowedTenantsStorage.Value -contains $Matches[1])))
        }
        $TenantID = $env:TenantID
    }

    if ($Exempt -and -not $TaskTenant) {
        return $true
    }
    # Every Graph and Exchange call lands here, so an allowed tenant is remembered. Initialize-CippRequestContext clears
    # the memo per request, a change of tenant scope (Assert-CippTenantAccess swaps it briefly) starts a new one, and it
    # expires after 60 s because background workers keep $script: between tasks.
    $Scope = if ($script:CippAllowedTenantsStorage) { $script:CippAllowedTenantsStorage.Value }
    $Now = [datetime]::UtcNow
    if (-not $script:CippAuthorisedTenantMemo -or $script:CippAuthorisedTenantMemo.Expires -lt $Now -or -not [object]::ReferenceEquals($script:CippAuthorisedTenantMemo.Scope, $Scope) -or $script:CippAuthorisedTenantMemo.TaskTenant -ne $TaskTenant) {
        $script:CippAuthorisedTenantMemo = @{ Scope = $Scope; TaskTenant = $TaskTenant; Expires = $Now.AddSeconds(60); Tenants = [System.Collections.Generic.HashSet[string]]::new([System.StringComparer]::OrdinalIgnoreCase) }
    }
    if ($script:CippAuthorisedTenantMemo.Tenants.Contains($TenantID)) { return $true }

    if (@(Get-Tenants -IncludeErrors -TenantFilter $TenantID).Where({ $_.Excluded -eq $false -and (-not $TaskTenant -or $_.customerId -eq $TaskTenant) })) {
        [void]$script:CippAuthorisedTenantMemo.Tenants.Add($TenantID)
        return $true
    }
    return $false
}
