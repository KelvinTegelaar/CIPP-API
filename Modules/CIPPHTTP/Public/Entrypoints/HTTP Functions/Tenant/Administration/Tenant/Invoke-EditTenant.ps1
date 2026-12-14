function Invoke-EditTenant {
    <#
    .FUNCTIONALITY
        Entrypoint,AnyTenant
    .ROLE
        Tenant.Config.ReadWrite
    #>
    [CmdletBinding()]
    param($Request, $TriggerMetadata)

    $APIName = $Request.Params.CIPPEndpoint
    $Headers = $Request.Headers


    # Interact with query parameters or the body of the request.
    $customerId = $Request.Body.customerId
    $tenantAlias = $Request.Body.tenantAlias
    $tenantGroups = $Request.Body.tenantGroups

    $PropertiesTable = Get-CippTable -TableName 'TenantProperties'
    $Tenant = Get-Tenants -TenantFilter $customerId
    # AnyTenant: Get-Tenants is narrowed to the caller's allowed tenants; no match means
    # unknown or out-of-scope, either way nothing may be written
    if (-not $Tenant) {
        return ([HttpResponseContext]@{
                StatusCode = [HttpStatusCode]::Forbidden
                Body       = @{ Results = "Tenant '$customerId' not found or access denied" }
            })
    }
    $TenantTable = Get-CippTable -TableName 'Tenants'
    $Existing = Get-CIPPAzDataTableEntity @PropertiesTable -Filter "PartitionKey eq '$(ConvertTo-CIPPODataFilterValue -Value $customerId)'"
    $GroupMembersTable = Get-CippTable -TableName 'TenantGroupMembers'
    $GroupTable = Get-CippTable -TableName 'TenantGroups'
    # Table-service comparisons skip entities missing the property, so a server-side
    # "GroupType ne 'dynamic'" drops static groups created before GroupType existed and
    # they can never be added or removed here - treat a missing GroupType as static instead
    $AllGroups = Get-CIPPAzDataTableEntity @GroupTable -Filter "PartitionKey eq 'TenantGroup'"
    $StaticGroups = $AllGroups | Where-Object { $_.GroupType -ne 'dynamic' }
    $StaticGroupIds = $StaticGroups.RowKey
    $CurrentGroupMemberships = Get-CIPPAzDataTableEntity @GroupMembersTable -Filter "PartitionKey eq 'Member' and customerId eq '$(ConvertTo-CIPPODataFilterValue -Value $customerId)'"
    $GroupsToAdd = @()
    $MembershipsToRemove = @()
    if ($null -ne $tenantGroups) {
        $RequestedGroupIds = @($tenantGroups.groupId)
        $CurrentGroupIds = @($CurrentGroupMemberships.GroupId)
        $RoleScopeLookupFailed = $false
        try {
            $RoleScopeGroupIds = @(Get-CippRoleScopeGroupId)
        } catch {
            $RoleScopeLookupFailed = $true
            $RoleScopeGroupIds = @()
        }
        # A membership the caller was never shown is not removed by leaving it out. ListTenantDetails shows the
        # groups in the caller's scope, plus every static group no custom role is scoped to.
        $VisibleGroupIds = @((Get-TenantGroups -TenantFilter $customerId -SkipCache).Id)
        $GroupsToAdd = @(foreach ($Group in $StaticGroups) {
                if ($Group.RowKey -and $RequestedGroupIds -contains $Group.RowKey -and $CurrentGroupIds -notcontains $Group.RowKey) { $Group }
            })
        $MembershipsToRemove = @(foreach ($Membership in $CurrentGroupMemberships) {
                if ($StaticGroupIds -contains $Membership.GroupId -and $RequestedGroupIds -notcontains $Membership.GroupId -and ($VisibleGroupIds -contains $Membership.GroupId -or (-not $RoleScopeLookupFailed -and $RoleScopeGroupIds -notcontains $Membership.GroupId))) { $Membership }
            })
        $ChangedGroupIds = @(foreach ($Group in $GroupsToAdd) { $Group.RowKey }; foreach ($Membership in $MembershipsToRemove) { $Membership.GroupId })
        if ($ChangedGroupIds.Count -gt 0) {
            try {
                Assert-CippTenantAccess -Request $Request -TenantFilter @($Tenant.defaultDomainName)
            } catch {
                return ([HttpResponseContext]@{ StatusCode = [HttpStatusCode]::Forbidden; Body = @{ Results = $_.Exception.Message } })
            }
            # A group that scopes a custom role decides who reaches its tenants, so it also needs access to the group itself
            $LockedGroups = @(foreach ($Group in $StaticGroups) {
                    if ($ChangedGroupIds -contains $Group.RowKey -and ($RoleScopeLookupFailed -or $RoleScopeGroupIds -contains $Group.RowKey)) { $Group }
                })
            if ($LockedGroups.Count -gt 0) {
                try {
                    Assert-CippTenantAccess -Request $Request -TenantFilter @(foreach ($Group in $LockedGroups) { [PSCustomObject]@{ type = 'Group'; value = $Group.RowKey; label = $Group.Name } })
                } catch {
                    $LockedNames = "'$(@($LockedGroups.Name) -join "', '")'"
                    $Reason = if ($RoleScopeLookupFailed) {
                        "CIPP could not check whether a custom role uses these tenant groups: $LockedNames. Nothing was saved. Try again, or ask a CIPP administrator to make this change."
                    } else {
                        "Nothing was saved. These tenant groups are used to scope a custom role, so adding or removing a tenant changes who can access it: $LockedNames. Ask a CIPP administrator to make this change, or leave those groups as they are and save again."
                    }
                    return ([HttpResponseContext]@{ StatusCode = [HttpStatusCode]::Forbidden; Body = @{ Results = $Reason } })
                }
            }
        }
    }

    try {
        $AliasEntity = $Existing | Where-Object { $_.RowKey -eq 'Alias' }
        if (!$tenantAlias) {
            if ($AliasEntity) {
                Write-Information 'Removing alias'
                Remove-CIPPAzDataTableEntity @PropertiesTable -Entity $AliasEntity
                $null = Get-Tenants -TenantFilter $customerId -TriggerRefresh
                Write-LogMessage -headers $Headers -API $APIName -tenant $Tenant.defaultDomainName -TenantId $Tenant.customerId -message "Removed tenant alias for $($Tenant.defaultDomainName)" -Sev 'Info'
            }
        } else {
            $aliasEntity = @{
                PartitionKey = $customerId
                RowKey       = 'Alias'
                Value        = $tenantAlias
            }
            $null = Add-CIPPAzDataTableEntity @PropertiesTable -Entity $aliasEntity -Force
            Write-Information "Setting alias to $tenantAlias"
            $null = Add-CIPPAzDataTableEntity @TenantTable -Entity @{ PartitionKey = $Tenant.PartitionKey; RowKey = $Tenant.RowKey; displayName = $tenantAlias } -OperationType UpsertMerge
            Write-LogMessage -headers $Headers -API $APIName -tenant $Tenant.defaultDomainName -TenantId $Tenant.customerId -message "Set tenant alias to '$tenantAlias'" -Sev 'Info'
        }

        foreach ($Group in $GroupsToAdd) {
            $GroupEntity = @{
                PartitionKey = 'Member'
                RowKey       = '{0}-{1}' -f $Group.RowKey, $customerId
                GroupId      = $Group.RowKey
                customerId   = $customerId
            }
            Add-CIPPAzDataTableEntity @GroupMembersTable -Entity $GroupEntity -Force
            Write-LogMessage -headers $Headers -API $APINAME -tenant $Tenant.defaultDomainName -TenantId $Tenant.customerId -message "Added tenant to group '$($Group.Name)'" -Sev 'Info'
        }

        foreach ($Membership in $MembershipsToRemove) {
            $GroupName = ($StaticGroups | Where-Object { $_.RowKey -eq $Membership.GroupId }).Name
            Remove-CIPPAzDataTableEntity @GroupMembersTable -Entity $Membership
            Write-LogMessage -headers $Headers -API $APINAME -tenant $Tenant.defaultDomainName -TenantId $Tenant.customerId -message "Removed tenant from group '$GroupName'" -Sev 'Info'
        }
        $DomainBasedEntries = Get-CIPPAzDataTableEntity @GroupMembersTable -Filter "PartitionKey eq 'Member' and customerId eq '$($Tenant.defaultDomainName)'"
        if ($DomainBasedEntries) {
            foreach ($Entry in $DomainBasedEntries) {
                try {
                    # Add corrected GUID-based entry using the actual GUID
                    $NewEntry = @{
                        PartitionKey = 'Member'
                        RowKey       = '{0}-{1}' -f $Entry.GroupId, $Tenant.customerId
                        GroupId      = $Entry.GroupId
                        customerId   = $Tenant.customerId
                    }
                    Add-CIPPAzDataTableEntity @GroupMembersTable -Entity $NewEntry -Force
                    Remove-CIPPAzDataTableEntity @GroupMembersTable -Entity $Entry
                } catch {
                    Write-Information "Error migrating entry: $($_.Exception.Message)"
                }
            }
        }

        # Bust the TenantGroups cache so subsequent calls reflect the changes made above
        Get-TenantGroups -SkipCache | Out-Null

        $response = @{
            state      = 'success'
            resultText = 'Tenant details updated successfully'
        }
        return ([HttpResponseContext]@{
                StatusCode = [HttpStatusCode]::OK
                Body       = $response
            })
    } catch {
        Write-LogMessage -headers $Headers -tenant $Tenant.defaultDomainName -TenantId $Tenant.customerId -API $APINAME -message "Edit Tenant failed. The error is: $($_.Exception.Message)" -Sev 'Error'
        $response = @{
            state      = 'error'
            resultText = $_.Exception.Message
        }
        return ([HttpResponseContext]@{
                StatusCode = [HttpStatusCode]::InternalServerError
                Body       = $response
            })
    }
}
