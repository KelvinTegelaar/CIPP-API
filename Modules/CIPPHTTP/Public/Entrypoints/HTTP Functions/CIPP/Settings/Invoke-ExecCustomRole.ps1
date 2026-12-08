function Invoke-ExecCustomRole {
    <#
    .FUNCTIONALITY
        Entrypoint
    .ROLE
        CIPP.SuperAdmin.ReadWrite
    #>
    [CmdletBinding()]
    param($Request, $TriggerMetadata)

    $Table = Get-CippTable -tablename 'CustomRoles'
    $AccessRoleGroupTable = Get-CippTable -tablename 'AccessRoleGroups'
    $AccessIPRangeTable = Get-CippTable -tablename 'AccessIPRanges'
    # PartitionKey = tenant id, RowKey = role: CRAFT grants the role to a user whose token from that tenant carries it as an app role
    $AppRoleTable = Get-CippTable -tablename 'allowedAppRoles'
    $Action = $Request.Query.Action ?? $Request.Body.Action

    $CippRolesJson = Join-Path -Path $env:CIPPRootPath -ChildPath 'Config\cipp-roles.json'
    if (Test-Path $CippRolesJson) {
        $DefaultRoles = [System.IO.File]::ReadAllText($CippRolesJson) | ConvertFrom-Json
    } else {
        throw "Could not find $CippRolesJson"
    }

    $BlockedRoles = @('anonymous', 'authenticated')

    if ($Request.Body.RoleName -in $BlockedRoles) {
        throw "Role name $($Request.Body.RoleName) cannot be used"
    }

    # Set when an action changes which Entra group maps to a role - that invalidates every
    # user's cached role resolution, not just the scope rules.
    $AccessGroupChanged = $false
    $StatusCode = [HttpStatusCode]::OK

    switch ($Action) {
        'AddUpdate' {
            # Tenant entries are stored as customerIds and groups as {type, value, label}; a role naming
            # an unknown tenant or group is refused before anything is written.
            $RoleTenantEntries = @{}
            if ($Request.Body.RoleName -notin $DefaultRoles.PSObject.Properties.Name) {
                $TenantList = Get-Tenants -IncludeErrors
                $TenantGroups = @(Get-TenantGroups)
                $Unresolved = [System.Collections.Generic.List[string]]::new()
                foreach ($Field in @('AllowedTenants', 'BlockedTenants')) {
                    $Entries = [System.Collections.Generic.List[object]]::new()
                    foreach ($Entry in @($Request.Body.$Field)) {
                        if ($null -eq $Entry) { continue }
                        if ($Entry -isnot [string] -and $Entry.type -eq 'Group') {
                            $Group = $TenantGroups.Where({ $_.Id -eq $Entry.value }, 'First')[0]
                            if ($Group) {
                                $Entries.Add([PSCustomObject]@{ type = 'Group'; value = $Group.Id; label = $Entry.label ?? $Group.Name })
                            } else {
                                $Unresolved.Add("$($Field): tenant group '$($Entry.label ?? $Entry.value)'")
                            }
                        } elseif ($Entry -is [string] -and $Entry -eq 'AllTenants') {
                            if ($Field -eq 'AllowedTenants') { $Entries.Add('AllTenants') } else { $Unresolved.Add("$($Field): 'AllTenants'") }
                        } else {
                            $TenantId = @(Expand-CippScopeTenantItem -Items @($Entry) -Kind 'allowed' -Tenants $TenantList)[0]
                            if ($TenantId) {
                                if ($Entries -notcontains $TenantId) { $Entries.Add($TenantId) }
                            } else {
                                $Unresolved.Add("$($Field): '$(if ($Entry -is [string]) { $Entry } else { $Entry.label ?? $Entry.value ?? ($Entry | ConvertTo-Json -Compress -Depth 3) })'")
                            }
                        }
                    }
                    $RoleTenantEntries[$Field] = $Entries
                }
                if ($Unresolved.Count -gt 0) {
                    $StatusCode = [HttpStatusCode]::BadRequest
                    $Body = @{ Results = "Custom role $($Request.Body.RoleName) was not saved. These entries match no known tenant or tenant group: $($Unresolved -join '; ')" }
                    break
                }
            }
            try {
                $Results = [System.Collections.Generic.List[string]]::new()
                Write-LogMessage -headers $Request.Headers -API 'ExecCustomRole' -message "Saved custom role $($Request.Body.RoleName)" -Sev 'Info'

                # Process IP Range if provided (but not for superadmin to prevent lockout)
                if ($Request.Body.IpRange -and $Request.Body.RoleName -ne 'superadmin') {
                    $IpRange = [System.Collections.Generic.List[string]]::new()
                    $regexPattern = '^(?:(?:[0-9]{1,3}\.){3}[0-9]{1,3}(?:/\d{1,2})?|(?:[0-9A-Fa-f]{1,4}:){1,7}[0-9A-Fa-f]{1,4}(?:/\d{1,3})?)$'
                    foreach ($IP in @($Request.Body.IpRange)) {
                        if ($IP -match $regexPattern) {
                            $IpRange.Add($IP)
                        }
                    }
                } else {
                    $IpRange = @()
                }

                if ($Request.Body.RoleName -notin $DefaultRoles.PSObject.Properties.Name) {
                    # PermissionRules ({Include, Exclude} -like globs) is the canonical
                    # format; older clients that only send the flat map get concrete-string
                    # rules synthesized from it. Invalid patterns are dropped, not saved.
                    $PermissionRules = $null
                    if ($Request.Body.PermissionRules) {
                        $PatternRegex = '^[A-Za-z0-9*]+(\.[A-Za-z0-9*]+){0,2}$'
                        $Include = [System.Collections.Generic.List[string]]::new()
                        $Exclude = [System.Collections.Generic.List[string]]::new()
                        foreach ($Pattern in @($Request.Body.PermissionRules.Include)) {
                            if ($Pattern -is [string] -and $Pattern -match $PatternRegex) {
                                if ($Include -notcontains $Pattern) { $Include.Add($Pattern) }
                            } elseif ($Pattern) {
                                $Results.Add("Ignored invalid include pattern '$Pattern'")
                            }
                        }
                        foreach ($Pattern in @($Request.Body.PermissionRules.Exclude)) {
                            if ($Pattern -is [string] -and $Pattern -match $PatternRegex) {
                                if ($Exclude -notcontains $Pattern) { $Exclude.Add($Pattern) }
                            } elseif ($Pattern) {
                                $Results.Add("Ignored invalid exclude pattern '$Pattern'")
                            }
                        }
                        if ($Include.Count -gt 0) {
                            $PermissionRules = [PSCustomObject]@{
                                Include = @($Include)
                                Exclude = @($Exclude)
                            }
                        }
                    }
                    if (!$PermissionRules) {
                        $PermissionRules = ConvertTo-CippPermissionRules -Permissions $Request.Body.Permissions
                    }
                    $Role = @{
                        'PartitionKey'         = 'CustomRoles'
                        'RowKey'               = "$($Request.Body.RoleName.ToLower())"
                        'Permissions'          = "$($Request.Body.Permissions | ConvertTo-Json -Compress)"
                        'PermissionRules'      = "$($PermissionRules | ConvertTo-Json -Compress -Depth 5)"
                        'AllowedTenants'       = ConvertTo-Json -InputObject @($RoleTenantEntries.AllowedTenants) -Compress -Depth 5
                        'BlockedTenants'       = ConvertTo-Json -InputObject @($RoleTenantEntries.BlockedTenants) -Compress -Depth 5
                        'BlockedEndpoints'     = "$($Request.Body.BlockedEndpoints | ConvertTo-Json -Compress)"
                        'BlockAllTenants'      = [bool]$Request.Body.BlockAllTenants
                        'BlockTenantGroups'    = [bool]$Request.Body.BlockTenantGroups
                        'AllowedRolesTemplate' = "$($Request.Body.AllowedRolesTemplate | ConvertTo-Json -Compress)"
                    }
                    Add-CIPPAzDataTableEntity @Table -Entity $Role -Force | Out-Null
                    $Results.Add("Custom role $($Request.Body.RoleName) saved")
                }
                if ($Request.Body.RoleName -eq 'superadmin' -and $Request.Body.IpRange) {
                    $Results.Add('Note: IP restrictions are not allowed on the superadmin role to prevent lockout issues.')
                }
                # Store IP ranges in separate table (works for both custom and default roles)
                if ($IpRange.Count -gt 0 -and $Request.Body.RoleName -ne 'superadmin') {
                    $IPRangeEntity = @{
                        'PartitionKey' = 'AccessIPRanges'
                        'RowKey'       = "$($Request.Body.RoleName.ToLower())"
                        'IPRanges'     = "$(@($IpRange) | ConvertTo-Json -Compress)"
                    }
                    Add-CIPPAzDataTableEntity @AccessIPRangeTable -Entity $IPRangeEntity -Force | Out-Null
                    $Results.Add("IP ranges configured for '$($Request.Body.RoleName)' role.")
                } else {
                    # Remove IP ranges if none provided or role is superadmin
                    $ExistingIPRange = Get-CIPPAzDataTableEntity @AccessIPRangeTable -Filter "RowKey eq '$(ConvertTo-CIPPODataFilterValue -Value ($Request.Body.RoleName.ToLower()))'"
                    if ($ExistingIPRange) {
                        Remove-CIPPAzDataTableEntity -Force @AccessIPRangeTable -Entity $ExistingIPRange
                        if ($Request.Body.RoleName -ne 'superadmin') {
                            $Results.Add("IP ranges removed from '$($Request.Body.RoleName)' role.")
                        }
                    }
                }
                $RoleKey = $Request.Body.RoleName.ToLower()
                $AppRoleTenants = @(foreach ($Tenant in @($Request.Body.AppRoleTenants)) {
                        $TenantId = [string]($Tenant.value ?? $Tenant)
                        if ($TenantId -as [guid]) {
                            $TenantId.ToLower()
                        } elseif ($TenantId) {
                            $Results.Add("Ignored app role tenant '$TenantId': not a tenant ID")
                        }
                    })
                $ExistingAppRoleRows = @(Get-CIPPAzDataTableEntity @AppRoleTable -Filter "RowKey eq '$(ConvertTo-CIPPODataFilterValue -Value $RoleKey)'").Where({ $_ })
                foreach ($Row in $ExistingAppRoleRows) {
                    if ($AppRoleTenants -notcontains $Row.PartitionKey) {
                        Remove-CIPPAzDataTableEntity -Force @AppRoleTable -Entity $Row
                        $AccessGroupChanged = $true
                    }
                }
                foreach ($TenantId in $AppRoleTenants) {
                    if (@($ExistingAppRoleRows.PartitionKey) -notcontains $TenantId) {
                        Add-CIPPAzDataTableEntity @AppRoleTable -Entity @{ PartitionKey = $TenantId; RowKey = $RoleKey } -Force | Out-Null
                        $AccessGroupChanged = $true
                    }
                }
                if ($AppRoleTenants.Count -gt 0) {
                    # The role must exist as an app role on the SSO app registration before any tenant can assign it
                    $SSOAppId = [Environment]::GetEnvironmentVariable('WEBSITE_AUTH_CLIENT_ID')
                    try {
                        if (-not $SSOAppId) { throw 'no SSO app is configured on this instance' }
                        $SSOApp = New-GraphGetRequest -uri "https://graph.microsoft.com/v1.0/applications(appId='$SSOAppId')?`$select=id,appRoles" -NoAuthCheck $true -AsApp $true
                        if (@($SSOApp.appRoles.value) -notcontains $RoleKey) {
                            $AppRoles = @(
                                @($SSOApp.appRoles)
                                @{ id = [guid]::NewGuid().ToString(); allowedMemberTypes = @('User'); displayName = "CIPP $RoleKey"; description = "Grants the CIPP role '$RoleKey'"; value = $RoleKey; isEnabled = $true }
                            )
                            $null = New-GraphPOSTRequest -uri "https://graph.microsoft.com/v1.0/applications/$($SSOApp.id)" -body (ConvertTo-Json -Depth 5 -Compress -InputObject @{ appRoles = $AppRoles }) -type PATCH -NoAuthCheck $true -AsApp $true
                            $Results.Add("App role '$RoleKey' added to the SSO app registration.")
                        }
                    } catch {
                        $Results.Add("Could not add app role '$RoleKey' to the SSO app registration ($($_.Exception.Message)). Add an app role with the value '$RoleKey' to it manually.")
                    }
                    $Results.Add("Users assigned the '$RoleKey' app role in tenant(s) $($AppRoleTenants -join ', ') receive this role.")
                    $SignInTenants = [Environment]::GetEnvironmentVariable('WEBSITE_AUTH_AAD_ALLOWED_TENANTS')
                    if ($SignInTenants) {
                        $Blocked = @($AppRoleTenants.Where({ ($SignInTenants -split ',') -notcontains $_ }))
                        if ($Blocked.Count -gt 0) {
                            $Results.Add("Tenant(s) $($Blocked -join ', ') cannot sign in until they are added to the restricted multi-tenant list in the SSO settings.")
                        }
                    }
                }
                if ($Request.Body.EntraGroup) {
                    $ExistingRoleGroup = Get-CIPPAzDataTableEntity @AccessRoleGroupTable -Filter "PartitionKey eq 'AccessRoleGroups' and RowKey eq '$(ConvertTo-CIPPODataFilterValue -Value ($Request.Body.RoleName.ToLower()))'"
                    $RoleGroup = @{
                        'PartitionKey' = 'AccessRoleGroups'
                        'RowKey'       = "$($Request.Body.RoleName.ToLower())"
                        'GroupId'      = $Request.Body.EntraGroup.value
                        'GroupName'    = $Request.Body.EntraGroup.label
                    }
                    Add-CIPPAzDataTableEntity @AccessRoleGroupTable -Entity $RoleGroup -Force | Out-Null
                    if (!$ExistingRoleGroup -or $ExistingRoleGroup.GroupId -ne $Request.Body.EntraGroup.value) {
                        $AccessGroupChanged = $true
                    }
                    $Results.Add("Security group '$($Request.Body.EntraGroup.label)' assigned to the '$($Request.Body.RoleName)' role.")
                    Write-LogMessage -headers $Request.Headers -API 'ExecCustomRole' -message "Security group '$($Request.Body.EntraGroup.label)' assigned to the '$($Request.Body.RoleName)' role." -Sev 'Info'
                } else {
                    $AccessRoleGroup = Get-CIPPAzDataTableEntity @AccessRoleGroupTable -Filter "RowKey eq '$(ConvertTo-CIPPODataFilterValue -Value $Request.Body.RoleName)'"
                    if ($AccessRoleGroup) {
                        Remove-CIPPAzDataTableEntity -Force @AccessRoleGroupTable -Entity $AccessRoleGroup
                        $AccessGroupChanged = $true
                        $Results.Add("Security group '$($AccessRoleGroup.GroupName)' removed from the '$($Request.Body.RoleName)' role.")
                        Write-LogMessage -headers $Request.Headers -API 'ExecCustomRole' -message "Security group '$($AccessRoleGroup.GroupName)' removed from the '$($Request.Body.RoleName)' role." -Sev 'Info'
                    }
                }
                $Body = @{Results = $Results }
            } catch {
                Write-Warning "Failed to save custom role $($Request.Body.RoleName): $($_.Exception.Message)"
                Write-Warning $_.InvocationInfo.PositionMessage
                Write-LogMessage -headers $Request.Headers -API 'ExecCustomRole' -tenant 'Global' -message "Failed to save custom role $($Request.Body.RoleName): $($_.Exception.Message)" -Sev 'Error' -LogData (Get-CippException -Exception $_)
                $Body = @{Results = "Failed to save custom role $($Request.Body.RoleName)" }
            }
        }
        'Clone' {
            try {
                if ($Request.Body.NewRoleName -in $DefaultRoles.PSObject.Properties.Name) {
                    throw "Role name $($Request.Body.NewRoleName) cannot be used"
                }
                $ExistingRole = Get-CIPPAzDataTableEntity @Table -Filter "RowKey eq '$(ConvertTo-CIPPODataFilterValue -Value ($Request.Body.RoleName.ToLower()))'"
                if (!$ExistingRole) {
                    throw "Role $($Request.Body.RoleName) not found"
                }

                if ($ExistingRole.RowKey -eq $Request.Body.NewRoleName.ToLower()) {
                    throw 'New role name cannot be the same as the existing role name'
                }

                $NewRoleTest = Get-CIPPAzDataTableEntity @Table -Filter "RowKey eq '$(ConvertTo-CIPPODataFilterValue -Value ($Request.Body.NewRoleName.ToLower()))'"
                if ($NewRoleTest) {
                    throw "Role name $($Request.Body.NewRoleName) already exists"
                }

                $NewRole = @{
                    'PartitionKey'         = 'CustomRoles'
                    'RowKey'               = "$($Request.Body.NewRoleName.ToLower())"
                    'Permissions'          = $ExistingRole.Permissions
                    'PermissionRules'      = "$($ExistingRole.PermissionRules)"
                    'AllowedTenants'       = $ExistingRole.AllowedTenants
                    'BlockedTenants'       = $ExistingRole.BlockedTenants
                    'BlockedEndpoints'     = $ExistingRole.BlockedEndpoints
                    'BlockAllTenants'      = [bool]$ExistingRole.BlockAllTenants
                    'BlockTenantGroups'    = [bool]$ExistingRole.BlockTenantGroups
                    'AllowedRolesTemplate' = $ExistingRole.AllowedRolesTemplate
                }
                Add-CIPPAzDataTableEntity @Table -Entity $NewRole -Force | Out-Null
                # Clone IP ranges if they exist
                $ExistingIPRange = Get-CIPPAzDataTableEntity @AccessIPRangeTable -Filter "RowKey eq '$(ConvertTo-CIPPODataFilterValue -Value ($Request.Body.RoleName.ToLower()))'"
                if ($ExistingIPRange) {
                    $NewIPRangeEntity = @{
                        'PartitionKey' = 'AccessIPRanges'
                        'RowKey'       = "$($Request.Body.NewRoleName.ToLower())"
                        'IPRanges'     = $ExistingIPRange.IPRanges
                    }
                    Add-CIPPAzDataTableEntity @AccessIPRangeTable -Entity $NewIPRangeEntity -Force | Out-Null
                }
                $Body = @{Results = "Custom role '$($Request.Body.NewRoleName)' cloned from '$($Request.Body.RoleName)'" }
                Write-LogMessage -headers $Request.Headers -API 'ExecCustomRole' -message "Cloned custom role $($Request.Body.RoleName) to $($Request.Body.NewRoleName)" -Sev 'Info'
            } catch {
                Write-Warning "Failed to clone custom role $($Request.Body.RoleName): $($_.Exception.Message)"
                Write-Warning $_.InvocationInfo.PositionMessage
                Write-LogMessage -headers $Request.Headers -API 'ExecCustomRole' -tenant 'Global' -message "Failed to clone custom role $($Request.Body.RoleName): $($_.Exception.Message)" -Sev 'Error' -LogData (Get-CippException -Exception $_)
                $Body = @{Results = "Failed to clone custom role $($Request.Body.RoleName)" }
            }
        }
        'Delete' {
            Write-Information "Deleting custom role $($Request.Body.RoleName)"
            $Role = Get-CIPPAzDataTableEntity @Table -Filter "RowKey eq '$(ConvertTo-CIPPODataFilterValue -Value $Request.Body.RoleName)'" -Property RowKey, PartitionKey
            Remove-CIPPAzDataTableEntity -Force @Table -Entity $Role
            $AccessRoleGroup = Get-CIPPAzDataTableEntity @AccessRoleGroupTable -Filter "PartitionKey eq 'AccessRoleGroups' and RowKey eq '$(ConvertTo-CIPPODataFilterValue -Value $Request.Body.RoleName)'"
            if ($AccessRoleGroup) {
                Remove-CIPPAzDataTableEntity -Force @AccessRoleGroupTable -Entity $AccessRoleGroup
                $AccessGroupChanged = $true
            }
            $AccessIPRange = Get-CIPPAzDataTableEntity @AccessIPRangeTable -Filter "PartitionKey eq 'AccessIPRanges' and RowKey eq '$(ConvertTo-CIPPODataFilterValue -Value $Request.Body.RoleName)'"
            if ($AccessIPRange) {
                Remove-CIPPAzDataTableEntity -Force @AccessIPRangeTable -Entity $AccessIPRange
            }
            foreach ($Row in @(Get-CIPPAzDataTableEntity @AppRoleTable -Filter "RowKey eq '$(ConvertTo-CIPPODataFilterValue -Value $Request.Body.RoleName.ToLower())'").Where({ $_ })) {
                Remove-CIPPAzDataTableEntity -Force @AppRoleTable -Entity $Row
                $AccessGroupChanged = $true
            }
            $Body = @{Results = 'Custom role deleted' }
            Write-LogMessage -headers $Request.Headers -API 'ExecCustomRole' -message "Deleted custom role $($Request.Body.RoleName)" -Sev 'Info'
        }
        'ListEntraGroups' {
            $Groups = New-GraphGetRequest -uri 'https://graph.microsoft.com/beta/groups?$filter=securityEnabled eq true' -tenantid $env:TenantID -NoAuthCheck $true
            $Body = @{
                Results  = @($Groups)
                Metadata = @{
                    GroupCount = $Groups.Count
                }
            }
        }
        default {
            # Built-in roles are listed even with no custom roles, so the role form never loads one without its mappings
            $Body = @(Get-CIPPAzDataTableEntity @Table | Sort-Object -Property RowKey)
            $EntraRoleGroups = Get-CIPPAzDataTableEntity @AccessRoleGroupTable
            $AccessIPRanges = Get-CIPPAzDataTableEntity @AccessIPRangeTable
            $AppRoleRows = @(Get-CIPPAzDataTableEntity @AppRoleTable)
            # One-time migration: rows saved before the rules format gain concrete-string
            # rules (behavior-preserving, Include = explicit values). Runs here because
            # this superadmin-only list action is hit whenever roles are managed.
            foreach ($Role in $Body) {
                if ($Role.PSObject.Properties.Name -notcontains 'PermissionRules' -or [string]::IsNullOrWhiteSpace($Role.PermissionRules)) {
                    try {
                        $RulesJson = ConvertTo-CippPermissionRules -Permissions $Role.Permissions | ConvertTo-Json -Compress -Depth 5
                        if ($Role.PSObject.Properties.Name -contains 'PermissionRules') {
                            $Role.PermissionRules = $RulesJson
                        } else {
                            $Role | Add-Member -NotePropertyName PermissionRules -NotePropertyValue $RulesJson
                        }
                        Add-CIPPAzDataTableEntity @Table -Entity $Role -Force | Out-Null
                        Write-LogMessage -headers $Request.Headers -API 'ExecCustomRole' -message "Migrated custom role $($Role.RowKey) to permission rules format" -Sev 'Info'
                    } catch {
                        Write-Warning "Failed to migrate custom role $($Role.RowKey) to permission rules: $($_.Exception.Message)"
                        Write-LogMessage -headers $Request.Headers -API 'ExecCustomRole' -tenant 'Global' -message "Failed to migrate custom role $($Role.RowKey) to permission rules: $($_.Exception.Message)" -Sev 'Error' -LogData (Get-CippException -Exception $_)
                    }
                }
            }
            $TenantList = Get-Tenants -IncludeErrors
            $CustomRoles = foreach ($Role in $Body) {
                try {
                    $Role.Permissions = $Role.Permissions | ConvertFrom-Json
                } catch {
                    $Role.Permissions = @()
                }
                if ($Role.PermissionRules) {
                    try {
                        $Role.PermissionRules = $Role.PermissionRules | ConvertFrom-Json
                    } catch {
                        $Role.PermissionRules = $null
                    }
                } else {
                    $Role | Add-Member -NotePropertyName PermissionRules -NotePropertyValue $null -Force
                }
                if ($Role.AllowedTenants) {
                    try {
                        # Legacy domain and object entries are handed to the editor as customerIds, which it can display
                        $Role.AllowedTenants = @(foreach ($Entry in @($Role.AllowedTenants | ConvertFrom-Json)) {
                                if ($Entry -isnot [string] -and $Entry.type -eq 'Group') { $Entry; continue }
                                @(Expand-CippScopeTenantItem -Items @($Entry) -Kind 'allowed' -Tenants $TenantList)[0] ?? $Entry
                            })
                    } catch {
                        $Role.AllowedTenants = @()
                    }
                } else {
                    $Role | Add-Member -NotePropertyName AllowedTenants -NotePropertyValue @() -Force
                }
                if ($Role.BlockedTenants) {
                    try {
                        # Legacy domain and object entries are handed to the editor as customerIds, which it can display
                        $Role.BlockedTenants = @(foreach ($Entry in @($Role.BlockedTenants | ConvertFrom-Json)) {
                                if ($Entry -isnot [string] -and $Entry.type -eq 'Group') { $Entry; continue }
                                @(Expand-CippScopeTenantItem -Items @($Entry) -Kind 'allowed' -Tenants $TenantList)[0] ?? $Entry
                            })
                    } catch {
                        $Role.BlockedTenants = @()
                    }
                } else {
                    $Role | Add-Member -NotePropertyName BlockedTenants -NotePropertyValue @() -Force
                }
                if ($Role.BlockedEndpoints) {
                    try {
                        $Role.BlockedEndpoints = @($Role.BlockedEndpoints | ConvertFrom-Json)
                    } catch {
                        $Role.BlockedEndpoints = @()
                    }
                } else {
                    $Role | Add-Member -NotePropertyName BlockedEndpoints -NotePropertyValue @() -Force
                }
                if ($Role.AllowedRolesTemplate) {
                    try {
                        $Role.AllowedRolesTemplate = $Role.AllowedRolesTemplate | ConvertFrom-Json
                    } catch {
                        $Role.AllowedRolesTemplate = $null
                    }
                } else {
                    $Role | Add-Member -NotePropertyName AllowedRolesTemplate -NotePropertyValue $null -Force
                }
                $EntraRoleGroup = $EntraRoleGroups | Where-Object -Property RowKey -EQ $Role.RowKey
                if ($EntraRoleGroup) {
                    $EntraGroup = $EntraRoleGroups | Where-Object -Property RowKey -EQ $Role.RowKey | Select-Object @{Name = 'label'; Expression = { $_.GroupName } }, @{Name = 'value'; Expression = { $_.GroupId } }

                    $Role | Add-Member -NotePropertyName EntraGroup -NotePropertyValue $EntraGroup -Force
                }
                # Load IP ranges from separate table
                $IPRangeEntity = $AccessIPRanges | Where-Object -Property RowKey -EQ $Role.RowKey
                if ($IPRangeEntity) {
                    try {
                        $IPRanges = @($IPRangeEntity.IPRanges | ConvertFrom-Json)
                    } catch {
                        $IPRanges = @()
                    }
                    $Role | Add-Member -NotePropertyName IPRange -NotePropertyValue $IPRanges -Force
                } else {
                    $Role | Add-Member -NotePropertyName IPRange -NotePropertyValue @() -Force
                }
                $Role | Add-Member -NotePropertyName AppRoleTenants -NotePropertyValue @(foreach ($Row in $AppRoleRows) { if ($Row.RowKey -eq $Role.RowKey) { $Row.PartitionKey } }) -Force
                $Role
            }
            $DefaultRoles = foreach ($DefaultRole in $DefaultRoles.PSObject.Properties.Name) {
                $Role = @{
                    RowKey           = $DefaultRole
                    Permissions      = $DefaultRoles.$DefaultRole
                    AllowedTenants   = @('AllTenants')
                    BlockedTenants   = @()
                    BlockedEndpoints = @()
                }
                $EntraRoleGroup = $EntraRoleGroups | Where-Object -Property RowKey -EQ $Role.RowKey
                if ($EntraRoleGroup) {
                    $Role.EntraGroup = $EntraRoleGroups | Where-Object -Property RowKey -EQ $Role.RowKey | Select-Object @{Name = 'label'; Expression = { $_.GroupName } }, @{Name = 'value'; Expression = { $_.GroupId } }
                }
                # Load IP ranges from separate table
                $IPRangeEntity = $AccessIPRanges | Where-Object -Property RowKey -EQ $DefaultRole
                if ($IPRangeEntity) {
                    try {
                        $IPRanges = @($IPRangeEntity.IPRanges | ConvertFrom-Json)
                    } catch {
                        $IPRanges = @()
                    }
                    $Role.IPRange = $IPRanges
                } else {
                    $Role.IPRange = @()
                }
                $Role.AppRoleTenants = @(foreach ($Row in $AppRoleRows) { if ($Row.RowKey -eq $DefaultRole) { $Row.PartitionKey } })
                $Role
            }
            $Body = @($DefaultRoles + $CustomRoles)
        }
    }

    # Role definitions feed the access scope rules cached on every worker. Bump the shared version
    # stamp so the change lands within seconds rather than waiting out the rule cache TTL.
    if ($Action -in @('AddUpdate', 'Clone', 'Delete')) {
        Clear-CippAccessScopeCache
    }

    # A group mapping change alters which roles a user resolves to, not just what those roles can
    # see. Drop the cached per-user resolutions and refresh the allowedUsers projection CRAFT
    # authenticates against, so the change applies now instead of when the caches age out.
    if ($AccessGroupChanged) {
        Clear-CippAccessUserCache
        try { Start-UserSyncTimer } catch {}
        try { [Craft.Services.AuthBridge]::InvalidateUsers() } catch {}
    }

    return ([HttpResponseContext]@{
            StatusCode = $StatusCode
            Body       = $Body
        })
}
