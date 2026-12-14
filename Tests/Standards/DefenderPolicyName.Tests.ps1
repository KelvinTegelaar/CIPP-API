BeforeAll {
    $RepoRoot = Split-Path -Parent (Split-Path -Parent (Split-Path -Parent $PSCommandPath))
    $Standards = Join-Path $RepoRoot 'Modules/CIPPStandards/Public/Standards'

    function Test-CIPPStandardLicense { [CmdletBinding()] param($StandardName, $TenantFilter, $Preset, $RequiredCapabilities) $true }
    function Get-CIPPTenantCapabilities { [CmdletBinding()] param($TenantFilter) [pscustomobject]@{ ATP_ENTERPRISE = $true } }
    function New-ExoRequest { [CmdletBinding()] param($cmdlet, $cmdParams, $Select, $Anchor, $useSystemMailbox, $tenantid) }
    function Write-LogMessage { [CmdletBinding()] param($API, $tenant, $message, $sev, $headers, $LogData) }
    function Write-StandardsAlert { [CmdletBinding()] param($message, $object, $tenant, $standardName, $standardId) }
    function Set-CIPPStandardsCompareField { [CmdletBinding()] param($FieldName, $FieldValue, $CurrentValue, $ExpectedValue, $TenantFilter) }
    function Get-NormalizedError { [CmdletBinding()] param($Message) $Message }
    function ConvertTo-SafeArray { [CmdletBinding()] param($Field) @($Field) }

    foreach ($Name in 'AntiPhishPolicy', 'SafeLinksPolicy', 'SafeAttachmentPolicy', 'MalwareFilterPolicy') {
        . (Join-Path $Standards "Invoke-CIPPStandard$Name.ps1")
    }
}

