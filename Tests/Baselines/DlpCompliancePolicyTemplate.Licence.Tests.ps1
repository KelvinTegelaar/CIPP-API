BeforeDiscovery {
    $LocationShapes = @('"All"', '["All"]', '["adele@contoso.com","Finance Team"]', '"%teamsusers%"', '["%teamsusers%"]', '"[\"All\"]"', '[{"Name":"adele@contoso.com"}]', '[{"PrimarySmtpAddress":"finance@contoso.com"}]', '[{"DisplayName":"Adele Vance"}]', '["", "adele@contoso.com"]')
    $EmptyShapes = @('[]', 'null', '""', '"  "', '["", " "]', '[null]', '[{}]', '[{"Name":""}]', '[{"Name":" ","DisplayName":""}]')
}

BeforeAll {
    $script:RepoRoot = Split-Path -Parent (Split-Path -Parent (Split-Path -Parent $PSCommandPath))
    Add-Type -Path (Join-Path $script:RepoRoot 'Shared/CIPPSharp/bin/CIPPSharp.dll') -ErrorAction Stop

    function Write-LogMessage { param($API, $tenant, $message, $Sev, $LogData, $headers) }
    function Set-CippBaselineRunContext { param($RunId) }
    function Get-CippTable { param($tablename) @{} }
    function ConvertTo-CIPPODataFilterValue { param($Value, $Type) "$Value" }
    function Get-CIPPAzDataTableEntity { param($Filter) }
    function Remove-CIPPAzDataTableEntity { param($Entity, [switch]$Force) }
    function Add-CIPPBaselineHistoryEvent { param($TenantFilter, $Standard, $Mode, $TriggeredBy, $Outcome, $Detail, $RunId, $Remediated) }
    function Set-CIPPBaselineResult { param($Result, $Prior, $RunId, $Detail) }
    function Send-CIPPBaselineAlert { param($Result) }
    function New-CIPPDbRequest { param($TenantFilter, $Type, $Fields) }
    function Get-CIPPTextReplacement { param($TenantFilter, $Text, [switch]$EscapeForJson) $Text }
    function Get-CIPPTenantCapabilities { param($TenantFilter) }
    function Get-CIPPBaselineDefinition { param($Name) }
    function Wait-CIPPBaselineCacheReady { param($TenantFilter, $Definition, $RunId) $false }
    function Get-CippException { param($Exception) }
    function Compare-CIPPDlpCompliancePolicy { param($TenantFilter, $Template) }
    function Invoke-CIPPBaselineDlpCompliancePolicyTemplate { param($Remediate, $TenantFilter, $Current) }

    . (Join-Path $script:RepoRoot 'Modules/CIPPCore/Public/Get-CIPPIntuneCompareExclusions.ps1')
    . (Join-Path $script:RepoRoot 'Modules/CIPPCore/Public/Compare-CIPPIntuneObject.ps1')
    . (Join-Path $script:RepoRoot 'Modules/CIPPCore/Public/ConvertFrom-CIPPDlpTemplateEntity.ps1')
    . (Join-Path $script:RepoRoot 'Modules/CIPPCore/Public/Format-CIPPCompliancePolicyParams.ps1')
    . (Join-Path $script:RepoRoot 'Modules/CIPPCore/Public/Get-CIPPDlpTemplateRequirement.ps1')
    . (Join-Path $script:RepoRoot 'Modules/CIPPBaselines/Public/Helpers/Get-CIPPBaselineCommand.ps1')
    . (Join-Path $script:RepoRoot 'Modules/CIPPBaselines/Public/Helpers/Expand-CIPPBaselineToken.ps1')
    . (Join-Path $script:RepoRoot 'Modules/CIPPBaselines/Public/Helpers/Invoke-CIPPBaselineStandard.ps1')
    . (Join-Path $script:RepoRoot 'Modules/CIPPBaselines/Public/PrepareHooks/Get-CIPPBaselineDlpCompliancePolicyTemplateState.ps1')

    $script:Definition = Get-Content (Join-Path $script:RepoRoot 'Config/BaselineStandards/Templates/DlpCompliancePolicyTemplate.json') -Raw | ConvertFrom-Json
    $script:Tenant = 'contoso.onmicrosoft.com'
    $script:Templates = @{
        Teams  = '{"Name":"Teams DLP","TeamsLocation":"All","RuleParams":[{"Name":"Teams Rule"}]}'
        Device = '{"Name":"Device DLP","EndpointDlpLocation":["All"],"RuleParams":[{"Name":"Device Rule"}]}'
        Both   = '{"Name":"Teams and device DLP","TeamsLocation":["All"],"EndpointDlpLocation":"All","RuleParams":[{"Name":"Rule"}]}'
        Email  = '{"Name":"Email DLP","ExchangeLocation":"All","TeamsLocation":[],"EndpointDlpLocation":[],"RuleParams":[{"Name":"Email Rule"}]}'
    }
    function New-DlpItem {
        @{ TenantFilter = $script:Tenant; Standard = 'DlpCompliancePolicyTemplate#row-1'; BaseName = 'DlpCompliancePolicyTemplate'; Variables = [PSCustomObject]@{ dlpCompliancePolicyTemplate = [PSCustomObject]@{ value = 'row-1'; label = 'DLP' } }; Tiers = @(); AlertEnabled = $false; RemediateEnabled = $true }
    }
    function Get-Requirement {
        param($Json)
        $Required = Get-CIPPDlpTemplateRequirement -Template ($Json | ConvertFrom-Json)
        @(foreach ($Group in $Required) { @($Group) -join '|' }) -join ','
    }
}

