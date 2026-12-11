function New-CIPPRestoreTask {
    <#
    .FUNCTIONALITY
        Internal
    #>
    [CmdletBinding()]
    param (
        $Task,
        $TenantFilter,
        $backup,
        $overwrite,
        $APINAME,
        $Headers,
        # Keys of the items to restore in this category; omit to restore everything. Must match CippRestoreBackupDrawer.
        [string[]]$Items
    )
    # Use Get-CIPPBackup which handles blob storage fetching
    $BackupData = Get-CIPPBackup -Type 'Scheduled' -Name $backup
    $TenantLookup = Get-CIPPTenantLookup -Tenants (Get-Tenants -TenantFilter $TenantFilter)
    $RestoreTenant = $TenantLookup["$TenantFilter"]
    $BackupCustomerId = if ($null -ne $BackupData.PSObject.Properties['customerId']) { "$($BackupData.customerId)" } else { $TenantLookup["$($BackupData.TenantFilter)"].customerId }
    if (-not $RestoreTenant.customerId -or $BackupCustomerId -ne $RestoreTenant.customerId) {
        throw [System.ArgumentException]::new("Backup '$backup' could not be matched to $TenantFilter, so nothing was restored. A backup can only be restored into the tenant it was taken from.")
    }

    # If this is a blob-based backup, parse the Backup property to get the actual data structure
    if ($BackupData.BackupIsBlob -or $BackupData.BackupIsBlobLink) {
        try {
            $BackupData = $BackupData.Backup | ConvertFrom-Json
        } catch {
            Write-Warning "Failed to parse blob backup data: $($_.Exception.Message)"
        }
    }

    if ($PSBoundParameters.ContainsKey('Items') -and $null -ne $BackupData.PSObject.Properties[$Task]) {
        $Selected = [System.Collections.Generic.HashSet[string]]::new([string[]]@($Items), [System.StringComparer]::OrdinalIgnoreCase)
        $Entries = $BackupData.$Task
        if ($Entries -is [string]) { $Entries = $Entries | ConvertFrom-Json }
        $BackupData.$Task = switch ($Task) {
            { $_ -in 'users', 'groups' } { , @(foreach ($Entry in $Entries) { if ($Selected.Contains([string]$Entry.id)) { $Entry } }) }
            'ca' {
                # Entries are template JSON strings; a failed capture is a plain message and never matches.
                , @(foreach ($Entry in $Entries) {
                        $Name = try { ($Entry | ConvertFrom-Json).displayName } catch { $null }
                        if ($Name -and $Selected.Contains([string]$Name)) { $Entry }
                    })
            }
            { $_ -in 'intuneconfig', 'intunecompliance', 'intuneprotection' } { , @(foreach ($Entry in $Entries) { if ($Selected.Contains("$($Entry.Type)|$($Entry.DisplayName)")) { $Entry } }) }
            { $_ -in 'antispam', 'antiphishing' } {
                if ($Entries -is [string]) { $Entries = $Entries | ConvertFrom-Json }
                $PolicyProperty = if ($Task -eq 'antispam') { 'HostedContentFilterPolicy' } else { 'AntiPhishPolicy' }
                $Policies = @(foreach ($Policy in $Entries.policies) { if ($Selected.Contains([string]$Policy.Identity)) { $Policy } })
                $PolicyNames = [System.Collections.Generic.HashSet[string]]::new([string[]]@($Policies.Name; $Policies.Identity), [System.StringComparer]::OrdinalIgnoreCase)
                [pscustomobject]@{
                    policies = $Policies
                    rules    = @(foreach ($Rule in $Entries.rules) { if ($PolicyNames.Contains([string]$Rule.$PolicyProperty)) { $Rule } })
                }
            }
            'teamsvoice' { , @(foreach ($Entry in $Entries) { if ($Selected.Contains([string]$Entry.telephoneNumber)) { $Entry } }) }
            default { , @(foreach ($Entry in $Entries) { if ($Selected.Contains([string]$Entry.RowKey)) { $Entry } }) }
        }
    }


    # Initialize restoration counters
    $restorationStats = @{
        'CustomVariables'   = @{ success = 0; failed = 0 }
        'Users'             = @{ success = 0; failed = 0 }
        'Groups'            = @{ success = 0; failed = 0 }
        'ConditionalAccess' = @{ success = 0; failed = 0 }
        'IntuneConfig'      = @{ success = 0; failed = 0 }
        'IntuneCompliance'  = @{ success = 0; failed = 0 }
        'IntuneProtection'  = @{ success = 0; failed = 0 }
        'AntiSpam'          = @{ success = 0; failed = 0 }
        'AntiPhishing'      = @{ success = 0; failed = 0 }
        'TeamsPhoneNumbers' = @{ success = 0; failed = 0 }
        'WebhookAlerts'     = @{ success = 0; failed = 0 }
        'ScriptedAlerts'    = @{ success = 0; failed = 0 }
    }

    # Helper function to clean user/group objects for Graph API - removes reference properties,
    # read-only properties, nulls, and empty strings
    function ConvertTo-RestorableGraphObject {
        param($Object, [switch]$ExcludeId, [switch]$ForUpdate)
        $excludeProps = @('password', 'passwordProfile', '@odata.type', 'manager', 'memberOf', 'createdOnBehalfOf',
            'createdByAppId', 'deletedDateTime', 'authorizationInfo', 'imAddresses', 'assignedLicenses',
            'assignedPlans', 'cloudLicensing', 'cloudRealtimeCommunicationInfo',
            'createdDateTime', 'creationType', 'deviceKeys', 'expirationDateTime', 'externalUserState',
            'externalUserStateChangeDateTime', 'hasMembersWithLicenseErrors', 'isArchived', 'isFavorite',
            'isLicenseReconciliationNeeded', 'isManagementRestricted', 'isResourceAccount',
            'isSubscribedByMail', 'lastPasswordChangeDateTime', 'legalAgeGroupClassification',
            'licenseAssignmentStates', 'licenseProcessingState', 'mail', 'membershipRuleProcessingStatus',
            'onPremises*', 'provisionedPlans', 'proxyAddresses', 'refreshTokensValidFromDateTime',
            'renewedDateTime', 'resourceProvisioningOptions', 'securityIdentifier',
            'serviceProvisioningErrors', 'signInActivity', 'signInSessionsValidFromDateTime',
            'uniqueName', 'unseenConversationsCount', 'unseenCount', 'unseenMessagesCount')

        if ($ExcludeId) {
            $excludeProps += @('id')
        }
        if ($ForUpdate) {
            # Immutable after creation: allowed in a POST body, rejected on PATCH
            $excludeProps += @('id', 'isAssignableToRole', 'resourceBehaviorOptions', 'creationOptions')
        }

        $cleaned = $Object | Select-Object * -ExcludeProperty $excludeProps
        $result = @{}

        foreach ($prop in $cleaned.PSObject.Properties) {
            $propValue = $prop.Value
            # Skip empty strings, nulls, and complex objects (except known-good arrays like businessPhones).
            # Compare the string case explicitly: '$propValue -ne ''''' coerces '' to $false for booleans,
            # which silently dropped required $false properties like mailEnabled.
            if ($null -ne $propValue -and -not ($propValue -is [string] -and $propValue -eq '')) {
                # Skip complex objects/dictionaries but allow simple arrays
                if ($propValue -is [System.Collections.IDictionary]) {
                    continue
                }
                $result[$prop.Name] = $propValue
            }
        }

        return $result
    }

    $RestoreData = [System.Collections.Generic.List[string]]::new()

    switch ($Task) {
        'CippCustomVariables' {
            Write-Information "Restore Custom Variables for $TenantFilter"
            $ReplaceTable = Get-CIPPTable -TableName 'CippReplacemap'
            $Backup = if ($BackupData.CippCustomVariables -is [string]) { $BackupData.CippCustomVariables | ConvertFrom-Json } else { $BackupData.CippCustomVariables }

            $Tenant = Get-Tenants -TenantFilter $TenantFilter
            $CustomerId = $Tenant.customerId

            try {
                foreach ($variable in $Backup) {
                    $entity = @{
                        PartitionKey = $CustomerId
                        RowKey       = $variable.RowKey
                        Value        = $variable.Value
                        Description  = $variable.Description
                    }

                    try {
                        if ($overwrite) {
                            Add-CIPPAzDataTableEntity @ReplaceTable -Entity $entity -Force
                            Write-LogMessage -message "Restored custom variable $($variable.RowKey) from backup" -Sev 'Info'
                            $restorationStats['CustomVariables'].success++
                            $RestoreData.Add("Restored custom variable $($variable.RowKey) from backup")
                        } else {
                            # Check if variable already exists
                            $existing = Get-CIPPAzDataTableEntity @ReplaceTable -Filter "PartitionKey eq '$CustomerId' and RowKey eq '$($variable.RowKey)'"
                            if (!$existing) {
                                Add-CIPPAzDataTableEntity @ReplaceTable -Entity $entity -Force
                                Write-LogMessage -message "Restored custom variable $($variable.RowKey) from backup" -Sev 'Info'
                                $restorationStats['CustomVariables'].success++
                                $RestoreData.Add("Restored custom variable $($variable.RowKey) from backup")
                            } else {
                                Write-LogMessage -message "Custom variable $($variable.RowKey) already exists and overwrite is disabled" -Sev 'Info'
                                $RestoreData.Add("Custom variable $($variable.RowKey) already exists and overwrite is disabled")
                            }
                        }
                    } catch {
                        $restorationStats['CustomVariables'].failed++
                        Write-LogMessage -message "Failed to restore custom variable $($variable.RowKey): $($_.Exception.Message)" -sev 'Warning'
                        $RestoreData.Add("Failed to restore custom variable $($variable.RowKey)")
                    }
                }
            } catch {
                $ErrorMessage = Get-NormalizedError -Message $_.Exception.Message
                $RestoreData.Add("Could not restore Custom Variables: $ErrorMessage")
                Write-LogMessage -Headers $Headers -API $APINAME -message "Could not restore Custom Variables: $ErrorMessage" -Sev 'Error'
            }
        }
        'users' {
            $currentUsers = New-GraphGetRequest -uri 'https://graph.microsoft.com/beta/users?$top=999&select=id,userPrincipalName' -tenantid $TenantFilter
            $backupUsers = if ($BackupData.users -is [string]) { $BackupData.users | ConvertFrom-Json } else { $BackupData.users }

            Write-Information "Restore users for $TenantFilter"
            Write-Information "User count in backup: $($backupUsers.Count)"
            # A task queued without Identity.PrivilegedUser.ReadWrite leaves privileged users as they are.
            $CurrentIds = [System.Collections.Generic.HashSet[string]]::new([string[]]@($currentUsers.id), [System.StringComparer]::OrdinalIgnoreCase)
            try {
                $Refused = if ($overwrite) { @(Assert-CippPrivilegedUserAccess -TenantFilter $TenantFilter -UserId @(@($backupUsers).Where({ $CurrentIds.Contains([string]$_.id) }).id) -PassThru) } else { @() }
            } catch {
                $RestoreData.Add("Users were not restored: $($_.Exception.Message)")
                Write-LogMessage -Headers $Headers -API $APINAME -message "Users were not restored: $($_.Exception.Message)" -Sev 'Error'
                break
            }
            $BackupUsers | ForEach-Object {
                try {
                    $userObject = $_
                    $UPN = $userObject.userPrincipalName

                    if ($overwrite) {
                        if ($userObject.id -in $currentUsers.id -or $userObject.userPrincipalName -in $currentUsers.userPrincipalName) {
                            if ($Refused -contains $userObject.id) {
                                $restorationStats['Users'].failed++
                                $RestoreData.Add("Skipped $($UPN): they hold a privileged admin role. Managing privileged users needs the Identity.PrivilegedUser.ReadWrite permission.")
                                return
                            }
                            # Patch existing user - clean object to remove reference properties, nulls, and empty strings
                            $cleanedUser = ConvertTo-RestorableGraphObject -Object $userObject
                            $patchBody = $cleanedUser | ConvertTo-Json -Depth 100 -Compress
                            $null = New-GraphPOSTRequest -uri "https://graph.microsoft.com/beta/users/$($userObject.id)" -tenantid $TenantFilter -body $patchBody -type PATCH
                            Write-LogMessage -message "Restored $($UPN) from backup by patching the existing object." -Sev 'Info'
                            $restorationStats['Users'].success++
                            $RestoreData.Add("The user existed. Restored $($UPN) from backup")
                        } else {
                            # Create new user - need to add password and clean object
                            $tempPassword = New-passwordString
                            # Remove reference properties that may not exist in target tenant, nulls, and empty strings
                            $cleanedUser = ConvertTo-RestorableGraphObject -Object $userObject -ExcludeId
                            $cleanedUser['passwordProfile'] = @{
                                'forceChangePasswordNextSignIn' = $true
                                'password'                      = $tempPassword
                            }
                            $JSON = $cleanedUser | ConvertTo-Json -Depth 100 -Compress

                            $null = New-GraphPOSTRequest -uri 'https://graph.microsoft.com/beta/users' -tenantid $TenantFilter -body $JSON -type POST
                            # Try to wrap password in PwPush link
                            $displayPassword = $tempPassword
                            try {
                                $PasswordLink = New-PwPushLink -Payload $tempPassword
                                if ($PasswordLink) {
                                    $displayPassword = $PasswordLink
                                }
                            } catch {
                                # If PwPush fails, use plain password
                            }
                            Write-LogMessage -message "Restored $($UPN) from backup by creating a new object with a temporary password." -Sev 'Info' -tenant $TenantFilter
                            $restorationStats['Users'].success++
                            $RestoreData.Add("The user did not exist. Restored $($UPN) from backup with temporary password: $displayPassword")
                        }
                    }
                    if (!$overwrite) {
                        if ($userObject.id -notin $currentUsers.id -and $userObject.userPrincipalName -notin $currentUsers.userPrincipalName) {
                            # Create new user - need to add password and clean object
                            $tempPassword = New-passwordString
                            # Remove reference properties that may not exist in target tenant, nulls, and empty strings
                            $cleanedUser = ConvertTo-RestorableGraphObject -Object $userObject -ExcludeId
                            $cleanedUser['passwordProfile'] = @{
                                'forceChangePasswordNextSignIn' = $true
                                'password'                      = $tempPassword
                            }
                            $JSON = $cleanedUser | ConvertTo-Json -Depth 100 -Compress
                            $null = New-GraphPOSTRequest -uri 'https://graph.microsoft.com/beta/users' -tenantid $TenantFilter -body $JSON -type POST
                            # Try to wrap password in PwPush link
                            $displayPassword = $tempPassword
                            try {
                                $PasswordLink = New-PwPushLink -Payload $tempPassword
                                if ($PasswordLink) {
                                    $displayPassword = $PasswordLink
                                }
                            } catch {
                                # If PwPush fails, use plain password
                            }
                            Write-LogMessage -message "Restored $($UPN) from backup with a temporary password." -Sev 'Info' -tenant $TenantFilter
                            $restorationStats['Users'].success++
                            $RestoreData.Add("Restored $($UPN) from backup with temporary password: $displayPassword")
                        }
                    }
                } catch {
                    $restorationStats['Users'].failed++
                    $ErrorMessage = Get-CippException -Exception $_
                    $RestoreData.Add("Could not restore user $($UPN): $($ErrorMessage.NormalizedError) ")
                    Write-LogMessage -Headers $Headers -API $APINAME -message "Could not restore user $($UPN): $($ErrorMessage.NormalizedError) " -Sev 'Error' -LogData $ErrorMessage
                }
            }
        }
        'groups' {
            Write-Information "Restore groups for $TenantFilter"
            $backupGroups = if ($BackupData.groups -is [string]) { $BackupData.groups | ConvertFrom-Json } else { $BackupData.groups }
            $Groups = New-GraphGetRequest -uri 'https://graph.microsoft.com/beta/groups?$top=999' -tenantid $TenantFilter
            $BackupGroups | ForEach-Object {

                try {
                    $DisplayName = $_.displayName
                    if ($overwrite) {
                        if ($_.id -in $Groups.id) {
                            $JSON = ConvertTo-RestorableGraphObject $_ -ForUpdate | ConvertTo-Json -Depth 100 -Compress
                            $null = New-GraphPOSTRequest -uri "https://graph.microsoft.com/beta/groups/$($_.id)" -tenantid $TenantFilter -body $JSON -type PATCH
                            Write-LogMessage -message "Restored $DisplayName from backup by patching the existing object." -Sev 'Info'
                            $restorationStats['Groups'].success++
                            $RestoreData.Add("The group existed. Restored $DisplayName from backup")
                        } else {
                            $JSON = ConvertTo-RestorableGraphObject $_ -ExcludeId | ConvertTo-Json -Depth 100 -Compress
                            $null = New-GraphPOSTRequest -uri 'https://graph.microsoft.com/beta/groups' -tenantid $TenantFilter -body $JSON -type POST
                            Write-LogMessage -message "Restored $DisplayName from backup" -Sev 'Info'
                            $restorationStats['Groups'].success++
                            $RestoreData.Add("Restored $DisplayName from backup")
                        }
                    }
                    if (!$overwrite) {
                        if ($_.id -notin $Groups.id) {
                            $JSON = ConvertTo-RestorableGraphObject $_ -ExcludeId | ConvertTo-Json -Depth 100 -Compress
                            $null = New-GraphPOSTRequest -uri 'https://graph.microsoft.com/beta/groups' -tenantid $TenantFilter -body $JSON -type POST
                            Write-LogMessage -message "Restored $DisplayName from backup" -Sev 'Info'
                            $restorationStats['Groups'].success++
                            $RestoreData.Add("Restored $DisplayName from backup")
                        } else {
                            Write-LogMessage -message "Group $DisplayName already exists in tenant $TenantFilter and overwrite is disabled" -Sev 'Info'
                            $RestoreData.Add("Group $DisplayName already exists in tenant $TenantFilter and overwrite is disabled")
                        }
                    }
                } catch {
                    $restorationStats['Groups'].failed++
                    $ErrorMessage = Get-CippException -Exception $_
                    $RestoreData.Add("Could not restore group $DisplayName : $($ErrorMessage.NormalizedError) ")
                    Write-LogMessage -Headers $Headers -API $APINAME -message "Could not restore group $DisplayName : $($ErrorMessage.NormalizedError) " -Sev 'Error' -LogData $ErrorMessage
                }
            }
        }
        'ca' {
            Write-Information "Restore Conditional Access Policies for $TenantFilter"
            $BackupCAPolicies = if ($BackupData.ca -is [string]) { $BackupData.ca | ConvertFrom-Json } else { $BackupData.ca }
            $BackupCAPolicies | ForEach-Object {
                $JSON = $_
                $DisplayName = try { ($JSON | ConvertFrom-Json).displayName } catch { $null }
                try {
                    $null = New-CIPPCAPolicy -replacePattern 'displayName' -Overwrite $overwrite -TenantFilter $TenantFilter -state 'donotchange' -RawJSON $JSON -APIName 'CIPP Restore' -ErrorAction SilentlyContinue
                    $restorationStats['ConditionalAccess'].success++
                    $RestoreData.Add("Restored Conditional Access policy $DisplayName from backup")
                } catch {
                    $restorationStats['ConditionalAccess'].failed++
                    $ErrorMessage = Get-CippException -Exception $_
                    $RestoreData.Add("Could not restore Conditional Access Policy $DisplayName : $($ErrorMessage.NormalizedError) ")
                    Write-LogMessage -Headers $Headers -API $APINAME -message "Could not restore Conditional Access Policy $DisplayName : $($ErrorMessage.NormalizedError) " -Sev 'Error' -LogData $ErrorMessage
                }
            }
        }
        { $_ -in 'intuneconfig', 'intunecompliance', 'intuneprotection' } {
            $StatName, $Label = switch ($Task) {
                'intuneconfig' { 'IntuneConfig', 'Intune configuration policy' }
                'intunecompliance' { 'IntuneCompliance', 'Intune compliance policy' }
                'intuneprotection' { 'IntuneProtection', 'Intune protection policy' }
            }
            $BackupConfig = if ($BackupData.$Task -is [string]) { $BackupData.$Task | ConvertFrom-Json } else { $BackupData.$Task }
            foreach ($Template in $BackupConfig) {
                try {
                    $null = Set-CIPPIntunePolicy -TemplateType $Template.Type -TenantFilter $TenantFilter -DisplayName $Template.DisplayName -Description $Template.Description -RawJSON ($Template.TemplateJson) -Headers $Headers -APINAME $APINAME -ErrorAction SilentlyContinue
                    $restorationStats[$StatName].success++
                    $RestoreData.Add("Restored $Label $($Template.DisplayName) from backup")
                } catch {
                    $restorationStats[$StatName].failed++
                    $ErrorMessage = Get-CippException -Exception $_
                    $RestoreData.Add("Could not restore $Label $($Template.DisplayName): $($ErrorMessage.NormalizedError)")
                    Write-LogMessage -Headers $Headers -API $APINAME -tenant $TenantFilter -message "Could not restore $Label $($Template.DisplayName): $($ErrorMessage.NormalizedError)" -Sev 'Error' -LogData $ErrorMessage
                }
            }
        }

        'antispam' {
            try {
                $BackupConfig = if ($BackupData.antispam -is [string]) { $BackupData.antispam | ConvertFrom-Json } else { $BackupData.antispam }
                if ($BackupConfig -is [string]) { $BackupConfig = $BackupConfig | ConvertFrom-Json }
                $BackupPolicies = $BackupConfig.policies
                $BackupRules = $BackupConfig.rules
                $CurrentPolicies = New-ExoRequest -tenantid $Tenantfilter -cmdlet 'Get-HostedContentFilterPolicy' -ErrorAction Stop | Select-Object * -ExcludeProperty *odata*, *data.type*
                if (-not $CurrentPolicies.Identity) { throw 'Exchange returned no policies. The default policy should always be present.' }
                $CurrentRules = New-ExoRequest -tenantid $Tenantfilter -cmdlet 'Get-HostedContentFilterRule' -ErrorAction Stop | Select-Object * -ExcludeProperty *odata*, *data.type*
                if ($null -ne $CurrentRules -and -not $CurrentRules.Identity) { throw 'Exchange returned a response without rule identities.' }
            } catch {
                $ErrorMessage = Get-CippException -Exception $_
                $RestoreData.Add("Could not obtain Anti-Spam Configuration: $($ErrorMessage.NormalizedError) ")
                Write-LogMessage -Headers $Headers -API $APINAME -message "Could not obtain Anti-Spam Configuration: $($ErrorMessage.NormalizedError) " -Sev 'Error' -LogData $ErrorMessage
                return $RestoreData
            }

            $policyparams = @(
                'AddXHeaderValue',
                'AdminDisplayName',
                'AllowedSenderDomains',
                'AllowedSenders',
                'BlockedSenderDomains',
                'BlockedSenders',
                'BulkQuarantineTag',
                'BulkSpamAction',
                'BulkThreshold',
                'DownloadLink',
                'EnableEndUserSpamNotifications',
                'EnableLanguageBlockList',
                'EnableRegionBlockList',
                'EndUserSpamNotificationCustomFromAddress',
                'EndUserSpamNotificationCustomFromName',
                'EndUserSpamNotificationCustomSubject',
                'EndUserSpamNotificationFrequency',
                'EndUserSpamNotificationLanguage',
                'EndUserSpamNotificationLimit',
                'HighConfidencePhishAction',
                'HighConfidencePhishQuarantineTag',
                'HighConfidenceSpamAction',
                'HighConfidenceSpamQuarantineTag',
                'IncreaseScoreWithBizOrInfoUrls',
                'IncreaseScoreWithImageLinks',
                'IncreaseScoreWithNumericIps',
                'IncreaseScoreWithRedirectToOtherPort',
                'InlineSafetyTipsEnabled',
                'IntraOrgFilterState',
                'LanguageBlockList',
                'MarkAsSpamBulkMail',
                'MarkAsSpamEmbedTagsInHtml',
                'MarkAsSpamEmptyMessages',
                'MarkAsSpamFormTagsInHtml',
                'MarkAsSpamFramesInHtml',
                'MarkAsSpamFromAddressAuthFail',
                'MarkAsSpamJavaScriptInHtml',
                'MarkAsSpamNdrBackscatter',
                'MarkAsSpamObjectTagsInHtml',
                'MarkAsSpamSensitiveWordList',
                'MarkAsSpamSpfRecordHardFail',
                'MarkAsSpamWebBugsInHtml',
                'ModifySubjectValue',
                'PhishQuarantineTag',
                'PhishSpamAction',
                'PhishZapEnabled',
                'QuarantineRetentionPeriod',
                'RedirectToRecipients',
                'RegionBlockList',
                'SpamAction',
                'SpamQuarantineTag',
                'SpamZapEnabled',
                'TestModeAction',
                'TestModeBccToRecipients'
            )

            $ruleparams = @(
                'Name',
                'HostedContentFilterPolicy',
                'Comments',
                'Enabled',
                'ExceptIfRecipientDomainIs',
                'ExceptIfSentTo',
                'ExceptIfSentToMemberOf',
                'Priority',
                'RecipientDomainIs',
                'SentTo',
                'SentToMemberOf'
            )

            $FailedPolicies = [System.Collections.Generic.HashSet[string]]::new([System.StringComparer]::OrdinalIgnoreCase)
            foreach ($policy in $BackupPolicies) {
                try {
                    if ($policy.Identity -in $CurrentPolicies.Identity) {
                        if ($overwrite) {
                            $cmdparams = @{
                                Identity = $policy.Identity
                            }

                            foreach ($param in $policyparams) {
                                if ($policy.PSObject.Properties[$param]) {
                                    if ($param -eq 'IntraOrgFilterState' -and $policy.$param -eq 'Default') {
                                        if ('Default' -notin $CurrentPolicies.Where({ $_.Identity -eq $policy.Identity }).IntraOrgFilterState) { $cmdparams[$param] = 'HighConfidencePhish' }
                                    } else {
                                        $cmdparams[$param] = $policy.$param
                                    }
                                }
                            }

                            $null = New-ExoRequest -TenantId $Tenantfilter -cmdlet 'Set-HostedContentFilterPolicy' -cmdparams $cmdparams -UseSystemMailbox $true

                            Write-LogMessage -message "Restored $($policy.Identity) from backup" -Sev 'Info'
                            $restorationStats['AntiSpam'].success++
                            $IntraOrgNote = if ($policy.IntraOrgFilterState -eq 'Default' -and $cmdparams.IntraOrgFilterState) { ' Intra-organisation filtering was set to High confidence phishing, because Microsoft does not accept Default on a policy that has been changed. Default currently means the same.' }
                            $RestoreData.Add("Restored $($policy.Identity) from backup.$IntraOrgNote")
                        }
                    } else {
                        $cmdparams = @{
                            Name = $policy.Name
                        }

                        foreach ($param in $policyparams) {
                            if ($policy.PSObject.Properties[$param] -and ($param -ne 'IntraOrgFilterState' -or $policy.$param -ne 'Default')) {
                                $cmdparams[$param] = $policy.$param
                            }
                        }

                        $null = New-ExoRequest -TenantId $Tenantfilter -cmdlet 'New-HostedContentFilterPolicy' -cmdparams $cmdparams -UseSystemMailbox $true

                        Write-LogMessage -message "Restored $($policy.Identity) from backup" -Sev 'Info'
                        $restorationStats['AntiSpam'].success++
                        $RestoreData.Add("Restored $($policy.Identity) from backup.")
                    }
                } catch {
                    $null = $FailedPolicies.Add($policy.Identity)
                    $null = $FailedPolicies.Add($policy.Name)
                    $restorationStats['AntiSpam'].failed++
                    $ErrorMessage = Get-CippException -Exception $_
                    $RestoreData.Add("Could not restore Anti-spam policy $($policy.Identity) : $($ErrorMessage.NormalizedError) ")
                    Write-LogMessage -Headers $Headers -API $APINAME -message "Could not restore Anti-spam policy $($policy.Identity) : $($ErrorMessage.NormalizedError) " -Sev 'Error' -LogData $ErrorMessage
                }
            }

            $RuleCount = $CurrentRules.Count
            $RestoredRules = [System.Collections.Generic.List[hashtable]]::new()
            foreach ($rule in ($BackupRules | Sort-Object -Property Priority)) {
                try {
                    if ($rule.State -eq 'Enabled' -and $FailedPolicies.Contains($rule.HostedContentFilterPolicy)) {
                        throw "The linked policy $($rule.HostedContentFilterPolicy) could not be restored."
                    }
                    if ($rule.Identity -in $CurrentRules.Identity) {
                        if ($overwrite) {
                            $cmdparams = @{
                                Identity = $rule.Identity
                            }

                            foreach ($param in $ruleparams) {
                                if ($rule.PSObject.Properties[$param]) {
                                    if ($param -eq 'Enabled') {
                                        $cmdparams[$param] = if ($rule.State -eq 'Enabled') { $true } else { $false }
                                    } elseif ($param -ne 'HostedContentFilterPolicy' -or $rule.$param -notin $CurrentRules.Where({ $_.Identity -eq $rule.Identity }).HostedContentFilterPolicy) {
                                        $cmdparams[$param] = $rule.$param
                                    }
                                }
                            }

                            if ($cmdparams.Priority -gt $RuleCount - 1) { $cmdparams.Priority = $RuleCount - 1 }
                            $ChangeState = $rule.State -and $rule.State -notin $CurrentRules.Where({ $_.Identity -eq $rule.Identity }).State
                            if ($ChangeState -and $rule.State -eq 'Disabled') {
                                $null = New-ExoRequest -TenantId $Tenantfilter -cmdlet 'Disable-HostedContentFilterRule' -cmdparams @{ Identity = $rule.Identity } -UseSystemMailbox $true
                            }
                            $null = New-ExoRequest -TenantId $Tenantfilter -cmdlet 'Set-HostedContentFilterRule' -cmdparams $cmdparams -UseSystemMailbox $true
                            if ($ChangeState -and $rule.State -eq 'Enabled') {
                                $null = New-ExoRequest -TenantId $Tenantfilter -cmdlet 'Enable-HostedContentFilterRule' -cmdparams @{ Identity = $rule.Identity } -UseSystemMailbox $true
                            }

                            Write-LogMessage -message "Restored $($rule.Identity) from backup" -Sev 'Info'
                            $restorationStats['AntiSpam'].success++
                            $RestoredRules.Add(@{ Line = $RestoreData.Count; Identity = $rule.Identity; Priority = $rule.Priority })
                            $RestoreData.Add("Restored anti-spam rule $($rule.Identity) from backup.")
                        }
                    } else {
                        $cmdparams = @{
                            Name = $rule.Name
                        }

                        foreach ($param in $ruleparams) {
                            if ($rule.PSObject.Properties[$param] -or ($param -eq 'Enabled' -and $rule.State)) {
                                if ($param -eq 'Enabled') {
                                    $cmdparams[$param] = if ($rule.State -eq 'Enabled') { $true } else { $false }
                                } else {
                                    $cmdparams[$param] = $rule.$param
                                }
                            }
                        }

                        if ($cmdparams.Priority -gt $RuleCount) { $cmdparams.Priority = $RuleCount }
                        $null = New-ExoRequest -TenantId $Tenantfilter -cmdlet 'New-HostedContentFilterRule' -cmdparams $cmdparams -UseSystemMailbox $true
                        $RuleCount++

                        Write-LogMessage -message "Restored $($rule.Identity) from backup" -Sev 'Info'
                        $restorationStats['AntiSpam'].success++
                        $RestoredRules.Add(@{ Line = $RestoreData.Count; Identity = $rule.Identity; Priority = $rule.Priority })
                        $RestoreData.Add("Restored anti-spam rule $($rule.Identity) from backup.")
                    }
                } catch {
                    $restorationStats['AntiSpam'].failed++
                    $ErrorMessage = Get-CippException -Exception $_
                    $RestoreData.Add("Could not restore Anti-spam rule $($rule.Identity) : $($ErrorMessage.NormalizedError) ")
                    Write-LogMessage -Headers $Headers -API $APINAME -message "Could not restore Anti-spam rule $($rule.Identity) : $($ErrorMessage.NormalizedError) " -Sev 'Error' -LogData $ErrorMessage
                }
            }

            if ($RestoredRules.Count -gt 0) {
                $FinalPriority = @{}
                try {
                    foreach ($Live in (New-ExoRequest -tenantid $Tenantfilter -cmdlet 'Get-HostedContentFilterRule' -ErrorAction Stop)) {
                        $FinalPriority[$Live.Identity] = $Live.Priority
                    }
                } catch {
                    $ErrorMessage = Get-CippException -Exception $_
                    Write-LogMessage -Headers $Headers -API $APINAME -tenant $TenantFilter -message "Could not read Anti-spam rules after the restore: $($ErrorMessage.NormalizedError) " -Sev 'Warning' -LogData $ErrorMessage
                }
                foreach ($Restored in $RestoredRules) {
                    $Final = $FinalPriority[$Restored.Identity]
                    $Note = if ($null -eq $Final) { ' Its final priority could not be confirmed.' } elseif ($null -ne $Restored.Priority -and $Final -ne $Restored.Priority) { " It is at priority $Final; the backup had priority $($Restored.Priority), because other rules were not part of this restore or the tenant has fewer rules now." }
                    if ($Note) { $RestoreData[$Restored.Line] = "$($RestoreData[$Restored.Line])$Note" }
                }
            }
        }

        'antiphishing' {
            try {
                $BackupConfig = if ($BackupData.antiphishing -is [string]) { $BackupData.antiphishing | ConvertFrom-Json } else { $BackupData.antiphishing }
                if ($BackupConfig -is [string]) { $BackupConfig = $BackupConfig | ConvertFrom-Json }
                $BackupPolicies = $BackupConfig.policies
                $BackupRules = $BackupConfig.rules
                $CurrentPolicies = New-ExoRequest -tenantid $Tenantfilter -cmdlet 'Get-AntiPhishPolicy' -ErrorAction Stop | Select-Object * -ExcludeProperty *odata*, *data.type*
                if (-not $CurrentPolicies.Identity) { throw 'Exchange returned no policies. The default policy should always be present.' }
                $CurrentRules = New-ExoRequest -tenantid $Tenantfilter -cmdlet 'Get-AntiPhishRule' -ErrorAction Stop | Select-Object * -ExcludeProperty *odata*, *data.type*
                if ($null -ne $CurrentRules -and -not $CurrentRules.Identity) { throw 'Exchange returned a response without rule identities.' }
            } catch {
                $ErrorMessage = Get-CippException -Exception $_
                $RestoreData.Add("Could not obtain Anti-Phishing Configuration: $($ErrorMessage.NormalizedError) ")
                Write-LogMessage -Headers $Headers -API $APINAME -message "Could not obtain Anti-Phishing Configuration: $($ErrorMessage.NormalizedError) " -Sev 'Error' -LogData $ErrorMessage
                return $RestoreData
            }

            $policyparams = @(
                'AdminDisplayName',
                'AuthenticationFailAction',
                'DmarcQuarantineAction',
                'DmarcRejectAction',
                'EnableFirstContactSafetyTips',
                'EnableMailboxIntelligence',
                'EnableMailboxIntelligenceProtection',
                'EnableOrganizationDomainsProtection',
                'EnableSimilarDomainsSafetyTips',
                'EnableSimilarUsersSafetyTips',
                'EnableSpoofIntelligence',
                'EnableTargetedDomainsProtection',
                'EnableTargetedUserProtection',
                'EnableUnauthenticatedSender',
                'EnableUnusualCharactersSafetyTips',
                'EnableViaTag',
                'ExcludedDomains',
                'ExcludedSenders',
                'HonorDmarcPolicy',
                'ImpersonationProtectionState',
                'MailboxIntelligenceProtectionAction',
                'MailboxIntelligenceProtectionActionRecipients',
                'MailboxIntelligenceQuarantineTag',
                'PhishThresholdLevel',
                'SimilarUsersSafetyTipsCustomText',
                'SpoofQuarantineTag',
                'TargetedDomainActionRecipients',
                'TargetedDomainProtectionAction',
                'TargetedDomainQuarantineTag',
                'TargetedDomainsToProtect',
                'TargetedUserActionRecipients',
                'TargetedUserProtectionAction',
                'TargetedUserQuarantineTag',
                'TargetedUsersToProtect'
            )

            $ruleparams = @(
                'Name',
                'AntiPhishPolicy',
                'Comments',
                'Enabled',
                'ExceptIfRecipientDomainIs',
                'ExceptIfSentTo',
                'ExceptIfSentToMemberOf',
                'Priority',
                'RecipientDomainIs',
                'SentTo',
                'SentToMemberOf'
            )

            $FailedPolicies = [System.Collections.Generic.HashSet[string]]::new([System.StringComparer]::OrdinalIgnoreCase)
            foreach ($policy in $BackupPolicies) {
                try {
                    if ($policy.Identity -in $CurrentPolicies.Identity) {
                        if ($overwrite) {
                            $cmdparams = @{
                                Identity = $policy.Identity
                            }

                            foreach ($param in $policyparams) {
                                if ($policy.PSObject.Properties[$param]) {
                                    $cmdparams[$param] = $policy.$param
                                }
                            }

                            $null = New-ExoRequest -TenantId $Tenantfilter -cmdlet 'Set-AntiPhishPolicy' -cmdparams $cmdparams -UseSystemMailbox $true

                            Write-LogMessage -message "Restored $($policy.Identity) from backup" -Sev 'Info'
                            $restorationStats['AntiPhishing'].success++
                            $RestoreData.Add("Restored $($policy.Identity) from backup.")
                        }
                    } else {
                        $cmdparams = @{
                            Name = $policy.Name
                        }

                        foreach ($param in $policyparams) {
                            if ($policy.PSObject.Properties[$param]) {
                                $cmdparams[$param] = $policy.$param
                            }
                        }

                        $null = New-ExoRequest -TenantId $Tenantfilter -cmdlet 'New-AntiPhishPolicy' -cmdparams $cmdparams -UseSystemMailbox $true

                        Write-LogMessage -message "Restored $($policy.Identity) from backup" -Sev 'Info'
                        $restorationStats['AntiPhishing'].success++
                        $RestoreData.Add("Restored $($policy.Identity) from backup.")
                    }
                } catch {
                    $null = $FailedPolicies.Add($policy.Identity)
                    $null = $FailedPolicies.Add($policy.Name)
                    $restorationStats['AntiPhishing'].failed++
                    $ErrorMessage = Get-CippException -Exception $_
                    $RestoreData.Add("Could not restore Anti-phishing policy $($policy.Identity) : $($ErrorMessage.NormalizedError) ")
                    Write-LogMessage -Headers $Headers -API $APINAME -message "Could not restore Anti-phishing policy $($policy.Identity) : $($ErrorMessage.NormalizedError) " -Sev 'Error' -LogData $ErrorMessage
                }
            }

            $RuleCount = $CurrentRules.Count
            $RestoredRules = [System.Collections.Generic.List[hashtable]]::new()
            foreach ($rule in ($BackupRules | Sort-Object -Property Priority)) {
                try {
                    if ($rule.State -eq 'Enabled' -and $FailedPolicies.Contains($rule.AntiPhishPolicy)) {
                        throw "The linked policy $($rule.AntiPhishPolicy) could not be restored."
                    }
                    if ($rule.Identity -in $CurrentRules.Identity) {
                        if ($overwrite) {
                            $cmdparams = @{
                                Identity = $rule.Identity
                            }

                            foreach ($param in $ruleparams) {
                                if ($rule.PSObject.Properties[$param]) {
                                    if ($param -eq 'Enabled') {
                                        $cmdparams[$param] = if ($rule.State -eq 'Enabled') { $true } else { $false }
                                    } elseif ($param -ne 'AntiPhishPolicy' -or $rule.$param -notin $CurrentRules.Where({ $_.Identity -eq $rule.Identity }).AntiPhishPolicy) {
                                        $cmdparams[$param] = $rule.$param
                                    }
                                }
                            }

                            if ($cmdparams.Priority -gt $RuleCount - 1) { $cmdparams.Priority = $RuleCount - 1 }
                            $ChangeState = $rule.State -and $rule.State -notin $CurrentRules.Where({ $_.Identity -eq $rule.Identity }).State
                            if ($ChangeState -and $rule.State -eq 'Disabled') {
                                $null = New-ExoRequest -TenantId $Tenantfilter -cmdlet 'Disable-AntiPhishRule' -cmdparams @{ Identity = $rule.Identity } -UseSystemMailbox $true
                            }
                            $null = New-ExoRequest -TenantId $Tenantfilter -cmdlet 'Set-AntiPhishRule' -cmdparams $cmdparams -UseSystemMailbox $true
                            if ($ChangeState -and $rule.State -eq 'Enabled') {
                                $null = New-ExoRequest -TenantId $Tenantfilter -cmdlet 'Enable-AntiPhishRule' -cmdparams @{ Identity = $rule.Identity } -UseSystemMailbox $true
                            }

                            Write-LogMessage -message "Restored $($rule.Identity) from backup" -Sev 'Info'
                            $restorationStats['AntiPhishing'].success++
                            $RestoredRules.Add(@{ Line = $RestoreData.Count; Identity = $rule.Identity; Priority = $rule.Priority })
                            $RestoreData.Add("Restored anti-phishing rule $($rule.Identity) from backup.")
                        }
                    } else {
                        $cmdparams = @{
                            Name = $rule.Name
                        }

                        foreach ($param in $ruleparams) {
                            if ($rule.PSObject.Properties[$param] -or ($param -eq 'Enabled' -and $rule.State)) {
                                if ($param -eq 'Enabled') {
                                    $cmdparams[$param] = if ($rule.State -eq 'Enabled') { $true } else { $false }
                                } else {
                                    $cmdparams[$param] = $rule.$param
                                }
                            }
                        }

                        if ($cmdparams.Priority -gt $RuleCount) { $cmdparams.Priority = $RuleCount }
                        $null = New-ExoRequest -TenantId $Tenantfilter -cmdlet 'New-AntiPhishRule' -cmdparams $cmdparams -UseSystemMailbox $true
                        $RuleCount++

                        Write-LogMessage -message "Restored $($rule.Identity) from backup" -Sev 'Info'
                        $restorationStats['AntiPhishing'].success++
                        $RestoredRules.Add(@{ Line = $RestoreData.Count; Identity = $rule.Identity; Priority = $rule.Priority })
                        $RestoreData.Add("Restored anti-phishing rule $($rule.Identity) from backup.")
                    }
                } catch {
                    $restorationStats['AntiPhishing'].failed++
                    $ErrorMessage = Get-CippException -Exception $_
                    $RestoreData.Add("Could not restore Anti-phishing rule $($rule.Identity) : $($ErrorMessage.NormalizedError) ")
                    Write-LogMessage -Headers $Headers -API $APINAME -message "Could not restore Anti-phishing rule $($rule.Identity) : $($ErrorMessage.NormalizedError) " -Sev 'Error' -LogData $ErrorMessage
                }
            }

            if ($RestoredRules.Count -gt 0) {
                $FinalPriority = @{}
                try {
                    foreach ($Live in (New-ExoRequest -tenantid $Tenantfilter -cmdlet 'Get-AntiPhishRule' -ErrorAction Stop)) {
                        $FinalPriority[$Live.Identity] = $Live.Priority
                    }
                } catch {
                    $ErrorMessage = Get-CippException -Exception $_
                    Write-LogMessage -Headers $Headers -API $APINAME -tenant $TenantFilter -message "Could not read Anti-phishing rules after the restore: $($ErrorMessage.NormalizedError) " -Sev 'Warning' -LogData $ErrorMessage
                }
                foreach ($Restored in $RestoredRules) {
                    $Final = $FinalPriority[$Restored.Identity]
                    $Note = if ($null -eq $Final) { ' Its final priority could not be confirmed.' } elseif ($null -ne $Restored.Priority -and $Final -ne $Restored.Priority) { " It is at priority $Final; the backup had priority $($Restored.Priority), because other rules were not part of this restore or the tenant has fewer rules now." }
                    if ($Note) { $RestoreData[$Restored.Line] = "$($RestoreData[$Restored.Line])$Note" }
                }
            }
        }
        'teamsvoice' {
            Write-Information "Restore Teams phone number assignments for $TenantFilter"
            $Backup = if ($BackupData.teamsvoice -is [string]) { $BackupData.teamsvoice | ConvertFrom-Json } else { $BackupData.teamsvoice }
            $BaseUri = 'https://graph.microsoft.com/v1.0/admin/teams/telephoneNumberManagement/numberAssignments'
            try {
                $LiveNumbers = New-GraphGetRequest -uri $BaseUri -tenantid $TenantFilter
                # One POST per number: $batch fails with an IIS 'Request Too Long' page (see Remove-CIPPUserTeamsPhoneDIDs).
                foreach ($Number in $Backup) {
                    $PhoneNumber = $Number.telephoneNumber
                    try {
                        $Live = $LiveNumbers | Where-Object { $_.telephoneNumber -eq $PhoneNumber } | Select-Object -First 1
                        # assignmentCategory can only change through unassign + assign (updateNumber does not take it),
                        # so a same-holder category change falls through to the overwrite move path below.
                        $CategoryChanged = $Number.assignmentCategory -and $Live.assignmentCategory -and $Live.assignmentCategory -ne $Number.assignmentCategory
                        if ($Live.assignmentTargetId -eq $Number.assignmentTargetId -and -not ($overwrite -and $CategoryChanged)) {
                            if ($overwrite -and $Number.locationId -and $Live.locationId -ne $Number.locationId) {
                                # Same holder, different emergency location: updateNumber is synchronous and only touches the optional attributes.
                                $UpdateBody = @{ telephoneNumber = $PhoneNumber; locationId = $Number.locationId }
                                $null = New-GraphPOSTRequest -uri "$BaseUri/updateNumber" -tenantid $TenantFilter -body ($UpdateBody | ConvertTo-Json -Compress) -type POST
                                $restorationStats['TeamsPhoneNumbers'].success++
                                Write-LogMessage -Headers $Headers -API $APINAME -tenant $TenantFilter -message "Restored emergency location of Teams phone number $PhoneNumber from backup" -Sev 'Info'
                                $RestoreData.Add("Restored emergency location of Teams phone number $PhoneNumber")
                            } else {
                                $RestoreData.Add("Teams phone number $PhoneNumber is already assigned to $($Number.assignmentTargetId)")
                            }
                            continue
                        }
                        $NumberType = Get-CippTeamsNumberType -NumberType $Number.numberType
                        if ($Live.assignmentStatus -ne 'unassigned' -and $Live.assignmentTargetId) {
                            if (-not $overwrite) {
                                $RestoreData.Add("Teams phone number $PhoneNumber is assigned to $($Live.assignmentTargetId) and overwrite is disabled")
                                continue
                            }
                            $UnassignBody = @{ telephoneNumber = $PhoneNumber; numberType = $NumberType }
                            $null = New-GraphPOSTRequest -uri "$BaseUri/unassignNumber" -tenantid $TenantFilter -body ($UnassignBody | ConvertTo-Json -Compress) -type POST
                            # unassignNumber is async (202); assigning before it lands fails because the number is still held.
                            # ponytail: fixed 30s poll of the full list, follow the 202 Location operation URL once New-GraphPOSTRequest exposes response headers.
                            $Attempts = 0
                            do {
                                Start-Sleep -Seconds 3
                                $Attempts++
                                $Current = New-GraphGetRequest -uri $BaseUri -tenantid $TenantFilter | Where-Object { $_.telephoneNumber -eq $PhoneNumber } | Select-Object -First 1
                            } while ($Current.assignmentStatus -ne 'unassigned' -and $Attempts -lt 10)
                            if ($Current.assignmentStatus -ne 'unassigned') {
                                throw "Unassignment of $PhoneNumber from $($Live.assignmentTargetId) did not complete in time, run the restore again"
                            }
                        }
                        $AssignBody = @{
                            telephoneNumber    = $PhoneNumber
                            assignmentTargetId = $Number.assignmentTargetId
                            numberType         = $NumberType
                        }
                        if ($Number.assignmentCategory) { $AssignBody.assignmentCategory = $Number.assignmentCategory }
                        if ($Number.locationId) { $AssignBody.locationId = $Number.locationId }
                        # assignNumber is asynchronous: 202 Accepted, Enterprise Voice is enabled on the target as a side effect.
                        $null = New-GraphPOSTRequest -uri "$BaseUri/assignNumber" -tenantid $TenantFilter -body ($AssignBody | ConvertTo-Json -Compress) -type POST
                        $restorationStats['TeamsPhoneNumbers'].success++
                        Write-LogMessage -Headers $Headers -API $APINAME -tenant $TenantFilter -message "Submitted assignment of Teams phone number $PhoneNumber to $($Number.assignmentTargetId) from backup" -Sev 'Info'
                        $RestoreData.Add("Submitted assignment of Teams phone number $PhoneNumber to $($Number.assignmentTargetId)")
                    } catch {
                        $restorationStats['TeamsPhoneNumbers'].failed++
                        $ErrorMessage = Get-CippException -Exception $_
                        Write-LogMessage -Headers $Headers -API $APINAME -tenant $TenantFilter -message "Could not restore Teams phone number $PhoneNumber : $($ErrorMessage.NormalizedError)" -Sev 'Error' -LogData $ErrorMessage
                        $RestoreData.Add("Could not restore Teams phone number $PhoneNumber : $($ErrorMessage.NormalizedError)")
                    }
                }
            } catch {
                $ErrorMessage = Get-CippException -Exception $_
                Write-LogMessage -Headers $Headers -API $APINAME -tenant $TenantFilter -message "Could not restore Teams phone numbers: $($ErrorMessage.NormalizedError)" -Sev 'Error' -LogData $ErrorMessage
                $RestoreData.Add("Could not restore Teams phone numbers: $($ErrorMessage.NormalizedError)")
            }
        }
        'CippWebhookAlerts' {
            Write-Information "Restore Webhook Alerts for $TenantFilter"
            $WebhookTable = Get-CIPPTable -TableName 'WebhookRules'
            $Backup = if ($BackupData.CippWebhookAlerts -is [string]) { $BackupData.CippWebhookAlerts | ConvertFrom-Json } else { $BackupData.CippWebhookAlerts }
            try {
                Add-CIPPAzDataTableEntity @WebhookTable -Entity ($Backup | Select-Object * -ExcludeProperty Timestamp) -Force
                $restorationStats['WebhookAlerts'].success++
                Write-LogMessage -Headers $Headers -API $APINAME -tenant $TenantFilter -message 'Restored Webhook Alerts from backup' -Sev 'Info'
                $RestoreData.Add('Restored Webhook Alerts from backup')
            } catch {
                $restorationStats['WebhookAlerts'].failed++
                $ErrorMessage = Get-CippException -Exception $_
                Write-LogMessage -Headers $Headers -API $APINAME -tenant $TenantFilter -message "Could not restore Webhook Alerts: $($ErrorMessage.NormalizedError)" -Sev 'Error' -LogData $ErrorMessage
                $RestoreData.Add("Could not restore Webhook Alerts $($ErrorMessage.NormalizedError)")
            }
        }
        'CippScriptedAlerts' {
            Write-Information "Restore Scripted Alerts for $TenantFilter"
            $ScheduledTasks = Get-CIPPTable -TableName 'ScheduledTasks'
            $Backup = if ($BackupData.CippScriptedAlerts -is [string]) { $BackupData.CippScriptedAlerts | ConvertFrom-Json } else { $BackupData.CippScriptedAlerts }
            try {
                Add-CIPPAzDataTableEntity @ScheduledTasks -Entity ($Backup | Select-Object * -ExcludeProperty Timestamp) -Force
                $restorationStats['ScriptedAlerts'].success++
                Write-LogMessage -Headers $Headers -API $APINAME -tenant $TenantFilter -message 'Restored Scripted Alerts from backup' -Sev 'Info'
                $RestoreData.Add('Restored Scripted Alerts from backup')
            } catch {
                $restorationStats['ScriptedAlerts'].failed++
                $ErrorMessage = Get-CippException -Exception $_
                Write-LogMessage -Headers $Headers -API $APINAME -tenant $TenantFilter -message "Could not restore Scripted Alerts: $($ErrorMessage.NormalizedError)" -Sev 'Error' -LogData $ErrorMessage
                $RestoreData.Add("Could not restore Scripted Alerts $($ErrorMessage.NormalizedError) ")
            }
        }
    }

    # Build summary message
    $summaryParts = @()
    $successCount = 0
    $failureCount = 0

    foreach ($type in $restorationStats.Keys) {
        $successCount += $restorationStats[$type].success
        $failureCount += $restorationStats[$type].failed

        if ($restorationStats[$type].success -gt 0) {
            $pluralForm = if ($restorationStats[$type].success -eq 1) { $type.TrimEnd('s') } else { $type }
            $summaryParts += "$($restorationStats[$type].success) $pluralForm"
        }
    }

    if ($summaryParts.Count -gt 0) {
        $summary = 'Restored: ' + ($summaryParts -join ', ') + ' from backup'
        if ($failureCount -gt 0) {
            $summary += " ($failureCount items failed)"
        }
        $RestoreData.Add($summary)
    } elseif ($failureCount -eq 0 -and $successCount -eq 0) {
        $RestoreData.Add('No items were restored from backup.')
    }

    return $RestoreData
}
