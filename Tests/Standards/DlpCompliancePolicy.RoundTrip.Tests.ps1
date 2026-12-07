BeforeAll {
    $RepoRoot = Split-Path -Parent (Split-Path -Parent (Split-Path -Parent $PSCommandPath))
    Add-Type -Path (Join-Path $RepoRoot 'Shared/CIPPSharp/bin/CIPPSharp.dll') -ErrorAction Stop
    class HttpResponseContext {
        [int]$StatusCode
        [object]$Body
        [object]$ContentType
    }
    function New-ExoRequest {
        [CmdletBinding()]
        param($tenantid, $cmdlet, $cmdParams, [switch]$Compliance, $useSystemMailbox)
    }
    function Write-LogMessage { param($headers, $API, $tenant, $message, $Sev, $LogData) }
    function Get-CippException { param($Exception) [pscustomobject]@{ NormalizedError = "$Exception" } }
    function Get-NormalizedError { param($Message) $Message }
    function Get-CippTable { param($tablename) @{} }
    function Add-CIPPAzDataTableEntity { param([switch]$Force, $Entity) $script:LastEntity = $Entity }
    function Get-CIPPAzDataTableEntity { param($Filter) }
    function Set-CIPPStandardsCompareField { param($FieldName, $CurrentValue, $ExpectedValue, $TenantFilter) }
    function Write-StandardsAlert { param($message, $object, $tenant, $standardName, $standardId) }

    $Core = Join-Path $RepoRoot 'Modules/CIPPCore/Public'
    foreach ($File in @(@(Get-ChildItem -Path $Core -Filter '*Dlp*.ps1').FullName; @('Format-CIPPCompliancePolicyParams.ps1', 'ConvertTo-CIPPComplianceSetParams.ps1', 'ConvertTo-CIPPSensitiveInformationType.ps1', 'Get-CippErrorStatusCode.ps1') -replace '^', "$Core/")) {
        . $File
    }
    $Capture = Join-Path $RepoRoot 'Modules/CIPPHTTP/Public/Entrypoints/HTTP Functions/Security/Compliance-DLP/Invoke-AddDlpCompliancePolicyTemplate.ps1'
    . ([ScriptBlock]::Create("using namespace System.Net`n" + (Get-Content -LiteralPath $Capture -Raw)))
    $List = Join-Path $RepoRoot 'Modules/CIPPHTTP/Public/Entrypoints/HTTP Functions/Security/Compliance-DLP/Invoke-ListDlpCompliancePolicy.ps1'
    . ([ScriptBlock]::Create("using namespace System.Net`n" + (Get-Content -LiteralPath $List -Raw)))
    . (Join-Path $RepoRoot 'Modules/CIPPStandards/Public/Standards/Invoke-CIPPStandardDlpCompliancePolicyTemplate.ps1')

    $script:GroupJson = '{"PrimarySmtpAddress":"finance@contoso.com","Id":"6d1a","ExternalDirectoryObjectId":"6d1a","DisplayName":"Finance","RecipientType":3}'
    $script:SiteUrl = 'https://contoso.sharepoint.com/sites/Finance'
    $script:SiteBindings = '{"DlpBindings":{"Inclusions":[{"Name":"https://contoso.sharepoint.com/sites/Finance","DisplayName":"Finance","Workload":2},{"Name":"finance@contoso.com","DisplayName":"Finance","Workload":1}],"Exclusions":[]}}'
    $script:SitLive = @(, @(
            [pscustomobject]@{ _key = 'id'; _value = '50842eb7-edc8-4019-85dd-5a5c1f2bb085' },
            [pscustomobject]@{ _key = 'name'; _value = 'Credit Card Number' },
            [pscustomobject]@{ _key = 'mincount'; _value = '1' },
            [pscustomobject]@{ _key = 'maxcount'; _value = '-1' },
            [pscustomobject]@{ _key = 'confidencelevel'; _value = 'High' },
            [pscustomobject]@{ _key = 'minconfidence'; _value = '85' },
            [pscustomobject]@{ _key = 'maxconfidence'; _value = '100' },
            [pscustomobject]@{ _key = 'classifiertype'; _value = 'Content' }))

    $script:LabelId = '9b1c6d1e-0000-4000-8000-000000000001'
    $script:LabelLive = @(, @(
            [pscustomobject]@{ _key = 'groups'; _value = @(, @(
                        [pscustomobject]@{ _key = 'name'; _value = 'Default' },
                        [pscustomobject]@{ _key = 'operator'; _value = 'Or' },
                        [pscustomobject]@{ _key = 'labels'; _value = @(, @(
                                    [pscustomobject]@{ _key = 'name'; _value = $script:LabelId },
                                    [pscustomobject]@{ _key = 'type'; _value = 'Sensitivity' },
                                    [pscustomobject]@{ _key = 'id'; _value = $script:LabelId })) })) },
            [pscustomobject]@{ _key = 'operator'; _value = 'And' }))

    function New-LiveRule {
        param([hashtable]$Settings = @{})
        $Rule = [ordered]@{
            Name = 'Finance Rule'; ParentPolicyName = 'Finance DLP'; IsAdvancedRule = $false; AdvancedRule = '{"Version":"1.0"}'
            ContentContainsSensitiveInformation = $script:SitLive; BlockAccess = $true; BlockAccessScope = 'All'; Disabled = $false
            ReportSeverityLevel = 'Low'; EnforcePortalAccess = $true; NotifyEmailExchangeIncludeAttachment = $true; StopPolicyProcessing = $false
            RemoveRMSTemplate = $false; Quarantine = $false; ContentIsShared = $false; DocumentIsUnsupported = $false; HasSenderOverride = $false
        }
        foreach ($Key in $Settings.Keys) { $Rule[$Key] = $Settings[$Key] }
        [pscustomobject]$Rule
    }
    function New-LivePolicy {
        param([hashtable]$Settings = @{})
        $Policy = [ordered]@{ Name = 'Finance DLP'; Mode = 'TestWithoutNotifications'; ExchangeLocation = @('All'); ExchangeSenderMemberOf = @($script:GroupJson); ExtendedProperties = '{"DlpBindings":{"Inclusions":[],"Exclusions":[]}}' }
        foreach ($Key in $Settings.Keys) { $Policy[$Key] = $Settings[$Key] }
        [pscustomobject]$Policy
    }
    function New-HandTemplate {
        [pscustomobject]@{
            Name = 'Finance DLP'; Mode = 'TestWithoutNotifications'; ExchangeLocation = 'All'; ExchangeSenderMemberOf = @('finance@contoso.com')
            RuleParams = @([pscustomobject]@{ Name = 'Finance Rule'; ContentContainsSensitiveInformation = @([pscustomobject]@{ Name = 'Credit Card Number'; minCount = '1' }); BlockAccess = $true })
        }
    }
    function Invoke-Capture {
        param($Body)
        $script:LastEntity = $null
        Invoke-AddDlpCompliancePolicyTemplate -Request ([pscustomobject]@{ Params = @{ CIPPEndpoint = 'AddDlpCompliancePolicyTemplate' }; Headers = @{}; Body = $Body }) -TriggerMetadata $null
    }
    function Get-SentRule {
        param([string]$Cmdlet = 'Set-DlpComplianceRule')
        $script:Sent.Where({ $_.Cmdlet -eq $Cmdlet })[0].Params
    }
    function Set-LiveTenant {
        param($Policy, $Rules)
        $script:LivePolicy = $Policy
        $script:LiveRules = @($Rules)
        $script:Sent = [System.Collections.Generic.List[object]]::new()
        Mock New-ExoRequest { $script:Sent.Add([pscustomobject]@{ Cmdlet = $cmdlet; Params = $cmdParams }) }
        Mock New-ExoRequest { @($script:LivePolicy) } -ParameterFilter { $cmdlet -eq 'Get-DlpCompliancePolicy' }
        Mock New-ExoRequest { @($script:LiveRules) } -ParameterFilter { $cmdlet -eq 'Get-DlpComplianceRule' }
    }
}