Describe 'Get-CIPPDlpTemplateRequirement' {
    It 'needs <Plan> for every shape of <Field> the deploy sends: <Value>' -ForEach @(
        foreach ($Pair in @(@{ Field = 'TeamsLocation'; Plan = 'COMMUNICATIONS_DLP' }, @{ Field = 'EndpointDlpLocation'; Plan = 'MICROSOFTENDPOINTDLP' })) {
            foreach ($Value in $LocationShapes) {
                @{ Field = $Pair.Field; Plan = $Pair.Plan; Value = $Value }
            }
        }
    ) {
        Get-Requirement "{`"Name`":`"P`",`"$Field`":$Value}" | Should -Be $Plan
    }

    It 'needs nothing when <Field> is <Value>' -ForEach @(
        foreach ($Field in @('TeamsLocation', 'EndpointDlpLocation')) {
            foreach ($Value in $EmptyShapes) { @{ Field = $Field; Value = $Value } }
        }
    ) {
        Get-Requirement "{`"Name`":`"P`",`"ExchangeLocation`":`"All`",`"$Field`":$Value}" | Should -BeNullOrEmpty
    }

    It 'needs nothing for an email, file or Copilot template, or for exceptions alone' {
        Get-Requirement '{"Name":"P","ExchangeLocation":"All","SharePointLocation":"All","OneDriveLocation":"All"}' | Should -BeNullOrEmpty
        Get-Requirement '{"Name":"P","Locations":"[{\"Workload\":\"Applications\",\"Location\":\"470f2276-e011-4e9d-a6ec-20768be3a4b0\"}]","EnforcementPlanes":["CopilotExperiences"]}' | Should -BeNullOrEmpty
        Get-Requirement '{"Name":"P","ExchangeLocation":"All","TeamsLocationException":["adele@contoso.com"],"EndpointDlpLocationException":["adele@contoso.com"]}' | Should -BeNullOrEmpty
    }

    It 'needs nothing for the stored plain email policy fixture' {
        $Fixture = Get-Content (Join-Path $script:RepoRoot 'Tests/Fixtures/Dlp/plain-exchange-policy.json') -Raw | ConvertFrom-Json
        (Get-CIPPDlpTemplateRequirement -Template $Fixture.Policy).Count | Should -Be 0
    }

    It 'counts a location exactly when the deploy would send it: <Field> <Value>' -ForEach @(
        foreach ($Field in @('TeamsLocation', 'EndpointDlpLocation')) {
            foreach ($Value in @($LocationShapes; $EmptyShapes)) { @{ Field = $Field; Value = $Value } }
        }
    ) {
        $Template = "{`"Name`":`"P`",`"$Field`":$Value}" | ConvertFrom-Json
        $Sent = (Format-CIPPCompliancePolicyParams -Source $Template -AllowedFields 'Name', $Field -LocationFields $Field).ContainsKey($Field)
        (Get-CIPPDlpTemplateRequirement -Template $Template).Count -gt 0 | Should -Be $Sent
    }

    It 'needs both plans, each as its own group, when the template has both locations' {
        Get-Requirement $script:Templates.Both | Should -Be 'COMMUNICATIONS_DLP,MICROSOFTENDPOINTDLP'
    }

    It 'returns one group as a nested list, not a flat list of names' {
        $Required = Get-CIPPDlpTemplateRequirement -Template ($script:Templates.Teams | ConvertFrom-Json)
        $Required.Count | Should -Be 1
        , $Required[0] | Should -BeOfType [System.Array]
    }

    It 'gives the same answer for a variable before and after it is filled in' {
        Get-Requirement '{"Name":"P","TeamsLocation":"%teamsusers%"}' | Should -Be 'COMMUNICATIONS_DLP'
        Get-Requirement '{"Name":"P","TeamsLocation":["adele@contoso.com","alex@contoso.com"]}' | Should -Be 'COMMUNICATIONS_DLP'
    }

    It 'returns only service plan names that M365Licenses.json knows' {
        $Licences = Join-Path $script:RepoRoot '../frontend/src/data/M365Licenses.json'
        foreach ($Name in (Get-Requirement $script:Templates.Both).Split(',')) {
            Select-String -LiteralPath $Licences -SimpleMatch "`"Service_Plan_Name`": `"$Name`"" -Quiet | Should -BeTrue -Because $Name
        }
    }
}

