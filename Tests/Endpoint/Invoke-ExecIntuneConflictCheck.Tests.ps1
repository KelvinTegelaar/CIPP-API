BeforeAll {
    $RepoRoot = Split-Path -Parent (Split-Path -Parent (Split-Path -Parent $PSCommandPath))
    Add-Type -Path (Join-Path $RepoRoot 'Shared/CIPPSharp/bin/CIPPSharp.dll')

    class HttpResponseContext {
        [int]$StatusCode
        [object]$Body
    }

    function Get-CIPPIntuneDefinitionIndex {}
    function Get-CippTable { param($tablename) @{ TableName = $tablename } }
    function Get-CIPPAzDataTableEntity { param($TableName, $Filter, $Property) }
    function Sync-CIPPReusablePolicySettings { param($TemplateInfo, $Tenant, [switch]$ReadOnly) }
    function Get-CIPPTextReplacement { param($Text, $TenantFilter, [switch]$EscapeForJson) }
    function Select-CIPPIntuneAvailableSetting { param($Policy, $TenantFilter) }
    function New-GraphBulkRequest { param($Requests, $tenantid) }
    function Get-NormalizedError { param($Message) $Message }
    function Write-LogMessage { param($API, $tenant, $headers, $message, $sev, $LogData) }
    function Get-CippException { param($Exception) $Exception }

    foreach ($Name in 'ConvertTo-CIPPIntunePolicyListItem', 'ConvertTo-CIPPIntunePolicySetting', 'ConvertTo-CIPPODataFilterValue', 'Get-CippErrorStatusCode', 'Get-CIPPIntuneTemplateType', 'Get-CIPPIntunePolicyName', 'Get-CIPPIntuneTemplateForTenant', 'Repair-CIPPIntuneTemplateNesting', 'Merge-CIPPIntuneTemplateIdentity', 'Tools/Find-CIPPFuzzyPolicyMatch') {
        . (Join-Path $RepoRoot "Modules/CIPPCore/Public/$Name.ps1")
    }
    $EndpointPath = Join-Path $RepoRoot 'Modules/CIPPHTTP/Public/Entrypoints/HTTP Functions/Endpoint/MEM/Invoke-ExecIntuneConflictCheck.ps1'
    . ([ScriptBlock]::Create("using namespace System.Net`n" + (Get-Content -LiteralPath $EndpointPath -Raw)))

    $script:Tenant = 'contoso.onmicrosoft.com'
    $script:RealtimeId = 'device_vendor_msft_defender_allowrealtimemonitoring'
    $script:ExclusionId = 'device_vendor_msft_defender_excludedpaths'
    $script:RuleId = 'vendor_msft_firewall_mdmstore_firewallrules_{firewallrulename}'
    $script:RuleNameId = 'vendor_msft_firewall_mdmstore_firewallrules_{firewallrulename}_name'
    $script:RulePortId = 'vendor_msft_firewall_mdmstore_firewallrules_{firewallrulename}_localportranges'
    $script:SingleGroupId = 'device_vendor_msft_policy_config_defender_attacksurfacereductionrules'
    $script:GroupId = '99999999-9999-4999-8999-999999999999'

    function New-Choice([string]$Option) {
        @{
            settingInstance = @{
                '@odata.type'       = '#microsoft.graph.deviceManagementConfigurationChoiceSettingInstance'
                settingDefinitionId = $script:RealtimeId
                choiceSettingValue  = @{ value = "$($script:RealtimeId)_$Option"; children = @() }
            }
        }
    }

    function New-PathList([string[]]$Paths) {
        @{
            settingInstance = @{
                '@odata.type'                = '#microsoft.graph.deviceManagementConfigurationSimpleSettingCollectionInstance'
                settingDefinitionId          = $script:ExclusionId
                simpleSettingCollectionValue = @(foreach ($Path in $Paths) { @{ value = $Path } })
            }
        }
    }

    function New-Simple([string]$Id, $Value) {
        @{
            '@odata.type'       = '#microsoft.graph.deviceManagementConfigurationSimpleSettingInstance'
            settingDefinitionId = $Id
            simpleSettingValue  = @{ value = $Value }
        }
    }

    # Rules are 'Name' or 'Name:Port'
    function New-RuleList([string[]]$Rules, [string]$GroupId = $script:RuleId) {
        @{
            settingInstance = @{
                '@odata.type'               = '#microsoft.graph.deviceManagementConfigurationGroupSettingCollectionInstance'
                settingDefinitionId         = $GroupId
                groupSettingCollectionValue = @(foreach ($Rule in $Rules) {
                        $Name, $Port = $Rule -split ':'
                        @{
                            children = @(
                                New-Simple $script:RuleNameId $Name
                                if ($Port) { New-Simple $script:RulePortId $Port }
                            )
                        }
                    })
            }
        }
    }

    function Add-Template([string]$Id, [string]$Name, $Settings, [string]$Type = 'Catalog', [string]$PayloadName = $Name) {
        $Raw = @{ name = $PayloadName; platforms = 'windows10'; technologies = 'mdm'; settings = @($Settings) } | ConvertTo-Json -Depth 20 -Compress
        $script:Templates[$Id] = [PSCustomObject]@{
            PartitionKey = 'IntuneTemplate'
            RowKey       = $Id
            JSON         = @{ Displayname = $Name; Description = ''; RAWJson = $Raw; Type = $Type } | ConvertTo-Json -Depth 5 -Compress
        }
    }

    function Add-Policy([string]$Id, [string]$Name, $Settings, $Assignments = @(), [string]$Modified = '2026-01-01T00:00:00Z') {
        $script:Policies.Add((@{
                    'assignments@odata.context' = "https://graph.microsoft.com/beta/`$metadata#deviceManagement/configurationPolicies('$Id')/assignments"
                    id                          = $Id
                    name                        = $Name
                    lastModifiedDateTime        = $Modified
                    platforms                   = 'windows10'
                    settings                    = @($Settings)
                    assignments                 = @($Assignments)
                } | ConvertTo-Json -Depth 20 | ConvertFrom-Json))
    }

    function Invoke-Check([object[]]$Templates, [string]$TenantFilter = $script:Tenant) {
        $Body = [PSCustomObject]@{ tenantFilter = $TenantFilter; templates = $Templates }
        Invoke-ExecIntuneConflictCheck -Request ([PSCustomObject]@{ Body = $Body; Headers = @{} }) -TriggerMetadata $null
    }
}