Describe 'DLP template capture' {
    It 'does not list a policy without its rules when the compliance URL lookup fails' {
        $ErrorActionPreference = 'Continue'
        Set-LiveTenant -Policy (New-LivePolicy) -Rules @()
        Mock New-ExoRequest { Write-Error 'Failed to get the Compliance URL' } -ParameterFilter { $cmdlet -eq 'Get-DlpComplianceRule' }
        $Response = Invoke-ListDlpCompliancePolicy -Request ([pscustomobject]@{ Query = @{ tenantFilter = 'contoso.com' } }) -TriggerMetadata $null
        $Response.StatusCode | Should -Be 500
    }

    It 'keeps encryption, user override, exceptions, the email conditions and the defaulted settings a rule needs to be put back' {
        Set-LiveTenant -Policy (New-LivePolicy) -Rules @(New-LiveRule @{
                EncryptRMSTemplate = 'Encrypt'; NotifyUser = @('LastModifier'); NotifyAllowOverride = 'FalsePositive, WithJustification'
                SubjectContainsWords = @('quarterly'); ExceptIfSenderDomainIs = @('contoso.com'); StopPolicyProcessing = $true
            })
        $Listed = Invoke-ListDlpCompliancePolicy -Request ([pscustomobject]@{ Query = @{ tenantFilter = 'contoso.com' } }) -TriggerMetadata $null
        $Listed.StatusCode | Should -Be 200
        (Invoke-Capture -Body $Listed.Body[0]).StatusCode | Should -Be 200
        $Saved = $script:LastEntity.JSON | ConvertFrom-Json
        $Rule = @($Saved.RuleParams)[0]
        $Rule.EncryptRMSTemplate | Should -Be 'Encrypt'
        @($Rule.NotifyAllowOverride) | Should -Be @('FalsePositive', 'WithJustification')
        @($Rule.SubjectContainsWords) | Should -Be @('quarterly')
        @($Rule.ExceptIfSenderDomainIs) | Should -Be @('contoso.com')
        $Rule.Disabled | Should -BeFalse
        $Rule.PSObject.Properties.Name | Should -Contain 'Disabled'
        $Rule.BlockAccessScope | Should -Be 'All'
        $Rule.ReportSeverityLevel | Should -Be 'Low'
        $Rule.PSObject.Properties.Name | Should -Not -Contain 'StopPolicyProcessing'
        $Rule.PSObject.Properties.Name | Should -Not -Contain 'ContentIsShared'
        $Saved.PSObject.Properties.Name | Should -Not -Contain 'CompleteSnapshot'
    }

    It 'captures the rules of a request body that arrives as nested hashtables' {
        $Body = @{
            Name            = 'Finance DLP'; Mode = 'TestWithoutNotifications'; ExchangeLocation = @(@{ Name = 'All' })
            AssociatedRules = @(@{
                    Name = 'Finance Rule'; BlockAccess = $true; Disabled = $false; SubjectContainsWords = @('secret'); IsAdvancedRule = $false
                    ContentContainsSensitiveInformation = @(, @(@{ _key = 'name'; _value = 'Credit Card Number' }, @{ _key = 'mincount'; _value = '1' }))
                })
        }
        (Invoke-Capture -Body $Body).StatusCode | Should -Be 200
        $Rule = @(($script:LastEntity.JSON | ConvertFrom-Json).RuleParams)[0]
        $Rule.Name | Should -Be 'Finance Rule'
        $Rule.BlockAccess | Should -BeTrue
        @($Rule.SubjectContainsWords) | Should -Be @('secret')
        @($Rule.ContentContainsSensitiveInformation)[0].name | Should -Be 'Credit Card Number'
    }

    It 'normalises the rules of a template saved through the API and keeps a deep advanced rule whole' {
        $Node = [ordered]@{ Value = 'leaf' }
        foreach ($Level in 1..15) { $Node = [ordered]@{ SubConditions = @($Node); Operator = 'And' } }
        $Advanced = [ordered]@{ Version = '1.0'; Condition = $Node }
        $Command = ConvertTo-Json -Depth 40 -Compress -InputObject ([ordered]@{
                Name       = 'Finance DLP'
                RuleParams = @(
                    [ordered]@{ Name = 'Finance Rule'; BlockAccess = $true; ReportSeverityLevel = 'Low'; IncidentReportContent = 'Severity, RulesMatched'; StopPolicyProcessing = $true; Policy = 'Other' },
                    [ordered]@{ Name = 'Advanced Rule'; AdvancedRule = $Advanced }
                )
            })
        (Invoke-Capture -Body @{ PowerShellCommand = $Command }).StatusCode | Should -Be 200
        $Saved = $script:LastEntity.JSON | ConvertFrom-Json
        $Saved.PSObject.Properties.Name | Should -Not -Contain 'CompleteSnapshot'
        $Rule = @($Saved.RuleParams)[0]
        @($Rule.IncidentReportContent) | Should -Be @('Severity', 'RulesMatched')
        $Rule.ReportSeverityLevel | Should -Be 'Low'
        $Rule.PSObject.Properties.Name | Should -Not -Contain 'StopPolicyProcessing'
        $Rule.PSObject.Properties.Name | Should -Not -Contain 'Policy'
        $Stored = @($Saved.RuleParams)[1].AdvancedRule
        $Stored | Should -BeOfType [string]
        $Stored | Should -BeLike '*"Value":"leaf"*'
    }

    It 'stores the sender group by SMTP address and a SharePoint site by URL' {
        Set-LiveTenant -Policy (New-LivePolicy @{ ExchangeLocation = @(); SharePointLocation = @('Finance'); ExtendedProperties = $script:SiteBindings }) -Rules @()
        $Listed = Invoke-ListDlpCompliancePolicy -Request ([pscustomobject]@{ Query = @{ tenantFilter = 'contoso.com' } }) -TriggerMetadata $null
        $Listed.StatusCode | Should -Be 200
        (Invoke-Capture -Body $Listed.Body[0]).StatusCode | Should -Be 200
        $Saved = $script:LastEntity.JSON | ConvertFrom-Json
        @($Saved.ExchangeSenderMemberOf) | Should -Be @('finance@contoso.com')
        @($Saved.SharePointLocation) | Should -Be @($script:SiteUrl)
        $Saved.PSObject.Properties.Name | Should -Not -Contain 'ExchangeLocation'
    }

    It 'stores a security group that is not mail-enabled by its directory object id and grades it Compliant' {
        $NoMail = '{"PrimarySmtpAddress":"","Id":"57112a8d","ExchangeObjectId":"57112a8d","ExternalDirectoryObjectId":"57112a8d","DisplayName":"Finance (no mail)","RecipientType":6}'
        Set-LiveTenant -Policy (New-LivePolicy @{ ExchangeSenderMemberOf = @($NoMail) }) -Rules @(New-LiveRule)
        $Listed = Invoke-ListDlpCompliancePolicy -Request ([pscustomobject]@{ Query = @{ tenantFilter = 'contoso.com' } }) -TriggerMetadata $null
        (Invoke-Capture -Body $Listed.Body[0]).StatusCode | Should -Be 200
        $Saved = $script:LastEntity.JSON | ConvertFrom-Json
        @($Saved.ExchangeSenderMemberOf) | Should -Be @('57112a8d')
        (Compare-CIPPDlpCompliancePolicy -TenantFilter 'contoso.com' -Template $Saved).State | Should -Be 'InSync'
    }

    It 'answers 400 for a policy that is pending deletion' {
        (Invoke-Capture -Body @{ PowerShellCommand = '{"Name":"Finance DLP","Mode":"PendingDeletion"}' }).StatusCode | Should -Be 400
        $script:LastEntity | Should -BeNullOrEmpty
    }

    It 'converts the sensitivity labels in a rule condition from the form Microsoft reads back' {
        $Body = @{
            Name            = 'Finance DLP'; ExchangeLocation = @('All')
            AssociatedRules = @(@{ Name = 'Finance Rule'; IsAdvancedRule = $false; ContentContainsSensitiveInformation = $script:LabelLive })
        }
        (Invoke-Capture -Body $Body).StatusCode | Should -Be 200
        $Condition = @(@(($script:LastEntity.JSON | ConvertFrom-Json).RuleParams)[0].ContentContainsSensitiveInformation)[0]
        $Group = @($Condition.groups)[0]
        $Group.name | Should -Be 'Default'
        @($Group.labels)[0].name | Should -Be $script:LabelId
        @($Group.labels)[0].type | Should -Be 'Sensitivity'
    }
}

