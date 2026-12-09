function Import-CommunityTemplate {
    <#
    .FUNCTIONALITY
        Internal
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory = $true)]
        $Template,
        $SHA,
        $MigrationTable,
        $LocationData,
        $Source,
        $Path,
        [switch]$Force,
        # A one-off import from the catalog. The row keeps SHA/Source for the catalog badges but is
        # not shown as synced, and callers without this switch (the scheduled sync) leave it alone.
        [switch]$ManualImport
    )

    $Table = Get-CippTable -TableName 'templates'
    $StatusMessage = $null

    try {
        if ($Template.RowKey) {
            Write-Information "This is going to be a direct write to table, it's a CIPP template. We're writing $($Template.RowKey)"
            # LinkedTemplates is the repo file's manifest of the templates it links, not a table column
            # ManualImport is local state, never taken from the repo file
            $Template = $Template | Select-Object * -ExcludeProperty Timestamp, LinkedTemplates, ManualImport, CompleteSnapshotHash

            # Support both objects and json string in repo (support pretty printed json in repo)
            if (Test-Json $Template.JSON -ErrorAction SilentlyContinue) {
                $NewJSON = $Template.JSON | ConvertFrom-Json
            } else {
                $NewJSON = $Template.JSON
            }
            if ($Template.PartitionKey -eq 'DlpCompliancePolicyTemplate' -and $NewJSON -is [System.Management.Automation.PSCustomObject]) {
                $NewJSON.PSObject.Properties.Remove('CompleteSnapshot')
            } elseif ($Template.PartitionKey -eq 'DlpCompliancePolicyTemplate' -and $NewJSON -is [System.Collections.IDictionary]) {
                foreach ($Key in @($NewJSON.Keys)) { if ($Key -eq 'CompleteSnapshot') { $NewJSON.Remove($Key) } }
            }

            # Check for existing object
            $Existing = Get-CIPPAzDataTableEntity @Table -Filter "RowKey eq '$(ConvertTo-CIPPODataFilterValue -Value $Template.RowKey)' and PartitionKey eq '$(ConvertTo-CIPPODataFilterValue -Value $Template.PartitionKey)'" -ErrorAction SilentlyContinue

            if ($Existing) {
                if ($Existing.ManualImport -eq $true -and -not $ManualImport -and -not $Force) {
                    $StatusMessage = "Template '$($Template.RowKey)' was imported manually and is not updated by the sync. Skipping import."
                    Write-Information $StatusMessage
                    return $StatusMessage
                }

                # This write is a full replace keyed on RowKey, so an unchanged repo file would
                # silently revert edits made in CIPP. Only write when the SHA moved, or when -Force
                # makes the overwrite explicit.
                if ($Existing.SHA -eq $SHA -and -not $Force) {
                    $StatusMessage = "Template '$($Template.RowKey)' from source '$Source' is already up to date. Skipping import."
                    Write-Information $StatusMessage
                    return $StatusMessage
                }

                # Package membership is assigned in CIPP and never carried in the repo file, so the
                # replace has to bring it across or the template drops out of its package.
                if ($Existing.Package -and -not $Template.Package) {
                    $Template | Add-Member -MemberType NoteProperty -Name Package -Value $Existing.Package -Force
                }

                if ($Existing.PartitionKey -eq 'StandardsTemplateV2') {
                    # Convert existing JSON to object for updates
                    if (Test-Json $Existing.JSON -ErrorAction SilentlyContinue) {
                        $ExistingJSON = $Existing.JSON | ConvertFrom-Json
                    } else {
                        $ExistingJSON = $Existing.JSON
                    }
                    # Extract existing tenantFilter and excludedTenants
                    $tenantFilter = $ExistingJSON.tenantFilter
                    $excludedTenants = $ExistingJSON.excludedTenants
                    $NewJSON | Add-Member -NotePropertyName tenantFilter -NotePropertyValue $tenantFilter -Force
                    $NewJSON | Add-Member -NotePropertyName excludedTenants -NotePropertyValue $excludedTenants -Force
                }
            }

            if ($Template.PartitionKey -eq 'StandardsTemplateV2') {
                # Assigned standards templates run on a schedule, so assigning tenants needs the standards permission ($null = scheduled sync)
                $CallerPermissions = Get-CippRequestAllowedPermissions
                $Assigned = @($NewJSON.tenantFilter | Where-Object { "$($_.value ?? $_)" -notin @('', 'Template Tenant') })
                if ($null -ne $CallerPermissions -and $CallerPermissions -notcontains 'Tenant.Standards.ReadWrite' -and $Assigned.Count -gt 0) {
                    if ($Existing) {
                        throw [System.UnauthorizedAccessException]::new("Your role can't update standards template '$($Template.RowKey)', because it is assigned to tenants and you don't have Tenant.Standards.ReadWrite.")
                    }
                    $NewJSON | Add-Member -NotePropertyName tenantFilter -NotePropertyValue @(@{ label = 'Template Tenant'; value = 'Template Tenant' }) -Force
                    $NewJSON | Add-Member -NotePropertyName excludedTenants -NotePropertyValue @() -Force
                }

                # The row keeps either the file's tenants or the existing row's, so a restricted caller needs all of them in scope
                $OutOfScope = @(Get-CIPPBaselineOutOfScopeAssignment -Assignments @($NewJSON.tenantFilter) | Select-Object -Unique)
                if ($OutOfScope.Count -gt 0) {
                    throw [System.UnauthorizedAccessException]::new("Your role can't import this template, because it is assigned to tenants outside your access: $($OutOfScope -join ', ').")
                }
            }

            if ($Template.PartitionKey -eq 'AppApprovalTemplate') {
                # Extract the Permission Set name,id,permissions from the JSON and add to the AppPermissions table
                $AppPermissionsTable = Get-CIPPTable -TableName 'AppPermissions'
                $Permissions = $NewJSON.Permissions
                $Entity = @{
                    'PartitionKey' = 'Templates'
                    'RowKey'       = $NewJSON.PermissionSetId
                    'TemplateName' = $NewJSON.PermissionSetName
                    'Permissions'  = [string]($Permissions | ConvertTo-Json -Depth 10 -Compress)
                    'UpdatedBy'    = $NewJSON.UpdatedBy ?? $NewJSON.CreatedBy ?? 'System'
                }
                $null = Add-CIPPAzDataTableEntity @AppPermissionsTable -Entity $Entity -Force
                Write-Information 'Added App Permissions to AppPermissions table'
            }

            # Re-compress JSON and save to table
            $NewJSON = [string]($NewJSON | ConvertTo-Json -Depth 100 -Compress)
            $Template.JSON = $NewJSON
            $Template | Add-Member -MemberType NoteProperty -Name SHA -Value $SHA -Force
            $Template | Add-Member -MemberType NoteProperty -Name Source -Value $Source -Force
            if ($Path) {
                $Template | Add-Member -MemberType NoteProperty -Name SourcePath -Value $Path -Force
            }
            # Updating a row the sync owns from the catalog must not take it out of the sync
            if ($ManualImport -and $Template.PartitionKey -in 'IntuneTemplate', 'CATemplate' -and (-not $Existing -or $Existing.ManualImport -eq $true)) {
                $Template | Add-Member -MemberType NoteProperty -Name ManualImport -Value $true -Force
            }
            if ($Template.PartitionKey -eq 'StandardsTemplateV2') {
                $Template | Add-Member -MemberType NoteProperty -Name ContentHash -Value (Get-CIPPTemplateContentHash -JSON $NewJSON) -Force
            }
            Add-CIPPAzDataTableEntity @Table -Entity $Template -Force

            if ($Existing -and $Existing.SHA -ne $SHA) {
                $StatusMessage = "Updated template '$($Template.RowKey)' from source '$Source' (SHA changed)."
            } elseif ($Existing) {
                # Only reachable with -Force; the unchanged case returned above.
                $StatusMessage = "Overwrote template '$($Template.RowKey)' from source '$Source' (forced)."
            } else {
                $StatusMessage = "Created template '$($Template.RowKey)' from source '$Source'."
            }
        } else {
            if ("$($Template.'@odata.type')" -like '*NamedLocation') {
                $StatusMessage = "'$($Template.displayName)' is a named location, not a template. Named locations are brought in with the Conditional Access templates that use them."
                Write-Information $StatusMessage
                return $StatusMessage
            }
            $id = [guid]::NewGuid().ToString()
            if ($Template.mailNickname) { $Type = 'Group' }
            if ($Template.'@odata.type' -like '*conditionalAccessPolicy*') { $Type = 'ConditionalAccessPolicy' }
            Write-Information "The type is $Type"

            switch -Wildcard ($Type) {
                '*Group*' {
                    # Check for duplicate template
                    $DuplicateFilter = "PartitionKey eq 'GroupTemplate'"
                    $ExistingTemplates = Get-CIPPAzDataTableEntity @Table -Filter $DuplicateFilter -ErrorAction SilentlyContinue
                    $Duplicate = $ExistingTemplates | Where-Object {
                        try {
                            $ExistingJSON = if (Test-Json $_.JSON -ErrorAction SilentlyContinue) {
                                $_.JSON | ConvertFrom-Json
                            } else {
                                $_.JSON
                            }
                            $ExistingJSON.Displayname -eq $Template.displayName -and $_.Source -eq $Source
                        } catch {
                            $false
                        }
                    } | Select-Object -First 1

                    if ($Duplicate -and $Duplicate.SHA -eq $SHA -and -not $Force) {
                        $StatusMessage = "Group template '$($Template.displayName)' from source '$Source' is already up to date. Skipping import."
                        Write-Information $StatusMessage
                        break
                    }

                    # On update, reuse the existing GUID so the JSON-embedded GUID stays in
                    # sync with the table RowKey (see the Intune path below for the full rationale).
                    $TemplateGuid = if ($Duplicate) { $Duplicate.GUID } else { $id }

                    $RawJsonObj = [PSCustomObject]@{
                        Displayname     = $Template.displayName
                        Description     = $Template.Description
                        MembershipRules = $Template.membershipRule
                        username        = $Template.mailNickname
                        GUID            = $TemplateGuid
                        groupType       = 'generic'
                    } | ConvertTo-Json -Depth 100

                    if ($Duplicate) {
                        $StatusMessage = "Updating Group template '$($Template.displayName)' from source '$Source' (SHA changed)."
                        Write-Information $StatusMessage
                    } else {
                        $StatusMessage = "Created Group template '$($Template.displayName)' from source '$Source'."
                    }

                    $entity = @{
                        JSON         = "$RawJsonObj"
                        PartitionKey = 'GroupTemplate'
                        SHA          = $SHA
                        GUID         = $TemplateGuid
                        RowKey       = if ($Duplicate) { $Duplicate.RowKey } else { $id }
                        Source       = $Source
                    }
                    if ($Path) { $entity.SourcePath = $Path }
                    # Full replace: keep the CIPP-assigned Package.
                    if ($Duplicate -and $Duplicate.Package) { $entity.Package = $Duplicate.Package }
                    Add-CIPPAzDataTableEntity @Table -Entity $entity -Force
                    break
                }
                '*conditionalAccessPolicy*' {
                    Write-Information $MigrationTable
                    $Template = ([pscustomobject]$Template) | ForEach-Object {
                        $NonEmptyProperties = $_.psobject.Properties | Where-Object { $null -ne $_.Value } | Select-Object -ExpandProperty Name
                        $_ | Select-Object -Property $NonEmptyProperties
                    }
                    $Template = $Template | Select-Object * -ExcludeProperty lastModifiedDateTime, 'assignments', '#microsoft*', '*@odata.navigationLink', '*@odata.associationLink', '*@odata.context', 'ScopeTagIds', 'supportsScopeTags', 'createdDateTime', '@odata.id', '@odata.editLink', '*odata.type', 'roleScopeTagIds@odata.type', createdDateTime, 'createdDateTime@odata.type', 'templateId'
                    Remove-ODataProperties -Object $Template

                    $LocationInfo = [system.collections.generic.list[object]]::new()
                    if ($LocationData) {
                        $LocationData | ForEach-Object {
                            if ($Template.conditions.locations.includeLocations -contains $_.id -or $Template.conditions.locations.excludeLocations -contains $_.id) {
                                Write-Information "Adding location info for location ID $($_.id)"
                                $LocationInfo.Add($_)
                            }
                        }
                        if ($LocationInfo.Count -gt 0) {
                            $Template | Add-Member -MemberType NoteProperty -Name LocationInfo -Value $LocationInfo -Force
                        }
                    }

                    $RawJson = ConvertTo-Json -InputObject $Template -Depth 100 -Compress

                    Write-Information "Raw JSON before ID replacement: $RawJson"
                    #Replace the ids with the displayname by using the migration table, this is a simple find and replace each instance in the JSON.
                    $MigrationTable.objects | ForEach-Object {
                        if ($RawJson -match $_.ID) {
                            $RawJson = $RawJson.Replace($_.ID, $($_.DisplayName))
                        }
                    }

                    # Check for duplicate template
                    $DuplicateFilter = "PartitionKey eq 'CATemplate'"
                    $ExistingTemplates = Get-CIPPAzDataTableEntity @Table -Filter $DuplicateFilter -ErrorAction SilentlyContinue
                    # The repo path survives a rename in CIPP, so it is matched before the name.
                    # A row without a SHA was detached by an edit and is left alone.
                    $Duplicate = if ($Path) { $ExistingTemplates | Where-Object { $_.SourcePath -eq $Path -and $_.Source -eq $Source -and $_.SHA } | Select-Object -First 1 }
                    if (-not $Duplicate) {
                        $Duplicate = $ExistingTemplates | Where-Object {
                            try {
                                $ExistingJSON = if (Test-Json $_.JSON -ErrorAction SilentlyContinue) {
                                    $_.JSON | ConvertFrom-Json
                                } else {
                                    $_.JSON
                                }
                                $ExistingJSON.displayName -eq $Template.displayName -and $_.Source -eq $Source
                            } catch {
                                $false
                            }
                        } | Select-Object -First 1
                    }

                    if ($Duplicate.ManualImport -eq $true -and -not $ManualImport -and -not $Force) {
                        $StatusMessage = "Conditional Access template '$($Template.displayName)' was imported manually and is not updated by the sync. Skipping import."
                        Write-Information $StatusMessage
                        break
                    }

                    if ($Duplicate -and $Duplicate.SHA -eq $SHA -and -not $Force) {
                        $StatusMessage = "Conditional Access template '$($Template.displayName)' from source '$Source' is already up to date. Skipping import."
                        Write-Information $StatusMessage
                        break
                    }

                    if ($Duplicate) {
                        $StatusMessage = "Updating Conditional Access template '$($Template.displayName)' from source '$Source' (SHA changed)."
                        Write-Information $StatusMessage
                    } else {
                        $StatusMessage = "Created Conditional Access template '$($Template.displayName)' from source '$Source'."
                    }

                    $entity = @{
                        JSON         = "$RawJson"
                        PartitionKey = 'CATemplate'
                        SHA          = $SHA
                        GUID         = if ($Duplicate) { $Duplicate.GUID } else { $id }
                        RowKey       = if ($Duplicate) { $Duplicate.RowKey } else { $id }
                        Source       = $Source
                    }
                    if ($Path) { $entity.SourcePath = $Path }
                    # Updating a row the sync owns from the catalog must not take it out of the sync
                    if ($ManualImport -and (-not $Duplicate -or $Duplicate.ManualImport -eq $true)) { $entity.ManualImport = $true }
                    # Full replace: keep the CIPP-assigned Package.
                    if ($Duplicate -and $Duplicate.Package) { $entity.Package = $Duplicate.Package }
                    Write-Information "Final entity: $($entity | ConvertTo-Json -Depth 10)"

                    Add-CIPPAzDataTableEntity @Table -Entity $entity -Force
                    break
                }
                default {
                    $URLName = switch -Wildcard ($Template.'@odata.id') {
                        '*CompliancePolicies*' { 'DeviceCompliancePolicies' }
                        '*deviceConfigurations*' { 'Device' }
                        '*DriverUpdateProfiles*' { 'windowsDriverUpdateProfiles' }
                        '*SettingsCatalog*' { 'Catalog' }
                        '*configurationPolicies*' { 'Catalog' }
                        '*managedAppPolicies*' { 'AppProtection' }
                        '*deviceAppManagement*' { 'AppProtection' }
                    }

                    # Fallback: infer type from template content when @odata.id is missing or unrecognized
                    if (-not $URLName) {
                        $odataType = $Template.'@odata.type'
                        $URLName = if ($null -ne $Template.settings -and $null -ne $Template.technologies) { 'Catalog' }
                            elseif ($null -ne $Template.scheduledActionsForRule -or $odataType -match 'CompliancePolicy') { 'DeviceCompliancePolicies' }
                            elseif ($odataType -match 'windowsDriverUpdateProfile') { 'windowsDriverUpdateProfiles' }
                            elseif ($odataType -match 'ManagedApp|managedAppProtection') { 'AppProtection' }
                            elseif ($odataType -match 'deviceConfiguration|#microsoft\.graph\.\w+Configuration$') { 'Device' }
                            else { $null }
                        if ($URLName) {
                            Write-Information "Inferred Intune template type '$URLName' from content structure for '$($Template.displayName ?? $Template.Name)'"
                        }
                    }

                    $RawJson = $Template | Select-Object * -ExcludeProperty id, lastModifiedDateTime, 'assignments', '#microsoft*', '*@odata.navigationLink', '*@odata.associationLink', '*@odata.context', 'ScopeTagIds', 'supportsScopeTags', 'createdDateTime', '@odata.id', '@odata.editLink', 'lastModifiedDateTime@odata.type', 'roleScopeTagIds@odata.type', createdDateTime, 'createdDateTime@odata.type'
                    Remove-ODataProperties -Object $RawJson
                    $RawJson = $RawJson | ConvertTo-Json -Depth 100 -Compress

                    #create a new template
                    $DisplayName = $Template.displayName ?? $template.Name

                    $Validation = Test-CIPPIntuneTemplate -RawJSON $RawJson -TemplateType $URLName -DisplayName $DisplayName
                    if (-not $Validation.IsValid) {
                        $StatusMessage = "Intune template '$DisplayName' from source '$Source' was not imported: $($Validation.Errors -join ' ')"
                        Write-Warning $StatusMessage
                        return $StatusMessage
                    }

                    # Check for duplicate template
                    $DuplicateFilter = "PartitionKey eq 'IntuneTemplate'"
                    $ExistingTemplates = Get-CIPPAzDataTableEntity @Table -Filter $DuplicateFilter -ErrorAction SilentlyContinue
                    # The repo path survives a rename in CIPP, so it is matched before the name.
                    # A row without a SHA was detached by an edit and is left alone.
                    $Duplicate = if ($Path) { $ExistingTemplates | Where-Object { $_.SourcePath -eq $Path -and $_.Source -eq $Source -and $_.SHA } | Select-Object -First 1 }
                    if (-not $Duplicate) {
                        $Duplicate = $ExistingTemplates | Where-Object {
                            try {
                                $ExistingJSON = if (Test-Json $_.JSON -ErrorAction SilentlyContinue) {
                                    $_.JSON | ConvertFrom-Json
                                } else {
                                    $_.JSON
                                }
                                $ExistingJSON.Displayname -eq $DisplayName -and $_.Source -eq $Source
                            } catch {
                                $false
                            }
                        } | Select-Object -First 1
                    }

                    # On update, reuse the existing template's GUID so the GUID embedded
                    # in the JSON blob stays in sync with the table RowKey. Minting a fresh
                    # GUID here desyncs the two: the standards engine resolves templates by
                    # RowKey, while the template picker surfaces the JSON GUID, so the drift
                    # would point at a GUID that no longer matches any RowKey.
                    $TemplateGuid = if ($Duplicate) { $Duplicate.GUID } else { $id }

                    $RawJsonObj = [PSCustomObject]@{
                        Displayname = $DisplayName
                        Description = $Template.Description
                        RAWJson     = $RawJson
                        Type        = $URLName
                        GUID        = $TemplateGuid
                    } | ConvertTo-Json -Depth 100 -Compress

                    if ($Duplicate.ManualImport -eq $true -and -not $ManualImport -and -not $Force) {
                        $StatusMessage = "Intune template '$DisplayName' was imported manually and is not updated by the sync. Skipping import."
                        Write-Information $StatusMessage
                        return $StatusMessage
                    }

                    if ($Duplicate -and $Duplicate.SHA -eq $SHA -and -not $Force) {
                        $StatusMessage = "Intune template '$DisplayName' from source '$Source' is already up to date. Skipping import."
                        Write-Information $StatusMessage
                        return $StatusMessage
                    }

                    if ($Duplicate) {
                        $StatusMessage = "Updating Intune template '$DisplayName' from source '$Source' (SHA changed)."
                        Write-Information $StatusMessage
                    } else {
                        $StatusMessage = "Created Intune template '$DisplayName' from source '$Source'."
                    }

                    $entity = @{
                        JSON         = "$RawJsonObj"
                        PartitionKey = 'IntuneTemplate'
                        SHA          = $SHA
                        GUID         = $TemplateGuid
                        RowKey       = if ($Duplicate) { $Duplicate.RowKey } else { $id }
                        Source       = $Source
                    }
                    if ($Path) { $entity.SourcePath = $Path }
                    # Updating a row the sync owns from the catalog must not take it out of the sync
                    if ($ManualImport -and (-not $Duplicate -or $Duplicate.ManualImport -eq $true)) { $entity.ManualImport = $true }

                    if ($Duplicate -and $Duplicate.Package) {
                        $entity.Package = $Duplicate.Package
                    }

                    Add-CIPPAzDataTableEntity @Table -Entity $entity -Force

                }
            }
        }
    } catch {
        if ($_.Exception -is [System.UnauthorizedAccessException]) { throw }
        $StatusMessage = "Community template import failed. Error: $($_.Exception.Message)"
        Write-Warning $StatusMessage
        Write-Information $_.InvocationInfo.PositionMessage
    }

    return $StatusMessage
}
