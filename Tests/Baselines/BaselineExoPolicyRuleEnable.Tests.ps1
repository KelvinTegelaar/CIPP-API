# Set-*Rule cannot change a rule's state, so a disabled anti-spam or anti-phishing rule stayed off after every
# remediation. Only the two standards that grade the rule's state may enable it.

BeforeAll {
    $script:RepoRoot = Split-Path -Parent (Split-Path -Parent (Split-Path -Parent $PSCommandPath))
    $Baselines = Join-Path $script:RepoRoot 'Modules/CIPPBaselines/Public'

    function Get-CIPPBaselineCacheRows { [CmdletBinding()] param($TenantFilter, $Type, $CollectorType, $CollectorArgs, $Fields) }
    function Get-CIPPDbItem { [CmdletBinding()] param($TenantFilter, $Type, [switch]$CountsOnly) }
    function Get-CIPPTenantCapabilities { param($TenantFilter) }
    function New-ExoRequest { param($tenantid, $cmdlet, $cmdParams, $UseSystemMailbox) }
    function Write-LogMessage { param($API, $tenant, $message, $Sev, $LogData) }

    foreach ($Name in @('SpamFilter', 'AntiPhish', 'MalwareFilter', 'SafeAttachment', 'SafeLinks')) {
        . (Join-Path $Baselines "PrepareHooks/Get-CIPPBaseline${Name}PolicyState.ps1")
    }
    . (Join-Path $Baselines 'Executors/Invoke-CIPPBaselineExoPolicyRule.ps1')

    function Invoke-Remediation {
        param($Standard, $Variables = @{})
        $Definition = Get-Content -Raw -Path (Join-Path $script:RepoRoot "Config/BaselineStandards/Defender Standards/$Standard.json") | ConvertFrom-Json
        $Remediate = [PSCustomObject]@{
            policyCmdlet = $Definition.remediate.policyCmdlet
            ruleCmdlet   = $Definition.remediate.ruleCmdlet
            policyParams = [PSCustomObject]@{}
            ruleParams   = [PSCustomObject]@{ Priority = 0 }
        }
        $State = & $Definition.prepare -Item ([PSCustomObject]@{ Variables = [PSCustomObject]$Variables }) -TenantFilter 'contoso.com'
        Invoke-CIPPBaselineExoPolicyRule -Remediate $Remediate -TenantFilter 'contoso.com' -Current $State.Current
        $State
    }

    function New-RuleRow {
        param($Name, $LinkField, $Policy, $State)
        [PSCustomObject]@{ Name = $Name; Identity = $Name; $LinkField = $Policy; State = $State; Priority = 0; RecipientDomainIs = @('contoso.com') }
    }
}