Describe 'DLP template deploy' {
    It 'sends the scope list and the rule settings to New, with the override split' {
        Set-LiveTenant -Policy $null -Rules @()
        $Template = New-HandTemplate
        $Template.RuleParams[0] | Add-Member -NotePropertyName NotifyAllowOverride -NotePropertyValue 'FalsePositive, WithJustification'
        $Template.RuleParams[0] | Add-Member -NotePropertyName EncryptRMSTemplate -NotePropertyValue 'Encrypt'
        $Result = Set-CIPPDlpCompliancePolicy -TenantFilter 'contoso.com' -Template $Template -APIName 'Test'
        $Result | Should -BeLike 'Created*'
        $Policy = $script:Sent.Where({ $_.Cmdlet -eq 'New-DlpCompliancePolicy' })[0].Params
        @($Policy.ExchangeSenderMemberOf) | Should -Be @('finance@contoso.com')
        $Rule = Get-SentRule 'New-DlpComplianceRule'
        @($Rule.NotifyAllowOverride) | Should -Be @('FalsePositive', 'WithJustification')
        $Rule.EncryptRMSTemplate | Should -Be 'Encrypt'
    }

    It 'does not re-add a SharePoint site the policy already has' {
        Set-LiveTenant -Policy (New-LivePolicy @{ ExchangeLocation = @(); ExchangeSenderMemberOf = @(); SharePointLocation = @('Finance'); ExtendedProperties = $script:SiteBindings }) -Rules @(New-LiveRule)
        $Template = [pscustomobject]@{ Name = 'Finance DLP'; Mode = 'TestWithoutNotifications'; SharePointLocation = @("$script:SiteUrl/"); RuleParams = @() }
        $null = Set-CIPPDlpCompliancePolicy -TenantFilter 'contoso.com' -Template $Template -APIName 'Test'
        $Set = $script:Sent.Where({ $_.Cmdlet -eq 'Set-DlpCompliancePolicy' })[0].Params
        $Set.Keys | Should -Not -Contain 'AddSharePointLocation'
        $Set.Keys | Should -Not -BeLike 'Remove*'
    }

    It 'adds a SharePoint site the template has and leaves a site the template lacks' {
        $OtherSite = 'https://contoso.sharepoint.com/sites/Operations'
        $Bindings = '{"DlpBindings":{"Inclusions":[{"Name":"https://contoso.sharepoint.com/sites/Finance","Workload":2},{"Name":"https://contoso.sharepoint.com/sites/HR","Workload":2}],"Exclusions":[]}}'
        Set-LiveTenant -Policy (New-LivePolicy @{ SharePointLocation = @('Finance', 'HR'); ExtendedProperties = $Bindings }) -Rules @()
        $Template = New-HandTemplate
        $Template | Add-Member -NotePropertyName SharePointLocation -NotePropertyValue @($script:SiteUrl, $OtherSite)
        $Template.RuleParams = @()
        $null = Set-CIPPDlpCompliancePolicy -TenantFilter 'contoso.com' -Template $Template -APIName 'Test'
        $Set = $script:Sent.Where({ $_.Cmdlet -eq 'Set-DlpCompliancePolicy' })[0].Params
        @($Set.AddSharePointLocation) | Should -Be @($OtherSite)
        $Set.Keys | Should -Not -BeLike 'Remove*'
    }

    It 'preserves an existing SharePoint site when a template saved before sites were stored by URL has only its title' {
        Set-LiveTenant -Policy (New-LivePolicy @{ SharePointLocation = @('Finance'); ExtendedProperties = $script:SiteBindings }) -Rules @()
        $Template = New-HandTemplate
        $Template | Add-Member -NotePropertyName SharePointLocation -NotePropertyValue @('Finance')
        $Template.RuleParams = @()
        $null = Set-CIPPDlpCompliancePolicy -TenantFilter 'contoso.com' -Template $Template -APIName 'Test'
        $Set = $script:Sent.Where({ $_.Cmdlet -eq 'Set-DlpCompliancePolicy' })[0].Params
        $Set.Keys | Should -Not -Contain 'AddSharePointLocation'
        $Set.Keys | Should -Not -BeLike 'Remove*'
    }

    It 'preserves both sites when a template identifies one by URL and the other by their shared title' {
        $Bindings = '{"DlpBindings":{"Inclusions":[{"Name":"https://contoso.sharepoint.com/sites/Finance","DisplayName":"Finance","Workload":2},{"Name":"https://contoso.sharepoint.com/sites/Finance2","DisplayName":"Finance","Workload":2}],"Exclusions":[]}}'
        Set-LiveTenant -Policy (New-LivePolicy @{ SharePointLocation = @('Finance', 'Finance'); ExtendedProperties = $Bindings }) -Rules @(New-LiveRule)
        $Template = New-HandTemplate
        $Template | Add-Member -NotePropertyName SharePointLocation -NotePropertyValue @($script:SiteUrl, 'Finance')
        (Compare-CIPPDlpCompliancePolicy -TenantFilter 'contoso.com' -Template $Template).State | Should -Be 'InSync'
        Set-CIPPDlpCompliancePolicy -TenantFilter 'contoso.com' -Template $Template -APIName 'Test' | Should -BeLike 'Updated*'
        $Set = $script:Sent.Where({ $_.Cmdlet -eq 'Set-DlpCompliancePolicy' })[0].Params
        $Set.Keys | Should -Not -Contain 'AddSharePointLocation'
        $Set.Keys | Should -Not -BeLike 'Remove*'
    }

    It 'puts a rule disabled by hand back from a captured template' {
        Set-LiveTenant -Policy (New-LivePolicy) -Rules @(New-LiveRule)
        $Listed = Invoke-ListDlpCompliancePolicy -Request ([pscustomobject]@{ Query = @{ tenantFilter = 'contoso.com' } }) -TriggerMetadata $null
        (Invoke-Capture -Body $Listed.Body[0]).StatusCode | Should -Be 200
        $Captured = $script:LastEntity.JSON | ConvertFrom-Json
        Set-LiveTenant -Policy (New-LivePolicy) -Rules @(New-LiveRule @{ Disabled = $true; BlockAccessScope = 'PerUser'; ReportSeverityLevel = 'High' })
        (Compare-CIPPDlpCompliancePolicy -TenantFilter 'contoso.com' -Template $Captured).Remediable | Should -BeTrue
        Set-CIPPDlpCompliancePolicy -TenantFilter 'contoso.com' -Template $Captured -APIName 'Test' | Should -BeLike 'Updated*'
        $Rule = Get-SentRule
        $Rule.Disabled | Should -BeFalse
        $Rule.BlockAccessScope | Should -Be 'All'
        $Rule.ReportSeverityLevel | Should -Be 'Low'
    }

    It 'resets the defaulted settings a hand-written template is silent about' {
        Set-LiveTenant -Policy (New-LivePolicy) -Rules @(New-LiveRule @{ Disabled = $true; BlockAccessScope = 'PerUser'; ReportSeverityLevel = 'High' })
        $Result = Compare-CIPPDlpCompliancePolicy -TenantFilter 'contoso.com' -Template (New-HandTemplate)
        @($Result.Differences.Field | Sort-Object) | Should -Be @('BlockAccessScope', 'Disabled', 'ReportSeverityLevel')
        $Result.Remediable | Should -BeTrue
        $null = Set-CIPPDlpCompliancePolicy -TenantFilter 'contoso.com' -Template (New-HandTemplate) -APIName 'Test'
        $Rule = Get-SentRule
        $Rule.Disabled | Should -BeFalse
        $Rule.BlockAccessScope | Should -Be 'All'
        $Rule.ReportSeverityLevel | Should -Be 'Low'
    }

    It 'turns off a block the template is silent about without sending its scope' {
        Set-LiveTenant -Policy (New-LivePolicy) -Rules @(New-LiveRule @{ BlockAccess = $true; BlockAccessScope = 'PerUser' })
        $Template = New-HandTemplate
        $Template.RuleParams[0].PSObject.Properties.Remove('BlockAccess')
        $null = Set-CIPPDlpCompliancePolicy -TenantFilter 'contoso.com' -Template $Template -APIName 'Test'
        $Rule = Get-SentRule
        $Rule.BlockAccess | Should -BeFalse
        $Rule.Keys | Should -Not -Contain 'BlockAccessScope'
    }

    It 'resets a setting the template leaves at its default when updating the rule' {
        Set-LiveTenant -Policy (New-LivePolicy) -Rules @(New-LiveRule @{ BlockAccess = $true; ReportSeverityLevel = 'High' })
        $Template = New-HandTemplate
        $Template.RuleParams[0].BlockAccess = $false
        $null = Set-CIPPDlpCompliancePolicy -TenantFilter 'contoso.com' -Template $Template -APIName 'Test'
        $Rule = Get-SentRule
        $Rule.BlockAccess | Should -BeFalse
        $Rule.ReportSeverityLevel | Should -Be 'Low'
    }

    It 'omits the block scope on both New and Set when a saved template disables blocking' {
        $Template = New-HandTemplate
        $Template.RuleParams[0].BlockAccess = 'False'
        $Template.RuleParams[0] | Add-Member -NotePropertyName BlockAccessScope -NotePropertyValue 'All'
        Set-LiveTenant -Policy $null -Rules @()
        Set-CIPPDlpCompliancePolicy -TenantFilter 'contoso.com' -Template $Template -APIName 'Test' | Should -BeLike 'Created*'
        $NewRule = Get-SentRule 'New-DlpComplianceRule'
        $NewRule.BlockAccess | Should -BeFalse
        $NewRule.Keys | Should -Not -Contain 'BlockAccessScope'

        Set-LiveTenant -Policy (New-LivePolicy) -Rules @(New-LiveRule @{ BlockAccess = $true; BlockAccessScope = 'PerUser' })
        (Compare-CIPPDlpCompliancePolicy -TenantFilter 'contoso.com' -Template $Template).Remediable | Should -BeTrue
        Set-CIPPDlpCompliancePolicy -TenantFilter 'contoso.com' -Template $Template -APIName 'Test' | Should -BeLike 'Updated*'
        $UpdatedRule = Get-SentRule
        $UpdatedRule.BlockAccess | Should -BeFalse
        $UpdatedRule.Keys | Should -Not -Contain 'BlockAccessScope'

        $script:LiveRules[0] = New-LiveRule @{ BlockAccess = $false; BlockAccessScope = 'PerUser' }
        (Compare-CIPPDlpCompliancePolicy -TenantFilter 'contoso.com' -Template $Template).State | Should -Be 'InSync'
    }

    It 'keeps flat conditions out of an advanced rule update' {
        Set-LiveTenant -Policy (New-LivePolicy) -Rules @(New-LiveRule @{ DocumentIsPasswordProtected = $true; ReportSeverityLevel = 'High' })
        $Template = New-HandTemplate
        $Template.RuleParams[0] | Add-Member -NotePropertyName AdvancedRule -NotePropertyValue '{"Version":"1.0"}'
        $null = Set-CIPPDlpCompliancePolicy -TenantFilter 'contoso.com' -Template $Template -APIName 'Test'
        $Rule = Get-SentRule
        $Rule.AdvancedRule | Should -Be '{"Version":"1.0"}'
        $Rule.Keys | Should -Not -Contain 'DocumentIsPasswordProtected'
        $Rule.Keys | Should -Not -Contain 'ContentContainsSensitiveInformation'
        $Rule.ReportSeverityLevel | Should -Be 'Low'
    }

    It 'leaves the policy tip text and its translations out of an update when they already match' {
        Set-LiveTenant -Policy (New-LivePolicy) -Rules @(New-LiveRule @{ NotifyPolicyTipCustomText = 'Tip'; NotifyPolicyTipCustomTextTranslations = @('fr:Astuce'); ReportSeverityLevel = 'High' })
        $Template = New-HandTemplate
        $Template.RuleParams[0] | Add-Member -NotePropertyName NotifyPolicyTipCustomText -NotePropertyValue 'Tip'
        $Template.RuleParams[0] | Add-Member -NotePropertyName NotifyPolicyTipCustomTextTranslations -NotePropertyValue @('fr:Astuce')
        Set-CIPPDlpCompliancePolicy -TenantFilter 'contoso.com' -Template $Template -APIName 'Test' | Should -BeLike 'Updated*'
        $Rule = Get-SentRule
        $Rule.Keys | Should -Not -Contain 'NotifyPolicyTipCustomText'
        $Rule.Keys | Should -Not -Contain 'NotifyPolicyTipCustomTextTranslations'
        $Rule.ReportSeverityLevel | Should -Be 'Low'
    }

    It 'sends a changed policy tip text when the rule has no translations, and fails when both changed' {
        Set-LiveTenant -Policy (New-LivePolicy) -Rules @(New-LiveRule @{ NotifyPolicyTipCustomText = 'TIP' })
        $Template = New-HandTemplate
        $Template.RuleParams[0] | Add-Member -NotePropertyName NotifyPolicyTipCustomText -NotePropertyValue 'Tip'
        $null = Set-CIPPDlpCompliancePolicy -TenantFilter 'contoso.com' -Template $Template -APIName 'Test'
        $Rule = Get-SentRule
        $Rule.NotifyPolicyTipCustomText | Should -Be 'Tip'
        $Rule.Keys | Should -Not -Contain 'NotifyPolicyTipCustomTextTranslations'
        Set-LiveTenant -Policy (New-LivePolicy) -Rules @(New-LiveRule @{ NotifyPolicyTipCustomText = 'TIP'; NotifyPolicyTipCustomTextTranslations = @('fr:Astuce') })
        $Template.RuleParams[0] | Add-Member -NotePropertyName NotifyPolicyTipCustomTextTranslations -NotePropertyValue @('fr:Conseil')
        Set-CIPPDlpCompliancePolicy -TenantFilter 'contoso.com' -Template $Template -APIName 'Test' | Should -BeLike 'Failed*policy tip*'
    }

    It 'fails without clearing the translations when the tip text changed on a rule that has translations' {
        Set-LiveTenant -Policy (New-LivePolicy) -Rules @(New-LiveRule @{ NotifyPolicyTipCustomText = 'Old tip'; NotifyPolicyTipCustomTextTranslations = @('fr:Astuce') })
        $Template = New-HandTemplate
        $Template.RuleParams[0] | Add-Member -NotePropertyName NotifyPolicyTipCustomText -NotePropertyValue 'New tip'
        Set-CIPPDlpCompliancePolicy -TenantFilter 'contoso.com' -Template $Template -APIName 'Test' | Should -BeLike 'Failed*policy tip*'
        $Rule = Get-SentRule
        foreach ($Key in @('NotifyPolicyTipCustomText', 'NotifyPolicyTipCustomTextTranslations')) { $Rule.Keys | Should -Not -Contain $Key }
    }

    It 'updates a rule whose template states one unchanged tip translation as plain text' {
        Set-LiveTenant -Policy (New-LivePolicy) -Rules @(New-LiveRule @{ NotifyPolicyTipCustomText = 'Tip'; NotifyPolicyTipCustomTextTranslations = @('fr:Astuce') })
        $Template = New-HandTemplate
        $Template.RuleParams[0] | Add-Member -NotePropertyMembers @{ NotifyPolicyTipCustomText = 'Tip'; NotifyPolicyTipCustomTextTranslations = 'fr:Astuce' }
        Set-CIPPDlpCompliancePolicy -TenantFilter 'contoso.com' -Template $Template -APIName 'Test' | Should -BeLike 'Updated*'
    }

    It 'keeps the id of a sensitive type or label entry that has no name, and drops it beside a name' {
        $Template = New-HandTemplate
        $Template.RuleParams = @(
            [pscustomobject]@{ Name = 'By Id'; ContentContainsSensitiveInformation = @([pscustomobject]@{ id = '50842eb7-edc8-4019-85dd-5a5c1f2bb085'; minCount = '1' }) }
            [pscustomobject]@{ Name = 'By Label'; ContentContainsSensitiveInformation = @([pscustomobject]@{ operator = 'And'; groups = @([pscustomobject]@{ name = 'Default'; operator = 'Or'; labels = @([pscustomobject]@{ id = 'df6d1134-37a4-42ae-b77a-b4951bdd1629'; type = 'Sensitivity' }) }) }) }
            [pscustomobject]@{ Name = 'By Name'; ContentContainsSensitiveInformation = @([pscustomobject]@{ name = 'Credit Card Number'; id = '50842eb7-edc8-4019-85dd-5a5c1f2bb085'; minCount = '1' }) }
        )
        Set-LiveTenant -Policy $null -Rules @()
        Set-CIPPDlpCompliancePolicy -TenantFilter 'contoso.com' -Template $Template -APIName 'Test' | Should -BeLike 'Created*'
        $Rules = $script:Sent.Where({ $_.Cmdlet -eq 'New-DlpComplianceRule' })
        $Rules[0].Params.ContentContainsSensitiveInformation[0].id | Should -Be '50842eb7-edc8-4019-85dd-5a5c1f2bb085'
        $Rules[1].Params.ContentContainsSensitiveInformation[0].groups[0].labels[0].id | Should -Be 'df6d1134-37a4-42ae-b77a-b4951bdd1629'
        $Rules[2].Params.ContentContainsSensitiveInformation[0].PSObject.Properties.Name | Should -Not -Contain 'id'
    }

    It 'refuses a hashtable setting that is not a set of names and values, before anything is written' {
        foreach ($Bad in @('X-Finance: internal', '["X-Finance"]', '"X-Finance"')) {
            $Template = New-HandTemplate
            $Template.RuleParams[0] | Add-Member -NotePropertyName HeaderContainsWords -NotePropertyValue $Bad
            Set-LiveTenant -Policy $null -Rules @()
            Set-CIPPDlpCompliancePolicy -TenantFilter 'contoso.com' -Template $Template -APIName 'Test' | Should -BeLike "Could not deploy*'HeaderContainsWords' must be a JSON object*"
            $script:Sent.Count | Should -Be 0
            (Invoke-Capture -Body @{ PowerShellCommand = (ConvertTo-Json -InputObject $Template -Depth 10) }).StatusCode | Should -Be 400
        }
    }

    It 'does not report something as written when the deploy was refused before any write' {
        $PolicyAction = 'left over from the caller'
        Set-LiveTenant -Policy $null -Rules @(New-LiveRule @{ ParentPolicyName = 'Other DLP' })
        Set-CIPPDlpCompliancePolicy -TenantFilter 'contoso.com' -Template (New-HandTemplate) -APIName 'Test' | Should -Not -BeLike '*Written before the failure*'
    }

    It 'keeps the policy tip translations of a rule whose template has only the unchanged tip text' {
        Set-LiveTenant -Policy (New-LivePolicy) -Rules @(New-LiveRule @{ NotifyPolicyTipCustomText = 'Tip'; NotifyPolicyTipCustomTextTranslations = @('fr:Astuce') })
        $Template = New-HandTemplate
        $Template.RuleParams[0] | Add-Member -NotePropertyName NotifyPolicyTipCustomText -NotePropertyValue 'Tip'
        Set-CIPPDlpCompliancePolicy -TenantFilter 'contoso.com' -Template $Template -APIName 'Test' | Should -BeLike 'Updated*'
        $Rule = Get-SentRule
        foreach ($Key in @('NotifyPolicyTipCustomText', 'NotifyPolicyTipCustomTextTranslations')) { $Rule.Keys | Should -Not -Contain $Key }
    }

    It 'writes nothing when a rule was changed to advanced conditions' {
        Set-LiveTenant -Policy (New-LivePolicy) -Rules @(New-LiveRule @{ IsAdvancedRule = $true; AdvancedRule = '{"Version":"1.0","Condition":{}}' })
        $Result = Set-CIPPDlpCompliancePolicy -TenantFilter 'contoso.com' -Template (New-HandTemplate) -APIName 'Test'
        $Result | Should -BeLike 'Could not deploy*Finance Rule*advanced*'
        $script:Sent.Count | Should -Be 0
    }

    It 'refuses to add a SharePoint site by its title' {
        Set-LiveTenant -Policy (New-LivePolicy) -Rules @()
        $Template = New-HandTemplate
        $Template | Add-Member -NotePropertyName SharePointLocation -NotePropertyValue @('Finance')
        $Result = Set-CIPPDlpCompliancePolicy -TenantFilter 'contoso.com' -Template $Template -APIName 'Test'
        $Result | Should -BeLike "Could not deploy*'Finance' by its title*"
        $script:Sent.Count | Should -Be 0
    }

    It 'refuses to create a policy from a template that names a SharePoint site by its title' {
        Set-LiveTenant -Policy $null -Rules @()
        $Template = New-HandTemplate
        $Template | Add-Member -NotePropertyName SharePointLocation -NotePropertyValue @('Finance')
        $Result = Set-CIPPDlpCompliancePolicy -TenantFilter 'contoso.com' -Template $Template -APIName 'Test'
        $Result | Should -BeLike "Could not deploy*'Finance' by its title*Save the template again*"
        $script:Sent.Count | Should -Be 0
    }

    It 'never sends a setting outside the list, such as StopPolicyProcessing' {
        Set-LiveTenant -Policy (New-LivePolicy) -Rules @(New-LiveRule @{ StopPolicyProcessing = $true; ReportSeverityLevel = 'High' })
        $Template = New-HandTemplate
        $Template.RuleParams[0] | Add-Member -NotePropertyName StopPolicyProcessing -NotePropertyValue $true
        $null = Set-CIPPDlpCompliancePolicy -TenantFilter 'contoso.com' -Template $Template -APIName 'Test'
        $Rule = Get-SentRule
        $Rule.ReportSeverityLevel | Should -Be 'Low'
        $Rule.Keys | Should -Not -Contain 'StopPolicyProcessing'
    }

    It 'never clears or removes anything the template does not state' {
        $Bindings = '{"DlpBindings":{"Inclusions":[{"Name":"https://contoso.sharepoint.com/sites/HR","DisplayName":"HR","Workload":2}],"Exclusions":[]}}'
        Set-LiveTenant -Policy (New-LivePolicy @{ OneDriveLocation = @('All'); SharePointLocation = @('HR'); ExtendedProperties = $Bindings; Comment = 'by hand' }) -Rules @(
            (New-LiveRule @{ SubjectContainsWords = @('quarterly'); NotifyUser = @('LastModifier'); RedirectMessageTo = @('alerts@contoso.com'); EncryptRMSTemplate = 'Encrypt'; ExceptIfFromAddressContainsWords = @('payroll'); ExceptIfSenderDomainIs = @('contoso.com') }), (New-LiveRule @{ Name = 'Added by hand' }))
        $Template = New-HandTemplate
        $Template.PSObject.Properties.Remove('ExchangeSenderMemberOf')
        $Result = Set-CIPPDlpCompliancePolicy -TenantFilter 'contoso.com' -Template $Template -APIName 'Test'
        $Result | Should -BeLike 'Updated*'
        $Result | Should -Not -BeLike '*Added by hand*'
        $Set = $script:Sent.Where({ $_.Cmdlet -eq 'Set-DlpCompliancePolicy' })[0].Params
        $Set.Keys | Should -Not -BeLike 'Remove*'
        foreach ($Key in @('ExchangeSenderMemberOf', 'Comment')) { $Set.Keys | Should -Not -Contain $Key }
        $Rule = Get-SentRule
        foreach ($Key in @('SubjectContainsWords', 'NotifyUser', 'RedirectMessageTo', 'EncryptRMSTemplate', 'ExceptIfFromAddressContainsWords', 'ExceptIfSenderDomainIs')) { $Rule.Keys | Should -Not -Contain $Key }
        foreach ($Call in $script:Sent) { foreach ($Key in $Call.Params.Keys) { $Call.Params[$Key] | Should -Not -BeNullOrEmpty -Because $Key } }
        $script:Sent.Where({ $_.Cmdlet -like 'Remove-*' }).Count | Should -Be 0
        $Rule.BlockAccess | Should -BeTrue
    }

    It 'omits joined rule settings that contain no options' {
        Set-LiveTenant -Policy (New-LivePolicy) -Rules @(New-LiveRule @{
                IncidentReportContent = 'Severity'; NotifyAllowOverride = 'FalsePositive'
            })
        $Template = New-HandTemplate
        $Template.RuleParams[0] | Add-Member -NotePropertyName IncidentReportContent -NotePropertyValue ', '
        $Template.RuleParams[0] | Add-Member -NotePropertyName NotifyAllowOverride -NotePropertyValue ', '
        Set-CIPPDlpCompliancePolicy -TenantFilter 'contoso.com' -Template $Template -APIName 'Test' | Should -BeLike 'Updated*'
        $Rule = Get-SentRule
        $Rule.Keys | Should -Not -Contain 'IncidentReportContent'
        $Rule.Keys | Should -Not -Contain 'NotifyAllowOverride'
    }

    It 'sends a sensitive type by name, without the id from the source tenant' {
        Set-LiveTenant -Policy $null -Rules @()
        $Template = New-HandTemplate
        $Template.RuleParams[0].ContentContainsSensitiveInformation = @([pscustomobject]@{ id = '71f35b67-1f72-48a2-b053-bfe86b51ad10'; name = 'Contoso Project Code'; mincount = '1' })
        $null = Set-CIPPDlpCompliancePolicy -TenantFilter 'contoso.com' -Template $Template -APIName 'Test'
        $Sit = @((Get-SentRule 'New-DlpComplianceRule').ContentContainsSensitiveInformation)[0]
        $Sit.name | Should -Be 'Contoso Project Code'
        $Sit.PSObject.Properties.Name | Should -Not -Contain 'id'
    }

    It 'does not write a policy when its existing rules could not be read' {
        Set-LiveTenant -Policy (New-LivePolicy) -Rules @()
        Mock New-ExoRequest { throw 'Could not list rules' } -ParameterFilter { $cmdlet -eq 'Get-DlpComplianceRule' }
        $Result = Set-CIPPDlpCompliancePolicy -TenantFilter 'contoso.com' -Template (New-HandTemplate) -APIName 'Test'
        $Result | Should -BeLike 'Could not deploy*Could not list rules*'
        $script:Sent.Count | Should -Be 0
    }

    It 'says what was written when Microsoft refuses a rule after the policy was created' {
        $Template = New-HandTemplate
        $Template.RuleParams = @($Template.RuleParams[0], [pscustomobject]@{ Name = 'Second Rule'; SubjectContainsWords = @('payroll') })
        Set-LiveTenant -Policy $null -Rules @()
        Mock New-ExoRequest { throw 'The length of the property is too long.' } -ParameterFilter { $cmdlet -eq 'New-DlpComplianceRule' -and $cmdParams.Name -eq 'Second Rule' }
        $Result = Set-CIPPDlpCompliancePolicy -TenantFilter 'contoso.com' -Template $Template -APIName 'Test'
        $Result | Should -BeLike "Could not deploy*too long*Written before the failure: Created DLP compliance policy 'Finance DLP'*created rule 'Finance Rule'*"
        $Template.RuleParams = @($Template.RuleParams[1])
        Set-LiveTenant -Policy $null -Rules @()
        Mock New-ExoRequest { throw 'The length of the property is too long.' } -ParameterFilter { $cmdlet -eq 'New-DlpComplianceRule' }
        Set-CIPPDlpCompliancePolicy -TenantFilter 'contoso.com' -Template $Template -APIName 'Test' | Should -BeLike "Could not deploy*Written before the failure: Created DLP compliance policy 'Finance DLP'*No rule was written."
    }

    It 'writes nothing, not even a new empty policy, when a rule name is already used by another policy' {
        Set-LiveTenant -Policy $null -Rules @(New-LiveRule @{ ParentPolicyName = 'Other DLP' })
        $Result = Set-CIPPDlpCompliancePolicy -TenantFilter 'contoso.com' -Template (New-HandTemplate) -APIName 'Test'
        $Result | Should -BeLike 'Could not deploy*Finance Rule*Other DLP*'
        $script:Sent.Count | Should -Be 0
    }

    It 'does not deploy an all-mailboxes policy when the selected sender group cannot be resolved' {
        Set-LiveTenant -Policy $null -Rules @()
        $Template = New-HandTemplate
        $Template.ExchangeSenderMemberOf = @('{"DisplayName":"Finance","Id":"6d1a"}')
        $Result = Set-CIPPDlpCompliancePolicy -TenantFilter 'contoso.com' -Template $Template -APIName 'Test'
        $Result | Should -BeLike 'Could not deploy*ExchangeSenderMemberOf*'
        $script:Sent.Count | Should -Be 0
    }
}

