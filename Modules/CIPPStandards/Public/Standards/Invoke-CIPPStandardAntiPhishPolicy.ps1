function Invoke-CIPPStandardAntiPhishPolicy {
    <#
    .FUNCTIONALITY
        Internal
    .COMPONENT
        (APIName) AntiPhishPolicy
    .SYNOPSIS
        (Label) Default Anti-Phishing Policy
    .DESCRIPTION
        (Helptext) This creates a Anti-Phishing policy that automatically enables Mailbox Intelligence and spoofing, optional switches for Mail tips.
        (DocsDescription) This creates a Anti-Phishing policy that automatically enables Mailbox Intelligence and spoofing, optional switches for Mail tips.
    .NOTES
        CAT
            Defender Standards
        TAG
            "mdo_antiphishingpolicies"
            "mdo_phishthresholdlevel"
            "mdo_similaruserssafetytips"
            "mdo_similardomainssafetytips"
            "mdo_unusualcharacterssafetytips"
            "CIS M365 5.0 (2.1.7)"
            "NIST CSF 2.0 (DE.CM-09)"
            "ORCA115"
            "ORCA180"
            "ORCA220"
            "ORCA221"
            "ORCA222"
            "ORCA223"
            "ORCA230"
            "ORCA111"
            "ORCA112"
            "ORCA116"
            "ORCA119"
            "ORCA123"
            "ORCA224"
            "ORCA241"
            "mdo_enablemailboxintelligence"
            "mdo_mailboxintelligenceprotection"
            "mdo_mailboxintelligenceprotectionaction"
            "mdo_targetedusersprotection"
            "mdo_enabledomainstoprotect"
            "mdo_targeteduserprotectionaction"
            "mdo_targeteddomainprotectionaction"
        ADDEDCOMPONENT
            {"type":"textField","name":"standards.AntiPhishPolicy.name","label":"Policy Name","required":true,"defaultValue":"CIPP Default Anti-Phishing Policy"}
            {"type":"number","label":"Phishing email threshold. (Default 1)","name":"standards.AntiPhishPolicy.PhishThresholdLevel","defaultValue":1,"validators":{"min":{"value":1,"message":"Minimum value is 1"},"max":{"value":4,"message":"Maximum value is 4"}}}
            {"type":"switch","label":"Show first contact safety tip","name":"standards.AntiPhishPolicy.EnableFirstContactSafetyTips","defaultValue":true}
            {"type":"switch","label":"Show user impersonation safety tip","name":"standards.AntiPhishPolicy.EnableSimilarUsersSafetyTips","defaultValue":true}
            {"type":"switch","label":"Show domain impersonation safety tip","name":"standards.AntiPhishPolicy.EnableSimilarDomainsSafetyTips","defaultValue":true}
            {"type":"switch","label":"Show user impersonation unusual characters safety tip","name":"standards.AntiPhishPolicy.EnableUnusualCharactersSafetyTips","defaultValue":true}
            {"type":"select","multiple":false,"label":"If the message is detected as spoof by spoof intelligence","name":"standards.AntiPhishPolicy.AuthenticationFailAction","options":[{"label":"Quarantine the message","value":"Quarantine"},{"label":"Move to Junk Folder","value":"MoveToJmf"}]}
            {"type":"select","multiple":false,"creatable":true,"label":"Quarantine policy for Spoof","name":"standards.AntiPhishPolicy.SpoofQuarantineTag","options":[{"label":"AdminOnlyAccessPolicy","value":"AdminOnlyAccessPolicy"},{"label":"DefaultFullAccessPolicy","value":"DefaultFullAccessPolicy"},{"label":"DefaultFullAccessWithNotificationPolicy","value":"DefaultFullAccessWithNotificationPolicy"}]}
            {"type":"select","multiple":false,"label":"If a message is detected as user impersonation","name":"standards.AntiPhishPolicy.TargetedUserProtectionAction","options":[{"label":"Move to Junk Folder","value":"MoveToJmf"},{"label":"Delete the message before its delivered","value":"Delete"},{"label":"Quarantine the message","value":"Quarantine"}]}
            {"type":"select","multiple":false,"creatable":true,"label":"Quarantine policy for user impersonation","name":"standards.AntiPhishPolicy.TargetedUserQuarantineTag","options":[{"label":"AdminOnlyAccessPolicy","value":"AdminOnlyAccessPolicy"},{"label":"DefaultFullAccessPolicy","value":"DefaultFullAccessPolicy"},{"label":"DefaultFullAccessWithNotificationPolicy","value":"DefaultFullAccessWithNotificationPolicy"}]}
            {"type":"select","multiple":false,"label":"If a message is detected as domain impersonation","name":"standards.AntiPhishPolicy.TargetedDomainProtectionAction","options":[{"label":"Move to Junk Folder","value":"MoveToJmf"},{"label":"Delete the message before its delivered","value":"Delete"},{"label":"Quarantine the message","value":"Quarantine"}]}
            {"type":"select","multiple":false,"creatable":true,"label":"Quarantine policy for domain impersonation","name":"standards.AntiPhishPolicy.TargetedDomainQuarantineTag","options":[{"label":"DefaultFullAccessWithNotificationPolicy","value":"DefaultFullAccessWithNotificationPolicy"},{"label":"AdminOnlyAccessPolicy","value":"AdminOnlyAccessPolicy"},{"label":"DefaultFullAccessPolicy","value":"DefaultFullAccessPolicy"}]}
            {"type":"select","multiple":false,"label":"If Mailbox Intelligence detects an impersonated user","name":"standards.AntiPhishPolicy.MailboxIntelligenceProtectionAction","options":[{"label":"Move to Junk Folder","value":"MoveToJmf"},{"label":"Delete the message before its delivered","value":"Delete"},{"label":"Quarantine the message","value":"Quarantine"}]}
            {"type":"select","multiple":false,"creatable":true,"label":"Apply quarantine policy","name":"standards.AntiPhishPolicy.MailboxIntelligenceQuarantineTag","options":[{"label":"AdminOnlyAccessPolicy","value":"AdminOnlyAccessPolicy"},{"label":"DefaultFullAccessPolicy","value":"DefaultFullAccessPolicy"},{"label":"DefaultFullAccessWithNotificationPolicy","value":"DefaultFullAccessWithNotificationPolicy"}]}
        IMPACT
            Low Impact
        ADDEDDATE
            2024-03-25
        POWERSHELLEQUIVALENT
            Set-AntiPhishPolicy or New-AntiPhishPolicy
        RECOMMENDEDBY
            "CIS"
        REQUIREDCAPABILITIES
            "EXCHANGE_S_STANDARD"
            "EXCHANGE_S_ENTERPRISE"
            "EXCHANGE_S_STANDARD_GOV"
            "EXCHANGE_S_ENTERPRISE_GOV"
            "EXCHANGE_LITE"
        UPDATECOMMENTBLOCK
            Run the Tools\Update-StandardsComments.ps1 script to update this comment block
    .LINK
        https://docs.cipp.app/user-documentation/tenant/standards/alignment/templates/available-standards
    #>

    param($Tenant, $Settings)
    $TestResult = Test-CIPPStandardLicense -StandardName 'AntiPhishPolicy' -TenantFilter $Tenant -Preset Exchange #No Foundation because that does not allow powershell access

    if ($TestResult -eq $false) {
        return $true
    } #we're done.
    ##$Rerun -Type Standard -Tenant $Tenant -Settings $Settings 'AntiPhishPolicy'

    foreach ($Field in @('AuthenticationFailAction', 'SpoofQuarantineTag', 'MailboxIntelligenceProtectionAction', 'MailboxIntelligenceQuarantineTag', 'TargetedUserProtectionAction', 'TargetedUserQuarantineTag', 'TargetedDomainProtectionAction', 'TargetedDomainQuarantineTag')) {
        if ($null -ne $Settings.$Field.value) { $Settings.$Field = $Settings.$Field.value }
    }

    $TenantCapabilities = Get-CIPPTenantCapabilities -TenantFilter $Tenant
    $MDOLicensed = $TenantCapabilities.ATP_ENTERPRISE -eq $true
    Write-Information "MDOLicensed: $MDOLicensed"

    # Single data retrieval for Get-AntiPhishRule (used twice) with error handling
    try {
        $AllAntiPhishRule = New-ExoRequest -tenantid $Tenant -cmdlet 'Get-AntiPhishRule'
    } catch {
        $ErrorMessage = Get-NormalizedError -Message $_.Exception.Message
        Write-LogMessage -API 'Standards' -Tenant $Tenant -Message "Could not get the AntiPhishRule state for $Tenant. Error: $ErrorMessage" -Sev Error
        return
    }

    # Use custom name if provided, otherwise use default for backward compatibility
    $PolicyName = if ($Settings.name) { $Settings.name } else { 'CIPP Default Anti-Phishing Policy' }
    $PolicyList = if ($PolicyName -eq 'CIPP Default Anti-Phishing Policy') { @($PolicyName, 'Default Anti-Phishing Policy') } else { @($PolicyName) }
    $ExistingPolicy = New-ExoRequest -tenantid $Tenant -cmdlet 'Get-AntiPhishPolicy' | Where-Object -Property Name -In $PolicyList | Select-Object -First 1
    if ($null -eq $ExistingPolicy.Name) {
        # No existing policy - use the configured/default name
        $PolicyName = if ($Settings.name) { $Settings.name } else { 'CIPP Default Anti-Phishing Policy' }
    } else {
        # Use existing policy name if found
        $PolicyName = $ExistingPolicy.Name
    }
    # Derive rule name from policy name, but check for old names for backward compatibility
    $DesiredRuleName = "$PolicyName Rule"
    $RuleList = if ($PolicyList.Count -gt 1) { @($DesiredRuleName, 'CIPP Default Anti-Phishing Rule', 'CIPP Default Anti-Phishing Policy') } else { @($DesiredRuleName) }
    $ExistingRule = $AllAntiPhishRule | Where-Object -Property Name -In $RuleList | Select-Object -First 1
    if ($null -eq $ExistingRule.Name) {
        # No existing rule - use the derived name
        $RuleName = $DesiredRuleName
    } else {
        # Use existing rule name if found
        $RuleName = $ExistingRule.Name
    }

    $CurrentState = $ExistingPolicy |
        Select-Object Name, Enabled, PhishThresholdLevel, EnableMailboxIntelligence, EnableMailboxIntelligenceProtection, EnableSpoofIntelligence, EnableFirstContactSafetyTips, EnableSimilarUsersSafetyTips, EnableSimilarDomainsSafetyTips, EnableUnusualCharactersSafetyTips, EnableUnauthenticatedSender, EnableViaTag, AuthenticationFailAction, SpoofQuarantineTag, MailboxIntelligenceProtectionAction, MailboxIntelligenceQuarantineTag, TargetedUserProtectionAction, TargetedUserQuarantineTag, TargetedDomainProtectionAction, TargetedDomainQuarantineTag, EnableOrganizationDomainsProtection, EnableTargetedDomainsProtection, EnableTargetedUserProtection

    # Get-AntiPhishPolicy only populates Enabled for the built-in default policy; on a custom policy
    # the active state lives on its rule's State (see Invoke-ListAntiPhishingFilters). Without this
    # the compare shows Enabled = null and the policy reads Non-Compliant even while it is active.
    if ($CurrentState -and $null -ne $ExistingRule.State) {
        $CurrentState.Enabled = $ExistingRule.State -eq 'Enabled'
    }

    if ($MDOLicensed) {
        $StateIsCorrect = ($CurrentState.Name -eq $PolicyName) -and
                          ($CurrentState.Enabled -eq $true) -and
                          ($CurrentState.PhishThresholdLevel -eq $Settings.PhishThresholdLevel) -and
                          ($CurrentState.EnableMailboxIntelligence -eq $true) -and
                          ($CurrentState.EnableMailboxIntelligenceProtection -eq $true) -and
                          ($CurrentState.EnableSpoofIntelligence -eq $true) -and
                          ($CurrentState.EnableFirstContactSafetyTips -eq $Settings.EnableFirstContactSafetyTips) -and
                          ($CurrentState.EnableSimilarUsersSafetyTips -eq $Settings.EnableSimilarUsersSafetyTips) -and
                          ($CurrentState.EnableSimilarDomainsSafetyTips -eq $Settings.EnableSimilarDomainsSafetyTips) -and
                          ($CurrentState.EnableUnusualCharactersSafetyTips -eq $Settings.EnableUnusualCharactersSafetyTips) -and
                          ($CurrentState.EnableUnauthenticatedSender -eq $true) -and
                          ($CurrentState.EnableViaTag -eq $true) -and
                          ($CurrentState.AuthenticationFailAction -eq $Settings.AuthenticationFailAction) -and
                          ($CurrentState.SpoofQuarantineTag -eq $Settings.SpoofQuarantineTag) -and
                          ($CurrentState.MailboxIntelligenceProtectionAction -eq $Settings.MailboxIntelligenceProtectionAction) -and
                          ($CurrentState.MailboxIntelligenceQuarantineTag -eq $Settings.MailboxIntelligenceQuarantineTag) -and
                          ($CurrentState.TargetedUserProtectionAction -eq $Settings.TargetedUserProtectionAction) -and
                          ($CurrentState.TargetedUserQuarantineTag -eq $Settings.TargetedUserQuarantineTag) -and
                          ($CurrentState.TargetedDomainProtectionAction -eq $Settings.TargetedDomainProtectionAction) -and
                          ($CurrentState.TargetedDomainQuarantineTag -eq $Settings.TargetedDomainQuarantineTag) -and
                          ($CurrentState.EnableTargetedDomainsProtection -eq $true) -and
                          ($CurrentState.EnableTargetedUserProtection -eq $true) -and
                          ($CurrentState.EnableOrganizationDomainsProtection -eq $true)

        $CurrentValue = $CurrentState | Select-Object Name, Enabled, PhishThresholdLevel, EnableMailboxIntelligence, EnableMailboxIntelligenceProtection, EnableSpoofIntelligence, EnableFirstContactSafetyTips, EnableSimilarUsersSafetyTips, EnableSimilarDomainsSafetyTips, EnableUnusualCharactersSafetyTips, EnableUnauthenticatedSender, EnableViaTag, AuthenticationFailAction, SpoofQuarantineTag, MailboxIntelligenceProtectionAction, MailboxIntelligenceQuarantineTag, TargetedUserProtectionAction, TargetedUserQuarantineTag, TargetedDomainProtectionAction, TargetedDomainQuarantineTag, EnableOrganizationDomainsProtection, EnableTargetedDomainsProtection, EnableTargetedUserProtection
        $ExpectedValue = [PSCustomObject]@{
            Name                                 = $PolicyName
            Enabled                              = $true
            PhishThresholdLevel                  = $Settings.PhishThresholdLevel
            EnableMailboxIntelligence            = $true
            EnableMailboxIntelligenceProtection  = $true
            EnableSpoofIntelligence              = $true
            EnableFirstContactSafetyTips         = $Settings.EnableFirstContactSafetyTips
            EnableSimilarUsersSafetyTips         = $Settings.EnableSimilarUsersSafetyTips
            EnableSimilarDomainsSafetyTips       = $Settings.EnableSimilarDomainsSafetyTips
            EnableUnusualCharactersSafetyTips    = $Settings.EnableUnusualCharactersSafetyTips
            EnableUnauthenticatedSender          = $true
            EnableViaTag                         = $true
            AuthenticationFailAction             = $Settings.AuthenticationFailAction
            SpoofQuarantineTag                   = $Settings.SpoofQuarantineTag
            MailboxIntelligenceProtectionAction  = $Settings.MailboxIntelligenceProtectionAction
            MailboxIntelligenceQuarantineTag     = $Settings.MailboxIntelligenceQuarantineTag
            TargetedUserProtectionAction         = $Settings.TargetedUserProtectionAction
            TargetedUserQuarantineTag            = $Settings.TargetedUserQuarantineTag
            TargetedDomainProtectionAction       = $Settings.TargetedDomainProtectionAction
            TargetedDomainQuarantineTag          = $Settings.TargetedDomainQuarantineTag
            EnableTargetedDomainsProtection      = $true
            EnableTargetedUserProtection         = $true
            EnableOrganizationDomainsProtection  = $true
        }
    } else {
        $StateIsCorrect = ($CurrentState.Name -eq $PolicyName) -and
                          ($CurrentState.Enabled -eq $true) -and
                          ($CurrentState.EnableSpoofIntelligence -eq $true) -and
                          ($CurrentState.EnableFirstContactSafetyTips -eq $Settings.EnableFirstContactSafetyTips) -and
                          ($CurrentState.EnableUnauthenticatedSender -eq $true) -and
                          ($CurrentState.EnableViaTag -eq $true) -and
                          ($CurrentState.AuthenticationFailAction -eq $Settings.AuthenticationFailAction) -and
                          ($CurrentState.SpoofQuarantineTag -eq $Settings.SpoofQuarantineTag)
        $CurrentValue = $CurrentState | Select-Object Name, Enabled, EnableSpoofIntelligence, EnableFirstContactSafetyTips, EnableUnauthenticatedSender, EnableViaTag, AuthenticationFailAction, SpoofQuarantineTag
        $ExpectedValue = [PSCustomObject]@{
            Name                        = $PolicyName
            Enabled                     = $true
            EnableSpoofIntelligence     = $true
            EnableFirstContactSafetyTips= $Settings.EnableFirstContactSafetyTips
            EnableUnauthenticatedSender = $true
            EnableViaTag                = $true
            AuthenticationFailAction    = $Settings.AuthenticationFailAction
            SpoofQuarantineTag          = $Settings.SpoofQuarantineTag
        }
    }

    $AcceptedDomains = New-ExoRequest -tenantid $Tenant -cmdlet 'Get-AcceptedDomain'

    $RuleState = $AllAntiPhishRule |
        Where-Object -Property Name -EQ $RuleName |
        Select-Object Name, AntiPhishPolicy, Priority, RecipientDomainIs

    $RuleStateIsCorrect = ($RuleState.Name -eq $RuleName) -and
                          ($RuleState.AntiPhishPolicy -eq $PolicyName) -and
                          ($RuleState.Priority -eq 0) -and
                          (!(Compare-Object -ReferenceObject $RuleState.RecipientDomainIs -DifferenceObject $AcceptedDomains.Name))

    if ($Settings.remediate -eq $true) {
        $EnableRule = $ExistingRule.State -eq 'Disabled'
        if ($StateIsCorrect -eq $true) {
            Write-LogMessage -API 'Standards' -tenant $Tenant -message 'Anti-phishing policy already correctly configured' -sev Info
        } else {
            if ($MDOLicensed) {
                $cmdParams = @{
                    Enabled                             = $true
                    PhishThresholdLevel                 = $Settings.PhishThresholdLevel
                    EnableMailboxIntelligence           = $true
                    EnableMailboxIntelligenceProtection = $true
                    EnableSpoofIntelligence             = $true
                    EnableFirstContactSafetyTips        = $Settings.EnableFirstContactSafetyTips
                    EnableSimilarUsersSafetyTips        = $Settings.EnableSimilarUsersSafetyTips
                    EnableSimilarDomainsSafetyTips      = $Settings.EnableSimilarDomainsSafetyTips
                    EnableUnusualCharactersSafetyTips   = $Settings.EnableUnusualCharactersSafetyTips
                    EnableUnauthenticatedSender         = $true
                    EnableViaTag                        = $true
                    AuthenticationFailAction            = $Settings.AuthenticationFailAction
                    SpoofQuarantineTag                  = $Settings.SpoofQuarantineTag
                    MailboxIntelligenceProtectionAction = $Settings.MailboxIntelligenceProtectionAction
                    MailboxIntelligenceQuarantineTag    = $Settings.MailboxIntelligenceQuarantineTag
                    TargetedUserProtectionAction        = $Settings.TargetedUserProtectionAction
                    TargetedUserQuarantineTag           = $Settings.TargetedUserQuarantineTag
                    TargetedDomainProtectionAction      = $Settings.TargetedDomainProtectionAction
                    TargetedDomainQuarantineTag         = $Settings.TargetedDomainQuarantineTag
                    EnableTargetedDomainsProtection     = $true
                    EnableTargetedUserProtection        = $true
                    EnableOrganizationDomainsProtection = $true
                }
            } else {
                $cmdParams = @{
                    Enabled                             = $true
                    EnableSpoofIntelligence             = $true
                    EnableFirstContactSafetyTips        = $Settings.EnableFirstContactSafetyTips
                    EnableUnauthenticatedSender         = $true
                    EnableViaTag                        = $true
                    AuthenticationFailAction            = $Settings.AuthenticationFailAction
                    SpoofQuarantineTag                  = $Settings.SpoofQuarantineTag
                }
            }

            if ($CurrentState.Name -eq $PolicyName) {
                try {
                    $cmdParams.Add('Identity', $PolicyName)
                    New-ExoRequest -tenantid $Tenant -cmdlet 'Set-AntiPhishPolicy' -cmdParams $cmdParams -UseSystemMailbox $true
                    Write-LogMessage -API 'Standards' -tenant $Tenant -message "Updated Anti-phishing policy $PolicyName." -sev Info
                } catch {
                    $EnableRule = $false
                    Write-LogMessage -API 'Standards' -tenant $Tenant -message "Failed to update Anti-phishing policy $PolicyName." -sev Error -LogData $_
                }
            } else {
                try {
                    $cmdParams.Add('Name', $PolicyName)
                    New-ExoRequest -tenantid $Tenant -cmdlet 'New-AntiPhishPolicy' -cmdParams $cmdParams -UseSystemMailbox $true
                    Write-LogMessage -API 'Standards' -tenant $Tenant -message "Created Anti-phishing policy $PolicyName." -sev Info
                } catch {
                    $EnableRule = $false
                    Write-LogMessage -API 'Standards' -tenant $Tenant -message "Failed to create Anti-phishing policy $PolicyName." -sev Error -LogData $_
                }
            }
        }

        if ($RuleStateIsCorrect -eq $false) {
            $cmdParams = @{
                Priority          = 0
                RecipientDomainIs = ConvertTo-SafeArray -Field $AcceptedDomains.Name
            }

            if ($RuleState.AntiPhishPolicy -ne $PolicyName) {
                $cmdParams.Add('AntiPhishPolicy', $PolicyName)
            }

            if ($RuleState.Name -eq $RuleName) {
                try {
                    $cmdParams.Add('Identity', $RuleName)
                    New-ExoRequest -tenantid $Tenant -cmdlet 'Set-AntiPhishRule' -cmdParams $cmdParams -UseSystemMailbox $true
                    Write-LogMessage -API 'Standards' -tenant $Tenant -message "Updated Anti-phishing rule $RuleName." -sev Info
                } catch {
                    $EnableRule = $false
                    Write-LogMessage -API 'Standards' -tenant $Tenant -message "Failed to update Anti-phishing rule $RuleName." -sev Error -LogData $_
                }
            } else {
                try {
                    $cmdParams.Add('Name', $RuleName)
                    New-ExoRequest -tenantid $Tenant -cmdlet 'New-AntiPhishRule' -cmdParams $cmdParams -UseSystemMailbox $true
                    Write-LogMessage -API 'Standards' -tenant $Tenant -message "Created Anti-phishing rule $RuleName." -sev Info
                } catch {
                    Write-LogMessage -API 'Standards' -tenant $Tenant -message "Failed to create Anti-phishing rule $RuleName." -sev Error -LogData $_
                }
            }
        }

        if ($EnableRule) {
            try {
                $null = New-ExoRequest -tenantid $Tenant -cmdlet 'Enable-AntiPhishRule' -cmdParams @{ Identity = $RuleName } -UseSystemMailbox $true
                Write-LogMessage -API 'Standards' -tenant $Tenant -message "Enabled Anti-phishing rule $RuleName." -sev Info
            } catch {
                Write-LogMessage -API 'Standards' -tenant $Tenant -message "Failed to enable Anti-phishing rule $RuleName." -sev Error -LogData $_
            }
        }
    }

    if ($Settings.alert -eq $true) {

        if ($StateIsCorrect -eq $true) {
            Write-LogMessage -API 'Standards' -tenant $Tenant -message 'Anti-phishing policy is enabled' -sev Info
        } else {
            Write-StandardsAlert -message "Anti-phishing policy is not enabled" -object $CurrentState -tenant $Tenant -standardName 'AntiPhishPolicy' -standardId $Settings.standardId
            Write-LogMessage -API 'Standards' -tenant $Tenant -message 'Anti-phishing policy is not enabled' -sev Info
        }
    }

    if ($Settings.report -eq $true) {
        Set-CIPPStandardsCompareField -FieldName 'standards.AntiPhishPolicy' -CurrentValue $CurrentValue -ExpectedValue $ExpectedValue -TenantFilter $Tenant
    }

}