Describe 'ExoPolicyRule enables a disabled rule the standard grades as enabled' {
    BeforeEach {
        $script:Cache = @{ ExoAcceptedDomains = @([PSCustomObject]@{ Name = 'contoso.com'; DomainName = 'contoso.com' }) }
        Mock Get-CIPPBaselineCacheRows { $script:Cache[$Type] }
        Mock Get-CIPPTenantCapabilities { [PSCustomObject]@{ EXCHANGE_S_ENTERPRISE = $true } }
        Mock Write-LogMessage {}
        $script:Calls = [System.Collections.Generic.List[object]]::new()
        Mock New-ExoRequest { $script:Calls.Add([PSCustomObject]@{ Cmdlet = $cmdlet; Params = $cmdParams }) }
    }

    Context 'anti-spam' {
        BeforeEach {
            $script:Cache['ExoHostedContentFilterPolicy'] = @(
                [PSCustomObject]@{ Name = 'Default'; IsDefault = $true }
                [PSCustomObject]@{ Name = 'Contoso Spam'; IsDefault = $false }
            )
        }

        It 'enables the rule after updating it when the cached rule is Disabled' {
            $script:Cache['ExoHostedContentFilterRule'] = @(New-RuleRow 'Contoso Spam' 'HostedContentFilterPolicy' 'Contoso Spam' 'Disabled')
            $State = Invoke-Remediation 'SpamFilterPolicy' @{ name = 'Contoso Spam' }

            $State.Expected.rule.state | Should -BeExactly 'Enabled'
            $State.Current.rule.state | Should -BeExactly 'Disabled'
            $script:Calls.Cmdlet | Should -BeExactly @('Set-HostedContentFilterPolicy', 'Set-HostedContentFilterRule', 'Enable-HostedContentFilterRule')
            $script:Calls[2].Params.Identity | Should -BeExactly 'Contoso Spam'
            $script:Calls[2].Params.Keys.Count | Should -Be 1
        }

        It 'sends no enable call when the cached rule is already Enabled' {
            $script:Cache['ExoHostedContentFilterRule'] = @(New-RuleRow 'Contoso Spam' 'HostedContentFilterPolicy' 'Contoso Spam' 'Enabled')
            $null = Invoke-Remediation 'SpamFilterPolicy' @{ name = 'Contoso Spam' }

            $script:Calls.Cmdlet | Should -BeExactly @('Set-HostedContentFilterPolicy', 'Set-HostedContentFilterRule')
        }

        It 'sends no rule call at all for the built-in Default policy, even with a disabled rule of the same name' {
            $script:Cache['ExoHostedContentFilterRule'] = @(New-RuleRow 'Default' 'HostedContentFilterPolicy' 'Default' 'Disabled')
            $State = Invoke-Remediation 'SpamFilterPolicy' @{ name = 'Default' }

            $State.Current.enableRule | Should -BeFalse
            $script:Calls.Cmdlet | Should -BeExactly @('Set-HostedContentFilterPolicy')
        }

        It 'creates a missing rule without an enable call' {
            $script:Cache['ExoHostedContentFilterRule'] = @()
            $null = Invoke-Remediation 'SpamFilterPolicy' @{ name = 'Contoso Spam' }

            $script:Calls.Cmdlet | Should -BeExactly @('Set-HostedContentFilterPolicy', 'New-HostedContentFilterRule')
        }

        It 'leaves a disabled rule of another policy alone' {
            $script:Cache['ExoHostedContentFilterRule'] = @(
                New-RuleRow 'Contoso Spam' 'HostedContentFilterPolicy' 'Contoso Spam' 'Enabled'
                New-RuleRow 'Other Spam' 'HostedContentFilterPolicy' 'Other Spam' 'Disabled'
            )
            $null = Invoke-Remediation 'SpamFilterPolicy' @{ name = 'Contoso Spam' }

            $script:Calls.Cmdlet | Should -Not -Contain 'Enable-HostedContentFilterRule'
        }
    }

    Context 'anti-phishing' {
        BeforeEach {
            $script:Cache['ExoAntiPhishPolicies'] = @([PSCustomObject]@{ Name = 'CIPP Default Anti-Phishing Policy' })
        }

        It 'enables the rule after updating it when the cached rule is Disabled' {
            $script:Cache['ExoAntiPhishRules'] = @(New-RuleRow 'CIPP Default Anti-Phishing Policy Rule' 'AntiPhishPolicy' 'CIPP Default Anti-Phishing Policy' 'Disabled')
            $State = Invoke-Remediation 'AntiPhishPolicy'

            $State.Expected.enabled | Should -BeTrue
            $State.Current.enabled | Should -BeFalse
            $script:Calls.Cmdlet | Should -BeExactly @('Set-AntiPhishPolicy', 'Set-AntiPhishRule', 'Enable-AntiPhishRule')
            $script:Calls[2].Params.Identity | Should -BeExactly 'CIPP Default Anti-Phishing Policy Rule'
            $script:Calls[2].Params.Keys.Count | Should -Be 1
        }

        It 'sends no enable call when the cached rule is already Enabled' {
            $script:Cache['ExoAntiPhishRules'] = @(New-RuleRow 'CIPP Default Anti-Phishing Policy Rule' 'AntiPhishPolicy' 'CIPP Default Anti-Phishing Policy' 'Enabled')
            $null = Invoke-Remediation 'AntiPhishPolicy'

            $script:Calls.Cmdlet | Should -BeExactly @('Set-AntiPhishPolicy', 'Set-AntiPhishRule')
        }

        It 'leaves a disabled rule of another policy alone' {
            $script:Cache['ExoAntiPhishPolicies'] = @(
                [PSCustomObject]@{ Name = 'CIPP Default Anti-Phishing Policy' }
                [PSCustomObject]@{ Name = 'Other Phish' }
            )
            $script:Cache['ExoAntiPhishRules'] = @(
                New-RuleRow 'CIPP Default Anti-Phishing Policy Rule' 'AntiPhishPolicy' 'CIPP Default Anti-Phishing Policy' 'Enabled'
                New-RuleRow 'Other Phish Rule' 'AntiPhishPolicy' 'Other Phish' 'Disabled'
            )
            $null = Invoke-Remediation 'AntiPhishPolicy'

            $script:Calls.Cmdlet | Should -Not -Contain 'Enable-AntiPhishRule'
        }
    }

    Context 'a failed enable' {
        It 'throws so the run is not logged as a success' {
            $script:Cache['ExoAntiPhishPolicies'] = @([PSCustomObject]@{ Name = 'CIPP Default Anti-Phishing Policy' })
            $script:Cache['ExoAntiPhishRules'] = @(New-RuleRow 'CIPP Default Anti-Phishing Policy Rule' 'AntiPhishPolicy' 'CIPP Default Anti-Phishing Policy' 'Disabled')
            Mock New-ExoRequest { if ($cmdlet -like 'Enable-*') { throw 'The operation could not be performed.' } }

            { Invoke-Remediation 'AntiPhishPolicy' } | Should -Throw 'The operation could not be performed.'
        }
    }

    Context 'standards that do not grade the rule state' {
        It '<Standard> writes only its policy and rule updates for a disabled rule' -ForEach @(
            @{ Standard = 'MalwareFilterPolicy'; PolicyType = 'ExoMalwareFilterPolicies'; RuleType = 'ExoMalwareFilterRules'; Policy = 'CIPP Default Malware Policy'; Rule = 'CIPP Default Malware Policy Rule'; Link = 'MalwareFilterPolicy' }
            @{ Standard = 'SafeAttachmentPolicy'; PolicyType = 'ExoSafeAttachmentPolicies'; RuleType = 'ExoSafeAttachmentRules'; Policy = 'CIPP Default Safe Attachment Policy'; Rule = 'CIPP Default Safe Attachment Policy Rule'; Link = 'SafeAttachmentPolicy' }
            @{ Standard = 'SafeLinksPolicy'; PolicyType = 'ExoSafeLinksPolicies'; RuleType = 'ExoSafeLinksRules'; Policy = 'CIPP Default SafeLinks Policy'; Rule = 'CIPP Default SafeLinks Policy_Rule'; Link = 'SafeLinksPolicy' }
        ) {
            $script:Cache[$PolicyType] = @([PSCustomObject]@{ Name = $Policy })
            $script:Cache[$RuleType] = @(New-RuleRow $Rule $Link $Policy 'Disabled')
            $Definition = Get-Content -Raw -Path (Join-Path $script:RepoRoot "Config/BaselineStandards/Defender Standards/$Standard.json") | ConvertFrom-Json

            $State = Invoke-Remediation $Standard

            $State.Current.PSObject.Properties.Name | Should -Not -Contain 'enableRule'
            $script:Calls.Cmdlet | Should -BeExactly @("Set-$($Definition.remediate.policyCmdlet)", "Set-$($Definition.remediate.ruleCmdlet)")
            $script:Calls[1].Params.Identity | Should -BeExactly $Rule
        }
    }

    Context 'grading' {
        It 'does not grade the enable flag on <Standard>' -ForEach @(
            @{ Standard = 'SpamFilterPolicy'; PolicyType = 'ExoHostedContentFilterPolicy'; RuleType = 'ExoHostedContentFilterRule'; Policy = 'Contoso Spam'; Rule = 'Contoso Spam'; Link = 'HostedContentFilterPolicy' }
            @{ Standard = 'AntiPhishPolicy'; PolicyType = 'ExoAntiPhishPolicies'; RuleType = 'ExoAntiPhishRules'; Policy = 'Contoso Phish'; Rule = 'Contoso Phish Rule'; Link = 'AntiPhishPolicy' }
        ) {
            $script:Cache[$PolicyType] = @([PSCustomObject]@{ Name = $Policy })
            $script:Cache[$RuleType] = @(New-RuleRow $Rule $Link $Policy 'Disabled')

            $State = Invoke-Remediation $Standard @{ name = $Policy }

            $State.Current.enableRule | Should -BeTrue
            $State.Expected.PSObject.Properties.Name | Should -Not -Contain 'enableRule'
        }
    }
}