Describe 'DLP single-hashtable settings' {
    It 'sends a condition on a header named Count even when it matches zero' {
        $Template = New-HandTemplate
        $Template.RuleParams[0] | Add-Member -NotePropertyName HeaderContainsWords -NotePropertyValue '{"Count":["0"]}'
        Set-LiveTenant -Policy $null -Rules @()
        Set-CIPPDlpCompliancePolicy -TenantFilter 'contoso.com' -Template $Template -APIName 'Test' | Should -BeLike 'Created*'
        (Get-SentRule 'New-DlpComplianceRule').HeaderContainsWords | Should -Be '{"Count":["0"]}'
    }

    It 'reports drift in a header condition that also names a header called Keys' {
        $Template = New-HandTemplate
        $Template.RuleParams[0] | Add-Member -NotePropertyName HeaderContainsWords -NotePropertyValue '{"Keys":"company","X-Finance":"internal"}'
        Set-LiveTenant -Policy (New-LivePolicy) -Rules @(New-LiveRule @{
                HeaderContainsWords = @([pscustomobject]@{ _key = 'Keys'; _value = 'company' }, [pscustomobject]@{ _key = 'X-Finance'; _value = 'external' })
            })
        (Compare-CIPPDlpCompliancePolicy -TenantFilter 'contoso.com' -Template $Template).Differences.Field | Should -Be @('HeaderContainsWords')
    }

    It 'captures, deploys and compares a hashtable setting as the JSON text Microsoft accepts' {
        $Moderate = @([pscustomobject]@{ _key = 'ModerateMessageByManager'; _value = $false }, [pscustomobject]@{ _key = 'ModerateMessageByUser'; _value = @('adele@contoso.com') })
        $Header = @([pscustomobject]@{ _key = 'X-Contoso'; _value = @('secret') })
        Set-LiveTenant -Policy (New-LivePolicy) -Rules @(New-LiveRule @{ Moderate = $Moderate; HeaderContainsWords = $Header })
        $Listed = Invoke-ListDlpCompliancePolicy -Request ([pscustomobject]@{ Query = @{ tenantFilter = 'contoso.com' } }) -TriggerMetadata $null
        (Invoke-Capture -Body $Listed.Body[0]).StatusCode | Should -Be 200
        $Captured = $script:LastEntity.JSON | ConvertFrom-Json
        $Rule = @($Captured.RuleParams)[0]
        $Rule.Moderate | Should -Be '{"ModerateMessageByUser":["adele@contoso.com"]}'
        $Rule.HeaderContainsWords | Should -Be '{"X-Contoso":["secret"]}'
        (Compare-CIPPDlpCompliancePolicy -TenantFilter 'contoso.com' -Template $Captured).State | Should -Be 'InSync'

        Set-LiveTenant -Policy $null -Rules @()
        $Template = New-HandTemplate
        $Template.RuleParams[0] | Add-Member -NotePropertyName Moderate -NotePropertyValue ([pscustomobject]@{ ModerateMessageByUser = 'adele@contoso.com' })
        $null = Set-CIPPDlpCompliancePolicy -TenantFilter 'contoso.com' -Template $Template -APIName 'Test'
        (Get-SentRule 'New-DlpComplianceRule').Moderate | Should -Be '{"ModerateMessageByUser":"adele@contoso.com"}'

        Set-LiveTenant -Policy (New-LivePolicy) -Rules @(New-LiveRule @{ Moderate = $Moderate; HeaderContainsWords = $Header })
        (Compare-CIPPDlpCompliancePolicy -TenantFilter 'contoso.com' -Template $Template).State | Should -Be 'InSync'
        $script:LiveRules[0] = New-LiveRule @{ Moderate = $Moderate; HeaderContainsWords = @([pscustomobject]@{ _key = 'X-Contoso'; _value = @('secret', 'internal') }) }
        (Compare-CIPPDlpCompliancePolicy -TenantFilter 'contoso.com' -Template $Captured).Differences.Field | Should -Be @('HeaderContainsWords')
    }

    It 'compares two notification types however Microsoft spaces them' {
        Set-LiveTenant -Policy (New-LivePolicy) -Rules @(New-LiveRule @{ NotifyUser = @('LastModifier'); NotifyUserType = 'Email, PolicyTip' })
        $Template = New-HandTemplate
        $Template.RuleParams[0] | Add-Member -NotePropertyName NotifyUser -NotePropertyValue @('LastModifier')
        $Template.RuleParams[0] | Add-Member -NotePropertyName NotifyUserType -NotePropertyValue 'Email,PolicyTip'
        (Compare-CIPPDlpCompliancePolicy -TenantFilter 'contoso.com' -Template $Template).State | Should -Be 'InSync'
        $script:LiveRules[0] = New-LiveRule @{ NotifyUser = @('LastModifier'); NotifyUserType = 'PolicyTip' }
        (Compare-CIPPDlpCompliancePolicy -TenantFilter 'contoso.com' -Template $Template).Differences.Field | Should -Be @('NotifyUserType')
    }
}

