function Invoke-ExecTenantGroup {
    <#
    .SYNOPSIS
        Entrypoint for tenant group management
    .DESCRIPTION
        This function is used to manage tenant groups in CIPP
    .FUNCTIONALITY
        Entrypoint,AnyTenant
    .ROLE
        Tenant.Groups.ReadWrite
    #>
    [CmdletBinding()]
    param($Request, $TriggerMetadata)

    $Table = Get-CippTable -tablename 'TenantGroups'
    $MembersTable = Get-CippTable -tablename 'TenantGroupMembers'
    $Action = $Request.Body.Action
    $groupId = $Request.Body.groupId ?? [guid]::NewGuid().ToString()
    $groupName = $Request.Body.groupName
    $groupDescription = $Request.Body.groupDescription
    $members = $Request.Body.members
    $groupType = $Request.Body.groupType ?? 'static'
    $dynamicRules = $Request.Body.dynamicRules
    $ruleLogic = $Request.Body.ruleLogic ?? 'and'
    $excludePartnerTenant = [bool]($Request.Body.excludePartnerTenant)

    # Validate dynamic rules to prevent code injection
    if ($groupType -eq 'dynamic' -and $dynamicRules) {
        $AllowedDynamicOperators = @('eq', 'ne', 'like', 'notlike', 'in', 'notin', 'contains', 'notcontains', 'gt', 'ge', 'lt', 'le')
        $AllowedDynamicProperties = @('delegatedAccessStatus', 'availableLicense', 'availableServicePlan', 'tenantGroupMember', 'customVariable', 'gdapRelationshipAge', 'mailProvider')
        foreach ($rule in $dynamicRules) {
            if ($rule.operator -and $rule.operator.ToLower() -notin $AllowedDynamicOperators) {
                return ([HttpResponseContext]@{
                        StatusCode = [HttpStatusCode]::BadRequest
                        Body       = @{ Results = "Invalid operator in dynamic rule: $($rule.operator)" }
                    })
            }
            if ($rule.property -and $rule.property -notin $AllowedDynamicProperties) {
                return ([HttpResponseContext]@{
                        StatusCode = [HttpStatusCode]::BadRequest
                        Body       = @{ Results = "Invalid property in dynamic rule: $($rule.property)" }
                    })
            }
        }
    }

    $AllowedGroups = Test-CippAccess -Request $Request -GroupList
    if ($AllowedGroups -notcontains 'AllGroups') {
        return ([HttpResponseContext]@{
                StatusCode = [HttpStatusCode]::Forbidden
                Body       = @{ Results = 'You do not have permission to manage tenant groups.' }
            })
    }

    # Onboarding owns this group and finds it by name; the other names are placeholders that baselines and templates treat specially
    $OnboardingGroupName = 'Excluded onboarded tenants'
    $ReservedNames = @('AllTenants', 'Exported Template', 'Template Tenant', $OnboardingGroupName)
    if ($Action -in @('AddEdit', 'Delete')) {
        $ExistingGroup = Get-CIPPAzDataTableEntity @Table -Filter "PartitionKey eq 'TenantGroup' and RowKey eq '$(ConvertTo-CIPPODataFilterValue -Value $groupId)'"
        $IsOnboardingGroup = $ExistingGroup.Name -eq $OnboardingGroupName
        $Refusal = if ($IsOnboardingGroup -and $Action -eq 'Delete') {
            "'$OnboardingGroupName' is managed by tenant onboarding and can't be deleted."
        } elseif ($Action -eq 'AddEdit' -and -not $IsOnboardingGroup -and $groupName -in $ReservedNames) {
            "'$groupName' is a reserved name. Choose a different group name."
        }
        if ($Refusal) {
            return ([HttpResponseContext]@{
                    StatusCode = [HttpStatusCode]::BadRequest
                    Body       = @{ Results = $Refusal }
                })
        }
        # Only the members of the onboarding group can change: onboarding finds it by name and adds to it as a static group
        if ($IsOnboardingGroup) {
            $groupName = $ExistingGroup.Name
            $groupDescription = $ExistingGroup.Description
            $groupType = 'static'
            $dynamicRules = $null
        }
    }

    switch ($Action) {
        'AddEdit' {
            $Results = [System.Collections.Generic.List[object]]::new()
            # Update group details
            $GroupEntity = Get-CIPPAzDataTableEntity @Table -Filter "PartitionKey eq 'TenantGroup' and RowKey eq '$(ConvertTo-CIPPODataFilterValue -Value $groupId)'"
            if ($GroupEntity) {
                if ($groupName) {
                    $GroupEntity.Name = $groupName
                }
                if ($groupDescription) {
                    $GroupEntity.Description = $groupDescription
                }
                $GroupEntity | Add-Member -NotePropertyName 'GroupType' -NotePropertyValue $groupType -Force
                if ($groupType -eq 'dynamic' -and $dynamicRules) {
                    $GroupEntity | Add-Member -NotePropertyName 'DynamicRules' -NotePropertyValue "$($dynamicRules | ConvertTo-Json -Depth 100 -Compress)" -Force
                    $GroupEntity | Add-Member -NotePropertyName 'RuleLogic' -NotePropertyValue $ruleLogic -Force
                    $GroupEntity | Add-Member -NotePropertyName 'ExcludePartnerTenant' -NotePropertyValue $excludePartnerTenant -Force
                } else {
                    $GroupEntity | Add-Member -NotePropertyName 'RuleLogic' -NotePropertyValue $null -Force
                    $GroupEntity | Add-Member -NotePropertyName 'ExcludePartnerTenant' -NotePropertyValue $false -Force
                }
                Add-CIPPAzDataTableEntity @Table -Entity $GroupEntity -Force
            } else {
                $GroupEntity = @{
                    PartitionKey = 'TenantGroup'
                    RowKey       = $groupId
                    Name         = $groupName
                    Description  = $groupDescription
                    GroupType    = $groupType
                }
                if ($groupType -eq 'dynamic' -and $dynamicRules) {
                    $GroupEntity.DynamicRules = "$($dynamicRules | ConvertTo-Json -Depth 100 -Compress)"
                    $GroupEntity.RuleLogic = $ruleLogic
                    $GroupEntity.ExcludePartnerTenant = $excludePartnerTenant
                }
                Add-CIPPAzDataTableEntity @Table -Entity $GroupEntity -Force
            }

            # Handle members based on group type
            $Adds = [System.Collections.Generic.List[string]]::new()
            $Removes = [System.Collections.Generic.List[string]]::new()

            if ($groupType -eq 'static') {
                # Static group - manage members manually
                $CurrentMembers = Get-CIPPAzDataTableEntity @MembersTable -Filter "PartitionKey eq 'Member' and GroupId eq '$(ConvertTo-CIPPODataFilterValue -Value $groupId)'"

                # Add members
                foreach ($member in $members) {
                    if ($CurrentMembers) {
                        $CurrentMember = $CurrentMembers | Where-Object { $_.customerId -eq $member.value }
                        if ($CurrentMember) {
                            continue
                        }
                    }
                    $MemberEntity = @{
                        PartitionKey = 'Member'
                        RowKey       = '{0}-{1}' -f $groupId, $member.value
                        GroupId      = $groupId
                        customerId   = $member.value
                    }
                    Add-CIPPAzDataTableEntity @MembersTable -Entity $MemberEntity -Force
                    $Adds.Add('Added member {0}' -f $member.label)
                }

                if ($CurrentMembers -and $null -ne $members) {
                    foreach ($CurrentMember in $CurrentMembers) {
                        if ($members.value -notcontains $CurrentMember.customerId) {
                            Remove-CIPPAzDataTableEntity @MembersTable -Entity $CurrentMember -Force
                            $Removes.Add('Removed member {0}' -f $CurrentMember.customerId)
                        }
                    }
                }
            } elseif ($groupType -eq 'dynamic') {
                $Adds.Add('Dynamic group updated. Rules will be processed on next scheduled run.')
            }
            $Results.Add(@{
                    resultText = "Group '$groupName' saved successfully"
                    state      = 'success'
                })
            foreach ($Add in $Adds) {
                $Results.Add(@{
                        resultText = $Add
                        state      = 'success'
                    })
            }
            foreach ($Remove in $Removes) {
                $Results.Add(@{
                        resultText = $Remove
                        state      = 'success'
                    })
            }

            Write-LogMessage -API 'TenantGroups' -tenant 'Global' -headers $Request.Headers -message "Group '$groupName' saved successfully" -Sev 'Info'
            $Body = @{ Results = $Results }
        }
        'Delete' {
            # Delete group
            $GroupEntity = Get-CIPPAzDataTableEntity @Table -Filter "PartitionKey eq 'TenantGroup' and RowKey eq '$(ConvertTo-CIPPODataFilterValue -Value $groupId)'"
            if ($GroupEntity) {
                Remove-CIPPAzDataTableEntity @Table -Entity $GroupEntity -Force
                $VariablesTable = Get-CippTable -tablename 'CippReplacemap'
                $GroupVariables = @(Get-CIPPAzDataTableEntity @VariablesTable -Filter "PartitionKey eq 'group:$(ConvertTo-CIPPODataFilterValue -Value $groupId)'")
                if ($GroupVariables.Count -gt 0) {
                    Remove-CIPPAzDataTableEntity @VariablesTable -Entity $GroupVariables -Force
                }
                $Result = "Group '$($GroupEntity.Name)' deleted successfully"
                Write-LogMessage -API 'TenantGroups' -tenant 'Global' -headers $Request.Headers -message $Result -Sev 'Info'
                $Body = @{ Results = $Result }
            } else {
                $Body = @{ Results = "Group '$groupId' not found" }
            }
        }
        default {
            $Body = @{ Results = 'Invalid action' }
        }
    }

    # Roles can be scoped to a tenant group, so changing membership changes what those roles
    # resolve to and the cached scope rules have to be rebuilt
    if ($Action -in @('AddEdit', 'Delete')) {
        Clear-CippAccessScopeCache
    }

    return ([HttpResponseContext]@{
            StatusCode = [HttpStatusCode]::OK
            Body       = $Body
        })
}