Describe 'Invoke-ExecIntuneConflictCheck' {
    BeforeEach {
        $script:Templates = @{}
        $script:Policies = [System.Collections.Generic.List[object]]::new()

        $Options = [System.Collections.Generic.Dictionary[string, string]]::new([System.StringComparer]::OrdinalIgnoreCase)
        $Options["$($script:RealtimeId)_0"] = 'Not allowed'
        $Options["$($script:RealtimeId)_1"] = 'Allowed'
        $Options["$($script:RealtimeId)_2"] = 'Allowed'
        $script:Index = [System.Collections.Generic.Dictionary[string, object]]::new([System.StringComparer]::OrdinalIgnoreCase)
        $script:Index[$script:RealtimeId] = @{ displayName = 'Allow Realtime Monitoring'; options = $Options; categoryName = 'Defender' }
        $script:Index[$script:RuleId] = @{ displayName = 'Firewall rules'; maximumCount = 150 }
        $script:Index[$script:SingleGroupId] = @{ displayName = 'Attack Surface Reduction Rules'; maximumCount = 1 }

        Mock Write-LogMessage {}
        Mock Get-CIPPIntuneDefinitionIndex { $script:Index }
        Mock Sync-CIPPReusablePolicySettings {}
        Mock Select-CIPPIntuneAvailableSetting { $Policy }
        Mock Get-CIPPTextReplacement { $Text.Replace('%tenantid%', 'tenant-guid') }
        Mock Get-CIPPAzDataTableEntity {
            if ($Filter -notmatch "^PartitionKey eq 'IntuneTemplate' and \(RowKey eq '(.+)' or GUID eq '.+'\)$") { throw "Unexpected filter $Filter" }
            $script:Templates[$Matches[1]]
        }
        Mock New-GraphBulkRequest {
            [PSCustomObject]@{ id = 'Groups'; status = 200; body = [PSCustomObject]@{ value = @([PSCustomObject]@{ id = $script:GroupId; displayName = 'Pilot devices' }) } }
            [PSCustomObject]@{ id = 'Policies'; status = 200; body = [PSCustomObject]@{ value = @($script:Policies) } }
        }
    }

    It 'rejects <Name> before reading anything' -ForEach @(
        @{ Name = 'AllTenants'; TenantFilter = 'AllTenants'; Templates = @('t1'); Message = '*single tenant*' }
        @{ Name = 'a missing tenant'; TenantFilter = ''; Templates = @('t1'); Message = '*single tenant*' }
        @{ Name = 'no templates'; TenantFilter = 'contoso.onmicrosoft.com'; Templates = @(); Message = '*at least one template*' }
    ) {
        $Response = Invoke-Check $Templates $TenantFilter

        $Response.StatusCode | Should -Be 400
        $Response.Body.Results | Should -BeLike $Message
        Should -Invoke New-GraphBulkRequest -Times 0 -Exactly
        Should -Invoke Get-CIPPAzDataTableEntity -Times 0 -Exactly
    }

    It 'returns 404 for an unknown template' {
        (Invoke-Check @('missing')).StatusCode | Should -Be 404
    }

    It 'returns 400 for a template that is not a settings catalog template' {
        Add-Template 't1' 'Compliance' @() 'deviceCompliancePolicies'

        $Response = Invoke-Check @('t1')

        $Response.StatusCode | Should -Be 400
        $Response.Body.Results | Should -BeLike '*not a settings catalog template*'
    }

    It 'returns 500 when the tenant policies cannot be read' {
        Add-Template 't1' 'Defender' (New-Choice '1')
        Mock New-GraphBulkRequest { [PSCustomObject]@{ id = 'Policies'; status = 403; body = [PSCustomObject]@{ error = [PSCustomObject]@{ message = 'Forbidden' } } } }

        $Response = Invoke-Check @('t1')

        $Response.StatusCode | Should -Be 500
        $Response.Body.Results | Should -BeLike '*Forbidden*'
    }

    It 'reports a different single value as a conflict, with the other policy assignments' {
        Add-Template 't1' 'Defender baseline' (New-Choice '1')
        Add-Policy 'p1' 'Legacy Defender' (New-Choice '0') @(
            @{ target = @{ '@odata.type' = '#microsoft.graph.groupAssignmentTarget'; groupId = $script:GroupId } }
            @{ target = @{ '@odata.type' = '#microsoft.graph.exclusionallUsersAssignmentTarget' } }
        )
        Add-Policy 'p2' 'Unrelated' (New-PathList 'C:\Temp')

        $Response = Invoke-Check @([PSCustomObject]@{ label = 'Defender baseline'; value = 't1' })

        $Response.StatusCode | Should -Be 200
        $Response.Body.Metadata.PoliciesChecked | Should -Be 2
        $Response.Body.Results | Should -HaveCount 1
        $Row = $Response.Body.Results[0]
        $Row.Status | Should -Be 'Conflict'
        $Row.SettingName | Should -Be 'Allow Realtime Monitoring'
        $Row.Category | Should -Be 'Defender'
        $Row.Template | Should -Be 'Defender baseline'
        $Row.TemplateValue | Should -Be 'Allowed'
        $Row.OtherPolicy | Should -Be 'Legacy Defender'
        $Row.OtherPolicyType | Should -Be 'Tenant policy'
        $Row.OtherValue | Should -Be 'Not allowed'
        $Row.OtherAssignment | Should -Be 'Pilot devices'
        $Row.OtherExclude | Should -Be 'All Users'
        $Row.WillBeOverwritten | Should -BeFalse
    }

    It 'reports the same value as a duplicate and flags the policy the template would overwrite' {
        Add-Template 't1' 'Defender baseline' (New-Choice '1')
        Add-Policy 'p1' 'Defender baseline' (New-Choice '1')
        Add-Policy 'p2' 'Other' (New-Choice '1')

        $Response = Invoke-Check @('t1')
        $Rows = $Response.Body.Results

        $Rows.Status | Should -Be @('Duplicate', 'Duplicate')
        ($Rows | Where-Object OtherPolicy -EQ 'Defender baseline').WillBeOverwritten | Should -BeTrue
        $Response.Body.Metadata.OverwriteTargets.Policy | Should -Be 'Defender baseline'
        ($Rows | Where-Object OtherPolicy -EQ 'Other').WillBeOverwritten | Should -BeFalse
    }

    It 'marks a different list for review and an equal list in another order as a duplicate' {
        Add-Template 't1' 'Exclusions' (New-PathList 'C:\A', 'C:\B')
        Add-Policy 'p1' 'Same paths' (New-PathList 'C:\B', 'C:\A')
        Add-Policy 'p2' 'Other paths' (New-PathList 'C:\A', 'C:\C')

        $Rows = (Invoke-Check @('t1')).Body.Results

        ($Rows | Where-Object OtherPolicy -EQ 'Same paths').Status | Should -Be 'Duplicate'
        ($Rows | Where-Object OtherPolicy -EQ 'Other paths').Status | Should -Be 'Review'
    }

    It 'treats a setting repeated inside one policy as a list and never reports the group itself' {
        Add-Template 't1' 'Firewall' (New-RuleList 'Allow RDP')
        Add-Policy 'p1' 'Firewall rules' (New-RuleList 'Allow SSH', 'Allow WinRM')

        $Rows = (Invoke-Check @('t1')).Body.Results

        $Rows | Should -HaveCount 1
        $Rows[0].SettingId | Should -Be $script:RuleNameId
        $Rows[0].Status | Should -Be 'Review'
        $Rows[0].OtherValue | Should -Be 'Allow SSH, Allow WinRM'
    }

    It 'marks secrets for review even when the masked text matches' {
        $Secret = @{
            settingInstance = @{
                '@odata.type'       = '#microsoft.graph.deviceManagementConfigurationSimpleSettingInstance'
                settingDefinitionId = 'wifi_presharedkey'
                simpleSettingValue  = @{ '@odata.type' = '#microsoft.graph.deviceManagementConfigurationSecretSettingValue'; value = 'x' }
            }
        }
        Add-Template 't1' 'Wifi' $Secret
        Add-Policy 'p1' 'Wifi old' $Secret

        (Invoke-Check @('t1')).Body.Results[0].Status | Should -Be 'Review'
    }

    It 'checks the selected templates against each other once, conflicts first' {
        Add-Template 't1' 'Baseline A' (New-Choice '1')
        Add-Template 't2' 'Baseline B' (New-Choice '0')
        Add-Policy 'p1' 'Existing' (New-Choice '1')

        $Response = Invoke-Check @('t1', 't2', 't1')
        $Rows = $Response.Body.Results

        $Response.Body.Metadata.TemplatesChecked | Should -Be 2
        $Rows | Should -HaveCount 3
        $Rows.Status | Should -Be @('Conflict', 'Conflict', 'Duplicate')
        $Between = @($Rows | Where-Object OtherPolicyType -EQ 'Selected template')
        $Between | Should -HaveCount 1
        $Between[0].Template | Should -Be 'Baseline A'
        $Between[0].OtherPolicy | Should -Be 'Baseline B'
        $Between[0].WillBeOverwritten | Should -BeFalse
    }

    It 'compares raw values, not the labels shown' {
        Add-Template 't1' 'Labels' @((New-Choice '1'), (New-PathList 'a, b'))
        Add-Policy 'p1' 'Other' @((New-Choice '2'), (New-PathList 'b', 'a'))

        $Rows = (Invoke-Check @('t1')).Body.Results

        ($Rows | Where-Object SettingId -EQ $script:RealtimeId).Status | Should -Be 'Conflict'
        ($Rows | Where-Object SettingId -EQ $script:ExclusionId).Status | Should -Be 'Review'
    }

    It 'compares the items of a repeatable group as a whole: <Name>' -ForEach @(
        @{ Name = 'same rules in another order'; Mine = 'A:80', 'B:443'; Theirs = 'B:443', 'A:80'; Expected = 'Duplicate' }
        @{ Name = 'ports swapped between rules'; Mine = 'A:80', 'B:443'; Theirs = 'A:443', 'B:80'; Expected = 'Review' }
        @{ Name = 'one different rule each'; Mine = @('A:80'); Theirs = @('B:80'); Expected = 'Review' }
    ) {
        Add-Template 't1' 'Firewall' (New-RuleList $Mine)
        Add-Policy 'p1' 'Firewall rules' (New-RuleList $Theirs)

        $Rows = (Invoke-Check @('t1')).Body.Results

        $Rows | Should -HaveCount 2
        $Rows.Status | Sort-Object -Unique | Should -Be $Expected
    }

    It 'reports a conflict inside a group that holds one item' {
        Add-Template 't1' 'ASR' (New-RuleList 'Block' $script:SingleGroupId)
        Add-Policy 'p1' 'ASR old' (New-RuleList 'Audit' $script:SingleGroupId)

        (Invoke-Check @('t1')).Body.Results.Status | Should -Be 'Conflict'
    }

    It 'marks <Name> for review' -ForEach @(
        # The id 'keys' also proves setting ids never shadow dictionary members
        @{ Name = 'a list of secrets'; Setting = @{ settingInstance = @{
                    '@odata.type'                = '#microsoft.graph.deviceManagementConfigurationSimpleSettingCollectionInstance'
                    settingDefinitionId          = 'keys'
                    simpleSettingCollectionValue = @(@{ '@odata.type' = '#microsoft.graph.deviceManagementConfigurationSecretSettingValue'; value = 'x' })
                }
            }
        }
        @{ Name = 'a choice without a value'; Setting = @{ settingInstance = @{
                    '@odata.type'       = '#microsoft.graph.deviceManagementConfigurationChoiceSettingInstance'
                    settingDefinitionId = 'novalue'
                    choiceSettingValue  = @{ children = @() }
                }
            }
        }
    ) {
        Add-Template 't1' 'Template' $Setting
        Add-Policy 'p1' 'Policy' $Setting

        (Invoke-Check @('t1')).Body.Results.Status | Should -Be 'Review'
    }

    It 'compares the template as deployed to the tenant, with variables replaced' {
        Add-Template 't1' 'Exclusions' (New-PathList 'C:\%tenantid%')
        Add-Policy 'p1' 'Existing' (New-PathList 'C:\tenant-guid')

        (Invoke-Check @('t1')).Body.Results.Status | Should -Be 'Duplicate'
    }

    It 'names the policy deployment replaces by the payload name, newest first, even without overlap' {
        Add-Template 't1' 'CIPP: LAPS' (New-Choice '1') 'Catalog' 'LAPS'
        Add-Policy 'old' 'LAPS' (New-Choice '1') @() '2025-01-01T00:00:00Z'
        Add-Policy 'new' 'LAPS' (New-PathList 'C:\Temp') @() '2026-06-01T00:00:00Z'
        Add-Policy 'label' 'CIPP: LAPS' (New-Choice '1')

        $Response = Invoke-Check @('t1')

        $Response.Body.Metadata.OverwriteTargets | Should -HaveCount 1
        $Response.Body.Metadata.OverwriteTargets[0].Template | Should -Be 'CIPP: LAPS'
        $Response.Body.Metadata.OverwriteTargets[0].PolicyId | Should -Be 'new'
        $Response.Body.Results | Should -HaveCount 2
        @($Response.Body.Results | Where-Object WillBeOverwritten) | Should -HaveCount 0
    }

    It 'fails when the policy read is <Name>' -ForEach @(
        @{ Name = 'missing'; Policies = $null }
        @{ Name = 'only partly paged'; Policies = [PSCustomObject]@{ id = 'Policies'; status = 200; PagingIncomplete = $true; PagingError = 'continuation page returned 504'; body = [PSCustomObject]@{ value = @() } } }
    ) {
        Add-Template 't1' 'Defender' (New-Choice '1')
        Mock New-GraphBulkRequest {
            [PSCustomObject]@{ id = 'Groups'; status = 200; body = [PSCustomObject]@{ value = @() } }
            $Policies
        }

        (Invoke-Check @('t1')).StatusCode | Should -Be 500
    }

    It 'rejects a template without settings' {
        Add-Template 't1' 'Empty' @()

        $Response = Invoke-Check @('t1')

        $Response.StatusCode | Should -Be 400
        $Response.Body.Results | Should -BeLike '*holds no settings*'
    }

    It 'reads a template wrapped in a second envelope' {
        Add-Template 't1' 'Wrapped' (New-Choice '1')
        $Inner = $script:Templates['t1'].JSON
        $script:Templates['t1'].JSON = @{ Displayname = 'Wrapped'; RAWJson = $Inner; Type = 'Catalog' } | ConvertTo-Json -Compress
        Add-Policy 'p1' 'Existing' (New-Choice '0')

        (Invoke-Check @('t1')).Body.Results.Status | Should -Be 'Conflict'
    }

    It 'returns no rows when nothing overlaps' {
        Add-Template 't1' 'Defender baseline' (New-Choice '1')
        Add-Policy 'p1' 'Unrelated' (New-PathList 'C:\Temp')

        $Response = Invoke-Check @('t1')

        $Response.StatusCode | Should -Be 200
        @($Response.Body.Results) | Should -HaveCount 0
    }
}
