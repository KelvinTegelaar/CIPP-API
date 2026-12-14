function Get-TenantGroups {
    <#
    .SYNOPSIS
        Get tenant groups
    .DESCRIPTION
        Get tenant groups from Azure Table Storage with performance optimizations
        using script-scoped caches and in-memory indexing
    .PARAMETER GroupId
        The group id to filter on
    .PARAMETER TenantFilter
        The tenant filter to apply to get the groups for a specific tenant
    .PARAMETER Dynamic
        Filter to only dynamic groups
    #>
    [CmdletBinding()]
    param(
        [string]$GroupId,
        [string]$TenantFilter,
        [switch]$Dynamic,
        [switch]$SkipCache
    )

    if (-not $script:TenantGroupsCache) {
        $script:TenantGroupsCache = @{
            Groups         = $null
            Members        = $null
            LastRefresh    = $null
            MembersByGroup = $null
        }
    }
    if (-not $script:TenantGroupsResultCache) {
        $script:TenantGroupsResultCache = @{}
    }
    if (-not $script:TenantGroupsCacheTTL) {
        $script:TenantGroupsCacheTTL = (New-TimeSpan -Minutes 5)
    }

    $CacheKey = "$GroupId|$TenantFilter|$($Dynamic.IsPresent)"

    # The result cache holds the unscoped answer only; the caller's scope is applied to a copy on every return.
    # An empty allowed list means no groups, not every group.
    $AllowedGroups = $null
    if ($script:CippAllowedGroupsStorage) { $AllowedGroups = $script:CippAllowedGroupsStorage.Value }
    $AllowedTenants = $null
    if ($script:CippAllowedTenantsStorage) { $AllowedTenants = $script:CippAllowedTenantsStorage.Value }
    $VisibleByTenant = $null -ne $AllowedTenants -and $script:CippGroupsVisibleByTenantStorage -and $script:CippGroupsVisibleByTenantStorage.Value -eq $true
    if ($GroupId -and $null -ne $AllowedGroups -and $AllowedGroups -notcontains $GroupId -and -not $VisibleByTenant) {
        return @()
    }

    # Allowed groups as they are; with VisibleByTenant, also groups holding a reachable tenant.
    # Under a tenant scope only reachable members are listed, so a blocked tenant never shows through a group.
    $ApplyScope = {
        param($Results)
        if ($null -eq $AllowedGroups) { return $Results }
        foreach ($Group in @($Results)) {
            if (-not $Group) { continue }
            if ($AllowedGroups -notcontains $Group.Id) {
                $Reachable = $false
                foreach ($Member in @($script:TenantGroupsCache.MembersByGroup[$Group.Id])) {
                    if ($Member.customerId -and $AllowedTenants -contains $Member.customerId) { $Reachable = $true; break }
                }
                if (-not ($VisibleByTenant -and $Reachable)) { continue }
            }
            $Copy = $Group.PSObject.Copy()
            if ($null -ne $AllowedTenants -and $Copy.PSObject.Properties.Name -contains 'Members') {
                $Copy.Members = @(@($Group.Members).Where({ $_ -and $AllowedTenants -contains $_.customerId }))
            }
            $Copy
        }
    }

    # Evaluate table cache expiry before consulting the result cache, otherwise a
    # result-cache hit returns stale data forever and the TTL is never enforced
    $CacheExpired = $script:TenantGroupsCache.LastRefresh -and ((Get-Date) - $script:TenantGroupsCache.LastRefresh) -gt $script:TenantGroupsCacheTTL

    if ($SkipCache) {
        Write-Verbose "Skipping cache for: $CacheKey"
    } elseif (-not $CacheExpired -and $script:TenantGroupsResultCache.ContainsKey($CacheKey)) {
        Write-Verbose "Returning cached result for: $CacheKey"
        return @(& $ApplyScope $script:TenantGroupsResultCache[$CacheKey])
    }


    # Load table data into cache if not already loaded or expired
    if (-not $script:TenantGroupsCache.Groups -or -not $script:TenantGroupsCache.Members -or $SkipCache -or $CacheExpired) {
        Write-Verbose 'Loading TenantGroups and TenantGroupMembers tables into cache'

        $GroupTable = Get-CippTable -tablename 'TenantGroups'
        $MembersTable = Get-CippTable -tablename 'TenantGroupMembers'

        $GroupTable.Filter = "PartitionKey eq 'TenantGroup'"

        # Load all groups and members once
        $script:TenantGroupsCache.Groups = @(Get-CIPPAzDataTableEntity @GroupTable)
        $script:TenantGroupsCache.Members = @(Get-CIPPAzDataTableEntity @MembersTable)
        $script:TenantGroupsCache.LastRefresh = Get-Date
        $script:TenantGroupsResultCache = @{}

        # Build MembersByGroup index: GroupId -> array of member objects
        $script:TenantGroupsCache.MembersByGroup = @{}
        foreach ($Member in $script:TenantGroupsCache.Members) {
            $GId = $Member.GroupId
            if (-not $GId) {
                continue
            }
            if (-not $script:TenantGroupsCache.MembersByGroup.ContainsKey($GId)) {
                $script:TenantGroupsCache.MembersByGroup[$GId] = [System.Collections.Generic.List[object]]::new()
            }
            $script:TenantGroupsCache.MembersByGroup[$GId].Add($Member)
        }

        Write-Verbose "Cache loaded: $($script:TenantGroupsCache.Groups.Count) groups, $($script:TenantGroupsCache.Members.Count) members"
    }

    # Get tenants (already cached and fast per requirements)
    if ($TenantFilter -and $TenantFilter -ne 'allTenants') {
        $TenantParams = @{
            TenantFilter  = $TenantFilter
            IncludeErrors = $true
        }
    } else {
        $TenantParams = @{
            IncludeErrors = $true
        }
    }
    $Tenants = Get-Tenants @TenantParams

    $TenantByCustomerId = @{}
    foreach ($Tenant in $Tenants) {
        $TenantByCustomerId[$Tenant.customerId] = $Tenant
    }

    $Groups = $script:TenantGroupsCache.Groups

    if ($Dynamic.IsPresent) {
        $Groups = $Groups | Where-Object { $_.GroupType -eq 'dynamic' }
    }

    if ($GroupId) {
        $Groups = $Groups | Where-Object { $_.RowKey -eq $GroupId }
    }

    if (!$Groups -or $Groups.Count -eq 0) {
        $script:TenantGroupsResultCache[$CacheKey] = @()
        return @()
    }

    # Process results based on TenantFilter
    if ($TenantFilter -and $TenantFilter -ne 'allTenants') {
        # Return simplified group list for specific tenant
        $Results = [System.Collections.Generic.List[PSCustomObject]]::new()
        $TargetCustomerId = $Tenants.customerId

        foreach ($Group in $Groups) {
            $GroupMembers = $script:TenantGroupsCache.MembersByGroup[$Group.RowKey]

            if ($GroupMembers) {
                # Check if this group has the target tenant as a member
                $HasTenant = $false
                foreach ($Member in $GroupMembers) {
                    if ($Member.customerId -eq $TargetCustomerId) {
                        $HasTenant = $true
                        break
                    }
                }

                if ($HasTenant) {
                    $Results.Add([PSCustomObject]@{
                            Id          = $Group.RowKey
                            Name        = $Group.Name
                            Description = $Group.Description
                            GroupType   = $Group.GroupType ?? 'static'
                        })
                }
            }
        }

        $FinalResults = $Results | Sort-Object Name
        if ($null -eq $AllowedTenants) { $script:TenantGroupsResultCache[$CacheKey] = $FinalResults }
        return @(& $ApplyScope $FinalResults)
    } else {
        # Return full group details with members
        $Results = [System.Collections.Generic.List[PSCustomObject]]::new()

        foreach ($Group in $Groups) {
            $GroupMembers = $script:TenantGroupsCache.MembersByGroup[$Group.RowKey]
            $MembersList = [System.Collections.Generic.List[hashtable]]::new()

            if ($GroupMembers) {
                foreach ($Member in $GroupMembers) {
                    # Use indexed lookup instead of Where-Object
                    if (!$Member.customerId) { continue }
                    $Tenant = $TenantByCustomerId[$Member.customerId]
                    if ($Tenant) {
                        $MembersList.Add(@{
                                customerId        = $Tenant.customerId
                                displayName       = $Tenant.displayName
                                defaultDomainName = $Tenant.defaultDomainName
                            })
                    }
                }
                $SortedMembers = $MembersList | Sort-Object displayName
            } else {
                $SortedMembers = @()
            }

            $Results.Add([PSCustomObject]@{
                    Id                   = $Group.RowKey
                    Name                 = $Group.Name
                    Description          = $Group.Description
                    GroupType            = $Group.GroupType ?? 'static'
                    RuleLogic            = $Group.RuleLogic ?? 'and'
                    ExcludePartnerTenant = [bool]($Group.ExcludePartnerTenant)
                    DynamicRules         = $Group.DynamicRules ? @($Group.DynamicRules | ConvertFrom-Json) : @()
                    Members              = @($SortedMembers)
                })
        }

        $FinalResults = $Results | Sort-Object Name
        if ($null -eq $AllowedTenants) { $script:TenantGroupsResultCache[$CacheKey] = $FinalResults }
        return @(& $ApplyScope $FinalResults)
    }
}
