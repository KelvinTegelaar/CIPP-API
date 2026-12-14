# Backlog batch 6: the deferred oddballs. Tests pin the decisions that fail silently - the
# CSS append-never-overwrite rule, the dynamic display-name pattern computation and its
# merge-preserving write, the add-in role containment grade, the storage SP upsert, and the
# Office-by-type detection with the async deploy queue.

BeforeAll {
    $script:RepoRoot = Split-Path -Parent (Split-Path -Parent (Split-Path -Parent $PSCommandPath))
    $Baselines = Join-Path $script:RepoRoot 'Modules/CIPPBaselines/Public'

    function New-CIPPDbRequest { param($TenantFilter, $Type, $Fields) }
    function Write-LogMessage { param($API, $tenant, $message, $Sev, $LogData) }
    function Get-CIPPDbItem { param($TenantFilter, $Type, [switch]$CountsOnly) }
    function New-GraphGetRequest { param($uri, $tenantid, $AsApp) }
    function New-GraphPostRequest { param($uri, $tenantid, $type, $body, $AsApp, $ContentType, $AddedHeaders) }
    function New-ExoRequest { param($tenantid, $cmdlet, $cmdParams, $useSystemMailbox) }
    function Get-Tenants { param($TenantFilter) }
    function Get-CippTable { param($tablename) @{} }
    function Get-CIPPAzDataTableEntity { param($Filter) }
    function Get-CippException { param($Exception) [PSCustomObject]@{ NormalizedError = "$Exception"; RawError = '{}' } }
    function ConvertFrom-CippAppConfig { param([Parameter(ValueFromPipeline = $true)]$InputObject) process { $InputObject | ConvertFrom-Json } }
    function New-CIPPIntuneAppDeployment { param($AppConfig, $TenantFilter, $APIName) }
    function Get-CIPPTextReplacement { param($TenantFilter, $Text) $Text }
    function Get-NormalizedError { param($Message) "$Message" }

    . (Join-Path $script:RepoRoot 'Modules/CIPPCore/Public/Get-CIPPIntuneCompareExclusions.ps1')
    . (Join-Path $script:RepoRoot 'Modules/CIPPCore/Public/Get-CIPPAppPackageSettingsHash.ps1')
    . (Join-Path $script:RepoRoot 'Modules/CIPPCore/Public/Compare-CIPPIntuneObject.ps1')
    . (Join-Path $Baselines 'Helpers/Get-CIPPBaselineCommand.ps1')
    . (Join-Path $Baselines 'Helpers/Get-CIPPBaselineCacheRows.ps1')
    . (Join-Path $Baselines 'Helpers/Test-CIPPBaselineCacheCollected.ps1')
    foreach ($Name in @('PhishProtection', 'ColleagueImpersonationAlert', 'DisableOutlookAddins',
            'RestrictThirdPartyStorageServices', 'IntuneAppTemplateDeploy', 'MFAPushApps')) {
        . (Join-Path $Baselines "PrepareHooks/Get-CIPPBaseline${Name}State.ps1")
        . (Join-Path $Baselines "Executors/Invoke-CIPPBaseline${Name}.ps1")
    }

    $script:Tenant = 'contoso.onmicrosoft.com'
    function ConvertTo-Cached { param([Parameter(ValueFromPipeline = $true)]$InputObject) process { $InputObject | ConvertTo-Json -Depth 25 | ConvertFrom-Json } }
    function Get-Verdict {
        param($Expected, $Current)
        $Projected = [PSCustomObject]@{}
        foreach ($Key in $Expected.PSObject.Properties.Name) { $Projected | Add-Member -NotePropertyName $Key -NotePropertyValue $Current.$Key }
        @(Compare-CIPPIntuneObject -ReferenceObject $Expected -DifferenceObject $Projected | Where-Object { $_ })
    }
    Mock Get-CIPPDbItem { [PSCustomObject]@{ RowKey = 'X-Count'; DataCount = 1 } }
}