Describe 'Get-CIPPBaselineDlpCompliancePolicyTemplateState: the licence a template needs' {
    BeforeEach {
        Mock Compare-CIPPDlpCompliancePolicy { [PSCustomObject]@{ Name = 'P'; State = 'InSync'; Differences = @() } }
    }

    It 'returns the plans beside the comparison for a <Kind> template' -ForEach @(
        @{ Kind = 'Teams'; Expected = @('COMMUNICATIONS_DLP') }
        @{ Kind = 'Device'; Expected = @('MICROSOFTENDPOINTDLP') }
        @{ Kind = 'Both'; Expected = @('COMMUNICATIONS_DLP', 'MICROSOFTENDPOINTDLP') }
    ) {
        $Json = $script:Templates[$Kind]
        Mock Get-CIPPAzDataTableEntity { [PSCustomObject]@{ JSON = $Json } }
        $Prepared = Get-CIPPBaselineDlpCompliancePolicyTemplateState -Item (New-DlpItem) -TenantFilter $script:Tenant
        @(foreach ($Group in $Prepared.RequiredCapabilities) { @($Group) -join '|' }) | Should -Be $Expected
        $Prepared.Current.nonCompliantDlpPolicies | Should -BeNullOrEmpty
        Should -Invoke Compare-CIPPDlpCompliancePolicy -Times 1 -Exactly
    }

    It 'returns no plans for an email template' {
        Mock Get-CIPPAzDataTableEntity { [PSCustomObject]@{ JSON = $script:Templates.Email } }
        (Get-CIPPBaselineDlpCompliancePolicyTemplateState -Item (New-DlpItem) -TenantFilter $script:Tenant).RequiredCapabilities | Should -BeNullOrEmpty
    }

    It 'still returns the plans when the comparison fails or finds nothing' {
        Mock Get-CIPPAzDataTableEntity { [PSCustomObject]@{ JSON = $script:Templates.Teams } }
        Mock Compare-CIPPDlpCompliancePolicy { throw 'Could not list DLP policies' }
        $Failed = Get-CIPPBaselineDlpCompliancePolicyTemplateState -Item (New-DlpItem) -TenantFilter $script:Tenant
        $Failed.NoDataReason | Should -BeLike '*Could not list DLP policies*'
        @($Failed.RequiredCapabilities[0]) | Should -Be @('COMMUNICATIONS_DLP')

        Mock Compare-CIPPDlpCompliancePolicy {}
        @((Get-CIPPBaselineDlpCompliancePolicyTemplateState -Item (New-DlpItem) -TenantFilter $script:Tenant).RequiredCapabilities[0]) | Should -Be @('COMMUNICATIONS_DLP')
    }
}

