# The Exchange protection hooks must find a rule the Defender portal created (named after its policy)
# and grade the configured policy rather than a legacy CIPP default that sorts earlier in the cache.

BeforeAll {
    $script:RepoRoot = Split-Path -Parent (Split-Path -Parent (Split-Path -Parent $PSCommandPath))
    Add-Type -Path (Join-Path $script:RepoRoot 'Shared/CIPPSharp/bin/CIPPSharp.dll')
    $Baselines = Join-Path $script:RepoRoot 'Modules/CIPPBaselines/Public'
    $env:CIPPRootPath = $script:RepoRoot

    function Get-CIPPBaselineWorkItems { param($TenantFilter) }
    function Get-CippTable { param($tablename) @{} }
    function Get-CIPPAzDataTableEntity { param($Filter) }
    function Get-CIPPDbItem { param($TenantFilter, $Type, [switch]$CountsOnly) }
    function New-CIPPDbRequest { param($TenantFilter, $Type) }
    function Get-CIPPTextReplacement { param($TenantFilter, $Text) $Text }
    function Get-CIPPIntunePolicyGraphPath { param($UrlName) }
    function Get-CIPPBaselineCacheRows { param($TenantFilter, $Type, $CollectorType) }
    function Get-CIPPTenantCapabilities { param($TenantFilter) }

    . (Join-Path $script:RepoRoot 'Modules/CIPPCore/Public/Baselines/Get-CIPPBaselineDefinition.ps1')
    foreach ($Name in 'DetectIntuneDrift', 'SafeLinksPolicy', 'SafeAttachmentPolicy', 'MalwareFilterPolicy', 'AntiPhishPolicy') {
        . (Join-Path $Baselines "PrepareHooks/Get-CIPPBaseline${Name}State.ps1")
    }
    $script:Tenant = 'contoso.onmicrosoft.com'
}