Describe 'Get-CIPPBaselinePhishProtectionState' {
    BeforeEach {
        Mock Get-Tenants { [PSCustomObject]@{ customerId = 'cust-1' } }
        Mock Get-CIPPAzDataTableEntity { [PSCustomObject]@{ Value = 'cipp.example.com' } }
    }

    It 'grades compliant only when the CSS carries THIS instance''s canary URL' {
        Mock New-GraphGetRequest { ".ext-sign-in-box {`n    background-image: url(https://clone.cipp.app/api/PublicPhishingCheck?Tenantid=$script:Tenant&URL=https://cipp.example.com);`n}`n" }
        $Prepared = Get-CIPPBaselinePhishProtectionState -Item ([PSCustomObject]@{ Variables = [PSCustomObject]@{} }) -TenantFilter $script:Tenant
        $Prepared.Current.phishingCSSEnabled | Should -BeTrue
        Mock New-GraphGetRequest { '.other-css { color: red; }' }
        (Get-CIPPBaselinePhishProtectionState -Item ([PSCustomObject]@{ Variables = [PSCustomObject]@{} }) -TenantFilter $script:Tenant).Current.phishingCSSEnabled | Should -BeFalse
    }

    It 'APPENDS the canary to the existing custom CSS - operator customizations survive' {
        Mock New-GraphPostRequest { }
        $Current = [PSCustomObject]@{ currentBody = '.operator-css { color: blue; }'; expectedCss = '.canary {}'; customerId = 'cust-1' }
        Invoke-CIPPBaselinePhishProtection -Remediate ([PSCustomObject]@{}) -TenantFilter $script:Tenant -Current $Current
        Should -Invoke New-GraphPostRequest -Times 1 -Exactly -ParameterFilter {
            $type -eq 'PUT' -and $body -like '*.operator-css*' -and $body -like '*.canary*'
        }
    }

    It 'strips the malformed empty-URL canary variant before rewriting' {
        Mock New-GraphPostRequest { }
        $Malformed = ".ext-sign-in-box { background-image: url(https://clone.cipp.app/api/PublicPhishingCheck?Tenantid=$script:Tenant&URL=); }"
        $Current = [PSCustomObject]@{ currentBody = $Malformed; expectedCss = '.canary {}'; customerId = 'cust-1' }
        Invoke-CIPPBaselinePhishProtection -Remediate ([PSCustomObject]@{}) -TenantFilter $script:Tenant -Current $Current
        Should -Invoke New-GraphPostRequest -Times 1 -Exactly -ParameterFilter { $type -eq 'PUT' -and $body -notlike '*URL=)*' }
    }
}