Describe 'Engine: a DLP template on a tenant without the plan it needs' {
    BeforeEach {
        Mock Get-CIPPBaselineDefinition { $script:Definition }
        Mock Set-CIPPBaselineResult {}
        Mock Add-CIPPBaselineHistoryEvent {}
        Mock Send-CIPPBaselineAlert {}
        Mock Write-LogMessage {}
        Mock Invoke-CIPPBaselineDlpCompliancePolicyTemplate {}
        $script:TemplateJson = $script:Templates.Teams
        $script:PriorRows = @()
        Mock Get-CIPPAzDataTableEntity { [PSCustomObject]@{ JSON = $script:TemplateJson } } -ParameterFilter { $Filter -like "PartitionKey eq 'DlpCompliancePolicyTemplate'*" }
        Mock Get-CIPPAzDataTableEntity { $script:PriorRows } -ParameterFilter { $Filter -like '*StandardName eq*' }
        Mock Compare-CIPPDlpCompliancePolicy { [PSCustomObject]@{ Name = 'Teams DLP'; State = 'Missing'; Differences = @([PSCustomObject]@{ Scope = 'Policy'; Field = '(entire policy)' }); Remediable = $true } }
        $script:BusinessPremium = [PSCustomObject]@{ BPOS_S_DlpAddOn = $true; EXCHANGE_S_STANDARD = $true; RMS_S_PREMIUM = $true }
        $script:WithPurviewSuite = [PSCustomObject]@{ BPOS_S_DlpAddOn = $true; EXCHANGE_S_STANDARD = $true; COMMUNICATIONS_DLP = $true; MICROSOFTENDPOINTDLP = $true }
    }

    It 'reads Skipped - No License and deploys nothing for a <Kind> template' -ForEach @(
        @{ Kind = 'Teams' }
        @{ Kind = 'Device' }
        @{ Kind = 'Both' }
    ) {
        $script:TemplateJson = $script:Templates[$Kind]
        Mock Get-CIPPTenantCapabilities { $script:BusinessPremium }

        $Result = Invoke-CIPPBaselineStandard -Item (New-DlpItem) -Mode 'run' -Force

        $Result.Status | Should -Be 'Skipped - No License'
        $Result.LicenseAvailable | Should -BeFalse
        Should -Invoke Invoke-CIPPBaselineDlpCompliancePolicyTemplate -Times 0 -Exactly
        Should -Invoke Set-CIPPBaselineResult -Times 1 -Exactly -ParameterFilter { $Result.Status -eq 'Skipped - No License' }
    }

    It 'needs both plans for a template with both locations' {
        $script:TemplateJson = $script:Templates.Both
        Mock Get-CIPPTenantCapabilities { [PSCustomObject]@{ COMMUNICATIONS_DLP = $true } }
        (Invoke-CIPPBaselineStandard -Item (New-DlpItem) -Mode 'compare').Status | Should -Be 'Skipped - No License'
    }

    It 'grades and deploys a <Kind> template as before on a tenant with the plan' -ForEach @(
        @{ Kind = 'Teams' }
        @{ Kind = 'Device' }
        @{ Kind = 'Both' }
    ) {
        $script:TemplateJson = $script:Templates[$Kind]
        Mock Get-CIPPTenantCapabilities { $script:WithPurviewSuite }

        $Result = Invoke-CIPPBaselineStandard -Item (New-DlpItem) -Mode 'run' -Force

        $Result.Status | Should -Not -Be 'Skipped - No License'
        Should -Invoke Invoke-CIPPBaselineDlpCompliancePolicyTemplate -Times 1 -Exactly
    }

    It 'grades and deploys an email template on Business Premium without reading the licence' {
        $script:TemplateJson = $script:Templates.Email
        Mock Get-CIPPTenantCapabilities { $script:BusinessPremium }

        $Result = Invoke-CIPPBaselineStandard -Item (New-DlpItem) -Mode 'run' -Force

        $Result.Status | Should -Not -Be 'Skipped - No License'
        Should -Invoke Invoke-CIPPBaselineDlpCompliancePolicyTemplate -Times 1 -Exactly
        Should -Invoke Get-CIPPTenantCapabilities -Times 0 -Exactly
    }

    It 'reads Skipped - No License, not Error, when the comparison also fails' {
        Mock Compare-CIPPDlpCompliancePolicy { throw 'Could not list DLP policies' }
        Mock Get-CIPPTenantCapabilities { $script:BusinessPremium }
        (Invoke-CIPPBaselineStandard -Item (New-DlpItem) -Mode 'compare').Status | Should -Be 'Skipped - No License'
    }

    It 'turns a row saved before the upgrade into Skipped - No License without writing to the tenant (<Status>)' -ForEach @(
        @{ Status = 'Compliant'; State = 'InSync' }
        @{ Status = 'Drift'; State = 'Drift' }
    ) {
        $script:PriorRows = @([PSCustomObject]@{ PartitionKey = $script:Tenant; RowKey = 'DlpCompliancePolicyTemplate~row-1'; StandardName = 'DlpCompliancePolicyTemplate#row-1'; Status = $Status; LastRun = 1765000000; CurrentValue = '{"nonCompliantDlpPolicies":[]}' })
        $CompareState = $State
        Mock Compare-CIPPDlpCompliancePolicy { [PSCustomObject]@{ Name = 'Teams DLP'; State = $CompareState; Differences = @(if ($CompareState -ne 'InSync') { [PSCustomObject]@{ Scope = 'Policy'; Field = 'Mode' } }); Remediable = $CompareState -ne 'InSync' } }
        Mock Get-CIPPTenantCapabilities { $script:BusinessPremium }

        $Result = Invoke-CIPPBaselineStandard -Item (New-DlpItem) -Mode 'run'

        $Result.Status | Should -Be 'Skipped - No License'
        Should -Invoke Invoke-CIPPBaselineDlpCompliancePolicyTemplate -Times 0 -Exactly
    }

    It 'raises no drift alert for a tenant without the plan, where one with the plan gets one (<Case>)' -ForEach @(
        @{ Case = 'without the plan'; Licensed = $false; Alerts = 0; Status = 'Skipped - No License' }
        @{ Case = 'with the plan'; Licensed = $true; Alerts = 1; Status = 'Drift' }
    ) {
        $script:PriorRows = @([PSCustomObject]@{ PartitionKey = $script:Tenant; RowKey = 'DlpCompliancePolicyTemplate~row-1'; StandardName = 'DlpCompliancePolicyTemplate#row-1'; Status = 'Compliant'; LastRun = 1765000000; CurrentValue = '{"nonCompliantDlpPolicies":[]}' })
        Mock Compare-CIPPDlpCompliancePolicy { [PSCustomObject]@{ Name = 'Teams DLP'; State = 'Drift'; Differences = @([PSCustomObject]@{ Scope = 'Policy'; Field = 'Mode' }); Remediable = $true } }
        $script:TenantPlans = if ($Licensed) { $script:WithPurviewSuite } else { $script:BusinessPremium }
        Mock Get-CIPPTenantCapabilities { $script:TenantPlans }
        $Item = New-DlpItem
        $Item.AlertEnabled = $true
        $Item.RemediateEnabled = $false

        $Result = Invoke-CIPPBaselineStandard -Item $Item -Mode 'run'

        $Result.Status | Should -Be $Status
        Should -Invoke Send-CIPPBaselineAlert -Times $Alerts -Exactly
        Should -Invoke Invoke-CIPPBaselineDlpCompliancePolicyTemplate -Times 0 -Exactly
    }

    It 'still lets a technician deploy the template once with Remediate now' {
        Mock Get-CIPPTenantCapabilities { $script:BusinessPremium }

        Invoke-CIPPBaselineStandard -Item (New-DlpItem) -Mode 'oneoff' | Out-Null

        Should -Invoke Invoke-CIPPBaselineDlpCompliancePolicyTemplate -Times 1 -Exactly -ParameterFilter { @(@($Current.remediableTemplates).Where({ $_ })).Count -eq 1 }
    }
}