Describe 'Exchange protection rule ownership' {
    BeforeEach {
        $script:Cache = @{ ExoAcceptedDomains = @([PSCustomObject]@{ Name = 'contoso.com' }) }
        Mock Get-CIPPBaselineCacheRows { $script:Cache[$Type] }
    }

    It '<Hook>: finds a portal rule named after its policy and grades the configured policy (legacy default: <Legacy>)' -ForEach @(
        @{ Hook = 'SafeLinks'; Policies = 'ExoSafeLinksPolicies'; Rules = 'ExoSafeLinksRules'; Link = 'SafeLinksPolicy'; Legacy = 'Default SafeLinks Policy' }
        @{ Hook = 'SafeAttachment'; Policies = 'ExoSafeAttachmentPolicies'; Rules = 'ExoSafeAttachmentRules'; Link = 'SafeAttachmentPolicy'; Legacy = 'Default Safe Attachment Policy' }
        @{ Hook = 'AntiPhish'; Policies = 'ExoAntiPhishPolicies'; Rules = 'ExoAntiPhishRules'; Link = 'AntiPhishPolicy'; Legacy = 'Default Anti-Phishing Policy' }
        @{ Hook = 'MalwareFilter'; Policies = 'ExoMalwareFilterPolicies'; Rules = 'ExoMalwareFilterRules'; Link = 'MalwareFilterPolicy'; Legacy = $null }
        @{ Hook = 'SafeLinks'; Policies = 'ExoSafeLinksPolicies'; Rules = 'ExoSafeLinksRules'; Link = 'SafeLinksPolicy'; Legacy = $null }
        @{ Hook = 'SafeAttachment'; Policies = 'ExoSafeAttachmentPolicies'; Rules = 'ExoSafeAttachmentRules'; Link = 'SafeAttachmentPolicy'; Legacy = $null }
        @{ Hook = 'AntiPhish'; Policies = 'ExoAntiPhishPolicies'; Rules = 'ExoAntiPhishRules'; Link = 'AntiPhishPolicy'; Legacy = $null }
    ) {
        $script:Cache[$Policies] = @(
            if ($Legacy) { [PSCustomObject]@{ Name = $Legacy } }
            [PSCustomObject]@{ Name = 'Protection Policy' }
        )
        $script:Cache[$Rules] = @([PSCustomObject]@{ Name = 'Protection Policy'; $Link = 'Protection Policy'; Priority = 0; RecipientDomainIs = @('contoso.com'); State = 'Enabled' })
        $Item = [PSCustomObject]@{ Variables = [PSCustomObject]@{ name = 'Protection Policy' } }

        $State = & "Get-CIPPBaseline${Hook}PolicyState" -Item $Item -TenantFilter $script:Tenant

        $State.Current.policyName | Should -Be 'Protection Policy'
        $State.Current.ruleExists | Should -BeTrue
        $State.Current.ruleName | Should -Be 'Protection Policy'
        $State.Current.rule.name | Should -Be $State.Expected.rule.name
        $State.Current.rule.policy | Should -Be $State.Expected.rule.policy
        $State.Current.rule.recipientDomainIs | Should -Be $State.Expected.rule.recipientDomainIs
    }

    It 'AntiPhish: grades <Expected> when the baseline names <Configured>' -ForEach @(
        @{ Configured = 'Protection Policy'; Expected = 'Protection Policy'; Exists = $false; Rule = 'Protection Policy Rule' }
        @{ Configured = 'CIPP Default Anti-Phishing Policy'; Expected = 'CIPP Default Anti-Phishing Policy'; Exists = $true; Rule = 'CIPP Default Anti-Phishing Rule' }
    ) {
        $script:Cache['ExoAntiPhishPolicies'] = @([PSCustomObject]@{ Name = 'CIPP Default Anti-Phishing Policy' })
        $script:Cache['ExoAntiPhishRules'] = @([PSCustomObject]@{ Name = 'CIPP Default Anti-Phishing Rule'; AntiPhishPolicy = 'CIPP Default Anti-Phishing Policy'; Priority = 0 })
        $State = Get-CIPPBaselineAntiPhishPolicyState -Item ([PSCustomObject]@{ Variables = [PSCustomObject]@{ name = $Configured } }) -TenantFilter $script:Tenant
        $State.Current.policyName | Should -Be $Expected
        $State.Current.policyExists | Should -Be $Exists
        $State.Current.ruleName | Should -Be $Rule
        $State.Current.ruleExists | Should -Be $Exists
    }

    It '<Hook>: grades <Expected> when the baseline names "<Configured>" and the tenant has <Existing>' -ForEach @(
        @{ Hook = 'SafeLinks'; Link = 'SafeLinksPolicy'; Existing = 'CIPP Default SafeLinks Policy'; ExistingRule = 'CIPP Default SafeLinks Rule'; Configured = 'Protection Policy'; Expected = 'Protection Policy'; Rule = 'Protection Policy_Rule' }
        @{ Hook = 'SafeLinks'; Link = 'SafeLinksPolicy'; Existing = 'CIPP Default SafeLinks Policy'; ExistingRule = 'CIPP Default SafeLinks Rule'; Configured = 'CIPP Default SafeLinks Policy'; Expected = 'CIPP Default SafeLinks Policy'; Rule = 'CIPP Default SafeLinks Rule' }
        @{ Hook = 'SafeLinks'; Link = 'SafeLinksPolicy'; Existing = 'CIPP Default SafeLinks Policy'; ExistingRule = 'CIPP Default SafeLinks Rule'; Configured = ''; Expected = 'CIPP Default SafeLinks Policy'; Rule = 'CIPP Default SafeLinks Rule' }
        @{ Hook = 'SafeLinks'; Link = 'SafeLinksPolicy'; Existing = 'Default SafeLinks Policy'; ExistingRule = 'CIPP Default SafeLinks Policy'; Configured = 'CIPP Default SafeLinks Policy'; Expected = 'Default SafeLinks Policy'; Rule = 'CIPP Default SafeLinks Policy' }
        @{ Hook = 'SafeAttachment'; Link = 'SafeAttachmentPolicy'; Existing = 'CIPP Default Safe Attachment Policy'; ExistingRule = 'CIPP Default Safe Attachment Rule'; Configured = 'Protection Policy'; Expected = 'Protection Policy'; Rule = 'Protection Policy Rule' }
        @{ Hook = 'SafeAttachment'; Link = 'SafeAttachmentPolicy'; Existing = 'CIPP Default Safe Attachment Policy'; ExistingRule = 'CIPP Default Safe Attachment Rule'; Configured = 'CIPP Default Safe Attachment Policy'; Expected = 'CIPP Default Safe Attachment Policy'; Rule = 'CIPP Default Safe Attachment Rule' }
        @{ Hook = 'SafeAttachment'; Link = 'SafeAttachmentPolicy'; Existing = 'CIPP Default Safe Attachment Policy'; ExistingRule = 'CIPP Default Safe Attachment Rule'; Configured = ''; Expected = 'CIPP Default Safe Attachment Policy'; Rule = 'CIPP Default Safe Attachment Rule' }
        @{ Hook = 'SafeAttachment'; Link = 'SafeAttachmentPolicy'; Existing = 'Default Safe Attachment Policy'; ExistingRule = 'CIPP Default Safe Attachment Policy'; Configured = 'CIPP Default Safe Attachment Policy'; Expected = 'Default Safe Attachment Policy'; Rule = 'CIPP Default Safe Attachment Policy' }
        @{ Hook = 'AntiPhish'; Link = 'AntiPhishPolicy'; Existing = 'CIPP Default Anti-Phishing Policy'; ExistingRule = 'CIPP Default Anti-Phishing Rule'; Configured = ''; Expected = 'CIPP Default Anti-Phishing Policy'; Rule = 'CIPP Default Anti-Phishing Rule' }
        @{ Hook = 'AntiPhish'; Link = 'AntiPhishPolicy'; Existing = 'Default Anti-Phishing Policy'; ExistingRule = 'CIPP Default Anti-Phishing Policy'; Configured = 'CIPP Default Anti-Phishing Policy'; Expected = 'Default Anti-Phishing Policy'; Rule = 'CIPP Default Anti-Phishing Policy' }
    ) {
        $script:Cache["Exo${Hook}Policies"] = @([PSCustomObject]@{ Name = $Existing })
        $script:Cache["Exo${Hook}Rules"] = @([PSCustomObject]@{ Name = $ExistingRule; $Link = $Existing; Priority = 0 })
        $State = & "Get-CIPPBaseline${Hook}PolicyState" -Item ([PSCustomObject]@{ Variables = [PSCustomObject]@{ name = $Configured } }) -TenantFilter $script:Tenant
        $State.Current.policyName | Should -Be $Expected
        $State.Current.policyExists | Should -Be ($Expected -eq $Existing)
        $State.Current.ruleName | Should -Be $Rule
        $State.Current.ruleExists | Should -Be ($Rule -eq $ExistingRule)
    }

    It 'MalwareFilter: resolves the rule for the adopted policy when the legacy-named rule links to <Link>' -ForEach @(
        @{ Link = 'Default Malware Policy'; Rule = 'CIPP Default Malware Policy'; Exists = $true }
        @{ Link = 'Other Policy'; Rule = 'Default Malware Policy Rule'; Exists = $false }
    ) {
        $script:Cache['ExoMalwareFilterPolicies'] = @(
            [PSCustomObject]@{ Name = 'Default Malware Policy' }
            [PSCustomObject]@{ Name = 'Other Policy' }
        )
        $script:Cache['ExoMalwareFilterRules'] = @([PSCustomObject]@{ Name = 'CIPP Default Malware Policy'; MalwareFilterPolicy = $Link; Priority = 0 })
        $State = Get-CIPPBaselineMalwareFilterPolicyState -Item ([PSCustomObject]@{ Variables = [PSCustomObject]@{ name = '' } }) -TenantFilter $script:Tenant
        $State.Current.policyName | Should -Be 'Default Malware Policy'
        $State.Current.ruleName | Should -Be $Rule
        $State.Current.ruleExists | Should -Be $Exists
    }

    It 'MalwareFilter: a custom name still ignores the legacy policy and its rule' {
        $script:Cache['ExoMalwareFilterPolicies'] = @([PSCustomObject]@{ Name = 'Default Malware Policy' })
        $script:Cache['ExoMalwareFilterRules'] = @([PSCustomObject]@{ Name = 'CIPP Default Malware Policy'; MalwareFilterPolicy = 'Other Policy'; Priority = 0 })
        $State = Get-CIPPBaselineMalwareFilterPolicyState -Item ([PSCustomObject]@{ Variables = [PSCustomObject]@{ name = 'Protection Policy' } }) -TenantFilter $script:Tenant
        $State.Current.policyName | Should -Be 'Protection Policy'
        $State.Current.ruleName | Should -Be 'Protection Policy Rule'
        $State.Current.ruleExists | Should -BeFalse
    }

    It '<Hook>: a custom policy takes no rule of another policy by name on creation or retry' -ForEach @(
        @{ Hook = 'AntiPhish'; Link = 'AntiPhishPolicy'; Generated = 'Protection Policy Rule' }
        @{ Hook = 'SafeLinks'; Link = 'SafeLinksPolicy'; Generated = 'Protection Policy_Rule' }
        @{ Hook = 'SafeAttachment'; Link = 'SafeAttachmentPolicy'; Generated = 'Protection Policy Rule' }
        @{ Hook = 'MalwareFilter'; Link = 'MalwareFilterPolicy'; Generated = 'Protection Policy Rule' }
    ) {
        $script:Cache["Exo${Hook}Policies"] = @([PSCustomObject]@{ Name = 'Other Policy' })
        $script:Cache["Exo${Hook}Rules"] = @([PSCustomObject]@{ Name = $Generated; $Link = 'Other Policy'; Priority = 1 })
        $State = & "Get-CIPPBaseline${Hook}PolicyState" -Item ([PSCustomObject]@{ Variables = [PSCustomObject]@{ name = 'Protection Policy' } }) -TenantFilter $script:Tenant
        $State.Current.policyExists | Should -BeFalse
        $State.Current.ruleName | Should -Be $Generated
        $State.Current.ruleExists | Should -BeFalse
        $State.Current.ruleLinkedPolicy | Should -BeNullOrEmpty

        $script:Cache["Exo${Hook}Policies"] = @(
            [PSCustomObject]@{ Name = 'Other Policy' }
            [PSCustomObject]@{ Name = 'Protection Policy' }
        )
        $State = & "Get-CIPPBaseline${Hook}PolicyState" -Item ([PSCustomObject]@{ Variables = [PSCustomObject]@{ name = 'Protection Policy' } }) -TenantFilter $script:Tenant
        $State.Current.policyExists | Should -BeTrue
        $State.Current.ruleName | Should -Be $Generated
        $State.Current.ruleExists | Should -BeFalse
        $State.Current.ruleLinkedPolicy | Should -BeNullOrEmpty
    }

    It '<Hook>: the default name still adopts a CIPP-named rule of another policy' -ForEach @(
        @{ Hook = 'AntiPhish'; Link = 'AntiPhishPolicy'; Generated = 'CIPP Default Anti-Phishing Policy Rule' }
        @{ Hook = 'SafeLinks'; Link = 'SafeLinksPolicy'; Generated = 'CIPP Default SafeLinks Policy_Rule' }
        @{ Hook = 'SafeAttachment'; Link = 'SafeAttachmentPolicy'; Generated = 'CIPP Default Safe Attachment Policy Rule' }
        @{ Hook = 'MalwareFilter'; Link = 'MalwareFilterPolicy'; Generated = 'CIPP Default Malware Policy Rule' }
    ) {
        $script:Cache["Exo${Hook}Policies"] = @([PSCustomObject]@{ Name = 'Other Policy' })
        $script:Cache["Exo${Hook}Rules"] = @([PSCustomObject]@{ Name = $Generated; $Link = 'Other Policy'; Priority = 1 })
        $State = & "Get-CIPPBaseline${Hook}PolicyState" -Item ([PSCustomObject]@{ Variables = [PSCustomObject]@{ name = '' } }) -TenantFilter $script:Tenant
        $State.Current.ruleName | Should -Be $Generated
        $State.Current.ruleExists | Should -BeTrue
        $State.Current.ruleLinkedPolicy | Should -Be 'Other Policy'
    }

    It 'keeps finding a CIPP-named rule when no rule links to the policy yet' {
        $script:Cache['ExoSafeLinksPolicies'] = @([PSCustomObject]@{ Name = 'Protection Policy' })
        $script:Cache['ExoSafeLinksRules'] = @([PSCustomObject]@{ Name = 'Protection Policy_Rule'; SafeLinksPolicy = 'Something Else' })
        $State = Get-CIPPBaselineSafeLinksPolicyState -Item ([PSCustomObject]@{ Variables = [PSCustomObject]@{ name = 'Protection Policy' } }) -TenantFilter $script:Tenant
        $State.Current.ruleName | Should -Be 'Protection Policy_Rule'
        $State.Current.ruleLinkedPolicy | Should -Be 'Something Else'
    }
}
