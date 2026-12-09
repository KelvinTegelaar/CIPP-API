function Get-CIPPRolePermissions {
    <#
    .SYNOPSIS
        Get the permissions associated with a role.
    .DESCRIPTION
        Roles are canonically defined by PermissionRules ({Include, Exclude} -like glob
        arrays, same semantics as base roles in cipp-roles.json: exclude wins). Rules are
        expanded against the live permission universe at read time, so wildcard roles
        automatically cover endpoints added in later releases. Rows saved before the rules
        format get behavior-preserving concrete-string rules synthesized in memory; the
        roles list endpoint persists the migration.
    .PARAMETER RoleName
        The role to get the permissions for.
    .EXAMPLE
        Get-CIPPRolePermissions -RoleName 'mycustomrole'
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory = $true)]
        [string]$RoleName
    )

    # Role-level data only, per worker; a role save bumps the version, the expiry is the backstop.
    # The key is case-sensitive, as the table lookup is. Each call gets its own object.
    $Now = [datetime]::UtcNow
    $CacheKey = '{0}|{1}' -f (Get-CippAccessScopeVersion), $RoleName
    if (-not $script:CippRolePermissionCache -or $script:CippRolePermissionCache.Count -gt 200) {
        $script:CippRolePermissionCache = [System.Collections.Generic.Dictionary[string, object]]::new()
    }
    $Cached = $null
    if ($script:CippRolePermissionCache.TryGetValue($CacheKey, [ref]$Cached) -and $Cached.Expires -gt $Now) {
        return [PSCustomObject]$Cached.Role
    }

    $Table = Get-CippTable -tablename 'CustomRoles'
    $Filter = "RowKey eq '$(ConvertTo-CIPPODataFilterValue -Value $RoleName)'"
    $Role = Get-CIPPAzDataTableEntity @Table -Filter $Filter
    if ($Role) {
        $Rules = $null
        if ($Role.PSObject.Properties.Name -contains 'PermissionRules' -and ![string]::IsNullOrWhiteSpace($Role.PermissionRules)) {
            try {
                $Rules = $Role.PermissionRules | ConvertFrom-Json
            } catch {
                Write-Warning "Unable to parse permission rules for role '$RoleName': $($_.Exception.Message)"
            }
        }
        if (!$Rules -or @($Rules.Include).Count -eq 0) {
            $Rules = ConvertTo-CippPermissionRules -Permissions $Role.Permissions
        }

        $Permissions = $null
        try {
            $Universe = Get-CippHttpPermissions
            if (@($Universe).Count -gt 0) {
                $Expanded = [System.Collections.Generic.List[string]]::new()
                foreach ($Permission in $Universe) {
                    $Allowed = $false
                    # ReadWrite implies Read: a rule that grants X.ReadWrite also grants the
                    # corresponding X.Read. Some objects only ever declare a .Read endpoint
                    # (e.g. Endpoint.Device), so a role granted the .ReadWrite variant would
                    # otherwise match nothing in the universe and silently lose all access.
                    $ReadCounterpart = if ($Permission -match '\.Read$') {
                        $Permission -replace '\.Read$', '.ReadWrite'
                    } else {
                        $null
                    }
                    foreach ($Include in $Rules.Include) {
                        if ($Permission -like $Include -or ($ReadCounterpart -and $ReadCounterpart -like $Include)) {
                            $Allowed = $true
                            break
                        }
                    }
                    if ($Allowed) {
                        foreach ($Exclude in $Rules.Exclude) {
                            if ($Permission -like $Exclude) { $Allowed = $false; break }
                        }
                    }
                    if ($Allowed) { $Expanded.Add($Permission) }
                }
                $Permissions = $Expanded
            }
        } catch {
            Write-Warning "Unable to expand permission rules for role '$RoleName': $($_.Exception.Message)"
        }
        if ($null -eq $Permissions) {
            # Universe unavailable: fall back to the stored snapshot rather than emptying
            # the role. Never expand wildcards without a universe to bound them.
            $Permissions = if (![string]::IsNullOrWhiteSpace($Role.Permissions)) {
                ($Role.Permissions | ConvertFrom-Json).PSObject.Properties.Value | Where-Object { $_ -notmatch '\.None$' }
            } else {
                @()
            }
        }

        $AllowedTenants = if ($Role.AllowedTenants) { $Role.AllowedTenants | ConvertFrom-Json } else { @() }
        $BlockedTenants = if ($Role.BlockedTenants) { $Role.BlockedTenants | ConvertFrom-Json } else { @() }
        $BlockedEndpoints = if ($Role.BlockedEndpoints) { $Role.BlockedEndpoints | ConvertFrom-Json } else { @() }
        $Result = [ordered]@{
            Role             = $Role.RowKey
            Permissions      = @($Permissions)
            PermissionRules  = $Rules
            AllowedTenants   = @($AllowedTenants)
            BlockedTenants   = @($BlockedTenants)
            BlockedEndpoints = @($BlockedEndpoints)
            BlockAllTenants  = [bool]$Role.BlockAllTenants
            BlockTenantGroups = [bool]$Role.BlockTenantGroups
        }
        # An expansion against an incomplete permission list is served but never kept
        if ($Permissions -is [System.Collections.Generic.List[string]] -and (Test-CippHttpPermissionUniverse -Permissions $Universe)) {
            $script:CippRolePermissionCache[$CacheKey] = @{ Role = $Result; Expires = $Now.AddMinutes(5) }
        }
        [PSCustomObject]$Result
    } else {
        throw "Role $RoleName not found."
    }
}
