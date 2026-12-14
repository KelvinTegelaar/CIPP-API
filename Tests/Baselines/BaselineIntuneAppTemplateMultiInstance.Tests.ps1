# Deploy Intune Application Template is multi-instance keyed on the template: overlapping
# baselines each contribute their templates to a tenant instead of colliding at Conflict,
# and rows saved as one multi-template instance fan out to one work item per template.

BeforeAll {
    $script:RepoRoot = Split-Path -Parent (Split-Path -Parent (Split-Path -Parent $PSCommandPath))

    function Write-LogMessage { param($API, $tenant, $message, $Sev, $LogData) }
    function Get-CippTable { param($tablename) @{ Table = $tablename } }
    function ConvertTo-CIPPODataFilterValue { param($Value, $Type) "$Value" -replace "'", "''" }
    function Get-Tenants { param($TenantFilter, [switch]$IncludeErrors) @([PSCustomObject]@{ customerId = 'cid-1'; defaultDomainName = 'contoso.com'; displayName = 'Contoso' }) }
    function Get-TenantGroups { @() }
    function Test-CIPPRepoSource { param($Source) $false }
    function Get-CIPPTemplateSourceUrl { param($Source, $SourcePath, $Repos) $null }
    function Expand-CIPPBaselineTemplatePackage { param($Definition, $Config, $TemplateRows) @() }
    function Get-CIPPBaselineDefinition { $script:Definitions }
    function Get-CIPPAzDataTableEntity {
        param($Filter, $Table)
        switch ("$Table") {
            'BaselineRollouts' { return $script:RolloutRows }
            'Baselines' {
                if ($Filter -match "templateId eq '([^']+)'") { return @($script:DeltaRows | Where-Object { $_.templateId -eq $Matches[1] }) }
                return @()
            }
        }
        @()
    }

    . (Join-Path $script:RepoRoot 'Modules/CIPPCore/Public/Baselines/Get-CIPPBaseline.ps1')
    . (Join-Path $script:RepoRoot 'Modules/CIPPCore/Public/Baselines/Get-CIPPBaselineWorkItems.ps1')
    . (Join-Path $script:RepoRoot 'Modules/CIPPCore/Public/Get-CIPPTenantLookup.ps1')

    $DefinitionRoot = Join-Path $script:RepoRoot 'Config/BaselineStandards'
    $script:Definitions = Get-ChildItem -Path $DefinitionRoot -Recurse -Filter '*.json' | ForEach-Object { Get-Content $_.FullName -Raw | ConvertFrom-Json }

    function New-Rollout {
        param($Guid, $Name)
        [PSCustomObject]@{
            PartitionKey = 'rollout'
            RowKey       = $Guid
            templateName = $Name
            description  = ''
            Stages       = (ConvertTo-Json -Compress -Depth 10 -InputObject @([PSCustomObject]@{ name = 'Stage 1'; logic = 'and'; conditions = @() }))
            updatedAt    = 100
            updatedBy    = 'tester'
        }
    }

    # Saved by the editor before the standard was multi-instance: one row, every template in an array.
    function New-LegacyAppDelta {
        param($BaselineGuid, $TemplateIds, $RemediateEnabled = $true)
        [PSCustomObject]@{
            PartitionKey     = 'standardItem'
            RowKey           = "allTenants-IntuneAppTemplateDeploy-s1-$BaselineGuid"
            standardName     = 'IntuneAppTemplateDeploy'
            templateId       = $BaselineGuid
            scope            = 'allTenants'
            scopeId          = 'AllTenants'
            scopeName        = 'AllTenants'
            stage            = 1
            expectedValue    = [string](ConvertTo-Json -Compress -Depth 20 -InputObject ([PSCustomObject]@{ templateIds = @($TemplateIds) }))
            remediateEnabled = $RemediateEnabled
            alertEnabled     = $false
            alertOnRemediate = $false
        }
    }

    function Get-AppWorkItems {
        $Baselines = @(Get-CIPPBaseline)
        @(Get-CIPPBaselineWorkItems -Baselines $Baselines | Where-Object { $_.BaseName -eq 'IntuneAppTemplateDeploy' })
    }
}

Describe 'IntuneAppTemplateDeploy is multi-instance' {
    It 'deploys the templates of every overlapping baseline, without a conflict' {
        $script:RolloutRows = @((New-Rollout 'b-core' 'Managed customers'), (New-Rollout 'b-vpn' 'VPN customers'))
        $script:DeltaRows = @(
            (New-LegacyAppDelta 'b-core' @('tpl-core', 'tpl-vpn')),
            (New-LegacyAppDelta 'b-vpn' @('tpl-vpn', 'tpl-monitor'))
        )

        $Items = Get-AppWorkItems

        $Items.Count | Should -Be 3
        @($Items | Where-Object { $_.Conflicted }).Count | Should -Be 0
        @($Items | ForEach-Object { $_.Variables.templateIds } | Sort-Object) | Should -Be @('tpl-core', 'tpl-monitor', 'tpl-vpn')
        @($Items | Where-Object { $_.RemediateEnabled }).Count | Should -Be 3
        $Shared = $Items | Where-Object { $_.Variables.templateIds -eq 'tpl-vpn' }
        @($Shared.SourceTemplateIds | Sort-Object) | Should -Be @('b-core', 'b-vpn')
        ($Items | Where-Object { $_.Variables.templateIds -eq 'tpl-monitor' }).SourceTemplate | Should -BeExactly 'VPN customers'
    }

    It 'splits one legacy multi-template instance into one work item per template' {
        $script:RolloutRows = @((New-Rollout 'b-core' 'Managed customers'))
        $script:DeltaRows = @((New-LegacyAppDelta 'b-core' @('tpl-a', 'tpl-b', 'tpl-c') $false))

        $Items = Get-AppWorkItems

        $Items.Count | Should -Be 3
        @($Items.Standard | Select-Object -Unique).Count | Should -Be 3
        $Items | ForEach-Object { $_.Standard | Should -Match '^IntuneAppTemplateDeploy#m[0-9a-f]{8}$' }
        @($Items | ForEach-Object { $_.Variables.templateIds } | Sort-Object) | Should -Be @('tpl-a', 'tpl-b', 'tpl-c')
        @($Items | Where-Object { $_.RemediateEnabled }).Count | Should -Be 0
    }
}
