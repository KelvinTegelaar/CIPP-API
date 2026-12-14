function Invoke-ListPrivilegedAccess {
    <#
    .FUNCTIONALITY
        Entrypoint,TenantGroup
    .ROLE
        Identity.Role.Read
    .SYNOPSIS
        List everyone who holds a privileged Entra directory role, directly or through a group.
    .DESCRIPTION
        Returns one row per user, service principal or other holder of a privileged Entra directory role, with the roles held, how each is held (directly, as a member of a group that holds the role, or as someone eligible to join or own that group through PIM for Groups), whether any of it is permanent, and one detail row per role in Assignments. Groups that hold a role are replaced by their members; a group that cannot be expanded (no members cached, or a partner GDAP group in another tenant) is listed itself. Privileged means CIPP's privileged role list plus every role Entra flags as privileged in the tenant. Always served from the reporting database cache: sync RolesAndAssignments, Groups and PIMGroupEligibilitySchedules to refresh it.
    #>
    [CmdletBinding()]
    param($Request, $TriggerMetadata)

    $APIName = $Request.Params.CIPPEndpoint
    $Headers = $Request.Headers
    $TenantFilter = $Request.Query.tenantFilter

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

        $Report = {
            param($Tenant)

            $Held = [System.Collections.Generic.List[object]]::new()
            $GroupIds = [System.Collections.Generic.HashSet[string]]::new([System.StringComparer]::OrdinalIgnoreCase)
            foreach ($Row in Get-CIPPPIMRoleAssignments -TenantFilter $Tenant -FromCache) {
                if (-not $Row.IsPrivilegedRole -or -not $Row.PrincipalId) { continue }
                $Held.Add($Row)
                if ($Row.PrincipalType -notin 'User', 'ServicePrincipal') { $null = $GroupIds.Add([string]$Row.PrincipalId) }
            }

            $Groups = @{}
            $EligibleByGroup = @{}
            if ($GroupIds.Count -gt 0) {
                foreach ($Group in New-CIPPDbRequest -TenantFilter $Tenant -Type 'Groups' -Id @($GroupIds) -Fields 'id', 'displayName', 'members') {
                    if ($Group.id) { $Groups[[string]$Group.id] = $Group }
                }
                foreach ($Schedule in New-CIPPDbRequest -TenantFilter $Tenant -Type 'PIMGroupEligibilitySchedules' -Fields 'groupId', 'groupDisplayName', 'accessId', 'status', 'scheduleInfo', 'eligibleUsers') {
                    $ScheduleGroupId = [string]$Schedule.groupId
                    if (-not $GroupIds.Contains($ScheduleGroupId)) { continue }
                    if ($Schedule.status -and $Schedule.status -notin 'Provisioned', 'PendingProvisioning', 'ScheduleCreated') { continue }
                    if (-not $EligibleByGroup[$ScheduleGroupId]) { $EligibleByGroup[$ScheduleGroupId] = [System.Collections.Generic.List[object]]::new() }
                    $EligibleByGroup[$ScheduleGroupId].Add($Schedule)
                }
            }

            $Entries = foreach ($Row in $Held) {
                $HolderId = [string]$Row.PrincipalId
                $Group = $Groups[$HolderId]
                $Schedules = $EligibleByGroup[$HolderId]
                $Expanded = @(
                    foreach ($Member in $Group.members) {
                        if (-not $Member.id) { continue }
                        [PSCustomObject]@{
                            PrincipalId       = [string]$Member.id
                            DisplayName       = $Member.displayName
                            UserPrincipalName = $Member.userPrincipalName
                            PrincipalType     = switch -Wildcard ($Member.'@odata.type') {
                                '*user' { 'User' }
                                '*servicePrincipal' { 'ServicePrincipal' }
                                '*group' { 'Group' }
                                default { 'Unknown' }
                            }
                            Role              = $Row.RoleDisplayName
                            RoleDefinitionId  = $Row.RoleDefinitionId
                            Access            = 'Group member'
                            Group             = $Group.displayName ?? $Row.PrincipalDisplayName
                            AssignmentType    = $Row.AssignmentType
                            Scope             = $Row.Scope
                            EndDateTime       = $Row.EndDateTime
                        }
                    }
                    foreach ($Schedule in $Schedules) {
                        foreach ($EligibleUser in $Schedule.eligibleUsers) {
                            if (-not $EligibleUser.id) { continue }
                            [PSCustomObject]@{
                                PrincipalId       = [string]$EligibleUser.id
                                DisplayName       = $EligibleUser.displayName
                                UserPrincipalName = $EligibleUser.userPrincipalName
                                PrincipalType     = 'User'
                                Role              = $Row.RoleDisplayName
                                RoleDefinitionId  = $Row.RoleDefinitionId
                                Access            = if ($Schedule.accessId -eq 'owner') { 'Eligible group owner' } else { 'Eligible group member' }
                                Group             = $Group.displayName ?? $Schedule.groupDisplayName ?? $Row.PrincipalDisplayName
                                AssignmentType    = 'Eligible'
                                Scope             = $Row.Scope
                                EndDateTime       = $Schedule.scheduleInfo.expiration.endDateTime
                            }
                        }
                    }
                )
                if ($Expanded.Count -gt 0) {
                    $Expanded
                    continue
                }
                [PSCustomObject]@{
                    PrincipalId       = $HolderId
                    DisplayName       = $Row.PrincipalDisplayName
                    UserPrincipalName = $Row.PrincipalUserPrincipalName
                    PrincipalType     = $Row.PrincipalType
                    Role              = $Row.RoleDisplayName
                    RoleDefinitionId  = $Row.RoleDefinitionId
                    Access            = 'Direct'
                    Group             = $null
                    AssignmentType    = $Row.AssignmentType
                    Scope             = $Row.Scope
                    EndDateTime       = $Row.EndDateTime
                }
            }

            $ByPrincipal = [ordered]@{}
            foreach ($Entry in $Entries) {
                $Summary = $ByPrincipal[$Entry.PrincipalId]
                if (-not $Summary) {
                    $Summary = @{
                        Principal       = $Entry
                        Assignments     = [System.Collections.Generic.List[object]]::new()
                        Roles           = [System.Collections.Generic.SortedSet[string]]::new([System.StringComparer]::OrdinalIgnoreCase)
                        HeldThrough     = [System.Collections.Generic.SortedSet[string]]::new([System.StringComparer]::OrdinalIgnoreCase)
                        Groups          = [System.Collections.Generic.SortedSet[string]]::new([System.StringComparer]::OrdinalIgnoreCase)
                        AssignmentTypes = [System.Collections.Generic.SortedSet[string]]::new([System.StringComparer]::OrdinalIgnoreCase)
                    }
                    $ByPrincipal[$Entry.PrincipalId] = $Summary
                }
                $Summary.Assignments.Add($Entry)
                $null = $Summary.Roles.Add([string]$Entry.Role)
                $null = $Summary.HeldThrough.Add($Entry.Access)
                $null = $Summary.AssignmentTypes.Add([string]$Entry.AssignmentType)
                if ($Entry.Group) { $null = $Summary.Groups.Add([string]$Entry.Group) }
            }

            # Group members are only as fresh as the groups cache, so an expanded group dates the tenant's rows by it.
            $CacheTimestamp = $RolesSyncedAt[$Tenant]
            if ($Groups.PSBase.Count -gt 0 -and $GroupsSyncedAt[$Tenant] -and $GroupsSyncedAt[$Tenant] -lt $CacheTimestamp) {
                $CacheTimestamp = $GroupsSyncedAt[$Tenant]
            }

            foreach ($Summary in $ByPrincipal.PSBase.Values) {
                [PSCustomObject]@{
                    Tenant             = $Tenant
                    PrincipalId        = $Summary.Principal.PrincipalId
                    DisplayName        = $Summary.Principal.DisplayName
                    UserPrincipalName  = $Summary.Principal.UserPrincipalName
                    PrincipalType      = $Summary.Principal.PrincipalType
                    Roles              = @($Summary.Roles)
                    RoleCount          = $Summary.Roles.Count
                    HeldThrough        = @($Summary.HeldThrough)
                    Groups             = @($Summary.Groups)
                    AssignmentTypes    = @($Summary.AssignmentTypes)
                    HasPermanentAccess = $Summary.AssignmentTypes.Contains('Permanent')
                    Assignments        = $Summary.Assignments.ToArray()
                    CacheTimestamp     = $CacheTimestamp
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
        $Results = "Failed to list privileged access: $($ErrorMessage.NormalizedError)"
        Write-LogMessage -headers $Headers -API $APIName -tenant $TenantFilter -message $Results -Sev 'Error' -LogData $ErrorMessage
        $StatusCode = Get-CippErrorStatusCode -ErrorRecord $_
    }

    return ([HttpResponseContext]@{
            StatusCode = $StatusCode
            Body       = @($Results)
        })
}
