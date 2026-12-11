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
        param($tenantid, $cmdlet, $cmdParams, [switch]$Compliance, $useSystemMailbox, [switch]$SkipTextReplacement)
    }
    function Write-LogMessage { param($headers, $API, $tenant, $message, $Sev, $LogData) }
    function Get-CippException { param($Exception) [pscustomobject]@{ NormalizedError = "$Exception" } }
    function Get-NormalizedError { param($Message) $Message }
    function Get-CippTable { param($tablename) @{} }
    function Add-CIPPAzDataTableEntity { param([switch]$Force, $Entity) $script:LastEntity = $Entity }
    function Get-CIPPAzDataTableEntity { param($Filter) }
    function Set-CIPPStandardsCompareField { param($FieldName, $CurrentValue, $ExpectedValue, $TenantFilter) }
    function Write-StandardsAlert { param($message, $object, $tenant, $standardName, $standardId) }
    function Get-Tenants { param($TenantFilter, [switch]$IncludeErrors) }
    function Get-CIPPTenantGroupVariables { param($CustomerId) @{} }
    function Get-CIPPSchemaExtensions { }
    function New-CIPPDbRequest { param($TenantFilter, $Type, $Fields) }
    function Test-CippAccess { param($Request, [switch]$TenantList) @('AllTenants') }

    $Core = Join-Path $RepoRoot 'Modules/CIPPCore/Public'
    foreach ($File in @(@(Get-ChildItem -Path $Core -Filter '*Dlp*.ps1').FullName; @('Format-CIPPCompliancePolicyParams.ps1', 'ConvertTo-CIPPComplianceSetParams.ps1', 'ConvertTo-CIPPSensitiveInformationType.ps1', 'Get-CippErrorStatusCode.ps1', 'Get-CIPPTextReplacement.ps1', 'TenantGroups/Merge-CIPPListVariableValue.ps1', 'ConvertTo-CIPPODataFilterValue.ps1', 'Get-CippBulkStatusCode.ps1') -replace '^', "$Core/")) {
        . $File
    }
    $Capture = Join-Path $RepoRoot 'Modules/CIPPHTTP/Public/Entrypoints/HTTP Functions/Security/Compliance-DLP/Invoke-AddDlpCompliancePolicyTemplate.ps1'
    . ([ScriptBlock]::Create("using namespace System.Net`n" + (Get-Content -LiteralPath $Capture -Raw)))
    $List = Join-Path $RepoRoot 'Modules/CIPPHTTP/Public/Entrypoints/HTTP Functions/Security/Compliance-DLP/Invoke-ListDlpCompliancePolicy.ps1'
    . ([ScriptBlock]::Create("using namespace System.Net`n" + (Get-Content -LiteralPath $List -Raw)))
    . (Join-Path $RepoRoot 'Modules/CIPPStandards/Public/Standards/Invoke-CIPPStandardDlpCompliancePolicyTemplate.ps1')
    . (Join-Path $RepoRoot 'Modules/CIPPCore/Public/ConvertTo-CIPPODataFilterValue.ps1')
    . (Join-Path $RepoRoot 'Modules/CIPPBaselines/Public/PrepareHooks/Get-CIPPBaselineDlpCompliancePolicyTemplateState.ps1')
    . (Join-Path $RepoRoot 'Modules/CIPPBaselines/Public/Executors/Invoke-CIPPBaselineDlpCompliancePolicyTemplate.ps1')
    $TemplateList = Join-Path $RepoRoot 'Modules/CIPPHTTP/Public/Entrypoints/HTTP Functions/Security/Compliance-DLP/Invoke-ListDlpCompliancePolicyTemplates.ps1'
    . ([ScriptBlock]::Create("using namespace System.Net`n" + (Get-Content -LiteralPath $TemplateList -Raw)))
    $Deploy = Join-Path $RepoRoot 'Modules/CIPPHTTP/Public/Entrypoints/HTTP Functions/Security/Compliance-DLP/Invoke-AddDlpCompliancePolicy.ps1'
    . ([ScriptBlock]::Create("using namespace System.Net`n" + (Get-Content -LiteralPath $Deploy -Raw)))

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
        Mock New-ExoRequest { $script:Sent.Add([pscustomobject]@{ Tenant = $tenantid; Cmdlet = $cmdlet; Params = $cmdParams; Skip = $SkipTextReplacement.IsPresent }) }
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
        $Template.RuleParams[0] | Add-Member -NotePropertyName NotifyUser -NotePropertyValue @('LastModifier')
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
        Set-LiveTenant -Policy (New-LivePolicy @{ Mode = 'Enable'; ExchangeLocation = @(); ExchangeSenderMemberOf = @(); SharePointLocation = @('Finance'); ExtendedProperties = $script:SiteBindings }) -Rules @(New-LiveRule)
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
        Set-LiveTenant -Policy (New-LivePolicy @{ Mode = 'Enable'; SharePointLocation = @('Finance'); ExtendedProperties = $script:SiteBindings }) -Rules @()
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
        $script:LivePolicy = New-LivePolicy @{ Mode = 'Enable'; SharePointLocation = @('Finance', 'Finance'); ExtendedProperties = $Bindings }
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
        Set-LiveTenant -Policy (New-LivePolicy) -Rules @(New-LiveRule @{ NotifyUser = @('LastModifier'); NotifyPolicyTipCustomText = 'Tip'; NotifyPolicyTipCustomTextTranslations = @('fr:Astuce'); ReportSeverityLevel = 'High' })
        $Template = New-HandTemplate
        $Template.RuleParams[0] | Add-Member -NotePropertyName NotifyUser -NotePropertyValue @('LastModifier')
        $Template.RuleParams[0] | Add-Member -NotePropertyName NotifyPolicyTipCustomText -NotePropertyValue 'Tip'
        $Template.RuleParams[0] | Add-Member -NotePropertyName NotifyPolicyTipCustomTextTranslations -NotePropertyValue @('fr:Astuce')
        Set-CIPPDlpCompliancePolicy -TenantFilter 'contoso.com' -Template $Template -APIName 'Test' | Should -BeLike 'Updated*'
        $Rule = Get-SentRule
        $Rule.Keys | Should -Not -Contain 'NotifyPolicyTipCustomText'
        $Rule.Keys | Should -Not -Contain 'NotifyPolicyTipCustomTextTranslations'
        $Rule.ReportSeverityLevel | Should -Be 'Low'
    }

    It 'sends a changed policy tip text when the rule has no translations, and fails when both changed' {
        Set-LiveTenant -Policy (New-LivePolicy) -Rules @(New-LiveRule @{ NotifyUser = @('LastModifier'); NotifyPolicyTipCustomText = 'TIP' })
        $Template = New-HandTemplate
        $Template.RuleParams[0] | Add-Member -NotePropertyName NotifyUser -NotePropertyValue @('LastModifier')
        $Template.RuleParams[0] | Add-Member -NotePropertyName NotifyPolicyTipCustomText -NotePropertyValue 'Tip'
        $null = Set-CIPPDlpCompliancePolicy -TenantFilter 'contoso.com' -Template $Template -APIName 'Test'
        $Rule = Get-SentRule
        $Rule.NotifyPolicyTipCustomText | Should -Be 'Tip'
        $Rule.Keys | Should -Not -Contain 'NotifyPolicyTipCustomTextTranslations'
        Set-LiveTenant -Policy (New-LivePolicy) -Rules @(New-LiveRule @{ NotifyUser = @('LastModifier'); NotifyPolicyTipCustomText = 'TIP'; NotifyPolicyTipCustomTextTranslations = @('fr:Astuce') })
        $Template.RuleParams[0] | Add-Member -NotePropertyName NotifyPolicyTipCustomTextTranslations -NotePropertyValue @('fr:Conseil')
        Set-CIPPDlpCompliancePolicy -TenantFilter 'contoso.com' -Template $Template -APIName 'Test' | Should -BeLike 'Failed*policy tip*'
    }

    It 'fails without clearing the translations when the tip text changed on a rule that has translations' {
        Set-LiveTenant -Policy (New-LivePolicy) -Rules @(New-LiveRule @{ NotifyUser = @('LastModifier'); NotifyPolicyTipCustomText = 'Old tip'; NotifyPolicyTipCustomTextTranslations = @('fr:Astuce'); ReportSeverityLevel = 'High' })
        $Template = New-HandTemplate
        $Template.RuleParams[0] | Add-Member -NotePropertyName NotifyUser -NotePropertyValue @('LastModifier')
        $Template.RuleParams[0] | Add-Member -NotePropertyName NotifyPolicyTipCustomText -NotePropertyValue 'New tip'
        Set-CIPPDlpCompliancePolicy -TenantFilter 'contoso.com' -Template $Template -APIName 'Test' | Should -BeLike 'Failed*policy tip*'
        $Rule = Get-SentRule
        foreach ($Key in @('NotifyPolicyTipCustomText', 'NotifyPolicyTipCustomTextTranslations')) { $Rule.Keys | Should -Not -Contain $Key }
    }

    It 'updates a rule whose template states one unchanged tip translation as plain text' {
        Set-LiveTenant -Policy (New-LivePolicy) -Rules @(New-LiveRule @{ NotifyUser = @('LastModifier'); NotifyPolicyTipCustomText = 'Tip'; NotifyPolicyTipCustomTextTranslations = @('fr:Astuce'); ReportSeverityLevel = 'High' })
        $Template = New-HandTemplate
        $Template.RuleParams[0] | Add-Member -NotePropertyName NotifyUser -NotePropertyValue @('LastModifier')
        $Template.RuleParams[0] | Add-Member -NotePropertyMembers @{ NotifyPolicyTipCustomText = 'Tip'; NotifyPolicyTipCustomTextTranslations = 'fr:Astuce' }
        Set-CIPPDlpCompliancePolicy -TenantFilter 'contoso.com' -Template $Template -APIName 'Test' | Should -BeLike 'Updated*'
        $Rule = Get-SentRule
        $Rule.ReportSeverityLevel | Should -Be 'Low'
        foreach ($Key in @('NotifyPolicyTipCustomText', 'NotifyPolicyTipCustomTextTranslations')) { $Rule.Keys | Should -Not -Contain $Key }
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
        Set-LiveTenant -Policy (New-LivePolicy) -Rules @(New-LiveRule @{ NotifyUser = @('LastModifier'); NotifyPolicyTipCustomText = 'Tip'; NotifyPolicyTipCustomTextTranslations = @('fr:Astuce'); ReportSeverityLevel = 'High' })
        $Template = New-HandTemplate
        $Template.RuleParams[0] | Add-Member -NotePropertyName NotifyUser -NotePropertyValue @('LastModifier')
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

    It 'sends a partial template notification action on create even when the template omits NotifyUser' {
        Set-LiveTenant -Policy $null -Rules @()
        $Template = New-HandTemplate
        $Template.RuleParams[0] | Add-Member -NotePropertyName NotifyAllowOverride -NotePropertyValue 'WithJustification'
        Set-CIPPDlpCompliancePolicy -TenantFilter 'contoso.com' -Template $Template -APIName 'Test' | Should -BeLike 'Created*'
        (Get-SentRule -Cmdlet 'New-DlpComplianceRule').NotifyAllowOverride | Should -Be @('WithJustification')
    }

    It 'compares and applies a partial template notification setting when neither side specifies NotifyUser' {
        Set-LiveTenant -Policy (New-LivePolicy) -Rules @(New-LiveRule)
        $Template = New-HandTemplate
        $Template.RuleParams[0] | Add-Member -NotePropertyName NotifyEmailCustomText -NotePropertyValue 'Contact IT'
        (Compare-CIPPDlpCompliancePolicy -TenantFilter 'contoso.com' -Template $Template).Differences.Field | Should -Be @('NotifyEmailCustomText')
        Set-CIPPDlpCompliancePolicy -TenantFilter 'contoso.com' -Template $Template -APIName 'Test' | Should -BeLike 'Updated*'
        (Get-SentRule).NotifyEmailCustomText | Should -Be 'Contact IT'
    }

    It 'never clears or removes anything the template does not state' {
        $Bindings = '{"DlpBindings":{"Inclusions":[{"Name":"https://contoso.sharepoint.com/sites/HR","DisplayName":"HR","Workload":2}],"Exclusions":[]}}'
        Set-LiveTenant -Policy (New-LivePolicy @{ Mode = 'Enable'; OneDriveLocation = @('All'); SharePointLocation = @('HR'); ExtendedProperties = $Bindings; Comment = 'by hand' }) -Rules @(
            (New-LiveRule @{ ReportSeverityLevel = 'High'; SubjectContainsWords = @('quarterly'); NotifyUser = @('LastModifier'); RedirectMessageTo = @('alerts@contoso.com'); EncryptRMSTemplate = 'Encrypt'; ExceptIfFromAddressContainsWords = @('payroll'); ExceptIfSenderDomainIs = @('contoso.com') }), (New-LiveRule @{ Name = 'Added by hand' }))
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
                IncidentReportContent = 'Severity'; NotifyAllowOverride = 'FalsePositive'; ReportSeverityLevel = 'High'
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
        Set-LiveTenant -Policy (New-LivePolicy) -Rules @(New-LiveRule @{ NotifyUser = @('LastModifier'); NotifyEmailCustomText = 'Contact IT' })
        $Template = New-HandTemplate
        $Template.RuleParams[0] | Add-Member -NotePropertyName NotifyUser -NotePropertyValue @('LastModifier')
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

Describe 'DLP complete capture' {
    BeforeAll {
        function Invoke-ListedCapture {
            $Listed = Invoke-ListDlpCompliancePolicy -Request ([pscustomobject]@{ Query = @{ tenantFilter = 'contoso.com' } }) -TriggerMetadata $null
            $Body = $Listed.Body[0]
            $Body | Add-Member -NotePropertyName tenantFilter -NotePropertyValue 'contoso.com'
            $Response = Invoke-Capture -Body $Body
            [pscustomobject]@{ Response = $Response; Saved = $script:LastEntity.JSON | ConvertFrom-Json }
        }
    }

    It 'marks a template captured whole from a live policy as complete and says so' {
        Set-LiveTenant -Policy (New-LivePolicy @{ PolicyConstraints = '{"AdministrativeUnit":[]}'; Locations = '[]'; EnforcementPlanes = $null; TeamsLocation = @() }) -Rules @(New-LiveRule @{ EnforcePortalAccess = $true; StopPolicyProcessing = $false; AlertProperties = @() })
        $Capture = Invoke-ListedCapture
        $Capture.Response.StatusCode | Should -Be 200
        (ConvertFrom-CIPPDlpTemplateEntity -Entity $script:LastEntity).CompleteSnapshot | Should -BeTrue
        $Capture.Response.Body.Results | Should -BeLike '*complete copy*clears settings and removes locations*'
    }

    It 'captures the current tenant policy and rules instead of stale values posted by the browser' {
        Set-LiveTenant -Policy (New-LivePolicy @{ OneDriveLocation = 'All' }) -Rules @(New-LiveRule)
        $Body = @{
            tenantFilter = 'contoso.com'; Name = 'Finance DLP'; ExchangeLocation = 'All'; AssociatedRules = @()
        }
        (Invoke-Capture -Body $Body).Body.Results | Should -BeLike '*complete copy*'
        $Saved = $script:LastEntity.JSON | ConvertFrom-Json
        $Saved.OneDriveLocation | Should -Be 'All'
        $Saved.RuleParams.Name | Should -Be 'Finance Rule'
        Should -Invoke New-ExoRequest -Exactly -Times 1 -ParameterFilter {
            $tenantid -eq 'contoso.com' -and $cmdlet -eq 'Get-DlpComplianceRule' -and $cmdParams.Policy -eq 'Finance DLP'
        }
    }

    It 'stores a posted list row without a source tenant as partial' {
        (Invoke-Capture -Body @{ Name = 'Finance DLP'; ExchangeLocation = 'All'; AssociatedRules = @() }).Body.Results | Should -BeLike '*partial copy*'
        $script:LastEntity.Keys | Should -Not -Contain 'CompleteSnapshotHash'
        (ConvertFrom-CIPPDlpTemplateEntity -Entity $script:LastEntity).CompleteSnapshot | Should -BeNullOrEmpty
    }

    It 'fails the capture if the tenant rule read fails' {
        Set-LiveTenant -Policy (New-LivePolicy) -Rules @()
        Mock New-ExoRequest { throw 'Rule read failed' } -ParameterFilter { $cmdlet -eq 'Get-DlpComplianceRule' }
        $Response = Invoke-Capture -Body @{ tenantFilter = 'contoso.com'; Name = 'Finance DLP'; AssociatedRules = @() }
        $Response.StatusCode | Should -Be 500
        $script:LastEntity | Should -BeNullOrEmpty
    }

    It 'marks a capture of a policy without rules as complete' {
        Set-LiveTenant -Policy (New-LivePolicy) -Rules @()
        $null = Invoke-ListedCapture
        (ConvertFrom-CIPPDlpTemplateEntity -Entity $script:LastEntity).CompleteSnapshot | Should -BeTrue
    }

    It 'does not mark a capture complete when the policy has <Field>, and names it in the answer' -ForEach @(
        @{ Field = 'ExchangeAdaptiveScopes'; Value = @('Finance scope') }
        @{ Field = 'PolicyRBACScopes'; Value = @('6d1a-au') }
        @{ Field = 'PolicyConstraints'; Value = '{"AdministrativeUnit":["6d1a-au"]}' }
        @{ Field = 'EnforcementPlanes'; Value = @('CopilotExperiences') }
        @{ Field = 'Locations'; Value = '[{"Workload":"Applications","Location":"Copilot"}]' }
        @{ Field = 'TeamsLocation'; Value = @('Adele Vance') }
        @{ Field = 'EndpointDlpLocation'; Value = @('Adele Vance') }
        @{ Field = 'OnPremisesScannerDlpLocation'; Value = @('All') }
        @{ Field = 'ThirdPartyAppDlpLocation'; Value = @('All') }
        @{ Field = 'PowerBIDlpLocation'; Value = @('All') }
        @{ Field = 'ExchangeSender'; Value = @('adele@contoso.com') }
        @{ Field = 'AutoEnableAfter'; Value = '2027-01-15T00:00:00Z' }
        @{ Field = 'PolicyCategory'; Value = 'ApplicableToAI' }
        @{ Field = 'LocationInclusions'; Value = @('All') }
        @{ Field = 'LocationExclusions'; Value = @('Finance') }
        @{ Field = 'Mode'; Value = 'PendingDistribution' }
        @{ Field = 'SharePointLocation'; Value = @('Finance') }
        @{ Field = 'OneDriveLocation'; Value = @('Adele Vance') }
        @{ Field = 'OneDriveLocationException'; Value = @('Adele Vance') }
        @{ Field = 'SettingMicrosoftAddsLater'; Value = 'on' }
    ) {
        Set-LiveTenant -Policy (New-LivePolicy @{ $Field = $Value }) -Rules @(New-LiveRule)
        $Capture = Invoke-ListedCapture
        $Capture.Response.StatusCode | Should -Be 200
        $script:LastEntity.Keys | Should -Not -Contain 'CompleteSnapshotHash'
        (ConvertFrom-CIPPDlpTemplateEntity -Entity $script:LastEntity).CompleteSnapshot | Should -BeNullOrEmpty
        $Capture.Response.Body.Results | Should -BeLike "*partial copy*policy: $Field*never clears or removes anything*"
    }

    It 'does not mark a capture complete when a rule has <Field>, and names the rule and the setting' -ForEach @(
        @{ Field = 'StopPolicyProcessing'; Value = $true }
        @{ Field = 'AlertProperties'; Value = @([pscustomobject]@{ _key = 'AggregationType'; _value = 'None' }) }
        @{ Field = 'EnforcePortalAccess'; Value = $false }
        @{ Field = 'RestrictAccess'; Value = @(, @([pscustomobject]@{ _key = 'setting'; _value = 'UploadText' }, [pscustomobject]@{ _key = 'value'; _value = 'Block' })) }
        @{ Field = 'BlockUsers'; Value = @('adele@contoso.com') }
        @{ Field = 'EndpointDlpBrowserRestrictions'; Value = @(, @([pscustomobject]@{ _key = 'Setting'; _value = 'Print' }, [pscustomobject]@{ _key = 'Value'; _value = 'Block' })) }
        @{ Field = 'TriggerPowerAutomateFlow'; Value = 'flow-1' }
    ) {
        Set-LiveTenant -Policy (New-LivePolicy) -Rules @(New-LiveRule @{ $Field = $Value })
        $Capture = Invoke-ListedCapture
        $script:LastEntity.Keys | Should -Not -Contain 'CompleteSnapshotHash'
        (ConvertFrom-CIPPDlpTemplateEntity -Entity $script:LastEntity).CompleteSnapshot | Should -BeNullOrEmpty
        $Capture.Response.Body.Results | Should -BeLike "*partial copy*rule 'Finance Rule': $Field*"
    }

    It 'does not mark a capture complete when a rule uses a trainable classifier' {
        $Classifier = @(, @(
                [pscustomobject]@{ _key = 'name'; _value = 'Source code' },
                [pscustomobject]@{ _key = 'mincount'; _value = '1' },
                [pscustomobject]@{ _key = 'classifiertype'; _value = 'MLModel' }))
        Set-LiveTenant -Policy (New-LivePolicy) -Rules @(New-LiveRule @{ ContentContainsSensitiveInformation = $Classifier })
        $Capture = Invoke-ListedCapture
        $script:LastEntity.Keys | Should -Not -Contain 'CompleteSnapshotHash'
        (ConvertFrom-CIPPDlpTemplateEntity -Entity $script:LastEntity).CompleteSnapshot | Should -BeNullOrEmpty
        $Capture.Response.Body.Results | Should -BeLike "*partial copy*rule 'Finance Rule': ContentContainsSensitiveInformation (classifier MLModel)*"
    }

    It 'does not mark a capture complete when a rule uses a trainable classifier inside a group of conditions' {
        $Grouped = @(, @(
                [pscustomobject]@{ _key = 'groups'; _value = @(, @(
                            [pscustomobject]@{ _key = 'name'; _value = 'Default' },
                            [pscustomobject]@{ _key = 'operator'; _value = 'Or' },
                            [pscustomobject]@{ _key = 'classifiers'; _value = @(, @(
                                        [pscustomobject]@{ _key = 'id'; _value = 'c6b1c9a0-0000-4000-8000-000000000001' },
                                        [pscustomobject]@{ _key = 'name'; _value = 'Source code' })) })) },
                [pscustomobject]@{ _key = 'operator'; _value = 'And' }))
        Set-LiveTenant -Policy (New-LivePolicy) -Rules @(New-LiveRule @{ ContentContainsSensitiveInformation = $Grouped })
        $Capture = Invoke-ListedCapture
        $script:LastEntity.Keys | Should -Not -Contain 'CompleteSnapshotHash'
        (ConvertFrom-CIPPDlpTemplateEntity -Entity $script:LastEntity).CompleteSnapshot | Should -BeNullOrEmpty
        $Capture.Response.Body.Results | Should -BeLike "*It is a partial copy, because CIPP does not copy these completely: rule 'Finance Rule': ContentContainsSensitiveInformation (classifiers). Deploying it*"
    }

    It 'does not mark a capture complete when an advanced rule uses a trainable classifier, and does when its types are all sensitive information types' {
        $Advanced = '{"Version":"1.0","Condition":{"Operator":"And","SubConditions":[{"ConditionName":"ContentContainsSensitiveInformation","Value":[{"Groups":[{"Name":"Default","Operator":"Or","Sensitivetypes":[{"Name":"Credit Card Number","Minconfidence":85,"Classifiertype":"Content"},{"Name":"Source code","Classifiertype":"MLModel"}]}]}]}]}}'
        Set-LiveTenant -Policy (New-LivePolicy) -Rules @(New-LiveRule @{ IsAdvancedRule = $true; AdvancedRule = $Advanced; ContentContainsSensitiveInformation = $null })
        $Capture = Invoke-ListedCapture
        $script:LastEntity.Keys | Should -Not -Contain 'CompleteSnapshotHash'
        (ConvertFrom-CIPPDlpTemplateEntity -Entity $script:LastEntity).CompleteSnapshot | Should -BeNullOrEmpty
        $Capture.Response.Body.Results | Should -BeLike "*partial copy*rule 'Finance Rule': AdvancedRule (classifier MLModel)*"

        Set-LiveTenant -Policy (New-LivePolicy) -Rules @(New-LiveRule @{ IsAdvancedRule = $true; AdvancedRule = $Advanced.Replace('"MLModel"', '"Content"'); ContentContainsSensitiveInformation = $null })
        $null = Invoke-ListedCapture
        (ConvertFrom-CIPPDlpTemplateEntity -Entity $script:LastEntity).CompleteSnapshot | Should -BeTrue
        $script:LastEntity.JSON | Should -BeLike '*Source code*'
    }

    It 'does not keep a completeness marker sent with a template through the API, as JSON or as a template body' {
        (Invoke-Capture -Body @{ PowerShellCommand = '{"Name":"Finance DLP","CompleteSnapshot":true,"RuleParams":[{"Name":"Finance Rule","BlockAccess":true}]}' }).StatusCode | Should -Be 200
        $script:LastEntity.Keys | Should -Not -Contain 'CompleteSnapshotHash'
        (ConvertFrom-CIPPDlpTemplateEntity -Entity $script:LastEntity).CompleteSnapshot | Should -BeNullOrEmpty
        (Invoke-Capture -Body ([pscustomobject]@{ Name = 'Finance DLP'; CompleteSnapshot = $true; RuleParams = @([pscustomobject]@{ Name = 'Finance Rule'; BlockAccess = $true }) })).StatusCode | Should -Be 200
        $script:LastEntity.Keys | Should -Not -Contain 'CompleteSnapshotHash'
        (ConvertFrom-CIPPDlpTemplateEntity -Entity $script:LastEntity).CompleteSnapshot | Should -BeNullOrEmpty
        (Invoke-Capture -Body ([pscustomobject]@{ Name = 'Finance DLP'; CompleteSnapshot = $true; AssociatedRules = @(); RuleParams = @() })).Body.Results | Should -Not -BeLike '*complete copy*'
        $script:LastEntity.Keys | Should -Not -Contain 'CompleteSnapshotHash'
        (ConvertFrom-CIPPDlpTemplateEntity -Entity $script:LastEntity).CompleteSnapshot | Should -BeNullOrEmpty
    }
}

Describe 'DLP exact repair from a complete template' {
    BeforeAll {
        function Get-CompleteTemplate {
            $Template = New-HandTemplate
            $Template | Add-Member -NotePropertyName CompleteSnapshot -NotePropertyValue $true
            $Template
        }
    }

    It 'clears rule settings the template does not have' {
        Set-LiveTenant -Policy (New-LivePolicy) -Rules @(New-LiveRule @{
                RedirectMessageTo = @('alerts@contoso.com'); EncryptRMSTemplate = 'Encrypt'; Quarantine = $true
                GenerateIncidentReport = @('alerts@contoso.com'); IncidentReportContent = 'Severity, RulesMatched'; SubjectContainsWords = @('quarterly')
                Comment = 'by hand'; ReportSeverityLevel = 'High'; HeaderContainsWords = @([pscustomobject]@{ _key = 'X-Contoso'; _value = @('secret') })
                FromMemberOf = @('finance@contoso.com'); DocumentIsPasswordProtected = $true
            })
        Mock New-ExoRequest { @(New-LiveRule) } -ParameterFilter { $cmdlet -eq 'Get-DlpComplianceRule' -and $cmdParams.Identity -eq 'Finance Rule' }
        Set-CIPPDlpCompliancePolicy -TenantFilter 'contoso.com' -Template (Get-CompleteTemplate) -APIName 'Test' | Should -BeLike 'Updated*'
        $Rule = Get-SentRule
        foreach ($Key in @('RedirectMessageTo', 'EncryptRMSTemplate', 'GenerateIncidentReport', 'SubjectContainsWords', 'Comment', 'HeaderContainsWords', 'Quarantine', 'FromMemberOf', 'DocumentIsPasswordProtected')) {
            $Rule.ContainsKey($Key) | Should -BeTrue -Because $Key
            $null -eq $Rule[$Key] | Should -BeTrue -Because $Key
        }
        $Rule.Keys | Should -Not -Contain 'IncidentReportContent'
        $Rule.ReportSeverityLevel | Should -Be 'Low'
        $Rule.BlockAccess | Should -BeTrue
        @($Rule.ContentContainsSensitiveInformation)[0].Name | Should -Be 'Credit Card Number'
    }

    It 'refuses to clear a recipient condition when the captured rule has no condition to restate' {
        Set-LiveTenant -Policy (New-LivePolicy) -Rules @(New-LiveRule @{ ContentContainsSensitiveInformation = $null })
        $Body = @{ tenantFilter = 'contoso.com'; Name = 'Finance DLP'; AssociatedRules = @() }
        (Invoke-Capture -Body $Body).Body.Results | Should -BeLike '*complete copy*'
        $Template = ConvertFrom-CIPPDlpTemplateEntity -Entity $script:LastEntity
        Set-LiveTenant -Policy (New-LivePolicy) -Rules @(New-LiveRule @{
                ContentContainsSensitiveInformation = $null
                FromMemberOf = @('finance@contoso.com')
                SubjectContainsWords = @('added by hand')
            })
        Set-CIPPDlpCompliancePolicy -TenantFilter 'contoso.com' -Template $Template -APIName 'Test' | Should -BeLike "*Nothing was written*FromMemberOf*another condition*"
        $script:Sent.Count | Should -Be 0
    }

    It 'clears the attachment setting with true, the value Microsoft keeps, while the notification stays on' {
        $Template = Get-CompleteTemplate
        $Template.RuleParams[0] | Add-Member -NotePropertyName NotifyUser -NotePropertyValue @('Owner')
        Set-LiveTenant -Policy (New-LivePolicy) -Rules @(New-LiveRule @{ NotifyUser = @('Owner'); NotifyEmailExchangeIncludeAttachment = $false })
        (Compare-CIPPDlpCompliancePolicy -TenantFilter 'contoso.com' -Template $Template).Differences.Field | Should -Be @('NotifyEmailExchangeIncludeAttachment')
        $null = Set-CIPPDlpCompliancePolicy -TenantFilter 'contoso.com' -Template $Template -APIName 'Test'
        (Get-SentRule).NotifyEmailExchangeIncludeAttachment | Should -BeTrue
    }

    It 'grades the incident report content Microsoft fills in as unset' {
        $Template = Get-CompleteTemplate
        $Template.RuleParams[0] | Add-Member -NotePropertyName GenerateIncidentReport -NotePropertyValue @('alerts@contoso.com')
        Set-LiveTenant -Policy (New-LivePolicy) -Rules @(New-LiveRule @{ GenerateIncidentReport = @('alerts@contoso.com'); IncidentReportContent = 'Default' })
        (Compare-CIPPDlpCompliancePolicy -TenantFilter 'contoso.com' -Template $Template).State | Should -Be 'InSync'
        $script:LiveRules[0] = New-LiveRule @{ GenerateIncidentReport = @('alerts@contoso.com'); IncidentReportContent = 'Severity, RulesMatched' }
        (Compare-CIPPDlpCompliancePolicy -TenantFilter 'contoso.com' -Template $Template).Differences.Field | Should -Be @('IncidentReportContent')
        $null = Set-CIPPDlpCompliancePolicy -TenantFilter 'contoso.com' -Template $Template -APIName 'Test'
        $Rule = Get-SentRule
        $Rule.ContainsKey('IncidentReportContent') | Should -BeTrue
        $Rule.IncidentReportContent | Should -BeNullOrEmpty
    }

    It 'turns off notifications the template does not have without sending the settings that depend on them' {
        Set-LiveTenant -Policy (New-LivePolicy) -Rules @(New-LiveRule @{
                NotifyUser = @('Owner'); NotifyUserType = 'Email'; NotifyEmailOnedriveRemediationActions = 'Delete'; NotifyPolicyTipDisplayOption = 'Dialog'
                NotifyOverrideRequirements = 'WithAcknowledgement'; NotifyEmailExchangeIncludeAttachment = $false; NotifyEmailCustomText = 'Contact IT'
            })
        $Comparison = Compare-CIPPDlpCompliancePolicy -TenantFilter 'contoso.com' -Template (Get-CompleteTemplate)
        $Comparison.Differences.Field | Should -Be @('NotifyUser')
        $Comparison.Remediable | Should -BeTrue
        $null = Set-CIPPDlpCompliancePolicy -TenantFilter 'contoso.com' -Template (Get-CompleteTemplate) -APIName 'Test'
        $Rule = Get-SentRule
        $Rule.ContainsKey('NotifyUser') | Should -BeTrue
        $Rule.NotifyUser | Should -BeNullOrEmpty
        foreach ($Key in @('NotifyUserType', 'NotifyEmailOnedriveRemediationActions', 'NotifyPolicyTipDisplayOption', 'NotifyOverrideRequirements', 'NotifyEmailExchangeIncludeAttachment', 'NotifyEmailCustomText')) {
            $Rule.Keys | Should -Not -Contain $Key
        }
    }

    It 'resets a notification setting the template does not have while the notification stays on' {
        $Template = Get-CompleteTemplate
        $Template.RuleParams[0] | Add-Member -NotePropertyName NotifyUser -NotePropertyValue @('Owner')
        Set-LiveTenant -Policy (New-LivePolicy) -Rules @(New-LiveRule @{ NotifyUser = @('Owner'); NotifyUserType = 'Email'; NotifyPolicyTipDisplayOption = 'Dialog' })
        @((Compare-CIPPDlpCompliancePolicy -TenantFilter 'contoso.com' -Template $Template).Differences.Field | Sort-Object) | Should -Be @('NotifyPolicyTipDisplayOption', 'NotifyUserType')
        $null = Set-CIPPDlpCompliancePolicy -TenantFilter 'contoso.com' -Template $Template -APIName 'Test'
        $Rule = Get-SentRule
        foreach ($Key in @('NotifyUserType', 'NotifyPolicyTipDisplayOption')) {
            $Rule.ContainsKey($Key) | Should -BeTrue -Because $Key
            $null -eq $Rule[$Key] | Should -BeTrue -Because $Key
        }
    }

    It 'turns off a block the template does not have without sending or reporting its scope' {
        $Template = Get-CompleteTemplate
        $Template.RuleParams[0].BlockAccess = $false
        Set-LiveTenant -Policy (New-LivePolicy) -Rules @(New-LiveRule @{ BlockAccess = $true; BlockAccessScope = 'PerUser' })
        (Compare-CIPPDlpCompliancePolicy -TenantFilter 'contoso.com' -Template $Template).Differences.Field | Should -Be @('BlockAccess')
        $null = Set-CIPPDlpCompliancePolicy -TenantFilter 'contoso.com' -Template $Template -APIName 'Test'
        $Rule = Get-SentRule
        $Rule.BlockAccess | Should -BeFalse
        $Rule.Keys | Should -Not -Contain 'BlockAccessScope'
    }

    It 'clears a policy comment and sender groups the template does not have and removes its locations' {
        Set-LiveTenant -Policy (New-LivePolicy @{ OneDriveLocation = @('All'); Comment = 'added by hand'; ExchangeSenderMemberOfException = @('legal@contoso.com') }) -Rules @()
        $Template = [pscustomobject]@{ Name = 'Finance DLP'; Mode = 'TestWithoutNotifications'; OneDriveLocation = 'All'; RuleParams = @(); CompleteSnapshot = $true }
        $Comparison = Compare-CIPPDlpCompliancePolicy -TenantFilter 'contoso.com' -Template $Template
        @($Comparison.Differences.Field | Sort-Object) | Should -Be @('Comment', 'ExchangeLocation', 'ExchangeSenderMemberOf', 'ExchangeSenderMemberOfException')
        $Comparison.Remediable | Should -BeTrue
        $null = Set-CIPPDlpCompliancePolicy -TenantFilter 'contoso.com' -Template $Template -APIName 'Test'
        $Set = $script:Sent.Where({ $_.Cmdlet -eq 'Set-DlpCompliancePolicy' })[0].Params
        @($Set.RemoveExchangeLocation) | Should -Be @('All')
        $Set.Keys | Should -Not -Contain 'AddOneDriveLocation'
        $Set.Keys | Should -Not -Contain 'RemoveOneDriveLocation'
        $Set.Keys | Should -Not -Contain 'Mode'
        foreach ($Key in @('ExchangeSenderMemberOf', 'ExchangeSenderMemberOfException', 'Comment')) {
            $Set.ContainsKey($Key) | Should -BeTrue -Because $Key
            $Set[$Key] | Should -BeNullOrEmpty -Because $Key
        }
    }

    It 'moves SharePoint between all sites and the template sites in one call' {
        $AllBindings = '{"DlpBindings":{"Inclusions":[{"Name":"All","DisplayName":"All","Workload":2}],"Exclusions":[]}}'
        Set-LiveTenant -Policy (New-LivePolicy @{ ExchangeLocation = @(); ExchangeSenderMemberOf = @(); SharePointLocation = @('All'); ExtendedProperties = $AllBindings }) -Rules @()
        $Template = [pscustomobject]@{ Name = 'Finance DLP'; Mode = 'TestWithoutNotifications'; SharePointLocation = @($script:SiteUrl); RuleParams = @(); CompleteSnapshot = $true }
        $null = Set-CIPPDlpCompliancePolicy -TenantFilter 'contoso.com' -Template $Template -APIName 'Test'
        $script:Sent.Where({ $_.Cmdlet -eq 'Set-DlpCompliancePolicy' }).Count | Should -Be 1
        $Set = $script:Sent.Where({ $_.Cmdlet -eq 'Set-DlpCompliancePolicy' })[0].Params
        @($Set.AddSharePointLocation) | Should -Be @($script:SiteUrl)
        @($Set.RemoveSharePointLocation) | Should -Be @('All')

        Set-LiveTenant -Policy (New-LivePolicy @{ ExchangeLocation = @(); ExchangeSenderMemberOf = @(); SharePointLocation = @('Finance'); ExtendedProperties = $script:SiteBindings }) -Rules @()
        $Template.SharePointLocation = 'All'
        $null = Set-CIPPDlpCompliancePolicy -TenantFilter 'contoso.com' -Template $Template -APIName 'Test'
        $script:Sent.Where({ $_.Cmdlet -eq 'Set-DlpCompliancePolicy' }).Count | Should -Be 1
        $Set = $script:Sent.Where({ $_.Cmdlet -eq 'Set-DlpCompliancePolicy' })[0].Params
        @($Set.AddSharePointLocation) | Should -Be @('All')
        @($Set.RemoveSharePointLocation) | Should -Be @($script:SiteUrl)
    }

    It 'removes only SharePoint sites outside the template' {
        $OldSite = 'https://contoso.sharepoint.com/sites/HR'
        $OtherSite = 'https://contoso.sharepoint.com/sites/Operations'
        $Bindings = '{"DlpBindings":{"Inclusions":[{"Name":"https://contoso.sharepoint.com/sites/Finance","Workload":2},{"Name":"https://contoso.sharepoint.com/sites/HR","Workload":2}],"Exclusions":[]}}'
        Set-LiveTenant -Policy (New-LivePolicy @{ SharePointLocation = @('Finance', 'HR'); ExtendedProperties = $Bindings }) -Rules @()
        $Template = Get-CompleteTemplate
        $Template | Add-Member -NotePropertyName SharePointLocation -NotePropertyValue @($script:SiteUrl, $OtherSite)
        $Template.RuleParams = @()
        $null = Set-CIPPDlpCompliancePolicy -TenantFilter 'contoso.com' -Template $Template -APIName 'Test'
        $Set = $script:Sent.Where({ $_.Cmdlet -eq 'Set-DlpCompliancePolicy' })[0].Params
        @($Set.AddSharePointLocation) | Should -Be @($OtherSite)
        @($Set.RemoveSharePointLocation) | Should -Be @($OldSite)
    }

    It 'repairs the template rules first, leaves a rule added by hand in place and reports it' {
        Set-LiveTenant -Policy (New-LivePolicy) -Rules @((New-LiveRule @{ ReportSeverityLevel = 'High' }), (New-LiveRule @{ Name = 'Added by hand' }))
        $Result = Set-CIPPDlpCompliancePolicy -TenantFilter 'contoso.com' -Template (Get-CompleteTemplate) -APIName 'Test'
        $Result | Should -BeLike "Failed*updated rule 'Finance Rule'*rule 'Added by hand' is not in the template and was left in place*"
        $script:Sent.Where({ $_.Cmdlet -eq 'Set-DlpComplianceRule' }).Params.Identity | Should -Be @('Finance Rule')
        $script:Sent.Where({ $_.Cmdlet -like 'Remove-*' }).Count | Should -Be 0
    }

    It 'reports a rule added by hand as present where the template has none, which the deploy cannot fix' {
        Set-LiveTenant -Policy (New-LivePolicy) -Rules @((New-LiveRule), (New-LiveRule @{ Name = 'Added by hand' }))
        $Result = Compare-CIPPDlpCompliancePolicy -TenantFilter 'contoso.com' -Template (Get-CompleteTemplate)
        $Result.State | Should -Be 'Drift'
        $Result.Differences.Scope | Should -Be @("Rule 'Added by hand'")
        $Result.Differences.Field | Should -Be @('(entire rule)')
        $Result.Differences.Expected | Should -Be @('absent')
        $Result.Differences.Current | Should -Be @('present')
        $Result.Remediable | Should -BeFalse
        Set-CIPPDlpCompliancePolicy -TenantFilter 'contoso.com' -Template (Get-CompleteTemplate) -APIName 'Test' | Should -BeLike "Failed*nothing was written*'Added by hand' is not in the template and was left in place*"
        $script:Sent.Count | Should -Be 0
    }

    It 'ignores a rule Microsoft is still deleting, in the check and in the repair' {
        Set-LiveTenant -Policy (New-LivePolicy) -Rules @((New-LiveRule), (New-LiveRule @{ Name = 'Removed by hand'; Mode = 'PendingDeletion' }))
        (Compare-CIPPDlpCompliancePolicy -TenantFilter 'contoso.com' -Template (Get-CompleteTemplate)).State | Should -Be 'InSync'
        Set-CIPPDlpCompliancePolicy -TenantFilter 'contoso.com' -Template (Get-CompleteTemplate) -APIName 'Test' | Should -BeLike '*already has everything the template sets*'
        $script:Sent.Count | Should -Be 0
    }

    It 'leaves a rule Microsoft is still deleting out of a capture' {
        Set-LiveTenant -Policy (New-LivePolicy) -Rules @((New-LiveRule), (New-LiveRule @{ Name = 'Removed by hand'; Mode = 'PendingDeletion' }))
        (Invoke-Capture -Body @{ tenantFilter = 'contoso.com'; Name = 'Finance DLP'; AssociatedRules = @() }).Body.Results | Should -BeLike '*complete copy*'
        @(($script:LastEntity.JSON | ConvertFrom-Json).RuleParams).Name | Should -Be @('Finance Rule')
    }

    It 'reports a template rule Microsoft is still deleting as pending deletion, which the <Kind> template cannot fix, and writes nothing' -ForEach @(
        @{ Kind = 'complete'; Complete = $true }
        @{ Kind = 'partial'; Complete = $false }
    ) {
        $Template = if ($Complete) { Get-CompleteTemplate } else { New-HandTemplate }
        Set-LiveTenant -Policy (New-LivePolicy) -Rules @(New-LiveRule @{ Mode = 'PendingDeletion' })
        $Result = Compare-CIPPDlpCompliancePolicy -TenantFilter 'contoso.com' -Template $Template
        $Result.State | Should -Be 'Drift'
        @($Result.Differences).Count | Should -Be 1
        $Result.Differences[0].Scope | Should -Be "Rule 'Finance Rule'"
        $Result.Differences[0].Field | Should -Be '(entire rule)'
        $Result.Differences[0].Expected | Should -Be 'present'
        $Result.Differences[0].Current | Should -Be 'PendingDeletion'
        $Result.Remediable | Should -BeFalse
        $Deploy = Set-CIPPDlpCompliancePolicy -TenantFilter 'contoso.com' -Template $Template -APIName 'Test'
        $Deploy | Should -BeLike "Could not deploy*Nothing was written: rule 'Finance Rule' is pending deletion in contoso.com*"
        $Deploy | Should -Not -BeLike '*already has everything*'
        $script:Sent.Count | Should -Be 0

        $script:LivePolicy = New-LivePolicy @{ Mode = 'Enable' }
        (Compare-CIPPDlpCompliancePolicy -TenantFilter 'contoso.com' -Template $Template).Remediable | Should -BeTrue
        Set-CIPPDlpCompliancePolicy -TenantFilter 'contoso.com' -Template $Template -APIName 'Test' | Should -BeLike "Could not deploy*Nothing was written: rule 'Finance Rule' is pending deletion*"
        $script:Sent.Count | Should -Be 0
    }

    It 'fails the baseline row for a template rule Microsoft is still deleting and writes nothing' {
        Set-LiveTenant -Policy (New-LivePolicy) -Rules @(New-LiveRule)
        (Invoke-Capture -Body @{ tenantFilter = 'contoso.com'; Name = 'Finance DLP'; AssociatedRules = @() }).Body.Results | Should -BeLike '*complete copy*'
        $script:StoredRow = [pscustomobject]$script:LastEntity
        Mock Get-CIPPAzDataTableEntity { $script:StoredRow }
        Set-LiveTenant -Policy (New-LivePolicy) -Rules @(New-LiveRule @{ Mode = 'PendingDeletion' })
        $Prepared = Get-CIPPBaselineDlpCompliancePolicyTemplateState -Item ([pscustomobject]@{ Variables = [pscustomobject]@{ dlpCompliancePolicyTemplate = 'row-1' } }) -TenantFilter 'contoso.com'
        @($Prepared.Current.nonCompliantDlpPolicies).Count | Should -Be 1
        $Prepared.Current.nonCompliantDlpPolicies[0].State | Should -Be 'Drift'
        @($Prepared.Current.nonCompliantDlpPolicies[0].Fields) | Should -Be @("Rule 'Finance Rule'/(entire rule)")
        @($Prepared.Current.remediableTemplates).Count | Should -Be 0
        { Invoke-CIPPBaselineDlpCompliancePolicyTemplate -Remediate $true -TenantFilter 'contoso.com' -Current $Prepared.Current } | Should -Throw "*cannot fix*Rule 'Finance Rule'/(entire rule)*"
        $script:Sent.Count | Should -Be 0
    }

    It 'says nothing was written and then what failed when only a rule added by hand stands in the way' {
        Set-LiveTenant -Policy (New-LivePolicy) -Rules @((New-LiveRule), (New-LiveRule @{ Name = 'Added by hand' }))
        Set-CIPPDlpCompliancePolicy -TenantFilter 'contoso.com' -Template (Get-CompleteTemplate) -APIName 'Test' | Should -Be "Failed to deploy all DLP rules. Nothing was written to DLP compliance policy 'Finance DLP' in contoso.com. Rules: rule 'Added by hand' is not in the template and was left in place."
        $script:Sent.Count | Should -Be 0
    }

    It 'compares every setting of a complete template from both sides and grades its own policy Compliant' {
        Set-LiveTenant -Policy (New-LivePolicy) -Rules @(New-LiveRule)
        (Compare-CIPPDlpCompliancePolicy -TenantFilter 'contoso.com' -Template (Get-CompleteTemplate)).State | Should -Be 'InSync'
        $script:LiveRules[0] = New-LiveRule @{ ExceptIfSenderDomainIs = @('contoso.com'); Quarantine = $true }
        $script:LivePolicy = New-LivePolicy @{ OneDriveSharedBy = @('adele@contoso.com') }
        $Result = Compare-CIPPDlpCompliancePolicy -TenantFilter 'contoso.com' -Template (Get-CompleteTemplate)
        @($Result.Differences.Field | Sort-Object) | Should -Be @('ExceptIfSenderDomainIs', 'OneDriveSharedBy', 'Quarantine')
        $Result.Remediable | Should -BeTrue
        (Compare-CIPPDlpCompliancePolicy -TenantFilter 'contoso.com' -Template (New-HandTemplate)).State | Should -Be 'InSync'
    }

    It 'does not clear flat conditions when the template rule uses advanced conditions' {
        $Template = Get-CompleteTemplate
        $Template.RuleParams[0] | Add-Member -NotePropertyName AdvancedRule -NotePropertyValue '{"Version":"1.0"}'
        Set-LiveTenant -Policy (New-LivePolicy) -Rules @(New-LiveRule @{ DocumentIsPasswordProtected = $true; SubjectContainsWords = @('quarterly') })
        $null = Set-CIPPDlpCompliancePolicy -TenantFilter 'contoso.com' -Template $Template -APIName 'Test'
        $Rule = Get-SentRule
        $Rule.AdvancedRule | Should -Be '{"Version":"1.0"}'
        foreach ($Key in @('DocumentIsPasswordProtected', 'SubjectContainsWords', 'ContentContainsSensitiveInformation')) { $Rule.Keys | Should -Not -Contain $Key }
    }

    It 'clears policy tip translations the template does not have by sending the unchanged tip text alone' {
        $Template = Get-CompleteTemplate
        $Template.RuleParams[0] | Add-Member -NotePropertyName NotifyUser -NotePropertyValue @('LastModifier')
        $Template.RuleParams[0] | Add-Member -NotePropertyName NotifyPolicyTipCustomText -NotePropertyValue 'Tip'
        Set-LiveTenant -Policy (New-LivePolicy) -Rules @(New-LiveRule @{ NotifyUser = @('LastModifier'); NotifyPolicyTipCustomText = 'Tip'; NotifyPolicyTipCustomTextTranslations = @('fr:Astuce') })
        Set-CIPPDlpCompliancePolicy -TenantFilter 'contoso.com' -Template $Template -APIName 'Test' | Should -BeLike 'Updated*'
        $Rule = Get-SentRule
        $Rule.NotifyPolicyTipCustomText | Should -Be 'Tip'
        $Rule.Keys | Should -Not -Contain 'NotifyPolicyTipCustomTextTranslations'
    }

    It 'clears a policy tip text the template does not have by sending the unchanged translations alone' {
        $Template = Get-CompleteTemplate
        $Template.RuleParams[0] | Add-Member -NotePropertyName NotifyUser -NotePropertyValue @('LastModifier')
        $Template.RuleParams[0] | Add-Member -NotePropertyName NotifyPolicyTipCustomTextTranslations -NotePropertyValue @('fr:Astuce')
        Set-LiveTenant -Policy (New-LivePolicy) -Rules @(New-LiveRule @{ NotifyUser = @('LastModifier'); NotifyPolicyTipCustomText = 'Tip'; NotifyPolicyTipCustomTextTranslations = @('fr:Astuce') })
        (Compare-CIPPDlpCompliancePolicy -TenantFilter 'contoso.com' -Template $Template).Differences.Field | Should -Be @('NotifyPolicyTipCustomText')
        Set-CIPPDlpCompliancePolicy -TenantFilter 'contoso.com' -Template $Template -APIName 'Test' | Should -Be "Updated DLP compliance policy 'Finance DLP' in contoso.com. Rules: updated rule 'Finance Rule'."
        $Rule = Get-SentRule
        @($Rule.NotifyPolicyTipCustomTextTranslations) | Should -Be @('fr:Astuce')
        $Rule.Keys | Should -Not -Contain 'NotifyPolicyTipCustomText'
    }

    It 'clears a policy tip text and its translations the template does not have by clearing the text alone' {
        $Template = Get-CompleteTemplate
        $Template.RuleParams[0] | Add-Member -NotePropertyName NotifyUser -NotePropertyValue @('LastModifier')
        Set-LiveTenant -Policy (New-LivePolicy) -Rules @(New-LiveRule @{ NotifyUser = @('LastModifier'); NotifyPolicyTipCustomText = 'Tip'; NotifyPolicyTipCustomTextTranslations = @('fr:Astuce') })
        @((Compare-CIPPDlpCompliancePolicy -TenantFilter 'contoso.com' -Template $Template).Differences.Field | Sort-Object) | Should -Be @('NotifyPolicyTipCustomText', 'NotifyPolicyTipCustomTextTranslations')
        Set-CIPPDlpCompliancePolicy -TenantFilter 'contoso.com' -Template $Template -APIName 'Test' | Should -Be "Updated DLP compliance policy 'Finance DLP' in contoso.com. Rules: updated rule 'Finance Rule'."
        $Rule = Get-SentRule
        $Rule.ContainsKey('NotifyPolicyTipCustomText') | Should -BeTrue
        $null -eq $Rule['NotifyPolicyTipCustomText'] | Should -BeTrue
        $Rule.Keys | Should -Not -Contain 'NotifyPolicyTipCustomTextTranslations'
    }

    It 'keeps the pre-write refusals and writes nothing for a complete template' {
        Set-LiveTenant -Policy (New-LivePolicy) -Rules @(New-LiveRule @{ IsAdvancedRule = $true; AdvancedRule = '{"Version":"1.0","Condition":{}}' })
        Set-CIPPDlpCompliancePolicy -TenantFilter 'contoso.com' -Template (Get-CompleteTemplate) -APIName 'Test' | Should -BeLike 'Could not deploy*Nothing was written*advanced*'
        $script:Sent.Count | Should -Be 0
        Set-LiveTenant -Policy (New-LivePolicy @{ Comment = 'by hand' }) -Rules @(New-LiveRule @{ ParentPolicyName = 'Other DLP' })
        Set-CIPPDlpCompliancePolicy -TenantFilter 'contoso.com' -Template (Get-CompleteTemplate) -APIName 'Test' | Should -BeLike "Could not deploy*Nothing was written*'Other DLP'*"
        $script:Sent.Count | Should -Be 0
    }

    It 'refuses before writing anything when the template has no location and the policy has some' {
        Set-LiveTenant -Policy (New-LivePolicy @{ OneDriveLocation = @('All') }) -Rules @(New-LiveRule)
        $Template = [pscustomobject]@{ Name = 'Finance DLP'; Mode = 'TestWithoutNotifications'; RuleParams = @(); CompleteSnapshot = $true }
        Set-CIPPDlpCompliancePolicy -TenantFilter 'contoso.com' -Template $Template -APIName 'Test' | Should -BeLike 'Could not deploy*Nothing was written: the template has no location*'
        $script:Sent.Count | Should -Be 0
    }

    It 'does not count a SharePoint exclusion as a location that keeps the policy in scope' {
        Set-LiveTenant -Policy (New-LivePolicy @{ SharePointLocation = @('All') }) -Rules @()
        $Template = [pscustomobject]@{
            Name = 'Finance DLP'; SharePointLocationException = @($script:SiteUrl); CompleteSnapshot = $true
        }
        Set-CIPPDlpCompliancePolicy -TenantFilter 'contoso.com' -Template $Template -APIName 'Test' | Should -BeLike 'Could not deploy*Nothing was written: the template has no location*'
        $script:Sent.Count | Should -Be 0
    }

    It 'refuses to remove a live OneDrive account that Purview identified only by name, in <Field>' -ForEach @(
        @{ Field = 'OneDriveLocation' }
        @{ Field = 'OneDriveLocationException' }
    ) {
        $Settings = @{ OneDriveLocation = @('All') }
        $Settings[$Field] = @('Adele Vance')
        Set-LiveTenant -Policy (New-LivePolicy $Settings) -Rules @()
        $Template = Get-CompleteTemplate
        $Template | Add-Member -NotePropertyName OneDriveLocation -NotePropertyValue 'All' -Force
        $Template.RuleParams = @()
        Set-CIPPDlpCompliancePolicy -TenantFilter 'contoso.com' -Template $Template -APIName 'Test' | Should -BeLike "*Nothing was written*OneDrive account 'Adele Vance' without its site address*"
        $script:Sent.Count | Should -Be 0
    }

    It 'refuses to remove a live SharePoint site that Purview identified only by title' {
        Set-LiveTenant -Policy (New-LivePolicy @{ SharePointLocation = @('Finance') }) -Rules @()
        $Template = Get-CompleteTemplate
        $Template.RuleParams = @()
        Set-CIPPDlpCompliancePolicy -TenantFilter 'contoso.com' -Template $Template -APIName 'Test' | Should -BeLike "*Nothing was written*SharePoint site 'Finance'*site address*"
        $script:Sent.Count | Should -Be 0
    }

    It 'grades both the plain and the cleared read of a defaulted setting as its default' {
        $Template = Get-CompleteTemplate
        $Template.RuleParams[0].BlockAccess = $false
        $Template.RuleParams[0] | Add-Member -NotePropertyName GenerateIncidentReport -NotePropertyValue @('alerts@contoso.com')
        $Plain = @{ BlockAccess = $false; BlockAccessScope = $null; GenerateIncidentReport = @('alerts@contoso.com'); NotifyUserType = $null; NotifyPolicyTipDisplayOption = $null; NotifyOverrideRequirements = $null; NotifyEmailOnedriveRemediationActions = $null; IncidentReportContent = $null }
        $Cleared = @{ BlockAccess = $false; BlockAccessScope = 'All'; GenerateIncidentReport = @('alerts@contoso.com'); NotifyUserType = 'NotSet'; NotifyPolicyTipDisplayOption = 'Tip'; NotifyOverrideRequirements = 'None'; NotifyEmailOnedriveRemediationActions = 'NotSet'; IncidentReportContent = 'Default' }
        foreach ($Read in @($Plain, $Cleared)) {
            Set-LiveTenant -Policy (New-LivePolicy) -Rules @(New-LiveRule $Read)
            (Compare-CIPPDlpCompliancePolicy -TenantFilter 'contoso.com' -Template $Template).State | Should -Be 'InSync'
            Set-CIPPDlpCompliancePolicy -TenantFilter 'contoso.com' -Template $Template -APIName 'Test' | Should -BeLike '*nothing was written*'
        }
    }

    It 'clears a user override and the override requirement it leaves behind' {
        $Template = Get-CompleteTemplate
        $Template.RuleParams[0] | Add-Member -NotePropertyName NotifyUser -NotePropertyValue @('LastModifier')
        Set-LiveTenant -Policy (New-LivePolicy) -Rules @(New-LiveRule @{ NotifyUser = @('LastModifier'); NotifyAllowOverride = 'WithJustification'; NotifyOverrideRequirements = 'WithAcknowledgement' })
        @((Compare-CIPPDlpCompliancePolicy -TenantFilter 'contoso.com' -Template $Template).Differences.Field | Sort-Object) | Should -Be @('NotifyAllowOverride', 'NotifyOverrideRequirements')
        $null = Set-CIPPDlpCompliancePolicy -TenantFilter 'contoso.com' -Template $Template -APIName 'Test'
        $Rule = Get-SentRule
        foreach ($Key in @('NotifyAllowOverride', 'NotifyOverrideRequirements')) {
            $Rule.ContainsKey($Key) | Should -BeTrue -Because $Key
            $null -eq $Rule[$Key] | Should -BeTrue -Because $Key
        }
    }

    It 'removes a workload and its exception list in the same call' {
        $Bindings = '{"DlpBindings":{"Inclusions":[{"Name":"All","DisplayName":"All","Workload":2}],"Exclusions":[{"Name":"https://contoso.sharepoint.com/sites/HR","DisplayName":"HR","Workload":2}]}}'
        Set-LiveTenant -Policy (New-LivePolicy @{ SharePointLocation = @('All'); SharePointLocationException = @('HR'); ExtendedProperties = $Bindings }) -Rules @()
        $Template = Get-CompleteTemplate
        $Template.RuleParams = @()
        $null = Set-CIPPDlpCompliancePolicy -TenantFilter 'contoso.com' -Template $Template -APIName 'Test'
        $script:Sent.Where({ $_.Cmdlet -eq 'Set-DlpCompliancePolicy' }).Count | Should -Be 1
        $Set = $script:Sent.Where({ $_.Cmdlet -eq 'Set-DlpCompliancePolicy' })[0].Params
        @($Set.RemoveSharePointLocation) | Should -Be @('All')
        @($Set.RemoveSharePointLocationException) | Should -Be @('https://contoso.sharepoint.com/sites/HR')
        $Set.Keys | Should -Not -Contain 'RemoveExchangeLocation'
    }

    It 'leaves a new policy whose first rule Microsoft refuses in place and says so' {
        Set-LiveTenant -Policy $null -Rules @()
        Mock New-ExoRequest { throw 'The length of the property is too long.' } -ParameterFilter { $cmdlet -eq 'New-DlpComplianceRule' }
        Set-CIPPDlpCompliancePolicy -TenantFilter 'contoso.com' -Template (Get-CompleteTemplate) -APIName 'Test' | Should -BeLike "Could not deploy*too long*Written before the failure: Created DLP compliance policy 'Finance DLP'*No rule was written."
        $script:Sent.Where({ $_.Cmdlet -like 'Remove-*' }).Count | Should -Be 0
    }

    It 'never sends the completeness marker to Microsoft' {
        Set-LiveTenant -Policy $null -Rules @()
        $null = Set-CIPPDlpCompliancePolicy -TenantFilter 'contoso.com' -Template (Get-CompleteTemplate) -APIName 'Test'
        Set-LiveTenant -Policy (New-LivePolicy @{ Mode = 'Enable' }) -Rules @(New-LiveRule @{ ReportSeverityLevel = 'High' })
        $null = Set-CIPPDlpCompliancePolicy -TenantFilter 'contoso.com' -Template (Get-CompleteTemplate) -APIName 'Test'
        $script:Sent.Count | Should -Be 2
        foreach ($Call in $script:Sent) { $Call.Params.Keys | Should -Not -Contain 'CompleteSnapshot' }
    }

    It 'treats a completeness marker that is not a true boolean as absent and never clears or removes for it' {
        $Template = New-HandTemplate
        $Template | Add-Member -NotePropertyName CompleteSnapshot -NotePropertyValue 'true'
        Set-LiveTenant -Policy (New-LivePolicy @{ Mode = 'Enable'; OneDriveLocation = @('All'); Comment = 'by hand' }) -Rules @((New-LiveRule @{ ReportSeverityLevel = 'High'; RedirectMessageTo = @('alerts@contoso.com') }), (New-LiveRule @{ Name = 'Added by hand' }))
        $Result = Set-CIPPDlpCompliancePolicy -TenantFilter 'contoso.com' -Template $Template -APIName 'Test'
        $Result | Should -BeLike 'Updated*'
        $Result | Should -Not -BeLike '*Added by hand*'
        foreach ($Call in $script:Sent) {
            $Call.Params.Keys | Should -Not -BeLike 'Remove*'
            foreach ($Key in $Call.Params.Keys) { $Call.Params[$Key] | Should -Not -BeNullOrEmpty -Because $Key }
        }
    }
}

Describe 'DLP deploy writes only what differs' {
    It 'writes nothing to a policy and rules that already match the template' {
        Set-LiveTenant -Policy (New-LivePolicy) -Rules @(New-LiveRule)
        Set-CIPPDlpCompliancePolicy -TenantFilter 'contoso.com' -Template (New-HandTemplate) -APIName 'Test' | Should -BeLike "DLP compliance policy 'Finance DLP' in contoso.com already has everything the template sets, so nothing was written."
        $script:Sent.Count | Should -Be 0
        $Template = New-HandTemplate
        $Template | Add-Member -NotePropertyName CompleteSnapshot -NotePropertyValue $true
        Set-CIPPDlpCompliancePolicy -TenantFilter 'contoso.com' -Template $Template -APIName 'Test' | Should -BeLike '*nothing was written*'
        $script:Sent.Count | Should -Be 0
    }

    It 'writes nothing when the only difference is a setting the template does not state' {
        Set-LiveTenant -Policy (New-LivePolicy @{ Comment = 'by hand' }) -Rules @(New-LiveRule @{ NotifyUser = @('LastModifier') })
        Set-CIPPDlpCompliancePolicy -TenantFilter 'contoso.com' -Template (New-HandTemplate) -APIName 'Test' | Should -BeLike '*nothing was written*'
        $script:Sent.Count | Should -Be 0
    }

    It 'rewrites only the rule that differs' {
        $Template = New-HandTemplate
        $Template.RuleParams = @($Template.RuleParams[0], [pscustomobject]@{ Name = 'Second Rule'; SubjectContainsWords = @('payroll'); BlockAccess = $true })
        Set-LiveTenant -Policy (New-LivePolicy) -Rules @((New-LiveRule), (New-LiveRule @{ Name = 'Second Rule'; SubjectContainsWords = @('salary') }))
        Set-CIPPDlpCompliancePolicy -TenantFilter 'contoso.com' -Template $Template -APIName 'Test' | Should -Be "Updated DLP compliance policy 'Finance DLP' in contoso.com. Rules: updated rule 'Second Rule'."
        $script:Sent.Cmdlet | Should -Be @('Set-DlpComplianceRule')
        $script:Sent[0].Params.Identity | Should -Be 'Second Rule'
    }

    It 'updates the policy without rewriting rules that did not change' {
        Set-LiveTenant -Policy (New-LivePolicy @{ Mode = 'Enable' }) -Rules @(New-LiveRule)
        Set-CIPPDlpCompliancePolicy -TenantFilter 'contoso.com' -Template (New-HandTemplate) -APIName 'Test' | Should -Be "Updated DLP compliance policy 'Finance DLP' in contoso.com."
        $script:Sent.Cmdlet | Should -Be @('Set-DlpCompliancePolicy')
        $Set = $script:Sent[0].Params
        $Set.Mode | Should -Be 'TestWithoutNotifications'
        $Set.Keys | Should -Not -Contain 'ExchangeSenderMemberOf'
    }

    It 'reports a policy tip it cannot change without rewriting an otherwise unchanged rule' {
        Set-LiveTenant -Policy (New-LivePolicy) -Rules @(New-LiveRule @{ NotifyUser = @('LastModifier'); NotifyPolicyTipCustomText = 'Old tip'; NotifyPolicyTipCustomTextTranslations = @('fr:Astuce') })
        $Template = New-HandTemplate
        $Template.RuleParams[0] | Add-Member -NotePropertyName NotifyUser -NotePropertyValue @('LastModifier')
        $Template.RuleParams[0] | Add-Member -NotePropertyName NotifyPolicyTipCustomText -NotePropertyValue 'New tip'
        Set-CIPPDlpCompliancePolicy -TenantFilter 'contoso.com' -Template $Template -APIName 'Test' | Should -BeLike "Failed*nothing was written*did not update the policy tip of rule 'Finance Rule'*delete the rule and deploy again*"
        $script:Sent.Count | Should -Be 0
    }

    It 'refuses before writing anything when the policy is pending deletion' {
        Set-LiveTenant -Policy (New-LivePolicy @{ Mode = 'PendingDeletion' }) -Rules @(New-LiveRule)
        Set-CIPPDlpCompliancePolicy -TenantFilter 'contoso.com' -Template (New-HandTemplate) -APIName 'Test' | Should -BeLike 'Could not deploy*Nothing was written: the policy is pending deletion*'
        $script:Sent.Count | Should -Be 0
    }

    It 'says what was written when Microsoft refuses a rule after another rule was updated and the policy was not' {
        $Template = New-HandTemplate
        $Template.RuleParams = @($Template.RuleParams[0], [pscustomobject]@{ Name = 'Second Rule'; SubjectContainsWords = @('payroll') })
        Set-LiveTenant -Policy (New-LivePolicy) -Rules @((New-LiveRule @{ ReportSeverityLevel = 'High' }), (New-LiveRule @{ Name = 'Second Rule'; SubjectContainsWords = @('salary'); BlockAccess = $false }))
        Mock New-ExoRequest { throw 'The length of the property is too long.' } -ParameterFilter { $cmdlet -eq 'Set-DlpComplianceRule' -and $cmdParams.Identity -eq 'Second Rule' }
        Set-CIPPDlpCompliancePolicy -TenantFilter 'contoso.com' -Template $Template -APIName 'Test' | Should -BeLike "Could not deploy*too long* Written before the failure: Rules: updated rule 'Finance Rule'."
    }
}

Describe 'DLP complete mark on the stored template row' {
    BeforeAll {
        function Get-CapturedRow {
            Set-LiveTenant -Policy (New-LivePolicy) -Rules @(New-LiveRule)
            (Invoke-Capture -Body @{ tenantFilter = 'contoso.com'; Name = 'Finance DLP'; AssociatedRules = @() }).Body.Results | Should -BeLike '*complete copy*'
            [pscustomobject]$script:LastEntity
        }
        function Invoke-BaselineAndStandard {
            param($Row)
            $script:StoredRow = $Row
            Mock Get-CIPPAzDataTableEntity { $script:StoredRow }
            $Item = [pscustomobject]@{ Variables = [pscustomobject]@{ dlpCompliancePolicyTemplate = 'row-1' } }
            $Prepared = Get-CIPPBaselineDlpCompliancePolicyTemplateState -Item $Item -TenantFilter 'contoso.com'
            try { Invoke-CIPPBaselineDlpCompliancePolicyTemplate -Remediate $true -TenantFilter 'contoso.com' -Current $Prepared.Current } catch { $script:BaselineError = "$_" }
            $BaselineSent = @($script:Sent)
            $script:Sent.Clear()
            Invoke-CIPPStandardDlpCompliancePolicyTemplate -Tenant 'contoso.com' -Settings ([pscustomobject]@{ dlpCompliancePolicyTemplate = @('row-1'); remediate = $true })
            [pscustomobject]@{ Baseline = $BaselineSent; Standard = @($script:Sent) }
        }
    }

    It 'keeps the completeness mark on the stored row as the hash of the stored JSON, and never in the JSON' {
        $Row = Get-CapturedRow
        $Row.CompleteSnapshotHash | Should -MatchExactly '^[0-9a-f]{64}$'
        $Row.CompleteSnapshotHash | Should -BeExactly ([Convert]::ToHexString([System.Security.Cryptography.SHA256]::HashData([System.Text.Encoding]::UTF8.GetBytes($Row.JSON))).ToLowerInvariant())
        ($Row.JSON | ConvertFrom-Json).PSObject.Properties.Name | Should -Not -Contain 'CompleteSnapshot'
        $null = Invoke-Capture -Body @{ Name = 'Finance DLP'; ExchangeLocation = 'All'; AssociatedRules = @() }
        $script:LastEntity.Keys | Should -Not -Contain 'CompleteSnapshotHash'
    }

    It 'reads a stored template as complete only while its JSON is the one the capture marked' {
        $Row = Get-CapturedRow
        (ConvertFrom-CIPPDlpTemplateEntity -Entity $Row).CompleteSnapshot | Should -BeTrue
        $Edited = [pscustomobject]@{ JSON = $Row.JSON.Replace('TestWithoutNotifications', 'Enable'); CompleteSnapshotHash = $Row.CompleteSnapshotHash }
        (ConvertFrom-CIPPDlpTemplateEntity -Entity $Edited).PSObject.Properties.Name | Should -Not -Contain 'CompleteSnapshot'
        $Keyed = $Row.JSON | ConvertFrom-Json
        $Keyed | Add-Member -NotePropertyName CompleteSnapshot -NotePropertyValue $true
        $KeyedJson = $Keyed | ConvertTo-Json -Depth 50
        (ConvertFrom-CIPPDlpTemplateEntity -Entity ([pscustomobject]@{ JSON = $KeyedJson })).PSObject.Properties.Name | Should -Not -Contain 'CompleteSnapshot'
        (ConvertFrom-CIPPDlpTemplateEntity -Entity ([pscustomobject]@{ JSON = $KeyedJson; CompleteSnapshotHash = $Row.CompleteSnapshotHash })).PSObject.Properties.Name | Should -Not -Contain 'CompleteSnapshot'
    }

    It 'treats a template stored with the completeness key in its JSON and no mark as partial, so neither the baseline nor the standard clears or removes anything' {
        $Row = Get-CapturedRow
        $Keyed = $Row.JSON | ConvertFrom-Json
        $Keyed | Add-Member -NotePropertyName CompleteSnapshot -NotePropertyValue $true
        $OldRow = [pscustomobject]@{ PartitionKey = 'DlpCompliancePolicyTemplate'; RowKey = 'row-1'; JSON = ($Keyed | ConvertTo-Json -Depth 50) }
        Set-LiveTenant -Policy (New-LivePolicy @{ OneDriveLocation = @('All') }) -Rules @(New-LiveRule @{ Quarantine = $true; ReportSeverityLevel = 'High' })
        $Sent = Invoke-BaselineAndStandard -Row $OldRow
        foreach ($Path in @('Baseline', 'Standard')) {
            @($Sent.$Path.Where({ $_.Cmdlet -eq 'Set-DlpComplianceRule' })).Count | Should -Be 1 -Because $Path
            foreach ($Call in $Sent.$Path) {
                foreach ($Key in @($Call.Params.Keys)) {
                    $Key | Should -Not -BeLike 'Remove*' -Because "$Path $($Call.Cmdlet)"
                    $null -eq $Call.Params[$Key] | Should -BeFalse -Because "$Path $($Call.Cmdlet) $Key"
                }
            }
        }
    }

    It 'runs a stored template with a Boolean hash column as partial in both scheduled callers' {
        $Template = New-HandTemplate
        $Template.RuleParams[0] | Add-Member -NotePropertyName ReportSeverityLevel -NotePropertyValue 'Low'
        $Row = [pscustomobject]@{
            PartitionKey = 'DlpCompliancePolicyTemplate'; RowKey = 'row-1'; CompleteSnapshotHash = $true
            JSON = ConvertTo-Json -InputObject $Template -Depth 50
        }
        Set-LiveTenant -Policy (New-LivePolicy @{ OneDriveLocation = @('All') }) -Rules @(New-LiveRule @{ Quarantine = $true; ReportSeverityLevel = 'High' })
        $Sent = Invoke-BaselineAndStandard -Row $Row
        foreach ($Path in @('Baseline', 'Standard')) {
            @($Sent.$Path.Cmdlet) | Should -Be @('Set-DlpComplianceRule') -Because $Path
            $Sent.$Path[0].Params.Keys | Should -Not -Contain 'Quarantine' -Because $Path
        }
    }

    It 'keeps a compact row from the old importer partial even if its stored text digest matches' {
        $Row = [pscustomobject]@{
            PartitionKey = 'DlpCompliancePolicyTemplate'; RowKey = 'row-1'
            JSON = ConvertTo-Json -InputObject (New-HandTemplate) -Depth 100 -Compress
        }
        $Row | Add-Member -NotePropertyName CompleteSnapshotHash -NotePropertyValue ([Convert]::ToHexString([System.Security.Cryptography.SHA256]::HashData([System.Text.Encoding]::UTF8.GetBytes($Row.JSON))))
        (ConvertFrom-CIPPDlpTemplateEntity -Entity $Row).CompleteSnapshot | Should -BeNullOrEmpty
    }

    It 'rejects a legacy import that wraps a completeness key inside a list of policy objects' {
        $Template = New-HandTemplate
        $Template | Add-Member -NotePropertyName CompleteSnapshot -NotePropertyValue $true
        $script:StoredRow = [pscustomobject]@{
            PartitionKey = 'DlpCompliancePolicyTemplate'; RowKey = 'row-1'
            JSON = ConvertTo-Json -InputObject @($Template, [pscustomobject]@{ Name = 'Other Policy' }) -Depth 50 -Compress
        }
        Set-LiveTenant -Policy (New-LivePolicy @{ OneDriveLocation = @('All') }) -Rules @(New-LiveRule @{ Quarantine = $true })
        Mock Get-CIPPAzDataTableEntity { $script:StoredRow }
        $Item = [pscustomobject]@{ Variables = [pscustomobject]@{ dlpCompliancePolicyTemplate = 'row-1' } }
        (Get-CIPPBaselineDlpCompliancePolicyTemplateState -Item $Item -TenantFilter 'contoso.com').ConfigError | Should -BeTrue
        Mock Write-LogMessage {}
        Invoke-CIPPStandardDlpCompliancePolicyTemplate -Tenant 'contoso.com' -Settings ([pscustomobject]@{ dlpCompliancePolicyTemplate = @('row-1'); remediate = $true })
        Should -Invoke Write-LogMessage -Times 1 -Exactly -ParameterFilter { $message -like '*row-1*must contain one policy object*' -and $Sev -eq 'Error' }
        $script:Sent.Count | Should -Be 0
    }

    It 'repairs a policy exactly from the row the capture marked, through the baseline and the standard' {
        $Row = Get-CapturedRow
        Set-LiveTenant -Policy (New-LivePolicy) -Rules @(New-LiveRule @{ Quarantine = $true })
        $Sent = Invoke-BaselineAndStandard -Row $Row
        foreach ($Path in @('Baseline', 'Standard')) {
            $Writes = @($Sent.$Path.Where({ $_.Cmdlet -eq 'Set-DlpComplianceRule' }))
            $Writes.Count | Should -Be 1 -Because $Path
            $Rule = $Writes[0].Params
            $Rule.ContainsKey('Quarantine') | Should -BeTrue -Because $Path
            $null -eq $Rule['Quarantine'] | Should -BeTrue -Because $Path
        }
    }

    It 'deploys a marked template as partial once its JSON was changed after the capture' {
        $Row = Get-CapturedRow
        $Row.JSON = $Row.JSON.Replace('TestWithoutNotifications', 'Enable')
        Set-LiveTenant -Policy (New-LivePolicy) -Rules @(New-LiveRule @{ Quarantine = $true })
        $Sent = Invoke-BaselineAndStandard -Row $Row
        foreach ($Path in @('Baseline', 'Standard')) {
            @($Sent.$Path.Where({ $_.Cmdlet -eq 'Set-DlpCompliancePolicy' }))[0].Params.Mode | Should -Be 'Enable' -Because $Path
            $Sent.$Path.Where({ $_.Cmdlet -eq 'Set-DlpComplianceRule' }).Count | Should -Be 0 -Because $Path
        }
    }

    It 'lists a template as complete only when its row mark matches its JSON' {
        $Row = Get-CapturedRow
        $Keyed = $Row.JSON | ConvertFrom-Json
        $Keyed | Add-Member -NotePropertyName CompleteSnapshot -NotePropertyValue $true
        $script:Rows = @(
            [pscustomobject]@{ RowKey = 'captured'; JSON = $Row.JSON; CompleteSnapshotHash = $Row.CompleteSnapshotHash }
            [pscustomobject]@{ RowKey = 'keyed'; JSON = ($Keyed | ConvertTo-Json -Depth 50) }
        )
        Mock Get-CIPPAzDataTableEntity { $script:Rows }
        $Listed = (Invoke-ListDlpCompliancePolicyTemplates -Request ([pscustomobject]@{ Query = @{} }) -TriggerMetadata $null).Body
        $Listed.Where({ $_.GUID -eq 'captured' })[0].CompleteSnapshot | Should -BeTrue
        $Listed.Where({ $_.GUID -eq 'keyed' })[0].PSObject.Properties.Name | Should -Not -Contain 'CompleteSnapshot'
    }

    It 'lists the other templates when a stored row has no JSON, malformed JSON or JSON that is not one policy object' {
        $Row = Get-CapturedRow
        $script:Rows = @(
            [pscustomobject]@{ RowKey = 'missing'; JSON = $null }
            [pscustomobject]@{ RowKey = 'malformed'; JSON = '{bad' }
            [pscustomobject]@{ RowKey = 'list'; JSON = '[1,2]' }
            [pscustomobject]@{ RowKey = 'captured'; JSON = $Row.JSON; CompleteSnapshotHash = $Row.CompleteSnapshotHash }
        )
        Mock Get-CIPPAzDataTableEntity { $script:Rows }
        Mock Write-LogMessage {}
        $ErrorActionPreference = 'Stop'
        $script:ListResponse = $null
        { $script:ListResponse = Invoke-ListDlpCompliancePolicyTemplates -Request ([pscustomobject]@{ Query = @{} }) -TriggerMetadata $null } | Should -Not -Throw
        $Response = $script:ListResponse
        $Response.StatusCode | Should -Be 200
        @($Response.Body).GUID | Should -Be @('captured')
        @($Response.Body)[0].CompleteSnapshot | Should -BeTrue
        Should -Invoke Write-LogMessage -Times 3 -Exactly -ParameterFilter { $Sev -eq 'Warning' -and $message -like 'Skipped DLP template *' }
    }

    It 'reports drift the standard cannot fix from a complete template without writing anything, for <Case>' -ForEach @(
        @{ Case = 'a rule added by hand'; Field = "Rule 'Added by hand'/(entire rule)" }
        @{ Case = 'a setting CIPP cannot copy'; Field = "Rule 'Finance Rule'/StopPolicyProcessing" }
    ) {
        $script:StoredRow = Get-CapturedRow
        Mock Get-CIPPAzDataTableEntity { $script:StoredRow }
        $Rules = if ($Case -eq 'a rule added by hand') { @((New-LiveRule), (New-LiveRule @{ Name = 'Added by hand' })) } else { @(New-LiveRule @{ StopPolicyProcessing = $true }) }
        Set-LiveTenant -Policy (New-LivePolicy) -Rules $Rules
        Mock Set-CIPPStandardsCompareField { $script:Reported = $CurrentValue }
        Invoke-CIPPStandardDlpCompliancePolicyTemplate -Tenant 'contoso.com' -Settings ([pscustomobject]@{ dlpCompliancePolicyTemplate = @('row-1'); remediate = $true; report = $true })
        $script:Sent.Count | Should -Be 0
        @($script:Reported.NonCompliantPolicies).State | Should -Be @('Drift')
        @($script:Reported.NonCompliantPolicies[0].Differences | ForEach-Object { "$($_.Scope)/$($_.Field)" }) | Should -Be @($Field)
    }
}

Describe 'DLP settings CIPP cannot copy under a complete template' {
    BeforeAll {
        function Get-CompleteTemplate {
            $Template = New-HandTemplate
            $Template | Add-Member -NotePropertyName CompleteSnapshot -NotePropertyValue $true
            $Template
        }
        $script:PlainFixture = Join-Path (Split-Path -Parent (Split-Path -Parent $PSCommandPath)) 'Fixtures/Dlp/plain-exchange-policy.json'
        function Get-PlainCapture {
            $Plain = Get-Content -LiteralPath $script:PlainFixture -Raw | ConvertFrom-Json
            Set-LiveTenant -Policy $Plain.Policy -Rules @($Plain.Rule)
            (Invoke-Capture -Body @{ tenantFilter = 'contoso.com'; Name = 'Plain DLP'; AssociatedRules = @() }).Body.Results | Should -BeLike '*complete copy*'
            [pscustomobject]@{ Plain = $Plain; Template = ConvertFrom-CIPPDlpTemplateEntity -Entity $script:LastEntity }
        }
    }

    It 'grades the plain policy and rule Microsoft returns in sync with their own complete capture' {
        $Capture = Get-PlainCapture
        $Capture.Template.CompleteSnapshot | Should -BeTrue
        $Result = Compare-CIPPDlpCompliancePolicy -TenantFilter 'contoso.com' -Template $Capture.Template
        $Result.State | Should -Be 'InSync'
        @($Result.Differences).Count | Should -Be 0
        Set-CIPPDlpCompliancePolicy -TenantFilter 'contoso.com' -Template $Capture.Template -APIName 'Test' | Should -BeLike '*already has everything the template sets*'
        $script:Sent.Count | Should -Be 0
    }

    It 'reports <Field> set by hand on the plain <Scope> under its complete capture, and writes nothing' -ForEach @(
        @{ Scope = 'policy'; Field = 'ExchangeOnPremisesLocation'; Value = @('All') }
        @{ Scope = 'policy'; Field = 'EndpointDlpExtendedLocations'; Value = '{"Printers":["Finance printer"]}' }
        @{ Scope = 'rule'; Field = 'ExpiryDate'; Value = '2026-12-01T00:00:00Z' }
        @{ Scope = 'rule'; Field = 'BlockUsers'; Value = @('adele@contoso.com') }
        @{ Scope = 'rule'; Field = 'NotifyPolicyTipCustomDialog'; Value = 'Contact IT before sharing' }
        @{ Scope = 'rule'; Field = 'MipRestrictAccess'; Value = '[{"Setting":"Access","Value":"Block"}]' }
    ) {
        $Capture = Get-PlainCapture
        if ($Scope -eq 'policy') { $Capture.Plain.Policy.$Field = $Value } else { $Capture.Plain.Rule.$Field = $Value }
        Set-LiveTenant -Policy $Capture.Plain.Policy -Rules @($Capture.Plain.Rule)
        $Where = if ($Scope -eq 'policy') { 'Policy' } else { "Rule 'Plain Rule'" }
        $Result = Compare-CIPPDlpCompliancePolicy -TenantFilter 'contoso.com' -Template $Capture.Template
        @($Result.Differences | ForEach-Object { "$($_.Scope)/$($_.Field)" }) | Should -Be @("$Where/$Field")
        $Result.Remediable | Should -BeFalse
        Set-CIPPDlpCompliancePolicy -TenantFilter 'contoso.com' -Template $Capture.Template -APIName 'Test' | Should -BeLike "Failed to repair the DLP policy completely. Nothing was written to DLP compliance policy 'Plain DLP' in contoso.com. Not repaired: $Field is set on the live *"
        $script:Sent.Count | Should -Be 0
    }

    It 'reports a setting CIPP cannot copy that was set on the live policy or rule, and does not offer to repair it' {
        Set-LiveTenant -Policy (New-LivePolicy @{ PowerBIDlpLocation = @('All'); GlobalListType = 'None' }) -Rules @(New-LiveRule @{ StopPolicyProcessing = $true; EnforcePortalAccess = $true })
        $Result = Compare-CIPPDlpCompliancePolicy -TenantFilter 'contoso.com' -Template (Get-CompleteTemplate)
        @($Result.Differences | ForEach-Object { "$($_.Scope)/$($_.Field)" } | Sort-Object) | Should -Be @('Policy/PowerBIDlpLocation', "Rule 'Finance Rule'/StopPolicyProcessing")
        $Result.Remediable | Should -BeFalse
        (Compare-CIPPDlpCompliancePolicy -TenantFilter 'contoso.com' -Template (New-HandTemplate)).Differences.Field | Should -Not -Contain 'StopPolicyProcessing'
    }

    It 'does not report a property it has no name for' {
        Set-LiveTenant -Policy (New-LivePolicy @{ SettingMicrosoftAddsLater = 'on' }) -Rules @(New-LiveRule @{ RuleSettingMicrosoftAddsLater = 'on' })
        (Compare-CIPPDlpCompliancePolicy -TenantFilter 'contoso.com' -Template (Get-CompleteTemplate)).State | Should -Be 'InSync'
    }

    It 'repairs what it can and reports a setting it cannot copy or clear as a failure, without sending it' {
        $Alert = @([pscustomobject]@{ _key = 'AggregationType'; _value = 'None' })
        Set-LiveTenant -Policy (New-LivePolicy @{ PowerBIDlpLocation = @('All'); ExchangeAdaptiveScopes = @('Finance scope') }) -Rules @(New-LiveRule @{ StopPolicyProcessing = $true; Quarantine = $true; GenerateAlert = @('alerts@contoso.com'); AlertProperties = $Alert })
        $Template = Get-CompleteTemplate
        $Template.RuleParams[0] | Add-Member -NotePropertyName GenerateAlert -NotePropertyValue @('alerts@contoso.com')
        $Result = Set-CIPPDlpCompliancePolicy -TenantFilter 'contoso.com' -Template $Template -APIName 'Test'
        $Result | Should -BeLike "Failed*updated rule 'Finance Rule'*"
        foreach ($Text in @('PowerBIDlpLocation is set on the live policy', 'ExchangeAdaptiveScopes is set on the live policy', "StopPolicyProcessing is set on the live rule 'Finance Rule'", "AlertProperties is set on the live rule 'Finance Rule'")) {
            $Result | Should -BeLike "*$Text and CIPP cannot copy or clear it*"
        }
        $Rule = Get-SentRule
        $null -eq $Rule['Quarantine'] -and $Rule.ContainsKey('Quarantine') | Should -BeTrue
        foreach ($Key in @('StopPolicyProcessing', 'AlertProperties')) { $Rule.Keys | Should -Not -Contain $Key }
        $script:Sent.Where({ $_.Cmdlet -eq 'Set-DlpCompliancePolicy' }).Count | Should -Be 0
    }

    It 'preserves a customized alert added to a live rule when the complete template has no alert' {
        $Alert = @([pscustomobject]@{ _key = 'AggregationType'; _value = 'PerHour' })
        $Template = Get-CompleteTemplate
        Set-LiveTenant -Policy (New-LivePolicy) -Rules @(New-LiveRule @{ GenerateAlert = @('alerts@contoso.com'); AlertProperties = $Alert })
        $Comparison = Compare-CIPPDlpCompliancePolicy -TenantFilter 'contoso.com' -Template $Template
        $Comparison.Differences.Field | Should -Contain 'AlertProperties'
        $Comparison.Remediable | Should -BeFalse
        Set-CIPPDlpCompliancePolicy -TenantFilter 'contoso.com' -Template $Template -APIName 'Test' | Should -BeLike 'Failed*AlertProperties*'
        $script:Sent.Count | Should -Be 0

        Set-LiveTenant -Policy (New-LivePolicy) -Rules @(New-LiveRule @{ GenerateAlert = @('alerts@contoso.com'); AlertProperties = $Alert; Quarantine = $true })
        Set-CIPPDlpCompliancePolicy -TenantFilter 'contoso.com' -Template $Template -APIName 'Test' | Should -BeLike 'Failed*AlertProperties*'
        $Rule = Get-SentRule
        $Rule.Keys | Should -Contain 'Quarantine'
        $Rule.Keys | Should -Not -Contain 'GenerateAlert'
        $Rule.Keys | Should -Not -Contain 'AlertProperties'
    }

    It 'fails the baseline row with the setting named and writes nothing when it is the only drift' {
        Set-LiveTenant -Policy (New-LivePolicy) -Rules @(New-LiveRule)
        $null = Invoke-Capture -Body @{ tenantFilter = 'contoso.com'; Name = 'Finance DLP'; AssociatedRules = @() }
        $script:StoredRow = [pscustomobject]$script:LastEntity
        Mock Get-CIPPAzDataTableEntity { $script:StoredRow }
        Set-LiveTenant -Policy (New-LivePolicy) -Rules @(New-LiveRule @{ StopPolicyProcessing = $true })
        $Prepared = Get-CIPPBaselineDlpCompliancePolicyTemplateState -Item ([pscustomobject]@{ Variables = [pscustomobject]@{ dlpCompliancePolicyTemplate = 'row-1' } }) -TenantFilter 'contoso.com'
        { Invoke-CIPPBaselineDlpCompliancePolicyTemplate -Remediate $true -TenantFilter 'contoso.com' -Current $Prepared.Current } | Should -Throw "*cannot fix*Rule 'Finance Rule'/StopPolicyProcessing*"
        $script:Sent.Count | Should -Be 0
    }
}

Describe 'DLP recipient condition read-back' {
    BeforeAll {
        function Get-CompleteTemplate {
            $Template = New-HandTemplate
            $Template | Add-Member -NotePropertyName CompleteSnapshot -NotePropertyValue $true
            $Template
        }
    }

    It 'reads the rule back after clearing a recipient condition and reports a condition Microsoft left in place' {
        Set-LiveTenant -Policy (New-LivePolicy) -Rules @(New-LiveRule @{ FromMemberOf = @('finance@contoso.com') })
        $Result = Set-CIPPDlpCompliancePolicy -TenantFilter 'contoso.com' -Template (Get-CompleteTemplate) -APIName 'Test'
        $Result | Should -BeLike "Failed*updated rule 'Finance Rule' but Purview still showed FromMemberOf*"
        $null -eq (Get-SentRule)['FromMemberOf'] | Should -BeTrue
        Should -Invoke New-ExoRequest -Times 1 -Exactly -ParameterFilter { $cmdlet -eq 'Get-DlpComplianceRule' -and $cmdParams.Identity -eq 'Finance Rule' }
    }

    It 'reports an unverified clear and continues with the next rule when the read-back <Case>' -ForEach @(
        @{ Case = 'returns no matching rule'; ReadError = $null }
        @{ Case = 'fails'; ReadError = 'Purview read failed' }
    ) {
        $Template = Get-CompleteTemplate
        $Template.RuleParams = @($Template.RuleParams[0], [pscustomobject]@{ Name = 'Second Rule'; BlockAccess = $true })
        Set-LiveTenant -Policy (New-LivePolicy) -Rules @((New-LiveRule @{ FromMemberOf = @('finance@contoso.com') }), (New-LiveRule @{ Name = 'Second Rule'; BlockAccess = $false }))
        $script:RecipientReadError = $ReadError
        Mock New-ExoRequest {
            if ($script:RecipientReadError) { throw $script:RecipientReadError }
        } -ParameterFilter { $cmdlet -eq 'Get-DlpComplianceRule' -and $cmdParams.Identity -eq 'Finance Rule' }
        $Result = Set-CIPPDlpCompliancePolicy -TenantFilter 'contoso.com' -Template $Template -APIName 'Test'
        $Result | Should -BeLike "Failed*could not verify*FromMemberOf*Finance Rule*updated rule 'Second Rule'*"
        if ($ReadError) { $Result | Should -BeLike "*$ReadError*" }
        Should -Invoke New-ExoRequest -Times 1 -Exactly -ParameterFilter { $cmdlet -eq 'Set-DlpComplianceRule' -and $cmdParams.Identity -eq 'Second Rule' }
    }

    It 'reports both a recipient condition it could not confirm cleared and a policy tip it cannot change when the read-back <Case>' -ForEach @(
        @{ Case = 'fails'; Expected = "*could not verify clearing FromMemberOf on rule 'Finance Rule'*Purview read failed*" }
        @{ Case = 'still shows the condition'; Expected = "*updated rule 'Finance Rule' but Purview still showed FromMemberOf*" }
    ) {
        $Template = Get-CompleteTemplate
        $Template.RuleParams[0] | Add-Member -NotePropertyMembers @{ NotifyUser = @('LastModifier'); NotifyPolicyTipCustomText = 'New tip'; NotifyPolicyTipCustomTextTranslations = @('fr:Nouveau') }
        Set-LiveTenant -Policy (New-LivePolicy) -Rules @(New-LiveRule @{ FromMemberOf = @('finance@contoso.com'); NotifyUser = @('LastModifier'); NotifyPolicyTipCustomText = 'Old tip'; NotifyPolicyTipCustomTextTranslations = @('fr:Astuce') })
        if ($Case -eq 'fails') { Mock New-ExoRequest { throw 'Purview read failed' } -ParameterFilter { $cmdlet -eq 'Get-DlpComplianceRule' -and $cmdParams.Identity -eq 'Finance Rule' } }
        $Result = Set-CIPPDlpCompliancePolicy -TenantFilter 'contoso.com' -Template $Template -APIName 'Test'
        $Result | Should -BeLike "Failed$Expected"
        $Result | Should -BeLike "*did not update the policy tip of rule 'Finance Rule'*delete the rule and deploy again*"
    }

    It 'reads nothing back when the rule write clears no recipient condition' {
        Set-LiveTenant -Policy (New-LivePolicy) -Rules @(New-LiveRule @{ Quarantine = $true })
        Set-CIPPDlpCompliancePolicy -TenantFilter 'contoso.com' -Template (Get-CompleteTemplate) -APIName 'Test' | Should -BeLike 'Updated*'
        Should -Invoke New-ExoRequest -Times 0 -Exactly -ParameterFilter { $cmdlet -eq 'Get-DlpComplianceRule' -and $cmdParams.Identity }
    }
}

Describe 'DLP descriptions compared with case' {
    It 'reports a change of case in the policy and rule descriptions and writes the template text back' {
        Set-LiveTenant -Policy (New-LivePolicy @{ Comment = 'Contact it' }) -Rules @(New-LiveRule @{ Comment = 'Contact it' })
        $Template = New-HandTemplate
        $Template | Add-Member -NotePropertyName Comment -NotePropertyValue 'Contact IT'
        $Template.RuleParams[0] | Add-Member -NotePropertyName Comment -NotePropertyValue 'Contact IT'
        @((Compare-CIPPDlpCompliancePolicy -TenantFilter 'contoso.com' -Template $Template).Differences | ForEach-Object { "$($_.Scope)/$($_.Field)" } | Sort-Object) | Should -Be @('Policy/Comment', "Rule 'Finance Rule'/Comment")
        $null = Set-CIPPDlpCompliancePolicy -TenantFilter 'contoso.com' -Template $Template -APIName 'Test'
        $script:Sent.Where({ $_.Cmdlet -eq 'Set-DlpCompliancePolicy' })[0].Params.Comment | Should -BeExactly 'Contact IT'
        (Get-SentRule).Comment | Should -BeExactly 'Contact IT'
    }

    It 'reports a change of case in the policy tip link' {
        Set-LiveTenant -Policy (New-LivePolicy) -Rules @(New-LiveRule @{ NotifyUser = @('LastModifier'); NotifyPolicyTipUrl = 'https://contoso.com/dlp' })
        $Template = New-HandTemplate
        $Template.RuleParams[0] | Add-Member -NotePropertyMembers @{ NotifyUser = @('LastModifier'); NotifyPolicyTipUrl = 'https://contoso.com/DLP' }
        (Compare-CIPPDlpCompliancePolicy -TenantFilter 'contoso.com' -Template $Template).Differences.Field | Should -Be @('NotifyPolicyTipUrl')
    }
}

Describe 'DLP template variables' {
    BeforeAll {
        $script:TenantIds = @{ 'contoso.com' = '11111111-1111-1111-1111-111111111111'; 'fabrikam.com' = '22222222-2222-2222-2222-222222222222' }
        function Use-TenantVariable {
            param([hashtable]$Variables, [string]$TenantFilter = 'contoso.com')
            $script:CIPPVariableMemo = $null
            $script:VariableRows = @(@($script:VariableRows).Where({ $_ -and $_.PartitionKey -ne $script:TenantIds[$TenantFilter] })
                foreach ($Name in $Variables.Keys) {
                    $Value = $Variables[$Name]
                    [pscustomobject]@{ PartitionKey = $script:TenantIds[$TenantFilter]; RowKey = $Name; Value = $(if ($Value -is [array]) { ConvertTo-Json -InputObject $Value -Compress } else { $Value }); VariableType = $(if ($Value -is [array]) { 'list' } else { 'string' }) }
                })
        }
        function Get-ExoBody {
            param([string]$Cmdlet, $Call = $script:Sent.Where({ $_.Cmdlet -eq $Cmdlet })[0])
            $Body = ConvertTo-Json -Depth 20 -Compress -InputObject @{ CmdletInput = @{ CmdletName = $Cmdlet; Parameters = $Call.Params } }
            if ($Call.Skip) { $Body } else { Get-CIPPTextReplacement -TenantFilter $Call.Tenant -Text $Body -EscapeForJson }
        }
        function Get-AdvancedRuleText {
            param([string]$Condition)
            '{"Version":"1.0","Condition":{"Operator":"And","SubConditions":[{"ConditionName":"AccessScope","Value":"NotInOrganization"},' + $Condition + ']}}'
        }
    }
    BeforeEach {
        $script:VariableRows = @()
        $script:CIPPVariableMemo = $null
        Mock Get-Tenants { [pscustomobject]@{ customerId = $script:TenantIds[$TenantFilter]; defaultDomainName = $TenantFilter; initialDomainName = $TenantFilter -replace '\.com$', '.onmicrosoft.com'; displayName = 'Contoso Ltd' } }
        Mock Get-CIPPAzDataTableEntity { }
        Mock Get-CIPPAzDataTableEntity { @(@($script:VariableRows).Where({ $_ -and $Filter.Contains("'$($_.PartitionKey)'") })) } -ParameterFilter { "$Filter".Contains("PartitionKey eq 'AllTenants'") }
    }

    It 'deploys a string variable as the tenant''s value and then compares in sync' {
        Use-TenantVariable @{ alertmailbox = 'soc@contoso.com'; dlpcomment = 'Finance data at Contoso' }
        $Template = New-HandTemplate
        $Template | Add-Member -NotePropertyName Comment -NotePropertyValue '%dlpcomment%'
        $Template.RuleParams[0] | Add-Member -NotePropertyName GenerateIncidentReport -NotePropertyValue @('%alertmailbox%')
        $Template.RuleParams[0] | Add-Member -NotePropertyName NotifyEmailCustomText -NotePropertyValue 'Ask %alertmailbox% before sending this.'
        Set-LiveTenant -Policy $null -Rules @()
        Set-CIPPDlpCompliancePolicy -TenantFilter 'contoso.com' -Template $Template -APIName 'Test' | Should -BeLike 'Created*'
        $script:Sent.Where({ $_.Cmdlet -eq 'New-DlpCompliancePolicy' })[0].Params.Comment | Should -BeExactly 'Finance data at Contoso'
        $Rule = Get-SentRule 'New-DlpComplianceRule'
        @($Rule.GenerateIncidentReport) | Should -Be @('soc@contoso.com')
        $Rule.NotifyEmailCustomText | Should -BeExactly 'Ask soc@contoso.com before sending this.'
        Set-LiveTenant -Policy (New-LivePolicy @{ Comment = 'Finance data at Contoso' }) -Rules @(New-LiveRule @{ GenerateIncidentReport = @('soc@contoso.com'); NotifyEmailCustomText = 'Ask soc@contoso.com before sending this.' })
        (Compare-CIPPDlpCompliancePolicy -TenantFilter 'contoso.com' -Template $Template).State | Should -Be 'InSync'
        $Template.Comment | Should -BeExactly '%dlpcomment%'
    }

    It 'deploys each entry of a list variable in a scope list and compares in sync' {
        Use-TenantVariable @{ financegroups = @('finance@contoso.com', 'payroll@contoso.com') }
        $Template = New-HandTemplate
        $Template.ExchangeSenderMemberOf = @('%financegroups%')
        Set-LiveTenant -Policy $null -Rules @()
        $null = Set-CIPPDlpCompliancePolicy -TenantFilter 'contoso.com' -Template $Template -APIName 'Test'
        @($script:Sent.Where({ $_.Cmdlet -eq 'New-DlpCompliancePolicy' })[0].Params.ExchangeSenderMemberOf) | Should -Be @('finance@contoso.com', 'payroll@contoso.com')
        Set-LiveTenant -Policy (New-LivePolicy @{ ExchangeSenderMemberOf = @($script:GroupJson, $script:GroupJson.Replace('finance@', 'payroll@')) }) -Rules @(New-LiveRule)
        (Compare-CIPPDlpCompliancePolicy -TenantFilter 'contoso.com' -Template $Template).State | Should -Be 'InSync'
    }

    It 'sends a list variable inside an advanced rule as two entries in valid JSON and compares in sync with the rule holding them' {
        Use-TenantVariable @{ dlptrusteddomains = @('a.contoso.com', 'b.contoso.com') }
        $Template = New-HandTemplate
        $Template.RuleParams[0] = [pscustomobject]@{ Name = 'Finance Rule'; BlockAccess = $true; AdvancedRule = (Get-AdvancedRuleText '{"ConditionName":"RecipientDomainIs","Value":["%dlptrusteddomains%"]}') }
        Set-LiveTenant -Policy $null -Rules @()
        $null = Set-CIPPDlpCompliancePolicy -TenantFilter 'contoso.com' -Template $Template -APIName 'Test'
        $Sent = (Get-SentRule 'New-DlpComplianceRule').AdvancedRule | ConvertFrom-Json
        @($Sent.Condition.SubConditions[1].Value) | Should -Be @('a.contoso.com', 'b.contoso.com')
        $Body = Get-ExoBody 'New-DlpComplianceRule'
        Get-CIPPTextReplacement -TenantFilter 'contoso.com' -Text $Body -EscapeForJson | Should -BeExactly $Body
        @((($Body | ConvertFrom-Json).CmdletInput.Parameters.AdvancedRule | ConvertFrom-Json).Condition.SubConditions[1].Value) | Should -Be @('a.contoso.com', 'b.contoso.com')
        $Live = "{`r`n  `"Version`": `"1.0`",`r`n  `"Condition`": { `"Operator`": `"And`", `"SubConditions`": [ { `"ConditionName`": `"AccessScope`", `"Value`": `"NotInOrganization`" }, { `"ConditionName`": `"RecipientDomainIs`", `"Value`": [ `"a.contoso.com`", `"b.contoso.com`" ] } ] }`r`n}"
        Set-LiveTenant -Policy (New-LivePolicy) -Rules @(New-LiveRule @{ IsAdvancedRule = $true; AdvancedRule = $Live })
        (Compare-CIPPDlpCompliancePolicy -TenantFilter 'contoso.com' -Template $Template).State | Should -Be 'InSync'
    }

    It 'keeps a value with a quote and a backslash intact in an advanced rule and in a notification text' {
        $Word = 'He said "stop" \ now'
        Use-TenantVariable @{ secretword = $Word }
        $Template = New-HandTemplate
        $Template.RuleParams[0] = [pscustomobject]@{ Name = 'Finance Rule'; BlockAccess = $true; NotifyEmailCustomText = 'Never send: %secretword%'; AdvancedRule = (Get-AdvancedRuleText '{"ConditionName":"SubjectContainsWords","Value":["%secretword%"]}') }
        Set-LiveTenant -Policy $null -Rules @()
        $null = Set-CIPPDlpCompliancePolicy -TenantFilter 'contoso.com' -Template $Template -APIName 'Test'
        $Rule = Get-SentRule 'New-DlpComplianceRule'
        @(($Rule.AdvancedRule | ConvertFrom-Json).Condition.SubConditions[1].Value) | Should -Be @($Word)
        $Rule.NotifyEmailCustomText | Should -BeExactly "Never send: $Word"
        $Body = Get-ExoBody 'New-DlpComplianceRule'
        Get-CIPPTextReplacement -TenantFilter 'contoso.com' -Text $Body -EscapeForJson | Should -BeExactly $Body
        Set-LiveTenant -Policy (New-LivePolicy) -Rules @(New-LiveRule @{ IsAdvancedRule = $true; AdvancedRule = $Rule.AdvancedRule; NotifyEmailCustomText = "Never send: $Word" })
        (Compare-CIPPDlpCompliancePolicy -TenantFilter 'contoso.com' -Template $Template).State | Should -Be 'InSync'
    }

    It 'deploys whole rule settings supplied by string and JSON variables' {
        $Advanced = Get-AdvancedRuleText '{"ConditionName":"RecipientDomainIs","Value":["trusted.contoso.com"]}'
        $Subject = '[Contoso "Finance" \ legal]'
        $ModifySubject = ConvertTo-Json -Compress -InputObject @{ ReplaceStrategy = 'Prepend'; SubjectText = $Subject }
        Use-TenantVariable @{ ruleconditions = $Advanced; subjectsetting = $ModifySubject }
        $script:VariableRows.Where({ $_.RowKey -eq 'subjectsetting' })[0].VariableType = 'json'
        $Template = New-HandTemplate
        $Template.RuleParams[0] = [pscustomobject]@{ Name = 'Finance Rule'; BlockAccess = $true; AdvancedRule = '%ruleconditions%'; ModifySubject = '%subjectsetting%' }
        Set-LiveTenant -Policy $null -Rules @()
        Set-CIPPDlpCompliancePolicy -TenantFilter 'contoso.com' -Template $Template -APIName 'Test' | Should -BeLike 'Created*'
        $Rule = Get-SentRule 'New-DlpComplianceRule'
        ($Rule.AdvancedRule | ConvertFrom-Json).Condition.SubConditions[1].Value | Should -BeExactly 'trusted.contoso.com'
        ($Rule.ModifySubject | ConvertFrom-Json).SubjectText | Should -BeExactly $Subject
        Set-LiveTenant -Policy (New-LivePolicy) -Rules @(New-LiveRule @{ IsAdvancedRule = $true; AdvancedRule = $Advanced; ModifySubject = $ModifySubject })
        (Compare-CIPPDlpCompliancePolicy -TenantFilter 'contoso.com' -Template $Template).State | Should -Be 'InSync'
    }

    It 'keeps a deep advanced condition object whole when a policy field uses a variable' {
        Use-TenantVariable @{ dlpcomment = 'Finance data at Contoso' }
        $Condition = [pscustomobject]@{ ConditionName = 'RecipientDomainIs'; Value = @('trusted.contoso.com') }
        foreach ($Level in 1..27) {
            $Condition = [pscustomobject]@{ Operator = 'And'; SubConditions = @($Condition) }
        }
        $Template = New-HandTemplate
        $Template | Add-Member -NotePropertyName Comment -NotePropertyValue '%dlpcomment%'
        $Template.RuleParams[0] = [pscustomobject]@{ Name = 'Finance Rule'; BlockAccess = $true; AdvancedRule = [pscustomobject]@{ Version = '1.0'; Condition = $Condition } }
        Set-LiveTenant -Policy $null -Rules @()
        Set-CIPPDlpCompliancePolicy -TenantFilter 'contoso.com' -Template $Template -APIName 'Test' | Should -BeLike 'Created*'
        $SentRule = (Get-SentRule 'New-DlpComplianceRule').AdvancedRule
        $LiveRule = ConvertTo-Json -InputObject $Template.RuleParams[0].AdvancedRule -Depth 100 -Compress
        $SentRule | Should -BeExactly $LiveRule
        Set-LiveTenant -Policy (New-LivePolicy @{ Comment = 'Finance data at Contoso' }) -Rules @(New-LiveRule @{ IsAdvancedRule = $true; AdvancedRule = $LiveRule })
        (Compare-CIPPDlpCompliancePolicy -TenantFilter 'contoso.com' -Template $Template).State | Should -Be 'InSync'
    }

    It 'keeps the compared subject setting through Exchange request replacement' {
        Use-TenantVariable @{ subjecttag = 'invoice-%subjecttag%' }
        $Template = New-HandTemplate
        $Template.RuleParams[0] | Add-Member -NotePropertyName ModifySubject -NotePropertyValue '{"ReplaceStrategy":"Prepend","SubjectText":"%subjecttag%"}'
        Set-LiveTenant -Policy $null -Rules @()
        Set-CIPPDlpCompliancePolicy -TenantFilter 'contoso.com' -Template $Template -APIName 'Test' | Should -BeLike 'Created*'
        $Sent = ((Get-ExoBody 'New-DlpComplianceRule') | ConvertFrom-Json).CmdletInput.Parameters.ModifySubject | ConvertFrom-Json
        $Sent.SubjectText | Should -BeExactly 'invoice-invoice-%subjecttag%'
        Set-LiveTenant -Policy (New-LivePolicy) -Rules @(New-LiveRule @{ ModifySubject = '{"ReplaceStrategy":"Prepend","SubjectText":"invoice-invoice-%subjecttag%"}' })
        (Compare-CIPPDlpCompliancePolicy -TenantFilter 'contoso.com' -Template $Template).State | Should -Be 'InSync'
    }

    It 'resolves adjacent variables without mistaking them for a notification placeholder' {
        Use-TenantVariable @{ prefix = 'Finance'; separator = ' '; suffix = 'DLP' }
        $Template = New-HandTemplate
        $Template.Name = '%prefix%%separator%%suffix%'
        Set-LiveTenant -Policy (New-LivePolicy) -Rules @(New-LiveRule)
        (Compare-CIPPDlpCompliancePolicy -TenantFilter 'contoso.com' -Template $Template).State | Should -Be 'InSync'
        Set-LiveTenant -Policy (New-LivePolicy @{ Mode = 'Enable' }) -Rules @(New-LiveRule)
        Set-CIPPDlpCompliancePolicy -TenantFilter 'contoso.com' -Template $Template -APIName 'Test' | Should -BeLike 'Updated*'
        $script:Sent.Where({ $_.Cmdlet -eq 'Set-DlpCompliancePolicy' })[0].Params.Identity | Should -BeExactly 'Finance DLP'
    }

    It 'takes the policy mode from a variable' {
        Use-TenantVariable @{ dlpmode = 'Enable' }
        $Template = New-HandTemplate
        $Template.Mode = '%dlpmode%'
        Set-LiveTenant -Policy $null -Rules @()
        $null = Set-CIPPDlpCompliancePolicy -TenantFilter 'contoso.com' -Template $Template -APIName 'Test'
        $script:Sent.Where({ $_.Cmdlet -eq 'New-DlpCompliancePolicy' })[0].Params.Mode | Should -Be 'Enable'
        Set-LiveTenant -Policy (New-LivePolicy @{ Mode = 'Enable' }) -Rules @(New-LiveRule)
        (Compare-CIPPDlpCompliancePolicy -TenantFilter 'contoso.com' -Template $Template).State | Should -Be 'InSync'
        Set-LiveTenant -Policy (New-LivePolicy) -Rules @(New-LiveRule)
        $Difference = (Compare-CIPPDlpCompliancePolicy -TenantFilter 'contoso.com' -Template $Template).Differences
        $Difference.Field | Should -Be @('Mode')
        $Difference.Expected | Should -Be 'Enable'
    }

    It 'uses the same resolved mode to plan and write new policy coverage when the variable cache expires' {
        Use-TenantVariable @{ dlpmode = 'TestWithoutNotifications' }
        $Template = New-HandTemplate
        $Template.Mode = '%dlpmode%'
        $Template | Add-Member -NotePropertyName OneDriveLocation -NotePropertyValue 'All'
        Set-LiveTenant -Policy (New-LivePolicy @{ Mode = 'Enable' }) -Rules @(New-LiveRule)
        Mock New-ExoRequest {
            $script:VariableRows[0].Value = 'Enable'
            $script:CIPPVariableMemo.Expires = [datetime]::UtcNow.AddSeconds(-1)
            @($script:LiveRules)
        } -ParameterFilter { $cmdlet -eq 'Get-DlpComplianceRule' }
        Set-CIPPDlpCompliancePolicy -TenantFilter 'contoso.com' -Template $Template -APIName 'Test' | Should -BeLike 'Updated*'
        $Set = $script:Sent.Where({ $_.Cmdlet -eq 'Set-DlpCompliancePolicy' })[0].Params
        $Set.AddOneDriveLocation | Should -Be 'All'
        $Set.Mode | Should -Be 'TestWithoutNotifications'
    }

    It 'keeps a policy mode given as a variable when a template is saved' {
        $Template = New-HandTemplate
        $Template.Mode = '%dlpmode%'
        (Invoke-Capture @{ PowerShellCommand = ($Template | ConvertTo-Json -Depth 10) }).StatusCode | Should -Be 200
        ($script:LastEntity.JSON | ConvertFrom-Json).Mode | Should -BeExactly '%dlpmode%'
    }

    It 'refuses before any write, and does not grade, when the mode variable has no valid value for the tenant' -ForEach @(
        @{ Variables = @{} }
        @{ Variables = @{ dlpmode = 'Enabled' } }
        @{ Variables = @{ dlpmode = @('Enable', 'Disable') } }
        @{ Variables = @{ dlpmode = @('Enable') } }
    ) {
        Use-TenantVariable $Variables
        $Template = New-HandTemplate
        $Template.Mode = '%dlpmode%'
        Set-LiveTenant -Policy $null -Rules @()
        Set-CIPPDlpCompliancePolicy -TenantFilter 'contoso.com' -Template $Template -APIName 'Test' | Should -BeLike "Could not deploy*policy mode '%dlpmode%' has no valid value*"
        $script:Sent.Where({ $_.Cmdlet -notlike 'Get-*' }).Count | Should -Be 0
        Set-LiveTenant -Policy (New-LivePolicy) -Rules @(New-LiveRule)
        { Compare-CIPPDlpCompliancePolicy -TenantFilter 'contoso.com' -Template $Template } | Should -Throw "*policy mode '%dlpmode%' has no valid value*"
    }

    It 'keeps Microsoft''s notification placeholders out of what is resolved and compared when a custom variable has the same name' {
        Use-TenantVariable @{ AppliedActions = 'replaced'; ContentURL = 'replaced'; alertmailbox = 'soc@contoso.com' }
        $Text = 'Blocked: %%AppliedActions%% for %%ContentURL%%. Ask %alertmailbox%.'
        $Template = New-HandTemplate
        $Template.RuleParams[0] | Add-Member -NotePropertyName NotifyEmailCustomText -NotePropertyValue $Text
        Set-LiveTenant -Policy $null -Rules @()
        $null = Set-CIPPDlpCompliancePolicy -TenantFilter 'contoso.com' -Template $Template -APIName 'Test'
        (Get-SentRule 'New-DlpComplianceRule').NotifyEmailCustomText | Should -BeExactly 'Blocked: %%AppliedActions%% for %%ContentURL%%. Ask soc@contoso.com.'
        Set-LiveTenant -Policy (New-LivePolicy) -Rules @(New-LiveRule @{ NotifyEmailCustomText = 'Blocked: %%AppliedActions%% for %%ContentURL%%. Ask soc@contoso.com.' })
        (Compare-CIPPDlpCompliancePolicy -TenantFilter 'contoso.com' -Template $Template).State | Should -Be 'InSync'
    }

    It 'sends Microsoft''s notification placeholders as written when a custom variable has the same name: <Case>' -ForEach @(
        @{ Case = 'no other variable'; Text = 'Owner: %%SiteAdmin%%. Sent by %%UserEmail%%.'; Expected = 'Owner: %%SiteAdmin%%. Sent by %%UserEmail%%.' }
        @{ Case = 'beside a variable'; Text = 'Owner: %%SiteAdmin%%. Ask %alertmailbox%.'; Expected = 'Owner: %%SiteAdmin%%. Ask soc@contoso.com.' }
    ) {
        Use-TenantVariable @{ siteadmin = 'admin@contoso.com'; useremail = 'user@contoso.com'; alertmailbox = 'soc@contoso.com' }
        $Template = New-HandTemplate
        $Template.RuleParams[0] | Add-Member -NotePropertyName NotifyEmailCustomText -NotePropertyValue $Text
        Set-LiveTenant -Policy $null -Rules @()
        Set-CIPPDlpCompliancePolicy -TenantFilter 'contoso.com' -Template $Template -APIName 'Test' | Should -BeLike 'Created*'
        ((Get-ExoBody 'New-DlpComplianceRule') | ConvertFrom-Json).CmdletInput.Parameters.NotifyEmailCustomText | Should -BeExactly $Expected
        Set-LiveTenant -Policy (New-LivePolicy) -Rules @(New-LiveRule @{ NotifyEmailCustomText = 'Owner: the site admin.' })
        Set-CIPPDlpCompliancePolicy -TenantFilter 'contoso.com' -Template $Template -APIName 'Test' | Should -BeLike 'Updated*'
        ((Get-ExoBody 'Set-DlpComplianceRule') | ConvertFrom-Json).CmdletInput.Parameters.NotifyEmailCustomText | Should -BeExactly $Expected
        Set-LiveTenant -Policy (New-LivePolicy) -Rules @(New-LiveRule @{ NotifyEmailCustomText = $Expected })
        (Compare-CIPPDlpCompliancePolicy -TenantFilter 'contoso.com' -Template $Template).State | Should -Be 'InSync'
    }

    It 'sends a value that still names a variable after resolution as resolved, on every write and on the rule read' {
        Use-TenantVariable @{ dlptag = 'Fin-%dlptag%' }
        $Name = 'DLP Fin-Fin-%dlptag%'
        $Template = New-HandTemplate
        $Template.Name = 'DLP %dlptag%'
        $Template | Add-Member -NotePropertyName Comment -NotePropertyValue 'Owned by %dlptag%'
        $Template.RuleParams[0] | Add-Member -NotePropertyName NotifyEmailCustomText -NotePropertyValue 'Tag %dlptag%'
        Set-LiveTenant -Policy $null -Rules @()
        Set-CIPPDlpCompliancePolicy -TenantFilter 'contoso.com' -Template $Template -APIName 'Test' | Should -BeLike 'Created*'
        $Policy = ((Get-ExoBody 'New-DlpCompliancePolicy') | ConvertFrom-Json).CmdletInput.Parameters
        $Policy.Name | Should -BeExactly $Name
        $Policy.Comment | Should -BeExactly 'Owned by Fin-Fin-%dlptag%'
        $Rule = ((Get-ExoBody 'New-DlpComplianceRule') | ConvertFrom-Json).CmdletInput.Parameters
        $Rule.Policy | Should -BeExactly $Name
        $Rule.NotifyEmailCustomText | Should -BeExactly 'Tag Fin-Fin-%dlptag%'
        Set-LiveTenant -Policy (New-LivePolicy @{ Name = $Name; Comment = 'Owned by finance' }) -Rules @(New-LiveRule @{ ParentPolicyName = $Name; NotifyEmailCustomText = 'Tag finance' })
        Set-CIPPDlpCompliancePolicy -TenantFilter 'contoso.com' -Template $Template -APIName 'Test' | Should -BeLike 'Updated*'
        $Policy = ((Get-ExoBody 'Set-DlpCompliancePolicy') | ConvertFrom-Json).CmdletInput.Parameters
        $Policy.Identity | Should -BeExactly $Name
        $Policy.Comment | Should -BeExactly 'Owned by Fin-Fin-%dlptag%'
        ((Get-ExoBody 'Set-DlpComplianceRule') | ConvertFrom-Json).CmdletInput.Parameters.NotifyEmailCustomText | Should -BeExactly 'Tag Fin-Fin-%dlptag%'
        Set-LiveTenant -Policy (New-LivePolicy @{ Name = $Name; Comment = 'Owned by Fin-Fin-%dlptag%' }) -Rules @(New-LiveRule @{ ParentPolicyName = $Name; NotifyEmailCustomText = 'Tag Fin-Fin-%dlptag%' })
        Mock New-ExoRequest {
            $Policy = ((Get-ExoBody $cmdlet ([pscustomobject]@{ Tenant = $tenantid; Params = $cmdParams; Skip = $SkipTextReplacement.IsPresent })) | ConvertFrom-Json).CmdletInput.Parameters.Policy
            @($script:LiveRules).Where({ $_.ParentPolicyName -eq $Policy })
        } -ParameterFilter { $cmdlet -eq 'Get-DlpComplianceRule' }
        (Compare-CIPPDlpCompliancePolicy -TenantFilter 'contoso.com' -Template $Template).State | Should -Be 'InSync'
    }

    It 'reads a rule back after clearing a recipient condition by its name as resolved' {
        Use-TenantVariable @{ dlptag = 'Fin-%dlptag%' }
        $script:ReadBackName = 'Rule Fin-Fin-%dlptag%'
        $Template = New-HandTemplate
        $Template.RuleParams[0].Name = 'Rule %dlptag%'
        $Template | Add-Member -NotePropertyName CompleteSnapshot -NotePropertyValue $true
        Set-LiveTenant -Policy (New-LivePolicy) -Rules @(New-LiveRule @{ Name = $script:ReadBackName; FromMemberOf = @('finance@contoso.com') })
        Mock New-ExoRequest {
            $Identity = ((Get-ExoBody $cmdlet ([pscustomobject]@{ Tenant = $tenantid; Params = $cmdParams; Skip = $SkipTextReplacement.IsPresent })) | ConvertFrom-Json).CmdletInput.Parameters.Identity
            @(New-LiveRule @{ Name = $script:ReadBackName }).Where({ $_.Name -eq $Identity })
        } -ParameterFilter { $cmdlet -eq 'Get-DlpComplianceRule' -and $cmdParams.Identity }
        Set-CIPPDlpCompliancePolicy -TenantFilter 'contoso.com' -Template $Template -APIName 'Test' | Should -BeExactly "Updated DLP compliance policy 'Finance DLP' in contoso.com. Rules: updated rule '$($script:ReadBackName)'."
    }

    It 'sends an advanced rule and a rule setting stored as JSON text with plain percent signs' {
        Use-TenantVariable @{ pattern = 'invoice'; company = 'Contoso'; policyname = 'replaced' }
        $Escape = [string][char]92 + 'u0025'
        $Template = New-HandTemplate
        $Template.RuleParams[0] = [pscustomobject]@{
            Name                = 'Finance Rule'
            BlockAccess         = $true
            ApplyHtmlDisclaimer = '{"DisclaimerText":"<table width=\"100%\"><tr><td>%company% %20b%</td></tr></table>","FallbackAction":"Wrap","Location":"Append"}'
            AdvancedRule        = (Get-AdvancedRuleText '{"ConditionName":"SubjectContainsWords","Value":["%pattern%","100%","%20b%","%%PolicyName%%"]}')
        }
        Set-LiveTenant -Policy $null -Rules @()
        Set-CIPPDlpCompliancePolicy -TenantFilter 'contoso.com' -Template $Template -APIName 'Test' | Should -BeLike 'Created*'
        $Wire = ((Get-ExoBody 'New-DlpComplianceRule') | ConvertFrom-Json).CmdletInput.Parameters
        $Wire.AdvancedRule.Contains($Escape) | Should -BeFalse
        $Wire.ApplyHtmlDisclaimer.Contains($Escape) | Should -BeFalse
        @(($Wire.AdvancedRule | ConvertFrom-Json).Condition.SubConditions[1].Value) | Should -Be @('invoice', '100%', '%20b%', '%%PolicyName%%')
        ($Wire.ApplyHtmlDisclaimer | ConvertFrom-Json).DisclaimerText | Should -BeExactly '<table width="100%"><tr><td>Contoso %20b%</td></tr></table>'
        Set-LiveTenant -Policy (New-LivePolicy) -Rules @(New-LiveRule @{ IsAdvancedRule = $true; AdvancedRule = $Wire.AdvancedRule; ApplyHtmlDisclaimer = $Wire.ApplyHtmlDisclaimer })
        (Compare-CIPPDlpCompliancePolicy -TenantFilter 'contoso.com' -Template $Template).State | Should -Be 'InSync'
    }

    It 'puts each rule''s advanced rule and JSON text settings back on that rule' {
        Use-TenantVariable @{ pattern = 'invoice'; company = 'Contoso'; policyname = 'replaced' }
        $Template = New-HandTemplate
        $Template.RuleParams = @(
            [pscustomobject]@{ Name = 'Plain Rule'; SubjectContainsWords = @('payroll'); BlockAccess = $true }
            [pscustomobject]@{ Name = 'Finance Rule'; BlockAccess = $true; ApplyHtmlDisclaimer = '{"DisclaimerText":"%company% confidential, 100% internal","FallbackAction":"Wrap","Location":"Append"}'; AdvancedRule = (Get-AdvancedRuleText '{"ConditionName":"SubjectContainsWords","Value":["%pattern%","%%PolicyName%%"]}') }
        )
        Set-LiveTenant -Policy $null -Rules @()
        Set-CIPPDlpCompliancePolicy -TenantFilter 'contoso.com' -Template $Template -APIName 'Test' | Should -BeLike 'Created*'
        $Calls = $script:Sent.Where({ $_.Cmdlet -eq 'New-DlpComplianceRule' })
        $Plain = $Calls.Where({ $_.Params.Name -eq 'Plain Rule' })[0].Params
        @($Plain.SubjectContainsWords) | Should -Be @('payroll')
        $Plain.ContainsKey('AdvancedRule') | Should -BeFalse
        $Plain.ContainsKey('ApplyHtmlDisclaimer') | Should -BeFalse
        $Wire = ((Get-ExoBody 'New-DlpComplianceRule' $Calls.Where({ $_.Params.Name -eq 'Finance Rule' })[0]) | ConvertFrom-Json).CmdletInput.Parameters
        ($Wire.ApplyHtmlDisclaimer | ConvertFrom-Json).DisclaimerText | Should -BeExactly 'Contoso confidential, 100% internal'
        @(($Wire.AdvancedRule | ConvertFrom-Json).Condition.SubConditions[1].Value) | Should -Be @('invoice', '%%PolicyName%%')
    }

    It 'refuses before any write, and does not grade, when collection variables move a rule that holds an advanced rule: <Case>' -ForEach @(
        @{ Case = 'another rule shifts into its place'; Rules = @(
                [ordered]@{ Name = 'Rule 0'; BlockAccess = $true; Comment = '%c0%' }
                [ordered]@{ Name = 'Rule 1'; BlockAccess = $true; Word = '%w1%' }
                [ordered]@{ Name = 'Rule 2'; BlockAccess = $true; Comment = '%c2%' }
            ); Message = '*variable changes the rules in the template*' }
        @{ Case = 'a rule copied onto another rule'; Rules = @(
                [ordered]@{ Name = 'Rule 0'; Comment = '%c0%'; Word = '%w0%' }
                [ordered]@{ Name = '%c2%'; BlockAccess = $true; Word = '%w1%' }
            ); Message = "*setting 'Comment' of rule 'Rule 0' says nothing*" }
    ) {
        Use-TenantVariable @{ c0 = @(); c2 = @('Rule 2A', 'Rule 2B'); w0 = 'ONLY_RULE_0'; w1 = 'ONLY_RULE_1' }
        foreach ($Name in 'c0', 'c2') { $script:VariableRows.Where({ $_.RowKey -eq $Name })[0].VariableType = 'collection' }
        $Template = New-HandTemplate
        $Template.RuleParams = @(foreach ($Rule in $Rules) {
                $Copy = [ordered]@{}
                foreach ($Key in $Rule.Keys) { if ($Key -eq 'Word') { $Copy.AdvancedRule = Get-AdvancedRuleText "{`"ConditionName`":`"SubjectContainsWords`",`"Value`":[`"$($Rule.Word)`"]}" } else { $Copy[$Key] = $Rule[$Key] } }
                [pscustomobject]$Copy
            })
        Set-LiveTenant -Policy $null -Rules @()
        Set-CIPPDlpCompliancePolicy -TenantFilter 'contoso.com' -Template $Template -APIName 'Test' | Should -BeLike "Could not deploy*$Message"
        $script:Sent.Where({ $_.Cmdlet -notlike 'Get-*' }).Count | Should -Be 0
        Set-LiveTenant -Policy (New-LivePolicy) -Rules @(New-LiveRule)
        { Compare-CIPPDlpCompliancePolicy -TenantFilter 'contoso.com' -Template $Template } | Should -Throw $Message -ExceptionType ([System.ArgumentException])
    }

    It 'does not replace a resolved advanced rule a second time, and sends free text with a percent sign as written' {
        Use-TenantVariable @{ pattern = 'invoice-%pattern%' }
        $Template = New-HandTemplate
        $Template.RuleParams[0] = [pscustomobject]@{ Name = 'Finance Rule'; BlockAccess = $true; NotifyEmailCustomText = 'Up to 100% of the %20b% budget'; AdvancedRule = (Get-AdvancedRuleText '{"ConditionName":"SubjectContainsWords","Value":["%pattern%"]}') }
        Set-LiveTenant -Policy $null -Rules @()
        $null = Set-CIPPDlpCompliancePolicy -TenantFilter 'contoso.com' -Template $Template -APIName 'Test'
        $Rule = Get-SentRule 'New-DlpComplianceRule'
        $Rule.NotifyEmailCustomText | Should -BeExactly 'Up to 100% of the %20b% budget'
        @(($Rule.AdvancedRule | ConvertFrom-Json).Condition.SubConditions[1].Value) | Should -Be @('invoice-invoice-%pattern%')
        $Wire = ((Get-ExoBody 'New-DlpComplianceRule') | ConvertFrom-Json).CmdletInput.Parameters
        $Wire.NotifyEmailCustomText | Should -BeExactly 'Up to 100% of the %20b% budget'
        @(($Wire.AdvancedRule | ConvertFrom-Json).Condition.SubConditions[1].Value) | Should -Be @('invoice-invoice-%pattern%')
        Set-LiveTenant -Policy (New-LivePolicy) -Rules @(New-LiveRule @{ IsAdvancedRule = $true; AdvancedRule = (Get-AdvancedRuleText '{"ConditionName":"SubjectContainsWords","Value":["invoice-invoice-%pattern%"]}'); NotifyEmailCustomText = 'Up to 100% of the %20b% budget' })
        (Compare-CIPPDlpCompliancePolicy -TenantFilter 'contoso.com' -Template $Template).State | Should -Be 'InSync'
    }

    It 'sends a variable the tenant does not have as written' {
        $Template = New-HandTemplate
        $Template.RuleParams[0] | Add-Member -NotePropertyName NotifyEmailCustomText -NotePropertyValue 'Ask %helpdeskmailbox%.'
        Set-LiveTenant -Policy $null -Rules @()
        $null = Set-CIPPDlpCompliancePolicy -TenantFilter 'contoso.com' -Template $Template -APIName 'Test'
        (Get-SentRule 'New-DlpComplianceRule').NotifyEmailCustomText | Should -BeExactly 'Ask %helpdeskmailbox%.'
        Set-LiveTenant -Policy (New-LivePolicy) -Rules @(New-LiveRule @{ NotifyEmailCustomText = 'Ask %helpdeskmailbox%.' })
        (Compare-CIPPDlpCompliancePolicy -TenantFilter 'contoso.com' -Template $Template).State | Should -Be 'InSync'
    }

    It 'decides what the deploy writes from the template resolved once, as the drift grade does' {
        Use-TenantVariable @{ dlptag = 'Fin-%dlptag%' }
        $Template = New-HandTemplate
        $Template | Add-Member -NotePropertyName Comment -NotePropertyValue 'Owned by %dlptag%'
        $Comment = (Resolve-CIPPDlpTemplate -Template $Template -TenantFilter 'contoso.com').Comment
        Set-LiveTenant -Policy (New-LivePolicy @{ Comment = $Comment; Mode = 'Enable' }) -Rules @(New-LiveRule)
        (Compare-CIPPDlpCompliancePolicy -TenantFilter 'contoso.com' -Template $Template).Differences.Field | Should -Be @('Mode')
        Set-CIPPDlpCompliancePolicy -TenantFilter 'contoso.com' -Template $Template -APIName 'Test' | Should -BeLike 'Updated*'
        $Sent = $script:Sent.Where({ $_.Cmdlet -eq 'Set-DlpCompliancePolicy' })[0].Params
        $Sent.Mode | Should -Be 'TestWithoutNotifications'
        $Sent.ContainsKey('Comment') | Should -BeFalse
    }

    It 'makes no replacement call for a template without a variable' {
        Mock Get-CIPPTextReplacement { $Text }
        Set-LiveTenant -Policy (New-LivePolicy) -Rules @(New-LiveRule)
        (Compare-CIPPDlpCompliancePolicy -TenantFilter 'contoso.com' -Template (New-HandTemplate)).State | Should -Be 'InSync'
        Set-CIPPDlpCompliancePolicy -TenantFilter 'contoso.com' -Template (New-HandTemplate) -APIName 'Test' | Should -BeLike "DLP compliance policy 'Finance DLP' in contoso.com already has everything the template sets, so nothing was written."
        Should -Invoke Get-CIPPTextReplacement -Times 0 -Exactly
    }

    It 'grades the tenant''s value in the baseline hook and deploys it from the executor' {
        Use-TenantVariable @{ alertmailbox = 'soc@contoso.com' }
        $Template = New-HandTemplate
        $Template.RuleParams[0] | Add-Member -NotePropertyName GenerateIncidentReport -NotePropertyValue @('%alertmailbox%')
        $Row = [pscustomobject]@{ JSON = (ConvertTo-Json -InputObject $Template -Depth 10) }
        Mock Get-CIPPAzDataTableEntity { $Row } -ParameterFilter { "$Filter".Contains("'DlpCompliancePolicyTemplate'") }
        $Item = [pscustomobject]@{ Variables = [pscustomobject]@{ dlpCompliancePolicyTemplate = 'dlp-guid-1' } }
        Set-LiveTenant -Policy (New-LivePolicy) -Rules @(New-LiveRule @{ GenerateIncidentReport = @('soc@contoso.com') })
        @((Get-CIPPBaselineDlpCompliancePolicyTemplateState -Item $Item -TenantFilter 'contoso.com').Current.nonCompliantDlpPolicies) | Should -BeNullOrEmpty
        $script:LiveRules = @(New-LiveRule @{ GenerateIncidentReport = @('old@contoso.com') })
        $Prepared = Get-CIPPBaselineDlpCompliancePolicyTemplateState -Item $Item -TenantFilter 'contoso.com'
        @($Prepared.Current.nonCompliantDlpPolicies)[0].Fields | Should -Be @("Rule 'Finance Rule'/GenerateIncidentReport")
        Invoke-CIPPBaselineDlpCompliancePolicyTemplate -Remediate ([pscustomobject]@{}) -TenantFilter 'contoso.com' -Current $Prepared.Current
        @((Get-SentRule).GenerateIncidentReport) | Should -Be @('soc@contoso.com')
    }

    It 'deploys each tenant''s own value from the deploy drawer' {
        Use-TenantVariable @{ alertmailbox = 'soc@contoso.com' } -TenantFilter 'contoso.com'
        Use-TenantVariable @{ alertmailbox = 'soc@fabrikam.com' } -TenantFilter 'fabrikam.com'
        $Template = New-HandTemplate
        $Template.RuleParams[0] | Add-Member -NotePropertyName GenerateIncidentReport -NotePropertyValue @('%alertmailbox%')
        $script:Sent = [System.Collections.Generic.List[object]]::new()
        Mock New-ExoRequest { $script:Sent.Add([pscustomobject]@{ Tenant = $tenantid; Cmdlet = $cmdlet; Params = $cmdParams }) }
        Mock New-ExoRequest { } -ParameterFilter { $cmdlet -in 'Get-DlpCompliancePolicy', 'Get-DlpComplianceRule' }
        $Response = Invoke-AddDlpCompliancePolicy -Request ([pscustomobject]@{
                Params  = @{ CIPPEndpoint = 'AddDlpCompliancePolicy' }
                Headers = @{}
                Body    = [pscustomobject]@{ PowerShellCommand = (ConvertTo-Json -InputObject $Template -Depth 10); selectedTenants = @([pscustomobject]@{ value = 'contoso.com' }, [pscustomobject]@{ value = 'fabrikam.com' }) }
            }) -TriggerMetadata $null
        $Response.StatusCode | Should -Be 200
        foreach ($Tenant in @('contoso.com', 'fabrikam.com')) {
            @($script:Sent.Where({ $_.Tenant -eq $Tenant -and $_.Cmdlet -eq 'New-DlpComplianceRule' })[0].Params.GenerateIncidentReport) | Should -Be @("soc@$Tenant")
        }
    }

    It 'refuses before any write, and does not grade, when a setting says nothing for the tenant once its variables are filled in: <Setting>' -ForEach @(
        @{ Setting = 'a policy scope list'; Policy = @{ ExchangeSenderMemberOf = @('%blocked%') }; Rule = @{}; Message = "*setting 'ExchangeSenderMemberOf' says nothing for this tenant*" }
        @{ Setting = 'a policy scope filled by the variable'; Policy = @{ ExchangeSenderMemberOf = '%blocked%' }; Rule = @{}; Message = "*setting 'ExchangeSenderMemberOf' says nothing for this tenant*" }
        @{ Setting = 'a rule condition'; Policy = @{}; Rule = @{ AccessScope = 'NotInOrganization'; RecipientDomainIs = @('%blocked%') }; Message = "*setting 'RecipientDomainIs' of rule 'Finance Rule' says nothing for this tenant*" }
        @{ Setting = 'a list inside a rule setting stored as JSON text'; Policy = @{}; Rule = @{ HeaderContainsWords = '{"X-Tag":["%blocked%"]}' }; Message = "*setting 'HeaderContainsWords' of rule 'Finance Rule' says nothing for this tenant*" }
        @{ Setting = 'a value list inside an advanced rule'; Policy = @{}; Rule = @{ AdvancedRule = '{"Version":"1.0","Condition":{"Operator":"And","SubConditions":[{"ConditionName":"AccessScope","Value":"NotInOrganization"},{"ConditionName":"RecipientDomainIs","Value":["%blocked%"]}]}}' }; Message = "*setting 'AdvancedRule' of rule 'Finance Rule' resolved to an empty list*" }
        @{ Setting = 'a description that is only a variable with an empty value'; Variables = @{ note = '' }; Policy = @{ Comment = '%note%' }; Rule = @{}; Message = "*setting 'Comment' says nothing for this tenant*" }
        @{ Setting = 'a rule condition whose only entry is a variable with an empty value'; Variables = @{ dom = '' }; Policy = @{}; Rule = @{ AccessScope = 'NotInOrganization'; RecipientDomainIs = @('%dom%') }; Message = "*setting 'RecipientDomainIs' of rule 'Finance Rule' says nothing for this tenant*" }
        @{ Setting = 'a rule setting stored as JSON text emptied to an empty object'; Variables = @{ hdr = '{}' }; Policy = @{}; Rule = @{ AccessScope = 'NotInOrganization'; HeaderContainsWords = '%hdr%' }; Message = "*setting 'HeaderContainsWords' of rule 'Finance Rule' says nothing for this tenant*" }
        @{ Setting = 'a rule setting stored as JSON text whose only entry is null'; Variables = @{ hdr = '{"X-Tag":null}' }; Types = @{ hdr = 'json' }; Policy = @{}; Rule = @{ AccessScope = 'NotInOrganization'; HeaderContainsWords = '%hdr%' }; Message = "*setting 'HeaderContainsWords' of rule 'Finance Rule' says nothing for this tenant*" }
        @{ Setting = 'a rule setting stored as JSON text whose only entry is false'; Variables = @{ flag = 'false' }; Types = @{ flag = 'boolean' }; Policy = @{}; Rule = @{ AccessScope = 'NotInOrganization'; HeaderContainsWords = '{"X-Tag":"%flag%"}' }; Message = "*setting 'HeaderContainsWords' of rule 'Finance Rule' says nothing for this tenant*" }
    ) {
        Use-TenantVariable ($Variables ?? @{ blocked = @() })
        foreach ($Name in $Types.Keys) { $script:VariableRows.Where({ $_.RowKey -eq $Name })[0].VariableType = $Types[$Name] }
        $Template = New-HandTemplate
        foreach ($Key in $Policy.Keys) { $Template | Add-Member -NotePropertyName $Key -NotePropertyValue $Policy[$Key] -Force }
        foreach ($Key in $Rule.Keys) { $Template.RuleParams[0] | Add-Member -NotePropertyName $Key -NotePropertyValue $Rule[$Key] -Force }
        Set-LiveTenant -Policy $null -Rules @()
        Set-CIPPDlpCompliancePolicy -TenantFilter 'contoso.com' -Template $Template -APIName 'Test' | Should -BeLike "Could not deploy*$Message"
        $script:Sent.Where({ $_.Cmdlet -notlike 'Get-*' }).Count | Should -Be 0
        Set-LiveTenant -Policy (New-LivePolicy) -Rules @(New-LiveRule)
        { Compare-CIPPDlpCompliancePolicy -TenantFilter 'contoso.com' -Template $Template } | Should -Throw $Message
    }

    It 'refuses a device rule whose sensitive service domain group <Case> resolves to empty' -ForEach @(
        @{ Case = 'ID'; Value = ''; Groups = @([pscustomobject]@{ id = '%domainGroup%'; priority = '1'; action = 'Block' }); Reason = 'lists a sensitive service domain group without an ID' }
        @{ Case = 'list'; Value = @(); Groups = '%domainGroup%'; Reason = 'has an empty sensitive service domain group list' }
    ) {
        Use-TenantVariable @{ domainGroup = $Value }
        $Template = New-HandTemplate
        $Template.RuleParams[0] | Add-Member -NotePropertyName EndpointDlpRestrictions -NotePropertyValue @([pscustomobject]@{
                setting = 'CloudEgress'; value = 'Audit'
                cloudEgressGroup = $Groups
            })
        Set-LiveTenant -Policy $null -Rules @()

        $Message = "DLP rule setting 'EndpointDlpRestrictions' $Reason."
        Set-CIPPDlpCompliancePolicy -TenantFilter 'contoso.com' -Template $Template -APIName 'Test' | Should -BeLike "Could not deploy*$Message*"
        $script:Sent.Count | Should -Be 0
        { Compare-CIPPDlpCompliancePolicy -TenantFilter 'contoso.com' -Template $Template } | Should -Throw "*$Message*" -ExceptionType ([System.ArgumentException])
    }

    It 'refuses before any write or grade when a variable empties a location object' {
        Use-TenantVariable @{ sitename = ' ' }
        $Template = New-HandTemplate
        $Template | Add-Member -NotePropertyName SharePointLocation -NotePropertyValue @([pscustomobject]@{ Name = '%sitename%' })
        Set-LiveTenant -Policy (New-LivePolicy) -Rules @(New-LiveRule)
        Set-CIPPDlpCompliancePolicy -TenantFilter 'contoso.com' -Template $Template -APIName 'Test' | Should -BeLike "*setting 'SharePointLocation' says nothing for this tenant*"
        $script:Sent.Where({ $_.Cmdlet -notlike 'Get-*' }).Count | Should -Be 0
        { Compare-CIPPDlpCompliancePolicy -TenantFilter 'contoso.com' -Template $Template } | Should -Throw "*setting 'SharePointLocation' says nothing for this tenant*"
    }

    It 'deploys a setting whose empty list was written in the template, next to a list variable with entries' {
        Use-TenantVariable @{ blocked = @('x-block') }
        $Template = New-HandTemplate
        $Template.RuleParams[0] | Add-Member -NotePropertyName HeaderContainsWords -NotePropertyValue '{"X-Empty":[],"X-Tag":["%blocked%"]}'
        Set-LiveTenant -Policy $null -Rules @()
        Set-CIPPDlpCompliancePolicy -TenantFilter 'contoso.com' -Template $Template -APIName 'Test' | Should -BeLike 'Created*'
        (Get-SentRule 'New-DlpComplianceRule').HeaderContainsWords | Should -BeExactly '{"X-Tag":["x-block"]}'
    }

    It 'refuses before any write, and does not grade, when a variable adds or removes rules or conditions or breaks an advanced rule: <Case>' -ForEach @(
        @{ Case = 'a collection variable with no entries in a rule'; Values = @{ col = @() }; Types = @{ col = 'collection' }; Rule = @{ Name = 'Finance Rule'; BlockAccess = $true; EncryptRMSTemplate = '%col%' }; Message = '*number of rules in the template from 1 to 0*' }
        @{ Case = 'a collection variable with two entries in a rule'; Values = @{ col = @('Encrypt', 'Do Not Forward') }; Types = @{ col = 'collection' }; Rule = @{ Name = 'Finance Rule'; BlockAccess = $true; EncryptRMSTemplate = '%col%' }; Message = '*number of rules in the template from 1 to 2*' }
        @{ Case = 'a collection variable with no entries in a condition'; Values = @{ col = @() }; Types = @{ col = 'collection' }; Rule = @{ Name = 'Finance Rule'; BlockAccess = $true; AdvancedRule = '{"Version":"1.0","Condition":{"Operator":"And","SubConditions":[{"ConditionName":"AccessScope","Value":"NotInOrganization"},{"ConditionName":"RecipientDomainIs","Value":"%col%"}]}}' }; Message = "*conditions in the advanced rule of rule 'Finance Rule' from 'AccessScope, RecipientDomainIs' to 'AccessScope'*" }
        @{ Case = 'a collection variable with two entries in a condition'; Values = @{ col = @('a.contoso.com', 'b.contoso.com') }; Types = @{ col = 'collection' }; Rule = @{ Name = 'Finance Rule'; BlockAccess = $true; AdvancedRule = '{"Version":"1.0","Condition":{"Operator":"And","SubConditions":[{"ConditionName":"AccessScope","Value":"NotInOrganization"},{"ConditionName":"RecipientDomainIs","Value":"%col%"}]}}' }; Message = "*conditions in the advanced rule of rule 'Finance Rule' from 'AccessScope, RecipientDomainIs' to 'AccessScope, RecipientDomainIs, RecipientDomainIs'*" }
        @{ Case = 'a whole advanced rule variable holding a variable with a quote'; Values = @{ ruleconditions = '{"Version":"1.0","Condition":{"ConditionName":"SubjectContainsWords","Value":["%secret%"]}}'; secret = 'He said "stop"' }; Types = @{}; Rule = @{ Name = 'Finance Rule'; BlockAccess = $true; AdvancedRule = '%ruleconditions%' }; Message = "*setting 'AdvancedRule' of rule 'Finance Rule' is not valid JSON*" }
        @{ Case = 'a whole advanced rule variable that gives a list'; Values = @{ adv = @('a', 'b') }; Types = @{}; Rule = @{ Name = 'Finance Rule'; BlockAccess = $true; AdvancedRule = '%adv%' }; Message = "*setting 'AdvancedRule' of rule 'Finance Rule' is not valid JSON*" }
        @{ Case = 'a whole advanced rule variable that gives true'; Values = @{ adv = 'true' }; Types = @{ adv = 'boolean' }; Rule = @{ Name = 'Finance Rule'; BlockAccess = $true; AdvancedRule = '%adv%' }; Message = "*setting 'AdvancedRule' of rule 'Finance Rule' is not valid JSON*" }
        @{ Case = 'an integer variable as a header name'; Values = @{ hname = '123' }; Types = @{ hname = 'integer' }; Rule = @{ Name = 'Finance Rule'; BlockAccess = $true; HeaderContainsWords = '{"%hname%":["val"]}' }; Message = "*setting 'HeaderContainsWords' must be a JSON object of names and values*" }
    ) {
        Use-TenantVariable $Values
        foreach ($Name in $Types.Keys) { $script:VariableRows.Where({ $_.RowKey -eq $Name })[0].VariableType = $Types[$Name] }
        $Template = New-HandTemplate
        $Template.RuleParams[0] = [pscustomobject]$Rule
        Set-LiveTenant -Policy $null -Rules @()
        Set-CIPPDlpCompliancePolicy -TenantFilter 'contoso.com' -Template $Template -APIName 'Test' | Should -BeLike "Could not deploy*$Message"
        $script:Sent.Where({ $_.Cmdlet -notlike 'Get-*' }).Count | Should -Be 0
        Set-LiveTenant -Policy (New-LivePolicy) -Rules @(New-LiveRule)
        { Compare-CIPPDlpCompliancePolicy -TenantFilter 'contoso.com' -Template $Template } | Should -Throw $Message
    }

    It 'sends a template without a variable that holds lone percent signs as before, without a replacement call' {
        Mock Get-CIPPTextReplacement { $Text }
        $Escape = [string][char]92 + 'u0025'
        $Template = New-HandTemplate
        $Template | Add-Member -NotePropertyName Comment -NotePropertyValue 'Covers 100% of finance'
        $Template.RuleParams[0] = [pscustomobject]@{
            Name                  = 'Finance Rule'
            BlockAccess           = $true
            NotifyEmailCustomText = 'Up to 100% of the budget'
            ApplyHtmlDisclaimer   = '{"DisclaimerText":"<table width=\"100%\"><tr><td>Conf</td></tr></table>","FallbackAction":"Wrap","Location":"Append"}'
            AdvancedRule          = '{"Version":"1.0","Condition":{"Operator":"And","SubConditions":[{"ConditionName":"SubjectContainsWords","Value":["100%"]}]}}'
        }
        $Expected = ConvertTo-CIPPDlpRuleParams -Source $Template.RuleParams[0] -KeepDefaults
        Set-LiveTenant -Policy $null -Rules @()
        Set-CIPPDlpCompliancePolicy -TenantFilter 'contoso.com' -Template $Template -APIName 'Test' | Should -BeLike 'Created*'
        $Sent = Get-SentRule 'New-DlpComplianceRule'
        foreach ($Field in @('NotifyEmailCustomText', 'ApplyHtmlDisclaimer', 'AdvancedRule')) {
            $Sent[$Field] | Should -BeExactly $Expected[$Field]
            $Sent[$Field].Contains($Escape) | Should -BeFalse
        }
        $script:Sent.Where({ $_.Cmdlet -eq 'New-DlpCompliancePolicy' })[0].Params.Comment | Should -BeExactly 'Covers 100% of finance'
        Set-LiveTenant -Policy (New-LivePolicy @{ Comment = 'Covers 100% of finance' }) -Rules @(New-LiveRule @{ IsAdvancedRule = $true; AdvancedRule = $Expected.AdvancedRule; NotifyEmailCustomText = 'Up to 100% of the budget'; ApplyHtmlDisclaimer = $Expected.ApplyHtmlDisclaimer })
        $null = Compare-CIPPDlpCompliancePolicy -TenantFilter 'contoso.com' -Template $Template
        Should -Invoke Get-CIPPTextReplacement -Times 0 -Exactly
    }

    It 'keeps a policy mode that holds a variable anywhere when a template is saved: <Mode>' -ForEach @(
        @{ Mode = 'Test%modesuffix%' }
        @{ Mode = '%modeprefix%%modesuffix%' }
        @{ Mode = @('%dlpmode%') }
    ) {
        $Template = New-HandTemplate
        $Template.Mode = $Mode
        (Invoke-Capture @{ PowerShellCommand = ($Template | ConvertTo-Json -Depth 10) }).StatusCode | Should -Be 200
        @(($script:LastEntity.JSON | ConvertFrom-Json).Mode) | Should -Be @($Mode)
    }

    It 'refuses before any write, and does not grade, a policy mode given as a list that holds a variable' -ForEach @(
        @{ Variables = @{ dlpmode = 'Enable' } }
        @{ Variables = @{} }
    ) {
        Use-TenantVariable $Variables
        $Template = New-HandTemplate
        $Template.Mode = @('%dlpmode%')
        Set-LiveTenant -Policy $null -Rules @()
        Set-CIPPDlpCompliancePolicy -TenantFilter 'contoso.com' -Template $Template -APIName 'Test' | Should -BeLike "Could not deploy*policy mode '%dlpmode%' has no valid value*"
        $script:Sent.Where({ $_.Cmdlet -notlike 'Get-*' }).Count | Should -Be 0
        Set-LiveTenant -Policy (New-LivePolicy) -Rules @(New-LiveRule)
        { Compare-CIPPDlpCompliancePolicy -TenantFilter 'contoso.com' -Template $Template } | Should -Throw "*policy mode '%dlpmode%' has no valid value*"
    }

    It 'saves a rule setting stored as JSON text whose whole value is one variable, and nothing else that is not JSON' -ForEach @(
        @{ Value = '%subjectsetting%'; Status = 200 }
        @{ Value = 'Prepend %subjectsetting%'; Status = 400 }
        @{ Value = '%subjectsetting% %other%'; Status = 400 }
        @{ Value = '%%Workload%%'; Status = 400 }
        @{ Value = '%subject"setting%'; Status = 400 }
    ) {
        $Template = New-HandTemplate
        $Template.RuleParams[0] = [pscustomobject]@{ Name = 'Finance Rule'; BlockAccess = $true; AdvancedRule = '%ruleconditions%'; ModifySubject = $Value }
        (Invoke-Capture @{ PowerShellCommand = ($Template | ConvertTo-Json -Depth 10) }).StatusCode | Should -Be $Status
        if ($Status -eq 200) {
            $Saved = @(($script:LastEntity.JSON | ConvertFrom-Json).RuleParams)[0]
            $Saved.ModifySubject | Should -BeExactly $Value
            $Saved.AdvancedRule | Should -BeExactly '%ruleconditions%'
        }
    }

    It 'refuses before any write, and does not grade, when a whole rule setting is a variable the tenant does not have' {
        $Template = New-HandTemplate
        $Template.RuleParams[0] | Add-Member -NotePropertyName ModifySubject -NotePropertyValue '%subjectsetting%'
        Set-LiveTenant -Policy $null -Rules @()
        Set-CIPPDlpCompliancePolicy -TenantFilter 'contoso.com' -Template $Template -APIName 'Test' | Should -BeLike "Could not deploy*setting 'ModifySubject' of rule 'Finance Rule' is the variable %subjectsetting%, which has no value*"
        $script:Sent.Where({ $_.Cmdlet -notlike 'Get-*' }).Count | Should -Be 0
        Set-LiveTenant -Policy (New-LivePolicy) -Rules @(New-LiveRule)
        { Compare-CIPPDlpCompliancePolicy -TenantFilter 'contoso.com' -Template $Template } | Should -Throw "*is the variable %subjectsetting%, which has no value*"
    }

    It 'keeps the entries written in a list when a list variable beside them is empty' {
        Use-TenantVariable @{ blocked = @() }
        $Template = New-HandTemplate
        $Template.RuleParams[0] | Add-Member -NotePropertyName SubjectContainsWords -NotePropertyValue @('payroll', '%blocked%')
        Set-LiveTenant -Policy $null -Rules @()
        Set-CIPPDlpCompliancePolicy -TenantFilter 'contoso.com' -Template $Template -APIName 'Test' | Should -BeLike 'Created*'
        @((Get-SentRule 'New-DlpComplianceRule').SubjectContainsWords) | Should -Be @('payroll')
    }

    It 'does not check the template''s own note, and names the description when its variable is empty' {
        Use-TenantVariable @{ note = '' }
        $Template = New-HandTemplate
        $Template | Add-Member -NotePropertyName comments -NotePropertyValue '%note%'
        $Template | Add-Member -NotePropertyName Comment -NotePropertyValue 'Finance data'
        Set-LiveTenant -Policy $null -Rules @()
        Set-CIPPDlpCompliancePolicy -TenantFilter 'contoso.com' -Template $Template -APIName 'Test' | Should -BeLike 'Created*'
        $Template.Comment = '%note%'
        Set-LiveTenant -Policy $null -Rules @()
        Set-CIPPDlpCompliancePolicy -TenantFilter 'contoso.com' -Template $Template -APIName 'Test' | Should -BeLike "Could not deploy*setting 'Comment' says nothing for this tenant*"
    }

    It 'deploys a whole advanced rule variable whose value holds an empty list' {
        $Value = '{"Version":"1.0","Condition":{"Operator":"And","SubConditions":[{"ConditionName":"SubjectContainsWords","Value":["secret"]}]},"ExceptConditions":[]}'
        Use-TenantVariable @{ adv = $Value }
        $Template = New-HandTemplate
        $Template.RuleParams[0] = [pscustomobject]@{ Name = 'Finance Rule'; BlockAccess = $true; AdvancedRule = '%adv%' }
        Set-LiveTenant -Policy $null -Rules @()
        Set-CIPPDlpCompliancePolicy -TenantFilter 'contoso.com' -Template $Template -APIName 'Test' | Should -BeLike 'Created*'
        (Get-SentRule 'New-DlpComplianceRule').AdvancedRule | Should -BeExactly $Value
    }

    It 'deploys a simple condition with a variable that the advanced rule beside it replaces' {
        Use-TenantVariable @{ domains = @('contoso.com') }
        $Template = New-HandTemplate
        $Template.RuleParams[0] = [pscustomobject]@{ Name = 'Finance Rule'; BlockAccess = $true; AdvancedRule = (Get-AdvancedRuleText '{"ConditionName":"SubjectContainsWords","Value":["secret"]}'); RecipientDomainIs = @('%domains%') }
        Set-LiveTenant -Policy $null -Rules @()
        Set-CIPPDlpCompliancePolicy -TenantFilter 'contoso.com' -Template $Template -APIName 'Test' | Should -BeLike 'Created*'
        (Get-SentRule 'New-DlpComplianceRule').ContainsKey('RecipientDomainIs') | Should -BeFalse
    }

    It 'refuses before any write, and does not grade, when a variable that is a whole rule resolves to null' {
        Use-TenantVariable @{ nullrule = 'null' }
        $script:VariableRows.Where({ $_.RowKey -eq 'nullrule' })[0].VariableType = 'json'
        $Template = New-HandTemplate
        $Template.RuleParams = @('%nullrule%')
        Set-LiveTenant -Policy $null -Rules @()
        Set-CIPPDlpCompliancePolicy -TenantFilter 'contoso.com' -Template $Template -APIName 'Test' | Should -BeLike "Could not deploy*Rule 1 of the template is empty for this tenant*"
        $script:Sent.Where({ $_.Cmdlet -notlike 'Get-*' }).Count | Should -Be 0
        Set-LiveTenant -Policy (New-LivePolicy) -Rules @(New-LiveRule)
        { Compare-CIPPDlpCompliancePolicy -TenantFilter 'contoso.com' -Template $Template } | Should -Throw '*Rule 1 of the template is empty for this tenant*'
    }

    It 'refuses to save a template whose rule is a variable instead of a set of settings' {
        $Response = Invoke-Capture -Body @{ PowerShellCommand = '{"Name":"Finance DLP","Mode":"TestWithoutNotifications","ExchangeLocation":"All","RuleParams":["%nullrule%"]}' }
        $Response.StatusCode | Should -Be 400
        $Response.Body.Results | Should -BeLike '*Each rule in RuleParams must be a JSON object of settings*'
        $script:LastEntity | Should -BeNullOrEmpty
    }

    It 'refuses before any write, and does not grade, when two collection variables swap one advanced condition for a copy of another' {
        Use-TenantVariable @{ none = @(); two = @('a.contoso.com', 'b.contoso.com') }
        foreach ($Name in 'none', 'two') { $script:VariableRows.Where({ $_.RowKey -eq $Name })[0].VariableType = 'collection' }
        $Template = New-HandTemplate
        $Template.RuleParams[0] = [pscustomobject]@{ Name = 'Finance Rule'; BlockAccess = $true; AdvancedRule = '{"Version":"1.0","Condition":{"Operator":"And","SubConditions":[{"ConditionName":"SubjectContainsWords","Value":"%none%"},{"ConditionName":"RecipientDomainIs","Value":"%two%"}]}}' }
        Set-LiveTenant -Policy $null -Rules @()
        Set-CIPPDlpCompliancePolicy -TenantFilter 'contoso.com' -Template $Template -APIName 'Test' | Should -BeLike "Could not deploy*changes the conditions in the advanced rule of rule 'Finance Rule' from 'SubjectContainsWords, RecipientDomainIs' to 'RecipientDomainIs, RecipientDomainIs'*"
        $script:Sent.Where({ $_.Cmdlet -notlike 'Get-*' }).Count | Should -Be 0
    }

    It 'resolves a variable next to a percent sign or a placeholder, and keeps placeholders whatever their case: <Text>' -ForEach @(
        @{ Text = '%team@1%%dept%%suffix%'; Variables = @{ 'team@1' = 'A'; dept = 'B'; suffix = 'C' }; Expected = 'ABC' }
        @{ Text = '100%%first%%second%'; Variables = @{ first = 'X'; second = 'Y' }; Expected = '100%XY' }
        @{ Text = '50%off%%AppliedActions%%'; Variables = @{ AppliedActions = 'replaced' }; Expected = '50%off%%AppliedActions%%' }
        @{ Text = '%%appliedactions%% in %%CONTENTURL%% by %%ProcessName%% for %alertmailbox%'; Variables = @{ AppliedActions = 'replaced'; ContentURL = 'replaced'; ProcessName = 'replaced'; alertmailbox = 'soc@contoso.com' }; Expected = '%%appliedactions%% in %%CONTENTURL%% by %%ProcessName%% for soc@contoso.com' }
    ) {
        Use-TenantVariable $Variables
        $Template = New-HandTemplate
        $Template | Add-Member -NotePropertyName Comment -NotePropertyValue $Text
        (Resolve-CIPPDlpTemplate -Template $Template -TenantFilter 'contoso.com').Comment | Should -BeExactly $Expected
    }

    It 'refuses before any write, and does not grade, a name that does not resolve to one text value: <Case>' -ForEach @(
        @{ Case = 'a policy name from a one-entry list'; Variables = @{ dlpname = @('Finance DLP') }; Scope = 'Policy'; Message = "*policy name '%dlpname%' does not resolve to one name*" }
        @{ Case = 'a policy name from an empty value'; Variables = @{ dlpname = '' }; Scope = 'Policy'; Message = "*policy name '%dlpname%' does not resolve to one name*" }
        @{ Case = 'a rule name from a one-entry list'; Variables = @{ dlpname = @('Finance Rule') }; Scope = 'Rule'; Message = "*rule name '%dlpname%' does not resolve to one name*" }
    ) {
        Use-TenantVariable $Variables
        $Template = New-HandTemplate
        if ($Scope -eq 'Policy') { $Template.Name = '%dlpname%' } else { $Template.RuleParams[0].Name = '%dlpname%' }
        Set-LiveTenant -Policy $null -Rules @()
        Set-CIPPDlpCompliancePolicy -TenantFilter 'contoso.com' -Template $Template -APIName 'Test' | Should -BeLike "Could not deploy*$Message"
        $script:Sent.Where({ $_.Cmdlet -notlike 'Get-*' }).Count | Should -Be 0
        Set-LiveTenant -Policy (New-LivePolicy) -Rules @(New-LiveRule)
        { Compare-CIPPDlpCompliancePolicy -TenantFilter 'contoso.com' -Template $Template } | Should -Throw $Message
    }

    It 'refuses before any write or grade when a variable resolves to another rule name: <Case>' -ForEach @(
        @{ Case = 'an explicit name in different case'; VariableName = 'finance rule'; OtherName = 'Finance Rule' }
    ) {
        Use-TenantVariable @{ rulename = $VariableName }
        $Template = New-HandTemplate
        $Template.RuleParams = @(
            [pscustomobject]@{ Name = '%rulename%'; SubjectContainsWords = @('invoice'); BlockAccess = $true }
            [pscustomobject]@{ Name = $OtherName; SubjectContainsWords = @('payroll'); BlockAccess = $true }
        )
        Set-LiveTenant -Policy (New-LivePolicy) -Rules @(New-LiveRule @{ Name = $VariableName; SubjectContainsWords = @('payroll') })
        Set-CIPPDlpCompliancePolicy -TenantFilter 'contoso.com' -Template $Template -APIName 'Test' | Should -BeLike '*resolve to the same name*'
        $script:Sent.Where({ $_.Cmdlet -notlike 'Get-*' }).Count | Should -Be 0
        { Compare-CIPPDlpCompliancePolicy -TenantFilter 'contoso.com' -Template $Template } | Should -Throw '*resolve to the same name*'
    }

    It 'reports a mode variable without a valid value as an error from the baseline hook, the classic standard and the deploy drawer: <Case>' -ForEach @(
        @{ Case = 'undefined'; Variables = @{} }
        @{ Case = 'not a mode'; Variables = @{ dlpmode = 'Enabled' } }
    ) {
        Use-TenantVariable $Variables
        $Template = New-HandTemplate
        $Template.Mode = '%dlpmode%'
        $Row = [pscustomobject]@{ JSON = (ConvertTo-Json -InputObject $Template -Depth 10) }
        Mock Get-CIPPAzDataTableEntity { $Row } -ParameterFilter { "$Filter".Contains("'DlpCompliancePolicyTemplate'") }
        Mock Set-CIPPStandardsCompareField { $script:Reported = $CurrentValue }
        Set-LiveTenant -Policy $null -Rules @()

        $Prepared = Get-CIPPBaselineDlpCompliancePolicyTemplateState -Item ([pscustomobject]@{ Variables = [pscustomobject]@{ dlpCompliancePolicyTemplate = 'dlp-guid-1' } }) -TenantFilter 'contoso.com'
        $Prepared.Current | Should -BeNullOrEmpty
        $Prepared.NoDataReason | Should -BeLike "Could not compare DLP policy 'Finance DLP'*policy mode '%dlpmode%' has no valid value*"

        $script:Reported = $null
        Invoke-CIPPStandardDlpCompliancePolicyTemplate -Tenant 'contoso.com' -Settings ([pscustomobject]@{ dlpCompliancePolicyTemplate = @('dlp-guid-1'); report = $true; remediate = $true })
        @($script:Reported.NonCompliantPolicies).State | Should -Be @('Error')
        @($script:Reported.NonCompliantPolicies)[0].Error | Should -BeLike "*policy mode '%dlpmode%' has no valid value*"

        $Response = Invoke-AddDlpCompliancePolicy -Request ([pscustomobject]@{
                Params  = @{ CIPPEndpoint = 'AddDlpCompliancePolicy' }
                Headers = @{}
                Body    = [pscustomobject]@{ PowerShellCommand = $Row.JSON; selectedTenants = @([pscustomobject]@{ value = 'contoso.com' }) }
            }) -TriggerMetadata $null
        $Response.StatusCode | Should -Be 500
        @($Response.Body.Results)[0].state | Should -Be 'error'
        @($Response.Body.Results)[0].resultText | Should -BeLike "Could not deploy*policy mode '%dlpmode%' has no valid value*"
        $script:Sent.Where({ $_.Cmdlet -notlike 'Get-*' }).Count | Should -Be 0
    }

    It 'uses the global value, a tenant group''s value over it, and the tenant''s own value over both' {
        $script:CIPPVariableMemo = $null
        $script:VariableRows = @(
            [pscustomobject]@{ PartitionKey = 'AllTenants'; RowKey = 'alertmailbox'; Value = 'global@contoso.com'; VariableType = 'string' }
            [pscustomobject]@{ PartitionKey = 'AllTenants'; RowKey = 'dlpdomains'; Value = '["global.contoso.com"]'; VariableType = 'list' }
        )
        $Template = New-HandTemplate
        $Template.RuleParams[0] | Add-Member -NotePropertyName GenerateIncidentReport -NotePropertyValue @('%alertmailbox%')
        $Template.RuleParams[0] | Add-Member -NotePropertyName ExceptIfRecipientDomainIs -NotePropertyValue @('%dlpdomains%')
        $Sent = foreach ($Scope in @('global', 'group', 'tenant')) {
            if ($Scope -eq 'group') {
                Mock Get-CIPPTenantGroupVariables { @{} }
                Mock Get-CIPPTenantGroupVariables { @{ alertmailbox = @{ Value = 'group@contoso.com'; VariableType = 'string'; JoinInherited = $false; Conflict = $false; Groups = @('Finance tenants') } } } -ParameterFilter { $CustomerId -eq $script:TenantIds['contoso.com'] }
            }
            if ($Scope -eq 'tenant') { Use-TenantVariable @{ alertmailbox = 'soc@contoso.com'; dlpdomains = @('a.contoso.com', 'b.contoso.com') } }
            $script:CIPPVariableMemo = $null
            Set-LiveTenant -Policy $null -Rules @()
            $null = Set-CIPPDlpCompliancePolicy -TenantFilter 'contoso.com' -Template $Template -APIName 'Test'
            Get-SentRule 'New-DlpComplianceRule'
        }
        @($Sent[0].GenerateIncidentReport) | Should -Be @('global@contoso.com')
        @($Sent[0].ExceptIfRecipientDomainIs) | Should -Be @('global.contoso.com')
        @($Sent[1].GenerateIncidentReport) | Should -Be @('group@contoso.com')
        @($Sent[2].GenerateIncidentReport) | Should -Be @('soc@contoso.com')
        @($Sent[2].ExceptIfRecipientDomainIs) | Should -Be @('a.contoso.com', 'b.contoso.com')
        Set-LiveTenant -Policy $null -Rules @()
        Set-CIPPDlpCompliancePolicy -TenantFilter 'fabrikam.com' -Template $Template -APIName 'Test' | Should -BeLike 'Created*'
        @((Get-SentRule 'New-DlpComplianceRule').GenerateIncidentReport) | Should -Be @('global@contoso.com')
    }

    It 'grades and deploys the tenant''s value from the classic standard' {
        Use-TenantVariable @{ alertmailbox = 'soc@contoso.com' }
        $Template = New-HandTemplate
        $Template.RuleParams[0] | Add-Member -NotePropertyName GenerateIncidentReport -NotePropertyValue @('%alertmailbox%')
        $Row = [pscustomobject]@{ JSON = (ConvertTo-Json -InputObject $Template -Depth 10) }
        Mock Get-CIPPAzDataTableEntity { $Row } -ParameterFilter { "$Filter".Contains("'DlpCompliancePolicyTemplate'") }
        Mock Set-CIPPStandardsCompareField { $script:Reported = $CurrentValue }
        Set-LiveTenant -Policy (New-LivePolicy) -Rules @(New-LiveRule @{ GenerateIncidentReport = @('soc@contoso.com') })
        Invoke-CIPPStandardDlpCompliancePolicyTemplate -Tenant 'contoso.com' -Settings ([pscustomobject]@{ dlpCompliancePolicyTemplate = @('dlp-guid-1'); report = $true; remediate = $true })
        @($script:Reported.NonCompliantPolicies) | Should -BeNullOrEmpty
        $script:Sent.Where({ $_.Cmdlet -notlike 'Get-*' }).Count | Should -Be 0
        $script:LiveRules = @(New-LiveRule @{ GenerateIncidentReport = @('old@contoso.com') })
        Invoke-CIPPStandardDlpCompliancePolicyTemplate -Tenant 'contoso.com' -Settings ([pscustomobject]@{ dlpCompliancePolicyTemplate = @('dlp-guid-1'); report = $true; remediate = $true })
        @((Get-SentRule).GenerateIncidentReport) | Should -Be @('soc@contoso.com')
    }

    It 'fills in the built-in tenant tokens' {
        $Template = New-HandTemplate
        $Template | Add-Member -NotePropertyName Comment -NotePropertyValue 'Finance data at %tenantname% (%defaultdomain%)'
        Set-LiveTenant -Policy $null -Rules @()
        $null = Set-CIPPDlpCompliancePolicy -TenantFilter 'contoso.com' -Template $Template -APIName 'Test'
        $script:Sent.Where({ $_.Cmdlet -eq 'New-DlpCompliancePolicy' })[0].Params.Comment | Should -BeExactly 'Finance data at Contoso Ltd (contoso.com)'
        Set-LiveTenant -Policy (New-LivePolicy @{ Comment = 'Finance data at Contoso Ltd (contoso.com)' }) -Rules @(New-LiveRule)
        (Compare-CIPPDlpCompliancePolicy -TenantFilter 'contoso.com' -Template $Template).State | Should -Be 'InSync'
    }

    It 'deploys a Boolean and an Integer variable as a true or false value and a number, and compares in sync' {
        Use-TenantVariable @{ dlpblock = 'true'; dlpmincount = '5' }
        $script:VariableRows.Where({ $_.RowKey -eq 'dlpblock' })[0].VariableType = 'boolean'
        $script:VariableRows.Where({ $_.RowKey -eq 'dlpmincount' })[0].VariableType = 'integer'
        $Template = New-HandTemplate
        $Template.RuleParams[0].BlockAccess = '%dlpblock%'
        $Template.RuleParams[0].ContentContainsSensitiveInformation[0].minCount = '%dlpmincount%'
        Set-LiveTenant -Policy $null -Rules @()
        $null = Set-CIPPDlpCompliancePolicy -TenantFilter 'contoso.com' -Template $Template -APIName 'Test'
        $Rule = Get-SentRule 'New-DlpComplianceRule'
        $Rule.BlockAccess | Should -BeOfType [bool]
        $Rule.BlockAccess | Should -BeTrue
        @($Rule.ContentContainsSensitiveInformation)[0].minCount | Should -Be 5
        Set-LiveTenant -Policy (New-LivePolicy) -Rules @(New-LiveRule @{ ContentContainsSensitiveInformation = @(, @(foreach ($Pair in $script:SitLive[0]) { if ($Pair._key -eq 'mincount') { [pscustomobject]@{ _key = 'mincount'; _value = '5' } } else { $Pair } })) })
        (Compare-CIPPDlpCompliancePolicy -TenantFilter 'contoso.com' -Template $Template).State | Should -Be 'InSync'
    }
}

Describe 'DLP Copilot policies' {
    BeforeAll {
        $script:CopilotAll = '{"Type":"Tenant","Identity":"All","DisplayName":"All","Name":"All","ScopingGroup":"Unknown","LocationType":"Unknown","LocationSource":"Unknown"}'
        $script:CopilotAdele = '{"Type":"IndividualResource","Identity":"6c1d0000-0000-4000-8000-000000000001","DisplayName":"Adele Vance","Name":"adele@contoso.com","ScopingGroup":"Unknown","LocationType":"Unknown","LocationSource":"Unknown"}'
        $script:CopilotBob = '{"Type":"IndividualResource","Identity":"6c1d0000-0000-4000-8000-000000000002","DisplayName":"Bob Kelly","Name":"bob@contoso.com","ScopingGroup":"Unknown","LocationType":"Unknown","LocationSource":"Unknown"}'
        $script:CopilotGroup = '{"Type":"Group","Identity":"a1b20000-0000-4000-8000-000000000003","DisplayName":"Finance","Name":"finance@contoso.com","ScopingGroup":"Unknown","LocationType":"Unknown","LocationSource":"Unknown"}'
        $script:CopilotId = '470f2276-e011-4e9d-a6ec-20768be3a4b0'
        function New-CopilotPolicy {
            param([string[]]$Members = @($script:CopilotAll), [string[]]$Excluded = @(), [string]$Location = 'Copilot.M365', [hashtable]$Settings = @{})
            $Exclusions = if ($Excluded.Count -gt 0) { ',"Exclusions":[' + ($Excluded -join ',') + ']' } else { '' }
            $Policy = @{
                Name = 'Copilot DLP'; Mode = 'TestWithNotifications'; ExchangeLocation = @(); ExchangeSenderMemberOf = @(); EnforcementPlanes = @('CopilotExperiences')
                PolicyCategory = 'ApplicableToAI'; LocationInclusions = @('All'); PolicyConstraints = '{"AdministrativeUnit":[]}'
                Locations = '[{"Workload":"Applications","Location":"' + $Location + '","LocationDisplayName":null,"LocationSource":"PurviewConfig","LocationType":"Group","Inclusions":[' + ($Members -join ',') + ']' + $Exclusions + '}]'
            }
            foreach ($Key in $Settings.Keys) { $Policy[$Key] = $Settings[$Key] }
            New-LivePolicy $Policy
        }
        function New-CopilotRule {
            param([hashtable]$Settings = @{})
            $Rule = @{
                Name = 'Copilot Rule'; ParentPolicyName = 'Copilot DLP'; BlockAccess = $false; RestrictWebGrounding = $false
                RestrictAccess = @(, @(
                        [pscustomobject]@{ '@odata.type' = '#Exchange.GenericHashTable'; _key = 'setting'; _value = 'UploadText' },
                        [pscustomobject]@{ '@odata.type' = '#Exchange.GenericHashTable'; _key = 'value'; _value = 'Block' }))
            }
            foreach ($Key in $Settings.Keys) { $Rule[$Key] = $Settings[$Key] }
            New-LiveRule $Rule
        }
        function Get-CopilotCapture {
            param($Policy, $Rules = @(New-CopilotRule))
            Set-LiveTenant -Policy $Policy -Rules $Rules
            $Response = Invoke-Capture -Body @{ tenantFilter = 'contoso.com'; Name = 'Copilot DLP'; AssociatedRules = @() }
            [pscustomobject]@{ Response = $Response; Saved = $script:LastEntity.JSON | ConvertFrom-Json; Template = ConvertFrom-CIPPDlpTemplateEntity -Entity $script:LastEntity }
        }
        function Get-SentPolicy {
            param([string]$Cmdlet = 'Set-DlpCompliancePolicy')
            $script:Sent.Where({ $_.Cmdlet -eq $Cmdlet })[0].Params
        }
    }

    It 'keeps the Copilot location, enforcement plane and rule actions when it captures a policy, without the fields Microsoft adds for display' {
        $Capture = Get-CopilotCapture -Policy (New-CopilotPolicy) -Rules @(New-CopilotRule @{ RestrictWebGrounding = $true })
        $Capture.Response.StatusCode | Should -Be 200
        foreach ($Name in @('Locations', 'EnforcementPlanes', 'RestrictAccess', 'RestrictWebGrounding')) { $Capture.Response.Body.Results | Should -Not -BeLike "*$Name*" }
        $Capture.Saved.Locations | Should -BeExactly ('[{"Workload":"Applications","Location":"' + $script:CopilotId + '","Inclusions":[{"Type":"Tenant","Identity":"All"}]}]')
        @($Capture.Saved.EnforcementPlanes) | Should -Be @('CopilotExperiences')
        $Rule = @($Capture.Saved.RuleParams)[0]
        @($Rule.RestrictAccess).Count | Should -Be 1
        @($Rule.RestrictAccess)[0].setting | Should -Be 'UploadText'
        @($Rule.RestrictAccess)[0].value | Should -Be 'Block'
        $Rule.RestrictWebGrounding | Should -BeTrue

        $Scoped = Get-CopilotCapture -Policy (New-CopilotPolicy -Members @($script:CopilotAdele, $script:CopilotGroup))
        $Scoped.Saved.Locations | Should -BeExactly ('[{"Workload":"Applications","Location":"' + $script:CopilotId + '","Inclusions":[{"Type":"IndividualResource","Identity":"adele@contoso.com"},{"Type":"Group","Identity":"a1b20000-0000-4000-8000-000000000003"}]}]')
        @($Scoped.Saved.RuleParams)[0].PSObject.Properties.Name | Should -Not -Contain 'RestrictWebGrounding'
    }

    It 'creates the policy with its Copilot location and enforcement plane and the rule with its actions, then grades the copy in sync' {
        $Capture = Get-CopilotCapture -Policy (New-CopilotPolicy) -Rules @(New-CopilotRule @{ RestrictWebGrounding = $true })
        Set-LiveTenant -Policy $null -Rules @()
        Set-CIPPDlpCompliancePolicy -TenantFilter 'contoso.com' -Template $Capture.Template -APIName 'Test' | Should -BeLike 'Created*'
        $Policy = Get-SentPolicy 'New-DlpCompliancePolicy'
        $Policy.Locations | Should -BeExactly $Capture.Saved.Locations
        @($Policy.EnforcementPlanes) | Should -Be @('CopilotExperiences')
        $Rule = Get-SentRule 'New-DlpComplianceRule'
        @($Rule.RestrictAccess).Count | Should -Be 1
        @($Rule.RestrictAccess)[0].setting | Should -Be 'UploadText'
        @($Rule.RestrictAccess)[0].value | Should -Be 'Block'
        $Rule.RestrictWebGrounding | Should -BeTrue

        Set-LiveTenant -Policy (New-CopilotPolicy) -Rules @(New-CopilotRule @{ RestrictWebGrounding = $true })
        (Compare-CIPPDlpCompliancePolicy -TenantFilter 'contoso.com' -Template $Capture.Template).State | Should -Be 'InSync'
        Set-CIPPDlpCompliancePolicy -TenantFilter 'contoso.com' -Template $Capture.Template -APIName 'Test' | Should -BeLike '*already has everything the template sets*'
        $script:Sent.Count | Should -Be 0
    }

    It 'grades a rule that lost its action as drift the deploy repairs, and compares the location in any order and either spelling' {
        $Template = (Get-CopilotCapture -Policy (New-CopilotPolicy -Members @($script:CopilotAdele, $script:CopilotGroup))).Template
        Set-LiveTenant -Policy (New-CopilotPolicy -Members @($script:CopilotGroup, $script:CopilotAdele) -Location $script:CopilotId) -Rules @(New-CopilotRule)
        (Compare-CIPPDlpCompliancePolicy -TenantFilter 'contoso.com' -Template $Template).State | Should -Be 'InSync'

        Set-LiveTenant -Policy (New-CopilotPolicy -Members @($script:CopilotGroup, $script:CopilotAdele)) -Rules @(New-CopilotRule @{ RestrictAccess = $null })
        $Result = Compare-CIPPDlpCompliancePolicy -TenantFilter 'contoso.com' -Template $Template
        $Result.State | Should -Be 'Drift'
        @($Result.Differences | ForEach-Object { "$($_.Scope)/$($_.Field)" }) | Should -Be @("Rule 'Copilot Rule'/RestrictAccess")
        $Result.Remediable | Should -BeTrue
    }

    It 'updates only the rules of a policy whose location matches the template, and sends no location' {
        $Template = (Get-CopilotCapture -Policy (New-CopilotPolicy -Members @($script:CopilotAdele, $script:CopilotGroup)) -Rules @(New-CopilotRule @{ RestrictWebGrounding = $true })).Template
        Set-LiveTenant -Policy (New-CopilotPolicy -Members @($script:CopilotGroup, $script:CopilotAdele)) -Rules @(New-CopilotRule)
        Set-CIPPDlpCompliancePolicy -TenantFilter 'contoso.com' -Template $Template -APIName 'Test' | Should -BeLike "Updated DLP compliance policy 'Copilot DLP' in contoso.com. Rules: updated rule 'Copilot Rule'."
        @($script:Sent.Cmdlet) | Should -Be @('Set-DlpComplianceRule')
        (Get-SentRule).RestrictWebGrounding | Should -BeTrue
        foreach ($Call in $script:Sent) { $Call.Params.Keys | Should -Not -Contain 'Locations' }
    }

    It 'refuses before any write, and grades drift the template cannot fix, when who or what the policy applies to differs: <Case>' -ForEach @(
        @{ Case = 'different people'; Settings = @{ Locations = '[{"Workload":"Applications","Location":"Copilot.M365","Inclusions":[{"Type":"IndividualResource","Identity":"6c1d0000-0000-4000-8000-000000000002","Name":"bob@contoso.com"}]}]' } }
        @{ Case = 'no location, as a copy made before this change'; Settings = @{ Locations = '[]'; EnforcementPlanes = $null } }
        @{ Case = 'another location'; Settings = @{ Locations = '[{"Workload":"Applications","Location":"b1f3c2d4-0000-4000-8000-00000000000a","Inclusions":[{"Type":"Tenant","Identity":"All"}]}]'; EnforcementPlanes = @('Browser') } }
        @{ Case = 'restricted to an administrative unit'; Settings = @{ PolicyRBACScopes = @('5e6f0000-0000-4000-8000-00000000000d') } }
        @{ Case = 'another enforcement plane'; Settings = @{ EnforcementPlanes = @('CopilotExperiences', 'Browser') } }
    ) {
        $Template = (Get-CopilotCapture -Policy (New-CopilotPolicy)).Template
        Set-LiveTenant -Policy (New-CopilotPolicy -Settings $Settings) -Rules @(New-CopilotRule @{ RestrictWebGrounding = $true })
        $Reason = 'who or what the policy applies to in the tenant differs from the template, and CIPP does not change the location of an existing Copilot policy; remove the policy and deploy the template again'
        $Result = Compare-CIPPDlpCompliancePolicy -TenantFilter 'contoso.com' -Template $Template
        $Result.State | Should -Be 'Drift'
        $Result.Remediable | Should -BeFalse
        $Result.Differences.Field | Should -Contain "Locations ($Reason)"
        Set-CIPPDlpCompliancePolicy -TenantFilter 'contoso.com' -Template $Template -APIName 'Test' | Should -BeLike "Could not deploy*Nothing was written: $Reason."
        $script:Sent.Count | Should -Be 0
    }

    It 'refuses before any write when the template states a Copilot location that cannot be read for the tenant: <Case>' -ForEach @(
        @{ Case = 'a variable with no value'; Locations = '%copilotlocations%' }
        @{ Case = 'a value that does not parse'; Locations = '[{"Workload":"Applications","Location":"470f2276-e011-4e9d-a6ec-20768be3a4b0","Inclusions":[' }
        @{ Case = 'a variable left inside'; Locations = '[{"Workload":"Applications","Location":"470f2276-e011-4e9d-a6ec-20768be3a4b0","Inclusions":[{"Type":"IndividualResource","Identity":"%copilotuser%"}]}]' }
    ) {
        Mock Get-Tenants { [pscustomobject]@{ customerId = '11111111-1111-1111-1111-111111111111'; defaultDomainName = 'contoso.com'; initialDomainName = 'contoso.onmicrosoft.com'; displayName = 'Contoso Ltd' } }
        $script:CIPPVariableMemo = $null
        $Template = (Get-CopilotCapture -Policy (New-CopilotPolicy)).Template
        $Template.Locations = $Locations
        Set-LiveTenant -Policy $null -Rules @()
        Set-CIPPDlpCompliancePolicy -TenantFilter 'contoso.com' -Template $Template -APIName 'Test' | Should -BeLike "Could not deploy*Nothing was written: the template's Copilot location could not be read for this tenant. Check the template and its variables."
        $script:Sent.Count | Should -Be 0
    }

    It 'keeps a rule action the Purview portal stores with a value and no setting, and sends it as stored' {
        $PortalRule = New-CopilotRule @{ RestrictAccess = @(, @([pscustomobject]@{ '@odata.type' = '#Exchange.GenericHashTable'; _key = 'value'; _value = 'Block' })) }
        $Capture = Get-CopilotCapture -Policy (New-CopilotPolicy) -Rules @($PortalRule)
        $Stored = @(@($Capture.Saved.RuleParams)[0].RestrictAccess)
        $Stored.Count | Should -Be 1
        $Stored[0].value | Should -Be 'Block'
        $Stored[0].PSObject.Properties.Name | Should -Not -Contain 'setting'
        Set-LiveTenant -Policy $null -Rules @()
        Set-CIPPDlpCompliancePolicy -TenantFilter 'contoso.com' -Template $Capture.Template -APIName 'Test' | Should -BeLike 'Created*'
        $Sent = @((Get-SentRule 'New-DlpComplianceRule')['RestrictAccess'])
        $Sent.Count | Should -Be 1
        $Sent[0].value | Should -Be 'Block'
    }

    It 'refuses a deploy with an incomplete Copilot rule action before creating its policy' {
        $Template = (Get-CopilotCapture -Policy (New-CopilotPolicy)).Template
        $Template.RuleParams[0].RestrictAccess = @([pscustomobject]@{ setting = 'UploadText' })
        Set-LiveTenant -Policy $null -Rules @()
        Set-CIPPDlpCompliancePolicy -TenantFilter 'contoso.com' -Template $Template -APIName 'Test' | Should -BeLike "Could not deploy*DLP rule setting 'RestrictAccess' must be a list of objects with a setting and a value.*"
        $script:Sent.Count | Should -Be 0
    }

    It 'creates a policy from a template that states a location which is not the Copilot location as before: <Case>' -ForEach @(
        @{ Case = 'a browser location'; Locations = '[{"Workload":"Applications","Location":"b1f3c2d4-0000-4000-8000-00000000000a","Inclusions":[{"Type":"Tenant","Identity":"All"}]}]' }
        @{ Case = 'a value that does not parse and names no Copilot location'; Locations = '[{"Workload":"Applications","Location":"b1f3c2d4-0000-4000-8000-00000000000a",' }
    ) {
        $Template = [pscustomobject]@{ Name = 'Browser DLP'; Mode = 'TestWithoutNotifications'; Locations = $Locations; EnforcementPlanes = @('Browser'); RuleParams = @([pscustomobject]@{ Name = 'Browser Rule'; ContentContainsSensitiveInformation = @([pscustomobject]@{ Name = 'Credit Card Number' }) }) }
        Set-LiveTenant -Policy $null -Rules @()
        Set-CIPPDlpCompliancePolicy -TenantFilter 'contoso.com' -Template $Template -APIName 'Test' | Should -BeLike 'Created*'
        (Get-SentPolicy 'New-DlpCompliancePolicy').Keys | Should -Not -Contain 'Locations'
        (Get-SentPolicy 'New-DlpCompliancePolicy').Keys | Should -Not -Contain 'EnforcementPlanes'
    }

    It 'keeps a policy whose locations are not only the Copilot location as before: not copied, named in the answer, never sent or compared: <Case>' -ForEach @(
        @{ Case = 'another location'; Extra = $null; Location = 'b1f3c2d4-0000-4000-8000-00000000000a' }
        @{ Case = 'the Copilot location and another'; Extra = ',{"Workload":"Applications","Location":"b1f3c2d4-0000-4000-8000-00000000000a","Inclusions":[{"Type":"Tenant","Identity":"All"}]}'; Location = 'Copilot.M365' }
    ) {
        $Live = New-CopilotPolicy -Location $Location -Settings @{ EnforcementPlanes = @('Browser') }
        if ($Extra) { $Live.Locations = $Live.Locations.TrimEnd(']') + $Extra + ']' }
        $Capture = Get-CopilotCapture -Policy $Live
        foreach ($Name in @('Locations', 'EnforcementPlanes')) { $Capture.Response.Body.Results | Should -BeLike "*partial copy*policy: $Name[,.]*" }
        $Capture.Saved.PSObject.Properties.Name | Should -Not -Contain 'Locations'
        $Capture.Saved.PSObject.Properties.Name | Should -Not -Contain 'EnforcementPlanes'
        Set-LiveTenant -Policy $null -Rules @()
        $null = Set-CIPPDlpCompliancePolicy -TenantFilter 'contoso.com' -Template $Capture.Template -APIName 'Test'
        (Get-SentPolicy 'New-DlpCompliancePolicy').Keys | Should -Not -Contain 'Locations'
        (Get-SentPolicy 'New-DlpCompliancePolicy').Keys | Should -Not -Contain 'EnforcementPlanes'
        $Other = New-CopilotPolicy -Members @($script:CopilotAdele) -Location 'c2a40000-0000-4000-8000-00000000000b' -Settings @{ EnforcementPlanes = @('Network') }
        Set-LiveTenant -Policy $Other -Rules @(New-CopilotRule)
        (Compare-CIPPDlpCompliancePolicy -TenantFilter 'contoso.com' -Template $Capture.Template).State | Should -Be 'InSync'
    }

    It 'keeps an Entra application policy and its rule action as before: not copied, named in the answer, never sent or compared' {
        $EntraLocations = '[{"Workload":"Applications","Location":"d3c4b5a6-0000-4000-8000-00000000000c","LocationDisplayName":"Contoso app","LocationSource":"Entra","LocationType":"Individual","Inclusions":[{"Type":"Tenant","Identity":"All"}]}]'
        $Template = [pscustomobject]@{
            Name = 'Test Entra DLP'; Mode = 'Enable'; Locations = $EntraLocations; EnforcementPlanes = @('Application')
            RuleParams = @([pscustomobject]@{
                    Name = 'Test Entra Rule'; ContentContainsSensitiveInformation = @([pscustomobject]@{ Name = 'credit card number' }); GenerateAlert = $true
                    GenerateIncidentReport = @('siteadmin'); NotifyUser = @('admin@contoso.onmicrosoft.com'); RestrictAccess = @(@{ setting = 'UploadText'; value = 'Block' })
                })
        }
        Set-LiveTenant -Policy $null -Rules @()
        $null = Set-CIPPDlpCompliancePolicy -TenantFilter 'contoso.com' -Template $Template -APIName 'Test'
        (Get-SentPolicy 'New-DlpCompliancePolicy').Keys | Should -Not -Contain 'Locations'
        (Get-SentPolicy 'New-DlpCompliancePolicy').Keys | Should -Not -Contain 'EnforcementPlanes'
        (Get-SentRule 'New-DlpComplianceRule').Keys | Should -Not -Contain 'RestrictAccess'

        $Rule = New-CopilotRule @{ Name = 'Test Entra Rule'; ParentPolicyName = 'Test Entra DLP' }
        $Live = New-LivePolicy @{ Name = 'Test Entra DLP'; Mode = 'Enable'; ExchangeLocation = @(); ExchangeSenderMemberOf = @(); Locations = $EntraLocations; EnforcementPlanes = @('Application') }
        Set-LiveTenant -Policy $Live -Rules @($Rule)
        $Response = Invoke-Capture -Body @{ tenantFilter = 'contoso.com'; Name = 'Test Entra DLP'; AssociatedRules = @() }
        $Response.Body.Results | Should -BeLike "*partial copy*rule 'Test Entra Rule': RestrictAccess*"
        @(($script:LastEntity.JSON | ConvertFrom-Json).RuleParams)[0].PSObject.Properties.Name | Should -Not -Contain 'RestrictAccess'
        $Stored = [pscustomobject]@{ Name = 'Test Entra DLP'; Mode = 'Enable'; RuleParams = @([pscustomobject]@{ Name = 'Test Entra Rule'; ContentContainsSensitiveInformation = @([pscustomobject]@{ Name = 'Credit Card Number' }); BlockAccess = $false }) }
        (Compare-CIPPDlpCompliancePolicy -TenantFilter 'contoso.com' -Template $Stored).State | Should -Be 'InSync'
    }

    It 'does not copy a Copilot policy restricted to administrative units as one that covers everyone: <Field>' -ForEach @(
        @{ Field = 'PolicyRBACScopes'; Value = @('5e6f0000-0000-4000-8000-00000000000d') }
        @{ Field = 'PolicyConstraints'; Value = '{"AdministrativeUnit":["5e6f0000-0000-4000-8000-00000000000d"]}' }
    ) {
        $Capture = Get-CopilotCapture -Policy (New-CopilotPolicy -Settings @{ $Field = $Value })
        foreach ($Name in @("policy: $Field", 'policy: Locations', 'policy: EnforcementPlanes', "rule 'Copilot Rule': RestrictAccess")) { $Capture.Response.Body.Results | Should -BeLike "*partial copy*$($Name)[,.]*" }
        $Capture.Saved.PSObject.Properties.Name | Should -Not -Contain 'Locations'
        $Capture.Saved.PSObject.Properties.Name | Should -Not -Contain 'EnforcementPlanes'
        @($Capture.Saved.RuleParams)[0].PSObject.Properties.Name | Should -Not -Contain 'RestrictAccess'
    }

    It 'repairs a lost action once and leaves a web search block the template does not state alone, as seen live' {
        $Fixture = Get-Content -LiteralPath (Join-Path (Split-Path -Parent (Split-Path -Parent $PSCommandPath)) 'Fixtures/Dlp/copilot-web-grounding.json') -Raw | ConvertFrom-Json -Depth 50
        Set-LiveTenant -Policy $Fixture.Policy -Rules @($Fixture.Rule)
        $Result = Compare-CIPPDlpCompliancePolicy -TenantFilter 'contoso.com' -Template $Fixture.Template
        @($Result.Differences | ForEach-Object { "$($_.Scope)/$($_.Field)" }) | Should -Be @("Rule 'Copilot Copy Rule'/RestrictAccess")
        $Result.Remediable | Should -BeTrue
        Set-CIPPDlpCompliancePolicy -TenantFilter 'contoso.com' -Template $Fixture.Template -APIName 'Test' | Should -BeLike "Updated*updated rule 'Copilot Copy Rule'*"
        @($script:Sent.Cmdlet) | Should -Be @('Set-DlpComplianceRule')
        @((Get-SentRule).RestrictAccess)[0].setting | Should -Be 'UploadText'
        (Get-SentRule).Keys | Should -Not -Contain 'RestrictWebGrounding'

        Set-LiveTenant -Policy $Fixture.Policy -Rules @($Fixture.RuleAfter)
        (Compare-CIPPDlpCompliancePolicy -TenantFilter 'contoso.com' -Template $Fixture.Template).State | Should -Be 'InSync'
        Set-CIPPDlpCompliancePolicy -TenantFilter 'contoso.com' -Template $Fixture.Template -APIName 'Test' | Should -BeLike '*already has everything the template sets*'
        $script:Sent.Count | Should -Be 0
    }

    It 'grades a missing web search block as drift when the template states it, and the deploy sends it' {
        $Fixture = Get-Content -LiteralPath (Join-Path (Split-Path -Parent (Split-Path -Parent $PSCommandPath)) 'Fixtures/Dlp/copilot-web-grounding.json') -Raw | ConvertFrom-Json -Depth 50
        $Fixture.Template.RuleParams[0] | Add-Member -NotePropertyName RestrictWebGrounding -NotePropertyValue $true
        $Fixture.RuleAfter.RestrictWebGrounding = $false
        Set-LiveTenant -Policy $Fixture.Policy -Rules @($Fixture.RuleAfter)
        $Result = Compare-CIPPDlpCompliancePolicy -TenantFilter 'contoso.com' -Template $Fixture.Template
        @($Result.Differences | ForEach-Object { "$($_.Scope)/$($_.Field)" }) | Should -Be @("Rule 'Copilot Copy Rule'/RestrictWebGrounding")
        $Result.Remediable | Should -BeTrue
        $null = Set-CIPPDlpCompliancePolicy -TenantFilter 'contoso.com' -Template $Fixture.Template -APIName 'Test'
        (Get-SentRule).RestrictWebGrounding | Should -BeTrue
    }

    It 'leaves a rule action the template does not state alone' {
        $Template = (Get-CopilotCapture -Policy (New-CopilotPolicy) -Rules @(New-CopilotRule @{ RestrictAccess = $null; RestrictWebGrounding = $true })).Template
        Set-LiveTenant -Policy (New-CopilotPolicy) -Rules @(New-CopilotRule @{ RestrictWebGrounding = $true })
        (Compare-CIPPDlpCompliancePolicy -TenantFilter 'contoso.com' -Template $Template).State | Should -Be 'InSync'
        Set-CIPPDlpCompliancePolicy -TenantFilter 'contoso.com' -Template $Template -APIName 'Test' | Should -BeLike '*already has everything the template sets*'
        $script:Sent.Count | Should -Be 0
    }

    It 'stores no web search block in a capture of a rule that does not block web searches' {
        $Capture = Get-CopilotCapture -Policy (New-CopilotPolicy) -Rules @(New-CopilotRule @{ RestrictWebGrounding = $false })
        @($Capture.Saved.RuleParams)[0].PSObject.Properties.Name | Should -Not -Contain 'RestrictWebGrounding'
        @($Capture.Saved.RuleParams)[0].PSObject.Properties.Name | Should -Contain 'RestrictAccess'
    }

    It 'reports a Copilot template saved before locations were copied as needing a new capture, and writes nothing from the deploy, the baseline or the classic standard' {
        $Old = [pscustomobject]@{
            Name = 'Copilot DLP'; Mode = 'TestWithNotifications'
            RuleParams = @([pscustomobject]@{ Name = 'Copilot Rule'; ContentContainsSensitiveInformation = @([pscustomobject]@{ name = 'Credit Card Number'; mincount = '1' }); Disabled = $false; BlockAccess = $false; BlockAccessScope = 'All'; ReportSeverityLevel = 'Low' })
        }
        Set-LiveTenant -Policy (New-CopilotPolicy -Settings @{ Mode = 'Enable' }) -Rules @(New-CopilotRule)
        $Result = Compare-CIPPDlpCompliancePolicy -TenantFilter 'contoso.com' -Template $Old
        $Result.State | Should -Be 'Drift'
        $Result.Remediable | Should -BeFalse
        $Result.Differences.Field | Should -Contain 'Locations (the template has no location; capture it again)'
        Set-CIPPDlpCompliancePolicy -TenantFilter 'contoso.com' -Template $Old -APIName 'Test' | Should -BeLike 'Could not deploy*Nothing was written: the template has no location; capture it again.'
        $script:Sent.Count | Should -Be 0

        $script:StoredRow = [pscustomobject]@{ RowKey = 'row-1'; JSON = (ConvertTo-Json -InputObject $Old -Depth 10 -Compress) }
        Mock Get-CIPPAzDataTableEntity { $script:StoredRow }
        $Prepared = Get-CIPPBaselineDlpCompliancePolicyTemplateState -Item ([pscustomobject]@{ Variables = [pscustomobject]@{ dlpCompliancePolicyTemplate = 'row-1' } }) -TenantFilter 'contoso.com'
        { Invoke-CIPPBaselineDlpCompliancePolicyTemplate -Remediate $true -TenantFilter 'contoso.com' -Current $Prepared.Current } | Should -Throw '*cannot fix*Policy/Locations (the template has no location; capture it again)*'
        Invoke-CIPPStandardDlpCompliancePolicyTemplate -Tenant 'contoso.com' -Settings ([pscustomobject]@{ dlpCompliancePolicyTemplate = @('row-1'); remediate = $true })
        $script:Sent.Count | Should -Be 0
    }
}

Describe 'DLP device rules' {
    BeforeAll {
        $script:DeviceFixture = Get-Content -LiteralPath (Join-Path (Split-Path -Parent (Split-Path -Parent $PSCommandPath)) 'Fixtures/Dlp/device-actions.json') -Raw
        function Get-DeviceRead { $script:DeviceFixture | ConvertFrom-Json -Depth 50 }
        function Get-DeviceCapture {
            $Read = Get-DeviceRead
            Set-LiveTenant -Policy $Read.Policy -Rules $Read.Rules
            $Response = Invoke-Capture -Body @{ tenantFilter = 'contoso.com'; Name = 'Device DLP'; AssociatedRules = @() }
            [pscustomobject]@{ Response = $Response; Saved = $script:LastEntity.JSON | ConvertFrom-Json; Template = ConvertFrom-CIPPDlpTemplateEntity -Entity $script:LastEntity }
        }
        function Get-SentDeviceRule {
            param([string]$Cmdlet, [string]$Name = 'Device Rule')
            $script:Sent.Where({ $_.Cmdlet -eq $Cmdlet -and ($_.Params.Name -eq $Name -or $_.Params.Identity -eq $Name) })[0].Params
        }
        $script:DeviceActionsJson = '[{"appgroup":"none","setting":"CloudEgress","defaultmessage":"none","cloudEgressGroup":[{"priority":"1","action":"Block","id":"00000000-0000-4000-8000-000000000003"}],"value":"Audit"},{"appgroup":"none","setting":"CopyPaste","defaultmessage":"none","value":"Audit"},{"appgroup":"none","setting":"RemovableMedia","defaultmessage":"none","value":"Block"},{"appgroup":"none","setting":"NetworkShare","defaultmessage":"none","value":"Audit"},{"appgroup":"none","setting":"UnallowedApps","defaultmessage":"none","value":"Audit"},{"appgroup":"none","setting":"Print","defaultmessage":"none","value":"Audit"}]'
        $script:DeviceNoticeJson = '{"NotificationContent":["default:This file holds card numbers"],"NotificationHyperLink":"https://contoso.com/dlp","NotificationTitle":["default:Contoso device notice"]}'
    }

    It 'keeps every device action and the device notification when it captures a device policy, as Microsoft reads them' {
        $Capture = Get-DeviceCapture
        $Capture.Response.StatusCode | Should -Be 200
        $Capture.Response.Body.Results | Should -Not -BeLike '*EndpointDlpRestrictions*'
        $Capture.Response.Body.Results | Should -Not -BeLike '*NotifyEndpointUser*'
        $Rule = @($Capture.Saved.RuleParams).Where({ $_.Name -eq 'Device Rule' })[0]
        ConvertTo-Json -InputObject @($Rule.EndpointDlpRestrictions) -Depth 10 -Compress | Should -BeExactly $script:DeviceActionsJson
        $Rule.NotifyEndpointUser | Should -BeExactly $script:DeviceNoticeJson
        @(@($Capture.Saved.RuleParams).Where({ $_.Name -eq 'Device Rule Low Volume' })[0].EndpointDlpRestrictions).Count | Should -Be 8
    }

    It 'creates the rules with their device actions and the notification in the form Purview accepts, then grades the copy in sync' {
        $Capture = Get-DeviceCapture
        Set-LiveTenant -Policy $null -Rules @()
        Set-CIPPDlpCompliancePolicy -TenantFilter 'contoso.com' -Template $Capture.Template -APIName 'Test' | Should -BeLike 'Created*'
        $Rule = Get-SentDeviceRule -Cmdlet 'New-DlpComplianceRule'
        ConvertTo-Json -InputObject @($Rule.EndpointDlpRestrictions) -Depth 10 -Compress | Should -BeExactly $script:DeviceActionsJson
        $Rule.NotifyEndpointUser | Should -BeExactly $script:DeviceNoticeJson
        @((Get-SentDeviceRule -Cmdlet 'New-DlpComplianceRule' -Name 'Device Rule Low Volume').EndpointDlpRestrictions).Count | Should -Be 8

        $Read = Get-DeviceRead
        Set-LiveTenant -Policy $Read.Policy -Rules $Read.Rules
        (Compare-CIPPDlpCompliancePolicy -TenantFilter 'contoso.com' -Template $Capture.Template).State | Should -Be 'InSync'
        Set-CIPPDlpCompliancePolicy -TenantFilter 'contoso.com' -Template $Capture.Template -APIName 'Test' | Should -BeLike '*already has everything the template sets*'
        $script:Sent.Count | Should -Be 0
    }

    It 'grades a device rule that lost its actions and notification as drift the deploy repairs, and compares the actions in any order' {
        $Template = (Get-DeviceCapture).Template
        $Read = Get-DeviceRead
        $Actions = @($Read.Rules[0].EndpointDlpRestrictions)
        $Read.Rules[0].EndpointDlpRestrictions = @($Actions[5], $Actions[3], $Actions[0], $Actions[1], $Actions[4], $Actions[2])
        Set-LiveTenant -Policy $Read.Policy -Rules $Read.Rules
        (Compare-CIPPDlpCompliancePolicy -TenantFilter 'contoso.com' -Template $Template).State | Should -Be 'InSync'

        $Read = Get-DeviceRead
        $Read.Rules[0].EndpointDlpRestrictions = $null
        $Read.Rules[0].NotifyEndpointUser = $null
        Set-LiveTenant -Policy $Read.Policy -Rules $Read.Rules
        $Result = Compare-CIPPDlpCompliancePolicy -TenantFilter 'contoso.com' -Template $Template
        $Result.State | Should -Be 'Drift'
        @($Result.Differences | ForEach-Object { "$($_.Scope)/$($_.Field)" } | Sort-Object) | Should -Be @("Rule 'Device Rule'/EndpointDlpRestrictions", "Rule 'Device Rule'/NotifyEndpointUser")
        $Result.Remediable | Should -BeTrue
        Set-CIPPDlpCompliancePolicy -TenantFilter 'contoso.com' -Template $Template -APIName 'Test' | Should -BeLike "Updated*updated rule 'Device Rule'."
        @($script:Sent.Cmdlet) | Should -Be @('Set-DlpComplianceRule')
        $Rule = Get-SentDeviceRule -Cmdlet 'Set-DlpComplianceRule'
        ConvertTo-Json -InputObject @($Rule.EndpointDlpRestrictions) -Depth 10 -Compress | Should -BeExactly $script:DeviceActionsJson
        $Rule.NotifyEndpointUser | Should -BeExactly $script:DeviceNoticeJson
    }

    It 'grades a device template saved before device actions were copied as before, and writes nothing' {
        $Old = (Get-DeviceCapture).Template
        foreach ($Rule in $Old.RuleParams) { $Rule.PSObject.Properties.Remove('EndpointDlpRestrictions'); $Rule.PSObject.Properties.Remove('NotifyEndpointUser') }
        $Read = Get-DeviceRead
        Set-LiveTenant -Policy $Read.Policy -Rules $Read.Rules
        (Compare-CIPPDlpCompliancePolicy -TenantFilter 'contoso.com' -Template $Old).State | Should -Be 'InSync'
        Set-CIPPDlpCompliancePolicy -TenantFilter 'contoso.com' -Template $Old -APIName 'Test' | Should -BeLike '*already has everything the template sets*'
        $script:Sent.Count | Should -Be 0
    }

    It 'sends a device action written without the keys Microsoft adds to it, and grades the rule Microsoft makes from it in sync' {
        $Template = [pscustomobject]@{
            Name = 'Device DLP'; Mode = 'TestWithoutNotifications'; EndpointDlpLocation = 'All'
            RuleParams = @([pscustomobject]@{ Name = 'Device Rule'; ContentContainsSensitiveInformation = @([pscustomobject]@{ Name = 'Credit Card Number'; minCount = '400' }); EndpointDlpRestrictions = @([pscustomobject]@{ Setting = 'Print'; Value = 'Audit' }) })
        }
        Set-LiveTenant -Policy $null -Rules @()
        Set-CIPPDlpCompliancePolicy -TenantFilter 'contoso.com' -Template $Template -APIName 'Test' | Should -BeLike 'Created*'
        ConvertTo-Json -InputObject @((Get-SentDeviceRule -Cmdlet 'New-DlpComplianceRule').EndpointDlpRestrictions) -Compress | Should -BeExactly '[{"Setting":"Print","Value":"Audit","appgroup":"none","defaultmessage":"none"}]'

        $Read = Get-DeviceRead
        $Read.Rules[0].EndpointDlpRestrictions = @(, @(
                [pscustomobject]@{ _key = 'appgroup'; _value = 'none' }, [pscustomobject]@{ _key = 'setting'; _value = 'Print' },
                [pscustomobject]@{ _key = 'defaultmessage'; _value = 'none' }, [pscustomobject]@{ _key = 'value'; _value = 'Audit' }))
        Set-LiveTenant -Policy $Read.Policy -Rules @($Read.Rules[0])
        $Result = Compare-CIPPDlpCompliancePolicy -TenantFilter 'contoso.com' -Template $Template
        @($Result.Differences | ForEach-Object { "$($_.Scope)/$($_.Field)" }) | Should -Not -Contain "Rule 'Device Rule'/EndpointDlpRestrictions"
    }

    It 'refuses a device action without a setting and a value before anything is written: <Case>' -ForEach @(
        @{ Case = 'no value'; Entry = [pscustomobject]@{ setting = 'Print' } }
        @{ Case = 'no setting'; Entry = [pscustomobject]@{ value = 'Block' } }
        @{ Case = 'JSON text'; Entry = '{"setting":"Print","value":"Audit"}' }
    ) {
        $Template = [pscustomobject]@{
            Name = 'Device DLP'; Mode = 'TestWithoutNotifications'; EndpointDlpLocation = 'All'
            RuleParams = @([pscustomobject]@{ Name = 'Device Rule'; ContentContainsSensitiveInformation = @([pscustomobject]@{ Name = 'Credit Card Number'; minCount = '400' }); EndpointDlpRestrictions = @($Entry) })
        }
        Set-LiveTenant -Policy $null -Rules @()
        Set-CIPPDlpCompliancePolicy -TenantFilter 'contoso.com' -Template $Template -APIName 'Test' | Should -BeLike "Could not deploy*DLP rule setting 'EndpointDlpRestrictions' must be a list of objects with a setting and a value.*"
        $script:Sent.Count | Should -Be 0
    }

    It 'refuses an empty <Field> before anything is written, and does not grade it' -ForEach @(
        @{ Field = 'EndpointDlpRestrictions'; Value = @() }
        @{ Field = 'NotifyEndpointUser'; Value = '' }
    ) {
        $Rule = [pscustomobject]@{ Name = 'Device Rule'; ContentContainsSensitiveInformation = @([pscustomobject]@{ Name = 'Credit Card Number'; minCount = '400' }) }
        $Rule | Add-Member -NotePropertyName $Field -NotePropertyValue $Value
        $Template = [pscustomobject]@{ Name = 'Device DLP'; Mode = 'TestWithoutNotifications'; EndpointDlpLocation = 'All'; RuleParams = @($Rule) }
        Set-LiveTenant -Policy $null -Rules @()
        Set-CIPPDlpCompliancePolicy -TenantFilter 'contoso.com' -Template $Template -APIName 'Test' | Should -BeLike "Could not deploy*DLP rule setting '$Field' is empty. State at least one value, or leave the setting out.*"
        $script:Sent.Count | Should -Be 0
        $Read = Get-DeviceRead
        Set-LiveTenant -Policy $Read.Policy -Rules $Read.Rules
        { Compare-CIPPDlpCompliancePolicy -TenantFilter 'contoso.com' -Template $Template } | Should -Throw "*'$Field' is empty*"
    }

    It 'saves, deploys and grades a pasted rule that carries a null <Field> as before' -ForEach @(
        @{ Field = 'EndpointDlpRestrictions' }
        @{ Field = 'NotifyEndpointUser' }
    ) {
        $Rule = [pscustomobject]@{ Name = 'Device Rule'; ContentContainsSensitiveInformation = @([pscustomobject]@{ Name = 'Credit Card Number'; minCount = '400' }) }
        $Rule | Add-Member -NotePropertyName $Field -NotePropertyValue $null
        $Template = [pscustomobject]@{ Name = 'Device DLP'; Mode = 'TestWithoutNotifications'; EndpointDlpLocation = 'All'; RuleParams = @($Rule) }
        (Invoke-Capture -Body @{ PowerShellCommand = (ConvertTo-Json -InputObject $Template -Depth 10) }).StatusCode | Should -Be 200
        Set-LiveTenant -Policy $null -Rules @()
        (Compare-CIPPDlpCompliancePolicy -TenantFilter 'contoso.com' -Template $Template).State | Should -Be 'Missing'
        Set-CIPPDlpCompliancePolicy -TenantFilter 'contoso.com' -Template $Template -APIName 'Test' | Should -Not -BeLike 'Could not deploy*'
        (Get-SentDeviceRule -Cmdlet 'New-DlpComplianceRule').Keys | Should -Not -Contain $Field
        $Read = Get-DeviceRead
        Set-LiveTenant -Policy $Read.Policy -Rules $Read.Rules
        { Compare-CIPPDlpCompliancePolicy -TenantFilter 'contoso.com' -Template $Template } | Should -Not -Throw
    }

    It 'grades a group member value written as a number in sync with the text Microsoft returns, and sends it as text' {
        $Template = [pscustomobject]@{
            Name = 'Device DLP'; Mode = 'TestWithoutNotifications'; EndpointDlpLocation = 'All'
            RuleParams = @([pscustomobject]@{
                    Name = 'Device Rule'; ContentContainsSensitiveInformation = @([pscustomobject]@{ Name = 'Credit Card Number'; minCount = '400' })
                    EndpointDlpRestrictions = @([pscustomobject]@{ setting = 'CloudEgress'; value = 'Audit'; cloudEgressGroup = @([pscustomobject]@{ id = '00000000-0000-4000-8000-000000000003'; priority = 1; action = 'Block' }) })
                })
        }
        Set-LiveTenant -Policy $null -Rules @()
        $null = Set-CIPPDlpCompliancePolicy -TenantFilter 'contoso.com' -Template $Template -APIName 'Test'
        @((Get-SentDeviceRule -Cmdlet 'New-DlpComplianceRule').EndpointDlpRestrictions)[0].cloudEgressGroup[0].priority | Should -BeOfType [string]
        $Read = Get-DeviceRead
        $Read.Rules[0].EndpointDlpRestrictions = @($Read.Rules[0].EndpointDlpRestrictions)[0..0]
        Set-LiveTenant -Policy $Read.Policy -Rules @($Read.Rules[0])
        $Result = Compare-CIPPDlpCompliancePolicy -TenantFilter 'contoso.com' -Template $Template
        @($Result.Differences | ForEach-Object { "$($_.Scope)/$($_.Field)" }) | Should -Not -Contain "Rule 'Device Rule'/EndpointDlpRestrictions"
    }

    It 'never sends or clears device actions or the device notification that a complete capture made before they were copied does not state, and reports them as before' {
        $Plain = Get-Content -LiteralPath (Join-Path (Split-Path -Parent (Split-Path -Parent $PSCommandPath)) 'Fixtures/Dlp/plain-exchange-policy.json') -Raw | ConvertFrom-Json
        Set-LiveTenant -Policy $Plain.Policy -Rules @($Plain.Rule)
        (Invoke-Capture -Body @{ tenantFilter = 'contoso.com'; Name = 'Plain DLP'; AssociatedRules = @() }).Body.Results | Should -BeLike '*complete copy*'
        $Template = ConvertFrom-CIPPDlpTemplateEntity -Entity $script:LastEntity
        $Device = (Get-DeviceRead).Rules[0]
        $Plain.Rule | Add-Member -NotePropertyName EndpointDlpRestrictions -NotePropertyValue $Device.EndpointDlpRestrictions -Force
        $Plain.Rule | Add-Member -NotePropertyName NotifyEndpointUser -NotePropertyValue $Device.NotifyEndpointUser -Force
        Set-LiveTenant -Policy $Plain.Policy -Rules @($Plain.Rule)
        $Result = Compare-CIPPDlpCompliancePolicy -TenantFilter 'contoso.com' -Template $Template
        @($Result.Differences | ForEach-Object { "$($_.Scope)/$($_.Field)" } | Sort-Object) | Should -Be @("Rule 'Plain Rule'/EndpointDlpRestrictions", "Rule 'Plain Rule'/NotifyEndpointUser")
        $Result.Remediable | Should -BeFalse
        $Deploy = Set-CIPPDlpCompliancePolicy -TenantFilter 'contoso.com' -Template $Template -APIName 'Test'
        foreach ($Field in @('EndpointDlpRestrictions', 'NotifyEndpointUser')) { $Deploy | Should -BeLike "Failed to repair the DLP policy completely. Nothing was written*$Field is set on the live rule 'Plain Rule' and CIPP does not clear it*" }
        $script:Sent.Count | Should -Be 0

        $Plain.Rule.ReportSeverityLevel = 'High'
        Set-LiveTenant -Policy $Plain.Policy -Rules @($Plain.Rule)
        (Compare-CIPPDlpCompliancePolicy -TenantFilter 'contoso.com' -Template $Template).Remediable | Should -BeTrue
        $null = Set-CIPPDlpCompliancePolicy -TenantFilter 'contoso.com' -Template $Template -APIName 'Test'
        @($script:Sent.Cmdlet) | Should -Be @('Set-DlpComplianceRule')
        foreach ($Key in @('EndpointDlpRestrictions', 'NotifyEndpointUser')) { $script:Sent[0].Params.Keys | Should -Not -Contain $Key }
    }
}

Describe 'DLP Teams and device scope' {
    BeforeAll {
        $script:ScopeFixture = Get-Content -LiteralPath (Join-Path (Split-Path -Parent (Split-Path -Parent $PSCommandPath)) 'Fixtures/Dlp/teams-device-scope.json') -Raw
        $script:Adele = 'adele@contoso.onmicrosoft.com'
        $script:Finance = 'finance@contoso.onmicrosoft.com'
        $script:Megan = 'megan@contoso.onmicrosoft.com'
        $script:KeptReason = '(set on the policy but not in the template; CIPP does not remove it, so remove it in Purview or capture the template again)'
        function Get-ScopeRead {
            param([string]$Key, [string]$Name)
            $Read = ($script:ScopeFixture | ConvertFrom-Json -Depth 50).Policies.$Key
            if ($Name) { $Read.Policy.Name = $Name }
            $Read
        }
        function Get-ScopeCapture {
            param([string]$Key)
            $Read = Get-ScopeRead $Key
            $Rules = @(if ($Read.Rules) { $Read.Rules } else { (Get-ScopeRead ($Key -replace '-after.*$')).Rules })
            Set-LiveTenant -Policy $Read.Policy -Rules $Rules
            $Response = Invoke-Capture -Body @{ tenantFilter = 'contoso.com'; Name = $Read.Policy.Name; AssociatedRules = @() }
            [pscustomobject]@{ Response = $Response; Saved = $script:LastEntity.JSON | ConvertFrom-Json; Template = ConvertFrom-CIPPDlpTemplateEntity -Entity $script:LastEntity }
        }
        function Set-ScopeTenant {
            param([string]$Key, [string]$Name, [string]$RulesFrom)
            $Read = Get-ScopeRead $Key $Name
            Set-LiveTenant -Policy $Read.Policy -Rules (Get-ScopeRead ($RulesFrom ? $RulesFrom : ($Key -replace '-after.*$'))).Rules
        }
    }

    It 'stores who a <Kind> policy applies to by sign-in name or email address, with any exceptions, and deploys and grades the copy in sync' -ForEach @(
        @{ Kind = 'Teams'; Key = 'E1-1'; Field = 'TeamsLocation'; Included = @('adele@contoso.onmicrosoft.com', 'finance@contoso.onmicrosoft.com'); Excluded = @() }
        @{ Kind = 'Teams'; Key = 'E1-2'; Field = 'TeamsLocation'; Included = @('All'); Excluded = @('adele@contoso.onmicrosoft.com', 'finance@contoso.onmicrosoft.com') }
        @{ Kind = 'device'; Key = 'E1-3'; Field = 'EndpointDlpLocation'; Included = @('adele@contoso.onmicrosoft.com', 'finance@contoso.onmicrosoft.com'); Excluded = @() }
        @{ Kind = 'device'; Key = 'E1-4'; Field = 'EndpointDlpLocation'; Included = @('All'); Excluded = @('adele@contoso.onmicrosoft.com', 'finance@contoso.onmicrosoft.com') }
    ) {
        $Capture = Get-ScopeCapture $Key
        $Capture.Response.StatusCode | Should -Be 200
        @($Capture.Saved.$Field) | Should -Be $Included
        @($Capture.Saved."$($Field)Exception") | Should -Be $Excluded
        $Capture.Saved.ScopeByAddressHash | Should -Not -BeNullOrEmpty
        $Capture.Saved.ScopeByAddressHash | Should -Be (Get-CIPPDlpScopeStamp -Template $Capture.Saved)

        Set-LiveTenant -Policy $null -Rules @()
        Set-CIPPDlpCompliancePolicy -TenantFilter 'contoso.com' -Template $Capture.Template -APIName 'Test' | Should -BeLike 'Created*'
        $Sent = $script:Sent.Where({ $_.Cmdlet -eq 'New-DlpCompliancePolicy' })[0].Params
        @($Sent[$Field]) | Should -Be $Included
        @($Sent["$($Field)Exception"]) | Should -Be $Excluded

        Set-ScopeTenant $Key
        (Compare-CIPPDlpCompliancePolicy -TenantFilter 'contoso.com' -Template $Capture.Template).State | Should -Be 'InSync'
        Set-CIPPDlpCompliancePolicy -TenantFilter 'contoso.com' -Template $Capture.Template -APIName 'Test' | Should -BeLike '*already has everything the template sets*'
        $script:Sent.Count | Should -Be 0
    }

    It 'grades a <Kind> template saved before sign-in names were stored, which names users and groups by display name, as before and writes nothing' -ForEach @(
        @{ Kind = 'Teams'; Key = 'E1-1'; Field = 'TeamsLocation'; Included = @('Adele Vance', 'Finance'); Excluded = $null }
        @{ Kind = 'Teams'; Key = 'E1-2'; Field = 'TeamsLocation'; Included = 'All'; Excluded = @('Finance', 'Adele Vance') }
        @{ Kind = 'device'; Key = 'E1-3'; Field = 'EndpointDlpLocation'; Included = @('Finance', 'Adele Vance'); Excluded = $null }
        @{ Kind = 'device'; Key = 'E1-4'; Field = 'EndpointDlpLocation'; Included = 'All'; Excluded = @('Finance', 'Adele Vance') }
    ) {
        $Old = (Get-ScopeCapture $Key).Template
        $Old.PSObject.Properties.Remove('CompleteSnapshot')
        $Old.$Field = $Included
        if ($Excluded) { $Old."$($Field)Exception" = $Excluded }
        Set-ScopeTenant $Key
        (Compare-CIPPDlpCompliancePolicy -TenantFilter 'contoso.com' -Template $Old).State | Should -Be 'InSync'
        Set-CIPPDlpCompliancePolicy -TenantFilter 'contoso.com' -Template $Old -APIName 'Test' | Should -BeLike '*already has everything the template sets*'
        $script:Sent.Count | Should -Be 0
    }

    It 'compares sign-in names and email addresses in any order and any case' {
        $Template = (Get-ScopeCapture 'E1-1').Template
        $Read = Get-ScopeRead 'E1-1'
        $Extended = $Read.Policy.ExtendedProperties | ConvertFrom-Json -Depth 20
        $Extended.DlpBindings.Inclusions = @($Extended.DlpBindings.Inclusions[1], $Extended.DlpBindings.Inclusions[0])
        $Extended.DlpBindings.Inclusions[0].Name = $script:Finance.ToUpperInvariant()
        $Extended.DlpBindings.Inclusions[1].Name = 'Adele@Contoso.onmicrosoft.com'
        $Read.Policy.ExtendedProperties = ConvertTo-Json -InputObject $Extended -Depth 20 -Compress
        Set-LiveTenant -Policy $Read.Policy -Rules $Read.Rules
        (Compare-CIPPDlpCompliancePolicy -TenantFilter 'contoso.com' -Template $Template).State | Should -Be 'InSync'
        Set-CIPPDlpCompliancePolicy -TenantFilter 'contoso.com' -Template $Template -APIName 'Test' | Should -BeLike '*already has everything the template sets*'
        $script:Sent.Count | Should -Be 0
    }

    It 'keeps the mark of a <Kind> capture through the stored row, the template list, the deploy drawer and a baseline run, and none of them writes' -ForEach @(
        @{ Kind = 'Teams'; Key = 'E1-2'; Field = 'TeamsLocationException' }
        @{ Kind = 'device'; Key = 'E1-3'; Field = 'EndpointDlpLocation' }
    ) {
        $null = Get-ScopeCapture $Key
        $script:StoredRow = [pscustomobject]@{ PartitionKey = 'DlpCompliancePolicyTemplate'; RowKey = 'row-1'; JSON = $script:LastEntity.JSON }
        Mock Get-CIPPAzDataTableEntity { $script:StoredRow }
        $Listed = (Invoke-ListDlpCompliancePolicyTemplates -Request ([pscustomobject]@{ Params = @{ CIPPEndpoint = 'ListDlpCompliancePolicyTemplates' }; Headers = @{}; Query = @{} }) -TriggerMetadata $null).Body[0]
        @($Listed.$Field) | Should -Be @($script:Adele, $script:Finance)
        Set-ScopeTenant $Key
        $Response = Invoke-AddDlpCompliancePolicy -Request ([pscustomobject]@{
                Params  = @{ CIPPEndpoint = 'AddDlpCompliancePolicy' }
                Headers = @{}
                Body    = [pscustomobject]@{ PowerShellCommand = (ConvertTo-Json -InputObject $Listed -Depth 20); selectedTenants = @([pscustomobject]@{ value = 'contoso.com' }) }
            }) -TriggerMetadata $null
        $Response.Body.Results[0].resultText | Should -BeLike '*already has everything the template sets*'
        $Prepared = Get-CIPPBaselineDlpCompliancePolicyTemplateState -Item ([pscustomobject]@{ Variables = [pscustomobject]@{ dlpCompliancePolicyTemplate = 'row-1' } }) -TenantFilter 'contoso.com'
        @($Prepared.Current.nonCompliantDlpPolicies).Count | Should -Be 0
        $script:Sent.Count | Should -Be 0
    }

    It 'reads a list changed after the capture as Purview shows it, as the released version does' {
        $Template = (Get-ScopeCapture 'E1-1').Template
        $Template.PSObject.Properties.Remove('CompleteSnapshot')
        $Template.TeamsLocation = @($script:Adele, $script:Finance, $script:Megan)
        Set-ScopeTenant 'E1-1'
        $Result = Compare-CIPPDlpCompliancePolicy -TenantFilter 'contoso.com' -Template $Template
        @($Result.Differences.Current) | Should -Be @('Adele Vance', 'Finance')
        $null = Set-CIPPDlpCompliancePolicy -TenantFilter 'contoso.com' -Template $Template -APIName 'Test'
        @($script:Sent[0].Params['AddTeamsLocation']) | Should -Be @($script:Adele, $script:Finance, $script:Megan)
    }

    It 'drops the mark when a marked template is saved again from its JSON' {
        $Captured = (Get-ScopeCapture 'E1-1').Saved
        $Captured.ScopeByAddressHash | Should -Not -BeNullOrEmpty
        (Invoke-Capture -Body @{ PowerShellCommand = (ConvertTo-Json -InputObject $Captured -Depth 20) }).StatusCode | Should -Be 200
        $Saved = $script:LastEntity.JSON | ConvertFrom-Json
        @($Saved.TeamsLocation) | Should -Be @($script:Adele, $script:Finance)
        $Saved.PSObject.Properties['ScopeByAddressHash'] | Should -BeNullOrEmpty
        Set-ScopeTenant 'E1-1'
        @((Compare-CIPPDlpCompliancePolicy -TenantFilter 'contoso.com' -Template (ConvertFrom-CIPPDlpTemplateEntity -Entity $script:LastEntity)).Differences.Current) | Should -Be @('Adele Vance', 'Finance')
    }

    It 'grades and deploys an unmarked template as the released version does when <Case>' -ForEach @(
        @{ Case = 'another account shows a display name that is the template''s sign-in name'; Display = 'adele@contoso.onmicrosoft.com'; Name = 'other@contoso.onmicrosoft.com'; Exceptions = @('adele@contoso.onmicrosoft.com', 'Finance'); State = 'InSync'; Fields = @() }
        @{ Case = 'the template names a group by its alias and the policy has one exception more'; Display = 'Adele Vance'; Name = 'adele@contoso.onmicrosoft.com'; Exceptions = @('Finance'); State = 'Drift'; Fields = @('Policy/TeamsLocationException') }
        @{ Case = 'a display name looks like an address other than the sign-in name and the policy has one exception more'; Display = 'adele.vance@contoso.com'; Name = 'adele@contoso.onmicrosoft.com'; Exceptions = @('adele.vance@contoso.com'); State = 'Drift'; Fields = @('Policy/TeamsLocationException') }
    ) {
        $Read = Get-ScopeRead 'E1-2'
        $Read.Policy.ExtendedProperties = $Read.Policy.ExtendedProperties.Replace('"DisplayName":"Adele Vance","Name":"adele@contoso.onmicrosoft.com"', "`"DisplayName`":`"$Display`",`"Name`":`"$Name`"")
        $Read.Policy.TeamsLocationException = @('Finance', $Display)
        $Template = (Get-ScopeCapture 'E1-2').Template
        $Template.PSObject.Properties.Remove('ScopeByAddressHash')
        $Template.PSObject.Properties.Remove('CompleteSnapshot')
        $Template.TeamsLocationException = $Exceptions
        Set-LiveTenant -Policy $Read.Policy -Rules $Read.Rules
        $Result = Compare-CIPPDlpCompliancePolicy -TenantFilter 'contoso.com' -Template $Template
        $Result.State | Should -Be $State
        @($Result.Differences | ForEach-Object { "$($_.Scope)/$($_.Field)" }) | Should -Be $Fields
        $Result.Remediable | Should -BeFalse
        $null = Set-CIPPDlpCompliancePolicy -TenantFilter 'contoso.com' -Template $Template -APIName 'Test'
        $script:Sent.Count | Should -Be 0
    }

    It 'stores the list as Purview shows it, unmarked, when <Case>, and deploying it again writes nothing' -ForEach @(
        @{ Case = 'it holds a security group without mail, which Purview names by its display name'; Key = 'F5-TC'; Verified = $true; Stored = @('Payroll Team') }
        @{ Case = 'CIPP could not read the policy itself'; Key = 'E1-1'; Verified = $false; Stored = @('Adele Vance', 'Finance') }
    ) {
        $Read = Get-ScopeRead $Key
        Set-LiveTenant -Policy $Read.Policy -Rules $Read.Rules
        $Body = if ($Verified) { @{ tenantFilter = 'contoso.com'; Name = $Read.Policy.Name; AssociatedRules = @() } } else { $Read.Policy | Select-Object *, @{ n = 'AssociatedRules'; e = { $Read.Rules } } }
        (Invoke-Capture -Body $Body).StatusCode | Should -Be 200
        $Saved = $script:LastEntity.JSON | ConvertFrom-Json
        @($Saved.TeamsLocation) | Should -Be $Stored
        $Saved.PSObject.Properties['ScopeByAddressHash'] | Should -BeNullOrEmpty
        $Template = ConvertFrom-CIPPDlpTemplateEntity -Entity $script:LastEntity
        (Compare-CIPPDlpCompliancePolicy -TenantFilter 'contoso.com' -Template $Template).State | Should -Be 'InSync'
        Set-CIPPDlpCompliancePolicy -TenantFilter 'contoso.com' -Template $Template -APIName 'Test' | Should -BeLike '*already has everything the template sets*'
        $script:Sent.Count | Should -Be 0
    }

    It 'keeps a verified capture unmarked when a non-mail-enabled group display name looks like an address' {
        $Read = Get-ScopeRead 'F5-TC'
        $Read.Policy.ExtendedProperties = $Read.Policy.ExtendedProperties.Replace('Payroll Team', $script:Adele)
        $Read.Policy.TeamsLocation = @($script:Adele)
        Set-LiveTenant -Policy $Read.Policy -Rules $Read.Rules

        (Invoke-Capture -Body @{ tenantFilter = 'contoso.com'; Name = $Read.Policy.Name; AssociatedRules = @() }).Body.Results | Should -BeLike '*partial copy*policy: TeamsLocation (sign-in name or email address missing)*'
        $Saved = $script:LastEntity.JSON | ConvertFrom-Json
        @($Saved.TeamsLocation) | Should -Be @($script:Adele)
        $Saved.PSObject.Properties['ScopeByAddressHash'] | Should -BeNullOrEmpty
        $script:LastEntity.Keys | Should -Not -Contain 'CompleteSnapshotHash'
    }

    It 'leaves the address mark off when Purview only returns the plain scope list' {
        $Read = Get-ScopeRead 'E1-1'
        $Read.Policy.ExtendedProperties = $null
        $Read.Policy.TeamsLocation = @($script:Adele)
        Set-LiveTenant -Policy $Read.Policy -Rules $Read.Rules

        (Invoke-Capture -Body @{ tenantFilter = 'contoso.com'; Name = $Read.Policy.Name; AssociatedRules = @() }).Body.Results | Should -BeLike '*partial copy*policy: TeamsLocation (sign-in name or email address missing)*'
        $Saved = $script:LastEntity.JSON | ConvertFrom-Json
        @($Saved.TeamsLocation) | Should -Be @($script:Adele)
        $Saved.PSObject.Properties['ScopeByAddressHash'] | Should -BeNullOrEmpty
        $script:LastEntity.Keys | Should -Not -Contain 'CompleteSnapshotHash'

        $Template = ConvertFrom-CIPPDlpTemplateEntity -Entity $script:LastEntity
        $Read = Get-ScopeRead 'E1-1'
        $Read.Policy.TeamsLocation = @($script:Adele, $script:Finance)
        Set-LiveTenant -Policy $Read.Policy -Rules $Read.Rules
        Set-CIPPDlpCompliancePolicy -TenantFilter 'contoso.com' -Template $Template -APIName 'Test' | Should -BeLike '*already has everything the template sets*'
        $script:Sent.Count | Should -Be 0
    }

    It 'keeps a capture partial when the extended binding is unreadable and the plain scope list is absent' {
        $Read = Get-ScopeRead 'F5-TC'
        $Read.Policy.TeamsLocation = $null
        Set-LiveTenant -Policy $Read.Policy -Rules $Read.Rules

        (Invoke-Capture -Body @{ tenantFilter = 'contoso.com'; Name = $Read.Policy.Name; AssociatedRules = @() }).Body.Results | Should -BeLike '*partial copy*Teams or device scope*'
        $script:LastEntity.Keys | Should -Not -Contain 'CompleteSnapshotHash'
    }

    It 'reports an unreadable Teams exception before guessing whether the policy already excludes that address' {
        $Template = (Get-ScopeCapture 'E1-2').Template
        $Read = Get-ScopeRead 'E1-2'
        $Read.Policy.ExtendedProperties = $Read.Policy.ExtendedProperties.Replace('"Name":"adele@contoso.onmicrosoft.com"', '"Name":""')
        Set-LiveTenant -Policy $Read.Policy -Rules $Read.Rules

        { Compare-CIPPDlpCompliancePolicy -TenantFilter 'contoso.com' -Template $Template } | Should -Throw '*could not verify the addresses in TeamsLocationException*'
        Set-CIPPDlpCompliancePolicy -TenantFilter 'contoso.com' -Template $Template -APIName 'Test' | Should -BeLike '*could not verify the addresses in TeamsLocationException*'
        $script:Sent.Count | Should -Be 0
    }

    It 'shows that Purview could not verify the addresses, as an error and with nothing written, in the baseline row, the classic standard and the deploy, when a member the template names is missing beside a group without mail' {
        $null = Get-ScopeCapture 'E1-1'
        $script:StoredRow = [pscustomobject]@{ PartitionKey = 'DlpCompliancePolicyTemplate'; RowKey = 'row-1'; JSON = $script:LastEntity.JSON }
        Mock Get-CIPPAzDataTableEntity { $script:StoredRow }
        $Read = Get-ScopeRead 'E1-1'
        $Group = ((Get-ScopeRead 'F5-TC').Policy.ExtendedProperties | ConvertFrom-Json -Depth 20).DlpBindings.Inclusions[0]
        $Extended = $Read.Policy.ExtendedProperties | ConvertFrom-Json -Depth 20
        $Extended.DlpBindings.Inclusions = @($Extended.DlpBindings.Inclusions[0], $Group)
        $Read.Policy.ExtendedProperties = ConvertTo-Json -InputObject $Extended -Depth 20 -Compress
        $Read.Policy.TeamsLocation = @('Adele Vance', $Group.DisplayName)
        $Text = 'Purview could not verify the addresses in TeamsLocation. Check who the policy applies to in Purview before deploying the template.'
        Set-LiveTenant -Policy $Read.Policy -Rules $Read.Rules

        $Prepared = Get-CIPPBaselineDlpCompliancePolicyTemplateState -Item ([pscustomobject]@{ Variables = [pscustomobject]@{ dlpCompliancePolicyTemplate = 'row-1' } }) -TenantFilter 'contoso.com'
        $Prepared.Current | Should -BeNullOrEmpty
        $Prepared.NoDataReason | Should -Be "Could not compare DLP policy 'Teams Named DLP': $Text"

        Mock Set-CIPPStandardsCompareField { $script:Reported = $CurrentValue }
        Invoke-CIPPStandardDlpCompliancePolicyTemplate -Tenant 'contoso.com' -Settings ([pscustomobject]@{ dlpCompliancePolicyTemplate = @('row-1'); remediate = $true; report = $true })
        $script:Reported.NonCompliantPolicies[0].State | Should -Be 'Error'
        $script:Reported.NonCompliantPolicies[0].Error | Should -Be "Could not check DLP policy 'Teams Named DLP': $Text"

        $Response = Invoke-AddDlpCompliancePolicy -Request ([pscustomobject]@{
                Params  = @{ CIPPEndpoint = 'AddDlpCompliancePolicy' }
                Headers = @{}
                Body    = [pscustomobject]@{ PowerShellCommand = $script:StoredRow.JSON; selectedTenants = @([pscustomobject]@{ value = 'contoso.com' }) }
            }) -TriggerMetadata $null
        $Response.StatusCode | Should -Be 500
        $Response.Body.Results[0].state | Should -Be 'error'
        $Response.Body.Results[0].resultText | Should -Be "Could not deploy DLP compliance policy 'Teams Named DLP' to contoso.com: $Text"
        $script:Sent.Count | Should -Be 0
    }

    It 'adds a user to a <Kind> policy that names specific users and groups, by sign-in name, then grades it in sync with what Microsoft held after the add' -ForEach @(
        @{ Kind = 'Teams'; Key = 'E1-1'; Field = 'TeamsLocation' }
        @{ Kind = 'device'; Key = 'E1-3'; Field = 'EndpointDlpLocation' }
    ) {
        $Template = (Get-ScopeCapture "$Key-after-add").Template
        Set-ScopeTenant $Key
        $Result = Compare-CIPPDlpCompliancePolicy -TenantFilter 'contoso.com' -Template $Template
        @($Result.Differences | ForEach-Object { "$($_.Scope)/$($_.Field)" }) | Should -Be @("Policy/$Field")
        $Result.Remediable | Should -BeTrue
        Set-CIPPDlpCompliancePolicy -TenantFilter 'contoso.com' -Template $Template -APIName 'Test' | Should -BeLike 'Updated*'
        @($script:Sent.Cmdlet) | Should -Be @('Set-DlpCompliancePolicy')
        $Sent = $script:Sent[0].Params
        @($Sent.Keys | Sort-Object) | Should -Be @("Add$Field", 'Identity')
        @($Sent["Add$Field"]) | Should -Be @($script:Megan)

        Set-ScopeTenant "$Key-after-add"
        (Compare-CIPPDlpCompliancePolicy -TenantFilter 'contoso.com' -Template $Template).State | Should -Be 'InSync'
    }

    It 'sends the scope changes the released version sends, by sign-in name: <Case>' -ForEach @(
        @{ Case = 'everyone over named users and groups'; Template = 'E1-2'; Live = 'E1-1'; Sent = @{ AddTeamsLocation = @('All') } }
        @{ Case = 'an exception the policy lacks'; Template = 'E1-2'; Live = 'E1-2-after-remove-exception'; Sent = @{ AddTeamsLocationException = @('adele@contoso.onmicrosoft.com') } }
        @{ Case = 'users and groups where the policy names none'; Template = 'E1-1'; Live = 'E1-3'; Sent = @{ AddTeamsLocation = @('adele@contoso.onmicrosoft.com', 'finance@contoso.onmicrosoft.com') } }
    ) {
        $Capture = Get-ScopeCapture $Template
        $Capture.Template | Add-Member -NotePropertyName CompleteSnapshot -NotePropertyValue $false -Force
        Set-ScopeTenant $Live -Name $Capture.Template.Name -RulesFrom $Template
        $null = Set-CIPPDlpCompliancePolicy -TenantFilter 'contoso.com' -Template $Capture.Template -APIName 'Test'
        $Policy = $script:Sent.Where({ $_.Cmdlet -eq 'Set-DlpCompliancePolicy' })[0].Params
        foreach ($Key in $Sent.Keys) { @($Policy[$Key]) | Should -Be $Sent[$Key] }
    }

    It 'sends what the released version sends for a <Kind> template saved before sign-in names were stored when a member is missing' -ForEach @(
        @{ Kind = 'Teams'; Key = 'E1-1'; Field = 'TeamsLocation'; Old = @('Adele Vance', 'Finance', 'Megan Bowen') }
        @{ Kind = 'device'; Key = 'E1-3'; Field = 'EndpointDlpLocation'; Old = @('Finance', 'Megan Bowen', 'Adele Vance') }
    ) {
        $Template = (Get-ScopeCapture $Key).Template
        $Template.PSObject.Properties.Remove('CompleteSnapshot')
        $Template.$Field = $Old
        Set-ScopeTenant $Key
        $Result = Compare-CIPPDlpCompliancePolicy -TenantFilter 'contoso.com' -Template $Template
        @($Result.Differences | ForEach-Object { "$($_.Scope)/$($_.Field)" }) | Should -Be @("Policy/$Field")
        $null = Set-CIPPDlpCompliancePolicy -TenantFilter 'contoso.com' -Template $Template -APIName 'Test'
        @($script:Sent.Cmdlet) | Should -Be @('Set-DlpCompliancePolicy')
        @($script:Sent[0].Params["Add$Field"]) | Should -Be @('Megan Bowen')
    }

    It 'never reads a member Purview shows as All as everyone unless the policy applies to everyone' {
        $Read = Get-ScopeRead 'E1-1'
        $Read.Policy.ExtendedProperties = $Read.Policy.ExtendedProperties.Replace('"DisplayName":"Finance","Name":"finance@contoso.onmicrosoft.com"', '"DisplayName":"All","Name":""')
        Set-LiveTenant -Policy $Read.Policy -Rules $Read.Rules
        (Invoke-Capture -Body @{ tenantFilter = 'contoso.com'; Name = $Read.Policy.Name; AssociatedRules = @() }).StatusCode | Should -Be 200
        $Template = ConvertFrom-CIPPDlpTemplateEntity -Entity $script:LastEntity
        @($Template.TeamsLocation) | Should -Be @('Adele Vance', 'Finance')

        $Live = ConvertTo-CIPPDlpPolicyParams -Source $Read.Policy -ByAddress
        @($Live['TeamsLocation']) | Should -Be @($script:Adele, 'All')

        Set-LiveTenant -Policy $null -Rules @()
        Set-CIPPDlpCompliancePolicy -TenantFilter 'contoso.com' -Template $Template -APIName 'Test' | Should -BeLike 'Created*'
        @($script:Sent[0].Params['TeamsLocation']) | Should -Be @('Adele Vance', 'Finance')
    }

    It 'reports a member of another kind added to a list the template holds by address, and adds nothing' {
        $Template = (Get-ScopeCapture 'E1-1').Template
        $Template.PSObject.Properties.Remove('CompleteSnapshot')
        $Read = Get-ScopeRead 'E1-1'
        $Read.Policy.ExtendedProperties = $Read.Policy.ExtendedProperties.Replace('"Inclusions":[', '"Inclusions":[{"DisplayName":"Sales Unit","Name":"5f0c2a7e-0000-4000-8000-000000000004","ImmutableIdentity":"5f0c2a7e-0000-4000-8000-000000000004","Type":4,"Workload":2048},')
        $Read.Policy.TeamsLocation = @('Sales Unit', 'Adele Vance', 'Finance')
        Set-LiveTenant -Policy $Read.Policy -Rules $Read.Rules
        $Result = Compare-CIPPDlpCompliancePolicy -TenantFilter 'contoso.com' -Template $Template
        @($Result.Differences | ForEach-Object { "$($_.Scope)/$($_.Field)" }) | Should -Be @('Policy/TeamsLocation')
        @($Result.Differences[0].Current) | Should -Be @('Sales Unit', $script:Adele, $script:Finance)
        $Result.Remediable | Should -BeFalse
        $null = Set-CIPPDlpCompliancePolicy -TenantFilter 'contoso.com' -Template $Template -APIName 'Test'
        $script:Sent.Count | Should -Be 0
    }

    It 'shows Microsoft''s refusal in the deploy answer and the baseline row when a template switches a policy between <Case>' -ForEach @(
        @{ Case = 'named users and groups and everyone'; Template = 'E1-2'; Live = 'E1-1'; Sent = 'All' }
        @{ Case = 'everyone and named users and groups'; Template = 'E1-1'; Live = 'E1-2'; Sent = 'adele@contoso.onmicrosoft.com' }
    ) {
        $Template = (Get-ScopeCapture $Template).Template
        $Template.PSObject.Properties.Remove('CompleteSnapshot')
        $Refusal = "|Microsoft.Exchange.Management.UnifiedPolicy.BindingCannotCombineAllWithIndividualBindingsException|Teams 'All' location cannot be combined with individual locations"
        $script:StoredRow = [pscustomobject]@{ JSON = ConvertTo-Json -InputObject $Template -Depth 20 }
        Mock Get-CIPPAzDataTableEntity { $script:StoredRow }
        foreach ($Path in @('Deploy', 'Baseline')) {
            Set-ScopeTenant $Live -Name $Template.Name -RulesFrom 'E1-1'
            Mock New-ExoRequest { $script:Sent.Add([pscustomobject]@{ Cmdlet = $cmdlet; Params = $cmdParams }); throw $Refusal } -ParameterFilter { $cmdlet -eq 'Set-DlpCompliancePolicy' }
            if ($Path -eq 'Deploy') {
                $Response = Invoke-AddDlpCompliancePolicy -Request ([pscustomobject]@{
                        Params  = @{ CIPPEndpoint = 'AddDlpCompliancePolicy' }
                        Headers = @{}
                        Body    = [pscustomobject]@{ PowerShellCommand = (ConvertTo-Json -InputObject $Template -Depth 20); selectedTenants = @([pscustomobject]@{ value = 'contoso.com' }) }
                    }) -TriggerMetadata $null
                $Response.StatusCode | Should -Be 500
                $Response.Body.Results[0].state | Should -Be 'error'
                $Response.Body.Results[0].resultText | Should -Be "Could not deploy DLP compliance policy '$($Template.Name)' to contoso.com: $Refusal"
            } else {
                $Prepared = Get-CIPPBaselineDlpCompliancePolicyTemplateState -Item ([pscustomobject]@{ Variables = [pscustomobject]@{ dlpCompliancePolicyTemplate = 'row-1' } }) -TenantFilter 'contoso.com'
                $Prepared.Current.nonCompliantDlpPolicies[0].State | Should -Be 'Drift'
                @($Prepared.Current.nonCompliantDlpPolicies[0].Fields) | Should -Contain 'Policy/TeamsLocation'
                { Invoke-CIPPBaselineDlpCompliancePolicyTemplate -Remediate $true -TenantFilter 'contoso.com' -Current $Prepared.Current } | Should -Throw "Could not deploy DLP compliance policy '$($Template.Name)' to contoso.com: $Refusal"
            }
            @($script:Sent.Cmdlet) | Should -Be @('Set-DlpCompliancePolicy') -Because $Path
            @($script:Sent[0].Params['AddTeamsLocation']) | Should -Contain $Sent -Because $Path
        }
    }

    It 'does not let another account whose display name is a sign-in name in the template stand in for it' {
        $Template = (Get-ScopeCapture 'E1-1').Template
        $Read = Get-ScopeRead 'E1-1'
        $Read.Policy.ExtendedProperties = $Read.Policy.ExtendedProperties.Replace('"DisplayName":"Adele Vance","Name":"adele@contoso.onmicrosoft.com"', '"DisplayName":"adele@contoso.onmicrosoft.com","Name":"other@contoso.onmicrosoft.com"')
        $Read.Policy.TeamsLocation = @('adele@contoso.onmicrosoft.com', 'Finance')
        Set-LiveTenant -Policy $Read.Policy -Rules $Read.Rules
        $Result = Compare-CIPPDlpCompliancePolicy -TenantFilter 'contoso.com' -Template $Template
        $Result.State | Should -Be 'Drift'
        @($Result.Differences.Field) | Should -Contain 'TeamsLocation'
    }

    It 'grades an old template that names a guest by a display name holding an @ as before, and writes nothing: <Case>' -ForEach @(
        @{ Case = 'beside a group'; Keep = 2 }
        @{ Case = 'alone'; Keep = 1 }
    ) {
        $Read = Get-ScopeRead 'E1-1'
        $Extended = $Read.Policy.ExtendedProperties | ConvertFrom-Json -Depth 20
        $Extended.DlpBindings.Inclusions[0].DisplayName = 'adele.guest@fabrikam.com'
        $Extended.DlpBindings.Inclusions[0].Name = 'adele.guest_fabrikam.com#EXT#@contoso.onmicrosoft.com'
        $Extended.DlpBindings.Inclusions = @($Extended.DlpBindings.Inclusions[0..($Keep - 1)])
        $Read.Policy.ExtendedProperties = ConvertTo-Json -InputObject $Extended -Depth 20 -Compress
        $Read.Policy.TeamsLocation = @(@('adele.guest@fabrikam.com', 'Finance')[0..($Keep - 1)])
        $Template = (Get-ScopeCapture 'E1-1').Template
        $Template.PSObject.Properties.Remove('CompleteSnapshot')
        $Template.TeamsLocation = @(@('adele.guest@fabrikam.com', 'Finance')[0..($Keep - 1)])
        Set-LiveTenant -Policy $Read.Policy -Rules $Read.Rules
        (Compare-CIPPDlpCompliancePolicy -TenantFilter 'contoso.com' -Template $Template).State | Should -Be 'InSync'
        Set-CIPPDlpCompliancePolicy -TenantFilter 'contoso.com' -Template $Template -APIName 'Test' | Should -BeLike '*already has everything the template sets*'
        $script:Sent.Count | Should -Be 0
    }

    It 'keeps a group alias in a legacy Teams template when the binding has a different display name' {
        $Read = Get-ScopeRead 'E1-1'
        $Template = (Get-ScopeCapture 'E1-1').Template
        $Template.PSObject.Properties.Remove('CompleteSnapshot')
        $Template.TeamsLocation = $Read.Policy.TeamsLocation
        $Read.Policy.ExtendedProperties = $Read.Policy.ExtendedProperties.Replace('"DisplayName":"Finance"', '"DisplayName":"Finance Team"')
        Set-LiveTenant -Policy $Read.Policy -Rules $Read.Rules
        (Compare-CIPPDlpCompliancePolicy -TenantFilter 'contoso.com' -Template $Template).State | Should -Be 'InSync'
        Set-CIPPDlpCompliancePolicy -TenantFilter 'contoso.com' -Template $Template -APIName 'Test' | Should -BeLike '*already has everything the template sets*'
        $script:Sent.Count | Should -Be 0
    }

    It 'stores the whole list as Purview shows it when one user or group has no sign-in name or address, and deploying it again writes nothing' {
        $Read = Get-ScopeRead 'E1-1'
        $Read.Policy.ExtendedProperties = $Read.Policy.ExtendedProperties.Replace('"Name":"finance@contoso.onmicrosoft.com"', '"Name":""')
        Set-LiveTenant -Policy $Read.Policy -Rules $Read.Rules
        $null = Invoke-Capture -Body @{ tenantFilter = 'contoso.com'; Name = $Read.Policy.Name; AssociatedRules = @() }
        $Template = ConvertFrom-CIPPDlpTemplateEntity -Entity $script:LastEntity
        @($Template.TeamsLocation) | Should -Be @('Adele Vance', 'Finance')
        (Compare-CIPPDlpCompliancePolicy -TenantFilter 'contoso.com' -Template $Template).State | Should -Be 'InSync'
        Set-CIPPDlpCompliancePolicy -TenantFilter 'contoso.com' -Template $Template -APIName 'Test' | Should -BeLike '*already has everything the template sets*'
        $script:Sent.Count | Should -Be 0
    }

    It 'keeps a Teams list as Purview shows it when a binding of another kind is in it' {
        $Read = Get-ScopeRead 'E1-1'
        $Read.Policy.ExtendedProperties = $Read.Policy.ExtendedProperties.Replace('"Type":3,', '"Type":4,')
        Set-LiveTenant -Policy $Read.Policy -Rules $Read.Rules
        $null = Invoke-Capture -Body @{ tenantFilter = 'contoso.com'; Name = 'Teams Named DLP'; AssociatedRules = @() }
        @(($script:LastEntity.JSON | ConvertFrom-Json).TeamsLocation) | Should -Be @('Adele Vance', 'Finance')
    }

    It 'marks a capture of a <Kind> policy complete when every user and group has a sign-in name or email address' -ForEach @(
        @{ Kind = 'Teams'; Key = 'E1-1' }
        @{ Kind = 'Teams'; Key = 'E1-2' }
        @{ Kind = 'device'; Key = 'E1-3' }
        @{ Kind = 'device'; Key = 'E1-4' }
    ) {
        $Capture = Get-ScopeCapture $Key
        $Capture.Response.Body.Results | Should -BeLike '*complete copy*'
        $Capture.Template.CompleteSnapshot | Should -BeTrue
    }

    It 'keeps a capture partial, and names the list, when a Teams or device user or group has no sign-in name or email address: <Case>' -ForEach @(
        @{ Case = 'a binding without one'; Old = '"Name":"finance@contoso.onmicrosoft.com"'; New = '"Name":""' }
        @{ Case = 'a binding of another kind'; Old = '"Type":3,'; New = '"Type":4,' }
    ) {
        $Read = Get-ScopeRead 'E1-1'
        $Read.Policy.ExtendedProperties = $Read.Policy.ExtendedProperties.Replace($Old, $New)
        Set-LiveTenant -Policy $Read.Policy -Rules $Read.Rules
        $Response = Invoke-Capture -Body @{ tenantFilter = 'contoso.com'; Name = 'Teams Named DLP'; AssociatedRules = @() }
        $Response.Body.Results | Should -BeLike '*partial copy*policy: TeamsLocation (sign-in name or email address missing)*'
        $script:LastEntity.Keys | Should -Not -Contain 'CompleteSnapshotHash'
    }

    It 'removes a <Case> the complete template does not have, as Microsoft was seen to accept, then grades it in sync' -ForEach @(
        @{ Case = 'Teams user'; Template = 'E1-1'; Live = 'E1-1-after-add'; Sent = @{ RemoveTeamsLocation = @('megan@contoso.onmicrosoft.com') } }
        @{ Case = 'device user'; Template = 'E1-3'; Live = 'E1-3-after-add'; Sent = @{ RemoveEndpointDlpLocation = @('megan@contoso.onmicrosoft.com') } }
        @{ Case = 'Teams exception'; Template = 'E1-2-after-remove-exception'; Live = 'E1-2'; Sent = @{ RemoveTeamsLocationException = @('adele@contoso.onmicrosoft.com') } }
    ) {
        $Template = (Get-ScopeCapture $Template).Template
        $Template.CompleteSnapshot | Should -BeTrue
        Set-ScopeTenant $Live
        $Result = Compare-CIPPDlpCompliancePolicy -TenantFilter 'contoso.com' -Template $Template
        $Result.State | Should -Be 'Drift'
        $Result.Remediable | Should -BeTrue
        Set-CIPPDlpCompliancePolicy -TenantFilter 'contoso.com' -Template $Template -APIName 'Test' | Should -BeLike 'Updated*'
        @($script:Sent.Cmdlet) | Should -Be @('Set-DlpCompliancePolicy')
        $Params = $script:Sent[0].Params
        @($Params.Keys | Sort-Object) | Should -Be @(@($Sent.Keys) + 'Identity' | Sort-Object)
        foreach ($Key in $Sent.Keys) { @($Params[$Key]) | Should -Be $Sent[$Key] }

        Set-ScopeTenant ($Live -eq 'E1-2' ? 'E1-2-after-remove-exception' : ($Live -replace '-after.*$')) -RulesFrom ($Live -replace '-after.*$')
        (Compare-CIPPDlpCompliancePolicy -TenantFilter 'contoso.com' -Template $Template).State | Should -Be 'InSync'
    }

    It 'reads a complete template''s list by address even when it equals the list Purview shows' {
        $Template = (Get-ScopeCapture 'E1-1').Template
        $Template.TeamsLocation = @($script:Adele, $script:Finance)
        $Template | Add-Member -NotePropertyName CompleteSnapshot -NotePropertyValue $true -Force
        $Read = Get-ScopeRead 'E1-1'
        $Read.Policy.ExtendedProperties = $Read.Policy.ExtendedProperties.Replace('"Name":"adele@contoso.onmicrosoft.com"', '"Name":"other@contoso.onmicrosoft.com"')
        $Read.Policy.TeamsLocation = @($script:Adele, $script:Finance)
        Set-LiveTenant -Policy $Read.Policy -Rules $Read.Rules
        $Result = Compare-CIPPDlpCompliancePolicy -TenantFilter 'contoso.com' -Template $Template
        $Result.State | Should -Be 'Drift'
        @($Result.Differences.Field) | Should -Contain 'TeamsLocation'
    }

    It 'switches a Teams policy to <Case> in one update from a complete template, then grades it in sync' -ForEach @(
        @{ Case = 'everyone from named users and groups'; Template = 'E1-2'; Live = 'E1-1'; After = 'E1-2'; Sent = @{ AddTeamsLocation = @('All'); RemoveTeamsLocation = @('adele@contoso.onmicrosoft.com', 'finance@contoso.onmicrosoft.com'); AddTeamsLocationException = @('adele@contoso.onmicrosoft.com', 'finance@contoso.onmicrosoft.com') } }
        @{ Case = 'named users and groups from everyone'; Template = 'E1-1'; Live = 'E1-2'; After = 'E1-1'; Sent = @{ AddTeamsLocation = @('adele@contoso.onmicrosoft.com', 'finance@contoso.onmicrosoft.com'); RemoveTeamsLocation = @('All') } }
    ) {
        $Template = (Get-ScopeCapture $Template).Template
        $Template.CompleteSnapshot | Should -BeTrue
        $Read = Get-ScopeRead $Live $Template.Name
        if ($Live -eq 'E1-2') {
            $Extended = $Read.Policy.ExtendedProperties | ConvertFrom-Json -Depth 20
            $Extended.DlpBindings.Exclusions = @()
            $Read.Policy.ExtendedProperties = ConvertTo-Json -InputObject $Extended -Depth 20 -Compress
            $Read.Policy.TeamsLocationException = @()
        }
        Set-LiveTenant -Policy $Read.Policy -Rules (Get-ScopeRead $After).Rules
        (Compare-CIPPDlpCompliancePolicy -TenantFilter 'contoso.com' -Template $Template).Remediable | Should -BeTrue
        Set-CIPPDlpCompliancePolicy -TenantFilter 'contoso.com' -Template $Template -APIName 'Test' | Should -BeLike 'Updated*'
        @($script:Sent.Cmdlet) | Should -Be @('Set-DlpCompliancePolicy')
        $Params = $script:Sent[0].Params
        @($Params.Keys | Sort-Object) | Should -Be @(@($Sent.Keys) + 'Identity' | Sort-Object)
        foreach ($Key in $Sent.Keys) { @($Params[$Key]) | Should -Be $Sent[$Key] -Because $Key }

        Set-ScopeTenant $After
        (Compare-CIPPDlpCompliancePolicy -TenantFilter 'contoso.com' -Template $Template).State | Should -Be 'InSync'
    }

    It 'shows Microsoft''s refusal, and writes nothing else, when a complete repair removes a security group without mail, which Purview names by its display name' {
        $Template = (Get-ScopeCapture 'E1-1').Template
        $Read = Get-ScopeRead 'E1-1'
        $Group = ((Get-ScopeRead 'F5-TC').Policy.ExtendedProperties | ConvertFrom-Json -Depth 20).DlpBindings.Inclusions[0]
        $Extended = $Read.Policy.ExtendedProperties | ConvertFrom-Json -Depth 20
        $Extended.DlpBindings.Inclusions = @($Extended.DlpBindings.Inclusions; $Group)
        $Read.Policy.ExtendedProperties = ConvertTo-Json -InputObject $Extended -Depth 20 -Compress
        $Read.Policy.TeamsLocation = @($Read.Policy.TeamsLocation; $Group.DisplayName)
        $Refusal = "|Microsoft.Exchange.Management.UnifiedPolicy.ErrorFindAdRecipientException|Could not find recipient 'Payroll Team'. If newly created please retry the operation after sometime. If deleted or expired please reset with valid values and try again."
        Set-LiveTenant -Policy $Read.Policy -Rules $Read.Rules
        Mock New-ExoRequest { $script:Sent.Add([pscustomobject]@{ Cmdlet = $cmdlet; Params = $cmdParams }); throw $Refusal } -ParameterFilter { $cmdlet -eq 'Set-DlpCompliancePolicy' }
        $Template.CompleteSnapshot | Should -BeTrue
        $Result = Compare-CIPPDlpCompliancePolicy -TenantFilter 'contoso.com' -Template $Template
        @($Result.Differences | ForEach-Object { "$($_.Scope)/$($_.Field)" }) | Should -Be @('Policy/TeamsLocation')
        $Result.Remediable | Should -BeTrue
        Set-CIPPDlpCompliancePolicy -TenantFilter 'contoso.com' -Template $Template -APIName 'Test' | Should -BeLike "Could not deploy DLP compliance policy 'Teams Named DLP' to contoso.com*$Refusal*"
        @($script:Sent.Cmdlet) | Should -Be @('Set-DlpCompliancePolicy')
        @($script:Sent[0].Params['RemoveTeamsLocation']) | Should -Be @('Payroll Team')
    }

    It 'keeps a capture of a Teams policy that holds a security group without mail partial' {
        $Read = Get-ScopeRead 'F5-TC'
        Set-LiveTenant -Policy $Read.Policy -Rules @()
        (Invoke-Capture -Body @{ tenantFilter = 'contoso.com'; Name = $Read.Policy.Name; AssociatedRules = @() }).Body.Results | Should -BeLike '*partial copy*TeamsLocation (sign-in name or email address missing)*'
        (ConvertFrom-CIPPDlpTemplateEntity -Entity $script:LastEntity).CompleteSnapshot | Should -BeNullOrEmpty
    }

    It 'repairs the rest and reports, without removing it, a <Case> the complete template does not hold' -ForEach @(
        @{ Case = 'Teams location on an email policy'; Field = 'TeamsLocation' }
        @{ Case = 'device location on an email policy'; Field = 'EndpointDlpLocation' }
        @{ Case = 'Teams location on a policy whose template holds no location'; Field = 'TeamsLocation'; NoLocation = $true }
    ) {
        $Template = New-HandTemplate
        $Template | Add-Member -NotePropertyName CompleteSnapshot -NotePropertyValue $true
        $Live = @{ $Field = @('All') }
        if ($NoLocation) { $Template.PSObject.Properties.Remove('ExchangeLocation'); $Live['ExchangeLocation'] = @() }
        Set-LiveTenant -Policy (New-LivePolicy $Live) -Rules @(New-LiveRule @{ ReportSeverityLevel = 'High' })
        $Result = Compare-CIPPDlpCompliancePolicy -TenantFilter 'contoso.com' -Template $Template
        @($Result.Differences | ForEach-Object { "$($_.Scope)/$($_.Field)" } | Sort-Object) | Should -Be @("Policy/$Field $script:KeptReason", "Rule 'Finance Rule'/ReportSeverityLevel")
        $Result.Remediable | Should -BeTrue
        $Deploy = Set-CIPPDlpCompliancePolicy -TenantFilter 'contoso.com' -Template $Template -APIName 'Test'
        $Deploy | Should -BeLike "Failed to repair the DLP policy completely.*updated rule 'Finance Rule'*Not repaired: $Field is set on the live policy and CIPP does not remove it."
        @($script:Sent.Cmdlet) | Should -Be @('Set-DlpComplianceRule')

        Set-LiveTenant -Policy (New-LivePolicy $Live) -Rules @(New-LiveRule)
        $Result = Compare-CIPPDlpCompliancePolicy -TenantFilter 'contoso.com' -Template $Template
        @($Result.Differences | ForEach-Object { "$($_.Scope)/$($_.Field)" }) | Should -Be @("Policy/$Field $script:KeptReason")
        $Result.Remediable | Should -BeFalse
        Set-CIPPDlpCompliancePolicy -TenantFilter 'contoso.com' -Template $Template -APIName 'Test' | Should -BeLike "Failed to repair the DLP policy completely. Nothing was written*Not repaired: $Field is set on the live policy and CIPP does not remove it."
        $script:Sent.Count | Should -Be 0
    }

    It 'reports, without removing it, a <Case> the complete template does not hold, and writes nothing else' -ForEach @(
        @{ Case = 'device location on a Teams policy'; Field = 'EndpointDlpLocation' }
        @{ Case = 'list of exceptions'; Field = 'TeamsLocationException' }
    ) {
        if ($Field -eq 'EndpointDlpLocation') {
            $Template = (Get-ScopeCapture 'E1-1').Template
            $Read = Get-ScopeRead 'E1-1'
            $Read.Policy.ExtendedProperties = $Read.Policy.ExtendedProperties.Replace('"Inclusions":[', '"Inclusions":[{"DisplayName":"All","Name":"All","ImmutableIdentity":"All","Type":1,"Workload":8192},')
            $Read.Policy | Add-Member -NotePropertyName EndpointDlpLocation -NotePropertyValue @('All') -Force
        } else {
            $Read = Get-ScopeRead 'E1-2'
            $Extended = $Read.Policy.ExtendedProperties | ConvertFrom-Json -Depth 20
            $Extended.DlpBindings.Exclusions = @()
            $Read.Policy.ExtendedProperties = ConvertTo-Json -InputObject $Extended -Depth 20 -Compress
            $Read.Policy.TeamsLocationException = @()
            Set-LiveTenant -Policy $Read.Policy -Rules $Read.Rules
            $Template = ConvertFrom-CIPPDlpTemplateEntity -Entity (& { $null = Invoke-Capture -Body @{ tenantFilter = 'contoso.com'; Name = 'Teams Everyone DLP'; AssociatedRules = @() }; $script:LastEntity })
            $Template.PSObject.Properties.Name | Should -Not -Contain 'TeamsLocationException'
            $Read = Get-ScopeRead 'E1-2'
        }
        $Template.CompleteSnapshot | Should -BeTrue
        Set-LiveTenant -Policy $Read.Policy -Rules $Read.Rules
        $Result = Compare-CIPPDlpCompliancePolicy -TenantFilter 'contoso.com' -Template $Template
        @($Result.Differences | ForEach-Object { "$($_.Scope)/$($_.Field)" }) | Should -Be @("Policy/$Field $script:KeptReason")
        $Result.Remediable | Should -BeFalse
        Set-CIPPDlpCompliancePolicy -TenantFilter 'contoso.com' -Template $Template -APIName 'Test' | Should -BeLike "Failed to repair the DLP policy completely. Nothing was written*Not repaired: $Field is set on the live policy and CIPP does not remove it."
        $script:Sent.Count | Should -Be 0
    }

    It 'says why in the baseline row and the standard''s report when a <Field> the complete template does not hold is the only drift' -ForEach @(
        @{ Field = 'TeamsLocation' }
        @{ Field = 'EndpointDlpLocation' }
    ) {
        Set-LiveTenant -Policy (New-LivePolicy) -Rules @(New-LiveRule)
        $null = Invoke-Capture -Body @{ tenantFilter = 'contoso.com'; Name = 'Finance DLP'; AssociatedRules = @() }
        $script:StoredRow = [pscustomobject]$script:LastEntity
        Mock Get-CIPPAzDataTableEntity { $script:StoredRow }
        Set-LiveTenant -Policy (New-LivePolicy @{ $Field = @('All') }) -Rules @(New-LiveRule)
        $Prepared = Get-CIPPBaselineDlpCompliancePolicyTemplateState -Item ([pscustomobject]@{ Variables = [pscustomobject]@{ dlpCompliancePolicyTemplate = 'row-1' } }) -TenantFilter 'contoso.com'
        @($Prepared.Current.nonCompliantDlpPolicies[0].Fields) | Should -Be @("Policy/$Field $script:KeptReason")
        { Invoke-CIPPBaselineDlpCompliancePolicyTemplate -Remediate $true -TenantFilter 'contoso.com' -Current $Prepared.Current } | Should -Throw "Deploying the DLP template cannot fix this policy, so nothing was written. Finance DLP: Drift Policy/$Field $script:KeptReason"

        Mock Set-CIPPStandardsCompareField { $script:StandardRow = $CurrentValue }
        Mock Write-StandardsAlert { $script:StandardAlert = $message }
        Invoke-CIPPStandardDlpCompliancePolicyTemplate -Tenant 'contoso.com' -Settings ([pscustomobject]@{ dlpCompliancePolicyTemplate = @('row-1'); remediate = $true; alert = $true; report = $true })
        @($script:StandardRow.NonCompliantPolicies[0].Differences.Field) | Should -Be @("$Field $script:KeptReason")
        $script:StandardAlert | Should -Be "DLP compliance policy templates not in sync: Finance DLP: drift in Policy/$Field $script:KeptReason"
        $script:Sent.Count | Should -Be 0
    }

    It 'clears a device action added by hand to a rule of a complete device template, read as Purview returns one action, through the baseline' {
        $Live = Get-Content -LiteralPath (Join-Path (Split-Path -Parent (Split-Path -Parent $PSCommandPath)) 'Fixtures/Dlp/device-rule-live.json') -Raw | ConvertFrom-Json -Depth 50
        Set-LiveTenant -Policy $Live.Policy -Rules @($Live.Rule)
        (Invoke-Capture -Body @{ tenantFilter = 'contoso.com'; Name = $Live.Policy.Name; AssociatedRules = @() }).Body.Results | Should -BeLike '*complete copy*'
        $script:StoredRow = [pscustomobject]$script:LastEntity
        Mock Get-CIPPAzDataTableEntity { $script:StoredRow }
        Set-LiveTenant -Policy $Live.Policy -Rules @($Live.RuleWithAction)
        $Prepared = Get-CIPPBaselineDlpCompliancePolicyTemplateState -Item ([pscustomobject]@{ Variables = [pscustomobject]@{ dlpCompliancePolicyTemplate = 'row-1' } }) -TenantFilter 'contoso.com'
        @($Prepared.Current.nonCompliantDlpPolicies[0].Fields) | Should -Be @("Rule 'Device Live DLP-R1'/EndpointDlpRestrictions")
        Invoke-CIPPBaselineDlpCompliancePolicyTemplate -Remediate $true -TenantFilter 'contoso.com' -Current $Prepared.Current
        @($script:Sent.Cmdlet) | Should -Be @('Set-DlpComplianceRule')
        $script:Sent[0].Params.ContainsKey('EndpointDlpRestrictions') | Should -BeTrue
        $null -eq $script:Sent[0].Params['EndpointDlpRestrictions'] | Should -BeTrue
    }

    It 'clears device actions that made Microsoft set the policy category, through the baseline, without reporting the category, and the next run writes nothing' {
        $Live = Get-Content -LiteralPath (Join-Path (Split-Path -Parent (Split-Path -Parent $PSCommandPath)) 'Fixtures/Dlp/device-ai-category-live.json') -Raw | ConvertFrom-Json -Depth 50
        Set-LiveTenant -Policy $Live.Policy -Rules @($Live.Rule)
        (Invoke-Capture -Body @{ tenantFilter = 'contoso.com'; Name = $Live.Policy.Name; AssociatedRules = @() }).Body.Results | Should -BeLike '*complete copy*'
        $script:StoredRow = [pscustomobject]$script:LastEntity
        Mock Get-CIPPAzDataTableEntity { $script:StoredRow }
        $Item = [pscustomobject]@{ Variables = [pscustomobject]@{ dlpCompliancePolicyTemplate = 'row-1' } }
        Set-LiveTenant -Policy $Live.PolicyWithAction -Rules @($Live.RuleWithAction)
        $Prepared = Get-CIPPBaselineDlpCompliancePolicyTemplateState -Item $Item -TenantFilter 'contoso.com'
        @($Prepared.Current.nonCompliantDlpPolicies[0].Fields) | Should -Be @("Rule 'Device AI DLP-R1'/EndpointDlpRestrictions")
        Invoke-CIPPBaselineDlpCompliancePolicyTemplate -Remediate $true -TenantFilter 'contoso.com' -Current $Prepared.Current
        @($script:Sent.Cmdlet) | Should -Be @('Set-DlpComplianceRule')
        $null -eq $script:Sent[0].Params['EndpointDlpRestrictions'] | Should -BeTrue
        Set-LiveTenant -Policy $Live.PolicyAfterRepair -Rules @($Live.Rule)
        @((Get-CIPPBaselineDlpCompliancePolicyTemplateState -Item $Item -TenantFilter 'contoso.com').Current.nonCompliantDlpPolicies).Count | Should -Be 0
        $script:Sent.Count | Should -Be 0
    }

    It 'sends nothing and reports both when an email policy captured complete later gained a device member and a device action' {
        $Live = Get-Content -LiteralPath (Join-Path (Split-Path -Parent (Split-Path -Parent $PSCommandPath)) 'Fixtures/Dlp/device-rule-live.json') -Raw | ConvertFrom-Json -Depth 50
        Set-LiveTenant -Policy (New-LivePolicy) -Rules @(New-LiveRule)
        $null = Invoke-Capture -Body @{ tenantFilter = 'contoso.com'; Name = 'Finance DLP'; AssociatedRules = @() }
        $script:StoredRow = [pscustomobject]$script:LastEntity
        Mock Get-CIPPAzDataTableEntity { $script:StoredRow }
        $Policy = New-LivePolicy @{ EndpointDlpLocation = @('Adele Vance'); ExtendedProperties = '{"DlpBindings":{"Inclusions":[{"DisplayName":"Adele Vance","Name":"adele@contoso.onmicrosoft.com","Type":0,"Workload":8192}],"Exclusions":[]}}' }
        Set-LiveTenant -Policy $Policy -Rules @(New-LiveRule @{ EndpointDlpRestrictions = $Live.RuleWithAction.EndpointDlpRestrictions })
        $Prepared = Get-CIPPBaselineDlpCompliancePolicyTemplateState -Item ([pscustomobject]@{ Variables = [pscustomobject]@{ dlpCompliancePolicyTemplate = 'row-1' } }) -TenantFilter 'contoso.com'
        @($Prepared.Current.nonCompliantDlpPolicies[0].Fields | Sort-Object) | Should -Be @("Policy/EndpointDlpLocation $script:KeptReason", "Rule 'Finance Rule'/EndpointDlpRestrictions")
        { Invoke-CIPPBaselineDlpCompliancePolicyTemplate -Remediate $true -TenantFilter 'contoso.com' -Current $Prepared.Current } | Should -Throw "*cannot fix this policy, so nothing was written*"
        $script:Sent.Count | Should -Be 0
    }

    It 'under a complete device template, clears the device actions and the device notification the template does not have' {
        $Template = (Get-ScopeCapture 'E1-3').Template
        $Template.CompleteSnapshot | Should -BeTrue
        $Device = (Get-Content -LiteralPath (Join-Path (Split-Path -Parent (Split-Path -Parent $PSCommandPath)) 'Fixtures/Dlp/device-actions.json') -Raw | ConvertFrom-Json -Depth 50).Rules[0]
        $Read = Get-ScopeRead 'E1-3'
        $Rule = $Read.Rules[0]
        $Rule | Add-Member -NotePropertyName EndpointDlpRestrictions -NotePropertyValue $Device.EndpointDlpRestrictions -Force
        $Rule | Add-Member -NotePropertyName NotifyEndpointUser -NotePropertyValue $Device.NotifyEndpointUser -Force
        Set-LiveTenant -Policy $Read.Policy -Rules @($Rule)
        $Result = Compare-CIPPDlpCompliancePolicy -TenantFilter 'contoso.com' -Template $Template
        @($Result.Differences | ForEach-Object { "$($_.Scope)/$($_.Field)" } | Sort-Object) | Should -Be @("Rule 'Device Named DLP-R'/EndpointDlpRestrictions", "Rule 'Device Named DLP-R'/NotifyEndpointUser")
        $Result.Remediable | Should -BeTrue
        Set-CIPPDlpCompliancePolicy -TenantFilter 'contoso.com' -Template $Template -APIName 'Test' | Should -Be "Updated DLP compliance policy 'Device Named DLP' in contoso.com. Rules: updated rule 'Device Named DLP-R'."
        @($script:Sent.Cmdlet) | Should -Be @('Set-DlpComplianceRule')
        $Sent = $script:Sent[0].Params
        foreach ($Field in @('EndpointDlpRestrictions', 'NotifyEndpointUser')) {
            $Sent.ContainsKey($Field) | Should -BeTrue -Because $Field
            $null -eq $Sent[$Field] | Should -BeTrue -Because $Field
        }

        $Rule.NotifyEndpointUser = $null
        Set-LiveTenant -Policy $Read.Policy -Rules @($Rule)
        $Result = Compare-CIPPDlpCompliancePolicy -TenantFilter 'contoso.com' -Template $Template
        @($Result.Differences | ForEach-Object { "$($_.Scope)/$($_.Field)" }) | Should -Be @("Rule 'Device Named DLP-R'/EndpointDlpRestrictions")
        $Result.Remediable | Should -BeTrue

        $Rule.EndpointDlpRestrictions = $null
        Set-LiveTenant -Policy $Read.Policy -Rules @($Rule)
        (Compare-CIPPDlpCompliancePolicy -TenantFilter 'contoso.com' -Template $Template).State | Should -Be 'InSync'
        Set-CIPPDlpCompliancePolicy -TenantFilter 'contoso.com' -Template $Template -APIName 'Test' | Should -BeLike '*already has everything the template sets*'
        $script:Sent.Count | Should -Be 0
    }
}
