# A template configured in two rolled-out stages runs once, from the later stage, so the tenant view
# must not show the earlier copy as a 'No Data' row that can never resolve.

BeforeAll {
    $RepoRoot = Split-Path -Parent (Split-Path -Parent (Split-Path -Parent $PSCommandPath))
    $BaselinesPath = Join-Path $RepoRoot 'Modules/CIPPCore/Public/Baselines'
    function Get-CippTable { param($tablename) @{ TableName = $tablename } }
    function Get-CIPPAzDataTableEntity { param($TableName, $Filter, $First, $Property) }
    function ConvertTo-CIPPODataFilterValue { param($Value) "$Value" -replace "'", "''" }
    function Get-CIPPBaselineDefinition { }
    function Get-CIPPBaseline { param($ID) }
    function Get-CIPPBaselineStageStandards { param($Baseline, $Definitions) }
    function Get-CIPPTextReplacement { param($TenantFilter, $Text, [switch]$EscapeForJson) $Text }
    function Get-TenantGroups { }
    function Get-Tenants { param($TenantFilter, [switch]$IncludeErrors) @() }
    . (Join-Path $BaselinesPath 'Get-CIPPBaselineAlignment.ps1')
    . (Join-Path $BaselinesPath 'Convert-CIPPBaselineResolvedEntity.ps1')
    . (Join-Path $BaselinesPath 'Get-CIPPBaselineWorkItems.ps1')
    . (Join-Path $BaselinesPath 'Expand-CIPPBaselineTemplatePackage.ps1')
    . (Join-Path $RepoRoot 'Modules/CIPPCore/Public/Get-CIPPTenantLookup.ps1')

    $Config = { param($Key, $Template) [pscustomobject]@{ instance = $Key; variables = [pscustomobject]@{ intuneTemplate = [pscustomobject]@{ value = $Template } } } }
    $script:Baseline = [pscustomobject]@{
        GUID            = 'b1'
        templateName    = 'Silver'
        assignedTenants = @('t1.com')
        excludedTenants = @()
        tenantStates    = @([pscustomobject]@{ tenantFilter = 't1.com'; tenantName = 'T1'; currentStage = 3 })
        stages          = @(
            [pscustomobject]@{ name = 'Report'; standards = @('IntuneTemplate#early', 'IntuneTemplate#solo'); standardsConfig = @((& $Config 'IntuneTemplate#early' 'tpl-a'), (& $Config 'IntuneTemplate#solo' 'tpl-b')) }
            [pscustomobject]@{ name = 'Low'; standards = @(); standardsConfig = @() }
            [pscustomobject]@{ name = 'Deploy'; standards = @('IntuneTemplate#late'); standardsConfig = @((& $Config 'IntuneTemplate#late' 'tpl-a')) }
        )
    }
}

Describe 'Get-CIPPBaselineAlignment stage No Data rows' {
    BeforeEach {
        Mock Get-CIPPBaselineDefinition { @([pscustomobject]@{ name = 'IntuneTemplate'; label = 'Intune Template'; instanceIdentity = 'intuneTemplate' }) }
        Mock Get-CIPPBaseline { @($script:Baseline) }
        Mock Get-CIPPAzDataTableEntity {
            if ($TableName -eq 'BaselineAlignment') {
                @([pscustomobject]@{ PartitionKey = 't1.com'; RowKey = 'IntuneTemplate~late'; StandardName = 'IntuneTemplate#late'; Status = 'Compliant' })
            }
        }
    }

    It 'shows a template in two stages once, from the stage the engine runs it in' {
        $Rows = @((Get-CIPPBaselineAlignment -TenantFilter 't1.com').rows)

        @($Rows.standardName | Sort-Object) | Should -Be @('IntuneTemplate#late', 'IntuneTemplate#solo')
        ($Rows | Where-Object standardName -EQ 'IntuneTemplate#solo').status | Should -Be 'No Data'
    }
}

