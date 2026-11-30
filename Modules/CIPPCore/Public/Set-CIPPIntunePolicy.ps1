function Set-CIPPIntunePolicy {
    param (
        [Parameter(Mandatory = $true)]
        $TemplateType,
        $Description,
        $DisplayName,
        $RawJSON,
        $AssignTo,
        $ExcludeGroup,
        # Group ids from the deploy drawer's single-tenant picker. When present they win over the
        # name-based AssignTo/ExcludeGroup resolution inside Set-CIPPAssignedPolicy.
        $GroupIds,
        $ExcludeGroupIds,
        $Headers,
        $APIName = 'Set-CIPPIntunePolicy',
        $TenantFilter,
        $AssignmentFilterName,
        $AssignmentFilterType = 'include',
        [array]$ReusableSettings,
        [int]$LevenshteinDistance = 0,
        # 'append' (default) adds the requested assignments and leaves everything else in place.
        # 'replace' makes the policy's assignments exactly what was requested - used by callers that
        # own the assignment, so that a comparison demanding an exact set is actually satisfiable.
        [ValidateSet('append', 'replace')]
        [string]$AssignmentMode = 'append'
    )

    $RawJSON = Get-CIPPTextReplacement -TenantFilter $TenantFilter -Text $RawJSON -EscapeForJson

    if ($LevenshteinDistance -gt 5) {
        Write-LogMessage -headers $Headers -API $APIName -tenant $TenantFilter -message "LevenshteinDistance is set to $LevenshteinDistance. Values above 5 can match unrelated policies; use with caution." -Sev Warning
    }

    try {
        if ([string]::IsNullOrWhiteSpace($RawJSON)) {
            throw "The template contains no policy JSON (RAWJson is empty). The stored template row is corrupt, or a same-named duplicate row shadowed the one selected. Delete the broken copy of this template and recreate it."
        }
        # Built before the write so that, on a tenant with Intune multi-admin approval, the
        # approval retry can assign the policy once the deferred create or update completes.
        $AssignParams = $null
        if ($AssignTo) {
            $AssignParams = @{
                GroupName      = $AssignTo
                ExcludeGroup   = $ExcludeGroup
                AssignmentMode = $AssignmentMode
            }
            # '@($null).Count' is 1, so test the value before counting it.
            if ($GroupIds -and @($GroupIds).Count -gt 0) { $AssignParams.GroupIds = @($GroupIds) }
            if ($ExcludeGroupIds -and @($ExcludeGroupIds).Count -gt 0) { $AssignParams.ExcludeGroupIds = @($ExcludeGroupIds) }

            if ($AssignmentFilterName) {
                $AssignParams.AssignmentFilterName = $AssignmentFilterName
                $AssignParams.AssignmentFilterType = $AssignmentFilterType
            }
        }
        switch ($TemplateType) {
            'AppProtection' {
                $PlatformType = 'deviceAppManagement'
                $PolicyFile = $RawJSON | ConvertFrom-Json
                $TemplateTypeURL = Get-CIPPAppProtectionPolicyUrl -Policy $PolicyFile
                if (-not $TemplateTypeURL) {
                    throw "App Protection template '$DisplayName' identifies no platform - it carries no @odata.type, no @odata.context and no platform-specific settings - so the policy type cannot be determined. Recreate the template or re-run the template sync."
                }
                $Null = $PolicyFile | Add-Member -MemberType NoteProperty -Name 'description' -Value $Description -Force
                $null = $PolicyFile | Add-Member -MemberType NoteProperty -Name 'displayName' -Value $DisplayName -Force
                $TargetApps = @(foreach ($App in $PolicyFile.apps) { if ($App.mobileAppIdentifier) { @{ mobileAppIdentifier = $App.mobileAppIdentifier } } })
                # Read-only properties Graph echoes back on a GET. They are carried in the template
                # because the capture keeps the payload whole, and Graph rejects them on the way in.
                $PolicyFile = $PolicyFile | Select-Object * -ExcludeProperty 'apps', id, createdDateTime, lastModifiedDateTime, version, '@odata.context', isAssigned, deployedAppCount
                $RawJSON = ConvertTo-Json -InputObject $PolicyFile -Depth 20
                $CheckExististing = New-GraphGETRequest -uri "https://graph.microsoft.com/beta/$PlatformType/$TemplateTypeURL" -tenantid $TenantFilter
                $FuzzyResult = Find-CIPPFuzzyPolicyMatch -DisplayName $DisplayName -ExistingPolicies $CheckExististing -MaxDistance $LevenshteinDistance
                if ($FuzzyResult) {
                    $PostType = 'edited'
                    $ExistingID = $FuzzyResult.Policy
                    if ($FuzzyResult.MatchType -eq 'fuzzy') {
                        Write-LogMessage -headers $Headers -API $APIName -tenant $TenantFilter -message "Fuzzy matched policy '$($FuzzyResult.OriginalName)' for template '$DisplayName' (distance=$($FuzzyResult.Distance))" -Sev Info
                    }
                    # Windows policies read this unset enum back as null, and accept null on create but not on PATCH.
                    $PatchJSON = if ($null -eq $PolicyFile.appActionIfUnableToAuthenticateUser) { ConvertTo-Json -InputObject ($PolicyFile | Select-Object * -ExcludeProperty appActionIfUnableToAuthenticateUser) -Depth 20 } else { $RawJSON }
                    $CreateRequest = New-GraphPOSTRequest -uri "https://graph.microsoft.com/beta/$PlatformType/$TemplateTypeURL/$($ExistingID.Id)" -tenantid $TenantFilter -type PATCH -body $PatchJSON -ApprovalAssignParams $AssignParams
                    $CreateRequest = $FuzzyResult.Policy
                } else {
                    $PostType = 'added'
                    $CreateRequest = New-GraphPOSTRequest -uri "https://graph.microsoft.com/beta/$PlatformType/$TemplateTypeURL" -tenantid $TenantFilter -type POST -body $RawJSON -ApprovalAssignParams $AssignParams
                }
                # Graph refuses apps on PATCH; targetApps sets them on a new or existing policy alike.
                if ($TargetApps.Count -gt 0) {
                    $TargetAppsBody = ConvertTo-Json -InputObject @{ appGroupType = $PolicyFile.appGroupType; apps = $TargetApps } -Depth 10 -Compress
                    $null = New-GraphPOSTRequest -uri "https://graph.microsoft.com/beta/$PlatformType/$TemplateTypeURL/$($CreateRequest.id)/targetApps" -tenantid $TenantFilter -type POST -body $TargetAppsBody
                }
            }
            'AppConfiguration' {
                $PlatformType = 'deviceAppManagement'
                $TemplateTypeURL = 'mobileAppConfigurations'
                $PolicyFile = $RawJSON | ConvertFrom-Json
                $Null = $PolicyFile | Add-Member -MemberType NoteProperty -Name 'description' -Value $Description -Force
                $null = $PolicyFile | Add-Member -MemberType NoteProperty -Name 'displayName' -Value $DisplayName -Force
                $CheckExististing = New-GraphGETRequest -uri "https://graph.microsoft.com/beta/$PlatformType/$TemplateTypeURL" -tenantid $TenantFilter
                $FuzzyResult = Find-CIPPFuzzyPolicyMatch -DisplayName $DisplayName -ExistingPolicies $CheckExististing -MaxDistance $LevenshteinDistance
                if ($FuzzyResult) {
                    $PostType = 'edited'
                    $ExistingID = $FuzzyResult.Policy
                    if ($FuzzyResult.MatchType -eq 'fuzzy') {
                        Write-LogMessage -headers $Headers -API $APIName -tenant $TenantFilter -message "Fuzzy matched policy '$($FuzzyResult.OriginalName)' for template '$DisplayName' (distance=$($FuzzyResult.Distance))" -Sev Info
                    }
                    $PolicyFile = $PolicyFile | Select-Object * -ExcludeProperty id, createdDateTime, lastModifiedDateTime, version, '@odata.context', targetedMobileApps, targetedMobileAppsDetails
                    $RawJSON = ConvertTo-Json -InputObject $PolicyFile -Depth 20 -Compress
                    $CreateRequest = New-GraphPOSTRequest -uri "https://graph.microsoft.com/beta/$PlatformType/$TemplateTypeURL/$($ExistingID.Id)" -tenantid $TenantFilter -type PATCH -body $RawJSON -ApprovalAssignParams $AssignParams
                    Write-LogMessage -headers $Headers -API $APIName -tenant $($TenantFilter) -message "Updated policy $($DisplayName) to template defaults" -Sev Info
                    $CreateRequest = $FuzzyResult.Policy
                } else {
                    $PostType = 'added'
                    # The template's targetedMobileApps are ids from the tenant it was captured in.
                    # Resolve them to this tenant's apps (or fail with the app named) before creating.
                    $ResolvedApps = @(Resolve-CIPPIntuneTargetedMobileApps -PolicyFile $PolicyFile -TenantFilter $TenantFilter -Headers $Headers -APIName $APIName)
                    $PolicyFile = $PolicyFile | Select-Object * -ExcludeProperty id, createdDateTime, lastModifiedDateTime, version, '@odata.context', targetedMobileAppsDetails
                    if ($ResolvedApps.Count -gt 0 -or $PolicyFile.PSObject.Properties['targetedMobileApps']) {
                        $PolicyFile | Add-Member -NotePropertyName 'targetedMobileApps' -NotePropertyValue @($ResolvedApps) -Force
                    }
                    $RawJSON = ConvertTo-Json -InputObject $PolicyFile -Depth 20 -Compress
                    $CreateRequest = New-GraphPOSTRequest -uri "https://graph.microsoft.com/beta/$PlatformType/$TemplateTypeURL" -tenantid $TenantFilter -type POST -body $RawJSON -ApprovalAssignParams $AssignParams
                    Write-LogMessage -headers $Headers -API $APIName -tenant $($TenantFilter) -message "Added policy $($DisplayName) via template" -Sev Info
                }
            }
            'deviceCompliancePolicies' {
                $PlatformType = 'deviceManagement'
                $TemplateTypeURL = 'deviceCompliancePolicies'
                $CheckExististing = New-GraphGETRequest -uri "https://graph.microsoft.com/beta/$PlatformType/$TemplateTypeURL" -tenantid $TenantFilter
                $PolicyFile = $RawJSON | ConvertFrom-Json | Select-Object * -ExcludeProperty id, createdDateTime, lastModifiedDateTime, version, 'scheduledActionsForRule@odata.context', '@odata.context'
                $PolicyFile.scheduledActionsForRule = @($PolicyFile.scheduledActionsForRule | Select-Object * -ExcludeProperty 'scheduledActionConfigurations@odata.context')
                $Null = $PolicyFile | Add-Member -MemberType NoteProperty -Name 'description' -Value $Description -Force
                $null = $PolicyFile | Add-Member -MemberType NoteProperty -Name 'displayName' -Value $DisplayName -Force
                $ComplianceODataType = ($RawJSON | ConvertFrom-Json).'@odata.type'
                $FuzzyResult = Find-CIPPFuzzyPolicyMatch -DisplayName $DisplayName -ExistingPolicies $CheckExististing -MaxDistance $LevenshteinDistance -ODataType $ComplianceODataType
                if ($FuzzyResult) {
                    $EditPolicy = $PolicyFile | Select-Object * -ExcludeProperty 'scheduledActionsForRule'
                    # deviceCompliancePolicies is a polymorphic collection with an abstract base type. A PATCH
                    # carrying derived-type properties (osMinimumVersion, workProfile*, ...) with no @odata.type
                    # fails Graph model validation. Templates imported or captured without it (RAWJson has no
                    # @odata.type) hit this, so borrow the concrete type from the matched policy.
                    if (-not $EditPolicy.'@odata.type' -and $FuzzyResult.Policy.'@odata.type') {
                        $null = $EditPolicy | Add-Member -MemberType NoteProperty -Name '@odata.type' -Value $FuzzyResult.Policy.'@odata.type' -Force
                    }
                    $RawJSON = ConvertTo-Json -InputObject $EditPolicy -Depth 20 -Compress
                    $PostType = 'edited'
                    $ExistingID = $FuzzyResult.Policy
                    if ($FuzzyResult.MatchType -eq 'fuzzy') {
                        Write-LogMessage -headers $Headers -API $APIName -tenant $TenantFilter -message "Fuzzy matched policy '$($FuzzyResult.OriginalName)' for template '$DisplayName' (distance=$($FuzzyResult.Distance))" -Sev Info
                    }
                    $CreateRequest = New-GraphPOSTRequest -uri "https://graph.microsoft.com/beta/$PlatformType/$TemplateTypeURL/$($ExistingID.Id)" -tenantid $TenantFilter -type PATCH -body $RawJSON -ApprovalAssignParams $AssignParams
                    Write-LogMessage -headers $Headers -API $APIName -tenant $($TenantFilter) -message "Updated policy $($DisplayName) to template defaults" -Sev Info
                    $CreateRequest = $FuzzyResult.Policy
                } else {
                    $RawJSON = ConvertTo-Json -InputObject $PolicyFile -Depth 20 -Compress
                    $PostType = 'added'
                    $CreateRequest = New-GraphPOSTRequest -uri "https://graph.microsoft.com/beta/$PlatformType/$TemplateTypeURL" -tenantid $TenantFilter -type POST -body $RawJSON -ApprovalAssignParams $AssignParams
                    Write-LogMessage -headers $Headers -API $APIName -tenant $($TenantFilter) -message "Added policy $($DisplayName) via template" -Sev Info
                }
            }
            'Admin' {
                $PlatformType = 'deviceManagement'
                $TemplateTypeURL = 'groupPolicyConfigurations'
                $CreateBody = '{"description":"' + $Description + '","displayName":"' + $DisplayName + '","roleScopeTagIds":["0"]}'
                # Settings from an imported ADMX file bind to definition ids that differ per tenant.
                # Rewrite the template's binds to this tenant's ids before anything is created, so a
                # template whose ADMX is missing here fails by name instead of leaving an empty policy
                # behind after Graph rejects updateDefinitionValues.
                $RawJSON = Resolve-CIPPIntuneAdminTemplateBinding -RawJSON $RawJSON -TenantFilter $TenantFilter -DisplayName $DisplayName -Headers $Headers -APIName $APIName
                $CheckExististing = New-GraphGETRequest -uri "https://graph.microsoft.com/beta/$PlatformType/$TemplateTypeURL" -tenantid $TenantFilter
                $FuzzyResult = Find-CIPPFuzzyPolicyMatch -DisplayName $DisplayName -ExistingPolicies $CheckExististing -MaxDistance $LevenshteinDistance
                if ($FuzzyResult) {
                    $ExistingID = $FuzzyResult.Policy
                    if ($FuzzyResult.MatchType -eq 'fuzzy') {
                        Write-LogMessage -headers $Headers -API $APIName -tenant $TenantFilter -message "Fuzzy matched policy '$($FuzzyResult.OriginalName)' for template '$DisplayName' (distance=$($FuzzyResult.Distance))" -Sev Info
                    }
                    $ExistingData = New-GraphGETRequest -uri "https://graph.microsoft.com/beta/$PlatformType/$TemplateTypeURL('$($ExistingID.id)')/definitionValues" -tenantid $TenantFilter
                    $DeleteJson = $RawJSON | ConvertFrom-Json -Depth 10
                    $DeleteJson | Add-Member -MemberType NoteProperty -Name 'deletedIds' -Value @($ExistingData.id) -Force
                    $DeleteJson | Add-Member -MemberType NoteProperty -Name 'added' -Value @() -Force
                    $DeleteJson = ConvertTo-Json -Depth 10 -InputObject $DeleteJson
                    $DeleteRequest = New-GraphPOSTRequest -uri "https://graph.microsoft.com/beta/$PlatformType/$TemplateTypeURL('$($ExistingID.id)')/updateDefinitionValues" -tenantid $TenantFilter -type POST -body $DeleteJson
                    $CreateRequest = New-GraphPOSTRequest -uri "https://graph.microsoft.com/beta/$PlatformType/$TemplateTypeURL('$($ExistingID.id)')/updateDefinitionValues" -tenantid $TenantFilter -type POST -body $RawJSON
                    $CreateRequest = $FuzzyResult.Policy
                    Write-LogMessage -headers $Headers -API $APIName -tenant $($TenantFilter) -message "Updated policy $($DisplayName) to template defaults" -Sev Info
                    $PostType = 'edited'
                } else {
                    $PostType = 'added'
                    $CreateRequest = New-GraphPOSTRequest -uri "https://graph.microsoft.com/beta/$PlatformType/$TemplateTypeURL" -tenantid $TenantFilter -type POST -body $CreateBody
                    $UpdateRequest = New-GraphPOSTRequest -uri "https://graph.microsoft.com/beta/$PlatformType/$TemplateTypeURL('$($CreateRequest.id)')/updateDefinitionValues" -tenantid $TenantFilter -type POST -body $RawJSON
                    Write-LogMessage -headers $Headers -API $APIName -tenant $($TenantFilter) -message "Added policy $($DisplayName) to template defaults" -Sev Info

                }
            }
            'Device' {
                $PlatformType = 'deviceManagement'
                $TemplateTypeURL = 'deviceConfigurations'
                $PolicyFile = $RawJSON | ConvertFrom-Json
                if ([string]::IsNullOrWhiteSpace($DisplayName)) { $DisplayName = $PolicyFile.displayName ?? $PolicyFile.name }
                if ([string]::IsNullOrWhiteSpace($DisplayName)) {
                    throw "This device configuration template has no name - the template's Displayname column and the payload's displayName are both empty. Recreate the template."
                }
                # An OMA-URI secret still encrypted in the template is a placeholder tied to a tenant we can't
                # identify from here, so the plaintext is unrecoverable and Graph rejects it on create. The value is
                # compared as a string: a boolean setting carries $true, and $true -eq 'PGEvPg==' is $true in PowerShell.
                $EncryptedOma = @($PolicyFile.omaSettings | Where-Object { $_.secretReferenceValueId -or $_.isEncrypted -eq $true -or "$($_.value)" -eq 'PGEvPg==' })
                if ($EncryptedOma.Count -gt 0) {
                    throw "Template has undecrypted OMA-URI setting(s) '$($EncryptedOma.displayName -join "', '")'. Recapture it from the source tenant or edit in the plaintext value."
                }
                $Null = $PolicyFile | Add-Member -MemberType NoteProperty -Name 'description' -Value "$Description" -Force
                $null = $PolicyFile | Add-Member -MemberType NoteProperty -Name 'displayName' -Value $DisplayName -Force
                $CheckExististing = New-GraphGETRequest -uri "https://graph.microsoft.com/beta/$PlatformType/$TemplateTypeURL" -tenantid $TenantFilter
                $DeviceODataType = $PolicyFile.'@odata.type'
                $FuzzyResult = Find-CIPPFuzzyPolicyMatch -DisplayName $DisplayName -ExistingPolicies $CheckExististing -MaxDistance $LevenshteinDistance -ODataType $DeviceODataType
                $PolicyFile = $policyFile | Select-Object * -ExcludeProperty 'featureUpdatesWillBeRolledBack', 'qualityUpdatesWillBeRolledBack', 'qualityUpdatesPauseStartDate', 'featureUpdatesPauseStartDate'
                $RawJSON = ConvertTo-Json -InputObject $PolicyFile -Depth 100 -Compress
                if ($FuzzyResult) {
                    $PostType = 'edited'
                    $ExistingID = $FuzzyResult.Policy
                    if ($FuzzyResult.MatchType -eq 'fuzzy') {
                        Write-LogMessage -headers $Headers -API $APIName -tenant $tenantFilter -message "Fuzzy matched policy '$($FuzzyResult.OriginalName)' for template '$DisplayName' (distance=$($FuzzyResult.Distance))" -Sev Info
                    }
                    Write-Information "Raw JSON is $RawJSON"
                    $CreateRequest = New-GraphPOSTRequest -uri "https://graph.microsoft.com/beta/$PlatformType/$TemplateTypeURL/$($ExistingID.Id)" -tenantid $tenantFilter -type PATCH -body $RawJSON -ApprovalAssignParams $AssignParams
                    $CreateRequest = $FuzzyResult.Policy
                    Write-LogMessage -headers $Headers -API $APIName -tenant $($tenantFilter) -message "Updated policy $($DisplayName) to template defaults" -Sev Info
                } else {
                    $PostType = 'added'
                    $CreateRequest = New-GraphPOSTRequest -uri "https://graph.microsoft.com/beta/$PlatformType/$TemplateTypeURL" -tenantid $tenantFilter -type POST -body $RawJSON -ApprovalAssignParams $AssignParams
                    Write-LogMessage -headers $Headers -API $APIName -tenant $($tenantFilter) -message "Added policy $($DisplayName) via template" -Sev Info

                }
            }
            'Catalog' {
                $PlatformType = 'deviceManagement'
                $TemplateTypeURL = 'configurationPolicies'
                $DisplayName = Get-CIPPIntunePolicyName -TemplateType 'Catalog' -RawJSON $RawJSON -DisplayName $DisplayName
                if ([string]::IsNullOrWhiteSpace($DisplayName)) {
                    throw "This Settings Catalog template has no name - the payload's 'name' and the template's Displayname column are both empty. The stored template row is corrupt (often a duplicate created by a re-import); delete and recreate it."
                }
                if ($ReusableSettings) {
                    Write-Verbose "Catalog: ReusableSettings count $($ReusableSettings.Count)"
                    Write-Verbose ('Catalog: ReusableSettings detail ' + ($ReusableSettings | ConvertTo-Json -Depth 5 -Compress))
                    $syncResult = Sync-CIPPReusablePolicySettings -TemplateInfo ([pscustomobject]@{ RawJSON = $RawJSON; ReusableSettings = $ReusableSettings }) -Tenant $TenantFilter
                    if ($syncResult.RawJSON) { $RawJSON = $syncResult.RawJSON }
                } else {
                    Write-Verbose 'Catalog: No ReusableSettings provided'
                }

                $Template = $RawJSON | ConvertFrom-Json

                # Apple enrollment (ADE) policies must carry a creationSource that binds them to this
                # tenant's ADE token ("DepTokenId_{tokenId}"). The token id is per tenant, so templates
                # store a %ADETokenId% placeholder that Get-CIPPTextReplacement (run above) resolves
                # from the tenant's custom variable. Missing it, the DCV2 create fails with an opaque
                # generic error - so fail early with the tenant's real token id(s) to set instead.
                $IsEnrollmentPolicy = $Template.templateReference.templateFamily -like 'enrollment*' -or $Template.technologies -match 'enrollment'
                if ($IsEnrollmentPolicy -and (-not $Template.creationSource -or $Template.creationSource -match '%')) {
                    try { $DepTokens = @(New-GraphGETRequest -uri 'https://graph.microsoft.com/beta/deviceManagement/depOnboardingSettings' -tenantid $TenantFilter) } catch { $DepTokens = @() }
                    $TokenHint = if ($DepTokens.Count -eq 0) {
                        'This tenant has no Apple ADE/DEP token - connect one under Apple enrollment first.'
                    } elseif ($DepTokens.Count -eq 1) {
                        "Create a tenant custom variable named 'ADETokenId' set to '$($DepTokens[0].id)', then redeploy."
                    } else {
                        "Create a tenant custom variable named 'ADETokenId' set to one of this tenant's ADE token ids ($(@($DepTokens.id) -join ', ')), then redeploy."
                    }
                    throw "Apple enrollment policy '$DisplayName' has no ADE token binding. $TokenHint"
                }

                if ($Template.templateReference.templateId) {
                    # Remove settings this tenant does not offer. The comparison paths run the
                    # baseline through the same helper so they diff against what actually lands.
                    # ThrowOnMissingRequired turns Graph's opaque "required Setting not present"
                    # rejection into a named, actionable error for stale Apple enrollment templates.
                    $Template = Select-CIPPIntuneAvailableSetting -Policy $Template -TenantFilter $TenantFilter -ThrowOnMissingRequired
                    $RawJSON = ConvertTo-Json -InputObject $Template -Depth 100 -Compress
                }

                $CheckExististing = New-GraphGETRequest -uri "https://graph.microsoft.com/beta/$PlatformType/$TemplateTypeURL" -tenantid $TenantFilter
                $CatalogTemplateId = $Template.templateReference.templateId
                $FuzzyResult = Find-CIPPFuzzyPolicyMatch -DisplayName $DisplayName -ExistingPolicies $CheckExististing -MaxDistance $LevenshteinDistance -NameProperty 'name' -TemplateId $CatalogTemplateId
                if ($FuzzyResult) {
                    # CreationSource is a read-only echo on ordinary Catalog policies, but on an
                    # enrollment policy it is the token binding and must survive the edit (PUT).
                    $ExcludeOnEdit = if ($IsEnrollmentPolicy) { @('Platform', 'PolicyType') } else { @('Platform', 'PolicyType', 'CreationSource') }
                    $PolicyFile = $RawJSON | ConvertFrom-Json | Select-Object * -ExcludeProperty $ExcludeOnEdit
                    $RawJSON = ConvertTo-Json -InputObject $PolicyFile -Depth 100 -Compress
                    $ExistingID = $FuzzyResult.Policy
                    if ($FuzzyResult.MatchType -eq 'fuzzy') {
                        Write-LogMessage -headers $Headers -API $APIName -tenant $TenantFilter -message "Fuzzy matched policy '$($FuzzyResult.OriginalName)' for template '$DisplayName' (distance=$($FuzzyResult.Distance))" -Sev Info
                    }
                    $CreateRequest = New-GraphPOSTRequest -uri "https://graph.microsoft.com/beta/$PlatformType/$TemplateTypeURL/$($ExistingID.Id)" -tenantid $TenantFilter -type PUT -body $RawJSON -ApprovalAssignParams $AssignParams
                    $CreateRequest = $FuzzyResult.Policy
                    $PostType = 'edited'
                } else {
                    $PostType = 'added'
                    $CreateRequest = New-GraphPOSTRequest -uri "https://graph.microsoft.com/beta/$PlatformType/$TemplateTypeURL" -tenantid $TenantFilter -type POST -body $RawJSON -ApprovalAssignParams $AssignParams
                    Write-LogMessage -headers $Headers -API $APIName -tenant $($TenantFilter) -message "Added policy $($DisplayName) via template" -Sev Info
                }
            }
            'windowsDriverUpdateProfiles' {
                $PlatformType = 'deviceManagement'
                $TemplateTypeURL = 'windowsDriverUpdateProfiles'
                $DisplayName = Get-CIPPIntunePolicyName -TemplateType $TemplateType -RawJSON $RawJSON -DisplayName $DisplayName
                $CheckExististing = New-GraphGETRequest -uri "https://graph.microsoft.com/beta/$PlatformType/$TemplateTypeURL" -tenantid $TenantFilter
                $FuzzyResult = Find-CIPPFuzzyPolicyMatch -DisplayName $DisplayName -ExistingPolicies $CheckExististing -MaxDistance $LevenshteinDistance
                if ($FuzzyResult) {
                    $PostType = 'edited'
                    $PolicyFile = $RawJSON | ConvertFrom-Json | Select-Object * -ExcludeProperty inventorySyncStatus, newUpdates, deviceReporting, approvalType
                    $RawJSON = ConvertTo-Json -InputObject $PolicyFile -Depth 100 -Compress
                    $ExistingID = $FuzzyResult.Policy
                    if ($FuzzyResult.MatchType -eq 'fuzzy') {
                        Write-LogMessage -headers $Headers -API $APIName -tenant $TenantFilter -message "Fuzzy matched policy '$($FuzzyResult.OriginalName)' for template '$DisplayName' (distance=$($FuzzyResult.Distance))" -Sev Info
                    }
                    Write-Information 'We are editing'
                    $CreateRequest = New-GraphPOSTRequest -uri "https://graph.microsoft.com/beta/$PlatformType/$TemplateTypeURL/$($ExistingID.Id)" -tenantid $TenantFilter -type PATCH -body $RawJSON -ApprovalAssignParams $AssignParams
                    $CreateRequest = $FuzzyResult.Policy
                } else {
                    $PostType = 'added'
                    $CreateRequest = New-GraphPOSTRequest -uri "https://graph.microsoft.com/beta/$PlatformType/$TemplateTypeURL" -tenantid $TenantFilter -type POST -body $RawJSON -ApprovalAssignParams $AssignParams
                    Write-LogMessage -headers $Headers -API $APIName -tenant $($TenantFilter) -message "Added policy $($DisplayName) via template" -Sev Info
                }
            }
            'windowsFeatureUpdateProfiles' {
                $PlatformType = 'deviceManagement'
                $TemplateTypeURL = 'windowsFeatureUpdateProfiles'
                $DisplayName = Get-CIPPIntunePolicyName -TemplateType $TemplateType -RawJSON $RawJSON -DisplayName $DisplayName
                $CheckExististing = New-GraphGETRequest -uri "https://graph.microsoft.com/beta/$PlatformType/$TemplateTypeURL" -tenantid $tenantFilter
                $FuzzyResult = Find-CIPPFuzzyPolicyMatch -DisplayName $DisplayName -ExistingPolicies $CheckExististing -MaxDistance $LevenshteinDistance
                if ($FuzzyResult) {
                    $PostType = 'edited'
                    $PolicyFile = $RawJSON | ConvertFrom-Json | Select-Object * -ExcludeProperty deployableContentDisplayName, endOfSupportDate, installLatestWindows10OnWindows11IneligibleDevice
                    $RawJSON = ConvertTo-Json -InputObject $PolicyFile -Depth 100 -Compress
                    $ExistingID = $FuzzyResult.Policy
                    if ($FuzzyResult.MatchType -eq 'fuzzy') {
                        Write-LogMessage -headers $Headers -API $APIName -tenant $TenantFilter -message "Fuzzy matched policy '$($FuzzyResult.OriginalName)' for template '$DisplayName' (distance=$($FuzzyResult.Distance))" -Sev Info
                    }
                    Write-Information 'We are editing'
                    $CreateRequest = New-GraphPOSTRequest -uri "https://graph.microsoft.com/beta/$PlatformType/$TemplateTypeURL/$($ExistingID.Id)" -tenantid $TenantFilter -type PATCH -body $RawJSON -ApprovalAssignParams $AssignParams
                    $CreateRequest = $FuzzyResult.Policy

                } else {
                    $PostType = 'added'
                    $CreateRequest = New-GraphPOSTRequest -uri "https://graph.microsoft.com/beta/$PlatformType/$TemplateTypeURL" -tenantid $TenantFilter -type POST -body $RawJSON -ApprovalAssignParams $AssignParams
                    Write-LogMessage -headers $Headers -API $APIName -tenant $($TenantFilter) -message "Added policy $($DisplayName) via template" -Sev Info
                }
            }
            'windowsQualityUpdatePolicies' {
                $PlatformType = 'deviceManagement'
                $TemplateTypeURL = 'windowsQualityUpdatePolicies'
                $DisplayName = Get-CIPPIntunePolicyName -TemplateType $TemplateType -RawJSON $RawJSON -DisplayName $DisplayName
                $CheckExististing = New-GraphGETRequest -uri "https://graph.microsoft.com/beta/$PlatformType/$TemplateTypeURL" -tenantid $TenantFilter
                $FuzzyResult = Find-CIPPFuzzyPolicyMatch -DisplayName $DisplayName -ExistingPolicies $CheckExististing -MaxDistance $LevenshteinDistance
                if ($FuzzyResult) {
                    $PostType = 'edited'
                    $PolicyFile = $RawJSON | ConvertFrom-Json | Select-Object *
                    $RawJSON = ConvertTo-Json -InputObject $PolicyFile -Depth 100 -Compress
                    $ExistingID = $FuzzyResult.Policy
                    if ($FuzzyResult.MatchType -eq 'fuzzy') {
                        Write-LogMessage -headers $Headers -API $APIName -tenant $TenantFilter -message "Fuzzy matched policy '$($FuzzyResult.OriginalName)' for template '$DisplayName' (distance=$($FuzzyResult.Distance))" -Sev Info
                    }
                    Write-Information 'We are editing'
                    $CreateRequest = New-GraphPOSTRequest -uri "https://graph.microsoft.com/beta/$PlatformType/$TemplateTypeURL/$($ExistingID.Id)" -tenantid $TenantFilter -type PATCH -body $RawJSON -ApprovalAssignParams $AssignParams
                    $CreateRequest = $FuzzyResult.Policy
                } else {
                    $PostType = 'added'
                    $CreateRequest = New-GraphPOSTRequest -uri "https://graph.microsoft.com/beta/$PlatformType/$TemplateTypeURL" -tenantid $TenantFilter -type POST -body $RawJSON -ApprovalAssignParams $AssignParams
                    Write-LogMessage -headers $Headers -API $APIName -tenant $($TenantFilter) -message "Added policy $($DisplayName) via template" -Sev Info
                }
            }
            'hardwareConfigurations' {
                $PlatformType = 'deviceManagement'
                $TemplateTypeURL = 'hardwareConfigurations'
                $PolicyFile = $RawJSON | ConvertFrom-Json
                if ([string]::IsNullOrWhiteSpace($DisplayName)) { $DisplayName = $PolicyFile.displayName }
                if ([string]::IsNullOrWhiteSpace($DisplayName)) {
                    throw "This BIOS configuration template has no name - the template's Displayname column and the payload's displayName are both empty. Recreate the template."
                }
                $Null = $PolicyFile | Add-Member -MemberType NoteProperty -Name 'description' -Value "$Description" -Force
                $null = $PolicyFile | Add-Member -MemberType NoteProperty -Name 'displayName' -Value $DisplayName -Force
                # version is incremented by Intune on every edit and rejected on the way in.
                $PolicyFile = $PolicyFile | Select-Object * -ExcludeProperty id, version, createdDateTime, lastModifiedDateTime, '@odata.context'
                $RawJSON = ConvertTo-Json -InputObject $PolicyFile -Depth 100 -Compress
                $CheckExististing = New-GraphGETRequest -uri "https://graph.microsoft.com/beta/$PlatformType/$TemplateTypeURL" -tenantid $TenantFilter
                $FuzzyResult = Find-CIPPFuzzyPolicyMatch -DisplayName $DisplayName -ExistingPolicies $CheckExististing -MaxDistance $LevenshteinDistance
                if ($FuzzyResult) {
                    $PostType = 'edited'
                    $ExistingID = $FuzzyResult.Policy
                    if ($FuzzyResult.MatchType -eq 'fuzzy') {
                        Write-LogMessage -headers $Headers -API $APIName -tenant $TenantFilter -message "Fuzzy matched policy '$($FuzzyResult.OriginalName)' for template '$DisplayName' (distance=$($FuzzyResult.Distance))" -Sev Info
                    }
                    $CreateRequest = New-GraphPOSTRequest -uri "https://graph.microsoft.com/beta/$PlatformType/$TemplateTypeURL/$($ExistingID.Id)" -tenantid $TenantFilter -type PATCH -body $RawJSON -ApprovalAssignParams $AssignParams
                    $CreateRequest = $FuzzyResult.Policy
                    Write-LogMessage -headers $Headers -API $APIName -tenant $($TenantFilter) -message "Updated policy $($DisplayName) to template defaults" -Sev Info
                } else {
                    $PostType = 'added'
                    $CreateRequest = New-GraphPOSTRequest -uri "https://graph.microsoft.com/beta/$PlatformType/$TemplateTypeURL" -tenantid $TenantFilter -type POST -body $RawJSON -ApprovalAssignParams $AssignParams
                    Write-LogMessage -headers $Headers -API $APIName -tenant $($TenantFilter) -message "Added policy $($DisplayName) via template" -Sev Info
                }
            }
            'windowsQualityUpdateProfiles' {
                $PlatformType = 'deviceManagement'
                $TemplateTypeURL = 'windowsQualityUpdateProfiles'
                $DisplayName = Get-CIPPIntunePolicyName -TemplateType $TemplateType -RawJSON $RawJSON -DisplayName $DisplayName
                $CheckExististing = New-GraphGETRequest -uri "https://graph.microsoft.com/beta/$PlatformType/$TemplateTypeURL" -tenantid $TenantFilter
                $FuzzyResult = Find-CIPPFuzzyPolicyMatch -DisplayName $DisplayName -ExistingPolicies $CheckExististing -MaxDistance $LevenshteinDistance
                if ($FuzzyResult) {
                    $PostType = 'edited'
                    $PolicyFile = $RawJSON | ConvertFrom-Json | Select-Object * -ExcludeProperty releaseDateDisplayName, deployableContentDisplayName
                    $RawJSON = ConvertTo-Json -InputObject $PolicyFile -Depth 100 -Compress
                    $ExistingID = $FuzzyResult.Policy
                    if ($FuzzyResult.MatchType -eq 'fuzzy') {
                        Write-LogMessage -headers $Headers -API $APIName -tenant $TenantFilter -message "Fuzzy matched policy '$($FuzzyResult.OriginalName)' for template '$DisplayName' (distance=$($FuzzyResult.Distance))" -Sev Info
                    }
                    Write-Information 'We are editing'
                    $CreateRequest = New-GraphPOSTRequest -uri "https://graph.microsoft.com/beta/$PlatformType/$TemplateTypeURL/$($ExistingID.Id)" -tenantid $TenantFilter -type PATCH -body $RawJSON -ApprovalAssignParams $AssignParams
                    $CreateRequest = $FuzzyResult.Policy
                } else {
                    $PostType = 'added'
                    $CreateRequest = New-GraphPOSTRequest -uri "https://graph.microsoft.com/beta/$PlatformType/$TemplateTypeURL" -tenantid $TenantFilter -type POST -body $RawJSON -ApprovalAssignParams $AssignParams
                    Write-LogMessage -headers $Headers -API $APIName -tenant $($TenantFilter) -message "Added policy $($DisplayName) via template" -Sev Info
                }
            }
            default {
                # Otherwise nothing is sent and the return below still reports success.
                throw "Intune template type '$TemplateType' cannot be deployed. Deployment supports: $((Get-CIPPIntuneDeployableType) -join ', '). Re-import or recapture the template to give it a supported type."
            }
        }
        Write-LogMessage -headers $Headers -API $APIName -tenant $($TenantFilter) -message "$($PostType) policy $($DisplayName)" -Sev Info
        if ($AssignTo) {
            Write-Information "Assigning policy to $($AssignTo) with ID $($CreateRequest.id) and type $TemplateTypeURL for tenant $TenantFilter"
            Write-Information "ID is $($CreateRequest.id)"

            $AssignParams.PolicyId = $CreateRequest.id
            $AssignParams.PlatformType = $PlatformType
            $AssignParams.Type = $TemplateTypeURL
            $AssignParams.TenantFilter = $tenantFilter

            Set-CIPPAssignedPolicy @AssignParams
        }
        return "Successfully $($PostType) policy for $($TenantFilter) with display name $($DisplayName)"
    } catch {
        # Not a failure: the write is waiting on another admin, and CIPP completes it once approved.
        # Still thrown, because nothing has been deployed yet.
        if ($_.Exception.Data['IntuneApprovalCode']) {
            $ApprovalMessage = "Policy $DisplayName for $($TenantFilter) is pending: $($_.Exception.Message)"
            Write-LogMessage -headers $Headers -API $APIName -tenant $($TenantFilter) -message $ApprovalMessage -Sev 'Warning'
            throw $ApprovalMessage
        }
        $ErrorMessage = Get-CippException -Exception $_

        # Microsoft has tightened Intune DCV2 (settings catalog / configurationPolicies) and device
        # compliance model validation to reject null values on required properties that older template
        # captures left null. CIPP re-sends the stored template verbatim, so the write now fails on a
        # value the operator cannot see in the UI. Turn that specific rejection into an actionable
        # message that names the offending property - patching only the live policy does not help,
        # because the stored template still carries the null and every later run resends it. We do not
        # guess a replacement value: many of these (e.g. bitLockerEnabled) are security-relevant.
        $ErrorText = @($ErrorMessage.NormalizedError, $ErrorMessage.Message, [string]$ErrorMessage.RawError) -join ' '
        $NullProperty = $null
        if ($ErrorText -match "A null value was found for the property named '([^']+)'") {
            $NullProperty = $Matches[1]
        } elseif ($ErrorText -match '([A-Za-z0-9_]+)\s*:\s*value cannot be null') {
            $NullProperty = $Matches[1]
        } elseif ($ErrorText -match 'value cannot be null' -or $ErrorText -match 'ModelValidationFailure') {
            $NullProperty = 'a required property'
        }

        if ($NullProperty) {
            $NullMessage = "Failed to $($PostType ?? 'deploy') Intune policy '$DisplayName' for $TenantFilter. Microsoft now rejects the null value stored for '$NullProperty' on this policy - it no longer allows null on this required property. The stored template carries this null, so re-deploying or patching only the live policy will not fix it: edit or re-capture the template to set a value for '$NullProperty', then deploy again. Underlying error: $($ErrorMessage.NormalizedError)"
            Write-LogMessage -headers $Headers -API $APIName -tenant $($TenantFilter) -message $NullMessage -Sev 'Error' -LogData $ErrorMessage
            throw $NullMessage
        }

        Write-LogMessage -headers $Headers -API $APIName -tenant $($TenantFilter) -message "Failed $($PostType) policy $($DisplayName). Error: $($ErrorMessage.NormalizedError)" -Sev 'Error' -LogData $ErrorMessage
        throw "Failed to add or set policy for $($TenantFilter) with display name $($DisplayName): $($ErrorMessage.NormalizedError)"
    }
}