Describe 'Get-CIPPBaselineColleagueImpersonationAlertState' {
    BeforeAll {
        $script:CachedMailboxes = @(
            @{ displayName = 'Alice Adams'; recipientTypeDetails = 'UserMailbox'; AccountDisabled = $false }
            @{ displayName = 'Frank Field'; recipientTypeDetails = 'UserMailbox'; AccountDisabled = $false }
            @{ displayName = 'Bob Burns (Leaver)'; recipientTypeDetails = 'UserMailbox'; AccountDisabled = $false }
            @{ displayName = 'Carl Closed'; recipientTypeDetails = 'UserMailbox'; AccountDisabled = $true }
            @{ displayName = 'Dana Device'; recipientTypeDetails = 'RoomMailbox'; AccountDisabled = $false }
        )
        $script:CachedDomains = @(@{ DomainName = 'contoso.com' }, @{ DomainName = 'contoso.onmicrosoft.com' })
        $script:MockCaches = {
            param($ExtraRules)
            $script:CachedRules = @($ExtraRules)
            Mock New-CIPPDbRequest {
                switch ($Type) {
                    'Mailboxes' { @($script:CachedMailboxes | ConvertTo-Cached) }
                    'ExoAcceptedDomains' { @($script:CachedDomains | ConvertTo-Cached) }
                    'ExoTransportRules' { @($script:CachedRules | ConvertTo-Cached) }
                }
            }
        }
    }

    It 'computes patterns from ENABLED user/shared mailboxes only - disabled, excluded, and room mailboxes drop out' {
        & $script:MockCaches @()
        $Item = [PSCustomObject]@{ Variables = [PSCustomObject]@{ disclaimerHtml = '<b>Warn</b>'; excludedMailboxes = @('(Leaver)') } }
        $Prepared = Get-CIPPBaselineColleagueImpersonationAlertState -Item $Item -TenantFilter $script:Tenant
        $AE = @($Prepared.Current.ruleStates | Where-Object { $_.Range -eq 'A-E' })[0]
        @($AE.Names) | Should -Be @([regex]::Escape('Alice Adams'))
        # The onmicrosoft domain never lands on the exemption list.
        @($Prepared.Current.autoExemptDomains) | Should -Be @('contoso.com')
    }

    It 'the separator adds the short name as a second pattern' {
        $script:CachedMailboxes = @(@{ displayName = 'Alice Adams | Contoso'; recipientTypeDetails = 'UserMailbox'; AccountDisabled = $false })
        & $script:MockCaches @()
        $Item = [PSCustomObject]@{ Variables = [PSCustomObject]@{ disclaimerHtml = '<b>W</b>'; displayNameSeparator = '|' } }
        $Prepared = Get-CIPPBaselineColleagueImpersonationAlertState -Item $Item -TenantFilter $script:Tenant
        $AE = @($Prepared.Current.ruleStates | Where-Object { $_.Range -eq 'A-E' })[0]
        @($AE.Names) | Should -Contain ([regex]::Escape('Alice Adams | Contoso'))
        @($AE.Names) | Should -Contain ([regex]::Escape('Alice Adams'))
        $script:CachedMailboxes = @(@{ displayName = 'Alice Adams'; recipientTypeDetails = 'UserMailbox'; AccountDisabled = $false })
    }

    It 'an empty letter group carries its placeholder pattern and a matching rule grades compliant' {
        $Rules = @(foreach ($Range in @('A-E', 'F-J', 'K-O', 'P-T', 'U-Z')) {
                $Patterns = if ($Range -eq 'A-E') { @([regex]::Escape('Alice Adams')) } else { @([regex]::Escape("($Range)")) }
                @{ Name = "($Range) Colleague Impersonation Alert"; HeaderMatchesPatterns = $Patterns; ExceptIfFromAddressContainsWords = @(); ExceptIfSenderDomainIs = @('contoso.com'); ApplyHtmlDisclaimerText = '<b>W</b>' }
            })
        & $script:MockCaches $Rules
        $Item = [PSCustomObject]@{ Variables = [PSCustomObject]@{ disclaimerHtml = '<b>W</b>' } }
        $Prepared = Get-CIPPBaselineColleagueImpersonationAlertState -Item $Item -TenantFilter $script:Tenant
        (Get-Verdict -Expected $Prepared.Expected -Current $Prepared.Current).Count | Should -Be 0
    }

    It 'a missing rule grades that rule as drift, not the whole set' {
        & $script:MockCaches @()
        $Item = [PSCustomObject]@{ Variables = [PSCustomObject]@{ disclaimerHtml = '<b>W</b>' } }
        $Prepared = Get-CIPPBaselineColleagueImpersonationAlertState -Item $Item -TenantFilter $script:Tenant
        (Get-Verdict -Expected $Prepared.Expected -Current $Prepared.Current).Count | Should -Be 5
    }

    It 'the write MERGES existing rule exemptions with the configured ones, deduped case-insensitively' {
        Mock New-ExoRequest { }
        $Current = [PSCustomObject]@{
            ruleStates              = @([PSCustomObject]@{ RuleName = '(A-E) Colleague Impersonation Alert'; Range = 'A-E'; Names = @('Alice'); RuleExists = $true
                    ExistingExemptSender = @('vip@partner.com', 'SOC@contoso.com'); ExistingExemptDomain = @('legacy.com'); ExistingDisclaimer = '<b>Old</b>' })
            autoExemptDomains       = @('contoso.com', 'LEGACY.com')
            additionalExemptSenders = @('soc@contoso.com')
        }
        Invoke-CIPPBaselineColleagueImpersonationAlert -Remediate ([PSCustomObject]@{ disclaimerHtml = '<b>New</b>' }) -TenantFilter $script:Tenant -Current $Current
        Should -Invoke New-ExoRequest -Times 1 -Exactly -ParameterFilter {
            $cmdlet -eq 'Set-TransportRule' -and
            @($cmdParams.ExceptIfFromAddressContainsWords).Count -eq 2 -and
            $cmdParams.ExceptIfFromAddressContainsWords -contains 'vip@partner.com' -and
            @($cmdParams.ExceptIfSenderDomainIs).Count -eq 2 -and
            $cmdParams.ApplyHtmlDisclaimerText -eq '<b>New</b>'
        }
    }

    It 'OMITS the domain exemption parameter when the list is empty - Exchange rejects an empty one' {
        # onmicrosoft-only tenants have no exemptable accepted domains; passing an empty
        # ExceptIfSenderDomainIs failed every rule write on them.
        Mock New-ExoRequest { }
        $Current = [PSCustomObject]@{
            ruleStates              = @([PSCustomObject]@{ RuleName = '(A-E) Colleague Impersonation Alert'; Range = 'A-E'; Names = @('Alice'); RuleExists = $false
                    ExistingExemptSender = @(); ExistingExemptDomain = @(); ExistingDisclaimer = '' })
            autoExemptDomains       = @(); additionalExemptSenders = @()
        }
        Invoke-CIPPBaselineColleagueImpersonationAlert -Remediate ([PSCustomObject]@{ disclaimerHtml = '<b>W</b>' }) -TenantFilter $script:Tenant -Current $Current
        Should -Invoke New-ExoRequest -Times 1 -Exactly -ParameterFilter {
            $cmdlet -eq 'New-TransportRule' -and -not $cmdParams.ContainsKey('ExceptIfSenderDomainIs')
        }
    }

    It 'refuses to write an empty banner: no configured HTML and no fallback throws' {
        Mock New-ExoRequest { }
        $Current = [PSCustomObject]@{
            ruleStates              = @([PSCustomObject]@{ RuleName = '(A-E) Colleague Impersonation Alert'; Range = 'A-E'; Names = @('Alice'); RuleExists = $false
                    ExistingExemptSender = @(); ExistingExemptDomain = @(); ExistingDisclaimer = '' })
            autoExemptDomains       = @(); additionalExemptSenders = @()
        }
        { Invoke-CIPPBaselineColleagueImpersonationAlert -Remediate ([PSCustomObject]@{}) -TenantFilter $script:Tenant -Current $Current } | Should -Throw
        Should -Invoke New-ExoRequest -Times 0 -Exactly
    }
}

