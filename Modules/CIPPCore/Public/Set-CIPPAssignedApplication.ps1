function Set-CIPPAssignedApplication {
    [CmdletBinding(SupportsShouldProcess = $true)]
    param(
        $GroupName,
        $ExcludeGroup,
        $ExcludeGroupIds,
        $ExcludeGroupNames,
        $Intent,
        $AppType,
        $ApplicationId,
        $TenantFilter,
        $GroupIds,
        $AssignmentMode = 'append',
        $AssignmentDirection,
        $APIName = 'Assign Application',
        $Headers,
        $AssignmentFilterName,
        $AssignmentFilterType = 'include',
        [switch]$AlsoAvailable
    )
    Write-Information "GroupName: $GroupName Intent: $Intent AppType: $AppType ApplicationId: $ApplicationId TenantFilter: $TenantFilter APIName: $APIName"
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
                $ErrorMessage = "No assignment filter found matching the name: $AssignmentFilterName. Application not assigned."
                Write-LogMessage -headers $Headers -API $APIName -message $ErrorMessage -sev 'Warning' -tenant $TenantFilter
                throw $ErrorMessage
            }
        }

        # Only these app types have an assignment settings type in Graph; any other (MSI line-of-business,
        # web link, Office, Edge) is rejected with "Invalid OData type" and must be sent without settings.
        $SettingsAppTypes = [System.Collections.Generic.HashSet[string]]::new(
            [string[]]@('androidManagedStore', 'iosDdmLob', 'iosDdmStore', 'iosDdmVpp', 'iosLob', 'iosStore', 'iosVpp', 'macOsDdmVpp', 'macOsLob', 'macOsVpp', 'microsoftStoreForBusiness', 'win32Catalog', 'win32Lob', 'winGet', 'windowsAppX', 'windowsAutoUpdateCatalog', 'windowsUniversalAppX'),
            [System.StringComparer]::OrdinalIgnoreCase
        )
        $assignmentSettings = $null
        $SettingsAppType = $null
        # TryGetValue returns the list's spelling: Graph type names are case-sensitive (macOSLobApp -> macOsLob).
        if ($AppType -and $SettingsAppTypes.TryGetValue([string]$AppType, [ref]$SettingsAppType)) {
            $assignmentSettings = @{
                '@odata.type' = "#microsoft.graph.$($SettingsAppType)AppAssignmentSettings"
            }

            switch ($AppType) {
                'Win32Lob' {
                    $assignmentSettings.notifications = 'hideAll'
                }
                'WinGet' {
                    $assignmentSettings.notifications = 'hideAll'
                }
                'macOsVpp' {
                    $assignmentSettings.useDeviceLicensing = $true
                }
                'iosVpp' {
                    $assignmentSettings.useDeviceLicensing = $true
                }
                default {
                    # No additional settings
                }
            }
        }

        # Build the assignment object. Explicit ids win over the name: GroupName doubles as the display
        # name of a picked group, and a group called 'AllDevices' must still resolve to that group.
        $AssignmentTarget = if ($GroupIds -and @($GroupIds).Count -gt 0) { 'GroupIds' } else { $GroupName }
        $MobileAppAssignment = switch ($AssignmentTarget) {
            'AllUsers' {
                @(@{
                        '@odata.type' = '#microsoft.graph.mobileAppAssignment'
                        target        = @{
                            '@odata.type' = '#microsoft.graph.allLicensedUsersAssignmentTarget'
                        }
                        intent        = $Intent
                        settings      = $assignmentSettings
                    })
                break
            }
            'AllDevices' {
                @(@{
                        '@odata.type' = '#microsoft.graph.mobileAppAssignment'
                        target        = @{
                            '@odata.type' = '#microsoft.graph.allDevicesAssignmentTarget'
                        }
                        intent        = $Intent
                        settings      = $assignmentSettings
                    })
                break
            }
            'AllDevicesAndUsers' {
                @(
                    @{
                        '@odata.type' = '#microsoft.graph.mobileAppAssignment'
                        target        = @{
                            '@odata.type' = '#microsoft.graph.allLicensedUsersAssignmentTarget'
                        }
                        intent        = $Intent
                        settings      = $assignmentSettings
                    },
                    @{
                        '@odata.type' = '#microsoft.graph.mobileAppAssignment'
                        target        = @{
                            '@odata.type' = '#microsoft.graph.allDevicesAssignmentTarget'
                        }
                        intent        = $Intent
                        settings      = $assignmentSettings
                    }
                )
            }
            default {
                $resolvedGroupIds = @()
                if ($PSBoundParameters.ContainsKey('GroupIds') -and $GroupIds) {
                    $resolvedGroupIds = $GroupIds
                } elseif ($GroupName) {
                    # Trim: the group name comes from free-text fields, and stray whitespace around
                    # a name would otherwise silently resolve to no groups at all.
                    $GroupNames = @($GroupName.Split(',').Trim() | Where-Object { $_ })
                    $resolvedGroupIds = New-GraphGetRequest -uri 'https://graph.microsoft.com/beta/groups?$top=999&$select=id,displayName' -tenantid $TenantFilter | ForEach-Object {
                        $Group = $_
                        foreach ($SingleName in $GroupNames) {
                            if ($Group.displayName -like ($SingleName -replace '\[', '`[' -replace '\]', '`]')) {
                                $Group.id
                            }
                        }
                    }
                    Write-Information "found $($resolvedGroupIds) groups"
                }

                # Only panic when an include target was actually requested. Exclude-only
                # assignments legitimately resolve to no include groups here.
                $IncludeRequested = $GroupName -or ($GroupIds -and @($GroupIds).Count -gt 0)
                if (-not $resolvedGroupIds -and $IncludeRequested) {
                    $SearchedFor = if ($GroupNames) { @($GroupNames) -join ', ' } else { @($GroupIds) -join ', ' }
                    throw "No matching groups resolved for assignment request. Searched for: $SearchedFor"
                }

                foreach ($Group in $resolvedGroupIds) {
                    @{
                        '@odata.type' = '#microsoft.graph.mobileAppAssignment'
                        target        = @{
                            '@odata.type' = '#microsoft.graph.groupAssignmentTarget'
                            groupId       = $Group
                        }
                        intent        = $Intent
                        settings      = $assignmentSettings
                    }
                }
            }
        }

        # Normalize to an array so appending exclusions appends an element rather than
        # merging hashtable keys (a single include group makes the switch return a scalar).
        # Filter nulls so an exclude-only assignment doesn't carry an empty placeholder.
        $MobileAppAssignment = [System.Collections.Generic.List[object]]@($MobileAppAssignment | Where-Object { $_ })

        # Intune rejects two intents on one target, so Available (All Users) only joins a required assignment that leaves All Users free.
        $AddAvailable = $AlsoAvailable -and $Intent -eq 'Required' -and $MobileAppAssignment.Count -gt 0 -and '#microsoft.graph.allLicensedUsersAssignmentTarget' -notin $MobileAppAssignment.target.'@odata.type'
        if ($AddAvailable) {
            $MobileAppAssignment.Add(@{
                    '@odata.type' = '#microsoft.graph.mobileAppAssignment'
                    target        = @{
                        '@odata.type' = '#microsoft.graph.allLicensedUsersAssignmentTarget'
                    }
                    intent        = 'available'
                    settings      = $assignmentSettings
                })
        }

        # Add exclusion group assignments
        if ($ExcludeGroup -or ($ExcludeGroupIds -and @($ExcludeGroupIds).Count -gt 0)) {
            # Prefer explicit group IDs (from the picker); fall back to name resolution
            # for templates/wizards/API callers that still send ExcludeGroup names.
            if ($ExcludeGroupIds -and @($ExcludeGroupIds).Count -gt 0) {
                Write-Information "Excluding group(s) by id from application assignment: $($ExcludeGroupIds -join ', ')"
                $ResolvedExcludeIds = @($ExcludeGroupIds)
            } else {
                Write-Information "Excluding group(s) from application assignment: $ExcludeGroup"
                $RequestedExcludeNames = @($ExcludeGroup.Split(',').Trim() | Where-Object { $_ })
                $AllGroups = @(New-GraphGetRequest -uri 'https://graph.microsoft.com/beta/groups?$top=999&$select=id,displayName' -tenantid $TenantFilter)
                $ResolvedExcludeIds = [System.Collections.Generic.List[string]]::new()
                $ExcludeGroupNames = [System.Collections.Generic.List[string]]::new()
                $UnresolvedExcludeNames = [System.Collections.Generic.List[string]]::new()
                foreach ($SingleName in $RequestedExcludeNames) {
                    $Pattern = $SingleName -replace '\[', '`[' -replace '\]', '`]'
                    $Matched = $AllGroups.Where({ $_.displayName -like $Pattern })
                    if ($Matched.Count -eq 0) { $UnresolvedExcludeNames.Add($SingleName) }
                    foreach ($m in $Matched) {
                        $ResolvedExcludeIds.Add($m.id)
                        $ExcludeGroupNames.Add($m.displayName)
                    }
                }
                # An unresolved exclusion must not fall through to a broader assignment.
                if ($UnresolvedExcludeNames.Count -gt 0) {
                    $ErrorMessage = "No groups found matching the specified exclude group name(s): $($UnresolvedExcludeNames -join ', '). Application not assigned."
                    Write-LogMessage -headers $Headers -API $APIName -message $ErrorMessage -sev 'Warning' -tenant $TenantFilter
                    throw $ErrorMessage
                }
            }

            $ExclusionIntents = @($Intent; if ($AddAvailable) { 'available' })
            foreach ($egid in $ResolvedExcludeIds) {
                foreach ($ExclusionIntent in $ExclusionIntents) {
                    # Graph rejects 'settings' on exclusion targets:
                    # "Exclusion assignment does not support MobileAppAssignment Settings."
                    $MobileAppAssignment.Add(@{
                            '@odata.type' = '#microsoft.graph.mobileAppAssignment'
                            target        = @{
                                '@odata.type' = '#microsoft.graph.exclusionGroupAssignmentTarget'
                                groupId       = $egid
                            }
                            intent        = $ExclusionIntent
                        })
                }
            }
        }

        # Add assignment filter to each assignment if specified
        if ($ResolvedFilterId) {
            Write-Information "Adding assignment filter $ResolvedFilterId with type $AssignmentFilterType to assignments"
            foreach ($assignment in $MobileAppAssignment) {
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
                $ExistingAssignments = New-GraphGetRequest -uri "https://graph.microsoft.com/beta/deviceAppManagement/mobileApps/$($ApplicationId)/assignments" -tenantid $TenantFilter
            } catch {
                $ErrorMessage = "Unable to retrieve existing assignments for $ApplicationId. Existing assignments must be preserved for assignment mode '$AssignmentMode' and direction '$AssignmentDirection'. Aborting to avoid removing assignments. Error: $($_.Exception.Message)"
                Write-Warning $ErrorMessage
                throw $ErrorMessage
            }
        }

        # Decide which existing assignments to carry forward.
        $KeptAssignments = [System.Collections.Generic.List[object]]::new()
        if ($ExistingAssignments) {
            foreach ($ExistingAssignment in @($ExistingAssignments)) {
                $ExistingType = $ExistingAssignment.target.'@odata.type'
                $Keep = if ($AssignmentMode -eq 'replace' -and $DirectionScoped) {
                    # Direction-scoped replace: drop every target of the edited direction, keep the other.
                    # Exclude keeps All Users / All Devices, the exclusions narrow them.
                    $ExistingType -notin $EditedTypes
                } else {
                    # Append: keep existing unless the new set overrides the same group/target.
                    switch ($ExistingType) {
                        '#microsoft.graph.groupAssignmentTarget' { $ExistingAssignment.target.groupId -notin $MobileAppAssignment.target.groupId }
                        '#microsoft.graph.exclusionGroupAssignmentTarget' { $ExistingAssignment.target.groupId -notin $MobileAppAssignment.target.groupId }
                        default { $ExistingType -notin $MobileAppAssignment.target.'@odata.type' }
                    }
                }
                if ($Keep) {
                    $KeptAssignments.Add($ExistingAssignment)
                }
            }
        }

        $FinalAssignments = [System.Collections.Generic.List[object]]::new()
        if ($PreserveExisting) {
            # Rebuild each assignment, omitting 'settings' on exclusion targets (Graph rejects it).
            $AddAssignment = {
                param($a)
                $entry = @{
                    '@odata.type' = '#microsoft.graph.mobileAppAssignment'
                    target        = $a.target
                    intent        = $a.intent
                }
                if ($a.target.'@odata.type' -ne '#microsoft.graph.exclusionGroupAssignmentTarget' -and $null -ne $a.settings) {
                    $entry.settings = $a.settings
                }
                $FinalAssignments.Add($entry)
            }

            $KeptAssignments | ForEach-Object { & $AddAssignment $_ }
            $MobileAppAssignment | ForEach-Object { & $AddAssignment $_ }
        } else {
            $FinalAssignments = $MobileAppAssignment
        }

        $DefaultAssignmentObject = [PSCustomObject]@{
            mobileAppAssignments = @(
                $FinalAssignments
            )
        }
        $ShouldProcess = $PSCmdlet.ShouldProcess($GroupName, "Assigning Application $ApplicationId")
        if ($ShouldProcess) {
            Start-Sleep -Seconds 1
            $null = New-GraphPOSTRequest -uri "https://graph.microsoft.com/beta/deviceAppManagement/mobileApps/$($ApplicationId)/assign" -tenantid $TenantFilter -type POST -body ($DefaultAssignmentObject | ConvertTo-Json -Compress -Depth 10)
        }

        $AssignedGroupsDisplay = if ($GroupName) {
            $GroupName
        } elseif ($GroupIds -and @($GroupIds).Count -gt 0) {
            @($GroupIds) -join ', '
        }

        $ExcludedGroupsDisplay = if ($ExcludeGroupNames -and @($ExcludeGroupNames).Count -gt 0) {
            @($ExcludeGroupNames) -join ', '
        } elseif ($ExcludeGroupIds -and @($ExcludeGroupIds).Count -gt 0) {
            @($ExcludeGroupIds) -join ', '
        } else {
            $ExcludeGroup
        }

        $ResultMessage = if ($ExcludedGroupsDisplay -and $AssignedGroupsDisplay) {
            "Assigned Application $ApplicationId to $AssignedGroupsDisplay excluding group '$ExcludedGroupsDisplay'"
        } elseif ($ExcludedGroupsDisplay) {
            "Updated exclusions for Application $ApplicationId to group '$ExcludedGroupsDisplay'"
        } elseif ($AssignmentDirection -eq 'exclude' -and $AssignmentMode -eq 'replace') {
            "Cleared exclusions for Application $ApplicationId"
        } else {
            "Assigned Application $ApplicationId to $AssignedGroupsDisplay"
        }
        if ($AddAvailable) { $ResultMessage = "$ResultMessage, and made it available to all users in Company Portal" }

        if ($ShouldProcess) {
            Write-LogMessage -headers $Headers -API $APIName -message $ResultMessage -Sev 'Info' -tenant $TenantFilter
        }
        return $ResultMessage
    } catch {
        $ErrorMessage = Get-CippException -Exception $_
        Write-LogMessage -headers $Headers -API $APIName -message "Could not assign application $ApplicationId to $GroupName. Error: $($ErrorMessage.NormalizedError)" -Sev 'Error' -tenant $TenantFilter -LogData $ErrorMessage
        throw "Could not assign application $ApplicationId to $GroupName. Error: $($ErrorMessage.NormalizedError)"
    }
}