Describe 'Classic Defender policy standards: configured policy name' {
    BeforeEach {
        $script:Calls = [System.Collections.Generic.List[object]]::new()
        $script:Rules = $null
        Mock New-ExoRequest {
            $script:Calls.Add([pscustomobject]@{ cmdlet = $cmdlet; cmdParams = $cmdParams })
            switch -Regex ($cmdlet) {
                '^Get-AcceptedDomain$' { [pscustomobject]@{ Name = 'contoso.com' } }
                '^Get-.*Policy$' { [pscustomobject]@{ Name = $script:Existing } }
                '^Get-.*Rule$' {
                    if ($null -ne $script:Rules) {
                        $script:Rules
                    } else {
                        [pscustomobject]@{ Name = $script:ExistingRule; $script:Link = $script:Existing; Priority = 1; RecipientDomainIs = @('contoso.com') }
                    }
                }
            }
        }
    }

    It '<Kind>: writes <Expected> when the standard names "<Configured>"' -ForEach @(
        @{ Kind = 'AntiPhish'; Standard = 'AntiPhishPolicy'; Configured = 'Protection Policy'; Expected = 'Protection Policy'; Rule = 'Protection Policy Rule' }
        @{ Kind = 'AntiPhish'; Standard = 'AntiPhishPolicy'; Configured = 'CIPP Default Anti-Phishing Policy'; Expected = 'CIPP Default Anti-Phishing Policy'; Rule = 'CIPP Default Anti-Phishing Rule' }
        @{ Kind = 'AntiPhish'; Standard = 'AntiPhishPolicy'; Configured = ''; Expected = 'CIPP Default Anti-Phishing Policy'; Rule = 'CIPP Default Anti-Phishing Rule' }
        @{ Kind = 'SafeLinks'; Standard = 'SafeLinksPolicy'; Configured = 'Protection Policy'; Expected = 'Protection Policy'; Rule = 'Protection Policy_Rule' }
        @{ Kind = 'SafeLinks'; Standard = 'SafeLinksPolicy'; Configured = 'CIPP Default SafeLinks Policy'; Expected = 'CIPP Default SafeLinks Policy'; Rule = 'CIPP Default SafeLinks Rule' }
        @{ Kind = 'SafeLinks'; Standard = 'SafeLinksPolicy'; Configured = ''; Expected = 'CIPP Default SafeLinks Policy'; Rule = 'CIPP Default SafeLinks Rule' }
        @{ Kind = 'SafeAttachment'; Standard = 'SafeAttachmentPolicy'; Configured = 'Protection Policy'; Expected = 'Protection Policy'; Rule = 'Protection Policy Rule' }
        @{ Kind = 'SafeAttachment'; Standard = 'SafeAttachmentPolicy'; Configured = 'CIPP Default Safe Attachment Policy'; Expected = 'CIPP Default Safe Attachment Policy'; Rule = 'CIPP Default Safe Attachment Rule' }
        @{ Kind = 'SafeAttachment'; Standard = 'SafeAttachmentPolicy'; Configured = ''; Expected = 'CIPP Default Safe Attachment Policy'; Rule = 'CIPP Default Safe Attachment Rule' }
    ) {
        $Defaults = @{
            AntiPhish      = 'CIPP Default Anti-Phishing Policy', 'CIPP Default Anti-Phishing Rule'
            SafeLinks      = 'CIPP Default SafeLinks Policy', 'CIPP Default SafeLinks Rule'
            SafeAttachment = 'CIPP Default Safe Attachment Policy', 'CIPP Default Safe Attachment Rule'
        }
        $script:Existing, $script:ExistingRule = $Defaults[$Kind]
        $script:Link = "${Kind}Policy"
        $Settings = [pscustomobject]@{ remediate = $true; name = $Configured; SafeAttachmentAction = 'Block'; QuarantineTag = 'AdminOnlyAccessPolicy' }

        & "Invoke-CIPPStandard$Standard" -Tenant 'contoso.onmicrosoft.com' -Settings $Settings

        $Verb = if ($Expected -eq $script:Existing) { 'Set' } else { 'New' }
        $PolicyWrite = @($script:Calls.Where({ $_.cmdlet -like "*-${Kind}Policy" -and $_.cmdlet -notlike 'Get-*' }))
        $PolicyWrite.cmdlet | Should -Be "$Verb-${Kind}Policy"
        $PolicyWrite.cmdParams[$(if ($Verb -eq 'Set') { 'Identity' } else { 'Name' })] | Should -Be $Expected
        $RuleWrite = @($script:Calls.Where({ $_.cmdlet -like "*-${Kind}Rule" -and $_.cmdlet -notlike 'Get-*' }))
        $RuleWrite.cmdlet | Should -Be "$Verb-${Kind}Rule"
        $RuleWrite.cmdParams[$(if ($Verb -eq 'Set') { 'Identity' } else { 'Name' })] | Should -Be $Rule
    }

    It 'MalwareFilter: updates the rule linked to the adopted legacy policy when another policy holds a legacy-named rule' {
        $script:Existing = 'Default Malware Policy'
        $script:Rules = @(
            [pscustomobject]@{ Name = 'CIPP Default Malware Rule'; MalwareFilterPolicy = 'Other Policy'; Priority = 0; RecipientDomainIs = @('contoso.com') }
            [pscustomobject]@{ Name = 'CIPP Default Malware Policy'; MalwareFilterPolicy = 'Default Malware Policy'; Priority = 1; RecipientDomainIs = @('contoso.com') }
        )

        Invoke-CIPPStandardMalwareFilterPolicy -Tenant 'contoso.onmicrosoft.com' -Settings ([pscustomobject]@{ remediate = $true; FileTypeAction = 'Reject'; QuarantineTag = 'AdminOnlyAccessPolicy' })

        $RuleWrites = $script:Calls.Where({ $_.cmdlet -in 'New-MalwareFilterRule', 'Set-MalwareFilterRule' })
        $RuleWrites.Count | Should -Be 1
        $RuleWrites.cmdlet | Should -Be 'Set-MalwareFilterRule'
        $RuleWrites.cmdParams.Identity | Should -Be 'CIPP Default Malware Policy'
        $RuleWrites.cmdParams.MalwareFilterPolicy | Should -BeNullOrEmpty
    }

    It 'MalwareFilter: creates a rule for the adopted policy when the legacy-named rule belongs to another policy' {
        $script:Existing = 'Default Malware Policy'
        $script:Rules = @([pscustomobject]@{ Name = 'CIPP Default Malware Policy'; MalwareFilterPolicy = 'Other Policy'; Priority = 0; RecipientDomainIs = @('contoso.com') })

        Invoke-CIPPStandardMalwareFilterPolicy -Tenant 'contoso.onmicrosoft.com' -Settings ([pscustomobject]@{ remediate = $true; FileTypeAction = 'Reject'; QuarantineTag = 'AdminOnlyAccessPolicy' })

        $RuleWrites = $script:Calls.Where({ $_.cmdlet -in 'New-MalwareFilterRule', 'Set-MalwareFilterRule' })
        $RuleWrites.Count | Should -Be 1
        $RuleWrites.cmdlet | Should -Be 'New-MalwareFilterRule'
        $RuleWrites.cmdParams.Name | Should -Be 'Default Malware Policy Rule'
        $RuleWrites.cmdParams.MalwareFilterPolicy | Should -Be 'Default Malware Policy'
    }

    It 'MalwareFilter: on a tenant with the legacy policy, a <Label> name writes <Expected> and rule <Rule>' -ForEach @(
        @{ Label = 'default'; Configured = 'CIPP Default Malware Policy'; Expected = 'Default Malware Policy'; Rule = 'CIPP Default Malware Policy'; Verb = 'Set' }
        @{ Label = 'blank'; Configured = ''; Expected = 'Default Malware Policy'; Rule = 'CIPP Default Malware Policy'; Verb = 'Set' }
        @{ Label = 'custom'; Configured = 'Protection Policy'; Expected = 'Protection Policy'; Rule = 'Protection Policy Rule'; Verb = 'New' }
    ) {
        $script:Existing = 'Default Malware Policy'
        $script:ExistingRule = 'CIPP Default Malware Policy'
        $script:Link = 'MalwareFilterPolicy'

        Invoke-CIPPStandardMalwareFilterPolicy -Tenant 'contoso.onmicrosoft.com' -Settings ([pscustomobject]@{ remediate = $true; name = $Configured; FileTypeAction = 'Reject'; QuarantineTag = 'AdminOnlyAccessPolicy' })

        $Key = if ($Verb -eq 'Set') { 'Identity' } else { 'Name' }
        $PolicyWrite = @($script:Calls.Where({ $_.cmdlet -like '*-MalwareFilterPolicy' -and $_.cmdlet -notlike 'Get-*' }))
        $PolicyWrite.cmdlet | Should -Be "$Verb-MalwareFilterPolicy"
        $PolicyWrite.cmdParams[$Key] | Should -Be $Expected
        $RuleWrite = @($script:Calls.Where({ $_.cmdlet -like '*-MalwareFilterRule' -and $_.cmdlet -notlike 'Get-*' }))
        $RuleWrite.cmdlet | Should -Be "$Verb-MalwareFilterRule"
        $RuleWrite.cmdParams[$Key] | Should -Be $Rule
    }
}