Describe 'DLP drift compare' {
    It 'grades a hand-written template Compliant against the policy Microsoft built from it' {
        Set-LiveTenant -Policy (New-LivePolicy) -Rules @(New-LiveRule)
        $Result = Compare-CIPPDlpCompliancePolicy -TenantFilter 'contoso.com' -Template (New-HandTemplate)
        $Result.State | Should -Be 'InSync'
        $Result.Differences | Should -BeNullOrEmpty
    }

    It 'compares the fields earlier versions listed from both sides, the added fields only when stated, and leaves drift it cannot repair out of remediation' {
        Set-LiveTenant -Policy (New-LivePolicy) -Rules @((New-LiveRule), (New-LiveRule @{ Name = 'Added by hand' }))
        $Template = New-HandTemplate
        $Template.PSObject.Properties.Remove('ExchangeSenderMemberOf')
        $Template.RuleParams[0] | Add-Member -NotePropertyName Disabled -NotePropertyValue $false
        $Template.RuleParams[0].ContentContainsSensitiveInformation = @([pscustomobject]@{
                name = 'Credit Card Number'; mincount = '1'; maxcount = '-1'; confidencelevel = 'High'
                minconfidence = '85'; maxconfidence = '100'; classifiertype = 'Content'
            })
        (Compare-CIPPDlpCompliancePolicy -TenantFilter 'contoso.com' -Template $Template).State | Should -Be 'InSync'
        $script:LivePolicy = New-LivePolicy @{ OneDriveLocation = @('All'); Comment = 'by hand' }
        $script:LiveRules[0] = New-LiveRule @{ NotifyUser = @('LastModifier'); ExceptIfFromAddressContainsWords = @('payroll'); ExceptIfSenderDomainIs = @('contoso.com'); EncryptRMSTemplate = 'Encrypt'; SubjectContainsWords = @('quarterly') }
        $Result = Compare-CIPPDlpCompliancePolicy -TenantFilter 'contoso.com' -Template $Template
        @($Result.Differences.Field | Sort-Object) | Should -Be @('Comment', 'ExceptIfFromAddressContainsWords', 'NotifyUser', 'OneDriveLocation')
        $Result.Remediable | Should -BeFalse
        $Template.RuleParams[0].BlockAccess = $false
        $Template.RuleParams[0] | Add-Member -NotePropertyName ReportSeverityLevel -NotePropertyValue 'Low'
        $Template.RuleParams[0] | Add-Member -NotePropertyName ExceptIfSenderDomainIs -NotePropertyValue @('fabrikam.com')
        $Result = Compare-CIPPDlpCompliancePolicy -TenantFilter 'contoso.com' -Template $Template
        @($Result.Differences.Field | Sort-Object) | Should -Be @('BlockAccess', 'Comment', 'ExceptIfFromAddressContainsWords', 'ExceptIfSenderDomainIs', 'NotifyUser', 'OneDriveLocation')
        $Result.Remediable | Should -BeTrue
    }

    It 'grades a template captured with explicit defaults Compliant' {
        Set-LiveTenant -Policy (New-LivePolicy) -Rules @(New-LiveRule)
        $Template = New-HandTemplate
        foreach ($Pair in @(@('Disabled', $false), @('ReportSeverityLevel', 'Low'), @('BlockAccessScope', 'All'))) {
            $Template.RuleParams[0] | Add-Member -NotePropertyName $Pair[0] -NotePropertyValue $Pair[1]
        }
        $Template.RuleParams[0].ContentContainsSensitiveInformation = @([pscustomobject]@{ id = '50842eb7-edc8-4019-85dd-5a5c1f2bb085'; name = 'Credit Card Number'; mincount = '1'; maxcount = '-1'; confidencelevel = 'High'; minconfidence = '85'; maxconfidence = '100'; classifiertype = 'Content' })
        (Compare-CIPPDlpCompliancePolicy -TenantFilter 'contoso.com' -Template $Template).State | Should -Be 'InSync'
    }

    It 'shows a one-item list the same way on both sides of a difference' {
        Set-LiveTenant -Policy (New-LivePolicy) -Rules @(New-LiveRule @{ NotifyUser = @('Owner', 'LastModifier') })
        $Template = New-HandTemplate
        $Template.RuleParams[0] | Add-Member -NotePropertyName NotifyUser -NotePropertyValue @('Owner')
        $Difference = (Compare-CIPPDlpCompliancePolicy -TenantFilter 'contoso.com' -Template $Template).Differences[0]
        , $Difference.Expected | Should -BeOfType [object[]]
        @($Difference.Expected) | Should -Be @('Owner')
    }

    It 'does not report the confidence Microsoft fills in for a sensitive type whose template states none' {
        Set-LiveTenant -Policy (New-LivePolicy) -Rules @(New-LiveRule @{
                ContentContainsSensitiveInformation = @([pscustomobject]@{
                        name = 'Credit Card Number'; mincount = '1'; maxcount = '-1'; confidencelevel = 'Medium'
                        minconfidence = '75'; maxconfidence = '84'; classifiertype = 'Content'
                    })
            })
        $Template = New-HandTemplate
        $Template.RuleParams[0].ContentContainsSensitiveInformation = @([pscustomobject]@{
                name = 'Credit Card Number'; mincount = '1'; maxcount = '-1'; classifiertype = 'Content'
            })
        $Result = Compare-CIPPDlpCompliancePolicy -TenantFilter 'contoso.com' -Template $Template
        $Result.Differences | Should -BeNullOrEmpty
    }

    It 'grades a numeric minimum confidence without a level Compliant, and reports a changed maximum' {
        Set-LiveTenant -Policy (New-LivePolicy) -Rules @(New-LiveRule)
        $Template = New-HandTemplate
        $Template.RuleParams[0].ContentContainsSensitiveInformation = @([pscustomobject]@{ Name = 'Credit Card Number'; minCount = '1'; minConfidence = '85' })
        (Compare-CIPPDlpCompliancePolicy -TenantFilter 'contoso.com' -Template $Template).State | Should -Be 'InSync'
        $script:LiveRules[0] = New-LiveRule @{ ContentContainsSensitiveInformation = @([pscustomobject]@{ name = 'Credit Card Number'; mincount = '1'; maxcount = '-1'; confidencelevel = 'High'; minconfidence = '85'; maxconfidence = '95'; classifiertype = 'Content' }) }
        (Compare-CIPPDlpCompliancePolicy -TenantFilter 'contoso.com' -Template $Template).Differences.Field | Should -Be @('ContentContainsSensitiveInformation')
    }

    It 'reports a changed numeric confidence even when the template also states the level' {
        Set-LiveTenant -Policy (New-LivePolicy) -Rules @(New-LiveRule @{ ContentContainsSensitiveInformation = @([pscustomobject]@{ name = 'Credit Card Number'; mincount = '1'; maxcount = '-1'; confidencelevel = 'High'; minconfidence = '90'; maxconfidence = '95'; classifiertype = 'Content' }) })
        $Template = New-HandTemplate
        $Template.RuleParams[0].ContentContainsSensitiveInformation = @([pscustomobject]@{ name = 'Credit Card Number'; mincount = '1'; maxcount = '-1'; confidencelevel = 'High'; minconfidence = '85'; maxconfidence = '100' })
        (Compare-CIPPDlpCompliancePolicy -TenantFilter 'contoso.com' -Template $Template).Differences.Field | Should -Be @('ContentContainsSensitiveInformation')
    }

    It 'pairs two entries for the same sensitive type in one rule with their own counts' {
        $Live = @(
            [pscustomobject]@{ name = 'Credit Card Number'; mincount = '10'; maxcount = '-1'; confidencelevel = 'Medium'; minconfidence = '75'; maxconfidence = '84'; classifiertype = 'Content' },
            [pscustomobject]@{ name = 'Credit Card Number'; mincount = '1'; maxcount = '9'; confidencelevel = 'High'; minconfidence = '85'; maxconfidence = '100'; classifiertype = 'Content' }
        )
        Set-LiveTenant -Policy (New-LivePolicy) -Rules @(New-LiveRule @{ ContentContainsSensitiveInformation = $Live })
        $Template = New-HandTemplate
        $Template.RuleParams[0].ContentContainsSensitiveInformation = @(
            [pscustomobject]@{ name = 'Credit Card Number'; mincount = '1'; maxcount = '9'; confidencelevel = 'High' },
            [pscustomobject]@{ name = 'Credit Card Number'; mincount = '10' }
        )
        (Compare-CIPPDlpCompliancePolicy -TenantFilter 'contoso.com' -Template $Template).State | Should -Be 'InSync'
        $Template.RuleParams[0].ContentContainsSensitiveInformation[0].confidencelevel = 'Low'
        (Compare-CIPPDlpCompliancePolicy -TenantFilter 'contoso.com' -Template $Template).Differences.Field | Should -Be @('ContentContainsSensitiveInformation')
    }

    It 'reports a sensitivity label condition changed to another label' {
        Set-LiveTenant -Policy (New-LivePolicy) -Rules @(New-LiveRule @{ ContentContainsSensitiveInformation = $script:LabelLive })
        $Template = New-HandTemplate
        $Template.RuleParams[0].ContentContainsSensitiveInformation = @([pscustomobject]@{
                operator = 'And'; groups = @([pscustomobject]@{ operator = 'Or'; name = 'Default'; labels = @([pscustomobject]@{ name = $script:LabelId; type = 'Sensitivity' }) })
            })
        (Compare-CIPPDlpCompliancePolicy -TenantFilter 'contoso.com' -Template $Template).State | Should -Be 'InSync'
        $Template.RuleParams[0].ContentContainsSensitiveInformation[0].groups[0].labels[0].name = '9b1c6d1e-0000-4000-8000-000000000002'
        (Compare-CIPPDlpCompliancePolicy -TenantFilter 'contoso.com' -Template $Template).Differences.Field | Should -Be @('ContentContainsSensitiveInformation')
    }

    It 'reports a sensitive type whose stated confidence was changed' {
        Set-LiveTenant -Policy (New-LivePolicy) -Rules @(New-LiveRule)
        $Template = New-HandTemplate
        $Template.RuleParams[0].ContentContainsSensitiveInformation[0] | Add-Member -NotePropertyName confidencelevel -NotePropertyValue 'Medium'
        $Result = Compare-CIPPDlpCompliancePolicy -TenantFilter 'contoso.com' -Template $Template
        $Result.Differences.Field | Should -Be @('ContentContainsSensitiveInformation')
    }

    It 'grades a sensitive type by name when the template holds another tenant''s id for it' {
        Set-LiveTenant -Policy (New-LivePolicy) -Rules @(New-LiveRule)
        $Template = New-HandTemplate
        $Template.RuleParams[0].ContentContainsSensitiveInformation[0] | Add-Member -NotePropertyName id -NotePropertyValue '71f35b67-1f72-48a2-b053-bfe86b51ad10'
        (Compare-CIPPDlpCompliancePolicy -TenantFilter 'contoso.com' -Template $Template).State | Should -Be 'InSync'
    }

    It 'reports a sensitive type swapped for another' {
        Set-LiveTenant -Policy (New-LivePolicy) -Rules @(New-LiveRule)
        $Template = New-HandTemplate
        $Template.RuleParams[0].ContentContainsSensitiveInformation[0].Name = 'U.S. Social Security Number (SSN)'
        $Result = Compare-CIPPDlpCompliancePolicy -TenantFilter 'contoso.com' -Template $Template
        $Result.Differences.Field | Should -Be @('ContentContainsSensitiveInformation')
    }

    It 'grades a template that names a SharePoint site by its title Compliant' {
        Set-LiveTenant -Policy (New-LivePolicy @{ ExchangeLocation = @(); ExchangeSenderMemberOf = @(); SharePointLocation = @('Finance'); ExtendedProperties = $script:SiteBindings }) -Rules @(New-LiveRule)
        $Template = New-HandTemplate
        $Template.PSObject.Properties.Remove('ExchangeLocation')
        $Template.PSObject.Properties.Remove('ExchangeSenderMemberOf')
        $Template | Add-Member -NotePropertyName SharePointLocation -NotePropertyValue @('Finance')
        (Compare-CIPPDlpCompliancePolicy -TenantFilter 'contoso.com' -Template $Template).State | Should -Be 'InSync'
    }

    It 'reports drift when two sites share the title the template names' {
        $Bindings = '{"DlpBindings":{"Inclusions":[{"Name":"https://contoso.sharepoint.com/sites/Finance","DisplayName":"Finance","Workload":2},{"Name":"https://contoso.sharepoint.com/sites/Finance2","DisplayName":"Finance","Workload":2}],"Exclusions":[]}}'
        Set-LiveTenant -Policy (New-LivePolicy @{ SharePointLocation = @('Finance', 'Finance'); ExtendedProperties = $Bindings }) -Rules @(New-LiveRule)
        $Template = New-HandTemplate
        $Template | Add-Member -NotePropertyName SharePointLocation -NotePropertyValue @('Finance')
        $Result = Compare-CIPPDlpCompliancePolicy -TenantFilter 'contoso.com' -Template $Template
        $Result.Differences.Field | Should -Be @('SharePointLocation')
        Set-CIPPDlpCompliancePolicy -TenantFilter 'contoso.com' -Template $Template -APIName 'Test' | Should -BeLike "Could not deploy*has 2 sites with that title*"
    }

    It 'compares a template rule without a name against the rule the deploy named for it' {
        Set-LiveTenant -Policy (New-LivePolicy) -Rules @(New-LiveRule @{ Name = 'Finance DLP Rule'; ReportSeverityLevel = 'High' })
        $Template = New-HandTemplate
        $Template.RuleParams[0].PSObject.Properties.Remove('Name')
        $Result = Compare-CIPPDlpCompliancePolicy -TenantFilter 'contoso.com' -Template $Template
        $Result.Differences.Scope | Should -Be @("Rule 'Finance DLP Rule'")
        $Result.Differences.Field | Should -Be @('ReportSeverityLevel')
    }

    It 'distinguishes subject patterns that contain quotes and commas' {
        Set-LiveTenant -Policy (New-LivePolicy) -Rules @(New-LiveRule @{ SubjectMatchesPatterns = @('a', 'b","c') })
        $Template = New-HandTemplate
        $Template.RuleParams[0] | Add-Member -NotePropertyName SubjectMatchesPatterns -NotePropertyValue @('a","b', 'c')
        $Result = Compare-CIPPDlpCompliancePolicy -TenantFilter 'contoso.com' -Template $Template
        $Result.Differences.Field | Should -Be @('SubjectMatchesPatterns')
    }

    It 'reports a change to a case-sensitive subject pattern' {
        Set-LiveTenant -Policy (New-LivePolicy) -Rules @(New-LiveRule @{ SubjectMatchesPatterns = @('(?-i:internal)', '(?-i:INTERNAL)') })
        $Template = New-HandTemplate
        $Template.RuleParams[0] | Add-Member -NotePropertyName SubjectMatchesPatterns -NotePropertyValue @('(?-i:INTERNAL)', '(?-i:internal)')
        (Compare-CIPPDlpCompliancePolicy -TenantFilter 'contoso.com' -Template $Template).State | Should -Be 'InSync'
        $Template.RuleParams[0].SubjectMatchesPatterns[1] = '(?-i:Internal)'
        $Result = Compare-CIPPDlpCompliancePolicy -TenantFilter 'contoso.com' -Template $Template
        $Result.Differences.Field | Should -Be @('SubjectMatchesPatterns')
    }

    It 'reports a change of case in the notification email text' {
        Set-LiveTenant -Policy (New-LivePolicy) -Rules @(New-LiveRule @{ NotifyEmailCustomText = 'Contact IT' })
        $Template = New-HandTemplate
        $Template.RuleParams[0] | Add-Member -NotePropertyName NotifyEmailCustomText -NotePropertyValue 'Contact it'
        (Compare-CIPPDlpCompliancePolicy -TenantFilter 'contoso.com' -Template $Template).Differences.Field | Should -Be @('NotifyEmailCustomText')
    }

    It 'reports a change of case in the text a rule puts in the subject' {
        Set-LiveTenant -Policy (New-LivePolicy) -Rules @(New-LiveRule @{
                ModifySubject = @([pscustomobject]@{ _key = 'SubjectText'; _value = '[CONFIDENTIAL]' }, [pscustomobject]@{ _key = 'ReplaceStrategy'; _value = 'Prepend' })
            })
        $Template = New-HandTemplate
        $Template.RuleParams[0] | Add-Member -NotePropertyName ModifySubject -NotePropertyValue '{"ReplaceStrategy":"Prepend","SubjectText":"[Confidential]"}'
        (Compare-CIPPDlpCompliancePolicy -TenantFilter 'contoso.com' -Template $Template).Differences.Field | Should -Be @('ModifySubject')
        $Template.RuleParams[0].ModifySubject = '{"ReplaceStrategy":"Prepend","SubjectText":"[CONFIDENTIAL]"}'
        (Compare-CIPPDlpCompliancePolicy -TenantFilter 'contoso.com' -Template $Template).State | Should -Be 'InSync'
    }

    It 'reports a block turned on by hand' {
        Set-LiveTenant -Policy (New-LivePolicy) -Rules @(New-LiveRule)
        $Template = New-HandTemplate
        $Template.RuleParams[0].PSObject.Properties.Remove('BlockAccess')
        $Result = Compare-CIPPDlpCompliancePolicy -TenantFilter 'contoso.com' -Template $Template
        $Result.State | Should -Be 'Drift'
        $Result.Differences.Field | Should -Be @('BlockAccess')
        $Result.Remediable | Should -BeTrue
    }

    It 'reports a sender group removed by hand' {
        Set-LiveTenant -Policy (New-LivePolicy @{ ExchangeSenderMemberOf = @() }) -Rules @(New-LiveRule)
        $Result = Compare-CIPPDlpCompliancePolicy -TenantFilter 'contoso.com' -Template (New-HandTemplate)
        $Result.State | Should -Be 'Drift'
        $Result.Differences.Field | Should -Be @('ExchangeSenderMemberOf')
        $Result.Remediable | Should -BeTrue
    }

    It 'does not report a rule added under the policy by hand' {
        Set-LiveTenant -Policy (New-LivePolicy) -Rules @((New-LiveRule), (New-LiveRule @{ Name = 'Added by hand' }))
        (Compare-CIPPDlpCompliancePolicy -TenantFilter 'contoso.com' -Template (New-HandTemplate)).State | Should -Be 'InSync'
    }

    It 'compares a SharePoint site by URL' {
        Set-LiveTenant -Policy (New-LivePolicy @{ ExchangeLocation = @(); ExchangeSenderMemberOf = @(); SharePointLocation = @('Finance'); ExtendedProperties = $script:SiteBindings }) -Rules @(New-LiveRule)
        $Template = New-HandTemplate
        $Template.PSObject.Properties.Remove('ExchangeLocation')
        $Template.PSObject.Properties.Remove('ExchangeSenderMemberOf')
        $Template | Add-Member -NotePropertyName SharePointLocation -NotePropertyValue @($script:SiteUrl)
        (Compare-CIPPDlpCompliancePolicy -TenantFilter 'contoso.com' -Template $Template).State | Should -Be 'InSync'
    }

    It 'reports a failed read as an error, not as a missing policy' {
        Mock New-ExoRequest { throw 'The remote server returned an error: (429)' }
        { Compare-CIPPDlpCompliancePolicy -TenantFilter 'contoso.com' -Template (New-HandTemplate) } | Should -Throw
    }

    It 'stops when the compliance request writes an error without throwing' {
        $ErrorActionPreference = 'Continue'
        Mock New-ExoRequest { Write-Error 'Failed to get the Compliance URL' }
        { Compare-CIPPDlpCompliancePolicy -TenantFilter 'contoso.com' -Template (New-HandTemplate) } | Should -Throw '*Failed to get the Compliance URL*'
    }
}

