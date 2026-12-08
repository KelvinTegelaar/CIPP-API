function Invoke-ListPrivilegeEscalationPaths {
    <#
    .FUNCTIONALITY
        Entrypoint,TenantGroup
    .ROLE
        Identity.Role.Read
    .SYNOPSIS
        List the ways someone can gain privileged Entra access they do not already hold, and who holds privileged roles in customer tenants through GDAP.
    .DESCRIPTION
        Returns one row per privilege escalation path: who can escalate, the privileged roles or permissions they would reach, what they would go through and a plain explanation. Paths covered: owners of a group that holds a privileged role; groups in a role path that are not role-assignable; owners of an app registration whose app holds a privileged role or an application permission the risky permissions catalog rates as privilege escalation; holders of a role the catalog rates as able to take over the tenant (such as Privileged Role Administrator or Application Administrator) who are not Global Administrators; holders of User Administrator or Groups Administrator, only when the tenant has a group in a role path that is not role-assignable, which those roles can add members to; and groups in a partner's or another organisation's tenant that hold such a takeover role, or Global Administrator, here through GDAP. In a partner tenant the members and owners of the groups that hold those roles in customer tenants through GDAP are listed too; GDAP roles that cannot be used to take over a tenant, such as Global Reader, are left out. Each row carries the ids needed to remove the role assignment, the app owner or the group owner or member it describes. Always served from the reporting database cache: sync RolesAndAssignments, Groups, Apps, AppRoleAssignments, PIMGroupEligibilitySchedules and GDAPAccessAssignments to refresh it.
    #>
    [CmdletBinding()]
    param($Request, $TriggerMetadata)

    $APIName = $Request.Params.CIPPEndpoint
    $Headers = $Request.Headers
    $TenantFilter = $Request.Query.tenantFilter
    # Return one row per user, app or group with every path it has in Paths, instead of one row per path.
    $GroupByPrincipal = $Request.Query.GroupByPrincipal -eq $true

    if ([string]::IsNullOrWhiteSpace($TenantFilter)) {
        return ([HttpResponseContext]@{
                StatusCode = [HttpStatusCode]::BadRequest
                Body       = @{ Results = 'tenantFilter is required' }
            })
    }

    try {
        $CountTenant = if ($TenantFilter -eq 'AllTenants') { 'allTenants' } else { $TenantFilter }
        $RolesSyncedAt = @{}
        foreach ($Count in Get-CIPPDbItem -TenantFilter $CountTenant -Type 'RoleAssignments' -CountsOnly) {
            if ($Count.PartitionKey) { $RolesSyncedAt[[string]$Count.PartitionKey] = $Count.Timestamp }
        }
        $GroupsSyncedAt = @{}
        foreach ($Count in Get-CIPPDbItem -TenantFilter $CountTenant -Type 'Groups' -CountsOnly) {
            if ($Count.PartitionKey) { $GroupsSyncedAt[[string]$Count.PartitionKey] = $Count.Timestamp }
        }

        $ReportTenant = $TenantFilter
        if ($TenantFilter -ne 'AllTenants') {
            if ($RolesSyncedAt.PSBase.Count -eq 0) {
                return ([HttpResponseContext]@{
                        StatusCode = [HttpStatusCode]::NotFound
                        Body       = @{ Results = "No role data found in reporting database for $TenantFilter. Sync the report data first." }
                    })
            }
            # The count row's partition is the tenant's default domain, whatever identifier the caller sent.
            $ReportTenant = @($RolesSyncedAt.PSBase.Keys)[0]
        }

        $Catalog = Get-CIPPRiskyPermissionCatalog
        $GlobalAdminId = [string]@(Get-CIPPPrivilegedRoleTemplateIds -Set GlobalAdministrator)[0]
        # User Administrator and Groups Administrator can change the members of any group that is not role-assignable, so they only open a path in a tenant that has such a group in a role path.
        $GroupManagerRoleIds = [System.Collections.Generic.HashSet[string]]::new([string[]]@('fe930be7-5e62-47db-91af-98c3a49a38b1', 'fdd7a751-b60b-444a-984c-02652fe8fa1c'), [System.StringComparer]::OrdinalIgnoreCase)
        # Takeover roles: every role the catalog rates as able to take over the tenant.
        $EscalationRoleIds = [System.Collections.Generic.HashSet[string]]::new([System.StringComparer]::OrdinalIgnoreCase)
        foreach ($CatalogRole in $Catalog.DirectoryRole.GetEnumerator()) {
            if ($CatalogRole.Value.impact -eq 'Critical' -and $CatalogRole.Value.categories -contains 'PrivilegeEscalation') { $null = $EscalationRoleIds.Add([string]$CatalogRole.Key) }
        }
        $TypeNames = @{
            '#microsoft.graph.user'             = 'User'
            '#microsoft.graph.servicePrincipal' = 'ServicePrincipal'
            '#microsoft.graph.group'            = 'Group'
        }

        $Report = {
            param($Tenant)

            $GlobalAdmins = [System.Collections.Generic.HashSet[string]]::new([System.StringComparer]::OrdinalIgnoreCase)
            $RoleGroups = [ordered]@{}
            $ExternalGroups = [ordered]@{}
            # What each app holds, one entry per role or permission; folded into $PrivilegedApps by appId below.
            $AppGrants = [System.Collections.Generic.List[hashtable]]::new()
            $TakeoverRoles = [System.Collections.Generic.List[object]]::new()
            $GroupManagerRows = [System.Collections.Generic.List[object]]::new()
            foreach ($Row in Get-CIPPPIMRoleAssignments -TenantFilter $Tenant -FromCache) {
                if (-not $Row.PrincipalId) { continue }
                $PrincipalId = [string]$Row.PrincipalId
                $RoleId = [string]$Row.RoleDefinitionId
                $IsExternal = $Row.PrincipalType -in 'Partner (GDAP)', 'Foreign (likely GDAP)'
                if (-not $IsExternal -and $GroupManagerRoleIds.Contains($RoleId)) { $GroupManagerRows.Add($Row) }
                $Escalates = $EscalationRoleIds.Contains($RoleId)
                if (-not $Row.IsPrivilegedRole -and -not $Escalates) { continue }
                if ($RoleId -eq $GlobalAdminId) { $null = $GlobalAdmins.Add($PrincipalId) }
                $RoleEntry = $null
                $null = $Catalog.DirectoryRole.TryGetValue($RoleId, [ref]$RoleEntry)
                $IsCritical = $RoleEntry.impact -eq 'Critical'

                $Holders = $null
                if ($IsExternal) {
                    if ($Escalates) { $Holders = $ExternalGroups }
                } elseif ($Row.PrincipalType -eq 'ServicePrincipal') {
                    if ($Row.PrincipalAppId) {
                        $AppGrants.Add(@{ AppId = [string]$Row.PrincipalAppId; Id = $PrincipalId; Name = $Row.PrincipalDisplayName; Access = [string]$Row.RoleDisplayName; Critical = $IsCritical })
                    }
                } elseif ($Row.PrincipalType -ne 'User') {
                    $Holders = $RoleGroups
                }
                if ($null -ne $Holders) {
                    if (-not $Holders[$PrincipalId]) {
                        $Holders[$PrincipalId] = @{
                            Id       = $PrincipalId
                            Name     = $Row.PrincipalDisplayName
                            Type     = $Row.PrincipalType
                            Access   = [System.Collections.Generic.SortedSet[string]]::new([System.StringComparer]::OrdinalIgnoreCase)
                            Critical = $false
                        }
                    }
                    $null = $Holders[$PrincipalId].Access.Add([string]$Row.RoleDisplayName)
                    if ($IsCritical) { $Holders[$PrincipalId].Critical = $true }
                }

                if (-not $IsExternal -and $RoleId -ne $GlobalAdminId -and $Escalates) {
                    $TakeoverRoles.Add(@{ Row = $Row; Entry = $RoleEntry })
                }
            }

            # Only a partner tenant has these rows: the collector writes them for no other tenant.
            $GdapGroups = [ordered]@{}
            foreach ($GdapGroup in New-CIPPDbRequest -TenantFilter $Tenant -Type 'GDAPAccessAssignments' -Fields 'id', 'roles') {
                foreach ($GdapRole in $GdapGroup.roles) {
                    $RoleId = [string]$GdapRole.roleDefinitionId
                    if (-not $GdapGroup.id -or -not $EscalationRoleIds.Contains($RoleId)) { continue }
                    $RoleEntry = $null
                    $null = $Catalog.DirectoryRole.TryGetValue($RoleId, [ref]$RoleEntry)
                    $GroupId = [string]$GdapGroup.id
                    if (-not $GdapGroups[$GroupId]) {
                        $GdapGroups[$GroupId] = @{
                            Access   = [System.Collections.Generic.SortedSet[string]]::new([System.StringComparer]::OrdinalIgnoreCase)
                            Critical = $false
                        }
                    }
                    $Customers = if ($GdapRole.customerCount -eq 1) { '1 customer tenant' } else { "$($GdapRole.customerCount) customer tenants" }
                    $null = $GdapGroups[$GroupId].Access.Add("$($RoleEntry.name ?? $RoleId) in $Customers")
                    if ($RoleEntry.impact -eq 'Critical') { $GdapGroups[$GroupId].Critical = $true }
                }
            }

            $EligibleGroups = [System.Collections.Generic.List[object]]::new()
            $GroupIds = [System.Collections.Generic.HashSet[string]]::new([string[]]@(@($RoleGroups.PSBase.Keys) + @($GdapGroups.PSBase.Keys)), [System.StringComparer]::OrdinalIgnoreCase)
            if ($RoleGroups.PSBase.Count -gt 0) {
                foreach ($Schedule in New-CIPPDbRequest -TenantFilter $Tenant -Type 'PIMGroupEligibilitySchedules' -Fields 'groupId', 'principalId', 'principal', 'status') {
                    if (-not $Schedule.principalId -or -not $RoleGroups.Contains([string]$Schedule.groupId)) { continue }
                    if ($Schedule.principal.'@odata.type' -ne '#microsoft.graph.group') { continue }
                    if ($Schedule.status -and $Schedule.status -notin 'Provisioned', 'PendingProvisioning', 'ScheduleCreated') { continue }
                    $EligibleGroups.Add(@{ GroupId = [string]$Schedule.principalId; TargetId = [string]$Schedule.groupId })
                    $null = $GroupIds.Add([string]$Schedule.principalId)
                }
            }

            $GroupsById = @{}
            if ($GroupIds.Count -gt 0) {
                foreach ($Group in New-CIPPDbRequest -TenantFilter $Tenant -Type 'Groups' -Id @($GroupIds) -Fields 'id', 'displayName', 'isAssignableToRole', 'owners', 'members') {
                    if ($Group.id) { $GroupsById[[string]$Group.id] = $Group }
                }
            }

            $MemberAppIds = [System.Collections.Generic.HashSet[string]]::new([System.StringComparer]::OrdinalIgnoreCase)
            foreach ($GroupId in $RoleGroups.PSBase.Keys) {
                foreach ($Member in $GroupsById[$GroupId].members) {
                    if (-not $Member.id) { continue }
                    if ($GlobalAdmins.Contains($GroupId)) { $null = $GlobalAdmins.Add([string]$Member.id) }
                    if ($Member.'@odata.type' -eq '#microsoft.graph.servicePrincipal') { $null = $MemberAppIds.Add([string]$Member.id) }
                }
            }
            if ($MemberAppIds.Count -gt 0) {
                $AppIdByServicePrincipal = @{}
                foreach ($ServicePrincipal in New-CIPPDbRequest -TenantFilter $Tenant -Type 'ServicePrincipals' -Id @($MemberAppIds) -Fields 'id', 'appId', 'displayName') {
                    if ($ServicePrincipal.id -and $ServicePrincipal.appId) { $AppIdByServicePrincipal[[string]$ServicePrincipal.id] = $ServicePrincipal }
                }
                foreach ($GroupId in $RoleGroups.PSBase.Keys) {
                    foreach ($Member in $GroupsById[$GroupId].members) {
                        $ServicePrincipal = $AppIdByServicePrincipal[[string]$Member.id]
                        if (-not $ServicePrincipal) { continue }
                        $AppGrants.Add(@{ AppId = [string]$ServicePrincipal.appId; Id = [string]$ServicePrincipal.id; Name = $ServicePrincipal.displayName; Access = $RoleGroups[$GroupId].Access; Critical = $RoleGroups[$GroupId].Critical })
                    }
                }
            }

            foreach ($Assignment in New-CIPPDbRequest -TenantFilter $Tenant -Type 'AppRoleAssignments' -Fields 'principalId', 'resourceDisplayName', 'appRoleId', 'servicePrincipalAppId', 'servicePrincipalDisplayName') {
                $Api = $Catalog.ApiByDisplayName[[string]$Assignment.resourceDisplayName]
                if (-not $Api -or -not $Assignment.servicePrincipalAppId) { continue }
                $PermissionEntry = $null
                if (-not $Catalog.Application.TryGetValue("$Api|$($Assignment.appRoleId)", [ref]$PermissionEntry)) { continue }
                if ($PermissionEntry.impact -notin 'Critical', 'High' -or $PermissionEntry.categories -notcontains 'PrivilegeEscalation') { continue }
                $AppGrants.Add(@{ AppId = [string]$Assignment.servicePrincipalAppId; Id = [string]$Assignment.principalId; Name = $Assignment.servicePrincipalDisplayName; Access = [string]$PermissionEntry.name; Critical = $PermissionEntry.impact -eq 'Critical' })
            }

            $PrivilegedApps = @{}
            foreach ($Grant in $AppGrants) {
                if (-not $PrivilegedApps[$Grant.AppId]) {
                    $PrivilegedApps[$Grant.AppId] = @{
                        Id       = $Grant.Id
                        Name     = $Grant.Name
                        Access   = [System.Collections.Generic.SortedSet[string]]::new([System.StringComparer]::OrdinalIgnoreCase)
                        Critical = $false
                    }
                }
                foreach ($AccessName in $Grant.Access) { $null = $PrivilegedApps[$Grant.AppId].Access.Add([string]$AccessName) }
                if ($Grant.Critical) { $PrivilegedApps[$Grant.AppId].Critical = $true }
            }

            # Group members and owners are only as fresh as the groups cache, so reading it dates the tenant's rows by it.
            $CacheTimestamp = $RolesSyncedAt[$Tenant]
            if ($GroupsById.PSBase.Count -gt 0 -and $GroupsSyncedAt[$Tenant] -and $GroupsSyncedAt[$Tenant] -lt $CacheTimestamp) {
                $CacheTimestamp = $GroupsSyncedAt[$Tenant]
            }
            $GroupManagers = 'its owners and anyone who manages groups or users in this tenant (a Groups Administrator or User Administrator, for example) can add members to it'

            $Found = [System.Collections.Generic.List[hashtable]]::new()
            foreach ($GroupId in $RoleGroups.PSBase.Keys) {
                $Group = $GroupsById[$GroupId]
                if (-not $Group) { continue }
                $Holder = $RoleGroups[$GroupId]
                $GroupName = $Group.displayName ?? $Holder.Name
                $MemberIds = [System.Collections.Generic.HashSet[string]]::new([string[]]@($Group.members.id), [System.StringComparer]::OrdinalIgnoreCase)
                if ($Group.isAssignableToRole -ne $true) {
                    $Found.Add(@{
                            Path        = 'Unprotected group'
                            Critical    = $Holder.Critical
                            Id          = $GroupId
                            Name        = $GroupName
                            Type        = 'Group'
                            Reaches     = $Holder.Access
                            Through     = $GroupName
                            ThroughId   = $GroupId
                            Explanation = "This group holds these roles but is not role-assignable, so $GroupManagers."
                        })
                }
                foreach ($Owner in $Group.owners) {
                    if (-not $Owner.id -or $MemberIds.Contains([string]$Owner.id) -or $GlobalAdmins.Contains([string]$Owner.id)) { continue }
                    $Found.Add(@{
                            Path        = 'Group owner'
                            Critical    = $Holder.Critical
                            Id          = [string]$Owner.id
                            Name        = $Owner.displayName
                            Upn         = $Owner.userPrincipalName
                            Type        = $TypeNames[[string]$Owner.'@odata.type'] ?? 'Unknown'
                            Reaches     = $Holder.Access
                            Through     = $GroupName
                            ThroughId   = $GroupId
                            Explanation = "Owns the group '$GroupName', which holds these roles. An owner can add themselves or anyone else to it."
                        })
                }
            }

            foreach ($Eligible in $EligibleGroups) {
                $Group = $GroupsById[$Eligible.GroupId]
                if (-not $Group -or $Group.isAssignableToRole -eq $true) { continue }
                $Holder = $RoleGroups[$Eligible.TargetId]
                $TargetName = $GroupsById[$Eligible.TargetId].displayName ?? $Holder.Name
                $Found.Add(@{
                        Path        = 'Unprotected group'
                        Critical    = $Holder.Critical
                        Id          = $Eligible.GroupId
                        Name        = $Group.displayName
                        Type        = 'Group'
                        Reaches     = $Holder.Access
                        Through     = $TargetName
                        ThroughId   = $Eligible.TargetId
                        Explanation = "Members of this group can activate membership of '$TargetName', which holds these roles. This group is not role-assignable, so $GroupManagers."
                    })
            }

            if ($PrivilegedApps.PSBase.Count -gt 0) {
                foreach ($App in New-CIPPDbRequest -TenantFilter $Tenant -Type 'Apps' -Fields 'id', 'appId', 'displayName', 'owners') {
                    $Holder = $PrivilegedApps[[string]$App.appId]
                    if (-not $Holder) { continue }
                    $AppName = $App.displayName ?? $Holder.Name
                    foreach ($Owner in $App.owners) {
                        if (-not $Owner.id -or $Owner.id -eq $Holder.Id -or $GlobalAdmins.Contains([string]$Owner.id)) { continue }
                        $Found.Add(@{
                                Path        = 'App owner'
                                Critical    = $Holder.Critical
                                Id          = [string]$Owner.id
                                Name        = $Owner.displayName
                                Upn         = $Owner.userPrincipalName
                                Type        = $TypeNames[[string]$Owner.'@odata.type'] ?? 'Unknown'
                                Reaches     = $Holder.Access
                                Through     = $AppName
                                ThroughId   = [string]$App.id
                                Explanation = "Owns the app registration '$AppName'. An owner can add a secret or certificate to it and then act with everything the app holds."
                            })
                    }
                }
            }

            foreach ($Takeover in $TakeoverRoles) {
                $Row = $Takeover.Row
                if ($GlobalAdmins.Contains([string]$Row.PrincipalId)) { continue }
                # A catalog reason reads 'Abuse: <what the role allows>. <impact>: <why that matters>.'
                $WhatTheRoleAllows = ([string]$Takeover.Entry.reason) -replace '^Abuse: ', 'Can ' -replace '\. (Critical|High|Medium|Low): ', '. Risk: '
                $Found.Add(@{
                        Path        = 'Administrator role'
                        Critical    = $true
                        Id          = [string]$Row.PrincipalId
                        Name        = $Row.PrincipalDisplayName
                        Upn         = $Row.PrincipalUserPrincipalName
                        Type        = $Row.PrincipalType
                        Reaches     = 'Tenant takeover'
                        Through     = $Row.RoleDisplayName
                        Role        = $Row
                        Explanation = "Holds $($Row.RoleDisplayName) ($($Row.AssignmentType)). $WhatTheRoleAllows"
                    })
            }

            foreach ($Holder in $ExternalGroups.PSBase.Values) {
                $IsPartner = $Holder.Type -eq 'Partner (GDAP)'
                $Found.Add(@{
                        Path        = if ($IsPartner) { 'Partner access (GDAP)' } else { 'Other organisation (GDAP)' }
                        Critical    = $Holder.Critical
                        Id          = $Holder.Id
                        Name        = $Holder.Name
                        Type        = $Holder.Type
                        Reaches     = $Holder.Access
                        Through     = 'GDAP'
                        Explanation = if ($IsPartner) {
                            'A group in your partner tenant holds these roles here through GDAP. Whoever is added to that group in the partner tenant gets these roles in this tenant.'
                        } else {
                            "A group in another organisation's tenant holds these roles here, most likely through GDAP. Its members cannot be seen or changed from this tenant, so check the relationship is still wanted."
                        }
                    })
            }

            foreach ($GroupId in $GdapGroups.PSBase.Keys) {
                $Group = $GroupsById[$GroupId]
                if (-not $Group) { continue }
                $Holder = $GdapGroups[$GroupId]
                $GroupName = $Group.displayName
                $MemberIds = [System.Collections.Generic.HashSet[string]]::new([string[]]@($Group.members.id), [System.StringComparer]::OrdinalIgnoreCase)
                foreach ($Member in $Group.members) {
                    if (-not $Member.id) { continue }
                    $Found.Add(@{
                            Path        = 'GDAP group member'
                            Critical    = $Holder.Critical
                            Id          = [string]$Member.id
                            Name        = $Member.displayName
                            Upn         = $Member.userPrincipalName
                            Type        = $TypeNames[[string]$Member.'@odata.type'] ?? 'Unknown'
                            Reaches     = $Holder.Access
                            Through     = $GroupName
                            ThroughId   = $GroupId
                            Explanation = "Member of the GDAP group '$GroupName', which gives its members these roles in customer tenants."
                        })
                }
                if ($Group.isAssignableToRole -ne $true) {
                    $Found.Add(@{
                            Path        = 'Unprotected GDAP group'
                            Critical    = $Holder.Critical
                            Id          = $GroupId
                            Name        = $GroupName
                            Type        = 'Group'
                            Reaches     = $Holder.Access
                            Through     = 'GDAP'
                            ThroughId   = $GroupId
                            Explanation = "Members of this group get these roles in customer tenants through GDAP. It is not role-assignable, so $GroupManagers."
                        })
                }
                foreach ($Owner in $Group.owners) {
                    if (-not $Owner.id -or $MemberIds.Contains([string]$Owner.id)) { continue }
                    $Found.Add(@{
                            Path        = 'GDAP group owner'
                            Critical    = $Holder.Critical
                            Id          = [string]$Owner.id
                            Name        = $Owner.displayName
                            Upn         = $Owner.userPrincipalName
                            Type        = $TypeNames[[string]$Owner.'@odata.type'] ?? 'Unknown'
                            Reaches     = $Holder.Access
                            Through     = $GroupName
                            ThroughId   = $GroupId
                            Explanation = "Owns the GDAP group '$GroupName', whose members get these roles in customer tenants. An owner can add themselves or anyone else to it."
                        })
                }
            }

            $OpenGroups = [System.Collections.Generic.SortedSet[string]]::new([System.StringComparer]::OrdinalIgnoreCase)
            $OpenReaches = [System.Collections.Generic.SortedSet[string]]::new([System.StringComparer]::OrdinalIgnoreCase)
            $OpenCritical = $false
            foreach ($Item in $Found) {
                if ($Item.Path -notin 'Unprotected group', 'Unprotected GDAP group') { continue }
                $null = $OpenGroups.Add([string]$Item.Name)
                foreach ($AccessName in $Item.Reaches) { $null = $OpenReaches.Add([string]$AccessName) }
                if ($Item.Critical) { $OpenCritical = $true }
            }
            if ($OpenGroups.Count -gt 0) {
                foreach ($Row in $GroupManagerRows) {
                    if ($GlobalAdmins.Contains([string]$Row.PrincipalId)) { continue }
                    $Found.Add(@{
                            Path        = 'Group management role'
                            Critical    = $OpenCritical
                            Id          = [string]$Row.PrincipalId
                            Name        = $Row.PrincipalDisplayName
                            Upn         = $Row.PrincipalUserPrincipalName
                            Type        = $Row.PrincipalType
                            Reaches     = $OpenReaches
                            Through     = $Row.RoleDisplayName
                            Role        = $Row
                            Explanation = "Holds $($Row.RoleDisplayName) ($($Row.AssignmentType)), which can add members to any group that is not role-assignable. In this tenant that opens: $($OpenGroups -join ', ')."
                        })
                }
            }

            $Paths = foreach ($Item in $Found) {
                [PSCustomObject]@{
                    Tenant                     = $Tenant
                    Severity                   = if ($Item.Critical) { 'Critical' } else { 'High' }
                    Path                       = $Item.Path
                    PrincipalId                = $Item.Id
                    PrincipalDisplayName       = $Item.Name
                    PrincipalUserPrincipalName = $Item.Upn
                    PrincipalType              = $Item.Type
                    Reaches                    = @($Item.Reaches)
                    Through                    = $Item.Through
                    ThroughId                  = $Item.ThroughId
                    Explanation                = $Item.Explanation
                    RoleDefinitionId           = $Item.Role.RoleDefinitionId
                    RoleDisplayName            = $Item.Role.RoleDisplayName
                    DirectoryScopeId           = $Item.Role.DirectoryScopeId
                    AssignmentType             = $Item.Role.AssignmentType
                    MemberType                 = $Item.Role.MemberType
                    PIMCapable                 = $Item.Role.PIMCapable
                    CacheTimestamp             = $CacheTimestamp
                }
            }
            if (-not $GroupByPrincipal) { return $Paths }

            $ByPrincipal = [ordered]@{}
            foreach ($Path in $Paths) {
                $Summary = $ByPrincipal[$Path.PrincipalId]
                if (-not $Summary) {
                    $Summary = @{
                        Principal = $Path
                        Critical  = $false
                        Paths     = [System.Collections.Generic.List[object]]::new()
                        PathTypes = [System.Collections.Generic.SortedSet[string]]::new([System.StringComparer]::OrdinalIgnoreCase)
                        Through   = [System.Collections.Generic.SortedSet[string]]::new([System.StringComparer]::OrdinalIgnoreCase)
                        Reaches   = [System.Collections.Generic.SortedSet[string]]::new([System.StringComparer]::OrdinalIgnoreCase)
                    }
                    $ByPrincipal[$Path.PrincipalId] = $Summary
                }
                $Summary.Paths.Add($Path)
                if ($Path.Severity -eq 'Critical') { $Summary.Critical = $true }
                $null = $Summary.PathTypes.Add($Path.Path)
                $null = $Summary.Through.Add([string]$Path.Through)
                $Summary.Reaches.UnionWith([string[]]$Path.Reaches)
            }
            foreach ($Summary in $ByPrincipal.PSBase.Values) {
                [PSCustomObject]@{
                    Tenant                     = $Tenant
                    PrincipalId                = $Summary.Principal.PrincipalId
                    PrincipalDisplayName       = $Summary.Principal.PrincipalDisplayName
                    PrincipalUserPrincipalName = $Summary.Principal.PrincipalUserPrincipalName
                    PrincipalType              = $Summary.Principal.PrincipalType
                    Severity                   = if ($Summary.Critical) { 'Critical' } else { 'High' }
                    PathCount                  = $Summary.Paths.Count
                    PathTypes                  = @($Summary.PathTypes)
                    Through                    = @($Summary.Through)
                    Reaches                    = @($Summary.Reaches)
                    Paths                      = $Summary.Paths.ToArray()
                    CacheTimestamp             = $CacheTimestamp
                }
            }
        }

        # Return one page per request as { Results, Metadata } with a continuation token in Metadata.nextLink.
        if ($Request.Query.manualPagination -eq $true) {
            # Cached rows per page, clamped between 250 and 10000. Defaults to 5000. Pages hold whole tenants.
            $PageSize = $Request.Query.PageSize -as [int]
            return ([HttpResponseContext]@{
                    StatusCode = [HttpStatusCode]::OK
                    # Continuation token from the previous page's Metadata.nextLink; opaque to callers.
                    Body       = Get-CIPPReportPage -TenantFilter $ReportTenant -Type 'RoleAssignments' -PageSize $PageSize -ContinuationToken $Request.Query.nextLink -Report $Report
                })
        }

        $Results = [System.Collections.Generic.List[object]]::new()
        $NextLink = $null
        do {
            $Page = Get-CIPPReportPage -TenantFilter $ReportTenant -Type 'RoleAssignments' -PageSize 10000 -ContinuationToken $NextLink -Report $Report
            foreach ($Item in $Page.Results) { $Results.Add($Item) }
            $NextLink = $Page.Metadata.nextLink
        } while ($NextLink)
        $StatusCode = [HttpStatusCode]::OK
    } catch {
        $ErrorMessage = Get-CippException -Exception $_
        $Results = "Failed to list privilege escalation paths: $($ErrorMessage.NormalizedError)"
        Write-LogMessage -headers $Headers -API $APIName -tenant $TenantFilter -message $Results -Sev 'Error' -LogData $ErrorMessage
        $StatusCode = Get-CippErrorStatusCode -ErrorRecord $_
    }

    return ([HttpResponseContext]@{
            StatusCode = $StatusCode
            Body       = @($Results)
        })
}