Describe 'Get-CIPPBaselineDisableOutlookAddinsState' {
    It 'any remaining app-install role grades not-disabled' {
        Mock New-ExoRequest { @([PSCustomObject]@{ IsDefault = $true; Identity = 'Default Role Assignment Policy'; AssignedRoles = @('MyBaseOptions', 'My Marketplace Apps') }) }
        $Prepared = Get-CIPPBaselineDisableOutlookAddinsState -Item ([PSCustomObject]@{ Variables = [PSCustomObject]@{} }) -TenantFilter $script:Tenant
        $Prepared.Current.disabledOutlookAddins | Should -BeFalse
        @($Prepared.Current.rolesToRemove) | Should -Be @('My Marketplace Apps')
    }

    It 'removes each role''s assignments by GUID and throws only when EVERY role fails' {
        Mock New-ExoRequest {
            if ($cmdlet -eq 'Get-ManagementRoleAssignment') { @([PSCustomObject]@{ Guid = 'guid-1' }) }
            elseif ($cmdlet -eq 'Remove-ManagementRoleAssignment' -and $cmdParams.Identity -eq 'guid-1') { }
        }
        $Current = [PSCustomObject]@{ policyIdentity = 'Default Role Assignment Policy'; rolesToRemove = @('My Custom Apps', 'My Marketplace Apps') }
        Invoke-CIPPBaselineDisableOutlookAddins -Remediate ([PSCustomObject]@{}) -TenantFilter $script:Tenant -Current $Current
        Should -Invoke New-ExoRequest -Times 2 -Exactly -ParameterFilter { $cmdlet -eq 'Remove-ManagementRoleAssignment' }
        Mock New-ExoRequest { throw 'denied' }
        { Invoke-CIPPBaselineDisableOutlookAddins -Remediate ([PSCustomObject]@{}) -TenantFilter $script:Tenant -Current $Current } | Should -Throw
    }
}

Describe 'Get-CIPPBaselineRestrictThirdPartyStorageServicesState' {
    It 'a MISSING service principal grades unrestricted - the platform default is enabled' {
        Mock New-CIPPDbRequest { @(@{ appId = 'other'; accountEnabled = $true } | ConvertTo-Cached) }
        (Get-CIPPBaselineRestrictThirdPartyStorageServicesState -Item ([PSCustomObject]@{ Variables = [PSCustomObject]@{} }) -TenantFilter $script:Tenant).Current.thirdPartyStorageRestricted | Should -BeFalse
    }

    It 'a disabled service principal grades restricted' {
        Mock New-CIPPDbRequest { @(@{ appId = 'c1f33bc0-bdb4-4248-ba9b-096807ddb43e'; accountEnabled = $false } | ConvertTo-Cached) }
        (Get-CIPPBaselineRestrictThirdPartyStorageServicesState -Item ([PSCustomObject]@{ Variables = [PSCustomObject]@{} }) -TenantFilter $script:Tenant).Current.thirdPartyStorageRestricted | Should -BeTrue
    }

    It 'the write is the appId-addressed upsert carrying Prefer: create-if-missing' {
        Mock New-GraphPostRequest { }
        Invoke-CIPPBaselineRestrictThirdPartyStorageServices -Remediate ([PSCustomObject]@{}) -TenantFilter $script:Tenant -Current $null
        Should -Invoke New-GraphPostRequest -Times 1 -Exactly -ParameterFilter {
            $type -eq 'PATCH' -and $uri -like "*servicePrincipals(appId='c1f33bc0*" -and
            $AddedHeaders.Prefer -eq 'create-if-missing' -and ($body | ConvertFrom-Json).accountEnabled -eq $false
        }
    }
}

Describe 'Get-CIPPBaselineMFAPushAppsState' {
    BeforeAll {
        $script:ClientId = '981f26a1-7f43-403b-a875-f8b09b8cd720'
        $script:ConnectorId = '1f5530b3-261a-47a9-b357-ded261e17918'
    }

    It 'missing service principals grade enabled - the platform default' {
        Mock New-CIPPDbRequest { @(@{ appId = 'other'; accountEnabled = $false } | ConvertTo-Cached) }
        $Prepared = Get-CIPPBaselineMFAPushAppsState -Item ([PSCustomObject]@{ Variables = [PSCustomObject]@{ Enabled = $true } }) -TenantFilter $script:Tenant
        Get-Verdict -Expected $Prepared.Expected -Current $Prepared.Current | Should -BeNullOrEmpty
    }

    It 'grades each app on its own accountEnabled against the configured state' {
        Mock New-CIPPDbRequest { @(@{ appId = $script:ClientId; accountEnabled = $false }, @{ appId = $script:ConnectorId; accountEnabled = $true } | ConvertTo-Cached) }
        $Prepared = Get-CIPPBaselineMFAPushAppsState -Item ([PSCustomObject]@{ Variables = [PSCustomObject]@{ Enabled = $true } }) -TenantFilter $script:Tenant
        $Prepared.Current.mfaClientEnabled | Should -BeFalse
        $Prepared.Current.mfaConnectorEnabled | Should -BeTrue
        $Prepared.Expected.mfaClientEnabled | Should -BeTrue
        $Disable = Get-CIPPBaselineMFAPushAppsState -Item ([PSCustomObject]@{ Variables = [PSCustomObject]@{ Enabled = $false } }) -TenantFilter $script:Tenant
        $Disable.Expected.mfaConnectorEnabled | Should -BeFalse
    }

    It 'writes the configured state to both apps through the appId upsert' -TestCases @(@{ Enabled = 'True'; Wire = $true }, @{ Enabled = $false; Wire = $false }) {
        param($Enabled, $Wire)
        Mock New-GraphPostRequest { }
        Invoke-CIPPBaselineMFAPushApps -Remediate ([PSCustomObject]@{ enabled = $Enabled }) -TenantFilter $script:Tenant -Current $null
        foreach ($AppId in @($script:ClientId, $script:ConnectorId)) {
            Should -Invoke New-GraphPostRequest -Times 1 -Exactly -ParameterFilter {
                $type -eq 'PATCH' -and $uri -like "*servicePrincipals(appId='$AppId')" -and
                $AddedHeaders.Prefer -eq 'create-if-missing' -and ($body | ConvertFrom-Json).accountEnabled -eq $Wire
            }
        }
    }
}

