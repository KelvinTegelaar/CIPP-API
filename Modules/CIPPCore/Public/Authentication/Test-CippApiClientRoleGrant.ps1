function Test-CippApiClientRoleGrant {
    <#
    .SYNOPSIS
        Validates that the caller of an API client management action is permitted to
        create, modify, reset, or delete an API client holding the supplied role(s).

    .DESCRIPTION
        Prevents privilege escalation through the ApiClients table. The ExecApiClient
        endpoint is gated at CIPP.Extension.ReadWrite (editor-grantable), but the role
        assigned to an API client becomes that client's effective privilege at request
        time (see Test-CIPPAccess). Without this check an editor could mint a client
        with the 'superadmin' role, or reset the secret of an existing superadmin
        client, and escalate.

        A caller may only manage a client whose effective permissions are a subset of
        the caller's own effective permissions. A caller holding any custom role that
        limits tenants or blocks endpoints, the All Tenants view or tenant groups may only
        assign a custom role it holds itself, and that role must block every endpoint the
        caller's other roles block. Superadmins may grant any role. Roles
        are compared by computed permission set (built-in and custom), matching exactly
        how Test-CIPPAccess evaluates an API client (single role, no base-role ceiling).

        The caller's roles are the ones Test-CIPPAccess resolved for this request, for
        a signed-in user and an API client alike. Without them the check refuses.

    .PARAMETER Role
        One or more roles to validate, e.g. the requested new role and the existing
        client's current role, each as the exact name stored on the client. An empty/missing
        role is treated as the runtime 'cipp-api' fallback that Test-CIPPAccess applies to
        roleless clients.

    .OUTPUTS
        [pscustomobject] with Allowed [bool] and Message [string]. Fails closed.

    .FUNCTIONALITY
        Internal
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory = $true)]
        [AllowEmptyCollection()]
        [AllowEmptyString()]
        [string[]]$Role
    )

    function New-Denial {
        param([string]$Message)
        [pscustomobject]@{ Allowed = $false; Message = $Message }
    }

    # The roles Test-CIPPAccess enforced for this request, so the impersonated role when impersonating.
    $CallerRoles = @(foreach ($CallerRole in $script:CippAccessUserContext.Roles) { if ($CallerRole) { $CallerRole } })

    if (-not $CallerRoles -or $CallerRoles.Count -eq 0) {
        return (New-Denial 'Unable to determine your roles; cannot authorize this API client operation.')
    }

    # Superadmin may grant or manage any role.
    if ($CallerRoles -contains 'superadmin') {
        return [pscustomobject]@{ Allowed = $true; Message = $null }
    }

    $DefaultRoles = @('superadmin', 'admin', 'editor', 'readonly')
    $CallerPermissions = @(Get-CippAllowedPermissions -UserRoles $CallerRoles)

    # A client's reach comes from its one role. A caller whose own roles limit tenants or block endpoints
    # may therefore only hand out one of those roles, never a built-in role, which has no limits.
    $CallerCustomRoles = @(if ($CallerRoles -notcontains 'admin') { $CallerRoles.Where({ $DefaultRoles -notcontains $_ -and @('anonymous', 'authenticated') -notcontains $_ }) })
    $CallerRules = [System.Collections.Generic.Dictionary[string, object]]::new([System.StringComparer]::Ordinal)
    try {
        foreach ($CustomRole in $CallerCustomRoles) { $CallerRules[$CustomRole] = Get-CIPPRolePermissions -RoleName $CustomRole }
    } catch {
        return (New-Denial "Unable to resolve the limits of your roles for authorization: $($_.Exception.Message)")
    }
    $CallerBlocks = @(foreach ($Rule in $CallerRules.PSBase.Values) { foreach ($Endpoint in $Rule.BlockedEndpoints) { if ($Endpoint) { $Endpoint } } })
    $Restricted = $CallerBlocks.Count -gt 0 -or @($CallerRules.PSBase.Values).Where({ $_.AllowedTenants -notcontains 'AllTenants' -or @($_.BlockedTenants).Count -gt 0 -or $_.BlockAllTenants -or $_.BlockTenantGroups }, 'First').Count -gt 0

    # A roleless client resolves to the 'cipp-api' fallback at request time, so validate against
    # that. Any other role is looked up by its exact stored name, so it is checked as that name.
    $TargetRoles = @(foreach ($RoleName in $Role) { if ($RoleName) { $RoleName } else { 'cipp-api' } })

    foreach ($TargetRole in $TargetRoles) {
        # anonymous/authenticated are SWA placeholder roles, never valid client roles.
        if (@('anonymous', 'authenticated') -contains $TargetRole) {
            return (New-Denial "The role '$TargetRole' cannot be assigned to an API client.")
        }

        if ($Restricted) {
            if (-not $CallerRules.ContainsKey($TargetRole)) {
                return (New-Denial "Your roles limit tenants or block endpoints, so an API client you manage can only hold one of your own custom roles. '$TargetRole' is not one of them.")
            }
            $TargetBlocks = $CallerRules[$TargetRole].BlockedEndpoints
            $MissingBlocks = @($CallerBlocks.Where({ $TargetBlocks -notcontains $_ }) | Sort-Object -Unique)
            if ($MissingBlocks.Count -gt 0) {
                return (New-Denial "The role '$TargetRole' does not block $($MissingBlocks -join ', '), which another of your roles blocks. An API client you manage must keep every endpoint block your roles carry.")
            }
        }

        # Confirm the role exists. 'cipp-api' is an implicit runtime fallback and may
        # legitimately not be present in the CustomRoles table, so it is exempt.
        if ($DefaultRoles -notcontains $TargetRole -and $TargetRole -ne 'cipp-api') {
            try {
                $null = Get-CIPPRolePermissions -RoleName $TargetRole
            } catch {
                return (New-Denial "The role '$TargetRole' does not exist.")
            }
        }

        # Effective permissions a client holding this role would receive, computed the
        # same way Test-CIPPAccess evaluates an API client (single role, no base ceiling).
        $RolePermissions = @(Get-CippAllowedPermissions -UserRoles @($TargetRole))
        $Escalation = @($RolePermissions | Where-Object { $CallerPermissions -notcontains $_ })

        if ($Escalation.Count -gt 0) {
            return (New-Denial "You do not have sufficient permissions to manage an API client with the '$TargetRole' role; it grants permissions beyond your own.")
        }
    }

    return [pscustomobject]@{ Allowed = $true; Message = $null }
}