Describe 'DLP classic standard' {
    It 'keeps checking the other templates when one cannot be read' {
        Mock Get-CIPPAzDataTableEntity { @([pscustomobject]@{ JSON = '{"Name":"Broken DLP"}' }, [pscustomobject]@{ JSON = '{"Name":"Finance DLP"}' }) }
        Mock Compare-CIPPDlpCompliancePolicy { throw 'The remote server returned an error: (429)' } -ParameterFilter { $Template.Name -eq 'Broken DLP' }
        Mock Compare-CIPPDlpCompliancePolicy { [pscustomobject]@{ Name = 'Finance DLP'; State = 'InSync'; Differences = @(); Remediable = $false } } -ParameterFilter { $Template.Name -eq 'Finance DLP' }
        Mock Set-CIPPStandardsCompareField { $script:Reported = $CurrentValue }
        Invoke-CIPPStandardDlpCompliancePolicyTemplate -Tenant 'contoso.com' -Settings ([pscustomobject]@{ dlpCompliancePolicyTemplate = @('a', 'b'); report = $true })
        Should -Invoke Compare-CIPPDlpCompliancePolicy -Times 2 -Exactly
        @($script:Reported.NonCompliantPolicies).Name | Should -Be @('Broken DLP')
        @($script:Reported.NonCompliantPolicies).State | Should -Be @('Error')
    }
}