Describe 'Get-CIPPBaselineDlpCompliancePolicyTemplateState' {
    BeforeAll {
        function Compare-CIPPDlpCompliancePolicy { param($TenantFilter, $Template) }
        function Set-CIPPDlpCompliancePolicy { param($TenantFilter, $Template, $APIName) }
        function ConvertTo-CIPPODataFilterValue { param($Value, $Type) "$Value" }
        . (Join-Path $script:RepoRoot 'Modules/CIPPCore/Public/ConvertFrom-CIPPDlpTemplateEntity.ps1')
        . (Join-Path $script:RepoRoot 'Modules/CIPPCore/Public/Get-CIPPDlpTemplateRequirement.ps1')
        . (Join-Path $script:RepoRoot 'Modules/CIPPBaselines/Public/PrepareHooks/Get-CIPPBaselineDlpCompliancePolicyTemplateState.ps1')
        . (Join-Path $script:RepoRoot 'Modules/CIPPBaselines/Public/Executors/Invoke-CIPPBaselineDlpCompliancePolicyTemplate.ps1')
        $script:DlpItem = [PSCustomObject]@{ Variables = [PSCustomObject]@{ dlpCompliancePolicyTemplate = [PSCustomObject]@{ value = 'dlp-guid-1' } } }
    }
    BeforeEach {
        Mock Get-CIPPAzDataTableEntity { [PSCustomObject]@{ JSON = '{"Name":"Finance DLP","RuleParams":[{"Name":"Rule1"}]}' } }
    }

    It 'InSync grades compliant with an empty non-compliant list' {
        Mock Compare-CIPPDlpCompliancePolicy { [PSCustomObject]@{ Name = 'Finance DLP'; State = 'InSync'; Differences = @() } }
        $Prepared = Get-CIPPBaselineDlpCompliancePolicyTemplateState -Item $script:DlpItem -TenantFilter $script:Tenant
        (Get-Verdict -Expected $Prepared.Expected -Current $Prepared.Current).Count | Should -Be 0
    }

    It 'passes a failed policy read to the baseline runner as an error reason' {
        Mock Compare-CIPPDlpCompliancePolicy { throw 'Could not list DLP policies' }
        $Prepared = Get-CIPPBaselineDlpCompliancePolicyTemplateState -Item $script:DlpItem -TenantFilter $script:Tenant
        $Prepared.Current | Should -BeNullOrEmpty
        $Prepared.NoDataReason | Should -BeLike '*Finance DLP*Could not list DLP policies*'
    }

    It 'Drift grades non-compliant with the compact Scope/Field projection and carries the template' {
        Mock Compare-CIPPDlpCompliancePolicy { [PSCustomObject]@{ Name = 'Finance DLP'; State = 'Drift'; Differences = @(
                    [PSCustomObject]@{ Scope = 'Policy'; Field = 'Mode'; Expected = 'Enable'; Current = 'TestWithoutNotifications' }
                ); Remediable = $true } }
        $Prepared = Get-CIPPBaselineDlpCompliancePolicyTemplateState -Item $script:DlpItem -TenantFilter $script:Tenant
        (Get-Verdict -Expected $Prepared.Expected -Current $Prepared.Current).Count | Should -BeGreaterThan 0
        @($Prepared.Current.nonCompliantDlpPolicies)[0].Fields | Should -Be @('Policy/Mode')
        @($Prepared.Current.remediableTemplates).Count | Should -Be 1
    }

    It 'PendingDeletion is non-compliant but NOT remediable - the deploy would just fail' {
        Mock Compare-CIPPDlpCompliancePolicy { [PSCustomObject]@{ Name = 'Finance DLP'; State = 'PendingDeletion'; Differences = @() } }
        $Prepared = Get-CIPPBaselineDlpCompliancePolicyTemplateState -Item $script:DlpItem -TenantFilter $script:Tenant
        (Get-Verdict -Expected $Prepared.Expected -Current $Prepared.Current).Count | Should -BeGreaterThan 0
        @($Prepared.Current.remediableTemplates).Count | Should -Be 0
        Mock Set-CIPPDlpCompliancePolicy { 'should never run' }
        { Invoke-CIPPBaselineDlpCompliancePolicyTemplate -Remediate ([PSCustomObject]@{}) -TenantFilter $script:Tenant -Current $Prepared.Current } | Should -Throw '*cannot fix*PendingDeletion*'
        Should -Invoke Set-CIPPDlpCompliancePolicy -Times 0 -Exactly
    }

    It 'drift the deploy would not change is not remediable, and the executor fails with the reason after writing nothing' {
        Mock Compare-CIPPDlpCompliancePolicy { [PSCustomObject]@{ Name = 'Finance DLP'; State = 'Drift'; Differences = @(
                    [PSCustomObject]@{ Scope = "Rule 'Finance Rule'"; Field = 'NotifyUser'; Expected = $null; Current = @('LastModifier') }
                ); Remediable = $false } }
        $Prepared = Get-CIPPBaselineDlpCompliancePolicyTemplateState -Item $script:DlpItem -TenantFilter $script:Tenant
        (Get-Verdict -Expected $Prepared.Expected -Current $Prepared.Current).Count | Should -BeGreaterThan 0
        @($Prepared.Current.remediableTemplates).Count | Should -Be 0
        Mock Set-CIPPDlpCompliancePolicy { 'should never run' }
        { Invoke-CIPPBaselineDlpCompliancePolicyTemplate -Remediate ([PSCustomObject]@{}) -TenantFilter $script:Tenant -Current $Prepared.Current } | Should -Throw "*nothing was written*Rule 'Finance Rule'/NotifyUser*"
        Should -Invoke Set-CIPPDlpCompliancePolicy -Times 0 -Exactly
    }

    It 'a rule added by hand under a complete template is non-compliant but NOT remediable, and the row fails with the rule named' {
        Mock Compare-CIPPDlpCompliancePolicy { [PSCustomObject]@{ Name = 'Finance DLP'; State = 'Drift'; Differences = @(
                    [PSCustomObject]@{ Scope = "Rule 'Added by hand'"; Field = '(entire rule)'; Expected = 'absent'; Current = 'present' }
                ); Remediable = $false } }
        $Prepared = Get-CIPPBaselineDlpCompliancePolicyTemplateState -Item $script:DlpItem -TenantFilter $script:Tenant
        (Get-Verdict -Expected $Prepared.Expected -Current $Prepared.Current).Count | Should -BeGreaterThan 0
        @($Prepared.Current.remediableTemplates).Count | Should -Be 0
        Mock Set-CIPPDlpCompliancePolicy { 'should never run' }
        { Invoke-CIPPBaselineDlpCompliancePolicyTemplate -Remediate ([PSCustomObject]@{}) -TenantFilter $script:Tenant -Current $Prepared.Current } | Should -Throw "*Rule 'Added by hand'/(entire rule)*"
        Should -Invoke Set-CIPPDlpCompliancePolicy -Times 0 -Exactly
    }

    It 'the executor throws on the helper''s failure strings and succeeds otherwise' {
        Mock Set-CIPPDlpCompliancePolicy { 'Could not deploy Finance DLP: bad rule' }
        $Current = [PSCustomObject]@{ remediableTemplates = @([PSCustomObject]@{ Name = 'Finance DLP' }) }
        { Invoke-CIPPBaselineDlpCompliancePolicyTemplate -Remediate ([PSCustomObject]@{}) -TenantFilter $script:Tenant -Current $Current } | Should -Throw
        Mock Set-CIPPDlpCompliancePolicy { 'Deployed policy Finance DLP with 1 rule(s)' }
        { Invoke-CIPPBaselineDlpCompliancePolicyTemplate -Remediate ([PSCustomObject]@{}) -TenantFilter $script:Tenant -Current $Current } | Should -Not -Throw
    }
}