Describe 'A Teams location given as a variable: the licence check reads the stored template' {
    BeforeAll {
        function New-ExoRequest { [CmdletBinding()] param($tenantid, $cmdlet, $cmdParams, [switch]$Compliance, [switch]$SkipTextReplacement) }
        foreach ($Name in 'Get-CIPPDlpComplianceFieldList', 'ConvertTo-CIPPDlpPolicyParams', 'ConvertTo-CIPPDlpRuleParams', 'Resolve-CIPPDlpTemplate', 'Compare-CIPPDlpCompliancePolicy') {
            . (Join-Path $script:RepoRoot "Modules/CIPPCore/Public/$Name.ps1")
        }
        $script:VariableTemplate = '{"Name":"Teams DLP","TeamsLocation":"%teamsusers%","RuleParams":[{"Name":"Teams Rule"}]}'
    }
    BeforeEach {
        Mock Get-CIPPBaselineDefinition { $script:Definition }
        Mock Set-CIPPBaselineResult {}
        Mock Add-CIPPBaselineHistoryEvent {}
        Mock Send-CIPPBaselineAlert {}
        Mock Write-LogMessage {}
        Mock Invoke-CIPPBaselineDlpCompliancePolicyTemplate {}
        Mock New-ExoRequest {}
        Mock Get-CIPPAzDataTableEntity { [PSCustomObject]@{ JSON = $script:VariableTemplate } } -ParameterFilter { $Filter -like "PartitionKey eq 'DlpCompliancePolicyTemplate'*" }
        Mock Get-CIPPAzDataTableEntity { @() } -ParameterFilter { $Filter -like '*StandardName eq*' }
    }

    It 'gives the same plans for the stored template and the template filled in for the tenant' {
        Mock Get-CIPPTextReplacement { $Text.Replace('"%teamsusers%"', '["adele@contoso.com","alex@contoso.com"]') }
        $Stored = $script:VariableTemplate | ConvertFrom-Json
        $Resolved = Resolve-CIPPDlpTemplate -Template $Stored -TenantFilter $script:Tenant
        @($Resolved.TeamsLocation) | Should -Be @('adele@contoso.com', 'alex@contoso.com')
        @(Get-CIPPDlpTemplateRequirement -Template $Resolved)[0] | Should -Be 'COMMUNICATIONS_DLP'
        @(Get-CIPPDlpTemplateRequirement -Template $Stored)[0] | Should -Be 'COMMUNICATIONS_DLP'
    }

    It 'has no filled-in template to read when the variable is empty: the deploy and the check refuse it' {
        Mock Get-CIPPTextReplacement { $Text.Replace('"%teamsusers%"', '[]') }
        { Resolve-CIPPDlpTemplate -Template ($script:VariableTemplate | ConvertFrom-Json) -TenantFilter $script:Tenant } | Should -Throw "*'TeamsLocation'*says nothing*"
    }

    It 'an empty variable reads <Status> on a tenant <Case>, and nothing is deployed' -ForEach @(
        @{ Case = 'without the plan'; Licensed = $false; Status = 'Skipped - No License' }
        @{ Case = 'with the plan'; Licensed = $true; Status = 'Error' }
    ) {
        Mock Get-CIPPTextReplacement { $Text.Replace('"%teamsusers%"', '[]') }
        $script:TenantPlans = if ($Licensed) { [PSCustomObject]@{ COMMUNICATIONS_DLP = $true } } else { [PSCustomObject]@{ BPOS_S_DlpAddOn = $true } }
        Mock Get-CIPPTenantCapabilities { $script:TenantPlans }

        $Result = Invoke-CIPPBaselineStandard -Item (New-DlpItem) -Mode 'run' -Force

        $Result.Status | Should -Be $Status
        Should -Invoke Invoke-CIPPBaselineDlpCompliancePolicyTemplate -Times 0 -Exactly
        Should -Invoke New-ExoRequest -Times 0 -Exactly
        if ($Licensed) { Should -Invoke Set-CIPPBaselineResult -Times 1 -Exactly -ParameterFilter { $Detail -like "*'TeamsLocation'*says nothing*" } }
    }
}