# A tenant moved to stage 2 must not keep showing rows the engine wrote while it was in stage 1.
Describe 'Get-CIPPBaselineAlignment after a stage move' {
    BeforeAll {
        $script:CaDefinitions = @(
            [pscustomobject]@{ name = 'ConditionalAccessTemplate'; label = 'Conditional Access Template'; multiple = $true; instanceIdentity = 'caTemplate'; expected = [pscustomobject]@{ displayName = '%caTemplate%'; state = '%state%' } }
            [pscustomobject]@{ name = 'ConditionalAccessTemplatePackage'; label = 'Conditional Access Template Package'; multiple = $true; instanceIdentity = 'caTemplatePackage'; package = [pscustomobject]@{ memberStandard = 'ConditionalAccessTemplate'; memberVariable = 'caTemplate'; variable = 'caTemplatePackage'; templatePartition = 'CATemplate' } }
        )
        $script:CaStage = {
            param($Name, $Instance, $State)
            $Variables = if ($Instance -like '*Package*') { [pscustomobject]@{ caTemplatePackage = 'Pkg'; state = $State } } else { [pscustomobject]@{ caTemplate = 'tpl-1'; state = $State } }
            [pscustomobject]@{ name = $Name; standards = @($Instance); standardsConfig = @([pscustomobject]@{ standard = ($Instance -split '#')[0]; instance = $Instance; variables = $Variables; remediateEnabled = $false; alertEnabled = $true }) }
        }
        $script:CaBaseline = {
            param($Stage1Instance, $Stage2Instance)
            [pscustomobject]@{
                GUID            = 'ca'
                templateName    = 'Conditional Access'
                assignments     = @([pscustomobject]@{ value = 't1.com' })
                assignedTenants = @('t1.com')
                excludedTenants = @()
                tenantStates    = @([pscustomobject]@{ tenantFilter = 't1.com'; tenantName = 'T1'; currentStage = 2 })
                stages          = @(
                    (& $script:CaStage 'Report-Only' $Stage1Instance 'enabledForReportingButNotEnforced')
                    (& $script:CaStage 'Enabled' $Stage2Instance 'enabled')
                )
            }
        }
        $script:ResolvedRow = {
            param($Standard, $Stage, $StageName)
            [pscustomobject]@{ PartitionKey = 't1.com'; RowKey = ($Standard -replace '#', '~'); StandardName = $Standard; TemplateId = 'ca'; Stage = $Stage; StageName = $StageName; Status = 'Compliant' }
        }
    }

    BeforeEach {
        Mock Get-CIPPBaselineDefinition { $script:CaDefinitions }
        Mock Get-CIPPBaseline { @($script:Baseline) }
        Mock Get-CIPPAzDataTableEntity {
            if ($TableName -eq 'BaselineAlignment') { @($script:StoredRows) }
            elseif ($TableName -eq 'templates' -and $Filter -like "*'CATemplate'*") { @([pscustomobject]@{ PartitionKey = 'CATemplate'; RowKey = 'tpl-1'; GUID = 'tpl-1'; Package = 'Pkg'; JSON = '{"displayName":"Require MFA"}' }) }
        }
    }

    It 'shows stage 2 for a stage copied from stage 1 with only the state changed (<Case>)' -ForEach @(
        @{ Case = 'template added individually'; Instance = 'ConditionalAccessTemplate#x1'; Stage2Instance = 'ConditionalAccessTemplate#x1'; Row = 'ConditionalAccessTemplate#x1' }
        @{ Case = 'template re-added in stage 2'; Instance = 'ConditionalAccessTemplate#x1'; Stage2Instance = 'ConditionalAccessTemplate#y1'; Row = 'ConditionalAccessTemplate#y1' }
        @{ Case = 'template package'; Instance = 'ConditionalAccessTemplatePackage#k1'; Stage2Instance = 'ConditionalAccessTemplatePackage#k1'; Row = 'ConditionalAccessTemplate#pk1-tpl1' }
    ) {
        $script:Baseline = & $script:CaBaseline $Instance $Stage2Instance
        $StageOneKey = if ($Instance -like '*Package*') { 'ConditionalAccessTemplate#pk1-tpl1' } else { $Instance }
        $script:StoredRows = @(& $script:ResolvedRow $StageOneKey 1 'Report-Only')

        $Rows = @((Get-CIPPBaselineAlignment -TenantFilter 't1.com').rows)

        @($Rows.standardName) | Should -Be @($Row)
        $Rows[0].stage | Should -Be 'Enabled'
        $Rows[0].status | Should -Be 'No Data'
        @($Rows.Where({ $_.stage -eq 'Report-Only' })).Count | Should -Be 0
    }

    It 'keeps a row the engine already graded in the current stage' {
        $script:Baseline = & $script:CaBaseline 'ConditionalAccessTemplate#x1' 'ConditionalAccessTemplate#x1'
        $script:StoredRows = @(& $script:ResolvedRow 'ConditionalAccessTemplate#x1' 2 'Enabled')

        $Rows = @((Get-CIPPBaselineAlignment -TenantFilter 't1.com').rows)

        $Rows.Count | Should -Be 1
        $Rows[0].stage | Should -Be 'Enabled'
        $Rows[0].status | Should -Be 'Compliant'
    }
}

# Before the first run the tenant view's rows carry what the baseline configures, so a tenant override can start from it.
Describe 'Get-CIPPBaselineAlignment No Data row inheritance' {
    BeforeEach {
        Mock Get-CIPPBaselineDefinition {
            @(
                [pscustomobject]@{ name = 'Plain'; label = 'Plain'; variables = [pscustomobject]@{ level = [pscustomobject]@{ type = 'number' } } }
                [pscustomobject]@{ name = 'Templated'; label = 'Templated'; expected = [pscustomobject]@{ state = '%state%' } }
            )
        }
        Mock Get-CIPPBaseline {
            @([pscustomobject]@{
                    GUID            = 'b1'
                    templateName    = 'Silver'
                    assignedTenants = @('t1.com')
                    excludedTenants = @()
                    tenantStates    = @([pscustomobject]@{ tenantFilter = 't1.com'; tenantName = 'T1'; currentStage = 1 })
                    stages          = @([pscustomobject]@{
                            name            = 'Report'
                            standards       = @('Plain', 'Templated')
                            standardsConfig = @(
                                [pscustomobject]@{ standard = 'Plain'; variables = [pscustomobject]@{ level = 3 }; remediateEnabled = $true; alertEnabled = $false }
                                [pscustomobject]@{ standard = 'Templated'; variables = [pscustomobject]@{ state = 'enabled' }; remediateEnabled = $false; alertEnabled = $true }
                            )
                        })
                })
        }
        Mock Get-CIPPAzDataTableEntity { }
    }

    It 'carries the configured settings and posture on the effective tier' {
        $Rows = @((Get-CIPPBaselineAlignment -TenantFilter 't1.com').rows)

        $Plain = ($Rows | Where-Object standardName -EQ 'Plain').inheritance[0]
        $Plain.value.level | Should -Be 3
        $Plain.remediateEnabled | Should -BeTrue
        $Plain.alertEnabled | Should -BeFalse

        $Templated = ($Rows | Where-Object standardName -EQ 'Templated').inheritance[0]
        $Templated.value.state | Should -Be 'enabled'
        $Templated.remediateEnabled | Should -BeFalse
        $Templated.alertEnabled | Should -BeTrue
    }
}