Describe 'Get-CIPPBaselineIntuneAppTemplateDeployState' {
    BeforeAll {
        $script:AppTemplate = @{ JSON = (@{ Displayname = 'Baseline Apps'; Apps = @(
                    @{ appType = 'StoreApp'; appName = '7zip'; config = @{ ApplicationName = '7-Zip'; AssignTo = 'AllDevices' } }
                    @{ appType = 'officeApp'; appName = 'M365 Apps'; config = @{ ApplicationName = 'Office' } }
                ) } | ConvertTo-Json -Depth 10) }
    }

    It 'Office is tracked by @odata.type - Graph renames it, the template name never matches' {
        Mock Get-CIPPAzDataTableEntity { [PSCustomObject]@{ JSON = $script:AppTemplate.JSON } }
        Mock New-CIPPDbRequest { @(
                (@{ displayName = '7-Zip'; '@odata.type' = '#microsoft.graph.win32LobApp' } | ConvertTo-Cached)
                (@{ displayName = 'Microsoft 365 Apps for Windows 10 and later'; '@odata.type' = '#microsoft.graph.officeSuiteApp' } | ConvertTo-Cached)
            ) }
        $Item = [PSCustomObject]@{ Variables = [PSCustomObject]@{ templateIds = @([PSCustomObject]@{ value = 't-1' }) } }
        $Prepared = Get-CIPPBaselineIntuneAppTemplateDeployState -Item $Item -TenantFilter $script:Tenant
        (Get-Verdict -Expected $Prepared.Expected -Current $Prepared.Current).Count | Should -Be 0
    }

    It 'a missing app grades drift and carries its full deploy config for the executor' {
        Mock Get-CIPPAzDataTableEntity { [PSCustomObject]@{ JSON = $script:AppTemplate.JSON } }
        Mock New-CIPPDbRequest { @((@{ displayName = 'Microsoft 365 Apps for Windows 10 and later'; '@odata.type' = '#microsoft.graph.officeSuiteApp' } | ConvertTo-Cached)) }
        $Item = [PSCustomObject]@{ Variables = [PSCustomObject]@{ templateIds = @('t-1') } }
        $Prepared = Get-CIPPBaselineIntuneAppTemplateDeployState -Item $Item -TenantFilter $script:Tenant
        @($Prepared.Current.missingApps) | Should -Be @('7-Zip')
        @($Prepared.Current.missingAppObjects)[0].AppType | Should -Be 'StoreApp'
    }

    It 'a deleted template is a configuration problem, never Compliant' {
        Mock Get-CIPPAzDataTableEntity { $null }
        Mock New-CIPPDbRequest { @((@{ displayName = '7-Zip'; '@odata.type' = '#microsoft.graph.win32LobApp' } | ConvertTo-Cached)) }
        $Item = [PSCustomObject]@{ Variables = [PSCustomObject]@{ templateIds = 't-gone' } }
        $Prepared = Get-CIPPBaselineIntuneAppTemplateDeployState -Item $Item -TenantFilter $script:Tenant
        $Prepared.Current | Should -BeNullOrEmpty
        $Prepared.ConfigError | Should -BeTrue
    }

    It 'a NAMELESS template app is skipped with a warning instead of an unnameable missing-app row' {
        Mock Get-CIPPAzDataTableEntity { [PSCustomObject]@{ JSON = (@{ Displayname = 'Broken'; Apps = @(
                        @{ appType = 'chocolateyApp'; appName = ''; config = @{ AssignTo = 'AllDevices' } }
                        @{ appType = 'StoreApp'; appName = '7zip'; config = @{ ApplicationName = '7-Zip' } }
                    ) } | ConvertTo-Json -Depth 10) } }
        Mock New-CIPPDbRequest { @((@{ displayName = 'nothing'; '@odata.type' = '#microsoft.graph.win32LobApp' } | ConvertTo-Cached)) }
        Mock Write-LogMessage { }
        $Item = [PSCustomObject]@{ Variables = [PSCustomObject]@{ templateIds = @('t-broken') } }
        $Prepared = Get-CIPPBaselineIntuneAppTemplateDeployState -Item $Item -TenantFilter $script:Tenant
        @($Prepared.Current.missingApps) | Should -Be @('7-Zip')
        Should -Invoke Write-LogMessage -Times 1 -Exactly -ParameterFilter { $message -like '*no name*' }
    }

    It 'an uploaded package on an older version is outdated drift, carried to the executor' {
        Mock Get-CIPPAzDataTableEntity { [PSCustomObject]@{ JSON = (@{ Displayname = 'Agents'; Apps = @(
                        @{ appType = 'win32PackageApp'; appName = 'Contoso Agent'; config = @{ applicationName = 'Contoso Agent'; packageId = 'new-package' } }
                    ) } | ConvertTo-Json -Depth 10) } }
        Mock New-CIPPDbRequest { @((@{ displayName = 'Contoso Agent'; '@odata.type' = '#microsoft.graph.win32LobApp'; notes = 'Package: old-package' } | ConvertTo-Cached)) }
        $Item = [PSCustomObject]@{ Variables = [PSCustomObject]@{ templateIds = @('t-agents') } }
        $Prepared = Get-CIPPBaselineIntuneAppTemplateDeployState -Item $Item -TenantFilter $script:Tenant
        @($Prepared.Current.outdatedApps) | Should -Be @('Contoso Agent')
        @($Prepared.Current.missingApps).Count | Should -Be 0
        @($Prepared.Current.missingAppObjects)[0].AppType | Should -Be 'win32PackageApp'
        (Get-Verdict -Expected $Prepared.Expected -Current $Prepared.Current).Count | Should -BeGreaterThan 0
    }

    It 'an uploaded package already on the template version and settings has no drift' {
        $script:Config = @{ applicationName = 'Contoso Agent'; packageId = 'new-package'; installCommandLine = 'setup.exe /S' }
        $script:Notes = "Package: new-package [cfg:$(Get-CIPPAppPackageSettingsHash -Config ([PSCustomObject]$script:Config))]"
        Mock Get-CIPPAzDataTableEntity { [PSCustomObject]@{ JSON = (@{ Displayname = 'Agents'; Apps = @(
                        @{ appType = 'win32PackageApp'; appName = 'Contoso Agent'; config = $script:Config }
                    ) } | ConvertTo-Json -Depth 10) } }
        Mock New-CIPPDbRequest { @((@{ displayName = 'Contoso Agent'; '@odata.type' = '#microsoft.graph.win32LobApp'; notes = $script:Notes } | ConvertTo-Cached)) }
        $Item = [PSCustomObject]@{ Variables = [PSCustomObject]@{ templateIds = @('t-agents') } }
        $Prepared = Get-CIPPBaselineIntuneAppTemplateDeployState -Item $Item -TenantFilter $script:Tenant
        (Get-Verdict -Expected $Prepared.Expected -Current $Prepared.Current).Count | Should -Be 0
    }

    It 'an uploaded package on the template version with different settings is outdated drift' {
        $script:Notes = "Package: new-package [cfg:$(Get-CIPPAppPackageSettingsHash -Config ([PSCustomObject]@{ installCommandLine = 'setup.exe /S' }))]"
        Mock Get-CIPPAzDataTableEntity { [PSCustomObject]@{ JSON = (@{ Displayname = 'Agents'; Apps = @(
                        @{ appType = 'win32PackageApp'; appName = 'Contoso Agent'; config = @{ applicationName = 'Contoso Agent'; packageId = 'new-package'; installCommandLine = 'setup.exe /S /norestart' } }
                    ) } | ConvertTo-Json -Depth 10) } }
        Mock New-CIPPDbRequest { @((@{ displayName = 'Contoso Agent'; '@odata.type' = '#microsoft.graph.win32LobApp'; notes = $script:Notes } | ConvertTo-Cached)) }
        $Item = [PSCustomObject]@{ Variables = [PSCustomObject]@{ templateIds = @('t-agents') } }
        $Prepared = Get-CIPPBaselineIntuneAppTemplateDeployState -Item $Item -TenantFilter $script:Tenant
        @($Prepared.Current.outdatedApps) | Should -Be @('Contoso Agent')
        @($Prepared.Current.missingAppObjects)[0].AppType | Should -Be 'win32PackageApp'
    }

    It 'the executor queues uploaded packages as Win32PackageApp' {
        Mock New-CIPPIntuneAppDeployment { }
        $Current = [PSCustomObject]@{ missingAppObjects = @(
                [PSCustomObject]@{ TemplateId = 't-agents'; TemplateName = 'Agents'; AppName = 'Contoso Agent'; AppType = 'win32PackageApp'; Config = [PSCustomObject]@{ AssignTo = 'AllDevices'; packageId = 'new-package' } }
                [PSCustomObject]@{ TemplateId = 't-agents'; TemplateName = 'Agents'; AppName = 'Dialog'; AppType = 'macOSPackageApp'; Config = [PSCustomObject]@{ AssignTo = 'AllDevices'; packageId = 'mac-package' } }
            ) }
        Invoke-CIPPBaselineIntuneAppTemplateDeploy -Remediate ([PSCustomObject]@{}) -TenantFilter $script:Tenant -Current $Current
        Should -Invoke New-CIPPIntuneAppDeployment -Times 1 -Exactly -ParameterFilter { $AppConfig.type -eq 'Win32PackageApp' -and $AppConfig.packageId -eq 'new-package' }
        Should -Invoke New-CIPPIntuneAppDeployment -Times 1 -Exactly -ParameterFilter { $AppConfig.type -eq 'MacOSPackageApp' -and $AppConfig.packageId -eq 'mac-package' }
    }

    It 'the executor maps template types to queue types and continues past per-app failures' {
        Mock New-CIPPIntuneAppDeployment { if ($AppConfig.Applicationname -eq 'BadApp') { throw 'upload refused' } }
        $Current = [PSCustomObject]@{ missingAppObjects = @(
                [PSCustomObject]@{ TemplateId = 't-1'; TemplateName = 'T'; AppName = 'BadApp'; AppType = 'chocolateyApp'; Config = [PSCustomObject]@{ AssignTo = 'AllDevices' } }
                [PSCustomObject]@{ TemplateId = 't-1'; TemplateName = 'T'; AppName = '7-Zip'; AppType = 'StoreApp'; Config = [PSCustomObject]@{ AssignTo = 'customGroup'; CustomGroup = 'Pilot Group' } }
            ) }
        Invoke-CIPPBaselineIntuneAppTemplateDeploy -Remediate ([PSCustomObject]@{}) -TenantFilter $script:Tenant -Current $Current
        Should -Invoke New-CIPPIntuneAppDeployment -Times 2 -Exactly
        Should -Invoke New-CIPPIntuneAppDeployment -Times 1 -Exactly -ParameterFilter {
            $AppConfig.type -eq 'WinGet' -and $AppConfig.assignTo -eq 'Pilot Group'
        }
    }
}
