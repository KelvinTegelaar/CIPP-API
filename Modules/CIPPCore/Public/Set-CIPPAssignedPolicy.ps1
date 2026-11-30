function Set-CIPPAssignedPolicy {
    [CmdletBinding(SupportsShouldProcess = $true)]
    param(
        $GroupName,
        $ExcludeGroup,
        $ExcludeGroupIds,
        $ExcludeGroupNames,
        $PolicyId,
        $Type,
        $TenantFilter,
        $PlatformType = 'deviceManagement',
        $APIName = 'Assign Policy',
        $Headers,
        $AssignmentFilterName,
        $AssignmentFilterType = 'include',
        $GroupIds,
        $GroupNames,
        $AssignmentMode = 'append',
        $AssignmentDirection
    )

    # App protection policy lists expose the singular @odata.type as the URLName, but Graph
    # needs the plural collection segment. Normalize the known types here.
    $Type = switch ($Type) {
        'androidManagedAppProtection' { 'androidManagedAppProtections' }
        'iosManagedAppProtection' { 'iosManagedAppProtections' }
        'windowsManagedAppProtection' { 'windowsManagedAppProtections' }
        'mdmWindowsInformationProtectionPolicy' { 'mdmWindowsInformationProtectionPolicies' }
        'windowsInformationProtectionPolicy' { 'windowsInformationProtectionPolicies' }
        'targetedManagedAppConfiguration' { 'targetedManagedAppConfigurations' }
        default { $Type }
    }

    Write-Information "Assigning policy $PolicyId ($PlatformType/$Type) to $GroupName"

    try {
        # Resolve assignment filter name to ID if provided
        $ResolvedFilterId = $null
        if ($AssignmentFilterName) {
            Write-Information "Looking up assignment filter by name: $AssignmentFilterName"
            $AllFilters = New-GraphGetRequest -uri 'https://graph.microsoft.com/beta/deviceManagement/assignmentFilters' -tenantid $TenantFilter
            $MatchingFilter = $AllFilters | Where-Object { $_.displayName -like $AssignmentFilterName } | Select-Object -First 1

            if ($MatchingFilter) {
                $ResolvedFilterId = $MatchingFilter.id
                Write-Information "Found assignment filter: $($MatchingFilter.displayName) with ID: $ResolvedFilterId"
            } else {
                $ErrorMessage = "No assignment filter found matching the name: $AssignmentFilterName. Policy not assigned."
                Write-LogMessage -headers $Headers -API $APIName -message $ErrorMessage -sev 'Warning' -tenant $TenantFilter
                throw $ErrorMessage
            }
        }

        $assignmentsList = [System.Collections.Generic.List[object]]::new()
        # Explicit ids win over the name. GroupName doubles as the display name of a picked group,
        # and a group called 'AllDevices' or 'On' must still resolve to that group, not to the token.
        $AssignmentTarget = if ($GroupIds -and @($GroupIds).Count -gt 0) { 'GroupIds' } else { $GroupName }
        switch ($AssignmentTarget) {
            { $_ -in 'allLicensedUsers', 'AllDevices', 'AllDevicesAndUsers' } {
                # How a broad target is expressed depends on the policy type - the MAM service
                # behind App Protection takes only group targets. Both this and the assignment
                # comparison resolve it through the same helper so they cannot disagree.
                $BroadTarget = Get-CIPPIntuneAssignmentTarget -AssignTo $GroupName -PolicyType $Type
                if ($BroadTarget.Unsupported) {
                    Write-LogMessage -headers $Headers -API $APIName -message $BroadTarget.Unsupported -sev 'Error' -tenant $TenantFilter
                    throw [System.ArgumentException]::new($BroadTarget.Unsupported)
                }
                foreach ($Dropped in $BroadTarget.Dropped) {
                    Write-LogMessage -headers $Headers -API $APIName -message "Skipped the '$Dropped' target on policy $PolicyId : '$Type' policies cannot be assigned to it. The rest of the assignment was applied." -sev 'Warning' -tenant $TenantFilter
                }
                foreach ($BroadAssignment in $BroadTarget.Targets) {
                    $assignmentsList.Add(@{ target = $BroadAssignment })
                }
            }
            'On' {
                # Do not assign to any group - used to turn on policy without assignments
            }
            default {
                # Use GroupIds if provided, otherwise resolve by name
                $resolvedGroupIds = @()
                if ($GroupIds -and @($GroupIds).Count -gt 0) {
                    $resolvedGroupIds = @($GroupIds)
                    Write-Information "Using provided GroupIds: $($resolvedGroupIds -join ', ')"
                } elseif ($GroupName) {
                    $GroupNames = $GroupName.Split(',').Trim()
                    $resolvedGroupIds = New-GraphGetRequest -uri 'https://graph.microsoft.com/beta/groups?$select=id,displayName&$top=999' -tenantid $TenantFilter |
                        ForEach-Object {
                            foreach ($SingleName in $GroupNames) {
                                if ($_.displayName -like ($SingleName -replace '\[', '`[' -replace '\]', '`]')) {
                                    $_.id
                                }
                            }
                        }
                }

                # Only error when an include target was actually requested. Exclude-only
                # assignments legitimately resolve to no include groups here.
                $IncludeRequested = $GroupName -or ($GroupIds -and @($GroupIds).Count -gt 0)
                if ((-not $resolvedGroupIds -or $resolvedGroupIds.Count -eq 0) -and $IncludeRequested) {
                    $ErrorMessage = "No groups found matching the specified name(s): $GroupName. Policy not assigned."
                    Write-LogMessage -headers $Headers -API $APIName -message $ErrorMessage -sev 'Warning' -tenant $TenantFilter
                    throw $ErrorMessage
                }

                foreach ($gid in $resolvedGroupIds) {
                    $assignmentsList.Add(
                        @{
                            target = @{
                                '@odata.type' = '#microsoft.graph.groupAssignmentTarget'
                                groupId       = $gid
                            }
                        }
                    )
                }
            }
        }
        if ($ExcludeGroup -or ($ExcludeGroupIds -and @($ExcludeGroupIds).Count -gt 0)) {
            # Prefer explicit group IDs (from the picker); fall back to name resolution
            # for templates/wizards/API callers that still send ExcludeGroup names.
            if ($ExcludeGroupIds -and @($ExcludeGroupIds).Count -gt 0) {
                Write-Information "Excluding custom group(s) by id: $($ExcludeGroupIds -join ', ')"
                $ResolvedExcludeIds = @($ExcludeGroupIds)
            } else {
                Write-Information "We're supposed to exclude a custom group. The group is $ExcludeGroup"
                $ExcludeGroupNames = $ExcludeGroup.Split(',').Trim()
                $AllGroups = @(New-GraphGetRequest -uri 'https://graph.microsoft.com/beta/groups?$select=id,displayName&$top=999' -tenantid $TenantFilter)
                $ResolvedExcludeIds = [System.Collections.Generic.List[string]]::new()
                $UnresolvedExcludeNames = [System.Collections.Generic.List[string]]::new()
                foreach ($SingleName in $ExcludeGroupNames) {
                    $Pattern = $SingleName -replace '\[', '`[' -replace '\]', '`]'
                    $Matched = $AllGroups.Where({ $_.displayName -like $Pattern })
                    if ($Matched.Count -eq 0) { $UnresolvedExcludeNames.Add($SingleName) }
                    foreach ($m in $Matched) { $ResolvedExcludeIds.Add($m.id) }
                }
                # An unresolved exclusion must not fall through to a broader assignment.
                if ($UnresolvedExcludeNames.Count -gt 0) {
                    $ErrorMessage = "No groups found matching the specified exclude group name(s): $($UnresolvedExcludeNames -join ', '). Policy not assigned."
                    Write-LogMessage -headers $Headers -API $APIName -message $ErrorMessage -sev 'Warning' -tenant $TenantFilter
                    throw $ErrorMessage
                }
            }

            foreach ($egid in $ResolvedExcludeIds) {
                $assignmentsList.Add(
                    @{
                        target = @{
                            '@odata.type' = '#microsoft.graph.exclusionGroupAssignmentTarget'
                            groupId       = $egid
                        }
                    }
                )
            }
        }

        # Add assignment filter to each assignment if specified
        if ($ResolvedFilterId) {
            Write-Information "Adding assignment filter $ResolvedFilterId with type $AssignmentFilterType to assignments"
            foreach ($assignment in $assignmentsList) {
                # Don't add filters to exclusion targets
                if ($assignment.target.'@odata.type' -ne '#microsoft.graph.exclusionGroupAssignmentTarget') {
                    $assignment.target.deviceAndAppManagementAssignmentFilterId = $ResolvedFilterId
                    $assignment.target.deviceAndAppManagementAssignmentFilterType = $AssignmentFilterType
                }
            }
        }

        # Determine which existing assignments (if any) must be preserved.
        #   append              -> keep all existing (minus ones the new set overrides)
        #   replace + direction -> keep everything except the direction being edited; include
        #                          covers All Users / All Devices too, so Replace means "only these"
        #                          (Custom Group action only; legacy replace overwrites everything)
        $DirectionScoped = -not [string]::IsNullOrWhiteSpace($AssignmentDirection)
        $EditedTypes = switch ($AssignmentDirection) {
            'exclude' { @('#microsoft.graph.exclusionGroupAssignmentTarget') }
            'include' { @('#microsoft.graph.groupAssignmentTarget', '#microsoft.graph.allLicensedUsersAssignmentTarget', '#microsoft.graph.allDevicesAssignmentTarget') }
            default { @() }
        }
        $PreserveExisting = ($AssignmentMode -eq 'append') -or ($AssignmentMode -eq 'replace' -and $DirectionScoped)

        $ExistingAssignments = @()
        if ($PreserveExisting) {
            try {
                $uri = "https://graph.microsoft.com/beta/$($PlatformType)/$Type('$($PolicyId)')/assignments"
                $ExistingAssignments = New-GraphGetRequest -uri $uri -tenantid $TenantFilter
                Write-Information "Found $($ExistingAssignments.Count) existing assignments for policy $PolicyId"
            } catch {
                $ErrorMessage = "Unable to retrieve existing assignments for $PolicyId. Existing assignments must be preserved for assignment mode '$AssignmentMode' and direction '$AssignmentDirection'. Aborting to avoid removing assignments. Error: $($_.Exception.Message)"
                Write-Warning $ErrorMessage
                throw $ErrorMessage
            }
        }

        # Decide which existing assignments to carry forward.
        $FinalAssignments = [System.Collections.Generic.List[object]]::new()
        if ($ExistingAssignments -and $ExistingAssignments.Count -gt 0) {
            foreach ($ExistingAssignment in $ExistingAssignments) {
                $ExistingType = $ExistingAssignment.target.'@odata.type'
                $Keep = if ($AssignmentMode -eq 'replace' -and $DirectionScoped) {
                    # Direction-scoped replace: drop every target of the edited direction, keep the other.
                    # Exclude keeps All Users / All Devices, the exclusions narrow them.
                    $ExistingType -notin $EditedTypes
                } else {
                    # Append: keep existing unless the new set overrides the same group/target.
                    switch ($ExistingType) {
                        '#microsoft.graph.groupAssignmentTarget' { $ExistingAssignment.target.groupId -notin $assignmentsList.target.groupId }
                        '#microsoft.graph.exclusionGroupAssignmentTarget' { $ExistingAssignment.target.groupId -notin $assignmentsList.target.groupId }
                        default { $ExistingType -notin $assignmentsList.target.'@odata.type' }
                    }
                }
                if ($Keep) {
                    $FinalAssignments.Add(@{ target = $ExistingAssignment.target })
                }
            }
        }

        foreach ($newAssignment in $assignmentsList) {
            $FinalAssignments.Add($newAssignment)
        }

        # Determine the assignment property name based on type
        $AssignmentPropertyName = switch ($Type) {
            'deviceHealthScripts' { 'deviceHealthScriptAssignments' }
            'deviceManagementScripts' { 'deviceManagementScriptAssignments' }
            'deviceShellScripts' { 'deviceManagementScriptAssignments' }
            'hardwareConfigurations' { 'hardwareConfigurationAssignments' }
            'deviceEnrollmentConfigurations' { 'enrollmentConfigurationAssignments' }
            default { 'assignments' }
        }

        $assignmentsObject = @{ $AssignmentPropertyName = @($FinalAssignments) }

        $AssignJSON = ConvertTo-Json -InputObject $assignmentsObject -Depth 10 -Compress
        $ShouldProcess = $PSCmdlet.ShouldProcess($GroupName, "Assigning policy $PolicyId")
        if ($ShouldProcess) {
            $uri = "https://graph.microsoft.com/beta/$($PlatformType)/$Type('$($PolicyId)')/assign"
            $null = New-GraphPOSTRequest -uri $uri -tenantid $TenantFilter -type POST -body $AssignJSON

            # Build a friendly display name for the assigned groups
            $AssignedGroupsDisplay = if ($GroupNames -and @($GroupNames).Count -gt 0) {
                ($GroupNames -join ', ')
            } elseif ($GroupName) {
                $GroupName
            } elseif ($GroupIds -and @($GroupIds).Count -gt 0) {
                @($GroupIds) -join ', '
            } else {
                $null
            }

            $ExcludedGroupsDisplay = if ($ExcludeGroupNames -and @($ExcludeGroupNames).Count -gt 0) {
                ($ExcludeGroupNames -join ', ')
            } elseif ($ExcludeGroupIds -and @($ExcludeGroupIds).Count -gt 0) {
                ($ExcludeGroupIds -join ', ')
            } else {
                $ExcludeGroup
            }

            $ResultMessage = if ($ExcludedGroupsDisplay -and $AssignedGroupsDisplay) {
                "Successfully assigned group '$AssignedGroupsDisplay' and excluded group '$ExcludedGroupsDisplay' on Policy $PolicyId"
            } elseif ($ExcludedGroupsDisplay) {
                "Successfully updated exclusions to group '$ExcludedGroupsDisplay' on Policy $PolicyId"
            } elseif ($AssignmentDirection -eq 'exclude' -and $AssignmentMode -eq 'replace') {
                "Successfully cleared exclusions on Policy $PolicyId"
            } else {
                "Successfully assigned group '$AssignedGroupsDisplay' on Policy $PolicyId"
            }

            if ($ShouldProcess) {
                Write-LogMessage -headers $Headers -API $APIName -message $ResultMessage -Sev 'Info' -tenant $TenantFilter
            }
            return $ResultMessage
        }

    } catch {
        # Pending Intune multi-admin approval, already logged and scheduled for completion - not a failure.
        if ($_.Exception.Data['IntuneApprovalCode']) { throw }
        $ErrorMessage = Get-CippException -Exception $_
        Write-LogMessage -headers $Headers -API $APIName -message "Failed to assign $GroupName to Policy $PolicyId, using Platform $PlatformType and $Type. The error is:$($ErrorMessage.NormalizedError)" -Sev 'Error' -tenant $TenantFilter -LogData $ErrorMessage
        # Throw rather than return the message. A returned string is indistinguishable from success
        # to any caller that only watches for an exception, which is how a policy whose assignment
        # failed still got recorded as correctly assigned. Both callers already handle a throw:
        # Invoke-ExecAssignPolicy maps it to a status code, Set-CIPPIntunePolicy rethrows it.
        $FailMessage = "Failed to assign $GroupName to Policy $PolicyId. Error: $($ErrorMessage.NormalizedError)"
        # Keep a refusal typed so the endpoint answers 400, not 500.
        if ($_.Exception -is [System.ArgumentException]) { throw [System.ArgumentException]::new($FailMessage, $_.Exception) }
        throw $FailMessage
    }
}
